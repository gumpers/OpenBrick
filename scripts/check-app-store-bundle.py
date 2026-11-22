#!/usr/bin/env python3
"""Check a built Crossed.app (scheme Crossed, shown as the AppStore-Info.plist display name) against the App Store v1 claims. Reads the bundle only; uploads nothing."""
import argparse,plistlib,re,subprocess,sys
from pathlib import Path
p=argparse.ArgumentParser(description=__doc__);p.add_argument('app',type=Path);p.add_argument('--version');p.add_argument('--build');p.add_argument('--signed',action='store_true');a=p.parse_args()
app=a.app;failures=[]
def check(ok,claim):
 print(('ok    ' if ok else 'FAIL  ')+claim)
 if not ok: failures.append(claim)
info=plistlib.loads((app/'Info.plist').read_bytes())
root=info.get('CFBundleIdentifier','')
# The listing name is the maintainer's decision. The source of truth is the v1
# Info.plist; the generator's build setting must agree with it, and the built bundle must carry it.
repo=Path(__file__).resolve().parents[1]
expected_name=plistlib.loads((repo/'Native/Signing/AppStore-Info.plist').read_bytes()).get('CFBundleDisplayName')
check(bool(expected_name),'AppStore-Info.plist names a display name')
setting=re.findall(r'PRODUCT_NAME = Crossed;[^\n]*?INFOPLIST_KEY_CFBundleDisplayName = ("?)([^;"]+)\1;',(repo/'scripts/generate_xcode.py').read_text())
check([v for _,v in setting]==[expected_name],f'the generator names the v1 app {expected_name}, as AppStore-Info.plist does (found {[v for _,v in setting]})')
check(info.get('CFBundleDisplayName')==expected_name,f'display name is {expected_name} (found {info.get("CFBundleDisplayName")!r})')
check(root.endswith('.phone-protection'),f'bundle identifier {root} is the phone-protection identifier')
check(info.get('UIDeviceFamily')==[1],'iPhone only (UIDeviceFamily is [1])')
check('NSPIRConfiguration' not in info,'no NSPIRConfiguration, so no URL-filter service')
check(bool(info.get('StillAppGroupIdentifier')),'the app names its App Group, so the monitor and the shield read the same state')
check(info.get('ITSAppUsesNonExemptEncryption') is False,'ITSAppUsesNonExemptEncryption is false')
check(bool(info.get('NFCReaderUsageDescription')) and bool(info.get('NSCameraUsageDescription')),'NFC and camera purpose strings are present')
check(not any(key.startswith('NSLocalNetwork') or key.startswith('NSBonjour') for key in info),'no local-network keys')
check('still' in [s for t in info.get('CFBundleURLTypes',[]) for s in t.get('CFBundleURLSchemes',[])],'the still:// key scheme is registered')
check(not (app/'Extensions').exists(),'no ExtensionKit extensions (no URL filter)')
plugins=sorted(x.name for x in (app/'PlugIns').glob('*.appex')) if (app/'PlugIns').exists() else []
# The DeviceActivity monitor, F1's two shield extensions (docs/PRODUCT-ROADMAP.md) and the lock screen
# widget (docs/LOCK-SCREEN.md), and nothing else.
EXTENSIONS={'StillActivityMonitor.appex':('.activity-monitor','com.apple.deviceactivity.monitor-extension'),
            'StillLockScreen.appex':('.lock-screen','com.apple.widgetkit-extension'),
            'StillShieldAction.appex':('.shield-action','com.apple.ManagedSettings.shield-action-service'),
            'StillShieldConfiguration.appex':('.shield-configuration','com.apple.ManagedSettingsUI.shield-configuration-service')}
