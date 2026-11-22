"""
Teacher soft labels: score images with the live ensemble's own code path and
cache the result by the SHA-256 of the image bytes.

    python student/teacher.py --split /data/student/runs/RUN/split.csv \
        --images /data/openimages/feed --cache /data/student/teacher \
        [--spec falconsai@0.5,head-adamcodd@0.2] [--device cpu]

Code path, as in classifier/app.py and service.py: frames.extract decodes
the bytes (EXIF rotation, 1024 px cap), scorers.load builds each backbone,
ensemble.members_from_spec reads the committed heads (/app/heads), and
ensemble.combine produces the calibrated score. No pixels, paths or URLs
are written; only hashes and scores.

The teacher is identified by a hash of its spec, the Hugging Face model
revisions (/models/pins.json), the SHA-256 of each weight file and head,
and the classifier code. Its records go to CACHE/<teacher_id>.jsonl, its
description to CACHE/<teacher_id>.json. Re-running skips cached images, so
an interrupted run resumes and later runs reuse earlier labels.
"""

from __future__ import annotations

import argparse
import csv
import json
import signal
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import DEFAULT_SPEC, check_device, read_jsonl, sha256_bytes, sha256_file, write_json  # noqa: E402

CLASSIFIER = Path(os.environ.get("CLASSIFIER_DIR", "/app"))
MODELS_DIR = Path(os.environ.get("MODELS_DIR", "/models"))
HEADS_DIR = Path(os.environ.get("HEADS_DIR", str(CLASSIFIER / "heads")))
# Backbone key (scorers.load) -> Hugging Face model id. Only the Apache-2.0
# teachers the licence review clears for the app (section 4); CLIP, Freepik
# and NudeNet are deliberately absent.
TEACHERS = {
    "falconsai": "Falconsai/nsfw_image_detection",
    "adamcodd": "AdamCodd/vit-base-nsfw-detector",
    "adamcodd224": "AdamCodd/vit-base-nsfw-detector",
}


