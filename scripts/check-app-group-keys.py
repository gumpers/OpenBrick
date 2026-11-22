#!/usr/bin/env python3
"""Every app or extension that shares state through the App Group must name it in its Info.plist.

The app and its extensions find the shared container from the `StillAppGroupIdentifier`
Info.plist key. Without it the app silently falls back to its own private folder: the lock-down
state it writes is then invisible to the DeviceActivity monitor, which can never re-assert the
lock-down. The phone host shipped without the key once. It also keeps the list of files shared
through that container, so a new one is registered in one place. Standard library only; reads files.
"""
import plistlib
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
REQUIRED = [
    "Native/Signing/PhoneHost-Info.plist",
    "Native/Signing/AppStore-Info.plist",
    "Native/Signing/MacHost-Info.plist",
    "Native/Adapters/ActivityMonitor/Info.plist",
    "Native/Adapters/ShieldConfiguration/Info.plist",
    "Native/Adapters/ShieldAction/Info.plist",
    "Native/Adapters/LockScreen/Info.plist",
]
# Screen Time extensions embedded in StillPhoneProtection: each is entitled to the same App Group and
# Family Controls as the DeviceActivity monitor.
SCREEN_TIME_EXTENSIONS = [
    "Native/Adapters/ActivityMonitor/StillActivityMonitor.entitlements",
    "Native/Adapters/ShieldConfiguration/StillShieldConfiguration.entitlements",
    "Native/Adapters/ShieldAction/StillShieldAction.entitlements",
]
# Keys the app and the shield extensions share in the App Group's UserDefaults. A new shared key is
# added here and to ShieldDefaultsKey together.
SHARED_DEFAULTS_KEYS = {"still.shield.reason", "still.shield.shownByDay"}
SHARED_DEFAULTS_SOURCE = "Sources/StillCore/MomentOfChoiceShield.swift"
failures = []
for rel in REQUIRED:
    data = plistlib.loads((root / rel).read_bytes())
    value = data.get("StillAppGroupIdentifier")
    ok = value == "$(STILL_APP_GROUP)"
    print(("ok    " if ok else "FAIL  ") + f"{rel} declares StillAppGroupIdentifier = $(STILL_APP_GROUP) (found {value!r})")
    if not ok:
        failures.append(rel)
for rel in SCREEN_TIME_EXTENSIONS:
    data = plistlib.loads((root / rel).read_bytes())
    ok = data.get("com.apple.security.application-groups") == ["$(STILL_APP_GROUP)"] and data.get("com.apple.developer.family-controls") is True
    print(("ok    " if ok else "FAIL  ") + f"{rel} has the App Group $(STILL_APP_GROUP) and Family Controls")
    if not ok:
        failures.append(rel)
source = (root / SHARED_DEFAULTS_SOURCE).read_text()
block = source[source.find("enum ShieldDefaultsKey"):]
block = block[:block.find("\n}")]
declared = set(re.findall(r'public static let \w+ = "([^"]+)"', block))
ok = declared == SHARED_DEFAULTS_KEYS
print(("ok    " if ok else "FAIL  ") + f"shared App Group defaults keys are the listed ones (declared {sorted(declared)})")
if not ok:
    failures.append(SHARED_DEFAULTS_SOURCE)
xcconfig = (root / "Native/Signing/Protection.xcconfig").read_text()
ok = any(line.split("=")[0].strip() == "STILL_APP_GROUP" for line in xcconfig.splitlines() if "=" in line)
print(("ok    " if ok else "FAIL  ") + "Protection.xcconfig defines STILL_APP_GROUP")
if not ok:
    failures.append("Protection.xcconfig")
# The lock screen widget (docs/LOCK-SCREEN.md) only reads the App Group: it has the App Group and no
# Family Controls, so it needs no Screen Time approval and can't change a shield.
rel = "Native/Adapters/LockScreen/StillLockScreen.entitlements"
data = plistlib.loads((root / rel).read_bytes())
ok = data == {"com.apple.security.application-groups": ["$(STILL_APP_GROUP)"]}
print(("ok    " if ok else "FAIL  ") + f"{rel} has the App Group $(STILL_APP_GROUP) and nothing else")
if not ok:
    failures.append(rel)
