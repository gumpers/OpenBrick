# OpenBrick

OpenBrick is a free, open-source app for iPhone and Mac that helps you keep explicit content off your own devices. It blocks adult sites, hides explicit media in the official X and Instagram apps, and locks its own off switch behind a physical key you keep somewhere inconvenient.

It is built for adults who choose it for themselves. There are no accounts, no ads and no analytics, and nothing you look at is uploaded.

OpenBrick is not affiliated with or endorsed by Brick (getbrick.com). The physical key is an original feature.

## Status

OpenBrick is in development and is not on the App Store yet. Some parts work in development builds; others have not run on a real iPhone. Read the limits below before relying on it.

| Part | State |
|---|---|
| Screen Time lock with a physical key (NFC tag or printed QR) | Implemented and unit-tested. On-device checks are in progress. |
| Website blocking with Apple's URL filter | Works in development builds. Needs a hosted filter service, which is not running yet. |
| Self-hosted checkpoint for X and Instagram media | Works on a private network. |
| On-device media filter | In progress. The decision engine, certificate code and tunnel core are written and tested; the iPhone tunnel that uses them is not finished. |
| Mac app | Builds and runs. Native filtering needs signing and Apple approval. |

## How it works

- **The key.** You pair an NFC tag or print a QR code. Turning protection off, pausing it, releasing the Screen Time lock or rotating the key all need that key. Face ID, a button or a confirmation dialog cannot stand in for it. Tightening protection never needs the key.
- **Screen Time.** OpenBrick uses Apple's Family Controls and Managed Settings to block chosen apps and to stop OpenBrick being deleted while the lock is on.
- **Website blocking.** Apple's URL filter checks requests against a category list on the device. Possible matches are confirmed through Apple's private information retrieval, so the filter service does not learn which address was asked about.
- **Media filtering.** For a short list of X and Instagram media hosts, a certificate authority created on your device decrypts media, checks it with a local model and blocks what is explicit. The certificate is name-constrained to those domains, so iOS will not accept it for anything else.

The details are in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), [docs/PHYSICAL-KEY-UNLOCK.md](docs/PHYSICAL-KEY-UNLOCK.md), [docs/TUNNEL-DESIGN.md](docs/TUNNEL-DESIGN.md) and [docs/ON-DEVICE-MEDIA-FILTER.md](docs/ON-DEVICE-MEDIA-FILTER.md).

## Limits

- It is not a parental-control or monitoring tool. It has no remote dashboard and reports to nobody.
- It only covers the apps, hosts and categories it lists. Other apps, other browsers and content inside encrypted app traffic are not checked.
- Apple's URL filter covers WebKit and URLSession traffic. Apps that use their own networking are not covered.
- The media model makes mistakes in both directions.
- A determined person can get around it. The key and the Screen Time lock make that slow and deliberate; they do not make it impossible.
- You cannot confirm that an App Store build was compiled from this source. Build it yourself if that matters to you.

[docs/VALIDATION.md](docs/VALIDATION.md) records what has and has not been verified.

## Privacy

OpenBrick keeps policy, the key verifier and app state on your devices. There is no cloud classifier, no page-content upload and no analytics. See [docs/PRIVACY.md](docs/PRIVACY.md).

## Build from source

### Swift package tests

The core modules build and test with Swift 6 on macOS or Linux:

```sh
swift test
```

On a Mac, `./scripts/test.sh` runs the package tests and the local integration checks.

Checks that need only Python 3:

```sh
python3 scripts/test-setup-local.py
python3 scripts/test-signing-preflight.py
python3 scripts/check-ui-copy.py
```

### The app

You need a Mac with Xcode, Swift 6 and a paid Apple Developer team. A free Personal Team cannot sign the Network Extension and Family Controls targets.

1. Copy `Native/Signing/LocalSigning.xcconfig.example` to `Native/Signing/LocalSigning.xcconfig` (ignored by Git).
2. Set your own team ID, bundle IDs and App Group in it.
3. Generate a local project, and optionally a Debug PIR service:

```sh
./scripts/setup-local.sh --server-url=http://your-mac.local:8080 --start
```

Add `--build-native` for an unsigned build or `--build-native-signed` once your signing is set up. Generated files go under `.build/still-local`. The script does not change DNS, VPN or proxy settings, certificates, profiles or Apple portal state, and it does not install or activate a filter.

More detail: [docs/SIGNING-AND-DEVICE-TEST.md](docs/SIGNING-AND-DEVICE-TEST.md) and [docs/APP-STORE-RELEASE.md](docs/APP-STORE-RELEASE.md).

### Self-hosted media checkpoint

The checkpoint in `Server/MediaCheckpoint` is Python and Docker. See [Server/MediaCheckpoint/README.md](Server/MediaCheckpoint/README.md).

## Repository layout

| Path | Contents |
|---|---|
| `Sources/` | Swift modules: `StillCore` (policy, key, lock), `StillMedia`, `StillCertificates`, `StillTunnelCore`, `StillPacketTunnel`, the app and `stillctl` |
| `Tests/` | Swift tests |
| `Native/` | Xcode project, extensions, entitlements and signing templates |
| `Server/` | The media checkpoint and the PIR hosting kit |
| `Vendor/ApplePIR/` | Apple's PIR service example, with local changes |
| `Site/` | The project website |
| `scripts/` | Build, test and check scripts |
| `docs/` | Design notes and runbooks |

The code still uses the working name `Still` in module names and bundle IDs.

## Contributing

Bug reports and fixes are welcome, especially for the parsers, the certificate code and the media host list. Never attach explicit images or video to an issue; describe the problem or give a public URL or hash instead. Report security problems, including ways around the key, privately rather than in a public issue.

## Licence

The code is released under the [MIT License](LICENSE). Third-party components and data have their own licences; see [NOTICE](NOTICE), [LICENSES/](LICENSES) and [LICENSES/DEPENDENCIES.md](LICENSES/DEPENDENCIES.md). Provenance for models and training data is in [docs/LICENSING-AND-PROVENANCE.md](docs/LICENSING-AND-PROVENANCE.md).
