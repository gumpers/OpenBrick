#!/usr/bin/env python3
"""Read-only native signing/service gates. Never signs, provisions, installs or activates."""
from __future__ import annotations
import argparse, datetime as dt, fnmatch, hashlib, json, plistlib, re, subprocess
from pathlib import Path

CAP='com.apple.developer.networking.networkextension'
GROUP='com.apple.security.application-groups'
NFC='com.apple.developer.nfc.readersession.formats'

def profile_gates(profile, actual, bundle_id, team, now=None):
    now=now or dt.datetime.now(dt.timezone.utc); issues=[]
    expiry=profile.get('ExpirationDate')
    if not isinstance(expiry,dt.datetime) or expiry.replace(tzinfo=expiry.tzinfo or dt.timezone.utc)<=now:issues.append('provisioning profile is absent, invalid or expired')
    if team not in profile.get('TeamIdentifier',[]):issues.append('provisioning team does not match code signature')
    granted=profile.get('Entitlements',{})
    identifier=granted.get('application-identifier',granted.get('com.apple.application-identifier',''))
    if not fnmatch.fnmatchcase(team+'.'+bundle_id,identifier):issues.append('provisioning profile does not cover this app identifier')
    for capability in actual.get(CAP,[]):
        if capability not in granted.get(CAP,[]) and '*' not in granted.get(CAP,[]):issues.append('profile does not grant the required Network Extension value')
    for group in actual.get(GROUP,[]):
        if not any(fnmatch.fnmatchcase(group,g) for g in granted.get(GROUP,[])):issues.append('profile does not grant the shared App Group')
    expected_nfc = actual.get(NFC, [])
    granted_nfc = granted.get(NFC, [])
    if expected_nfc and (not isinstance(expected_nfc,list) or not isinstance(granted_nfc,list) or not all(value in granted_nfc for value in expected_nfc)):issues.append('profile does not grant NFC Tag Reading formats requested by the host entitlement')
    if actual.get('com.apple.developer.family-controls') is True and granted.get('com.apple.developer.family-controls') is not True:issues.append('profile does not grant Family Controls requested by the host entitlement')
    if actual.get('com.apple.developer.system-extension.install') and not granted.get('com.apple.developer.system-extension.install'):issues.append('profile does not grant system-extension installation')
    return issues

def run(args):
    p=subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=20)
    return p.returncode,p.stdout,p.stderr

def inspect_signature(bundle,bundle_id,required,group=None):
    issues=[]; facts={'bundle_id':bundle_id}
    verify,_,_=run(['codesign','--verify','--deep','--strict',str(bundle)])
    if verify:issues.append('code signature does not verify')
    result,_,details=run(['codesign','-d','--verbose=4',str(bundle)])
    text=details.decode(errors='replace'); match=re.search(r'^TeamIdentifier=(.+)$',text,re.M)
    team=match[1] if match else ''
    facts['team_present']=bool(team and team!='not set')
    if result or not facts['team_present'] or 'Signature=adhoc' in text:issues.append('a real Apple team signature is required; unsigned/ad-hoc is insufficient')
    _,data,_=run(['codesign','-d','--entitlements',':-',str(bundle)])
    try:ent=plistlib.loads(data)
    except Exception:ent={}
    for value in required:
        if value not in ent.get(CAP,[]):issues.append('code signature is missing required Network Extension entitlement')
    if group and group not in ent.get(GROUP,[]):issues.append('code signature is missing the matching App Group')
    if group is not None and not bundle.name.endswith('.systemextension') and not ent.get('com.apple.developer.system-extension.install'):issues.append('host signature lacks system-extension installation permission')
    candidates=[bundle/'Contents/embedded.provisionprofile',bundle/'embedded.mobileprovision']
    file=next((p for p in candidates if p.is_file()),None)
    if file:
        result,data,_=run(['security','cms','-D','-i',str(file)])
        try:profile=plistlib.loads(data) if not result else {}
        except Exception:profile={}
        issues+=profile_gates(profile,ent,bundle_id,team)
    else:issues.append('embedded provisioning profile is missing')
    facts['profile_present']=file is not None
    return issues,facts,team

