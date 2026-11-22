# Licensing and provenance review

Reviewed 2026-11-10 on branch `t3/7948198f` (base `e36d814`). Classifier material was read from `origin/main` at `2b83b6b`, because this branch has no `Server/` tree (it diverged from main at `71afb01`, before the classifier was merged). This is an engineering review, not legal advice. **Unverified** marks anything I could not confirm.

Three targets are assessed:

- **(a)** a free App Store iPhone app that classifies media on device;
- **(b)** the optional self-hosted Docker GPU checkpoint (`Server/MediaCheckpoint/`);
- **(c)** a public GitHub repo, if published later.

## 1. Summary

| Question | Answer |
|---|---|
| Is any trained head built on non-commercial or research-only data? | **No.** All three heads were trained on Open Images V7 train only (annotations CC BY 4.0, images listed as CC BY 2.0). Gated research archives appear only in `score_archive.py`, an evaluation-only script. The docs say no archive set was downloaded. |
| Do model weights ship in git today? | **No.** No weight files are in either tree. Docker builds pull the models from Hugging Face at pinned SHAs. Only the three head JSONs (768 floats each) are committed. |
| Do any shipped weights have a restrictive licence? | **No.** The runtime defaults are Apache-2.0. Freepik is MIT and evaluation-only. |
| Do any shipped weights have undisclosed training data? | **Yes.** Falconsai ("proprietary dataset", about 80k images) and AdamCodd ("around 25,000 images (drawings, photos...)", unnamed) do not disclose data provenance. The licence is clean on paper, the data behind it is unknown. |
| Is an on-device model in the app today? | **No.** `LocalModel.swift` uses only Apple FoundationModels. There is no CoreML, Vision or SensitiveContentAnalysis code on this branch. |

### Top blockers

1. **The App Store on-device classifier does not exist yet, so there is nothing to clear.** The SensitiveContentAnalysis route is bound by DPLA 3.3.3(N): no off-device transmission of results, which includes the user's own checkpoint server. It is also scoped to media "that users send and receive in Your Application", so it cannot scan other apps' media. A CoreML conversion of Falconsai or AdamCodd is licence-feasible under Apache-2.0, but the teachers' training data is undisclosed (section 4).
2. **Falconsai and AdamCodd training data is undisclosed.** This cannot be fixed from outside. Options are to accept the residual risk and document it, or to prefer a student or head trained only on Open Images (section 4).
3. **Public-repo identity and infrastructure leakage.** Tracked files contain the personal tailnet hostname (`*.ts.net`) in 8 files, a personal-name bundle ID (`dev.openbrick.*`) in 10 or more files, an Apple Team ID, and named individuals in the eval docs. None is a credential, but each needs a decision before publishing (section 8).

Other must-fixes:

- `LICENSE` points to `Sources/StillCore/Resources`, but the data is in `Sources/StillCore/CategoryData`.
- No Apache-2.0 licence text or NOTICE ships with the model weights.
- The App Store build needs an in-app acknowledgements screen.

## 2. Code and data in this repo

