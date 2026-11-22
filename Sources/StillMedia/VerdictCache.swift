import Foundation

/// Seconds on a monotonic clock. Injectable so tests can move time.
public struct MediaClock: Sendable {
    public let now: @Sendable () -> Double

    public init(_ now: @escaping @Sendable () -> Double) {
        self.now = now
    }

    /// Time since boot. Monotonic; unaffected by wall-clock changes.
    public static let system = MediaClock { ProcessInfo.processInfo.systemUptime }
}

/// A stored verdict (`verdicts.Cached`). Score and explicit only: never
/// media bytes or URLs. Both nil means "could not decode".
public struct CachedVerdict: Equatable, Sendable {
    public let score: Double?
    public let explicit: Bool?
    public let timestamp: Double

    public var isUndecodable: Bool { score == nil && explicit == nil }
}

/// `cache_key`: hash the full classifier input.
///
/// Still images are content-only, so the same bytes share a result across
/// URLs (size variants, re-posts). Video ranges stay URL-scoped because
/// their position and decoding context can change the result even when a
/// fragment's bytes match. `context` carries the content type, classifier
/// identity and range hints.
public enum MediaCacheKey {
    public static func make(
        url: String, body: Data, contentOnly: Bool, context: String = "",
        digest: DigestFunction = Digest.portableSHA256
    ) -> Digest256 {
        let scope = contentOnly ? Data("image\0".utf8) : Data(("range\0" + url + "\0").utf8)
        return digest([scope, Data((context + "\0").utf8), body])
    }

    /// Sticky media flag id. Prefixed so it can never equal a `make` key.
    public static func flag(_ mediaKey: String, digest: DigestFunction = Digest.portableSHA256) -> Digest256 {
        digest([Data(("flag\0" + mediaKey).utf8)])
    }
}

/// In-memory verdict cache (`verdicts.VerdictCache` without the disk tier).
///
/// Bounded by entry count, oldest write evicted first, with a TTL. Each
/// device applies its own threshold at decision time, so one entry serves
/// any threshold. Classifier outages are never stored (the engine's job).
///
/// Memory: a key is 32 bytes and a value about 32, so with dictionary and
/// list overhead an entry costs roughly 150 bytes; the default 20 000
/// entries stay near 3 MiB.
public struct VerdictCache: Sendable {
    public static let defaultTTL: Double = 86_400
    public static let defaultMaxEntries = 20_000

    public let ttl: Double
    private let clock: MediaClock
    private let digest: DigestFunction
    private var entries: BoundedStore<Digest256, CachedVerdict>

    public init(
        ttl: Double = VerdictCache.defaultTTL,
        maxEntries: Int = VerdictCache.defaultMaxEntries,
        clock: MediaClock = .system,
        digest: @escaping DigestFunction = Digest.portableSHA256
    ) {
        self.ttl = ttl
        self.clock = clock
        self.digest = digest
        self.entries = BoundedStore(maxEntries: maxEntries)
    }

    public var count: Int { entries.count }

    public mutating func get(_ key: Digest256) -> CachedVerdict? {
        guard let hit = entries.peek(key) else { return nil }
        guard clock.now() - hit.timestamp < ttl else {
            entries.removeValue(forKey: key)
            return nil
        }
        return hit
    }

    @discardableResult
    public mutating func put(_ key: Digest256, score: Double?, explicit: Bool?) -> CachedVerdict {
        let entry = CachedVerdict(score: score, explicit: explicit, timestamp: clock.now())
        entries.set(key, entry)
        return entry
    }

    /// `raise_flag`: keep the strongest evidence seen for this media key. A
    /// scored flag is never replaced by an unscored one or a lower score.
    public mutating func raiseFlag(_ mediaKey: String, score: Double?, explicit: Bool?) {
        let id = MediaCacheKey.flag(mediaKey, digest: digest)
        if let old = get(id) {
            if score == nil, old.score != nil { return }
            if let score, let oldScore = old.score, oldScore >= score { return }
        }
        put(id, score: score, explicit: explicit)
    }

    public mutating func flag(_ mediaKey: String) -> CachedVerdict? {
        get(MediaCacheKey.flag(mediaKey, digest: digest))
    }
}
