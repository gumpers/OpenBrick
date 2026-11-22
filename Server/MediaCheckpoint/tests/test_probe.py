"""Readiness probe: pure module, plus the addon hook when mitmproxy is present."""

from __future__ import annotations

import asyncio
import json
import os
import sys
import unittest

os.environ.setdefault("CLASSIFY", "1")
os.environ.setdefault("ALLOWED_CLIENT_IPS", "100.64.0.21")
os.environ.setdefault("APPLIANCE_CONFIG", "/tmp/still-media-test-no-config.json")
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "checkpoint"))

import probe  # noqa: E402

try:
    from mitmproxy import http  # noqa: E402
    from mitmproxy.test.tflow import tflow, treq  # noqa: E402
    import addon  # noqa: E402
    HAVE_MITMPROXY = True
except ImportError:
    HAVE_MITMPROXY = False

NONCE = "AbCdEfGhIjKlMnOp-_0123456789"


def body(path: str, **kw):
    args = dict(version="t", classify=True, filtered=True, classifier_ok=True, config_ok=True)
    args.update(kw)
    status, raw = probe.answer(path, **args)
    return status, json.loads(raw)


class ProbeModuleTests(unittest.TestCase):
    def test_is_probe_matches_exact_path_only(self):
        self.assertTrue(probe.is_probe("/.openbrick/probe"))
        self.assertTrue(probe.is_probe(f"/.openbrick/probe?n={NONCE}"))
        self.assertFalse(probe.is_probe("/.openbrick/probe/x"))
        self.assertFalse(probe.is_probe("/media/.openbrick/probe"))
        self.assertFalse(probe.is_probe("/.openbrick/probes"))

    def test_answer_echoes_nonce_and_reports_facts(self):
        status, b = body(f"/.openbrick/probe?n={NONCE}", classifier_ok=False, filtered=False)
        self.assertEqual(status, 200)
        self.assertEqual(b["marker"], probe.MARKER)
        self.assertEqual(b["schema"], probe.SCHEMA)
        self.assertEqual(b["nonce"], NONCE)
        self.assertIs(b["classifier_ok"], False)
        self.assertIs(b["filtered"], False)
        self.assertIs(b["config_ok"], True)

    def test_bad_or_missing_nonce_is_rejected(self):
        for path in ("/.openbrick/probe", "/.openbrick/probe?n=short",
                     "/.openbrick/probe?n=" + "a" * 65,
                     f"/.openbrick/probe?n={NONCE}&n={NONCE}",
                     "/.openbrick/probe?n=has%20space%20in%20it%20xx",
                     "/.openbrick/probe?n=<script>alert(1)</script>"):
            status, b = body(path)
            self.assertEqual(status, 400, path)
            self.assertEqual(b["error"], "bad_nonce")
            self.assertNotIn("nonce", b)

    def test_answer_contains_no_identifiers(self):
        _, raw = probe.answer(f"/.openbrick/probe?n={NONCE}", version="v", classify=True,
                              filtered=True, classifier_ok=None, config_ok=True)
        self.assertEqual(set(json.loads(raw)), {"marker", "schema", "nonce", "version", "classify",
                                                "filtered", "classifier_ok", "config_ok"})

    def test_classifier_status(self):
        self.assertIsNone(probe.classifier_status(False, {"a": {"ok": True}}))
        self.assertIsNone(probe.classifier_status(True, {}))
        self.assertTrue(probe.classifier_status(True, {"a": {"ok": False}, "b": {"ok": True}}))
        self.assertFalse(probe.classifier_status(True, {"a": {"ok": False}}))


def probe_flow(host: str = "pbs.twimg.com", ip: str = "100.64.0.21", path: str = f"/.openbrick/probe?n={NONCE}"):
    flow = tflow(req=treq(host=host, path=path))
    flow.client_conn.peername = (ip, 44321)
    flow.client_conn.sni = host
    return flow


