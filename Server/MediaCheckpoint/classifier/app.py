"""
Still media classifier, torch runtime (`vit` backend): scores images and
short videos for explicit and suggestive content. GPU when available, else
CPU.

Contract: ../docs/classifier-contract.md (shared HTTP code in service.py,
frame extraction in frames.py, model combination in ensemble.py, model
adapters in scorers.py). Bodies are never stored.

MODELS (see ensemble.py) picks the members; weights are baked into the
image under MODELS_DIR (Dockerfile), pinned revisions in
MODELS_DIR/pins.json, heads in HEADS_DIR.
"""

from __future__ import annotations

import json
import os
from pathlib import Path

import torch

import scorers
from ensemble import members_from_spec
from service import THRESHOLD, log, make_app

MODELS_DIR = Path(os.environ.get("MODELS_DIR", "/models"))
HEADS_DIR = Path(os.environ.get("HEADS_DIR", "/app/heads"))
BATCH = int(os.environ.get("BATCH", "8"))
torch.set_num_threads(int(os.environ.get("TORCH_THREADS", "4")))

_want = os.environ.get("TORCH_DEVICE", "auto").lower()
if _want == "auto":
    _want = "cuda" if torch.cuda.is_available() else "cpu"
if _want == "cuda" and not torch.cuda.is_available():
    raise SystemExit("TORCH_DEVICE=cuda but no CUDA device is visible (is the nvidia runtime granted?)")
DEVICE = torch.device(_want)
DEVICE_NAME = torch.cuda.get_device_name(DEVICE) if DEVICE.type == "cuda" else "cpu"

# Measured choice (docs/classifier-evaluation.md). GPU: Falconsai for explicit
# nudity at its original point plus the suggestive head on AdamCodd (384 px).
# CPU: AdamCodd at 384 px takes ~2 s an image there, so one pass at 224 px
# with its own score and head (the `light` default).
MODELS = os.environ.get("MODELS") or ("falconsai@0.5,head-adamcodd@0.2" if DEVICE.type == "cuda"
                                      else "adamcodd224@0.5,head-adamcodd224@0.3")

members, need_emb = members_from_spec(MODELS, HEADS_DIR)


def _batched(adapter):
    def run(images):
        out = []
        for i in range(0, len(images), BATCH):
            out += adapter(images[i:i + BATCH])
        return out
    return run


backbones = {}
for m in members:
    if m.backbone not in backbones:
        key = m.backbone + ("-feat" if m.backbone in need_emb else "")
        backbones[m.backbone] = _batched(scorers.load(key, DEVICE))

_pins = json.loads((MODELS_DIR / "pins.json").read_text()) if (MODELS_DIR / "pins.json").exists() else {}
MODEL_NAME = "+".join(m.name for m in members)
log.info(f"members {MODELS} on {DEVICE_NAME} threshold={THRESHOLD} pins={_pins}")

app = make_app(members, backbones, {"model": MODEL_NAME, "device": DEVICE_NAME, "runtime": "torch",
                                    "pins": _pins})
