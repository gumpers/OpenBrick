#!/bin/sh
# Rebuild the checked-in URL-filter Bloom binary and manifest from the bundled category pack and
# the default Policy(). macOS only: stillctl needs StillCore (CryptoKit).
# Used by .github/workflows/url-dataset.yml; safe to run locally. Never enables a filter.
#
# STILL_PIR_SERVER_URL / STILL_PIR_ISSUER_URL default to reserved .invalid placeholders, which the
# app refuses to activate against. Set them (as repository variables) once a domain is chosen.
# STILL_URL_DATASET_VALID_DAYS (default 45) must stay well above the CI floor in
# scripts/check-url-manifest.py (14 days) so a weekly rebuild always clears it.
set -eu
cd "$(dirname "$0")/.."
server="${STILL_PIR_SERVER_URL:-https://configure-before-release.invalid}"
issuer="${STILL_PIR_ISSUER_URL:-https://issuer.configure-before-release.invalid}"
days="${STILL_URL_DATASET_VALID_DAYS:-45}"
out=".build/url-dataset"
rm -rf "$out"
swift run -c release stillctl dataset "$out" --server "$server" --issuer "$issuer" --valid-days "$days"
cp "$out/url-prefilter.json" "$out/prefilter.bin" Native/URLData/
python3 scripts/check-url-manifest.py
