#!/usr/bin/env bash
# Build an iOS configuration profile that installs ONLY the CA certificate
# (not the private key). Output goes to state/ca/StillMediaCheckpointCA.mobileconfig
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CRT="$ROOT/state/ca/ca.crt"
OUT="$ROOT/state/ca/StillMediaCheckpointCA.mobileconfig"

if [[ ! -f "$CRT" ]]; then
  echo "missing $CRT — run generate-ca.sh first" >&2
  exit 1
fi

B64="$(openssl x509 -in "$CRT" -outform DER | base64 | tr -d '\n')"
# uuidgen is not always installed on minimal WSL images.
if command -v uuidgen >/dev/null 2>&1; then
  UUID1="$(uuidgen | tr '[:upper:]' '[:lower:]')"
  UUID2="$(uuidgen | tr '[:upper:]' '[:lower:]')"
elif [[ -r /proc/sys/kernel/random/uuid ]]; then
  UUID1="$(tr '[:upper:]' '[:lower:]' </proc/sys/kernel/random/uuid)"
  UUID2="$(tr '[:upper:]' '[:lower:]' </proc/sys/kernel/random/uuid)"
else
  UUID1="$(openssl rand -hex 16 | sed 's/^\(........\)\(....\)\(....\)\(....\)\(............\)$/\1-\2-\3-\4-\5/')"
  UUID2="$(openssl rand -hex 16 | sed 's/^\(........\)\(....\)\(....\)\(....\)\(............\)$/\1-\2-\3-\4-\5/')"
fi
FP="$(openssl x509 -in "$CRT" -noout -fingerprint -sha256 | awk -F= '{print $2}')"

cat > "$OUT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>PayloadContent</key>
  <array>
    <dict>
      <key>PayloadCertificateFileName</key>
      <string>StillMediaCheckpointCA.cer</string>
      <key>PayloadContent</key>
      <data>${B64}</data>
      <key>PayloadDescription</key>
      <string>Name-constrained CA for X and Instagram media hosts (twimg.com, cdninstagram.com, fbcdn.net) used by Still.</string>
      <key>PayloadDisplayName</key>
      <string>Still Media Checkpoint CA</string>
      <key>PayloadIdentifier</key>
      <string>app.still.media-checkpoint.ca</string>
      <key>PayloadType</key>
      <string>com.apple.security.root</string>
      <key>PayloadUUID</key>
      <string>${UUID1}</string>
      <key>PayloadVersion</key>
      <integer>1</integer>
    </dict>
  </array>
  <key>PayloadDisplayName</key>
  <string>Still Media Checkpoint</string>
  <key>PayloadIdentifier</key>
  <string>app.still.media-checkpoint</string>
  <key>PayloadRemovalDisallowed</key>
  <false/>
  <key>PayloadType</key>
  <string>Configuration</string>
  <key>PayloadUUID</key>
  <string>${UUID2}</string>
  <key>PayloadVersion</key>
  <integer>1</integer>
  <key>PayloadDescription</key>
  <string>Trust Still's name-constrained CA (twimg.com, cdninstagram.com, fbcdn.net only). SHA256 ${FP}. After install: Settings → General → About → Certificate Trust Settings → enable full trust.</string>
</dict>
</plist>
EOF

chmod 644 "$OUT"
echo "Wrote $OUT"
echo "Fingerprint: $FP"
echo "AirDrop/serve this profile to the iPhone. Then enable Full Trust for the cert."
