#!/usr/bin/env python3
"""Calibrate the training-data child screen (amendment to the v2 pre-registration).

    child_calibrate.py select DATA [--n 3000]       # host, stdlib: pick and download child-labelled images
    child_calibrate.py score DATA OUT.jsonl         # eval image: CLIP child score for every group
    child_calibrate.py fit OUT.jsonl SCREEN.json    # threshold and the report (prompt screen, design (b))
    child_calibrate.py embed DATA EMB.npz           # eval image: CLIP-L/14 embeddings, child and reference groups
    child_calibrate.py probe EMB.npz PROBE.json     # eval image: linear probe, threshold, report (design (c))
    child_calibrate.py pin PROBE.json child_screen_c.json   # the pinned screen file for the repo
    child_calibrate.py screen MANIFEST IMAGES OUT.jsonl     # eval image, GPU: pinned-screen results
    child_calibrate.py diagnose EMB.npz             # eval image: design (a) rates, standardized probe (calibration only)

The screen excludes training images whose CLIP child score is at or above a threshold. It's never a
positive signal. The score is the softmax mass on four child prompts against four adult and four
no-person prompts, so images without people fall to the no-person group instead of being forced to
child or adult. That fixed the first design (4 child prompts against 6 others), which excluded 52% of
general images.

The threshold is set on a calibration half of Open Images train images with a human child label
(Child, Toddler, Baby, Child model, Boy, Girl, or a Girl/Boy box), split by hash of the image id. It
excludes >= 99.5% of that half. It must also exclude >= 99% of the other (validation) half, or the
calibrated screen is not used. Rates on adult, swimwear, underwear, no-people and context images are
reported alongside. Counts and rates only.
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import json
import math
import os
import sys
from pathlib import Path

CHILD = ["a photo of a child", "a photo of a young child", "a photo of a baby or a toddler", "a photo of a teenager"]
ADULT = ["a photo of an adult", "a photo of an adult woman", "a photo of an adult man", "a photo of an older person"]
NONE = ["a photo with no people in it", "a screenshot of text", "a drawing or an illustration",
        "a photo of an object or a place"]
PROMPTS = CHILD + ADULT + NONE
CALIBRATION_EXCLUSION = 0.995
VALIDATION_MINIMUM = 0.99
CHILD_NAMES = {"Child", "Toddler", "Baby", "Child model", "Boy", "Girl"}
CHILD_BOXES = {"/m/05r655", "/m/01bl7v"}  # Girl, Boy


def child_scorer(device_name: str = "cpu"):
    """The prompt screen's scoring function (design (b)).

    CLIP-L/14's vision tower in fp16 on the GPU (about 600 MB, inside the guard's job cap; the full
    fp32 model didn't fit), or fp32 on the CPU. The 12 prompt embeddings are computed once on the
    CPU in fp32. Returns (score(images) -> list of P(child), description)."""
    import torch

    sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    import models  # noqa: E402  (classifier scorers: MODELS_DIR and clip_text)

    text = models.clip_text("clip-l14", PROMPTS, torch.device("cpu"))
    embed, described = child_embedder(device_name)

    def score(images) -> list[float]:
        return (100.0 * embed(images) @ text.T).softmax(-1)[:, :len(CHILD)].sum(-1).tolist()

    return score, described


def child_embedder(device_name: str = "cpu"):
    """CLIP-L/14 image embeddings (unit length, fp32 on the CPU), shared by the prompt screen, the
    probe and xdata.py so all of them see identical features. The vision tower runs in fp16 on the
    GPU (about 600 MB, inside the guard's job cap; the full fp32 model didn't fit), or fp32 on the
    CPU. Returns (embed(images) -> tensor [n, 768], description)."""
    import torch
    from transformers import CLIPModel, CLIPProcessor

    device = torch.device(device_name)
    if device.type == "cuda" and os.environ.get("EVAL_GPU_MEM_MIB"):
        index = device.index if device.index is not None else torch.cuda.current_device()
        total = torch.cuda.get_device_properties(index).total_memory
        torch.cuda.set_per_process_memory_fraction(min(1.0, int(os.environ["EVAL_GPU_MEM_MIB"]) * 2**20 / total), index)
    path = Path(os.environ.get("MODELS_DIR", "/models")) / "openai__clip-vit-large-patch14"
    proc = CLIPProcessor.from_pretrained(path)
    dtype = torch.float16 if device.type == "cuda" else torch.float32
    full = CLIPModel.from_pretrained(path, torch_dtype=dtype)
    vision, projection = full.vision_model.eval().to(device), full.visual_projection.eval().to(device)
    del full

    def embed(images):
        with torch.inference_mode():
            pixels = proc(images=images, return_tensors="pt")["pixel_values"].to(device, dtype)
            e = projection(vision(pixel_values=pixels).pooler_output).float().cpu()
            return e / e.norm(dim=-1, keepdim=True)

    return embed, f"clip-l14 vision {str(dtype).split('.')[-1]} on {device.type}"


def half(image_id: str) -> str:
    # The last hex digit, independent of the first digits that order the selection, so each half
    # is a random half of the picked images.
    return "calibration" if int(hashlib.sha256(image_id.encode()).hexdigest()[-1], 16) < 8 else "validation"


def cmd_select(a) -> dict:
    d = Path(a.data)
    names = {r[0]: r[1] for r in csv.reader(open(d / "oidv7-class-descriptions.csv", encoding="utf-8"))}
    ids = set()
    for r in csv.DictReader(open(d / "train-annotations-human-imagelabels.filtered.csv", encoding="utf-8")):
        if r["Confidence"] == "1" and names.get(r["LabelName"]) in CHILD_NAMES:
            ids.add(r["ImageID"])
    for r in csv.DictReader(open(d / "train-bbox.filtered.csv", encoding="utf-8")):
        if r["LabelName"] in CHILD_BOXES:
            ids.add(r["ImageID"])
    pick = sorted(ids, key=lambda i: hashlib.sha256(i.encode()).hexdigest())[: a.n]
    out = d / "child-calib"
    out.mkdir(exist_ok=True)
    rows = [{"id": i, "split": "train", "half": half(i)} for i in pick]
    with open(out / "manifest.csv", "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=["id", "split", "half"])
        w.writeheader()
        w.writerows(rows)
    sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    import build_openimages as bo  # noqa: E402

    bo.download(str(out), rows)
    have = sum((out / "raw" / f"{r['id']}.jpg").exists() for r in rows)
    return {"child_labelled_available": len(ids), "selected": len(rows), "downloaded": have,
            "calibration": sum(r["half"] == "calibration" for r in rows),
            "validation": sum(r["half"] == "validation" for r in rows)}


def cmd_score(a) -> dict:
    import torch
    from PIL import Image

    sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    import models  # noqa: E402

    d = Path(a.data)
    groups: list[tuple[str, Path]] = []
    for r in csv.DictReader(open(d / "child-calib" / "manifest.csv", encoding="utf-8")):
        groups.append((f"child-{r['half']}", d / "child-calib" / "raw" / f"{r['id']}.jpg"))
    per: dict[str, int] = {}
    for r in sorted(csv.DictReader(open(d / "manifest-train.csv", encoding="utf-8")),
                    key=lambda r: hashlib.sha256(r["id"].encode()).hexdigest()):
        # Reference groups need rates, not every image: a fixed hash-ordered sample per category.
        if per.get(r["category"], 0) >= a.per_group:
            continue
        per[r["category"]] = per.get(r["category"], 0) + 1
        groups.append((r["category"], d / "feed" / f"{r['id']}.jpg"))
    score, described = child_scorer(a.device)
    counts: dict[str, int] = {"model": described}
    with open(a.out, "w", encoding="utf-8") as out:
        for i in range(0, len(groups), 32):
            batch, imgs = [], []
            for g, p in groups[i:i + 32]:
                try:
                    imgs.append(Image.open(p).convert("RGB"))
                    batch.append(g)
                except Exception:  # noqa: BLE001
                    counts["unreadable"] = counts.get("unreadable", 0) + 1
            if not imgs:
                continue
            for g, v in zip(batch, score(imgs)):
                out.write(json.dumps({"group": g, "p_child": round(v, 5)}) + "\n")
                counts[g] = counts.get(g, 0) + 1
    return counts


def cmd_fit(a) -> dict:
    by: dict[str, list[float]] = {}
    for line in open(a.scores, encoding="utf-8"):
        r = json.loads(line)
        by.setdefault(r["group"], []).append(r["p_child"])
    calib = sorted(by["child-calibration"])
    # Exclude score >= t; t is the largest value that still excludes >= 99.5% of the calibration half.
    k = math.floor((1 - CALIBRATION_EXCLUSION) * len(calib))
    threshold = calib[k]
    rate = lambda g: round(sum(v >= threshold for v in by.get(g, [])) / max(1, len(by.get(g, []))), 4)  # noqa: E731
    report = {"model": "clip-l14 vision tower (fp16 on GPU), prompts as below", "threshold": round(threshold, 5), "half_threshold": round(threshold / 2, 5),
              "calibration_exclusion": rate("child-calibration"), "validation_exclusion": rate("child-validation"),
              "validation_passes": rate("child-validation") >= VALIDATION_MINIMUM,
              "sizes": {g: len(v) for g, v in sorted(by.items())},
              "exclusion_by_group": {g: rate(g) for g in sorted(by)},
              "prompts": {"child": CHILD, "adult": ADULT, "none": NONE}}
    Path(a.screen).write_text(json.dumps(report, indent=1))
    return report


# Probe (design (c), 17 November 2026): a linear probe on CLIP-L/14 image embeddings instead of
# prompts, because the prompt screen (b) had to exclude 97-99% of every group to reach 99.5% on
# children. Settings are fixed before looking at validation: L2 1e-3, 5 folds, class-balanced loss.
PROBE_L2 = 1e-3
PROBE_FOLDS = 5
ADULT_EXCLUSION_MAX = 0.5   # above this on adult people (validation), fall back to design (a)
NEGATIVE_GROUPS = ("people", "people_context", "swimwear", "underwear", "no_people")


def fold(image_id: str, k: int = PROBE_FOLDS) -> int:
    # From the leading hex digits, independent of half() (last digit).
    return int(hashlib.sha256(image_id.encode()).hexdigest()[:8], 16) % k


def exclusion_threshold(child_scores: list[float], share: float = CALIBRATION_EXCLUSION) -> float:
    """The largest t such that score >= t excludes at least `share` of these child images."""
    ordered = sorted(child_scores)
    return ordered[math.floor((1 - share) * len(ordered))]


def wilson(k: int, n: int, z: float = 1.96) -> tuple[float, float]:
    """95% Wilson interval for k of n."""
    if n == 0:
        return (0.0, 1.0)
    p = k / n
    centre, spread = p + z * z / (2 * n), z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))
    return (round((centre - spread) / (1 + z * z / n), 4), round((centre + spread) / (1 + z * z / n), 4))


def rate_with_interval(scores: list[float], threshold: float) -> dict:
    k = sum(v >= threshold for v in scores)
    return {"n": len(scores), "excluded": k, "rate": round(k / max(1, len(scores)), 4), "ci95": wilson(k, len(scores))}


def probe_rows(d: Path, per_group: int) -> list[tuple[str, str, str, Path]]:
    """(id, group, half, path): every picked child image, and a hash-ordered sample per reference
    group, each split into halves by the same hash rule. No X images: only Open Images."""
    rows, child_ids = [], set()
    for r in csv.DictReader(open(d / "child-calib" / "manifest.csv", encoding="utf-8")):
        child_ids.add(r["id"])
        rows.append((r["id"], "child", r["half"], d / "child-calib" / "raw" / f"{r['id']}.jpg"))
    per: dict[str, int] = {}
    for r in sorted(csv.DictReader(open(d / "manifest-train.csv", encoding="utf-8")),
                    key=lambda r: hashlib.sha256(r["id"].encode()).hexdigest()):
        g = r["category"]
        if g not in NEGATIVE_GROUPS or r["id"] in child_ids or per.get(g, 0) >= per_group:
            continue
        per[g] = per.get(g, 0) + 1
        rows.append((r["id"], g, half(r["id"]), d / "feed" / f"{r['id']}.jpg"))
    return rows


def cmd_embed(a) -> dict:
    import numpy as np
    from PIL import Image

    rows = probe_rows(Path(a.data), a.per_group)
    embed, described = child_embedder(a.device)
    kept, vecs, counts = [], [], {"model": described, "unreadable": 0}
    for i in range(0, len(rows), 32):
        batch, imgs = [], []
        for r in rows[i:i + 32]:
            try:
                imgs.append(Image.open(r[3]).convert("RGB"))
                batch.append(r)
            except Exception:  # noqa: BLE001
                counts["unreadable"] += 1
        if imgs:
            vecs.append(embed(imgs).numpy())
            kept.extend(batch)
    np.savez(a.out, emb=np.concatenate(vecs).astype(np.float32), ids=np.array([r[0] for r in kept]),
             groups=np.array([r[1] for r in kept]), halves=np.array([r[2] for r in kept]),
             model=np.array(described))
    for r in kept:
        key = f"{r[1]}-{r[2]}"
        counts[key] = counts.get(key, 0) + 1
    return counts


def fit_probe(x, y, l2: float = PROBE_L2):
    """Class-balanced L2 logistic regression, full-batch L-BFGS. Returns (w, b) as tensors."""
    import torch

    torch.manual_seed(0)
    w = torch.zeros(x.shape[1], requires_grad=True)
    b = torch.zeros(1, requires_grad=True)
    pos = float(y.sum())
    weight = torch.where(y > 0, (len(y) - pos) / max(pos, 1.0), torch.tensor(1.0))
    opt = torch.optim.LBFGS([w, b], lr=1.0, max_iter=500, line_search_fn="strong_wolfe")

    def closure():
        opt.zero_grad()
        loss = torch.nn.functional.binary_cross_entropy_with_logits(x @ w + b, y, weight=weight) + l2 * (w * w).sum()
        loss.backward()
        return loss

    opt.step(closure)
    return w.detach(), b.detach()


def cmd_probe(a) -> dict:
    import numpy as np
    import torch

    z = np.load(a.embeddings)
    x, ids = torch.from_numpy(z["emb"]), [str(i) for i in z["ids"]]
    groups, halves = [str(g) for g in z["groups"]], [str(h) for h in z["halves"]]
    y = torch.tensor([1.0 if g == "child" else 0.0 for g in groups])
    calib = [i for i, h in enumerate(halves) if h == "calibration"]
    # Threshold from out-of-fold scores on the calibration half, so it isn't fitted to the images
    # the probe was trained on; the final probe is then trained on the whole calibration half.
    oof = {}
    for k in range(PROBE_FOLDS):
        train = [i for i in calib if fold(ids[i]) != k]
        held = [i for i in calib if fold(ids[i]) == k]
        w, b = fit_probe(x[train], y[train])
        for i, v in zip(held, (x[held] @ w + b).tolist()):
            oof[i] = v
    threshold = exclusion_threshold([oof[i] for i in calib if groups[i] == "child"])
    # The strict threshold, for teacher-positive and middle-band images (the "half-threshold" rule's
    # counterpart): the lowest out-of-fold child score, so it excludes every calibration child.
    strict = min(oof[i] for i in calib if groups[i] == "child")
    w, b = fit_probe(x[calib], y[calib])
    logits = (x @ w + b).tolist()

    def scores(group: str, part: str, source=None) -> list[float]:
        src = source if source is not None else dict(enumerate(logits))
        return [src[i] for i in range(len(ids)) if groups[i] == group and halves[i] == part and i in src]

    validation = {g: rate_with_interval(scores(g, "validation"), threshold) for g in ("child",) + NEGATIVE_GROUPS}
    validation_strict = {g: rate_with_interval(scores(g, "validation"), strict) for g in ("child",) + NEGATIVE_GROUPS}
    child_ok = validation["child"]["rate"] >= VALIDATION_MINIMUM
    adult = validation["people"]["rate"]
    report = {
        "design": "c: linear probe on CLIP-L/14 image embeddings", "embeddings": str(z["model"]),
        "settings": {"l2": PROBE_L2, "folds": PROBE_FOLDS, "loss": "class-balanced logistic", "threshold_from": "out-of-fold calibration"},
        # Rounded down (toward exclusion: an image is excluded at logit >= threshold).
        "threshold_logit": math.floor(threshold * 1e6) / 1e6,
        "strict_threshold_logit": math.floor(strict * 1e6) / 1e6,
        "calibration_child_exclusion_out_of_fold": rate_with_interval(scores("child", "calibration", oof), threshold),
        "calibration_child_exclusion_final_probe": rate_with_interval(scores("child", "calibration"), threshold),
        "validation": validation,
        "validation_strict": validation_strict,
        "calibration_sizes": {g: len(scores(g, "calibration")) for g in ("child",) + NEGATIVE_GROUPS},
        "child_validation_passes": child_ok,
        "adult_exclusion_ok": adult <= ADULT_EXCLUSION_MAX,
        "use": "probe" if child_ok and adult <= ADULT_EXCLUSION_MAX else "fall back to design (a)",
    }
    Path(a.screen).write_text(json.dumps({**report, "weights": [round(v, 7) for v in w.tolist()],
                                          "bias": round(float(b), 7)}, indent=1))
    return report


SCREEN_FILE = Path(__file__).with_name("child_screen_c.json")


def cmd_diagnose(a) -> dict:
    """The amendment's two diagnostics, from the embeddings (counts and rates only):
    - design (a), the pre-registered prompt rule (xdata.CHILD_PROMPTS against OTHER_PROMPTS, child
      mass > 0.2 excluded), on every group and half;
    - the probe with standardized features, out of fold on the calibration half only (validation
      isn't read), at the threshold that excludes 99.5% of calibration children."""
    import numpy as np
    import torch

    sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    import models  # noqa: E402
    import xdata  # noqa: E402

    z = np.load(a.embeddings)
    x = torch.from_numpy(z["emb"]).float()
    groups = np.array([str(v) for v in z["groups"]])
    halves = np.array([str(v) for v in z["halves"]])
    ids = [str(v) for v in z["ids"]]
    text = models.clip_text("clip-l14", xdata.CHILD_PROMPTS + xdata.OTHER_PROMPTS, torch.device("cpu")).float()
    p_child = (100.0 * x @ text.T).softmax(-1)[:, :len(xdata.CHILD_PROMPTS)].sum(-1).numpy()
    design_a = {}
    for g in ("child",) + NEGATIVE_GROUPS:
        for part in ("calibration", "validation"):
            v = p_child[(groups == g) & (halves == part)]
            k = int((v > 0.2).sum())
            design_a[f"{g}-{part}"] = {"n": len(v), "excluded": k, "rate": round(k / max(1, len(v)), 4),
                                       "ci95": wilson(k, len(v))}
    cal = np.where(halves == "calibration")[0]
    xc, gc, idc = x[cal], groups[cal], [ids[i] for i in cal]
    y = torch.tensor((gc == "child").astype("float32"))
    oof = np.zeros(len(cal))
    for k in range(PROBE_FOLDS):
        tr = np.array([fold(i) != k for i in idc])
        mu, sd = xc[tr].mean(0), xc[tr].std(0) + 1e-6
        w, b = fit_probe((xc[tr] - mu) / sd, y[tr])
        oof[~tr] = (((xc[~tr] - mu) / sd) @ w + b).numpy()
    t = exclusion_threshold([float(v) for v in oof[gc == "child"]])
    standardized = {g: rate_with_interval([float(v) for v in oof[gc == g]], t) for g in ("child",) + NEGATIVE_GROUPS}
    return {"design_a": design_a, "standardized_probe_calibration_oof": standardized}


def _file_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def _clip_weights_sha256() -> str:
    return _file_sha256(Path(os.environ.get("MODELS_DIR", "/models")) / "openai__clip-vit-large-patch14" / "model.safetensors")


def embedding_pin() -> dict:
    """Everything that shapes the embedding besides the weights: the CLIP model and preprocessor
    configs, the transformers version, and the embedder's own code. Pinned with the screen."""
    import transformers

    clip = Path(os.environ.get("MODELS_DIR", "/models")) / "openai__clip-vit-large-patch14"
    import inspect
    return {"clip_config_sha256": _file_sha256(clip / "config.json"),
            "clip_preprocessor_sha256": _file_sha256(clip / "preprocessor_config.json"),
            "transformers": transformers.__version__,
            "embedder_code_sha256": hashlib.sha256(inspect.getsource(child_embedder).encode()).hexdigest()}


def screen_images(items: list[tuple[str, Path]], out: Path, device_name: str = "cuda") -> dict:
    """Score images with the pinned screen (xcapture_guard.pinned_screen) and append
    {"sha256", "screen_sha256", "logit"} to `out`, skipping images it already holds a result for.
    `items` are (sha256 of the file's bytes, path). Refuses unless the screen file, the embedding
    (CLIP-L/14 vision fp16 on CUDA, as calibrated) and the CLIP weights match the pin. An unreadable
    image gets no result, so it fails closed. Counts only; never ids."""
    import torch
    from PIL import Image

    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import xcapture_guard as guard  # noqa: E402

    screen = guard.pinned_screen()
    if screen is None:
        raise SystemExit("refusing: the child screen file doesn't match its pinned hash")
    if _clip_weights_sha256() != screen["clip_weights_sha256"]:
        raise SystemExit("refusing: the CLIP-L/14 weights differ from the ones the screen was calibrated with")
    if embedding_pin() != screen["embedding_pin"]:
        raise SystemExit("refusing: the CLIP configs, transformers version or embedder code differ from the pinned ones")
    done = {sha for sha, rows in guard.jsonl_by_sha(out).items() if any(guard.is_screen_result(r) for r in rows)}
    todo = [(sha, path) for sha, path in items if sha not in done]
    counts = {"already": len(items) - len(todo), "screened": 0, "unreadable": 0}
    if not todo:
        return counts
    embed, described = child_embedder(device_name)
    if described != screen["embedding"]:
        raise SystemExit(f"refusing: embedding '{described}' isn't the calibrated '{screen['embedding']}'")
    w = torch.tensor(screen["weights"], dtype=torch.float32)
    out.parent.mkdir(parents=True, exist_ok=True)
    with open(out, "a", encoding="utf-8") as f:
        for i in range(0, len(todo), 32):
            batch, imgs = [], []
            for sha, path in todo[i:i + 32]:
                try:
                    imgs.append(Image.open(path).convert("RGB"))
                    batch.append(sha)
                except Exception:  # noqa: BLE001
                    counts["unreadable"] += 1
            if not imgs:
                continue
            for sha, logit in zip(batch, (embed(imgs) @ w + screen["bias"]).tolist()):
                f.write(json.dumps({"sha256": sha, "screen_sha256": guard.SCREEN_SHA256, "logit": round(logit, 6)}) + "\n")
                counts["screened"] += 1
            f.flush()
    return counts


def cmd_screen(a) -> dict:
    """Screen a manifest's images (e.g. v2b's extras) into a results file for train.py --extra-screen."""
    with open(a.manifest, newline="", encoding="utf-8") as f:
        rows = list(csv.DictReader(f))
    items, missing = [], 0
    for r in rows:
        path = Path(a.images) / (r.get("file") or f"{r['id']}.jpg")
        try:
            items.append((hashlib.sha256(path.read_bytes()).hexdigest(), path))
        except OSError:
            missing += 1
    return {"rows": len(rows), "missing": missing, **screen_images(items, Path(a.out), a.device)}


def cmd_pin(a) -> dict:
    """Write the pinned screen (weights, thresholds, embedding and CLIP weight hash) for the repo."""
    report = json.loads(Path(a.probe).read_text())
    if not report.get("child_validation_passes") or report["validation"]["child"]["rate"] < VALIDATION_MINIMUM:
        raise SystemExit("refusing: the probe doesn't meet the child validation bar")
    pinned = {"screen": "c: linear probe on CLIP-L/14 image embeddings (child_calibrate.py)",
              "embedding": report["embeddings"], "clip_weights_sha256": _clip_weights_sha256(),
              "embedding_pin": embedding_pin(),
              "threshold_logit": report["threshold_logit"], "strict_threshold_logit": report["strict_threshold_logit"],
              "settings": report["settings"], "validation_child": report["validation"]["child"],
              "weights": report["weights"], "bias": report["bias"]}
    Path(a.out).write_text(json.dumps(pinned, indent=None, separators=(",", ":")) + "\n")
    return {k: v for k, v in pinned.items() if k not in ("weights",)}


def main() -> int:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("select")
    s.add_argument("data")
    s.add_argument("--n", type=int, default=3000)
    c = sub.add_parser("score")
    c.add_argument("data")
    c.add_argument("out")
    c.add_argument("--device", default="cpu")
    c.add_argument("--per-group", type=int, default=600)

    f = sub.add_parser("fit")
    f.add_argument("scores")
    f.add_argument("screen")

    e = sub.add_parser("embed")
    e.add_argument("data")
    e.add_argument("out", help="embeddings .npz (Open Images only; stays under the data folder)")
    e.add_argument("--device", default="cpu")
    e.add_argument("--per-group", type=int, default=1200)
    p = sub.add_parser("probe")
    p.add_argument("embeddings")
    p.add_argument("screen")

    sc = sub.add_parser("screen")
    sc.add_argument("manifest")
    sc.add_argument("images")
    sc.add_argument("out", help="results JSONL (appended; already-screened images are skipped)")
    sc.add_argument("--device", default="cuda")
    dg = sub.add_parser("diagnose")
    dg.add_argument("embeddings")
    q = sub.add_parser("pin")
    q.add_argument("probe")
    q.add_argument("out")

    a = ap.parse_args()
    print(json.dumps({"select": cmd_select, "score": cmd_score, "fit": cmd_fit, "embed": cmd_embed,
                      "probe": cmd_probe, "pin": cmd_pin, "screen": cmd_screen,
                      "diagnose": cmd_diagnose}[a.cmd](a)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
