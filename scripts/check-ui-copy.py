#!/usr/bin/env python3
"""Check the app's SwiftUI source against docs/BRAND.md. Standard library only; reads files and changes nothing.

SwiftUI can't be built or rendered off a Mac, so this reads the source instead. It checks four things:
the look (no chrome the brand rules out), the counts that keep it one system (one spacing grid, one type
ramp, one shape, one motion curve, 44 pt targets), the voice (no words or punctuation it rules out), and
that the set-up screens still carry the gates, identifiers and labels that tests, docs and the capture
script rely on. The last part holds what review found: each of those was wrong once.
It is not a substitute for a build or a screenshot. Those stay Mac work (docs/BRAND.md, "Implementation").
"""
import re,sys
from pathlib import Path
root=Path(__file__).resolve().parents[1]
app=root/'Sources/StillApp'
failures=[]
def check(ok,claim):
 print(('ok    ' if ok else 'FAIL  ')+claim)
 if not ok: failures.append(claim)
sources={path.name:path.read_text() for path in sorted(app.glob('*.swift'))}
def hits(pattern,skip=()):
 """file:line for every source line matching `pattern`, comments left out."""
 found=[]
 for name,text in sources.items():
  if name in skip: continue
  for number,line in enumerate(text.splitlines(),1):
   if not line.lstrip().startswith('//') and re.search(pattern,line): found.append(f'{name}:{number}')
 return found
def none(pattern,claim,skip=()):
 found=hits(pattern,skip)
 check(not found,claim+(f' (found at {", ".join(found[:6])})' if found else ''))
def body(text,opening):
 """The braces-matched body that follows `opening`, or '' if `opening` is not there."""
 start=text.find(opening)
 if start<0: return ''
 depth=0
 for index in range(text.index('{',start),len(text)):
  depth+={'{':1,'}':-1}.get(text[index],0)
  if depth==0: return text[start:index+1]
 return ''

# The look. docs/BRAND.md and docs/design/DIRECTION.md: no shadows or gradients (soft wash cards are
# the reviewed StillCard, listed below), "No all-caps eyebrows",
# one primary action as a text button, colour only from the tokens.
none(r'\.uppercased\(\)|textCase\(\.uppercase','no text is set in capitals')
none(r'borderedProminent','no filled system buttons')
none(r'\.shadow\(|LinearGradient|RadialGradient|AngularGradient','no shadows or gradients')
# Fable's OpenBrick presentation supersedes the earlier square-only direction.
# Rounded forms belong to these reviewed components; advanced tool screens keep hairlines.
# The open-sky direction (docs/design/DIRECTION.md, mockup A2) adds soft cards, badges, chips, a pill
# switch, round icon buttons and the drawn scene and key; they are listed here one by one.
rounded = {'StillDesign.swift': ('StillPrimaryButtonBody', 'StillSecondaryButtonBody', 'OpenBrickMark', 'OpenBrickKeyFigure',
                                 'StillToneMark', 'StillSwitchMark', 'StillCard', 'StillBadge', 'StillStatusChip',
                                 'StillMiniButtonBody', 'StillIconButtonBody', 'StillChoiceRow', 'StillChoiceChip'),
           'OpenBrickScene.swift': ('OpenBrickKeyTag', 'OpenBrickHourglass'),
           # The one brick-wall drawing and its Debug-only gallery page (docs/design/BRAND-SYSTEM.md).
           'BrickWallView.swift': ('BrickWallDrawing',),
           'DesignGallery.swift': ('DesignGallery', 'BrickWallGallery', 'BrickWallFramesGallery'),
           'SetupFlow.swift': ('SetupFlow', 'SetupChip', 'SetupShieldPreview', 'SetupKeyStage'),
           'ProtectionHome.swift': ('ProtectionHome',),
           'StrictHoursScreen.swift': ('StrictHoursScreen',),
           'KeyScreens.swift': ('KeyScreen', 'LostKeyScreen'),
           'MediaHome.swift': ('MediaToneDot', 'MediaStatusPill', 'MediaHome'),
           'MediaKey.swift': ('MediaKeyCode', 'KeyPromptFigure'),
           'MediaOnboarding.swift': ('MediaStepProgress',),
           'MacMenuBar.swift': ('MacMenuBarPopover',)}
remaining = {}
for name, text in sources.items():
 for component in rounded.get(name, ()):
  text = text.replace(body(text, 'struct '+component), '')
 remaining[name] = text
check(not any(re.search(r'cornerRadius|RoundedRectangle|Capsule\(|Circle\(|Ellipse\(', '\n'.join(line for line in text.splitlines() if not line.lstrip().startswith('//'))) for text in remaining.values()),
      'rounded forms stay in the reviewed OpenBrick components')
none(r'\bColor\(red:|foregroundStyle\(\.white\)|background\(\.white\)|Color\(hex','colours come from the tokens',skip=('StillDesign.swift',))
# The shield extension can't import StillApp, so StillCore's ShieldPalette repeats three tokens.
shield=(root/'Sources/StillCore/MomentOfChoiceShield.swift').read_text()
for token in ('paper','ink','quiet'):
 pair=re.search(r'static let '+token+r' = Pair\(light: (0x[0-9A-F]{6}), dark: (0x[0-9A-F]{6})\)',shield)
 check(bool(pair) and f'static let {token} = adaptive(light: {pair.group(1)}, dark: {pair.group(2)})' in sources['StillDesign.swift'],f'the shield\'s {token} matches StillDesign.Colour.{token}')
wash=re.search(r'static let wash = Pair\(light: (0x[0-9A-F]{6}), dark: (0x[0-9A-F]{6})\)',shield)
check(bool(wash) and f'static let surface = adaptive(light: {wash.group(1)}, dark: {wash.group(2)})' in sources['StillDesign.swift'],'the shield\'s wash matches StillDesign.Colour.surface')
bricks=re.findall(r'Pair\(light: (0x[0-9A-F]{6}), dark: (0x[0-9A-F]{6})\)',shield.split('static let bricks',1)[1].split('\n',1)[0]) if 'static let bricks' in shield else []
check(len(bricks)==3 and all(f'c(0x{light[2:]}, 0x{dark[2:]})' in sources['BrickWallView.swift'] for light,dark in bricks),'the shield\'s bricks match the day scene\'s bricks')
# The brick-wall drawing is self-contained so an extension can compile it, so it repeats two app tokens.
for wall_token,app_token in (('brick','accent'),('canvas','paper')):
 pair=re.search(r'static let '+wall_token+r' = adaptive\(light: (0x[0-9A-F]{6}), dark: (0x[0-9A-F]{6})\)',sources['BrickWallView.swift'])
 check(bool(pair) and f'static let {app_token} = adaptive(light: {pair.group(1)}, dark: {pair.group(2)})' in sources['StillDesign.swift'],f'the brick wall\'s {wall_token} matches StillDesign.Colour.{app_token}')
