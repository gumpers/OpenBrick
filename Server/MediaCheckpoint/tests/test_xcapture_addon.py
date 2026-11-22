"""Capture must never change what the checkpoint sends: same response and verdict with capture
off, on, broken, unwritable, out of disk or saturated."""
from __future__ import annotations

import asyncio
import errno
import os
import sys
import tempfile
import unittest
from unittest import mock

os.environ.setdefault("CLASSIFY", "1")
os.environ.setdefault("ALLOWED_CLIENT_IPS", "100.64.0.21")
os.environ.setdefault("APPLIANCE_CONFIG", "/tmp/still-media-test-no-config.json")
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "checkpoint"))

try:
    from mitmproxy import http  # noqa: E402
    from mitmproxy.test.tflow import tflow, treq  # noqa: E402
    import addon  # noqa: E402
    import xcapture  # noqa: E402
    from verdicts import VerdictCache  # noqa: E402
    HAVE_MITMPROXY = True
except ImportError:
    HAVE_MITMPROXY = False


def post_image(body: bytes):
    flow = tflow(req=treq(host="pbs.twimg.com", path="/media/AbCdEf.jpg"),
                 resp=http.Response.make(200, body, {"Content-Type": "image/jpeg"}))
    flow.client_conn.peername = ("100.64.0.21", 44321)
    flow.client_conn.sni = "pbs.twimg.com"
    return flow


@unittest.skipUnless(HAVE_MITMPROXY, "run in the checkpoint image")
class CaptureNeverChangesDecisions(unittest.TestCase):
    def outcome(self, capture, score: float):
        original = (addon.backends.classify, addon.VERDICTS, addon.XCAPTURE)
        calls = []

        def fake(*args, **kwargs):
            calls.append(True)
            return addon.backends.Verdict(True, score, "scored", "test")

        addon.backends.classify, addon.VERDICTS, addon.XCAPTURE = fake, VerdictCache(None), capture
        try:
            flow = post_image(b"\xff\xd8 some jpeg bytes %f" % score)
            checkpoint = addon.StillMediaCheckpoint()
            checkpoint.request(flow)
            checkpoint.responseheaders(flow)
            asyncio.run(checkpoint.response(flow))
        finally:
            addon.backends.classify, addon.VERDICTS, addon.XCAPTURE = original
        r = flow.response
        return (r.status_code, sorted(r.headers.items(multi=True)), r.content, len(calls))

    def captures(self, directory):
        broken = xcapture.Capture(directory, start_thread=False, min_free_bytes=0)
        broken._queue = None
        saturated = xcapture.Capture(directory, start_thread=False, queue_size=1, min_free_bytes=0)
        saturated.offer(b"filler", "image/jpeg", 0.1, False)
        return {
            "off": xcapture.Capture(None, start_thread=False),
            "on": xcapture.Capture(directory, start_thread=False, min_free_bytes=0),
            "broken": broken,
            "unwritable": xcapture.Capture(os.path.join(directory, "missing"), start_thread=False),
            "saturated": saturated,
        }

    def test_response_and_verdict_identical_in_every_capture_state(self):
        for score in (0.9, 0.1):
            with tempfile.TemporaryDirectory() as d:
                results = {name: self.outcome(c, score) for name, c in self.captures(d).items()}
            baseline = results.pop("off")
            for name, result in results.items():
                with self.subTest(score=score, capture=name):
                    self.assertEqual(result, baseline)

    def test_disk_full_during_write_changes_nothing(self):
        with tempfile.TemporaryDirectory() as d:
            capture = xcapture.Capture(d, start_thread=False, min_free_bytes=0)
            baseline = self.outcome(xcapture.Capture(None, start_thread=False), 0.9)
            result = self.outcome(capture, 0.9)
            with mock.patch.object(xcapture.os, "write", side_effect=OSError(errno.ENOSPC, "full")):
                capture._drain_one(capture._queue.get_nowait())
            self.assertEqual(result, baseline)
            self.assertEqual(capture.status()["errors"], 1)

    def test_enabled_capture_records_the_classified_image(self):
        with tempfile.TemporaryDirectory() as d:
            capture = xcapture.Capture(d, start_thread=False, min_free_bytes=0)
            self.outcome(capture, 0.9)
            capture._drain_one(capture._queue.get_nowait())
            self.assertEqual(capture.status()["captured"], 1)

    def test_avatars_are_never_captured(self):
        with tempfile.TemporaryDirectory() as d:
            capture = xcapture.Capture(d, start_thread=False, min_free_bytes=0)
            original = addon.XCAPTURE
            addon.XCAPTURE = capture
            try:
                flow = tflow(req=treq(host="pbs.twimg.com", path="/profile_images/1/a_normal.jpg"),
                             resp=http.Response.make(200, b"avatar", {"Content-Type": "image/jpeg"}))
                flow.client_conn.peername = ("100.64.0.21", 44321)
                flow.client_conn.sni = "pbs.twimg.com"
                checkpoint = addon.StillMediaCheckpoint()
                checkpoint.request(flow)
                checkpoint.responseheaders(flow)
                asyncio.run(checkpoint.response(flow))
            finally:
                addon.XCAPTURE = original
            self.assertTrue(capture._queue.empty())


