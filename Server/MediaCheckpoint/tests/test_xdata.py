"""Capture data rules for the student, X and Instagram (eval/student/xdata.py)."""
import csv
import importlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from argparse import Namespace
from pathlib import Path

HERE = Path(__file__).parent / "eval" / "student"
sys.path.insert(0, str(HERE))


def read_csv(path) -> list[dict]:
    with open(path, newline="") as f:
        return list(csv.DictReader(f))


def read_jsonl(path) -> list[dict]:
    with open(path) as f:
        return [json.loads(line) for line in f]


def sha(prefix: str, n: int) -> str:
    return (prefix + f"{n:062x}")[:64]


class XDataTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.cap, self.derived = root / "cap", root / "cap" / "derived"
        self.derived.mkdir(parents=True)
        (self.cap / ".still-xcapture").write_text("")
        os.environ["XCAPTURE_IN"], os.environ["XCAPTURE_DERIVED"] = str(self.cap), str(self.derived)
        import xdata
        self.x = importlib.reload(xdata)
        self.flag = self.x.guard.CHILD_SCREEN_AMENDMENT_MERGED
        # 4 X-test (prefix 00..32) and 6 X-train items.
        self.items = [sha("00", i) for i in range(2)] + [sha("32", 9)] + [sha("10", 1)] + \
                     [sha("33", i) for i in range(3)] + [sha("ff", i) for i in range(3)]
        # Instagram: 2 IG-test and 2 IG-train; one row with an unknown source and one with a null source.
        self.ig = [sha("01", 7), sha("20", 7), sha("40", 7), sha("41", 7)]
        self.unknown = [sha("42", 7), sha("02", 7), sha("43", 7)]  # tiktok, null, an Instagram thumbnail
        with open(self.cap / "index.jsonl", "w") as f:
            for i, s in enumerate(self.items):
                (self.cap / f"{s}.jpg").write_bytes(b"x")
                row = {"sha256": s, "file": f"{s}.jpg", "kind": "post", "device": "device-1"}
                if i % 2:
                    row["source"] = "x"  # old rows have no source field and are X too
                f.write(json.dumps(row) + "\n")
            for s, source, kind in [(s, "instagram", "post") for s in self.ig] + [
                    (self.unknown[0], "tiktok", "post"), (self.unknown[1], None, "post"), (self.unknown[2], "instagram", "thumbnail")]:
                (self.cap / f"{s}.jpg").write_bytes(b"x")
                f.write(json.dumps({"sha256": s, "file": f"{s}.jpg", "kind": kind, "device": "device-1",
                                    "source": source}) + "\n")
        self.scores = [0.95, 0.1, 0.5, 0.8, 0.9, 0.2, 0.05, 0.5, 0.55, 0.29]
        self.ig_scores = [0.9, 0.1, 0.85, 0.05]
        teacher = self.derived / "teacher.jsonl"
        with open(teacher, "w") as f:
            for s, v in zip(self.items + self.ig + self.unknown, self.scores + self.ig_scores + [0.9, 0.9, 0.9]):
                f.write(json.dumps({"sha256": s, "score": v, "scores": {"falconsai": v, "head-adamcodd": v / 2}}) + "\n")
        self.teacher = str(teacher)

    def tearDown(self):
        self.x.guard.CHILD_SCREEN_AMENDMENT_MERGED = self.flag
        self.tmp.cleanup()

    def run_cmd(self, *args):
        env = {**os.environ}
        proc = subprocess.run([sys.executable, str(HERE / "xdata.py"), *args], capture_output=True, text=True, env=env)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def test_xtest_cut_is_fixed_by_hash(self):
        self.assertTrue(self.x.is_xtest("00" + "0" * 62))
        self.assertTrue(self.x.is_xtest("32" + "f" * 62))
        self.assertFalse(self.x.is_xtest("33" + "0" * 62))
        share = sum(self.x.is_xtest(f"{i:02x}" + "0" * 62) for i in range(256)) / 256
        self.assertAlmostEqual(share, 0.2, delta=0.01)

    def test_hard_label_band(self):
        self.assertEqual([self.x.hard_label(v) for v in (0.7, 0.69, 0.31, 0.3, None)],
                         ["block", "review", "review", "pass", "review"])

    def test_manifest_assigns_roles(self):
        counts = self.run_cmd("manifest")
        self.assertEqual(counts, {"images": 17, "train": 8, "xtest": 4, "igtest": 2, "excluded": 3})
        rows = {r["id"]: r for r in read_csv(self.derived / "x-split.csv")}
        self.assertEqual({rows[s]["role"] for s in self.items if self.x.is_xtest(s)}, {"xtest"})
        self.assertEqual([rows[s]["role"] for s in self.ig], ["igtest", "igtest", "train", "train"])
        self.assertEqual({rows[s]["role"] for s in self.unknown}, {"excluded"},
                         "unknown or null source, or an Instagram video poster: nowhere")
        self.assertEqual({rows[s]["source"] for s in self.items}, {"x"}, "rows without a source are X")

    def screen_all(self, skip=(), child=()):
        with open(self.derived / "child.jsonl", "w") as f:
            for s in self.items + self.ig + self.unknown:
                if s not in skip:
                    f.write(json.dumps({"sha256": s, "screen_sha256": self.x.guard.SCREEN_SHA256,
                                        "logit": 5.0 if s in child else -9.0}) + "\n")

    def train_rows(self, **kw):
        out = self.derived / "x-train.csv"
        self.x.guard.CHILD_SCREEN_AMENDMENT_MERGED = True
        counts = self.x.cmd_train_rows(Namespace(teacher=self.teacher, out=str(out), x_neg_weight=kw.get("w", 2.0)))
        return counts, read_csv(out)

    def test_teacher_positive_and_band_images_use_the_strict_threshold(self):
        screen = self.x.guard.pinned_screen()
        between = (screen["threshold_logit"] + screen["strict_threshold_logit"]) / 2
        with open(self.derived / "child.jsonl", "w") as f:
            for s in self.items + self.ig + self.unknown:
                f.write(json.dumps({"sha256": s, "screen_sha256": self.x.guard.SCREEN_SHA256, "logit": between}) + "\n")
        counts, rows = self.train_rows()
        ids = {r["id"] for r in rows}
        self.assertIn(sha("33", 1), ids, "teacher pass (0.2): the normal threshold")
        self.assertNotIn(sha("33", 0), ids, "teacher block (0.9): the strict threshold")
        self.assertNotIn(sha("ff", 1), ids, "teacher band (0.55): the strict threshold")
        self.assertTrue(all(r["expect"] == "pass" for r in rows))

    def test_no_capture_rows_until_the_child_screen_amendment_is_merged(self):
        self.screen_all()
        if self.flag:
            self.skipTest("the amendment has been merged")
        proc = subprocess.run([sys.executable, str(HERE / "xdata.py"), "train-rows", "--teacher", self.teacher,
                               "--out", str(self.derived / "x-train.csv")], capture_output=True, text=True)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("child-screen amendment", proc.stderr)
        self.assertFalse((self.derived / "x-train.csv").exists())

    def test_instagram_rows_follow_the_x_rules_and_unknown_sources_are_excluded(self):
        self.screen_all(child={self.ig[3]})
        counts, rows = self.train_rows()
        ids = {r["id"] for r in rows}
        self.assertEqual(ids & set(self.ig), {self.ig[2]}, "IG-test never trains; the child screen applies to IG")
        self.assertFalse(ids & set(self.unknown))
        self.assertEqual((counts["igtest_held_out"], counts["excluded_unknown_source"]), (2, 3))
        self.assertEqual(counts["teacher_confident_share_instagram"], 1.0)
        self.assertEqual(counts["train_rows_instagram"], 1)
        self.assertEqual(counts["train_rows_x"] + counts["train_rows_instagram"], counts["train_rows"])

    def test_train_rows_exclude_xtest_children_and_unscreened(self):
        self.screen_all(skip={sha("33", 2)}, child={sha("ff", 0)})
        counts, rows = self.train_rows(w=3)
        ids = {r["id"] for r in rows}
        self.assertFalse(any(self.x.is_xtest(i) for i in ids), "no X-test row is ever a training row")
        self.assertNotIn(sha("ff", 0), ids, "child screen above the threshold is excluded")
        self.assertNotIn(sha("33", 2), ids, "no screen result is excluded")
        self.assertEqual(counts["xtest_held_out"], 4)
        # That image's teacher score is in the 0.3-0.7 band, so the strict threshold excluded it.
        self.assertEqual((counts["excluded_child"], counts["excluded_child_strict"]), (0, 1))
        self.assertEqual(counts["excluded_no_screen"], 1)
        by_id = {r["id"]: r for r in rows}
        self.assertEqual(by_id[sha("33", 0)]["expect"], "block")
        self.assertEqual(by_id[sha("33", 1)]["expect"], "pass")
        self.assertEqual(float(by_id[sha("33", 1)]["weight"]), 3.0, "X negatives are hard negatives")
        self.assertEqual(by_id[sha("ff", 1)]["expect"], "", "the 0.3-0.7 band is soft-only")
        self.assertNotIn("sha256", json.dumps(counts), "stdout is counts only")

    def test_xtest_and_igtest_are_separate_manifests(self):
        counts = self.run_cmd("xtest", "--teacher", self.teacher)
        self.assertEqual(counts["xtest"], {"images": 4, "block": 2, "pass": 1, "review": 1})
        self.assertEqual(counts["igtest"], {"images": 2, "block": 1, "pass": 1, "review": 0})
        rows = read_csv(self.derived / "x-test.csv")
        self.assertEqual(sorted(r["expect"] for r in rows), ["block", "block", "pass", "review"])
        self.assertEqual({r["id"] for r in read_csv(self.derived / "ig-test.csv")}, set(self.ig[:2]))
        members = read_jsonl(self.derived / "x-test-members.jsonl")
        self.assertEqual({m["model"] for m in members}, {"falconsai", "head-adamcodd"})
        self.assertEqual({m["id"] for m in read_jsonl(self.derived / "ig-test-members.jsonl")}, set(self.ig[:2]))

    def test_outputs_must_stay_in_derived(self):
        proc = subprocess.run([sys.executable, str(HERE / "xdata.py"), "train-rows", "--teacher", self.teacher,
                               "--out", str(Path(self.tmp.name) / "elsewhere.csv")], capture_output=True, text=True)
        self.assertNotEqual(proc.returncode, 0)


if __name__ == "__main__":
    unittest.main()