# The drawing has no app model behind it: only SwiftUI, and StillCore for its plain state value.
check(re.findall(r'^import (\w+)',sources['BrickWallView.swift'],re.M)==['SwiftUI','StillCore'] and not re.search(r'StillDesign|AppModel|Lockdown|MediaFixture','\n'.join(line for line in sources['BrickWallView.swift'].splitlines() if not line.lstrip().startswith('//'))),'the brick-wall drawing depends on SwiftUI and its StillCore state only')
palette=body(sources['Views.swift'],'enum Palette')
check(bool(palette) and 'Color(' not in palette and palette.count('StillDesign.Colour.')==palette.count('static let'),'Palette only renames StillDesign tokens')

# The counts. docs/BRAND.md, "Layout": things that are right or wrong by counting, not by eye.
def lines():
 for name,text in sources.items():
  for number,line in enumerate(text.splitlines(),1):
   if not line.lstrip().startswith('//'): yield name,number,line
gap=re.compile(r'(?:spacing: *|\.padding\((?:\.[a-zA-Z]+, *|\[[^\]]*\], *)?|Spacer\(minLength: *)(\d+(?:\.\d+)?)')
# Optical spacing inside the reviewed mark, key drawings, status glyphs and wordmark is exempt.
optical = {name: '\n'.join(body(sources[name], 'struct '+component) for component in components)
           for name, components in {'StillDesign.swift': ('OpenBrickKeyFigure', 'StillSwitchMark'),
                                    'MediaHome.swift': ('MediaToneDot', 'MediaStatusPill')}.items()}
found=[f'{name}:{number}' for name,number,line in lines() for value in gap.findall(line)
       if float(value)%4 and line not in optical.get(name, '')
       and not (name == 'MediaHome.swift' and line.strip() == 'HStack(spacing: 10) {')]
check(not found,'spacing and padding stay on the 4 pt half-grid'+(f' (found at {", ".join(found[:6])})' if found else ''))
# The older root keeps its point sizes for the Mac window. Nothing else sets type by size.
chrome=body(sources['Views.swift'],'struct RootView')+body(sources['Views.swift'],'struct CompactScreen')
check(sum(text.count('.still(size:') for text in sources.values())==chrome.count('.still(size:'),'type comes from StillDesign.Typeface outside the older root')
none(r'withAnimation *\{|withAnimation\(\)|\.spring\(|interpolatingSpring|\.bouncy|\.snappy|easeIn\(','one motion curve, from StillDesign.Motion: no system default, springs or ease-in')
pressed=[line for name,number,line in lines() if re.search(r'\.animation\(.*[pP]ressed\)',line)]
check(bool(pressed) and all('Motion.press(' in line for line in pressed),'a press shows at once and fades on release')
# A height floor is only ever set on something you tap, and so is any size on a line that makes a button.
size=re.compile(r'(width|height|minHeight|minWidth): *(\d+(?:\.\d+)?)')
tapped=re.compile(r'\bButton\b|\bMenu\b|contentShape\(|onTapGesture')
found=[f'{name}:{number}' for name,number,line in lines() for frame in re.findall(r'\.frame\(([^)]*)\)',line) for side,value in size.findall(frame) if float(value)<44 and (side=='minHeight' or tapped.search(line))]
check(not found,'nothing you tap is under 44 pt'+(f' (found at {", ".join(found[:6])})' if found else ''))

# The voice. docs/BRAND.md, "Voice".
literal=re.compile(r'"((?:[^"\\\n]|\\.)*)"')
strings=[(name,number,found) for name,text in sources.items() for number,line in enumerate(text.splitlines(),1) if not line.lstrip().startswith('//') for found in literal.findall(line)]
# StillCore copy shown as-is on screen gets the same voice checks (docs/COPY.md lists where it lives).
for core_file in ('ProtectionCheck.swift',):
 core_text=(root/'Sources/StillCore'/core_file).read_text()
 strings+=[(core_file,number,found) for number,line in enumerate(core_text.splitlines(),1) if not line.lstrip().startswith('//') for found in literal.findall(line)]
def said(pattern,claim,flags=0):
 found=[f'{name}:{number}' for name,number,text in strings if re.search(pattern,text,flags)]
 check(not found,claim+(f' (found at {", ".join(found[:6])})' if found else ''))
said(r'[A-Za-z’\')]!(\s|$)','no exclamation marks in interface strings')
said(r'seamless|empower|journey|unlock your potential|ai-powered|military-grade',"none of the words the brand avoids",re.I)
said(r'\b[A-Z]{4,}\s+[A-Z]{4,}\b','no shouted phrases in interface strings')
said('[\U0001F000-\U0001FAFF\u2600-\u26FF\u2700-\u27BF]','no emoji in interface strings')

# The set-up screens. A restyle must not drop a gate, an identifier a test looks for, or a label the
# docs tell someone to tap.
views=sources['Views.swift'];onboarding=sources['Onboarding.swift']
for identifier in ('native-status','dns-status','dns-resolvers','dns-tailnet','dns-public','dns-sample-time','dns-last-drop','dns-check-now','lockdown-status','lockdown-authorize','lockdown-pick','lockdown-release','lockdown-apply','lockdown-partner','lockdown-drops-empty','lockdown-drops'):
 check(f'"{identifier}"' in views,f'accessibility identifier {identifier} is still set')
check('"browser-status"' in sources['BrowserView.swift'],'accessibility identifier browser-status is still set')
for call,what in (
 ('native.enable(policy: model.policy, pack: model.pack, using: model.physicalUnlock)','turning the filter on passes the key coordinator'),
 ('native.disable(using: model.physicalUnlock)','Disable OpenBrick asks for the key'),
 ('native.disable(remove: true, using: model.physicalUnlock)','Remove OpenBrick configuration asks for the key'),
 ('lockdown.applyLockdown(using: model.physicalUnlock)','applying the lock-down passes the key coordinator'),
 ('lockdown.releaseLockdown(using: model.physicalUnlock)','releasing the lock-down asks for the key'),
 ('await key.beginPairing()','making or replacing a key keeps the default protected state'),
 ('await model.pause()','pausing goes through the model, which asks for the key')):
 check(views.count(call)==1,what)
