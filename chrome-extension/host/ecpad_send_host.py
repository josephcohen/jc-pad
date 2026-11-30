#!/usr/bin/python3
"""Native messaging helper for the Send to EC Pad Chrome extension.

Chrome starts this once per message. It reads one framed JSON message
{"path": "<absolute path>"}, checks the file is a PDF in the user's home,
opens it with EC Pad and replies {"ok": true} or {"ok": false, "error": "..."}.

Stdlib only; runs on the system Python 3.9. Nothing but the reply goes to stdout,
because Chrome reads stdout as the message channel.
"""

import datetime
import json
import os
import struct
import subprocess
import sys

MAX_MESSAGE_BYTES = 1024 * 1024
MAX_PDF_BYTES = 200 * 1024 * 1024  # EC Pad's own limit for an added file
DEFAULT_OPENER = ["/usr/bin/open", "-b", "com.eddie.ecpad"]
OPEN_TIMEOUT_SECONDS = 30


class Refusal(Exception):
    """A problem to report back to the extension in plain words."""


def read_exact(stream, count):
    data = b""
    while len(data) < count:
        chunk = stream.read(count - len(data))
        if not chunk:
            break
        data += chunk
    return data


def read_message(stream):
    header = read_exact(stream, 4)
    if len(header) != 4:
        raise Refusal("The message from Chrome was empty.")
    (length,) = struct.unpack("<I", header)
    if length > MAX_MESSAGE_BYTES:
        raise Refusal("The message from Chrome was too large.")
    body = read_exact(stream, length)
    if len(body) != length:
        raise Refusal("The message from Chrome was cut short.")
    try:
        return json.loads(body.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        raise Refusal("The message from Chrome wasn't valid JSON.")


def write_message(stream, payload):
    body = json.dumps(payload).encode("utf-8")
    stream.write(struct.pack("<I", len(body)))
    stream.write(body)
    stream.flush()


def is_inside(path, folder):
    try:
        return os.path.commonpath([path, folder]) == folder
    except ValueError:
        return False


def checked_pdf_path(message):
    """Returns the resolved path of a PDF that is safe to open, or raises Refusal."""
    path = message.get("path") if isinstance(message, dict) else None
    if not isinstance(path, str) or not path:
        raise Refusal("No file path was given.")
    if not os.path.isabs(path):
        raise Refusal("The file path isn't a full path.")
    real = os.path.realpath(path)
    home = os.path.realpath(os.path.expanduser("~"))
    if not is_inside(real, home):
        raise Refusal("The file isn't in your home folder.")
    if not os.path.isfile(real):
        raise Refusal("The file isn't there.")
    if not real.lower().endswith(".pdf"):
        raise Refusal("The file's name doesn't end in .pdf.")
    try:
        with open(real, "rb") as handle:
            magic = handle.read(5)
        size = os.path.getsize(real)
    except OSError:
        raise Refusal("The file couldn't be read.")
    if magic != b"%PDF-":
        raise Refusal("The file isn't a PDF.")
    if size > MAX_PDF_BYTES:
        raise Refusal("The PDF is larger than 200 MB, which is more than EC Pad takes.")
    return real


def open_in_ecpad(path):
    override = os.environ.get("ECPAD_SEND_OPENER")
    command = [override, path] if override else DEFAULT_OPENER + [path]
    try:
        result = subprocess.run(
            command,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=OPEN_TIMEOUT_SECONDS,
        )
    except (OSError, subprocess.SubprocessError):
        raise Refusal("EC Pad couldn't be opened.")
    if result.returncode != 0:
        raise Refusal("EC Pad couldn't be opened.")


def log(outcome, path, error):
    """Appends one line per run. Logging must never stop the reply."""
    try:
        log_path = os.environ.get("ECPAD_SEND_LOG") or os.path.expanduser(
            "~/Library/Logs/ECPadSend.log"
        )
        folder = os.path.dirname(log_path)
        if folder:
            os.makedirs(folder, exist_ok=True)
        stamp = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
        name = os.path.basename(path) if isinstance(path, str) else ""
        line = "\t".join([stamp, outcome, name, error or ""]).rstrip("\t")
        with open(log_path, "a", encoding="utf-8") as handle:
            handle.write(line.replace("\n", " ") + "\n")
    except Exception:
        pass


def main():
    raw_path = None
    try:
        message = read_message(sys.stdin.buffer)
        if isinstance(message, dict):
            raw_path = message.get("path")
        path = checked_pdf_path(message)
        open_in_ecpad(path)
        reply = {"ok": True}
    except Refusal as refusal:
        reply = {"ok": False, "error": str(refusal)}
    except Exception:
        reply = {"ok": False, "error": "The EC Pad helper ran into a problem."}
    log("ok" if reply["ok"] else "error", raw_path, reply.get("error"))
    write_message(sys.stdout.buffer, reply)
    return 0


if __name__ == "__main__":
    sys.exit(main())
