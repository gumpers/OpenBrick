"""
Still X media checkpoint — mitmproxy addon.

Stage 1 (CLASSIFY=0): terminate TLS with the name-constrained CA, fetch the
real object from X, return unmodified bytes. Used to test whether the X iOS
app accepts our leaf certs or pins.

Stage 2 (CLASSIFY=1): same, then POST the body to the classifier; if explicit,
return a blank placeholder instead of the real bytes. Videos are linked to
their thumbnails by media key (see media.py): once any part of a video, or
its thumbnail, is explicit, every later request for it is blocked before it
is fetched.

Who is served and how strictly comes from checkpoint/policy.py: per-device
platforms, threshold, fail mode, reporting level and classifier backend,
loaded from /state/config/appliance.json or, if absent, from the
prototype's environment variables (ALLOWED_CLIENT_IPS etc.).
"""

from __future__ import annotations

import asyncio
import functools
import hashlib
import logging
import os
import re
import threading
import time
from collections import OrderedDict
from concurrent.futures import ThreadPoolExecutor
from typing import Optional

from mitmproxy import http

import backends
import canary as canary_mod
import policy as policy_mod
import probe as probe_mod
import redact
import refkey
import signals as signals_mod
from admin import ca_info, serve as serve_admin
from media import (HEADER_MAX_BYTES, byte_range, instagram_asset_class, instagram_capture_allowed,
                   is_audio_only_init,
                   still_image_signature, is_audio_path, is_video_path, looks_like_ts,
                   is_video_thumbnail, is_x_static_asset, media_key, mp4_header,
                   mp4_kind, path_shape, resolution, should_classify_media,
                   video_segment_window)
from metrics import Metrics
from verdicts import VerdictCache, VideoEvidence, cache_key
from xcapture import Capture

log = logging.getLogger("still-media")

VERSION = os.environ.get("STILL_VERSION", "dev")
CLASSIFY = os.environ.get("CLASSIFY", "0").strip() in {"1", "true", "TRUE", "yes", "YES"}
CACHE_DIR = os.environ.get("CACHE_DIR", "/state/cache")
CA_CERT = os.path.join(os.environ.get("CA_DIR", "/state/ca"), "ca.crt")
_CACHE_TTL_SEC = float(os.environ.get("CACHE_TTL_SEC", "86400"))
_PROBE_EVERY_SEC = float(os.environ.get("BACKEND_PROBE_SEC", "30"))
_VIDEO_CONFIRMATIONS = max(1, int(os.environ.get("VIDEO_CONFIRMATIONS", "2")))
# A positive thumbnail blocks its whole video before any of it plays only when it is this
# confident (or the device threshold, if higher). A weaker positive thumbnail is one of the
# video's confirmations instead, so one borderline preview can't kill a clean video.
_THUMBNAIL_PREBLOCK_MIN = float(os.environ.get("THUMBNAIL_PREBLOCK_MIN", "0.7"))


def _strong_thumbnail(dev: "policy_mod.DevicePolicy", score: Optional[float], explicit: Optional[bool]) -> bool:
    """Thumbnail evidence strong enough to preblock its video for this device."""
    if score is None:
        return bool(explicit)  # a backend that gives no score: its explicit verdict stands
    return score >= max(dev.threshold, _THUMBNAIL_PREBLOCK_MIN)
_VIDEO_EVIDENCE_TTL_SEC = 30.0
# Classifier canary (canary.py): fixtures through each device's own decision path.
CANARY_DIR = os.environ.get("CANARY_DIR", "/state/config/canary")
_CANARY_EVERY_SEC = float(os.environ.get("CANARY_EVERY_SEC", "120"))
_CANARY_MAX_AGE_SEC = int(os.environ.get("CANARY_MAX_AGE_SEC", "300"))
_CLEAN_FIXTURE = canary_mod.clean_fixture()
# Docker-suite hook only: a stand-in fixture's hash, honoured solely when the
# suite's explicit flag is also set. Without the flag the variable is refused
# (and logged at load), so a stray setting cannot fake a canary pass.
_INTEGRATION_TEST = os.environ.get("STILL_INTEGRATION_TEST", "") == "1"


def _canary_positive_sha256(env=os.environ) -> str:  # noqa: ANN001
    override = env.get("CANARY_POSITIVE_SHA256", "").strip()
    if override and env.get("STILL_INTEGRATION_TEST", "") == "1":
        return override
    return canary_mod.POSITIVE_SHA256


_CANARY_POSITIVE_SHA256 = _canary_positive_sha256()


# Invalid config file: serve nobody and say why in /healthz (policy.py).
POLICY, CONFIG_ERROR = policy_mod.load_safely()
if CONFIG_ERROR:
    log.error(f"appliance config invalid, refusing every device: {CONFIG_ERROR}")
CONFIG_LOADED_AT = int(time.time())
_CONFIG_PATH = os.environ.get("APPLIANCE_CONFIG", "/state/config/appliance.json")
_RELOAD_EVERY_SEC = 5.0
_reload_state = {"checked": 0.0, "mtime": None}


def _config_mtime() -> Optional[float]:
    try:
        return os.stat(_CONFIG_PATH).st_mtime
    except OSError:
        return None


_reload_state["mtime"] = _config_mtime()


