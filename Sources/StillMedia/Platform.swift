/// One entry in a platform's host table.
///
/// - `exact("pbs.twimg.com")` matches that name only.
/// - `zone("fbcdn.net")` matches the zone and any name under it, like
///   Python's `Platform.zones` (written `*.fbcdn.net` in tables).
/// - `labelPrefix("scontent", zone: "fbcdn.net")` matches names under the
///   zone whose first label starts with the prefix (written
///   `scontent*.fbcdn.net`). Narrower than a zone; not used by default.
public enum HostPattern: Hashable, Sendable, CustomStringConvertible {
    case exact(String)
    case zone(String)
    case labelPrefix(String, zone: String)

    /// Parse table syntax: `host`, `*.zone`, or `prefix*.zone`.
    public init(_ text: String) {
        let t = MediaPath.normalizeHost(text)
        if t.hasPrefix("*.") {
            self = .zone(String(t.dropFirst(2)))
        } else if let star = t.firstIndex(of: "*"), t[t.index(after: star)...].hasPrefix(".") {
            self = .labelPrefix(String(t[..<star]), zone: String(t[t.index(star, offsetBy: 2)...]))
        } else {
            self = .exact(t)
        }
    }

    public func matches(_ host: String) -> Bool {
        let h = MediaPath.normalizeHost(host)
        switch self {
        case .exact(let name):
            return h == name
        case .zone(let zone):
            return h == zone || h.hasSuffix("." + zone)
        case .labelPrefix(let prefix, let zone):
            guard h.hasSuffix("." + zone) else { return false }
            let firstLabel = h.split(separator: ".", maxSplits: 1).first ?? ""
            return firstLabel.hasPrefix(prefix)
        }
    }

    public var description: String {
        switch self {
        case .exact(let name): return name
        case .zone(let zone): return "*." + zone
        case .labelPrefix(let prefix, let zone): return "\(prefix)*.\(zone)"
        }
    }
}

/// A named platform and the hosts it covers (`policy.Platform`).
public struct MediaPlatform: Hashable, Sendable {
    public let name: String
    public let hosts: [HostPattern]

    public init(name: String, hosts: [HostPattern]) {
        self.name = name
        self.hosts = hosts
    }

    public func matches(_ host: String) -> Bool {
        hosts.contains { $0.matches(host) }
    }

    /// X: exact hosts only. abs.twimg.com and friends (app JS/CSS) are never
    /// intercepted. This is the only platform the live system has verified.
    public static let x = MediaPlatform(name: "x", hosts: [.exact(XHost.images), .exact(XHost.video)])

    /// Instagram, as `_DEFAULT_PLATFORMS` in policy.py: whole zones.
    ///
    /// Media is served from shard hosts such as
    /// `scontent-<pop>.cdninstagram.com`, `scontent.<pop>.fbcdn.net` and
    /// `instagram.<pop>.fbcdn.net`; all fall under these zones. `scontent*`
    /// shards can be targeted alone with `instagramShardHosts`.
    ///
    /// TODO: Instagram is unverified. The live checkpoint has only been
    /// validated against X; Instagram has no path rules (no static-asset
    /// list, no thumbnail/video linkage beyond `.mp4` ranges) and falls back
    /// to content-type classification, exactly as the Python does.
    public static let instagram = MediaPlatform(name: "instagram", hosts: [
        HostPattern("*.cdninstagram.com"),
        HostPattern("*.fbcdn.net"),
    ])

    /// Narrower Instagram table: only `scontent*` shard hosts. Documented for
    /// a future tunnel that wants to leave other Meta CDN hosts alone.
    /// Unverified, like the rest of Instagram.
    public static let instagramShardHosts: [HostPattern] = [
        HostPattern("scontent*.cdninstagram.com"),
        HostPattern("scontent*.fbcdn.net"),
    ]
}

/// Ordered platform table (`Policy.platforms` / `platform_for_host`). The
/// first match wins, as in the Python's dict order.
public struct PlatformTable: Sendable {
    public let platforms: [MediaPlatform]

    public init(_ platforms: [MediaPlatform]) {
        self.platforms = platforms
    }

    public static let `default` = PlatformTable([.x, .instagram])

    public func platform(for host: String) -> String? {
        platforms.first { $0.matches(host) }?.name
    }
}

/// The DNS zones that hold every host in `PlatformTable.default`.
///
/// This is the single host table for everything zone-shaped: the tunnel's
/// `NEDNSSettings.matchDomains` and the Still CA's permitted name constraints
/// (`StillCertificates`). Each zone covers itself and every name under it, as
/// a `dNSName` name constraint does (RFC 5280 4.2.1.10). A test checks that
/// every platform host pattern falls inside one of these zones.
public enum InterceptionZones {
    public static let all: [String] = ["twimg.com", "cdninstagram.com", "fbcdn.net"]

    /// The zone that contains `host`, or nil when it's outside all of them.
    public static func zone(containing host: String) -> String? {
        let h = MediaPath.normalizeHost(host)
        return all.first { h == $0 || h.hasSuffix("." + $0) }
    }
}
