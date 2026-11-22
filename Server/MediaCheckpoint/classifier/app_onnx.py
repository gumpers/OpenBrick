"""
Still media classifier, ONNX runtime (`light` backend): pinned HF ViT
classifiers exported to ONNX and quantised to int8 at build time
(export_onnx.py), served on CPU by onnxruntime. No torch at runtime.

Same contract and member spec as app.py (service.py, ensemble.py). Each
backbone returns its own score and the [CLS] embedding, so `head-<name>`
members cost one dot product. Preprocessing follows each model's own
preprocessor_config.json (resize, rescale, normalise).
"""

from __future__ import annotations

import json
import os
from pathlib import Path

import onnxruntime as ort

from ensemble import members_from_spec
from onnx_backbones import THREADS, backbone
from service import THRESHOLD, log, make_app

MODELS_DIR = Path(os.environ.get("MODELS_DIR", "/models"))
HEADS_DIR = Path(os.environ.get("HEADS_DIR", "/app/heads"))
# Measured choice (docs/classifier-evaluation.md): one int8 ViT-B pass
# (AdamCodd at 224 px), its own score plus the suggestive head on its
# embedding. `falconsai` is also in the image for MODELS=...,falconsai@0.5.
MODELS = os.environ.get("MODELS") or "adamcodd224@0.5,head-adamcodd224@0.3"

members, _ = members_from_spec(MODELS, HEADS_DIR)
backbones = {k: backbone(k) for k in dict.fromkeys(m.backbone for m in members)}
_pins = json.loads((MODELS_DIR / "pins.json").read_text()) if (MODELS_DIR / "pins.json").exists() else {}
MODEL_NAME = "+".join(m.name for m in members) + "+int8"
log.info(f"members {MODELS} on cpu (onnxruntime {ort.__version__}, {THREADS} threads) threshold={THRESHOLD}")

app = make_app(members, backbones, {"model": MODEL_NAME, "device": "cpu", "runtime": "onnx-int8", "pins": _pins})
