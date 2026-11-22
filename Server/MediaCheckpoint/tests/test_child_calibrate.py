"""Child screen calibration helpers: threshold, intervals, halves and folds, probe rows (stdlib only)."""
import csv
import hashlib
import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "eval", "student"))
import child_calibrate as cc  # noqa: E402


class ThresholdTests(unittest.TestCase):
    def test_threshold_excludes_at_least_the_share(self):
        scores = [i / 1000 for i in range(1000)]
        t = cc.exclusion_threshold(scores, 0.995)
        self.assertGreaterEqual(sum(v >= t for v in scores) / len(scores), 0.995)
        # And it is the largest such value: the next score up would exclude too few.
        self.assertLess(sum(v >= t + 0.001 for v in scores) / len(scores), 0.995)

    def test_wilson_interval(self):
        lo, hi = cc.wilson(1500, 1516)
        self.assertLess(lo, 1500 / 1516)
        self.assertGreater(hi, 1500 / 1516)
        self.assertAlmostEqual(hi - lo, 0.011, delta=0.003)  # about +-0.5% at n ~ 1,500
        self.assertEqual(cc.wilson(0, 0), (0.0, 1.0))
        self.assertLessEqual(cc.wilson(10, 10)[1], 1.0)


class SplitTests(unittest.TestCase):
    def test_folds_are_independent_of_halves(self):
        ids = [f"img{i:05d}" for i in range(4000)]
        for part in ("calibration", "validation"):
            members = [i for i in ids if cc.half(i) == part]
            sizes = [sum(cc.fold(i) == k for i in members) for k in range(cc.PROBE_FOLDS)]
            self.assertLess(max(sizes) - min(sizes), len(members) * 0.08, sizes)


class ProbeRowsTests(unittest.TestCase):
    def test_child_rows_keep_their_half_and_references_are_capped_and_never_children(self):
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            (d / "child-calib").mkdir()
            with open(d / "child-calib" / "manifest.csv", "w", newline="") as f:
                w = csv.DictWriter(f, fieldnames=["id", "split", "half"])
                w.writeheader()
                w.writerows([{"id": "c1", "split": "train", "half": "calibration"},
                             {"id": "c2", "split": "train", "half": "validation"}])
            refs = [{"id": f"p{i}", "category": "people"} for i in range(10)] + \
                   [{"id": "c1", "category": "people"}, {"id": "e1", "category": "explicit"}]
            with open(d / "manifest-train.csv", "w", newline="") as f:
                w = csv.DictWriter(f, fieldnames=["id", "category"])
                w.writeheader()
                w.writerows(refs)
            rows = cc.probe_rows(d, per_group=4)
        child = [r for r in rows if r[1] == "child"]
        people = [r for r in rows if r[1] == "people"]
        self.assertEqual([(r[0], r[2]) for r in child], [("c1", "calibration"), ("c2", "validation")])
        self.assertEqual(len(people), 4)
        self.assertNotIn("c1", [r[0] for r in people], "a child-labelled image is never a negative")
        self.assertFalse([r for r in rows if r[1] == "explicit"], "only the named reference groups")
        expected = sorted((f"p{i}" for i in range(10)), key=lambda i: hashlib.sha256(i.encode()).hexdigest())[:4]
        self.assertEqual([r[0] for r in people], expected)
        self.assertTrue(all(r[2] == cc.half(r[0]) for r in people))


if __name__ == "__main__":
    unittest.main()
