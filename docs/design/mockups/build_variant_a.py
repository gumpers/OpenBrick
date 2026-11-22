#!/usr/bin/env python3
"""Generates docs/design/mockups/variant-a.html (self-contained). Not shipped; the HTML is the artefact.
Run: python3 docs/design/mockups/build_variant_a.py docs/design/mockups/variant-a.html
ONLY="home,key" limits the output to some groups when previewing."""
import sys
from pathlib import Path

OUT = Path(sys.argv[1])

# ---------- scene pieces (viewBox 0 0 350 168) ----------
BW, BH, G = 26, 12, 3
X0 = 104
def course(y, offset, fill_cycle, skip=()):
    rects = []
    if not offset:
        xs = [(X0 + i * (BW + G), BW) for i in range(5)]
    else:
        half = (BW - G) / 2
        xs = [(X0, half)] + [(X0 + half + G + i * (BW + G), BW) for i in range(4)] + [(X0 + half + G + 4 * (BW + G), half)]
    for i, (x, w) in enumerate(xs):
        if i in skip: continue
        rects.append(f'<rect x="{x:.1f}" y="{y}" width="{w:.1f}" height="{BH}" rx="2" fill="var({fill_cycle[i % len(fill_cycle)]})"/>')
    return ''.join(rects)

C1 = course(126, False, ['--b1', '--b2', '--b3'])
C2 = course(111, True, ['--b2', '--b3', '--b1'])
C3 = course(96, False, ['--b3', '--b1', '--b2'])
C3_GAP = course(96, False, ['--b3', '--b1', '--b2'], skip=(2,))
C4 = course(81, True, ['--bnew'])
LYING = '<rect x="268" y="138" width="26" height="12" rx="2" fill="var(--b1)" transform="rotate(-12 281 144)"/>'
PILE = ('<rect x="140" y="128" width="26" height="12" rx="2" fill="var(--b1)"/>'
        '<rect x="169" y="128" width="26" height="12" rx="2" fill="var(--b2)"/>'
        '<rect x="154" y="114" width="26" height="12" rx="2" fill="var(--b3)"/>'
        '<rect x="204" y="132" width="26" height="12" rx="2" fill="var(--b2)" transform="rotate(8 217 138)"/>')

def sky(kind):
    if kind == 'night':
        stars = ''.join(f'<rect x="{x}" y="{y}" width="2" height="2" fill="var(--star)"/>' for x, y in
                        [(30, 30), (64, 18), (110, 40), (150, 22), (196, 34), (232, 16), (60, 62), (178, 58), (330, 60), (318, 20)])
        return f'<rect width="350" height="168" fill="var(--nsky)"/>{stars}{MOON}'
    if kind == 'dawn':
        return ('<rect width="350" height="168" fill="var(--peach)"/>'
                '<circle cx="270" cy="110" r="30" fill="var(--sun)"/>' + CLOUD)
    return ('<rect width="350" height="168" fill="var(--sky)"/>'
            '<circle cx="290" cy="44" r="18" fill="var(--sun)"/>' + CLOUD)

CLOUD = ('<g fill="var(--cloud)"><circle cx="58" cy="52" r="13"/><circle cx="74" cy="44" r="16"/>'
         '<circle cx="92" cy="52" r="12"/><rect x="58" y="50" width="34" height="15" rx="7"/></g>')

def hills(night=False):
    h2, h1 = ('--nhill2', '--nhill1') if night else ('--hill2', '--hill1')
    return (f'<path d="M0 118 C 60 96 140 100 200 112 S 310 102 350 110 L350 168 L0 168 Z" fill="var({h2})"/>'
            f'<path d="M0 138 C 90 128 220 132 350 136 L350 168 L0 168 Z" fill="var({h1})"/>')

# Pixel moon, eyes closed (8x8, 4px cells) with a small pixel "z".
MOON_ROWS = ["..XXXX..", ".XXXXXX.", "XXXXXXXX", "XeeXXeeX", "XXXXXXXX", "XXXXXXXX", ".XXXXXX.", "..XXXX.."]
Z_ROWS = ["XXX", "..X", ".X.", "X..", "XXX"]
def pixel(rows, ox, oy, s, colours):
    out = []
    for r, row in enumerate(rows):
        for c, ch in enumerate(row):
            if ch in colours:
                out.append(f'<rect x="{ox + c * s}" y="{oy + r * s}" width="{s}" height="{s}" fill="var({colours[ch]})"/>')
    return ''.join(out)
MOON = ('<g class="pixel" shape-rendering="crispEdges">' + pixel(MOON_ROWS, 270, 26, 4, {'X': '--moon', 'e': '--moon-eye'})
        + pixel(Z_ROWS, 306, 14, 2, {'X': '--moon'}) + '</g>')

KEYTAG = ('<g transform="translate(286 92)"><line x1="0" y1="-26" x2="0" y2="-14" stroke="var(--ink2)" stroke-width="2"/>'
          '<circle cx="0" cy="-28" r="3" fill="none" stroke="var(--ink2)" stroke-width="2"/>'
          '<circle cx="0" cy="0" r="14" fill="var(--brick)"/><circle cx="0" cy="-8" r="3" fill="var(--canvas)"/>'
          '<circle cx="0" cy="3" r="6" fill="none" stroke="var(--canvas)" stroke-width="1.5" opacity=".8"/></g>')

