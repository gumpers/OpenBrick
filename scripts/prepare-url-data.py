#!/usr/bin/env python3
"""Stage a genuine matching dataset for an unsigned build. Never activates a filter."""
import argparse, hashlib, json, shutil, ipaddress
from pathlib import Path
from urllib.parse import urlsplit
p=argparse.ArgumentParser();p.add_argument('dataset',type=Path);p.add_argument('--development',action='store_true');a=p.parse_args()
m=json.loads((a.dataset/'url-prefilter.json').read_text());binary=(a.dataset/'prefilter.bin').read_bytes()
assert len(binary) == (m['bitCount']+7)//8 and hashlib.sha256(binary).hexdigest()==m['sha256']
assert m['pirUsecase']==m['appBundleIdentifier']+'.url.filtering'
assert 'pirPrivacyPassIssuerURL' in m, 'Manifest predates the issuer field; rebuild it with stillctl dataset'
for key in ('pirServerURL','pirPrivacyPassIssuerURL'):
 u=urlsplit(m[key])
 host=(u.hostname or '').lower()
 local=host in {'localhost','127.0.0.1','::1'} or (host.endswith('.local') and len(host)>6)
 try:
  ip=ipaddress.IPv4Address(host)
  local=local or any(ip in ipaddress.IPv4Network(n) for n in ['10.0.0.0/8','172.16.0.0/12','192.168.0.0/16','100.64.0.0/10'])
 except ipaddress.AddressValueError: pass
 assert host and (u.scheme=='https' or (a.development and u.scheme=='http' and local)), key+': HTTPS required outside explicit local development'
 assert not u.username and not u.password and not u.query and not u.fragment, key
shards=list(a.dataset.glob('url-*.bin'));assert shards and all(f.with_suffix('.params.txtpb').exists() for f in shards),'Process the matching PIR database first'
r=Path(__file__).resolve().parents[1];out=r/'Native/URLData';out.mkdir(exist_ok=True)
for name in ['url-prefilter.json','prefilter.bin']:shutil.copyfile(a.dataset/name,out/name)
# The host app's static NSPIRConfiguration must name the same service as the manifest.
import plistlib
server=m['pirServerURL']
info_path = r/'Native/Signing/PhoneHost-Info.plist'
with open(info_path, 'rb') as f:
 info = plistlib.load(f)
info['NSPIRConfiguration'] = {'PIRServerURL':server, 'PrivacyPassIssuerURL':m['pirPrivacyPassIssuerURL']}
with open(info_path, 'wb') as f:
 plistlib.dump(info, f, sort_keys=True)
print('Matching public Bloom artifact staged. PIR hosting, signing, activation and physical-device tests remain separate.')
