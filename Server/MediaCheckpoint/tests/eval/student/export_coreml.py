"""
Export a trained student to Core ML (.mlpackage) in one or more weight
formats, record their sizes, and optionally score a manifest with each
variant's PyTorch twin (the same compressed weights, run in torch).

    python student/export_coreml.py --run /data/student/runs/RUN [--variants fp16,int8,pal6] \
        [--twin-manifest /data/openimages/manifest-valtest.csv --twin-images /data/openimages/feed]

Variants:
  fp16   float16 weights and compute
  int8   weight-only int8, symmetric, per output channel (linear_quantize_weights)
  palN   N-bit k-means palettization per tensor (coremltools.optimize.torch
         PostTrainingPalettizer, carried into the model as constexpr_lut_to_dense)

Model interface (Vision-friendly): input `image`, RGB, SIZE x SIZE, pixels
0..255 (scaled to 0..1 by the model; mean/std are applied inside). Outputs
`explicit`, `suggestive` and `score` = max of the two, each shape (1,).
BatchNorm is folded into the convolutions first (checked numerically), so
no batch_norm op is left for the Neural Engine. Minimum target iOS 17.

On Linux, coremltools converts, compresses and saves. It cannot run the
model (`predict` needs macOS: coremltools.libcoremlpython is not in the
Linux wheel), compile it to .mlmodelc, or report which compute unit runs
each op. Those steps are in check_coreml_mac.py and README.md, for a Mac.
The twin scores therefore measure the compression's effect on accuracy, not
Core ML's float16 arithmetic on the device.

Writes RUN/coreml/Student-<variant>.mlpackage, RUN/coreml/export.json and,
with --twin-*, RUN/twin-valtest.jsonl rows named student-<run>-<variant>.
"""

from __future__ import annotations

import argparse
import copy
import json
import logging
import os
import sys
import time
import warnings
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import HEADS, load_student, write_json  # noqa: E402

os.environ.setdefault("TQDM_DISABLE", "1")  # coremltools' per-pass progress bars

import torch  # noqa: E402

warnings.filterwarnings("ignore")
logging.getLogger("coremltools").setLevel(logging.WARNING)


class Deploy(torch.nn.Module):
    """Normalisation in front, sigmoid heads and their max behind."""

    def __init__(self, model, mean, std):
        super().__init__()
        self.m = model
        self.register_buffer("mean", torch.tensor(mean).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor(std).view(1, 3, 1, 1))

    def forward(self, x):
        p = torch.sigmoid(self.m((x - self.mean) / self.std))
        return p[:, 0], p[:, 1], p.max(1).values


def fold_batchnorm(model: torch.nn.Module) -> int:
    """Fold each BatchNorm that directly follows a Conv2d among a module's
    children (timm's conv_pw/bn1, conv_dw/bn2 ... layout). timm's
    BatchNormAct2d keeps its activation. Returns the number folded."""
    from torch.nn.utils.fusion import fuse_conv_bn_eval

    n = 0
    for parent in list(model.modules()):
        names = list(parent._modules)
        for a, b in zip(names, names[1:]):
            conv, bn = parent._modules[a], parent._modules[b]
            if isinstance(conv, torch.nn.Conv2d) and isinstance(bn, torch.nn.BatchNorm2d) and bn.affine:
                parent._modules[a] = fuse_conv_bn_eval(conv, bn)
                tail = [m for m in (getattr(bn, "drop", None), getattr(bn, "act", None)) if m is not None]
                parent._modules[b] = torch.nn.Sequential(*tail) if tail else torch.nn.Identity()
                n += 1
    return n


def int8_twin(model: torch.nn.Module, threshold: int = 2048) -> torch.nn.Module:
    """What linear_quantize_weights(int8, linear_symmetric, per_channel) does
    to each conv/linear weight with >= `threshold` elements."""
    m = copy.deepcopy(model)
    with torch.no_grad():
        for mod in m.modules():
            if isinstance(mod, (torch.nn.Conv2d, torch.nn.Linear)) and mod.weight.numel() >= threshold:
                w = mod.weight
                scale = w.abs().amax(dim=tuple(range(1, w.dim())), keepdim=True).clamp(min=1e-12) / 127
                mod.weight.copy_((w / scale).round().clamp(-127, 127) * scale)
    return m


def palettize(model: torch.nn.Module, bits: int) -> torch.nn.Module:
    from coremltools.optimize.torch.palettization import PostTrainingPalettizer, PostTrainingPalettizerConfig

    # Its k-means logger sets its own INFO level at import; one line per layer.
    for name in list(logging.root.manager.loggerDict):
        if name.startswith("coremltools"):
            logging.getLogger(name).setLevel(logging.WARNING)
    cfg =PostTrainingPalettizerConfig.from_dict({"global_config": {"n_bits": bits, "granularity": "per_tensor"}})
    return PostTrainingPalettizer(model, cfg).compress()


