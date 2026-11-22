import Foundation

/// Minimal DER (X.690) encoder: just the types an X.509 certificate needs.
///
/// Every function returns one complete TLV. Tag numbers are below 31, so a
/// tag is always one byte.
public enum DER {
    public enum Tag {
        public static let boolean: UInt8 = 0x01
        public static let integer: UInt8 = 0x02
        public static let bitString: UInt8 = 0x03
        public static let octetString: UInt8 = 0x04
        public static let null: UInt8 = 0x05
        public static let objectIdentifier: UInt8 = 0x06
        public static let utf8String: UInt8 = 0x0C
        public static let printableString: UInt8 = 0x13
        public static let ia5String: UInt8 = 0x16
        public static let utcTime: UInt8 = 0x17
        public static let generalizedTime: UInt8 = 0x18
        public static let sequence: UInt8 = 0x30
        public static let set: UInt8 = 0x31

        /// `[n]` primitive context-specific (IMPLICIT over a primitive type).
        public static func context(_ n: UInt8) -> UInt8 { precondition(n < 31); return 0x80 | n }
        /// `[n]` constructed context-specific (EXPLICIT, or IMPLICIT over a
        /// constructed type).
        public static func constructedContext(_ n: UInt8) -> UInt8 { precondition(n < 31); return 0xA0 | n }
    }

    /// Definite length: short form below 128, long form otherwise.
    public static func length(_ n: Int) -> [UInt8] {
        precondition(n >= 0)
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 {
            bytes.insert(UInt8(v & 0xFF), at: 0)
            v >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    public static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + length(content.count) + content
    }

    public static func sequence(_ elements: [[UInt8]]) -> [UInt8] {
        tlv(Tag.sequence, elements.flatMap { $0 })
    }

    public static func sequence(_ elements: [UInt8]...) -> [UInt8] { sequence(elements) }

    /// SET OF with one member, as an RDN uses. (A SET OF with several members
    /// would need sorting; nothing here needs it.)
    public static func set(_ element: [UInt8]) -> [UInt8] { tlv(Tag.set, element) }

    public static func boolean(_ value: Bool) -> [UInt8] { tlv(Tag.boolean, [value ? 0xFF : 0x00]) }

    /// INTEGER from an unsigned big-endian magnitude. Leading zero bytes are
    /// dropped and one 0x00 is added when the top bit is set, so the value
    /// stays positive.
    public static func integer(unsigned magnitude: [UInt8]) -> [UInt8] {
        var bytes = Array(magnitude.drop { $0 == 0 })
        if bytes.isEmpty { bytes = [0] }
        if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        return tlv(Tag.integer, bytes)
    }

    public static func integer(_ value: Int) -> [UInt8] {
        precondition(value >= 0, "only non-negative integers are needed")
        var bytes: [UInt8] = []
        var v = value
        repeat {
            bytes.insert(UInt8(v & 0xFF), at: 0)
            v >>= 8
        } while v > 0
        return integer(unsigned: bytes)
    }

    /// OBJECT IDENTIFIER from dotted text such as "2.5.29.19".
    public static func oid(_ dotted: String) -> [UInt8] {
        let arcs = dotted.split(separator: ".").map { UInt64($0)! }
        precondition(arcs.count >= 2 && arcs[0] <= 2 && (arcs[0] == 2 || arcs[1] < 40), "invalid OID \(dotted)")
        var content = base128(arcs[0] * 40 + arcs[1])
        for arc in arcs.dropFirst(2) { content += base128(arc) }
        return tlv(Tag.objectIdentifier, content)
    }

    private static func base128(_ value: UInt64) -> [UInt8] {
        var out: [UInt8] = [UInt8(value & 0x7F)]
        var v = value >> 7
        while v > 0 {
            out.insert(UInt8(v & 0x7F) | 0x80, at: 0)
            v >>= 7
        }
        return out
    }

    public static func bitString(_ bytes: [UInt8], unusedBits: UInt8 = 0) -> [UInt8] {
        precondition(unusedBits < 8 && (unusedBits == 0 || !bytes.isEmpty))
        return tlv(Tag.bitString, [unusedBits] + bytes)
    }

    /// BIT STRING for a NamedBitList (keyUsage). Bit 0 is the most
    /// significant bit of the first byte. DER drops trailing zero bits.
    public static func namedBits(_ bits: [Int]) -> [UInt8] {
        guard let highest = bits.max() else { return bitString([]) }
        var bytes = [UInt8](repeating: 0, count: highest / 8 + 1)
        for bit in bits { bytes[bit / 8] |= 0x80 >> UInt8(bit % 8) }
        let unused = UInt8(7 - highest % 8)
        return bitString(bytes, unusedBits: unused)
    }

    public static func octetString(_ bytes: [UInt8]) -> [UInt8] { tlv(Tag.octetString, bytes) }
    public static func utf8String(_ s: String) -> [UInt8] { tlv(Tag.utf8String, Array(s.utf8)) }
    public static func ia5String(_ s: String) -> [UInt8] {
        precondition(s.utf8.allSatisfy { $0 < 0x80 }, "IA5String must be ASCII")
        return tlv(Tag.ia5String, Array(s.utf8))
    }

    /// `[n] EXPLICIT`: wraps a complete TLV.
    public static func explicit(_ n: UInt8, _ element: [UInt8]) -> [UInt8] {
        tlv(Tag.constructedContext(n), element)
    }

    /// RFC 5280 4.1.2.5 Time: UTCTime through 2049, GeneralizedTime from
    /// 2050. Always UTC, whole seconds, with a `Z`.
    public static func time(_ date: Date) -> [UInt8] {
        let c = utcCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = c.year!
        func two(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }
        let rest = two(c.month!) + two(c.day!) + two(c.hour!) + two(c.minute!) + two(c.second!) + "Z"
        if (1950..<2050).contains(year) {
            return tlv(Tag.utcTime, Array((two(year % 100) + rest).utf8))
        }
        precondition((0...9999).contains(year))
        let y = String(repeating: "0", count: 4 - String(year).count) + String(year)
        return tlv(Tag.generalizedTime, Array((y + rest).utf8))
    }

    static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()
}

/// Object identifiers used by the certificates.
public enum OID {
    public static let commonName = "2.5.4.3"
    public static let organizationName = "2.5.4.10"
    public static let ecPublicKey = "1.2.840.10045.2.1"
    public static let prime256v1 = "1.2.840.10045.3.1.7"
    public static let ecdsaWithSHA256 = "1.2.840.10045.4.3.2"
    public static let subjectKeyIdentifier = "2.5.29.14"
    public static let keyUsage = "2.5.29.15"
    public static let subjectAltName = "2.5.29.17"
    public static let basicConstraints = "2.5.29.19"
    public static let nameConstraints = "2.5.29.30"
    public static let authorityKeyIdentifier = "2.5.29.35"
    public static let extendedKeyUsage = "2.5.29.37"
    public static let serverAuth = "1.3.6.1.5.5.7.3.1"
}

public enum DERError: Error, Equatable {
    case truncated
    case indefiniteLength
    case nonMinimalLength
    case highTagNumber
    case trailingBytes
    case unexpected(String)
}

/// Strict reader for one DER element, used to check signer output and to
/// reopen a CA certificate minted earlier. Not a general X.509 parser.
public struct DERElement: Sendable, Equatable {
    public let tag: UInt8
    public let content: [UInt8]

