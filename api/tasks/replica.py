"""Keeps the SQLite database in a DigitalOcean Space when the API runs on App Platform.

App Platform gives each container an empty disk, and on a redeploy it starts the new container while the old
one still serves requests. Litestream copies every change to the Space, but it does not stop two containers
from writing to the same copy, which can leave a copy that cannot be restored. So each container writes to a
copy of its own, and a lease in the Space says which container owns the database and which copy holds it:

1. A starting container (`python -m tasks.replica boot`) writes the lease with its own id, waits for the
   previous owner to stop writing and release its copy, restores the newest complete copy, and applies
   migrations. It then runs the server under Litestream, which writes a new copy.
2. Once Litestream confirms the new copy is complete, the lease names it as the source, and older copies are
   deleted. Until then the lease keeps naming the previous source, so a container that fails early loses
   nothing.
3. A running container checks the lease every few seconds. Once another container owns it, it refuses writes
   with 503, waits for Litestream to send everything, and marks its copy released. Reads keep working.
4. If the new container never comes up, the old one takes the lease back after a few minutes.

A container also refuses writes while it cannot read the lease, so it never writes unseen by a newcomer. Writes
refused during a handover are retried by the web app's outbox; the apps show the error and can retry. A
database uploaded to `<prefix>/seed/tasks.db` replaces the data on the next start (scripts/upload_database.py).
"""

import json
import logging
import os
import secrets
import subprocess
import sys
import threading
import time
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path

from .config import settings

log = logging.getLogger("tasks.replica")
API = Path(__file__).resolve().parents[1]

CHECK_SECONDS = 2
HEARTBEAT_SECONDS = 10
# A container whose heartbeat is older than this has stopped.
STALE_SECONDS = 30
# A container that cannot read the lease for this long refuses writes. Shorter than STALE_SECONDS, so it has
# stopped writing before a newcomer decides it has stopped.
UNREACHABLE_SECONDS = 12
# How long a starting container waits for the previous one to release its copy.
HANDOVER_TIMEOUT_SECONDS = 60
# A container that took the lease but never started serving is given this long before the old one resumes.
RECLAIM_SECONDS = 180

READ_PREFIXES = ("SELECT", "PRAGMA", "BEGIN", "COMMIT", "ROLLBACK", "SAVEPOINT", "RELEASE", "EXPLAIN")


class HandingOver(Exception):
    """Raised for a write while another container owns the database, or while the lease cannot be read."""


class HandoverFailed(Exception):
    pass


def now():
    return time.time()


def stamp():
    return datetime.now(UTC).strftime("%Y%m%dT%H%M%SZ")


class SpacesStore:
    """The few object operations the handover needs, against a Space."""

    def __init__(self):
        import boto3
        from botocore.config import Config

        self.bucket = settings.spaces_bucket
        self.client = boto3.client(
            "s3",
            endpoint_url=settings.spaces_endpoint,
            region_name=settings.spaces_region,
            aws_access_key_id=settings.spaces_access_key_id,
            aws_secret_access_key=settings.spaces_secret_access_key,
            # Newer SDKs send checksums that S3-compatible services do not all accept.
            config=Config(request_checksum_calculation="when_required", response_checksum_validation="when_required"),
        )

    def get_json(self, key):
        try:
            body = self.client.get_object(Bucket=self.bucket, Key=key)["Body"].read()
        except self.client.exceptions.NoSuchKey:
            return None
        return json.loads(body)

    def put_json(self, key, value):
        self.client.put_object(
            Bucket=self.bucket, Key=key, Body=json.dumps(value).encode(), ContentType="application/json"
        )

    def exists(self, key):
        response = self.client.list_objects_v2(Bucket=self.bucket, Prefix=key, MaxKeys=1)
        return any(item["Key"] == key for item in response.get("Contents", []))

    def delete(self, key):
        self.client.delete_object(Bucket=self.bucket, Key=key)

    def download(self, key, path):
        self.client.download_file(self.bucket, key, str(path))

    def upload(self, path, key):
        self.client.upload_file(str(path), self.bucket, key)

    def move(self, key, destination):
        self.client.copy_object(Bucket=self.bucket, Key=destination, CopySource={"Bucket": self.bucket, "Key": key})
        self.delete(key)

    def folders(self, prefix):
        found, token = [], None
        while True:
            extra = {"ContinuationToken": token} if token else {}
            response = self.client.list_objects_v2(Bucket=self.bucket, Prefix=prefix, Delimiter="/", **extra)
            found += [item["Prefix"].rstrip("/") for item in response.get("CommonPrefixes", [])]
            if not response.get("IsTruncated"):
                return found
            token = response["NextContinuationToken"]

    def delete_folder(self, prefix):
        token = None
        while True:
            extra = {"ContinuationToken": token} if token else {}
            response = self.client.list_objects_v2(Bucket=self.bucket, Prefix=prefix.rstrip("/") + "/", **extra)
            keys = [{"Key": item["Key"]} for item in response.get("Contents", [])]
            if keys:
                self.client.delete_objects(Bucket=self.bucket, Delete={"Objects": keys, "Quiet": True})
            if not response.get("IsTruncated"):
                return
            token = response["NextContinuationToken"]


