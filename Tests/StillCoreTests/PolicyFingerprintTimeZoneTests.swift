import XCTest
@testable import StillCore

/// The bundled URL dataset is compiled once and shipped worldwide, so a new user's
/// default policy must fingerprint the same in every device time zone.
final class PolicyFingerprintTimeZoneTests: XCTestCase {
    func testDisabledScheduleDetailsDoNotChangeFingerprint() throws {
        var sydney = Policy(); sydney.schedule.timeZoneID = "Australia/Sydney"
        var newYork = sydney; newYork.schedule.timeZoneID = "America/New_York"
        newYork.schedule.startMinute = 60; newYork.schedule.endMinute = 120; newYork.schedule.weekdays = [2]; newYork.schedule.categories = [.malware]
        XCTAssertFalse(sydney.schedule.enabled)
        XCTAssertEqual(try PolicyFingerprint.value(sydney), try PolicyFingerprint.value(newYork))
    }
    func testEnabledScheduleStillChangesFingerprint() throws {
        var sydney = Policy(); sydney.schedule.enabled = true; sydney.schedule.timeZoneID = "Australia/Sydney"
        var newYork = sydney; newYork.schedule.timeZoneID = "America/New_York"
        XCTAssertNotEqual(try PolicyFingerprint.value(sydney), try PolicyFingerprint.value(newYork))
        var disabled = sydney; disabled.schedule.enabled = false
        XCTAssertNotEqual(try PolicyFingerprint.value(sydney), try PolicyFingerprint.value(disabled))
    }
    /// The fingerprint alone can't catch a stale list: the bundled binary must be exactly what the
    /// bundled pack and default policy compile to today.
    func testBundledBinaryMatchesAFreshCompile() throws {
        let urlData = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Native/URLData")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: urlData.appendingPathComponent("url-prefilter.json"))) as? [String: Any])
        let dataset = try URLDataset(pack: ListStore.bundled(), policy: Policy())
        let fresh = try XCTUnwrap(dataset.bloom.data)
        XCTAssertEqual(json["sha256"] as? String, ListStore.digest(fresh))
        XCTAssertEqual(try Data(contentsOf: urlData.appendingPathComponent("prefilter.bin")), fresh)
        XCTAssertEqual(json["entryCount"] as? Int, dataset.keywords.count)
    }
    func testBundledDatasetMatchesDefaultPolicyInAnyTimeZone() throws {
        let manifest = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Native/URLData/url-prefilter.json")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        for zone in ["Australia/Sydney", "America/Los_Angeles", "Europe/London", "Asia/Tokyo", "UTC"] {
            var policy = Policy(); policy.schedule.timeZoneID = zone
            XCTAssertEqual(json["policyFingerprint"] as? String, try PolicyFingerprint.value(policy), zone)
        }
    }
}
