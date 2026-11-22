# Signing and first device test

For the currently staged LAN fixture, follow [First phone URL-filter test](PHONE-LOCAL-TEST.md). That explicitly approved Debug-only path supersedes the production HTTPS/service gate for this test alone. Release and production preflight gates remain unchanged.

## Current development setup

Development builds use a paid Apple Developer team signed into Xcode. All the targets inherit automatic development signing from `Native/Signing/Protection.xcconfig`; `LocalSigning.xcconfig` is an optional ignored override. The approved bundle root is `dev.openbrick.still`; ordinary Still and the Mac host use that root, with `.mac-filter` and `.core` child identifiers. StillPhoneProtection uses `$(STILL_PHONE_BUNDLE_ID)` = `dev.openbrick.still.phone-protection`; its extension is `dev.openbrick.still.phone-protection.url-filter`. Both iOS hosts declare the shared App Group entitlement, allowing distinct installations with access to the approved group. The App Group is the literal `group.dev.openbrick.still`. Entitlements and Info.plist group fields resolve through `$(STILL_APP_GROUP)`. No portal membership or profile-grant verification is implied by these settings.

The iOS `Still` app and `StillPhoneProtection` host declare `com.apple.developer.family-controls` for development. Native macOS and the existing network-filter extensions do not implement Screen Time APIs and do not receive that entitlement. The bundled DeviceActivity monitor has its own Family Controls entitlement and needs matching signing and device verification. So do the two F1 shield extensions, embedded in StillPhoneProtection and Crossed, `dev.openbrick.still.phone-protection.shield-configuration` and `….shield-action`. Each has Family Controls and the App Group, like the monitor. Their profiles come from automatic signing. On 17 Nov, with the maintainer's approval, one signed StillPhoneProtection build with `-allowProvisioningUpdates` on team YOURTEAMID registered both App IDs and made their development profiles (iOS Team Provisioning Profile, expiring 17 Nov 2027). The signed extensions carry Family Controls and the App Group. The helper `build-protection.sh iphone signed` now finds those profiles. App Store profiles come with the first archive. Distribution approval is separate; no entitlement request has been submitted. The lock screen widget and Live Activity extension, `dev.openbrick.still.phone-protection.lock-screen` (docs/LOCK-SCREEN.md), is embedded in both apps too. It has the App Group only, no Family Controls; its profile variable is `STILL_LOCK_SCREEN_PROFILE`. Its App ID isn't registered yet: the next signed build with `-allowProvisioningUpdates` would register it and make its development profile. These declarations neither request on-device authorization nor apply restrictions. The Control Center control's extension, `dev.openbrick.still.phone-protection.controls` (StillPhoneProtection only, not Crossed), has no capabilities at all; its profile variable is `STILL_CONTROLS_PROFILE`, and for development it is signed with the team wildcard profile, so it has no explicit App ID; it needs one only if it gains a capability or ships through the App Store.

For coordinator build verification:

```sh
./scripts/build-protection.sh iphone unsigned
./scripts/build-protection.sh iphone signed
```

For the specifically approved provisioning check, use `xcodebuild -project Native/Still.xcodeproj -scheme Still -configuration Debug -destination 'generic/platform=iOS' -allowProvisioningUpdates build` and repeat with `-scheme StillPhoneProtection`. This permits automatic App ID/provisioning updates on the approved team; never add a device-registration flag. It does not install or activate the app.

The helper signed command uses the configured team and automatic signing with locally available signing resources. It does not pass provisioning-update or device-registration flags. Missing certificates/profiles/capability grants are a signing blocker, not a reason to register a device or submit anything. No signed build or physical-device protection is claimed by unsigned validation.

### 12 November 2026 profile mismatch diagnosis

The phone host source entitlement is `Native/Adapters/URLFilter/StillHost.entitlements`. It requests the existing App Group, Family Controls, Network Extension `url-filter-provider`, and NFC format `NDEF`, matching the app's `NFCNDEFReaderSession` writer/reader in `Sources/StillApp/PhysicalKey.swift`. The URL-filter extension entitlement is separate and requests only `url-filter-provider`; NFC must not be added to the extension. The App Store v1 host is a different product and uses `TAG` deliberately; do not copy that value into `StillPhoneProtection`.

