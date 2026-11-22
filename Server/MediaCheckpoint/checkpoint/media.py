"""
Pure helpers for X media URLs and MP4 bytes (no mitmproxy import, so they
can be unit-tested anywhere).

X serves a video's thumbnail from pbs.twimg.com and the video itself from
video.twimg.com under the same id, for example:

    pbs.twimg.com/ext_tw_video_thumb/<id>/pu/img/<name>.jpg
    video.twimg.com/ext_tw_video/<id>/pu/vid/avc1/0/3000/720x1280/<name>.m4s

`media_key` maps both to "ext_tw_video:<id>", so a verdict on the thumbnail
can block the video before any of it is fetched.
"""

from __future__ import annotations

import re
from typing import Optional

_KEY_PATTERNS = [
    # (regex on path, key family)
    (re.compile(r"^/ext_tw_video(?:_thumb)?/(\d+)/"), "ext_tw_video"),
    (re.compile(r"^/amplify_video(?:_thumb)?/(\d+)/"), "amplify_video"),
    (re.compile(r"^/tweet_video(?:_thumb)?/([A-Za-z0-9_-]+)\."), "tweet_video"),
    # Instagram/Facebook CDN video: progressive MP4 fetched in byte ranges
    # (bytestart/byteend in the query). All ranges share the path, so one
    # explicit chunk flags the rest. Thumbnails have unrelated names.
    (re.compile(r"^(/.+\.(?:mp4|m4v))$"), "mp4"),
]

_RESOLUTION = re.compile(r"/(\d{2,5}x\d{2,5})/")
_VIDEO_WINDOW = re.compile(r"/vid/[^/]+/(\d+)/(\d+)/")

_VIDEO_THUMB_PREFIXES = (
    "/ext_tw_video_thumb/",
    "/amplify_video_thumb/",
    "/tweet_video_thumb/",
)

_X_STATIC_PREFIXES = (
    "/profile_images/",
    "/profile_banners/",
    "/emoji/",
    "/hashflags/",
)


def is_x_static_asset(path: str) -> bool:
    """Whether an X CDN path is a known non-post asset."""
    path = (path or "").split("?", 1)[0].lower()
    return any(path.startswith(prefix) for prefix in _X_STATIC_PREFIXES)


# Instagram post-image asset classes on the CDN. Anything else (profile pictures t51.2885-19 /
# t51.82787-19, reel covers t51.71878-15, Facebook and Messenger t39.*/t1.* classes) is never
# captured: an allowlist fails closed when Meta adds a class.
_INSTAGRAM_POST_CLASSES = ("/t51.2885-15/", "/t51.29350-15/")


_ASSET_CLASS = re.compile(r"/(t\d{1,3}\.\d{1,6}-\d{1,3})/")


def instagram_asset_class(path: str) -> str:
    """The CDN asset class ("t51.2885-15") of a Meta media path, or "none". A class names a kind of
    asset (post image, avatar, ...), never an item, so it is safe as an aggregate metric label."""
    m = _ASSET_CLASS.search(path.split("?", 1)[0].lower())
    return m.group(1) if m else "none"


def instagram_capture_allowed(host: str, path: str) -> bool:
    """An Instagram post image eligible for evaluation capture (approved: images only).

    cdninstagram.com hosts, or fbcdn.net only for Instagram (`/v/t51.`) paths, and only the
    post-image classes. Lower-cased; query ignored.
    """
    host = host.lower().rstrip(".")
    p = path.split("?", 1)[0].lower()
    if host.endswith(".cdninstagram.com") or host == "cdninstagram.com":
        pass
    elif host.endswith(".fbcdn.net") or host == "fbcdn.net":
        if not p.startswith("/v/t51."):
            return False
    else:
        return False
    return any(c in p for c in _INSTAGRAM_POST_CLASSES)


