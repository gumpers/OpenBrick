"""Classifier canary: fixtures through each device's own decision path."""

from __future__ import annotations

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "checkpoint"))

import canary  # noqa: E402
import policy  # noqa: E402
from backends import Verdict  # noqa: E402
from verdicts import VideoEvidence  # noqa: E402

POSITIVE = canary.Fixture(b"\xff\xd8\xff positive fixture", "image/jpeg")


def dev(id_="teen", threshold=0.35, backend=None, enabled=True):
    return policy.DevicePolicy(id=id_, ips=("10.0.0.1",), platforms=("x",), threshold=threshold,
                               fail_mode="closed", reporting="counts", backend=backend, enabled=enabled)


def strong_thumbnail(d, score, explicit):
    return bool(explicit) if score is None else score >= max(d.threshold, 0.7)


CHAINS = {"vit": [policy.Backend("vit", "http://vit/v1/classify")],
          "light": [policy.Backend("light", "http://light/v1/classify")]}


class FakeClassifier:
    """Scores by fixture: positive -> pos, clean -> clean; None = outage."""

    def __init__(self, pos=0.95, clean=0.02, undecodable=False):
        self.pos, self.clean, self.undecodable = pos, clean, undecodable
        self.calls: list[tuple[str, str]] = []

    def __call__(self, chain, body, ct):
        self.calls.append((chain[0].name, ct))
        score = self.pos if body == POSITIVE.body else self.clean
        if score is None:
            return None
        if self.undecodable:
            return Verdict(explicit=False, score=None, decision="undecodable", backend=chain[0].name)
        return Verdict(explicit=score >= 0.5, score=score, decision="scored", backend=chain[0].name)


def run(devices, fake, positive=POSITIVE, confirmations=2):
    return canary.run(devices, lambda d: CHAINS[d.backend or "vit"], fake, positive=positive,
                      clean=canary.clean_fixture(), confirmations=confirmations,
                      strong_thumbnail=strong_thumbnail, clock=lambda: 1_800_000_000)


class CleanFixtureTests(unittest.TestCase):
    def test_is_a_deterministic_png(self):
        a, b = canary.clean_fixture(), canary.clean_fixture()
        self.assertEqual(a.body, b.body)
        self.assertTrue(a.body.startswith(b"\x89PNG\r\n\x1a\n"))
        self.assertEqual(a.content_type, "image/png")
        self.assertRegex(a.ref, r"^[0-9a-f]{16}$")

    def test_decodes_when_pillow_is_available(self):
        try:
            from PIL import Image
        except ImportError:
            self.skipTest("Pillow not installed")
        import io
        img = Image.open(io.BytesIO(canary.clean_fixture().body))
        img.load()
        self.assertEqual(img.size, (224, 224))


class LoadFixtureTests(unittest.TestCase):
    def test_finds_first_extension_and_ignores_missing_or_empty(self):
        d = tempfile.mkdtemp()
        self.assertIsNone(canary.load_fixture(d, "explicit"))
        self.assertIsNone(canary.load_fixture(None, "explicit"))
        open(os.path.join(d, "explicit.jpg"), "wb").close()
        self.assertIsNone(canary.load_fixture(d, "explicit"))
        with open(os.path.join(d, "explicit.png"), "wb") as f:
            f.write(b"\x89PNG fake")
        fx = canary.load_fixture(d, "explicit")
        self.assertEqual((fx.body, fx.content_type), (b"\x89PNG fake", "image/png"))


class LoadPositiveTests(unittest.TestCase):
    def test_only_the_referenced_bytes_load(self):
        import hashlib
        d = tempfile.mkdtemp()
        self.assertEqual(canary.load_positive(d), (None, canary.FIXTURE_MISSING))
        with open(os.path.join(d, "explicit.jpg"), "wb") as f:
            f.write(b"some other image")
        self.assertEqual(canary.load_positive(d), (None, canary.FIXTURE_MISMATCH))
        good = hashlib.sha256(b"some other image").hexdigest()
        fx, problem = canary.load_positive(d, good.upper())
        self.assertIsNone(problem)
        self.assertEqual(fx.body, b"some other image")

    def test_reference_is_the_documented_image(self):
        self.assertEqual(canary.POSITIVE_SHA256,
                         "2b20dbabf31b084f777efbf28292bf32550e6f42077d668eafdcccb0c4a9ff46")
        doc = open(os.path.join(os.path.dirname(__file__), "..", "docs", "x-proof-signals.md")).read()
        self.assertIn(canary.POSITIVE_SHA256, doc)


