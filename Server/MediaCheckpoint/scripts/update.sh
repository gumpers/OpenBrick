#!/usr/bin/env bash
# Update the appliance to a release, with automatic rollback.
#
#   ./scripts/update.sh v1.2.0     # check out that tag, rebuild, restart
#   ./scripts/update.sh            # rebuild and restart the current checkout
#
# 1. Records the current git revision and image IDs in state/releases/.
# 2. Tags the running images :rollback-<stamp>.
# 3. Checks out the target, rebuilds and restarts the running services.
# 4. Waits up to HEALTH_WAIT seconds (default 120) for /healthz to be ok.
# 5. On failure: checks the old revision back out, restores the old images,
#    restarts them, and exits non-zero.
#
# Never touches state/ca, state/config or state/tailscale.
# Signed releases (verifying a tag signature before checkout) are planned.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
[[ -f .env ]] || { echo "no .env: run scripts/up.sh once before updating" >&2; exit 2; }
set -a; . ./.env; set +a
PROJECT="${STILL_PROJECT:-still-media}"
TARGET="${1:-}"
WAIT="${HEALTH_WAIT:-120}"
STAMP="$(date +%Y%m%d-%H%M%S)"

if [[ -n "$TARGET" ]] && ! git diff --quiet HEAD -- .; then
  echo "local changes under $ROOT; commit or remove them before switching release" >&2
  exit 2
fi

SERVICES="$(docker compose ps --services --status running | tr '\n' ' ')"
[[ -n "$SERVICES" ]] || { echo "nothing running; use scripts/up.sh" >&2; exit 2; }
BEFORE="$(git rev-parse HEAD)"

mkdir -p state/releases
IMAGES=()
for svc in $SERVICES; do
  img="$(docker compose config --format json | python3 -c "import json,sys;print(json.load(sys.stdin)['services']['$svc'].get('image',''))")"
  if [[ -n "$img" ]] && docker image inspect "$img" >/dev/null 2>&1; then
    docker image tag "$img" "${img%%:*}:rollback-$STAMP"
    IMAGES+=("$svc=$img=$(docker image inspect --format '{{.Id}}' "$img")")
  fi
done
python3 - "$STAMP" "$BEFORE" "$TARGET" "${IMAGES[@]}" > "state/releases/$STAMP.json" <<'PY'
import json, sys
stamp, rev, target, *imgs = sys.argv[1:]
print(json.dumps({"stamp": stamp, "revision": rev, "target": target or None,
                  "images": {s: {"image": i, "id": d} for s, i, d in (x.split("=", 2) for x in imgs)}}, indent=2))
PY
echo "recorded state/releases/$STAMP.json (revision ${BEFORE:0:12}, services: $SERVICES)"

healthy() {
  local port
  port="$(python3 -c "import json;print(json.load(open('state/config/appliance.json')).get('admin',{}).get('listen_port',9090))" 2>/dev/null || echo 9090)"
  for _ in $(seq 1 $(( WAIT / 5 ))); do
    if docker compose exec -T checkpoint curl -fsS --max-time 4 "http://127.0.0.1:$port/healthz" >/dev/null 2>&1; then
      return 0
    fi
    sleep 5
  done
  return 1
}

rollback() {
  echo "==> update failed; rolling back to ${BEFORE:0:12}" >&2
  git checkout --quiet --detach "$BEFORE"
  for entry in "${IMAGES[@]}"; do
    IFS='=' read -r _svc img _id <<<"$entry"
    docker image tag "${img%%:*}:rollback-$STAMP" "$img"
  done
  docker compose up -d --no-build $SERVICES
  if healthy; then echo "rolled back; healthy" >&2; else echo "rolled back but NOT healthy; check docker compose logs" >&2; fi
  exit 1
}

if [[ -n "$TARGET" ]]; then
  git fetch --tags --quiet origin
  git checkout --quiet --detach "$TARGET" || rollback
fi
export STILL_VERSION="$(git describe --tags --always 2>/dev/null || echo dev)"
sed -i "s/^STILL_VERSION=.*/STILL_VERSION=$STILL_VERSION/" .env
echo "==> building and restarting: $SERVICES"
docker compose build $SERVICES || rollback
docker compose up -d $SERVICES || rollback
if healthy; then
  echo "update to $STILL_VERSION healthy ($STAMP). Old images kept as :rollback-$STAMP."
else
  rollback
fi
