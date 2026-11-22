# OpenBrick brand system: the brick wall

Status: shipped, 20 November 2026. The maintainer picked **direction A, "open sky"** on 19 November 2026
([mockups/brand-round2.html](mockups/brand-round2.html)). It is the app icon, the X profile image and
header, the Open Graph card and the website hero. The four-brick mark stays for the smallest sizes
(favicon, the app header). Directions B and C stay on the board for the record.

This document adds to [DIRECTION.md](DIRECTION.md) (A2, "open sky"), which still governs voice,
palette, type and shape. It covers one thing: how the brick wall is drawn and used.

## The idea

A small brick wall you built yourself, under a changing sky, and the only key to it.

- The **wall** is the protection.
- The **sky** is the time of day. Night means strict hours.
- A **missing brick** is a gap the protection check can close.
- The **key** stands beside the wall. It's the hero of the key screens.

The wall is never a score. It doesn't grow or decay with use, and no drawing counts days, streaks or
anything else.

## Sources

| What | Where |
|---|---|
| Generator for every SVG and the mockup board | `Native/Design/brand/build_brand.py` (standard library only) |
| The system: mark, wordmark, lockup, small wall, the scenes, light and dark | `Native/Design/brand/system/*.svg` |
| The three directions: icons, X profile and header, Open Graph card, hero art (A shipped) | `Native/Design/brand/directions/*.svg` |
| The export of A as PNGs | `Native/Design/brand/export_brand.py` (Mac, Chrome) |
| The mockup board | `docs/design/mockups/brand-round2.html` |
| The SwiftUI component | `Sources/StillApp/BrickWallView.swift`, with its state and geometry in `Sources/StillCore/BrickWall.swift` |

The SVG files are generated. Change the generator, then run it:

```sh
python3 Native/Design/brand/build_brand.py           # write the SVGs and the board
python3 Native/Design/brand/build_brand.py --check   # fail if a committed file is out of date
```

Every run checks the contrast pairs listed under "Contrast" and stops if one fails.

## Shipped files (direction A)

`build_brand.py` writes the SVG sources. `export_brand.py` draws the PNGs from them; it needs a Mac
with Google Chrome (headless) and Pillow. Every PNG is opaque 8-bit sRGB with no alpha channel.

```sh
python3 Native/Design/brand/build_brand.py
python3 Native/Design/brand/export_brand.py           # on a Mac
python3 scripts/check-app-icon.py                     # the icon sets, anywhere
```

`export_brand.py` records each file's source and the source's SHA-256 in
`Native/Design/brand/export/manifest.json`. `build_brand.py --check` (in CI) fails if a source has
changed since the export.

| File | Size | Where | Source |
|---|---|---|---|
| App icon, light | 1024 × 1024 | `Native/Assets.xcassets/CrossedAppIcon.appiconset/OpenBrick-1024.png` | `directions/icon-a-light.svg` |
| App icon, dark | 1024 × 1024 | `…/CrossedAppIcon.appiconset/OpenBrick-1024-dark.png` | `directions/icon-a-dark.svg` |
| App icon, tinted | 1024 × 1024 | `…/CrossedAppIcon.appiconset/OpenBrick-1024-tinted.png` | `directions/icon-a-tinted.svg` |
| Phone host icon, the same three | 1024 × 1024 | `Native/Assets.xcassets/ShieldAppIcon.appiconset/OpenBrick-1024*.png` (its Mac sizes are unchanged) | as above |
| X profile image | 400 × 400 | `Native/Design/brand/export/x-profile-400.png` | `directions/x-profile-a.svg` |
| X header | 1500 × 500 | `Native/Design/brand/export/x-header-1500x500.png` | `directions/x-header-a.svg` |
| Open Graph card | 1200 × 630 | `Native/Design/brand/export/og-1200x630.png`, `Site/src/assets/og.png`, `Site/src/assets/og-launch.png` | `directions/og-a.svg` |
| Touch icon | 180 × 180 | `Site/src/assets/apple-touch-icon.png` | `directions/icon-a-light.svg` |
| Website hero, light and dark | 1200 × 300 (SVG) | `Site/src/assets/brand/hero-light.svg`, `hero-dark.svg` | `hero_a` in `build_brand.py` |

