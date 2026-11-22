# Media checkpoint appliance: architecture for scale

Status: implemented on branch `feat/commercial-media-checkpoint`,
2026-11-04, except where a section says *planned*. Verification is in
section 13.

## 1. Goals and non-goals

Goals:

- One appliance serves a household or small organisation: several devices,
  each with its own policy (platforms, threshold, reporting, fail mode,
  classifier backend).
- Onboarding produces, for each device, the certificate profile, the DNS
  instructions (LAN and tailnet) and a fingerprint to check.
- Operators can see health and metrics, update safely, and back up the CA
  and configuration without the key ever leaving the box unencrypted.
- More than one classifier backend, selectable per device with fallback.
- The prototype's security properties are preserved: name-constrained CA,
  pathlen 0, key on the box only, allowlisted clients, fail closed by
  default, no media bodies logged or stored.

Non-goals for this branch: a web UI, a hosted control plane, Android, a
companion app, changing the live PC deployment.

## 2. Components

```
                 phone / mac (allowlisted IPs)
                         |  DNS :53 (three zones only)   TLS :443 (SNI routed)
                         v
   +------------------- appliance (Docker compose, one netns) ------------------+
   |  dns (CoreDNS)      checkpoint (mitmdump + addon)       admin :9090        |
   |                        |  policy.py backends.py verdicts.py metrics.py     |
   |                        |  admin.py media.py                                |
   |                        v                                                   |
   |  classifier (ViT, torch, GPU/CPU)   classifier-light (same ViT, ONNX int8) |
   |                                                                            |
   |  state/: ca/ (key 0600) config/appliance.json dns/Corefile cache/ releases/ |
   +----------------------------------------------------------------------------+
                         ^
                 scripts/stilladm.py  (init, device add/set/pause/rm, render, profile, sheet, status)
                 scripts/update.sh backup.sh restore.sh up.sh down.sh
```

Everything runs in one compose project. The checkpoint shares the network
namespace of either the `tailscale` service (tailnet mode) or the host
(LAN mode). Classifier services are on the compose network only.

## 3. Configuration and policy (implemented)

Single file `state/config/appliance.json`, mounted read-only into the
checkpoint (YAML accepted if a parser is present; JSON is canonical so the
CLI needs no dependencies). Example in `config/appliance.example.json`.
The checkpoint re-reads it within 5 seconds of a change; an invalid edit is
rejected, the running policy kept, and `/healthz` reports the error. A
file that is invalid at start makes the checkpoint refuse every device
(not fall back to the prototype's environment, whose defaults name
specific tailnet IPs).
`stilladm.py` validates with the same code before writing, so an invalid
file only appears if someone edits it by hand.

```json
{
  "version": 1,
  "appliance": {"name": "still-home", "mode": "tailnet", "upstream_dns": ["1.1.1.1", "9.9.9.9"]},
  "platforms": {
    "x": {"hosts": ["pbs.twimg.com", "video.twimg.com"]},
    "instagram": {"zones": ["cdninstagram.com", "fbcdn.net"]}
  },
  "classifier": {
    "backends": {
      "vit":   {"url": "http://classifier:8090/v1/classify", "timeout_sec": 20},
      "light": {"url": "http://classifier-light:8090/v1/classify", "timeout_sec": 10}
    },
    "order": ["vit", "light"]
  },
  "defaults": {"platforms": ["x", "instagram"], "threshold": 0.5,
               "fail_mode": "closed", "reporting": "counts", "backend": null},
  "groups": {"teens": {"threshold": 0.35, "reporting": "keys"}},
  "devices": [
    {"id": "iphone-a", "ips": ["100.64.0.21"], "group": "teens", "platforms": ["x", "instagram"]},
    {"id": "mac-a", "ips": ["100.64.0.22", "192.168.1.10"], "reporting": "none"}
  ],
  "admin": {"ips": ["100.64.0.22"], "listen_port": 9090}
}
```

Resolution order: `defaults` < `groups[device.group]` < device. A client
IP maps to exactly one device; unknown IPs are refused at connect, as
today. A device with `enabled: false` is refused too (so a parent can
"pause" a device without editing the allowlist).

Policy fields:

| Field | Values | Effect |
|---|---|---|
| `platforms` | subset of configured platforms | Media of these platforms is classified for this device; media of other configured platforms passes through unclassified (see note) |
| `threshold` | 0 to 1 | Applied to the backend's `score`; when a backend returns only `explicit`, that bool is used |
| `fail_mode` | `closed`, `open` | Classifier unavailable: block or pass |
| `reporting` | `none`, `counts`, `keys` (`urls` is accepted and behaves as `keys`) | What the blocked-media log line and metrics include. A URL is never logged |
| `backend` | backend name or null | Preferred backend; null uses `classifier.order` |
| `enabled` | bool | Refuse connections when false |

