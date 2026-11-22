"""Classifier load shaping: known-undecodable media skips the classifier, and
video calls run in their own capped pool so images never queue behind them."""

from __future__ import annotations

import asyncio
import dataclasses
import os
import struct
import sys
import threading
import time
import unittest

os.environ.setdefault("CLASSIFY", "1")
os.environ.setdefault("ALLOWED_CLIENT_IPS", "100.64.0.21")
os.environ.setdefault("APPLIANCE_CONFIG", "/tmp/still-media-test-no-config.json")
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "checkpoint"))

import media  # noqa: E402

try:
    from mitmproxy import http  # noqa: E402
    from mitmproxy.test.tflow import tflow, treq  # noqa: E402
    import addon  # noqa: E402
    HAVE_MITMPROXY = True
except ImportError:
    HAVE_MITMPROXY = False


def box(typ: bytes, payload: bytes = b"") -> bytes:
    return struct.pack(">I", 8 + len(payload)) + typ + payload


def init_with(*handlers: bytes) -> bytes:
    traks = b"".join(box(b"trak", box(b"mdia", box(b"hdlr", b"\0" * 8 + h + b"\0" * 12))) for h in handlers)
    return box(b"ftyp", b"iso6") + box(b"moov", box(b"mvhd", b"\0" * 20) + traks)


SEGMENT = box(b"styp", b"msdh") + box(b"moof", b"\0" * 16) + box(b"mdat", b"frames")


class AudioInitTests(unittest.TestCase):
    def test_handlers_and_audio_only(self):
        self.assertEqual(media.mp4_handlers(init_with(b"soun")), {b"soun"})
        self.assertEqual(media.mp4_handlers(init_with(b"vide", b"soun")), {b"vide", b"soun"})
        self.assertTrue(media.is_audio_only_init(init_with(b"soun")))
        self.assertFalse(media.is_audio_only_init(init_with(b"vide")))
        self.assertFalse(media.is_audio_only_init(init_with(b"vide", b"soun")))  # muxed: has frames
        self.assertFalse(media.is_audio_only_init(None))
        self.assertFalse(media.is_audio_only_init(b""))
        self.assertFalse(media.is_audio_only_init(b"ftyp no handlers at all"))
        self.assertEqual(media.mp4_kind(init_with(b"soun")), "init")
        self.assertEqual(media.mp4_kind(SEGMENT), "segment")

    def test_ts_is_recognised_even_mid_packet(self):
        packets = b"".join(b"\x47" + bytes([i % 256]) * 187 for i in range(4))
        self.assertTrue(media.looks_like_ts(packets))
        self.assertTrue(media.looks_like_ts(packets[50:]))  # a range starting mid-packet
        self.assertFalse(media.looks_like_ts(b"raw mdat bytes" * 100))
        self.assertFalse(media.looks_like_ts(b"\x47" * 10))


def media_flow(host: str, path: str, body: bytes, ctype: str = "video/mp4", ip: str = "100.64.0.21",
               content_range: str = ""):
    flow = tflow(req=treq(host=host, path=path))
    flow.client_conn.peername = (ip, 44321)
    flow.client_conn.sni = host
    headers = {"Content-Type": ctype}
    if content_range:
        headers["Content-Range"] = content_range
    flow.response = http.Response.make(200, body, headers)
    return flow


