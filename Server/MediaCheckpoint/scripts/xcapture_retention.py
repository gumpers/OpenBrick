#!/usr/bin/env python3
"""Thirty-day retention for the X capture (checkpoint/xcapture.py). The maintainer set 30 days on
17 November 2026; the strict rule deletes images and every per-image derivative with them.

    xcapture_retention.py --dir ~/.local/share/openbrick/still-xcapture            # hourly, from systemd
    xcapture_retention.py --dir ~/.local/share/openbrick/still-xcapture --status   # counts only
    xcapture_retention.py --dir ~/.local/share/openbrick/still-xcapture --purge --yes

Retention deletes:
- index rows whose captured_at is older than --days, with their image files;
- orphan image files (no index row) whose mtime is older than --days;
- index rows whose file no longer exists;
- `.part` leftovers older than an hour.
The index is rewritten under the same lock capture appends with. Each run appends one count-only
line to the log. No file names, hashes or scores are logged or printed.

--purge deletes every capture file now: images, `.part` files, the index and the marker. Only
names capture itself creates are touched, and only inside --dir, which must hold the capture
marker. Turning capture off doesn't purge; the data is left to retention.
"""
from __future__ import annotations

import argparse
import fcntl
import json
import os
import re
import sys
import time
from datetime import datetime
from pathlib import Path

INDEX = "index.jsonl"
MARKER = ".still-xcapture"
IMAGE = re.compile(r"^[0-9a-f]{64}\.(jpg|png|webp|gif|bin)$")
SHA = re.compile(r"(?<![0-9a-f])[0-9a-f]{64}(?![0-9a-f])")
PART = re.compile(r"^[0-9a-f]{64}\.(jpg|png|webp|gif|bin)\.part$")
DEFAULT_LOG = Path.home() / ".local/state/still/xcapture-retention.log"


def capture_dir(path: str) -> Path:
    d = Path(path).expanduser()
    if d.is_symlink() or not d.is_dir():
        raise SystemExit("capture folder missing, not a directory, or a symlink")
    return d.resolve()


def log_line(log: Path, **counts: object) -> None:
    log.parent.mkdir(parents=True, exist_ok=True)
    with open(log, "a", encoding="utf-8") as f:
        f.write(datetime.now().astimezone().isoformat(timespec="seconds") + " "
                + " ".join(f"{k}={v}" for k, v in counts.items()) + "\n")


def retain(d: Path, days: float, now: float, log: Path | None) -> dict:
    cutoff = now - days * 86400
    counts = {"checked": 0, "deleted": 0, "orphans_deleted": 0, "rows_without_file": 0, "parts_deleted": 0,
              "remaining": 0, "bytes_freed": 0}
    index = d / INDEX
    kept_files: set[str] = set()
    if index.exists():
        fd = os.open(index, os.O_RDWR)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            with open(index, encoding="utf-8") as f:
                lines = f.readlines()
            keep = []
            for line in lines:
                try:
                    row = json.loads(line)
                    name = row["file"]
                    when = float(row["captured_at"])
                except (ValueError, KeyError, TypeError):
                    continue  # malformed lines are dropped
                if not IMAGE.match(name):
                    continue
                counts["checked"] += 1
                path = d / name
                if when < cutoff:
                    if path.exists():
                        counts["bytes_freed"] += path.stat().st_size
                        path.unlink()
                    counts["deleted"] += 1
                elif not path.exists():
                    counts["rows_without_file"] += 1
                else:
                    keep.append(line if line.endswith("\n") else line + "\n")
                    kept_files.add(name)
            tmp = d / (INDEX + ".tmp")
            out = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            try:
                os.write(out, "".join(keep).encode())
            finally:
                os.close(out)
            os.replace(tmp, index)
        finally:
            os.close(fd)
    for entry in d.iterdir():
        name = entry.name
        if IMAGE.match(name) and name not in kept_files and entry.stat().st_mtime < cutoff:
            counts["bytes_freed"] += entry.stat().st_size
            entry.unlink()
            counts["orphans_deleted"] += 1
        elif PART.match(name) and entry.stat().st_mtime < now - 3600:
            entry.unlink()
            counts["parts_deleted"] += 1
    counts["remaining"] = sum(1 for e in d.iterdir() if IMAGE.match(e.name))
    counts.update(retain_derived(d, cutoff))
    if log:
        log_line(log, event="retention", days=days, **counts)
    return counts


