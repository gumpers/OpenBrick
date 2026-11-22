#!/usr/bin/env python3
"""DINOv2-S as a Core ML model, for the photo key's Debug-only session log.

Converts timm's `vit_small_patch14_dinov2.lvd142m` (DINOv2 ViT-S/14, Apache-2.0) to an ML program
with one input, `image` (224 x 224 RGB), and one output, `cls` (the unit-length class token, 384
floats): the same feature `eval.py` calls dinos-cls. ImageNet normalisation is inside the model, so
the app only resizes the subject crop. Weights are stored in float16.

Then checks it against PyTorch on synthetic frames from a harness export (subject crop and resize
as eval.py does them), and writes reference vectors for the Swift parity test.

Usage (macOS, in a venv with torch 2.7.0, torchvision 0.22.0, timm 1.0.31, coremltools 9.0,
numpy < 2 and pillow; newer torch or numpy break coremltools' converter):
  python3 dinov2_coreml.py OUT_DIR [--export DIR] [--check N]
Writes OUT_DIR/DINOv2S.mlpackage and, with --export, OUT_DIR/reference.json. The model isn't
committed and never ships: scripts/photo-key-session-model.sh compiles it and copies it into a
Debug build's container on a test phone.
"""
import argparse, json, os, sys

import numpy as np
import torch
import timm
import coremltools as ct
from PIL import Image

sys.path.insert(0, os.path.dirname(__file__))
from eval import crop, load  # noqa: E402  (the same subject crop eval.py measured)

MODEL = "vit_small_patch14_dinov2.lvd142m"


class Embed(torch.nn.Module):
    def __init__(self):
        super().__init__()
        self.net = timm.create_model(MODEL, pretrained=True, num_classes=0, img_size=224, dynamic_img_size=False).eval()
        self.register_buffer("mean", torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))

    def forward(self, image):  # image: 0-1 RGB, (1, 3, 224, 224)
        tokens = self.net.forward_features((image - self.mean) / self.std)
        return torch.nn.functional.normalize(tokens[:, 0], dim=-1)


def subject_image(row):
    img = np.asarray(Image.open(row["path"]).convert("RGB"))
    return Image.fromarray(crop(img, row, "subj")).resize((224, 224), Image.BICUBIC)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out"); ap.add_argument("--export"); ap.add_argument("--check", type=int, default=60)
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)
    model = Embed().eval()
    traced = torch.jit.trace(model, torch.rand(1, 3, 224, 224))
    mlmodel = ct.convert(traced, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS17,
                         inputs=[ct.ImageType(name="image", shape=(1, 3, 224, 224), scale=1 / 255.0, color_layout=ct.colorlayout.RGB)],
                         outputs=[ct.TensorType(name="cls")], compute_precision=ct.precision.FLOAT16)
    mlmodel.short_description = "DINOv2 ViT-S/14 class token (unit length). OpenBrick photo key session log, Debug only."
    mlmodel.license = "Apache-2.0 (DINOv2, Meta Platforms)"
    path = os.path.join(args.out, "DINOv2S.mlpackage")
    mlmodel.save(path)
    print("saved", path)
    if not args.export:
        return
    rows = [r for r in load(args.export) if r.get("fgBox") or r.get("salBox")]
    step = max(1, len(rows) // args.check)
    sample = rows[::step][:args.check]
    cosines, refs = [], []
    for r in sample:
        im = subject_image(r)
        t = torch.from_numpy(np.asarray(im).copy()).permute(2, 0, 1).float().unsqueeze(0) / 255
        with torch.no_grad():
            want = model(t)[0].numpy()
        got = np.asarray(mlmodel.predict({"image": im})["cls"]).reshape(-1)
        got = got / np.linalg.norm(got)
        cosines.append(float(np.dot(want, got)))
        refs.append({"id": r["id"], "fgBox": r.get("fgBox"), "salBox": r.get("salBox"), "cls": [round(float(x), 6) for x in want]})
    print(f"Core ML vs PyTorch on {len(sample)} synthetic frames: cosine min {min(cosines):.5f}, median {np.median(cosines):.5f}")
    json.dump({"model": MODEL, "export": os.path.abspath(args.export), "frames": refs}, open(os.path.join(args.out, "reference.json"), "w"))
    if min(cosines) < 0.995:
        sys.exit("Core ML output differs from PyTorch more than expected")


if __name__ == "__main__":
    main()
