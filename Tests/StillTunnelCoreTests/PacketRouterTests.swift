import XCTest
@testable import StillTunnelCore

final class PacketRouterTests: XCTestCase {
    let client4 = IPAddress.v4(IPv4Address(198, 18, 0, 1))
    let resolver4 = IPAddress.v4(IPv4Address(198, 18, 0, 2))
    let client6 = IPAddress.v6(IPv6Address("fd94:93ee:d913::1")!)
    let resolver6 = IPAddress.v6(IPv6Address("fd94:93ee:d913::2")!)

    func router(clock: ManualClock = ManualClock()) -> TunnelPacketRouter {
        TunnelPacketRouter(responder: makeResponder(clock: clock), traffic: TunnelNetworkSettingsPlan.syntheticAddress().traffic)
    }

    func tcpSYN(to destination: IPv4Address, port: UInt16, flags: UInt8 = 0x02) -> [UInt8] {
        var tcp: [UInt8] = [0xC0, 0x01, UInt8(port >> 8), UInt8(port & 0xFF), 0, 0, 0, 1, 0, 0, 0, 0, 0x50, flags,
                            0xFF, 0xFF, 0, 0, 0, 0]
        let total = 20 + tcp.count
        let pseudo = [198, 18, 0, 1] + destination.bytes + [0, IPPacketInfo.tcp, UInt8(tcp.count >> 8), UInt8(tcp.count)]
        let tcpSum = IPPacket.checksum(pseudo + tcp)
        tcp[16] = UInt8(tcpSum >> 8); tcp[17] = UInt8(truncatingIfNeeded: tcpSum)
        return [0x45, 0, 0, UInt8(total), 0, 0, 0x40, 0, 64, 6, 0, 0] + [198, 18, 0, 1] + destination.bytes + tcp
    }

    /// Checksum of pseudo-header plus UDP segment folds to zero when valid.
    func assertValidUDPChecksum(_ packet: [UInt8], file: StaticString = #filePath, line: UInt = #line) {
        let info = try! IPPacket.parse(packet)
        let udp = Array(packet[(info.payload.lowerBound - 8)..<info.payload.upperBound])
        let length = [UInt8(udp.count >> 8), UInt8(udp.count & 0xFF)]
        let pseudo: [UInt8]
        switch (info.source, info.destination) {
        case (.v4(let s), .v4(let d)): pseudo = s.bytes + d.bytes + [0, 17] + length
        case (.v6(let s), .v6(let d)): pseudo = s.bytes + d.bytes + [0, 0] + length + [0, 0, 0, 17]
        default: return XCTFail("mixed families", file: file, line: line)
        }
        XCTAssertEqual(IPPacket.checksum(pseudo + udp), 0, file: file, line: line)
        if packet[0] >> 4 == 4 { XCTAssertEqual(IPPacket.checksum(Array(packet[0..<20])), 0, "IPv4 header", file: file, line: line) }
    }

    func testAnswersDNSOverIPv4() throws {
        var r = router()
        let packet = try XCTUnwrap(IPPacket.udp(from: client4, port: 50_000, to: resolver4, port: 53, payload: query("pbs.twimg.com")))
        guard case .reply(let reply) = r.route(packet) else { return XCTFail("expected a reply") }
        let info = try IPPacket.parse(reply)
        XCTAssertEqual(info.source, resolver4)
        XCTAssertEqual(info.destination, client4)
        XCTAssertEqual(info.sourcePort, 53)
        XCTAssertEqual(info.destinationPort, 50_000)
        assertValidUDPChecksum(reply)
        let m = try DNSMessage(parsing: Array(reply[info.payload]))
        XCTAssertEqual(m.answers.first?.data, [198, 18, 0, 3])
    }

    func testAnswersDNSOverIPv6() throws {
        var r = router()
        let packet = try XCTUnwrap(IPPacket.udp(from: client6, port: 5353, to: resolver6, port: 53,
                                                payload: query("video.twimg.com", .aaaa)))
        guard case .reply(let reply) = r.route(packet) else { return XCTFail("expected a reply") }
        assertValidUDPChecksum(reply)
        let info = try IPPacket.parse(reply)
        XCTAssertEqual(try DNSMessage(parsing: Array(reply[info.payload])).answers.first?.data,
                       IPv6Address("fd94:93ee:d913::3")!.bytes)
    }

    func testForwardsInZoneNamesWithAReplyAddress() throws {
        var r = router()
        let packet = try XCTUnwrap(IPPacket.udp(from: client4, port: 40_000, to: resolver4, port: 53, payload: query("abs.twimg.com")))
        guard case .forwardDNS(let q, let zone, let pending) = r.route(packet) else { return XCTFail("expected forward") }
        XCTAssertEqual(zone, "twimg.com")
        let answer = r.responder.forwardedAnswer(for: q, addresses: [.v4(IPv4Address(151, 101, 0, 1))], ttl: 120)
        let reply = try XCTUnwrap(pending.packet(answer))
        let info = try IPPacket.parse(reply)
        XCTAssertEqual(info.destination, client4)
        XCTAssertEqual(info.destinationPort, 40_000)
        assertValidUDPChecksum(reply)
    }