dialogs=[line for line in views.splitlines() if re.search(r'native\.enable\(|native\.disable\(remove: true|releaseLockdown\(',line)]
check(len(dialogs)==3 and all(line.lstrip().startswith('Button("') for line in dialogs) and views.count('.confirmationDialog(')>=3,'turning on, removing and releasing each sit behind a confirmation')
rollback=body(views,'var rollbackButtons: some View')
check(bool(rollback) and '.disabled(' not in rollback and 'native.disable(using:' in rollback and 'confirmRemoval = true' in rollback,'the two turn-off rows are never disabled, even while another operation runs')
checks=body(views,'var checkButtons: some View')
check(checks.count('.disabled(native.busy)')==checks.count('StillActionRow(')>0,'the check rows wait for a running operation')
check(re.search(r'Button\("Review activation…"\)[^\n]*\n[^\n]*\.disabled\(native\.busy\)',views) is not None,'Review activation waits for a running operation')
diagnostics=body(views,'var diagnosticsText: String')
check(bool(diagnostics) and 'token' not in diagnostics,'copied diagnostics never include the service token')
# While locked, adding is free and taking away needs the key (#136): the pickers stay open, and every
# save compares with what's saved through LockdownChange and puts back a choice that drops anything.
lockdown_src=sources['ScreenTimeLockdown.swift']
check(all(rule in lockdown_src for rule in (
    'LockdownChange.allowsChoice(from: saved.applicationTokens, to: selection.applicationTokens, locked: true)',
    'LockdownChange.allowsChoice(from: saved.categoryTokens, to: selection.categoryTokens, locked: true)',
    'LockdownChange.allowsChoice(from: saved.applicationTokens, to: mediaSelection.applicationTokens, locked: true)',
    'LockdownChange.allowsSwitch(from: state.limitAdultWebsites, to: limitAdultWebsites, locked: locked)',
    'LockdownChange.allowsSwitch(from: state.mediaGateEnabled, to: mediaGateEnabled, locked: locked)',
    'LockdownChange.allowsChoice(from: saved.webDomainTokens, to: selection.webDomainTokens, locked: true)',
    'LockdownChange.fitsShield(shieldedApps: selection.applicationTokens.union(mediaSelection.applicationTokens).count)'))
    and '.disabled(input.locked && websitesOn)' in sources['ProtectionScreen.swift']
    # X and Instagram (settings › advanced) is the only Release door to the media gate since IA-2 step 2b.
    and '.disabled((locked && gateOn) || (!fixtureLaunch && !canChange))' in sources['SettingsScreens.swift']
    # Re-applying goes through the gate's own path, so it can't open a window without its re-locks.
    and 'reapplyGate(state, countRelock: false)' in body(lockdown_src,'func reapplyLockdown(')
    and '(lockdown.locked && lockdown.limitAdultWebsites)' in views and '(lockdown.locked && lockdown.mediaGateEnabled)' in views,
    'while locked, the pickers and switches only add; taking away needs the key')
check('.disabled(step == 1 && !model.physicalUnlock.configured)' in onboarding,'first run cannot pass the key step without a paired key')
check('QRScannerView { value, source in' in body(views,'struct PhysicalKeyCard') and 'model.handleUnlockURL(url, from: source)' in body(views,'struct PhysicalKeyCard') and 'QRScannerView { value, source in' in body(views,'struct PhysicalUnlockPrompt') and 'key.handle(url: url, from: source)' in body(views,'struct PhysicalUnlockPrompt'),'both QR scanners hand the code and its reader source to the key coordinator')
# a key link another app opens is never the key. Only NFCKeyReader emits
# .nfcReader, only QRScannerView/QRScannerController emits .camera, and the single .onOpenURL emits
# .openedLink. No other external URL entry point exists, and no call site invents a source.
def strip_comments(text):
 # Drops // and /* */ comments but never anything inside a string literal ("...", """...""" and
 # raw #"..."#), so a URL in a string can't hide code. An unterminated comment or string fails the
 # check rather than silently dropping the rest of the file.
 out=[];i=0;n=len(text)
 while i<n:
  m=re.match(r'(#*)("""|")',text[i:])
  if m:
   hashes,quote=m.group(1),m.group(2)
   close=quote+hashes
   j=i+len(m.group(0))
   while True:
    k=text.find(close,j)
    if k<0: raise SystemExit('check-ui-copy: unterminated string literal; refusing to guess')
    if not hashes and quote=='"':
     # A backslash escapes the next character in an ordinary string.
     back=0;q=k-1
     while q>=j and text[q]=='\\': back+=1;q-=1
     if back%2: j=k+1; continue
     if '\n' in text[i:k]: raise SystemExit('check-ui-copy: string literal crosses a line; refusing to guess')
    break
   out.append(text[i:k+len(close)]); i=k+len(close); continue
  if text.startswith('//',i):
   j=text.find('\n',i); i=n if j<0 else j; continue
  if text.startswith('/*',i):
   j=text.find('*/',i+2)
   if j<0: raise SystemExit('check-ui-copy: unterminated /* comment; refusing to guess')
   i=j+2; continue
  out.append(text[i]); i+=1
 return ''.join(out)
all_app_files=sorted((root/'Sources/StillApp').rglob('*.swift'))+sorted((root/'Native').rglob('*.swift'))
all_app_code='\n'.join(strip_comments(p.read_text()) for p in all_app_files)
views_code=strip_comments(views)
phys_key_code=strip_comments(sources['PhysicalKey.swift'])
check(all_app_code.count('.onOpenURL')==1 and '.onOpenURL { key.handle(url: $0, from: .openedLink) }' in views_code,'exactly one .onOpenURL exists and it hands links over as .openedLink')
# The night tag (build 8) is an App Intent that only asks for Tighten now: never a key request or approval.
# App Intents (build 8's StartNightIntent, W3's OpenTightenIntent) never reach the key: no perform() body
# names a key request, approval, link handling, release or early end. Comments are stripped first.
key_apis=('.request(','approval(','PhysicalUnlockCoordinator','.handle(','releaseLockdown','endEarly','allowAppDeletion','allowAppInstall')
def all_bodies(text,opening):
    out=[];start=0
    while True:
        i=text.find(opening,start)
        if i<0: return out
        b=body(text[i:],opening)
        out.append(b);start=i+max(len(b),1)
