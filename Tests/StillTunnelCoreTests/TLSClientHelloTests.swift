import XCTest
@testable import StillTunnelCore

final class TLSClientHelloTests: XCTestCase {
    private func hello(serverName: String? = "ABS.TWIMG.COM", extraServerName: String? = nil, ech: Bool = false) -> [UInt8] {
        var body: [UInt8] = [0x03, 0x03] + Array(repeating: 0, count: 32) + [0]
        body += [0, 2, 0x13, 0x01] // one TLS 1.3 cipher
        body += [1, 0] // null compression
        var extensions: [UInt8] = []
        func addName(_ name: String) {
            let nameBytes = Array(name.utf8)
            let list = [0, UInt8(nameBytes.count >> 8), UInt8(nameBytes.count)] + nameBytes
            extensions += [0, 0, UInt8((list.count + 2) >> 8), UInt8(list.count + 2),
                           UInt8(list.count >> 8), UInt8(list.count)] + list
        }
        if ech { extensions += [0xFE, 0x0D, 0, 0] }
        if let serverName, !ech { addName(serverName) }
        if let extraServerName { addName(extraServerName) }
        body += [UInt8(extensions.count >> 8), UInt8(extensions.count)] + extensions
        return [22, 3, 3, UInt8((body.count + 4) >> 8), UInt8(body.count + 4)] + [1, UInt8(body.count >> 16), UInt8(body.count >> 8), UInt8(body.count)] + body
    }

