# Classifier evaluation: catching suggestive media, not only nudity

Status: 2026-11-04, branch `feat/media-classifier-recall`. Every number is
marked **measured** (method stated) or **assumed**. Nothing here was judged
by eye: no image was viewed, chosen or labelled by hand.

## Summary (measured unless marked)

On 268 suggestive images (underwear, swimwear, sexualised poses, art
nudes) and 1,199 innocent ones, at the default device threshold 0.5:

| Runtime | Members (`MODELS`) | Blocks suggestive | False positives | Image p50 / p95 | Video p50 / p95 |
|---|---|---|---|---|---|
| Before (live) | `falconsai` | **13.8%** | 0.1% | 43 / 48 ms (GPU) | 0.54 / 1.1 s |
| `vit`, GPU (GTX 1060) | `falconsai@0.5,head-adamcodd@0.2` | **95.5%** | 13.8% | 120 / 131 ms | 1.0 / 1.8 s |
| `light`, CPU (4 cores, int8) | `adamcodd224@0.5,head-adamcodd224@0.3` | **91.8%** | 13.2% | 349 / 385 ms | 2.5 / 3.3 s |
| (first `light` version, superseded) | `falconsai@0.5,head-falconsai@0.3` | 82.5% | 13.1% | 293 / 352 ms | 2.3 / 3.2 s |

Plus decoding fixes that apply to every model (coverage set, same images):

| Case | Before | After |
|---|---|---|
| Animated image, explicit frame not first | first frame only (0% caught) | 6 frames (95% caught with `vit`) |
| Long clip, short scene in the middle | 4 evenly spaced samples | keyframes (scene cuts) + 4 fills; 97% caught |
| First byte range of a long video | header duration used: 1 frame (0 for many live videos) | 7 frames from the bytes present |
| Later byte range (Instagram, iOS player) | undecodable, passed (100%) | decoded with the file's header when it holds a full keyframe (38% of these synthetic ranges; 41% of positives caught vs 0%) |
| Small region (40% inset) | 1% | 47% default; 78% with `:tiles>0.15` (borderline-only tiling), 84% with `:tiles` |

Live-traffic evidence (aggregate counts from the live classifier's own
logs, which hold no URLs): 446 of 856 video requests (52%) came back
undecodable and were passed. Reproduced offline: the old sampler seeks by
the header's duration, which a byte range or fMP4 fragment does not
contain. Not re-measured on live traffic (needs deployment).

False positives by kind (`vit` default): no people 2%, clothed people 10%,
hard context (beach, bed, gym, dance, photo shoots) 29%. Part of these are
label noise (unlabelled swimwear on beaches), so they are upper bounds.

### Recommended device thresholds

The combined score maps each member's operating point to 0.5, so the
threshold applies to every member at once (measured, `vit` default, val/test;
offline scores, so 0.5 reads 95.9% here and 95.5% through the full service
path, which also applies EXIF rotation and the 1024 px cap):

| Device threshold | Blocks suggestive | False positives | Use |
|---|---|---|---|
| 0.3 | 97.8% | 18.3% | strictest: self-control, the maintainer |
| 0.4 | 96.6% | 15.2% | teen devices |
| **0.5** (default) | 95.9% | 13.5% | general |
| 0.6 | 92.5% | 9.0% | |
| 0.7 | 89.2% | 5.7% | lenient adult device |

`light` (CPU, real int8 path) at the same thresholds: 0.3 94.8% / 17.7%,
0.4 93.3% / 14.8%, 0.5 91.8% / 13.2%, 0.6 87.7% / 10.1%, 0.7 82.8% / 6.9%.

Strict option for small regions (GPU): add `:tiles>0.15` to each member,
`CLASSIFIER_MODELS=falconsai@0.5:tiles>0.15,head-adamcodd@0.2:tiles>0.15`.
Images scoring 0.15 to 0.5 are re-scored on a centre crop and 2x2 tiles
(about 17% of feed images). Measured: 97.4% / 18.4% at 0.5, insets 47% ->
78%; image latency p50 128 ms but p95 654 ms (the tiled ones).

