#!/bin/sh
# Run on the Mac. Build or archive the App Store v1 product (scheme Crossed), then check the bundle.
# This script never uploads, never submits and never changes anything in App Store Connect.
# The upload is one command run by hand after the maintainer's go-ahead
# (docs/APP-STORE-RELEASE.md).
set -eu
cd "$(dirname "$0")/.."
TASK_MODE="${1:-}"
TASK_VERSION="${2:-1.0.0}"
# Build numbers must rise with every upload. The default is the UTC date and the second of that day,
# YYYYMMDD.SSSSS (for example 20261117.53999): it always rises, and each part fits in 32 bits.
TASK_NOW=$(date -u +%s)
TASK_BUILD="${3:-$(date -u -r "$TASK_NOW" +%Y%m%d).$((TASK_NOW % 86400))}"
TASK_OUT=.build/app-store
case "$TASK_MODE" in
 compile|simulator|archive) ;;
 *) echo 'Use: scripts/archive-app-store.sh compile|simulator|archive [version] [build]. The build defaults to the UTC time (YYYYMMDD.seconds of the day, UTC). None of them uploads.' >&2; exit 2 ;;
esac
if [ "$TASK_MODE" = archive ]; then
 # The About screen links to the hosted privacy policy (Guideline 5.1.1(i)). Pass it on the command
 # line, not in an xcconfig, where // starts a comment.
 case "${CROSSED_PRIVACY_POLICY_URL:-}" in
  https://*) ;;
  *) echo 'Set CROSSED_PRIVACY_POLICY_URL to the hosted https privacy policy before archiving.' >&2; exit 2 ;;
 esac
fi
# The icon set is checked first: an alpha channel in the 1024 px icon is an upload rejection.
python3 scripts/check-app-icon.py
python3 scripts/generate_xcode.py
case "$TASK_MODE" in
 compile)
  # Unsigned compile pass for a real iPhone. No signing, no provisioning, nothing leaves the Mac.
  xcodebuild -project Native/Still.xcodeproj -scheme Crossed -configuration Release \
   -destination 'generic/platform=iOS' -derivedDataPath "$TASK_OUT/compile" \
   MARKETING_VERSION="$TASK_VERSION" CURRENT_PROJECT_VERSION="$TASK_BUILD" CODE_SIGNING_ALLOWED=NO build
  python3 scripts/check-app-store-bundle.py "$TASK_OUT/compile/Build/Products/Release-iphoneos/Crossed.app" \
   --version "$TASK_VERSION" --build "$TASK_BUILD"
  python3 scripts/check-bundle-versions.py "$TASK_OUT/compile/Build/Products/Release-iphoneos/Crossed.app" \
   --version "$TASK_VERSION" --build "$TASK_BUILD" ;;
 simulator)
  # Simulator build for the screenshots (scripts/capture-simulator.py --store). Simulator signing is local.
  xcodebuild -project Native/Still.xcodeproj -scheme Crossed -configuration Debug \
   -destination 'generic/platform=iOS Simulator' -derivedDataPath "$TASK_OUT/simulator" \
   MARKETING_VERSION="$TASK_VERSION" CURRENT_PROJECT_VERSION="$TASK_BUILD" build
  python3 scripts/check-app-store-bundle.py "$TASK_OUT/simulator/Build/Products/Debug-iphonesimulator/Crossed.app" \
   --version "$TASK_VERSION" --build "$TASK_BUILD" ;;
 archive)
  # Signed archive. -allowProvisioningUpdates lets Xcode create or refresh the team's profiles for
  # the two identifiers. It needs the maintainer's Apple ID signed in to Xcode on this Mac.
  TASK_ARCHIVE="$TASK_OUT/Crossed-$TASK_VERSION-$TASK_BUILD.xcarchive"
  # A build number can only be uploaded once; never overwrite an archive that already used it.
  if [ -e "$TASK_ARCHIVE" ]; then echo "$TASK_ARCHIVE already exists. Use a new build number." >&2; exit 2; fi
  xcodebuild -project Native/Still.xcodeproj -scheme Crossed -configuration Release \
   -destination 'generic/platform=iOS' -archivePath "$TASK_ARCHIVE" \
   MARKETING_VERSION="$TASK_VERSION" CURRENT_PROJECT_VERSION="$TASK_BUILD" \
   CROSSED_PRIVACY_POLICY_URL="$CROSSED_PRIVACY_POLICY_URL" -allowProvisioningUpdates archive
  python3 scripts/check-app-store-bundle.py "$TASK_ARCHIVE/Products/Applications/Crossed.app" \
   --version "$TASK_VERSION" --build "$TASK_BUILD" --signed
  python3 scripts/check-bundle-versions.py "$TASK_ARCHIVE/Products/Applications/Crossed.app" \
   --version "$TASK_VERSION" --build "$TASK_BUILD"
  echo "Archive ready: $TASK_ARCHIVE. Nothing was uploaded." ;;
esac
