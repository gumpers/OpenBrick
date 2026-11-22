import XCTest
@testable import StillCore

/// The Live Activity's rules (docs/LOCK-SCREEN.md, "The overnight Live Activity", "Tighten now").
final class PresenceActivityPlanTests: XCTestCase {
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    private func hours(_ h: Double) -> TimeInterval { h * 60 * 60 }
    private typealias Plan = PresenceActivityPlan
    private typealias Window = PresenceActivityPlan.Window

    private let night = Window(start: ISO8601DateFormatter().date(from: "2026-11-19T22:30:00Z")!,
                               end: ISO8601DateFormatter().date(from: "2026-11-20T06:00:00Z")!)
    private var tomorrowNight: Window { Window(start: night.start.addingTimeInterval(hours(24)), end: night.end.addingTimeInterval(hours(24))) }

    private func strictContent(_ window: Window, quiet: Bool = true) -> PresenceActivity {
        PresenceActivity(kind: .strict, windowStart: window.start, windowEnd: window.end, quietLine: quiet)
    }
    private func observed(_ id: String, _ phase: Plan.Observed.Phase, from start: Date, _ content: PresenceActivity) -> Plan.Observed {
        Plan.Observed(id: id, phase: phase, activityStart: start, content: content)
    }
    private func record(_ content: PresenceActivity) -> Plan.Record {
        Plan.Record(kind: content.kind, windowStart: content.windowStart, windowEnd: content.windowEnd)
    }

    // MARK: Scheduling strict hours

    func testOpeningTheAppByDaySchedulesTonight() {
        let plan = Plan.plan(now: date("2026-11-19T09:00:00Z"), enabled: true, strict: nil, nextStrict: night, tighten: nil,
                             observed: [], records: [])
        XCTAssertEqual(plan.actions, [.schedule(strictContent(night), at: night.start)])
        XCTAssertEqual(plan.records, [record(strictContent(night))])
    }

    func testAlreadyScheduledIsLeftAlone() {
        let pending = observed("a", .pending, from: night.start, strictContent(night))
        let plan = Plan.plan(now: date("2026-11-19T12:00:00Z"), enabled: true, strict: nil, nextStrict: night, tighten: nil,
                             observed: [pending], records: [record(strictContent(night))])
        XCTAssertEqual(plan.actions, [])
    }

    func testChangedStrictHoursReplaceThePendingOne() {
        let old = observed("a", .pending, from: night.start, strictContent(night))
        let later = Window(start: night.start.addingTimeInterval(hours(1)), end: night.end)
        let plan = Plan.plan(now: date("2026-11-19T12:00:00Z"), enabled: true, strict: nil, nextStrict: later, tighten: nil,
                             observed: [old], records: [record(strictContent(night))])
        XCTAssertEqual(plan.actions, [.end(id: "a"), .schedule(strictContent(later), at: later.start)])
    }

    func testRemovingStrictHoursEndsThePendingOne() {
        let old = observed("a", .pending, from: night.start, strictContent(night))
        let plan = Plan.plan(now: date("2026-11-19T12:00:00Z"), enabled: true, strict: nil, nextStrict: nil, tighten: nil,
                             observed: [old], records: [])
        XCTAssertEqual(plan.actions, [.end(id: "a")])
    }

    // MARK: The 8- and 12-hour limits

    func testSpansUpTo7h50CarryTheQuietLineLongerOnesDont() {
        let short = Window(start: night.start, end: night.start.addingTimeInterval(hours(7) + 50 * 60))
        let exactlyEight = Window(start: night.start, end: night.start.addingTimeInterval(hours(8)))
        let ten = Window(start: night.start, end: night.start.addingTimeInterval(hours(10)))
        let thirteen = Window(start: night.start, end: night.start.addingTimeInterval(hours(13)))
        let now = date("2026-11-19T09:00:00Z")
        func scheduled(_ window: Window) -> [Plan.Action] {
            Plan.plan(now: now, enabled: true, strict: nil, nextStrict: window, tighten: nil, observed: [], records: []).actions
        }
        XCTAssertEqual(scheduled(short), [.schedule(strictContent(short, quiet: true), at: short.start)])
        XCTAssertEqual(scheduled(exactlyEight), [.schedule(strictContent(exactlyEight, quiet: false), at: exactlyEight.start)])
        XCTAssertEqual(scheduled(ten), [.schedule(strictContent(ten, quiet: false), at: ten.start)])
        // Over 12 hours: no activity; the widget carries it.
        XCTAssertEqual(scheduled(thirteen), [])
    }

