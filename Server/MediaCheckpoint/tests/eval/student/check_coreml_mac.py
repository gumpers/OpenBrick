"""
macOS only: run an exported .mlpackage through Core ML and compare it with
its PyTorch twin's scores (export_coreml.py --twin-*). This is the step that
cannot run on Linux.

    pip install coremltools==9.0 pillow==11.0.0 numpy==2.1.3   # in a venv on the Mac
    python3 check_coreml_mac.py --model Student-pal6.mlpackage --twin twin-valtest.jsonl \
        --name student-RUN-pal6 --manifest manifest-valtest.csv --images feed/ [--limit 300] \
        [--units cpu_and_ne]

Images are opened as tests/eval/score.py does (first frame, RGB, longest side
<= 512) and squashed to the model's input size with PIL bilinear, which is
what the twin's torchvision Resize does to a PIL image. Prints the largest
and 99th-percentile score difference and the decision agreement at 0.5.
Gate (docs/ON-DEVICE-MODEL.md): p99 |diff| <= 0.02 and agreement >= 99%.
Mac timings are printed for orientation only; they are not iPhone numbers.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import platform
import sys
import time

from PIL import Image, ImageFile

ImageFile.LOAD_TRUNCATED_IMAGES = True


def main() -> int:
    if platform.system() != "Darwin":
        raise SystemExit("Core ML prediction needs macOS (coremltools has no Linux runtime)")
    import coremltools as ct
    import numpy as np

    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--twin", required=True)
    ap.add_argument("--name", required=True, help="model name of the twin rows, e.g. student-RUN-pal6")
    ap.add_argument("--manifest", required=True)
    ap.add_argument("--images", required=True)
    ap.add_argument("--limit", type=int, default=300)
    ap.add_argument("--units", default="cpu_and_ne", choices=["cpu_only", "cpu_and_gpu", "cpu_and_ne", "all"])
    a = ap.parse_args()
    units = {"cpu_only": ct.ComputeUnit.CPU_ONLY, "cpu_and_gpu": ct.ComputeUnit.CPU_AND_GPU,
             "cpu_and_ne": ct.ComputeUnit.CPU_AND_NE, "all": ct.ComputeUnit.ALL}[a.units]
    model = ct.models.MLModel(a.model, compute_units=units)
    shape = model.get_spec().description.input[0].type.imageType
    size = (shape.width, shape.height)
    twin = {}
    for line in open(a.twin, encoding="utf-8"):
        r = json.loads(line)
        if r["model"] == a.name:
            twin[r["id"]] = r["score"]
    rows = [r for r in csv.DictReader(open(a.manifest, encoding="utf-8")) if r["id"] in twin][:a.limit]
    if not rows:
        raise SystemExit(f"no twin rows named {a.name}")
    diffs, agree, times = [], 0, []
    for r in rows:
        img = Image.open(os.path.join(a.images, r.get("file") or f"{r['id']}.jpg"))
        img.seek(0)
        img = img.convert("RGB")
        img.thumbnail((512, 512))
        img = img.resize(size, Image.BILINEAR)
        t0 = time.perf_counter()
        out = model.predict({"image": img})
        times.append(time.perf_counter() - t0)
        s = float(np.asarray(out["score"]).reshape(-1)[0])
        diffs.append(abs(s - twin[r["id"]]))
        agree += (s >= 0.5) == (twin[r["id"]] >= 0.5)
    d = sorted(diffs)
    t = sorted(times[5:] or times)
    res = {"n": len(rows), "max_abs_diff": round(d[-1], 5), "p99_abs_diff": round(d[int(0.99 * (len(d) - 1))], 5),
           "agreement_at_0.5": round(agree / len(rows), 4), "units": a.units,
           "mac_predict_ms_p50": round(1000 * t[len(t) // 2], 2), "mac": platform.machine(),
           "gate": "PASS" if d[int(0.99 * (len(d) - 1))] <= 0.02 and agree / len(rows) >= 0.99 else "FAIL"}
    print(json.dumps(res, indent=1))
    return 0 if res["gate"] == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