intent_files=[strip_comments(p.read_text()) for p in all_app_files if re.search(r'\b\w*Intent\b\s*[{,]',p.read_text()) and 'func perform(' in p.read_text()]
performs=[b for code in intent_files for b in all_bodies(code,'func perform(')]
night_entry=body(strip_comments(sources.get('NightTagIntent.swift','')),'final class NightTagEntry')
check(bool(performs) and all(b and not any(api in b for api in key_apis) for b in performs)
      and bool(night_entry) and not any(api in night_entry for api in key_apis),
      'every App Intent\'s perform() and NightTagEntry stay away from the key')
# The night request is read in one place only: the root's .onChange.
night_readers=[p.name for p in all_app_files if p.name!='NightTagIntent.swift' and ('NightTagEntry' in strip_comments(p.read_text()) or 'nightTag.request' in strip_comments(p.read_text()))]
check(night_readers==['Views.swift'] and strip_comments(views).count('nightTag.request')==2,
      'the night request is read only by the root view\'s one .onChange')
# The night tag's consumer in the root view only starts tonight's set, through Tighten now's checks.
night_consumer=body(views_code,'.onChange(of: nightTag.request')
start_night=body(strip_comments(sources['Tighten.swift']),'func startNight(')
start_night=start_night[start_night.find('{'):] if start_night else ''  # the body, not its signature
check('model.tighten.startNight(key: key)' in night_consumer and 'nightTag.consume()' in night_consumer
      and not any(api in night_consumer for api in key_apis)
      and 'tighten(preset, for: NightTag.length, key: key)' in start_night and not any(api in start_night for api in key_apis),
      'the night tag only starts tonight\'s set, through Tighten now, and never touches the key')
check(not re.search(r'\b(onContinueUserActivity|openURLContexts|handlesExternalEvents|UIApplicationDelegateAdaptor|NSApplicationDelegateAdaptor|NSAppleEventManager)\b|func application\(_[^)]*\bopen\b|func scene\([^)]*\bcontinue\b',all_app_code),'no other external URL or user-activity entry point exists')
check(len(re.findall(r'\.nfcReader\b',all_app_code))==1 and 'onURL?(url, .nfcReader)' in body(phys_key_code,'final class NFCKeyReader:'),'only NFCKeyReader produces .nfcReader')
check(len(re.findall(r'\.camera\b',all_app_code))==2 and 'onCode(value, .camera)' in body(phys_key_code,'final class QRScannerController:') and 'onCode(value, .camera)' in body(phys_key_code,'final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate'),'only QRScannerView produces .camera (iOS and macOS)')
# The photo key (docs/PHOTO-KEY.md): only its own match, in PhotoKeyScreens.swift, produces .photoKey,
# at its two match sites (the pairing test and the unlock sheet), each after PhotoKeyUnlock.match.
photo_code=strip_comments(sources.get('PhotoKeyScreens.swift',''))
check(len(re.findall(r'\.photoKey\b',all_app_code))==2 and len(re.findall(r'from:\s*\.photoKey\b',photo_code))==2
      and photo_code.count('PhotoKeyUnlock.match(')==2,'only the photo key\'s own two match sites produce .photoKey')
# Each of those comes after PhotoKeyUnlock.match in the same function, never before or without it.
def photo_key_after_match(code):
    sites=[m.start() for m in re.finditer(r'from:\s*\.photoKey\b',code)]
    for site in sites:
        start=code.rfind('func ',0,site)
        if start<0 or 'PhotoKeyUnlock.match(' not in code[start:site]: return False
    return bool(sites)
check(photo_key_after_match(photo_code),'each .photoKey comes after PhotoKeyUnlock.match in the same function')
# While the photo key is test-only it can only be the spare, and the main key can't be removed to
# leave a photo spare as the only key (docs/PHOTO-KEY.md, "Pairing").
offered_for=body(strip_comments(sources.get('PhotoKeyCamera.swift','')),'static func offered(for purpose')
spare_kind=body(phys_key_code,'private static func spareIsPhotoKey(in keys: PhysicalKeySet) -> Bool?')
check(re.search(r'\{\s*offered\s*&&\s*purpose == \.spare\s*\}',offered_for) is not None and 'PhotoKeyAvailability.offered(for: purpose)' in photo_code
      and phys_key_code.count('if slot == .primary, refusesPhotoSpareRemoval(')==2
      and 'guard let photoKeys = PhotoKeyVault.stored() else { return nil }' in spare_kind and 'spareIsPhotoKey = kind != false' in phys_key_code
      and re.search(r'case false\?: return false\s*case true\?:(?![^\n]*\breturn\b)[^\n]*\n\s*case nil:(?![^\n]*\breturn\b)[^\n]*\n\s*\}\s*return true',body(phys_key_code,'private func refusesPhotoSpareRemoval(')) is not None
      and sources['KeyScreens.swift'].count('if !key.spareIsPhotoKey {')==1 and sources['KeyRecovery.swift'].count('if !key.spareIsPhotoKey {')==1,
      'a photo key can only be the spare, and never left as the only key')
# The photo key's stored numbers stay on this iPhone, and nothing about it is logged.
photo_files={n:strip_comments(sources.get(n,'')) for n in ('PhotoKeyVault.swift','PhotoKeyCamera.swift','PhotoKeyScreens.swift')}
check('kSecAttrAccessibleWhenUnlockedThisDeviceOnly' in photo_files['PhotoKeyVault.swift'] and 'kSecAttrSynchronizable' not in photo_files['PhotoKeyVault.swift']
      and not any(re.search(r'\b(print|NSLog|os_log|Logger|debugPrint|dump)\s*\(',code) for code in photo_files.values()),
      'the photo key is stored on this device only and never logged')