Each app icon set has one 1024 px iOS image per appearance. Xcode draws the smaller sizes. Both
apps target iOS 26, which takes the light, dark and tinted icons from the set and makes its own
clear look and Liquid Glass treatment from them.

**The X profile image** is drawn for X's circle, not cut from the square icon. The wall sits on the
circle's centre line with grass under it, and the sun, halo and all, sits whole in the upper right.
`build_brand.py` fails if the sun or a corner of the wall comes within 48 units (of 1024) of the circle.
The board shows it before and after at 400, 200, 48 and 32 px on X's light, dim and lights-out
backgrounds.

**The X header** runs day, dusk and night left to right, with the wall at dusk in the middle. The
profile image covers the bottom-left corner and the meadow is all there is. The safe areas on the
board are estimates.


## Construction

One wall, drawn one way. The numbers below are the drawing's own units and are the same in the
generator and in `BrickWallLayout` (StillCore).

| Measure | Value |
|---|---|
| Brick | 28 wide, 13 high, corner radius 2.2 |
| Mortar (every gap between bricks) | 3 |
| Course pitch (top of one course to the next) | 16 |
| Half brick | 12.5, so a half, a joint and a half fill one brick and its joint |
| Base shade | 2.4 high, inset 1 from each end, 0.6 above the bottom edge |
| Top light | 1.4 high, 70% opaque, 1.4 below the top edge |
| Ground shadow | an ellipse 16 wider than the wall on each side, 9 high, 20% opaque |

- **Running bond.** Even courses (counting from the ground) are whole bricks. Odd courses start and
  end with a half brick. Both are the same width, so the wall's ends are straight.
- **Three brick colours** rotate along a course and shift by one on each course.
- **Lines.** Nothing has an outline. The few drawn lines are the key's NFC arcs at 3 (the mortar
  width), its ring and shine at 5 with a 1.6 highlight, and grass at 1.4. Everything else is a flat
  fill. There are no gradients, shadows or glows; the ground shadow and the key's shade are flat shapes.
- **Pixel touches** (the moon, the bird, the hourglass) are square cells, the only square things.
  They're decoration.

### The walls

| Wall | Bricks | Use |
|---|---|---|
| The mark | 2 wide, 2 courses: 2 whole bricks on a half, a whole and a half | Favicon, app header, lockup, anywhere under about 40 px |
| The compact wall | 3 wide, 3 courses | The app icon (direction A), the one-colour glyph |
| The wall | 5 wide, 3 courses | Scenes and the small wall |

A tighten adds a fourth course in the lighter "fresh" brick. That's the only time the wall is taller.

### The sky

A scene is 350 by 190. The sky is three flat bands (top edge, 46 and 92), over three hills. The wall
stands on the near hill with its foot at y 150, centred on x 173, and is drawn 22% larger than the
unit grid.

| Sky | Looks like | Means |
|---|---|---|
| day | blue bands, a high sun, two clouds | protected |
| dawn | peach bands, a low sun on the right | onboarding, empty states, the key |
| gold | warm bands, a low sun on the left | tightened |
| dusk (new) | lilac down to peach, no sun, the first three stars | evening, before strict hours |
| night | deep blue, stars, the sleeping pixel moon | strict hours |
| grey | overcast, three clouds | something is off or couldn't be checked |

### Gaps

A gap is a brick out of the wall, with one brick lying in the grass ready to go back. For n open
gaps the drawing removes bricks in a fixed order: the middle of the top course first, then spread
along the top course, then the course below. It shows at most 5, and the bottom course always stands.
The wall is never shown ruined.

### The key

A round NFC tag on a keyring, brick-coloured, in a 120 by 132 box. In a scene it stands at the foot
of the wall, 60% size, leaning 6 degrees towards it, on the side away from a low sun.

## Palette

The scene palettes are in `BrickWallPalette` (Swift) and at the top of the generator, light then dark.
They're the A2 scene colours from DIRECTION.md, plus two additions in this round:

- **dusk**: sky `#CBC2F4` `#E4D5F6` `#FFDCCB` (dark `#221E46` `#33274F` `#4D3258`), hills `#C9D6D6`
  `#B2CCC3` `#C4DBCD` (dark `#26333B` `#20302F` `#293F3A`).
