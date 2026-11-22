# Enforcement audit and coverage

Evidence:23 October2026. No native extension is installed. No OS network setting was changed.

## Trace a request

1. **Ordinary Safari/Chrome/Firefox/app today:** goes through the device's existing network stack to its destination. Still's loopback process does not intercept it. Starting that process is not protection.
2. **Still private browser:** the Open control stays disabled until trusted list-derived WebKit rules compile and install. A navigation delegate evaluates local categories, unknown-site policy, exceptions and schedules before loading pages/frames. WebKit content rules stop listed resource requests before the origin receives them. Inline accessible content is not automatically classified. The optional media setting blocks every image/media request; it does not selectively recognize nudity.
3. **Explicit proxy client:** client explicitly connects to127.0.0.1; bounded parser validates destination; StillCore decides before opening origin. Deny returns403. Allow sends HTTP GET/HEAD or relays opaque CONNECT443 bytes. Existing tunnels are not reclassified. Other connections bypass it.
4. **Signed, activated Mac provider (source/build only here):** Apple's socket filter invokes Still's provider. It checks URL host or remoteHostname; otherwise it holds up to64KiB of outbound TCP metadata to parse HTTP Host or TLS SNI. Deny drops before those bytes pass; allow releases the flow. It never decrypts TLS. Unknown protocols/ECH/metadata limits fail open. Host policy and validated category cache are shared through an entitled App Group, with its exact directory passed through Apple vendorConfiguration to handle the system extension’s separate user context; provider reloads changed snapshots about once/second and retains last good state after corruption. Policy time is evaluated for each new flow. Startup requires a valid shared policy, not silent defaults.
5. **Signed iPhone URL filter (source/build plus local protocol proof):** Apple's OS canonicalizes requests, uses our matching Bloom prefilter, and confirms possible matches with the real encrypted PIR database. No URL callback enters our app/classifier. Apple OHTTP relay/Privacy Pass provide separate identity privacy in approved deployment. The local test uses actual homomorphic encryption and live HTTP transport, but not Apple's relay or a physical phone.

## Policy and update semantics

Core precedence: valid bounded recovery pause → explicit block → explicit allow → active schedule/category denial → local unknown-site rule. Disabled overlapping categories cannot hide an enabled match. Domain suffixes use DNS-label boundaries, normalized IDNs, and discarded input paths/queries. Unknown Balanced allows uncertainty; Cautious blocks strong selected-category spellings; Strict blocks unfamiliar hosts and causes substantial compatibility costs. On-device model advice is opt-in and never silently changes a verdict.

Schedules use local wall time in a stored time zone, overnight attribution to the starting day, and exclusive end times. Exceptions can expire. Mac policy applies to new flows; existing allowed connections can outlive changes. Browser navigation decisions evaluate current time; its resource-rule snapshot refreshes while the browser screen is active, on clock/policy changes. A transition can lag the30-second UI clock, and already rendered content is not revoked. Exact-only resource blocks/allows respect their scope. Unknown subresources are not classified by navigation sensitivity.

The iPhone compiler explicitly rejects policy semantics not expressible as its fixed deny set. Permanent whole-domain exceptions compile into the same exact rows used by Bloom and PIR. Stable canonical policy fingerprints prevent unrelated settings/artifacts being silently paired. A child allow cannot cancel Apple's parent deny membership; the compiler explains that conflict. Precise iPhone schedules/dynamic unknown classification remain unavailable.

Public category updates use the fixed ShadowWhisperer/BlockLists repository and verified immutable HTTPS commit URLs. Licence, hashes, size, revision age, structural validity and mass shrink/growth checks precede atomic cache replacement. Last good data remains after failure. This trusts HTTPS/GitHub and the maintainer; it is not a publisher-signed Still release. A running app checks daily, with retry backoff. No independent updater runs while the app is closed. PIR export can consume a verified updated `--pack`; deployment of matching server/prefilter releases remains an explicit operator task.

## Coverage matrix

| Surface | Implemented / proved | Limit or remaining gate |
|---|---|---|
| Still browser on Mac | Actual WebKit origin-counter tests, redirects, exceptions, media prevention, full licensed-rule compilation | Only this browser; no DOM semantic classifier, inline-content or canvas recognition; unknown resource hosts remain allowed |
| Still browser on iPhone | Native simulator UI runs and request-rule source compiles | Browser enforcement tests ran on Mac WebKit; physical iPhone WebKit/network behavior untested |
| Mac explicit proxy | Real synthetic HTTP/CONNECT relay/block tests | Explicit clients only; no universal routing; HTTP GET/HEAD and CONNECT443; direct/alternate paths bypass |
| Mac native socket filter | Real provider, shared policy/reload, bounded SNI/Host parsing, packaged unsigned host, probe source | Signing/activation/actual NE callbacks untested; ECH, unknown UDP/QUIC, direct IP, custom protocols can bypass; existing flows persist |
| Mac native status | Actual read reports not enabled; inactive probe refuses success | A positive installed-provider probe is not yet observed |
| iPhone URL filter26+ | Matching Apple Bloom/PIR rows, full processed database, real encrypted local queries, packaged unsigned extension | Service TLS/auth/key operations, Apple relay onboarding/capability/signing, physical-device acceptance remain |
| iPhone custom app stacks | Cooperative URL-filter API possible | Adoption is app-dependent; no universal socket/UDP/content coverage |
| Safari/Chrome/Firefox/private browsing outside Still today | No active Still routing | Not protected. No browser-extension mock is presented as system coverage |
| Managed per-app VPN / supervision | Official deployment research | No profile/app management/supervision installed. Ordinary personal use has no removal lock |
| HTTPS posts, messages, images or video in other apps | No content inspection | VPN/domain filtering cannot decrypt payloads; pinning respected |

## Trustworthy status and recovery

An active listener is labelled only as a listener. Mac native success requires a short-lived loopback test with an allowed origin, denied origin receiving zero requests, a provider receipt bound to a random test nonce and the exact policy fingerprint. This probe code compiles; only its inactive refusal and local origin were exercised. A future success is bounded evidence, not universal traffic coverage. iPhone's real `NEURLFilter.verdict` probe requires running ownership plus mandatory deny and benign allow verdicts. It is not an external-connectivity test. No positive native status has been claimed here.

Activation is never called on launch. Separate signed targets expose a confirmation explaining the precise filter change and rollback, then Apple's own consent flow. Existing other providers are not overwritten. iPhone initially fails open to prevent service outages locking the owner offline. Mac unknown protocols fail open. Native Disable/Remove affect only Still's configuration; managed restrictions are not bypassed. Recovery overrides local policy for five minutes (engine maximum15); iPhone native recovery requires explicit disable because no instant dataset callback exists.

## Architecture decision

The strongest practical Mac path is NEFilterDataProvider system extension, rather than assuming every app obeys an explicit proxy. Apple's26 URL filter is the preferred ordinary-iPhone route: supported Apple stacks, full-URL capability, private set membership, no custom decryption. Traditional iPhone socket content filters and Canopy-style managed per-app routing have different management/supervision eligibility. We do not emulate these by installing an unapproved profile.

Primary references: [Apple URL filters](https://developer.apple.com/documentation/networkextension/url-filters), [WWDC25 deployment and relay explanation](https://developer.apple.com/videos/play/wwdc2025/234/), [remoteHostname availability](https://developer.apple.com/documentation/networkextension/nefiltersocketflow/remotehostname), [official Apple PIR implementation](https://github.com/apple/pir-service-example). Vendor installation and supervision research is separately cited in the research report.