    public var isConstructed: Bool { tag & 0x20 != 0 }

    /// Parse exactly one element; extra bytes are an error.
    public init(parsing bytes: [UInt8]) throws {
        var offset = 0
        self = try DERElement.read(bytes, &offset)
        guard offset == bytes.count else { throw DERError.trailingBytes }
    }

    init(tag: UInt8, content: [UInt8]) {
        self.tag = tag
        self.content = content
    }

    /// Child elements of a constructed element.
    public func children() throws -> [DERElement] {
        guard isConstructed else { throw DERError.unexpected("primitive element has no children") }
        var out: [DERElement] = []
        var offset = 0
        while offset < content.count { out.append(try DERElement.read(content, &offset)) }
        return out
    }

    /// The whole element re-encoded (identical to the input for valid DER).
    public var encoded: [UInt8] { DER.tlv(tag, content) }

    static func read(_ bytes: [UInt8], _ offset: inout Int) throws -> DERElement {
        guard offset + 2 <= bytes.count else { throw DERError.truncated }
        let tag = bytes[offset]
        guard tag & 0x1F != 0x1F else { throw DERError.highTagNumber }
        let first = bytes[offset + 1]
        offset += 2
        var length = 0
        if first < 0x80 {
            length = Int(first)
        } else {
            let count = Int(first & 0x7F)
            guard count > 0 else { throw DERError.indefiniteLength }
            guard count <= 4, offset + count <= bytes.count else { throw DERError.truncated }
            for i in 0..<count { length = length << 8 | Int(bytes[offset + i]) }
            guard bytes[offset] != 0, length >= 0x80 else { throw DERError.nonMinimalLength }
            offset += count
        }
        guard length <= bytes.count - offset else { throw DERError.truncated }
        let content = Array(bytes[offset..<(offset + length)])
        offset += length
        return DERElement(tag: tag, content: content)
    }

    /// Decode UTCTime or GeneralizedTime in the `...Z` form `DER.time` writes.
    public func time() throws -> Date {
        guard let text = String(bytes: content, encoding: .ascii), text.hasSuffix("Z") else {
            throw DERError.unexpected("time")
        }
        let digits = Array(text.dropLast())
        let yearDigits: Int
        switch tag {
        case DER.Tag.utcTime: yearDigits = 2
        case DER.Tag.generalizedTime: yearDigits = 4
        default: throw DERError.unexpected("time tag \(tag)")
        }
        guard digits.count == yearDigits + 10, digits.allSatisfy(\.isASCIIDigit) else { throw DERError.unexpected("time") }
        func number(_ from: Int, _ count: Int) -> Int { Int(String(digits[from..<(from + count)]))! }
        var year = number(0, yearDigits)
        if yearDigits == 2 { year += year >= 50 ? 1900 : 2000 }
        let c = DateComponents(year: year, month: number(yearDigits, 2), day: number(yearDigits + 2, 2),
                               hour: number(yearDigits + 4, 2), minute: number(yearDigits + 6, 2), second: number(yearDigits + 8, 2))
        guard let date = DER.utcCalendar.date(from: c) else { throw DERError.unexpected("time") }
        return date
    }
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