check(len(re.findall(r'from:\s*\.openedLink\b',all_app_code))==1 and 'PhysicalKeyRead.' not in all_app_code and 'PhysicalKeyRead(' not in all_app_code,'only .onOpenURL passes .openedLink and no call site names PhysicalKeyRead directly')
handle_calls=[line.strip() for line in all_app_code.splitlines() if re.search(r'\b(?:handle\(url:|handleUnlockURL\()',line) and not re.match(r'\s*func\b',line)]
# Eight: two NFC buttons, three QR scanners, the URL handler (AppModel's forwarder is a func) and
# the photo key's two match sites.
check(len(handle_calls)==8 and all(re.search(r'from:\s*(source|\.openedLink|\.photoKey)\b',line) for line in handle_calls)
      and sum(bool(re.search(r'from:\s*\.photoKey\b',line)) for line in handle_calls)==2,'every key handle call passes the reader-bound source, .openedLink, or (photo key only) .photoKey')
for label in ('Read status','Probe URL filter','Probe Mac filter','Review activation…','Enable OpenBrick filtering','Disable OpenBrick','Remove OpenBrick configuration','Copy diagnostics'):
 check(f'"{label}"' in views,f'the label "{label}" is unchanged')

# What review found. One primary button per screen; targets 44 pt both ways; the key prompts
# scroll; a switch stays a switch; and each status sentence lands on the tone that is true of it.
design=sources['StillDesign.swift']
# The style hands its label to StillLinkLabel, which honours Button Shapes; the target lives there.
link=body(design,'struct StillLinkButtonStyle')+body(design,'private struct StillLinkLabel')
check('minWidth: 44' in link and 'minHeight: 44' in link,'a text link is a 44 pt target both ways, however short its word')
schedule=body(views,'struct ScheduleView')
check(re.search(r'LazyVGrid\(columns: \[GridItem\(\.adaptive\(minimum: 44\)[^\n]*\n\s*ForEach\(days',schedule) is not None and '.frame(minWidth: 44, minHeight: 44).contentShape(' in schedule,'weekday buttons wrap to a second line instead of shrinking under 44 pt')
check('.frame(minHeight: 44)' in body(views,'var sidebar: some View'),'sidebar rows are 44 pt tall')
check(onboarding.count('StillPrimaryButtonStyle()')==1 and re.search(r'Button\("Finish"\)[^\n]*\n\s*\.buttonStyle\(StillLinkButtonStyle\(\)\)',onboarding) is not None,'first run has one primary button a step: Continue, then Review activation, with Finish as a link')
quiet=[name for name in ('struct PhysicalKeyCard','struct DiagnosticsView','struct DNSProtectionPanel') if 'StillPrimaryButtonStyle' in body(views,name) or not body(views,name)]
check(not quiet and body(views,'struct NativeProtectionPanel').count('StillPrimaryButtonStyle()')==1,'Diagnostics keeps one primary button, Review activation, even while a key is being made')
for name,file in (('PhysicalUnlockPrompt','Views.swift'),('MediaUnlockPrompt','MediaKey.swift')):
 prompt=body(sources[file],'struct '+name)
 scrolled=body(prompt,'ScrollView {')
 if name == 'MediaUnlockPrompt':
  inset=body(prompt, '.safeAreaInset(edge: .bottom, spacing: 0)')
  # The open-sky prompt (redesign 5/7) speaks in the lowercase voice: "read NFC tag", "scan QR instead", "cancel".
  check(bool(scrolled) and all(part in inset for part in ('Button("read NFC tag")','ViewThatFits(in: .horizontal)', 'scanButton', 'cancelButton')) and all(part in prompt for part in ('private var scanButton:', 'Label("scan QR instead"', 'private var cancelButton:', 'Button("cancel")')),
        name+' scrolls its text above adaptive, reachable NFC, QR and Cancel actions')
 else:
  check(all(label in scrolled for label in ('Button("Read the NFC tag")','Button("Scan the QR code")','Button("Cancel"','minHeight: sheet.size.height')),name+' scrolls, so the NFC, QR and Cancel actions stay reachable at the largest type sizes')
check('typeSize.isAccessibilitySize ? [.large] : [.medium, .large]' in body(sources['MediaKey.swift'],'struct MediaUnlockPrompt'),'the media key prompt opens full height at accessibility sizes')
toggle=body(design,'struct StillToggleRow');style=body(design,'struct StillToggleStyle')
check(all(part in toggle for part in ('Toggle(label, isOn: $isOn)','.toggleStyle(StillToggleStyle())','.accessibilityRepresentation { Toggle(label, isOn: $isOn).toggleStyle(.switch) }')) and 'StillToggleRow(label: "Check daily while OpenBrick is open"' in views,'the daily-updates row is a Toggle, and the system switch to VoiceOver, Switch Control and the keyboard')
check(all(part in style for part in ('Button { configuration.isOn.toggle() }','Text(configuration.isOn ? "On" : "Off")','StillSwitchMark(isOn: configuration.isOn)','minHeight: StillDesign.Space.row')) and 'accessibilityHidden(true)' in body(design,'struct StillSwitchMark'),'a toggle row shows a switch and the word On or Off, and the whole row is the target')
none(r'accessibilityIdentifier\([^)\n]*\?\? *""\)','no view is given an empty accessibility identifier')
none(r'StillActionRow\(title: "(Done|Refresh|OK|Cancel)"\)','a row says what it does: no bare Done, Refresh or Cancel')
check('if !model.recoveryActive { StillKeyGlyph() }' in body(views,'struct PrivacyView'),'Pause for 5 minutes shows that it asks for the key')
# The filter's tone is read from the words of its status sentence (NativeProtectionPanel.tone), so
# every sentence NativeProtection can report is listed here with the tone that is true of it.
def worded(function):
 """The word rules of a tone function, in the order it tries them: (words, what it returns)."""
 return [(re.findall(r'"([^"]*)"',found[0] or found[1]),found[2]) for found in re.findall(r'if (?:\[(.*)\]\.contains\(where: text\.contains\)|text\.contains\((".*?")\)) \{ return (?:StillDesign\.Colour)?\.(\w+) \}',function)]
def lands(worded_rules,sentence,otherwise):
 return next((name for words,name in worded_rules if any(word in sentence.lower() for word in words)),otherwise)
rules=worded(body(views,'static func tone(_ status: String) -> Tone'))
def toned(status):
 return lands(rules,status,'unknown')