Note on `platforms`: an earlier draft refused other platforms with 421.
That breaks a device that should not be filtered for, say, X, because
Tailscale split DNS is tailnet-wide: every device's X media is sent to the
box regardless. Pass-through keeps such devices working. Hosts outside
every configured platform still get 421 and are never fetched.

X is configured as two exact hosts, not the `twimg.com` zone: the prototype
deliberately never intercepted `abs.twimg.com` (app code and styles), and
the first WIP of this file had widened that by accident.

Hosts and zones drive three artefacts: the CoreDNS match pattern, the CA
`nameConstraints` (zones as subtrees, exact hosts as themselves, so a new
X-only CA cannot sign for `abs.twimg.com`), and the addon's host allowlist.
All come from the same file (`stilladm.py render` writes the Corefile and
the CA template; the addon reads the file directly), so they cannot drift.
`render` and `/healthz` both check that the installed CA covers every
configured name and say which names it does not.

Backwards compatibility: with no `appliance.json`, the addon synthesises a
policy from the existing environment variables (`ALLOWED_CLIENT_IPS`,
`ALLOWED_HOSTS`, `FAIL_OPEN`, `CLASSIFIER_URL`), so the running prototype
keeps working unchanged.

## 4. Classification path (implemented)

Unchanged in shape; changed in three places.

1. **Verdicts are scores.** The verdict cache stores the backend's score
   (and the bool for backends that give none). The per-device threshold is
   applied at decision time, so two devices with different thresholds share
   one cache entry. Cache key is URL + body hash as before. Sticky media
   flags keep the highest score seen for a media key; a device blocks a
   flagged video or thumbnail unfetched only if that score clears its own
   threshold. Prototype cache entries (bool only) are still read.
2. **Backends with fallback.** `backends.py` holds a registry built from
   config. A device's preferred backend is tried first, then the rest of
   `classifier.order`. "Unavailable" (timeout, non-200, malformed) moves to
   the next backend; "undecodable" does not (it is an answer). Only when
   every backend is unavailable does `fail_mode` apply.
3. **Reporting level.** The blocked-media log line is rendered per device:
   `none` logs nothing, `counts` logs host and platform, `keys` logs the
   hashed media key, and `urls` logs the same hashed key (a URL to blocked media is a record of what was viewed, so it is never logged, for any platform). Default is `counts`.

4. **Later byte ranges.** For progressive MP4s fetched in ranges
   (Instagram `bytestart=`, iOS player `Range`), the first range's
   ftyp+moov header (metadata only) is kept by exact path, in memory and
   under `state/cache/inits/` with hashed names, and sent with each later
   range (`X-Header-Length`, `X-Range-Start`) so it can be decoded.
5. **Undecodable media.** Per device `undecodable`: `pass` (default, as
   before) or `block`. Audio-only bodies always pass. Cached as "no
   verdict" so devices sharing the cache each apply their own rule.

Added hardening: the `Alt-Svc` response header is removed so clients are
never invited onto HTTP/3 over UDP 443, which this proxy does not see.

## 5. Health, metrics and the pinning tripwire (implemented)

The addon starts a read-only HTTP server (`checkpoint/admin.py`) on port
9090 by default, in two listeners:

- the appliance's listen IP, accepting only `admin.ips`;
- `127.0.0.1` inside the checkpoint's network namespace, used by
  `update.sh` and `stilladm status` through `docker compose exec`. It is
  not reachable from off the box.

Peers not on the list are dropped in `verify_request`, before a byte is
read. There are no write endpoints.

- `GET /healthz` returns JSON and HTTP 503 when not ok: version, config
  source, load time and error, CA subject, SHA-256, expiry and days left,
  each backend's last probe (every 30 s), device counts, and a `coverage`
  state per platform. "Not ok" means: config error, CA unreadable or
  expired, CA does not cover a configured name, or (when classifying) no
  backend answering.
- `GET /metrics` returns Prometheus text: `still_requests_total{platform,
  outcome}` (allowed, blocked, blocked_flagged, failed_closed, failed_open,
  undecodable, passed), `still_classifier_latency_seconds` (histogram by
  backend), `still_classifier_errors_total`, `still_cache_total`,
  `still_tls_connections_total{device,platform,result}`,
  `still_clients_refused_total`, `still_backend_up`,
  `still_ca_days_remaining`, `still_coverage_ok{platform}`.

Tripwire: a TLS connection that fails, or completes and closes without a
request, counts as refused. Per platform over 15 minutes, if refusals
outnumber successes and there are at least 5, coverage is `degraded`. That
is the earliest sign that an app started pinning or a device stopped
trusting the CA, and what support and a status page should watch.

No URL, path or media byte is ever in metrics or health output (checked by
the integration test).

## 6. Onboarding (implemented as CLI; web UI planned)

