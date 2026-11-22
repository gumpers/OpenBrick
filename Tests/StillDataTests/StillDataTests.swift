import Foundation
import XCTest
@testable import StillData
import StillMedia

final class StillDataTests: XCTestCase {
    struct TestSigner: SignatureVerifier {
        let key: UInt8
        func sign(_ message: Data) -> Data {
            Data(Digest.sha256(message + Data([key])).bytes)
        }
        func verify(signature: Data, message: Data) throws -> Bool {
            signature == sign(message)
        }
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func bundle(sequence: UInt64 = 1, expires: Int64 = 1_800_100_000,
                        artifact: Data = Data("hello".utf8), table: MediaHostTable? = nil) throws -> (Data, Data, [String: Data]) {
        var files = ["example.txt": artifact]
        if let table { files["media-hosts.json"] = try JSONEncoder().encode(table) }
        let entries = files.keys.sorted().map { name in
            DataArtifact(name: name, size: files[name]!.count, sha256: Digest.sha256(files[name]!).hex,
                         mediaType: name.hasSuffix(".json") ? "application/json" : "text/plain")
        }
        let manifest = DataManifest(sequence: sequence, createdAt: Int64(now.timeIntervalSince1970) - 10,
                                     expiresAt: expires, artifacts: entries)
        let bytes = try manifest.canonicalBytes()
        return (bytes, TestSigner(key: 7).sign(bytes), files)
    }

    private func verifier(_ key: UInt8 = 7, limits: DataLimits = DataLimits()) -> DataBundleVerifier {
        DataBundleVerifier(signatureVerifier: TestSigner(key: key), limits: limits)
    }

    func testTamperedArtifactIsRejected() throws {
        let (manifest, signature, _) = try bundle()
        XCTAssertThrowsError(try verifier().verify(manifestBytes: manifest, signature: signature,
                                                   artifacts: ["example.txt": Data("changed".utf8)], now: now)) {
            XCTAssertEqual($0 as? DataVerificationError, .invalidArtifact)
        }
    }

    func testWrongKeyIsRejected() throws {
        let (manifest, signature, files) = try bundle()
        XCTAssertThrowsError(try verifier(9).verify(manifestBytes: manifest, signature: signature, artifacts: files, now: now)) {
            XCTAssertEqual($0 as? DataVerificationError, .invalidSignature)
        }
    }

    func testReplayedOlderSequenceIsRejectedAndLastGoodRemains() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DataStore(url: root.appendingPathComponent("current.json"), verifier: verifier())
        let first = try bundle(sequence: 2)
        try store.install(manifestBytes: first.0, signature: first.1, artifacts: first.2, now: now)
        let old = try bundle(sequence: 1)
        XCTAssertThrowsError(try store.install(manifestBytes: old.0, signature: old.1, artifacts: old.2, now: now)) {
            XCTAssertEqual($0 as? DataVerificationError, .rollback)
        }
        XCTAssertEqual(try store.load()?.manifest.sequence, 2)
        XCTAssertThrowsError(try store.install(manifestBytes: first.0, signature: first.1, artifacts: first.2, now: now)) {
            XCTAssertEqual($0 as? DataVerificationError, .rollback)
        }
        let next = try bundle(sequence: 3, artifact: Data("new".utf8))
        try store.install(manifestBytes: next.0, signature: next.1, artifacts: next.2, now: now)
        XCTAssertEqual(try store.load()?.artifacts["example.txt"], Data("new".utf8))
    }

    func testExpiredManifestIsRejected() throws {
        let (manifest, signature, files) = try bundle(expires: Int64(now.timeIntervalSince1970) - 1)
        XCTAssertThrowsError(try verifier().verify(manifestBytes: manifest, signature: signature, artifacts: files, now: now)) {
            XCTAssertEqual($0 as? DataVerificationError, .expired)
        }
    }

    func testOversizedFileIsRejected() throws {
        let data = Data(repeating: 1, count: 10)
        let (manifest, signature, files) = try bundle(artifact: data)
        let small = DataLimits(artifactBytes: 4, totalArtifactBytes: 4)
        XCTAssertThrowsError(try verifier(limits: small).verify(manifestBytes: manifest, signature: signature, artifacts: files, now: now)) {
            XCTAssertEqual($0 as? DataVerificationError, .tooLarge)
        }
    }

    func testOutOfZoneHostIsRejected() throws {
        let table = MediaHostTable(platforms: [.init(name: "unsafe", hosts: ["example.com"])])
        let (manifest, signature, files) = try bundle(table: table)
        XCTAssertThrowsError(try verifier().verify(manifestBytes: manifest, signature: signature, artifacts: files, now: now)) {
            XCTAssertEqual($0 as? DataVerificationError, .outOfZone)
        }
    }

    func testHostTableConvertsAndRejectsChangedZones() throws {
        let table = MediaHostTable(PlatformTable.default)
        let converted = try table.platformTable()
        XCTAssertEqual(converted.platforms.map(\.name), PlatformTable.default.platforms.map(\.name))
        XCTAssertEqual(converted.platforms.flatMap { $0.hosts.map(\.description) }, PlatformTable.default.platforms.flatMap { $0.hosts.map(\.description) })
        let changed = MediaHostTable(zones: ["example.com"], platforms: table.platforms)
        XCTAssertThrowsError(try changed.platformTable()) {
            XCTAssertEqual($0 as? DataVerificationError, .invalidHostTable)
        }
    }
}
