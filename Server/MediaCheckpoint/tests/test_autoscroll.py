"""Feed scroller: pacing, schedule, read-only guard, Chromium arguments. Pure, runs in CI."""

from __future__ import annotations

import datetime as dt
import os
import random
import subprocess
import sys
import tempfile
import unittest
from zoneinfo import ZoneInfo

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "autoscroll"))

import browser_args  # noqa: E402
import json  # noqa: E402
import guard  # noqa: E402
import pacing  # noqa: E402

SYD = ZoneInfo("Australia/Sydney")


class PacingTests(unittest.TestCase):
    def test_dwell_is_3_to_12_seconds_and_varied(self):
        rng = random.Random(1)
        d = [pacing.dwell(rng) for _ in range(2000)]
        self.assertGreaterEqual(min(d), 3.0)
        self.assertLessEqual(max(d), 12.0)
        self.assertGreater(len(set(d)), 500)
        self.assertLess(sorted(d)[1000], 7.5)  # more often short than long

    def test_scroll_steps_vary_with_nudges_and_skims(self):
        rng = random.Random(2)
        steps = [pacing.scroll_step(rng, 900) for _ in range(2000)]
        self.assertGreaterEqual(min(steps), 60)
        self.assertTrue(any(s < 330 for s in steps))     # nudges
        self.assertTrue(any(s > 1080 for s in steps))    # skims
        self.assertGreater(len(set(steps)), 300)

    def test_x_day_has_3_or_4_sessions_of_20_to_30_min_in_waking_hours_without_overlap(self):
        for seed in range(50):
            day = pacing.plan_day("x", dt.date(2026, 11, 18), SYD, random.Random(seed), gentle=False)
            self.assertIn(len(day), (3, 4))
            for s in day:
                self.assertTrue(20 * 60 <= s.seconds <= 30 * 60)
                self.assertGreaterEqual(s.start.hour, 8)
                end = s.start + dt.timedelta(seconds=s.seconds)
                self.assertLessEqual(end, dt.datetime(2026, 11, 18, 22, 0, tzinfo=SYD))
            for a, b in zip(day, day[1:]):
                self.assertGreaterEqual((b.start - a.start).total_seconds(), a.seconds + pacing.MIN_GAP_SEC)

    def test_instagram_first_week_is_two_short_sessions(self):
        first = dt.date(2026, 11, 18)
        self.assertTrue(pacing.ig_gentle(first, first))
        self.assertTrue(pacing.ig_gentle(first, first + dt.timedelta(days=6)))
        self.assertFalse(pacing.ig_gentle(first, first + dt.timedelta(days=7)))
        self.assertTrue(pacing.ig_gentle(None, first))  # unknown first login: stay gentle
        for seed in range(30):
            day = pacing.plan_day("instagram", first, SYD, random.Random(seed), gentle=True)
            self.assertEqual(len(day), 2)
            self.assertTrue(all(8 * 60 <= s.seconds <= 12 * 60 for s in day))

    def test_jitter_differs_between_days(self):
        rng = random.Random(3)
        a = pacing.plan_day("x", dt.date(2026, 11, 18), SYD, rng, False)
        b = pacing.plan_day("x", dt.date(2026, 11, 19), SYD, rng, False)
        self.assertNotEqual([s.start.time() for s in a], [s.start.time() for s in b])


class PersistedPlanTests(unittest.TestCase):
    def plan(self):
        base = dt.datetime(2026, 11, 18, 9, 0, tzinfo=SYD)
        return [pacing.Session("x", base + dt.timedelta(hours=h), 1500) for h in (0, 4, 8)]

    def test_roundtrip(self):
        for s in self.plan():
            self.assertEqual(pacing.session_from_dict(json.loads(json.dumps(pacing.session_to_dict(s)))), s)

    def test_due_runs_on_time_and_skips_missed_never_crams(self):
        plan = self.plan()
        t0 = plan[0].start
        self.assertEqual(pacing.due(plan, 0, t0 - dt.timedelta(minutes=1)), (None, 0))
        self.assertEqual(pacing.due(plan, 0, t0 + dt.timedelta(minutes=5)), (plan[0], 0))
        # The scheduler was down past the first session's grace: it is skipped, not run late.
        self.assertEqual(pacing.due(plan, 0, t0 + dt.timedelta(minutes=30)), (None, 1))
        # Restarted after a crash during session 2 (already counted): nothing extra is run.
        self.assertEqual(pacing.due(plan, 2, plan[1].start + dt.timedelta(minutes=3)), (None, 2))
        # Everything done: never more sessions than planned.
        self.assertEqual(pacing.due(plan, 3, plan[2].start + dt.timedelta(hours=1)), (None, 3))


