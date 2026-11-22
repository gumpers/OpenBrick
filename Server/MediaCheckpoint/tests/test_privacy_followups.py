"""Keyed refs, log redaction, and no URL sent to the classifier."""

from __future__ import annotations

import logging
import os
import stat
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "checkpoint"))

import backends  # noqa: E402
import redact  # noqa: E402
import refkey  # noqa: E402
from policy import Backend  # noqa: E402


class RefKeyTests(unittest.TestCase):
    def test_created_once_0600_and_reused(self):
        d = tempfile.mkdtemp()
        path = os.path.join(d, "sub", "ref.key")
        with self.assertLogs("still-media", level="INFO") as logs:
            key = refkey.load_or_create(path)
        self.assertEqual(len(key), 32)
        self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600)
        self.assertEqual(refkey.load_or_create(path), key)  # stable across restarts
        self.assertNotIn(key.hex(), "\n".join(logs.output))  # never logged
        for k in (key.hex()[:16], key.hex()[16:32]):
            self.assertNotIn(k, "\n".join(logs.output))

    def test_empty_or_wrong_length_key_is_repaired_once(self):
        d = tempfile.mkdtemp()
        path = os.path.join(d, "ref.key")
        open(path, "wb").close()  # what a crash mid-write would have left before
        with self.assertLogs("still-media", level="INFO") as logs:
            key = refkey.load_or_create(path)
        self.assertIn("replaced", "\n".join(logs.output))
        self.assertEqual(len(key), 32)
        self.assertEqual(refkey.load_or_create(path), key)  # repaired and stable from now on
        self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600)
        self.assertEqual([n for n in os.listdir(d) if n.endswith(".tmp")], [])  # no temp left behind

    def test_loose_mode_is_tightened(self):
        d = tempfile.mkdtemp()
        path = os.path.join(d, "ref.key")
        key = refkey.load_or_create(path)
        os.chmod(path, 0o644)
        with self.assertLogs("still-media", level="WARNING"):
            self.assertEqual(refkey.load_or_create(path), key)
        self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600)

    def test_symlink_is_refused_without_raising(self):
        d = tempfile.mkdtemp()
        target = os.path.join(d, "elsewhere")
        with open(target, "wb") as f:
            f.write(b"k" * 32)
        link = os.path.join(d, "ref.key")
        os.symlink(target, link)
        with self.assertLogs("still-media", level="WARNING") as logs:
            key = refkey.load_or_create(link)
        self.assertNotEqual(key, b"k" * 32)  # the symlinked file is never used
        self.assertIn("per-run key", "\n".join(logs.output))

    @unittest.skipIf(hasattr(os, "geteuid") and os.geteuid() == 0, "root ignores directory permissions")
    def test_unwritable_directory_falls_back_and_writes_nothing(self):
        d = tempfile.mkdtemp()
        os.chmod(d, 0o500)
        try:
            with self.assertLogs("still-media", level="WARNING") as logs:
                key = refkey.load_or_create(os.path.join(d, "ref.key"))
        finally:
            os.chmod(d, 0o700)
        self.assertEqual(len(key), 32)
        self.assertIn("per-run key", "\n".join(logs.output))
        self.assertEqual(os.listdir(d), [])
        self.assertNotIn(key.hex()[:16], "\n".join(logs.output))

    def test_refs_are_keyed(self):
        a, b = os.urandom(32), os.urandom(32)
        self.assertEqual(refkey.media_ref(a, "ext_tw_video:123"), refkey.media_ref(a, "ext_tw_video:123"))
        self.assertNotEqual(refkey.media_ref(a, "ext_tw_video:123"), refkey.media_ref(b, "ext_tw_video:123"))
        import hashlib
        unkeyed = hashlib.sha256(b"ext_tw_video:123").hexdigest()[:16]
        self.assertNotEqual(refkey.media_ref(a, "ext_tw_video:123"), unkeyed)
        self.assertRegex(refkey.media_ref(a, "x"), r"^[0-9a-f]{16}$")


