#!/usr/bin/env bash
# Changelog gate. selfdrive/Changelog.json must be a JSON array, newest first, with strictly
# descending build numbers; its top entry must be the build about to ship (CURRENT_PROJECT_VERSION
# in apple/project.yml plus one); every entry needs at least one item; every item is one plain
# line of at most 140 characters.
#
#   check-changelog.sh            the top entry must be the next build
#   check-changelog.sh --current  the top entry must be the current build (after a ship)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$ROOT" "${1:-}" <<'PY'
import json, re, sys, datetime
root, mode = sys.argv[1], sys.argv[2]
spec = open(f"{root}/apple/project.yml", encoding="utf-8").read()
m = re.search(r'CURRENT_PROJECT_VERSION:\s*"(\d+)"', spec)
if not m: sys.exit("changelog: no CURRENT_PROJECT_VERSION in apple/project.yml")
current = int(m.group(1))
want = current if mode == "--current" else current + 1
try:
    builds = json.load(open(f"{root}/selfdrive/Changelog.json", encoding="utf-8"))
except Exception as e:
    sys.exit(f"changelog: selfdrive/Changelog.json is not valid JSON: {e}")
if not isinstance(builds, list) or not builds: sys.exit("changelog: empty")
prev = None
for b in builds:
    n = b.get("build")
    if not isinstance(n, int): sys.exit(f"changelog: entry without an integer build: {b}")
    if prev is not None and n >= prev: sys.exit(f"changelog: build {n} is not below {prev} (newest first)")
    prev = n
    try: datetime.date.fromisoformat(b.get("date", ""))
    except ValueError: sys.exit(f"changelog: build {n} has no yyyy-MM-dd date")
    items = b.get("items")
    if not isinstance(items, list) or not items: sys.exit(f"changelog: build {n} has no items")
    for line in items:
        if not isinstance(line, str) or not line.strip(): sys.exit(f"changelog: build {n} has an empty item")
        if len(line) > 140: sys.exit(f"changelog: build {n} has a line over 140 characters: {line[:60]}…")
        if "\n" in line: sys.exit(f"changelog: build {n} has a line with a line break")
if builds[0]["build"] != want:
    sys.exit(f"changelog: the newest entry is build {builds[0]['build']}; expected {want}")
print(f"changelog: ok (build {want})")
PY
