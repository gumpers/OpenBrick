"""
Read-only admin HTTP server: GET /healthz (JSON), GET /metrics
(Prometheus text) and GET /signals (each device's probe signals, JSON:
class counts, timestamps, canary; no URLs or User-Agents). Pure stdlib, no
mitmproxy import.

Access control is at the socket: `verify_request` drops any peer not in the
allowlist before a byte is read. There are no write endpoints.

Two listeners are started by the addon:
- the appliance's listen IP (tailnet or LAN), allowlist = admin.ips
- 127.0.0.1 inside the checkpoint's network namespace, for update.sh and
  `stilladm status` via `docker compose exec` (never reachable off-box)
"""

from __future__ import annotations

import datetime as _dt
import json
import logging
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Callable, Iterable, Optional

log = logging.getLogger("still-media")


class _Server(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, addr, handler, allowed: frozenset[str]) -> None:
        self.allowed = allowed
        super().__init__(addr, handler)

    def verify_request(self, request, client_address) -> bool:  # noqa: ANN001
        return client_address[0] in self.allowed


def _handler(health: Callable[[], dict], metrics: Callable[[], str],
             signals: Optional[Callable[[], dict]] = None):
    class H(BaseHTTPRequestHandler):
        server_version = "still-admin"
        sys_version = ""

        def do_GET(self) -> None:  # noqa: N802
            path = self.path.split("?", 1)[0]
            if path == "/healthz":
                data = health()
                body = (json.dumps(data, indent=2, sort_keys=True) + "\n").encode()
                self._send(200 if data.get("ok") else 503, body, "application/json")
            elif path == "/metrics":
                self._send(200, metrics().encode(), "text/plain; version=0.0.4")
            elif path == "/signals" and signals is not None:
                body = (json.dumps(signals(), indent=2, sort_keys=True) + "\n").encode()
                self._send(200, body, "application/json")
            else:
                self._send(404, b"not found\n", "text/plain")

        def _send(self, code: int, body: bytes, ctype: str) -> None:
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, fmt, *args) -> None:  # noqa: ANN001
            return  # no access log

    return H


def serve(
    host: str,
    port: int,
    allowed: Iterable[str],
    health: Callable[[], dict],
    metrics: Callable[[], str],
    signals: Optional[Callable[[], dict]] = None,
) -> Optional[ThreadingHTTPServer]:
    """Start a listener in a daemon thread. Returns None if it cannot bind."""
    allowed_set = frozenset(allowed)
    if not allowed_set:
        log.info(f"admin {host}:{port} not started (no allowed ips)")
        return None
    try:
        srv = _Server((host, port), _handler(health, metrics, signals), allowed_set)
    except OSError as e:
        log.warning(f"admin listener {host}:{port} failed: {e}")
        return None
    threading.Thread(target=srv.serve_forever, name=f"still-admin-{host}", daemon=True).start()
    log.info(f"admin listening on {host}:{port} for {len(allowed_set)} address(es)")
    return srv


def ca_info(crt_path: str, now: Optional[_dt.datetime] = None) -> dict:
    """Subject, SHA-256 fingerprint, expiry and name constraints of the
    public CA cert. Never touches the key."""
    try:
        out = subprocess.run(
            ["openssl", "x509", "-in", crt_path, "-noout", "-subject", "-enddate",
             "-fingerprint", "-sha256", "-ext", "nameConstraints"],
            capture_output=True, text=True, timeout=5,
        )
    except (OSError, subprocess.TimeoutExpired) as e:
        return {"error": type(e).__name__}
    if out.returncode != 0:
        return {"error": "unreadable"}
    info: dict = {"permitted": []}
    for line in out.stdout.splitlines():
        line = line.strip()
        if line.startswith("subject="):
            info["subject"] = line[len("subject="):].strip()
        elif line.startswith("notAfter="):
            raw = line[len("notAfter="):].strip()
            try:
                end = _dt.datetime.strptime(raw, "%b %d %H:%M:%S %Y %Z").replace(tzinfo=_dt.timezone.utc)
                now = now or _dt.datetime.now(_dt.timezone.utc)
                info["not_after"] = end.isoformat()
                info["days_remaining"] = (end - now).days
            except ValueError:
                info["not_after"] = raw
        elif "Fingerprint=" in line:
            info["sha256"] = line.split("=", 1)[1]
        elif line.startswith("DNS:"):
            info["permitted"].append(line[4:])
    return info