@dataclass
class Keys:
    prefix: str

    @property
    def lease(self):
        return f"{self.prefix}/lease.json"

    @property
    def seed(self):
        return f"{self.prefix}/seed/tasks.db"

    @property
    def copies(self):
        return f"{self.prefix}/copies/"

    def copy(self, name):
        return f"{self.copies}{name}"

    def heartbeat(self, copy):
        return f"{copy}/heartbeat.json"

    def released(self, copy):
        return f"{copy}/released.json"

    def confirmed(self, copy):
        return f"{copy}/confirmed.json"


def keys():
    return Keys(settings.spaces_prefix.strip("/"))


def database_path():
    url = settings.database_url
    if not url.startswith("sqlite:///"):
        raise RuntimeError("The Spaces handover needs a SQLite DATABASE_URL")
    return Path(url.removeprefix("sqlite:///"))


def state_folder():
    return Path(settings.replica_state_file).parent


def socket_path():
    return state_folder() / "litestream.sock"


def litestream_config(database, copy, socket=None):
    """Litestream's configuration for one database and one copy. Keys come from the environment."""
    if settings.spaces_endpoint_url:
        location = (
            "      type: s3\n"
            f"      bucket: {settings.spaces_bucket}\n"
            f"      path: {copy}\n"
            f"      endpoint: {settings.spaces_endpoint_url}\n"
            f"      region: {settings.spaces_region}\n"
            "      force-path-style: true\n"
        )
    else:
        # The Space's own address lets Litestream apply the settings it knows Spaces needs.
        location = f"      url: s3://{settings.spaces_bucket}.{settings.spaces_region}.digitaloceanspaces.com/{copy}\n"
    # The control socket lets the app ask Litestream to finish sending changes (`litestream sync -wait`).
    control = f"socket:\n  enabled: true\n  path: {socket}\n" if socket else ""
    return (
        "logging:\n"
        "  stderr: true\n"
        f"{control}"
        "dbs:\n"
        f"  - path: {database}\n"
        "    replica:\n"
        f"{location}"
        "      access-key-id: ${SPACES_ACCESS_KEY_ID}\n"
        "      secret-access-key: ${SPACES_SECRET_ACCESS_KEY}\n"
    )


def litestream_restore(database, copy):
    """Restores a copy that must exist. A missing or empty copy fails rather than starting empty."""
    config = state_folder() / "restore.yml"
    config.write_text(litestream_config(database, copy))
    try:
        # Litestream logs to standard output, which start.sh reads for the configuration path.
        subprocess.run(["litestream", "restore", "-config", str(config), str(database)], check=True, stdout=sys.stderr)
    finally:
        config.unlink(missing_ok=True)
    if not database.exists():
        raise HandoverFailed(f"Restoring {copy} produced no database")


def migrate():
    subprocess.run(["alembic", "upgrade", "head"], cwd=API, check=True, stdout=sys.stderr)


