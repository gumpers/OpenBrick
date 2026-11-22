# Still media checkpoint (X + Instagram)

Dedicated Tailscale node (`still-media`) on the maintainer's always-on PC that
intercepts TLS **only** for X media hosts:

- `pbs.twimg.com` — images / video thumbnails
- `video.twimg.com` — videos

The maintainer configures Tailnet **split DNS** later (admin console — not this
stack) so only those two names resolve via this node's `:53`. Everything
else on the phone stays direct.

## Appliance mode (commercial track)

Everything below about stage 1 and 2 still works unchanged: with no
`state/config/appliance.json`, the checkpoint builds its policy from the
same environment variables as before. Appliance mode adds per-device
policy, onboarding, health and metrics, updates, backups and a second
classifier backend. Design: `docs/architecture.md`; hardware: `docs/hardware.md`.

```bash
./scripts/stilladm.py init --name "Smith Home"            # config, CA, profile
./scripts/stilladm.py device add teen-iphone --ip 100.x.y.z --threshold 0.35
./scripts/stilladm.py sheet teen-iphone                   # steps for the device
CLASSIFY=1 ./scripts/up.sh                                # start (GPU auto-detected)
./scripts/stilladm.py status                              # health, coverage
./scripts/stilladm.py device pause teen-iphone            # applies in ~5 s
./scripts/backup.sh                                       # encrypted CA + config
./scripts/update.sh v1.1.0                                # update, auto-rollback
```

Tests: `python3 -m unittest discover -s tests` (unit) and
`tests/integration/run.sh` (real checkpoint image against a fake CDN and
classifier on an internal Docker network; no ports, no internet).
`tests/bench/bench.py` compares classifier backends' latency and scores.
`tests/eval/` measures recall and false positives per category (lingerie,
swimwear, sexualised poses, ...) on a labelled Open Images set; results and
recommended thresholds are in `docs/classifier-evaluation.md`. The X asset
routing and latency evidence is in `docs/x-media-refinement.md`.
Readiness-probe proof signals (native-app attribution, per-device coverage,
blind spots) are in `docs/x-proof-signals.md`: diagnostics only, they unlock nothing.

X video segments need two positive segment verdicts before the checkpoint
stops playback. A positive thumbnail still blocks the linked video before it
is fetched. Set `VIDEO_CONFIRMATIONS=1` only for a device that accepts the
single-segment false-positive risk.

## Stage 1 (current default)

`CLASSIFY=0` — pure pass-through. Decrypt with our name-constrained CA,
fetch the real object from X, return unmodified bytes. Goal: learn whether
the native X iOS app accepts our leaf certificates or pins.

## Stage 2

`CLASSIFY=1 ./scripts/up.sh` — same path, then ask the bundled classifier
(`classifier/`, contract in `docs/classifier-contract.md`). Explicit
images become a neutral placeholder tile; explicit videos (and their thumbnails) are
refused, and once flagged are blocked before being fetched again. If the
classifier is down, media is blocked (`FAIL_OPEN=0`).

## Layout

| Path | Purpose |
|------|---------|
| `docker-compose.yml` | `tailscale` + `dns` + `checkpoint` (shared netns) |
| `tailscale/entrypoint.sh` | Runs tailscaled; waits for login with no timeout |
| `ca/openssl-ca.cnf` | Name-constrained CA (`twimg.com` only) |
| `checkpoint/` | mitmdump + Python addon (`addon.py`, `media.py`, `policy.py`, `backends.py`, `verdicts.py`, `metrics.py`, `admin.py`, `probe.py`, `signals.py`) |
| `config/` | example appliance config |
| `classifier/` | image/video classifier: `vit` (torch, GPU via `docker-compose.gpu.yml`, else CPU) and `light` (`Dockerfile.onnx`, ONNX int8, CPU) |
| `tests/` | `python3 -m unittest discover -s tests` |
| `dns/` | CoreDNS template |
| `scripts/` | stilladm (admin CLI), up/down, update, backup/restore, generate/rotate CA, login-url, mobileconfig |
| `state/` | **gitignored** runtime: CA key, Tailscale state, cache |

## PC bring-up

```bash
# From the Mac: copy sources (never state/) to the PC checkout
rsync -a --exclude state/ --exclude __pycache__ \
  Server/MediaCheckpoint/ \
  development-pc:OpenBrick/Server/MediaCheckpoint/

ssh development-pc
cd ~/OpenBrick/Server/MediaCheckpoint
./scripts/up.sh
```

