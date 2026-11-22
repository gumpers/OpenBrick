#!/bin/sh
# Run on the Mac. Build or archive StillPhoneProtection (the full OpenBrick phone app with its
# URL-filter, DeviceActivity monitor and media-tunnel extensions) for an internal TestFlight build,
# then check that the app and every extension carry the same version and build.
# This script never uploads and never submits. The upload is a separate, manual step after
# the maintainer's go-ahead.
set -eu
cd "$(dirname "$0")/.."
TASK_MODE="${1:-}"
TASK_VERSION="${2:-0.2.0}"
# Build numbers must rise with every upload. The default is the UTC date and the second of that day,
# YYYYMMDD.SSSSS (for example 20261117.53999): it always rises, and each part fits in 32 bits.
TASK_NOW=$(date -u +%s)
TASK_BUILD="${3:-$(date -u -r "$TASK_NOW" +%Y%m%d).$((TASK_NOW % 86400))}"
TASK_OUT=.build/phone-release
case "$TASK_MODE" in
 compile|archive) ;;
 *) echo 'Use: scripts/archive-phone.sh compile|archive [version] [build]. The build defaults to the UTC time (YYYYMMDD.seconds of the day, UTC). Neither uploads.' >&2; exit 2 ;;
esac
python3 scripts/generate_xcode.py
case "$TASK_MODE" in
 compile)
  # Unsigned Release compile for a real iPhone. No signing, no provisioning, nothing leaves the Mac.
  xcodebuild -project Native/Still.xcodeproj -scheme StillPhoneProtection -configuration Release \
   -destination 'generic/platform=iOS' -derivedDataPath "$TASK_OUT/compile" \
   MARKETING_VERSION="$TASK_VERSION" CURRENT_PROJECT_VERSION="$TASK_BUILD" CODE_SIGNING_ALLOWED=NO build
  python3 scripts/check-bundle-versions.py "$TASK_OUT/compile/Build/Products/Release-iphoneos/StillPhoneProtection.app" \
   --version "$TASK_VERSION" --build "$TASK_BUILD" ;;
 archive)
  # Signed archive. -allowProvisioningUpdates lets Xcode create distribution profiles, a provisioning
  # change that needs the maintainer's OK the first time.
  TASK_ARCHIVE="$TASK_OUT/StillPhoneProtection-$TASK_VERSION-$TASK_BUILD.xcarchive"
  # A build number can only be uploaded once; never overwrite an archive that already used it.
  if [ -e "$TASK_ARCHIVE" ]; then echo "$TASK_ARCHIVE already exists. Use a new build number." >&2; exit 2; fi
  xcodebuild -project Native/Still.xcodeproj -scheme StillPhoneProtection -configuration Release \
   -destination 'generic/platform=iOS' -archivePath "$TASK_ARCHIVE" \
   MARKETING_VERSION="$TASK_VERSION" CURRENT_PROJECT_VERSION="$TASK_BUILD" -allowProvisioningUpdates archive
  python3 scripts/check-bundle-versions.py "$TASK_ARCHIVE/Products/Applications/StillPhoneProtection.app" \
   --version "$TASK_VERSION" --build "$TASK_BUILD"
  echo "Archive ready: $TASK_ARCHIVE. Nothing was uploaded." ;;
esac
