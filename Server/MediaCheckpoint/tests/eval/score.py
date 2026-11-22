"""
Score every image in a manifest with one or more candidate models.

    python score.py --manifest M.csv --images DIR --out scores.jsonl \
        --models falconsai,freepik [--device cpu|cuda] [--pre 512] [--batch 8]

Runs inside the eval image (tests/eval/Dockerfile). Images are read from
DIR/<id>.jpg (or the manifest's `file` column), scaled the way the service
scales them (`--pre`: longest side, 0 = no pre-scaling), then handed to each
model. Appends one JSON line per (model, image); rows already in --out are
skipped, so an interrupted run resumes. Scores only, never pixels.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import sys
import time

import torch
from PIL import Image, ImageFile

import models

ImageFile.LOAD_TRUNCATED_IMAGES = True


def _open(path: str, pre: int) -> Image.Image:
    img = Image.open(path)
    img.seek(0)
    img = img.convert("RGB")
    if pre:
        img.thumbnail((pre, pre))
    return img


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", required=True)
    ap.add_argument("--images", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--models", required=True)
    ap.add_argument("--device", default="cpu")
    ap.add_argument("--pre", type=int, default=512)
    ap.add_argument("--batch", type=int, default=8)
    ap.add_argument("--tag", default="", help="label stored with each row, e.g. 'pre512'")
    a = ap.parse_args()
    torch.set_num_threads(int(os.environ.get("TORCH_THREADS", "8")))
    device = torch.device(a.device)
    rows = list(csv.DictReader(open(a.manifest, encoding="utf-8")))
    done: set[tuple[str, str, str]] = set()
    if os.path.exists(a.out):
        for line in open(a.out, encoding="utf-8"):
            r = json.loads(line)
            done.add((r["model"], r["id"], r.get("tag", "")))
    out = open(a.out, "a", encoding="utf-8")
    for key in a.models.split(","):
        todo = [r for r in rows if (key, r["id"], a.tag) not in done]
        if not todo:
            continue
        if key.endswith("-onnx"):
            # The `light` runtime's own int8 backbone (classifier/onnx_backbones.py).
            from onnx_backbones import backbone
            run = backbone(key.removesuffix("-onnx"))
        else:
            run = models.load(key, device)
        started, n = time.monotonic(), 0
        for i in range(0, len(todo), a.batch):
            chunk = todo[i:i + a.batch]
            imgs, keep = [], []
            for r in chunk:
                path = os.path.join(a.images, r.get("file") or f"{r['id']}.jpg")
                try:
                    imgs.append(_open(path, a.pre))
                    keep.append(r)
                except Exception as e:  # noqa: BLE001
                    print(f"skip {r['id']}: {type(e).__name__}", file=sys.stderr)
            if not imgs:
                continue
            for r, res in zip(keep, run(imgs)):
                out.write(json.dumps({"model": key, "id": r["id"], "tag": a.tag, **res}) + "\n")
            out.flush()
            n += len(imgs)
        dt = time.monotonic() - started
        print(f"{key}: {n} images in {dt:.1f}s ({1000 * dt / max(n, 1):.1f} ms/img, batch {a.batch}, {a.device})",
              file=sys.stderr)
        del run
        if device.type == "cuda":
            torch.cuda.empty_cache()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
