import Foundation

public struct URLDataset: Sendable {
    public let keywords: [String]
    public let bloom: BloomFilter
    public let policyFingerprint: String
    public let sourceRevision: String
    public let compiledAt: Date
    /// Apple's mandatory test URL, written the way the system looks it up (see systemKey).
    public static let probeKeyword = "apple.com/url-filter-test"

    /// The system's default URL parsing strips a leading "www." before Bloom and PIR
    /// lookups (ParsingConfiguration.DomainOptions.stripWWW = true), so a key that
    /// keeps it can never match. Store every key in that form.
    public static func systemKey(_ keyword: String) -> String {
        keyword.hasPrefix("www.") ? String(keyword.dropFirst(4)) : keyword
    }

    /// Apple URL Filter is deny membership. Never silently widen an unrepresentable allow rule.
    public init(pack: ListPack, policy: Policy, at date: Date = Date()) throws {
        guard policy.unknownMode == .balanced else { throw ListError.invalid("Only Balanced unknown-site handling is representable by this fixed deny dataset. Use the Mac flow filter or Still browser navigation for other modes.") }
        guard !policy.schedule.enabled else { throw ListError.invalid("This dataset is a fixed policy snapshot. Precise iPhone schedules require tested server-side version switching and are not enabled by this compiler.") }
        guard policy.recoveryUntil == nil || policy.recoveryUntil! <= date else { throw ListError.invalid("Do not publish a dataset during a recovery pause. Disable the native filter explicitly to recover.") }
        var blocked = Set<String>()
        for category in policy.blockedCategories { blocked.formUnion(pack.lists[category.rawValue] ?? []) }
        guard policy.exceptions.allSatisfy({ (try? Domain.normalize($0.host)) == $0.host }) else { throw ListError.invalid("Invalid host in policy") }
        let live = policy.exceptions.filter { $0.expiresAt == nil || $0.expiresAt! > date }
        guard live.allSatisfy({ $0.expiresAt == nil }) else { throw ListError.invalid("Expiring exceptions require a refreshed matching server dataset. Use a permanent whole-domain exception for this native snapshot.") }
        for rule in live where rule.action == .allow {
            guard rule.includesSubdomains else { throw ListError.invalid("Native deny membership cannot represent an exact-host-only allow exception.") }
            guard !blocked.contains(where: { rule.host.hasSuffix("." + $0) }) else { throw ListError.invalid("Allow the blocked parent domain instead. A child-domain allow cannot override Apple's ancestor deny match.") }
            blocked = blocked.filter { !rule.matches($0, at: date) }
        }
        for rule in live where rule.action == .block {
            guard rule.includesSubdomains else { throw ListError.invalid("Native deny membership may match descendants; exact-host-only blocks are not representable.") }
            blocked.insert(rule.host)
        }
        blocked.insert(Self.probeKeyword)
        keywords = Set(blocked.map(Self.systemKey)).sorted()
        // Apple's documented 32-bit wrapping double hash and bit order, using its sample implementation.
        bloom = try BloomFilter(items: keywords, falsePositiveTolerance: 0.001, murmurSeed: 0x5354494c)
        policyFingerprint = try PolicyFingerprint.value(policy)
        sourceRevision = pack.revision; compiledAt = date
    }
    /// `issuerURL` is the Privacy Pass issuer. A local development PIR service issues its own
    /// tokens, so it defaults to `serverURL`; a hosted deployment uses a separate issuer host.
    /// `validity` is how long the manifest stays usable. Development datasets keep the 7-day default;
    /// the checked-in release manifest is rebuilt by `.github/workflows/url-dataset.yml` with a longer window.
    public func write(to directory: URL, serverURL: URL, issuerURL: URL? = nil, appBundleIdentifier: String = "dev.openbrick.still.phone-protection", validity: TimeInterval = URLDataset.defaultValidity) throws {
        guard Self.validBundleIdentifier(appBundleIdentifier) else { throw ListError.invalid("Use the exact registered app bundle identifier") }
        guard (86400...URLDataset.maximumValidity).contains(validity) else { throw ListError.invalid("Dataset validity must be between 1 and 120 days") }
        let issuerURL = issuerURL ?? serverURL
        guard PIRServiceEndpoint.isAllowed(serverURL, allowDevelopmentHTTP: true),
              PIRServiceEndpoint.isAllowed(issuerURL, allowDevelopmentHTTP: true) else { throw ListError.invalid("Use HTTPS or an approved local development HTTP host") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let bytes = bloom.data!
        try bytes.write(to: directory.appendingPathComponent("prefilter.bin"), options: .atomic)
        let plistEncoder = PropertyListEncoder(); plistEncoder.outputFormat = .xml
        try plistEncoder.encode(bloom).write(to: directory.appendingPathComponent("bloom_filter.plist"), options: .atomic)
        let formatter = ISO8601DateFormatter()
        let manifest: [String: Any] = ["schemaVersion": 1, "appBundleIdentifier": appBundleIdentifier, "pirUsecase": appBundleIdentifier + ".url.filtering", "format": "apple-neurlfilter-fnv1a32-murmur3-32-doublehash", "datasetRevision": sourceRevision, "policyFingerprint": policyFingerprint, "generatedAt": formatter.string(from: compiledAt), "expiresAt": formatter.string(from: compiledAt.addingTimeInterval(validity)), "binaryFilename": "prefilter.bin", "sha256": ListStore.digest(bytes), "bitCount": bloom.bitCount, "hashCount": bloom.hashCount, "murmurSeed": bloom.murmurSeed, "pirServerURL": serverURL.absoluteString, "pirPrivacyPassIssuerURL": issuerURL.absoluteString, "entryCount": keywords.count]
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys, .prettyPrinted]).write(to: directory.appendingPathComponent("url-prefilter.json"), options: .atomic)
        let rows = keywords.map { "rows { keyword: \"\($0)\" value: \"1\" }" }.joined(separator: "\n") + "\n"
        try Data(rows.utf8).write(to: directory.appendingPathComponent("input.txtpb"), options: .atomic)
        let config: [String: Any] = ["inputDatabase": "input.txtpb", "outputDatabase": "url-SHARD_ID.bin", "outputPirParameters": "url-SHARD_ID.params.txtpb", "rlweParameters": "n_4096_logq_27_28_28_logt_5", "sharding": ["shardCount": shardCount], "trialsPerShard": 2, "databaseType": "keyword"]
        try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .prettyPrinted]).write(to: directory.appendingPathComponent("url-config.json"), options: .atomic)
    }
    public static let defaultValidity: TimeInterval = 7 * 86400
    public static let maximumValidity: TimeInterval = 120 * 86400
    /// iOS 27.3 requires a power-of-two shard count (at most 65,536). Aim for about 50,000 rows per shard.
    public var shardCount: Int { Self.shardCount(forEntries: keywords.count) }
    public static func shardCount(forEntries count: Int) -> Int {
        var shards = 1
        while shards < 65_536 && count > shards * 50_000 { shards *= 2 }
        return shards
    }
    /// A real blocked domain from the loaded pack, for the on-device probe. Categories are visited
    /// in `Category.allCases` order and hosts sorted, so the choice is deterministic. Keys are
    /// normalised the same way the dataset stores them (no leading "www."), matching the system's
    /// own lookup form. Returns nil when there is no pack or no blocked entry.
    public static func probeHost(pack: ListPack?, policy: Policy) -> String? {
        guard let pack else { return nil }
        for category in Category.allCases where policy.blockedCategories.contains(category) {
            if let host = pack.lists[category.rawValue]?.map(systemKey).filter({ !$0.isEmpty }).sorted().first { return host }
        }
        return nil
    }
    public static func validBundleIdentifier(_ value: String) -> Bool {
        value.utf8.count <= 255 && value.range(of: "^[A-Za-z0-9][A-Za-z0-9-]*(\\.[A-Za-z0-9][A-Za-z0-9-]*)+$", options: .regularExpression) != nil
    }
    public func bloomContains(_ keyword: String) -> Bool {
        let bytes = Data(keyword.utf8), fnv = bytes.fnvHash(), murmur = bytes.murmurHash3(seed: bloom.murmurSeed), bits = bloom.data!
        return (0..<bloom.hashCount).allSatisfy { count in let index = Int((fnv &+ count &* murmur) % bloom.bitCount); return bits[index / 8] & (1 << (index % 8)) != 0 }
    }
}
