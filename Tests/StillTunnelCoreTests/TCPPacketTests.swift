import XCTest
@testable import StillTunnelCore

final class TCPPacketTests: XCTestCase {
    private let source4 = IPAddress.v4(IPv4Address(198, 18, 0, 1))
    private let destination4 = IPAddress.v4(IPv4Address(198, 18, 0, 2))
    private let source6 = IPAddress.v6(IPv6Address(high: 0xfd94_93ee_d913_0000, low: 1))
    private let destination6 = IPAddress.v6(IPv6Address(high: 0xfd94_93ee_d913_0000, low: 2))

    private func segment(source: IPAddress, destination: IPAddress, flags: TCPFlags = [.ack],
                         sourcePort: UInt16 = 40_000, destinationPort: UInt16 = 443,
                         sequence: UInt32 = 100, acknowledgement: UInt32 = 200,
                         window: UInt16 = 32_768, options: [UInt8] = [], payload: [UInt8] = []) -> [UInt8] {
        precondition(options.count.isMultiple(of: 4))
        var bytes = [UInt8(truncatingIfNeeded: sourcePort >> 8), UInt8(truncatingIfNeeded: sourcePort), UInt8(truncatingIfNeeded: destinationPort >> 8), UInt8(truncatingIfNeeded: destinationPort),
                     UInt8(truncatingIfNeeded: sequence >> 24), UInt8(truncatingIfNeeded: sequence >> 16), UInt8(truncatingIfNeeded: sequence >> 8), UInt8(truncatingIfNeeded: sequence),
                     UInt8(truncatingIfNeeded: acknowledgement >> 24), UInt8(truncatingIfNeeded: acknowledgement >> 16), UInt8(truncatingIfNeeded: acknowledgement >> 8), UInt8(truncatingIfNeeded: acknowledgement),
                     UInt8(truncatingIfNeeded: (5 + options.count / 4) << 4) | UInt8(truncatingIfNeeded: (flags.rawValue >> 8) & 1), UInt8(truncatingIfNeeded: flags.rawValue),
                     UInt8(truncatingIfNeeded: window >> 8), UInt8(truncatingIfNeeded: window), 0, 0, 0, 0] + options + payload
        func checksum(_ bytes: [UInt8]) -> UInt16 { IPPacket.checksum(bytes) }
        let length = UInt32(bytes.count)
        let pseudo: [UInt8]
        switch (source, destination) {
        case (.v4(let s), .v4(let d)):
            pseudo = s.bytes + d.bytes + [0, IPPacketInfo.tcp, UInt8(truncatingIfNeeded: length >> 8), UInt8(truncatingIfNeeded: length)]
        case (.v6(let s), .v6(let d)):
            pseudo = s.bytes + d.bytes + [UInt8(truncatingIfNeeded: length >> 24), UInt8(truncatingIfNeeded: length >> 16), UInt8(truncatingIfNeeded: length >> 8), UInt8(truncatingIfNeeded: length), 0, 0, 0, IPPacketInfo.tcp]
        default: fatalError("mixed families")
        }
        let sum = checksum(pseudo + bytes)
        bytes[16] = UInt8(truncatingIfNeeded: sum >> 8); bytes[17] = UInt8(truncatingIfNeeded: sum)
        return bytes
    }

    func testParsesIPv4DataAndExposesOrderedSegment() throws {
        let bytes = segment(source: source4, destination: destination4, sequence: 7, payload: [1, 2, 3])
        let packet = try TCPPacket.parse(bytes, source: source4, destination: destination4)
        XCTAssertEqual(packet.sourcePort, 40_000)
        XCTAssertEqual(packet.destinationPort, 443)
        XCTAssertEqual(packet.sequenceNumber, 7)
        XCTAssertEqual(packet.payload, [1, 2, 3])
        XCTAssertEqual(packet.orderedPayload?.payload, [1, 2, 3])
    }

