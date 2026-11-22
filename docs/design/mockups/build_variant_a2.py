#!/usr/bin/env python3
"""Generates docs/design/mockups/variant-a2.html: variant A ("open sky"), second round.
Fewer words, richer scenes, every screen in the new information architecture, light and dark key screens.
Run: python3 docs/design/mockups/build_variant_a2.py docs/design/mockups/variant-a2.html
ONLY="home|key · light" limits the output to some groups when previewing. Not shipped; the HTML is the artefact."""
import os
import sys
from pathlib import Path

OUT = Path(sys.argv[1])

# ───────────────────────── scene (viewBox 0 0 350 190) ─────────────────────────
BW, BH, G = 28, 13, 3
X0 = 97                      # 5 bricks: 5*28 + 4*3 = 152 wide, 97..249
COURSE_Y = [136, 120, 104, 88]

def brick(x, y, w, fill, cls='', style=''):
    c = f' class="{cls}"' if cls else ''
    s = f' style="{style}"' if style else ''
    return (f'<g{c}{s}><rect x="{x:.1f}" y="{y}" width="{w:.1f}" height="{BH}" rx="2.2" fill="var({fill})"/>'
            f'<rect x="{x + 1:.1f}" y="{y + BH - 3}" width="{w - 2:.1f}" height="2.4" rx="1" fill="var(--bshade)"/>'
            f'<rect x="{x + 2:.1f}" y="{y + 1.4}" width="{max(w - 8, 3):.1f}" height="1.4" rx=".7" fill="var(--bhi)" opacity=".7"/></g>')

def course(n, skip=(), fills=None, cls='', delay0=0.0, lifted=None):
    y = COURSE_Y[n]
    offset = n % 2 == 1
    if not offset:
        xs = [(X0 + i * (BW + G), BW) for i in range(5)]
    else:
        half = (BW - G) / 2
        xs = [(X0, half)] + [(X0 + half + G + i * (BW + G), BW) for i in range(4)] + [(X0 + half + G + 4 * (BW + G), half)]
    fills = fills or ['--b1', '--b2', '--b3']
    out = []
    for i, (x, w) in enumerate(xs):
        if i in skip:
            continue
        style = f'animation-delay:{delay0 + i * 0.08 - 2.5:.2f}s' if cls else ''
        yy = y
        if lifted is not None and i == lifted:
            out.append(f'<g transform="translate(0 -9) rotate(-4 {x + w / 2:.1f} {y})">{brick(x, yy, w, fills[(i + n) % len(fills)])}</g>')
            continue
        out.append(brick(x, yy, w, fills[(i + n) % len(fills)], cls, style))
    return ''.join(out)

WALL = lambda n=3, **k: ''.join(course(i) for i in range(n))
SHADOW = '<ellipse cx="173" cy="150" rx="92" ry="4.5" fill="var(--wallshadow)"/>'
LYING = f'<g transform="rotate(-11 290 160)">{brick(276, 154, BW, "--b1")}</g>'
PILE = (f'{brick(128, 140, BW, "--b1")}{brick(159, 140, BW, "--b2")}{brick(143, 126, BW, "--b3")}'
        f'<g transform="rotate(9 220 150)">{brick(206, 142, BW, "--b2")}</g>')

def pixel(rows, ox, oy, s, colours, cls=''):
    out = []
    for r, row in enumerate(rows):
        for c, ch in enumerate(row):
            if ch in colours:
                out.append(f'<rect x="{ox + c * s:.1f}" y="{oy + r * s:.1f}" width="{s}" height="{s}" fill="var({colours[ch]})"/>')
    k = f' class="{cls}"' if cls else ''
    return f'<g{k} shape-rendering="crispEdges">{"".join(out)}</g>'

MOON = (pixel(["...XXXX...", "..XXXXXX..", ".XXXXXXXX.", "XXXXXXXXXX", "XXeeXXeeXX", "XXXXXXXXXX", "XXXXccXXXX", ".XXXXXXXX.", "..XXXXXX..", "...XXXX..."],
              266, 22, 3.2, {'X': '--moon', 'e': '--moon-eye', 'c': '--moon-cheek'})
        + pixel(["XXX", "..X", ".X.", "X..", "XXX"], 304, 12, 2, {'X': '--moon'}, 'zz')
        + pixel(["XX", ".X", "X.", "XX"], 314, 4, 1.6, {'X': '--moon'}, 'zz z2'))
BIRD = pixel(["..BB....", ".BBBBEK.", "BBBBBB..", ".WBBBB..", "..L..L.."], 214, 91.5, 2.4,
             {'B': '--bird', 'E': '--bird-eye', 'K': '--sun', 'W': '--bird-wing', 'L': '--bird-eye'}, 'bird')
HOURGLASS = pixel(["XXXXXXX", ".XSSSX.", "..XSX..", "...X...", "..XSX..", ".XSSSX.", "XXXXXXX"], 166, 58, 3,
                  {'X': '--glass', 'S': '--sand'}, 'glass')
FLOWERS = ''.join(f'<rect x="{x}" y="{y}" width="2.2" height="2.2" fill="var(--{c})"/>' for x, y, c in
                  [(40, 166, 'f1'), (64, 172, 'f2'), (292, 170, 'f1'), (318, 164, 'f2'), (262, 176, 'f2'), (24, 178, 'f1')])
TUFTS = ''.join(f'<path d="M{x} {y} l2 -6 l2 6 M{x + 4} {y} l2 -4 l1 4" stroke="var(--grass)" stroke-width="1.4" fill="none" stroke-linecap="round"/>'
                for x, y in [(54, 168), (88, 162), (258, 160), (300, 174), (140, 172), (196, 176)])
STARS = ''.join(f'<rect class="tw" style="animation-delay:{d}s" x="{x}" y="{y}" width="{s}" height="{s}" fill="var(--star)"/>' for x, y, s, d in
                [(28, 26, 2, 0), (60, 14, 1.5, .6), (104, 38, 2, 1.2), (146, 18, 1.5, .3), (192, 30, 2, .9), (226, 12, 1.5, 1.5),
                 (54, 60, 1.5, .4), (172, 56, 1.5, 1.1), (332, 58, 2, .7), (240, 48, 1.5, 0.2), (12, 48, 1.5, 1.3)])

def cloud(x, y, s=1.0, cls=''):
    k = f' class="{cls}"' if cls else ''
    return (f'<g{k} transform="translate({x} {y}) scale({s})"><rect x="-26" y="2" width="56" height="14" rx="7" fill="var(--cloudshade)"/>'
            f'<circle cx="-12" cy="2" r="11" fill="var(--cloud)"/><circle cx="6" cy="-4" r="14" fill="var(--cloud)"/>'
            f'<circle cx="21" cy="4" r="9" fill="var(--cloud)"/><rect x="-24" y="2" width="52" height="11" rx="5.5" fill="var(--cloud)"/></g>')

def scene(mood='day', walls='', extra='', label='', h=220, cls=''):
    sky = (f'<rect width="350" height="190" fill="var(--s1)"/><rect y="46" width="350" height="144" fill="var(--s2)"/>'
           f'<rect y="92" width="350" height="98" fill="var(--s3)"/>')
    if mood == 'night':
        sky += STARS + MOON
    elif mood == 'grey':
        sky += cloud(90, 52, 1.5) + cloud(250, 40, 1.8) + cloud(170, 76, 1.2)
    else:
        sx, sy = {'dawn': (268, 98), 'gold': (78, 70), 'lilac': (286, 70)}.get(mood, (284, 46))
        sky += (f'<circle cx="{sx}" cy="{sy}" r="30" fill="var(--halo)"/><circle cx="{sx}" cy="{sy}" r="18" fill="var(--sun)"/>'
                + cloud(72, 50, 1.0, 'drift') + cloud(196, 30, .7, 'drift d2'))
    land = ('<path d="M0 120 C 50 104 110 106 160 116 S 270 100 350 112 L350 190 L0 190 Z" fill="var(--h3)"/>'
            '<path d="M0 138 C 70 124 150 128 210 136 S 310 128 350 134 L350 190 L0 190 Z" fill="var(--h2)"/>'
            '<path d="M0 152 C 90 144 240 146 350 150 L350 190 L0 190 Z" fill="var(--h1)"/>' + TUFTS + FLOWERS)
    return (f'<svg class="scene {mood} {cls}" viewBox="0 0 350 190" style="height:{h}px" role="img" aria-label="{label}">'
            f'{sky}{land}<g transform="translate(173 150) scale(1.22) translate(-173 -150)">{SHADOW}{walls}{extra}</g></svg>')

