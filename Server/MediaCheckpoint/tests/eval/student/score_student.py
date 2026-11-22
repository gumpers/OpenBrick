"""
Score a manifest with a trained student, in tests/eval/score.py's format so
report.py and compare.py read it unchanged.

    python student/score_student.py --run /data/student/runs/RUN \
        --manifest /data/openimages/manifest-valtest.csv --images /data/openimages/feed \
        --out /data/student/runs/RUN/valtest.jsonl [--name student-RUN] [--device cpu] [--variants int8]

One JSON line per image: {"model", "id", "tag", "score", "heads":
{"explicit", "suggestive"}}. `score` is max(heads), already on the device
threshold's scale. Images are opened and pre-scaled exactly as score.py
does (`--pre`, default 512). Scores only, never pixels. Timings are for this
Linux CPU and say nothing about an iPhone.

With --variants, it scores each variant's PyTorch twin instead of the checkpoint (calibrate.py's
twins: the exported compressed weights), as `student-RUN-<variant>`, like twin-valtest.jsonl.
--manifest-sha256 refuses a manifest that isn't the frozen one, and --complete exits 3 unless every
manifest row ends up with a score for every model scored (unreadable images are otherwise skipped).
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import HEADS, check_device, eval_transform, load_student  # noqa: E402

import torch  # noqa: E402
from score import _open  # noqa: E402  (tests/eval/score.py, same image handling)


def scorer(model, meta: dict, device):
    st = meta["student"]
    tf = eval_transform(st["size"], st["mean"], st["std"])

    @torch.inference_mode()
    def run(images) -> list[dict]:
        p = torch.sigmoid(model(torch.stack([tf(im) for im in images]).to(device))).cpu()
        return [{"score": round(float(r.max()), 5), "heads": {h: round(float(v), 5) for h, v in zip(HEADS, r)}}
                for r in p]

    return run


def score_manifest(run, name: str, manifest: str, images: str, out_path: str, pre: int, batch: int) -> int:
    rows = list(csv.DictReader(open(manifest, encoding="utf-8")))
    done = set()
    if os.path.exists(out_path):
        prior = (json.loads(line) for line in open(out_path, encoding="utf-8"))
        done = {r["id"] for r in prior if r["model"] == name}
    todo = [r for r in rows if r["id"] not in done]
    started, n = time.monotonic(), 0
    with open(out_path, "a", encoding="utf-8") as out:
        for i in range(0, len(todo), batch):
            imgs, keep = [], []
            for r in todo[i:i + batch]:
                try:
                    imgs.append(_open(os.path.join(images, r.get("file") or f"{r['id']}.jpg"), pre))
                    keep.append(r)
                except Exception as e:  # noqa: BLE001
                    print(f"skip {r['id']}: {type(e).__name__}", file=sys.stderr)
            for r, res in zip(keep, run(imgs) if imgs else []):
                out.write(json.dumps({"model": name, "id": r["id"], "tag": "", **res}) + "\n")
            n += len(keep)
    dt = time.monotonic() - started
    print(f"{name}: {n} images in {dt:.1f}s ({1000 * dt / max(n, 1):.1f} ms/img on this CPU, batch {batch})",
          file=sys.stderr)
    return n


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--run", required=True)
    ap.add_argument("--manifest", required=True)
    ap.add_argument("--images", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--name")
    ap.add_argument("--device", default="cpu")
    ap.add_argument("--pre", type=int, default=512)
    ap.add_argument("--batch", type=int, default=32)
    ap.add_argument("--variants", help="comma-separated twins to score instead of the checkpoint, e.g. int8 (CPU)")
    ap.add_argument("--manifest-sha256", help="refuse unless the manifest has this sha256 (a frozen test set)")
    ap.add_argument("--complete", action="store_true", help="exit 3 unless every manifest row has a score")
    a = ap.parse_args()
    if a.manifest_sha256:
        from common import sha256_file

        if sha256_file(a.manifest) != a.manifest_sha256:
            raise SystemExit(f"refusing: {a.manifest} is not the manifest with sha256 {a.manifest_sha256}")
    names = scored(a)
    if a.complete:
        ids = {r["id"] for r in csv.DictReader(open(a.manifest, encoding="utf-8"))}
        have: dict[str, set] = {n: set() for n in names}
        for line in open(a.out, encoding="utf-8"):
            r = json.loads(line)
            if r["model"] in have:
                have[r["model"]].add(r["id"])
        missing = {n: len(ids - got) for n, got in have.items() if ids - got}
        print(json.dumps({"manifest_rows": len(ids), "missing": missing}), file=sys.stderr)
        if missing:
            return 3
    return 0


def scored(a) -> list[str]:
    """Score the manifest and return the model names written."""
    if a.variants:
        # The twins are named, scored on CPU, pre-scaled to 512 and batched by score_twins itself.
        if a.name or a.device != "cpu" or a.pre != 512 or a.batch != 32:
            raise SystemExit("--variants takes none of --name, --device, --pre or --batch")
        from pathlib import Path

        from calibrate import score_twins

        variants = [v.strip() for v in a.variants.split(",") if v.strip()]
        score_twins(Path(a.run), variants, a.manifest, a.images, a.out)
        rid = json.loads((Path(a.run) / "run.json").read_text())["run_id"]
        return [f"student-{rid}-{v}" for v in variants]
    check_device(a.device)
    torch.set_num_threads(int(os.environ.get("TORCH_THREADS", "4")))
    device = torch.device(a.device)
    model, meta = load_student(a.run, a.device)
    name = a.name or f"student-{meta['run_id']}"
    score_manifest(scorer(model, meta, device), name, a.manifest, a.images, a.out, a.pre, a.batch)
    return [name]


if __name__ == "__main__":
    raise SystemExit(main())
