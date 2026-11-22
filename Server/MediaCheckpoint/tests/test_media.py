"""Unit tests for checkpoint/media.py. Run: python3 -m unittest discover -s tests"""

import os
import struct
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "checkpoint"))

from media import (byte_range, is_audio_path, media_key, mp4_header, mp4_kind,
                   path_shape, resolution, should_classify_media,
                   video_segment_window)  # noqa: E402


def box(typ: bytes, payload: bytes = b"") -> bytes:
    return struct.pack(">I", 8 + len(payload)) + typ + payload


class MediaKeyTests(unittest.TestCase):
    def test_thumbnail_and_video_share_a_key(self):
        thumb = media_key("/ext_tw_video_thumb/1851234567890/pu/img/AbC.jpg")
        seg = media_key("/ext_tw_video/1851234567890/pu/vid/avc1/0/3000/720x1280/x.m4s")
        playlist = media_key("/ext_tw_video/1851234567890/pu/pl/avc1/720x1280/y.m3u8")
        self.assertEqual(thumb, "ext_tw_video:1851234567890")
        self.assertEqual(thumb, seg)
        self.assertEqual(thumb, playlist)

    def test_amplify_and_gif_keys(self):
        self.assertEqual(
            media_key("/amplify_video_thumb/1799/img/a.jpg"),
            media_key("/amplify_video/1799/vid/avc1/1280x720/b.mp4"),
        )
        self.assertEqual(
            media_key("/tweet_video_thumb/GabcD-12.jpg"),
            media_key("/tweet_video/GabcD-12.mp4"),
        )

    def test_plain_images_have_no_key(self):
        self.assertIsNone(media_key("/media/GabcDEF.jpg"))
        self.assertIsNone(media_key("/profile_images/1/abc_normal.jpg"))

    def test_resolution_and_audio(self):
        self.assertEqual(resolution("/ext_tw_video/1/pu/vid/avc1/0/0/720x1280/a.mp4"), "720x1280")
        self.assertEqual(resolution("/media/a.jpg"), "")
        self.assertTrue(is_audio_path("/amplify_video/1/aud/mp4a/0/0/128000/a.mp4"))
        self.assertFalse(is_audio_path("/amplify_video/1/vid/avc1/0/0/720x1280/a.mp4"))

    def test_video_segment_window_ignores_resolution(self):
        a = "/amplify_video/1/vid/avc1/3000/6000/320x568/a.m4s"
        b = "/amplify_video/1/vid/avc1/3000/6000/1080x1920/b.m4s"
        self.assertEqual(video_segment_window(a), "3000-6000")
        self.assertEqual(video_segment_window(a), video_segment_window(b))


class PathShapeTests(unittest.TestCase):
    def test_strips_ids_and_names(self):
        self.assertEqual(
            path_shape("/ext_tw_video/1851234567890/pu/vid/avc1/0/3000/720x1280/AbCdEfGhIjKlMn.m4s"),
            "/ext_tw_video/N/pu/vid/avc1/N/N/NxN/X.m4s",
        )


class Mp4KindTests(unittest.TestCase):
    def test_init_segment(self):
        self.assertEqual(mp4_kind(box(b"ftyp", b"iso5") + box(b"moov", b"\0" * 32)), "init")

    def test_fragment(self):
        self.assertEqual(mp4_kind(box(b"styp") + box(b"moof", b"\0" * 16) + box(b"mdat", b"\1" * 64)), "segment")
        self.assertEqual(mp4_kind(box(b"moof", b"\0" * 16) + box(b"mdat", b"\1" * 64)), "segment")

    def test_full_file(self):
        self.assertEqual(mp4_kind(box(b"ftyp") + box(b"moov") + box(b"mdat", b"\1" * 8)), "full")

    def test_ts_and_garbage(self):
        ts = (b"\x47" + b"\0" * 187) * 3
        self.assertEqual(mp4_kind(ts), "ts")
        self.assertEqual(mp4_kind(b"\xff\xd8\xff\xe0 jpeg"), "other")
        self.assertEqual(mp4_kind(b""), "other")

    def test_truncated_range_does_not_crash(self):
        body = box(b"ftyp") + struct.pack(">I", 10_000_000) + b"mdat" + b"\0" * 10
        self.assertEqual(mp4_kind(body), "other")