# ───────────────────────── icons and figures ─────────────────────────
def ic(path, extra=''):
    return f'<svg class="ic" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">{path}</svg>'
I = {
 'key': ic('<circle cx="8" cy="12" r="4.2"/><path d="M12.2 12H21M18 12v3M21 12v2.4"/>'),
 'chev': '<svg class="ic chev" viewBox="0 0 24 24" aria-hidden="true"><path d="M9 6l6 6-6 6" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>',
 'back': ic('<path d="M15 5l-7 7 7 7"/>'),
 'moon': ic('<path d="M19 14.5A7.5 7.5 0 0 1 9.5 5a7.5 7.5 0 1 0 9.5 9.5z"/>'),
 'lock': ic('<rect x="5" y="10.5" width="14" height="10" rx="3"/><path d="M8.5 10.5V8a3.5 3.5 0 0 1 7 0v2.5"/>'),
 'check': ic('<path d="M5 12.5l4.5 4.5L19 7.5"/>'),
 'globe': ic('<circle cx="12" cy="12" r="8.5"/><path d="M3.5 12h17M12 3.5c3 3.2 3 13.8 0 17M12 3.5c-3 3.2-3 13.8 0 17"/>'),
 'sliders': ic('<path d="M4 8h9M17 8h3M4 16h3M11 16h9"/><circle cx="15" cy="8" r="2.2"/><circle cx="9" cy="16" r="2.2"/>'),
 'cal': ic('<rect x="4" y="5.5" width="16" height="14" rx="3"/><path d="M4 10h16M9 3.5v4M15 3.5v4"/>'),
 'plus': ic('<path d="M12 5v14M5 12h14"/>'),
 'bolt': ic('<path d="M13 3L5 13.5h6L10 21l8-10.5h-6z"/>'),
 'phone': ic('<path d="M6.5 4h3l1.5 4-2 1.2a10 10 0 0 0 5.8 5.8L16 13l4 1.5v3a2 2 0 0 1-2.2 2A15.5 15.5 0 0 1 4.5 6.2 2 2 0 0 1 6.5 4z"/>'),
 'eye': ic('<path d="M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12z"/><circle cx="12" cy="12" r="2.8"/>'),
 'trash': ic('<path d="M4.5 7h15M9.5 7V4.5h5V7M6.5 7l1 13h9l1-13"/>'),
 'wifi': ic('<path d="M3 9.5a13 13 0 0 1 18 0M6 12.8a8.5 8.5 0 0 1 12 0M9 16a4 4 0 0 1 6 0"/><circle cx="12" cy="19" r=".8" fill="currentColor"/>'),
 'info': ic('<circle cx="12" cy="12" r="8.5"/><path d="M12 11v5M12 8h.01"/>'),
 'qr': ic('<rect x="4" y="4" width="6" height="6" rx="1"/><rect x="14" y="4" width="6" height="6" rx="1"/><rect x="4" y="14" width="6" height="6" rx="1"/><path d="M14 14h2v2h-2zM18 18h2v2h-2zM14 18h2M18 14h2"/>'),
 'nfc': ic('<path d="M8 8a6 6 0 0 1 0 8M11.5 5.5a10 10 0 0 1 0 13M15 3a14 14 0 0 1 0 18"/>'),
 'hourglass': ic('<path d="M7 3.5h10M7 20.5h10M8 3.5c0 5 8 5 8 8.5s-8 3.5-8 8.5M16 3.5c0 5-8 5-8 8.5"/>'),
 'heart': ic('<path d="M12 20s-7.5-4.6-7.5-10A4.3 4.3 0 0 1 12 7.4 4.3 4.3 0 0 1 19.5 10c0 5.4-7.5 10-7.5 10z"/>'),
 'doc': ic('<path d="M7 3.5h7l4 4v13H7z"/><path d="M14 3.5v4h4"/>'),
}
KEYG = f'<span class="keyg" aria-label="needs your key">{I["key"]}</span>'

MARK = ('<svg class="mark" viewBox="0 0 28 28" aria-hidden="true"><rect width="28" height="28" rx="8.5" fill="var(--brick)"/>'
        '<rect x="5" y="8" width="8.5" height="5" rx="1.3" fill="var(--canvas)"/><rect x="14.5" y="8" width="8.5" height="5" rx="1.3" fill="var(--canvas)"/>'
        '<rect x="5" y="15" width="3.75" height="5" rx="1.3" fill="var(--canvas)"/><rect x="9.75" y="15" width="8.5" height="5" rx="1.3" fill="var(--canvas)"/>'
        '<rect x="19.25" y="15" width="3.75" height="5" rx="1.3" fill="var(--canvas)"/></svg>')

def keytag(size=120, cls='bigkey'):
    return (f'<svg class="{cls}" viewBox="0 0 120 132" style="width:{size}px;height:{size * 1.1:.0f}px" aria-hidden="true">'
            '<ellipse cx="60" cy="124" rx="30" ry="4" fill="var(--wallshadow)"/>'
            '<circle cx="60" cy="16" r="10" fill="none" stroke="var(--ring2)" stroke-width="5"/>'
            '<circle cx="60" cy="16" r="10" fill="none" stroke="var(--ring1)" stroke-width="2.4" stroke-dasharray="20 43"/>'
            '<rect x="56.5" y="24" width="7" height="20" rx="2" fill="var(--ring2)"/>'
            '<circle cx="60" cy="80" r="40" fill="var(--bshade-key)"/><circle cx="60" cy="77" r="40" fill="var(--brick)"/>'
            '<path d="M30 62a36 36 0 0 1 22-20" stroke="var(--keyshine)" stroke-width="5" stroke-linecap="round" fill="none"/>'
            '<circle cx="60" cy="52" r="7" fill="var(--canvas)"/>'
            '<path d="M48 84a12 12 0 0 1 24 0M42 84a18 18 0 0 1 36 0M54 84a6 6 0 0 1 12 0" fill="none" stroke="var(--canvas)" stroke-width="3" stroke-linecap="round" opacity=".9"/>'
            '</svg>')

QRCARD = ('<svg class="qrcard" viewBox="0 0 120 132" aria-hidden="true"><ellipse cx="60" cy="124" rx="34" ry="4" fill="var(--wallshadow)"/>'
          '<rect x="20" y="10" width="80" height="106" rx="10" fill="var(--paper)" stroke="var(--hairline)"/>'
          + pixel(["XXXX.X.XXXX", "X..X..XX..X", "X..X.X.X..X", "XXXX.X.XXXX", "....XX.....", "X.XX..XX.XX", ".X..XX..X..",
                   "XXXX..X.X.X", "X..X.XX..XX", "X..X..XX.X.", "XXXX.X..XXX"], 32, 22, 5.1, {'X': '--qrink'})
          + '<rect x="32" y="88" width="56" height="4" rx="2" fill="var(--brick)"/><rect x="40" y="97" width="40" height="3" rx="1.5" fill="var(--hairline)"/></svg>')

SHIELDICON = ('<svg class="shieldicon" viewBox="0 0 66 44" aria-hidden="true" shape-rendering="crispEdges">'
              + pixel(["AAAA.BBBB.CCCC", "AAAA.BBBB.CCCC", "..............", "DD.EEEE.FFFF.G", "DD.EEEE.FFFF.G", "..............",
                       "AAAA.BBBB.CCCC", "AAAA.BBBB.CCCC"], 0, 4, 4.7,
                      {'A': '--b1', 'B': '--b2', 'C': '--b3', 'D': '--b2', 'E': '--b3', 'F': '--b1', 'G': '--b3'})
              + '</svg>')

