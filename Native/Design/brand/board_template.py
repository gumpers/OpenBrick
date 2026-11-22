"""The mockup board (docs/design/mockups/brand-round2.html), built by build_brand.py.

One self-contained page: every drawing is an inline SVG symbol, used at each size it is shown.
The words on this page are the board's own notes, set in the reader's system font. No exported
brand image carries typeset text.
"""

CSS = """
:root{--canvas:#FFFFFF;--wash:#F5F3EE;--hair:#E6E2DA;--ink:#16161B;--ink2:#4A4852;--ink3:#6A6772;--brick:#B0432A;--pill:#EEECE6}
[data-theme=dark]{--canvas:#0F1117;--wash:#191C25;--hair:#262A34;--ink:#F3F1EC;--ink2:#B7B4BF;--ink3:#8E8B97;--brick:#F0896B;--pill:#242833}
*{box-sizing:border-box}
body{margin:0;background:var(--canvas);color:var(--ink);font:17px/1.45 -apple-system,BlinkMacSystemFont,system-ui,sans-serif;-webkit-font-smoothing:antialiased}
h1,h2,h3,.r{font-family:ui-rounded,"SF Pro Rounded",-apple-system,system-ui,sans-serif;font-weight:600;letter-spacing:-.02em;margin:0}
h1{font-size:40px;line-height:1.1}h2{font-size:30px;margin-top:8px}h3{font-size:20px;margin:36px 0 12px}
p{margin:8px 0;max-width:68ch;color:var(--ink2)}
main{max-width:1240px;margin:0 auto;padding:40px 28px 120px}
section{padding-top:56px;margin-top:56px;border-top:1px solid var(--hair)}
.label{font:500 13px/1.3 ui-rounded,-apple-system,system-ui,sans-serif;color:var(--ink3);margin:6px 0 0}
.row{display:flex;flex-wrap:wrap;gap:20px;align-items:flex-end}
.col{display:flex;flex-direction:column;gap:6px;align-items:flex-start}
.card{background:var(--wash);border-radius:18px;padding:20px}
.art{display:block;border-radius:18px}
.on-light{background:#FFFFFF;border:1px solid #E6E2DA}.on-dark{background:#0F1117;border:1px solid #262A34}
.pad{padding:18px;border-radius:18px;display:inline-block;line-height:0}
.icon{border-radius:22.37%;display:block;overflow:hidden;box-shadow:0 0 0 1px rgba(128,128,128,.22)}
.tint{position:relative;display:block;line-height:0}.tint:after{content:"";position:absolute;inset:0;background:var(--t);mix-blend-mode:multiply;border-radius:22.37%}
.chip{display:inline-block;background:var(--pill);border-radius:99px;padding:6px 14px;font:500 15px ui-rounded,-apple-system,system-ui,sans-serif;color:var(--ink)}
.pick{background:var(--ink);color:var(--canvas)}
.top{display:flex;justify-content:space-between;align-items:center;gap:20px;flex-wrap:wrap}
button.toggle{font:500 15px ui-rounded,-apple-system,system-ui,sans-serif;border:0;border-radius:99px;padding:12px 20px;background:var(--pill);color:var(--ink);cursor:pointer;min-height:44px}
.wall-light{background:linear-gradient(160deg,#F6E7D8,#DCE6F5 55%,#CFE3D6)}
.wall-dark{background:linear-gradient(160deg,#141826,#1D1730 55%,#0E1C1A)}
.home{width:390px;border-radius:36px;padding:34px 27px 26px;display:grid;grid-template-columns:repeat(4,60px);gap:26px 32px;justify-content:space-between}
.home .slot{display:flex;flex-direction:column;align-items:center;gap:6px;font:500 11px -apple-system,system-ui,sans-serif;width:60px;white-space:nowrap}
.wall-light .slot{color:#16161B}.wall-dark .slot{color:#F3F1EC}
.ph{width:60px;height:60px;border-radius:22.37%}
.xp{width:600px;border-radius:18px;overflow:hidden;border:1px solid var(--hair);background:var(--canvas);position:relative}
.xp .banner{position:relative;line-height:0}
.xp .avatar{position:absolute;left:16px;top:133px;width:134px;height:134px;border-radius:50%;overflow:hidden;border:4px solid var(--canvas);line-height:0;background:var(--canvas)}
.xp .meta{padding:76px 16px 18px}
.xp .meta b{font:700 20px -apple-system,system-ui,sans-serif;display:block}.xp .meta span{color:var(--ink3);font-size:15px}
.safe{position:absolute;inset:0;pointer-events:none;display:none}
.show-safe .safe{display:block}
.safe i{position:absolute;border:1.5px dashed #16161B;background:rgba(255,255,255,.28);font:500 10px/1.2 -apple-system,system-ui,sans-serif;color:#16161B;padding:3px 5px;font-style:normal}
.round{border-radius:50%;overflow:hidden;line-height:0;display:block}
.hero{width:1180px;max-width:100%;border-radius:18px;overflow:hidden;border:1px solid var(--hair);position:relative}
.hero.l{background:#FFFFFF;color:#16161B;--i2:#4A4852;--pl:#EEECE6;--bk:#B0432A;--btn:#16161B;--btnt:#FFFFFF}
.hero.d{background:#0F1117;color:#F3F1EC;--i2:#B7B4BF;--pl:#242833;--bk:#F0896B;--btn:#F3F1EC;--btnt:#0F1117}
.hero nav{display:flex;align-items:center;gap:10px;padding:22px 40px;font:600 20px ui-rounded,-apple-system,system-ui,sans-serif}
.hero .copy{padding:36px 40px 44px;max-width:640px}
.hero .hl{font:600 60px/1.04 ui-rounded,"SF Pro Rounded",-apple-system,system-ui,sans-serif;letter-spacing:-.025em;margin:18px 0 14px}
.hero .hl em{font-style:normal;color:var(--bk)}
.hero .lede{font-size:19px;color:var(--i2);margin:0 0 24px;max-width:46ch}
.hero .hp{display:inline-block;background:var(--pl);border-radius:99px;padding:7px 14px;font:500 14px -apple-system,system-ui,sans-serif}
.hero .btn{display:inline-block;background:var(--btn);color:var(--btnt);border-radius:99px;padding:15px 26px;font:500 17px ui-rounded,-apple-system,system-ui,sans-serif}
.hero .lnk{margin-left:18px;font:500 17px ui-rounded,-apple-system,system-ui,sans-serif}
.hero svg.band{display:block;width:100%;height:auto}
.hero .side{position:absolute;right:0;top:0;bottom:0;line-height:0}
.hero .bigmark{position:absolute;right:90px;top:150px}
table{border-collapse:collapse;font-size:14px}td,th{padding:6px 14px 6px 0;text-align:left;border-bottom:1px solid var(--hair);color:var(--ink2)}th{color:var(--ink3);font-weight:500}
.sw{display:inline-block;width:14px;height:14px;border-radius:4px;vertical-align:-2px;margin-right:6px;border:1px solid var(--hair)}
details{margin-top:14px}summary{cursor:pointer;color:var(--ink2)}
ul{color:var(--ink2);max-width:70ch;padding-left:20px}li{margin:4px 0}
.two{display:grid;grid-template-columns:1fr 1fr;gap:28px}@media(max-width:900px){.two{grid-template-columns:1fr}}
.scroll{overflow-x:auto}
.xbg{border-radius:18px;padding:18px 20px;margin:12px 0;overflow-x:auto}.xbg-name,.xbg-label,.xbg-size{font:500 13px/1.3 -apple-system,system-ui,sans-serif;opacity:.8}
.xrow{display:flex;align-items:flex-end;gap:22px;margin-top:12px}.xbg-label{width:48px;align-self:flex-start}.xcell{display:flex;flex-direction:column;align-items:center;gap:6px}
.lk-d{display:none}[data-theme=dark] .lk-d{display:block}[data-theme=dark] .lk-l{display:none}
.home{border:1px solid var(--hair)}
.dim text{fill:var(--ink)}.dim .note{fill:var(--ink3)}.dim path{stroke:var(--ink3)}
"""

