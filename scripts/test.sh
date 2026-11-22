#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/current-clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/current-modules"
swift test --disable-sandbox --scratch-path .build/spm-current
./scripts/check-brick-wall-standalone.sh
python3 scripts/integration.py
