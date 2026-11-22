#!/usr/bin/env python3
"""Capture data for the student (X and Instagram images): split, child screen, training rows, test manifests.

Runs in the eval image with the capture mounted read-only at /xcapture and its `derived/` folder
read-write at /xcapture-derived (tests/eval/run.sh does both when EVAL_XCAPTURE_DIR is set).

    xdata.py manifest                     # derived/x-split.csv: every captured image, role train|xtest|igtest|excluded
    xdata.py child-screen                 # derived/child.jsonl: pinned child screen per image (GPU, cached)
    xdata.py train-rows --teacher T.jsonl --out derived/x-train.csv
    xdata.py xtest --teacher T.jsonl      # derived/{x,ig}-test.csv + derived/{x,ig}-test-members.jsonl

Rules (the maintainer, 17 November 2026; docs/ON-DEVICE-MODEL.md "X data"). Instagram images follow the X
rules exactly, with their own test split:
- Each row's source is "x" or "instagram" (rows from before the field are X). A null or unknown source is
  excluded from training and from both test splits.
- The test split is fixed by hash: int(sha256[:2], 16) < 51 (20%): X-test for X, IG-test for Instagram.
  It is never a training row, and the two are reported separately.
- An Instagram row is used only when its kind is "post" (thumbnails are video posters; Instagram video
  frames are not approved).
- No capture row (X or Instagram) becomes a training row until the child-screen amendment in
  docs/ON-DEVICE-MODEL.md is merged (xcapture_guard.CHILD_SCREEN_AMENDMENT_MERGED). train.py checks
  every capture image again, whatever CSV it came from.
- Labels come from the teacher only, with no human review. For hard labels, >= 0.7 is block,
  <= 0.3 is pass, and the band between is soft-only in training and "review" in evaluation.
- Training rows exclude any image that fails the pinned child screen (xcapture_guard.screen_passes:
  the strict threshold when the teacher score is above 0.3 or missing), or has no result from it. That signal is never a positive.
- Everything per-image this writes lives in the capture's derived/ folder, so 30-day retention
  removes it with the images. Outputs to anything else are aggregate counts only.
"""
from __future__ import annotations

import argparse
import csv
import json
import os
import sys
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import xcapture_guard as guard  # noqa: E402
from xcapture_guard import (TEST_SPLIT, XTEST_CUTOFF, is_screen_result, is_xtest, jsonl_by_sha,  # noqa: E402,F401
                            placement_all, screen_passes_all, source_of, strict_for)

XCAP = Path(os.environ.get("XCAPTURE_IN", "/xcapture"))
DERIVED = Path(os.environ.get("XCAPTURE_DERIVED", "/xcapture-derived"))
BLOCK_AT, PASS_AT = 0.7, 0.3
TEST_FILES = {"x": "x-test", "instagram": "ig-test"}
# Design (a), the pre-registered prompt rule, kept for the record (docs/ON-DEVICE-MODEL.md amendment:
# measured at 80% child exclusion and rejected). The screen in use is xcapture_guard's pinned probe.
CHILD_PROMPTS = ["a photo of a child", "a photo of a baby", "a photo of a young kid", "a photo of a teenager"]
OTHER_PROMPTS = ["a photo of an adult woman", "a photo of an adult man", "a photo of adults",
                 "a photo with no people in it", "a screenshot of text", "a drawing or illustration"]


def hard_label(score: float | None) -> str:
    if score is None:
        return "review"
    return "block" if score >= BLOCK_AT else "pass" if score <= PASS_AT else "review"


def index_rows() -> list[dict]:
    ALL_ROWS.clear()
    ALL_ROWS.update(jsonl_by_sha(XCAP / "index.jsonl"))
    rows, seen = [], set()
    try:
        lines = (XCAP / "index.jsonl").read_text().splitlines()
    except OSError:
        return []
    for line in lines:
        try:
            r = json.loads(line)
        except ValueError:
            continue
        sha, name = r.get("sha256", ""), r.get("file", "")
        if len(sha) == 64 and sha not in seen and (XCAP / name).is_file():
            seen.add(sha)
            rows.append(r)
    return rows


def write_csv(path: Path, rows: list[dict], fields: list[str]) -> None:
    tmp = path.with_suffix(path.suffix + ".tmp")
    with open(tmp, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=fields)
        w.writeheader()
        w.writerows(rows)
    os.replace(tmp, path)


def role(r: dict) -> str:
    """Placement from every index row for this image, as train.py's CaptureCheck reads it."""
    return placement_all(ALL_ROWS.get(r["sha256"], [r]))


ALL_ROWS: dict[str, list[dict]] = {}


def cmd_manifest(_a) -> dict:
    out = []
    for r in index_rows():
        out.append({"id": r["sha256"], "file": str(XCAP / r["file"]), "role": role(r), "source": source_of(r) or "",
                    "kind": r.get("kind") or "", "device": r.get("device") or "", "expect": "review"})
    DERIVED.mkdir(parents=True, exist_ok=True)
    write_csv(DERIVED / "x-split.csv", out, ["id", "file", "role", "source", "kind", "device", "expect"])
    counts = {"images": len(out)}
    for name in ("train", "xtest", "igtest", "excluded"):
        counts[name] = sum(r["role"] == name for r in out)
    return counts


def load_jsonl(path: Path) -> dict[str, dict]:
    out = {}
    try:
        for line in path.read_text().splitlines():
            try:
                r = json.loads(line)
                out[r["sha256"]] = r
            except (ValueError, KeyError):
                continue
    except OSError:
        pass
    return out


