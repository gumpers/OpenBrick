import XCTest
@testable import StillCore

/// Desktop parity, Mac step 3: menu bar presence and countdown from `DesktopTightenRead` and
/// `DesktopFilterState`. Runs on Linux too (scripts/test-portable-core.sh), so no assertion messages.
final class DesktopPresenceTests: XCTestCase {
    private let noon = ISO8601DateFormatter().date(from: "2026-11-20T12:00:00Z")!

    private func utc() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func at(_ time: String) -> Date { ISO8601DateFormatter().date(from: "2026-11-20T\(time):00Z")! }

    private func time(_ date: Date) -> String {
        PresenceClock.time(date, locale: Locale(identifier: "en_AU"), timeZone: TimeZone(identifier: "UTC")!)
    }

    func testIdlePresenceIsHonestAboutFilterState() {
        let unknown = DesktopPresence.resolve(read: .missing, filter: .unknown, at: noon, calendar: utc())
        XCTAssertEqual(unknown.kind, .ready)
        XCTAssertNil(unknown.menuBarText)
        XCTAssertNil(unknown.sky)
        XCTAssertNil(unknown.wall)
        XCTAssertFalse(unknown.needsAttention)
        XCTAssertEqual(unknown.headline(time: time), "openbrick")
        XCTAssertEqual(unknown.detail, "Mac filter hasn’t been checked yet.")

        let verified = DesktopPresence.resolve(read: .missing, filter: .verified, at: noon, calendar: utc())
        XCTAssertEqual(verified.sky, .day)
        XCTAssertEqual(verified.wall, .complete)
        XCTAssertEqual(verified.detail, "Mac filter passed its check.")

        let unchecked = DesktopPresence.resolve(read: .missing, filter: .onUnchecked, at: noon, calendar: utc())
        XCTAssertEqual(unchecked.sky, .day)
        XCTAssertEqual(unchecked.wall, .gap)
        XCTAssertEqual(unchecked.detail, "Mac filter is on. it hasn’t been checked.")

        let off = DesktopPresence.resolve(read: .missing, filter: .off, at: noon, calendar: utc())
        XCTAssertEqual(off.sky, .grey)
        XCTAssertEqual(off.wall, .broken)
        XCTAssertEqual(off.symbolName, "lock.open")
        XCTAssertEqual(off.detail, "Mac filter is off.")

        let attention = DesktopPresence.resolve(read: .missing, filter: .needsAttention, at: noon, calendar: utc())
        XCTAssertTrue(attention.needsAttention)
        XCTAssertEqual(attention.wall, .gap)
    }

    func testUnreadableFileAlwaysNeedsKeyAndIsHonestAboutEveryFilterState() {
        let verified = DesktopPresence.resolve(read: .unreadable, filter: .verified, at: noon, calendar: utc())
        XCTAssertEqual(verified.kind, .unreadable)
        XCTAssertTrue(verified.needsAttention)
        XCTAssertEqual(verified.menuBarText, "key needed")
        XCTAssertNil(verified.sky)
        XCTAssertNil(verified.wall)
        XCTAssertEqual(verified.headline(time: time), "can’t read what you tightened")
        XCTAssertTrue(verified.detail.contains("keeps everything blocked"))

        // Unknown, unchecked, needsAttention and off never state as fact that the filter is blocking.
        let unknown = DesktopPresence.resolve(read: .unreadable, filter: .unknown, at: noon, calendar: utc())
        XCTAssertTrue(unknown.detail.contains("hasn’t been checked yet"))
        XCTAssertFalse(unknown.detail.contains("keeps everything blocked"))

        let unchecked = DesktopPresence.resolve(read: .unreadable, filter: .onUnchecked, at: noon, calendar: utc())
        XCTAssertTrue(unchecked.detail.contains("if the Mac filter is running"))

        let attention = DesktopPresence.resolve(read: .unreadable, filter: .needsAttention, at: noon, calendar: utc())
        XCTAssertTrue(attention.detail.contains("needs you in diagnostics"))

        let off = DesktopPresence.resolve(read: .unreadable, filter: .off, at: noon, calendar: utc())
        XCTAssertEqual(off.kind, .unreadable)
        XCTAssertTrue(off.detail.contains("Mac filter is off"))
    }

