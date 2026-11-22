# OpenBrick design direction

Status: chosen, 17 November 2026. The maintainer picked **variant A, "open sky"**. Variant B was not taken, and its mockup is kept for the record. The maintainer then asked for fewer words and richer designs, which became the second round, [A2](mockups/variant-a2.html). **A2 is the reference for Phase 3**: where its screens and copy differ from the text below, A2 wins.

Where this conflicts with [PROJECT-BRAND.md](../PROJECT-BRAND.md) (paper and ink only, small radii, sentence case), this document wins, because the maintainer asked for a friendlier, dusk.bot-inspired feel. [BRAND.md](../BRAND.md)'s status colours, accessibility, key-gate and recovery rules still apply unchanged.

## What we took from dusk.bot, and what we didn't

dusk.bot was read on 17 November 2026 (the page text only; fonts and colours as given in the brief).

Taken: the **feel**. That means an airy white page, a lowercase, short, warm voice, soft pastel scenes, pill buttons, generous rounded cards, one small pixel-art touch, numbered onboarding with no account, and few words.

Not taken: dusk's name, artwork, illustrations, typefaces (General Sans, Pixelify Sans, Geist Mono), exact palette or wording. OpenBrick's colours below are its own, with its own hues and contrast checks. Its scenes are its own subject: a small brick wall in a meadow under a changing sky, and a key. No font files are bundled, so there are no font licences to record.

## The idea in one line

**A small brick wall you built yourself, and the only key to it.** The brick is the protection, and the key is the hero. The sky over the wall shows the time of day (strict hours turn it to night). A missing brick in the wall means a gap the protection check can close. That's the whole metaphor. It's never a score, and the wall never grows or decays with use. Opt-in smart streaks ([SMART-STREAKS.md](SMART-STREAKS.md)) build a **second, personal wall** on their own screen; this wall still only means "protection is on".

## Voice

Lowercase, short, warm and plain. Write like a friend who built the thing and is on your side. Never shame, never hype.

Rules:

1. **Lowercase for everything the app writes**: headings, buttons, labels, rows and body copy.
2. **Proper nouns and system names keep their case.** Write X, Instagram, Screen Time, Face ID, Settings, NFC and QR the way Apple and the apps spell them, so people can find them. OpenBrick is "openbrick" in the wordmark and in our own sentences.
3. **The person's own words are never changed.** Their reason is shown exactly as they typed it.
4. Figures for numbers. Times follow the phone's locale ("10:00 pm" or "22:00", never both on one screen).
5. One idea per sentence. One short line under a heading, at most two.
6. Say what happens and what it costs: "free, no key." "ending early needs your key."
7. Lead with what's true and done, then the next step: "one step left." beats "nothing is locked."
8. Unchanged from BRAND.md: no exclamation marks, no "seamless", "empower" or "journey", no guilt ("you slipped"). Errors say what to do.

| Before | After |
|---|---|
| Nothing is locked. | let's put a brick in the way. |
| Your apps are locked. They stay locked until you tap your key… | all locked. only your key loosens it. |
| Turn off with your key | loosen with your key |
| Tighten now (menu of menus) | tighten now · free, no key |
| Calls only from 22:00 to 06:00 | calls only, 10:00 pm – 6:00 am |
| 1 of 9 gaps closed | 7 of 9 gaps closed. 2 open. |
| Open. Screen Time access isn't allowed, so the lock-down can't do this. | needs Screen Time. allow it once and 4 of these close. |
| Your key is an NFC tag you supply or a QR code you print. Make one here, copy it, then read the copy back to finish pairing. | your key is a sticker or a printout. keep it somewhere you'd have to walk to. |
| Recovery without a key is off. (in Diagnostics) | lost-key plan · a 72-hour wait, then a new key |
| This was blocked because you asked it to be. | blocked because you asked it to be. |
| Face ID and your passcode can't stand in for it. That's the point. | Face ID can't stand in for it. that's the point. |

## Palette

All the pairs below pass WCAG AA (4.5:1) for text. Results come from [`contrast-check.py`](contrast-check.py) (run on the Mac): `python3 docs/design/contrast-check.py`. Hairlines are decorative. Every state that matters also has a shape or a word, so colour is never the only signal.

### Status colours (both variants, kept semantic)

These keep BRAND.md's meanings. `on` is used only for something seen working, `attention` for "needs a step from you", and `off` for "not running". Something unknown is never shown as off.

