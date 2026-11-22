/// DNS over UDP, RFC 1035 section 4, with the EDNS0 OPT record of RFC 6891.
///
/// The parser is bounded: it never reads past the packet, follows at most
/// `maxCompressionJumps` pointers per name and only ever backwards, caps
/// labels at 63 bytes and names at 255 wire bytes, and caps record counts.
/// Malformed input throws `DNSWireError`; it never traps.

public enum DNSWireError: Error, Equatable, Sendable {
    /// Shorter than a header, or a field runs past the end.
    case truncated
    case tooLarge(Int)
    /// A length octet of 64...191. On the wire a label over 63 bytes can't
    /// be written without setting the top bits, which RFC 1035 reserves
    /// (0b01 and 0b10; RFC 6891 retired the extended label types), so the
    /// two cases are one error.
    case labelTooLong(Int)
    /// Over 255 bytes in wire form, length octets and root included.
    case nameTooLong
    /// A pointer that doesn't point strictly backwards, or too many jumps.
    case compressionLoop
    /// A pointer into the header or past the end.
    case pointerOutOfRange
    /// A byte the tunnel won't accept in a host-name label: '.', a control
    /// byte, a space or anything above 0x7E.
    case invalidLabelCharacter
    case tooManyRecords
    case trailingBytes
    /// A CNAME's encoded target must consume its RDATA exactly.
    case malformedCNAME
    // Query-shape errors (`DNSQuery`).
    case notAQuery
    case unsupportedOpcode(UInt8)
    case questionCount(Int)
    case unexpectedRecords
    /// OPT not at the root, or more than one OPT. (OPT in the answer or
    /// authority section is `unexpectedRecords`.)
    case malformedOPT
}

/// Record and query types the tunnel names. Others pass through as numbers.
public struct DNSRecordType: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let a = DNSRecordType(rawValue: 1)
    public static let cname = DNSRecordType(rawValue: 5)
    public static let aaaa = DNSRecordType(rawValue: 28)
    public static let opt = DNSRecordType(rawValue: 41)
    public static let svcb = DNSRecordType(rawValue: 64)
    public static let https = DNSRecordType(rawValue: 65)
    public static let any = DNSRecordType(rawValue: 255)

    public var description: String {
        switch self {
        case .a: return "A"
        case .cname: return "CNAME"
        case .aaaa: return "AAAA"
        case .opt: return "OPT"
        case .svcb: return "SVCB"
        case .https: return "HTTPS"
        case .any: return "ANY"
        default: return "TYPE\(rawValue)"
        }
    }
}

public enum DNSClass {
    public static let internet: UInt16 = 1
}

/// Header RCODE values the tunnel sends (RFC 1035 4.1.1).
public enum DNSResponseCode: UInt8, Sendable {
    case noError = 0
    case formatError = 1
    case serverFailure = 2
    case nameError = 3 // NXDOMAIN
    case notImplemented = 4
    case refused = 5
}

/// A domain name as labels, case kept as received (resolvers using 0x20
/// case randomisation expect the question echoed exactly).
public struct DNSName: Hashable, Sendable, CustomStringConvertible {
    public let labels: [String]

    public init(labels: [String]) { self.labels = labels }

    /// From dotted text. Returns nil for empty labels, labels over 63 bytes,
    /// names over 255 wire bytes or bytes `DNSWireError.invalidLabelCharacter`
    /// covers. A single trailing dot is allowed.
    public init?(_ text: String) {
        var t = Substring(text)
        if t.hasSuffix(".") { t = t.dropLast() }
        if t.isEmpty { self.init(labels: []); return }
        let parts = t.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 63 && $0.utf8.allSatisfy(DNSName.isAllowed) }),
              parts.reduce(1, { $0 + 1 + $1.utf8.count }) <= 255 else { return nil }
        self.init(labels: parts)
    }

    static func isAllowed(_ byte: UInt8) -> Bool { byte > 0x20 && byte < 0x7F && byte != 0x2E }

    /// Dotted, without a trailing dot. The root is "".
    public var description: String { labels.joined(separator: ".") }

    /// Lower case, as `MediaPath.normalizeHost` produces.
    public var normalized: String { description.lowercased() }

    var wireBytes: [UInt8] {
        var out: [UInt8] = []
        for label in labels {
            out.append(UInt8(label.utf8.count))
            out += label.utf8
        }
        out.append(0)
        return out
    }
}

public struct DNSHeader: Equatable, Sendable {
    public var id: UInt16
    public var flags: UInt16
    public var questionCount: UInt16
    public var answerCount: UInt16
    public var authorityCount: UInt16
    public var additionalCount: UInt16

