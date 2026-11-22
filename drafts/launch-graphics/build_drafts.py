#!/usr/bin/env python3
"""OpenBrick launch graphics, drafts. Design only: nothing here is posted or uploaded.

Draws every launch image from the brand generator (Native/Design/brand/build_brand.py) and HTML type,
then renders PNGs with a headless Chromium. Every image carries a draft stamp unless --no-stamp is
passed, and images that carry the open-source hook also carry a "held" stamp until the gate in
README.md is passed.

    python3 drafts/launch-graphics/build_drafts.py                 # everything
    python3 drafts/launch-graphics/build_drafts.py --only og       # one group: stand-ins, app-store, x-thread, x-card, x-profile, og, storyboard
    CHROME=/path/to/chrome python3 drafts/launch-graphics/build_drafts.py

Type is set in the system grotesque ("Helvetica Neue" on a Mac). Where that face isn't installed
(Linux, WSL) the stack falls back to Arial, so a Mac render is the one to judge type on.
"""
import argparse
import html
import os
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / 'Native/Design/brand'))
import build_brand as bb  # noqa: E402

# Rendered stand-ins for the maintainer's photographs (see stand-ins/README.md). Drawn here, never photographs.
STAND_INS = HERE / 'stand-ins'
NFC_RENDER = STAND_INS / 'nfc-sticker-key-render.png'
QR_RENDER = STAND_INS / 'printed-qr-blurred-render.png'

# ───────────────────────── facts every image must agree with ─────────────────────────
HOOK = 'A free, open-source alternative to Brick.'
# Used where the hook can't go yet (the gate) and on every Store surface.
PLAIN = 'Lock apps behind a physical key.'
STATUS = ("Today: it isn't out yet. The lock builds for the App Store, "
          "and the key hasn't been tested end to end on an iPhone.")
NEXT = 'Next: the key on a real iPhone, then TestFlight.'
HANDLE = '@OpenBrickapp'

# ───────────────────────── tokens (StillDesign.swift, A2) ─────────────────────────
TOKENS = {
    'light': dict(paper='#FFFFFF', ink='#16161B', quiet='#4A4852', faint='#6A6772', rule='#E6E2DA', wash='#F5F3EE', pill='#EEECE6',
                  brick='#B0432A', attention='#8A5608', attwash='#FBF0DC', off='#B12A1F', sheet='#FFFFFF', scrim='rgba(22,22,27,.32)',
                  sky_bg='#DCE9FF', mint_bg='#D8F1E1', lilac_bg='#E9E1FF', butter_bg='#FFF0BF', peach_bg='#FFE1CF',
                  sky_fg='#2D5FB3', mint_fg='#1C7347', lilac_fg='#5B3FB8', butter_fg='#7A5A06', peach_fg='#A0441E'),
    'dark': dict(paper='#0F1117', ink='#F3F1EC', quiet='#B7B4BF', faint='#8E8B97', rule='#262A34', wash='#191C25', pill='#242833',
                 brick='#F0896B', attention='#F2B65A', attwash='#3A2E16', off='#FF8A80', sheet='#191C25', scrim='rgba(0,0,0,.5)',
                 sky_bg='#1E2C4A', mint_bg='#173527', lilac_bg='#2B2542', butter_bg='#3A3218', peach_bg='#3D2619',
                 sky_fg='#9DBEFF', mint_fg='#7FD9A8', lilac_fg='#C2B0FF', butter_fg='#F2D27A', peach_fg='#F7A983'),
}

FONTS = f'''
@font-face {{ font-family: "OB Grotesque"; src: url("file:///mnt/c/Windows/Fonts/arial.ttf"); font-weight: 100 500; }}
@font-face {{ font-family: "OB Grotesque"; src: url("file:///mnt/c/Windows/Fonts/arialbd.ttf"); font-weight: 600 900; }}
'''
# Single quotes inside, so the stacks can sit in style="" attributes.
GROT = "'Helvetica Neue', Helvetica, 'OB Grotesque', Arial, sans-serif"
ROUND = "ui-rounded, 'SF Pro Rounded', 'OB Grotesque', Arial, sans-serif"
TEXT = "-apple-system, 'SF Pro Text', 'Helvetica Neue', 'OB Grotesque', Arial, sans-serif"


def esc(text):
    # "open-source" never breaks at its hyphen.
    return html.escape(text, quote=False).replace('open-source', '<span style="white-space:nowrap">open-source</span>')


def css_vars(scheme):
    return ';'.join(f'--{k}:{v}' for k, v in TOKENS[scheme].items())


def page(body, width, height, scheme='light', extra_css=''):
    return f'''<!doctype html><html><head><meta charset="utf-8"><style>{FONTS}
* {{ box-sizing: border-box; margin: 0; padding: 0; }}
html, body {{ width: {width}px; height: {height}px; overflow: hidden; }}
body {{ {css_vars(scheme)}; background: var(--paper); color: var(--ink); font-family: {TEXT}; -webkit-font-smoothing: antialiased; position: relative; }}
.grot {{ font-family: {GROT}; font-weight: 500; letter-spacing: -0.02em; text-wrap: balance; }}
.stamp {{ position: absolute; z-index: 50; font: 600 13px/1 {TEXT}; letter-spacing: .02em; padding: 7px 11px; border-radius: 999px;
         background: var(--attwash); color: var(--attention); white-space: nowrap; }}
.stamp.held {{ background: var(--ink); color: var(--paper); }}
{extra_css}
</style></head><body>{body}</body></html>'''


def stamps(items, top=14, right=14, size=13):
    """Draft and gate stamps, stacked in the top-right corner. items: [(text, kind)]."""
    out, y = '', top
    for text, kind in items:
        out += f'<div class="stamp {kind}" style="top:{y}px;right:{right}px;font-size:{size}px">{esc(text)}</div>'
        y += size + 22
    return out


# ───────────────────────── brand art as inline SVG ─────────────────────────
def svg_tag(body, vb, style='', aspect='xMidYMid meet', label=''):
    role = f'role="img" aria-label="{esc(label)}"' if label else 'aria-hidden="true"'
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{vb}" preserveAspectRatio="{aspect}" style="display:block;{style}" {role}>{body}</svg>'


