# OpenBrick: interface copy

Status: draft, 12 November 2026. This is every user-facing string in the media filter's home, onboarding and Settings, in the order you'd meet them, then the set-up screens under Settings › Advanced. It's here so the voice can be read end to end. The rules are in `docs/BRAND.md`, "Voice".

Where the strings live:

- Home states, the counts line, row values and the media filter's own test: `Sources/StillCore/MediaProtectionStatus.swift`. They're tested in `Tests/StillCoreTests/MediaProtectionStatusTests.swift`, so changing a sentence there means changing its test.
- The rest of the media filter: `Sources/StillApp/MediaHome.swift`, `MediaOnboarding.swift`, `MediaSettings.swift`, and two accessibility strings in `StillDesign.swift`.
- The set-up screens: `Sources/StillApp/Views.swift` and `Onboarding.swift`. The key's messages: `PhysicalKey.swift`. Screen subtitles: `AppModel.swift`.
- `scripts/check-ui-copy.py` checks every string in `Sources/StillApp` for exclamation marks, shouted phrases and the words BRAND.md avoids. It also keeps the labels the docs tell someone to tap.

Times follow the phone's locale. The examples use Australian English (`3:40 pm`). In `[brackets]`: the apps the person chose. That's "X and Instagram", "X" or "Instagram", with the verb to match.

## Home

The home has one sentence in the display face, one quiet line under it, three rows and one button. **Settings** sits at the top right.

### Filtering

> **Filtering X and Instagram.**
> Since 9:00 am, 23 images and 2 videos were hidden. Nothing left this phone.

Button: **Pause with your key**

Variations on the quiet line:

- Counting from midnight: "So far today, 23 images and 2 videos were hidden. Nothing left this phone."
- One item: "Since 9:00 am, 1 image was hidden. Nothing left this phone."
- Nothing yet: "Nothing has been hidden since 9:00 am." or "Nothing has been hidden today."
- No key paired yet: the line ends with "Without a key, the filter can't be paused or turned off." The button becomes **Pair a key**.

### Paused

> **Paused until 3:40 pm.**
> [X and Instagram] load as normal until then. Resuming doesn't need your key.

Button: **Resume now**

A pause that ends tomorrow names the day: "Paused until Wed 8:30 am."
The paused state appears only while the tunnel is running. If it stops or fails during a pause, the off state takes precedence.

Pause sheet, before the key:

> **Pause filtering?**
> You'll need your key. X and Instagram load as normal until the time is up.
>
> 15 minutes · 1 hour · Cancel

### Off

> **Filtering is off. [X and Instagram are] closed until it's back.**

That second sentence appears only while a Screen Time shield is actually applied to those apps (spike S5). Without one, the headline is just **Filtering is off.**, and the quiet line starts with "[X and Instagram] photos and videos load unchecked."

The quiet line says why:

- Turned off in OpenBrick: "Turning it on doesn't need your key."
- Switched off from iOS Settings: "It was switched off outside OpenBrick. Turning it back on doesn't need your key."
- Crashed: "The filter stopped with an error. Try turning it on again."

Button: **Turn filtering on**

If it doesn't start: "The filter didn't start. Check that OpenBrick's VPN is allowed in Settings › VPN, then try again."

Anything that needs the key, tried with no key paired: "That needs your key, and there isn't one yet. Pair one in Settings › Key."

### Needs a step

> **One step left: trust the certificate.**
> Open Settings › General › About › Certificate Trust Settings and turn on Still on-device filter.

Button: **Trust the certificate**

If the filter is already running, the quiet line reads "X and Instagram media won't load until it's trusted."

> **One step left: install the certificate.**
> OpenBrick makes it on this phone. It only works for X and Instagram media.

Button: **Install the certificate**

> **One step left: allow the filter.**
> iOS will call it a VPN. Only X and Instagram media go through it.

Button: **Allow the filter**

> **Filtering isn't set up yet.**
> It takes a few minutes, all on this phone.

Button: **Set up**, or **Continue setup** once a step is done.

### Other states

> **Starting the filter.**
> This takes a few seconds.

(No button.)

> **The model is loading.**
> Filtering isn't ready yet.

> **The model isn't available, so media is held back.**
> [X and Instagram] photos and videos won't load until it's back.

> **The model isn't available, so nothing is being checked.**
> [X and Instagram] media loads unchecked until it's back.

The second one only appears if someone has used the key to let media through when checking fails. With your own checkpoint, the sentence starts "Your checkpoint isn't answering".

> **No apps are being filtered.**
> Choose X or Instagram in Settings.

### Tighten now (F4; `Tighten.swift`)

The home's main action when locked: **tighten now** (**tighten more** while one is running). It opens a sheet (`TightenSheet.swift`) with "free". What should wait: **X and Instagram** (their websites too, and Apple’s adult-site filter) · **browsers** · **all but essentials** (phone stays, Apple’s adult-site filter on) · **calls only** (phone stays, Siri off). Blocking X’s and Instagram’s sites needs Apple’s `.auto` web policy, which brings its adult-site filter with it, so the notes say so. Strict hours use the same rows. How long: **1 h** · **4 h** · **till 6 am**. Then **tighten**, with "openbrick also asks iOS to block new installs until it ends. ending early needs your key." No key. Every set asks iOS to block new installs while it's on (`TightenScope.deniesAppInstallation`, build 4); strict hours too. Worded as asking, not as a promise, until device check covers it (App Store, TestFlight, web clips, updates).

While one is running, the home reads *tightened till 10:41 am.* with *X and Instagram.* under it, and offers the link **end early** (key). The sheet shows "add more" and **tighten more**.

> **end it early?**
> you'll need your key.
>
> end early · keep it on

Messages: "Tightened until 23:00." · "Ended early." · "Make a key first, so you can end it early if you need to." · "The key wasn't given, so it's still on." · "Choose X and Instagram in Lock-down first." · "Allow Screen Time access first, in Lock-down." · "It's on, but iOS wouldn't schedule the end. It ends when you next open OpenBrick after then, or with your key." · when the saved file can't be read: "OpenBrick couldn't read what you tightened, so everything stays shielded. Your key clears it." with the link **Clear with your key**, then "Cleared. Nothing is tightened, and strict hours are off."

### Rows

| Row | Values |
|---|---|
| Certificate | Trusted · Not trusted yet · Not installed |
| Key | Paired · Not paired |
| Model | On device · ready · On device · loading · On device · not available |

With your own checkpoint, the Model row reads "Your checkpoint · ready", and so on. A value that needs you is set in the status colour. Otherwise it's quiet grey.

## Onboarding

Six steps. Each shows "1 of 6" in figures above the headline (VoiceOver reads "Step 1 of 6"). Each has one button and at most one plain link.

### 1. OpenBrick

