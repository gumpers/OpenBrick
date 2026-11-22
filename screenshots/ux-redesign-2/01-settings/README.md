# Round 2, PR 1: settings restructure (W5)

Actual iOS simulator UI: the "W5 iPhone 17 Pro" simulator (iOS 26.5) running a **Release** build of StillPhoneProtection. Captured with the T3 device tools. `Settings` frames are fixture launches (`--fixture-ui --screen Settings --fixture-state …`), which draw a state and change nothing. `R-real-*` frames come from a real launch on an unsigned simulator, so Screen Time can't be allowed and the Keychain can't be read.

The "before" frames (no longer kept in the repository) were:

| Before | Shows |
|---|---|
| `R-2-settings.png` | Release settings: 10 rows in four unlabelled groups |
| `L-3-protection-real.png` | The separate protection page |
| `R-3-protection-advanced-legacy*.png` | Its "advanced" row, the old lock-down page |
| `D-2-settings.png` | Settings in dark mode |
| `A-2-settings.png` | Settings at AX5 |

After (this folder). The prefix gives the variant: `L-` light, `D-` dark, `A-` AX5. A `-2`, `-3` suffix is the same screen scrolled.

- `L-settings-locked*`, `D-settings-locked*`, `A-settings-locked*`: locked.
  - **protection** has a status chip (locked, needs you or off, as on the old protection page) and holds what's locked, adult websites, strict hours and your key, with one footer line.
  - **you** holds your reason and look back.
  - **more** holds protection check (with its count), about (with the version) and advanced, which is closed.
  - **turn off protection** with the key glyph sits at the bottom.
  - The adult websites switch now reads **on** at full contrast while it's held by the key. Before, a disabled switch faded to grey and looked off.
- `L-settings-needs-you*`, `D-settings-needs-you`, `A-settings-needs-you*`: locked, but Screen Time access was withdrawn, so nothing is enforced. The chip says **needs you** and the footer says "Screen Time is off. allow it to relock." in attention.
- `L-settings-advanced*`, `D-settings-advanced*`: advanced open (its mark is a down/up chevron, not a page arrow). It shows more lock options (the old lock-down page, kept until PR 2 moves its passcode, media and shield-event parts), X and Instagram, and delete an app (key).
- `L-settings-off`: protection off. The chip says **off**, there's no turn-off link and what's locked opens the picker.
- `L-settings-no-st*`, `A-settings-no-st*`: Screen Time not allowed. The footer says so and has an **allow** button that asks in place.
- `L-about`, `L-about-privacy-sheet`, `D-about-privacy-sheet`: privacy is now a sheet in about, its one door.
- `L-home-locked`: the home's rows now use the settings labels (your key, protection check).
- `L-check`: the check fixture, unchanged.
- `R-real-settings`, `R-real-settings-after-allow`, `R-real-check-after-fix`: a real launch. With Screen Time not allowed, **allow** in settings and **fix** in the check both ask in place. They report "Screen Time wasn't allowed. nothing changed." right under the control (settings) or under the count (check), and VoiceOver reads it out.

## Word and control counts (Release, visible words, accessibility tree)

| Screen | Before | After |
|---|---|---|
| settings (locked) | 33 words, 10 controls, plus the protection page's 23 words and 5 controls one level down | 49 words, 10 controls, one screen |
| settings (protection off) | 33 + 23 | 36 words, 9 controls |
| settings (advanced open) | — | 60 words, 13 controls |
| your key (locked) | delete an app row | row removed (its one door is advanced) |
| home (locked) | 19 words | 21 words (longer row labels) |

After counts are the first count plus the status chip's word, after the review fixes.

## What changed

- Depth: the protection page is gone. Strict hours loses a door, and lost key plan, privacy and delete an app each lose one, so each has a single door in Release. X and Instagram's own key, app lock, reason, look back and privacy rows are now Debug only.
- Rarely used controls are behind one closed group.
- AX5 rows still squeeze the label beside the badge. That's IA-2 step 3 (the `StillDesign` pass), not this PR.
