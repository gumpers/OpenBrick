import Foundation
import XCTest
@testable import StillCertificates

/// Returns a well-formed but meaningless ECDSA-Sig-Value and counts calls.
/// Structure tests don't need a real signature; the OpenSSL script checks
/// real ones.
final class FakeSigner: CertificateSigner, @unchecked Sendable {
    let publicKeyX963: [UInt8]
    var output: [UInt8] = DER.sequence(DER.integer(unsigned: [0x80] + Array(repeating: 1, count: 31)),
                                       DER.integer(unsigned: Array(repeating: 2, count: 32)))
    private let lock = NSLock()
    private var _signed: [[UInt8]] = []

    init(seed: UInt8 = 7) {
        publicKeyX963 = [0x04] + (0..<64).map { UInt8(truncatingIfNeeded: Int($0) &* 31 &+ Int(seed)) }
    }

    var signedCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _signed.count
    }

    func sign(_ tbs: [UInt8]) throws -> [UInt8] {
        lock.lock(); defer { lock.unlock() }
        _signed.append(tbs)
        return output
    }
}

final class ManualDate: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Date

    init(_ start: Date) { t = start }

    var now: Date {
        lock.lock(); defer { lock.unlock() }
        return t
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        t += seconds
    }
}

/// 10 November 2026 12:00:00 UTC.
let fixedNow = Date(timeIntervalSince1970: 1_794_312_000)

/// The parts of a certificate the tests look at.
struct ParsedCertificate {
    let version: DERElement
    let serial: DERElement
    let signatureAlgorithm: DERElement
    let issuer: DERElement
    let notBefore: Date
    let notAfter: Date
    let subject: DERElement
    let spki: DERElement
    /// OID text → (critical, extnValue content)
    let extensions: [String: (critical: Bool, value: [UInt8])]
    let outerAlgorithm: DERElement
    let signature: DERElement

    init(_ der: [UInt8], file: StaticString = #filePath, line: UInt = #line) throws {
        let cert = try DERElement(parsing: der).children()
        XCTAssertEqual(cert.count, 3, file: file, line: line)
        let tbs = try cert[0].children()
        XCTAssertEqual(tbs.count, 8, file: file, line: line)
        version = tbs[0]
        serial = tbs[1]
        signatureAlgorithm = tbs[2]
        issuer = tbs[3]
        let validity = try tbs[4].children()
        notBefore = try validity[0].time()
        notAfter = try validity[1].time()
        subject = tbs[5]
        spki = tbs[6]
        XCTAssertEqual(tbs[7].tag, 0xA3, file: file, line: line)
        var exts: [String: (Bool, [UInt8])] = [:]
        for ext in try tbs[7].children()[0].children() {
            let parts = try ext.children()
            let oid = oidText(parts[0])
            let critical = parts.count == 3 ? parts[1].content == [0xFF] : false
            exts[oid] = (critical, parts.last!.content)
        }
        extensions = exts
        outerAlgorithm = cert[1]
        signature = cert[2]
    }
}

func oidText(_ element: DERElement) -> String {
    precondition(element.tag == DER.Tag.objectIdentifier)
    var arcs: [UInt64] = []
    var value: UInt64 = 0
    for byte in element.content {
        value = value << 7 | UInt64(byte & 0x7F)
        if byte & 0x80 == 0 {
            if arcs.isEmpty {
                arcs = value < 80 ? [value / 40, value % 40] : [2, value - 80]
            } else {
                arcs.append(value)
            }
            value = 0
        }
    }
    return arcs.map(String.init).joined(separator: ".")
}

func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

func bytes(_ hex: String) -> [UInt8] {
    let clean = hex.filter { !$0.isWhitespace }
    var out: [UInt8] = []
    var i = clean.startIndex
    while i < clean.endIndex {
        let j = clean.index(i, offsetBy: 2)
        out.append(UInt8(clean[i..<j], radix: 16)!)
        i = j
    }
    return out
}