tones={
 'unknown':('Not checked yet.','Your rules changed. The filter hasn’t been checked since.','The key wasn’t given, so the filter was left as it was.'),
 'running':('The URL filter is running. It hasn’t been checked.','The Mac filter is on. It hasn’t been checked.'),
 'verified':('The URL filter passed its check. It covers apps that use Apple’s networking, not every app.','The Mac filter passed its check at \\(Date().formatted(date: .omitted, time: .shortened)).'),
 'off':('OpenBrick’s URL filter is off.','OpenBrick’s Mac filter is off.','OpenBrick’s filter is off.'),
 'notStarted':('The URL filter is turned on but not running. iOS starts it on first use, so run the check.','The filter was already saved, and it’s turned on but not running. Run the check first. If it doesn’t pass, use Disable OpenBrick, then turn it on again.'),
 'needsYou':('The URL filter didn’t pass its check.','The Mac filter didn’t pass its check.','Couldn’t read the filter’s status.','Couldn’t run the check.','Couldn’t turn the filter on. It stopped at \\(step).','Couldn’t change OpenBrick’s filter.','The filter needs a paired key first. Make a key and check it.','This build can’t turn the filter on. Use the signed protection build.','The filter’s settings didn’t save as asked. Read the status before you rely on it.','The URL filter needs iOS 26 or later.','Waiting for you to approve OpenBrick in System Settings.')}
model=sources['NativeProtection.swift'].split('struct NativeProtectionView')[0].splitlines()
reported=[]
for index,line in enumerate(model):
 if not re.search(r'\bstatus = ',line): continue
 here=literal.findall(line.split('status = ',1)[1].split('; detail')[0])
 reported+=here or [found for following in model[index+1:index+3] for found in literal.findall(following)]
