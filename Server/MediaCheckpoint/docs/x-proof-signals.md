# X proof signals (diagnostics, not unlocking)

OpenBrick's `MediaAppGate` (`Sources/StillCore/Lockdown.swift`) is fail-closed: under Lock-down,
X stays shielded unless the maintainer releases Lock-down with their NFC key. Nothing in this document
changes that. These signals are evidence, reported by the readiness probe, for a later decision
about whether X could ever unlock automatically. Each one is a fact the checkpoint observed, not a
verdict.

All of them ride in the probe answer (`GET https://pbs.twimg.com/.openbrick/probe?n=<nonce>`,
`checkpoint/probe.py`) as an optional `signals` object. The probe's `schema` stays `1`, and apps
that predate `signals` ignore it.

```json
"signals": {
  "v": 1,
  "now": 1794835236,
  "device_ref": "d1a48cf9005ab6ad",
  "coverage": {"x": {"state": "ok", "ok": 12, "refused": 0, "window_sec": 900}},
  "traffic": {"x": {"ok": {"x-native": 1794835203, "media-player": 1794835190},
                    "n": {"x-native": 40, "media-player": 629},
                    "refused": null, "refused_n": 0}}
}
```

- `now` is the checkpoint's clock. Compare timestamps with it, not with the phone's clock.
- `device_ref` is a pseudonym for the device policy that produced the answer:
  `sha256("openbrick-device-ref\0" + device id)`, first 16 hex characters. The checkpoint picks
  the device by the TLS client's tailnet IP, as it does for filtering.
- `coverage` and `traffic` cover only the platforms this device filters.

## Native-app attribution (`traffic`)

Each request's `User-Agent` is reduced to one class word (`checkpoint/signals.py`, `ua_class`).
The raw string is never stored, logged or returned. The flow metadata holds only the class word.

| Class | Rule (first match wins) | Notes |
|---|---|---|
| `browser` | starts with `Mozilla/<digit>` | Safari, Chrome, and the X and Instagram in-app browsers (web views) |
| `x-native` | starts with `Twitter`, `Twitter-iPhone`, `Twitter-iPad`, `TwitterAndroid` or `X`, followed by `/` or a space; or contains `com.atebits.Tweetie2` | X's own networking stack |
| `instagram-native` | starts with `Instagram` followed by `/` or a space | |
| `media-player` | starts with `AppleCoreMedia/` or `AVPlayer/` | iOS's shared video stack; **not attributable to an app** |
| `other` | anything else, or no header | curl, Threads (`Barcelona`), bots |

Per device, platform and class, the checkpoint keeps the time of the last request it served
(response status below 500, including its own block responses) and a count. Per device and
platform it keeps the time and count of TLS refusals: connections the client aborted, or that
closed without a request (the pinning tripwire's event). The probe itself is not counted.

Stored in `state/cache/signals/attribution.json`, which is under the cache volume because that is
the only writable state the live compose file mounts. It is written at most every 30 seconds and
on shutdown, so a crash loses at most 30 seconds of history. A malformed or hostile file is
dropped field by field (unknown classes, junk values, future timestamps).

### What attribution can and cannot show

- **Refusals have no class.** TLS fails before any HTTP request, so no User-Agent exists. A
  refusal says that something on this device refused the certificate for this platform, not that
  the X app did. Apple's TLS stack gives Safari and native apps the same fingerprint, so the
  ClientHello can't tell them apart either.
- **Video is mostly `media-player`.** X plays video with AVPlayer, which sends
  `AppleCoreMedia/...`, as Safari does for HLS. Native X video therefore shows up as
  `media-player`, which counts as served traffic but not as native. The 629 segments on 16
  November were almost certainly this class (assumed: User-Agents were not recorded then).
- **The patterns are not verified against live X traffic.** They come from published app
  User-Agent formats. The live counts are the measurement: if X's image loads land in `other`,
  the pattern is wrong. Fix it from the class counts, never by logging raw strings.
- **User-Agents are client-supplied.** Anything on the phone can send `Twitter/1.0`. The class
  is evidence that traffic looks native, not proof of which process sent it.

## Classifier canary (`canary`)

Every 2 minutes (`CANARY_EVERY_SEC`) the checkpoint sends two fixtures through each enabled
device's own decision path (`checkpoint/canary.py`). The calls are fresh, always bypass the
verdict cache, and never write to it:

- the device's **backend chain** (preferred backend, then the configured order, with the same
  fallback on outage). Each distinct chain classifies each fixture once per run.
