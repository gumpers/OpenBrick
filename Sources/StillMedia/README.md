# StillMedia

Portable Swift port of the live X/Instagram media-filter decision logic in
`Server/MediaCheckpoint/checkpoint/` (on `origin/main`). It holds pure logic
for a future `NEPacketTunnelProvider`: no networking, no TLS, no CoreML, and
no Apple-only frameworks. It needs Foundation only and builds on Linux.

The classifier is a protocol (`MediaClassifier`), so Apple
SensitiveContentAnalysis, a CoreML model, or the remote GPU checkpoint can
each provide one.

## Build and test

```sh
docker run --rm -v "$PWD":/w -w /w swift:6.2 swift test --filter StillMediaTests
```

`Package.swift` declares `StillCore` and the apps only when `Darwin` can be
imported, because `StillCore` uses CryptoKit. On Linux the manifest contains
just `StillMedia` and `StillMediaTests`. Nothing changes on macOS or iOS, and
`StillCore` does not depend on `StillMedia`.

## Using the engine

```swift
let engine = MediaDecisionEngine(policy: try FilterPolicy(), classifier: myClassifier)

switch await engine.requestDecision(host: host, path: pathWithQuery) {
case .preblock(let block):            // answer with block.statusCode/headers/body
case .streamWithoutClassifying:       // fetch and stream
case .misdirected:                    // 421
case .inspect:
    // on response headers: strip Alt-Svc, then
    if await engine.shouldBufferResponse(host: host, path: pathWithQuery, contentType: ct) {
        let decision = await engine.responseDecision(for: MediaResponse(...body...))
        // .pass / .allow -> deliver; .block(let b, _) -> replace with b
    }
}
```

## Python → Swift map

| Python | Swift |
|---|---|
| `media.is_x_static_asset` | `MediaPath.isXStaticAsset` |
| `media.is_video_thumbnail` | `MediaPath.isVideoThumbnail` |
| `media.is_video_path` | `MediaPath.isVideoPath` |
| `media.should_classify_media` | `MediaPath.shouldClassifyXMedia` |
| `media.media_key` | `MediaPath.mediaKey` |
| `media.path_shape` | `MediaPath.pathShape` |
| `media.resolution` | `MediaPath.resolution` |
| `media.is_audio_path` | `MediaPath.isAudioPath` |
| `media.mp4_header`, `HEADER_MAX_BYTES` | `MP4Inspector.header`, `MP4Inspector.headerMaxBytes` |
| `media.byte_range` | `MP4Inspector.byteRange` |
| `media.mp4_kind` | `MP4Inspector.kind` → `MP4Kind` |
| `addon._is_classifiable` | `MediaPath.isClassifiableContentType` |
| `addon._should_classify` | `MediaPath.shouldClassify` |
| `addon._host` normalisation | `MediaPath.normalizeHost` |
| `addon._block`, `blocked-placeholder.png` | `BlockResponse.forContentType`, `BlockedPlaceholder.png` (same 904 bytes) |
| `addon.StillMediaCheckpoint.request` | `MediaDecisionEngine.requestDecision` |
| `addon.…responseheaders` (Alt-Svc pop, stream choice) | `MediaDecisionEngine.strippingAltSvc`, `shouldBufferResponse` |
| `addon.…response` | `MediaDecisionEngine.responseDecision` |
| `addon._video_confirmed`, `VIDEO_CONFIRMATIONS`, `_VIDEO_EVIDENCE_TTL_SEC` | `VideoEvidence.record`, `MediaLimits.videoConfirmations`, `videoEvidenceWindow` |
| `addon._thumbnail_evidence` | `MediaDecisionEngine.thumbnailEvidence` |
| `addon._remember_init`, `_init_for` | `InitSegmentStore.remember`, `lookup` |
| `addon._remember_header`, `_header_for` | `HeaderStore.remember`, `header(for:)` |
| `policy.DevicePolicy` (threshold, fail_mode, undecodable, platforms, enabled), `decide`, `fail_open` | `FilterPolicy`, `decide(score:explicit:)`, `failOpen` |
| `policy.Platform`, `_DEFAULT_PLATFORMS`, `Policy.platform_for_host`, `host_allowed` | `MediaPlatform`, `HostPattern`, `PlatformTable.default`, `platform(for:)` |
| `policy.Policy.backend_chain` + `backends.classify` | `ClassifierChain` |
| `backends.Verdict` | `ClassifierVerdict` |
| `verdicts.cache_key` | `MediaCacheKey.make` (byte-identical keys, tested against Python) |
| `verdicts.flag_id` | `MediaCacheKey.flag` |
| `verdicts.VerdictCache.get/put/raise_flag/flag`, `Cached` | `VerdictCache`, `CachedVerdict` |
| `addon.maybe_reload` | `MediaDecisionEngine.updatePolicy` |
| `hashlib.sha256` | `Digest.portableSHA256` / `SHA256` (pure Swift, swappable `DigestFunction`) |