class Mp4HeaderTests(unittest.TestCase):
    def test_faststart_first_range_yields_header_only(self):
        hdr = box(b"ftyp", b"isom") + box(b"free") + box(b"moov", b"\0" * 40)
        first_range = hdr + struct.pack(">I", 10_000_000) + b"mdat" + b"\1" * 100
        self.assertEqual(mp4_header(first_range), hdr)

    def test_no_header_when_media_precedes_moov(self):
        body = box(b"ftyp") + box(b"mdat", b"\1" * 16) + box(b"moov", b"\0" * 8)
        self.assertIsNone(mp4_header(body))

    def test_no_header_when_moov_truncated(self):
        body = box(b"ftyp") + struct.pack(">I", 5000) + b"moov" + b"\0" * 10
        self.assertIsNone(mp4_header(body))
        self.assertIsNone(mp4_header(b"\xff\xd8\xff jpeg"))
        self.assertIsNone(mp4_header(b""))

    def test_byte_range(self):
        self.assertEqual(byte_range("", "bytes 1000-1999/50000"), (1000, 50000))
        self.assertEqual(byte_range("", "bytes 0-9/*"), (0, None))
        self.assertEqual(byte_range("efg=x&bytestart=884736&byteend=1769471", ""), (884736, None))
        self.assertEqual(byte_range("", ""), (None, None))


class InstagramKeys(unittest.TestCase):
    def test_ig_video_ranges_share_key(self):
        p = "/o1/v/t2/f2/m86/AQNabc_DEF123.mp4"
        self.assertEqual(media_key(p), "mp4:" + p)

    def test_ig_image_has_no_key(self):
        self.assertIsNone(media_key("/v/t51.2885-15/123456_n.jpg"))


class XAssetClassificationTests(unittest.TestCase):
    def test_profile_and_ui_assets_are_not_sent_to_the_classifier(self):
        for path in (
            "/profile_images/123/avatar_normal.jpg",
            "/profile_banners/123/456/1500x500",
            "/emoji/v2/svg/1f44d.svg",
            "/hashflags/verified.svg",
        ):
            self.assertFalse(should_classify_media("pbs.twimg.com", path, "image/jpeg"), path)

    def test_post_media_and_video_thumbnails_are_classified(self):
        for path, host, ctype in (
            ("/media/AbCd.jpg", "pbs.twimg.com", "image/jpeg"),
            ("/ext_tw_video_thumb/123/pu/img/a.jpg", "pbs.twimg.com", "image/jpeg"),
            ("/ext_tw_video/123/pu/vid/avc1/720x1280/a.mp4", "video.twimg.com", "video/mp4"),
        ):
            self.assertTrue(should_classify_media(host, path, ctype), path)

    def test_unknown_image_or_octet_is_still_checked(self):
        self.assertTrue(should_classify_media("pbs.twimg.com", "/unknown/a", "image/jpeg"))
        self.assertTrue(should_classify_media("pbs.twimg.com", "/card_img/123/a.jpg", "image/jpeg"))
        self.assertTrue(should_classify_media("pbs.twimg.com", "/unknown/a", "application/octet-stream"))
        self.assertFalse(should_classify_media("video.twimg.com", "/ext_tw_video/123/playlist.m3u8", "application/x-mpegURL"))

    def test_x_patterns_win_over_generic_mp4(self):
        self.assertEqual(media_key("/tweet_video/AbC123xyz.mp4"), "tweet_video:AbC123xyz")


if __name__ == "__main__":
    unittest.main()
