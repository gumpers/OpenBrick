"""
Redact log messages that can echo a request line. Pure Python.

mitmproxy logs a few messages, independent of `flow_detail`, that include
raw request bytes: when an HTTP/1.1 client closes before finishing its
headers ("Client closed connection before completing request headers: <buf>")
or sends a malformed request line ("Bad HTTP request line: <line>"). Those
bytes can hold a path and query, which name what was viewed (and, for
Instagram, may belong to someone else's DM).

`install()` wraps the logging record factory once, so every record from any
logger is checked as it is created, before any handler or formatter. A
matching message keeps everything up to and including the marker, and loses the rest. The
same applies to any message that contains a raw HTTP request line
(`GET /...`, `POST /...`), wherever it comes from. Nothing else changes.
"""

from __future__ import annotations

import logging
import re
import traceback

REDACTED = "[redacted]"
# Known mitmproxy messages that carry request bytes after a fixed prefix.
_PREFIXES = (
    "Client closed connection before completing request headers",
    "Bad HTTP request line",
    "Bad HTTP request",
    "Invalid header line",
    "Invalid HTTP request",
    "Received invalid request",
)
# A raw request line anywhere in a message: method, space, an absolute path.
_REQUEST_LINE = re.compile(r"\b(GET|POST|HEAD|PUT|DELETE|OPTIONS|PATCH|CONNECT)\s+/\S*")

_installed = False


def scrub(message: str) -> str:
    """The message with request bytes removed; unchanged if there are none."""
    for marker in _PREFIXES:
        at = message.find(marker)
        if at != -1:
            # Keep what comes before (e.g. mitmproxy's "client address: ") and the marker itself.
            return f"{message[:at + len(marker)]}: {REDACTED}"
    if _REQUEST_LINE.search(message):
        return _REQUEST_LINE.sub(lambda m: f"{m.group(1)} {REDACTED}", message)
    return message


def install() -> None:
    """Wrap the record factory once (idempotent). Never raises."""
    global _installed
    if _installed:
        return
    original = logging.getLogRecordFactory()

    def factory(*args, **kwargs):  # noqa: ANN002, ANN003
        record = original(*args, **kwargs)
        try:
            message = record.getMessage()
            cleaned = scrub(message)
            exc = record.exc_info[1] if record.exc_info and record.exc_info is not True else None
            if exc is not None:
                # An exception's text can carry request data (a query fragment in a parse
                # error, say): keep the traceback frames and the type, drop the text, both in
                # the message ("Addon error: <text>") and in the traceback a formatter adds.
                text = str(exc)
                if text and text in cleaned:
                    cleaned = cleaned.replace(text, REDACTED)
                frames = "".join(traceback.format_tb(record.exc_info[2]))
                record.exc_text = (f"Traceback (most recent call last):\n{frames}"
                                   f"{type(exc).__name__}: {REDACTED}")
            if cleaned != message:
                record.msg, record.args = cleaned, ()
        except Exception:  # noqa: BLE001 - logging must never break
            pass
        return record

    logging.setLogRecordFactory(factory)
    _installed = True