`up.sh` creates the CA once, starts the `still-media` node, and prints a
**Tailscale login URL**. The URL stays valid until someone approves it
(`tailscale/entrypoint.sh` replaces the image's boot script, which gave up
after 60s and issued a new URL each time). After approval `up.sh` writes the
node's IPv4 to `state/node-ipv4`, renders DNS, and starts DNS and the
checkpoint bound to that IP only. If you stop `up.sh` before approving,
just run it again. To have it finish on its own whenever approval happens:
`WAIT_SECS=86400 nohup ./scripts/up.sh > state/up.log 2>&1 &`.

If the login page won't load ("cannot provide a secure connection"), check
that the tailnet DNS filter isn't blocking `*.tailscale.com`; it resolves to
`0.0.0.0` when blocked.

```bash
./scripts/login-url.sh          # "logged-in <ip>" or the current login URL
./scripts/make-mobileconfig.sh  # iOS profile with the CA cert only
CLASSIFY=1 ./scripts/up.sh      # stage 2: enable classification (persisted in .env)
./scripts/down.sh               # stop containers; keep state/
```

## Keeping it up on the WSL host

A WSL update on 10 November 2026 stopped WSL, failed, and left the checkpoint down for about 8 hours until the PC rebooted. Two user-level launchers (no admin) now restart it after the Windows user logs in:

- Windows Scheduled Task `Still-WSL-Keepalive`, at logon and every 5 minutes. It runs `wscript.exe //B %LOCALAPPDATA%\Still\keepalive.vbs task`.
- `Still-WSL-Keepalive.vbs` in the user's Startup folder, as a backup.

Both start WSL Ubuntu if it's stopped, then run `~/.local/share/still/keepalive.sh loop` (installed from `scripts/keepalive.sh`). One copy holds a lock, keeps the distro running, and every 60 s starts any of `still-media-tailscale`, `-dns`, `-classifier` or `-checkpoint` that isn't running (tailscale first, since dns and checkpoint share its network). Docker itself is left to systemd, with no sudo. Every check, restart and failure is logged to `~/.local/state/still/keepalive.log`. To stop it restarting containers, create `~/.config/still/keepalive.disabled`. To remove it, delete the task, both `.vbs` files and the installed script. the maintainer's own `WSL-Ubuntu-Boot` task (boot trigger) is unchanged.

Limit: both launchers need the maintainer logged in. Tasks that run without a logged-in user need admin to register, which wasn't used.

## Reading the stage 1 result

```bash
docker logs -f still-media-checkpoint | grep -E "TLS|twimg"
```

- `TLS ok <ip> sni=pbs.twimg.com requests=N`: the client trusted our
  certificate and loaded media. Stage 1 passes.
- `TLS refused? <ip> sni=... closed with no request`: the client finished
  the handshake and then hung up. With TLS 1.3 that is how a refused
  certificate looks from the server. If X shows this while Safari loads
  `https://pbs.twimg.com/...` fine, the X app pins certificates.
- Logs record host and status only, never paths, so the log is not a
  history of what was viewed. Blocked items (stage 2) are logged with URL.

## Readiness probe (OpenBrick app, Desktop PC mode)

The app checks the whole path from the phone with one request:
`GET https://pbs.twimg.com/.openbrick/probe?n=<nonce>`. The checkpoint
answers it itself (`checkpoint/probe.py`) and never forwards it to X. The
answer is a small JSON marker that echoes the nonce and reports whether
classification is on, whether X is filtered for this device, whether the
classifier was up at its last probe, and whether the config is valid. It
carries no IPs, URLs or device names.

Only a fully working path produces the marker. If Tailscale or split DNS is
off, the real CDN answers without it. If the CA isn't trusted, TLS fails.
If the device is unknown or paused, the connection is dropped. The app maps
each of these to a specific "not ready" reason
(`Sources/StillCore/CheckpointProbe.swift`) and treats only a full pass as
ready. Requests are counted under `still_requests_total{outcome="probe"}`.

```bash
# From an allowlisted device (with the CA trusted and split DNS on):
curl -s "https://pbs.twimg.com/.openbrick/probe?n=$(openssl rand -hex 16)"
```

## Verified offline on the PC (2026-11-03)

Tested in throwaway containers before the node was authorized:

