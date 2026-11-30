#!/usr/bin/env python3
"""Write a build's Changelog lines into TestFlight's "What to Test", for iPhone and Mac.

Runs after the upload (.github/workflows/ship.yml, job "TestFlight notes"). Waits for each
platform's build to appear in App Store Connect, then creates or updates its en-US beta
build localization. Never fails the pipeline: notes are a courtesy, so problems are printed
and the script exits 0.

Environment: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH, BUILD, BUNDLE_ID, CHANGELOG (path).
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request

import jwt

API = "https://api.appstoreconnect.apple.com/v1"


def token():
    with open(os.environ["ASC_KEY_PATH"]) as f:
        key = f.read()
    now = int(time.time())
    return jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 1200, "aud": "appstoreconnect-v1"},
                      key, algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})


def call(method, path, body=None):
    request = urllib.request.Request(API + path, method=method, data=json.dumps(body).encode() if body else None,
                                     headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=60) as response:
        text = response.read().decode()
        return json.loads(text) if text else {}


def notes(path, build):
    with open(path) as f:
        entries = json.load(f)
    entry = next((e for e in entries if e.get("build") == build), None)
    if not entry:
        return None
    return "\n".join("• " + line for line in (entry.get("items") or entry.get("changes") or []))[:3900]


def find_build(app_id, build, platform, minutes=25):
    deadline = time.time() + minutes * 60
    while time.time() < deadline:
        found = call("GET", f"/builds?filter[app]={app_id}&filter[version]={build}"
                            f"&filter[preReleaseVersion.platform]={platform}&limit=5")["data"]
        if found:
            return found[0]["id"]
        time.sleep(30)
    return None


def set_notes(build_id, text):
    existing = call("GET", f"/builds/{build_id}/betaBuildLocalizations")["data"]
    mine = next((loc for loc in existing if loc["attributes"].get("locale") == "en-US"), None)
    if mine:
        call("PATCH", f"/betaBuildLocalizations/{mine['id']}",
             {"data": {"type": "betaBuildLocalizations", "id": mine["id"], "attributes": {"whatsNew": text}}})
    else:
        call("POST", "/betaBuildLocalizations",
             {"data": {"type": "betaBuildLocalizations", "attributes": {"locale": "en-US", "whatsNew": text},
                       "relationships": {"build": {"data": {"type": "builds", "id": build_id}}}}})


def main():
    build = int(os.environ["BUILD"])
    text = notes(os.environ["CHANGELOG"], build)
    if not text:
        print(f"No Changelog entry for build {build}; nothing to write.")
        return
    try:
        apps = call("GET", f"/apps?filter[bundleId]={os.environ['BUNDLE_ID']}")["data"]
        if not apps:
            print("No App Store Connect app for the bundle ID.")
            return
        for platform in ("IOS", "MAC_OS"):
            build_id = find_build(apps[0]["id"], build, platform)
            if not build_id:
                print(f"{platform}: build {build} did not appear in time; notes not written.")
                continue
            set_notes(build_id, text)
            print(f"{platform}: What to Test written for build {build}.")
    except urllib.error.HTTPError as e:
        print(f"App Store Connect answered {e.code}: {e.read().decode()[:300]}")
    except Exception as e:  # never fail the release over notes
        print(f"Notes not written: {e}")


if __name__ == "__main__":
    main()
    sys.exit(0)
