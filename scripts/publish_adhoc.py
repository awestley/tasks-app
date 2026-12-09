"""Uploads an Ad Hoc iPhone build to the Tasks Space with a Safari install page.

scripts/apple-release.sh adhoc runs it after the export:

    api/.venv/bin/python scripts/publish_adhoc.py --ipa Tasks.ipa --version 0.6.1 --build 259

An Ad Hoc build carries its profile, which lists the UDIDs of the team's registered devices,
so everything goes under a folder nobody can guess: TASKS_ADHOC_FOLDER, kept in
~/.config/tasks/adhoc.env and made on the first run. Copy that file to another Mac that
publishes so the install address stays the same. Never put the address in the repository.

Each build goes public-read under <folder>/builds/<version>-<build>-<random>/ as Tasks.ipa,
manifest.plist and index.html. Then <folder>/latest/ gets a manifest and page that point at
that build, replaced on every run. Only these files are public; the bucket and everything
else in it stay private.

The Space and its key come from SPACES_BUCKET, SPACES_REGION, SPACES_ACCESS_KEY_ID,
SPACES_SECRET_ACCESS_KEY (and SPACES_ENDPOINT_URL if set) in the environment, or else from
the app spec at ~/.config/tasks/do-app.yaml (TASKS_APP_SPEC to use another). The key is
never printed.
"""

import argparse
import html
import os
import plistlib
import secrets
import sys
from pathlib import Path
from urllib.parse import quote

import boto3
import httpx
import yaml
from botocore.config import Config

SPACE_KEYS = ("SPACES_BUCKET", "SPACES_REGION", "SPACES_ACCESS_KEY_ID", "SPACES_SECRET_ACCESS_KEY")
FOLDER_FILE = Path.home() / ".config/tasks/adhoc.env"


def space_settings() -> dict[str, str]:
    values = {k: os.environ[k] for k in SPACE_KEYS if os.environ.get(k)}
    spec = Path(os.environ.get("TASKS_APP_SPEC", Path.home() / ".config/tasks/do-app.yaml"))
    if len(values) < len(SPACE_KEYS) and spec.exists():
        for service in yaml.safe_load(spec.read_text()).get("services", []):
            for env in service.get("envs", []):
                if env.get("key") in SPACE_KEYS and env.get("value"):
                    values.setdefault(env["key"], env["value"])
    missing = [k for k in SPACE_KEYS if not values.get(k)]
    if missing:
        sys.exit(f"Set {', '.join(missing)} or put them in {spec}.")
    return values


def install_folder() -> str:
    """The secret folder the install page lives in, made once and kept in FOLDER_FILE."""
    if folder := os.environ.get("TASKS_ADHOC_FOLDER"):
        return folder.strip("/")
    if FOLDER_FILE.exists():
        for line in FOLDER_FILE.read_text().splitlines():
            key, _, value = line.partition("=")
            if key.strip() == "TASKS_ADHOC_FOLDER" and value.strip():
                return value.strip().strip("/")
    folder = f"ios-{secrets.token_hex(16)}"
    FOLDER_FILE.parent.mkdir(parents=True, exist_ok=True)
    with FOLDER_FILE.open("a") as file:
        file.write(f"TASKS_ADHOC_FOLDER={folder}\n")
    FOLDER_FILE.chmod(0o600)
    print(f"Made a new install folder and saved it in {FOLDER_FILE}.")
    return folder


def manifest(ipa_url: str, bundle_id: str, version: str) -> bytes:
    """The manifest iOS reads to install an Ad Hoc build over the air."""
    item = {
        "assets": [{"kind": "software-package", "url": ipa_url}],
        "metadata": {"bundle-identifier": bundle_id, "bundle-version": version, "kind": "software", "title": "Tasks"},
    }
    return plistlib.dumps({"items": [item]})


def install_page(manifest_url: str, version: str, build: str) -> bytes:
    link = "itms-services://?action=download-manifest&url=" + quote(manifest_url, safe="")
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>Tasks</title>
<style>
body {{ font: 17px -apple-system, system-ui, sans-serif; margin: 4rem 1.5rem; text-align: center; color: #1c1c1e; }}
a {{ display: inline-block; margin: 1rem 0; padding: .8rem 2.5rem; border-radius: 12px;
    background: #007aff; color: #fff; text-decoration: none; font-weight: 600; }}
p {{ color: #6c6c70; }}
</style>
</head>
<body>
<h1>Tasks</h1>
<p>Version {html.escape(version)} ({html.escape(build)})</p>
<a href="{html.escape(link)}">Install</a>
<p>Open this page in Safari on a registered iPhone or iPad.</p>
</body>
</html>
""".encode()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--ipa", required=True, type=Path)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--bundle-id", default="com.westley.tasks.ios")
    args = parser.parse_args()

    settings = space_settings()
    bucket, region = settings["SPACES_BUCKET"], settings["SPACES_REGION"]
    client = boto3.client(
        "s3",
        endpoint_url=os.getenv("SPACES_ENDPOINT_URL") or f"https://{region}.digitaloceanspaces.com",
        region_name=region,
        aws_access_key_id=settings["SPACES_ACCESS_KEY_ID"],
        aws_secret_access_key=settings["SPACES_SECRET_ACCESS_KEY"],
        config=Config(request_checksum_calculation="when_required", response_checksum_validation="when_required"),
    )

    def url(key: str) -> str:
        return f"https://{bucket}.{region}.digitaloceanspaces.com/{quote(key)}"

    def put(key: str, body: bytes, content_type: str, cache_control: str | None = None) -> None:
        extra = {"CacheControl": cache_control} if cache_control else {}
        client.put_object(Bucket=bucket, Key=key, Body=body, ContentType=content_type, ACL="public-read", **extra)

    root = install_folder()
    build = f"{root}/builds/{args.version}-{args.build}-{secrets.token_hex(12)}"
    plist = manifest(url(f"{build}/Tasks.ipa"), args.bundle_id, args.version)
    html_type, no_cache = "text/html; charset=utf-8", "no-cache, max-age=0"
    uploads = [
        (f"{build}/Tasks.ipa", args.ipa.read_bytes(), "application/octet-stream", None),
        (f"{build}/manifest.plist", plist, "text/xml", None),
        (
            f"{build}/index.html",
            install_page(url(f"{build}/manifest.plist"), args.version, args.build),
            html_type,
            None,
        ),
        # The stable page goes last, so it never points at a build whose files are not up yet
        (f"{root}/latest/manifest.plist", plist, "text/xml", no_cache),
        (
            f"{root}/latest/index.html",
            install_page(url(f"{root}/latest/manifest.plist"), args.version, args.build),
            html_type,
            no_cache,
        ),
    ]
    for key, body, content_type, cache_control in uploads:
        put(key, body, content_type, cache_control)
    for key, _, content_type, _ in uploads:
        response = httpx.head(url(key), timeout=30)
        got = response.headers.get("content-type", "")
        if response.status_code != 200 or not got.startswith(content_type.split(";")[0]):
            sys.exit(f"{key} answered {response.status_code} {got}, expected 200 {content_type}")
    print(f"Install page: {url(f'{root}/latest/index.html')}")
    print(f"This build:   {url(f'{build}/index.html')}")


if __name__ == "__main__":
    main()
