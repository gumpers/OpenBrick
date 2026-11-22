import StillMedia

/// The tunnel extension's memory plan (docs/ON-DEVICE-MEDIA-FILTER.md 2.4)
/// as constants, plus the load-shedding rules that keep it under the limit.
///
/// Everything here is design. None of these numbers has been measured on an
/// iPhone. The ~50 MiB process limit for packet tunnel extensions on iOS 15
/// and later is undocumented and may change; M1 spike S4 and the M2 memory
/// gate (peak < 40 MiB over a 30-minute scroll) are where real numbers come
/// from. Shedding works from the extension's own reading of what is left
/// (`os_proc_available_memory`), not from the 50 MiB guess, so it still
/// holds if the limit moves.
public enum TunnelMemoryBudget {
    public static let kibibyte = 1 << 10
    public static let mebibyte = 1 << 20

    /// Reported jetsam limit for a packet tunnel provider. Undocumented.
    public static let assumedProcessLimit = 50 * mebibyte

    public struct Line: Equatable, Sendable {
        public let name: String
        public let bytes: Int
    }

    public static let runtime = Line(name: "Swift runtime, Network framework, TLS", bytes: 10 * mebibyte)
    public static let connections = Line(name: "lwIP and connection state (max 64 TCP flows)", bytes: 4 * mebibyte)
    public static let mediaInFlight = Line(name: "Buffered media in flight (max 3 images and 1 video segment)",
                                           bytes: 12 * mebibyte)
    public static let caches = Line(name: "Init and header caches, verdict cache", bytes: 4 * mebibyte)
    public static let model = Line(name: "On-device model, resident", bytes: 10 * mebibyte)
    public static let headroom = Line(name: "Headroom", bytes: 10 * mebibyte)

    /// The plan's table, in order. Sums to `assumedProcessLimit`.
    public static let table: [Line] = [runtime, connections, mediaInFlight, caches, model, headroom]

    // MARK: Connection state (the 4 MiB line)

    public static let maxTCPFlows = 64
    /// lwIP control blocks and packet buffers.
    public static let lwIPState = 1 * mebibyte
    /// `FlowTable.Limits.totalBufferCap`: transport bytes queued across all flows.
    public static let flowBufferTotal = 2 * mebibyte
    /// `FlowTable.Limits.perFlowBufferCap`, per direction.
    public static let perFlowBufferCap = 64 * kibibyte
    /// `SyntheticAddressPool` at its default cap, worst case.
    public static let addressPool = 1 * mebibyte

    // MARK: Media in flight (the 12 MiB line)

    public static let maxBufferedImages = 3
    public static let maxImageBytes = 2 * mebibyte
    public static let maxBufferedVideoSegments = 1
    public static let maxVideoSegmentBytes = 6 * mebibyte

    // MARK: Shedding thresholds, on available memory

    /// Below this, new video segments aren't buffered: one could take
    /// `maxVideoSegmentBytes` and its frame decode, and the headroom line
    /// should survive that.
    public static let noNewVideoBelow = 16 * mebibyte
    /// Below this, new images aren't buffered either.
    public static let noNewImagesBelow = 8 * mebibyte
    /// Below this, refuse new flows and purge the init and verdict caches.
    public static let criticalBelow = 4 * mebibyte
    /// A level eases only once available memory is this far above the
    /// threshold that set it, so readings near a threshold don't flap.
    public static let hysteresis = 2 * mebibyte
}

/// How hard the extension is shedding load. Ordered: each level includes
/// everything the ones before it do.
public enum TunnelLoadLevel: Int, Comparable, Sendable {
    case normal
    /// New video segments are not buffered.
    case noNewVideo
    /// New images are not buffered either.
    case noNewMedia
    /// Also refuse new TCP flows and purge the caches.
    case critical

    public static func < (l: Self, r: Self) -> Bool { l.rawValue < r.rawValue }

    public var buffersVideo: Bool { self < .noNewVideo }
    public var buffersImages: Bool { self < .noNewMedia }
    public var acceptsNewFlows: Bool { self < .critical }
    public var purgesCaches: Bool { self == .critical }

