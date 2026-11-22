# Round 2, PR 2a: advanced pages (W5, IA-2 step 2a)

These come from the "W5 iPhone 17 Pro" simulator (iOS 26.5) running a **Release** build of StillPhoneProtection, captured with the T3 device tools.

- `L-`, `D-` and `A-` frames are fixture launches (`--fixture-ui --screen Settings --fixture-state settings-advanced`, locked), opened from settings › advanced. `L-` is light, `D-` dark and `A-` AX5.
- `R-` frames are a real launch on an unsigned simulator: protection off, and Screen Time and the Keychain unreadable.
- A `-2` suffix is the same screen scrolled.

| Frame | Shows |
|---|---|
| `L-settings-advanced-open` | Advanced open. **Screen Time passcode** (with its state) and **X and Instagram** lead. **more lock options** stays until step 2b moves the shield events. |
| `L-`, `D-`, `A-media-locked*` | The new X and Instagram page, locked. Media apps and the media gate both show the key glyph and can't change. |
| `R-media-real` | The same page with protection off. The media apps row is enabled (the real picker is untested: the unsigned simulator can't authorise Screen Time). |
| `L-`, `D-`, `A-passcode-locked*`, `R-passcode-real` | The new Screen Time passcode page. It holds the passcode vault (W2's `PasscodeVaultSection`, unchanged) and who holds the passcode. |

The fixture sets the settings row to "kept", but the page reads the real Keychain, which the unsigned simulator can't read. That's why the page says "The Keychain can't be read right now".

## Word counts (visible words, Release)

| Screen | Before | After |
|---|---|---|
| X and Instagram | The old media settings page, 45 words. Its media apps and gate lived on the old lock-down page, about 70 words. | 23 words (budget 25) |
| Screen Time passcode | Inside the 518-word lock-down page | 23 words of this page's own, plus the vault's text (W2's file, about 90 words) |

The vault's text is sentence case, with its own "Screen Time passcode" heading under the page title. That's W2's file, so it's flagged for W2 and not changed here.

At AX5, rows still squeeze the label beside the badge and switch, and in `A-media-locked` the eye badge overlaps the word "apps". IA-2 step 3 (card rows stack and drop the badge at AX sizes) fixes both.
