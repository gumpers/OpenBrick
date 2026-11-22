#!/usr/bin/env bash
# Encrypted backup of what cannot be recreated: the CA (key included), the
# appliance config, and the Tailscale node identity.
#
#   ./scripts/backup.sh [OUTDIR]     default OUTDIR: state/backups
#
# Passphrase: prompted twice (never echoed), or read from the file named by
# STILL_BACKUP_PASSPHRASE_FILE for unattended runs. It is never logged or
# stored. Without it the backup is useless, including to us.
#
# Not included: state/cache (verdict hashes, rebuildable), state/mitmproxy
# (leaf certs and a key copy, regenerated from state/ca at start).
#
# Encryption: openssl enc AES-256-CBC, PBKDF2 600k iterations, plus a
# SHA-256 sidecar to detect corruption. Not authenticated encryption; a
# move to age is planned once it is available on the target images.
set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUTDIR="${1:-state/backups}"
mkdir -p "$OUTDIR"

PARTS=()
for p in state/ca state/config state/tailscale state/node-ipv4; do
  [[ -e "$p" ]] || continue
  if [[ ! -r "$p" ]] || { [[ -d "$p" ]] && find "$p" ! -readable -print -quit | grep -q .; }; then
    echo "warning: $p has unreadable files (owned by root?); skipped." >&2
    [[ "$p" == state/tailscale ]] && echo "         Restoring without it means re-approving the Tailscale node." >&2
    continue
  fi
  PARTS+=("$p")
done
[[ -f state/ca/ca.key ]] || { echo "no CA in state/ca; nothing worth backing up yet" >&2; exit 1; }

if [[ -n "${STILL_BACKUP_PASSPHRASE_FILE:-}" ]]; then
  PASS="$(cat "$STILL_BACKUP_PASSPHRASE_FILE")"
else
  read -r -s -p "Backup passphrase: " PASS; echo
  read -r -s -p "Again: " PASS2; echo
  [[ "$PASS" == "$PASS2" ]] || { echo "passphrases differ" >&2; exit 1; }
  unset PASS2
fi
[[ ${#PASS} -ge 12 ]] || { echo "passphrase must be at least 12 characters" >&2; exit 1; }
export PASS

OUT="$OUTDIR/still-$(date +%Y%m%d-%H%M%S).tar.enc"
tar -cf - "${PARTS[@]}" | openssl enc -aes-256-cbc -pbkdf2 -iter 600000 -salt -pass env:PASS -out "$OUT"
unset PASS
( cd "$(dirname "$OUT")" && sha256sum "$(basename "$OUT")" > "$(basename "$OUT").sha256" )
chmod 600 "$OUT" "$OUT.sha256"
echo "Wrote $OUT ($(du -h "$OUT" | cut -f1)); contains: ${PARTS[*]}"
echo "Copy it (and the .sha256) somewhere off this box. Keep the passphrase separately."
