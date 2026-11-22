#!/bin/sh
# Build only. Never run, install, register a device, provision credentials or activate a filter.
set -eu
cd "$(dirname "$0")/.."
TASK_PLATFORM="${1:-mac}"
TASK_SIGNING="${2:-unsigned}"
case "$TASK_PLATFORM" in
 mac) TASK_SCHEME=StillMacProtection; TASK_DESTINATION='generic/platform=macOS'; TASK_ARCH="$(uname -m)" ;;
 iphone) TASK_SCHEME=StillPhoneProtection; TASK_DESTINATION='generic/platform=iOS'; TASK_ARCH=arm64 ;;
 *) echo 'Use: scripts/build-protection.sh mac|iphone unsigned|signed' >&2; exit 2 ;;
esac
case "$TASK_SIGNING" in
 unsigned) TASK_ALLOWED=NO ;;
 signed) TASK_ALLOWED=YES ;;
 *) echo 'Choose unsigned or signed. Neither option runs or activates the app.' >&2; exit 2 ;;
esac
if [ -n "${STILL_XCODE_PROJECT:-}" ]; then
 python3 scripts/generate_xcode.py --project-path "$STILL_XCODE_PROJECT"
 TASK_PROJECT="$STILL_XCODE_PROJECT"
else
 python3 scripts/generate_xcode.py
 TASK_PROJECT=Native/Still.xcodeproj
fi
xcodebuild -project "$TASK_PROJECT" -scheme "$TASK_SCHEME" -configuration Debug \
 -destination "$TASK_DESTINATION" -derivedDataPath ".build/signing-$TASK_PLATFORM-$TASK_SIGNING" \
 CODE_SIGNING_ALLOWED="$TASK_ALLOWED" ARCHS="$TASK_ARCH" ONLY_ACTIVE_ARCH=YES build
# Deliberately no -allowProvisioningUpdates/-allowProvisioningDeviceRegistration, open, Run, sudo or install.