@unittest.skipUnless(HAVE_MITMPROXY, "run in the checkpoint image")
class ProbeAddonTests(unittest.TestCase):
    def test_probe_is_answered_locally(self):
        checkpoint = addon.StillMediaCheckpoint()
        flow = probe_flow()
        checkpoint.request(flow)
        self.assertIsNotNone(flow.response)
        self.assertEqual(flow.response.status_code, 200)
        self.assertEqual(flow.response.headers["X-Still-Media"], "probe")
        self.assertEqual(flow.response.headers["Cache-Control"], "no-store")
        b = json.loads(flow.response.content)
        self.assertEqual(b["marker"], probe.MARKER)
        self.assertEqual(b["nonce"], NONCE)
        # Never rewritten for upstream.
        self.assertEqual(flow.request.path, f"/.openbrick/probe?n={NONCE}")

    def test_probe_response_is_not_classified(self):
        checkpoint = addon.StillMediaCheckpoint()
        flow = probe_flow()
        called = []
        original = addon.backends.classify
        addon.backends.classify = lambda *a, **k: called.append(True)
        try:
            checkpoint.request(flow)
            checkpoint.responseheaders(flow)
            asyncio.run(checkpoint.response(flow))
        finally:
            addon.backends.classify = original
        self.assertFalse(called)
        self.assertEqual(flow.response.headers["X-Still-Media"], "probe")

    def test_unknown_device_gets_no_marker(self):
        checkpoint = addon.StillMediaCheckpoint()
        flow = probe_flow(ip="100.64.0.99")
        checkpoint.request(flow)
        self.assertEqual(flow.response.status_code, 403)
        self.assertNotIn(probe.MARKER.encode(), flow.response.content)

    def test_probe_carries_this_devices_signals(self):
        checkpoint = addon.StillMediaCheckpoint()
        flow = probe_flow()
        checkpoint.request(flow)
        sig = json.loads(flow.response.content)["signals"]
        self.assertEqual(sig["v"], 1)
        self.assertEqual(sig["device_ref"], addon.signals_mod.device_ref("device-1"))
        self.assertEqual(set(sig["coverage"]), set(addon.POLICY.device_for_ip("100.64.0.21").platforms))
        self.assertEqual(set(sig["traffic"]), set(sig["coverage"]))
        self.assertLessEqual(abs(sig["now"] - __import__("time").time()), 5)

    def test_served_request_is_attributed_by_class_only(self):
        checkpoint = addon.StillMediaCheckpoint()
        ua = "Twitter/10.66 CFNetwork/1568.100.1 Darwin/24.0.0"
        flow = tflow(req=treq(host="pbs.twimg.com", path="/semantic_core_img/x.json"))
        flow.client_conn.peername = ("100.64.0.21", 44321)
        flow.client_conn.sni = "pbs.twimg.com"
        flow.request.headers["User-Agent"] = ua
        before = addon.ATTRIBUTION.for_device("device-1", ["x"])["x"]["n"].get("x-native", 0)
        checkpoint.request(flow)
        self.assertEqual(flow.metadata["still_ua_class"], "x-native")
        self.assertNotIn(ua, repr(flow.metadata))
        flow.response = http.Response.make(200, b"{}", {"Content-Type": "application/json"})
        asyncio.run(checkpoint.response(flow))
        after = addon.ATTRIBUTION.for_device("device-1", ["x"])["x"]
        self.assertEqual(after["n"]["x-native"], before + 1)
        self.assertIn("x-native", after["ok"])

    def test_probe_reports_this_devices_canary(self):
        checkpoint = addon.StillMediaCheckpoint()
        flow = probe_flow()
        checkpoint.request(flow)
        self.assertEqual(json.loads(flow.response.content)["signals"]["canary"]["status"], "pending")
        calls = []

        canary_headers = []

        def fake(chain, body, ct, url, **kw):
            calls.append(url)
            canary_headers.append((kw.get("extra_headers") or {}).get("X-Canary"))
            score = 0.02 if ct == "image/png" else 0.95
            return addon.backends.Verdict(explicit=score >= 0.5, score=score, decision="scored", backend=chain[0].name)

        original = addon.backends.classify
        addon.backends.classify = fake
        try:
            checkpoint.run_canary()
        finally:
            addon.backends.classify = original
        flow = probe_flow()
        checkpoint.request(flow)
        c = json.loads(flow.response.content)["signals"]["canary"]
        # No explicit fixture in the test environment: clean measured, status says why.
        self.assertEqual((c["status"], c["reason"]), ("unavailable", "fixture_missing"))
        self.assertIs(c["clean"]["image_blocked"], False)
        self.assertEqual(c["binding"], addon.canary_mod.binding(NONCE, addon.signals_mod.device_ref("device-1"), c))
        self.assertEqual(set(calls), {""})  # the canary sends no URL; it marks itself with X-Canary
        self.assertTrue(canary_headers)
        self.assertEqual(set(canary_headers), {"1"})

    def test_positive_hash_override_needs_the_integration_flag(self):
        good = addon.canary_mod.POSITIVE_SHA256
        self.assertEqual(addon._canary_positive_sha256({"CANARY_POSITIVE_SHA256": "ab" * 32}), good)
        self.assertEqual(addon._canary_positive_sha256({"CANARY_POSITIVE_SHA256": "ab" * 32,
                                                        "STILL_INTEGRATION_TEST": "0"}), good)
        self.assertEqual(addon._canary_positive_sha256({"CANARY_POSITIVE_SHA256": "ab" * 32,
                                                        "STILL_INTEGRATION_TEST": "1"}), "ab" * 32)
        self.assertEqual(addon._canary_positive_sha256({"STILL_INTEGRATION_TEST": "1"}), good)
        self.assertEqual(addon._canary_positive_sha256({}), good)

    def test_override_without_flag_is_warned_at_load(self):
        old = dict(os.environ)
        os.environ["CANARY_POSITIVE_SHA256"] = "ab" * 32
        os.environ.pop("STILL_INTEGRATION_TEST", None)
        try:
            with self.assertLogs("still-media", level="WARNING") as logs:
                addon.StillMediaCheckpoint().load(None)
        finally:
            os.environ.clear()
            os.environ.update(old)
        self.assertTrue(any("CANARY_POSITIVE_SHA256" in m and "ignored" in m for m in logs.output))

    def test_canary_unavailable_when_classify_on_but_no_backends(self):
        checkpoint = addon.StillMediaCheckpoint()
        original = addon.POLICY.backends
        addon.POLICY.backends = {}
        try:
            flow = probe_flow()
            checkpoint.request(flow)
        finally:
            addon.POLICY.backends = original
        c = json.loads(flow.response.content)["signals"]["canary"]
        self.assertEqual((c["status"], c["reason"]), ("unavailable", "no_backends"))

    def test_admin_signals_lists_every_device_without_binding(self):
        checkpoint = addon.StillMediaCheckpoint()

        def fake(chain, body, ct, url, **kw):
            score = 0.02 if ct == "image/png" else 0.95
            return addon.backends.Verdict(explicit=score >= 0.5, score=score, decision="scored", backend=chain[0].name)

        original_classify, original_dir = addon.backends.classify, addon.CANARY_DIR
        d = __import__("tempfile").mkdtemp()
        with open(os.path.join(d, "explicit.jpg"), "wb") as f:
            f.write(b"stand-in")
        original_sha = addon._CANARY_POSITIVE_SHA256
        addon.backends.classify, addon.CANARY_DIR = fake, d
        addon._CANARY_POSITIVE_SHA256 = __import__("hashlib").sha256(b"stand-in").hexdigest()
        try:
            checkpoint.run_canary()
        finally:
            addon.backends.classify, addon.CANARY_DIR = original_classify, original_dir
            addon._CANARY_POSITIVE_SHA256 = original_sha
        out = checkpoint.all_signals()
        # A real pass (which would carry a binding in a probe answer) is present, yet unbound here.
        self.assertTrue(all(sig["canary"]["status"] == "pass" for sig in out["devices"].values()))
        self.assertEqual(set(out["devices"]), set(addon.POLICY.devices))
        for sig in out["devices"].values():
            self.assertNotIn("binding", sig["canary"])
            self.assertIn("traffic", sig)

    def test_signals_path_on_the_proxy_is_never_answered_locally(self):
        # /signals exists only on the admin listener (admin.py). Through the proxy it is an
        # ordinary media-host path: routed upstream, never answered from this process.
        checkpoint = addon.StillMediaCheckpoint()
        for path in ("/signals", "/signals?x=1", "/.openbrick/signals", "/healthz", "/metrics"):
            flow = probe_flow(path=path)
            checkpoint.request(flow)
            self.assertIsNone(flow.response, path)
            self.assertEqual(flow.request.host, "pbs.twimg.com", path)

    def test_probe_itself_is_not_attributed(self):
        checkpoint = addon.StillMediaCheckpoint()
        flow = probe_flow()
        flow.request.headers["User-Agent"] = "Twitter/10.66 CFNetwork"
        before = addon.ATTRIBUTION.for_device("device-1", ["x"])["x"]["n"]
        checkpoint.request(flow)
        asyncio.run(checkpoint.response(flow))
        self.assertEqual(addon.ATTRIBUTION.for_device("device-1", ["x"])["x"]["n"], before)

    def test_unintercepted_host_gets_no_marker(self):
        checkpoint = addon.StillMediaCheckpoint()
        flow = probe_flow(host="example.com")
        checkpoint.request(flow)
        self.assertEqual(flow.response.status_code, 421)
        self.assertNotIn(probe.MARKER.encode(), flow.response.content)


if __name__ == "__main__":
    unittest.main()
