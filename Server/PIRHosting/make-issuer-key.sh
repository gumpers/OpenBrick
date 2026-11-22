#!/bin/sh
# Make the Privacy Pass issuer key: RSA-2048, PEM, mode 0600. Prints only the path and the public
# key's SHA-256, never the key. Refuses to overwrite: replacing the key invalidates every issued token.
#   Server/PIRHosting/make-issuer-key.sh PATH
set -eu
OUT="${1:?usage: make-issuer-key.sh PATH}"
[ ! -e "$OUT" ] || { echo "$OUT exists. Rotating the issuer key is a deliberate step (README.md, Rollback)." >&2; exit 2; }
umask 077
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$OUT" 2>/dev/null
chmod 600 "$OUT"
printf 'Issuer key written to %s (0600). Public key SHA-256: %s\n' "$OUT" \
  "$(openssl pkey -in "$OUT" -pubout -outform DER 2>/dev/null | openssl dgst -sha256 -r | cut -d' ' -f1)"
