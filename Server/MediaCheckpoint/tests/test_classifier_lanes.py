"""Classifier lanes: video never holds every inference slot, and video decode is bounded."""

from __future__ import annotations

import os
import sys
import threading
import time
import unittest

sys.path.insert(0, os.environ.get("CLASSIFIER_DIR", os.path.join(os.path.dirname(__file__), "..", "classifier")))

from lanes import Lanes, Stages  # noqa: E402


def hold(lanes: Lanes, video: bool, gate: threading.Event, live: dict, lock: threading.Lock,
         key: str, decode: bool = True) -> None:
    st = Stages()
    with lanes.video(video, st):
        if decode:
            with lock:
                live[key + "_decode"] = live.get(key + "_decode", 0) + 1
                live["max_" + key + "_decode"] = max(live.get("max_" + key + "_decode", 0), live[key + "_decode"])
            gate.wait(5)
            with lock:
                live[key + "_decode"] -= 1
        with lanes.infer(st):
            gate.wait(5)


class LanesTests(unittest.TestCase):
    def test_video_lane_is_below_total(self):
        self.assertEqual(Lanes(3, 2).video_max, 2)
        self.assertEqual(Lanes(3, 5).video_max, 2)   # capped to leave a slot for images
        self.assertEqual(Lanes(1, 1).video_max, 1)   # nothing to reserve with one slot
        self.assertEqual(Lanes(4, 0).video_max, 1)

    def test_video_decode_is_bounded_and_an_image_still_gets_a_slot(self):
        lanes = Lanes(3, 2)
        gate = threading.Event()
        live: dict = {}
        lock = threading.Lock()
        videos = [threading.Thread(target=hold, args=(lanes, True, gate, live, lock, "video")) for _ in range(8)]
        for t in videos:
            t.start()
        deadline = time.monotonic() + 3
        while live.get("max_video_decode", 0) < 2 and time.monotonic() < deadline:
            time.sleep(0.01)
        time.sleep(0.1)
        self.assertEqual(live.get("max_video_decode"), 2)  # 8 videos, at most 2 decoding at once
        # Every video holder is parked; an image must still get decode and a slot at once.
        st = Stages()
        t0 = time.monotonic()
        with lanes.video(False, st), lanes.infer(st):
            pass
        self.assertLess(time.monotonic() - t0, 0.2)
        gate.set()
        for t in videos:
            t.join(5)
        self.assertEqual(live.get("max_video_decode"), 2)

    def test_images_alone_can_use_every_slot(self):
        lanes = Lanes(3, 2)
        gate = threading.Event()
        inside = []
        lock = threading.Lock()

        def image():
            with lanes.infer(Stages()):
                with lock:
                    inside.append(1)
                gate.wait(5)

        threads = [threading.Thread(target=image) for _ in range(3)]
        for t in threads:
            t.start()
        time.sleep(0.2)
        self.assertEqual(len(inside), 3)
        gate.set()
        for t in threads:
            t.join(5)

    def test_stages_record_where_time_went(self):
        st = Stages()
        time.sleep(0.02)
        st.mark("decode")
        st.mark("infer")
        self.assertGreaterEqual(st.ms["decode"], 15)
        self.assertIn("infer", st.ms)
        self.assertRegex(st.text(), r"^decode=\d+ infer=\d+$")


try:
    import service  # needs the classifier's dependencies (fastapi, Pillow, numpy)
    HAVE_SERVICE = True
except ImportError:
    HAVE_SERVICE = False


@unittest.skipUnless(HAVE_SERVICE, "requires the classifier dependencies")
class ServiceLaneTests(unittest.TestCase):
    """The HTTP handler with extract/combine replaced: lanes, gate, stages_ms, release on errors."""

    def setUp(self):
        import asyncio
        self.asyncio = asyncio
        self.orig = (service.extract, service.combine)
        self.live = {"video": 0, "max_video": 0}
        self.lock = threading.Lock()

        def extract(media, ctype, **kw):
            kind = "image" if ctype.startswith("image/") else "video"
            if kind == "video":
                with self.lock:
                    self.live["video"] += 1
                    self.live["max_video"] = max(self.live["max_video"], self.live["video"])
                time.sleep(0.05)
                with self.lock:
                    self.live["video"] -= 1
            if media == b"boom":
                raise RuntimeError("decoder crashed")
            from frames import Frames
            return Frames(["frame"], kind)

        service.extract = extract
        service.combine = lambda members, backbones, images, is_image: {"score": 0.1}
        self.app = service.make_app([], {}, {"model": "test"})
        self.endpoint = next(r.endpoint for r in self.app.routes if getattr(r, "path", "") == "/v1/classify")

    def tearDown(self):
        service.extract, service.combine = self.orig

    def call(self, body: bytes, ctype: str):
        from starlette.requests import Request
        sent = {"done": False}

        async def receive():
            if sent["done"]:
                return {"type": "http.disconnect"}
            sent["done"] = True
            return {"type": "http.request", "body": body, "more_body": False}

        scope = {"type": "http", "method": "POST", "path": "/v1/classify", "query_string": b"",
                 "headers": [(b"x-content-type", ctype.encode())]}
        return self.endpoint(Request(scope, receive))

    def test_stages_in_response_and_video_bounded_under_concurrency(self):
        async def burst():
            return await self.asyncio.gather(*[self.call(b"v%d" % i, "video/mp4") for i in range(8)],
                                             *[self.call(b"i%d" % i, "image/jpeg") for i in range(4)])

        results = self.asyncio.run(burst())
        self.assertLessEqual(self.live["max_video"], service.Lanes(service.MAX_CONCURRENT,
                                                                   service.VIDEO_MAX_CONCURRENT).video_max)
        for r in results:
            self.assertIn("stages_ms", r)
            self.assertIn("infer", r["stages_ms"])
        self.assertEqual({r["kind"] for r in results}, {"video", "image"})

    def test_untyped_and_octet_stream_bodies_use_the_video_lane(self):
        for ctype in ("", "application/octet-stream"):
            r = self.asyncio.run(self.call(b"x", ctype))
            self.assertIn("queue", r["stages_ms"], ctype)  # only the video lane marks "queue"

    def test_decoder_crash_releases_the_lane(self):
        with self.assertRaises(RuntimeError):
            self.asyncio.run(self.call(b"boom", "video/mp4"))
        # If the lane leaked, these would hang; each completes.
        for i in range(service.VIDEO_MAX_CONCURRENT + 2):
            r = self.asyncio.run(self.call(b"ok%d" % i, "video/mp4"))
            self.assertEqual(r["kind"], "video")


if __name__ == "__main__":
    unittest.main()
