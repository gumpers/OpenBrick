#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
export COMPOSE_PROJECT_NAME=still-pir-staging
docker build --cpu-period 100000 --cpu-quota 400000 -f Infra/pir-staging/Dockerfile -t still-pir-staging-service:local . >/dev/null
STATE=$(Infra/pir-staging/prepare-dataset.sh)
TLS="$STATE/tls"; mkdir -p "$TLS"; chmod 755 "$TLS"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj '/CN=localhost' -addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' -keyout "$TLS/staging.key" -out "$TLS/staging.crt" >/dev/null 2>&1
chmod 644 "$TLS/staging.crt"; chmod 644 "$TLS/staging.key"
export STILL_PIR_STAGING_DATASET="$STATE/dataset" STILL_PIR_STAGING_CONFIG="$STATE/service-config.json" STILL_PIR_STAGING_NGINX_CONF="$PWD/Infra/pir-staging/nginx.conf" STILL_PIR_STAGING_TLS_DIR="$TLS"
cleanup() { docker compose -f Infra/pir-staging/compose.yaml down >/dev/null 2>&1 || true; }
trap cleanup EXIT INT TERM
docker compose -f Infra/pir-staging/compose.yaml up -d pir proxy metrics >/dev/null
ok=0
for _ in $(seq 1 60); do if curl -sf --cacert "$TLS/staging.crt" https://127.0.0.1:18080/healthz >/dev/null 2>&1; then ok=1; break; fi; sleep 1; done
[ "$ok" = 1 ] || { docker compose -f Infra/pir-staging/compose.yaml logs; exit 1; }
healthy=0
for _ in $(seq 1 60); do
  if [ "$(docker inspect -f '{{.State.Health.Status}}' still-pir-staging-service)" = healthy ]; then healthy=1; break; fi
  sleep 1
done
[ "$healthy" = 1 ]
config_status=$(curl -s --cacert "$TLS/staging.crt" -o "$STATE/config-response" -w '%{http_code}' https://127.0.0.1:18080/config)
[ "$config_status" = 200 ] && test -s "$STATE/config-response"
rate_limited=$(seq 1 20 | xargs -P20 -I{} sh -c 'curl -s --cacert "$STILL_PIR_STAGING_TLS_DIR/staging.crt" -o /dev/null -w "%{http_code}\n" -X POST https://127.0.0.1:18080/queries' | awk '$1 == 429 {n++} END {print n+0}')
[ "$rate_limited" -gt 0 ]
curl -fsS http://127.0.0.1:18081/metrics | grep -q "^nginx_up 1$"
docker run --rm --name "still-pir-staging-smoke-$$" --network host --cpus=4 \
  -e PIR_LOAD_COUNT=1 -e PIR_USER_TOKEN="$(cat "$STATE/user-token.txt")" \
  -e PIR_URL=http://127.0.0.1:18082 -v "$PWD:/workspace" \
  -w /workspace/Infra/pir-staging/LoadClient swift:6.2 \
  swift run --jobs 4 -c release -Xswiftc -enable-testing
printf 'staging smoke: /healthz=200 /config=%s; rate-limit: %s requests returned 429; state: %s\n' "$config_status" "$rate_limited" "$STATE"
