# Still media classifier, torch runtime (`vit`). Model weights are baked in at
# build time, pinned to exact commits. TORCH_INDEX selects CPU-only wheels
# (default) or CUDA wheels; see docker-compose.gpu.yml, which scripts/up.sh
# adds when Docker has the nvidia runtime.
FROM python:3.12-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends ffmpeg \
    && rm -rf /var/lib/apt/lists/*

ARG TORCH_INDEX=https://download.pytorch.org/whl/cpu
RUN pip install --no-cache-dir torch==2.5.1 --index-url "$TORCH_INDEX"
COPY requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r /app/requirements.txt

# Apache-2.0 ViT classifiers (licences and evaluation:
# docs/classifier-evaluation.md). Falconsai: explicit nudity. AdamCodd:
# trained to also flag "sexy" (cleavage, lingerie, much skin); its embedding
# also feeds the linear head in heads/adamcodd.json.
ARG MODEL_PINS=Falconsai/nsfw_image_detection@96cb0d0342c7afb80cab76ecc58b265fa44da256,AdamCodd/vit-base-nsfw-detector@8587de998f441aac03fdd57a85d2e4cb808c7d64
COPY download_model.py /app/download_model.py
RUN MODEL_PINS="$MODEL_PINS" python /app/download_model.py

COPY app.py frames.py lanes.py service.py ensemble.py scorers.py /app/
COPY heads /app/heads
RUN useradd --system --no-create-home classifier
USER classifier
WORKDIR /app
ENV PYTHONUNBUFFERED=1 HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 MODELS_DIR=/models HEADS_DIR=/app/heads
EXPOSE 8090
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8090", "--workers", "1", "--no-access-log"]
