import XCTest
@testable import StillCore

final class PolicyTests: XCTestCase {
    let index = DomainIndex(entries: [.adult: ["adult.fixture.test"], .malware: ["bad.fixture.test", "overlap.fixture.test"], .gambling: ["casino.fixture.test", "overlap.fixture.test"]])
    let now = ISO8601DateFormatter().date(from: "2026-10-23T12:00:00Z")!
    func decision(_ host: String, _ policy: Policy = Policy()) -> Decision { PolicyEngine(index: index).decide(host, policy: policy, at: now) }
    func testBundledCategoryBlocksAutomatically() { XCTAssertEqual(decision("adult.fixture.test").action, .block) }
    func testSubdomainsMatchButSimilarSuffixDoesNot() {
        XCTAssertEqual(decision("a.adult.fixture.test").action, .block)
        XCTAssertEqual(decision("notadult.fixture.test").action, .allow)
        XCTAssertEqual(decision("adult.fixture.test.evil.test").action, .allow)
    }
    func testThreatCategoryWinsOverlap() { XCTAssertEqual(decision("overlap.fixture.test").category, .malware) }
    func testDisabledCategoryCannotHideAnotherEnabledMatch() {
        var p = Policy(); p.blockedCategories = [.gambling]
        XCTAssertEqual(decision("overlap.fixture.test", p).action, .block)
        XCTAssertEqual(decision("overlap.fixture.test", p).category, .gambling)
    }
    func testDisabledCategoryAllows() { var p = Policy(); p.blockedCategories.remove(.adult); XCTAssertEqual(decision("adult.fixture.test", p).action, .allow) }
    func testAllowExceptionOverridesList() throws {
        var p = Policy(); p.exceptions = [try ExceptionRule(host: "adult.fixture.test", action: .allow)]
        XCTAssertEqual(decision("adult.fixture.test", p).action, .allow)
    }
    func testExplicitBlockWinsOverAllowRegardlessOfOrder() throws {
        var p = Policy(); p.exceptions = [try ExceptionRule(host: "fixture.test", action: .allow), try ExceptionRule(host: "adult.fixture.test", action: .block)]
        XCTAssertEqual(decision("adult.fixture.test", p).source, "Exception")
        XCTAssertEqual(decision("adult.fixture.test", p).action, .block)
        p.exceptions.reverse(); XCTAssertEqual(decision("adult.fixture.test", p).action, .block)
    }
    func testExpiredExceptionDoesNotApply() throws {
        var p = Policy(); p.exceptions = [try ExceptionRule(host: "adult.fixture.test", action: .allow, expiresAt: now)]
        XCTAssertEqual(decision("adult.fixture.test", p).action, .block)
    }
    func testExactOnlyException() throws {
        var p = Policy(); p.exceptions = [try ExceptionRule(host: "adult.fixture.test", action: .allow, includesSubdomains: false)]
        XCTAssertEqual(decision("a.adult.fixture.test", p).action, .block)
    }
    func testRecoveryOverridesExplicitBlockAndExpires() throws {
        var p = Policy(); p.exceptions = [try ExceptionRule(host: "fixture.test", action: .block)]; p.recoveryUntil = now.addingTimeInterval(300)
        XCTAssertEqual(decision("adult.fixture.test", p).source, "Recovery")
        XCTAssertEqual(decision("adult.fixture.test", p).action, .allow)
        p.recoveryUntil = now; XCTAssertEqual(decision("adult.fixture.test", p).action, .block)
    }
    func testInvalidLongRecoveryDoesNotDisableFiltering() { var p = Policy(); p.recoveryUntil = now.addingTimeInterval(901); XCTAssertEqual(decision("adult.fixture.test", p).action, .block) }
    func testUnknownBalancedAllowsWithUncertainty() { let d = decision("new.fixture.test"); XCTAssertEqual(d.action, .allow); XCTAssertTrue(d.isUncertain) }
    func testFreshInstallGetsThreeCategoriesButUpdatesKeepTheirDefault() {
        XCTAssertEqual(Policy.initial(existingFiles: []).blockedCategories, [.adult, .malware, .gambling])
        for file in Policy.priorStateFiles {
            XCTAssertEqual(Policy.initial(existingFiles: [file]).blockedCategories, [.adult, .malware], file)
        }
        XCTAssertEqual(Policy.initial(existingFiles: ["unrelated.json"]), Policy())
        var legacy = Policy(); legacy.blockedCategories = [.adult, .malware]
        XCTAssertEqual(Policy.legacyDefault, legacy)
    }
    func testCautiousBlocksStrongClueOnlyForSelectedCategory() {
        var p = Policy(); p.unknownMode = .cautious; p.blockedCategories.remove(.gambling)
        XCTAssertEqual(decision("porn.new.fixture.test", p).action, .block)
        XCTAssertEqual(decision("casino.new.fixture.test", p).action, .allow)
        p.blockedCategories.insert(.gambling); XCTAssertEqual(decision("casino.new.fixture.test", p).action, .block)
    }
    func testHealthFalsePositiveRemainsAllowed() {
        var p = Policy(); p.unknownMode = .cautious
        XCTAssertEqual(decision("sexual-health.fixture.test", p).action, .allow)
        XCTAssertEqual(decision("breast-cancer.fixture.test", p).action, .allow)
        XCTAssertEqual(decision("classical-art.fixture.test", p).action, .allow)
    }
    func testStrictUnknownCanBeRecoveredByException() throws {
        var p = Policy(); p.unknownMode = .strict; XCTAssertEqual(decision("new.fixture.test", p).action, .block)
        p.exceptions = [try ExceptionRule(host: "new.fixture.test", action: .allow)]; XCTAssertEqual(decision("new.fixture.test", p).action, .allow)
    }
    func testScheduleAddsCategoryButAllowExceptionWins() throws {
        var p = Policy(); p.schedule.enabled = true; p.schedule.startMinute = 0; p.schedule.endMinute = 0
        XCTAssertEqual(decision("casino.fixture.test", p).source, "Schedule")
        p.exceptions = [try ExceptionRule(host: "casino.fixture.test", action: .allow)]; XCTAssertEqual(decision("casino.fixture.test", p).action, .allow)
    }
    func testNormalizationStripsPathQueryAndCase() throws {
        XCTAssertEqual(try Domain.normalize(" HTTPS://Adult.Fixture.Test./private?secret=yes "), "adult.fixture.test")
        XCTAssertEqual(try ExceptionRule(host: "https://example.com/private?x=1", action: .allow).host, "example.com")
    }
    func testInvalidDestinationsAreRejected() {
        for value in ["", "a..test", "http://user:password@example.com", "file:///etc/passwd", "a.test\\@b.test", "a.test%00.evil", "-bad.test", "a.test\nattack.test"] { XCTAssertThrowsError(try Domain.normalize(value), value) }
    }
    func testIDNIsPunycode() throws { XCTAssertEqual(try Domain.normalize("bücher.de"), "xn--bcher-kva.de") }
    func testPolicyCodableRoundTrip() throws { var p = Policy(); p.exceptions = [try ExceptionRule(host: "example.com", action: .allow)]; XCTAssertEqual(try JSONDecoder().decode(Policy.self, from: JSONEncoder().encode(p)), p) }
    func testTwentyThousandDecisions() {
        let engine = PolicyEngine(index: index), policy = Policy(), start = Date()
        for _ in 0..<20_000 { _ = engine.decide("a.adult.fixture.test", policy: policy, at: now) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "20k host decisions should take less than 3 seconds on this host")
    }
    func testNoConsentNeverInvokesModel() async { let result = await LocalModel.classify(host: "new.fixture.test", consent: false); XCTAssertEqual(result, "Unknown · local AI is off") }
}

