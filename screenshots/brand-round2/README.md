# Brand round 2: the brick-wall component

Simulator screenshots of `BrickWallView` (Sources/StillApp/BrickWallView.swift), taken on 19 November 2026
on an iPhone 17 Pro simulator (iOS 26.5) from a Debug build of the Still scheme. They show the
component gallery, a Debug-only fixture page, not a product screen. Nothing was locked and no key was made.

```sh
--fixture-ui --screen "Media gallery" --fixture-state brick-wall
```

| File | Shows |
|---|---|
| `brick-wall-light.png` | every state and style, light |
| `brick-wall-dark.png` | the same, dark |
| `brick-wall-light-ax5.png`, `brick-wall-light-ax5-lower.png` | the largest Dynamic Type size (AX5), top and scrolled: the glyph grows with its line of text |
| `brick-wall-frames-light.png`, `brick-wall-frames-dark.png`, `brick-wall-frames-light-ax5.png` | the scene in a band (`brickWallFrame(.band)`: 190 pt, 140 pt at AX5), a 100 pt strip and squares, to show what the crop keeps (`--fixture-state brick-wall-frames`) |
| `brick-wall-sky-fade-light.png` | eight frames at 20 fps from a screen recording, after tapping "next sky" on the frames page: night fades to day over about 0.3 s of visible change (0.6 s ease-out in total), with no flash of the page behind it |
| `design-gallery-scenes-light.png` | the older `OpenBrickScene` call sites, now drawn by the same component |

All the brick-wall files above were recaptured on 19 November 2026 at 7baa081 or later (later commits don't change what these pages show) (the dark ones
with the simulator in dark appearance). Not shown: Reduce Motion (the drawing is simply still), and
the component inside a widget or Live Activity, which W3 builds.