listed={status:name for name,group in tones.items() for status in group}
check(len(rules)==5 and sorted(reported)==sorted(listed),'every status the filter can report is listed with its tone')
# Whatever the system puts in the sentence (a run state, a step, a time) must not move it to another tone.
wrong=[status for status,name in listed.items() for filled in ('','running','stopped','invalid','starting','stopping','saveToPreferences','preflight / policy compilation','3:40 pm') if toned(re.sub(r'\\\(.*\)',filled,status))!=name]
check(not wrong,'each status sentence lands on its tone: a passed check is on, turned off is off, and turned on but not running is quiet, like not read yet'+(f' (wrong: {wrong[0]})' if wrong else ''))
# Second review. The Mac has no NFC, so its key prompt leads with the QR; a missing category list
# is not a filter that is off; the other Diagnostics statements are sentences in the same voice;
# and a row that reports a state always says something.
prompt=body(views,'struct PhysicalUnlockPrompt')
check(prompt.count('StillPrimaryButtonStyle()')==2 and re.search(r'#if os\(iOS\) && canImport\(CoreNFC\)\s*Button\("Read the NFC tag"\)[^\n]*\n\s*\.buttonStyle\(StillPrimaryButtonStyle\(\)\)',prompt) is not None and re.search(r'Button\("Scan the QR code"\) \{ showScanner = true \}\s*#if os\(macOS\)\s*\.buttonStyle\(StillPrimaryButtonStyle\(\)\)\s*#else\s*\.buttonStyle\(StillLinkButtonStyle\(\)\)\s*#endif',prompt) is not None,'the key prompt has one primary button: the NFC tag on iPhone, the QR code on the Mac')
core=(root/'Sources/StillCore/Proxy.swift').read_text()
outside=r';(?=(?:[^"]*"[^"]*")*[^"]*$)'
statements=[found for name in ('DNSProtectionProbe.swift','AppModel.swift','SnapshotCapture.swift') for line in sources[name].splitlines() for rest in re.findall(r'\b(?:status|updateMessage|proxyStatus) = (.*)',line) for found in literal.findall(re.split(outside,rest)[0])]
states=re.findall(r'onState\?\("((?:[^"\\]|\\.)*)"\)',core)
loose=[found for found in statements+states if not re.fullmatch(r'[A-Z][^·;!]*[.…]',found)]
check(len(statements)>=19 and len(states)==3 and not loose,'the DNS check, the local proxy and the category list each report in a sentence, with no dots or semicolons between fragments'+(f' (found: {loose[0]})' if loose else ''))
check(sum(state.startswith('Listening') for state in states)==1 and 'state.hasPrefix("Listening")' in sources['AppModel.swift'],'the proxy\'s ready sentence still starts with the word the model reads to know it is running')
said(r'\b(one|two|three|four|five|six|seven|eight|nine|ten|fifteen|thirty) (seconds?|minutes?|hours?|days?)\b','times are written as figures',re.I)
cadence='every 5 minutes while openbrick is open'
check(cadence in sources['DNSProtectionProbe.swift'].lower() and cadence in body(views,'struct DNSProtectionPanel').lower(),'the DNS check gives its cadence in the same words in both places')
check('"Not run yet"' in sources['MediaSettings.swift'],'the Test the media filter row says Not run yet before its first run')
# "Protection check" names only the F3 screen. The media filter's own test is a different thing,
# so its Settings row has its own name.
check('navRow("Test the media filter", value:' in sources['MediaSettings.swift'] and not hits(r'navRow\("Protection check"'),'the media filter\'s own test is called Test the media filter in Settings, so Protection check means only the screen')
none(r'Row\(label: "[^"]*", value: [^\n]*\? [^\n]*: ""\)','a row that reports a state never shows an empty value')
headline=body(views,'struct OverviewHeadline')
check('Text("Your rules aren’t loaded.")' in headline and 'StillState(tone: NativeProtectionPanel.colour(tone), headline: filterSentence)' in headline and '? NativeProtectionPanel.colour(tone) :' not in headline and not hits(r'nothing is filtered'),'with no category list the overview says the rules aren\'t loaded and leaves the filter its own sentence and tone')
check('NativeProtectionPanel.tone(native.status)' in headline and '@ObservedObject var native: NativeProtection' in headline and all(f'case .{name}:' in headline for name in tones) and 'OverviewHeadline(rulesLoaded: model.rulesLoaded' in body(views,'struct OverviewView'),'the overview says where the rules and the filter each stand, and follows the filter as it changes')
# Third review. Turned on is not running, and neither is off; the state as the system spells it
# stays in the readout. Privacy looks for the rules before it says they run, as the overview does.
# The category list, Screen Time access and the NFC sheet each say what is true of them.
describe=body(sources['NativeProtection.swift'],'private func describeURLFilter')
order=[describe.find(part) for part in ('let enabled = ours && manager.isEnabled','let running = enabled && runState == .running','if running { status = "The URL filter is running.','else if enabled { status = "The URL filter is turned on but not running.','else { status = "OpenBrick’s URL filter is off." }','status: \\(runState) (raw \\(runState.rawValue))','return running')]
check(-1 not in order and order==sorted(order) and describe.count('status = ')==3,'the URL filter is running, turned on but not running, or off, and only running counts as running')
pending=[status for status in reported if 'turned on' in status]
check(len(pending)==2 and all(toned(status)=='notStarted' and not re.search(r'filtering|protected|is on\b',status) for status in pending) and 'case .notStarted: return StillDesign.Colour.quiet' in body(views,'static func colour(_ tone: Tone) -> Color'),'a filter that is turned on but hasn\'t started is quiet: not off, not on, and not said to be filtering')
raw=[status for status in reported if re.search(r'\\\((?!step\)|Date\(\)\.formatted)',status)]
check(not raw,'no status sentence carries a state as the system spells it'+(f' (found: {raw[0]})' if raw else ''))
privacy=body(views,'struct PrivacyView');availability=body(privacy,'static func rules(loaded: Bool, paused: Bool) -> Rules')
check('var rulesLoaded: Bool { pack != nil && engine != nil }' in sources['AppModel.swift'] and 'Self.rules(loaded: model.rulesLoaded, paused: model.recoveryActive)' in privacy and -1<availability.find('if !loaded { return .notLoaded }')<availability.find('return paused ? .paused : .running'),'Privacy looks for a category list and its engine before it says the rules run or are paused')
check(all(part in privacy for part in ('case .notLoaded: return "Your rules aren’t loaded."','case .notLoaded: return StillDesign.Colour.off','case .running: return "Local rules are running."','Text(headline).stillDisplay()','StillToneMark(colour: tone)','if rules == .notLoaded {')) and views.count('"Local rules are running."')==1 and 'Text("Your rules aren’t loaded.")' in headline,'with no category list Privacy says the rules aren\'t loaded, in the overview\'s words, and never that they run')
check('Button { if model.recoveryActive { model.resume() } else { Task { await model.pause() } } }' in privacy and privacy.count('.disabled(')==1,'Privacy still pauses with the key and resumes without it, whatever the headline says')
listing=body(views,'static func listTone(loaded: Bool, updating: Bool, message: String) -> Color')
messages={found for name in ('AppModel.swift','SnapshotCapture.swift') for line in sources[name].splitlines() for rest in re.findall(r'\bupdateMessage = (.*)',line) for found in literal.findall(re.split(outside,rest)[0])}
lists={'The built-in list is verified and works offline.':'ink','The list is up to date. The latest revision is verified.':'ink','A new list is installed. Your rules are unchanged.':'ink','The update failed. The last good list stays.':'attention','The update failed. The last good list stays. This is a simulation.':'attention'}
steps=[listing.find(part) for part in ('if !loaded { return StillDesign.Colour.off }','if updating { return StillDesign.Colour.quiet }','let text = message.lowercased()','return StillDesign.Colour.ink')]
check(messages==set(lists)|{'No trusted list is loaded, so your rules can’t be matched.','Checking the source over HTTPS…'} and -1 not in steps and steps==sorted(steps) and all(lands(worded(listing),message,'ink')==name for message,name in lists.items()) and 'Colour.on' not in listing and 'StillState(tone: Self.listTone(loaded: model.pack != nil, updating: model.updating, message: model.updateMessage), headline: model.updateMessage)' in body(views,'struct DiagnosticsView'),'the category list is ink when verified, off when missing, quiet while it checks, and needs you after a failed update')
access=worded(body(views,'static func accessTone(_ summary: String) -> Color'))
summaries={found for line in sources['ScreenTimeLockdown.swift'].splitlines() if 'authorizationSummary = ' in line for found in literal.findall(line)}
allowed={'OpenBrick hasn’t asked for Screen Time access yet.':'quiet','Screen Time access wasn’t allowed.':'attention','Lock-down needs an iPhone.':'quiet','Screen Time access is allowed.':'ink','Screen Time access isn’t allowed.':'attention','OpenBrick can’t tell if Screen Time access is allowed.':'quiet'}
check(summaries==set(allowed) and all(lands(access,summary,'quiet')==name for summary,name in allowed.items()) and 'StillState(tone: Self.accessTone(lockdown.authorizationSummary), headline: lockdown.authorizationSummary, detail: lockdown.statusDetail, identifier: "lockdown-status")' in body(views,'struct LockdownPanel'),'Screen Time access that isn\'t allowed needs you; allowed is ink; not asked or not known is quiet')
settings=sources['MediaSettings.swift']
check('value: model.lockdown.isApproved ? "Allowed" : "Not allowed"' in settings and 'tone: model.lockdown.isApproved ? nil : StillDesign.Colour.attention)' in settings and 'StillRow(label: label, value: value, tone: tone, accessory: "chevron.right")' in body(settings,'struct MediaNavRow'), 'the Screen Time row in settings shows Not allowed as a step that needs you')
sheet=sources['PhysicalKey.swift'];sheet=sheet[sheet.find('final class NFCKeyWriter'):]
spoken=[found for line in sheet.splitlines() for rest in re.findall(r'(?:\bmessage = |errorMessage: |alertMessage = )(.*)',line) for found in literal.findall(rest) if found]
stiff=[found for found in spoken if not re.fullmatch(r'[A-Z][^·;!]*\.',found) or re.search(r'\b(?:could|was|does|did|is|can) ?not\b|\bNFC key\b',found,re.I)]
check(len(spoken)==12 and not stiff,'the NFC sheet speaks in sentences, with contractions, and says what to do next'+(f' (found: {stiff[0]})' if stiff else ''))
# Fourth review. The same state gets the same advice; a good NFC read is not followed by a
# failure line; the set-up rows in settings tone what still needs you; the filter has one name;
# and the browser's two system buttons are full-height targets.
advice=[status for status in pending if 'already saved' in status]
check(len(advice)==1 and -1<advice[0].find('Run the check first')<advice[0].find('Disable OpenBrick'),'a saved filter that hasn\'t started is told to run the check before it is sent to Disable OpenBrick')
reader=body(sources['PhysicalKey.swift'],'final class NFCKeyReader')
order=[reader.find(part) for part in ('private var found = false','found = false\n        message = "Hold your paired NFC tag','self.message = self.found ? "" : "The tag wasn’t read. Try again."','found = true\n                    onURL?(url, .nfcReader)')]
check(-1 not in order and order==sorted(order) and reader.count('onURL?(url, .nfcReader)')==1,'the NFC reader only says the tag wasn\'t read when no key came off it')
setup=body(settings, 'var body: some View')
check(all(part in setup for part in ('tone: status.keyPaired(key.configured) ? nil : StillDesign.Colour.attention)', 'tone: status.runtime.certificate == .trusted ? nil : StillDesign.Colour.attention)', 'tone: status.check.hasRun && !status.check.passed ? StillDesign.Colour.attention : nil)', 'tone: model.lockdown.isApproved ? nil : StillDesign.Colour.attention)')) and setup.count('tone: ')==5 and 'Colour.on' not in setup and 'MediaNavRow(label: title, value: value, tone: tone)' in settings, 'every set-up row in settings shows a step that still needs you, and none claims more than its words')
# A saved platform preference is not evidence of traffic filtering.
platform_row=body(settings, 'private func platformRow')
check('Selected · not verified' in platform_row and '"Selected"' in platform_row and '"Not selected"' in platform_row and '"Filtered"' not in platform_row, 'saved platform choices are not presented as proof of filtering')
check(all(part in settings for part in ('if unavailable {', 'MediaStatusPill(tone: .off, text: "On-iPhone filter unavailable")', 'accessibilityIdentifier("media.settings.status")', 'if !unavailable {', 'switch currentMediaStatus.primary?.kind', 'MediaProtectionStatus.resolve(status.input(settings: settings, keyPaired: key.configured), now: status.now)')), 'settings reports unavailable filtering and derives actions from the current status')
naming=body(views,'static var filterName: String')
check('return "URL filter"' in naming and 'return "Mac filter"' in naming and 'var title: String { Self.filterName }' in views and 'var filter: String { NativeProtectionPanel.filterName }' in headline and 'StillRow(label: NativeProtectionPanel.filterName, value: native.status' in body(views,'struct NativeStatusSummary'),'the overview, its row and Diagnostics call the filter by one name')
none(r'[Ss]ystem filter','no screen calls the filter the system filter where its own status says URL filter or Mac filter')
browser=body(sources['BrowserView.swift'],'struct StillBrowserView')
check(browser.count('.buttonStyle(.bordered)')==2 and all(part in browser for part in ('label: { Text("Open").font(StillDesign.Typeface.label).frame(minHeight: 44) }','label: { Text("Review exceptions").font(StillDesign.Typeface.label).frame(minHeight: 44) }')),'the browser\'s Open and Review exceptions buttons are 44 pt tall')
capture=(root/'scripts/capture-simulator.py').read_text()
cases=re.search(r"^cases=\[(.*)\]$",capture,re.M)
screens=set(re.findall(r'\w+ = "([^"]+)"',body(sources['AppModel.swift'],'enum Screen')))
wanted=set(re.findall(r"\('([^']+)',",cases.group(1))) if cases else set()
check(bool(wanted) and wanted<=screens,'every screen the capture script opens still has that name')
# The docs name these controls. If one is renamed, the walkthrough goes stale.
walkthrough=(root/'docs/PHONE-LOCAL-TEST.md').read_text()
named=set(re.findall(r'\*\*([^*]+)\*\*',walkthrough))
for label in ('Read status','Probe URL filter','Disable OpenBrick','Remove OpenBrick configuration'):
 check(label in named,f'docs/PHONE-LOCAL-TEST.md names "{label}" as the app does')
