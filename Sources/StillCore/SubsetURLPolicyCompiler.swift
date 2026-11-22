import Foundation

/// An offline prototype only. It does not install or refresh an Apple URL filter.
/// The caller must independently authenticate and synchronize the exact union with PIR.
public struct SubsetURLPolicyCompiler: Sendable {
    public let keywords: [String]
    public let bloom: BloomFilter
    public let attempts: Int

    public init(pack: ListPack, policy: Policy, union: Set<String>, at date: Date = Date(),
                falsePositiveTolerance: Double = 0.000001, firstSeed: UInt32 = 0,
                maxAttempts: Int = 16) throws {
        try self.init(pack: pack, policy: policy, union: union, at: date,
                      falsePositiveTolerance: falsePositiveTolerance, firstSeed: firstSeed,
                      maxAttempts: maxAttempts, collisionCheck: Self.contains)
    }

    // Injection exists solely to test the fail-closed retry boundary; production always uses contains.
    internal init(pack: ListPack, policy: Policy, union: Set<String>, at date: Date,
                  falsePositiveTolerance: Double, firstSeed: UInt32, maxAttempts: Int,
                  collisionCheck: (BloomFilter, String) -> Bool) throws {
        guard (1...64).contains(maxAttempts), (0.000000001..<1).contains(falsePositiveTolerance),
              union.count <= 1_000_000 else {
            throw ListError.invalid("Invalid Bloom parameters or retry limit")
        }
        guard policy.unknownMode == .balanced, !policy.schedule.enabled,
              policy.recoveryUntil == nil || policy.recoveryUntil! <= date else {
            throw ListError.invalid("Dynamic policy cannot be represented by this snapshot")
        }
        // Bound total work before allocating normalized copies or scanning rules.
        let maxInputEntries = 1_000_000, maxInputBytes = 64_000_000
        let maxExceptions = 1_024, maxAllowComparisons = 16_000_000
        var entryCount = 0, inputBytes = 0
        for hosts in pack.lists.values {
            guard hosts.count <= maxInputEntries - entryCount else { throw ListError.invalid("Category inputs exceed entry budget") }
            entryCount += hosts.count
            for host in hosts {
                guard host.utf8.count <= maxInputBytes - inputBytes else { throw ListError.invalid("Category inputs exceed byte budget") }
                inputBytes += host.utf8.count
            }
        }
        guard policy.exceptions.count <= maxExceptions else { throw ListError.invalid("Too many exceptions") }
        func key(_ host: String) throws -> String {
            guard try Domain.normalize(host) == host else { throw ListError.invalid("Host is not canonical") }
            return URLDataset.systemKey(host)
        }
        // Union is already in system-key form; do not silently normalize an advertised PIR set.
        for item in union where item != URLDataset.probeKeyword {
            guard try key(item) == item else { throw ListError.invalid("Union key is not canonical") }
        }
        guard union.contains(URLDataset.probeKeyword) else { throw ListError.invalid("Union lacks mandatory test key") }
        var selected = Set<String>()
        for category in Category.allCases {
            guard let hosts = pack.lists[category.rawValue] else { throw ListError.invalid("Category missing from pack") }
            let keys = try Set(hosts.map(key))
            guard keys.isSubset(of: union) else { throw ListError.invalid("Union does not contain the complete category pack") }
            if policy.blockedCategories.contains(category) { selected.formUnion(keys) }
        }
        let live = policy.exceptions.filter { $0.expiresAt == nil || $0.expiresAt! > date }
        guard live.allSatisfy({ $0.expiresAt == nil && $0.includesSubdomains }) else {
            throw ListError.invalid("Expiring or exact-host exceptions are not representable")
        }
        // Apple's default parser collapses www; preserving the user's exact host
        // semantics is impossible for either allow or block when it starts with www.
        guard live.allSatisfy({ !$0.host.hasPrefix("www.") }) else {
            throw ListError.invalid("A www-specific exception cannot be represented without widening")
        }
        let rules = try live.map { (try key($0.host), $0.action) }
        let allowCount = rules.filter { $0.1 == .allow }.count
        guard allowCount == 0 || selected.count <= maxAllowComparisons / allowCount else {
            throw ListError.invalid("Exception evaluation exceeds work budget")
        }
        for (host, action) in rules where action == .allow {
            guard !selected.contains(where: { host.hasSuffix("." + $0) }) else {
                throw ListError.invalid("Child allow conflicts with a blocked ancestor")
            }
            selected = selected.filter { $0 != host && !$0.hasSuffix("." + host) }
        }
        for (host, action) in rules where action == .block {
            guard union.contains(host) else { throw ListError.invalid("Block key is not in the shared union") }
            selected.insert(host)
        }
        // A block exception may have introduced a parent after the allow was processed.
        for (host, action) in rules where action == .allow {
            guard !selected.contains(where: { host.hasSuffix("." + $0) }) else {
                throw ListError.invalid("Child allow conflicts with a blocked ancestor")
            }
        }
        selected.insert(URLDataset.probeKeyword)
        guard selected.isSubset(of: union) else { throw ListError.invalid("Selected keys exceed union") }
        let sorted = selected.sorted(), excluded = union.subtracting(selected).sorted()
        for index in 0..<maxAttempts {
            let candidate = try BloomFilter(items: sorted, falsePositiveTolerance: falsePositiveTolerance,
                                            murmurSeed: firstSeed &+ UInt32(index))
            if !excluded.contains(where: { collisionCheck(candidate, $0) }) {
                self.keywords = sorted; self.bloom = candidate; self.attempts = index + 1
                return
            }
        }
        throw ListError.invalid("Could not eliminate excluded-key Bloom collisions within retry limit")
    }

    internal static func contains(_ filter: BloomFilter, _ keyword: String) -> Bool {
        let bytes = Data(keyword.utf8), fnv = bytes.fnvHash(), murmur = bytes.murmurHash3(seed: filter.murmurSeed)
        guard let bits = filter.data else { return true }
        return (0..<filter.hashCount).allSatisfy { count in
            let index = Int((fnv &+ count &* murmur) % filter.bitCount)
            return bits[index / 8] & (1 << (index % 8)) != 0
        }
    }
}
