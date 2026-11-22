"""Seven-day retention and purge for the X evaluation capture."""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).parent.parent / "scripts" / "xcapture_retention.py"
sys.path.insert(0, str(SCRIPT.parent))
import xcapture_retention as r  # noqa: E402

DAY = 86400


def sha(i: int) -> str:
    return f"{i:064x}"


class RetentionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.d = Path(self.tmp.name) / "cap"
        self.d.mkdir(mode=0o700)
        (self.d / r.MARKER).write_text("")
        self.log = Path(self.tmp.name) / "retention.log"
        self.now = 2_000_000_000.0

    def tearDown(self):
        self.tmp.cleanup()

    def add(self, i: int, age_days: float, file: bool = True, row: bool = True, mtime_age: float | None = None):
        name = sha(i) + ".jpg"
        if file:
            p = self.d / name
            p.write_bytes(b"x" * (i + 1))
            t = self.now - (age_days if mtime_age is None else mtime_age) * DAY
            os.utime(p, (t, t))
        if row:
            with open(self.d / r.INDEX, "a") as f:
                f.write(json.dumps({"sha256": sha(i), "file": name, "bytes": i + 1,
                                    "captured_at": self.now - age_days * DAY}) + "\n")
        return name

    def test_deletes_old_rows_and_files_keeps_recent(self):
        old = self.add(1, 7.1)
        new = self.add(2, 6.9)
        counts = r.retain(self.d, 7, self.now, self.log)
        self.assertFalse((self.d / old).exists())
        self.assertTrue((self.d / new).exists())
        self.assertEqual(counts["deleted"], 1)
        self.assertEqual(counts["remaining"], 1)
        rows = [json.loads(l) for l in (self.d / r.INDEX).read_text().splitlines()]
        self.assertEqual([x["file"] for x in rows], [new])

    def test_orphan_files_by_mtime_and_rows_without_files(self):
        orphan_old = self.add(3, 8, row=False)
        orphan_new = self.add(4, 1, row=False)
        missing = self.add(5, 1, file=False)
        counts = r.retain(self.d, 7, self.now, self.log)
        self.assertFalse((self.d / orphan_old).exists())
        self.assertTrue((self.d / orphan_new).exists(), "a young orphan may still be being indexed")
        self.assertEqual(counts["orphans_deleted"], 1)
        self.assertEqual(counts["rows_without_file"], 1)
        self.assertNotIn(missing, (self.d / r.INDEX).read_text())

    def test_stale_part_files_and_unknown_files(self):
        part = self.d / (sha(6) + ".jpg.part")
        part.write_bytes(b"p")
        t = self.now - 7200
        os.utime(part, (t, t))
        stranger = self.d / "notes.txt"
        stranger.write_text("not ours")
        os.utime(stranger, (self.now - 30 * DAY,) * 2)
        counts = r.retain(self.d, 7, self.now, self.log)
        self.assertFalse(part.exists())
        self.assertEqual(counts["parts_deleted"], 1)
        self.assertTrue(stranger.exists(), "retention never touches files capture didn't make")

    def test_index_stays_private_and_log_is_counts_only(self):
        self.add(7, 1)
        self.add(8, 9)
        r.retain(self.d, 7, self.now, self.log)
        self.assertEqual(os.stat(self.d / r.INDEX).st_mode & 0o777, 0o600)
        line = self.log.read_text().strip()
        self.assertIn("event=retention", line)
        self.assertNotIn(sha(7), line)
        self.assertNotIn(".jpg", line)

    def test_status_reports_counts_age_and_last_run_without_names(self):
        self.add(9, 2)
        self.add(10, 3)
        r.retain(self.d, 7, self.now, self.log)
        st = r.status(self.d, self.now, self.log)
        self.assertEqual(st["items"], 2)
        self.assertEqual(st["oldest_age_hours"], 72.0)
        self.assertIsNotNone(st["last_retention_run"])
        self.assertNotIn(".jpg", json.dumps(st))

    def test_purge_removes_only_capture_files_and_needs_marker(self):
        self.add(11, 1)
        stranger = self.d / "keep.txt"
        stranger.write_text("x")
        counts = r.purge(self.d, self.log)
        self.assertEqual(counts["purged"], 2)  # image + index
        self.assertEqual(sorted(os.listdir(self.d)), ["keep.txt"])
        with self.assertRaises(SystemExit):
            r.purge(self.d, self.log)  # marker gone: refuses

    def test_derived_rows_follow_their_images(self):
        keep = self.add(20, 1)
        gone = self.add(21, 31)  # past 30 days: retention deletes this image
        derived = self.d / "derived" / "teacher"
        derived.mkdir(parents=True)
        cache = derived / "abc.jsonl"
        cache.write_text(json.dumps({"sha256": sha(20), "score": 0.1}) + "\n" + json.dumps({"sha256": sha(21), "score": 0.9}) + "\n")
        split = self.d / "derived" / "x-split.csv"
        split.write_text("id,file,role\n" + f"{sha(20)},/xcapture/{keep},train\n" + f"{sha(21)},/xcapture/{gone},xtest\n")
        for f in (cache, split):
            os.utime(f, (self.now - 60,) * 2)
        old = self.d / "derived" / "old-scores.jsonl"
        old.write_text(json.dumps({"id": sha(20), "score": 0.2}) + "\n")
        os.utime(old, (self.now - 31 * DAY,) * 2)
        counts = r.retain(self.d, 30, self.now, self.log)
        self.assertNotIn(sha(21), cache.read_text())
        self.assertIn(sha(20), cache.read_text())
        self.assertEqual(split.read_text().splitlines()[0], "id,file,role", "csv header kept")
        self.assertNotIn(sha(21), split.read_text())
        self.assertFalse(old.exists(), "derived files past the cutoff go even if their image remains")
        self.assertEqual(counts["derived_rows_dropped"], 2)
        self.assertEqual(counts["derived_files_deleted"], 1)
        self.assertEqual(os.stat(cache).st_mode & 0o777, 0o600)

    def test_purge_removes_derived_data_too(self):
        self.add(22, 1)
        (self.d / "derived" / "teacher").mkdir(parents=True)
        (self.d / "derived" / "teacher" / "x.jsonl").write_text("{}")
        r.purge(self.d, self.log)
        self.assertFalse((self.d / "derived").exists())

    def test_cli_guards(self):
        def run(*args):
            return subprocess.run([sys.executable, str(SCRIPT), "--dir", str(self.d), "--log", str(self.log), *args],
                                  capture_output=True, text=True)
        self.assertNotEqual(run("--days", "31").returncode, 0, "retention can't be lengthened past 30 days")
        self.assertEqual(run("--days", "30").returncode, 0)
        self.assertNotEqual(run("--purge").returncode, 0, "purge needs --yes")
        link = Path(self.tmp.name) / "link"
        link.symlink_to(self.d)
        proc = subprocess.run([sys.executable, str(SCRIPT), "--dir", str(link), "--log", str(self.log)],
                              capture_output=True, text=True)
        self.assertNotEqual(proc.returncode, 0, "a symlinked folder is refused")
        self.assertEqual(run().returncode, 0)


if __name__ == "__main__":
    unittest.main()
