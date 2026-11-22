#!/bin/sh
# Local encrypted protocol acceptance. No account, persistent credential, profile or filter activation.
set -eu
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/current-clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/current-modules"
swift build --disable-sandbox --scratch-path .build/spm-current --product stillctl
for PRODUCT in PIRService PIRProcessDatabase; do
 swift build --package-path Vendor/ApplePIR --scratch-path .build/pir-current --build-system native --disable-sandbox --force-resolved-versions -c release --product "$PRODUCT" --jobs 6
done
TASK_DATASET="$PWD/Artifacts/PIRValidation-$(date +%Y%m%d-%H%M%S)"
if [ "${1:-}" = "--full" ]; then
 .build/spm-current/out/Products/Debug/stillctl dataset "$TASK_DATASET"
else
 .build/spm-current/out/Products/Debug/stillctl dataset "$TASK_DATASET" --fixtures
fi
TASK_PROCESSOR="$PWD/.build/pir-current/release/PIRProcessDatabase"
(cd "$TASK_DATASET" && "$TASK_PROCESSOR" url-config.json)
STILL_PIR_DATASET="$TASK_DATASET" swift test --package-path Vendor/ApplePIR --scratch-path .build/pir-current --build-system native --disable-sandbox --force-resolved-versions -c release --filter StillIntegrationTests --jobs 6