    func testActiveTightenShowsCountdownAndNeverOverclaimsUncheckedFilter() {
        let session = TightenSession(scope: DesktopSiteRules.scope(.browsers)!, startedAt: noon, endsAt: at("13:15"))
        let read = DesktopTightenRead.readable(TightenFile(session: session))

        let verified = DesktopPresence.resolve(read: read, filter: .verified, at: noon, calendar: utc())
        XCTAssertEqual(verified.kind, .tightened)
        XCTAssertEqual(verified.menuBarText, "1 h 15 m")
        XCTAssertEqual(verified.symbolName, "lock.fill")
        XCTAssertEqual(verified.sky, .gold)
        XCTAssertEqual(verified.wall, .tightened)
        XCTAssertFalse(verified.needsAttention)
        XCTAssertTrue(verified.headline(time: time).hasPrefix("tightened until "))
        XCTAssertEqual(verified.detail, "free to add, key and 10-minute wait to end.")

        // Unknown filter shows mark only (never a healthier wall than idle unknown).
        let unknown = DesktopPresence.resolve(read: read, filter: .unknown, at: noon, calendar: utc())
        XCTAssertEqual(unknown.kind, .tightened)
        XCTAssertEqual(unknown.symbolName, "lock")
        XCTAssertNil(unknown.sky)
        XCTAssertNil(unknown.wall)
        XCTAssertFalse(unknown.needsAttention)

        // Enabled-but-unchecked filter shows a gap rather than an intact wall.
        let unchecked = DesktopPresence.resolve(read: read, filter: .onUnchecked, at: noon, calendar: utc())
        XCTAssertEqual(unchecked.kind, .tightened)
        XCTAssertEqual(unchecked.symbolName, "lock")
        XCTAssertEqual(unchecked.sky, .gold)
        XCTAssertEqual(unchecked.wall, .gap)

        // Filter needing attention sets needsAttention and warning icon/grey sky.
        let attention = DesktopPresence.resolve(read: read, filter: .needsAttention, at: noon, calendar: utc())
        XCTAssertEqual(attention.kind, .tightened)
        XCTAssertTrue(attention.needsAttention)
        XCTAssertEqual(attention.symbolName, "exclamationmark.triangle")
        XCTAssertEqual(attention.sky, .grey)
        XCTAssertEqual(attention.wall, .gap)

        // Never claim active protection when the Mac filter is known to be off.
        let off = DesktopPresence.resolve(read: read, filter: .off, at: noon, calendar: utc())
        XCTAssertEqual(off.kind, .filterOff)
        XCTAssertTrue(off.needsAttention)
        XCTAssertEqual(off.menuBarText, "filter off")
        XCTAssertEqual(off.sky, .grey)
        XCTAssertEqual(off.wall, .broken)
        XCTAssertEqual(off.headline(time: time), "Mac filter is off")

        // After expiry, falls back to ready.
        let after = DesktopPresence.resolve(read: read, filter: .verified, at: at("13:15"), calendar: utc())
        XCTAssertEqual(after.kind, .ready)
        XCTAssertNil(after.menuBarText)
    }

    func testStrictHoursWaitForScheduledStartHandleAllDayAndFilterStates() {
        let strict = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: DesktopSiteRules.scope(.media)!)
        let read = DesktopTightenRead.readable(TightenFile(strict: strict))

        // Inside the 15-minute early start (21:50), presence still shows upcoming strict hours, matching LockScreenPresence.
        let before = DesktopPresence.resolve(read: read, filter: .verified, at: at("21:50"), calendar: utc())
        XCTAssertEqual(before.kind, .strictLater)
        XCTAssertNil(before.menuBarText)
        XCTAssertEqual(before.nextStrictStart, at("22:00"))
        XCTAssertTrue(before.headline(time: time).hasPrefix("strict from "))

        // strictLater with filter off or needing attention flags needsAttention.
        let beforeOff = DesktopPresence.resolve(read: read, filter: .off, at: at("14:00"), calendar: utc())
        XCTAssertEqual(beforeOff.kind, .strictLater)
        XCTAssertTrue(beforeOff.needsAttention)
        XCTAssertEqual(beforeOff.wall, .broken)
        let beforeAttention = DesktopPresence.resolve(read: read, filter: .needsAttention, at: at("14:00"), calendar: utc())
        XCTAssertEqual(beforeAttention.kind, .strictLater)
        XCTAssertTrue(beforeAttention.needsAttention)
        XCTAssertEqual(beforeAttention.wall, .gap)

        // At 22:00, strict hours are active with night sky and countdown (8 h) when verified.
        let active = DesktopPresence.resolve(read: read, filter: .verified, at: at("22:00"), calendar: utc())
        XCTAssertEqual(active.kind, .strict)
        XCTAssertEqual(active.symbolName, "moon.fill")
        XCTAssertEqual(active.menuBarText, "8 h")
        XCTAssertEqual(active.sky, .night)
        XCTAssertEqual(active.wall, .complete)
        XCTAssertTrue(active.headline(time: time).hasPrefix("strict until "))

        // Active strict hours when filter is unknown draw mark only.
        let activeUnknown = DesktopPresence.resolve(read: read, filter: .unknown, at: at("22:30"), calendar: utc())
        XCTAssertEqual(activeUnknown.kind, .strict)
        XCTAssertNil(activeUnknown.sky)
        XCTAssertNil(activeUnknown.wall)

        // Filter off during strict hours flags filterOff.
        let activeOff = DesktopPresence.resolve(read: read, filter: .off, at: at("22:30"), calendar: utc())
        XCTAssertEqual(activeOff.kind, .filterOff)
        XCTAssertEqual(activeOff.menuBarText, "filter off")

