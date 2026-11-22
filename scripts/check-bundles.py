#!/usr/bin/env python3
"""Unsigned packaging checks are not device installation/activation evidence."""
import argparse,hashlib,json,plistlib
from pathlib import Path
r=Path(__file__).resolve().parents[1]
p=argparse.ArgumentParser();p.add_argument('--mac-app',type=Path,default=r/'.build/protection-mac-final/Build/Products/Debug/StillMacProtection.app');p.add_argument('--iphone-app',type=Path,default=r/'.build/protection-ios-final/Build/Products/Debug-iphoneos/StillPhoneProtection.app');a=p.parse_args();mac=a.mac_app;ios=a.iphone_app
mac_info=plistlib.loads((mac/'Contents/Info.plist').read_bytes());phone_info=plistlib.loads((ios/'Info.plist').read_bytes())
mac_root=mac_info['CFBundleIdentifier'];phone_root=phone_info['CFBundleIdentifier']
assert not list(mac.glob('*.app')) and not list(ios.glob('*.app')),'Nested app indicates an incorrect embed destination'
assert plistlib.loads((mac/'Contents/Info.plist').read_bytes())['NSSystemExtensionUsageDescription']
m=mac/'Contents/Library/SystemExtensions'/(mac_root+'.mac-filter.systemextension')
u=ios/'Extensions/StillURLFilter.appex'
mi=plistlib.loads((m/'Contents/Info.plist').read_bytes());ui=plistlib.loads((u/'Info.plist').read_bytes())
assert mi['CFBundleIdentifier']==mac_root+'.mac-filter'
assert ui['CFBundleIdentifier']==phone_root+'.url-filter'
assert ui['EXAppExtensionAttributes']['EXExtensionPointIdentifier']=='com.apple.networkextension.url-filter-control'
for category in ['adult','gambling','malware']: assert (m/'Contents/Resources/CategoryData'/(category+'.txt')).is_file()
assert mac_info['StillAppGroupIdentifier']==mi['StillAppGroupIdentifier']
assert mac_info['StillMacFilterEntitlement']==mi['StillMacFilterEntitlement']
manifest=json.loads((u/'url-prefilter.json').read_text());assert manifest['appBundleIdentifier']==phone_root and manifest['pirUsecase']==phone_root+'.url.filtering'
b=(u/'prefilter.bin').read_bytes()
assert hashlib.sha256(b).hexdigest()==manifest['sha256'] and len(b)==(manifest['bitCount']+7)//8
print(json.dumps({'unsigned_mac_extension_packaging':'passed','unsigned_iphone_extension_packaging':'passed','matching_bloom_entries':manifest['entryCount'],'activation':False,'signing':'not tested'}))
