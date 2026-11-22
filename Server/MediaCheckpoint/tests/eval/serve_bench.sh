#!/usr/bin/env bash
# Latency benchmark of the real HTTP service (service.py + app.py/app_onnx.py
# from this checkout) on an internal Docker network: no published ports, no
# internet. Containers are named still-recall-test-* and removed on exit.
#
#   tests/eval/serve_bench.sh vit   "falconsai@0.5,head-adamcodd@0.3" DIR [--gpu] [--repeat N]
#   tests/eval/serve_bench.sh light "falconsai@0.5,head-falconsai@0.5" DIR [--cpus 4]
#   tests/eval/serve_bench.sh vit "" DIR --image still-recall-test-vit:local --gpu   # built image
#
# DIR (inside STILL_EVAL_DATA) holds the files to POST. Prints bench.py's
# per-kind p50/p95.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
DATA="${STILL_EVAL_DATA:-$HOME/.local/share/openbrick/still-recall}"
RUNTIME="$1"; MODELS="$2"; DIR="$3"; shift 3
GPU=(); CPUS=4; REPEAT=3; IMAGE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --gpu) GPU=(--gpus all); shift ;;
    --cpus) CPUS="$2"; shift 2 ;;
    --repeat) REPEAT="$2"; shift 2 ;;
    --image) IMAGE="$2"; shift 2 ;;   # a built classifier image: its own code and models
    *) echo "unknown $1"; exit 2 ;;
  esac
done
P=still-recall-test-bench
NET=$P-net
cleanup() { docker rm -f $P-svc $P-client >/dev/null 2>&1 || true; docker network rm $NET >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup
docker network create --internal $NET >/dev/null
APP=app:app; [[ "$RUNTIME" == light ]] && APP=app_onnx:app
if [[ -n "$IMAGE" ]]; then
  docker run -d --name $P-svc --network $NET --cpus "$CPUS" "${GPU[@]}" --read-only --tmpfs /tmp \
    -e MODELS="$MODELS" -e TORCH_THREADS="$CPUS" -e ORT_THREADS="$CPUS" -e MAX_CONCURRENT=3 "$IMAGE" >/dev/null
else
  docker run -d --name $P-svc --network $NET --cpus "$CPUS" "${GPU[@]}" --user "$(id -u):$(id -g)" \
    -e HOME=/tmp -e MODELS="$MODELS" -e MODELS_DIR=/models -e HEADS_DIR=/app/heads \
    -e TORCH_THREADS="$CPUS" -e ORT_THREADS="$CPUS" -e MAX_CONCURRENT=3 \
    -v "$DATA/models:/models:ro" -v "$ROOT/classifier:/app:ro" -w /app \
    still-recall-test-eval:local uvicorn "$APP" --host 0.0.0.0 --port 8090 --no-access-log >/dev/null
fi
for _ in $(seq 1 120); do
  docker logs $P-svc 2>&1 | grep -q "Uvicorn running" && break
  docker logs $P-svc 2>&1 | grep -qE "Traceback|Error" && { docker logs $P-svc 2>&1 | tail -20; exit 1; }
  sleep 1
done
docker run --rm --name $P-client --network $NET --user "$(id -u):$(id -g)" \
  -v "$ROOT/tests/bench:/bench:ro" -v "$DATA:/data:ro" python:3.12-slim \
  python /bench/bench.py "/data/$DIR" "$RUNTIME=http://$P-svc:8090/v1/classify" --repeat "$REPEAT"
docker logs $P-svc 2>&1 | grep -E "members" | head -1