def dir_size(p: Path) -> int:
    return sum(f.stat().st_size for f in p.rglob("*") if f.is_file())


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--run", required=True)
    ap.add_argument("--variants", default="fp16,int8,pal6")
    ap.add_argument("--target", default="iOS17")
    ap.add_argument("--twin-manifest")
    ap.add_argument("--twin-images")
    ap.add_argument("--twin-out")
    a = ap.parse_args()
    import coremltools as ct
    import timm
    from coremltools.optimize.coreml import OpLinearQuantizerConfig, OptimizationConfig, linear_quantize_weights

    torch.set_num_threads(int(os.environ.get("TORCH_THREADS", "4")))
    run_dir = Path(a.run)
    model, meta = load_student(run_dir)
    st = meta["student"]
    size = st["size"]
    model = timm.utils.reparameterize_model(model)  # MobileOne and friends; no-op otherwise
    probe = torch.rand(4, 3, size, size)
    with torch.no_grad():
        before = model(probe)
        folded = fold_batchnorm(model)
        drift = float((model(probe) - before).abs().max())
    if drift > 1e-3:
        raise SystemExit(f"BatchNorm folding changed outputs by {drift}; check the module order")
    out_dir = run_dir / "coreml"
    out_dir.mkdir(exist_ok=True)
    teacher = meta["teacher"]
    provenance = {
        "still.run_id": meta["run_id"], "still.code_rev": meta["code_rev"],
        "still.teacher_id": teacher["teacher_id"], "still.teacher_spec": teacher["spec"],
        "still.teachers": ", ".join(f"{v['model_id']}@{v['revision']}" for v in teacher["models"].values()),
        "still.split_sha256": meta["data"]["split_sha256"],
        "still.source_manifest_sha256": (meta["data"].get("split") or {}).get("source_manifest_sha256", ""),
        "still.image_set_sha256": meta["data"]["image_set_sha256"],
        "still.init": f"{meta['init']['model_id']}@{meta['init']['revision']}" if meta.get("init") else "scratch",
        "still.threshold_meaning": "0.5 = teacher operating point",
    }
    report = {"run_id": meta["run_id"], "coremltools": ct.__version__, "torch": torch.__version__,
              "bn_folded": folded, "bn_fold_max_drift": drift, "target": a.target, "variants": {}}
    twin_runs = []
    for variant in [v.strip() for v in a.variants.split(",") if v.strip()]:
        t0 = time.monotonic()
        if variant.startswith("pal"):
            twin = palettize(copy.deepcopy(model), int(variant[3:]))
        elif variant == "int8":
            twin = int8_twin(model)
        elif variant == "fp16":
            twin = model
        else:
            raise SystemExit(f"unknown variant {variant}")
        src = model if variant == "int8" else twin  # int8 is applied on the Core ML side
        traced = torch.jit.trace(Deploy(src, st["mean"], st["std"]).eval(), torch.rand(1, 3, size, size))
        ml = ct.convert(
            traced,
            inputs=[ct.ImageType(name="image", shape=(1, 3, size, size), scale=1 / 255, bias=[0, 0, 0],
                                 color_layout=ct.colorlayout.RGB)],
            outputs=[ct.TensorType(name=n) for n in (*HEADS, "score")],
            convert_to="mlprogram", minimum_deployment_target=getattr(ct.target, a.target),
            compute_precision=ct.precision.FLOAT16)
        if variant == "int8":
            ml = linear_quantize_weights(ml, OptimizationConfig(global_config=OpLinearQuantizerConfig(
                mode="linear_symmetric", dtype="int8", granularity="per_channel", weight_threshold=2048)))
        ml.short_description = ("Still on-device media student: explicit and suggestive scores; "
                                "score = max, block at >= 0.5. Not for any other use.")
        ml.author = "Still contributors"
        ml.license = ("Weights distilled from Apache-2.0 teachers (Falconsai/nsfw_image_detection, "
                      "AdamCodd/vit-base-nsfw-detector) on Open Images V7 train (CC BY); see NOTICE")
        ml.version = meta["run_id"]
        ml.user_defined_metadata.update({**provenance, "still.variant": variant})
        path = out_dir / f"Student-{variant}.mlpackage"
        ml.save(str(path))
        ops: dict[str, int] = {}
        for op in ml._mil_program.functions["main"].operations:
            ops[op.op_type] = ops.get(op.op_type, 0) + 1
        weights = next(path.rglob("weight.bin"), None)
        report["variants"][variant] = {
            "mlpackage_bytes": dir_size(path), "weight_bin_bytes": weights.stat().st_size if weights else 0,
            "ops": dict(sorted(ops.items(), key=lambda kv: -kv[1])), "seconds": round(time.monotonic() - t0, 1)}
        print(f"{variant}: {dir_size(path) / 1e6:.2f} MB ({path.name})", file=sys.stderr)
        twin_runs.append((variant, twin))
    write_json(out_dir / "export.json", report)

    if a.twin_manifest:
        from score_student import score_manifest, scorer

        out = a.twin_out or str(run_dir / "twin-valtest.jsonl")
        for variant, twin in twin_runs:
            score_manifest(scorer(twin.eval(), meta, torch.device("cpu")), f"student-{meta['run_id']}-{variant}",
                           a.twin_manifest, a.twin_images, out, 512, 32)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