- DNS: A for both hosts → node IP; AAAA and HTTPS → NOERROR, empty;
  `abs.twimg.com`, `x.pbs.twimg.com`, `google.com` → NXDOMAIN.
- TLS: leaf for each host chains to our CA (`Verify return code: 0`), SAN
  `pbs.twimg.com, video.twimg.com`, EKU serverAuth, HTTP/2 and HTTP/1.1.
- Name constraint: a leaf minted for `example.com` fails with
  `permitted subtree violation`.
- Upstream: real objects fetched from X with upstream certificate
  verification on; other SNI → 421; non-allowlisted client → connection
  dropped.
- Stage 2 with a fake classifier: explicit image → 1x1 blank, clean image →
  real bytes, classifier unreachable → blank (fail closed, not cached).

Not yet verified: anything over the tailnet (needs node approval), and the
X app itself (needs CA trust and split DNS on the phone).

## Security notes

- CA private key is created **on the PC** under `state/ca/ca.key` (mode 600).
  Never print it, never copy it off the PC, never commit it.
- CA carries critical `nameConstraints` permitting only `twimg.com` /
  `*.twimg.com`, `basicConstraints=critical,CA:TRUE,pathlen:0`,
  `keyUsage=critical,keyCertSign,cRLSign`.
- Only allowlisted client IPs (iPhone `100.64.0.21`, Mac `100.64.0.22`
  by default) are served; others are dropped.
- DNS and the checkpoint listen on the node's tailnet IPv4 only, not on
  the Docker bridge. Upstream TLS to X is verified normally.
- Tailnet ACLs must allow the iPhone to reach `still-media` on TCP 443 and
  UDP/TCP 53 (the default allow-all policy does).
- Does **not** use Funnel, does **not** change host `tailscale serve`,
  does **not** advertise subnet routes or exit node.
- Existing `still-pir*` containers are untouched.

## Phone steps (the maintainer / parent)

1. Authorize `still-media` via the login URL.
2. Install `state/ca/StillMediaCheckpointCA.mobileconfig` (or `ca.crt`).
3. Settings → General → About → **Certificate Trust Settings** → enable
   full trust for “Still Media Checkpoint CA”.
4. In Tailscale admin: split DNS for `pbs.twimg.com` and `video.twimg.com`
   → `still-media`'s tailnet IPv4 (from `./scripts/login-url.sh`).
5. Open X; confirm images load (stage 1 pass) or fail (likely pinning).

## Scope

The project rules out HTTPS interception in general. This checkpoint is the
one exception, limited to the listed media hosts.

## Brief truncation note

The launching brief was cut off mid-sentence at `**Produ`, before the
classifier contract. Remaining behaviour (source-IP allowlist, classifier
contract at `:8090`, pass-through default, blank placeholders,
mobileconfig) was reconstructed from the approved design. The classifier
contract in `docs/classifier-contract.md` is provisional until checked
against the classifier agent's version.

## Instagram (added 2026-11-03)

The same checkpoint covers the native Instagram app. Its media comes from
many hostnames under two zones, `cdninstagram.com` and `fbcdn.net`, so:

- the CA is name-constrained to `twimg.com`, `cdninstagram.com` and
  `fbcdn.net` (`ca/openssl-ca.cnf`); widening it meant minting a new CA with
  `scripts/rotate-ca.sh` (old CA and leaf cache moved to `state/previous-*`),
  and the new profile must be installed on each device;
- the DNS responder answers every name under those two zones with the node IP,
  and split DNS needs `cdninstagram.com` and `fbcdn.net` → still-media as well
  as `twimg.com`;
- `ALLOWED_HOSTS` accepts `.zone` suffixes and routes upstream by SNI.

Side effect to know about: Facebook, Messenger and Threads also load media
from `fbcdn.net` / `cdninstagram.com`, so their images and videos pass through
the checkpoint too (and are classified). If one of those apps pins
certificates, its media will fail to load; the checkpoint log shows this as
`TLS refused`.

Instagram videos are progressive MP4s fetched in byte ranges. The first
range carries the header (ftyp+moov) and is classified; the checkpoint keeps
that header (metadata only) and sends each later range with it, so later
ranges are classified too. A later range whose first range the checkpoint
never saw cannot be decoded; it is passed unless the device has
`undecodable: block`. Every range shares one media key, so once any chunk
is explicit the rest are blocked unfetched.
