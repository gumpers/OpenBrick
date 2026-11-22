#!/usr/bin/env bash
# Generate the name-constrained Still Media Checkpoint CA on the PC.
# The private key never leaves state/ca/ (mode 600). Do not print or copy it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CADIR="${CA_DIR:-$ROOT/state/ca}"
# stilladm.py renders a CA template from the appliance config (tighter name
# constraints); without one, the prototype's three-zone template is used.
CNF="${CA_CNF:-$ROOT/ca/openssl-ca.cnf}"
if [[ -z "${CA_CNF:-}" && -f "$ROOT/state/config/openssl-ca.cnf" ]]; then
  CNF="$ROOT/state/config/openssl-ca.cnf"
fi

mkdir -p "$CADIR"
chmod 700 "$CADIR"

if [[ -f "$CADIR/ca.key" || -f "$CADIR/ca.crt" ]]; then
  echo "CA already exists in $CADIR — refusing to overwrite."
  echo "Public cert fingerprint:"
  openssl x509 -in "$CADIR/ca.crt" -noout -fingerprint -sha256
  openssl x509 -in "$CADIR/ca.crt" -noout -ext nameConstraints,basicConstraints,keyUsage 2>/dev/null || true
  exit 0
fi

openssl genrsa -out "$CADIR/ca.key" 4096
chmod 600 "$CADIR/ca.key"

openssl req -new -x509 -days 825 -key "$CADIR/ca.key" \
  -out "$CADIR/ca.crt" -config "$CNF" -extensions v3_ca
chmod 644 "$CADIR/ca.crt"

# Public-only copies for phone profile / verification (never the key).
cp "$CADIR/ca.crt" "$CADIR/ca.pem"
chmod 644 "$CADIR/ca.pem"

echo "Generated name-constrained CA in $CADIR"
echo "SHA256 fingerprint:"
openssl x509 -in "$CADIR/ca.crt" -noout -fingerprint -sha256
echo "Extensions:"
openssl x509 -in "$CADIR/ca.crt" -noout -ext nameConstraints,basicConstraints,keyUsage
echo
echo "Install ONLY $CADIR/ca.crt (or ca.pem) on the iPhone/Mac as a trusted root."
echo "Never copy ca.key off this machine."
