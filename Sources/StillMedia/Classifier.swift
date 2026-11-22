import Foundation

/// A classifier's answer (`backends.Verdict`). `score` is preferred;
/// `explicit` is the classifier's own call at its own threshold, used only
/// when no score is given.
public enum ClassifierVerdict: Equatable, Sendable {
    case scored(score: Double?, explicit: Bool?)
    /// The body could not be decoded. `reason` "audio" means an audio-only
    /// body, which always passes; anything else follows `undecodable`.
    case undecodable(reason: String)

    public static let audioReason = "audio"
}

/// Byte-range context for a progressive MP4 range that was prefixed with
/// its file's header before classification.
public struct ProgressiveRange: Equatable, Sendable {
    public let headerLength: Int
    public let rangeStart: Int
    public let totalLength: Int?

    /// The checkpoint contract's extra headers (`X-Header-Length` etc.), for
    /// a remote backend. Also part of the verdict cache context.
    public var contractHeaders: [String: String] {
        var h = ["X-Header-Length": String(headerLength), "X-Range-Start": String(rangeStart)]
        if let totalLength, totalLength != 0 { h["X-Total-Length"] = String(totalLength) }
        return h
    }
}

/// What the engine sends to a classifier.
public struct ClassificationRequest: Sendable {
    /// Bytes to score. For fMP4 segments and later progressive ranges this is
    /// the cached init/header followed by the response body.
    public let body: Data
    /// Content type of `body` ("video/mp4" for reassembled video).
    public let contentType: String
    /// Full request URL. A remote backend may log or forward it; on-device
    /// backends should ignore it.
    public let url: String
    public let range: ProgressiveRange?
}

/// Anything that can score media: Apple SensitiveContentAnalysis, a CoreML
/// model, or a remote GPU checkpoint over HTTPS.
///
/// Return nil when the classifier is unavailable (timeout, model not loaded,
/// malformed answer). The engine then applies the policy's fail mode and
/// never caches the outage. Any non-nil answer, including `.undecodable`,
/// is final and cached.
public protocol MediaClassifier: Sendable {
    /// Stable identity of the model and its configuration (for example
    /// "sca:v1" or "remote:vit@https://host/v1/classify"). Part of every
    /// cache key and video-evidence scope, so verdicts from different
    /// classifiers never mix (the Python uses the backend chain's names and
    /// URLs).
    var identity: String { get }

    func classify(_ request: ClassificationRequest) async -> ClassifierVerdict?
}

/// Try classifiers in order; the first answer wins (`backends.classify`).
/// Only when every classifier is unavailable is the result nil.
public struct ClassifierChain: MediaClassifier {
    public let members: [any MediaClassifier]

    public init(_ members: [any MediaClassifier]) {
        self.members = members
    }

    public var identity: String {
        "chain(" + members.map(\.identity).joined(separator: "|") + ")"
    }

    public func classify(_ request: ClassificationRequest) async -> ClassifierVerdict? {
        for member in members {
            if let verdict = await member.classify(request) {
                return verdict
            }
        }
        return nil
    }
}
