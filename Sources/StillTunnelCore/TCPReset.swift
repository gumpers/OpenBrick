/// Builds a TCP reset for a packet the tunnel cannot serve. This does not
/// implement a TCP stack. The caller decides which locally sourced packets
/// should be rejected and writes the returned IP packet to the tunnel flow.
public enum TCPReset {
    /// Returns nil for malformed packets, non-TCP packets and resets (to
    /// avoid reset loops). Sequence arithmetic follows RFC 9293 section 3.5.2.
    public static func reply(to packet: [UInt8]) -> [UInt8]? {
        guard let info = try? IPPacket.parse(packet), info.transportProtocol == IPPacketInfo.tcp else { return nil }
        guard isUnicastSource(info.source), isUnicastDestination(info.destination) else { return nil }
        if case .v4 = info.source {
            let headerLength = info.payload.lowerBound
            guard IPPacket.checksum(Array(packet[..<headerLength])) == 0 else { return nil }
        }
        let start = info.payload.lowerBound
        let length = info.payload.count
        let headerLength = Int(packet[start + 12] >> 4) * 4
        guard headerLength >= 20, headerLength <= length else { return nil }
        let incomingTCP = Array(packet[start..<info.payload.upperBound])
        let tcpLength = UInt32(incomingTCP.count)
        let incomingPseudo: [UInt8]
        switch (info.source, info.destination) {
        case (.v4(let source), .v4(let destination)):
            incomingPseudo = source.bytes + destination.bytes + [0, 6, UInt8(truncatingIfNeeded: tcpLength >> 8), UInt8(truncatingIfNeeded: tcpLength)]
        case (.v6(let source), .v6(let destination)):
            incomingPseudo = source.bytes + destination.bytes + [UInt8(truncatingIfNeeded: tcpLength >> 24), UInt8(truncatingIfNeeded: tcpLength >> 16), UInt8(truncatingIfNeeded: tcpLength >> 8), UInt8(truncatingIfNeeded: tcpLength), 0, 0, 0, 6]
        default: return nil
        }
        guard IPPacket.checksum(incomingPseudo + incomingTCP) == 0 else { return nil }
        let flags = packet[start + 13]
        guard flags & 0x04 == 0 else { return nil }

        func read32(_ offset: Int) -> UInt32 {
            packet[offset..<(offset + 4)].reduce(0) { ($0 << 8) | UInt32($1) }
        }
        func bytes(_ value: UInt32) -> [UInt8] {
            [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
        }
        let sequence: UInt32
        let acknowledgment: UInt32
        let responseFlags: UInt8
        if flags & 0x10 != 0 {
            sequence = read32(start + 8)
            acknowledgment = 0
            responseFlags = 0x04 // RST
        } else {
            sequence = 0
            let consumed = length - headerLength + (flags & 0x02 != 0 ? 1 : 0) + (flags & 0x01 != 0 ? 1 : 0)
            acknowledgment = read32(start + 4) &+ UInt32(consumed)
            responseFlags = 0x14 // RST, ACK
        }
        var tcp = [UInt8(info.destinationPort >> 8), UInt8(truncatingIfNeeded: info.destinationPort),
                   UInt8(info.sourcePort >> 8), UInt8(truncatingIfNeeded: info.sourcePort)]
            + bytes(sequence) + bytes(acknowledgment) + [0x50, responseFlags, 0, 0, 0, 0, 0, 0]
        let ip: [UInt8]
        let pseudo: [UInt8]
        switch (info.destination, info.source) {
        case (.v4(let source), .v4(let destination)):
            pseudo = source.bytes + destination.bytes + [0, 6, 0, 20]
            var header: [UInt8] = [0x45, 0, 0, 40, 0, 0, 0x40, 0, 64, 6, 0, 0] + source.bytes + destination.bytes
            let sum = IPPacket.checksum(header)
            header[10] = UInt8(sum >> 8); header[11] = UInt8(truncatingIfNeeded: sum)
            ip = header
        case (.v6(let source), .v6(let destination)):
            pseudo = source.bytes + destination.bytes + [0, 0, 0, 20, 0, 0, 0, 6]
            ip = [0x60, 0, 0, 0, 0, 20, 6, 64] + source.bytes + destination.bytes
        default:
            return nil
        }
        let sum = IPPacket.checksum(pseudo + tcp)
        tcp[16] = UInt8(sum >> 8); tcp[17] = UInt8(truncatingIfNeeded: sum)
        return ip + tcp
    }

    private static func isUnicastSource(_ address: IPAddress) -> Bool {
        switch address {
        case .v4(let a): return (a.value >> 24) != 0 && (a.value >> 24) != 255 && (a.value >> 28) != 14
        case .v6(let a): return (a.high != 0 || a.low != 0) && (a.high >> 56) != 0xff
        }
    }

    private static func isUnicastDestination(_ address: IPAddress) -> Bool {
        switch address {
        case .v4(let a): return (a.value >> 24) != 0 && a.value != 0xffff_ffff && (a.value >> 28) != 14
        case .v6(let a): return (a.high != 0 || a.low != 0) && (a.high >> 56) != 0xff
        }
    }
}