    // MARK: During strict hours

    func testOpeningTheAppMidWindowStartsOneCountedFromNow() {
        // 10:30 pm – 6:00 am is 7 h 30 min; opened at 1:00 am, 5 h are left.
        let now = date("2026-11-20T01:00:00Z")
        let plan = Plan.plan(now: now, enabled: true, strict: night, nextStrict: tomorrowNight, tighten: nil, observed: [], records: [])
        XCTAssertEqual(plan.actions, [.start(strictContent(night)), .schedule(strictContent(tomorrowNight), at: tomorrowNight.start)])
    }

    func testAMidWindowStartOfALongWindowGetsTheQuietLineWhenWhatsLeftFits() {
        let long = Window(start: date("2026-11-19T21:00:00Z"), end: date("2026-11-20T07:00:00Z"))
        let plan = Plan.plan(now: date("2026-11-20T01:00:00Z"), enabled: true, strict: long, nextStrict: nil, tighten: nil, observed: [], records: [])
        XCTAssertEqual(plan.actions, [.start(PresenceActivity(kind: .strict, windowStart: long.start, windowEnd: long.end, quietLine: true))])
    }

    func testTheRunningOneIsKept() {
        let running = observed("a", .active, from: night.start, strictContent(night))
        let next = observed("b", .pending, from: tomorrowNight.start, strictContent(tomorrowNight))
        let plan = Plan.plan(now: date("2026-11-20T01:00:00Z"), enabled: true, strict: night, nextStrict: tomorrowNight, tighten: nil,
                             observed: [running, next], records: [record(strictContent(night)), record(strictContent(tomorrowNight))])
        XCTAssertEqual(plan.actions, [])
    }

    func testDismissedTonightIsNotRestarted() {
        // The app scheduled tonight's; it has gone (swiped away while the app wasn't running).
        let plan = Plan.plan(now: date("2026-11-20T01:00:00Z"), enabled: true, strict: night, nextStrict: nil, tighten: nil,
                             observed: [], records: [record(strictContent(night))])
        XCTAssertEqual(plan.actions, [])
        let swiped = observed("a", .dismissed, from: night.start, strictContent(night))
        XCTAssertEqual(Plan.plan(now: date("2026-11-20T01:00:00Z"), enabled: true, strict: night, nextStrict: nil, tighten: nil,
                                 observed: [swiped], records: [record(strictContent(night))]).actions, [])
    }

    func testAScheduledOneStillPendingAfterItsStartIsReplaced() {
        let stuck = observed("a", .pending, from: night.start, strictContent(night))
        let plan = Plan.plan(now: date("2026-11-20T01:00:00Z"), enabled: true, strict: night, nextStrict: nil, tighten: nil,
                             observed: [stuck], records: [record(strictContent(night))])
        XCTAssertEqual(plan.actions, [.end(id: "a"), .start(strictContent(night))])
    }

    func testOnesWhoseTimeHasPassedAreEnded() {
        let over = observed("a", .stale, from: night.start, strictContent(night))
        let plan = Plan.plan(now: date("2026-11-20T07:00:00Z"), enabled: true, strict: nil, nextStrict: tomorrowNight, tighten: nil,
                             observed: [over], records: [record(strictContent(night))])
        XCTAssertEqual(plan.actions, [.end(id: "a"), .schedule(strictContent(tomorrowNight), at: tomorrowNight.start)])
    }

    // MARK: Tighten now

    func testATightenStartsOne() {
        let now = date("2026-11-19T14:40:00Z")
        let tighten = Window(start: now, end: date("2026-11-19T15:40:00Z"))
        let plan = Plan.plan(now: now, enabled: true, strict: nil, nextStrict: nil, tighten: tighten, observed: [], records: [])
        XCTAssertEqual(plan.actions, [.start(PresenceActivity(kind: .tightened, windowStart: tighten.start, windowEnd: tighten.end, quietLine: true))])
    }

    func testTightenMoreUpdatesWhileTheSpanFromTheActivitysStartFits() {
        let start = date("2026-11-19T14:40:00Z")
        let first = PresenceActivity(kind: .tightened, windowStart: start, windowEnd: date("2026-11-19T15:40:00Z"), quietLine: true)
        let running = observed("a", .active, from: start, first)
        let more = Window(start: start, end: date("2026-11-19T18:40:00Z"))
        let plan = Plan.plan(now: date("2026-11-19T15:00:00Z"), enabled: true, strict: nil, nextStrict: nil, tighten: more,
                             observed: [running], records: [record(first)])
        var updated = first; updated.windowEnd = more.end
        XCTAssertEqual(plan.actions, [.update(id: "a", updated)])
    }

