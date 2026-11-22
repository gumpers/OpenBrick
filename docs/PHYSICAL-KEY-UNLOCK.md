# Physical key unlock

The OpenBrick iPhone app and the Mac protection app each pair a local physical key. Pair each device separately; their keys are not shared. Pairing creates a new random token, stores it in that device's Keychain, and renders a `still://unlock/<token>` URL as an offline QR. On iPhone, that device's URL can be written as an NDEF URI record to a writable NTAG213/215/216 (or another writable NDEF tag).

The key is only accepted for an action that is already waiting for it, and only when OpenBrick read it itself: with its own NFC reader session or its own camera scanner, from the key prompt or the key card (`PhysicalKeyRead`). A `still://unlock/...` link opened from another app never counts, so a copy of the tag's link kept in Notes, or the system Camera app, approves nothing (iOS's background tag reading never opens a custom-scheme link at all) and leaves the action waiting (seen in the simulator only with nothing waiting, where the prompt shows the idle refusal; the waiting case is covered by StillCore tests and the copy check, not yet seen on a device). A copy written to another tag, or shown as a QR, is still read as the key; only a copy-proof tag would stop that. A successful read consumes that one pending action and expires with the in-memory request. Wrong, malformed, unpaired, or unsolicited URLs are rejected. Rotation first requires the current key; there is no in-app reset button. The token is never rendered as text after pairing.

Disable/remove of the native filter, a recovery pause, Screen Time lock-down release, key rotation, adding a spare key, removing a key and opening the window for deleting apps all use this gate. Starting protection and ending a recovery pause remain ordinary controls. The Screen Time lock-down is still a separate Apple step: apply it in the lock-down screen if Crossed should also block selected app deletion. The physical key does not make an unapplied Screen Time lock-down active.

## Spare key

Each device can pair up to 2 keys: a primary and a spare. Each is its own random token in the Keychain (`physical-unlock-token` and `physical-unlock-token.spare`, this device only), and either one satisfies a waiting action. An install from before the spare existed keeps its single key in the primary slot, so it works unchanged.

- **Adding a spare** needs a key read (`addSpareKey`) whenever a key is already paired. The spare is checked against its printed or written copy before it is saved, like any new key.
- **Removing a key** needs a key read (`removeKey`), and the last key can't be removed. Removing the primary promotes the spare, so a lost primary can be revoked with the spare.
- **Replacing the key** is still key-gated (`rotateKey`). It replaces the primary and keeps the spare.
- **Starting over** when nothing is protected (`KeyProtectedState`) works as before without a key, and now replaces both keys.

Diagnostics › Your key › Spare key holds these controls. The rules are in `Sources/StillCore/KeyCustody.swift` (`PhysicalKeySet`, `PhysicalKeyRules`).

## Deleting an app

iOS's `application.denyAppRemoval` blocks deleting every app or none; there's no per-app form. So while the lock-down, a tighten or strict hours is on, X and Instagram can't be deleted either, though deleting them is a good outcome. The key (`allowAppDeletion`) opens a **2-minute window** in which any app can be deleted:

- **Opening.** The app registers a one-shot DeviceActivity interval that ends with the window (`still.app-deletion`), plus a backup ending 3 minutes later (`still.app-deletion.backup`). If iOS refuses the first, the window doesn't open. The app then writes `app-deletion-window.json` to the App Group, listing the stores that had the block on, and lifts `denyAppRemoval` in them. The stores are `still.lockdown`, `still.tighten`, `still.strict` and `still.strict.guard`. iOS takes the most restrictive value across stores, so every one has to lift.
- **During the window.** Every writer of `denyAppRemoval` asks `AppDeletionWindow.deniesRemoval` first: the lock-down, the monitor's re-assert, and tighten and strict hours. A re-assert during the window leaves it open.
- **Closing.** Closing puts `true` straight back on the stores the window lifted, without reading any other state, so an unreadable lock-down or tighten file can't leave one lifted. It marks the window closed, then brings the tighten stores in line with their file and re-applies the lock-down if it's on, which also covers a lock-down applied during the window. Using the key again while a window is open keeps the earlier window's stores on the list. The following all close a window that's due:
  - either wake, judged a minute late so an early firing counts;
  - any other monitor callback;
  - a timer in the app at the window's end;
  - the app's 30-second refresh loop.

  A leftover wake from an earlier window closes nothing while a newer one is still well inside its time.
- **Owners clearing a store.** Releasing the lock-down, or clearing tighten with the key, takes that store off the window's list before clearing it, so closing doesn't put a block back on a store whose owner cleared it.
- **The app and the monitor share the file without a lock.** Opening closes any due window first, and closing marks the window closed only if the file still holds the same window. A close that loses that race puts the block back early, which fails closed.
- **Fail closed:** no file, an unreadable file, or a window ending more than 2 minutes from now blocks deletion.
- **What stays open.** The block comes back at the first of those wakes or app runs after the 2 minutes. If iOS delivered no wake and OpenBrick never ran, it would come back at the next monitor callback. The phone session checks that the end wake fires.
- **OpenBrick itself.** OpenBrick can be deleted during the window too. Deleting it ends its locks, which is why the window needs the key. The protection check shows the window as open, says why, and offers nothing to fix. The rules are in `Sources/StillCore/AppDeletionWindow.swift`; the stores in `Sources/StillApp/AppDeletionShield.swift`.

