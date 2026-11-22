# Smart streaks

Status: design, 20 November 2026 (round 2, W6). No app code yet. Nothing here has been seen on a
real iPhone. Mockup: [mockups/streaks.html](mockups/streaks.html), with a light/dark switch.

The maintainer's brief, in two parts:

> "a streak like feature … like Duolingo but with relapsing or whatever they want to relapse with.
> And if we can automate it a bit so they aren't lying somehow? Make it smart day streaks. A bit like
> proactive control and smart streak."

> "Make the streak feature cool interactive and fun cute maybe like social to increase user base"

> "Nah no interactiveness needs to be quick and simple"

So: **the streak updates itself and reads at a glance.** Cute but minimal, in A2's style. Nothing to
tap, drag or play with day to day. Social stays, opt-in.

## This reverses an earlier rule

[DIRECTION.md](DIRECTION.md), [PRODUCT-ROADMAP.md](../PRODUCT-ROADMAP.md) and
[COPY.md](../COPY.md) all said "no streaks, scores, confetti or rewards", and
`LookBackTests.testCopyHasNoStreaksScoresOrComparisons` enforces it. The maintainer is now asking for
streaks, so the earlier rule changes. This design keeps as much of that rule's intent as it can:

- **The protection wall stays honest.** The wall on the home scene still means only "is protection
  on". It never grows with a streak and never decays with a relapse. The streak has **its own wall**
  in its own place (see [Surfaces](#surfaces)).
- **Streaks are opt-in.** Nobody sees a count until they start a streak. Look-back stays a plain
  record with no streaks, and its test stays.
- **No shame, still.** A relapse never gets a red screen, a broken-heart icon or a "you slipped".

PR 1 of the build updates DIRECTION.md, COPY.md and PRODUCT-ROADMAP.md to
match, and scopes `check-ui-copy.py`'s rules so streak words are allowed only in the streak screens.

## The idea in one line

**Each clean day lays one brick in a second, personal wall. A relapse starts a new course; the old
bricks stay.** The phone checks what it can, so a day built while protection was up all day counts
as **verified**. Otherwise it counts as **self-reported**.

## What someone quits

A streak has a **subject**. There can be several streaks at once, each with its own wall.

| Subject | What counts as a relapse | Set up with |
|---|---|---|
| **porn** | the person says so | nothing extra: adult websites are already blocked |
| **an app** | any use beyond a limit they set (default 0 min) | Apple's app picker (one app or category) |
| **a site** | the person says so (the URL is never stored) | the website-block list they already have |
| **doomscrolling** | more than their limit across picked apps (default 30 min a day) | Apple's app picker and a limit |
| **custom** ("vaping", "drinking after 9", anything) | the person says so | a name, typed by them and shown exactly as typed |

The subject's name is stored only on the phone. It never appears on the lock screen, in a widget, in
a notification or on a share card unless the person turns that on for that one place.

## Days

- **A day ends at 4:00 am, local time.** A slip at 1 am belongs to the night before, which is how
  people talk about it ("last night"). Default in use, the maintainer can change: midnight is the
  alternative (`dayBoundaryHour`).
- A day is one of six states. A relapse day and a **gap** (below) both end the current streak:

| State | Meaning | Brick |
|---|---|---|
| **verified** | no relapse, and protection was on all day with no tampering (rules below) | solid brick with a small tick in its corner |
| **self-reported** | no relapse, but the phone couldn't vouch for all of it | solid brick, no tick |
| **spare brick** | a "still clean?" left unanswered, covered by an earned spare | a lighter brick with a small ring |
| **relapse** | the person said so, or a hard signal says so (below) | no brick: the wall starts a new course |
| **open** | today | an outline |
| **needs you** | a tamper signal hasn't been answered yet (below) | an outline with a small dot |

- **Days lay themselves.** At the day's end the app settles it: verified if the evidence holds,
  self-reported otherwise. Nobody has to check in on an ordinary day. A clean day is the default, and
  the person tells the app only when it wasn't (see [Relapse](#relapse)).
- **A day with a tamper signal needs one answer.** If Screen Time was off or the key loosened the
  subject, the app asks once, as a notification and on the streak screen: "Screen Time was off for
  2 h. still clean?" with **yes** and **no, i relapsed**. Yes makes it self-reported.
- **A question left unanswered** for 48 hours uses a spare brick if one is held. Without a spare, the
  day becomes a gap, and the streak restarts the same way a relapse does, with no note asked for and
  kinder copy ("missed a day. the wall's still here.").
- **Days the phone didn't see** (off, or the app never ran) settle as self-reported when it next runs,
  with no question.

## Counts

- **Current streak:** days since the last relapse or gap, counting verified, self-reported and spare
  days.
- **Longest streak:** kept for ever. A relapse never lowers it.
- **Clean days in total:** every verified or self-reported day, ever. A relapse never lowers it. This
  is the figure shown largest after a relapse, so the screen never reads as zero.
- **Verified share:** "38 of 42 verified" under the count. It's a plain figure, not a score.

## Spare bricks (the streak freeze)

- **Earned, never bought.** One for every 7 verified days in a row, and one when a friend who joined
  through your invite builds 7 days (social phase only). You can hold at most 2.
- **What it covers:** a "still clean?" question left unanswered for 48 hours. It never covers a
  relapse the person reported or a hard signal.
- **Known limit:** someone who relapsed while Screen Time was off can ignore the question and let a
  spare cover it. That day shows as a spare, never verified, so it stays visible in their history.
- It's spent automatically, and the home shows it once, quietly: "a spare brick covered tuesday."
- In "ask first" mode for app limits (a setting), an unanswered limit question is a hard signal: no
  spare covers it, and it becomes a gap.
- A spare already earned is kept if an earlier day is later edited to a relapse. The edit lowers the
  current count, which is enough.

## Relapse

1. The person taps **i relapsed** on the streak screen. It's always one tap away, and never hidden.
2. One sheet: **"thanks for being honest."** Then an optional **what happened?** with a few chips
   ("late night", "bored", "stressed", "alone", "saw something") and a short note field. Chips and
   note stay on this phone. They feed only the risk hours (see [Proactive control](#proactive-control)).
3. The wall doesn't fall. The old course stays, slightly faded, and a new course starts beside it.
   The big figure becomes total clean days ("214 clean days"), with "day 0 · a new course" under it.
4. One offer, never forced: **tighten for the next hour**. It's free and needs no key, like every
   tighten.

Editing past days is allowed **only towards relapse**. Someone can mark an earlier day as a relapse
(the streak recounts from there), but can never mark an earlier relapse, gap or open day clean. A
day the phone marked verified can be changed to relapse; nothing can become verified after the fact.

## Evidence: so it isn't just trust

### What the phone can know

The app already has, or can get, these signals. Each one says what it does to the day.

| Signal | Where it comes from | Effect | Subjects |
|---|---|---|---|
| Screen Time access revoked while locked | `LookBackLedger.observeScreenTimeAccess` (tamper record, build 5) | day can't be verified; asks once: "Screen Time was off for 2 h. still clean?" | all |
| Reinstalled while locked | tamper record (needs the Keychain to survive a reinstall: **untested**) | same | all |
| Protection turned off with the key, or a loosen that covers the subject | `keyUse` events and the lock-down state | day can't be verified; asks "still clean?". Using the key isn't a relapse by itself | all whose subject was locked |
| Key used early to end a tighten or strict hours | `keyUse` during a tighten window | same | all |
| App limit passed for the chosen app | a DeviceActivity threshold event (ActivityMonitor extension) | **breaks the streak automatically**, because it's direct evidence of use that the person defined. A sheet explains it. There's no undo: edits only go towards relapse | app, doomscrolling |
| Adult site blocked on the phone, or the home checkpoint and classifier blocking for this phone | shield events; the checkpoint's aggregate per-device daily count (no URLs) | **never breaks**: a block means it didn't happen. It's a **near-miss**, which drives proactive control. A day with near-misses can still be verified | porn, site |
| Shield shown for the streak's app | shield events (`perDay` counts; whether they're counted per app is **untested**) | near-miss, same as above | app, doomscrolling |
| Strict hours kept, night tag tapped | strict-hours window and `StartNightIntent` | counts towards verified for that night; a night tag tap shows as a small moon on that day's brick in history | all |
| Phone off or app never ran that day | no events, no heartbeat | settles as self-reported when the app next runs, with no question | all |

### Verified, in one rule

A day is **verified** when all of these hold:

1. protection covering the subject was on from the day's start to its end (a gap under 5 minutes is
   ignored, because the ActivityMonitor can wake late);
2. there was no tamper record that day (Screen Time revoked, reinstall);
3. the key wasn't used to loosen anything that covers the subject;
4. for app and doomscrolling streaks, the DeviceActivity limit wasn't reached;
5. the app saw the day: at least one monitor event or app open after the day ended.

For **custom** subjects, the phone can't see the habit, so a day can only be self-reported. The
screen says so once, at setup: "openbrick can't see this one. it's on your word." Because its days are on
the person's word anyway, a custom streak is never asked "still clean?" about a tamper signal.

### What it can't see

This goes on the setup screen, in short, and in full in help:

- **Another device.** A laptop, a tablet or a friend's phone is invisible to this phone.
- **Cellular data, or Wi-Fi away from home, without the profile.** The home checkpoint only sees the
  home network.
- **What's inside an allowed app.** If an app isn't locked, the phone can't tell what was looked at in
  it, and doesn't try.
- **Offline things.** Custom habits are on the person's word.
- **The clock.** Changing the date can confuse day counting; see [Edge cases](#edge-cases).

So "verified" means "protection was up all day on this phone". It doesn't mean "proved clean", and
the copy never says it does. In the app it's "verified · protection was up all day".

## Proactive control

The streak makes risk visible, so the app can act before the moment, without ever loosening anything.

**Risk signals**, all on the phone:

- **risky hours:** the hours the person's own relapses happened (from their timestamps; at least 3
  relapses before this is used), plus the night window by default;
- **a near-miss in the last 30 minutes:** a shield shown or a checkpoint block for this subject;
- **days 3, 7 and 30** of a streak, which are common drop-off points, shown as "a hard day for
  most people";
- **the night tag not tapped** by the usual time.

**Actions, from least to most:**

1. **A nudge** (on by default once a streak starts): one local notification, at most once a day, such
   as "rough hour coming up. want the wall a bit higher?", with **tighten till 6 am** as its action.
2. **A one-tap offer** in the app at a risky time: "tighten for an hour?"
3. **Auto-tighten** (off by default; the person turns it on): at a risky hour or after a near-miss,
   the app starts a tighten with the set they chose and an end time fixed at start (default 1 hour).

**Rules:**

- **It only tightens.** Nothing proactive loosens a rule, shortens a window or skips a key prompt.
- A proactive tighten ends at the time fixed when it started. That's the tighten's own end, not a
  loosen, and it can't be extended into a loosen.
- At most one nudge a day and at most three auto-tightens a day.
- Turning auto-tighten **on** is free. Turning it **off** needs the key, the same as any loosening.
- Changing an app limit to a **lower** limit is free. A **higher** limit needs the key and takes effect
  from tomorrow, so it can't rescue today.

## The look

The maintainer asked for cute, and then for quick and simple with no interactiveness. The rule: **it
updates by itself, reads in one glance, and the only motion is a short milestone moment.** No
tapping or dragging to lay bricks, no mini-games, no sounds, no confetti, no badge wall.

**At a glance.** The streak screen is a small wall (one brick per day of the current streak, up to
the last 30, then courses of 30), a big figure ("day 42"), and one small line ("best 61 · 214
clean"). Verified bricks carry a small tick. That's it.

**Milestones:** 7, 30, 90, 180 and 365 days. Each one adds one lasting thing to the scene: a flower
at 7, a window at 30, a vine at 90, a lantern at 180, a roof at 365 (the wall becomes a small house).
The moment is one success haptic and the new piece fading in over about a second, then one line:
"30 days." with **share**. Under Reduce Motion it just appears. Other days have no animation.

**Two looks for the maintainer to pick from** (both in the mockup):

| | Look | What changes | Fit with A2 |
|---|---|---|---|
| **1** | **pip** (recommended): the small pixel bird that already sits on A2's finished wall, drawn static, sitting on the streak wall. | Two poses only: awake on the wall by day, asleep at night. After a relapse it's the same bird on the first brick of the new course. | High. It's already in A2, it's the one pixel touch, and it's tiny. It adds the "cute" without anything to do. |
| **2** | **wall only**: no character, just the wall and the count. | Nothing but the bricks and milestone pieces. | Calmest and most premium, least cute. |

The bird never talks, never looks sad or angry, never asks for anything, and never shows the
protection state (that stays the home wall's job).

## Surfaces

| Surface | What it shows | Notes |
|---|---|---|
| **Home** | one quiet chip under the status line: a small brick and "day 12". Several streaks: the longest one, and "+2". Tapping opens the streak screen | The home's protection scene doesn't change. One chip, no primary button |
| **Streak screen** | the streak wall (and pip, if chosen), the big figure, best and total in one small line, **i relapsed** as a plain text button | One per streak, swiped between. No other controls |
| **History** | a calendar of bricks (verified, self-reported, spare, relapse days as gaps) | Notes are shown here only, on this phone |
| **Lock Screen widget (new, optional)** | rectangular: small wall glyph and "day 12 · verified". Circular: a ring of 7 bricks for the week | W3's widgets show state only and never counts ([LOCK-SCREEN.md](../LOCK-SCREEN.md)). So this is a **separate widget** the person adds on purpose. It never names the subject |
| **Live Activity** | unchanged by default. Optional: "day 12" as a quiet line on the strict-hours activity | Off by default; W3 owns the activity, and this adds only one optional field |
| **Notifications** | milestones, risky-hour nudges, the "still clean?" question, "a spare brick covered tuesday". No daily reminder, since days lay themselves | All local. Each kind can be turned off. Lock-screen previews never name the subject |
| **Shield** | optional line under the person's reason: "day 12. your wall's growing." | Off by default; `ShieldContent` already carries their reason |

## Social, opt-in

The maintainer wants social features that help growth. The subject is sensitive, so social features are
**off by default**, and the person's **subject, notes, signals, apps and URLs are never shared**. Only
these can leave the phone: a nickname, the current streak, the longest streak, the count of verified
days in it, and cheers.

### Phase A: share cards (no backend)

- A milestone card made on the phone (SwiftUI `ImageRenderer`), shared through the system share sheet
  to X, Instagram Stories, Messages and so on.
- The card shows the wall, pip if chosen, "30 days" and a small openbrick mark with the site link. It
  **never names the subject** unless the person switches on "show what i'm quitting" for that card,
  and the switch resets each time.
- Three styles: day, night and minimal. The card shows "verified" only if every day in it was
  verified.
- No account, no server, no tracking link. The link is the plain site URL. Counting installs from it
  is a later decision.

### Phase B: partners and squads (needs a backend)

- **Partner** (one or two people): you invite them with a link or a 6-character code. Each of you sees
  the other's nickname, day count and **how many** of the current streak's days were verified ("38 of
  42"), not which ones. A per-day flag would let a partner work out the days Screen Time went off or
  the key was used. Either of you can send a **cheer**
  (a heart on today's brick) or a **nudge** (one preset line, "thinking of you", at most once a day).
  A relapse appears to a partner only as the count starting over. Nothing says why.
- **Partner holds the key** (F6): a partner can later hold a spare key, or get a count-only note when
  protection is loosened. That's the same messaging path, so it's planned here but built with F6.
  The person-as-photo-key idea isn't recommended (PHOTO-KEY.md: Vision can't tell people apart), so a
  partner is a person you invite, not a photo.
- **Squad** (3 to 8 people, invite only): a shared wall where each member's clean day adds a brick in
  their colour. It shows nicknames and day counts only. No subjects, no ranking, no "who relapsed".
- **Referral:** when someone joins through your invite and builds 7 days, you both earn a spare
  brick. Spares are never sold.
- **Never:** a public leaderboard, public profiles, search for people, contact-book upload, direct
  messages, photos or free text between people (in v1), or showing what anyone is quitting.

### The backend Phase B needs

This is the maintainer's decision. The options:

| Option | What it is | Cost | Good | Bad |
|---|---|---|---|---|
| **1. CloudKit sharing** (recommended to evaluate first) | Each person's streak record sits in their private iCloud database. A partner or squad is a `CKShare` they accept | No server bill; Apple's free CloudKit quota covers this scale | No accounts to build, no server to run or secure. Sign-in is the person's iCloud. Fits "nothing on our servers" | Needs iCloud signed in. iPhone only (no Android, web or Mac widgets on other platforms). Debugging is harder. Share invites use iCloud links |
| **2. Sign in with Apple and a small API** | A small service (for example a serverless function and a Postgres database) storing nicknames, counts and cheers | about £0–£25 a month at small scale; more with push | Full control, Android later, analytics we choose | We run and secure it. Needs account deletion, a privacy policy update, and data protection work (a sensitive-subject app storing user records) |
| **3. Hosted backend** (Firebase or Supabase) | Like 2, with auth and push built in | free tier, then usage-based | Fastest to build | Third-party processor for a sensitive app; vendor lock-in |

Running it on the home development-pc isn't an option for public users.

**Push** for cheers and nudges needs APNs: CloudKit subscriptions (option 1) or a push service (2, 3).

### App Store, age rating and safety

- **Accounts** (options 2 and 3) require in-app account deletion (guideline 5.1.1(v)) and a privacy
  label update. CloudKit needs neither an account nor deletion of our own, but it needs the iCloud
  data's purpose disclosed.
- **User-generated content** (guideline 1.2): nicknames and squad names are user content. They need a
  way to report and block, a filter on nicknames, and a published contact. Preset cheers and nudges
  (no free text) keep this small.
- **Age rating:** the app already handles adult content blocking. Social features with user content
  probably keep it at the 18+ tier (Apple's 2025 tiers are 4+, 9+, 13+, 16+ and 18+), so squads
  shouldn't change the rating, but this needs checking against the questionnaire.
- **Abuse risks and counters:**
  - *Controlling partners:* someone pressured into sharing. Counter: anyone can leave a partner or
    squad at any time, silently. Sharing can be paused. A partner never sees signals, apps or times,
    and never gets anything that looks like surveillance.
  - *Outing:* someone sees "openbrick" on a share card and guesses the subject. Counter: the card's
    wording never names the subject, and the brand isn't porn-specific.
  - *Nudge spam or harassment:* counter: one nudge a day, preset text only, block and report.
  - *Fake verified flags:* someone runs a modified app. Counter: say plainly that verified is a
    personal tool, not proof to others. App Attest (option 2) could raise the bar; it's not worth it
    in v1.
  - *Minors:* there's no age check beyond the rating. Squads are invite-only, with no discovery.

## Privacy

- Everything for streaks lives in the App Group container, in one `StreakLedger` JSON file, like
  `LookBackLedger`. It holds day states, relapse times, chip choices and notes. It's excluded from
  iCloud backup (the person can export it).
- No URLs, images or app names are stored. App choices stay as Apple's opaque tokens.
- Notes are never in a widget, notification, share card, partner view or log.
- In the social phase, only the fields listed under [Social](#social-opt-in) leave the phone.

## Edge cases

- **Time zones:** each day is the local 4 am to 4 am in the time zone the phone was in when the day
  started. Flying west makes a long day and flying east a short one. Neither counts twice or is
  skipped.
- **Clock changed by hand:** the engine credits time the way key recovery does (the continuous clock
  within one boot). A calendar set forward makes the days it touched self-reported, never verified,
  and can't settle days early. Across a reboot nothing better than the calendar exists, so it's
  believed, but every day the unseen stretch touched is self-reported at best. Limit: setting the
  clock forward and then rebooting can settle self-reported days early; those days never show as
  verified.
- **Phone off or dead:** the days stay open. When the app next runs, it settles them from the evidence
  it has. With no evidence, they settle as self-reported with no question, the same as any day the
  phone didn't see. They can never be verified.
- **Reinstall and device backups:** App Group data is deleted with the app. Streak data survives only if the person
  exported it, or (social phase) restores from their iCloud record. An export is a plain file the person
  could edit, so **every restored day comes back self-reported**, never verified, and the longest
  streak and totals are recomputed from those days. The days between the export and the first run
  after restoring are self-reported too. Limit: the clock has no history after a reinstall, so a
  calendar set forward at that first run settles those days early (still self-reported). A device
  backup restore is caught with an anchor kept in storage that isn't backed up, the same way key
  recovery does it, so days restored from a backup come back self-reported too. A reinstall while locked is a tamper signal (if the
  Keychain test passes).
- **Several streaks** share signals: a Screen Time revoke affects every streak's day.
- **Editing past days:** only towards relapse (see [Relapse](#relapse)).
- **Deleting a streak, or changing its app:** an app or doomscrolling streak carries a DeviceActivity
  limit, so deleting it or swapping its app loosens that limit. Both need the key, the same as raising
  a limit. Deleting a porn, site or custom streak needs only a confirmation, because it loosens
  nothing. Either way its ledger and counts go with it.
- **Daylight saving:** days are calendar days with a 4 am boundary, so a 23- or 25-hour day is one day.

## Build plan (Phase 2, after the supervisor confirms)

1. **Streak engine** in `StillCore` (`Streaks.swift`): the day states, settling from evidence, counts,
   spares, relapse and the edit-towards-relapse rule, time zones and clock jumps, plus copy. Portable,
   tested with `scripts/test-portable-core.sh` on development-pc. The same PR updates the docs that
   said "no streaks".
2. **Evidence wiring:** read the tamper record, key uses, shield and checkpoint counts, and add the
   DeviceActivity thresholds in the ActivityMonitor (W2 owns it, so it's a small hook). Proactive
   control goes through the existing `Tighten` path only.
3. **UI:** the home chip, the streak screen with the chosen look, the relapse sheet, history and setup,
   with screenshots in light, dark and a large type size.
4. **Widget tie-in:** the separate streak widget and the optional Live Activity line, built on W3's
   extension.
5. **Share cards** (phase A).
6. **Social** (phase B): only after the maintainer picks a backend. Nothing in steps 1–5 needs a server.

**Untested on a phone**, for the next phone session: DeviceActivity threshold events firing for one
app, the tamper record across reinstall, the 4 am boundary across a time-zone change, and the milestone haptic.

## Defaults in use (the maintainer can change)

The maintainer said "continue with everything" without picking answers, so the build uses the recommended
answer to each question below. Each is a **default in use, the maintainer can change**. Each one lives in a
single config point, `StreakSettings.defaults` in `StillCore/Streaks.swift`, so changing it later is a
one-line edit plus its tests.

| # | Question | Default in use | Config point |
|---|---|---|---|
| 1 | Keep the streak wall separate from the home's protection wall? | Yes, separate | `separateWall` |
| 2 | Look: pip the bird (static) or the wall only? | Pip, static | `look = .pip` |
| 3 | Day boundary: 4 am or midnight? | 4 am | `dayBoundaryHour = 4` |
| 4 | App limit passed: break automatically or ask first? | Break automatically | `appLimitPassed = .breakStreak` |
| 5 | "Still clean?" unanswered with no spare: restart or self-reported? | Restart | `unansweredNoSpare = .restart` |
| 6 | Auto-tighten: off by default or on for the night window? | Off | `autoTightenDefault = false` |
| 7 | Backend for partners and squads, and when? | **Still open.** No backend, hosting or spending is committed. The build is on-device only; phase B (partners and squads) isn't started | none until decided |
| 8 | Streak line on the shield and the Live Activity: off by default? | Off | `streakLineOnShield = false`, `streakLineOnLiveActivity = false` |

Anything that needs a server or money (question 7, push for cheers, any hosted analytics) stays an
open question for the maintainer. Share cards (phase A) need neither and can be built.
