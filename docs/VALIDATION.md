# Validation record

23 October2026; local Apple Silicon Mac, Xcode27.1 / Swift6.4. No cloud build, physical iPhone test, or installed native-filter test is inferred from compilation.

## Verified evidence

| Check | Result | Scope |
|---|---|---|
| App/core/CLI | Builds pass | Native Mac source/product |
| XCTest plus real WebKit | 57 passed,0 failed;18.39s | Policy/updates/parsers; real request suppression/redirects/media; complete licensed rule compilation |
| Explicit proxy |24 real loopback checks pass | HTTP before-connect block, subdomains, malware, unknown/health, fragmented parsing, CONNECT deny/opaque relay, unsafe requests, concurrency, origin outage, stop |
| Apple PIR fixture database | Real encrypted test passed |3 deny matches,3 benign misses; live HTTP transport, actual BFV encrypted client/service; report endpoint404 |
| Full default PIR database |280,728 keys, five shards; real encrypted test passed | Same three matches/three benign misses; six-query elapsed0.556s; total test1.028s |
| Full PIR processing |2.09s wall; maximum RSS245,530,624bytes (~234.2MiB) | Release database builder; no phone/battery result |
| WebKit full public corpus |10 batches, measured ~4.75–6.03s | Actual Mac WebKit rule compiler; other OS/device latency untested |
| iPhone simulator | App compile/install/launch pass on iOS26.5 |16 actual screen/state captures; no native protection activation |
| Native Mac host+provider | Unsigned build and packaging checked | Real socket/SNI/Host source, group/reload, native loopback probe code; no installed callbacks |
| Native iPhone host+provider | Unsigned device build and packaging checked | Real ExtensionKit entry, matching binary artifact; no physical installation or OS PIR result |
| Artifact boundaries |18 checks pass | Hash/format/size/expiry/configuration, unsafe remote HTTP rejected, explicit loopback development permitted |
| Actual Mac status UI | Not enabled; native probe refuses success | Read-only configuration/probe refusal, no OS setting change |
| Signing after account sign-in | Personal Team only;0 valid identities,0 local profiles | Actual Xcode team/certificate view plus read-only local counts; no credential created |
| On-device AI | Model unavailable | No inference or downloaded-model accuracy claimed |

The full PIR build+test command's maximum RSS was845,758,464bytes, **including compiler/linker processes**. It is not a runtime-only service memory claim. Six-query latency includes local client/service computation and excludes a real network, relay and phone. No invented accuracy percentage is provided.

## Block before origin / no image flash

Real WebKit tests use synthetic HTML and two harmless loopback origins. Rules are installed before constructing/loading the request-bearing document. Denied image host: origin counter0. Allow exception: counter increments. Explicit block after allow: counter unchanged. Blanket media prevention: counter0. Allowed redirect endpoint: one origin hit; denied redirected destination: zero additional hits. This proves request prevention for those resources, so that blocked image cannot flash. It does not prove universal image recognition, inline data/blob/canvas classification, or selective visual filtering in other apps.

WebKit data stores are nonpersistent. Navigation policy evaluates unknown-page sensitivity; category resource rules cover maintained hosts. Unknown resource hosts remain a documented gap. The browser refuses to enable Open if a rule compiler fails or a trusted pack is absent.

## Policy/update/recovery tests

Tests cover rule precedence and overlap, normalized subdomains/IDNs, exact/expiring exceptions, health/art/education fixtures, Balanced/Cautious/Strict unknown decisions, overnight schedules/DST/time zones, recovery expiry/bounds, corrupt cache, rollback/mass shrink/growth, malformed and interrupted updates, insecure/untrusted sources, and last-good retention after failures. Ten benign public health/education/art domain strings are evaluated **locally**, without visiting them; these regressions are not a representative list-accuracy study.

Native metadata tests include synthetic TLS SNI, all truncated prefixes, fragmented records, ECH refusal, malformed HTTP/limits and IPv4/IPv6-literal identification. Apple hash vectors and matching Bloom/PIR keys are checked. Unsupported native snapshot policies are rejected instead of weakened. Stable fingerprints are tested independently of Set/rule order. The local native-probe origin/plan are tested; the provider's positive end-to-end flow remains gated by signing/activation.

## Real-condition acceptance matrix

