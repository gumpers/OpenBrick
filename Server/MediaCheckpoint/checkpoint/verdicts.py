"""
Verdict cache. Pure Python (no mitmproxy import).

Entries hold a backend's score (and its own explicit bool for backends that
give no score), never media bytes or URLs: keys are SHA-256 hashes. Each
device applies its own threshold at decision time (DevicePolicy.decide), so
devices with different thresholds share one entry.

Sticky media flags ("this video/thumbnail scored high") keep the highest
score seen for a media key. A device blocks a flagged key unfetched only if
that score clears its own threshold.

Classifier outages are never cached.
"""

from __future__ import annotations

import hashlib
import json
import logging
import os
import threading
import time
from collections import OrderedDict
from dataclasses import dataclass
from typing import Optional

log = logging.getLogger("still-media")


@dataclass(frozen=True)
class Cached:
    score: Optional[float]
    explicit: Optional[bool]
    ts: float


def cache_key(url: str, body: bytes, *, content_only: bool = False, context: str = "") -> str:
    """Hash the full input. Still images can share results across URLs.

    Video ranges remain URL-scoped because their position and decoding
    context can change the result even when a fragment's bytes match.
    """
    h = hashlib.sha256()
    h.update(b"image\0" if content_only else b"range\0" + url.encode("utf-8", errors="replace") + b"\0")
    h.update(context.encode("utf-8", errors="replace") + b"\0")
    h.update(body)
    return h.hexdigest()


def flag_id(mkey: str) -> str:
    return "flag-" + hashlib.sha256(mkey.encode()).hexdigest()


class VerdictCache:
    def __init__(self, directory: Optional[str], ttl_sec: float = 86400.0, max_memory: int = 50_000) -> None:
        self.dir = directory
        self.ttl = ttl_sec
        self.max_memory = max_memory
        self._lock = threading.Lock()
        self._mem: dict[str, Cached] = {}

    def get(self, key: str) -> Optional[Cached]:
        now = time.time()
        with self._lock:
            hit = self._mem.get(key)
        if hit and now - hit.ts < self.ttl:
            return hit
        if not self.dir:
            return None
        try:
            with open(os.path.join(self.dir, f"{key}.json"), "r", encoding="utf-8") as f:
                data = json.load(f)
            ts = float(data.get("ts", 0))
            if now - ts >= self.ttl:
                return None
            score = data.get("score")
            explicit = data.get("explicit")
            entry = Cached(
                score=None if score is None else float(score),
                explicit=None if explicit is None else bool(explicit),
                ts=ts,
            )
        except (OSError, ValueError, TypeError, json.JSONDecodeError):
            return None
        self._remember(key, entry)
        return entry

    def put(self, key: str, score: Optional[float], explicit: Optional[bool]) -> Cached:
        entry = Cached(score=score, explicit=explicit, ts=time.time())
        self._remember(key, entry)
        if self.dir:
            try:
                os.makedirs(self.dir, exist_ok=True)
                path = os.path.join(self.dir, f"{key}.json")
                tmp = path + ".tmp"
                with open(tmp, "w", encoding="utf-8") as f:
                    json.dump({"score": score, "explicit": explicit, "ts": entry.ts}, f)
                os.replace(tmp, path)
            except OSError as e:
                log.warning(f"cache write failed: {e}")
        return entry

    def raise_flag(self, mkey: str, score: Optional[float], explicit: Optional[bool]) -> None:
        """Keep the strongest evidence seen for this media key."""
        fid = flag_id(mkey)
        old = self.get(fid)
        if old is not None:
            if score is None and old.score is not None:
                return
            if score is not None and old.score is not None and old.score >= score:
                return
        self.put(fid, score, explicit)

    def flag(self, mkey: str) -> Optional[Cached]:
        return self.get(flag_id(mkey))

    def _remember(self, key: str, entry: Cached) -> None:
        with self._lock:
            if len(self._mem) >= self.max_memory and key not in self._mem:
                # Drop the oldest tenth; disk still has them.
                for k in sorted(self._mem, key=lambda k: self._mem[k].ts)[: self.max_memory // 10]:
                    del self._mem[k]
            self._mem[key] = entry


class VideoEvidence:
    """Distinct positive segments seen per video, for the confirmation rule.

    A video segment needs corroboration before it can stop playback: the
    rule holds once `confirmations` distinct positive segments (a positive
    thumbnail counts as one) are in hand within `ttl_sec`. Keys are hashes
    and segment window ids; never media bytes or URLs. Shared by the addon
    and the classifier canary so both apply the same rule.
    """

    def __init__(self, confirmations: int, ttl_sec: float = 30.0, max_videos: int = 512,
                 clock=time.monotonic) -> None:  # noqa: ANN001
        self.confirmations = max(1, int(confirmations))
        self.ttl_sec = ttl_sec
        self.max_videos = max_videos
        self._clock = clock
        self._seen: "OrderedDict[str, OrderedDict[str, tuple[Optional[float], Optional[bool], float]]]" = OrderedDict()

    def confirmed(self, scope: Optional[str], segment_id: str, score: Optional[float],
                  explicit: Optional[bool], decide, thumbnail_hit: bool = False) -> bool:  # noqa: ANN001
        if not scope:
            return True
        evidence = self._seen.setdefault(scope, OrderedDict())
        now = self._clock()
        for old_key, (_, _, seen) in list(evidence.items()):
            if now - seen > self.ttl_sec:
                del evidence[old_key]
        evidence[segment_id] = (score, explicit, now)
        evidence.move_to_end(segment_id)
        self._seen.move_to_end(scope)
        while len(self._seen) > self.max_videos:
            self._seen.popitem(last=False)
        while len(evidence) > self.confirmations:
            evidence.popitem(last=False)
        hits = sum(1 for s, e, _ in evidence.values() if decide(s, e))
        return hits + (1 if thumbnail_hit else 0) >= self.confirmations