def still_image_signature(body: bytes) -> Optional[str]:
    """The still-image type the bytes really are, or None.

    JPEG, PNG, or a still WebP. GIF and animated WebP are frame sequences and return None, as
    does anything else (an MP4 labelled image/jpeg, say). Used so capture never trusts the
    Content-Type header alone.
    """
    if body[:3] == b"\xff\xd8\xff":
        return "image/jpeg"
    if body[:8] == b"\x89PNG\r\n\x1a\n":
        return None if b"acTL" in body[:4096] else "image/png"  # APNG is animated
    if body[:4] == b"RIFF" and body[8:12] == b"WEBP":
        if body[12:16] == b"VP8X" and len(body) > 20 and body[20] & 0x02:
            return None  # animation flag
        return "image/webp"
    return None


def is_video_thumbnail(path: str) -> bool:
    path = (path or "").split("?", 1)[0].lower()
    return any(path.startswith(prefix) for prefix in _VIDEO_THUMB_PREFIXES)


def is_video_path(path: str) -> bool:
    """Whether a CDN path carries video bytes rather than a thumbnail."""
    path = (path or "").split("?", 1)[0].lower()
    if is_video_thumbnail(path):
        return False
    return "/vid/" in path or path.endswith((".mp4", ".m4v", ".m4s", ".ts"))


def should_classify_media(host: str, path: str, content_type: str) -> bool:
    """Return whether an X CDN response contains user media worth scoring.

    X puts avatars, profile banners, emoji and other UI resources on
    ``pbs.twimg.com`` alongside post media. Those assets are not post content
    and sending them through an NSFW model creates avoidable false positives
    and latency. Known post-media paths remain eligible even when the CDN
    sends ``application/octet-stream``.
    """
    host = (host or "").lower().rstrip(".")
    path = (path or "").split("?", 1)[0].lower()
    ct = (content_type or "").split(";", 1)[0].strip().lower()
    if host not in {"pbs.twimg.com", "video.twimg.com"}:
        return False
    if is_x_static_asset(path):
        return False
    return ct.startswith(("image/", "video/")) or ct in {"", "application/octet-stream", "binary/octet-stream"}


def media_key(path: str) -> Optional[str]:
    """Shared key for a video and its thumbnail, or None for plain images."""
    for pattern, family in _KEY_PATTERNS:
        m = pattern.match(path)
        if m:
            return f"{family}:{m.group(1)}"
    return None


def path_shape(path: str) -> str:
    """Path with ids and names replaced, e.g. /ext_tw_video/N/pu/vid/avc1/N/N/NxN/X.m4s.

    Safe to log: keeps X's URL layout but not which media was viewed.
    """
    out = []
    for seg in path.split("/"):
        stem, dot, ext = seg.partition(".")
        if stem.isdigit():
            stem = "N"
        elif re.fullmatch(r"\d+x\d+", stem):
            stem = "NxN"
        elif len(stem) >= 12 and re.search(r"[A-Z0-9]", stem):
            stem = "X"
        out.append(stem + dot + ext)
    return "/".join(out)


def resolution(path: str) -> str:
    m = _RESOLUTION.search(path)
    return m.group(1) if m else ""


def video_segment_window(path: str) -> Optional[str]:
    """Return an HLS time window, independent of quality/resolution."""
    m = _VIDEO_WINDOW.search((path or "").split("?", 1)[0])
    return f"{m.group(1)}-{m.group(2)}" if m else None


def is_audio_path(path: str) -> bool:
    # X audio tracks. Instagram audio-only bodies simply yield no frames and
    # come back "undecodable" (passed), so they need no path rule.
    return "/aud/" in path or "/mp4a/" in path


_HEADER_PRELUDE = {b"ftyp", b"free", b"skip", b"wide", b"uuid", b"pdin"}
HEADER_MAX_BYTES = 4 * 1024 * 1024