JS = """
document.getElementById('theme').onclick=function(){var r=document.documentElement;var d=r.getAttribute('data-theme')==='dark';r.setAttribute('data-theme',d?'light':'dark');this.textContent=d?'dark page':'light page'};
document.getElementById('safe').onclick=function(){document.body.classList.toggle('show-safe');this.textContent=document.body.classList.contains('show-safe')?'hide safe areas':'show safe areas'};
"""

DIRECTIONS = {
    'a': dict(
        name='open sky',
        idea='The drawing itself. A small wall on the meadow under the sky: sun by day, the sleeping pixel moon in dark mode.',
        good=['It is the picture people already see in the app, so the icon, the home screen and the lock screen are one thing.',
              'The light and dark icons are day and night, which is the brand idea (a changing sky) doing real work.',
              'Nothing else on a home screen looks like it. A wall under a sky reads as calm, not as a warning.'],
        watch=['It has the most detail. At 40 px the mortar is under a pixel wide, so the wall reads as a warm block with a sun, not as separate bricks.',
               'The tinted icon is a simplified cut: no cloud, flat hills.'],
    ),
    'b': dict(
        name='four bricks',
        idea='The mark alone on the canvas. Four bricks in two offset courses, nothing else.',
        good=['The sharpest at every size, down to a 16 px favicon.',
              'It is the mark already in the app header, so nothing new has to be learned.',
              'Quiet. It looks like a tool.'],
        watch=['A white icon with a red block is easy to mistake for a generic "brick" app, and says nothing about the sky or the key.',
               'On a white wallpaper the light icon has no edge.'],
    ),
    'c': dict(
        name='the only key',
        idea='The wall close up, running off every edge, with the key tag on it. The key is the hero.',
        good=['It says the whole promise in one picture: a wall, and one key.',
              'High contrast: a white tag on brick reads at every size.'],
        watch=['It is the heaviest of the three. A full red tile is loud next to other icons.',
               'A round tag with arcs can be read as a generic NFC or contactless symbol.',
               'It moves the brand from the open-sky scene to a close-up, so the app, the lock screen and the icon share less.'],
    ),
}

