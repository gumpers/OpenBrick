"""Classifier frame extraction and ensemble tests.

Need Pillow and ffmpeg, so they skip on a bare host. Run inside a classifier
image, for example:

    docker run --rm --network none -v "$PWD:/w:ro" -w /w/tests -e CLASSIFIER_DIR=/w/classifier \
        still-recall-test-eval:local python -m unittest test_classifier
"""

import io
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.environ.get("CLASSIFIER_DIR", os.path.join(os.path.dirname(__file__), "..", "classifier")))

try:
    from PIL import Image

    import ensemble
    import frames
    HAVE = shutil.which("ffmpeg") is not None
except ImportError:  # bare host
    HAVE = False


def _mp4(seconds: int, faststart: bool = True, fragmented: bool = False) -> bytes:
    with tempfile.TemporaryDirectory() as tmp:
        out = os.path.join(tmp, "v.mp4")
        flags = ["-movflags", "+frag_keyframe+empty_moov"] if fragmented else (["-movflags", "+faststart"] if faststart else [])
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", f"testsrc2=size=320x568:rate=24:duration={seconds}",
                        "-c:v", "libx264", "-g", "24", "-preset", "ultrafast", "-pix_fmt", "yuv420p", *flags, out], check=True)
        return open(out, "rb").read()


def _header(mp4: bytes) -> bytes:
    off = 0
    while True:
        size = struct.unpack(">I", mp4[off:off + 4])[0]
        if mp4[off + 4:off + 8] == b"moov":
            return mp4[:off + size]
        off += size


@unittest.skipUnless(HAVE, "needs Pillow and ffmpeg (run in the classifier image)")
class VideoFrames(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.full = _mp4(30)

    def test_whole_file(self):
        self.assertGreaterEqual(len(frames.extract(self.full, "video/mp4")), 6)

    def test_first_range_of_long_video(self):
        # The header says 30 s; the bytes hold the first few. Sampling by the
        # header's duration used to find nothing here.
        first = self.full[: len(self.full) // 10]
        self.assertGreaterEqual(len(frames.extract(first, "video/mp4")), 2)

    def test_later_range_needs_and_uses_header(self):
        start = len(self.full) // 2
        chunk = self.full[start:start + len(self.full) // 8]
        self.assertEqual(len(frames.extract(chunk, "video/mp4")), 0)
        got = frames.extract(chunk, "video/mp4", header=_header(self.full), offset=start, total=len(self.full))
        self.assertGreaterEqual(len(got), 2)

    def test_audio_only_is_reported(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = os.path.join(tmp, "a.mp4")
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "sine=duration=2", "-c:a", "aac", p], check=True)
            got = frames.extract(open(p, "rb").read(), "video/mp4")
        self.assertEqual(len(got), 0)
        self.assertEqual(got.reason, "audio")

    def test_garbage_is_undecodable(self):
        got = frames.extract(os.urandom(5000), "video/mp4")
        self.assertEqual(len(got), 0)
        self.assertEqual(got.reason, "undecodable")


@unittest.skipUnless(HAVE, "needs Pillow and ffmpeg (run in the classifier image)")
class ImageFrames(unittest.TestCase):
    def test_animated_gif_samples_later_frames(self):
        imgs = [Image.new("RGB", (64, 64), (k * 40, 0, 0)) for k in range(6)]
        buf = io.BytesIO()
        imgs[0].save(buf, "GIF", save_all=True, append_images=imgs[1:], duration=100)
        got = frames.extract(buf.getvalue(), "image/gif")
        self.assertEqual(got.kind, "animation")
        self.assertGreaterEqual(len(got), 4)
        # last sampled frame is the last frame of the animation
        self.assertGreater(got.images[-1].getpixel((5, 5))[0], 150)

    def test_two_frame_animation_scores_both(self):
        # Pillow merges identical consecutive frames: 4 neutral + 2 others
        # becomes a 2-frame GIF. The second frame must still be sampled.
        a, b = Image.new("RGB", (64, 64), (0, 0, 0)), Image.new("RGB", (64, 64), (250, 0, 0))
        buf = io.BytesIO()
        a.save(buf, "GIF", save_all=True, append_images=[a, a, a, b, b], duration=100)
        got = frames.extract(buf.getvalue(), "image/gif")
        self.assertEqual(len(got), 2)
        self.assertGreater(got.images[-1].getpixel((5, 5))[0], 150)

    def test_short_scene_in_long_clip_is_sampled(self):
        # 20 s clip with a 2 s scene in the middle: evenly spaced samples can
        # straddle it; the scene cut's keyframe must be sampled.
        with tempfile.TemporaryDirectory() as tmp:
            out = os.path.join(tmp, "c.mp4")
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "color=c=black:s=160x160:d=9:r=24",
                            "-f", "lavfi", "-i", "color=c=red:s=160x160:d=2:r=24",
                            "-f", "lavfi", "-i", "color=c=black:s=160x160:d=9:r=24",
                            "-filter_complex", "[0][1][2]concat=n=3:v=1", "-c:v", "libx264", "-preset", "ultrafast",
                            "-pix_fmt", "yuv420p", out], check=True)
            got = frames.extract(open(out, "rb").read(), "video/mp4")
        self.assertTrue(any(im.getpixel((5, 5))[0] > 150 for im in got.images))

    def test_still_image_is_one_frame_capped(self):
        buf = io.BytesIO()
        Image.new("RGB", (3000, 2000), (1, 2, 3)).save(buf, "JPEG")
        got = frames.extract(buf.getvalue(), "image/jpeg")
        self.assertEqual(len(got), 1)
        self.assertLessEqual(max(got.images[0].size), frames.IMAGE_MAX_SIDE)

    def test_views(self):
        img = Image.new("RGB", (1080, 1350))
        self.assertEqual(len(frames.views(img, "none")), 1)
        self.assertEqual(len(frames.views(img, "center")), 2)
        self.assertEqual(len(frames.views(img, "tiles")), 6)
        self.assertEqual(len(frames.views(Image.new("RGB", (500, 500)), "center")), 1)  # square: no extra crop