class GuardTests(unittest.TestCase):
    def test_only_the_home_feeds_are_home(self):
        self.assertEqual(guard.page_kind("x", "https://x.com/home"), "home")
        self.assertEqual(guard.page_kind("instagram", "https://www.instagram.com/"), "home")
        for url in ("https://x.com/messages", "https://x.com/someone", "https://x.com/explore",
                    "https://x.com/search?q=a", "https://x.com/someone/status/1", "https://x.com/notifications"):
            self.assertEqual(guard.page_kind("x", url), "other", url)
        for url in ("https://www.instagram.com/direct/inbox/", "https://www.instagram.com/explore/",
                    "https://www.instagram.com/someone/", "https://www.instagram.com/stories/someone/1/",
                    "https://www.instagram.com/p/abc/", "https://www.instagram.com/reels/"):
            self.assertEqual(guard.page_kind("instagram", url), "other", url)
        self.assertEqual(guard.page_kind("x", "https://evil.example/home"), "other")

    def test_challenges_stop_the_site(self):
        for url in ("https://x.com/i/flow/login", "https://x.com/account/access", "https://x.com/account/suspended"):
            self.assertEqual(guard.stop_reason("x", url, ""), "challenge-page", url)
        for url in ("https://www.instagram.com/challenge/xyz/", "https://www.instagram.com/accounts/login/",
                    "https://www.instagram.com/checkpoint/1/", "https://www.instagram.com/accounts/suspended/"):
            self.assertEqual(guard.stop_reason("instagram", url, ""), "challenge-page", url)
        for text in ("Help us confirm it's you", "We noticed unusual login activity", "Are you a robot?",
                     "Enter the code we sent", "Your account has been locked", "Try again later"):
            self.assertEqual(guard.stop_reason("x", "https://x.com/home", text), "challenge-text", text)
        self.assertIsNone(guard.stop_reason("x", "https://x.com/home", "Home For you Following"))
        self.assertEqual(guard.stop_reason("x", "https://x.com/someone", ""), "left-home-feed")

    def test_password_field_means_logged_out_and_blocks(self):
        self.assertEqual(guard.stop_reason("instagram", "https://www.instagram.com/", "", password_field=True),
                         "logged-out")
        for stop in ("challenge-page", "challenge-text", "logged-out", "left-home-feed", "repeated-errors"):
            self.assertIn(stop, guard.BLOCKING_STOPS)
        self.assertNotIn("done", guard.BLOCKING_STOPS)

    def test_click_allowlist_is_show_more_and_tabs_only(self):
        for label in ("Show 12 posts", "Show 1 post", "show more posts", "Following", "For you"):
            self.assertTrue(guard.click_allowed("x", label), label)
        for label in ("Like", "Follow", "Reply", "Repost", "Share", "Show more", "Show this thread", "Post",
                      "Messages", "Subscribe", "Show 12 posts and follow"):
            self.assertFalse(guard.click_allowed("x", label), label)
        self.assertTrue(guard.click_allowed("instagram", "See more posts"))
        for label in ("Like", "Follow", "Comment", "Send", "Save", "Following", "View story"):
            self.assertFalse(guard.click_allowed("instagram", label), label)


