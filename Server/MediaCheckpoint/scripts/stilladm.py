#!/usr/bin/env python3
"""
stilladm: appliance administration. Python 3.9+, stdlib only, runs on the box.

    stilladm.py init --name NAME [--mode tailnet|lan] [--listen-ip IP]
    stilladm.py device add ID --ip IP [--ip IP] [--group G] [--platforms x,instagram]
                               [--threshold T] [--reporting R] [--fail-mode M] [--backend B]
                               [--undecodable pass|block]
    stilladm.py device set ID key=value [key=value ...]
    stilladm.py device pause|resume|rm ID
    stilladm.py device list
    stilladm.py admin-ip add|rm IP
    stilladm.py render [--ip IP]
    stilladm.py profile
    stilladm.py sheet ID [--out FILE]
    stilladm.py status [--url URL]

Every edit is validated with the same code the checkpoint uses
(checkpoint/policy.py) before it is written, and written atomically. The
checkpoint picks edits up within seconds; DNS reloads on its own.

This tool never reads, prints or copies the CA private key. It only runs
generate-ca.sh (which creates the key on this box) and reads the public
certificate.
"""

from __future__ import annotations

import argparse
import copy
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "checkpoint"))

import policy  # noqa: E402

STATE = Path(os.environ.get("STILL_STATE", ROOT / "state"))
CONFIG = STATE / "config" / "appliance.json"
CA_CRT = STATE / "ca" / "ca.crt"
EXAMPLE = ROOT / "config" / "appliance.example.json"

PLATFORM_LABELS = {
    "x": "X (images and video)",
    "instagram": "Instagram (Facebook, Messenger and Threads media share these servers)",
}
REPORTING_WORDS = {
    "none": "nothing about blocked items is logged",
    "counts": "the box counts blocked items per app; no links or ids",
    "keys": "the box logs a scrambled id per blocked item (no link)",
    "urls": "same as keys: a scrambled id per blocked item (links are never logged)",
}


class Fail(SystemExit):
    def __init__(self, msg: str) -> None:
        super().__init__(f"stilladm: {msg}")


# --- config io ---------------------------------------------------------------

def load_cfg() -> dict:
    if not CONFIG.exists():
        raise Fail(f"no {CONFIG}; run `stilladm.py init` first")
    return json.loads(CONFIG.read_text(encoding="utf-8"))


def save_cfg(cfg: dict) -> policy.Policy:
    """Validate, then write atomically. Invalid config is never written."""
    try:
        pol = policy.from_dict(cfg, source=str(CONFIG))
    except policy.PolicyError as e:
        raise Fail(f"not saved: {e}") from None
    CONFIG.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=CONFIG.parent, prefix=".appliance-")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2)
        f.write("\n")
    os.chmod(tmp, 0o644)
    os.replace(tmp, CONFIG)
    return pol


def find_device(cfg: dict, dev_id: str) -> dict:
    for d in cfg.get("devices", []):
        if d["id"] == dev_id:
            return d
    raise Fail(f"unknown device {dev_id!r}")


# --- artefacts ---------------------------------------------------------------

def node_ip(cfg: dict, override: str | None = None) -> str:
    if override:
        return override
    if cfg["appliance"].get("mode") == "lan":
        ip = cfg["appliance"].get("listen_ip", "")
        if not ip:
            raise Fail("lan mode needs appliance.listen_ip (init --listen-ip)")
        return ip
    p = STATE / "node-ipv4"
    if p.exists() and p.read_text().strip():
        return p.read_text().strip()
    raise Fail("tailnet IP unknown until the node is approved; run scripts/up.sh or pass --ip")


def corefile(pol: policy.Policy, ip: str) -> str:
    rx = pol.dns_match_regex()
    if pol.mode == "lan":
        rest = f"    forward . {' '.join(pol.upstream_dns)}\n"
        rest_note = f"# Every other name is forwarded to {', '.join(pol.upstream_dns)}."
    else:
        rest = "    template ANY ANY {\n        rcode NXDOMAIN\n    }\n"
        rest_note = "# Every other name -> NXDOMAIN (split DNS sends only these zones here)."
    return f"""# Rendered by scripts/stilladm.py render from state/config/appliance.json.
# Do not edit by hand. Intercepted names:
#   A           -> {ip}
#   other types -> NOERROR, no records (no AAAA, so clients use IPv4)
{rest_note}

.:53 {{
    bind {ip}
    template IN A {{
        match "{rx}"
        answer "{{{{ .Name }}}} 60 IN A {ip}"
        fallthrough
    }}
    template ANY ANY {{
        match "{rx}"
        rcode NOERROR
        fallthrough
    }}
{rest}    reload 10s
    errors
    log . "{{remote}} {{type}} {{name}} {{rcode}}"
}}
"""