    public var isResponse: Bool { flags & 0x8000 != 0 }
    public var opcode: UInt8 { UInt8((flags >> 11) & 0xF) }
    public var recursionDesired: Bool { flags & 0x0100 != 0 }
    public var checkingDisabled: Bool { flags & 0x0010 != 0 }
    public var truncated: Bool { flags & 0x0200 != 0 }
    public var responseCode: UInt8 { UInt8(flags & 0xF) }
}

public struct DNSQuestion: Hashable, Sendable {
    public var name: DNSName
    public var type: DNSRecordType
    public var recordClass: UInt16
}

public struct DNSResourceRecord: Hashable, Sendable {
    public var name: DNSName
    public var type: DNSRecordType
    /// For OPT this is the requestor's UDP payload size.
    public var recordClass: UInt16
    /// For OPT: extended RCODE, version and flags.
    public var ttl: UInt32
    public var data: [UInt8]
    /// Decoded against the original packet, including compression pointers.
    /// Raw RDATA cannot be decoded safely after it is detached from that packet.
    public var canonicalName: DNSName?
}

/// Any DNS message, parsed with the bounds described at the top of the file.
public struct DNSMessage: Sendable {
    public static let maxPacketSize = 65_535
    public static let maxRecordsPerSection = 64
    public static let maxCompressionJumps = 32

    public var header: DNSHeader
    public var questions: [DNSQuestion]
    public var answers: [DNSResourceRecord]
    public var authorities: [DNSResourceRecord]
    public var additionals: [DNSResourceRecord]

    public init(parsing packet: [UInt8]) throws(DNSWireError) {
        guard packet.count <= Self.maxPacketSize else { throw .tooLarge(packet.count) }
        var r = DNSReader(packet)
        header = try r.header()
        let counts = [header.questionCount, header.answerCount, header.authorityCount, header.additionalCount]
        guard counts.allSatisfy({ Int($0) <= Self.maxRecordsPerSection }) else { throw .tooManyRecords }
        var questions: [DNSQuestion] = []
        for _ in 0..<header.questionCount {
            questions.append(DNSQuestion(name: try r.name(), type: DNSRecordType(rawValue: try r.u16()), recordClass: try r.u16()))
        }
        self.questions = questions
        answers = try (0..<header.answerCount).map { _ throws(DNSWireError) in try r.record() }
        authorities = try (0..<header.authorityCount).map { _ throws(DNSWireError) in try r.record() }
        additionals = try (0..<header.additionalCount).map { _ throws(DNSWireError) in try r.record() }
        guard r.atEnd else { throw .trailingBytes }
    }

    /// The header alone, for answering FORMERR to a packet that fails to
    /// parse. Nil when there aren't 12 bytes.
    public static func header(of packet: [UInt8]) -> DNSHeader? {
        var r = DNSReader(packet)
        return try? r.header()
    }
}

/// The EDNS0 OPT pseudo-record of a query (RFC 6891 6.1.3).
public struct DNSEDNS: Equatable, Sendable {
    public var udpPayloadSize: UInt16
    public var version: UInt8
    public var dnssecOK: Bool
}

/// A standard query the tunnel will answer: QR 0, opcode QUERY, exactly one
/// question, no answer or authority records, and at most one additional
/// record, which must be a root OPT.
public struct DNSQuery: Sendable {
    public let id: UInt16
    public let recursionDesired: Bool
    public let checkingDisabled: Bool
    public let question: DNSQuestion
    public let edns: DNSEDNS?

    public init(parsing packet: [UInt8]) throws(DNSWireError) {
        let m = try DNSMessage(parsing: packet)
        guard !m.header.isResponse else { throw .notAQuery }
        guard m.header.opcode == 0 else { throw .unsupportedOpcode(m.header.opcode) }
        guard m.questions.count == 1 else { throw .questionCount(m.questions.count) }
        guard m.answers.isEmpty, m.authorities.isEmpty else { throw .unexpectedRecords }
        let opts = m.additionals.filter { $0.type == .opt }
        guard opts.count == m.additionals.count else { throw .unexpectedRecords }
        guard opts.count <= 1 else { throw .malformedOPT }
        if let opt = opts.first {
            guard opt.name.labels.isEmpty else { throw .malformedOPT }
            edns = DNSEDNS(udpPayloadSize: opt.recordClass, version: UInt8(truncatingIfNeeded: opt.ttl >> 16),
                           dnssecOK: opt.ttl & 0x8000 != 0)
        } else {
            edns = nil
        }
        id = m.header.id
        recursionDesired = m.header.recursionDesired
        checkingDisabled = m.header.checkingDisabled
        question = m.questions[0]
    }

    /// Build a query packet. For tests, and for an iOS layer that forwards
    /// over raw UDP.
    public static func build(id: UInt16, name: DNSName, type: DNSRecordType, recursionDesired: Bool = true,
                             edns: DNSEDNS? = nil) -> [UInt8] {
        var w = DNSWriter()
        w.u16(id)
        w.u16(recursionDesired ? 0x0100 : 0)
        w.u16(1); w.u16(0); w.u16(0); w.u16(edns == nil ? 0 : 1)
        w.bytes(name.wireBytes)
        w.u16(type.rawValue); w.u16(DNSClass.internet)
        if let edns { w.opt(edns) }
        return w.out
    }
}

