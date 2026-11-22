import Foundation

/// Shared by the app, dataset exporter and URL-filter extension. Never resolves DNS.
public enum PIRServiceEndpoint {
    public static var allowsDevelopmentHTTP: Bool {
        #if DEBUG || STILL_LOCAL_PIR_DEVELOPMENT
        return true
        #else
        return false
        #endif
    }

    public static func isAllowed(_ url: URL, allowDevelopmentHTTP: Bool = false) -> Bool {
        guard let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return false }
        if url.scheme == "https" { return true }
        return allowDevelopmentHTTP && url.scheme == "http" && isDevelopmentHost(host)
    }

    /// Hosts under the reserved `.invalid` TLD never resolve. Checked-in manifests use them
    /// until a production domain is chosen; activation must refuse them explicitly.
    public static func isPlaceholder(_ url: URL) -> Bool {
        guard var host = url.host?.lowercased() else { return true }
        while host.hasSuffix(".") { host.removeLast() }
        return host == "invalid" || host.hasSuffix(".invalid")
    }

    public static func isDevelopmentHost(_ host: String) -> Bool {
        let host = host.lowercased()
        if ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) { return true }
        if host.hasSuffix(".local"), host.count > 6 { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let bytes = parts.compactMap { part -> UInt8? in
            guard !part.isEmpty, part.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  part.count == 1 || part.first != "0" else { return nil }
            return UInt8(part)
        }
        guard bytes.count == 4 else { return false }
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1]))
            || (bytes[0] == 192 && bytes[1] == 168)
            || (bytes[0] == 100 && (64...127).contains(bytes[1]))
    }
}
