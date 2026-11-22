"""
Feed scroller: drives Chromium (Playwright) over one site's home feed so its
images pass through the checkpoint, where the approved evaluation capture
keeps them. Read-only and human-paced (pacing.py, guard.py).

Run inside the still-autoscroll container (Dockerfile, autoscroll.sh):

    python -m scroller login x|instagram     one-time sign-in through noVNC (tailnet only)
    python -m scroller session x|instagram   one session now (used by the scheduler)
    python -m scroller schedule              plan and run sessions until stopped

State lives in $AUTOSCROLL_DIR (a 0700 host folder):
    profile/<site>/   the browser profile: session cookies and local storage only. Caches,
                      history and IndexedDB are wiped before and after every session; the
                      password manager, history and autofill are off by managed policy
                      (Dockerfile), and the disk cache lives on tmpfs
    state.json        per site: first login date, blocked reason; no credentials
    log.jsonl         one count-only line per session: site, seconds, scrolls, clicks, stop

Nothing here reads, stores or logs credentials, URLs, post text or images.
"""

from __future__ import annotations

import datetime as dt
import json
import os
import random
import secrets
import subprocess
import sys
import time
from typing import Optional
from zoneinfo import ZoneInfo

import guard
import pacing
from browser_args import chromium_args

DIR = os.environ.get("AUTOSCROLL_DIR", "/data")
TZ = ZoneInfo("Australia/Sydney")
CHECKPOINT_IP = os.environ.get("CHECKPOINT_IP", "")
CA_SPKI = os.environ.get("CA_SPKI", "")
VNC_BIND = os.environ.get("VNC_BIND", "")          # tailnet address for the login session only
VNC_PORT = int(os.environ.get("VNC_PORT", "6080"))
LOGIN_TIMEOUT_SEC = int(os.environ.get("LOGIN_TIMEOUT_SEC", str(30 * 60)))
VIEWPORT = {"width": 1280, "height": 900}


# --- state and count-only log ----------------------------------------------------------

def _path(*p: str) -> str:
    return os.path.join(DIR, *p)


class StateCorrupt(Exception):
    pass


def load_state() -> dict:
    """The saved state, {} if there is none yet. A corrupt file raises instead of reading as empty,
    so nothing overwrites (and loses) the sign-in and block records."""
    try:
        with open(_path("state.json"), encoding="utf-8") as f:
            s = json.load(f)
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as e:
        raise StateCorrupt(type(e).__name__) from None
    if not isinstance(s, dict):
        raise StateCorrupt("not an object")
    return s


