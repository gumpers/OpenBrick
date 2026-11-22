import Foundation
import CryptoKit

/// Standalone synthetic boundary tests. No provider is started and no network is used.
@main
struct ArtifactValidationTests {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let bytes = Data([0b00000001])
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let formatter = ISO8601DateFormatter()
        let baseline: [String: Any] = [
            "schemaVersion": 1, "appBundleIdentifier": "dev.openbrick.still.phone-protection", "pirUsecase": "dev.openbrick.still.phone-protection.url.filtering",
            "format": URLPrefilterArtifact.format,
            "datasetRevision": String(repeating: "a", count: 40),
            "generatedAt": formatter.string(from: now.addingTimeInterval(-60)),
            "expiresAt": formatter.string(from: now.addingTimeInterval(3600)),
            "binaryFilename": "prefilter.bin", "sha256": digest,
            "bitCount": 8, "hashCount": 1, "murmurSeed": 0,
            "pirServerURL": "https://pir.fixture.test",
            "pirPrivacyPassIssuerURL": "https://issuer.fixture.test"
        ]
        func encoded(_ value: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        }
        let artifact = try URLPrefilterArtifact.validate(manifestData: encoded(baseline), binary: bytes, at: now)
        precondition(artifact.bytes == bytes)
        var checks = 1
        for host in ["127.0.0.1", "localhost", "[::1]", "my-mac.local", "192.168.1.2", "10.1.2.3", "172.16.0.1", "100.64.0.22"] {
            var local = baseline; local["pirServerURL"] = "http://\(host):8080"
            _ = try URLPrefilterArtifact.validate(manifestData: encoded(local), binary: bytes, at: now); checks += 1
        }
        func rejects(_ key: String, _ replacement: Any, from base: [String: Any]? = nil, allowExpired: Bool = false) throws {
            var changed = base ?? baseline
            changed[key] = replacement
            do {
                _ = try URLPrefilterArtifact.validate(manifestData: encoded(changed), binary: bytes, at: now, allowExpired: allowExpired)
                throw TestFailure.acceptedInvalidInput(key)
            } catch is TestFailure {
                throw TestFailure.acceptedInvalidInput(key)
            } catch { checks += 1 }
        }
        try rejects("appBundleIdentifier", "../invalid")
        try rejects("pirUsecase", "other.app.url.filtering")
        try rejects("schemaVersion", 2)
        try rejects("format", "json-domain-list")
        try rejects("binaryFilename", "../preferences.json")
        try rejects("expiresAt", formatter.string(from: now))
        // The bundled copy keeps blocking after expiry; integrity checks still apply.
        var expired = baseline; expired["expiresAt"] = formatter.string(from: now.addingTimeInterval(-86400)); expired["generatedAt"] = formatter.string(from: now.addingTimeInterval(-90 * 86400))
        let stale = try URLPrefilterArtifact.validate(manifestData: encoded(expired), binary: bytes, at: now, allowExpired: true)
        precondition(stale.isExpired(at: now)); checks += 1
        try rejects("sha256", String(repeating: "0", count: 64), from: expired, allowExpired: true)
        try rejects("pirServerURL", "http://pir.fixture.test:8080", from: expired, allowExpired: true)
        try rejects("generatedAt", formatter.string(from: now), from: expired, allowExpired: true) // expiresAt must follow generatedAt
        try rejects("generatedAt", formatter.string(from: now.addingTimeInterval(3600)))
        try rejects("bitCount", 9)
        try rejects("hashCount", 0)
        try rejects("hashCount", 33)
        try rejects("sha256", String(repeating: "0", count: 64))
        for host in ["pir.fixture.test", "100.128.0.1", "172.32.0.1", "8.8.8.8", "mac.local.example.com"] {
            try rejects("pirServerURL", "http://\(host):8080")
        }
        try rejects("pirServerURL", "https://user:secret@pir.fixture.test")
        try rejects("pirPrivacyPassIssuerURL", "http://issuer.fixture.test:8080")
        try rejects("pirPrivacyPassIssuerURL", "https://user:secret@issuer.fixture.test")
        try rejects("pirPrivacyPassIssuerURL", "https://issuer.fixture.test/?q=1")
        do {
            var missing = baseline; missing.removeValue(forKey: "pirPrivacyPassIssuerURL")
            _ = try URLPrefilterArtifact.validate(manifestData: encoded(missing), binary: bytes, at: now)
            throw TestFailure.acceptedInvalidInput("missing issuer")
        } catch is TestFailure {
            throw TestFailure.acceptedInvalidInput("missing issuer")
        } catch { checks += 1 }
        try rejects("datasetRevision", "untrusted")
        do {
            _ = try URLPrefilterArtifact.validate(manifestData: Data(repeating: 32, count: 16_385), binary: bytes, at: now)
            throw TestFailure.acceptedInvalidInput("oversize manifest")
        } catch is TestFailure {
            throw TestFailure.acceptedInvalidInput("oversize manifest")
        } catch { checks += 1 }
        do {
            _ = try URLPrefilterArtifact.load(bundle: .main, at: now)
            throw TestFailure.acceptedInvalidInput("missing bundled artifact / unconfigured group")
        } catch URLArtifactError.missingArtifact { checks += 1 }
        // Startup pairing: unreadable saved fields are tolerated; contradictions are refused.
        let own = "dev.openbrick.still.phone-protection.url-filter"
        let m = artifact.manifest
        precondition(URLFilterPairing.problem(manifest: m, ownIdentifier: own, savedControlProvider: nil, savedServerURL: nil, savedIssuerURL: nil) == nil)
        precondition(URLFilterPairing.problem(manifest: m, ownIdentifier: own, savedControlProvider: own, savedServerURL: m.pirServerURL, savedIssuerURL: nil) == nil)
        precondition(URLFilterPairing.problem(manifest: m, ownIdentifier: nil, savedControlProvider: nil, savedServerURL: nil, savedIssuerURL: nil) != nil)
        precondition(URLFilterPairing.problem(manifest: m, ownIdentifier: "com.other.url-filter", savedControlProvider: nil, savedServerURL: nil, savedIssuerURL: nil) != nil)
        precondition(URLFilterPairing.problem(manifest: m, ownIdentifier: own, savedControlProvider: "com.other.url-filter", savedServerURL: nil, savedIssuerURL: nil) != nil)
        precondition(URLFilterPairing.problem(manifest: m, ownIdentifier: own, savedControlProvider: nil, savedServerURL: URL(string: "https://other.fixture.test")!, savedIssuerURL: nil) != nil)
        precondition(URLFilterPairing.problem(manifest: m, ownIdentifier: own, savedControlProvider: own, savedServerURL: m.pirServerURL, savedIssuerURL: m.pirPrivacyPassIssuerURL) == nil)
        precondition(URLFilterPairing.problem(manifest: m, ownIdentifier: own, savedControlProvider: nil, savedServerURL: nil, savedIssuerURL: URL(string: "https://other-issuer.fixture.test")!) != nil)
        checks += 8
        if CommandLine.arguments.count > 1 {
            let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            _ = try URLPrefilterArtifact.validate(manifestData: Data(contentsOf: directory.appendingPathComponent("url-prefilter.json")), binary: Data(contentsOf: directory.appendingPathComponent("prefilter.bin")))
            checks += 1
        }
        print("PASS: \(checks) synthetic artifact validation checks; no extension activation or PIR test")
    }

    enum TestFailure: Error { case acceptedInvalidInput(String) }
}