# The tighten-now control (docs/LOCK-SCREEN.md) reads and writes nothing: no capabilities at all, and
# no App Group key in its Info.plist.
for rel, ok, claim in [
        ("Native/Adapters/Controls/StillControls.entitlements",
         plistlib.loads((root / "Native/Adapters/Controls/StillControls.entitlements").read_bytes()) == {},
         "has no entitlements"),
        ("Native/Adapters/Controls/Info.plist",
         "StillAppGroupIdentifier" not in plistlib.loads((root / "Native/Adapters/Controls/Info.plist").read_bytes()),
         "names no App Group")]:
    print(("ok    " if ok else "FAIL  ") + f"{rel} {claim}")
    if not ok:
        failures.append(rel)

# Files kept in the App Group container, by the Swift constant that names each one. Every new
# shared file is registered here, so its name can't drift or clash; older ones (preferences.json,
# pack.json and the rest) are added as they're touched. The check fails if a registered constant
# goes missing or changes its name, or if two constants name the same file.
SHARED_FILES = {
    "lockdown.json": ("Sources/StillCore/Lockdown.swift", 'static let fileName = "lockdown.json"'),
    "protection-drops.json": ("Sources/StillCore/Lockdown.swift", 'static let fileName = "protection-drops.json"'),
    "dns-probe.json": ("Sources/StillCore/DNSProbe.swift", 'static let fileName = "dns-probe.json"'),
    "media-filter.json": ("Sources/StillApp/AppModel.swift", 'static let mediaFilterFile = "media-filter.json"'),
    # Display only: the protection check's "Desktop checkpoint ready" item. MediaAppGate never reads it.
    "checkpoint-probe.json": ("Sources/StillCore/CheckpointProbeRecord.swift", 'static let fileName = "checkpoint-probe.json"'),
    "tighten.json": ("Sources/StillCore/Tighten.swift", 'public static let fileName = "tighten.json"'),
    # F5 look-back: the app's ledger, and the monitor's media re-lock times (count only).
    "look-back.json": ("Sources/StillCore/LookBack.swift", 'public static let fileName = "look-back.json"'),
    "media-relocks.json": ("Sources/StillCore/MediaRelockLog.swift", 'public static let fileName = "media-relocks.json"'),
    # The key-opened window for deleting apps: the app opens it, the monitor closes it.
    "app-deletion-window.json": ("Sources/StillCore/AppDeletionWindow.swift", 'public static let fileName = "app-deletion-window.json"'),
    "loosen-cooldown.json": ("Sources/StillCore/AppDeletionWindow.swift", 'public static let fileName = "loosen-cooldown.json"'),
    "app-install-window.json": ("Sources/StillCore/AppDeletionWindow.swift", 'public static let fileName = "app-install-window.json"'),
    "screen-time-access.json": ("Sources/StillCore/Lockdown.swift", 'public static let fileName = "screen-time-access.json"'),
    # Desktop parity, Mac step 4: the Mac filter writes its heartbeat; the Mac app keeps the tamper record.
    "mac-filter-heartbeat.json": ("Sources/StillCore/DesktopHeartbeat.swift", 'public static let fileName = "mac-filter-heartbeat.json"'),
    "mac-filter-ledger.json": ("Sources/StillCore/DesktopHeartbeat.swift", 'public static let fileName = "mac-filter-ledger.json"'),
    "streaks.json": ("Sources/StillCore/Streaks.swift", 'public static let fileName = "streaks.json"'),
}
for name, (rel, declaration) in SHARED_FILES.items():
    text = (root / rel).read_text()
    ok = text.count(declaration) == 1
    print(("ok    " if ok else "FAIL  ") + f"App Group file {name} is declared once in {rel}")
    if not ok:
        failures.append(name)
# Named-file constants that predate the registry. Not all of them live in the App Group; they're
# listed so a new constant can't slip in unregistered. Move one up to SHARED_FILES when it's touched.
UNREGISTERED_OLDER = {"ca-storage.json", "app-status-events.json"}
import re
declared = []
for path in sorted((root / "Sources").rglob("*.swift")):
    for line in path.read_text().splitlines():
        if line.lstrip().startswith("//"):
            continue
        declared += re.findall(r'let (?:fileName|\w+File) = "([^"]+\.json)"', line)
duplicates = sorted({name for name in declared if declared.count(name) > 1})
ok = not duplicates
print(("ok    " if ok else "FAIL  ") + "no two constants name the same file" + (f" ({', '.join(duplicates)})" if duplicates else ""))
if not ok:
    failures.extend(duplicates)
unregistered = sorted(set(declared) - set(SHARED_FILES) - UNREGISTERED_OLDER)
ok = not unregistered
print(("ok    " if ok else "FAIL  ") + "every named JSON file constant is registered" + (f" ({', '.join(unregistered)})" if unregistered else ""))
if not ok:
    failures.extend(unregistered)
sys.exit(1 if failures else 0)
