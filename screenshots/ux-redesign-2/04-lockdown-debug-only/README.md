# Round 2, PR 2b part 2: the old lock-down page leaves Release (W5, IA-2 step 2b)

From the "W5 iPhone 17 Pro" simulator (iOS 26.5) running a **Release** build. These are fixture launches (`--fixture-ui --screen Settings --fixture-state settings-advanced`, locked) with advanced open.

| Frame | Shows |
|---|---|
| `L-settings-advanced` | Light. Advanced holds Screen Time passcode, X and Instagram, and delete an app. **more lock options** is gone. |
| `D-settings-advanced` | Dark. |
| `A-settings-advanced`, `A-settings-advanced-2` | AX5. The badge still squeezes the label at AX sizes. IA-2 step 3 fixes that. |
| `L-`, `D-`, `A-media-locked` | settings › advanced › X and Instagram, **locked**. **media apps** opens, because adding is free (#136, which the old page allowed). The media lock switch is on, so it shows the key: switching it off needs your key. With it off, it can be switched on while locked. The fixture can't show that state. |

The shield events that only the old page had are in protection check › recently (`../03-recently`). Debug builds still open the old page from developer › advanced and spikes.

Words: settings loses one row label (3 words) in Release, and the 518-word old page leaves Release.