@unittest.skipUnless(HAVE_MITMPROXY, "run in the checkpoint image")
class ClassifierSkipTests(unittest.TestCase):
    def setUp(self):
        self.calls: list[str] = []
        self.original = addon.backends.classify

        def fake(chain, body, ct, url, **kw):
            self.calls.append(ct)
            return addon.backends.Verdict(explicit=False, score=0.01, decision="clean", backend="vit")

        addon.backends.classify = fake
        addon.VERDICTS._mem.clear()
        self.cp = addon.StillMediaCheckpoint()
        # Skips are taken only while a backend in the chain reports healthy.
        self.cp._backend_health = {"vit": {"ok": True}}

    def tearDown(self):
        addon.backends.classify = self.original

    def run_flow(self, flow):
        self.cp.request(flow)
        if flow.response is None or flow.response.headers.get("X-Still-Media") not in {"blocked", "probe"}:
            asyncio.run(self.cp.response(flow))
        return flow

    def test_headerless_later_range_is_not_sent_and_follows_the_device_rule(self):
        path = "/o1/v/t2/f2/m367/AQnohead.mp4?bytestart=500000&byteend=999999"
        flow = self.run_flow(media_flow("scontent.cdninstagram.com", path, b"raw mdat bytes, no header"))
        self.assertEqual(self.calls, [])
        self.assertEqual(flow.response.status_code, 200)  # default undecodable mode: pass
        strict = self.strict()
        original = addon.POLICY.device_for_ip
        addon.POLICY.device_for_ip = lambda ip: strict
        try:
            flow = self.run_flow(media_flow("scontent.cdninstagram.com", path, b"raw mdat bytes, no header"))
        finally:
            addon.POLICY.device_for_ip = original
        self.assertEqual(self.calls, [])
        self.assertEqual(flow.response.status_code, 403)  # strict: blocked, as the classifier's answer would be

    def test_first_range_and_header_known_ranges_still_go_to_the_classifier(self):
        header = box(b"ftyp", b"isom") + box(b"moov", b"HDR" + b"\0" * 40)
        first = header + struct.pack(">I", 1 << 20) + b"mdat" + b"frames"
        path = "/o1/v/t2/f2/m367/AQwithhead.mp4"
        self.run_flow(media_flow("scontent.cdninstagram.com", path + "?bytestart=0&byteend=999", first))
        self.run_flow(media_flow("scontent.cdninstagram.com", path + "?bytestart=500000&byteend=999999", b"raw"))
        self.assertEqual(len(self.calls), 2)

    def test_unknown_range_start_is_still_classified(self):
        # No bytestart and no Content-Range: not provably a later range, so not skipped.
        self.run_flow(media_flow("scontent.cdninstagram.com", "/o1/v/t2/f2/m367/AQwhole.mp4", b"\x1aE\xdf\xa3webm"))
        self.assertEqual(len(self.calls), 1)

    def test_audio_only_segment_is_passed_without_a_classifier_call(self):
        base = "/o1/v/t2/f2/m78/AQaudio.mp4"
        self.run_flow(media_flow("scontent.cdninstagram.com", base, init_with(b"soun")))
        flow = self.run_flow(media_flow("scontent.cdninstagram.com", base, SEGMENT))
        self.assertEqual(self.calls, [])
        self.assertEqual(flow.response.status_code, 200)

    def strict(self):
        dev = addon.POLICY.device_for_ip("100.64.0.21")
        return dataclasses.replace(dev, undecodable="block")

    def test_outage_means_no_skip_so_the_fail_mode_applies(self):
        self.cp._backend_health = {"vit": {"ok": False}}
        addon.backends.classify = lambda *a, **k: (self.calls.append("call"), None)[1]  # every backend down
        flow = self.run_flow(media_flow("scontent.cdninstagram.com",
                                        "/o1/v/t2/f2/m367/AQoutage.mp4?bytestart=500000&byteend=999999", b"raw"))
        self.assertEqual(self.calls, ["call"])
        self.assertEqual(flow.response.status_code, 403)  # fail_mode closed, as before this change
        base = "/o1/v/t2/f2/m78/AQoutageaudio.mp4"
        self.run_flow(media_flow("scontent.cdninstagram.com", base, init_with(b"soun")))
        flow = self.run_flow(media_flow("scontent.cdninstagram.com", base, SEGMENT))
        self.assertEqual(self.calls, ["call", "call"])
        self.assertEqual(flow.response.status_code, 403)

    def test_unknown_health_means_no_skip(self):
        self.cp._backend_health = {}
        self.run_flow(media_flow("scontent.cdninstagram.com", "/o1/v/t2/f2/m367/AQnohealth.mp4?bytestart=9&byteend=99", b"raw"))
        self.assertEqual(len(self.calls), 1)

    def test_ts_range_is_never_skipped(self):
        ts = b"".join(b"\x47" + b"\x00" * 187 for _ in range(4))[30:]
        self.run_flow(media_flow("scontent.cdninstagram.com", "/o1/v/t2/f2/m367/AQts.mp4?bytestart=9000&byteend=99999", ts))
        self.assertEqual(len(self.calls), 1)

    def test_audio_passes_even_on_a_strict_device(self):
        base = "/o1/v/t2/f2/m78/AQstrictaudio.mp4"
        original = addon.POLICY.device_for_ip
        strict = self.strict()
        addon.POLICY.device_for_ip = lambda ip: strict
        try:
            self.run_flow(media_flow("scontent.cdninstagram.com", base, init_with(b"soun")))
            flow = self.run_flow(media_flow("scontent.cdninstagram.com", base, SEGMENT))
        finally:
            addon.POLICY.device_for_ip = original
        self.assertEqual(self.calls, [])
        self.assertEqual(flow.response.status_code, 200)  # audio is never "undecodable_blocked"

    def test_queue_expiry_counts_as_an_outage(self):
        original = addon.CLASSIFY_QUEUE_MAX_SEC
        addon.CLASSIFY_QUEUE_MAX_SEC = -1.0
        try:
            flow = self.run_flow(media_flow("pbs.twimg.com", "/media/expired.jpg", b"\xff\xd8\xff img", "image/jpeg"))
        finally:
            addon.CLASSIFY_QUEUE_MAX_SEC = original
        self.assertEqual(self.calls, [])  # never called
        self.assertEqual(flow.response.headers.get("X-Still-Media"), "blocked")  # fail closed
        self.assertGreaterEqual(addon.METRICS.skipped["queue-expired"], 1)

    def test_muxed_init_with_sound_and_video_is_still_classified(self):
        base = "/o1/v/t2/f2/m78/AQmuxed.mp4"
        self.run_flow(media_flow("scontent.cdninstagram.com", base, init_with(b"soun", b"vide")))
        self.run_flow(media_flow("scontent.cdninstagram.com", base, SEGMENT))
        self.assertEqual(self.calls, ["video/mp4"])

    def test_later_range_is_not_skipped_when_an_init_is_known_for_the_media(self):
        base = "/o1/v/t2/f2/m367/AQinitknown.mp4"
        self.run_flow(media_flow("scontent.cdninstagram.com", base, init_with(b"vide")))
        self.run_flow(media_flow("scontent.cdninstagram.com", base + "?bytestart=500000&byteend=999999", b"raw bytes"))
        self.assertEqual(self.calls, ["video/mp4"])

    def test_skips_are_counted_in_metrics(self):
        before = dict(addon.METRICS.skipped)
        self.run_flow(media_flow("scontent.cdninstagram.com", "/o1/v/t2/f2/m367/AQcount.mp4?bytestart=9&byteend=99", b"raw"))
        base = "/o1/v/t2/f2/m78/AQcountaudio.mp4"
        self.run_flow(media_flow("scontent.cdninstagram.com", base, init_with(b"soun")))
        self.run_flow(media_flow("scontent.cdninstagram.com", base, SEGMENT))
        self.assertEqual(addon.METRICS.skipped["no-header"], before.get("no-header", 0) + 1)
        self.assertEqual(addon.METRICS.skipped["audio"], before.get("audio", 0) + 1)
        text = addon.METRICS.prometheus(["x", "instagram"], "t")
        self.assertIn('still_classifier_skipped_total{reason="no-header"}', text)
        self.assertIn('still_classifier_skipped_total{reason="audio"}', text)

    def test_video_segment_with_video_init_is_still_classified(self):
        base = "/o1/v/t2/f2/m78/AQvideo.mp4"
        self.run_flow(media_flow("scontent.cdninstagram.com", base, init_with(b"vide")))
        self.run_flow(media_flow("scontent.cdninstagram.com", base, SEGMENT))
        self.assertEqual(self.calls, ["video/mp4"])


