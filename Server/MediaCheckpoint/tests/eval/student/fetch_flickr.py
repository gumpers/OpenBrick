#!/usr/bin/env python3
"""Fetch Open Images originals that the S3 mirror doesn't host, from their original Flickr URLs.

    fetch_flickr.py META.csv OUT_DIR --allowed v2b/extra-train.csv [--allowed v2b/calib-slice.csv] [--rate 2]

Approved by the supervisor on 17 November 2026, with these conditions, all enforced here:
- URLs only from Open Images' own metadata (`OriginalURL` in META.csv, a filtered slice of
  oidv6-train-images-with-labels-with-rotation.csv);
- at most 2 requests per second, across all hosts;
- a descriptive User-Agent;
- robots.txt respected per host (a host whose robots.txt can't be read is skipped);
- at most one retry per image; a throttling response (429/503) is obeyed: nothing is requested until
  its Retry-After has passed (60 s without one), and the pace slows for the rest of the run. An image
  that is still throttled on its retry is left for a later run (it isn't recorded as fetched);
- licence and attribution kept with each image in OUT_DIR/attribution.csv (CC BY requires it);
- only CC BY licences are kept (Open Images states CC BY 2.0; anything else is skipped);
- child exclusions are applied before download: only ids listed in an --allowed manifest (build_v2b.py's
  outputs, which carry its exclusions) are fetched; and again after it, by the training-data child
  screen settled by the child-screen amendment;
- redirects are not followed (Flickr redirects gone photos to a placeholder on another host, whose
  robots.txt was never read), so every request is one paced request to a checked host;
- OUT_DIR never overlaps the folder of an --allowed manifest (v2b/raw feeds v2b-data, DATA/raw feeds
  v1): the Flickr extras join a later run;
- a malformed or non-http(s) OriginalURL is skipped and counted.

Images land in OUT_DIR/raw/<id>.jpg (the layout prepare.py expects). Counts go to stdout.
"""
from __future__ import annotations

import argparse
import csv
import http.client
import json
import os
import sys
import time
import urllib.error
import urllib.request
import urllib.robotparser
from urllib.parse import urlsplit

USER_AGENT = ("StillResearchFetcher/1.0 (Open Images CC BY training data for an on-device safety filter; "
              "2 req/s; contact: github.com/gumpers/OpenBrick)")
ATTRIBUTION_FIELDS = ["id", "original_url", "landing_url", "license", "author", "author_profile", "title"]


class Pacer:
    """At most `rate` requests per second, globally. A throttling response (429 or 503) holds every
    request until its Retry-After has passed (or THROTTLE_BACKOFF without one), and slows the pace
    for the rest of the run (interval doubled, up to MAX_INTERVAL)."""

    def __init__(self, rate: float):
        self.interval = 1.0 / rate
        self.last = 0.0
        self.not_before = 0.0

    def wait(self) -> None:
        delay = max(self.last + self.interval, self.not_before) - time.monotonic()
        if delay > 0:
            time.sleep(delay)
        self.last = time.monotonic()

    def throttled(self, retry_after: float | None) -> None:
        hold = THROTTLE_BACKOFF if retry_after is None else min(max(retry_after, 0.0), MAX_RETRY_AFTER)
        self.not_before = max(self.not_before, time.monotonic() + hold)
        self.interval = min(self.interval * 2, MAX_INTERVAL)


THROTTLE_BACKOFF = 60.0     # seconds, after a 429/503 without Retry-After
MAX_RETRY_AFTER = 900.0     # a longer Retry-After is capped here (the image is retried once at most anyway)
MAX_INTERVAL = 30.0         # slowest pace after repeated throttling


def retry_after_seconds(value: str | None) -> float | None:
    """Retry-After as seconds (delta-seconds or an HTTP date); None if absent or unreadable."""
    if not value:
        return None
    try:
        return float(value)
    except ValueError:
        pass
    try:
        from email.utils import parsedate_to_datetime
        from datetime import datetime, timezone
        return (parsedate_to_datetime(value) - datetime.now(timezone.utc)).total_seconds()
    except (TypeError, ValueError):
        return None


def _existing_chain(path: str) -> list[str]:
    """The path's existing ancestors, nearest first (the path itself if it exists)."""
    p, out = os.path.abspath(path), []
    while True:
        if os.path.exists(p):
            out.append(p)
        parent = os.path.dirname(p)
        if parent == p:
            return out
        p = parent


def overlaps(out: str, home: str) -> bool:
    """True if `out` is `home`, inside it, or above it, compared by file identity (samefile), so
    symlinks, letter case on case-insensitive disks and different drives can't fool it. `out/raw` is
    checked too, in case it's a link into another folder."""
    for target in (out, os.path.join(out, "raw")):
        if any(os.path.samefile(p, home) for p in _existing_chain(os.path.realpath(target))):
            return True  # target is home or inside it
        if os.path.exists(target) and any(os.path.samefile(p, target) for p in _existing_chain(os.path.realpath(home))):
            return True  # home is inside target
    return False


def valid_url(url: str) -> bool:
    parts = urlsplit(url or "")
    return parts.scheme in ("http", "https") and bool(parts.netloc) and not any(c.isspace() for c in url)


