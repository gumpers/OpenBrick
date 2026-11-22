"""
Appliance policy: which devices are served, which platforms each sees,
and how strictly. Pure Python (no mitmproxy import) so it is unit-testable.

One file, `state/config/appliance.json`, drives the DNS pattern, the CA name
constraints and the addon's host allowlist (see docs/architecture.md §3).
With no file present, `from_env` builds an equivalent policy from the
prototype's environment variables so the existing deployment keeps working.
"""

from __future__ import annotations

import json
import os
import re
from dataclasses import dataclass, field
from typing import Optional

REPORTING_LEVELS = ("none", "counts", "keys", "urls")
FAIL_MODES = ("closed", "open")
UNDECODABLE_MODES = ("pass", "block")

# X: exact hosts only. abs.twimg.com and friends (app JS/CSS) are never
# intercepted, matching the prototype.
_DEFAULT_PLATFORMS = {
    "x": {"hosts": ["pbs.twimg.com", "video.twimg.com"]},
    "instagram": {"zones": ["cdninstagram.com", "fbcdn.net"]},
}
_DEFAULTS = {
    "platforms": ["x", "instagram"],
    "threshold": 0.5,
    "fail_mode": "closed",
    "reporting": "counts",
    "backend": None,
    "enabled": True,
    "undecodable": "pass",
}

_ZONE_RE = re.compile(r"^(?=.{1,253}$)([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$")


class PolicyError(ValueError):
    pass


@dataclass(frozen=True)
class Platform:
    name: str
    hosts: tuple[str, ...] = ()   # exact hostnames
    zones: tuple[str, ...] = ()   # any name under these zones

    def matches(self, host: str) -> bool:
        host = host.lower().rstrip(".")
        if host in self.hosts:
            return True
        return any(host == z or host.endswith("." + z) for z in self.zones)


@dataclass(frozen=True)
class Backend:
    name: str
    url: str
    timeout_sec: float = 20.0


@dataclass(frozen=True)
class DevicePolicy:
    id: str
    ips: tuple[str, ...]
    platforms: tuple[str, ...]
    threshold: float
    fail_mode: str
    reporting: str
    backend: Optional[str]
    enabled: bool = True
    group: Optional[str] = None
    # Media no backend could decode (not audio): "pass" (default, as before)
    # or "block" (strict: whatever cannot be checked is not shown).
    undecodable: str = "pass"

    @property
    def fail_open(self) -> bool:
        return self.fail_mode == "open"

    def decide(self, score: Optional[float], explicit: Optional[bool]) -> bool:
        """Apply this device's threshold to a cached or fresh verdict."""
        if score is not None:
            return score >= self.threshold
        return bool(explicit)


