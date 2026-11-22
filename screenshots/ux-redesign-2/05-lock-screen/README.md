# Lock screen switches in settings (W5, after IA-2 step 2b)

From the "W5 iPhone 17 Pro" simulator (iOS 26.5) running a **Release** build. These are fixture launches (`--fixture-ui --screen Settings --fixture-state settings-advanced`).

| Frame | Shows |
|---|---|
| `L-settings` | settings › protection: **lock screen** sits directly under **strict hours**. |
| `L-`, `D-`, `A-lock-screen` | The lock screen page: W3's two switches (`LockScreenSettingsSection`), as house switch rows. "show strict hours on the lock screen" is on unless turned off. "a note when strict hours start and end" is off unless turned on. |

On a fixture launch the switches show their defaults and write nothing, so the frames don't depend on earlier runs.

Words: 2 for the settings row. The page has 17 (its title and two switch labels), plus the refusal line when notifications are off.