def ca_cnf(pol: policy.Policy) -> str:
    base = (ROOT / "ca" / "openssl-ca.cnf").read_text(encoding="utf-8")
    names = ", ".join(PLATFORM_LABELS.get(p, p).split(" (")[0] for p in pol.platforms)
    base = re.sub(r"^CN *=.*$", f"CN = Still Media Checkpoint CA ({names} media only)", base, flags=re.M)
    base = re.sub(r"^nameConstraints *=.*$", f"nameConstraints = {pol.name_constraints()}", base, flags=re.M)
    return "# Rendered by stilladm.py from state/config/appliance.json.\n" + base


def ca_permitted() -> list[str] | None:
    if not CA_CRT.exists():
        return None
    out = subprocess.run(["openssl", "x509", "-in", str(CA_CRT), "-noout", "-ext", "nameConstraints"],
                         capture_output=True, text=True, check=False).stdout
    return [ln.strip()[4:] for ln in out.splitlines() if ln.strip().startswith("DNS:")]


def fingerprint() -> str:
    out = subprocess.run(["openssl", "x509", "-in", str(CA_CRT), "-noout", "-fingerprint", "-sha256"],
                         capture_output=True, text=True, check=True).stdout
    return out.strip().split("=", 1)[1]


def render(cfg: dict, ip: str | None = None) -> list[str]:
    pol = policy.from_dict(cfg, source=str(CONFIG))
    notes = []
    (STATE / "config").mkdir(parents=True, exist_ok=True)
    (STATE / "config" / "openssl-ca.cnf").write_text(ca_cnf(pol), encoding="utf-8")
    try:
        addr = node_ip(cfg, ip)
    except Fail as e:
        notes.append(f"DNS not rendered: {e}")
    else:
        (STATE / "dns").mkdir(parents=True, exist_ok=True)
        (STATE / "dns" / "Corefile").write_text(corefile(pol, addr), encoding="utf-8")
        notes.append(f"wrote state/dns/Corefile ({pol.mode}, {addr})")
    permitted = ca_permitted()
    if permitted is not None:
        missing = pol.ca_permits(permitted)
        if missing:
            notes.append("WARNING: the installed CA cannot sign for " + ", ".join(missing)
                         + "; media there will fail until scripts/rotate-ca.sh and new profiles")
    return notes


def split_dns_domains(pol: policy.Policy) -> list[str]:
    return pol.all_hosts() + pol.all_zones()


def write_profile(cfg: dict) -> tuple[Path, str]:
    if not CA_CRT.exists():
        raise Fail("no CA yet; run `stilladm.py init`")
    pol = policy.from_dict(cfg)
    der = subprocess.run(["openssl", "x509", "-in", str(CA_CRT), "-outform", "DER"],
                         capture_output=True, check=True).stdout
    fp = fingerprint()
    names = ", ".join(pol.all_zones() + pol.all_hosts())
    ident = "app.still.checkpoint." + re.sub(r"[^a-z0-9-]", "-", pol.appliance_name.lower())
    profile = {
        "PayloadType": "Configuration",
        "PayloadVersion": 1,
        "PayloadIdentifier": ident,
        "PayloadUUID": str(uuid.uuid4()),
        "PayloadDisplayName": f"Still media checkpoint ({pol.appliance_name})",
        "PayloadDescription": (
            f"Trusts a certificate authority that can only vouch for these media servers: {names}. "
            f"SHA-256 {fp}. After installing: Settings > General > About > Certificate Trust Settings > "
            "enable full trust."
        ),
        "PayloadRemovalDisallowed": False,
        "PayloadContent": [{
            "PayloadType": "com.apple.security.root",
            "PayloadVersion": 1,
            "PayloadIdentifier": ident + ".ca",
            "PayloadUUID": str(uuid.uuid4()),
            "PayloadDisplayName": "Still Media Checkpoint CA",
            "PayloadCertificateFileName": "StillMediaCheckpointCA.cer",
            "PayloadContent": der,
        }],
    }
    out = STATE / "profiles" / f"{re.sub(r'[^A-Za-z0-9_-]', '-', pol.appliance_name)}.mobileconfig"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(plistlib.dumps(profile))
    os.chmod(out, 0o644)
    return out, fp


