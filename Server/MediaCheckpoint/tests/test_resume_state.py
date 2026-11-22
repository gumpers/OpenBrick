"""Saved training states: old fingerprint formats still match, and mismatches are never destroyed."""
import os
import sys
import tempfile
import unittest
from datetime import datetime
from pathlib import Path

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "eval", "student"))
from resume_state import KEEP, decide, differing_keys, labels_sha256, normalize, set_aside_run  # noqa: E402

CURRENT = {"arch": "mnv3l", "epochs": 30, "explicit_pos_weight": 1.0, "split_sha256": "s", "teacher_sha256": ["t"],
           "extra_split_sha256": [], "init_sha256": "i", "train_batches": 122, "order": "epoch-permutation-v1",
           "labels_sha256": "L"}
# A state saved by 4d31c30 (before labels_sha256): its teacher file hash pins the labels.
SAVED_4D31C30 = {k: v for k, v in CURRENT.items() if k != "labels_sha256"}


class FingerprintTests(unittest.TestCase):
    def test_a_state_saved_before_pr_66_matches_the_same_run_now(self):
        # Before #66: one teacher hash as a string, and no extra_split_sha256 key.
        old = {k: v for k, v in SAVED_4D31C30.items() if k not in ("extra_split_sha256", "explicit_pos_weight")}
        old["teacher_sha256"] = "t"
        self.assertEqual(differing_keys(old, CURRENT), [])
        self.assertEqual(differing_keys({**old, "teacher_sha256": "u"}, CURRENT), ["teacher_sha256"])

    def test_a_state_without_feature_weight_matches_a_run_without_feature_distillation(self):
        self.assertEqual(differing_keys(CURRENT, {**CURRENT, "feature_weight": 0.0}), [])
        self.assertEqual(differing_keys(CURRENT, {**CURRENT, "feature_weight": 1.0}), ["feature_weight"])

    def test_states_without_ema_or_select_match_the_defaults(self):
        self.assertEqual(differing_keys(CURRENT, {**CURRENT, "ema_decay": 0.0, "select": "best"}), [])
        self.assertEqual(differing_keys(CURRENT, {**CURRENT, "ema_decay": 0.999, "select": "last"}),
                         ["ema_decay", "select"])

    def test_one_old_teacher_never_matches_two(self):
        self.assertEqual(differing_keys({**SAVED_4D31C30, "teacher_sha256": "t"}, {**CURRENT, "teacher_sha256": ["t", "u"]}),
                         ["teacher_sha256"])

    def test_labels_hash_replaces_the_shared_cache_file_hash(self):
        # Another run appended labels to the shared teacher cache: the file hash changed, the labels this run uses didn't.
        self.assertEqual(differing_keys(CURRENT, {**CURRENT, "teacher_sha256": ["t2"]}), [])
        self.assertEqual(differing_keys(CURRENT, {**CURRENT, "labels_sha256": "M"}), ["labels_sha256"])
        # A 4d31c30 state still resumes while the cache file is unchanged, and refuses once it changes.
        self.assertEqual(differing_keys(SAVED_4D31C30, CURRENT), [])
        self.assertEqual(differing_keys(SAVED_4D31C30, {**CURRENT, "teacher_sha256": ["t2"]}), ["teacher_sha256"])

    def test_labels_hash_depends_on_images_labels_and_order(self):
        a = labels_sha256([("x", [0.1, 0.9]), ("y", [0.5, 0.5])])
        self.assertEqual(a, labels_sha256([("x", [0.1, 0.9]), ("y", [0.5, 0.5])]))
        self.assertNotEqual(a, labels_sha256([("y", [0.5, 0.5]), ("x", [0.1, 0.9])]))
        self.assertNotEqual(a, labels_sha256([("x", [0.1, 0.8]), ("y", [0.5, 0.5])]))

    def test_decide(self):
        self.assertEqual(decide(CURRENT, CURRENT, restart=False), ("resume", []))
        self.assertEqual(decide({**CURRENT, "epochs": 20}, CURRENT, restart=False), ("refuse", ["epochs"]))
        self.assertEqual(decide({**CURRENT, "epochs": 20}, CURRENT, restart=True), ("restart", ["epochs"]))

    def test_real_differences_are_named(self):
        self.assertEqual(differing_keys({**SAVED_4D31C30, "epochs": 20, "teacher_sha256": "u"}, CURRENT),
                         ["epochs", "teacher_sha256"])
        self.assertEqual(differing_keys({**CURRENT, "extra_split_sha256": ["x"]}, CURRENT), ["extra_split_sha256"])

    def test_a_missing_or_new_key_is_a_difference(self):
        self.assertEqual(differing_keys({**CURRENT, "added_later": 1}, CURRENT), ["added_later"])
        self.assertEqual(differing_keys(None, CURRENT), ["fingerprint"])

    def test_normalize_leaves_its_input_alone(self):
        old = {"teacher_sha256": "t"}
        normalize(old)
        self.assertEqual(old, {"teacher_sha256": "t"})


class SetAsideTests(unittest.TestCase):
    def test_moves_state_and_outputs_but_keeps_inputs_and_never_overwrites(self):
        with tempfile.TemporaryDirectory() as d:
            out = Path(d)
            now = datetime(2026, 11, 17, 15, 0, 0)
            for name in ("train-state.pt", "student.safetensors", "run.json", "split.csv", "timings.txt",
                         "twin-valtest.jsonl", "twin-holdout.jsonl", "report.md", "calibration.json"):
                (out / name).write_bytes(b"first " + name.encode())
            (out / "coreml").mkdir()
            first = set_aside_run(out, now)
            (out / "train-state.pt").write_bytes(b"second")
            second = set_aside_run(out, now)
            self.assertEqual(first.name, "set-aside-20261117T150000")
            self.assertEqual(second.name, "set-aside-20261117T150000-1")
            self.assertEqual(sorted(p.name for p in first.iterdir()),
                             ["calibration.json", "coreml", "report.md", "run.json", "student.safetensors",
                              "train-state.pt", "twin-holdout.jsonl", "twin-valtest.jsonl"])
            self.assertEqual((first / "train-state.pt").read_bytes(), b"first train-state.pt")
            self.assertEqual((second / "train-state.pt").read_bytes(), b"second")
            self.assertTrue((out / "split.csv").exists(), "inputs stay for the new run")
            self.assertEqual(sorted(p.name for p in out.iterdir() if not p.name.startswith("set-aside-")),
                             sorted(KEEP[:1] + ("timings.txt",)))


    def test_a_failed_move_leaves_the_state_in_place(self):
        from unittest import mock
        with tempfile.TemporaryDirectory() as d:
            out = Path(d)
            (out / "train-state.pt").write_bytes(b"state")
            (out / "student.safetensors").write_bytes(b"w")
            real = Path.rename

            def failing(self, target):
                if self.name == "student.safetensors":
                    raise OSError("simulated")
                return real(self, target)

            with mock.patch.object(Path, "rename", failing), self.assertRaises(OSError):
                set_aside_run(out, datetime(2026, 11, 17, 15, 0, 0))
            self.assertEqual((out / "train-state.pt").read_bytes(), b"state", "so the next attempt refuses again")


if __name__ == "__main__":
    unittest.main()