`scripts/stilladm.py` (Python 3.9+, stdlib only, runs on the box):

| Command | Does |
|---|---|
| `init --name NAME [--mode tailnet\|lan] [--listen-ip IP]` | Writes `state/config/appliance.json`, renders the CA template, mints the CA with `generate-ca.sh` if absent, writes the profile |
| `device add ID --ip IP [--ip IP] [--group G] [--platforms x,instagram] [--threshold T] [--reporting R] [--fail-mode M] [--backend B]` | Adds a device and prints its onboarding sheet |
| `device set ID key=value ...`, `device pause/resume/rm ID`, `device list` | Edit and inspect; applied by the running checkpoint within 5 s |
| `admin-ip add/rm IP` | Who may read `/healthz` and `/metrics` over the network |
| `render [--ip IP]` | Writes `state/dns/Corefile` and `state/config/openssl-ca.cnf`; warns if the installed CA does not cover a configured name |
| `profile` | Writes `state/profiles/<name>.mobileconfig` (public cert only) and prints its SHA-256 |
| `sheet ID [--out FILE]` | Plain-language steps: install and trust the profile, check the fingerprint, DNS for tailnet (split DNS domains) or LAN (router DHCP or per-device DNS), how to check, what it does not do |
| `status [--url URL] [--json]` | Health summary; exit status 1 when not ok |

Every edit is validated with `policy.py` before it is written, and written
atomically. In LAN mode the rendered Corefile forwards every other name to
`appliance.upstream_dns`; in tailnet mode it answers NXDOMAIN, as before.
CoreDNS reloads the file on its own.

Planned: a local web page on the admin port wrapping the same commands,
with a QR code for the profile.

## 7. Updates (implemented; signing planned)

`scripts/update.sh [TAG]`:

1. Refuses if the checkout has local changes and a target was given.
2. Records the git revision and image IDs in `state/releases/<stamp>.json`
   and tags each running image `:rollback-<stamp>`.
3. Checks out the tag (if given), rebuilds and restarts the running
   services, and sets `STILL_VERSION` from `git describe`.
4. Waits up to 120 s for `/healthz` to be ok.
5. On any failure: checks the old revision out, re-tags the rollback
   images, restarts without building, and exits non-zero.

It never touches `state/ca`, `state/config` or `state/tailscale`.
Planned: verify a signed tag (or cosign-signed images from a registry)
before checkout, so a compromised git remote cannot push code to boxes.
Not yet exercised against a running stack on this branch (see 13).

## 8. Backup and restore (implemented)

`scripts/backup.sh [OUTDIR]` writes `still-<stamp>.tar.enc` and a
`.sha256` sidecar containing `state/ca`, `state/config`, `state/tailscale`
and `state/node-ipv4`. Not `state/cache` (rebuildable hashes) and not
`state/mitmproxy` (leaf certs, plus a key copy regenerated at start).
Encryption is `openssl enc -aes-256-cbc -pbkdf2 -iter 600000`; the
passphrase (12+ characters) is prompted twice or read from
`STILL_BACKUP_PASSPHRASE_FILE`, and never logged. Unreadable parts (for
example a root-owned `state/tailscale`) are skipped with a warning.

`scripts/restore.sh FILE` checks the sidecar, decrypts once to list the
archive and refuses anything outside those four paths, absolute paths or
`..`, refuses to overwrite an existing CA or config, then extracts and
resets the key to mode 600. The CA is the same, so devices need no new
profile.

Known gap: CBC with a checksum is not authenticated encryption. Moving to
`age` is planned once it is in the target OS images.

## 9. Classifier backends (implemented: two runtimes, one contract)

- `vit` (`classifier/Dockerfile`, `app.py`): torch, GPU via
  `docker-compose.gpu.yml`, else CPU. Image 10.5 GB with CUDA wheels.
- `light` (`classifier/Dockerfile.onnx`, `app_onnx.py`): ONNX int8
  (MatMul weights only; onnxruntime's CPU provider has no kernel for a
  quantised Conv), onnxruntime on CPU, no torch at runtime. Image 1.42 GB.
- Both share `frames.py` (frame extraction), `ensemble.py` (combining
  members) and `service.py` (HTTP contract), so they decode media and
  combine scores identically.
- Members (`MODELS`, `ensemble.py`): a backbone's own score, or a linear
  "suggestive" head on its [CLS] embedding (`classifier/heads/*.json`,
  trained on Open Images). Members sharing a backbone share its forward
  pass. Each member's operating point maps to 0.5; the score is the max.
  Defaults, chosen in `docs/classifier-evaluation.md`:
  - `vit` on GPU: `falconsai@0.5,head-adamcodd@0.2` (two ViT-B passes,
    224 and 384 px).
  - `vit` on CPU and `light`: `adamcodd224@0.5,head-adamcodd224@0.3` (one
    ViT-B pass: AdamCodd at 224 px).
