import XCTest
@testable import StillCore

/// A dictionary standing in for the App Group defaults.
final class MemoryShieldDefaults: ShieldDefaults {
    var values: [String: Any] = [:]
    func string(forKey defaultName: String) -> String? { values[defaultName] as? String }
    func data(forKey defaultName: String) -> Data? { values[defaultName] as? Data }
    func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
    func removeObject(forKey defaultName: String) { values[defaultName] = nil }
}

final class MomentOfChoiceShieldTests: XCTestCase {
    private var sydney: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        sydney.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    // MARK: The reason

    func testReasonIsTrimmedAndKeptVerbatim() {
        XCTAssertEqual(CommitmentReason("  I want my evenings back.\n\n")?.text, "I want my evenings back.")
        // Inside the text nothing changes: case, punctuation, line breaks and emoji stay as written.
        let written = "for Sam,\nand for me 🙂 — not tonight"
        XCTAssertEqual(CommitmentReason(written)?.text, written)
    }

    func testBlankReasonIsNoReason() {
        XCTAssertNil(CommitmentReason(""))
        XCTAssertNil(CommitmentReason("   \n\t "))
    }

    func testReasonIsAtMost280Characters() {
        XCTAssertEqual(CommitmentReason.maxLength, 280)
        let exact = String(repeating: "a", count: 280)
        XCTAssertEqual(CommitmentReason(exact)?.text, exact)
        XCTAssertEqual(CommitmentReason(exact + "b")?.text, exact)
        // Characters as a person counts them: 280 emoji fit, the 281st doesn't.
        let emoji = String(repeating: "🧱", count: 281)
        XCTAssertEqual(CommitmentReason(emoji)?.text.count, 280)
        // Surrounding whitespace doesn't count towards the limit.
        XCTAssertEqual(CommitmentReason("   " + exact + "   ")?.text, exact)
        // A cut that ends on a space is trimmed again.
        XCTAssertEqual(CommitmentReason(String(repeating: "a", count: 279) + "  tail")?.text, String(repeating: "a", count: 279))
        XCTAssertEqual(CommitmentReason.remaining(for: "  hello  "), 275)
        XCTAssertEqual(CommitmentReason.remaining(for: exact + "bb"), -2)
    }

    func testReasonSavesLoadsAndClears() {
        let defaults = MemoryShieldDefaults()
        XCTAssertNil(CommitmentReason.load(from: defaults))
        XCTAssertEqual(CommitmentReason.save("  Sleep first. ", to: defaults)?.text, "Sleep first.")
        XCTAssertEqual(defaults.string(forKey: ShieldDefaultsKey.reason), "Sleep first.")
        XCTAssertEqual(CommitmentReason.load(from: defaults)?.text, "Sleep first.")
        XCTAssertNil(CommitmentReason.save("   ", to: defaults))
        XCTAssertNil(defaults.values[ShieldDefaultsKey.reason] as? String)
        XCTAssertNil(CommitmentReason.load(from: defaults))
        // A stored value written outside the rules is normalised before it is shown.
        defaults.set(" " + String(repeating: "x", count: 300), forKey: ShieldDefaultsKey.reason)
        XCTAssertEqual(CommitmentReason.load(from: defaults)?.text.count, 280)
    }

    // MARK: The shield

    func testShieldShowsTheReasonQuietLineAndOnlyClose() {
        let content = ShieldContent.make(reason: CommitmentReason("I promised myself a calmer month."))
        XCTAssertEqual(content.title, "I promised myself a calmer month.")
        XCTAssertEqual(content.subtitle, "blocked, as you asked.")
        XCTAssertEqual(content.closeTitle, "close")
        XCTAssertTrue(content.showsReason)
    }

    func testShieldFallsBackWithoutAReason() {
        let content = ShieldContent.make(reason: nil)
        XCTAssertEqual(content.title, "this can wait.")
        XCTAssertEqual(content.subtitle, ShieldContent.quietLine)
        XCTAssertEqual(content.closeTitle, "close")
        XCTAssertFalse(content.showsReason)
    }

