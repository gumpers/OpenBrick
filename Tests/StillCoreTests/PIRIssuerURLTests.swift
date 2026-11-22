import XCTest
@testable import StillCore

final class PIRIssuerURLTests: XCTestCase {
    private func fixturePack() throws -> ListPack {
        var p = try ListStore.bundled(); p.lists = ["adult": ["adult.fixture.test"], "malware": ["malware.fixture.test"], "gambling": ["gambling.fixture.test"]]; return p
    }
    private func manifest(_ write: (URLDataset, URL) throws -> Void) throws -> [String: Any] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try write(try URLDataset(pack: fixturePack(), policy: Policy()), dir)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("url-prefilter.json"))) as? [String: Any])
    }
    func testSeparateIssuerIsWritten() throws {
        let m = try manifest { try $0.write(to: $1, serverURL: URL(string: "https://pir.fixture.test")!, issuerURL: URL(string: "https://issuer.fixture.test")!) }
        XCTAssertEqual(m["pirServerURL"] as? String, "https://pir.fixture.test")
        XCTAssertEqual(m["pirPrivacyPassIssuerURL"] as? String, "https://issuer.fixture.test")
    }
    func testLocalServiceIssuesItsOwnTokensByDefault() throws {
        let m = try manifest { try $0.write(to: $1, serverURL: URL(string: "http://127.0.0.1:18780")!) }
        XCTAssertEqual(m["pirPrivacyPassIssuerURL"] as? String, "http://127.0.0.1:18780")
    }
    func testInvalidIssuerIsRefused() throws {
        XCTAssertThrowsError(try manifest { try $0.write(to: $1, serverURL: URL(string: "https://pir.fixture.test")!, issuerURL: URL(string: "http://issuer.example.com")!) })
    }
    func testPlaceholderDetection() {
        XCTAssertTrue(PIRServiceEndpoint.isPlaceholder(URL(string: "https://configure-before-release.invalid")!))
        XCTAssertTrue(PIRServiceEndpoint.isPlaceholder(URL(string: "https://issuer.configure-before-release.invalid")!))
        XCTAssertTrue(PIRServiceEndpoint.isPlaceholder(URL(string: "https://x.invalid.")!))
        XCTAssertFalse(PIRServiceEndpoint.isPlaceholder(URL(string: "https://pir.fixture.test")!))
        XCTAssertFalse(PIRServiceEndpoint.isPlaceholder(URL(string: "https://invalid.example.com")!))
    }
    /// The checked-in manifest must name placeholder hosts for both endpoints until a domain is chosen,
    /// so a build made from it can never activate against a real-looking but unapproved service.
    func testBundledManifestUsesPlaceholdersForBothEndpoints() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Native/URLData/url-prefilter.json")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let server = try XCTUnwrap((json["pirServerURL"] as? String).flatMap(URL.init(string:)))
        let issuer = try XCTUnwrap((json["pirPrivacyPassIssuerURL"] as? String).flatMap(URL.init(string:)))
        XCTAssertTrue(PIRServiceEndpoint.isPlaceholder(server))
        XCTAssertTrue(PIRServiceEndpoint.isPlaceholder(issuer))
        XCTAssertNotEqual(server, issuer)
    }
}

final class URLDatasetValidityTests: XCTestCase {
    private func manifest(validity: TimeInterval?) throws -> [String: Any] {
        var p = try ListStore.bundled(); p.lists = ["adult": ["adult.fixture.test"]]
        let dataset = try URLDataset(pack: p, policy: Policy())
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = URL(string: "https://pir.fixture.test")!
        if let validity { try dataset.write(to: dir, serverURL: server, validity: validity) } else { try dataset.write(to: dir, serverURL: server) }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("url-prefilter.json"))) as? [String: Any])
    }
    private func days(_ m: [String: Any]) throws -> Double {
        let f = ISO8601DateFormatter()
        let start = try XCTUnwrap(f.date(from: m["generatedAt"] as? String ?? "")), end = try XCTUnwrap(f.date(from: m["expiresAt"] as? String ?? ""))
        return end.timeIntervalSince(start) / 86400
    }
    func testDefaultStaysSevenDaysAndReleaseWindowIsConfigurable() throws {
        XCTAssertEqual(try days(manifest(validity: nil)), 7, accuracy: 0.001)
        XCTAssertEqual(try days(manifest(validity: 45 * 86400)), 45, accuracy: 0.001)
    }
    func testOutOfRangeValidityIsRefused() {
        XCTAssertThrowsError(try manifest(validity: 3600))
        XCTAssertThrowsError(try manifest(validity: 121 * 86400))
    }
}
