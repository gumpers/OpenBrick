#!/bin/sh
# Run tailscaled for the dedicated `still-media` node and wait for an
# interactive login without any timeout.
#
# The image's default containerboot kills `tailscale up` after 60s when no
# auth key is supplied, then the container restarts with a new node key and
# a new login URL. That makes every URL go stale before anyone can open it.
set -eu

STATE_DIR="${TS_STATE_DIR:-/var/lib/tailscale}"
SOCKET=/var/run/tailscale/tailscaled.sock
mkdir -p "$STATE_DIR" "$(dirname "$SOCKET")"

tailscaled \
  --statedir="$STATE_DIR" \
  --socket="$SOCKET" \
  --tun=tailscale0 &
TSD_PID=$!

trap 'kill -TERM "$TSD_PID" 2>/dev/null; wait "$TSD_PID"; exit 0' TERM INT

i=0
while [ ! -S "$SOCKET" ]; do
  i=$((i + 1))
  if [ "$i" -gt 100 ]; then
    echo "still-media: tailscaled socket never appeared" >&2
    exit 1
  fi
  sleep 0.1
done

# No auth key: prints "To authenticate, visit: <URL>" and blocks until
# someone approves the node (no timeout). Already-authorized state returns
# immediately. Routes, exit node, SSH, and Funnel are all left off.
# Run in the background so `wait` below stays interruptible by docker stop.
(
  tailscale --socket="$SOCKET" up \
    --hostname=still-media \
    --accept-dns=false \
    --accept-routes=false \
    --advertise-exit-node=false \
    --advertise-routes= \
    --ssh=false \
    && echo "still-media: logged in, tailnet IPv4 $(tailscale --socket="$SOCKET" ip -4)" \
    || echo "still-media: tailscale up exited non-zero; tailscaled keeps running" >&2
) &

wait "$TSD_PID"
