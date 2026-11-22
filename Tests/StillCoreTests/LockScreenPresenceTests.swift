import XCTest
@testable import StillCore

final class LockScreenPresenceTests: XCTestCase {
    private func utc() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    /// "06:00" style, so the words are checked without depending on a locale.
    private func clock(_ date: Date) -> String {
        let parts = utc().dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private let scope = TightenScope(apps: ["x"])
    private var night: StrictHours { StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: scope) }

    /// The state W2's model reads from these files at `now`, as the widget sees it (Screen Time not known).
    private func state(locked: Bool = false, session: TightenSession? = nil, strict: StrictHours? = nil,
                       screenTimeAllowed: Bool? = nil, at now: String) -> ProtectionState {
        ProtectionStateModel.resolve(lockdown: .contents(LockdownState(locked: locked)),
                                     tighten: .contents(TightenFile(session: session, strict: strict)),
                                     screenTimeAllowed: screenTimeAllowed, now: date(now), calendar: utc())
    }

    private func presence(locked: Bool = false, session: TightenSession? = nil, strict: StrictHours? = nil,
                          screenTimeAllowed: Bool? = nil, at now: String) -> LockScreenPresence {
        LockScreenPresence.resolve(state(locked: locked, session: session, strict: strict, screenTimeAllowed: screenTimeAllowed, at: now),
                                   at: date(now))
    }

    // MARK: Unknown and Screen Time

    func testAFileThatCantBeReadIsUnknownWithNoArt() {
        let now = date("2026-11-19T12:00:00Z")
        for (lockdown, tighten) in [(ProtectionFile<LockdownState>.unreadable, ProtectionFile<TightenFile>.missing),
                                    (.contents(LockdownState(locked: true)), .unreadable)] {
            let read = ProtectionStateModel.resolve(lockdown: lockdown, tighten: tighten, screenTimeAllowed: nil, now: now, calendar: utc())
            let shown = LockScreenPresence.resolve(read, at: now)
            XCTAssertEqual(shown, LockScreenPresence.unknown)
            XCTAssertNil(shown.sky)
            XCTAssertNil(shown.wall)
            XCTAssertEqual(shown.headline(time: clock), "openbrick")
            XCTAssertEqual(shown.detail(time: clock), "can’t read it. tap to check")
            XCTAssertEqual(shown.accessibilityLabel(time: clock), "openbrick. can’t read what’s on. tap to check.")
        }
        // Unknown's art differs from both on and off.
        let locked = presence(locked: true, at: "2026-11-19T12:00:00Z"), off = presence(at: "2026-11-19T12:00:00Z")
        XCTAssertTrue(LockScreenPresence.unknown.sky != locked.sky && LockScreenPresence.unknown.sky != off.sky)
    }

    func testScreenTimeOffSeenByTheAppIsNeverShownAsOn() {
        let shown = presence(locked: true, strict: night, screenTimeAllowed: false, at: "2026-11-20T01:00:00Z")
        XCTAssertEqual(shown.kind, .screenTimeOff)
        XCTAssertEqual(shown.headline(time: clock), "Screen Time is off")
        XCTAssertEqual(shown.detail(time: clock), "allow it to relock")
        XCTAssertEqual(shown.wall, .broken)
    }

    // MARK: Off, on, strict

    func testOffOnAndStrictByTheClock() {
        let off = presence(at: "2026-11-19T12:00:00Z")
        XCTAssertEqual(off.kind, .off)
        XCTAssertEqual(off.sky, .grey)
        XCTAssertEqual(off.headline(time: clock), "protection is off")
        XCTAssertEqual(off.detail(time: clock), "tap to turn it on")
        XCTAssertEqual(off.inline(time: clock), "protection off")

        let afternoon = presence(locked: true, strict: night, at: "2026-11-19T14:00:00Z")
        XCTAssertEqual(afternoon.kind, .locked)
        XCTAssertEqual(afternoon.sky, .day)
        XCTAssertEqual(afternoon.headline(time: clock), "all locked")
        XCTAssertEqual(afternoon.detail(time: clock), "strict at 22:00")

        let late = presence(locked: true, strict: night, at: "2026-11-20T01:12:00Z")
        XCTAssertEqual(late.kind, .strict)
        XCTAssertEqual(late.sky, .night)
        XCTAssertEqual(late.wall, .complete)
        XCTAssertEqual(late.since, date("2026-11-19T22:00:00Z"))
        XCTAssertEqual(late.until, date("2026-11-20T06:00:00Z"))
        XCTAssertEqual(late.headline(time: clock), "strict until 06:00")
        XCTAssertEqual(late.detail(time: clock), "only your key loosens it")
        XCTAssertEqual(late.inline(time: clock), "strict until 06:00")
        XCTAssertEqual(late.accessibilityLabel(time: clock), "openbrick, strict until 06:00. only your key loosens it.")
    }

