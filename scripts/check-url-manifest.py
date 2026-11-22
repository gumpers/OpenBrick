#!/usr/bin/env python3
"""Fail when the checked-in URL-filter manifest is stale, unpaired or about to expire.

Run: python3 scripts/check-url-manifest.py [--min-days 14] [--dir Native/URLData]
     python3 scripts/check-url-manifest.py --self-test
The weekly .github/workflows/url-dataset.yml job rebuilds the manifest; this check makes a
missed rebuild fail CI well before the shipped dataset expires on users' phones.
"""
from datetime import datetime, timedelta, timezone
from hashlib import sha256
from pathlib import Path
import argparse
import json
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
REQUIRED = ['schemaVersion', 'appBundleIdentifier', 'pirUsecase', 'policyFingerprint', 'generatedAt',
            'expiresAt', 'binaryFilename', 'sha256', 'bitCount', 'pirServerURL', 'pirPrivacyPassIssuerURL']


def parse(value):
    return datetime.strptime(value, '%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=timezone.utc)


def check(directory, min_days, now):
    errors = []
    try:
        manifest = json.loads((directory / 'url-prefilter.json').read_text())
    except (OSError, ValueError) as error:
        return [f'cannot read url-prefilter.json: {error}']
    missing = [key for key in REQUIRED if key not in manifest]
    if missing:
        return ['manifest is missing ' + ', '.join(missing)]
    if manifest['binaryFilename'] != 'prefilter.bin':
        errors.append('binaryFilename must be prefilter.bin')
    try:
        binary = (directory / 'prefilter.bin').read_bytes()
    except OSError as error:
        return errors + [f'cannot read prefilter.bin: {error}']
    if sha256(binary).hexdigest() != manifest['sha256']:
        errors.append('prefilter.bin does not match the manifest sha256')
    if len(binary) != (manifest['bitCount'] + 7) // 8:
        errors.append('prefilter.bin size does not match bitCount')
    if manifest['pirUsecase'] != manifest['appBundleIdentifier'] + '.url.filtering':
        errors.append('pirUsecase does not match appBundleIdentifier')
    try:
        generated, expires = parse(manifest['generatedAt']), parse(manifest['expiresAt'])
    except ValueError as error:
        return errors + [f'unreadable date: {error}']
    if generated > now + timedelta(minutes=5):
        errors.append('generatedAt is in the future')
    left = expires - now
    if left < timedelta(days=min_days):
        errors.append(f'manifest expires {manifest["expiresAt"]}, {left.total_seconds() / 86400:.1f} days from now; '
                      f'at least {min_days} are required. Run the "URL dataset" workflow (or '
                      f'scripts/rebuild-url-dataset.sh) and merge its pull request.')
    return errors


def self_test():
    now = datetime(2026, 11, 17, tzinfo=timezone.utc)
    with tempfile.TemporaryDirectory() as temp:
        d = Path(temp)
        binary = bytes([1, 2, 3])
        (d / 'prefilter.bin').write_bytes(binary)

        def write(**changes):
            m = {'schemaVersion': 1, 'appBundleIdentifier': 'a.b', 'pirUsecase': 'a.b.url.filtering',
                 'policyFingerprint': 'f', 'generatedAt': '2026-11-16T00:00:00Z', 'expiresAt': '2027-01-01T00:00:00Z',
                 'binaryFilename': 'prefilter.bin', 'sha256': sha256(binary).hexdigest(), 'bitCount': 24,
                 'pirServerURL': 'https://pir.invalid', 'pirPrivacyPassIssuerURL': 'https://issuer.invalid'}
            m.update(changes)
            (d / 'url-prefilter.json').write_text(json.dumps(m))

        write()
        assert check(d, 14, now) == [], check(d, 14, now)
        write(expiresAt='2026-11-30T00:00:00Z')  # 13 days left
        assert any('at least 14' in e for e in check(d, 14, now))
        write(expiresAt='2026-12-01T00:00:01Z')  # just over 14 days
        assert check(d, 14, now) == []
        write(sha256='0' * 64)
        assert any('sha256' in e for e in check(d, 14, now))
        write(bitCount=32)
        assert any('bitCount' in e for e in check(d, 14, now))
        write(generatedAt='2026-11-18T00:00:00Z')
        assert any('future' in e for e in check(d, 14, now))
        write(pirPrivacyPassIssuerURL=None)
        m = json.loads((d / 'url-prefilter.json').read_text()); del m['pirPrivacyPassIssuerURL']
        (d / 'url-prefilter.json').write_text(json.dumps(m))
        assert any('missing' in e for e in check(d, 14, now))
    print('URL manifest check self-test passed (fresh, 13-day, boundary, hash, size, future, missing field).')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--dir', type=Path, default=ROOT / 'Native/URLData')
    parser.add_argument('--min-days', type=int, default=14)
    parser.add_argument('--self-test', action='store_true')
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    errors = check(args.dir, args.min_days, datetime.now(timezone.utc))
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        return 1
    print(f'URL-filter manifest is paired with its binary and has at least {args.min_days} days left.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
