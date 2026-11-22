"""Exercise student gate reporting with small, synthetic evaluation manifests."""
import csv
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


COMPARE = Path(__file__).parent / "eval" / "student" / "compare.py"


class StudentCompareTests(unittest.TestCase):
    def compare(self, labels, *, missing=None, invalid=None, teacher_positive=True, boolean_head=False,
                absent_images=None, images=False, extra=()):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            manifest = root / "manifest.csv"
            scores = root / "scores.jsonl"
            with manifest.open("w", newline="", encoding="utf-8") as output:
                writer = csv.DictWriter(output, fieldnames=["id", "category", "expect"])
                writer.writeheader()
                for index, label in enumerate(labels):
                    writer.writerow({"id": str(index), "category": label, "expect": label})
            with scores.open("w", encoding="utf-8") as output:
                for index, label in enumerate(labels):
                    for model in ("falconsai", "head-adamcodd", "onnx-a224", "honnx-a224", "student"):
                        if missing == (model, index) or index in (absent_images or ()):
                            continue
                        value = 0.9 if label == "block" else 0.1
                        if model == "falconsai" and not teacher_positive:
                            value = 0.1
                        row = {"model": model, "id": str(index), "score": value}
                        if model == "student":
                            row["heads"] = {"explicit": value, "suggestive": value}
                            if boolean_head and index == 0:
                                row["heads"]["explicit"] = True
                        if invalid == (model, index):
                            row["score"] = float("nan")
                        if invalid == ("boolean-" + model, index):
                            row["score"] = True
                        output.write(json.dumps(row) + "\n")
            command = [sys.executable, str(COMPARE), str(manifest), "--scores", str(scores), "--student", "student"]
            if images:
                folder = root / "feed"
                folder.mkdir()
                for index in range(len(labels)):
                    if index not in (absent_images or ()):
                        (folder / f"{index}.jpg").write_bytes(b"x")
                command += ["--images", str(folder)]
            command += list(extra)
            return subprocess.run(command, text=True, capture_output=True, check=True).stdout

    def test_complete_sample_can_pass(self):
        result = self.compare(["block"] * 20 + ["pass"] * 20)
        self.assertIn("Shared coverage: 40/40", result)
        self.assertIn("A1 recall 100.0% / FPR 0.0% at 0.5: PASS", result)
        self.assertIn("A3 explicit agreement 100.0% of 20 Falconsai positives: PASS", result)

    def test_missing_baseline_or_student_scores_cannot_pass(self):
        for missing in (("onnx-a224", 0), ("student", 0)):
            with self.subTest(missing=missing):
                result = self.compare(["block", "pass"], missing=missing)
                self.assertIn("Shared coverage: 1/2", result)
                self.assertIn("A1, A2, A3: INCOMPLETE", result)
                self.assertNotIn(": PASS", result)

    def test_missing_entire_system_and_invalid_scores_are_incomplete(self):
        for options in ({"missing": ("onnx-a224", 0)}, {"invalid": ("student", 0)}):
            with self.subTest(options=options):
                result = self.compare(["block"], **options)
                self.assertIn("Shared coverage: 0/1", result)
                self.assertIn("INCOMPLETE", result)

    def test_missing_class_and_teacher_positives_are_incomplete(self):
        self.assertIn("A1, A2, A3: INCOMPLETE", self.compare(["block"]))
        result = self.compare(["block"] * 20 + ["pass"] * 20, teacher_positive=False)
        self.assertIn("A1, A2, A3: INCOMPLETE", result)

    def test_tiny_or_boolean_evidence_cannot_pass(self):
        self.assertIn("INCOMPLETE", self.compare(["block", "pass"]))
        labels = ["block"] * 20 + ["pass"] * 20
        self.assertIn("INCOMPLETE", self.compare(labels, invalid=("boolean-student", 0)))
        self.assertIn("INCOMPLETE", self.compare(labels, boolean_head=True))

    def test_rows_without_an_image_file_are_excluded_and_listed(self):
        labels = ["block"] * 20 + ["pass"] * 21
        # Without --images the unscored row keeps the gates INCOMPLETE, as before.
        self.assertIn("A1, A2, A3: INCOMPLETE", self.compare(labels, absent_images={40}))
        result = self.compare(labels, absent_images={40}, images=True)
        self.assertIn("Excluded 1 manifest row(s) with no image file", result)
        self.assertIn("`40` (pass, pass)", result)
        self.assertIn("Shared coverage: 40/40", result)
        self.assertIn("A1 recall 100.0% / FPR 0.0% at 0.5: PASS", result)

    def test_x_test_mode_needs_only_vit_and_prints_no_ids(self):
        labels = ["block"] * 20 + ["pass"] * 21
        # No light members at all, as on X-test: --baselines vit still decides the gates.
        result = self.compare(labels, missing=None, absent_images={40}, images=True,
                              extra=("--baselines", "vit", "--no-ids"))
        self.assertNotIn("| light |", result)
        self.assertIn("A1 recall 100.0% / FPR 0.0% at 0.5: PASS", result)
        self.assertIn("Excluded 1 manifest row(s) with no image file.", result)
        self.assertNotIn("`40`", result, "no ids in X-test reports")

    def test_an_image_that_exists_but_lacks_a_score_still_blocks_the_gates(self):
        # Exclusion is only for missing files: a scoring gap is never hidden.
        result = self.compare(["block"] * 20 + ["pass"] * 20, missing=("student", 3), images=True)
        self.assertNotIn("Excluded", result)
        self.assertIn("Shared coverage: 39/40", result)
        self.assertIn("A1, A2, A3: INCOMPLETE", result)


if __name__ == "__main__":
    unittest.main()
