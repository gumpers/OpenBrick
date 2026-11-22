import Foundation

// The Desktop PC readiness result, and the last one kept for the protection check.
//
// Foundation-only, so ProtectionCheck.swift can use it in scripts/test-portable-core.sh.
// The probe itself (CheckpointProbe.swift) needs CryptoKit and stays out of that build.

/// Why Desktop PC mode is or is not ready on this phone. Exactly one case is ready.
public enum CheckpointReadiness: Equatable, Sendable {
    /// The checkpoint answered for this phone, X is filtered for it, and the classifier is up.
    case ready(version: String)
    /// Media reached X directly: Tailscale is off, or split DNS doesn't send X media to the PC.
    case notRouted
    /// TLS failed because the phone doesn't trust the checkpoint's certificate.
    case certificateNotTrusted
    /// The connection closed during set-up: the checkpoint refused this phone (not on its device
    /// list, or paused), or the certificate wasn't accepted.
    case connectionRefused
    /// No answer: the PC is off or asleep, the checkpoint is down, or there's no network.
    case unreachable
    /// The checkpoint answered but its configuration is invalid, so it serves nobody.
    case checkpointMisconfigured
    /// This phone is on the device list, but X filtering isn't switched on for it.
    case platformNotFiltered
    /// The checkpoint passes media through without classifying (stage 1).
    case classificationOff
    /// The checkpoint classifies, but its classifier is down or hasn't reported yet.
    case classifierUnavailable
    /// An answer that doesn't match this probe (wrong nonce, unknown schema, malformed body).
    case invalidResponse

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    /// Plain-language status for the Desktop PC row, diagnostics and the protection check.
    public var summary: String {
        switch self {
        case .ready: return "Ready. X media from this phone is checked by your PC."
        case .notRouted: return "Not routed. X media goes straight to X, not through your PC. Check that Tailscale is on."
        case .certificateNotTrusted: return "Certificate not trusted. Turn on full trust for the OpenBrick checkpoint certificate in Settings."
        case .connectionRefused: return "Refused. Your PC closed the connection. This phone may not be on its device list, or it’s paused."
        case .unreachable: return "Can’t reach your PC. Check it’s on and awake, and that Tailscale is connected."
        case .checkpointMisconfigured: return "Your PC’s checkpoint has a configuration error, so it isn’t filtering anything."
        case .platformNotFiltered: return "Your PC doesn’t filter X for this phone yet."
        case .classificationOff: return "Your PC passes media through without checking it. Turn on classification there."
        case .classifierUnavailable: return "Your PC’s media classifier isn’t running, so media can’t be checked."
        case .invalidResponse: return "Your PC gave an unexpected answer. Update the checkpoint and try again."
        }
    }

    /// A stable name for storage. Never renamed: a saved record must keep meaning the same thing.
    public var code: String {
        switch self {
        case .ready: return "ready"
        case .notRouted: return "notRouted"
        case .certificateNotTrusted: return "certificateNotTrusted"
        case .connectionRefused: return "connectionRefused"
        case .unreachable: return "unreachable"
        case .checkpointMisconfigured: return "checkpointMisconfigured"
        case .platformNotFiltered: return "platformNotFiltered"
        case .classificationOff: return "classificationOff"
        case .classifierUnavailable: return "classifierUnavailable"
        case .invalidResponse: return "invalidResponse"
        }
    }

    /// The case a stored `code` names, or nil for a name this build doesn't know.
    public init?(code: String, version: String?) {
        switch code {
        case "ready": self = .ready(version: version ?? "unknown")
        case "notRouted": self = .notRouted
        case "certificateNotTrusted": self = .certificateNotTrusted
        case "connectionRefused": self = .connectionRefused
        case "unreachable": self = .unreachable
        case "checkpointMisconfigured": self = .checkpointMisconfigured
        case "platformNotFiltered": self = .platformNotFiltered
        case "classificationOff": self = .classificationOff
        case "classifierUnavailable": self = .classifierUnavailable
        case "invalidResponse": self = .invalidResponse
        default: return nil
        }
    }
}

/// The latest Desktop PC probe result, saved as JSON in the App Group container.
///
/// Display only. The protection check reads it to say whether the checkpoint answered recently.
/// Nothing that unlocks anything reads it: `MediaAppGate` decides from `LockdownState.mediaReadiness`,
/// which the app still writes as not ready for the checkpoint. It holds no URL, host or nonce: just
/// the readiness name, when it ran, and the two versions.
public struct CheckpointProbeRecord: Codable, Equatable, Sendable {
    /// File name inside the App Group container. Listed in scripts/check-app-group-keys.py.
    public static let fileName = "checkpoint-probe.json"
    public static let currentSchema = 1
    /// Longest version string kept. Anything longer is cut, not trusted.
    public static let maxVersionLength = 32

    public var schema: Int
    /// `CheckpointReadiness.code`.
    public var readiness: String
    public var at: Date
    /// The checkpoint's own version, from a ready answer only.
    public var checkpointVersion: String?
    /// This app's version and build when the probe ran.
    public var appVersion: String?

    public init(_ result: CheckpointReadiness, at: Date, appVersion: String?) {
        schema = Self.currentSchema
        readiness = result.code
        self.at = at
        if case .ready(let version) = result { checkpointVersion = Self.clean(version) } else { checkpointVersion = nil }
        self.appVersion = appVersion.map(Self.clean)
    }

    /// The readiness this record names, or nil when it's from a schema or case this build doesn't know.
    public var result: CheckpointReadiness? {
        guard schema == Self.currentSchema else { return nil }
        return CheckpointReadiness(code: readiness, version: checkpointVersion)
    }

    /// Letters, digits and `.-+_` only, at most `maxVersionLength` characters.
    static func clean(_ version: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-+_")
        return String(version.filter { allowed.contains($0) }.prefix(maxVersionLength))
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}

/// What the App Group holds for the last probe.
public enum StoredCheckpointProbe: Equatable, Sendable {
    /// No probe has been saved.
    case none
    /// A file is there but can't be read or decoded, or names something this build doesn't know.
    case unreadable
    case saved(CheckpointProbeRecord)

    /// `data` is the file's contents, nil when there's no file. `readable` is false when the file
    /// exists but couldn't be read.
    public static func read(_ data: Data?, readable: Bool = true) -> StoredCheckpointProbe {
        guard readable else { return .unreadable }
        guard let data else { return .none }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let record = try? decoder.decode(CheckpointProbeRecord.self, from: data), record.result != nil else {
            return .unreadable
        }
        return .saved(record)
    }
}
