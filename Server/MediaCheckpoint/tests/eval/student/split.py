"""
Pick the student's training images from the Open Images TRAIN manifest and
hold some out for model selection. Evaluation (manifest-valtest.csv) is
never used to choose anything.

    python student/split.py --manifest /data/openimages/manifest-train.csv \
        --images /data/openimages/feed --out /data/student/runs/RUN/split.csv \
        [--limit 500] [--holdout 0.1] [--seed 11]

Only rows from the train split of Open Images are accepted (the licence
review clears these; docs/LICENSING-AND-PROVENANCE.md section 4). `--limit`
takes a category-stratified subset for dry runs. The output keeps id,
category, expect and labels only: no author, source URL or pixels. The
holdout is chosen by a hash of the image id, so it is stable as the subset
grows. Rows whose image is not in --images are dropped and counted (731
no_people rows of the current manifest were never downloaded). Writes
split.json next to it with the source manifest's SHA-256.
Stdlib only.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import os
import random
import sys
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from xcapture_guard import refuse_capture  # noqa: E402
from common import sha256_file, write_json  # noqa: E402

KEEP = ["id", "category", "expect", "labels"]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", required=True)
    ap.add_argument("--images", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--limit", type=int, default=0, help="stratified subset size (0 = all rows)")
    ap.add_argument("--holdout", type=float, default=0.1)
    ap.add_argument("--seed", type=int, default=11)
    a = ap.parse_args()
    refuse_capture(a.images, "a training split")
    rows = list(csv.DictReader(open(a.manifest, encoding="utf-8")))
    bad = {r.get("split") for r in rows} - {"train"}
    if bad:
        raise SystemExit(f"refusing: manifest has non-train rows ({sorted(bad)}); the student trains on train only")
    source_rows = len(rows)
    rows = [r for r in rows if os.path.exists(os.path.join(a.images, r.get("file") or f"{r['id']}.jpg"))]
    by_cat: dict[str, list[dict]] = defaultdict(list)
    for r in rows:
        by_cat[r["category"]].append(r)
    picked: list[dict] = []
    for cat in sorted(by_cat):
        group = sorted(by_cat[cat], key=lambda r: r["id"])
        random.Random(f"{a.seed}:{cat}").shuffle(group)
        n = len(group) if not a.limit else max(1, round(a.limit * len(group) / len(rows)))
        picked += group[:n]
    if a.limit:
        picked = picked[:a.limit]
    out = []
    for r in sorted(picked, key=lambda r: r["id"]):
        h = int(hashlib.sha256(f"{a.seed}:{r['id']}".encode()).hexdigest()[:8], 16) / 0xFFFFFFFF
        out.append({**{k: r.get(k, "") for k in KEEP}, "role": "holdout" if h < a.holdout else "train"})
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    with open(a.out, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=KEEP + ["role"])
        w.writeheader()
        w.writerows(out)
    counts: dict[str, int] = defaultdict(int)
    for r in out:
        counts[f"{r['role']}/{r['expect']}"] += 1
    meta = {"source_manifest": os.path.basename(a.manifest), "source_manifest_sha256": sha256_file(a.manifest),
            "source_rows": source_rows, "missing_images": source_rows - len(rows),
            "split_sha256": sha256_file(a.out), "rows": len(out), "limit": a.limit, "holdout": a.holdout, "seed": a.seed, "counts": dict(sorted(counts.items()))}
    write_json(os.path.splitext(a.out)[0] + ".json", meta)
    print(f"split: {len(out)} rows {dict(sorted(counts.items()))}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
