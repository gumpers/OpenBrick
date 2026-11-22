# Feed scroller (autoscroll)

Status: built at the maintainer's request on 17 November 2026 ("setup auto scroll for x and insta"). The maintainer has no Instagram app on the phone, so no Instagram media reached the evaluation capture. The supervisor explained the risks (account flagging, terms of service) and the maintainer chose to go ahead for both sites. **Off by default**; it only runs after the maintainer has signed in, and `scripts/autoscroll.sh off` stops it at once.

## What it does

A Chromium (Playwright 1.65) on development-pc scrolls the X and Instagram **home feeds**, read-only and human-paced. The images it loads pass through the checkpoint like the phone's do. The approved evaluation capture (`x-evaluation-capture.md`) keeps them under the unchanged data rules: teacher labels only, aggregate reports, 30-day retention, the frozen X-test and IG-test splits, and a child screen that fails closed. Capture rows carry `client: "scroller"` (the phone's are `"phone"`, the Mac's `"desktop"`), for aggregate comparisons only.

## Rules it enforces (`autoscroll/guard.py`, `pacing.py`)

| Rule | How |
|---|---|
| Home feed only: X Following / For You, Instagram home | It opens only `x.com/home` or `instagram.com/`. On any other page (DMs, profiles, search, Explore, stories, a post) the session stops. Popups and new tabs are closed at once. |
| Never interact | The only clicks: "Show N posts" / "Show more posts" / "See more posts", plus X's Following and For You tabs. Never like, follow, reply, share, or open anything. Scrolling is mouse-wheel only. |
| Challenges stop the site | A login, challenge, checkpoint or suspension page, or challenge text in a dialog or heading ("confirm it's you", captcha, "unusual activity", "try again later"), stops that site and marks it blocked in `state.json`. It is never solved automatically. A block persists until the maintainer signs in again (`autoscroll.sh login <site>`). |
| Blocks are deliberate | A block also follows leaving the home feed even briefly, a visible sign-in form, or two failed sessions in a row. It clears only when the maintainer signs in again (`autoscroll.sh login <site>`), and the site rejoins the next day's plan. Conservative on purpose. A corrupt `state.json` stops the scheduler instead of being overwritten. |
| Human pacing | Variable wheel steps (nudges, normal and skims), 3–12 s dwell between steps. X: 3–4 sessions of 20–30 minutes a day between 08:00 and 22:00 Sydney time, one per slot with random start times and at least 90 minutes apart. Instagram: 2 sessions of 8–12 minutes a day for its first week from first sign-in, then the X pattern. |
| Images only | Videos may autoplay but always muted (`--mute-audio`). The checkpoint captures still images only. Instagram video frames are never captured (`x-evaluation-capture.md`). |

## Network and trust (no system-wide change)

- **Network namespace.** The container shares the `still-media` Tailscale container's network namespace. Its traffic to the checkpoint comes from the node's own tailnet address (`state/node-ipv4`, `100.64.0.23`), which is a device of its own. No other process on the PC uses that source address. The alternative was a plain Docker bridge, which reaches the checkpoint from the PC's own tailnet address; every PC process shares that address and already resolves the media hosts to the checkpoint through split DNS, so scroller traffic couldn't be told apart.
- **Media routing.** `pbs.twimg.com`, `video.twimg.com`, `*.cdninstagram.com` and `*.fbcdn.net` go to the checkpoint through Chromium's `--host-resolver-rules`, in this browser only. Everything else resolves normally. `--disable-quic` keeps media on TCP.
- **Trust.** Only the checkpoint CA is trusted, through `--ignore-certificate-errors-spki-list` with the CA's SPKI hash, computed from `state/ca/ca.crt`. No blanket `--ignore-certificate-errors`, which the code refuses, and no system trust store change. The Docker e2e suite (`AUTOSCROLL_IMG=…`) checks both directions: through the checkpoint with the right pin, and a certificate error with any other pin.
- **Checkpoint config.** `docker-compose.yml` makes `100.64.0.23` a device with the same policy as the maintainer's devices (`ALLOWED_CLIENT_IPS`). It is never an admin client (`ADMIN_CLIENT_IPS`), and `CAPTURE_CLIENTS` labels capture rows.
- **Hardening.** The container runs as the host user, with no capabilities, no new privileges, a read-only root filesystem, `/tmp` on tmpfs, a 3 GB memory cap, 1.5 CPUs and `cpu-shares 256`, and bounded logs. Chromium's own sandbox needs user namespaces the container doesn't grant, so it runs with `--no-sandbox` and the container is the boundary.
- **No feed content kept.**
  - The disk and media cache live on tmpfs, and crash dumps are off.
  - A managed policy turns off the password manager, history, autofill, sync and metrics. It's installed where Chrome for Testing reads it, `/etc/opt/chrome_for_testing/policies`; the e2e suite checks no History URL is kept.
  - Before and after every session and login, everything in the profile's `Default/` folder **except cookies, local storage and preferences** is deleted, together with the top-level GPU and crash caches. This is a keep-list (`scroller._KEEP_IN_DEFAULT`), because Chromium keeps adding new stores.
  - Local storage stays because Instagram's sign-in needs it. It's site settings, not media, but it isn't inspected.
- **Local Network Access.** The checkpoint's tailnet address (100.64.0.0/10) counts as a local network to Chromium, so subresource requests from x.com or instagram.com to the routed media hosts were held for a permission prompt and never sent. Top-level navigation isn't checked, which is why the routing e2e didn't catch it. The managed policy allows local-network access for exactly `https://x.com` and `https://www.instagram.com` (`LocalNetworkAccessAllowedForUrls`, plus the older `InsecurePrivateNetworkRequestsAllowedForUrls`). Every other origin keeps the protection. Trade-off: scripts on those two sites could also reach other local addresses in this namespace (the read-only admin listener, the tailnet); see the next point.
- **Known exposure.** Sharing the namespace, the browser could reach the checkpoint's admin listener on 127.0.0.1 (read-only health, metrics and count-only signals) and the tailnet as the `still-media` node.

## Sign-in (once per site, by the maintainer)

```bash
LOGIN_MINUTES=120 scripts/autoscroll.sh login x           # prints a tailnet-only link and a one-time password
LOGIN_MINUTES=120 scripts/autoscroll.sh login instagram   # its own port, can be open at the same time
```

- The browser is served over noVNC on the node's tailnet address only (X on 6080, Instagram on 6081). It's protected by a random 8-character VNC password, printed once and never stored.
- The maintainer signs in normally, including any 2FA. The session closes by itself once the home feed appears, or when the time runs out.
- Credentials are never read, stored or logged. Only the browser profile's session cookies persist, in `~/.local/share/openbrick/still-autoscroll/profile/<site>/` (folder 0700, outside every checkout).

## Operation

```bash
scripts/autoscroll.sh on                  # start the scheduler (refused until a site is signed in)
scripts/autoscroll.sh off                 # kill switch: stops the scheduler and any login session
scripts/autoscroll.sh status              # switch, per-site sign-in and block, today's sessions
scripts/autoscroll.sh report 2026-11-18   # one day's totals: sessions, minutes, stops, capture by source/client
```

- `log.jsonl` holds one line per session or login, with counts only: site, seconds, scrolls, clicks and the stop reason. It never holds URLs, post text or images.
- Capture totals come from the capture index's `source` and `client` fields.
- Images by Instagram CDN asset class (kept or not) are in `still_ig_image_class_total{asset_class,captured}` on the checkpoint's `/metrics`. That's how the capture allowlist (`t51.2885-15`, `t51.29350-15`) is checked against what the web client loads. Class names describe a kind of asset, never an item.
