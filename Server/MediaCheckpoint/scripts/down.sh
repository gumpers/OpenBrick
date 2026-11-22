#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
docker compose down --remove-orphans
echo "still-media stopped (state/ preserved, including CA and Tailscale auth)."
