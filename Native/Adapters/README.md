# Native protection setup and rollback

These are real Apple provider/host targets, built unsigned and **not installed or activated**. Do not run a protection target or approve an OS filtering dialog until you explicitly want that device change. The ordinary `Still` scheme is app-only and safe for simulator UI tests.

## Mac: strongest practical local path

`StillMacProtection` embeds `dev.openbrick.still.mac-filter.systemextension` at `Contents/Library/SystemExtensions`. The provider is an NEFilterDataProvider: it filters sockets, examines supplied host metadata or bounded outbound HTTP Host/TLS ClientHello SNI, and drops denied flows before releasing those bytes. It never decrypts TLS. ECH/QUIC without metadata, direct IP/custom protocols remain gaps. Enabling this provider does not change DNS, proxy settings, install a VPN or root certificate.

Unsigned reproduction:

```sh
python3 scripts/generate_xcode.py
xcodebuild -project Native/Still.xcodeproj -scheme StillMacProtection \
  -destination 'generic/platform=macOS' -derivedDataPath .build/protection-mac-final \
  CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES build
```

Start with [the signing/device-test runbook](../../docs/SIGNING-AND-DEVICE-TEST.md). It separates local Apple Development from Developer ID entitlement values and provides read-only preflight checks.

Before activation, a developer must select their Apple team, register the host and provider identifiers, enable the approved Network Extension content-filter system-extension capability, and register the shared Mac App Group. `STILL_APP_GROUP` defaults to `$(TeamIdentifierPrefix)app.still.shared`; replace it with the exact entitled group granted to **both** targets. Signing/export requires `CODE_SIGNING_ALLOWED=YES` and appropriate provisioning. Use a signed app in `/Applications`; distribution also requires the appropriate Developer ID/notarization workflow. No signing identity is currently configured here.

