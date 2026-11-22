#!/usr/bin/env bash
# Feed scroller for the evaluation capture (the maintainer, 17 Nov 2026): a read-only, human-paced
# Chromium that scrolls X and Instagram home feeds so their images pass through the checkpoint.
#
#   scripts/autoscroll.sh login x|instagram   one-time sign-in over noVNC (tailnet only); prints
#                                             the link and a one-time password; stops after login
#   scripts/autoscroll.sh on                  start the scheduler (refused until a site is logged in)
#   scripts/autoscroll.sh off                 stop everything (the kill switch)
#   scripts/autoscroll.sh status              switch, sites, blocks, today's counts
#   scripts/autoscroll.sh report [YYYY-MM-DD] one day's totals: sessions, capture by source/client
#
# It runs in the still-media Tailscale container's network namespace, so its traffic to the
# checkpoint comes from the node's own tailnet address (its own device entry) and the login
# page is served on that tailnet address only. Media hosts are routed to the checkpoint inside
# this browser only; only the checkpoint CA is trusted (by SPKI). No system-wide change.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
DIR="${AUTOSCROLL_DIR:-$HOME/.local/share/openbrick/still-autoscroll}"
CAPTURE_DIR="${XCAPTURE_HOST_DIR:-$HOME/.local/share/openbrick/still-xcapture}"
IMG=still-autoscroll:local
NAME=still-autoscroll
NETNS=container:${STILL_PROJECT:-still-media}-tailscale

die() { echo "autoscroll: $*" >&2; exit 1; }

prepare() {
  case "$(cd "$(dirname "$DIR")" 2>/dev/null && git rev-parse --is-inside-work-tree 2>/dev/null || echo no)" in
    true) die "refusing a data folder inside a git checkout: $DIR";;
  esac
  mkdir -p "$DIR" && chmod 0700 "$DIR"
  [[ -s "$HERE/state/node-ipv4" ]] || die "state/node-ipv4 missing (checkpoint not set up)"
  [[ -s "$HERE/state/ca/ca.crt" ]] || die "state/ca/ca.crt missing"
  CHECKPOINT_IP="$(tr -d ' \n' < "$HERE/state/node-ipv4")"
  CA_SPKI="$(openssl x509 -in "$HERE/state/ca/ca.crt" -pubkey -noout | openssl pkey -pubin -outform der \
             | openssl dgst -sha256 -binary | openssl enc -base64)"
  docker image inspect "$IMG" >/dev/null 2>&1 || nice -n 10 docker build -q -t "$IMG" "$HERE/autoscroll" >/dev/null
}

run_args() {  # common, hardened container settings
  echo --network "$NETNS" --user "$(id -u):$(id -g)" -e HOME=/data/home -e AUTOSCROLL_DIR=/data \
       -e CHECKPOINT_IP="$CHECKPOINT_IP" -e CA_SPKI="$CA_SPKI" -v "$DIR:/data" \
       --cap-drop ALL --security-opt no-new-privileges --read-only --tmpfs /tmp:rw,size=512m \
       --shm-size 1g --memory 3g --cpus 1.5 --cpu-shares 256 --pids-limit 512 \
       --log-driver json-file --log-opt max-size=5m --log-opt max-file=2
}

logged_in_sites() {
  python3 - "$DIR/state.json" <<'PY'
import json, sys
try:
    s = json.load(open(sys.argv[1]))
except Exception:
    s = {}
print(" ".join(k for k, v in s.get("sites", {}).items() if v.get("logged_in_at") and not v.get("blocked")))
PY
}

