import Foundation
import XCTest
import StillMedia
@testable import StillCertificates

final class CertificateAuthorityTests: XCTestCase {
    let signer = FakeSigner()

    func testCAStructure() throws {
        let ca = try CertificateAuthority.generate(signer: signer, now: fixedNow)
        let c = try ParsedCertificate(ca.certificate.der)

        XCTAssertEqual(c.version.encoded, [0xA0, 0x03, 0x02, 0x01, 0x02], "v3")
        XCTAssertEqual(c.serial.tag, DER.Tag.integer)
        XCTAssertEqual(c.serial.content.count, 16)
        XCTAssertTrue((0x01...0x7F).contains(c.serial.content[0]), "positive, no sign byte")
        XCTAssertEqual(c.signatureAlgorithm.encoded, DER.sequence(DER.oid(OID.ecdsaWithSHA256)))
        XCTAssertEqual(c.outerAlgorithm.encoded, c.signatureAlgorithm.encoded)
        XCTAssertEqual(c.signature.content, [0x00] + signer.output)

        let name = DER.sequence(
            DER.set(DER.sequence(DER.oid(OID.organizationName), DER.utf8String("Still"))),
            DER.set(DER.sequence(DER.oid(OID.commonName), DER.utf8String("Still on-device filter"))))
        XCTAssertEqual(c.issuer.encoded, name)
        XCTAssertEqual(c.subject.encoded, name)

        XCTAssertEqual(c.notBefore, fixedNow.addingTimeInterval(-3600))
        XCTAssertEqual(c.notAfter, c.notBefore.addingTimeInterval(730 * 86_400))
        XCTAssertEqual(ca.certificate.notBefore, c.notBefore)
        XCTAssertEqual(ca.certificate.notAfter, c.notAfter)

        XCTAssertEqual(c.spki.encoded, DER.sequence(DER.sequence(DER.oid(OID.ecPublicKey), DER.oid(OID.prime256v1)),
                                                     DER.bitString(signer.publicKeyX963)))
        XCTAssertEqual(ca.certificate.publicKeyX963, signer.publicKeyX963)

        XCTAssertEqual(Set(c.extensions.keys), [OID.basicConstraints, OID.keyUsage, OID.nameConstraints, OID.subjectKeyIdentifier])
        let bc = try XCTUnwrap(c.extensions[OID.basicConstraints])
        XCTAssertTrue(bc.critical)
        XCTAssertEqual(hex(bc.value), "30060101ff020100", "CA:TRUE, pathLen 0")
        let ku = try XCTUnwrap(c.extensions[OID.keyUsage])
        XCTAssertTrue(ku.critical)
        XCTAssertEqual(hex(ku.value), "03020106", "keyCertSign, cRLSign")
        let ski = try XCTUnwrap(c.extensions[OID.subjectKeyIdentifier])
        XCTAssertFalse(ski.critical)
        XCTAssertEqual(ski.value, DER.octetString(ca.keyIdentifier))
        XCTAssertEqual(ca.keyIdentifier.count, 20)
    }

    func testNameConstraintsComeFromTheZoneTable() throws {
        let ca = try CertificateAuthority.generate(signer: signer, now: fixedNow)
        let nc = try XCTUnwrap(ParsedCertificate(ca.certificate.der).extensions[OID.nameConstraints])
        XCTAssertTrue(nc.critical)
        let constraints = try DERElement(parsing: nc.value).children()
        XCTAssertEqual(constraints.count, 1, "permitted only, no excluded subtrees")
        XCTAssertEqual(constraints[0].tag, 0xA0)
        let names = try constraints[0].children().map { subtree -> String in
            let parts = try subtree.children()
            XCTAssertEqual(parts.count, 1, "no minimum/maximum")
            XCTAssertEqual(parts[0].tag, 0x82, "dNSName")
            return String(decoding: parts[0].content, as: UTF8.self)
        }
        XCTAssertEqual(names, ["twimg.com", "cdninstagram.com", "fbcdn.net"])
        XCTAssertEqual(names, InterceptionZones.all)
    }

    func testSerialsAreRandom() throws {
        let a = try ParsedCertificate(CertificateAuthority.generate(signer: signer, now: fixedNow).certificate.der).serial
        let b = try ParsedCertificate(CertificateAuthority.generate(signer: signer, now: fixedNow).certificate.der).serial
        XCTAssertNotEqual(a, b)
        for _ in 0..<200 {
            let s = X509.randomSerial()
            XCTAssertEqual(s.count, 16)
            XCTAssertTrue((0x01...0x7F).contains(s[0]))
        }
    }

