#!/usr/bin/env python3
"""OpenBrick's brick-wall brand art, from one generator. Standard library only.

  python3 Native/Design/brand/build_brand.py            write the SVG sources and the mockup board
  python3 Native/Design/brand/build_brand.py --check    fail if a committed file is out of date

It writes the SVG sources beside this file and docs/design/mockups/brand-round2.html. The rules it
follows are in docs/design/BRAND-SYSTEM.md. The numbers match the app's drawing
(Sources/StillApp/BrickWallView.swift): one brick is 28 by 13, mortar is 3, courses are 16 apart.
Every colour is a token from docs/design/DIRECTION.md or the scene palettes below, light then dark.
Original art: no other brand's assets, and no typeset text in any exported image (the wordmark is drawn).
"""
import math
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
BOARD = ROOT / 'docs/design/mockups/brand-round2.html'

# ───────────────────────── tokens (light, dark) ─────────────────────────
CANVAS = ('#FFFFFF', '#0F1117')
WASH = ('#F5F3EE', '#191C25')
HAIRLINE = ('#E6E2DA', '#262A34')
INK = ('#16161B', '#F3F1EC')
INK2 = ('#4A4852', '#B7B4BF')
INK3 = ('#6A6772', '#8E8B97')
BRICK = ('#B0432A', '#F0896B')
PILL = ('#EEECE6', '#242833')

DAY_BRICKS = [('#C2502F', '#A9472C'), ('#B0432A', '#964029'), ('#CF6243', '#B85A3E')]
# On the bare canvas (the mark, the small wall) there is no sky to dim with, so dark mode uses the
# bright brick family around the `brick` token and keeps 3:1 against the night canvas.
CANVAS_BRICKS = [('#C2502F', '#E27A5B'), ('#B0432A', '#F0896B'), ('#CF6243', '#D56F51')]
CANVAS_SHADE, CANVAS_LIGHT = ('#8E3520', '#A9513A'), ('#F0A487', '#FBBBA6')
SHADE, LIGHT, FRESH = ('#8E3520', '#6E2A19'), ('#F0A487', '#E58E70'), ('#EE9A7C', '#C9775B')
NIGHT_BRICKS = [('#7A3E36',) * 2, ('#6C362F',) * 2, ('#864838',) * 2]
MOON, MOON_EYE, MOON_CHEEK = '#F7E7B0', '#8C7A3E', '#EFB8A0'
BIRD, BIRD_WING, BIRD_EYE = ('#56688F', '#8FA3CF'), ('#3F4E70', '#6C7FAB'), ('#16161B', '#0F1117')
FLOWERS = [('#E8578A', '#B0577A'), ('#F2B33D', '#C9A045')]
WALL_SHADOW = ('#2A1E14', '#000000')
RING, RING_LIGHT, KEY_SHADE, KEY_SHINE = ('#8D877C', '#9A98A4'), ('#C9C4BA', '#5A5A66'), ('#7E2F1D', '#9A4A33'), ('#D97A5E', '#F6B19B')

MOODS = {
    'day': dict(sky=[('#BFD8FF', '#1F2F57'), ('#D2E4FF', '#283B69'), ('#E4EFFF', '#33497C')], sun=('#FFD27A', '#E9C46A'), halo=('#FFF0C9', '#3E4E78'),
                cloud=('#FFFFFF', '#46578A'), cloud_shade=('#E3ECF9', '#3A4A7C'),
                hills=[('#CBE6D7', '#22403A'), ('#B4DCC2', '#1D3A2E'), ('#C9EAD3', '#25483A')], grass=('#7DBB93', '#3B7055')),
    'dawn': dict(sky=[('#FFD4C2', '#2C2340'), ('#FFE2D2', '#3A2C4C'), ('#FFEFE4', '#4A3757')], sun=('#FFBE7A', '#E8A06A'), halo=('#FFE3C4', '#5A3F5A'),
                 cloud=('#FFF8F2', '#5A4868'), cloud_shade=('#FBE3D6', '#4A3A5A'),
                 hills=[('#E2E6CC', '#2C3A34'), ('#CFE2C0', '#26372E'), ('#DCEDCF', '#2E4437')], grass=('#97BF8E', '#4A6E55')),
    'gold': dict(sky=[('#FFC7A0', '#4A2C36'), ('#FFD8BA', '#5A3640'), ('#FFE8D4', '#6B434A')], sun=('#FFAE52', '#E9A15A'), halo=('#FFD9AE', '#6E4A48'),
                 cloud=('#FFF3E8', '#7A5858'), cloud_shade=('#F8DCC8', '#664848'),
                 hills=[('#E4E0BC', '#3A3B2C'), ('#D2DFB2', '#323A28'), ('#E0EBC4', '#3B4630')], grass=('#A3BE80', '#66764A')),
    # Dusk is new in round 2: the sun has set, the sky runs lilac to peach and the first stars are out.
    'dusk': dict(sky=[('#CBC2F4', '#221E46'), ('#E4D5F6', '#33274F'), ('#FFDCCB', '#4D3258')], sun=None, halo=None,
                 cloud=('#FBF0F6', '#4B3D66'), cloud_shade=('#E6D3E8', '#3D3157'),
                 hills=[('#C9D6D6', '#26333B'), ('#B2CCC3', '#20302F'), ('#C4DBCD', '#293F3A')], grass=('#7FAA93', '#46685A')),
    'grey': dict(sky=[('#CDD2DA', '#1F232B'), ('#D9DDE3', '#272C35'), ('#E5E8EC', '#30353F')], sun=None, halo=None,
                 cloud=('#F1F2F4', '#3C424D'), cloud_shade=('#C9CED6', '#323842'),
                 hills=[('#CFD8D2', '#26302B'), ('#BCCCC2', '#212A25'), ('#CCD9D0', '#29342E')], grass=('#94A99C', '#43574B')),
    'night': dict(sky=[('#111932', '#0A0F22'), ('#172140', '#0F1630'), ('#1E2A4D', '#141D3C')], sun=None, halo=None, cloud=None, cloud_shade=None,
                  hills=[('#1A2D33',) * 2, ('#16282A',) * 2, ('#1C3430',) * 2], grass=('#2C4E42',) * 2,
                  bricks=NIGHT_BRICKS, shade=('#4A2520',) * 2, light=('#9C5E4C',) * 2, fresh=('#9C5E4C',) * 2),
    'canvas': dict(sky=[CANVAS] * 3, sun=None, halo=None, cloud=None, cloud_shade=None, hills=[CANVAS] * 3, grass=INK3,
                   bricks=CANVAS_BRICKS, shade=CANVAS_SHADE, light=CANVAS_LIGHT, fresh=FRESH),
    # The tinted app icon is a grey image that iOS tints. Not used anywhere else.
    'grey-scale': dict(sky=[('#0C0C0C',) * 2, ('#111111',) * 2, ('#171717',) * 2], sun=('#F4F4F4',) * 2, halo=('#2E2E2E',) * 2,
                       cloud=('#3A3A3A',) * 2, cloud_shade=('#2C2C2C',) * 2,
                       hills=[('#262626',) * 2, ('#202020',) * 2, ('#2B2B2B',) * 2], grass=('#4C4C4C',) * 2,
                       bricks=[('#DADADA',) * 2, ('#BDBDBD',) * 2, ('#EDEDED',) * 2], shade=('#8A8A8A',) * 2, light=('#FFFFFF',) * 2, fresh=('#FFFFFF',) * 2,
                       shadow=('#000000',) * 2),
}
SCHEMES = ('light', 'dark')


