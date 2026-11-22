#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/current-clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/current-modules"
swift build --disable-sandbox --scratch-path .build/spm-current
python3 scripts/generate_xcode.py
xcodebuild -project Native/Still.xcodeproj -scheme Still -configuration Debug -destination 'generic/platform=macOS' -derivedDataPath .build/native-current CODE_SIGNING_ALLOWED=NO ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES build
