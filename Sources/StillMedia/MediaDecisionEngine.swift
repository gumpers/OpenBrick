import Foundation

/// The response that replaces blocked media (`_block`).
public enum BlockResponse: Equatable, Sendable {
    /// 200 with the neutral PNG tile, so the app keeps its layout.
    case imagePlaceholder
    /// 403 with an empty body: no frames of a blocked video are delivered.
    case forbidden

    /// `_block(content_type)`: images get the placeholder, everything else
    /// (video files, segments, byte ranges) a 403.
    public static func forContentType(_ contentType: String) -> BlockResponse {
        contentType.lowercased().hasPrefix("image/") ? .imagePlaceholder : .forbidden
    }

    public var statusCode: Int {
        switch self {
        case .imagePlaceholder: return 200
        case .forbidden: return 403
        }
    }

    public var headers: [String: String] {
        switch self {
        case .imagePlaceholder:
            return ["Content-Type": "image/png", "Cache-Control": "no-store", "X-Still-Media": "blocked"]
        case .forbidden:
            return ["Cache-Control": "no-store", "X-Still-Media": "blocked"]
        }
    }

    public var body: Data {
        switch self {
        case .imagePlaceholder: return Data(BlockedPlaceholder.png)
        case .forbidden: return Data()
        }
    }
}

/// Request-phase answer, before anything is fetched.
public enum RequestDecision: Equatable, Sendable {
    /// Answer locally with this response; never fetch the media.
    case preblock(BlockResponse)
    /// Fetch and stream straight through; no classification, no buffering.
    case streamWithoutClassifying(StreamReason)
    /// Fetch, then ask `shouldBufferResponse` once headers arrive.
    case inspect
    /// Host belongs to no platform. The server answers 421 Misdirected.
    case misdirected
}

public enum StreamReason: Equatable, Sendable {
    case filterDisabled
    case platformNotFiltered
    /// X avatars, banners, emoji and hashflags.
    case xStaticAsset
}

/// A fetched response, as the engine sees it.
public struct MediaResponse: Sendable {
    public let host: String
    /// Request path including any query string.
    public let path: String
    public let statusCode: Int
    public let contentType: String
    public let contentRange: String
    public let body: Data

    public init(host: String, path: String, statusCode: Int = 200, contentType: String,
                contentRange: String = "", body: Data) {
        self.host = host
        self.path = path
        self.statusCode = statusCode
        self.contentType = contentType
        self.contentRange = contentRange
        self.body = body
    }

    public var url: String { "https://\(MediaPath.normalizeHost(host))\(path)" }
}

/// Response-phase answer.
public enum ResponseDecision: Equatable, Sendable {
    /// Deliver unchanged; nothing was decided about content.
    case pass(PassReason)
    /// Classified and allowed. The server marks these `X-Still-Media: allow`.
    case allow(AllowReason)
    /// Replace the response with this one.
    case block(BlockResponse, BlockReason)
}

public enum PassReason: Equatable, Sendable {
    case filterDisabled
    case platformNotFiltered
    /// Not 200/206.
    case statusNotMedia
    /// Playlists, JSON, text, and X non-post assets.
    case notCandidate
    case audio
    case emptyBody
    /// fMP4 init segment: kept to decode later fragments, holds no frames.
    case initSegment
    /// Classifier could not decode it and policy says pass (or it is audio).
    case undecodable
    /// No classifier answered and the policy fails open.
    case failedOpen
}

public enum AllowReason: Equatable, Sendable {
    case belowThreshold
    /// Positive X video segment without a second distinct positive yet.
    case awaitingVideoConfirmation
}

public enum BlockReason: Equatable, Sendable {
    case explicit
    case undecodable
    /// No classifier answered and the policy fails closed.
    case failedClosed
    /// Blocked unfetched from earlier evidence (thumbnail or flag).
    case flagged
}

