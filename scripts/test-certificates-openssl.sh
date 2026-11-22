#!/usr/bin/env bash
# Verify StillCertificates output with OpenSSL and Python's plistlib.
#
# 1. In the swift:6.2 image, generate throwaway P-256 keys and run
#    OpenSSLArtifactTests, which mints a CA, leaves and the VPN profile
#    signed with `openssl dgst -sha256 -sign` (no extra Swift package).
# 2. Check them with OpenSSL, in the image and on the host when it has
#    openssl, then parse the profile with the host's python3.
# Keys and certificates live only in a temp dir that is deleted on exit.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
out="$tmp/out"
mkdir -p "$out"

docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -e STILL_CERT_OUT=/out \
    -v "$root":/w -w /w -v "$out":/out swift:6.2 bash -euo pipefail -c '
openssl ecparam -name prime256v1 -genkey -noout -out /out/ca-key.pem
openssl ecparam -name prime256v1 -genkey -noout -out /out/leaf-key.pem
swift test --filter StillCertificatesTests.OpenSSLArtifactTests 2>&1 | grep -E "error|passed|failed|skipped" | grep -v "^\[" || true
test -s /out/ca.pem'

cat > "$tmp/check.sh" <<'CHECK'
set -euo pipefail
cd "$1"
fail() { echo "FAIL: $*"; exit 1; }
echo "openssl: $(openssl version)"

ca_text="$(openssl x509 -in ca.pem -noout -text)"
grep -q "X509v3 Name Constraints: critical" <<<"$ca_text" || fail "name constraints not critical"
for zone in twimg.com cdninstagram.com fbcdn.net; do
    grep -q "DNS:$zone\$" <<<"$ca_text" || fail "no permitted DNS:$zone"
done
grep -A1 "Basic Constraints: critical" <<<"$ca_text" | grep -q "CA:TRUE, pathlen:0" || fail "basicConstraints"
grep -A1 "Key Usage: critical" <<<"$ca_text" | grep -q "Certificate Sign, CRL Sign" || fail "CA keyUsage"
grep -q "Subject Key Identifier" <<<"$ca_text" || fail "SKI"
grep -q "Signature Algorithm: ecdsa-with-SHA256" <<<"$ca_text" || fail "signature algorithm"
grep -q "Subject: O *= *Still, CN *= *Still on-device filter" <<<"$ca_text" || fail "subject"
openssl x509 -in ca.der -inform DER -noout || fail "ca.der"
echo "CA extensions as expected:"
sed -n '/X509v3 extensions/,/Signature Algorithm/p' <<<"$ca_text" | sed '$d'
openssl verify -x509_strict -CAfile ca.pem ca.pem >/dev/null || fail "CA self-signature"

for host in pbs.twimg.com video.twimg.com scontent-lhr8-1.cdninstagram.com scontent.xx.fbcdn.net; do
    openssl verify -x509_strict -purpose sslserver -verify_hostname "$host" -CAfile ca.pem "leaf-$host.pem" \
        || fail "leaf for $host did not verify"
done
leaf_text="$(openssl x509 -in leaf-pbs.twimg.com.pem -noout -text)"
grep -q "DNS:pbs.twimg.com" <<<"$leaf_text" || fail "leaf SAN"
grep -A1 "Extended Key Usage" <<<"$leaf_text" | grep -q "TLS Web Server Authentication" || fail "leaf EKU"
grep -A1 "Key Usage: critical" <<<"$leaf_text" | grep -q "Digital Signature" || fail "leaf keyUsage"
grep -A1 "Basic Constraints: critical" <<<"$leaf_text" | grep -q "CA:FALSE" || fail "leaf basicConstraints"
grep -q "Authority Key Identifier" <<<"$leaf_text" || fail "leaf AKI"
start="$(openssl x509 -in leaf-pbs.twimg.com.pem -noout -startdate | cut -d= -f2)"
end="$(openssl x509 -in leaf-pbs.twimg.com.pem -noout -enddate | cut -d= -f2)"
days=$(( ($(date -d "$end" +%s) - $(date -d "$start" +%s)) / 86400 ))
[ "$days" -le 398 ] || fail "leaf validity $days days"
echo "leaf validity: $start to $end"

if result="$(openssl verify -CAfile ca.pem leaf-outside-example.com.pem 2>&1)"; then
    fail "example.com leaf verified: $result"
fi
grep -qi "subtree violation\|name constraint" <<<"$result" || fail "example.com failed for another reason: $result"
echo "example.com rejected as expected: $(grep -i 'error' <<<"$result" | head -1)"
CHECK

echo "== OpenSSL in swift:6.2"
docker run --rm --user "$(id -u):$(id -g)" -v "$out":/out:ro -v "$tmp/check.sh":/check.sh:ro swift:6.2 bash /check.sh /out
if command -v openssl >/dev/null; then
    echo "== OpenSSL on host"
    bash "$tmp/check.sh" "$out"
else
    echo "== host has no openssl; container check only"
fi

echo "== plistlib"
python3 -I - "$out" <<'PY'
import plistlib, sys, pathlib
out = pathlib.Path(sys.argv[1])
with open(out / "Still.mobileconfig", "rb") as f:
    p = plistlib.load(f)
assert p["PayloadType"] == "Configuration" and p["PayloadVersion"] == 1, p
assert p["PayloadDisplayName"] == "Still" and p["PayloadRemovalDisallowed"] is False
types = [x["PayloadType"] for x in p["PayloadContent"]]
assert types == ["com.apple.vpn.managed", "com.apple.security.root"], types
vpn, root = p["PayloadContent"]
assert vpn["VPNType"] == "VPN" and vpn["VPNSubType"] == "dev.openbrick.still.phone-protection", vpn
assert vpn["VPN"]["AuthenticationMethod"] == "Password" and vpn["VPN"]["RemoteAddress"] == "127.0.0.1", vpn
assert vpn["VPN"]["ProviderBundleIdentifier"] == "dev.openbrick.still.phone-protection.media-tunnel", vpn
assert root["PayloadContent"] == (out / "ca.der").read_bytes(), "root payload is not the CA DER"
uuids = {x["PayloadUUID"] for x in [p, vpn, root]}
assert len(uuids) == 3, uuids
print("profile OK:", types, "VPNSubType", vpn["VPNSubType"], "provider", vpn["VPN"]["ProviderBundleIdentifier"])
PY
echo "certificates: all OpenSSL and plist checks passed"
