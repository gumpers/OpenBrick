"""Proof signals: User-Agent classes, attribution store, per-device coverage."""

from __future__ import annotations

import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "checkpoint"))

import metrics  # noqa: E402
import probe  # noqa: E402
import signals  # noqa: E402

# Representative strings only; the real ones are never recorded anywhere.
UAS = {
    "x-native": [
        "Twitter/10.66 CFNetwork/1568.100.1 Darwin/24.0.0",
        "Twitter-iPhone/10.66 iOS/18.1 (Apple;iPhone15,2;;;;;1;2022)",
        "TwitterAndroid/10.66.0-release.0 (310660000-r-0) SM-S911B/14",
        "X/10.70 CFNetwork/1568.100.1 Darwin/24.0.0",
        "something com.atebits.Tweetie2/10.66 CFNetwork",
    ],
    "instagram-native": [
        "Instagram 312.0.0.32.112 (iPhone15,2; iOS 17_5; en_GB; en-GB; scale=3.00; 1179x2556; 548339486)",
        "Instagram/312 CFNetwork/1494.0.7 Darwin/23.4.0",
    ],
    "browser": [
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1",
        # In-app browsers are web views, not the native media stack.
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 Instagram 312.0.0.32.112",
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 Twitter for iPhone/10.66",
    ],
    "media-player": [
        "AppleCoreMedia/1.0.0.22B83 (iPhone; U; CPU OS 18_1 like Mac OS X; en_gb)",
    ],
    "other": [
        "", None, "curl/8.11.1", "Barcelona 300.0 (iPhone15,2)", "Twitterbot/1.0", "Xcode/16",
    ],
}


class UAClassTests(unittest.TestCase):
    def test_classes(self):
        for want, uas in UAS.items():
            for ua in uas:
                self.assertEqual(signals.ua_class(ua), want, ua)

    def test_output_is_always_a_fixed_word(self):
        for uas in UAS.values():
            for ua in uas:
                self.assertIn(signals.ua_class(ua), signals.CLASSES)

    def test_device_ref_is_stable_and_not_the_label(self):
        a = signals.device_ref("teen-iphone")
        self.assertEqual(a, signals.device_ref("teen-iphone"))
        self.assertNotEqual(a, signals.device_ref("device-1"))
        self.assertRegex(a, r"^[0-9a-f]{16}$")
        self.assertNotIn("teen", a)


class Clock:
    def __init__(self, t: float = 1_800_000_000.0) -> None:
        self.t = t

    def __call__(self) -> float:
        return self.t


class AttributionTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.clock = Clock()

    def make(self, **kw):
        return signals.Attribution(self.dir, clock=self.clock, **kw)

    def test_records_last_success_per_class_and_refusals(self):
        a = self.make()
        a.success("teen", "x", "x-native")
        self.clock.t += 10
        a.success("teen", "x", "x-native")
        a.success("teen", "x", "media-player")
        self.clock.t += 5
        a.refusal("teen", "x")
        out = a.for_device("teen", ["x", "instagram"])
        t0 = 1_800_000_000
        self.assertEqual(out["x"]["ok"], {"x-native": t0 + 10, "media-player": t0 + 10})
        self.assertEqual(out["x"]["n"], {"x-native": 2, "media-player": 1})
        self.assertEqual(out["x"]["refused"], t0 + 15)
        self.assertEqual(out["x"]["refused_n"], 1)
        self.assertEqual(out["instagram"], {"ok": {}, "n": {}, "refused": None, "refused_n": 0})

    def test_devices_are_separate(self):
        a = self.make()
        a.success("teen", "x", "x-native")
        self.assertEqual(a.for_device("adult", ["x"])["x"]["ok"], {})

    def test_unknown_class_is_other(self):
        a = self.make()
        a.success("teen", "x", "Twitter/10.66 raw string")
        self.assertEqual(a.for_device("teen", ["x"])["x"]["ok"], {"other": 1_800_000_000})

    def test_persists_across_restart(self):
        a = self.make(flush_every_sec=0)
        a.success("teen", "x", "x-native")
        a.refusal("teen", "instagram")
        b = self.make()
        self.assertEqual(b.for_device("teen", ["x"])["x"]["ok"], {"x-native": 1_800_000_000})
        self.assertEqual(b.for_device("teen", ["instagram"])["instagram"]["refused"], 1_800_000_000)

    def test_flush_is_debounced_but_forced_on_shutdown(self):
        a = self.make(flush_every_sec=30)
        a.success("teen", "x", "x-native")      # first write
        self.clock.t += 1
        a.success("teen", "x", "browser")       # within 30 s: not yet on disk
        self.assertNotIn("browser", self.make().for_device("teen", ["x"])["x"]["ok"])
        a.flush(force=True)
        self.assertIn("browser", self.make().for_device("teen", ["x"])["x"]["ok"])

    def test_file_holds_only_classes_timestamps_and_counts(self):
        a = self.make(flush_every_sec=0)
        for cls in signals.CLASSES:
            a.success("teen", "x", cls)
        a.refusal("teen", "x")
        with open(os.path.join(self.dir, "attribution.json")) as f:
            text = f.read()
        data = json.loads(text)
        self.assertEqual(set(data), {"v", "devices"})
        entry = data["devices"]["teen"]["x"]
        self.assertEqual(set(entry), {"ok", "n", "refused", "refused_n"})
        self.assertEqual(set(entry["ok"]), set(signals.CLASSES))
        for word in ("Mozilla", "CFNetwork", "http", "twimg", "/"):
            self.assertNotIn(word, text)

    def test_malformed_or_hostile_file_is_ignored(self):
        path = os.path.join(self.dir, "attribution.json")
        for content in ("not json", "[]", '{"v": 2, "devices": {}}', '{"v": 1, "devices": []}'):
            with open(path, "w") as f:
                f.write(content)
            self.assertEqual(self.make().for_device("teen", ["x"])["x"]["ok"], {}, content)
        hostile = {"v": 1, "devices": {"teen": {"x": {
            "ok": {"x-native": 9_999_999_999, "browser": "yesterday", "raw-ua": 1, "other": True,
                   "media-player": 1_799_999_000},
            "n": {"x-native": -3, "browser": 2.5}, "refused": -1, "refused_n": "many"}}}}
        with open(path, "w") as f:
            json.dump(hostile, f)
        out = self.make().for_device("teen", ["x"])["x"]
        self.assertEqual(out["ok"], {"media-player": 1_799_999_000})  # future, junk, unknown key dropped
        self.assertEqual(out["n"], {"x-native": 0, "browser": 0})
        self.assertIsNone(out["refused"])
        self.assertEqual(out["refused_n"], 0)

    def test_no_directory_means_memory_only(self):
        a = signals.Attribution(None, clock=self.clock)
        a.success("teen", "x", "x-native")
        a.flush(force=True)
        self.assertEqual(a.for_device("teen", ["x"])["x"]["n"], {"x-native": 1})


