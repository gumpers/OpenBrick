#!/usr/bin/env bash
# End-to-end test of the real checkpoint image (entrypoint, mitmdump, addon)
# against a fake media CDN and a fake classifier, on an internal Docker
# network: no published ports, no internet, nothing shared with a live
# install. Everything is named still-commercial-test-* and removed on exit.
#
#   tests/integration/run.sh            # builds the checkpoint image first
#   SKIP_BUILD=1 tests/integration/run.sh
#
# Wiring only for the classifier canary: the fake classifier's scores are
# fixed (the stand-in positive says SCORE=0.95, the synthetic clean PNG is
# answered with 0.02), so these checks prove the canary runs each device's
# chain, threshold and video rule and reports honestly, not that the real
# classifier scores the fixtures correctly. Real scores come from the live
# canary (docs/x-proof-signals.md). STILL_INTEGRATION_TEST=1 is what lets
# CANARY_POSITIVE_SHA256 point at the stand-in; production never sets it.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
P=${P:-still-commercial-test}
NET=$P-net
SUB=${SUB:-10.231.77}
IMG=${IMG:-$P-checkpoint:local}
W="$(mktemp -d /tmp/$P.XXXX)"
UIDGID="$(id -u):$(id -g)"
FAILS=0

cleanup() {
  [[ "${KEEP:-}" == running ]] && { echo "left running; state in $W"; return; }
  docker rm -f $P-checkpoint $P-upstream $P-classifier $P-loadvideo >/dev/null 2>&1
  docker network rm $NET >/dev/null 2>&1
  [[ -n "${KEEP:-}" ]] && echo "kept $W" || rm -rf "$W"
}
trap cleanup EXIT

ok()   { echo "  PASS $1"; }
bad()  { echo "  FAIL $1"; FAILS=$((FAILS + 1)); }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }

# curl from a client at a fixed address. Prints headers then body.
client() {
  local ip="$1"; shift
  docker run --rm --network $NET --ip "$SUB.$ip" --user "$UIDGID" -v "$W/state/ca:/ca:ro" curlimages/curl:8.11.1 \
    -sS --max-time 15 --cacert /ca/ca.crt -D - "$@" 2>&1 | tr -d "\\000"
}
fetch() {  # fetch CLIENT HOST PATH [curl args...]
  local ip="$1" host="$2" path="$3"; shift 3
  client "$ip" --resolve "$host:443:$SUB.2" "$@" "https://$host$path"
}
# Probe answer body (JSON) for a client.
probe_body() {  # probe_body CLIENT [HOST]
  fetch "$1" "${2:-pbs.twimg.com}" "/.openbrick/probe?n=$NONCE" | tr -d '\r' | sed '1,/^$/d'
}
# Assert a Python expression over the parsed probe body `b`.
jcheck() {  # jcheck NAME JSON EXPR
  check "$1" python3 -c 'import json,sys; b=json.loads(sys.argv[1]); assert eval(sys.argv[2]), b' "$2" "$3"
}
NONCE=AbCdEfGhIjKlMnOpQrStUvWxYz012345
X_UA='Twitter/10.66 CFNetwork/1568.100.1 Darwin/24.0.0'
SAFARI_UA='Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 Version/18.1 Mobile/15E148 Safari/604.1'
# Poll the probe until EXPR holds (a canary run takes several seconds while
# vit is down: each fixture waits out its 2 s timeout first). Prints the body.
probe_until() {  # probe_until CLIENT EXPR
  local body
  for _ in $(seq 1 15); do
    body="$(probe_body "$1")"
    python3 -c 'import json,sys; b=json.loads(sys.argv[1]); sys.exit(0 if eval(sys.argv[2]) else 1)' "$body" "$2" 2>/dev/null && break
    sleep 2
  done
  printf '%s' "$body"
}
wait_ready() {
  for _ in $(seq 1 30); do
    docker logs --since "$1" $P-checkpoint 2>&1 | grep -q "admin listening on $SUB.2" && return 0
    sleep 1
  done
  return 1
}

if [[ -z "${SKIP_BUILD:-}" ]]; then
  echo "==> building $IMG"
  docker build -q -t $IMG "$ROOT/checkpoint" >/dev/null || { echo "build failed"; exit 1; }
fi