def wordmark(scheme, height, two_tone=True, ink=None, style=''):
    p = bb.pal('canvas', scheme)
    ink = ink or p['ink']
    body = bb.wordmark(ink, p['brick'] if two_tone else None)
    # Ascender top -150, descender 45, plus the stroke's round ends.
    return svg_tag(body, f'-10 -160 {bb.WM_W + 20} 215', f'height:{height}px;{style}', label='openbrick')


def mark(scheme, size):
    p = bb.pal('canvas', scheme)
    return svg_tag(bb.mark(p), '-1 -1 61 31', f'width:{size}px;height:{size * 31 / 61}px')


def scene_svg(mood, scheme, style='', aspect='xMidYMax slice', **options):
    return svg_tag(bb.scene(mood, scheme, **options), f'0 0 {bb.SCENE_W} {bb.SCENE_H}', style, aspect)


def band(mood, scheme, W, H, base, s, wall_x, wall_k, sun=None, clouds=(), bird=False):
    """A landscape band of any size with the wall standing in it (the OG card and header method)."""
    p = bb.pal(mood, scheme)
    body = bb.landscape(p, W, H, base, s, sun=sun, clouds=clouds)
    body += bb.standing_wall(p, wall_x, base, wall_k, bird=bird)
    return svg_tag(body, f'0 0 {W} {H}', f'width:{W}px;height:{H}px')


def key_tag(scheme, width):
    p = bb.pal('day', scheme)
    return svg_tag(bb.key_tag(p), '0 0 120 132', f'width:{width}px;height:{width * 132 / 120}px')


# Line icons standing in for the SF Symbols the app uses. 24 by 24, drawn in currentColor.
ICONS = {
    'key': '<circle cx="7" cy="12" r="4"/><path d="M11 12h10M17 12v3M20 12v2"/>',
    'heart': '<path d="M12 20s-7-4.4-7-10a4 4 0 0 1 7-2.6A4 4 0 0 1 19 10c0 5.6-7 10-7 10z"/>',
    'lock': '<rect x="5" y="11" width="14" height="10" rx="2"/><path d="M8 11V8a4 4 0 0 1 8 0v3"/>',
    'globe': '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c3 3 3 15 0 18M12 3c-3 3-3 15 0 18"/>',
    'trash': '<path d="M4 7h16M9 7V4h6v3M6 7l1 14h10l1-14"/>',
    'chev': '<path d="M9 5l7 7-7 7"/>',
    'back': '<path d="M15 5l-7 7 7 7"/>',
    'info': '<path d="M12 10v8M12 6.5v.5"/>',
    'qr': '<rect x="4" y="4" width="6" height="6"/><rect x="14" y="4" width="6" height="6"/><rect x="4" y="14" width="6" height="6"/><path d="M14 14h2v2M18 18h2v2M14 20h2"/>',
    'check': '<path d="M5 12.5l4.5 4.5L19 7"/>',
    'hourglass': '<path d="M7 3h10M7 21h10M8 3c0 6 8 6 8 9s-8 3-8 9M16 3c0 6-8 6-8 9s8 3 8 9"/>',
}


def icon(name, size=18, weight=2):
    return (f'<svg viewBox="0 0 24 24" style="width:{size}px;height:{size}px;display:block" fill="none" stroke="currentColor" '
            f'stroke-width="{weight}" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">{ICONS[name]}</svg>')


# ───────────────────────── the app's screens, redrawn from source ─────────────────────────
# Every string on these screens is copied from the App Store v1 build's source (scheme Crossed,
# STILL_APP_STORE_V1). The file each comes from is named beside it. They are layout drafts: the
# screenshots that go to App Store Connect must be simulator captures of the submitted binary.
SCREEN_CSS = f'''
.screen {{ position: absolute; overflow: hidden; background: var(--paper); border-radius: 46px; border: 1px solid var(--rule); }}
.sb {{ height: 50px; display: flex; align-items: center; justify-content: space-between; padding: 6px 30px 0 34px; font: 600 16px {TEXT}; }}
.batt {{ width: 26px; height: 12px; border: 1.5px solid var(--ink); border-radius: 4px; padding: 1.5px; opacity: .9; }}
.batt i {{ display: block; width: 70%; height: 100%; background: var(--ink); border-radius: 1.5px; }}
.pad {{ padding: 0 20px; }}
.topbar {{ display: flex; align-items: center; gap: 8px; min-height: 56px; margin-bottom: 8px; }}
.topbar .name {{ font: 700 20px {ROUND}; letter-spacing: -0.4px; flex: 1; }}
.iconbtn {{ width: 44px; height: 44px; border-radius: 22px; background: var(--pill); display: grid; place-items: center; }}
.stage {{ border-radius: 28px; overflow: hidden; }}
.chip {{ display: inline-flex; align-items: center; gap: 8px; padding: 6px 12px; border-radius: 999px; background: var(--wash); font: 700 13px {ROUND}; }}
.chip .dot {{ width: 10px; height: 10px; border-radius: 5px; background: var(--ink); }}
.display {{ font: 700 34px/1.12 {ROUND}; letter-spacing: -0.5px; }}
.lede {{ font: 400 20px/1.3 {TEXT}; color: var(--quiet); }}
.note {{ font: 400 15px/1.35 {TEXT}; color: var(--quiet); }}
.faint {{ color: var(--faint); }}
.link {{ display: inline-flex; align-items: center; gap: 8px; font: 700 17px {ROUND}; min-height: 44px; }}
.primary {{ height: 56px; border-radius: 28px; background: var(--ink); color: var(--paper); display: flex; align-items: center; justify-content: center; gap: 8px; font: 700 17px {ROUND}; }}
.card {{ background: var(--wash); border-radius: 22px; }}
.row {{ display: flex; align-items: center; gap: 12px; min-height: 56px; padding: 0 12px; font: 400 17px {TEXT}; }}
.row .label {{ flex: 1; }}
.row .value {{ color: var(--quiet); }}
.row .chev {{ color: var(--faint); }}
.hair {{ height: .5px; background: var(--rule); margin-left: 56px; }}
.badge {{ width: 32px; height: 32px; border-radius: 12px; display: grid; place-items: center; }}
.switch {{ width: 51px; height: 31px; border-radius: 16px; background: var(--ink); position: relative; }}
.switch::after {{ content: ""; position: absolute; right: 2px; top: 2px; width: 27px; height: 27px; border-radius: 14px; background: var(--paper); }}
.label-s {{ font: 700 13px {ROUND}; color: var(--faint); margin: 28px 0 8px; }}
.prose {{ font: 400 17px/1.4 {TEXT}; margin-top: 10px; }}
.progress {{ display: flex; align-items: center; gap: 12px; min-height: 56px; }}
.progress .bars {{ flex: 1; display: flex; gap: 6px; }}
.progress .bars i {{ flex: 1; height: 6px; border-radius: 3px; background: var(--rule); }}
.progress .bars i.on {{ background: var(--ink); }}
.scrim {{ position: absolute; inset: 0; background: var(--scrim); }}
.sheet {{ position: absolute; left: 0; right: 0; bottom: 0; background: var(--sheet); border-radius: 34px 34px 0 0; padding: 10px 20px 34px; }}
.grabber {{ width: 36px; height: 5px; border-radius: 3px; background: var(--rule); margin: 0 auto 18px; }}
.dialog {{ position: absolute; left: 10px; right: 10px; bottom: 30px; }}
.dialog .box {{ background: var(--sheet); border-radius: 18px; text-align: center; overflow: hidden; }}
.dialog .head {{ padding: 16px 16px 14px; font: 400 13px/1.35 {TEXT}; color: var(--quiet); }}
.dialog .head b {{ display: block; font-weight: 600; margin-bottom: 4px; }}
.dialog .btn {{ border-top: .5px solid var(--rule); height: 58px; display: grid; place-items: center; font: 400 20px {TEXT}; color: #0A84FF; }}
.dialog .btn.red {{ color: #FF3B30; }}
.dialog .cancel {{ margin-top: 8px; font-weight: 600; border-radius: 18px; background: var(--sheet); border: none; }}
'''