## Delayed recovery

For a lost key, the person can opt in to a slow way back. It's offered on iPhone only, where the lock-down can require automatic date and time; a Mac administrator can set the clock and edit the login keychain, so the Mac app doesn't show it. It's **off by default**. Turning it on needs no key, because it loosens nothing until a full wait has run. Turning it off needs no key either, because that tightens; it also cancels a running wait.

- **Ask for a new key** starts a countdown of `RecoveryPolicy.delay`, 72 hours by default. That constant is the single place the delay is set; the maintainer decides the final value. The wait in force is the longer of the delay stored with the request and the current constant, so not even an app update with a shorter value can shorten a running wait.
- The countdown can be **cancelled at any time without a key**. Asking again while one runs changes nothing. There is no control that shortens it.
- **Protection stays fully on** during the wait and after it.
- When the wait has run, the person may **pair a new key, which replaces every old key**. That is the only thing completion allows. It doesn't approve any key action and doesn't turn anything off. Completion is checked again when the new key's copy is read back, in the same step that saves it. If no new key is paired within `RecoveryPolicy.readyWindow` (24 hours), or the phone restarts after the wait is over, the request lapses and a new one starts the full wait again, so a finished wait isn't a standing way round the key. For a recovery pairing the finished wait is saved as used before any key changes, and the old spare is removed before the new primary is written, so a Keychain failure part way costs a new wait rather than leaving the wait open or an old key working.
- The state, including the start time and the time credited so far, is kept in the Keychain (this device only), so the countdown **survives app kill and reboot**. A running wait also names a random anchor kept in a file excluded from backups. If the two don't match (a restored backup brings the Keychain state back without the file), the wait starts again.
- **Clock tampering.** The wait is credited as a lower bound on real time. Each look at the clock records the calendar time as a high-water mark and a continuous clock that counts sleep and resets at boot (`CLOCK_MONOTONIC`, plus `kern.bootsessionuuid` when it can be read).
  - Within one boot, only the continuous clock is credited, so setting the calendar forward adds nothing.
  - Across a reboot, at most the time since this boot is credited, so setting the calendar forward and rebooting adds nothing either. The cost falls on an honest person: the time between their last look in OpenBrick and the restart doesn't count, and the screen says so.
  - If the calendar is more than 5 minutes behind its high-water mark, completion is refused and the wait starts again.
  - When the boot session can't be read, the continuous clock alone decides whether it's the same boot, which can only under-credit. For closing a finished wait, a calendar that moved more than 5 minutes further than the continuous clock counts as a possible reboot.
- **Residual.** If the boot session can't be read and the person sets the calendar by hand to hide a reboot, a finished wait can stay open past a restart; they still had to wait the full delay once. The state is in the Keychain without its own integrity check, so someone who can write this app's Keychain items (a jailbroken phone, for example) could forge it; the same is true of the key tokens. The lock-down's `requireAutomaticDateAndTime` remains a second line against clock changes on iPhone.
- Every request, cancellation, completion, clock restart and lapse goes into a **count-only, timestamped event list** on the device (at most 500 entries). Diagnostics shows the counts.
- **Local notifications** go out when the wait starts, with 1 day left, and at the end. They use relative triggers and are rescheduled each time OpenBrick looks again.

The state machine is `KeyRecoveryState` in `Sources/StillCore/KeyCustody.swift`. `KeyCustodyTests` includes a property test: random sequences of everything a person can do without a key (arm and cancel the gate, read strangers' tokens and the new key's own QR, every kind of pairing, removal, the recovery controls, waiting, rebooting, and setting the clock back or forward). It checks that none of them approves a key action, credits more time than has really passed, or changes the keys, except a recovery pairing after at least the full delay of real time, or starting over while nothing is protected (checked again when the new key's copy is read).

The unsigned Linux/macOS package build can exercise the URL parser and verifier, but it cannot exercise CoreNFC, Keychain access groups, camera QR scanning, or Apple URL-filter behavior. On a Mac with Xcode, verify Mac QR generation, printing, scanning and gated native-filter controls. Also verify the phone host builds with the NDEF reader entitlement and usage strings, install on an iPhone with NFC enabled, write and read a real tag, scan a printed QR, reject a wrong token. An exact copied QR or URL remains an accepted duplicate by design. Confirm that each gated action stays blocked until the key is read, and run the spare-key and recovery checks. Enabling NFC Tag Reading on the existing App ID may still be required for the signed device build; this repository change does not alter the Apple Developer portal.