class BrowserArgsTests(unittest.TestCase):
    def test_only_media_hosts_go_to_the_checkpoint_and_only_its_ca_is_trusted(self):
        args = browser_args.chromium_args("100.64.0.23", "SPKIHASH=")
        rules = next(a for a in args if a.startswith("--host-resolver-rules="))
        self.assertEqual(rules, "--host-resolver-rules=MAP pbs.twimg.com 100.64.0.23, MAP video.twimg.com "
                                "100.64.0.23, MAP *.cdninstagram.com 100.64.0.23, MAP *.fbcdn.net 100.64.0.23")
        mapped = {part.split()[1] for part in rules.split("=", 1)[1].split(", ")}
        self.assertEqual(mapped, {"pbs.twimg.com", "video.twimg.com", "*.cdninstagram.com", "*.fbcdn.net"})
        self.assertFalse(mapped & {"x.com", "www.instagram.com", "instagram.com", "api.x.com", "*"})
        self.assertIn("--ignore-certificate-errors-spki-list=SPKIHASH=", args)
        self.assertIn("--mute-audio", args)
        self.assertIn("--disable-quic", args)
        for bad in browser_args.FORBIDDEN_FLAGS:
            self.assertFalse(any(a.split("=", 1)[0] == bad for a in args))
            with self.assertRaises(ValueError):
                browser_args.chromium_args("1.2.3.4", "x", [bad])

    def test_feed_content_stays_out_of_the_profile(self):
        args = browser_args.chromium_args("1.2.3.4", "x")
        self.assertIn("--disk-cache-dir=/tmp/chromium-cache", args)
        self.assertIn("--disable-breakpad", args)
        policy = json.load(open(os.path.join(os.path.dirname(__file__), "..", "autoscroll", "chromium-policy.json")))
        self.assertIs(policy["PasswordManagerEnabled"], False)
        self.assertIs(policy["SavingBrowserHistoryDisabled"], True)
        self.assertIs(policy["AutofillAddressEnabled"], False)
        # Local network access only for the two feed sites (the checkpoint is on a 100.64/10 address).
        self.assertEqual(policy["LocalNetworkAccessAllowedForUrls"], ["https://x.com", "https://www.instagram.com"])
        self.assertEqual(policy["InsecurePrivateNetworkRequestsAllowedForUrls"],
                         ["https://x.com", "https://www.instagram.com"])

    def test_spki_hash_matches_openssl(self):
        d = tempfile.mkdtemp()
        key, crt = os.path.join(d, "k.pem"), os.path.join(d, "c.pem")
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
                        "-keyout", key, "-out", crt, "-subj", "/CN=t", "-days", "1"], check=True, capture_output=True)
        pem = open(crt, "rb").read()
        pub = subprocess.run(["openssl", "x509", "-pubkey", "-noout"], input=pem, capture_output=True, check=True).stdout
        der = subprocess.run(["openssl", "pkey", "-pubin", "-outform", "der"], input=pub, capture_output=True,
                             check=True).stdout
        import base64
        import hashlib
        self.assertEqual(browser_args.spki_sha256_b64(pem), base64.b64encode(hashlib.sha256(der).digest()).decode())


class StateFileTests(unittest.TestCase):
    def test_corrupt_state_raises_instead_of_reading_empty(self):
        import scroller
        d = tempfile.mkdtemp()
        old = scroller.DIR
        scroller.DIR = d
        try:
            self.assertEqual(scroller.load_state(), {})  # none yet
            with open(os.path.join(d, "state.json"), "w") as f:
                f.write("{not json")
            with self.assertRaises(scroller.StateCorrupt):
                scroller.load_state()
        finally:
            scroller.DIR = old


class WipeProfileTests(unittest.TestCase):
    def test_everything_but_the_sign_in_is_wiped(self):
        import scroller
        d = tempfile.mkdtemp()
        old = scroller.DIR
        scroller.DIR = d
        try:
            base = os.path.join(d, "profile", "x")
            default = os.path.join(base, "Default")
            for name in ("Cache", "IndexedDB", "Service Worker", "WebStorage", "Shared Dictionary", "Local Storage",
                         "DawnWebGPUCache", "Segmentation Platform"):
                os.makedirs(os.path.join(default, name, "inner"))
            for name in ("History", "Visited Links", "DIPS", "Sessions_Encrypted", "Login Data", "Web Data",
                         "Cookies", "Cookies-journal", "Preferences", "Secure Preferences", "Some Future Store"):
                open(os.path.join(default, name), "w").close()
            os.makedirs(os.path.join(base, "GrShaderCache"))
            os.makedirs(os.path.join(base, "Crashpad"))
            open(os.path.join(base, "Local State"), "w").close()
            scroller.wipe_profile("x")
        finally:
            scroller.DIR = old
        self.assertEqual(sorted(os.listdir(default)),
                         ["Cookies", "Cookies-journal", "Local Storage", "Preferences", "Secure Preferences"])
        self.assertEqual(sorted(os.listdir(base)), ["Default", "Local State"])


if __name__ == "__main__":
    unittest.main()
