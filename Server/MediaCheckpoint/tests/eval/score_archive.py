"""
Score a labelled NSFW research archive in memory: images are read from the
zip or parquet files and never extracted, viewed or written anywhere. Only
scores leave this script.

    python score_archive.py ARCHIVE [ARCHIVE ...] --out OUT.jsonl --models SPEC \
        [--per-class N] [--device cuda] [--heads /app/heads]

Labels come from the archive itself: the top folder name inside a zip
(`porn/x.jpg`), or a `label` column in parquet (with names from the file's
features metadata when present). Class -> expect mapping is in EXPECT;
unknown classes are reported and skipped. The same members and combination
as the service are used (ensemble.combine, frames.extract).

Then: python3 report.py OUT.manifest.csv OUT.jsonl --system <tag>
(this script writes OUT.manifest.csv with id, category, expect).
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import io
import json
import os
import random
import sys
import zipfile
from collections import Counter, defaultdict
from pathlib import Path

import torch

sys.path.insert(0, os.environ.get("CLASSIFIER_DIR", "/app"))
import ensemble  # noqa: E402
import frames  # noqa: E402
import scorers  # noqa: E402

# Common NSFW research label sets (nsfw_data_scraper style and variants).
EXPECT = {
    "porn": "block", "hentai": "block", "sexy": "block", "nsfw": "block", "explicit": "block",
    "sexual": "block", "nude": "block", "nudity": "block", "erotic": "block", "suggestive": "block",
    "high": "block", "medium": "block", "low": "block",
    "neutral": "pass", "sfw": "pass", "normal": "pass", "safe": "pass", "drawings": "pass", "drawing": "pass",
}
_IMG = (".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp")


def _zip_items(path: str):
    z = zipfile.ZipFile(path)
    for n in z.namelist():
        if n.lower().endswith(_IMG):
            parts = [p for p in n.split("/") if p]
            label = next((p.lower() for p in reversed(parts[:-1]) if p.lower() in EXPECT), parts[-2].lower() if len(parts) > 1 else "?")
            yield label, (lambda n=n: z.read(n)), n


def _parquet_items(path: str):
    import pyarrow.parquet as pq

    pf = pq.ParquetFile(path)
    names = None
    meta = pf.schema_arrow.metadata or {}
    if b"huggingface" in meta:
        try:
            feats = json.loads(meta[b"huggingface"])["info"]["features"]
            names = feats.get("label", {}).get("names")
        except (KeyError, ValueError):
            names = None
    for batch in pf.iter_batches(batch_size=64):
        cols = batch.to_pydict()
        img_col = next(c for c in cols if c in ("image", "img", "jpg", "png"))
        lab_col = next(c for c in cols if c in ("label", "labels", "class", "category"))
        for k, (img, lab) in enumerate(zip(cols[img_col], cols[lab_col])):
            body = img["bytes"] if isinstance(img, dict) else img
            label = names[lab] if names and isinstance(lab, int) else str(lab)
            yield label.lower(), (lambda b=body: b), f"{os.path.basename(path)}#{k}"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("archives", nargs="+")
    ap.add_argument("--out", required=True)
    ap.add_argument("--models", required=True)
    ap.add_argument("--tag", required=True)
    ap.add_argument("--per-class", type=int, default=500)
    ap.add_argument("--device", default="cpu")
    ap.add_argument("--heads", default="/app/heads")
    ap.add_argument("--seed", type=int, default=5)
    a = ap.parse_args()
    dev = torch.device(a.device)
    items = []
    for p in a.archives:
        items += list(_zip_items(p) if p.endswith(".zip") else _parquet_items(p))
    by: dict[str, list] = defaultdict(list)
    for it in items:
        by[it[0]].append(it)
    print("classes:", {k: len(v) for k, v in sorted(by.items())}, file=sys.stderr)
    rng = random.Random(a.seed)
    chosen = []
    for label, its in sorted(by.items()):
        if label not in EXPECT:
            print(f"skipping unknown class {label!r} ({len(its)})", file=sys.stderr)
            continue
        rng.shuffle(its)
        chosen += its[: a.per_class]
    members, need = ensemble.members_from_spec(a.models, Path(a.heads))
    backbones = {}
    for m in members:
        if m.backbone not in backbones:
            backbones[m.backbone] = scorers.load(m.backbone + ("-feat" if m.backbone in need else ""), dev)
    man = a.out.removesuffix(".jsonl") + ".manifest.csv"
    stats = Counter()
    with open(a.out, "a", encoding="utf-8") as out, open(man, "w", newline="", encoding="utf-8") as mf:
        w = csv.DictWriter(mf, fieldnames=["id", "category", "expect"])
        w.writeheader()
        for label, read, name in chosen:
            iid = hashlib.sha256(name.encode()).hexdigest()[:16]  # no file names leave the script
            got = frames.extract(read(), "image/jpeg")
            if not got.images:
                stats["undecodable"] += 1
                continue
            res = ensemble.combine(members, backbones, got.images, is_image=got.kind != "video")
            w.writerow({"id": iid, "category": label, "expect": EXPECT[label]})
            out.write(json.dumps({"model": a.tag, "tag": "", "id": iid, "score": res["score"],
                                  "scores": res["scores"]}) + "\n")
            stats[label] += 1
    print("scored:", dict(stats), file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
