#!/bin/sh
# Deploy the hosted PIR service to Fly.io (docs/PIR-HOSTING.md). By default it only PRINTS
# the plan; --apply runs it. It needs the maintainer's account (fly auth login) and their choice of domain.
#
#   Server/PIRHosting/deploy.sh --app NAME --org ORG --domain example.com \
#       --issuer-key PATH --service-config PATH [--apply]
#
# Order: checks -> app -> secrets -> deploy (1 machine) -> stopped standby -> certificates -> conformance.
# DNS records are printed for the maintainer to add; nothing here touches DNS.
set -eu
cd "$(dirname "$0")/../.."
APPLY=0 APP="" ORG="" DOMAIN="" KEY="" CONFIG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=1 ;;
    --app) shift; APP="$1" ;; --org) shift; ORG="$1" ;; --domain) shift; DOMAIN="$1" ;;
    --issuer-key) shift; KEY="$1" ;; --service-config) shift; CONFIG="$1" ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac; shift
done
fail() { echo "deploy.sh: $*" >&2; exit 2; }
[ -n "$APP" ] && [ -n "$ORG" ] && [ -n "$DOMAIN" ] && [ -n "$KEY" ] && [ -n "$CONFIG" ] || fail "--app, --org, --domain, --issuer-key and --service-config are all required"
grep -q '^app = "REPLACE-WITH-APP-NAME"' Server/PIRHosting/fly.toml && [ "$APPLY" = 1 ] && fail "set app in Server/PIRHosting/fly.toml to $APP first"
for f in "$KEY" "$CONFIG"; do
  [ -f "$f" ] || fail "$f missing"
  [ "$(stat -c %a "$f" 2>/dev/null || stat -f %Lp "$f")" = 600 ] || fail "$f must be mode 0600"
done
python3 Server/PIRHosting/publish-shards.py verify Server/PIRHosting/build/dataset || fail "no verified dataset in Server/PIRHosting/build/dataset (run publish-shards.py)"
# The dataset, the app's Bloom manifest and the service config must all name this domain and this build.
python3 Server/PIRHosting/publish-shards.py check-deploy Server/PIRHosting/build/dataset --domain "$DOMAIN" \
  --service-config "$CONFIG" --app-manifest Native/URLData/url-prefilter.json || fail "the dataset doesn't match this deployment (above)"

run() { if [ "$APPLY" = 1 ]; then echo "+ $*"; "$@"; else echo "would run: $*"; fi; }

if [ "$APPLY" = 1 ]; then command -v fly >/dev/null || fail "install flyctl"; fly auth whoami >/dev/null || fail "fly auth login first"; fi
if [ "$APPLY" = 1 ] && fly apps list --json | grep -q "\"Name\": *\"$APP\""; then echo "app $APP exists"; else run fly apps create "$APP" --org "$ORG"; fi

# Secrets: base64, as Fly requires for [[files]]. printf is a shell builtin, so values never appear in a
# process list, and nothing is echoed.
if [ "$APPLY" = 1 ]; then
  printf 'PIR_ISSUER_KEY_PEM=%s\nPIR_SERVICE_CONFIG_JSON=%s\n' "$(base64 < "$KEY" | tr -d '\n')" "$(base64 < "$CONFIG" | tr -d '\n')" \
    | fly secrets import --stage --app "$APP" >/dev/null
  echo "+ fly secrets import --stage (PIR_ISSUER_KEY_PEM, PIR_SERVICE_CONFIG_JSON; values not shown)"
else
  echo "would run: fly secrets import --stage --app $APP  <- PIR_ISSUER_KEY_PEM, PIR_SERVICE_CONFIG_JSON (base64 of $KEY, $CONFIG)"
fi

# The repository root is the build context; the ignore file keeps everything but the vendored service
# and the published dataset out of what's uploaded to Fly's builder.
run fly deploy . --app "$APP" --config Server/PIRHosting/fly.toml --dockerfile Server/PIRHosting/Dockerfile \
  --ignorefile Server/PIRHosting/Dockerfile.dockerignore --ha=false --strategy immediate --remote-only
if [ "$APPLY" = 1 ]; then
  # The active machine is the one that isn't a standby. Wait for it, then check it actually serves:
  # an issuer key the service can't read stops it (it never falls back to a temporary key).
  ACTIVE=$(fly machines list --app "$APP" --json | python3 -c 'import json,sys; ms=[m for m in json.load(sys.stdin) if not m.get("config",{}).get("standbys")]; print(ms[0]["id"] if len(ms) == 1 else "")')
  [ -n "$ACTIVE" ] || fail "expected exactly one active (non-standby) machine after deploy; see fly machines list --app $APP"
  fly machine wait "$ACTIVE" --app "$APP" --state started --wait-timeout 120s || fail "machine $ACTIVE didn't start; see fly logs --app $APP"
  ok=0; for _ in $(seq 1 30); do curl -sf --max-time 10 "https://$APP.fly.dev/.well-known/private-token-issuer-directory" >/dev/null && { ok=1; break; }; sleep 4; done
  [ "$ok" = 1 ] || fail "https://$APP.fly.dev doesn't serve the issuer directory; check fly logs --app $APP (unreadable secret files?)"
  # The served token key must be the public half of the key file given here, not some other key.
  served=$(curl -sf --max-time 10 "https://$APP.fly.dev/.well-known/private-token-issuer-directory" | python3 -c 'import json,sys; print(json.load(sys.stdin)["token-keys"][0]["token-key"])')
  python3 Server/PIRHosting/check-issuer.py --same-key "$KEY" "$served" || fail "the service's token key isn't the public half of $KEY"
  STANDBYS=$(fly machines list --app "$APP" --json | python3 -c 'import json,sys; print(sum(1 for m in json.load(sys.stdin) if m.get("config",{}).get("standbys")))')
  [ "$STANDBYS" -gt 0 ] && echo "standby exists" || run fly machine clone "$ACTIVE" --app "$APP" --region syd --standby-for "$ACTIVE"
else
  echo "would wait for the active machine and check https://$APP.fly.dev/.well-known/private-token-issuer-directory answers"
  echo "would run: fly machine clone <active-id> --app $APP --region syd --standby-for <active-id>"
fi
run fly certs add "pir.$DOMAIN" --app "$APP"
run fly certs add "issuer.$DOMAIN" --app "$APP"
cat <<MSG
The maintainer adds DNS (this script never does): pir.$DOMAIN and issuer.$DOMAIN as CNAME to $APP.fly.dev,
plus any validation record 'fly certs show <host> --app $APP' lists. Then:
  python3 Server/PIRHosting/check-issuer.py https://issuer.$DOMAIN --production
MSG