@unittest.skipUnless(HAVE_MITMPROXY, "run in the checkpoint image")
class InstagramCapture(unittest.TestCase):
    def setUp(self):
        self._switch = addon.XCAPTURE_INSTAGRAM
        addon.XCAPTURE_INSTAGRAM = True

    def tearDown(self):
        addon.XCAPTURE_INSTAGRAM = self._switch

    def test_instagram_capture_is_off_unless_switched_on(self):
        addon.XCAPTURE_INSTAGRAM = False
        with tempfile.TemporaryDirectory() as d:
            capture = xcapture.Capture(d, start_thread=False, min_free_bytes=0)
            _, rows = self.run_flow(capture, "scontent-syd2-1.cdninstagram.com", "/v/t51.2885-15/off_n.jpg",
                                    b"\xff\xd8\xff off", "image/jpeg")
            self.assertEqual(rows, [])
            _, rows = self.run_flow(capture, "pbs.twimg.com", "/media/StillOn.jpg", b"\xff\xd8\xff x", "image/jpeg")
            self.assertEqual([r["source"] for r in rows], ["x"])  # X capture unaffected
        self.assertFalse(self._switch)  # the module default is off

    def run_flow(self, capture, host, path, body, ctype, score=0.12):
        original = (addon.backends.classify, addon.VERDICTS, addon.XCAPTURE)
        addon.backends.classify = lambda *a, **k: addon.backends.Verdict(score >= 0.5, score, "scored", "test")
        addon.VERDICTS, addon.XCAPTURE = VerdictCache(None), capture
        try:
            flow = tflow(req=treq(host=host, path=path), resp=http.Response.make(200, body, {"Content-Type": ctype}))
            flow.client_conn.peername = ("100.64.0.21", 44321)
            flow.client_conn.sni = host
            checkpoint = addon.StillMediaCheckpoint()
            checkpoint.request(flow)
            checkpoint.responseheaders(flow)
            asyncio.run(checkpoint.response(flow))
        finally:
            addon.backends.classify, addon.VERDICTS, addon.XCAPTURE = original
        rows = []
        while not capture._queue.empty():
            capture._drain_one(capture._queue.get_nowait())
        index = os.path.join(capture.directory, xcapture.INDEX) if capture.directory else None
        if index and os.path.exists(index):
            import json
            with open(index) as f:
                rows = [json.loads(line) for line in f]
        return flow, rows

    def test_instagram_post_image_is_captured_as_instagram_post(self):
        with tempfile.TemporaryDirectory() as d:
            capture = xcapture.Capture(d, start_thread=False, min_free_bytes=0)
            _, rows = self.run_flow(capture, "scontent-syd2-1.cdninstagram.com",
                                    "/v/t51.29350-15/123_n.jpg?stp=dst-jpg", b"\xff\xd8\xff\xe0 ig post", "image/jpeg")
            self.assertEqual([(r["source"], r["kind"], r["device"]) for r in rows], [("instagram", "post", "device-1")])

    def test_x_rows_say_x(self):
        with tempfile.TemporaryDirectory() as d:
            capture = xcapture.Capture(d, start_thread=False, min_free_bytes=0)
            _, rows = self.run_flow(capture, "pbs.twimg.com", "/media/AbCdEf.jpg", b"\xff\xd8\xff x post", "image/jpeg")
            self.assertEqual([(r["source"], r["kind"]) for r in rows], [("x", "post")])

    def test_instagram_profile_pictures_and_video_are_never_captured(self):
        with tempfile.TemporaryDirectory() as d:
            capture = xcapture.Capture(d, start_thread=False, min_free_bytes=0)
            _, rows = self.run_flow(capture, "scontent-syd2-1.cdninstagram.com",
                                    "/v/t51.2885-19/456_n.jpg", b"\xff\xd8 avatar", "image/jpeg")
            self.assertEqual(rows, [])
            _, rows = self.run_flow(capture, "scontent.fsyd4-2.fna.fbcdn.net",
                                    "/v/t51.82787-19/789_n.jpg", b"\xff\xd8 avatar2", "image/jpeg")
            self.assertEqual(rows, [])
            _, rows = self.run_flow(capture, "scontent.cdninstagram.com", "/o1/v/t16/f2/m69/clip.mp4",
                                    b"\x00\x00\x00\x18ftypisom video", "video/mp4")
            self.assertEqual(rows, [])

    def test_instagram_capture_never_changes_the_response(self):
        with tempfile.TemporaryDirectory() as d:
            on = xcapture.Capture(d, start_thread=False, min_free_bytes=0)
            off = xcapture.Capture(None, start_thread=False)
            args = ("scontent-syd2-1.cdninstagram.com", "/v/t51.29350-15/999_n.jpg", b"\xff\xd8\xff same", "image/jpeg")
            for score in (0.12, 0.95):  # an allowed image and a blocked one
                a, rows = self.run_flow(on, *args, score=score)
                b, _ = self.run_flow(off, *args, score=score)
                self.assertEqual((a.response.status_code, a.response.content), (b.response.status_code, b.response.content))
            self.assertEqual(len(rows), 1)  # captured once (duplicate bytes the second time)

    def test_only_allowlisted_instagram_post_classes_are_captured(self):
        jpeg = b"\xff\xd8\xff\xe0 bytes "
        cases = [
            ("scontent-syd2-1.cdninstagram.com", "/v/t51.2885-15/1_n.jpg", True),
            ("scontent.fsyd4-2.fna.fbcdn.net", "/v/t51.29350-15/2_n.jpg", True),
            ("SCONTENT-SYD2-1.CDNINSTAGRAM.COM", "/V/T51.2885-15/3_N.JPG", True),           # case-insensitive
            ("scontent-syd2-1.cdninstagram.com", "/v/t51.2885-19/4_n.jpg", False),        # profile picture
            ("scontent.fsyd4-2.fna.fbcdn.net", "/v/t51.82787-19/5_n.jpg", False),         # profile picture
            ("scontent-syd2-1.cdninstagram.com", "/v/t51.71878-15/6_n.jpg", False),       # reel cover (from video)
            ("scontent.fsyd4-2.fna.fbcdn.net", "/v/t39.30808-1/7_n.jpg", False),          # Facebook profile/cover
            ("scontent.fsyd4-2.fna.fbcdn.net", "/v/t1.6435-1/8_n.jpg", False),            # Facebook
            ("scontent.fsyd4-2.fna.fbcdn.net", "/t51.2885-15/9_n.jpg", False),            # fbcdn without /v/t51.
        ]
        for i, (host, path, want) in enumerate(cases):
            with tempfile.TemporaryDirectory() as d:
                capture = xcapture.Capture(d, start_thread=False, min_free_bytes=0)
                _, rows = self.run_flow(capture, host, path, jpeg + bytes([i]), "image/jpeg")
                self.assertEqual(len(rows), 1 if want else 0, (host, path))

    def test_bytes_must_really_be_a_still_image(self):
        path = "/v/t51.2885-15/10_n.jpg"
        host = "scontent-syd2-1.cdninstagram.com"
        gif = b"GIF89a animated"
        mp4_as_jpeg = b"\x00\x00\x00\x18ftypisom not an image"
        anim_webp = b"RIFF\x00\x00\x00\x00WEBPVP8X" + bytes([0, 0, 0, 0]) + bytes([0x02]) + b"\x00" * 20
        apng = b"\x89PNG\r\n\x1a\n\x00\x00\x00\x08acTL animated"
        for body, ct in ((gif, "image/gif"), (mp4_as_jpeg, "image/jpeg"), (anim_webp, "image/webp"),
                         (apng, "image/png"), (b"\xff\xd8\xff jpeg", "application/octet-stream"),
                         (b"\xff\xd8\xff jpeg", "Video/mp4")):
            with tempfile.TemporaryDirectory() as d:
                capture = xcapture.Capture(d, start_thread=False, min_free_bytes=0)
                _, rows = self.run_flow(capture, host, path, body, ct)
                self.assertEqual(rows, [], (body[:12], ct))
        still_webp = b"RIFF\x00\x00\x00\x00WEBPVP8 " + b"\x00" * 20
        with tempfile.TemporaryDirectory() as d:
            capture = xcapture.Capture(d, start_thread=False, min_free_bytes=0)
            _, rows = self.run_flow(capture, host, path, still_webp, "image/webp")
            self.assertEqual([r["ct"] for r in rows], ["image/webp"])


