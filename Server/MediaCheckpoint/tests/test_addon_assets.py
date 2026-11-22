"""Regression tests for X CDN asset routing in the real mitmproxy addon."""

from __future__ import annotations

import asyncio
import os
import sys
import unittest

os.environ.setdefault("CLASSIFY", "1")
os.environ.setdefault("ALLOWED_CLIENT_IPS", "100.64.0.21")
os.environ.setdefault("APPLIANCE_CONFIG", "/tmp/still-media-test-no-config.json")
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "checkpoint"))

try:
    from mitmproxy import http  # noqa: E402
    from mitmproxy.test.tflow import tflow, treq  # noqa: E402
    import addon  # noqa: E402
    from verdicts import VerdictCache  # noqa: E402
    HAVE_MITMPROXY = True
except ImportError:
    HAVE_MITMPROXY = False


def flow_for(path: str, content_type: str = "image/jpeg"):
    flow = tflow(
        req=treq(host="pbs.twimg.com", path=path),
        resp=http.Response.make(200, b"not a body", {"Content-Type": content_type}),
    )
    flow.client_conn.peername = ("100.64.0.21", 44321)
    flow.client_conn.sni = "pbs.twimg.com"
    return flow


def video_flow(path: str, body: bytes):
    flow = tflow(
        req=treq(host="video.twimg.com", path=path),
        resp=http.Response.make(200, body, {"Content-Type": "video/mp4"}),
    )
    flow.client_conn.peername = ("100.64.0.21", 44321)
    flow.client_conn.sni = "video.twimg.com"
    return flow


@unittest.skipUnless(HAVE_MITMPROXY, "run in the checkpoint image")
class XAssetRoutingTests(unittest.TestCase):
    def test_avatar_is_streamed_without_classifier_or_buffering(self):
        checkpoint = addon.StillMediaCheckpoint()
        flow = flow_for("/profile_images/123/avatar_normal.jpg")
        called = []
        original = addon.backends.classify

        def fake(*args, **kwargs):
            called.append(True)
            return addon.backends.Verdict(True, 0.9, "scored", "test")

        addon.backends.classify = fake
        try:
            checkpoint.request(flow)
            checkpoint.responseheaders(flow)
            asyncio.run(checkpoint.response(flow))
        finally:
            addon.backends.classify = original
        self.assertTrue(flow.response.stream)
        self.assertIsNone(flow.response.headers.get("X-Still-Media"))
        self.assertFalse(called)

    def test_post_image_still_reaches_classifier(self):
        checkpoint = addon.StillMediaCheckpoint()
        called = []
        original = addon.backends.classify

        def fake(*args, **kwargs):
            called.append(True)
            return addon.backends.Verdict(True, 0.9, "scored", "test")

        addon.backends.classify = fake
        try:
            flow = flow_for("/media/AbCd.jpg")
            checkpoint.request(flow)
            checkpoint.responseheaders(flow)
            asyncio.run(checkpoint.response(flow))
        finally:
            addon.backends.classify = original
        self.assertEqual(called, [True])
        self.assertEqual(flow.response.headers.get("X-Still-Media"), "blocked")
        self.assertEqual(flow.response.headers.get("Content-Type"), "image/png")
        self.assertEqual(flow.response.content[:24],
                         b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x01\x40\x00\x00\x00\xb4")

    def test_one_high_video_segment_does_not_stop_playback(self):
        checkpoint = addon.StillMediaCheckpoint()
        original = addon.backends.classify
        original_cache = addon.VERDICTS
        addon.backends.classify = lambda *args, **kwargs: addon.backends.Verdict(True, 0.9, "scored", "test")
        addon.VERDICTS = VerdictCache(None)
        try:
            path = "/ext_tw_video/991234/pu/vid/avc1/0/3000/720x1280/v.m4s"
            same_window = "/ext_tw_video/991234/pu/vid/avc1/0/3000/320x568/v.m4s"
            next_window = "/ext_tw_video/991234/pu/vid/avc1/3000/6000/720x1280/v.m4s"
            for segment, request_path, expected in (
                (b"segment-one", path, "allow"),
                (b"segment-two", same_window, "allow"),
                (b"segment-three", next_window, "blocked"),
            ):
                flow = video_flow(request_path, segment)
                checkpoint.request(flow)
                checkpoint.responseheaders(flow)
                asyncio.run(checkpoint.response(flow))
                self.assertEqual(flow.response.headers.get("X-Still-Media"), expected)
        finally:
            addon.backends.classify = original
            addon.VERDICTS = original_cache

    def test_positive_thumbnail_preblocks_its_video(self):
        checkpoint = addon.StillMediaCheckpoint()
        original = addon.backends.classify
        original_cache = addon.VERDICTS
        addon.backends.classify = lambda *args, **kwargs: addon.backends.Verdict(True, 0.9, "scored", "test")
        addon.VERDICTS = VerdictCache(None)
        try:
            thumb = flow_for("/ext_tw_video_thumb/991235/pu/img/a.jpg")
            checkpoint.request(thumb)
            checkpoint.responseheaders(thumb)
            asyncio.run(checkpoint.response(thumb))
            self.assertEqual(thumb.response.headers.get("X-Still-Media"), "blocked")
            video = video_flow("/ext_tw_video/991235/pu/vid/avc1/0/0/720x1280/v.m4s", b"video")
            video.response = None
            checkpoint.request(video)
            self.assertEqual(video.response.status_code, 403)
        finally:
            addon.backends.classify = original
            addon.VERDICTS = original_cache


if __name__ == "__main__":
    unittest.main()