    func testShieldCopyHasNoUnblockRoute() {
        for content in [ShieldContent.make(reason: nil), ShieldContent.make(reason: CommitmentReason("x")),
                        ShieldContent.make(reason: nil, cause: .mediaGate)] {
            var lines = [content.subtitle, content.closeTitle]
            if !content.showsReason { lines.append(content.title) }
            for line in lines {
                // "OpenBrick" names the app; no line offers to open, allow or unblock anything.
                let lower = line.lowercased().replacingOccurrences(of: "openbrick", with: "")
                XCTAssertFalse(lower.contains("unblock") || lower.contains("unlock") || lower.contains("allow") || lower.contains("open"))
                XCTAssertFalse(line.contains("!"))
            }
        }
    }

    // MARK: Media gate or commitment

    /// Locked, with one media app, a registered re-check and no readiness: the gate shields.
    private func gateShielding() -> LockdownState {
        LockdownState(locked: true, mediaAppCount: 1, mediaSelected: "checkpoint", mediaRecheckEvents: 48)
    }

    func testMediaGateShieldSaysWhyAndKeepsTheReason() {
        let now = date(2026, 11, 17)
        XCTAssertTrue(MediaAppGate.decide(gateShielding(), now: now).shields)
        XCTAssertEqual(ShieldCause.decide(state: gateShielding(), inMediaApps: true, inLockdownApps: false, now: now), .mediaGate)
        let content = ShieldContent.make(reason: CommitmentReason("Not tonight."), cause: .mediaGate)
        XCTAssertEqual(content.title, "this app stays locked until the media filter is ready.")
        XCTAssertEqual(content.subtitle, "Not tonight.\n\ncheck the filter in openbrick.")
        XCTAssertEqual(content.closeTitle, "close")
        XCTAssertTrue(content.showsReason)
        let bare = ShieldContent.make(reason: nil, cause: .mediaGate)
        XCTAssertEqual(bare.subtitle, "check the filter in openbrick.")
        XCTAssertFalse(bare.showsReason)
    }

    func testAnythingUnclearFallsBackToThePlainReasonShield() {
        let now = date(2026, 11, 17)
        let gate = gateShielding()
        // Selections that couldn't be read.
        XCTAssertEqual(ShieldCause.decide(state: gate, inMediaApps: nil, inLockdownApps: false, now: now), .commitment)
        XCTAssertEqual(ShieldCause.decide(state: gate, inMediaApps: true, inLockdownApps: nil, now: now), .commitment)
        // No state file.
        XCTAssertEqual(ShieldCause.decide(state: nil, inMediaApps: true, inLockdownApps: false, now: now), .commitment)
        // Not a media app.
        XCTAssertEqual(ShieldCause.decide(state: gate, inMediaApps: false, inLockdownApps: false, now: now), .commitment)
        // Also in the lock-down's own choice: locked either way, so it's the person's reason.
        XCTAssertEqual(ShieldCause.decide(state: gate, inMediaApps: true, inLockdownApps: true, now: now), .commitment)
        // The gate is open (a fresh passing check) or off: the shield isn't the gate's.
        var open = gate
        open.mediaReadiness = MediaReadinessRecord(backend: "checkpoint", ready: true, at: now.addingTimeInterval(-30))
        XCTAssertFalse(MediaAppGate.decide(open, now: now).shields)
        XCTAssertEqual(ShieldCause.decide(state: open, inMediaApps: true, inLockdownApps: false, now: now), .commitment)
        var off = gate
        off.locked = false
        XCTAssertEqual(ShieldCause.decide(state: off, inMediaApps: true, inLockdownApps: false, now: now), .commitment)
        // And the plain shield is exactly the one without a cause.
        XCTAssertEqual(ShieldContent.make(reason: nil, cause: .commitment), ShieldContent.make(reason: nil))
    }

    // MARK: The counter

