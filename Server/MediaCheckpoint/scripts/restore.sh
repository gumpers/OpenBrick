#!/usr/bin/env bash
# Restore a backup made by backup.sh onto a fresh box (or a wiped state/).
#
#   ./scripts/restore.sh still-YYYYmmdd-HHMMSS.tar.enc
#
# Refuses to overwrite an existing CA or appliance config. Checks the
# archive lists only state/ca, state/config, state/tailscale and
# state/node-ipv4 (no absolute paths, no ..) before extracting anything.
set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FILE="${1:-}"
[[ -f "$FILE" ]] || { echo "usage: restore.sh BACKUP.tar.enc" >&2; exit 2; }
FILE="$(cd "$(dirname "$FILE")" && pwd)/$(basename "$FILE")"
cd "$ROOT"
for p in state/ca/ca.key state/config/appliance.json; do
  [[ ! -e "$p" ]] || { echo "refusing: $p already exists (move state/ aside first)" >&2; exit 1; }
done
if [[ -f "$FILE.sha256" ]]; then
  ( cd "$(dirname "$FILE")" && sha256sum -c --quiet "$(basename "$FILE").sha256" ) \
    || { echo "checksum mismatch: backup is corrupt" >&2; exit 1; }
fi

if [[ -n "${STILL_BACKUP_PASSPHRASE_FILE:-}" ]]; then
  PASS="$(cat "$STILL_BACKUP_PASSPHRASE_FILE")"
else
  read -r -s -p "Backup passphrase: " PASS; echo
fi
export PASS
decrypt() { openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -pass env:PASS -in "$FILE"; }

LIST="$(decrypt | tar -tf -)" || { echo "cannot decrypt (wrong passphrase?)" >&2; exit 1; }
while IFS= read -r m; do
  case "$m" in
    /*|*..*) echo "refusing: unsafe path in archive: $m" >&2; exit 1 ;;
    state/ca|state/ca/*|state/config|state/config/*|state/tailscale|state/tailscale/*|state/node-ipv4) ;;
    *) echo "refusing: unexpected path in archive: $m" >&2; exit 1 ;;
  esac
done <<<"$LIST"

mkdir -p state
decrypt | tar -xf - --no-same-owner
unset PASS
chmod 700 state/ca
chmod 600 state/ca/ca.key
echo "Restored: $(echo "$LIST" | cut -d/ -f1-2 | sort -u | tr '\n' ' ')"
echo "Next: ./scripts/up.sh. Devices keep working with no new profile (same CA)."