# ───────────────────────── layout helpers ─────────────────────────
def statusbar(t='9:41'):
    return (f'<div class="sb"><span>{t}</span><span class="sbi">'
            '<svg viewBox="0 0 18 12" aria-hidden="true"><rect x="0" y="8" width="3" height="4" rx="1"/><rect x="5" y="5" width="3" height="7" rx="1"/><rect x="10" y="2" width="3" height="10" rx="1"/><rect x="15" y="0" width="3" height="12" rx="1"/></svg>'
            '<svg viewBox="0 0 26 12" aria-hidden="true"><rect x=".5" y=".5" width="22" height="11" rx="3.5" fill="none" stroke="currentColor"/><rect x="2" y="2" width="17" height="8" rx="2"/><rect x="23.5" y="4" width="2" height="4" rx="1"/></svg>'
            '</span></div>')

def phone(cap, body, t='9:41', sheet='', state='', theme=''):
    th = f' {theme}' if theme else ''
    return (f'<figure class="frame"><figcaption><b>{cap}</b>{(" · " + state) if state else ""}</figcaption>'
            f'<div class="phone{th}">{statusbar(t)}<div class="scr">{body}</div>{sheet}<div class="homebar"></div></div></figure>')

def topbar(extra=''):
    return (f'<div class="top"><div class="brand">{MARK}<span>openbrick</span></div>{extra}'
            f'<button class="iconbtn" aria-label="settings">{I["sliders"]}</button></div>')

def navbar(title=''):
    return (f'<div class="nav"><button class="iconbtn" aria-label="back">{I["back"]}</button>'
            f'<span class="navt">{title}</span><span></span></div>')

def progress(n):
    segs = ''.join(f'<i class="{"on" if i < n else ""}"></i>' for i in range(4))
    return (f'<div class="prog"><button class="iconbtn" aria-label="back">{I["back"]}</button>'
            f'<div class="segs" role="progressbar" aria-label="step {n} of 4">{segs}</div><span class="count">{n}/4</span></div>')

def chip(kind, text, glyph=True):
    g = '<i></i>' if glyph else ''
    return f'<span class="chip {kind}">{g}{text}</span>'

def badge(icon, tint):
    return f'<span class="badge {tint}">{I[icon]}</span>'

def row(label, value='', icon='', tint='sky', chev=True, tone='', key=False, right='', cls=''):
    b = badge(icon, tint) if icon else ''
    v = f'<span class="rv {tone}">{value}</span>' if value else ''
    return (f'<div class="row {cls}">{b}<span class="rl">{label}</span>{v}{right}{KEYG if key else ""}'
            f'{I["chev"] if chev else ""}</div>')

def card(*rows, cls=''):
    return f'<div class="card {cls}">{"".join(rows)}</div>'

def toggle(on=True):
    return f'<span class="tg {"on" if on else ""}" role="switch" aria-checked="{str(on).lower()}"><i></i></span>'

def btn(text, kind='primary', key=False, icon=''):
    i = I[icon] if icon else ''
    return f'<button class="btn {kind}">{i}{text}{KEYG if key else ""}</button>'

def sheet(body, top=None, cls=''):
    t = f' style="top:{top}px"' if top else ''
    return f'<div class="dim"></div><div class="sheet {cls}"{t}><div class="grab"></div>{body}</div>'

HOME_BEHIND = lambda mood='day', walls=None: f'{topbar()}<div class="band">{scene(mood, walls if walls is not None else WALL(), label="")}</div>'

# ───────────────────────── screens ─────────────────────────
S = {}

# onboarding
S['welcome'] = phone('welcome', f'''
<div class="top"><div class="brand">{MARK}<span>openbrick</span></div></div>
<div class="band tall">{scene('dawn', PILE, label='a small pile of bricks in a meadow at sunrise', h=230)}</div>
<h1 class="d">put a brick in the way.</h1>
<p class="lede">only your key takes it out.</p>
<div class="cc"><span class="cl">{I["check"]}lock apps</span><span class="cl">{I["check"]}block adult sites</span><span class="cl">{I["check"]}stop deleting</span>
<span class="cl no">{I["eye"]}never sees your screen</span><span class="cl no">{I["info"]}not unbreakable</span></div>
<div class="push"></div>
{btn('start')}
<p class="fine">no account</p>
''', state='first launch')

S['s1'] = phone('1 · why', f'''
{progress(1)}
<div class="band">{scene('dawn', course(0, skip=(1, 2, 3, 4)), label='the first brick laid', h=200)}</div>
<h1 class="d">why are you here?</h1>
<p class="lede">future you will see this.</p>
<div class="field"><span>I want my evenings back.</span><span class="caret"></span></div>
<div class="mini-shield">{SHIELDICON}<b>I want my evenings back.</b><span>blocked, as you asked.</span></div>
<div class="push"></div>
{btn('next')}{btn('skip', 'tertiary')}
''', state='reason, with the shield it makes')

S['s2'] = phone('2 · Screen Time', f'''
{progress(2)}
<div class="band">{scene('day', course(0), label='one row of bricks', h=210)}</div>
<h1 class="d">allow Screen Time.</h1>
<p class="lede">iOS asks once.</p>
<div class="push"></div>
{btn('allow')}
''', state='before the system prompt')

S['s3'] = phone('3 · apps', f'''
{progress(3)}
<div class="band">{scene('day', course(0) + course(1), label='two rows of bricks', h=200)}</div>
<h1 class="d">what should wait?</h1>
{card(row('apps', '3 apps, 1 category', 'lock', 'sky'),
      row('adult websites', icon='globe', tint='mint', chev=False, right=toggle(True)))}
<div class="chips"><span class="pchip sel">X</span><span class="pchip sel">Instagram</span><span class="pchip sel">Reddit</span><span class="pchip">browsers</span></div>
<div class="push"></div>
{btn('next')}
''', state='apps chosen')

S['s4'] = phone('4 · key', f'''
{progress(4)}
<div class="keystage">{keytag(132)}<span class="okchip">{I["check"]}tested</span></div>
<h1 class="d">make your key.</h1>
<p class="lede">keep it somewhere far.</p>
<div class="seg"><span class="sel">{I["nfc"]}NFC tag</span><span>{I["qr"]}printed QR</span></div>
{card(row('lost key plan', '72 h wait', 'hourglass', 'lilac', chev=False, right=toggle(False)))}
<div class="push"></div>
{btn('lock it')}
''', state='tag written and tested')

FINISH_WALL = course(0) + course(1) + course(2, cls='drop', delay0=.2)
S['finish'] = phone('you’re protected', f'''
<div style="height:12px"></div>
<div class="band tall">{scene('day', FINISH_WALL, BIRD, label='the finished wall in sunshine, a small pixel bird on top', h=250)}</div>
{chip('ink', 'locked')}
<h1 class="d">you're protected.</h1>
<p class="lede">only your key loosens it.</p>
<div class="push"></div>
{btn('done')}
''', state='the last row drops in')

# home
S['home'] = phone('home', f'''
{topbar()}
<div class="band">{scene('day', WALL(), BIRD, label='a complete brick wall under a blue sky')}</div>
{chip('ink', 'locked')}
<h1 class="d">all locked.</h1>
{btn('tighten now', icon='bolt')}
{card(row('strict hours', '10 pm–6 am', 'moon', 'lilac'),
      row('key', 'tag + spare', 'key', 'butter'),
      row('check', '7 of 9', 'check', 'mint', tone='att'))}
''', state='protected')

S['home-step'] = phone('home', f'''
{topbar()}
<div class="band">{scene('day', course(0) + course(1) + course(2, skip=(2,)), LYING, label='the wall with one brick missing, lying in the grass')}</div>
{chip('att', '1 step left')}
<h1 class="d">make your key.</h1>
<p class="lede">it's the only way to loosen this.</p>
{btn('make key', icon='key')}
''', state='a step left')

S['home-night'] = phone('home', f'''
{topbar()}
<div class="band">{scene('night', WALL(), label='the wall at night under a sleeping pixel moon')}</div>
{chip('ink', 'strict hours')}
<h1 class="d">calls only till 6 am.</h1>
{card(row('strict hours', 'every night', 'moon', 'lilac'),
      row('end early', '', 'key', 'butter', key=True))}
''', t='11:14', state='strict hours, night')

