/// Just enough IPv4/IPv6 parsing to sort packets read from
/// `NEPacketTunnelFlow`: addresses, protocol, ports and the transport
/// payload. TCP itself is lwIP's job; this only decides where a packet goes,
/// and builds UDP replies so DNS needs no TCP stack.
public struct IPPacketInfo: Equatable, Sendable {
    public static let tcp: UInt8 = 6
    public static let udp: UInt8 = 17

    public let source: IPAddress
    public let destination: IPAddress
    public let transportProtocol: UInt8
    public let sourcePort: UInt16
    public let destinationPort: UInt16
    /// UDP: the datagram payload. TCP: the TCP header onwards.
    public let payload: Range<Int>
    /// TCP SYN without ACK: a new connection.
    public let isConnectionRequest: Bool
}

public enum IPPacketError: Error, Equatable, Sendable {
    case truncated
    case unsupportedVersion(UInt8)
    case badLength
    /// IPv4 fragments are dropped: DNS queries and TCP segments from the
    /// local stack are never fragmented at the tunnel MTU.
    case fragment
    /// IPv6 extension headers, or any protocol other than TCP and UDP.
    case unsupportedProtocol(UInt8)
    /// TCP header/checksum/flag validation failed at the router boundary.
    case invalidTCP(TCPPacketError)
}

public enum IPPacket {
    public static func parse(_ p: [UInt8]) throws(IPPacketError) -> IPPacketInfo {
        guard let first = p.first else { throw .truncated }
        let source: IPAddress, destination: IPAddress, proto: UInt8, start: Int, end: Int
        switch first >> 4 {
        case 4:
            let headerLength = Int(first & 0x0F) * 4
            guard headerLength >= 20, p.count >= headerLength else { throw .truncated }
            let total = Int(p[2]) << 8 | Int(p[3])
            guard total >= headerLength, total <= p.count else { throw .badLength }
            let fragment = UInt16(p[6]) << 8 | UInt16(p[7])
            guard fragment & 0x3FFF == 0 else { throw .fragment } // MF or an offset
            proto = p[9]
            source = .v4(IPv4Address(bytes: p[12..<16])!)
            destination = .v4(IPv4Address(bytes: p[16..<20])!)
            start = headerLength
            end = total
        case 6:
            guard p.count >= 40 else { throw .truncated }
            let payloadLength = Int(p[4]) << 8 | Int(p[5])
            guard 40 + payloadLength <= p.count else { throw .badLength }
            proto = p[6]
            source = .v6(IPv6Address(bytes: p[8..<24])!)
            destination = .v6(IPv6Address(bytes: p[24..<40])!)
            start = 40
            end = 40 + payloadLength
        default:
            throw .unsupportedVersion(first >> 4)
        }
        func port(_ i: Int) -> UInt16 { UInt16(p[i]) << 8 | UInt16(p[i + 1]) }
        switch proto {
        case IPPacketInfo.udp:
            guard end - start >= 8 else { throw .truncated }
            let length = Int(port(start + 4))
            guard length >= 8, start + length <= end else { throw .badLength }
            return IPPacketInfo(source: source, destination: destination, transportProtocol: proto,
                                sourcePort: port(start), destinationPort: port(start + 2),
                                payload: (start + 8)..<(start + length), isConnectionRequest: false)
        case IPPacketInfo.tcp:
            guard end - start >= 20 else { throw .truncated }
            let flags = p[start + 13]
            return IPPacketInfo(source: source, destination: destination, transportProtocol: proto,
                                sourcePort: port(start), destinationPort: port(start + 2),
                                payload: start..<end, isConnectionRequest: flags & 0x12 == 0x02)
        default:
            throw .unsupportedProtocol(proto)
        }
    }

    /// Parse and validate the TCP segment carried by an IP packet. Keeping
    /// this seam beside IP parsing ensures malformed TCP never reaches a
    /// future flow table or TLS handler.
    public static func parseTCP(_ p: [UInt8]) throws(IPPacketError) -> (IPPacketInfo, TCPPacket) {
        let info = try parse(p)
        guard info.transportProtocol == IPPacketInfo.tcp else {
            throw .unsupportedProtocol(info.transportProtocol)
        }
        do {
            return (info, try TCPPacket.parse(Array(p[info.payload]), source: info.source, destination: info.destination))
        } catch {
            throw .invalidTCP(error)
        }
    }

