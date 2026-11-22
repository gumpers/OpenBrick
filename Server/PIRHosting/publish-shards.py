#!/usr/bin/env python3
"""Turn the weekly URL dataset into published PIR shards, locally. Uploads nothing.

  publish-shards.py publish INPUT_DIR [--out Server/PIRHosting/build/dataset]
  publish-shards.py verify DIR
  publish-shards.py check-deploy DIR --domain D --service-config FILE --app-manifest FILE
  publish-shards.py --self-test

INPUT_DIR is what `stillctl dataset` writes (scripts/rebuild-url-dataset.sh leaves it in .build/url-dataset;
the URL dataset workflow uploads it as the `url-dataset` artifact): url-prefilter.json, input.txtpb and
url-config.json. `publish` processes the rows into shards with PIRProcessDatabase (the Dockerfile's
`tools` stage, run in Docker), checks that they pair with the Bloom manifest, and writes OUT with the
shards, the manifest, dataset.json and SHA256SUMS. OUT is then baked into the service image
(Server/PIRHosting/Dockerfile). The previous OUT, if any, is kept beside it as OUT.previous-<time>.
`check-deploy` (run by deploy.sh) checks that the dataset, the app's Bloom manifest and the service
config all belong to one deployment: same build, this domain, matching shard count. It prints no token.
"""
from datetime import datetime, timedelta, timezone
from hashlib import sha256
from pathlib import Path
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
TOOLS_IMAGE = 'openbrick-pir-tools:local'
# A deployed dataset stays in the image until the next deploy, so it must have this long left.
MIN_DAYS_LEFT = 7
MANIFEST_FIELDS = ['datasetRevision', 'policyFingerprint', 'sha256', 'entryCount', 'generatedAt', 'expiresAt',
                   'pirServerURL', 'pirPrivacyPassIssuerURL', 'appBundleIdentifier', 'pirUsecase']


def digest(path):
    h = sha256()
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest()


def count_rows(path):
    with open(path) as f:
        return sum(1 for line in f if line.lstrip().startswith('rows {'))


def verify(directory):
    """Problems with a published dataset directory, or [] when it's complete and unchanged."""
    d = Path(directory)
    problems = []
    try:
        meta = json.loads((d / 'dataset.json').read_text())
        manifest = json.loads((d / 'url-prefilter.json').read_text())
        sums = dict(reversed(line.split('  ', 1)) for line in (d / 'SHA256SUMS').read_text().splitlines() if line)
    except (OSError, ValueError) as error:
        return [f'unreadable: {error}']
    listed = set(sums)
    present = {p.name for p in d.iterdir() if p.is_file() and p.name != 'SHA256SUMS'}
    folders = sorted(p.name for p in d.iterdir() if not p.is_file())
    if folders:
        problems.append(f'unexpected folders {folders}: they would be copied into the image')
    if listed != present:
        problems.append(f'files differ from SHA256SUMS: missing {sorted(listed - present)}, unlisted {sorted(present - listed)}')
    for name, expected in sums.items():
        if (d / name).is_file() and digest(d / name) != expected:
            problems.append(f'{name} changed since publishing')
    shards = sorted(d.glob('url-*.bin'))
    if len(shards) != meta.get('shardCount') or not all(s.with_suffix('.params.txtpb').is_file() for s in shards):
        problems.append(f'expected {meta.get("shardCount")} shards with parameters, found {len(shards)}')
    pairs = {'sha256': 'bloomSha256', 'entryCount': 'entryCount', 'policyFingerprint': 'policyFingerprint',
             'datasetRevision': 'datasetRevision'}
    for in_manifest, in_meta in pairs.items():
        if manifest.get(in_manifest) != meta.get(in_meta):
            problems.append(f'dataset.json and url-prefilter.json disagree on {in_manifest}')
    expires = parse_time(meta.get('expiresAt'))
    if expires is None:
        problems.append('dataset.json has no readable expiresAt')
    elif expires <= now():
        problems.append(f'the dataset expired at {meta["expiresAt"]}')
    return problems


def now():
    return datetime.now(timezone.utc)


def parse_time(text):
    try:
        return datetime.fromisoformat(str(text).replace('Z', '+00:00'))
    except ValueError:
        return None


