# PR 5: key, spare and recovery

Actual iOS simulator UI (iPhone 17 Pro, iOS 26.5, Debug builds). "Key" and "Lost key" are fixture launches of the full app; "Lock unlock" and "Lock key" are Crossed fixtures. Fixtures change nothing.

- `before-key-diagnostics-prompt.png`: before. "Your key" from Settings had no spare or recovery; those lived in Diagnostics. The old key prompt.
- `after-key-paired-spare-new.png`: your key, paired; with a spare; before any key.
- `after-lost-key-off-idle-counting-ready.png`: the lost key plan off (a switch), on ("lost your key?" and "start the wait"), waiting (the countdown and "cancel the wait"), and ready ("make the new key").
- `after-prompt-light-dark-ax5-crossed-key.png`: the key prompt (light, dark, largest text size), then Crossed's key page in light and dark.
- `after-real-launch-keychain-unavailable.png`: a real launch. An unsigned simulator build has no Keychain, so "make key" shows the coordinator's message instead of doing nothing. Pairing itself needs a signed build on a phone.
- `after-review-crossed-lock-only-spare-remove-countdown.png`: after the review fixes. Crossed's key page is lock-only: "make a new key", plus "delete an app" when locked; no spare or lost key plan. The full app's spare is a status row with an explicit "remove the spare". The countdown reads "3 d". The ready page restores its notes.
