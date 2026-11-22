#!/usr/bin/env python3
"""Export direction A ("open sky", picked by the maintainer on 19 November 2026) as the shipped files.

  python3 Native/Design/brand/export_brand.py

Run Native/Design/brand/build_brand.py first: this reads the SVG sources it writes. Needs macOS with
Google Chrome (headless, to draw the SVGs) and Pillow. It writes:

  Native/Assets.xcassets/CrossedAppIcon.appiconset   the App Store app's icon: light, dark and tinted
  Native/Assets.xcassets/ShieldAppIcon.appiconset    the phone host's iOS icon, the same three (Mac sizes untouched)
  Native/Design/brand/export/                        the X profile image and header, and the Open Graph card
  Site/src/assets/og.png, og-launch.png              the Open Graph card for the preview and launch sites
  Site/src/assets/apple-touch-icon.png               the light icon at 180 px
  Native/Design/brand/export/manifest.json           each file, its size and the source it was drawn from

Every PNG is opaque 8-bit sRGB with no alpha channel (App Store Connect rejects a marketing icon with
one). `build_brand.py --check` reads the manifest and fails if a source has changed since the export,
or if a PNG is no longer the one exported (its digest or size differs).
"""
import hashlib
import json
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image, PngImagePlugin

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
CATALOG = ROOT / 'Native/Assets.xcassets'
EXPORT = HERE / 'export'
SITE = ROOT / 'Site/src/assets'
CHROME = Path('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome')
INFO = {'author': 'xcode', 'version': 1}

ICON_SOURCES = {'light': 'directions/icon-a-light.svg', 'dark': 'directions/icon-a-dark.svg', 'tinted': 'directions/icon-a-tinted.svg'}
# The Xcode appearance for each variant. Light has none.
APPEARANCE = {'light': None, 'dark': 'dark', 'tinted': 'tinted'}

# file -> (source SVG, width, height). Drawn at the source's own size, then resized if they differ.
FILES = {
    EXPORT / 'x-profile-400.png': ('directions/x-profile-a.svg', 400, 400),
    EXPORT / 'x-header-1500x500.png': ('directions/x-header-a.svg', 1500, 500),
    EXPORT / 'og-1200x630.png': ('directions/og-a.svg', 1200, 630),
    SITE / 'og.png': ('directions/og-a.svg', 1200, 630),
    SITE / 'og-launch.png': ('directions/og-a.svg', 1200, 630),
    SITE / 'apple-touch-icon.png': ('directions/icon-a-light.svg', 180, 180),
}


def source_digest(source):
    return hashlib.sha256((HERE / source).read_bytes()).hexdigest()


def render(source, width, height, scratch):
    """The SVG drawn by headless Chrome at `width` by `height` (drawn at 1024 or more and reduced, for
    small sizes), as opaque RGB."""
    svg = HERE / source
    draw_w, draw_h = (width, height) if min(width, height) >= 500 else (width * 4, height * 4)
    page = scratch / 'page.html'
    page.write_text(f'<!doctype html><html><body style="margin:0;background:#fff">'
                    f'<img src="{svg.as_uri()}" width="{draw_w}" height="{draw_h}" style="display:block"></body></html>')
    shot = scratch / 'shot.png'
    if shot.exists():
        shot.unlink()
    # Its own profile each time, so a Chrome already running elsewhere can't get in the way. Tried
    # three times: headless Chrome sometimes exits early on a busy machine.
    for attempt in range(3):
        result = subprocess.run([str(CHROME), '--headless=new', '--disable-gpu', '--hide-scrollbars', '--force-device-scale-factor=1',
                                 f'--user-data-dir={scratch / "profile"}', '--allow-file-access-from-files',
                                 f'--window-size={draw_w},{draw_h}', f'--screenshot={shot}', page.as_uri()],
                                stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=180)
        if shot.exists():
            break
    else:
        raise SystemExit(f'{source}: Chrome drew nothing (exit {result.returncode}): {result.stderr[-400:]}')
    image = Image.open(shot).convert('RGB')
    if image.size != (draw_w, draw_h):
        raise SystemExit(f'{source}: Chrome drew {image.size}, expected {(draw_w, draw_h)}')
    # A page whose SVG failed to load is one flat colour. Every piece of art here has many.
    if len(image.resize((64, 64)).getcolors(64 * 64)) < 8:
        raise SystemExit(f'{source}: Chrome drew a blank page; the SVG did not load')
    if (draw_w, draw_h) != (width, height):
        image = image.resize((width, height), Image.Resampling.LANCZOS)
    return image


def save(image, path):
    """An opaque sRGB PNG."""
    if image.mode != 'RGB':
        raise SystemExit(f'{path.name} would not be opaque RGB (mode {image.mode}).')
    tag = PngImagePlugin.PngInfo()
    tag.add(b'sRGB', b'\x00')
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, optimize=True, pnginfo=tag)


def icon_set(folder, prefix, icons, keep_mac):
    """Writes the three 1024 px iOS icons into an icon set. With `keep_mac`, the set's Mac entries and
    their files stay as they are."""
    contents = json.loads((folder / 'Contents.json').read_text()) if (folder / 'Contents.json').exists() else {'images': []}
    kept = [image for image in contents['images'] if keep_mac and image.get('idiom') == 'mac']
    keep_files = {image['filename'] for image in kept}
    for png in folder.glob('*.png'):
        if png.name not in keep_files:
            png.unlink()
    entries = []
    for variant, image in icons.items():
        name = f'{prefix}-1024{"" if variant == "light" else "-" + variant}.png'
        save(image, folder / name)
        entry = {'filename': name, 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}
        if APPEARANCE[variant]:
            entry['appearances'] = [{'appearance': 'luminosity', 'value': APPEARANCE[variant]}]
        entries.append(entry)
    (folder / 'Contents.json').write_text(json.dumps({'images': entries + kept, 'info': INFO}, indent=2) + '\n')
    return [folder / entry['filename'] for entry in entries]


def main():
    if not CHROME.exists():
        raise SystemExit(f'Needs Google Chrome at {CHROME}.')
    manifest = {}
    with tempfile.TemporaryDirectory() as scratch:
        scratch = Path(scratch)
        icons = {variant: render(source, 1024, 1024, scratch) for variant, source in ICON_SOURCES.items()}
        written = icon_set(CATALOG / 'CrossedAppIcon.appiconset', 'OpenBrick', icons, keep_mac=False)
        written += icon_set(CATALOG / 'ShieldAppIcon.appiconset', 'OpenBrick', icons, keep_mac=True)
        for path in written:
            variant = 'light' if path.stem.endswith('-1024') else path.stem.rsplit('-', 1)[1]
            manifest[str(path.relative_to(ROOT))] = {'source': ICON_SOURCES[variant], 'size': '1024x1024'}
        for path, (source, width, height) in FILES.items():
            save(render(source, width, height, scratch), path)
            manifest[str(path.relative_to(ROOT))] = {'source': source, 'size': f'{width}x{height}'}
    for path, entry in manifest.items():
        entry['source_sha256'] = source_digest(entry['source'])
        entry['sha256'] = hashlib.sha256((ROOT / path).read_bytes()).hexdigest()
    (EXPORT / 'manifest.json').write_text(json.dumps(dict(sorted(manifest.items())), indent=2) + '\n')
    print(f'Exported {len(manifest)} files from direction A; manifest in {(EXPORT / "manifest.json").relative_to(ROOT)}.')


if __name__ == '__main__':
    sys.exit(main())
