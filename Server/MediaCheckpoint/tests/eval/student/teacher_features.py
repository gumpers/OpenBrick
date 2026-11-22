#!/usr/bin/env python3
"""Teacher embeddings for feature distillation (v3f, docs/ON-DEVICE-MODEL.md "Gap analysis").

    teacher_features.py --split RUN/split.csv [--split EXTRA.csv ...] --images /data/openimages/feed \\
        --out /data/student/teacher/falconsai-feat.npz --device cuda

The Falconsai ViT's pooled embedding (the final layernorm of [CLS], the input of its classifier,
768-d) for every image in the given manifests, keyed by the SHA-256 of the image bytes, decoded as
teacher.py decodes them. Progress goes to OUT.jsonl as it runs, so a stop (the GPU guard's SIGTERM,
exit 75) resumes where it left off; OUT.npz is written at the end. Counts only on stdout.
"""
from __future__ import annotations

import argparse
import csv
import json
import os
import signal
import sys
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import check_device, sha256_bytes  # noqa: E402

CLASSIFIER = Path(os.environ.get("CLASSIFIER_DIR", "/app"))
MEMBER = "falconsai-feat"
DIM = 768


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--split", action="append", required=True)
    ap.add_argument("--images", required=True)
    ap.add_argument("--out", required=True, help="output .npz (progress in the matching .jsonl)")
    ap.add_argument("--device", default="cpu")
    a = ap.parse_args()
    stop = {"requested": False}
    signal.signal(signal.SIGTERM, lambda *_: stop.update(requested=True))
    check_device(a.device)
    sys.path.insert(0, str(CLASSIFIER))
    import numpy as np
    import torch

    import scorers
    from frames import extract

    torch.set_num_threads(int(os.environ.get("TORCH_THREADS", "4")))
    if a.device.startswith("cuda") and os.environ.get("EVAL_GPU_MEM_MIB"):
        dev = torch.device(a.device)
        index = dev.index if dev.index is not None else torch.cuda.current_device()
        torch.cuda.set_per_process_memory_fraction(
            min(1.0, int(os.environ["EVAL_GPU_MEM_MIB"]) * 2**20 / torch.cuda.get_device_properties(index).total_memory), index)
    out_npz = Path(a.out)
    progress = out_npz.with_suffix(".jsonl")
    done: dict[str, list[float]] = {}
    if progress.exists():
        for line in progress.read_text().splitlines():
            try:
                r = json.loads(line)
                if len(r["emb"]) == DIM:
                    done[r["sha256"]] = r["emb"]
            except (ValueError, KeyError, TypeError):
                continue  # a torn last line is redone
    run = scorers.load(MEMBER, torch.device(a.device))
    counts = {"rows": 0, "cached": 0, "embedded": 0, "missing_or_undecodable": 0}
    with open(progress, "a", encoding="utf-8") as f:
        for split in a.split:
            with open(split, newline="", encoding="utf-8") as m:
                rows = list(csv.DictReader(m))
            for r in rows:
                if stop["requested"]:
                    print(f"yielded: {counts['embedded']} embedded this run, progress flushed", file=sys.stderr)
                    return 75
                counts["rows"] += 1
                path = Path(a.images) / (r.get("file") or f"{r['id']}.jpg")
                try:
                    body = path.read_bytes()
                except OSError:
                    counts["missing_or_undecodable"] += 1
                    continue
                h = sha256_bytes(body)
                if h in done:
                    counts["cached"] += 1
                    continue
                frames = extract(body, "image/jpeg")
                if not frames.images:
                    counts["missing_or_undecodable"] += 1
                    continue
                emb = run(frames.images[:1])[0]["emb"]
                done[h] = emb
                f.write(json.dumps({"sha256": h, "emb": emb}) + "\n")
                f.flush()
                counts["embedded"] += 1
    shas = sorted(done)
    tmp = out_npz.with_suffix(".tmp.npz")
    np.savez(tmp, sha256=np.array(shas), emb=np.array([done[s] for s in shas], dtype=np.float16),
             member=np.array(MEMBER))
    os.replace(tmp, out_npz)
    counts["total"] = len(shas)
    print(json.dumps(counts))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