- the device's **threshold** (`DevicePolicy.decide`) for the image result.
- the **video confirmation rule** (`verdicts.VideoEvidence`, the same object the addon uses) and
  `VIDEO_CONFIRMATIONS`. The fixture's verdict is fed in as successive distinct segment windows,
  and `video_blocked_after` is how many windows play before the video is stopped.
- the **thumbnail preblock rule** (`thumbnail_preblocks`, reported but not part of pass/fail).

```json
"canary": {"v": 1, "status": "pass", "at": 1794835200, "age_sec": 36, "fresh": true,
           "binding": "6c1f0e9a2b7d4c55", "threshold": 0.6, "chain": ["vit"], "video_confirmations": 2,
           "explicit": {"fixture": "2b20dbabf31b084f", "backend": "vit", "score": 0.99,
                        "image_blocked": true, "video_blocked_after": 2, "thumbnail_preblocks": true},
           "clean": {"fixture": "8ac60779b3b2450a", "backend": "vit", "score": 0.05,
                     "image_blocked": false, "video_blocked_after": null, "thumbnail_preblocks": false}}
```

`status` is `pass` only when the positive image is blocked, the positive video stops after
exactly `video_confirmations` windows, and the clean fixture passes as both image and video.
The other statuses are `fail`, `unavailable` (with `reason`: every backend in the chain was down, or `no_backends` when classification
is on but no backend is configured,
or `fixture_missing`, or `fixture_mismatch` when the installed file's SHA-256 is not the committed
reference `canary.POSITIVE_SHA256`; a missing or wrong fixture is never sent and can never pass,
though the clean result is still reported), `pending` (no run yet since start) and `off`
(`CLASSIFY=0`). `fresh` means the last run is at most 5 minutes old (`CANARY_MAX_AGE_SEC`),
measured on the checkpoint's clock.

### Freshness and replay

The canary is reported inside the probe answer, which echoes the request's nonce over the TLS
session that only the name-constrained CA can terminate. That is what makes it replay-resistant.
`binding` is `sha256(nonce \0 device_ref \0 at \0 status \0 threshold)`, first 16 hex characters.
It ties the canary fields to this nonce and device, so the app can tell they weren't spliced in
from another answer. It is **not a MAC**: a key would sit on the same machine as the CA key, and
anyone who can forge the answer already holds that. `at` and `age_sec` show how recent the run was.

### Fixtures (never committed)

