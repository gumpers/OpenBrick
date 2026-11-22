import Foundation
import XCTest
@testable import StillCertificates

final class DERTests: XCTestCase {
    func testLengthForms() {
        XCTAssertEqual(DER.length(0), [0x00])
        XCTAssertEqual(DER.length(127), [0x7F])
        XCTAssertEqual(DER.length(128), [0x81, 0x80])
        XCTAssertEqual(DER.length(255), [0x81, 0xFF])
        XCTAssertEqual(DER.length(256), [0x82, 0x01, 0x00])
        XCTAssertEqual(DER.length(65_535), [0x82, 0xFF, 0xFF])
        XCTAssertEqual(DER.length(65_536), [0x83, 0x01, 0x00, 0x00])
    }

    func testLongContentHeadersAndRoundTrip() throws {
        for (count, header) in [(127, "047f"), (128, "048180"), (200, "0481c8"), (255, "0481ff"), (256, "04820100"), (300, "0482012c")] {
            let content = [UInt8](repeating: 0xAB, count: count)
            let encoded = DER.octetString(content)
            XCTAssertEqual(hex(Array(encoded.prefix(header.count / 2))), header, "length \(count)")
            XCTAssertEqual(encoded.count, header.count / 2 + count)
            let parsed = try DERElement(parsing: encoded)
            XCTAssertEqual(parsed.tag, DER.Tag.octetString)
            XCTAssertEqual(parsed.content, content)
            XCTAssertEqual(parsed.encoded, encoded)
        }
        // A sequence whose children push it over 255 bytes.
        let seq = DER.sequence(DER.octetString(Array(repeating: 1, count: 200)), DER.octetString(Array(repeating: 2, count: 100)))
        XCTAssertEqual(Array(seq.prefix(4)), [0x30, 0x82, 0x01, 0x31]) // 203 + 102 = 305
        XCTAssertEqual(try DERElement(parsing: seq).children().map(\.content.count), [200, 100])
    }

    func testIntegerSignPadding() {
        XCTAssertEqual(DER.integer(unsigned: [0x7F]), [0x02, 0x01, 0x7F])
        XCTAssertEqual(DER.integer(unsigned: [0x80]), [0x02, 0x02, 0x00, 0x80])
        XCTAssertEqual(DER.integer(unsigned: [0xFF, 0xFF]), [0x02, 0x03, 0x00, 0xFF, 0xFF])
        XCTAssertEqual(DER.integer(unsigned: [0x00, 0x00, 0x01]), [0x02, 0x01, 0x01])
        XCTAssertEqual(DER.integer(unsigned: [0x00, 0x80]), [0x02, 0x02, 0x00, 0x80])
        XCTAssertEqual(DER.integer(unsigned: []), [0x02, 0x01, 0x00])
        XCTAssertEqual(DER.integer(0), [0x02, 0x01, 0x00])
        XCTAssertEqual(DER.integer(2), [0x02, 0x01, 0x02])
        XCTAssertEqual(DER.integer(128), [0x02, 0x02, 0x00, 0x80])
        XCTAssertEqual(DER.integer(256), [0x02, 0x02, 0x01, 0x00])
        // A 16-byte serial with the top bit set would gain a sign byte.
        let serial = [UInt8](repeating: 0xC3, count: 16)
        XCTAssertEqual(DER.integer(unsigned: serial), [0x02, 0x11, 0x00] + serial)
    }

    func testObjectIdentifiers() {
        XCTAssertEqual(hex(DER.oid(OID.ecPublicKey)), "06072a8648ce3d0201")
        XCTAssertEqual(hex(DER.oid(OID.prime256v1)), "06082a8648ce3d030107")
        XCTAssertEqual(hex(DER.oid(OID.ecdsaWithSHA256)), "06082a8648ce3d040302")
        XCTAssertEqual(hex(DER.oid(OID.basicConstraints)), "0603551d13")
        XCTAssertEqual(hex(DER.oid(OID.nameConstraints)), "0603551d1e")
        XCTAssertEqual(hex(DER.oid(OID.commonName)), "0603550403")
        XCTAssertEqual(hex(DER.oid(OID.serverAuth)), "06082b06010505070301")
        // Arcs of 128 and above need several base-128 bytes; 2.x arcs fold into the first byte.
        XCTAssertEqual(hex(DER.oid("1.2.128")), "06032a8100")
        XCTAssertEqual(hex(DER.oid("2.999.3")), "0603883703")
        XCTAssertEqual(oidText(try! DERElement(parsing: DER.oid("2.999.3"))), "2.999.3")
        XCTAssertEqual(oidText(try! DERElement(parsing: DER.oid(OID.ecdsaWithSHA256))), OID.ecdsaWithSHA256)
    }

