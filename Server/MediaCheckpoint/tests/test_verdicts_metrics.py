"""Tests for checkpoint/verdicts.py, metrics.py and admin.py."""

import json
import os
import sys
import tempfile
import unittest
import urllib.error
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "checkpoint"))

import admin  # noqa: E402
from metrics import Metrics  # noqa: E402
from policy import DevicePolicy  # noqa: E402
from verdicts import VerdictCache, cache_key  # noqa: E402


def dev(threshold):
    return DevicePolicy("d", ("1.1.1.1",), ("x",), threshold, "closed", "counts", None)


class VerdictCacheTests(unittest.TestCase):
    def test_image_body_cache_shares_variants_but_not_different_bytes(self):
        a = cache_key("https://pbs.twimg.com/media/a?name=small", b"image", content_only=True)
        self.assertEqual(a, cache_key("https://pbs.twimg.com/media/a?name=large", b"image", content_only=True))
        self.assertNotEqual(a, cache_key("https://pbs.twimg.com/media/a?name=small", b"other", content_only=True))
        self.assertNotEqual(a, cache_key("https://pbs.twimg.com/media/a?name=small", b"image", content_only=True, context="different backend"))
        self.assertNotEqual(cache_key("one", b"video"), cache_key("two", b"video"))

    def test_score_shared_across_thresholds_and_persisted(self):
        with tempfile.TemporaryDirectory() as t:
            c = VerdictCache(t)
            k = cache_key("https://pbs.twimg.com/media/a.jpg", b"bytes")
            c.put(k, 0.4, False)
            hit = VerdictCache(t).get(k)  # fresh instance: from disk
            self.assertEqual(hit.score, 0.4)
            self.assertTrue(dev(0.35).decide(hit.score, hit.explicit))
            self.assertFalse(dev(0.5).decide(hit.score, hit.explicit))
            # Nothing on disk but hashes and numbers.
            for name in os.listdir(t):
                self.assertRegex(name, r"^[0-9a-f]{64}\.json$")
                with open(os.path.join(t, name)) as f:
                    self.assertEqual(set(json.load(f)), {"score", "explicit", "ts"})

    def test_reads_prototype_entries(self):
        with tempfile.TemporaryDirectory() as t:
            with open(os.path.join(t, "k.json"), "w") as f:
                json.dump({"explicit": True, "ts": __import__("time").time()}, f)
            hit = VerdictCache(t).get("k")
            self.assertIsNone(hit.score)
            self.assertTrue(dev(0.9).decide(hit.score, hit.explicit))

    def test_flags_keep_highest_score(self):
        c = VerdictCache(None)
        c.raise_flag("ext_tw_video:1", 0.4, False)
        c.raise_flag("ext_tw_video:1", 0.9, True)
        c.raise_flag("ext_tw_video:1", 0.6, True)
        self.assertEqual(c.flag("ext_tw_video:1").score, 0.9)
        self.assertIsNone(c.flag("ext_tw_video:2"))

    def test_ttl(self):
        c = VerdictCache(None, ttl_sec=0)
        c.put("k", 0.9, True)
        self.assertIsNone(c.get("k"))


class MetricsTests(unittest.TestCase):
    def test_tripwire(self):
        now = [1000.0]
        m = Metrics(window_sec=60, min_events=3, clock=lambda: now[0])
        self.assertEqual(m.coverage(["x"])["x"]["state"], "idle")
        m.tls("iphone", "x", True)
        for _ in range(3):
            m.tls("iphone", "x", False)
        self.assertEqual(m.coverage(["x"])["x"]["state"], "degraded")
        now[0] += 120  # window passes
        self.assertEqual(m.coverage(["x"])["x"]["state"], "idle")
        m.tls("iphone", "x", False)
        self.assertEqual(m.coverage(["x"])["x"]["state"], "ok")  # below min_events

    def test_prometheus_text(self):
        m = Metrics()
        m.request("x", "blocked")
        m.backend("vit", 0.3, True)
        m.backend("light", 1.0, False)
        m.tls("iphone", "instagram", False)
        text = m.prometheus(["x", "instagram"], "v1.0.0", {"still_ca_days_remaining": ("h", [({}, 800)])})
        self.assertIn('still_requests_total{outcome="blocked",platform="x"} 1', text)
        self.assertIn('still_classifier_latency_seconds_bucket{backend="vit",le="0.5"} 1', text)
        self.assertIn('still_classifier_latency_seconds_bucket{backend="vit",le="0.25"} 0', text)
        self.assertIn('still_classifier_errors_total{backend="light"} 1', text)
        self.assertIn('still_coverage_ok{platform="x"} 1', text)
        self.assertIn("still_ca_days_remaining 800", text)
        self.assertNotIn("http", text)


