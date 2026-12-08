import json

import pytest
from sqlalchemy import create_engine, event, text

from tasks import replica
from tasks.config import Settings, settings


class MemoryStore:
    """Stands in for the Space."""

    def __init__(self):
        self.objects = {}

    def get_json(self, key):
        return json.loads(self.objects[key]) if key in self.objects else None

    def put_json(self, key, value):
        self.objects[key] = json.dumps(value)

    def exists(self, key):
        return key in self.objects

    def delete(self, key):
        self.objects.pop(key, None)

    def download(self, key, path):
        path.write_text(self.objects[key])

    def upload(self, path, key):
        self.objects[key] = path.read_text()

    def move(self, key, destination):
        self.objects[destination] = self.objects.pop(key)

    def folders(self, prefix):
        return sorted({prefix + key[len(prefix) :].split("/")[0] for key in self.objects if key.startswith(prefix)})

    def delete_folder(self, prefix):
        for key in [key for key in self.objects if key.startswith(prefix.rstrip("/") + "/")]:
            del self.objects[key]


class Clock:
    def __init__(self):
        self.time = 1000.0

    def __call__(self):
        return self.time

    def sleep(self, seconds):
        self.time += seconds


@pytest.fixture
def spaces(tmp_path, monkeypatch):
    monkeypatch.setattr(settings, "database_url", f"sqlite:///{tmp_path}/data/tasks.db")
    monkeypatch.setattr(settings, "replica_state_file", str(tmp_path / "replica.json"))
    monkeypatch.setattr(settings, "spaces_bucket", "tasks-data")
    monkeypatch.setattr(settings, "spaces_prefix", "tasks")
    monkeypatch.setattr(settings, "spaces_endpoint_url", "")
    return MemoryStore(), Clock(), tmp_path


def boot(store, clock, name, restored=None, sleep=None):
    restored = [] if restored is None else restored
    return replica.boot(
        store,
        restore=lambda database, copy: restored.append(copy),
        migrate=lambda: None,
        sleep=sleep or clock.sleep,
        clock=clock,
        name=name,
    )


def guard(store, clock, name, synced=True, leave=None):
    return replica.Guard(
        {"owner": name, "copy": f"tasks/copies/{name}"}, store, clock, sync=lambda: synced, leave=leave
    )


def established(store, clock, name, restored=None):
    """A container that started and whose copy Litestream confirmed."""
    boot(store, clock, name, restored)
    running = guard(store, clock, name)
    running.check()
    assert running.confirmed
    return running


def test_first_start_takes_the_lease_and_starts_empty(spaces):
    store, clock, folder = spaces
    restored = []
    state = boot(store, clock, "one", restored)
    assert state == {
        "owner": "one",
        "copy": "tasks/copies/one",
        "seeded": False,
        "config": str(folder / "litestream.yml"),
    }
    assert store.get_json("tasks/lease.json")["source"] is None
    assert restored == []
    config = (folder / "litestream.yml").read_text()
    assert "s3://tasks-data.nyc3.digitaloceanspaces.com/tasks/copies/one" in config
    assert "${SPACES_SECRET_ACCESS_KEY}" in config
    assert f"path: {folder}/litestream.sock" in config and "stderr: true" in config


def test_a_confirmed_copy_becomes_the_source(spaces):
    store, clock, _ = spaces
    established(store, clock, "one")
    lease = store.get_json("tasks/lease.json")
    assert lease["source"] == "tasks/copies/one"
    assert store.exists("tasks/copies/one/confirmed.json")


def test_a_new_container_waits_for_the_old_one_to_release_its_copy(spaces):
    store, clock, _ = spaces
    old = established(store, clock, "old")

    # The new container takes the lease. The old one refuses writes on its next check, and on the one after,
    # once Litestream has sent everything, releases its copy.
    def sleep(seconds):
        clock.sleep(seconds)
        old.check()

    restored = []
    boot(store, clock, "new", restored, sleep)
    assert old.handing_over and old.released
    assert restored == ["tasks/copies/old"]
    assert store.get_json("tasks/lease.json")["owner"] == "new"


def test_the_handover_fails_if_the_old_container_cannot_finish_sending(spaces):
    store, clock, _ = spaces
    old = established(store, clock, "old")
    old.sync = lambda: False

    def sleep(seconds):
        clock.sleep(seconds)
        old.check()

    with pytest.raises(replica.HandoverFailed):
        boot(store, clock, "new", sleep=sleep)


def test_a_new_container_does_not_wait_for_one_that_stopped(spaces):
    store, clock, _ = spaces
    established(store, clock, "old")
    clock.sleep(replica.STALE_SECONDS + 1)
    restored = []
    started = clock.time
    boot(store, clock, "new", restored)
    assert restored == ["tasks/copies/old"]
    assert clock.time == started


def test_a_container_that_fails_before_its_copy_is_confirmed_loses_nothing(spaces):
    store, clock, _ = spaces
    established(store, clock, "good")
    clock.sleep(replica.STALE_SECONDS + 1)
    boot(store, clock, "failed", [])
    clock.sleep(replica.STALE_SECONDS + 1)
    restored = []
    boot(store, clock, "retry", restored)
    assert restored == ["tasks/copies/good"]
    assert store.get_json("tasks/lease.json")["source"] == "tasks/copies/good"
    assert store.exists("tasks/copies/good/confirmed.json")


