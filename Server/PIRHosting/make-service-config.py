#!/usr/bin/env python3
"""Write service-config.json for the hosted service (mode 0600). Prints no token.

  Server/PIRHosting/make-service-config.py OUT --issuer-host issuer.example.com --dataset Server/PIRHosting/build/dataset
      [--tokens N] [--usecase dev.openbrick.still.phone-protection.url.filtering]

The user tokens are how a device fetches Privacy Pass tokens. How the app gets one is still the maintainer's
decision; until then this writes N random tokens for the trial.
"""
import argparse, json, os, secrets, sys
from pathlib import Path

p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
p.add_argument('out', type=Path)
p.add_argument('--issuer-host', required=True)
p.add_argument('--dataset', type=Path, required=True)
p.add_argument('--tokens', type=int, default=1)
p.add_argument('--usecase', default='dev.openbrick.still.phone-protection.url.filtering')
p.add_argument('--http', action='store_true', help='local testing only: http:// issuer URI')
a = p.parse_args()
if a.out.exists():
    sys.exit(f'{a.out} exists; refusing to overwrite tokens devices may hold')
meta = json.loads((a.dataset / 'dataset.json').read_text())
scheme = 'http' if a.http else 'https'
config = {
    'tokens': [secrets.token_urlsafe(32) for _ in range(a.tokens)],
    'issuerRequestUri': f'{scheme}://{a.issuer_host}/issue',
    'usecases': [{'fileStem': '/srv/dataset/url', 'shardCount': meta['shardCount'], 'name': a.usecase}],
}
fd = os.open(a.out, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
with os.fdopen(fd, 'w') as f:
    json.dump(config, f)
print(f'Service config written to {a.out} (0600): {a.tokens} token(s), {meta["shardCount"]} shards, issuer {scheme}://{a.issuer_host}/issue')
