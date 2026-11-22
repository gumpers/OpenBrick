#!/usr/bin/env bash
# Run an eval step in a throwaway container: no network, CPU-capped,
# classifier code and models read-only. Data stays outside git.
#
#   STILL_EVAL_DATA=~/.local/share/openbrick/still-recall tests/eval/run.sh score.py --manifest ...
#   EVAL_GPU=1 ... run.sh score.py ... --device cuda    # brief GPU runs only
#   EVAL_IMAGE=still-student-eval:local EVAL_SHM=2g ... run.sh student/train.py ...
#
# Paths inside the container: /data (STILL_EVAL_DATA), /models
# (STILL_EVAL_DATA/models), /app (classifier/), /eval (this directory).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
DATA="${STILL_EVAL_DATA:-$HOME/.local/share/openbrick/still-recall}"
IMG="${EVAL_IMAGE:-still-recall-test-eval:local}"
GPU=()
if [[ "${EVAL_GPU:-0}" == 1 ]]; then
  # The GPU also serves the live filter's classifier. GPU jobs run only under gpu_guard.py, which
  # stops them (label below) when the live classifier is unhealthy or slowed.
  if [[ "${STILL_GPU_GUARD:-0}" != 1 ]]; then
    echo "refusing the GPU outside gpu_guard.py (tests/eval/gpu_guard.py run --name ... -- ...)" >&2
    exit 2
  fi
  GPU=(--gpus all -e EVAL_GPU_MEM_MIB="${EVAL_GPU_MEM_MIB:-1800}")
fi
# Every container started under the guard, GPU or CPU, carries this label so a yield stops it.
[[ "${STILL_GPU_GUARD:-0}" == 1 ]] && GPU+=(--label still.eval.guarded=1)
# Optional limits for long runs beside the live classifier. `nice` on this script doesn't reach the
# container, so priority goes through Docker: EVAL_CPU_SHARES below the default 1024 yields CPU to
# other containers under contention, and EVAL_MEMORY caps this container alone (an OOM kills it,
# not the classifier).
# X capture (docs/x-evaluation-capture.md): images read-only at /xcapture; only derived/ (per-image
# labels, splits and scores, which retention deletes with the images) is writable. The training
# approval passes through only when the caller set it (the training units do).
XCAP=()
if [[ -n "${EVAL_XCAPTURE_DIR:-}" ]]; then
  mkdir -p "$EVAL_XCAPTURE_DIR/derived" && chmod 700 "$EVAL_XCAPTURE_DIR/derived"
  XCAP=(-v "$EVAL_XCAPTURE_DIR:/xcapture:ro" -v "$EVAL_XCAPTURE_DIR/derived:/xcapture-derived")
  [[ "${STILL_XCAPTURE_TRAINING_APPROVED:-}" == yes ]] && XCAP+=(-e STILL_XCAPTURE_TRAINING_APPROVED=yes)
fi
LIMITS=()
[[ -n "${EVAL_CPU_SHARES:-}" ]] && LIMITS+=(--cpu-shares "$EVAL_CPU_SHARES")
[[ -n "${EVAL_MEMORY:-}" ]] && LIMITS+=(--memory "$EVAL_MEMORY" --memory-swap "$EVAL_MEMORY")
exec docker run --init --rm --name "still-recall-test-eval-$$" --network none --cpus "${EVAL_CPUS:-8}" "${GPU[@]}" "${LIMITS[@]}" "${XCAP[@]}" \
  --shm-size "${EVAL_SHM:-64m}" \
  --user "$(id -u):$(id -g)" -e HOME=/tmp -e TORCH_THREADS="${EVAL_CPUS:-8}" -e MODELS_DIR=/models \
  -v "$DATA:/data" -v "$DATA/models:/models:ro" -v "$ROOT/classifier:/app:ro" -v "$HERE:/eval:ro" \
  -w /eval "$IMG" python "$@"