HERO_COPY = dict(pill='In development · nothing to download yet', button='Explore the project', link='How it will work')


def render(g, system, directions):
    out = []
    add = out.append
    symbols = []
    for name, (body, w, h, title) in {**system, **directions}.items():
        symbols.append(f'<symbol id="{name}" viewBox="0 0 {g.n(w)} {g.n(h)}">{body}</symbol>')

    def use(name, width, height=None, cls='', extra=''):
        _, w, h, title = {**system, **directions}[name]
        height = height if height is not None else width * h / w
        c = f' class="{cls}"' if cls else ''
        return f'<svg{c} width="{g.n(width)}" height="{g.n(height)}" viewBox="0 0 {g.n(w)} {g.n(h)}" role="img" aria-label="{title}"{extra}><use href="#{name}"/></svg>'

    def icon(key, variant, size, tint=None):
        art = use(f'icon-{key}-{variant}', size, cls='icon')
        if variant == 'tinted' and tint:
            return f'<span class="tint" style="--t:{tint}">{art}</span>'
        return art

    add('<!doctype html><html lang="en" data-theme="light"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
        '<title>openbrick · brand round 2 · the brick wall</title><style>' + CSS + '</style></head><body>')
    add('<svg width="0" height="0" style="position:absolute" aria-hidden="true"><defs>' + ''.join(symbols) + '</defs></svg>')
    add('<main>')
    add('<div class="top"><div>' + use('lockup-light', 300, cls='lk-l') + use('lockup-dark', 300, cls='lk-d') + '</div>'
        '<div><button class="toggle" id="safe">show safe areas</button> <button class="toggle" id="theme">dark page</button></div></div>')
    add('<h1 style="margin-top:28px">brand round 2: the brick wall</h1>'
        '<p>the maintainer asked for more branding built on the brick wall drawing, used more often: the app icon, the X icon and page, and the website. '
        'This board has one drawing system and three directions for where it leads. <b>the maintainer picked A, open sky, on 19 November 2026</b>, and it is now the shipped app icon, the X profile image and header, the Open Graph card and the website hero. B and C stay here for the record.</p>'
        '<p><span class="chip pick">picked: A, open sky</span> <span class="chip">B, four bricks</span> <span class="chip">C, the only key</span></p>'
        '<p>Why A: it is the drawing the maintainer pointed at, it is the only one of the three that carries the changing sky, and it makes the icon, the home screen '
        'and the lock screen one picture. B stays in the system either way as the small mark (favicon, 16 to 32 px, the app header). '
        'The risks of each are listed with it.</p>')

    # ── the system ──
    add('<section><p class="label">part 1</p><h2>the drawing system</h2>'
        '<p>One wall, drawn one way. A brick is 28 by 13. Mortar is 3. Courses are 16 apart and every other course starts with a half brick. '
        'A brick has a face, a darker base and a light top edge, and nothing has an outline. The same numbers drive the SVG sources and the SwiftUI component.</p>')
    add('<h3>construction</h3><div class="card" style="display:inline-block">' + construction(g) + '</div>')
    add('<h3>the mark, the wordmark and the lockup</h3><div class="row">')
    for scheme in g.SCHEMES:
        add(f'<div class="col"><span class="pad on-{scheme}">' + use(f'mark-{scheme}', 180) + f'</span><span class="label">mark · {scheme}</span></div>')
    for scheme in g.SCHEMES:
        add(f'<div class="col"><span class="pad on-{scheme}">' + use(f'lockup-{scheme}', 420) + f'</span><span class="label">lockup · {scheme}</span></div>')
    add('</div><div class="row" style="margin-top:20px">')
    for scheme in g.SCHEMES:
        add(f'<div class="col"><span class="pad on-{scheme}">' + use(f'wordmark-{scheme}', 360) + f'</span><span class="label">wordmark · {scheme} · drawn, not typeset</span></div>')
    add('<div class="col"><span class="pad" style="background:#BFD8FF">' + use('wordmark-one-colour-light', 300) + '</span><span class="label">on art: one colour</span></div>')
    add('<div class="col"><span class="pad" style="background:#1E2A4D">' + use('wordmark-one-colour-dark', 300) + '</span><span class="label">on night: one colour</span></div>')
    add('</div><p>The wordmark is lowercase, one stroke with round ends, built from one circle and one arch. The dot of the i is a small brick. '
        'It is drawn so exported images never embed a typeface. Sizes at small scale:</p><div class="row">')
    for width in (240, 160, 110):
        add('<div class="col"><span class="pad on-light">' + use('lockup-light', width) + f'</span><span class="label">{width} px wide</span></div>')
    for size in (64, 32, 16):
        add('<div class="col"><span class="pad on-light">' + use('mark-light', size) + f'</span><span class="label">mark {size} px</span></div>')
    add('</div>')

    add('<h3>the wall under the sky</h3><p>Six states. The sky shows the time of day, a missing brick is a gap to close, and the key stands beside the wall. '
        'The wall never grows or shrinks with use and nothing here is a score.</p>')
    for scheme in g.SCHEMES:
        add(f'<p class="label">{scheme}</p><div class="row">')
        for name, caption in [('day', 'day'), ('dusk', 'dusk (new)'), ('night', 'night · strict hours'), ('gap', 'gap · 1 missing'), ('gap-3', 'gap · 3 missing'), ('key', 'the wall and its key')]:
            add('<div class="col">' + use(f'wall-{name}-{scheme}', 350, cls='art') + f'<span class="label">{caption}</span></div>')
        add('</div>')
    add('<h3>the small wall</h3><div class="row">')
    for scheme in g.SCHEMES:
        for name in ('wall-small', 'wall-small-gap'):
            add(f'<div class="col"><span class="pad on-{scheme}">' + use(f'{name}-{scheme}', 200) + f'</span><span class="label">{name.replace("-", " ")} · {scheme}</span></div>')
    add('</div><p>The wall alone, for rows, empty states and widgets. It keeps its soft ground shadow so it never floats.</p>')

    add('<h3>contrast</h3><p>Checked by the generator on every run (WCAG 2.x). Lettering needs 4.5:1. Standalone shapes on the canvas (the mark, the small wall) '
        'and the key tag on the wall close-up need 3:1. Inside a scene (both light hills/dusk and dark or night scenes), the wall is decoration using the shipped A2 palette and is never the only signal.</p><table><tr><th>pair</th><th>colours</th><th>ratio</th><th>needs</th></tr>')
    lines, _ = g.contrast_report()
    for what, fg, bg, ratio, floor, ok in lines:
        add(f'<tr><td>{what}</td><td><span class="sw" style="background:{fg}"></span>{fg} on <span class="sw" style="background:{bg}"></span>{bg}</td><td>{ratio:.2f}</td><td>{floor}</td></tr>')
    add('</table></section>')

    # ── directions ──
    for key, info in DIRECTIONS.items():
        add(f'<section id="direction-{key}"><p class="label">direction {key.upper()}</p><h2>{info["name"]}</h2><p>{info["idea"]}</p>')
        add('<div class="two"><div><p class="label">for</p><ul>' + ''.join(f'<li>{line}</li>' for line in info['good']) + '</ul></div>'
            '<div><p class="label">watch</p><ul>' + ''.join(f'<li>{line}</li>' for line in info['watch']) + '</ul></div></div>')
        add('<h3>app icon: light, dark, tinted</h3><div class="row">')
        add('<div class="col">' + icon(key, 'light', 220) + '<span class="label">light</span></div>')
        add('<div class="col">' + icon(key, 'dark', 220) + '<span class="label">dark</span></div>')
        add('<div class="col">' + icon(key, 'tinted', 220) + '<span class="label">tinted · the grey image iOS tints</span></div>')
        add('<div class="col">' + icon(key, 'tinted', 220, '#7FB6FF') + '<span class="label">tinted · blue</span></div>')
        add('<div class="col">' + icon(key, 'tinted', 220, '#FFB86B') + '<span class="label">tinted · amber</span></div>')
        add('</div>')
        add('<h3>sizes: 180, 60 and 40 px</h3><div class="row">')
        for variant in ('light', 'dark', 'tinted'):
            for size in (180, 60, 40):
                add('<div class="col">' + icon(key, variant, size) + f'<span class="label">{variant} {size}</span></div>')
        add('</div><details><summary>1024 px, light, dark and tinted</summary><div class="scroll"><div class="row" style="flex-wrap:nowrap;margin-top:14px">')
        for variant in ('light', 'dark', 'tinted'):
            add(use(f'icon-{key}-{variant}', 1024, extra=' style="flex:none"'))
        add('</div></div></details>')
        add('<h3>on a home screen</h3><div class="row">')
        for wallpaper, variant, tint in [('light', 'light', None), ('dark', 'dark', None), ('dark', 'tinted', '#9CC7FF')]:
            add(f'<div class="col"><div class="home wall-{wallpaper}">')
            placeholders = ['#F2F2F4', '#DADCE2', '#C9CED9', '#E9E6DF'] if wallpaper == 'light' else ['#2A2D38', '#343846', '#23262F', '#3A3D4A']
            for index in range(8):
                if index == 5:
                    add('<div class="slot">' + icon(key, variant, 60, tint) + 'openbrick</div>')
                else:
                    add(f'<div class="slot"><div class="ph" style="background:{placeholders[index % 4]}"></div>&nbsp;</div>')
            add(f'</div><span class="label">{wallpaper} wallpaper · {variant} icon · 60 pt</span></div>')
        add('</div><p class="label">The grey squares are stand-ins, not other apps. The wallpapers are stand-ins too.</p>')

        add('<h3>X: profile image and header</h3><div class="row" style="align-items:flex-start"><div class="col"><div class="xp"><div class="banner">'
            + use(f'x-header-{key}', 600)
            + '<div class="safe"><i style="left:0;top:0;right:0;height:24px">top 60 px can crop on a phone</i>'
              '<i style="left:0;bottom:0;right:0;height:24px;text-align:right">bottom 60 px can crop</i>'
              '<i style="left:0;bottom:0;width:180px;height:88px">the profile image covers this corner: keep it clear</i></div></div>'
            + '<div class="avatar">' + use(f'x-profile-{key}', 134) + '</div>'
            + '<div class="meta"><b>openbrick</b><span>@openbrick · a mock of the profile, not the live page</span></div></div>'
            + '<span class="label">header 1500 × 500 shown at 600 × 200 · profile image 400 × 400 in X\'s circle</span></div>')
        add('<div class="col"><div class="row">')
        for size in (200, 96, 48, 24):
            add('<div class="col"><span class="round">' + use(f'x-profile-{key}', size) + f'</span><span class="label">{size} px</span></div>')
        add('</div><span class="label">the profile image in a circle, down to the size beside a post</span></div></div>')
        if key == 'a':
            add(x_profile_before_after(use))

        add('<h3>Open Graph card, 1200 × 630</h3><div class="col">' + use(f'og-{key}', 600, cls='art') + '<span class="label">shown at 600 × 315 · the image carries the drawn wordmark only</span></div>')

        add('<h3>website hero</h3><p class="label">The words are the site\'s current preview copy, unchanged, as live text in the reader\'s system font. Only the art is new.</p>')
        for scheme, cls in (('light', 'l'), ('dark', 'd')):
            add(hero(g, use, key, scheme, cls))
        add('</section>')

    add('<section><p class="label">the decision</p><h2>A, open sky</h2>'
        '<p>Picked by the maintainer on 19 November 2026, with the four-brick mark kept for the smallest sizes (favicon, 16 to 32 px, the app header). '
        'Dark-mode bricks stay as they are. The X profile image was redrawn for the circle (<a href="#x-profile-a-circle">before and after</a>).</p>'
        '<p>Shipped from the sources in <code>Native/Design/brand/</code> by <code>export_brand.py</code>: the app icon (light, dark and tinted), '
        'the X profile image and header, the Open Graph card and the website hero. Sizes and paths are in <code>docs/design/BRAND-SYSTEM.md</code>.</p>'
        '<p>Not tested on a phone: how the dark and tinted icons look on a real home screen. '
        'The X safe areas are estimates (X publishes the image sizes, not the crops) and should be checked on the live profile.</p></section>')
    add('</main><script>' + JS + '</script></body></html>\n')
    return ''.join(out)


