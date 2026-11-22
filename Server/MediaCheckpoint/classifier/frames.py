"""
Frame extraction shared by every classifier runtime (torch `vit`, ONNX
`light`). Bodies are decoded in memory or a private temp dir and never kept.

Video bodies are often partial: an Instagram byte range, an X fMP4 fragment
with its init segment prepended, or a later byte range rebuilt as a sparse
file around the file's header (see `extract`). Their headers describe the
whole video, so sampling by the header's duration seeks to moments the
bytes do not contain and silently yields nothing. Instead, ffprobe lists
the video packets, we keep those whose bytes are actually present and
sample frames inside that span only.
"""

from __future__ import annotations

import io
import logging
import os
import subprocess
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Optional

from PIL import Image, ImageFile, ImageOps

ImageFile.LOAD_TRUNCATED_IMAGES = True  # partial (206) image bodies still decode

VIDEO_MAX_FRAMES = int(os.environ.get("VIDEO_MAX_FRAMES", "8"))
ANIM_MAX_FRAMES = int(os.environ.get("ANIM_MAX_FRAMES", "6"))
IMAGE_MAX_SIDE = int(os.environ.get("IMAGE_MAX_SIDE", "1024"))
FRAME_SIDE = 512  # video frames are scaled to this width before scoring
log = logging.getLogger("still-classifier")


@dataclass
class Frames:
    """Decoded frames plus why there are none, for logs and the response."""

    images: list[Image.Image] = field(default_factory=list)
    kind: str = "image"       # image | animation | video
    reason: str = ""          # set when images is empty: audio, no-data, undecodable

    def __len__(self) -> int:
        return len(self.images)


def _image_frames(body: bytes) -> Frames:
    img = Image.open(io.BytesIO(body))
    n = getattr(img, "n_frames", 1) or 1
    count = max(1, min(n, ANIM_MAX_FRAMES))
    # Spread over the whole animation, always including the last frame.
    picks = [0] if count == 1 else sorted({round(k * (n - 1) / (count - 1)) for k in range(count)})
    out = []
    for k in picks:
        img.seek(k)
        fr = ImageOps.exif_transpose(img.convert("RGB")) if k == 0 else img.convert("RGB")
        fr.thumbnail((IMAGE_MAX_SIDE, IMAGE_MAX_SIDE))
        out.append(fr)
    return Frames(out, "animation" if len(out) > 1 else "image")


def _run(cmd: list[str], timeout: float) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, timeout=timeout)


@dataclass
class _Packet:
    t: float
    pos: int
    size: int
    key: bool


def _video_packets(path: str) -> Optional[list[_Packet]]:
    """Video packets with byte positions, or None if there is no video stream."""
    r = _run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
              "stream=codec_type:packet=pts_time,dts_time,pos,size,flags", "-of", "compact=p=0:nk=0", path], 20)
    text = r.stdout.decode("utf-8", "replace")
    if "codec_type=video" not in text:
        return None
    pkts = []
    for line in text.splitlines():
        if not line.startswith(("pts_time", "dts_time")) and "pos=" not in line:
            continue
        kv = dict(part.split("=", 1) for part in line.split("|") if "=" in part)
        try:
            t = float(kv.get("pts_time") if kv.get("pts_time") not in (None, "N/A") else kv.get("dts_time"))
            pkts.append(_Packet(t, int(kv["pos"]), int(kv["size"]), "K" in kv.get("flags", "")))
        except (TypeError, ValueError, KeyError):
            continue
    return pkts


def _present(p: _Packet, ranges: list[tuple[int, int]]) -> bool:
    return any(a <= p.pos and p.pos + p.size <= b for a, b in ranges)