    func testTightenMorePastTheLimitReplacesItWithOneCountedFromNow() {
        let start = date("2026-11-19T08:00:00Z")
        let first = PresenceActivity(kind: .tightened, windowStart: start, windowEnd: date("2026-11-19T12:00:00Z"), quietLine: true)
        let running = observed("a", .active, from: start, first)
        // At 11:00, tighten until 17:00: 9 h from the activity's start, 6 h from now.
        let more = Window(start: start, end: date("2026-11-19T17:00:00Z"))
        let plan = Plan.plan(now: date("2026-11-19T11:00:00Z"), enabled: true, strict: nil, nextStrict: nil, tighten: more,
                             observed: [running], records: [record(first)])
        XCTAssertEqual(plan.actions, [.end(id: "a"), .start(PresenceActivity(kind: .tightened, windowStart: start, windowEnd: more.end, quietLine: true))])
    }

    func testATightenOver12HoursGetsNone() {
        let now = date("2026-11-19T08:00:00Z")
        let long = Window(start: now, end: date("2026-11-20T06:00:00Z"))
        XCTAssertEqual(Plan.plan(now: now, enabled: true, strict: nil, nextStrict: nil, tighten: long, observed: [], records: []).actions, [])
    }

    func testADismissedTightenStaysDismissedAfterTightenMore() {
        let start = date("2026-11-19T14:40:00Z")
        let first = PresenceActivity(kind: .tightened, windowStart: start, windowEnd: date("2026-11-19T15:40:00Z"), quietLine: true)
        let more = Window(start: start, end: date("2026-11-19T16:40:00Z"))
        let plan = Plan.plan(now: date("2026-11-19T15:00:00Z"), enabled: true, strict: nil, nextStrict: nil, tighten: more,
                             observed: [], records: [record(first)])
        XCTAssertEqual(plan.actions, [])
    }

    // MARK: Overlap

    func testATightenEndingWithinStrictHoursLeavesTheStrictOne() {
        let running = observed("a", .active, from: night.start, strictContent(night))
        let tighten = Window(start: date("2026-11-20T01:00:00Z"), end: date("2026-11-20T02:00:00Z"))
        let plan = Plan.plan(now: date("2026-11-20T01:00:00Z"), enabled: true, strict: night, nextStrict: nil, tighten: tighten,
                             observed: [running], records: [record(strictContent(night))])
        XCTAssertEqual(plan.actions, [])
    }

    func testATightenOutlastingStrictHoursReplacesTheStrictOne() {
        // Strict 10:30 pm – 6:00 am; at 5:00 am, tighten until 9:00 am. The strict activity started
        // at 10:30 pm, so an update would be ended at 6:30 am while the tighten is still on.
        let running = observed("a", .active, from: night.start, strictContent(night))
        let now = date("2026-11-20T05:00:00Z")
        let tighten = Window(start: now, end: date("2026-11-20T09:00:00Z"))
        let plan = Plan.plan(now: now, enabled: true, strict: night, nextStrict: nil, tighten: tighten,
                             observed: [running], records: [record(strictContent(night))])
        XCTAssertEqual(plan.actions, [.end(id: "a"), .start(PresenceActivity(kind: .tightened, windowStart: now, windowEnd: tighten.end, quietLine: true))])
    }

    func testWhenStrictHoursTakeOverATightenItsActivityGoes() {
        // A tighten from 9:30 pm to 11:00 pm; tonight's strict activity started by itself at 10:30.
        let tightenContent = PresenceActivity(kind: .tightened, windowStart: date("2026-11-19T21:30:00Z"), windowEnd: date("2026-11-19T23:00:00Z"), quietLine: true)
        let tightened = observed("t", .active, from: tightenContent.windowStart, tightenContent)
        let strictOne = observed("s", .active, from: night.start, strictContent(night))
        let tighten = Window(start: tightenContent.windowStart, end: tightenContent.windowEnd)
        let plan = Plan.plan(now: date("2026-11-19T22:40:00Z"), enabled: true, strict: night, nextStrict: nil, tighten: tighten,
                             observed: [tightened, strictOne], records: [record(tightenContent), record(strictContent(night))])
        XCTAssertEqual(plan.actions, [.end(id: "t")])
    }

    // MARK: Off