def inspect(platform, app):
    app=app.resolve();gates=[];facts={};bundles=[]
    host_info=app/('Contents/Info.plist' if platform=='mac' else 'Info.plist')
    if not host_info.is_file():return {'state':'blocked','gates':['build the protection host first'],'activation_performed':False}
    info=plistlib.loads(host_info.read_bytes());root=info['CFBundleIdentifier'];facts['bundle_root']=root
    if platform=='mac':
        child=app/'Contents/Library/SystemExtensions'/(root+'.mac-filter.systemextension');child_info=child/'Contents/Info.plist';required=info.get('StillMacFilterEntitlement','content-filter-provider')
        if required not in {'content-filter-provider','content-filter-provider-systemextension'}:gates.append('Mac Network Extension entitlement is unresolved or invalid')
        group=info.get('StillAppGroupIdentifier','')
        if not group or '$(' in group:gates.append('Mac App Group has not resolved to an entitled identifier')
        if not info.get('NSSystemExtensionUsageDescription'):gates.append('host permission description is missing')
        if app.parent!=Path('/Applications'):gates.append('after signing and approval, stage this app in /Applications before requesting activation')
    else:
        child=app/'Extensions/StillURLFilter.appex';child_info=child/'Info.plist';required='url-filter-provider';group=None
    if not child_info.is_file():gates.append('embedded protection extension is missing')
    else:
        ci=plistlib.loads(child_info.read_bytes());expected=root+('.mac-filter' if platform=='mac' else '.url-filter')
        if ci.get('CFBundleIdentifier')!=expected:gates.append('host/extension bundle identifiers do not match')
        if platform=='mac' and ci.get('StillAppGroupIdentifier')!=group:gates.append('host and provider use different App Groups')
        teams=[]
        for name,bundle,bid in [('host',app,root),('provider',child,expected)]:
            issues,summary,team=inspect_signature(bundle,bid,[required],group)
            gates += [name+': '+issue for issue in issues];bundles.append({'component':name,**summary});teams.append(team)
        if teams[0]!=teams[1]:gates.append('host and provider are signed by different teams')
        if platform=='iphone':
            try:
                manifest=json.loads((child/'url-prefilter.json').read_text());data=(child/'prefilter.bin').read_bytes()
                if manifest.get('appBundleIdentifier')!=root or manifest.get('pirUsecase')!=root+'.url.filtering':gates.append('PIR usecase does not match the signed bundle identifier')
                if hashlib.sha256(data).hexdigest()!=manifest['sha256']:gates.append('Bloom artifact digest is invalid')
                expiry=dt.datetime.fromisoformat(manifest['expiresAt'].replace('Z','+00:00'))
                if expiry<=dt.datetime.now(dt.timezone.utc):gates.append('Bloom artifact expired; generate a new matching release')
                from urllib.parse import urlsplit
                for key,label in (('pirServerURL','PIR service'),('pirPrivacyPassIssuerURL','Privacy Pass issuer')):
                    url=urlsplit(manifest[key]);host=(url.hostname or '').rstrip('.')
                    if url.scheme!='https' or host in {'localhost','127.0.0.1','::1'}:gates.append(f'replace loopback development {label} with the approved reachable HTTPS {label}')
                    if host=='invalid' or host.endswith('.invalid'):gates.append(f'{label} URL is still the .invalid placeholder; rebuild the dataset with the approved hostname')
                    if url.username or url.password or url.query or url.fragment:gates.append(f'{label} URL contains disallowed credentials or parameters')
                facts['pir_usecase']=manifest.get('pirUsecase');facts['deny_keys']=manifest.get('entryCount')
            except Exception:gates.append('matching URL artifact is absent or invalid')
            gates.append('physical iPhone/service/Privacy Pass/Apple relay acceptance is not verified by this static check')
    return {'platform':platform,'state':'ready_to_request_activation' if not gates else 'blocked','facts':facts,'bundles':bundles,'gates':sorted(set(gates)),'activation_performed':False,'credentials_created':False,'note':'No device or network setting is changed. A passing static check still requires explicit activation approval and real end-to-end tests.'}

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--platform',choices=['mac','iphone'],required=True);p.add_argument('--app',type=Path,required=True);p.add_argument('--output',type=Path);a=p.parse_args()
    result=inspect(a.platform,a.app);encoded=json.dumps(result,indent=2)+'\n'
    if a.output:a.output.parent.mkdir(parents=True,exist_ok=True);a.output.write_text(encoded)
    print(encoded,end='');raise SystemExit(0 if result['state']=='ready_to_request_activation' else 2)
