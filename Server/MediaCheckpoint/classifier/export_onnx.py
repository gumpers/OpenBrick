"""
Build-time only: export pinned HF ViT classifiers to ONNX and quantise them
to int8 for the `light` CPU backend.

    MODELS_DIR=/models python export_onnx.py falconsai [adamcodd ...]

For each backbone writes MODELS_DIR/<dir>/model.int8.onnx with two outputs,
`logits` and `features` (the classifier's own input: final layernorm of the
[CLS] token, used by the linear heads), and records the export in
MODELS_DIR/onnx.json. Run inside the builder stage of Dockerfile.onnx.
"""

import json
import os
import sys
from pathlib import Path

import torch
from onnxruntime.quantization import QuantType, quantize_dynamic
from transformers import AutoModelForImageClassification

MODELS_DIR = Path(os.environ.get("MODELS_DIR", "/models"))
DIRS = {
    "falconsai": "Falconsai__nsfw_image_detection",
    "adamcodd": "AdamCodd__vit-base-nsfw-detector",
    "lukejacob": "LukeJacob2023__nsfw-image-detector",
    # AdamCodd's 384 px ViT run at 224 px (interpolated position embeddings):
    # Falconsai's CPU cost, AdamCodd's embedding. The CPU default.
    "adamcodd224": "AdamCodd__vit-base-nsfw-detector",
}
SIZES = {"adamcodd224": 224}


class WithFeatures(torch.nn.Module):
    def __init__(self, model, interpolate: bool):
        super().__init__()
        self.m = model
        self.interpolate = interpolate

    def forward(self, pixel_values):
        out = self.m.vit(pixel_values=pixel_values, interpolate_pos_encoding=self.interpolate)
        feat = out.last_hidden_state[:, 0]  # vit applies the final layernorm
        return self.m.classifier(feat), feat


meta_path = MODELS_DIR / "onnx.json"
meta = json.loads(meta_path.read_text()) if meta_path.exists() else {}
for key in sys.argv[1:] or ["falconsai"]:
    d = MODELS_DIR / DIRS[key]
    model = AutoModelForImageClassification.from_pretrained(d).eval()
    size = SIZES.get(key, model.config.image_size)
    suffix = f"{size}." if key in SIZES else ""
    fp32, int8 = d / f"model.{suffix}fp32.onnx", d / f"model.{suffix}int8.onnx"
    torch.onnx.export(
        WithFeatures(model, key in SIZES), (torch.zeros(1, 3, size, size),), str(fp32),
        input_names=["pixel_values"], output_names=["logits", "features"],
        dynamic_axes={"pixel_values": {0: "batch"}, "logits": {0: "batch"}, "features": {0: "batch"}},
        opset_version=17,
    )
    # MatMul only: ViT weights are almost all in MatMuls, and onnxruntime's CPU
    # provider has no ConvInteger kernel for a quantised patch-embedding Conv.
    quantize_dynamic(str(fp32), str(int8), weight_type=QuantType.QInt8, op_types_to_quantize=["MatMul"])
    fp32.unlink()
    meta[key] = {"dir": DIRS[key], "file": int8.name, "size": size, "quantization": "dynamic-int8-matmul", "opset": 17,
                 "torch": torch.__version__, "id2label": {str(k): v for k, v in model.config.id2label.items()}}
    print(f"exported {int8} ({int8.stat().st_size // 1024} KiB)")
meta_path.write_text(json.dumps(meta, indent=1))