def retain_derived(d: Path, cutoff: float) -> dict:
    """Per-image data derived from the images (teacher labels, split rows, scores, child screen)
    lives under derived/ and goes with its image: rows whose image is gone are dropped, and files
    older than the cutoff are deleted. Counts only."""
    counts = {"derived_rows_dropped": 0, "derived_files_deleted": 0}
    root = d / "derived"
    if not root.is_dir() or root.is_symlink():
        return counts
    live = {e.name.split(".")[0] for e in d.iterdir() if IMAGE.match(e.name)}
    for f in sorted(root.rglob("*")):
        if not f.is_file() or f.is_symlink():
            continue
        if f.stat().st_mtime < cutoff:
            f.unlink()
            counts["derived_files_deleted"] += 1
            continue
        if f.suffix not in (".jsonl", ".csv"):
            continue
        lines = f.read_text(encoding="utf-8").splitlines(keepends=True)
        keep = []
        for i, line in enumerate(lines):
            if f.suffix == ".csv" and i == 0:
                keep.append(line)
                continue
            shas = SHA.findall(line)
            if shas and not any(s in live for s in shas):
                counts["derived_rows_dropped"] += 1
                continue
            keep.append(line)
        if len(keep) != len(lines):
            tmp = f.with_name(f.name + ".tmp")
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            try:
                os.write(fd, "".join(keep).encode())
            finally:
                os.close(fd)
            os.replace(tmp, f)
    return counts


def status(d: Path, now: float, log: Path) -> dict:
    items, size, oldest = 0, 0, None
    index = d / INDEX
    if index.exists():
        with open(index, encoding="utf-8") as f:
            for line in f:
                try:
                    row = json.loads(line)
                except ValueError:
                    continue
                items += 1
                size += int(row.get("bytes", 0))
                oldest = min(oldest, row["captured_at"]) if oldest is not None else row["captured_at"]
    last = None
    if log.exists():
        lines = [l for l in log.read_text().splitlines() if "event=retention" in l]
        last = lines[-1].split(" ", 1)[0] if lines else None
    return {"items": items, "bytes": size,
            "oldest_age_hours": None if oldest is None else round((now - oldest) / 3600, 1),
            "files_on_disk": sum(1 for e in d.iterdir() if IMAGE.match(e.name)),
            "last_retention_run": last}


def purge(d: Path, log: Path | None) -> dict:
    if not (d / MARKER).exists():
        raise SystemExit("refusing to purge: the folder has no capture marker")
    counts = {"purged": 0, "bytes_freed": 0}
    for entry in d.iterdir():
        if entry.is_file() and not entry.is_symlink() and (
                IMAGE.match(entry.name) or PART.match(entry.name) or entry.name in (INDEX, INDEX + ".tmp")):
            counts["bytes_freed"] += entry.stat().st_size
            entry.unlink()
            counts["purged"] += 1
    derived = d / "derived"
    if derived.is_dir() and not derived.is_symlink():
        for f in sorted(derived.rglob("*"), reverse=True):
            if f.is_file() and not f.is_symlink():
                counts["bytes_freed"] += f.stat().st_size
                f.unlink()
                counts["purged"] += 1
            elif f.is_dir():
                f.rmdir()
        derived.rmdir()
    (d / MARKER).unlink()
    if log:
        log_line(log, event="purge", **counts)
    return counts


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", required=True)
    ap.add_argument("--days", type=float, default=30.0)
    ap.add_argument("--log", default=str(DEFAULT_LOG))
    ap.add_argument("--status", action="store_true")
    ap.add_argument("--purge", action="store_true")
    ap.add_argument("--yes", action="store_true", help="required with --purge")
    a = ap.parse_args()
    if not 0 < a.days <= 30:
        raise SystemExit("--days must be within (0, 30]: the maintainer's retention limit is 30 days")
    d = capture_dir(a.dir)
    log = Path(a.log).expanduser()
    if a.status:
        print(json.dumps(status(d, time.time(), log)))
    elif a.purge:
        if not a.yes:
            raise SystemExit("--purge deletes every captured item now; add --yes")
        print(json.dumps(purge(d, log)))
    else:
        print(json.dumps(retain(d, a.days, time.time(), log)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