- Frames: video sampled inside the span the bytes actually contain, with
  keyframes (scene cuts) first; up to 8 frames. Animated images: up to 6
  frames. Optional crops per member (`:tiles`).
- `up.sh` runs `classifier` plus `classifier-light` on a GPU box and
  `classifier-light` only on a CPU box, unless `CLASSIFIERS` says
  otherwise. With no appliance config it runs `classifier` only, as before.

Measured recall, false positives and latency: `docs/classifier-evaluation.md`.
The first version of this section reported Falconsai-only figures (light
vs vit drift 0.0002 on benign images); those are superseded.

Any third backend only has to follow `docs/classifier-contract.md` and be
listed in `classifier.backends`.

## 10. Hardware and VM targets

Full spec, sizing and what is still unmeasured: `docs/hardware.md`.

## 11. Security properties, restated after the changes

| Property | Where enforced | Tested |
|---|---|---|
| Interception limited to configured names | DNS pattern, CA nameConstraints and addon allowlist all from one file; X is two exact hosts | unit (`test_policy`), integration (abs.twimg.com: leaf rejected by client; with `-k`, 421 and not fetched) |
| CA cannot sign outside them | `nameConstraints` critical, `pathlen:0`; exact hosts for X on new CAs | openssl verify: pbs.twimg.com and cdninstagram.com leaves OK, abs.twimg.com and example.com rejected |
| CA key never leaves the box unencrypted | `generate-ca.sh` on box; `stilladm` reads the public cert only; backup encrypted; profile has the public cert only | backup round trip; profile parsed (DER of cert only) |
| Only configured devices served | `client_connected` refuses unknown or paused IPs before TLS; `request` re-checks | integration (unknown device; paused device without restart) |
| Fail closed by default | `fail_mode: closed`; only all-backends-unavailable triggers it; never cached | integration (closed blocks, open shows, outage not cached) |
| No media bodies stored or logged | Cache is hash + score; init cache header-only and capped; `reporting` controls the only URL-bearing line, default `counts` | integration (cache names and contents, log contents) |
| No HTTP/3 bypass invitation | `Alt-Svc` removed from responses | integration |
| Admin surface restricted, read-only | Socket-level allowlist; GET only | unit and integration |
| A bad config never widens scope | Invalid file at start: no device served, error in `/healthz`; invalid edit while running: previous policy kept | unit (`SafeLoadTests`) |

## 12. Open engineering questions

1. LAN mode is implemented (Corefile with forwarding, listen IP) but only
   tailnet mode has run on a real network. Needs a real phone on a home
   network using the box as DNS.
2. The tighter X name constraints (exact hosts rather than `twimg.com`)
   pass OpenSSL; iOS honouring host-form constraints is assumed, not
   tested. Test on a device before shipping it as the default; the live
   prototype's CA keeps the zone form.
3. Tailscale split DNS is tailnet-wide: a household member's device that
   is not enrolled loses X and Instagram media. Either onboarding enrols
   every device, or the box serves unenrolled tailnet devices as plain
   pass-through (needs the CA on them anyway). Product decision.
4. Per-device CA versus per-appliance CA: still one CA per appliance.
5. Wider permitted zones (to survive a CDN move without a new profile):
   needs the legal view on breadth before changing the default.
6. `light` accuracy on explicit media, and video latency on an N100, are
   unmeasured. Gate for the Tier 1 bundle (assessment, gate 4).
7. `update.sh` has not been run against a live stack; it needs one
   end-to-end run on a spare box, including a forced rollback.
8. Signed releases and authenticated backup encryption (section 7, 8).

## 13. Verification on this branch (2026-11-04)

- Unit tests: `python3 -m unittest discover -s tests`, 45 tests (13 from
  the prototype).
- Integration: `tests/integration/run.sh` builds the checkpoint image and
  runs it with its real entrypoint against a fake CDN (TLS, upstream
  verification on) and a fake classifier on an internal Docker network
  with no published ports: 26 checks pass, covering per-device thresholds
  sharing a verdict, per-device platforms, sticky flags per threshold
  (thumbnail blocked without an upstream fetch), unknown and paused
  devices, name constraints, 421 for unconfigured hosts, `/healthz` and
  `/metrics` access and content, backend fallback, fail closed and open,
  outage not cached, hot reload, logging per reporting level, cache
  contents, and `Alt-Svc` removal.
- `stilladm`: init, add, validation failures, set, pause, list, render,
  profile, sheet run against a temporary state directory.
- Backup and restore round trip; refusals for existing CA, wrong
  passphrase and an archive with an unexpected path.
- Classifier benchmark as in section 9.

Not verified: anything on a real phone, LAN mode on a real network,
`update.sh` against a running stack, `light` on N100 hardware, `light` on
video, accuracy of either backend on explicit media.