> **OpenBrick**
>
> OpenBrick hides explicit photos and videos in X and Instagram. It works on this phone. Nothing you see is sent anywhere.
>
> It can't see inside other apps, and it never sees what you write.
>
> *Setup takes a few minutes. You'll need an NFC tag, or a printer for a QR code.*

Button: **Set it up**

### 2. Your key

> **Your key**
>
> Pausing or turning off the filter needs a key: an NFC tag or a printed QR code. Face ID and your passcode can't stand in for it.
>
> Keep it somewhere that takes a bit of effort to reach. A drawer in another room works. So does a friend.
>
> Key · Not paired
>
> *If you skip this, nothing can be paused or turned off until you pair a key.*

Button: **Make a key** · link: **Skip for now**

While a new key is waiting to be copied:

> Copy this key in one or both ways, then check it with the copy, not this screen.
>
> [QR on a white plate]
>
> Write it to an NFC tag · Print the QR code
>
> *Your old key keeps working until the new one is checked. The code isn't shown as text anywhere.*

Button: **Check the key** · link: **Cancel**

Checking opens the key prompt titled **Check your new key**. While the new key waits, it shows the coordinator's line ("Print the new key or write it to a tag, then scan it once to check the copy." followed by "Your old keys stop working then." or "Your old key works until then.", `PhysicalKey.swift`); on iPhone its fallback is "Tap Read the NFC tag, then hold your key near the top of your phone, or scan its QR here.", and on the Mac "Scan the printed QR with this Mac’s camera."

From Settings › Key, once paired: button **Done** · link **Make a new key** (asks for the current key first).

### The key prompt

> **tap your key**
>
> tap read NFC tag, then hold your key near the top of your phone, or scan its QR here.
>
> *Face ID can't stand in for it. that's the point.*

Button: **read NFC tag** · links: **scan QR instead**, **cancel** (`MediaUnlockPrompt`, redesign 5/7). Checking a new key: **test your new key** / "tap read NFC tag and hold the tag you wrote near the top of your phone, or scan the QR you printed."

### Your key and the lost key plan (`KeyScreens.swift`)

**your key.** · "only this key loosens protection." (or "two keys. either one works.") Rows: **add a spare** / **spare** (key), **lost key plan** (off · on · "2 d 23 h left" · ready), **delete an app** (key, while locked), **make a new key** (key), **keep only the spare** (key, with two keys). Before a key: **make your key.** · "a sticker or a printout. keep it somewhere far." · **make key**.

Lost key plan: **lost key plan.** (a switch) → **lost your key?** "wait 72 hours, then pair a new one." **start the wait** · **turn the plan off** → "**2 d 23 h** until a new key." **cancel the wait** → **you can pair a new key.** **make the new key** · **cancel and keep my keys**. Always: "protection stays on", "cancel any time", "if the phone restarts during the wait, it may run longer."

On the Mac (the older prompt, unchanged) there is no NFC, so the button is **Scan the QR code** and the link is **Cancel**. The line under the title reads "Scan the printed QR with this Mac's camera."

The NFC sheet, which iOS draws, and the quiet line it leaves behind:

