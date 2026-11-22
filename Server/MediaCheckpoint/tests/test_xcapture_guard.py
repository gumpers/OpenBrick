"""The X evaluation capture never reaches training without the maintainer's separate approval."""
import hashlib
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).parent / "eval" / "student"))
import xcapture_guard as g  # noqa: E402


class GuardTests(unittest.TestCase):
    def test_capture_folders_and_subfolders_are_refused(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / g.MARKER).write_text("")
            sub = Path(d) / "sub"
            sub.mkdir()
            for folder in (d, sub):
                with mock.patch.dict(os.environ, {}, clear=True), self.assertRaises(SystemExit):
                    g.refuse_capture(folder, "training")

    def test_ordinary_folders_pass(self):
        with tempfile.TemporaryDirectory() as d:
            g.refuse_capture(d, "training")

    def test_only_the_explicit_approval_lets_it_through(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / g.MARKER).write_text("")
            for value in ("1", "true", "YES", ""):
                with mock.patch.dict(os.environ, {"STILL_XCAPTURE_TRAINING_APPROVED": value}), \
                        self.assertRaises(SystemExit):
                    g.refuse_capture(d, "training")
            with mock.patch.dict(os.environ, {"STILL_XCAPTURE_TRAINING_APPROVED": "yes"}):
                g.refuse_capture(d, "training")

    def test_split_and_train_call_the_guard_first(self):
        here = Path(__file__).parent / "eval" / "student"
        for script in ("split.py", "train.py"):
            text = (here / script).read_text()
            self.assertIn("refuse_capture(a.images", text, script)
            self.assertLess(text.index("refuse_capture(a.images"), text.index("a.images", text.index("refuse_capture(a.images") + 30),
                            f"{script} checks before it reads any image")


def sha(prefix: str, n: int) -> str:
    return (prefix + f"{n:062x}")[:64]


