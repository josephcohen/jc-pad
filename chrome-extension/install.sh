#!/bin/bash
# Installs Send to EC Pad: copies the extension and its helper out of the repo
# (so the loaded extension survives branch switches) and registers the helper
# with Chrome. Safe to run again; it updates the copy.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="${ECPAD_SEND_INSTALL_DIR:-$HOME/Library/Application Support/EC Pad Send}"
HOSTS_DIR="${ECPAD_SEND_CHROME_HOSTS_DIR:-$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts}"
HOST_NAME="com.eddie.ecpad.send"
EXTENSION_ID="plilljcbamjcbbhlijceggehmgfbkolp"

mkdir -p "$INSTALL_DIR/extension" "$INSTALL_DIR/host" "$HOSTS_DIR"
rsync -a --delete "$HERE/extension/" "$INSTALL_DIR/extension/"
rsync -a --delete "$HERE/host/" "$INSTALL_DIR/host/"

HOST_PATH="$INSTALL_DIR/host/ecpad_send_host.py"
chmod +x "$HOST_PATH"

# python3 writes the JSON so paths with spaces are quoted correctly.
/usr/bin/python3 - "$HOSTS_DIR/$HOST_NAME.json" "$HOST_NAME" "$HOST_PATH" "$EXTENSION_ID" <<'PY'
import json
import sys

manifest_path, name, host_path, extension_id = sys.argv[1:5]
with open(manifest_path, "w", encoding="utf-8") as handle:
    json.dump(
        {
            "name": name,
            "description": "Hands a PDF to EC Pad",
            "path": host_path,
            "type": "stdio",
            "allowed_origins": ["chrome-extension://%s/" % extension_id],
        },
        handle,
        indent=2,
    )
    handle.write("\n")
PY

cat <<EOF
Installed Send to EC Pad.

Extension folder:
  $INSTALL_DIR/extension

To load it in Chrome (once):
  1. Open chrome://extensions
  2. Turn on Developer mode (top right).
  3. Click Load unpacked and choose the folder above.
     In the file dialog, press Shift-Command-G (⇧⌘G) and paste the path.

If it is already loaded, click its reload button on chrome://extensions to pick up this copy.
EOF