def litestream_sync():
    """Asks the running Litestream to send every change so far. True once the Space has them."""
    try:
        result = subprocess.run(
            ["litestream", "sync", "-wait", "-socket", str(socket_path()), str(database_path())],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            timeout=30,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        log.warning("litestream sync failed: %s", error)
        return False
    if result.returncode:
        log.warning("litestream sync failed: %s", result.stderr.decode(errors="replace").strip())
    return result.returncode == 0


def wait_for_release(store, keys, previous, sleep=time.sleep, clock=now):
    """Waits until the previous owner has released its copy, or has evidently stopped."""
    copy = previous["copy"]
    deadline = clock() + HANDOVER_TIMEOUT_SECONDS
    while clock() < deadline:
        if store.exists(keys.released(copy)):
            return "released"
        beat = store.get_json(keys.heartbeat(copy)) or {}
        if clock() - beat.get("at", previous.get("at", 0)) > STALE_SECONDS:
            return "stopped"
        sleep(1)
    return "timed out"


class Heartbeat:
    """Keeps a container's heartbeat fresh while it starts, so the old one does not take the lease back."""

    def __init__(self, store, key, clock):
        self.store, self.key, self.clock = store, key, clock
        self.stop = threading.Event()
        self.thread = threading.Thread(target=self.run, name="replica-heartbeat", daemon=True)

    def beat(self):
        self.store.put_json(self.key, {"at": self.clock()})

    def run(self):
        while not self.stop.wait(HEARTBEAT_SECONDS):
            try:
                self.beat()
            except Exception:
                log.exception("Could not write the heartbeat")

    def __enter__(self):
        self.beat()
        self.thread.start()
        return self

    def __exit__(self, *_):
        self.stop.set()


def boot(store=None, restore=litestream_restore, migrate=migrate, sleep=time.sleep, clock=now, name=None):
    """Takes the database over for this container. Returns the state the running app reads."""
    store = store or SpacesStore()
    k = keys()
    database = database_path()
    database.parent.mkdir(parents=True, exist_ok=True)
    state_folder().mkdir(parents=True, exist_ok=True)
    for leftover in (database, Path(f"{database}-wal"), Path(f"{database}-shm")):
        leftover.unlink(missing_ok=True)

    name = name or f"{stamp()}-{secrets.token_hex(4)}"
    copy = k.copy(name)
    previous = store.get_json(k.lease)
    # The newest complete copy: the previous owner's once Litestream confirmed it, otherwise what it started from.
    source = None
    if previous:
        source = previous["copy"] if store.exists(k.confirmed(previous["copy"])) else previous.get("source")
    store.put_json(k.lease, {"owner": name, "copy": copy, "source": source, "at": clock()})

    with Heartbeat(store, k.heartbeat(copy), clock):
        if previous:
            outcome = wait_for_release(store, k, previous, sleep, clock)
            log.warning("Previous container %s: %s", previous["owner"], outcome)
            if outcome == "timed out":
                raise HandoverFailed(f"Container {previous['owner']} did not release the database")

        seeded = store.exists(k.seed)
        if seeded:
            log.warning("Starting from the uploaded database in %s", k.seed)
            store.download(k.seed, database)
        elif source:
            restore(database, source)
        else:
            log.warning("No database in the Space yet; starting empty")
        migrate()

        lease = store.get_json(k.lease) or {}
        if lease.get("owner") != name:
            raise HandoverFailed(f"Container {lease.get('owner')} took the database while this one started")

    state = {"owner": name, "copy": copy, "seeded": seeded}
    Path(settings.replica_state_file).write_text(json.dumps(state))
    config = state_folder() / "litestream.yml"
    config.write_text(litestream_config(database, copy, socket_path()))
    return {**state, "config": str(config)}


class Guard:
    """Watches the lease from the running app and refuses writes once another container owns the database."""

    def __init__(self, state, store=None, clock=now, sync=litestream_sync, leave=None):
        self.name = state["owner"]
        self.copy = state["copy"]
        self.seeded = state.get("seeded", False)
        self.store = store
        self.clock = clock
        self.sync = sync
        self.leave = leave or (lambda: os._exit(1))
        self.keys = keys()
        self.established = False
        self.confirmed = False
        self.handing_over = False
        self.handed_at = None
        self.released = False
        self.unreachable = False
        self.read_at = clock()
        self.beat_at = 0
        self.stop = threading.Event()

    def check(self):
        try:
            lease = self.store.get_json(self.keys.lease)
        except Exception:
            log.exception("Could not read the database lease")
            if self.clock() - self.read_at > UNREACHABLE_SECONDS and not self.unreachable:
                log.warning("The Space is unreachable; refusing writes")
                self.unreachable = True
            return
        self.read_at = self.clock()
        self.unreachable = False
        if self.clock() - self.beat_at >= HEARTBEAT_SECONDS:
            self.store.put_json(self.keys.heartbeat(self.copy), {"at": self.clock()})
            self.beat_at = self.clock()
        if lease and lease["owner"] != self.name:
            self.foreign(lease)
        else:
            self.own(lease)

    def own(self, lease):
        self.established = True
        if lease is None:
            self.store.put_json(
                self.keys.lease, {"owner": self.name, "copy": self.copy, "source": None, "at": self.clock()}
            )
        if self.confirmed or not self.sync():
            return
        # Litestream has sent a complete copy: make it the source and drop what it replaces.
        k = self.keys
        self.store.put_json(k.confirmed(self.copy), {"at": self.clock()})
        self.store.put_json(k.lease, {"owner": self.name, "copy": self.copy, "source": self.copy, "at": self.clock()})
        if self.seeded:
            self.store.move(k.seed, f"{k.prefix}/seed/used-{stamp()}.db")
        for folder in self.store.folders(k.copies):
            beat = self.store.get_json(k.heartbeat(folder)) or {}
            if folder != self.copy and self.clock() - beat.get("at", 0) > STALE_SECONDS:
                self.store.delete_folder(folder)
        self.confirmed = True

    def foreign(self, lease):
        if not self.established:
            # Another container took over before this one served anything. Restarting hands over cleanly.
            log.warning("Container %s owns the database; restarting", lease["owner"])
            self.leave()
            return
        if not self.handing_over:
            log.warning("Container %s took over the database; refusing writes", lease["owner"])
            self.handing_over, self.handed_at = True, self.clock()
            return
        # One check after refusing writes, so a transaction already under way has finished.
        if not self.released and self.sync():
            self.store.put_json(self.keys.released(self.copy), {"at": self.clock()})
            self.released = True
        # The new container never came up: carry on as the owner.
        beat = self.store.get_json(self.keys.heartbeat(lease["copy"])) or {}
        if self.clock() - max(beat.get("at", 0), lease.get("at", 0)) > RECLAIM_SECONDS:
            log.warning("Container %s stopped before serving; taking the database back", lease["owner"])
            source = self.copy if self.confirmed else lease.get("source")
            self.store.put_json(
                self.keys.lease, {"owner": self.name, "copy": self.copy, "source": source, "at": self.clock()}
            )
            self.store.delete(self.keys.released(self.copy))
            self.handing_over, self.released = False, False

    def run(self):
        self.store = self.store or SpacesStore()
        while not self.stop.wait(CHECK_SECONDS):
            try:
                self.check()
            except Exception:
                log.exception("Could not check the database lease")

    def start(self):
        threading.Thread(target=self.run, name="replica-guard", daemon=True).start()

    def before_execute(self, conn, cursor, statement, parameters, context, executemany):
        if (self.handing_over or self.unreachable) and not statement.lstrip().upper().startswith(READ_PREFIXES):
            raise HandingOver()


guard = None


def start_guard(engine):
    """Called once by the app when SPACES_BUCKET is set."""
    global guard
    from sqlalchemy import event

    state = json.loads(Path(settings.replica_state_file).read_text())
    guard = Guard(state)
    event.listen(engine, "before_cursor_execute", guard.before_execute)
    guard.start()
    return guard


def stop_guard():
    if guard:
        guard.stop.set()


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(name)s: %(message)s", stream=sys.stderr)
    if sys.argv[1:] != ["boot"]:
        sys.exit("Usage: python -m tasks.replica boot")
    if not settings.replicated:
        sys.exit("SPACES_BUCKET is not set")
    try:
        result = boot()
    except (HandoverFailed, subprocess.CalledProcessError) as error:
        log.error("%s", error)
        sys.exit(1)
    # start.sh reads the path of Litestream's configuration from the last line.
    print(result["config"], flush=True)
    os._exit(0)