# X's three backgrounds: light, dim and lights out.
X_BACKGROUNDS = (('light', '#FFFFFF', '#0F1419'), ('dim', '#15202B', '#F7F9F9'), ('lights out', '#000000', '#E7E9EA'))


def x_profile_before_after(use):
    """Round 2's A profile image (the square icon in the circle) beside the one drawn for the circle,
    at 400, 200, 48 and 32 px on each of X's backgrounds."""
    out = ['<h3 id="x-profile-a-circle">X profile image: before and after</h3>'
           '<p>the maintainer picked A and asked for the profile image again: the sun was cut off by the circle and the wall sat off centre. '
           'The new one is drawn for the circle. The wall sits on the centre line with grass under it, and the sun, halo and all, '
           'sits whole inside the circle with room to spare. The generator checks that both stay 48 units (of 1024) inside the circle.</p>']
    for name, ground, text in X_BACKGROUNDS:
        out.append(f'<div class="xbg" style="background:{ground};color:{text}"><span class="xbg-name">{name}</span>')
        for label, art in (('before', 'x-profile-a-before'), ('after', 'x-profile-a')):
            out.append(f'<div class="xrow"><span class="xbg-label">{label}</span>')
            for size in (400, 200, 48, 32):
                out.append(f'<span class="xcell"><span class="round">' + use(art, size) + f'</span><span class="xbg-size">{size}</span></span>')
            out.append('</div>')
        out.append('</div>')
    return ''.join(out)