class DeviceCoverageTests(unittest.TestCase):
    def test_tripwire_per_device(self):
        clock = Clock()
        m = metrics.Metrics(window_sec=900, min_events=3, clock=clock)
        for _ in range(4):
            m.tls("teen", "x", ok=False)
        m.tls("adult", "x", ok=True)
        m.tls("adult", "x", ok=True)
        self.assertEqual(m.device_coverage("teen", ["x"])["x"]["state"], "degraded")
        self.assertEqual(m.device_coverage("adult", ["x"])["x"]["state"], "ok")
        self.assertEqual(m.device_coverage("teen", ["instagram"])["instagram"]["state"], "idle")
        # The appliance-wide view still mixes devices, as before.
        self.assertEqual(m.coverage(["x"])["x"], {"state": "degraded", "ok": 2, "refused": 4, "window_sec": 900})
        clock.t += 901
        self.assertEqual(m.device_coverage("teen", ["x"])["x"]["state"], "idle")


class ProbeSignalsTests(unittest.TestCase):
    NONCE = "AbCdEfGhIjKlMnOp-_0123456789"

    def answer(self, signals_obj):
        return probe.answer(f"/.openbrick/probe?n={self.NONCE}", version="t", classify=True, filtered=True,
                            classifier_ok=True, config_ok=True, signals=signals_obj)

    def test_signals_are_additive(self):
        _, raw = self.answer({"v": 1, "now": 5})
        body = json.loads(raw)
        self.assertEqual(body["schema"], 1)  # unchanged, so older apps still parse it
        self.assertEqual(body["signals"], {"v": 1, "now": 5})
        _, raw = self.answer(None)
        self.assertNotIn("signals", json.loads(raw))

    def test_oversized_signals_are_dropped_not_the_answer(self):
        status, raw = self.answer({"v": 1, "pad": "x" * 5000})
        self.assertEqual(status, 200)
        self.assertLessEqual(len(raw), probe.MAX_BODY_BYTES)
        body = json.loads(raw)
        self.assertEqual(body["signals"], {"v": 1, "error": "too_large"})
        self.assertEqual(body["nonce"], self.NONCE)

    def test_realistic_signals_fit_with_room_to_spare(self):
        a = signals.Attribution(None)
        for p in ("x", "instagram"):
            for cls in signals.CLASSES:
                a.success("device-1", p, cls)
            a.refusal("device-1", p)
        m = metrics.Metrics()
        sig = {"v": 1, "now": 1_800_000_000, "device_ref": signals.device_ref("device-1"),
               "coverage": m.device_coverage("device-1", ["x", "instagram"]),
               "traffic": a.for_device("device-1", ["x", "instagram"])}
        _, raw = self.answer(sig)
        self.assertIn("traffic", json.loads(raw)["signals"])
        self.assertLess(len(raw), probe.MAX_BODY_BYTES // 2)


if __name__ == "__main__":
    unittest.main()
