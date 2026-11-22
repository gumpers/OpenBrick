import Foundation
import Network

/// Reads only routing metadata before releasing outbound bytes. Never decrypts TLS.
public enum PreludeResult: Equatable, Sendable {
    case hostname(String, source: String)
    case needMore
    case unavailable(String)
}
public enum NetworkPrelude {
    public static func isIPAddress(_ host: String) -> Bool {
        let value = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        return IPv4Address(value) != nil || IPv6Address(value) != nil
    }
    public static let maximumBytes = 65_536
    public static func inspect(_ data: Data) -> PreludeResult {
        guard data.count <= maximumBytes else { return .unavailable("Metadata exceeds inspection limit") }
        guard !data.isEmpty else { return .needMore }
        let b = Array(data)
        if b[0] == 22 { return tls(b) }
        if b[0] >= 65 && b[0] <= 90 { return http(data) }
        return .unavailable("No supported hostname metadata")
    }
    private static func http(_ data: Data) -> PreludeResult {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return .needMore }
        guard let header = String(data: data[..<end.upperBound], encoding: .utf8) else { return .unavailable("Invalid HTTP header") }
        let lines = header.components(separatedBy: "\r\n")
        guard let first = lines.first, ["GET", "HEAD", "POST", "PUT", "DELETE", "OPTIONS", "PATCH", "CONNECT"].contains(first.components(separatedBy: " ").first ?? "") else { return .unavailable("Unsupported protocol") }
        let hosts = lines.filter { $0.lowercased().hasPrefix("host:") }
        guard hosts.count == 1, let host = try? Domain.normalize(String(hosts[0].dropFirst(5)).trimmingCharacters(in: .whitespaces)) else { return .unavailable("HTTP hostname unavailable") }
        return .hostname(host, source: "HTTP Host")
    }
    private static func tls(_ bytes: [UInt8]) -> PreludeResult {
        var handshake: [UInt8] = [], offset = 0
        while offset < bytes.count {
            guard bytes.count - offset >= 5 else { return .needMore }
            guard bytes[offset] == 22, bytes[offset + 1] == 3 else { return .unavailable("Unsupported TLS record") }
            let length = Int(bytes[offset + 3]) * 256 + Int(bytes[offset + 4])
            guard length > 0, length <= 18_432 else { return .unavailable("Invalid TLS record length") }
            guard bytes.count - offset >= length + 5 else { return .needMore }
            handshake.append(contentsOf: bytes[(offset + 5)..<(offset + 5 + length)])
            offset += length + 5
            if handshake.count >= 4 {
                guard handshake[0] == 1 else { return .unavailable("Not a ClientHello") }
                let needed = Int(handshake[1]) * 65_536 + Int(handshake[2]) * 256 + Int(handshake[3]) + 4
                guard needed <= maximumBytes else { return .unavailable("ClientHello exceeds limit") }
                if handshake.count >= needed { return hello(Array(handshake[4..<needed])) }
            }
        }
        return .needMore
    }
    private static func hello(_ b: [UInt8]) -> PreludeResult {
        func u16(_ i: Int) -> Int { Int(b[i]) * 256 + Int(b[i + 1]) }
        guard b.count >= 35 else { return .unavailable("Malformed ClientHello") }
        var p = 34
        let sessionLength = Int(b[p]); p += 1
        guard p + sessionLength + 2 <= b.count else { return .unavailable("Malformed session field") }; p += sessionLength
        let cipherLength = u16(p); p += 2
        guard cipherLength >= 2, cipherLength % 2 == 0, p + cipherLength + 1 <= b.count else { return .unavailable("Malformed cipher field") }; p += cipherLength
        let compressionLength = Int(b[p]); p += 1
        guard p + compressionLength + 2 <= b.count else { return .unavailable("TLS extensions unavailable") }; p += compressionLength
        let extensionsLength = u16(p); p += 2
        guard p + extensionsLength == b.count else { return .unavailable("Malformed extension boundary") }
        var host: String?, encryptedHello = false
        while p < b.count {
            guard p + 4 <= b.count else { return .unavailable("Malformed extension") }
            let type = u16(p), length = u16(p + 2); p += 4
            guard p + length <= b.count else { return .unavailable("Malformed extension length") }
            if type == 0xfe0d { encryptedHello = true }
            if type == 0 {
                guard length >= 5, u16(p) == length - 2, b[p + 2] == 0 else { return .unavailable("Malformed server name") }
                let size = u16(p + 3)
                guard size == length - 5, host == nil, let value = String(bytes: b[(p + 5)..<(p + 5 + size)], encoding: .ascii), let normalized = try? Domain.normalize(value) else { return .unavailable("Invalid server name") }
                host = normalized
            }
            p += length
        }
        if encryptedHello { return .unavailable("Encrypted ClientHello hides the requested hostname") }
        if let host { return .hostname(host, source: "TLS SNI") }
        return .unavailable("TLS hostname unavailable")
    }
}
