"""
End-to-end scoring through the service's own path: frames.extract (decode,
animation and video sampling), ensemble.combine (members, crops) - the same
code the HTTP handler runs, minus HTTP.

    python service_eval.py --manifest M --dir D --out OUT --models SPEC --tag T \
        [--frames new|old] [--device cuda]

--frames old loads the pre-change classifier/frames.py (git show
<base>:Server/MediaCheckpoint/classifier/frames.py > /data/frames_old.py) to
reproduce the original behaviour: first frame only, 4 video frames,
duration-based seeking. Writes one JSON line per file: score, per-member
scores, frames, kind, reason, ms. Scores only, never pixels.
"""

from __future__ import annotations

import argparse
import csv
import importlib.util
import json
import mimetypes
import os
import sys
import time
from pathlib import Path

import torch

sys.path.insert(0, os.environ.get("CLASSIFIER_DIR", "/app"))
import ensemble  # noqa: E402
import frames as frames_new  # noqa: E402
import scorers  # noqa: E402


def _old_frames(path: str):
    spec = importlib.util.spec_from_file_location("frames_old", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _header(mp4: bytes) -> bytes:
    """ftyp..moov of a faststart MP4 (what the checkpoint keeps)."""
    off = 0
    while off + 8 <= len(mp4):
        size = int.from_bytes(mp4[off:off + 4], "big")
        if mp4[off + 4:off + 8] == b"moov":
            return mp4[:off + size]
        off += size
    return b""


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", required=True)
    ap.add_argument("--dir", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--models", required=True)
    ap.add_argument("--tag", required=True)
    ap.add_argument("--frames", default="new")
    ap.add_argument("--old-path", default="/data/frames_old.py")
    ap.add_argument("--device", default="cpu")
    ap.add_argument("--heads", default="/app/heads")
    ap.add_argument("--runtime", default="torch", choices=["torch", "onnx"])
    ap.add_argument("--range", default="", choices=["", "first", "later"],
                    help="clips only: score the first 45%% of the bytes, or bytes 25-60%% "
                         "(with the file's header for --frames new, as the checkpoint sends them)")
    a = ap.parse_args()
    torch.set_num_threads(int(os.environ.get("TORCH_THREADS", "8")))
    dev = torch.device(a.device)
    fr = _old_frames(a.old_path) if a.frames == "old" else frames_new
    members, need = ensemble.members_from_spec(a.models, Path(a.heads))
    backbones = {}
    for m in members:
        if m.backbone not in backbones:
            if a.runtime == "onnx":
                from onnx_backbones import backbone
                run = backbone(m.backbone)
            else:
                run = scorers.load(m.backbone + ("-feat" if m.backbone in need else ""), dev)

            def batched(images, run=run):
                out = []
                for i in range(0, len(images), 8):
                    out += run(images[i:i + 8])
                return out
            backbones[m.backbone] = batched
    rows = list(csv.DictReader(open(a.manifest, encoding="utf-8")))
    done = set()
    if os.path.exists(a.out):
        done = {(json.loads(l)["file"], json.loads(l)["tag"]) for l in open(a.out, encoding="utf-8")}
    with open(a.out, "a", encoding="utf-8") as out:
        for r in rows:
            f = r.get("file") or f"{r['id']}.jpg"
            if (f, a.tag) in done:
                continue
            if not os.path.exists(os.path.join(a.dir, f)):
                continue  # never downloaded
            body = open(os.path.join(a.dir, f), "rb").read()
            ctype = mimetypes.guess_type(f)[0] or "application/octet-stream"
            kw = {}
            if a.range:
                if not f.startswith("clip_"):
                    continue
                if a.range == "first":
                    body = body[: int(len(body) * 0.45)]
                else:
                    start, end = int(len(body) * 0.25), int(len(body) * 0.60)
                    if a.frames == "new":
                        kw = {"header": _header(body), "offset": start, "total": len(body)}
                    body = body[start:end]
            t = time.monotonic()
            got = fr.extract(body, ctype, **kw)
            imgs = got.images if hasattr(got, "images") else got
            kind = getattr(got, "kind", "video" if ctype.startswith("video/") else "image")
            if not imgs:
                res = {"score": None, "scores": {}, "categories": [], "inputs": 0}
            else:
                if a.frames == "old" and kind != "video":
                    imgs = [im.copy() for im in imgs]
                res = ensemble.combine(members, backbones, imgs, is_image=kind != "video")
            out.write(json.dumps({"model": a.tag, "tag": a.tag, "id": r["id"], "file": f,
                                  "score": res["score"] if res["score"] is not None else 0.0,
                                  "undecodable": res["score"] is None, "scores": res["scores"],
                                  "frames": len(imgs), "kind": kind,
                                  "reason": getattr(got, "reason", ""),
                                  "ms": int((time.monotonic() - t) * 1000)}) + "\n")
            out.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