# The widget reads the App Group and nothing more: it has no Screen Time entitlement.
APP_GROUP_ONLY={'StillLockScreen.appex'}
check(plugins==sorted(EXTENSIONS),f'the app extensions are the DeviceActivity monitor, the two shield extensions and the lock screen widget (found {plugins})')
check(not (app/'CategoryData').exists(),'no bundled blocklist')
# Full-app-only App Intents: the tighten-now control's intent and the night tag's (docs/LOCK-SCREEN.md,
# StillCore NightTag). v1 compiles their app side out, so they would do nothing here. Xcode lists every
# intent a bundle carries in its Metadata.appintents, so none of these may appear in any of them.
import json
FULL_APP_ONLY_INTENTS={'OpenTightenIntent','StartNightIntent'}
found=set()
for meta in app.rglob('Metadata.appintents/extract.actionsdata'):
 try: found|=set(json.loads(meta.read_text()).get('actions',{}))&FULL_APP_ONLY_INTENTS
 except ValueError: check(False,f'{meta.relative_to(app)} is readable App Intents metadata')
check(not found,f'no full-app-only App Intent (tighten-now control, night tag) is in the bundle (found {sorted(found)})')
check((app/'PrivacyInfo.xcprivacy').exists(),'privacy manifest is in the bundle')
# actool writes this key when it accepts the icon set, so a set it ignored shows up here.
check(info.get('CFBundleIcons',{}).get('CFBundlePrimaryIcon',{}).get('CFBundleIconName')=='CrossedAppIcon','the app icon is CrossedAppIcon (brand direction A)')
for name,(suffix,point) in EXTENSIONS.items():
 if name not in plugins: continue
 ext=plistlib.loads((app/'PlugIns'/name/'Info.plist').read_bytes())
 check(ext.get('CFBundleIdentifier')==root+suffix,f'{name} identifier is prefixed by the app identifier')
 check(ext.get('NSExtension',{}).get('NSExtensionPointIdentifier')==point,f'{name} uses {point}')
 check(ext.get('CFBundleShortVersionString')==info.get('CFBundleShortVersionString') and ext.get('CFBundleVersion')==info.get('CFBundleVersion'),f'app and {name} carry the same version and build')
 check(ext.get('StillAppGroupIdentifier')==info.get('StillAppGroupIdentifier'),f'app and {name} name the same App Group')
 check((app/'PlugIns'/name/'PrivacyInfo.xcprivacy').exists(),f'{name} carries its privacy manifest')
policy=info.get('CrossedPrivacyPolicyURL','')
if a.signed: check(policy.startswith('https://'),'the in-app privacy policy link is an https URL (CROSSED_PRIVACY_POLICY_URL)')
elif not policy: print('note  no privacy policy link in this build; the archive needs CROSSED_PRIVACY_POLICY_URL')
if a.version: check(info.get('CFBundleShortVersionString')==a.version,f'version is {a.version}')
if a.build: check(info.get('CFBundleVersion')==a.build,f'build is {a.build}')
if a.signed:
 # macOS only: read the signed entitlements of the app and its extensions.
 screen_time={'com.apple.developer.family-controls','com.apple.security.application-groups'}
 for bundle,allowed in [(app,screen_time|{'com.apple.developer.nfc.readersession.formats'})]+[(app/'PlugIns'/name,{'com.apple.security.application-groups'} if name in APP_GROUP_ONLY else screen_time) for name in sorted(EXTENSIONS)]:
  raw=subprocess.run(['codesign','-d','--entitlements','-','--xml',str(bundle)],capture_output=True).stdout
  entitlements=plistlib.loads(raw) if raw else {}
  # Xcode adds these to every signed build; they grant nothing on their own.
  extra=set(entitlements)-allowed-{'application-identifier','com.apple.developer.team-identifier','get-task-allow','beta-reports-active','keychain-access-groups','aps-environment'}
  check(bool(entitlements) and not extra,f'{bundle.name} is signed with only the expected entitlements (extra: {sorted(extra)})')
  check(not any('networkextension' in key for key in entitlements),f'{bundle.name} has no Network Extension entitlement')
print('App Store v1 bundle: all checks passed' if not failures else f'App Store v1 bundle: {len(failures)} failed')
sys.exit(1 if failures else 0)
