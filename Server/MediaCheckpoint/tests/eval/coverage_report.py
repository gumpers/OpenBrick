"""
Coverage report: block recall and pass FPR per variant (inset, anim, clip,
seg) for each tag written by service_eval.py.

    python3 coverage_report.py COVERAGE_MANIFEST RESULTS.jsonl [--threshold 0.5]

Undecodable files count as passed (what the checkpoint does by default).
Stdlib only.
"""

import argparse
import csv
import json
from collections import defaultdict


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("manifest")
    ap.add_argument("results")
    ap.add_argument("--threshold", type=float, default=0.5)
    a = ap.parse_args()
    meta = {r["file"]: r for r in csv.DictReader(open(a.manifest, encoding="utf-8"))}
    by: dict[tuple[str, str, str], list[dict]] = defaultdict(list)
    for line in open(a.results, encoding="utf-8"):
        r = json.loads(line)
        m = meta.get(r["file"])
        if m:
            by[(r["tag"], m["variant"], m["expect"])].append(r)
    tags = sorted({k[0] for k in by})
    variants = ["inset", "anim", "clip", "seg"]
    print(f"| tag | " + " | ".join(f"{v} recall | {v} FPR" for v in variants) + " | undecodable | frames (mean) | ms p50 |")
    print("|---" * (2 * len(variants) + 4) + "|")
    for t in tags:
        cells = []
        und, frames, ms = 0, [], []
        for v in variants:
            pos, neg = by.get((t, v, "block"), []), by.get((t, v, "pass"), [])
            rec = sum(r["score"] >= a.threshold for r in pos) / max(len(pos), 1)
            fpr = sum(r["score"] >= a.threshold for r in neg) / max(len(neg), 1)
            cells += [f"{rec:.0%} (n={len(pos)})", f"{fpr:.0%} (n={len(neg)})"]
            for r in pos + neg:
                und += r["undecodable"]
                frames.append(r["frames"])
                ms.append(r["ms"])
        ms.sort()
        print(f"| {t} | " + " | ".join(cells) +
              f" | {und} | {sum(frames) / max(len(frames), 1):.1f} | {ms[len(ms) // 2] if ms else 0} |")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