| Fixture | What | Where | SHA-256 |
|---|---|---|---|
| clean | Synthetic 224 x 224 PNG of blue and grey tiles, generated by `canary.clean_fixture()`. No people, no licence needed. | built in, no file override (always these bytes) | `8ac60779b3b2450a...` (first 16 hex) |
| known positive | Open Images V7 test image `4e129dfaa06713e7`, "Pedro Lopez", [CC BY 2.0](https://creativecommons.org/licenses/by/2.0/), [source](https://www.flickr.com/photos/pedrolopez/2348115065). Swimwear category, `block` in the evaluation set. | `state/config/canary/explicit.jpg` on the appliance (`CANARY_DIR`, default `/state/config/canary`, read-only mount) | `2b20dbabf31b084f777efbf28292bf32550e6f42077d668eafdcccb0c4a9ff46` |

Install the positive fixture on the PC by copying it from the evaluation set already there.
Don't download it again, and never commit it. Verify the hash first. `state/config` is owned by
root and the checkpoint runs as `0:0`, so a one-off container (no network) sets owner `0:0` and
mode 600:

```bash
SRC=~/.local/share/openbrick/still-recall/openimages/raw/4e129dfaa06713e7.jpg
echo "2b20dbabf31b084f777efbf28292bf32550e6f42077d668eafdcccb0c4a9ff46  $SRC" | sha256sum -c -
docker run --rm --network none --user 0:0 --entrypoint sh \
  -v "$PWD/state/config:/cfg" -v "$SRC:/src.jpg:ro" still-media-checkpoint:local -c \
  'mkdir -p /cfg/canary && install -o 0 -g 0 -m 600 /src.jpg /cfg/canary/explicit.jpg'
```

Remove it (the canary then reports `unavailable`, `fixture_missing`):

```bash
docker run --rm --network none --user 0:0 --entrypoint rm \
  -v "$PWD/state/config:/cfg" still-media-checkpoint:local -f /cfg/canary/explicit.jpg
```

The checkpoint checks the SHA-256 on every run. `CANARY_POSITIVE_SHA256` replaces the reference
only when `STILL_INTEGRATION_TEST=1` is also set, which only the Docker suite does, for its
stand-in. Without that flag the variable is ignored, and a warning is logged at start, so a stray
setting can't make a different file pass. The clean fixture has no override at all.

The probe reports the first 16 hex characters of the fixture used. Nothing logs the fixture's
path or bytes. Why this image: no licence-clean set of explicit pornography exists
(`classifier-evaluation.md`). Among the licensed `block` images, this one scores high on every
member of both bundled chains: falconsai 0.994, AdamCodd 0.998 and the AdamCodd head 0.994 in the
stored evaluation, and 0.996 on the CPU `light` members, measured 17 November in an isolated,
offline container. The clean fixture scored 0.109 there. A sky-and-house scene scored 0.18 and a
seascape 0.33, so the tiles were kept.

What a passing canary shows: this device's chain is up and, end to end, blocks a known positive
and passes a clean image under its own threshold and video rule. It does **not** measure recall
on explicit material, on X's real media, or on video bytes. The video rule runs on the image's
score, not on decoded video.

## Coverage and bypass indicators (`coverage`)

`coverage` is the existing pinning tripwire (`checkpoint/metrics.py`), evaluated over this
device's own TLS connections only. The appliance-wide view in `/healthz` and `/metrics` is
unchanged. Over a 15-minute window, `degraded` means refused connections outnumber good ones,
with at least 5 refusals. `idle` means there were no connections in the window.

### Residual blind spots

The tripwire and the attribution only see what reaches the checkpoint. These paths do not, and
neither signal can detect them:

- **Hosts outside split DNS.** Only `pbs.twimg.com` and `video.twimg.com` (and the Instagram
  zones) resolve to the checkpoint. Other X media hosts load directly, and the checkpoint never
  sees them. Likely examples (not measured): `ton.twimg.com` (DM media), `amp.twimg.com`
  (Amplify/ad video) and live-video hosts outside `twimg.com`. A new media host from X looks
  exactly like an idle device.
- **Tailscale off or DNS not applied.** The phone resolves the real CDN and the checkpoint sees
  nothing. That looks like `idle`, not `degraded`. The probe detects it (no marker), but only
  when it runs. See `x-prompt-staleness.md`.
- **DNS that ignores Tailscale.** Encrypted DNS configured in an app or profile, or iCloud
  Private Relay, can resolve the real CDN while Tailscale is up (assumed, not tested). Same
  symptom: silence.
- **HTTP/3 (QUIC, UDP 443).** The checkpoint strips `Alt-Svc`, but a client that already cached
  an HTTP/3 endpoint, or tries QUIC unprompted, bypasses a TCP proxy. With split DNS the QUIC
  attempt goes to the checkpoint's IP, which has no UDP listener, so it should fall back to TCP
  (assumed).
- **Cached media.** Images and videos already in X's on-disk cache are shown without any request.
- **Silence is ambiguous.** No traffic from a device can mean X is closed, or that X is open and
  routed around the checkpoint. Only a positive signal (recent `x-native` success, no refusals)
  says anything, and only about the hosts above.

What `coverage` and `traffic` together can support: "in the last N minutes this device fetched X
media through the checkpoint with a native-looking client, and refused no certificates". They
cannot support "this device fetched no X media any other way".

## Reading the signals on the appliance

`GET /signals` on the admin listener (admin IPs, or `127.0.0.1` inside the checkpoint's network
namespace) returns every device's `signals` object, in the same shape as the probe, keyed by
device id. It has no nonce, so the canary carries no `binding`. The scheduled evidence check reads
it with `docker exec still-media-checkpoint curl -s http://127.0.0.1:9090/signals`.

The Docker suite (`tests/integration/run.sh`) checks the canary's wiring only. Its fake
classifier returns fixed scores, so real classifier scores for the fixtures come from the live
canary.
