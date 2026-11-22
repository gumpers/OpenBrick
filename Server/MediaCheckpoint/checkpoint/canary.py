"""
Classifier canary. Pure Python (no mitmproxy import).

Diagnostics only: the result is reported in the readiness probe and decides
nothing. It answers "would this device's own decision path block a known
positive and pass a known clean image, right now?"

Every few minutes the checkpoint sends two fixtures through each device's
backend chain (fresh calls, never the verdict cache) and applies that
device's threshold, video confirmation rule and thumbnail preblock rule to
the scores, exactly as the addon does for real media:

- the known-positive fixture must be blocked as an image, and as video
  segments only once `confirmations` distinct positive windows are in hand;
- the clean fixture must pass as an image and never stop a video.

Fixtures (docs/x-proof-signals.md, "Classifier canary"):

- clean: a synthetic image generated here (blue and grey tiles, no people),
  so no file is needed and no licence applies. There is no file override:
  the clean side is always these exact bytes;
- known positive: never committed. The operator places an image from the
  licensed evaluation set (Open Images, CC BY 2.0) at
  `<CANARY_DIR>/explicit.<jpg|png|webp>`; the docs record which one by
  SHA-256 (POSITIVE_SHA256). Absent, or any other bytes: status
  `unavailable` with the reason, never `pass`.

Nothing here logs or returns fixture bytes or paths: only scores, booleans
and the first 16 hex characters of each fixture's SHA-256.
"""

from __future__ import annotations

import hashlib
import os
import struct
import time
import zlib
from dataclasses import dataclass
from typing import Callable, Iterable, Optional

from verdicts import VideoEvidence

SCHEMA = 1
EXTENSIONS = (("jpg", "image/jpeg"), ("jpeg", "image/jpeg"), ("png", "image/png"), ("webp", "image/webp"))
MAX_FIXTURE_BYTES = 8 * 1024 * 1024
STATUSES = ("pass", "fail", "unavailable", "off", "pending")
# The committed reference for the known-positive fixture (docs/x-proof-signals.md):
# Open Images V7 4e129dfaa06713e7, CC BY 2.0. Only these exact bytes count.
POSITIVE_SHA256 = "2b20dbabf31b084f777efbf28292bf32550e6f42077d668eafdcccb0c4a9ff46"
FIXTURE_MISSING = "fixture_missing"
FIXTURE_MISMATCH = "fixture_mismatch"


@dataclass(frozen=True)
class Fixture:
    body: bytes
    content_type: str

    @property
    def ref(self) -> str:
        return hashlib.sha256(self.body).hexdigest()[:16]


def _png(width: int, height: int, pixel: Callable[[int, int], tuple[int, int, int]]) -> bytes:
    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            rows.extend(pixel(x, y))
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(bytes(rows), 9)) + chunk(b"IEND", b"")