@dataclass
class Policy:
    appliance_name: str
    mode: str
    platforms: dict[str, Platform]
    backends: dict[str, Backend]
    backend_order: tuple[str, ...]
    devices: dict[str, DevicePolicy]
    admin_ips: frozenset[str]
    admin_port: int
    upstream_dns: tuple[str, ...] = ()
    source: str = "env"
    _by_ip: dict[str, DevicePolicy] = field(default_factory=dict, repr=False)

    def __post_init__(self) -> None:
        self._by_ip = {}
        for dev in self.devices.values():
            for ip in dev.ips:
                if ip in self._by_ip:
                    raise PolicyError(f"ip {ip} assigned to both {self._by_ip[ip].id} and {dev.id}")
                self._by_ip[ip] = dev

    # --- lookups -----------------------------------------------------------

    def device_for_ip(self, ip: str) -> Optional[DevicePolicy]:
        return self._by_ip.get(ip)

    def platform_for_host(self, host: str) -> Optional[str]:
        for name, p in self.platforms.items():
            if p.matches(host):
                return name
        return None

    def host_allowed(self, host: str, device: Optional[DevicePolicy] = None) -> bool:
        """Host is intercepted at all (no device), or filtered for this device."""
        plat = self.platform_for_host(host)
        if plat is None:
            return False
        return device is None or plat in device.platforms

    def all_zones(self) -> list[str]:
        out: list[str] = []
        for p in self.platforms.values():
            for z in p.zones:
                if z not in out:
                    out.append(z)
        return out

    def all_hosts(self) -> list[str]:
        out: list[str] = []
        for p in self.platforms.values():
            for h in p.hosts:
                if h not in out:
                    out.append(h)
        return out

    def backend_chain(self, device: Optional[DevicePolicy]) -> list[Backend]:
        """Preferred backend first, then the configured order, no repeats."""
        names: list[str] = []
        if device and device.backend:
            names.append(device.backend)
        for n in self.backend_order:
            if n not in names:
                names.append(n)
        return [self.backends[n] for n in names if n in self.backends]

    # --- renderers (shared by DNS, CA and env) ------------------------------

    def dns_match_regex(self) -> str:
        """CoreDNS template `match` regex for exactly the intercepted names."""
        parts = [re.escape(h) for h in self.all_hosts()]
        zones = [re.escape(z) for z in self.all_zones()]
        if zones:
            parts.append(r"([a-z0-9-]+\.)+(" + "|".join(zones) + ")")
        return r"^(" + "|".join(parts) + r")\.$"

    def name_constraints(self) -> str:
        """openssl `nameConstraints` value: critical, permitted names only.

        Zones are permitted as subtrees. Exact hosts not already under a zone
        are permitted as themselves, so an X-only appliance's CA cannot sign
        for abs.twimg.com or api.x.com.
        """
        items: list[str] = []
        zones = self.all_zones()
        for z in zones:
            items.append(f"permitted;DNS:{z}")
            items.append(f"permitted;DNS:.{z}")
        for h in self.all_hosts():
            if not any(h == z or h.endswith("." + z) for z in zones):
                items.append(f"permitted;DNS:{h}")
        return "critical," + ",".join(items)

    def ca_permits(self, permitted: list[str]) -> list[str]:
        """Intercepted names a CA with these permitted DNS subtrees cannot cover."""
        perm = [p.lower().lstrip(".") for p in permitted]

        def ok(name: str) -> bool:
            return any(name == p or name.endswith("." + p) for p in perm)

        return [n for n in self.all_hosts() + self.all_zones() if not ok(n)]

    def allowed_hosts_env(self) -> str:
        return ",".join(self.all_hosts() + ["." + z for z in self.all_zones()])


# --- loading ----------------------------------------------------------------

def _validate_zone(z: str) -> str:
    z = z.strip().lower().rstrip(".")
    if not _ZONE_RE.match(z):
        raise PolicyError(f"invalid zone {z!r}")
    return z


def _merge(*layers: dict) -> dict:
    out: dict = {}
    for layer in layers:
        for k, v in (layer or {}).items():
            if v is not None or k not in out:
                out[k] = v
    return out


def _device(raw: dict, defaults: dict, groups: dict, platform_names: set[str]) -> DevicePolicy:
    if "id" not in raw or not str(raw["id"]).strip():
        raise PolicyError("device without id")
    group = raw.get("group")
    if group is not None and group not in groups:
        raise PolicyError(f"device {raw['id']}: unknown group {group!r}")
    merged = _merge(_DEFAULTS, defaults, groups.get(group, {}), {k: v for k, v in raw.items() if k not in ("id", "ips", "group")})
    ips = tuple(str(ip).strip() for ip in raw.get("ips", []) if str(ip).strip())
    if not ips:
        raise PolicyError(f"device {raw['id']}: no ips")
    plats = tuple(merged["platforms"])
    unknown = set(plats) - platform_names
    if unknown:
        raise PolicyError(f"device {raw['id']}: unknown platforms {sorted(unknown)}")
    try:
        threshold = float(merged["threshold"])
    except (TypeError, ValueError):
        raise PolicyError(f"device {raw['id']}: bad threshold") from None
    if not 0.0 <= threshold <= 1.0:
        raise PolicyError(f"device {raw['id']}: threshold must be 0..1")
    if merged["fail_mode"] not in FAIL_MODES:
        raise PolicyError(f"device {raw['id']}: fail_mode must be one of {FAIL_MODES}")
    if merged["reporting"] not in REPORTING_LEVELS:
        raise PolicyError(f"device {raw['id']}: reporting must be one of {REPORTING_LEVELS}")
    if merged["undecodable"] not in UNDECODABLE_MODES:
        raise PolicyError(f"device {raw['id']}: undecodable must be one of {UNDECODABLE_MODES}")
    return DevicePolicy(
        id=str(raw["id"]), ips=ips, platforms=plats, threshold=threshold,
        fail_mode=merged["fail_mode"], reporting=merged["reporting"],
        backend=merged.get("backend"), enabled=bool(merged.get("enabled", True)), group=group,
        undecodable=merged["undecodable"],
    )