    /// The level for one reading, ignoring history.
    public static func forAvailableMemory(_ available: Int) -> TunnelLoadLevel {
        if available < TunnelMemoryBudget.criticalBelow { return .critical }
        if available < TunnelMemoryBudget.noNewImagesBelow { return .noNewMedia }
        if available < TunnelMemoryBudget.noNewVideoBelow { return .noNewVideo }
        return .normal
    }

    /// The available memory a level needs to rise above before it eases.
    var easeAbove: Int {
        switch self {
        case .normal: return 0
        case .noNewVideo: return TunnelMemoryBudget.noNewVideoBelow + TunnelMemoryBudget.hysteresis
        case .noNewMedia: return TunnelMemoryBudget.noNewImagesBelow + TunnelMemoryBudget.hysteresis
        case .critical: return TunnelMemoryBudget.criticalBelow + TunnelMemoryBudget.hysteresis
        }
    }
}

/// Turns memory readings into a load level. Worsens at once; eases a level
/// only once the reading clears that level's threshold plus `hysteresis`.
public struct TunnelLoadShedder: Sendable {
    public private(set) var level: TunnelLoadLevel = .normal

    public init() {}

    /// `available`: bytes left before the limit, as `os_proc_available_memory`
    /// returns. Call it on a timer and before admitting media.
    @discardableResult
    public mutating func update(availableMemory available: Int) -> TunnelLoadLevel {
        let target = TunnelLoadLevel.forAvailableMemory(available)
        if target > level {
            level = target
        } else {
            while level > target, available >= level.easeAbove {
                level = TunnelLoadLevel(rawValue: level.rawValue - 1)!
            }
        }
        return level
    }
}

public enum BufferedMediaKind: Sendable {
    case image
    case videoSegment
}

/// What to do with a response the engine wants to classify.
public enum MediaAdmission: Equatable, Sendable {
    /// Take a slot and buffer the body for classification.
    case buffer
    /// All slots for this kind are busy: stop reading upstream on this flow
    /// until one frees (TCP backpressure).
    case wait
    /// Larger than a slot: stream it, then check a sample (plan 2.4).
    case streamThenSample
    /// Shedding: deliver without classifying (fail-open).
    case passUnclassified
    /// Shedding: block without classifying (fail-closed). Placeholder PNG
    /// for images, 403 for video, as the engine blocks.
    case block
}

/// Counts the media buffered for classification against the 12 MiB line.
///
/// Media the engine already decided from the request alone (a preblocked
/// video, a streamed avatar) never comes here. Shedding follows the
/// policy's fail mode, the same rule the engine uses when no classifier
/// answers: unchecked media is blocked under fail-closed and passed under
/// fail-open.
public struct MediaBufferSlots: Sendable {
    public private(set) var images = 0
    public private(set) var videoSegments = 0

    public init() {}

    public static func admission(for kind: BufferedMediaKind, declaredLength: Int?, level: TunnelLoadLevel,
                                 failMode: FailMode, images: Int, videoSegments: Int) -> MediaAdmission {
        let buffers = kind == .image ? level.buffersImages : level.buffersVideo
        guard buffers else { return failMode == .open ? .passUnclassified : .block }
        let cap = kind == .image ? TunnelMemoryBudget.maxImageBytes : TunnelMemoryBudget.maxVideoSegmentBytes
        if let declaredLength, declaredLength > cap { return .streamThenSample }
        let busy = kind == .image ? images >= TunnelMemoryBudget.maxBufferedImages
                                  : videoSegments >= TunnelMemoryBudget.maxBufferedVideoSegments
        return busy ? .wait : .buffer
    }

    /// Decide, and take a slot when the answer is `.buffer`. A body without
    /// a Content-Length that grows past the cap must be switched to
    /// streaming by the caller, which then calls `release`.
    public mutating func admit(_ kind: BufferedMediaKind, declaredLength: Int?, level: TunnelLoadLevel,
                               failMode: FailMode) -> MediaAdmission {
        let decision = Self.admission(for: kind, declaredLength: declaredLength, level: level, failMode: failMode,
                                      images: images, videoSegments: videoSegments)
        if decision == .buffer {
            if kind == .image { images += 1 } else { videoSegments += 1 }
        }
        return decision
    }

    public mutating func release(_ kind: BufferedMediaKind) {
        if kind == .image { images = max(0, images - 1) } else { videoSegments = max(0, videoSegments - 1) }
    }
}
