"""Tests for checkpoint/backends.py (no network)."""

import json
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "checkpoint"))

import backends  # noqa: E402
from policy import Backend  # noqa: E402

A = Backend("vit", "http://a/v1/classify", 1)
B = Backend("light", "http://b/v1/classify", 1)


def fake(responses):
    calls = []

    def transport(url, body, headers, timeout):
        calls.append(url)
        r = responses[url]
        if isinstance(r, Exception):
            raise r
        status, payload = r
        return status, payload if isinstance(payload, bytes) else json.dumps(payload).encode()

    return transport, calls


class ChainTests(unittest.TestCase):
    def test_first_answer_wins(self):
        t, calls = fake({A.url: (200, {"explicit": True, "score": 0.9, "decision": "explicit"})})
        v = backends.classify([A, B], b"x", "image/jpeg", "u", transport=t)
        self.assertEqual((v.backend, v.score, v.explicit), ("vit", 0.9, True))
        self.assertEqual(calls, [A.url])

    def test_falls_back_on_timeout_non200_and_malformed(self):
        for bad in (TimeoutError("t"), OSError("refused"), (500, {}), (200, b"not json"), (200, {"decision": "??"}), (200, {"score": 7})):
            t, calls = fake({A.url: bad, B.url: (200, {"explicit": False, "score": 0.1, "decision": "clean"})})
            seen = []
            v = backends.classify([A, B], b"x", "image/jpeg", "u", transport=t, observe=lambda n, s, ok: seen.append((n, ok)))
            self.assertEqual(v.backend, "light", bad)
            self.assertEqual(seen, [("vit", False), ("light", True)])

    def test_undecodable_is_an_answer(self):
        t, calls = fake({A.url: (200, {"explicit": False, "decision": "undecodable", "score": None}), B.url: (200, {})})
        v = backends.classify([A, B], b"x", "video/mp4", "u", transport=t)
        self.assertTrue(v.undecodable)
        self.assertEqual(calls, [A.url])

    def test_all_unavailable_is_none(self):
        t, _ = fake({A.url: OSError("x"), B.url: (503, {})})
        self.assertIsNone(backends.classify([A, B], b"x", "image/png", "u", transport=t))
        self.assertIsNone(backends.classify([], b"x", "image/png", "u", transport=t))

    def test_score_only_and_word_only(self):
        self.assertEqual(backends.parse(b'{"score": 0.7}', "n").score, 0.7)
        self.assertTrue(backends.parse(b'{"decision": "block"}', "n").explicit)
        with self.assertRaises(backends.Unavailable):
            backends.parse(b'{"explicit": "yes"}', "n")
        with self.assertRaises(backends.Unavailable):
            backends.parse(b'[1]', "n")

    def test_health_url(self):
        self.assertEqual(backends.health_url("http://c:8090/v1/classify"), "http://c:8090/healthz")


if __name__ == "__main__":
    unittest.main()