def pal(mood, scheme):
    """One mood's colours for one scheme, as plain hex."""
    i = SCHEMES.index(scheme)
    source = MOODS[mood]
    pick = lambda pair: None if pair is None else pair[i]
    return dict(
        mood=mood, scheme=scheme,
        sky=[pick(c) for c in source['sky']], sun=pick(source['sun']), halo=pick(source['halo']),
        cloud=pick(source['cloud']), cloud_shade=pick(source['cloud_shade']),
        hills=[pick(c) for c in source['hills']], grass=pick(source['grass']),
        bricks=[pick(c) for c in source.get('bricks', DAY_BRICKS)],
        shade=pick(source.get('shade', SHADE)), light=pick(source.get('light', LIGHT)), fresh=pick(source.get('fresh', FRESH)),
        shadow=pick(source.get('shadow', WALL_SHADOW)), canvas=CANVAS[i], wash=WASH[i], ink=INK[i], brick=BRICK[i],
        flowers=[c[i] for c in FLOWERS], bird=BIRD[i], bird_wing=BIRD_WING[i], bird_eye=BIRD_EYE[i],
        ring=RING[i], ring_light=RING_LIGHT[i], key_shade=KEY_SHADE[i], key_shine=KEY_SHINE[i],
    )


# ───────────────────────── contrast (WCAG 2.x) ─────────────────────────
def luminance(colour):
    r, g, b = (int(colour[i:i + 2], 16) / 255 for i in (1, 3, 5))
    f = lambda c: c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4
    return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b)


def contrast(a, b):
    high, low = sorted((luminance(a), luminance(b)), reverse=True)
    return (high + 0.05) / (low + 0.05)


# (what, foreground, background, minimum). The wordmark is large display lettering, so 3:1 is its
# floor (WCAG large text); it is still drawn in one colour on art so it clears 4.5:1 there.
CONTRAST_PAIRS = [
    ('wordmark "open" (ink) on canvas, light', INK[0], CANVAS[0], 4.5),
    ('wordmark "brick" on canvas, light', BRICK[0], CANVAS[0], 4.5),
    ('wordmark "open" (ink) on canvas, dark', INK[1], CANVAS[1], 4.5),
    ('wordmark "brick" on canvas, dark', BRICK[1], CANVAS[1], 4.5),
    ('wordmark "brick" on wash, light', BRICK[0], WASH[0], 4.5),
    ('wordmark "brick" on wash, dark', BRICK[1], WASH[1], 4.5),
    ('one-colour wordmark (ink) on day sky, top band', INK[0], MOODS['day']['sky'][0][0], 4.5),
    ('one-colour wordmark (ink) on dusk sky, top band', INK[0], MOODS['dusk']['sky'][0][0], 4.5),
    ('one-colour wordmark (ink) on dawn sky, top band', INK[0], MOODS['dawn']['sky'][0][0], 4.5),
    ('one-colour wordmark (light ink) on night sky, low band', INK[1], MOODS['night']['sky'][2][0], 4.5),
    ('one-colour wordmark (light ink) on dark day sky, low band', INK[1], MOODS['day']['sky'][2][1], 4.5),
    ('mark: the lightest brick on canvas, light (graphic)', CANVAS_BRICKS[2][0], CANVAS[0], 3.0),
    ('mark: the darkest brick on canvas, dark (graphic)', CANVAS_BRICKS[2][1], CANVAS[1], 3.0),
    ('wall on day sky horizon band, light (decoration)', DAY_BRICKS[2][0], MOODS['day']['sky'][2][0], 3.0),
    ('light scene: lightest brick on dusk horizon band (decoration)', DAY_BRICKS[2][0], MOODS['dusk']['sky'][2][0], 2.9),
    ('light scene: lightest brick on day sky mid band (decoration)', DAY_BRICKS[2][0], MOODS['day']['sky'][1][0], 2.9),
    ('light scene: lightest brick on day middle hill (decoration)', DAY_BRICKS[2][0], MOODS['day']['hills'][1][0], 2.5),
    ('light scene: lightest brick on dusk middle hill (decoration)', DAY_BRICKS[2][0], MOODS['dusk']['hills'][1][0], 2.2),
    ('night wall on night sky (decoration; the darkest brick)', NIGHT_BRICKS[1][0], MOODS['night']['sky'][2][1], 1.5),
    ('key tag on wall close-up (canvas on brick), light', CANVAS[0], DAY_BRICKS[2][0], 3.0),
    # Dark-mode scenes are the A2 palette as shipped: the wall is dim against a dim sky and is under
    # 3:1. It is decoration there, always with words beside it. Listed so the numbers are on record.
    ('dark scene: the darkest brick on the dark day sky (decoration)', DAY_BRICKS[1][1], MOODS['day']['sky'][2][1], 1.2),
    ('dark scene: the lightest brick on the dark day sky (decoration)', DAY_BRICKS[2][1], MOODS['day']['sky'][2][1], 1.2),
    ('dark scene: the lightest brick on the dark near hill (decoration)', DAY_BRICKS[2][1], MOODS['day']['hills'][1][1], 1.2),
]


def contrast_report():
    lines, failures = [], []
    for what, fg, bg, floor in CONTRAST_PAIRS:
        ratio = contrast(fg, bg)
        ok = ratio >= floor
        lines.append((what, fg, bg, ratio, floor, ok))
        if not ok:
            failures.append(f'{what}: {ratio:.2f} is under {floor}')
    return lines, failures


# ───────────────────────── small helpers ─────────────────────────
def n(value):
    """A number as SVG wants it: at most 2 decimals, no trailing zeros."""
    text = f'{value:.2f}'.rstrip('0').rstrip('.')
    return '0' if text in ('-0', '') else text


