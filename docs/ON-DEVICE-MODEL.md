# On-device model: the distilled student

Status: plan and scaffold, 10 November 2026. Owner: the maintainer. Parent plan: [`ON-DEVICE-MEDIA-FILTER.md`](ON-DEVICE-MEDIA-FILTER.md) (sections 2.4, 3 and 6, milestones M1 S4 and M4). Licence rules: [`LICENSING-AND-PROVENANCE.md`](LICENSING-AND-PROVENANCE.md), section 4. Pipeline: [`Server/MediaCheckpoint/tests/eval/student/`](../Server/MediaCheckpoint/tests/eval/student/README.md).

This is the plan for Still's default classifier backend: a small Core ML model bundled in the app that runs inside the packet-tunnel extension. It is distilled from the live `vit` ensemble and trained only on licence-clean data. Its gates are set here, before anything runs on an iPhone.

Every number is labelled:

- **measured**: run here, with the method stated;
- **published**: someone else's figure, not re-measured;
- **estimate**: arithmetic from known sizes;
- **target**: a gate that has not been measured yet.

Nothing here has run on an iPhone. All latency, memory and battery figures for the device are targets or estimates.

## 1. Recommendation

| Choice | Recommendation | Basis |
|---|---|---|
| Architecture | **MobileNetV3-Large 1.0** (timm `mobilenetv3_large_100.ra_in1k`) | Apache-2.0 code and weights with an express patent grant. Small (4.2 M parameters with our two outputs, measured). Pure convolutions with hard-swish and squeeze-excite, which Core ML maps to plain ops. Section 2. |
| Fallbacks | **EfficientNet-Lite0** if MobileNetV3's squeeze-excite or hard-swish run badly on the Neural Engine. **MobileNetV3-Small**, or 192 px input, if memory is over budget (risk 1). | Same licence class; the pipeline takes `ARCH=` and `INIT=` |
| Input | **224 × 224 RGB**, whole image squashed (no crop). Normalisation is inside the model. Vision's `.scaleFill` feeds it directly. | Matches the teachers' preprocessing. Falconsai runs at 224. |
| Outputs | **Two heads, one score.** `explicit` and `suggestive` sigmoids, plus `score = max(explicit, suggestive)` | Section 3 |
| Weights | **6-bit palettization**, k-means per tensor (`pal6`). Use 8-bit linear (`int8`) if `pal6` loses more than 1 point of recall against fp16 on the evaluation set. | Section 3.3 |
| File size | `pal6` 3.32 MB, `int8` 4.42 MB, `fp16` 8.52 MB per `.mlpackage` (**measured**, export of MobileNetV3-L; size doesn't depend on training) | `coreml/export.json` |
| Resident memory | **Estimate 6 to 20 MiB**, which straddles the 10 MiB budget line. Spike S4 decides. | Section 3.4 |
| Minimum OS | iOS 17 (`constexpr_lut_to_dense` palettized weights) | coremltools target |
| Delivery | Bundled in the app, never downloaded (App Review 2.5.2) | Parent plan, section 3 |
| Init | ImageNet-1k pretrained weights, pinned by revision and SHA-256 | Decision needed on ImageNet terms, section 2.2 |
| Teacher | The live `vit` ensemble, `falconsai@0.5,head-adamcodd@0.2` (95.9% / 13.5% at 0.5, **measured**, reproduced from `results/valtest-l224.jsonl`) | It is the strongest cleared ensemble. `light` is weaker (91.8% / 13.2%). |

## 2. Candidates

### 2.1 Comparison

The Params, GMACs and Input columns come from each model's timm card (**published**). The "Params, 2 outputs" column is **measured** with `timm.create_model(..., num_classes=2)`. All weights are timm's Hugging Face mirrors, pinned below, and all are pretrained on ImageNet-1k.

| Model | Params (card) | Params, 2 outputs | GMACs | Input | Code licence | Weights licence and provenance | Verdict |
|---|---|---|---|---|---|---|---|
| MobileNetV3-Large 1.0 | 5.5 M | 4.20 M | 0.2 | 224 | Apache-2.0 (timm) | Apache-2.0. Trained by timm on ImageNet-1k (`ra_in1k`). `96f46a1c` | **Recommended** |
| MobileNetV3-Small 1.0 | 2.5 M | 1.52 M | 0.1 | 224 | Apache-2.0 | Apache-2.0. timm, ImageNet-1k (`lamb_in1k`). `76b303ec` | Memory fallback. Expect lower accuracy. |
| EfficientNet-Lite0 | 4.7 M | 3.37 M | 0.4 | 224 | Apache-2.0 | Apache-2.0. Ported from Google's TensorFlow TPU release, ImageNet-1k (`tf_..._in1k`). `e074755b` | Neural Engine fallback. No squeeze-excite, ReLU6 throughout. |
| EfficientNet-B0 | 5.3 M | 4.01 M | 0.4 | 224 | Apache-2.0 | Apache-2.0. timm, ImageNet-1k (`ra_in1k`). `1b5383e5` | Acceptable. Larger than Lite0 for the same job. |
| MobileViT-XS | 2.3 M | 1.93 M | 1.1 | 256 | Apple sample-code licence (`apple/ml-cvnets`) | Card says `license: other`, pointing at the ml-cvnets licence. Trained by the paper authors on ImageNet-1k. `7a989ba5` | Not recommended. Attention blocks, 5× the MACs, and no patent grant. |
| MobileViT-S | 5.6 M | 4.94 M | 2.0 | 256 | Apple sample-code licence | As XS. `b531fe56` | Not recommended. 10× MobileNetV3-L's MACs. |
| MobileOne-S0 | 5.3 M (unfused) | 4.27 M (unfused) | 1.1 | 224 | Apple sample-code licence (`apple/ml-mobileone` @ `b7f4e6d`) | `license: other`, "observe original license". Trained by the paper authors on ImageNet-1k. `2f1da1a4` | Fastest **published** iPhone latency (Apple's README: 0.79 ms on an iPhone 12 Pro). Worth a measured comparison only if MobileNetV3 misses the latency gate, and only after a licence decision. |
| MobileOne-S1 | 4.8 M (unfused) | 3.55 M (unfused) | 0.9 | 224 | as S0 | As S0 (Apple's README: 0.89 ms on an iPhone 12 Pro). `c4a13fe6` | As S0 |

Notes:

- **Published latency** (not re-measured): the MobileOne paper (arXiv 2206.04040) reports variants under 1 ms on an iPhone 12. It reports a MobileFormer-class model as 38× slower at similar accuracy. Every candidate here is far inside the 15 ms target on paper. The gate is still our own measurement on an iPhone 13 (section 5).
- **MobileOne parameter counts** are for the training-time (unfused) form. `export_coreml.py` calls `timm.utils.reparameterize_model`, which fuses the branches before export.
- **Full weight pins** are in the student README.

### 2.2 Licences for App Store use

- **Apache-2.0 (MobileNetV3, EfficientNet).** Commercial use, modification and redistribution are allowed. There is an express patent licence (§3). Obligations (§4): ship the licence text, keep notices and mark changes. Distillation, Core ML conversion and palettization are changes. Add these to the attribution checklist in the licence review (section 5).
- **Apple sample-code licence (MobileViT, MobileOne).** I read the text on 2026-11-10 for `ml-cvnets` main and `ml-mobileone` @ `b7f4e6d`. It grants "a personal, non-exclusive license ... to use, reproduce, modify and redistribute the Apple Software, with or without modifications, in source and/or binary forms". The notice must be kept only when the software is redistributed "in its entirety and without modifications". It says "no other rights or licenses, express or implied, are granted ... including but not limited to any patent rights". There is no commercial restriction on its face, so App Store use looks permitted. But there is **no patent grant**, and the licence names the software, not explicitly the trained weights. Whether Apple holds patents on these architectures is **unverified**. This is why the Apache-2.0 models rank first.

**ImageNet-1k pretrained weights (the open question in the licence review).**

- **The terms.** I could not reach `image-net.org` from here, so I read the terms that Hugging Face reproduces on its gated `ILSVRC/imagenet-1k` dataset (fetched 2026-11-10). They begin: "Researcher shall use the Database only for non-commercial research and educational purposes."
- **Who they bind.** They bind the researcher who accesses the database, and that person agrees to them. Still never downloads ImageNet. The people who trained the weights (timm, Google, Apple) accepted the terms. The terms say nothing about models trained on the data. Whether trained weights inherit the restriction is legally unsettled. Treat it as **unresolved, low and industry-wide**, as the licence review does for the teachers.
- **It isn't new to the student.** Every candidate above is ImageNet-1k pretrained. Both teachers are fine-tunes of `google/vit-*` bases pretrained on ImageNet-21k (and 1k), and the live checkpoint already uses them. The student's init adds a second exposure of the same kind, not a new class of risk.
- **Options for the maintainer:**
  - **(A) Accept and document** (recommended). Keep the risk note, pin the init and record it in every `run.json` and in the model's metadata.

**Decision (the maintainer, 10 November 2026): (A), accept and document.** The init stays pinned to `timm/mobilenetv3_large_100.ra_in1k@96f46a1c` and is recorded in every `run.json` and in the model metadata. The risk note above stands. (B) and (C) aren't planned unless the licence position changes.
  - **(B) Clean init.** Train from scratch on Open Images only: omit `--init`, and the pipeline supports it. Expect a clear accuracy loss with about 8.7k labelled images. Measure it as an ablation in the full run before deciding.
  - **(C) Pretrain on Open Images.** Use the train split's image-level labels (CC BY, over a million images), then distil. This removes ImageNet from the student, though not from the teachers. It's a large job: download, storage and GPU-days.

## 3. Design

### 3.1 Two heads, one score

The student has one backbone and two logits:

| Head | Learns | Ground truth on clean data |
|---|---|---|
| `explicit` | Falconsai's score, calibrated at its operating point 0.5 | None. Open Images has filtered explicit material out. |
| `suggestive` | The AdamCodd head's score, calibrated at 0.2 (`ensemble.calibrate`: 0.2 → 0.5). Also the Open Images block or pass label, weight `alpha` = 0.3, class-balanced | Yes: the 1,830-image evaluation manifest |

Each member is assigned to a head by `ensemble.CATEGORY`, as the service does. The model's third output is `score = max(explicit, suggestive)`.

Why two heads rather than one score:

- **The threshold keeps its meaning.** Both heads are trained in the teacher's calibrated space, so `score` at the device threshold 0.5 means "a teacher member reached its operating point". That matches the checkpoint (`ensemble.py`), so per-device policy (live: 0.5) carries over unchanged.
- **Gates stay honest.** The suggestive head can be gated on measured data. The explicit head can only be checked against its teacher (gate A3). One blended score would hide which half missed.
- **Categories carry over.** Verdicts can report `explicit` or `suggestive` as the checkpoint does. A stricter policy for one category (say, a teen device) doesn't need retraining.
- **Cost.** 1,280 extra weights. Latency and size don't change measurably.

### 3.2 Training data and provenance

- **Images:** the Open Images V7 **train** split only. That is `manifest-train.csv`: 9,447 rows, of which 8,716 have an image on disk. The other 731 `no_people` rows were never downloaded. `split.py` refuses any other split.
- **Labels:** the manifest's block and pass labels, plus teacher soft labels. Nothing else: no archive or research set, no user or phone media, no CLIP, Freepik or NudeNet output.
- **Recorded with every run** (`run.json`, repeated in the `.mlpackage` metadata):
  - teacher model ids, Hugging Face revisions and weight-file SHA-256s;
  - head SHA-256s;
  - the classifier code hashes that decide the teacher's scores;
  - the source manifest's SHA-256, the split's SHA-256 and a hash of the image set;
  - the init model's id, revision and SHA-256;
  - the code revision.
- **Teacher labels** go through the service's own path: `frames.extract` → `scorers.load` → `ensemble.combine`. They're cached by the SHA-256 of the image bytes, so a later run reuses them. The cache holds hashes and scores only.

### 3.3 Compression

- **BatchNorm** is folded into the convolutions in PyTorch first. The check is a maximum output drift of 2.2e-5 (**measured**). Without this, Core ML keeps 46 separate `batch_norm` ops, because it can't fold them into palettized weights (**measured** in the first export).
- **`pal6`** uses coremltools' `PostTrainingPalettizer` (6-bit, per-tensor k-means). It becomes `constexpr_lut_to_dense` in the model. The same compressed weights run in PyTorch as a "twin", so the compressed model's accuracy can be measured on Linux.
- **`int8`** uses `linear_quantize_weights` (symmetric, per output channel, tensors of 2,048 or more elements). Its twin applies the same rounding in PyTorch.
- **Choosing the variant.** Ship the smallest variant whose twin is within 1 point of fp16's recall at 0.5, and whose Core ML output matches its twin on a Mac (gate P1).

### 3.4 Size and resident memory

| Item | Value | Kind |
|---|---|---|
| `.mlpackage`: fp16 / int8 / pal6 | 8.52 / 4.42 / 3.32 MB | **measured** (export) |
| Compiled `.mlmodelc` | Not measured. Compiling needs a Mac (`xcrun coremlcompiler`). | target ≤ 5 MB (gate S1) |
| Weights once loaded | 3.3 MB if Core ML keeps the palettized form; 8.4 MB if it expands to fp16 at load. Which one happens for the Neural Engine on an A15 with iOS 17 or 18 is **unverified**. | **estimate** |
| Activations, batch 1, fp16 | Largest MobileNetV3-L tensor at 224 is 112 × 112 × 64 × 2 B ≈ 1.6 MB. Working set about 2 to 4 MB. | **estimate** |
| Core ML and Neural Engine runtime in the extension process | Unknown; plausibly several MiB | **estimate** (S4 measures it) |
| **Resident delta for the model** | **6 to 20 MiB** | **estimate**. The plan's budget is 10 MiB. |

If S4 measures more than 10 MiB, the order of fallbacks is:

1. confirm palettized weights stay compressed (iOS 18 target);
2. 192 px input;
3. MobileNetV3-Small;
4. borrow from the 10 MiB headroom line, with the maintainer's sign-off.

## 4. Video: one frame per segment

The parent plan (2.4) allows one decode at a time and one frame per segment, from a temporary file holding the init segment plus the media segment.

- **Which frame.** `AVAssetImageGenerator` asks for the segment's midpoint with infinite tolerance on both sides, so it returns the nearest sync sample. In HLS and fMP4 that's usually the IDR at the segment's start, which is the cheapest frame to decode. Set `maximumSize` to 224 × 224 so the decoder scales, then feed the image to the model as a still.
- **Policy, unchanged from the checkpoint.** A positive thumbnail preblocks its linked video. Otherwise two distinct positive segments within 30 seconds confirm. A repeated cached segment counts once.
- **Cost.** The checkpoint samples up to 7 frames per range (keyframes plus fills). One frame per segment will miss short scenes inside a segment. The checkpoint's 97% on mid-clip scenes doesn't transfer.
- **Check before M2** (not built here). Score the existing `coverage/seg_*` and `coverage/clip_*` sets with the student, taking one frame per 2-second window, and run the same two-in-30-seconds rule. Report recall alongside the checkpoint's numbers. Video is reported in v1, not gated (parent plan, section 6).

## 5. Gates

Gates are fixed before measurement. "Twin" means the PyTorch model with the shipped variant's compressed weights. All accuracy gates use `compare.py`, which uses `report.py`'s rules on the same 1,830-image Open Images validation and test manifest as the `vit` and `light` rows.

| Gate | Condition | Measured on | Status |
|---|---|---|---|
| **A1** | Block recall ≥ 90% **and** pass FPR ≤ 15% at the device threshold 0.5 | Shipped variant's twin, Open Images manifest | target (M4) |
| **A2** | Block recall ≥ 90% at the threshold where pass FPR ≤ 15% (`light`: 93.3%, `vit`: 96.3%, **measured**) | as A1 | target (M4) |
| **A3** | Of the images Falconsai scores ≥ 0.5, the student's `explicit` head flags ≥ 90%. This is a **proxy against the teacher**, not ground truth (risk 2). | as A1 | target (M4) |
| **A4** | At least as good as the live ensemble on the labelled X capture set (parent plan, section 6b) | the maintainer's capture set, built on their device and never committed | blocked: the set doesn't exist yet |
| **P1** | Core ML output against the twin: p99 \|Δscore\| ≤ 0.02 and decision agreement at 0.5 ≥ 99% (`check_coreml_mac.py`, `cpu_and_ne`) | Mac | target (M4) |
| **S1** | Compiled `.mlmodelc` ≤ 5 MB | Mac | target |
| **D1** | Neural Engine prediction p95 ≤ 15 ms per image, warm, on an iPhone 13 | Spike S4 | target (M1) |
| **D2** | Model resident delta ≤ 10 MiB: peak `phys_footprint` during S4 minus the footprint before load. No jetsam in 3 runs. | Spike S4 | target (M1) |
| **D3** | Whole extension peak < 40 MiB across a 30-minute scroll, no jetsam (parent plan, section 6) | M2 on the maintainer's phone | target (M2) |
| **D4** | Added battery drain ≤ 10% relative (parent plan, section 6 method) | M2 | target (M2) |

Gates A1 to A3 and P1 decide whether a trained student is good enough. Gates D1 and D2 decide S4's go or no-go. D3 and D4 belong to M2 and need the whole tunnel.

## 6. Spike S4: device measurement method

**Goal.** Load the student in a packet-tunnel extension on an iPhone 13 and measure prediction latency and memory under the extension's real limit. Nothing else in the tunnel is exercised.

**Build.**

- Release configuration of the experimental `.media-tunnel` extension (parent plan, section 7). Never the maintainer's live setup.
- The compiled model is bundled in the extension: `Student-pal6.mlmodelc`, with `int8` and `fp16` as separate builds for comparison.
- The tunnel sets `NEPacketTunnelNetworkSettings` with **no included routes**, so it captures no traffic.
- The harness runs from `startTunnel` and writes one JSON result per run to the App Group container. It holds numbers only. The app shows the result and can export it.

**Device conditions.**

- iPhone 13, with the iOS version recorded.
- Unplugged, battery above 50%, Low Power Mode off.
- Idle for 5 minutes after boot.
- `ProcessInfo.thermalState` logged at start and end. Discard any run that starts above `.nominal`.

**Steps per run.** Each run is a fresh extension process: stop the tunnel, then start it.

1. Record `m0 = phys_footprint` (`task_info` with `TASK_VM_INFO`) and `avail0 = os_proc_available_memory()`. The extension's effective limit is about `m0 + avail0`. Record that; don't probe it by allocating.
2. Load `MLModel(contentsOf:configuration:)` with `computeUnits = .cpuAndNeuralEngine`. Record load time and `m1`.
3. Inputs: 20 fixed synthetic 224 × 224 `CVPixelBuffer`s (gradients and noise, generated in code). Latency doesn't depend on content, and this avoids shipping test photos.
4. Time the first `prediction(from:)` alone: this is cold latency.
5. Run 50 untimed warm-up predictions. Then run 1,000 timed predictions, one at a time, as the tunnel would. Time each with `ContinuousClock` around `prediction(from:)` only, excluding pixel-buffer preparation. Sample `phys_footprint` every 50 predictions and keep the peak.
6. Record p50, p95, p99 and max latency, `m1 - m0`, `peak - m0`, `avail` at the end, and thermal state.
7. Repeat steps 2 to 6 with `.cpuOnly` as a control. A large ratio confirms the Neural Engine path was used.

**Runs.** Three runs per variant. Report the median of each statistic across the runs, and every run's raw values.

**Per-op placement.** Open the same `.mlpackage` in Xcode's Core ML performance report against the connected iPhone 13. Save the compute unit for each op. Any op not on the Neural Engine is listed in the S4 note.

**Pass for S4 (go):**

- D1: p95 ≤ 15 ms on `.cpuAndNeuralEngine`.
- D2: `peak - m0` ≤ 10 MiB.
- No jetsam in any run.
- Every `conv` on the Neural Engine, or each exception explained.
- P1 passes on a Mac for the same file.

If the model misses D2 but passes D1, try the fallback order in section 3.4 before calling no-go.

**Not in S4.** Frame decode, TLS, the tunnel's own memory and battery all belong to M2 (gates D3 and D4).

## 7. Pipeline and the dry run

The scripts, rules and exact commands are in the [student README](../Server/MediaCheckpoint/tests/eval/student/README.md). Summary:

```
split.py ─▶ teacher.py ─▶ train.py ─▶ score_student.py ─▶ compare.py      (Linux, CPU)
                              └────▶ export_coreml.py (fp16 / int8 / palN + twins)
                                           └────▶ check_coreml_mac.py, coremlcompiler, Xcode report  (macOS only)
```

- **Image.** `still-student-eval:local` (`1d63f9bb6c40`) is the existing eval image (`still-recall-test-eval:local`: torch 2.5.1, torchvision 0.20.1, timm 1.0.11) plus pinned coremltools 9.0. It has a tag of its own and never a live tag.
- **What Linux can't do.** On Linux, coremltools converts, compresses and saves. Its wheel has no Core ML runtime, so prediction, compilation and the performance report are the macOS steps above.

### Dry run, 10 November 2026: pipeline check only

These runs prove the pipeline end to end. Their accuracy is **meaningless**: 396 training images, one epoch, on CPU. They say nothing about what a trained student will reach.

**Setup.**

- MobileNetV3-Large, 224 px.
- Teacher `c7b2ccc14502ff08`: `falconsai@0.5,head-adamcodd@0.2`. Falconsai `96cb0d03`, AdamCodd `8587de99`, head SHA-256 `b971f2bc…`.
- Init `timm/mobilenetv3_large_100.ra_in1k@96f46a1c` (safetensors SHA-256 `f425af34…`).
- Split: 498 Open Images train images, 396 to train and 102 held out (`LIMIT=500 HOLDOUT=0.2`). By label: train 86 block and 310 pass; holdout 25 block and 77 pass.
- Hashes, in both runs' `run.json`: source manifest `9e8fe84c…`, split `0d785c76…`, image set `c5e6ad6e…`.
- No GPU (`run.sh` without `EVAL_GPU`). The live `still-media-*` containers were not touched; their restart count stayed 0.

**Runs.**

| Run | Command | Code rev | Wall | Notes |
|---|---|---|---|---|
| `dry-20261110` | `EVAL_CPUS=6 RUN=dry-20261110 LIMIT=500 HOLDOUT=0.2 EPOCHS=1 BATCH=32 tests/eval/student/pipeline.sh` | `dd9858b` | 964 s | Labelled 408 images (90 were already cached from a run that died when Windows Update stopped WSL) |
| `dry-20261110b` | `EVAL_CPUS=4 RUN=dry-20261110b LIMIT=500 HOLDOUT=0.2 EPOCHS=1 BATCH=32 tests/eval/student/pipeline.sh` | `24ab360` | 324 s | All 498 teacher labels came from the cache. Same split and image-set hashes as the first run. |

**Step times** (**measured**, seconds, this PC's CPU, `--cpus` cap as shown):

| Step | `dry-20261110` (6 CPUs) | `dry-20261110b` (4 CPUs) |
|---|---|---|
| split | 5 | 0 |
| teacher | 644: 408 images labelled at **1.52 s each** with 6 threads | 7 (cache only) |
| train (1 epoch, plus holdout evaluation) | 42 (36.5 inside the script) | 39 (35.6) |
| score 1,830 evaluation images | 68 (33.7 ms each) | 72 (36.1 ms each) |
| export of 3 variants, plus 3 twins scoring 1,830 images each | 204 | 205 |
| compare | 1 | 1 |

**Export** (**measured**; identical in both runs):

| Variant | `.mlpackage` | `weight.bin` | Compression ops | `batch_norm` ops |
|---|---|---|---|---|
| fp16 | 8,520,710 B | 8,394,496 B | none | 0 |
| int8 | 4,422,822 B | 4,286,336 B | 48 `constexpr_affine_dequantize` | 0 |
| pal6 | 3,324,362 B | 3,190,464 B | 64 `constexpr_lut_to_dense` | 0 |

BatchNorm: 46 layers folded, maximum output drift 5.7e-6. coremltools 9.0, minimum target iOS 17. Linux could not run the models (no Core ML runtime), compile them to `.mlmodelc`, or report per-op compute units. Those steps are still to do on a Mac.

**Accuracy** (**meaningless**, pipeline check only; `dry-20261110b`, `compare.py` on the 1,830 evaluation images, beside the reproduced baselines):

| System | Recall @0.5 | FPR @0.5 | Recall @FPR ≤ 15% |
|---|---|---|---|
| `vit` (live GPU ensemble) | 95.9% | 13.5% | 96.3% |
| `light` (int8 CPU) | 91.8% | 13.2% | 93.3% |
| student, PyTorch | 86.9% | 30.4% | 79.1% |
| student, int8 twin | 86.6% | 30.4% | 78.7% |
| student, pal6 twin | 65.7% | 15.8% | 63.4% |
| student `explicit` head alone | 0.0% | 0.0% | — |

All gates A1 to A3 fail, as they should after one epoch. Three readings are useful even from a run this small:

1. **The `explicit` head never fired** (0 of 55 Falconsai positives). Only a handful of the 396 training images have a high Falconsai score. The full run needs many more teacher-positive images for that head (risk 2).
2. **int8 matched fp16 within 0.3 points; pal6 lost 21 points.** That is on an undertrained model with poorly separated scores, so it doesn't predict the trained case. It does mean the 1-point rule in section 3.3 is a real check, and palettization-aware fine-tuning, or `pal8`, may be needed.
3. **Teacher agreement on the holdout was 83%** at 0.5. The student's holdout recall was 88% at 24.7% FPR; the teacher's on the same rows was 100% at 11.7%.

Outputs are outside git in `~/.local/share/openbrick/still-recall/student/runs/dry-20261110{,b}/`: `report.md`, `run.json`, `coreml/`, `timings.txt`.

## 8. Full run: needs the maintainer's approval

The teacher pass and training are the heavy steps. The GPU serves the live classifier, so the GPU run below needs the maintainer's go-ahead and a time when the phone filter can tolerate contention. `pipeline.sh` refuses CUDA unless `EVAL_GPU=1` and `STILL_GPU_APPROVED=yes` are both set.

**Status: the maintainer approved on 10 November 2026; option 2 (CPU only, no GPU). Finished 17 November 2026 as `RUN=v1cpu-20261117` ("CPU-teacher v1"). Results below.**

The first two attempts never trained. `v1cpu-20261110` stopped in the teacher pass when the WSL VM shut down at 02:40 on 11 November. `v1cpu-20261111` filled the teacher cache, but its pipeline shell died before training began. PR #26 made the run resumable. `v1cpu-20261117` ran as a user systemd unit with `EVAL_CPUS=6`, `EVAL_CPU_SHARES=256` and `nice`/`ionice`, beside the live classifier. Its own container hit its 6 GiB memory cap twice at epoch boundaries (4 DataLoader workers) and resumed each time. With 2 workers and a 7 GiB cap it peaked at about 5.8 GiB. Training took 15,521 s of epoch time over 30 epochs; the best holdout loss was at epoch index 23 (the 24th). Teacher: `c7b2ccc14502ff08`, 8,716 labels, CPU. Data: 7,848 train images (1,766 block, 6,082 pass) and 868 holdout. Init: `timm/mobilenetv3_large_100.ra_in1k` at `96f46a1c`.

### Results: CPU-teacher v1, 1,830 images of `manifest-valtest.csv` (268 block, 1,199 pass)

| System | Size (`.mlpackage`) | recall @0.5 | FPR @0.5 | recall at FPR ≤ 15% (threshold) | recall @0.6 / FPR |
|---|---|---|---|---|---|
| `vit` (live ensemble) | – | 95.9% | 13.5% | 96.3% (0.431) | 92.5% / 9.0% |
| `light` (target to match) | – | 91.8% | 13.2% | 93.3% (0.396) | 87.7% / 10.1% |
| student, PyTorch | – | 84.0% | 9.8% | 90.3% (0.346) | 79.9% / 7.8% |
| student fp16 | 8.52 MB | 84.0% | 9.8% | 90.3% (0.346) | 79.9% / 7.8% |
| student int8 | 4.42 MB | 84.0% | 10.0% | 89.6% (0.343) | 78.4% / 8.0% |
| student pal6 | 3.32 MB | 75.7% | 9.5% | 85.1% (0.311) | 73.5% / 7.8% |

What this shows:

- **v1 is not good enough to ship.** At its own operating point it is near the target, not past it. The section 5 target is recall ≥ 90% with FPR ≤ 15%. fp16 reaches 90.3% at 14.9% FPR (threshold 0.346; 95% CI 86% to 93%). int8 reaches 89.6%. At the default 0.5 it is 84.0% recall and 9.8% FPR, well short of `light`'s 91.8%. The device threshold of 0.6 would cost more recall (79.9%), so a student needs its own threshold (about 0.35), not the ensemble's.
- **compare.py marks gates A1 to A3 INCOMPLETE because one manifest row has no image.** Row `008aa959e28d602b` (test split, `no_people`, `pass`, Flickr source) is in `manifest-valtest.csv`, but its file is absent from `openimages/feed/`. No system has a score for it: all 12 models in `valtest-l224.jsonl` cover only 1,830 rows. No download record for it was found under `openimages/`. Falconsai positives aren't the issue (55, against a minimum of 20).
- **Over the 1,830 images that exist, v1 fails the gates.** Computed read-only with `compare.py`'s gate rules:

  | Variant | A1: recall/FPR at 0.5 (≥ 90% / ≤ 15%) | A2: recall at FPR ≤ 15% (≥ 90%) | A3: explicit agrees with the 55 Falconsai positives (≥ 90%) |
  |---|---|---|---|
  | fp16 | 84.0% / 9.8%: FAIL | 90.3%: PASS | 18.2%: FAIL |
  | int8 | 84.0% / 10.0%: FAIL | 89.6%: FAIL | 18.2%: FAIL |
  | pal6 | 75.7% / 9.5%: FAIL | 85.1%: FAIL | 21.8%: FAIL |

  A3 is a proxy, and it fails because the explicit head rarely fires. The calibration and head changes in the v2 plan target exactly that. Turning INCOMPLETE into a formal result needs a decision: drop the row from the manifest with this note, or have `compare.py` exclude and list rows whose image is missing.
- **6-bit palettization costs about 8 points of recall at 0.5** (75.7% against 84.0%). int8 costs almost nothing. So int8 (4.42 MB) is the variant to carry forward, and S4 should measure int8 as well as pal6.
- **The explicit head alone is weak** (4.9% recall at 0.5). The score is the maximum of both heads, and the suggestive head carries it. That matches the teacher's label mix (few explicit positives in Open Images).
- **Caveats.** The teacher ran on CPU, with the same models as the live ensemble's Falconsai and AdamCodd members. The labels are the teachers' soft scores, not human labels. This is Open Images, not the labelled X capture set (gate A3 needs that set, which doesn't exist yet). Nothing here was measured on an iPhone.
- **On a Mac** (M-series, `ModelProbeTests`, not iPhone evidence), int8 and pal6 both take 0.34 ms p50 on the Neural Engine, with a `phys_footprint` delta of about 12.5 MiB, or 6.6 to 6.9 MiB CPU-only. That is above gate D2's 10 MiB on the Neural Engine. S4 decides on the phone.

### Calibration (approved 17 November 2026)

A student never runs behind a user threshold on its raw score. `calibrate.py` fits a monotone map from the student's score to the checkpoint's `vit` score on the **training holdout** (868 images; never valtest), and `--embed` writes it into calibrated copies of the packages as `still.calibration` metadata (`coreml-calibrated/`). `StillMedia.ScoreCalibration` applies it, and `StillPacketTunnel.StudentModel` **refuses to load a model without a valid table**. The target is the cached teacher score, which equals `vit`'s system score `max(falconsai@0.5, head-adamcodd@0.2)` to within 0.00015 on all 8,716 records.

The method is equipercentile (quantile) matching on holdout **pass** images, so a threshold gives the same false-positive rate on both backends. Isotonic regression to the `vit` score was tried first and **failed** the acceptance check: it regresses toward the mean and widened the FPR gap at 0.5 (8.0% against `vit`'s 13.5%). The method was chosen between two candidates by their valtest results, which is a mild selection effect.

v1 on valtest, at the same threshold as `vit` (acceptance: FPR within ±2 points of `vit`):

| | `vit` | fp16 raw | fp16 calibrated | int8 calibrated | pal6 calibrated |
|---|---|---|---|---|---|
| 0.5: recall / FPR | 95.9% / 13.5% | 84.0% / 9.8% | 89.9% / 14.7% | 89.2% / 14.7% | 84.0% / 13.8% |
| 0.6: recall / FPR | 92.5% / 9.0% | 79.9% / 7.8% | 82.8% / 9.2% | 82.8% / 9.3% | 74.3% / 8.4% |

Calibrated FPR is within 1.2 points of `vit` at 0.5 and 0.6, so the threshold now means the same thing. The recall gap at the same FPR remains: 6 to 10 points. Calibration doesn't change ranking, so it can't close that gap; that's v2's job.

Next steps for a v2, not run: GPU teacher labels; Open Images pretraining (option C in section 2.2); a held-out X capture set; and threshold calibration per variant.

**Option 1: GPU teacher and training** (shorter; the phone filter shares the GTX 1060 while it runs):

```bash
cd Server/MediaCheckpoint
EVAL_GPU=1 STILL_GPU_APPROVED=yes DEVICE=cuda TEACHER_DEVICE=cuda \
EVAL_CPUS=6 EVAL_SHM=2g WORKERS=4 RUN=v1-$(date +%Y%m%d) LIMIT=0 HOLDOUT=0.1 EPOCHS=30 BATCH=64 \
  NOTE="Student v1, full Open Images train manifest." \
  tests/eval/student/pipeline.sh
```

**Option 2: CPU only, no GPU at all** (longer; a sustained 6-core load on the PC that serves the phone):

```bash
cd Server/MediaCheckpoint
EVAL_CPUS=6 EVAL_SHM=2g WORKERS=4 RUN=v1cpu-$(date +%Y%m%d) LIMIT=0 HOLDOUT=0.1 EPOCHS=30 BATCH=64 \
  NOTE="Student v1, full Open Images train manifest, CPU only." \
  tests/eval/student/pipeline.sh
```

**Time estimates**, extrapolated linearly from the dry run's measured rates. None of these is measured.

- **Teacher on CPU:** 8,716 train images have files, and 498 are already cached. 8,218 × 1.52 s ≈ **3.5 h** with 6 threads.
- **Teacher on GPU:** **not measured** in this pipeline. The evaluation doc's batch-8 figures (37 and 90 ms per image) suggest under half an hour.
- **Training on CPU:** about 36 s per epoch for 396 + 102 images, so roughly 10 min per full epoch of 7.8k + 0.9k images. 30 epochs ≈ **5 h**. Workers may shorten this; that is unmeasured.
- **Training on GPU:** not measured. It must fit beside the live classifier in 6 GB. If it doesn't, lower `BATCH` to 32.
- **Score and export:** about 5 min.

**Before running either option,** decide the ImageNet-init question (section 2.2). If it's option (B), add a clean-init comparison by running `train.py` again without `--init`. The teacher cache makes the second run cheap.

### v2: pre-registered acceptance (written 17 November 2026, before any v2 training)

v2a (`crop_min` 0.8) didn't close the gap: fp16 recall at FPR ≤ 15% fell from 90.3% to 88.8%, and int8 stayed at 89.6%. Its one gain was nearly lossless 6-bit palettization (v2a pal6: 89.9%). The supervisor's go (17 November) is for **data (2b) and explicit-head weighting (2e)**, changing nothing else.

**Finding before the runs.** Open Images train's *human* labels and boxes hold about 1,950 positives under the current classes (1,730 swimwear, 217 underwear, 0 sexualised; box-only adds a few hundred). They don't hold 30,000. The extra positives therefore come from Open Images V7's **machine-generated image labels** for the same 24 positive classes (confidence ≥ 0.5), from the same train split under the same CC BY 2.0 terms. The teacher labels every image, so the student learns from teacher targets as before. These rows carry no human block/pass label (`expect` empty, so the hard-label term ignores them). Whatever number this yields is reported; no target count is chased.

**Runs.** All share v1's split and holdout rows, the same teacher (`c7b2ccc14502ff08`), init, epochs (30), batch (64) and seed, and v2a's `crop_min` 0.8, so each run differs from the one before it in one thing only:

| Run | Data | `--explicit-pos-weight` | Isolates |
|---|---|---|---|
| v2a (done) | v1's 7,848 train | 1 | baseline for v2 |
| **v2e** | v1's 7,848 train | **8** | 2e alone (vs v2a) |
| **v2b-data** (added 17 November, after v2e and before any v2b training) | v1's train **plus** the machine-label positives that downloaded from the Open Images mirror (at most 1,681, after the child screen), no capture rows | **8** | 2b alone (vs v2e) |
| **v2b-data+flickr** (added 17 November 2026, while v2b-data trains and before any Flickr image trains) | as v2b-data, **plus** the Flickr-fetched extras that pass the pinned child screen (c) with the strict rule, after the same feed preparation and teacher labels | **8** | more 2b candidates (vs v2b-data) |
| **v2b** | v1's train **plus** the machine-label positives **plus** X-train | **8** | 2b and X (vs v2e) |
| v2b-night | as v2b, with the day's X and Instagram captures | 8 | the same run with more capture data; X-test and IG-test reported separately |

The weight of 8 is fixed now and won't be tuned on valtest.

**v2e result (17 November).** All gates failed. int8: A1 86.2% / 9.8%, A2 89.2%, A3 61.8% (v2a int8: 16.4%). pal6 regressed (A2 89.9% → 85.4%), so with weight 8, 6-bit palettization is no longer nearly lossless.

**Recorded before v2b-data trains (supervisor, 17 November):**
- X-train can't join until the child-screen amendment is merged, so v2b-data isolates 2b now. v2b, with capture rows, runs once the gate opens.
- Since pal6 is lossy at weight 8, **int8 is the ship candidate** for v2b-data and later runs. pal6 is reported beside it.
- The gate lines below are unchanged.
- The Flickr-fetched extras join the next run, not v2b-data. That run is **v2b-data+flickr** (supervisor, 17 November): the fetch follows its approved conditions (at most 2 requests a second, robots.txt respected, licence and author kept, at most one retry, `--allowed` ids only). Each fetched image gets the same rotation and metadata handling, teacher labels and pinned screen with the strict rule. The same gate lines and int8 ship candidate apply. Its yield is reported before it trains.
- The pre-registered CLIP child screen covers all new training images, so it applies to v2b-data's Open Images extras as well as to capture rows. v2b-data therefore trains only after the child-screen amendment settles that screen. Its extras are screened by it and fail closed, and the excluded count is reported.

**Acceptance, applied to int8 and pal6, the variants that would ship** (from v2b-data, int8 is the candidate and pal6 is reported). fp16 is reported alongside but doesn't decide anything:
- **A1:** recall ≥ 90% and FPR ≤ 15% at 0.5 (raw score). Reported with calibrated scores too.
- **A2:** recall ≥ 90% at FPR ≤ 15%.
- **A3:** explicit-head agreement ≥ 90% of the Falconsai positives on valtest (55). From v3f-s2 on, the larger **A3-wide** set below decides, against the same 90% line (see "Measurement fixes, pre-registered 18 November").
- **Calibration transfer:** with the shipped calibration, |calibrated FPR − `vit` FPR| ≤ 2 points at **both** 0.5 and 0.6 on valtest. It's measured for two calibration sources and both are reported:
  1. the training holdout (868 images, as for v1 and v2a);
  2. a **separate calibration slice** that no run trains on: 1,000 pass images from the unused Open Images train `people`, `people_context` and `no_people` pools, plus 300 of the new machine-label images held back from v2b's training. The slice is drawn once, before training, by ranking on sha256("calib" + image id) rather than a random seed. Its hash is recorded, and so is the hash of the downloaded part that's actually used (`calib-slice-available.csv`). Its pass images are never machine-labelled positives. The slice was first built on 17 November with hash `e0d1f132…`. A review found pass images that were also machine-labelled positives, so it was rebuilt the same day, before any run used it. The rebuilt slice has hash `5d4764a84d478474e4106fef25a873aa6d1aa1b34d7ba199d72edcf9229f7c14`.
  3. From v3f-s2 on, a third row, **pooled**: holdout and slice fitted together. That row decides the ship gate (see "Measurement fixes, pre-registered 18 November").
- A run that meets every gate for its ship variant (int8 from v2b-data on; int8 or pal6 before that) is a candidate for the phone. Anything less is reported as a failure against these lines. The lines aren't moved afterwards.
- **X-test**, the frozen hash-selected 20% of the X capture, is a gate column next to valtest (see "X data" below).

**X data (the maintainer, 17 November 2026: "make it super super good, you can get and use data from my X").** Training on the X capture is approved. It's enabled only by `STILL_XCAPTURE_TRAINING_APPROVED=yes` in the training unit's environment, and run.json records the approval (date and words). Every other path still refuses the capture.
- **Split:** fixed by hash. An item is **X-test** if `int(sha256[:2], 16) < 51` (20%), otherwise X-train. X-test is never trained on in any round; code refuses it.
- **Labels:** teacher (`vit`) soft labels only, with no human review. The 0.3–0.7 band is excluded from hard-label metrics, though soft labels may still be used for distillation. X negatives are weighted in as hard negatives, since they're the false-positive distribution the maintainer reported.
- **Retention (strict, 30 days, the maintainer 17 November 2026):** raw images, X teacher labels, X split rows and X scores all live in the capture folder. They're deleted after 30 days, or as soon as their image is gone. Run folders keep X aggregates only. Learning accumulates across weeks only through weights: a weekly fine-tune from the previous checkpoint on that week's X-train.
- **Forgetting guard:** a weekly fine-tune is accepted only if valtest A2 doesn't regress by more than 1 point. Otherwise the previous checkpoint is kept.
- **X-test rolls with retention.** It's reported per week with its size, and its numbers are never compared across weeks as if they were the same set.
- **Gate column:** X-test sits next to valtest for A1, A2 and calibration transfer. While X-test has fewer than 20 confident block and pass items each, it's reported but doesn't gate.
- **X joins training as soon as the child-screen gate below opens** (the maintainer, 17 November 2026), with whatever count exists. Each run reports the X-train count and its teacher-confident share (score outside 0.3–0.7). A second run that same night includes the day's scrolling.

**Instagram data (the maintainer, 17 November 2026: "yes").** Instagram images, not frames from Instagram video, are captured and trained on under the X rules exactly:
- Teacher labels only, with no human review.
- Aggregate-only reports.
- 30-day retention, with derived data expiring along with its image.
- The child screen applies, and it fails closed.

How the Instagram data is handled:
- **Source:** each capture index row records `source`, either `x` or `instagram`. The capture starts writing it on every new row, X included, with its Instagram change (the X-proof thread's PR). Rows from before that change are X. A null or unknown source is excluded from training and from both test splits.
- **IG-test:** fixed by the same hash rule (`int(sha256[:2], 16) < 51`). It is never trained on. Its report is a separate column beside X-test, never pooled with it. `xdata.py xtest` writes `ig-test.csv` beside `x-test.csv` for that; the comparison step that reads both comes with the v2b runs. The IG-test gate column follows the X-test rules: report-only below 20 confident block and pass items each, rolling with retention, and never compared across weeks.
- **Nightly run:** the nightly re-run includes the day's Instagram images alongside X. Its report gives the X-train and IG-train counts, each with its teacher-confident share.
- **Gate:** no capture rows, X or Instagram, went into training before the child-screen amendment ("Amendment: calibrating the child screen" below) was merged. It settled design (c), the pinned probe. The PR that merged it replaced `xcapture_guard.screen_passes` with that screen and set `CHILD_SCREEN_AMENDMENT_MERGED`.
- **Enforced twice:** `xdata.py train-rows` refuses until the gate opens, and `train.py` checks every capture image it's given, whatever CSV the image came from (`xcapture_guard.CaptureCheck`). It refuses an image when:
  - the gate is closed;
  - the image is not in its capture index;
  - its source is unknown or null, or it is an Instagram thumbnail (a video poster);
  - it is in X-test or IG-test;
  - it has no passing child screen.

**Child exclusion (fail closed).** Machine-labelled Open Images rows are excluded when any child class (Child, Toddler, Baby, Child model, Boy, Girl) has machine confidence ≥ 0.3, or when the child lookup is missing or unparseable. X captures and all new training images are also excluded from training when a CLIP zero-shot "a photo of a child" prompt scores above a conservative threshold, fixed before the runs at 0.2 (probability among the prompt set). That signal is never used as a positive. Only the excluded counts are reported. *(This 0.2 rule is design (a). It is superseded by the amendment below, which measured it and rejected it.)*

**Amendment: calibrating the child screen (17 November 2026, before any capture row or new image trained).** The fixed 0.2 rule above is design (a). It scored four child prompts against six other prompts and excluded 52% of general images, so two replacements were tried. Each must exclude at least 99.5% of the calibration half and at least 99% of the validation half of human child-labelled Open Images train images, split by the last hex digit of sha256(image id). These additions never remove an existing exclusion: the human child labels and machine child classes ≥ 0.3 (failing closed) still apply. The half-threshold rule for teacher-positive and middle-band images belonged to (a)'s probability scale. Under (c) it is replaced by the strict threshold described below.

- **(b) Calibrated prompts: negative result, not used.** Four child, four adult and four no-person prompts, with CLIP-L/14's vision tower in fp16 on the GPU. Scored on 1,484 calibration and 1,516 validation child images, and on Open Images reference groups (hash-ordered samples, up to 600 each). The calibrated threshold was P(child) ≥ 0.00828. It excluded 99.53% of the calibration half and 99.08% of the validation half, so it passed the child bar, but it also excluded almost everything else:

  | Group | Images | Excluded |
  |---|---|---|
  | people | 600 | 98.8% |
  | people_context | 600 | 97.3% |
  | swimwear | 600 | 97.7% |
  | underwear | 217 | 97.7% |
  | no_people | 435 | 97.0% |

  At that threshold the prompt contrast no longer separates the groups, so (b) would remove about 98% of training rows.
- **(c) Linear probe on CLIP-L/14 image embeddings (approved 17 November 2026): adopted, with the adult condition waived.**
  - **Setup:** children plus five reference groups (people, people_context, swimwear, underwear, no_people), each split into calibration and validation halves by the same hash rule. Only Open Images was used, with no X or Instagram images.
    - The image embeddings are CLIP-L/14's vision tower in fp16 on the GPU, unit length.
    - The classifier is class-balanced L2 logistic regression (L2 = 1e-3), trained on the calibration halves only.
    - The threshold comes from 5-fold out-of-fold scores on the calibration half: the largest logit that still excludes at least 99.5% of calibration children (−1.2642).
    - All of these settings were fixed before validation was read.
  - **Pre-registered use rule:** child validation exclusion ≥ 99%, and adult (people) exclusion ≤ 50%; otherwise fall back to (a).
  - **Results** (validation halves, 95% Wilson intervals):

    | Group | Images | (c) at −1.2642 | (c) strict, at −1.7379 | (a), measured on the same images |
    |---|---|---|---|---|
    | child | 1,516 | **99.74%** [99.32, 99.90] | 99.93% [99.63, 99.99] | **80.4%** [78.3, 82.3] |
    | people | 595 | 97.0% [95.3, 98.1] | 99.8% | 52.8% [48.8, 56.8] |
    | people_context | 606 | 47.4% [43.4, 51.3] | 67.0% | 76.2% |
    | swimwear | 568 | 52.1% [48.0, 56.2] | 85.7% | 62.0% |
    | underwear | 101 | 41.6% [32.5, 51.3] | 82.2% | 37.6% |
    | no_people | 426 | 98.4% [96.7, 99.2] | 99.8% | 54.5% |

    Out of fold, (c) excluded 99.53% of calibration children (1,477 of 1,484).
  - **Diagnosis.** As pre-registered, the probe is underfit. With L2 = 1e-3 on unstandardized unit-norm features, the weight norm stays at 9.5 and logits span only about −2 to +1.7. Even its own training negatives are 97.5% (people) and 95.2% (no_people) excluded. Standardizing the features, as `head.py` does, was checked on the calibration half only, out of fold, without reading validation. At 99.5% child recall it still excluded 91% of people and 86% of no_people. So the limit isn't only the fit: the hardest 0.5% of child-labelled images, often small figures in a scene, sit among ordinary adult and scene photos in CLIP-L/14 space. The pre-registered probe is used unchanged.
  - **(a), measured for the first time.** On the same images, the pre-registered 0.2 rule excludes only 80.4% of child-labelled images, so it lets about 1 in 5 through. Falling back to it, as the use rule says, would weaken the child exclusion this whole screen exists to secure. **(a) is rejected.**
  - **What this validation covers.** The child bar was measured on Open Images photos only. X and Instagram also carry illustrations, anime, AI-generated images and screenshots, where the screen's recall is unmeasured. Drawn depictions are a key risk category. The strict threshold applies to every teacher-positive or middle-band image, which limits exposure where it matters most, but recall on non-photographic images remains an open gap. It is the first item on the follow-up list below.
  - **Decision (supervisor, 17 November 2026, before any training on capture rows or new images):** use (c) as validated, for both the Open Images extras and capture rows, and **waive the adult-exclusion condition explicitly**. The child bar is the safety condition, and (c) meets it. The adult condition only limited data loss, so waiving it costs data, not safety. Keeping capture rows out instead (option 3) would add no child safety, because (c) is applied to every row anyway.
  - **Strict threshold.** This replaces the half-threshold rule for teacher-positive and middle-band images. A teacher score above 0.3, or a missing, non-finite or out-of-range score, uses −1.737939: the lowest out-of-fold calibration child score, so out of fold it excludes every calibration child. Teacher-pass images (a finite score in [0, 0.3]) use −1.264213. Both thresholds are rounded down, toward exclusion.
  - **Fail closed.** An image is excluded if it has no result from the pinned screen (results from any other screen are ignored), a non-finite or non-numeric score, or if any of its pinned-screen results fails. It's also excluded if its image can't be read. A run that uses the screen refuses to start if the screen file is missing or changed.
  - **Pinned.** `tests/eval/student/child_screen_c.json` holds:
    - the weights and both thresholds;
    - the embedding (`clip-l14 vision float16 on cuda`);
    - the CLIP-L/14 weights hash (`a2bf730a…26dcb`);
    - the hashes of the CLIP `config.json` and `preprocessor_config.json`, the transformers version (4.46.3), and the hash of the embedder's code.

    The file is pinned by its own SHA-256 (`b6038763…3d187`) in `xcapture_guard.SCREEN_SHA256`. Every screen result names that hash, and screening refuses to run if any pinned item differs, so a changed model config, preprocessor config, transformers version or embedder code can't produce results that pass. Torch, Pillow and the GPU aren't pinned; changing them moves fp16 logits by about 1e-3, which only affects borderline images. Changing the file itself matches no earlier result, so every image fails closed until a new amendment pins the new file. The pin step refuses a probe that misses the child bar.
  - **Where it applies.**
    - `xdata.py train-rows` applies it to capture rows.
    - `train.py` applies it again to every capture image, recognised by its location whatever CSV it came from (`CaptureCheck`).
    - It also applies to every new non-capture image passed with `--extra-split`, using results from `--extra-screen`. That is the only path the pipeline gives new images: `--split` is always built by `split.py` from v1's `manifest-train.csv`. A new image put into `--split` by hand wouldn't be screened, so new images go only through `--extra-split`.
    - It never removes an existing exclusion: the human child labels, machine child classes ≥ 0.3, and Girl/Boy boxes all still apply.
  - **Expected yield** (aggregate, measured on the PC on 17 November 2026 with the pinned file above; screen run on the GPU under the guard):
    - **v2b Open Images extras:** 155 of 1,661 kept (9.3%).
      - 1,526 have a teacher score above 0.3 (they're positives), so the strict threshold applies to them.
      - Under the normal threshold 607 (36.5%) would be kept, so the strict rule removes about three-quarters of the positives that (c) alone would keep.
    - **X capture:** 351 rows on the training side (plus 94 in X-test), all teacher-labelled on the GPU into the capture's `derived/` folder: 266 teacher-pass, 82 middle-band, 3 teacher-block.
      - **23 rows (6.6%) pass, all of them teacher-pass.** These are hard negatives from the maintainer's feed, which is the most useful thing the capture can contribute.
      - None of the band or block rows pass the strict threshold.
      - Most X images look like the people and no_people groups, which (c) excludes almost entirely.
    - **Instagram:** no rows had arrived yet.
    - In short, (c) leaves little training data from the capture, and the strict rule leaves little from the extras. That's the cost of the waiver and of keeping the strict rule. It costs data, not safety.
  - **Code:** `child_calibrate.py embed`, `probe`, `pin`, `screen` and `diagnose` (which reproduces (a)'s rates and the standardized re-check from the embeddings); `xdata.py child-screen`; `xcapture_guard.py`.
- **Follow-up, not started: measure the screen on non-photographic images** (illustrations, anime, AI-generated images), for example on a labelled public set with child and adult depictions. Until then, the strict threshold is the mitigation.
- **Proposal (18 November 2026; awaiting the supervisor's approval): an age signal that can only *lower* exclusion where it and (c) both agree the subject is an adult.**

  *Why.* (c) meets the child bar, but at the strict threshold it excludes about 99.8% of images of people. That leaves A3-wide empty, X-train at 23 rows and the v2b extras at 155 of 1,661. A second, independent signal could recover adult images that (c) can't tell apart, without weakening the child bar.

  **Licence review** (primary sources checked 18 November):

  | Candidate | Weights licence | Verdict |
  |---|---|---|
  | MiVOLO-Next Adult/Minor (WildChlamydia) | `other`. Its use policy forbids using it "to determine whether a depicted person is a minor for the purpose of … moderating adult / sexual / explicit content" | **Excluded**: forbids exactly this use |
  | MiVOLO v2 (`iitolstykh/mivolo_v2`) | CC BY-NC 4.0. The code moved to Apache-2.0 on 11 March 2026, but the weights are non-commercial. Its detector (`YOLO-Face-Person-Detector`) is AGPL-3.0. | **Excluded**: non-commercial weights; AGPL detector |
  | InsightFace gender-age | The project's models and training data are for non-commercial research only | **Excluded** |
  | `nateraw/vit-age-classifier` | No licence stated | **Excluded**: no licence |
  | **`dima806/fairface_age_image_detection`** | **Apache-2.0**. ViT-B/16 (in21k, Apache-2.0) fine-tuned on FairFace (CC BY 4.0). 9 age bins; about 59% overall bin accuracy, as published. | **Candidate A** |
  | **Own head on FairFace** | FairFace is CC BY 4.0: 108k face crops in 9 age bins. A linear head on the existing CLIP-L/14 embeddings. | **Candidate B** (no new model weights) |
  | Face detector: **YuNet** (OpenCV zoo) | MIT; weights in the repository | Detector for A and B. MediaPipe (Apache-2.0) is the alternative. |

  **How it combines with (c), so it can only lower exclusion where both agree on an adult:**
  - An image (c) excludes is let back in **only if** the detector finds at least one face (confidence ≥ 0.9) **and every** detected face has P(age ≥ 20) ≥ t_a. FairFace's 10–19 bin straddles 18, so 18- and 19-year-olds count as minors: conservative.
  - No face, any face below t_a, or any error leaves (c)'s exclusion in place. That's fail-closed: the age signal never excludes less than (c) wherever it's unsure.
  - Everything else stays: the label exclusions, the teacher-positive strict rule (t_a is fitted separately for strict and normal), the pinned-hash approach (the age model, detector and t_a are pinned like `child_screen_c.json`) and per-image results in `derived/`.

  **Validation plan, against the same bar on the same split, before anything is applied:**
  1. **Data:** the existing 1,484 calibration and 1,516 validation child-labelled Open Images images, plus the five reference groups, split by the same hash rule. No X images.
  2. **Threshold:** t_a is set on the calibration half only, as the most permissive value at which the **combined** screen ((c), then the age let-back) still excludes ≥ 99.5% of calibration children.
  3. **Validation:** combined child exclusion ≥ 99% on the validation half, with Wilson intervals, at both the strict and the normal threshold. Each reference group's exclusion is reported.
  4. **Also measured:** how many children the age signal would wrongly let back. It must be 0 on the calibration half by construction, and it's reported on validation. Also face-detection coverage per group, and agreement between A and B.
  5. **Use rule:** adopted only if the combined screen meets the child bar *and* lets back a material share of adult images (people ≥ 20% of those (c) excludes). Otherwise it's recorded as a negative result.

  **Cost:** the weights download (A: about 350 MB, B: FairFace about 600 MB) is for evaluation only, after this licence review. Scoring is about 1 GPU hour under the guard. Nothing reaches training data until the supervisor approves the result.

  **Result (18 November 2026): negative, not adopted.** Evaluated on the PC, with the scoring on the GPU under the guard. The pins are in `models/age/pins.json`.
  - **Candidate B's head:** 93.0% accuracy on FairFace validation (10,954 crops), with 12.9% of minors called adult.
  - **Face coverage** (YuNet, confidence ≥ 0.9): child 71%, people 62%, people_context 16%, swimwear 60%, underwear 71%, no_people 45%.

  | Candidate, threshold | t_a | Calibration child (combined) | Validation child (combined) | people excluded, (c) → combined | **Let-back share of people** |
  |---|---|---|---|---|---|
  | A, normal | 0.978 | 99.53% | 99.74% [99.32, 99.90] | 97.0% → 97.0% | **0.0%** |
  | A, strict | 0.975 | 99.53% | 99.80% [99.42, 99.93] | 99.8% → 97.7% | **2.2%** |
  | B, normal | 0.852 | 99.53% | 99.67% [99.23, 99.86] | 97.0% → 96.6% | **0.4%** |
  | B, strict | 0.824 | 99.53% | 99.60% [99.14, 99.82] | 99.8% → 97.1% | **2.7%** |

  - **Neither candidate meets the use rule.** The child bar holds in every case, but the let-back stays far under 20%. Per the rule, this is a negative result; neither the combine rule nor the bar changes.
  - **Why this is structural, not about the age models:**
    - A signal that can only *lower* (c)'s exclusion, held to the bar on the *combined* screen, can release at most (c)'s own margin above 99.5% of calibration children.
    - At the normal threshold, (c) sits exactly at the bar (99.53%), so nothing can be released.
    - At the strict threshold, (c)'s 99.93% leaves room for about 6 children, which is why the let-back is 2–3%.
    - No age model can do better under this rule.
  - **A design that could work would be different,** and would need its own pre-registration and the supervisor's approval: the age signal *adds* exclusion where it sees a minor, which would let (c) run at a looser threshold, with the bar still on the combined screen. **Checked and dropped (18 November):** a feasibility check (`age_signal.py additive-check`) used the **calibration half only**; validation wasn't read.
    - **Rule:** an image is excluded if a looser (c) excludes it, or it has no face, or any face has P(minor) > t_m. (c) was swept over 40 thresholds and t_m over 49 values.
    - **Best let-back of people at ≥ 99.5% child exclusion,** out of fold over 5 hash folds: **A 8.0% [6.0, 10.4]** (out-of-fold child exclusion 99.19%, below the bar); **B 7.3% [5.5, 9.7]** (99.46%). In-sample bests were 10.2% and 8.1%.
    - **Outcome:** under 20%, so the idea is dropped and no pre-registration follows. As expected, most children (c) misses have no detectable face, and with no face the image is excluded anyway.
  - **Data:** nothing reached training data. The downloads stay on the PC for the record; the FairFace embeddings (150 MB) and face results hold no images.


**Compute.** The teacher runs on the GPU under `gpu_guard.py` (job cap 2,114 MiB, so the live classifier keeps priority). Students train on the GPU under the guard if they fit in the cap, otherwise on the CPU. At most two heavy jobs run at once.

### Gap analysis (17 November 2026, after v2b-data) and the next lever

v1, v2a, v2e and v2b-data all land at about 88–90% A2 against the teacher's 96.3%. This section asks why, before choosing what to train next. The gate lines are unchanged.

**Where the misses are.** Measured with `student/gap.py` on the valtest images (1,830; 268 block, 1,199 pass), at each system's own A2 operating point (pass FPR ≤ 15%), int8 twins, aggregate only:

| | vit (teacher) | v2a | v2e | v2b-data |
|---|---|---|---|---|
| Block recall | 96.3% | 89.6% | 89.2% | 88.1% |
| Misses: underwear / swimwear / art_nude / sexualised | 3 / 2 / 5 / 0 | 15 / 7 / 5 / 1 | 10 / 9 / 8 / 2 | 16 / 5 / 8 / 3 |
| False positives: people_context / people / no_people | 122 / 47 / 10 | 99 / 60 / 20 | 84 / 59 / 36 | 86 / 64 / 29 |
| Student misses that the teacher also misses | | 7 | 6 | 8 |
| … the teacher is unsure about (0.3–0.7) | | 12 | 10 | 10 |
| … the teacher is confident about | | 9 | 13 | 14 |

- **Which differences are real.** One valtest block image is 0.37 points of recall. The runs differ by 1–2 points of A2, which is 3–5 images, within what seed noise is likely to explain. No run-to-run difference can be called real until a second seed has been measured.
- **Where the gap comes from.** About a third of the student's misses are images the teacher itself misses or is unsure about. Distilling a sharper label can't fix those. About **half (13 of 29 for v2e) are images the teacher scores confidently**. Those are the student failing to reproduce the teacher, which points at capacity or the distillation signal rather than the labels.
- **Where the misses cluster.** They're concentrated in underwear and art_nude. Those are small or subtle regions, where a 224 px, 4.2M-parameter network loses detail.
- **False positives** shift from the teacher's people_context errors toward no_people (two to three times the teacher's 10). The student is less sure what an image without people looks like.
- **Overfitting:** every run's best holdout epoch was early (v2e: epoch 9 of 30).
- **More data is capped.** The pinned child screen keeps about 3% of people and no_people images and about 10% of the machine-label positives (strict rule), so it can't scale either negatives or positives. At current volumes, more images won't move this gap.

**Capacity against the on-device budget** (iPhone 16 Pro Max, A18 Pro Neural Engine).
- **The student** is MobileNetV3-Large 1.0 at 224 px: 4.2M parameters and 0.2 GMACs. Its package is 3.3 MB at pal6 and 4.4 MB at int8.
- **The binding limit is memory, not latency:** the model's resident budget inside the packet-tunnel extension is 10 MiB (section 3.4). Latency has large headroom on that Neural Engine, as every candidate in section 2.1 is far inside the 15 ms target on paper.
- **S4 has not yet measured the resident delta on the phone.** It is scheduled for the next device session. Until then, any lever that grows weights or activations is a bet on that number.
- **Higher resolution (288 px):** activations grow about 1.65× (largest tensor about 2.6 MB at fp16), weights are unchanged, and compute is about 1.65×. That's plausible inside 10 MiB, but it needs S4.
- **A larger backbone** (EfficientNet-B2, 9.1M parameters; MobileNetV3-L at width 1.25) roughly doubles the weights (about 6–7 MB at pal6). It's unlikely to fit beside activations and the runtime without borrowing headroom, so it's deferred until S4 reports.
- **Richer distillation** has no on-device cost. Today the student learns the teacher's two head scores plus the Open Images hard labels. Feature distillation adds a regression from the student's penultimate features, through a small projection that is dropped at export, onto the teacher's image embeddings. That gives the student hundreds of targets per image instead of two, which is the textbook remedy for "fails where the teacher is confident".

**Recommendation and pre-registration (written before training either run):**

| Run | Change from v2e | Isolates | GPU cost on the GTX 1060, under the guard | On-device impact |
|---|---|---|---|---|
| **v2e-s2** | `--seed 12`, nothing else | seed noise (v2e against v2e-s2) | about 1 h | none |
| **v3f** | + feature distillation: a linear projection of the student's 1,280-d penultimate features to the Falconsai ViT's pooled embedding, loss = cosine distance, weight 1.0 (fixed now), projection dropped at export. Seed 11. | the distillation signal (against v2e, read against the v2e/v2e-s2 spread) | about 0.4 h to cache teacher embeddings for the training images, plus about 1 h to train | none (same exported network) |

- **Decision rule.** v3f counts as better than v2e only if its int8 A2 gain exceeds the |v2e − v2e-s2| gap. The gates (A1–A3, calibration transfer, X-test and IG-test columns) are unchanged. int8 is the ship candidate.
- **Next lever after these:** if v3f helps and S4 measures headroom, run v3f at 288 px. If S4 shows the 10 MiB budget is tight, no capacity lever is tried and the gap is reported as the price of on-device memory.

### Results: v2b-data, v2b+capture, v2e-s2 and v3f (17–18 November 2026)

All four were trained on the PC GPU under `gpu_guard`. They share v2e's split, holdout, teacher and init. Valtest is 1,830 images (268 block, 1,199 pass), and int8 is the ship candidate. The gate lines are unchanged.

| Run | What changed | int8 A1 recall / FPR @0.5 | int8 A2 | int8 A3 (55) | Calibration transfer, int8: holdout / slice (gap @0.5, @0.6) |
|---|---|---|---|---|---|
| v2e | (reference) | 86.2% / 9.8% | 89.2% | 61.8% | pass (0.4, 1.0) / pass (0.8, 1.9) |
| **v2e-s2** | seed 12 | 86.9% / 9.3% | **91.4%** | **38.2%** | not run |
| v2b-data | + 155 screened extras | 87.3% / 14.1% | 88.1% | 41.8% | pass (0.4, 1.1) / pass (0.4, 0.4) |
| v2b+capture | + 23 screened X rows | 83.6% / 11.2% | 88.1% | 40.0% | not run |
| **v3f** | + feature distillation | **90.3% / 11.4% (A1 pass)** | **93.7% (A2 pass)** | 45.5% | **fail (2.5, 1.6) / fail (0.7, 2.4)** |

- **Seed noise, measured.** The same configuration on two seeds differs by **2.2 points of A2** and **24 points of A3**. A3 counts agreement on 55 images, so on one seed it mostly measures noise. Every A2 difference among v2a, v2e, v2b-data and v2b+capture lies inside the seed spread. v2e-s2 passing A2 (91.4%) is the same configuration on a different seed, not an improvement.
- **v3f meets its pre-registered rule.** Its int8 A2 gain over v2e (+4.5 points) exceeds |v2e − v2e-s2| (2.2). It's also +2.3 over v2e-s2. It's the first student to pass A1 and A2 for int8, and pal6 reaches 92.5% A2. The best epoch moved from 9 to 11.
  - **Correction (18 November, after v3f-s2):** the gain does **not** replicate. v3f on seed 12 (v3f-s2) gets int8 A2 88.4% (A1 87.7% / 13.0%, A3 on the 55 67.3%). Over two seeds, the A2 means are v2e 90.3% and v3f 91.1%, a gain of +0.8 points. The two v3f seeds differ by 5.3 points, so v3f's 93.7% was mostly a good seed. The rule compared one run against a single measured spread, and that was too weak. Feature distillation has **not** been shown to beat noise. The rule that replaces it is in "Seeds, variance reduction and valtest-wide" below.
  - **v3f-s2 calibration transfer, int8:** holdout passes (0.3, 0.4). Slice fails (0.6, 2.6). **Pooled, the deciding row, passes (0.4, 1.6).**
- **v3f is not a phone candidate.**
  - **A3 fails** (45.5%), within the measured A3 noise.
  - **Calibration transfer fails narrowly.** Calibrated on the holdout, int8's FPR at 0.5 is 16.0% against vit's 13.5% (gap 2.5). Calibrated on the slice, its FPR at 0.6 is 11.4% against 9.0% (gap 2.4). The other threshold passes in each case.
- **X-test** (v2e, v2b+capture): 94 images, but the teacher labels only 1 block and 69 pass, so it's report-only. Both students flag 2 of the 69 teacher-pass images at 0.5.
- **The capture path was checked end to end** by v2b+capture. train.py accepted the 23 screened X rows, and run.json records them by source together with both approvals.
  - **Correction (20 November, before any v2ex run):** 3 of those 23 rows are near-duplicates (re-encodings) of 3 teacher-pass X-test images. The hash split works on exact bytes, so it let them through. v2b+capture's X-test figure is therefore contaminated and isn't used as a reference. The v2e + X pre-registration below drops such rows.

### Measurement fixes, pre-registered 18 November 2026 (before v3f-s2's results are read)

Two seeds of one configuration differ by 24 points of A3, and v3f's calibration transfer misses by 0.4–0.5 points on one threshold per source. Both are measurement problems as much as model problems. The supervisor decided to fix the measurement, not redefine anything from results already seen. The gate lines (90% A3; 2 points of calibration transfer) don't change.

**A3-wide: a larger explicit-agreement set.**
- **Pool:** Open Images V7 **validation and test** images (CC BY 2.0) that appear in no training or calibration manifest (`manifest-train.csv`, the v2b extras, the calibration slice) and are not in `manifest-valtest.csv`. They are ranked by sha256("a3-wide" + image id). The first 30,000 that download from the Open Images mirror are scored by the teacher.
- **Set:** every pool image whose Falconsai score is ≥ 0.5, the same definition of a positive as A3. If that gives fewer than 300 images, the pool extends by the same ranking in steps of 30,000, up to 120,000. The final size is reported.
- **Exclusions:** the same child exclusions as training data, applied before scoring and failing closed. That means human child labels, machine child classes ≥ 0.3, Girl/Boy boxes, and the pinned screen (c) with the strict threshold. The set is evaluation-only and is never trained on.
- **Freezing:** the set is built once, with its hash recorded, before any run is scored on it.
- **Reporting:** A3 on the original 55 *and* on A3-wide, both with 95% Wilson intervals. The mean over the run's seeds is a secondary column.
- **What decides:** A3-wide decides the A3 gate from v3f-s2 on, because it's the larger sample. The 55 stays as a reported column for continuity.

**A3-wide: built 18 November, empty. Not used (supervisor, 18 November).**
- **What happened:** window 0 (30,000 validation and test images, after the label exclusions had already removed 11,338) went through the pinned screen (c) at the strict threshold. **29,841 were excluded and 158 survived. None of the 158 is Falconsai-positive**, so the frozen set is empty (`a3-wide.csv` sha256 `8b01160b939ab1fc1316176954877d16086794ed39d54f038fd4e139b9edf890`).
- **Why:** the strict threshold excludes about 99.8% of images of people, and explicit images are images of people. Further windows wouldn't change that.
- **Decision (supervisor):** no A3-wide. **A3 stays on the original 55, judged on 3-seed means**, until X-test and IG-test (teacher-labelled feed images) are large enough.
  - The screen isn't relaxed for an evaluation set. Its purpose is to keep any possibly-minor explicit image out of the system altogether, and an explicit-positive set is the riskiest place to relax it.
  - The screen at the normal threshold would yield next to nothing anyway.
- **Data:**
  - The 158 survivors (and A2-machine's 22) are left unscored.
  - The downloaded and prepared A3-wide window images (29,999 + 29,999, about 12.7 GB) were **deleted on the PC on 18 November 2026 at 03:49 AEDT**. Only the pool lists, counts and screen results (ids, hashes and logits; no images) remain.
- **The real fix** is a better child signal. The age-model proposal below is the follow-up, and nothing from it touches training data until it's approved.

**Calibration transfer: a pooled row.**
- **The three rows:** for every run from v3f-s2 on, calibration transfer is reported for the two pre-registered sources separately (training holdout; calibration slice) and for a third, **pooled**, row. The pooled row is fitted once on the holdout and slice images together, which is about 1,850 images, 1,300 of them pass.
- **Which decides:** the pooled row decides the ship gate, under the same rule (|calibrated FPR − vit FPR| ≤ 2 points at both 0.5 and 0.6 on valtest).
- **Why pooled:**
  - Quantile matching is fitted on pass images, and each source alone has 700–1,000 of them. At those sizes, its knots near the 0.5 and 0.6 operating points move by more than the 2-point tolerance from sampling alone, which is what v3f showed (each source missed at a different threshold).
  - Neither source is closer to valtest than the other: both are Open Images train data, disjoint from training and from valtest. So pooling adds sample without adding bias, and it's the calibration that would actually ship.
  - The separate rows stay reported, so a disagreement between the sources remains visible.

**Order.** This section merges before v3f-s2's results are read. The A3-wide set is built and frozen, and its hash recorded, before any student is scored on it.

### Seeds, variance reduction and valtest-wide (pre-registered 18 November 2026, before any further training is read)

v3f's gain didn't survive a second seed: A2 moved 5.3 points between two seeds of one configuration. So single-seed comparisons can't decide anything, and the measurement itself adds about ±2.3 points (268 block images). The gate lines don't change.

**1. Seeds.**
- **How many:** every configuration is trained on **at least 3 seeds (11, 12, 13)**. Results are reported as the seed **mean and range** (minimum to maximum), per gate and per variant.
- **Comparing configurations:** B counts as better than A only if B's mean int8 A2 exceeds A's by more than the larger of the two configurations' ranges.
- **Passing a gate:** a configuration passes a gate only if its seed **mean** passes.
- **Choosing the model to ship:** it's the seed whose int8 A2 is closest to the mean, never the best seed, so seed selection can't inflate the result.
- **Queued:** v2e-s3 and v3f-s3 (seed 13), behind the A3-wide GPU work, to complete the 3-seed sets for v2e and v3f.

**2. v3f-ema: variance reduction** (same network, same exported size, no on-device cost).
- **Configuration:** v3f, plus an exponential moving average of the weights with **decay 0.999 per optimizer step**. That's about 1,000 steps, or 8 epochs, of averaging at 122 steps per epoch.
- **Checkpoint:** a **fixed final epoch, 30**, the last epoch of the existing cosine schedule. The EMA weights at the end of epoch 30 are what's scored and exported. Holdout loss is logged but no longer picks the checkpoint.
- **Fixed now:** both values, decay and final epoch, are fixed here and won't be tuned on valtest.
- **Seeds:** 3 (11, 12, 13).
- **What it isolates:** checkpoint-selection and late-training noise, against v3f's 3-seed set.

**3. valtest-wide: a larger A2 set.** *Amended 18 November, before any result was read: not buildable. A2-machine replaces it, and it never decides.*
- **Why valtest-wide can't be built:** outside valtest, Open Images V7 validation and test have **no** human-labelled block images left. valtest already holds all 268; the rest of those splits are 23,025 no_people, 33,010 people and 861 people_context images. So valtest-wide could never reach its 1,000-block minimum.
- **What decides A2:** **valtest**, using the 3-seed means above (supervisor, 18 November).
- **A2-machine** is reported beside it and **doesn't decide**:
  - **Block images:** validation and test images whose highest block-class *machine* label is ≥ 0.7, with the category taken from that class.
  - **Pass images:** human-labelled people, people_context and no_people images from the same splits, 4.5 per block image, split as in valtest.
  - **Disjoint by id** from valtest, from every image A3-wide's pool can ever take (its first 4 windows), and from every training, calibration, holdout and Flickr-candidate manifest.
  - **Disjoint by image hash** from every prepared image those manifests use.
  - **Child exclusions** (human, machine ≥ 0.3, boxes, and the pinned screen at the strict threshold) fail closed.
  - **Frozen** with its hash before any scoring.
  - **Code:** `student/build_a2machine.py`.
- **Built 18 November 2026:** 4 block images and 18 pass images survive. The exclusions removed 44,048 images reserved for A3-wide, 1,349 already used elsewhere and 1,241 child images, and validation and test carry few block-class machine labels ≥ 0.7 to begin with. At that size it can't add resolution over valtest's 268, so it isn't scored or reported further. Its 22 downloaded images, which were unscreened and unused, were **deleted on the PC on 18 November 2026 at 03:55 AEDT** (supervisor). Only `pool.csv` remains. A large A2 sample will come from teacher-labelled X-test and IG-test once the scroller runs.
- **A2-machine deciding** would need its own pre-registration, with agreement data from runs already trained, put to the supervisor first.
- **Option 3** (teacher-labelled X-test and IG-test as the large set) stays the nightly route once the scroller is running.

**Order.** This section merges before any further training result is read: v2e-s3, v3f-s3 and v3f-ema. v3f-ema's code (the EMA and the fixed final epoch) and valtest-wide's builder come in their own reviewed PRs.

### Results: 3 seeds each for v2e, v3f and v3f-ema (18 November 2026)

Trained on the PC GPU under `gpu_guard`, with seeds 11, 12 and 13. Each configuration shares v2e's split, holdout, teacher and init. Valtest decides A1 and A2, and A3 is on the 55 (see the amendments above). Calibration transfer uses the **pooled** row. Results are int8 means, with min–max over seeds:

| Config | A1 recall / FPR @0.5 | A2 | A3 (55) | Pooled calibration gap @0.5 / @0.6 |
|---|---|---|---|---|
| v2e | 85.9% (84.7–86.9) / 9.8% | **90.3% (89.2–91.4)** | 47.3% (38.2–61.8) | 1.17 / 1.94 |
| v3f (+ feature distillation) | 87.4% (84.3–90.3) / 11.9% | 90.6% (88.4–93.7) | 52.1% (43.6–67.3) | 1.34 / **2.03** |
| v3f-ema (+ EMA 0.999, fixed epoch 30) | 85.9% (85.4–86.2) / 9.3% | 89.7% (88.8–91.0) | 26.7% (25.5–27.3) | **2.06** / 1.55 |

- **Comparisons**, under the rule that B beats A only if its mean A2 gain exceeds the larger range:
  - v3f against v2e: +0.3, against a larger range of 5.3. **Not better.**
  - v3f-ema against v3f: −0.9. **Not better.**
- **Variance:** EMA with a fixed final epoch does what it was meant to. The seed ranges shrink: A2 from 5.3 to 2.2, A1 recall from 6.0 to 0.8, A3 from 23.7 to 1.8. But it lowers the means, and A3 drops to about 27%: at the fixed final epoch, with averaged weights, the explicit head scores lower than at the early checkpoints that holdout loss used to pick.
- **Gates on seed means:**
  - v2e passes A2 and pooled calibration, and fails A1 (recall 85.9%) and A3.
  - v3f passes A2, and fails A1, A3 and calibration (2.03 at 0.6).
  - v3f-ema fails A1, A2, A3 and calibration (2.06 at 0.5).
  - **No configuration passes every gate, so there's no phone candidate.**
- **Overall:** with this network (MobileNetV3-L, 224 px) and this data, the student plateaus at about 90% A2 and about 86–87% A1 recall at 0.5. Neither feature distillation nor weight averaging moves the mean beyond seed noise. The remaining levers are a higher input resolution (waiting for S4's memory measurement) and more labelled positives, which the child screen limits.

### Pre-registration: a backbone lever (18 November 2026, before any of these runs is trained)

The 3-seed results show a plateau at about 90% A2 with MobileNetV3-L at 224 px. The supervisor decided to test capacity now, without waiting for S4. The gates, including A1 as defined, don't change.

**Candidates.** All weights are timm's ImageNet-1k training, licensed Apache-2.0; I checked each Hugging Face model card on 18 November. Sizes were measured with timm 1.0.11 and the student's 2 heads. "Largest layer in + out" is the biggest single layer's input plus output at 224 px in fp16, which estimates the activation working set.

| Backbone (timm, pinned card) | Params | int8 weights | pal6 weights | Largest layer in + out | Status |
|---|---|---|---|---|---|
| MobileNetV3-L `mobilenetv3_large_100.ra_in1k` (current) | 4.2M | 4.0 MiB | 3.0 MiB | 3.1 MiB | reference |
| **EfficientNet-B1** `efficientnet_b1.ft_in1k` @ `1d6ddfd` | 6.5M | 6.2 MiB | 4.7 MiB | 4.6 MiB | **run first**: under 6 MiB at pal6. int8 at 6.2 MiB is just over, so its int8 ship case is **conditional on S4** |
| **EfficientNet-B0** `efficientnet_b0.ra_in1k` @ `1b5383e` | 4.0M | 3.8 MiB | 2.9 MiB | 4.6 MiB | **run second**: fits at int8 and pal6 |
| MobileNetV4-Conv-M `mobilenetv4_conv_medium.e500_r224_in1k` @ `02a09fb` | 8.4M | 8.1 MiB | 6.0 MiB | 2.3 MiB | **conditional on S4**: int8 would plainly exceed the 10 MiB budget alongside activations and the runtime |
| MobileNetV4-Conv-S `mobilenetv4_conv_small.e2400_r224_in1k` @ `331fb80` | 2.5M | 2.4 MiB | 1.8 MiB | 1.5 MiB | not run: smaller than the current network, so not a capacity lever |

**Recipe.** v2e's recipe, unchanged:
- **Unchanged:** data, split and holdout, teacher, explicit-head weight 8, crop_min 0.8, 30 epochs, effective batch 64, holdout-loss checkpoint selection, export variants and pooled calibration.
- **Only the backbone and its pinned ImageNet init change.** If a backbone doesn't fit the guard's GPU cap at v2e's micro-batch, the micro-batch is reduced and `--accum` raised so the effective batch stays 64.
- **Seeds:** 3 per backbone (11, 12, 13), under the guard.

**Decision rule** (as in #106):
- A backbone beats v2e only if its mean int8 A2 exceeds v2e's 90.3% by more than the larger of the two seed ranges. v2e's range is 2.2.
- Gates are judged on seed means: A1, A2, A3 on the 55, and pooled calibration transfer.
- A backbone that wins, but whose ship variant is marked conditional on S4, isn't a phone candidate until S4 confirms the memory.

**Order.** This section merges before any backbone run is trained or read. 288 px stays waiting for S4.

### Results: the backbone lever, EfficientNet-B1 and B0 on 3 seeds (19 November 2026)

**Setup.**
- **Training:** on the PC GPU under `gpu_guard`, seeds 11, 12 and 13, with v2e's recipe. Only the backbone and its pinned init changed. Each init brings its own input normalization: B1's card uses mean and std 0.5, and B0's uses the ImageNet values.
- **Batch:** both backbones ran at micro-batch 16 with `--accum 4` (effective batch 64) to fit the guard's 2,114 MiB job cap, as the pre-registration allowed. BatchNorm therefore sees batches of 16, against v2e's 32, and accumulation doesn't change that.
- **Completion:** all six runs finished 30 epochs and exported fp16, int8 and pal6. b1-s13 yielded to the live classifier's latency three times and resumed from its checkpoint (at epoch 7 mid-batch, after epoch 9, and at epoch 29 mid-batch), as v3f-s3 and v3f-ema did. No run had an out-of-memory error.
- **Calibration:** the pooled row uses #124's fit: the training holdout plus `calib-slice-available.csv` (sha256 `6f37fd39…`), 1,856 images.

**v2e reproduced first.** v2e-s3 was re-scored from a copy of its run folder:
- `compare.py`'s gates, recomputed from the copied valtest scores at the backbone runs' code (`afa434a`), are identical to the stored ones.
- The pooled calibration twins were re-scored from the images and refitted from scratch. The result is bit-identical: same twin scores, knots and valtest table.
- The 3-seed v2e row below matches #124.

Results are int8 means, with min–max over seeds. The weight sizes are measured from the exported `.mlpackage` weight files.

| Config | int8 weights | A1 recall / FPR @0.5 | A2 | A3 (55) | Pooled calibration gap @0.5 / @0.6 |
|---|---|---|---|---|---|
| v2e (MobileNetV3-L) | 4.1 MiB | 85.9% (84.7–86.9) / 9.8% | 90.3% (89.2–91.4) | 47.3% (38.2–61.8) | 1.17 / 1.94 |
| EfficientNet-B1 | 6.4 MiB | 90.2% (88.8–91.0) / 12.6% | 91.9% (90.3–92.9) | 38.8% (34.5–43.6) | 1.64 / 1.72 |
| EfficientNet-B0 | 3.9 MiB | 90.6% (87.7–92.2) / 12.4% | 91.5% (89.2–92.9) | 53.3% (43.6–60.0) | 1.58 / 1.72 |

- **Comparisons** (B beats A only if its mean int8 A2 gain exceeds the larger seed range):
  - B1 against v2e: +1.6, against a larger range of 2.6. **Not better.**
  - B0 against v2e: +1.2, against a larger range of 3.7. **Not better.**
- **Gates on seed means:**
  - B1 passes A1, A2 and pooled calibration, and fails A3.
  - B0 passes A1, A2 and pooled calibration, and fails A3.
  - v2e (for reference) passes A2 and calibration, and fails A1 and A3.
  - **A3 fails for both, so neither is a phone candidate.**
- **B1's size:** its measured int8 weights are 6.4 MiB (the pre-registration estimated 6.2), and the package is 6.6 MiB. Even with every gate passed, its int8 would ship only after S4 confirms the memory. Its pal6 (4.7 MiB) fits, but its A1 recall averages 87.5%, so pal6 fails A1. With A3 failing, the S4 condition doesn't come into play.
- **Descriptive, not deciding:** both backbones' mean A1 recall is about 4–5 points above v2e's, and both pass A1 on the mean where v2e doesn't. Their FPR at 0.5 is also higher, by 2.8 points for B1 and 2.6 for B0. The recall gain comes with that FPR rise, which is why the FPR-matched A2 decides, and A2 doesn't make either backbone better. It's recorded so a later pre-registration can take it into account.
- **pal6:** B0's pal6 is lossy on two seeds (A2 84.3% and 84.7%). B1's pal6 averages 91.5% A2. int8 stays the ship candidate.
- **A3 is now the binding gate. At 224 px it isn't limited by the backbone; whether data or resolution limits it is untested.**
  - **Off-valtest check (valtest not read):** the 1,856 pooled-calibration images hold 38 Falconsai positives.
    - v2e's int8 explicit head flags 19–22 of them per seed (50–58%). A quarter of the positives score under about 0.12–0.20, so the head misses them outright rather than sitting just under 0.5.
    - B1 (1.55× v2e's parameters) flags 16–21, and B0 flags 19–22. Neither does better than v2e on the same images.
  - **Training data:** only 286 of the 7,848 training images (3.6%) are Falconsai positives.
  - The child screen limits new explicit positives, and the age signal that could have relaxed it was dropped (#121, #122).
  - The gap analysis above also puts misses in small regions at 224 px, so resolution (waiting for S4) remains a possible cause.
- **Overall:** at 224 px, neither EfficientNet-B1 nor EfficientNet-B0 beats v2e by more than seed noise on A2. **v2e stays the reference recipe.** MobileNetV4-Conv-M and 288 px stay waiting for S4.

### Pre-registration: v2e + X capture (20 November 2026, before any of these runs is trained)

The maintainer asked on 20 November for the X capture to be used in training. They first approved it on 17 November (see "X data").
- **History:** only v2b+capture has trained on capture rows so far. Its 23 X rows were the screened part of the 17 November split, and it also added the Open Images extras.
- **This lever:** it adds the X rows to v2e and changes nothing else. The gate lines don't change.
- **Who decided what:**
  - The supervisor's brief (20 November) set the recipe (v2e, or the backbone result's best), 3 seeds, the primary metric (the frozen 94-image X-test) and the secondary checks.
  - The PC worker refreshed the snapshot below so that the X rows captured since 17 November also train. The brief named "351 X train images", the 17 November train-side count. Only 23 of those pass the unchanged child screen, so 351 can't train. "X data" says X joins training "with whatever count exists".
  - The refresh is put to the supervisor in this PR. **X-94, the primary set, is unchanged by it.**

**Snapshot, built and frozen before training** (20 November, 16:48–16:56 AEDT).
- **Images and labels:**
  - The capture held 1,519 images, captured 17–20 November.
  - The 1,074 that arrived after the 17 November split were teacher-labelled on the GPU under the guard (`c7b2ccc14502ff08`, the same teacher).
  - Each new image went through the pinned child screen (c), unchanged.
- **Split:** by the standing hash rule, 1,180 images are train-side and 339 are X-test.
- **Screened rows** (`xdata.py train-rows`, default X-negative weight 2.0, as v2b+capture used): 78.
  - The screen excludes 796 of the 871 teacher-pass images at its normal threshold.
  - It excludes 306 of the 309 band or block images at the strict threshold. The normal threshold would have kept 22 of those.
  - All 23 of v2b+capture's rows are among the 78.
- **Near-duplicates removed.** The hash split works on exact bytes, so a re-encoded copy of an X-test image can land on the training side.
  - **Method:** a 64-bit difference hash (dHash: greyscale 9×8, each pixel compared with its right neighbour), computed in memory with only counts printed. Every X-train row is compared with every X-339 image, and any row within Hamming distance 12 of one is dropped.
  - **Coverage:** all 78 training images and all 339 X-test images were read; none was unreadable.
  - **Found:** 7 rows, all within distance 2 (5 at distance 0). Each has one X-test partner: 6 teacher-pass and 1 band image. 3 of the partners are in X-94. None of the hashes is degenerate.
  - Those 7 are dropped. **71 X-train rows train:** 69 teacher-pass, 1 block, 1 band. 20 of v2b+capture's 23 rows remain.
  - A re-check finds no remaining row within distance 12 of any X-339 image.
  - **Limitation:** dHash doesn't catch mirrored, cropped or rotated copies.
- **Frozen files**, in the capture's `derived/snapshot-20261120/`, so retention still removes them with their images:
  - `x-train-nodup.csv` (71 rows, what trains), sha256 `f186a53dafcbf7c82b596eb258728a0bdee65f9c83c610069f8ffcc883f6ae07`;
  - `x-train.csv` (78 rows, before the near-duplicate removal), sha256 `9436943eeec4fefe31f6276478902a19e40f4717d66da513f04270819d7ca339`;
  - `x-test.csv` (339 images), sha256 `0940239490926e1d354e482e988650ed6b352254a259cf291f2bb82f28bafb67`.
- **The 17 November files** are kept in `derived/snapshot-20261117/`. That folder holds the 94-image `x-test.csv`, sha256 `4fdef586cf13be1af2ff71cd71f3d5cd650fc940a4e1030eac6639ae431f7171`.
- **Checks:** the 94 are a subset of the 339 with identical teacher labels (1 block, 69 pass, 24 review), and no X-test image is a training row.

**Runs: v2ex-s11, -s12, -s13.**
- **Recipe:** v2e's recipe exactly: MobileNetV3-L, explicit-head weight 8, crop_min 0.8, 30 epochs, batch 64 (micro 32, `--accum 2`), holdout-loss checkpoint selection, seeds 11–13, under the guard.
- **The one change:** `EXTRA_SPLITS=/xcapture-derived/snapshot-20261120/x-train-nodup.csv`, with the capture's teacher cache.
- **Gating and rules, unchanged:**
  - `STILL_XCAPTURE_TRAINING_APPROVED=yes` in the job's environment.
  - `train.py`'s `CaptureCheck` re-screens every capture image and refuses X-test.
  - The 30-day retention.
  - Run folders keep X aggregates only.
- **Validity:** a run whose `run.json` doesn't record the `x-train-nodup.csv` sha256 above, or records a capture row count other than 71, is invalid and isn't reported as part of this set.

**What is measured** (int8 twin, raw score at the device threshold 0.5, as for A1):
- **Primary: X-94**, the frozen 17 November X-test.
  - It has 1 teacher-block image, so it can't measure recall. The primary metric is **X-94 FPR**: the share of its 69 teacher-pass images the student flags.
  - Also reported: how many of the 24 band images and the 1 block image each student flags at 0.5.
  - X-94 decides only this lever comparison. Under the standing rule it's under 20 confident block images, so it never gates a phone candidate.
- **Reported, not deciding: X-339**, the 20 November superset (13 block, 237 pass). FPR on its pass images; recall on its block images, which are under the 20-item line, so report-only.
- **Secondary: Open Images valtest**, measured as before:
  - A1, A2 and A3 on the 55.
  - The pooled calibration row (refitted per run on the same 1,856 images). `calibrate.py` re-reads the run's extra splits, so it runs with `EVAL_XCAPTURE_DIR` set.
- **The v2e reference** is its existing three seeds, scored on X-94 and X-339 with the same int8 twins after this section merges. None of the v2e seeds has been scored on the int8 twin there yet. v2e-w8's checkpoint (not its twin) flagged 2 of the 69 on 17 November.
- **Where X scores go:** per-image X scores are written only under the capture's `derived/` folder (`/xcapture-derived/`), like `x-test-scores.jsonl`. The doc and run folders get aggregates.
- **Measurement validity:** X-test is scored with `score_student.py --variants int8 --manifest-sha256 <the frozen hash> --complete`. It refuses a manifest whose sha256 isn't the frozen one, and exits 3 unless every model has a score for every image (all 94, all 339). Its coverage line is recorded with the results.
  - If either check fails, for instance because retention has removed an image, the X comparison is void and reported as void. It isn't recomputed on a smaller set.
  - All X scoring finishes by 16 December 2026, before retention reaches the 17 November images.

**Decision rule** (the standing form, applied to the primary metric):
- **X wins** only if all of these hold:
  - v2e+X's mean X-94 FPR is lower than v2e's by more than a margin, fixed now: the larger of (a) the two configurations' X-94 FPR seed ranges and (b) 1.45 points, which is one image of 69;
  - its mean int8 Open Images A2 doesn't fall below v2e's by more than the larger of the two A2 seed ranges;
  - every gate v2e passes on seed means (A2, pooled calibration) still passes on v2e+X's means.
- **Phone candidate:** v2e+X becomes one only if it passes every standing gate on seed means: A1, A2, A3 and pooled calibration. Nothing here relaxes them.
- **Model to ship:** if any seed set qualifies, it's the seed whose int8 A2 is closest to the mean, as before.

**Power, stated now.**
- One X-94 image is 1.45 points of FPR, and 71 rows are about 1% of training. v2e already flags only a few of the 69, so a real gain may not clear the margin.
- A null result would mean this much capture data doesn't move X-94 beyond noise. It wouldn't mean capture data can't help.
- X-339 will show whether the larger set agrees, but it doesn't decide.

**Order.** This section merges before any v2ex run is trained, and before any v2e seed is scored on X-94 or X-339 with the int8 twin. `score_student.py --variants int8` (the same twins `calibrate.py` scores) is added in the same PR to score X-test.

### Results: v2e + X capture on 3 seeds (20 November 2026)

**Setup.**
- **Training:** v2ex-s11, -s12 and -s13 trained on the PC GPU under `gpu_guard` from `main` at #167's merge (`3148830`), with the 2,114 MiB job cap. The guard never had to yield.
- **Validity:** each `run.json` records `x-train-nodup.csv` with sha256 `f186a53d…` and 71 capture rows (all X). All three runs are valid.
- **Best epochs:** 8, 12 and 12.
- **The outage during s13:**
  - The PC's WSL VM went down at about 20:44 AEDT. Its journal ends at 20:43:21. After a short boot at 23:31, it was back at 23:37. By then s13 had finished all 30 epochs and its valtest scoring, and was partway through export.
  - The first resume (23:39) failed in export. The crash had left a 1,116-byte block of NUL bytes at the end of `twin-valtest.jsonl`; its fp16 and int8 rows were complete, and pal6 was at 702 of 1,830.
  - The damaged file was set aside, not deleted, and its 4,362 valid lines were kept. The pipeline then resumed and completed: training resumed after epoch 29 and kept best epoch 12, and export and compare were redone.
  - s13's X scoring and a first pooled fit (about 23:47–23:49) ran after the failed resume and before the damaged file was set aside.
    - The X scores are valid: they come from the checkpoint, which the outage didn't touch.
    - The pooled calibration was refitted at 23:54, on complete twins, and that fit replaces the first.
  - The frozen snapshot files still match their sha256 values. The teacher cache's one unreadable line predates the outage: runs on 17 November already logged it.
- **Scoring:**
  - X-94 and X-339 were scored with `score_student.py --variants int8 --manifest-sha256 … --complete` for all six models (v2e's three seeds and v2ex's three). Every run reported complete coverage: 94 of 94 and 339 of 339.
  - Per-image X scores stay in the capture's `derived/` folder. Only aggregates appear here.
  - The pooled calibration row uses #124's fit, with `EVAL_XCAPTURE_DIR` set.

**Primary: X-94** (int8, raw score at 0.5; images flagged per seed):

| Config | Teacher-pass flagged (of 69) | X-94 FPR, mean (min–max) | Band flagged (of 24) | Block flagged (of 1) |
|---|---|---|---|---|
| v2e | 2, 1, 2 | 2.42% (1.45–2.90) | 1, 1, 1 | 0, 0, 0 |
| v2e+X | 2, 1, 2 | 2.42% (1.45–2.90) | 0, 2, 1 | 0, 0, 0 |

**Secondary: Open Images valtest** (int8 means, min–max over seeds):

| Config | A1 recall / FPR @0.5 | A2 | A3 (55) | Pooled calibration gap @0.5 / @0.6 |
|---|---|---|---|---|
| v2e | 85.9% (84.7–86.9) / 9.8% | 90.3% (89.2–91.4) | 47.3% (38.2–61.8) | 1.17 / 1.94 |
| v2e+X | 84.7% (83.2–87.7) / 10.3% | 88.7% (85.4–91.4) | 43.0% (38.2–49.1) | 0.72 / 1.47 |

**Decision rule, applied as pre-registered.**
- **X-94 FPR:** v2e+X's mean equals v2e's (2.42%). The margin is max(1.45, 1.45, 1.45) = 1.45 points, and the gain is 0. **Not met.**
- **A2 non-regression:** v2e+X is 1.6 points lower, within the larger A2 range of 6.0. Met.
- **v2e's passing gates still pass:** pooled calibration passes (0.72 / 1.47). **A2 fails on the mean** (88.7% against 90%), where v2e passes. **Not met.**
- **X capture doesn't win, and v2e+X isn't a phone candidate:** on seed means it fails A1, A2 and A3.

**Reported, not deciding: X-339** (237 teacher-pass, 13 teacher-block):
- **FPR:** v2e 1.69% (1.27–2.11), v2e+X 2.25% (1.69–2.95).
- **Block images flagged:** v2e 7, 7 and 11 of 13 (mean 64%), v2e+X 9, 10 and 11 (mean 77%). Block is under the 20-item line.
- The FPR is 0.56 points higher, about 1.3 images per seed, which is inside the seed ranges. v2e+X flags more block images, but 13 images is too few to read anything into.

**What it means.**
- 71 screened capture rows, about 1% of training and nearly all teacher-pass hard negatives, don't move the student's false positives on the maintainer's feed beyond seed noise. v2e already flags only 1–2 of the 69.
- They don't help Open Images either. The A2 drop stays within the non-regression margin, but the mean falls below the gate because of one seed: v2ex-s11's 85.4% is the lowest of any v2e-recipe seed.
- **This finds no detectable effect, and X-94 had almost no power.**
  - v2e flags 5 teacher-pass images across its 3 seeds, so its mean FPR is 2.42%.
  - To win, v2e+X needed a mean below 2.42 − 1.45 = 0.97%: at most 1 flag across all three seeds.
  - So the test could only have detected a near-perfect result. It doesn't show that capture data can't help.
  - The screen yield is 6% of train-side images (71 of 1,180; 4.7% of all 1,519 captured).
- **Recommendation:**
  - Keep v2e as the reference.
  - **Re-run the X lever only with a primary set that has room to measure a gain:** a later, larger X-test with several hundred teacher-pass images, on which v2e makes enough false positives. Also needed: several times more screened rows, accumulated within retention.
    - The rate is about 20 screened rows a day: 71 over about 3.2 days of capture, judged by file times, which is an assumption. It depends on scrolling and the child screen.
    - At that rate, about 300 rows take roughly two weeks.
    - This is the accumulated-rows route, not the weekly fine-tune, which trains on one week's X-train (about 130–170 rows at this rate).
    - X-94 expires with retention (scoring deadline 16 December), so it can't be the primary set for that run.
  - **One GPU-runnable lever aimed at A3,** the binding gate, is the explicit-head weight. For example, positives balanced against negatives on the training split (7,562 ÷ 286 ≈ 26) instead of 8. Data and resolution are the other known causes.
    - The v2 pre-registration fixed the weight at 8 and said it "won't be tuned on valtest". A3's failure was read on valtest's 55.
    - So changing it needs the supervisor to amend that line, in its own pre-registration, with the weight decided off valtest (for example the 38 Falconsai positives in the pooled-calibration images).
    - pal6 already degraded at weight 8. It's **not pre-registered** here.

## 9. Risks

1. **Resident memory against the 10 MiB line.** Core ML's in-process overhead, and whether palettized weights stay compressed on the A15's Neural Engine, are unknown. The estimate (6 to 20 MiB) straddles the budget. S4 decides. Fallbacks are in section 3.4.
2. **Explicit content can't be measured on licence-clean data.** The `explicit` head only learns to copy Falconsai, and A3 checks only that copy. Falconsai's ~98% explicit accuracy is a model-card figure. A licence-cleared explicit test set would need the maintainer's decision. The gated `deepghs` set stays on the do-not-use list.
3. **Accuracy may fall short of 90% / 15%.** `light`, a full ViT-B at int8, gets 91.8% / 13.2%. A 4 M-parameter CNN distilled from about 7.8k training images may land below that. Mitigations, in order:
   - more teacher-labelled Open Images **train** images (CC BY, unlabelled for our classes, so teacher labels only);
   - 256 px input;
   - `alpha` and crop tuning on the holdout.
4. **Provenance carried into the student.** The teachers' training data is undisclosed (Falconsai, AdamCodd), and both the teachers and the init are ImageNet-pretrained. Section 2.2 explains how to document it. The decision is the maintainer's.
5. **Domain shift.** Open Images is Flickr photos, not feeds. A4 (the X capture set) is the real test, and it doesn't exist yet.
6. **Small regions.** A single 224 px view loses insets and collages (the `vit` default catches 47% of insets). Tiling is a latency trade that S4's numbers will price.
7. **Neural Engine op support.** Hard-swish and squeeze-excite are standard, but placement is only known from the device report. EfficientNet-Lite0 is the fallback.
8. **Video coverage.** One frame per segment is below the checkpoint's sampler. Section 4 has the offline check.
9. **Host stability (outside this task, flagged).** On 10 November the WSL VM was stopped from the Windows side three times. Each was an orderly shutdown; the journal shows no OOM.

   | When (local) | Cause, from the Windows System log |
   |---|---|
   | 14:27 to 22:25 | Windows Update began installing WSL 3.0.5.0 and disabled the WSL service (event 7040). The install failed (`0x8024200B`), and the VM stayed down until the PC restarted. |
   | 22:29 to 22:52 | A PC restart from the Start menu by the signed-in user (event 1074, `RuntimeBroker.exe`) |
   | 22:57 to 22:58 | Windows Update installed WSL 3.0.5.0 successfully (event 19) |

   Each time the live checkpoint containers came back by themselves (`unless-stopped`), but only once WSL was running again: the first outage left the phone filter's backend down for about 8 hours. Consider pausing automatic WSL updates on the PC that serves the phone.

## 10. Verified, assumed and unverified

- **Verified in this session:**
  - Hugging Face API metadata and revisions for all eight candidates;
  - the Apple sample-code licence text for `ml-cvnets` and `ml-mobileone`;
  - the ImageNet terms as reproduced by Hugging Face;
  - coremltools 9.0 install, conversion, compression and save on Linux;
  - the `vit` and `light` baseline rows, reproduced exactly;
  - the dry run in section 7;
  - the Windows event log entries in risk 9.
- **Assumed:** that timm's published parameter and MAC figures are accurate (the parameter counts were spot-checked by building the models).
- **Unverified:**
  - every iPhone figure;
  - whether palettized weights stay compressed on the Neural Engine;
  - the compiled `.mlmodelc` size;
  - Apple patents on MobileOne or MobileViT;
  - the legal effect of ImageNet terms on trained weights;
  - the provenance of the teachers' training data.
