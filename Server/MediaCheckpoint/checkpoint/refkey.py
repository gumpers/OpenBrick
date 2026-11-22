"""
Per-appliance secret for the hashed media refs in block log lines. Pure Python.

A ref is HMAC-SHA256(secret, media key or URL), first 16 hex characters. An
unkeyed hash of a public media id could be checked against a guess ("was
this post viewed?"); with a secret that never leaves the box, a ref only
links log lines to each other on this appliance.

The secret is 32 random bytes in a file under the checkpoint's writable
state, created on first start with mode 0600: written to an exclusive temp
file, fsynced, then linked into place, so a crash or full disk never leaves
a partial key and two processes can't race. A malformed key is replaced; a
symlink is refused; a loose mode is tightened to 0600. It is never logged, never returned by any endpoint,
and never part of a backup made by this module. If the file can't be read
or created, an in-memory secret is used for this run (refs then don't match
across restarts) and a warning without the path's contents is logged.
"""

from __future__ import annotations

import hashlib
import hmac
import logging
import os
import secrets
from typing import Optional

log = logging.getLogger("still-media")

KEY_BYTES = 32


def _read(path: str) -> Optional[bytes]:
    """The key file's bytes, refusing symlinks; None if missing. Tightens a loose mode to 0600."""
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
    except FileNotFoundError:
        return None
    try:
        st = os.fstat(fd)
        if st.st_mode & 0o077:
            os.fchmod(fd, 0o600)
            log.warning("ref key had a loose mode; set to 0600")
        return os.read(fd, KEY_BYTES + 1)
    finally:
        os.close(fd)


def _write_new(path: str, replace: bool) -> bytes:
    """Write a fresh key crash-safely: temp file (0600, exclusive), fsync, then link into place
    (never overwrites another process's key) or, to repair a bad file, an atomic replace."""
    key = secrets.token_bytes(KEY_BYTES)
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    tmp = f"{path}.{os.getpid()}.{secrets.token_hex(4)}.tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
    try:
        os.write(fd, key)
        os.fsync(fd)
    finally:
        os.close(fd)
    try:
        if replace:
            os.replace(tmp, path)
        else:
            os.link(tmp, path)  # fails if another process created it first
    finally:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
    return key


def load_or_create(path: Optional[str]) -> bytes:
    """The secret at `path`, creating it (0600) if missing or repairing it if malformed.
    Never raises; falls back to a per-run key, logging only the error type."""
    if not path:
        return secrets.token_bytes(KEY_BYTES)
    try:
        key = _read(path)
        if key is not None and len(key) == KEY_BYTES:
            return key
        try:
            new = _write_new(path, replace=key is not None)
        except FileExistsError:
            key = _read(path)  # another process won the race
            if key is not None and len(key) == KEY_BYTES:
                return key
            raise
        log.info("ref key replaced (malformed)" if key is not None else "ref key created")
        return new
    except Exception as e:  # noqa: BLE001 - must never stop the proxy
        log.warning(f"ref key unavailable ({type(e).__name__}); using a per-run key")
        return secrets.token_bytes(KEY_BYTES)


def media_ref(key: bytes, value: str) -> str:
    """Hashed reference for a block log line: stable on this appliance, not checkable elsewhere."""
    return hmac.new(key, value.encode("utf-8", errors="replace"), hashlib.sha256).hexdigest()[:16]