    func testLeafStructure() throws {
        let ca = try CertificateAuthority.generate(signer: signer, now: fixedNow)
        let leafKey = FakeSigner(seed: 99).publicKeyX963
        let leaf = try ca.issueLeaf(for: "pbs.twimg.com", publicKeyX963: leafKey, now: fixedNow)
        let c = try ParsedCertificate(leaf.der)

        XCTAssertEqual(c.version.encoded, [0xA0, 0x03, 0x02, 0x01, 0x02])
        XCTAssertEqual(c.issuer.encoded, CertificateAuthority.subject.der)
        XCTAssertEqual(c.subject.encoded, DistinguishedName(organization: "Still", commonName: "pbs.twimg.com").der)
        XCTAssertEqual(leaf.publicKeyX963, leafKey)
        XCTAssertEqual(c.notBefore, fixedNow.addingTimeInterval(-3600))
        XCTAssertEqual(c.notAfter, fixedNow.addingTimeInterval(7 * 86_400))
        XCTAssertLessThanOrEqual(c.notAfter.timeIntervalSince(c.notBefore), 398 * 86_400)

        XCTAssertEqual(Set(c.extensions.keys), [OID.basicConstraints, OID.keyUsage, OID.extendedKeyUsage,
                                                 OID.subjectAltName, OID.authorityKeyIdentifier])
        let bc = try XCTUnwrap(c.extensions[OID.basicConstraints])
        XCTAssertTrue(bc.critical)
        XCTAssertEqual(hex(bc.value), "3000", "CA:FALSE (the default, left out)")
        let ku = try XCTUnwrap(c.extensions[OID.keyUsage])
        XCTAssertTrue(ku.critical)
        XCTAssertEqual(hex(ku.value), "03020780", "digitalSignature")
        XCTAssertEqual(c.extensions[OID.extendedKeyUsage]?.value, DER.sequence(DER.oid(OID.serverAuth)))
        XCTAssertEqual(c.extensions[OID.subjectAltName]?.value, DER.sequence([0x82, 13] + Array("pbs.twimg.com".utf8)))
        XCTAssertEqual(c.extensions[OID.authorityKeyIdentifier]?.value, DER.sequence([0x80, 20] + ca.keyIdentifier))
    }

    func testLeafHostIsNormalised() throws {
        let ca = try CertificateAuthority.generate(signer: signer, now: fixedNow)
        let leaf = try ca.issueLeaf(for: "Scontent-LHR8-1.CDNInstagram.com.", publicKeyX963: signer.publicKeyX963, now: fixedNow)
        let san = try XCTUnwrap(ParsedCertificate(leaf.der).extensions[OID.subjectAltName]?.value)
        XCTAssertEqual(san, DER.sequence(DER.tlv(0x82, Array("scontent-lhr8-1.cdninstagram.com".utf8))))
        // The zone apex is inside its own subtree.
        XCTAssertNoThrow(try ca.issueLeaf(for: "fbcdn.net", publicKeyX963: signer.publicKeyX963, now: fixedNow))
    }

    func testLongHostHasNoCommonName() throws {
        let ca = try CertificateAuthority.generate(signer: signer, now: fixedNow)
        let host = String(repeating: "a", count: 60) + ".twimg.com"
        let c = try ParsedCertificate(ca.issueLeaf(for: host, publicKeyX963: signer.publicKeyX963, now: fixedNow).der)
        XCTAssertEqual(c.subject.encoded, DistinguishedName(organization: "Still", commonName: nil).der)
        XCTAssertEqual(c.extensions[OID.subjectAltName]?.value, DER.sequence(DER.tlv(0x82, Array(host.utf8))))
    }

    func testLeafOutsideZonesIsRefused() throws {
        let ca = try CertificateAuthority.generate(signer: signer, now: fixedNow)
        let key = signer.publicKeyX963
        for host in ["example.com", "nottwimg.com", "twimg.com.evil.com", "instagram.com", "fbcdn.net.example"] {
            XCTAssertThrowsError(try ca.issueLeaf(for: host, publicKeyX963: key, now: fixedNow), host) {
                XCTAssertEqual($0 as? CertificateError, .hostOutsidePermittedZones(host))
            }
        }
        for host in ["*.twimg.com", "", "twimg", "pbs..twimg.com", "-pbs.twimg.com", "pbs.twimg.com:443", "1.2.3.4",
                     "pbs twimg.com", "pbs.twïmg.com", String(repeating: "a", count: 64) + ".twimg.com"] {
            XCTAssertThrowsError(try ca.issueLeaf(for: host, publicKeyX963: key, now: fixedNow), host) {
                XCTAssertEqual($0 as? CertificateError, .invalidHost(host))
            }
        }
        XCTAssertEqual(signer.signedCount, 1, "only the CA was signed")

        // The internal bypass exists for the OpenSSL name-constraint check.
        XCTAssertNoThrow(try ca.issueLeaf(for: "example.com", publicKeyX963: key, now: fixedNow,
                                          serial: X509.randomSerial(), enforcingZones: false))
    }

