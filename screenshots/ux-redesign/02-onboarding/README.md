# PR 2: onboarding

Actual iOS simulator UI (iPhone 17 Pro, iOS 26.5, Debug StillPhoneProtection). The "Setup N" frames are fixture launches (`--fixture-ui --screen "Setup N"`), which change nothing.

- `before-no-onboarding-and-old-media-setup.png`: what a real first launch showed before (the home, with no onboarding), and the old six-step media setup (fixture only): steps 1, 2 and 5.
- `after-welcome-why-screen-time-apps.png`: the welcome and steps 1–3.
- `after-key-lock-protected.png`: step 4 before a key, step 4 with a tested key and the lost key plan, then "you're protected".
- `after-real-first-launch-dark-ax5.png`: a real first launch with app data cleared (no fixture) opening on the welcome, then "start" leading to step 1; steps 3 and 4 in dark mode; the welcome and step 4 at the largest accessibility text size (the content scrolls).
- `after-review-not-now-escape.png`: after the review fixes, a real launch with cleared data. Step 2 has "not now", which leaves for the home; a relaunch stays on the home (still the old media page until 3/7); step 3 has "not now" too.
