/// Address data for an answer record.
public enum DNSAnswerData: Hashable, Sendable {
    case a(IPv4Address)
    case aaaa(IPv6Address)

    var type: DNSRecordType {
        switch self {
        case .a: return .a
        case .aaaa: return .aaaa
        }
    }

    var bytes: [UInt8] {
        switch self {
        case .a(let v4): return v4.bytes
        case .aaaa(let v6): return v6.bytes
        }
    }
}

/// Builds the responses the tunnel resolver sends.
///
/// Every response echoes the ID, RD and CD bits and the question exactly as
/// received (case included). Answers name the question by a compression
/// pointer to offset 12. When the query carried OPT, the response carries
/// one too: version 0, DO copied (RFC 3225), payload size
/// `udpPayloadSize`. A query with an EDNS version above 0 gets BADVERS
/// (RFC 6891 6.1.3) and nothing else.
///
/// Negative answers (NODATA, NXDOMAIN) carry no SOA, so stubs don't cache
/// them for long (RFC 2308 5). Asking again is cheap here.
public enum DNSResponse {
    /// The DNS Flag Day 2020 value: fits an IPv6 minimum MTU unfragmented.
    public static let udpPayloadSize: UInt16 = 1232
    /// RFC 1035 limit for a client without EDNS.
    public static let classicUDPLimit = 512
    static let badVersion: UInt16 = 16

    /// NOERROR with the given addresses. Records that don't fit the
    /// client's UDP limit are left out rather than setting TC: a shorter
    /// address list is still a correct answer, and a TCP retry would cost
    /// more. Records of the wrong family for the question are dropped.
    public static func answer(_ query: DNSQuery, addresses: [DNSAnswerData], ttl: UInt32,
                              authoritative: Bool = true) -> [UInt8] {
        let matching = addresses.filter { $0.type == query.question.type }
        return build(query, rcode: .noError, answers: matching, ttl: ttl, authoritative: authoritative)
    }

    /// NOERROR with no answers ("NODATA"). Used for AAAA when the tunnel is
    /// IPv4-only, and for every other type at a synthetic host.
    public static func noData(_ query: DNSQuery) -> [UInt8] {
        build(query, rcode: .noError, answers: [], ttl: 0, authoritative: true)
    }

    public static func nameError(_ query: DNSQuery) -> [UInt8] {
        build(query, rcode: .nameError, answers: [], ttl: 0, authoritative: true)
    }

    public static func serverFailure(_ query: DNSQuery) -> [UInt8] {
        build(query, rcode: .serverFailure, answers: [], ttl: 0, authoritative: false)
    }

    public static func refused(_ query: DNSQuery) -> [UInt8] {
        build(query, rcode: .refused, answers: [], ttl: 0, authoritative: false)
    }

    /// FORMERR or NOTIMP for a packet that parsed only as far as its header:
    /// no question, no records.
    public static func headerOnly(replyingTo header: DNSHeader, rcode: DNSResponseCode) -> [UInt8] {
        var w = DNSWriter()
        w.u16(header.id)
        w.u16(0x8000 | UInt16(header.opcode) << 11 | (header.flags & 0x0110) | 0x0080 | UInt16(rcode.rawValue))
        w.u16(0); w.u16(0); w.u16(0); w.u16(0)
        return w.out
    }

    static func build(_ query: DNSQuery, rcode: DNSResponseCode, answers: [DNSAnswerData], ttl: UInt32,
                      authoritative: Bool) -> [UInt8] {
        let badVersion = (query.edns?.version ?? 0) > 0
        let code: UInt16 = badVersion ? Self.badVersion : UInt16(rcode.rawValue)
        var flags: UInt16 = 0x8000 | 0x0080 | (code & 0xF) // QR, RA
        if authoritative && !badVersion { flags |= 0x0400 }
        if query.recursionDesired { flags |= 0x0100 }
        if query.checkingDisabled { flags |= 0x0010 }

        let question = query.question.name.wireBytes + [UInt8(query.question.type.rawValue >> 8),
                                                        UInt8(truncatingIfNeeded: query.question.type.rawValue),
                                                        UInt8(query.question.recordClass >> 8),
                                                        UInt8(truncatingIfNeeded: query.question.recordClass)]
        let optSize = query.edns == nil ? 0 : 11
        let limit = query.edns.map { max(classicUDPLimit, Int(min($0.udpPayloadSize, udpPayloadSize))) } ?? classicUDPLimit
        var records: [[UInt8]] = []
        var size = 12 + question.count + optSize
        for answer in badVersion ? [] : answers {
            var w = DNSWriter()
            w.u16(0xC00C)
            w.u16(answer.type.rawValue)
            w.u16(DNSClass.internet)
            w.u32(ttl)
            let data = answer.bytes
            w.u16(UInt16(data.count))
            w.bytes(data)
            guard size + w.out.count <= limit else { break }
            size += w.out.count
            records.append(w.out)
        }

        var w = DNSWriter()
        w.u16(query.id)
        w.u16(flags)
        w.u16(1)
        w.u16(UInt16(records.count))
        w.u16(0)
        w.u16(query.edns == nil ? 0 : 1)
        w.bytes(question)
        for record in records { w.bytes(record) }
        if let edns = query.edns {
            w.opt(DNSEDNS(udpPayloadSize: udpPayloadSize, version: 0, dnssecOK: edns.dnssecOK),
                  extendedRCode: UInt8(code >> 4))
        }
        return w.out
    }
}
