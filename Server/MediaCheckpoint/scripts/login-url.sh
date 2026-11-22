#!/usr/bin/env bash
# Show still-media's login state: its tailnet IPv4 if authorized, otherwise
# the current interactive login URL (the newest one in the container logs).
set -euo pipefail

IP="$(docker exec "${STILL_PROJECT:-still-media}-tailscale" tailscale ip -4 2>/dev/null | head -n1 || true)"
if [[ "$IP" =~ ^100\. ]]; then
  echo "logged-in $IP"
  exit 0
fi

URL="$(docker logs "${STILL_PROJECT:-still-media}-tailscale" 2>&1 | grep -Eo 'https://login\.tailscale\.com/a/[A-Za-z0-9]+' | tail -n1 || true)"
if [[ -z "$URL" ]]; then
  echo "no-login-url-yet" >&2
  docker logs "${STILL_PROJECT:-still-media}-tailscale" 2>&1 | tail -n 20 >&2 || true
  exit 1
fi
echo "$URL"