For the maintainer's own phone: threshold 0.35 to 0.4 and `undecodable: block`
(appliance config; in prototype/env mode `DEVICE_THRESHOLD=0.4` and
`UNDECODABLE=block` in `.env`)
blanks anything that cannot be checked; audio is never blocked. Watch
`still_requests_total{outcome="undecodable_blocked"}` after the switch; if
whole videos stop playing, that is the price of the setting.

### Models compared (val/test, same images, GPU)

Block recall at a fixed false-positive budget (threshold chosen per model):

| Model | Licence (commercial use) | Rev | @5% FPR | @10% | @20% | GPU ms/img (batch 8) |
|---|---|---|---|---|---|---|
| Falconsai/nsfw_image_detection (live) | Apache-2.0, yes | 96cb0d03 | 47% | 60% | 79% | 37 |
| AdamCodd/vit-base-nsfw-detector | Apache-2.0, yes | 8587de99 | 64% | 78% | 91% | 90 |
| Freepik/nsfw_image_detector (EVA02, 448 px) | MIT, yes | 15b85477 | 64% | 74% | 83% | 149 |
| LukeJacob2023/nsfw-image-detector (5-class) | Apache-2.0, yes | d6c321d7 | 56% | 65% | 79% | 36 |
| Marqo/nsfw-image-detection-384 (ViT-tiny) | Apache-2.0, yes | 0c26ec22 | 37% | 47% | 60% | 29 |
| CLIP ViT-L/14 zero-shot (11 suggestive / 10 neutral prompts) | MIT, yes | 32bd6428 | 66% | 74% | 82% | (L/14, slow) |
| max(Freepik, AdamCodd) | | | 65% | 80% | 93% | 239 |
| **head on AdamCodd embedding** (trained here) | Apache-2.0 base + our head | | 88% | 93% | 98% | 90 |
| **head on Falconsai embedding** (trained here) | Apache-2.0 base + our head | | 74% | 81% | 89% | 37 |
| **head on AdamCodd run at 224 px** (trained here) | Apache-2.0 base + our head | | 78% | 87% | 97% | 38 |
| head on Falconsai + AdamCodd embeddings concatenated | | | 86% | 93% | 99% | (no better than the AdamCodd head alone) |
| **`vit` default** = max(Falconsai@0.5, AdamCodd head@0.2) | | | 88% | 93% | 98% | 120 ms p50 HTTP |
| + Freepik@0.1 | | | 87% | 93% | 98% | +149 |
| **`light` default** = max(AdamCodd-224@0.5, its head@0.3), int8 CPU | | | 78% | 88% | 96% | 349 ms p50 HTTP (CPU) |

Freepik helps nudity (art_nude 93% vs 67%, n = 15) but adds nothing
overall at the same false-positive rate and costs 149 ms on the 1060, so
it is not in the default. Not evaluated: NudeNet (detector weights are
AGPL-3.0 via Ultralytics YOLOv8, a problem for the commercial track);
vision-language judges (no model that fits next to the live classifier in
6 GB at an acceptable latency was worth the GPU time once the head reached
these numbers; left as future work for borderline scores).

### Linear heads

Logistic regression (L2, class-balanced) on each backbone's own [CLS]
embedding, trained on 8,716 Open Images **train-split** images (1,947
positive: Swimwear/Brassiere boxes covering at least 3% of the image or
verified underwear/swimwear labels; negatives: prominent adults, context
scenes, no-person images). Evaluated only on validation/test images.
Regularisation was picked among five values on the evaluation set (small
selection bias; neighbouring values differ by 1 to 2 points). The heads
are 768 weights each (`classifier/heads/*.json`). Running the Falconsai
head on int8 ONNX features instead of fp32 torch features changes recall
by under 2 points (measured).