S['home-tight'] = phone('home', f'''
{topbar()}
<div class="band">{scene('gold', WALL(4) if False else course(0) + course(1) + course(2) + course(3, fills=['--bnew']), label='the wall at golden hour with a fresh row on top')}</div>
{chip('ink', 'tightened')}
<h1 class="d">tightened till 10:41.</h1>
<p class="lede">X and Instagram.</p>
{btn('tighten more', 'secondary', icon='bolt')}
{card(row('end early', '', 'key', 'butter', key=True))}
''', t='9:43', state='tightened')

S['home-delete'] = phone('home', f'''
{topbar()}
<div class="band">{scene('day', course(0) + course(1) + course(2, lifted=2), HOURGLASS, label='one brick lifted out of the wall, a small hourglass above')}</div>
{chip('ink', 'delete window')}
<h1 class="d">delete apps till 9:56.</h1>
<p class="lede">everything else stays locked.</p>
{btn('close now', 'secondary')}
''', t='9:41', state='key-gated window to delete apps')

S['home-offline'] = phone('home', f'''
{topbar()}
<div class="banner">{I["wifi"]}offline. still protected.</div>
<div class="band">{scene('day', WALL(), label='complete wall')}</div>
{chip('ink', 'locked')}
<h1 class="d">all locked.</h1>
{btn('tighten now', icon='bolt')}
''', state='offline')

# tighten and strict hours
OPTIONS = [('X and Instagram', ''), ('browsers', ''), ('all but essentials', ''), ('calls only', '')]
def radios(sel, opts):
    return '<div class="radios">' + ''.join(
        f'<div class="radio {"sel" if i == sel else ""}"><i></i><b>{o}</b>{f"<em>{e}</em>" if e else ""}</div>' for i, (o, e) in enumerate(opts)) + '</div>'

S['tighten'] = phone('tighten now', HOME_BEHIND(), sheet=sheet(f'''
<div class="sheethead"><h2 class="t">tighten now</h2>{chip('free', 'free', glyph=False)}</div>
{radios(0, OPTIONS)}
<div class="chips eq"><span class="pchip sel">1 h</span><span class="pchip">4 h</span><span class="pchip">till 7 am</span></div>
{btn('tighten', icon='bolt')}
'''), state='picker')

S['tighten-active'] = phone('tighten now', HOME_BEHIND('gold', course(0) + course(1) + course(2) + course(3, fills=['--bnew'])), sheet=sheet(f'''
<div class="sheethead"><h2 class="t">tightened</h2><span class="tnum big2">till 10:41</span></div>
<p class="lede tight">X and Instagram.</p>
<span class="label">add more</span>
{radios(-1, OPTIONS[1:])}
{btn('tighten more', icon='bolt')}
{btn('end early', 'tertiary', key=True)}
'''), t='9:43', state='while active')

DAYS = ''.join(f'<span class="dd on">{d}</span>' for d in 'mtwtfss')
S['strict'] = phone('strict hours', f'''
{navbar()}
<div class="band">{scene('night', WALL(), label='the wall at night', h=120)}</div>
<h1 class="d">strict hours.</h1>
<div class="timecard"><div><span class="label0">from</span><b class="tnum">10:00 pm</b></div><span class="arrow">{I["chev"]}</span><div><span class="label0">to</span><b class="tnum">6:00 am</b></div></div>
<div class="days">{DAYS}</div>
<div class="seg"><span>X and Instagram</span><span class="sel">calls only</span></div>
<div class="push"></div>
{btn('remove', 'tertiary', key=True)}
''', state='every night, calls only')

S['calls'] = phone('strict hours', f'''{navbar()}<div class="band">{scene('night', WALL(), label='', h=120)}</div><h1 class="d">strict hours.</h1>''', sheet=sheet(f'''
<div class="callsfig">{badge('phone', 'mint')}</div>
<h2 class="t c">calls only</h2>
<p class="lede c tight">phone stays. everything else waits.</p>
{btn('use calls only')}
{btn('cancel', 'tertiary')}
'''), state='calls only preset')

# key (light and dark)
def key_screens(theme):
    k = {}
    k['paired'] = phone('your key', f'''
{navbar()}
<div class="keystage big">{keytag(150)}</div>
<h1 class="d c">your key.</h1>
<p class="lede c">NFC tag · since 12 nov</p>
{card(row('spare', 'printed QR', 'qr', 'butter'),
      row('lost key', 'off', 'hourglass', 'lilac'),
      row('delete an app', '', 'trash', 'peach', key=True))}
''', state='paired', theme=theme)
    k['spare'] = phone('add a spare', f'''
{navbar()}
<div class="keystage">{QRCARD}</div>
<h1 class="d">add a spare.</h1>
<p class="lede">either key works.</p>
<div class="seg"><span>{I["nfc"]}NFC tag</span><span class="sel">{I["qr"]}printed QR</span></div>
<div class="push"></div>
{btn('print spare', key=True)}
''', state='needs the key you have', theme=theme)
    k['lost'] = phone('lost key', f'''
{navbar()}
<div class="keystage glassstage"><svg viewBox="0 0 60 60" class="pxglass" aria-hidden="true">{pixel(["XXXXXXX", ".XSSSX.", "..XSX..", "...X...", "..X.X..", ".X.S.X.", "XXXXXXX"], 9.5, 9.5, 5.8, {"X": "--glass", "S": "--sand"})}</svg></div>
<h1 class="d">lost your key?</h1>
<p class="lede">wait 72 hours, then pair a new one.</p>
{card(row('protection stays on', '', 'lock', 'sky', chev=False), row('cancel any time', '', 'check', 'mint', chev=False))}
<div class="push"></div>
{btn('start the wait')}{btn('found it', 'tertiary')}
''', state='lost-key plan on', theme=theme)
    k['countdown'] = phone('lost key', f'''
{navbar()}
<div class="keystage glassstage"><svg viewBox="0 0 60 60" class="pxglass run" aria-hidden="true">{pixel(["XXXXXXX", ".X...X.", "..XSX..", "...S...", "..XSX..", ".XSSSX.", "XXXXXXX"], 9.5, 9.5, 5.8, {"X": "--glass", "S": "--sand"})}</svg></div>
<p class="bignum tnum">2 d 23 h</p>
<h1 class="d sm">until a new key.</h1>
<p class="lede">protection stays on.</p>
<div class="push"></div>
{btn('cancel the wait', 'secondary')}
''', state='recovery countdown', theme=theme)
    k['nfc'] = phone('tap your key', HOME_BEHIND('night'), t='11:14', theme=theme, state='NFC', sheet=sheet(f'''
<div class="nfcfig" aria-hidden="true"><div class="phonetop"></div><span class="rip r1"></span><span class="rip r2"></span><div class="tagmini">{keytag(84, 'minikey')}</div></div>
<h2 class="t c">hold your key near the top.</h2>
{btn('scan QR instead', 'secondary', icon='qr')}
{btn('cancel', 'tertiary')}
'''))
    k['qr'] = phone('tap your key', HOME_BEHIND('night'), t='11:14', theme=theme, state='QR', sheet=sheet(f'''
<div class="viewfinder" aria-hidden="true"><span class="vc tl"></span><span class="vc tr"></span><span class="vc bl"></span><span class="vc br"></span>{QRCARD}</div>
<h2 class="t c">point at your QR.</h2>
{btn('use NFC instead', 'secondary', icon='nfc')}
{btn('cancel', 'tertiary')}
'''))
    k['confirm'] = phone('loosening', HOME_BEHIND('night'), t='11:14', theme=theme, state='key required', sheet=sheet(f'''
<div class="confirmkey">{keytag(72, 'minikey')}</div>
<h2 class="t c">end strict hours early?</h2>
<p class="lede c tight">needs your key.</p>
{btn('use key', icon='key')}
{btn('keep them', 'tertiary')}
'''))
    return k