| Artefact | Source and pin | Licence | Redistribute / commercial | Obligations | Verdict |
|---|---|---|---|---|---|
| Still original code, UI, tests | this repo | MIT (`LICENSE`, "Still contributors") | yes / yes | keep notice | OK |
| Category lists `adult.txt`, `gambling.txt`, `malware.txt` | [ShadowWhisperer/BlockLists @ d83f7df](https://github.com/ShadowWhisperer/BlockLists/tree/d83f7df1f24b8641b04574de348e066298893473), 2026-10-23 | The Unlicense (GitHub API reports `unlicense`; `LICENSES/ShadowWhisperer-Unlicense.txt`) | yes / yes | none required. The licence text is kept anyway. | OK |
| Apple URL-filter sample Bloom code (`Sources/StillCore/AppleBloom/*.swift`) | Apple sample code | MIT-style permission notice, Copyright 2026 Apple Inc. (`LICENSES/Apple-URLFilter-Sample.txt`) | yes / yes | the notice must be included in all copies. Each source file only says "See the LICENSE.txt file". | OK with attribution |
| Vendored Apple PIR service (`Vendor/ApplePIR`) | [apple/pir-service-example @ 1363e51](https://github.com/apple/pir-service-example) | Apache-2.0 (`Vendor/ApplePIR/LICENSE.txt`) | yes / yes | keep LICENSE and NOTICE, mark modifications (`STILL-CHANGES.md` does this) | OK with attribution |
| PIR SwiftPM dependencies | indexed in `LICENSES/pir-dependencies.json` with revisions | Apache-2.0, MIT or BSD per upstream, texts preserved under `LICENSES/PIRDependencies/` | yes / yes | NOTICE files are present for nio, crypto, asn1, certificates, log, metrics, http-types, hummingbird, async-http-client, swift-homomorphic-encryption | OK with attribution |
| `Native/URLData/prefilter.bin` (512 KB Bloom data) and `url-prefilter.json` | generated from the three lists above | derived from Unlicense data | yes / yes | none. `url-prefilter.json` embeds a tailnet hostname (section 8). | OK |
| `blocked-placeholder.png` (904 B, `origin/main`) | added in `e534ebf` | **unknown**: assumed original, no provenance recorded | **unverified** | record authorship | unknown |
| SF Symbols used by name, system frameworks, FoundationModels | Apple SDK | Apple SDK terms | linked at runtime, not redistributed | follow Apple terms | OK |

**Notes on the lists**

- The ShadowWhisperer file hashes in `LICENSES/DEPENDENCIES.md` match the files on disk. I re-ran `sha256sum` and all four match.
- The maintainer's Unlicense covers the maintainer's compilation. `DEPENDENCIES.md` says the project "has not independently audited all upstream collection provenance". Domain names are facts, so I rate the risk low, but the upstream collection process is unverified.
- The root `LICENSE` footer names the wrong directory (`Resources`). Fix it to `CategoryData`.
- This branch has no `NOTICE` or acknowledgements file for the app UI. The App Store build must show the Apple sample notice, the Apache-2.0 notices and the Open Images credit (section 5).

## 3. Models (origin/main, `Server/MediaCheckpoint/classifier/`)

Pins come from `Dockerfile` and `Dockerfile.onnx` (`MODEL_PINS`). I confirmed each revision through the Hugging Face API (`/api/models/<id>/revision/<sha>`). Neither repo is gated or private. Both are Apache-2.0 per card metadata.

`download_model.py` fetches only `*.json`, `*.safetensors`, `*.txt` and `*.md`, and records `pins.json`. The pickle-format files in the Falconsai repo (`pytorch_model.bin`, `optimizer.pt`, `falconsai_yolov9_nsfw_model_quantized.pt`) are therefore **not** pulled. Neither repo contains a `LICENSE` file, so the Apache-2.0 text must be added when redistributing.

| Model | Pin | Licence | Weights redistributable | Commercial / App Store | Attribution | Derived or distilled model inherits? | Verdict |
|---|---|---|---|---|---|---|---|
| [Falconsai/nsfw_image_detection](https://huggingface.co/Falconsai/nsfw_image_detection): ViT, fine-tuned from `google/vit-base-patch16-224-in21k`, 2 classes | `96cb0d0342c7afb80cab76ecc58b265fa44da256` (safetensors) | Apache-2.0 (card) | yes | yes | Apache-2.0 §4: licence copy, state changes (ONNX int8, CoreML), keep any NOTICE. The card names no copyright holder. | The licence puts no restriction on outputs, so a student trained on its outputs is not encumbered by the licence. **Training data is a "proprietary dataset" of about 80,000 images, unnamed. Provenance is unverified.** | OK with attribution; the provenance risk stays open |
| [AdamCodd/vit-base-nsfw-detector](https://huggingface.co/AdamCodd/vit-base-nsfw-detector): ViT, fine-tuned from `google/vit-base-patch16-384`, flags "sexy" as NSFW | `8587de998f441aac03fdd57a85d2e4cb808c7d64` (safetensors, plus the repo's own ONNX variants) | Apache-2.0 (card) | yes | yes | as above | as above. **Training data is "around 25,000 images (drawings, photos...)", unnamed. Provenance is unverified.** | OK with attribution; the provenance risk stays open |
| [google/vit-base-patch16-224-in21k](https://huggingface.co/google/vit-base-patch16-224-in21k) and [google/vit-base-patch16-384](https://huggingface.co/google/vit-base-patch16-384): pre-training bases | current hub heads `b4569560`, `2960116e`; the exact base revisions behind the fine-tunes are not recorded | Apache-2.0 (card metadata) | yes | yes | as above | pre-trained on ImageNet-21k (and ImageNet-1k for the 384 model). ImageNet's terms of access are widely described as non-commercial research. **I could not load image-net.org from here, so this is unverified.** Treat it as a low, industry-wide, unresolved risk. | OK with attribution; note the risk |
| Falconsai `falconsai_yolov9_nsfw_model_quantized.pt` | in the Falconsai repo, **not downloaded** | card says Apache-2.0. A YOLOv9-based model may carry upstream code licence terms. **Unverified.** | n/a | n/a | n/a | n/a | do not ship; unreviewed |
| Freepik/nsfw_image_detector (EVA02, 448 px): evaluation only | `15b85477` (short), not in the default build | MIT (card). Base `timm/eva02_base_patch14_448...in22k_ft_in22k_in1k`. Card says 100,000 manually labelled images, dataset not published. | yes | yes | keep the MIT notice | provenance unverified | unknown until used; not shipped |
| LukeJacob2023/nsfw-image-detector: evaluation, optional `export_onnx.py` key | `d6c321d7` (short) | Apache-2.0 (card); base is the ViT-in21k model above; "custom dataset about 28k images" | yes | yes | as above | provenance unverified | unknown until used; not shipped |
| Marqo/nsfw-image-detection-384: evaluation, `scorers.py` key | `0c26ec22` (short) | Apache-2.0 (card); "proprietary dataset of 220,000 images" | yes | yes | as above | provenance unverified | unknown until used; not shipped |
| openai/clip-vit-large-patch14 and `-base-patch16`: zero-shot evaluation, `scorers.py` | `32bd6428` and `57c21647` (short) | MIT per [openai/CLIP](https://github.com/openai/CLIP). The HF card carries no licence tag. The card says **"Any deployed use case of the model - whether commercial or not - is currently out of scope"** and describes web-crawled training data plus YFCC100M. | yes | the card is an intended-use statement, not a licence term | MIT notice | the same intended-use language would reach a student distilled from CLIP | do not ship; keep evaluation-only |
| NudeNet (not used) | n/a | the repo's evaluation doc calls it AGPL-3.0 via Ultralytics YOLOv8; ultralytics is AGPL-3.0 per the GitHub API | n/a | would force AGPL on a combined work | n/a | n/a | do not ship |

Only the Falconsai and AdamCodd rows reach a default build. The others are reachable by switching env keys or `scorers.py`, so that code should not ship in a published image unless needed.

Weights are baked into images at build time:

- `vit` (torch): safetensors in `/models`.
- `light` (ONNX): `export_onnx.py` runs a dynamic int8 MatMul quantisation and then deletes the safetensors. The int8 ONNX file is a derivative under Apache-2.0 §4 and needs the notice.

## 4. Trained heads, datasets and student models

### Heads

| Head | Backbone | SHA-256 (first 16) | Training data | Verdict |
|---|---|---|---|---|
| `heads/adamcodd.json` | AdamCodd at 384 px | `b971f2bcb8a3580e` | 8,716 Open Images V7 **train** images, 1,947 positive | OK with attribution |
| `heads/adamcodd224.json` | AdamCodd at 224 px | `d02282ee94bc1cbc` | same | OK with attribution |
| `heads/falconsai.json` | Falconsai | `8314d1bffa146658` | same | OK with attribution |

The head metadata in all three JSONs matches `n=8716, positives=1947`, which matches `docs/classifier-evaluation.md`.

**Training source (`build_train.py`, `fetch_train_labels.sh`).** The data is the Open Images V7 train split: human-verified image-level labels plus human-drawn boxes (Brassiere, Swimwear). Images with any child label, or a Girl or Boy box, are excluded. Evaluation uses the validation and test splits only.

**Licence.** Google lists annotations as CC BY 4.0 and images as CC BY 2.0. Google adds that it makes "no representations or warranties regarding the license status of each image". Source: [Open Images V7 facts](https://storage.googleapis.com/openimages/web/factsfigures_v7.html).

**Findings.**

- No head touches non-commercial or research-only data.
- The heads are 768 logistic-regression weights. They contain no image content and no per-image attribution.
- Requirement: a head only works with its Apache-2.0 backbone and inherits that backbone's provenance caveat.
- Attribution (cautious reading): credit "Open Images (Google LLC), CC BY 4.0 annotations and CC BY 2.0 images" in NOTICE.
- The per-image author manifest (`manifest-train.csv`) lives outside git in `~/.local/share/openbrick/still-recall/`. I could not inspect it. Archive its hash and row count, but do not commit images.
- The docs say that when the metadata stream broke at about 85%, some no-person negatives lack an author line and carry only the dataset-level licence. That is a small, documented gap.

**Archive and research sets.**

- `tests/eval/score_archive.py` reads labelled NSFW zips or parquet files in memory and emits scores only. The docs say no such set has been downloaded.
- `docs/classifier-evaluation.md` says `deepghs/nsfw_detect` is MIT-tagged, gated, of unknown provenance, and awaiting the owner's go-ahead. Treat it as **do not use** until its provenance is verified.
- Any licensed research set proposed later must be checked for non-commercial terms before it is used in **any** training, and it must never be a source for a head or a student.

### Distilled on-device student

A student trained from a teacher's outputs, or from a dataset, inherits the following.

| Teacher or data | Restriction passed to the student | Rule |
|---|---|---|
| Falconsai, AdamCodd outputs | Apache-2.0 places no use restrictions on model outputs. The cards add none. The undisclosed teacher data is a residual risk, not a licence term. | allowed; document the teacher pins and the provenance gap |
| Open Images train (CC BY) | attribution only | allowed; credit in NOTICE |
| CLIP outputs | MIT on the weights. The card's out-of-scope wording is intent, not licence. | avoid; no need |
| Any gated "archive" research set, or data with non-commercial or research-only terms | if the terms say non-commercial or research-only, the student is plausibly tainted | **never train the student or a head on it. Any such head must not ship in the App Store build.** |
| Images users see on the phone, SCA verdicts, anything uploaded | privacy policy, App Review 5.1, DPLA 3.3.3(N) | never use as training data |
| Freepik, NudeNet | Freepik data is unpublished. NudeNet is AGPL. | do not use as a teacher for the app |

**Recommended recipe for a student.** Label licence-clean images (Open Images train, plus synthetic images) with the Falconsai and AdamCodd teachers and with the existing heads. Record teacher SHAs and the manifest hash. Do not add any unreviewed set.

## 5. Per-target verdict

| Artefact | (a) App Store | (b) Docker GPU checkpoint | (c) public GitHub repo |
|---|---|---|---|
| Still MIT code | OK | OK | OK |
| ShadowWhisperer lists, Bloom data | OK | OK | OK |
| Apple sample Bloom code | OK with attribution | n/a | OK with attribution |
| Apple PIR and its dependencies | not in the app binary (`Package.swift` has no dependencies; Xcode project not fully checked) | optional | OK with attribution (licences and NOTICE are in the repo) |
| Falconsai / AdamCodd weights (original, ONNX int8 or CoreML) | OK with attribution if converted. Not present today. | OK with attribution. Build locally, do not publish prebuilt images. | do not commit weights. Pin by SHA and download at build (current practice). |
| The three heads | OK with attribution | OK with attribution | OK with attribution |
| Freepik, Marqo, LukeJacob, CLIP | do not ship | not in default build | keep out of images; evaluation code only |
| Falconsai YOLOv9 `.pt` | do not ship | do not ship | do not ship |
| Gated or research archive sets | **do not use** | **do not use** | **do not commit, do not use** |

**Docker image notes (b).**

- `scripts/up.sh` builds locally (`still-media-classifier:local`), so Still never redistributes weights.
- The GPU path installs CUDA PyTorch wheels (`cu121`), which include NVIDIA CUDA libraries under NVIDIA's EULA. Redistribution terms are **unverified**, so do not publish a prebuilt GPU image.
- `apt install ffmpeg` pulls Debian's build, which is GPL-linked. This only matters if you publish images.
- Compose also pulls third-party images (mitmproxy, tailscale, coredns, Prometheus, Grafana OSS, an AdGuard exporter). The licences of those images are not reviewed here. Grafana OSS is AGPL-3.0 and `:latest` tags are unpinned (`Infra/monitoring/compose.yaml`). All are pulled by the user, not redistributed.

**Attribution checklist before any release.**

1. Apple sample notice.
2. Apache-2.0 text, with NOTICE files.
3. Falconsai and AdamCodd (Apache-2.0, with source repos and pins).
4. Open Images credit.
5. ShadowWhisperer (optional; keep the Unlicense text).
6. `google/vit-*` bases.
7. A "modified" statement for ONNX and CoreML conversions.

## 6. Apple-side terms

Retrieved 2026-11-10 from [Apple Developer Program License Agreement](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/) and [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) (page says "Last Updated: October 16, 2026"). Apple's [June 8 2026 news post](https://developer.apple.com/news/?id=a233fmpw) says 3.3.3(N) was revised ("Clarified requirements for use of the Sensitive Content Analysis framework"). The DPLA revision date itself is **unverified**.

- **SensitiveContentAnalysis, DPLA 3.3.3(N).** Quote: "You may not transmit off the user's device any information about whether an image or video has been identified by the Sensitive Content Analysis Framework as containing nudity or sexually explicit material, or graphic violence or gore."
  - **Scope.** The framework is defined as APIs that "determine on-device if images and videos that users send and receive in Your Application contain nudity...". It covers images your own app handles. It is not a system-wide scanner.
  - **Applying this to Still.** Do not send SCA verdicts to the self-hosted checkpoint, to Prometheus metrics, or to any log. This applies even when the server is the user's own. Keep SCA results on the device. Do not use SCA output as training labels or telemetry.
  - **Entitlement.** Secondary sources say the app needs the SCA entitlement for positives to work. The exact key is unverified. Apple's [framework page](https://developer.apple.com/documentation/sensitivecontentanalysis) says it is meant for checking content before display.
- **Own CoreML model.** Verdicts from a separate model of our own are not SCA verdicts, so 3.3.3(N) does not apply to them. App Review 5.1.1 and 5.1.2 and the Privacy Nutrition Label still do. Keep results on the device.
- **CoreML conversion of third-party weights.**
  - Apache-2.0 permits it (§4: licence copy, mark changes, keep notices).
  - [coremltools](https://github.com/apple/coremltools) is BSD-3-Clause per the GitHub API, and no restriction on converted output was found.
  - Review Guideline 2.5.2 says apps may not "download, install, or execute code which introduces or changes features or functionality". Weights are data, but to be safe bundle the model in the app and do not fetch weights after review. Whether remote-fetched weights would be treated as code is unverified.
- **App Review 5.4 (VPN)** requires NEVPNManager, enrolment as an organisation, and no sale or disclosure of data. It names "parental control, content blocking, and security apps" as permitted providers. **5.5 (MDM)** requires an Apple-granted capability and says apps offering configuration profiles "must also adhere to these requirements". Neither is met by an app that merely calls itself a filter.
- **DPLA 3.3.5(A)** says Configuration Profiles "cannot be delivered to consumers other than for the purposes of configuration of Wi-Fi, APN, VPN, or MDM settings". **The self-hosted checkpoint's CA-trust `.mobileconfig` must not be shipped or generated by the App Store app.** Keep it in the separate self-hosted path (the repo's `e36d814` commit separates those paths).
- **DPLA 3.3.3(G) (Network Extension)** needs an Apple entitlement, clear disclosure of how network data is used, and no use beyond providing networking.
- **DPLA 3.3.3(P) (Family Controls)** must have a primary purpose of parental controls or individual device management. It "may not be used for other purposes, such as ad blocking, in organizational settings, or for managing the device of another adult individual".

## 7. Secrets hygiene

Scan scope: all 87 commits on all refs (`git log --all -G<pattern> --name-only`, plus names of every file ever added), 15 dangling blobs, and the current trees. Only paths and commits are reported.

| Pattern | Result |
|---|---|
| `BEGIN ... PRIVATE KEY` (RSA, EC, OpenSSH, PGP, encrypted) | **no hits** in any commit, dangling blob or current tree |
| Base64 PKCS#8 prefixes | no hits |
| Token formats: GitHub (`ghp_`, `github_pat_`), `sk-`, `sk-ant-`, AWS (`AKIA`), Slack, Hugging Face (`hf_`), Tailscale (`tskey-`), Google (`AIza`) | no hits |
| Secret-like variable assigned a literal 12+ character value | 1 hit, `3ebc1b7` `Infra/monitoring/compose.yaml`. **False positive**: it references a Docker secret path (`/run/secrets/grafana_admin`), not a value. |
| `.mobileconfig` payloads | `abd88b3` `Server/MediaCheckpoint/scripts/stilladm.py` and `bb22120` `Server/MediaCheckpoint/scripts/make-mobileconfig.sh`. These generate a profile from the **public** CA certificate (DER of `x509`). No `pkcs12` or private key payload. No `.mobileconfig` file was ever committed. |
| Files ever added with key or env extensions (`.pem`, `.key`, `.p12`, `.p8`, `.crt`, `.cer`, `.env`, `.jks`, `.mobileprovision`) | none. Only `Vendor/ApplePIR/Sources/PrivacyPass/Token*.swift` and `.../TestVectors/PrivacyPassPublicTokens.json` match "token" by name. They are Apple example sources and public test vectors. |
| `.gitignore` coverage | root ignores `.env*`, `*.pem`, `*.key`, `*.p12`, `*.p8`, `*.mobileprovision`, `LocalSigning.xcconfig`, `progress.md`. `Server/MediaCheckpoint/.gitignore` ignores `state/` (CA key) and `.env`. |

**Verdict: no committed private keys, CA keys, `.env` values, tokens or key-bearing profiles found.**

Limits: the pattern scan is not exhaustive for custom secret formats or secrets that were rewritten before the first commit. The CA private key lives under `state/ca/` on the PC and is gitignored. I did not look at that directory.

## 8. Non-secret items to decide before going public

These are identifiers, not credentials. Paths only (counts from this branch):

- **Tailnet hostname `*.ts.net` (personal tailnet and device name):** `Infra/monitoring/README.md`, `Infra/monitoring/compose.yaml`, `Native/URLData/url-prefilter.json`, `Sources/StillCore/DNSProbe.swift`, `Tests/StillCoreTests/DNSProbeTests.swift`, `docs/MONITORING.md`. It reveals the tailnet name and a machine hostname. Replace it with a placeholder, and regenerate `url-prefilter.json`.
- **Personal-name bundle ID `dev.openbrick.*`:** `Native/Adapters/README.md`, `Native/Adapters/Tests/ArtifactValidationTests.swift`, `Native/Signing/LocalSigning.xcconfig.example`, `Native/Signing/Protection.xcconfig`, `Native/Still.xcodeproj/project.pbxproj`, `Native/URLData/url-prefilter.json`, `Sources/StillApp/NativeProtection.swift`, `Sources/StillApp/PhysicalKey.swift`, `Sources/StillCLI/main.swift`, `Sources/StillCore/URLDataset.swift`. It is the real App ID, so a public repo ties it to a named person.
- **Apple Team ID `DEVELOPMENT_TEAM`:** `Native/Signing/Protection.xcconfig`, `Native/Signing/LocalSigning.xcconfig.example`. A Team ID is embedded in every signed app and is not secret, but it is identifying.
- **Named third party ("the maintainer") in eval and product docs** on `origin/main`, for example `Server/MediaCheckpoint/docs/classifier-evaluation.md`: the user's own device protection and threshold choices are described by name. Replace with a role.
- **`screenshots/` (22 MB, 86 image files):** `docs/PRIVACY.md` says they show only the app UI and synthetic data. I did not review the images.

## 9. Actions

1. **Fix `LICENSE`.** Change "Sources/StillCore/Resources" to `CategoryData`, and list Apple sample, Apache-2.0 and Open Images credits.
2. **Add a root `NOTICE` / acknowledgements screen.** Cover the attribution checklist in section 5. Reproduce the Apple sample notice, since each file only points to a `LICENSE.txt` that is not next to it.
3. **Add the Apache-2.0 text and model cards to any image or app that carries converted weights.** Record the pins plus a "modified" statement.
4. **Decide on Falconsai and AdamCodd provenance.** Accept and document the risk, or build the student from Open Images only and rely on SCA where available.
5. **Keep archive and research sets out entirely** unless their terms are verified as commercial-permitted. Never train a head or student on non-commercial data. Any such head is blocked from the App Store build.
6. **Do not send SCA verdicts anywhere.** Not to the checkpoint, metrics or logs. Keep any custom model's verdicts on-device as well.
7. **Keep the `.mobileconfig`/CA path out of the App Store target.**
8. **Pin the monitoring images.** `:latest` for Grafana, Prometheus and the AdGuard exporter; check their licences.
9. **Archive `manifest-train.csv`** (hash and row count) so the head training set is reproducible and the attribution is auditable.
10. **Scrub section 8 items before the repo becomes public.** Do not publish prebuilt GPU images.

## 10. Verified, assumed and unverified

- **Verified in this session:** file contents on this branch and `origin/main`; pins in the Dockerfiles; the Hugging Face API metadata and cards quoted above; ShadowWhisperer SHA, licence and hashes; DPLA and App Review text; the history scans.
- **Assumed:** that the docs' account of the heads' training data is accurate (I could not read `manifest-train.csv`), and that `blocked-placeholder.png` is original.
- **Unverified:**
  - ImageNet terms of access (host unreachable).
  - Redistribution terms of the NVIDIA CUDA libraries.
  - The exact SCA entitlement key.
  - The DPLA revision date.
  - Whether remote-fetched weights would count as "code" under 2.5.2.
  - Licences of the third-party Docker images.
  - Any image content in `screenshots/`.
  - The legal position on training on CC BY images and on the unnamed Falconsai and AdamCodd data.