def sheet(cfg: dict, dev_id: str) -> str:
    pol = policy.from_dict(cfg)
    d = pol.devices.get(dev_id)
    if d is None:
        raise Fail(f"unknown device {dev_id!r}")
    try:
        fp = fingerprint()
    except (subprocess.CalledProcessError, FileNotFoundError):
        fp = "(no CA yet: run stilladm.py init)"
    try:
        ip = node_ip(cfg)
    except Fail:
        ip = "<appliance IP, shown after approval>"
    prof = f"state/profiles/{re.sub(r'[^A-Za-z0-9_-]', '-', pol.appliance_name)}.mobileconfig"
    covered = "\n".join(f"  - {PLATFORM_LABELS.get(p, p)}" for p in d.platforms) or "  - nothing (all pass through)"
    passed = [p for p in pol.platforms if p not in d.platforms]
    lines = [
        f"Still onboarding sheet: {d.id}",
        "=" * (26 + len(d.id)),
        "",
        f"Appliance: {pol.appliance_name} ({pol.mode} mode)",
        f"This device's addresses: {', '.join(d.ips)}",
        "",
        "Filtered on this device:",
        covered,
    ]
    if passed:
        lines.append(f"Passed through without checking: {', '.join(passed)}")
    lines += [
        f"Strictness: {d.threshold:.2f} (lower blocks more; 0.50 is the default)",
        f"If the checker is down: {'media is BLOCKED (fail closed)' if d.fail_mode == 'closed' else 'media is SHOWN unchecked (fail open)'}",
        f"Media that cannot be checked: {'BLOCKED' if d.undecodable == 'block' else 'shown'}",
        f"Reporting: {REPORTING_WORDS[d.reporting]}",
        "",
        "Step 1. Install the certificate profile",
        f"  File: {prof}",
        "  iPhone/iPad: AirDrop or email the file to the device, then Settings >",
        "  General > VPN & Device Management > install it. Then Settings > General >",
        "  About > Certificate Trust Settings > turn on full trust for",
        "  \"Still Media Checkpoint CA\".",
        "  Mac: open the file, approve it in System Settings > Privacy & Security >",
        "  Profiles.",
        "  Check before trusting: the profile's SHA-256 fingerprint must be",
        f"    {fp}",
        "  If it differs, stop: the file is not the one this box made.",
        "",
        "Step 2. Point the media servers at the box",
    ]
    if pol.mode == "tailnet":
        lines += [
            "  In the Tailscale admin console > DNS > Nameservers > Add nameserver >",
            f"  Custom: {ip}, tick \"Restrict to domain\", once for each of:",
            *[f"    {z}" for z in split_dns_domains(pol)],
            "  Keep Tailscale switched on on the device; filtering works on any network",
            "  while it is on.",
            "  Note: split DNS applies to every device on the tailnet. Every device that",
            "  uses these apps must be added to this box, or its media will not load.",
        ]
    else:
        lines += [
            f"  On the home router, set the DNS server handed out by DHCP to {ip}",
            f"  (or on this device only: Wi-Fi > (i) > Configure DNS > Manual > {ip}).",
            "  Filtering then works on home Wi-Fi only. Away from home it needs",
            "  Tailscale; on mobile data without it there is no filtering.",
        ]
    lines += [
        "",
        "Step 3. Check it works",
        "  Open the app and scroll; images should load as normal.",
        "  On the box: `scripts/stilladm.py status` should show coverage ok for the",
        "  apps above. If images stop loading entirely, see Troubleshooting.",
        "",
        "What this does not do",
        "  - It does not read messages, captions, comments or anything but media.",
        "  - It does not cover other apps, browsers, or Android.",
        "  - The checker misses some images and wrongly blocks some; it is a filter,",
        "    not a guarantee.",
        "  - If X or Instagram change how their apps load media, coverage can stop",
        "    until an update ships; `status` shows this as \"degraded\".",
        "",
        "Troubleshooting",
        "  Images do not load at all: the certificate is not fully trusted (Step 1),",
        "  or this device's address is not the one listed above.",
    ]
    return "\n".join(lines) + "\n"


# --- commands ----------------------------------------------------------------

