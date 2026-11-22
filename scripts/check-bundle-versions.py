#!/usr/bin/env python3
"""Check that a built app and every extension inside it carry the same version and build.

Run on the Mac after a build or archive:
  python3 scripts/check-bundle-versions.py path/to/App.app [--version 0.2.0] [--build 20261117.53999]
  python3 scripts/check-bundle-versions.py --self-test
App Store Connect rejects an upload whose app extensions differ from the app in CFBundleShortVersionString
or CFBundleVersion. Reads the bundle only.
"""
from pathlib import Path
import argparse
import plistlib
import re
import sys
import tempfile

NUMERIC = re.compile(r'^\d+(\.\d+){0,2}$')  # Apple: one to three period-separated integers


def nested(app):
    """The app, then every app extension and system extension inside it."""
    found = [app]
    for pattern in ('PlugIns/*.appex', 'Extensions/*.appex', 'Contents/PlugIns/*.appex',
                    'Contents/Extensions/*.appex', 'Contents/Library/SystemExtensions/*.systemextension'):
        found += sorted(app.glob(pattern))
    return found


def info(bundle):
    for candidate in (bundle / 'Info.plist', bundle / 'Contents/Info.plist'):
        if candidate.is_file():
            return plistlib.loads(candidate.read_bytes())
    return None


def check(app, version=None, build=None):
    errors, rows = [], []
    for bundle in nested(app):
        data = info(bundle)
        if data is None:
            errors.append(f'{bundle.name}: no Info.plist')
            continue
        short, number = data.get('CFBundleShortVersionString'), data.get('CFBundleVersion')
        rows.append((bundle.name, short, number))
        for key, value in (('CFBundleShortVersionString', short), ('CFBundleVersion', number)):
            if not isinstance(value, str) or not NUMERIC.match(value):
                errors.append(f'{bundle.name}: {key} {value!r} is not one to three period-separated integers')
    if rows:
        app_short, app_build = rows[0][1], rows[0][2]
        for name, short, number in rows[1:]:
            if (short, number) != (app_short, app_build):
                errors.append(f'{name}: {short} ({number}) differs from the app, {app_short} ({app_build})')
        if version and app_short != version:
            errors.append(f'{rows[0][0]}: version {app_short}, expected {version}')
        if build and app_build != build:
            errors.append(f'{rows[0][0]}: build {app_build}, expected {build}')
    return errors, rows


def self_test():
    with tempfile.TemporaryDirectory() as temp:
        app = Path(temp).resolve() / 'A.app'
        def bundle(path, short, number):
            path.mkdir(parents=True, exist_ok=True)
            (path / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleShortVersionString': short, 'CFBundleVersion': number}))
        bundle(app, '0.2.0', '20261117.53999')
        bundle(app / 'PlugIns/M.appex', '0.2.0', '20261117.53999')
        bundle(app / 'Extensions/U.appex', '0.2.0', '20261117.53999')
        assert check(app, '0.2.0', '20261117.53999')[0] == [], check(app)[0]
        bundle(app / 'Extensions/U.appex', '0.2.0', '1')
        assert any('U.appex: 0.2.0 (1) differs' in e for e in check(app)[0]), 'missed a build mismatch'
        bundle(app / 'Extensions/U.appex', '0.2.0', '20261117.53999')
        bundle(app / 'PlugIns/M.appex', '1.0.0', '20261117.53999')
        assert any('M.appex: 1.0.0' in e for e in check(app)[0]), 'missed a version mismatch'
        bundle(app / 'PlugIns/M.appex', '0.2.0', '20261117.53999')
        assert any('expected 9' in e for e in check(app, build='9')[0]), 'missed the expected build'
        bundle(app, '0.2.0', '$(CURRENT_PROJECT_VERSION)')
        assert any('not one to three' in e for e in check(app)[0]), 'missed an unexpanded variable'
    print('Bundle version self-test passed (matching, build mismatch, version mismatch, expected build, unexpanded variable).')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('app', type=Path, nargs='?')
    parser.add_argument('--version')
    parser.add_argument('--build')
    parser.add_argument('--self-test', action='store_true')
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    if not args.app:
        parser.error('give the path to a built .app, or --self-test')
    errors, rows = check(args.app.resolve(), args.version, args.build)
    for name, short, number in rows:
        print(f'{name}: {short} ({number})')
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        return 1
    print('The app and every extension inside it carry the same version and build.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