def from_dict(cfg: dict, source: str = "dict") -> Policy:
    if int(cfg.get("version", 1)) != 1:
        raise PolicyError(f"unsupported config version {cfg.get('version')}")
    app = cfg.get("appliance", {}) or {}
    platforms: dict[str, Platform] = {}
    for name, raw in (cfg.get("platforms") or _DEFAULT_PLATFORMS).items():
        hosts = tuple(_validate_zone(h) for h in raw.get("hosts", []))
        zones = tuple(_validate_zone(z) for z in raw.get("zones", []))
        if not hosts and not zones:
            raise PolicyError(f"platform {name}: needs hosts or zones")
        platforms[name] = Platform(name=name, hosts=hosts, zones=zones)
    cl = cfg.get("classifier", {}) or {}
    backends: dict[str, Backend] = {}
    for name, raw in (cl.get("backends") or {}).items():
        if not raw.get("url"):
            raise PolicyError(f"backend {name}: url required")
        backends[name] = Backend(name=name, url=str(raw["url"]), timeout_sec=float(raw.get("timeout_sec", 20)))
    order = tuple(cl.get("order") or list(backends))
    for n in order:
        if n not in backends:
            raise PolicyError(f"classifier.order names unknown backend {n!r}")
    defaults = cfg.get("defaults", {}) or {}
    groups = cfg.get("groups", {}) or {}
    devices: dict[str, DevicePolicy] = {}
    for raw in cfg.get("devices", []) or []:
        dev = _device(raw, defaults, groups, set(platforms))
        if dev.backend and dev.backend not in backends:
            raise PolicyError(f"device {dev.id}: unknown backend {dev.backend!r}")
        if dev.id in devices:
            raise PolicyError(f"duplicate device id {dev.id}")
        devices[dev.id] = dev
    admin = cfg.get("admin", {}) or {}
    mode = str(app.get("mode", "tailnet"))
    if mode not in ("tailnet", "lan"):
        raise PolicyError("appliance.mode must be tailnet or lan")
    upstream = tuple(str(u) for u in app.get("upstream_dns", ["1.1.1.1", "9.9.9.9"]))
    return Policy(
        appliance_name=str(app.get("name", "still")),
        mode=mode,
        platforms=platforms,
        backends=backends,
        backend_order=order,
        devices=devices,
        admin_ips=frozenset(str(ip) for ip in admin.get("ips", [])),
        admin_port=int(admin.get("listen_port", 9090)),
        upstream_dns=upstream,
        source=source,
    )


def load_file(path: str) -> Policy:
    with open(path, "r", encoding="utf-8") as f:
        text = f.read()
    if path.endswith((".yaml", ".yml")):
        try:
            import yaml  # type: ignore
        except ImportError as e:
            raise PolicyError("YAML config needs PyYAML; use JSON") from e
        cfg = yaml.safe_load(text)
    else:
        cfg = json.loads(text)
    return from_dict(cfg, source=path)