def maybe_reload() -> None:
    """Pick up `stilladm` edits (pause a device, change a threshold) within
    a few seconds, without a restart. A bad edit keeps the running policy
    and is reported in /healthz; it never falls back to something wider."""
    global POLICY, CONFIG_ERROR, CONFIG_LOADED_AT
    now = time.monotonic()
    if now - _reload_state["checked"] < _RELOAD_EVERY_SEC:
        return
    _reload_state["checked"] = now
    mtime = _config_mtime()
    if mtime is None or mtime == _reload_state["mtime"]:
        return
    _reload_state["mtime"] = mtime
    try:
        new = policy_mod.load_file(_CONFIG_PATH)
    except (policy_mod.PolicyError, OSError, ValueError) as e:
        CONFIG_ERROR = f"reload rejected, previous policy kept: {e}"
        log.error(CONFIG_ERROR)
        return
    POLICY, CONFIG_ERROR, CONFIG_LOADED_AT = new, None, int(time.time())
    log.info(f"policy reloaded: devices={len(POLICY.devices)} platforms={sorted(POLICY.platforms)}")
METRICS = Metrics()
# Secret for block-log refs: state/ (the cache volume), 0600, created on first start, never logged.
REF_KEY = refkey.load_or_create(os.environ.get("REF_KEY_PATH", os.path.join(CACHE_DIR, "ref.key")))
# mitmproxy's own messages that can echo a request line (path and query): redacted before any
# handler sees them (redact.py).
redact.install()
# Classifier calls run off the event loop in two pools, so images never wait
# behind video: a video call takes seconds (ffprobe/ffmpeg decode and up to 8
# frames), an image a few hundred ms. The video pool's size is also the cap on
# concurrent video decodes the checkpoint asks of the classifier; queued video
# segments wait here (verdicts are unchanged, only later), leaving the
# classifier's inference slots free for images.
VIDEO_CLASSIFY_CONCURRENCY = max(1, int(os.environ.get("VIDEO_CLASSIFY_CONCURRENCY", "2")))
_IMAGE_POOL = ThreadPoolExecutor(max_workers=max(2, int(os.environ.get("IMAGE_CLASSIFY_CONCURRENCY", "8"))),
                                 thread_name_prefix="still-image")
_VIDEO_POOL = ThreadPoolExecutor(max_workers=VIDEO_CLASSIFY_CONCURRENCY, thread_name_prefix="still-video")
# A call still queued after this long is not made: the client has usually
# scrolled past, and an overloaded classifier counts as unavailable, so the
# device's fail mode applies (closed: blocked), as for any outage.
CLASSIFY_QUEUE_MAX_SEC = float(os.environ.get("CLASSIFY_QUEUE_MAX_SEC", "20"))
_QUEUE_EXPIRED = object()


def _classify_job(enqueued: float, *args, **kwargs):  # noqa: ANN002, ANN003
    if time.monotonic() - enqueued > CLASSIFY_QUEUE_MAX_SEC:
        return _QUEUE_EXPIRED
    return backends.classify(*args, **kwargs)
VERDICTS = VerdictCache(CACHE_DIR, ttl_sec=_CACHE_TTL_SEC)
# Opt-in evaluation capture (checkpoint/xcapture.py). Off unless XCAPTURE_DIR is set.
XCAPTURE = Capture.from_env()
# Instagram image capture: approved, but held until the maintainer decides whether DM photos and story
# images (same CDN classes as feed posts) are in scope. Off unless explicitly switched on, so a
# rebuild from main never starts it by accident.
XCAPTURE_INSTAGRAM = os.environ.get("XCAPTURE_INSTAGRAM", "0").strip() == "1"


def _capture_clients(spec: str) -> dict[str, str]:
    """CAPTURE_CLIENTS "ip=label,..." -> {ip: label}; labels outside xcapture.CLIENTS are dropped."""
    out: dict[str, str] = {}
    for part in (spec or "").split(","):
        ip, _, label = part.strip().partition("=")
        if ip and label.strip() in CAPTURE_CLIENT_LABELS:
            out[ip.strip()] = label.strip()
    return out


CAPTURE_CLIENT_LABELS = ("phone", "desktop", "scroller")
CAPTURE_CLIENTS = _capture_clients(os.environ.get("CAPTURE_CLIENTS", ""))


def _offer_capture(body: bytes, content_type: str, score, explicit, device: str | None = None,
                   kind: str | None = None, source: str | None = None, client_ip: str | None = None) -> None:
    """Hand a classified X or Instagram post image to the capture queue. Never raises, never
    blocks, never affects the decision made after it."""
    try:
        XCAPTURE.offer(body, content_type, score, explicit, device, kind, source,
                       CAPTURE_CLIENTS.get(client_ip or ""))
    except Exception:  # noqa: BLE001
        pass
# Under the cache volume: the only writable state the live compose mounts.
SIGNALS_DIR = os.environ.get("SIGNALS_DIR", os.path.join(CACHE_DIR, "signals"))
ATTRIBUTION = signals_mod.Attribution(SIGNALS_DIR)


def _listen_host() -> str:
    host = os.environ.get("LISTEN_HOST", "").strip()
    if host:
        return host
    try:
        with open("/state/node-ipv4", "r", encoding="utf-8") as f:
            return f.read().strip()
    except OSError:
        return ""


def _media_ref(mkey: Optional[str], url: str) -> str:
    """Hashed reference for block log lines: keyed with this appliance's secret (refkey.py), so it
    links lines to each other here but can't be checked against a guessed post elsewhere."""
    return refkey.media_ref(REF_KEY, mkey or url)