    /// Strict hours show from their scheduled start (never early, so the widget never leads the
    /// shields before the monitor's start wake), and the end shown is the wall-clock end (shields
    /// may drop up to `endToleranceMinutes` before it).
    func testStrictWaitsForScheduledStartAndShowsUntilWallClockEnd() {
        let early = TightenPlan.earlyStartMinutes
        XCTAssertEqual(early, 15)
        XCTAssertEqual(presence(locked: true, strict: night, at: "2026-11-19T21:44:00Z").kind, .locked)
        let earlyLocked = presence(locked: true, strict: night, at: "2026-11-19T21:46:00Z")
        XCTAssertEqual(earlyLocked.kind, .locked)
        XCTAssertEqual(earlyLocked.detail(time: clock), "strict at 22:00")
        let earlyUnprotected = presence(locked: false, strict: night, at: "2026-11-19T21:50:00Z")
        XCTAssertEqual(earlyUnprotected.kind, .strictLater)
        XCTAssertEqual(earlyUnprotected.headline(time: clock), "strict from 22:00")
        XCTAssertEqual(presence(locked: true, strict: night, at: "2026-11-19T22:00:00Z").kind, .strict)
        let nearEnd = presence(locked: true, strict: night, at: "2026-11-20T05:57:00Z")
        XCTAssertEqual(nearEnd.kind, .strict)
        XCTAssertEqual(nearEnd.until, date("2026-11-20T06:00:00Z"))
        XCTAssertTrue(TightenPlan.endToleranceMinutes <= 5)
        XCTAssertEqual(presence(locked: true, strict: night, at: "2026-11-20T06:00:00Z").kind, .locked)
    }

    func testStrictHoursSetButNotOnIsNotOff() {
        let day = presence(locked: false, strict: night, at: "2026-11-19T12:00:00Z")
        XCTAssertEqual(day.kind, .strictLater)
        XCTAssertEqual(day.headline(time: clock), "strict from 22:00")
        // Nothing is shielded yet; only deleting apps is blocked, so it doesn't say the key loosens it.
        XCTAssertEqual(day.detail(time: clock), "deleting apps is blocked")
    }

    func testAWindowThatHasEndedByTheDateIsGone() {
        // Read at 15:00, drawn at 16:00: the tighten ended at 15:40.
        let session = TightenSession(scope: scope, startedAt: date("2026-11-19T14:40:00Z"), endsAt: date("2026-11-19T15:40:00Z"))
        let read = state(locked: true, session: session, at: "2026-11-19T15:00:00Z")
        XCTAssertEqual(LockScreenPresence.resolve(read, at: date("2026-11-19T15:00:00Z")).kind, .tightened)
        XCTAssertEqual(LockScreenPresence.resolve(read, at: date("2026-11-19T16:00:00Z")).kind, .locked)
        // Strict hours read at 05:00 and drawn at 07:00 are over too.
        let night = state(locked: true, strict: self.night, at: "2026-11-20T05:00:00Z")
        XCTAssertEqual(LockScreenPresence.resolve(night, at: date("2026-11-20T07:00:00Z")).kind, .locked)
    }

    func testStrictHoursThatNeverGoOffSayAllDay() {
        // 06:10 to 06:00: the 10-minute gap is shorter than the early start, so they're always on.
        let always = StrictHours(startMinute: 6 * 60 + 10, endMinute: 6 * 60, scope: scope)
        let shown = presence(locked: true, strict: always, at: "2026-11-19T12:00:00Z")
        XCTAssertEqual(shown.kind, .strict)
        XCTAssertNil(shown.until)
        XCTAssertEqual(shown.headline(time: clock), "strict all day")

        // A tighten ends; strict hours that never go off don't, so they keep the name.
        let session = TightenSession(scope: scope, startedAt: date("2026-11-19T11:00:00Z"), endsAt: date("2026-11-19T20:00:00Z"))
        let both = presence(locked: true, session: session, strict: always, at: "2026-11-19T12:00:00Z")
        XCTAssertEqual(both.kind, .strict)
        XCTAssertEqual(both.wall, .tightened)
        XCTAssertNil(both.until)
    }

