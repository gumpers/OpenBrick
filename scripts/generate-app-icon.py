#!/usr/bin/env python3
"""Render the older app icon sets in Native/Assets.xcassets.

The shipped icons (CrossedAppIcon for the App Store app, ShieldAppIcon's iOS icon for the phone host)
are direction A, "open sky", drawn by Native/Design/brand/export_brand.py (docs/design/BRAND-SYSTEM.md).
This script no longer touches them.

  generate-app-icon.py line-mark-previews   previews of the retired line mark, in Native/Design/previews
  generate-app-icon.py legacy               the leaf (AppIcon, the Mac targets), from SF Symbols

The previews need only Pillow. The legacy set needs macOS with the Xcode command-line tools.
"""
from pathlib import Path
import base64
import json
import math
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from PIL import Image, ImageDraw, PngImagePlugin

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / 'Native/Assets.xcassets'
DESIGN = ROOT / 'Native/Design'
INFO = {'author': 'xcode', 'version': 1}

# The iPhone slots of an app icon set, in points and scales, and the App Store's 1024.
# The Crossed target is iPhone only (TARGETED_DEVICE_FAMILY = 1), so there are no iPad slots.
IPHONE_SLOTS = [(20, 2), (20, 3), (29, 2), (29, 3), (40, 2), (40, 3), (60, 2), (60, 3)]
MARKETING = 1024
# The paper and ink of docs/BRAND.md, light then dark, as the backgrounds for the previews.
BACKGROUNDS = {'light': '#F6F5F1', 'dark': '#111110'}
PREVIEW_SIZES = (29, 60, 1024)


def read_mark(path):
    """The ground and the line from the SVG source: two rectangles in a square view box."""
    root = ET.parse(path).getroot()
    rects = {r.get('id'): r for r in root.iter('{http://www.w3.org/2000/svg}rect')}
    _, _, width, height = (float(v) for v in root.get('viewBox').split())
    ground, line = rects['ground'], rects['line']
    mark = {
        'size': width,
        'ground': ground.get('fill'),
        'line': line.get('fill'),
        **{key: float(line.get(key)) for key in ('x', 'y', 'width', 'height')},
    }
    if width != height or float(ground.get('width')) != width or float(ground.get('height')) != height:
        raise SystemExit(f'{path.name}: the ground must fill a square view box.')
    if mark['x'] * 2 + mark['width'] != width:
        raise SystemExit(f'{path.name}: the line must be centred left to right.')
    for colour in (mark['ground'], mark['line']):
        if not re.fullmatch(r'#[0-9A-Fa-f]{6}', colour):
            raise SystemExit(f'{path.name}: colours must be six-digit hex, got {colour}.')
    return mark


def draw(mark, pixels):
    """The icon at one size. The line's edges sit on whole pixels, so it stays sharp at 29 pt."""
    scale = pixels / mark['size']
    left = round(mark['x'] * scale)
    top = round(mark['y'] * scale)
    thickness = max(1, round(mark['height'] * scale))
    image = Image.new('RGB', (pixels, pixels), mark['ground'])
    ImageDraw.Draw(image).rectangle([left, top, pixels - left - 1, top + thickness - 1], fill=mark['line'])
    return image


def save(image, path):
    """An opaque sRGB PNG. App Store Connect rejects a marketing icon that has an alpha channel."""
    if image.mode != 'RGB':
        raise SystemExit(f'{path.name} would not be opaque RGB (mode {image.mode}).')
    tag = PngImagePlugin.PngInfo()
    tag.add(b'sRGB', b'\x00')
    image.save(path, optimize=True, pnginfo=tag)


def icon_shape(pixels, oversample=8):
    """Roughly the shape iOS cuts a home-screen icon to (a superellipse). For the previews only."""
    half = pixels * oversample / 2
    curve = lambda value: half + half * math.copysign(abs(value) ** 0.4, value)
    turns = [2 * math.pi * step / 720 for step in range(720)]
    mask = Image.new('L', (pixels * oversample, pixels * oversample), 0)
    ImageDraw.Draw(mask).polygon([(curve(math.cos(turn)), curve(math.sin(turn))) for turn in turns], fill=255)
    return mask.resize((pixels, pixels), Image.Resampling.LANCZOS)


