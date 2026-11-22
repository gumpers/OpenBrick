# First phone URL-filter test

**17 November 2026 (dataset pipeline):** `scripts/rebuild-url-dataset.sh` rebuilds the checked-in manifest and Bloom binary with a 45-day window. `.github/workflows/url-dataset.yml` runs it weekly on macOS, plus on manual dispatch, and opens a pull request. `scripts/check-url-manifest.py` runs in CI and fails when fewer than 14 days remain or when the binary and manifest disagree. Development datasets keep the 7-day default (`stillctl dataset … --valid-days N`, 1–120). A shipped app keeps the manifest it was built with, so a release build must ship well inside the window until signed remote dataset updates exist. The hosted PIR shards must be rebuilt from the same run once hosting exists (see `PIR-HOSTING.md`).

**17 November 2026 (issuer URL):** The manifest now carries `pirPrivacyPassIssuerURL` separately from `pirServerURL`, and the host app reads `STILL_PIR_ISSUER_URL` for `NSPIRConfiguration.PrivacyPassIssuerURL`. `stillctl dataset … --issuer URL` sets it. Without `--issuer` it defaults to the server URL, which is right for the local PIR service because that service issues its own tokens. The checked-in manifest uses `https://configure-before-release.invalid` and `https://issuer.configure-before-release.invalid`. The app refuses to activate against any `.invalid` host. Once a domain is chosen, only the manifest (`--server`, `--issuer`) and the two private xcconfig values change.

**17 November 2026:** The policy fingerprint no longer covers a disabled schedule, whose default time zone is the device's own. Before this change the bundled manifest matched the default policy only on devices set to Australia/Sydney. The checked-in manifest was regenerated for the three-category default policy: same 290,390 keys and the same Bloom hash, a new policy fingerprint `6e6fca3b…`, and it expires **2026-11-23T20:53:16Z**. The service URL is still the non-routable placeholder. Any paired PIR server dataset built before this change has the old fingerprint and must be rebuilt.

**12 November 2026:** The checked-in full-corpus Bloom manifest was regenerated from the existing all-category policy and corpus. It contains 290,390 keys, retains the previous revision, policy fingerprint and Bloom hash, and expires **2026-11-18T14:12:52Z**. The checked-in service URL remains a non-routable placeholder. A separate, ignored local candidate was built with the historical private endpoint; an unsigned phone build passed packaging checks, but its signed build failed because the available phone-host provisioning profile lacks NFC Tag Reading. No current server dataset, service reachability, signed candidate or physical activation was verified. Regenerate a paired dataset for the approved endpoint and policy before a real test; do not extend the expiry by editing this file or the manifest.

This is a Debug-only, removable fixture test, not full category protection. The historical staged Bloom/PIR release contained `adult.fixture.test`, `gambling.fixture.test`, `malware.fixture.test`, and `apple.com/url-filter-test` and expired at **2026-11-10T03:44:53Z**; it must be regenerated before use. The local processed release and service config are in ignored `Artifacts/URLDeviceTest-strip-www`; only the matching manifest/Bloom pair is packaged and committed.

Use the `StillPhoneProtection` **Debug** build: host `dev.openbrick.still.phone-protection`, extension `.url-filter`. Release builds reject HTTP, including local hosts. Debug permits only `.local`, localhost, exact IPv4/IPv6 loopback, RFC1918 IPv4 and Tailscale's 100.64.0.0/10 range. Public HTTP, URL credentials, queries and fragments are rejected. HTTPS remains accepted in both configurations. No DNS resolution is used to broaden the allowlist.

## Coordinator: start the prepared service

From this checkout (service has not been started by the preparation task):

```sh
cd Artifacts/URLDeviceTest-strip-www
../../.build/pir-issuer-fix/release/PIRService --hostname 0.0.0.0 --port 8080 service-config.json
```

`service-config.json` uses one processed shard, file stem `url`, usecase `dev.openbrick.still.phone-protection.url.filtering` and Apple's public test tokens `AAAA`, `BBBB`, `CCCC`. These examples are not production credentials. No report directory is configured. Stop with Ctrl-C after disabling the phone filter.

Keep the Mac awake and reachable from the phone on the same LAN. `.local` uses mDNS; Tailscale connectivity alone does not establish mDNS reachability. This task does not change firewall, DNS or Tailscale settings. An alternate IP requires regenerating/staging the matching manifest and rebuilding the app, because activation compares the endpoint exactly.

## The maintainer: activate and test

1. Coordinator builds/signs/installs the Debug phone-protection app. Open **OpenBrick → Settings → Advanced → Diagnostics** and scroll to **URL filter**. The service URL and token fields are under **Service**.
2. The endpoint is prefilled from the packaged manifest. Verify `http://my-mac.local:8080`; enter `AAAA` in the token field. The app never prefills or persists the token to disk. It keeps the token in memory across retries, and clears it on explicit Disable/Remove or when the user edits the field. Enter it again after relaunch.
3. The default policy for new users enables all three categories; existing saved preferences are not changed. The fixture uses that policy: Adult, Malware and Gambling on, Balanced, no exceptions, no active schedule/recovery, and the generation Mac's Australia/Sydney schedule time zone/default schedule fields. The exact policy fingerprint must match. If existing preferences differ, preserve them and regenerate the release for that policy; do not bypass the check.
4. Tap **Review activation… → Enable OpenBrick filtering**, then approve Apple's prompt if shown. The app uses the same service URL for PIR and the Privacy Pass issuer. Expired or mismatched manifest/server/identity/policy data is rejected. Nothing activates on launch.
5. Tap **Read status**, then **Probe URL filter**. The probe expects Apple's mandatory test URL to be denied and a benign reserved fixture URL to be allowed. Record the actual result; compilation and configuration alone are not evidence of enforcement. Reserved `.test` domains need not resolve for these API verdict checks.
6. Roll back with **Disable OpenBrick**. Use **Remove OpenBrick configuration** to remove only OpenBrick's configuration if desired. Confirm normal connectivity before stopping the service. No removal lock is applied; initial service failures remain fail-open.