def test_confirming_a_copy_deletes_the_ones_it_replaces(spaces):
    store, clock, _ = spaces
    for name in ("one", "two"):
        established(store, clock, name)
        clock.sleep(replica.STALE_SECONDS + 1)
    boot(store, clock, "three")
    assert store.folders("tasks/copies/") == ["tasks/copies/three", "tasks/copies/two"]
    running = guard(store, clock, "three")
    running.check()
    assert store.folders("tasks/copies/") == ["tasks/copies/three"]


def test_an_uploaded_database_replaces_the_data(spaces):
    store, clock, folder = spaces
    established(store, clock, "old")
    store.objects["tasks/seed/tasks.db"] = "uploaded"
    clock.sleep(replica.STALE_SECONDS + 1)
    restored = []
    state = boot(store, clock, "new", restored)
    assert restored == [] and state["seeded"]
    assert (folder / "data/tasks.db").read_text() == "uploaded"
    # Kept until the new copy is confirmed, so a failed start uses it again.
    assert store.exists("tasks/seed/tasks.db")
    running = replica.Guard(state, store, clock, sync=lambda: True)
    running.check()
    assert not store.exists("tasks/seed/tasks.db")
    assert any(key.startswith("tasks/seed/used-") for key in store.objects)


def test_the_old_container_takes_back_a_lease_the_new_one_never_used(spaces):
    store, clock, _ = spaces
    old = established(store, clock, "old")
    store.put_json("tasks/lease.json", {"owner": "new", "copy": "tasks/copies/new", "source": None, "at": clock()})
    old.check()
    assert old.handing_over
    clock.sleep(replica.RECLAIM_SECONDS + 1)
    old.check()
    assert not old.handing_over
    lease = store.get_json("tasks/lease.json")
    assert lease["owner"] == "old" and lease["source"] == "tasks/copies/old"
    assert not store.exists("tasks/copies/old/released.json")


def test_a_container_that_never_owned_the_database_restarts(spaces):
    store, clock, _ = spaces
    boot(store, clock, "late")
    store.put_json("tasks/lease.json", {"owner": "other", "copy": "tasks/copies/other", "at": clock()})
    left = []
    guard(store, clock, "late", leave=lambda: left.append(True)).check()
    assert left == [True]


def test_writes_are_refused_while_the_space_is_unreachable(spaces):
    store, clock, _ = spaces
    running = established(store, clock, "one")

    def broken(key):
        raise OSError("unreachable")

    store.get_json = broken
    running.check()
    assert not running.unreachable
    clock.sleep(replica.UNREACHABLE_SECONDS + 1)
    running.check()
    assert running.unreachable


def test_writes_are_refused_while_handing_over(tmp_path):
    engine = create_engine(f"sqlite:///{tmp_path}/guard.db")
    guard = replica.Guard({"owner": "a", "copy": "tasks/copies/a"})
    event.listen(engine, "before_cursor_execute", guard.before_execute)
    with engine.begin() as connection:
        connection.execute(text("CREATE TABLE t (x INTEGER)"))
    guard.handing_over = True
    with engine.begin() as connection:
        assert connection.execute(text("SELECT count(*) FROM t")).scalar() == 0
    with pytest.raises(replica.HandingOver), engine.begin() as connection:
        connection.execute(text("INSERT INTO t VALUES (1)"))


def test_a_write_during_a_handover_asks_the_client_to_retry(client, monkeypatch):
    def refuse(*_):
        raise replica.HandingOver()

    monkeypatch.setattr("tasks.main.owned", refuse)
    response = client.patch("/api/v1/tasks/missing", json={"title": "x", "version": 1})
    assert response.status_code == 503
    assert response.headers["retry-after"] == "5"


def test_production_accepts_sqlite_only_with_a_space():
    complete = dict(
        environment="production",
        secret_key="x" * 40,
        dev_login=False,
        public_url="https://tasks.example.com",
        database_url="sqlite:////data/tasks.db",
        apple_team_id="T",
        apple_key_id="K",
        apple_private_key="P",
        apple_native_client_ids="com.example.ios",
        allowed_apple_accounts="owner",
    )
    with pytest.raises(RuntimeError, match="SPACES_BUCKET"):
        Settings(**complete).validate_production()
    with pytest.raises(RuntimeError, match="SPACES_ACCESS_KEY_ID"):
        Settings(**complete, spaces_bucket="b").validate_production()
    spaced = Settings(**complete, spaces_bucket="b", spaces_access_key_id="k", spaces_secret_access_key="s")
    spaced.validate_production()
    # Without a Services ID, only the apps can use Sign in with Apple.
    assert spaced.apple_native_ready and not spaced.apple_ready
    with pytest.raises(RuntimeError, match="Sign in with Apple"):
        Settings(
            **{**complete, "apple_key_id": "REPLACE_WITH_APPLE_KEY_ID"},
            spaces_bucket="b",
            spaces_access_key_id="k",
            spaces_secret_access_key="s",
        ).validate_production()
    with pytest.raises(RuntimeError, match="Sign in with Apple"):
        Settings(
            **{**complete, "apple_native_client_ids": ""},
            spaces_bucket="b",
            spaces_access_key_id="k",
            spaces_secret_access_key="s",
        ).validate_production()