    /// A UDP datagram with a valid checksum. Both addresses must be the same
    /// family; nil otherwise, or when the payload can't fit.
    public static func udp(from source: IPAddress, port sourcePort: UInt16, to destination: IPAddress,
                           port destinationPort: UInt16, payload: [UInt8]) -> [UInt8]? {
        let udpLength = 8 + payload.count
        guard udpLength <= 65_535 - 40 else { return nil }
        var udp: [UInt8] = [UInt8(sourcePort >> 8), UInt8(truncatingIfNeeded: sourcePort),
                            UInt8(destinationPort >> 8), UInt8(truncatingIfNeeded: destinationPort),
                            UInt8(udpLength >> 8), UInt8(truncatingIfNeeded: udpLength), 0, 0] + payload
        let lengthBytes = [UInt8(udpLength >> 8), UInt8(truncatingIfNeeded: udpLength)]
        switch (source, destination) {
        case (.v4(let s), .v4(let d)):
            var sum = checksum(s.bytes + d.bytes + [0, IPPacketInfo.udp] + lengthBytes + udp)
            if sum == 0 { sum = 0xFFFF }
            udp[6] = UInt8(sum >> 8); udp[7] = UInt8(truncatingIfNeeded: sum)
            let total = 20 + udpLength
            var ip: [UInt8] = [0x45, 0, UInt8(total >> 8), UInt8(truncatingIfNeeded: total), 0, 0, 0x40, 0,
                               64, IPPacketInfo.udp, 0, 0] + s.bytes + d.bytes
            let headerSum = checksum(ip)
            ip[10] = UInt8(headerSum >> 8); ip[11] = UInt8(truncatingIfNeeded: headerSum)
            return ip + udp
        case (.v6(let s), .v6(let d)):
            var sum = checksum(s.bytes + d.bytes + [0, 0] + lengthBytes + [0, 0, 0, IPPacketInfo.udp] + udp)
            if sum == 0 { sum = 0xFFFF } // RFC 8200 8.1: zero isn't allowed over IPv6
            udp[6] = UInt8(sum >> 8); udp[7] = UInt8(truncatingIfNeeded: sum)
            let ip: [UInt8] = [0x60, 0, 0, 0] + lengthBytes + [IPPacketInfo.udp, 64] + s.bytes + d.bytes
            return ip + udp
        default:
            return nil
        }
    }

    /// RFC 1071 Internet checksum.
    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < bytes.count {
            sum += UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1])
            i += 2
        }
        if i < bytes.count { sum += UInt32(bytes[i]) << 8 }
        while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum)
    }
}

/// Where to send the reply to a DNS query that was forwarded upstream.
public struct PendingDNSReply: Equatable, Sendable {
    public let client: IPAddress
    public let clientPort: UInt16
    public let resolver: IPAddress

    /// The UDP/IP packet carrying `payload` back to the client.
    public func packet(_ payload: [UInt8]) -> [UInt8]? {
        IPPacket.udp(from: resolver, port: TrafficPolicy.dnsPort, to: client, port: clientPort, payload: payload)
    }
}

/// What to do with one packet read from the tunnel.
public enum PacketAction: Sendable {
    /// Write this packet back to the tunnel.
    case reply([UInt8])
    /// Resolve upstream, build the payload with the responder's
    /// `forwardedAnswer`, then write `pending.packet(payload)`.
    case forwardDNS(DNSQuery, zone: String, pending: PendingDNSReply)
    /// Hand to the userspace TCP stack: a new intercepted HTTPS flow whose
    /// address the pool still maps (open it in `FlowTable`), DNS over TCP,
    /// or a later segment of either.
    case tcp(IPPacketInfo, TCPDisposition)
    /// Hand to the TCP stack to answer RST: a closed port, or an address the
    /// pool no longer maps (an answer cached past its TTL, after reclaim).
    case resetTCP(IPPacketInfo)
    case drop(String)
}

/// Packets in, actions out: applies `TrafficPolicy` and runs the DNS
/// responder for UDP/53.
public struct TunnelPacketRouter: Sendable {
    public var responder: TunnelDNSResponder
    public let traffic: TrafficPolicy

    public init(responder: TunnelDNSResponder, traffic: TrafficPolicy) {
        self.responder = responder
        self.traffic = traffic
    }

    public mutating func route(_ packet: [UInt8],
                               inUse: (SyntheticAddressPool.Assignment) -> Bool = { _ in false }) -> PacketAction {
        let info: IPPacketInfo
        do throws(IPPacketError) {
            info = try IPPacket.parse(packet)
        } catch {
            return .drop("unparsable packet: \(error)")
        }
        switch info.transportProtocol {
        case IPPacketInfo.udp:
            switch traffic.udp(destination: info.destination, port: info.destinationPort) {
            case .dropQUIC: return .drop("QUIC to a synthetic address")
            case .drop: return .drop("UDP to \(info.destination) port \(info.destinationPort)")
            case .resolveDNS:
                let pending = PendingDNSReply(client: info.source, clientPort: info.sourcePort, resolver: info.destination)
                switch responder.respond(to: Array(packet[info.payload]), inUse: inUse) {
                case .drop: return .drop("not a DNS query")
                case .reply(let payload):
                    guard let reply = pending.packet(payload) else { return .drop("reply does not fit") }
                    return .reply(reply)
                case .forward(let query, let zone):
                    return .forwardDNS(query, zone: zone, pending: pending)
                }
            }
        case IPPacketInfo.tcp:
            do { _ = try IPPacket.parseTCP(packet) }
            catch { return .drop("invalid TCP: \(error)") }
            let disposition = traffic.tcp(destination: info.destination, port: info.destinationPort)
            switch disposition {
            case .reset:
                return .resetTCP(info)
            case .intercept where info.isConnectionRequest:
                guard responder.pool.host(for: info.destination) != nil else { return .resetTCP(info) }
                return .tcp(info, disposition)
            case .intercept, .dnsOverTCP:
                return .tcp(info, disposition)
            }
        default:
            return .drop("unsupported transport")
        }
    }
}