    func testLeafNeverOutlivesTheCA() throws {
        let ca = try CertificateAuthority.generate(signer: signer, now: fixedNow)
        let late = ca.certificate.notAfter.addingTimeInterval(-86_400)
        let leaf = try ca.issueLeaf(for: "video.twimg.com", publicKeyX963: signer.publicKeyX963, now: late)
        XCTAssertEqual(leaf.notAfter, ca.certificate.notAfter)
        XCTAssertThrowsError(try ca.issueLeaf(for: "video.twimg.com", publicKeyX963: signer.publicKeyX963,
                                              now: ca.certificate.notAfter)) {
            XCTAssertEqual($0 as? CertificateError, .authorityNotValid)
        }
        XCTAssertThrowsError(try ca.issueLeaf(for: "video.twimg.com", publicKeyX963: signer.publicKeyX963,
                                              now: ca.certificate.notBefore.addingTimeInterval(-1))) {
            XCTAssertEqual($0 as? CertificateError, .authorityNotValid)
        }
    }

    func testLeafValidityLimit() throws {
        XCTAssertThrowsError(try CertificateAuthority.leafTBSCertificate(
            host: "pbs.twimg.com", publicKeyX963: signer.publicKeyX963, issuerKeyIdentifier: [1],
            serial: [1], notBefore: fixedNow, notAfter: fixedNow.addingTimeInterval(399 * 86_400))) {
            XCTAssertEqual($0 as? CertificateError, .invalidValidity)
        }
        XCTAssertNoThrow(try CertificateAuthority.leafTBSCertificate(
            host: "pbs.twimg.com", publicKeyX963: signer.publicKeyX963, issuerKeyIdentifier: [1],
            serial: [1], notBefore: fixedNow, notAfter: fixedNow.addingTimeInterval(398 * 86_400)))
    }

    func testBadSignerOutputAndKeys() throws {
        let bad = FakeSigner()
        for output in [[], [0x30, 0x00], [0x04, 0x01, 0x00], DER.sequence(DER.integer(1)),
                       DER.sequence(DER.integer(1), DER.integer(0)),
                       DER.sequence(DER.tlv(0x02, [0x80]), DER.integer(1)),
                       DER.sequence(DER.integer(unsigned: Array(repeating: 0x7F, count: 34)), DER.integer(1))] {
            bad.output = output
            XCTAssertThrowsError(try CertificateAuthority.generate(signer: bad, now: fixedNow), hex(output)) {
                XCTAssertEqual($0 as? CertificateError, .invalidSignature)
            }
        }
        let ca = try CertificateAuthority.generate(signer: signer, now: fixedNow)
        for key in [[], [0x04] + Array(repeating: 1, count: 63), [0x02] + Array(repeating: 1, count: 32),
                    [0x03] + Array(repeating: 1, count: 64)] as [[UInt8]] {
            XCTAssertThrowsError(try ca.issueLeaf(for: "pbs.twimg.com", publicKeyX963: key, now: fixedNow)) {
                XCTAssertEqual($0 as? CertificateError, .invalidPublicKey)
            }
        }
    }

    func testReopeningACA() throws {
        let ca = try CertificateAuthority.generate(signer: signer, now: fixedNow)
        let reopened = try CertificateAuthority(certificate: Certificate(der: ca.certificate.der), signer: signer)
        XCTAssertEqual(reopened.keyIdentifier, ca.keyIdentifier)
        XCTAssertEqual(reopened.certificate, ca.certificate)
        XCTAssertThrowsError(try CertificateAuthority(certificate: ca.certificate, signer: FakeSigner(seed: 1))) {
            XCTAssertEqual($0 as? CertificateError, .authorityKeyMismatch)
        }
        XCTAssertThrowsError(try Certificate(der: [0x30, 0x00])) { XCTAssertEqual($0 as? CertificateError, .malformedCertificate) }
        XCTAssertThrowsError(try Certificate(der: Array(ca.certificate.der.dropLast()))) {
            XCTAssertEqual($0 as? CertificateError, .malformedCertificate)
        }
    }

    func testPEMAndFingerprint() throws {
        let ca = try CertificateAuthority.generate(signer: signer, now: fixedNow)
        XCTAssertEqual(PEM.decode(ca.certificate.pem, label: "CERTIFICATE"), ca.certificate.der)
        XCTAssertEqual(ca.certificate.sha256Fingerprint.count, 32)
        XCTAssertEqual(ca.certificate.sha256Fingerprint, Digest.sha256(Data(ca.certificate.der)).bytes)
    }
}

final class CertificateFileTests: XCTestCase {
    func testFileIsThePublicCertificateDER() throws {
        let ca = try CertificateAuthority.generate(signer: FakeSigner())
        let file = CertificateFile(ca.certificate)
        XCTAssertEqual(CertificateFile.fileName, "Still.cer")
        XCTAssertEqual(CertificateFile.mimeType, "application/x-x509-ca-cert")
        XCTAssertEqual(Array(file.data), ca.certificate.der)
        XCTAssertEqual(try Certificate(der: Array(file.data)), ca.certificate)
        XCTAssertEqual(file.data.first, 0x30, "DER, not PEM or a plist")
    }
}