def rect(x, y, w, h, fill, rx=0, extra=''):
    r = f' rx="{n(rx)}"' if rx else ''
    return f'<rect x="{n(x)}" y="{n(y)}" width="{n(w)}" height="{n(h)}"{r} fill="{fill}"{extra}/>'


def circle(cx, cy, r, fill, extra=''):
    return f'<circle cx="{n(cx)}" cy="{n(cy)}" r="{n(r)}" fill="{fill}"{extra}/>'


def group(body, transform='', extra=''):
    t = f' transform="{transform}"' if transform else ''
    return f'<g{t}{extra}>{body}</g>'


def place(body, x, y, scale=1, rotate=0):
    """Puts a drawing made around its own origin at x, y."""
    t = f'translate({n(x)} {n(y)})'
    if rotate:
        t += f' rotate({n(rotate)})'
    if scale != 1:
        t += f' scale({n(scale)})'
    return group(body, t)


def pixels(rows, x, y, cell, colours):
    """Pixel art: square cells, the only square thing. Runs along a row are merged, and each run
    overlaps the next by a hair so no seam shows when the art is scaled."""
    out = []
    for r, row in enumerate(rows):
        c = 0
        while c < len(row):
            ch = row[c]
            run = 1
            while c + run < len(row) and row[c + run] == ch:
                run += 1
            if ch in colours:
                out.append(rect(x + c * cell, y + r * cell, run * cell + cell * 0.04, cell * 1.04, colours[ch]))
            c += run
    return ''.join(out)


MOON_ROWS = ['...XXXX...', '..XXXXXX..', '.XXXXXXXX.', 'XXXXXXXXXX', 'XXeeXXeeXX', 'XXXXXXXXXX', 'XXXXccXXXX', '.XXXXXXXX.', '..XXXXXX..', '...XXXX...']
BIRD_ROWS = ['..BB....', '.BBBBEK.', 'BBBBBB..', '.WBBBB..', '..L..L..']
STARS = [(28, 26, 2), (60, 14, 1.5), (104, 38, 2), (146, 18, 1.5), (192, 30, 2), (226, 12, 1.5), (54, 60, 1.5), (172, 56, 1.5), (332, 58, 2), (240, 48, 1.5), (12, 48, 1.5)]
DUSK_STARS = [(300, 22, 2), (258, 40, 1.5), (322, 54, 1.5)]


def moon(x, y, cell):
    return pixels(MOON_ROWS, x, y, cell, {'X': MOON, 'e': MOON_EYE, 'c': MOON_CHEEK})


# ───────────────────────── the wall ─────────────────────────
BW, BH, MORTAR, PITCH = 28, 13, 3, 16
HALF = (BW - MORTAR) / 2


def wall_width(cols):
    return cols * (BW + MORTAR) - MORTAR


def wall_height(rows):
    return (rows - 1) * PITCH + BH


def slots(row, cols=5):
    """Where each brick of a course sits, from x = 0. Odd courses start and end with a half brick."""
    if row % 2 == 0:
        return [(i * (BW + MORTAR), BW) for i in range(cols)]
    return [(0, HALF)] + [(HALF + MORTAR + i * (BW + MORTAR), BW) for i in range(cols - 1)] + [(HALF + MORTAR + (cols - 1) * (BW + MORTAR), HALF)]


def brick(x, y, w, face, p, flat=False):
    """A brick: a face, a darker base and a light top edge. `flat` leaves the two details off (small sizes)."""
    out = rect(x, y, w, BH, face, 2.2)
    if not flat:
        out += rect(x + 1, y + BH - 3, w - 2, 2.4, p['shade'], 1)
        out += rect(x + 2, y + 1.4, max(w - 8, 3), 1.4, p['light'], 0.7, ' opacity=".7"')
    return out


# Which bricks leave the wall for n gaps, as (course from the bottom, position). Mirrors
# StillCore BrickWallLayout.missing(count:). Never more than 5: the wall is never shown ruined.
GAP_SLOTS = {0: [], 1: [(2, 2)], 2: [(2, 1), (2, 3)], 3: [(2, 0), (2, 2), (2, 4)], 4: [(2, 0), (2, 2), (2, 4), (1, 2)], 5: [(2, 0), (2, 2), (2, 4), (1, 2), (1, 3)]}


def wall(p, cols=5, rows=3, missing=(), fresh=(), flat=False):
    """A wall with its top-left corner at 0, 0. Courses count from the bottom."""
    out = []
    for row in range(rows):
        y = (rows - 1 - row) * PITCH
        for position, (x, w) in enumerate(slots(row, cols)):
            if (row, position) in missing:
                continue
            face = p['fresh'] if row in fresh else p['bricks'][(position + row) % 3]
            out.append(brick(x, y, w, face, p, flat))
    return ''.join(out)


