"""Make sure the Mac app has Developer ID provisioning profiles, and install them.

The Mac app's Sign in with Apple and push entitlements need a provisioning
profile even outside the App Store. Xcode can make one only with cloud-managed
certificates, which an Admin API key cannot use, so this asks the App Store
Connect API for a Developer ID profile signed by the team's Developer ID
Application certificate in the login keychain, and installs it where Xcode
looks. Prints the bundle id and profile name of each, for the export options.

    api/.venv/bin/python scripts/developer_id_profiles.py com.westley.tasks.macos ...

Reads ASC_KEY_ID and ASC_ISSUER_ID (scripts/apple-release.sh exports them) and
the key in ~/.appstoreconnect/private_keys.
"""

import base64
import os
import subprocess
import sys
import time
from pathlib import Path

import httpx
import jwt

API = "https://api.appstoreconnect.apple.com/v1"
PROFILES = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"


def token() -> str:
    key_id = os.environ["ASC_KEY_ID"]
    key = (Path.home() / f".appstoreconnect/private_keys/AuthKey_{key_id}.p8").read_text()
    now = int(time.time())
    claims = {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"}
    return jwt.encode(claims, key, algorithm="ES256", headers={"kid": key_id})


def local_developer_id_serials() -> set[str]:
    """Serial numbers of the Developer ID Application certificates in the keychain, upper case hex."""
    pem = subprocess.run(
        ["security", "find-certificate", "-a", "-c", "Developer ID Application", "-p"],
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    serials = set()
    for block in pem.split("-----END CERTIFICATE-----"):
        if "BEGIN CERTIFICATE" not in block:
            continue
        out = subprocess.run(
            ["openssl", "x509", "-noout", "-serial"],
            input=block + "-----END CERTIFICATE-----\n",
            capture_output=True,
            text=True,
            check=True,
        ).stdout
        serials.add(out.strip().split("=", 1)[1].upper().lstrip("0"))
    return serials


def main(bundle_ids: list[str]) -> None:
    client = httpx.Client(headers={"Authorization": f"Bearer {token()}"}, timeout=60)

    def get(path: str, **params):
        response = client.get(f"{API}/{path}", params=params)
        response.raise_for_status()
        return response.json()["data"]

    serials = local_developer_id_serials()
    certificates = [
        c
        for c in get("certificates", limit=200)
        if c["attributes"]["certificateType"].startswith("DEVELOPER_ID_APPLICATION")
        and c["attributes"]["serialNumber"].upper().lstrip("0") in serials
    ]
    if not certificates:
        sys.exit("No Developer ID Application certificate in the keychain matches one on the team.")
    certificate = certificates[0]["id"]

    PROFILES.mkdir(parents=True, exist_ok=True)
    for identifier in bundle_ids:
        bundles = [
            b
            for b in get("bundleIds", **{"filter[identifier]": identifier, "limit": 200})
            if b["attributes"]["identifier"] == identifier
        ]
        if not bundles:
            sys.exit(f"{identifier} is not registered. Archive the app once with automatic signing first.")
        bundle = bundles[0]["id"]
        name = f"Tasks Developer ID {identifier}"
        for old in get("profiles", **{"filter[name]": name, "limit": 200}):
            client.delete(f"{API}/profiles/{old['id']}").raise_for_status()
        body = {
            "data": {
                "type": "profiles",
                "attributes": {"name": name, "profileType": "MAC_APP_DIRECT"},
                "relationships": {
                    "bundleId": {"data": {"type": "bundleIds", "id": bundle}},
                    "certificates": {"data": [{"type": "certificates", "id": certificate}]},
                },
            }
        }
        response = client.post(f"{API}/profiles", json=body)
        if response.is_error:
            sys.exit(f"Could not make the profile for {identifier}: {response.text}")
        attributes = response.json()["data"]["attributes"]
        path = PROFILES / f"{attributes['uuid']}.provisionprofile"
        path.write_bytes(base64.b64decode(attributes["profileContent"]))
        print(f"{identifier}\t{name}")


if __name__ == "__main__":
    main(sys.argv[1:])