@unittest.skipUnless(HAVE_MITMPROXY, "run in the checkpoint image")
class CaptureClientTests(unittest.TestCase):
    def test_capture_clients_parse_and_rows_carry_the_client(self):
        self.assertEqual(addon._capture_clients("1.1.1.1=phone, 2.2.2.2=scroller,3.3.3.3=tablet,bad,=x"),
                         {"1.1.1.1": "phone", "2.2.2.2": "scroller"})
        original = addon.CAPTURE_CLIENTS
        addon.CAPTURE_CLIENTS = {"100.64.0.21": "scroller"}
        try:
            with tempfile.TemporaryDirectory() as d:
                capture = xcapture.Capture(d, start_thread=False, min_free_bytes=0)
                rows = InstagramCapture.run_flow(InstagramCapture(), capture, "pbs.twimg.com", "/media/ClientRow.jpg",
                                                 b"\xff\xd8\xff client", "image/jpeg")[1]
        finally:
            addon.CAPTURE_CLIENTS = original
        self.assertEqual([(r["source"], r["client"]) for r in rows], [("x", "scroller")])

    def test_ig_class_metric_is_aggregate(self):
        before = dict(addon.METRICS.ig_classes)
        switch = addon.XCAPTURE_INSTAGRAM
        addon.XCAPTURE_INSTAGRAM = True
        try:
            with tempfile.TemporaryDirectory() as d:
                capture = xcapture.Capture(d, start_thread=False, min_free_bytes=0)
                InstagramCapture.run_flow(InstagramCapture(), capture, "scontent-syd2-1.cdninstagram.com",
                                          "/v/t51.2885-19/avatar_n.jpg", b"\xff\xd8\xff a", "image/jpeg")
                InstagramCapture.run_flow(InstagramCapture(), capture, "scontent-syd2-1.cdninstagram.com",
                                          "/v/t51.2885-15/post_n.jpg", b"\xff\xd8\xff p", "image/jpeg")
        finally:
            addon.XCAPTURE_INSTAGRAM = switch
        got = {k: v - before.get(k, 0) for k, v in addon.METRICS.ig_classes.items() if v != before.get(k, 0)}
        self.assertEqual(got, {("t51.2885-19", "no"): 1, ("t51.2885-15", "yes"): 1})
        text = addon.METRICS.prometheus(["x"], "t")
        self.assertIn('still_ig_image_class_total{asset_class="t51.2885-15",captured="yes"}', text)
        self.assertNotIn("post_n", text)


