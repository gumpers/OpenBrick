# Dependency and data licences

| Component | Version/source | Licence / handling |
|---|---|---|
| Still original source/UI/tests | This repository | MIT, root LICENSE |
| Adult, Gambling and Malware domain lists | ShadowWhisperer/BlockLists commit d83f7df1f24b8641b04574de348e066298893473,23 October 2026 | Upstream Unlicense; full licence preserved in ShadowWhisperer-Unlicense.txt. Full source files, not hand-picked test entries |
| Swift standard library/toolchain | Tested Swift 6.4 in Xcode 27.1 | Apple toolchain / Swift Apache2.0 runtime exceptions; supplied by developer tools, not vendored here |
| Foundation, SwiftUI, AppKit, Network, CryptoKit, NetworkExtension, ExtensionFoundation | Apple SDKs | Apple SDK/platform terms; linked system frameworks, not third-party redistribution |
| FoundationModels/SystemLanguageModel | Optional Apple on-device runtime, OS26+ | Apple framework terms and acceptable-use requirements; no model weights downloaded or redistributed |
| SF Symbols used by name | System symbols at runtime | Apple symbol terms; no proprietary bitmap asset copied |
| Python integration/project generator | Standard library only | Python runtime licence; not bundled |

The app/core have no remote package dependency. The separately vendored Apple PIR service has pinned SwiftPM dependencies in Vendor/ApplePIR/Package.resolved; versions, upstream revisions and preserved licence/notice texts are indexed in [pir-dependencies.json](pir-dependencies.json). Apple PIR is pinned to 1363e51769ad07ffa11fe60e92bbacf216697627 under Apache 2.0. The exact Apple sample Bloom/hash implementation is under [Apple sample terms](Apple-URLFilter-Sample.txt). Still modifications are documented in Vendor/ApplePIR/STILL-CHANGES.md. There are no npm dependencies, paid subscriptions, Anthropic credentials or downloaded third-party models. No vendor branding, screenshots, lists or code were copied from Canopy or Netspark. Official vendor documentation informed platform/deployment research only.

Pinned data SHA256 values:

- Adult: c14ecbe5214352f826520b6eecb2ce08d3803bb972c7517d7e2a06445363bdba
- Gambling: 22c467b6c31ced8f31f6687367f00fb3096ed60d2a0fd98d6441dd451be8ba65
- Malware: c81f56d601ffe569f8fe31e340936989bcf3dc0568ac04628f3ac5415f06cf65
- Upstream licence: 6b0382b16279f26ff69014300541967a356a666eb0b91b422f6862f6b7dad17e

The maintainer's licence is explicit; this project has not independently audited all upstream collection provenance or accuracy. [Pinned source](https://github.com/ShadowWhisperer/BlockLists/tree/d83f7df1f24b8641b04574de348e066298893473).