def status_bar():
    return '<div class="sb"><span>9:41</span><span class="batt"><i></i></span></div>'


def topbar(scheme):
    return (f'<div class="topbar">{mark(scheme, 28)}<span class="name">openbrick</span>'
            f'<span class="iconbtn">{icon("info", 18, 2.4)}</span></div>')


def row(label, value, sym, tint, chev=True, key_glyph=False, value_tone=None):
    tone = f' style="color:var(--{value_tone})"' if value_tone else ''
    kg = f'<span class="chev">{icon("key", 16)}</span>' if key_glyph else ''
    return (f'<div class="row"><span class="badge" style="background:var(--{tint}_bg);color:var(--{tint}_fg)">{icon(sym, 18)}</span>'
            f'<span class="label">{esc(label)}</span>{kg}<span class="value"{tone}>{esc(value)}</span>'
            + (f'<span class="chev">{icon("chev", 14, 2.4)}</span>' if chev else '') + '</div>')


def home_locked(scheme, note=None):
    """ProtectionHome, lock on (HomeState.locked). Sources: ProtectionHome.swift, LockStatus.swift."""
    rows = (row('key', 'paired', 'key', 'butter') + '<div class="hair"></div>'
            + row('your reason', 'written', 'heart', 'peach') + '<div class="hair"></div>'
            + row('delete an app', '', 'trash', 'peach', key_glyph=True))
    note_html = f'<p class="note" style="margin-top:12px">{esc(note)}</p>' if note else ''
    return (status_bar() + '<div class="pad">' + topbar(scheme)
            + f'<div class="stage" style="height:220px;margin-bottom:24px">{scene_svg("day", scheme, "width:100%;height:100%", bird=True)}</div>'
            + '<span class="chip"><span class="dot"></span>locked</span>'
            + '<h1 class="display" style="margin-top:12px">all locked.</h1>'
            + f'<div style="margin-top:20px"><span class="link">turn off {icon("key", 18)}</span></div>'
            + f'<div class="card" style="margin-top:16px">{rows}</div>' + note_html + '</div>')


def setup_apps(scheme):
    """SetupFlow, step 3 of 4, "what should wait?". Source: SetupFlow.swift."""
    bars = ''.join(f'<i class="{"on" if i <= 3 else ""}"></i>' for i in range(1, 5))
    return (status_bar() + '<div class="pad">'
            + f'<div class="progress"><span class="iconbtn">{icon("back", 18, 2.4)}</span><span class="bars">{bars}</span>'
              '<span style="font:700 13px var(--r);color:var(--faint)">3/4</span></div>'
            + f'<div class="stage" style="height:200px;margin:8px 0 24px">{scene_svg("day", scheme, "width:100%;height:100%", wall_rows=2)}</div>'
            + '<h1 class="display">what should wait?</h1>'
            + '<div class="card" style="margin-top:16px">' + row('apps', '3 apps, 1 category', 'lock', 'sky') + '<div class="hair"></div>'
            + '<div class="row"><span class="badge" style="background:var(--mint_bg);color:var(--mint_fg)">' + icon('globe', 18)
            + '</span><span class="label">adult websites</span><span class="switch"></span></div></div>'
            + '<div class="primary" style="margin-top:28px">next</div>'
            + '<div style="text-align:center;margin-top:6px"><span class="link">not now</span></div></div>')


