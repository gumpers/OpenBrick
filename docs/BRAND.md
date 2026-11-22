# OpenBrick: brand and interface

Status: integrated 16 November 2026. The OpenBrick presentation from Fable supersedes the earlier literary/square-only visual direction below. [PROJECT-BRAND.md](PROJECT-BRAND.md) governs current identity: system grotesque headings, warm paper/ink, brand-only brick accent, pill actions and small radii. The reviewed status, accessibility, key-gate and recovery requirements below still apply. Advanced tools retain hairline sections. Optical spacing inside the mark, key drawings, status glyphs and wordmark is exempt from the layout grid.

The following records the earlier interface direction; its type, palette, mark and square-only rules are superseded. Current implementation tokens live in `StillDesign.swift`.

## Character

OpenBrick should feel like a well-set page: quiet, exact, a little literary. Picture a tool made by people who read, closer to a Reasoning Machines essay or the Cursor settings pane than to a wellness app. Leave room on the page. Use precise words. Show status at a glance and keep detail available on request. Avoid hype, gamification, streaks, confetti, mascots, gradients and emoji.

The product is about restraint, and the interface should practise it.

## Type

All of these ship with iOS, so there are no font licences to manage.

| Role | Face | Use |
|---|---|---|
| Display | New York, Regular or Medium, 28–34 pt, tight leading | One sentence of status, onboarding headlines |
| Text | SF Pro Text, Regular, 15–17 pt | Body, explanations |
| Label | SF Pro Text, Medium, 12 pt, +0.4 tracking, sentence case | Section labels. No all-caps eyebrows. |
| Statement | New York, Regular, 20 pt | What one section is doing, on a screen that has several: "A key is paired with this device." |
| Figures | SF Mono, Regular, 13 pt, tabular | Counts, times, versions, diagnostics |
| Readout | SF Mono, Regular, 13 pt | Text the system reported, shown as it came and selectable: filter details, resolver addresses |

Support Dynamic Type to the largest accessibility size. The display face steps down to Text at the largest sizes rather than wrapping into four lines.

## Colour

Mostly ink on paper. Colour carries meaning and nothing else.

| Token | Light | Dark | Use |
|---|---|---|---|
| `paper` | #F6F5F1 | #111110 | Background |
| `ink` | #1A1A18 | #EDEBE6 | Primary text |
| `quiet` | #6B6A65 | #9A988F | Secondary text |
| `rule` | #E3E1DA | #2A2926 | Hairlines (0.5 pt) |
| `on` | #2F5D50 | #7FB7A4 | Filtering is working |
| `attention` | #9A5B13 | #E0A458 | Needs a step from you |
| `off` | #8C2F2B | #E07A72 | Filtering is not running |

No shadows or gradients, and no filled cards. Group content with spacing and a hairline.

## Layout

- 8 pt grid, 24 pt side margins, 40 pt between sections. The groups inside one section sit 24 pt apart, so they read as parts of it. Every gap is a multiple of 4.
- One primary action per screen, as a full-width text button in `ink` on `paper`, with an inverted press state. A press shows at once and fades on release, so a quick tap is never missed.
- Secondary actions are plain text links.
- Nothing you tap is under 44 pt, in either direction.
- One shape. Everything is square: no circles, capsules or rounded corners.
- Lists have hairline rows, 52 pt tall, with a label on the left and the value in `quiet` on the right.
- Icons are SF Symbols at light weight, and only where they speed recognition (the key, the certificate). Never decorative.
- Motion: 180–220 ms ease-out, cross-fades and position changes only. No springs or bounces.

## The home surface

It answers three questions and offers nothing else:

```
                                          Settings

Filtering X and Instagram.

Since 9:00 am, 23 images and 2 videos
were hidden. Nothing left this phone.


Certificate        Trusted
Key                Paired · NFC tag
Model              On device · warm



          [ Pause with your key ]
```

States, each a single sentence in the display face:

- `on`: "Filtering X and Instagram."
- `attention`: "One step left: trust the certificate."
- `off`: "Filtering is off. X and Instagram are closed until it's back."
- paused: "Paused until 3:40 pm."

