"""calibrate.py --fit-manifest: the separate calibration slice never overlaps what the run trained on."""
import csv
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).parent / "eval" / "student" / "calibrate.py"


def write_csv(path, rows):
    with open(path, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0]))
        w.writeheader()
        w.writerows(rows)


class FitManifestTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        d = self.d = Path(self.tmp.name)
        (d / "run").mkdir()
        (d / "images").mkdir()
        (d / "teacher").mkdir()
        (d / "teacher" / "t1.jsonl").write_text("")
        write_csv(d / "run" / "split.csv", [{"id": "a", "role": "train"}, {"id": "h", "role": "holdout"}])
        write_csv(d / "extra.csv", [{"id": "e", "role": "train"}])
        (d / "run" / "run.json").write_text(json.dumps({
            "run_id": "r", "teacher": {"teacher_id": "t1"},
            "data": {"extra_splits": [{"path": str(d / "extra.csv"), "sha256": "x"}]}}))

    def tearDown(self):
        self.tmp.cleanup()

    def run_calibrate(self, *args):
        return subprocess.run([sys.executable, str(SCRIPT), "--run", str(self.d / "run"), "--images", str(self.d / "images"),
                               "--teacher", str(self.d / "teacher" / "t1.jsonl"), *args], capture_output=True, text=True)

    def test_refuses_rows_from_the_split_or_an_extra_split(self):
        for trained in ("a", "e"):
            write_csv(self.d / "slice.csv", [{"id": trained, "expect": "pass"}, {"id": "s", "expect": "pass"}])
            proc = self.run_calibrate("--fit-manifest", str(self.d / "slice.csv"), "--tag", "slice")
            self.assertNotEqual(proc.returncode, 0, trained)
            self.assertIn("training rows of this run", proc.stderr)

    def test_pooled_holdout_and_slice(self):
        # The run's holdout rows are not training rows, so pooling them with a clean slice passes the check.
        write_csv(self.d / "slice.csv", [{"id": "s", "expect": "pass"}])
        proc = self.run_calibrate("--fit-manifest", "holdout", "--fit-manifest", str(self.d / "slice.csv"), "--tag", "pooled")
        self.assertNotIn("refusing", proc.stderr)
        write_csv(self.d / "slice.csv", [{"id": "e", "expect": "pass"}])
        proc = self.run_calibrate("--fit-manifest", "holdout", "--fit-manifest", str(self.d / "slice.csv"), "--tag", "pooled")
        self.assertIn("training rows of this run", proc.stderr)

    def test_refuses_when_an_extra_split_is_unreadable(self):
        (self.d / "extra.csv").unlink()
        write_csv(self.d / "slice.csv", [{"id": "s", "expect": "pass"}])
        proc = self.run_calibrate("--fit-manifest", str(self.d / "slice.csv"), "--tag", "slice")
        self.assertIn("can't be read", proc.stderr)

    def test_fit_manifest_and_tag_go_together(self):
        for args in (["--tag", "slice"], ["--fit-manifest", "x.csv"], ["--fit-manifest", "x.csv", "--tag", "../x"]):
            proc = self.run_calibrate(*args)
            self.assertIn("go together", proc.stderr, args)


if __name__ == "__main__":
    unittest.main()
