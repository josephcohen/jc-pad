#!/usr/bin/env python3
"""Print, read-only, what App Store Connect knows about JC Pad's signing: certificates,
the app's provisioning profiles (type, state, expiry, which certificates), and the latest Mac
builds. For a cloud session diagnosing "The provisioning profile is invalid" on the Mac
(owner, build 23). Never fails the job; changes nothing.

Environment: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH, BUNDLE_ID.
"""
import json
import os
import sys
import urllib.error

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from testflight_notes import call  # noqa: E402


def show(title, rows):
    print("=" * 100)
    print(title)
    for r in rows:
        print(json.dumps(r))


def main():
    bundle = os.environ["BUNDLE_ID"]
    try:
        certs = call("GET", "/certificates?limit=100&fields[certificates]=certificateType,displayName,name,platform,expirationDate")["data"]
        show("Certificates", [{"id": c["id"], **c["attributes"]} for c in certs])

        ids = call("GET", f"/bundleIds?filter[identifier]={bundle}&limit=10")["data"]
        for b in ids:
            a = b["attributes"]
            print("=" * 100)
            print(f"Bundle ID {a.get('identifier')} platform={a.get('platform')} id={b['id']}")
            caps = call("GET", f"/bundleIds/{b['id']}/bundleIdCapabilities")["data"]
            print("Capabilities:", [c["attributes"].get("capabilityType") for c in caps])
            linked = call("GET", f"/bundleIds/{b['id']}/relationships/profiles?limit=200")["data"]
            print("Profiles linked to it:", [x["id"] for x in linked])
            for x in linked:
                try:
                    pr = call("GET", f"/profiles/{x['id']}?include=certificates")
                except urllib.error.HTTPError as error:
                    print(json.dumps({"profile_id": x["id"], "error": error.code}))
                    continue
                pa = pr["data"]["attributes"]
                certs_of = [{"id": c["id"], "type": c["attributes"].get("certificateType"), "name": c["attributes"].get("displayName"),
                             "expires": c["attributes"].get("expirationDate")} for c in pr.get("included", []) if c["type"] == "certificates"]
                print(json.dumps({"profile_id": x["id"], "profile": pa.get("name"), "type": pa.get("profileType"),
                                  "state": pa.get("profileState"), "platform": pa.get("platform"), "created": pa.get("createdDate"),
                                  "expires": pa.get("expirationDate"), "uuid": pa.get("uuid"), "certificates": certs_of}))
        print("=" * 100)
        print("All profiles on the account (any app):")
        for pr in call("GET", "/profiles?limit=200&fields[profiles]=name,profileType,profileState,createdDate,expirationDate")["data"]:
            print(json.dumps({"id": pr["id"], **pr["attributes"]}))

        apps = call("GET", f"/apps?filter[bundleId]={bundle}")["data"]
        if apps:
            builds = call("GET", f"/builds?filter[app]={apps[0]['id']}&filter[preReleaseVersion.platform]=MAC_OS"
                                 f"&sort=-uploadedDate&limit=5&fields[builds]=version,uploadedDate,processingState,expired,expirationDate")["data"]
            show("Latest Mac builds", [b["attributes"] for b in builds])
    except urllib.error.HTTPError as error:
        print(f"App Store Connect said {error.code}: {error.read().decode()[:2000]}")


if __name__ == "__main__":
    main()
