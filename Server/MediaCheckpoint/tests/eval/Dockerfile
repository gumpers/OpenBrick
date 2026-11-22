# Evaluation image: the classifier's torch runtime plus timm/torchvision
# (for EVA02 and timm ViTs) and onnxruntime (for the `light` path).
# BASE is a built `vit` classifier image (CUDA wheels), e.g. from
#   docker build -t still-recall-test-vit:local --build-arg TORCH_INDEX=https://download.pytorch.org/whl/cu121 classifier/
ARG BASE=still-recall-test-vit:local
FROM ${BASE}
USER root
RUN pip install --no-cache-dir torchvision==0.20.1 --index-url https://download.pytorch.org/whl/cu121 \
    && pip install --no-cache-dir timm==1.0.11 onnxruntime==1.20.1 onnx==1.17.0 pyarrow==18.1.0
ENV HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 PYTHONUNBUFFERED=1
WORKDIR /eval
ENTRYPOINT []