echo "==> state in $W"
mkdir -p "$W/work" "$W/state/mitmproxy" "$W/state/cache"
export STILL_STATE="$W/state"
python3 "$ROOT/scripts/stilladm.py" init --name "Test Home" >/dev/null 2>&1 || { echo "init failed"; exit 1; }
python3 - "$W/state/config/appliance.json" <<PY
import json, sys
p = sys.argv[1]; c = json.load(open(p))
c["classifier"] = {"backends": {
    "vit": {"url": "http://$SUB.31:8090/v1/classify", "timeout_sec": 2},
    "light": {"url": "http://$SUB.30:8090/v1/classify", "timeout_sec": 5}},
  "order": ["vit", "light"]}
c["devices"] = [
  {"id": "teen", "ips": ["$SUB.10"], "threshold": 0.35, "reporting": "keys"},
  {"id": "adult", "ips": ["$SUB.11"], "platforms": ["x"], "fail_mode": "open", "reporting": "urls"},
  {"id": "strict", "ips": ["$SUB.13"], "undecodable": "block", "reporting": "counts"},
  {"id": "lenient", "ips": ["$SUB.14"], "platforms": ["x"], "threshold": 0.99, "reporting": "counts"},
  {"id": "loadtest", "ips": ["$SUB.15", "$SUB.16"], "platforms": ["x"], "backend": "light", "reporting": "counts"},
]
c["admin"] = {"ips": ["$SUB.11"], "listen_port": 9090}
json.dump(c, open(p, "w"), indent=2)
PY
python3 "$ROOT/scripts/stilladm.py" render --ip $SUB.2 >/dev/null
# Canary's known-positive fixture: a stand-in the fake classifier scores 0.95.
mkdir -p "$W/state/config/canary"
printf '\377\330\377 SCORE=0.95 canary-positive' > "$W/state/config/canary/explicit.jpg"
POS_SHA="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$W/state/config/canary/explicit.jpg")"

# Upstream CA and leaf for the fake CDN; the checkpoint verifies upstream TLS
# against it (as it verifies real X/Meta certificates in production).
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 -subj "/CN=Fake CDN CA" \
  -keyout "$W/up-ca.key" -out "$W/work/upstream-ca.pem" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "/CN=pbs.twimg.com" \
  -addext "subjectAltName=DNS:pbs.twimg.com,DNS:video.twimg.com,DNS:abs.twimg.com,DNS:scontent.cdninstagram.com" \
  -keyout "$W/work/upstream.key" -out "$W/up.csr" 2>/dev/null
openssl x509 -req -in "$W/up.csr" -CA "$W/work/upstream-ca.pem" -CAkey "$W/up-ca.key" -CAcreateserial \
  -days 2 -copy_extensions copy -out "$W/work/upstream.crt" 2>/dev/null
cp "$HERE/upstream.py" "$HERE/fake_classifier.py" "$W/work/"
printf 'ssl_verify_upstream_trusted_ca: /work/upstream-ca.pem\n' > "$W/state/mitmproxy/config.yaml"

echo "==> starting containers on internal network $NET ($SUB.0/24)"
docker network create --internal --subnet $SUB.0/24 $NET >/dev/null
docker run -d --name $P-upstream --network $NET --ip $SUB.20 --user "$UIDGID" -v "$W/work:/work" \
  python:3.12-slim python /work/upstream.py >/dev/null
docker run -d --name $P-classifier --network $NET --ip $SUB.30 --user "$UIDGID" -v "$W/work:/work" \
  python:3.12-slim python /work/fake_classifier.py >/dev/null
docker run -d --name $P-checkpoint --network $NET --ip $SUB.2 --user "$UIDGID" \
  --add-host pbs.twimg.com:$SUB.20 --add-host video.twimg.com:$SUB.20 \
  --add-host abs.twimg.com:$SUB.20 --add-host scontent.cdninstagram.com:$SUB.20 \
  -e CLASSIFY=1 -e LISTEN_HOST=$SUB.2 -e LISTEN_PORT=443 -e CACHE_DIR=/state/cache -e CA_DIR=/state/ca \
  -e MITMPROXY_CONFDIR=/state/mitmproxy -e APPLIANCE_CONFIG=/state/config/appliance.json \
  -e STILL_VERSION=itest -e BACKEND_PROBE_SEC=2 -e CANARY_EVERY_SEC=3 -e CANARY_MAX_AGE_SEC=30 -e STILL_INTEGRATION_TEST=1 -e CANARY_POSITIVE_SHA256=$POS_SHA \
  -v "$W/state/ca:/state/ca:ro" -v "$W/state/config:/state/config:ro" \
  -v "$W/state/mitmproxy:/state/mitmproxy" -v "$W/state/cache:/state/cache" -v "$W/work:/work:ro" \
  $IMG >/dev/null

