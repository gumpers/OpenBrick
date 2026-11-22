"""Fetch pinned models at image build time and record the exact revisions.

    MODEL_PINS="Falconsai/nsfw_image_detection@<sha>,AdamCodd/vit-base-nsfw-detector@<sha>" \
        python download_model.py

Each model lands in /models/<org>__<name>/ (safetensors and configs only;
no pickled weights). /models/pins.json maps model id -> commit.
"""
import json
import os

from huggingface_hub import HfApi, snapshot_download

dest = os.environ.get("MODELS_DIR", "/models")
pins = {}
for item in os.environ["MODEL_PINS"].split(","):
    model_id, _, revision = item.strip().partition("@")
    sha = HfApi().model_info(model_id, revision=revision or "main").sha
    snapshot_download(model_id, revision=sha, local_dir=os.path.join(dest, model_id.replace("/", "__")),
                      allow_patterns=["*.json", "*.safetensors", "*.txt", "*.md"])
    pins[model_id] = sha
    print(f"downloaded {model_id}@{sha}")
with open(os.path.join(dest, "pins.json"), "w") as f:
    json.dump(pins, f, indent=1)