| Condition | Verified here | Still outstanding / known limit |
|---|---|---|
| Allowed/blocked HTTP, subdomains | Proxy sockets + WebKit resource counters | Installed native callback coverage |
| Redirects | Real Mac WebKit redirect → blocked resource | Physical phone/Safari/private modes |
| IPv4 | Actual loopback sockets | Real network changes/devices |
| IPv6 | Actual direct IPv6 loopback-origin connectivity; IP-literal/metadata boundaries | Not routed through Still; real filtered IPv6 provider/URL-path tests not performed |
| HTTPS | CONNECT host deny and opaque byte relay; synthetic TLS prelude parser | No real TLS handshake/decryption/pinning or installed-SNI-path result |
| UDP/HTTP3/QUIC/ECH | Explicit unavailable/gap behavior | Unknown UDP/QUIC/ECH can bypass native domain-only enforcement |
| Alternate DNS/DoH/direct IP | Architecture audit | Explicit proxy bypasses if unused; direct/alternate names evade domain lists; no DNS setting changed |
| Browser differences/private browsing | Nonpersistent Still WebKit tested | Safari/Chrome/Firefox external clients were not routed/tested; unprotected today |
| Sleep/wake/network change/reboot | No OS-wide change made | Real installed-provider lifecycle acceptance not performed |
| Process stop/crash | Own proxy SIGKILL removes listener; restarted proxy blocks/relays again | Native restart and device boot were not tested |
| Feed/network failure | Injected updater failures and actual unavailable proxy origin | Real production PIR outages/relay behavior not tested |
| Permission denial | Labelled UI simulation; actual inactive manager/probe refusal | No native permission dialog was invoked or deliberately denied |
| Uninstall/recovery | Local pause/expiry/stop and defensive native recovery source | Signed system configuration removal/extension deactivation not executed |
| False positives/misses | Safe category fixtures and ten benign public-name regressions | No representative visual/content accuracy corpus; newly created/mixed-content domains can pass |

## Reproduce and inspect

```sh
./scripts/build.sh
./scripts/test.sh
./scripts/check-adapters.sh
./scripts/pir-check.sh
./scripts/pir-check.sh --full
python3 scripts/check-bundles.py  # after building the two documented final protection targets
```

Native build/setup commands and exact rollback are in [Native/Adapters/README.md](../Native/Adapters/README.md). A copied/compiled binary is not installation. The simulator fix is protected by `scripts/simulator-check.py`: correct bundle ID/executable, no reserved root Resources folder, no extension installed, actual install and launch required.

Screenshots distinguish older Mac live captures, offscreen native renders, Mac compact previews and actual iOS26.5 simulator captures. Fixture labels are not network/permission results. See [screen index](../screenshots/README.md). Normal operation does not take screenshots. No screenshot contains browsing history or another application's private data.

## Signing preparation continuation

After the user signed in, actual Xcode Apple Accounts shows Personal Team only,0 provisioned devices and an empty Manage Certificates table. Local checks confirm0 valid signing identities and0 profiles across both stores. The project signing editor remains unconfigured with automatic signing off. Developer Program enrollment is pending. Added safe manual/unsigned defaults and private local configuration, read-only signature/profile/service preflight, and build-only scripts with no provisioning flags. Nine synthetic signature/profile gate tests pass; actual unsigned preflights correctly remain blocked. Both default unsigned candidates and a fresh custom-ID Mac candidate build and package correctly. The custom-ID copy regression and omitted Mac host group metadata were corrected before these passes. No real signing identity or provisioning profile was created, so no signed build is claimed.

Two actual Xcode signing captures bring the screen inventory to60. Read-only OS inventory shows0 Still extension registrations and an already paired iPhone available. No provider was installed/activated and no physical app or Developer Mode change occurred. Follow [the signing/device test runbook](SIGNING-AND-DEVICE-TEST.md) for the next approved step.

The post-sign-in check reran the9 signing gate tests successfully and verified both existing unsigned candidates' packaging, including280,728 matching iPhone Bloom entries. Both read-only bundle preflights correctly report blocked. Still extension registration count remains0. No fresh native build, signed build, device installation or positive protection test was performed during this account check. The iPhone preflight additionally rejects the loopback service; membership/signing does not satisfy its service/physical-device gates.
