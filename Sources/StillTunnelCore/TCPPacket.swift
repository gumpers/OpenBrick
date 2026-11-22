import Foundation

/// TCP control bits in wire order. NS is bit 8 (the low bit of the data-offset byte).
public struct TCPFlags: OptionSet, Equatable, Sendable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let fin = TCPFlags(rawValue: 1 << 0)
    public static let syn = TCPFlags(rawValue: 1 << 1)
    public static let rst = TCPFlags(rawValue: 1 << 2)
    public static let psh = TCPFlags(rawValue: 1 << 3)
    public static let ack = TCPFlags(rawValue: 1 << 4)
    public static let urg = TCPFlags(rawValue: 1 << 5)
    public static let ece = TCPFlags(rawValue: 1 << 6)
    public static let cwr = TCPFlags(rawValue: 1 << 7)
    public static let ns = TCPFlags(rawValue: 1 << 8)
}

public enum TCPPacketError: Error, Equatable, Sendable {
    case truncated
    case invalidPort
    case invalidHeaderLength
    case reservedBits
    case invalidFlags
    case checksumMismatch
}

/// One validated TCP segment. The caller still owns TCP state (ACK/window,
/// retransmission, handshake and reset policy); this value only proves that
/// the bytes can be safely interpreted as one segment for a known IP flow.
public struct TCPPacket: Equatable, Sendable {
    public let sourcePort: UInt16
    public let destinationPort: UInt16
    public let sequenceNumber: UInt32
    public let acknowledgementNumber: UInt32
    public let flags: TCPFlags
    public let windowSize: UInt16
    public let urgentPointer: UInt16
    public let headerLength: Int
    public let payload: [UInt8]

    public var isSYN: Bool { flags.contains(.syn) }
    public var isACK: Bool { flags.contains(.ack) }
    public var isRST: Bool { flags.contains(.rst) }
    public var isFIN: Bool { flags.contains(.fin) }

    /// Converts only data-bearing, post-handshake segments to the narrow
    /// reassembly seam. SYN/SYN-ACK belongs to the future TCP state machine.
    public var orderedPayload: TCPStreamSegment? {
        guard !flags.contains(.syn) else { return nil }
        return TCPStreamSegment(sequenceNumber: sequenceNumber, payload: payload,
                                fin: flags.contains(.fin), rst: flags.contains(.rst))
    }

    /// Parse a TCP segment without an IP header and verify its pseudo-header
    /// checksum against the supplied source and destination addresses.
    public static func parse(_ bytes: [UInt8], source: IPAddress,
                             destination: IPAddress) throws(TCPPacketError) -> TCPPacket {
        guard bytes.count >= 20 else { throw .truncated }
        let sourcePort = word(bytes, at: 0)
        let destinationPort = word(bytes, at: 2)
        guard sourcePort != 0, destinationPort != 0 else { throw .invalidPort }
        let dataOffset = Int(bytes[12] >> 4)
        guard dataOffset >= 5 else { throw .invalidHeaderLength }
        let headerLength = dataOffset * 4
        guard headerLength <= bytes.count else { throw .truncated }
        guard bytes[12] & 0x0E == 0 else { throw .reservedBits }
        let flags = TCPFlags(rawValue: UInt16(bytes[12] & 1) << 8 | UInt16(bytes[13]))
        guard !(flags.contains(.syn) && (flags.contains(.fin) || flags.contains(.rst))),
              !(flags.contains(.fin) && flags.contains(.rst)),
              !(flags.contains(.syn) && !bytes[(headerLength)..<bytes.count].isEmpty) else {
            throw .invalidFlags
        }
        guard checksum(bytes, source: source, destination: destination) else { throw .checksumMismatch }
        return TCPPacket(sourcePort: sourcePort, destinationPort: destinationPort,
                         sequenceNumber: dword(bytes, at: 4), acknowledgementNumber: dword(bytes, at: 8),
                         flags: flags, windowSize: word(bytes, at: 14), urgentPointer: word(bytes, at: 18),
                         headerLength: headerLength, payload: Array(bytes[headerLength...]))
    }

    private init(sourcePort: UInt16, destinationPort: UInt16, sequenceNumber: UInt32,
                 acknowledgementNumber: UInt32, flags: TCPFlags, windowSize: UInt16,
                 urgentPointer: UInt16, headerLength: Int, payload: [UInt8]) {
        self.sourcePort = sourcePort; self.destinationPort = destinationPort
        self.sequenceNumber = sequenceNumber; self.acknowledgementNumber = acknowledgementNumber
        self.flags = flags; self.windowSize = windowSize; self.urgentPointer = urgentPointer
        self.headerLength = headerLength; self.payload = payload
    }

    private static func word(_ bytes: [UInt8], at index: Int) -> UInt16 {
        UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1])
    }

    private static func dword(_ bytes: [UInt8], at index: Int) -> UInt32 {
        UInt32(bytes[index]) << 24 | UInt32(bytes[index + 1]) << 16 |
        UInt32(bytes[index + 2]) << 8 | UInt32(bytes[index + 3])
    }

    private static func checksum(_ bytes: [UInt8], source: IPAddress, destination: IPAddress) -> Bool {
        let length = UInt32(bytes.count)
        let pseudo: [UInt8]
        switch (source, destination) {
        case (.v4(let source), .v4(let destination)) where length <= UInt32(UInt16.max):
            pseudo = source.bytes + destination.bytes + [0, IPPacketInfo.tcp,
                       UInt8(length >> 8), UInt8(truncatingIfNeeded: length)]
        case (.v6(let source), .v6(let destination)):
            pseudo = source.bytes + destination.bytes + [UInt8(length >> 24), UInt8(length >> 16), UInt8(length >> 8),
                       UInt8(truncatingIfNeeded: length), 0, 0, 0, IPPacketInfo.tcp]
        default:
            return false
        }
        return IPPacket.checksum(pseudo + bytes) == 0
    }
}
