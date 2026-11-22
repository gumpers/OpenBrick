# X evaluation capture

Status: approved by the maintainer on 17 November 2026. Off by default.

The on-device student is measured on Open Images, which isn't what X shows. The capture keeps a bounded sample of the X post images the checkpoint already classifies, so the student can be evaluated and calibrated on real feed media.

## Instagram images (approved 17 November 2026)

The maintainer approved capturing Instagram **images** under exactly the X rules ("yes", 17 November 2026). Instagram video frames are not approved and are never captured.

- **What's captured.** Instagram images the checkpoint already classified, and only when all of these hold (`media.instagram_capture_allowed`, `media.still_image_signature`):
  - the host is `*.cdninstagram.com`, or `*.fbcdn.net` with a `/v/t51.` path;
  - the asset class is a post-image class: `/t51.2885-15/` or `/t51.29350-15/`. This is an allowlist, so it fails closed when Meta adds classes. Profile pictures (`t51.2885-19`, `t51.82787-19`), reel covers (`t51.71878-15`, an image from video) and Facebook or Messenger assets (`t39.*`, `t1.*`) are never captured;
  - the response is labelled `image/*` **and** its bytes really are a still JPEG, PNG or WebP. GIF, animated WebP, APNG, mislabelled bodies and anything labelled otherwise are never captured.
- **Switch.** Instagram capture runs only with `XCAPTURE_INSTAGRAM=1`, in addition to `XCAPTURE_DIR`. `docker-compose.xcapture.yml` sets it, so `scripts/xcapture.sh on` turns X and Instagram capture on together, and `off` turns both off. Rebuilding the checkpoint from main alone never turns it on.
- **Scope (the maintainer, 17 November 2026, "yes everything saved instagram"):** feed posts, story images and DM photos. Video frames are not included.
- **DM privacy:** DM photos are other people's private images. Nothing may log or report a file name, URL, sender or thread identifier, or any per-image detail. Reports carry totals only, as for X. The checkpoint enforces this for its own block log: no block, on any platform, ever logs a URL, only a hashed `ref`.
- **Every Instagram row is `kind: "post"`.**
- **DMs and stories:** Instagram DM photos and story images use the same post classes, so they can't be told apart here. Whether they belong in the approval is the maintainer's call; until then they're treated as images under the same rules.
- **`source` field.** Each new index row carries `source`: `"x"` or `"instagram"`; any other value is stored as `null`. Rows written before the field existed are X.
- **Training side** (the On iPhone thread's xdata):
  - rows with a null or unknown source are excluded from training and from both test splits (fail closed);
  - each source has its own frozen test split by sha256, never trained on;
  - teacher labels only, aggregate-only reports;
  - child exclusions fail closed.
- **Unchanged for both sources:** the folder, marker, caps, free-disk floor, 30-day retention (derived data expires with its image) and the 0600/0700 modes.

## the maintainer's conditions, and where each is enforced

| Condition | Where |
|---|---|
| Stored only on `development-pc`, outside every git checkout, in a private folder | `scripts/xcapture.sh` uses `~/.local/share/openbrick/still-xcapture` (mode 0700) and refuses a folder inside a checkout. Files are 0600, owned by the host user (`XCAPTURE_OWNER`). |
| Deleted after **30 days** (the maintainer, 17 November 2026; 7 at first) by a scheduled job, with a count-only log. Every per-image derivative (teacher labels, split rows, scores) lives in the capture folder and goes with its image | `scripts/xcapture_retention.py` runs from `still-xcapture-retention.timer` (hourly, catching up after downtime). It refuses `--days` above 30 and logs one line of counts per run to `~/.local/state/still/xcapture-retention.log`. |
| No human review | Nothing in this PR shows, lists or logs an image, file name or hash. The evaluation tool (a follow-up PR) will label from the teacher (the checkpoint's `vit` score), exclude and count ambiguous items, and output aggregate metrics only. |
| Opt-in, off by default, with a clear switch | Capture runs only when `XCAPTURE_DIR` is set, which only `docker-compose.xcapture.yml` does. `scripts/xcapture.sh on` and `off` recreate the checkpoint with or without it. `status` shows the state. |
| Training only with the maintainer's separate approval (given 17 November 2026) | Every capture folder holds a `.still-xcapture` marker. `split.py` and `train.py` refuse it unless `STILL_XCAPTURE_TRAINING_APPROVED=yes`, which is set only in the training units' environment. A frozen 20% X-test (by hash) is never trained on. Instagram images, approved the same day under the same rules, have their own IG-test. No capture image trains until the child-screen amendment is merged. `train.py` checks every capture image against the index (source and kind), the split and the child screen (`tests/eval/student/xcapture_guard.py`; see `docs/ON-DEVICE-MODEL.md`, "Instagram data"). |

## What is captured

Only `pbs.twimg.com` post images and video thumbnails that the checkpoint has already classified: the same candidates it buffers. Avatars, banners, emoji, video segments and Instagram are never captured. Each item is one file named by its SHA-256 (stored once), plus one index line: hash, file, content type, size, `captured_at`, and the checkpoint's score and explicit flag. There is **no URL, path, account or client address**.

Capture stops at 20,000 items or 10 GiB, and below 50 GiB of free disk (checked before every write). It doesn't rotate; retention frees space as items age out. Each index row also records the checkpoint's device id and whether the image was a video thumbnail or a post image, so evaluation can separate the iPhone app's traffic from a desktop browser's.

## It can't affect filtering

The capture runs off the request path. `addon.py` hands the image to `xcapture.Capture.offer`, which copies the item into a bounded queue and returns. A full queue drops the item and counts it. A background thread does all disk work, and every error is swallowed and counted. `tests/test_xcapture_addon.py`, run in the checkpoint image, checks that the response and verdict are byte-identical with capture off, on, broken, unwritable, out of disk and saturated.

## Commands (on the PC, from `Server/MediaCheckpoint`)

```bash
scripts/xcapture.sh install-retention    # once: hourly 30-day retention timer
scripts/xcapture.sh on                   # recreates the checkpoint with the capture override
scripts/xcapture.sh status               # on/off, items, bytes, cap, oldest age, last retention run
scripts/xcapture.sh off                  # recreates it without; data is left to retention
scripts/xcapture.sh purge --yes          # delete everything now (capture must be off)
```

`on` and `off` recreate the live checkpoint container: a short restart. They follow the checkpoint deploy procedure: keep a rollback, then check healthz, the Desktop probe and an upstream 200 afterwards.
