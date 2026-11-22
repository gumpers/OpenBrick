/// IPv4 address as a big-endian 32-bit value. Foundation on Linux has no IP
/// address type, and Network.framework is Darwin-only, so the tunnel core
/// carries its own.
public struct IPv4Address: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let value: UInt32

    public init(_ value: UInt32) { self.value = value }

    public init(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) {
        value = UInt32(a) << 24 | UInt32(b) << 16 | UInt32(c) << 8 | UInt32(d)
    }

    /// Dotted quad only: four decimal parts, 0...255, no leading zeros.
    public init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var v: UInt32 = 0
        for part in parts {
            guard (1...3).contains(part.count), part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber),
                  part.count == 1 || part.first != "0", let n = UInt8(part) else { return nil }
            v = v << 8 | UInt32(n)
        }
        value = v
    }

    public init?(bytes: some Collection<UInt8>) {
        guard bytes.count == 4 else { return nil }
        value = bytes.reduce(0) { $0 << 8 | UInt32($1) }
    }

    public var bytes: [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
    public var description: String { bytes.map(String.init).joined(separator: ".") }
    public static func < (l: Self, r: Self) -> Bool { l.value < r.value }
}

/// IPv6 address as two big-endian 64-bit halves.
public struct IPv6Address: Hashable, Sendable, CustomStringConvertible {
    public let high: UInt64
    public let low: UInt64

    public init(high: UInt64, low: UInt64) {
        self.high = high
        self.low = low
    }

    public init?(bytes: some Collection<UInt8>) {
        guard bytes.count == 16 else { return nil }
        let b = Array(bytes)
        high = b[0..<8].reduce(0) { $0 << 8 | UInt64($1) }
        low = b[8..<16].reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// RFC 4291 2.2 text forms 1 and 2 (hex groups, one `::`). No embedded
    /// IPv4 and no zone index; the tunnel never needs them.
    public init?(_ text: String) {
        let halves = text.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }
        func groups(_ s: String) -> [UInt16]? {
            if s.isEmpty { return [] }
            var out: [UInt16] = []
            for g in s.split(separator: ":", omittingEmptySubsequences: false) {
                guard (1...4).contains(g.count), g.allSatisfy(\.isHexDigit), let n = UInt16(g, radix: 16) else { return nil }
                out.append(n)
            }
            return out
        }
        guard let head = groups(halves[0]) else { return nil }
        var all = head
        if halves.count == 2 {
            guard let tail = groups(halves[1]), head.count + tail.count <= 7 else { return nil }
            all += Array(repeating: 0, count: 8 - head.count - tail.count) + tail
        }
        guard all.count == 8 else { return nil }
        self.init(bytes: all.flatMap { [UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0)] })
    }

    public var bytes: [UInt8] {
        stride(from: 56, through: 0, by: -8).map { UInt8(truncatingIfNeeded: high >> UInt64($0)) }
            + stride(from: 56, through: 0, by: -8).map { UInt8(truncatingIfNeeded: low >> UInt64($0)) }
    }

    /// RFC 5952: lower case, no leading zeros, the longest run of two or
    /// more zero groups (the first, on a tie) written `::`.
    public var description: String {
        let b = bytes
        let groups = (0..<8).map { UInt16(b[2 * $0]) << 8 | UInt16(b[2 * $0 + 1]) }
        var best = (start: -1, length: 0)
        var i = 0
        while i < 8 {
            guard groups[i] == 0 else { i += 1; continue }
            var j = i
            while j < 8 && groups[j] == 0 { j += 1 }
            if j - i > best.length { best = (i, j - i) }
            i = j
        }
        let hex = groups.map { String($0, radix: 16) }
        guard best.length >= 2 else { return hex.joined(separator: ":") }
        return hex[..<best.start].joined(separator: ":") + "::" + hex[(best.start + best.length)...].joined(separator: ":")
    }
}

/// An IPv4 prefix such as `198.18.0.0/16`.
public struct IPv4Network: Hashable, Sendable, CustomStringConvertible {
    public let address: IPv4Address
    public let prefixLength: Int

    /// The address must have no host bits set.
    public init?(_ address: IPv4Address, prefixLength: Int) {
        guard (0...32).contains(prefixLength) else { return nil }
        let net = IPv4Network.mask(prefixLength)
        guard address.value & ~net == 0 else { return nil }
        self.address = address
        self.prefixLength = prefixLength
    }

    static func mask(_ prefixLength: Int) -> UInt32 {
        prefixLength == 0 ? 0 : ~UInt32(0) << UInt32(32 - prefixLength)
    }

    /// Dotted subnet mask, as `NEIPv4Route(destinationAddress:subnetMask:)` wants.
    public var subnetMask: IPv4Address { IPv4Address(Self.mask(prefixLength)) }

    public func contains(_ a: IPv4Address) -> Bool { a.value & Self.mask(prefixLength) == address.value }

    /// True when every address in `other` is also in this network.
    public func covers(_ other: IPv4Network) -> Bool { other.prefixLength >= prefixLength && contains(other.address) }

    public var description: String { "\(address)/\(prefixLength)" }
}

/// An IPv6 prefix such as `fd94:93ee:d913::/64`.
public struct IPv6Network: Hashable, Sendable, CustomStringConvertible {
    public let address: IPv6Address
    public let prefixLength: Int

    public init?(_ address: IPv6Address, prefixLength: Int) {
        guard (0...128).contains(prefixLength) else { return nil }
        let (mh, ml) = IPv6Network.mask(prefixLength)
        guard address.high & ~mh == 0, address.low & ~ml == 0 else { return nil }
        self.address = address
        self.prefixLength = prefixLength
    }

    static func mask(_ p: Int) -> (UInt64, UInt64) {
        func m(_ bits: Int) -> UInt64 { bits <= 0 ? 0 : bits >= 64 ? ~0 : ~UInt64(0) << UInt64(64 - bits) }
        return (m(p), m(p - 64))
    }

    public func contains(_ a: IPv6Address) -> Bool {
        let (mh, ml) = Self.mask(prefixLength)
        return a.high & mh == address.high && a.low & ml == address.low
    }

    public func covers(_ other: IPv6Network) -> Bool { other.prefixLength >= prefixLength && contains(other.address) }

    public var description: String { "\(address)/\(prefixLength)" }
}

/// Either family. Used for flow keys and packet addresses.
public enum IPAddress: Hashable, Sendable, CustomStringConvertible {
    case v4(IPv4Address)
    case v6(IPv6Address)

    public var description: String {
        switch self {
        case .v4(let a): return a.description
        case .v6(let a): return a.description
        }
    }
}