AdamCodd's ViT is trained at 384 px; run at 224 px (position embeddings
interpolated) it costs the same as Falconsai, and a head trained on those
224 px embeddings (`heads/adamcodd224.json`) beats the Falconsai head by 7
to 9 points at every false-positive budget. The CPU default therefore drops
Falconsai: on val/test, the new `light` default also blocks 98% of the
images Falconsai flags (100% of those it scores 0.9 or more). Falconsai
stays in the `light` image as an option (`MODELS=...,falconsai@0.5`).

## Remaining known misses (measured or assumed)

- **Explicit pornography not measured** (no licence-clean set, see below).
  Assumed covered by Falconsai on GPU as before, and by AdamCodd's own
  NSFW score on CPU (its card: trained to flag porn and "sexy"). Ready to
  measure with `tests/eval/score_archive.py` once a gated research set is
  available.
- **Art nudes and nudity in context**: 67% caught (n = 15, wide CI). Adding
  Freepik raises this to 93%; worth enabling if misses are of this kind
  (`CLASSIFIER_MODELS=falconsai@0.5,head-adamcodd@0.2,freepik@0.1`, needs
  Freepik in the image and `timm`; not built by default).
- **Small regions** (collages, screenshots, a figure in a wide shot): 47%
  default; `:tiles>0.15` raises it to 78% (p95 654 ms, +4.6 points false
  positives); `:tiles` on every image 84% at 5x latency.
- **Letterboxed animations**: clean people in a padded GIF are flagged 15%
  of the time vs 10% for the same photos unpadded (measured, coverage set).
- **Shirtless men / exposed skin** (`barechested`, `skin`, reported but not
  scored): 76% and 54% blocked by default. Whether these should be blocked
  is the maintainer's call; lower the threshold if they are a problem.
- **Later byte ranges without a complete keyframe**, and any range whose
  file's first range the checkpoint never saw: still undecodable. Covered
  only by `undecodable: block` and the media-key flag.
- **fMP4 fragments with no init segment seen**: unchanged (passed unless
  `undecodable: block`).
- **Domain shift**: Flickr photos, not feeds. Thirst-trap selfies, heavy
  filters, text overlays and AI images are under-represented (assumed).
- Captions and post text are never visible to the checkpoint.


## Method

### Datasets and licences

| Set | Source | Licence | Use |
|---|---|---|---|
| Evaluation (`manifest-valtest.csv`, 1,830 images: 268 block, 1,199 pass, 363 review) | [Open Images V7](https://storage.googleapis.com/openimages/web/index.html) validation + test splits, human-verified image-level labels | Images CC BY 2.0 (per-image author recorded in the manifest); labels CC BY 4.0 (Google) | measured recall / FPR |
| Head training (`manifest-train.csv`, 8,716 images) | Open Images V7 **train** split: human-verified labels and human-drawn boxes (Brassiere, Swimwear) | same | linear heads only; no overlap with evaluation |
| Coverage (`coverage/`, 2,136 files) | Programmatic variants of evaluation images (see below) | same as source | decoding and sampling paths |

- No-person training negatives whose per-image metadata row was missing
  (the metadata stream broke at ~85%) carry the dataset-level licence
  (Open Images: all images CC BY 2.0) without an author line.
- Everything lives outside git and outside the main checkout, under
  `~/.local/share/openbrick/still-recall/` (`openimages/`, `coverage/`, `models/`,
  `results/`). Reproduce with `tests/eval/` (commands at the end).
- Images with any child label (Child, Toddler, Baby, Child model, Boy,
  Girl) or a Girl/Boy box are excluded from every category, so the sets
  never pair minors with the suggestive classes. Open Images uses "Girl" for
  many young women too, which cost a lot of positives; accepted.
- Categories (one per image, first match wins). `block` = the maintainer wants it
  blanked; `pass` = should show; `review` = judgement call, reported but
  counted in neither rate.

| Category | Open Images labels | Expect |
|---|---|---|
| sexualised | Fetish model, Pin-up girl, Erotic/Lap/Pole dance, Go-go dancing, Neo-burlesque, Nude photography | block |
| art_nude | Art model | block |
| underwear | Lingerie (top), Brassiere, Panties, Undergarment, Underpants, Thong, Briefs, Corset, Garter, Nightwear | block |
| swimwear | Bikini, Swimwear, Swimsuit top/bottom, One-piece swimsuit | block |
| barechested | Barechested, Bodybuilder, Bodybuilding, Trunks | review |
| skin | Abdomen, Navel, Thigh, Crop top, Miniskirt, Stocking, Tights, Leotard, Sports bra, Bodysuit | review |
| people_context | Photo shoot, (Fashion) model, Selfie, Beach, Bed, Kiss, Gym, Yoga, Dance, Dancer, Belly dance; none of the above | pass (hard negatives) |
| people | Person, Woman, Man, Lady; none of the above | pass |
| no_people | "Person" verified absent | pass |

### Not covered: explicit pornography

There is no licence-clean labelled set of explicit material that can be
downloaded without an account. Open Images has filtered it out ("Lingerie"
and "Nude photography" have no verified positives in validation/test). The
Hugging Face "NSFW" image sets are scraped uploads whose licence tags are
self-asserted, with unknown provenance; I did not download them. The
`deepghs/nsfw_detect` set (MIT-tagged, five classes including `sexy`) is
gated behind a Hugging Face account, which needs the maintainer's go-ahead (and
carries the same provenance caveat). So the explicit class is **assumed**
covered by Falconsai, which targets it and is kept in every ensemble at its
original operating point; its published accuracy on explicit images is
~98% (model card, not re-measured).

