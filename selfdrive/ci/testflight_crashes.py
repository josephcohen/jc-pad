#!/usr/bin/env python3
"""Print the newest TestFlight crash reports (testers' "share with developer"), with their logs.

Runs from .github/workflows/crashes.yml so a cloud session, which has no App Store Connect
access, can read why the app crashed for the owner. Prints to the job log only. Never fails
the job: problems are printed.

Environment: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH, BUNDLE_ID, COUNT (default 5),
LINES (log lines per crash, default 200).
"""
import json
import os
import sys
import urllib.error

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from testflight_notes import call  # noqa: E402


def main():
    count = int(os.environ.get("COUNT", "5"))
    lines = int(os.environ.get("LINES", "200"))
    try:
        apps = call("GET", f"/apps?filter[bundleId]={os.environ['BUNDLE_ID']}&fields[apps]=bundleId")["data"]
        if not apps:
            print("No app with that bundle ID")
            return
        app_id = apps[0]["id"]
        found = call("GET", f"/apps/{app_id}/betaFeedbackCrashSubmissions?sort=-createdDate&limit={count}")["data"]
    except urllib.error.HTTPError as error:
        print(f"App Store Connect said {error.code}: {error.read().decode()[:2000]}")
        return
    if not found:
        print("No crash reports shared from TestFlight.")
        return
    for crash in found:
        attributes = crash.get("attributes", {})
        print("=" * 100)
        print(json.dumps({k: attributes.get(k) for k in ("createdDate", "appPlatform", "devicePlatform", "deviceModel",
                                                           "osVersion", "buildBundleId", "comment")}, indent=1))
        try:
            log = call("GET", f"/betaFeedbackCrashSubmissions/{crash['id']}/crashLog")["data"]["attributes"].get("logText") or ""
        except urllib.error.HTTPError as error:
            print(f"(crash log: {error.code} {error.read().decode()[:500]})")
            continue
        print("\n".join(log.splitlines()[:lines]))


if __name__ == "__main__":
    main()