def scene(kind='day', walls=(C1, C2, C3), extra='', label='', h=168):
    night = kind == 'night'
    body = sky(kind) + hills(night) + ''.join(walls) + extra
    return (f'<svg class="scene" viewBox="0 0 350 168" style="height:{h}px" role="img" aria-label="{label}">{body}</svg>')

# ---------- icons ----------
I = {
 'key': '<svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><circle cx="8" cy="12" r="4.2" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M12 12h9M18 12v3M21 12v2.5" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/></svg>',
 'chev': '<svg class="ic chev" viewBox="0 0 24 24" aria-hidden="true"><path d="M9 6l6 6-6 6" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>',
 'back': '<svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><path d="M15 5l-7 7 7 7" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>',
 'moon': '<svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><path d="M19 14.5A7.5 7.5 0 0 1 9.5 5a7.5 7.5 0 1 0 9.5 9.5z" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round"/></svg>',
 'lock': '<svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><rect x="5" y="10.5" width="14" height="10" rx="3" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M8.5 10.5V8a3.5 3.5 0 0 1 7 0v2.5" fill="none" stroke="currentColor" stroke-width="1.8"/></svg>',
 'check': '<svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>',
 'list': '<svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><path d="M9 7h11M9 12h11M9 17h11" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/><circle cx="5" cy="7" r="1.3" fill="currentColor"/><circle cx="5" cy="12" r="1.3" fill="currentColor"/><circle cx="5" cy="17" r="1.3" fill="currentColor"/></svg>',
 'gear': '<svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><path d="M4 8h9M17 8h3M4 16h3M11 16h9" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/><circle cx="15" cy="8" r="2.2" fill="none" stroke="currentColor" stroke-width="1.8"/><circle cx="9" cy="16" r="2.2" fill="none" stroke="currentColor" stroke-width="1.8"/></svg>',
 'calendar': '<svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><rect x="4" y="5.5" width="16" height="14" rx="3" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M4 10h16M9 3.5v4M15 3.5v4" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/></svg>',
 'plus': '<svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><path d="M12 5v14M5 12h14" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg>',
 'arrow': '<svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><path d="M5 12h13M13 6l6 6-6 6" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>',
}
KEYG = f'<span class="keyg" title="needs your key">{I["key"]}</span>'

MARK = ('<svg class="mark" viewBox="0 0 28 28" aria-hidden="true"><rect width="28" height="28" rx="8" fill="var(--brick)"/>'
        '<rect x="5" y="8" width="8.5" height="5" rx="1.2" fill="var(--canvas)"/><rect x="14.5" y="8" width="8.5" height="5" rx="1.2" fill="var(--canvas)"/>'
        '<rect x="5" y="15" width="3.75" height="5" rx="1.2" fill="var(--canvas)"/><rect x="9.75" y="15" width="8.5" height="5" rx="1.2" fill="var(--canvas)"/>'
        '<rect x="19.25" y="15" width="3.75" height="5" rx="1.2" fill="var(--canvas)"/></svg>')

BIGKEY = ('<svg class="bigkey" viewBox="0 0 120 120" aria-hidden="true"><circle cx="60" cy="18" r="9" fill="none" stroke="var(--ink2)" stroke-width="4"/>'
          '<rect x="57" y="24" width="6" height="18" fill="var(--ink2)"/><circle cx="60" cy="76" r="38" fill="var(--brick)"/>'
          '<circle cx="60" cy="52" r="7" fill="var(--wash)"/><path d="M48 74a12 12 0 0 1 24 0M42 74a18 18 0 0 1 36 0M54 74a6 6 0 0 1 12 0" fill="none" stroke="var(--canvas)" stroke-width="3" stroke-linecap="round" opacity=".85"/></svg>')

QR = '<svg class="qr" viewBox="0 0 7 7" aria-hidden="true" shape-rendering="crispEdges">' + ''.join(
    f'<rect x="{c}" y="{r}" width="1" height="1" fill="var(--ink)"/>' for r, row in enumerate(
        ["XXX.X.X", "X.X..XX", "XXX.X..", ".X.XX.X", "X.XX..X", "..X.XXX", "XX.X.XX"]) for c, ch in enumerate(row) if ch == 'X') + '</svg>'

SHIELDICON = ('<svg class="shieldicon" viewBox="0 0 64 40" aria-hidden="true" shape-rendering="crispEdges">'
              + pixel(["AABBCCDDEEFF", "AABBCCDDEEFF", "............", "GHHIIJJKKLLM", "GHHIIJJKKLLM", "............",
                       "AABBCCDDEEFF", "AABBCCDDEEFF"], 2, 4, 5,
                      {k: v for k, v in zip("ABCDEFGHIJKLM", ['--b1', '--b2', '--b3', '--b1', '--b2', '--b3', '--b2', '--b3', '--b1', '--b2', '--b3', '--b1', '--b2'])})
              + '</svg>')