for _ in $(seq 1 30); do
  docker logs $P-checkpoint 2>&1 | grep -q "admin listening on $SUB.2" && break
  sleep 1
done
sleep 3  # first backend probe

echo "==> per-device thresholds share one verdict"
R="$(fetch 10 pbs.twimg.com '/media/a.jpg?s=0.40')"
check "teen (0.35) blocks score 0.40" grep -qi '^x-still-media: blocked' <<<"$R"
R="$(fetch 11 pbs.twimg.com '/media/a.jpg?s=0.40')"
check "adult (0.50) allows the same image" grep -q 'SCORE=0.40' <<<"$R"
check "Alt-Svc stripped (no HTTP/3 bypass)" bash -c "! grep -qi '^alt-svc' <<<\"\$0\"" "$R"
R="$(fetch 11 pbs.twimg.com '/media/AdultBlockedPath.jpg?s=0.90')"
check "adult (reporting=urls) blocks an explicit image" grep -qi '^x-still-media: blocked' <<<"$R"

echo "==> per-device platforms"
R="$(fetch 11 scontent.cdninstagram.com '/v/b.jpg?s=0.90')"
check "adult: Instagram passes through unclassified" bash -c "grep -q 'SCORE=0.90' <<<\"\$0\" && ! grep -qi '^x-still-media' <<<\"\$0\"" "$R"
R="$(fetch 10 scontent.cdninstagram.com '/v/b.jpg?s=0.90')"
check "teen: Instagram explicit blocked" grep -qi '^x-still-media: blocked' <<<"$R"

echo "==> Instagram byte ranges: later ranges decoded with the file's header"
IGV=/o1/v/t2/f2/m86/AQclipAAA.mp4
R="$(fetch 10 scontent.cdninstagram.com "$IGV?bytestart=0&byteend=999&s=0.01")"
check "first range (header + start of media) classified and allowed" grep -q 'SCORE=0.01' <<<"$R"
R="$(fetch 10 scontent.cdninstagram.com "$IGV?bytestart=500000&byteend=999999&s=0.90")"
check "later range classified with header: explicit chunk refused" grep -q '^HTTP/[0-9.]* 403' <<<"$R"
check "...the classifier got the header and the range offset" grep -q 'start=500000 hlen=' "$W/work/ranged.log"
R="$(fetch 10 scontent.cdninstagram.com '/o1/v/t2/f2/m86/AQnoheadBBB.mp4?bytestart=500000&byteend=999999&s=0.90')"
check "later range with no known header: undecodable, passed (default)" grep -q 'SCORE=0.90' <<<"$R"
R="$(fetch 13 scontent.cdninstagram.com '/o1/v/t2/f2/m86/AQnoheadBBB.mp4?bytestart=500000&byteend=999999&s=0.90')"
check "strict device (undecodable=block): same bytes refused (cached verdict)" grep -q '^HTTP/[0-9.]* 403' <<<"$R"
R="$(fetch 13 scontent.cdninstagram.com '/o1/v/t2/f2/m86/AQnoheadCCC.mp4?bytestart=500000&byteend=999999&s=0.01')"
check "strict device: fresh undecodable range refused" grep -q '^HTTP/[0-9.]* 403' <<<"$R"

echo "==> sticky media flags respect each device's threshold"
# Real X HLS paths carry the segment's time window: /vid/<codec>/<start>/<end>/<res>/.
R="$(fetch 10 video.twimg.com '/ext_tw_video/777/pu/vid/avc1/0/3000/720x1280/v.mp4?s=0.45')"
check "teen: first positive video segment is allowed pending confirmation" grep -q 'SCORE=0.45' <<<"$R"
R="$(fetch 10 video.twimg.com '/ext_tw_video/777/pu/vid/avc1/0/3000/480x852/v.mp4?s=0.45')"
check "teen: same window at another resolution does not confirm" grep -q 'SCORE=0.45' <<<"$R"
R="$(fetch 10 video.twimg.com '/ext_tw_video/777/pu/vid/avc1/3000/6000/720x1280/v.mp4?s=0.45')"
check "teen: second positive video segment is refused" grep -q '^HTTP/[0-9.]* 403' <<<"$R"
BEFORE="$(grep -c '/ext_tw_video_thumb/777/' "$W/work/upstream.log" 2>/dev/null || true)"
R="$(fetch 10 pbs.twimg.com '/ext_tw_video_thumb/777/pu/img/t.jpg?s=0.45')"
AFTER="$(grep -c '/ext_tw_video_thumb/777/' "$W/work/upstream.log" 2>/dev/null || true)"
check "teen: thumbnail of flagged video blocked" grep -qi '^x-still-media: blocked' <<<"$R"
check "teen: ...without fetching it upstream" test "${BEFORE:-0}" = "${AFTER:-0}"
R="$(fetch 11 pbs.twimg.com '/ext_tw_video_thumb/777/pu/img/t.jpg?s=0.45')"
check "adult: same thumbnail allowed (0.45 < 0.50)" grep -q 'SCORE=0.45' <<<"$R"