def setup_key(scheme):
    """SetupFlow, step 4 of 4, before pairing: "make your key." Sources: SetupFlow.swift, KeyScreens.swift."""
    bars = ''.join('<i class="on"></i>' for _ in range(4))
    return (status_bar() + '<div class="pad">'
            + f'<div class="progress"><span class="iconbtn">{icon("back", 18, 2.4)}</span><span class="bars">{bars}</span>'
              '<span style="font:700 13px var(--r);color:var(--faint)">4/4</span></div>'
            + f'<div class="stage" style="height:240px;margin:8px 0 24px;background:var(--butter_bg);display:grid;place-items:center">{key_tag(scheme, 132)}</div>'
            + '<h1 class="display">make your key.</h1>'
            + '<p class="lede" style="margin-top:8px">keep it somewhere far.</p>'
            + f'<div class="primary" style="margin-top:36px">{icon("key", 18)} make key</div>'
            + '<div style="text-align:center;margin-top:6px"><span class="link">not now</span></div></div>')


def unlock_prompt(scheme):
    """MediaUnlockPrompt over the home. Source: MediaKey.swift."""
    sheet = ('<div class="sheet" style="top:150px"><div class="grabber"></div>'
             f'<div style="display:grid;place-items:center;height:128px">{key_tag(scheme, 104)}</div>'
             '<div style="text-align:center;margin-top:12px"><h1 class="display">tap your key</h1>'
             '<p class="lede" style="margin-top:12px">tap read NFC tag, then hold your key near the top of your phone, or scan its QR here.</p>'
             '<p class="note faint" style="margin-top:12px">Face ID can\'t stand in for it. that\'s the point.</p></div>'
             '<div class="primary" style="margin-top:28px">read NFC tag</div>'
             f'<div style="display:flex;justify-content:space-between;margin-top:6px"><span class="link">{icon("qr", 18)} scan QR instead</span><span class="link">cancel</span></div></div>')
    return home_locked(scheme) + '<div class="scrim"></div>' + sheet


def turn_off_dialog(scheme):
    """The confirmation on "turn off". Sources: ProtectionHome.swift, LoosenCooldownView.swift."""
    dialog = ('<div class="dialog"><div class="box"><div class="head"><b>turn off protection?</b>'
              "you'll need your key, then a 10-minute wait before it turns off.</div>"
              '<div class="btn red">turn off with your key</div></div><div class="box cancel"><div class="btn" style="border:none;font-weight:600">keep it on</div></div></div>')
    return home_locked(scheme) + '<div class="scrim"></div>' + dialog


def lock_about(scheme):
    """LockAbout. Source: LockHome.swift."""
    prose = lambda t, q=False: f'<p class="prose"{" style=\"color:var(--quiet)\"" if q else ""}>{esc(t)}</p>'
    return (status_bar() + '<div class="pad">'
            + f'<div style="min-height:56px;display:flex;align-items:center"><span class="iconbtn">{icon("back", 18, 2.4)}</span></div>'
            + '<h1 class="display" style="margin-top:16px">About OpenBrick</h1>'
            + prose('OpenBrick locks the apps you choose, using Screen Time. The lock turns off when you tap your key and come back after a 10-minute wait.')
            + prose("While the lock is on, iOS won't delete any app on this phone. That includes OpenBrick.")
            + '<p class="label-s">Privacy</p>'
            + prose("OpenBrick collects nothing and sends nothing. This version doesn't use the network.")
            + prose("Your key is stored in this phone's Keychain. It isn't backed up or synced.")
            + '<p class="label-s">If you lose your key</p>'
            + prose("Open Settings, then Screen Time, and turn off OpenBrick's access. iOS drops the lock, and you can make a new key.")
            + prose("That way out is always there. If OpenBrick keeps your Screen Time passcode and iOS asks for it, use Forgot Passcode? and your Apple Account.", True)
            + '</div>')


def days_locked_screen(scheme):
    """Not in the submitted build: streaks are in StillCore only (Streaks.swift). A proposal, held."""
    return (status_bar() + '<div class="pad">' + topbar(scheme)
            + f'<div class="stage" style="height:220px;margin-bottom:24px">{scene_svg("day", scheme, "width:100%;height:100%")}</div>'
            + '<span class="chip"><span class="dot"></span>locked</span>'
            + '<h1 class="display" style="margin-top:12px">all locked.</h1>'
            + '<div class="card" style="margin-top:24px;padding:22px 20px">'
              f'<div style="font:700 64px/1 {ROUND};letter-spacing:-1.5px;font-variant-numeric:tabular-nums">12</div>'
              '<p class="lede" style="margin-top:6px">days locked.</p></div></div>')


# App Store screenshots: (slug, caption, sub-line, screen, held reason or None). No "Brick" on any of them.
STORE = [
    ('01-home-locked', 'Lock the apps you choose.', 'Only your key turns the lock off.', home_locked, None),
    ('02-choose-apps', 'Choose what should wait.', 'Screen Time asks you first.', setup_apps, None),
    ('03-make-a-key', 'Make a key.', 'An NFC tag or a printed QR. Keep it somewhere far.', setup_key, None),
    ('04-key-prompt', "Face ID and your passcode can't stand in for it.", 'Only your key turns the lock off.', unlock_prompt, None),
    ('05-turn-off-wait', 'Off takes your key, then 10 minutes.', 'Turning it on is free.', turn_off_dialog, None),
    ('06-days-locked', '12 days locked.', 'One number. Nothing to win.', days_locked_screen,
     'not yet shown: streaks are not in the submitted build'),
    ('07-if-you-lose-your-key', "Lose the key? There's a way out.", 'No account. Nothing leaves your phone.', lock_about, None),
]
STORE_SIZES = {'6.9': (440, 956), '6.5': (414, 896)}   # points; rendered at 3x: 1320x2868 and 1242x2688


