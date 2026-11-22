/// Corroboration for X video segments (`_video_confirmed`).
///
/// One positive segment is not enough to stop playback: a video segment is
/// blocked only when `confirmations` distinct positive segments (by content
/// hash) for the same video and classifier fall within `window` seconds.
/// Re-fetching the same segment counts once. After confirmation each later
/// segment is still judged on its own: a negative one plays, a positive one
/// is blocked only while it and the previous positive are inside the window.
///
/// Holds hashes and scores only, never media or URLs. Memory: at most
/// `maxScopes` videos × `confirmations` entries of ~64 bytes.
public struct VideoEvidence: Sendable {
    struct Entry: Sendable {
        let segment: Digest256
        let score: Double?
        let explicit: Bool?
        let seen: Double
    }

    public static let defaultConfirmations = 2
    public static let defaultWindow: Double = 30
    public static let defaultMaxScopes = 512

    public let confirmations: Int
    public let window: Double
    private let clock: MediaClock
    private var scopes: BoundedStore<Digest256, [Entry]>

    public init(
        confirmations: Int = VideoEvidence.defaultConfirmations,
        window: Double = VideoEvidence.defaultWindow,
        maxScopes: Int = VideoEvidence.defaultMaxScopes,
        clock: MediaClock = .system
    ) {
        self.confirmations = max(1, confirmations)
        self.window = window
        self.clock = clock
        self.scopes = BoundedStore(maxEntries: maxScopes)
    }

    public var scopeCount: Int { scopes.count }

    /// Record a positive segment verdict and report whether the video is now
    /// confirmed. `scope` identifies the video and classifier; `segment` is
    /// the hash of the bytes that were classified.
    public mutating func record(
        scope: Digest256, segment: Digest256, score: Double?, explicit: Bool?, policy: FilterPolicy
    ) -> Bool {
        let now = clock.now()
        var entries = scopes.peek(scope) ?? []
        entries.removeAll { now - $0.seen > window }
        entries.removeAll { $0.segment == segment }
        entries.append(Entry(segment: segment, score: score, explicit: explicit, seen: now))
        if entries.count > confirmations {
            entries.removeFirst(entries.count - confirmations)
        }
        scopes.set(scope, entries)
        let hits = entries.filter { policy.decide(score: $0.score, explicit: $0.explicit) }.count
        return hits >= confirmations
    }
}
