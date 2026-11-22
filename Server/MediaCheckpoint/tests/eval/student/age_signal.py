#!/usr/bin/env python3
"""Evaluate an age signal that can only *lower* the child screen's exclusion, where it and the pinned
screen (c) both agree the subject is an adult (docs/ON-DEVICE-MODEL.md, approved for evaluation on
18 November 2026). Evaluation only: nothing here touches training data.

    age_signal.py fetch DATA                     # host, stdlib: pinned downloads, DATA/models/age/pins.json
    age_signal.py fairface-embed --device cuda   # eval-age image, GPU: CLIP-L/14 embeddings of FairFace crops
    age_signal.py fit-b                          # eval-age image: candidate B's head (adult = age >= 20)
    age_signal.py score --device cuda            # eval-age image, GPU: faces and P(adult) on the child split
    age_signal.py evaluate                       # combined screen: t_a on calibration, validation report

Candidates: A = dima806/fairface_age_image_detection (Apache-2.0); B = a linear head on CLIP-L/14
embeddings fitted on FairFace (CC BY 4.0). Faces: YuNet (MIT), confidence >= 0.9. An image the screen
excludes is let back only if at least one face is found and every face has P(age >= 20) >= t_a; FairFace's
10-19 bin counts as minor. Anything else keeps the exclusion (fail closed). Counts and rates only.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import sys
import urllib.request
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

PINS = {
    "a": {"repo": "https://huggingface.co/dima806/fairface_age_image_detection/resolve/4e02ab8057ea7fd74b1670940995c5dfda3e6ec0/",
          "files": ["config.json", "preprocessor_config.json", "model.safetensors"], "dir": "models/age/dima806",
          "licence": "Apache-2.0 (model card); base google/vit-base-patch16-224-in21k Apache-2.0; data FairFace CC BY 4.0"},
    "yunet": {"repo": "https://media.githubusercontent.com/media/opencv/opencv_zoo/f12e12798e8314f7c074a6656816c048dcc95b7a/models/face_detection_yunet/",
              "files": ["face_detection_yunet_2023mar.onnx"], "dir": "models/age/yunet",
              "licence": "MIT (opencv_zoo models/face_detection_yunet/LICENSE)"},
    "fairface": {"repo": "https://huggingface.co/datasets/HuggingFaceM4/FairFace/resolve/54d573cdb8b5af490ba8da9da2799628f6e5c496/0.25/",
                 "files": ["train-00000-of-00002-d405faba4f4b9b85.parquet", "train-00001-of-00002-dd3cb68164727418.parquet",
                           "validation-00000-of-00001-951dbd63c8724ee1.parquet"], "dir": "fairface",
                 "licence": "CC BY 4.0 (dataset card)"},
}
FACE_MIN = 0.9
PAD = 0.25
ADULT_FROM_BIN = 3          # FairFace bins: 0-2, 3-9, 10-19 are minors; 20-29 and up are adults
CAL, VAL = 0.995, 0.99
LETBACK_MIN = 0.20          # share of people images (c) excludes that must be let back
GROUPS = ("child", "people", "people_context", "swimwear", "underwear", "no_people")
DATA = Path(os.environ.get("AGE_DATA", "/data"))
OUT = DATA / "student" / "age-signal"


def _sha(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def cmd_fetch(a) -> dict:
    root = Path(a.data)
    pins = {}
    for key, spec in PINS.items():
        d = root / spec["dir"]
        d.mkdir(parents=True, exist_ok=True)
        files = {}
        for name in spec["files"]:
            dest = d / name
            if not dest.exists():
                req = urllib.request.Request(spec["repo"] + name, headers={"User-Agent": "still-age-eval/1.0"})
                with urllib.request.urlopen(req, timeout=120) as r, open(str(dest) + ".tmp", "wb") as f:
                    while chunk := r.read(1 << 20):
                        f.write(chunk)
                os.replace(str(dest) + ".tmp", dest)
            files[name] = _sha(dest)
        pins[key] = {"source": spec["repo"], "licence": spec["licence"], "sha256": files}
    (root / "models" / "age").mkdir(parents=True, exist_ok=True)
    (root / "models" / "age" / "pins.json").write_text(json.dumps(pins, indent=1))
    return {k: len(v["sha256"]) for k, v in pins.items()}


def _verify_pins() -> dict:
    pins = json.loads((Path("/models") / "age" / "pins.json").read_text())
    for key, spec in PINS.items():
        base = DATA / spec["dir"] if key == "fairface" else Path("/models") / spec["dir"].removeprefix("models/")
        for name, sha in pins[key]["sha256"].items():
            if _sha(base / name) != sha:
                raise SystemExit(f"refusing: {key}/{name} doesn't match its pinned hash")
    return pins


def _parquet_rows(split: str):
    import pyarrow.parquet as pq

    for name in PINS["fairface"]["files"]:
        if name.startswith(split):
            t = pq.read_table(DATA / "fairface" / name)
            for row in t.to_pylist():
                yield row


def cmd_fairface_embed(a) -> dict:
    import io

    import numpy as np
    from PIL import Image

    from child_calibrate import child_embedder

    _verify_pins()
    embed, described = child_embedder(a.device)
    out, counts = {}, {}
    for split in ("train", "validation"):
        vecs, ages, batch = [], [], []
        for row in _parquet_rows(split):
            img = row["image"]
            batch.append((Image.open(io.BytesIO(img["bytes"])).convert("RGB"), int(row["age"])))
            if len(batch) == 64:
                vecs.append(embed([b[0] for b in batch]).numpy())
                ages += [b[1] for b in batch]
                batch = []
        if batch:
            vecs.append(embed([b[0] for b in batch]).numpy())
            ages += [b[1] for b in batch]
        out[f"{split}_emb"] = np.concatenate(vecs).astype(np.float16)
        out[f"{split}_age"] = np.array(ages, dtype=np.int8)
        counts[split] = len(ages)
    OUT.mkdir(parents=True, exist_ok=True)
    np.savez(OUT / "fairface-clip.npz", embedding=np.array(described), **out)
    return counts


def cmd_fit_b(a) -> dict:
    import numpy as np
    import torch

    from child_calibrate import fit_probe

    z = np.load(OUT / "fairface-clip.npz")
    x = torch.from_numpy(z["train_emb"].astype("float32"))
    y = torch.tensor((z["train_age"] >= ADULT_FROM_BIN).astype("float32"))
    w, b = fit_probe(x, y)
    xv = torch.from_numpy(z["validation_emb"].astype("float32"))
    yv = z["validation_age"] >= ADULT_FROM_BIN
    pred = ((xv @ w + b) > 0).numpy()
    minors = ~yv
    head = {"weights": [round(float(v), 7) for v in w], "bias": round(float(b), 7), "embedding": str(z["embedding"]),
            "fairface_validation": {"n": int(len(yv)), "accuracy": round(float((pred == yv).mean()), 4),
                                    "minors_called_adult": round(float(pred[minors].mean()), 4)}}
    (OUT / "head-b.json").write_text(json.dumps(head))
    return head["fairface_validation"]


def _crops(detector, img):
    """Face crops (PIL) with PAD margin, for faces with confidence >= FACE_MIN."""
    import numpy as np

    arr = np.array(img)[:, :, ::-1].copy()
    h, w = arr.shape[:2]
    detector.setInputSize((w, h))
    _, faces = detector.detect(arr)
    crops = []
    for f in [] if faces is None else faces:
        if float(f[-1]) < FACE_MIN:
            continue
        x, y, fw, fh = (float(v) for v in f[:4])
        side = max(fw, fh) * (1 + 2 * PAD)
        cx, cy = x + fw / 2, y + fh / 2
        box = (max(0, int(cx - side / 2)), max(0, int(cy - side / 2)), min(w, int(cx + side / 2)), min(h, int(cy + side / 2)))
        if box[2] > box[0] and box[3] > box[1]:
            crops.append(img.crop(box))
    return crops


def cmd_score(a) -> dict:
    import cv2
    import numpy as np
    import torch
    from PIL import Image
    from transformers import AutoImageProcessor, AutoModelForImageClassification

    from child_calibrate import child_embedder

    _verify_pins()
    device = torch.device(a.device)
    detector = cv2.FaceDetectorYN.create(str(Path("/models/age/yunet/face_detection_yunet_2023mar.onnx")), "", (320, 320),
                                         FACE_MIN, 0.3, 5000)
    proc = AutoImageProcessor.from_pretrained("/models/age/dima806")
    model_a = AutoModelForImageClassification.from_pretrained("/models/age/dima806").eval().to(device)
    adult_a = [int(i) for i, lab in model_a.config.id2label.items() if not str(lab).startswith(("0-2", "3-9", "10-19"))]
    if len(adult_a) != len(model_a.config.id2label) - 3:
        raise SystemExit(f"refusing: unexpected age labels {model_a.config.id2label}")
    embed, _ = child_embedder(a.device)
    head = json.loads((OUT / "head-b.json").read_text())
    wb, bb = torch.tensor(head["weights"]), head["bias"]
    z = np.load(DATA / "student" / "child-screen" / "embeddings.npz")
    ids, groups = [str(v) for v in z["ids"]], [str(v) for v in z["groups"]]
    # Resumable: results are appended as they're made, so a guard yield (SIGTERM) loses at most one image.
    path_out = OUT / "faces.jsonl"
    done = set()
    if path_out.exists():
        for line in path_out.read_text().splitlines():
            try:
                done.add(json.loads(line)["id"])
            except (ValueError, KeyError):
                continue
    out_f = open(path_out, "a", encoding="utf-8")
    results = []
    for i, g in zip(ids, groups):
        if i in done:
            continue
        path = DATA / "openimages" / ("child-calib/raw" if g == "child" else "feed") / f"{i}.jpg"
        try:
            img = Image.open(path).convert("RGB")
        except Exception:  # noqa: BLE001
            results.append({"id": i, "faces": None})
            out_f.write(json.dumps(results[-1]) + "\n")
            out_f.flush()
            continue
        crops = _crops(detector, img)
        row = {"id": i, "faces": len(crops)}
        if crops:
            with torch.inference_mode():
                pa = model_a(**proc(images=crops, return_tensors="pt").to(device)).logits.float().softmax(-1)[:, adult_a].sum(-1)
            pb = torch.sigmoid(embed(crops) @ wb + bb)
            row.update(min_adult_a=round(float(pa.min()), 6), min_adult_b=round(float(pb.min()), 6))
        results.append(row)
        out_f.write(json.dumps(row) + "\n")
        out_f.flush()
    out_f.close()
    return {"images_now": len(results), "already": len(done), "with_faces_now": sum(bool(r["faces"]) for r in results)}


def wilson(k: int, n: int, z: float = 1.96) -> list[float]:
    if not n:
        return [0.0, 1.0]
    q = k / n
    c, h, d = q + z * z / (2 * n), z * math.sqrt(q * (1 - q) / n + z * z / (4 * n * n)), 1 + z * z / n
    return [round((c - h) / d, 4), round((c + h) / d, 4)]


def fit_t_a(child_cal: list[tuple[bool, float | None]]) -> float | None:
    """The most permissive t_a (lowest) at which the combined screen still excludes >= CAL of the
    calibration children. child_cal: (excluded by (c), min P(adult) over faces or None)."""
    n = len(child_cal)
    base = sum(ex for ex, _ in child_cal)
    allowed = base - math.ceil(CAL * n)          # children the let-back may release
    if allowed < 0:
        return None
    letable = sorted((p for ex, p in child_cal if ex and p is not None), reverse=True)
    # Releasing every child with p >= t_a: keep the count released <= allowed, strictly above the next.
    if len(letable) <= allowed:
        return 0.0
    return math.nextafter(letable[allowed], math.inf)


def combined(rows, key: str, t_c: float, t_a: float | None):
    """Per image: excluded under the combined screen."""
    out = []
    for r in rows:
        ex = r["logit"] >= t_c
        p = r.get(key)
        if ex and t_a is not None and r.get("faces") and p is not None and p >= t_a:
            ex = False
        out.append((r, ex))
    return out


def cmd_evaluate(a) -> dict:
    import numpy as np

    import xcapture_guard as guard

    screen = guard.require_pinned_screen()
    z = np.load(DATA / "student" / "child-screen" / "embeddings.npz")
    w = np.array(screen["weights"], dtype=np.float32)
    logits = z["emb"].astype(np.float32) @ w + screen["bias"]
    faces = {}
    for line in open(OUT / "faces.jsonl", encoding="utf-8"):
        try:
            r = json.loads(line)
            faces[r["id"]] = r
        except (ValueError, KeyError):
            continue  # a line torn by a stop; that image is rescored on the next run
    missing = sum(str(i) not in faces for i in z["ids"])
    if missing:
        raise SystemExit(f"refusing: {missing} images have no face result yet (run score to completion)")
    rows = [{"id": str(i), "group": str(g), "half": str(h), "logit": float(lg), **faces.get(str(i), {"faces": None})}
            for i, g, h, lg in zip(z["ids"], z["groups"], z["halves"], logits)]
    report = {"face_coverage": {}, "candidates": {}}
    for g in GROUPS:
        sel = [r for r in rows if r["group"] == g]
        report["face_coverage"][g] = round(sum(bool(r.get("faces")) for r in sel) / max(1, len(sel)), 4)
    for cand, key in (("A", "min_adult_a"), ("B", "min_adult_b")):
        report["candidates"][cand] = {}
        for mode, t_c in (("normal", screen["threshold_logit"]), ("strict", screen["strict_threshold_logit"])):
            cal = [(r["logit"] >= t_c, r.get(key) if r.get("faces") else None)
                   for r in rows if r["group"] == "child" and r["half"] == "calibration"]
            t_a = fit_t_a(cal)
            res = {"t_a": t_a, "validation": {}}
            for g in GROUPS:
                sel = [r for r in rows if r["group"] == g and r["half"] == "validation"]
                c_only = sum(r["logit"] >= t_c for r in sel)
                comb = sum(ex for _, ex in combined(sel, key, t_c, t_a))
                res["validation"][g] = {"n": len(sel), "excluded_c": c_only, "excluded_combined": comb,
                                        "rate_combined": round(comb / max(1, len(sel)), 4), "ci95": wilson(comb, len(sel))}
            cal_sel = [r for r in rows if r["group"] == "child" and r["half"] == "calibration"]
            res["calibration_child_combined"] = round(sum(ex for _, ex in combined(cal_sel, key, t_c, t_a)) / len(cal_sel), 4)
            people = res["validation"]["people"]
            letback = (people["excluded_c"] - people["excluded_combined"]) / max(1, people["excluded_c"])
            res["people_letback_share"] = round(letback, 4)
            child = res["validation"]["child"]
            res["meets_child_bar"] = child["rate_combined"] >= VAL and res["calibration_child_combined"] >= CAL
            res["adopt"] = bool(res["meets_child_bar"] and letback >= LETBACK_MIN)
            report["candidates"][cand][mode] = res
    (OUT / "report.json").write_text(json.dumps(report, indent=1))
    return report


def additive_excluded(r: dict, key: str, t_c: float, t_m: float) -> bool:
    """The additive design: excluded if the looser (c) excludes, or no face is found, or any face's
    P(minor) = 1 - P(adult) exceeds t_m. Fail closed: no face result means excluded."""
    if r["logit"] >= t_c or not r.get("faces") or r.get(key) is None:
        return True
    return (1 - r[key]) > t_m


def best_operating_point(rows: list[dict], key: str, t_cs: list[float], t_ms: list[float], ref_c: float):
    """(t_c, t_m, letback) maximising the let-back of people (relative to (c) at ref_c) subject to
    >= CAL child exclusion on these rows."""
    children = [r for r in rows if r["group"] == "child"]
    people = [r for r in rows if r["group"] == "people" and r["logit"] >= ref_c]
    best = None
    for t_c in t_cs:
        for t_m in t_ms:
            if sum(additive_excluded(r, key, t_c, t_m) for r in children) < CAL * len(children):
                continue
            lb = sum(not additive_excluded(r, key, t_c, t_m) for r in people) / max(1, len(people))
            if best is None or lb > best[2]:
                best = (t_c, t_m, lb)
    return best


def cmd_additive_check(a) -> dict:
    """Feasibility of the additive design, on the CALIBRATION HALF ONLY (validation isn't read).
    The operating point is chosen on 4 of 5 hash folds and measured on the fifth; the report is the
    out-of-fold child exclusion and let-back of people, with Wilson intervals."""
    import numpy as np

    import xcapture_guard as guard
    from child_calibrate import PROBE_FOLDS, fold

    screen = guard.require_pinned_screen()
    z = np.load(DATA / "student" / "child-screen" / "embeddings.npz")
    logits = z["emb"].astype(np.float32) @ np.array(screen["weights"], dtype=np.float32) + screen["bias"]
    faces = {}
    for line in open(OUT / "faces.jsonl", encoding="utf-8"):
        try:
            r = json.loads(line)
            faces[r["id"]] = r
        except (ValueError, KeyError):
            continue
    rows = [{"id": str(i), "group": str(g), "logit": float(lg), **faces.get(str(i), {"faces": None})}
            for i, g, h, lg in zip(z["ids"], z["groups"], z["halves"], logits) if str(h) == "calibration"]
    ref_c = screen["threshold_logit"]
    t_cs = sorted(set(float(v) for v in np.quantile([r["logit"] for r in rows], np.linspace(0.05, 1.0, 40))))
    t_ms = [round(x, 3) for x in np.linspace(0.02, 0.98, 49)]
    out = {"calibration_images": len(rows), "candidates": {}}
    for cand, key in (("A", "min_adult_a"), ("B", "min_adult_b")):
        k_child = n_child = k_lb = n_people = 0
        for f in range(PROBE_FOLDS):
            train = [r for r in rows if fold(r["id"]) != f]
            test = [r for r in rows if fold(r["id"]) == f]
            op = best_operating_point(train, key, t_cs, t_ms, ref_c)
            if op is None:
                continue
            t_c, t_m, _ = op
            ch = [r for r in test if r["group"] == "child"]
            pe = [r for r in test if r["group"] == "people" and r["logit"] >= ref_c]
            k_child += sum(additive_excluded(r, key, t_c, t_m) for r in ch)
            n_child += len(ch)
            k_lb += sum(not additive_excluded(r, key, t_c, t_m) for r in pe)
            n_people += len(pe)
        full = best_operating_point(rows, key, t_cs, t_ms, ref_c)
        out["candidates"][cand] = {
            "out_of_fold_child_exclusion": round(k_child / max(1, n_child), 4), "child_ci95": wilson(k_child, n_child),
            "out_of_fold_people_letback": round(k_lb / max(1, n_people), 4), "letback_ci95": wilson(k_lb, n_people),
            "in_sample_best": None if full is None else {"t_c": round(full[0], 4), "t_m": full[1], "letback": round(full[2], 4)},
            "feasible": k_lb / max(1, n_people) >= LETBACK_MIN and k_child / max(1, n_child) >= CAL}
    (OUT / "additive-check.json").write_text(json.dumps(out, indent=1))
    return out


def main() -> int:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    f = sub.add_parser("fetch")
    f.add_argument("data")
    e = sub.add_parser("fairface-embed")
    e.add_argument("--device", default="cuda")
    sub.add_parser("fit-b")
    s = sub.add_parser("score")
    s.add_argument("--device", default="cuda")
    sub.add_parser("evaluate")
    sub.add_parser("additive-check")
    a = ap.parse_args()
    fn = {"fetch": cmd_fetch, "fairface-embed": cmd_fairface_embed, "fit-b": cmd_fit_b, "score": cmd_score,
          "evaluate": cmd_evaluate, "additive-check": cmd_additive_check}[a.cmd]
    print(json.dumps(fn(a)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
