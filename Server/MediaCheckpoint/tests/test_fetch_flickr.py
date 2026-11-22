"""Flickr fetch conditions (eval/student/fetch_flickr.py), offline: the network is mocked."""
import csv
import io
import json
import os
import sys
import tempfile
import unittest
import urllib.error
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).parent / "eval" / "student"))
import fetch_flickr as ff  # noqa: E402

JPEG = b"\xff\xd8\xff\xe0" + b"0" * 20


class FakeClock:
    def __init__(self):
        self.now, self.sleeps = 100.0, []

    def monotonic(self):
        return self.now

    def sleep(self, s):
        self.sleeps.append(s)
        self.now += s


class Response(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False


class FetchTests(unittest.TestCase):
    def setUp(self):
        self.clock = FakeClock()
        patches = [mock.patch.object(ff.time, "monotonic", self.clock.monotonic),
                   mock.patch.object(ff.time, "sleep", self.clock.sleep)]
        for p in patches:
            p.start()
            self.addCleanup(p.stop)
        self.requests = []
        ff.THROTTLED[0] = 0

    def urlopen(self, routes):
        def opener(req, timeout=None):
            url = req.full_url
            self.requests.append((self.clock.now, url, req.get_header("User-agent")))
            result = routes[url] if not callable(routes.get(url)) else routes[url]()
            if isinstance(result, Exception):
                raise result
            return Response(result)
        return mock.patch.object(ff, "_open", opener)

    def test_pacer_holds_two_requests_per_second(self):
        pacer = ff.Pacer(2.0)
        for _ in range(5):
            pacer.wait()
        self.assertEqual(self.clock.now, 102.0)

    def test_one_retry_at_most_and_none_for_gone(self):
        calls = []

        def flaky():
            calls.append(1)
            return OSError("reset")
        with self.urlopen({"https://f/a.jpg": flaky}):
            self.assertIsNone(ff.fetch("https://f/a.jpg", ff.Pacer(2.0)))
        self.assertEqual(len(calls), 2, "one try plus one retry")
        gone = urllib.error.HTTPError("https://f/b.jpg", 404, "gone", {}, None)
        with self.urlopen({"https://f/b.jpg": gone}):
            self.assertIsNone(ff.fetch("https://f/b.jpg", ff.Pacer(2.0)))
        self.assertEqual(sum(u == "https://f/b.jpg" for _, u, _ in self.requests), 1, "no retry for gone")

    def test_main_keeps_cc_by_respects_robots_and_records_attribution(self):
        with tempfile.TemporaryDirectory() as d:
            meta = Path(d) / "meta.csv"
            rows = [
                {"ImageID": "a", "OriginalURL": "https://farm1.example/a.jpg", "License": "https://creativecommons.org/licenses/by/2.0/",
                 "OriginalLandingURL": "https://flickr/a", "Author": "Ann", "AuthorProfileURL": "https://flickr/ann", "Title": "t"},
                {"ImageID": "s", "OriginalURL": "https://farm1.example/s.jpg", "License": "https://creativecommons.org/licenses/by-sa/2.0/"},
                {"ImageID": "r", "OriginalURL": "https://farm1.example/private/r.jpg", "License": "https://creativecommons.org/licenses/by/2.0/"},
                {"ImageID": "u", "OriginalURL": "https://farm2.example/u.jpg", "License": "https://creativecommons.org/licenses/by/2.0/"},
                {"ImageID": "p", "OriginalURL": "https://farm1.example/p.jpg", "License": "https://creativecommons.org/licenses/by/2.0/"},
            ]
            fields = ["ImageID", "OriginalURL", "License", "OriginalLandingURL", "Author", "AuthorProfileURL", "Title"]
            with open(meta, "w", newline="") as f:
                w = csv.DictWriter(f, fieldnames=fields)
                w.writeheader()
                w.writerows(rows)
            routes = {"https://farm1.example/robots.txt": b"User-agent: *\nDisallow: /private/\n",
                      "https://farm2.example/robots.txt": urllib.error.HTTPError("x", 503, "busy", {}, None),
                      "https://farm1.example/a.jpg": JPEG,
                      "https://farm1.example/p.jpg": b"\x89PNG placeholder"}
            rows.append({"ImageID": "kid", "OriginalURL": "https://farm1.example/kid.jpg",
                         "License": "https://creativecommons.org/licenses/by/2.0/"})  # not allowed: excluded upstream
            with open(meta, "w", newline="") as f:
                w = csv.DictWriter(f, fieldnames=fields)
                w.writeheader()
                w.writerows(rows)
            (Path(d) / "v2b").mkdir()
            allowed = Path(d) / "v2b" / "allowed.csv"
            allowed.write_text("id\n" + "".join(f"{r['ImageID']}\n" for r in rows if r["ImageID"] != "kid"))
            out = io.StringIO()
            argv = ["fetch_flickr.py", str(meta), str(Path(d) / "flickr"), "--allowed", str(allowed)]
            with self.urlopen(routes), mock.patch.object(sys, "argv", argv), redirect_stdout(out):
                self.assertEqual(ff.main(), 0)
            counts = json.loads(out.getvalue())
            self.assertEqual(counts, {"rows": 6, "not_allowed": 1, "bad_url": 0, "already": 0, "not_cc_by": 1,
                                      "robots_disallowed_or_unknown": 2, "gone_or_failed": 1, "fetched": 1,
                                      "throttled_responses": 1})  # farm2's robots.txt answered 503
            self.assertEqual(sorted(os.listdir(Path(d) / "flickr" / "raw")), ["a.jpg"])
            with open(Path(d) / "flickr" / "attribution.csv", newline="") as f:
                attribution = list(csv.DictReader(f))
            self.assertEqual([(r["id"], r["author"], r["license"]) for r in attribution],
                             [("a", "Ann", "https://creativecommons.org/licenses/by/2.0/")])
        urls = [u for _, u, _ in self.requests]
        self.assertNotIn("https://farm1.example/s.jpg", urls, "non-CC BY is never requested")
        self.assertNotIn("https://farm1.example/private/r.jpg", urls, "robots.txt disallow is respected")
        self.assertNotIn("https://farm2.example/u.jpg", urls, "unreadable robots.txt skips the host")
        self.assertNotIn("https://farm1.example/kid.jpg", urls, "only allowed ids are fetched")
        self.assertTrue(all(ua == ff.USER_AGENT for _, _, ua in self.requests))
        times = [t for t, _, _ in self.requests]
        self.assertTrue(all(b - a >= 0.5 - 1e-9 for a, b in zip(times, times[1:])), "never above 2 requests a second")

    def test_rate_is_capped_and_v2b_is_never_the_output(self):
        with mock.patch.object(sys, "argv", ["fetch_flickr.py", "m.csv", "out", "--rate", "3", "--allowed", "a.csv"]), \
                self.assertRaises(SystemExit):
            ff.main()
        with tempfile.TemporaryDirectory() as d:
            v2b = Path(d) / "v2b"
            v2b.mkdir()
            (v2b / "a.csv").write_text("id\n")
            (Path(d) / "link").symlink_to(v2b)
            for out in (f"{v2b}/", f"{v2b}/./", str(Path(d) / "link"), d):  # the folder, a link to it, or above it
                with self.subTest(out), mock.patch.object(sys, "argv", ["fetch_flickr.py", "m.csv", out, "--allowed", str(v2b / "a.csv")]), \
                        self.assertRaises(SystemExit) as e:
                    ff.main()
                self.assertIn("overlaps", str(e.exception))

    def test_overlap_is_by_identity(self):
        with tempfile.TemporaryDirectory() as d:
            v2b = Path(d) / "v2b"
            (v2b / "raw").mkdir(parents=True)
            other = Path(d) / "flickr"
            other.mkdir()
            self.assertFalse(ff.overlaps(str(other), str(v2b)))
            self.assertTrue(ff.overlaps(str(v2b / "raw" / "x"), str(v2b)), "inside, not yet created")
            (other / "raw").symlink_to(v2b / "raw")
            self.assertTrue(ff.overlaps(str(other), str(v2b)), "out/raw links into the manifest folder")
            # Above the manifest folder, reached through a link: still refused.
            (Path(d) / "homelink").symlink_to(v2b)
            self.assertTrue(ff.overlaps(d, str(Path(d) / "homelink")))
            upper = Path(d) / "V2B"
            if upper.exists():  # a case-insensitive disk (macOS default): the other spelling is the same folder
                self.assertTrue(ff.overlaps(str(upper), str(v2b)))

    def test_throttling_is_obeyed_and_slows_the_pace(self):
        hdrs = {"Retry-After": "7"}
        throttle = urllib.error.HTTPError("https://f/t.jpg", 429, "slow down", hdrs, None)
        pacer = ff.Pacer(2.0)
        with self.urlopen({"https://f/t.jpg": throttle}):
            self.assertIsNone(ff.fetch("https://f/t.jpg", pacer))
        times = [t for t, u, _ in self.requests if u == "https://f/t.jpg"]
        self.assertEqual(len(times), 2, "one retry at most")
        self.assertGreaterEqual(times[1] - times[0], 7.0, "the retry waits for Retry-After")
        self.assertEqual(pacer.interval, 2.0, "each throttling response halves the pace (0.5 s -> 1 s -> 2 s)")
        start = self.clock.now
        pacer.wait()
        self.assertGreaterEqual(self.clock.now - start, 7.0 - 1e-9, "the next request waits for Retry-After too")

    def test_throttled_robots_is_not_cached(self):
        throttle = urllib.error.HTTPError("x", 429, "slow", {}, None)
        cache, pacer = {}, ff.Pacer(2.0)
        with self.urlopen({"https://h/robots.txt": throttle}):
            self.assertIsNone(ff.robots_for("https://h/a.jpg", cache, pacer))
        self.assertEqual(cache, {}, "asked again for a later row")
        self.assertGreaterEqual(pacer.not_before - self.clock.now, ff.THROTTLE_BACKOFF - 1, "no Retry-After: back off")

    def test_retry_after_parsing(self):
        self.assertEqual(ff.retry_after_seconds("12"), 12.0)
        self.assertIsNone(ff.retry_after_seconds(None))
        self.assertIsNone(ff.retry_after_seconds("soon"))
        self.assertIsInstance(ff.retry_after_seconds("Wed, 21 Oct 2099 07:28:00 GMT"), float)

    def test_bad_urls_are_skipped(self):
        for url in ("", "not a url", "file:///etc/passwd", "https://host/a b.jpg", "https:///nohost"):
            self.assertFalse(ff.valid_url(url), url)
        self.assertTrue(ff.valid_url("https://farm1.staticflickr.com/1/2_3_o.jpg"))

    def test_redirects_are_not_followed(self):
        import http.server
        import threading
        hits = []

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                hits.append(self.path)
                if self.path == "/gone.jpg":
                    self.send_response(302)
                    self.send_header("Location", "/placeholder.png")
                    self.end_headers()
                else:
                    self.send_response(200)
                    self.end_headers()
                    self.wfile.write(JPEG)

            def log_message(self, *a):
                pass
        server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            url = f"http://127.0.0.1:{server.server_port}/gone.jpg"
            self.assertIsNone(ff.fetch(url, ff.Pacer(2.0)))
        finally:
            server.shutdown()
            server.server_close()
        self.assertEqual(hits, ["/gone.jpg"], "one request, no redirect, no retry")


if __name__ == "__main__":
    unittest.main()