    func testReorderedTCPBytesFeedTheSNIGateWithoutReleasingGaps() throws {
        let packet = hello()
        let chunks = [Array(packet.prefix(5)), Array(packet[5..<30]), Array(packet.dropFirst(30))]
        let offsets: [UInt32] = [0, 5, 30]
        for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            for initial: UInt32 in [100, UInt32.max - 10] {
                var stream = TCPStreamReassembler()
                _ = try stream.consume(.init(sequenceNumber: initial, syn: true))
                var gate = try XCTUnwrap(TLSClientHelloGate(expectedHost: "abs.twimg.com", now: 0))
                var received: [UInt8] = []
                var result = TLSClientHelloGate.Result.waiting
                for index in order {
                    let event = try stream.consume(.init(sequenceNumber: initial &+ 1 &+ offsets[index], payload: chunks[index]))
                    if case .accepted(let bytes, finished: false) = event {
                        received += bytes
                        result = gate.consume(bytes, now: 0.1)
                    }
                    if received.count < packet.count { XCTAssertEqual(result, .waiting) }
                }
                XCTAssertEqual(received, packet)
                XCTAssertEqual(result, .matched(TLSClientHello(serverName: "abs.twimg.com", legacyVersion: 0x0303)))
                XCTAssertEqual(stream.bufferedBytes, 0)
                XCTAssertEqual(gate.retainedBytes, 0)
            }
        }
    }

    func testExtractsAndNormalizesAsciiSNI() throws {
        XCTAssertEqual(try TLSClientHelloParser.parse(hello()).serverName, "abs.twimg.com")
    }

    func testAcceptsCompleteRecordOnly() throws {
        let packet = hello()
        XCTAssertThrowsError(try TLSClientHelloParser.parse(Array(packet.dropLast()))) { error in
            XCTAssertEqual(error as? TLSClientHelloParseError, .incomplete)
        }
        XCTAssertThrowsError(try TLSClientHelloParser.parse(packet + [0])) { error in
            XCTAssertEqual(error as? TLSClientHelloParseError, .invalidLength)
        }
    }

    func testRequiresServerNameAndRejectsDuplicateSNI() {
        XCTAssertThrowsError(try TLSClientHelloParser.parse(hello(serverName: nil))) { error in
            XCTAssertEqual(error as? TLSClientHelloParseError, .missingServerName)
        }
        XCTAssertThrowsError(try TLSClientHelloParser.parse(hello(extraServerName: "other.example"))) { error in
            XCTAssertEqual(error as? TLSClientHelloParseError, .duplicateServerName)
        }
    }

    func testRejectsMalformedRecordAndHandshake() {
        XCTAssertThrowsError(try TLSClientHelloParser.parse([20, 3, 3, 0, 0])) { error in
            XCTAssertEqual(error as? TLSClientHelloParseError, .unsupportedRecord)
        }
        var notHello = hello(); notHello[5] = 2
        XCTAssertThrowsError(try TLSClientHelloParser.parse(notHello)) { error in
            XCTAssertEqual(error as? TLSClientHelloParseError, .unsupportedHandshake)
        }
        var badLength = hello(); badLength[7] &+= 1
        XCTAssertThrowsError(try TLSClientHelloParser.parse(badLength)) { error in
            XCTAssertEqual(error as? TLSClientHelloParseError, .invalidLength)
        }
    }

    func testRejectsUnsafeServerName() {
        for name in [".example.com", "example..com", "example.com.", "example\u{0000}.com", "-example.com", "192.0.2.1"] {
            XCTAssertThrowsError(try TLSClientHelloParser.parse(hello(serverName: name)))
        }
    }

    func testRejectsECHAndInvalidLegacyVersion() {
        let ech = hello(ech: true)
        XCTAssertThrowsError(try TLSClientHelloParser.parse(ech)) { error in
            XCTAssertEqual(error as? TLSClientHelloParseError, .encryptedClientHello)
        }
        var old = hello(); old[6] = 2
        XCTAssertThrowsError(try TLSClientHelloParser.parse(old))
    }

    func testGateBuffersFragmentsAndRequiresExpectedSNI() {
        let packet = hello()
        var gate = TLSClientHelloGate(expectedHost: "abs.twimg.com", now: 10, timeout: 2)!
        XCTAssertEqual(gate.consume(Array(packet.prefix(3)), now: 10.1), .waiting)
        XCTAssertEqual(gate.consume(Array(packet.dropFirst(3)), now: 10.2), .matched(TLSClientHello(serverName: "abs.twimg.com", legacyVersion: 0x0303)))
        XCTAssertEqual(gate.retainedBytes, 0)
        XCTAssertEqual(gate.consume(packet, now: 10.3), .matched(TLSClientHello(serverName: "abs.twimg.com", legacyVersion: 0x0303)))

        var wrong = TLSClientHelloGate(expectedHost: "other.example", now: 0)!
        XCTAssertEqual(wrong.consume(packet, now: 0.1), .refused)
        var timeout = TLSClientHelloGate(expectedHost: "abs.twimg.com", now: 0, timeout: 1)!
        XCTAssertEqual(timeout.consume(Array(packet.prefix(5)), now: 1), .refused)
    }

    func testEveryStreamSplitAndTruncationIsBounded() throws {
        let packet = hello()
        for split in 0..<packet.count {
            var gate = try XCTUnwrap(TLSClientHelloGate(expectedHost: "abs.twimg.com", now: 0))
            XCTAssertEqual(gate.consume(Array(packet.prefix(split)), now: 0), .waiting)
            guard case .matched = gate.consume(Array(packet.dropFirst(split)), now: 0.1) else { return XCTFail("split \(split)") }
            XCTAssertEqual(gate.retainedBytes, 0)
            XCTAssertThrowsError(try TLSClientHelloParser.parse(Array(packet.prefix(split))))
        }
    }

    func testRefusalStopOverflowAndClockCannotBeRestarted() throws {
        for mode in 0..<4 {
            var gate = try XCTUnwrap(TLSClientHelloGate(expectedHost: "abs.twimg.com", now: 10))
            XCTAssertEqual(gate.consume(Array(hello().prefix(4)), now: 10), .waiting)
            switch mode {
            case 0: XCTAssertEqual(gate.finish(), .refused)
            case 1: XCTAssertEqual(gate.consume([], now: 9), .refused)
            case 2: XCTAssertEqual(gate.consume([], now: .nan), .refused)
            default: XCTAssertEqual(gate.consume(Array(repeating: 0, count: 20_000), now: 10), .refused)
            }
            XCTAssertEqual(gate.retainedBytes, 0)
            XCTAssertEqual(gate.consume(hello(), now: 10.1), .refused)
        }
        XCTAssertNil(TLSClientHelloGate(expectedHost: "https://abs.twimg.com", now: 0))
        XCTAssertNil(TLSClientHelloGate(expectedHost: "abs.twimg.com", now: 0, timeout: .infinity))
        for name in ["a:443", "a/b", "a@b", "a_b.com", "a%2eb.com", "[::1]", "a\\b", String(repeating: "a", count: 64) + ".com"] {
            XCTAssertThrowsError(try TLSClientHelloParser.parse(hello(serverName: name)))
        }
    }

    func testMutatedFieldsNeverTrapOrExceedBudget() {
        let packet = hello()
        for index in packet.indices {
            for value: UInt8 in [0, 1, 0x7F, 0xFF] {
                var mutated = packet; mutated[index] = value
                _ = try? TLSClientHelloParser.parse(mutated)
                var gate = TLSClientHelloGate(expectedHost: "abs.twimg.com", now: 0)!
                _ = gate.consume(mutated, now: 0)
                XCTAssertLessThanOrEqual(gate.retainedBytes, TLSClientHelloParser.maximumRecordPayload + 5)
            }
        }
    }
}
