"""A2-machine builder (eval/student/build_a2machine.py): disjointness by id and by hash, child screen, freezing."""
import csv
import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).parent / "eval" / "student"
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))
import xcapture_guard as g  # noqa: E402

SCRIPT = HERE / "build_a2machine.py"
CC = "https://creativecommons.org/licenses/by/2.0/"
NAMES = {"/m/child": "Child", "/m/girl": "Girl", "/m/boy": "Boy", "/m/tod": "Toddler", "/m/baby": "Baby",
         "/m/cm": "Child model", "/m/bik": "Bikini", "/m/per": "Person", "/m/man": "Man", "/m/beach": "Beach"}


def write_csv(path, fields, rows):
    with open(path, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields)
        w.writeheader()
        w.writerows(rows)


def ids(path):
    with open(path, newline="") as f:
        return {r["id"]: r for r in csv.DictReader(f)}


class A2MachineTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        d = self.d = Path(self.tmp.name)
        with open(d / "oidv7-class-descriptions.csv", "w", newline="") as f:
            csv.writer(f).writerows(NAMES.items())
        meta = ["ImageID", "License", "Author", "Rotation"]
        lab = ["ImageID", "Source", "LabelName", "Confidence"]
        val = ["b1", "b2", "b3", "bk", "bv", "p1", "p2", "p3", "n1"]
        write_csv(d / "validation-images-with-rotation.csv", meta,
                  [{"ImageID": i, "License": CC, "Author": "a", "Rotation": ""} for i in val])
        write_csv(d / "test-images-with-rotation.csv", meta, [])
        write_csv(d / "validation-annotations-human-imagelabels.csv", lab,
                  [{"ImageID": "p1", "Source": "h", "LabelName": "/m/man", "Confidence": "1"},
                   {"ImageID": "p2", "Source": "h", "LabelName": "/m/man", "Confidence": "1"},
                   {"ImageID": "p3", "Source": "h", "LabelName": "/m/beach", "Confidence": "1"},
                   {"ImageID": "n1", "Source": "h", "LabelName": "/m/per", "Confidence": "0"},
                   {"ImageID": "bk", "Source": "h", "LabelName": "/m/girl", "Confidence": "1"}])
        write_csv(d / "test-annotations-human-imagelabels.csv", lab, [])
        for split in ("validation", "test"):
            write_csv(d / f"{split}-machine-child.csv", lab, [])
            write_csv(d / f"{split}-bbox-child.csv", ["ImageID", "Source", "LabelName"], [])
        write_csv(d / "validation-machine-positive.csv", lab,
                  [{"ImageID": i, "Source": "m", "LabelName": "/m/bik", "Confidence": c}
                   for i, c in (("b1", "0.9"), ("b2", "0.75"), ("b3", "0.6"), ("bk", "0.9"), ("bv", "0.9"))])
        write_csv(d / "test-machine-positive.csv", lab, [])
        write_csv(d / "manifest-valtest.csv", ["id"], [{"id": "bv"}])
        write_csv(d / "manifest-train.csv", ["id"], [{"id": "t1"}])
        (d / "feed").mkdir()
        (d / "feed" / "t1.jpg").write_bytes(b"same-bytes")

    def tearDown(self):
        self.tmp.cleanup()

    def run_cmd(self, *args):
        proc = subprocess.run([sys.executable, str(SCRIPT), str(self.d), *args], capture_output=True, text=True)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def test_select_reserves_a3_wide_and_picks_block_and_pass(self):
        from argparse import Namespace
        from unittest import mock
        import build_a2machine as m
        counts = self.run_cmd("select")  # the real reservation: this tiny pool all fits in A3-wide's windows
        self.assertEqual(counts["block"], 0)
        self.assertGreater(counts["reserved_for_a3_wide"], 0)
        with mock.patch.object(m.a3, "MAX_WINDOWS", 0):
            counts = m.cmd_select(Namespace(data=str(self.d), download=False))
        pool = ids(self.d / "a2machine" / "pool.csv")
        self.assertEqual({i for i, r in pool.items() if r["expect"] == "block"}, {"b1", "b2"},
                         ">= 0.7 only; not the child (bk) or the valtest image (bv)")
        self.assertTrue({i for i, r in pool.items() if r["expect"] == "pass"} <= {"p1", "p2", "p3", "n1"})
        self.assertEqual(counts["block"], 2)

    def test_finalize_excludes_same_bytes_and_unscreened(self):
        out = self.d / "a2machine"
        (out / "feed").mkdir(parents=True)
        rows = [{"id": "x1", "split": "validation", "category": "swimwear", "expect": "block"},
                {"id": "x2", "split": "validation", "category": "swimwear", "expect": "block"},
                {"id": "x3", "split": "validation", "category": "people", "expect": "pass"}]
        write_csv(out / "pool.csv", ["id", "split", "category", "expect"], rows)
        (out / "feed" / "x1.jpg").write_bytes(b"x1")
        (out / "feed" / "x2.jpg").write_bytes(b"same-bytes")  # same bytes as a training image
        (out / "feed" / "x3.jpg").write_bytes(b"x3")
        low = g.pinned_screen()["strict_threshold_logit"] - 1
        with open(out / "child-screen-c.jsonl", "w") as f:
            for name in ("x1", "x2"):  # x3 has no screen result: excluded
                f.write(json.dumps({"sha256": hashlib.sha256((out / "feed" / f"{name}.jpg").read_bytes()).hexdigest(),
                                    "screen_sha256": g.SCREEN_SHA256, "logit": low}) + "\n")
        counts = self.run_cmd("finalize")
        self.assertEqual(set(ids(out / "a2-machine.csv")), {"x1"})
        self.assertEqual((counts["same_bytes_as_used"], counts["child_screen_excluded"]), (1, 1))
        self.assertEqual(counts["sha256"], hashlib.sha256((out / "a2-machine.csv").read_bytes()).hexdigest())


if __name__ == "__main__":
    unittest.main()