On 12 November, Xcode's signed `StillPhoneProtection` build used team YOURTEAMID and the existing development profile for `dev.openbrick.still.phone-protection`, then stopped before signing because that profile did not include NFC Tag Reading or `com.apple.developer.nfc.readersession.formats`. Read-only inspection of the embedded profile showed the expected team, App Group, Family Controls and Network Extension values, but no NFC formats. The local source entitlement is therefore the required value; changing `NDEF` to `TAG` would conflict with the app's NDEF session and would not repair a stale profile.

The maintainer's smallest Apple-side repair is:

1. In Certificates, Identifiers & Profiles → Identifiers → App IDs, open `dev.openbrick.still.phone-protection` and confirm **NFC Tag Reading** is enabled alongside the existing App Groups, Family Controls and Network Extensions capabilities. If it is already checked, do not toggle unrelated capabilities; save only if Apple presents an unsaved change.
2. Regenerate the **development provisioning profile** for that exact App ID after the capability is enabled, download it, and install it in Xcode. Keep the existing team and bundle identifier. Do not register a device or create a new certificate unless Apple/Xcode explicitly reports that separate missing resource.
3. Rebuild `StillPhoneProtection` with the existing `StillHost.entitlements`. Confirm the embedded profile now contains `com.apple.developer.nfc.readersession.formats` with `NDEF`, the App Group, Family Controls and `url-filter-provider` before considering a signed build ready for any separately approved device test.

The current `scripts/signing-preflight.py` now reports a missing NFC format or Family Controls grant when the signed profile omits an entitlement requested by the host. This is a read-only diagnostic; it does not create, download or submit profiles. The 12 November build was not installed or activated, and no physical-device result exists.

`StillPhoneProtection` and `StillURLFilter` now support both `iphoneos` and `iphonesimulator`, matching StillCore's destination. Previously a simulator destination built StillCore for Simulator but the phone host for device, producing `Unable to resolve module dependency: StillCore`. Simulator compilation does not establish URL-filter enforcement support.

The previous manual-signing procedure below is retained as historical reference for separately approved explicit provisioning and Developer ID work. Its Personal Team checkpoint, required local config and manual defaults are superseded by this development setup. Installation, activation, device registration and distribution remain separate approval gates.

## Historical manual-signing setup

The ordinary `Still` app stays unsigned/app-only. Separate target and scheme names are now `StillMacProtection`, `StillMacFilter`, `StillPhoneProtection` and `StillURLFilter`.

`Native/Signing/Protection.xcconfig` supplies safe unsigned/manual defaults. It optionally includes **ignored** `LocalSigning.xcconfig`, so regeneration cannot erase the signing metadata configured there. Do not put secrets, private keys, certificate exports or profile contents in this file. The archive excludes the local file and all `.p12`, `.p8`, `.provisionprofile` and `.mobileprovision` files.

When ready:

