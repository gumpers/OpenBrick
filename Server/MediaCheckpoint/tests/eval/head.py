"""
Linear "suggestive" head on a model's own embedding (one extra matrix
multiply at inference, no extra forward pass).

    python head.py cv    --manifest M --scores S --key adamcodd-feat [--folds 5]
    python head.py train --manifest M --scores S --key adamcodd-feat --save /data/heads/adamcodd.json
    python head.py apply --head /data/heads/adamcodd.json --scores S --key adamcodd-feat --out OUT

Labels: expect=block -> 1, expect=pass -> 0; expect=review rows are left
out of training (they are judgement calls). `cv` writes out-of-fold scores
as model `head-<key>-cv`; `apply` writes `head-<key>`. Logistic regression,
L2, full-batch LBFGS, class-balanced.

`cv` and `train` fit heads, so they refuse a manifest from the X/Instagram capture: one that lives in
a capture folder, or whose rows point at capture images (X-test and IG-test are never trained on, and
capture training goes only through student/train.py's checks). `apply` only scores.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import random
import sys

import torch

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "student"))
from xcapture_guard import refuse_capture_manifest  # noqa: E402


def _embs(scores: str, key: str, tag: str = "") -> dict[str, list[float]]:
    """id -> embedding; `a+b` concatenates two backbones' embeddings."""
    parts = key.split("+")
    got: list[dict[str, list[float]]] = [{} for _ in parts]
    for line in open(scores, encoding="utf-8"):
        r = json.loads(line)
        if r.get("tag", "") == tag and "emb" in r and r["model"] in parts:
            got[parts.index(r["model"])][r.get("file") or r["id"]] = r["emb"]
    common = set.intersection(*(set(g) for g in got))
    return {k: sum((g[k] for g in got), []) for k in common}


def _rows(manifest: str, scores: str, key: str, tag: str = "") -> tuple[list[dict], torch.Tensor]:
    with open(manifest, encoding="utf-8") as f:
        listed = list(csv.DictReader(f))
    refuse_capture_manifest(manifest, listed, "head.py fitting a head")
    meta = {r.get("file") or r["id"]: r for r in listed}
    embs = _embs(scores, key, tag)
    keys = sorted(k for k in embs if k in meta)
    return [{**meta[k], "_key": k} for k in keys], torch.tensor([embs[k] for k in keys], dtype=torch.float32)


def fit(x: torch.Tensor, y: torch.Tensor, l2: float = 1e-3) -> dict:
    mu, sd = x.mean(0), x.std(0) + 1e-6
    xn = (x - mu) / sd
    w = torch.zeros(x.shape[1], requires_grad=True)
    b = torch.zeros(1, requires_grad=True)
    pos = y.sum().clamp(min=1)
    neg = (1 - y).sum().clamp(min=1)
    weight = torch.where(y > 0, 0.5 / pos, 0.5 / neg)
    opt = torch.optim.LBFGS([w, b], lr=1.0, max_iter=200, line_search_fn="strong_wolfe")

    def closure():
        opt.zero_grad()
        z = xn @ w + b
        loss = (weight * torch.nn.functional.binary_cross_entropy_with_logits(z, y, reduction="none")).sum()
        loss = loss + l2 * (w * w).sum()
        loss.backward()
        return loss

    opt.step(closure)
    # Fold the standardisation into the weights: score = sigmoid(x @ W + B).
    W = (w.detach() / sd)
    B = float(b.detach() - (mu * w.detach() / sd).sum())
    return {"w": [round(float(v), 7) for v in W], "b": B}


def predict(head: dict, x: torch.Tensor) -> torch.Tensor:
    return torch.sigmoid(x @ torch.tensor(head["w"]) + head["b"])


def _xy(rows, x):
    keep = [i for i, r in enumerate(rows) if r["expect"] in ("block", "pass")]
    y = torch.tensor([1.0 if rows[i]["expect"] == "block" else 0.0 for i in keep])
    return keep, x[keep], y


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", choices=["cv", "train", "apply"])
    ap.add_argument("--manifest")
    ap.add_argument("--scores", required=True)
    ap.add_argument("--key", required=True)
    ap.add_argument("--folds", type=int, default=5)
    ap.add_argument("--l2", type=float, default=1e-3)
    ap.add_argument("--save")
    ap.add_argument("--head")
    ap.add_argument("--out")
    ap.add_argument("--tag", default="")
    a = ap.parse_args()
    if a.mode == "apply":
        head = json.load(open(a.head))
        embs = _embs(a.scores, a.key, a.tag)
        keys = sorted(embs)
        s = predict(head, torch.tensor([embs[k] for k in keys], dtype=torch.float32))
        name = "head-" + "+".join(p.removesuffix("-feat") for p in a.key.split("+"))
        with open(a.out, "a", encoding="utf-8") as f:
            for k, v in zip(keys, s.tolist()):
                f.write(json.dumps({"model": name, "id": k, "tag": a.tag, "score": round(v, 5)}) + "\n")
        return 0
    rows, x = _rows(a.manifest, a.scores, a.key, a.tag)
    if a.mode == "train":
        _, xt, yt = _xy(rows, x)
        head = fit(xt, yt, a.l2)
        head.update({"key": a.key, "n": len(yt), "positives": int(yt.sum()), "l2": a.l2})
        json.dump(head, open(a.save, "w"))
        print(f"trained on {len(yt)} ({int(yt.sum())} positive)")
        return 0
    # cv: folds by image id so no image is scored by a head that saw it.
    ids = sorted({r["id"] for r in rows})
    random.Random(1).shuffle(ids)
    fold_of = {iid: k % a.folds for k, iid in enumerate(ids)}
    out_scores = [0.0] * len(rows)
    for k in range(a.folds):
        tr = [i for i, r in enumerate(rows) if fold_of[r["id"]] != k and r["expect"] in ("block", "pass")]
        te = [i for i, r in enumerate(rows) if fold_of[r["id"]] == k]
        y = torch.tensor([1.0 if rows[i]["expect"] == "block" else 0.0 for i in tr])
        head = fit(x[tr], y, a.l2)
        for i, v in zip(te, predict(head, x[te]).tolist()):
            out_scores[i] = v
    name = f"head-{a.key.removesuffix('-feat')}-cv"
    with open(a.scores, "a", encoding="utf-8") as f:
        for r, v in zip(rows, out_scores):
            f.write(json.dumps({"model": name, "id": r["id"], "tag": a.tag, "score": round(v, 5)}) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
