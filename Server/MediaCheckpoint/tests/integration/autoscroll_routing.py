"""Run inside the still-autoscroll image on the test network: does Chromium, with the scroller's
own arguments, reach the media hosts through the checkpoint and trust only its pinned CA?"""
import json
import sys
import tempfile

sys.path.insert(0, "/app")
from browser_args import chromium_args  # noqa: E402
from playwright.sync_api import sync_playwright  # noqa: E402

ip, spki, wrong_spki = sys.argv[1:4]


def fetch(pin: str, url: str = "https://pbs.twimg.com/media/RoutingCheck.jpg?s=0.01") -> dict:
    with sync_playwright() as p:
        ctx = p.chromium.launch_persistent_context(tempfile.mkdtemp(), headless=True,
                                                   args=chromium_args(ip, pin, ["--no-sandbox"]))
        page = ctx.new_page()
        try:
            r = page.goto(url, timeout=20000)
            out = {"status": r.status, "via_checkpoint": r.headers.get("x-still-media"),
                   "upstream_body": b"SCORE=0.01" in r.body()}
        except Exception as e:  # noqa: BLE001
            out = {"error": "cert" if "CERT" in str(e).upper() else type(e).__name__}
        ctx.close()
        return out


def history_kept() -> int:
    """The managed policy's effect: URLs kept in History after two page loads, headed as in real
    sessions (headless doesn't write History at all, so it would prove nothing). Expect 0; the
    same check without the policy gives 2."""
    import os
    import sqlite3
    import subprocess
    import time
    srv = subprocess.Popen([sys.executable, "-m", "http.server", "8765", "--bind", "127.0.0.1", "--directory", "/tmp"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(1)
    profile = tempfile.mkdtemp()
    try:
        with sync_playwright() as p:
            ctx = p.chromium.launch_persistent_context(profile, headless=False,
                                                       args=chromium_args(ip, spki, ["--no-sandbox"]))
            page = ctx.new_page()
            page.goto("http://127.0.0.1:8765/")
            page.wait_for_timeout(2000)
            page.goto("http://127.0.0.1:8765/?b")
            page.wait_for_timeout(4000)
            ctx.close()
        time.sleep(2)
    finally:
        srv.terminate()
    db = os.path.join(profile, "Default", "History")
    if not os.path.exists(db):
        return -1  # no History file at all: the check couldn't run
    con = sqlite3.connect(db)
    try:
        return con.execute("select count(*) from urls").fetchone()[0]
    finally:
        con.close()


print(json.dumps({"history_urls": history_kept(), "pinned": fetch(spki), "wrong_pin": fetch(wrong_spki),
                  # a *.cdninstagram.com name: the wildcard resolver rule
                  "wildcard": fetch(spki, "https://scontent.cdninstagram.com/v/t51.2885-15/Wild.jpg?s=0.01")}))