/// Every memory bound in one place. Defaults target a 50 MiB network
/// extension; see Sources/StillMedia/README.md for the budget.
public struct MediaLimits: Sendable {
    public var verdictTTL: Double = VerdictCache.defaultTTL
    public var verdictMaxEntries = VerdictCache.defaultMaxEntries
    public var initMaxBytes = InitSegmentStore.defaultMaxInitBytes
    public var initMaxEntries = InitSegmentStore.defaultMaxEntries
    public var initMaxTotalBytes = InitSegmentStore.defaultMaxTotalBytes
    public var headerMaxEntries = HeaderStore.defaultMaxEntries
    public var headerMaxTotalBytes = HeaderStore.defaultMaxTotalBytes
    public var thumbnailEvidenceMaxEntries = 512
    public var videoEvidenceMaxScopes = VideoEvidence.defaultMaxScopes
    public var videoConfirmations = VideoEvidence.defaultConfirmations
    public var videoEvidenceWindow = VideoEvidence.defaultWindow

    public init() {}

    public static let `default` = MediaLimits()
}

/// The checkpoint's decision flow (`addon.StillMediaCheckpoint`), without
/// networking or TLS. The caller (a packet tunnel or proxy) owns the
/// connection and asks three questions per request:
///
/// 1. `requestDecision(host:path:)` before fetching: preblock, stream, or
///    inspect (`request`).
/// 2. `shouldBufferResponse(...)` when response headers arrive: buffer the
///    body for classification or stream it (`responseheaders`). Strip
///    Alt-Svc with `strippingAltSvc` either way.
/// 3. `responseDecision(for:)` with the complete body (`response`).
public actor MediaDecisionEngine {
    public private(set) var policy: FilterPolicy
    public nonisolated let platforms: PlatformTable
    public nonisolated let classifier: any MediaClassifier
    private let digest: DigestFunction

    private var verdicts: VerdictCache
    private var inits: InitSegmentStore
    private var headers: HeaderStore
    private var videoEvidence: VideoEvidence
    /// Positive thumbnail verdicts by media key: the only evidence that
    /// preblocks X video bytes.
    private var thumbnailEvidence: BoundedStore<String, ThumbnailVerdict>

    struct ThumbnailVerdict: Sendable {
        let score: Double?
        let explicit: Bool?
    }

    public init(
        policy: FilterPolicy,
        classifier: any MediaClassifier,
        platforms: PlatformTable = .default,
        limits: MediaLimits = .default,
        clock: MediaClock = .system,
        digest: @escaping DigestFunction = Digest.portableSHA256
    ) {
        self.policy = policy
        self.platforms = platforms
        self.classifier = classifier
        self.digest = digest
        self.verdicts = VerdictCache(ttl: limits.verdictTTL, maxEntries: limits.verdictMaxEntries,
                                     clock: clock, digest: digest)
        self.inits = InitSegmentStore(maxInitBytes: limits.initMaxBytes, maxEntries: limits.initMaxEntries,
                                      maxTotalBytes: limits.initMaxTotalBytes)
        self.headers = HeaderStore(maxEntries: limits.headerMaxEntries, maxTotalBytes: limits.headerMaxTotalBytes,
                                   digest: digest)
        self.videoEvidence = VideoEvidence(confirmations: limits.videoConfirmations, window: limits.videoEvidenceWindow,
                                           maxScopes: limits.videoEvidenceMaxScopes, clock: clock)
        self.thumbnailEvidence = BoundedStore(maxEntries: limits.thumbnailEvidenceMaxEntries)
    }

    /// Swap the policy (`maybe_reload`). Caches are kept: they hold scores,
    /// and every device threshold is applied at decision time.
    public func updatePolicy(_ policy: FilterPolicy) {
        self.policy = policy
    }

    /// Never invite the client onto HTTP/3 (UDP 443), which would bypass the
    /// filter: remove every Alt-Svc header, any case.
    public nonisolated static func strippingAltSvc(_ headers: [(name: String, value: String)]) -> [(name: String, value: String)] {
        headers.filter { $0.name.lowercased() != "alt-svc" }
    }

    // MARK: - request

    /// `request`: decide before fetching.
    public func requestDecision(host rawHost: String, path rawPath: String) -> RequestDecision {
        guard policy.enabled else { return .streamWithoutClassifying(.filterDisabled) }
        let host = MediaPath.normalizeHost(rawHost)
        guard let platform = platforms.platform(for: host) else { return .misdirected }
        // A platform this device does not filter passes unclassified.
        guard policy.platforms.contains(platform) else { return .streamWithoutClassifying(.platformNotFiltered) }

        let path = MediaPath.stripQuery(rawPath)
        let mediaKey = MediaPath.mediaKey(path)
        let flag = mediaKey.flatMap { MediaPath.isAudioPath(path) ? nil : verdicts.flag($0) }
        // Only a thumbnail can preblock X video bytes. Segment flags remain
        // useful for their thumbnail, but each segment is checked again.
        let xVideo = host == XHost.video
        let thumb = xVideo ? mediaKey.flatMap { thumbnailEvidence.peek($0) } : nil
        let preblock: Bool
        if let thumb {
            preblock = policy.decide(score: thumb.score, explicit: thumb.explicit)
        } else if let flag, !xVideo {
            preblock = policy.decide(score: flag.score, explicit: flag.explicit)
        } else {
            preblock = false
        }
        if preblock {
            let isImage = host == XHost.images || Self.hasImageExtension(path)
            return .preblock(isImage ? .imagePlaceholder : .forbidden)
        }
        if XHost.all.contains(host), MediaPath.isXStaticAsset(path) {
            // Known non-post assets need no classifier, even as image/*.
            return .streamWithoutClassifying(.xStaticAsset)
        }
        return .inspect
    }

    /// `responseheaders`: true when the body must be buffered and passed to
    /// `responseDecision`; false to stream it untouched.
    public func shouldBufferResponse(host rawHost: String, path rawPath: String, contentType: String) -> Bool {
        guard policy.enabled else { return false }
        let host = MediaPath.normalizeHost(rawHost)
        guard let platform = platforms.platform(for: host), policy.platforms.contains(platform) else { return false }
        let path = MediaPath.stripQuery(rawPath)
        if XHost.all.contains(host), MediaPath.isXStaticAsset(path) { return false }
        if MediaPath.isAudioPath(path) { return false }
        return MediaPath.shouldClassify(host: host, path: rawPath, contentType: contentType)
    }

    // MARK: - response

    /// `response`: decide on a complete body.
    public func responseDecision(for response: MediaResponse) async -> ResponseDecision {
        guard policy.enabled else { return .pass(.filterDisabled) }
        guard response.statusCode == 200 || response.statusCode == 206 else { return .pass(.statusNotMedia) }
        let host = MediaPath.normalizeHost(response.host)
        guard let platform = platforms.platform(for: host), policy.platforms.contains(platform) else {
            return .pass(.platformNotFiltered)
        }
        let path = MediaPath.stripQuery(response.path)
        let contentType = response.contentType
        guard MediaPath.shouldClassify(host: host, path: path, contentType: contentType) else {
            return .pass(.notCandidate)
        }
        let isVideo = host == XHost.video || contentType.hasPrefix("video/")
        if isVideo, MediaPath.isAudioPath(path) { return .pass(.audio) }
        let blockResponse = BlockResponse.forContentType(host == XHost.images ? "image/png" : contentType)

        let body = response.body
        guard !body.isEmpty else { return .pass(.emptyBody) }
        let mediaKey = MediaPath.mediaKey(path)
        var send = body
        var sendType = contentType
        var range: ProgressiveRange?

        if isVideo {
            let kind = MP4Inspector.kind(body)
            switch kind {
            case .full:
                // First range (or whole file) of a progressive MP4: keep its
                // header for the file's later ranges.
                if let header = MP4Inspector.header(body), header.count < body.count {
                    headers.remember(path: path, header: header)
                }
            case .other:
                let (start, total) = MP4Inspector.byteRange(query: MediaPath.query(response.path),
                                                            contentRange: response.contentRange)
                if let start, start != 0, let header = headers.header(for: path), start >= header.count {
                    send = header + body
                    sendType = "video/mp4"
                    range = ProgressiveRange(headerLength: header.count, rangeStart: start, totalLength: total)
                }
            case .initSegment:
                // Header only (no frames): keep it to decode later fragments.
                if let mediaKey {
                    inits.remember(mediaKey: mediaKey, resolution: MediaPath.resolution(path), initSegment: body)
                }
                return .pass(.initSegment)
            case .segment:
                if let mediaKey, let found = inits.lookup(mediaKey: mediaKey, resolution: MediaPath.resolution(path)) {
                    send = found.data + body
                }
                sendType = "video/mp4"
            case .ts:
                break
            }
        }

        let url = response.url
        let rangeContext = (range?.contractHeaders ?? [:]).sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }.joined(separator: "\0")
        let context = [sendType.lowercased(), classifier.identity, rangeContext].joined(separator: "\0")
        let key = MediaCacheKey.make(url: url, body: send, contentOnly: !isVideo, context: context, digest: digest)

        let score: Double?
        let explicit: Bool?
        let fresh: Bool
        if let cached = verdicts.get(key) {
            if cached.isUndecodable {
                // Cached "could not decode": this policy's own rule applies.
                return policy.undecodable == .block ? .block(blockResponse, .undecodable) : .pass(.undecodable)
            }
            (score, explicit, fresh) = (cached.score, cached.explicit, false)
        } else {
            let request = ClassificationRequest(body: send, contentType: sendType, url: url, range: range)
            guard let verdict = await classifier.classify(request) else {
                // Every classifier unavailable. Not cached: an outage must
                // not pin a verdict for the TTL.
                return policy.failOpen ? .pass(.failedOpen) : .block(blockResponse, .failedClosed)
            }
            switch verdict {
            case .undecodable(let reason):
                // Identical bytes give the same answer. Audio is cached as
                // clean; other bodies as "no verdict" so each policy applies
                // its own `undecodable` mode.
                let audio = reason == ClassifierVerdict.audioReason
                verdicts.put(key, score: nil, explicit: audio ? false : nil)
                if policy.undecodable == .block, !audio {
                    return .block(blockResponse, .undecodable)
                }
                return .pass(.undecodable)
            case .scored(let s, let e):
                verdicts.put(key, score: s, explicit: e)
                (score, explicit, fresh) = (s, e, true)
            }
        }

        guard policy.decide(score: score, explicit: explicit) else { return .allow(.belowThreshold) }

        if let mediaKey, host == XHost.images, MediaPath.isVideoThumbnail(path) {
            thumbnailEvidence.set(mediaKey, ThumbnailVerdict(score: score, explicit: explicit))
        }
        if let mediaKey, host == XHost.video, MediaPath.isVideoPath(path) {
            let scope = digest([Data((mediaKey + "\0" + classifier.identity).utf8)])
            let segment = digest([send])
            if !videoEvidence.record(scope: scope, segment: segment, score: score, explicit: explicit, policy: policy) {
                return .allow(.awaitingVideoConfirmation)
            }
        }
        if let mediaKey, fresh {
            verdicts.raiseFlag(mediaKey, score: score, explicit: explicit)
        }
        return .block(blockResponse, .explicit)
    }

    private static func hasImageExtension(_ path: String) -> Bool {
        // \.(jpe?g|png|webp|gif|heic)$
        [".jpg", ".jpeg", ".png", ".webp", ".gif", ".heic"].contains { path.hasSuffix($0) }
    }
}