/// Bounds-checked cursor over a packet.
struct DNSReader {
    let packet: [UInt8]
    private(set) var offset = 0

    init(_ packet: [UInt8]) { self.packet = packet }

    var atEnd: Bool { offset == packet.count }

    mutating func u8() throws(DNSWireError) -> UInt8 {
        guard offset < packet.count else { throw .truncated }
        defer { offset += 1 }
        return packet[offset]
    }

    mutating func u16() throws(DNSWireError) -> UInt16 {
        UInt16(try u8()) << 8 | UInt16(try u8())
    }

    mutating func u32() throws(DNSWireError) -> UInt32 {
        UInt32(try u16()) << 16 | UInt32(try u16())
    }

    mutating func bytes(_ n: Int) throws(DNSWireError) -> [UInt8] {
        guard n >= 0, packet.count - offset >= n else { throw .truncated }
        defer { offset += n }
        return Array(packet[offset..<offset + n])
    }

    mutating func header() throws(DNSWireError) -> DNSHeader {
        DNSHeader(id: try u16(), flags: try u16(), questionCount: try u16(), answerCount: try u16(),
                  authorityCount: try u16(), additionalCount: try u16())
    }

    /// A possibly compressed name. Every pointer must target an offset
    /// strictly before the start of the label run that holds it, so the
    /// walk always moves backwards and must end; the jump cap is a second
    /// guard. The cursor ends just after the name's first terminator or
    /// pointer.
    mutating func name() throws(DNSWireError) -> DNSName {
        var labels: [String] = []
        var wireLength = 1 // the root
        var position = offset
        var runStart = offset
        var resumeAt: Int?
        var jumps = 0
        while true {
            guard position < packet.count else { throw .truncated }
            let length = packet[position]
            switch length & 0xC0 {
            case 0x00:
                if length == 0 {
                    offset = resumeAt ?? position + 1
                    return DNSName(labels: labels)
                }
                let start = position + 1
                guard packet.count - start >= Int(length) else { throw .truncated }
                wireLength += 1 + Int(length)
                guard wireLength <= 255 else { throw .nameTooLong }
                let label = packet[start..<start + Int(length)]
                guard label.allSatisfy(DNSName.isAllowed) else { throw .invalidLabelCharacter }
                labels.append(String(decoding: label, as: UTF8.self))
                position = start + Int(length)
            case 0xC0:
                guard position + 1 < packet.count else { throw .truncated }
                let target = Int(length & 0x3F) << 8 | Int(packet[position + 1])
                guard target >= 12, target < packet.count else { throw .pointerOutOfRange }
                guard target < runStart, jumps < DNSMessage.maxCompressionJumps else { throw .compressionLoop }
                jumps += 1
                if resumeAt == nil { resumeAt = position + 2 }
                position = target
                runStart = target
            default:
                throw .labelTooLong(Int(length))
            }
        }
    }

    mutating func record() throws(DNSWireError) -> DNSResourceRecord {
        let name = try name()
        let type = DNSRecordType(rawValue: try u16())
        let recordClass = try u16()
        let ttl = try u32()
        let length = Int(try u16())
        var targetReader = self
        let data = try bytes(length)
        let canonicalName: DNSName?
        if type == .cname {
            canonicalName = try targetReader.name()
            guard targetReader.offset == offset else { throw .malformedCNAME }
        } else {
            canonicalName = nil
        }
        return DNSResourceRecord(name: name, type: type, recordClass: recordClass, ttl: ttl,
                                 data: data, canonicalName: canonicalName)
    }
}

struct DNSWriter {
    var out: [UInt8] = []

    mutating func u8(_ v: UInt8) { out.append(v) }
    mutating func u16(_ v: UInt16) { out += [UInt8(v >> 8), UInt8(truncatingIfNeeded: v)] }
    mutating func u32(_ v: UInt32) { u16(UInt16(v >> 16)); u16(UInt16(truncatingIfNeeded: v)) }
    mutating func bytes(_ b: [UInt8]) { out += b }

    /// OPT at the root with no options. `extendedRCode` is the upper 8 bits
    /// of a 12-bit RCODE (RFC 6891 6.1.3).
    mutating func opt(_ edns: DNSEDNS, extendedRCode: UInt8 = 0) {
        u8(0)
        u16(DNSRecordType.opt.rawValue)
        u16(edns.udpPayloadSize)
        u32(UInt32(extendedRCode) << 24 | UInt32(edns.version) << 16 | (edns.dnssecOK ? 0x8000 : 0))
        u16(0)
    }
}
