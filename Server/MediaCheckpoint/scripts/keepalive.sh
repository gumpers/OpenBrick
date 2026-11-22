#!/bin/sh
# Keep the live media checkpoint up on the WSL host.
#
# Windows starts this at logon and every 5 minutes (task "Still-WSL-Keepalive",
# plus a Startup-folder launcher). Each start also boots WSL Ubuntu if it was
# stopped. One copy holds a lock and loops. It checks the live containers every
# INTERVAL seconds and starts any that aren't running. Later starts see the lock
# and exit. Every check and restart attempt is logged.
#
#   keepalive.sh loop [trigger]   hold the lock and check forever (default)
#   keepalive.sh once [trigger]   one check, then exit
#
# No sudo: if Docker itself is down, it waits for systemd and logs.
# To stop it restarting containers, create ~/.config/still/keepalive.disabled.
# Installed copy: ~/.local/share/still/keepalive.sh (copied from this file).
set -u

MODE="${1:-loop}"
TRIGGER="${2:-manual}"
STATE_DIR="${STILL_KEEPALIVE_STATE:-$HOME/.local/state/still}"
LOG="$STATE_DIR/keepalive.log"
LOCK="$STATE_DIR/keepalive.lock"
PAUSE="$HOME/.config/still/keepalive.disabled"
INTERVAL="${STILL_KEEPALIVE_INTERVAL:-60}"
# Start order matters: dns and checkpoint share the tailscale container's network.
SERVICES="${STILL_KEEPALIVE_SERVICES:-still-media-tailscale still-media-dns still-media-classifier still-media-checkpoint}"

mkdir -p "$STATE_DIR"
log() { printf '%s pid=%s %s\n' "$(date -Is)" "$$" "$*" >> "$LOG"; }

trim_log() {
    if [ -f "$LOG" ] && [ "$(wc -l < "$LOG")" -gt 20000 ]; then
        tail -n 10000 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
    fi
}

check() {
    trim_log
    if [ -e "$PAUSE" ]; then
        log "paused ($PAUSE exists); not checking containers"
        return 0
    fi
    if ! docker info >/dev/null 2>&1; then
        log "docker unavailable; waiting for systemd to start it"
        i=0
        while [ "$i" -lt 24 ] && ! docker info >/dev/null 2>&1; do sleep 5; i=$((i + 1)); done
        if ! docker info >/dev/null 2>&1; then
            log "docker still unavailable after 120s"
            return 1
        fi
        log "docker available after $((i * 5))s"
    fi
    for name in $SERVICES; do
        state=$(docker inspect -f '{{.State.Status}}' "$name" 2>/dev/null) || {
            log "container $name not found; not creating it"
            continue
        }
        [ "$state" = running ] && continue
        if docker start "$name" >/dev/null 2>&1; then
            log "restart $name: ok (was $state)"
        else
            log "restart $name: FAILED (was $state)"
        fi
    done
}

case "$MODE" in
    once)
        check
        log "check done trigger=$TRIGGER"
        ;;
    loop)
        exec 9>"$LOCK"
        if ! flock -n 9; then
            # Another copy holds the lock. This start already woke WSL, which is
            # the point of the 5-minute trigger.
            exit 0
        fi
        log "loop start trigger=$TRIGGER uptime=$(cut -d' ' -f1 /proc/uptime)s interval=${INTERVAL}s"
        n=0
        while :; do
            check
            # A heartbeat every 10 checks keeps the log small.
            [ $((n % 10)) -eq 0 ] && log "heartbeat"
            n=$((n + 1))
            sleep "$INTERVAL"
        done
        ;;
    *)
        echo "usage: $0 [loop|once] [trigger]" >&2
        exit 2
        ;;
esac
