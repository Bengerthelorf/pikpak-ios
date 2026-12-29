#!/usr/bin/env python3
"""Check the same two read-only DandanPlay requests as CommentService, without logging credentials."""
import base64
import hashlib
import http.client
import json
import os
import sys
import time
import urllib.parse


def fetch(path, query, app_id, secret):
    timestamp = str(int(time.time()))
    data = (app_id + timestamp + path + secret).encode()
    signature = base64.b64encode(hashlib.sha256(data).digest()).decode()
    headers = {"X-AppId": app_id, "X-Timestamp": timestamp,
               "X-Signature": signature, "Accept": "application/json"}
    url = "https://api.dandanplay.net" + path + "?" + urllib.parse.urlencode(query)
    for _ in range(4):
        target = urllib.parse.urlsplit(url)
        host = target.hostname or ""
        if (target.scheme != "https" or target.username is not None or target.password is not None
                or target.port not in (None, 443) or not host):
            sys.exit("DandanPlay returned an invalid download URL.")
        if host != "api.dandanplay.net" and not host.endswith((".dandanplay.net", ".dandanplay.com")):
            sys.exit("Unexpected DandanPlay download host " + host)
        conn = http.client.HTTPSConnection(host, timeout=16)
        try:
            conn.request("GET", urllib.parse.urlunsplit(("", "", target.path, target.query, "")), headers=headers)
            response = conn.getresponse()
            if response.status in (301, 302, 303, 307, 308) and response.getheader("Location"):
                headers = {"Accept": "application/json"}
                url = urllib.parse.urljoin(url, response.getheader("Location"))
                continue
            if response.status != 200:
                sys.exit(f"DandanPlay returned HTTP {response.status}.")
            result = json.loads(response.read((8 << 20) + 1))
            if not isinstance(result, dict) or result.get("success", True) is not True:
                code = result.get("errorCode") if isinstance(result, dict) else None
                sys.exit("DandanPlay rejected the request." + (f" Code {code}." if type(code) is int else ""))
            print("DandanPlay received JSON from " + host)
            return result
        except (http.client.HTTPException, OSError, ValueError) as error:
            sys.exit(f"DandanPlay request failed ({type(error).__name__}).")
        finally:
            conn.close()
    sys.exit("Too many DandanPlay redirects.")


def check():
    app_id = os.environ.pop("DANDANPLAY_APP_ID", "").strip()
    secret = os.environ.pop("DANDANPLAY_APP_SECRET", "").strip()
    if not app_id or not secret or not app_id.isprintable() or not secret.isprintable():
        sys.exit("Set DANDANPLAY_APP_ID and DANDANPLAY_APP_SECRET in repository secrets.")
    print("DandanPlay App ID and App Secret are configured.")
    matches = fetch("/api/v2/search/episodes", {"anime": "冰菓", "v2": "true", "episode": "1"}, app_id, secret)
    ids = [ep.get("episodeId") for anime in matches.get("animes", []) for ep in anime.get("episodes", [])]
    episode = next((n for n in ids if type(n) is int and n > 0), None)
    if not episode:
        sys.exit("DandanPlay search returned HTTP 200 without an episode for the test title.")
    print("DandanPlay episode search succeeded (HTTP 200).")
    result = fetch(f"/api/v2/comment/{episode}", {"withRelated": "true"}, app_id, secret)
    comments = result.get("comments")
    if not isinstance(comments, list) or not any(isinstance(c, dict) and c.get("p") and c.get("m") for c in comments):
        sys.exit("DandanPlay returned HTTP 200 without playable comments for the test episode.")
    print(f"DandanPlay comment request succeeded (HTTP 200, {len(comments)} rows).")


if __name__ == "__main__":
    check()
