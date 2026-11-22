# TightenEntry: the in-app door to the tighten sheet (W5, for W3's Control Center control)

These frames come from **throwaway test builds** of this branch, not from the committed code. Each test build added launch arguments that called `TightenEntry.shared.open()` itself, and let fixture sessions through, which the committed code drops. Simulator "W5 iPhone 17 Pro" (iOS 26.5), Release, light, 1x. There's no light, dark or AX5 set: this PR changes no visible screen, and the sheet is W2's `TightenSheet`, unchanged.

| Frame | Build | Shows |
|---|---|---|
| `T-from-home` | first version (98cce3b) | `--screen Home` (locked fixture): a request opens the home's own tighten sheet. Nothing is chosen or started; **tighten** still needs a tap. |
| `T-from-settings-before`, `T-from-settings-after` | first version (98cce3b) | Settings is open when the request arrives. The stack goes back to the home, then the same sheet opens. |
| `T-cold-launch` | reworked version (f18dd7a) | The request is made before the root appears, as on a cold launch from Control Center. The sheet opens once the home is up. A second request 2.5 s later, while the sheet is up, changes nothing. |

On the reworked build (f18dd7a) the first two cases also passed: from the home, and from settings. I didn't keep frames of those runs.

On a home with no tighten button (the setup state), the first version took the request, went home and opened nothing. Since the Opus review of cd341b0, the app doesn't go home at all when the home has no tighten button or a tap couldn't open it (`noButton`). The request is dropped where the person is.

## Untried

The decision itself is StillCore's `TightenEntryGate`, and its unit tests cover every drop reason and staleness (`TightenEntryGateTests`, also run on Linux). These app-side paths weren't exercised on a simulator or device:
- dropping a request behind a key prompt, during key pairing or verification, or under the app's alert;
- the `somethingPresented` check, before the pop and again before delivery, with a real sheet, picker or dialog up;
- cancelling the pending delivery when the app leaves the foreground, or when someone pushes a page within the 0.45 s wait. Driving the simulator from outside takes about a second per tap, too slow to land inside that window;
- dropping a stale request (older than 5 s) in the app;
- dropping a request when the home has no tighten button or tightening is unavailable or busy (`noButton`), in the app;
- the real App Intent and Control Center path. That's W3's PR, on a signed build.

## Known and accepted
A request that may open the sheet still goes back to the home. Something typed on a pushed page that isn't saved yet, with no sheet open, is lost, just as when someone taps back. Settings pages save as you go (the reason sheet and the passcode holder are sheets or save on leaving), so I know of no page that loses work this way.