Tests: `tests/test_media.py`, the decision tests in `test_addon_assets.py`,
`test_verdicts_metrics.py` (cache part) and `test_policy.py` (`decide`) are
ported in `Tests/StillMediaTests`. Edge cases for paths, ranges, SHA-256 and
`cache_key` use values produced by the Python itself.

## Memory limits

The tunnel runs inside a 50 MiB network extension, so every store is bounded
and no media bytes are kept except fMP4 inits and progressive-MP4 headers.
Defaults (all in `MediaLimits`):

| Store | Bound | Worst case |
|---|---|---|
| Verdict cache (`VerdictCache`) | 20 000 entries, TTL 24 h; hashes and scores only | ~3 MiB |
| fMP4 inits (`InitSegmentStore`) | 1 MiB per init (larger ones are not kept), 256 entries, 4 MiB total | 4 MiB |
| Progressive headers (`HeaderStore`) | 4 MiB per header (`MP4Inspector.headerMaxBytes`), 64 entries, 8 MiB total | 8 MiB |
| Thumbnail evidence | 512 media keys; scores only | < 100 KiB |
| Video evidence (`VideoEvidence`) | 512 videos × 2 segment hashes | < 100 KiB |

Stored inits and headers are copied out of the response, so a slice never
keeps a whole body alive. The body being classified, plus its init or header
prefix, exists only for the length of one `responseDecision` call.

## Deliberate differences

- **No disk tier.** The Python mirrors verdicts, inits and headers to
  `CACHE_DIR` (inits for 7 days). Here everything is in memory and lost when
  the extension restarts. The extension has no cache directory budget.
- **Verdict eviction.** Python drops the oldest tenth when it holds 50 000
  entries. This drops the single oldest write and holds 20 000 by default.
- **Inits over 1 MiB are not kept at all.** Python kept them in memory and
  only skipped the disk write. The init and header stores also have total
  byte budgets, where Python had entry caps only (512 each).
- **Init fallback.** Python kept a second copy of the latest init per media
  key. Here the fallback is a pointer to the latest resolution's entry, so it
  disappears when that entry is evicted.
- **Header keys are hashed.** Python keyed the in-memory header cache by raw
  path.
- **Cache context and evidence scope strings.** `cache_key` itself is
  byte-identical, but the `context` passed to it is
  `"<send type>\0<classifier identity>\0<range hints>"`, not Python's `repr`
  of the backend chain, and the video-evidence scope is
  `sha256(mediaKey + "\0" + identity)`. Keys are never shared between the two
  implementations, so only the semantics need to match: content type,
  classifier, and range context all separate entries.
- **Disabled policy passes everything.** A paused device on the server has
  its connections refused. On a device, `enabled: false` means the filter is
  off, so requests stream without classification.
- **Clock.** Verdict TTL and the 30 s video window both use one monotonic
  clock (`MediaClock.system`, uptime). Python used wall time for the verdict
  TTL. On Apple platforms uptime may not advance while the device sleeps, so
  a 24 h TTL can last longer in wall time.
- **ASCII digits.** Python's `\d` also matches non-ASCII digits. URL paths
  here are matched on ASCII digits only.

## Not ported

- Server-only concerns: client IP → device lookup, reporting levels and
  block logging, metrics, `/healthz` and the admin listener, CA checks, the
  TLS pinning signal, stage-1 pass-through mode (`CLASSIFY=0`), config-file
  loading and validation beyond the threshold range.
- `backends.parse` and the HTTP transport. They belong in the remote GPU
  checkpoint's `MediaClassifier` implementation.
- The classifiers themselves (by design).

One Python quirk is kept on purpose: on `video.twimg.com` a positive
thumbnail preblocks every request under its media key, including `/aud/`
audio tracks, because the thumbnail check ignores the audio rule that the
flag check applies.
