#!/usr/bin/env bash
# Runs inside the Playwright container. See screenshots.sh.

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

# The site uses Helvetica Neue and SF on Apple devices and a platform sans
# elsewhere. Linux uses Inter for these photographs; Gelasio remains available
# for legacy serif text.
# Neither is shipped with the site.
apt-get update -qq >/dev/null
apt-get install -y -qq --no-install-recommends fonts-inter >/dev/null

mkdir -p /usr/local/share/fonts/gelasio
fonts="https://raw.githubusercontent.com/google/fonts/main/ofl/gelasio"
curl -fsSL -o /usr/local/share/fonts/gelasio/Gelasio.ttf "$fonts/Gelasio%5Bwght%5D.ttf"
curl -fsSL -o /usr/local/share/fonts/gelasio/Gelasio-Italic.ttf "$fonts/Gelasio-Italic%5Bwght%5D.ttf"

cat > /etc/fonts/local.conf <<'XML'
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<fontconfig>
  <alias binding="same"><family>Georgia</family><prefer><family>Gelasio</family></prefer></alias>
  <alias><family>sans-serif</family><prefer><family>Inter</family></prefer></alias>
  <alias><family>system-ui</family><prefer><family>Inter</family></prefer></alias>
</fontconfig>
XML
fc-cache -f

mkdir -p /tmp/pw
cd /tmp/pw
npm init -y >/dev/null
npm install --no-audit --no-fund --silent "playwright@${PLAYWRIGHT_VERSION}" "axe-core@4.10.3"

cd /site
node scripts/serve.mjs 4173 >/dev/null &
server=$!
trap 'kill "$server" 2>/dev/null || true; chown -R "$HOST_UID:$HOST_GID" screenshots' EXIT

NODE_PATH=/tmp/pw/node_modules node scripts/screenshots.cjs
