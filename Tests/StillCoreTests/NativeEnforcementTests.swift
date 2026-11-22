import XCTest
@testable import StillCore

final class NativeEnforcementTests: XCTestCase {
    func testCanonicalPolicyFingerprintIsStableAndChangesWithEnforcement() throws {
        var p = Policy(); p.blockedCategories = Set([.adult, .malware]); p.schedule.weekdays = Set([7, 1, 3])
        p.exceptions = [try ExceptionRule(host: "health.fixture.test", action: .allow), try ExceptionRule(host: "deny.fixture.test", action: .block)]
        var reordered = p; reordered.blockedCategories = Set([.malware, .adult]); reordered.schedule.weekdays = Set([3, 1, 7]); reordered.exceptions.reverse()
        XCTAssertEqual(try PolicyFingerprint.value(p), try PolicyFingerprint.value(reordered))
        reordered.unknownMode = .strict
        XCTAssertNotEqual(try PolicyFingerprint.value(p), try PolicyFingerprint.value(reordered))
    }
    func testNativeProbePlanIsBoundedAndOriginReallyServes() async throws {
        let origin = try NativeProbeOrigin(); try await origin.start(); defer { origin.stop() }
        let session = URLSession(configuration: .ephemeral); defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: URL(string: "http://127.0.0.1:\(origin.port)/control")!)
        XCTAssertEqual(data, Data("SAFE".utf8)); XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200); XCTAssertEqual(origin.requests, 1)
        var plan = NativeProbePlan(denyPort: origin.port, allowPort: origin.port == 60000 ? 60001 : 60000)
        XCTAssertTrue(plan.valid()); plan.expiresAt = Date().addingTimeInterval(90); XCTAssertFalse(plan.valid())
        plan.expiresAt = Date().addingTimeInterval(-1); XCTAssertFalse(plan.valid())
    }
    func testAllTruncatedClientHelloPrefixesAreBounded() {
        let bytes = hello("adult.fixture.test")
        for length in 0..<bytes.count { if case .hostname = NetworkPrelude.inspect(Data(bytes.prefix(length))) { XCTFail("Incomplete ClientHello must not classify"); return } }
    }
    func testIPMetadataAndBenignPublicDomains() throws {
        XCTAssertTrue(NetworkPrelude.isIPAddress("127.0.0.1")); XCTAssertTrue(NetworkPrelude.isIPAddress("[::1]")); XCTAssertTrue(NetworkPrelude.isIPAddress("2001:db8::1")); XCTAssertFalse(NetworkPrelude.isIPAddress("health.fixture.test"))
        let engine = PolicyEngine(index: try ListStore.bundled().index)
        let benign = ["who.int", "nhs.uk", "medlineplus.gov", "plannedparenthood.org", "wikipedia.org", "britannica.com", "metmuseum.org", "tate.org.uk", "nationalgallery.org.uk", "rijksmuseum.nl"]
        for host in benign { XCTAssertEqual(engine.decide(host, policy: Policy()).action, .allow, host) }
    }
    func testURLDatasetBindsToRegisteredAppIdentity() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("still-id-" + UUID().uuidString)
        let dataset = try URLDataset(pack: fixturePack(), policy: Policy())
        try dataset.write(to: directory, serverURL: URL(string: "http://127.0.0.1:18780")!, appBundleIdentifier: "dev.fixture.still")
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("url-prefilter.json"))) as! [String: Any]
        XCTAssertEqual(manifest["appBundleIdentifier"] as? String, "dev.fixture.still")
        XCTAssertEqual(manifest["pirUsecase"] as? String, "dev.fixture.still.url.filtering")
        XCTAssertFalse(URLDataset.validBundleIdentifier("../invalid")); XCTAssertFalse(URLDataset.validBundleIdentifier("dev..invalid"))
        XCTAssertThrowsError(try dataset.write(to: directory, serverURL: URL(string: "https://service.fixture.test")!, appBundleIdentifier: "invalid/root"))
    }
    func hello(_ host: String, ech: Bool = false) -> Data {
        func length(_ n: Int) -> [UInt8] { [UInt8(n >> 8), UInt8(n & 255)] }
        let name = Array(host.utf8)
        let sni = length(name.count + 3) + [0] + length(name.count) + name
        var extensions = [UInt8(0), 0] + length(sni.count) + sni
        if ech { extensions += [0xfe, 0x0d, 0, 1, 0] }
        let body = [UInt8(3), 3] + Array(repeating: UInt8(0), count: 32) + [0, 0, 2, 0x13, 1, 1, 0] + length(extensions.count) + extensions
        let handshake = [UInt8(1), 0] + length(body.count) + body
        return Data([22, 3, 3] + length(handshake.count) + handshake)
    }
    func testTLSHostnameBeforeReleasingClientHello() {
        XCTAssertEqual(NetworkPrelude.inspect(hello("adult.fixture.test")), .hostname("adult.fixture.test", source: "TLS SNI"))
        XCTAssertEqual(NetworkPrelude.inspect(Data(hello("adult.fixture.test").prefix(15))), .needMore)
    }
    func testECHIsExplicitlyUninspectable() { XCTAssertEqual(NetworkPrelude.inspect(hello("outer.fixture.test", ech: true)), .unavailable("Encrypted ClientHello hides the requested hostname")) }
    func testHTTPAndMalformedBoundaries() {
        XCTAssertEqual(NetworkPrelude.inspect(Data("GET / HTTP/1.1\r\nHost: health.fixture.test\r\n\r\n".utf8)), .hostname("health.fixture.test", source: "HTTP Host"))
        XCTAssertEqual(NetworkPrelude.inspect(Data([1, 2, 3])), .unavailable("No supported hostname metadata"))
        XCTAssertEqual(NetworkPrelude.inspect(Data(repeating: 22, count: 65_537)), .unavailable("Metadata exceeds inspection limit"))
    }
    func testFragmentedTLSRecords() {
        let full = Array(hello("adult.fixture.test")), body = Array(full.dropFirst(5)), cut = 18
        let first = [UInt8(22), 3, 3, 0, UInt8(cut)] + body.prefix(cut)
        let rest = body.count - cut
        let second = [UInt8(22), 3, 3, UInt8(rest >> 8), UInt8(rest & 255)] + body.dropFirst(cut)
        XCTAssertEqual(NetworkPrelude.inspect(Data(first + second)), .hostname("adult.fixture.test", source: "TLS SNI"))
    }
    func testApplePublishedHashVectors() {
        XCTAssertEqual(Data("hello".utf8).fnvHash(), 0x4f9f2cab)
        XCTAssertEqual(Data("hello".utf8).murmurHash3(seed: 0), 0x248bfa47)
    }
    func fixturePack() throws -> ListPack { var p = try ListStore.bundled(); p.lists = ["adult": ["adult.fixture.test"], "malware": ["malware.fixture.test"], "gambling": ["gambling.fixture.test"]]; return p }
    func testDefaultPolicyAndDatasetShareAllThreeCategories() throws {
        let policy = Policy()
        XCTAssertEqual(policy.blockedCategories, Set([.adult, .malware, .gambling]))
        XCTAssertEqual(policy.unknownMode, .balanced)
        XCTAssertFalse(policy.schedule.enabled)
        let dataset = try URLDataset(pack: fixturePack(), policy: policy)
        XCTAssertEqual(dataset.policyFingerprint, try PolicyFingerprint.value(policy))
        for host in ["adult.fixture.test", "malware.fixture.test", "gambling.fixture.test"] {
            XCTAssertTrue(dataset.keywords.contains(host))
            XCTAssertTrue(dataset.bloomContains(host))
        }
    }
    func testSameKeysDriveBloomAndPIRAndWholeDomainExceptions() throws {
        var policy = Policy(); policy.exceptions = [try ExceptionRule(host: "adult.fixture.test", action: .allow)]
        let dataset = try URLDataset(pack: fixturePack(), policy: policy)
        XCTAssertFalse(dataset.keywords.contains("adult.fixture.test")); XCTAssertTrue(dataset.keywords.contains("malware.fixture.test"))
        XCTAssertTrue(dataset.keywords.allSatisfy { dataset.bloomContains($0) })
        XCTAssertTrue(dataset.keywords.contains(URLDataset.probeKeyword))
    }
    func testKeysMatchSystemLookupWithoutLeadingWWW() throws {
        var pack = try fixturePack(); pack.lists["adult"] = ["www.adult.fixture.test", "adult.fixture.test"]
        let dataset = try URLDataset(pack: pack, policy: Policy())
        // Verified on device: the system strips "www." before lookup, so these keys never match.
        XCTAssertFalse(dataset.keywords.contains { $0.hasPrefix("www.") })
        XCTAssertEqual(dataset.keywords.filter { $0 == "adult.fixture.test" }.count, 1)
        XCTAssertEqual(URLDataset.probeKeyword, "apple.com/url-filter-test")
        XCTAssertEqual(URLDataset.systemKey("www.example.com/a"), "example.com/a")
        XCTAssertEqual(URLDataset.systemKey("wwwexample.com"), "wwwexample.com")
    }
    func testShardCountIsPowerOfTwoNearFiftyThousandRows() {
        XCTAssertEqual(URLDataset.shardCount(forEntries: 4), 1)
        XCTAssertEqual(URLDataset.shardCount(forEntries: 50_000), 1)
        XCTAssertEqual(URLDataset.shardCount(forEntries: 50_001), 2)
        XCTAssertEqual(URLDataset.shardCount(forEntries: 290_419), 8)
        XCTAssertEqual(URLDataset.shardCount(forEntries: Int.max / 2), 65_536)
    }
    func testProbeHostIsARealBlockedEntryInSystemKeyForm() throws {
        var pack = try fixturePack(); pack.lists["adult"] = ["www.zeta.fixture.test", "alpha.fixture.test"]
        var policy = Policy(); policy.blockedCategories = [.adult]
        // Deterministic (sorted) and stripped of a leading "www." like the shipped dataset keys.
        XCTAssertEqual(URLDataset.probeHost(pack: pack, policy: policy), "alpha.fixture.test")
        policy.blockedCategories = [.malware]
        XCTAssertEqual(URLDataset.probeHost(pack: pack, policy: policy), "malware.fixture.test")
        policy.blockedCategories = []
        XCTAssertNil(URLDataset.probeHost(pack: pack, policy: policy))
        XCTAssertNil(URLDataset.probeHost(pack: nil, policy: Policy()))
    }
    func testUnrepresentableNativePolicyIsRejected() throws {
        let pack = try fixturePack()
        var policy = Policy(); policy.unknownMode = .strict; XCTAssertThrowsError(try URLDataset(pack: pack, policy: policy))
        policy = Policy(); policy.schedule.enabled = true; XCTAssertThrowsError(try URLDataset(pack: pack, policy: policy))
        policy = Policy(); policy.exceptions = [try ExceptionRule(host: "child.adult.fixture.test", action: .allow)]; XCTAssertThrowsError(try URLDataset(pack: pack, policy: policy))
    }
}
