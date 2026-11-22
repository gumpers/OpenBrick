# PR 3: the home

Actual iOS simulator UI (iPhone 17 Pro, iOS 26.5, Debug builds). The "Home" and "Lock home" frames are fixture launches, which change nothing.

- `before-full-app-home-and-crossed-home.png`: before. The full app opened on the media filter page ("Explicit media in X isn't blocked yet.", in development, a launch offer). Crossed's home is shown locked and new.
- `after-locked-step-ready-empty-error.png`: after, in the full app: locked (tighten now is the one action), a step left (make key), the lock off (lock it), nothing chosen, and Screen Time switched off in Settings.
- `after-night-tightened-delete-offline.png`: strict hours at night (calls only till 6 am), tightened (golden hour, a fresh row, tighten more and end early), the window for deleting apps, and offline.
- `after-dark-ax5-real-settings-media.png`: dark locked, dark step, the largest text size, then a real launch with app data cleared (not now → home → settings → X and Instagram media, the old media page now one tap into Settings).
- `after-crossed-locked-off-new-attention-unlock.png`: Crossed (App Store v1, lock-only), locked (turn off behind the key), off, new, Screen Time off, and the key prompt (restyled in 5/7).
- `after-review-crossed-delete-steps-tighten-off.png`: after the review fixes. Crossed locked, with "delete an app" behind the key. "1 step left" counts only what is missing. With the lock off, "tighten now" is still in reach.
