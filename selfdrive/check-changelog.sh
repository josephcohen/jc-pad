#!/usr/bin/env bash
# Validates selfdrive/Changelog.json against selfdrive/build-number:
# - Valid JSON array, newest-first strictly descending build numbers
# - Top entry matches next build (current_build + 1) unless --allow-current is passed
# - Non-empty items array; every line within max length (default 140 chars)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHANGELOG="${SELFDRIVE_CHANGELOG_PATH:-$ROOT/selfdrive/Changelog.json}"
BUILD_FILE="${SELFDRIVE_BUILD_FILE:-$ROOT/selfdrive/build-number}"
MAX_LINE_LEN="${SELFDRIVE_CHANGELOG_MAX_LEN:-140}"
ALLOW_CURRENT=0

for arg in "$@"; do
  case "$arg" in
    --allow-current) ALLOW_CURRENT=1 ;;
  esac
done

python3 - "$CHANGELOG" "$BUILD_FILE" "$MAX_LINE_LEN" "$ALLOW_CURRENT" <<'PY'
import json, os, sys

changelog_path, build_file, max_len_s, allow_current_s = sys.argv[1:5]
max_len = int(max_len_s)
allow_current = allow_current_s == "1"

if not os.path.exists(build_file):
    sys.exit(f"changelog-gate: missing {build_file}")
current_build = int(open(build_file, "r", encoding="utf-8").read().strip())
expected_next = current_build + 1

if not os.path.exists(changelog_path):
    sys.exit(f"changelog-gate: missing {changelog_path}")

try:
    data = json.load(open(changelog_path, "r", encoding="utf-8"))
except Exception as exc:
    sys.exit(f"changelog-gate: invalid JSON in {changelog_path}: {exc}")

if not isinstance(data, list) or len(data) == 0:
    sys.exit("changelog-gate: Changelog.json must be a non-empty JSON array")

prev_build = None
for idx, entry in enumerate(data):
    if not isinstance(entry, dict):
        sys.exit(f"changelog-gate: entry #{idx} must be an object")
    b = entry.get("build")
    if not isinstance(b, int) or isinstance(b, bool) or b < 1:
        sys.exit(f"changelog-gate: entry #{idx} has invalid integer build: {b!r}")
    if prev_build is not None and b >= prev_build:
        sys.exit(f"changelog-gate: entries must be newest-first strictly descending (saw {b} after {prev_build})")
    prev_build = b
    items = entry.get("items")
    if not isinstance(items, list) or len(items) == 0:
        sys.exit(f"changelog-gate: Build {b} must have a non-empty 'items' array")
    for line in items:
        if not isinstance(line, str) or not line.strip():
            sys.exit(f"changelog-gate: Build {b} contains an empty changelog line")
        if len(line) > max_len:
            sys.exit(f"changelog-gate: Build {b} line exceeds {max_len} chars ({len(line)}): {line!r}")

top_build = data[0]["build"]
if allow_current:
    if top_build not in (current_build, expected_next):
        sys.exit(f"changelog-gate: top build is {top_build}, expected {current_build} or {expected_next}")
else:
    if top_build != expected_next:
        sys.exit(f"changelog-gate: top build is {top_build}, expected next build {expected_next} (current committed build is {current_build})")

print(f"changelog-gate: passed (top build {top_build}, {len(data[0]['items'])} item(s))")
PY