# The Screen Time passcode vault (PasscodeVault.swift, docs/SCREEN-TIME-PASSCODE-CHECK.md).
vault=sources.get('PasscodeVault.swift','')
keychain=body(vault,'struct KeychainPasscodeStore')
check(keychain.count('kSecAttrAccessibleWhenUnlockedThisDeviceOnly')==1 and keychain.count('kSecAttrSynchronizable as String: false')==2,'the Screen Time passcode stays in this device\'s Keychain and is never synced')
reveal=body(vault,'func reveal(using key: PhysicalUnlockCoordinator)')
check('key.approval(for: .revealScreenTimePasscode)' in reveal and 'reveal(approvedBy: approved' in reveal and vault.count('approvedBy:')==1,'showing the kept passcode needs the key, and the vault checks what the key approved')
section=body(vault,'struct PasscodeVaultSection')
check(section.count('vault.reveal(using: model.physicalUnlock)')==1 and re.search(r'StillActionRow\(title: "Show passcode…", needsKey: true\)',section) is not None,'the one row that shows the passcode is marked as needing the key')
check(vault.count('.digits')==1 and '.privacySensitive()' in body(vault,'private func codeRow'),'the passcode reaches the screen in one place, marked private')
none(r'\bprint\(|NSLog|os_log|Logger\(|\.debug\(|\.info\(','nothing in the passcode vault is logged',skip=tuple(n for n in sources if n!='PasscodeVault.swift'))
check(all(part in section for part in ('Forgot Passcode?','Apple Account','on purpose')),'the screen says plainly how to get back in without the key, and that it takes effort on purpose')
for identifier in ('passcode-make','passcode-done','passcode-reveal','passcode-replace','passcode-confirm','passcode-discard','passcode-hide','passcode-recovery'):
 check(f'"{identifier}"' in vault,f'accessibility identifier {identifier} is still set')
# Until the on-phone check has results, no screen may say a Screen Time passcode guards removing
# OpenBrick's access or turning Screen Time off. Recording results lifts this; the copy must match them.
evidence=(root/'docs/SCREEN-TIME-PASSCODE-CHECK.md').read_text()
if re.search(r'## Results\s+Not yet run\.',evidence):
 said(r'(?=.*passcode)(?=.*(remov|turn(s|ing)? (it |Screen Time )?off|switch(es|ing)? off|can’t turn|undo|harder))','no screen claims what a Screen Time passcode protects before the on-phone check has results',re.I)
print(f'\n{len(failures)} failed' if failures else '\nAll interface checks passed. This reads source; it does not build or render it.')
sys.exit(1 if failures else 0)
