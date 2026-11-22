import XCTest
import Security
@testable import StillCertificates
@testable import StillPacketTunnel

/// Apple's own trust engine, on the generated CA and leaves. This is what a
/// TLS client on the phone will run, except that the anchor is passed
/// explicitly instead of coming from "full trust" in Settings.
final class CertificateTrustTests: XCTestCase {
    private var authority: CertificateAuthority!
    private var leafKey: SecKeyCertificateSigner!

    override func setUpWithError() throws {
        authority = try CertificateAuthority.generate(signer: SecKeyCertificateSigner.ephemeral())
        leafKey = try SecKeyCertificateSigner.ephemeral()
    }

    func testSecKeySignerProducesAVerifiableSignature() throws {
        let signer = try SecKeyCertificateSigner.ephemeral()
        XCTAssertEqual(signer.publicKeyX963.count, 65)
        XCTAssertEqual(signer.publicKeyX963.first, 0x04)
        let message: [UInt8] = Array("tbs".utf8)
        let signature = try signer.sign(message)
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(signer.privateKey))
        XCTAssertTrue(SecKeyVerifySignature(publicKey, .ecdsaSignatureMessageX962SHA256, Data(message) as CFData,
                                            Data(signature) as CFData, nil))
    }

    func testLeafForAMediaHostIsTrustedUnderTheCA() throws {
        for host in ["pbs.twimg.com", "video.twimg.com", "scontent-syd2-1.cdninstagram.com"] {
            let leaf = try authority.issueLeaf(for: host, publicKeyX963: leafKey.publicKeyX963)
            let result = try CertificateTrust.evaluate(leaf: leaf, chain: [authority.certificate], host: host,
                                                       anchors: [authority.certificate])
            XCTAssertTrue(result.trusted, "\(host): \(result.error ?? "")")
        }
    }

    func testWithoutTrustInSettingsTheLeafFails() throws {
        // Nil anchors: the system store, where this CA isn't. On the phone
        // this is the state before the user turns on full trust.
        let leaf = try authority.issueLeaf(for: "pbs.twimg.com", publicKeyX963: leafKey.publicKeyX963)
        let result = try CertificateTrust.evaluate(leaf: leaf, chain: [authority.certificate], host: "pbs.twimg.com")
        XCTAssertFalse(result.trusted)
    }

    func testHostMismatchFails() throws {
        let leaf = try authority.issueLeaf(for: "pbs.twimg.com", publicKeyX963: leafKey.publicKeyX963)
        let result = try CertificateTrust.evaluate(leaf: leaf, chain: [authority.certificate], host: "abs.twimg.com",
                                                   anchors: [authority.certificate])
        XCTAssertFalse(result.trusted)
    }

    func testNameConstraintsAreEnforcedByTheTrustEngine() throws {
        // Bypass the issuer's own zone check, as a leaked key would. The
        // critical nameConstraints extension must still stop the leaf.
        for host in ["www.examplebank.com", "apple.com", "twimg.com.evil.example"] {
            let leaf = try authority.issueLeaf(for: host, publicKeyX963: leafKey.publicKeyX963, now: Date(),
                                               serial: X509.randomSerial(), enforcingZones: false)
            let result = try CertificateTrust.evaluate(leaf: leaf, chain: [authority.certificate], host: host,
                                                       anchors: [authority.certificate])
            XCTAssertFalse(result.trusted, "\(host) must fail the CA's name constraints")
        }
    }

    func testExpiredLeafFails() throws {
        let leaf = try authority.issueLeaf(for: "pbs.twimg.com", publicKeyX963: leafKey.publicKeyX963)
        let result = try CertificateTrust.evaluate(leaf: leaf, chain: [authority.certificate], host: "pbs.twimg.com",
                                                   anchors: [authority.certificate],
                                                   at: leaf.notAfter.addingTimeInterval(60))
        XCTAssertFalse(result.trusted)
    }

    func testStorageRoundTripsTheCertificateOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = MediaTunnelStorage(directory: dir, appGroup: "group.test")
        XCTAssertNil(storage.caCertificate())
        try storage.saveCACertificate(authority.certificate)
        XCTAssertEqual(storage.caCertificate(), authority.certificate)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(files, [MediaTunnelStorage.caCertificateFile], "no key material is written next to the certificate")
    }
}