def statusbar(t='9:41'):
    return (f'<div class="sb"><span class="mono">{t}</span><span class="sbi">'
            '<svg viewBox="0 0 18 12" aria-hidden="true"><rect x="0" y="8" width="3" height="4" rx="1"/><rect x="5" y="5" width="3" height="7" rx="1"/><rect x="10" y="2" width="3" height="10" rx="1"/><rect x="15" y="0" width="3" height="12" rx="1"/></svg>'
            '<svg viewBox="0 0 26 12" aria-hidden="true"><rect x=".5" y=".5" width="22" height="11" rx="3.5" fill="none" stroke="currentColor"/><rect x="2" y="2" width="17" height="8" rx="2"/><rect x="23.5" y="4" width="2" height="4" rx="1"/></svg>'
            '</span></div>')

def phone(cap, body, t='9:41', sheet='', state=''):
    return (f'<figure class="frame"><figcaption><b>{cap}</b>{(" · " + state) if state else ""}</figcaption>'
            f'<div class="phone">{statusbar(t)}<div class="scr">{body}</div>{sheet}</div></figure>')

def topbar():
    return (f'<div class="top"><div class="brand">{MARK}<span>openbrick</span></div>'
            f'<button class="iconbtn" aria-label="settings">{I["gear"]}</button></div>')

def navbar(title, right=''):
    return (f'<div class="nav"><button class="iconbtn" aria-label="back">{I["back"]}</button>'
            f'<span class="navt">{title}</span><span class="navr">{right}</span></div>')

def progress(n):
    segs = ''.join(f'<i class="{"on" if i < n else ""}"></i>' for i in range(4))
    return (f'<div class="prog"><button class="iconbtn sm" aria-label="back">{I["back"]}</button>'
            f'<div class="segs" aria-hidden="true">{segs}</div><span class="label">{n} of 4</span></div>')

def chip(kind, text):
    return f'<span class="chip {kind}"><i></i>{text}</span>'

def row(label, value='', icon='', chev=True, tone='', sub='', key=False, cls=''):
    ic = f'<span class="ri">{I[icon]}</span>' if icon else ''
    v = f'<span class="rv {tone}">{value}</span>' if value else ''
    s = f'<span class="rs">{sub}</span>' if sub else ''
    k = KEYG if key else ''
    return (f'<div class="row {cls}">{ic}<span class="rl"><span>{label}</span>{s}</span>{v}{k}'
            f'{I["chev"] if chev else ""}</div>')

def card(*rows, cls=''):
    return f'<div class="card {cls}">{"".join(rows)}</div>'

def toggle(on=True):
    return f'<span class="tg {"on" if on else ""}" role="switch" aria-checked="{str(on).lower()}"><i></i></span>'

# ---------- screens ----------
S = {}

S['welcome'] = phone('0 · welcome', f'''
{topbar().replace('<button class="iconbtn" aria-label="settings">' + I["gear"] + '</button>', '')}
<div class="band">{scene('dawn', walls=(PILE,), label='a small pile of bricks in a meadow at sunrise', h=140)}</div>
<h1 class="d">openbrick puts a brick in the way.</h1>
<p class="lede">you pick what to lock. a key you keep somewhere else is the only way to loosen it.</p>
<div class="cancant">
  <div><span class="label">it can</span><ul class="ticks">
    <li>lock the apps and sites you pick</li><li>stop them being deleted</li>
    <li>show your own words when you reach for one</li><li>tighten any time, no key needed</li></ul></div>
  <div><span class="label">it can't</span><ul class="dashes">
    <li>see what you look at. nothing leaves this phone.</li>
    <li>make it impossible. it makes it slow and on purpose.</li></ul></div>
</div>
<button class="btn primary">let's set it up</button>
<p class="note c">about 4 minutes. no account.</p>
''')

S['s1'] = phone('1 · why you’re here', f'''
{progress(1)}
<div class="band sm">{scene('day', walls=(C1,), label='the first row of a brick wall', h=120)}</div>
<h1 class="d">why you're here.</h1>
<p class="lede">write a line to future you. openbrick shows it when you reach for something you locked.</p>
<div class="field"><span class="typed">I want my evenings back.</span><span class="caret"></span><span class="count mono">256 left</span></div>
<span class="label">they'll see this</span>
<div class="mini-shield">{SHIELDICON}<b>I want my evenings back.</b><span>blocked because you asked it to be.</span></div>
<button class="btn primary">next</button>
<button class="btn tertiary">skip, i'll write it later</button>
''')

S['s2'] = phone('2 · allow Screen Time', f'''
{progress(2)}
<div class="band sm">{scene('day', walls=(C1, C2), label='two rows of a brick wall', h=120)}</div>
<h1 class="d">allow Screen Time.</h1>
<p class="lede">iOS asks once. openbrick uses it to lock apps and stop them being deleted. it never sees what you do in them.</p>
<span class="label">iOS will ask</span>
<div class="sysalert" aria-hidden="true"><b>“OpenBrick” would like to access Screen Time</b><span>providing access may allow it to see your activity data, restrict content and limit the usage of apps and websites.</span><div><em>Continue</em><em>Don’t Allow</em></div></div>
<p class="note">pick continue, then use your own passcode or Face ID.</p>
<button class="btn primary">allow Screen Time</button>
''')