KL, KD = key_screens('light'), key_screens('dark')

S['check'] = phone('protection check', f'''
{navbar()}
<p class="bignum tnum">7 of 9</p>
<h1 class="d sm">gaps closed.</h1>
<span class="label">open</span>
{card(row('Screen Time passcode', '', 'lock', 'peach', chev=False, right='<button class="mini">keep it</button>', cls='att'),
      row('spare key', '', 'key', 'butter', chev=False, right=f'<button class="mini">add{KEYG}</button>', cls='att'))}
<span class="label">closed</span>
{card(row('adult websites', '', 'globe', 'mint', chev=False, right='<span class="dot on"></span>'),
      row('app deletion', '', 'trash', 'mint', chev=False, right='<span class="dot on"></span>'),
      row('5 more', '', '', chev=True, cls='quiet'))}
''', state='plain count, open first')

S['lookback'] = phone('look back', f'''
{navbar()}
<h1 class="d">this week.</h1>
<p class="lede tnum">11–17 nov</p>
{card(row('shields shown', '12', 'lock', 'sky', chev=False),
      row('tightened', '3 times', 'bolt', 'peach', chev=False),
      row('strict hours ran', '7 nights', 'moon', 'lilac', chev=False),
      row('key used', 'once', 'key', 'butter', chev=False))}
{card(row('gaps open', 'none', 'check', 'mint', chev=False))}
<div class="push"></div>
<p class="fine">{I["lock"]}stays on this phone</p>
''', state='weekly, on-device, no comparisons')

S['settings'] = phone('settings', f'''
{navbar('settings')}
{card(row('apps', '3 apps, 1 category', 'lock', 'sky'),
      row('adult websites', 'on', 'globe', 'mint', key=True),
      row('strict hours', '10 pm–6 am', 'moon', 'lilac'),
      row('X and Instagram media', 'testing', 'eye', 'peach'))}
{card(row('keys', 'tag + spare', 'key', 'butter'),
      row('lost key', 'off', 'hourglass', 'lilac'))}
{card(row('your reason', '', 'heart', 'peach'),
      row('look back', '', 'cal', 'sky'))}
{card(row('privacy', '', 'lock', 'mint'),
      row('about', '', 'info', 'sky'))}
''', state='everything else')

S['about'] = phone('about', f'''
{navbar()}
<div class="aboutmark">{MARK}</div>
<h1 class="d c">openbrick</h1>
<p class="lede c tnum">0.3</p>
{card(row('what it can’t do', '', 'info', 'sky'),
      row('privacy policy', '', 'doc', 'mint'),
      row('acknowledgements', '', 'heart', 'peach'))}
''', state='')

S['privacy'] = phone('privacy', f'''
{navbar()}
<h1 class="d">nothing leaves this phone.</h1>
{card(row('no account', '', 'check', 'mint', chev=False),
      row('no tracking', '', 'check', 'mint', chev=False),
      row('key in Keychain', '', 'key', 'butter', chev=False),
      row('reason stays here', '', 'heart', 'peach', chev=False))}
''', state='')

S['shield'] = phone('shield', f'''
<div class="shield">{SHIELDICON}<b>I want my evenings back.</b><span>blocked, as you asked.</span></div>
<div class="shieldbtn">{btn('close')}</div>
''', state='ShieldConfiguration: icon, title, subtitle, one button')
S['shield-dark'] = phone('shield', f'''
<div class="shield">{SHIELDICON}<b>I want my evenings back.</b><span>blocked, as you asked.</span></div>
<div class="shieldbtn">{btn('close')}</div>
''', state='dark', theme='dark')

S['empty'] = phone('home', f'''
{topbar()}
<div class="band">{scene('dawn', PILE, label='a pile of bricks, no wall yet')}</div>
{chip('att', 'nothing locked')}
<h1 class="d">pick what should wait.</h1>
{btn('choose apps', icon='plus')}
''', state='empty: no apps chosen')

S['error'] = phone('home', f'''
{topbar()}
<div class="band">{scene('grey', course(0) + course(1) + course(2, skip=(1, 3)), label='an overcast sky, two bricks gone from the wall')}</div>
{chip('att', 'needs you')}
<h1 class="d">Screen Time is off.</h1>
<p class="lede">allow it to relock.</p>
{btn('allow')}
''', state='error: access turned off in Settings')

S['wrongkey'] = phone('tap your key', HOME_BEHIND('night'), t='11:14', state='error: not a paired key', sheet=sheet(f'''
<div class="nfcfig err" aria-hidden="true"><div class="phonetop"></div><span class="xmark">{I["plus"]}</span></div>
<h2 class="t c">that's not your key.</h2>
{btn('try again')}
{btn('cancel', 'tertiary')}
'''))

MOTION = f'''
<div class="motion">
 <div class="mcard"><h3>between onboarding steps</h3><p>the scene stays put; the wall gains a row as each step finishes. content slides 24 pt and fades in 240 ms ease-out; the progress pill fills over the same time.</p><p class="rm">reduce motion: a 150 ms cross-fade. the new row is just there.</p></div>
 <div class="mcard"><h3>locking</h3><p>on <b>lock it</b>, the last row drops in: each brick falls 28 pt with a soft settle, 80 ms apart, 300 ms each. one light haptic when the last lands. then the bird hops on.</p><p class="rm">reduce motion: the row fades in at once; no bird hop; same haptic.</p>
  <div class="strip">{''.join(f'<div>{scene("day", course(0) + course(1) + course(2, skip=tuple(range(n, 5))), "", h=80)}</div>' for n in (0, 2, 4, 5))}</div></div>
 <div class="mcard"><h3>state changes</h3><p>day → night fades the sky over 600 ms at the start of strict hours. a tighten drops a fresh row; ending it lifts the row away.</p><p class="rm">reduce motion: instant swap.</p></div>
 <div class="mcard"><h3>tap your key</h3><p>two rings ripple from the top of the phone while waiting, twice, then stop. the tag nudges up 4 pt when read.</p><p class="rm">reduce motion: static rings.</p></div>
 <div class="mcard"><h3>small delights</h3><p>the moon's zz rise every few seconds. clouds drift 6 pt over a minute. stars twinkle at random. all hidden from VoiceOver.</p><p class="rm">reduce motion: all still.</p></div>
</div>'''

GROUPS = [
 ('onboarding', 'welcome, four steps in Apple’s order, then the wall finishes itself.', ['welcome', 's1', 's2', 's3', 's4', 'finish']),
 ('home', 'the sky is the state. one headline, at most one line.', ['home', 'home-step', 'home-night', 'home-tight', 'home-delete', 'home-offline']),
 ('tighten and strict hours', 'tightening is always free. the key glyph marks anything that loosens.', ['tighten', 'tighten-active', 'strict', 'calls']),
 ('key · light', '', None),
 ('key · dark', '', None),
 ('check, look back, settings', '', ['check', 'lookback', 'settings', 'about', 'privacy']),
 ('shield', 'Apple allows an icon, a title, a subtitle and one button. the title is the person’s own words.', ['shield', 'shield-dark']),
 ('empty and error', '', ['empty', 'error', 'wrongkey']),
 ('motion', 'restrained, and every effect has a reduce-motion fallback.', 'MOTION'),
]
KEYORDER = ['paired', 'spare', 'lost', 'countdown', 'nfc', 'qr', 'confirm']

