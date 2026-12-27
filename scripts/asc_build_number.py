#!/usr/bin/env python3
"""Print the next free build number for the app, using the App Store Connect API (read-only).

Needs ASC_KEY_ID, ASC_ISSUER_ID and ASC_PRIVATE_KEY_PATH in the environment.
Uses only the standard library and openssl.
"""
import base64, json, os, subprocess, sys, time, urllib.request

APP_ID = "6744857333"


def b64(raw):
    return base64.urlsafe_b64encode(raw).rstrip(b"=")


def raw_signature(der):
    """Convert openssl's DER signature to the 64-byte form a JWT needs."""
    pos = 2 if der[1] < 128 else 3
    out = b""
    for _ in range(2):
        size = der[pos + 1]
        out += int.from_bytes(der[pos + 2:pos + 2 + size], "big").to_bytes(32, "big")
        pos += 2 + size
    return out


def token():
    now = int(time.time())
    header = {"alg": "ES256", "kid": os.environ["ASC_KEY_ID"], "typ": "JWT"}
    claims = {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}
    message = b64(json.dumps(header).encode()) + b"." + b64(json.dumps(claims).encode())
    der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", os.environ["ASC_PRIVATE_KEY_PATH"]],
                         input=message, capture_output=True, check=True).stdout
    return (message + b"." + b64(raw_signature(der))).decode()


def main():
    url = f"https://api.appstoreconnect.apple.com/v1/builds?filter[app]={APP_ID}&sort=-uploadedDate&limit=50"
    request = urllib.request.Request(url, headers={"Authorization": "Bearer " + token()})
    with urllib.request.urlopen(request, timeout=30) as response:
        builds = json.load(response)["data"]
    numbers = [int(b["attributes"]["version"]) for b in builds if b["attributes"]["version"].isdigit()]
    if not numbers:
        sys.exit("No numeric build numbers found")
    print(max(numbers) + 1)


if __name__ == "__main__":
    main()