The host writes policy/category snapshots to its entitled group and passes the exact group-directory path in NEFilterProviderConfiguration.vendorConfiguration. The provider validates that it is the signed group identifier and reads that path, rather than accidentally choosing a separate root-user container. Signed-device acceptance must verify cross-process read/write access for policy and synthetic probe receipts; access denial refuses startup/probe success. Provider startup requires a valid policy. Live policy/pack changes reload about once/second; failed loads retain last good state. Closing the app does not uninstall a previously activated system extension. **Tighten now and strict hours (desktop parity, Mac step 1).** The provider also reads the app's `tighten.json` from the same group directory and asks StillCore's `DesktopSiteRules` before the ordinary policy, so no allow exception or recovery pause opens a site they block. X and Instagram's sites are blocked for every app while that set is on, and browsers' QUIC (UDP 443) is dropped so they fall back to TCP, where the name is visible. Browsers (and the phone's All apps) drops every connection from a browser or web view before any hostname is read, so a browser's own DNS, QUIC or Encrypted Client Hello doesn't get round it. "Browser" means a listed signing identifier (`DesktopBrowsers`, looked up from `sourceAppAuditToken`) or a connection whose app can't be identified: so unsigned command-line tools lose their network too, and so do Mail's remote content, the App Store and Help, which load through WebKit's networking process. An unlisted or re-signed browser keeps its network for every site except the X and Instagram ones. Other identified apps keep theirs; system traffic with no responsible app (possibly kernel SMB or NFS) is dropped under Browsers, which is to check on a signed Mac. QUIC is recognised by UDP to port 443 on a connected socket, so QUIC on another port or from an unconnected socket isn't. Strict hours follow this Mac's wall clock with the phone's 15-minute early start. A missing file means nothing is tightened. A file that exists but can't be read (or is a symbolic link) is treated as fully tightened until the app writes a new one with the key, and so is a file deleted while it protected something. Known gaps until the tamper work (M4): the file is in the user's own folder, so rewriting it, or deleting it while the filter is restarting, ends a tighten without the key; and the clock is the Mac's, so setting it forward ends one early. For the X and Instagram set, TCP connections with an encrypted hello pass. Only new connections are judged, so one already open when a tighten starts can carry on until it closes. Schedules continue evaluating in the provider, but public feed download checks currently run only while the host app is open.

**Exact approved change:** Diagnostics → Review activation registers only Still's bundled system extension, then enables its socket filter with NEFilterManager after OS approval. It refuses to overwrite another provider. No setup script invokes this. Before proceeding, verify the signed group and policy, keep System Settings reachable and review the coverage gaps.

**Rollback:** Diagnostics → Disable Still sets only Still's filter disabled. Remove Still configuration disables then removes that configuration. Confirm in System Settings → Network → VPN & Filters. The registered system-extension lifecycle is separate: remove using the signed application/OS management flow, not by deleting files or disabling SIP. No removal lock is applied. Existing managed restrictions remain under their administrator's control. Deleting the app is not the recovery step.

**Acceptance:** run Probe Mac filter only after an explicitly approved installation. It starts two temporary IPv4-loopback origins and writes a20-second synthetic plan. Passing requires an allowed HTTP response, zero denied-origin requests, a failed denied connection, and a matching nonce/policy receipt from the actual provider. This prevents a running process or generic network failure being called protection. No positive provider probe was observed in this environment. Repeat after policy/network/restart changes, then test external stacks/protocols under the matrix in `docs/VALIDATION.md`.

## iPhone26+: real Bloom/PIR pipeline

`StillPhoneProtection` embeds `StillURLFilter.appex` in `Extensions`, with extension point `com.apple.networkextension.url-filter-control`, real `NEURLFilterControlProvider`, and `url-filter-provider` entitlement. It fetches an actual Apple-compatible binary prefilter paired with the exact PIR rows.

The full current default dataset is280,728 unique deny keys: adult+malware plus mandatory `www.apple.com/url-filter-test`. The default domain corpus is licensed under Unlicense. The pinned Apple Bloom implementation uses32-bit wrapping FNV1a/Murmur3 double hashing and Apple's bit order. `PIRProcessDatabase` from pinned Apple homomorphic-encryption source builds actual sharded encrypted-query tables. The integration test runs the actual Hummingbird service and PIR client using live loopback transport; three deny matches/three benign misses pass against both fixture and full databases.

Reproduce without installing anything:

```sh
./scripts/pir-check.sh          # small safe fixtures
./scripts/pir-check.sh --full   # all default deny keys; never visits those sites
```

The generated directory contains `input.txtpb`, `url-config.json`, processed `url-N.bin`/`url-N.params.txtpb`, `prefilter.bin`, `bloom_filter.plist`, and `url-prefilter.json`. No query/user credentials are written. Outputs are local artifacts and excluded from the source archive; scripts reproduce them.

To export a separately approved server release:

```sh
.build/spm-current/out/Products/Debug/stillctl update Artifacts/updated-pack.json
.build/spm-current/out/Products/Debug/stillctl dataset Artifacts/URLRelease \
  --pack Artifacts/updated-pack.json --policy PATH_TO_POLICY_JSON \
  --bundle-id YOUR_REGISTERED_BUNDLE_ROOT \
  --server https://YOUR_APPROVED_PIR_SERVICE
# Process url-config.json from that directory with PIRProcessDatabase.
python3 scripts/prepare-url-data.py Artifacts/URLRelease
python3 scripts/generate_xcode.py
```

These export/stage commands do not host, upload or activate anything. HTTPS is mandatory outside explicit `--development` loopback builds. The checked-in manifest names reserved `.invalid` placeholder hosts for the PIR service and the Privacy Pass issuer, and is valid for 45 days. `.github/workflows/url-dataset.yml` rebuilds it weekly, and CI fails when fewer than 14 days remain. Development datasets from `stillctl dataset` default to seven days. None of these is a reachable iPhone service. Activation refuses this default: the host requires HTTPS and a policy/server match. A signed bundle anchors the public artifact. Mutable App Group URL artifacts additionally require an externally provisioned Ed25519 verification key/signature; no key was created. Do not substitute a JSON domain list for `prefilter.bin`.

Remaining physical-phone/service steps:

1. Obtain an appropriate Apple team/provisioning capability for both app/extension identifiers. Compile success does not grant that entitlement. Apple-specific deployment documentation says consumer unmanaged URL filtering is supported; MDM configurations have separate supervision rules.
2. With separate approval, deploy the matching public dataset and pinned PIR service behind real HTTPS. The bundled service is Apple's functional example with privacy modifications, not production-hardened infrastructure. Production operations need durable issuer key handling, user-token authorization, quotas/rate limits, update version rollout/rollback, TLS and monitoring without browsing logs. No service/account/token/key/certificate has been provisioned here.
3. Complete Apple's required URL-filter/Oblivious HTTP relay onboarding for distributed builds. Our loopback tests prove real homomorphic computation, not Apple's relay, Privacy Pass issuance on iOS26, or production identity privacy. See [official setup](https://developer.apple.com/documentation/networkextension/setting-up-a-pir-server-for-url-filtering) and [Apple PIR instructions](https://github.com/apple/pir-service-example/blob/1363e51769ad07ffa11fe60e92bbacf216697627/Sources/PIRService/PIRService.docc/TestingInstructionsNEURLFilter.md).
4. Regenerate matching Bloom/PIR artifacts with the approved service URL and exact policy, stage public Bloom data, build/sign `StillPhoneProtection`, and review the bundle before installation. `CODE_SIGNING_ALLOWED=YES` and real provisioning are necessary. We did not create credentials to bypass this gate.
5. Obtain explicit approval for that named physical-device installation/filter change. Enter only an existing approved service token in the secure UI. Review activation explains the change and rollback before Apple's permission flow. No management profile, supervision, VPN, root certificate or DNS change is part of this design.
6. Verify running ownership, the real Apple deny/allow API probe, permitted destination connectivity, category/exception behavior, service outage, recovery and browser/app differences. No phone protection is claimed until those checks pass.

Initial iPhone failure behavior is deliberately `shouldFailClosed=false`: service/expired-prefilter failures may allow requests. Status must remain unverified after probe failure. Do not trade this for an unexpected offline device. On OS27+, reporting is explicitly unset; the server's `/report` route is disabled and tested404.

**Rollback:** Disable Still in Diagnostics, or remove its configuration using the OS filter-management UI for that OS version. Remove Still configuration calls Apple's API only for Still's own provider. Keep an independent path to Settings. No supervision/removal lock is implemented.

## iPhone: Screen Time lock-down (plan layer c)

`Sources/StillApp/ScreenTimeLockdown.swift` wraps FamilyControls / ManagedSettings / DeviceActivity so the owner can request Screen Time authorization, pick apps/categories with `FamilyActivityPicker`, apply a shield that also blocks app deletion (`application.denyAppRemoval = true`), and release it behind a re-authorization step. The selection and an accountability-partner label persist to the shared App Group (`LockdownState`, `Sources/StillCore/Lockdown.swift`); the protection-drop ledger (`ProtectionDropLog`) is read there too. Everything OS-specific is guarded by `#if canImport(FamilyControls) && os(iOS)` so the SwiftPM macOS build still compiles with a plain "requires iPhone" fallback. UI lives in the **Lock-down** screen (`LockdownView`).

**Honest scope.** These public, non-supervised APIs can shield apps, block their deletion, and re-assert the shield on tamper. They **cannot** lock the Screen Time passcode or VPN/DNS toggles. The lock-down is only genuinely hard to turn off when a Screen Time passcode is set and held by an accountability partner; the code never claims to enforce the passcode itself. Locking VPN/DNS needs device supervision (Apple Configurator) and is a noted later step.

`Native/Adapters/ActivityMonitor/StillActivityMonitor.swift` is the `DeviceActivityMonitor` extension (NSExtension point `com.apple.deviceactivity.monitor-extension`, with `Info.plist` and `StillActivityMonitor.entitlements`). On `intervalDidStart` / `intervalDidEnd` / `eventDidReachThreshold` it re-applies the ManagedSettings shield and appends a protection-drop marker to the App Group.

The generated Xcode project includes and embeds the `StillActivityMonitor` target. The monitor's signed build, provisioning, and device behavior still require verification on a Mac and iPhone. This repository does not register an App ID, create a profile, or request distribution approval.

F1, the moment-of-choice shield (`docs/PRODUCT-ROADMAP.md`), adds two more Screen Time extensions, embedded in StillPhoneProtection and in Crossed (the App Store app). `ShieldConfiguration/StillShieldConfiguration.swift` (`com.apple.ManagedSettingsUI.shield-configuration-service`) draws the shield for shielded apps, categories and web domains: the person's reason, verbatim, the line "This was blocked because you asked it to be." and one Close button. It compiles `Sources/StillCore/MomentOfChoiceShield.swift` and `Lockdown.swift`, reads the reason from the App Group defaults and adds one to a per-day count that holds dates and numbers only. When an app is shielded only by the media gate, it says so ("This app stays locked until the media filter is ready.") with the reason underneath; anything it can't read falls back to the plain reason shield. `ShieldAction/StillShieldAction.swift` (`com.apple.ManagedSettings.shield-action-service`) answers every button with `.close`. Nothing on the shield unblocks. Both have Family Controls and the App Group, like the monitor.

## Deliberate policy limits

URL filtering is deny membership, not an app-visible traffic callback. This compiler rejects Cautious/Strict unknown handling, precise schedules, live recovery pauses, expiring exceptions, exact-host-only exceptions and an allow below a blocked parent where they cannot be represented. Permanent whole-domain exceptions and category choices compile into matching Bloom/PIR data. UI changes after native activation mark enforcement as needing verification; they do not silently update the installed iPhone dataset. Mac flow decisions and Still browser navigation retain the richer core policy.

Apple URL filtering can decide full URLs exposed by supported stacks. Our current list feed is **whole-domain** data, apart from the required Apple probe path. Neither PIR nor a VPN exposes encrypted posts, videos or image contents to this app. Other custom stacks must adopt Apple's cooperative API. No certificate-pinning/security bypass is used.

W3, lock screen presence (`docs/LOCK-SCREEN.md`), adds `LockScreen/`: a WidgetKit extension (`dev.openbrick.still.phone-protection.lock-screen`, embedded in StillPhoneProtection and Crossed) with the Lock Screen, StandBy and Home Screen widget. It has the App Group only, no Family Controls, and reads the App Group through W2's read-only `ProtectionStateModel`; it never writes. It compiles the StillCore files it needs and W4's brick-wall drawing (`STILL_BRICK_WALL_STANDALONE`). Its profile variable is `STILL_LOCK_SCREEN_PROFILE`.

W3 also adds `Controls/`: a second, smaller WidgetKit extension (`dev.openbrick.still.phone-protection.controls`, embedded only in StillPhoneProtection, not Crossed) holding the Control Center "tighten now" control. It has no capabilities at all: no App Group, no Family Controls. It compiles `Sources/StillApp/OpenTightenIntent.swift` with `STILL_CONTROLS`, which compiles the intent's app-side call out; with `openAppWhenRun` the system performs the intent in the app, which asks W5's `TightenEntry` for the tighten sheet. Its profile variable is `STILL_CONTROLS_PROFILE`.
