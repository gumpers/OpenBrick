#!/bin/sh
# Prepare a self-hosted Still development install; signing is opt-in and never provisions or installs.
set -eu
umask 077
cd "$(dirname "$0")/.."

SERVER_URL="http://127.0.0.1:8080"
BUNDLE_ID="dev.openbrick.still.phone-protection"
START=0
BUILD_NATIVE_MODE=none
for arg in "$@"; do
  case "$arg" in
    --server-url=*) SERVER_URL=${arg#*=} ;;
    --bundle-id=*) BUNDLE_ID=${arg#*=} ;;
    --start) START=1 ;;
    --build-native) BUILD_NATIVE_MODE=unsigned ;;
    --build-native-signed) BUILD_NATIVE_MODE=signed ;;
    --help)
      cat <<USAGE
Usage: scripts/setup-local.sh [--server-url=URL] [--bundle-id=ID] [--start] [--build-native|--build-native-signed]

Builds local Still tools and creates a local PIR dataset and service config.
--build-native builds unsigned targets; --build-native-signed uses existing signing credentials
without provisioning updates. Supply an iPhone-reachable URL, for example
http://my-mac.local:8080, for a Debug build. Nothing is installed or activated.
USAGE
      exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

case "$SERVER_URL" in
  http://*) ;;
  https://*) echo "This local service is HTTP for Debug builds; use a separately self-hosted HTTPS endpoint for Release." >&2; exit 2 ;;
  *) echo "Use an http:// server URL" >&2; exit 2 ;;
esac
command -v swift >/dev/null || { echo "Swift 6 is required (install Xcode on macOS)." >&2; exit 1; }
command -v python3 >/dev/null || { echo "Python 3 is required." >&2; exit 1; }
SERVER_HOST=$(python3 - "$SERVER_URL" <<'PY'
import sys
from urllib.parse import urlsplit
url = urlsplit(sys.argv[1])
print(url.hostname)
PY
)
PORT=$(python3 - "$SERVER_URL" <<'PY'
import sys
from urllib.parse import urlsplit
url = urlsplit(sys.argv[1])
if not url.hostname or url.username or url.password or url.query or url.fragment or url.path not in ('', '/') or url.port is None:
    raise SystemExit('Use an http:// host URL with an explicit port and no path or credentials')
print(url.port)
PY
)

mkdir -p .build/still-local
OUT=$(mktemp -d "$PWD/.build/still-local/run-XXXXXX")
PIR_BUILD="$PWD/.build/pir-local"
DATASET="$OUT/dataset"

swift build --disable-sandbox --scratch-path .build/spm-local --product stillctl
swift build --package-path Vendor/ApplePIR --scratch-path "$PIR_BUILD" --build-system native --disable-sandbox --force-resolved-versions -c release --product PIRService --jobs 6
swift build --package-path Vendor/ApplePIR --scratch-path "$PIR_BUILD" --build-system native --disable-sandbox --force-resolved-versions -c release --product PIRProcessDatabase --jobs 6

.build/spm-local/out/Products/Debug/stillctl dataset "$DATASET" --server "$SERVER_URL" --bundle-id "$BUNDLE_ID"
(cd "$DATASET" && "$PIR_BUILD/release/PIRProcessDatabase" url-config.json)

TOKEN=$(python3 - <<'PY'
import secrets
print(secrets.token_urlsafe(24))
PY
)
export SERVER_URL BUNDLE_ID TOKEN OUT DATASET
python3 - <<'PY'
import json, os
out = os.environ['OUT']
dataset = os.environ['DATASET']
with open(os.path.join(out, 'service-config.json'), 'w') as f:
    config = json.load(open(os.path.join(dataset, 'url-config.json')))
    json.dump({'tokens': [os.environ['TOKEN']], 'issuerRequestUri': os.environ['SERVER_URL'].rstrip('/') + '/issue', 'usecases': [{'fileStem': os.path.join(dataset, 'url'), 'shardCount': int(config['sharding']['shardCount']), 'name': os.environ['BUNDLE_ID'] + '.url.filtering'}]}, f, indent=2)
with open(os.path.join(out, 'user-token.txt'), 'w') as f:
    f.write(os.environ['TOKEN'] + '\n')
PY

if [ "$BUILD_NATIVE_MODE" != none ]; then
  if command -v xcodebuild >/dev/null 2>&1; then
    PROJECT="Native/StillLocal-$(basename "$OUT").xcodeproj"
    INFO="$OUT/PhoneHost-Info.plist"
    python3 - "$INFO" "$SERVER_URL" <<'PY'
import plistlib, sys
from pathlib import Path
info_path, server = Path(sys.argv[1]), sys.argv[2]
with open("Native/Signing/PhoneHost-Info.plist", "rb") as source:
    info = plistlib.load(source)
info["NSPIRConfiguration"] = {"PIRServerURL": server, "PrivacyPassIssuerURL": server}
with open(info_path, "wb") as destination:
    plistlib.dump(info, destination, sort_keys=True)
PY
    STILL_XCODE_PROJECT="$PROJECT" STILL_URL_DATA_PATH="$DATASET" STILL_PHONE_INFO_PLIST="$INFO" scripts/build-protection.sh mac "$BUILD_NATIVE_MODE"
    STILL_XCODE_PROJECT="$PROJECT" STILL_URL_DATA_PATH="$DATASET" STILL_PHONE_INFO_PLIST="$INFO" scripts/build-protection.sh iphone "$BUILD_NATIVE_MODE"
    printf '%s\n' "Generated Xcode project: $PROJECT" "Matching URL artifacts: $DATASET" "Generated phone plist: $INFO"
  else
    echo "xcodebuild is unavailable; skipped native targets (install Xcode on macOS)." >&2
  fi
fi

printf '%s\n' "Local Still host prepared in $OUT" "Service URL: $SERVER_URL" "Phone token saved in $OUT/user-token.txt; enter it in Crossed."
if [ "$START" -eq 1 ]; then
  "$PIR_BUILD/release/PIRService" --hostname "$SERVER_HOST" --port "$PORT" "$OUT/service-config.json"
else
  printf '%s\n' "Start it with: $PIR_BUILD/release/PIRService --hostname $SERVER_HOST --port $PORT $OUT/service-config.json"
fi
