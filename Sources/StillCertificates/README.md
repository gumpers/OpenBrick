# StillCertificates

Still's per-device CA, the leaf certificates the packet tunnel presents for
media hosts, the plain certificate file the App Store app hands to iOS
(`CertificateFile`, `Still.cer`), and a VPN configuration profile builder
for contributor and self-hosted testing only. The App Store app never
delivers a configuration profile
(`docs/ON-DEVICE-MEDIA-FILTER.md` 2.2). It's pure Swift with Foundation
only, and builds and tests on Linux. It depends on `StillMedia` for the zone
table (`InterceptionZones`) and SHA-256.

## What it builds

- **CA** (`CertificateAuthority.generate`): v3, random 16-byte serial,
  `CN=Still on-device filter, O=Still`, valid for 730 days starting an hour
  back, ECDSA P-256 with SHA-256. It has these extensions: basicConstraints
  (critical, CA, pathLen 0), keyUsage (critical, keyCertSign and cRLSign),
  nameConstraints (critical, permitted `dNSName` for each zone in
  `InterceptionZones.all`: `twimg.com`, `cdninstagram.com`, `fbcdn.net`) and
  subjectKeyIdentifier.
- **Leaf** (`issueLeaf(for:publicKeyX963:)`): valid for seven days, starting
  an hour back, and never past the CA's own end date. It follows Apple's TLS
  rules (HT210176): the DNS name in subjectAltName, extendedKeyUsage
  serverAuth, and at most 398 days of validity. It also has keyUsage
  digitalSignature, basicConstraints CA:FALSE and authorityKeyIdentifier.
  Hosts outside the zones, wildcards and IP literals throw.
- **Leaf cache** (`LeafCertificateCache`): an LRU by host with an injectable
  clock. It re-mints a leaf when less than a day of validity is left.
- **Profile** (`VPNProfile.mobileconfig()`): an unsigned XML plist with a
  `com.apple.vpn.managed` payload for Still's packet tunnel and a
  `com.apple.security.root` payload holding the CA certificate. Payload UUIDs
  come from the CA fingerprint. See the comment in `VPNProfile.swift` for
  the Apple keys used and the DPLA 3.3.5(A) caveat: Apple hasn't confirmed
  this delivery yet (it needs Apple's approval).

Keys never pass through this module. Signing goes through `CertificateSigner`.
On iOS, wrap a Secure Enclave or Keychain `SecKey`:

```swift
struct SecKeySigner: CertificateSigner, @unchecked Sendable {
    let key: SecKey
    let publicKeyX963: [UInt8]   // SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!)
    func sign(_ tbs: [UInt8]) throws -> [UInt8] {
        var error: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, Data(tbs) as CFData, &error) else {
            throw error!.takeRetainedValue() as Error
        }
        return Array(sig as Data) // already a DER ECDSA-Sig-Value
    }
}
```

## Tests

```sh
docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$PWD":/w -w /w swift:6.2 swift test --filter StillCertificatesTests
scripts/test-certificates-openssl.sh
```

The XCTests cover the DER encoding and the certificate structure, using a
fake signer. The script makes real signatures. In the swift:6.2 image it
generates throwaway P-256 keys and runs `OpenSSLArtifactTests` (skipped
otherwise), which signs through `openssl dgst -sha256 -sign`. That way no
Swift package is added just for tests. OpenSSL then checks the output, in
the image and on the host. It confirms the name constraints, verifies leaves
for X and Instagram hosts, and rejects a leaf for `example.com` minted past
the guard with "permitted subtree violation". Python's `plistlib` checks the
profile. All of it goes to a temp dir that's deleted afterwards.

## Not verified here

iOS trust evaluation (`SecTrustEvaluateWithError` with the SSL policy after
the user turns on full trust), profile installation, and whether the X and
Instagram apps accept these leaves all need a device.
