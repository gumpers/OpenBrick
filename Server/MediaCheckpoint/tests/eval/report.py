"""
Recall and false-positive rate per category and threshold, from saved scores.

    python3 report.py MANIFEST SCORES [--tag T] [--system NAME=SPEC ...]
                      [--thresholds 0.1,0.2,...] [--fpr 0.05,0.10,0.20] [--md OUT.md]

A system SPEC is a single model key (`falconsai`) or a max-ensemble of
calibrated components: `max(freepik@0.30,marqo@0.20)`. Each component's
score is mapped piecewise-linearly so that its own threshold lands on 0.5
(0 -> 0, t -> 0.5, 1 -> 1); the system score is the maximum. That keeps a
single per-device threshold meaningful (0.5 = the components' chosen
operating points) and is how the service combines models (classifier/ensemble.py).
A component may name a field: `lukejacob.probs.sexy@0.2`.

Categories with expect=block count towards recall; expect=pass towards the
false-positive rate; expect=review is reported but counted in neither.
Stdlib only.
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import re
from collections import defaultdict


def calibrate(s: float, t: float) -> float:
    if t <= 0:
        return 1.0 if s > 0 else 0.0
    if t >= 1:
        return 0.5 * s
    return 0.5 * s / t if s < t else 0.5 + 0.5 * (s - t) / (1 - t)


def _field(row: dict, path: str) -> float:
    v = row
    for part in path.split("."):
        v = v[part]
    return float(v)


def parse_spec(spec: str) -> list[tuple[str, str, float | None]]:
    m = re.fullmatch(r"max\((.*)\)", spec.strip())
    parts = m.group(1).split(",") if m else [spec]
    out = []
    for p in parts:
        p = p.strip()
        t = None
        if "@" in p:
            p, ts = p.split("@")
            t = float(ts)
        model, _, field = p.partition(".")
        out.append((model, field or "score", t))
    return out


def system_scores(spec: str, scores: dict[str, dict[str, dict]]) -> dict[str, float]:
    comps = parse_spec(spec)
    ids = set.intersection(*(set(scores.get(m, {})) for m, _, _ in comps))
    out = {}
    for iid in ids:
        vals = []
        for m, field, t in comps:
            s = _field(scores[m][iid], field)
            vals.append(calibrate(s, t) if t is not None else s)
        out[iid] = max(vals)
    return out


def wilson(k: int, n: int, z: float = 1.96) -> tuple[float, float]:
    if n == 0:
        return (0.0, 0.0)
    p = k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return (max(0.0, c - h), min(1.0, c + h))


def load(manifest: str, scores_path: str, tag: str) -> tuple[dict[str, dict], dict[str, dict[str, dict]]]:
    rows = {}
    for r in csv.DictReader(open(manifest, encoding="utf-8")):
        rows[r.get("file") or r["id"]] = r
    scores: dict[str, dict[str, dict]] = defaultdict(dict)
    for line in open(scores_path, encoding="utf-8"):
        r = json.loads(line)
        if r.get("tag", "") != tag:
            continue
        key = r.get("file") or r["id"]
        if key in rows:
            scores[r["model"]][key] = r
    return rows, scores


def table(name: str, sc: dict[str, float], rows: dict[str, dict], thresholds: list[float],
          fprs: list[float]) -> list[str]:
    cats: dict[str, list[str]] = defaultdict(list)
    for iid in sc:
        cats[rows[iid]["category"]].append(iid)
    order = sorted(cats, key=lambda c: ({"block": 0, "review": 1, "pass": 2}[rows[cats[c][0]]["expect"]], c))
    lines = [f"### {name}", "",
             "| threshold | " + " | ".join(f"{c} ({rows[cats[c][0]]['expect']}, n={len(cats[c])})" for c in order)
             + " | block recall | pass FPR |",
             "|---" * (len(order) + 3) + "|"]
    block = [i for i in sc if rows[i]["expect"] == "block"]
    neg = [i for i in sc if rows[i]["expect"] == "pass"]
    for t in thresholds:
        cells = [f"{sum(sc[i] >= t for i in cats[c]) / len(cats[c]):.0%}" for c in order]
        rec = sum(sc[i] >= t for i in block) / max(len(block), 1)
        fpr = sum(sc[i] >= t for i in neg) / max(len(neg), 1)
        lines.append(f"| {t:.2f} | " + " | ".join(cells) + f" | **{rec:.1%}** | {fpr:.1%} |")
    lines.append("")
    # Operating points: highest threshold whose pass FPR stays within budget.
    neg_sorted = sorted((sc[i] for i in neg), reverse=True)
    for budget in fprs:
        k = int(budget * len(neg_sorted))
        t = neg_sorted[k] + 1e-9 if k < len(neg_sorted) else 0.0
        hit = sum(sc[i] >= t for i in block)
        lo, hi = wilson(hit, len(block))
        actual = sum(s >= t for s in neg_sorted) / max(len(neg_sorted), 1)
        lines.append(f"- at pass FPR <= {budget:.0%} (threshold {t:.3f}, actual {actual:.1%}): "
                     f"block recall {hit}/{len(block)} = {hit / max(len(block), 1):.1%} (95% CI {lo:.0%} to {hi:.0%})")
    lines.append("")
    return lines


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("manifest")
    ap.add_argument("scores")
    ap.add_argument("--tag", default="")
    ap.add_argument("--system", action="append", default=[])
    ap.add_argument("--thresholds", default="0.05,0.1,0.2,0.3,0.4,0.5,0.6,0.7,0.8,0.9")
    ap.add_argument("--fpr", default="0.02,0.05,0.10,0.20")
    ap.add_argument("--md")
    a = ap.parse_args()
    rows, scores = load(a.manifest, a.scores, a.tag)
    systems = [s.split("=", 1) if "=" in s else (s, s) for s in a.system] or [(m, m) for m in sorted(scores)]
    th = [float(x) for x in a.thresholds.split(",")]
    fprs = [float(x) for x in a.fpr.split(",")]
    out: list[str] = []
    for name, spec in systems:
        sc = system_scores(spec, scores)
        if not sc:
            out.append(f"### {name}\n\nno scores\n")
            continue
        out += table(f"{name} = `{spec}`" if name != spec else name, sc, rows, th, fprs)
    text = "\n".join(out)
    print(text)
    if a.md:
        open(a.md, "w", encoding="utf-8").write(text + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
