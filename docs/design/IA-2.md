# OpenBrick information architecture, round 2

Status: proposed 19 November 2026. Low-fi mockups: [mockups/ia-2.html](mockups/ia-2.html). Where this differs from the IA section of [DIRECTION.md](DIRECTION.md), this document wins for structure. DIRECTION.md still governs the look, the voice and the names.

## Rules

1. **One settings level.** Home › settings › a page, and nothing deeper. A page may open a sheet, a system picker or a confirmation, but not another page.
   - The one exception is pairing a key (NFC, QR, W1's photo capture): a full-screen flow started from the key page.
   - The protection check's **fix** links stay within this rule. Each one resets the stack to its destination (for example `path = [.settings]`) rather than pushing a third level.
2. **One door per thing, one name per thing.** A home row is a shortcut to the same page settings opens, with the same label.
3. **One primary action per screen.** Loosening controls are never primary. They're quiet links or rows with the key glyph.
   - The one exception is an editor whose only job is that setting: strict hours' **save**. It stays primary and shows the key glyph when the change loosens.
4. **Settings answers "what can I change?", not "what is it?".** Explanations go behind an info button, a sheet or the about page. A row has a label and at most a short value.
5. **Rare things are behind progressive disclosure.** An **advanced** group is closed by default and holds what most people never touch.
6. **Developer screens are Debug only** (`STILL_DEVELOPER_TOOLS`). That now includes the old lock-down page, the old media settings page and the DNS probe lines. Every Release-only feature on those pages gets a new home first (see "Nothing is lost" below).
7. **Word budget.** Settings and everything behind it: from about **1,110** words to **about 455 or fewer** (−59%; 435 before the lock screen page joined). Each budget is in the screen list below.

## The tree

```
home                              status scene · headline · one primary (or tighten now)
├─ [sheet] tighten now            free, no key
├─ [sheet] loosen for a while 🔑   W2 timed loosen · quiet link; when it shows is W2's call
├─ strict hours ›   ┐
├─ your key ›       ├─ the same pages settings opens
├─ protection check ›┘
└─ settings ›
   │ protection
   ├─ what's locked     3 apps, 1 category   → system picker            🔑 while on
   ├─ adult websites    ( switch )                                       🔑 to switch off while on
   ├─ strict hours      10 pm–6 am           › strict hours
   ├─ lock screen                            › lock screen               W3's two switches, beside strict hours
   ├─ ┄ modes           W2 entry point       › modes                     hidden until shipped
   ├─ your key          tag + spare          › your key
   │ you
   ├─ your reason       written              → sheet
   ├─ look back         last 7 days          › look back
   │ more
   ├─ protection check  7 of 9               › protection check
   ├─ about             0.2.0                › about
   ├─ ▸ advanced                              closed by default
   │    ├─ Screen Time passcode  made         › Screen Time passcode
   │    ├─ X and Instagram       in testing   › X and Instagram
   │    └─ delete an app 🔑                    → action, while locked, tightened or strict hours are set
   ├─ turn off protection 🔑                  quiet link, only while locked
   └─ [Debug] developer          advanced and spikes › (old lock-down, old media settings, diagnostics …)
```

Depth goes from 4 levels (with a loop back to settings) to 2. Visible settings rows go from 10 plus the protection page's 4 to 8 rows and one closed group (9 since "lock screen" joined beside strict hours on 20 November 2026). The old lock-down page (518 words) leaves Release.

### Where each feature from other workstreams plugs in

| Feature (worker) | Single entry point | Notes |
|---|---|---|
| Photo key (W1) | **your key** page, as a third key kind next to NFC tag and printed QR, in its "make a key" or "add a spare" choice | No settings row. The settings and home value says the kind ("photo + spare"). The key page owns all key kinds, the spare and the lost key plan. |
| Modes (W2) | settings › protection › **modes** | It sits between "lock screen" and "your key", so lock screen stays next to strict hours. When modes ship, "what's locked" becomes the default mode's row inside the modes page, so there's still one door. Editing a mode opens a sheet, not a page, to keep rule 1. |
| Timed loosen (W2) | home, a quiet **loosen for a while 🔑** link under the primary | It's a sheet built like tighten now: a length, one action and "needs your key". When it shows (locked only, or also during strict hours and a tighten with the lock off) is W2's call. It's never in settings, because it's a moment, not a setting. |
| Bypass-resistance options (W2) | settings › advanced (for example **Screen Time passcode**, a cool-down, block installs while strict) | Free tightenings may go in protection if the maintainer wants them visible. Anything rare goes in advanced. |
| Lock screen widget, Live Activity, notifications (W3) | settings › protection › **lock screen**, beside strict hours (moved from "you" on 20 November 2026, as docs/LOCK-SCREEN.md asks) | One page with W3's two switches (`LockScreenSettingsSection`): strict hours on the lock screen (on unless turned off) and a note at start and end (off unless turned on). A widget preview and "add to lock screen" help can join it later. |
| Brick art (W4) | home scene, onboarding, the key hero, the strict hours header, the about mark and the lock screen preview | Not on settings or list pages. W5 places the component; W4 owns it. |

## Screens

Each screen keeps its key gates and identifiers. Budgets are visible words in Release.

### home (unchanged structure; budget ≤ 30)

- Scene, status chip, headline and at most one lede line.
- One primary: the next setup step, or **tighten now** when protected.
- Up to three rows with the **same labels as settings**: strict hours, your key, protection check. During setup the rows are the checklist (Screen Time, apps, key, reason), as now.
- W2's **loosen for a while 🔑** is a quiet link. When it shows is W2's call.
- Fix: the "openbrick" top bar gets a scroll-edge background so it no longer collides with the status bar.

### settings (budget ≤ 45)

- Navigation title "settings", plus three labelled groups (protection, you, more) and **advanced**, a closed disclosure row.
- **what's locked**: tapping opens the system app picker in place, when Screen Time is allowed and protection is off. While on, the row shows the key glyph and opens nothing. That's today's rule, unchanged: "what's locked can't change while it's on".
- **adult websites**: a switch in place. While on it's disabled with a key glyph, as now. Switching it off is a release, and ScreenTimeLockdown refuses it.
- One contextual footer line under protection, shown only when it applies:
  - "Screen Time isn't allowed." with an **allow** button that asks in place (the same request the home makes), when access isn't allowed;
  - "adding is free. removing needs your key." while on (#136; was "turn off with your key to change.");
  - "make your key first." when there's no key.
- **turn off protection 🔑**: a quiet link at the bottom, only while locked. It keeps today's confirmation ("turn off protection?" · "turn off with your key" · "keep it on" · "you'll need your key."). DIRECTION.md's table suggests "loosen with your key" for this button. The app says "turn off with your key" today, and this IA keeps it, because "loosen" will mean W2's timed loosen.
- Removed: the **protection** page (its rows are now the protection group, and "lock it" stays the home's primary), **lost key plan** (inside your key), **privacy** (inside about), the key page's **delete an app** row (its one door is now advanced), and the separate **strict hours** door inside protection.

### strict hours (W2 owns the file; budget ≤ 45)

- Header scene (night wall). From and to, then **what waits** (four choices), then one primary (**turn on strict hours** or **save**, with the key glyph when it loosens), then **remove strict hours 🔑** as a quiet link.
- **calls only** stays a secondary pill that fills the form.
- The three standing paragraphs move behind an **ⓘ** button in the navigation bar, as one sheet:
  - today's sentence, word for word: "adding hours, or making them longer or stricter, is free. moving, shortening, weakening or removing them needs your key."
  - "while strict hours are set, apps can't be deleted without your key and the time stays automatic."
  - What iOS always allows.
- **other browsers** and **apps left open** stay on the page, in a closed **more** group under the primary. They're pickers that also set tighten now's defaults, so they don't belong in an info sheet.

### your key (W1 hook file; budget ≤ 35)

- Key hero (W4 art) and "your key." with one line.
- Rows:
  - **main key** (kind);
  - **spare** (paired, or **add a spare**);
  - **lost key plan**, which opens a sheet covering all four phases: off, on, waiting (2 d 23 h left, cancel any time) and ready (pair a new key). That replaces the separate lost key page and keeps depth at 2.
- Pairing (NFC, QR, W1's photo capture), including the new key at the end of the lost key plan, takes over full screen from the key page, never from inside a sheet.
- Key-gated actions move into one **manage keys 🔑** sheet: make a new key, remove the spare, and use the spare as the main key, renamed from "keep only the spare". Each action keeps its confirmation.

### tighten now (sheet; unchanged; budget ≤ 30)

This is already the model screen: what waits, how long, **tighten**, "ending early needs your key."

### your reason (sheet; budget ≤ 20)

- "your reason." with a text field ("I want my evenings back."), **save** as the primary and **cancel** as a link.
- One line: "shown on the shield. changing it is free."
- It's lowercase, uses the open-sky components, and drops the three explanations.

### look back (budget ≤ 40)

Six counts, as now. The two method footnotes become one line, "stays on this phone.", with the method behind an ⓘ sheet.

### protection check (budget ≤ 70)

- As now, with one change: gaps with the same cause are grouped under it ("Screen Time isn't allowed · 4 gaps" with one **fix**).
- The grouping is a view grouping of `ProtectionCheck` items by their fix. No StillCore rule changes.
- A **recently** group lists the last few shield events from the old page's "when the shield dropped", in plain words: "the shield was put back · 1:24 pm". The DNS probe lines and resolver addresses stay Debug only.
- Fix routes reset the stack. `.lockdown` covers several causes in StillCore, so the view picks the destination from the item and the state, with no StillCore change:
  - Screen Time not allowed: ask for it in place;
  - protection off: the home (`path = []`), where "lock it" is the primary;
  - X and Instagram with the media gate off or the apps not chosen: advanced › X and Instagram;
  - otherwise (protection on, but Screen Time doesn't have something set): settings;
  - `.passcode`: Screen Time passcode;
  - `.key` and `.spareKey`: your key;
  - `.mediaSettings`, the desktop checkpoint's fix: Debug only, so it leaves Release's set of fixes the check can open (`ProtectionCheckView.swift:328`). The desktop checkpoint can only be chosen in a Debug build, so in Release that gap appears only on a phone that ran a Debug build first. W2 should confirm whether Release should then hide the gap.

### about (budget ≤ 10, sheets extra)

The mark, the version, and rows for **what it can't do**, **privacy** and **acknowledgements**, each a sheet. Privacy becomes a sheet here, its one door.

### Screen Time passcode (advanced; budget ≤ 40)

This hosts `PasscodeVaultSection` (W2's file, unchanged rules) and "someone to hold the passcode" (`partnerLabel`), lowercase. It moves out of the old lock-down page.

### X and Instagram (advanced; budget ≤ 25)

- Status: "the media filter is in testing." (check-ui-copy bans "nothing is filtered")
- **media apps** (the picker, moved from the old page) and **keep X and Instagram locked until the media filter works** (the media gate switch, DIRECTION.md's name). While locked, adding apps and switching the lock on are free; removing an app or switching it off needs the key (#136).
- The old media settings page and the old media home become Debug only. That also removes the loop back to settings and the old "View your key" step.

### Nothing is lost

Before the old lock-down page leaves Release, each thing only it has gets a new home:

| On the old page | New home |
|---|---|
| Screen Time passcode, passcode holder | advanced › Screen Time passcode |
| media apps picker, media gate | advanced › X and Instagram |
| delete an app while tightened or during strict hours with the lock off | advanced › delete an app, shown while locked, tightened or strict hours are set, with the same key gate |
| "when the shield dropped" anti-tamper events | protection check › recently (DNS lines Debug only) |
| Screen Time access, adult websites, apps, strict hours, apply/release | already in settings and on the home |

### Crossed (App Store v1)

Out of scope. Crossed keeps its lock-only home ("turn off" and "delete an app" on the home) and its about page. Only the full app's settings change. `KeyScreen` is shared with Crossed (`LockHome.swift:99`), so the key page changes (the lost key sheet, manage keys, dropping its "delete an app" row) are full-app only, behind `#if !STILL_APP_STORE_V1`.

### developer (Debug only)

"advanced and spikes" as now. It also lists the old **Lock-down** page and the old **media settings** page, so the M1 phone session can still reach both.

## Word budget, before and after

| Screen | Before | Budget |
|---|---:|---:|
| settings | 33 | 45 |
| protection page | 23 | removed |
| old lock-down page | 518 | Debug only |
| strict hours | 113 | 45 |
| X and Instagram | 45 | 25 |
| your key (with spare) | 34 | 35 |
| lost key plan | 33 | sheet, 25 |
| your reason | 58 | 20 |
| look back | 65 | 40 |
| protection check | 77 | 70 |
| privacy | 70 | sheet, 50 |
| about + what it can't do | 41 | 40 |
| Screen Time passcode | (in lock-down) | 40 |
| lock screen (W3's switches) | (no door) | 20 |
| **Total** | **≈1,110** | **≈ 455** |

## Implementation plan (small PRs, in order)

1. **Settings restructure.**
   - `SettingsScreens.swift`, with the protection group drawn from `ProtectionScreen.swift`, which becomes the group's view. That means no new or removed files and no project-file change.
   - Routes in `MediaHome.swift`.
   - The check's fixes route by cause, as listed under protection check: ask for Screen Time in place, go home when protection is off, otherwise settings. Each resets the stack.
   - Advanced holds **more lock options** (temporarily, the old lock-down page, so everything in "Nothing is lost" stays reachable), **X and Instagram** and **delete an app** (shown while locked, tightened or strict hours are set). Step 2b removed **more lock options** once the shield events had moved.
2. **Advanced pages**, in two PRs so nothing is unreachable in between. 2a adds the two pages, routes the check's passcode and media fixes to them and makes the old media settings page Debug only. 2b moves the shield events and then takes the old lock-down page out of Release.
   - New Screen Time passcode and X and Instagram pages. They go in an existing file (`SettingsScreens.swift`) so the project file doesn't change, because `project.pbxproj` is the merge hot spot.
   - Shield events move to protection check › recently.
   - The old lock-down page, the old media settings page and the old media home become Debug only, and the DNS probe lines leave Release.
   - The check's passcode and media fixes route to the new pages.
3. **System pass in `StillDesign.swift`.**
   - Card rows stack and drop the badge at accessibility sizes, and pinned bars scroll at AX sizes.
   - A navigation title with a scroll edge on every page.
   - The reason sheet and about's privacy sheet in the open-sky style.
4. **Strict hours and key progressive disclosure.** These are in W2's and W1's files, so this is the smallest change, rebased on their latest work and flagged in the PR.
5. **Protection check grouping and look-back trims.**

Each PR has before-and-after screenshots (light, dark, AX5) and word counts, and passes `./scripts/test.sh`, the unsigned generic-iOS builds and `scripts/check-ui-copy.py`. Each gets an independent review and green CI before merge.

## Decisions

The maintainer took the default on all three on 20 November 2026. The options are kept below for the record. Issue #136 (re-apply in place, free tightening while locked) went to W2.

1. **X and Instagram in Release.** The media filter doesn't run yet, so the media gate today means "X and Instagram stay shielded while locked", which the normal app picker already does.
   - Options: keep a minimal **X and Instagram · in testing** page under advanced, or hide it from Release until the filter works.
   - **Decided: keep it under advanced** (no protection-check rule changes). Recommendation: hide it once W2 confirms the check can drop that gap.
2. **Where "turn off protection" lives.** **Decided: a quiet link at the bottom of settings**, with the key glyph and the confirmation. The alternative is a quiet link on the home. The default follows the rule that loosening is never prominent.
3. **One name per row.** **Decided:** the home and settings both say "strict hours", "your key" and "protection check". The home's "key" and "check" get longer. The alternative is short labels in both places.
