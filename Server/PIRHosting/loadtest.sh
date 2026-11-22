#!/bin/sh
# Local load test and conformance run against the hosted image, on the PC (never against Fly).
# Needs a published dataset (publish-shards.py) and one keyword that's in it.
#   Server/PIRHosting/loadtest.sh KEYWORD
# Environment: PIR_LOAD_CPUS (container CPU cap, default 1), PIR_LOAD_RATE (default 3.5 q/s, see
# README "Load test"), PIR_LOAD_SECONDS (120), PIR_LOAD_DEVICES (16; each
# stores one evaluation key, so a large value measures memory per key).
# Uses throwaway secrets in a temporary folder, port 127.0.0.1:18090 only, and removes only the
# containers it starts. Results are a CPU baseline for this machine, not a Fly measurement.
set -eu
cd "$(dirname "$0")/../.."
KEYWORD="${1:?usage: loadtest.sh KEYWORD}"
CPUS="${PIR_LOAD_CPUS:-1}"
NAME=openbrick-pir-loadtest
python3 Server/PIRHosting/publish-shards.py verify Server/PIRHosting/build/dataset
nice -n 10 docker build -q -f Server/PIRHosting/Dockerfile -t openbrick-pir:local . >/dev/null
STATE=$(mktemp -d /tmp/openbrick-pir-loadtest-XXXXXX)
Server/PIRHosting/make-issuer-key.sh "$STATE/issuer-key.pem" >/dev/null
python3 Server/PIRHosting/make-service-config.py "$STATE/service-config.json" --http \
  --issuer-host 127.0.0.1:18090 --dataset Server/PIRHosting/build/dataset >/dev/null
cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; rm -rf "$STATE"; }
trap cleanup EXIT INT TERM
start() {
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  docker run -d --name "$NAME" --cpus="$CPUS" --user "$(id -u):$(id -g)" --read-only --tmpfs /tmp \
    --cap-drop ALL --security-opt no-new-privileges -p 127.0.0.1:18090:8080 \
    -v "$STATE/issuer-key.pem:/run/secrets/issuer-key.pem:ro" \
    -v "$STATE/service-config.json:/run/secrets/service-config.json:ro" openbrick-pir:local >/dev/null
  for _ in $(seq 1 90); do
    curl -sf http://127.0.0.1:18090/.well-known/private-token-issuer-directory >/dev/null 2>&1 && return 0; sleep 1
  done
  docker logs "$NAME" | tail -20; exit 1
}
key() { curl -sf http://127.0.0.1:18090/.well-known/private-token-issuer-directory | python3 -c 'import json,sys; print(json.load(sys.stdin)["token-keys"][0]["token-key"][-24:])'; }
start
echo "== conformance (local mode)"
python3 Server/PIRHosting/check-issuer.py http://127.0.0.1:18090 || { echo "FAIL  conformance"; exit 1; }
# The same check deploy.sh makes: the served token key is the public half of the key file.
python3 Server/PIRHosting/check-issuer.py --same-key "$STATE/issuer-key.pem" "$(curl -sf http://127.0.0.1:18090/.well-known/private-token-issuer-directory | python3 -c 'import json,sys; print(json.load(sys.stdin)["token-keys"][0]["token-key"])')"
before=$(key); docker restart "$NAME" >/dev/null
for _ in $(seq 1 90); do curl -sf http://127.0.0.1:18090/.well-known/private-token-issuer-directory >/dev/null 2>&1 && break; sleep 1; done
after=$(key)
[ "$before" = "$after" ] && echo "OK    issuer key survives a restart (durable key from the secret file)" || { echo "FAIL  issuer key changed across a restart"; exit 1; }
echo "== load: $CPUS CPU(s), $(lscpu | awk -F: '/Model name/ {gsub(/^ +/,"",$2); print $2; exit}'), $(date -u +%F)"
mem() { docker stats --no-stream --format '{{.MemUsage}}' "$NAME" | cut -d/ -f1 | tr -d ' '; }
echo "service memory before load: $(mem)"
# The token goes in through a 0600 file, so it's never in a process list or docker inspect.
( umask 077; python3 -c 'import json,sys; print("PIR_USER_TOKEN=" + json.load(open(sys.argv[1]))["tokens"][0])' "$STATE/service-config.json" > "$STATE/client.env" )
status=0
# As the invoking user, with a writable HOME, so the build cache it leaves in LoadTest/.build is
# owned by that user and the checkout can be removed without root.
nice -n 10 docker run --rm --name openbrick-pir-loadtest-client --network host --cpus=4 --env-file "$STATE/client.env" \
  --user "$(id -u):$(id -g)" -e HOME=/tmp \
  -e PIR_URL=http://127.0.0.1:18090 \
  -e PIR_KEYWORD="$KEYWORD" -e PIR_LOAD_RATE="${PIR_LOAD_RATE:-3.5}" -e PIR_LOAD_SECONDS="${PIR_LOAD_SECONDS:-120}" \
  -e PIR_LOAD_DEVICES="${PIR_LOAD_DEVICES:-16}" -v "$PWD:/workspace" -w /workspace/Server/PIRHosting/LoadTest \
  swift:6.2 swift run --jobs 4 -c release -Xswiftc -enable-testing pir-loadtest || status=$?
# Each device stored one evaluation key; this is what PIR_LOAD_DEVICES keys cost (README, "Memory").
echo "service memory after load with ${PIR_LOAD_DEVICES:-16} evaluation keys stored: $(mem)"
exit $status