CSS = r'''
:root,.phone.light{--canvas:#FFFFFF;--wash:#F5F3EE;--wash2:#EFECE5;--hairline:#E6E2DA;--ink:#16161B;--ink2:#4A4852;--ink3:#6A6772;--pill:#EEECE6;--brick:#B0432A;--paper:#FFFFFF;--qrink:#16161B;
--on:#1C7347;--att:#8A5608;--off:#B12A1F;--att-bg:#FBF0DC;--off-bg:#FBE4E1;
--t-sky:#DCE9FF;--t-mint:#D8F1E1;--t-lilac:#E9E1FF;--t-butter:#FFF0BF;--t-peach:#FFE1CF;--ti-sky:#2D5FB3;--ti-mint:#1C7347;--ti-lilac:#5B3FB8;--ti-butter:#7A5A06;--ti-peach:#A0441E;
--ring1:#C9C4BA;--ring2:#8D877C;--keyshine:#D97A5E;--bshade-key:#7E2F1D;--wallshadow:rgba(40,30,20,.16);
--b1:#C2502F;--b2:#B0432A;--b3:#CF6243;--bnew:#EE9A7C;--bshade:#8E3520;--bhi:#F0A487;
--bird:#56688F;--bird-wing:#3F4E70;--bird-eye:#16161B;--glass:#6A6772;--sand:#E2A93B;
--moon:#F7E7B0;--moon-eye:#8C7A3E;--moon-cheek:#EFB8A0;--star:#F7E7B0;--f1:#E8578A;--f2:#F2B33D;
--sheet:#FFFFFF;--page:#F2F0EA;--round:ui-rounded,"SF Pro Rounded",-apple-system,system-ui,sans-serif;--text:-apple-system,"SF Pro Text",system-ui,sans-serif}
body.dark,.phone.dark{--canvas:#0F1117;--wash:#191C25;--wash2:#20242E;--hairline:#262A34;--ink:#F3F1EC;--ink2:#B7B4BF;--ink3:#8E8B97;--pill:#242833;--brick:#F0896B;--paper:#F3F1EC;--qrink:#0F1117;
--on:#5FD39A;--att:#F2B65A;--off:#FF8A80;--att-bg:#3A2E16;--off-bg:#3D1E1C;
--t-sky:#1E2C4A;--t-mint:#173527;--t-lilac:#2B2542;--t-butter:#3A3218;--t-peach:#3D2619;--ti-sky:#9DBEFF;--ti-mint:#7FD9A8;--ti-lilac:#C2B0FF;--ti-butter:#F2D27A;--ti-peach:#F7A983;
--ring1:#5A5A66;--ring2:#9A98A4;--keyshine:#F6B19B;--bshade-key:#9A4A33;--wallshadow:rgba(0,0,0,.35);
--bshade:#6E2A19;--bhi:#E58E70;--bird:#8FA3CF;--bird-wing:#6C7FAB;--bird-eye:#0F1117;--glass:#B7B4BF;--sand:#E8B65A;--sheet:#191C25;--page:#08090C}
/* sky moods: light */
.scene.day{--s1:#BFD8FF;--s2:#D2E4FF;--s3:#E4EFFF;--sun:#FFD27A;--halo:#FFF0C9;--cloud:#FFFFFF;--cloudshade:#E3ECF9;--h3:#CBE6D7;--h2:#B4DCC2;--h1:#C9EAD3;--grass:#7DBB93}
.scene.dawn{--s1:#FFD4C2;--s2:#FFE2D2;--s3:#FFEFE4;--sun:#FFBE7A;--halo:#FFE3C4;--cloud:#FFF8F2;--cloudshade:#FBE3D6;--h3:#E2E6CC;--h2:#CFE2C0;--h1:#DCEDCF;--grass:#97BF8E}
.scene.gold{--s1:#FFC7A0;--s2:#FFD8BA;--s3:#FFE8D4;--sun:#FFAE52;--halo:#FFD9AE;--cloud:#FFF3E8;--cloudshade:#F8DCC8;--h3:#E4E0BC;--h2:#D2DFB2;--h1:#E0EBC4;--grass:#A3BE80}
.scene.grey{--s1:#CDD2DA;--s2:#D9DDE3;--s3:#E5E8EC;--cloud:#F1F2F4;--cloudshade:#C9CED6;--h3:#CFD8D2;--h2:#BCCCC2;--h1:#CCD9D0;--grass:#94A99C}
.scene.night{--s1:#111932;--s2:#172140;--s3:#1E2A4D;--h3:#1A2D33;--h2:#16282A;--h1:#1C3430;--grass:#2C4E42;--b1:#7A3E36;--b2:#6C362F;--b3:#864838;--bshade:#4A2520;--bhi:#9C5E4C;--f1:#6A3C58;--f2:#6E5A30}
/* sky moods: dark */
body.dark .phone:not(.light) .scene.day,.phone.dark .scene.day{--s1:#1F2F57;--s2:#283B69;--s3:#33497C;--sun:#E9C46A;--halo:#3E4E78;--cloud:#46578A;--cloudshade:#3A4A7C;--h3:#22403A;--h2:#1D3A2E;--h1:#25483A;--grass:#3B7055;--b1:#A9472C;--b2:#964029;--b3:#B85A3E}
body.dark .phone:not(.light) .scene.dawn,.phone.dark .scene.dawn{--s1:#2C2340;--s2:#3A2C4C;--s3:#4A3757;--sun:#E8A06A;--halo:#5A3F5A;--cloud:#5A4868;--cloudshade:#4A3A5A;--h3:#2C3A34;--h2:#26372E;--h1:#2E4437;--grass:#4A6E55;--b1:#A9472C;--b2:#964029;--b3:#B85A3E}
body.dark .phone:not(.light) .scene.gold,.phone.dark .scene.gold{--s1:#4A2C36;--s2:#5A3640;--s3:#6B434A;--sun:#E9A15A;--halo:#6E4A48;--cloud:#7A5858;--cloudshade:#664848;--h3:#3A3B2C;--h2:#323A28;--h1:#3B4630;--grass:#66764A;--b1:#A9472C;--b2:#964029;--b3:#B85A3E;--bnew:#C9775B}
body.dark .phone:not(.light) .scene.grey,.phone.dark .scene.grey{--s1:#1F232B;--s2:#272C35;--s3:#30353F;--cloud:#3C424D;--cloudshade:#323842;--h3:#26302B;--h2:#212A25;--h1:#29342E;--grass:#43574B;--b1:#A9472C;--b2:#964029;--b3:#B85A3E}
body.dark .phone:not(.light) .scene.night,.phone.dark .scene.night{--s1:#0A0F22;--s2:#0F1630;--s3:#141D3C}
*{box-sizing:border-box}html,body{margin:0}
body{background:var(--page);color:var(--ink);font-family:var(--text);-webkit-font-smoothing:antialiased;padding:36px 28px 90px}
header.page{max-width:1300px;margin:0 auto 32px;display:flex;gap:24px;align-items:flex-start;justify-content:space-between;flex-wrap:wrap}
header.page h1{font:600 30px/1.1 var(--round);letter-spacing:-.025em;margin:0 0 8px}
header.page p{margin:0;color:var(--ink2);max-width:760px;font-size:16px;line-height:1.5}
.toggle{font:500 15px var(--text);background:var(--pill);color:var(--ink);border:0;border-radius:999px;min-height:44px;padding:0 18px;cursor:pointer}
section.group{max-width:1300px;margin:0 auto 48px}
section.group>h2{font:600 22px var(--round);letter-spacing:-.015em;margin:0 0 4px}
section.group>p{margin:0 0 18px;color:var(--ink2)}
.frames{display:flex;flex-wrap:wrap;gap:30px}
figure.frame{margin:0}figcaption{font-size:13px;color:var(--ink3);margin:0 0 8px 8px}figcaption b{color:var(--ink);font-weight:600}
.phone{width:390px;height:844px;border-radius:52px;overflow:hidden;background:var(--canvas);color:var(--ink);outline:1px solid var(--hairline);position:relative}
.sb{height:54px;display:flex;align-items:flex-end;justify-content:space-between;padding:0 32px 8px 44px;font:600 16px var(--text)}
.sbi{display:flex;gap:6px;align-items:center}.sbi svg{height:12px;fill:currentColor}
.homebar{position:absolute;bottom:8px;left:50%;width:136px;height:5px;margin-left:-68px;border-radius:999px;background:var(--ink);opacity:.85}
.scr{position:absolute;top:54px;bottom:0;left:0;right:0;padding:0 22px 40px;display:flex;flex-direction:column}
.push{flex:1}
.tnum{font-variant-numeric:tabular-nums}
.top{display:flex;align-items:center;justify-content:space-between;height:56px;gap:8px}
.brand{display:flex;align-items:center;gap:9px;font:600 20px var(--round);letter-spacing:-.025em;flex:1}
.mark{width:28px;height:28px}
.iconbtn{width:44px;height:44px;border-radius:999px;border:0;background:var(--pill);color:var(--ink);display:grid;place-items:center;padding:0;flex:none}
.ic{width:20px;height:20px;flex:none}
.nav{display:grid;grid-template-columns:44px 1fr 44px;align-items:center;height:56px;margin-bottom:4px}
.navt{text-align:center;font:600 17px var(--round)}
.band{border-radius:28px;overflow:hidden;margin:6px 0 22px;flex:none}
.scene{display:block;width:100%}
h1.d{font:600 36px/1.04 var(--round);letter-spacing:-.032em;margin:0 0 10px}
h1.d.sm{font-size:30px}
h2.t{font:600 26px/1.1 var(--round);letter-spacing:-.025em;margin:0}
.lede{font-size:19px;line-height:1.35;color:var(--ink2);margin:0 0 22px;letter-spacing:-.01em}
.lede.tight{margin-bottom:16px}
.c{text-align:center}
.fine{display:flex;gap:6px;align-items:center;justify-content:center;font-size:15px;color:var(--ink3);margin:10px 0 0}
.fine .ic{width:16px;height:16px}
.label{display:block;font:600 13px var(--round);color:var(--ink3);margin:18px 6px 8px;letter-spacing:.01em}
.label0{display:block;font:600 13px var(--round);color:var(--ink3)}
.btn{display:flex;gap:8px;align-items:center;justify-content:center;width:100%;min-height:56px;border-radius:999px;border:0;font:600 17px var(--round);letter-spacing:-.01em;padding:0 22px;margin-top:10px;color:var(--ink);flex:none}
.btn .ic{width:19px;height:19px}
.btn.primary{background:var(--ink);color:var(--canvas)}
.btn.secondary{background:var(--pill)}
.btn.tertiary{background:transparent;min-height:48px;margin-top:2px;color:var(--ink2)}
.btn .keyg{color:inherit;opacity:.75}
.chip{align-self:flex-start;display:inline-flex;gap:7px;align-items:center;font:600 14px var(--round);padding:6px 13px 6px 11px;border-radius:999px;background:var(--wash);margin-bottom:12px;flex:none}
.chip i{width:9px;height:9px;border-radius:50%;background:var(--ink)}
.chip.att{color:var(--att);background:var(--att-bg)}.chip.att i{background:linear-gradient(90deg,var(--att) 50%,transparent 50%);box-shadow:inset 0 0 0 1.5px var(--att)}
.chip.off{color:var(--off);background:var(--off-bg)}.chip.off i{background:transparent;box-shadow:inset 0 0 0 2px var(--off)}
.chip.free{background:var(--t-mint);color:var(--ti-mint);margin:0}
.card{background:var(--wash);border-radius:22px;overflow:hidden;margin-top:14px;flex:none}
.row{display:flex;align-items:center;gap:12px;min-height:58px;padding:9px 14px 9px 12px;position:relative;font-size:17px}
.row+.row::before{content:"";position:absolute;top:0;left:56px;right:0;border-top:1px solid var(--hairline)}
.row.quiet .rl{color:var(--ink2)}
.badge{width:34px;height:34px;border-radius:11px;display:grid;place-items:center;flex:none}
.badge .ic{width:18px;height:18px}
.badge.sky{background:var(--t-sky);color:var(--ti-sky)}.badge.mint{background:var(--t-mint);color:var(--ti-mint)}.badge.lilac{background:var(--t-lilac);color:var(--ti-lilac)}
.badge.butter{background:var(--t-butter);color:var(--ti-butter)}.badge.peach{background:var(--t-peach);color:var(--ti-peach)}
.rl{flex:1;min-width:0}
.rv{color:var(--ink2);font-size:16px;white-space:nowrap;font-variant-numeric:tabular-nums}.rv.att{color:var(--att);font-weight:600}
.chev{color:var(--ink3);width:16px;height:16px}
.keyg{display:inline-flex;color:var(--ink3)}.keyg .ic{width:17px;height:17px}
.tg{width:51px;height:31px;border-radius:999px;background:var(--hairline);position:relative;flex:none}
.tg i{position:absolute;top:2px;left:2px;width:27px;height:27px;border-radius:50%;background:#fff;box-shadow:0 1px 2px rgba(0,0,0,.18)}
.tg.on{background:var(--ink)}.tg.on i{left:22px;background:var(--canvas)}
.cc{display:flex;flex-wrap:wrap;gap:8px}
.cl{display:inline-flex;align-items:center;gap:6px;font:500 15px var(--text);background:var(--wash);border-radius:999px;padding:8px 13px 8px 10px}
.cl .ic{width:16px;height:16px;color:var(--ink)}.cl.no .ic{color:var(--ink2)}
.fine.c{justify-content:center}
.prog{display:grid;grid-template-columns:44px 1fr 34px;gap:14px;align-items:center;height:56px;margin-bottom:6px}
.count{font:600 14px var(--round);color:var(--ink3);text-align:right;font-variant-numeric:tabular-nums}
.segs{display:flex;gap:6px}.segs i{flex:1;height:6px;border-radius:999px;background:var(--hairline);transition:background .24s}.segs i.on{background:var(--ink)}
.field{background:var(--wash);border-radius:22px;padding:18px;font-size:19px;min-height:64px}
.caret{display:inline-block;width:2px;height:22px;background:var(--brick);vertical-align:-4px;margin-left:2px;animation:blink 1.1s steps(1) infinite}
@keyframes blink{50%{opacity:0}}
.mini-shield{display:flex;flex-direction:column;align-items:center;gap:6px;text-align:center;border:1.5px dashed var(--hairline);border-radius:22px;padding:18px;margin-top:14px;font-size:15px;color:var(--ink2)}
.mini-shield b{color:var(--ink);font:600 18px var(--text)}
.shieldicon{width:58px;height:40px}
.chips{display:flex;flex-wrap:wrap;gap:8px;margin-top:14px}
.chips.eq .pchip{flex:1;justify-content:center}
.pchip{display:inline-flex;align-items:center;gap:4px;min-height:44px;padding:0 17px;border-radius:999px;background:var(--pill);font:500 16px var(--text)}
.pchip.sel{background:var(--ink);color:var(--canvas)}
.seg{display:flex;background:var(--pill);border-radius:999px;padding:4px;margin-top:4px;flex:none}
.seg span{flex:1;display:flex;gap:6px;align-items:center;justify-content:center;min-height:46px;border-radius:999px;font:500 16px var(--text);color:var(--ink2)}
.seg span .ic{width:18px;height:18px}
.seg span.sel{background:var(--canvas);color:var(--ink);font-weight:600;box-shadow:0 1px 3px rgba(0,0,0,.08)}
.keystage{display:grid;place-items:center;background:var(--wash);border-radius:28px;height:220px;margin:6px 0 22px;position:relative;flex:none}
.keystage.big{height:250px;background:var(--t-butter)}
.keystage .qrcard{width:120px;height:132px}
.glassstage{background:var(--t-lilac);height:190px}
.pxglass{width:96px;height:96px}
.okchip{position:absolute;bottom:16px;display:inline-flex;gap:6px;align-items:center;font:600 14px var(--round);color:var(--on);background:var(--canvas);border-radius:999px;padding:6px 12px}
.okchip .ic{width:16px;height:16px}
.dim{position:absolute;inset:0;background:rgba(8,8,12,.42)}
.sheet{position:absolute;left:8px;right:8px;bottom:8px;top:auto;background:var(--sheet);border-radius:40px;padding:10px 22px 26px;display:flex;flex-direction:column}
.grab{width:38px;height:5px;border-radius:999px;background:var(--hairline);margin:0 auto 16px;flex:none}
.sheethead{display:flex;justify-content:space-between;align-items:center;margin-bottom:16px}
.big2{font:600 20px var(--round);color:var(--ink2)}
.radios{display:flex;flex-direction:column;gap:8px}
.radio{display:flex;gap:12px;align-items:center;min-height:54px;padding:8px 16px;border-radius:18px;background:var(--wash)}
.radio i{width:22px;height:22px;border-radius:50%;box-shadow:inset 0 0 0 2px var(--ink3);flex:none}
.radio.sel{background:var(--wash2);box-shadow:inset 0 0 0 2px var(--ink)}.radio.sel i{box-shadow:inset 0 0 0 7px var(--ink)}
.phone.dark .sheet .radio,body.dark .phone:not(.light) .sheet .radio,.phone.dark .sheet .seg,body.dark .phone:not(.light) .sheet .btn.secondary,.phone.dark .sheet .btn.secondary{background:var(--wash2)}
.radio b{font-weight:500;font-size:17px}.radio em{font-style:normal;font-size:14px;color:var(--ink3);margin-left:auto}
.timecard{display:flex;align-items:center;justify-content:space-between;background:var(--t-lilac);border-radius:22px;padding:18px 20px;margin-top:4px}
.timecard b{display:block;font:600 28px var(--round);letter-spacing:-.02em}
.timecard .arrow{color:var(--ink3)}
.days{display:flex;justify-content:space-between;margin:14px 0}
.dd{width:42px;height:42px;border-radius:50%;display:grid;place-items:center;font:600 15px var(--round);background:var(--pill)}
.dd.on{background:var(--ink);color:var(--canvas)}
.callsfig{display:grid;place-items:center;margin:8px 0 12px}.callsfig .badge{width:64px;height:64px;border-radius:20px}.callsfig .ic{width:30px;height:30px}
.bignum{font:600 64px/1 var(--round);letter-spacing:-.045em;margin:10px 0 6px}
.mini{min-height:44px;display:inline-flex;align-items:center;gap:4px;border-radius:999px;border:0;background:var(--ink);color:var(--canvas);font:600 14px var(--round);padding:0 15px;white-space:nowrap}
.row.att .rl{font-weight:500}
.dot{width:10px;height:10px;border-radius:50%;flex:none}.dot.on{background:var(--on)}
.stats{display:grid;grid-template-columns:1fr 1fr;gap:10px}
.stat{background:var(--wash);border-radius:22px;padding:16px 18px}
.stat b{display:block;font:600 40px/1 var(--round);letter-spacing:-.03em}
.stat span{font-size:15px;color:var(--ink2)}
.aboutmark{display:grid;place-items:center;margin:40px 0 14px}.aboutmark .mark{width:84px;height:84px}
.shield{position:absolute;top:0;left:0;right:0;bottom:120px;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:12px;padding:0 34px;text-align:center}
.phone:has(.shield){background:var(--wash)}
.shield .shieldicon{width:104px;height:70px;margin-bottom:12px}
.shield b{font:600 28px/1.2 var(--text);letter-spacing:-.015em}
.shield span{font-size:18px;color:var(--ink2)}
.shieldbtn{position:absolute;left:34px;right:34px;bottom:56px}
.banner{display:flex;gap:8px;align-items:center;justify-content:center;font:600 14px var(--round);color:var(--ink2);background:var(--wash);border-radius:999px;padding:9px 14px;margin:2px 0 4px}
.banner .ic{width:16px;height:16px}
.nfcfig{position:relative;height:190px;display:grid;place-items:center;margin:4px 0 10px}
.phonetop{position:absolute;top:0;width:180px;height:70px;border-radius:0 0 34px 34px;background:var(--pill);box-shadow:inset 0 -2px 0 var(--hairline)}
.rip{position:absolute;top:40px;width:110px;height:110px;border-radius:50%;box-shadow:inset 0 0 0 2px var(--brick);opacity:.0}
.tagmini{position:absolute;top:84px}
.minikey{flex:none}
.nfcfig.err{height:120px}.nfcfig.err .phonetop{display:none}
.xmark{position:absolute;top:24px;width:56px;height:56px;border-radius:50%;background:var(--off-bg);color:var(--off);display:grid;place-items:center;transform:rotate(45deg)}
.xmark .ic{width:28px;height:28px}
.viewfinder{position:relative;height:300px;border-radius:28px;background:#121318;display:grid;place-items:center;margin:4px 0 16px;--paper:#F3F1EC;--qrink:#121318;--hairline:#d9d5cc}
.viewfinder .qrcard{width:110px;height:122px;transform:rotate(-6deg)}
.vc{position:absolute;width:44px;height:44px;border:4px solid #fff;border-radius:6px}
.vc.tl{top:60px;left:90px;border-right:0;border-bottom:0;border-radius:14px 0 0 0}.vc.tr{top:60px;right:90px;border-left:0;border-bottom:0;border-radius:0 14px 0 0}
.vc.bl{bottom:60px;left:90px;border-right:0;border-top:0;border-radius:0 0 0 14px}.vc.br{bottom:60px;right:90px;border-left:0;border-top:0;border-radius:0 0 14px 0}
.confirmkey{display:grid;place-items:center;margin:4px 0 8px}
.motion{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:16px}
.mcard{background:var(--canvas);border-radius:22px;padding:18px 20px;outline:1px solid var(--hairline)}
.mcard h3{font:600 18px var(--round);margin:0 0 6px}.mcard p{margin:0 0 8px;color:var(--ink2);line-height:1.45;font-size:15px}
.mcard .rm{color:var(--ink3);font-size:14px}
.strip{display:grid;grid-template-columns:repeat(4,1fr);gap:6px;margin-top:10px}.strip div{border-radius:12px;overflow:hidden}
footer.page{max-width:1300px;margin:0 auto;color:var(--ink3);font-size:14px}
@media (prefers-reduced-motion:no-preference){
 .drop{animation:drop 5s cubic-bezier(.2,.9,.3,1.2) infinite}
 @keyframes drop{0%{transform:translateY(-28px);opacity:0}6%,100%{transform:none;opacity:1}}
 .tw{animation:tw 3s ease-in-out infinite}@keyframes tw{50%{opacity:.25}}
 .zz{animation:zz 4s ease-in-out infinite}.z2{animation-delay:.6s}@keyframes zz{0%,60%{opacity:0;transform:translateY(3px)}75%{opacity:1}100%{opacity:0;transform:translateY(-4px)}}
 .drift{animation:drift 60s ease-in-out infinite alternate}.d2{animation-duration:80s}@keyframes drift{to{transform:translateX(6px)}}
 .rip{animation:rip 1.6s ease-out 2}.r2{animation-delay:.5s}@keyframes rip{0%{transform:scale(.4);opacity:.7}100%{transform:scale(1.8);opacity:0}}
}
'''

