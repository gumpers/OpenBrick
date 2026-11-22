# Screen evidence

58 captures, indexed with verified dimensions, encoding and SHA256 in [manifest.json](manifest.json). There are16 actual iOS26.5 simulator captures and zero physical-device captures.

- [Mac browser ready](mac-enforcement/01-browser-ready.png): actual running native app, full licensed request rules installed, no external page loaded.
- [Actual Mac native status](mac-enforcement/02-native-status-not-enabled.png): real read-only manager result; native protection is not enabled.
- [Native probe refusal](mac-enforcement/03-native-probe-not-passed.png): real inactive provider cannot generate a protection-success state.
- [iPhone browser denied](ios-simulator/16-browser-deny.png): actual simulator app UI, safe synthetic exception prevents navigation. This is browser-only enforcement, not activated Apple URL filtering.

Every capture here predates the 12 November 2026 redesign of the set-up screens (Overview, Diagnostics, Lock-down, Traffic lab, Privacy & recovery and the key prompt). They show the earlier layout and wording until `scripts/capture-simulator.py` is run again on a Mac.

## Actual iPhone simulator

[Per-state manifest](ios-simulator/manifest.json). Files01–09 show Overview, Private browser, Categories, Exceptions, Schedule, App coverage, Diagnostics, Traffic lab and Privacy/recovery. Files10–16 show Strict, saved benign exception, enabled schedule, recovery, denied-permission **simulation**, update-failure **simulation**, and synthetic blocked browser navigation.

Captured by Apple's simulator screenshot interface after real app install/launch, using an in-memory app fixture. No profile/extension is embedded in that installed build. They are native iOS controls, distinct from older Mac compact previews. Permission/failure fixtures are deliberately labelled; a screenshot is not proof of the corresponding OS/network event. Some long screens continue below the captured viewport.

## Preserved earlier Mac evidence

`mac-live/`:16 actual native app captures from the first slice: eight screens, recovery pause, fixture results, listener running/stopped, denied preview, saved host-only exception, Strict and schedule states. Earlier copies of interface wording are preserved as historical evidence. Original CUA captures use JPEG encoding despite their `.png` filenames; the manifest now detects this accurately instead of reading invalid PNG dimensions.

`native-renders/`:15 offscreen NSHostingView renders with in-memory fixtures, including missing pack/update failure/permission simulation. These are layout evidence, not installed-device tests.

`compact-layout-previews/`:8 Mac-hosted393-point renders. They are not iPhone or simulator captures. Use the separate actual simulator folder for iOS appearance.

Normal Still operation takes no screenshots. All captures show only Still, synthetic fixtures and public data; no browsing history or another application's private material is included.

