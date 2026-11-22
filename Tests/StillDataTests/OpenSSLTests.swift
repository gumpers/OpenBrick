#if os(macOS) || os(Linux)
import Foundation
import XCTest
@testable import StillData

final class OpenSSLTests: XCTestCase {
    func testPublishedBundleWithRealSignature() throws {
        guard let path = ProcessInfo.processInfo.environment["STILL_DATA_OUT"] else {
            throw XCTSkip("set STILL_DATA_OUT using scripts/test-data-openssl.sh")
        }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        let manifest = try Data(contentsOf: dir.appendingPathComponent("manifest.json"))
        let signature = try Data(contentsOf: dir.appendingPathComponent("manifest.sig"))
        let entries = try JSONDecoder().decode(DataManifest.self, from: manifest).artifacts
        var files: [String: Data] = [:]
        for entry in entries { files[entry.name] = try Data(contentsOf: dir.appendingPathComponent(entry.name)) }
        let verifier = DataBundleVerifier(signatureVerifier: OpenSSLVerifier(key: dir.appendingPathComponent("public.pem")))
        let result = try verifier.verify(manifestBytes: manifest, signature: signature, artifacts: files)
        XCTAssertEqual(result.manifest.sequence, 1)
        let wrong = DataBundleVerifier(signatureVerifier: OpenSSLVerifier(key: dir.appendingPathComponent("wrong-public.pem")))
        XCTAssertThrowsError(try wrong.verify(manifestBytes: manifest, signature: signature, artifacts: files)) {
            XCTAssertEqual($0 as? DataVerificationError, .invalidSignature)
        }
        files["prefilter.bin"] = Data("tampered".utf8)
        XCTAssertThrowsError(try verifier.verify(manifestBytes: manifest, signature: signature, artifacts: files)) {
            XCTAssertEqual($0 as? DataVerificationError, .invalidArtifact)
        }
    }
}
private struct OpenSSLVerifier: SignatureVerifier {
    let key: URL
    func verify(signature: Data, message: Data) throws -> Bool {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let messageURL = temp.appendingPathComponent("message")
        let signatureURL = temp.appendingPathComponent("signature")
        try message.write(to: messageURL)
        try signature.write(to: signatureURL)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["openssl", "dgst", "-sha256", "-verify", key.path, "-signature", signatureURL.path, messageURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
#endif