def store_shot(screen_fn, caption, sub, scheme, size, held, stamp):
    W, H = STORE_SIZES[size]
    inset = 30 if W == 440 else 28
    top = 268 if W == 440 else 250
    sw = W - 2 * inset
    # The screen is drawn at 393 points wide (a 6.1-inch phone) and scaled into its frame.
    k = sw / 393
    screen = (f'<div class="screen" style="left:{inset}px;top:{top}px;width:{sw}px;height:{(H - top + 60)}px">'
              f'<div style="width:393px;height:{(H - top) / k}px;transform:scale({k});transform-origin:0 0;position:relative;--r:{ROUND}">{screen_fn(scheme)}</div></div>')
    body = (f'<div style="position:absolute;left:{inset}px;right:{inset}px;top:76px">'
            f'<h1 class="grot" style="font-size:{40 if len(caption) < 30 else 34}px;line-height:1.08">{esc(caption)}</h1>'
            f'<p style="margin-top:12px;font:400 19px/1.35 {TEXT};color:var(--quiet)">{esc(sub)}</p></div>' + screen)
    marks = []
    if stamp:
        marks.append(('draft: redrawn from source, not a capture', ''))
    if held:
        marks.append((held, 'held'))
    body += stamps(marks, top=12, right=12, size=10)
    return page(body, W, H, scheme, SCREEN_CSS + f'body {{ background: var(--wash); }}')


# ───────────────────────── X thread frames ─────────────────────────
GATE = 'held: needs gumpers/OpenBrick public with an OSI licence'


def x_frame(n, W, H, stamp):
    tall = H > W
    s = 'light'
    pad = 84
    foot = (f'<div style="position:absolute;left:{pad}px;right:{pad}px;bottom:{64 if tall else 52}px;display:flex;justify-content:space-between;align-items:center">'
            f'{wordmark(s, 40)}<span style="font:500 24px {GROT};color:var(--quiet)">{HANDLE}</span></div>')
    marks = [('draft', '')] if stamp else []
    if n == 1:
        scene_h = 760 if tall else 380
        body = (f'<div style="position:absolute;left:{pad}px;right:{pad}px;top:{220 if tall else 150}px">'
                f'<h1 class="grot" style="font-size:{112 if tall else 100}px;line-height:1.0">{esc(HOOK)}</h1>'
                f'<p style="margin-top:34px;font:400 34px/1.35 {TEXT};color:var(--quiet)">An iPhone app lock that only a physical key turns off.</p></div>'
                f'<div style="position:absolute;left:0;bottom:0">{band("day", s, W, scene_h, scene_h - 70, 2.4 if tall else 1.9, W * .62, 2.6 if tall else 2.1, sun=(W * .84, scene_h * .28, 34), clouds=[(W * .3, scene_h * .3, 1.6)], bird=True)}</div>'
                f'<div style="position:absolute;left:{pad}px;top:{64 if tall else 52}px">{wordmark(s, 44)}</div>')
        marks.append((GATE, 'held'))
    elif n == 2:
        steps = [('Choose the apps that should wait.', 'Screen Time asks you first.'),
                 ('Make a key.', 'Write it to an NFC tag, print it as a QR, or both. Keep it somewhere far.'),
                 ('Lock it.', 'Turning it on is free. Off takes your key, then a 10-minute wait.')]
        items = ''.join(
            f'<div style="display:flex;gap:34px;margin-top:{80 if tall else 52}px"><div style="font:500 80px/1 {GROT};color:var(--brick);width:56px">{i}</div>'
            f'<div><h2 class="grot" style="font-size:{60 if tall else 54}px;line-height:1.06">{esc(a)}</h2><p style="margin-top:12px;font:400 {33 if tall else 31}px/1.32 {TEXT};color:var(--quiet)">{esc(b)}</p></div></div>'
            for i, (a, b) in enumerate(steps, 1))
        body = (f'<div style="position:absolute;left:{pad}px;right:{pad}px;top:{340 if tall else 110}px">'
                f'<h1 class="grot" style="font-size:{72 if tall else 60}px">How it works.</h1>{items}</div>' + foot)
    elif n == 3:
        # Two rendered stand-ins, the tag and the printed QR, side by side (square) or stacked (9:16).
        ph = 1240 if tall else 620
        one = 'left:0;top:0;width:100%;height:50%' if tall else 'left:0;top:0;width:50%;height:100%'
        two = 'left:0;top:50%;width:100%;height:50%' if tall else 'left:50%;top:0;width:50%;height:100%'
        body = (f'<div style="position:absolute;left:0;top:0;width:{W}px;height:{ph}px">'
                f'<div style="position:absolute;{one};background:url(\'{NFC_RENDER.as_uri()}\') center/cover"></div>'
                f'<div style="position:absolute;{two};background:url(\'{QR_RENDER.as_uri()}\') center/cover"></div></div>'
                f'<div style="position:absolute;left:{pad}px;right:{pad}px;top:{ph + 56}px">'
                f'<h1 class="grot" style="font-size:{64 if tall else 54}px;line-height:1.06">The key is a real thing. Keep it somewhere far.</h1>'
                f'<p style="margin-top:20px;font:400 26px/1.35 {TEXT};color:var(--quiet)">An NFC tag or a printed QR. Face ID and your passcode can\'t stand in for it.</p></div>'
                f'<p style="position:absolute;left:{pad}px;top:{ph + 14}px;font:400 16px {TEXT};color:var(--faint)">Rendered illustration, not a photograph.</p>'
                + (foot if tall else ''))
        marks.append(("rendered stand-in: replace with the maintainer's photos of the tag and a blurred QR", 'held'))
    else:
        nots = ["It locks whole apps. The filter for explicit media in X is still being built, and isn't in this version.",
                "It isn't unbreakable. Turning off its Screen Time access in Settings drops the lock. That's also the way back if you lose the key.",
                'No account. Nothing leaves your phone. iPhone only.']
        items = ''.join(f'<li style="margin-top:{30 if tall else 22}px;padding-left:34px;position:relative;font:400 {38 if tall else 34}px/1.3 {TEXT}">'
                        f'<span style="position:absolute;left:0;top:20px;width:16px;height:3px;background:var(--ink)"></span>{esc(t)}</li>' for t in nots)
        body = (f'<div style="position:absolute;left:{pad}px;right:{pad}px;top:{340 if tall else 92}px">'
                f'<h1 class="grot" style="font-size:{72 if tall else 60}px;line-height:1.05">What it doesn\'t do.</h1><ul style="list-style:none;margin-top:12px">{items}</ul>'
                f'<div style="margin-top:{70 if tall else 40}px;padding-top:{30 if tall else 24}px;border-top:2px solid var(--rule)">'
                f'<p style="font:400 {32 if tall else 29}px/1.38 {TEXT};color:var(--quiet)">{esc(STATUS)}</p>'
                f'<p style="margin-top:14px;font:600 {32 if tall else 29}px/1.38 {TEXT}">{esc(NEXT)}</p></div></div>' + foot)
        marks.append(('status line: re-check on the day it posts', 'held'))
    return page(body + stamps(marks, size=15), W, H, s)


