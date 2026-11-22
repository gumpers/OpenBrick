"""
ONNX int8 backbones for the `light` runtime (export_onnx.py builds them).
Each returns, per image, the model's own score and its [CLS] embedding.
Preprocessing follows each model's preprocessor_config.json.
"""

from __future__ import annotations

import json
import os
from pathlib import Path

import numpy as np
import onnxruntime as ort
from PIL import Image

MODELS_DIR = Path(os.environ.get("MODELS_DIR", "/models"))
THREADS = int(os.environ.get("ORT_THREADS", "4"))
BATCH = int(os.environ.get("BATCH", "4"))
_EXPLICIT = {"nsfw", "porn", "hentai", "sexy", "explicit"}

def backbone(key: str):
    meta = json.loads((MODELS_DIR / "onnx.json").read_text())[key]
    d = MODELS_DIR / meta["dir"]
    pre = json.loads((d / "preprocessor_config.json").read_text())
    size = pre.get("size", {"height": 224, "width": 224})
    h, w = (int(size["height"]), int(size["width"])) if isinstance(size, dict) else (int(size), int(size))
    if meta.get("size"):  # exported at its own input size (e.g. adamcodd224)
        h = w = int(meta["size"])
    scale = float(pre.get("rescale_factor", 1 / 255)) if pre.get("do_rescale", True) else 1.0
    mean = np.array(pre.get("image_mean", [0.5, 0.5, 0.5]), dtype=np.float32).reshape(1, 3, 1, 1)
    std = np.array(pre.get("image_std", [0.5, 0.5, 0.5]), dtype=np.float32).reshape(1, 3, 1, 1)
    normalise = bool(pre.get("do_normalize", True))
    labels = {int(k): str(v).lower() for k, v in meta["id2label"].items()}
    idx = [i for i, l in labels.items() if l in _EXPLICIT]
    if not idx:
        raise SystemExit(f"{key}: no explicit label in {labels}")
    opts = ort.SessionOptions()
    opts.intra_op_num_threads = THREADS
    opts.inter_op_num_threads = 1
    sess = ort.InferenceSession(str(d / meta["file"]), opts, providers=["CPUExecutionProvider"])

    def run(images: list[Image.Image]) -> list[dict]:
        out = []
        for i in range(0, len(images), BATCH):
            arr = np.stack([np.asarray(im.convert("RGB").resize((w, h), Image.BILINEAR), dtype=np.float32)
                            for im in images[i:i + BATCH]]).transpose(0, 3, 1, 2) * scale
            if normalise:
                arr = (arr - mean) / std
            logits, feats = sess.run(["logits", "features"], {"pixel_values": arr.astype(np.float32)})
            logits = logits - logits.max(axis=1, keepdims=True)
            probs = np.exp(logits) / np.exp(logits).sum(axis=1, keepdims=True)
            out += [{"score": float(probs[n, idx].sum()), "emb": feats[n].tolist()} for n in range(len(probs))]
        return out

    return run
