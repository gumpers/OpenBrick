#!/bin/sh
# The photo key's session log: the DINOv2-S model for a Debug build on
# a test phone, and the logs back afterwards. The model never ships and isn't committed.
#
#   scripts/photo-key-session-model.sh build [EXPORT_DIR]   # convert and compile into .build/dinov2
#   scripts/photo-key-session-model.sh install DEVICE       # copy it into the Debug build's Documents
#   scripts/photo-key-session-model.sh pull DEVICE          # copy the session logs (scores only) back
#
# DEVICE is a device identifier from `xcrun devicectl list devices`. EXPORT_DIR (optional) is a
# harness export (scripts/photo-key-measure.sh --export DIR) to check Core ML against PyTorch on.
set -eu
cd "$(dirname "$0")/.."
bundle=dev.openbrick.still.phone-protection
out=.build/dinov2
venv=.build/dinov2-venv

case "${1:-}" in
build)
  if [ ! -x "$venv/bin/python" ]; then
    python3 -m venv "$venv"
    "$venv/bin/pip" install -q --upgrade pip
    # coremltools 9.0 converts with torch 2.7 and numpy 1.x; newer ones break its converter.
    "$venv/bin/pip" install -q "torch==2.7.0" "torchvision==0.22.0" "timm==1.0.31" "coremltools==9.0" "numpy<2" pillow
  fi
  if [ -n "${2:-}" ]; then
    "$venv/bin/python" Tools/PhotoKeyMatcherEval/dinov2_coreml.py "$out" --export "$2"
  else
    "$venv/bin/python" Tools/PhotoKeyMatcherEval/dinov2_coreml.py "$out"
  fi
  rm -rf "$out/DINOv2S.mlmodelc"
  xcrun coremlcompiler compile "$out/DINOv2S.mlpackage" "$out" >/dev/null
  echo "compiled $out/DINOv2S.mlmodelc"
  ;;
install)
  device=${2:?device identifier}
  [ -d "$out/DINOv2S.mlmodelc" ] || { echo "run: $0 build" >&2; exit 1; }
  xcrun devicectl device copy to --device "$device" --domain-type appDataContainer --domain-identifier "$bundle" \
    --source "$out/DINOv2S.mlmodelc" --destination Documents/PhotoKeySession/DINOv2S.mlmodelc
  ;;
pull)
  device=${2:?device identifier}
  dest=reports/photo-key/session/$(date +%Y-%m-%d)
  mkdir -p "$dest"
  # Only the .jsonl logs: scores, never an image.
  xcrun devicectl device copy from --device "$device" --domain-type appDataContainer --domain-identifier "$bundle" \
    --source Documents/PhotoKeySession --destination "$dest/raw"
  find "$dest/raw" -name 'session-*.jsonl' -exec mv {} "$dest/" \;
  rm -rf "$dest/raw"
  ls "$dest"
  ;;
*)
  sed -n '2,11p' "$0"; exit 1 ;;
esac