def save_state(state: dict) -> None:
    tmp = _path("state.json.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(state, f, sort_keys=True)
    os.replace(tmp, _path("state.json"))


def site_state(state: dict, site: str) -> dict:
    return state.setdefault("sites", {}).setdefault(site, {})


def log_line(**counts) -> None:
    rec = {"at": dt.datetime.now(TZ).isoformat(timespec="seconds"), **counts}
    fd = os.open(_path("log.jsonl"), os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    with os.fdopen(fd, "a", encoding="utf-8") as f:
        f.write(json.dumps(rec, sort_keys=True) + "\n")
    print(json.dumps(rec, sort_keys=True), flush=True)


# --- browser ---------------------------------------------------------------------------

# What survives between sessions: the sign-in (cookies, local storage) and settings. Everything
# else in the profile's Default/ folder (caches, history, session restore, IndexedDB, service
# workers, GPU caches, the many small databases Chromium keeps) is deleted before and after every
# session, so feed content never accumulates. A keep-list, because Chromium adds new stores often.
_KEEP_IN_DEFAULT = {"Cookies", "Cookies-journal", "Local Storage", "Preferences", "Secure Preferences", "LOCK"}
# Top-level profile folders that hold caches or crash data (the rest is Chromium's own state).
_WIPE_TOP = {"GrShaderCache", "ShaderCache", "GraphiteDawnCache", "Crashpad", "Crash Reports", "component_crx_cache",
             "Safe Browsing", "segmentation_platform", "optimization_guide_model_store", "BrowserMetrics"}


def wipe_profile(site: str) -> int:
    """Delete everything content-bearing from a site's profile; returns how many entries went."""
    import shutil
    base = _path("profile", site)
    removed = 0

    def remove(p: str) -> None:
        nonlocal removed
        if os.path.islink(p) or os.path.isfile(p):
            os.unlink(p)
        elif os.path.isdir(p):
            shutil.rmtree(p, ignore_errors=True)
        else:
            return
        removed += 1

    default = os.path.join(base, "Default")
    if os.path.isdir(default):
        for name in os.listdir(default):
            if name not in _KEEP_IN_DEFAULT:
                remove(os.path.join(default, name))
    if os.path.isdir(base):
        for name in os.listdir(base):
            if name in _WIPE_TOP or name.startswith("BrowserMetrics"):
                remove(os.path.join(base, name))
    return removed


def _context(p, site: str, headless: bool = False, close_popups: bool = True):
    if not (CHECKPOINT_IP and CA_SPKI):
        raise SystemExit("CHECKPOINT_IP and CA_SPKI must be set (autoscroll.sh does this)")
    profile = _path("profile", site)
    os.makedirs(profile, mode=0o700, exist_ok=True)
    ctx = p.chromium.launch_persistent_context(
        profile, headless=headless, viewport=VIEWPORT, locale="en-AU", timezone_id="Australia/Sydney",
        # Chromium's own sandbox needs user namespaces the container doesn't grant; the
        # container itself is the boundary (non-root, no capabilities, no new privileges).
        args=chromium_args(CHECKPOINT_IP, CA_SPKI, ["--no-sandbox"]),
        ignore_https_errors=False,
    )
    if close_popups:
        # While scrolling nothing new may open: every page after the first is closed at once.
        # (Not during sign-in, where a provider's sign-in popup must work.)
        ctx.on("page", lambda pg: pg.close())
    return ctx


def _password_field(page) -> bool:
    """A visible password input: the site is showing a sign-in form (the session expired)."""
    try:
        fields = page.locator("input[type=password]")
        return any(fields.nth(i).is_visible() for i in range(min(fields.count(), 5)))
    except Exception:  # noqa: BLE001
        return False


def _dialog_text(page) -> str:
    """Text that can carry a challenge: dialogs, the title and main headings (not feed posts)."""
    try:
        return page.evaluate(
            "() => [document.title, ...Array.from(document.querySelectorAll("
            "'[role=dialog], [role=alertdialog], h1, form')).map(e => e.innerText)].join('\\n').slice(0, 20000)")
    except Exception:  # noqa: BLE001 - a navigation mid-evaluate
        return ""


def _try_allowed_click(page, site: str) -> int:
    """Press a visible 'show more posts' control if there is one. Returns clicks made (0/1)."""
    for el in page.get_by_role("button").all()[:40]:
        try:
            label = (el.inner_text(timeout=200) or "").strip()
            if guard.click_allowed(site, label) and label.lower() not in ("following", "for you") and el.is_visible():
                el.click(timeout=2000)
                return 1
        except Exception:  # noqa: BLE001 - elements come and go while the feed updates
            continue
    return 0


def _choose_x_tab(page, rng: random.Random) -> int:
    """X only: pick the Following or For You tab for this session (both are home feed)."""
    want = rng.choice(("Following", "For you"))
    try:
        tab = page.get_by_role("tab", name=want, exact=True)
        if tab.count() and guard.click_allowed("x", want):
            tab.first.click(timeout=3000)
            return 1
    except Exception:  # noqa: BLE001
        pass
    return 0


def run_session(site: str, seconds: Optional[int] = None, rng: Optional[random.Random] = None) -> dict:
    rng = rng or random.Random(secrets.randbits(64))
    wipe_profile(site)
    state = load_state()
    ss = site_state(state, site)
    if ss.get("blocked"):
        return {"site": site, "stop": "blocked-earlier"}
    if not ss.get("logged_in_at"):
        return {"site": site, "stop": "not-logged-in"}
    today = dt.datetime.now(TZ).date()
    gentle = site == "instagram" and pacing.ig_gentle(dt.date.fromisoformat(ss["logged_in_at"][:10]), today)
    seconds = seconds or pacing.session_seconds(site, rng, gentle)
    started = time.monotonic()
    try:
        stop, scrolls, clicks = _scroll(site, seconds, rng, started)
    finally:
        wipe_profile(site)  # even if the browser failed mid-session
    result = {"site": site, "seconds": int(time.monotonic() - started), "scrolls": scrolls, "clicks": clicks,
              "stop": stop or "done", "gentle": gentle}
    state = load_state()
    ss = site_state(state, site)
    if stop in guard.BLOCKING_STOPS:
        ss["blocked"] = {"reason": stop, "at": dt.datetime.now(TZ).isoformat(timespec="seconds")}
    ss["errors_in_a_row"] = 0
    save_state(state)
    log_line(event="session", **result)
    return result


def _scroll(site: str, seconds: int, rng: random.Random, started: float) -> tuple[Optional[str], int, int]:
    from playwright.sync_api import sync_playwright

    scrolls = clicks = 0
    stop = None
    with sync_playwright() as p:
        ctx = _context(p, site)
        page = ctx.pages[0] if ctx.pages else ctx.new_page()
        page.goto(guard.HOME_URL[site], wait_until="domcontentloaded", timeout=45000)
        page.wait_for_timeout(4000)
        stop = guard.stop_reason(site, page.url, _dialog_text(page), _password_field(page))
        if not stop and site == "x":
            clicks += _choose_x_tab(page, rng)
        while not stop and time.monotonic() - started < seconds:
            page.mouse.move(rng.randint(400, 900), rng.randint(250, 700))
            page.mouse.wheel(0, pacing.scroll_step(rng, VIEWPORT["height"]))
            scrolls += 1
            page.wait_for_timeout(int(pacing.dwell(rng) * 1000))
            # Check first, click only if still on a clean home feed.
            stop = guard.stop_reason(site, page.url, _dialog_text(page), _password_field(page))
            if not stop and rng.random() < 0.25:
                clicks += _try_allowed_click(page, site)
        ctx.close()
    return stop, scrolls, clicks


# --- one-time login over noVNC (tailnet only) ----------------------------------------------

def login(site: str) -> int:
    """Open the site's login page in a visible browser and serve it over noVNC on the tailnet
    address only, with a random password, until the home feed appears or LOGIN_TIMEOUT_SEC
    passes. The maintainer types the credentials; nothing here reads or stores them."""
    from playwright.sync_api import sync_playwright

    if not VNC_BIND:
        raise SystemExit("VNC_BIND (the tailnet address) must be set")
    # The one-time password arrives in a 0600 file that is deleted as soon as it's read (never an
    # environment variable, which `docker inspect` shows, nor a command-line argument, which `ps`
    # shows). x11vnc reads its own copy from tmpfs and deletes that too ("rm:").
    src = os.environ.get("VNC_PASSFILE", "")
    try:
        with open(src, encoding="utf-8") as f:
            password = f.read().strip()
    finally:
        if src:
            try:
                os.unlink(src)
            except OSError:
                pass
    if len(password) < 8:
        raise SystemExit("VNC password file missing or too short")
    passfile = "/tmp/vncpw"
    fd = os.open(passfile, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(password + "\n")
    password = ""
    vnc = subprocess.Popen(["x11vnc", "-display", os.environ.get("DISPLAY", ":99"), "-passwdfile", f"rm:{passfile}",
                            "-localhost", "-forever", "-shared", "-quiet", "-rfbport", str(5900 + VNC_PORT - 6080)],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    web = subprocess.Popen(["websockify", "--web", "/usr/share/novnc", f"{VNC_BIND}:{VNC_PORT}", f"127.0.0.1:{5900 + VNC_PORT - 6080}"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    ok = False
    try:
        with sync_playwright() as p:
            wipe_profile(site)
            ctx = _context(p, site, close_popups=False)
            page = ctx.pages[0] if ctx.pages else ctx.new_page()
            page.goto(guard.LOGIN_URL[site], wait_until="domcontentloaded", timeout=45000)
            print(f"LOGIN READY site={site} port={VNC_PORT}", flush=True)
            deadline = time.monotonic() + LOGIN_TIMEOUT_SEC
            while time.monotonic() < deadline:
                page.wait_for_timeout(5000)
                if (guard.page_kind(site, page.url) == "home" and not guard.challenge_text(_dialog_text(page))
                        and not _password_field(page)):
                    page.wait_for_timeout(10000)  # let the session cookies settle
                    ok = True
                    break
            ctx.close()
            wipe_profile(site)
    finally:
        web.terminate()
        vnc.terminate()
        try:
            os.unlink(passfile)
        except OSError:
            pass
    state = load_state()
    ss = site_state(state, site)
    if ok:
        ss.setdefault("logged_in_at", dt.datetime.now(TZ).isoformat(timespec="seconds"))
        ss.pop("blocked", None)
        save_state(state)
    log_line(event="login", site=site, ok=ok)
    return 0 if ok else 1


# --- scheduler -------------------------------------------------------------------------------

def _record_error(site: str) -> None:
    """Count consecutive failed sessions; two in a row block the site for a person to look."""
    state = load_state()
    ss = site_state(state, site)
    ss["errors_in_a_row"] = int(ss.get("errors_in_a_row", 0)) + 1
    if ss["errors_in_a_row"] >= 2:
        ss["blocked"] = {"reason": "repeated-errors", "at": dt.datetime.now(TZ).isoformat(timespec="seconds")}
    save_state(state)


def _today_plan(state: dict, now: dt.datetime, rng: random.Random) -> dict:
    """Today's plan, persisted in state.json so a restart never re-plans or repeats a day."""
    day = state.get("schedule", {})
    if day.get("day") == str(now.date()):
        return day
    sessions: list[pacing.Session] = []
    for site in pacing.SITES:
        ss = site_state(state, site)
        if not ss.get("logged_in_at") or ss.get("blocked"):
            continue
        gentle = site == "instagram" and pacing.ig_gentle(dt.date.fromisoformat(ss["logged_in_at"][:10]), now.date())
        sessions += pacing.plan_day(site, now.date(), TZ, rng, gentle)
    sessions.sort(key=lambda s: s.start)
    day = {"day": str(now.date()), "plan": [pacing.session_to_dict(s) for s in sessions], "done": 0}
    state["schedule"] = day
    save_state(state)
    log_line(event="plan", day=day["day"], sessions={s: sum(1 for q in sessions if q.site == s) for s in pacing.SITES})
    return day


def schedule() -> None:
    """Run today's persisted plan, one session at a time, until the container is stopped
    (autoscroll.sh off). Missed sessions are skipped, never run late or twice."""
    rng = random.Random(secrets.randbits(64))
    while True:
        now = dt.datetime.now(TZ)
        try:
            state = load_state()
        except StateCorrupt as e:
            # Never overwrite it, never crash-loop under --restart: report and idle until fixed.
            log_line(event="state-corrupt", error=str(e))
            time.sleep(3600)
            continue
        day = _today_plan(state, now, rng)
        plan = [pacing.session_from_dict(d) for d in day["plan"]]
        session, done = pacing.due(plan, int(day.get("done", 0)), now)
        if done != day.get("done"):
            state["schedule"]["done"] = done
            save_state(state)
        if session is None:
            time.sleep(30)
            continue
        # Count it before running, so a crash mid-session can't make the restart run it again.
        state["schedule"]["done"] = done + 1
        save_state(state)
        if site_state(state, session.site).get("blocked"):
            continue
        try:
            run_session(session.site, session.seconds, rng)
        except Exception as e:  # noqa: BLE001 - one bad session must not stop the scheduler
            log_line(event="session", site=session.site, stop=f"error:{type(e).__name__}")
            _record_error(session.site)


def main(argv: list[str]) -> int:
    if len(argv) >= 2 and argv[0] == "login" and argv[1] in pacing.SITES:
        return login(argv[1])
    if len(argv) >= 2 and argv[0] == "session" and argv[1] in pacing.SITES:
        run_session(argv[1])
        return 0
    if argv[:1] == ["schedule"]:
        schedule()
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