    func testBitStringsAndBooleans() {
        XCTAssertEqual(DER.namedBits([KeyUsage.keyCertSign, KeyUsage.cRLSign]), [0x03, 0x02, 0x01, 0x06])
        XCTAssertEqual(DER.namedBits([KeyUsage.digitalSignature]), [0x03, 0x02, 0x07, 0x80])
        XCTAssertEqual(DER.namedBits([0, 8]), [0x03, 0x03, 0x07, 0x80, 0x80])
        XCTAssertEqual(DER.bitString([0x04, 0x01]), [0x03, 0x03, 0x00, 0x04, 0x01])
        XCTAssertEqual(DER.boolean(true), [0x01, 0x01, 0xFF])
        XCTAssertEqual(DER.boolean(false), [0x01, 0x01, 0x00])
        XCTAssertEqual(DER.sequence(), [0x30, 0x00])
        XCTAssertEqual(DER.explicit(3, DER.sequence()), [0xA3, 0x02, 0x30, 0x00])
    }

    func testTimesUseUTCTimeUntil2049() throws {
        let utc = DER.time(fixedNow)
        XCTAssertEqual(utc.first, DER.Tag.utcTime)
        XCTAssertEqual(String(decoding: utc.dropFirst(2), as: UTF8.self), "261110120000Z")
        XCTAssertEqual(try DERElement(parsing: utc).time(), fixedNow)

        let y2050 = Date(timeIntervalSince1970: 2_524_608_000)
        let generalized = DER.time(y2050)
        XCTAssertEqual(generalized.first, DER.Tag.generalizedTime)
        XCTAssertEqual(String(decoding: generalized.dropFirst(2), as: UTF8.self), "20500101000000Z")
        XCTAssertEqual(try DERElement(parsing: generalized).time(), y2050)

        // Fractions of a second are dropped.
        XCTAssertEqual(try DERElement(parsing: DER.time(fixedNow.addingTimeInterval(0.75))).time(), fixedNow)
    }

    func testReaderRejectsMalformedInput() {
        XCTAssertThrowsError(try DERElement(parsing: [0x04, 0x81, 0x05, 1, 2, 3, 4, 5])) { XCTAssertEqual($0 as? DERError, .nonMinimalLength) }
        XCTAssertThrowsError(try DERElement(parsing: [0x04, 0x82, 0x00, 0x80] + Array(repeating: 0, count: 128))) {
            XCTAssertEqual($0 as? DERError, .nonMinimalLength)
        }
        XCTAssertThrowsError(try DERElement(parsing: [0x30, 0x80, 0x00, 0x00])) { XCTAssertEqual($0 as? DERError, .indefiniteLength) }
        XCTAssertThrowsError(try DERElement(parsing: [0x04, 0x03, 0x01])) { XCTAssertEqual($0 as? DERError, .truncated) }
        XCTAssertThrowsError(try DERElement(parsing: [0x04, 0x01, 0x01, 0x00])) { XCTAssertEqual($0 as? DERError, .trailingBytes) }
        XCTAssertThrowsError(try DERElement(parsing: [0x1F, 0x81, 0x01, 0x00])) { XCTAssertEqual($0 as? DERError, .highTagNumber) }
        XCTAssertThrowsError(try DERElement(parsing: [])) { XCTAssertEqual($0 as? DERError, .truncated) }
    }

    func testPEM() {
        let der = (0..<100).map { UInt8($0) }
        let pem = PEM.encode(der, label: "CERTIFICATE")
        let lines = pem.split(separator: "\n")
        XCTAssertEqual(lines.first, "-----BEGIN CERTIFICATE-----")
        XCTAssertEqual(lines.last, "-----END CERTIFICATE-----")
        XCTAssertEqual(lines[1].count, 64)
        XCTAssertTrue(lines.dropFirst().dropLast().allSatisfy { $0.count <= 64 })
        XCTAssertTrue(pem.hasSuffix("\n"))
        XCTAssertEqual(PEM.decode("junk\n" + pem, label: "CERTIFICATE"), der)
        XCTAssertNil(PEM.decode(pem, label: "PRIVATE KEY"))
    }
}