    // MARK: Tighten

    func testATightenShowsUntilItEnds() {
        let session = TightenSession(scope: scope, startedAt: date("2026-11-19T14:40:00Z"), endsAt: date("2026-11-19T15:40:00Z"))
        let during = presence(session: session, at: "2026-11-19T15:00:00Z")
        XCTAssertEqual(during.kind, .tightened)
        XCTAssertEqual(during.sky, .gold)
        XCTAssertEqual(during.wall, .tightened)
        XCTAssertEqual(during.since, session.startedAt)
        XCTAssertEqual(during.headline(time: clock), "tightened until 15:40")
        XCTAssertEqual(during.detail(time: clock), "free to add, key to end")
        XCTAssertEqual(presence(session: session, at: "2026-11-19T15:40:00Z").kind, .off)
    }

    func testOverlapNamesTheLaterEndStrictOnATieAndNightWinsTheSky() {
        let longer = TightenSession(scope: scope, startedAt: date("2026-11-19T23:00:00Z"), endsAt: date("2026-11-20T07:00:00Z"))
        let a = presence(locked: true, session: longer, strict: night, at: "2026-11-20T01:00:00Z")
        XCTAssertEqual(a.kind, .tightened)
        XCTAssertEqual(a.sky, .night)
        XCTAssertEqual(a.wall, .tightened)
        XCTAssertEqual(a.headline(time: clock), "tightened until 07:00")

        let shorter = TightenSession(scope: scope, startedAt: date("2026-11-19T23:00:00Z"), endsAt: date("2026-11-20T00:00:00Z"))
        let b = presence(locked: true, session: shorter, strict: night, at: "2026-11-19T23:30:00Z")
        XCTAssertEqual(b.kind, .strict)
        XCTAssertEqual(b.wall, .tightened)
        XCTAssertEqual(b.headline(time: clock), "strict until 06:00")

        let tie = TightenSession(scope: scope, startedAt: date("2026-11-19T23:00:00Z"), endsAt: date("2026-11-20T06:00:00Z"))
        XCTAssertEqual(presence(locked: true, session: tie, strict: night, at: "2026-11-20T01:00:00Z").kind, .strict)
    }

    /// Whatever is in force, the state named is the one that ends last, and its time is that end.
    func testTheNamedWindowIsTheOneThatEndsLast() {
        let calendar = utc()
        for start in stride(from: 0, to: 24 * 60, by: 90) {
            for length in [15, 240, 600] {
                let strict = StrictHours(startMinute: start, endMinute: (start + length) % (24 * 60), scope: scope)
                for offset in stride(from: 0, to: 24 * 60, by: 53) {
                    let now = date("2026-11-19T00:00:00Z").addingTimeInterval(TimeInterval(offset * 60))
                    let session = TightenSession(scope: scope, startedAt: now, endsAt: now.addingTimeInterval(TimeInterval((offset % 300 + 15) * 60)))
                    let read = ProtectionStateModel.resolve(lockdown: .contents(LockdownState(locked: true)),
                                                            tighten: .contents(TightenFile(session: session, strict: strict)),
                                                            screenTimeAllowed: nil, now: now, calendar: calendar)
                    let shown = LockScreenPresence.resolve(read, at: now)
                    // An independent oracle, from the wall clock alone: strict hours are in force from
                    // their scheduled start (never the early start) until their end.
                    let into = ((offset - start) % (24 * 60) + 24 * 60) % (24 * 60)
                    let strictEnd: Date? = into < length ? now.addingTimeInterval(TimeInterval((length - into) * 60)) : nil
                    let tightenLast = strictEnd.map { session.endsAt > $0 } ?? true
                    XCTAssertEqual(shown.kind, tightenLast ? .tightened : .strict)
                    XCTAssertEqual(shown.until, tightenLast ? session.endsAt : strictEnd)
                    XCTAssertEqual(shown.sky, strictEnd != nil ? .night : .gold)
                }
            }
        }
    }

    // MARK: Timeline

