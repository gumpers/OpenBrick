"""
Shared pieces of the student pipeline (see README.md in this directory).

The student has one backbone and two sigmoid outputs, `explicit` and
`suggestive`, each trained to reproduce the teacher ensemble's calibrated
score for its category (ensemble.calibrate: a member's operating point maps
to 0.5). The deployed score is max(explicit, suggestive), so the device
threshold keeps its meaning: 0.5 = "the teacher's operating point".

Runs inside the student image (Dockerfile here) through ../run.sh: the
classifier code is at /app, the eval harness at /eval, data at /data.
Importing this module needs only the standard library; torch, timm and the
classifier's ensemble.py are imported where they are used.
"""

from __future__ import annotations

import hashlib
import json
import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [os.environ.get("CLASSIFIER_DIR", "/app"), str(HERE.parent)]

HEADS = ("explicit", "suggestive")
DEFAULT_SPEC = "falconsai@0.5,head-adamcodd@0.2"  # the live `vit` ensemble


def sha256_bytes(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()


def sha256_file(path: str | Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def write_json(path: str | Path, obj) -> None:
    tmp = f"{path}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(obj, f, indent=1, sort_keys=True)
        f.write("\n")
    os.replace(tmp, path)


def read_jsonl(path: str | Path) -> list[dict]:
    """Rows of a JSON-lines cache, skipping lines a crash left unreadable
    (a hard power-off can leave a NUL-filled tail). Those images are simply
    labelled again."""
    rows, bad = [], 0
    with open(path, "rb") as f:
        for line in f:
            if not line.strip():
                continue
            try:
                rows.append(json.loads(line))
            except ValueError:
                bad += 1
    if bad:
        print(f"WARNING: {path}: skipped {bad} unreadable line(s)", file=sys.stderr)
    return rows


def member_heads(spec: str) -> dict[str, list[tuple[str, float]]]:
    """Student head -> the teacher members (name, operating point) it learns.
    A member's category comes from ensemble.CATEGORY, as in the service."""
    from ensemble import CATEGORY, parse

    out: dict[str, list[tuple[str, float]]] = {h: [] for h in HEADS}
    for name, t, _views in parse(spec):
        out[CATEGORY.get(name, "suggestive")].append((name, t))
    return out


def soft_targets(record: dict, spec: str) -> dict[str, float]:
    """Calibrated teacher score per student head (0 if the head has no member)."""
    from ensemble import calibrate

    return {h: max((calibrate(record["scores"][name], t) for name, t in members), default=0.0)
            for h, members in member_heads(spec).items()}


def build_student(arch: str, init_file: str | None = None):
    """timm model with one logit per head. `init_file` is a pinned
    model.safetensors (ImageNet-1k init); its classifier is dropped."""
    import timm

    kw = {"pretrained": bool(init_file), "num_classes": len(HEADS)}
    if init_file:
        kw["pretrained_cfg_overlay"] = {"file": init_file}
    return timm.create_model(arch, **kw)


def eval_transform(size: int, mean, std):
    """Whole image squashed to size x size (no crop), as the teachers' HF
    processors do and as Vision's scaleFill does on the device."""
    from torchvision import transforms as T

    return T.Compose([T.Resize((size, size), interpolation=T.InterpolationMode.BILINEAR, antialias=True),
                      T.ToTensor(), T.Normalize(mean, std)])


def load_student(run_dir: str | Path, device: str = "cpu"):
    """(model in eval mode, run metadata) from a train.py run directory."""
    import torch
    from safetensors.torch import load_file

    run_dir = Path(run_dir)
    meta = json.loads((run_dir / "run.json").read_text())
    model = build_student(meta["student"]["arch"])
    model.load_state_dict(load_file(str(run_dir / "student.safetensors")))
    return model.eval().to(torch.device(device)), meta


def check_device(device: str) -> None:
    """CPU unless the operator asked for CUDA by name. The GPU is shared with
    the live classifier; a CUDA run needs the maintainer's go-ahead (README)."""
    if device != "cpu" and not device.startswith("cuda"):
        raise SystemExit(f"unknown device {device}")
    if device.startswith("cuda"):
        print("WARNING: CUDA requested. Only with the maintainer's approval (see README).", file=sys.stderr)