1. After Developer Program enrollment is active, revisit Xcode → Settings → Apple Accounts and confirm the enrolled team appears. Signing in alone currently shows only Personal Team. Apple distinguishes [Personal Team testing from program membership for advanced capabilities](https://developer.apple.com/help/account/basics/about-your-developer-account). Confirm the actual Network Extension/System Extension/App Group capabilities and profile grants for the selected team; membership alone is not proof of a usable profile. Enrollment, payment and agreement acceptance remain user actions. Do not create a temporary Personal Team identity as a workaround for the protection targets.
2. Select the existing signing identity and profiles appropriate for this local test. If none exists, **ask before creating a certificate, private key, profile, App ID or App Group**. Automatic signing can create these remotely; it is deliberately off. Do not click it as a shortcut without agreeing to that provisioning step.
3. Copy `Native/Signing/LocalSigning.xcconfig.example` to `LocalSigning.xcconfig`. Enter the existing team ID, the registered bundle root, exact registered Mac group and four existing profile names. These are configuration identifiers, not credentials. Do not change the app-only scheme.
4. The generator reads the literal bundle root from the private config and emits a matching literal system-extension product reference. Xcode does not reliably expand a custom identifier override inside that file reference. If using a manual build override, first run `python3 scripts/generate_xcode.py --bundle-id YOUR_REGISTERED_BUNDLE_ROOT` and pass the same value to xcodebuild; do not override only one side.

The ordinary/Mac host uses `STILL_BUNDLE_ID`; the Mac provider uses that root plus `.mac-filter`. The phone host uses `STILL_PHONE_BUNDLE_ID`, and its provider uses that phone host ID plus `.url-filter`. Mac system-extension filename resolves to that exact provider ID. The iPhone PIR usecase must be the phone host ID plus `.url.filtering` (`dev.openbrick.still.phone-protection.url.filtering`). Dataset export defaults and the packaged manifest use that identity. Existing service deployments require a matching release; the current packaged artifact is the small LAN development fixture described in the phone test runbook; full-corpus and production-service readiness remain separate. The compiler/host/provider now reject mismatched identity data.
5. For **local Apple Development** signing, use `STILL_MAC_SIGN_IDENTITY = Apple Development` and `STILL_MAC_FILTER_ENTITLEMENT = content-filter-provider`. A separate approved Developer ID distribution uses the matching Developer ID identity/profiles and `content-filter-provider-systemextension`. Development entitlements are explicit files so Xcode can show the Content Filter capability. Developer ID builds must additionally select `StillHost.DeveloperID.entitlements` and `StillFilter.DeveloperID.entitlements` through the two `STILL_MAC_*_ENTITLEMENTS` settings. These values are different on purpose; do not mix a development profile with the Developer ID entitlement. This follows [Apple DTS guidance](https://developer.apple.com/forums/thread/737894). iPhone uses `STILL_PHONE_SIGN_IDENTITY` with the approved `url-filter-provider` profiles.

The Mac host now uses an explicit Info.plist: the shared-group field had been omitted from generated metadata, and the new bundle check caught/fixed it. Host/provider group and entitlement fields must match after build. The provider receives the exact host group-directory path through vendorConfiguration, avoiding a separate root-user container. A signed test must still prove cross-process access; a compile cannot.

## Provisioning request after membership is active

This is the reviewable resource plan, **not authorization to create it**. First reuse any eligible existing resources. Choose the actual bundle root and exact entitled group before registering identifiers; `dev.openbrick.still` is the approved bundle root and `group.dev.openbrick.still` is the approved literal App Group.

| Component | Required development profile grants |
|---|---|
| Mac host, chosen bundle root | Network Extension `content-filter-provider`, System Extension installation, exact shared Mac App Group |
| Mac provider, root + `.mac-filter` | Network Extension `content-filter-provider`, same shared Mac App Group |
| iPhone host, `STILL_PHONE_BUNDLE_ID` | Network Extension `url-filter-provider` |
| iPhone provider, phone host ID + `.url-filter` | Network Extension `url-filter-provider` |

If none exists, the first request is for one local Apple Development signing identity (including its private key), the required explicit identifiers/capabilities, one Mac App Group, and the corresponding development profiles. Register only the specifically approved test devices when required. Confirm actual Apple portal grants before building; request any additional capability approval Apple requires. Do not create Developer ID/distribution credentials merely to run a local development test.

After approval and provisioning, enter only public signing identifiers/profile names in ignored `LocalSigning.xcconfig`, generate/build without automatic provisioning, and verify the actual signatures and embedded profiles. Keep signing keys in the system keychain. Do not export them into the repository. Mac staging/activation and physical iPhone installation/URL-filter activation are separate approvals after the candidates and rollback are concrete.

## Build and inspect without activation

```sh
./scripts/build-protection.sh mac unsigned
./scripts/build-protection.sh iphone unsigned
# After existing identities/profiles are configured:
./scripts/build-protection.sh mac signed
./scripts/build-protection.sh iphone signed
```

These scripts perform only `xcodebuild build`. They do not use provisioning-update or device-registration flags, open/run the product, copy it to Applications, install a profile or activate an extension. A signed build may ask for access to the existing local signing key; review that OS prompt yourself. No new identity is created by our workflow.

Inspect the **actual built bundle**, not a successful build label:

```sh
python3 scripts/signing-preflight.py --platform mac \
  --app .build/signing-mac-signed/Build/Products/Debug/StillMacProtection.app
python3 scripts/signing-preflight.py --platform iphone \
  --app .build/signing-iphone-signed/Build/Products/Debug-iphoneos/StillPhoneProtection.app
```

Preflight is read-only. It checks code-signature integrity, real team signatures rather than ad-hoc signatures, host/provider identity and group agreement, required entitlements, embedded-profile team/app/capability/group/expiry, and iPhone Bloom hash/identity/expiry/service location. It returns exit2 when blocked, never a fabricated pass. Current unsigned reports are in `Artifacts/mac-signing-preflight.json` and `Artifacts/iphone-signing-preflight.json`; they correctly fail. The helper's nine profile/signature-validation tests use synthetic metadata, not created signing certificates.

The Mac candidate must ultimately be staged in `/Applications` before an activation request; staging is a separate reviewed step and has not occurred. Preflight does not install it. An iPhone static check always leaves physical service/auth/relay acceptance outstanding.

## First Mac test: approval required

Before asking, produce the signed host/provider, inspect their profiles/entitlements, confirm the exact app/group IDs and show the concrete candidate path. Keep a copy of the prior app if one exists; do not overwrite it silently. Confirm the initial policy is Balanced with no active schedule/recovery and review any existing exceptions locally. Do not erase user preferences.

The approval request must identify the signed candidate and explain:

> This will register Still's bundled Mac system extension and enable its socket filter. It evaluates local category rules using exposed hostnames or visible HTTP Host/TLS SNI. It changes neither DNS nor proxy/VPN settings, installs no root certificate and applies no removal lock. Existing allowed flows and ECH/custom-stack/QUIC metadata gaps remain. Roll back through Still → Diagnostics → Disable Still, or System Settings → Network → VPN & Filters → disable Still. Remove Still configuration deletes only Still's configuration. Do you approve this specific Mac activation?

No tool or test in this checkpoint has submitted that request or clicked an activation button.

After explicit approval only:

1. Stage the verified signed app, launch its host, keep System Settings reachable and approve only the named Still provider. Do not bypass SIP/Gatekeeper/management or other security restrictions. If permission is denied, stop and record that real result.
2. Run the native Mac deny/control probe. It must receive an allowed loopback response, observe zero requests at the denied origin, and read a matching nonce/policy receipt from the provider. Inactive or incomplete results must remain unverified.
3. With safe synthetic fixtures, verify category and explicit exception precedence, schedule transition, recovery expiry, malformed/unknown metadata, IPv4/IPv6, HTTP/TLS/QUIC paths that are actually supported, and an unrecognized protocol. Do not visit harmful sites. Record exactly which callbacks and destinations were seen, without keeping browsing logs.
4. Confirm ordinary health/education/art requests and basic connectivity. Any unexpected outage: disable Still immediately using its UI or the OS switch. Do not leave the user offline to collect more evidence.
5. Separately verify sleep/wake, network switching, host quit, provider/host restart, Mac restart and feed failure. Each permission-requiring action needs its own authorization when not included in the agreed test. Build/source tests do not count as these results.
6. Disable Still and prove normal connectivity returns. Remove its configuration only with approval. Extension registration/deactivation is separate from disabling its filter; do not remove system files or disable SIP. No success claim until the actual device checks are recorded.

Test records should retain aggregate counts/timing, policy fingerprint, provider version and pass/fail scope. Avoid full URLs, query strings, page contents, screenshots of other apps or raw flow history.

## iPhone work prepared independently

The unsigned iPhone target and real encrypted local PIR test pass. Signing identity now propagates into its manifest and service usecase. To rebuild for the chosen registered app ID, export a fresh dataset with:

```sh
.build/spm-current/out/Products/Debug/stillctl dataset Artifacts/URLRelease \
  --bundle-id dev.openbrick.still.phone-protection \
  --server https://YOUR_APPROVED_PIR_SERVICE
# Add --pack/--policy only for the verified pack and intended supported policy.
```

Process its `url-config.json` using the pinned Apple builder, stage it with `scripts/prepare-url-data.py`, and rebuild. A local `--fixtures`/loopback artifact is not a reachable physical-phone service. The existing development artifact deliberately fails the production service gate.

The device test needs a separately approved reachable HTTPS PIR/Privacy Pass service and service authorization. Apple's distributed URL-filter configurations need Identity & Trust/relay registration; development-signed exceptions must be validated under the actual device/OS. No token, issuer key, hosting, public DNS, CloudKit registration or paid service was created. Do not create credentials or publish infrastructure without approval. [Apple URL-filter configuration](https://developer.apple.com/documentation/networkextension/url-filters) and [official PIR setup](https://developer.apple.com/documentation/networkextension/setting-up-a-pir-server-for-url-filtering).

Before any physical installation, ask which paired iPhone to use and obtain explicit approval for that named device, installation and URL-filter change. Do not enable Developer Mode, trust a profile, change DNS/VPN, supervise the device or bypass an existing management policy. The URL-filter app is not a management-profile or certificate-interception product.

Initial service-failure behavior remains fail open. Whole-domain deny categories/permanent compatible exceptions work in its dataset model; precise schedules, dynamic unknown-site classification, arbitrary decrypted app images and universal custom-stack coverage remain unavailable. Positive Apple API verdicts, allowed connectivity, real service/auth behavior and recovery must be tested before calling the phone protected.
