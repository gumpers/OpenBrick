"""
Candidate model adapters for the evaluation harness (and, for the chosen
ones, the classifier service). Each adapter maps RGB PIL images to a dict
per image: {"score": float in [0, 1], "probs": {label: p}}.

Weights live in MODELS_DIR/<org>__<name>/ (pinned snapshots; see
docs/classifier-evaluation.md for revisions and licences).
"""

from __future__ import annotations

import os
from pathlib import Path
from typing import Callable

import torch
from PIL import Image

MODELS_DIR = Path(os.environ.get("MODELS_DIR", "/models"))
Adapter = Callable[[list[Image.Image]], list[dict]]


def _hf_classifier(name: str, explicit: set[str], device: torch.device, features: bool = False,
                   size: int | None = None) -> Adapter:
    """`size` runs the model at another input size (position embeddings
    interpolated), e.g. AdamCodd's 384 px ViT at 224 px for CPU cost."""
    from transformers import AutoImageProcessor, AutoModelForImageClassification

    d = MODELS_DIR / name
    proc = AutoImageProcessor.from_pretrained(d, **({"size": {"height": size, "width": size}} if size else {}))
    model = AutoModelForImageClassification.from_pretrained(d).eval().to(device)
    extra = {"interpolate_pos_encoding": True} if size else {}
    labels = {int(i): str(l).lower() for i, l in model.config.id2label.items()}
    idx = [i for i, l in labels.items() if l in explicit]
    assert idx, labels

    def run(images: list[Image.Image]) -> list[dict]:
        with torch.inference_mode():
            x = proc(images=images, return_tensors="pt").to(device)
            out = model(**x, output_hidden_states=features, **extra)
            p = out.logits.float().softmax(-1).cpu()
            # The classifier's own input: final layernorm of the [CLS] token.
            f = model.vit.layernorm(out.hidden_states[-1])[:, 0].float().cpu() if features else None
        res = [{"score": float(sum(r[i] for i in idx)),
                "probs": {labels[i]: round(float(r[i]), 5) for i in labels}} for r in p]
        if features:
            for r, e in zip(res, f):
                r["emb"] = [round(float(v), 4) for v in e]
        return res

    return run


def _timm_classifier(name: str, arch: str, labels: list[str], explicit: set[str],
                     size: int, mean, std, device: torch.device, interpolation: str = "bicubic",
                     features: bool = False) -> Adapter:
    import timm
    from safetensors.torch import load_file
    from torchvision import transforms as T

    model = timm.create_model(arch, pretrained=False, num_classes=len(labels))
    state = load_file(str(MODELS_DIR / name / "model.safetensors"))
    state = {k.removeprefix("timm_model."): v for k, v in state.items()}
    model.load_state_dict(state)
    model = model.eval().to(device)
    interp = T.InterpolationMode.BICUBIC if interpolation == "bicubic" else T.InterpolationMode.BILINEAR
    tf = T.Compose([T.Resize((size, size), interpolation=interp), T.ToTensor(), T.Normalize(mean, std)])
    idx = [i for i, l in enumerate(labels) if l in explicit]

    def run(images: list[Image.Image]) -> list[dict]:
        with torch.inference_mode():
            x = torch.stack([tf(im) for im in images]).to(device)
            f = model.forward_head(model.forward_features(x), pre_logits=True)
            p = model.get_classifier()(f).float().softmax(-1).cpu()
            f = f.float().cpu()
        res = [{"score": float(sum(r[i] for i in idx)),
                "probs": {labels[i]: round(float(r[i]), 5) for i in range(len(labels))}} for r in p]
        if features:
            for r, e in zip(res, f):
                r["emb"] = [round(float(v), 4) for v in e]
        return res

    return run


_CLIP_MEAN = (0.48145466, 0.4578275, 0.40821073)
_CLIP_STD = (0.26862954, 0.26130258, 0.27577711)


def load(key: str, device: torch.device) -> Adapter:
    """`<model>` scores; `<model>-feat` also returns the pre-logit embedding."""
    features = key.endswith("-feat")
    key = key.removesuffix("-feat")
    if key == "falconsai":
        return _hf_classifier("Falconsai__nsfw_image_detection", {"nsfw"}, device, features)
    if key == "adamcodd":
        return _hf_classifier("AdamCodd__vit-base-nsfw-detector", {"nsfw"}, device, features)
    if key == "adamcodd224":
        return _hf_classifier("AdamCodd__vit-base-nsfw-detector", {"nsfw"}, device, features, size=224)
    if key == "lukejacob":
        return _hf_classifier("LukeJacob2023__nsfw-image-detector", {"porn", "hentai", "sexy"}, device, features)
    if key == "freepik":
        # Score = P(at least "low"), the model card's cumulative reading.
        return _timm_classifier("Freepik__nsfw_image_detector", "eva02_base_patch14_448",
                                ["neutral", "low", "medium", "high"], {"low", "medium", "high"},
                                448, _CLIP_MEAN, _CLIP_STD, device, features=features)
    if key == "marqo":
        return _timm_classifier("Marqo__nsfw-image-detection-384", "vit_tiny_patch16_384",
                                ["nsfw", "sfw"], {"nsfw"}, 384, (0.5,) * 3, (0.5,) * 3, device, features=features)
    if key.startswith("clip"):
        return _clip(key, device)
    raise KeyError(key)


def _clip(key: str, device: torch.device) -> Adapter:
    """CLIP image embedding only (score computed later from prompts)."""
    from transformers import CLIPModel, CLIPProcessor

    name = {"clip-b16": "openai__clip-vit-base-patch16", "clip-l14": "openai__clip-vit-large-patch14"}[key]
    proc = CLIPProcessor.from_pretrained(MODELS_DIR / name)
    model = CLIPModel.from_pretrained(MODELS_DIR / name).eval().to(device)

    def run(images: list[Image.Image]) -> list[dict]:
        with torch.inference_mode():
            x = proc(images=images, return_tensors="pt").to(device)
            e = model.get_image_features(**x).float()
            e = (e / e.norm(dim=-1, keepdim=True)).cpu()
        return [{"score": 0.0, "emb": [round(float(v), 5) for v in r]} for r in e]

    return run


def clip_text(key: str, prompts: list[str], device: torch.device) -> torch.Tensor:
    from transformers import CLIPModel, CLIPProcessor

    name = {"clip-b16": "openai__clip-vit-base-patch16", "clip-l14": "openai__clip-vit-large-patch14"}[key]
    proc = CLIPProcessor.from_pretrained(MODELS_DIR / name)
    model = CLIPModel.from_pretrained(MODELS_DIR / name).eval().to(device)
    with torch.inference_mode():
        t = model.get_text_features(**proc(text=prompts, return_tensors="pt", padding=True).to(device)).float()
    return (t / t.norm(dim=-1, keepdim=True)).cpu()
