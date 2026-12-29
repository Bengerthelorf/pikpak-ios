#!/usr/bin/env python3
"""Embed TMDB and DandanPlay credentials in the public IPA without printing them."""
import argparse
import http.client
import json
import os
from pathlib import Path
import re
import sys
import urllib.parse
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

TMDB = "Payload/PikPak.app/TMDB.token"
DANDAN = "Payload/PikPak.app/DandanPlay.json"


def credential():
    token = os.environ.pop("TMDB_API_READ_TOKEN", "").strip()
    if token.lower().startswith("bearer "):
        token = token[7:].strip()
    if not re.fullmatch(r"[A-Za-z0-9._~+/=-]{32,4096}", token):
        sys.exit("Set TMDB_API_READ_TOKEN to a TMDB read token or v3 API key.")
    return token


def check_service(token):
    # Connect only to the official API. Do not follow redirects, print response
    # content or surface exception strings that could contain a request URL.
    connection = http.client.HTTPSConnection("api.themoviedb.org", timeout=12)
    try:
        path = "/3/configuration"
        headers = {"Accept": "application/json"}
        if re.fullmatch(r"[0-9a-fA-F]{32}", token):
            path += "?" + urllib.parse.urlencode({"api_key": token})
        else:
            headers["Authorization"] = "Bearer " + token
        connection.request("GET", path, headers=headers)
        response = connection.getresponse()
        if response.status == 200 and isinstance(json.loads(response.read(262144))["images"], dict):
            print("TMDB configuration request succeeded (HTTP 200).")
        elif response.status == 401:
            sys.exit("TMDB rejected the configured credential (HTTP 401). Check the repository secret.")
        else:
            print(f"::warning::TMDB configuration could not be verified (HTTP {response.status}).")
    except (OSError, http.client.HTTPException, ValueError, KeyError, TypeError):
        print("::warning::Unable to verify the TMDB configuration from this build host.")
    finally:
        connection.close()


def package(path, token):
    config = {"appId": os.environ.pop("DANDANPLAY_APP_ID", "").strip(),
              "appSecret": os.environ.pop("DANDANPLAY_APP_SECRET", "").strip()}
    if not all(v and v.isprintable() and len(v) <= 4096 for v in config.values()):
        sys.exit("Set DANDANPLAY_APP_ID and DANDANPLAY_APP_SECRET in repository secrets.")
    entries = {TMDB: token.encode("ascii"), DANDAN: json.dumps(config).encode()}
    with ZipFile(path, "a") as archive:
        names = archive.namelist()
        if set(entries).intersection(names) or "Payload/PikPak.app/PikPak" not in names:
            sys.exit("Expected a fresh unsigned PikPak archive without embedded credentials.")
        # Match the app's resource permissions even if the installer owns
        # the bundle and the sandbox runs under a different user.
        timestamp = archive.getinfo("Payload/PikPak.app/Info.plist").date_time
        for name, data in entries.items():
            resource = ZipInfo(name, timestamp)
            resource.create_system = 3
            resource.external_attr = 0o100644 << 16
            archive.writestr(resource, data, compress_type=ZIP_DEFLATED)
    with ZipFile(path) as archive:
        if not all(archive.read(name) == data and archive.getinfo(name).external_attr >> 16 == 0o100644
                   for name, data in entries.items()):
            sys.exit("Could not verify the packaged credentials.")
    print("Verified both packaged provider credentials against the repository secrets.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path, nargs="?")
    parser.add_argument("--check-service", action="store_true")
    args = parser.parse_args()
    value = credential()
    if args.check_service:
        check_service(value)
    if args.ipa:
        package(args.ipa, value)
    elif not args.check_service:
        parser.error("Specify an IPA or --check-service.")