    func testTimelineHasAnEntryAtEveryChange() {
        let now = date("2026-11-19T14:40:00Z")
        let session = TightenSession(scope: scope, startedAt: now, endsAt: date("2026-11-19T15:40:00Z"))
        let entries = ProtectionStateModel.timeline(lockdown: .contents(LockdownState(locked: true)),
                                                    tighten: .contents(TightenFile(session: session, strict: night)),
                                                    screenTimeAllowed: nil, from: now, calendar: utc())
        let shown = LockScreenPresence.timeline(entries)
        XCTAssertEqual(shown.map(\.date), [now, date("2026-11-19T15:40:00Z"), date("2026-11-19T22:00:00Z"), date("2026-11-20T06:00:00Z")])
        XCTAssertEqual(shown.map { $0.presence.headline(time: clock) }, ["tightened until 15:40", "all locked", "strict until 06:00", "all locked"])
    }

    func testATightenEndingExactlyAtTheStrictStartHandsOverWithNoGap() {
        let session = TightenSession(scope: scope, startedAt: date("2026-11-19T21:00:00Z"), endsAt: date("2026-11-19T22:00:00Z"))
        let entries = ProtectionStateModel.timeline(lockdown: .contents(LockdownState(locked: true)),
                                                    tighten: .contents(TightenFile(session: session, strict: night)),
                                                    screenTimeAllowed: nil, from: date("2026-11-19T21:30:00Z"), calendar: utc())
        let shown = LockScreenPresence.timeline(entries)
        XCTAssertEqual(Array(shown.map(\.date).prefix(3)), [date("2026-11-19T21:30:00Z"), date("2026-11-19T22:00:00Z"), date("2026-11-20T06:00:00Z")])
        XCTAssertEqual(Array(shown.map(\.presence.kind).prefix(3)), [.tightened, .strict, .locked])
        XCTAssertEqual(shown[0].presence.sky, .gold)
        XCTAssertEqual(shown[1].presence.sky, .night)
    }

    func testATimelineCutByItsLimitInsideAnEarlyStartStillGetsTheStart() {
        let entries = ProtectionStateModel.timeline(lockdown: .contents(LockdownState(locked: true)),
                                                    tighten: .contents(TightenFile(strict: night)),
                                                    screenTimeAllowed: nil, from: date("2026-11-19T12:00:00Z"), limit: 2, calendar: utc())
        XCTAssertEqual(entries.map(\.date), [date("2026-11-19T12:00:00Z"), date("2026-11-19T21:45:00Z")])
        let shown = LockScreenPresence.timeline(entries)
        XCTAssertEqual(shown.map(\.date), [date("2026-11-19T12:00:00Z"), date("2026-11-19T22:00:00Z")])
        XCTAssertEqual(shown.map(\.presence.kind), [.locked, .strict])
    }

    func testScreenTimeOffInsideAnEarlyStartAddsNoStrictEntry() {
        let entries = ProtectionStateModel.timeline(lockdown: .contents(LockdownState(locked: true)),
                                                    tighten: .contents(TightenFile(strict: night)),
                                                    screenTimeAllowed: false, from: date("2026-11-19T21:50:00Z"), calendar: utc())
        let shown = LockScreenPresence.timeline(entries)
        XCTAssertFalse(shown.isEmpty)
        XCTAssertTrue(shown.allSatisfy { $0.presence.kind == .screenTimeOff })
    }

