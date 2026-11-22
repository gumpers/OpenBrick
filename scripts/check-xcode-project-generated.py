#!/usr/bin/env python3
"""Fail when the tracked Xcode project differs from what scripts/generate_xcode.py produces.

Run in a clean checkout (CI does): python3 scripts/check-xcode-project-generated.py
It regenerates Native/Still.xcodeproj in place with the default inputs, then compares it with Git.
A mismatch means someone edited the project by hand or changed the generator without regenerating.
Fix: python3 scripts/generate_xcode.py, review the diff, commit it.
"""
from pathlib import Path
import os
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
PROJECT = 'Native/Still.xcodeproj'
OVERRIDES = ['STILL_URL_DATA_PATH', 'STILL_STUDENT_MODEL_DIR', 'STILL_PHONE_INFO_PLIST']


def main():
    reasons = [f'{name} is set' for name in OVERRIDES if name in os.environ]
    if (ROOT / 'Native/Signing/LocalSigning.xcconfig').exists():
        reasons.append('Native/Signing/LocalSigning.xcconfig exists (it overrides the team and bundle ID)')
    if reasons:
        print('Not comparable with the tracked project: ' + '; '.join(reasons) + '. Run in a clean checkout.', file=sys.stderr)
        return 2
    if subprocess.run(['git', 'diff', '--quiet', '--', PROJECT], cwd=ROOT).returncode != 0:
        print(f'{PROJECT} has uncommitted changes; commit or discard them first.', file=sys.stderr)
        return 2
    # Remove every tracked file first, so a file the generator no longer writes shows up as deleted
    # instead of surviving unchanged. Git restores nothing here; a clean result means it was all rewritten.
    tracked = subprocess.run(['git', 'ls-files', '--', PROJECT], cwd=ROOT, capture_output=True, text=True, check=True).stdout.split()
    for name in tracked:
        (ROOT / name).unlink()
    subprocess.run([sys.executable, 'scripts/generate_xcode.py'], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    status = subprocess.run(['git', 'status', '--porcelain', '--untracked-files=all', '--', PROJECT],
                            cwd=ROOT, capture_output=True, text=True).stdout.splitlines()
    # Xcode's per-user state (xcuserdata) is not generated and not tracked; ignore it.
    status = [line for line in status if '/xcuserdata/' not in line]
    if status:
        print('\n'.join(status), file=sys.stderr)
        print('The tracked Xcode project differs from the generator output (M: changed, D: no longer generated, '
              '??: generated but not tracked). Run python3 scripts/generate_xcode.py, review and commit.', file=sys.stderr)
        return 1
    print('Tracked Xcode project equals the generator output.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
