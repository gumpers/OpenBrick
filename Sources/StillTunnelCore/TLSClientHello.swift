import Foundation

/// The small, bounded part of TLS that a destination filter may inspect without
/// terminating TLS. It only extracts the SNI from a complete ClientHello; it
/// never decrypts or rewrites application traffic.
public struct TLSClientHello: Equatable, Sendable {
    public let serverName: String
    public let legacyVersion: UInt16

    public init(serverName: String, legacyVersion: UInt16) {
        self.serverName = serverName
        self.legacyVersion = legacyVersion
    }
}

public enum TLSClientHelloParseError: Error, Equatable, Sendable {
    case incomplete
    case unsupportedRecord
    case unsupportedHandshake
    case invalidLength
    case invalidField
    case missingServerName
    case duplicateServerName
    case encryptedClientHello
    case duplicateExtension
}

public enum TLSClientHelloParser {
    public static let maximumRecordPayload = 16_384 + 2_048
    public static let maximumClientHello = maximumRecordPayload - 4

    /// Parses exactly one TLS record containing exactly one ClientHello.
    ///
    /// A caller that has only part of a record gets `.incomplete` and must
    /// buffer within its own bounded flow budget. Any bytes after the complete
    /// handshake are rejected so a later record cannot be mistaken for part of
    /// the name decision.
    public static func parse(_ bytes: [UInt8]) throws -> TLSClientHello {
        guard bytes.count >= 5 else { throw TLSClientHelloParseError.incomplete }
        guard bytes[0] == 22 else { throw TLSClientHelloParseError.unsupportedRecord }
        let recordVersion = u16(bytes, 1)
        guard (0x0301...0x0304).contains(recordVersion) else { throw TLSClientHelloParseError.unsupportedRecord }
        let recordLength = Int(u16(bytes, 3))
        guard recordLength <= maximumRecordPayload else { throw TLSClientHelloParseError.invalidLength }
        guard bytes.count >= 5 + recordLength else { throw TLSClientHelloParseError.incomplete }
        guard bytes.count == 5 + recordLength else { throw TLSClientHelloParseError.invalidLength }
        let record = Array(bytes[5..<bytes.count])
        guard record.count >= 4 else { throw TLSClientHelloParseError.incomplete }
        guard record[0] == 1 else { throw TLSClientHelloParseError.unsupportedHandshake }
        let helloLength = u24(record, 1)
        guard helloLength <= maximumClientHello else { throw TLSClientHelloParseError.invalidLength }
        guard helloLength == record.count - 4 else { throw TLSClientHelloParseError.invalidLength }

        var cursor = 4
        let legacyVersion = try readU16(record, &cursor)
        guard (0x0301...0x0303).contains(legacyVersion) else { throw TLSClientHelloParseError.invalidField }
        cursor = try advanced(cursor, by: 32, in: record)
        let sessionLength = try readU8(record, &cursor)
        guard sessionLength <= 32 else { throw TLSClientHelloParseError.invalidField }
        cursor = try advanced(cursor, by: Int(sessionLength), in: record)
        let cipherLength = Int(try readU16(record, &cursor))
        guard cipherLength >= 2, cipherLength.isMultiple(of: 2) else { throw TLSClientHelloParseError.invalidField }
        cursor = try advanced(cursor, by: cipherLength, in: record)
        let compressionLength = Int(try readU8(record, &cursor))
        guard compressionLength > 0 else { throw TLSClientHelloParseError.invalidField }
        cursor = try advanced(cursor, by: compressionLength, in: record)
        let extensionsLength = Int(try readU16(record, &cursor))
        guard extensionsLength == record.count - cursor else { throw TLSClientHelloParseError.invalidLength }
        let end = cursor + extensionsLength
        var serverName: String?
        var extensions = Set<UInt16>()
        while cursor < end {
            guard cursor + 4 <= end else { throw TLSClientHelloParseError.invalidLength }
            let type = u16(record, cursor)
            let length = Int(u16(record, cursor + 2))
            cursor += 4
            guard cursor + length <= end else { throw TLSClientHelloParseError.invalidLength }
            // An outer ECH name is not proof of the inner destination.
            guard type != 0xFE0D else { throw TLSClientHelloParseError.encryptedClientHello }
            guard extensions.insert(type).inserted else {
                throw type == 0 ? TLSClientHelloParseError.duplicateServerName : .duplicateExtension
            }
            if type == 0 {
                guard serverName == nil else { throw TLSClientHelloParseError.duplicateServerName }
                serverName = try parseServerName(Array(record[cursor..<(cursor + length)]))
            }
            cursor += length
        }
        guard cursor == end, let serverName else { throw TLSClientHelloParseError.missingServerName }
        return TLSClientHello(serverName: serverName, legacyVersion: legacyVersion)
    }

    private static func parseServerName(_ bytes: [UInt8]) throws -> String {
        guard bytes.count >= 2 else { throw TLSClientHelloParseError.invalidLength }
        let listLength = Int(u16(bytes, 0))
        guard listLength == bytes.count - 2, listLength >= 3 else { throw TLSClientHelloParseError.invalidLength }
        var cursor = 2
        var name: String?
        while cursor < bytes.count {
            guard cursor + 3 <= bytes.count else { throw TLSClientHelloParseError.invalidLength }
            let nameType = bytes[cursor]
            let length = Int(u16(bytes, cursor + 1))
            cursor += 3
            guard cursor + length <= bytes.count else { throw TLSClientHelloParseError.invalidLength }
            guard nameType == 0 else { throw TLSClientHelloParseError.invalidField }
            guard name == nil, length > 0, length <= 253 else { throw TLSClientHelloParseError.invalidField }
            let raw = Array(bytes[cursor..<(cursor + length)])
            guard let decoded = String(bytes: raw, encoding: .ascii), validHost(decoded) else { throw TLSClientHelloParseError.invalidField }
            name = decoded.lowercased()
            cursor += length
        }
        guard cursor == bytes.count, let name else { throw TLSClientHelloParseError.missingServerName }
        return name
    }

    /// RFC 6066 HostName contains DNS host text, never an IP literal, URL or port.
    static func validHost(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 253, IPv4Address(name) == nil, IPv6Address(name) == nil else { return false }
        return name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            guard !label.isEmpty, label.utf8.count <= 63, label.first != "-", label.last != "-" else { return false }
            return label.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }
    }

    private static func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }

    private static func u24(_ bytes: [UInt8], _ offset: Int) -> Int {
        Int(bytes[offset]) << 16 | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2])
    }

    private static func readU8(_ bytes: [UInt8], _ cursor: inout Int) throws -> UInt8 {
        guard cursor < bytes.count else { throw TLSClientHelloParseError.incomplete }
        defer { cursor += 1 }
        return bytes[cursor]
    }

    private static func readU16(_ bytes: [UInt8], _ cursor: inout Int) throws -> UInt16 {
        guard cursor + 2 <= bytes.count else { throw TLSClientHelloParseError.incomplete }
        defer { cursor += 2 }
        return u16(bytes, cursor)
    }

    private static func advanced(_ cursor: Int, by count: Int, in bytes: [UInt8]) throws -> Int {
        guard count >= 0, cursor + count <= bytes.count else { throw TLSClientHelloParseError.incomplete }
        return cursor + count
    }
}