def cmd_init(a) -> int:
    if CONFIG.exists() and not a.force:
        raise Fail(f"{CONFIG} exists (use --force to reset appliance settings; devices are kept)")
    cfg = json.loads(EXAMPLE.read_text(encoding="utf-8"))
    if CONFIG.exists():
        old = load_cfg()
        cfg["devices"] = old.get("devices", [])
        cfg["admin"] = old.get("admin", cfg["admin"])
    else:
        cfg["devices"] = []
        cfg["admin"]["ips"] = []
    cfg["appliance"].update(name=a.name, mode=a.mode)
    if a.listen_ip:
        cfg["appliance"]["listen_ip"] = a.listen_ip
    if a.mode == "lan" and not a.listen_ip:
        raise Fail("lan mode needs --listen-ip (the box's fixed LAN address)")
    save_cfg(cfg)
    for n in render(cfg):
        print(n)
    print(f"wrote {CONFIG}")
    if not CA_CRT.exists():
        env = dict(os.environ, CA_CNF=str(STATE / "config" / "openssl-ca.cnf"), CA_DIR=str(STATE / "ca"))
        subprocess.run([str(ROOT / "scripts" / "generate-ca.sh")], env=env, check=True)
    out, fp = write_profile(cfg)
    print(f"profile {out}\nfingerprint {fp}")
    return 0


def _coerce(key: str, value: str):
    if key == "ips":
        return [v for v in value.split(",") if v]
    if key == "platforms":
        return [v for v in value.split(",") if v]
    if key == "threshold":
        return float(value)
    if key == "enabled":
        return value.lower() in {"1", "true", "yes", "on"}
    if value.lower() in {"null", "none", ""} and key in {"backend", "group"}:
        return None
    return value


SETTABLE = {"ips", "platforms", "threshold", "fail_mode", "reporting", "backend", "group", "enabled",
            "undecodable"}


def cmd_device(a) -> int:
    cfg = load_cfg()
    if a.action == "list":
        pol = policy.from_dict(cfg)
        for d in pol.devices.values():
            state = "on " if d.enabled else "off"
            print(f"{state} {d.id:<20} {','.join(d.ips):<32} {','.join(d.platforms):<16} "
                  f"t={d.threshold:.2f} {d.fail_mode:<6} {d.reporting:<6} {d.backend or '-'}")
        return 0
    if a.action == "add":
        if any(d["id"] == a.id for d in cfg.get("devices", [])):
            raise Fail(f"device {a.id!r} exists")
        d = {"id": a.id, "ips": a.ip}
        for key, val in (("group", a.group), ("threshold", a.threshold), ("reporting", a.reporting),
                         ("fail_mode", a.fail_mode), ("backend", a.backend), ("undecodable", a.undecodable)):
            if val is not None:
                d[key] = val
        if a.platforms:
            d["platforms"] = [p for p in a.platforms.split(",") if p]
        cfg.setdefault("devices", []).append(d)
        save_cfg(cfg)
        for n in render(cfg):
            print(n, file=sys.stderr)
        print(sheet(cfg, a.id))
        return 0
    d = find_device(cfg, a.id)
    if a.action == "rm":
        cfg["devices"].remove(d)
    elif a.action == "pause":
        d["enabled"] = False
    elif a.action == "resume":
        d["enabled"] = True
    elif a.action == "set":
        for kv in a.pairs:
            if "=" not in kv:
                raise Fail(f"expected key=value, got {kv!r}")
            k, v = kv.split("=", 1)
            if k not in SETTABLE:
                raise Fail(f"cannot set {k!r}; one of {sorted(SETTABLE)}")
            try:
                d[k] = _coerce(k, v)
            except ValueError:
                raise Fail(f"bad value for {k}: {v!r}") from None
    save_cfg(cfg)
    print(f"{a.action} {a.id}: saved; the checkpoint applies it within a few seconds")
    return 0


def cmd_admin_ip(a) -> int:
    cfg = load_cfg()
    ips = cfg.setdefault("admin", {}).setdefault("ips", [])
    if a.action == "add" and a.ip not in ips:
        ips.append(a.ip)
    elif a.action == "rm" and a.ip in ips:
        ips.remove(a.ip)
    save_cfg(cfg)
    print("admin ips: " + (", ".join(ips) or "(none; status works on the box only)"))
    print("restart the checkpoint for the admin listener to pick this up")
    return 0


def cmd_render(a) -> int:
    for n in render(load_cfg(), a.ip):
        print(n)
    return 0


def cmd_profile(a) -> int:
    out, fp = write_profile(load_cfg())
    print(f"profile {out}\nfingerprint {fp}")
    return 0


def cmd_sheet(a) -> int:
    text = sheet(load_cfg(), a.id)
    if a.out:
        Path(a.out).write_text(text, encoding="utf-8")
        print(f"wrote {a.out}")
    else:
        print(text, end="")
    return 0


