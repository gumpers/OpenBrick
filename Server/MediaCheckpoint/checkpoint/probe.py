"""Readiness probe answered by the checkpoint itself.

The OpenBrick app proves the whole Desktop PC path in one request:

    GET https://pbs.twimg.com/.openbrick/probe?n=<nonce>

Only this checkpoint can answer it with the marker below, because:

- split DNS must send the media host to this node (otherwise the real CDN
  answers, without the marker);
- the phone must trust the name-constrained CA (otherwise TLS fails before
  any request is made);
- the phone must be an enabled device (otherwise the connection is dropped
  or refused with 403 before this code runs).

The nonce is echoed so a cached or replayed answer cannot pass. The probe is
answered locally and never forwarded upstream. The answer contains no media,
URLs, IP addresses, User-Agents or device labels; the app already knows which
device it is.

Proof signals (schema 1, additive)
----------------------------------
`signals` is optional and additive, so an app that predates it still parses
the answer (it ignores unknown keys; `schema` stays 1). Every field is a fact
for diagnostics, not a readiness verdict; see docs/x-proof-signals.md.

- `v`: signals schema; `now`: the checkpoint's clock (unix seconds), so the
  app can age timestamps without trusting its own clock;
- `device_ref`: pseudonym of the device policy that answered (signals.py);
- `coverage`: the pinning tripwire over this device's own connections;
- `traffic`: per platform, last-served time and count per User-Agent class,
  and the last TLS refusal (signals.Attribution);
- `canary`: when present, the classifier canary for this device.
"""

from __future__ import annotations

import json
import re
from typing import Optional
from urllib.parse import parse_qs

PATH = "/.openbrick/probe"
MARKER = "openbrick-checkpoint"
SCHEMA = 1
CONTENT_TYPE = "application/json"
# CheckpointProbe.maxBodyBytes in the app.
MAX_BODY_BYTES = 4096

_NONCE = re.compile(r"[A-Za-z0-9_-]{16,64}")


def is_probe(path: str) -> bool:
    """True for the probe path, with or without a query string."""
    return path.split("?", 1)[0] == PATH


def nonce_from(path: str) -> Optional[str]:
    """The single, well-formed `n` parameter, or None."""
    if "?" not in path:
        return None
    values = parse_qs(path.split("?", 1)[1], keep_blank_values=True).get("n", [])
    if len(values) != 1 or not _NONCE.fullmatch(values[0]):
        return None
    return values[0]


def answer(
    path: str,
    *,
    version: str,
    classify: bool,
    filtered: bool,
    classifier_ok: Optional[bool],
    config_ok: bool,
    signals: Optional[dict] = None,
) -> tuple[int, bytes]:
    """Status code and JSON body for a probe request.

    `classifier_ok` is None when classification is off or no probe result
    exists yet. The app, not the checkpoint, decides whether the result
    counts as ready; this only reports facts.
    """
    nonce = nonce_from(path)
    if nonce is None:
        body = {"marker": MARKER, "schema": SCHEMA, "error": "bad_nonce"}
        return 400, json.dumps(body, separators=(",", ":")).encode()
    body = {
        "marker": MARKER,
        "schema": SCHEMA,
        "nonce": nonce,
        "version": version,
        "classify": classify,
        "filtered": filtered,
        "classifier_ok": classifier_ok,
        "config_ok": config_ok,
    }
    if signals is not None:
        body["signals"] = signals
    raw = json.dumps(body, separators=(",", ":")).encode()
    if len(raw) > MAX_BODY_BYTES and signals is not None:
        # Apps reject bodies over 4096 bytes as "not the checkpoint". Never
        # let diagnostics break readiness: drop them and say so.
        body["signals"] = {"v": signals.get("v"), "error": "too_large"}
        raw = json.dumps(body, separators=(",", ":")).encode()
    return 200, raw


def classifier_status(classify: bool, backend_health: dict[str, dict]) -> Optional[bool]:
    """Any backend healthy at its last probe; None if unknown or not used."""
    if not classify or not backend_health:
        return None
    return any(h.get("ok") for h in backend_health.values())
