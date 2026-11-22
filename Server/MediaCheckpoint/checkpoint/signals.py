"""
Proof signals for the readiness probe. Pure Python (no mitmproxy import).

Diagnostics only: nothing here decides whether media is shown, and nothing
here unlocks an app. The OpenBrick app's media gate stays fail-closed; these
signals are evidence for a later decision.

Native-app attribution
----------------------
Each request's `User-Agent` is reduced to one fixed class word
(`ua_class`). The raw string is never stored, logged or returned. Per device
and platform the checkpoint keeps, for each class, the time of the last
request it served and a count, plus the time of the last TLS refusal (the
pinning tripwire's event). Refusals happen before any HTTP request, so no
User-Agent exists for them: they are per device and platform, not per class.

Persisted as one small JSON file under the cache volume (the only writable
state the live deployment mounts), so a restart keeps the history. Keys are
operator-chosen device ids and platform names; values are timestamps and
counts. No URLs, paths, hosts beyond the platform name, IPs or media.
"""

from __future__ import annotations

import hashlib
import json
import logging
import os
import re
import threading
import time
from typing import Callable, Optional

log = logging.getLogger("still-media")

# `media-player` is iOS's shared AVFoundation stack (AppleCoreMedia). X and
# Safari both fetch HLS video with it, so it cannot be attributed to an app
# from the User-Agent alone and is never counted as native.
CLASSES = ("x-native", "instagram-native", "browser", "media-player", "other")
NATIVE = {"x": "x-native", "instagram": "instagram-native"}

# Product tokens at the start of the string (CFNetwork apps) or the X iOS
# bundle id anywhere. A Mozilla-prefixed string is a web view or browser,
# including the X and Instagram in-app browsers, and is classed `browser`.
_X_NATIVE = re.compile(r"^(?:Twitter|Twitter-iPhone|Twitter-iPad|TwitterAndroid|X)(?:/|\s)", re.I)
_X_BUNDLE = re.compile(r"com\.atebits\.Tweetie2", re.I)
_IG_NATIVE = re.compile(r"^Instagram(?:/|\s)", re.I)
_MEDIA_PLAYER = re.compile(r"^(?:AppleCoreMedia|AVPlayer)/", re.I)
_BROWSER = re.compile(r"^Mozilla/\d")

SCHEMA = 1
_MAX_DEVICES = 256
_MAX_TS_AHEAD_SEC = 300


def ua_class(user_agent: Optional[str]) -> str:
    """One of CLASSES. Never returns or keeps any part of the input."""
    ua = (user_agent or "").strip()
    if not ua:
        return "other"
    if _BROWSER.match(ua):
        return "browser"
    if _X_NATIVE.match(ua) or _X_BUNDLE.search(ua):
        return "x-native"
    if _IG_NATIVE.match(ua):
        return "instagram-native"
    if _MEDIA_PLAYER.match(ua):
        return "media-player"
    return "other"


def device_ref(device_id: str) -> str:
    """Stable pseudonym for a device id, so a probe answer names which policy
    it was computed for without carrying the operator's label."""
    return hashlib.sha256(b"openbrick-device-ref\0" + device_id.encode()).hexdigest()[:16]


