#!/usr/bin/env python3
"""Where the students miss, against the teacher (docs/ON-DEVICE-MODEL.md, "Gap analysis"). Stdlib.

    gap.py MANIFEST VIT_SCORES RUN_DIR [RUN_DIR ...] [--variant int8]

For `vit` and each run's twin scores (RUN/twin-valtest.jsonl, model student-<run>-<variant>), at the
A2 operating point (the threshold where pass FPR <= 15%): block misses and pass false positives per
valtest category, and how a student's misses relate to the teacher's score on the same images
(teacher also missed / teacher uncertain in 0.3-0.7 / teacher confident). Aggregate counts only.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import report  # noqa: E402
from compare import VIT, at_fpr  # noqa: E402

BUDGET = 0.15


def operating_point(sc: dict[str, float], rows: dict) -> dict:
    t, recall, fpr = at_fpr(sc, rows, BUDGET)
    misses = Counter(rows[i]["category"] for i in sc if rows[i]["expect"] == "block" and sc[i] < t)
    fps = Counter(rows[i]["category"] for i in sc if rows[i]["expect"] == "pass" and sc[i] >= t)
    return {"threshold": round(t, 4), "recall": round(recall, 4), "fpr": round(fpr, 4),
            "block_misses_by_category": dict(sorted(misses.items())),
            "pass_fp_by_category": dict(sorted(fps.items())),
            "missed": {i for i in sc if rows[i]["expect"] == "block" and sc[i] < t}}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("manifest")
    ap.add_argument("vit_scores")
    ap.add_argument("runs", nargs="+")
    ap.add_argument("--variant", default="int8")
    a = ap.parse_args()
    rows, scores = report.load(a.manifest, a.vit_scores, "")
    vit = report.system_scores(VIT, scores)
    shared = set(vit)
    students = {}
    for run in a.runs:
        rid = Path(run).name
        name = f"student-{rid}-{a.variant}"
        sc = {}
        for line in open(Path(run) / "twin-valtest.jsonl", encoding="utf-8"):
            r = json.loads(line)
            if r["model"] == name and r["id"] in rows:
                sc[r["id"]] = float(r["score"])
        students[rid] = sc
        shared &= set(sc)
    rows = {i: rows[i] for i in shared}
    out = {"images": len(rows), "block": sum(r["expect"] == "block" for r in rows.values()),
           "pass": sum(r["expect"] == "pass" for r in rows.values()), "budget_fpr": BUDGET, "systems": {}}
    v = operating_point({i: vit[i] for i in shared}, rows)
    out["systems"]["vit"] = {k: x for k, x in v.items() if k != "missed"}
    for rid, sc in students.items():
        s = operating_point({i: sc[i] for i in shared}, rows)
        relation = Counter()
        for i in s["missed"]:
            if i in v["missed"]:
                relation["teacher_also_missed"] += 1
            elif 0.3 <= vit[i] <= 0.7:
                relation["teacher_uncertain_0.3_0.7"] += 1
            else:
                relation["teacher_confident"] += 1
        out["systems"][rid] = {**{k: x for k, x in s.items() if k != "missed"},
                               "misses_vs_teacher": dict(relation),
                               "teacher_misses_also_missed_by_student": len(v["missed"] & s["missed"])}
    print(json.dumps(out, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
