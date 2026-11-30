"""Tests for host/ecpad_send_host.py. Run with:

    /usr/bin/python3 -m unittest discover -s chrome-extension/test -p 'host_test.py' -v

Each test runs the helper as Chrome would: a subprocess fed one framed message.
The opener is a stub that records its argument, so EC Pad is never launched.
"""

import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

HOST = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "host", "ecpad_send_host.py")
PDF_BYTES = b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n1 0 obj<<>>endobj\ntrailer<<>>\n%%EOF\n"


def frame(payload):
    body = payload if isinstance(payload, bytes) else json.dumps(payload).encode("utf-8")
    return struct.pack("<I", len(body)) + body


class HostTest(unittest.TestCase):
    def setUp(self):
        # The helper only accepts files under HOME, so the fake HOME has to
        # live inside the real one (macOS temp folders are outside it).
        caches = os.path.expanduser("~/Library/Caches")
        os.makedirs(caches, exist_ok=True)
        self.home = os.path.realpath(tempfile.mkdtemp(prefix="ecpad-send-test-", dir=caches))
        self.addCleanup(shutil.rmtree, self.home, True)
        self.record = os.path.join(self.home, "opened.txt")
        self.log = os.path.join(self.home, "Logs", "ECPadSend.log")
        self.opener = self.write_opener(exit_code=0)

    def write_opener(self, exit_code):
        path = os.path.join(self.home, "opener-%d.sh" % exit_code)
        with open(path, "w") as handle:
            handle.write('#!/bin/sh\nprintf "%%s" "$1" > "%s"\nexit %d\n' % (self.record, exit_code))
        os.chmod(path, 0o755)
        return path

    def make_file(self, name, content=PDF_BYTES):
        path = os.path.join(self.home, name)
        with open(path, "wb") as handle:
            handle.write(content)
        return path

    def run_host(self, stdin, opener=None):
        env = dict(os.environ)
        env.update(
            HOME=self.home,
            ECPAD_SEND_OPENER=opener or self.opener,
            ECPAD_SEND_LOG=self.log,
        )
        result = subprocess.run(
            [sys.executable, HOST, "chrome-extension://plilljcbamjcbbhlijceggehmgfbkolp/"],
            input=stdin,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=env,
            timeout=30,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        out = result.stdout
        self.assertGreaterEqual(len(out), 4)
        (length,) = struct.unpack("<I", out[:4])
        self.assertEqual(len(out), 4 + length, "stdout must hold exactly one framed reply")
        return json.loads(out[4:].decode("utf-8"))

    def opened(self):
        if not os.path.exists(self.record):
            return None
        with open(self.record) as handle:
            return handle.read()

    def assert_refused(self, reply):
        self.assertIs(reply["ok"], False)
        self.assertIsInstance(reply["error"], str)
        self.assertTrue(reply["error"])
        self.assertIsNone(self.opened(), "the opener must not run")

    # ---- the good path ----

    def test_valid_pdf_is_opened(self):
        path = self.make_file("Deck one.pdf")
        reply = self.run_host(frame({"path": path}))
        self.assertEqual(reply, {"ok": True})
        self.assertEqual(self.opened(), path)

    def test_uppercase_extension_is_accepted(self):
        path = self.make_file("DECK.PDF")
        self.assertEqual(self.run_host(frame({"path": path})), {"ok": True})

    def test_log_line_is_written(self):
        path = self.make_file("Logged.pdf")
        self.run_host(frame({"path": path}))
        self.run_host(frame({"path": "relative.pdf"}))
        with open(self.log) as handle:
            lines = handle.read().splitlines()
        self.assertEqual(len(lines), 2)
        first = lines[0].split("\t")
        self.assertEqual(first[1:], ["ok", "Logged.pdf"])
        second = lines[1].split("\t")
        self.assertEqual(second[1:3], ["error", "relative.pdf"])
        self.assertTrue(second[3])

    def test_unwritable_log_does_not_break_reply(self):
        blocker = self.make_file("not-a-folder", b"x")
        self.log = os.path.join(blocker, "ECPadSend.log")
        path = self.make_file("Still.pdf")
        self.assertEqual(self.run_host(frame({"path": path})), {"ok": True})

    # ---- refusals ----

    def test_path_must_be_a_string(self):
        self.assert_refused(self.run_host(frame({"path": 42})))
        self.assert_refused(self.run_host(frame({})))
        self.assert_refused(self.run_host(frame(["not", "an", "object"])))

    def test_relative_path(self):
        self.assert_refused(self.run_host(frame({"path": "Deck.pdf"})))

    def test_missing_file(self):
        self.assert_refused(self.run_host(frame({"path": os.path.join(self.home, "gone.pdf")})))

    def test_folder_named_like_a_pdf(self):
        folder = os.path.join(self.home, "folder.pdf")
        os.mkdir(folder)
        self.assert_refused(self.run_host(frame({"path": folder})))

    def test_non_pdf_name(self):
        path = self.make_file("deck.html")
        self.assert_refused(self.run_host(frame({"path": path})))

    def test_wrong_magic_bytes(self):
        path = self.make_file("login.pdf", b"<!DOCTYPE html><html>sign in</html>")
        self.assert_refused(self.run_host(frame({"path": path})))

    def test_path_outside_home(self):
        self.assert_refused(self.run_host(frame({"path": "/etc/hosts"})))

    def test_symlink_pointing_outside_home(self):
        link = os.path.join(self.home, "sneaky.pdf")
        os.symlink("/etc/hosts", link)
        self.assert_refused(self.run_host(frame({"path": link})))

    def test_too_large(self):
        path = self.make_file("huge.pdf", b"%PDF-")
        with open(path, "r+b") as handle:
            handle.truncate(200 * 1024 * 1024 + 1)  # sparse, so this is cheap
        self.assert_refused(self.run_host(frame({"path": path})))

    def test_failing_opener(self):
        path = self.make_file("Deck.pdf")
        reply = self.run_host(frame({"path": path}), opener=self.write_opener(exit_code=1))
        self.assertEqual(reply, {"ok": False, "error": "EC Pad couldn't be opened."})

    def test_malformed_json(self):
        self.assert_refused(self.run_host(frame(b"{not json")))

    def test_oversized_length(self):
        # Declares 2 MB but sends a few bytes: refused before any read.
        self.assert_refused(self.run_host(struct.pack("<I", 2 * 1024 * 1024) + b"{}"))

    def test_empty_and_truncated_input(self):
        self.assert_refused(self.run_host(b""))
        self.assert_refused(self.run_host(struct.pack("<I", 100) + b'{"path"'))


if __name__ == "__main__":
    unittest.main()
