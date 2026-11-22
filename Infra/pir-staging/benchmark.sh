#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
export COMPOSE_PROJECT_NAME=still-pir-staging
STATE=${1:?usage: benchmark.sh STATE_DIR}
TLS="$STATE/tls"
if [ ! -s "$TLS/staging.key" ] || [ ! -s "$TLS/staging.crt" ]; then
  mkdir -p "$TLS"
  openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj '/CN=localhost' \
    -addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' \
    -keyout "$TLS/staging.key" -out "$TLS/staging.crt" >/dev/null 2>&1
  chmod 644 "$TLS/staging.key" "$TLS/staging.crt"
fi
export STILL_PIR_STAGING_DATASET="$STATE/dataset" STILL_PIR_STAGING_CONFIG="$STATE/service-config.json" STILL_PIR_STAGING_NGINX_CONF="$PWD/Infra/pir-staging/nginx.conf" STILL_PIR_STAGING_TLS_DIR="$TLS"
docker compose -f Infra/pir-staging/compose.yaml up -d pir proxy >/dev/null
trap 'docker compose -f Infra/pir-staging/compose.yaml down >/dev/null 2>&1 || true' EXIT INT TERM
for _ in $(seq 1 60); do curl -sf --cacert "$TLS/staging.crt" https://127.0.0.1:18080/healthz >/dev/null 2>&1 && break; sleep 1; done
printf 'cpu_model='; lscpu | awk -F: '/Model name/ {gsub(/^ +| +$/,"",$2); print $2; exit}'
printf 'date='; date -u +%F
printf 'limit=4 CPUs (service container compose cpus: 4.0); direct service port=18082\n'
docker run --rm --name "still-pir-staging-load-$$" --network host --cpus=4 -e PIR_LOAD_COUNT="${PIR_LOAD_COUNT:-8}" -e PIR_USER_TOKEN="$(cat "$STATE/user-token.txt")" -e PIR_USECASE=dev.openbrick.still.phone-protection.url.filtering -e PIR_URL=http://127.0.0.1:18082 -v "$PWD:/workspace" -w /workspace/Infra/pir-staging/LoadClient swift:6.2 swift run --jobs 4 -c release -Xswiftc -enable-testing