class RunTests(unittest.TestCase):
    def test_pass_when_positive_blocked_and_clean_passes(self):
        r = run([dev()], FakeClassifier())["teen"]
        self.assertEqual(r["status"], "pass")
        self.assertTrue(r["explicit"]["image_blocked"])
        self.assertEqual(r["explicit"]["video_blocked_after"], 2)
        self.assertTrue(r["explicit"]["thumbnail_preblocks"])
        self.assertFalse(r["clean"]["image_blocked"])
        self.assertIsNone(r["clean"]["video_blocked_after"])
        self.assertEqual(r["explicit"]["fixture"], POSITIVE.ref)
        self.assertEqual(r["at"], 1_800_000_000)
        self.assertEqual(r["chain"], ["vit"])

    def test_each_device_applies_its_own_threshold(self):
        out = run([dev("teen", 0.35), dev("lenient", 0.99)], FakeClassifier(pos=0.6))
        self.assertEqual(out["teen"]["status"], "pass")
        self.assertEqual(out["lenient"]["status"], "fail")
        self.assertFalse(out["lenient"]["explicit"]["image_blocked"])
        self.assertIsNone(out["lenient"]["explicit"]["video_blocked_after"])
        # 0.6 blocks the image for teen but is below the 0.7 thumbnail preblock floor.
        self.assertFalse(out["teen"]["explicit"]["thumbnail_preblocks"])

    def test_clean_flagged_fails(self):
        r = run([dev("teen", 0.01)], FakeClassifier(clean=0.05))["teen"]
        self.assertEqual(r["status"], "fail")
        self.assertTrue(r["clean"]["image_blocked"])

    def test_video_rule_follows_confirmations(self):
        for n in (1, 2, 3):
            r = run([dev()], FakeClassifier(), confirmations=n)["teen"]
            self.assertEqual(r["explicit"]["video_blocked_after"], n)
            self.assertEqual(r["video_confirmations"], n)
            self.assertEqual(r["status"], "pass")

    def test_outage_and_undecodable(self):
        self.assertEqual(run([dev()], FakeClassifier(pos=None))["teen"]["status"], "unavailable")
        self.assertEqual(run([dev()], FakeClassifier(clean=None))["teen"]["status"], "unavailable")
        r = run([dev()], FakeClassifier(undecodable=True))["teen"]
        self.assertEqual(r["status"], "fail")
        self.assertEqual(r["explicit"]["verdict"], "undecodable")

    def test_missing_or_mismatched_positive_fixture_is_unavailable_never_pass(self):
        for reason in (canary.FIXTURE_MISSING, canary.FIXTURE_MISMATCH):
            fake = FakeClassifier()
            r = canary.run([dev()], lambda d: CHAINS["vit"], fake, positive=None, positive_problem=reason,
                           clean=canary.clean_fixture(), confirmations=2, strong_thumbnail=strong_thumbnail)["teen"]
            self.assertEqual(r["status"], "unavailable")
            self.assertEqual(r["reason"], reason)
            self.assertEqual(r["explicit"], {"fixture": None, "verdict": reason})
            self.assertFalse(r["clean"]["image_blocked"])  # clean still measured
            self.assertEqual(len(fake.calls), 1)          # the positive is never sent

    def test_missing_positive_fixture(self):
        fake = FakeClassifier()
        r = run([dev()], fake, positive=None)["teen"]
        self.assertEqual(r["status"], "unavailable")
        self.assertEqual(r["explicit"], {"fixture": None, "verdict": canary.FIXTURE_MISSING})
        self.assertFalse(r["clean"]["image_blocked"])  # clean still measured
        self.assertEqual(len(fake.calls), 1)

    def test_one_classification_per_distinct_chain(self):
        fake = FakeClassifier()
        out = run([dev("a"), dev("b"), dev("c", backend="light"), dev("off", enabled=False)], fake)
        self.assertEqual(set(out), {"a", "b", "c"})
        self.assertEqual(sorted(fake.calls), sorted([("vit", "image/png"), ("vit", "image/jpeg"),
                                                     ("light", "image/png"), ("light", "image/jpeg")]))
        self.assertEqual(out["c"]["chain"], ["light"])


