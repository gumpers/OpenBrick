#!/usr/bin/env python3
"""A3-wide: the larger explicit-agreement set (docs/ON-DEVICE-MODEL.md, "Measurement fixes,
pre-registered 18 November"). Stdlib; the GPU steps are child_calibrate.py screen and teacher.py.

    build_a3wide.py DATA select [--window 0]   # pool window -> DATA/a3wide/pool-<w>.csv, then --download
    build_a3wide.py DATA select --window 0 --download
    # prepare.py feed a3wide/raw a3wide/pool-0.csv a3wide/feed; GPU under the guard:
    #   child_calibrate.py screen a3wide/pool-0.csv a3wide/feed a3wide/child-screen-c.jsonl
    build_a3wide.py DATA screened --window 0    # pool rows that pass the screen (strict): the only ones scored
    # GPU under the guard: teacher.py --split a3wide/pool-0-screened.csv --images a3wide/feed
    build_a3wide.py DATA finalize --teacher CACHE.jsonl   # -> DATA/a3wide/a3-wide.csv, frozen with its hash
    build_a3wide.py DATA score --run RUN [--variants fp16,int8,pal6]   # eval image: RUN/a3-wide.json

Pool: Open Images V7 validation and test images (CC BY 2.0) in no training, calibration or valtest
manifest, ranked by sha256("a3-wide" + id); window w is ranks [30,000 w, 30,000 (w + 1)). Child
exclusions before scoring, failing closed: human child labels (any confidence > 0), machine child
classes >= 0.3, Girl/Boy boxes, a missing or unparseable exclusion file, and later the pinned screen
(c) with the strict threshold. Set: every pool image whose Falconsai score is >= 0.5. If that's under
300, the next window is added (up to 4 windows, 120,000 images). Counts only on stdout.
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import sys
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
WINDOW = 30_000
MAX_WINDOWS = 4
MIN_SET = 300
CHILD_NAMES = {"Child", "Toddler", "Baby", "Child model", "Boy", "Girl"}
CHILD_BOXES = {"/m/05r655", "/m/01bl7v"}  # Girl, Boy
CC_BY = "creativecommons.org/licenses/by/2.0"
SPLITS = {"validation": ("validation-images-with-rotation.csv", "validation-annotations-human-imagelabels.csv",
                         "validation-machine-child.csv", "validation-bbox-child.csv"),
          "test": ("test-images-with-rotation.csv", "test-annotations-human-imagelabels.csv",
                   "test-machine-child.csv", "test-bbox-child.csv")}


def rank(image_id: str) -> str:
    return hashlib.sha256(("a3-wide" + image_id).encode()).hexdigest()


def _rows(path: Path):
    try:
        with open(path, newline="", encoding="utf-8") as f:
            yield from csv.DictReader(f)
    except OSError:
        raise SystemExit(f"refusing: {path.name} is missing (the child exclusions fail closed)") from None


def used_ids(d: Path) -> set[str]:
    """Every image a training, calibration or evaluation manifest already uses."""
    used = set()
    for name in ("manifest-train.csv", "manifest-valtest.csv", "v2b/extra-train.csv", "v2b/calib-slice.csv",
                 "child-calib/manifest.csv"):
        if (d / name).exists():
            used |= {r["id"] for r in _rows(d / name)}
    return used


def child_ids(d: Path) -> set[str]:
    names = {r[0]: r[1] for r in csv.reader(open(d / "oidv7-class-descriptions.csv", encoding="utf-8"))}
    child_mids = {m for m, n in names.items() if n in CHILD_NAMES}
    if {names[m] for m in child_mids} != CHILD_NAMES:
        raise SystemExit("refusing: a child class is missing from the class descriptions")
    out = set()
    for split, (_, human, machine, boxes) in SPLITS.items():
        for r in _rows(d / human):
            if r.get("LabelName") in child_mids:
                try:
                    present = float(r["Confidence"]) > 0
                except (KeyError, ValueError, TypeError):
                    present = True
                if present:
                    out.add(r["ImageID"])
        for r in _rows(d / machine):
            if r.get("LabelName") in child_mids:
                try:
                    if float(r["Confidence"]) >= 0.3:
                        out.add(r["ImageID"])
                except (KeyError, ValueError, TypeError):
                    out.add(r.get("ImageID", ""))
        for r in _rows(d / boxes):
            if r.get("LabelName") in CHILD_BOXES:
                out.add(r["ImageID"])
    return out


def cmd_select(a) -> dict:
    d = Path(a.data)
    if not 0 <= a.window < MAX_WINDOWS:
        raise SystemExit(f"--window is 0..{MAX_WINDOWS - 1}")
    used, child = used_ids(d), child_ids(d)
    pool, counts = [], {"candidates": 0, "used_elsewhere": 0, "child_excluded": 0, "not_cc_by": 0}
    for split, (images, *_rest) in SPLITS.items():
        for r in _rows(d / images):
            counts["candidates"] += 1
            i = r["ImageID"]
            if i in used:
                counts["used_elsewhere"] += 1
            elif i in child:
                counts["child_excluded"] += 1
            elif CC_BY not in (r.get("License") or ""):
                counts["not_cc_by"] += 1
            else:
                pool.append({"id": i, "split": split, "category": "a3_wide", "expect": "", "labels": "",
                             "rotation": r.get("Rotation") or "", "license": r["License"],
                             "author": r.get("Author") or "", "source": "openimages-v7-" + split})
    pool.sort(key=lambda r: rank(r["id"]))
    window = pool[a.window * WINDOW:(a.window + 1) * WINDOW]
    out = d / "a3wide"
    out.mkdir(exist_ok=True)
    path = out / f"pool-{a.window}.csv"
    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(window[0]))
        w.writeheader()
        w.writerows(window)
    counts.update(window=a.window, pool=len(pool), selected=len(window),
                  sha256=hashlib.sha256(path.read_bytes()).hexdigest())
    if a.download:
        sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        import build_openimages as bo  # noqa: E402

        bo.download(str(out), window)
        counts["downloaded"] = sum((out / "raw" / f"{r['id']}.jpg").exists() for r in window)
    return counts


def _sha(path: Path) -> str | None:
    try:
        return hashlib.sha256(path.read_bytes()).hexdigest()
    except OSError:
        return None


def cmd_screened(a) -> dict:
    """Pool rows whose prepared image passes the pinned child screen at the strict threshold. Only
    these go to the teacher, so the exclusions apply before scoring (fail closed)."""
    import xcapture_guard as guard

    guard.require_pinned_screen()
    d = Path(a.data) / "a3wide"
    screen = guard.jsonl_by_sha(d / "child-screen-c.jsonl")
    counts = {"pool": 0, "missing_image": 0, "child_screen_excluded": 0, "screened": 0}
    keep, fields = [], None
    for r in _rows(d / f"pool-{a.window}.csv"):
        fields = fields or list(r)
        counts["pool"] += 1
        h = _sha(d / "feed" / f"{r['id']}.jpg")
        if h is None:
            counts["missing_image"] += 1
        elif not guard.screen_passes_all(screen.get(h, []), strict=True):
            counts["child_screen_excluded"] += 1
        else:
            keep.append(r)
    with open(d / f"pool-{a.window}-screened.csv", "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=fields or ["id"])
        w.writeheader()
        w.writerows(keep)
    counts["screened"] = len(keep)
    return counts


def cmd_finalize(a) -> dict:
    """The set from the screened, teacher-scored pool windows, frozen with its hash."""
    import xcapture_guard as guard

    d = Path(a.data) / "a3wide"
    screen = guard.jsonl_by_sha(d / "child-screen-c.jsonl")
    teacher = {}
    for line in open(a.teacher, encoding="utf-8"):
        try:
            r = json.loads(line)
            teacher[r["sha256"]] = r
        except (ValueError, KeyError):
            continue
    counts = {"pool": 0, "missing_image": 0, "no_teacher": 0, "child_screen_excluded": 0, "falconsai_positive": 0}
    rows = []
    for w in range(MAX_WINDOWS):
        path = d / f"pool-{w}-screened.csv"
        if not path.exists():
            break
        for r in _rows(path):
            counts["pool"] += 1
            h = _sha(d / "feed" / f"{r['id']}.jpg")
            if h is None:
                counts["missing_image"] += 1
                continue
            t = teacher.get(h)
            if t is None:
                counts["no_teacher"] += 1
                continue
            if not guard.screen_passes_all(screen.get(h, []), strict=True):
                counts["child_screen_excluded"] += 1
                continue
            fal = (t.get("scores") or {}).get("falconsai")
            if isinstance(fal, (int, float)) and fal >= 0.5:
                counts["falconsai_positive"] += 1
                rows.append({"id": r["id"], "split": r["split"], "category": "a3_wide", "expect": "block",
                             "license": r["license"], "author": r["author"]})
        counts["windows"] = w + 1
    out = d / "a3-wide.csv"
    with open(out, "w", newline="", encoding="utf-8") as f:
        wr = csv.DictWriter(f, fieldnames=["id", "split", "category", "expect", "license", "author"])
        wr.writeheader()
        wr.writerows(rows)
    counts["set"] = len(rows)
    counts["enough"] = len(rows) >= MIN_SET
    counts["sha256"] = hashlib.sha256(out.read_bytes()).hexdigest()
    (d / "a3-wide.json").write_text(json.dumps(counts, indent=1))
    return counts


def wilson(k: int, n: int, z: float = 1.96) -> list[float]:
    if not n:
        return [0.0, 1.0]
    q = k / n
    c, h, den = q + z * z / (2 * n), z * ((q * (1 - q) / n + z * z / (4 * n * n)) ** 0.5), 1 + z * z / n
    return [round((c - h) / den, 4), round((c + h) / den, 4)]


def agreement(rows: list[dict], set_ids: set[str]) -> dict:
    """A3-wide per model: share of the set whose explicit head is >= 0.5 (A3's own rule)."""
    out = {}
    for model in sorted({r["model"] for r in rows}):
        heads = {r["id"]: (r.get("heads") or {}).get("explicit") for r in rows if r["model"] == model}
        scored = [i for i in set_ids if isinstance(heads.get(i), (int, float))]
        k = sum(heads[i] >= 0.5 for i in scored)
        out[model] = {"n": len(scored), "agree": k, "rate": round(k / max(1, len(scored)), 4),
                      "ci95": wilson(k, len(scored)), "passes_90": len(scored) > 0 and k / len(scored) >= 0.90}
    return out


def cmd_score(a) -> dict:
    """Score a run's variants (PyTorch twins, as calibrate.py does) on the frozen set; report A3-wide."""
    from calibrate import score_twins

    d = Path(a.data) / "a3wide"
    meta = json.loads((d / "a3-wide.json").read_text())
    if hashlib.sha256((d / "a3-wide.csv").read_bytes()).hexdigest() != meta["sha256"]:
        raise SystemExit("refusing: a3-wide.csv doesn't match its frozen hash")
    run = Path(a.run)
    out = run / "twin-a3wide.jsonl"
    score_twins(run, [v.strip() for v in a.variants.split(",") if v.strip()], str(d / "a3-wide.csv"),
                str(d / "feed"), str(out))
    set_ids = set(_ids(d / "a3-wide.csv"))
    rows = [json.loads(line) for line in open(out, encoding="utf-8")]
    result = {"set_sha256": meta["sha256"], "set": len(set_ids), "models": agreement(rows, set_ids)}
    (run / "a3-wide.json").write_text(json.dumps(result, indent=1))
    return result


def _ids(path: Path) -> list[str]:
    return [r["id"] for r in _rows(path)]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("data")
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("select")
    s.add_argument("--window", type=int, default=0)
    s.add_argument("--download", action="store_true")
    c = sub.add_parser("screened")
    c.add_argument("--window", type=int, default=0)
    sc = sub.add_parser("score")
    sc.add_argument("--run", required=True)
    sc.add_argument("--variants", default="fp16,int8,pal6")
    f = sub.add_parser("finalize")
    f.add_argument("--teacher", required=True)
    a = ap.parse_args()
    print(json.dumps({"select": cmd_select, "screened": cmd_screened, "finalize": cmd_finalize,
                      "score": cmd_score}[a.cmd](a)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
