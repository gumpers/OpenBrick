import XCTest
@testable import StillCore

final class URLDatasetFreshnessTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    func testStates() {
        XCTAssertEqual(URLDatasetFreshness.state(expiresAt: now.addingTimeInterval(30 * 86400), now: now), .current)
        XCTAssertEqual(URLDatasetFreshness.state(expiresAt: now.addingTimeInterval(14 * 86400), now: now), .current)
        XCTAssertEqual(URLDatasetFreshness.state(expiresAt: now.addingTimeInterval(14 * 86400 - 1), now: now), .ageing(daysLeft: 14))
        XCTAssertEqual(URLDatasetFreshness.state(expiresAt: now.addingTimeInterval(3600), now: now), .ageing(daysLeft: 1))
        XCTAssertEqual(URLDatasetFreshness.state(expiresAt: now, now: now), .expired)
        XCTAssertEqual(URLDatasetFreshness.state(expiresAt: nil, now: now), .unknown)
    }
    func testOnlyCurrentIsSilent() {
        XCTAssertNil(URLDatasetFreshness.current.message)
        XCTAssertEqual(URLDatasetFreshness.ageing(daysLeft: 1).message, "Website list out of date in 1 day. Update OpenBrick to keep it current.")
        XCTAssertTrue(URLDatasetFreshness.expired.message?.contains("If website filtering is on") == true)
        XCTAssertEqual(URLDatasetFreshness.expired.readinessMessage, "Website list expired. Update OpenBrick before turning it on.")
        XCTAssertEqual(URLDatasetFreshness.ageing(daysLeft: 3).readinessMessage, URLDatasetFreshness.ageing(daysLeft: 3).message)
        XCTAssertNil(URLDatasetFreshness.current.readinessMessage)
        XCTAssertNotNil(URLDatasetFreshness.unknown.message)
    }
}
