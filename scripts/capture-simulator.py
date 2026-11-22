#!/usr/bin/env python3
"""Actual app-only simulator UI captures; fixture states are explicitly labelled."""
import argparse, json, subprocess, time
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--device',required=True);p.add_argument('--app',required=True)
p.add_argument('--store',action='store_true',help='App Store v1 screenshots from a simulator build of the Crossed scheme');a=p.parse_args()
r=Path(__file__).resolve().parents[1]
# App Store v1 screenshots. Run on the Mac:
#   scripts/archive-app-store.sh simulator
#   python3 scripts/capture-simulator.py --store --device <UDID> --app .build/app-store/simulator/Build/Products/Debug-iphonesimulator/Crossed.app
# Run it once on a 6.9-inch simulator and once on a 6.5-inch one. Fixture states only: nothing is locked and no key is made.
STORE_SIZES={(1320,2868):'6.9',(1290,2796):'6.9',(1260,2736):'6.9',(1284,2778):'6.5',(1242,2688):'6.5'}
STORE_SHOTS=[('Lock home','lock-on','01-locked'),('Lock unlock','lock-on','02-tap-your-key'),('Lock key','lock-ready','03-your-key'),('Lock home','lock-ready','04-lock-off'),('Lock about','lock-ready','05-about')]
if a.store:
 import plistlib,struct
 app=Path(a.app).resolve();identifier=plistlib.loads((app/'Info.plist').read_bytes())['CFBundleIdentifier']
 assert not (app/'Extensions').exists(),'The App Store v1 app must not embed the URL filter'
 store=r/'screenshots/app-store';store.mkdir(parents=True,exist_ok=True)
 subprocess.run(['xcrun','simctl','install',a.device,str(app)],check=True)
 subprocess.run(['xcrun','simctl','ui',a.device,'appearance','light'],check=True)
 subprocess.run(['xcrun','simctl','ui',a.device,'content_size','large'],check=True)
 subprocess.run(['xcrun','simctl','status_bar',a.device,'override','--time','9:41','--batteryState','charged','--batteryLevel','100','--cellularBars','4','--wifiBars','3'],check=True)
 manifest=[]
 for screen,state,name in STORE_SHOTS:
  subprocess.run(['xcrun','simctl','terminate',a.device,identifier],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
  subprocess.run(['xcrun','simctl','launch',a.device,identifier,'--fixture-ui','--screen',screen,'--fixture-state',state],check=True,stdout=subprocess.DEVNULL)
  time.sleep(2)
  shot=store/'capture.png'
  subprocess.run(['xcrun','simctl','io',a.device,'screenshot',str(shot)],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
  width,height=struct.unpack('>II',shot.read_bytes()[16:24])
  label=STORE_SIZES.get((width,height))
  if label is None: shot.unlink();raise SystemExit(f'{width}x{height} is not an App Store iPhone size. Use a 6.9-inch simulator (1320x2868) or a 6.5-inch one (1284x2778 or 1242x2688).')
  (store/label).mkdir(exist_ok=True);target=store/label/(name+'.png');shot.replace(target)
  manifest.append({'file':str(target.relative_to(r)),'screen':screen,'state':state,'pixels':f'{width}x{height}','display':label+' inch','type':'actual iOS simulator app UI; synthetic lock fixture state, nothing locked and no key made','device':a.device})
 subprocess.run(['xcrun','simctl','status_bar',a.device,'clear'],check=True)
 (store/label/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n');print(f'Captured {len(manifest)} App Store screenshots for the {label}-inch display. Nothing was uploaded.')
 raise SystemExit(0)
out=r/'screenshots/ios-simulator';out.mkdir(exist_ok=True)
app=Path(a.app);assert not (app/'Extensions').exists() and not (app/'PlugIns').exists()
subprocess.run(['python3',str(r/'scripts/simulator-check.py'),'--app',str(app),'--device',a.device],check=True)
cases=[('Overview',''),('Private browser',''),('Categories',''),('Exceptions',''),('Schedule',''),('App coverage',''),('Diagnostics',''),('Traffic lab',''),('Privacy & recovery',''),('Categories','strict'),('Exceptions','exception'),('Schedule','schedule'),('Privacy & recovery','recovery'),('Diagnostics','denied'),('Diagnostics','update-failure'),('Private browser','browser-deny')]
manifest=[]
for i,(screen,state) in enumerate(cases,1):
 subprocess.run(['xcrun','simctl','terminate',a.device,'dev.openbrick.still'],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
 args=['xcrun','simctl','launch',a.device,'dev.openbrick.still','--fixture-ui','--screen',screen]
 if state:args+=['--fixture-state',state]
 subprocess.run(args,check=True,stdout=subprocess.DEVNULL)
 time.sleep(8 if screen=='Private browser' else 1.2)
 name=f'{i:02d}-'+(state or screen).lower().replace(' ','-').replace('&','and')+'.png'
 subprocess.run(['xcrun','simctl','io',a.device,'screenshot',str(out/name)],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
 manifest.append({'file':str((out/name).relative_to(r)),'screen':screen,'state':state or 'default','type':'actual iOS26.5 simulator app UI; synthetic fixture state, no filter activation','device':a.device})
# Media filter home, settings and the six setup steps (docs/BRAND.md): light, dark and the largest Dynamic Type size.
media=[('Media home',x) for x in ('media-new','media-attention','media-on','media-paused','media-off')]+[('Media settings','media-on')]+[(f'Media setup {n}','media-new') for n in range(1,7)]
for look,size in (('light','large'),('dark','large'),('light','accessibility-extra-extra-extra-large')):
 subprocess.run(['xcrun','simctl','ui',a.device,'appearance',look],check=True)
 subprocess.run(['xcrun','simctl','ui',a.device,'content_size',size],check=True)
 for screen,state in media:
  i+=1
  subprocess.run(['xcrun','simctl','terminate',a.device,'dev.openbrick.still'],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
  subprocess.run(['xcrun','simctl','launch',a.device,'dev.openbrick.still','--fixture-ui','--screen',screen,'--fixture-state',state],check=True,stdout=subprocess.DEVNULL)
  time.sleep(1.5)
  name=f'{i:02d}-'+screen.lower().replace(' ','-')+'-'+state.removeprefix('media-')+'-'+look+('-largest-type' if size!='large' else '')+'.png'
  subprocess.run(['xcrun','simctl','io',a.device,'screenshot',str(out/name)],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
  manifest.append({'file':str((out/name).relative_to(r)),'screen':screen,'state':state,'appearance':look,'contentSize':size,'type':'actual iOS simulator app UI; synthetic media fixture state, no tunnel or certificate','device':a.device})
subprocess.run(['xcrun','simctl','ui',a.device,'appearance','light'],check=True)
subprocess.run(['xcrun','simctl','ui',a.device,'content_size','large'],check=True)
(out/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n');print(f'Captured {len(manifest)} actual simulator app states; no native filtering activation.')