        // All-day strict hours (gap <= earlyStartMinutes) have nil end and say "strict all day".
        let allDay = StrictHours(startMinute: 0, endMinute: 23 * 60 + 50, scope: DesktopSiteRules.scope(.browsers)!)
        let allDayPresence = DesktopPresence.resolve(read: .readable(TightenFile(strict: allDay)),
                                                     filter: .verified, at: noon, calendar: utc())
        XCTAssertEqual(allDayPresence.kind, .strict)
        XCTAssertNil(allDayPresence.until)
        XCTAssertEqual(allDayPresence.menuBarText, "strict")
        XCTAssertEqual(allDayPresence.headline(time: time), "strict all day")
    }

    func testOverlapNamesLaterEndAndStrictWinsOnTie() {
        let strict = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: DesktopSiteRules.scope(.media)!)
        let endsAfter = ISO8601DateFormatter().date(from: "2026-11-21T07:00:00Z")!
        let session = TightenSession(scope: DesktopSiteRules.scope(.browsers)!, startedAt: at("22:00"), endsAt: endsAfter)
        let read = DesktopTightenRead.readable(TightenFile(session: session, strict: strict))

        let tightenWins = DesktopPresence.resolve(read: read, filter: .verified, at: at("23:00"), calendar: utc())
        XCTAssertEqual(tightenWins.kind, .tightened)
        XCTAssertEqual(tightenWins.until, endsAfter)
        XCTAssertEqual(tightenWins.sky, .night)
        XCTAssertEqual(tightenWins.wall, .tightened)
        XCTAssertEqual(tightenWins.menuBarText, "8 h")

        // Strict ending later than tighten: strict names the state, wall stays tightened.
        let endsBefore = ISO8601DateFormatter().date(from: "2026-11-21T02:00:00Z")!
        let shortSession = TightenSession(scope: DesktopSiteRules.scope(.browsers)!, startedAt: at("22:00"), endsAt: endsBefore)
        let strictWins = DesktopPresence.resolve(read: .readable(TightenFile(session: shortSession, strict: strict)),
                                                 filter: .verified, at: at("23:00"), calendar: utc())
        XCTAssertEqual(strictWins.kind, .strict)
        XCTAssertEqual(strictWins.sky, .night)
        XCTAssertEqual(strictWins.wall, .tightened)
        XCTAssertEqual(strictWins.menuBarText, "7 h")

        // Exact tie on end time: strict wins (matching LockScreenPresence).
        let exactTie = ISO8601DateFormatter().date(from: "2026-11-21T06:00:00Z")!
        let tiedSession = TightenSession(scope: DesktopSiteRules.scope(.browsers)!, startedAt: at("22:00"), endsAt: exactTie)
        let tied = DesktopPresence.resolve(read: .readable(TightenFile(session: tiedSession, strict: strict)),
                                           filter: .verified, at: at("23:00"), calendar: utc())
        XCTAssertEqual(tied.kind, .strict)
        XCTAssertEqual(tied.until, exactTie)
    }

    func testAppOnlyScopeWithoutWebPartResolvesAsReadyOnDesktop() {
        let appOnly = TightenScope(apps: ["com.example.app"], denySiri: true)
        let file = TightenFile(session: TightenSession(scope: appOnly, startedAt: noon, endsAt: at("14:00")),
                               strict: StrictHours(startMinute: 11 * 60, endMinute: 15 * 60, scope: appOnly))
        let p = DesktopPresence.resolve(read: .readable(file), filter: .verified, at: noon, calendar: utc())
        XCTAssertEqual(p.kind, .ready)
        XCTAssertNil(p.menuBarText)
    }

    func testCountdownFormatsEveryRangeWithoutZeroMinutes() {
        XCTAssertNil(DesktopPresence.countdown(until: noon, from: noon))
        XCTAssertNil(DesktopPresence.countdown(until: noon.addingTimeInterval(-1), from: noon))
        XCTAssertEqual(DesktopPresence.countdown(until: noon.addingTimeInterval(1), from: noon), "< 1 m")
        XCTAssertEqual(DesktopPresence.countdown(until: noon.addingTimeInterval(59), from: noon), "< 1 m")
        XCTAssertEqual(DesktopPresence.countdown(until: noon.addingTimeInterval(59.1), from: noon), "1 m")
        XCTAssertEqual(DesktopPresence.countdown(until: noon.addingTimeInterval(60), from: noon), "1 m")
        XCTAssertEqual(DesktopPresence.countdown(until: noon.addingTimeInterval(61), from: noon), "2 m")
        XCTAssertEqual(DesktopPresence.countdown(until: noon.addingTimeInterval(42 * 60), from: noon), "42 m")
        XCTAssertEqual(DesktopPresence.countdown(until: noon.addingTimeInterval(3599), from: noon), "1 h")
        XCTAssertEqual(DesktopPresence.countdown(until: noon.addingTimeInterval(60 * 60), from: noon), "1 h")
        XCTAssertEqual(DesktopPresence.countdown(until: noon.addingTimeInterval(3601), from: noon), "1 h 1 m")
        XCTAssertEqual(DesktopPresence.countdown(until: noon.addingTimeInterval(75 * 60), from: noon), "1 h 15 m")
    }
}
