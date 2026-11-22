"""A3-wide set builder (eval/student/build_a3wide.py): pool, exclusions, screening order, freezing."""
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
import xcapture_guard as g  # noqa: E402

SCRIPT = HERE / "build_a3wide.py"
NAMES = {"/m/child": "Child", "/m/girl": "Girl", "/m/boy": "Boy", "/m/tod": "Toddler", "/m/baby": "Baby",
         "/m/cm": "Child model"}
CC = "https://creativecommons.org/licenses/by/2.0/"


def write_csv(path, fields, rows):
    with open(path, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields)
        w.writeheader()
        w.writerows(rows)


def read_ids(path):
    with open(path, newline="") as f:
        return [r["id"] for r in csv.DictReader(f)]


class A3WideTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        d = self.d = Path(self.tmp.name)
        with open(d / "oidv7-class-descriptions.csv", "w", newline="") as f:
            csv.writer(f).writerows(NAMES.items())
        ids = {"validation": [f"v{i}" for i in range(6)], "test": [f"t{i}" for i in range(6)]}
        meta = ["ImageID", "License", "Author", "Rotation"]
        for split, rows in ids.items():
            write_csv(d / f"{split}-images-with-rotation.csv", meta,
                      [{"ImageID": i, "License": CC if i != "t5" else "https://creativecommons.org/licenses/by-nc/2.0/",
                        "Author": "a", "Rotation": ""} for i in rows])
            lab = ["ImageID", "Source", "LabelName", "Confidence"]
            write_csv(d / f"{split}-annotations-human-imagelabels.csv", lab,
                      [{"ImageID": "v1", "Source": "h", "LabelName": "/m/girl", "Confidence": "1"},
                       {"ImageID": "v2", "Source": "h", "LabelName": "/m/girl", "Confidence": "0"}] if split == "validation" else [])
            write_csv(d / f"{split}-machine-child.csv", lab,
                      [{"ImageID": "t1", "Source": "m", "LabelName": "/m/tod", "Confidence": "0.35"},
                       {"ImageID": "t2", "Source": "m", "LabelName": "/m/tod", "Confidence": "0.2"}] if split == "test" else [])
            write_csv(d / f"{split}-bbox-child.csv", ["ImageID", "Source", "LabelName"],
                      [{"ImageID": "t3", "Source": "b", "LabelName": "/m/01bl7v"}] if split == "test" else [])
        write_csv(d / "manifest-valtest.csv", ["id"], [{"id": "v4"}])
        write_csv(d / "manifest-train.csv", ["id"], [{"id": "t4"}])

    def tearDown(self):
        self.tmp.cleanup()

    def run_cmd(self, *args, ok=True):
        proc = subprocess.run([sys.executable, str(SCRIPT), str(self.d), *args], capture_output=True, text=True)
        if ok:
            self.assertEqual(proc.returncode, 0, proc.stderr)
            return json.loads(proc.stdout)
        return proc

    def test_pool_excludes_children_used_images_and_non_cc_by_and_is_hash_ranked(self):
        counts = self.run_cmd("select")
        pool = read_ids(self.d / "a3wide" / "pool-0.csv")
        # v1 human child; t1 machine child >= 0.3; t3 Girl/Boy box; v4 valtest; t4 train; t5 not CC BY.
        self.assertEqual(sorted(pool), sorted(["v0", "v2", "v3", "v5", "t0", "t2"]))
        self.assertEqual(pool, sorted(pool, key=lambda i: hashlib.sha256(("a3-wide" + i).encode()).hexdigest()))
        self.assertEqual((counts["child_excluded"], counts["used_elsewhere"], counts["not_cc_by"]), (3, 2, 1))

    def test_a_missing_exclusion_file_refuses(self):
        (self.d / "test-machine-child.csv").unlink()
        proc = self.run_cmd("select", ok=False)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail closed", proc.stderr)

    def prepare(self, logits, falconsai):
        self.run_cmd("select")
        feed = self.d / "a3wide" / "feed"
        feed.mkdir(parents=True)
        shas = {}
        for i in read_ids(self.d / "a3wide" / "pool-0.csv"):
            (feed / f"{i}.jpg").write_bytes(i.encode())
            shas[i] = hashlib.sha256(i.encode()).hexdigest()
        with open(self.d / "a3wide" / "child-screen-c.jsonl", "w") as f:
            for i, logit in logits.items():
                f.write(json.dumps({"sha256": shas[i], "screen_sha256": g.SCREEN_SHA256, "logit": logit}) + "\n")
        teacher = self.d / "teacher.jsonl"
        with open(teacher, "w") as f:
            for i, v in falconsai.items():
                f.write(json.dumps({"sha256": shas[i], "score": v, "scores": {"falconsai": v}}) + "\n")
        return teacher

    def test_only_screened_images_are_scored_and_the_set_is_frozen(self):
        low = g.pinned_screen()["strict_threshold_logit"] - 1
        teacher = self.prepare({"v0": low, "v2": low, "v3": 9.0, "t0": low, "t2": low},  # v5: no screen result
                               {"v0": 0.9, "v2": 0.2, "v3": 0.95, "t0": 0.5, "t2": 0.49})
        counts = self.run_cmd("screened")
        self.assertEqual((counts["screened"], counts["child_screen_excluded"]), (4, 2))
        self.assertEqual(sorted(read_ids(self.d / "a3wide" / "pool-0-screened.csv")), ["t0", "t2", "v0", "v2"])
        final = self.run_cmd("finalize", "--teacher", str(teacher))
        self.assertEqual(sorted(read_ids(self.d / "a3wide" / "a3-wide.csv")), ["t0", "v0"], "Falconsai >= 0.5 only")
        self.assertEqual(final["set"], 2)
        self.assertFalse(final["enough"], "under 300: the next window is due")
        self.assertEqual(final["sha256"], hashlib.sha256((self.d / "a3wide" / "a3-wide.csv").read_bytes()).hexdigest())


class AgreementTests(unittest.TestCase):
    def test_agreement_uses_the_explicit_head_at_0_5_with_wilson_intervals(self):
        import build_a3wide as b
        rows = [{"model": "m", "id": "a", "heads": {"explicit": 0.7}}, {"model": "m", "id": "b", "heads": {"explicit": 0.49}},
                {"model": "m", "id": "c", "heads": {"explicit": 0.5}}, {"model": "m", "id": "x", "heads": {"explicit": 0.9}}]
        out = b.agreement(rows, {"a", "b", "c", "d"})["m"]
        self.assertEqual((out["n"], out["agree"]), (3, 2), "only set images with a score; 0.5 agrees")
        self.assertFalse(out["passes_90"])
        lo, hi = out["ci95"]
        self.assertTrue(lo < 2 / 3 < hi)

if __name__ == "__main__":
    unittest.main()