    func testDropsQUICAndStrayUDP() throws {
        var r = router()
        let quic = try XCTUnwrap(IPPacket.udp(from: client4, port: 1, to: .v4(IPv4Address(198, 18, 0, 3)), port: 443, payload: [0xC0]))
        guard case .drop(let reason) = r.route(quic) else { return XCTFail("QUIC must drop") }
        XCTAssertTrue(reason.contains("QUIC"))
        let stray = try XCTUnwrap(IPPacket.udp(from: client4, port: 1, to: .v4(IPv4Address(198, 18, 0, 3)), port: 123, payload: [0]))
        guard case .drop = r.route(stray) else { return XCTFail("stray UDP must drop") }
    }

    func testTCPGoesToTheStackOnlyForMappedAddresses() throws {
        var r = router()
        _ = r.route(IPPacket.udp(from: client4, port: 1, to: resolver4, port: 53, payload: query("pbs.twimg.com"))!)
        guard case .tcp(let info, .intercept) = r.route(tcpSYN(to: IPv4Address(198, 18, 0, 3), port: 443)) else {
            return XCTFail("expected intercept")
        }
        XCTAssertTrue(info.isConnectionRequest)
        XCTAssertEqual(FlowKey(info), FlowKey(destination: .v4(IPv4Address(198, 18, 0, 3)), destinationPort: 443, sourcePort: 0xC001))
        guard case .resetTCP = r.route(tcpSYN(to: IPv4Address(198, 18, 0, 9), port: 443)) else {
            return XCTFail("unmapped synthetic address must reset")
        }
        guard case .resetTCP = r.route(tcpSYN(to: IPv4Address(198, 18, 0, 3), port: 80)) else { return XCTFail("port 80 must reset") }
        guard case .tcp(let ack, .intercept) = r.route(tcpSYN(to: IPv4Address(198, 18, 0, 3), port: 443, flags: 0x10)) else {
            return XCTFail("later segments go to the stack")
        }
        XCTAssertFalse(ack.isConnectionRequest)
    }

    func testDropsTCPWithBadChecksumBeforeTheStack() {
        var r = router()
        var packet = tcpSYN(to: IPv4Address(198, 18, 0, 3), port: 443)
        packet[20 + 16] ^= 1
        guard case .drop(let reason) = r.route(packet) else { return XCTFail("bad TCP must drop") }
        XCTAssertTrue(reason.contains("invalid TCP"))
    }

    func testRejectsMalformedPackets() {
        XCTAssertThrowsError(try IPPacket.parse([])) { XCTAssertEqual($0 as? IPPacketError, .truncated) }
        XCTAssertThrowsError(try IPPacket.parse([0x55])) { XCTAssertEqual($0 as? IPPacketError, .unsupportedVersion(5)) }
        var fragment = IPPacket.udp(from: client4, port: 1, to: resolver4, port: 53, payload: query("pbs.twimg.com"))!
        fragment[6] = 0x20 // MF
        XCTAssertThrowsError(try IPPacket.parse(fragment)) { XCTAssertEqual($0 as? IPPacketError, .fragment) }
        var long = IPPacket.udp(from: client4, port: 1, to: resolver4, port: 53, payload: [1, 2])!
        long[3] = 200
        XCTAssertThrowsError(try IPPacket.parse(long)) { XCTAssertEqual($0 as? IPPacketError, .badLength) }
        var icmp = IPPacket.udp(from: client4, port: 1, to: resolver4, port: 53, payload: [1, 2])!
        icmp[9] = 1
        XCTAssertThrowsError(try IPPacket.parse(icmp)) { XCTAssertEqual($0 as? IPPacketError, .unsupportedProtocol(1)) }
        XCTAssertNil(IPPacket.udp(from: client4, port: 1, to: resolver6, port: 53, payload: []), "mixed families")
    }

    func testRandomPacketsNeverCrashTheRouter() {
        var rng = SplitMix64(seed: 0xD15C0)
        var r = router()
        let valid = IPPacket.udp(from: client4, port: 9, to: resolver4, port: 53, payload: query("pbs.twimg.com"))!
        for i in 0..<20_000 {
            var packet: [UInt8]
            if i % 2 == 0 {
                packet = (0..<Int.random(in: 0...120, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
                if !packet.isEmpty { packet[0] = [0x45, 0x60, 0x4F, 0x46].randomElement(using: &rng)! }
            } else {
                packet = valid
                for _ in 0..<Int.random(in: 1...3, using: &rng) {
                    packet[Int.random(in: 0..<packet.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
                }
                if Bool.random(using: &rng) { packet = Array(packet.prefix(Int.random(in: 0...packet.count, using: &rng))) }
            }
            _ = r.route(packet)
        }
    }
}