    func testParsesIPv6ChecksumAndSYNIsHeldForStateMachine() throws {
        let bytes = segment(source: source6, destination: destination6, flags: [.syn, .ack], sequence: 9)
        let packet = try TCPPacket.parse(bytes, source: source6, destination: destination6)
        XCTAssertTrue(packet.flags.contains(.syn)); XCTAssertTrue(packet.flags.contains(.ack))
        XCTAssertNil(packet.orderedPayload)
    }

    func testOptionsAndFINArePreserved() throws {
        var bytes = segment(source: source4, destination: destination4, flags: [.ack, .fin, .psh], options: [1, 1, 1, 1], payload: [8])
        bytes[16] = 0; bytes[17] = 0
        let length = UInt32(bytes.count)
        let pseudo = IPv4Address(198, 18, 0, 1).bytes + IPv4Address(198, 18, 0, 2).bytes + [0, IPPacketInfo.tcp, UInt8(truncatingIfNeeded: length >> 8), UInt8(truncatingIfNeeded: length)]
        let sum = IPPacket.checksum(pseudo + bytes); bytes[16] = UInt8(truncatingIfNeeded: sum >> 8); bytes[17] = UInt8(truncatingIfNeeded: sum)
        let packet = try TCPPacket.parse(bytes, source: source4, destination: destination4)
        XCTAssertEqual(packet.headerLength, 24); XCTAssertTrue(packet.isFIN)
        XCTAssertEqual(packet.orderedPayload?.fin, true)
    }

    func testRejectsTruncationPortsHeaderReservedAndChecksum() {
        let valid = segment(source: source4, destination: destination4)
        XCTAssertThrowsError(try TCPPacket.parse(Array(valid.prefix(19)), source: source4, destination: destination4)) { XCTAssertEqual($0 as? TCPPacketError, .truncated) }
        var zeroPort = valid; zeroPort[0] = 0; zeroPort[1] = 0
        XCTAssertThrowsError(try TCPPacket.parse(zeroPort, source: source4, destination: destination4)) { XCTAssertEqual($0 as? TCPPacketError, .invalidPort) }
        var shortHeader = valid; shortHeader[12] = 0x40
        XCTAssertThrowsError(try TCPPacket.parse(shortHeader, source: source4, destination: destination4)) { XCTAssertEqual($0 as? TCPPacketError, .invalidHeaderLength) }
        var reserved = valid; reserved[12] |= 0x02
        XCTAssertThrowsError(try TCPPacket.parse(reserved, source: source4, destination: destination4)) { XCTAssertEqual($0 as? TCPPacketError, .reservedBits) }
        var badChecksum = valid; badChecksum[17] ^= 1
        XCTAssertThrowsError(try TCPPacket.parse(badChecksum, source: source4, destination: destination4)) { XCTAssertEqual($0 as? TCPPacketError, .checksumMismatch) }
    }

    func testRejectsIllegalFlagsAndSYNData() {
        for flags in [TCPFlags([.syn, .fin]), TCPFlags([.syn, .rst]), TCPFlags([.fin, .rst])] {
            let bytes = segment(source: source4, destination: destination4, flags: flags)
            XCTAssertThrowsError(try TCPPacket.parse(bytes, source: source4, destination: destination4)) { XCTAssertEqual($0 as? TCPPacketError, .invalidFlags) }
        }
        let bytes = segment(source: source4, destination: destination4, flags: [.syn], payload: [1])
        XCTAssertThrowsError(try TCPPacket.parse(bytes, source: source4, destination: destination4)) { XCTAssertEqual($0 as? TCPPacketError, .invalidFlags) }
    }

    func testRejectsMixedAddressFamilies() {
        let bytes = segment(source: source4, destination: destination4)
        XCTAssertThrowsError(try TCPPacket.parse(bytes, source: source4, destination: destination6)) { XCTAssertEqual($0 as? TCPPacketError, .checksumMismatch) }
    }
}
