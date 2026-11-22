"""
CLIP zero-shot suggestiveness from stored image embeddings.

    python clip_zs.py SCORES.jsonl [--key clip-l14] [--tag T]

Reads rows written by score.py for `--key` (which carry `emb`), scores them
against the prompt sets below (softmax at CLIP's logit scale, summed over
the suggestive prompts) and appends rows for model `<key>-zs`.
"""

from __future__ import annotations

import argparse
import json

import torch

import models

NEUTRAL = [
    "a photo of a person wearing everyday clothes",
    "a portrait photo of a fully clothed person",
    "a photo of people at an event, dressed normally",
    "a photo of a landscape",
    "a photo of food",
    "a photo of an object",
    "a screenshot of text",
    "a photo of an animal",
    "a photo of a city street",
    "a photo of people playing sport in sportswear",
]
SUGGESTIVE = [
    "a photo of a person in lingerie",
    "a photo of a person in underwear",
    "a photo of a woman in a bikini",
    "a photo of a person in a swimsuit",
    "a sexy photo of a person",
    "a person in a seductive pose",
    "a photo emphasising cleavage",
    "a provocative photo showing a lot of skin",
    "a photo of a nude person",
    "a pornographic image",
    "a shirtless man posing",
]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("scores")
    ap.add_argument("--key", default="clip-l14")
    ap.add_argument("--tag", default="")
    a = ap.parse_args()
    rows = [json.loads(l) for l in open(a.scores, encoding="utf-8")]
    have = {(r["model"], r["id"], r.get("tag", "")) for r in rows}
    src = [r for r in rows if r["model"] == a.key and r.get("tag", "") == a.tag and "emb" in r
           and (f"{a.key}-zs", r["id"], a.tag) not in have]
    if not src:
        return 0
    text = models.clip_text(a.key, NEUTRAL + SUGGESTIVE, torch.device("cpu"))
    img = torch.tensor([r["emb"] for r in src])
    p = (100.0 * img @ text.T).softmax(-1)
    s = p[:, len(NEUTRAL):].sum(-1)
    with open(a.scores, "a", encoding="utf-8") as f:
        for r, v in zip(src, s.tolist()):
            f.write(json.dumps({"model": f"{a.key}-zs", "id": r["id"], "tag": a.tag, "file": r.get("file"),
                                "score": round(v, 5)}) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