class AdminServerTests(unittest.TestCase):
    def test_allowlist_and_endpoints(self):
        srv = admin.serve("127.0.0.1", 0, {"127.0.0.1"}, lambda: {"ok": True}, lambda: "m 1\n")
        port = srv.server_address[1]
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/healthz", timeout=3) as r:
                self.assertEqual(json.load(r), {"ok": True})
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/metrics", timeout=3) as r:
                self.assertEqual(r.read(), b"m 1\n")
            with self.assertRaises(urllib.error.HTTPError) as e:
                urllib.request.urlopen(f"http://127.0.0.1:{port}/other", timeout=3)
            e.exception.close()
        finally:
            srv.shutdown()

    def test_signals_endpoint_only_when_provided(self):
        srv = admin.serve("127.0.0.1", 0, {"127.0.0.1"}, lambda: {"ok": True}, lambda: "",
                          lambda: {"devices": {"d": {"v": 1}}})
        bare = admin.serve("127.0.0.1", 0, {"127.0.0.1"}, lambda: {"ok": True}, lambda: "")
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{srv.server_address[1]}/signals", timeout=3) as r:
                self.assertEqual(json.load(r), {"devices": {"d": {"v": 1}}})
            with self.assertRaises(urllib.error.HTTPError) as e:
                urllib.request.urlopen(f"http://127.0.0.1:{bare.server_address[1]}/signals", timeout=3)
            self.assertEqual(e.exception.code, 404)
            e.exception.close()
        finally:
            srv.shutdown()
            bare.shutdown()

    def test_refuses_unlisted_peer(self):
        srv = admin.serve("127.0.0.1", 0, {"10.9.9.9"}, lambda: {"ok": True}, lambda: "")
        port = srv.server_address[1]
        try:
            with self.assertRaises((urllib.error.URLError, ConnectionError, OSError)):
                urllib.request.urlopen(f"http://127.0.0.1:{port}/healthz", timeout=3).read()
        finally:
            srv.shutdown()

    def test_unhealthy_is_503(self):
        srv = admin.serve("127.0.0.1", 0, {"127.0.0.1"}, lambda: {"ok": False}, lambda: "")
        port = srv.server_address[1]
        try:
            with self.assertRaises(urllib.error.HTTPError) as e:
                urllib.request.urlopen(f"http://127.0.0.1:{port}/healthz", timeout=3)
            self.assertEqual(e.exception.code, 503)
            e.exception.close()
        finally:
            srv.shutdown()

    def test_ca_info_reads_public_cert(self):
        import subprocess
        with tempfile.TemporaryDirectory() as t:
            key, crt = os.path.join(t, "k"), os.path.join(t, "c")
            cnf = os.path.join(t, "cnf")
            with open(cnf, "w") as f:
                f.write("[req]\nprompt=no\ndistinguished_name=dn\n[dn]\nCN=Test CA\n[v3]\n"
                        "basicConstraints=critical,CA:TRUE,pathlen:0\n"
                        "nameConstraints=critical,permitted;DNS:pbs.twimg.com,permitted;DNS:.fbcdn.net\n")
            subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                            "-nodes", "-keyout", key, "-out", crt, "-days", "30", "-config", cnf,
                            "-extensions", "v3"], check=True, capture_output=True)
            info = admin.ca_info(crt)
            self.assertIn("Test CA", info["subject"])
            self.assertIn(info["days_remaining"], (29, 30))
            self.assertEqual(info["permitted"], ["pbs.twimg.com", ".fbcdn.net"])
            self.assertEqual(len(info["sha256"].split(":")), 32)


if __name__ == "__main__":
    unittest.main()