S['s3'] = phone('3 · pick what to lock', f'''
{progress(3)}
<div class="band sm">{scene('day', walls=(C1, C2, C3_GAP), label='a brick wall, nearly done', h=120)}</div>
<h1 class="d">pick what should wait.</h1>
<p class="lede">apps and whole categories. adding more later is always free.</p>
{card(row('what’s locked', '3 apps, 1 category', icon='list'),
      f'<div class="row">{"<span class=ri>" + I["lock"] + "</span>"}<span class="rl"><span>block adult websites</span><span class="rs">Safari and in-app browsers</span></span>{toggle(True)}</div>')}
<span class="label">often picked</span>
<div class="chips"><span class="pchip sel">X</span><span class="pchip sel">Instagram</span><span class="pchip sel">Reddit</span><span class="pchip">browsers {I["plus"]}</span><span class="pchip">social {I["plus"]}</span></div>
<button class="btn primary">next</button>
''')

S['s4'] = phone('4 · make your key', f'''
{progress(4)}
<h1 class="d" style="margin-top:6px">make your key.</h1>
<p class="lede">a sticker or a printout. keep it somewhere you'd have to walk to.</p>
<div class="keyhero">{BIGKEY}<div><b>NFC tag</b><span>any writable NTAG sticker</span><span class="ok">{I["check"]} written and tested</span></div></div>
<div class="choice"><span class="opt sel">NFC tag</span><span class="opt">printed QR</span></div>
{card(row('spare key', 'add later', icon='plus', sub='keep it at a friend’s or in a drawer'),
      row('lost-key plan', 'off', icon='calendar', sub='a 72-hour wait, then a new key'))}
<button class="btn primary">next</button>
<p class="note c">Face ID can't stand in for your key. that's the point.</p>
''')

S['done'] = phone('done · ready to turn on', f'''
<div style="height:8px"></div>
<div class="band">{scene('day', walls=(C1, C2, C3), extra=KEYTAG, label='a finished brick wall in sunshine, a key hanging beside it')}</div>
<h1 class="d">you're all set.</h1>
<p class="lede">here's what you built.</p>
{card(row('3 apps, 1 category', 'and adult websites', icon='lock', chev=False),
      row('your key', 'NFC tag, tested', icon='key', chev=False),
      row('your reason', 'written', icon='check', chev=False))}
<button class="btn primary">turn on protection</button>
<p class="note c">free. turning it off will need your key.</p>
''')

S['home'] = phone('home', f'''
{topbar()}
<div class="band">{scene('day', walls=(C1, C2, C3), label='a complete brick wall under a blue sky')}</div>
{chip('ink', 'locked')}
<h1 class="d">all locked.</h1>
<p class="lede">3 apps, 1 category and adult websites. only your key loosens it.</p>
<button class="btn primary">{I["plus"]} tighten now</button>
<p class="note c">free, no key. ending early needs your key.</p>
{card(row('strict hours', '10:00 pm – 6:00 am', icon='moon'),
      row('your key', 'tag + spare', icon='key'),
      row('protection check', '7 of 9 closed', icon='check', tone='att'))}
''', state='protected')

S['home-step'] = phone('home', f'''
{topbar()}
<div class="band">{scene('day', walls=(C1, C2, C3_GAP), extra=LYING, label='a brick wall with one brick missing, lying in the grass')}</div>
{chip('att', 'needs you')}
<h1 class="d">one step left.</h1>
<p class="lede">make your key. it's the only thing that can loosen this.</p>
<button class="btn primary">make your key</button>
{card(row('Screen Time', 'allowed', icon='check', chev=False),
      row('what’s locked', '3 apps, 1 category', icon='lock'),
      row('your key', 'not made yet', icon='key', tone='att'),
      row('your reason', 'written', icon='check'))}
''', state='a step needed')

S['home-night'] = phone('home', f'''
{topbar()}
<div class="band">{scene('night', walls=(C1, C2, C3), label='the brick wall at night, with a small pixel moon asleep')}</div>
{chip('ink', 'strict hours')}
<h1 class="d">calls only until 6:00 am.</h1>
<p class="lede">strict hours started at 10:00 pm. everything else waits till morning.</p>
{card(row('strict hours', 'every night', icon='moon'),
      row('your key', 'tag + spare', icon='key'),
      row('protection check', '7 of 9 closed', icon='check', tone='att'))}
<button class="btn tertiary">end early {KEYG}</button>
''', t='11:14', state='during strict hours')

TIGHTEN_SHEET = f'''<div class="dim"></div><div class="sheet">
<div class="grab"></div>
<h2 class="t">tighten now</h2><p class="note" style="margin-top:2px">free, no key.</p>
<span class="label">what should wait</span>
<div class="radios">
 <div class="radio sel"><i></i><span><b>X and Instagram</b></span></div>
 <div class="radio"><i></i><span><b>browsers</b></span></div>
 <div class="radio"><i></i><span><b>all but essentials</b><em>phone, messages, maps stay</em></span></div>
 <div class="radio"><i></i><span><b>calls only</b></span></div>
</div>
<span class="label">for how long</span>
<div class="chips"><span class="pchip sel">1 hour</span><span class="pchip">4 hours</span><span class="pchip">until morning</span></div>
<button class="btn primary">tighten until <span class="mono">10:41 pm</span></button>
<p class="note c">ending early needs your key.</p>
</div>'''
S['tighten'] = phone('tighten now', f'''
{topbar()}
<div class="band">{scene('day', walls=(C1, C2, C3), label='brick wall')}</div>
{chip('ink', 'locked')}<h1 class="d">all locked.</h1>
''', t='9:41', sheet=TIGHTEN_SHEET, state='sheet from home')

