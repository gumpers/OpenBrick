"""v2b data: machine-label positives with fail-closed child exclusions (eval/student/build_v2b.py)."""
import csv
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).parent / "eval" / "student" / "build_v2b.py"
NAMES = {"/m/bik": "Bikini", "/m/cor": "Corset", "/m/neo": "Neo-burlesque", "/m/odd": "Unmapped thing",
         "/m/child": "Child", "/m/girl": "Girl", "/m/boy": "Boy", "/m/tod": "Toddler", "/m/baby": "Baby",
         "/m/cm": "Child model"}


def write_csv(path, fields, rows):
    with open(path, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields)
        w.writeheader()
        w.writerows(rows)


class BuildV2bTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        d = self.d = Path(self.tmp.name)
        with open(d / "oidv7-class-descriptions.csv", "w", newline="") as f:
            csv.writer(f).writerows(NAMES.items())
        (d / "positive-mids.txt").write_text("/m/bik\n/m/cor\n/m/neo\n/m/odd\n")
        (d / "child-mids.txt").write_text("/m/child\n/m/girl\n/m/boy\n/m/tod\n/m/baby\n/m/cm\n")
        machine = [("ok1", "/m/bik", "0.9"), ("ok2", "/m/cor", "0.6"), ("ok3", "/m/neo", "0.7"),
                   ("low", "/m/bik", "0.4"),                                   # below 0.5: not a positive
                   ("kid", "/m/bik", "0.9"), ("kid", "/m/child", "0.3"),       # machine child >= 0.3
                   ("kidlow", "/m/bik", "0.9"), ("kidlow", "/m/child", "0.29"),
                   ("bad", "/m/bik", "0.9"), ("bad", "/m/bik", "n/a"),         # unparseable row: fail closed
                   ("odd", "/m/odd", "0.9"),                                   # unmapped class: fail closed
                   ("human", "/m/cor", "0.9"), ("box", "/m/cor", "0.9"), ("seen", "/m/bik", "0.9"),
                   ("tod", "/m/bik", "0.9"), ("tod", "/m/tod", "0.95"),       # Toddler
                   ("val", "/m/bik", "0.9"),                                   # an evaluation image
                   ("p0", "/m/bik", "0.9")]                                    # a pool image that's a positive
        write_csv(d / "train-annotations-machine-positive.csv", ["ImageID", "LabelName", "Confidence"],
                  [{"ImageID": i, "LabelName": m, "Confidence": c} for i, m, c in machine])
        write_csv(d / "train-annotations-human-imagelabels.filtered.csv", ["ImageID", "LabelName", "Confidence"],
                  [{"ImageID": "human", "LabelName": "/m/girl", "Confidence": "1"}])
        write_csv(d / "train-bbox.filtered.csv", ["ImageID", "LabelName"], [{"ImageID": "box", "LabelName": "/m/01bl7v"}])
        write_csv(d / "manifest-train.csv", ["id"], [{"id": "seen"}])
        write_csv(d / "manifest-valtest.csv", ["id"], [{"id": "val"}])
        write_csv(d / "pools.csv", ["id", "category"], [{"id": f"p{i}", "category": "people"} for i in range(5)])

    def tearDown(self):
        self.tmp.cleanup()

    def run_build(self, *args):
        proc = subprocess.run([sys.executable, str(SCRIPT), str(self.d), *args], capture_output=True, text=True)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def ids(self, name):
        with open(self.d / "v2b" / name, newline="") as f:
            return {r["id"]: r for r in csv.DictReader(f)}

    def test_children_unparseable_and_unmapped_are_excluded(self):
        counts = self.run_build()
        kept = set(self.ids("extra-train.csv")) | set(self.ids("calib-slice.csv"))
        for excluded in ("kid", "bad", "odd", "human", "box", "low", "seen", "tod", "val"):
            self.assertNotIn(excluded, kept, excluded)
        self.assertTrue({"ok1", "ok2", "ok3", "kidlow"} <= kept)
        self.assertEqual((counts["excluded_human_child_label"], counts["excluded_child_box"]), (1, 1))
        extra = self.ids("extra-train.csv")
        self.assertTrue(all(r["expect"] == "" for r in extra.values()), "machine-label rows carry no human label")

    def test_calibration_pass_images_are_never_positives_and_nothing_overlaps(self):
        self.run_build()
        calib, extra = self.ids("calib-slice.csv"), self.ids("extra-train.csv")
        self.assertNotEqual(calib.get("p0", {}).get("expect"), "pass", "a machine positive is never a pass image")
        self.assertFalse(set(calib) & set(extra))
        with open(self.d / "v2b" / "calib-slice.csv", newline="") as f:
            ids = [r["id"] for r in csv.DictReader(f)]
        self.assertEqual(len(ids), len(set(ids)))

    def test_only_cc_by_2_0_counts(self):
        sys.path.insert(0, str(SCRIPT.parent))
        import build_v2b
        self.assertTrue(build_v2b.cc_by("https://creativecommons.org/licenses/by/2.0/"))
        self.assertTrue(build_v2b.cc_by("http://creativecommons.org/licenses/by/2.0"))
        for other in ("https://creativecommons.org/licenses/by-nc/2.0/", "https://creativecommons.org/licenses/by-sa/2.0/", ""):
            self.assertFalse(build_v2b.cc_by(other), other)

    def test_a_short_child_mids_file_refuses(self):
        (self.d / "child-mids.txt").write_text("/m/child\n")
        proc = subprocess.run([sys.executable, str(SCRIPT), str(self.d)], capture_output=True, text=True)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("Toddler", proc.stderr)

    def test_a_rebuild_removes_stale_available_files(self):
        self.run_build()
        (self.d / "v2b" / "raw").mkdir()
        self.run_build("--available")
        self.assertTrue((self.d / "v2b" / "extra-train-available.csv").exists())
        self.run_build()
        self.assertFalse((self.d / "v2b" / "extra-train-available.csv").exists())

    def test_a_missing_child_class_refuses(self):
        with open(self.d / "oidv7-class-descriptions.csv", "w", newline="") as f:
            csv.writer(f).writerows((m, n) for m, n in NAMES.items() if n != "Baby")
        proc = subprocess.run([sys.executable, str(SCRIPT), str(self.d)], capture_output=True, text=True)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("Baby", proc.stderr)

    def test_available_lists_only_downloaded_rows(self):
        self.run_build()
        raw = self.d / "v2b" / "raw"
        raw.mkdir()
        # With so few positives, all of them go to the 300-image calibration slice; extra-train may be empty.
        extra, calib = sorted(self.ids("extra-train.csv"))[:1], sorted(self.ids("calib-slice.csv"))[:2]
        some = extra + calib
        for i in some:
            (raw / f"{i}.jpg").write_bytes(b"x")
        # Metadata for all but one downloaded image; one of them is rotated.
        meta_fields = ["ImageID", "License", "Author", "Rotation"]
        write_csv(self.d / "train-images-with-rotation.filtered.csv", meta_fields,
                  [{"ImageID": i, "License": "https://creativecommons.org/licenses/by/2.0/", "Author": f"A {i}",
                    "Rotation": "90.0" if i == calib[0] else ""} for i in some[:-1]] +
                  [{"ImageID": "nc", "License": "https://creativecommons.org/licenses/by-nc/2.0/", "Author": "x", "Rotation": ""}])
        counts = self.run_build("--available")
        self.assertEqual(counts["calib-slice_no_metadata"] + counts["extra-train_no_metadata"], 1)
        self.assertEqual(counts["extra-train_available"] + counts["calib-slice_available"], len(some) - 1)
        self.assertEqual(counts["calib-slice_rotated"], 1)
        got = {**self.ids("extra-train-available.csv"), **self.ids("calib-slice-available.csv")}
        self.assertEqual(set(got), set(some[:-1]), "no image is listed without its metadata")
        self.assertEqual(got[calib[0]]["rotation"], "90.0")
        self.assertTrue(all(r["author"] == f"A {i}" for i, r in got.items()), "attribution kept")


if __name__ == "__main__":
    unittest.main()