- **the wall on the canvas**: with no sky to dim with, dark mode uses the bright brick family around
  the `brick` token (`#E27A5B` `#F0896B` `#D56F51`) so the mark keeps 3:1 against the night canvas.
  Light mode uses the day bricks (`#C2502F` `#B0432A` `#CF6243`).

Brick colours are brand only. They're never a status.

## The wordmark

"openbrick", lowercase, drawn on one stroke with round ends (x-height 100, stroke 18). The bowls are
one circle and the arches one arc. The dot of the i is a small brick.

- It's **drawn, not typeset**, so an exported image never embeds a typeface. Text in the app and on
  the website stays in the system faces (DIRECTION.md, "Type").
- On canvas or wash it's two colours: "open" in ink, "brick" in `brick`.
- **On art it's one colour**: ink on light skies, light ink (`#F3F1EC`) on night.
- The lockup is the mark, a gap of 44 units, then the wordmark, centred on the x-height.

## Sizes and clear space

| Piece | Smallest | Clear space on every side |
|---|---|---|
| Mark | 16 px wide | one brick height (13 units of its own grid) |
| Lockup | 110 px wide | the height of the mark |
| Wordmark alone | 90 px wide | half its x-height |
| Scene | 160 px wide; below that use the small wall | none, it bleeds to its frame |
| Small wall | 60 px wide | one brick height |
| Glyph | 14 pt high | a quarter of its height |

