"""
Human pacing and the daily schedule for the feed scroller. Pure Python.

The maintainer asked (17 Nov 2026) for an automated scroller so X and Instagram
media reaches the checkpoint's evaluation capture. It is read-only and
human-paced:

- scroll steps of variable size, with a 3-12 s dwell between them;
- sessions of 20-30 minutes, 3-4 a day for X, at waking hours in Sydney,
  with jitter;
- Instagram starts conservatively: 2 short sessions a day for its first
  week (counted from its first login), then the X pattern.

Everything takes an explicit `random.Random` and clock values, so it is
deterministic under test.
"""

from __future__ import annotations

import datetime as dt
import random
from dataclasses import dataclass
from typing import Optional

DWELL_MIN_SEC, DWELL_MAX_SEC = 3.0, 12.0
SESSION_MIN_SEC, SESSION_MAX_SEC = 20 * 60, 30 * 60
IG_SHORT_MIN_SEC, IG_SHORT_MAX_SEC = 8 * 60, 12 * 60
WAKING_START_HOUR, WAKING_END_HOUR = 8, 22   # Sydney local time
MIN_GAP_SEC = 90 * 60                         # between sessions of one site
IG_GENTLE_DAYS = 7
SITES = ("x", "instagram")


@dataclass(frozen=True)
class Session:
    site: str
    start: dt.datetime   # timezone-aware, Sydney
    seconds: int


def dwell(rng: random.Random) -> float:
    """Seconds to look at the feed before the next scroll: 3-12 s, more often short."""
    return round(min(DWELL_MAX_SEC, DWELL_MIN_SEC + rng.betavariate(1.6, 2.8) * (DWELL_MAX_SEC - DWELL_MIN_SEC)), 2)


def scroll_step(rng: random.Random, viewport_height: int) -> int:
    """Pixels to scroll: mostly 40-110 % of a screen, sometimes a small nudge or a skim."""
    r = rng.random()
    if r < 0.12:
        frac = rng.uniform(0.15, 0.35)      # nudge
    elif r < 0.92:
        frac = rng.uniform(0.4, 1.1)        # normal
    else:
        frac = rng.uniform(1.2, 2.2)        # skim past something
    return max(60, int(viewport_height * frac))


def session_seconds(site: str, rng: random.Random, gentle: bool) -> int:
    if site == "instagram" and gentle:
        return rng.randint(IG_SHORT_MIN_SEC, IG_SHORT_MAX_SEC)
    return rng.randint(SESSION_MIN_SEC, SESSION_MAX_SEC)


def sessions_per_day(site: str, rng: random.Random, gentle: bool) -> int:
    if site == "instagram" and gentle:
        return 2
    return rng.choice((3, 4))


def ig_gentle(first_login: Optional[dt.date], today: dt.date) -> bool:
    """Instagram's first week (from its first login) is gentle; unknown counts as gentle."""
    return first_login is None or (today - first_login).days < IG_GENTLE_DAYS


def session_to_dict(s: Session) -> dict:
    return {"site": s.site, "start": s.start.isoformat(), "seconds": s.seconds}


def session_from_dict(d: dict) -> Session:
    return Session(str(d["site"]), dt.datetime.fromisoformat(d["start"]), int(d["seconds"]))


MISSED_GRACE_SEC = 10 * 60


def due(plan: list[Session], done: int, now: dt.datetime) -> tuple[Optional[Session], int]:
    """The next session to run from a day's plan, given how many are already done or skipped.

    Returns (session or None, new done count). A session whose start passed more than
    MISSED_GRACE_SEC ago is skipped, not started late: a restart never crams missed sessions in,
    and a day never runs more sessions than were planned.
    """
    while done < len(plan):
        s = plan[done]
        if now < s.start:
            return None, done
        if (now - s.start).total_seconds() <= MISSED_GRACE_SEC:
            return s, done
        done += 1  # missed (the scheduler was down): skip it
    return None, done


def plan_day(site: str, day: dt.date, tz: dt.tzinfo, rng: random.Random, gentle: bool) -> list[Session]:
    """Sessions for one site on one day, inside waking hours, spread out with jitter.

    The waking window is split into equal slots, one session per slot, started at a random
    point that leaves the session inside its slot, so sessions never overlap and keep at
    least MIN_GAP_SEC apart where the window allows.
    """
    n = sessions_per_day(site, rng, gentle)
    start = dt.datetime.combine(day, dt.time(WAKING_START_HOUR), tzinfo=tz)
    end = dt.datetime.combine(day, dt.time(WAKING_END_HOUR), tzinfo=tz)
    slot = (end - start) / n
    out: list[Session] = []
    for i in range(n):
        seconds = session_seconds(site, rng, gentle)
        lo = start + slot * i
        hi = lo + slot - dt.timedelta(seconds=seconds)
        if out:
            lo = max(lo, out[-1].start + dt.timedelta(seconds=out[-1].seconds + MIN_GAP_SEC))
        if hi <= lo:
            continue  # no room left in this slot
        offset = rng.uniform(0, (hi - lo).total_seconds())
        out.append(Session(site, (lo + dt.timedelta(seconds=offset)).replace(microsecond=0), seconds))
    return out