@unittest.skipUnless(HAVE, "needs Pillow (run in the classifier image)")
class Ensemble(unittest.TestCase):
    def test_calibrate_maps_operating_point_to_half(self):
        self.assertAlmostEqual(ensemble.calibrate(0.1, 0.1), 0.5)
        self.assertAlmostEqual(ensemble.calibrate(0.0, 0.1), 0.0)
        self.assertAlmostEqual(ensemble.calibrate(1.0, 0.1), 1.0)
        self.assertLess(ensemble.calibrate(0.05, 0.1), 0.5)
        self.assertGreater(ensemble.calibrate(0.2, 0.1), 0.5)

    def test_any_member_reaching_its_point_blocks_and_backbone_runs_once(self):
        calls = []

        def bb(images):
            calls.append(len(images))
            return [{"score": 0.02, "emb": [1.0, 0.0]} for _ in images]

        members = [
            ensemble.Member("adamcodd", "adamcodd", 0.1, "none", lambda r: r["score"]),
            ensemble.Member("head-adamcodd", "adamcodd", 0.05, "none", lambda r: 0.9 * r["emb"][0]),
        ]
        res = ensemble.combine(members, {"adamcodd": bb}, [Image.new("RGB", (64, 64))] * 3, is_image=False)
        self.assertEqual(calls, [3])
        self.assertGreaterEqual(res["score"], 0.5)
        self.assertEqual(res["categories"], ["suggestive"])
        self.assertEqual(res["scores"]["adamcodd"], 0.02)

    def test_borderline_tiling_only_when_borderline(self):
        calls = []

        def bb(images):
            calls.append(len(images))
            # whole image (1080x1350) scores per `level`; tiles (smaller) score 0.9
            return [{"score": level if im.size[0] > 700 else 0.9} for im in images]

        m = [ensemble.Member("adamcodd", "adamcodd", 0.5, "tiles>0.15", lambda r: r["score"])]
        img = Image.new("RGB", (1080, 1350))
        # borderline: whole image, then centre crop + 4 tiles
        for level, want_calls, blocked in ((0.05, [1], False), (0.3, [1, 5], True), (0.8, [1], True)):
            calls.clear()
            res = ensemble.combine(m, {"adamcodd": bb}, [img], is_image=True)
            self.assertEqual(calls, want_calls, level)
            self.assertEqual(res["score"] >= 0.5, blocked, level)
        calls.clear()
        ensemble.combine(m, {"adamcodd": bb}, [img], is_image=False)  # video frames: never tiled
        self.assertEqual(calls, [1])

    def test_spec_and_head_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            with open(os.path.join(tmp, "falconsai.json"), "w") as f:
                f.write('{"w": [2.0, -1.0], "b": 0.0}')
            from pathlib import Path
            members, need = ensemble.members_from_spec("falconsai@0.5,head-falconsai@0.2:center", Path(tmp))
        self.assertEqual([m.name for m in members], ["falconsai", "head-falconsai"])
        self.assertEqual(need, {"falconsai"})
        self.assertEqual(members[1].views, "center")
        self.assertAlmostEqual(members[1].pick({"emb": [0.0, 0.0]}), 0.5)


if __name__ == "__main__":
    unittest.main()
