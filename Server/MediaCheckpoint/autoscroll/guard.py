"""
What the scroller may look at and click, and when it must stop. Pure Python.

Read-only rules (supervisor, 17 Nov 2026):

- Home feed only: X's Following and For You tabs, Instagram's home feed. No
  DMs, profiles, search, Explore, stories, notifications or settings.
- The only clicks allowed are the feed's own "show more posts" controls (X:
  "Show 12 posts"; Instagram: "Show more posts" / "See more posts") and, on
  X, the Following / For You tabs themselves. Never like, follow, reply,
  share, open a post, a profile or a story.
- Any login challenge, captcha, checkpoint, suspension or unexpected page
  stops that site for the run and is reported; nothing tries to solve it.

Nothing here logs or returns a URL beyond the fixed page kind.
"""

from __future__ import annotations

import re
from typing import Optional
from urllib.parse import urlsplit

HOME_URL = {"x": "https://x.com/home", "instagram": "https://www.instagram.com/"}
LOGIN_URL = {"x": "https://x.com/i/flow/login", "instagram": "https://www.instagram.com/accounts/login/"}

_HOSTS = {"x": {"x.com", "twitter.com"}, "instagram": {"www.instagram.com", "instagram.com"}}

# Pages that mean a person must act: never automated.
_CHALLENGE_PATHS = {
    "x": re.compile(r"^/(i/flow/(login|consent_flow|signup)|account/access|account/suspended|"
                    r"i/flow/.*challenge|login|logout|i/.*captcha)", re.I),
    "instagram": re.compile(r"^/(accounts/(login|suspended|disabled|onetap)|challenge|checkpoint|"
                            r"auth_platform|consent|.*captcha)", re.I),
}
# Visible text that means the same, whatever the URL.
_CHALLENGE_TEXT = re.compile(
    r"(verify (it'?s|that it'?s) you|confirm (it'?s|that it'?s) you|help us confirm|suspicious|"
    r"unusual (login|activity)|we suspended|your account (has been|is) (locked|suspended|restricted)|"
    r"are you a robot|captcha|security check|enter the code|we restrict certain activity|"
    r"try again later|rate limit)", re.I)

# Clickable labels the scroller may press.
_ALLOWED_CLICKS = {
    "x": re.compile(r"^(show \d+ (new )?posts?|show more posts|following|for you)$", re.I),
    "instagram": re.compile(r"^(show|see) more posts$", re.I),
}


def page_kind(site: str, url: str) -> str:
    """'home', 'challenge' or 'other' for the current page. Never returns the URL."""
    parts = urlsplit(url)
    host = (parts.hostname or "").lower()
    if host not in _HOSTS[site]:
        return "other"
    path = parts.path or "/"
    if _CHALLENGE_PATHS[site].search(path):
        return "challenge"
    if site == "x" and path.rstrip("/") == "/home":
        return "home"
    if site == "instagram" and path == "/":
        return "home"
    return "other"


def challenge_text(visible_text: str) -> bool:
    return bool(_CHALLENGE_TEXT.search(visible_text or ""))


def click_allowed(site: str, label: str) -> bool:
    return bool(_ALLOWED_CLICKS[site].match((label or "").strip()))


# Stops that mean a person must look before the site runs again (persisted as a block).
BLOCKING_STOPS = ("challenge-page", "challenge-text", "logged-out", "left-home-feed", "repeated-errors")


def stop_reason(site: str, url: str, visible_text: str, password_field: bool = False) -> Optional[str]:
    """Why this site must stop now, or None to carry on (fixed words only). A visible password
    field means the session expired (Instagram shows its login form at / when logged out)."""
    if password_field:
        return "logged-out"
    kind = page_kind(site, url)
    if kind == "challenge":
        return "challenge-page"
    if challenge_text(visible_text):
        return "challenge-text"
    if kind != "home":
        return "left-home-feed"
    return None