S['tightened'] = phone('home', f'''
{topbar()}
<div class="band">{scene('day', walls=(C1, C2, C3, C4), label='the brick wall with an extra row of new bricks on top')}</div>
{chip('ink', 'tightened')}
<h1 class="d">X and Instagram wait until <span class="num">10:41 pm</span>.</h1>
<p class="lede">on top of everything already locked.</p>
<button class="btn secondary">tighten more</button>
{card(row('end early', '', icon='key', key=True),
      row('strict hours', '10:00 pm – 6:00 am', icon='moon'))}
''', state='after tightening')

S['strict'] = phone('strict hours', f'''
{navbar('strict hours')}
<div class="band sm">{scene('night', walls=(C1, C2, C3), label='the brick wall at night', h=110)}</div>
<h1 class="d sm">every night, <span class="num">10:00 pm – 6:00 am</span>.</h1>
{card(row('from', '<span class="mono">10:00 pm</span>', chev=False, key=True),
      row('to', '<span class="mono">6:00 am</span>', chev=False, key=True),
      row('days', 'every day', chev=False, key=True))}
<span class="label">what waits</span>
<div class="radios">
 <div class="radio"><i></i><span><b>X and Instagram</b></span></div>
 <div class="radio sel"><i></i><span><b>calls only</b><em>phone and messages stay</em></span></div>
</div>
<p class="note">adding hours is free. changing or removing them needs your key.</p>
<button class="btn tertiary">remove strict hours {KEYG}</button>
''', state='protection › strict hours')

S['key'] = phone('your key', f'''
{navbar('your key')}
<div class="keyhero big">{BIGKEY}<div><b>main key</b><span>NFC tag · paired 12 nov</span><span class="mono small">last used 3 days ago</span></div></div>
{card(row('spare key', 'printed QR', icon='key', sub='kept somewhere else'),
      row('add another key', '', icon='plus'))}
{card(row('lost-key plan', 'off', icon='calendar', sub='a 72-hour wait, then a new key. protection stays on.'),
      row('delete an app', '', icon='lock', key=True))}
<p class="note">removing a key needs a key. Face ID can't stand in for it.</p>
''', state='settings › your key')

PROMPT = f'''<div class="dim"></div><div class="sheet tall">
<div class="grab"></div>
<div class="pulse">{BIGKEY}</div>
<h2 class="t c">tap your key</h2>
<p class="lede c">to end strict hours early.</p>
<p class="note c">hold the tag near the top of your phone, or scan the QR.<br>Face ID can't stand in for it. that's the point.</p>
<button class="btn primary">read NFC tag</button>
<button class="btn secondary">scan QR</button>
<button class="btn tertiary">cancel</button>
</div>'''
S['prompt'] = phone('tap your key', f'''
{topbar()}
<div class="band">{scene('night', walls=(C1, C2, C3), label='brick wall at night')}</div>
''', t='11:14', sheet=PROMPT, state='any loosening action')

S['check'] = phone('protection check', f'''
{navbar('protection check')}
<p class="big num">7 of 9</p>
<h1 class="d sm" style="margin-top:0">gaps closed. 2 to go.</h1>
<p class="lede">each gap is a way round openbrick. close them while you feel strong.</p>
<span class="label">still open</span>
<div class="card">
 <div class="row gap"><span class="dot att"></span><span class="rl"><span>Screen Time passcode</span><span class="rs">not kept yet, so it could be changed</span></span><button class="mini">keep it</button></div>
 <div class="row gap"><span class="dot att"></span><span class="rl"><span>spare key</span><span class="rs">one lost tag would leave you stuck</span></span><button class="mini">add one</button></div>
</div>
<span class="label">closed</span>
<div class="card">
 {''.join(f'<div class="row slim"><span class="dot on"></span><span class="rl"><span>{x}</span></span><span class="rv on">closed</span></div>' for x in ['adult websites blocked', 'app deletion blocked', 'automatic date and time'])}
 <div class="row slim"><span class="rl"><span style="color:var(--ink2)">4 more closed</span></span>{I["chev"]}</div>
</div>
''', state='F3')

S['shield'] = phone('the shield', f'''
<div class="shield">
 {SHIELDICON}
 <b>I want my evenings back.</b>
 <span>blocked because you asked it to be.</span>
 <button class="btn primary">close</button>
</div>
''', state='Apple ShieldConfiguration: icon, title, subtitle, one button, colours')

