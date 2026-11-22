"""Fake media CDN for the integration test. Body carries the score the fake
classifier will return (from ?s=), so verdicts are deterministic."""
import http.server
import ssl
import struct
import sys
from urllib.parse import parse_qs, urlparse

LOG = "/work/upstream.log"


class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        u = urlparse(self.path)
        s = parse_qs(u.query).get("s", ["0.0"])[0]
        with open(LOG, "a") as f:
            f.write(f"{self.headers.get('Host')} {u.path}\n")
        body = b"\xff\xd8\xff" + f" SCORE={s} host={self.headers.get('Host')} path={u.path}".encode()
        q = parse_qs(u.query)
        if "bytestart" in q:
            # Progressive MP4 in byte ranges (Instagram style). Range 0 starts
            # with ftyp+moov and runs into mdat; later ranges are raw mdat.
            tag = f" SCORE={s} path={u.path}".encode()
            if q["bytestart"][0] == "0":
                box = lambda t, p=b"": struct.pack(">I", 8 + len(p)) + t + p
                body = box(b"ftyp", b"isom") + box(b"moov", b"HDR" + b"\0" * 40) + struct.pack(">I", 1 << 20) + b"mdat" + tag
            else:
                body = tag
        ctype = "video/mp4" if u.path.endswith(".mp4") else "image/jpeg"
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Alt-Svc", 'h3=":443"; ma=86400')
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


srv = http.server.ThreadingHTTPServer(("0.0.0.0", 443), H)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain("/work/upstream.crt", "/work/upstream.key")
srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
print("upstream ready", file=sys.stderr, flush=True)
srv.serve_forever()
