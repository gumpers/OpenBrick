#!/usr/bin/env bash
# Real signatures and negative cases, using throwaway keys in a temporary directory.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
openssl ecparam -name prime256v1 -genkey -noout -out "$tmp/key.pem"
openssl ecparam -name prime256v1 -genkey -noout -out "$tmp/wrong-key.pem"
"$root/scripts/publish-data.sh" "$tmp/key.pem" 1 "$tmp/out"
openssl pkey -in "$tmp/key.pem" -pubout -out "$tmp/out/public.pem" 2>/dev/null
openssl pkey -in "$tmp/wrong-key.pem" -pubout -out "$tmp/out/wrong-public.pem" 2>/dev/null
openssl dgst -sha256 -verify "$tmp/out/public.pem" -signature "$tmp/out/manifest.sig" "$tmp/out/manifest.json"
docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -e STILL_DATA_OUT=/out \
    -v "$root":/w -w /w -v "$tmp/out":/out:ro swift:6.2 swift test --filter StillDataTests.OpenSSLTests
printf '%s\n' 'data: OpenSSL signature round-trip and negative checks passed'
