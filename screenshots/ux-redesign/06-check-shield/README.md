# PR 6: protection check and shield

Actual iOS simulator UI (iPhone 17 Pro, iOS 26.5, Debug StillPhoneProtection).
- `before-check.png`: before. "1 of 9 gaps closed", then the same pattern ("Open. Screen Time access isn't allowed…" / "Open Lock-down") repeated, and "Can't check. Can't check." doubled.
- `after-check-light-dark-shield-preview.png`: the check (fixture `--screen "Check"`, built from StillCore's own rules with two gaps open) in light, a second light capture, and dark. Then the shield preview in light and dark (`--screen "Media gallery" --fixture-state shield`, Debug only).

The real shield is drawn by iOS from StillShieldConfiguration and can't be shown in the simulator. The preview is an app-drawn approximation from the same StillCore content. The real one is checked on a phone.
- `after-review-make-one-ax5.png`: after the review fixes. The passcode fix reads "make one", and at the largest text size each gap stacks its fix under the words.