def days_card(scheme, stamp):
    W = H = 1080
    body = (f'<div style="position:absolute;inset:0;display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center">'
            f'<div style="font:500 340px/0.9 {GROT};letter-spacing:-0.04em;font-variant-numeric:tabular-nums">12</div>'
            f'<p class="grot" style="font-size:64px;margin-top:28px">days locked.</p></div>'
            f'<div style="position:absolute;left:0;right:0;bottom:72px;display:flex;justify-content:center">{wordmark(scheme, 40)}</div>')
    marks = [('draft', ''), ('not yet shown: streaks are not in the app yet', 'held')] if stamp else [('not yet shown: streaks are not in the app yet', 'held')]
    return page(body + stamps(marks, size=15), W, H, scheme)


# ───────────────────────── X profile and header ─────────────────────────
def x_profile(stamp):
    body = svg_tag(bb.x_profile_a(), '0 0 1024 1024', 'width:400px;height:400px')
    return page(body + (stamps([('draft', '')], top=8, right=8, size=10) if stamp else ''), 400, 400)


def x_header(hook, stamp):
    W, H = 1500, 500
    p = bb.pal('day', 'light')
    art = bb.landscape(p, W, H, 400, 2.5, sun=(1340, 112, 40), clouds=[(980, 92, 1.7), (1240, 220, 1.2)])
    art += bb.standing_wall(p, 1110, 400, 2.6, bird=True)
    line = HOOK if hook else PLAIN
    # X covers the lower-left with the profile image and crops top and bottom on phones, so the type
    # sits high and left of centre, on the top sky band (ink on day sky is 12.4:1, BRAND-SYSTEM).
    body = (svg_tag(art, f'0 0 {W} {H}', f'position:absolute;inset:0;width:{W}px;height:{H}px')
            + f'<div style="position:absolute;left:96px;top:104px;width:720px">{wordmark("light", 52, two_tone=False)}'
              f'<h1 class="grot" style="margin-top:26px;font-size:50px;line-height:1.06">{esc(line)}</h1>'
              f'<p style="margin-top:14px;font:400 24px {TEXT};color:var(--quiet)">For iPhone. Free. No account.</p></div>')
    marks = [('draft', '')] if stamp else []
    if hook:
        marks.append((GATE, 'held'))
    return page(body + stamps(marks, size=13), W, H)


# ───────────────────────── Open Graph card ─────────────────────────
def og(scheme, hook, stamp):
    W, H = 1200, 630
    line = HOOK if hook else PLAIN
    # Everything that has to survive a tight crop sits in the middle 900 by 400.
    scene = band('day', scheme, W, 170, 134, 1.5, 600, 1.7, sun=(1060, 46, 24), clouds=[(250, 54, 1.2)], bird=False)
    body = (f'<div style="position:absolute;left:0;right:0;top:70px;display:flex;flex-direction:column;align-items:center;text-align:center">'
            f'{wordmark(scheme, 60)}'
            f'<h1 class="grot" style="margin-top:34px;font-size:{68 if hook else 72}px;line-height:1.04;max-width:940px">{esc(line)}</h1>'
            f'<p style="margin-top:22px;font:400 32px {TEXT};color:var(--quiet)">Free. No account. For iPhone.</p></div>'
            f'<div style="position:absolute;left:0;bottom:0">{scene}</div>')
    marks = [('draft', '')] if stamp else []
    if hook:
        marks.append((GATE, 'held'))
    return page(body + stamps(marks, size=13), W, H, scheme)


# ───────────────────────── storyboard, 9:16 ─────────────────────────
# Shots are cut to what the App Store v1 build can show. The X app
# shots are left out: the filter isn't in v1 and hasn't run on an iPhone, so there's nothing real to film.
SHOTS = [
    (1, '0:00', '0:06', 'screen', 'The OpenBrick home, lock on. Hold still.', 'OpenBrick, on my own iPhone. The lock is on.', home_locked),
    (2, '0:06', '0:15', 'screen', 'Tap "turn off". The confirmation appears. Tap "turn off with your key".',
     'Turning it off asks for my key, then a 10-minute wait.', turn_off_dialog),
    (3, '0:15', '0:23', 'screen', 'The key prompt. Hold still so it can be read. No Face ID attempt: the app never offers it.',
     "Face ID and my passcode can't stand in for it.", unlock_prompt),
    (4, '0:23', '0:35', 'camera', 'Over the shoulder. A hand opens a drawer in another room, takes out the NFC tag and holds it to the top of the phone. The system NFC sheet shows.',
     'The key is an NFC tag. I keep it in another room.', None),
    (5, '0:35', '0:45', 'camera', 'The phone held over a printed QR on paper, out of focus or at a steep angle, so no frame can be decoded.',
     'No tag to hand? A printed QR works the same way.', None),
    (6, '0:45', '0:50', 'screen', 'Back on the home: the wait line under the card.',
     'Then 10 minutes. Then it turns off.',
     lambda s: home_locked(s, 'you can finish turning protection off from 3:52 pm. no key then.')),
    (7, '0:50', '0:57', 'card', 'End card. Paper, ink. Name as type, the hook, then the status line.', None, None),
]