def mp4_header(body: bytes) -> Optional[bytes]:
    """Leading ftyp..moov bytes of a progressive (faststart) MP4, or None.

    The header holds sample tables and codec setup, no pixels. Returned only
    when every box before moov is metadata and moov is complete, so it never
    includes media data. Used to decode later byte ranges of the same file.
    """
    off = 0
    for _ in range(16):
        if off + 8 > len(body):
            return None
        size = int.from_bytes(body[off:off + 4], "big")
        typ = body[off + 4:off + 8]
        if size == 1 and off + 16 <= len(body):
            size = int.from_bytes(body[off + 8:off + 16], "big")
        if size < 8:
            return None
        if typ == b"moov":
            end = off + size
            if end > len(body) or end > HEADER_MAX_BYTES:
                return None
            return body[:end]
        if typ not in _HEADER_PRELUDE:
            return None
        off += size
    return None


_CONTENT_RANGE = re.compile(r"bytes\s+(\d+)-(\d+)/(\d+|\*)")
_QUERY_START = re.compile(r"(?:^|&)bytestart=(\d+)")


def byte_range(query: str, content_range: str) -> tuple[Optional[int], Optional[int]]:
    """(start offset, total length) of a partial body, from a Content-Range
    header (206) or Instagram's `bytestart=` query parameter (200)."""
    m = _CONTENT_RANGE.search(content_range or "")
    if m:
        total = None if m.group(3) == "*" else int(m.group(3))
        return int(m.group(1)), total
    m = _QUERY_START.search(query or "")
    if m:
        return int(m.group(1)), None
    return None, None


def looks_like_ts(body: bytes) -> bool:
    """MPEG-TS anywhere in the first packet: three sync bytes 188 apart. A byte
    range can start mid-packet, and ffmpeg resyncs on its own, so such a range
    may well decode; it must never be treated as header-less MP4."""
    for i in range(min(188, max(0, len(body) - 376))):
        if body[i] == 0x47 and body[i + 188] == 0x47 and body[i + 376] == 0x47:
            return True
    return False


def mp4_handlers(init: bytes) -> set[bytes]:
    """Track handler types (`hdlr` boxes: b"vide", b"soun", ...) in an MP4 header.

    A byte scan, not a full parse: each `hdlr` box carries version/flags and
    pre_defined (8 bytes) before its 4-byte handler type. Header bytes only;
    never called on media.
    """
    out: set[bytes] = set()
    i = init.find(b"hdlr")
    while i != -1 and i + 16 <= len(init):
        out.add(init[i + 12:i + 16])
        i = init.find(b"hdlr", i + 4)
    return out


def is_audio_only_init(init: Optional[bytes]) -> bool:
    """True when an fMP4 init declares a sound track and no video track. Its
    segments carry no frames, which the classifier would answer with
    `undecodable, reason: audio` (passed as clean) after a decode attempt."""
    if not init:
        return False
    handlers = mp4_handlers(init)
    return b"soun" in handlers and b"vide" not in handlers


def mp4_kind(body: bytes) -> str:
    """Classify MP4/TS bytes by their top-level boxes.

    "init"    - ftyp+moov with no media (fMP4 header; no frames on its own)
    "segment" - moof/mdat fragment; needs the matching init to decode
    "full"    - self-contained file (moov + mdat)
    "ts"      - MPEG-TS segment (self-contained)
    "other"   - not recognised
    """
    if len(body) > 188 and body[0] == 0x47 and body[188] == 0x47:
        return "ts"
    boxes: set[bytes] = set()
    off = 0
    for _ in range(64):
        if off + 8 > len(body):
            break
        size = int.from_bytes(body[off:off + 4], "big")
        typ = body[off + 4:off + 8]
        if size == 1 and off + 16 <= len(body):
            size = int.from_bytes(body[off + 8:off + 16], "big")
        elif size == 0:
            size = len(body) - off
        if size < 8:
            break
        boxes.add(typ)
        off += size
    if b"moov" in boxes:
        return "full" if (b"mdat" in boxes or b"moof" in boxes) else "init"
    if b"moof" in boxes or (b"mdat" in boxes and b"styp" in boxes):
        return "segment"
    return "other"
