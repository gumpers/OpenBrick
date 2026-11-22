#!/usr/bin/env bash
# Student pipeline end to end, each step in a throwaway container through
# ../run.sh (no network, CPU-capped, data outside git). See README.md.
#
#   RUN=dry-20261110 LIMIT=500 EPOCHS=1 tests/eval/student/pipeline.sh     # CPU dry run
#
# Re-running with the same RUN resumes an interrupted run.
# Variables: RUN (required), LIMIT (0 = whole train manifest), HOLDOUT (0.1),
# EPOCHS (30), BATCH (64), CROP_MIN (0.5, smallest random-crop area), ACCUM (1, gradient accumulation steps per BATCH), EXPLICIT_POS_WEIGHT (1, 2e head weighting), ARCH (mobilenetv3_large_100), INIT (init dir name
# under STILL_EVAL_DATA/student/init), VARIANTS (fp16,int8,pal6), DEVICE and
# TEACHER_DEVICE (cpu). A cuda device also needs EVAL_GPU=1 and
# STILL_GPU_APPROVED=yes: the GPU serves the live classifier.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
EVAL="$(cd "$HERE/.." && pwd)"
DATA="${STILL_EVAL_DATA:-$HOME/.local/share/openbrick/still-recall}"
export EVAL_IMAGE="${EVAL_IMAGE:-still-student-eval:local}"
RUN="${RUN:?set RUN, e.g. RUN=dry-$(date +%Y%m%d)}"
LIMIT="${LIMIT:-0}" HOLDOUT="${HOLDOUT:-0.1}" EPOCHS="${EPOCHS:-30}" BATCH="${BATCH:-64}"
ARCH="${ARCH:-mobilenetv3_large_100}" INIT="${INIT:-timm__mobilenetv3_large_100.ra_in1k}"
VARIANTS="${VARIANTS:-fp16,int8,pal6}" DEVICE="${DEVICE:-cpu}" TEACHER_DEVICE="${TEACHER_DEVICE:-cpu}"
WORKERS="${WORKERS:-0}" CROP_MIN="${CROP_MIN:-0.5}" ACCUM="${ACCUM:-1}" EXPLICIT_POS_WEIGHT="${EXPLICIT_POS_WEIGHT:-1}"
# X-train (xdata.py train-rows) and its teacher cache, both in the capture's derived/ folder.
EXTRA=()
for f in ${EXTRA_SPLITS:-}; do EXTRA+=(--extra-split "$f"); done
for f in ${EXTRA_TEACHERS:-}; do EXTRA+=(--teacher "$f"); done
# Child-screen results for EXTRA_SPLITS rows that aren't capture images (train.py leaves out and counts
# any without a passing result).
for f in ${EXTRA_SCREENS:-}; do EXTRA+=(--extra-screen "$f"); done
# v3f: teacher embeddings (teacher_features.py) and the feature-distillation weight.
# v3f-ema: weight averaging and the checkpoint rule (pre-registered: EMA_DECAY=0.999 SELECT=last).
[[ -n "${EMA_DECAY:-}" ]] && EXTRA+=(--ema-decay "$EMA_DECAY")
[[ -n "${SELECT:-}" ]] && EXTRA+=(--select "$SELECT")
[[ -n "${FEATURE_TEACHER:-}" ]] && EXTRA+=(--feature-teacher "$FEATURE_TEACHER" --feature-weight "${FEATURE_WEIGHT:?set FEATURE_WEIGHT}")
# RESTART=1: start over when train-state.pt is from other arguments or inputs (train.py moves the old
# state and outputs to set-aside-<time>/). Without it, a mismatch stops the pipeline.
case "${RESTART:-0}" in 0) ;; 1) EXTRA+=(--restart) ;; *) echo "RESTART must be 0 or 1" >&2; exit 2 ;; esac
for d in "$DEVICE" "$TEACHER_DEVICE"; do
  if [[ "$d" != cpu && ( "${EVAL_GPU:-0}" != 1 || "${STILL_GPU_APPROVED:-}" != yes ) ]]; then
    echo "refusing device $d: needs EVAL_GPU=1 and STILL_GPU_APPROVED=yes (the maintainer's go-ahead)" >&2
    exit 2
  fi