def check_deploy(directory, domain, service_config, app_manifest):
    """Problems that would make this dataset wrong for this deployment, or []. Reads the service config
    but never prints its tokens."""
    d = Path(directory)
    problems = verify(d)
    if problems:
        return problems
    meta = json.loads((d / 'dataset.json').read_text())
    expires = parse_time(meta.get('expiresAt'))
    if expires is not None and (expires - now()).days < MIN_DAYS_LEFT:
        problems.append(f'the dataset expires at {meta["expiresAt"]}, under {MIN_DAYS_LEFT} days away: it stays in the image until the next deploy')
    want = {'pirServerURL': f'https://pir.{domain}', 'pirPrivacyPassIssuerURL': f'https://issuer.{domain}'}
    for field, expected in want.items():
        if str(meta.get(field, '')).rstrip('/') != expected:
            problems.append(f'dataset {field} is {meta.get(field)!r}, expected {expected} (rebuild with the repository variables set)')
    try:
        shipped = json.loads(Path(app_manifest).read_text())
    except (OSError, ValueError) as error:
        problems.append(f'app manifest {app_manifest} unreadable: {error}')
    else:
        if shipped.get('sha256') != meta.get('bloomSha256'):
            problems.append(f'the app ships Bloom {str(shipped.get("sha256"))[:8]}, this dataset is {str(meta.get("bloomSha256"))[:8]}: '
                            'merge the same run\'s dataset PR, or publish the run the app ships')
    try:
        config = json.loads(Path(service_config).read_text())
    except (OSError, ValueError):
        return problems + ['service config unreadable']
    if not isinstance(config, dict) or not isinstance(config.get('usecases'), list):
        return problems + ['service config is not the expected object']
    if config.get('issuerRequestUri') != f'https://issuer.{domain}/issue':
        problems.append(f'service config issuerRequestUri is {config.get("issuerRequestUri")!r}, expected https://issuer.{domain}/issue')
    usecases = [u for u in config['usecases'] if isinstance(u, dict)]
    if [u.get('shardCount') for u in usecases] != [meta.get('shardCount')] or len(usecases) != len(config['usecases']):
        problems.append(f'service config shard counts {[u.get("shardCount") for u in usecases]}, dataset has {meta.get("shardCount")}')
    for u in usecases:
        if u.get('name') != meta.get('pirUsecase'):
            problems.append(f'service config use case {u.get("name")!r}, dataset is for {meta.get("pirUsecase")!r}')
        if u.get('fileStem') != '/srv/dataset/url':
            problems.append(f'service config fileStem {u.get("fileStem")!r}, the image has /srv/dataset/url')
    if not config.get('tokens'):
        problems.append('service config has no user tokens')
    return problems


