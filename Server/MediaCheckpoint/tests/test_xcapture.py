"""Opt-in X evaluation capture: off by default, never raises, never blocks, stops at its cap."""
from __future__ import annotations

import errno
import json
import os
import stat
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "checkpoint"))
import xcapture  # noqa: E402


class CaptureTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        os.chmod(self.dir, 0o700)

    def tearDown(self):
        os.chmod(self.dir, 0o700)
        self.tmp.cleanup()

    def cap(self, **kw):
        # The disk floor is tested on its own; elsewhere it mustn't depend on the test machine's disk.
        kw.setdefault("min_free_bytes", 0)
        return xcapture.Capture(self.dir, start_thread=False, **kw)

    def test_off_by_default(self):
        with mock.patch.dict(os.environ, {}, clear=True):
            c = xcapture.Capture.from_env()
        self.assertFalse(c.enabled)
        c.offer(b"x", "image/jpeg", 0.9, True)
        self.assertEqual(c.status()["captured"], 0)
        self.assertEqual(os.listdir(self.dir), [], "off writes nothing, not even the marker")

    def test_unwritable_or_missing_folder_stays_off_without_raising(self):
        for path in (os.path.join(self.dir, "missing"), "/dev/null"):
            c = xcapture.Capture(path, start_thread=False)
            self.assertFalse(c.enabled)
            c.offer(b"x", "image/jpeg", 0.1, False)
        if os.geteuid() != 0:
            os.chmod(self.dir, 0o500)
            self.assertFalse(xcapture.Capture(self.dir, start_thread=False).enabled)

    def test_write_is_private_and_indexed_without_urls(self):
        c = self.cap()
        c.write(b"\xff\xd8image", "image/jpeg", 0.71234567, True, 1_700_000_000, "device-1", "thumbnail")
        files = sorted(os.listdir(self.dir))
        self.assertEqual(len(files), 3)
        self.assertIn(xcapture.MARKER, files)
        for name in files:
            self.assertEqual(stat.S_IMODE(os.stat(os.path.join(self.dir, name)).st_mode), 0o600, name)
        with open(os.path.join(self.dir, xcapture.INDEX)) as f:
            row = json.loads(f.read())
        self.assertEqual(set(row), {"sha256", "file", "ct", "bytes", "captured_at", "score", "explicit", "device", "kind",
                                    "source", "client"})
        self.assertEqual((row["device"], row["kind"]), ("device-1", "thumbnail"))
        self.assertEqual(row["score"], 0.71235)
        self.assertTrue(row["file"].startswith(row["sha256"]) and row["file"].endswith(".jpg"))

    def test_duplicates_are_stored_once(self):
        c = self.cap()
        c.write(b"same", "image/png", 0.1, False, 1)
        c.write(b"same", "image/png", 0.1, False, 2)
        self.assertEqual(c.status()["captured"], 1)
        self.assertEqual(c.status()["duplicates"], 1)
        self.assertEqual(xcapture.Capture(self.dir, start_thread=False).status()["items"], 1, "index reloads")

    def test_cap_stops_capture_without_rotating(self):
        c = self.cap(max_items=2)
        for i in range(4):
            c.write(f"img{i}".encode(), "image/jpeg", 0.2, False, i)
        s = c.status()
        self.assertTrue(s["capped"])
        self.assertEqual(s["captured"], 2)
        self.assertEqual(s["items"], 2)
        self.assertEqual(len([n for n in os.listdir(self.dir) if n not in (xcapture.INDEX, xcapture.MARKER)]), 2,
                         "nothing rotated out")
        c.offer(b"more", "image/jpeg", 0.2, False)
        self.assertGreaterEqual(c.status()["skipped_capped"], 1)
        self.assertTrue(xcapture.Capture(self.dir, max_items=2, start_thread=False).capped, "cap survives a restart")

    def test_byte_cap(self):
        c = self.cap(max_bytes=10)
        c.write(b"123456", "image/jpeg", 0.2, False, 1)
        c.write(b"7890123", "image/jpeg", 0.2, False, 2)
        self.assertTrue(c.capped)
        self.assertEqual(c.status()["captured"], 1)

    def test_full_queue_drops_and_counts(self):
        c = self.cap(queue_size=1)
        c.offer(b"a", "image/jpeg", 0.1, False)
        c.offer(b"b", "image/jpeg", 0.1, False)
        c.offer(b"c", "image/jpeg", 0.1, False)
        self.assertEqual(c.status()["dropped_full_queue"], 2)

    def test_full_disk_is_counted_never_raised_by_the_worker(self):
        c = self.cap()
        with mock.patch.object(xcapture.os, "write", side_effect=OSError(errno.ENOSPC, "No space left")):
            with self.assertRaises(OSError):
                c.write(b"x", "image/jpeg", 0.1, False, 1)
            c._drain_one((b"y", "image/jpeg", 0.1, False, 1))  # the worker's own step
        self.assertEqual(c.status()["errors"], 1)
        self.assertEqual(c.status()["captured"], 0)

    def test_source_fields_are_bounded(self):
        c = self.cap()
        c.write(b"a", "image/jpeg", 0.1, False, 1, "x" * 100, "something-else")
        with open(os.path.join(self.dir, xcapture.INDEX)) as f:
            row = json.loads(f.read())
        self.assertEqual((row["device"], row["kind"], row["source"]), (None, None, None))

    def test_source_is_x_or_instagram_or_null(self):
        c = self.cap()
        for i, source in enumerate(("x", "instagram", "tiktok", "", None, "X")):
            c.write(f"img{i}".encode(), "image/jpeg", 0.1, False, i, "device-1", "post", source)
        with open(os.path.join(self.dir, xcapture.INDEX)) as f:
            got = [json.loads(line)["source"] for line in f]
        self.assertEqual(got, ["x", "instagram", None, None, None, None])

    def test_client_is_phone_desktop_scroller_or_null(self):
        c = self.cap()
        for i, client in enumerate(("phone", "scroller", "desktop", "tablet", None, "")):
            c.write(f"cl{i}".encode(), "image/jpeg", 0.1, False, i, "device-1", "post", "x", client)
        with open(os.path.join(self.dir, xcapture.INDEX)) as f:
            got = [json.loads(line)["client"] for line in f]
        self.assertEqual(got, ["phone", "scroller", "desktop", None, None, None])

    def test_offer_carries_the_source_to_the_worker(self):
        c = self.cap()
        c.offer(b"ig", "image/webp", 0.2, False, "device-1", "post", "instagram")
        c._drain_one(c._queue.get_nowait())
        with open(os.path.join(self.dir, xcapture.INDEX)) as f:
            row = json.loads(f.read())
        self.assertEqual((row["source"], row["kind"], row["ct"]), ("instagram", "post", "image/webp"))

    def test_free_disk_floor_stops_writes_without_raising(self):
        c = self.cap()
        c.min_free_bytes = 1 << 62  # more than any disk has
        c.write(b"a", "image/jpeg", 0.1, False, 1)
        c.offer(b"b", "image/jpeg", 0.1, False)
        c._drain_one(c._queue.get_nowait())
        s = c.status()
        self.assertEqual(s["captured"], 0)
        self.assertEqual(s["skipped_low_disk"], 2)
        self.assertEqual(s["errors"], 0)
        self.assertNotIn(xcapture.INDEX, os.listdir(self.dir))
        c.min_free_bytes = 0
        c.write(b"c", "image/jpeg", 0.1, False, 1)
        self.assertEqual(c.status()["captured"], 1, "capture resumes once space is back")

    def test_defaults_are_the_approved_caps(self):
        with mock.patch.dict(os.environ, {"XCAPTURE_DIR": self.dir}, clear=True):
            c = xcapture.Capture.from_env()
        self.assertEqual((c.max_items, c.max_bytes, c.min_free_bytes), (20000, 10 << 30, 50 << 30))

    def test_offer_never_raises(self):
        c = self.cap()
        c._queue = None  # anything broken inside
        c.offer(b"x", "image/jpeg", 0.1, False)
        self.assertEqual(c.status()["errors"], 1)


if __name__ == "__main__":
    unittest.main()
