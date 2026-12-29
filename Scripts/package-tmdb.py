#!/usr/bin/env python3
"""Add a build-only TMDB credential to an unsigned IPA, never to source or logs."""
import argparse
import http.client
import json
import os
from pathlib import Path
import re
import sys
import urllib.parse
from zipfile import ZipFile, ZIP_DEFLATED

ENTRY = "Payload/PikPak.app/TMDB.token"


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
    with ZipFile(path, "a") as archive:
        if ENTRY in archive.namelist() or "Payload/PikPak.app/PikPak" not in archive.namelist():
            sys.exit("Expected a fresh unsigned PikPak archive without a TMDB credential.")
        archive.writestr(ENTRY, token.encode("ascii"), compress_type=ZIP_DEFLATED)
    with ZipFile(path) as archive:
        if archive.read(ENTRY) != token.encode("ascii"):
            sys.exit("Could not verify the packaged TMDB credential.")
    print("Packaged the configured TMDB credential.")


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
