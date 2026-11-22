import XCTest
@testable import StillTunnelCore

final class TCPResetTests: XCTestCase {
    private func segment(flags: UInt8, sequence: UInt32 = 1, acknowledgment: UInt32 = 0,
                         options: [UInt8] = [], data: [UInt8] = [], ipv6: Bool = false) -> [UInt8] {
        func bytes(_ n: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: n >> $0) } }
        var tcp: [UInt8] = [0xc0, 1, 1, 0xbb]
        tcp += bytes(sequence)
        tcp += bytes(acknowledgment)
        tcp += [UInt8((20 + options.count) << 2), flags, 0, 0, 0, 0, 0, 0]
        tcp += options
        tcp += data
        if ipv6 {
            var ip: [UInt8] = [0x60, 0, 0, 0, UInt8(tcp.count >> 8), UInt8(truncatingIfNeeded: tcp.count), 6, 64]
            let source = IPv6Address("fd94:93ee:d913::1")!.bytes
            let destination = IPv6Address("fd94:93ee:d913::3")!.bytes
            ip += source + destination
            let pseudo = source + destination + [UInt8(tcp.count >> 24), UInt8(tcp.count >> 16), UInt8(tcp.count >> 8), UInt8(tcp.count), 0, 0, 0, 6]
            let sum = IPPacket.checksum(pseudo + tcp)
            tcp[16] = UInt8(sum >> 8); tcp[17] = UInt8(truncatingIfNeeded: sum)
            return ip + tcp
        }
        let total = 20 + tcp.count
        var ip = [0x45, 0, UInt8(total >> 8), UInt8(truncatingIfNeeded: total), 0, 0, 0x40, 0, 64, 6, 0, 0]
            + [198, 18, 0, 1, 198, 18, 0, 3]
        let pseudo = Array(ip[12..<20]) + [0, 6, UInt8(tcp.count >> 8), UInt8(truncatingIfNeeded: tcp.count)]
        let sum = IPPacket.checksum(pseudo + tcp)
        tcp[16] = UInt8(sum >> 8); tcp[17] = UInt8(truncatingIfNeeded: sum)
        let ipSum = IPPacket.checksum(ip)
        ip[10] = UInt8(ipSum >> 8); ip[11] = UInt8(truncatingIfNeeded: ipSum)
        return ip + tcp
    }

    private func assertChecksums(_ packet: [UInt8], file: StaticString = #filePath, line: UInt = #line) throws {
        let info = try IPPacket.parse(packet)
        let tcp = Array(packet[info.payload])
        let pseudo: [UInt8]
        switch (info.source, info.destination) {
        case (.v4(let s), .v4(let d)):
            pseudo = s.bytes + d.bytes + [0, 6, 0, 20]
            XCTAssertEqual(IPPacket.checksum(Array(packet.prefix(20))), 0, file: file, line: line)
        case (.v6(let s), .v6(let d)):
            pseudo = s.bytes + d.bytes + [0, 0, 0, 20, 0, 0, 0, 6]
        default: return XCTFail("mixed families", file: file, line: line)
        }
        XCTAssertEqual(IPPacket.checksum(pseudo + tcp), 0, file: file, line: line)
    }

    func testResetForSynInBothFamilies() throws {
        for ipv6 in [false, true] {
            let input = segment(flags: 0x02, ipv6: ipv6)
            let reply = try XCTUnwrap(TCPReset.reply(to: input))
            let requestInfo = try IPPacket.parse(input)
            let info = try IPPacket.parse(reply)
            XCTAssertEqual(info.source, requestInfo.destination)
            XCTAssertEqual(info.destination, requestInfo.source)
            XCTAssertEqual(info.sourcePort, 443)
            XCTAssertEqual(info.destinationPort, 0xc001)
            XCTAssertEqual(Array(Array(reply[info.payload])[4..<14]), [0, 0, 0, 0, 0, 0, 0, 2, 0x50, 0x14])
            try assertChecksums(reply)
        }
    }

    func testAcknowledgedSegmentUsesItsAcknowledgmentAsResetSequence() throws {
        let reply = try XCTUnwrap(TCPReset.reply(to: segment(flags: 0x10, acknowledgment: 0x12345678)))
        let info = try IPPacket.parse(reply)
        XCTAssertEqual(Array(Array(reply[info.payload])[4..<14]), [0x12, 0x34, 0x56, 0x78, 0, 0, 0, 0, 0x50, 0x04])
        try assertChecksums(reply)
    }

    func testUnacknowledgedPayloadAndControlFlagsAdvanceWithWrapping() throws {
        let input = segment(flags: 0x03, sequence: 0xffff_fffe, options: [1, 1, 1, 1], data: [7, 8, 9])
        let reply = try XCTUnwrap(TCPReset.reply(to: input))
        let info = try IPPacket.parse(reply)
        XCTAssertEqual(Array(Array(reply[info.payload])[8..<14]), [0, 0, 0, 3, 0x50, 0x14])
        try assertChecksums(reply)
    }

    func testRejectsResetsAndMalformedPackets() {
        XCTAssertNil(TCPReset.reply(to: segment(flags: 0x04)))
        XCTAssertNil(TCPReset.reply(to: segment(flags: 0x14)))
        var shortHeader = segment(flags: 0x02)
        shortHeader[32] = 0x40
        XCTAssertNil(TCPReset.reply(to: shortHeader))
        shortHeader[32] = 0x60
        XCTAssertNil(TCPReset.reply(to: shortHeader))
        XCTAssertNil(TCPReset.reply(to: Array(segment(flags: 2).dropLast())))
        var fragment = segment(flags: 2)
        fragment[6] = 0x20
        XCTAssertNil(TCPReset.reply(to: fragment))
        XCTAssertNil(TCPReset.reply(to: []))
        var badIP = segment(flags: 2)
        badIP[12] ^= 1
        XCTAssertNil(TCPReset.reply(to: badIP))
        var badTCP = segment(flags: 2)
        badTCP[36] ^= 1
        XCTAssertNil(TCPReset.reply(to: badTCP))
        var badIPv6TCP = segment(flags: 2, ipv6: true)
        badIPv6TCP[56] ^= 1
        XCTAssertNil(TCPReset.reply(to: badIPv6TCP))
    }

    func testRouterResetActionCanProduceReset() throws {
        var router = TunnelPacketRouter(responder: makeResponder(clock: ManualClock()), traffic: TunnelNetworkSettingsPlan.syntheticAddress().traffic)
        let packet = segment(flags: 2)
        guard case .resetTCP = router.route(packet) else { return XCTFail("unmapped address must reset") }
        let reply = try XCTUnwrap(TCPReset.reply(to: packet))
        try assertChecksums(reply)
    }
}