final class ScheduleTests: XCTestCase {
    func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    func testOvernightWeekdayBelongsToStartingDay() {
        var s = FocusSchedule(); s.enabled = true; s.weekdays = [6]; s.timeZoneID = "UTC"
        XCTAssertTrue(s.active(at: date("2026-10-23T22:00:00Z"))) // Friday
        XCTAssertTrue(s.active(at: date("2026-10-24T06:59:00Z")))
        XCTAssertFalse(s.active(at: date("2026-10-24T07:00:00Z")))
        XCTAssertFalse(s.active(at: date("2026-10-24T22:00:00Z")))
    }
    func testDaytimeBoundariesAndDisabled() {
        var s = FocusSchedule(); s.enabled = true; s.timeZoneID = "UTC"; s.startMinute = 9 * 60; s.endMinute = 17 * 60
        XCTAssertFalse(s.active(at: date("2026-10-23T08:59:00Z")))
        XCTAssertTrue(s.active(at: date("2026-10-23T09:00:00Z")))
        XCTAssertFalse(s.active(at: date("2026-10-23T17:00:00Z")))
        s.enabled = false; XCTAssertFalse(s.active(at: date("2026-10-23T12:00:00Z")))
    }
    func testSydneyDSTUsesWallClock() {
        var s = FocusSchedule(); s.enabled = true; s.timeZoneID = "Australia/Sydney"; s.startMinute = 22 * 60; s.endMinute = 7 * 60
        XCTAssertTrue(s.active(at: date("2026-10-03T16:30:00Z"))) // spring-forward local 03:30
        XCTAssertTrue(s.active(at: date("2026-04-04T15:30:00Z"))) // repeated 02:30
        XCTAssertTrue(s.active(at: date("2026-04-04T16:30:00Z")))
    }
    func testInvalidConfigurationFailsInactive() {
        var s = FocusSchedule(); s.enabled = true; s.timeZoneID = "Missing/Zone"; XCTAssertFalse(s.active(at: Date()))
        s.timeZoneID = "UTC"; s.startMinute = -1; XCTAssertFalse(s.active(at: Date()))
    }
}