@unittest.skipUnless(HAVE_MITMPROXY, "run in the checkpoint image")
class PoolTests(unittest.TestCase):
    def test_response_sends_video_to_the_video_pool_and_images_to_the_image_pool(self):
        used: list[str] = []
        real = addon._IMAGE_POOL

        class Recording:
            """Records which pool was asked, then runs the work on a real pool."""
            def __init__(self, name):
                self.name = name

            def submit(self, fn, *a, **k):
                used.append(self.name)
                return real.submit(fn, *a, **k)

        original = (addon._IMAGE_POOL, addon._VIDEO_POOL, addon.backends.classify)
        addon.backends.classify = lambda *a, **k: addon.backends.Verdict(
            explicit=False, score=0.01, decision="clean", backend="vit")
        addon._IMAGE_POOL, addon._VIDEO_POOL = Recording("image"), Recording("video")
        try:
            cp = addon.StillMediaCheckpoint()
            for flow in (media_flow("pbs.twimg.com", "/media/pool.jpg", b"\xff\xd8\xff img", "image/jpeg"),
                         media_flow("video.twimg.com", "/ext_tw_video/4242/pu/vid/avc1/0/3000/720x1280/p.mp4", b"vid")):
                cp.request(flow)
                asyncio.run(cp.response(flow))
        finally:
            addon._IMAGE_POOL, addon._VIDEO_POOL, addon.backends.classify = original
        self.assertEqual(used, ["image", "video"])

    def test_video_pool_is_capped_and_never_delays_an_image(self):
        release = threading.Event()
        started = {"video": 0}
        lock = threading.Lock()

        def slow_video():
            with lock:
                started["video"] += 1
            release.wait(5)

        futures = [addon._VIDEO_POOL.submit(slow_video) for _ in range(addon.VIDEO_CLASSIFY_CONCURRENCY + 3)]
        deadline = time.monotonic() + 3
        while started["video"] < addon.VIDEO_CLASSIFY_CONCURRENCY and time.monotonic() < deadline:
            time.sleep(0.01)
        time.sleep(0.1)
        self.assertEqual(started["video"], addon.VIDEO_CLASSIFY_CONCURRENCY)  # capped, the rest queued
        t0 = time.monotonic()
        self.assertEqual(addon._IMAGE_POOL.submit(lambda: "image").result(timeout=2), "image")
        self.assertLess(time.monotonic() - t0, 0.5)
        release.set()
        for f in futures:
            f.result(timeout=5)


if __name__ == "__main__":
    unittest.main()
