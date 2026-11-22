#!/bin/sh
set -eu

CONFDIR="${MITMPROXY_CONFDIR:-/state/mitmproxy}"
CADIR="${CA_DIR:-/state/ca}"
mkdir -p "$CONFDIR"

# mitmproxy expects mitmproxy-ca.pem = private key + cert (PEM concatenated).
if [ ! -f "$CONFDIR/mitmproxy-ca.pem" ]; then
  if [ ! -f "$CADIR/ca.key" ] || [ ! -f "$CADIR/ca.crt" ]; then
    echo "still-media: missing CA at $CADIR (run scripts/generate-ca.sh on the PC first)" >&2
    exit 1
  fi
  cat "$CADIR/ca.key" "$CADIR/ca.crt" > "$CONFDIR/mitmproxy-ca.pem"
  chmod 600 "$CONFDIR/mitmproxy-ca.pem"
  # Public cert copy for tooling (no key).
  cp "$CADIR/ca.crt" "$CONFDIR/mitmproxy-ca-cert.pem"
  chmod 644 "$CONFDIR/mitmproxy-ca-cert.pem"
fi

if [ -z "${LISTEN_HOST:-}" ]; then
  if [ ! -s /state/node-ipv4 ]; then
    echo "still-media: /state/node-ipv4 missing (start via scripts/up.sh)" >&2
    exit 1
  fi
  LISTEN_HOST="$(tr -d ' \n' < /state/node-ipv4)"
fi
LISTEN_PORT="${LISTEN_PORT:-443}"

# Reverse mode: clients connect to our tailnet IP:443 with SNI of the media
# host (DNS hijack). Addon rewrites upstream host from SNI/Host.
# Upstream TLS to X is verified normally (no --ssl-insecure).
exec mitmdump \
  --mode "reverse:https://pbs.twimg.com@${LISTEN_PORT}" \
  --listen-host "$LISTEN_HOST" \
  --listen-port "$LISTEN_PORT" \
  --set "confdir=${CONFDIR}" \
  --set connection_strategy=lazy \
  --set upstream_cert=false \
  -s /app/addon.py \
  --set termlog_verbosity=info \
  --set flow_detail=0