    func testTurnedOffEndsEverythingAndSchedulesNothing() {
        let running = observed("a", .active, from: night.start, strictContent(night))
        let next = observed("b", .pending, from: tomorrowNight.start, strictContent(tomorrowNight))
        let plan = Plan.plan(now: date("2026-11-20T01:00:00Z"), enabled: false, strict: night, nextStrict: tomorrowNight, tighten: nil,
                             observed: [running, next], records: [])
        XCTAssertEqual(plan.actions, [.end(id: "a"), .end(id: "b")])
    }

    func testRecordsAreKeptForADayAfterTheirEnd() {
        let old = record(strictContent(night))
        let plan = Plan.plan(now: night.end.addingTimeInterval(hours(25)), enabled: true, strict: nil, nextStrict: nil, tighten: nil,
                             observed: [], records: [old])
        XCTAssertEqual(plan.records, [])
    }

    // MARK: Words

    func testWords() {
        let clock: (Date) -> String = { date in
            let formatter = DateFormatter(); formatter.timeZone = TimeZone(identifier: "UTC"); formatter.dateFormat = "HH:mm"
            return formatter.string(from: date)
        }
        let strict = strictContent(night)
        XCTAssertEqual(strict.headline, "strict hours")
        XCTAssertEqual(strict.range(time: clock), "22:30 – 06:00")
        XCTAssertEqual(strict.lockScreenLine(time: clock), "the wall's up till 06:00.")
        XCTAssertEqual(strict.expandedLine, "ending early needs your key.")
        XCTAssertEqual(strict.staleHeadline, "strict hours are over.")
        XCTAssertEqual(strict.accessibilityLabel(stale: false, time: clock), "openbrick, strict hours, 22:30 to 06:00. the wall's up till 06:00.")
        XCTAssertEqual(strict.accessibilityLabel(stale: true, time: clock), "openbrick, strict hours are over. 22:30 to 06:00.")
        let long = strictContent(night, quiet: false)
        XCTAssertNil(long.lockScreenLine(time: clock))
        XCTAssertNil(long.expandedLine)
        let tightened = PresenceActivity(kind: .tightened, windowStart: night.start, windowEnd: night.end, quietLine: true)
        XCTAssertEqual(tightened.lockScreenLine(time: clock), "ending early needs your key.")
        XCTAssertEqual(tightened.staleHeadline, "the tighten is over.")
    }
    // MARK: Reading W2's model