def build():
    only = os.environ.get('ONLY')
    parts = []
    for name, blurb, keys in GROUPS:
        if only and name not in only.split('|'):
            continue
        if keys == 'MOTION':
            inner = MOTION
        elif name.startswith('key'):
            src = KL if name.endswith('light') else KD
            inner = '<div class="frames">' + ''.join(src[k] for k in KEYORDER) + '</div>'
            blurb = 'the key is the hero. these screens are forced to ' + ('light.' if name.endswith('light') else 'dark.')
        else:
            inner = '<div class="frames">' + ''.join(S[k] for k in keys) + '</div>'
        p = f'<p>{blurb}</p>' if blurb else ''
        parts.append(f'<section class="group"><h2>{name}</h2>{p}{inner}</section>')
    html = f'''<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>openbrick · variant A2 · open sky, second round</title><style>{CSS}</style></head>
<body>
<header class="page"><div>
<h1>openbrick · A2 · open sky, second round</h1>
<p>fewer words, a richer sky, and every screen in the new layout. one headline per screen, at most one short line under it. the scene carries the state. key screens are shown in light and in dark. a mockup at 390 pt, not a build.</p>
</div><button class="toggle" onclick="document.body.classList.toggle('dark')">light / dark</button></header>
{''.join(parts)}
<footer class="page">sample data only. the reason text stands in for whatever the person writes. no font files, images or network requests.</footer>
<script>if(window.matchMedia&&matchMedia('(prefers-color-scheme: dark)').matches)document.body.classList.add('dark')</script>
</body></html>'''
    OUT.write_text(html)
    print(OUT, len(html))

build()
