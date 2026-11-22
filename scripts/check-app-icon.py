#!/usr/bin/env python3
"""Check the shipped app icon sets before a build. Standard library only; reads the files and changes nothing.

The App Store app (the Crossed target) and the phone host use direction A, "open sky"
(docs/design/BRAND-SYSTEM.md): one 1024 px iOS icon in each of light, dark and tinted, drawn by
Native/Design/brand/export_brand.py. App Store Connect rejects a marketing icon with an alpha
channel, and a wrong appearance would leave iOS to make its own dark icon. Both are cheaper to
find here than after an upload.
"""
import json,re,struct,sys
from pathlib import Path
root=Path(__file__).resolve().parents[1]
failures=[]
def check(ok,claim):
 print(('ok    ' if ok else 'FAIL  ')+claim)
 if not ok: failures.append(claim)
def header(path):
 """Width, height, bit depth, colour type and chunk names of a PNG."""
 raw=path.read_bytes()
 if raw[:8]!=b'\x89PNG\r\n\x1a\n': return None
 chunks=[];offset=8
 while offset+8<=len(raw):
  length,kind=struct.unpack('>I4s',raw[offset:offset+8]);chunks.append(kind.decode('latin-1'));offset+=12+length
 return (*struct.unpack('>IIBB',raw[16:26]),chunks)
def appearance(image):
 values=[a.get('value') for a in image.get('appearances',[]) if a.get('appearance')=='luminosity']
 return values[0] if values else 'light'
for name,ios_only in (('CrossedAppIcon',True),('ShieldAppIcon',False)):
 folder=root/f'Native/Assets.xcassets/{name}.appiconset'
 images=json.loads((folder/'Contents.json').read_text())['images']
 ios=[image for image in images if image.get('platform')=='ios']
 check(sorted(appearance(image) for image in ios)==['dark','light','tinted'],f'{name}: one iOS icon each for light, dark and tinted')
 for image in ios:
  slot=f"{name} {appearance(image)}"
  check(image.get('idiom')=='universal' and image.get('size')=='1024x1024',f'{slot}: a universal 1024 px slot')
  path=folder/image.get('filename','')
  found=header(path) if path.is_file() else None
  if found is None: check(False,f'{slot}: {path.name or "no file"} is a PNG');continue
  width,height,depth,colour,chunks=found
  check((width,height)==(1024,1024),f'{slot}: {path.name} is 1024 px square (found {width} by {height})')
  # Colour type 2 is RGB. Types 4 and 6 carry alpha, and a tRNS chunk adds transparency to the others.
  check(colour==2 and depth==8 and 'tRNS' not in chunks,f'{slot}: {path.name} is opaque 8-bit RGB with no alpha channel')
 if ios_only: check(len(ios)==len(images),f'{name}: iOS only, nothing else listed')
 # The phone host's set keeps its older Mac sizes; they must still be the size their slot names.
 for image in images:
  if image.get('idiom')!='mac': continue
  pixels=round(float(image['size'].split('x')[0])*int(image['scale'].rstrip('x')))
  path=folder/image.get('filename','');found=header(path) if path.is_file() else None
  check(found is not None and found[:2]==(pixels,pixels),f"{name} mac {image['size']} @{image['scale']}: {path.name} is {pixels} px square")
 listed={image.get('filename') for image in images}
 check({path.name for path in folder.glob('*.png')}==listed,f'{name}: every PNG in the set is listed, and nothing else is in the folder')
project=(root/'scripts/generate_xcode.py').read_text()
crossed=re.findall(r'PRODUCT_NAME = Crossed;[^\n]*?ASSETCATALOG_COMPILER_APPICON_NAME = (\w+);',project)
check(crossed==['CrossedAppIcon'],f'the Crossed target uses CrossedAppIcon (found {crossed})')
phone=re.findall(r"app_icon='AppIcon' if key=='macfilter' else '(\w+)'",project)
check(phone==['ShieldAppIcon'],f'the phone host uses ShieldAppIcon (found {phone})')
print('App icons: all checks passed' if not failures else f'App icons: {len(failures)} failed')
sys.exit(1 if failures else 0)
