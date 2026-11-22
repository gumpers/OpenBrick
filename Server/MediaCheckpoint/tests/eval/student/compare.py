"""
Put a student next to the `vit` and `light` rows of
docs/classifier-evaluation.md, with the same report.py tables, and check the
gates in docs/ON-DEVICE-MODEL.md section 5.

    python3 -I student/compare.py MANIFEST --scores BASELINE.jsonl --scores STUDENT.jsonl \
        --student student-RUN [--student student-RUN-pal6 ...] [--md OUT.md] [--note TEXT]

BASELINE is a results file that already holds the `vit` members
(falconsai, head-adamcodd) and the `light` int8 members (onnx-a224,
honnx-a224): results/valtest-l224.jsonl. Rows are matched on image id, so
every system is measured on the same images. Stdlib only.

Gates checked (accuracy only; device gates need an iPhone):
  A1  block recall >= 90% and pass FPR <= 15% at the device threshold 0.5
  A2  block recall >= 90% at the threshold where pass FPR <= 15%
  A3  explicit agreement: of the images Falconsai flags (>= 0.5), the
      student's explicit head flags >= 90%. A proxy against the teacher,
      not ground truth: there is no licence-clean explicit set.
"""

from __future__ import annotations

import argparse
import math
import os
import sys
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import report  # noqa: E402  (tests/eval/report.py)

VIT = "max(falconsai@0.5,head-adamcodd@0.2)"
LIGHT = "max(onnx-a224@0.5,honnx-a224@0.3)"
MIN_CLASS_SAMPLES = 20
MIN_TEACHER_POSITIVES = 20


def at_fpr(sc: dict[str, float], rows: dict, budget: float) -> tuple[float, float, float]:
    """report.table's operating point: (threshold, recall, actual FPR)."""
    neg = sorted((sc[i] for i in sc if rows[i]["expect"] == "pass"), reverse=True)
    block = [i for i in sc if rows[i]["expect"] == "block"]
    k = int(budget * len(neg))
    t = neg[k] + 1e-9 if k < len(neg) else 0.0
    return t, sum(sc[i] >= t for i in block) / max(len(block), 1), sum(s >= t for s in neg) / max(len(neg), 1)


def at_threshold(sc: dict[str, float], rows: dict, t: float) -> tuple[float, float]:
    block = [i for i in sc if rows[i]["expect"] == "block"]
    neg = [i for i in sc if rows[i]["expect"] == "pass"]
    return (sum(sc[i] >= t for i in block) / max(len(block), 1), sum(sc[i] >= t for i in neg) / max(len(neg), 1))


def valid_system_scores(spec: str, scores: dict) -> dict[str, float]:
    """Exclude missing or invalid component scores from the shared sample."""
    components = report.parse_spec(spec)
    valid = {}
    for model, field, _ in components:
        valid[model] = {}
        for iid, row in scores.get(model, {}).items():
            try:
                raw = row
                for part in field.split("."):
                    raw = raw[part]
                if isinstance(raw, bool) or not isinstance(raw, (int, float)):
                    continue
                value = report._field(row, field)
            except (KeyError, TypeError, ValueError):
                continue
            if math.isfinite(value) and 0 <= value <= 1:
                valid[model][iid] = row
    return report.system_scores(spec, valid)