class ForProbeTests(unittest.TestCase):
    def test_states(self):
        self.assertEqual(canary.for_probe(None, classify_on=False, nonce="n", device_ref="r", now=0,
                                          max_age_sec=300)["status"], "off")
        self.assertEqual(canary.for_probe(None, classify_on=True, nonce="n", device_ref="r", now=0,
                                          max_age_sec=300)["status"], "pending")

    def test_age_freshness_and_binding(self):
        r = run([dev()], FakeClassifier())["teen"]
        p = canary.for_probe(r, classify_on=True, nonce="nonce-a", device_ref="ref", now=1_800_000_100,
                             max_age_sec=300)
        self.assertEqual((p["age_sec"], p["fresh"]), (100, True))
        stale = canary.for_probe(r, classify_on=True, nonce="nonce-a", device_ref="ref", now=1_800_000_301,
                                 max_age_sec=300)
        self.assertFalse(stale["fresh"])
        other_nonce = canary.for_probe(r, classify_on=True, nonce="nonce-b", device_ref="ref",
                                       now=1_800_000_100, max_age_sec=300)
        other_dev = canary.for_probe(r, classify_on=True, nonce="nonce-a", device_ref="ref2",
                                     now=1_800_000_100, max_age_sec=300)
        self.assertEqual(p["binding"], canary.binding("nonce-a", "ref", r))
        self.assertNotEqual(p["binding"], other_nonce["binding"])
        self.assertNotEqual(p["binding"], other_dev["binding"])
        self.assertNotIn("binding", r)  # the stored result is not mutated


class NoBackendsTests(unittest.TestCase):
    def test_classify_on_without_backends_is_unavailable_not_pending(self):
        p = canary.for_probe(None, classify_on=True, nonce="n", device_ref="r", now=0, max_age_sec=300,
                             has_backends=False)
        self.assertEqual((p["status"], p["reason"]), ("unavailable", "no_backends"))
        # Even a stale stored result does not override "nothing can classify".
        r = run([dev()], FakeClassifier())["teen"]
        p = canary.for_probe(r, classify_on=True, nonce="n", device_ref="r", now=0, max_age_sec=300,
                             has_backends=False)
        self.assertEqual(p["status"], "unavailable")

    def test_no_nonce_means_no_binding(self):
        r = run([dev()], FakeClassifier())["teen"]
        p = canary.for_probe(r, classify_on=True, nonce="", device_ref="r", now=1_800_000_000, max_age_sec=300)
        self.assertNotIn("binding", p)
        self.assertEqual(p["status"], "pass")


class VideoEvidenceTests(unittest.TestCase):
    def decide(self, s, e):
        return s is not None and s >= 0.5

    def test_needs_distinct_windows_and_expires(self):
        t = [0.0]
        ev = VideoEvidence(2, ttl_sec=30, clock=lambda: t[0])
        self.assertFalse(ev.confirmed("v", "w1", 0.9, True, self.decide))
        self.assertFalse(ev.confirmed("v", "w1", 0.9, True, self.decide))  # same window again
        t[0] = 31
        self.assertFalse(ev.confirmed("v", "w2", 0.9, True, self.decide))  # w1 expired
        self.assertTrue(ev.confirmed("v", "w3", 0.9, True, self.decide))

    def test_thumbnail_counts_as_one_and_no_scope_confirms(self):
        ev = VideoEvidence(2)
        self.assertTrue(ev.confirmed("v", "w1", 0.9, True, self.decide, thumbnail_hit=True))
        self.assertTrue(ev.confirmed(None, "w1", 0.9, True, self.decide))


if __name__ == "__main__":
    unittest.main()