def shot_frame(shot, stamp):
    n, start, end, kind, picture, caption, screen = shot
    W, H = 1080, 1920
    if kind == 'card':
        inner = (f'<div style="position:absolute;left:96px;right:96px;top:520px">{wordmark("light", 70)}'
                 f'<h1 class="grot" style="margin-top:56px;font-size:82px;line-height:1.04">{esc(HOOK)}</h1>'
                 f'<p style="margin-top:36px;font:400 34px/1.35 {TEXT};color:var(--quiet)">Free. No account. For iPhone.</p>'
                 f'<p style="margin-top:80px;font:400 30px/1.45 {TEXT};color:var(--quiet)">{esc(STATUS)}</p></div>')
        marks = [(GATE, 'held')]
    else:
        if kind == 'screen':
            k = 1.9
            inner = (f'<div class="screen" style="left:{(W - 393 * k) / 2}px;top:250px;width:{393 * k}px;height:{852 * k * .86}px;opacity:.55">'
                     f'<div style="width:393px;height:{852 * .86}px;transform:scale({k});transform-origin:0 0;position:relative;--r:{ROUND}">{screen("light")}</div></div>')
        else:
            inner = (f'<div style="position:absolute;left:90px;right:90px;top:250px;height:1250px;border:3px dashed var(--faint);border-radius:28px;'
                     f'display:flex;flex-direction:column;align-items:center;justify-content:flex-start;padding:110px 70px;text-align:center">'
                     f'<p style="font:600 30px {TEXT};color:var(--quiet)">camera shot</p>'
                     f'<p style="margin-top:22px;font:400 36px/1.4 {TEXT}">{esc(picture)}</p></div>')
        inner += (f'<div style="position:absolute;left:0;right:0;top:830px;text-align:center">'
                  f'<span style="display:inline-block;background:var(--ink);color:var(--paper);font:600 64px {GROT};letter-spacing:.02em;padding:22px 40px;border-radius:14px">not yet filmed</span></div>')
        if caption:
            inner += (f'<div style="position:absolute;left:60px;right:60px;bottom:150px;background:var(--paper);color:var(--ink);border-radius:18px;'
                      f'padding:26px 34px;text-align:center;font:500 44px/1.25 {GROT};border:1px solid var(--rule)">{esc(caption)}</div>')
        marks = []
    head = (f'<div style="position:absolute;left:60px;right:60px;top:70px;font:600 30px {TEXT}">Shot {n} · {start} to {end}</div>'
            f'<div style="position:absolute;left:60px;right:60px;top:118px;font:400 26px/1.35 {TEXT};color:var(--quiet)">{esc(picture)}</div>'
            if kind != 'card' else '')
    if stamp:
        marks = [('draft storyboard frame', '')] + marks
    return page(head + inner + stamps(marks, top=20, right=20, size=15), W, H, 'light', SCREEN_CSS + 'body { background: var(--wash); }')



# ───────────────────────── rendered stand-ins for photographs ─────────────────────────
# Temporary. the maintainer's own photographs replace both files at the same paths. Neither is a photograph,
# and every frame that uses them says so.
SURFACE = ('<filter id="grain" x="0" y="0" width="100%" height="100%"><feTurbulence type="fractalNoise" baseFrequency=".9" numOctaves="3" seed="7"/>'
           '<feColorMatrix values="0 0 0 0 .5  0 0 0 0 .45  0 0 0 0 .4  0 0 0 .10 0"/></filter>')


def nfc_render():
    """A round white NFC sticker with its etched coil and chip, lying on a pale desk under soft light."""
    W, H, cx, cy, r = 1600, 1200, 800, 600, 330
    coil = ''.join(f'<circle cx="{cx}" cy="{cy}" r="{rr}" fill="none" stroke="url(#metal)" stroke-width="7"/>' for rr in range(286, 196, -16))
    body = (f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}"><defs>{SURFACE}'
            '<radialGradient id="light" cx="35%" cy="25%" r="90%"><stop offset="0" stop-color="#E9E4DA"/><stop offset="1" stop-color="#BDB4A6"/></radialGradient>'
            '<radialGradient id="face" cx="40%" cy="35%" r="75%"><stop offset="0" stop-color="#FBFAF7"/><stop offset=".8" stop-color="#EEEBE5"/><stop offset="1" stop-color="#DCD7CE"/></radialGradient>'
            '<linearGradient id="metal" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#D9DCE0"/><stop offset=".45" stop-color="#9EA4AC"/>'
            '<stop offset=".55" stop-color="#C9CDD2"/><stop offset="1" stop-color="#868C94"/></linearGradient>'
            '<filter id="soft"><feGaussianBlur stdDeviation="26"/></filter><filter id="edge"><feGaussianBlur stdDeviation="2"/></filter></defs>'
            f'<rect width="{W}" height="{H}" fill="url(#light)"/><rect width="{W}" height="{H}" filter="url(#grain)"/>'
            f'<ellipse cx="{cx + 34}" cy="{cy + 46}" rx="{r + 6}" ry="{r - 4}" fill="#3A3226" opacity=".32" filter="url(#soft)"/>'
            f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="url(#face)"/>'
            f'<circle cx="{cx}" cy="{cy}" r="{r - 2}" fill="none" stroke="#CFC9BE" stroke-width="3" filter="url(#edge)"/>'
            f'<g opacity=".9">{coil}'
            f'<path d="M{cx + 196} {cy}H{cx + 60}" stroke="url(#metal)" stroke-width="9" stroke-linecap="round"/>'
            f'<path d="M{cx + 286} {cy + 8}C{cx + 300} {cy + 80} {cx + 240} {cy + 120} {cx + 196} {cy + 40}" fill="none" stroke="url(#metal)" stroke-width="7"/>'
            f'<rect x="{cx + 20}" y="{cy - 26}" width="52" height="52" rx="6" fill="#5F6670"/><rect x="{cx + 28}" y="{cy - 18}" width="36" height="36" rx="4" fill="#7A818B"/></g>'
            f'<ellipse cx="{cx - 120}" cy="{cy - 150}" rx="150" ry="70" fill="#FFFFFF" opacity=".35" filter="url(#soft)"/></svg>')
    return page(body, W, H, 'light', 'body { background: #CFC7B9; }')


