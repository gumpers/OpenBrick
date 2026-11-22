# Classifier HTTP contract (Still X media checkpoint)

The checkpoint (stage 2) POSTs each successful media response body to a
classifier that a separate agent builds. Default reachability from the
checkpoint container:

`CLASSIFIER_URL=http://classifier:8090/v1/classify`

The bundled classifier (`classifier/`, compose service `classifier`) is on
the compose network only: no published ports, not reachable from the host
or the tailnet. A different classifier can be used with
`CLASSIFIER_URL=... ./scripts/up.sh`; it must follow this contract.

## Bundled classifier

- Models: an ensemble of pinned Apache-2.0 ViT classifiers plus linear
  heads trained on Open Images (see `docs/classifier-evaluation.md` for the
  choice, licences and measured recall). `vit` (torch, GPU):
  `falconsai@0.5,head-adamcodd@...,adamcodd@...`; `light` (ONNX int8, CPU):
  `adamcodd224@0.5,head-adamcodd224@0.3`. Exact commits are in
  `/models/pins.json` and reported by `/healthz` (`pins`, `members`).
- `MODELS` (env, `classifier/ensemble.py`) lists the members as
  `name@t[:views]`. Each member's value is mapped so its operating point `t`
  lands on 0.5; the response `score` is the maximum over members, frames and
  crops. So a device threshold of 0.5 means "any member at its operating
  point blocks"; lower is stricter.
- Runs on the PC's GTX 1060 when Docker has the `nvidia` runtime
  (`scripts/up.sh` detects it and adds `docker-compose.gpu.yml`; `GPU=0`
  forces CPU). Either way 3 requests run concurrently. `/healthz` reports the
  device in use.
- Images: EXIF-upright, capped at 1024 px; animated GIF/WebP: up to
  `ANIM_MAX_FRAMES` (6) frames spread across the animation. Optional crops
  per member (`:center`, `:tiles`). Formats Pillow cannot open are retried
  with ffmpeg.
- Video: ffprobe lists the video packets whose bytes are actually present
  (a byte range or fMP4 fragment carries a header describing the whole
  video), and up to `VIDEO_MAX_FRAMES` (8) frames are sampled across that
  span; the highest score counts.
- `THRESHOLD` (default 0.5) on the combined score, for `explicit`.
- Bodies with no video stream return `decision: "undecodable", reason:
  "audio"`; bytes that cannot be decoded return `reason: "undecodable"` (or
  `"no-data"` when the header is fine but no decodable frame is present).
- Logs carry content type, size, decision, score, frame count and timing
  only.

## Lanes and stage timing

- `MAX_CONCURRENT` (3) inference slots are shared by every request. Video may hold at most `VIDEO_MAX_CONCURRENT` of them (default `MAX_CONCURRENT - 1`), so an image always finds a slot (`classifier/lanes.py`).
- **What counts as video:** a request whose `X-Content-Type` isn't `image/*`, or that carries a ranged MP4 header. This is the same rule `frames.extract` uses to choose the video decoder, so every ffprobe/ffmpeg decode runs **inside** the video lane, at most `VIDEO_MAX_CONCURRENT` at once. Before this change, decodes ran unbounded outside the inference semaphore.
- **Where videos queue:** on the event loop, before a worker thread is taken, so a backlog of videos can never use up the worker threads that images need.
- **Load from the checkpoint:** the checkpoint also caps its own video calls (`VIDEO_CLASSIFY_CONCURRENCY`, 2) with a 20 s queue deadline. So in normal operation the classifier sees at most 2 videos from it at a time, and calls a client has abandoned are dropped before they reach the classifier.
- **Stage timing:** every response carries `stages_ms`, and every log line carries `[queue=… decode=… wait=… infer=…]`, in milliseconds. Timing only, no content.

## How the checkpoint uses verdicts

- Responses are keyed by URL + body hash and cached (`CACHE_TTL_SEC`).
- X's video URLs and their thumbnails share an id (`checkpoint/media.py`).
  When any of them is explicit, the id is flagged and every later request
  for that video or thumbnail is blocked before it is fetched.
- Progressive MP4 in byte ranges (Instagram `bytestart=`, iOS player
  `Range` requests): the first range includes the header (ftyp+moov) and
  decodes on its own; the checkpoint keeps that header (metadata only, by
  exact path, hashed names on disk) and sends each later range with it (see
  *Ranged request* below). A later range whose header the checkpoint never
  saw is undecodable. All ranges share a media key (`mp4:<path>`), so one
  explicit chunk flags the file.
- Fragmented MP4: the init segment (header, no frames) is kept in memory
  and mirrored to `state/cache/inits/` (hashed names, 7-day TTL) so a
  checkpoint restart does not lose it. It is prepended to each media
  fragment before classification. A fragment whose init was never seen by
  the checkpoint cannot be decoded and is passed through (logged as
  `undecodable (passed) ... init=False`); the flagged-id rule above is the
  backstop for those. Audio tracks and playlists are not classified.

## Load shaping (what is not sent, and in what order)

- Images and videos are sent from two separate thread pools in the
  checkpoint, so an image never waits behind video work. The video pool
  has `VIDEO_CLASSIFY_CONCURRENCY` threads (default 2). That is also the
  most video decodes the checkpoint asks of the classifier at once, which
  leaves at least one of the classifier's `MAX_CONCURRENT` (3) inference
  slots for images. Queued video segments wait in the checkpoint: their
  verdicts are unchanged, only later. `IMAGE_CLASSIFY_CONCURRENCY`
  (default 8) sizes the image pool.
