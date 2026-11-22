#!/usr/bin/env bash
# Render CoreDNS config with the still-media node's current tailnet IPv4.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATE="$ROOT/dns/Corefile.template"
OUTDIR="$ROOT/state/dns"
OUT="$OUTDIR/Corefile"

IPV4="${1:-}"
if [[ -z "$IPV4" ]]; then
  echo "usage: $0 <tailnet-ipv4>" >&2
  exit 2
fi

# Basic sanity: Tailscale CGNAT.
if [[ ! "$IPV4" =~ ^100\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "refusing non-tailnet IPv4: $IPV4" >&2
  exit 1
fi

mkdir -p "$OUTDIR"
sed "s/__NODE_IPV4__/${IPV4}/g" "$TEMPLATE" > "$OUT"
echo "Wrote $OUT (A → $IPV4)"