| Token | Light | Dark | Shape that goes with it |
|---|---|---|---|
| `on` | #1C7347 (5.9:1 on white) | #5FD39A (10.1:1) | filled dot |
| `attention` | #8A5608 (6.2:1) | #F2B65A (10.4:1) | half dot, plus "needs you" |
| `off` | #B12A1F (6.5:1) | #FF8A80 (8.3:1) | ring, plus "off" |
| `quiet` (unknown) | ink-3 | ink-3 | dotted ring, plus "not checked" |
| true but unproven | ink | ink | filled dot in ink: an applied lock ("locked"), a paired key, strict hours running |

An applied lock is shown in ink, not green, as BRAND.md requires: it's true, but it isn't proof that anything was blocked. Green is for a protection-check item seen closed.

### Brand

| Token | Light | Dark | Use |
|---|---|---|---|
| `brick` | #B0432A (5.7:1 on white) | #F0896B (7.6:1) | the mark, the key, the wall, one highlighted word. Never a status. |

### Variant A, "open sky"

| Token | Light | Dark |
|---|---|---|
| `canvas` | #FFFFFF | #0F1117 (night) |
| `wash` (cards, sheets) | #F5F3EE | #191C25 |
| `hairline` | #E6E2DA | #262A34 |
| `ink` | #16161B (18.0:1) | #F3F1EC (16.7:1) |
| `ink-2` | #4A4852 (9.0:1) | #B7B4BF (9.3:1) |
| `ink-3` | #6A6772 (5.5:1; 5.0 on wash) | #8E8B97 (5.7:1) |
| `pill` (secondary button) | #EEECE6 (ink 15.3:1) | #242833 (ink 13.0:1) |
| scene: sky, cloud, meadow, peach, lilac, butter | #DCE9FF, #FFFFFF, #D6F0DD, #FFE1CF, #E9E1FF, #FFF0BF | #1C2542, #2A3352, #1F3A2E, #3D2A22, #2B2542, #3A3218 |

### Variant B, "brick stack"

| Token | Light | Dark |
|---|---|---|
| `canvas` | #FBFAF7 (warm paper) | #121214 |
| `card` | #FFFFFF | #1D1D21 |
| `ink` | #1A1917 (16.8:1) | #F2EFE9 (16.3:1) |
| `ink-2` | #4C4943 (8.6:1) | #BDB8AE (9.5:1) |
| `ink-3` | #6B675F (5.4:1) | #938E85 (5.8:1) |
| primary button | #A8401F, white text (6.1:1) | #F08A6C, #1A0D08 text (7.7:1) |
| `pill` | #EFECE5 | #26262B |
| tiles: key (butter), tighten (peach), strict hours (lilac), check (mint), look back (sky) | #FFEFB8, #FFDCC8, #E6DEFF, #D4F1DF, #D8E7FF (ink ≥13.6:1, ink-2 ≥6.9:1) | #3A3218, #3D2619, #2B2542, #183326, #1B2A44 (ink ≥11.1:1) |

### Accent hues (illustration only, never text)

#C2502F brick, #2D6FD6 sky blue, #7A5AE0 plum, #2E9E62 leaf, #F2B33D sun, #E8578A rose, #1E9E95 sea. They're used in small amounts in scenes and tile icons.

## Type

System faces only, so nothing is bundled and nothing needs a licence.

| Role | Variant A | Variant B | Size (Dynamic Type style) |
|---|---|---|---|
| display (status sentence, step titles) | SF Pro Rounded, semibold, tracking −2% | SF Pro Display, bold, tracking −3% | 30–34 pt (`.largeTitle`) |
| title (card titles) | SF Pro Rounded, semibold | SF Pro, semibold | 20 pt (`.title3`) |
| body | SF Pro Text, regular | SF Pro Text, regular | 17 pt (`.body`) |
| note | SF Pro Text, regular, ink-2 | same | 15 pt (`.subheadline`) |
| label (section labels, lowercase, no tracking games) | SF Pro Rounded, medium, ink-3 | SF Pro, medium, ink-3 | 13 pt (`.footnote`) |
| figures (times, counts) | SF Mono, medium, tabular | SF Mono, medium, tabular | follows its line |

