import Foundation
import StillMedia

/// Ordered host patterns use StillMedia's `host`, `*.zone`, and `prefix*.zone`
/// syntax. The zone list is an assertion about the app, never a way to alter it.
public struct MediaHostTable: Codable, Equatable, Sendable {
    public struct Platform: Codable, Equatable, Sendable {
        public let name: String
        public let hosts: [String]
        public init(name: String, hosts: [String]) { self.name = name; self.hosts = hosts }
    }

    public let formatVersion: Int
    public let zones: [String]
    public let platforms: [Platform]

    public init(formatVersion: Int = 1, zones: [String] = InterceptionZones.all, platforms: [Platform]) {
        self.formatVersion = formatVersion
        self.zones = zones
        self.platforms = platforms
    }

    public init(_ table: PlatformTable) {
        self.init(platforms: table.platforms.map { Platform(name: $0.name, hosts: $0.hosts.map(\.description)) })
    }

    /// All possible matches must lie within the compiled CA and DNS zones.
    public func platformTable() throws -> PlatformTable {
        guard formatVersion == 1, zones == InterceptionZones.all, !platforms.isEmpty,
              platforms.count <= 64 else { throw DataVerificationError.invalidHostTable }
        var platformNames = Set<String>()
        var result: [MediaPlatform] = []
        for platform in platforms {
            guard !platform.name.isEmpty, platform.name.utf8.count <= 64,
                  platform.name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
                  platformNames.insert(platform.name).inserted, !platform.hosts.isEmpty,
                  platform.hosts.count <= 1024 else { throw DataVerificationError.invalidHostTable }
            var patterns: [HostPattern] = []
            for text in platform.hosts {
                let pattern = HostPattern(text)
                // Reject alternate spellings, malformed wildcards and invalid DNS labels.
                guard pattern.description == text else { throw DataVerificationError.invalidHostTable }
                let zoneOrHost: String
                switch pattern {
                case .exact(let host): zoneOrHost = host
                case .zone(let zone): zoneOrHost = zone
                case .labelPrefix(let prefix, let zone):
                    guard !prefix.isEmpty, prefix.utf8.allSatisfy(Self.dnsCharacter) else {
                        throw DataVerificationError.invalidHostTable
                    }
                    zoneOrHost = zone
                }
                guard Self.validDNSName(zoneOrHost) else { throw DataVerificationError.invalidHostTable }
                guard InterceptionZones.zone(containing: zoneOrHost) != nil else { throw DataVerificationError.outOfZone }
                patterns.append(pattern)
            }
            result.append(MediaPlatform(name: platform.name, hosts: patterns))
        }
        return PlatformTable(result)
    }

    private static func dnsCharacter(_ byte: UInt8) -> Bool {
        (97...122).contains(byte) || (48...57).contains(byte) || byte == 45
    }

    private static func validDNSName(_ name: String) -> Bool {
        guard name.utf8.count <= 253 else { return false }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
            label.utf8.allSatisfy(dnsCharacter)
        }
    }
}
