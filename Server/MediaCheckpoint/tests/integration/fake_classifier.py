"""Fake classifier honouring docs/classifier-contract.md. Score comes from
the body; /work/down makes it answer 503 (an outage)."""
import http.server
import json
import os
import re
import threading
import time

# Load-test mode (bodies whose upstream path contains "/load/"): mimic the real
# classifier's shape. Video decode runs outside the inference slots, then
# inference holds one of MAX_CONCURRENT=3 slots; images only need a slot.
SLOTS = threading.BoundedSemaphore(3)


class H(http.server.BaseHTTPRequestHandler):
    def _json(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self._json(200, {"ok": True, "model": "fake", "device": "cpu", "runtime": "fake"})

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        with open("/work/headers.log", "a") as f:  # header names only, for the no-URL check
            f.write(" ".join(sorted(self.headers.keys())) + "\n")
        if os.path.exists("/work/down"):
            return self._json(503, {"error": "down"})
        raw_range = (self.headers.get("X-Range-Start") not in (None, "0")
                     and not self.headers.get("X-Header-Length"))
        if b"/load/" in body:
            video = (self.headers.get("X-Content-Type") or "").startswith("video/")
            if video:
                time.sleep(0.5)          # ffprobe/ffmpeg decode
            with SLOTS:
                time.sleep(1.0 if video else 0.1)
            with open("/work/load.log", "a") as f:
                f.write("video\n" if video else "image\n")
        hlen = int(self.headers.get("X-Header-Length", "0"))
        undecodable = {"explicit": False, "decision": "undecodable", "score": None, "reason": "undecodable"}
        if hlen:
            # Later byte range sent with the file's header: decodable.
            if body[4:8] != b"ftyp" or b"moov" not in body[:hlen]:
                return self._json(200, undecodable)
            with open("/work/ranged.log", "a") as f:
                f.write(f"start={self.headers.get('X-Range-Start')} hlen={hlen}\n")
        elif raw_range or b"NODECODE" in body:
            # A raw later range (no header) or bytes no decoder understands.
            return self._json(200, undecodable)
        m = re.search(rb"SCORE=([0-9.]+)", body)
        if m:
            s = float(m.group(1))
        elif body.startswith(b"\x89PNG\r\n\x1a\n") and self.headers.get("X-Canary") == "1":
            s = 0.02  # the canary's synthetic clean scene
        else:
            return self._json(200, undecodable)
        self._json(200, {"explicit": s >= 0.5, "decision": "explicit" if s >= 0.5 else "clean", "score": s})

    def log_message(self, *a):
        pass


http.server.ThreadingHTTPServer(("0.0.0.0", 8090), H).serve_forever()