echo "==> thumbnails: only a confident one blocks its whole video"
R="$(fetch 10 pbs.twimg.com '/ext_tw_video_thumb/888/pu/img/t.jpg?s=0.55')"
check "teen: borderline thumbnail (0.55) itself blocked" grep -qi '^x-still-media: blocked' <<<"$R"
R="$(fetch 10 video.twimg.com '/ext_tw_video/888/pu/vid/avc1/0/3000/720x1280/v.mp4?s=0.01')"
check "teen: ...but its video is not preblocked (0.55 < 0.7)" grep -q 'SCORE=0.01' <<<"$R"
R="$(fetch 10 video.twimg.com '/ext_tw_video/888/pu/vid/avc1/3000/6000/720x1280/v.mp4?s=0.45')"
check "teen: borderline thumbnail + one positive segment stops the video" grep -q '^HTTP/[0-9.]* 403' <<<"$R"
R="$(fetch 10 pbs.twimg.com '/ext_tw_video_thumb/999/pu/img/t.jpg?s=0.80')"
check "teen: confident thumbnail (0.80) blocked" grep -qi '^x-still-media: blocked' <<<"$R"
BEFORE="$(grep -c '/ext_tw_video/999/' "$W/work/upstream.log" 2>/dev/null || true)"
R="$(fetch 10 video.twimg.com '/ext_tw_video/999/pu/vid/avc1/0/3000/720x1280/v.mp4?s=0.01')"
AFTER="$(grep -c '/ext_tw_video/999/' "$W/work/upstream.log" 2>/dev/null || true)"
check "teen: confident thumbnail preblocks its video" grep -q '^HTTP/[0-9.]* 403' <<<"$R"
check "teen: ...without fetching it upstream" test "${BEFORE:-0}" = "${AFTER:-0}"

echo "==> scope and allowlist"
R="$(client 12 --resolve pbs.twimg.com:443:$SUB.2 'https://pbs.twimg.com/media/c.jpg?s=0.1')"
check "unknown device refused" bash -c "! grep -q 'SCORE=' <<<\"\$0\"" "$R"
R="$(fetch 10 abs.twimg.com '/x.js')"
check "abs.twimg.com: client rejects leaf (CA name constraints)" bash -c "grep -qiE 'certificate|SSL' <<<\"\$0\" && ! grep -q 'SCORE=' <<<\"\$0\"" "$R"
R="$(client 10 -k --resolve abs.twimg.com:443:$SUB.2 'https://abs.twimg.com/x.js')"
check "abs.twimg.com even with -k: 421, not fetched" grep -q '^HTTP/[0-9.]* 421' <<<"$R"

echo "==> readiness probe (OpenBrick app's Desktop PC check)"
UP_BEFORE="$(grep -c 'openbrick' "$W/work/upstream.log" 2>/dev/null || true)"
R="$(fetch 10 pbs.twimg.com "/.openbrick/probe?n=$NONCE")"
check "probe: answered by the checkpoint with the nonce" bash -c "grep -q '\"marker\":\"openbrick-checkpoint\"' <<<\"\$0\" && grep -q '\"nonce\":\"$NONCE\"' <<<\"\$0\"" "$R"
check "probe: classifier reported up (light backend)" grep -q '"classifier_ok":true' <<<"$R"
check "probe: X filtered for teen" grep -q '"filtered":true' <<<"$R"
check "probe: not cached" grep -qi '^cache-control: no-store' <<<"$R"
R="$(fetch 11 scontent.cdninstagram.com "/.openbrick/probe?n=$NONCE")"
check "probe: adult does not filter Instagram" grep -q '"filtered":false' <<<"$R"
R="$(fetch 10 pbs.twimg.com '/.openbrick/probe?n=bad')"
check "probe: malformed nonce refused" bash -c "grep -q '^HTTP/[0-9.]* 400' <<<\"\$0\" && ! grep -q '\"nonce\"' <<<\"\$0\"" "$R"
R="$(client 12 --resolve pbs.twimg.com:443:$SUB.2 "https://pbs.twimg.com/.openbrick/probe?n=$NONCE")"
check "probe: unknown device gets no marker" bash -c "! grep -q 'openbrick-checkpoint' <<<\"\$0\"" "$R"
UP_AFTER="$(grep -c 'openbrick' "$W/work/upstream.log" 2>/dev/null || true)"
check "probe: never forwarded upstream" test "${UP_BEFORE:-0}" = "${UP_AFTER:-0}"

