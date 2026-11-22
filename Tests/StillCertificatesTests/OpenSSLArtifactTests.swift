#if os(macOS) || os(Linux)
import Foundation
import XCTest
@testable import StillCertificates

/// Writes a CA, leaves and the profile for `scripts/test-certificates-openssl.sh`,
/// signed by a real P-256 key through the `openssl` command line. Skipped
/// unless `STILL_CERT_OUT` names an output directory that holds `ca-key.pem`
/// and `leaf-key.pem`. Nothing is written inside the repository.
final class OpenSSLArtifactTests: XCTestCase {
    func testWriteArtifactsForOpenSSL() throws {
        guard let out = ProcessInfo.processInfo.environment["STILL_CERT_OUT"] else {
            throw XCTSkip("set STILL_CERT_OUT (scripts/test-certificates-openssl.sh does)")
        }
        let dir = URL(fileURLWithPath: out, isDirectory: true)
        let caSigner = try OpenSSLSigner(key: dir.appendingPathComponent("ca-key.pem"))
        let leafKey = try OpenSSLSigner(key: dir.appendingPathComponent("leaf-key.pem")).publicKeyX963

        let ca = try CertificateAuthority.generate(signer: caSigner)
        let cache = LeafCertificateCache(authority: ca, leafPublicKeyX963: leafKey)
        var files: [String: Data] = [
            "ca.pem": Data(ca.certificate.pem.utf8),
            "ca.der": Data(ca.certificate.der),
            "Still.mobileconfig": VPNProfile(authority: ca.certificate).mobileconfig(),
        ]
        for host in ["pbs.twimg.com", "video.twimg.com", "scontent-lhr8-1.cdninstagram.com", "scontent.xx.fbcdn.net"] {
            files["leaf-\(host).pem"] = Data(try cache.certificate(for: host).pem.utf8)
        }
        // Past the guard on purpose: OpenSSL must reject it by name constraint.
        let outside = try ca.issueLeaf(for: "example.com", publicKeyX963: leafKey, now: Date(),
                                       serial: X509.randomSerial(), enforcingZones: false)
        files["leaf-outside-example.com.pem"] = Data(outside.pem.utf8)
        for (name, data) in files { try data.write(to: dir.appendingPathComponent(name)) }
    }
}

/// ECDSA P-256 with SHA-256 through `openssl dgst -sha256 -sign`, which
/// writes a DER ECDSA-Sig-Value, the same shape `SecKeyCreateSignature`
/// returns for `.ecdsaSignatureMessageX962SHA256`.
struct OpenSSLSigner: CertificateSigner {
    let key: URL
    let publicKeyX963: [UInt8]

    init(key: URL) throws {
        self.key = key
        let spki = try DERElement(parsing: Self.openssl(["pkey", "-in", key.path, "-pubout", "-outform", "DER"])).children()
        publicKeyX963 = Array(spki[1].content.dropFirst()) // BIT STRING: unused-bits byte, then the point
    }

    func sign(_ tbs: [UInt8]) throws -> [UInt8] {
        let input = key.deletingLastPathComponent().appendingPathComponent("tbs-\(UUID().uuidString).der")
        try Data(tbs).write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        return try Self.openssl(["dgst", "-sha256", "-sign", key.path, input.path])
    }

    static func openssl(_ arguments: [String]) throws -> [UInt8] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["openssl"] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "openssl", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "openssl \(arguments.joined(separator: " ")) failed"])
        }
        return Array(data)
    }
}

#endif
