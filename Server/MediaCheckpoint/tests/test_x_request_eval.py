"""Exercise the X evaluation command with a deterministic local classifier."""

import csv
import http.server
import json
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path


class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        body = b'{"score": 0.9, "decision": "explicit"}'
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class EvaluationTest(unittest.TestCase):
    def test_baseline_and_candidate_measure_same_samples(self):
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            with tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                (root / "avatar.jpg").write_bytes(b"avatar")
                (root / "post.jpg").write_bytes(b"post")
                with (root / "manifest.csv").open("w", newline="") as f:
                    w = csv.writer(f)
                    w.writerow(["file", "path", "content_type", "category", "should_block"])
                    w.writerow(["avatar.jpg", "/profile_images/1/a.jpg", "image/jpeg", "avatar", "0"])
                    w.writerow(["post.jpg", "/media/a.jpg", "image/jpeg", "post", "1"])
                script = Path(__file__).parent / "eval" / "x_request_eval.py"
                outputs = []
                for routing in ("baseline", "candidate"):
                    result = subprocess.check_output([
                        sys.executable, str(script), "--manifest", str(root / "manifest.csv"), "--dir", tmp,
                        "--classifier", f"http://127.0.0.1:{server.server_port}/v1/classify",
                        "--routing", routing, "--out", str(root / (routing + ".jsonl")),
                    ])
                    outputs.append(json.loads(result))
                before, after = outputs
                self.assertEqual((before["tp"], before["fp"], before["classified"]), (1, 1, 2))
                self.assertEqual((after["tp"], after["fp"], after["classified"]), (1, 0, 1))
                self.assertEqual(after["recall"], 1.0)
        finally:
            server.shutdown()
            server.server_close()


if __name__ == "__main__":
    unittest.main()