The existing production signing preflight still requires HTTPS and will reject this local test artifact. It is not the acceptance gate for this explicitly approved Debug-only test. No Apple submission, device registration, service startup, installation or automated activation is part of the preparation task.

Reference: Apple's bundled [TestingInstructionsNEURLFilter](../Vendor/ApplePIR/Sources/PIRService/PIRService.docc/TestingInstructionsNEURLFilter.md).

## Diagnosing a saved filter that does not run

The phone app is branded **OpenBrick**. The Fable presentation uses the OpenBrick mark and shared warm-paper/ink tokens. Bundle IDs and the existing **Crossed** Xcode scheme name are unchanged.

Read status before deleting anything. Diagnostics now shows `isEnabled`, actual and expected provider IDs, runtime status with raw value, server URL, saved-token presence (never its value), and `lastDisconnectError` with its domain/code/description. An empty VPN & Device Management screen alone does not establish whether the URL-filter manager saved a configuration; use the reloaded manager evidence.

Activation identifies preflight endpoint/token/manifest/policy/expiry/ownership failures separately from `setConfiguration`, `saveToPreferences`, and post-save reload errors. NSError descriptions and underlying causes are shown with credentials redacted. The last activation result stays visible when status or a probe is refreshed. A successful save is followed by a reload and enabled/provider/server persistence check; starting/stopped never means running. Probe output includes both actual verdicts and runtime state after the verdict calls.

The service previously ignored `issuerRequestUri` and always returned relative `/issue`. The service now honors an explicitly configured absolute issuer URI. The local ignored config has `"issuerRequestUri": "http://my-mac.local:8080/issue"`. The coordinator must rebuild PIRService and restart the existing service for that code change to take effect; no running service was restarted by this task. Use a separate build output if the existing binary is still running:

```sh
swift build --package-path Vendor/ApplePIR --scratch-path .build/pir-diagnostics --build-system native --disable-sandbox --force-resolved-versions -c release --product PIRService --jobs 6
cd Artifacts/URLDeviceTest-all-categories
../../.build/pir-diagnostics/release/PIRService --hostname 0.0.0.0 --port 8080 service-config.json
```

Stop the coordinator-owned old service before binding the replacement to the same port. This fixes a verified ignored-config bug, but phone enforcement remains unverified until the new diagnostics and probe succeed. Repeated authentication log entries alone do not prove authentication failure or query success. The extension uses bundled resources, not an App Group, so no extension group entitlement was added.

After reinstall, first Read status and retain the result. There is **no mandatory removal** just to view diagnostics. After the corrected service is running, use Disable Still (or Remove Still configuration for a deliberate clean retry), re-enter the test token, and Review activation → Enable Still filtering. Read status until it reports running before probing. If activation fails, retain the step/domain/code/underlying diagnostic; do not repeatedly remove it and lose evidence. Disable/Remove clears the in-memory field; no launch hook activates protection.

The physical-device retry on 3 November confirmed the earlier activation failure was a policy fingerprint mismatch: all three categories were enabled on the phone while the old fixture enabled only Adult and Malware. The current fixture was regenerated for all three. The exact-match gate remains intact; local preferences are preserved. Host/extension build and marketing versions now match (1 / 0.2.0). A saved invalid manager status is not a successful activation.

The next device attempt passed that policy gate but failed at `saveToPreferences` with `NEURLFilterManager.Error.configurationInvalid` (code 1). The iOS path now supplies a localized configuration description, **OpenBrick URL filtering**, before saving, matching the named-configuration setup already used by the Mac path. Read status includes the saved description, and activation errors include the symbolic manager error. This addresses a missing field; whether it resolves the device rejection still requires a successful physical save. Keep the existing configuration for the first retry, re-enter the test token after relaunch, and activate once. Do not probe until status reports running. No removal or policy reset is required for this diagnostic retry.

## Dataset keys must match the system's lookup form

The system's default URL parsing strips a leading `www.` before Bloom and PIR lookups (`DomainOptions.stripWWW`). On 3 November 2026 the earlier key `www.apple.com/url-filter-test` returned **allow**, while the host-only key `adult.fixture.test` returned **deny**. `URLDataset.systemKey` now stores every key without a leading `www.`.

After a reinstall, status can read `invalid` until the filter is first used. A probe showed it change to `running` during the verdict calls. Restarting the local service discards its in-memory Privacy Pass keys, so the phone's cached tokens get `401 No token key found` until it fetches new ones. This recovered by itself within about two minutes.

## Picking up a new prefilter

A changed prefilter in the app bundle is not used straight away. iOS asks the extension for it on its own schedule, at most every `prefilterFetchInterval` (2,700 seconds minimum). Disable/Enable and reinstalling do not force a refetch. On 3 November 2026 the phone kept answering from the old prefilter until **Remove Still configuration** and a fresh Enable. After that, the probe returned deny, deny and allow, with one successful lookup in the service log. Enable also calls `resetPIRCache()` and `refreshPIRParameters()`, as Apple recommends after the server dataset is re-processed.

A probe passes when status is `running` after the verdict calls and all three verdicts are correct. Status before the first verdict is often `invalid`, because the system starts the filter on first use.