echo "==> proof signals: native attribution and per-device coverage"
fetch 10 pbs.twimg.com '/media/native1.jpg?s=0.01' -A "$X_UA" >/dev/null
fetch 10 video.twimg.com '/ext_tw_video/555/pu/vid/avc1/0/3000/720x1280/v.mp4?s=0.01' -A "$X_UA" >/dev/null
fetch 10 pbs.twimg.com '/media/web1.jpg?s=0.01' -A "$SAFARI_UA" >/dev/null
# A client that does not trust the CA aborts TLS: the pinning tripwire's event.
docker run --rm --network $NET --ip "$SUB.10" --user "$UIDGID" curlimages/curl:8.11.1 -sS --max-time 10 \
  --resolve pbs.twimg.com:443:$SUB.2 https://pbs.twimg.com/media/refused.jpg >/dev/null 2>&1
sleep 1
B="$(probe_body 10)"
jcheck "signals: present, schema still 1" "$B" 'b["schema"] == 1 and b["signals"]["v"] == 1'
jcheck "signals: device_ref is a pseudonym, not the label" "$B" 'len(b["signals"]["device_ref"]) == 16 and "teen" not in json.dumps(b)'
jcheck "signals: x-native served twice for teen on X" "$B" 'b["signals"]["traffic"]["x"]["n"]["x-native"] == 2'
jcheck "signals: browser class kept apart" "$B" 'b["signals"]["traffic"]["x"]["n"]["browser"] == 1'
jcheck "signals: last success is recent (checkpoint clock)" "$B" '0 <= b["signals"]["now"] - b["signals"]["traffic"]["x"]["ok"]["x-native"] < 120'
jcheck "signals: TLS refusal recorded for teen on X" "$B" 'b["signals"]["traffic"]["x"]["refused_n"] >= 1 and b["signals"]["coverage"]["x"]["refused"] >= 1'
N1="$(python3 -c 'import json,sys; print(sum(json.loads(sys.argv[1])["signals"]["traffic"]["x"]["n"].values()))' "$B")"
B2="$(probe_body 10)"
jcheck "signals: probes themselves are not counted as traffic" "$B2" "sum(b['signals']['traffic']['x']['n'].values()) == $N1"
B="$(probe_body 11)"
jcheck "signals: adult sees only its own history" "$B" 'not {"x-native", "browser"} & set(b["signals"]["traffic"]["x"]["n"]) and b["signals"]["coverage"]["x"]["refused"] == 0'
jcheck "signals: adult reports only the platforms it filters" "$B" 'set(b["signals"]["coverage"]) == {"x"}'
echo "==> classifier canary: fixtures through each device's own decision path"
B="$(probe_body 10)"
jcheck "canary: teen passes (positive blocked, clean passes)" "$B" 'b["signals"]["canary"]["status"] == "pass"'
jcheck "canary: fresh (run within the last 30 s)" "$B" 'b["signals"]["canary"]["fresh"] is True and b["signals"]["canary"]["age_sec"] <= 30'
jcheck "canary: teen's threshold and chain" "$B" 'b["signals"]["canary"]["threshold"] == 0.35 and b["signals"]["canary"]["chain"] == ["vit", "light"]'
jcheck "canary: video stopped after two windows (VIDEO_CONFIRMATIONS)" "$B" 'b["signals"]["canary"]["explicit"]["video_blocked_after"] == 2 and b["signals"]["canary"]["clean"]["video_blocked_after"] is None'
jcheck "canary: answered by the fallback backend (vit is down)" "$B" 'b["signals"]["canary"]["explicit"]["backend"] == "light"'
jcheck "canary: fixture referenced by hash only" "$B" 'len(b["signals"]["canary"]["explicit"]["fixture"]) == 16 and "SCORE" not in json.dumps(b)'
B14="$(probe_body 14)"
jcheck "canary: lenient device (0.99) fails on the same scores" "$B14" 'b["signals"]["canary"]["status"] == "fail" and not b["signals"]["canary"]["explicit"]["image_blocked"]'
jcheck "canary: binding = sha256(nonce, device_ref, at, status, threshold)" "$B" '(lambda c, s: c["binding"] == __import__("hashlib").sha256("\0".join([b["nonce"], s["device_ref"], str(c["at"]), c["status"], str(c["threshold"])]).encode()).hexdigest()[:16])(b["signals"]["canary"], b["signals"])'
cp "$W/state/config/canary/explicit.jpg" "$W/pos.bak"
printf '\377\330\377 SCORE=0.95 a different file' > "$W/state/config/canary/explicit.jpg"
B="$(probe_until 10 'b["signals"]["canary"].get("reason") == "fixture_mismatch"')"
jcheck "canary: fixture hash mismatch -> unavailable, never pass" "$B" 'b["signals"]["canary"]["status"] == "unavailable" and b["signals"]["canary"]["reason"] == "fixture_mismatch"'
rm -f "$W/state/config/canary/explicit.jpg"
B="$(probe_until 10 'b["signals"]["canary"].get("reason") == "fixture_missing"')"
jcheck "canary: fixture missing -> unavailable" "$B" 'b["signals"]["canary"]["status"] == "unavailable" and b["signals"]["canary"]["reason"] == "fixture_missing"'
cp "$W/pos.bak" "$W/state/config/canary/explicit.jpg"
B="$(probe_until 10 'b["signals"]["canary"]["status"] == "pass"')"
jcheck "canary: passes again with the referenced fixture" "$B" 'b["signals"]["canary"]["status"] == "pass"'
check "canary: no canary results in the verdict cache" bash -c "! grep -rlq 'canary' '$W/state/cache' --include='*.json' --exclude-dir=signals"