def fetch_health(url: str | None) -> dict:
    if url:
        try:
            with urllib.request.urlopen(url, timeout=5) as r:
                return json.loads(r.read().decode())
        except urllib.error.HTTPError as e:  # 503 still carries the JSON
            return json.loads(e.read().decode())
    out = subprocess.run(
        ["docker", "compose", "exec", "-T", "checkpoint", "curl", "-sS", "--max-time", "5",
         f"http://127.0.0.1:{load_cfg().get('admin', {}).get('listen_port', 9090)}/healthz"],
        cwd=ROOT, capture_output=True, text=True, check=False,
    )
    if out.returncode != 0 or not out.stdout.strip():
        raise Fail("checkpoint not answering (is it running? scripts/up.sh)")
    return json.loads(out.stdout)


def cmd_status(a) -> int:
    h = fetch_health(a.url)
    if a.json:
        print(json.dumps(h, indent=2))
        return 0 if h.get("ok") else 1
    print(f"{'OK' if h.get('ok') else 'PROBLEM'}  {h.get('appliance')} {h.get('version')} ({h.get('mode')})")
    for p in h.get("problems", []):
        print(f"  problem: {p}")
    ca = h.get("ca", {})
    print(f"  CA: {ca.get('days_remaining', '?')} days left, sha256 {ca.get('sha256', '?')}")
    dv = h.get("devices", {})
    print(f"  devices: {dv.get('enabled', 0)} on of {dv.get('total', 0)}")
    for name, b in h.get("backends", {}).items():
        print(f"  checker {name}: {'up' if b.get('ok') else 'down' if b.get('ok') is False else 'unknown'}"
              f" {b.get('device', '')} {b.get('runtime', '')}".rstrip())
    for plat, c in h.get("coverage", {}).items():
        print(f"  coverage {plat}: {c['state']} ({c['ok']} ok / {c['refused']} refused, last {c['window_sec'] // 60} min)")
    return 0 if h.get("ok") else 1


def main(argv=None) -> int:
    p = argparse.ArgumentParser(prog="stilladm.py", description=__doc__.split("\n\n")[0])
    s = p.add_subparsers(dest="cmd", required=True)

    i = s.add_parser("init", help="create appliance config, CA and profile")
    i.add_argument("--name", required=True)
    i.add_argument("--mode", choices=["tailnet", "lan"], default="tailnet")
    i.add_argument("--listen-ip")
    i.add_argument("--force", action="store_true")
    i.set_defaults(fn=cmd_init)

    d = s.add_parser("device", help="add, change, pause or remove devices")
    ds = d.add_subparsers(dest="action", required=True)
    add = ds.add_parser("add")
    add.add_argument("id")
    add.add_argument("--ip", action="append", required=True)
    add.add_argument("--group")
    add.add_argument("--platforms")
    add.add_argument("--threshold", type=float)
    add.add_argument("--reporting", choices=policy.REPORTING_LEVELS)
    add.add_argument("--fail-mode", choices=policy.FAIL_MODES)
    add.add_argument("--backend")
    add.add_argument("--undecodable", choices=policy.UNDECODABLE_MODES)
    st = ds.add_parser("set")
    st.add_argument("id")
    st.add_argument("pairs", nargs="+", metavar="key=value")
    for name in ("rm", "pause", "resume"):
        ds.add_parser(name).add_argument("id")
    ds.add_parser("list")
    d.set_defaults(fn=cmd_device)

    ad = s.add_parser("admin-ip", help="addresses allowed to read /healthz and /metrics")
    ad.add_argument("action", choices=["add", "rm"])
    ad.add_argument("ip")
    ad.set_defaults(fn=cmd_admin_ip)

    r = s.add_parser("render", help="rewrite DNS config and the CA template from the config")
    r.add_argument("--ip")
    r.set_defaults(fn=cmd_render)

    s.add_parser("profile", help="write the device profile (public CA cert only)").set_defaults(fn=cmd_profile)

    sh = s.add_parser("sheet", help="print the onboarding steps for a device")
    sh.add_argument("id")
    sh.add_argument("--out")
    sh.set_defaults(fn=cmd_sheet)

    stt = s.add_parser("status", help="health summary")
    stt.add_argument("--url", help="read /healthz from this URL instead of inside the container")
    stt.add_argument("--json", action="store_true")
    stt.set_defaults(fn=cmd_status)

    a = p.parse_args(argv)
    return a.fn(a)


if __name__ == "__main__":
    raise SystemExit(main())