In SwiftUI: `.font(.largeTitle.weight(.semibold)).fontDesign(.rounded)` and `.monospacedDigit()`. Every style scales to AX5. The display face steps down to `.title` at accessibility sizes, so a status sentence never runs past three lines.

## Shape

- Pill buttons (`Capsule`), minimum 50 pt tall (44 pt target plus breathing room), label 17 pt medium. One primary per screen: ink (A) or brick (B). Secondary is a `pill` fill with ink text. Tertiary is plain ink text with an arrow glyph, never underlined.
- Cards: 18 pt continuous radius (A, wash fill, no border) or 20 pt (B, white card with a hairline, or a pastel tile). Rows inside cards are 52 pt tall with hairline separators inset 16 pt.
- Sheets: system sheet with a 28 pt top radius, wash background.
- No shadows, no gradients (the scenes are flat layers), no glow. Pixel art is square cells, the only square thing.
- Spacing: a 4 pt grid. 20 pt side margins, 28 pt between sections, 12 pt inside a card.

## Iconography

- SF Symbols at medium weight, in ink or ink-2, only where they speed recognition: key, lock, moon, clock, checklist, calendar, phone.
- The **mark**: four bricks in a rounded square (two courses, offset), brick on canvas. This finally matches PROJECT-BRAND.md's described mark.
- The **key figure**: a rounded key-tag shape (a round NFC sticker on a keyring) drawn in brick. It's the hero on the key screens and in onboarding step 4.
- Status glyphs: dot, half dot, ring and dotted ring (see Status colours above). These replace the 24×2 tone bar.

## Illustration and the pixel touch

Round 2 (19 November 2026) turned the wall into one drawing system with its own rules, a dusk sky and a single SwiftUI component: see [BRAND-SYSTEM.md](BRAND-SYSTEM.md). The three directions for the app icon, the X profile and the website are on [the brand board](mockups/brand-round2.html), waiting for the maintainer's pick.

- **Scenes** are flat, layered, soft pastel vectors with no gradients: a sky band, two hill layers, a low brick wall and occasionally a cloud. They're drawn in-house as SVG and shipped as PDF or SVG in the asset catalog, with dark variants. In variant A they appear as a 160–200 pt band at the top of the home and of each onboarding step. In variant B they appear once, small, inside the status card.
- Scene states (A): **protected** shows a complete wall in daylight. **One step left** shows the wall with one brick missing, lying in the grass. **Strict hours** shows the same wall at night. **Tightened** shows the wall with an extra course of bricks on top until the tighten ends.
- **One pixel touch per variant**, decorative only and hidden from VoiceOver:
  - A: a small pixel **moon** that appears in the night sky during strict hours, eyes closed. It's the one playful thing.
  - B: a pixel **keyring** on the key tile. When a key is paired, a pixel key hangs on it. When it isn't, the ring is empty.
- No mascots that talk, no characters that react to behaviour, no rewards. The streak screen's pip ([SMART-STREAKS.md](SMART-STREAKS.md), default look) is drawn static with two poses by time of day; it never reacts to a relapse. A milestone adds one piece to the streak wall, with no confetti.

## Motion

- 200 ms ease-out cross-fades and position changes, unchanged from BRAND.md. Sheets use the system spring.
- The scene's sky cross-fades from day to night over 600 ms when strict hours begin. A tighten drops the extra bricks in one at a time over 300 ms.
- The tap-your-key prompt: the key figure pulses once (scale 1→1.04→1) while it waits. It doesn't loop.
- Under **Reduce Motion** everything becomes an instant swap or a plain cross-fade. Nothing drops, pulses or blinks.

## Information architecture

### What the home answers

1. **Am I protected right now?** One status sentence and one line, in the person's terms ("all locked." / "one step left." / "strict hours until 6:00 am.").
2. **What's the one thing to do next, if anything?** One primary button, only when there's a step. When protected there's no primary button; the always-free action is the most visible thing instead.
3. **I want it tighter, now.** *Tighten now*, always visible, with the note "free, no key".
4. **What's set up?** At most four rows: what's locked, strict hours, your key, protection check (with its count). Look-back appears as a quiet row once a week has passed.

The full app and Crossed share this one home view. Crossed hides the rows for features it doesn't ship.

### What moves to settings