echo "==> admin endpoints"
R="$(client 11 "http://$SUB.2:9090/healthz")"
check "healthz from admin ip: ok" grep -q '"ok": true' <<<"$R"
check "healthz: vit down, light up" bash -c "python3 -c 'import json,sys; h=json.loads(sys.stdin.read().split(\"\r\n\r\n\",1)[1]); b=h[\"backends\"]; assert b[\"vit\"][\"ok\"] is False and b[\"light\"][\"ok\"] is True, b' <<<\"\$0\"" "$R"
R="$(client 10 "http://$SUB.2:9090/healthz")"
check "healthz from a non-admin device refused" bash -c "! grep -q '\"ok\"' <<<\"\$0\"" "$R"
R="$(client 11 "http://$SUB.2:9090/metrics")"
check "metrics: blocked counted" grep -q 'still_requests_total{outcome="blocked",platform="x"}' <<<"$R"
check "metrics: fallback recorded" grep -q 'still_classifier_errors_total{backend="vit"}' <<<"$R"
check "metrics: really fetched (not an empty reply)" grep -q '^still_info' <<<"$R"
check "metrics: classifier skips counted (header-less range)" grep -q 'still_classifier_skipped_total{reason="no-header"} [1-9]' <<<"$R"
check "metrics: no paths or hosts leak" bash -c "! grep -qE '/media/|twimg|cdninstagram' <<<\"\$0\"" "$R"
R="$(client 11 "http://$SUB.2:9090/signals")"
check "admin /signals: every device, counts only, no binding" bash -c "python3 -c 'import json,sys; t=sys.stdin.read().split(\"\r\n\r\n\",1)[1]; d=json.loads(t)[\"devices\"]; assert set(d)=={\"teen\",\"adult\",\"strict\",\"lenient\",\"loadtest\"}, d; assert d[\"teen\"][\"traffic\"][\"x\"][\"n\"][\"x-native\"]==2; assert all(\"binding\" not in v[\"canary\"] for v in d.values()); assert \"CFNetwork\" not in t and \"twimg\" not in t' <<<\"\$0\"" "$R"
R="$(client 10 "http://$SUB.2:9090/signals")"
# Refused at the socket: no HTTP status line at all, and curl reports the dropped connection.
check "admin /signals from a non-admin device refused" bash -c "! grep -q '^HTTP/' <<<\"\$0\" && grep -qiE 'curl: \\((52|56|7)\\)' <<<\"\$0\"" "$R"
UP_BEFORE="$(grep -c ' /signals' "$W/work/upstream.log" 2>/dev/null || true)"
R="$(fetch 11 pbs.twimg.com '/signals')"
check "proxy :443 never serves /signals (admin device)" bash -c "! grep -q 'devices' <<<\"\$0\" && ! grep -q 'canary' <<<\"\$0\"" "$R"
R="$(fetch 10 pbs.twimg.com '/signals')"
check "proxy :443 never serves /signals (filtered device)" bash -c "! grep -q 'devices' <<<\"\$0\" && ! grep -q 'canary' <<<\"\$0\"" "$R"
UP_AFTER="$(grep -c ' /signals' "$W/work/upstream.log" 2>/dev/null || true)"
check "...it is forwarded upstream like any media path" test "$((UP_AFTER - ${UP_BEFORE:-0}))" -eq 2
R="$(client 11 "http://$SUB.2:443/signals")"
check "proxy port in plain HTTP: no signals" bash -c "! grep -q 'devices' <<<\"\$0\"" "$R"

