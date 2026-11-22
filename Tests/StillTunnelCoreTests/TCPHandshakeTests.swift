import XCTest
@testable import StillTunnelCore

final class TCPHandshakeTests: XCTestCase {
    private let peer = IPAddress.v4(IPv4Address(198, 18, 0, 1))
    private let local = IPAddress.v4(IPv4Address(198, 18, 0, 2))

    private func packet(flags: TCPFlags, sequence: UInt32 = 100, ack: UInt32 = 0,
                        sourcePort: UInt16 = 40_000, window: UInt16 = 1000,
                        options: [UInt8] = [], payload: [UInt8] = []) throws -> TCPPacket {
        var bytes: [UInt8] = [UInt8(sourcePort >> 8), UInt8(truncatingIfNeeded: sourcePort), 1, 187]
        for value in [sequence, ack] {
            bytes += [UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
        }
        bytes += [UInt8((5 + options.count / 4) << 4), UInt8(truncatingIfNeeded: flags.rawValue), UInt8(window >> 8), UInt8(truncatingIfNeeded: window), 0, 0, 0, 0] + options + payload
        let pseudo = IPv4Address(198, 18, 0, 1).bytes + IPv4Address(198, 18, 0, 2).bytes + [0, IPPacketInfo.tcp, UInt8(bytes.count >> 8), UInt8(truncatingIfNeeded: bytes.count)]
        let checksum = IPPacket.checksum(pseudo + bytes)
        bytes[16] = UInt8(checksum >> 8); bytes[17] = UInt8(truncatingIfNeeded: checksum)
        return try TCPPacket.parse(bytes, source: peer, destination: local)
    }

    private func handshake(localSequence: UInt32 = 200) -> TCPPassiveHandshake {
        TCPPassiveHandshake(peerAddress: peer, localAddress: local, peerPort: 40_000, localPort: 443, localInitialSequence: localSequence)
    }

    func testHandshakeAndDuplicateSyn() throws {
        var h = handshake()
        let syn = try packet(flags: .syn)
        XCTAssertEqual(h.receive(syn, source: peer, destination: local), .sendSynAck(sequence: 200, acknowledgement: 101))
        XCTAssertEqual(h.receive(syn, source: peer, destination: local), .sendSynAck(sequence: 200, acknowledgement: 101))
        XCTAssertEqual(h.receive(try packet(flags: .ack, sequence: 101, ack: 201), source: peer, destination: local), .established(peerNext: 101, localNext: 201))
        XCTAssertEqual(h.state, .established)
        XCTAssertEqual(h.receive(syn, source: peer, destination: local), .ignore)
    }

    func testRejectsWrongFlowAckFlagsAndEarlyDataWithoutAdvancing() throws {
        var h = handshake()
        XCTAssertEqual(h.receive(try packet(flags: .syn, sourcePort: 40_001), source: peer, destination: local), .ignore)
        XCTAssertEqual(h.receive(try packet(flags: .syn), source: local, destination: peer), .ignore)
        XCTAssertEqual(h.receive(try packet(flags: .syn, window: 0), source: peer, destination: local), .ignore)
        XCTAssertEqual(h.receive(try packet(flags: .syn, options: [1, 1, 1, 1]), source: peer, destination: local), .ignore)
        XCTAssertEqual(h.state, .listening)
        _ = h.receive(try packet(flags: .syn), source: peer, destination: local)
        for bad in [try packet(flags: .ack, sequence: 101, ack: 200), try packet(flags: .ack, sequence: 102, ack: 201), try packet(flags: [.ack, .fin], sequence: 101, ack: 201), try packet(flags: .ack, sequence: 101, ack: 201, payload: [42]), try packet(flags: .rst)] {
            XCTAssertEqual(h.receive(bad, source: peer, destination: local), .ignore)
            XCTAssertEqual(h.state, .synReceived)
        }
        XCTAssertEqual(h.receive(try packet(flags: .ack, sequence: 101, ack: 201), source: peer, destination: local), .established(peerNext: 101, localNext: 201))
    }

    func testSequenceWrapAndCancellation() throws {
        var h = handshake(localSequence: .max)
        XCTAssertEqual(h.receive(try packet(flags: .syn, sequence: .max), source: peer, destination: local), .sendSynAck(sequence: .max, acknowledgement: 0))
        XCTAssertEqual(h.receive(try packet(flags: .ack, sequence: 0, ack: 0), source: peer, destination: local), .established(peerNext: 0, localNext: 0))
        h.cancel()
        XCTAssertEqual(h.receive(try packet(flags: .syn), source: peer, destination: local), .ignore)
        XCTAssertEqual(h.state, .cancelled)
    }
}