def from_env(env: Optional[dict] = None) -> Policy:
    """Prototype-compatible policy from ALLOWED_CLIENT_IPS etc."""
    env = os.environ if env is None else env
    hosts = [h.strip().lower() for h in env.get("ALLOWED_HOSTS", "pbs.twimg.com,video.twimg.com,.cdninstagram.com,.fbcdn.net").split(",") if h.strip()]
    exact = [h for h in hosts if not h.startswith(".")]
    zones = [h[1:] for h in hosts if h.startswith(".")]
    platforms: dict = {}
    x_hosts = [h for h in exact if h.endswith("twimg.com")]
    x_zones = [z for z in zones if z.endswith("twimg.com")]
    if x_hosts or x_zones:
        platforms["x"] = {"hosts": x_hosts, "zones": x_zones}
    other_hosts = [h for h in exact if h not in x_hosts]
    other_zones = [z for z in zones if z not in x_zones]
    if other_hosts or other_zones:
        platforms["instagram"] = {"hosts": other_hosts, "zones": other_zones}
    ips = [ip.strip() for ip in env.get("ALLOWED_CLIENT_IPS", "100.64.0.21,100.64.0.22").split(",") if ip.strip()]
    fail_open = env.get("FAIL_OPEN", "0").strip().lower() in {"1", "true", "yes"}
    url = env.get("CLASSIFIER_URL", "http://classifier:8090/v1/classify").rstrip("/")
    if url.endswith("/v1"):
        url += "/classify"
    elif "/v1/classify" not in url:
        url += "/v1/classify"
    cfg = {
        "version": 1,
        "appliance": {"name": env.get("APPLIANCE_NAME", "still-media"), "mode": "tailnet"},
        "platforms": platforms,
        "classifier": {"backends": {"vit": {"url": url, "timeout_sec": float(env.get("CLASSIFIER_TIMEOUT_SEC", "20"))}}, "order": ["vit"]},
        "defaults": {"fail_mode": "open" if fail_open else "closed", "reporting": env.get("REPORTING", "keys"),
                     "platforms": list(platforms), "undecodable": env.get("UNDECODABLE", "pass").strip().lower(),
                     "threshold": env.get("DEVICE_THRESHOLD", "0.5")},
        "devices": [{"id": f"device-{i + 1}", "ips": [ip]} for i, ip in enumerate(ips)],
        # Admin access defaults to every device, as in the prototype; ADMIN_CLIENT_IPS narrows it
        # (the feed scroller is a device but never an admin client).
        "admin": {"ips": [ip.strip() for ip in env.get("ADMIN_CLIENT_IPS", ",".join(ips)).split(",") if ip.strip()],
                  "listen_port": int(env.get("ADMIN_PORT", "9090"))},
    }
    return from_dict(cfg, source="env")


def load(path: Optional[str] = None, env: Optional[dict] = None) -> Policy:
    """Config file if it exists, else environment."""
    env = os.environ if env is None else env
    path = path or env.get("APPLIANCE_CONFIG", "/state/config/appliance.json")
    if path and os.path.exists(path):
        return load_file(path)
    return from_env(env)


def load_safely(path: Optional[str] = None, env: Optional[dict] = None) -> tuple[Policy, Optional[str]]:
    """Like `load`, but never raises and never widens scope.

    No config file: the prototype's environment policy, as before.
    Config file present but invalid: a policy that serves no device at all
    (every connection refused) plus the error, for /healthz. Falling back
    to the environment here would be wrong: its defaults name specific
    tailnet IPs, which on another household's tailnet are someone else.
    """
    env = os.environ if env is None else env
    path = path or env.get("APPLIANCE_CONFIG", "/state/config/appliance.json")
    if not (path and os.path.exists(path)):
        try:
            return from_env(env), None
        except (PolicyError, ValueError) as e:
            return _serve_nobody(str(e)), f"environment policy invalid: {e}"
    try:
        return load_file(path), None
    except (PolicyError, OSError, ValueError) as e:
        return _serve_nobody(path), f"{path}: {e}"


def _serve_nobody(source: str) -> Policy:
    return from_dict({"version": 1, "devices": [], "classifier": {"backends": {}, "order": []}},
                     source=f"refusing all ({source})")