def standing_wall(p, cx, foot, k, cols=5, rows=3, gaps=0, fresh=(), lying=None, bird=False, shadow=True, flat=False):
    """A wall standing on the ground: centred on cx with its foot at `foot`, k pixels to a unit."""
    width, height = wall_width(cols), wall_height(rows)
    body = ''
    if shadow:
        body += f'<ellipse cx="0" cy="0" rx="{n(width / 2 + 16)}" ry="4.5" fill="{p["shadow"]}" opacity=".2"/>'
    missing = GAP_SLOTS[min(max(gaps, 0), 5)] if cols == 5 and rows >= 3 else ([(rows - 1, cols // 2)] if gaps else [])
    body += group(wall(p, cols, rows, missing, fresh, flat), f'translate({n(-width / 2)} {n(-1 - height)})')
    if lying if lying is not None else gaps > 0:
        # The missing brick lies in the grass to the right, as in the app.
        body += group(brick(-BW / 2, -BH / 2, BW, p['bricks'][0], p, flat), f'translate({n(width / 2 + 41)} 10.5) rotate(-11)')
    if bird:
        body += pixels(BIRD_ROWS, width / 2 - 35, -1 - height - 12.5, 2.4, {'B': p['bird'], 'E': p['bird_eye'], 'K': p['sun'] or MOON, 'W': p['bird_wing'], 'L': p['bird_eye']})
    return place(body, cx, foot, k)


# ───────────────────────── the key tag ─────────────────────────
def key_tag(p, disc=None, hole=None, waves=None, ring=None, ring_light=None, shade=None, shine=None, ground_shadow=True):
    """The key: a round NFC tag on a keyring, in a 120 by 132 box (the app's OpenBrickKeyTag)."""
    disc, hole, waves = disc or p['brick'], hole or p['canvas'], waves or p['canvas']
    ring, ring_light, shade, shine = ring or p['ring'], ring_light or p['ring_light'], shade or p['key_shade'], shine or p['key_shine']
    out = ''
    if ground_shadow:
        out += f'<ellipse cx="60" cy="124" rx="30" ry="4" fill="{p["shadow"]}" opacity=".2"/>'
    out += f'<circle cx="60" cy="16" r="10" fill="none" stroke="{ring}" stroke-width="5"/>'
    if ring_light != 'none':
        out += f'<circle cx="60" cy="16" r="10" fill="none" stroke="{ring_light}" stroke-width="1.6"/>'
    out += rect(56.5, 24, 7, 20, ring, 2)
    out += circle(60, 80, 40, shade) + circle(60, 77, 40, disc)
    if shine != 'none':
        # An arc of the rim from 205 to 250 degrees, radius 34.
        a, b = math.radians(205), math.radians(250)
        out += (f'<path d="M{n(60 + 34 * math.cos(a))} {n(77 + 34 * math.sin(a))}A34 34 0 0 1 {n(60 + 34 * math.cos(b))} {n(77 + 34 * math.sin(b))}" '
                f'fill="none" stroke="{shine}" stroke-width="5" stroke-linecap="round"/>')
    out += circle(60, 52, 7, hole)
    arcs = ''.join(f'M{n(60 - r)} 84A{r} {r} 0 0 1 {n(60 + r)} 84' for r in (6, 12, 18))
    out += f'<path d="{arcs}" fill="none" stroke="{waves}" stroke-width="3" stroke-linecap="round" opacity=".9"/>'
    return out


# ───────────────────────── sky and land ─────────────────────────
def cloud(p, x, y, scale):
    body = (rect(-26, 2, 56, 14, p['cloud_shade'], 7) + circle(-12, 2, 11, p['cloud']) + circle(6, -4, 14, p['cloud'])
            + circle(21, 4, 9, p['cloud']) + rect(-24, 2, 52, 11, p['cloud'], 5.5))
    return place(body, x, y, scale)


def landscape(p, W, H, base, s, sun=None, moon_at=None, stars=(), clouds=(), details=True, hills=True):
    """Sky, hills and grass. The ground under the wall is at `base`; `s` is pixels to one scene unit,
    up and down. Across, the scene's 350 units stretch over W. With W=350, H=190, base=150, s=1 this
    is the app's scene exactly."""
    fx = W / 350
    Y = lambda y: base + (y - 150) * s
    X = lambda x: x * fx
    top = Y(115)
    out = rect(0, 0, W, H, p['sky'][0]) + rect(0, top * 0.4, W, H - top * 0.4, p['sky'][1]) + rect(0, top * 0.8, W, H - top * 0.8, p['sky'][2])
    for x, y, size, opacity in stars:
        out += rect(x, y, size, size, MOON, extra=f' opacity="{n(opacity)}"')
    if moon_at:
        out += moon(*moon_at)
    if sun and p['sun']:
        x, y, r = sun
        out += circle(x, y, r * 30 / 18, p['halo']) + circle(x, y, r, p['sun'])
    for x, y, scale in clouds:
        if p['cloud']:
            out += cloud(p, x, y, scale)
    if not hills:
        return out
    curves = [
        f'M0 {n(Y(120))}C{n(X(50))} {n(Y(104))} {n(X(110))} {n(Y(106))} {n(X(160))} {n(Y(116))}S{n(X(270))} {n(Y(100))} {n(W)} {n(Y(112))}',
        f'M0 {n(Y(138))}C{n(X(70))} {n(Y(124))} {n(X(150))} {n(Y(128))} {n(X(210))} {n(Y(136))}S{n(X(310))} {n(Y(128))} {n(W)} {n(Y(134))}',
        f'M0 {n(Y(152))}C{n(X(90))} {n(Y(144))} {n(X(240))} {n(Y(146))} {n(W)} {n(Y(150))}',
    ]
    for curve, fill in zip(curves, p['hills']):
        out += f'<path d="{curve}V{n(H)}H0Z" fill="{fill}"/>'
    if details:
        tufts = ''
        for x, y in [(54, 168), (88, 162), (258, 160), (300, 174), (140, 172), (196, 176)]:
            x0, y0 = X(x), Y(y)
            if y0 > H - 4 * s:
                continue
            tufts += f'M{n(x0)} {n(y0)}l{n(2 * s)} {n(-6 * s)}l{n(2 * s)} {n(6 * s)}l{n(2 * s)} {n(-4 * s)}l{n(s)} {n(4 * s)}'
        if tufts:
            out += f'<path d="{tufts}" fill="none" stroke="{p["grass"]}" stroke-width="{n(1.4 * s)}" stroke-linecap="round" stroke-linejoin="round"/>'
        for index, (x, y) in enumerate([(40, 166), (64, 172), (292, 170), (318, 164), (262, 176), (24, 178)]):
            if Y(y) < H - 4 * s:
                out += rect(X(x), Y(y), 2.2 * s, 2.2 * s, p['flowers'][index % 2])
    return out


def far_hill_curve(W, base, s):
    """The far hill's outline alone (the first curve of landscape), for clipping."""
    fx = W / 350
    Y = lambda y: base + (y - 150) * s
    X = lambda x: x * fx
    return f'M0 {n(Y(120))}C{n(X(50))} {n(Y(104))} {n(X(110))} {n(Y(106))} {n(X(160))} {n(Y(116))}S{n(X(270))} {n(Y(100))} {n(W)} {n(Y(112))}'


def night_stars(W=350, s=1, limit_y=None):
    out = []
    for index, (x, y, size) in enumerate(STARS):
        opacity = 0.6 + 0.4 * math.cos(index * 1.7)
        if limit_y is None or y * s < limit_y:
            out.append((x * W / 350, y * s, size * s, opacity))
    return out


SCENE_W, SCENE_H = 350, 190


def scene(mood, scheme, gaps=0, key=False, bird=False, wall_rows=3, fresh=()):
    """The app's scene, 350 by 190: the reference drawing. The SwiftUI component draws the same thing."""
    p = pal(mood, scheme)
    sun = {'day': (284, 46, 18), 'dawn': (268, 98, 18), 'gold': (46, 96, 18)}.get(mood)
    stars, moon_at, clouds = (), None, ()
    if mood == 'night':
        stars, moon_at = night_stars(), (266, 22, 3.2)
    elif mood == 'grey':
        clouds = [(90, 52, 1.5), (250, 40, 1.8), (170, 76, 1.2)]
    else:
        clouds = [(72, 50, 1), (196, 30, 0.7)]
        if mood == 'dusk':
            stars = [(x, y, size, 0.9) for x, y, size in DUSK_STARS]
    out = landscape(p, SCENE_W, SCENE_H, 150, 1, sun=sun, moon_at=moon_at, stars=stars, clouds=clouds)
    out += standing_wall(p, 173, 150, 1.22, rows=wall_rows, gaps=gaps, fresh=fresh, bird=bird)
    if key:
        out += scene_key(p, mood)
    return out


def scene_key(p, mood, s=1, x0=0, y0=0):
    """The key standing at the foot of the wall, on the side away from a low sun."""
    left = mood != 'gold'
    cx = 50 if left else 298
    return group(group(key_tag(p), 'scale(.6) translate(-60 -124)'), f'translate({n(x0 + cx * s)} {n(y0 + 153 * s)}) scale({n(s)}) rotate({6 if left else -6})')


# ───────────────────────── the wordmark (drawn, not typeset) ─────────────────────────
# Lowercase "openbrick" on one stroke: x-height 100, stroke 18, round ends. Bowls are circles of
# radius 41 (centre line), arches are radius 34. The dot of the i is a small brick.
STROKE = 18
R = 41
BOWL = lambda cx: f'M{n(cx - R)} -50a{R} {R} 0 1 0 {2 * R} 0a{R} {R} 0 1 0 {-2 * R} 0'
A40 = (R * math.cos(math.radians(40)), R * math.sin(math.radians(40)))
GLYPHS = {
    'o': (100, BOWL(50)),
    'p': (100, 'M9 -91V36' + BOWL(50)),
    'e': (100, f'M9 -50H91A{R} {R} 0 1 0 {n(50 + A40[0])} {n(-50 + A40[1])}'),
    'n': (86, 'M9 -9V-91M9 -57A34 34 0 0 1 77 -57V-9'),
    'b': (100, 'M9 -141V-9' + BOWL(50)),
    'r': (65, f'M9 -9V-91M9 -57A34 34 0 0 1 {n(43 + 34 * math.cos(math.radians(68)))} {n(-57 - 34 * math.sin(math.radians(68)))}'),
    'i': (18, 'M9 -91V-9'),
    'c': (91, f'M{n(50 + A40[0])} {n(-50 - A40[1])}A{R} {R} 0 1 0 {n(50 + A40[0])} {n(-50 + A40[1])}'),
    'k': (74, 'M9 -141V-9M61 -91L9 -42M31 -62L65 -9'),
}
# The gap after each letter of "openbrick", by the shapes that meet.
GAPS_AFTER = [15, 11, 13, 22, 13, 9, 15, 11, 0]
WORD = 'openbrick'


def wordmark_width():
    return sum(GLYPHS[ch][0] for ch in WORD) + sum(GAPS_AFTER)


def wordmark(ink, brick_colour=None):
    """The wordmark with its baseline at y = 0 and its left edge at x = 0. Ascender top is -150,
    descender 45. One colour when `brick_colour` is None (on art); otherwise "open" in ink and
    "brick" in brick (on canvas or wash)."""
    brick_colour = brick_colour or ink
    out, x = [], 0
    for index, ch in enumerate(WORD):
        width, d = GLYPHS[ch]
        colour = ink if index < 4 else brick_colour
        body = f'<path d="{d}" fill="none" stroke="{colour}" stroke-width="{STROKE}" stroke-linecap="round" stroke-linejoin="round"/>'
        if ch == 'i':
            body += rect(-4, -137, 26, 14, colour, 3)
        out.append(group(body, f'translate({n(x)} 0)'))
        x += width + GAPS_AFTER[index]
    return ''.join(out)


WM_W = wordmark_width()


def mark(p, flat=False):
    """The mark: four bricks in two offset courses, 59 by 29 units, top-left at 0, 0. Two whole
    bricks sit on a half, a whole and a half, as in the app's header."""
    top = ''.join(brick(x, 0, w, p['bricks'][i % 3], p, flat) for i, (x, w) in enumerate(slots(0, 2)))
    foot = ''.join(brick(x, PITCH, w, p['bricks'][(i + 1) % 3], p, flat) for i, (x, w) in enumerate(slots(1, 2)))
    return top + foot


def lockup(p, two_tone=True, height=100):
    """The mark beside the wordmark, as one row. Origin top-left; returns (svg, width, height)."""
    k = 150 / 29 * 0.74          # the mark stands as tall as the x-height plus a little
    mark_w, mark_h = 59 * k, 29 * k
    body = place(mark(p), 0, 150 - 50 - mark_h / 2, k)
    body += place(wordmark(p['ink'], p['brick'] if two_tone else None), mark_w + 44, 150)
    total_w = mark_w + 44 + WM_W
    scale = height / 195
    return group(body, f'scale({n(scale)})'), total_w * scale, 195 * scale


# ───────────────────────── app icons (1024) ─────────────────────────
ICON = 1024


def icon_a(variant):
    """Direction A, "open sky": the drawing itself. A small wall on the meadow under the sky."""
    mood = {'light': 'day', 'dark': 'night', 'tinted': 'grey-scale'}[variant]
    p = pal(mood, 'dark' if variant == 'dark' else 'light')
    base, s = 772, 5.4
    if variant == 'dark':
        stars = [(120, 150, 16, .9), (300, 96, 12, .7), (236, 300, 12, .8), (470, 170, 16, .9), (560, 330, 12, .6), (860, 420, 12, .8), (150, 440, 12, .6)]
        out = landscape(p, ICON, ICON, base, s, moon_at=(642, 134, 24), stars=stars, details=False)
    else:
        out = landscape(p, ICON, ICON, base, s, sun=(742, 258, 104), clouds=[(250, 290, 4.2)] if variant == 'light' else [], details=False)
    if variant == 'dark':
        # Under the night sky the icon's wall keeps the dark-mode day bricks, so it still reads at 40 px.
        day = pal('day', 'dark')
        p = dict(p, bricks=day['bricks'], shade=day['shade'], light=day['light'])
    out += standing_wall(p, 512, base, 6.9, cols=3, rows=3)
    return out


def icon_b(variant):
    """Direction B, "four bricks": the mark alone on the canvas."""
    if variant == 'tinted':
        p = pal('grey-scale', 'light')
        ground = '#0A0A0A'
    else:
        p = pal('canvas', variant)
        ground = p['canvas']
    k = 12.4
    out = rect(0, 0, ICON, ICON, ground)
    out += f'<ellipse cx="512" cy="{n(512 + 29 * k / 2 + 12)}" rx="{n(59 * k / 2 + 60)}" ry="26" fill="{p["shadow"]}" opacity="{".5" if variant != "light" else ".14"}"/>'
    out += place(mark(p), 512 - 59 * k / 2, 512 - 29 * k / 2, k)
    return out


_clip_count = 0


def brick_field(p, W, H, k, mortar, x_offset=0, y_offset=0):
    """A close-up of the wall that runs off every edge: bricks on a mortar ground, clipped to W by H."""
    global _clip_count
    _clip_count += 1
    clip = f'field{_clip_count}'
    rows = int(H / (PITCH * k)) + 3
    cols = int(W / ((BW + MORTAR) * k)) + 3
    body = ''
    for row in range(rows):
        y = (row - 1) * PITCH
        shift = 0 if row % 2 == 0 else -(BW + MORTAR) / 2
        for col in range(-1, cols):
            body += brick(col * (BW + MORTAR) + shift, y, BW, p['bricks'][(col + row * 2) % 3], p)
    return (f'<clipPath id="{clip}"><rect width="{n(W)}" height="{n(H)}"/></clipPath>'
            + group(rect(0, 0, W, H, mortar) + place(body, x_offset, y_offset, k), extra=f' clip-path="url(#{clip})"'))


def icon_c(variant):
    """Direction C, "the only key": the key tag on a close-up of the wall."""
    if variant == 'light':
        p, mortar, tag = pal('day', 'light'), '#F6DCCD', dict(disc='#FFFFFF', hole='#B0432A', waves='#B0432A', ring='#FFFFFF', ring_light='none', shade='#8E3520', shine='none')
    elif variant == 'dark':
        p, mortar, tag = pal('night', 'dark'), '#0F1117', dict(disc='#F3F1EC', hole='#6C362F', waves='#6C362F', ring='#F3F1EC', ring_light='none', shade='#241311', shine='none')
    else:
        p = pal('grey-scale', 'light')
        p = dict(p, bricks=['#5A5A5A', '#4C4C4C', '#666666'], shade='#3A3A3A', light='#808080')
        mortar, tag = '#0A0A0A', dict(disc='#FFFFFF', hole='#4C4C4C', waves='#4C4C4C', ring='#FFFFFF', ring_light='none', shade='#1C1C1C', shine='none')
    k = 10.4
    # A full brick is centred behind the tag in the even courses.
    out = brick_field(p, ICON, ICON, k, mortar, x_offset=512 - BW * k / 2 - 2 * (BW + MORTAR) * k, y_offset=512 - BH * k / 2 - 2 * PITCH * k + PITCH * k)
    scale = 5.5
    out += place(key_tag(p, ground_shadow=False, **tag), 512 - 60 * scale, 548 - 77 * scale, scale)
    return out


ICONS = {'a': icon_a, 'b': icon_b, 'c': icon_c}
DIRECTION_NAMES = {'a': 'open sky', 'b': 'four bricks', 'c': 'the only key'}


# ───────────────────────── X header (1500 by 500) ─────────────────────────
def header_a():
    """One wall, a changing sky: day, dusk and night across the banner in three flat zones."""
    W, H, base, s = 1500, 500, 372, 2.5
    zones = [('day', 0, 520), ('dusk', 520, 980), ('night', 980, 1500)]
    out = ''
    for index, (mood, x0, x1) in enumerate(zones):
        p = pal(mood, 'light')
        sun = (250, 118, 44) if mood == 'day' else None
        moon_at = (1252, 70, 8) if mood == 'night' else None
        stars = [(x, y, size, o) for x, y, size, o in night_stars(W, 2.4, 230) if x > 990] if mood == 'night' else (
            [(900, 66, 5, .9), (812, 124, 4, .8)] if mood == 'dusk' else ())
        clouds = {'day': [(430, 150, 2.1), (96, 74, 1.5)], 'dusk': [(640, 96, 1.7)]}.get(mood, [])
        body = landscape(p, W, H, base, s, sun=sun, moon_at=moon_at, stars=stars, clouds=clouds)
        if mood == 'dusk':
            body += standing_wall(p, 750, base, 2.5, bird=True)
        out += f'<clipPath id="ha{index}"><rect x="{x0}" y="0" width="{x1 - x0}" height="{H}"/></clipPath>' + group(body, extra=f' clip-path="url(#ha{index})"')
    return out


def header_b():
    """The canvas, the wordmark, and one course of the wall along the foot."""
    W, H = 1500, 500
    p = pal('canvas', 'light')
    out = rect(0, 0, W, H, p['wash'])
    k = 2.6
    out += group(brick_field(dict(p), W, 2 * PITCH * k, k, p['wash'], x_offset=-20, y_offset=PITCH * k + MORTAR * k / 2), f'translate(0 {n(H - 2 * PITCH * k)})')
    scale = 0.62
    out += place(wordmark(p['ink'], p['brick']), 750 - WM_W * scale / 2, 262, scale)
    return out


def header_c():
    """The wall close up, and the key."""
    W, H = 1500, 500
    p = pal('day', 'light')
    out = brick_field(p, W, H, 5.2, '#F6DCCD', x_offset=-60, y_offset=-30)
    tag = dict(disc='#FFFFFF', hole='#B0432A', waves='#B0432A', ring='#FFFFFF', ring_light='none', shade='#8E3520', shine='none')
    scale = 3.1
    out += place(key_tag(p, ground_shadow=False, **tag), 1050 - 60 * scale, 250 - 70 * scale, scale)
    return out


HEADERS = {'a': header_a, 'b': header_b, 'c': header_c}


# ───────────────────────── Open Graph card (1200 by 630) ─────────────────────────
def og_a():
    W, H, base, s = 1200, 630, 478, 3.0
    p = pal('day', 'light')
    out = landscape(p, W, H, base, s, sun=(1010, 150, 56), clouds=[(560, 250, 2.4), (800, 96, 1.6)])
    out += standing_wall(p, 780, base, 3.3, bird=True)
    scale = 0.58
    out += place(wordmark(p['ink']), 84, 84 + 150 * scale, scale)
    return out


def og_b():
    W, H = 1200, 630
    p = pal('canvas', 'light')
    out = rect(0, 0, W, H, p['wash'])
    body, w, h = lockup(p, height=150)
    out += place(body, (W - w) / 2, 210)
    k = 2.6
    out += group(brick_field(dict(p), W, 2 * PITCH * k, k, p['wash'], x_offset=-20, y_offset=PITCH * k + MORTAR * k / 2), f'translate(0 {n(H - 2 * PITCH * k)})')
    return out


def og_c():
    W, H = 1200, 630
    p = pal('day', 'light')
    out = rect(0, 0, W, H, p['canvas'])
    out += group(brick_field(p, W, 290, 5.2, '#F6DCCD', x_offset=-40, y_offset=-20), 'translate(0 340)')
    tag = dict(disc='#FFFFFF', hole='#B0432A', waves='#B0432A', ring=p['ring'], ring_light=p['ring_light'], shade='#8E3520', shine='none')
    scale = 3.3
    out += place(key_tag(p, ground_shadow=False, **tag), 940 - 60 * scale, 150, scale)
    scale = 0.62
    out += place(wordmark(p['ink'], p['brick']), 84, 96 + 150 * scale, scale)
    return out


OGS = {'a': og_a, 'b': og_b, 'c': og_c}


# ───────────────────────── website hero art ─────────────────────────
def hero_a(scheme):
    """A scene band for the foot of the hero, 1200 by 300."""
    W, H, base, s = 1200, 300, 236, 2.3
    mood = 'day' if scheme == 'light' else 'night'
    p = pal(mood, scheme)
    if mood == 'night':
        out = landscape(p, W, H, base, s, moon_at=(980, 34, 6), stars=[(x, y, size, o) for x, y, size, o in night_stars(W, 1.6, 130)])
    else:
        out = landscape(p, W, H, base, s, sun=(1096, 84, 34), clouds=[(250, 92, 1.8), (640, 56, 1.3)])
    out += standing_wall(p, 820, base, 2.5, bird=scheme == 'light')
    return out, W, H


def hero_b(scheme):
    """A course of the wall, as a rule under the hero, 1200 by 84."""
    W, k = 1200, 2.6
    p = pal('canvas', scheme)
    H = 2 * PITCH * k
    return brick_field(dict(p), W, H, k, p['canvas'], x_offset=-20, y_offset=PITCH * k + MORTAR * k / 2), W, H


def hero_c(scheme):
    """The wall close up with the key, a panel 520 by 560 for the side of the hero."""
    W, H = 520, 560
    if scheme == 'light':
        p, mortar = pal('day', 'light'), '#F6DCCD'
        tag = dict(disc='#FFFFFF', hole='#B0432A', waves='#B0432A', ring='#FFFFFF', ring_light='none', shade='#8E3520', shine='none')
    else:
        p, mortar = pal('night', 'dark'), '#0F1117'
        tag = dict(disc='#F3F1EC', hole='#6C362F', waves='#6C362F', ring='#F3F1EC', ring_light='none', shade='#241311', shine='none')
    out = brick_field(p, W, H, 5.2, mortar, x_offset=-70, y_offset=-34)
    scale = 3.0
    out += place(key_tag(p, ground_shadow=False, **tag), W / 2 - 60 * scale, H / 2 - 70 * scale, scale)
    return out, W, H


HEROES = {'a': hero_a, 'b': hero_b, 'c': hero_c}


# ───────────────────────── files ─────────────────────────
def svg(body, w, h, title, desc=''):
    d = f'<desc>{desc}</desc>' if desc else ''
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{n(w)}" height="{n(h)}" viewBox="0 0 {n(w)} {n(h)}" role="img">'
            f'<title>{title}</title>{d}{body}</svg>\n')


def system_art():
    """name -> (body, width, height, title): the drawing system, light and dark."""
    art = {}
    for scheme in SCHEMES:
        p = pal('canvas', scheme)
        k = 8
        art[f'mark-{scheme}'] = (place(mark(p), 12, 12, k), 59 * k + 24, 29 * k + 24, f'OpenBrick mark, four bricks, {scheme}')
        art[f'wordmark-{scheme}'] = (place(wordmark(p['ink'], p['brick']), 20, 170), WM_W + 40, 235, f'OpenBrick wordmark, {scheme}')
        art[f'wordmark-one-colour-{scheme}'] = (place(wordmark(p['ink']), 20, 170), WM_W + 40, 235, f'OpenBrick wordmark in one colour, for use on art, {scheme}')
        body, w, h = lockup(p, height=195)
        art[f'lockup-{scheme}'] = (place(body, 20, 20), w + 40, h + 40, f'OpenBrick mark and wordmark, {scheme}')
        art[f'wall-small-{scheme}'] = (standing_wall(p, 100, 62, 1), 200, 76, f'A small brick wall, {scheme}')
        art[f'wall-small-gap-{scheme}'] = (standing_wall(p, 100, 62, 1, gaps=1, lying=False), 200, 76, f'A small brick wall with one brick missing, {scheme}')
        states = [('day', dict(), 'The wall by day'), ('dusk', dict(), 'The wall at dusk'), ('night', dict(), 'The wall at night, with a sleeping moon'),
                  ('gap', dict(gaps=1), 'The wall with one brick missing, lying in the grass'), ('gap-3', dict(gaps=3), 'The wall with three bricks missing'),
                  ('key', dict(key=True), 'The wall and its key')]
        for name, options, title in states:
            mood = name if name in MOODS else ('dawn' if name == 'key' else 'day')
            art[f'wall-{name}-{scheme}'] = (scene(mood, scheme, **options), SCENE_W, SCENE_H, f'{title}, {scheme}')
    return art


def direction_art():
    art = {}
    for key, name in DIRECTION_NAMES.items():
        for variant in ('light', 'dark', 'tinted'):
            art[f'icon-{key}-{variant}'] = (ICONS[key](variant), ICON, ICON, f'App icon, direction {key.upper()} "{name}", {variant}')
        art[f'x-header-{key}'] = (HEADERS[key](), 1500, 500, f'X header, direction {key.upper()} "{name}"')
        art[f'x-profile-{key}'] = (x_profile(key), ICON, ICON, f'X profile image, direction {key.upper()} "{name}"')
        art[f'og-{key}'] = (OGS[key](), 1200, 630, f'Open Graph card, direction {key.upper()} "{name}"')
        for scheme in SCHEMES:
            body, w, h = HEROES[key](scheme)
            art[f'hero-{key}-{scheme}'] = (body, w, h, f'Website hero art, direction {key.upper()} "{name}", {scheme}')
    # Round 2 showed the light icon as A's profile image; the maintainer found the sun cut off and the wall
    # off centre in the circle. Kept for the board's before and after, not exported.
    art['x-profile-a-before'] = (ICONS['a']('light'), ICON, ICON, 'X profile image, direction A, before: the light app icon in the circle')
    return art


# X crops the profile image to a circle inscribed in the square. In the 1024 drawing space that's a
# circle of radius 512 about (512, 512); everything that matters stays 48 units inside it.
X_CIRCLE_SAFE = 512 - 48
# The wall's foot, its scale, and the sun (x, y, radius). The wall's middle sits 8 below the circle's
# centre, which reads as centred for a thing standing on the ground.
XP_FOOT, XP_WALL_SCALE, XP_SUN = 660, 6.2, (690, 240, 72)
# The cloud (x, y, scale), high enough to stay clear of the wall at 32 px.
XP_CLOUD = (284, 262, 3.0)


def x_profile_a():
    """Direction A drawn for X's circle, not cut from the square icon. The wall sits on the circle's
    centre line, a little low so the ground under it reads, and the sun, halo and all, sits whole in
    the upper right. Nothing that matters falls in the corners the circle cuts off."""
    p = pal('day', 'light')
    out = landscape(p, ICON, ICON, XP_FOOT, 5.0, sun=XP_SUN, clouds=[XP_CLOUD], details=False)
    out += standing_wall(p, 512, XP_FOOT, XP_WALL_SCALE, cols=3, rows=3)
    return out


def x_profile_parts():
    """What must stay inside the circle, as circles (x, y, radius) in the 1024 space: the sun with its
    halo, and the wall's four corners. Checked by `check_x_profile`."""
    x, y, r = XP_SUN
    width, height = wall_width(3) * XP_WALL_SCALE, wall_height(3) * XP_WALL_SCALE
    top = XP_FOOT - 1 - height
    corners = [(512 - width / 2, top), (512 + width / 2, top), (512 - width / 2, XP_FOOT), (512 + width / 2, XP_FOOT)]
    # The ground shadow (16 wall units wider than the wall each side) and the cloud's corners
    # (it spans about -26 to 30 across and -18 to 16 down, in cloud units).
    reach = width / 2 + 16 * XP_WALL_SCALE
    shadow = [(512 - reach, XP_FOOT), (512 + reach, XP_FOOT)]
    cx, cy, k = XP_CLOUD
    cloud = [(cx - 26 * k, cy - 18 * k), (cx + 30 * k, cy - 18 * k), (cx - 26 * k, cy + 16 * k), (cx + 30 * k, cy + 16 * k)]
    return [(x, y, r * 30 / 18)] + [(px, py, 0) for px, py in corners + shadow + cloud]


def check_x_profile():
    """Fails if the sun or the wall of the X profile image reaches the circle's margin."""
    for x, y, r in x_profile_parts():
        reach = math.hypot(x - 512, y - 512) + r
        if reach > X_CIRCLE_SAFE:
            raise SystemExit(f'X profile: a part at ({x:.0f}, {y:.0f}) reaches {reach:.0f} from the centre, past {X_CIRCLE_SAFE}')


def x_profile(key):
    """The X profile image. A is drawn for the circle; B and C were never picked, so they stay the
    light app icon."""
    return x_profile_a() if key == 'a' else ICONS[key]('light')


# ───────────────────────── the mockup board ─────────────────────────
def board(system, directions):
    from board_template import render      # beside this file; kept apart so the art above reads on its own
    return render(sys.modules[__name__], system, directions)


def outputs():
    system, directions = system_art(), direction_art()
    files = {}
    for name, (body, w, h, title) in system.items():
        files[HERE / 'system' / f'{name}.svg'] = svg(body, w, h, title)
    for name, (body, w, h, title) in directions.items():
        files[HERE / 'directions' / f'{name}.svg'] = svg(body, w, h, title)
    for key, name in DIRECTION_NAMES.items():
        # Written at X's 400 px, drawn in the icons' 1024 space.
        files[HERE / 'directions' / f'x-profile-{key}.svg'] = svg(x_profile(key), 400, 400, f'X profile image, direction {key.upper()} "{name}"').replace(
            'viewBox="0 0 400 400"', 'viewBox="0 0 1024 1024"')
    del files[HERE / 'directions' / 'x-profile-a-before.svg']
    # Direction A's hero art on the website (Site/src/pages/index.html), light and dark.
    for scheme in SCHEMES:
        body, w, h = hero_a(scheme)
        files[ROOT / 'Site/src/assets/brand' / f'hero-{scheme}.svg'] = svg(body, w, h, f'A small brick wall in a meadow, {"by day" if scheme == "light" else "at night"}')
    files[BOARD] = board(system, directions)
    return files


def check_exports(files):
    """The PNGs export_brand.py drew (it needs a Mac and Chrome) must come from today's sources and be
    the files it wrote: each source's digest in export/manifest.json must match what this run
    generates, and each PNG must still have the digest and pixel size the export recorded."""
    import hashlib
    import json
    import struct
    manifest_path = HERE / 'export' / 'manifest.json'
    if not manifest_path.exists():
        raise SystemExit('No export manifest: run Native/Design/brand/export_brand.py on a Mac.')
    manifest = json.loads(manifest_path.read_text())
    stale = []
    for path, entry in manifest.items():
        source = HERE / entry['source']
        if source not in files:
            raise SystemExit(f'Export manifest: {path} comes from {entry["source"]}, which build_brand.py no longer writes.')
        png = ROOT / path
        if hashlib.sha256(files[source].encode()).hexdigest() != entry['source_sha256'] or not png.exists():
            stale.append(path)
            continue
        raw = png.read_bytes()
        size = '{}x{}'.format(*struct.unpack('>II', raw[16:24])) if raw[:8] == b'\x89PNG\r\n\x1a\n' else None
        if hashlib.sha256(raw).hexdigest() != entry.get('sha256') or size != entry['size']:
            stale.append(path)
    if stale:
        raise SystemExit('Exported files differ from the last export (a source changed, or a PNG was edited; run export_brand.py on a Mac): ' + ', '.join(stale))
    print(f'{len(manifest)} exported files match their sources')


def main():
    sys.path.insert(0, str(HERE))
    lines, failures = contrast_report()
    for what, fg, bg, ratio, floor, ok in lines:
        print(f'{"ok  " if ok else "FAIL"} {ratio:5.2f} (needs {floor}) {what}: {fg} on {bg}')
    if failures:
        raise SystemExit('Contrast: ' + '; '.join(failures))
    check_x_profile()
    files = outputs()
    if '--check' in sys.argv:
        stale = [str(path.relative_to(ROOT)) for path, content in files.items() if not path.exists() or path.read_text() != content]
        if stale:
            raise SystemExit('Out of date (run Native/Design/brand/build_brand.py): ' + ', '.join(stale))
        print(f'{len(files)} brand files are up to date')
        check_exports(files)
        return
    for path, content in files.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
    print(f'wrote {len(files)} files')


if __name__ == '__main__':
    main()
