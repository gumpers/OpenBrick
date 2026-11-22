"""
Combine several scores so any strong signal blocks.

A *backbone* is one model forward pass (an adapter from scorers.py or the
ONNX runtime) returning, per image, {"score": p, "emb": [...]?}. A *member*
reads one number from a backbone's output: the model's own score, or a
linear head on its embedding (heads/*.json). Members that share a backbone
and crop mode share the forward pass.

Each member has its own operating point `t` (chosen in
docs/classifier-evaluation.md). Its value is mapped piecewise-linearly so
0 -> 0, t -> 0.5, 1 -> 1, and the response score is the maximum over
members, frames and crops. A device threshold of 0.5 therefore means "block
when any member reaches its own operating point"; lower is stricter.
tests/eval/report.py implements the same mapping for offline evaluation.

Member spec (env MODELS): comma-separated `name@t[:views]`, where name is a
backbone (`adamcodd`) or `head-<backbone>`, e.g.
`falconsai@0.5,head-adamcodd@0.05,adamcodd@0.1:tiles`. views: none | center
| tiles (images only; video frames are scored whole). Or `tiles>G`: tiles only when the
whole-image score is borderline (G <= score < 0.5); see docs/classifier-evaluation.md.
"""

from __future__ import annotations

import json
import math
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

from PIL import Image

from frames import views as make_views

Backbone = Callable[[list[Image.Image]], list[dict]]

# Category reported when a member reaches its operating point.
CATEGORY = {"falconsai": "explicit", "marqo": "explicit"}


def calibrate(s: float, t: float) -> float:
    if t <= 0:
        return 1.0 if s > 0 else 0.0
    if t >= 1:
        return 0.5 * s
    return 0.5 * s / t if s < t else 0.5 + 0.5 * (s - t) / (1 - t)


@dataclass
class Member:
    name: str
    backbone: str
    threshold: float
    views: str
    pick: Callable[[dict], float]

    @property
    def category(self) -> str:
        return CATEGORY.get(self.name, "suggestive")


def parse(spec: str) -> list[tuple[str, float, str]]:
    out = []
    for part in [p.strip() for p in spec.split(",") if p.strip()]:
        name, _, rest = part.partition("@")
        t, _, v = rest.partition(":")
        out.append((name, float(t) if t else 0.5, v or "none"))
    return out


def load_head(path: Path) -> Callable[[dict], float]:
    head = json.loads(path.read_text())
    w, b = head["w"], float(head["b"])

    def pick(r: dict) -> float:
        z = b + sum(a * x for a, x in zip(w, r["emb"]))
        return 1.0 / (1.0 + math.exp(-max(min(z, 60.0), -60.0)))

    return pick


def members_from_spec(spec: str, heads_dir: Path) -> tuple[list[Member], set[str]]:
    """Members plus the backbones that must return embeddings."""
    members, need_emb = [], set()
    for name, t, views in parse(spec):
        if name.startswith("head-"):
            bb = name.removeprefix("head-")
            members.append(Member(name, bb, t, views, load_head(heads_dir / f"{bb}.json")))
            need_emb.add(bb)
        else:
            members.append(Member(name, name, t, views, lambda r: float(r["score"])))
    return members, need_emb


def combine(members: list[Member], backbones: dict[str, Backbone], frames: list[Image.Image],
            is_image: bool) -> dict:
    """Score `frames`. Returns score, per-member raw max, categories reached,
    and how many images went through each backbone in total."""
    batches: dict[str, list[Image.Image]] = {}
    outputs: dict[tuple[str, str], list[dict]] = {}
    raw: dict[str, float] = {}
    best = 0.0
    inputs = 0
    for m in members:
        if m.views not in batches:
            batch: list[Image.Image] = []
            for f in frames:
                batch += make_views(f, m.views) if is_image else [f]
            batches[m.views] = batch
        key = (m.backbone, m.views)
        if key not in outputs:
            outputs[key] = backbones[m.backbone](batches[m.views]) if batches[m.views] else []
            inputs += len(batches[m.views])
        s = max((m.pick(r) for r in outputs[key]), default=0.0)
        raw[m.name] = round(s, 4)
        best = max(best, calibrate(s, m.threshold))
    # Borderline tiling (`:tiles>G`, images only): when the whole-image score
    # is at least G but below 0.5, score the centre crop and 2x2 tiles too. Above 0.5 the
    # image is blocked already at the default threshold; below G it is
    # clearly clean. Costs tiles on ~17% of feed images at G=0.15 (measured).
    gated = [(m, float(m.views.split(">", 1)[1])) for m in members if m.views.startswith("tiles>")]
    if is_image and gated and min(g for _, g in gated) <= best < 0.5:
        tiles = [t for f in frames for t in make_views(f, "tiles")[1:]]
        tiled_out: dict[str, list[dict]] = {}
        for m, g in gated:
            if best < g or not tiles:
                continue
            if m.backbone not in tiled_out:
                tiled_out[m.backbone] = backbones[m.backbone](tiles)
                inputs += len(tiles)
            s = max([raw[m.name]] + [m.pick(r) for r in tiled_out[m.backbone]])
            raw[m.name] = round(s, 4)
            best = max(best, calibrate(s, m.threshold))
    cats = sorted({m.category for m in members if calibrate(raw[m.name], m.threshold) >= 0.5})
    return {"score": round(best, 4), "scores": raw, "categories": cats, "inputs": inputs}