| When | Line |
|---|---|
| Reading starts | Hold your paired NFC tag near the top of your phone. |
| The sheet closes with no key read | The tag wasn't read. Try again. |
| A key is read | *(nothing; the key's own message follows, such as "Key accepted.")* |
| The tag can't be read | Couldn't read that tag. Hold it still and try again. |
| The tag holds something else | That tag doesn't hold a OpenBrick key. |
| Writing starts | Hold the NFC tag near the top of your phone. |
| Written | The key is on the tag. |
| Not written | The tag wasn't written. Try again. |
| The tag can't be reached | Couldn't connect to that tag. Hold it still and try again. |
| The tag is read-only | That tag can't be written. Use a writable NDEF tag. |
| The write fails | Couldn't write to this tag. Try again, or use another tag. |

Button: **Continue** (once a key is paired). Link: **Skip for now**, or **Back** once paired.

### 3. Trust OpenBrick's certificate

> **Trust OpenBrick's certificate**
>
> X and Instagram send photos and videos encrypted. To check one, OpenBrick has to open it, so it makes a certificate on this phone.
>
> It only works for `twimg.com`, `cdninstagram.com` and `fbcdn.net`. It can't open your bank, your email or anything else, and it never leaves this phone.
>
> iOS needs two things from you in Settings:
>
> 1 Install it. Open Settings and tap Profile Downloaded near the top. iOS lists certificates there too.
> 2 Turn on trust. Go to General › About › Certificate Trust Settings and switch on Still on-device filter.
>
> *It's called Still on-device filter. If you remove it later, X and Instagram photos and videos stop loading while the filter is on.*
>
> Certificate: Not installed / Not trusted yet / Trusted

Button: **Get the certificate**, then **Open Settings**, then **Continue**. Link: **Skip for now** until it's trusted, then **Back**.

Until the certificate code exists: "This version of OpenBrick can't make the certificate yet."

### 4. Allow the filter

> **Allow the filter**
>
> iOS will call this a VPN. Only X and Instagram media go through it, and it never leaves your phone.
>
> It doesn't hide where you are or change how other apps connect. Everything else goes straight to the internet, as it does now.
>
> Next, iOS asks to add a VPN configuration. Tap Allow, then enter your passcode.
>
> Filter: Not added yet / Added, not running / Starting / Running / Stopped with an error

Button: **Allow the filter**, then **Continue**. Link: **Skip for now** until it's added, then **Back**. Skipping is safe: the home says what's left and offers **Continue setup**.

Until the tunnel exists: "This version of OpenBrick can't add the filter yet."

### 5. Keep it on

> **Keep it on**
>
> If the filter stops, OpenBrick closes X and Instagram until it's running again. It uses Screen Time for this.
>
> Screen Time also stops apps being deleted from this phone, so OpenBrick can't be removed on a whim.
>
> iOS will ask for Screen Time permission. Then choose X and Instagram, so OpenBrick knows which apps to close.
>
> *Later, under App lock, OpenBrick can make a Screen Time passcode that only your key shows.*
>
> Screen Time: Not allowed yet / Allowed
> Apps to close: None yet / Chosen

Button: **Allow Screen Time**, then **Choose X and Instagram**, then **Continue**. Link: **Skip for now**, or **Back** once both are done.

Under the rows, a third row: **Your reason** (Not written yet / Written), which opens the reason editor. Below it, quietly: "Your reason is optional. OpenBrick shows it when a blocked app or website is opened."

### 6. Check it works

> **Check it works**
>
> OpenBrick sends a test image it should hide, and a clean one it should show, through the real filter.
>
> Filter: Running / Not running
> Certificate: Trusted / Not trusted
> Test image: Hidden / Got through
> Clean image: Shown / Hidden by mistake
> Model: Ready / Not ready
> (Each reads "Not checked" until the check runs.)

The line under the rows:

- Before: "OpenBrick uses its own test images for this, not anything from your feed."
- Passed: "Everything works. You can close OpenBrick now."
- Filter not running: "The filter isn't running. Go back a step and allow it."
- Not trusted: "The certificate isn't trusted yet. Open Settings › General › About › Certificate Trust Settings and turn on Still on-device filter."
- Test image got through: "The test image got through. Run the check again, and if it fails twice, turn the filter off and on."
- Model loading: "The model is still loading. Give it a moment and run the check again."
- Anything else: "Something didn't pass. Run the check again."

Button: **Run the check**, then **Done**, or **Run it again**. Link: **Finish anyway** after a failed check, otherwise **Back**.

Opened on its own from Settings or the home, a step has no "1 of 6", no Back, and ends with **Done** instead of **Continue**.

## Settings

> **Settings**

**Filter**

| Row | Value | Menu |
|---|---|---|
| Filtering (key) | On · Paused until 3:40 pm · Off | Pause for 15 minutes · Pause for 1 hour · Turn off… / Resume now / Turn on |
| X (key) | Selected · Not selected | Stop filtering X / Filter X |
| Instagram (key) | Selected · not verified / Not selected | Stop filtering Instagram / Filter Instagram |
| Strictness (key) | Stricter · Standard · Lighter (or "Custom") | the three levels |

**When OpenBrick can't decide**

| Row | Value | Menu |
|---|---|---|
| If the model can't answer (key) | Hide it · Show it | Hide it · Show it |
| If a file can't be read (key) | Hide it · Show it | Hide it · Show it |

**Setup**: Key (Paired / Not paired) · Certificate (as on the home) · Screen Time (Allowed / Not allowed) · Test the media filter (Passed / Didn't pass / Not run yet). It's the media filter's own test, named so it isn't confused with the **Protection check** screen. A value that still needs you is in `attention`: Not paired, a certificate that isn't trusted, Not allowed, Didn't pass.

**More**: Checked by (On device · ready) · Advanced · Privacy · Version

Footnote: "Anything marked with a key needs your key to change. That's the point of it."

"(key)" stands for the small key glyph next to the value. VoiceOver reads it as "Needs your key", with the hint "Changing this needs your key."

Turning off:

> **Turn the filter off?**
> You'll need your key. X and Instagram won't be filtered until it's back on.
>
> Turn off · Keep it on

The Setup rows also include **Your reason** (Not written yet / Written). It needs no key.

### Your reason

Opened from Keep it on or from Settings, as a sheet.

> **Your reason**
>
> Write a line to yourself, in your own words. When a blocked app or website is opened, OpenBrick shows it to you there.
>
> [field] *For example: I want my evenings back.*
> 280 characters left (or, over the limit: "12 characters over. Shorten it to save.")
>
> *Leave it empty and the shield says "this can wait." instead.*
> *Changing it doesn't need your key. It only changes the words on the shield, not what's blocked.*

Button: **Save**. Link: **Cancel**.

### The shield

Drawn by the ShieldConfiguration extension whenever Screen Time shields a blocked app or website. Strings: `Sources/StillCore/MomentOfChoiceShield.swift`, tested in `MomentOfChoiceShieldTests.swift`.

> **[the reason, exactly as written]** (or, with no reason: **this can wait.**)
> *blocked, as you asked.*
>
> Icon: a small pixel brick wall. Background: wash. One button: **close** (redesign 6/7).

Button: **Close**. There is no second button.

When an app is shielded only because the media filter isn't ready (it's one of the media apps, not one chosen under App lock):

> **This app stays locked until the media filter is ready.**
> *[the reason, if there is one]*
>
> *Check the filter in OpenBrick.*

If the shield can't read the saved choices, it shows the plain reason shield above.

### Advanced

> **Advanced**
>
> Your own checkpoint: Checkpoint · Not set up
>
> *If you run OpenBrick's checkpoint on your own computer, this phone can send media to it instead of checking it here. This version of OpenBrick can't do that yet.*
>
> **Set-up and checks**: Diagnostics · Lock-down (On / Off) · App coverage · Traffic lab
>
> **Rules for sites**: Categories (3 of 3 on) · Exceptions (None, or a count) · Schedule (On / Off) · Private browser
>
> **More**: Overview · Privacy & recovery
>
> *These are from the earlier OpenBrick: the URL filter, the private browser and lock-down. They work separately from the media filter.*

### Privacy

> **Privacy**
>
> OpenBrick checks photos and videos on this phone. They aren't sent anywhere, and OpenBrick doesn't keep them. It remembers its answer for each one by a fingerprint, not the image.
>
> It counts what it hid today and keeps a short log of when protection changed. Both stay on this phone.
>
> The certificate is made on this phone and never leaves it. It only works for X and Instagram media.
>
> Your key is stored in this phone's Keychain. It isn't backed up or synced.
>
> If you set up your own checkpoint, media goes from this phone to your computer and nowhere else.

## Set-up and checks

These are the screens under Settings › Advanced, and the whole app on the Mac. Each section has a label, then one sentence in the statement face saying what that part is doing, then its rows. A small key beside a row means it asks for your key.

Sentences marked *(reported)* come from the code that talks to iOS, and change with what it finds. All of them are in this voice: one sentence, a full stop, no fragments joined by dots.

### Diagnostics

> Each part reports its own state. Nothing here turns on by itself.

**Your key**

> **A key is paired with this device.** / **No key is paired yet.**
> Turning protection off, pausing it, releasing the lock-down and replacing the key all ask for it.

Rows: **Make a key**, or **Replace the key** (key).

While it waits: "Waiting for your key. Tap the NFC tag or scan its QR. Nothing else on this device can stand in for it." Row: **Scan the QR code**.

With a new key on screen:

> [QR on a white plate]
>
> *Print it and keep it away from this device. The key is stored in the Keychain and is never shown as text.*
>
> Print the QR code · Write it to an NFC tag

Rows: **Check the new key** · **Cancel the new key**. After it's checked: **Hide the QR code**. These are rows, not a button, so Diagnostics and first run each keep one primary action.

Note: "The key works on this device only. Lock-down is a separate step on iPhone. Use it if OpenBrick can still be deleted."

**URL filter** (on the Mac: **Mac filter**)

> *(reported)* **Not checked yet.**
>
> Details: *(reported, in the readout face)* "OpenBrick being open isn't proof that anything is filtered. Read the status to see what the system reports."

The status sentence and its tone mark, by what the sentence says (`NativeProtectionPanel.tone` reads the words, and `scripts/check-ui-copy.py` holds every sentence to its tone):

| Tone | Status sentences |
|---|---|
| `quiet`, not known | Not checked yet. · Your rules changed. The filter hasn't been checked since. · The key wasn't given, so the filter was left as it was. |
| `ink`, on but not checked | The URL filter is running. It hasn't been checked. · The Mac filter is on. It hasn't been checked. |
| `on`, a check passed | The URL filter passed its check. It covers apps that use Apple's networking, not every app. · The Mac filter passed its check at 3:40 pm. |
| `quiet`, turned on but not running | The URL filter is turned on but not running. iOS starts it on first use, so run the check. · The filter was already saved, and it's turned on but not running. Run the check first. If it doesn't pass, use Disable OpenBrick, then turn it on again. |
| `off`, turned off, or not OpenBrick's | OpenBrick's URL filter is off. · OpenBrick's Mac filter is off. · OpenBrick's filter is off. |
| `attention`, needs you | The URL filter didn't pass its check. · The Mac filter didn't pass its check. · Couldn't read the filter's status. · Couldn't run the check. · Couldn't turn the filter on. It stopped at saveToPreferences. · Couldn't change OpenBrick's filter. · The filter needs a paired key first. Make a key and check it. · This build can't turn the filter on. Use the signed protection build. · The filter's settings didn't save as asked. Read the status before you rely on it. · The URL filter needs iOS 26 or later. · Waiting for you to approve OpenBrick in System Settings. |

A filter that is turned on but hasn't started is not off. iOS starts it on first use, so that state is expected right after activation, and the sentence claims nothing until a check has passed. The sentence never carries a state as iOS spells it ("invalid", "starting"); the readout does.

The readout under Details stays technical on purpose: it lists what iOS returned, key by key, for a report.

Row: **Copy diagnostics**, then **Copied**. VoiceOver hint: "Copies status and details. The token is never included."

**Before you turn it on** (iPhone). Each row reads **Ready** or, in the attention colour, **Needs you**:

- "Rules match the prepared filter" / "Your rules differ from this build's dataset. Activation will stop at the policy check." with the row **Review rules**
- "Dataset valid until 14 Nov 2026, 9:00 am" / "Dataset expired 14 Nov 2026, 9:00 am. A fresh build is needed."
- "Service URL matches the prepared filter" / "Service URL differs from the prepared filter (https://…)."
- "Service token entered" / "Enter the service token below."

**Service** (iPhone): fields **PIR service URL** and **Service token**.

> *The token is kept in memory only and never saved to disk. Enter it again after you reopen OpenBrick. Disable and Remove clear it.*

**Check**: Read status · Probe URL filter (on the Mac: Probe Mac filter)

Button: **Review activation…**, which asks:

> **Enable OpenBrick's URL filter?**
> Turns on the bundled Apple URL filter with the matching PIR service. iOS may ask for permission. If the service fails at first, requests are allowed so you stay connected. Roll back any time with Disable OpenBrick or Remove OpenBrick configuration. No removal lock is applied.
>
> Enable OpenBrick filtering · Cancel

**Turn off**: Disable OpenBrick (key) · Remove OpenBrick configuration (key, in the off colour). Both stay available while something else is running. Remove asks first:

> **Remove OpenBrick's saved configuration?**
> Deletes only OpenBrick's filter configuration and clears the token. Copy diagnostics first if you need them. Disable OpenBrick keeps the configuration.

Footnote: "Nothing turns on automatically. Activation needs your confirmation and Apple's permission prompt. No VPN, DNS or certificate changes. Disable OpenBrick turns off only OpenBrick's filter; Remove deletes only its configuration."

**DNS check**

> *(reported)* **The DNS check hasn't run yet.**
> It runs shortly after OpenBrick opens, then every 5 minutes while OpenBrick is open.

| Tone | Sentence |
|---|---|
| `ink` | DNS reaches the filter. Its lookup took 23 ms. |
| `attention` | DNS isn't going through the filter. Tailscale DNS may be off. |
| `attention` | OpenBrick can't reach the filter's DNS, so it's unverified. |
| `quiet` | The DNS check hasn't run yet. · The system resolver list is empty, so DNS is unverified. · OpenBrick couldn't read the system resolvers, so DNS is unverified. |

The line under it says what was seen and when: "The first system resolver is 192.168.1.1, not the tailnet resolver. Turn Tailscale on and check its DNS setting. Public lookup 18 ms. Checked 3:40 pm."

Rows: Resolvers · Tailnet lookup · Public lookup · Last sample · Last drop. Row: **Check now**, or **Checking…**

> *Every 5 minutes while OpenBrick is open, it reads the system resolver list and times 2 lookups. That shows which resolver answered. It doesn't prove a filter checked your traffic, so this stays unverified until an operator sets up a canary the filter owns. Nothing is changed, and no other names are logged.*

**Local proxy**

> *(reported)* **The local proxy isn't running.** · Starting the local proxy… · Listening on 127.0.0.1:18765. · The local proxy is stopped. Your device's connection is unchanged. · The local proxy couldn't start. No settings were changed. · The local proxy failed. Your device's connection is unchanged.
> Only an app you point at 127.0.0.1:18765 goes through it. It never changes Wi-Fi, DNS or system proxy settings.

Rows: **Start local proxy** / **Stop local proxy** · Device VPN: Not installed

**Category list**

> *(reported)* **The built-in list is verified and works offline.** · Checking the source over HTTPS… · The list is up to date. The latest revision is verified. · A new list is installed. Your rules are unchanged. · The update failed. The last good list stays. · No trusted list is loaded, so your rules can't be matched.

Tone: a loaded, verified list is `ink` (true of the list, and not proof that anything was filtered). While it checks, `quiet`. After a failed update, `attention`. With no list, `off`.

Rows: Entries · Source · Revision · Licence · Check daily while OpenBrick is open (the word On or Off beside a square switch; the system switch to VoiceOver) · **Check for updates now**, or **Checking…**

> *Updates fetch public lists from GitHub over HTTPS, from one fixed repository. They aren't signed by OpenBrick. If an update fails or looks wrong, the last good list stays.*

### The key's messages

These replace the quiet line in the key prompt and under **Your key**.

| When | Message |
|---|---|
| A protected action starts | Read your key here, with its NFC tag or its QR. |
| A key link opened from another app (never counts) | A link opened outside OpenBrick doesn’t count. Read your key here. |
| A key link opened from another app while nothing is waiting for a key | A link opened outside OpenBrick doesn’t count, and nothing is waiting for a key. |
| The key is read | Key accepted. |
| Cancelled | Cancelled. |
| A new key is made | Print the new key or write it to a tag, then scan it once to check the copy. Your old key works until then. |
| The new key is checked | Your new key is paired. |
| Pairing is cancelled | Cancelled. Your previous key still works. |
| Not a OpenBrick code | That isn't a OpenBrick key. |
| A different key during the check | That isn't the new key. |
| Wrong key, or nothing asked for one | That key isn't paired with OpenBrick, or nothing is waiting for it. |
| Already waiting | OpenBrick is already waiting for your key. / OpenBrick is already waiting to check the new key. |
| A new key is half made | Finish or cancel pairing first. |
| No key to ask for | No paired key was found. Check Keychain access, or make a key first. |
| Keychain errors | The Keychain isn't available, so OpenBrick can't make or replace a key. / OpenBrick couldn't save the new key in the Keychain. Your old key still works. |

On the Mac the prompt reads "Scan the printed QR with this Mac's camera." and "Touch ID and your password can't stand in for it. That's the point."

### Lock-down

> **Lock-down is off.**
> While it's on, the apps you choose are shielded and can't be deleted.

> **Lock-down is on.**
> The apps you chose are shielded and can't be deleted.

After applying, the status line adds, when X or Instagram is chosen and the media gate is on: "While X and Instagram are locked, their websites are blocked too, and Apple’s adult-site filter comes on with them."

**Screen Time access**: *(reported)* one of "OpenBrick hasn't asked for Screen Time access yet." · "Screen Time access is allowed." · "Screen Time access isn't allowed." · "Screen Time access wasn't allowed." · "OpenBrick can't tell if Screen Time access is allowed." · on the Mac, "Lock-down needs an iPhone." Tone: isn't allowed and wasn't allowed are `attention`; allowed is `ink`; the rest are `quiet`. Each has a line under it saying what to do, such as "Allow Screen Time access so OpenBrick can shield the apps you choose and stop them being deleted." Row: **Allow Screen Time access**. On the Mac: "Lock-down runs on iPhone. This Mac build shows the plan but can't shield apps or block deletion."

**Apps**: Chosen · *(reported)* "None yet", or a count such as "3 apps · 1 category". Row: **Choose apps and categories**.

> *Pick single apps, such as X, Instagram or YouTube, or whole categories.* / *Adding apps is free while locked. Removing one needs your key.*

**New apps** (build 4). In settings › advanced, next to **delete an app**: the switch **block new apps**, off by default, with the key glyph while locked and on; while locked and on, **install an app** (key, "till 14:32" while open). Results there: "openbrick now asks iOS to block new installs while locked. your key lifts that for 2 minutes. iOS may also hide the App Store and hold back updates, openbrick's included." · when lockdown.json can't be read: "openbrick couldn't read the lock-down, so nothing changed. it stays on." (unlocked: "openbrick couldn't read its saved settings, so nothing changed.") · "letting new apps in needs your key: turn protection off first." · "openbrick's install block is lifted till 14:32. a tighten or strict hours still blocks installs." The older lock-down screen (Debug only since #151) has the same as a section: the switch **Block new apps while locked**, off by default. Off: *Off by default. When it’s on, OpenBrick asks iOS to block new installs while locked, so a new browser, VPN or app is harder to add to get round it. Your key lifts that for 2 minutes.* On: *OpenBrick asks iOS to block new installs while locked. Your key lifts that for 2 minutes. Letting them in again needs a release with your key.* While locked with it on: **Install an app…** (key), then *OpenBrick’s install block is lifted until 14:32. A tighten or strict hours still blocks installs.* Messages: "OpenBrick now asks iOS to block new installs. Your key lifts that for 2 minutes. Letting them in again needs your key." · "Letting new apps in needs your key: release the lock-down first." · "The key wasn't given, so installs are still blocked." · "iOS wouldn't schedule the end of the 2 minutes, so installs are still blocked. Try again." · "OpenBrick has lifted its install block until 14:32. A tighten or strict hours still blocks installs." · "OpenBrick couldn't read the lock-down, so nothing changed. It stays on." A tighten or strict hours keeps installs blocked during the window.

While locked, tightening is free and loosening needs the key (#136). The pickers stay open: a choice that only adds is saved and locked at once ("Added. It's locked now."), and one that drops anything is put back with "Adding apps is free while locked. Removing one needs your key, so nothing changed." (media apps: "Adding media apps is free while locked. …"). The website filter and the media lock can be switched on while locked ("Switching it on is free while locked. Switching it off later needs your key." / "Adult websites are blocked now. Switching this off needs your key."); while they're on, the switch is off-limits with "Release the lock-down with your key to switch this off." In settings › protection, **what's locked** opens while locked, a refused removal reads "removing an app needs your key, so nothing changed. adding one is free.", and **adult websites** carries the key glyph only while it's on ("switching it off needs your key."). The footer while locked reads "adding is free. removing needs your key."

Button: **Apply lock-down**

> *Applying needs a paired key and Screen Time access. Releasing asks for the key.*

Once it's on, **Release**: **Release lock-down…** (key, in the off colour)

> *Releasing asks for your key.*

While the lock-down, a tighten or strict hours is on, **Deleting an app**: **Delete an app…** (key). iOS blocks deleting every app or none, so this is how X or Instagram gets deleted under a lock.

> *Your key lets you delete apps for 2 minutes, OpenBrick included. Deleting OpenBrick would end its locks.*

After the key: *Any app can be deleted until 14:32. Then deleting is blocked again.* If the key isn't given: "The key wasn't given, so apps still can't be deleted." If iOS won't schedule the end: "iOS wouldn't schedule the end of the 2 minutes, so apps still can't be deleted. Try again."

On the v1 lock home (locked only), a link under the main button: **Delete an app with your key**. After the key: "Any app can be deleted until 14:32, OpenBrick included. Then deleting is blocked again." Otherwise it shows why, as on the Lock-down screen.

> **Release the lock-down?**
> OpenBrick will stop shielding your chosen apps, stop blocking adult websites and allow apps to be deleted.
>
> Release lock-down · Keep it on

**Screen Time passcode** (the passcode vault; `PasscodeVault.swift`)

> A Screen Time passcode stops Screen Time settings being changed without it. OpenBrick can make one, show it to you once, then keep it so that only your key shows it again.

- None yet: row **Make a Screen Time passcode**.
- Just made: *Your passcode* readout, then: *In Settings, go to Screen Time, then Lock Screen Time Settings, and type this passcode twice. If Settings already has a passcode, use Change Screen Time Passcode instead. When asked, enter your Apple Account: it's how you get back in if the key is lost. This hides in 10 minutes, and OpenBrick won't show it again without your key.* Row: **I've set it in Settings**.
- Kept: Passcode · "Kept by OpenBrick". Row: **Show passcode…** (key).
- Shown after the key: the passcode (and *Before that*, if it was changed), *This hides in a minute.* Rows: **Make a new passcode**, **Hide**.
- Changing: *Current* and *New*, then: *In Settings, go to Screen Time, then Change Screen Time Passcode. Type the current passcode, then the new one twice. Then tell OpenBrick which one Settings has.* Rows: **Settings has the new one**, **Settings still has the current one**, **Hide**.
- Keychain unreadable: *The Keychain can't be read right now, so OpenBrick can't make or show a passcode.*
- Always: *If your key is lost: in Settings, go to Screen Time, then Change Screen Time Passcode, then Forgot Passcode?, and sign in with the Apple Account you gave when you set the passcode. It takes a few deliberate minutes, on purpose.*

What this copy doesn't say yet: whether removing OpenBrick's Screen Time access, or turning Screen Time off, asks for the passcode. That waits for the on-phone results in docs/SCREEN-TIME-PASSCODE-CHECK.md; `scripts/check-ui-copy.py` fails if the app claims it first.

**Someone to hold the passcode**

> Instead of your key, someone you trust can choose the Screen Time passcode and keep it. If they do, note who.
>
> Passcode holder: "Who holds your Screen Time passcode?"
>
> *Stopping VPN and DNS from being switched off needs a supervised device (Apple Configurator). OpenBrick doesn't do that yet.*

**Strict hours** (F4; `StrictHoursScreen.swift`, the page and the older lock-down section share the editor)

**strict hours.** Rows: **from**, **to** (time pickers), then "every day." ("on now. every day." while the window is on). What waits: the same four choices as tighten now. **calls only, 10 pm – 6 am** opens a sheet; **use calls only** fills in the times and the set. **turn on strict hours** / **save** (key shown when the change loosens), **remove strict hours** (key). Under "more": **other browsers**, **apps left open**.

> *adding hours, or making them longer or stricter, is free. moving, shortening, weakening or removing them needs your key.*
> *while strict hours are set, apps can't be deleted and the time stays set automatically, all day. during them, openbrick also asks iOS to block new installs.*

The older notes below still apply to the defaults under "more":

> *Browsers blocks every website in Safari and in apps, and shields the other browsers you choose. All apps and Calls only leave open only the apps you choose here, none by default. Include OpenBrick, so you can open it to end early. These choices apply the next time you tighten or save strict hours. Leaving an app open in strict hours asks for your key.*
>
> *Every day in this window, the set you choose is shielded. Adding strict hours, making them longer or choosing a stronger set is free. Removing, shortening or weakening them asks for your key. While strict hours are set, apps can't be deleted and the time stays set automatically, all day.*
>
> *iOS always keeps Phone and emergency calls working, and may keep Settings and a few other Apple apps open. Notifications and Lock Screen widgets can still show what's in them, and Spotlight can still show web results. Calls only also turns off Siri.*

The first time All apps or Calls only is chosen (here or in Tighten now) with nothing left open:

> **Leave OpenBrick open?**
> All apps and Calls only shield every app, and that can include OpenBrick. Choose OpenBrick in the next list, so you can still open it and end early with your key. OpenBrick can't see which app you pick, so pick only OpenBrick. Either way, it ends on time by itself.
>
> Choose OpenBrick · Continue without it · Cancel

> **Remove strict hours?**
> You'll need your key.
>
> Remove strict hours · Keep them

Messages: "Strict hours saved: 22:00 to 06:00, Calls only." · "Strict hours removed." · "iOS wouldn't schedule strict hours, so nothing changed. Try again." · "Make the window at least 15 minutes long." · "Make a key first. You'll need it to change or remove strict hours." · "The key wasn't given, so strict hours haven't changed." · "Strict hours changed meanwhile. Try again." · "Strict hours are saved, but iOS wouldn't schedule them. They apply when you open OpenBrick." · on the Mac, "Strict hours run on iPhone."

**When the shield dropped**: "Nothing yet. When OpenBrick has to put the shield back, it records a line here." Row: **Reload this list**.

### Overview

> **Your rules are loaded. The URL filter hasn't been checked.**
> Your rules are the categories, exceptions and schedule, matched on this device. The URL filter is separate. Loaded rules don't mean it's on.

The second sentence follows the URL filter's status, and the tone mark with it: **…passed its last check.** (`on`) · **…is on but hasn't been checked.** (`ink`) · **…is turned on but not running.** (`quiet`) · **…is off.** (`off`) · **…needs you.** (`attention`) · **…hasn't been checked.** (`quiet`). On the Mac it says "Mac filter", as Diagnostics and the status do.

With no category list the two are said apart, each under its own tone mark:

> **Your rules aren't loaded.** (`off`)
> The category list didn't load, so OpenBrick can't match sites against your rules on this device. Diagnostics shows the list's state. The URL filter is separate, and reports for itself.
>
> The URL filter passed its last check. (the filter's own tone)

**Protection**: URL filter, or Mac filter on the Mac *(reported)* · Lock-down (On / Off)
**Rules**: Categories (3 of 3 on) · Exceptions (None, or a count) · Schedule (On / Off) · Category list (1,204,311 entries)
**Check**: Test your rules · See what OpenBrick covers

> *OpenBrick keeps no browsing history.*

### Privacy & recovery

> **Local rules are running.** (`ink`) / **Local rules are paused.** (`attention`)
> A pause lasts 5 minutes and allows everything, including sites you've blocked yourself. It ends on its own.

With no category list the screen looks for that first, and says it in the overview's words:

> **Your rules aren't loaded.** (`off`)
> The category list didn't load, so OpenBrick can't match sites against your rules on this device. Diagnostics shows the list's state.
>
> A pause is set as well. (`attention`, only when one is)

The pause line and the button stay as they are.

Button: **Pause for 5 minutes** (key) / **Resume local rules**

> *Pausing asks for your key. Resuming doesn't.*

While paused, every screen carries: "Local rules are paused until 3:40 pm. Everything is allowed until the pause ends. You can resume in Privacy & recovery."

**Other ways to stop**: Stop local proxy · Turn off the URL filter (In Diagnostics)

> *The URL filter (on the Mac: Mac filter) is separate. If you turned it on, turn it off with Disable OpenBrick in Diagnostics, or in Settings. If you pointed an app at the local proxy, put that app's own settings back before you quit OpenBrick.*

**What stays on this device**

- No browsing history. OpenBrick keeps your preferences, any exceptions you add and the public category lists. It keeps no request logs, screenshots or analytics, and uses no cloud classifier.
- On-device AI, only if you turn it on. Apple's on-device model gets the spelling of 1 host in a fresh session. It never gets page text, pictures, cookies or your history.
- List updates are the only downloads. GitHub sees your IP address and the list requests, not the sites you visit. You can turn updates off in Diagnostics.

### Traffic lab

> These are reserved .test names, so nothing is visited. The same engine that filters real traffic decides each one against your current rules.

**Results**: "No results yet." Row: **Run the checks**. *Network relay tests run separately, from the command line.*

**On-device model**: Last answer · row **Ask about new.fixture.test**

> *An uncertain or refused answer stays unknown. The model's advice never changes what's filtered.*

### First run for the URL filter

The Mac protection build opens this once. The media filter has its own six steps, above.

> Step 1 of 3
> **OpenBrick filters the sites you choose.**
> The rules are matched on this device. The URL filter (on the Mac: Mac filter) reaches further than OpenBrick's own browser, but only as far as Apple's APIs allow.
>
> *Next you'll make a key, then turn the filter on. Apple will ask you to approve it.*

> Step 2 of 3
> **Make your key**
> The key is a printed QR code or an NFC tag. Turning protection off asks for it, so keep it somewhere you'd have to go and fetch.
>
> *Check the copy works before you go on.*

Then the **Your key** section. **Continue** stays off until a key is paired: "Make a key and check it before you go on."

> Step 3 of 3
> **Turn the filter on**
> Read the status, then choose Review activation. Apple will ask for permission to add OpenBrick's filter.

Then the **URL filter** section, whose **Review activation…** is this step's button. Links: **Finish** · **Back**.

### Screen subtitles

Overview: "Where your rules and filters stand." · Private browser: "Blocked sites are stopped before they load." · Categories: "What to filter." · Exceptions: "Sites you always allow or always block." · Schedule: "Extra filtering at set hours." · App coverage: "What OpenBrick covers, and what it can't." · Diagnostics: "Your key, the filters and their checks." · Traffic lab: "Test your rules against made-up sites." · Lock-down: "Shield apps and stop them being deleted." · Privacy & recovery: "How to pause, and what stays on this device."

### Protection check

> **Redesign 6/7 (open sky).** The screen now reads "**4 of 7**" in large figures, then "gaps closed.". Open gaps come first, each with one short fix: **fix** (opens protection, or the media or website settings), **make one** (the passcode vault), **pair** and **add** (your key). The closed gaps fold under "**N more closed**", and the link is **check again**. Every sentence below moved to the lowercase voice. "The lock-down" reads "protection", and "Open Lock-down to check it." reads "check protection.". The "Can’t check." prefix is gone from the details, because the state already says it. The state labels are closed · closed for now · open · can’t check. The table below keeps the older wording for history; the live strings are `Sources/StillCore/ProtectionCheck.swift`, tested in `Tests/StillCoreTests/ProtectionCheckTests.swift`.

Reached from the home (**Protection check**, a link under the main button). A full media setup ends on the same list under the check step, without fix rows, so nothing leads out of setup; the Mac's first run for its filter ends on it too, where the only item is the key. The count and every sentence come from `Sources/StillCore/ProtectionCheck.swift` and are tested in `Tests/StillCoreTests/ProtectionCheckTests.swift`.

> **Protection check**
> Every way round OpenBrick that this phone lets it see, and whether each one is closed. Anything it can't read counts as open.

The count: "7 of 8 gaps closed" ("1 of 1 gap closed" for one). No score, percentage or streak, and nothing changes when every gap is closed.

Each item is its title, then its state and a sentence. The state is **Closed** (`on`), **Closed for now** (`attention`), **Can't check** (`attention`, counted as open) or **Open** (`off`). Open items come first, then Can't check, then Closed for now, then Closed.

| Item | Closed | Not closed | Fix |
|---|---|---|---|
| Website filter | "Apple's adult website filter is on in Safari and in-app browsers." | "The lock-down is off. This comes on with it." · "The lock-down is on without Apple's adult website filter. To add it, release the lock-down with your key, turn the filter on and apply it again." · "The lock-down is on, but Screen Time doesn't have this set. Open Lock-down to check it." | **Open Lock-down** |
| App deletion blocked | "Apps can't be deleted while the lock-down is on, OpenBrick included. Your key lets you delete one." | As for Website filter. While the key-opened window is open: "Apps can be deleted for up to 2 minutes, because you used your key. Then deleting is blocked again." (open, nothing to fix) | **Open Lock-down** |
| Screen Time passcode kept | "OpenBrick keeps your Screen Time passcode, and only your key shows it. It can't check that Settings has the same one." | "OpenBrick doesn't keep a Screen Time passcode. Make one, then type it into Settings." · "Type the new passcode into Settings, then choose I've set it in Settings." | **Open Screen Time passcode** |
| Automatic date and time | "The date and time stay automatic, so a check's time can't be moved." | As for Website filter | **Open Lock-down** |
| *(#136, live)* re-apply | | "protection is on, but Screen Time doesn’t have this set. re-applying it is free." · "they should be locked, but Screen Time isn’t shielding them right now. re-applying it is free." · "protection is on without Apple’s adult website filter. adding it is free: switch it on in protection." · "the media app lock is off. turning it on is free." · "they aren’t chosen for the media app lock. adding them is free." | **re-apply** puts the saved lock-down back in place, with no key and no settings; then "protection is re-applied." |
| X and Instagram covered or locked | "Covered. Your media filter passed a check in the last 2 minutes." · "Locked until your media filter passes a check." (only while Screen Time's shield really holds them) | "They should be locked, but Screen Time isn't shielding them right now. Open Lock-down to check it." · "The lock-down is off, so they aren't locked." · "The media app lock is off." · "They aren't chosen for the media app lock." | **Open Lock-down** |
| Key paired | "Your key is paired." | "No key is paired. Turning protection off needs one, so pair it first." | **Pair a key** |
| Spare key paired (once F2 lands) | "A spare key is paired." | "No spare key is paired. Keep one somewhere else in case the first is lost." | **Pair a spare key** (no route until F2 adds one: the key step replaces the one key) |
| Website list in date | "The website list in this version is in date." | The website list's own sentences. Closed for now within 14 days of its end date. | Steps only: update OpenBrick |
| Desktop checkpoint ready (only while Desktop PC is chosen) | "Your PC's checkpoint answered this phone in the last 2 minutes. That checks the route, not filtering inside the X app." | "Desktop PC is chosen, but the media filter is off." · "The media filter is paused." · "The checkpoint hasn't been checked yet. Open Settings to check it." · "Last check: " then the result's own sentence (for example "Last check: Not routed. X media goes straight to X, not through your PC. Check that Tailscale is on.") · "The last check passed, but it's more than 2 minutes old. Open Settings to check again." | **Open Settings** |
| URL filter turned on | "OpenBrick's URL filter is turned on. Its own check, in Website filtering, shows whether it's running." | "OpenBrick's URL filter is off." | **Open Website filtering** |

Can't check, always starting "Can't check.": "OpenBrick can't tell if Screen Time access is allowed." · "Screen Time's settings can't be read right now." · "The lock-down settings can't be read." · "The Keychain can't be read right now." · "The website list's date can't be read. Update OpenBrick." · "The last check has a time in the future." · "The filter's settings can't be read right now." · "The last check's result can't be read." Screen Time access that isn't allowed is Open: "Screen Time access isn't allowed, so the lock-down can't do this."

The 2 minutes is `MediaAppGate.freshFor`, read from `MediaAppGate.freshForWords`, so the sentences follow it if it changes.

The Desktop checkpoint item reads the last Desktop PC check that Settings ran (it runs when Settings opens and on **Check desktop again**), saved in the App Group as `checkpoint-probe.json`: the result, when the check started and the two versions, never a URL or nonce. Only the newest run is saved; choosing anything but Desktop PC deletes it, and so does a save that fails, so an older pass never stands in for a newer result. It's for this list only. The media app lock doesn't read it and stays locked for the checkpoint, because the check proves the route from OpenBrick, not filtering inside the X app.

The passcode item reads Closed once the vault holds a code. A first code that's never confirmed with **I've set it in Settings** also reads Closed after it hides (10 minutes, or a relaunch), because the vault can't tell the two apart; the Closed sentence says it can't check Settings.

Link: **Check again**. In a screenshot or fixture session the count reads "A preview doesn't read this phone's settings."

## Not rewritten yet

These keep their older voice:

- The lines written into the drop log ("DNS probe: …", "Lock-down applied and monitoring started."). They are stored records, shown as they were written.
- The plain-text answers the local proxy sends to an app it blocks, and the Traffic lab's own result lines.
- The key-by-key readout under Details and the activation report. They list what iOS returned and are meant for a report.
- The longer explanations on Categories, Exceptions, Schedule, App coverage and the private browser. Their headings and banners were shortened; the paragraphs under them were not.
- The two activation dialogs and the release dialog, which are close to the voice but wordier than the rest.

## Where this departs from BRAND.md

- The Model row says "On device · ready" rather than "warm". "Warm" is our word for it, not the reader's.
- The Key row says "Paired" without "· NFC tag", because OpenBrick doesn't record which kind of key was made. It could store that at pairing.
- Times use the locale's own format. On a US phone that's "3:40 PM".
- The protection check colours every Closed item `on`, including ones nobody has seen working (a paired key, a URL filter that's turned on but unchecked). BRAND.md keeps `on` for a filter seen working; the roadmap asks for `on`, `attention` and `off` here, and the state word (Closed, Closed for now, Can't check, Open) always carries the meaning, not the colour.

## Voice check

Every string above was checked against BRAND.md: no exclamation marks, no "seamless", "empower", "journey" or "AI-powered", no second-person guilt, figures for numbers, sentence case. Contractions throughout. Requests give the reason first ("You'll need your key. …"). Errors say what to do next.

### Look back (F5)

Settings › **look back**: "the last 7 days." / "counted on this phone." Rows, each a plain figure: **shields shown** · **key used** · **tightened** · **strict hours applied** · **gaps found** · **media apps locked again** · **Screen Time off while locked** (build 5, the tamper record: "1 · 2 h 30 min off in all"). Notes: "gaps are the protection check's open items, timed from the check that found one to the check that found it closed." · "Screen Time off while locked is timed from when openbrick first saw it off to when it saw it back. openbrick's shields need Screen Time access." · "“not counted yet” means this version doesn't keep that figure." · **stays on this phone**. No streaks, scores or comparisons (`LookBackTests.testCopyHasNoStreaksScoresOrComparisons`).

### The wait before loosening (build 6)

Turning protection off and ending a tighten early need the key, then a 10-minute wait (`LoosenCooldown`, `LoosenCooldownView.swift`). The confirm dialogs say "you'll need your key, then a 10-minute wait before it turns off." / "… before it ends." The first press, after the key: "Your key worked. The lock-down stays on for a 10-minute wait. Come back from 2:14 am and turn it off again to finish, with no key, before 2:29 am. Cancel any time." (tighten: "Your key worked. It stays on for a 10-minute wait. Come back from 2:14 am and end it again to finish, with no key, before 2:29 am."). Pressing again too soon: "Still waiting. You can finish turning it off from 2:14 am, with no key." / "Still waiting. You can finish ending it from 2:14 am, with no key." If it can't be saved: "OpenBrick couldn't start the wait, so the lock-down is still on. Try again." / "… so it's still on. Try again." Under the control while a wait runs: "you can finish turning protection off from 2:14 am. no key then." / "you can finish ending it early from 2:14 am. no key then.", then "… now, no key, until 2:29 am.", with **cancel** (hint: "keeps protection on. turning it off later needs your key again." / "keeps it on. ending it early later needs your key again."). The note shows under settings' turn off, on the home (Crossed too) and under the tighten controls. Times read as elsewhere in the app (`HomeCopy.time`). Tightening more cancels a wait to end early, and applying a new lock-down drops an old wait to turn it off. Clearing an unreadable tighten file: "you'll need your key. it clears at once." The older lock-down page (Debug only): "Your key starts a 10-minute wait. Then OpenBrick will stop shielding …". Not finished in 15 minutes: it lapses and the key is needed again. Once the wait is over, the confirm dialogs read **turn off now** and "your wait is over. no key needed now." Adding protection while a wait to turn it off runs (apps, media apps, adult websites, the media lock) starts that wait again. Crossed's about: "The lock turns off when you tap your key and come back after a 10-minute wait." The tighten sheet's footer: "openbrick also asks iOS to block new installs until it ends. ending early needs your key, then a 10-minute wait." Clearing an unreadable tighten file is still immediate with the key (a way out of a stuck state).

### Night tag (build 8)

On the strict hours screen, under the editor: **night tag**. "keep any NFC sticker by your bed. from 18:00, tapping it should start [tonight's set] until 06:00. free, no key. ending early still needs your key." Then, quieter: "to set it up, in Shortcuts: automation, new, NFC, scan the sticker, run immediately. then add openbrick's start tonight's set. the phone may need to be unlocked. not tried on a phone yet." The Shortcuts action is the App Intent **start tonight's set** ("Starts tonight's set in OpenBrick until morning. Free, no key. It never turns anything off."). Tonight's set is the strict-hours set, or all but essentials when none is saved. It starts through the same Tighten now path; the result is shown as an alert when no other sheet covers it (untested with a sheet up): for example "Tightened until 06:00." or "Make a key first, so you can end it early if you need to.". Outside 18:00 to 06:00: "Not started. The night tag works from 18:00 to 06:00." If tonight's set is all but essentials or calls only and nothing has been left open yet: "Not started. Open Tighten now once and choose All apps, so you can leave OpenBrick open. Then the night tag can start it." Not in Crossed. No URL: the app's one link handler stays the key's.

### Smart streaks (round 2, W6)

Opt-in, on the streak screens only ([design/SMART-STREAKS.md](design/SMART-STREAKS.md)). The strings live in `StreakCopy` (`Sources/StillCore/Streaks.swift`). The big figure is **day 12**. Under it: "best 61 · 214 clean" and "38 of 42 verified". After a relapse the big figure is the total, "214 clean days", with "day 0 · a new course" under it, so the screen never reads as zero. The relapse sheet says "thanks for being honest." then "what happened?". An unanswered question with no spare brick: "missed a day. the wall's still here." A spare used: "a spare brick covered tuesday." The tamper question: "Screen Time was off for 2 h. still clean?" (or "openbrick was reinstalled. still clean?" / "the key opened things up. still clean?"). Custom habits get "openbrick can't see this one. it's on your word." at setup. "verified · protection was up all day" explains the tick. Milestones: "30 days." Never "slipped", "failed", "lost" or "!". The protection check and look-back stay streak-free.
