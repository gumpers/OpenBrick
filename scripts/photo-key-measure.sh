#!/bin/sh
# Photo key measurement (docs/PHOTO-KEY.md, "Measurement"). Builds Tools/PhotoKeyHarness with the
# same StillCore photo-key files the app uses, renders the fixed synthetic test set and writes
# reports/photo-key/results.json and RESULTS.md. macOS only (SceneKit and Vision). 4-13 minutes.
#
#   scripts/photo-key-measure.sh                  # the full set
#   scripts/photo-key-measure.sh --things 6       # a quick look
#   scripts/photo-key-measure.sh --samples DIR    # also save the first frames of the first 4 things
set -eu
cd "$(dirname "$0")/.."
out=.build/photo-key-harness
mkdir -p "$out"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/current-clang"
swiftc -O -swift-version 5 -module-name PhotoKeyHarness \
  Sources/StillCore/PhotoKey.swift Sources/StillCore/PhotoKeyVision.swift \
  Sources/StillCore/PhotoKeySession.swift Sources/StillCore/PhotoKeySessionDINO.swift \
  Tools/PhotoKeyHarness/Scenes.swift Tools/PhotoKeyHarness/Capture.swift Tools/PhotoKeyHarness/main.swift \
  -o "$out/harness"
"$out/harness" "$@"
