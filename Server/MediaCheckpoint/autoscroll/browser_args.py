"""
Chromium launch arguments for the scroller. Pure Python.

Only the intercepted media hosts are routed to the checkpoint, inside this
browser only (host resolver rules); everything else resolves normally. Only
the checkpoint CA is trusted, by its SPKI hash: no blanket certificate
ignore, no system trust store change.
"""

from __future__ import annotations

import base64
import hashlib
import subprocess
from typing import Optional

MEDIA_HOSTS = ("pbs.twimg.com", "video.twimg.com", "*.cdninstagram.com", "*.fbcdn.net")
FORBIDDEN_FLAGS = ("--ignore-certificate-errors", "--allow-insecure-localhost", "--ignore-ssl-errors")


def resolver_rules(checkpoint_ip: str) -> str:
    return ", ".join(f"MAP {h} {checkpoint_ip}" for h in MEDIA_HOSTS)


def spki_sha256_b64(cert_pem: bytes) -> str:
    """base64(sha256(SubjectPublicKeyInfo DER)) of a PEM certificate, via openssl."""
    pub = subprocess.run(["openssl", "x509", "-pubkey", "-noout"], input=cert_pem,
                         capture_output=True, check=True).stdout
    der = subprocess.run(["openssl", "pkey", "-pubin", "-outform", "der"], input=pub,
                         capture_output=True, check=True).stdout
    return base64.b64encode(hashlib.sha256(der).digest()).decode()


def chromium_args(checkpoint_ip: str, ca_spki: str, extra: Optional[list[str]] = None) -> list[str]:
    args = [
        f"--host-resolver-rules={resolver_rules(checkpoint_ip)}",
        f"--ignore-certificate-errors-spki-list={ca_spki}",
        "--disable-quic",               # media over UDP would bypass the checkpoint
        "--mute-audio",                 # videos may autoplay, always muted
        "--autoplay-policy=user-gesture-required",
        "--no-first-run",
        # Keep feed content out of the persistent profile: a tiny cache on tmpfs, no crash dumps.
        "--disk-cache-dir=/tmp/chromium-cache",
        "--disk-cache-size=1048576",
        "--media-cache-size=1048576",
        "--disable-breakpad",
        "--disable-crash-reporter",
        "--disable-sync",
        "--disable-features=Translate,MediaRouter",
        "--lang=en-AU",
    ]
    args += extra or []
    bad = [a for a in args if a.split("=", 1)[0] in FORBIDDEN_FLAGS]
    if bad:
        raise ValueError("blanket certificate flags are not allowed")
    return args