    func testCounterCountsPerDayAndRollsOverAtLocalMidnight() {
        let defaults = MemoryShieldDefaults()
        ShieldShownCounter.record(at: date(2026, 11, 17, 9), calendar: sydney, in: defaults)
        ShieldShownCounter.record(at: date(2026, 11, 17, 23, 59), calendar: sydney, in: defaults)
        let counts = ShieldShownCounter.record(at: date(2026, 11, 18, 0, 1), calendar: sydney, in: defaults)
        XCTAssertEqual(counts, ["2026-11-17": 2, "2026-11-18": 1])
        XCTAssertEqual(ShieldShownCounter.count(on: date(2026, 11, 17), calendar: sydney, in: defaults), 2)
        XCTAssertEqual(ShieldShownCounter.count(on: date(2026, 11, 18), calendar: sydney, in: defaults), 1)
        XCTAssertEqual(ShieldShownCounter.count(on: date(2026, 11, 19), calendar: sydney, in: defaults), 0)
        // Midnight is the phone's, not UTC's: 23:59 Sydney is 12:59 UTC the same day.
    }

    func testCounterKeepsThirtyDaysAndPrunesOlderOnes() {
        let defaults = MemoryShieldDefaults()
        let start = date(2026, 10, 1)
        for offset in 0..<40 {
            ShieldShownCounter.record(at: sydney.date(byAdding: .day, value: offset, to: start)!, calendar: sydney, in: defaults)
        }
        let counts = ShieldShownCounter.load(from: defaults)
        XCTAssertEqual(counts.count, 30)
        // The last write was 9 November: it keeps 11 October to 9 November.
        XCTAssertEqual(counts.keys.min(), "2026-10-11")
        XCTAssertEqual(counts.keys.max(), "2026-11-09")
        XCTAssertNil(counts["2026-10-10"])
    }

    func testCounterDropsFutureDaysAndJunkEntries() {
        let defaults = MemoryShieldDefaults()
        let planted = try! JSONEncoder().encode(["2026-12-25": 4, "x.com": 3, "com.example.app": 2, "2026-11-16": 5, "2026-11-15": 0])
        defaults.set(planted, forKey: ShieldDefaultsKey.shownByDay)
        XCTAssertEqual(ShieldShownCounter.load(from: defaults), ["2026-12-25": 4, "2026-11-16": 5])
        let counts = ShieldShownCounter.record(at: date(2026, 11, 17), calendar: sydney, in: defaults)
        XCTAssertEqual(counts, ["2026-11-16": 5, "2026-11-17": 1])
        // Unreadable data starts again from nothing rather than failing.
        defaults.set(Data("not json".utf8), forKey: ShieldDefaultsKey.shownByDay)
        XCTAssertEqual(ShieldShownCounter.record(at: date(2026, 11, 17), calendar: sydney, in: defaults), ["2026-11-17": 1])
    }

    func testCounterUsesGregorianDatesWhateverThePhoneCalendar() {
        let defaults = MemoryShieldDefaults()
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = sydney.timeZone
        let counts = ShieldShownCounter.record(at: date(2026, 11, 17), calendar: buddhist, in: defaults)
        XCTAssertEqual(counts, ["2026-11-17": 1])
    }

    /// Privacy: the counter stores dates and numbers and nothing else, and touches no other key.
    func testCounterNeverStoresIdentifiers() {
        let defaults = MemoryShieldDefaults()
        for offset in 0..<45 {
            ShieldShownCounter.record(at: date(2026, 10, 1).addingTimeInterval(Double(offset) * 7_200), calendar: sydney, in: defaults)
        }
        XCTAssertEqual(Array(defaults.values.keys), [ShieldDefaultsKey.shownByDay])
        let data = defaults.data(forKey: ShieldDefaultsKey.shownByDay) ?? Data()
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        XCTAssertFalse(object.isEmpty)
        for (key, value) in object {
            XCTAssertTrue(ShieldShownCounter.isDayKey(key))
            XCTAssertTrue(value is Int || value is NSNumber)
        }
        // Nothing in the stored bytes but digits, dashes and JSON punctuation.
        let allowed = Set("0123456789-{}\":,")
        XCTAssertTrue(String(decoding: data, as: UTF8.self).allSatisfy { allowed.contains($0) })
    }

    func testSharedKeysAreTheTwoListed() {
        XCTAssertEqual(ShieldDefaultsKey.all, ["still.shield.reason", "still.shield.shownByDay"])
    }
}