class Attribution:
    """Last-seen times per device, platform and User-Agent class."""

    def __init__(self, directory: Optional[str], *, flush_every_sec: float = 30.0,
                 clock: Callable[[], float] = time.time) -> None:
        self.path = os.path.join(directory, "attribution.json") if directory else None
        self.flush_every_sec = flush_every_sec
        self._clock = clock
        self._lock = threading.Lock()
        self._data: dict[str, dict[str, dict]] = {}
        self._dirty = False
        self._flushed = 0.0
        self._load()

    # --- recording -------------------------------------------------------

    def success(self, device: str, platform: str, cls: str) -> None:
        """A request from this class was served through the checkpoint."""
        if cls not in CLASSES:
            cls = "other"
        now = int(self._clock())
        with self._lock:
            entry = self._entry(device, platform)
            if entry is None:
                return
            entry["ok"][cls] = now
            entry["n"][cls] = entry["n"].get(cls, 0) + 1
            self._dirty = True
        self.flush()

    def refusal(self, device: str, platform: str) -> None:
        """A TLS connection was refused or closed with no request."""
        now = int(self._clock())
        with self._lock:
            entry = self._entry(device, platform)
            if entry is None:
                return
            entry["refused"] = now
            entry["refused_n"] = entry.get("refused_n", 0) + 1
            self._dirty = True
        self.flush()

    def _entry(self, device: str, platform: str) -> Optional[dict]:
        if not device or not platform:
            return None
        dev = self._data.get(device)
        if dev is None:
            if len(self._data) >= _MAX_DEVICES:
                return None
            dev = self._data[device] = {}
        return dev.setdefault(platform, {"ok": {}, "n": {}, "refused": None, "refused_n": 0})

    # --- reading -----------------------------------------------------------

    def for_device(self, device: str, platforms: list[str]) -> dict:
        """This device's history for these platforms, in probe shape."""
        out: dict[str, dict] = {}
        with self._lock:
            dev = self._data.get(device, {})
            for p in platforms:
                e = dev.get(p) or {"ok": {}, "n": {}, "refused": None, "refused_n": 0}
                out[p] = {
                    "ok": {c: e["ok"][c] for c in CLASSES if c in e["ok"]},
                    "n": {c: e["n"][c] for c in CLASSES if c in e["n"]},
                    "refused": e.get("refused"),
                    "refused_n": e.get("refused_n", 0),
                }
        return out

    # --- persistence -------------------------------------------------------

    def flush(self, force: bool = False) -> None:
        if not self.path:
            return
        now = self._clock()
        with self._lock:
            if not self._dirty or (not force and now - self._flushed < self.flush_every_sec):
                return
            payload = json.dumps({"v": SCHEMA, "devices": self._data}, separators=(",", ":"), sort_keys=True)
            self._dirty = False
            self._flushed = now
        try:
            os.makedirs(os.path.dirname(self.path), exist_ok=True)
            tmp = self.path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                f.write(payload)
            os.replace(tmp, self.path)
        except OSError as e:
            log.warning(f"attribution write failed: {e}")

    def _load(self) -> None:
        """Strict: anything malformed is dropped, never trusted."""
        if not self.path:
            return
        try:
            with open(self.path, "r", encoding="utf-8") as f:
                raw = json.load(f)
        except (OSError, ValueError):
            return
        if not isinstance(raw, dict) or raw.get("v") != SCHEMA or not isinstance(raw.get("devices"), dict):
            return
        limit = self._clock() + _MAX_TS_AHEAD_SEC

        def ts(v) -> Optional[int]:  # noqa: ANN001
            if isinstance(v, bool) or not isinstance(v, (int, float)) or not 0 < v <= limit:
                return None
            return int(v)

        def count(v) -> int:  # noqa: ANN001
            return int(v) if isinstance(v, int) and not isinstance(v, bool) and v >= 0 else 0

        for device, plats in list(raw["devices"].items())[:_MAX_DEVICES]:
            if not isinstance(device, str) or not isinstance(plats, dict):
                continue
            for platform, e in plats.items():
                if not isinstance(platform, str) or not isinstance(e, dict):
                    continue
                ok = e.get("ok") if isinstance(e.get("ok"), dict) else {}
                n = e.get("n") if isinstance(e.get("n"), dict) else {}
                entry = {
                    "ok": {c: t for c in CLASSES if (t := ts(ok.get(c))) is not None},
                    "n": {c: count(n.get(c)) for c in CLASSES if c in n},
                    "refused": ts(e.get("refused")),
                    "refused_n": count(e.get("refused_n")),
                }
                self._data.setdefault(device, {})[platform] = entry
