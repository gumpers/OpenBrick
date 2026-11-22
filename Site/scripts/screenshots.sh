#!/usr/bin/env bash
# Builds the site and photographs it in the official Playwright image.
# Writes PNGs to screenshots/. The social cards and touch icon are brand art
# (Native/Design/brand/export_brand.py), not drawn here.
# Set SCREENSHOT_MODE=launch-draft and SCREENSHOT_OUT_DIR=.build/launch-draft/dist
# to photograph the review-only launch draft without replacing preview captures.
#
# The container gets a unique name, publishes no ports and is removed on exit.
# Nothing is installed on the host.

set -euo pipefail

site="$(cd "$(dirname "$0")/.." && pwd)"
PLAYWRIGHT_VERSION="1.65.0"
image="mcr.microsoft.com/playwright:v${PLAYWRIGHT_VERSION}-noble"
container="landing-shots-$$-$(date +%s)"
mode="${SCREENSHOT_MODE:-preview}"
out_dir="${SCREENSHOT_OUT_DIR:-dist}"
shots_dir="${SCREENSHOT_SHOTS_DIR:-screenshots}"
prefix="${SCREENSHOT_PREFIX:-}"
config="${SCREENSHOT_CONFIG:-}"
config_in_container=""
config_mount=()
# Resolve relative config paths from Site, just like the documented examples.
# A read-only mount also makes absolute host paths work inside the container.
if [[ -n "$config" ]]; then
  if [[ "$config" != /* ]]; then config="$site/$config"; fi
  if [[ ! -f "$config" ]]; then
    echo "screenshots: config does not exist: $config" >&2
    exit 1
  fi
  config="$(cd "$(dirname "$config")" && pwd)/$(basename "$config")"
  config_in_container="/tmp/openbrick-screenshot-config.json"
  config_mount=(-v "$config:$config_in_container:ro")
fi
mkdir -p "$site/$shots_dir"

OUT_DIR="$out_dir" SITE_MODE="$mode" SITE_CONFIG="$config" node "$site/build.mjs"

cleanup() { docker rm -f "$container" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker run --rm --name "$container" --ipc=host \
  -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
  -e PLAYWRIGHT_VERSION="$PLAYWRIGHT_VERSION" \
  -e ONLY="${ONLY:-}" \
  -e SITE_DIST="/site/$out_dir" \
  -e SHOTS_DIR="/site/$shots_dir" \
  -e SCREENSHOT_PREFIX="$prefix" \
  -e SITE_CONFIG="$config_in_container" \
  -v "$site:/site" ${config_mount[@]+"${config_mount[@]}"} -w /site \
  "$image" bash scripts/screenshots-in-container.sh

# Build again so dist/ isn't left with the stand-in values the screenshots used.
OUT_DIR="$out_dir" SITE_MODE="$mode" SITE_CONFIG="$config" node "$site/build.mjs" >/dev/null
echo "Screenshots are in $site/$shots_dir"
