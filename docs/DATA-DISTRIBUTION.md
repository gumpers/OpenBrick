# Signed data distribution

S3 publishes small, public, signed bundles for the media host table and the URL-filter datasets. The app can update these files without an App Store release, while the compiled `InterceptionZones` table stays the authority for certificate and DNS coverage.

## Bundle format

`manifest.json` is UTF-8 JSON encoded with sorted keys, compact separators, and no trailing newline. The detached `manifest.sig` is a DER ECDSA signature made with P-256 and SHA-256 over those exact bytes. The app pins the maintainer's public key in the app bundle; the manifest never supplies a replacement key.

The manifest contains:

```json
{"artifacts":[{"mediaType":"application/json","name":"media-hosts.json","sha256":"0000000000000000000000000000000000000000000000000000000000000000","size":123}],"createdAt":1790000000,"expiresAt":1792592000,"formatVersion":1,"sequence":42}
```

Times are Unix seconds. `sequence` is strictly increasing. Artifact names are flat filenames, and the verifier checks the declared size and SHA-256, total and per-file caps, canonical re-encoding, signature, creation time, and expiry. A candidate cannot install if it is expired, malformed, replayed, outside the size budget, or signed by another key.

`media-hosts.json` is the `StillData.MediaHostTable` representation of `StillMedia.PlatformTable`: ordered platforms and host patterns (`host`, `*.zone`, or `prefix*.zone`). Its `zones` field must exactly equal the app's compiled `InterceptionZones.all`. Every exact host and pattern zone is checked against those zones. Adding `example.com`, or changing a zone, therefore fails before installation; a new CA name constraint requires an app release.

`DataStore` writes a verified envelope with Foundation's atomic file option. The previous envelope is left untouched until the new one passes every check. On startup the signature and artifact hashes are checked again. The last accepted bundle remains usable if a CDN fetch or a later candidate fails. An expired new bundle is rejected; an already-installed bundle is retained until a valid replacement arrives.

The future iOS adapter must implement `SignatureVerifier` with `SecKeyVerifySignature` and `.ecdsaSignatureMessageX962SHA256` against that pinned public key. Linux tests use `openssl dgst -sha256 -verify`; no Swift crypto package is added. App wiring, downloading, scheduling, and public-key pinning are not implemented by this module. The existing URL files are examples and must be built for the intended deployment before publication.

## Publishing locally

```sh
openssl ecparam -name prime256v1 -genkey -noout -out /secure/release-key.pem
scripts/publish-data.sh /secure/release-key.pem 42 /tmp/still-data-42
scripts/test-data-openssl.sh
```

The publisher copies `data/media-hosts.json`, `Native/URLData/url-prefilter.json`, and `Native/URLData/prefilter.bin`, writes the manifest, and signs it. It never uploads. The output directory must not already exist, which prevents accidental mixing of sequences.

The release key lives off-repo in the maintainer's approved secret storage. The maintainer holds custody and authorises every signing operation; it must never be committed, put in CI logs, or copied into an app build. Only the public key is pinned in the app. Generate throwaway keys in a temporary directory for tests.

## Fetch and update policy

The app uses an HTTPS CDN URL, bounds the response before buffering it, verifies the complete bundle, and installs only after verification. It checks at most once per day. A successful check schedules the next one in 20–28 hours with random jitter. A failure uses exponential backoff (1 hour, 2 hours, 4 hours, then 24 hours maximum), with independent random jitter of ±20%. Launch, foreground, and a background refresh may trigger a check, but they share the same persisted schedule so retries cannot become a request loop.

The update endpoint is anonymous and cacheable. The app sends no account identifier, device identifier, or current sequence. A CDN outage leaves the last-good data in place. A stale bundle can make a newly moved host fail closed until a valid update arrives; that is safer than accepting an unsigned host or widening the CA's scope.

## CDN and threat model

Cloudflare R2 is a reasonable first CDN origin: public read objects behind a cache, immutable sequence paths, and a short `latest.json` pointer if needed. The current R2 pricing page lists Standard storage at **$0.015/GB-month**, Class A operations at **$4.50 per million**, Class B reads at **$0.36 per million**, and free egress to the Internet. See [Cloudflare R2 pricing](https://developers.cloudflare.com/r2/pricing/). At this bundle size and daily polling, storage and reads are well below one dollar per month for the expected user base; confirm current prices before spending.

The signature protects integrity and authenticity when a CDN, cache, DNS response, or network is compromised. HTTPS protects transport and avoids needless tampering. Sequence numbers stop an attacker replaying an older signed bundle while the installed state is intact; expiry prevents a stale bundle from being newly installed after its deadline. An accepted last-good bundle remains usable past expiry. Size and filename checks prevent resource exhaustion and path traversal. The host-table zone check prevents a release-data mistake from asking a name-constrained CA to cover a host it cannot legally cover.

The signature does not hide the public datasets, prove that a host still serves media, or recover from a stolen release key. Local deletion or rollback of the entire store can reset the sequence; protecting against a hostile local actor requires a separately protected high-water mark. The caller must serialize store access across processes and threads. A stolen key requires an app release that pins a replacement public key. A CDN account can be replaced without changing the trust key; the app should keep a small list of approved HTTPS origins only if a future migration needs it.

## Cadence and ownership

- Host table: update when X or Instagram changes CDN names; keep the sequence monotonic and run the OpenSSL and Linux tests before publication.
- URL datasets: weekly or when a high-confidence feed changes; publish the datasets and host table in one sequence so the app sees a coherent pair.
- App release: only for a new CA zone, a public-key rotation, a format change, or a verifier bug.

The maintainer must provide or approve the CDN account and billing owner, choose the public read/cache policy, and keep the release key in off-repo custody. The public key pin, CDN origin, and maximum caps are release engineering decisions that need review before a production app update.