# Fixed-size neutral tile so blocked images keep their layout in X instead of
# collapsing into broken-image icons. The asset contains no user data.
try:
    with open(os.path.join(os.path.dirname(__file__), "blocked-placeholder.png"), "rb") as _f:
        _BLOCKED_PLACEHOLDER = _f.read()
except OSError:
    _BLOCKED_PLACEHOLDER = bytes.fromhex(
        "89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c489"
        "0000000a49444154789c63000100000500010d0a2db40000000049454e44ae426082"
    )


def _client_ip(flow: http.HTTPFlow) -> Optional[str]:
    try:
        peer = flow.client_conn.peername
        if peer:
            return peer[0]
    except Exception:
        return None
    return None


def _host(flow: http.HTTPFlow) -> str:
    # Prefer SNI (authoritative for the TLS leaf we minted), then Host header.
    sni = getattr(flow.client_conn, "sni", None) or ""
    if sni:
        return sni.lower().rstrip(".")
    return (flow.request.pretty_host or "").lower().rstrip(".")


def _is_classifiable(content_type: str) -> bool:
    """Images and video bytes only; playlists (m3u8), JSON and text pass."""
    ct = (content_type or "").split(";")[0].strip().lower()
    if ct.startswith("image/") or ct.startswith("video/"):
        return True
    return ct in {"application/octet-stream", "binary/octet-stream", ""}


def _should_classify(host: str, path: str, content_type: str) -> bool:
    """Apply the X asset allowlist while retaining the Instagram fallback."""
    if host in {"pbs.twimg.com", "video.twimg.com"}:
        return should_classify_media(host, path, content_type)
    return _is_classifiable(content_type)


def _block(flow: http.HTTPFlow, content_type: str) -> None:
    ct = (content_type or "").lower()
    if ct.startswith("image/"):
        # Keep image requests successful with a stable intrinsic size so X
        # renders a quiet placeholder tile instead of a broken-image icon.
        flow.response = http.Response.make(
            200, _BLOCKED_PLACEHOLDER,
            {"Content-Type": "image/png", "Cache-Control": "no-store",
             "X-Still-Media": "blocked"},
        )
    else:
        # Video (whole file, HLS segment, or byte range): refuse outright so
        # no explicit frames are ever delivered.
        flow.response = http.Response.make(
            403, b"", {"Cache-Control": "no-store", "X-Still-Media": "blocked"}
        )


_INIT_CACHE_MAX = 512
_INIT_DISK_MAX_BYTES = 1024 * 1024  # fMP4 headers are a few KB; never store media
_INIT_DISK_TTL_SEC = 7 * 24 * 3600