@unittest.skipUnless(HAVE_MITMPROXY, "run in the checkpoint image")
class InstagramBlockLogging(unittest.TestCase):
    def test_instagram_blocks_never_log_a_url_even_at_reporting_urls(self):
        import dataclasses
        dev = dataclasses.replace(addon.POLICY.device_for_ip("100.64.0.21"), reporting="urls")
        url = "https://scontent-syd2-1.cdninstagram.com/v/t51.2885-15/secret_dm_photo.jpg?oh=abc"
        with self.assertLogs("still-media", level="INFO") as logs:
            addon.StillMediaCheckpoint()._report_block(dev, "instagram", "scontent-syd2-1.cdninstagram.com",
                                                      None, url, "explicit")
        line = "\n".join(logs.output)
        self.assertNotIn("secret_dm_photo", line)
        self.assertNotIn("url=", line)
        self.assertRegex(line, r"ref=[0-9a-f]{16}")

    def test_x_blocks_never_log_a_url_either(self):
        import dataclasses
        for level in ("urls", "keys"):
            dev = dataclasses.replace(addon.POLICY.device_for_ip("100.64.0.21"), reporting=level)
            with self.assertLogs("still-media", level="INFO") as logs:
                addon.StillMediaCheckpoint()._report_block(dev, "x", "pbs.twimg.com", None,
                                                          "https://pbs.twimg.com/media/SeenThis.jpg", "explicit")
            line = "\n".join(logs.output)
            self.assertNotIn("SeenThis", line, level)
            self.assertNotIn("url=", line, level)
            self.assertRegex(line, r"ref=[0-9a-f]{16}")

    def test_env_policy_defaults_to_keys(self):
        self.assertEqual(addon.policy_mod.from_env({"ALLOWED_CLIENT_IPS": "100.64.0.1"}).devices["device-1"].reporting,
                         "keys")

    def test_none_and_counts_stay_silent_for_instagram(self):
        import dataclasses
        for level in ("none", "counts"):
            dev = dataclasses.replace(addon.POLICY.device_for_ip("100.64.0.21"), reporting=level)
            with self.assertLogs("still-media", level="INFO") as logs:
                addon.log.info("marker")
                addon.StillMediaCheckpoint()._report_block(dev, "instagram", "h", None, "https://h/p.jpg", "explicit")
            self.assertNotIn("p.jpg", "\n".join(logs.output))


if __name__ == "__main__":
    unittest.main()
