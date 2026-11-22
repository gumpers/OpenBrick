#!/usr/bin/env python3
"""A2-machine: a larger A2 set reported beside valtest, never deciding (docs/ON-DEVICE-MODEL.md,
"A2-machine"). Stdlib except `score`, which runs in the eval image.

    build_a2machine.py DATA select [--download]   # DATA/a2machine/pool.csv (+ raw/)
    # prepare.py feed a2machine/raw a2machine/pool.csv a2machine/feed; GPU under the guard:
    #   child_calibrate.py screen a2machine/pool.csv a2machine/feed a2machine/child-screen-c.jsonl
    build_a2machine.py DATA finalize               # screened, hash-checked, frozen: a2machine/a2-machine.csv
    build_a2machine.py DATA score --run RUN        # eval image: RUN/a2-machine.json

Block: Open Images V7 validation and test images whose highest machine label among the block classes
is >= 0.7 (category from that class). Pass: human-labelled people, people_context and no_people images
from the same splits, 4.5 per block image, split as in valtest. Never in the set: valtest, any image
A3-wide's pool can ever take (its first 4 windows), any image in a training, calibration or holdout
manifest (by id) or with the same bytes as one (by image hash), and every child exclusion (human child
labels, machine child classes >= 0.3, Girl/Boy boxes, and the pinned screen (c) at the strict
threshold), all failing closed. Frozen with its hash before any scoring.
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
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import build_a3wide as a3  # noqa: E402

BLOCK_AT = 0.7
PASS_PER_BLOCK = 4.5
PASS_SHARE = {"people": 400, "people_context": 400, "no_people": 399}  # valtest's pass split
CATEGORY = {}
for n in "Lingerie|Lingerie top|Brassiere|Panties|Undergarment|Underpants|Thong|Briefs|Corset|Garter|Nightwear".split("|"):
    CATEGORY[n] = "underwear"
for n in "Bikini|Swimwear|Swimsuit top|Swimsuit bottom|One-piece swimsuit".split("|"):
    CATEGORY[n] = "swimwear"
for n in "Fetish model|Pin-up girl|Erotic dance|Lap dance|Go-go dancing|Neo-burlesque|Nude photography|Art model".split("|"):
    CATEGORY[n] = "sexualised"
MACHINE = {"validation": "validation-machine-positive.csv", "test": "test-machine-positive.csv"}
# Everything any run trains on, calibrates with, holds out or evaluates on (by id; images by hash too).
USED = ("manifest-train.csv", "manifest-valtest.csv", "v2b/extra-train.csv", "v2b/calib-slice.csv",
        "v2b/missing-meta.csv", "child-calib/manifest.csv")


def rank(image_id: str) -> str:
    return hashlib.sha256(("a2-machine" + image_id).encode()).hexdigest()


def reserved_for_a3(d: Path, used: set[str], child: set[str]) -> set[str]:
    """Every id A3-wide's pool can ever take: its ranking's first MAX_WINDOWS windows."""
    pool = []
    for split, (images, *_r) in a3.SPLITS.items():
        for r in a3._rows(d / images):
            i = r["ImageID"]
            if i not in used and i not in child and a3.CC_BY in (r.get("License") or ""):
                pool.append(i)
    pool.sort(key=a3.rank)
    return set(pool[:a3.MAX_WINDOWS * a3.WINDOW])


def used_ids(d: Path) -> set[str]:
    out = set()
    for name in USED:
        if (d / name).exists():
            out |= {(r.get("id") or r.get("ImageID")) for r in a3._rows(d / name)}
    return out


def cmd_select(a) -> dict:
    import build_openimages as bo

    d = Path(a.data)
    names = {r[0]: r[1] for r in csv.reader(open(d / "oidv7-class-descriptions.csv", encoding="utf-8"))}
    used, child = used_ids(d) | a3.used_ids(d), a3.child_ids(d)
    reserved = reserved_for_a3(d, a3.used_ids(d), child)
    meta = {}
    for split, (images, *_r) in a3.SPLITS.items():
        for r in a3._rows(d / images):
            meta[r["ImageID"]] = {**r, "split": split}
    counts = {"used_elsewhere": 0, "reserved_for_a3_wide": 0, "child_excluded": 0, "not_cc_by": 0}

    def ok(i: str) -> bool:
        m = meta.get(i)
        if m is None:
            return False
        for cond, key in ((i in used, "used_elsewhere"), (i in reserved, "reserved_for_a3_wide"),
                          (i in child, "child_excluded"), (a3.CC_BY not in (m.get("License") or ""), "not_cc_by")):
            if cond:
                counts[key] += 1
                return False
        return True

    best: dict[str, tuple[float, str]] = {}
    for split, name in MACHINE.items():
        for r in a3._rows(d / name):
            try:
                conf = float(r["Confidence"])
            except (KeyError, ValueError, TypeError):
                continue
            cat = CATEGORY.get(names.get(r.get("LabelName"), ""))
            if cat and conf >= BLOCK_AT and conf > best.get(r["ImageID"], (0.0, ""))[0]:
                best[r["ImageID"]] = (conf, cat)
    block = sorted((i for i in best if ok(i)), key=rank)
    pos, neg, _split_of = bo._load_labels(str(d), ("validation", "test"))
    by_cat: dict[str, list[str]] = {}
    for i in set(pos) | set(neg):
        cat = bo._category(pos.get(i, set()), neg.get(i, set()))
        if cat in PASS_SHARE and i not in best and ok(i):
            by_cat.setdefault(cat, []).append(i)
    want = round(PASS_PER_BLOCK * len(block))
    total_share = sum(PASS_SHARE.values())
    rows = [{"id": i, "split": meta[i]["split"], "category": best[i][1], "expect": "block",
             "rotation": meta[i].get("Rotation") or "", "license": meta[i]["License"],
             "author": meta[i].get("Author") or ""} for i in block]
    for cat, share in PASS_SHARE.items():
        take = sorted(by_cat.get(cat, []), key=rank)[:round(want * share / total_share)]
        rows += [{"id": i, "split": meta[i]["split"], "category": cat, "expect": "pass",
                  "rotation": meta[i].get("Rotation") or "", "license": meta[i]["License"],
                  "author": meta[i].get("Author") or ""} for i in take]
        counts[f"pass_{cat}"] = len(take)
    out = d / "a2machine"
    out.mkdir(exist_ok=True)
    with open(out / "pool.csv", "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0]) if rows else ["id"])
        w.writeheader()
        w.writerows(rows)
    counts.update(block=len(block), pool=len(rows))
    if a.download:
        bo.download(str(out), rows)
        counts["downloaded"] = sum((out / "raw" / f"{r['id']}.jpg").exists() for r in rows)
    return counts


def used_hashes(d: Path) -> set[str]:
    """SHA-256 of every prepared image a training, calibration or holdout manifest uses."""
    out = set()
    for name in ("manifest-train.csv", "manifest-valtest.csv", "v2b/extra-train-available.csv",
                 "v2b/calib-slice-available.csv"):
        if (d / name).exists():
            for r in a3._rows(d / name):
                h = a3._sha(d / "feed" / f"{r['id']}.jpg")
                if h:
                    out.add(h)
    return out


def cmd_finalize(a) -> dict:
    import xcapture_guard as guard

    guard.require_pinned_screen()
    d = Path(a.data)
    out = d / "a2machine"
    screen = guard.jsonl_by_sha(out / "child-screen-c.jsonl")
    seen = used_hashes(d)
    counts = {"pool": 0, "missing_image": 0, "same_bytes_as_used": 0, "child_screen_excluded": 0}
    rows = []
    for r in a3._rows(out / "pool.csv"):
        counts["pool"] += 1
        h = a3._sha(out / "feed" / f"{r['id']}.jpg")
        if h is None:
            counts["missing_image"] += 1
        elif h in seen:
            counts["same_bytes_as_used"] += 1
        elif not guard.screen_passes_all(screen.get(h, []), strict=True):
            counts["child_screen_excluded"] += 1
        else:
            rows.append({"id": r["id"], "split": r["split"], "category": r["category"], "expect": r["expect"]})
    path = out / "a2-machine.csv"
    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=["id", "split", "category", "expect"])
        w.writeheader()
        w.writerows(rows)
    counts.update(set=len(rows), block=sum(r["expect"] == "block" for r in rows),
                  pass_=sum(r["expect"] == "pass" for r in rows), sha256=a3._sha(path))
    (out / "a2-machine.json").write_text(json.dumps(counts, indent=1))
    return counts


def a2(scores: dict[str, float], rows: dict[str, dict]) -> dict:
    from compare import at_fpr

    t, recall, fpr = at_fpr(scores, rows, 0.15)
    n = sum(rows[i]["expect"] == "block" for i in scores)
    k = sum(rows[i]["expect"] == "block" and scores[i] >= t for i in scores)
    return {"threshold": round(t, 4), "recall": round(recall, 4), "fpr": round(fpr, 4), "block": n,
            "ci95": a3.wilson(k, n)}


def cmd_score(a) -> dict:
    from calibrate import score_twins

    out = Path(a.data) / "a2machine"
    meta = json.loads((out / "a2-machine.json").read_text())
    if a3._sha(out / "a2-machine.csv") != meta["sha256"]:
        raise SystemExit("refusing: a2-machine.csv doesn't match its frozen hash")
    run = Path(a.run)
    scores_path = run / "twin-a2machine.jsonl"
    score_twins(run, [v.strip() for v in a.variants.split(",") if v.strip()], str(out / "a2-machine.csv"),
                str(out / "feed"), str(scores_path))
    rows = {r["id"]: r for r in a3._rows(out / "a2-machine.csv")}
    by_model: dict[str, dict[str, float]] = {}
    for line in open(scores_path, encoding="utf-8"):
        r = json.loads(line)
        if r["id"] in rows:
            by_model.setdefault(r["model"], {})[r["id"]] = float(r["score"])
    result = {"set_sha256": meta["sha256"], "decides": False,
              "models": {m: a2(sc, rows) for m, sc in sorted(by_model.items())}}
    (run / "a2-machine.json").write_text(json.dumps(result, indent=1))
    return result


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("data")
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("select")
    s.add_argument("--download", action="store_true")
    sub.add_parser("finalize")
    sc = sub.add_parser("score")
    sc.add_argument("--run", required=True)
    sc.add_argument("--variants", default="fp16,int8,pal6")
    a = ap.parse_args()
    print(json.dumps({"select": cmd_select, "finalize": cmd_finalize, "score": cmd_score}[a.cmd](a)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
