import XCTest
@testable import StillCore

final class LookBackTests: XCTestCase {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Australia/Sydney")!
        return c
    }()
    /// Wednesday 18 November 2026, 21:00 in Sydney.
    lazy var now: Date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 18, hour: 21))!
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }
    let all = Set(LookBackEvent.Kind.allCases)

    func testPeriodIsTheLastSevenCalendarDaysIncludingToday() {
        let period = LookBack.lastSevenDays(now: now, calendar: calendar)
        XCTAssertEqual(period.start, at(12, 0))
        XCTAssertEqual(period.end, now)
    }

    func testPointEventsAreCountedOnlyInsideThePeriod() {
        var ledger = LookBackLedger()
        ledger.record(.keyUse, at: at(11, 23, 59))   // before the period
        ledger.record(.keyUse, at: at(12, 0))         // first moment of the period
        ledger.record(.keyUse, at: at(18, 20))
        let summary = LookBack.summary(ledger: ledger, counted: all, shieldsPerDay: [:], now: now, calendar: calendar)
        XCTAssertEqual(summary.keyUses, 2)
    }

    func testKindsThisBuildDoesntRecordReadNotCountedYetNeverZero() {
        let summary = LookBack.summary(ledger: LookBackLedger(), counted: [.keyUse, .gap],
                                       shieldsPerDay: nil, mediaRelocks: nil, now: now, calendar: calendar)
        XCTAssertNil(summary.shieldsShown)
        XCTAssertNil(summary.tightenSessions)
        XCTAssertNil(summary.strictHoursApplied)
        XCTAssertNil(summary.mediaGateLocks)
        XCTAssertEqual(summary.keyUses, 0)
        let rows = Dictionary(uniqueKeysWithValues: summary.rows.map { ($0.label, $0.value) })
        XCTAssertEqual(rows["shields shown"], "not counted yet")
        XCTAssertEqual(rows["tightened"], "not counted yet")
        XCTAssertEqual(rows["strict hours applied"], "not counted yet")
        XCTAssertEqual(rows["media apps locked again"], "not counted yet")
        XCTAssertEqual(rows["key used"], "0")
        XCTAssertEqual(rows["gaps found"], "0")
    }

    func testScreenTimeOffWhileLockedIsTimedBetweenLooks() throws {
        var ledger = LookBackLedger()
        // Off while the lock-down is off isn't a tamper.
        ledger.observeScreenTimeAccess(allowed: false, locked: false, at: at(17, 9))
        XCTAssertTrue(ledger.events.isEmpty)
        // Off while locked starts one interval, however often it's seen.
        ledger.observeScreenTimeAccess(allowed: false, locked: true, at: at(18, 10))
        ledger.observeScreenTimeAccess(allowed: false, locked: true, at: at(18, 11))
        XCTAssertEqual(ledger.events.count, 1)
        // Still off: it runs until now.
        var summary = LookBack.summary(ledger: ledger, counted: all, shieldsPerDay: [:], now: now, calendar: calendar)
        XCTAssertEqual(summary.screenTimeOff, 1)
        XCTAssertEqual(summary.screenTimeOffTime, 11 * 3600)
        // Seen back on: it ends there.
        ledger.observeScreenTimeAccess(allowed: true, locked: true, at: at(18, 12, 30))
        summary = LookBack.summary(ledger: ledger, counted: all, shieldsPerDay: [:], now: now, calendar: calendar)
        XCTAssertEqual(summary.screenTimeOffTime, 2.5 * 3600)
        XCTAssertEqual(summary.rows.first { $0.label == "Screen Time off while locked" }?.value, "1 · 2 h 30 min off in all")
        // A second time is a second interval; releasing the lock-down ends one too.
        ledger.observeScreenTimeAccess(allowed: false, locked: true, at: at(18, 14))
        ledger.observeScreenTimeAccess(allowed: false, locked: false, at: at(18, 15))
        summary = LookBack.summary(ledger: ledger, counted: all, shieldsPerDay: [:], now: now, calendar: calendar)
        XCTAssertEqual(summary.screenTimeOff, 2)
        XCTAssertEqual(summary.screenTimeOffTime, 3.5 * 3600)
        // A build that doesn't count it says so.
        XCTAssertEqual(LookBack.summary(ledger: ledger, counted: [.keyUse], shieldsPerDay: nil, now: now, calendar: calendar)
            .rows.first { $0.label == "Screen Time off while locked" }?.value, "not counted yet")
        // It survives the file.
        XCTAssertEqual(try LookBackLedger.decode(ledger.encoded()), ledger)
    }

    func testARunningScreenTimeOffSurvivesPruneAndTheCapAndCountsAcrossThePeriodEdge() {
        var ledger = LookBackLedger()
        // Started 40 days ago and never seen back: older than keepFor, but still running.
        ledger.observeScreenTimeAccess(allowed: false, locked: true, at: now.addingTimeInterval(-40 * 86400))
        for minute in 0..<LookBackLedger.maxEvents { ledger.record(.keyUse, at: now.addingTimeInterval(Double(-minute * 60))) }
        ledger.prune(now: now)
        XCTAssertEqual(ledger.events.filter { $0.kind == .screenTimeOff && $0.end == nil }.count, 1)
        XCTAssertEqual(ledger.events.count, LookBackLedger.maxEvents)
        // Only its time inside the 7 days counts, and it counts once.
        let summary = LookBack.summary(ledger: ledger, counted: all, shieldsPerDay: [:], now: now, calendar: calendar)
        XCTAssertEqual(summary.screenTimeOff, 1)
        XCTAssertEqual(summary.screenTimeOffTime, now.timeIntervalSince(at(12, 0)))
    }

    func testGapsOpenAndCloseBetweenChecksAndOnlyTheirTimeInThePeriodCounts() {
        var ledger = LookBackLedger()
        ledger.observeGaps(open: ["passcode"], at: at(10, 12))        // started before the period
        ledger.observeGaps(open: ["passcode", "key"], at: at(12, 6))  // key opens; passcode still open
        ledger.observeGaps(open: ["key"], at: at(12, 7))              // passcode closes at 07:00 on the 12th
        ledger.observeGaps(open: [], at: at(12, 7, 30))               // key closes after 90 minutes
        XCTAssertEqual(ledger.events.filter { $0.kind == .gap }.count, 2)
        let summary = LookBack.summary(ledger: ledger, counted: all, shieldsPerDay: nil, now: now, calendar: calendar)
        XCTAssertEqual(summary.gaps, 2)
        // passcode: 00:00–07:00 inside the period (7 h); key: 06:00–07:30 (1 h 30 min).
        XCTAssertEqual(summary.gapTime, 8.5 * 3600)
        XCTAssertEqual(summary.rows.first { $0.label == "gaps found" }?.value, "2 · 8 h 30 min open in all")
    }

    func testAGapStillOpenRunsUntilNow() {
        var ledger = LookBackLedger()
        ledger.observeGaps(open: ["websiteFilter"], at: at(18, 20))
        let summary = LookBack.summary(ledger: ledger, counted: all, shieldsPerDay: nil, now: now, calendar: calendar)
        XCTAssertEqual(summary.gaps, 1)
        XCTAssertEqual(summary.gapTime, 3600)
    }

    func testTheSameOpenItemSeenTwiceIsOneGap() {
        var ledger = LookBackLedger()
        ledger.observeGaps(open: ["key"], at: at(13, 9))
        ledger.observeGaps(open: ["key"], at: at(13, 10))
        XCTAssertEqual(ledger.events.count, 1)
    }

    func testMediaRelocksComeFromTheMonitorsLogInsideThePeriod() {
        let relocks = [at(11, 23), at(12, 1), at(18, 20)]
        XCTAssertEqual(LookBack.summary(ledger: LookBackLedger(), counted: all, shieldsPerDay: nil, mediaRelocks: relocks, now: now, calendar: calendar).mediaGateLocks, 2)
        let none = LookBack.summary(ledger: LookBackLedger(), counted: all, shieldsPerDay: nil, mediaRelocks: [], now: now, calendar: calendar)
        XCTAssertEqual(none.rows.first { $0.label == "media apps locked again" }?.value, "0")
    }

    func testTightenTimeAddsUpAndAFinishedSessionOutsideThePeriodIsIgnored() {
        var ledger = LookBackLedger()
        ledger.recordInterval(.tighten, from: at(5, 20), to: at(5, 22))
        ledger.recordInterval(.tighten, from: at(14, 20), to: at(14, 21, 15))
        ledger.recordInterval(.tighten, from: at(18, 20, 30), to: nil) // still on
        let summary = LookBack.summary(ledger: ledger, counted: all, shieldsPerDay: nil, now: now, calendar: calendar)
        XCTAssertEqual(summary.tightenSessions, 2)
        XCTAssertEqual(summary.tightenTime, 75 * 60 + 30 * 60)
        XCTAssertEqual(summary.rows.first { $0.label == "tightened" }?.value, "2 · 1 h 45 min in all")
    }

    func testShieldsComeFromPerDayCountsInsideThePeriod() {
        let perDay = ["2026-11-11": 9, "2026-11-12": 3, "2026-11-18": 4, "not-a-date": 7, "2026-11-19": 5, "2026-11-15": -2]
        XCTAssertEqual(LookBack.summary(ledger: LookBackLedger(), counted: all, shieldsPerDay: perDay, now: now, calendar: calendar).shieldsShown, 7)
    }

    func testPruneDropsOldFinishedEventsButKeepsARunningGap() {
        var ledger = LookBackLedger()
        ledger.record(.keyUse, at: now.addingTimeInterval(-40 * 86400))
        ledger.recordInterval(.tighten, from: now.addingTimeInterval(-40 * 86400), to: now.addingTimeInterval(-39 * 86400))
        ledger.observeGaps(open: ["key"], at: now.addingTimeInterval(-40 * 86400))
        ledger.record(.keyUse, at: now.addingTimeInterval(-86400))
        ledger.prune(now: now)
        XCTAssertEqual(ledger.events.map(\.kind), [.gap, .keyUse])
    }

    func testTheLedgerIsCappedNewestKept() {
        var ledger = LookBackLedger()
        for minute in 0..<(LookBackLedger.maxEvents + 10) { ledger.record(.keyUse, at: now.addingTimeInterval(Double(minute) * 60)) }
        XCTAssertEqual(ledger.events.count, LookBackLedger.maxEvents)
        XCTAssertEqual(ledger.events.first?.start, now.addingTimeInterval(600))
    }

    func testRoundTripsThroughJSONAndHoldsNoIdentifiers() throws {
        var ledger = LookBackLedger()
        ledger.record(.keyUse, at: now)
        ledger.observeGaps(open: ["passcode"], at: now)
        let data = try ledger.encoded()
        XCTAssertEqual(try LookBackLedger.decode(data), ledger)
        let keys = Set((try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]).keys)
        XCTAssertEqual(keys, ["events"])
        let eventKeys = Set(((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["events"] as? [[String: Any]] ?? []).flatMap(\.keys))
        XCTAssertTrue(eventKeys.isSubset(of: ["kind", "start", "end", "item"]))
    }

    func testDurations() {
        XCTAssertEqual(LookBack.duration(59), "under a minute")
        XCTAssertEqual(LookBack.duration(45 * 60), "45 min")
        XCTAssertEqual(LookBack.duration(2 * 3600), "2 h")
        XCTAssertEqual(LookBack.duration(80 * 60 + 59), "1 h 20 min")
    }

    func testCopyHasNoStreaksScoresOrComparisons() {
        var ledger = LookBackLedger()
        ledger.record(.keyUse, at: now)
        let rows = LookBack.summary(ledger: ledger, counted: all, shieldsPerDay: ["2026-11-18": 1], now: now, calendar: calendar).rows
        XCTAssertEqual(rows.count, 7)
        let text = rows.map { $0.label + " " + $0.value }.joined(separator: " ").lowercased()
        for word in ["streak", "score", "best", "worst", "better", "worse", "than last", "%", "!", "great", "well done"] {
            XCTAssertFalse(text.contains(word), word)
        }
    }

    func testAnUnreadableItemKeepsItsGapRunningAndStartsNone() {
        var ledger = LookBackLedger()
        ledger.observeGaps(open: ["key"], at: at(13, 9))
        ledger.observeGaps(open: [], unreadable: ["key", "passcode"], at: at(13, 10)) // can't read: not closed
        XCTAssertEqual(ledger.events.count, 1)
        XCTAssertNil(ledger.events[0].end)
        ledger.observeGaps(open: [], at: at(13, 11))                                     // seen closed
        XCTAssertEqual(ledger.events[0].end, at(13, 11))
    }

    func testTheCapNeverDropsARunningGap() {
        var ledger = LookBackLedger()
        ledger.observeGaps(open: ["key"], at: at(12, 1))
        for minute in 0..<(LookBackLedger.maxEvents + 5) { ledger.record(.keyUse, at: at(13, 0).addingTimeInterval(Double(minute) * 60)) }
        XCTAssertEqual(ledger.events.count, LookBackLedger.maxEvents)
        XCTAssertEqual(ledger.events.first?.kind, .gap)
        XCTAssertEqual(ledger.events.first?.start, at(12, 1))
    }

    func testARunningTightenEndsAtItsLongestRun() {
        var ledger = LookBackLedger()
        ledger.recordInterval(.tighten, from: at(14, 20), to: nil)   // its end was never recorded
        ledger.observeGaps(open: ["key"], at: at(14, 20))              // a gap has no ceiling
        ledger.prune(now: now)
        XCTAssertEqual(ledger.events.first { $0.kind == .tighten }?.end, at(14, 20).addingTimeInterval(36 * 3600))
        XCTAssertNil(ledger.events.first { $0.kind == .gap }?.end)
    }

    func testShieldDayKeysAreGregorianWhateverThePhonesCalendar() {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = calendar.timeZone
        let perDay = ["2026-11-12": 3, "2026-11-18": 4]
        XCTAssertEqual(LookBack.summary(ledger: LookBackLedger(), counted: all, shieldsPerDay: perDay, now: now, calendar: buddhist).shieldsShown, 7)
    }

    func testSevenDaysAcrossTheDaylightSavingChange() {
        // Sydney moves its clocks from 02:00 to 03:00 on Sunday 4 October 2026.
        let october = { (day: Int, hour: Int) in self.calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour))! }
        let later = october(7, 21)
        XCTAssertEqual(LookBack.lastSevenDays(now: later, calendar: calendar).start, october(1, 0))
        var ledger = LookBackLedger()
        ledger.observeGaps(open: ["key"], at: october(3, 23))
        ledger.observeGaps(open: [], at: october(4, 4))   // 5 hours on the clock, 4 hours of real time
        let summary = LookBack.summary(ledger: ledger, counted: all, shieldsPerDay: nil, now: later, calendar: calendar)
        XCTAssertEqual(summary.gapTime, 4 * 3600)
    }

    func testAChangeOfTimeZoneMovesThePeriodNotTheEvents() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        var ledger = LookBackLedger()
        ledger.record(.keyUse, at: at(12, 5))  // 05:00 on the 12th in Sydney is 18:00 on the 11th in UTC
        XCTAssertEqual(LookBack.summary(ledger: ledger, counted: all, shieldsPerDay: nil, now: now, calendar: calendar).keyUses, 1)
        XCTAssertEqual(LookBack.summary(ledger: ledger, counted: all, shieldsPerDay: nil, now: now, calendar: utc).keyUses, 0)
    }

    // MARK: F4: tighten sessions and strict hours, from tighten.json

    func testTightenSessionsFollowTheFile() {
        var ledger = LookBackLedger()
        ledger.observeTighten(session: DateInterval(start: at(14, 20), end: at(14, 21)), strictWindow: nil, at: at(14, 20))
        ledger.observeTighten(session: DateInterval(start: at(14, 20), end: at(14, 23)), strictWindow: nil, at: at(14, 20, 30)) // added to: same start
        XCTAssertEqual(ledger.events.count, 1)
        XCTAssertEqual(ledger.events[0].end, at(14, 23))
        ledger.observeTighten(session: nil, strictWindow: nil, at: at(14, 22))                    // ended early with the key
        XCTAssertEqual(ledger.events[0].end, at(14, 22))
        ledger.observeTighten(session: DateInterval(start: at(16, 8), end: at(16, 9)), strictWindow: nil, at: at(16, 8))
        ledger.observeTighten(session: DateInterval(start: at(16, 8), end: at(16, 9)), strictWindow: nil, at: at(16, 10)) // ran out; file not cleared yet
        XCTAssertEqual(ledger.events.map(\.end), [at(14, 22), at(16, 9)])
        let summary = LookBack.summary(ledger: ledger, counted: all, shieldsPerDay: nil, now: now, calendar: calendar)
        XCTAssertEqual(summary.tightenSessions, 2)
        XCTAssertEqual(summary.rows.first { $0.label == "tightened" }?.value, "2 · 3 h in all")
    }

    func testAReplacementSessionEndsTheOldOneNow() {
        var ledger = LookBackLedger()
        ledger.observeTighten(session: DateInterval(start: at(14, 20), end: at(15, 6)), strictWindow: nil, at: at(14, 20))
        ledger.observeTighten(session: DateInterval(start: at(14, 22), end: at(15, 6)), strictWindow: nil, at: at(14, 22))
        XCTAssertEqual(ledger.events.map(\.end), [at(14, 22), at(15, 6)])
    }

    func strictNights(_ ledger: LookBackLedger, now: Date? = nil, calendar: Calendar? = nil) -> Int? {
        LookBack.summary(ledger: ledger, counted: all, shieldsPerDay: nil, now: now ?? self.now, calendar: calendar ?? self.calendar).strictHoursApplied
    }

    func testStrictHoursFollowTheSettingOncePerNight() {
        var ledger = LookBackLedger()
        ledger.observeTighten(session: nil, strictWindow: (startMinute: 22 * 60, endMinute: 6 * 60), at: at(13, 12))
        ledger.observeTighten(session: nil, strictWindow: (startMinute: 22 * 60, endMinute: 6 * 60), at: at(14, 9)) // unchanged: same interval
        XCTAssertEqual(ledger.events.count, 1)
        XCTAssertEqual(strictNights(ledger), 5)          // the nights of the 13th to the 17th; the 18th's starts after now
        // Changed during the 15th's window: that night is still one night.
        ledger.observeTighten(session: nil, strictWindow: (startMinute: 21 * 60, endMinute: 6 * 60), at: at(15, 23))
        XCTAssertEqual(strictNights(ledger), 5)
        ledger.observeTighten(session: nil, strictWindow: nil, at: at(18, 20, 30))
        XCTAssertEqual(strictNights(ledger), 5)
        XCTAssertEqual(ledger.events.filter { $0.end == nil }.count, 0)
    }

    func testStrictHoursSavedInsideTheWindowCountThatNight() {
        var ledger = LookBackLedger()
        ledger.observeTighten(session: nil, strictWindow: (startMinute: 22 * 60, endMinute: 6 * 60), at: at(16, 23))
        XCTAssertEqual(strictNights(ledger), 2)          // the 16th (joined at 23:00) and the 17th
    }

    func testADaytimeWindowAndAWindowWhoseNightBeganBeforeThePeriod() {
        var ledger = LookBackLedger()
        ledger.observeTighten(session: nil, strictWindow: (startMinute: 9 * 60, endMinute: 17 * 60), at: at(1, 0))
        XCTAssertEqual(strictNights(ledger), 7)          // 09:00–17:00 on the 12th to the 18th
        var night = LookBackLedger()
        night.observeTighten(session: nil, strictWindow: (startMinute: 22 * 60, endMinute: 6 * 60), at: at(1, 0))
        XCTAssertEqual(strictNights(night), 7)           // the 11th's window runs until 06:00 on the 12th, inside the period, so
                                                          // it applied in these 7 days; then the 12th to the 17th
    }

    func testStrictHoursAcrossDaylightSaving() {
        // Sydney skips 02:00–03:00 on 4 October 2026. A 02:30–04:00 window still happens once that night.
        let october = { (day: Int, hour: Int) in self.calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour))! }
        var ledger = LookBackLedger()
        ledger.observeTighten(session: nil, strictWindow: (startMinute: 150, endMinute: 240), at: october(1, 0))
        XCTAssertEqual(strictNights(ledger, now: october(7, 21)), 7)
    }

    func testObservingTheSameFileAgainChangesNothing() {
        var ledger = LookBackLedger()
        let session = DateInterval(start: at(18, 19), end: at(18, 23))
        ledger.observeTighten(session: session, strictWindow: (startMinute: 22 * 60, endMinute: 6 * 60), at: at(18, 19))
        let before = ledger
        ledger.observeTighten(session: session, strictWindow: (startMinute: 22 * 60, endMinute: 6 * 60), at: at(18, 20))
        XCTAssertEqual(ledger, before)
    }

    // MARK: Media re-locks, written by the monitor

    func testARelockIsOnlyOpenToShielded() {
        XCTAssertTrue(MediaRelockLog.isRelock(hasMediaApps: true, mediaWasShielded: false, gateShields: true))
        XCTAssertFalse(MediaRelockLog.isRelock(hasMediaApps: true, mediaWasShielded: true, gateShields: true))   // already locked
        XCTAssertFalse(MediaRelockLog.isRelock(hasMediaApps: false, mediaWasShielded: false, gateShields: true)) // no media apps
        XCTAssertFalse(MediaRelockLog.isRelock(hasMediaApps: true, mediaWasShielded: false, gateShields: false)) // gate open
    }

    func testTheRelockLogPrunesSortsAndCaps() throws {
        let old = now.addingTimeInterval(-40 * 86400)
        var log = MediaRelockLog.appending(now, to: [old, now.addingTimeInterval(-60)], now: now)
        XCTAssertEqual(log, [now.addingTimeInterval(-60), now])
        for second in 0..<(MediaRelockLog.maxEntries + 3) { log = MediaRelockLog.appending(now.addingTimeInterval(Double(second)), to: log, now: now) }
        XCTAssertEqual(log.count, MediaRelockLog.maxEntries)
        XCTAssertEqual(log.last, now.addingTimeInterval(Double(MediaRelockLog.maxEntries + 2)))
        XCTAssertEqual(try MediaRelockLog.decode(MediaRelockLog.encode(log)), log)
    }
}
