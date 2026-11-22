# Privacy, trust and recovery

## Data handling

Default processing stays on the device. Still retains only policy preferences, optional host exceptions, public list packs and update-attempt timestamps in its own Application Support directory. `--state-directory PATH` can isolate Mac test state. Source/test fixtures use reserved `.test` destinations. A request's hostname exists briefly in memory to make a decision and connect; it is not written as history or telemetry.

There are no accounts, analytics, crash uploads, cloud classifiers, page-content uploads, screenshot uploads or browser-history records. Test screenshots contain only this app's interface and synthetic state and are included in the repository. Still does not capture screenshots during normal operation. Exceptions may be sensitive: app state is excluded from sharing archives and is not stored in the repository by default.

The explicit proxy forwards traffic to its intended destination when allowed. The destination and normal network infrastructure still see their usual connection metadata. HTTP is plaintext; HTTPS remains encrypted end to end by the client and origin. Still does not install certificates, replace TLS verification or bypass certificate pinning.

## Local model

Optional advice uses **SystemLanguageModel.default** from Apple's FoundationModels framework, gated by opt-in and runtime availability. It uses a fresh session with a single normalized host spelling, no page text or images. It does not select Apple's separate cloud model. Model availability, refusals or errors return unknown. Domain spelling is weak evidence of actual site content, so AI advice is displayed in the lab and never enforced as a blocking decision. The deterministic unknown-host heuristic is the actual local fallback used by traffic enforcement. No downloaded third-party model or API credential is required. Model inference did not run on this Mac because the system reported unavailable.

## List updates

Publisher: [ShadowWhisperer/BlockLists](https://github.com/ShadowWhisperer/BlockLists), explicit [Unlicense at the pinned commit](https://github.com/ShadowWhisperer/BlockLists/blob/d83f7df1f24b8641b04574de348e066298893473/LICENSE). Bundled Adult/Gambling/Malware lists are from commit `d83f7df1f24b8641b04574de348e066298893473`; exact raw hashes are in ListStore.swift and the research notes. Licence declaration is verified; independent completeness, accuracy or every upstream provenance chain is not audited. False positives are possible.

At startup and while open, an enabled automatic update checks at most daily. A failed attempt is also backed off until the next day; manual retries remain available. GitHub sees the IP and generic public-list requests, never visited hosts. Requests use ephemeral sessions, normal platform certificate validation, no cookies/cache, no auth tokens and no redirects. Downloads have time and16 MB limits; metadata is bounded and must name a 40-character revision. Each list is fetched using that immutable revision. Changed upstream licence, malformed entries, future/older metadata and implausible category-size changes are rejected. Nothing is installed until every category validates and the atomic save succeeds.

**Authenticity boundary:** normal HTTPS, GitHub and the named upstream maintainer. Downloaded SHA256 values record provenance; they are not independent publisher signatures. A compromised upstream account can publish bad data that passes these guards. The local cache envelope detects accidental corruption, not a malicious local user who can rewrite both payload and digest. Offline authenticity of new releases is not claimed. A future signed-distribution pipeline needs a separately approved real signing authority; no credentials or private keys were created here. The separate Apple URL-artifact loader already requires a code-signed bundle artifact or a configured Ed25519 public key/signature for mutable artifacts; a genuine loopback-development artifact and real encrypted local service tests are now supplied, while production service/signing keys are not provisioned.

## Recovery and failures

- **Five-minute pause:** overrides local rules for new decisions; expires automatically. UI refreshes status every 30 seconds; engine checks actual time per request.
- **Stop local proxy:** closes the listener and existing proxy sessions. Stopping and quitting do not change Wi-Fi, DNS, profiles or system proxy settings.
- **If you later configure a client manually:** restore that client's previous proxy setting before quitting Still. An explicitly configured client cannot connect through a stopped listener. This build never configures it for you.
- **Update/network failure:** preserve the last good list pack. Unreachable proxy destinations return502; malformed requests fail locally. No trusted pack means no startable local proxy. The inactive native Mac adapter fails open when it lacks usable metadata/data.
- **Permission denied:** no OS activation is attempted; the labelled UI preview is a simulation. A future approved deployment should initially use Apple's fail-open recovery mode and must test actual OS failure/consent behavior.
- **Strict mode false positives:** add a host allow exception or pause locally. Explicit block exceptions beat allows. The app places no password/removal lock on the owner.

No production device was supervised and no existing managed-device restriction was bypassed. User authorization is still required before any actual extension activation, network/DNS change, profile/certificate installation, credentials, paid service or publication.

## Enforcement continuation

The Still browser uses a nonpersistent WebKit data store. Site addresses and rendered pages exist in memory during the session; websites still receive ordinary requests you deliberately make. Compiled WebKit rule caches contain public category lists, not browsing history. Optional media prevention blocks requests before loading; it does not capture pixels. A denied navigation retains only an explanatory UI message; there is no event/history database.

The Mac provider briefly holds up to64KiB of outbound metadata per undecided TCP flow, with a512-flow cap. It retains no payload, hostname log, screenshot or page content. HTTP Host/SNI inspection does not decrypt encrypted traffic. Policy snapshots and public lists persist; synthetic probe files contain only ports, nonce, expiry, policy hash and receipt timestamp. Probe origins bind only IPv4 loopback and terminate after the test.

The vendored PIR service has request/error-log middleware and per-query timing logging removed. Its `/report` endpoint is not registered; the integration test verifies404. On OS27+, the host explicitly leaves reportEndpoint unset. The local encrypted test uses loopback, no Apple OHTTP relay and no user authorization credentials. Production hosting will still expose service/connection timing and needs an operator-defined minimal-retention policy, Apple relay onboarding, TLS, durable Privacy Pass issuer-key operations, rate limits and authenticated access. Those have not been deployed. Upstream is a functional example, not a production assurance.

No service token is checked into source or an `.env`. The native host's existing-token field is secure and memory-only in our app; an approved activation passes it to Apple's manager for system configuration. It is cleared after an activation attempt. No token, account, signing identity, root certificate or production key was created. App Group identifiers and public test domains are not secrets.

Mutable native URL artifacts require a manifest signature anchored in the signed extension; no signing key has been created. The bundled development artifact is covered by a future app signature and is pinned to the matching local database. Development datasets are valid for seven days. The checked-in release manifest is rebuilt weekly by CI with a 45-day window, and CI fails when fewer than 14 days remain. Either way, a stale binary refuses to start/fetch; iPhone fail-open preserves connectivity, so an expired dataset must never be reported as protection. Public feed updates do not silently deploy new PIR versions.
