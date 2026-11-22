# App Store release runbook

This document describes the release work for the default user path. It does not claim that Still is already in the App Store and it does not perform Apple or service operations.

## User experience

The App Store build must let a user install OpenBrick, approve the Apple URL-filter and Screen Time prompts, start protection, and pair an NFC tag or printed QR. The user must not regenerate a filter snapshot, host PIR, configure bundle IDs, or install Xcode.

The physical key remains local. The app stores its verifier in the device Keychain and uses the App Group only for shared protection state. Disable, Remove, recovery pause, Screen Time lock-down release, and key rotation wait for a successful NFC or QR unlock. The user can start protection and end a recovery pause in the app.

## Maintainer-controlled service

The current Apple URL-filter target uses the vendored PIR service and a matching Bloom and PIR dataset. The App Store archive must embed a manifest and `NSPIRConfiguration` that name the same the maintainer-operated HTTPS service and the phone bundle identifier's `.url.filtering` use case.

The maintainer's release process still needs to:

1. Build the category dataset and process its PIR shards with the pinned tools in `Vendor/ApplePIR`.
2. Run the service on an always-on host with TLS, restricted access, rate limits, durable Privacy Pass issuer keys, and a retention policy for service metadata.
3. Store the service URL and issuer URL in the private release configuration. Do not commit service tokens or private keys.
4. Generate the matching phone artifact with the release bundle identifier and service URL. Use the external artifact path supported by `scripts/generate_xcode.py` and `scripts/setup-local.sh`; do not overwrite `Native/URLData` in a contributor checkout.
5. Archive StillPhoneProtection with the paid team, the approved Network Extension and Family Controls capabilities, and the matching App Group.
6. Complete Apple's Family Controls distribution approval and the signed-device checks before submitting the App Store build.

This repository does not deploy the service, change DNS, request approval, create certificates, create profiles, register App IDs, or submit to Apple. The production service is not available to users until the maintainer completes those operations.

## Release identity

The current project defaults are:

- Team: YOURTEAMID
- Phone bundle ID: `dev.openbrick.still.phone-protection`
- App Group: `group.dev.openbrick.still`

Keep those values in the private release configuration unless the maintainer changes the product identity. The App Store archive must use the same identity in the host, URL-filter extension, DeviceActivity monitor, dataset manifest, PIR use case, and App Group entitlement.

## Required Mac checks

Run these checks on the Mac before any release decision:

- Run `swift test` and the native artifact checks.
- Build the generated project with Xcode and the paid team.
- Verify the Apple URL-filter prompt and the Screen Time prompt on an iPhone.
- Verify the NFC writer with a writable NTAG213, NTAG215, or NTAG216.
- Verify QR generation, printing, and camera scanning.
- Verify Keychain and App Group persistence across relaunch.
- Verify wrong, malformed, and unsolicited URLs stay rejected. An exact copied QR or URL remains an accepted duplicate by design.
- Verify Disable, Remove, recovery pause, and Screen Time lock-down release stay blocked until the paired key succeeds.
- Verify the Mac app separately if the Mac product is included in the release.