done
[[ "$RUN" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "RUN: letters, digits, - and _ only (report.py splits on . and @)" >&2; exit 2; }
REV="$(git -C "$HERE" rev-parse HEAD)$(git -C "$HERE" diff --quiet HEAD -- . && echo '' || echo '-dirty')"
R=/data/student/runs/$RUN
mkdir -p "$DATA/student/runs/$RUN" "$DATA/student/teacher"
LOG="$DATA/student/runs/$RUN/timings.txt"
# Append, so a resumed run keeps the timings of the attempt it continues.
echo "# attempt $(date -u +%FT%TZ) rev $REV" >> "$LOG"
step() {
  local name=$1; shift
  local t0=$SECONDS
  echo "== $name ($(date +%T))" >&2
  "$@"
  echo "$name $((SECONDS - t0))s" | tee -a "$LOG" >&2
}
# coremltools' Linux notice: no Core ML runtime here. Line-buffered, so a killed run's log ends on
# its last whole line instead of a 4 KiB block boundary.
quiet() { grep --line-buffered -v "Failed to load _ML" || true; }

# Resumable: the split is kept once written (train.py's resume fingerprint pins its hash), the
# teacher cache skips labelled images, and train.py continues after its last finished epoch.
if [[ -s "$DATA/student/runs/$RUN/split.csv" ]]; then
  echo "== split: keeping $R/split.csv" >&2
else
step split "$EVAL/run.sh" student/split.py --manifest /data/openimages/manifest-train.csv \
  --images /data/openimages/feed --out "$R/split.csv" --limit "$LIMIT" --holdout "$HOLDOUT"
fi
TEACHER=$( { step teacher "$EVAL/run.sh" student/teacher.py --split "$R/split.csv" --images /data/openimages/feed \
  --cache /data/student/teacher --device "$TEACHER_DEVICE"; } 2> >(quiet >&2) | tail -1)
step train "$EVAL/run.sh" student/train.py --split "$R/split.csv" --images /data/openimages/feed \
  --teacher "$TEACHER" --init "/data/student/init/$INIT" --arch "$ARCH" --out "$R" --epochs "$EPOCHS" \
  --batch "$BATCH" --workers "$WORKERS" --device "$DEVICE" --crop-min "$CROP_MIN" --accum "$ACCUM" --explicit-pos-weight "$EXPLICIT_POS_WEIGHT" --seed "${SEED:-11}" "${EXTRA[@]}" --code-rev "$REV" 2> >(quiet >&2)
step score env EVAL_GPU=0 "$EVAL/run.sh" student/score_student.py --run "$R" --manifest /data/openimages/manifest-valtest.csv \
  --images /data/openimages/feed --out "$R/valtest.jsonl" 2> >(quiet >&2)
step export env EVAL_GPU=0 "$EVAL/run.sh" student/export_coreml.py --run "$R" --variants "$VARIANTS" \
  --twin-manifest /data/openimages/manifest-valtest.csv --twin-images /data/openimages/feed 2> >(quiet >&2)
STUDENTS=(--student "student-$RUN")
for v in ${VARIANTS//,/ }; do STUDENTS+=(--student "student-$RUN-$v"); done
step compare env EVAL_GPU=0 "$EVAL/run.sh" student/compare.py /data/openimages/manifest-valtest.csv \
  --scores /data/results/valtest-l224.jsonl --scores "$R/valtest.jsonl" --scores "$R/twin-valtest.jsonl" \
  "${STUDENTS[@]}" --images /data/openimages/feed --md "$R/report.md" --note "${NOTE:-}" > /dev/null
echo "done: $DATA/student/runs/$RUN (report.md, run.json, coreml/export.json, timings.txt)" >&2