def publish(input_dir, out, image):
    src = Path(input_dir)
    manifest = json.loads((src / 'url-prefilter.json').read_text())
    missing = [f for f in MANIFEST_FIELDS if f not in manifest]
    if missing:
        sys.exit(f'manifest lacks {missing}; rebuild it with the current stillctl')
    rows = count_rows(src / 'input.txtpb')
    if rows != manifest['entryCount']:
        sys.exit(f'input.txtpb has {rows} rows but the manifest says {manifest["entryCount"]}: they are not one build')
    config = json.loads((src / 'url-config.json').read_text())
    shard_count = config['sharding']['shardCount']
    with tempfile.TemporaryDirectory(prefix='pir-publish-') as temp:
        work = Path(temp)
        os.chmod(work, 0o755)
        for name in ('input.txtpb', 'url-config.json'):
            shutil.copyfile(src / name, work / name)
        subprocess.run(['docker', 'run', '--rm', '--cpus=4', '--user', f'{os.getuid()}:{os.getgid()}',
                        '-v', f'{work}:/dataset', '-w', '/dataset', image, '/dataset/url-config.json'],
                       check=True, stdout=subprocess.DEVNULL)
        shards = sorted(work.glob('url-*.bin'))
        if len(shards) != shard_count:
            sys.exit(f'PIRProcessDatabase wrote {len(shards)} shards, expected {shard_count}')
        staged = out.with_name(out.name + '.staging')
        if staged.exists():
            shutil.rmtree(staged)
        staged.mkdir(parents=True)
        for shard in shards:
            shutil.copyfile(shard, staged / shard.name)
            shutil.copyfile(shard.with_suffix('.params.txtpb'), staged / shard.with_suffix('.params.txtpb').name)
        shutil.copyfile(src / 'url-prefilter.json', staged / 'url-prefilter.json')
    meta = {
        'datasetRevision': manifest['datasetRevision'], 'policyFingerprint': manifest['policyFingerprint'],
        'bloomSha256': manifest['sha256'], 'entryCount': manifest['entryCount'], 'shardCount': shard_count,
        'generatedAt': manifest['generatedAt'], 'expiresAt': manifest['expiresAt'],
        'pirServerURL': manifest['pirServerURL'], 'pirPrivacyPassIssuerURL': manifest['pirPrivacyPassIssuerURL'],
        'pirUsecase': manifest['pirUsecase'], 'inputSha256': digest(src / 'input.txtpb'),
        'publishedAt': datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
    }
    (staged / 'dataset.json').write_text(json.dumps(meta, indent=2, sort_keys=True) + '\n')
    lines = [f'{digest(p)}  {p.name}' for p in sorted(staged.iterdir()) if p.is_file()]
    (staged / 'SHA256SUMS').write_text('\n'.join(lines) + '\n')
    problems = verify(staged)
    if problems:
        sys.exit('published dataset failed its own check: ' + '; '.join(problems))
    if out.exists():
        out.rename(out.with_name(out.name + '.previous-' + datetime.now().strftime('%Y%m%d%H%M%S')))
    staged.rename(out)
    print(f'Published locally to {out}: {meta["entryCount"]} rows, {shard_count} shards, Bloom {meta["bloomSha256"][:8]}, '
          f'expires {meta["expiresAt"]}. Nothing was uploaded. Next: build the image and deploy (README.md).')


