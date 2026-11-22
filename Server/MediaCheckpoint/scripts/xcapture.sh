#!/usr/bin/env bash
# The X evaluation capture's switch. Run from Server/MediaCheckpoint on the PC that runs the
# checkpoint.
#
#   scripts/xcapture.sh status              on/off, items, bytes, cap, oldest age, last retention run
#   scripts/xcapture.sh on                  recreate the checkpoint with docker-compose.xcapture.yml
#   scripts/xcapture.sh off                 recreate it without; captured data is left to retention
#   scripts/xcapture.sh purge --yes         delete every captured item now (capture must be off)
#   scripts/xcapture.sh install-retention   install the hourly 30-day retention timer (user systemd)
#
# Data lives in XCAPTURE_HOST_DIR (default ~/.local/share/openbrick/still-xcapture), outside every git
# checkout, mode 0700. Nothing here prints file names.
set -euo pipefail
cd "$(dirname "$0")/.."
DIR="${XCAPTURE_HOST_DIR:-$HOME/.local/share/openbrick/still-xcapture}"
CONTAINER="${STILL_PROJECT:-still-media}-checkpoint"
RETAIN_HOME="$HOME/.local/share/still"
MAX_ITEMS=20000 MAX_BYTES=10737418240 RETENTION_DAYS=30

[[ "$DIR" = /* ]] || { echo "XCAPTURE_HOST_DIR must be absolute" >&2; exit 2; }
if git -C "$(dirname "$DIR")" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "refusing: $DIR is inside a git checkout" >&2; exit 2
fi

base_files() {
  local files
  files="$(grep -E '^COMPOSE_FILE=' .env 2>/dev/null | tail -1 | cut -d= -f2- || true)"
  echo "${files:-docker-compose.yml}"
}

is_on() {
  docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$CONTAINER" 2>/dev/null | grep -q '^XCAPTURE_DIR='
}

status() {
  local state=off
  is_on && state=on
  if [[ -d "$DIR" ]]; then
    python3 scripts/xcapture_retention.py --dir "$DIR" --status | python3 -c "
import json, sys
s = json.load(sys.stdin)
s['capture'] = '$state'
s['capped'] = s['items'] >= $MAX_ITEMS or s['bytes'] >= $MAX_BYTES
s['caps'] = {'items': $MAX_ITEMS, 'bytes': $MAX_BYTES}
s['retention_days'] = $RETENTION_DAYS
print(json.dumps(s))"
  else
    echo "{\"capture\": \"$state\", \"items\": 0, \"folder\": \"absent\"}"
  fi
}

case "${1:-status}" in
  status) status ;;
  on)
    mkdir -p "$DIR" && chmod 700 "$DIR"
    XCAPTURE_HOST_DIR="$DIR" XCAPTURE_OWNER="$(id -u):$(id -g)" COMPOSE_FILE="$(base_files):docker-compose.xcapture.yml" \
      docker compose up -d --no-deps checkpoint
    status ;;
  off)
    COMPOSE_FILE="$(base_files)" docker compose up -d --no-deps checkpoint
    status ;;
  purge)
    [[ "${2:-}" == "--yes" ]] || { echo "purge deletes every captured item now; run: $0 purge --yes" >&2; exit 2; }
    if is_on; then echo "refusing to purge while capture is on; run $0 off first" >&2; exit 2; fi
    python3 scripts/xcapture_retention.py --dir "$DIR" --purge --yes ;;
  install-retention)
    mkdir -p "$RETAIN_HOME" "$HOME/.config/systemd/user"
    install -m 0755 scripts/xcapture_retention.py "$RETAIN_HOME/xcapture_retention.py"
    sed "s#@DIR@#$DIR#g" scripts/systemd/still-xcapture-retention.service > "$HOME/.config/systemd/user/still-xcapture-retention.service"
    cp scripts/systemd/still-xcapture-retention.timer "$HOME/.config/systemd/user/"
    systemctl --user daemon-reload
    systemctl --user enable --now still-xcapture-retention.timer
    systemctl --user list-timers still-xcapture-retention.timer --no-pager ;;
  *) echo "usage: $0 status|on|off|purge --yes|install-retention" >&2; exit 2 ;;
esac
