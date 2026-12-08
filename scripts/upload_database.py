"""Upload a local SQLite database to the Space that the hosted API keeps its data in.

The next container to start uses it in place of the data it would restore, so after uploading, redeploy the
app (in App Platform: Actions, Force rebuild and deploy; or `doctl apps create-deployment APP_ID`). Anything
written to the hosted server between the upload and the redeploy is lost.

Run with the API project's Python, with the Space's details in the environment:

    SPACES_BUCKET=... SPACES_REGION=nyc3 SPACES_ACCESS_KEY_ID=... SPACES_SECRET_ACCESS_KEY=... \\
      api/.venv/bin/python scripts/upload_database.py api/tasks.db

Stop the local server first or not: the copy is taken with SQLite's backup API, so it is consistent either way.
"""

import argparse
import os
import sqlite3
import sys
import tempfile
from pathlib import Path

import boto3
from botocore.config import Config


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("database", type=Path, help="the SQLite file to upload, such as api/tasks.db")
    parser.add_argument(
        "--prefix",
        default=os.getenv("SPACES_PREFIX", "tasks"),
        help="folder in the Space",
    )
    arguments = parser.parse_args()

    missing = [
        name
        for name in (
            "SPACES_BUCKET",
            "SPACES_ACCESS_KEY_ID",
            "SPACES_SECRET_ACCESS_KEY",
        )
        if not os.getenv(name)
    ]
    if missing:
        sys.exit("Set " + ", ".join(missing))
    if not arguments.database.is_file():
        sys.exit(f"{arguments.database} does not exist")

    with tempfile.TemporaryDirectory() as folder:
        copy = Path(folder) / "tasks.db"
        with (
            sqlite3.connect(f"file:{arguments.database}?mode=ro", uri=True) as source,
            sqlite3.connect(copy) as target,
        ):
            source.backup(target)
            if target.execute("PRAGMA integrity_check").fetchone()[0] != "ok":
                sys.exit("The database failed SQLite's integrity check; not uploading it")
            try:
                version = target.execute("SELECT version_num FROM alembic_version").fetchone()
            except sqlite3.OperationalError:
                sys.exit("This is not a Tasks database (it has no migration history); not uploading it")
        region = os.getenv("SPACES_REGION", "nyc3")
        client = boto3.client(
            "s3",
            endpoint_url=os.getenv("SPACES_ENDPOINT_URL") or f"https://{region}.digitaloceanspaces.com",
            region_name=region,
            aws_access_key_id=os.environ["SPACES_ACCESS_KEY_ID"],
            aws_secret_access_key=os.environ["SPACES_SECRET_ACCESS_KEY"],
            config=Config(
                request_checksum_calculation="when_required",
                response_checksum_validation="when_required",
            ),
        )
        key = f"{arguments.prefix.strip('/')}/seed/tasks.db"
        client.upload_file(str(copy), os.environ["SPACES_BUCKET"], key)

    print(f"Uploaded {arguments.database} (migration {version[0] if version else 'none'}) to {key}.")
    print("Redeploy the app to start from it.")


if __name__ == "__main__":
    main()