class StillMediaCheckpoint:
    def __init__(self) -> None:
        # TLS connection id -> request count (stage 1 pinning signal).
        self._requests_by_conn: dict[str, int] = {}
        # fMP4 init segments: (media key, resolution) -> bytes, and the most
        # recent init per media key as a fallback. Bounded LRU in memory,
        # mirrored to CACHE_DIR/inits so a restart does not lose them (a
        # fragment without its init cannot be decoded and is passed through).
        self._inits: OrderedDict[tuple[str, str], bytes] = OrderedDict()
        self._latest_init: OrderedDict[str, bytes] = OrderedDict()
        # Progressive MP4 headers (ftyp+moov, no media) by exact path, so a
        # later byte range of the same file can be decoded.
        self._headers: OrderedDict[str, bytes] = OrderedDict()
        # A video segment needs corroboration before it can stop playback.
        # Thumbnail evidence remains immediate. Entries hold cache keys and
        # scores only, never media bytes or URLs.
        self._video_evidence = VideoEvidence(_VIDEO_CONFIRMATIONS, _VIDEO_EVIDENCE_TTL_SEC, _INIT_CACHE_MAX)
        self._thumbnail_evidence: OrderedDict[str, tuple[Optional[float], Optional[bool]]] = OrderedDict()

    def load(self, loader):  # noqa: ANN001
        os.makedirs(CACHE_DIR, exist_ok=True)
        self._backend_health: dict[str, dict] = {}
        self._admin = []
        log.info(
            f"Still media checkpoint {VERSION} loaded classify={CLASSIFY} "
            f"policy={POLICY.source} devices={len(POLICY.devices)} "
            f"platforms={sorted(POLICY.platforms)} backends={list(POLICY.backend_order)}"
        )
        if CONFIG_ERROR:
            log.error(f"config error: {CONFIG_ERROR}")
        if os.environ.get("CANARY_POSITIVE_SHA256") and not _INTEGRATION_TEST:
            log.warning("CANARY_POSITIVE_SHA256 is set without STILL_INTEGRATION_TEST=1; ignored, "
                        "the canary uses the committed fixture reference")

    def running(self) -> None:
        # Health probes for every backend, and the read-only admin listeners.
        if CLASSIFY and POLICY.backends:
            threading.Thread(target=self._probe_loop, name="still-probe", daemon=True).start()
        if CLASSIFY:
            # Even with no backends at start: a reload may add them, and until then each run
            # reports unavailable rather than leaving the canary pending forever.
            threading.Thread(target=self._canary_loop, name="still-canary", daemon=True).start()
        host = _listen_host()
        port = POLICY.admin_port
        if host and host not in {"127.0.0.1", "0.0.0.0"}:
            srv = serve_admin(host, port, POLICY.admin_ips, self.health, self.metrics_text, self.all_signals)
            if srv:
                self._admin.append(srv)
        srv = serve_admin("127.0.0.1", port, {"127.0.0.1"}, self.health, self.metrics_text, self.all_signals)
        if srv:
            self._admin.append(srv)

    def done(self) -> None:
        ATTRIBUTION.flush(force=True)
        for pool in (_IMAGE_POOL, _VIDEO_POOL):
            pool.shutdown(wait=False, cancel_futures=True)
        for srv in getattr(self, "_admin", []):
            srv.shutdown()

    def _probe_loop(self) -> None:
        while True:
            for b in POLICY.backends.values():
                self._backend_health[b.name] = backends.probe(b)
            time.sleep(_PROBE_EVERY_SEC)

    def _canary_loop(self) -> None:
        while True:
            self.run_canary()
            time.sleep(_CANARY_EVERY_SEC)

    def run_canary(self) -> None:
        """One canary pass for every enabled device. Never raises."""
        try:
            positive, problem = canary_mod.load_positive(CANARY_DIR, _CANARY_POSITIVE_SHA256)
            results = canary_mod.run(
                list(POLICY.devices.values()), POLICY.backend_chain,
                lambda chain, body, ct: backends.classify(chain, body, ct, "", extra_headers={"X-Canary": "1"}),
                positive=positive, positive_problem=problem or canary_mod.FIXTURE_MISSING,
                clean=_CLEAN_FIXTURE,
                confirmations=_VIDEO_CONFIRMATIONS, strong_thumbnail=_strong_thumbnail,
            )
        except Exception as e:  # noqa: BLE001 - diagnostics must never take the proxy down
            log.warning(f"canary failed: {type(e).__name__}")
            return
        previous = getattr(self, "_canary", {})
        for dev_id, r in results.items():
            if previous.get(dev_id, {}).get("status") != r["status"]:
                log.info(f"canary device={dev_id} status={r['status']}")
        self._canary = results

    # --- proof signals (diagnostics only; see signals.py) -----------------------

    def signals_for(self, dev: policy_mod.DevicePolicy, nonce: str = "") -> dict:
        platforms = list(dev.platforms)
        now = int(time.time())
        ref = signals_mod.device_ref(dev.id)
        return {
            "v": signals_mod.SCHEMA,
            "now": now,
            "device_ref": ref,
            "coverage": METRICS.device_coverage(dev.id, platforms),
            "traffic": ATTRIBUTION.for_device(dev.id, platforms),
            "canary": canary_mod.for_probe(
                getattr(self, "_canary", {}).get(dev.id), classify_on=CLASSIFY, nonce=nonce,
                device_ref=ref, now=now, max_age_sec=_CANARY_MAX_AGE_SEC,
                has_backends=bool(POLICY.backends)),
        }

    def all_signals(self) -> dict:
        """Admin /signals: every device's probe signals (no nonce, so no binding)."""
        return {"devices": {d.id: self.signals_for(d) for d in POLICY.devices.values()}}

    @staticmethod
    def _attribute(flow: http.HTTPFlow) -> None:
        """Record that a request from this User-Agent class was served."""
        device = flow.metadata.get("still_device")
        if not device or flow.response is None or flow.response.status_code >= 500:
            return
        ATTRIBUTION.success(device, flow.metadata["still_platform"], flow.metadata.get("still_ua_class", "other"))

    # --- admin ---------------------------------------------------------------

    def health(self) -> dict:
        ca = ca_info(CA_CERT)
        coverage = METRICS.coverage(list(POLICY.platforms))
        backend_health = dict(getattr(self, "_backend_health", {}))
        problems: list[str] = []
        if CONFIG_ERROR:
            problems.append("config")
        if "error" in ca:
            problems.append("ca_unreadable")
        elif ca.get("days_remaining", 1) < 0:
            problems.append("ca_expired")
        else:
            missing = POLICY.ca_permits(ca.get("permitted", []))
            if missing:
                problems.append("ca_does_not_cover:" + ",".join(missing))
        if CLASSIFY and backend_health and not any(h.get("ok") for h in backend_health.values()):
            problems.append("no_backend")
        return {
            "ok": not problems,
            "problems": problems,
            "version": VERSION,
            "appliance": POLICY.appliance_name,
            "mode": POLICY.mode,
            "classify": CLASSIFY,
            "config": {"source": POLICY.source, "loaded_at": CONFIG_LOADED_AT, "error": CONFIG_ERROR},
            "ca": ca,
            "devices": {"total": len(POLICY.devices), "enabled": sum(d.enabled for d in POLICY.devices.values())},
            "backends": {n: backend_health.get(n, {"ok": None}) for n in POLICY.backend_order},
            "coverage": coverage,
        }

    def metrics_text(self) -> str:
        ca = ca_info(CA_CERT)
        extra = {}
        if "days_remaining" in ca:
            extra["still_ca_days_remaining"] = ("Days until the CA certificate expires.", [({}, ca["days_remaining"])])
        bh = getattr(self, "_backend_health", {})
        if bh:
            extra["still_backend_up"] = (
                "1 if the backend's /healthz answered ok at the last probe.",
                [({"backend": n}, 1 if h.get("ok") else 0) for n, h in sorted(bh.items())],
            )
        return METRICS.prometheus(list(POLICY.platforms), VERSION, extra)

    # --- connections -----------------------------------------------------------

    def client_connected(self, client):  # noqa: ANN001
        maybe_reload()
        ip = client.peername[0] if client.peername else ""
        dev = POLICY.device_for_ip(ip)
        if dev is None or not dev.enabled:
            METRICS.client_refused()
            log.info(f"reject client {ip} ({'paused' if dev else 'not a configured device'})")
            client.error = "still-media: client not allowlisted"

    # Pinning signal: with TLS 1.3 the server side completes before the client
    # checks the cert, so a refusing client shows up as a TLS connection that
    # closes without ever sending a request. Fed to the coverage tripwire.
    def tls_established_client(self, data) -> None:  # noqa: ANN001
        self._requests_by_conn[data.context.client.id] = 0

    def tls_failed_client(self, data) -> None:  # noqa: ANN001
        c = data.context.client
        ip = c.peername[0] if c.peername else "?"
        dev = POLICY.device_for_ip(ip)
        platform = POLICY.platform_for_host(c.sni or "")
        METRICS.tls(dev.id if dev else "unknown", platform, ok=False)
        if dev and platform:
            ATTRIBUTION.refusal(dev.id, platform)
        log.warning(f"TLS refused by {ip} sni={c.sni}: {data.conn.error}")

    def client_disconnected(self, client) -> None:  # noqa: ANN001
        count = self._requests_by_conn.pop(client.id, None)
        if count is None:
            return
        ip = client.peername[0] if client.peername else "?"
        dev = POLICY.device_for_ip(ip)
        platform = POLICY.platform_for_host(client.sni or "")
        METRICS.tls(dev.id if dev else "unknown", platform, ok=count > 0)
        if count == 0:
            if dev and platform:
                ATTRIBUTION.refusal(dev.id, platform)
            log.warning(
                f"TLS refused? {ip} sni={client.sni} closed with no request "
                "(client likely rejected our certificate or pins)"
            )
        else:
            log.info(f"TLS ok {ip} sni={client.sni} requests={count}")

    # --- media-key flags (sticky "this video/thumbnail scored high") ---

    def _report_block(self, dev: policy_mod.DevicePolicy, platform: str, host: str,
                      mkey: Optional[str], url: str, why: str) -> None:
        """The only log line that can identify media. Per-device level."""
        if dev.reporting == "none":
            return
        msg = f"blocked {why} device={dev.id} platform={platform} host={host}"
        # Never a URL, for any platform: a link to blocked media is a record of what was viewed,
        # and Instagram includes DM photos. `urls` is still accepted in configs but logs the same
        # hashed ref as `keys`. Link a block to a request by its ref.
        if dev.reporting in ("keys", "urls"):
            msg += f" ref={_media_ref(mkey, url)}"
        log.info(msg)

    @staticmethod
    def _init_path(name: str) -> str:
        # Hashed names: the on-disk cache never reveals which media was viewed.
        return os.path.join(CACHE_DIR, "inits", hashlib.sha256(name.encode()).hexdigest() + ".bin")

    def _remember_init(self, mkey: str, res: str, body: bytes) -> None:
        self._inits[(mkey, res)] = body
        self._inits.move_to_end((mkey, res))
        self._latest_init[mkey] = body
        self._latest_init.move_to_end(mkey)
        while len(self._inits) > _INIT_CACHE_MAX:
            self._inits.popitem(last=False)
        while len(self._latest_init) > _INIT_CACHE_MAX:
            self._latest_init.popitem(last=False)
        if len(body) > _INIT_DISK_MAX_BYTES:
            return
        try:
            os.makedirs(os.path.join(CACHE_DIR, "inits"), exist_ok=True)
            for name in (f"{mkey}|{res}", mkey):
                path = self._init_path(name)
                tmp = path + ".tmp"
                with open(tmp, "wb") as f:
                    f.write(body)
                os.replace(tmp, path)
        except OSError as e:
            log.warning(f"init cache write failed: {e}")

    def _remember_header(self, path: str, header: bytes) -> None:
        self._headers[path] = header
        self._headers.move_to_end(path)
        while len(self._headers) > _INIT_CACHE_MAX:
            self._headers.popitem(last=False)
        try:
            os.makedirs(os.path.join(CACHE_DIR, "inits"), exist_ok=True)
            dest = self._init_path("hdr|" + path)
            with open(dest + ".tmp", "wb") as f:
                f.write(header)
            os.replace(dest + ".tmp", dest)
        except OSError as e:
            log.warning(f"header cache write failed: {e}")

    def _header_for(self, path: str) -> Optional[bytes]:
        hdr = self._headers.get(path)
        if hdr is None:
            hdr = self._init_from_disk("hdr|" + path)
            if hdr is not None and len(hdr) <= HEADER_MAX_BYTES:
                self._headers[path] = hdr
        return hdr

    def _init_from_disk(self, name: str) -> Optional[bytes]:
        path = self._init_path(name)
        try:
            if time.time() - os.path.getmtime(path) > _INIT_DISK_TTL_SEC:
                return None
            with open(path, "rb") as f:
                return f.read()
        except OSError:
            return None

    def _init_for(self, mkey: str, res: str) -> tuple[Optional[bytes], str]:
        """Return (init bytes, how) where how is exact / fallback / disk / disk-fallback / none."""
        init = self._inits.get((mkey, res))
        if init:
            return init, "exact"
        init = self._latest_init.get(mkey)
        if init:
            return init, "fallback"
        init = self._init_from_disk(f"{mkey}|{res}")
        how = "disk"
        if not init:
            init = self._init_from_disk(mkey)
            how = "disk-fallback"
        if init:
            # Warm the in-memory LRU (without rewriting the file).
            self._inits[(mkey, res)] = init
            self._latest_init.setdefault(mkey, init)
            return init, how
        return None, "none"

    def _video_confirmed(self, mkey: Optional[str], key: str, score: Optional[float],
                         explicit: Optional[bool], dev: policy_mod.DevicePolicy,
                         thumbnail_hit: bool = False) -> bool:
        """True once enough distinct positive segments (plus a positive thumbnail, which
        counts as one) are in hand for this video (verdicts.VideoEvidence)."""
        return self._video_evidence.confirmed(mkey, key, score, explicit, dev.decide, thumbnail_hit)

    def _classifier_up(self, chain: list) -> bool:
        """A backend in this chain answered its last health probe. Skips are taken only then,
        so an outage still reaches the fail mode exactly as before."""
        health = getattr(self, "_backend_health", {})
        return any(health.get(b.name, {}).get("ok") is True for b in chain)

    def _undecodable(self, flow: http.HTTPFlow, dev: policy_mod.DevicePolicy, platform: str, host: str,
                     mkey: Optional[str], path: str, body: bytes, content_type: str, block_type: str,
                     *, reason: str, kind: str, init_note: str) -> None:
        """Known-undecodable media, decided without a classifier call. Same outcome as the
        classifier's undecodable answer: audio passes; anything else follows the device's
        `undecodable` mode (pass by default, block when strict)."""
        block = dev.undecodable == "block" and reason != "audio"
        METRICS.classifier_skipped(reason)
        METRICS.request(platform, "undecodable_blocked" if block else "undecodable")
        log.info(
            f"{host} undecodable ({'blocked' if block else 'passed'}) reason={reason} local "
            f"kind={kind} init={init_note} res={resolution(path) or '-'} "
            f"status={flow.response.status_code} bytes={len(body)} ct={content_type} shape={path_shape(path)}"
        )
        if block:
            _block(flow, block_type)
            self._report_block(dev, platform, host, mkey, flow.request.pretty_url, "undecodable")

    # --- hooks ---

    def request(self, flow: http.HTTPFlow) -> None:
        cid = flow.client_conn.id
        if cid in self._requests_by_conn:
            self._requests_by_conn[cid] += 1
        dev = POLICY.device_for_ip(_client_ip(flow) or "")
        if dev is None or not dev.enabled:
            flow.response = http.Response.make(403, b"forbidden\n", {"Content-Type": "text/plain"})
            return

        host = _host(flow)
        platform = POLICY.platform_for_host(host)
        if platform is None:
            log.info(f"reject host {host!r}")
            flow.response = http.Response.make(421, b"misdirected\n", {"Content-Type": "text/plain"})
            return
        # DNS sends every configured platform here (Tailscale split DNS is
        # tailnet-wide), so a platform this device does not filter is passed
        # through unclassified rather than broken.
        filtered = platform in dev.platforms
        flow.metadata["still_filtered"] = filtered

        if probe_mod.is_probe(flow.request.path):
            # Readiness probe from the OpenBrick app: answered here, never
            # forwarded upstream (see probe.py).
            status, body = probe_mod.answer(
                flow.request.path,
                version=VERSION,
                classify=CLASSIFY,
                filtered=filtered,
                classifier_ok=probe_mod.classifier_status(
                    CLASSIFY, dict(getattr(self, "_backend_health", {}))),
                config_ok=CONFIG_ERROR is None,
                signals=self.signals_for(dev, probe_mod.nonce_from(flow.request.path) or ""),
            )
            flow.response = http.Response.make(
                status, body,
                {"Content-Type": probe_mod.CONTENT_TYPE, "Cache-Control": "no-store",
                 "X-Still-Media": "probe"},
            )
            METRICS.request(platform, "probe")
            return
        # Attribution (signals.py): the class word only, never the string.
        flow.metadata["still_device"] = dev.id
        flow.metadata["still_platform"] = platform
        flow.metadata["still_ua_class"] = signals_mod.ua_class(flow.request.headers.get("User-Agent"))

        if CLASSIFY and filtered:
            path = flow.request.path.split("?", 1)[0]
            mkey = media_key(path)
            flag = VERDICTS.flag(mkey) if mkey and not is_audio_path(path) else None
            # Only a thumbnail can preblock video bytes. Segment flags remain
            # useful for their thumbnail, but each segment is checked again.
            x_video = host == "video.twimg.com"
            thumb = self._thumbnail_evidence.get(mkey) if mkey and x_video else None
            preblock = (_strong_thumbnail(dev, *thumb) if thumb is not None else
                        flag is not None and not x_video and dev.decide(flag.score, flag.explicit))
            if preblock:
                is_img = host == "pbs.twimg.com" or re.search(r"\.(jpe?g|png|webp|gif|heic)$", path) is not None
                _block(flow, "image/jpeg" if is_img else "video/mp4")
                METRICS.request(platform, "blocked_flagged")
                self._report_block(dev, platform, host, mkey, flow.request.pretty_url, "flagged")
                return
            if host in {"pbs.twimg.com", "video.twimg.com"} and is_x_static_asset(path):
                # Known non-post assets need no classifier, even if the CDN
                # describes them as images.
                flow.metadata["still_x_candidate"] = False

        # Route upstream to the real media host (DNS here points at us).
        flow.request.scheme = "https"
        flow.request.host = host
        flow.request.port = 443  # setting .host also updates Host / :authority

    def responseheaders(self, flow: http.HTTPFlow) -> None:
        if flow.response is None:
            return
        # Never invite the client onto HTTP/3 (UDP 443), which bypasses us.
        flow.response.headers.pop("Alt-Svc", None)
        # Host and status only: paths would record what was viewed.
        log.info(f"{_host(flow)} {flow.response.status_code}")
        if not CLASSIFY:
            # Stage 1: stream bodies straight through (no buffering of videos).
            flow.response.stream = True
        elif (not flow.metadata.get("still_filtered") or
              flow.metadata.get("still_x_candidate") is False or
              is_audio_path(flow.request.path.split("?", 1)[0]) or
              not _should_classify(_host(flow), flow.request.path,
                                   flow.response.headers.get("Content-Type", ""))):
            # Stream resources that cannot need a verdict; classify candidates
            # only after their complete body is available.
            flow.response.stream = True

    async def response(self, flow: http.HTTPFlow) -> None:
        self._attribute(flow)
        if not CLASSIFY:
            return
        if flow.response is None or flow.response.status_code not in (200, 206):
            return
        if flow.response.headers.get("X-Still-Media") in {"blocked", "probe"}:
            return  # our own pre-block or readiness answer from request()
        dev = POLICY.device_for_ip(_client_ip(flow) or "")
        host = _host(flow)
        if dev is None or not flow.metadata.get("still_filtered") or not POLICY.host_allowed(host, dev):
            return
        platform = POLICY.platform_for_host(host) or "unknown"

        path = flow.request.path.split("?", 1)[0]
        content_type = flow.response.headers.get("Content-Type", "")
        if not _should_classify(host, path, content_type):
            METRICS.request(platform, "passed")
            flow.response.stream = True
            return  # playlists, JSON, text and non-content X assets
        is_video = host == "video.twimg.com" or content_type.startswith("video/")
        if is_video and is_audio_path(path):
            METRICS.request(platform, "passed")
            return  # audio tracks carry no frames
        block_type = "image/png" if host == "pbs.twimg.com" else content_type

        body = flow.response.content or b""
        if not body:
            return
        mkey = media_key(path)
        send, send_ct = body, content_type
        if host == "video.twimg.com" and not mkey:
            log.info(f"video without media key: shape={path_shape(path)}")

        chain = POLICY.backend_chain(dev)
        kind, had_init, init_how = "-", False, "-"
        extra: dict[str, str] = {}
        if is_video:
            kind = mp4_kind(body)
            if kind == "full":
                # First range (or whole file) of a progressive MP4: keep its
                # header for the file's later ranges.
                hdr = mp4_header(body)
                if hdr and len(hdr) < len(body):
                    self._remember_header(path, hdr)
            elif kind == "other":
                start, total = byte_range(flow.request.path.partition("?")[2],
                                          flow.response.headers.get("Content-Range", ""))
                hdr = self._header_for(path) if start else None
                # Only when nothing could decode it: no file header, and no fMP4 init
                # either for this media key (then the classifier still gets a try).
                # And only while the classifier is up: in an outage this falls through to
                # the call, which fails and applies the device's fail mode as before.
                if (start and hdr is None and not looks_like_ts(body) and self._classifier_up(chain)
                        and (not mkey or self._init_for(mkey, resolution(path))[0] is None)):
                    # A later byte range whose file header this checkpoint never saw:
                    # raw media with no moov cannot be decoded (classifier-contract.md),
                    # so the classifier would only answer "undecodable" after an ffprobe
                    # attempt. Apply this device's undecodable rule here instead.
                    self._undecodable(flow, dev, platform, host, mkey, path, body, content_type,
                                      block_type, reason="no-header", kind=kind, init_note="False/-")
                    return
                if start and hdr is None:
                    extra = {"X-Range-Start": str(start)}  # a later range with no header: undecodable
                if hdr and start >= len(hdr):
                    send = hdr + body
                    send_ct = "video/mp4"
                    had_init, init_how = True, "header"
                    extra = {"X-Header-Length": str(len(hdr)), "X-Range-Start": str(start)}
                    if total:
                        extra["X-Total-Length"] = str(total)
            if kind == "init":
                # Header only (no frames): keep it to decode later fragments.
                if mkey:
                    self._remember_init(mkey, resolution(path), body)
                METRICS.request(platform, "passed")
                return
            if kind == "segment":
                init, init_how = self._init_for(mkey, resolution(path)) if mkey else (None, "nokey")
                if is_audio_only_init(init) and self._classifier_up(chain):
                    # Audio track (its init has a sound handler and no video): no frames
                    # to check. Passed, as the classifier's reason=audio answer is.
                    self._undecodable(flow, dev, platform, host, mkey, path, body, content_type,
                                      block_type, reason="audio", kind=kind, init_note=f"True/{init_how}")
                    return
                if init:
                    send = init + body
                    had_init = True
                send_ct = "video/mp4"

        url = flow.request.pretty_url
        context = repr((send_ct.lower(), tuple((b.name, b.url) for b in chain), sorted(extra.items())))
        key = cache_key(url, send, content_only=not is_video, context=context)
        cached = VERDICTS.get(key)
        METRICS.cache(cached is not None)
        if cached is not None:
            if cached.score is None and cached.explicit is None:
                # Cached "could not decode": this device's own rule applies.
                if dev.undecodable == "block":
                    METRICS.request(platform, "undecodable_blocked")
                    _block(flow, block_type)
                    self._report_block(dev, platform, host, mkey, url, "undecodable")
                else:
                    METRICS.request(platform, "undecodable")
                return
            score, explicit, fresh = cached.score, cached.explicit, False
        else:
            # Off the event loop so a slow classifier never stalls other flows,
            # and videos in their own capped pool so they never delay images.
            verdict = await asyncio.get_running_loop().run_in_executor(
                _VIDEO_POOL if is_video else _IMAGE_POOL,
                functools.partial(_classify_job, time.monotonic(), chain, send, send_ct, url,
                                  observe=METRICS.backend, extra_headers=extra),
            )
            if verdict is _QUEUE_EXPIRED:
                METRICS.classifier_skipped("queue-expired")
                log.warning(f"classifier queue wait over {CLASSIFY_QUEUE_MAX_SEC:.0f}s for {dev.id} {host}")
                verdict = None
            if verdict is None:
                # Every backend unavailable. Not cached: an outage must not
                # pin a verdict for the TTL.
                if dev.fail_open:
                    METRICS.request(platform, "failed_open")
                    log.warning(f"classifier unavailable; fail-open for {dev.id} {host}")
                    return
                METRICS.request(platform, "failed_closed")
                log.warning(f"classifier unavailable; fail-closed block for {dev.id} {host}")
                _block(flow, block_type)
                return
            if verdict.undecodable:
                audio = verdict.reason == "audio"
                block = dev.undecodable == "block" and not audio
                METRICS.request(platform, "undecodable_blocked" if block else "undecodable")
                log.info(
                    f"{host} undecodable ({'blocked' if block else 'passed'}) reason={verdict.reason or '-'} "
                    f"kind={kind} init={had_init}/{init_how} "
                    f"res={resolution(path) or '-'} status={flow.response.status_code} "
                    f"bytes={len(body)} ct={content_type} shape={path_shape(path)}"
                )
                # Identical bytes give the same answer, so they are not
                # re-posted within the TTL. Audio is cached as clean; other
                # undecodable bodies as "no verdict" (score and explicit both
                # None) so each device applies its own `undecodable` mode.
                VERDICTS.put(key, None, False if audio else None)
                if block:
                    _block(flow, block_type)
                    self._report_block(dev, platform, host, mkey, url, "undecodable")
                return
            VERDICTS.put(key, verdict.score, verdict.explicit)
            score, explicit, fresh = verdict.score, verdict.explicit, True

        if host == "pbs.twimg.com" and not is_video and content_type.startswith("image/"):
            _offer_capture(body, content_type, score, explicit, dev.id,
                           "thumbnail" if is_video_thumbnail(path) else "post", "x", _client_ip(flow))
        elif platform == "instagram" and not is_video and content_type.lower().startswith("image/"):
            # Approved: Instagram still images only. An allowlist of post-image classes (never
            # profile pictures, reel covers or Facebook/Messenger assets), and the bytes must
            # really be a still JPEG/PNG/WebP as well as labelled image/* (no GIF, no animated
            # WebP/PNG, nothing from video, nothing labelled as something else).
            ig_ok = (XCAPTURE_INSTAGRAM and instagram_capture_allowed(host, path)
                     and still_image_signature(body) is not None)
            METRICS.ig_image_class(instagram_asset_class(path), bool(ig_ok))
            if ig_ok:
                _offer_capture(body, still_image_signature(body), score, explicit, dev.id, "post", "instagram",
                               _client_ip(flow))
        if dev.decide(score, explicit):
            if mkey and host == "pbs.twimg.com" and is_video_thumbnail(path):
                self._thumbnail_evidence[mkey] = (score, explicit)
                self._thumbnail_evidence.move_to_end(mkey)
                while len(self._thumbnail_evidence) > _INIT_CACHE_MAX:
                    self._thumbnail_evidence.popitem(last=False)
            if mkey and host == "video.twimg.com" and is_video_path(path):
                evidence_scope = hashlib.sha256((mkey + repr(tuple((b.name, b.url) for b in chain))).encode()).hexdigest()
                # X requests the same HLS time window at several resolutions.
                # Count that window once; otherwise two quality variants of a
                # single segment can falsely satisfy the confirmation gate.
                segment_id = video_segment_window(path) or hashlib.sha256(send).hexdigest()
                thumb = self._thumbnail_evidence.get(mkey)
                thumbnail_hit = thumb is not None and dev.decide(*thumb)
                if not self._video_confirmed(evidence_scope, segment_id, score, explicit, dev, thumbnail_hit):
                    METRICS.request(platform, "allowed")
                    flow.response.headers["X-Still-Media"] = "allow"
                    return
            if mkey and fresh:
                VERDICTS.raise_flag(mkey, score, explicit)
            _block(flow, block_type)
            METRICS.request(platform, "blocked")
            self._report_block(dev, platform, host, mkey, url, "explicit")
        else:
            METRICS.request(platform, "allowed")
            flow.response.headers["X-Still-Media"] = "allow"


addons = [StillMediaCheckpoint()]