- **protection**: apps and categories, adult websites, strict hours, deleting an app with your key, and the X and Instagram media filter shown as "in testing" until it's verified on a phone.
- **your key**: main key, spare key and the lost-key plan (delayed recovery), moved out of Diagnostics.
- **you**: your reason, look-back.
- **privacy**, **help** (what openbrick can and can't do), **about**.

### What's hidden from the normal build

These move behind a new `STILL_DEVELOPER_TOOLS` compilation condition, set only for Debug builds of StillPhoneProtection:

- Diagnostics, Traffic lab, App coverage, Overview, Categories, Exceptions and the legacy Schedule (website rules, the URL filter's service URL and token, and the Mac proxy coverage);
- Media tunnel spikes (S1b, S3 and so on);
- the preferred processor, the desktop check and "your own checkpoint";
- the private browser and the legacy "Privacy & recovery" pause;
- fixture banners ("UI preview · simulated state").

Phone test sessions use a Debug build, so its routes (Settings › Advanced › Diagnostics and so on) stay reachable there. Phase 3 adds a note to the doc wherever a label it references changes.

### Names (one name per thing)

| Thing | Name |
|---|---|
| The Screen Time protection as a whole | **protection** (on, off). Lock-down, App lock and "the lock" are retired. |
| Apps and categories chosen | **what's locked** |
| The media-gate toggle | **keep X and Instagram locked until the media filter works**. It's under the media filter, not mixed in with general protection. |
| Temporary tighter set | **tighten now** |
| Daily tighter window | **strict hours** |
| Delayed recovery | **lost-key plan** |
| F3 | **protection check**, whose items are **gaps** that are **closed** or **open** |

## Onboarding: four steps from install to protected

A welcome, four numbered steps and a done screen. There's no account. Steps 2–4 follow Apple's required order: Screen Time authorisation, then app picking, then key pairing. Each step has one primary button. "Not now" is available only where skipping leaves nothing half-done, and the done screen lists anything skipped.

0. **welcome**: "openbrick puts a brick in the way." It covers *what this can do* (lock the apps and sites you pick, stop them being deleted, show your own words when you reach for one, tighten any time without a key) and *what it can't* (see what you look at, since nothing leaves this phone; make it impossible: turning off Screen Time access in Settings still drops it, and openbrick makes that slow and visible, not impossible). Button: **let's set it up**, with the note "about 4 minutes". In A2 this is four chips, the last being **not unbreakable**. Tapping it opens a short sheet saying the same honest limit: turning off Screen Time access in Settings still drops the lock, and openbrick makes that slow and visible.
1. **why you're here**: "write a line to future you." It's optional and kept on this phone. A live preview shows the shield with their words. Button: **next**. Link: **skip, i'll write it later**.
2. **allow Screen Time**: "iOS asks once." "openbrick uses it to lock apps. it never sees what you do in them." Button: **allow Screen Time**, which brings up the system prompt.
3. **pick what to lock**: "pick what should wait." Shows the system app picker and **block adult websites** (on by default). Suggestions: browsers, X, Instagram, Reddit. Button: **choose apps** and then **next**.
4. **make your key**: the key is the hero. "your key is a sticker or a printout. keep it somewhere you'd have to walk to." Choose **NFC tag** or **printed QR**, write it or print it, then **test it** (tap or scan once). Optional extras: **add a spare key** and **lost-key plan** (a 72-hour wait). Whether to offer the lost-key plan here is still the maintainer's call (PRODUCT-ROADMAP.md, decision 2). A2 shows it as one **lost key plan · 72 h wait** row, off by default, under the NFC/QR choice. Spare keys are added later from your key.

Done: "you're all set." A summary (what's locked, key paired, reason written or skipped). Button: **turn on protection**, which is free because tightening never needs the key. Note: "turning it off will need your key."

## Phase 3 implications (for whoever implements the chosen variant)

- **Copy in StillCore.** The status sentences (`LockStatus`, `MediaProtectionStatus`), the protection-check strings, the tighten labels and the shield copy (`ShieldContent`) are StillCore strings with StillCore tests. A lowercase voice needs copy-only edits there and in their tests. A blanket `.lowercased()` in views would break proper nouns ("x", "screen time") and the person's own reason, so it isn't an option. **Decision needed:** allow copy-only StillCore edits (no logic, tests updated in the same PR), or keep StillCore sentences in sentence case and lowercase only the view-authored chrome. Recommendation: allow the copy-only edits.
- **`scripts/check-ui-copy.py`** needs deliberate updates, each one named in its PR:
  - The rounded-forms allow-list grows to the new card, tile and sheet components.
  - A new rule says app-authored labels and buttons are lowercase, except for the allowed proper nouns.
  - The sentence-case regexes for Diagnostics statements and the NFC sheet stay, because those are a developer screen and system-presented text.
  - The square-cells-only exception covers pixel art.
- **No key-gate change.** Every loosening control keeps its key glyph and prompt. Tighten now and adding strict hours stay free.
- **Shield.** Only the icon (pixel brick wall or the key figure, as a UIImage), the colours and the words change, within `ShieldConfiguration`'s limits.
- **M1 spike session** (fixed build at cedb7e0): don't rebuild or install it. When a PR renames a label the doc references (Lock-down, App lock, Tighten now, Protection check, Diagnostics › Your key), add a note to the doc.

## Built (November 2026)

A2 was built in seven reviewed PRs: #113 tokens and components, #114 onboarding, #115 home, #116 tighten, strict hours and protection, #118 key, spare and recovery, #119 protection check and shield, and #120 developer tools Debug-only with settings, about, privacy and look-back. Before-and-after simulator screenshots are in `screenshots/ux-redesign/`. Developer and spike screens exist only in Debug builds (`STILL_DEVELOPER_TOOLS`). Two things are still to be checked on a phone: real NFC/QR pairing, and the shield's icon and wording.

## A2: the second round on variant A

The maintainer's note: "remove useless text and subtext and improve the designs they're good make more".

- **Fewer words.** Each screen has one headline and at most one short line. Buttons are 1–3 words. Helper captions, labels that restate the obvious, counters, footnotes and explanations of iOS mechanics are gone. On the same 17 screens, the word count fell from 790 to 304 (−62%). Across all 40 A2 frames the average is 15 words a frame, against A's 46.5. Counts are of visible text inside the phone frames.
- **Richer scenes.** The sky is three flat bands with a soft halo round the sun. There are three hill layers with tufts and pixel flowers, and bricks with a shaded base and a highlight edge. A soft shadow sits under the wall, which is 22% larger than in A. Each state has its own mood: day (locked), dawn (onboarding, empty), golden hour (tightened), night with a sleeping pixel moon (strict hours), overcast (error) and a lifted brick under a pixel hourglass (delete window). A small pixel bird sits on the finished wall. There are still no gradients.
- **Hierarchy.** Headlines are 36 pt rounded semibold, the lede 19 pt, rows 58 pt with tinted icon badges, and primary buttons 56 pt tall. There's more air between groups.
- **Shield subtitle**: "blocked, as you asked." This replaces "blocked because you asked it to be." (It's a StillCore string, so the change is copy-only.)
- **Coverage.** Every screen in the layout plan is drawn: onboarding with the finish, six home states, tighten (picker and active), strict hours and Calls only, the key screens in light and dark (paired, add a spare, lost key, the recovery countdown, NFC, QR, the key-required confirmation), the protection check, look-back, settings, about, privacy, the shield, and empty, error and offline states.
- **Motion** is specified in the mockup's last section, with a reduce-motion fallback for each effect. The new A2 colour pairs are added to `contrast-check.py`, and all of them pass AA.

## Variants

Both variants share the voice, the IA, the onboarding steps, the status colours and the copy above. They differ in layout, type and how much colour they use.

- **A, "open sky"** (chosen): calm, airy and scene-led. A white canvas with an illustrated sky-and-wall band at the top of the home and of each onboarding step. One column of soft wash cards, ink pill primaries and SF Pro Rounded. The scene does the emotional work: day, night, or a brick missing. Pixel touch: a sleeping moon during strict hours.
- **B, "brick stack"** (not taken): tactile, warm and tile-led. A warm-paper canvas where the home is a stack of rounded pastel tiles, each feature its own colour, like bricks: the key tile big and butter-yellow, tighten in peach, strict hours in lilac, check in mint. Brick-red primary pills, SF Pro Display bold with tight tracking, mono figures. Pixel touch: a pixel keyring on the key tile.

Mockups: [mockups/index.html](mockups/index.html) links [A2](mockups/variant-a2.html) (current), [variant A](mockups/variant-a.html) and [variant B](mockups/variant-b.html). Each file is self-contained HTML at 390 px phone width, with a light/dark switch.