S['settings'] = phone('settings', f'''
{navbar('settings')}
<span class="label">protection</span>
{card(row('what’s locked', '3 apps, 1 category', icon='lock'), row('adult websites', 'blocked', icon='check', key=True), row('strict hours', '10:00 pm – 6:00 am', icon='moon'), row('X and Instagram media', 'in testing', icon='list'))}
<span class="label">your key</span>
{card(row('keys', 'tag + spare', icon='key'), row('lost-key plan', 'off', icon='calendar'))}
<span class="label">you</span>
{card(row('your reason', 'I want my evenings…', icon='check'), row('look back', 'this week', icon='calendar'))}
{card(row('privacy'), row('what it can and can’t do'), row('about'))}
''', state='everything else lives here')

GROUPS = [
 ('onboarding', 'welcome, four numbered steps in Apple’s order (Screen Time → apps → key), then turn it on.', ['welcome', 's1', 's2', 's3', 's4', 'done']),
 ('home', 'the sky shows the state: day when locked, a missing brick when a step is left, night during strict hours, an extra row while tightened.', ['home', 'home-step', 'home-night', 'tightened']),
 ('tighten and strict hours', 'tightening is one sheet and always free. loosening anything shows the key glyph.', ['tighten', 'strict']),
 ('key', 'the key is the hero: big, brick-coloured, and the only way to loosen.', ['key', 'prompt']),
 ('protection check', 'open gaps first, each with one fix. a plain count, never a score.', ['check']),
 ('shield', 'within Apple’s limits. the title is the person’s own words, untouched.', ['shield']),
 ('settings', 'one place for everything else. developer tools are gone from the normal build.', ['settings']),
]

