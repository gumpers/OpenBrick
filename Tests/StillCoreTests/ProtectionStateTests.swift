import XCTest
@testable import StillCore

/// The read model W3's widgets and Live Activity use. It must agree with what the shields do
/// (`TightenPlan.decide`), never read lower than the files say, and say so when it can't read them.
final class ProtectionStateTests: XCTestCase {
    private let x = "x"

    private func sydney() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        return calendar
    }

    private func utc() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    private func locked(_ on: Bool = true) -> ProtectionFile<LockdownState> { .contents(LockdownState(appCount: 1, locked: on)) }

    private func time(_ date: Date) -> String {
        let parts = utc().dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour!, parts.minute!)
    }

    private func callsOnlyNights() -> StrictHours {
        StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: .preset(.callsOnly, mediaApps: [x], browserApps: [], allowed: []))
    }

    // MARK: Nothing, lock-down

    func testNothingSetUpIsOff() {
        let state = ProtectionStateModel.resolve(lockdown: .missing, tighten: .missing, screenTimeAllowed: true,
                                                 now: date("2026-11-19T10:00:00Z"), calendar: utc())
        XCTAssertEqual(state, ProtectionState())
        XCTAssertFalse(state.isOn)
        XCTAssertEqual(state.headline(time: time), "protection is off.")
        XCTAssertNil(state.setName)
    }

    func testLockdownAloneIsLockedWithNoEnd() {
        let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .missing, screenTimeAllowed: true,
                                                 now: date("2026-11-19T10:00:00Z"), calendar: utc())
        XCTAssertEqual(state.strictness, .locked)
        XCTAssertTrue(state.lockdownOn)
        XCTAssertNil(state.until)
        XCTAssertNil(state.nextChange)
        XCTAssertEqual(state.headline(time: time), "all locked.")
    }

    func testUnknownScreenTimeTrustsTheFiles() {
        let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .missing, screenTimeAllowed: nil,
                                                 now: date("2026-11-19T10:00:00Z"), calendar: utc())
        XCTAssertEqual(state.strictness, .locked)
        XCTAssertNil(state.attention)
    }

    func testScreenTimeWithdrawnDropsEverythingAndSaysSo() {
        let now = date("2026-11-19T23:00:00Z")
        let file = TightenFile(session: TightenSession(scope: TightenScope(apps: [x]), startedAt: now, endsAt: now.addingTimeInterval(3600)),
                               strict: callsOnlyNights())
        let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: false,
                                                 now: now, calendar: utc())
        XCTAssertEqual(state.strictness, .off)
        XCTAssertFalse(state.lockdownOn)
        XCTAssertNil(state.tighten)
        XCTAssertNil(state.strict)
        XCTAssertEqual(state.attention, .screenTimeOff)
        XCTAssertEqual(state.headline(time: time), "Screen Time is off.")
        // Only a tighten on, with access withdrawn, says the same.
        let tightenOnly = ProtectionStateModel.resolve(lockdown: .missing, tighten: .contents(file), screenTimeAllowed: false,
                                                       now: now, calendar: utc())
        XCTAssertEqual(tightenOnly.attention, .screenTimeOff)
        // Nothing was on: nothing to say.
        let nothing = ProtectionStateModel.resolve(lockdown: locked(false), tighten: .missing, screenTimeAllowed: false,
                                                   now: now, calendar: utc())
        XCTAssertNil(nothing.attention)
    }

    // MARK: Tighten

    func testTightenRaisesStrictnessUntilItsEnd() {
        let now = date("2026-11-19T21:00:00Z")
        let end = date("2026-11-19T22:00:00Z")
        let file = TightenFile(session: TightenSession(scope: .preset(.browsers, mediaApps: [x], browserApps: ["ff"], allowed: []),
                                                       startedAt: now, endsAt: end))
        let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                 now: now, calendar: utc())
        XCTAssertEqual(state.strictness, .browsers)
        XCTAssertEqual(state.tighten, ProtectionState.Window(set: .browsers, startedAt: now, endsAt: end))
        XCTAssertEqual(state.until, end)
        XCTAssertEqual(state.nextChange, end)
        XCTAssertEqual(state.headline(time: time), "tightened until 22:00.")
        XCTAssertEqual(state.setName, "browsers")
        // After the end it's the lock-down again, whether or not the file has been cleared.
        let after = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                 now: end, calendar: utc())
        XCTAssertEqual(after.strictness, .locked)
        XCTAssertNil(after.tighten)
    }

    func testTightenWithoutTheLockdownIsStillOn() {
        let now = date("2026-11-19T21:00:00Z")
        let file = TightenFile(session: TightenSession(scope: TightenScope(apps: [x]), startedAt: now, endsAt: now.addingTimeInterval(3600)))
        let state = ProtectionStateModel.resolve(lockdown: .missing, tighten: .contents(file), screenTimeAllowed: true,
                                                 now: now, calendar: utc())
        XCTAssertEqual(state.strictness, .media)
        XCTAssertFalse(state.lockdownOn)
        XCTAssertTrue(state.isOn)
    }

    // MARK: Strict hours

    func testStrictHoursBeforeDuringAndAfter() {
        let file = TightenFile(strict: callsOnlyNights())
        let calendar = utc()
        // Afternoon: not in force; comes on at 22:00, and the shields 15 minutes early.
        let afternoon = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                     now: date("2026-11-19T15:00:00Z"), calendar: calendar)
        XCTAssertEqual(afternoon.strictness, .locked)
        XCTAssertNil(afternoon.strict)
        XCTAssertEqual(afternoon.nextStrictStart, date("2026-11-19T22:00:00Z"))
        XCTAssertEqual(afternoon.nextChange, date("2026-11-19T21:45:00Z"))
        // In the window, past midnight: started yesterday 22:00, ends 06:00.
        let night = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                 now: date("2026-11-20T02:30:00Z"), calendar: calendar)
        XCTAssertEqual(night.strictness, .callsOnly)
        XCTAssertEqual(night.strict, ProtectionState.Window(set: .callsOnly, startedAt: date("2026-11-19T22:00:00Z"),
                                                            endsAt: date("2026-11-20T06:00:00Z")))
        XCTAssertEqual(night.until, date("2026-11-20T06:00:00Z"))
        XCTAssertEqual(night.nextChange, date("2026-11-20T06:00:00Z"))
        XCTAssertNil(night.nextStrictStart)
        XCTAssertEqual(night.headline(time: time), "strict until 06:00.")
        XCTAssertEqual(night.setName, "calls only")
        // Exactly at the start.
        let start = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                 now: date("2026-11-19T22:00:00Z"), calendar: calendar)
        XCTAssertEqual(start.strict?.startedAt, date("2026-11-19T22:00:00Z"))
        XCTAssertEqual(start.strict?.endsAt, date("2026-11-20T06:00:00Z"))
        // At the end it's off again, with tonight's start next.
        let morning = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                   now: date("2026-11-20T06:00:00Z"), calendar: calendar)
        XCTAssertNil(morning.strict)
        XCTAssertEqual(morning.nextStrictStart, date("2026-11-20T22:00:00Z"))
    }

    func testStrictHoursSetWithTheLockdownOffStillCount() {
        // TightenPlan.guardOn: while strict hours are set, deleting apps is blocked all day.
        let file = TightenFile(strict: callsOnlyNights())
        let state = ProtectionStateModel.resolve(lockdown: .missing, tighten: .contents(file), screenTimeAllowed: true,
                                                 now: date("2026-11-19T15:00:00Z"), calendar: utc())
        XCTAssertTrue(TightenPlan.decide(file, now: date("2026-11-19T15:00:00Z"), calendar: utc()).guardOn)
        XCTAssertEqual(state.strictness, .off)
        XCTAssertTrue(state.strictHoursSet)
        XCTAssertTrue(state.isOn)
        XCTAssertEqual(state.headline(time: time), "strict from 22:00.")
        // Invalid strict hours are never shown as set.
        let invalid = TightenFile(strict: StrictHours(startMinute: 600, endMinute: 605, scope: TightenScope(apps: [x])))
        XCTAssertFalse(ProtectionStateModel.resolve(lockdown: .missing, tighten: .contents(invalid), screenTimeAllowed: true,
                                                    now: date("2026-11-19T15:00:00Z"), calendar: utc()).strictHoursSet)
    }

    func testAnEmptyTightenIsNotShown() {
        let now = date("2026-11-19T21:00:00Z")
        let file = TightenFile(session: TightenSession(scope: TightenScope(), startedAt: now, endsAt: now.addingTimeInterval(3600)))
        let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                 now: now, calendar: utc())
        XCTAssertNil(state.tighten)
        XCTAssertEqual(state.strictness, .locked)
    }

    func testEarlyStartFollowsTheWallClockWhenTheClocksGoForward() {
        // Sydney, 4 October 2026: 02:00 AEST becomes 03:00 AEDT. Strict 03:05 to 06:00 comes on
        // early at 02:50, which doesn't exist that night, so the shields come on at 03:00.
        let calendar = sydney()
        let file = TightenFile(strict: StrictHours(startMinute: 3 * 60 + 5, endMinute: 6 * 60,
                                                   scope: .preset(.callsOnly, mediaApps: [x], browserApps: [], allowed: [])))
        let before = date("2026-10-03T15:50:00Z") // 01:50 AEST
        let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                 now: before, calendar: calendar)
        XCTAssertNil(state.strict)
        XCTAssertEqual(state.nextChange, date("2026-10-03T16:00:00Z")) // 03:00 AEDT
        XCTAssertTrue(TightenPlan.decide(file, now: date("2026-10-03T16:00:00Z"), calendar: calendar).strict != nil)
        XCTAssertNil(TightenPlan.decide(file, now: date("2026-10-03T15:59:00Z"), calendar: calendar).strict)
    }

    func testEarlyStartFollowsTheWallClockWhenTheClocksGoBack() {
        // Sydney, 5 April 2026: 03:00 AEDT becomes 02:00 AEST. Strict from 03:10 comes on early at
        // 02:55 AEDT (15:55Z), goes off again when the clock falls back to 02:00, and on again at
        // 02:55 AEST, exactly as the shields' rule reads the wall clock.
        let calendar = sydney()
        let file = TightenFile(strict: StrictHours(startMinute: 3 * 60 + 10, endMinute: 6 * 60,
                                                   scope: .preset(.callsOnly, mediaApps: [x], browserApps: [], allowed: [])))
        func next(_ iso: String) -> Date? {
            ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                         now: date(iso), calendar: calendar).nextChange
        }
        XCTAssertEqual(next("2026-04-04T14:00:00Z"), date("2026-04-04T15:55:00Z"))
        XCTAssertEqual(next("2026-04-04T15:55:00Z"), date("2026-04-04T16:00:00Z"))
        XCTAssertEqual(next("2026-04-04T16:00:00Z"), date("2026-04-04T16:55:00Z"))
    }

    func testStrictHoursThatNeverGoOffHaveNoEnd() {
        // 00:00 to 23:50: the early start (from 23:45) bridges the gap, so decide never turns them off.
        let file = TightenFile(strict: StrictHours(startMinute: 0, endMinute: 23 * 60 + 50,
                                                   scope: .preset(.callsOnly, mediaApps: [x], browserApps: [], allowed: [])))
        let now = date("2026-11-19T12:00:00Z")
        let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                 now: now, calendar: utc())
        XCTAssertNil(state.strict?.endsAt)
        XCTAssertNil(state.strict?.startedAt)
        XCTAssertFalse(state.strictComingOn)
        XCTAssertFalse(state.strict?.ends ?? true)
        XCTAssertNil(state.until)
        XCTAssertNil(state.nextChange)
        XCTAssertEqual(state.headline(time: time), "strict all day.")
        // Nothing moves across the end minute, so nothing needs a timeline entry there.
        for iso in ["2026-11-19T23:49:00Z", "2026-11-19T23:51:00Z", "2026-11-20T03:00:00Z"] {
            XCTAssertEqual(ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                        now: date(iso), calendar: utc()).strict, state.strict)
        }
    }

    func testARepeatedHourBringsStrictHoursBackSooner() {
        // Sydney, 5 April 2026, 15:30Z is the first 02:30 AEDT. Strict 22:00 to 02:30 has just ended,
        // and the repeated hour brings it back at 16:00Z (02:00 AEST), before tonight's 22:00.
        let file = TightenFile(strict: StrictHours(startMinute: 22 * 60, endMinute: 2 * 60 + 30, scope: TightenScope(apps: [x])))
        let state = ProtectionStateModel.resolve(lockdown: .missing, tighten: .contents(file), screenTimeAllowed: true,
                                                 now: date("2026-04-04T15:30:00Z"), calendar: sydney())
        XCTAssertNil(state.strict)
        XCTAssertEqual(state.nextChange, date("2026-04-04T16:00:00Z"))
        XCTAssertEqual(state.nextStrictStart, date("2026-04-04T16:00:00Z"))
    }

    func testTheTimelineStillStepsWithScreenTimeOff() {
        let now = date("2026-11-19T21:00:00Z")
        let file = TightenFile(session: TightenSession(scope: TightenScope(apps: [x]), startedAt: now, endsAt: date("2026-11-19T21:30:00Z")),
                               strict: callsOnlyNights())
        let state = ProtectionStateModel.resolve(lockdown: .missing, tighten: .contents(file), screenTimeAllowed: false,
                                                 now: now, calendar: utc())
        XCTAssertEqual(state.attention, .screenTimeOff)
        XCTAssertEqual(state.nextChange, date("2026-11-19T21:30:00Z"))
        let later = ProtectionStateModel.resolve(lockdown: .missing, tighten: .contents(file), screenTimeAllowed: false,
                                                 now: date("2026-11-19T21:30:00Z"), calendar: utc())
        XCTAssertNil(later.attention)
        XCTAssertEqual(later.nextChange, date("2026-11-19T21:45:00Z"))
    }

    func testStrictHoursComeOnEarlyAsTheShieldsDo() {
        let file = TightenFile(strict: callsOnlyNights())
        let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                 now: date("2026-11-19T21:50:00Z"), calendar: utc())
        XCTAssertEqual(state.strictness, .callsOnly)
        XCTAssertEqual(state.strict, ProtectionState.Window(set: .callsOnly, startedAt: date("2026-11-19T22:00:00Z"),
                                                            endsAt: date("2026-11-20T06:00:00Z")))
        // The shields usually follow at 22:00, so it doesn't claim them yet, and it steps there.
        XCTAssertTrue(state.strictComingOn)
        XCTAssertEqual(state.headline(time: time), "strict from 22:00.")
        XCTAssertEqual(state.nextChange, date("2026-11-19T22:00:00Z"))
        let on = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                              now: date("2026-11-19T22:00:00Z"), calendar: utc())
        XCTAssertFalse(on.strictComingOn)
        XCTAssertEqual(on.headline(time: time), "strict until 06:00.")
    }

    func testATightenAlreadyOnLeadsWhileStrictHoursAreComingOn() {
        // A media tighten until 22:30, media strict hours from 22:00. At 21:50 the tighten is shielding.
        let now = date("2026-11-19T21:50:00Z")
        let file = TightenFile(session: TightenSession(scope: TightenScope(apps: [x]), startedAt: date("2026-11-19T21:30:00Z"),
                                                      endsAt: date("2026-11-19T22:30:00Z")),
                               strict: StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: TightenScope(apps: [x])))
        let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                 now: now, calendar: utc())
        XCTAssertTrue(state.strictComingOn)
        XCTAssertEqual(state.leadingWindow, state.tighten)
        XCTAssertEqual(state.headline(time: time), "tightened until 22:30.")
        // From 22:00 strict hours are on and end later, so they lead.
        let later = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                 now: date("2026-11-19T22:00:00Z"), calendar: utc())
        XCTAssertEqual(later.headline(time: time), "strict until 06:00.")
    }

    func testStrictHoursAcrossADaylightSavingChange() {
        // Sydney moves its clocks forward at 02:00 on 4 October 2026 (to 03:00). 22:00 to 06:00 that
        // night is 7 hours of real time, and the window still ends at 06:00 on the wall clock.
        let calendar = sydney()
        let file = TightenFile(strict: callsOnlyNights())
        let now = date("2026-10-03T16:00:00Z") // 03:00 AEDT, just after the change
        let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                 now: now, calendar: calendar)
        XCTAssertEqual(state.strictness, .callsOnly)
        XCTAssertEqual(state.strict?.endsAt, date("2026-10-03T19:00:00Z")) // 06:00 AEDT
        XCTAssertEqual(state.strict?.startedAt, date("2026-10-03T12:00:00Z")) // 22:00 AEST the evening before
    }

    // MARK: Both

    func testTheStrongerLayerLeadsAndTheEarlierEndIsTheNextChange() {
        let now = date("2026-11-19T23:00:00Z")
        let tightenEnd = date("2026-11-20T00:00:00Z")
        let media = TightenSession(scope: TightenScope(apps: [x]), startedAt: now, endsAt: tightenEnd)
        let file = TightenFile(session: media, strict: callsOnlyNights())
        let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                 now: now, calendar: utc())
        XCTAssertEqual(state.strictness, .callsOnly)
        XCTAssertEqual(state.leadingWindow, state.strict)
        XCTAssertEqual(state.until, date("2026-11-20T06:00:00Z"))
        XCTAssertEqual(state.nextChange, tightenEnd)
        XCTAssertEqual(state.headline(time: time), "strict until 06:00.")
    }

    func testEqualStrictnessUsesTheLaterEnd() {
        let now = date("2026-11-19T23:00:00Z")
        let longCalls = TightenSession(scope: .preset(.callsOnly, mediaApps: [], browserApps: [], allowed: []),
                                       startedAt: now, endsAt: date("2026-11-20T08:00:00Z"))
        let file = TightenFile(session: longCalls, strict: callsOnlyNights())
        let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                 now: now, calendar: utc())
        XCTAssertEqual(state.until, date("2026-11-20T08:00:00Z"))
        XCTAssertEqual(state.headline(time: time), "tightened until 08:00.")
    }

    // MARK: Unreadable files

    func testUnreadableFilesSaySoAndNeverReadLowerThanTheRest() {
        let now = date("2026-11-19T10:00:00Z")
        let tightenUnreadable = ProtectionStateModel.resolve(lockdown: locked(), tighten: .unreadable, screenTimeAllowed: true,
                                                             now: now, calendar: utc())
        XCTAssertEqual(tightenUnreadable.attention, .cantRead)
        XCTAssertFalse(tightenUnreadable.isKnown)
        XCTAssertTrue(tightenUnreadable.isOn)
        // A floor: the unreadable part may shield more, so the line says it can't tell.
        XCTAssertEqual(tightenUnreadable.strictness, .locked)
        XCTAssertEqual(tightenUnreadable.headline(time: time), "can’t read what’s on.")
        // An unreadable lockdown.json on its own is never shown as off.
        let lockdownUnreadable = ProtectionStateModel.resolve(lockdown: .unreadable, tighten: .missing, screenTimeAllowed: true,
                                                              now: now, calendar: utc())
        XCTAssertEqual(lockdownUnreadable.attention, .cantRead)
        XCTAssertFalse(lockdownUnreadable.lockdownOn)
        XCTAssertTrue(lockdownUnreadable.isOn)
        XCTAssertEqual(lockdownUnreadable.headline(time: time), "can’t read what’s on.")
        let both = ProtectionStateModel.resolve(lockdown: .unreadable, tighten: .unreadable, screenTimeAllowed: true,
                                                now: now, calendar: utc())
        XCTAssertEqual(both.attention, .cantRead)
        XCTAssertEqual(both.headline(time: time), "can’t read what’s on.")
        // With Screen Time access withdrawn iOS applies nothing, readable or not.
        let withdrawn = ProtectionStateModel.resolve(lockdown: .missing, tighten: .unreadable, screenTimeAllowed: false,
                                                     now: now, calendar: utc())
        XCTAssertEqual(withdrawn.attention, .screenTimeOff)
        XCTAssertEqual(ProtectionStateModel.resolve(lockdown: .unreadable, tighten: .missing, screenTimeAllowed: false,
                                                    now: now, calendar: utc()).attention, .screenTimeOff)
    }

    // MARK: App deletion window

    func testAnOpenDeletionWindowIsShownAndEnds() {
        let now = date("2026-11-19T10:00:00Z")
        let window = AppDeletionWindow.opening(at: now, lifted: ["still.lockdown"])
        let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .missing, appDeletion: window, screenTimeAllowed: true,
                                                 now: now, calendar: utc())
        XCTAssertEqual(state.appDeletionOpenUntil, window.openUntil)
        XCTAssertEqual(state.nextChange, window.openUntil)
        XCTAssertEqual(state.strictness, .locked)
        let closed = ProtectionStateModel.resolve(lockdown: locked(), tighten: .missing, appDeletion: window.closed(),
                                                  screenTimeAllowed: true, now: now, calendar: utc())
        XCTAssertNil(closed.appDeletionOpenUntil)
    }

    // MARK: Agreement with the shields

    /// Over two days at 5-minute steps, the model's strict and tighten layers are on exactly when
    /// `TightenPlan.decide` applies them, and `nextChange` is never in the past.
    func testAgreesWithTheShieldsEveryFiveMinutes() {
        let calendar = utc()
        let start = date("2026-11-19T00:00:00Z")
        let session = TightenSession(scope: .preset(.allApps, mediaApps: [], browserApps: [], allowed: []),
                                     startedAt: date("2026-11-19T20:00:00Z"), endsAt: date("2026-11-20T01:30:00Z"))
        let file = TightenFile(session: session, strict: callsOnlyNights())
        for step in 0..<(2 * 24 * 12) {
            let now = start.addingTimeInterval(Double(step * 5 * 60))
            let plan = TightenPlan.decide(file, now: now, calendar: calendar)
            let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                     now: now, calendar: calendar)
            XCTAssertEqual(state.strict != nil, plan.strict != nil)
            XCTAssertEqual(state.tighten != nil, plan.tighten != nil)
            if let next = state.nextChange { XCTAssertTrue(next > now) }
            if let end = state.strict?.endsAt { XCTAssertTrue(end > now) }
            XCTAssertTrue(state.strictness >= .locked)
        }
    }

    /// Across both Sydney clock changes, every 3 minutes: strict hours are on exactly when
    /// `TightenPlan.decide` says, and `nextChange` is the first minute its answer changes (or the
    /// start, during the early start).
    func testNextChangeIsTheFirstMinuteTheShieldsChangeAcrossClockChanges() {
        let calendar = sydney()
        let windows = [StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: TightenScope(apps: [x])),
                       StrictHours(startMinute: 2 * 60 + 30, endMinute: 3 * 60 + 30, scope: TightenScope(apps: [x])),
                       StrictHours(startMinute: 3 * 60 + 10, endMinute: 2 * 60 + 40, scope: TightenScope(apps: [x]))]
        for start in [date("2026-04-04T00:00:00Z"), date("2026-10-03T00:00:00Z")] {
            for strict in windows {
                let file = TightenFile(strict: strict)
                // What the shields' rule says at every minute for three days.
                let minutes = 3 * 24 * 60
                let on = (0..<minutes).map { TightenPlan.decide(file, now: start.addingTimeInterval(Double($0 * 60)), calendar: calendar).strict != nil }
                for index in stride(from: 0, to: 2 * 24 * 60, by: 3) {
                    let now = start.addingTimeInterval(Double(index * 60))
                    let state = ProtectionStateModel.resolve(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                             now: now, calendar: calendar)
                    XCTAssertEqual(state.strict != nil, on[index])
                    let expected = (index + 1..<minutes).first { on[$0] != on[index] }.map { start.addingTimeInterval(Double($0 * 60)) }
                    // In the early start it also steps at the start, where "strict from" becomes "strict until".
                    if state.strictComingOn, let starts = state.strict?.startedAt {
                        XCTAssertTrue(starts > now)
                        // Up to the early start, plus the repeated hour when the clocks go back mid-way.
                        XCTAssertTrue(starts.timeIntervalSince(now) <= Double((TightenPlan.earlyStartMinutes + 60) * 60))
                        XCTAssertEqual(state.nextChange, expected.map { min($0, starts) } ?? starts)
                    } else {
                        XCTAssertEqual(state.nextChange, expected)
                    }
                }
            }
        }
    }

    // MARK: Timeline and reading files

    func testTimelineStepsThroughEachChange() {
        let calendar = utc()
        let file = TightenFile(strict: callsOnlyNights())
        let entries = ProtectionStateModel.timeline(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                    from: date("2026-11-19T20:00:00Z"), calendar: calendar)
        XCTAssertEqual(entries.map(\.date), [date("2026-11-19T20:00:00Z"), date("2026-11-19T21:45:00Z"),
                                             date("2026-11-19T22:00:00Z"), date("2026-11-20T06:00:00Z")])
        XCTAssertEqual(entries.map(\.state.strictness), [.locked, .callsOnly, .callsOnly, .locked])
        XCTAssertEqual(entries.map(\.state.strictComingOn), [false, true, false, false])
        // The next change after that is tomorrow's early start, past the 24-hour horizon, so it stops.
        XCTAssertEqual(entries.last?.state.nextChange, date("2026-11-20T21:45:00Z"))
    }

    func testTimelineIsCappedAndEndsWhenNothingChanges() {
        let entries = ProtectionStateModel.timeline(lockdown: locked(), tighten: .missing, screenTimeAllowed: true,
                                                    from: date("2026-11-19T20:00:00Z"), calendar: utc())
        XCTAssertEqual(entries.count, 1)
        let file = TightenFile(strict: callsOnlyNights())
        let capped = ProtectionStateModel.timeline(lockdown: locked(), tighten: .contents(file), screenTimeAllowed: true,
                                                   from: date("2026-11-19T20:00:00Z"), horizon: 10 * 24 * 3600, limit: 3,
                                                   calendar: utc())
        XCTAssertEqual(capped.count, 3)
    }

    func testAWidgetUsesTheLastRecordedScreenTimeAccess() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("screen-time-access-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = date("2026-11-20T02:00:00Z")
        try JSONEncoder().encode(LockdownState(appCount: 1, locked: true)).write(to: directory.appendingPathComponent(LockdownState.fileName))
        let recordURL = directory.appendingPathComponent(ScreenTimeAccessRecord.fileName)
        let read = { (allowed: Bool?) in ProtectionStateModel.read(directory: directory, screenTimeAllowed: allowed, now: now, calendar: self.utc()) }
        // Never recorded: the files are trusted.
        XCTAssertTrue(read(nil).lockdownOn)
        // Recorded as withdrawn: a widget says so.
        try ScreenTimeAccessRecord(allowed: false, changedAt: now).encoded().write(to: recordURL)
        XCTAssertEqual(read(nil).attention, .screenTimeOff)
        XCTAssertEqual(read(nil).headline(time: time), "Screen Time is off.")
        XCTAssertEqual(ProtectionStateModel.timeline(directory: directory, screenTimeAllowed: nil, from: now, calendar: utc()).first?.state.attention,
                       .screenTimeOff)
        // With nothing saved as on, a withdrawal changes nothing: there was nothing to drop.
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("screen-time-access-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        try ScreenTimeAccessRecord(allowed: false, changedAt: now).encoded().write(to: empty.appendingPathComponent(ScreenTimeAccessRecord.fileName))
        XCTAssertEqual(ProtectionStateModel.read(directory: empty, screenTimeAllowed: nil, now: now, calendar: utc()), ProtectionState())
        // A caller that can ask iOS wins over the record.
        XCTAssertTrue(read(true).lockdownOn)
        XCTAssertNil(read(true).attention)
        // Recorded as allowed, or unreadable: the files are trusted.
        try ScreenTimeAccessRecord(allowed: true, changedAt: now).encoded().write(to: recordURL)
        XCTAssertTrue(read(nil).lockdownOn)
        try Data("{".utf8).write(to: recordURL)
        XCTAssertTrue(read(nil).lockdownOn)
        XCTAssertNil(read(nil).attention)
    }

    func testTheAccessRecordIsWrittenOnlyWhenItChanges() throws {
        let allowed = try ScreenTimeAccessRecord(allowed: true, changedAt: date("2026-11-20T02:00:00Z")).encoded()
        XCTAssertTrue(ScreenTimeAccessRecord.needsWrite(existing: nil, allowed: true))
        XCTAssertTrue(ScreenTimeAccessRecord.needsWrite(existing: Data("x".utf8), allowed: true))
        XCTAssertFalse(ScreenTimeAccessRecord.needsWrite(existing: allowed, allowed: true))
        XCTAssertTrue(ScreenTimeAccessRecord.needsWrite(existing: allowed, allowed: false))
        XCTAssertNil(ScreenTimeAccessRecord.lastSeen(fileData: allowed))
        XCTAssertEqual(ScreenTimeAccessRecord.lastSeen(fileData: try ScreenTimeAccessRecord(allowed: false, changedAt: date("2026-11-20T02:00:00Z")).encoded()), false)
        XCTAssertNil(ScreenTimeAccessRecord.lastSeen(fileData: nil))
    }

    func testReadsTheAppGroupFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("protection-state-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = date("2026-11-20T02:00:00Z")
        // Nothing there: off.
        XCTAssertEqual(ProtectionStateModel.read(directory: directory, screenTimeAllowed: true, now: now, calendar: utc()), ProtectionState())
        // Written as ScreenTimeLockdown.persist writes it: a plain JSONEncoder, lockedAt included.
        try JSONEncoder().encode(LockdownState(appCount: 1, locked: true, lockedAt: date("2026-11-19T08:00:00Z")))
            .write(to: directory.appendingPathComponent(LockdownState.fileName))
        try TightenFile.encode(TightenFile(strict: callsOnlyNights())).write(to: directory.appendingPathComponent(TightenFile.fileName))
        let state = ProtectionStateModel.read(directory: directory, screenTimeAllowed: nil, now: now, calendar: utc())
        XCTAssertEqual(state.strictness, .callsOnly)
        XCTAssertTrue(state.lockdownOn)
        // The deletion window, written as AppDeletionShield writes it.
        let window = AppDeletionWindow.opening(at: now, lifted: ["still.lockdown"])
        let deletionURL = directory.appendingPathComponent(AppDeletionWindow.fileName)
        try window.encoded().write(to: deletionURL)
        XCTAssertEqual(ProtectionStateModel.read(directory: directory, screenTimeAllowed: nil, now: now, calendar: utc()).appDeletionOpenUntil,
                       window.openUntil)
        try FileManager.default.removeItem(at: deletionURL)
        // The timeline reads the same files the same way: its first entry is `read`.
        let entries = ProtectionStateModel.timeline(directory: directory, screenTimeAllowed: nil, from: now, calendar: utc())
        XCTAssertEqual(entries.first?.state, state)
        XCTAssertEqual(entries.map(\.date), [now, date("2026-11-20T06:00:00Z"), date("2026-11-20T21:45:00Z"), date("2026-11-20T22:00:00Z")])
        try Data("not json".utf8).write(to: directory.appendingPathComponent(TightenFile.fileName))
        let broken = ProtectionStateModel.read(directory: directory, screenTimeAllowed: nil, now: now, calendar: utc())
        XCTAssertEqual(broken.attention, .cantRead)
        XCTAssertEqual(broken.strictness, .locked)
        XCTAssertEqual(ProtectionStateModel.timeline(directory: directory, screenTimeAllowed: nil, from: now, calendar: utc()).first?.state, broken)
        // An unreadable lockdown.json is flagged too.
        try Data("{".utf8).write(to: directory.appendingPathComponent(LockdownState.fileName))
        XCTAssertEqual(ProtectionStateModel.read(directory: directory, screenTimeAllowed: nil, now: now, calendar: utc()).attention, .cantRead)
        // Reading never writes: the folder holds exactly what the test put there.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(),
                       [LockdownState.fileName, TightenFile.fileName].sorted())
    }

    func testStrictnessOrder() {
        // Calls only covers every other set, and every all-app set covers X and Instagram. Browsers and
        // all but essentials shield different things; the order puts every app above the web.
        let scope = { (preset: TightenPreset) in TightenScope.preset(preset, mediaApps: [self.x], browserApps: ["ff"], allowed: []) }
        for preset in TightenPreset.allCases { XCTAssertTrue(scope(.callsOnly).covers(scope(preset))) }
        XCTAssertTrue(scope(.allApps).covers(scope(.media)))
        XCTAssertTrue(ProtectionState.Strictness.off < .locked)
        XCTAssertTrue(ProtectionState.Strictness(.callsOnly) > ProtectionState.Strictness(.allApps))
        XCTAssertEqual(ProtectionState.Strictness.allCases.sorted(), ProtectionState.Strictness.allCases)
    }

    func testRoundTripsThroughJSON() throws {
        let state = ProtectionState(strictness: .callsOnly, lockdownOn: true,
                                    strict: .init(set: .callsOnly, startedAt: date("2026-11-19T22:00:00Z"), endsAt: date("2026-11-20T06:00:00Z")),
                                    until: date("2026-11-20T06:00:00Z"), nextChange: date("2026-11-20T06:00:00Z"))
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(ProtectionState.self, from: data), state)
        // Strict hours that never end, with every optional field set.
        let full = ProtectionState(strictness: .callsOnly, lockdownOn: true, strictHoursSet: true,
                                   tighten: .init(set: .media, startedAt: date("2026-11-19T20:00:00Z"), endsAt: date("2026-11-19T21:00:00Z")),
                                   strict: .init(set: .callsOnly, startedAt: nil, endsAt: nil), strictComingOn: true,
                                   nextStrictStart: date("2026-11-20T22:00:00Z"), appDeletionOpenUntil: date("2026-11-19T20:30:00Z"),
                                   attention: .screenTimeOff, until: nil, nextChange: date("2026-11-19T20:30:00Z"))
        XCTAssertEqual(try JSONDecoder().decode(ProtectionState.self, from: JSONEncoder().encode(full)), full)
    }

    func testStrictnessIsStoredByName() throws {
        let data = try JSONEncoder().encode(ProtectionState(strictness: .allApps))
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"allApps\""))
    }

    func testAStateFromAnotherVersionStillDecodesAndNeverReadsAsLess() throws {
        let decode = { (json: String) in try JSONDecoder().decode(ProtectionState.self, from: Data(json.utf8)) }
        // A required field missing: decodes, flagged unknown, and so on.
        let missing = try decode(#"{"strictness":"locked","lockdownOn":true}"#)
        XCTAssertEqual(missing.strictness, .locked)
        XCTAssertTrue(missing.lockdownOn)
        XCTAssertEqual(missing.attention, .cantRead)
        XCTAssertFalse(missing.isKnown)
        XCTAssertTrue(missing.isOn)
        // A level or set this version doesn't know.
        let unknownLevel = try decode(#"{"strictness":"nightOnly","lockdownOn":true,"strictHoursSet":false}"#)
        XCTAssertEqual(unknownLevel.attention, .cantRead)
        XCTAssertTrue(unknownLevel.isOn)
        let unknownSet = try decode(#"{"strictness":"media","lockdownOn":true,"strictHoursSet":false,"tighten":{"set":"newSet","endsAt":0}}"#)
        XCTAssertNil(unknownSet.tighten)
        XCTAssertEqual(unknownSet.attention, .cantRead)
        // Extra fields and explicit nulls are fine.
        let extra = try decode(#"{"strictness":"off","lockdownOn":false,"strictHoursSet":false,"until":null,"somethingNew":1}"#)
        XCTAssertNil(extra.attention)
        XCTAssertFalse(extra.isOn)
        // A malformed optional, a required field sent as null, an unknown attention, the old integer level.
        for json in [#"{"strictness":"off","lockdownOn":false,"strictHoursSet":false,"until":"tomorrow"}"#,
                     #"{"strictness":"locked","lockdownOn":null,"strictHoursSet":false}"#,
                     #"{"strictness":"off","lockdownOn":false,"strictHoursSet":false,"attention":"somethingNew"}"#,
                     #"{"strictness":2,"lockdownOn":true,"strictHoursSet":false}"#] {
            let state = try decode(json)
            XCTAssertEqual(state.attention, .cantRead)
            XCTAssertTrue(state.isOn)
        }
        // Screen Time being off says more than "can't read", so it's kept.
        let off = try decode(#"{"strictness":"off","attention":"screenTimeOff"}"#)
        XCTAssertEqual(off.attention, .screenTimeOff)
    }
}
