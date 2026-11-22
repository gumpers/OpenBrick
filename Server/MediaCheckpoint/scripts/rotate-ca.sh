#!/usr/bin/env bash
# Replace the CA (e.g. after widening ca/openssl-ca.cnf). The old CA and the
# mitmproxy leaf-cert cache are MOVED to state/previous-<timestamp>/, never
# deleted. Afterwards the new profile must be installed on every device.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
TS="$(date +%Y%m%d-%H%M%S)"
KEEP="state/previous-$TS"
mkdir -p "$KEEP"
chmod 700 "$KEEP"
if [[ -d state/ca ]]; then
  mv state/ca "$KEEP/ca"
  echo "moved old CA to $KEEP/ca"
fi
if [[ -d state/mitmproxy ]]; then
  mv state/mitmproxy "$KEEP/mitmproxy"
  echo "moved old leaf-cert cache to $KEEP/mitmproxy"
fi
mkdir -p state/ca state/mitmproxy
chmod 700 state/ca
./scripts/generate-ca.sh
if [[ -f state/config/appliance.json ]]; then
  ./scripts/stilladm.py profile
else
  ./scripts/make-mobileconfig.sh
fi
echo
echo "New CA minted. Re-run ./scripts/up.sh, then install the new profile on"
echo "the iPhone and the Mac (old profile can be removed afterwards)."