def qr_render():
    """A printed sheet with a QR-like pattern, out of focus. The modules are random, so it encodes
    nothing, and the blur would make it unreadable anyway."""
    import random
    W, H, n, cell = 1600, 1200, 29, 18
    rng = random.Random(20261121)
    grid = [[rng.random() < .5 for _ in range(n)] for _ in range(n)]
    for x0, y0 in ((0, 0), (n - 7, 0), (0, n - 7)):
        for y in range(7):
            for x in range(7):
                grid[y0 + y][x0 + x] = max(abs(x - 3), abs(y - 3)) != 2
    cells = ''.join(f'<rect x="{x * cell}" y="{y * cell}" width="{cell + .4}" height="{cell + .4}"/>' for y in range(n) for x in range(n) if grid[y][x])
    size = n * cell
    body = (f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}"><defs>{SURFACE}'
            '<radialGradient id="light" cx="60%" cy="30%" r="90%"><stop offset="0" stop-color="#8C7B66"/><stop offset="1" stop-color="#5E5142"/></radialGradient>'
            '<linearGradient id="paper" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#FBFAF6"/><stop offset="1" stop-color="#E4E0D7"/></linearGradient>'
            '<filter id="focus" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="16"/></filter>'
            '<filter id="soft"><feGaussianBlur stdDeviation="30"/></filter></defs>'
            f'<rect width="{W}" height="{H}" fill="url(#light)"/><rect width="{W}" height="{H}" filter="url(#grain)"/>'
            '<g filter="url(#focus)" transform="translate(800 620) rotate(-9) skewX(6)">'
            '<rect x="-420" y="-520" width="860" height="1110" fill="#1E1912" opacity=".45" transform="translate(30 40)" filter="url(#soft)"/>'
            '<rect x="-420" y="-520" width="860" height="1110" fill="url(#paper)"/>'
            f'<g transform="translate({-size / 2} {-size / 2 - 40})" fill="#1C1C1F">{cells}</g>'
            '<rect x="-160" y="330" width="320" height="16" rx="8" fill="#9C978D"/></g></svg>')
    return page(body, W, H, 'light', 'body { background: #6E604F; }')


# ───────────────────────── rendering ─────────────────────────
def chrome_path():
    if os.environ.get('CHROME'):
        return os.environ['CHROME']
    for candidate in [Path.home() / '.cache/ms-playwright/chromium_headless_shell-1200/chrome-headless-shell-linux64/chrome-headless-shell',
                      Path('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome')]:
        if candidate.exists():
            return str(candidate)
    for name in ('chromium', 'chromium-browser', 'google-chrome'):
        if shutil.which(name):
            return shutil.which(name)
    raise SystemExit('No Chrome found. Set CHROME to a Chrome or chrome-headless-shell binary.')


def render(chrome, work, job):
    out, doc, W, H, scale = job
    src = work / (out.as_posix().replace('/', '__') + '.html')
    src.write_text(doc)
    out.parent.mkdir(parents=True, exist_ok=True)
    cmd = [chrome, '--headless', '--no-sandbox', '--hide-scrollbars', '--allow-file-access-from-files', '--virtual-time-budget=4000',
           f'--force-device-scale-factor={scale}', f'--window-size={W},{H}', f'--screenshot={out}', src.as_uri()]
    subprocess.run(cmd, check=True, capture_output=True, timeout=120)
    return out


def jobs(only, stamp):
    out = []
    add = lambda group, path, doc, W, H, scale=1: (only in (None, group)) and out.append((HERE / path, doc, W, H, scale))
    add('stand-ins', f'stand-ins/{NFC_RENDER.name}', nfc_render(), 1600, 1200)
    add('stand-ins', f'stand-ins/{QR_RENDER.name}', qr_render(), 1600, 1200)
    for slug, caption, sub, fn, held in STORE:
        for size in STORE_SIZES:
            for scheme in ('light', 'dark'):
                W, H = STORE_SIZES[size]
                add('app-store', f'app-store/{size}in/{scheme}/{slug}.png', store_shot(fn, caption, sub, scheme, size, held, stamp), W, H, 3)
    for n in range(1, 5):
        add('x-thread', f'x-thread/1080x1080/frame-{n}.png', x_frame(n, 1080, 1080, stamp), 1080, 1080)
        add('x-thread', f'x-thread/1080x1920/frame-{n}.png', x_frame(n, 1080, 1920, stamp), 1080, 1920)
    for scheme in ('light', 'dark'):
        add('x-card', f'x-card/days-locked-12-{scheme}.png', days_card(scheme, stamp), 1080, 1080)
    add('x-profile', 'x-profile/x-profile-400.png', x_profile(stamp), 400, 400)
    add('x-profile', 'x-profile/x-header-1500x500-hook.png', x_header(True, stamp), 1500, 500)
    add('x-profile', 'x-profile/x-header-1500x500-plain.png', x_header(False, stamp), 1500, 500)
    for scheme in ('light', 'dark'):
        add('og', f'og/og-1200x630-hook-{scheme}.png', og(scheme, True, stamp), 1200, 630)
        add('og', f'og/og-1200x630-plain-{scheme}.png', og(scheme, False, stamp), 1200, 630)
    for shot in SHOTS:
        add('storyboard', f'storyboard/shot-{shot[0]:02d}.png', shot_frame(shot, stamp), 1080, 1920)
    return out


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--only', choices=['stand-ins', 'app-store', 'x-thread', 'x-card', 'x-profile', 'og', 'storyboard'])
    parser.add_argument('--no-stamp', action='store_true', help='leave the draft stamps off (gate stamps stay)')
    args = parser.parse_args()
    chrome = chrome_path()
    todo = jobs(args.only, not args.no_stamp)
    # The stand-ins first: the X thread frames read them from disk.
    first = [job for job in todo if job[0].parent == STAND_INS]
    rest = [job for job in todo if job[0].parent != STAND_INS]
    with tempfile.TemporaryDirectory() as tmp, ThreadPoolExecutor(6) as pool:
        for batch in (first, rest):
            for done in pool.map(lambda job: render(chrome, Path(tmp), job), batch):
                print(done.relative_to(ROOT))
    print(f'{len(todo)} images')


if __name__ == '__main__':
    main()
