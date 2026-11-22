#!/usr/bin/env python3
"""Real app-only simulator install/launch regression. Never enables an extension."""
import argparse, json, plistlib, subprocess
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--app',required=True);p.add_argument('--device',required=True);a=p.parse_args()
app=Path(a.app).resolve()
assert not (app/'Resources').exists(),'Reserved top-level Resources breaks CFBundle layout detection'
info=plistlib.loads((app/'Info.plist').read_bytes());identifier=info['CFBundleIdentifier']
assert (app/info['CFBundleExecutable']).is_file()
assert not (app/'Extensions').exists() and not (app/'PlugIns').exists(),'Use app-only build for this test'
subprocess.run(['xcrun','simctl','install',a.device,str(app)],check=True)
subprocess.run(['xcrun','simctl','launch',a.device,identifier,'--fixture-ui'],check=True)
print(json.dumps({'simulator_app_install':'passed','launch':'passed','bundle_identifier':identifier,'physical_device':False,'filter_activation':False}))