    func testTimelineInsideEarlyStartFlipsAtScheduledStart() {
        // Already inside the 15-minute early-start window, with a tighten ending at 21:55.
        let now = date("2026-11-19T21:50:00Z")
        let endingEarly = TightenSession(scope: scope, startedAt: date("2026-11-19T21:00:00Z"), endsAt: date("2026-11-19T21:55:00Z"))
        let entries = ProtectionStateModel.timeline(lockdown: .contents(LockdownState(locked: true)),
                                                    tighten: .contents(TightenFile(session: endingEarly, strict: night)),
                                                    screenTimeAllowed: nil, from: now, calendar: utc())
        let shown = LockScreenPresence.timeline(entries)
        // The 24-hour horizon reaches the next night's early start too, so its scheduled start is in.
        XCTAssertEqual(shown.map(\.date), [now, date("2026-11-19T21:55:00Z"), date("2026-11-19T22:00:00Z"), date("2026-11-20T06:00:00Z"), date("2026-11-20T22:00:00Z")])
        XCTAssertEqual(shown.map(\.presence.kind), [.tightened, .locked, .strict, .locked, .strict])

        // Overlapping tighten into strict hours: flips to night at 22:00, drops extra brick course at 23:00.
        let overlapping = TightenSession(scope: scope, startedAt: date("2026-11-19T21:00:00Z"), endsAt: date("2026-11-19T23:00:00Z"))
        let overlapEntries = ProtectionStateModel.timeline(lockdown: .contents(LockdownState(locked: true)),
                                                           tighten: .contents(TightenFile(session: overlapping, strict: night)),
                                                           screenTimeAllowed: nil, from: now, calendar: utc())
        let overlapShown = LockScreenPresence.timeline(overlapEntries)
        XCTAssertEqual(overlapShown.map(\.date), [now, date("2026-11-19T22:00:00Z"), date("2026-11-19T23:00:00Z"), date("2026-11-20T06:00:00Z"), date("2026-11-20T22:00:00Z")])
        XCTAssertEqual(overlapShown.map(\.presence.sky), [.gold, .night, .night, .day, .night])
        XCTAssertEqual(overlapShown.map(\.presence.wall), [.tightened, .tightened, .complete, .complete, .complete])
    }

    func testTimelineFollowsClocksForwardAndBack() {
        var london = Calendar(identifier: .gregorian)
        london.timeZone = TimeZone(identifier: "Europe/London")!

        // Clocks go back on 25 Oct 2026: 22:00-01:30 ends at 00:30Z (01:30 BST), then returns in the repeated 01:00 GMT hour.
        let autumn = StrictHours(startMinute: 22 * 60, endMinute: 1 * 60 + 30, scope: scope)
        let backEntries = ProtectionStateModel.timeline(lockdown: .contents(LockdownState(locked: true)),
                                                        tighten: .contents(TightenFile(strict: autumn)),
                                                        screenTimeAllowed: nil, from: date("2026-10-25T00:00:00Z"),
                                                        horizon: 3 * 60 * 60, calendar: london)
        let back = LockScreenPresence.timeline(backEntries)
        XCTAssertEqual(back.map(\.presence.kind), [.strict, .locked, .strict, .locked])

        // Clocks go forward on 29 Mar 2026: 22:00-06:00 ends at 05:00Z (06:00 BST).
        let springEntries = ProtectionStateModel.timeline(lockdown: .contents(LockdownState(locked: true)),
                                                          tighten: .contents(TightenFile(strict: night)),
                                                          screenTimeAllowed: nil, from: date("2026-03-28T21:00:00Z"),
                                                          horizon: 12 * 60 * 60, calendar: london)
        let spring = LockScreenPresence.timeline(springEntries)
        XCTAssertEqual(spring.map(\.date), [date("2026-03-28T21:00:00Z"), date("2026-03-28T22:00:00Z"), date("2026-03-29T05:00:00Z")])
        XCTAssertEqual(spring.map(\.presence.kind), [.locked, .strict, .locked])
    }

    func testTimelineForUnknownIsUnknown() {
        let entries = ProtectionStateModel.timeline(lockdown: .unreadable, tighten: .missing, screenTimeAllowed: nil,
                                                    from: date("2026-11-19T14:40:00Z"), calendar: utc())
        XCTAssertTrue(LockScreenPresence.timeline(entries).allSatisfy { $0.presence.kind == .unknown })
    }

    // MARK: Clock

    /// en_GB's 24-hour clock is the same on every ICU build, so this runs on Linux too.
    func testClockFollowsTheLocale() {
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(PresenceClock.time(date("2026-11-20T06:00:00Z"), locale: Locale(identifier: "en_GB"), timeZone: utc), "06:00")
        XCTAssertEqual(PresenceClock.time(date("2026-11-20T06:00:00Z"), locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "Australia/Sydney")!), "17:00")
    }

    #if canImport(Darwin)
    /// 12-hour locales: lowercase, with a plain space. Apple's ICU only; others differ in spacing.
    func testTwelveHourClockIsLowercase() {
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(PresenceClock.time(date("2026-11-20T06:00:00Z"), locale: Locale(identifier: "en_US"), timeZone: utc), "6:00 am")
        XCTAssertEqual(PresenceClock.time(date("2026-11-19T22:00:00Z"), locale: Locale(identifier: "en_AU"), timeZone: utc), "10:00 pm")
    }
    #endif
}
