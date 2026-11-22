#!/usr/bin/env python3
"""Check that every app Info.plist answers Apple's export compliance question with NO.

The maintainer decided on 17 November 2026 that the apps use only encryption
built into Apple's operating system, so ITSAppUsesNonExemptEncryption must be false. Without the key,
every App Store Connect upload asks the question again. Re-check the decision before the M2 media
filter ships (TLS termination).

  python3 scripts/check-export-compliance.py
"""
from pathlib import Path
import plistlib
import sys

ROOT = Path(__file__).resolve().parent.parent
PLISTS = [
    'Native/Signing/PhoneHost-Info.plist',  # StillPhoneProtection (OpenBrick on iPhone)
    'Native/Signing/AppStore-Info.plist',   # Crossed
]

failures = []
for rel in PLISTS:
    with open(ROOT / rel, 'rb') as f:
        info = plistlib.load(f)
    if info.get('ITSAppUsesNonExemptEncryption') is not False:
        failures.append(f'{rel}: ITSAppUsesNonExemptEncryption must be <false/> (A7)')
for line in failures:
    print(f'FAIL {line}')
if failures:
    sys.exit(1)
print(f'OK export compliance key is false in {len(PLISTS)} Info.plist files')
