"""
Classifier backend chain. Pure Python (no mitmproxy import).

A device's chain is its preferred backend, then `classifier.order`
(Policy.backend_chain). Each backend is tried in turn:

- timeout, connection error, non-200, malformed JSON -> unavailable, try next
- any well-formed answer, including decision "undecodable" -> stop

Only when every backend is unavailable does the caller apply the device's
fail mode. Contract: docs/classifier-contract.md.
"""

from __future__ import annotations

import json
import logging
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from typing import Callable, Iterable, Optional

from policy import Backend

log = logging.getLogger("still-media")

_EXPLICIT_WORDS = {"explicit", "block", "deny"}
_CLEAN_WORDS = {"clean", "allow", "ok", "safe"}


@dataclass(frozen=True)
class Verdict:
    """A backend's answer. `score` is preferred; `explicit` is the backend's
    own call at its own threshold, used only when no score is given."""

    explicit: Optional[bool]
    score: Optional[float]
    decision: str
    backend: str
    reason: str = ""  # why a body was undecodable: audio, no-data, undecodable

    @property
    def undecodable(self) -> bool:
        return self.decision == "undecodable"


class Unavailable(Exception):
    pass


# (url, body, headers, timeout) -> (status, response bytes)
Transport = Callable[[str, bytes, dict, float], tuple[int, bytes]]


def _urllib_transport(url: str, body: bytes, headers: dict, timeout: float) -> tuple[int, bytes]:
    req = urllib.request.Request(url, data=body, headers=headers, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as e:
        return e.code, b""


def parse(payload: bytes, backend: str) -> Verdict:
    """Strict parse of a classifier response; raises Unavailable if malformed."""
    try:
        data = json.loads(payload.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as e:
        raise Unavailable(f"bad json: {type(e).__name__}") from None
    if not isinstance(data, dict):
        raise Unavailable("response is not an object")
    decision = str(data.get("decision", "")).lower()
    score = data.get("score")
    if score is not None:
        if isinstance(score, bool) or not isinstance(score, (int, float)) or not 0.0 <= float(score) <= 1.0:
            raise Unavailable("score out of range")
        score = float(score)
    if decision == "undecodable":
        return Verdict(explicit=False, score=None, decision=decision, backend=backend,
                       reason=str(data.get("reason") or ""))
    explicit = data.get("explicit")
    if explicit is not None and not isinstance(explicit, bool):
        raise Unavailable("explicit is not a bool")
    if explicit is None:
        if decision in _EXPLICIT_WORDS:
            explicit = True
        elif decision in _CLEAN_WORDS:
            explicit = False
        elif score is None:
            raise Unavailable("no explicit, score or known decision")
    return Verdict(explicit=explicit, score=score, decision=decision or "scored", backend=backend)


def classify(
    chain: Iterable[Backend],
    body: bytes,
    content_type: str,
    url: str,
    transport: Transport = _urllib_transport,
    observe: Optional[Callable[[str, float, bool], None]] = None,
    extra_headers: Optional[dict] = None,
) -> Optional[Verdict]:
    """First well-formed answer from the chain, or None if all unavailable.

    `observe(backend, seconds, ok)` is called per attempt (for metrics).
    """
    # No URL is sent: the classifier needs only the bytes and their type, and a backend other
    # than the local one must not learn what was viewed. `url` is kept in the signature for
    # callers and is not used.
    headers = {
        "Content-Type": "application/octet-stream",
        "X-Content-Type": content_type or "application/octet-stream",
        "X-Byte-Length": str(len(body)),
        **(extra_headers or {}),
    }
    for b in chain:
        started = time.monotonic()
        try:
            status, payload = transport(b.url, body, headers, b.timeout_sec)
            if status != 200:
                raise Unavailable(f"http {status}")
            verdict = parse(payload, b.name)
        except (Unavailable, OSError, TimeoutError, ValueError) as e:
            if observe:
                observe(b.name, time.monotonic() - started, False)
            # Error text only: never the URL or body.
            log.warning(f"classifier {b.name} unavailable: {e}")
            continue
        if observe:
            observe(b.name, time.monotonic() - started, True)
        return verdict
    return None


def health_url(classify_url: str) -> str:
    """Contract: /healthz sits beside /v1/classify."""
    base = classify_url.split("/v1/", 1)[0].rstrip("/")
    return base + "/healthz"


def probe(b: Backend, timeout: float = 3.0) -> dict:
    """GET the backend's /healthz. Never raises."""
    started = time.monotonic()
    try:
        with urllib.request.urlopen(health_url(b.url), timeout=timeout) as resp:
            info = json.loads(resp.read().decode("utf-8"))
        ok = resp.status == 200 and bool(info.get("ok", True))
        out = {"ok": ok}
        for k in ("model", "device", "runtime"):
            if k in info:
                out[k] = info[k]
    except Exception as e:  # noqa: BLE001 - health probe must never raise
        out = {"ok": False, "error": type(e).__name__}
    out["ms"] = int((time.monotonic() - started) * 1000)
    out["checked_at"] = int(time.time())
    return out