def describe(spec: str, members, need_emb: set[str]) -> dict:
    import torch

    pins = json.loads((MODELS_DIR / "pins.json").read_text())
    models = {}
    for bb in sorted({m.backbone for m in members}):
        if bb not in TEACHERS:
            raise SystemExit(f"{bb}: not a cleared teacher for the student ({sorted(TEACHERS)})")
        model_id = TEACHERS[bb]
        d = MODELS_DIR / model_id.replace("/", "__")
        models[bb] = {"model_id": model_id, "revision": pins[model_id], "features": bb in need_emb,
                      "weights_sha256": {p.name: sha256_file(p) for p in sorted(d.glob("*.safetensors"))}}
    heads = {m.name: sha256_file(HEADS_DIR / f"{m.backbone}.json") for m in members if m.name.startswith("head-")}
    code = {f: sha256_file(CLASSIFIER / f) for f in ("ensemble.py", "scorers.py", "frames.py")}
    desc = {"spec": spec, "models": models, "heads_sha256": heads, "code_sha256": code,
            "torch": torch.__version__, "preprocessing": "frames.extract(image/jpeg); scorers HF processor"}
    # The id covers what decides the scores; this script's own hash is recorded
    # but left out, so editing its bookkeeping keeps earlier labels valid.
    desc["teacher_id"] = sha256_bytes(json.dumps(desc, sort_keys=True).encode())[:16]
    desc["recorded_by_sha256"] = sha256_file(__file__)
    return desc


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--split", required=True, help="split.csv from split.py (or any manifest with an id column)")
    ap.add_argument("--images", required=True)
    ap.add_argument("--cache", required=True)
    ap.add_argument("--spec", default=DEFAULT_SPEC)
    ap.add_argument("--device", default="cpu")
    a = ap.parse_args()
    # SIGTERM (the GPU guard yielding to the live classifier): finish the image being labelled,
    # flush its line, exit 75. Installed first, so a stop during model loading is prompt too. The
    # cache skips labelled images, so the next start resumes.
    stop = {"requested": False}
    signal.signal(signal.SIGTERM, lambda *_: stop.update(requested=True))
    check_device(a.device)
    sys.path.insert(0, str(CLASSIFIER))
    import torch

    import scorers
    from ensemble import combine, members_from_spec
    from frames import extract

    torch.set_num_threads(int(os.environ.get("TORCH_THREADS", "4")))
    device = torch.device(a.device)
    members, need_emb = members_from_spec(a.spec, HEADS_DIR)
    desc = describe(a.spec, members, need_emb)
    os.makedirs(a.cache, exist_ok=True)
    meta_path = Path(a.cache) / f"{desc['teacher_id']}.json"
    if not meta_path.exists():
        write_json(meta_path, desc)
    cache_path = Path(a.cache) / f"{desc['teacher_id']}.jsonl"
    done = set()
    if cache_path.exists():
        done = {r["sha256"] for r in read_jsonl(cache_path)}
        with open(cache_path, "rb+") as f:  # start on a fresh line after a torn write
            f.seek(0, 2)
            if f.tell():
                f.seek(-1, 2)
                if f.read(1) != b"\n":
                    f.write(b"\n")

    rows = list(csv.DictReader(open(a.split, encoding="utf-8")))
    # Cap GPU memory before any model is loaded onto it: loading is the largest allocation.
    if a.device.startswith("cuda") and os.environ.get("EVAL_GPU_MEM_MIB"):
        dev = torch.device(a.device)
        index = dev.index if dev.index is not None else torch.cuda.current_device()
        torch.cuda.set_per_process_memory_fraction(
            min(1.0, int(os.environ["EVAL_GPU_MEM_MIB"]) * 2**20 / torch.cuda.get_device_properties(index).total_memory), index)
    # Each backbone's own score for the current image, recorded alongside the
    # members (one forward pass serves both).
    seen: dict[str, dict] = {}
    backbones = {}
    for m in members:
        if m.backbone not in backbones:
            run = scorers.load(m.backbone + ("-feat" if m.backbone in need_emb else ""), device)

            def recorded(images, _run=run, _bb=m.backbone):
                out = _run(images)
                seen[_bb] = {"score": max(r["score"] for r in out)}
                return out

            backbones[m.backbone] = recorded

    if stop["requested"]:
        print("yielded: 0 labelled this run, cache flushed", file=sys.stderr)
        return 75
    started, n, skipped, bad = time.monotonic(), 0, 0, 0
    with open(cache_path, "a", encoding="utf-8") as out:
        for r in rows:
            if stop["requested"]:
                print(f"yielded: {n} labelled this run, cache flushed", file=sys.stderr)
                return 75
            path = Path(a.images) / (r.get("file") or f"{r['id']}.jpg")
            if not path.exists():
                bad += 1
                continue
            body = path.read_bytes()
            h = sha256_bytes(body)
            if h in done:
                skipped += 1
                continue
            frames = extract(body, "image/jpeg")
            if not frames.images:
                bad += 1
                continue
            seen.clear()
            res = combine(members, backbones, frames.images, is_image=True)
            out.write(json.dumps({"sha256": h, "score": res["score"], "scores": res["scores"],
                                  "backbones": {k: round(v["score"], 5) for k, v in seen.items()},
                                  "categories": res["categories"]}) + "\n")
            out.flush()
            done.add(h)
            n += 1
            if n % 50 == 0:
                print(f"  {n} labelled ({(time.monotonic() - started) / n:.2f} s/img)", file=sys.stderr)
    dt = time.monotonic() - started
    print(f"teacher {desc['teacher_id']}: {n} labelled, {skipped} cached, {bad} missing or undecodable, "
          f"{dt:.1f}s ({dt / max(n, 1):.2f} s/img, {a.device}, {torch.get_num_threads()} threads)", file=sys.stderr)
    print(cache_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