def _sample_times(pkts: list[_Packet], ranges: list[tuple[int, int]], n: int) -> list[float]:
    """Up to n timestamps whose frames can be decoded from the bytes present:
    present packets that follow a present keyframe with no gap."""
    pkts = sorted(pkts, key=lambda p: p.pos)
    usable: list[float] = []
    run_ok = False
    for p in pkts:
        if not _present(p, ranges):
            run_ok = False
            continue
        if p.key:
            run_ok = True
        if run_ok:
            usable.append(p.t)
    if not usable:
        return []
    usable.sort()
    if len(usable) <= n:
        return usable
    # Keyframes first: encoders place them at scene cuts, so a short scene
    # between evenly spaced samples still gets one. Up to half the budget.
    keys = sorted(p.t for p in pkts if p.key and _present(p, ranges))
    picked: list[float] = []
    for k in range(min(len(keys), n // 2)):
        t = keys[round(k * (len(keys) - 1) / max(n // 2 - 1, 1))] if len(keys) > n // 2 else keys[k]
        if all(abs(t - q) >= 0.25 for q in picked):
            picked.append(t)
    # Fill with mid-interval samples across the span (never only the ends).
    t0, t1 = usable[0], usable[-1]
    m = n - len(picked)
    for k in range(m * 3):
        if len(picked) >= n:
            break
        t = t0 + (t1 - t0) * ((k % m) + 0.5) / m if k < m else t0 + (t1 - t0) * (k - m + 0.25) / (2 * m)
        nearest = min(usable, key=lambda u: abs(u - t))
        if all(abs(nearest - q) >= 0.25 for q in picked):
            picked.append(nearest)
    return sorted(picked)


_SINGLE_PASS_MAX_SEC = 10.0


def _grab(src: str, times: list[float], tmp: str) -> list[str]:
    """Frames at (about) these timestamps.

    Short spans (a segment, a byte range): one ffmpeg pass over the span with
    an fps filter. Long spans: one seek per timestamp, run in parallel.
    """
    t0, t1 = times[0], times[-1]
    span = t1 - t0
    if span <= _SINGLE_PASS_MAX_SEC:
        n = len(times)
        rate = (n - 1) / span if span > 0 and n > 1 else 1.0
        _run(["ffmpeg", "-v", "error", "-ss", f"{max(t0, 0):.3f}", "-i", src, "-t", f"{span + 0.05:.3f}",
              "-vf", f"fps={rate:.4f}:round=near,scale={FRAME_SIDE}:-2", "-frames:v", str(n),
              os.path.join(tmp, "f%02d.png")], 30)
        return sorted(str(p) for p in Path(tmp).glob("f*.png"))
    from concurrent.futures import ThreadPoolExecutor

    def one(arg: tuple[int, float]) -> Optional[str]:
        k, ts = arg
        dest = os.path.join(tmp, f"g{k:02d}.png")
        _run(["ffmpeg", "-v", "error", "-ss", f"{max(ts, 0):.3f}", "-i", src, "-frames:v", "1",
              "-vf", f"scale={FRAME_SIDE}:-2", dest], 20)
        return dest if os.path.exists(dest) else None

    with ThreadPoolExecutor(4) as ex:
        return [p for p in ex.map(one, enumerate(times)) if p]


def _sequential(src: str, tmp: str, n: int) -> tuple[list[str], bytes]:
    """Last resort: decode from the start, two frames a second."""
    r = _run(["ffmpeg", "-v", "error", "-i", src, "-vf", f"fps=2,scale={FRAME_SIDE}:-2",
              "-frames:v", str(n), os.path.join(tmp, "s%02d.png")], 30)
    return sorted(str(p) for p in Path(tmp).glob("s*.png")), r.stderr


def _video_frames(body: bytes, header: bytes = b"", offset: Optional[int] = None,
                  total: Optional[int] = None) -> Frames:
    with tempfile.TemporaryDirectory() as tmp:
        src = os.path.join(tmp, "in.bin")
        with open(src, "wb") as f:
            if header and offset is not None and offset >= len(header):
                # Later byte range: rebuild a sparse file with the header at 0
                # and the range at its own offset, so the header's sample
                # table points at the bytes we have.
                f.write(header)
                f.seek(offset)
                f.write(body)
                if total and total > offset + len(body):
                    f.truncate(total)
                ranges = [(0, len(header)), (offset, offset + len(body))]
            else:
                f.write(header + body)
                ranges = [(0, len(header) + len(body))]
        pkts = _video_packets(src)
        if pkts is None:
            return Frames([], "video", "audio" if _has_audio(src) else "undecodable")
        times = _sample_times(pkts, ranges, VIDEO_MAX_FRAMES)
        paths = _grab(src, times, tmp) if times else []
        err = b""
        if not paths:
            paths, err = _sequential(src, tmp, VIDEO_MAX_FRAMES)
        if not paths:
            tail = err.decode("utf-8", "replace").strip().splitlines()[-2:]
            log.info(f"video no frames: {len(body)}B header={len(header)}B offset={offset} packets={len(pkts)} "
                     f"usable={len(times)} ffmpeg={' | '.join(tail)[:200]!r}")
            return Frames([], "video", "no-data" if pkts and not times else "undecodable")
        return Frames([Image.open(p).convert("RGB") for p in paths], "video")


def _has_audio(path: str) -> bool:
    r = _run(["ffprobe", "-v", "error", "-show_entries", "stream=codec_type", "-of", "csv=p=0", path], 10)
    return b"audio" in r.stdout


def extract(body: bytes, ctype: str, header: bytes = b"", offset: Optional[int] = None,
            total: Optional[int] = None) -> Frames:
    """Frames to score. Empty (with a reason) if nothing can be decoded.

    `header` / `offset` / `total`: for a later byte range of a progressive
    MP4, the file's leading bytes (ftyp + moov), the range's start offset
    and the file's full length, as sent by the checkpoint.
    """
    is_video = bool(header) or ctype.startswith("video/") or not ctype.startswith("image/")
    frames = Frames(kind="video" if is_video else "image", reason="undecodable")
    try:
        frames = _video_frames(body, header, offset, total) if is_video else _image_frames(body)
    except Exception as e:  # undecodable bytes
        log.info(f"decode failed ({ctype}): {type(e).__name__}")
    if not frames.images and not is_video:
        # Mislabelled type (or a format Pillow lacks, e.g. AVIF): try ffmpeg.
        try:
            alt = _video_frames(body)
            if alt.images:
                frames = alt
        except Exception:
            pass
    if not frames.images and is_video and not header:
        # Mislabelled image sent as octet-stream.
        try:
            alt = _image_frames(body)
            if alt.images:
                frames = alt
        except Exception:
            pass
    return frames


def views(img: Image.Image, mode: str) -> list[Image.Image]:
    """Crops scored alongside the whole image so small regions are not lost
    when the model shrinks the frame to its input size.

    none   : whole image only
    center : whole + centred square
    tiles  : whole + overlapping 2x2 grid (each tile ~60% of each side)
    """
    out = [img]
    w, h = img.size
    if mode == "none" or min(w, h) < 128:
        return out
    if mode in ("center", "tiles"):
        s = min(w, h)
        if max(w, h) > 1.15 * s:
            out.append(img.crop(((w - s) // 2, (h - s) // 2, (w - s) // 2 + s, (h - s) // 2 + s)))
    if mode == "tiles":
        tw, th = int(w * 0.6), int(h * 0.6)
        for x in (0, w - tw):
            for y in (0, h - th):
                out.append(img.crop((x, y, x + tw, y + th)))
    return out