CSS = r'''
:root{--canvas:#FFFFFF;--wash:#F5F3EE;--hairline:#E6E2DA;--ink:#16161B;--ink2:#4A4852;--ink3:#6A6772;--pill:#EEECE6;--brick:#B0432A;
--on:#1C7347;--att:#8A5608;--off:#B12A1F;--sky:#DCE9FF;--cloud:#FFFFFF;--sun:#FFD98A;--peach:#FFE1CF;--hill2:#BFE3CB;--hill1:#D6F0DD;
--b1:#C2502F;--b2:#B0432A;--b3:#CF6243;--bnew:#EE9A7C;--nsky:#1C2542;--nhill2:#1A3328;--nhill1:#22402F;--moon:#F7E7B0;--moon-eye:#8C7A3E;--star:#F7E7B0;
--page:#F2F0EA;--round:ui-rounded,"SF Pro Rounded",-apple-system,system-ui,sans-serif;--text:-apple-system,"SF Pro Text",system-ui,sans-serif;--mono:ui-monospace,"SF Mono",Menlo,monospace}
body.dark{--canvas:#0F1117;--wash:#191C25;--hairline:#262A34;--ink:#F3F1EC;--ink2:#B7B4BF;--ink3:#8E8B97;--pill:#242833;--brick:#F0896B;
--on:#5FD39A;--att:#F2B65A;--off:#FF8A80;--sky:#3A5288;--cloud:#4A5A8C;--sun:#E8C77A;--peach:#4A3140;--hill2:#1F3A2E;--hill1:#274A39;
--b1:#A9472C;--b2:#964029;--b3:#B85A3E;--bnew:#C9775B;--nsky:#141B33;--nhill2:#15291F;--nhill1:#1B3427;--page:#08090C}
*{box-sizing:border-box}html,body{margin:0}
body{background:var(--page);color:var(--ink);font-family:var(--text);-webkit-font-smoothing:antialiased;padding:32px 24px 80px}
header.page{max-width:1240px;margin:0 auto 28px;display:flex;gap:24px;align-items:flex-start;justify-content:space-between;flex-wrap:wrap}
header.page h1{font:600 28px/1.15 var(--round);letter-spacing:-.02em;margin:0 0 8px}
header.page p{margin:0;color:var(--ink2);max-width:720px;font-size:16px;line-height:1.45}
.toggle{font:500 15px var(--text);background:var(--pill);color:var(--ink);border:0;border-radius:999px;min-height:44px;padding:0 18px;cursor:pointer}
section.group{max-width:1240px;margin:0 auto 40px}
section.group>h2{font:600 22px var(--round);letter-spacing:-.01em;margin:0 0 4px}
section.group>p{margin:0 0 16px;color:var(--ink2)}
.frames{display:flex;flex-wrap:wrap;gap:28px}
figure.frame{margin:0}figcaption{font-size:13px;color:var(--ink3);margin:0 0 8px 6px}figcaption b{color:var(--ink);font-weight:600}
.phone{width:390px;height:844px;border-radius:48px;overflow:hidden;background:var(--canvas);border:1px solid var(--hairline);position:relative}
.sb{height:50px;display:flex;align-items:flex-end;justify-content:space-between;padding:0 30px 6px 40px;font:600 16px var(--text)}
.sbi{display:flex;gap:6px;align-items:center}.sbi svg{height:12px;fill:currentColor}
.scr{padding:0 20px;display:flex;flex-direction:column}
.num{font-variant-numeric:tabular-nums}
.mono{font-family:var(--mono);font-variant-numeric:tabular-nums;font-weight:500;letter-spacing:-.01em}
.top{display:flex;align-items:center;justify-content:space-between;height:56px}
.brand{display:flex;align-items:center;gap:9px;font:600 20px var(--round);letter-spacing:-.02em}
.mark{width:28px;height:28px}
.iconbtn{width:44px;height:44px;border-radius:999px;border:0;background:var(--pill);color:var(--ink);display:grid;place-items:center;padding:0}
.iconbtn.sm{width:40px;height:40px}
.ic{width:20px;height:20px;flex:none}
.nav{display:grid;grid-template-columns:44px 1fr 44px;align-items:center;height:56px;margin-bottom:8px}
.navt{text-align:center;font:600 17px var(--round)}
.band{border-radius:24px;overflow:hidden;margin:4px 0 18px}
.band.sm{margin:6px 0 14px}
.scene{display:block;width:100%}
h1.d{font:600 32px/1.08 var(--round);letter-spacing:-.025em;margin:6px 0 8px}
h1.d.sm{font-size:26px}
h2.t{font:600 22px/1.15 var(--round);letter-spacing:-.02em;margin:0}
.lede{font-size:17px;line-height:1.4;color:var(--ink2);margin:0 0 18px}
.note{font-size:15px;line-height:1.4;color:var(--ink2);margin:8px 0 0}
.c{text-align:center}
.small{font-size:13px}
.label{display:block;font:500 13px var(--round);color:var(--ink3);margin:16px 4px 8px}
.btn{display:flex;gap:8px;align-items:center;justify-content:center;width:100%;min-height:50px;border-radius:999px;border:0;font:500 17px var(--text);padding:0 20px;margin-top:8px;color:var(--ink)}
.btn.primary{background:var(--ink);color:var(--canvas)}
.btn.secondary{background:var(--pill)}
.btn.tertiary{background:transparent;min-height:44px}
.chip{align-self:flex-start;display:inline-flex;gap:7px;align-items:center;font:500 14px var(--round);padding:5px 12px 5px 10px;border-radius:999px;background:var(--wash)}
.chip i{width:9px;height:9px;border-radius:50%;background:var(--ink)}
.chip.att{color:var(--att)}.chip.att i{background:linear-gradient(90deg,var(--att) 50%,transparent 50%);border:1.5px solid var(--att)}
.card{background:var(--wash);border-radius:18px;overflow:hidden;margin-top:12px}
.row{display:flex;align-items:center;gap:12px;min-height:52px;padding:8px 14px 8px 16px;position:relative}
.row+.row::before{content:"";position:absolute;top:0;left:16px;right:0;border-top:1px solid var(--hairline)}
.row.slim{min-height:44px}
.ri{color:var(--ink2);display:flex}
.rl{flex:1;display:flex;flex-direction:column;font-size:17px;min-width:0}
.rs{font-size:13px;color:var(--ink3);margin-top:1px}
.rv{color:var(--ink2);font-size:15px;white-space:nowrap}.rv.att{color:var(--att)}.rv.on{color:var(--on)}
.chev{color:var(--ink3);width:16px;height:16px}
.keyg{display:inline-flex;color:var(--ink3)}.keyg .ic{width:17px;height:17px}
.tg{width:51px;height:31px;border-radius:999px;background:var(--hairline);position:relative;flex:none}
.tg i{position:absolute;top:2px;left:2px;width:27px;height:27px;border-radius:50%;background:#fff}
.tg.on{background:var(--ink)}.tg.on i{left:22px}
.cancant{display:grid;gap:10px;margin:0 0 6px}
.cancant>div{background:var(--wash);border-radius:18px;padding:2px 14px 12px}
.cancant .label{margin:12px 0 6px}
ul.ticks,ul.dashes{list-style:none;margin:0;padding:0;font-size:15px;line-height:1.35;color:var(--ink)}
ul li{padding-left:16px;position:relative;margin:0 0 6px}
ul.ticks li::before{content:"";position:absolute;left:1px;top:6px;width:7px;height:7px;border-radius:50%;background:var(--ink)}
ul.dashes li::before{content:"";position:absolute;left:1px;top:9px;width:8px;height:2px;background:var(--ink3)}
.prog{display:grid;grid-template-columns:40px 1fr auto;gap:12px;align-items:center;height:52px}
.prog .label{margin:0}
.segs{display:flex;gap:6px}.segs i{flex:1;height:6px;border-radius:999px;background:var(--hairline)}.segs i.on{background:var(--ink)}
.field{background:var(--wash);border-radius:18px;padding:16px;min-height:88px;position:relative;font-size:17px}
.caret{display:inline-block;width:2px;height:20px;background:var(--brick);vertical-align:-4px;margin-left:1px}
.count{position:absolute;right:14px;bottom:10px;font-size:13px;color:var(--ink3)}
.mini-shield{display:flex;flex-direction:column;align-items:center;gap:4px;text-align:center;border:1px solid var(--hairline);border-radius:18px;padding:14px;font-size:14px;color:var(--ink2)}
.mini-shield b{color:var(--ink);font:600 17px var(--text)}
.shieldicon{width:56px;height:36px}
.sysalert{background:var(--wash);border-radius:18px;padding:14px 16px 0;font-size:13px;color:var(--ink2);text-align:center;display:flex;flex-direction:column;gap:6px;opacity:.95}
.sysalert b{color:var(--ink);font-size:15px}.sysalert div{display:flex;border-top:1px solid var(--hairline);margin:6px -16px 0}
.sysalert em{flex:1;font-style:normal;padding:11px;color:var(--ink);font-weight:500}.sysalert em+em{border-left:1px solid var(--hairline)}
.chips{display:flex;flex-wrap:wrap;gap:8px}
.pchip{display:inline-flex;align-items:center;gap:4px;min-height:40px;padding:0 15px;border-radius:999px;background:var(--pill);font-size:15px}
.pchip .ic{width:15px;height:15px}
.pchip.sel{background:var(--ink);color:var(--canvas)}
.keyhero{display:flex;gap:16px;align-items:center;background:var(--wash);border-radius:22px;padding:14px 18px;margin:6px 0 10px}
.keyhero b{display:block;font:600 20px var(--round);letter-spacing:-.01em}
.keyhero span{display:flex;gap:4px;align-items:center;font-size:14px;color:var(--ink2);margin-top:2px}
.keyhero .ok{color:var(--ink);margin-top:8px}.keyhero .ok .ic{width:16px;height:16px}
.bigkey{width:92px;height:92px;flex:none}
.keyhero.big{flex-direction:column;text-align:center;padding:22px}.keyhero.big .bigkey{width:120px;height:120px}.keyhero.big span{justify-content:center}
.choice{display:flex;background:var(--pill);border-radius:999px;padding:4px}
.opt{flex:1;text-align:center;min-height:40px;line-height:40px;border-radius:999px;font-size:15px}
.opt.sel{background:var(--canvas);font-weight:500}
.dim{position:absolute;inset:0;background:rgba(10,10,14,.32)}
.sheet{position:absolute;left:0;right:0;bottom:0;background:var(--canvas);border-radius:28px 28px 0 0;padding:8px 20px 30px;display:flex;flex-direction:column}
.sheet.tall{top:220px}
.grab{width:36px;height:5px;border-radius:999px;background:var(--hairline);margin:0 auto 14px}
.radios{display:flex;flex-direction:column;gap:8px}
.radio{display:flex;gap:12px;align-items:center;min-height:52px;padding:8px 16px;border-radius:16px;background:var(--wash)}
.radio i{width:20px;height:20px;border-radius:50%;border:2px solid var(--ink3);flex:none}
.radio.sel{outline:2px solid var(--ink)}.radio.sel i{border:6px solid var(--ink)}
.radio span{display:flex;flex-direction:column}.radio b{font-weight:500;font-size:17px}.radio em{font-style:normal;font-size:13px;color:var(--ink3)}
.pulse{display:grid;place-items:center;margin:6px 0 10px}.pulse .bigkey{width:110px;height:110px}
@media (prefers-reduced-motion:no-preference){.pulse .bigkey{animation:pulse 1.2s ease-out 1}}
@keyframes pulse{50%{transform:scale(1.04)}}
p.big{font:600 56px/1 var(--round);margin:6px 0 4px;letter-spacing:-.04em}
.dot{width:10px;height:10px;border-radius:50%;flex:none}
.dot.on{background:var(--on)}
.dot.att{border:1.5px solid var(--att);background:linear-gradient(90deg,var(--att) 50%,transparent 50%)}
.mini{min-height:36px;border-radius:999px;border:0;background:var(--ink);color:var(--canvas);font:500 14px var(--text);padding:0 14px;white-space:nowrap}
.row.gap{min-height:64px}
.shield{position:absolute;inset:50px 0 0 0;background:var(--wash);display:flex;flex-direction:column;align-items:center;justify-content:center;gap:10px;padding:0 36px;text-align:center}
.shield .shieldicon{width:96px;height:60px;margin-bottom:10px}
.shield b{font:600 26px/1.2 var(--text);letter-spacing:-.01em}
.shield span{font-size:17px;color:var(--ink2)}
.shield .btn{position:absolute;left:36px;right:36px;bottom:60px;width:auto}
footer.page{max-width:1240px;margin:0 auto;color:var(--ink3);font-size:14px}
'''

def build():
    import os
    only=os.environ.get('ONLY')
    groups = ''.join(
        f'<section class="group"><h2>{name}</h2><p>{blurb}</p><div class="frames">{"".join(S[k] for k in keys)}</div></section>'
        for name, blurb, keys in GROUPS if not only or name in only.split(','))
    html = f'''<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>openbrick · variant A · open sky</title><style>{CSS}</style></head>
<body>
<header class="page"><div>
<h1>openbrick · variant A · open sky</h1>
<p>calm and scene-led. a white page with a small illustrated sky over a brick wall you built. the scene carries the state, so the words can stay short. rounded type, soft wash cards, ink pill buttons, and one pixel touch: a moon that sleeps through strict hours. a mockup at 390 pt, not a build; copy and palette from docs/design/DIRECTION.md.</p>
</div><button class="toggle" onclick="document.body.classList.toggle('dark')">light / dark</button></header>
{groups}
<footer class="page">sample data only. the reason text stands in for whatever the person writes. no font files, images or network requests.</footer>
<script>if(window.matchMedia&&matchMedia('(prefers-color-scheme: dark)').matches)document.body.classList.add('dark')</script>
</body></html>'''
    OUT.write_text(html)
    print(OUT, len(html))

build()
