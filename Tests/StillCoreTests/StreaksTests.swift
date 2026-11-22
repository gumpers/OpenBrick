import XCTest
@testable import StillCore

/// Smart streaks (docs/design/SMART-STREAKS.md): days, evidence, counts, spares, relapse, clock.
final class StreaksTests: XCTestCase {
    let london = TimeZone(identifier: "Europe/London")!
    let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    let newYork = TimeZone(identifier: "America/New_York")!

    func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0, _ tz: TimeZone? = nil) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz ?? london
        return c.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    /// A book with one streak, and a clock whose calendar and continuous clock run in step unless a
    /// test moves one of them on its own.
    struct Rig {
        var book: StreakBook
        let id = UUID()
        var boot = 1000.0
        var session = "a"
        var lastWall: Date
        init(_ subject: StreakSubject, at start: Date, tz: TimeZone, settings: StreakSettings = .defaults) {
            book = StreakBook(settings: settings)
            lastWall = start
            book.start(subject, at: RecoveryClockReading(wall: start, sinceBoot: boot, bootSession: session), timeZone: tz, id: id)
        }
        var reading: RecoveryClockReading { RecoveryClockReading(wall: lastWall, sinceBoot: boot, bootSession: session) }
        /// "i relapsed" now (by the rig's clocks), for today or an earlier day.
        @discardableResult
        mutating func relapse(on day: StreakDay? = nil, note: StreakRelapseNote? = nil, tz: TimeZone = TimeZone(identifier: "Europe/London")!) -> Bool {
            book.reportRelapse(id, on: day, note: note, at: reading, timeZone: tz)
        }
        @discardableResult
        mutating func answer(_ day: StreakDay, tz: TimeZone = TimeZone(identifier: "Europe/London")!) -> Bool {
            book.answerStillClean(id, day: day, at: reading, timeZone: tz)
        }
        /// Moves both clocks forward together, then settles.
        @discardableResult
        mutating func advance(to wall: Date, tz: TimeZone, evidence: @escaping (StreakDay) -> StreakDayEvidence? = { _ in .init(seen: true) }) -> [StreakSettleEvent] {
            boot += wall.timeIntervalSince(lastWall)
            return read(wall: wall, tz: tz, evidence: evidence)
        }
        /// One reading with the calendar at `wall` and the continuous clock wherever `boot` is.
        @discardableResult
        mutating func read(wall: Date, tz: TimeZone, evidence: @escaping (StreakDay) -> StreakDayEvidence? = { _ in .init(seen: true) }) -> [StreakSettleEvent] {
            lastWall = wall
            return book.settle(at: RecoveryClockReading(wall: wall, sinceBoot: boot, bootSession: session), timeZone: tz) { _, d, _ in evidence(d) }
        }
        var streak: Streak { book.streak(id)! }
        var start: StreakDay { streak.startDay }
        func state(_ day: StreakDay) -> StreakDayState? { streak.record(for: day)?.state }
    }

    // MARK: Days

    func testTheDayEndsAtFourAndOneAmBelongsToTheNightBefore() {
        let evening = StreakDay(containing: at(2026, 3, 2, 23), timeZone: london, boundaryHour: 4)
        let oneAm = StreakDay(containing: at(2026, 3, 3, 1), timeZone: london, boundaryHour: 4)
        let fiveAm = StreakDay(containing: at(2026, 3, 3, 5), timeZone: london, boundaryHour: 4)
        XCTAssertEqual(evening, oneAm)
        XCTAssertEqual(fiveAm, evening.next)
        XCTAssertEqual(evening.end(timeZone: london, boundaryHour: 4), at(2026, 3, 3, 4))
        // Midnight is one setting away.
        XCTAssertEqual(StreakDay(containing: at(2026, 3, 3, 1), timeZone: london, boundaryHour: 0), fiveAm)
        XCTAssertEqual(evening.weekdayName, "monday")
    }

    func testDaylightSavingDaysAreOneDayEach() {
        // UK clocks go forward on 29 March 2026 at 01:00: 4 am Saturday to 4 am Sunday is 23 hours.
        let day = StreakDay(containing: at(2026, 3, 28, 12), timeZone: london, boundaryHour: 4)
        let length = day.end(timeZone: london, boundaryHour: 4).timeIntervalSince(day.previous.end(timeZone: london, boundaryHour: 4))
        XCTAssertEqual(length, 23 * 3600)
        XCTAssertEqual(StreakDay(containing: at(2026, 3, 29, 3), timeZone: london, boundaryHour: 4), day)
    }

    func testTheDefaultsAreTheRecommendedAnswers() {
        let d = StreakSettings.defaults
        XCTAssertTrue(d.separateWall)
        XCTAssertEqual(d.look, .pip)
        XCTAssertEqual(d.dayBoundaryHour, 4)
        XCTAssertEqual(d.appLimitPassed, .breakStreak)
        XCTAssertEqual(d.unansweredNoSpare, .restart)
        XCTAssertFalse(d.autoTightenDefault)
        XCTAssertFalse(d.streakLineOnShield)
        XCTAssertFalse(d.streakLineOnLiveActivity)
    }

    // MARK: Settling from evidence

    func testCleanDaysLayThemselvesVerifiedWhenProtectionHeld() {
        var rig = Rig(.porn, at: at(2026, 3, 2, 10), tz: london)
        rig.advance(to: at(2026, 3, 5, 9), tz: london)
        XCTAssertEqual(rig.streak.current, 3)
        XCTAssertEqual(rig.streak.verifiedInCurrent, 3)
        XCTAssertEqual(rig.streak.totalClean, 3)
        XCTAssertNil(rig.streak.record(for: rig.book.today!))
        XCTAssertEqual(rig.book.today, rig.start.advanced(3))
    }

    func testUnseenDaysAndLongGapsAreSelfReported() {
        var rig = Rig(.site, at: at(2026, 3, 2, 10), tz: london)
        let start = rig.start
        rig.advance(to: at(2026, 3, 5, 9), tz: london) { d in
            if d == start { return nil }
            if d == start.next { return StreakDayEvidence(seen: true, protectionGap: 20 * 60) }
            return StreakDayEvidence(seen: true, protectionGap: 4 * 60)
        }
        XCTAssertEqual(rig.state(start), .selfReported)
        XCTAssertEqual(rig.state(start.next), .selfReported)
        XCTAssertEqual(rig.state(start.advanced(2)), .verified)
    }

    func testCustomHabitsAreOnTheirWordAndNeverAsked() {
        var rig = Rig(.custom(name: "vaping"), at: at(2026, 3, 2, 10), tz: london)
        let events = rig.advance(to: at(2026, 3, 4, 9), tz: london) { _ in
            StreakDayEvidence(seen: true, tamper: .init(screenTimeOff: 3600))
        }
        XCTAssertEqual(events, [])
        XCTAssertEqual(rig.state(rig.start), .selfReported)
        XCTAssertEqual(rig.streak.verifiedInCurrent, 0)
    }

    func testATamperSignalAsksOnceAndYesIsOnlySelfReported() {
        var rig = Rig(.porn, at: at(2026, 3, 2, 10), tz: london)
        let d = rig.start
        let events = rig.advance(to: at(2026, 3, 3, 9), tz: london) { _ in
            StreakDayEvidence(seen: true, tamper: .init(screenTimeOff: 2 * 3600))
        }
        XCTAssertEqual(events, [.askStillClean(streak: rig.id, day: d, because: .init(screenTimeOff: 7200))])
        XCTAssertEqual(StreakCopy.stillClean(.init(screenTimeOff: 7200)), "Screen Time was off for 2 h. still clean?")
        // A waiting day neither counts nor breaks the course.
        XCTAssertEqual(rig.streak.current, 0)
        XCTAssertEqual(rig.streak.totalClean, 0)
        XCTAssertTrue(rig.answer(d))
        XCTAssertEqual(rig.streak.current, 1)
        XCTAssertEqual(rig.state(d), .selfReported)
        // Answering again does nothing, and settling again doesn't ask again.
        XCTAssertFalse(rig.answer(d))
        XCTAssertEqual(rig.advance(to: at(2026, 3, 3, 10), tz: london), [])
    }

    func testAKeyLoosenAsksButIsNotARelapse() {
        var rig = Rig(.porn, at: at(2026, 3, 2, 10), tz: london)
        rig.advance(to: at(2026, 3, 3, 9), tz: london) { _ in StreakDayEvidence(seen: true, tamper: .init(keyLoosened: true)) }
        XCTAssertEqual(rig.state(rig.start), .needsYou)
    }

    func testPassingAnAppLimitBreaksTheStreakWithNoUndo() {
        var rig = Rig(.app(limitMinutes: 0), at: at(2026, 3, 2, 10), tz: london)
        rig.advance(to: at(2026, 3, 4, 9), tz: london)
        let d = rig.start.advanced(2)
        let events = rig.advance(to: at(2026, 3, 5, 9), tz: london) { _ in StreakDayEvidence(seen: true, limitReached: true) }
        XCTAssertEqual(events, [.limitPassed(streak: rig.id, day: d)])
        XCTAssertEqual(rig.state(d), .relapse)
        XCTAssertEqual(rig.streak.record(for: d)?.relapseSource, .appLimit)
        XCTAssertFalse(rig.answer(d))
        XCTAssertEqual(rig.streak.current, 0)
        XCTAssertEqual(rig.streak.longest, 2)
        XCTAssertEqual(rig.streak.totalClean, 2)
    }

    func testAskingFirstForAnAppLimitIsOneSettingAwayAndNoSpareCoversIt() {
        var settings = StreakSettings.defaults
        settings.appLimitPassed = .ask
        var rig = Rig(.doomscrolling(limitMinutes: 30), at: at(2026, 3, 1, 10), tz: london, settings: settings)
        rig.advance(to: at(2026, 3, 8, 9), tz: london)
        XCTAssertEqual(rig.streak.sparesHeld, 1)
        let d = rig.start.advanced(7)
        rig.advance(to: at(2026, 3, 9, 9), tz: london) { _ in StreakDayEvidence(seen: true, limitReached: true) }
        XCTAssertEqual(rig.state(d), .needsYou)
        XCTAssertEqual(StreakCopy.stillClean(rig.streak.record(for: d)!.askedBecause!), "you went past your limit. still clean?")
        rig.advance(to: at(2026, 3, 11, 9), tz: london)
        XCTAssertEqual(rig.state(d), .gap)
        XCTAssertEqual(rig.streak.sparesHeld, 1)
    }

    func testANearMissNeverBreaksAndCanStillBeVerified() {
        var rig = Rig(.porn, at: at(2026, 3, 2, 10), tz: london)
        rig.advance(to: at(2026, 3, 3, 9), tz: london) { _ in StreakDayEvidence(seen: true, nearMisses: 4, nightKept: true) }
        let r = rig.streak.record(for: rig.start)
        XCTAssertEqual(r?.state, .verified)
        XCTAssertEqual(r?.nearMisses, 4)
        XCTAssertEqual(r?.nightKept, true)
    }

    // MARK: Unanswered questions and spares

    func testUnansweredWithNoSpareRestartsAfterTwoDays() {
        var rig = Rig(.porn, at: at(2026, 3, 2, 10), tz: london)
        rig.advance(to: at(2026, 3, 4, 9), tz: london)
        let d = rig.start.advanced(2)
        rig.advance(to: at(2026, 3, 5, 9), tz: london) { _ in StreakDayEvidence(seen: true, tamper: .init(reinstalled: true)) }
        rig.advance(to: at(2026, 3, 7, 8, 59), tz: london)
        XCTAssertEqual(rig.state(d), .needsYou)
        let events = rig.advance(to: at(2026, 3, 7, 9), tz: london)
        XCTAssertTrue(events.contains(.gap(streak: rig.id, day: d)))
        XCTAssertEqual(rig.state(d), .gap)
        XCTAssertEqual(rig.streak.current, 2)
        XCTAssertEqual(rig.streak.longest, 2)
        XCTAssertEqual(StreakCopy.gap, "missed a day. the wall's still here.")
    }

    func testAnAnswerAfterTheWindowIsRefused() {
        var rig = Rig(.porn, at: at(2026, 3, 2, 10), tz: london)
        rig.advance(to: at(2026, 3, 3, 9), tz: london) { _ in StreakDayEvidence(seen: true, tamper: .init(keyLoosened: true)) }
        // Time passes with no settle in between; the answer still checks the window.
        rig.boot += 72 * 3600
        rig.lastWall = at(2026, 3, 6, 9)
        XCTAssertFalse(rig.answer(rig.start))
    }

    func testUnansweredCanSettleAsSelfReportedInstead() {
        var settings = StreakSettings.defaults
        settings.unansweredNoSpare = .selfReported
        var rig = Rig(.porn, at: at(2026, 3, 2, 10), tz: london, settings: settings)
        rig.advance(to: at(2026, 3, 3, 9), tz: london) { _ in StreakDayEvidence(seen: true, tamper: .init(keyLoosened: true)) }
        rig.advance(to: at(2026, 3, 5, 9), tz: london)
        XCTAssertEqual(rig.state(rig.start), .selfReported)
    }

    func testSevenVerifiedDaysInARowEarnASpareUpToTwo() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 7, 9), tz: london)
        XCTAssertEqual(rig.streak.sparesHeld, 0)
        rig.advance(to: at(2026, 3, 8, 9), tz: london)
        XCTAssertEqual(rig.streak.sparesHeld, 1)
        rig.advance(to: at(2026, 3, 29, 9), tz: london)
        XCTAssertEqual(rig.streak.sparesHeld, 2)
    }

    func testASelfReportedDayStartsTheSpareRunAgain() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        let fourth = rig.start.advanced(3)
        rig.advance(to: at(2026, 3, 8, 9), tz: london) { d in d == fourth ? .unseen : .init(seen: true) }
        XCTAssertEqual(rig.streak.sparesHeld, 0)
    }

    func testATamperDayCantPayForItsOwnSpare() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        let fifth = rig.start.advanced(4)
        rig.advance(to: at(2026, 3, 9, 9), tz: london) { d in
            d == fifth ? StreakDayEvidence(seen: true, tamper: .init(screenTimeOff: 600)) : .init(seen: true)
        }
        XCTAssertEqual(rig.streak.sparesHeld, 0)
        rig.advance(to: at(2026, 3, 12, 9), tz: london)
        XCTAssertEqual(rig.state(fifth), .gap)
    }

    func testASpareCoversAnUnansweredDayButNeverARelapse() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 8, 9), tz: london)
        XCTAssertEqual(rig.streak.sparesHeld, 1)
        let asked = rig.start.advanced(7)
        rig.advance(to: at(2026, 3, 9, 9), tz: london) { _ in StreakDayEvidence(seen: true, tamper: .init(screenTimeOff: 600)) }
        let events = rig.advance(to: at(2026, 3, 11, 9), tz: london)
        XCTAssertTrue(events.contains(.spareUsed(streak: rig.id, day: asked)))
        XCTAssertEqual(rig.state(asked), .spare)
        XCTAssertEqual(rig.streak.sparesHeld, 0)
        XCTAssertEqual(rig.streak.current, 10)
        // A spare day keeps the streak but isn't a clean day.
        XCTAssertEqual(rig.streak.totalClean, 9)
        XCTAssertEqual(StreakCopy.spareCovered(asked), "a spare brick covered sunday.")
    }

    // MARK: Relapse and edits

    func testARelapseKeepsLongestAndTotalAndTodayReadsZero() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 6, 22), tz: london)
        let today = rig.book.today!
        let note = StreakRelapseNote(chips: [.lateNight, .alone], text: "couldn't sleep")
        XCTAssertTrue(rig.relapse(note: note))
        XCTAssertEqual(rig.streak.current, 0)
        XCTAssertEqual(rig.streak.longest, 5)
        XCTAssertEqual(rig.streak.totalClean, 5)
        XCTAssertEqual(rig.streak.record(for: today)?.note, note)
        XCTAssertEqual(rig.streak.record(for: today)?.relapseAt, at(2026, 3, 6, 22))
        XCTAssertEqual(StreakCopy.afterRelapse(totalClean: 5).figure, "5 clean days")
        XCTAssertEqual(StreakCopy.afterRelapse(totalClean: 5).line, "day 0 · a new course")
        // The reported day isn't settled over the next morning.
        rig.advance(to: at(2026, 3, 8, 9), tz: london)
        XCTAssertEqual(rig.state(today), .relapse)
        XCTAssertEqual(rig.streak.current, 1)
    }

    func testPastDaysCanOnlyBeEditedTowardsRelapse() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 11, 9), tz: london)
        XCTAssertEqual(rig.streak.longest, 10)
        let third = rig.start.advanced(2)
        XCTAssertTrue(rig.relapse(on: third))
        XCTAssertEqual(rig.state(third), .relapse)
        XCTAssertNil(rig.streak.record(for: third)?.relapseAt)
        XCTAssertEqual(rig.streak.current, 7)
        // The longest is never lowered, and the total only loses the edited day.
        XCTAssertEqual(rig.streak.longest, 10)
        XCTAssertEqual(rig.streak.totalClean, 9)
        // There is no way back to clean: answering only works on a question.
        XCTAssertFalse(rig.answer(third))
        // Not before the start, not after today.
        XCTAssertFalse(rig.relapse(on: rig.start.previous))
        XCTAssertFalse(rig.relapse(on: rig.book.today!.next))
    }

    func testARelapseReportedBeforeEarlierDaysSettleSplitsTheSpareRun() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        // Today is the 5th by the trusted clock, but the app hasn't run since the 1st.
        rig.boot += 4 * 86400
        rig.lastWall = at(2026, 3, 5, 10)
        XCTAssertTrue(rig.relapse())
        rig.advance(to: at(2026, 3, 9, 9), tz: london)
        for n in 0..<4 { XCTAssertEqual(rig.state(rig.start.advanced(n)), .verified) }
        XCTAssertEqual(rig.state(rig.start.advanced(4)), .relapse)
        XCTAssertEqual(rig.streak.sparesHeld, 0)
    }

    func testLongestDoesntCountAWaitingDayThatLaterEndsTheCourse() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        let third = rig.start.advanced(2)
        rig.advance(to: at(2026, 3, 6, 9), tz: london) { d in
            d == third ? StreakDayEvidence(seen: true, tamper: .init(keyLoosened: true)) : .init(seen: true)
        }
        rig.advance(to: at(2026, 3, 8, 9), tz: london)
        XCTAssertEqual(rig.state(third), .gap)
        XCTAssertEqual(rig.streak.longest, 4)
        XCTAssertTrue(rig.relapse(on: rig.start.advanced(5)))
        XCTAssertEqual(rig.streak.longest, 4)
    }

    func testRiskyHoursNeedThreeSameDayRelapses() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        for (n, hour) in [(2, 23), (5, 23), (8, 1)] {
            rig.advance(to: at(2026, 3, 2 + n, hour), tz: london)
            XCTAssertEqual(rig.streak.riskyHours(timeZone: london), [])
            XCTAssertTrue(rig.relapse())
        }
        XCTAssertEqual(rig.streak.riskyHours(timeZone: london), [23, 1])
    }

    // MARK: Milestones

    func testMilestonesFireOnceWhenCrossed() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        XCTAssertEqual(rig.advance(to: at(2026, 3, 7, 9), tz: london), [])
        XCTAssertEqual(rig.advance(to: at(2026, 3, 8, 9), tz: london), [.milestone(streak: rig.id, days: 7)])
        XCTAssertEqual(rig.advance(to: at(2026, 3, 9, 9), tz: london), [])
    }

    func testAMilestoneDoesntFireAgainAfterFlyingWest() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10, 0, tokyo), tz: tokyo)
        XCTAssertEqual(rig.advance(to: at(2026, 3, 8, 9, 0, tokyo), tz: tokyo), [.milestone(streak: rig.id, days: 7)])
        rig.advance(to: at(2026, 3, 8, 10, 0, london), tz: london)
        rig.advance(to: at(2026, 3, 9, 9, 0, london), tz: london)
        rig.advance(to: at(2026, 3, 10, 9, 0, london), tz: london)
        let all = rig.book.streak(rig.id)!.milestoneShown
        XCTAssertEqual(all, 7)
    }

    func testAMilestoneComesBackInANewCourse() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 8, 9), tz: london)
        XCTAssertTrue(rig.relapse())
        XCTAssertEqual(rig.advance(to: at(2026, 3, 15, 9), tz: london), [])
        XCTAssertEqual(rig.advance(to: at(2026, 3, 16, 9), tz: london), [.milestone(streak: rig.id, days: 7)])
    }

    // MARK: Clock and time zones

    func testSettingTheClockForwardDoesntSettleDaysEarly() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 3, 9), tz: london)
        // Calendar moved 30 days ahead, one real minute later.
        rig.boot += 60
        rig.read(wall: at(2026, 4, 2, 9), tz: london)
        XCTAssertEqual(rig.streak.days.count, 2)
        XCTAssertEqual(rig.streak.current, 2)
        // A relapse can't be dated by the calendar's "today" either.
        XCTAssertFalse(rig.relapse(on: rig.book.day(containing: at(2026, 4, 2, 9), timeZone: london)))
        XCTAssertEqual(rig.streak.longest, 2)
    }

    func testManySmallClockNudgesDontAddUp() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        var wall = at(2026, 3, 1, 10)
        for _ in 0..<300 {
            rig.boot += 1
            wall = wall.addingTimeInterval(291)
            rig.read(wall: wall, tz: london)
        }
        XCTAssertEqual(rig.streak.days.count, 0)
        XCTAssertEqual(rig.book.today, rig.start)
    }

    func testDaysAJumpTouchedAreNeverVerified() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        // Calendar moved 2 days ahead, then real time passes while it stays wrong.
        rig.boot += 60
        rig.read(wall: at(2026, 3, 3, 10, 1), tz: london)
        rig.boot += 2 * 86400
        rig.read(wall: at(2026, 3, 5, 10, 1), tz: london)
        XCTAssertEqual(rig.state(rig.start), .selfReported)
        XCTAssertEqual(rig.state(rig.start.next), .selfReported)
    }

    func testTheClockSetBackDoesntStopQuestionsExpiring() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 2, 9), tz: london) { _ in StreakDayEvidence(seen: true, tamper: .init(keyLoosened: true)) }
        rig.boot += 49 * 3600
        rig.read(wall: at(2026, 2, 1, 9), tz: london)
        XCTAssertEqual(rig.state(rig.start), .gap)
    }

    func testPhoneOffOvernightIsNeverVerified() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 2, 22), tz: london)
        // Off from 22:00 to 08:00, then a new boot.
        rig.boot = 30
        rig.session = "b"
        rig.read(wall: at(2026, 3, 3, 8), tz: london)
        XCTAssertEqual(rig.state(rig.start), .verified)
        XCTAssertEqual(rig.state(rig.start.next), .selfReported)
        // A quick restart isn't a gap.
        var quick = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        quick.advance(to: at(2026, 3, 2, 22), tz: london)
        quick.boot = 60
        quick.session = "b"
        quick.read(wall: at(2026, 3, 2, 22, 2), tz: london)
        quick.advance(to: at(2026, 3, 3, 8), tz: london)
        XCTAssertEqual(quick.state(quick.start.next), .verified)
    }

    func testTheClockGoingBackNeverUnsettlesOrRepeatsADay() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 4, 9), tz: london)
        let before = rig.streak
        rig.boot += 60
        rig.read(wall: at(2026, 3, 2, 9), tz: london)
        XCTAssertEqual(rig.streak, before)
    }

    func testChangingTimeZoneDoesntEndADayEarly() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        // 22:00 in London is 07:00 the next morning in Tokyo; London's day isn't over.
        rig.advance(to: at(2026, 3, 1, 22), tz: tokyo)
        XCTAssertEqual(rig.streak.days.count, 0)
        // It ends at 4 am London time, the zone it started in.
        rig.advance(to: at(2026, 3, 2, 4, 1), tz: tokyo)
        XCTAssertEqual(rig.state(rig.start), .verified)
    }

    func testFlyingNeitherCountsADayTwiceNorSkipsOne() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 3, 20), tz: london)
        rig.advance(to: at(2026, 3, 4, 5, 0, tokyo), tz: tokyo)
        rig.advance(to: at(2026, 3, 6, 9, 0, tokyo), tz: tokyo)
        rig.advance(to: at(2026, 3, 6, 18, 0, newYork), tz: newYork)
        rig.advance(to: at(2026, 3, 8, 9, 0, newYork), tz: newYork)
        let numbers = rig.streak.days.keys.map(\.number).sorted()
        XCTAssertEqual(numbers, Array(numbers.first!...numbers.last!))
        XCTAssertEqual(numbers.first, rig.start.number)
    }

    // MARK: Restore, delete, limits

    func testARestoredExportComesBackSelfReported() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 9, 9), tz: london)
        let data = try! JSONEncoder().encode(rig.book)
        var restored = try! JSONDecoder().decode(StreakBook.self, from: data).restoredFromExport()
        let s = restored.streak(rig.id)!
        XCTAssertEqual(s.verifiedInCurrent, 0)
        XCTAssertEqual(s.current, 8)
        XCTAssertEqual(s.totalClean, 8)
        XCTAssertEqual(s.sparesHeld, 0)
        XCTAssertNil(restored.trustedNow)
        // Reinstalled three days later: the days in between were unwatched.
        let events = restored.settle(at: RecoveryClockReading(wall: at(2026, 3, 12, 9), sinceBoot: 50, bootSession: "z"), timeZone: london) { _, _, _ in .init(seen: true) }
        XCTAssertEqual(events, [])
        let r = restored.streak(rig.id)!
        for n in 8..<11 { XCTAssertEqual(r.record(for: rig.start.advanced(n))?.state, .selfReported) }
        // Settling the restored file again over a few real days earns no spare from old days.
        XCTAssertEqual(r.sparesHeld, 0)
    }

    func testOnlyLooseningChangesNeedTheKey() {
        XCTAssertEqual(StreakChanges.changingLimit(from: 30, to: 15), .free)
        XCTAssertEqual(StreakChanges.changingLimit(from: 30, to: 45), .key(effective: .tomorrow))
        XCTAssertEqual(StreakChanges.deleting(.app(limitMinutes: 0)), .key(effective: .now))
        XCTAssertEqual(StreakChanges.deleting(.doomscrolling(limitMinutes: 30)), .key(effective: .now))
        XCTAssertEqual(StreakChanges.deleting(.porn), .confirm)
        XCTAssertEqual(StreakChanges.deleting(.custom(name: "x")), .confirm)
        var rig = Rig(.app(limitMinutes: 0), at: at(2026, 3, 1, 10), tz: london)
        XCTAssertFalse(rig.streak.autoTighten)
        XCTAssertTrue(rig.book.setAutoTighten(rig.id, on: true, keyApproved: false))
        XCTAssertFalse(rig.book.setAutoTighten(rig.id, on: false, keyApproved: false))
        XCTAssertTrue(rig.streak.autoTighten)
        XCTAssertTrue(rig.book.setAutoTighten(rig.id, on: false, keyApproved: true))
        XCTAssertFalse(rig.book.delete(rig.id, keyApproved: false))
        XCTAssertNotNil(rig.book.streak(rig.id))
        let porn = rig.book.start(.porn, at: rig.reading, timeZone: london)
        XCTAssertTrue(rig.book.delete(porn.id, keyApproved: false))
        XCTAssertTrue(rig.book.delete(rig.id, keyApproved: true))
        XCTAssertEqual(rig.book.streaks.count, 0)
    }

    func testStartingBeforeTheFirstSettleCantBackdateTheStreak() {
        // Calendar set a month back, streak started, calendar put right a minute later.
        var book = StreakBook()
        let s = book.start(.porn, at: RecoveryClockReading(wall: at(2026, 2, 1, 10), sinceBoot: 100, bootSession: "a"), timeZone: london)
        book.settle(at: RecoveryClockReading(wall: at(2026, 3, 1, 10), sinceBoot: 160, bootSession: "a"), timeZone: london) { _, _, _ in .init(seen: true) }
        XCTAssertEqual(book.streak(s.id)!.days.count, 0)
    }

    func testAWaitingDayDoesntRaiseBestOrReachAMilestone() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        let seventh = rig.start.advanced(6)
        let events = rig.advance(to: at(2026, 3, 8, 9), tz: london) { d in
            d == seventh ? StreakDayEvidence(seen: true, tamper: .init(keyLoosened: true)) : .init(seen: true)
        }
        XCTAssertFalse(events.contains(.milestone(streak: rig.id, days: 7)))
        XCTAssertEqual(rig.streak.longest, 6)
        rig.advance(to: at(2026, 3, 10, 9), tz: london)
        XCTAssertEqual(rig.state(seventh), .gap)
        XCTAssertEqual(rig.streak.longest, 6)
    }

    func testAnAnsweredWaitingDayLetsTheMilestoneThrough() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        let seventh = rig.start.advanced(6)
        rig.advance(to: at(2026, 3, 8, 9), tz: london) { d in
            d == seventh ? StreakDayEvidence(seen: true, tamper: .init(keyLoosened: true)) : .init(seen: true)
        }
        XCTAssertTrue(rig.answer(seventh))
        XCTAssertEqual(rig.advance(to: at(2026, 3, 8, 10), tz: london), [.milestone(streak: rig.id, days: 7)])
    }

    func testARebootWithTheCalendarAheadFiresNoMilestoneAndTodayComesBack() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.boot = 30
        rig.session = "b"
        let events = rig.read(wall: at(2026, 3, 31, 10), tz: london)
        XCTAssertEqual(events, [])
        XCTAssertEqual(rig.streak.verifiedInCurrent, 0)
        // Calendar put right after another reboot: settling waits for real time to catch up.
        rig.boot = 30
        rig.session = "c"
        rig.read(wall: at(2026, 3, 1, 11), tz: london)
        XCTAssertEqual(rig.book.trustedNow, at(2026, 3, 1, 11))
    }

    func testACalendarLeftFastMarksItsDaysOnce() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        // Ten minutes fast, then left alone for a week of real time.
        rig.boot += 1
        rig.read(wall: at(2026, 3, 1, 10, 10), tz: london)
        var wall = at(2026, 3, 1, 10, 10)
        for _ in 0..<7 {
            rig.boot += 86400
            wall = wall.addingTimeInterval(86400)
            rig.read(wall: wall, tz: london)
        }
        XCTAssertEqual(rig.state(rig.start), .selfReported)
        XCTAssertEqual(rig.state(rig.start.advanced(3)), .verified)
    }

    func testLooseningSettingsNeedTheKeyAndARestoreDropsThem() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        var looser = StreakSettings.defaults
        looser.unansweredNoSpare = .selfReported
        XCTAssertFalse(rig.book.changeSettings(looser, keyApproved: false))
        var later = StreakSettings.defaults
        later.dayBoundaryHour = 0
        XCTAssertFalse(rig.book.changeSettings(later, keyApproved: false))
        var quieter = StreakSettings.defaults
        quieter.look = .wallOnly
        XCTAssertTrue(rig.book.changeSettings(quieter, keyApproved: false))
        looser.look = .wallOnly
        XCTAssertTrue(rig.book.changeSettings(looser, keyApproved: true))
        let restored = rig.book.restoredFromExport()
        XCTAssertEqual(restored.settings.unansweredNoSpare, .restart)
        XCTAssertEqual(restored.settings.look, .wallOnly)
    }

    func testTheTamperLimitFlagIsntAnInput() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 2, 9), tz: london) { _ in StreakDayEvidence(seen: true, tamper: .init(limitReached: true)) }
        XCTAssertEqual(rig.state(rig.start), .verified)
    }

    func testEvidenceGetsTheDaysWindowInTheZoneItStartedIn() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        var windows: [DateInterval] = []
        rig.book.settle(at: RecoveryClockReading(wall: at(2026, 3, 2, 5), sinceBoot: rig.boot + 19 * 3600, bootSession: "a"), timeZone: tokyo) { _, _, w in
            windows.append(w); return .init(seen: true)
        }
        XCTAssertEqual(windows, [DateInterval(start: at(2026, 3, 1, 4), end: at(2026, 3, 2, 4))])
    }

    func testFlyingAcrossTimeZonesKeepsWindowsContiguousAndNeverCrashes() {
        // Flying east (London -> Tokyo): day 2 starts where day 1 ended, no overlap.
        var east = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        var eastWindows: [DateInterval] = []
        east.book.settle(at: RecoveryClockReading(wall: at(2026, 3, 2, 20), sinceBoot: east.boot + 34 * 3600, bootSession: "a"), timeZone: tokyo) { _, _, w in
            eastWindows.append(w); return .init(seen: true)
        }
        XCTAssertEqual(eastWindows.count, 2)
        XCTAssertEqual(eastWindows[0].end, eastWindows[1].start)
        XCTAssertEqual(eastWindows[1].end, at(2026, 3, 2, 19))

        // Flying west (Tokyo -> London): day 2 starts where day 1 ended, no gap.
        var west = Rig(.porn, at: at(2026, 3, 1, 10), tz: tokyo)
        var westWindows: [DateInterval] = []
        west.book.settle(at: RecoveryClockReading(wall: at(2026, 3, 3, 5), sinceBoot: west.boot + 43 * 3600, bootSession: "a"), timeZone: london) { _, _, w in
            westWindows.append(w); return .init(seen: true)
        }
        XCTAssertEqual(westWindows.count, 2)
        XCTAssertEqual(westWindows[0].end, westWindows[1].start)
        XCTAssertEqual(westWindows[1].end, at(2026, 3, 3, 4))

        // Extreme date-line jump (UTC-11 -> UTC+14, 25 h): never crashes constructing DateInterval.
        let samoa = TimeZone(secondsFromGMT: -11 * 3600)!
        let kiritimati = TimeZone(secondsFromGMT: 14 * 3600)!
        var dateline = Rig(.porn, at: at(2026, 3, 1, 20), tz: samoa)
        dateline.book.settle(at: RecoveryClockReading(wall: at(2026, 3, 2, 16), sinceBoot: dateline.boot + 20 * 3600, bootSession: "a"), timeZone: kiritimati) { _, _, _ in .init(seen: true) }
        XCTAssertTrue(dateline.streak.current >= 1)
    }

    func testARestoredWaitingQuestionExpiresAtOnce() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 2, 9), tz: london) { _ in StreakDayEvidence(seen: true, tamper: .init(keyLoosened: true)) }
        var restored = rig.book.restoredFromExport()
        restored.settle(at: RecoveryClockReading(wall: at(2026, 3, 2, 10), sinceBoot: 5, bootSession: "z"), timeZone: london) { _, _, _ in .init(seen: true) }
        XCTAssertEqual(restored.streak(rig.id)!.record(for: rig.start)?.state, .gap)
    }

    func testClockSetBackAcrossRebootExpiresAPendingQuestion() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 2, 9), tz: london) { _ in StreakDayEvidence(seen: true, tamper: .init(keyLoosened: true)) }
        // Reboot with the calendar set back a day: can't answer and the question expires instead of freezing.
        rig.boot = 10
        rig.session = "b"
        XCTAssertFalse(rig.book.answerStillClean(rig.id, day: rig.start, at: RecoveryClockReading(wall: at(2026, 3, 1, 9), sinceBoot: 10, bootSession: "b"), timeZone: london))
        let events = rig.read(wall: at(2026, 3, 1, 9), tz: london)
        XCTAssertEqual(events, [.gap(streak: rig.id, day: rig.start)])
    }

    func testADeviceBackupRestoreComesBackSelfReported() {
        var book = StreakBook()
        XCTAssertTrue(book.checkAnchor(nil, replacement: "a1"))
        XCTAssertFalse(book.checkAnchor("a1", replacement: "a2"))
        let s = book.start(.porn, at: RecoveryClockReading(wall: at(2026, 3, 1, 10), sinceBoot: 100, bootSession: "a"), timeZone: london)
        book.settle(at: RecoveryClockReading(wall: at(2026, 3, 9, 9), sinceBoot: 100 + 8 * 86400, bootSession: "a"), timeZone: london) { _, _, _ in .init(seen: true) }
        XCTAssertEqual(book.streak(s.id)!.verifiedInCurrent, 8)
        XCTAssertEqual(book.streak(s.id)!.sparesHeld, 1)
        // Restored backup onto a phone without the non-backed-up anchor: downgraded to self-reported.
        XCTAssertTrue(book.checkAnchor(nil, replacement: "a2"))
        XCTAssertEqual(book.anchor, "a2")
        XCTAssertEqual(book.streak(s.id)!.verifiedInCurrent, 0)
        XCTAssertEqual(book.streak(s.id)!.sparesHeld, 0)
        XCTAssertEqual(book.streak(s.id)!.current, 8)
        // Even an empty restored backup drops loosened settings.
        var emptyLooser = StreakSettings.defaults
        emptyLooser.unansweredNoSpare = .selfReported
        var emptyBook = StreakBook(settings: emptyLooser)
        XCTAssertTrue(emptyBook.checkAnchor(nil, replacement: "e1"))
        XCTAssertEqual(emptyBook.settings.unansweredNoSpare, .restart)
    }

    func testChangingTimeZoneCantBypassUnverifiableOnRebootOrRestore() {
        // West -> East (London -> Tokyo): 8 h reboot gap must mark Mar 1 unverifiable, never verified.
        var rig = Rig(.porn, at: at(2026, 3, 1, 20), tz: london)
        rig.boot = 10
        rig.session = "b"
        rig.read(wall: at(2026, 3, 2, 4, 1), tz: tokyo)
        XCTAssertEqual(rig.state(rig.start), .selfReported)

        // East -> West (UTC+14 -> UTC-11): 23.5 h reboot gap and restore must both mark Mar 2 unverifiable.
        let plus14 = TimeZone(secondsFromGMT: 14 * 3600)!
        let minus11 = TimeZone(secondsFromGMT: -11 * 3600)!
        let east = Rig(.porn, at: at(2026, 3, 1, 15), tz: plus14)
        let restored = east.book.restoredFromExport()
        var rBook = restored
        rBook.settle(at: RecoveryClockReading(wall: at(2026, 3, 2, 14, 30), sinceBoot: 10, bootSession: "r"), timeZone: minus11) { _, _, _ in .init(seen: true) }
        XCTAssertEqual(rBook.streak(east.id)!.record(for: east.start)?.state, .selfReported)
    }

    func testObserveBeforeRestoreStillMarksUnsettledDaysUnverifiable() {
        var book = StreakBook()
        let s = book.start(.porn, at: RecoveryClockReading(wall: at(2026, 3, 1, 10), sinceBoot: 100, bootSession: "a"), timeZone: london)
        book.observe(RecoveryClockReading(wall: at(2026, 3, 10, 10), sinceBoot: 100 + 9 * 86400, bootSession: "a"), timeZone: london)
        XCTAssertTrue(book.checkAnchor(nil, replacement: "r1"))
        book.settle(at: RecoveryClockReading(wall: at(2026, 3, 10, 10, 5), sinceBoot: 50, bootSession: "b"), timeZone: london) { _, _, _ in .init(seen: true) }
        XCTAssertEqual(book.streak(s.id)!.verifiedInCurrent, 0)
        XCTAssertEqual(book.streak(s.id)!.sparesHeld, 0)
    }

    func testFutureVerifiedDaysCantEarnASpareForAnAlreadyExpiredQuestion() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 2, 9), tz: london) { _ in StreakDayEvidence(seen: true, tamper: .init(screenTimeOff: 7200)) }
        XCTAssertEqual(rig.state(rig.start), .needsYou)
        XCTAssertEqual(rig.streak.sparesHeld, 0)
        // App ignored for 8 days while days 2..9 are clean: day 1's 48 h deadline passed on Mar 4,
        // before days 2..8 could earn a spare, so day 1 must become a gap, not a spare.
        rig.advance(to: at(2026, 3, 10, 9), tz: london)
        XCTAssertEqual(rig.state(rig.start), .gap)
        XCTAssertEqual(rig.streak.current, 8)
    }

    func testANewCourseFiresItsMilestoneEvenWhenSevenDaysSettleAtOnce() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        XCTAssertEqual(rig.advance(to: at(2026, 3, 8, 9), tz: london), [.milestone(streak: rig.id, days: 7)])
        // Relapse on day 8, then 7 clean days settle together in one call.
        XCTAssertTrue(rig.relapse())
        let events = rig.advance(to: at(2026, 3, 16, 9), tz: london)
        XCTAssertEqual(events, [.milestone(streak: rig.id, days: 7)])
    }

    func testRebootWithClockSetBackToJustAfterAskedAtCantExtendTheAnswerWindow() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 2, 9), tz: london) { _ in StreakDayEvidence(seen: true, tamper: .init(keyLoosened: true)) }
        // 50 h elapse and are observed; then reboot with the calendar rolled back to askedAt + 5 min.
        rig.boot += 50 * 3600
        rig.book.observe(RecoveryClockReading(wall: at(2026, 3, 4, 11), sinceBoot: rig.boot, bootSession: rig.session), timeZone: london)
        rig.boot = 10
        rig.session = "b"
        XCTAssertFalse(rig.book.answerStillClean(rig.id, day: rig.start, at: RecoveryClockReading(wall: at(2026, 3, 2, 9, 5), sinceBoot: 10, bootSession: "b"), timeZone: london))
        XCTAssertEqual(rig.read(wall: at(2026, 3, 2, 9, 6), tz: london), [.gap(streak: rig.id, day: rig.start)])
    }

    func testSmallClockNudgesStillMarkDaysUnverifiableOnceCumulativeSkewPassesTolerance() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        var wall = at(2026, 3, 1, 10)
        // 290 s nudges (just under 5 min tolerance each): two nudges exceed 5 min and must mark unverifiable.
        for _ in 0..<10 {
            rig.boot += 1
            wall = wall.addingTimeInterval(290)
            rig.read(wall: wall, tz: london)
        }
        rig.boot += 86400
        wall = wall.addingTimeInterval(86400)
        rig.read(wall: wall, tz: london)
        XCTAssertEqual(rig.state(rig.start), .selfReported)
    }

    func testOutOfRangeBoundaryHourIsRefusedAndDateLineOpenStartNeverRewinds() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        var bad = StreakSettings.defaults
        bad.dayBoundaryHour = 25
        XCTAssertFalse(rig.book.changeSettings(bad, keyApproved: true))
        bad.dayBoundaryHour = -1
        XCTAssertFalse(rig.book.changeSettings(bad, keyApproved: true))

        // Extreme UTC-11 -> UTC+14 date-line jump: openStart never moves backwards into Mar 1.
        let samoa = TimeZone(secondsFromGMT: -11 * 3600)!
        let kiritimati = TimeZone(secondsFromGMT: 14 * 3600)!
        var dl = Rig(.porn, at: at(2026, 3, 1, 20), tz: samoa)
        var windows: [DateInterval] = []
        dl.book.settle(at: RecoveryClockReading(wall: at(2026, 3, 3, 16), sinceBoot: dl.boot + 44 * 3600, bootSession: "a"), timeZone: kiritimati) { _, _, w in
            windows.append(w); return .init(seen: true)
        }
        XCTAssertTrue(windows.count >= 2)
        for i in 1..<windows.count {
            XCTAssertTrue(windows[i].start >= windows[i - 1].end)
        }
    }

    func testRebootWithBackwardClockRollbackMarksTheOpenDayUnverifiable() {
        var rig = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        rig.advance(to: at(2026, 3, 1, 22), tz: london)
        // Phone off overnight; reboot with clock rolled back 1 h before last trusted time.
        rig.boot = 30
        rig.session = "b"
        rig.read(wall: at(2026, 3, 1, 21), tz: london)
        rig.advance(to: at(2026, 3, 2, 4, 1), tz: london)
        XCTAssertEqual(rig.state(rig.start), .selfReported)
    }

    func testShrinkingACourseFromTheLeftNeverReFiresAnAlreadyShownMilestone() {
        var s = StreakSettings.defaults
        s.appLimitPassed = .ask
        var rig = Rig(.doomscrolling(limitMinutes: 30), at: at(2026, 3, 1, 10), tz: london, settings: s)
        let d0 = rig.start
        // Day 0 is waiting (hard limit), days 1..7 are 7 clean days -> milestone 7 fires once.
        let e1 = rig.advance(to: at(2026, 3, 9, 9), tz: london) { d in
            d == d0 ? StreakDayEvidence(seen: true, limitReached: true) : .init(seen: true)
        }
        XCTAssertTrue(e1.contains(.milestone(streak: rig.id, days: 7)))
        // 48 h later day 0 expires to gap -> course start shifts right, milestone 7 must not fire again.
        let e2 = rig.advance(to: at(2026, 3, 11, 9), tz: london)
        XCTAssertEqual(e2, [.gap(streak: rig.id, day: d0)])
        // Editing early days of a 10-day streak to relapse never re-fires milestone 7 either.
        var edit = Rig(.porn, at: at(2026, 3, 1, 10), tz: london)
        XCTAssertEqual(edit.advance(to: at(2026, 3, 11, 9), tz: london), [.milestone(streak: edit.id, days: 7)])
        XCTAssertTrue(edit.relapse(on: edit.start))
        XCTAssertEqual(edit.advance(to: at(2026, 3, 11, 10), tz: london), [])
    }

    func testCopyIsLowerCaseAndShameFree() {
        let lines = [StreakCopy.figure(current: 12), StreakCopy.line(longest: 61, totalClean: 214), StreakCopy.verified(38, of: 42),
                     StreakCopy.relapseThanks, StreakCopy.whatHappened, StreakCopy.gap, StreakCopy.customOnYourWord,
                     StreakCopy.verifiedMeaning, StreakCopy.milestone(30), StreakCopy.stillClean(.init(keyLoosened: true))]
        XCTAssertEqual(lines[1], "best 61 · 214 clean")
        XCTAssertEqual(lines[2], "38 of 42 verified")
        for line in lines {
            XCTAssertFalse(line.contains("!"), line)
            for word in ["slipped", "failed", "shame", "broke", "lost"] { XCTAssertFalse(line.contains(word), line) }
        }
        XCTAssertEqual(StreakCopy.duration(90 * 60), "1 h 30 min")
        XCTAssertEqual(StreakCopy.duration(20), "1 min")
    }
}