def self_test():
    with tempfile.TemporaryDirectory() as temp:
        d = Path(temp).resolve() / 'dataset'
        d.mkdir()
        (d / 'url-0.bin').write_bytes(b'shard')
        (d / 'url-0.params.txtpb').write_text('params')
        manifest = {'sha256': 'ab' * 32, 'entryCount': 4, 'policyFingerprint': 'f', 'datasetRevision': 'r'}
        (d / 'url-prefilter.json').write_text(json.dumps(manifest))
        meta = {'bloomSha256': 'ab' * 32, 'entryCount': 4, 'policyFingerprint': 'f', 'datasetRevision': 'r', 'shardCount': 1,
                'expiresAt': '2999-01-01T00:00:00Z', 'pirServerURL': 'https://pir.example.invalid',
                'pirPrivacyPassIssuerURL': 'https://issuer.example.invalid', 'pirUsecase': 'u'}
        (d / 'dataset.json').write_text(json.dumps(meta))
        def sums():
            (d / 'SHA256SUMS').write_text(''.join(f'{digest(p)}  {p.name}\n' for p in sorted(d.iterdir()) if p.is_file() and p.name != 'SHA256SUMS'))
        sums()
        assert verify(d) == [], verify(d)
        (d / 'url-0.bin').write_bytes(b'changed')
        assert any('changed since publishing' in p for p in verify(d)), 'missed a changed shard'
        (d / 'url-0.bin').write_bytes(b'shard')
        (d / 'extra.txt').write_text('x')
        assert any('unlisted' in p for p in verify(d)), 'missed an unlisted file'
        (d / 'extra.txt').unlink()
        (d / 'dataset.json').write_text(json.dumps({**meta, 'shardCount': 2}))
        sums()
        assert any('expected 2 shards' in p for p in verify(d)), 'missed a shard count mismatch'
        (d / 'dataset.json').write_text(json.dumps({**meta, 'entryCount': 5}))
        sums()
        assert any('entryCount' in p for p in verify(d)), 'missed a manifest disagreement'
        (d / 'dataset.json').write_text(json.dumps({**meta, 'expiresAt': '2001-01-01T00:00:00Z'}))
        sums()
        assert any('expired' in p for p in verify(d)), 'missed an expired dataset'
        (d / 'dataset.json').write_text(json.dumps(meta))
        sums()
        (d / 'stray').mkdir()
        assert any('folders' in p for p in verify(d)), 'missed a stray folder'
        (d / 'stray').rmdir()
        assert verify(d) == [], verify(d)
        other = Path(temp).resolve()
        app = other / 'app.json'
        app.write_text(json.dumps({'sha256': 'ab' * 32}))
        config = other / 'config.json'
        good = {'issuerRequestUri': 'https://issuer.example.invalid/issue', 'tokens': ['t'],
                'usecases': [{'shardCount': 1, 'name': 'u', 'fileStem': '/srv/dataset/url'}]}
        config.write_text(json.dumps(good))
        assert check_deploy(d, 'example.invalid', config, app) == [], check_deploy(d, 'example.invalid', config, app)
        assert any('pirServerURL' in p for p in check_deploy(d, 'other.invalid', config, app)), 'missed a wrong domain'
        app.write_text(json.dumps({'sha256': 'cd' * 32}))
        assert any('Bloom' in p for p in check_deploy(d, 'example.invalid', config, app)), 'missed a Bloom mismatch'
        app.write_text(json.dumps({'sha256': 'ab' * 32}))
        config.write_text(json.dumps({**good, 'usecases': [{'shardCount': 2, 'name': 'u', 'fileStem': '/srv/dataset/url'}]}))
        assert any('shard counts' in p for p in check_deploy(d, 'example.invalid', config, app)), 'missed a shard count mismatch'
        config.write_text(json.dumps({**good, 'usecases': [{'shardCount': 1, 'name': 'other', 'fileStem': '/srv/dataset/url'}]}))
        assert any('use case' in p for p in check_deploy(d, 'example.invalid', config, app)), 'missed a use case mismatch'
        config.write_text(json.dumps(['not', 'an', 'object']))
        assert any('expected object' in p for p in check_deploy(d, 'example.invalid', config, app)), 'crashed or missed a non-object config'
        soon = (now() + timedelta(days=3)).strftime('%Y-%m-%dT%H:%M:%SZ')
        (d / 'dataset.json').write_text(json.dumps({**meta, 'expiresAt': soon}))
        sums()
        config.write_text(json.dumps(good))
        assert any('under 7 days' in p for p in check_deploy(d, 'example.invalid', config, app)), 'missed a dataset about to expire'
        (d / 'dataset.json').write_text(json.dumps(meta))
        sums()
        config.write_text(json.dumps({**good, 'tokens': []}))
        problems = check_deploy(d, 'example.invalid', config, app)
        assert any('no user tokens' in p for p in problems) and not any("'t'" in p for p in problems)
    with tempfile.TemporaryDirectory() as temp:
        rows = Path(temp) / 'input.txtpb'
        rows.write_text('rows { keyword: "a" value: "1" }\nrows { keyword: "b" value: "1" }\n')
        assert count_rows(rows) == 2
    print('publish-shards self-test passed (clean, changed shard, unlisted file, shard count, manifest disagreement, expiry, '
          'stray folder, deploy domain, Bloom, config shard count, tokens, row count).')


def main():
    if '--self-test' in sys.argv:
        self_test()
        return 0
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='command', required=True)
    p = sub.add_parser('publish')
    p.add_argument('input_dir')
    p.add_argument('--out', type=Path, default=ROOT / 'Server/PIRHosting/build/dataset')
    p.add_argument('--image', default=TOOLS_IMAGE)
    v = sub.add_parser('verify')
    v.add_argument('directory')
    c = sub.add_parser('check-deploy')
    c.add_argument('directory')
    c.add_argument('--domain', required=True)
    c.add_argument('--service-config', required=True)
    c.add_argument('--app-manifest', required=True)
    args = parser.parse_args()
    if args.command == 'check-deploy':
        problems = check_deploy(args.directory, args.domain, args.service_config, args.app_manifest)
        print('\n'.join(problems) if problems else f'Dataset, app manifest and service config agree for {args.domain}.',
              file=sys.stderr if problems else sys.stdout)
        return 1 if problems else 0
    if args.command == 'publish':
        publish(args.input_dir, args.out.resolve(), args.image)
        return 0
    problems = verify(args.directory)
    if problems:
        print('\n'.join(problems), file=sys.stderr)
        return 1
    meta = json.loads((Path(args.directory) / 'dataset.json').read_text())
    print(f'Dataset verified: {meta["entryCount"]} rows, {meta["shardCount"]} shards, Bloom {meta["bloomSha256"][:8]}.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