class CaptureCheckTests(unittest.TestCase):
    """train.py's own check on capture images, whatever CSV they arrive in."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name) / "cap"
        self.root.mkdir()
        self.flag = g.CHILD_SCREEN_AMENDMENT_MERGED  # restored as found, so the amendment PR's True survives
        (self.root / g.MARKER).write_text("")
        (self.root / "derived").mkdir()
        self.rows = {
            "x_old": {"sha256": sha("80", 1), "kind": "post"},
            "x": {"sha256": sha("81", 1), "kind": "thumbnail", "source": "x"},
            "ig": {"sha256": sha("82", 1), "kind": "post", "source": "instagram"},
            "ig_thumb": {"sha256": sha("83", 1), "kind": "thumbnail", "source": "instagram"},
            "unknown": {"sha256": sha("84", 1), "kind": "post", "source": "tiktok"},
            "null": {"sha256": sha("85", 1), "kind": "post", "source": None},
            "listy": {"sha256": sha("86", 1), "kind": "post", "source": ["x"]},
            "igtest": {"sha256": sha("01", 1), "kind": "post", "source": "instagram"},
            "child": {"sha256": sha("87", 1), "kind": "post", "source": "instagram"},
            "unscreened": {"sha256": sha("88", 1), "kind": "post", "source": "x"},
        }
        (self.root / "index.jsonl").write_text("".join(json.dumps(r) + "\n" for r in self.rows.values()))
        (self.root / "derived" / "child.jsonl").write_text("".join(
            json.dumps({"sha256": r["sha256"], "screen_sha256": g.SCREEN_SHA256, "logit": 5.0 if k == "child" else -9.0}) + "\n"
            for k, r in self.rows.items() if k != "unscreened"))

    def tearDown(self):
        g.CHILD_SCREEN_AMENDMENT_MERGED = self.flag
        self.tmp.cleanup()

    def source(self, key):
        return g.CaptureCheck().source(self.root, self.rows[key]["sha256"])

    def test_nothing_from_the_capture_trains_until_the_amendment_is_merged(self):
        g.CHILD_SCREEN_AMENDMENT_MERGED = False
        with self.assertRaises(SystemExit) as e:
            self.source("x")
        self.assertIn("child-screen amendment", str(e.exception))

    def test_allowed_rows_return_their_source(self):
        g.CHILD_SCREEN_AMENDMENT_MERGED = True
        self.assertEqual([self.source(k) for k in ("x_old", "x", "ig")], ["x", "x", "instagram"])

    def test_refused_rows(self):
        g.CHILD_SCREEN_AMENDMENT_MERGED = True
        for key in ("ig_thumb", "unknown", "null", "listy", "igtest", "child", "unscreened"):
            with self.subTest(key), self.assertRaises(SystemExit) as e:
                self.source(key)
            self.assertNotIn(self.rows[key]["sha256"], str(e.exception), "no ids in messages")
        with self.assertRaises(SystemExit):
            g.CaptureCheck().source(self.root, hashlib.sha256(b"not captured").hexdigest())

    def test_duplicate_rows_and_rescreens_take_the_strictest_reading(self):
        g.CHILD_SCREEN_AMENDMENT_MERGED = True
        with open(self.root / "index.jsonl", "a") as f:  # the same bytes seen again as an Instagram poster
            f.write(json.dumps({**self.rows["x"], "source": "instagram", "kind": "thumbnail"}) + "\n")
        with open(self.root / "derived" / "child.jsonl", "a") as f:  # a re-screen that fails
            f.write(json.dumps({"sha256": self.rows["ig"]["sha256"], "screen_sha256": g.SCREEN_SHA256, "logit": 5.0}) + "\n")
        for key in ("x", "ig"):
            with self.subTest(key), self.assertRaises(SystemExit):
                self.source(key)
        self.assertEqual(self.source("x_old"), "x")

    def test_a_symlink_into_the_capture_is_still_a_capture_image(self):
        g.CHILD_SCREEN_AMENDMENT_MERGED = True
        image = self.root / f"{self.rows['igtest']['sha256']}.jpg"
        image.write_bytes(b"x")
        elsewhere = Path(self.tmp.name) / "elsewhere"
        elsewhere.mkdir()
        (elsewhere / "a.jpg").symlink_to(image)
        self.assertTrue(g.is_capture_file(elsewhere / "a.jpg"))
        self.assertFalse(g.is_capture_file(Path(self.tmp.name) / "plain.jpg"))
        with self.assertRaises(SystemExit):
            g.CaptureCheck().source(elsewhere, self.rows["igtest"]["sha256"])

    def test_manifests_from_or_pointing_into_the_capture_are_refused_for_fitting(self):
        (self.root / "derived" / "x-test.csv").write_text("id,file,expect\n")
        image = self.root / f"{self.rows['igtest']['sha256']}.jpg"
        image.write_bytes(b"x")
        outside = Path(self.tmp.name) / "m.csv"
        outside.write_text("")
        with self.assertRaises(SystemExit):
            g.refuse_capture_manifest(self.root / "derived" / "x-test.csv", [], "fitting")
        with self.assertRaises(SystemExit) as e:
            g.refuse_capture_manifest(outside, [{"id": "a", "file": str(image)}], "fitting")
        self.assertNotIn(self.rows["igtest"]["sha256"], str(e.exception))
        g.refuse_capture_manifest(outside, [{"id": "a", "file": str(outside)}, {"id": "b"}], "fitting")
        head = (Path(__file__).parent / "eval" / "head.py").read_text()
        self.assertIn('refuse_capture_manifest(manifest, listed', head)
        calibrate = (Path(__file__).parent / "eval" / "student" / "calibrate.py").read_text()
        self.assertIn("if capture_root(a.images) is not None:", calibrate)

    def test_new_non_capture_images_need_the_gate_and_a_passing_screen(self):
        screen = self.root.parent / "extra-screen.jsonl"
        screen.write_text(json.dumps({"sha256": "a" * 64, "screen_sha256": g.SCREEN_SHA256, "logit": -9.0}) + "\n" +
                          json.dumps({"sha256": "b" * 64, "screen_sha256": g.SCREEN_SHA256, "logit": 5.0}) + "\n")
        g.CHILD_SCREEN_AMENDMENT_MERGED = False
        with self.assertRaises(SystemExit):
            g.NewImageScreen([str(screen)]).passes("a" * 64)
        g.CHILD_SCREEN_AMENDMENT_MERGED = True
        check = g.NewImageScreen([str(screen)])
        self.assertTrue(check.passes("a" * 64))
        self.assertFalse(check.passes("b" * 64), "a failing result is left out")
        self.assertFalse(check.passes("c" * 64), "no result is left out (fail closed)")
        text = (Path(__file__).parent / "eval" / "student" / "train.py").read_text()
        self.assertIn("not new_screen.passes(h, strict)", text)
        self.assertIn('"_new": True', text)

    def test_train_checks_every_capture_image(self):
        text = (Path(__file__).parent / "eval" / "student" / "train.py").read_text()
        self.assertIn("capture_check.source(folder, h, strict) if from_capture", text)
        self.assertIn("from_capture = is_capture_file(path)", text)
        self.assertIn("(name withheld)", text)


class PinnedScreenTests(unittest.TestCase):
    def setUp(self):
        g.pinned_screen.cache_clear()
        self.addCleanup(g.pinned_screen.cache_clear)
        self.screen = g.pinned_screen()

    def test_the_repo_file_is_the_pinned_screen(self):
        self.assertIsNotNone(self.screen, "child_screen_c.json must hash to SCREEN_SHA256")
        self.assertTrue(g.CHILD_SCREEN_AMENDMENT_MERGED)
        self.assertEqual(len(self.screen["weights"]), 768)
        self.assertLess(self.screen["strict_threshold_logit"], self.screen["threshold_logit"])
        self.assertGreaterEqual(self.screen["validation_child"]["rate"], 0.99)

    def entry(self, logit, sha=None):
        return {"sha256": "a" * 64, "screen_sha256": sha or g.SCREEN_SHA256, "logit": logit}

    def test_thresholds_normal_and_strict(self):
        t, ts = self.screen["threshold_logit"], self.screen["strict_threshold_logit"]
        between = (t + ts) / 2
        self.assertTrue(g.screen_passes(self.entry(ts - 1), strict=True))
        self.assertTrue(g.screen_passes(self.entry(between), strict=False))
        self.assertFalse(g.screen_passes(self.entry(between), strict=True), "teacher-positive or band: strict")
        self.assertFalse(g.screen_passes(self.entry(t), strict=False), "at the threshold is excluded")
        self.assertFalse(g.screen_passes(self.entry(between)), "strict by default")

    def test_fails_closed(self):
        for bad in (None, {}, self.entry(-9, sha="0" * 64), self.entry(float("nan")), self.entry(True), self.entry("x"),
                    {"sha256": "a" * 64, "p_child": 0.0}):
            with self.subTest(bad=bad):
                self.assertFalse(g.screen_passes(bad, strict=False))
        self.assertFalse(g.screen_passes_all([], strict=False))
        self.assertFalse(g.screen_passes_all([self.entry(-9), self.entry(5)], strict=False), "any failing re-screen")
        self.assertTrue(g.screen_passes_all([self.entry(-9), self.entry(5, sha="0" * 64)], strict=False),
                        "results from another screen don't count either way")

    def test_a_changed_screen_file_closes_the_gate(self):
        with tempfile.TemporaryDirectory() as d:
            changed = Path(d) / "child_screen_c.json"
            changed.write_bytes(g.SCREEN_FILE.read_bytes().replace(b'"bias":', b'"bias": ', 1))
            g.pinned_screen.cache_clear()
            with mock.patch.object(g, "SCREEN_FILE", changed):
                self.assertIsNone(g.pinned_screen())
                self.assertFalse(g.screen_passes(self.entry(-99), strict=False))

    def test_strict_for_teacher_scores(self):
        self.assertEqual([g.strict_for(v) for v in (0.0, 0.3, 0.31, 0.9, None, float("nan"), True, "0.1",
                                                     float("-inf"), float("inf"), -0.1, 1.5)],
                         [False, False, True, True, True, True, True, True, True, True, True, True])

    def test_the_embedder_code_is_the_pinned_code(self):
        # Torch-free: an edit to child_embedder (even its docstring) must update the pin, or every
        # screening run on the PC refuses.
        import ast
        import hashlib
        source = (Path(__file__).parent / "eval" / "student" / "child_calibrate.py").read_text()
        node = next(n for n in ast.parse(source).body if isinstance(n, ast.FunctionDef) and n.name == "child_embedder")
        text = ast.get_source_segment(source, node, padded=True)
        self.assertEqual(hashlib.sha256((text + "\n").encode()).hexdigest(),
                         self.screen["embedding_pin"]["embedder_code_sha256"])

    def test_huge_teacher_scores_are_strict(self):
        self.assertTrue(g.strict_for(10 ** 400))

    def test_extreme_logits_fail_closed(self):
        for v in (float("inf"), float("-inf"), 10 ** 400):
            self.assertFalse(g.screen_passes(self.entry(v), strict=False), v)

    def test_the_screen_is_returned_as_a_copy(self):
        self.screen["threshold_logit"] = 99.0
        self.assertNotEqual(g.pinned_screen()["threshold_logit"], 99.0)

    def test_runs_refuse_without_the_pinned_screen(self):
        with tempfile.TemporaryDirectory() as d:
            g.pinned_screen.cache_clear()
            with mock.patch.object(g, "SCREEN_FILE", Path(d) / "missing.json"):
                with self.assertRaises(SystemExit):
                    g.require_pinned_screen()
                with self.assertRaises(SystemExit):
                    g.NewImageScreen(["any.jsonl"])
            g.pinned_screen.cache_clear()


try:
    import torch  # noqa: F401
    HAVE_TORCH = True
except ImportError:
    HAVE_TORCH = False


@unittest.skipUnless(HAVE_TORCH, "needs torch (eval image)")
class ScreenImagesTests(unittest.TestCase):
    """child_calibrate.screen_images with a fake embedder: the pin checks and the probe math."""

    def setUp(self):
        import child_calibrate as cc
        self.cc = cc
        self.screen = g.pinned_screen()
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.d = Path(self.tmp.name)

    def run_screen(self, embedding=None, weights_sha=None, pin=None, rows=None):
        import torch
        w = torch.tensor(self.screen["weights"])
        unit = w / w.norm()  # along the probe's weights: logit = |w| + bias for this image
        from PIL import Image
        img = self.d / "a.png"
        Image.new("RGB", (8, 8)).save(img)
        out = self.d / "out.jsonl"
        if rows:
            out.write_text("".join(json.dumps(r) + "\n" for r in rows))
        fake = (lambda imgs: unit.repeat(len(imgs), 1), embedding or self.screen["embedding"])
        with mock.patch.object(self.cc, "child_embedder", lambda device: fake), \
                mock.patch.object(self.cc, "_clip_weights_sha256", lambda: weights_sha or self.screen["clip_weights_sha256"]), \
                mock.patch.object(self.cc, "embedding_pin", lambda: pin or self.screen["embedding_pin"]):
            counts = self.cc.screen_images([("a" * 64, img), ("b" * 64, self.d / "missing.png")], out, "cuda")
        return counts, [json.loads(line) for line in out.read_text().splitlines()] if out.exists() else []

    def test_writes_pinned_logits(self):
        counts, rows = self.run_screen()
        self.assertEqual(counts, {"already": 0, "screened": 1, "unreadable": 1})
        expected = float(sum(x * x for x in self.screen["weights"]) ** 0.5) + self.screen["bias"]
        self.assertEqual(rows[0]["screen_sha256"], g.SCREEN_SHA256)
        self.assertAlmostEqual(rows[0]["logit"], expected, places=3)

    def test_old_results_are_screened_again(self):
        counts, rows = self.run_screen(rows=[{"sha256": "a" * 64, "p_child": 0.01}])
        self.assertEqual(counts["screened"], 1)
        counts, _ = self.run_screen()
        self.assertEqual(counts["already"], 1)

    def test_refuses_a_different_embedding_or_weights_or_pin(self):
        for kw in ({"embedding": "clip-l14 vision float32 on cpu"}, {"weights_sha": "0" * 64},
                   {"pin": {**self.screen["embedding_pin"], "transformers": "0.0"}}):
            with self.subTest(kw=kw), self.assertRaises(SystemExit):
                self.run_screen(**kw)


if __name__ == "__main__":
    unittest.main()