def image_path(folder: str, image_id: str, row: dict) -> str:
    """Where split.py and score_student.py look for a manifest row's image."""
    return os.path.join(folder, row.get("file") or f"{image_id}.jpg")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("manifest")
    ap.add_argument("--scores", action="append", required=True)
    ap.add_argument("--student", action="append", required=True)
    ap.add_argument("--md")
    ap.add_argument("--images", help="image folder; manifest rows whose file is missing are excluded and listed")
    ap.add_argument("--baselines", default="vit,light",
                    help="reference systems to include (X-test has teacher member scores only: use vit)")
    ap.add_argument("--no-ids", action="store_true",
                    help="never print row ids (X-test: aggregates only); excluded rows are counted, not listed")
    ap.add_argument("--note", default="")
    a = ap.parse_args()
    rows: dict = {}
    scores: dict[str, dict[str, dict]] = defaultdict(dict)
    for path in a.scores:
        rows, got = report.load(a.manifest, path, "")
        for model, by_id in got.items():
            scores[model].update(by_id)
    # A manifest row whose image was never downloaded (a dead source link) can't be scored by any
    # system. With --images such rows are excluded from every system alike and listed in the
    # report, so the gates can still be decided. A row whose image exists but lacks a score still
    # makes the gates INCOMPLETE.
    absent = sorted(i for i, r in rows.items() if a.images and not os.path.exists(image_path(a.images, i, r)))
    excluded = {i: rows[i] for i in absent}
    rows = {i: r for i, r in rows.items() if i not in excluded}
    wanted = {b.strip() for b in a.baselines.split(",") if b.strip()}
    systems = [(n, spec) for n, spec in (("vit", VIT), ("light", LIGHT)) if n in wanted]
    for s in a.student:
        systems += [(s, s), (f"{s} explicit", f"{s}.heads.explicit"), (f"{s} suggestive", f"{s}.heads.suggestive")]
    # Same images for every row: those every system has a score for.
    per = {name: valid_system_scores(spec, scores) for name, spec in systems}
    common = set.intersection(*(set(v) for v in per.values()))
    per = {k: {i: v[i] for i in common} for k, v in per.items()}

    out = [f"# Student vs `vit` and `light` ({len(common)} images of {os.path.basename(a.manifest)})", ""]
    counts = {label: sum(rows[i]["expect"] == label for i in common) for label in ("block", "pass", "review")}
    complete = (len(common) == len(rows) and bool(rows)
                and counts["block"] >= MIN_CLASS_SAMPLES
                and counts["pass"] >= MIN_CLASS_SAMPLES)
    out += [f"Shared coverage: {len(common)}/{len(rows)} manifest images "
            f"(block {counts['block']}, pass {counts['pass']}, review {counts['review']}).",
            f"Accuracy gates require complete coverage and at least {MIN_CLASS_SAMPLES} block and pass images.", ""]
    if absent and a.no_ids:
        out += [f"Excluded {len(absent)} manifest row(s) with no image file.", ""]
    elif absent:
        out += [f"Excluded {len(absent)} manifest row(s) with no image file in `{a.images}`: "
                + ", ".join(f"`{i}` ({excluded[i].get('category', '?')}, {excluded[i].get('expect', '?')})" for i in absent) + ".", ""]
    if a.note:
        out += [f"> {a.note}", ""]
    out += ["| System | recall @0.5 | FPR @0.5 | recall @FPR<=15% (threshold) | @5% | @10% | @20% |",
            "|---|---|---|---|---|---|---|"]
    for name, spec in systems:
        sc = per[name]
        if not sc or not counts["block"] or not counts["pass"]:
            out.append(f"| {name} | insufficient evidence | | | | | |")
            continue
        r5, f5 = at_threshold(sc, rows, 0.5)
        t15, r15, _ = at_fpr(sc, rows, 0.15)
        cells = [f"{at_fpr(sc, rows, b)[1]:.1%}" for b in (0.05, 0.10, 0.20)]
        out.append(f"| {name} | {r5:.1%} | {f5:.1%} | {r15:.1%} ({t15:.3f}) | " + " | ".join(cells) + " |")
    out.append("")
    out.append("## Gates")
    out.append("")
    fal = {i: float(scores["falconsai"][i]["score"]) for i in common if i in scores.get("falconsai", {})}
    for s in a.student:
        sc = per[s]
        flagged = [i for i, v in fal.items() if v >= 0.5]
        if not complete or len(flagged) < MIN_TEACHER_POSITIVES:
            out.append(f"- `{s}` A1, A2, A3: INCOMPLETE (shared coverage, class size, or teacher positives missing)")
            continue
        r5, f5 = at_threshold(sc, rows, 0.5)
        _, r15, _ = at_fpr(sc, rows, 0.15)
        exp = per[f"{s} explicit"]
        agree = sum(exp[i] >= 0.5 for i in flagged) / max(len(flagged), 1)
        ok = lambda c: "PASS" if c else "FAIL"  # noqa: E731
        out += [f"- `{s}` A1 recall {r5:.1%} / FPR {f5:.1%} at 0.5: {ok(r5 >= 0.90 and f5 <= 0.15)}",
                f"- `{s}` A2 recall {r15:.1%} at FPR <= 15%: {ok(r15 >= 0.90)}",
                f"- `{s}` A3 explicit agreement {agree:.1%} of {len(flagged)} Falconsai positives: "
                f"{ok(agree >= 0.90) if flagged else 'INCOMPLETE'} (proxy, see doc)"]
    out.append("")
    for name, spec in systems:
        sc = per[name]
        if sc and counts["block"] and counts["pass"]:
            out += report.table(f"{name} = `{spec}`", sc, rows, [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7],
                                [0.05, 0.10, 0.15, 0.20])
    text = "\n".join(out)
    print(text)
    if a.md:
        open(a.md, "w", encoding="utf-8").write(text + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