A scene fills its frame and crops. `BrickWallView` looks after the crop: it never cuts the wall's
foot, it moves the high sun and the moon down into a short frame, and in a narrow frame it steps
the sun, the moon, the key and the loose brick in from the sides (the key and the brick end up in
front of the wall's end). That
holds from a square to a wide band. Narrower than a square the wall itself is cut, so use the small
wall there. In exported art, never crop into the wall, the sun or the moon.

## Do and don't

Do:

- use the generator or `BrickWallView`; never redraw the wall by hand or paste the art into another file;
- keep the wall whole unless a gap means something (an open gap in the protection check, a step left);
- pair every state with words. The drawing is never the only signal;
- use the mark below about 40 px and a scene above it.

Don't:

- make the wall grow, shrink or decay with use, or tie the number of bricks to days, streaks or counts;
- add faces, characters that react, rewards or confetti. The sleeping moon is the one playful thing;
- outline bricks, add gradients or drop shadows, or change the brick's proportions;
- recolour bricks with a status colour, or use brick red for a state;
- set the wordmark in a typeface, stretch it, or put the two-colour version on art;
- borrow from another brand: no other maker's marks, fonts, photographs or layouts, including dusk.bot
  and Brick.

## Contrast

Checked on every generator run (WCAG 2.x). Lettering needs 4.5:1. Standalone shapes on the canvas
(the mark, the small wall) and the key tag on the wall close-up need 3:1.

| Pair | Ratio |
|---|---|
| Wordmark "open" on canvas, light / dark | 18.03 / 16.72 |
| Wordmark "brick" on canvas, light / dark | 5.70 / 7.63 |
| Wordmark "brick" on wash, light / dark | 5.14 / 6.88 |
| One-colour wordmark on day, dusk, dawn sky (top band) | 12.43, 10.79, 13.26 |
| One-colour wordmark (light ink) on night sky | 12.46 |
| Mark on canvas, lightest brick light / darkest brick dark | 3.83 / 5.59 |
| Key tag on the wall close-up | 3.83 |
| Light scene: lightest brick on day horizon band (decoration) | 3.30 |
| Light scene: lightest brick on dusk horizon / day mid sky (decoration) | 2.98 / 2.97 |
| Light scene: lightest brick on day / dusk middle hill (decoration) | 2.55 / 2.25 |
| Night wall on the night sky (decoration) | 1.74 |
| Dark-mode day scene: bricks on the dark sky (decoration) | 1.28 to 1.92 |
| Dark-mode day scene: lightest brick on the dark hill (decoration) | 2.69 |

Inside a scene the wall is decoration, and the state is always stated in words beside it. That
holds in light mode where the lightest brick crosses the hills and dusk sky (2.25 to 2.98), as well
as in night and dark-mode scenes (1.28 to 2.69), where the wall dims with its sky per the shipped A2
palette. This round didn't change those colours; brightening the dark-mode scene bricks is a taste
call for the maintainer, noted in the PR.

## The SwiftUI component

`BrickWallView` is the one drawing. The app's screens use it today. The Live Activity and the widgets (W3) are meant to use it too, and haven't been built yet.

```swift
BrickWallView(.day)                              // the scene, filling its frame
BrickWallView(.night).brickWallFrame(.band)      // a band across a screen
BrickWallView(.gap(2), style: .wall)             // the wall alone, no sky
BrickWallView(.day, style: .glyph)               // one colour, for accessory widgets
BrickWallView(.withKey, label: "")               // decoration: hidden from VoiceOver
BrickWallView(.night, animated: false)           // widgets and Live Activities
```

### State (`BrickWallState`, StillCore)

A plain value: `Equatable`, `Hashable`, `Codable` and `Sendable`, so it can sit in a widget entry or
an ActivityKit content state.

| Field | Values |
|---|---|
| `sky` | `.day`, `.dawn`, `.gold`, `.dusk`, `.night`, `.grey` |
| `wall` | `.complete`, `.gap(n)`, `.tightened`, `.lifted`, `.broken`, and the building-up states `.pile`, `.firstBrick`, `.rows(n)` |
| `key` | the key stands beside the wall |
| `bird` | the pixel bird on a finished wall |

Shorthands: `.day`, `.dusk`, `.night`, `.gap(n, sky:)`, `.withKey`. `.gap(n)` brings n into what the
drawing shows, so `.gap(0)` equals `.day`. `spokenDescription(for: style)` is the picture in words
for VoiceOver, and names only what that style draws.

### Styles

| Style | Draws | Sizing |
|---|---|---|
| `.scene` (default) | sky, meadow and wall | fills its frame and crops, keeping the wall, sun, moon and key in view (see "Sizes and clear space") |
| `.wall` | the wall alone with its ground shadow, in the canvas brick colours | fits inside its frame |
| `.glyph` | the compact wall as one flat shape in the foreground style | fits inside its frame; tint it with `.foregroundStyle` |

### Behaviour

- **Dynamic Type.** `brickWallFrame(.band)` is 190 pt tall and drops to 140 pt at accessibility sizes,
  so the words keep the room. `brickWallFrame(.inline(.body))` makes the drawing as tall as a line of
  that text style (22 pt for body, 16 pt for caption, 41 pt for largeTitle at the default size) and
  grows with it.
- **Motion.** Clouds drift, stars twinkle, a new top row drops in, and a change of sky fades in over
  the old sky in 600 ms (DIRECTION.md, "Motion").
- **Reduce Motion.** Nothing moves: no drifting clouds, twinkling stars, falling bricks or sky
  cross-fade. Pass `animated: false` where nothing can move anyway (widgets, Live Activities).
- **VoiceOver.** With no label it reads `state.spokenDescription(for: style)` as an image. Pass a label to say
  something more specific, or an empty string to hide it as decoration.
- **Light and dark.** Every colour is a light and dark token pair. Night is the same in both.
- **Smart Invert.** The scene and the wall aren't inverted. The glyph follows its foreground style.

### Using it from an extension

The view has no app model behind it. It needs SwiftUI and `BrickWallState`. An extension either
links StillCore, or compiles `Sources/StillCore/BrickWall.swift` beside
`Sources/StillApp/BrickWallView.swift` and sets the compilation condition
`STILL_BRICK_WALL_STANDALONE`.

`scripts/check-brick-wall-standalone.sh` type-checks exactly those two files as an iOS app extension
and for macOS. It runs in `scripts/test.sh` and in the manual macOS CI job. `scripts/check-ui-copy.py`
also reads the imports as an early warning on Linux, where Xcode isn't available.

`OpenBrickScene` still exists as a thin front for older call sites. New code should use
`BrickWallView`.

## Not tested

- The component hasn't been built into a widget or Live Activity target yet. That's W3's first use of it.
- Nothing here has been seen on a real iPhone: not the icons on a home screen (light, dark, tinted,
  or how iOS 26's clear and glass treatment draws them), and not the component in a Lock Screen widget's tinted or vibrant rendering.
- The Open Graph card hasn't been seen in a real link preview (X, Messages, Slack), and the X images
  haven't been uploaded.
- The X safe areas on the board are estimates. X publishes the image sizes (400 by 400 and 1500 by 500), not how each client crops them. Check them on the live profile.