echo "==> classifier outage: fail closed vs fail open"
touch "$W/work/down"
R="$(fetch 10 pbs.twimg.com '/media/new1.jpg?s=0.01')"
check "teen (closed): blocked while classifier down" grep -qi '^x-still-media: blocked' <<<"$R"
R="$(fetch 11 pbs.twimg.com '/media/new2.jpg?s=0.01')"
check "adult (open): shown while classifier down" grep -q 'SCORE=0.01' <<<"$R"
B="$(probe_until 10 'b["signals"]["canary"]["status"] == "unavailable"')"
jcheck "canary: reports unavailable during the outage" "$B" 'b["signals"]["canary"]["status"] == "unavailable"'
rm -f "$W/work/down"
R="$(fetch 10 pbs.twimg.com '/media/new1.jpg?s=0.01')"
check "outage not cached: allowed once classifier is back" grep -q 'SCORE=0.01' <<<"$R"

echo "==> hot reload: pausing a device"
python3 "$ROOT/scripts/stilladm.py" device pause adult >/dev/null
sleep 6
R="$(fetch 11 pbs.twimg.com '/media/a.jpg?s=0.40')"
check "paused device refused without restart" bash -c "! grep -q 'SCORE=' <<<\"\$0\"" "$R"

echo "==> load: images never queue behind video (classifier: 3 slots, video 1.5 s, image 0.1 s)"
# Its own device whose chain starts with the healthy backend, so the deliberately
# down vit backend's 2 s timeout doesn't hide the queueing being measured.
# 20 videos in parallel, then 10 images timed while they are in flight.
docker run --rm -d --name $P-loadvideo --network $NET --ip "$SUB.16" --user "$UIDGID" -v "$W/state/ca:/ca:ro" \
  --entrypoint sh curlimages/curl:8.11.1 -c "for i in \$(seq 1 20); do curl -s -o /dev/null --max-time 60 --cacert /ca/ca.crt \
  --resolve video.twimg.com:443:$SUB.2 \"https://video.twimg.com/ext_tw_video/7\${i}00/pu/load/v.mp4?s=0.01\" & done; wait" >/dev/null
sleep 1.5
TIMES="$(docker run --rm --network $NET --ip "$SUB.15" --user "$UIDGID" -v "$W/state/ca:/ca:ro" --entrypoint sh \
  curlimages/curl:8.11.1 -c "for i in \$(seq 1 10); do curl -s -o /dev/null -w '%{time_total}\n' --max-time 30 --cacert /ca/ca.crt \
  --resolve pbs.twimg.com:443:$SUB.2 \"https://pbs.twimg.com/media/load/img\$i.jpg?s=0.01\"; done")"
docker wait $P-loadvideo >/dev/null 2>&1 || true
read IMG_MED_MS IMG_MAX_MS < <(python3 -c 'import sys,statistics as s; t=[float(x) for x in sys.argv[1].split()] or [99]; print(int(s.median(t)*1000), int(max(t)*1000))' "$TIMES")
echo "  image times (s): $(echo $TIMES | tr '\n' ' ')  median=${IMG_MED_MS} ms max=${IMG_MAX_MS} ms"
# Median and a looser max (each sample includes a fresh TLS handshake), so a busy
# CI runner doesn't flake; main's checkpoint fails the max by seconds.
check "load: image median under 500 ms while 20 videos classify" test "$IMG_MED_MS" -lt 500
check "load: image max under 1500 ms while 20 videos classify" test "$IMG_MAX_MS" -lt 1500
check "load: all 20 videos and 10 images reached the classifier (capped, not skipped)" \
  bash -c "test \"\$(grep -c '^video' '$W/work/load.log')\" = 20 && test \"\$(grep -c '^image' '$W/work/load.log')\" = 10"