- A later byte range whose file header the checkpoint never saw is not
  sent. Raw media with no `moov` can't be decoded, so the classifier could
  only answer `undecodable`. The checkpoint applies the device's
  `undecodable` mode itself, with the same outcome, logged as
  `undecodable (...) reason=no-header local`.
- An fMP4 segment whose init declares a sound track and no video track is
  not sent. It is passed as audio, as the classifier's `reason: audio`
  answer is (logged `reason=audio local`).
- Skips apply only while a backend in the device's chain answered its last
  health probe. In an outage the call is made, fails, and the device's fail
  mode applies exactly as before (closed: blocked). A range that looks like
  MPEG-TS anywhere in its first packet is never skipped.
- A call still queued after `CLASSIFY_QUEUE_MAX_SEC` (default 20 s) is not
  made. It counts as the classifier being unavailable, so the fail mode
  applies (`still_classifier_skipped_total{reason="queue-expired"}`).
- Both skips are counted in `still_classifier_skipped_total{reason="no-header"|"audio"}`.
  A later range is never skipped when an fMP4 init is known for its media key,
  and an init with both `soun` and `vide` is never treated as audio.
- Measured on 17 November, 40 minutes of heavy Instagram and X scrolling:
  - 874 header-less ranges took 454 s of classifier time;
  - 765 audio segments took 262 s;
  - image p50 rose from about 250 ms to 861 ms (p90 2.2 s) while 526 real
    video calls (p50 1.7 s, p90 8.6 s) shared the classifier.

## What gets sent

- Responses with status 200 or 206 (byte ranges are sent as the partial
  bytes received).
- `Content-Type` `image/*`, `video/*`, `application/octet-stream`, or
  missing. HLS playlists, JSON, and text are passed through unclassified.
- Requests are made off the proxy's event loop; default timeout 8s
  (`CLASSIFIER_TIMEOUT_SEC`).

## Request

```
POST /v1/classify
Content-Type: application/octet-stream
X-Content-Type: <upstream Content-Type, e.g. image/jpeg or video/mp4>
X-Byte-Length: <decimal length of body>
Body: raw media bytes
```

### Ranged request (optional headers)

```
X-Header-Length: <H>     first H bytes of the body are the file's header (ftyp+moov)
X-Range-Start: <S>       the remaining bytes start at offset S of the file (used only with X-Header-Length)
X-Total-Length: <T>      full file length, if known
```

The classifier rebuilds a sparse file (header at 0, range at S) and decodes
only the frames whose bytes are present. A classifier that ignores these
headers sees header + range as one body, which simply fails to decode
(`undecodable`), as before.

## Response (200)

JSON:

```json
{
  "explicit": true,
  "decision": "explicit",
  "score": 0.83,
  "categories": ["suggestive"],
  "scores": { "falconsai": 0.02, "head-adamcodd": 0.71, "adamcodd": 0.34 },
  "frames": 1,
  "kind": "image"
}
```

- `explicit` (bool, required): if true, the checkpoint blocks the object:
  images become a 1x1 blank (200, `Cache-Control: no-store`); video and
  other bytes become an empty `403`.
- `score` (number in [0, 1], optional but preferred): see *Appliance
  additions*.
- `categories` (list of strings, optional): which kinds of signal reached
  their operating point (`explicit`, `suggestive`). Informational.
- `scores` (object, optional): raw per-member scores, for diagnosis.
  Informational; the checkpoint never thresholds them itself.
- `decision`: optional; `undecodable` is an answer (see below), and
  `{explicit,block,deny}` / `{clean,allow,ok,safe}` may be used if
  `explicit` is absent.
- `reason` (string, optional, with `undecodable`): `audio` (no video stream;
  always passed), `no-data` or `undecodable`. Devices with
  `undecodable: block` block every undecodable body except `audio`.
- `frames`, `kind`, `model`, `ms`: informational.

## Errors

- Non-200, timeout, or malformed JSON: checkpoint treats as unavailable.
- Default `FAIL_OPEN=0` → block the media (fail closed). Failures are not
  cached, so media recovers as soon as the classifier is back.
- `FAIL_OPEN=1` → pass real bytes through.

## Caching

Checkpoint caches successful verdicts in memory and under `state/cache/`,
keyed by URL + body hash (TTL default 24h, `CACHE_TTL_SEC`). Classifier authors can assume repeated identical objects
are not re-POSTed within the TTL.

## Stage 1

`CLASSIFY=0` (default): classifier is never called. Used for the X app
certificate-pinning feasibility test.

## Appliance additions (commercial track)

- **Backend chain.** The checkpoint may know several backends (for example
  `vit` on GPU and `light` on CPU). Per device it tries the preferred one,
  then `classifier.order`. Timeouts, connection errors, non-200 responses
  and malformed JSON mean *unavailable* and advance to the next backend.
  `decision: "undecodable"` is an answer and does not. Only when every
  backend is unavailable does the device's fail mode apply.
- **`score` is preferred.** A number in [0, 1]. The checkpoint caches the
  score and applies each device's own threshold, so `explicit` (the
  backend's call at its own `THRESHOLD`) is used only when `score` is
  absent. A `score` outside [0, 1], or a non-boolean `explicit`, is
  malformed.
- **`/healthz`** should include `model`, `device` and `runtime` (`torch`,
  `onnx-int8`, ...). The checkpoint probes it every 30 s and reports it in
  its own `/healthz` and as `still_backend_up`.
- Any third-party backend only has to follow this document and be listed
  under `classifier.backends` in the appliance config.
