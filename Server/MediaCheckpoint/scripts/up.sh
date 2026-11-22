#!/usr/bin/env bash
# Bring up still-media: Tailscale node → wait for IP/login → DNS → checkpoint.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PROJECT="${STILL_PROJECT:-still-media}"
TS="${PROJECT}-tailscale"
mkdir -p state/{ca,tailscale,dns,mitmproxy,cache,config}
chmod 700 state/ca state/tailscale

if [[ ! -f state/ca/ca.key || ! -f state/ca/ca.crt ]]; then
  echo "==> generating name-constrained CA (once)"
  ./scripts/generate-ca.sh
fi

echo "==> starting tailscale node (still-media)"
docker compose up -d tailscale

# WAIT_SECS: how long to wait for approval (default 10 min). For an
# unattended start: WAIT_SECS=86400 nohup ./scripts/up.sh > state/up.log 2>&1 &
WAIT_SECS="${WAIT_SECS:-600}"
echo "==> waiting up to ${WAIT_SECS}s for login (Ctrl-C is safe; re-run later)"
NODE_IP=""
SHOWN_URL=""
for _ in $(seq 1 $(( WAIT_SECS / 5 ))); do
  NODE_IP="$(docker exec "$TS" tailscale ip -4 2>/dev/null | head -n1 || true)"
  if [[ "$NODE_IP" =~ ^100\. ]]; then
    echo "still-media IPv4: $NODE_IP"
    break
  fi
  NODE_IP=""
  URL="$(docker logs "$TS" 2>&1 | grep -Eo 'https://login\.tailscale\.com/a/[A-Za-z0-9]+' | tail -n1 || true)"
  if [[ -n "$URL" && "$URL" != "$SHOWN_URL" ]]; then
    SHOWN_URL="$URL"
    echo
    echo "TAILSCALE LOGIN URL (open and approve still-media):"
    echo "  $URL"
    echo
  fi
  sleep 5
done

if [[ -z "$NODE_IP" ]]; then
  echo "still-media is not authorized yet. Re-run ./scripts/up.sh after approving it."
  exit 1
fi

printf "%s\n" "$NODE_IP" > state/node-ipv4
echo "==> rendering DNS for $NODE_IP"
if [[ -f state/config/appliance.json ]]; then
  # Per-device appliance config (scripts/stilladm.py init).
  ./scripts/stilladm.py render --ip "$NODE_IP"
else
  ./scripts/render-dns.sh "$NODE_IP"
fi

# GPU=auto (default): use docker-compose.gpu.yml when Docker has the nvidia
# runtime. GPU=1 forces it, GPU=0 forces CPU.
GPU="${GPU:-auto}"
if [[ "$GPU" == "auto" ]]; then
  if docker info --format '{{json .Runtimes}}' 2>/dev/null | grep -q '"nvidia"'; then
    GPU=1
  else
    GPU=0
  fi
fi
COMPOSE_FILES="docker-compose.yml"
if [[ "$GPU" == "1" ]]; then
  COMPOSE_FILES="docker-compose.yml:docker-compose.gpu.yml"
fi

# Persist the mode so a plain `docker compose up` keeps it (compose reads .env,
# including COMPOSE_FILE, so the GPU override sticks for later commands too).
# CLASSIFIERS: which backends to run. Default: torch `classifier` on a GPU
# box (with `classifier-light` as CPU fallback), `classifier-light` only on a
# CPU box. Must match classifier.order in state/config/appliance.json.
# Without an appliance config (prototype mode) only `classifier` is used.
if [[ -z "${CLASSIFIERS:-}" ]]; then
  if [[ ! -f state/config/appliance.json ]]; then CLASSIFIERS="classifier"
  elif [[ "$GPU" == "1" ]]; then CLASSIFIERS="classifier classifier-light"; else CLASSIFIERS="classifier-light"; fi
fi
[[ -f .env ]] && cp .env .env.prev
STILL_VERSION="${STILL_VERSION:-$(git describe --tags --always --dirty 2>/dev/null || echo dev)}"
{
  printf "CLASSIFY=%s\n" "${CLASSIFY:-0}"
  printf "COMPOSE_FILE=%s\n" "$COMPOSE_FILES"
  printf "STILL_PROJECT=%s\n" "$PROJECT"
  printf "CLASSIFIERS=%s\n" "$CLASSIFIERS"
  printf "STILL_VERSION=%s\n" "$STILL_VERSION"
  # Classifier tuning (docs/classifier-evaluation.md): kept from the
  # environment, else from the previous .env, so re-running up.sh keeps them.
  for v in DEVICE_THRESHOLD UNDECODABLE VIDEO_CONFIRMATIONS CLASSIFIER_MODELS CLASSIFIER_LIGHT_MODELS VIDEO_MAX_FRAMES; do
    val="${!v:-}"
    if [[ -z "$val" && -f .env.prev ]]; then
      val="$(grep -E "^$v=" .env.prev | tail -1 | cut -d= -f2- || true)"
    fi
    if [[ -n "$val" ]]; then printf "%s=%s\n" "$v" "$val"; fi
  done
} > .env.new
mv .env.new .env
rm -f .env.prev

SERVICES="dns checkpoint"
if [[ "${CLASSIFY:-0}" == "1" ]]; then
  SERVICES="$SERVICES $CLASSIFIERS"
fi
echo "==> starting $SERVICES (CLASSIFY=${CLASSIFY:-0} GPU=$GPU)"
docker compose up -d --build $SERVICES

echo
echo "still-media is up."
echo "  tailnet IPv4 : $NODE_IP"
echo "  DNS          : $NODE_IP:53  (pbs.twimg.com / video.twimg.com → $NODE_IP)"
echo "  checkpoint   : $NODE_IP:443 (CLASSIFY=${CLASSIFY:-0}, classifier GPU=$GPU)"
echo "  CA cert      : $ROOT/state/ca/ca.crt  (install on iPhone; never the key)"
echo
docker compose ps