Settings holds everything else: platforms, strictness, backend, advanced checkpoint, diagnostics, privacy and about. Any setting that weakens protection shows a small key glyph next to its value and asks for the key when changed.

## Voice

Write like a careful person explaining something to a friend: short sentences, plain words, contractions. A slightly unpolished line is fine. A slick one isn't.

- Say what happens: "OpenBrick hides the image and keeps the space in your feed."
- Name the limits: "OpenBrick can't see inside other apps. It only checks media from X and Instagram."
- Ask with the reason first: "To switch this off you'll need your key. That's the point of it."
- Errors say what to do: "The certificate isn't trusted yet. Open Settings › General › About › Certificate Trust Settings and turn on Still on-device filter."

Avoid: "seamless", "empower", "journey", "unlock your potential", "AI-powered", "military-grade", exclamation marks, and second-person guilt ("You've slipped"). Write numbers as figures. Use sentence case everywhere.

## In the feed

The blocked-image tile is the brand's most-seen surface. It stays a 320×180 neutral tile in `rule` grey, with no text, so it reads as absence rather than an alarm and stays legible in light and dark feeds. Blocked video stays a 403 and the app shows its own unavailable state.

## App icon and mark

Superseded on 20 November 2026: the app icon is brand direction A, "open sky" (a small brick wall under the sky), and the mark is four bricks. See [design/BRAND-SYSTEM.md](design/BRAND-SYSTEM.md). The single-line mark below is kept for the record.

The mark is a single horizontal line, like still water, set slightly below centre on `ink`, with a `paper` line. It's quiet at 29 pt and unmistakable at 1024 pt. It replaces the sunrise. Shield variants are dropped: there's one app and one icon.

## Implementation

- Tokens live in `Sources/StillApp/StillDesign.swift` (`StillDesign.Colour`, `StillDesign.Typeface`, `StillDesign.Space`, `StillDesign.Motion`). Type is set from `StillDesign.Typeface`, never by point size; only the older Mac root still names sizes.
- The set-up screens (Diagnostics, Lock-down, the key prompt, the URL filter’s first run, Overview, Traffic lab, Privacy & recovery) are on the tokens. They share a few components in the same file: `StillSection` (a labelled group under a hairline; `nested` when it belongs to the section above), `StillState` (a tone mark, one sentence, the reason), `StillActionRow`, `StillToggleRow` (an on-or-off row: a `Toggle` drawn as the word On or Off beside a square switch, and the system switch to VoiceOver), `StillReadout`, `StillField` and `StillNote`.
- A tone mark is a 24 by 2 pt bar in a status colour, above the sentence that says the same thing. `on` is kept for a filter that has been seen working (a probe that passed). A resolver answering, a paired key, an applied lock-down or a filter that is on but hasn't been checked is `ink`: true, but not proof that anything was filtered. A filter that is turned off, or isn't OpenBrick's, is `off`. One that is turned on but not running is `quiet`, like one that hasn't been read yet: iOS starts the filter on first use, so it isn't off, and nothing yet says it filters. Off and not known are never the same colour. The same rule holds off the filter: a verified category list and allowed Screen Time access are `ink`, a failed update and refused access are `attention`.
- Categories, Exceptions, Schedule, App coverage and the private browser still use the older primitives (`Card`, `Banner`, `Eyebrow`), which now draw from the tokens, and take their type, spacing and motion from them too. `Palette` is an alias of the tokens for those screens and goes when they are rewritten. They stay light-only until then, because they lean on system switches and pickers.
- `scripts/check-ui-copy.py` reads the SwiftUI source for chrome and words this document rules out, for the things that can be counted (gaps on the grid, type from the tokens, square shapes, one motion curve, 44 pt targets both ways, one primary button on first run), for the key prompts scrolling at the largest type sizes and having one primary button on each platform, for each status sentence being a sentence and landing on its tone, for no sentence carrying a state as the system spells it, for Privacy and the overview looking for the rules before saying they run, for the filter having one name on every screen, for the NFC reader staying quiet after a good read, and for the gates and labels the set-up screens must keep. It runs in CI. It doesn't build or render anything.
- Every new screen needs light, dark and largest-Dynamic-Type screenshots in `screenshots/`, captured with the existing `scripts/capture-simulator.py`.