def hero(g, use, key, scheme, cls):
    mark = use(f'mark-{scheme}', 44)
    head = (f'<nav>{mark}<span>openbrick</span></nav>')
    copy = ('<div class="copy"><span class="hp">' + HERO_COPY['pill'] + '</span>'
            '<div class="hl">Keep X. <em>Brick</em> the explicit stuff.</div>'
            '<p class="lede">An iPhone app, in development, designed to block explicit photos and videos inside the official X app.</p>'
            f'<span class="btn">{HERO_COPY["button"]}</span><span class="lnk">{HERO_COPY["link"]}</span></div>')
    if key == 'a':
        body = head + copy + use(f'hero-a-{scheme}', 1180, cls='band').replace('width="1180"', '').replace(' height="295"', '')
    elif key == 'b':
        body = head + copy + '<div class="bigmark">' + use(f'mark-{scheme}', 380) + '</div>' + use(f'hero-b-{scheme}', 1180, cls='band').replace('width="1180"', '')
    else:
        body = head + copy + '<div class="side">' + use(f'hero-c-{scheme}', 520 * 480 / 560, 480) + '</div>'
        body = body.replace('<div class="copy">', '<div class="copy" style="min-height:400px">')
    return f'<div class="hero {cls}" style="margin-bottom:20px">{body}</div>'