case "${1:-status}" in
  login)
    site="${2:-}"; [[ "$site" == x || "$site" == instagram ]] || die "usage: autoscroll.sh login x|instagram"
    docker ps -q -f name="^$NAME\$" | grep -q . && die "stop the scheduler first (autoscroll.sh off): the profile is in use"
    prepare
    PASS="$(openssl rand -base64 12 | tr -dc 'A-Za-z0-9' | cut -c1-8)"
    PORT=$([[ "$site" == x ]] && echo 6080 || echo 6081)
    MINUTES="${LOGIN_MINUTES:-30}"
    docker rm -f "$NAME-login-$site" >/dev/null 2>&1 || true
    # Its own display per site, so both sign-ins can be open at once.
    # shellcheck disable=SC2046
    # The password goes in a 0600 file in the 0700 data folder; the container reads and deletes it.
    PASSFILE="$DIR/.login-$site.pass"
    trap 'rm -f "$PASSFILE"' EXIT   # removed whatever happens (the container also deletes it on read)
    ( umask 077; printf '%s\n' "$PASS" > "$PASSFILE" )
    docker run -d --rm --name "$NAME-login-$site" $(run_args) -e VNC_BIND="$CHECKPOINT_IP" -e VNC_PORT="$PORT" \
      -e VNC_PASSFILE="/data/.login-$site.pass" -e LOGIN_TIMEOUT_SEC=$((MINUTES * 60)) -e DISPLAY=":$((PORT - 6000))" \
      --entrypoint sh "$IMG" -c "Xvfb :$((PORT - 6000)) -screen 0 1280x900x24 -nolisten tcp >/dev/null 2>&1 & sleep 1; exec python -m scroller login $site" >/dev/null
    for _ in $(seq 1 60); do docker logs "$NAME-login-$site" 2>/dev/null | grep -q "LOGIN READY" && break; sleep 2; done
    rm -f "$PASSFILE"   # normally already deleted by the container
    docker logs "$NAME-login-$site" 2>/dev/null | grep -q "LOGIN READY" || die "login session did not start; see: docker logs $NAME-login-$site"
    echo "Login for $site is open for $MINUTES minutes (tailnet only), and closes by itself after sign-in."
    echo "  link:     http://$CHECKPOINT_IP:$PORT/vnc.html?autoconnect=1"
    echo "  password: $PASS   (one-time; give it separately from the link)"
    echo "Then run: scripts/autoscroll.sh status"
    ;;
  on)
    sites="$(logged_in_sites)"
    [[ -n "$sites" ]] || die "no site is logged in yet; run: autoscroll.sh login x|instagram"
    docker ps -q -f name="^$NAME-login-" | grep -q . && die "a login session is still open; finish it or run: autoscroll.sh off"
    prepare
    docker rm -f "$NAME" >/dev/null 2>&1 || true
    # shellcheck disable=SC2046
    docker run -d --name "$NAME" --restart unless-stopped $(run_args) "$IMG" schedule >/dev/null
    echo "autoscroll on for: $sites"
    ;;
  off)
    docker rm -f "$NAME" "$NAME-login-x" "$NAME-login-instagram" >/dev/null 2>&1 || true
    echo "autoscroll off"
    ;;
  status)
    if docker ps -q -f name="^$NAME\$" | grep -q .; then echo "switch: on"; else echo "switch: off"; fi
    for s_ in x instagram; do docker ps -q -f name="^$NAME-login-$s_\$" | grep -q . && echo "login session open: $s_"; done
    python3 - "$DIR/state.json" "$DIR/log.jsonl" <<'PY'
import collections, datetime, json, sys
try:
    s = json.load(open(sys.argv[1]))
except Exception:
    s = {}
for site in ("x", "instagram"):
    v = s.get("sites", {}).get(site, {})
    print(f"{site}: logged_in={bool(v.get('logged_in_at'))} since={str(v.get('logged_in_at',''))[:10] or '-'} "
          f"blocked={(v.get('blocked') or {}).get('reason','no')}")
today = datetime.date.today().isoformat()
c = collections.Counter()
try:
    for line in open(sys.argv[2]):
        r = json.loads(line)
        if r.get("event") == "session" and r.get("at", "").startswith(today):
            c[(r.get("site"), r.get("stop"))] += 1
except Exception:
    pass
print("today:", {f"{k[0]}/{k[1]}": n for k, n in sorted(c.items())} or "no sessions")
PY
    ;;
  report)
    day="${2:-$(TZ=Australia/Sydney date +%F)}"
    python3 - "$DIR/log.jsonl" "$CAPTURE_DIR/index.jsonl" "$day" <<'PY'
import collections, datetime, json, sys
log, index, day = sys.argv[1:4]
sess = collections.Counter(); secs = collections.Counter(); stops = collections.Counter()
try:
    for line in open(log):
        r = json.loads(line)
        if r.get("event") == "session" and r.get("at", "").startswith(day):
            sess[r.get("site")] += 1; secs[r.get("site")] += int(r.get("seconds") or 0)
            stops[f"{r.get('site')}/{r.get('stop')}"] += 1
except OSError:
    pass
from zoneinfo import ZoneInfo
syd = ZoneInfo("Australia/Sydney")
d0 = datetime.date.fromisoformat(day)
lo = datetime.datetime.combine(d0, datetime.time(), tzinfo=syd).timestamp()   # Sydney day, DST-aware
hi = datetime.datetime.combine(d0 + datetime.timedelta(days=1), datetime.time(), tzinfo=syd).timestamp()
cap = collections.Counter()
try:
    for line in open(index):
        r = json.loads(line)
        if lo <= float(r.get("captured_at", 0)) < hi:
            cap[f"{r.get('source', '<missing>') if 'source' in r else '<missing>'}/{r.get('client') or '-'}"] += 1
except OSError:
    pass
print(json.dumps({"day": day, "sessions": dict(sess), "minutes": {k: v // 60 for k, v in secs.items()},
                  "stops": dict(stops), "captured_by_source_client": dict(sorted(cap.items()))}, sort_keys=True))
PY
    ;;
  *) die "usage: autoscroll.sh login x|instagram | on | off | status | report [day]";;
esac