def preview(mark, pixels, background):
    """The icon at one size, cut to the home-screen shape, on a plain background."""
    margin = max(16, pixels // 4)
    canvas = Image.new('RGB', (pixels + margin * 2, pixels + margin * 2), background)
    canvas.paste(draw(mark, pixels), (margin, margin), icon_shape(pixels))
    return canvas


def sheet(mark, background):
    """Every size the phone draws, at true pixels, with the three smallest enlarged underneath."""
    sizes = sorted({points * scale for points, scale in IPHONE_SLOTS}, reverse=True)
    gap, tallest, enlarged = 48, max(sizes), 320
    margin = lambda size: max(16, size // 4)
    cut = lambda size: preview(mark, size, background).crop((margin(size),) * 2 + (margin(size) + size,) * 2)
    rows = [
        [cut(size) for size in sizes],
        [cut(size).resize((size * (enlarged // size),) * 2, Image.Resampling.NEAREST) for size in sizes[-3:]],
    ]
    width = max(gap + sum(icon.width + gap for icon in row) for row in rows)
    canvas = Image.new('RGB', (width, gap * 3 + tallest + enlarged), background)
    for row, baseline in zip(rows, (gap + tallest, gap * 2 + tallest + enlarged)):
        x = gap
        for icon in row:
            canvas.paste(icon, (x, baseline - icon.height))
            x += icon.width + gap
    return canvas


def line_mark_previews():
    """Previews of the line mark, which was the App Store icon until direction A replaced it."""
    source = DESIGN / 'Crossed-icon.svg'
    mark = read_mark(source)
    previews = DESIGN / 'previews'
    previews.mkdir(parents=True, exist_ok=True)
    for scheme, background in BACKGROUNDS.items():
        for pixels in PREVIEW_SIZES:
            save(preview(mark, pixels, background), previews / f'crossed-icon-{pixels}-{scheme}.png')
        save(sheet(mark, background), previews / f'crossed-icon-sizes-{scheme}.png')
    print(f'Rendered previews of the retired line mark from {source.relative_to(ROOT)} in {previews.relative_to(ROOT)}.')


def legacy():
    """Crossed's earlier UI leaf mark and the shield companion, from SF Symbols.

    Requires macOS/Xcode command-line tools. The ordinary app uses the leaf.circle.fill SF Symbol
    and palette from Sources/StillApp/Views.swift.
    """
    scratch = ROOT / '.build/icon-render'
    scratch.mkdir(parents=True, exist_ok=True)
    renderer = scratch / 'render.swift'
    renderer.write_text(r'''
import AppKit

let size = 2048
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let context = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
// Palette.background and Palette.pine from Crossed's existing UI.
let light = NSColor(srgbRed: 0.95, green: 0.96, blue: 0.94, alpha: 1)
let pine = NSColor(srgbRed: 0.10, green: 0.24, blue: 0.20, alpha: 1)
let isShield = CommandLine.arguments[2] == "shield"
(isShield ? pine : light).setFill()
NSBezierPath(rect: NSRect(x: 0, y: 0, width: size, height: size)).fill()
let name = isShield ? "checkmark.shield.fill" : "leaf.circle.fill"
let configuration = NSImage.SymbolConfiguration(pointSize: 1400, weight: .regular)
    .applying(NSImage.SymbolConfiguration(paletteColors: isShield ? [pine, light] : [light, pine]))
guard let mark = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
    .withSymbolConfiguration(configuration) else { fatalError("Required SF Symbol unavailable") }
let factor = 1392 / max(mark.size.width, mark.size.height)
let width = mark.size.width * factor
let height = mark.size.height * factor
mark.draw(in: NSRect(x: (2048-width)/2, y: (2048-height)/2, width: width, height: height))
NSGraphicsContext.restoreGraphicsState()
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
''')
    # ShieldAppIcon is the phone host's icon set, now direction A (export_brand.py): left alone.
    for catalog, prefix, variant in [('AppIcon', 'Still', 'leaf')]:
        out = CATALOG / f'{catalog}.appiconset'
        out.mkdir(parents=True, exist_ok=True)
        raw = scratch / f'{variant}.png'
        subprocess.run(['xcrun', 'swift', str(renderer), str(raw), variant], check=True)
        master = Image.open(raw).convert('RGB').resize((1024, 1024), Image.Resampling.LANCZOS)
        master.save(out / f'{prefix}-1024.png', optimize=True)
        items = [{'filename': f'{prefix}-1024.png', 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}]
        for size in (16, 32, 128, 256, 512):
            for scale in (1, 2):
                pixels = size * scale
                filename = f'{prefix}-mac-{pixels}.png'
                master.resize((pixels, pixels), Image.Resampling.LANCZOS).save(out / filename, optimize=True)
                items.append({'filename': filename, 'idiom': 'mac', 'size': f'{size}x{size}', 'scale': f'{scale}x'})
        (out / 'Contents.json').write_text(json.dumps({'images': items, 'info': INFO}, indent=2) + '\n')
    (CATALOG / 'Contents.json').write_text(json.dumps({'info': INFO}, indent=2) + '\n')
    # Portable preview wrapper. The native SF Symbol renderer above is the source;
    # this SVG embeds the raster to preserve the exact UI glyph, not an approximation.
    encoded = base64.b64encode((CATALOG / 'AppIcon.appiconset/Still-1024.png').read_bytes()).decode('ascii')
    (DESIGN / 'Still-icon.svg').write_text(f'''<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <title>Still UI leaf.circle.fill mark</title>
  <image width="1024" height="1024" href="data:image/png;base64,{encoded}"/>
</svg>
''')
    print('Rendered Still UI leaf and distinct Crossed: opaque RGB 1024px masters and macOS sizes.')


if __name__ == '__main__':
    which = sys.argv[1] if len(sys.argv) > 1 else ''
    if which not in ('line-mark-previews', 'legacy') or len(sys.argv) > 2:
        raise SystemExit(__doc__)
    {'line-mark-previews': line_mark_previews, 'legacy': legacy}[which]()
