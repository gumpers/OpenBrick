#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build/adapter-current
TASK_ARCH="$(uname -m)"
xcrun swiftc -D STILL_LOCAL_PIR_DEVELOPMENT -swift-version 6 -target "$TASK_ARCH-apple-macos26.0" \
  -module-cache-path "$PWD/.build/adapter-current/module-cache" \
  Sources/StillCore/PIRServiceEndpoint.swift \
  Native/Adapters/URLFilter/URLPrefilterArtifact.swift \
  Native/Adapters/Tests/ArtifactValidationTests.swift \
  -o .build/adapter-current/artifact-tests
.build/adapter-current/artifact-tests
xcrun --sdk iphoneos swiftc -swift-version 6 -target arm64-apple-ios26.0 \
  -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" \
  -module-cache-path "$PWD/.build/adapter-current/ios-cache" \
  -D STILL_LOCAL_PIR_DEVELOPMENT -parse-as-library -emit-library Sources/StillCore/PIRServiceEndpoint.swift Native/Adapters/URLFilter/URLPrefilterArtifact.swift \
  Native/Adapters/URLFilter/StillURLFilterControlProvider.swift \
  -o .build/adapter-current/StillURLProvider.dylib
xcrun swiftc -swift-version 6 -target "$TASK_ARCH-apple-macos26.0" \
  -module-cache-path "$PWD/.build/adapter-current/mac-cache" \
  -F "$PWD/.build/native-current/Build/Products/Debug" -framework StillCore \
  Native/Adapters/SharedPolicySnapshot.swift Native/Adapters/Mac/StillFilterDataProvider.swift \
  Native/Adapters/Mac/main.swift -o .build/adapter-current/StillMacFilter
# Do not execute StillMacFilter: its main enters system-extension mode.
plutil -lint Native/Adapters/Mac/Info.plist Native/Adapters/Mac/StillFilter.entitlements \
  Native/Adapters/Mac/StillHost.entitlements Native/Adapters/URLFilter/Info.plist \
  Native/Adapters/URLFilter/StillURLFilter.entitlements
printf '%s\n' 'Adapters compiled only. No extension installed, started, or enabled.'
