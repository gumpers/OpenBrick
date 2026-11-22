# Screen Time passcode check (on iPhone)

Status: checklist, not yet run. Nothing in OpenBrick may claim what a Screen Time passcode protects
until this has been run on a real iPhone and the results are recorded at the bottom.

## Why

On an iPhone that isn't supervised, Settings can drop every OpenBrick shield in two ways:

1. Settings → Screen Time → *Apps with Screen Time Access* (on some iOS versions, the app's row
   under Screen Time) → switch OpenBrick off.
2. Settings → Screen Time → *Turn Off App & Website Activity* (older wording: *Turn Off Screen Time*).

The plan is for OpenBrick to generate a Screen Time passcode, show it once, keep it in the Keychain
and reveal it again only after a key scan (the "passcode vault"). That only helps if iOS really asks
for the Screen Time passcode at both of those places. Apple's documentation doesn't say so for the
FamilyControls individual authorization OpenBrick uses, so this check observes it.

## Rules for the run

- Observe the prompt, then cancel. Don't finish removing access or turning Screen Time off.
- One risk to know first: if iOS shows **no prompt at all**, tapping a switch may act at once. If
  that happens, the shields drop. Open OpenBrick, allow Screen Time access again, and apply the
  lock-down again with your key. Write down that it happened; that is the result.
- Use a temporary passcode you choose now (not your phone passcode). Once the vault ships you'll
  change it to the one OpenBrick generates (Settings → Screen Time → *Change Screen Time Passcode*).
- Don't send the passcode to anyone, including the agent. Record only what iOS showed.

## Before you start

- [ ] iOS version (Settings → General → About → iOS Version): ________
- [ ] OpenBrick lock-down is on, and Settings → Screen Time lists OpenBrick with access.
- [ ] Note whether a Screen Time passcode is already set: Settings → Screen Time shows either
      *Lock Screen Time Settings* (none set) or *Change Screen Time Passcode* (one is set).

## A. Set the passcode

1. Settings → Screen Time → *Lock Screen Time Settings* (or *Use Screen Time Passcode*).
2. Enter a 4-digit passcode twice.
3. iOS may ask for an Apple ID for passcode recovery.
   - [ ] Did it ask? yes / no
   - [ ] Could you skip it (a *Cancel* or *Skip* button)? yes / no / didn't try
   - Recommended: enter your Apple ID. That is the "Forgot Passcode?" route later.

## B. Removing OpenBrick's Screen Time access

1. Settings → Screen Time. Find where OpenBrick is listed (record the exact path): ________
2. Tap OpenBrick's switch or *Remove access* once.
3. Record what appears:
   - [ ] Screen Time passcode prompt
   - [ ] Face ID / phone passcode prompt
   - [ ] A plain confirmation (no code)
   - [ ] Nothing; access was removed at once (see the risk above)
   - Exact words on screen: ________
4. Cancel. Confirm OpenBrick still has access and the shields are still on (open a shielded app).

## C. Turning off Screen Time

1. Settings → Screen Time → scroll to the bottom → *Turn Off App & Website Activity*.
2. Tap it once. Record what appears (same options as B3), and the exact words: ________
3. Cancel. Confirm Screen Time is still on and the shields are still on.

## D. Other ways around (optional, observe only)

- [ ] Settings → Screen Time → *Change Screen Time Passcode* → *Turn Off Screen Time Passcode*:
      does it ask for the current Screen Time passcode? yes / no
- [ ] Settings → Screen Time → *Forgot Passcode?* (on the passcode screen): does it offer Apple ID
      recovery? yes / no. Don't complete it.
- [ ] Try to delete OpenBrick from the Home Screen: still blocked? yes / no

## E. Afterwards

- Keep the temporary passcode set if you want the protection now, or turn it off with that code.
  Either is fine for the check.
- Send the agent only the boxes and exact words. Not the passcode.

## F. Passcode vault (same sitting, after A–E)

Needs the build that includes PR #27. Run it after A–E, with the temporary passcode from A still set.
Again, don't send the passcode to anyone.

1. OpenBrick → App lock (Lock-down) → **Screen Time passcode** → **Make a Screen Time passcode**.
   - [ ] A 4-digit code shows, with the steps to set it.
2. Settings → Screen Time → *Change Screen Time Passcode*. Type the temporary code from A, then
   OpenBrick's code twice. If iOS asks for the Apple Account again, enter it.
   - [ ] Settings took OpenBrick's code. yes / no
3. Back in OpenBrick, tap **I've set it in Settings**.
   - [ ] The code is gone, and the row says *Kept by OpenBrick*.
4. Force-quit OpenBrick and open it again.
   - [ ] The code still isn't shown, and nothing offers to show it without the key.
5. Tap **Show passcode…**, then cancel the key prompt.
   - [ ] The code stays hidden, and OpenBrick says the key wasn't given.
6. Tap **Show passcode…** and scan your key (tag or QR).
   - [ ] The code shows. Check it against Settings: Change Screen Time Passcode → type it → it's
         accepted → then cancel without changing anything. Accepted? yes / no
   - [ ] After about a minute it hides by itself (screen left on OpenBrick). yes / no
7. Reinstall: ask the person installing to install the same build again **over** the current app
   (`xcrun devicectl device install app`). Don't delete OpenBrick. Lock-down blocks that anyway, and
   deleting would remove the Keychain item.
   - [ ] After reinstalling, the row still says *Kept by OpenBrick*, and **Show passcode…** with
         the key shows the same code as before. yes / no
8. Optional: under the code after a key scan, tap **Make a new passcode**, change it in Settings
   (current, then new twice), then tap **Settings has the new one**. Show it again with the key.
   - [ ] It shows the new code, and *Before that* shows the old one.

If any step in F fails, keep the code that Settings has. Show it with the key, or use
*Forgot Passcode?* with the Apple Account. Report the step number and what the screen said.

## Results
## Results

Not yet run.

| Check | iOS | Prompt seen | Exact words | Date |
| --- | --- | --- | --- | --- |
| B. Remove OpenBrick's access | | | | |
| C. Turn off Screen Time | | | | |
| D. Turn off passcode | | | | |
| D. Forgot Passcode offers Apple ID | | | | |
| F. Vault: steps 1–8 (step: pass/fail) | | | | |
