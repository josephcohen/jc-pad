#!/bin/bash
# Runs install.sh against temp folders and checks what it wrote.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="$(mktemp -d)/EC Pad Send"
HOSTS_DIR="$(mktemp -d)/Native Hosts"
cleanup() { rm -rf "$(dirname "$INSTALL_DIR")" "$(dirname "$HOSTS_DIR")"; }
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

run_install() {
  ECPAD_SEND_INSTALL_DIR="$INSTALL_DIR" ECPAD_SEND_CHROME_HOSTS_DIR="$HOSTS_DIR" \
    bash "$HERE/../install.sh" > "$(dirname "$INSTALL_DIR")/out.txt"
}

run_install
grep -q "$INSTALL_DIR/extension" "$(dirname "$INSTALL_DIR")/out.txt" || fail "output does not name the extension folder"

for f in manifest.json background.js lib.js icons/icon-16.png icons/icon-32.png icons/icon-48.png icons/icon-128.png; do
  [[ -f "$INSTALL_DIR/extension/$f" ]] || fail "missing extension/$f"
done
HOST_PATH="$INSTALL_DIR/host/ecpad_send_host.py"
[[ -f "$HOST_PATH" ]] || fail "missing host"
[[ -x "$HOST_PATH" ]] || fail "host is not executable"

MANIFEST="$HOSTS_DIR/com.eddie.ecpad.send.json"
[[ -f "$MANIFEST" ]] || fail "missing native host manifest"
/usr/bin/python3 - "$MANIFEST" "$HOST_PATH" <<'PY' || fail "native host manifest is wrong"
import json, sys
manifest_path, host_path = sys.argv[1:3]
with open(manifest_path) as handle:
    data = json.load(handle)
assert data["name"] == "com.eddie.ecpad.send", data["name"]
assert data["path"] == host_path, data["path"]
assert data["type"] == "stdio", data["type"]
assert data["allowed_origins"] == ["chrome-extension://plilljcbamjcbbhlijceggehmgfbkolp/"], data["allowed_origins"]
PY

# Re-running updates the copy and removes files that are gone from the source.
touch "$INSTALL_DIR/extension/stale.js"
run_install
[[ ! -e "$INSTALL_DIR/extension/stale.js" ]] || fail "re-install kept a stale file"
[[ -x "$HOST_PATH" ]] || fail "host is not executable after re-install"

echo "install_test: all checks passed"