def robots_for(host_url: str, cache: dict, pacer: Pacer):
    parts = urlsplit(host_url)
    key = f"{parts.scheme}://{parts.netloc}"
    if key not in cache:
        rp = urllib.robotparser.RobotFileParser()
        pacer.wait()
        try:
            req = urllib.request.Request(key + "/robots.txt", headers={"User-Agent": USER_AGENT})
            with _open(req, timeout=20) as resp:
                rp.parse(resp.read().decode("utf-8", "replace").splitlines())
        except urllib.error.HTTPError as e:
            if e.code in (429, 503):
                # Throttled: obey it, and don't cache, so a later row asks for robots.txt again.
                pacer.throttled(retry_after_seconds(e.headers.get("Retry-After") if e.headers else None))
                THROTTLED[0] += 1
                return None
            # 404 or 410 means no rules (allowed); other errors mean unknown, so skip the host.
            rp = rp if e.code in (404, 410) else None
            if rp is not None:
                rp.parse([])
        except (OSError, ValueError, http.client.HTTPException):
            rp = None
        cache[key] = rp
    return cache[key]


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: D401
        return None  # urllib then raises HTTPError for the 3xx: treated as gone


_OPENER = urllib.request.build_opener(_NoRedirect)


def _open(req, timeout):
    return _OPENER.open(req, timeout=timeout)


def fetch(url: str, pacer: Pacer) -> bytes | None:
    for attempt in range(2):  # one try plus at most one retry
        pacer.wait()
        try:
            req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
            with _open(req, timeout=30) as resp:
                body = resp.read()
            return body if body[:3] == b"\xff\xd8\xff" else None  # Flickr serves a placeholder PNG for gone photos
        except urllib.error.HTTPError as e:
            if e.code in (301, 302, 303, 307, 308, 403, 404, 410):
                return None  # gone or moved elsewhere: no retry, no redirect
            if e.code in (429, 503):
                pacer.throttled(retry_after_seconds(e.headers.get("Retry-After") if e.headers else None))
                THROTTLED[0] += 1
        except (OSError, ValueError, http.client.HTTPException):
            pass
    return None


THROTTLED = [0]  # throttling responses this run (reported in the counts)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("meta")
    ap.add_argument("out")
    ap.add_argument("--rate", type=float, default=2.0)
    ap.add_argument("--allowed", action="append", required=True,
                    help="manifest(s) whose ids may be fetched (build_v2b.py outputs, child exclusions applied)")
    a = ap.parse_args()
    if not 0 < a.rate <= 2.0:
        raise SystemExit("--rate is capped at 2 requests per second")
    allowed = set()
    for path in a.allowed:
        # Never into (or above) the folder of an allowed manifest: v2b/raw feeds v2b-data, DATA/raw feeds v1.
        if overlaps(a.out, os.path.dirname(os.path.abspath(path))):
            raise SystemExit("refusing: OUT_DIR overlaps the folder of an --allowed manifest; use a separate folder")
        with open(path, newline="", encoding="utf-8") as f:
            allowed |= {r["id"] for r in csv.DictReader(f)}
    raw = os.path.join(a.out, "raw")
    os.makedirs(raw, exist_ok=True)
    attribution_path = os.path.join(a.out, "attribution.csv")
    have = set()
    if os.path.exists(attribution_path):
        have = {r["id"] for r in csv.DictReader(open(attribution_path, encoding="utf-8"))}
    pacer, robots = Pacer(a.rate), {}
    counts = {"rows": 0, "not_allowed": 0, "bad_url": 0, "already": 0, "not_cc_by": 0,
              "robots_disallowed_or_unknown": 0, "gone_or_failed": 0, "fetched": 0}
    new_file = not os.path.exists(attribution_path)
    with open(attribution_path, "a", newline="", encoding="utf-8") as af:
        w = csv.DictWriter(af, fieldnames=ATTRIBUTION_FIELDS)
        if new_file:
            w.writeheader()
        for r in csv.DictReader(open(a.meta, encoding="utf-8")):
            counts["rows"] += 1
            iid, url = r["ImageID"], r.get("OriginalURL", "")
            if iid not in allowed:
                counts["not_allowed"] += 1
                continue
            dest = os.path.join(raw, f"{iid}.jpg")
            if iid in have or os.path.exists(dest):
                counts["already"] += 1
                continue
            if "/licenses/by/" not in r.get("License", ""):
                counts["not_cc_by"] += 1
                continue
            if not valid_url(url):
                counts["bad_url"] += 1
                continue
            rp = robots_for(url, robots, pacer)
            if rp is None or not rp.can_fetch(USER_AGENT, url):
                counts["robots_disallowed_or_unknown"] += 1
                continue
            body = fetch(url, pacer)
            if body is None:
                counts["gone_or_failed"] += 1
                continue
            with open(dest + ".tmp", "wb") as f:
                f.write(body)
            os.replace(dest + ".tmp", dest)
            w.writerow({"id": iid, "original_url": url, "landing_url": r.get("OriginalLandingURL", ""),
                        "license": r.get("License", ""), "author": r.get("Author", ""),
                        "author_profile": r.get("AuthorProfileURL", ""), "title": r.get("Title", "")})
            af.flush()
            counts["fetched"] += 1
            counts["throttled_responses"] = THROTTLED[0]
            if counts["fetched"] % 200 == 0:
                print(json.dumps(counts), file=sys.stderr, flush=True)
    counts["throttled_responses"] = THROTTLED[0]
    print(json.dumps(counts))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
