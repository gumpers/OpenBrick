# X media refinement

This report records the evidence for the X checkpoint changes in this branch.

## What the retained data can prove

No labelled X capture was present in the checkout, the live cache, or the workspace data. The live cache stores only hashed keys and verdict numbers, so it cannot reconstruct the image that caused a block. Public X syndication requests did not return usable media.

The available labelled set is the existing Open Images validation and test set. It contains 1,830 images. It includes normal people, context scenes, swimwear, underwear, sexualised content and art nudes. It does not represent X avatars, profile banners, emoji, UI assets, memes, text screenshots or X video thumbnails.

On the 1,829 rows with scores from the saved `vit` ensemble, excluding review labels, the current threshold gives 257 true positives, 162 false positives, 11 false negatives and 1,037 true negatives. Precision is 61.3%. Recall is 95.9%. The false-positive rate is 13.5%.

Those scores describe the classifier. They do not describe X traffic. The candidate keeps the threshold and model unchanged, so its image scores on this set are the same. The candidate accuracy result on this set is therefore also 61.3% precision, 95.9% recall and 13.5% false-positive rate. The accuracy change comes from routing known non-post assets around the classifier. The retained set has no such assets, so it cannot show that routing change as an image precision change.

## What changed

`checkpoint/media.py` recognises known X non-post paths:

- `/profile_images/`
- `/profile_banners/`
- `/emoji/`
- `/hashflags/`

The addon streams those responses without buffering or classification. `/media/` photos, text screenshots, memes, card images and video thumbnail paths remain candidates. Unknown image and octet-stream paths remain candidates so a new X media path does not silently bypass the filter. User-uploaded explicit content in avatars or profile banners also bypasses classification.

Image verdict keys now hash the complete body and share across URL variants. Video range keys remain URL-scoped because the byte offset and decoding context affect the result. The checkpoint still does not store media bytes.

The classifier warms each loaded backbone with one small probe image before it accepts requests. The request semaphore still bounds concurrent inference, and the checkpoint runs the blocking classifier call in a worker thread.

## Video false positives

The maintainer reproduced a clean-video false positive on Wi-Fi. The video played for several seconds, then a later segment was blocked. Live logs show that later requests were often stopped by a sticky media flag rather than a fresh classifier decision.

The candidate changes only the X video path. A video segment must produce two positive segment verdicts within 30 seconds before the checkpoint blocks a segment. The same segment repeated from the verdict cache counts once. A positive X thumbnail still stores immediate evidence and preblocks its linked video. Instagram byte-range behavior keeps its previous policy.

On the saved Open Images clip and segment variants, the single-positive rule gives 257 true positives, 41 false positives, 9 false negatives and 227 true negatives. Precision is 86.2%. Recall is 96.6%. The two-positive rule gives 256 true positives, 37 false positives, 10 false negatives and 231 true negatives. Precision is 87.4%. Recall is 96.2%. The false-positive rate falls from 15.3% to 13.8%. The set contains generated video variants of Open Images pictures, not X captures.

Blocked images now return a 320 by 180 neutral PNG tile with a stable intrinsic size. The response remains a successful image response, so X can keep the media slot in the feed. Videos and undecodable bodies keep their existing 403 or configured pass behavior.

## Measurements

The live GPU classifier was measured from the checkpoint's internal network namespace with 40 benchmark images and three timed repeats per image after a warm-up. The run completed 120 requests at p50 120 ms and p95 130 ms. The host load was 0.97 on 16 logical CPUs. The run measured classifier HTTP time only.

The live checkpoint metrics contain 295 successful classifier calls. Their histogram bounds place p50 at or below 500 ms and p95 at or below 5 seconds. The current metrics do not record a separate Tailscale hop or mitmproxy processing timer, so this branch does not claim those values.

The benchmark needed for a real phone report is:

1. The maintainer scrolls the X app on the iPhone through the tailnet with the checkpoint enabled.
2. The checkpoint records the phone request timestamp, upstream response timestamp, classifier start and classifier end. It records only fixed labels and timings.
3. A phone-side stopwatch or a short screen recording supplies the user-visible scroll latency.

The code and test corpus for that run use `tests/eval/x_request_eval.py`. The manifest contains local file names, CDN paths, content types, categories and `should_block` labels. The script writes scores and timings, never URLs or media bytes.

## Validation

The focused addon test reproduces the old avatar false positive with a high classifier score. It now passes because the avatar streams without a classifier call. A post image still reaches the classifier and returns the blocked placeholder.

The repository test run passes 75 tests, with 19 skips for dependencies unavailable on the host. The checkpoint image test passes four addon tests. The classifier image test passes the startup warm-up test. The internal integration run passes all checks, including classifier outage behavior, video thumbnail flags, byte ranges, admin access and privacy checks.

Accuracy and tailnet-hop latency remain open until the maintainer supplies on-phone observations and a labelled X sample set. The phone check belongs in this thread.
