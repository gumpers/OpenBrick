# On-device media filter: plan

Status: draft plan, 10 November 2026. Owner: the maintainer. Coordinating thread: Still on-device media filter PM, branch `t3/on-device-media-filter`.

This plan moves OpenBrick's live X media filter off the home PC and onto the iPhone. A stranger should be able to install Still from the App Store, pair a key, trust a certificate, and keep using the official X and Instagram apps with explicit post media hidden. They should not need Xcode, a paid developer account, Docker, Tailscale or a home server. Still stays free: there's no paywall on install, on filtering, or on the physical unlock.

The home GPU checkpoint in `Server/MediaCheckpoint/` keeps working and stays supported for people who want the larger ensemble. It is optional.

## 1. What runs today

Two separate systems exist, and older docs mix them up.

| | URL filter (OpenBrick) | Media checkpoint (live on the maintainer's phone) |
|---|---|---|
| Code | `Native/Adapters/URLFilter`, `Sources/StillCore` | `Server/MediaCheckpoint` |
| What it sees | Hostnames and URLs, through Apple's Bloom and PIR filter | Decrypted X media bodies, on the maintainer's own PC |
| How traffic gets there | Apple `NEURLFilter` | Tailscale split DNS for `pbs.twimg.com` and `video.twimg.com` |
| Content inspection | None | Yes, by an explicitly approved exception (the media checkpoint) |
| Needs a server | Yes: a PIR service the maintainer must run | Yes: the PC, with GPU, Docker and Tailscale |

Statements like "no live content inspection" or "no certificate interception" in the README, `docs/ARCHITECTURE.md` and `docs/PRIVACY.md` describe the URL-filter path. They do not describe the media checkpoint. This plan replaces neither. It adds a third path that does the checkpoint's job on the phone.

The checkpoint behaviour this plan must keep:

- Only allowlisted media hosts are intercepted. Other app traffic goes direct.
- Avatars (`/profile_images/`), banners (`/profile_banners/`), emoji (`/emoji/`) and hashflags stream without buffering or classification. Post images, screenshots, memes, card images and video thumbnails are candidates.
- Candidates are buffered, typed (image, MP4, fragmented MP4, byte range), given a cached init segment or MP4 header when needed, then classified.
- The per-device policy covers: enabled or paused, platforms, threshold (live: 0.5), backend chain, fail-open or fail-closed (live: closed), undecodable policy, and reporting level.
- A positive thumbnail preblocks its linked video. A video segment alone needs two distinct positive segment verdicts within 30 seconds. A repeated cached segment counts once. One later false positive does not stop playback. After confirmation, the confirmed segment is blocked and later segments are still checked one by one.
- Blocked images get a neutral 320×180 PNG so the X layout holds. Blocked video gets 403.
- Verdicts are cached by a hash of the input, and media bytes are never stored. Classifier outages are never cached.

## 2. Target architecture

```
X / Instagram app
   │  DNS lookup for pbs.twimg.com
   ▼
Still tunnel (NEPacketTunnelProvider, on the phone)
   ├─ DNS: media hosts → synthetic address in 198.18.0.0/16
   │       everything else under those zones → real answer (stays direct)
   ├─ TCP to 198.18.x.x → userspace TCP stack → TLS with a per-device Still CA
   ├─ HTTP/1.1 and HTTP/2 → StillMedia decision engine (ported from addon.py)
   │       ├─ stream: avatars, emoji, playlists, audio, non-candidates
   │       └─ buffer → classify → allow │ placeholder PNG │ 403
   └─ upstream: the provider's own NWConnection to the real host over TLS
Classifier backends (replaceable, behind one protocol)
   ├─ Still on-device model (Core ML)  (default; small distilled student)
   ├─ Apple SensitiveContentAnalysis   (on hold: licence scope, see 3)
   └─ Your own checkpoint (optional)   (existing Docker GPU service, over HTTPS)
```

### 2.1 Capturing only media traffic

The tunnel's network settings route only a synthetic range, `198.18.0.0/16` plus a matching ULA IPv6 /64. `NEDNSSettings.matchDomains` sends lookups for `twimg.com`, `cdninstagram.com` and `fbcdn.net` to the tunnel's resolver. Every other lookup, and all other traffic, uses the normal network. The resolver gives a synthetic address only to hosts in the media table: on X, `pbs.twimg.com` and `video.twimg.com`. Other names under `twimg.com`, such as `abs.twimg.com`, get their real answers, so they never touch the tunnel. Names outside the three zones, such as `api.x.com` or `api.twitter.com`, never reach the resolver at all. StillMedia's default table lists Instagram as whole zones (`cdninstagram.com`, `fbcdn.net`), matching the live checkpoint, so every name there is synthetic. A narrower `scontent*`-only table can be switched in once Instagram's hosts are verified. Details and tests are in `docs/TUNNEL-DESIGN.md` and `Sources/StillTunnelCore`.

The live checkpoint already relies on this DNS redirect for X, so we know the X app resolves media through the system resolver and accepts a name-constrained CA.

UDP to synthetic addresses is dropped, so QUIC falls back to TCP. `Alt-Svc` is stripped from responses, as the checkpoint already does.

There are two ways to turn the redirected flows into byte streams. Both are worth a spike:

1. **Proxy settings (spike first).** `NEProxySettings` with `matchDomains` points matching hosts at a loopback listener in the extension. This needs no TCP stack. It works only for apps that honour the system proxy (URLSession does).
2. **Synthetic IP plus userspace TCP (ship this).** It doesn't rely on the app honouring proxies, and it matches how the checkpoint works today. Use lwIP (BSD-3-Clause) behind a small Swift wrapper.

These were considered and rejected: `NEFilterDataProvider` (it can't change content), `NEAppProxyProvider` (per-app VPN needs MDM), and a hosted relay (it would see decrypted media).

### 2.2 Certificate

- At onboarding, Still generates a fresh P-256 CA on the phone. The private key lives in the Secure Enclave where the extension can use it (it signs with `SecKeyCreateSignature`). Otherwise it goes in a Keychain item marked `ThisDeviceOnly` and shared with the extension through a Keychain access group. It's never exported, backed up or synced.
- The CA is name-constrained (critical) to `twimg.com`, `cdninstagram.com` and `fbcdn.net`, with `pathLen 0`. Even if it leaked, it couldn't sign for a bank or for Apple.
- Leaf certificates are minted on demand, valid for seven days, and cached in memory per host.
- Installing it: no configuration profile. Apple's published text (DPLA 3.3.5(A); Guideline 5.5) limits consumer profiles to Wi-Fi, APN, VPN and MDM settings, so the App Store app delivers none. The tunnel is installed with `NETunnelProviderManager`, which shows iOS's own "Add VPN configurations" prompt. The CA goes to iOS as a plain certificate file (`StillCertificates.CertificateFile`, `Still.cer`, `application/x-x509-ca-cert`), opened in Safari from a one-shot loopback server inside the app, with Save to Files as the fallback. The user installs it from Settings (iOS lists it under Profile Downloaded) and turns on full trust under Settings › General › About › Certificate Trust Settings. iOS's own install and trust screens decide, and Still never overrides them. Treating a certificate file as outside 3.3.5(A) is our reading of Apple's text, not an approval. The `VPNProfile` builder stays for contributor and self-hosted testing only.
- Checking it: the app mints a test leaf for `pbs.twimg.com` and runs `SecTrustEvaluateWithError` against the default SSL policy. This passes only when full trust is on. The protection check repeats it.
- If the CA is removed while the tunnel is up, X and Instagram media fail TLS and don't load. Removing the certificate stops media from loading. It doesn't unfilter it.

### 2.3 The StillMedia engine

`Sources/StillMedia` is a Foundation-only Swift port of `media.py`, `addon.py`, `policy.py` and `verdicts.py`. It builds and tests on Linux in the `swift:6.2` image, and it's the single source of decision logic for the tunnel. Instagram uses the Python fallback: classify by content type until its path rules are verified on a real feed. The Python checkpoint stays authoritative for the home server. A shared JSON fixture set should keep both implementations in agreement (see section 7).

### 2.4 Memory and battery budget

Packet tunnel extensions on iOS 15 and later are killed at roughly 50 MiB for the whole process. Apple doesn't document the figure, and it may change. The working budget:

| Part | Budget |
|---|---|
| Swift runtime, Network framework, TLS | 10 MiB |
| lwIP and connection state (max 64 TCP flows) | 4 MiB |
| Buffered media in flight (max 3 images and 1 video segment; anything larger streams, then is checked by sampling) | 12 MiB |
| Init and header caches (`StillMedia` caps), verdict cache | 4 MiB |
| On-device model, resident | 10 MiB |
| Headroom | 10 MiB |

Video frames are decoded from a temporary file in the extension container (init plus segment) with `AVAssetImageGenerator`. One decode runs at a time, at one frame per segment, scaled to model input size. The file is deleted after the decode.

## 3. Classifier backends

All backends sit behind the `Classifier` protocol in `StillMedia`. As in `checkpoint/backends.py`, a device's chain is an ordered fallback: the first backend that answers decides. Inside a backend, an ensemble can still take the highest of its members' scores, as the `vit` ensemble does.

| Backend | Pros | Constraints | Plan |
|---|---|---|---|
| Still on-device model (**default**) | It's a score, so the threshold matches the checkpoint. It can catch suggestive content. Its verdicts are ours to keep on the device. | It must fit about 10 MiB resident. It needs licence-clean training data and a distillation pipeline. | Distil the live ensemble into a MobileNetV3, EfficientNet-Lite or MobileViT-S class student, int8 palettized, 224 px, bundled in the app (not downloaded; App Review 2.5.2). Use the recipe in `docs/LICENSING-AND-PROVENANCE.md` section 4: Open Images train labelled by the Falconsai and AdamCodd teachers and the existing heads, with teacher SHAs and the manifest hash recorded. |
| Apple SensitiveContentAnalysis (**on hold**) | No weights to ship. Apple maintains it. | The DPLA defines it as checking media "that users send and receive in Your Application". X and Instagram media seen through a tunnel are outside that definition. It needs Sensitive Content Warning turned on, returns a yes/no, and its results may never leave the device (DPLA 3.3.3(N)). | Don't ship it for other apps' media unless Apple confirms in writing. It can still check Crossed's own test images in the protection check. |
| Your own checkpoint | Uses the current ensemble at its measured recall. | Needs the user's own GPU host and network path. The phone posts media to that host. | Keep `classifier-contract.md`. Add an HTTPS client backend with a per-device token, off by default, and set up from an advanced screen. Same policy, same NFC lock. |

The student's candidates, recipe, pipeline, dry-run results and the full-run commands awaiting the maintainer's approval are in `docs/ON-DEVICE-MODEL.md`. Targets for the student, measured with the existing harness on the 1,830-image Open Images manifest:

- recall on suggestive and explicit ≥ 90%, with false positives ≤ 15% (the `light` ensemble gets 91.8% and 13.2%)
- p95 ≤ 15 ms per image on the Neural Engine of an iPhone 13
- at least as good as the live ensemble on the labelled X capture set (section 6)

## 4. Physical key coverage

The key from PR #1 (`PhysicalUnlockGate`, NFC NDEF or printed QR, constant-time compare, single use, two-minute expiry, Keychain-only verifier) is extended to every off-ramp of the media filter. Starting protection stays in the app.

| Off-ramp | Where | Gate |
|---|---|---|
| Pause filtering | Still | Key |
| Turn the filter off (stop the tunnel) | Still | Key |
| Switch to fail-open, or undecodable → pass | Still | Key |
| Raise the threshold (less strict), or remove a platform | Still | Key |
| Remove OpenBrick's VPN configuration | Still | Key |
| Replace or remove the Still certificate | Still | Key |
| Release Screen Time lock-down | Still | Key (already in PR #1) |
| Recovery pause | Still | Key (already in PR #1) |
| VPN toggle, or "Connect On Demand" off | iOS Settings | Can't be gated by an app. Handled below. |
| Delete the certificate or its trust | iOS Settings | Can't be gated. Media then fails to load while the tunnel is up (2.2). |
| Delete Still | Home screen | Screen Time `denyAppRemoval` (already built) |

For Settings-level off-ramps, an unsupervised iPhone gives no app a way to lock the VPN switch. Still does three things instead:

1. It sets on-demand rules (`NEOnDemandRuleConnect`) so the tunnel reconnects.
2. When filtering isn't running, it applies a Screen Time shield to X and Instagram, so those apps stay closed until filtering is back or the key is tapped. The shield is applied by the DeviceActivity monitor or the app, which already have Family Controls authorisation. Spike S5 checks whether the tunnel's stop path can trigger it directly.
3. It tells the user plainly, and keeps a local log of protection changes. Nothing is sent anywhere.

A supervised device can lock all of this with a profile. That stays optional and is never done without the maintainer's approval.

Changes to the core types: new `PhysicalUnlockAction` cases (`pauseMediaFilter`, `stopMediaFilter`, `weakenMediaPolicy`, `removeMediaFilter`, `replaceCertificate`). Each media-filter control goes through `AppModel.requirePhysicalUnlock`. The extension reads its policy only from the App Group, and the app writes a weaker policy only after a successful unlock.

## 5. Onboarding (App Store path)

Six short steps, each with one primary action and a plain reason. The key is paired before anything can be switched off, so it comes second.

1. **Still.** One sentence on what it does, one on what it doesn't. "Still hides explicit photos and videos in X and Instagram. It works on this phone. Nothing you see is sent anywhere."
2. **Your key.** Write an NFC tag or print the QR. Say where to keep it. Skipping is allowed, but then nothing can be turned off until a key is paired.
3. **Trust OpenBrick's certificate.** Explain why a certificate is needed, what it can and can't read (three named domains, nothing else), and the two Settings taps, with a live check that turns green.
4. **Allow the filter.** Apple's VPN prompt, explained first: "iOS will call this a VPN. Only X and Instagram media go through it, and it never leaves your phone."
5. **Keep it on.** Screen Time permission for the shield and delete protection.
6. **Check.** The protection check: tunnel running, certificate trusted, a known test image blocked through the real path, a known clean image allowed, and model warm. Then the home screen.

## 6. Measurement and evaluation

Nothing counts as measured until it has run on a real iPhone, on a real X feed.

- **Latency.** Added time to first byte per image (the tunnel's own timestamps), classification time, and time-to-first-frame for video. Report p50 and p95, warm and cold. Gates: warm image p95 added ≤ 80 ms on an iPhone 13. Video gets reported, not gated, in v1.
- **Memory.** The extension's peak footprint across a 30-minute scroll, from Instruments and `os_proc_available_memory` logging. Gate: peak < 40 MiB, with no jetsam events.
- **Battery.** On the same phone and network, scroll X for 30 minutes with the filter on and with it off, three runs each, at the same brightness. Report percentage drop, plus MetricKit CPU and energy. Gate: added drain ≤ 10% relative.
- **Accuracy.** (a) The Open Images manifest, already in the harness. (b) A labelled X capture set, built from media the maintainer chooses on their own device, kept in `~/.local/share/openbrick/still-recall/`, never committed, labelled with the existing `x_request_eval.py` manifest format. (c) Real-feed replay of the tunnel's own decisions, where logs hold only labels and scores.
- **Pinning.** For each app, record whether it accepts the CA on media hosts. X is known to. Instagram is unverified (spike S2).

## 7. Sequence

Each milestone has a gate. Work that needs a Mac waits until the MacBook Air is reachable from T3.

| # | Milestone | Needs | Gate |
|---|---|---|---|
| M0 | This plan; StillMedia port with Linux tests; NFC action cases; licence review; Apple approval prep | Linux | Tests pass in `swift:6.2`; docs merged |
| M1 | Spikes on a real iPhone: S1 proxy-settings tunnel with on-device TLS, X only. S1b the real synthetic-IP DNS path before lwIP, including whether the extension's own lookups loop back into its resolver (`docs/TUNNEL-DESIGN.md`). S2 Instagram pinning check. S3 certificate file install and full trust on a real iPhone, plus NETunnelProviderManager install, with no profile. S4 Core ML student loaded in the extension under the memory cap. S5 shield-on-stop. | Mac, iPhone, paid team | A go/no-go note for each spike, with numbers |
| M2 | Tunnel v1: synthetic-IP DNS, lwIP, TLS, HTTP/1.1 and HTTP/2, StillMedia, chosen backend, App Group policy | M1 | Latency, memory and accuracy gates on the maintainer's phone, run alongside the live checkpoint on a different network so the live setup isn't touched |
| M3 | Onboarding and home redesign (`docs/BRAND.md`), NFC on every off-ramp, protection check | M2 | A stranger completes setup in under five minutes in a moderated test |
| M4 | Student model v1 trained on cleared data; evaluation report | Licence review, GPU | Student targets in section 3 |
| M5 | TestFlight (internal, then external) | Apple approvals in place | Ten testers for a week, with no jetsam and no stuck media |
| M6 | App Store submission | the maintainer's explicit go | the maintainer says ship |

Until M2 passes on their phone, the live checkpoint stays as it is. Experiments use a separate build and the `.media-tunnel` extension bundle ID. They never change Tailscale, DNS or AdGuard.

## 8. Risks

1. **App Review 5.4.** "Apps offering VPN services ... may only be offered by developers enrolled as an organization." The same guideline lets "parental control, content blocking, and security apps ... from approved providers" use the VPN API. The team is enrolled as an Individual (checked 10 November 2026), so a packet tunnel app is at real risk of rejection. Decision: ask Apple first (request H includes the 5.4 question) and don't start organisation enrolment unless Apple says an Individual account can't ship this. Enrolment would need a legal entity and a D-U-N-S number, and takes weeks.
2. **Delivering the certificate.** The App Store app delivers no configuration profile (DPLA 3.3.5(A), Guideline 5.5). It installs the tunnel with NETunnelProviderManager and hands the CA over as a plain certificate file, which iOS installs through its own screens. That's our reading of Apple's text, not an approval. If App Review treats the certificate file as a profile, the App Store build can't filter HTTPS media, and v1 falls back to Screen Time limits for X and Instagram plus the optional self-hosted checkpoint. Request H stays unsent unless the certificate is left with no allowed path.
3. **Instagram may pin certificates** on its media hosts or bypass the system resolver. If so, Instagram support falls back to Screen Time limits and the X filter ships alone.
4. **The 50 MiB extension limit.** If a ~10 MiB student doesn't fit, the on-device default doesn't work. The fallback is a smaller model at a lower input size, with an honest accuracy statement.
5. **App changes.** X or Instagram could move media hosts or paths. Ship the media host table as a signed, versioned data file the app can update without a binary release.
6. **The URL filter needs a PIR service** that someone operates. It's left out of the v1 App Store build, so v1 is the media filter, the key and Screen Time.

## 9. Decisions the maintainer needs to make

- The App Store bundle ID for the iPhone app. Recommendation: keep `dev.openbrick.still.phone-protection`, because Family Controls and NFC are already set up on it and users never see it. It can't change once the listing exists.
- ~~Whether to enrol an organisation.~~ Decided 10 November 2026: not unless Apple says an Individual account can't ship this (risk 1).
- ~~The App Store name.~~ The public name is **OpenBrick**; the App Store v1 Xcode scheme is still `Crossed`. Code, bundle IDs, App Group and repo keep the `still` names.
