# Student distillation image: the eval image plus coremltools. No GPU unless
# run.sh is given EVAL_GPU=1. Build with a tag of its own, never the live
# classifier's:
#   docker build -t still-student-eval:local tests/eval/student
# BASE is the existing eval image (tests/eval/Dockerfile).
ARG BASE=still-recall-test-eval:local
FROM ${BASE}
USER root
COPY requirements.txt /tmp/student-requirements.txt
RUN pip install --no-cache-dir -r /tmp/student-requirements.txt && pip check
ENV HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 PYTHONUNBUFFERED=1
WORKDIR /eval
ENTRYPOINT []