    private func utc() -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private let scope = TightenScope(apps: ["x"])
    private func reader(locked: Bool = true, session: TightenSession? = nil, strict: StrictHours?, lockdown: ProtectionFile<LockdownState>? = nil,
                        screenTimeAllowed: Bool? = nil) -> (Date) -> ProtectionState {
        { now in
            ProtectionStateModel.resolve(lockdown: lockdown ?? .contents(LockdownState(locked: locked)),
                                         tighten: .contents(TightenFile(session: session, strict: strict)),
                                         screenTimeAllowed: screenTimeAllowed, now: now, calendar: self.utc())
        }
    }
    private var tenToSix: StrictHours { StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: scope) }

    func testWindowsByDayGiveTonight() {
        let w = Plan.windows(now: date("2026-11-19T12:00:00Z"), read: reader(strict: tenToSix))
        XCTAssertNil(w?.strict); XCTAssertNil(w?.tighten)
        XCTAssertEqual(w?.nextStrict, Window(start: date("2026-11-19T22:00:00Z"), end: date("2026-11-20T06:00:00Z")))
    }

    func testWindowsInsideTheEarlyStartWaitForTheScheduledStart() {
        let w = Plan.windows(now: date("2026-11-19T21:50:00Z"), read: reader(strict: tenToSix))
        XCTAssertNil(w?.strict)
        XCTAssertEqual(w?.nextStrict, Window(start: date("2026-11-19T22:00:00Z"), end: date("2026-11-20T06:00:00Z")))
    }

    func testWindowsDuringStrictHoursGiveTonightAndTomorrow() {
        let w = Plan.windows(now: date("2026-11-20T01:00:00Z"), read: reader(strict: tenToSix))
        XCTAssertEqual(w?.strict, Window(start: date("2026-11-19T22:00:00Z"), end: date("2026-11-20T06:00:00Z")))
        XCTAssertEqual(w?.nextStrict, Window(start: date("2026-11-20T22:00:00Z"), end: date("2026-11-21T06:00:00Z")))
    }

    func testWindowsIncludeATighten() {
        let session = TightenSession(scope: scope, startedAt: date("2026-11-19T14:40:00Z"), endsAt: date("2026-11-19T15:40:00Z"))
        let w = Plan.windows(now: date("2026-11-19T15:00:00Z"), read: reader(session: session, strict: nil))
        XCTAssertEqual(w?.tighten, Window(start: session.startedAt, end: session.endsAt))
        XCTAssertNil(w?.nextStrict)
    }

    func testStrictHoursThatNeverGoOffGetNoWindow() {
        let always = StrictHours(startMinute: 6 * 60 + 10, endMinute: 6 * 60, scope: scope)
        let w = Plan.windows(now: date("2026-11-19T12:00:00Z"), read: reader(strict: always))
        XCTAssertNil(w?.strict); XCTAssertNil(w?.nextStrict)
    }

    func testScreenTimeOffEndsEverythingAndUnknownChangesNothing() {
        let off = Plan.windows(now: date("2026-11-20T01:00:00Z"), read: reader(strict: tenToSix, screenTimeAllowed: false))
        XCTAssertNotNil(off)
        XCTAssertNil(off?.strict); XCTAssertNil(off?.nextStrict); XCTAssertNil(off?.tighten)
        XCTAssertNil(Plan.windows(now: date("2026-11-20T01:00:00Z"), read: reader(strict: tenToSix, lockdown: .unreadable)))
    }
    // MARK: Ends the app made never count as dismissals

    func testStrictHoursRemovedAndPutBackTheSameNightStartAgain() {
        let running = observed("a", .active, from: night.start, strictContent(night))
        let removed = Plan.plan(now: date("2026-11-19T23:00:00Z"), enabled: true, strict: nil, nextStrict: nil, tighten: nil,
                                observed: [running], records: [record(strictContent(night))])
        XCTAssertEqual(removed.actions, [.end(id: "a")])
        XCTAssertEqual(removed.records, [])
        let back = Plan.plan(now: date("2026-11-19T23:10:00Z"), enabled: true, strict: night, nextStrict: nil, tighten: nil,
                             observed: [], records: removed.records)
        XCTAssertEqual(back.actions, [.start(strictContent(night))])
    }

    func testATightenEndedEarlyHandsBackToStrictHours() {
        let running = observed("a", .active, from: night.start, strictContent(night))
        let at5 = date("2026-11-20T05:00:00Z")
        let tighten = Window(start: at5, end: date("2026-11-20T09:00:00Z"))
        let replaced = Plan.plan(now: at5, enabled: true, strict: night, nextStrict: nil, tighten: tighten,
                                 observed: [running], records: [record(strictContent(night))])
        let tightenContent = PresenceActivity(kind: .tightened, windowStart: at5, windowEnd: tighten.end, quietLine: true)
        XCTAssertEqual(replaced.actions, [.end(id: "a"), .start(tightenContent)])
        // At 05:30 the tighten is ended early with the key; strict hours lead again.
        let tightened = observed("t", .active, from: at5, tightenContent)
        let after = Plan.plan(now: date("2026-11-20T05:30:00Z"), enabled: true, strict: night, nextStrict: nil, tighten: nil,
                              observed: [tightened], records: replaced.records)
        XCTAssertEqual(after.actions, [.end(id: "t"), .start(strictContent(night))])
    }

    func testTurnedOffAndOnAgainStartsAgain() {
        let running = observed("a", .active, from: night.start, strictContent(night))
        let off = Plan.plan(now: date("2026-11-19T23:00:00Z"), enabled: false, strict: night, nextStrict: nil, tighten: nil,
                            observed: [running], records: [record(strictContent(night))])
        XCTAssertEqual(off.records, [])
        let on = Plan.plan(now: date("2026-11-19T23:05:00Z"), enabled: true, strict: night, nextStrict: nil, tighten: nil,
                           observed: [], records: off.records)
        XCTAssertEqual(on.actions, [.start(strictContent(night))])
    }

    func testAPendingOneJustPastItsStartIsLeftForAMinute() {
        let pending = observed("a", .pending, from: night.start, strictContent(night))
        let justAfter = Plan.plan(now: night.start.addingTimeInterval(30), enabled: true, strict: night, nextStrict: nil, tighten: nil,
                                  observed: [pending], records: [record(strictContent(night))])
        XCTAssertEqual(justAfter.actions, [])
    }

    func testAnUnknownReadAheadChangesNothing() {
        // Tonight is in force; tomorrow's read can't be decoded.
        let now = date("2026-11-20T01:00:00Z")
        let read: (Date) -> ProtectionState = { at in
            at == now ? self.reader(strict: self.tenToSix)(at) : self.reader(strict: self.tenToSix, lockdown: .unreadable)(at)
        }
        XCTAssertNil(Plan.windows(now: now, read: read))
    }
}