def cmd_child_screen(a) -> dict:
    """The pinned child screen (child_calibrate.screen_images) for every captured image, into
    derived/child.jsonl. Counts only."""
    import child_calibrate  # noqa: E402  (same folder)

    items = [(r["sha256"], XCAP / r["file"]) for r in index_rows()]
    return child_calibrate.screen_images(items, DERIVED / "child.jsonl", a.device)


def teacher_scores(path: str) -> dict[str, dict]:
    return load_jsonl(Path(path))


def cmd_train_rows(a) -> dict:
    """Training rows for train.py (id, file, expect, role, weight). Counts only on stdout."""
    guard.require_pinned_screen()
    if not guard.CHILD_SCREEN_AMENDMENT_MERGED:
        raise SystemExit("refusing: no capture rows go into training until the child-screen amendment "
                         "(docs/ON-DEVICE-MODEL.md) is merged")
    teacher = teacher_scores(a.teacher)
    child = jsonl_by_sha(DERIVED / "child.jsonl")
    counts = {"capture_images": 0, "excluded_unknown_source": 0, "xtest_held_out": 0, "igtest_held_out": 0,
              "excluded_child": 0, "excluded_child_strict": 0, "excluded_no_screen": 0, "excluded_no_teacher": 0, "train_rows": 0,
              "train_rows_x": 0, "train_rows_instagram": 0, "block": 0, "pass": 0, "soft_only": 0}
    rows, confident = [], {"x": 0, "instagram": 0}
    for r in index_rows():
        counts["capture_images"] += 1
        sha, place = r["sha256"], role(r)
        if place == "excluded":
            counts["excluded_unknown_source"] += 1
            continue
        if place != "train":
            counts[f"{place}_held_out"] += 1
            continue
        c = child.get(sha, [])
        if not any(is_screen_result(e) for e in c):
            counts["excluded_no_screen"] += 1
            continue
        t = teacher.get(sha)
        strict = strict_for(t.get("score") if t else None)
        if not screen_passes_all(c, strict):
            counts["excluded_child_strict" if strict else "excluded_child"] += 1
            continue
        t = teacher.get(sha)
        if t is None or not isinstance(t.get("score"), (int, float)):
            counts["excluded_no_teacher"] += 1
            continue
        expect = hard_label(float(t["score"]))
        counts[{"block": "block", "pass": "pass", "review": "soft_only"}[expect]] += 1
        counts[f"train_rows_{source_of(r)}"] += 1
        confident[source_of(r)] += expect != "review"
        rows.append({"id": sha, "file": str(XCAP / r["file"]), "expect": "" if expect == "review" else expect,
                     "role": "train", "weight": a.x_neg_weight if expect == "pass" else 1.0})
    counts["train_rows"] = len(rows)
    counts["teacher_confident_share"] = round((counts["block"] + counts["pass"]) / max(1, len(rows)), 3)
    for src in ("x", "instagram"):
        counts[f"teacher_confident_share_{src}"] = round(confident[src] / max(1, counts[f"train_rows_{src}"]), 3)
    write_csv(Path(a.out), rows, ["id", "file", "expect", "role", "weight"])
    return counts


def cmd_xtest(a) -> dict:
    """X-test and IG-test manifests (teacher-labelled, band = review), each with the teacher's member
    scores as score rows, so compare.py can report vit and the students on each separately. All stay
    in derived/."""
    teacher = teacher_scores(a.teacher)
    result = {}
    for source, name in TEST_FILES.items():
        rows, members = [], []
        for r in index_rows():
            sha = r["sha256"]
            t = teacher.get(sha)
            if role(r) != TEST_SPLIT[source] or t is None:
                continue
            rows.append({"id": sha, "file": str(XCAP / r["file"]), "category": r.get("kind") or "post",
                         "expect": hard_label(float(t["score"]))})
            for model, score in (t.get("scores") or {}).items():
                members.append({"model": model, "id": sha, "tag": "", "score": score})
        write_csv(DERIVED / f"{name}.csv", rows, ["id", "file", "category", "expect"])
        with open(DERIVED / f"{name}-members.jsonl", "w", encoding="utf-8") as f:
            for m in members:
                f.write(json.dumps(m) + "\n")
        result[TEST_SPLIT[source]] = {"images": len(rows), "block": sum(r["expect"] == "block" for r in rows),
                                      "pass": sum(r["expect"] == "pass" for r in rows),
                                      "review": sum(r["expect"] == "review" for r in rows)}
    return result


def main() -> int:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("manifest")
    c = sub.add_parser("child-screen")
    c.add_argument("--device", default="cuda", help="the pinned screen is calibrated on CUDA (fp16)")
    t = sub.add_parser("train-rows")
    t.add_argument("--teacher", required=True)
    t.add_argument("--out", required=True)
    t.add_argument("--x-neg-weight", type=float, default=2.0)
    x = sub.add_parser("xtest")
    x.add_argument("--teacher", required=True)
    a = ap.parse_args()
    if os.path.commonpath([str(DERIVED.resolve()), str(Path(getattr(a, "out", DERIVED)).resolve())]) != str(DERIVED.resolve()):
        raise SystemExit("per-image X outputs must stay in the capture's derived/ folder")
    result = {"manifest": cmd_manifest, "child-screen": cmd_child_screen, "train-rows": cmd_train_rows,
              "xtest": cmd_xtest}[a.cmd](a)
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
