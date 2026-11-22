# Lock screen presence

Status: design, 19 November 2026 (round 2, workstream W3). Nothing here has been seen on a real
iPhone yet. Claims about how iOS behaves come from Apple's documentation, cited inline. Where
Apple's documentation doesn't settle a point, it is marked **untested** and listed under
[Phone checks](#phone-checks).

Mockups: [design/mockups/lock-screen.html](design/mockups/lock-screen.html) (open it in a browser;
it has a light/dark switch).

The maintainer's goal (19 November 2026): "notifications on the lock screen, live notifications that are
beautiful with the brick drawing especially when the phone is on stricter lockdown like overnight,
indicating that openbrick has you covered."

## The idea

The open-sky scene from [design/DIRECTION.md](design/DIRECTION.md) leaves the app and sits on the
lock screen. By day it's a small wall: "all locked". When strict hours start, the sky over the
wall turns to night and the line becomes "strict until 6:00 am". Nothing on the lock screen asks
for anything, counts anything or loosens anything. It only says what's true, so a glance at a
locked phone at 1 am answers "is the wall still up?" without opening anything.

## Surfaces

| Surface | Shows | When | How long | Kept current by |
|---|---|---|---|---|
| Lock Screen widget: rectangular | small wall glyph, one line of state, one quiet line | always, once the person adds it | no limit | a timeline of every scheduled change in the next day, plus a reload whenever the app runs |
| Lock Screen widget: circular | wall glyph, moon at night | same | no limit | same |
| Lock Screen widget: inline (beside the date) | "all locked" or "strict until 6:00 am" | same | no limit | same |
| StandBy and the Home Screen: small widget | the full-colour scene and the state | same | no limit | same |
| Live Activity: Lock Screen | the scene under a night sky (strict hours) or a golden-hour sky (tighten now), the window as a range, and (for spans under 8 h) one quiet line | during strict hours or a tighten of 12 h or less | at most 8 h active, then up to 4 h more on the Lock Screen | its times and stale date, set once at start; updated only when the app tightens further |
| Live Activity: Dynamic Island | compact: wall mark and end time; minimal: wall mark; expanded: the scene, the range and (for spans under 8 h) "ending early needs your key."; all switch to the stale view at `staleDate` (compact keeps the end time) | same | same | same |
| Control Center control | "tighten now" | always, once added | no limit | none (a button has no state) |
| Notifications (optional) | "strict hours. the wall's up till 6:00 am." and "strict hours are over." | at the start and end of strict hours | system default | scheduled by the app when strict hours are saved |

Widgets and the Live Activity show **state only**: whether protection is on, whether strict hours
or a tighten are running, and until when. They never show app names, website names, the person's
reason, counts, or anything about what was blocked. "X and Instagram" is an app name, so the
tighten set's name doesn't appear either.

## Apple's constraints

Read from Apple's documentation on 19 November 2026. Deployment target is iOS 26.0 (SDK 27.2).

### Widgets (WidgetKit)

- Lock Screen widgets use the accessory families (`accessoryCircular`, `accessoryRectangular`,
  `accessoryInline`). They render in the system's vibrant, monochrome style on the Lock Screen,
  so the brick colour doesn't show there; the shape has to carry it.
  ([Creating accessory widgets](https://developer.apple.com/documentation/widgetkit/creating-accessory-widgets-and-watch-complications))
  Inline shows one line of text and one image, which must be a symbol.
- StandBy uses the `systemSmall` family. Apple asks for a removable background, glanceable
  information and large type, and the system removes the removable background in StandBy and
  other contexts. ([StandBy and CarPlay](https://developer.apple.com/documentation/widgetkit/adding-standby-and-carplay-support-to-your-widget))
  So the scene is drawn as the widget's **content**, not its background; only a flat sky colour
  is the removable background. The Home Screen's tinted and clear modes draw widgets in an
  accented style (`widgetAccentedRenderingMode`): the scene is then drawn as the monochrome wall.
  The same small widget can appear on CarPlay's widget screen; it's marked as a disfavoured
  location there.
- In low light, StandBy renders widgets in its vibrant, monochrome mode with a monochromatic red
  tint ([HIG: Widgets](https://developer.apple.com/design/human-interface-guidelines/widgets),
  [Preparing widgets for additional contexts](https://developer.apple.com/documentation/widgetkit/preparing-widgets-for-additional-contexts)).
  The small widget draws the monochrome wall whenever `widgetRenderingMode` is `.vibrant` or
  `.accented`, and we don't fight the red tint.
- A widget has no time limit. It isn't running: WidgetKit renders a timeline of entries ahead of
  time and swaps them at their dates. Entries should be at least about 5 minutes apart.
- Reloads are budgeted: typically 40 to 70 a day for a widget the person looks at often. Reloads
  while the app is in the foreground don't count. ([Keeping a widget up to date](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date))

What that means for OpenBrick: changes a person makes (locking, tightening, saving strict hours)
happen in the app, which reloads the widget for free as it becomes active and as it goes to the
background. Changes on a schedule (strict hours starting and ending, a tighten ending) are applied
by the DeviceActivity monitor, but they're known in advance, so each one is an entry in the
widget's timeline. The widget doesn't need its reload budget. That's why the widget is the
dependable surface and the Live Activity is the beautiful one.

The widget's scheduled states are a **prediction**: it says what the schedule says the monitor
will do, using the same decision the monitor makes (`TightenPlan.decide`, through W2's protection
state model). It can't see what the monitor actually did. See [Honest limits](#honest-limits).

### Live Activities (ActivityKit)

Quoted or paraphrased from [Displaying live data with Live Activities](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)
unless another link is given.

- **Duration.** "A Live Activity can be active for up to eight hours… After the eight-hour limit,
  the system automatically ends the Live Activity, and immediately removes it from the Dynamic
  Island. However, the Live Activity remains on the Lock Screen until a person removes it or for up
  to four additional hours… a maximum of 12 hours."
- **Starting.** "In general, your app needs to be in the foreground to start a Live Activity."
  Two exceptions matter here:
  - **Scheduling (iOS 26).** `Activity.request(attributes:content:pushType:style:alertConfiguration:start:)`
    schedules a Live Activity for a future date. (Apple's article names the `startDate:` form; the
    iOS 27.2 SDK marks that one deprecated in iOS 26.0 with "Use `…start:)` instead", so the code
    uses `start:`.) An `AlertConfiguration` is required, "to make sure
    they know when your app starts a Live Activity". Scheduled activities count towards the limit
    of simultaneous activities. Until it starts, its state is `pending` (iOS 26, from the SDK).
  - **App intents.** A `LiveActivityIntent` can start one while the app is in the background: "the
    system launches your app process without opening the app, performs the intent, and starts the
    Live Activity. For example, people might place a control in Control Center…"
    ([LiveActivityIntent](https://developer.apple.com/documentation/appintents/liveactivityintent))
  - **Push to start** needs ActivityKit push notifications through APNs, which need a server that
    holds a push token and an APNs key. OpenBrick has no hosted service and sends nothing off the
    phone, so push-to-start and push updates are **out**. Adding them would mean running a server
    that learns when someone is in strict hours. That's a privacy cost the product has ruled out.
- **Updates.** The app can update or end an activity while it runs in the background. The static
  and dynamic data together must stay under 4 KB. Without push there's no update budget to manage,
  but there's also no way to change an activity while the app isn't running. So the design sets
  everything an activity needs **once, at start**: the start and end times, and a `staleDate`
  equal to the end.
- **Stale date.** At the `staleDate` an *active* activity's state becomes `stale` and
  `context.isStale` is true, without the app running. ([staleDate](https://developer.apple.com/documentation/activitykit/activitycontent/staledate))
  An activity that has already *ended* has the state `ended`, which is a different case, so an
  ended activity may never switch to its stale view (**untested**). The words are chosen to stay
  true either way (below).
- **Ending.** With the default dismissal policy an ended activity stays on the Lock Screen for up
  to four hours; `.immediate` removes it; `.after(date)` picks a time inside that window.
- **Dynamic Island.** Compact (leading and trailing, together one piece of information) when it's
  the only activity. With several apps' activities, newer iPhones show two compact views at reduced
  width (`isDynamicIslandLimitedInWidth`) and others use the minimal presentation. The expanded
  presentation (touch and hold, and briefly for alerts) is required. The minimal presentation also
  shows at the top of StandBy, and tapping it fills the screen with the Lock Screen presentation
  (`isActivityFullscreen`).
- **Elsewhere.** Live Activities also appear on a paired Apple Watch, in CarPlay and in the Mac's
  menu bar. On Apple Watch, an alert uses its `title` and `body`.
- **Always On.** No animation in Always On; check `isLuminanceReduced`.
- People can turn Live Activities off for the app in Settings; `ActivityAuthorizationInfo` reports
  it, and the app has to cope.
- The app's Info.plist needs `NSSupportsLiveActivities`.

### Can the DeviceActivity monitor start a Live Activity?

No, as far as Apple's documentation says. `request` is documented as something "your app" does in
the foreground, and the only background routes are `LiveActivityIntent` (which launches the *app*
process) and push. The monitor is a separate extension process that iOS wakes at the strict-hours
boundaries; it can't perform an app intent. Calling `Activity.request` from it compiles (the API
isn't marked unavailable in extensions) but there's no documented promise it works. **We don't
build on it.** It's on the phone-check list only as a curiosity, so we know.

We don't need it either, because of scheduling.

## The overnight Live Activity

1. **Schedule or start it.** Whenever the app runs and strict hours (12 h or less) are set:
   - If strict hours are running right now, no strict-hours activity is active, and the person didn't
     dismiss tonight's, the app starts one right away in the foreground. That covers saving strict
     hours mid-window, and opening the app when tonight's scheduled one is still `pending` after
     its start time (the app ends that one first).
   - **How "dismissed" is decided.** The app can't see a swipe that happened while it wasn't
     running; it only sees that an activity is gone from `Activity.activities`. So it keeps, in its
     own container, the id and the window of each strict-hours activity it scheduled or started. If
     tonight's recorded activity has disappeared after its start time, the app treats it as
     dismissed and doesn't start another for that window. It starts one only when it has no record
     of an activity for tonight's window (none was scheduled, or scheduling failed) or the recorded
     one is still `pending`. This errs
     towards not nagging: a scheduled activity that iOS silently dropped is not replaced, and the
     widget still carries the night. Which of the two iOS actually does is a phone check.
   - Otherwise it makes sure the next strict-hours activity is scheduled (`start:`) for the next
     strict-hours start, unless one is already `pending` for that start. The person only has to open
     OpenBrick once on any day before strict hours for that night to have one. Saving or changing
     strict hours schedules or starts it straight away.
   - The required alert at start is the expanded presentation (or a banner without a Dynamic
     Island, or an alert on a paired Apple Watch), titled "strict hours" with "the wall's up till
     6:00 am." Its sound, and whether this nightly alert is on by default, are decisions for
     The maintainer (L1, L2).
   - Start, end and stale date are worked out with the calendar for that night, so a clock change
     that night is in them.
2. **What it says.** The headline is "strict hours" and the line under it is the window as a range,
   "10:30 pm – 6:00 am". The range stays true whatever state the activity is in: running, stale, or
   ended by iOS and still on the Lock Screen. Both of iOS's limits (8 h active, 12 h in total) are
   measured from the **activity's own start**, never from the start of the window or tighten it
   shows. Here the activity starts with the window, so the span from its start to the end is the
   window's length, and the app knows it when it builds the content:
   - **Under 8 hours (7 h 50 min or less):** the activity is still active at its `staleDate` (the
     end), with a 10-minute margin before iOS ends it, so it switches to the stale view on time. It
     includes the quiet line "the wall's up till 6:00 am." (Lock Screen) and "ending early needs
     your key." (Dynamic Island expanded).
     A window of exactly 8 hours (10:00 pm – 6:00 am) is not in this group: its `staleDate` and
     its forced end would be the same moment.
     This rule assumes the 8 hours count from the actual start, which is phone check 4.
   - **Over 7 h 50 min (up to 12 hours):** iOS ends the activity at hour 8 and may leave it on
     the Lock Screen past the window's end without switching to its stale view. So the app sets the content
     to the headline and the range only, with no present-tense quiet line that could go false after
     the window ends.
3. **The end.** The `staleDate` is the strict-hours end. If the activity is still active then,
   `context.isStale` turns true across all presentations (Lock Screen and Dynamic Island) with no
   app running: the Lock Screen and expanded views switch to "strict hours are over." with the range
   under it and the wall back in daylight, and the compact/minimal Dynamic Island switches to the
   daylight mark (compact keeps the end time). The next time the app runs it ends any activity whose
   time has passed, with `.immediate`. Otherwise iOS removes it on its own within the 12-hour maximum.
4. **Long windows.** Strict hours of 9:00 pm to 7:00 am are 10 hours. The activity starts
   with "strict hours" and "9:00 pm – 7:00 am" only (no quiet line). It is active for 8 hours (to
   5:00 am), then iOS ends it and takes it out of the Dynamic Island. It stays on the Lock Screen
   for up to 4 more hours, to 9:00 am at most, still showing "strict hours" and "9:00 pm – 7:00 am",
   which stays true after 7:00 am too. The Lock Screen widget says the same thing all night and
   flips at 7:00 am.
5. **Windows over 12 hours get no Live Activity.** An activity can't last more than 12 hours, so a
   longer window (say 8:00 pm to 9:00 am) would lose it before strict hours end. Those windows are
   carried by the widget alone.
6. **Strict hours change while one is running.** Changing strict hours (tightening, or loosening
   with the key to a window that still covers now) ends the old activity with `.immediate` and
   starts one for the new window if it still covers now and is 12 h or less. Removing strict hours,
   or loosening them so they no longer cover now, ends the running activity with `.immediate` and
   cancels or reschedules the pending one.
7. **Turned off in Settings.** If the person turns Live Activities off for OpenBrick, nothing is
   scheduled and nothing complains. The widget still works.
8. **Time zones.** When the app runs after the time zone or the clock changed, it reschedules the
   activity and reloads the widget. Between the change and the next time the app runs, a scheduled
   activity and the widget's cached timeline keep the old times (**untested**).

Whether the 8 hours count from the scheduled start or from when it was scheduled, and whether iOS
really keeps a scheduled activity if the app isn't opened again, are **untested**. They're the first
phone checks.

## Tighten now

- Tightening happens in the app's tighten sheet, so the app is in the foreground and simply starts
  the activity (when the tighten is 12 h or less): golden-hour sky, the extra course of bricks on
  top, "tightened", the range "2:40 pm – 3:40 pm", and (when the span is under 8 h) "ending early
  needs your key."
- **Tighten more** keeps one activity, never two. iOS's 8 h and 12 h limits count from the
  activity's own start, not from the new end, so "span" here means from the activity's start to the
  new end. If that span is still under 8 h (7 h 50 min or less), the app updates the activity with
  the later end time. Otherwise it ends the old activity with `.immediate` and, in the foreground,
  starts a fresh one whose span runs from now, applying the same rules to it: under 8 h gets the
  quiet line, up to 12 h gets the headline and range only, over 12 h gets no activity and the
  widget carries it. An update never leaves an activity that iOS will end or remove while the
  tighten is still on.
- **Ending early** needs the key, in the app. The app then ends the activity with `.immediate`.
- When the tighten ends on its own its view, if still active, switches to stale across all
  presentations ("the tighten is over." with the range).
- **Overlapping strict hours.**
  - **Started before strict hours, running into them:** tonight's strict-hours activity is already
    scheduled and starts by itself. There will be two OpenBrick activities from the strict-hours
    start until the app next runs (the gold one can't turn to night without the app). Both say true
    things: their ranges. The next time the app runs it ends the tighten's activity if strict hours
    have taken over the rest of it. This is rare; it's a phone check.
  - **Started during strict hours:** the app is in the foreground, so it never starts a second
    activity. If the tighten ends at or before strict hours end, the running strict-hours activity
    stays as it is (strict hours already carry the night). If the tighten outlasts strict hours,
    the app replaces the strict-hours activity: it ends it with `.immediate` and starts a fresh one
    for the tighten's range and end time, matching the widget's precedence rule ("the one that ends
    later names the state and gives the time"). It doesn't update the old one in place, because
    that activity started at the strict-hours start and iOS would end it at hour 8 of the night,
    not of the tighten (strict hours 10:30 pm – 6:00 am, a tighten at 5:00 am until 9:00 am: an
    updated activity would be ended at 6:30 am and gone by 10:30 am at the latest, while still
    saying "ending early needs your key."). The fresh activity's span, from now to the tighten's end,
    follows the same rules as "Tighten more".
- **Long tightens.** "Until 06:00" started before 6:00 pm runs over 12 hours; by the same rule as
  strict hours, it gets **no Live Activity** and the widget carries it (so an activity never
  disappears while the tighten is still on). A tighten over 7 h 50 min and up to 12 hours gets the
  headline and range only, with no quiet line, so nothing goes false after iOS ends it at hour 8.

## Control Center: tighten now

An iOS 26 `ControlWidgetButton` (the API is iOS 18 and later; OpenBrick's extensions need 26) labelled "tighten now" with the bolt symbol, the same one the
tighten button in the app uses. It's free and needs no key, like the button on the home. There is
**no control that loosens anything**, and never will be: loosening needs the key, and a control
can't read one.

Built (PR 5): the control opens OpenBrick straight onto the tighten sheet. That keeps the one place
where a tighten is chosen, and the app starts the Live Activity in the foreground.
- The control runs `OpenTightenIntent`, an App Intent with no arguments and `openAppWhenRun`. Its
  `perform()` runs in the app and calls W5's `TightenEntry.shared.open()` (#156), which takes the
  app back to the home and opens the sheet only when a tap on the home's tighten button would
  (not during setup, behind a key prompt or over another sheet). No URL is involved.
- It lives in its own small widget extension, `StillControls`, embedded only in StillPhoneProtection.
  Crossed (App Store v1) compiles `TightenEntry`'s delivery out, so a control there would do nothing;
  `scripts/check-app-store-bundle.py` fails if the intent ever appears in Crossed.
- The control shows no state: a button has none, and it says nothing about protection.
- The intent is also a Shortcuts action ("tighten now"), so it can run from Shortcuts or Siri too.
  That's harmless: it only asks for the sheet, and `TightenEntry` still decides whether it opens.

Later, if the maintainer wants it: a one-tap version that tightens without opening the app is possible
(its intent would be a `LiveActivityIntent`, so it can start the activity from the background too),
but it has to pick a set and a length for the person, and say clearly if it couldn't (no key yet,
Screen Time not allowed). That's a decision for the maintainer, below.

## Notifications at the start and end of strict hours

- **Off by default.** One switch, "a note when strict hours start and end", in strict hours'
  settings. Notification permission is asked for only when someone turns it on.
- The app schedules two repeating local notifications (`UNCalendarNotificationTrigger`) when strict
  hours are saved or changed, and removes them when strict hours are removed or the switch is off.
  No server, no push.
- Interruption level `passive`: no sound, no screen wake. They're a quiet line in Notification
  Centre, with the night wall as the image at the start and the day wall at the end.
- They're predictions, like the widget: scheduled ahead, they can't check the shields. So none are
  scheduled while Screen Time access is known to be withdrawn, and strict hours that never go off
  get none (their end never comes).
- The switch sits with the Live Activity's (L1) in one section, `LockScreenSettingsSection`, for W5
  to place beside strict hours. Neither switch changes protection, so neither needs the key.
- Copy: "strict hours. the wall's up till 6:00 am." and "strict hours are over." Nothing else, ever:
  no reminders, no streaks, no "you haven't opened openbrick", no re-engagement.
- With the Live Activity's alert at start, the start note is redundant for most people. That's why
  it stays off unless chosen.

## What each surface says

Precedence when more than one thing is true: strict hours or a tighten, then protection on, then
off. When strict hours and a tighten are both on, the one that ends later names the state and gives
the time; the sky is night while strict hours are on. Times follow the phone's locale.

| State | Rectangular widget | Inline | Live Activity |
|---|---|---|---|
| strict hours on | moon wall · **strict until 6:00 am** · only your key loosens it | strict until 6:00 am | night sky · **strict hours** · 10:30 pm – 6:00 am · the wall's up till 6:00 am. *(quiet line only for spans under 8 h)* |
| tightened | taller wall · **tightened until 3:40 pm** · free to add, key to end | tightened until 3:40 pm | golden sky · **tightened** · 2:40 pm – 3:40 pm · ending early needs your key. *(quiet line only for spans under 8 h)* |
| on, strict hours later | wall · **all locked** · strict at 10:30 pm | all locked | none |
| strict hours set, lock-down off, not on now | wall · **strict from 10:30 pm** · deleting apps is blocked | strict from 10:30 pm | none |
| on | wall · **all locked** · only your key loosens it | all locked | none |
| Screen Time access withdrawn (known to the app) | overcast, two bricks gone · **Screen Time is off** · allow it to relock | Screen Time is off | none |
| off | overcast, two bricks gone · **protection is off** · tap to turn it on | protection off | none |
| can't read the state | mark only · **openbrick** · can't read it. tap to check | openbrick | none |
| activity stale (strict) | n/a | n/a | daylight · **strict hours are over.** · 10:30 pm – 6:00 am |
| activity stale (tighten) | n/a | n/a | daylight · **the tighten is over.** · 2:40 pm – 3:40 pm |

- The stale state (`context.isStale`) applies across every Live Activity presentation (Lock Screen
  and Dynamic Island compact, minimal and expanded), dropping any quiet line and switching to
  daylight. Spans over 7 h 50 min, counted from the activity's own start, omit the quiet line
  from the start so nothing goes false after hour 8.

- "Can't read" never says "off", and never says "on": unknown is shown as unknown (BRAND.md). Its
  art is the mark only, with no wall and no sky, so it can't be read as either.
- "Off" is W4's off wall (BRAND-SYSTEM.md, `BrickWallState.Wall.broken`): two bricks gone from the
  top course and none lying in the grass, under an overcast sky in the scene. A gap to close ("one
  step left") has a brick in the grass, and the lock screen never shows one. The one-colour glyph
  has no sky or grass, so there the words carry the difference; the circular widget, which has no
  words, says "off" under the glyph.
- The widget gallery always previews a sample ("all locked"), never the person's real state, and
  the placeholder before the first timeline is the mark alone.
- An applied lock is "true but unproven", so nothing is drawn in the green kept for something seen
  working.
- "The lock" is a retired name (DIRECTION.md, names), so the lock screen says "protection".
- No progress bar or countdown: the lock screen states a time; it doesn't count down to it.

The words come from StillCore and are tested there, like every other status sentence.

## Honest limits

- **"all locked" means OpenBrick set it.** It isn't proof that iOS is enforcing it. If Screen Time
  access is withdrawn in Settings, iOS drops the shields. The widget can't ask iOS; it shows
  "Screen Time is off" once the app has run and recorded that (`ScreenTimeAccessRecord`,
  `screen-time-access.json`, read by `ProtectionStateModel.read`). The app records it at launch
  and whenever it becomes active. The DeviceActivity monitor records it at each wake too, but iOS
  likely stops waking the monitor once access is withdrawn (**untested**). The record can be
  stale either way: withdrawn and not yet opened reads as "all locked", and allowed again and not
  yet opened reads as "Screen Time is off" while the shields may be back. Opening OpenBrick
  corrects both.
- **Scheduled changes are predicted.** The widget's "strict until" and "tightened until" come from
  the schedule and the monitor's own rule, not from what the monitor did. If a start wake is late,
  the widget can be ahead of the shields for a few minutes. Two known cases:
  - **Early start (`TightenPlan.earlyStartMinutes`, 15 min):** `TightenPlan.decide` counts strict
    hours as on up to 15 minutes early whenever something runs in that window, while the monitor's
    start wake (`TightenPolicy.wake(atMinute:)`) fires *at* the scheduled start for starts up to
    23:44 (and 15 minutes early only for starts after 23:44). The widget puts its strict-hours
    entry at the **scheduled start**, never early. So it can lag the shields by up to 15 minutes
    (safe: under-claiming when the app ran early or for a start after 23:44), and never leads them
    before the monitor's start wake.
  - **Early end (`TightenPlan.endToleranceMinutes`, 5 min):** an end wake up to 5 minutes before
    the end is trusted to end them, so the shields can drop up to 5 minutes before the time shown.
- **Time-zone changes.** After travel, the DeviceActivity monitor follows the wall clock in the new
  time zone, while the widget's cached timeline and any scheduled Live Activity keep the old zone's
  times until OpenBrick runs and reloads/reschedules them. Until the app is opened, the lock screen
  prediction can disagree with the shields.
- **Deleting the widget, or turning Live Activities off, is free.** It changes nothing about
  protection. The lock screen is a reassurance, not a control.
- **A locked phone shows the state to anyone holding it**, and so do a paired Apple Watch, CarPlay
  and a Mac's menu bar for the Live Activity. Adding the widget is the person's choice, and the
  Live Activity can be switched off in OpenBrick. The words are chosen so a stranger learns no more
  than "this person uses a screen-time lock".
- **The brick art.** The drawing is W4's shared component (`BrickWallView`, `.scene` and `.glyph`),
  compiled into the widget extension with StillCore's `BrickWall.swift`
  (`STILL_BRICK_WALL_STANDALONE`), behind one type (`PresenceArt`). The glyph draws no moon: in one
  colour the headline says "strict until", not the art. The mockup's outline glyph predates W4's
  component.

## How it's built

- One new **widget extension** target, `StillLockScreen` (bundle `…phone-protection.lock-screen`),
  embedded in StillPhoneProtection and in Crossed. It holds the widgets and the Live Activity views.
  It needs **App Groups only**: no Family Controls, so no new Apple request. Its identifier needs App
  Groups switched on.
- A second, smaller widget extension, `StillControls` (bundle `…phone-protection.controls`),
  embedded only in StillPhoneProtection, holds the Control Center control. It has no capabilities at
  all: no App Group, no Family Controls.
- It reads the App Group's `lockdown.json`, `tighten.json` and `app-deletion-window.json` through
  W2's read-only **protection state** model in StillCore (`ProtectionStateModel`, PR #130). The
  extension never writes to the App Group.
- The rules (what to say, which sky, which timeline dates, when to schedule and end an activity)
  live in StillCore as plain functions with unit tests. The extension and the app only wire them
  to WidgetKit and ActivityKit.
- The app adds small hooks, coordinated with W2 because they sit in tighten and strict hours:
  reload the widget as the app becomes active and goes to the background (and after a time-zone
  change), start or update the activity after a tighten, and reschedule the strict-hours activity
  after strict hours change. Each is a single call into a new W3 file. The app's Info.plist gets
  `NSSupportsLiveActivities`.
- Accessibility: every surface has a VoiceOver label that reads as a sentence ("openbrick, strict
  until 6:00 am. only your key loosens it."). The art is hidden from VoiceOver. Nothing animates
  under Reduce Motion or in Always On. Text uses Dynamic Type styles where WidgetKit allows.

## Pull requests

1. This document and the mockups.
2. StillCore: the presence rules on W2's read model, and their tests.
3. The widget extension: Lock Screen widgets and StandBy, wired into the generated Xcode project,
   with its privacy manifest and checks.
4. The Live Activity: attributes, Lock Screen and Dynamic Island views, start/update/end and the
   strict-hours schedule.
5. The Control Center control.
6. Optional strict-hours notifications, off by default.

## Decisions for the maintainer

Work continues on the recommended default; each is easy to change.

| # | Decision | Recommended default |
|---|---|---|
| L1 | The strict-hours Live Activity, on by default when strict hours are set? Apple requires an alert when a scheduled one starts, so "on" means one alert each night at the start (expanded Dynamic Island or banner, and an alert on a paired Apple Watch). The brief also says nothing should nag. | **On**, because the start is the "openbrick has you covered" moment you asked for, with a switch "show strict hours on the lock screen" next to strict hours. The alternative is off, with a one-time offer when strict hours are saved. |
| L2 | Sound for that alert | **Silent** (a bundled silent sound), so the start of strict hours doesn't ping. Needs a phone check that a silent named sound is accepted, on the iPhone and the Watch. |
| L3 | Control Center "tighten now": open the tighten sheet, or tighten in one tap | **Open the sheet** for now. One-tap later, if the maintainer wants it, using the last set and 1 hour. |
| L4 | Start/end notes | **Off by default**, passive, as above. |
| L5 | Tighten-now Live Activity, as well as strict hours | **Yes**, same switch as L1. A tighten starts in the app, so there's no scheduled alert. |
| L6 | Strict hours set with the lock-down off, before they start: nothing is shielded yet, only deleting apps is blocked. Should the art differ from "all locked"? | **Same day wall for now**, with the words saying what's true ("strict from 10:30 pm", "deleting apps is blocked"). A quieter drawing (say, the wall with the top course not yet laid) would be W4's to add. |

## Phone checks

None of these has been run on a phone yet.

**Build to install:** a signed development build of StillPhoneProtection.
It embeds the lock screen widget and Live Activity (`StillLockScreen.appex`) and the tighten-now control (`StillControls.appex`).
Not installed yet; installing is part of the phone session.

1. The rectangular, circular and inline widgets on the Lock Screen render legibly by day and at
   night, with the wallpaper's tint, and in Always On.
2. The widget flips to "strict until …" around the strict-hours start and back at the end, with
   OpenBrick not opened all day (timeline entries, not reloads), and agrees with what the shields
   actually do.
3. The scheduled strict-hours activity appears at the start without opening the app that evening.
   Its alert: what it looks and sounds like on the iPhone and on a paired Apple Watch, whether the
   silent sound is honoured, and what Sleep Focus does to it.
4. How long it stays: when it leaves the Dynamic Island (8 h from the start, or from scheduling?),
   and how long it then stays on the Lock Screen. The quiet-line rule (spans under 8 h, with a
   10-minute margin) depends on the answer.
5. At the strict-hours end, with the app not opened, the activity shows "strict hours are over."
   (the stale view).
6. A 10-hour window: the activity between hour 8 and the end, and between the end and hour 12
   (does an ended activity ever show its stale view?).
7. A strict-hours window or tighten over 12 hours: no activity is started or scheduled; the widget
   carries it.
8. Tighten now starts the activity; tighten more updates it; ending early with the key removes it.
   A tighten started before strict hours that runs into them: two activities until the app runs,
   then one. A tighten started during strict hours: one activity (kept as strict hours if it ends
   sooner, updated if the tighten outlasts them).
9. StandBy at night: the small widget and the minimal Live Activity, including the red night mode;
   the Home Screen's tinted mode.
10. Live Activities turned off for OpenBrick in Settings: nothing breaks, and the widget still works.
11. The Control Center control: it can be added to Control Center and to the Lock Screen's control
    slots; a tap opens OpenBrick on the tighten sheet, from a locked phone too (after unlocking),
    from a cold start and with OpenBrick in the background; it does nothing during setup or behind a
    key prompt; and `perform()` runs in the app, not the extension.
12. Travel: change the time zone with strict hours set and a strict-hours activity scheduled; check
    both the widget and the activity before and after opening the app.
13. Ending a `pending` (scheduled, not started) activity works when strict hours are removed.
14. Dismissal: swipe tonight's strict-hours activity away with the app closed, then open the app
    during strict hours: no new activity appears. Also: what an activity iOS ended or dropped
    looks like in `Activity.activities` compared with one the person swiped away.
15. Tighten more past 8 h from the activity's start, and a tighten during strict hours that
    outlasts them: the old activity goes and one fresh activity shows the tighten's range.
16. (Curiosity only) whether `Activity.request` from the DeviceActivity monitor does anything.