if [[ -n "${AUTOSCROLL_IMG:-}" ]]; then
  echo "==> feed scroller: media hosts via the checkpoint, only its pinned CA trusted"
  SPKI="$(openssl x509 -in "$W/state/ca/ca.crt" -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | openssl enc -base64)"
  WRONG="$(openssl x509 -in "$W/work/upstream-ca.pem" -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | openssl enc -base64)"
  R="$(docker run --rm --network $NET --ip "$SUB.15" --user "$UIDGID" -e HOME=/tmp -e DISPLAY=:99 --shm-size 512m \
       --entrypoint sh -v "$HERE/autoscroll_routing.py:/t.py:ro" "$AUTOSCROLL_IMG" \
       -c "Xvfb :99 -screen 0 1280x900x24 -nolisten tcp >/dev/null 2>&1 & sleep 1; python /t.py $SUB.2 '$SPKI' '$WRONG'" 2>&1 | tail -1)"
  echo "  $R"
  jcheck "scroller: image fetched through the checkpoint with the CA pinned by SPKI" "$R" 'b["pinned"].get("status") == 200 and b["pinned"].get("upstream_body") is True'
  jcheck "scroller: a different pin is refused with a certificate error (no blanket trust)" "$R" 'b["wrong_pin"].get("error") == "cert"'
  jcheck "scroller: managed policy in effect (no browsing history kept)" "$R" 'b["history_urls"] == 0'
  jcheck "scroller: *.cdninstagram.com is routed through the checkpoint too" "$R" 'b["wildcard"].get("status") == 200 and b["wildcard"].get("upstream_body") is True'
fi

echo "==> proof signals: persistence"
T0="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
docker restart $P-checkpoint >/dev/null
wait_ready "$T0" || echo "  (checkpoint slow to restart)"
sleep 3
B="$(probe_body 10)"
jcheck "signals: native history survives a restart" "$B" 'b["signals"]["traffic"]["x"]["n"].get("x-native") == 2'
# Written at most every 30 s, and on shutdown (the restart above).
check "signals: attribution file has classes, never User-Agents" bash -c "f='$W/state/cache/signals/attribution.json'; test -s \"\$f\" && grep -q x-native \"\$f\" && ! grep -qE 'CFNetwork|Mozilla|twimg|/media/' \"\$f\""

echo "==> privacy"
LOGS="$(docker logs $P-checkpoint 2>&1)"
check "teen (reporting=keys): blocked lines carry a ref, no URL" bash -c "grep 'device=teen' <<<\"\$0\" | grep -q ref= && ! grep 'device=teen' <<<\"\$0\" | grep -q 'url='" "$LOGS"
check "no blocked line logs a URL, whatever the reporting level" bash -c "! grep 'blocked ' <<<\"\$0\" | grep -q 'url='" "$LOGS"
check "adult (reporting=urls): its block line carries a ref and no path" bash -c "grep 'device=adult' <<<\"\$0\" | grep 'blocked' | grep -q 'ref=[0-9a-f]\{16\}' && ! grep -q 'AdultBlockedPath' <<<\"\$0\"" "$LOGS"
check "no User-Agent strings in the log" bash -c "! grep -qE 'CFNetwork|Mozilla/5' <<<\"\$0\"" "$LOGS"
check "no request paths anywhere in the log" bash -c "! grep -qE '/media/|/ext_tw_video' <<<\"\$0\"" "$LOGS"
check "cache holds only hashed names" bash -c "cd '$W/state/cache' && ! ls | grep -vE '^([0-9a-f]{64}|flag-[0-9a-f]{64})\.json$|^inits$|^signals$|^ref\.key$'"
check "cache holds no media bytes" bash -c "! grep -rq SCORE '$W/state/cache'"
check "ref key: 32 bytes, mode 0600, never in the log" bash -c "f='$W/state/cache/ref.key'; test \"\$(stat -c %s \"\$f\")\" = 32 && test \"\$(stat -c %a \"\$f\")\" = 600 && ! docker logs $P-checkpoint 2>&1 | grep -qi \"\$(od -An -tx1 \"\$f\" | tr -d ' \\n' | cut -c1-16)\""
check "classifier never receives a URL (no X-Url header)" bash -c "! grep -q 'X-Url' '$W/work/headers.log' 2>/dev/null && test -s '$W/work/headers.log'"

echo
if [[ $FAILS -eq 0 ]]; then echo "ALL PASSED"; else echo "$FAILS FAILED"; docker logs $P-checkpoint 2>&1 | tail -40; fi
exit $FAILS