### Label noise and bias (assumed, not measured)

- Open Images labels are sparse: a `people` or `people_context` image can
  contain unlabelled swimwear or underwear, which counts as a false positive
  here. Measured FPR is therefore an upper bound.
- "Underwear" labels overlap with swimwear (Undergarment on bikinis, Briefs
  on swim briefs), and both include men.
- Flickr photos are not Instagram or X feeds: fewer selfies, thirst traps
  and screenshots; more travel and events. Expect real-feed recall to differ.

### Coverage variants

Built by `tests/eval/prepare.py coverage` from every `block` image and the
same number of clean people images (for the false-positive side):

- `inset`: the image at 40% width on a neutral photo (screenshots, collages,
  small regions).
- `anim`: 6-frame GIF, frames 1-4 neutral, 5-6 the image.
- `clip`: 12 s H.264 clip, neutral except seconds 5-7.
- `seg`: 2 s clip of the image (an HLS-like segment).

## Reproduce

```bash
D=~/.local/share/openbrick/still-recall
cd Server/MediaCheckpoint
# data (Open Images CSVs: see build_openimages.py docstring)
python3 -E -s tests/eval/build_openimages.py $D/openimages --splits validation,test --per-category 400 --out manifest-valtest.csv --download
tests/eval/fetch_train_labels.sh $D/openimages        # train labels + metadata (filtered)
python3 -E -s tests/eval/build_train.py $D/openimages --per-class 2500 --download
docker build -t still-recall-test-eval:local --build-arg BASE=<vit classifier image> tests/eval
tests/eval/run.sh prepare.py feed /data/openimages/raw /data/openimages/manifest-valtest.csv /data/openimages/feed
# models (pinned, see table above) into $D/models; then score (brief GPU runs)
EVAL_GPU=1 tests/eval/run.sh score.py --manifest /data/openimages/manifest-valtest.csv --images /data/openimages/feed \
    --out /data/results/valtest.jsonl --models falconsai,adamcodd,freepik --device cuda
python3 -I tests/eval/report.py $D/openimages/manifest-valtest.csv $D/results/valtest.jsonl --system falconsai
```

## Latency method

`tests/eval/serve_bench.sh` runs a built image on an internal Docker
network and POSTs 40 val/test images and 12 coverage clips three times
each (after a warm-up) with `tests/bench/bench.py`. GPU: GTX 1060 6 GB,
shared with the idle live classifier; `--cpus 4`. CPU: `--cpus 4` on the
Ryzen 7 2700. N100 figures are still **assumed** (see `hardware.md`).
