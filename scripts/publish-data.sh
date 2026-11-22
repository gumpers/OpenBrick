#!/usr/bin/env bash
# Build a local signed bundle. The output directory must not already exist.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ $# -lt 1 || $# -gt 3 ]]; then
    echo "Usage: $0 P256_PRIVATE_KEY [SEQUENCE] [OUTPUT_DIR]" >&2
    exit 2
fi
key="$1"
sequence="${2:-1}"
out="${3:-out}"
[[ "$sequence" =~ ^[1-9][0-9]*$ ]] || { echo "Sequence must be a positive integer" >&2; exit 2; }
[[ -f "$key" ]] || { echo "Signing key not found" >&2; exit 2; }
# Inspect only the public key, never print or copy private key material.
openssl pkey -in "$key" -pubout 2>/dev/null | openssl pkey -pubin -text -noout 2>/dev/null | grep -q 'ASN1 OID: prime256v1' || {
    echo "Signing key must be an unencrypted P-256 EC private key" >&2; exit 2;
}
mkdir "$out" || { echo "Output directory must not already exist: $out" >&2; exit 1; }
cp "$root/data/media-hosts.json" "$out/media-hosts.json"
cp "$root/Native/URLData/url-prefilter.json" "$out/url-prefilter.json"
cp "$root/Native/URLData/prefilter.bin" "$out/prefilter.bin"
python3 - "$out" "$sequence" <<'PY'
import hashlib, json, pathlib, sys, time
out = pathlib.Path(sys.argv[1])
sequence = int(sys.argv[2])
if sequence > 2**64 - 1:
    raise SystemExit('Sequence exceeds UInt64')
files = [('media-hosts.json', 'application/json'), ('prefilter.bin', 'application/octet-stream'),
         ('url-prefilter.json', 'application/json')]
artifacts = []
for name, media_type in files:
    data = (out / name).read_bytes()
    artifacts.append({'name': name, 'size': len(data), 'sha256': hashlib.sha256(data).hexdigest(), 'mediaType': media_type})
now = int(time.time())
manifest = {'formatVersion': 1, 'sequence': sequence, 'createdAt': now,
            'expiresAt': now + 30 * 86400, 'artifacts': artifacts}
(out / 'manifest.json').write_bytes(json.dumps(manifest, sort_keys=True, separators=(',', ':'), ensure_ascii=False).encode('utf-8'))
PY
openssl dgst -sha256 -sign "$key" -out "$out/manifest.sig" "$out/manifest.json"
echo "Signed local data bundle: $out (sequence $sequence)"