def construction(g):
    """The brick module with its measures, as a diagram."""
    k = 9
    p = g.pal('day', 'light')
    ink, faint = 'currentColor', 'currentColor'
    wall = g.place(g.wall(p, cols=2, rows=2), 60, 50, k)
    def dim(x1, y1, x2, y2, label, lx, ly, anchor='middle'):
        return (f'<path d="M{x1} {y1}L{x2} {y2}" stroke="{faint}" stroke-width="1"/>'
                f'<text x="{lx}" y="{ly}" text-anchor="{anchor}" font-size="13" fill="{ink}" font-family="-apple-system,system-ui,sans-serif">{label}</text>')
    x0, y0 = 60, 50
    notes = ''
    notes += dim(x0, y0 - 14, x0 + 28 * k, y0 - 14, 'brick 28', x0 + 14 * k, y0 - 22)
    notes += dim(x0 + 28 * k, y0 - 14, x0 + 31 * k, y0 - 14, '', 0, 0) + f'<text x="{x0 + 29.5 * k}" y="{y0 - 22}" text-anchor="middle" font-size="13" fill="{ink}" font-family="-apple-system,system-ui,sans-serif">3</text>'
    notes += dim(x0 - 14, y0, x0 - 14, y0 + 13 * k, '13', x0 - 22, y0 + 6.5 * k + 4, 'end')
    notes += dim(x0 + 59 * k + 14, y0, x0 + 59 * k + 14, y0 + 16 * k, 'course 16', x0 + 59 * k + 22, y0 + 8 * k + 4, 'start')
    notes += dim(x0, y0 + 29 * k + 14, x0 + 12.5 * k, y0 + 29 * k + 14, 'half 12.5', x0 + 6.25 * k, y0 + 29 * k + 32)
    notes += (f'<text class="note" x="{x0 + 34 * k}" y="{y0 + 29 * k + 32}" font-size="13" fill="{faint}" font-family="-apple-system,system-ui,sans-serif">'
              'corner 2.2 · base shade 2.4 · top light 1.4 · no outlines</text>')
    return f'<svg width="{x0 + 59 * k + 130}" height="{y0 + 29 * k + 50}" role="img" aria-label="The brick module and its measures">{wall}<g class="dim">{notes}</g></svg>'
