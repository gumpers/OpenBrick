#!/usr/bin/env python3
"""Inventory real encodings/dimensions; old CUA JPEG captures retain their original names."""
from pathlib import Path
import hashlib,json,re,subprocess
r=Path(__file__).resolve().parents[1];captures=[]
for p in sorted((r/'screenshots').rglob('*.png')):
 meta=subprocess.check_output(['sips','-g','pixelWidth','-g','pixelHeight',str(p)],text=True)
 width=int(re.search(r'pixelWidth: (\d+)',meta)[1]);height=int(re.search(r'pixelHeight: (\d+)',meta)[1])
 kind=p.parent.name
 evidence={'mac-live':'earlier actual native Mac app capture','mac-enforcement':'actual native Mac enforcement UI capture','ios-simulator':'actual iOS26.5 simulator app-only capture; fixture state, no filtering activation','native-renders':'offscreen Mac SwiftUI fixture render','compact-layout-previews':'Mac compact-layout render; not iPhone'}.get(kind,kind)
 data=p.read_bytes();captures.append({'path':str(p.relative_to(r)),'evidence':evidence,'width':width,'height':height,'encoding':'png' if data.startswith(b'\x89PNG') else 'jpeg','sha256':hashlib.sha256(data).hexdigest()})
result={'physical_device_screenshots':0,'simulator_screenshots':sum('/ios-simulator/' in c['path'] for c in captures),'captures':captures}
(r/'screenshots/manifest.json').write_text(json.dumps(result,indent=2)+'\n');print(f'Indexed {len(captures)} captures with verified dimensions/encoding.')