def clean_fixture(size: int = 224) -> Fixture:
    """Deterministic synthetic image: blue and grey tiles, no people.

    Picked as the variant the bundled classifier scores lowest (0.11 on the
    CPU members, against a 0.6 device threshold live; docs/x-proof-signals.md).
    A sky-and-house scene scored 0.18 and a seascape 0.33.
    """
    tile = max(1, size // 8)

    def pixel(x: int, y: int) -> tuple[int, int, int]:
        return (60, 90, 160) if (x // tile + y // tile) % 2 else (200, 205, 215)

    return Fixture(_png(size, size, pixel), "image/png")


def load_fixture(directory: Optional[str], name: str) -> Optional[Fixture]:
    if not directory:
        return None
    for ext, ctype in EXTENSIONS:
        path = os.path.join(directory, f"{name}.{ext}")
        try:
            if os.path.getsize(path) > MAX_FIXTURE_BYTES:
                continue
            with open(path, "rb") as f:
                body = f.read()
        except OSError:
            continue
        if body:
            return Fixture(body, ctype)
    return None


def load_positive(directory: Optional[str], expected_sha256: str = POSITIVE_SHA256) -> tuple[Optional[Fixture], Optional[str]]:
    """The known-positive fixture if its SHA-256 matches the reference, else
    (None, reason). A mismatch never runs: a wrong file cannot make a pass."""
    fx = load_fixture(directory, "explicit")
    if fx is None:
        return None, FIXTURE_MISSING
    if hashlib.sha256(fx.body).hexdigest() != expected_sha256.lower():
        return None, FIXTURE_MISMATCH
    return fx, None


def binding(nonce: str, device_ref: str, result: dict) -> str:
    """Digest tying a canary result to one probe answer.

    Not a MAC: anyone able to forge the answer already holds the CA key on
    the same machine. It lets the app check that the canary fields it read
    belong to this nonce and device and were not spliced from another answer.
    """
    msg = "\0".join([nonce, device_ref, str(result.get("at")), str(result.get("status")),
                     str(result.get("threshold"))])
    return hashlib.sha256(msg.encode()).hexdigest()[:16]


# A classify function: (chain, body, content_type) -> verdict or None. The
# verdict has .score, .explicit and .undecodable (backends.Verdict).
ClassifyFn = Callable[[list, bytes, str], object]


def _video_blocked_after(score: Optional[float], explicit: Optional[bool], decide, confirmations: int) -> Optional[int]:  # noqa: ANN001
    """Number of distinct windows of this content a video plays before it is
    stopped, with the addon's rule; None if it never is (checked up to
    `confirmations + 1` windows)."""
    evidence = VideoEvidence(confirmations, ttl_sec=3600.0)
    for i in range(1, confirmations + 2):
        if decide(score, explicit) and evidence.confirmed("canary", f"w{i}", score, explicit, decide):
            return i
    return None


def evaluate(dev, chain_names: list[str], positive, clean, *, confirmations: int,  # noqa: ANN001
             strong_thumbnail, positive_ref: Optional[str], clean_ref: str, at: int) -> dict:  # noqa: ANN001
    """One device's result from verdicts already obtained for its chain.

    `positive`/`clean` are verdicts, None when every backend was unavailable,
    or (positive only) a FIXTURE_* reason string when no valid fixture exists.
    """
    out: dict = {"v": SCHEMA, "at": at, "threshold": dev.threshold, "chain": chain_names,
                 "video_confirmations": confirmations}

    def part(verdict, ref: Optional[str]) -> dict:  # noqa: ANN001
        if verdict is None:
            return {"fixture": ref, "verdict": "unavailable"}
        if getattr(verdict, "undecodable", False):
            return {"fixture": ref, "verdict": "undecodable"}
        s, e = verdict.score, verdict.explicit
        return {
            "fixture": ref,
            "backend": verdict.backend,
            "score": None if s is None else round(s, 4),
            "image_blocked": dev.decide(s, e),
            "video_blocked_after": _video_blocked_after(s, e, dev.decide, confirmations),
            "thumbnail_preblocks": strong_thumbnail(dev, s, e),
        }

    out["clean"] = part(clean, clean_ref)
    fixture_problem = positive if isinstance(positive, str) else None
    if fixture_problem:
        out["explicit"] = {"fixture": None, "verdict": fixture_problem}
    else:
        out["explicit"] = part(positive, positive_ref)

    c, p = out["clean"], out["explicit"]
    if fixture_problem:
        out["status"] = "unavailable"
        out["reason"] = fixture_problem
    elif "unavailable" in (c.get("verdict"), p.get("verdict")):
        out["status"] = "unavailable"
    elif ("verdict" not in p and p["image_blocked"] and p["video_blocked_after"] == confirmations
          and "verdict" not in c and not c["image_blocked"] and c["video_blocked_after"] is None):
        out["status"] = "pass"
    else:
        out["status"] = "fail"
    return out


def run(devices: Iterable, chain_for, classify: ClassifyFn, *, positive: Optional[Fixture],  # noqa: ANN001
        clean: Fixture, positive_problem: str = FIXTURE_MISSING, confirmations: int, strong_thumbnail, clock=time.time) -> dict[str, dict]:  # noqa: ANN001
    """Results per enabled device id. Each distinct backend chain classifies
    each fixture once; each device then applies its own rules."""
    at = int(clock())
    verdicts: dict[tuple, tuple] = {}
    out: dict[str, dict] = {}
    for dev in devices:
        if not dev.enabled:
            continue
        chain = chain_for(dev)
        key = tuple((b.name, b.url) for b in chain)
        if key not in verdicts:
            c = classify(chain, clean.body, clean.content_type)
            p = classify(chain, positive.body, positive.content_type) if positive else positive_problem
            verdicts[key] = (p, c)
        p, c = verdicts[key]
        out[dev.id] = evaluate(dev, [b.name for b in chain], p, c, confirmations=confirmations,
                               strong_thumbnail=strong_thumbnail,
                               positive_ref=positive.ref if positive else None, clean_ref=clean.ref, at=at)
    return out


def for_probe(result: Optional[dict], *, classify_on: bool, nonce: str, device_ref: str,
              now: int, max_age_sec: int, has_backends: bool = True) -> dict:
    """The canary as reported in one probe answer."""
    if not classify_on:
        return {"v": SCHEMA, "status": "off"}
    if not has_backends:
        # Classification is on but nothing can classify: the canary never runs.
        return {"v": SCHEMA, "status": "unavailable", "reason": "no_backends"}
    if result is None:
        return {"v": SCHEMA, "status": "pending"}
    out = dict(result)
    out["age_sec"] = max(0, now - int(result["at"]))
    out["fresh"] = out["age_sec"] <= max_age_sec
    if nonce:
        out["binding"] = binding(nonce, device_ref, result)
    return out
