#!/bin/sh
# The brick-wall drawing must compile on its own, so a widget or Live Activity extension can use it
# without the app: BrickWallView.swift, plus StillCore's BrickWall.swift when the extension doesn't
# link StillCore (STILL_BRICK_WALL_STANDALONE). This type-checks exactly those two files as an iOS
# app extension and for macOS. It builds nothing and writes nothing. Needs Xcode.
set -eu
cd "$(dirname "$0")/.."
if ! command -v xcrun >/dev/null 2>&1; then
  echo "check-brick-wall-standalone: skipped, xcrun not found (needs macOS with Xcode)"
  exit 0
fi
files="Sources/StillCore/BrickWall.swift Sources/StillApp/BrickWallView.swift"
# shellcheck disable=SC2086
xcrun swiftc -typecheck -swift-version 5 -D STILL_BRICK_WALL_STANDALONE -application-extension \
  -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -target arm64-apple-ios17.0 $files
# shellcheck disable=SC2086
xcrun swiftc -typecheck -swift-version 5 -D STILL_BRICK_WALL_STANDALONE \
  -sdk "$(xcrun --sdk macosx --show-sdk-path)" -target arm64-apple-macos14.0 $files
echo "The brick-wall drawing compiles on its own (iOS app extension and macOS)."
