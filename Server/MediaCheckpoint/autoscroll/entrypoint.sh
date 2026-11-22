#!/bin/sh
# A private virtual display (headed Chromium; nothing is shown anywhere unless the login
# session serves it over noVNC on the tailnet address), then the scroller.
set -eu
Xvfb :99 -screen 0 1280x900x24 -nolisten tcp >/dev/null 2>&1 &
sleep 1
exec python -m scroller "$@"