class RedactTests(unittest.TestCase):
    def test_scrub_known_mitmproxy_messages(self):
        buf = "b'GET /v/t51.2885-15/dm_photo.jpg?oh=secret HTTP/1.1\\r\\nCookie: s=1'"
        self.assertEqual(redact.scrub(f"Client closed connection before completing request headers: {buf}"),
                         "Client closed connection before completing request headers: [redacted]")
        msg = "100.64.0.21:44321: Bad HTTP request line: b'GET /media/Seen.jpg?name=small HTTP/1.1'"
        out = redact.scrub(msg)
        self.assertEqual(out, "100.64.0.21:44321: Bad HTTP request line: [redacted]")
        self.assertNotIn("Seen", out)

    def test_scrub_any_request_line_and_leaves_others_alone(self):
        out = redact.scrub("something odd: POST /v1/thing?x=1 happened")
        self.assertNotIn("/v1/thing", out)
        for keep in ("TLS ok 100.64.0.21 sni=pbs.twimg.com requests=3", "canary device=device-1 status=pass",
                     "pbs.twimg.com 200", "blocked explicit device=d platform=x host=pbs.twimg.com ref=0123456789abcdef"):
            self.assertEqual(redact.scrub(keep), keep)

    def test_invalid_header_line_is_redacted(self):
        out = redact.scrub("100.64.0.21:5555: Invalid header line: b'Referer https://x.com/someone/status/1'")
        self.assertEqual(out, "100.64.0.21:5555: Invalid header line: [redacted]")

    def test_exception_text_is_redacted_but_frames_kept(self):
        redact.install()
        logger = logging.getLogger("mitmproxy.addonmanager")
        fragment = "_".join(("secret", "query", "fragment"))  # built at run time: tracebacks quote source lines
        try:
            int(f"bytestart=500&oh={fragment}")
        except ValueError as e:
            err = e
        with self.assertLogs("mitmproxy.addonmanager", level="ERROR") as logs:
            try:
                raise err
            except ValueError as e:
                logger.error(f"Addon error: {e}", exc_info=True)
        text = "\n".join(logs.output)
        self.assertNotIn("secret_query_fragment", text)
        self.assertIn("Addon error: [redacted]", text)
        self.assertIn("ValueError: [redacted]", text)
        self.assertIn("test_exception_text_is_redacted_but_frames_kept", text)  # frames kept for debugging

    def test_installed_factory_redacts_records_from_any_logger(self):
        redact.install()
        redact.install()  # idempotent
        logger = logging.getLogger("mitmproxy.proxy.server")
        with self.assertLogs("mitmproxy.proxy.server", level="INFO") as logs:
            logger.info("Client closed connection before completing request headers: %r",
                        b"GET /v/t51.2885-15/private_dm.jpg HTTP/1.1")
            logger.info("normal %s", "line")
        text = "\n".join(logs.output)
        self.assertNotIn("private_dm", text)
        self.assertIn("[redacted]", text)
        self.assertIn("normal line", text)


class NoUrlToClassifierTests(unittest.TestCase):
    def test_classify_sends_no_url(self):
        seen = {}

        def transport(url, body, headers, timeout):
            seen.update(headers)
            return 200, b'{"explicit": false, "score": 0.1, "decision": "clean"}'

        backends.classify([Backend("vit", "http://c/v1/classify")], b"bytes", "image/jpeg",
                          "https://pbs.twimg.com/media/Seen.jpg?name=small", transport=transport,
                          extra_headers={"X-Canary": "1"})
        self.assertNotIn("X-Url", seen)
        self.assertFalse(any("Seen" in str(v) or "twimg" in str(v) for v in seen.values()), seen)
        self.assertEqual(seen["X-Canary"], "1")


if __name__ == "__main__":
    unittest.main()
