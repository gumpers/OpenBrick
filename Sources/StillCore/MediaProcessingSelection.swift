import Foundation

/// Where the user intends X media decisions to run. This preference is not
/// evidence that media is routed, that a model exists, or that filtering works.
public enum MediaProcessingLocation: String, Codable, CaseIterable, Sendable {
    case onPhone
    case desktop

    /// Returns a location only for an unambiguous single-backend saved setting.
    public static func savedLocation(in settings: MediaFilterSettings) -> MediaProcessingLocation? {
        allCases.first { settings.backends == [$0.backend] }
    }

    public var backend: MediaBackend {
        switch self {
        case .onPhone: return .onDeviceModel
        case .desktop: return .checkpoint
        }
    }
}

/// A bounded readiness observation from a future integration. Even a ready
/// observation only permits an attempt; it never means filtering is active.
public enum MediaProcessingReadiness: Equatable, Sendable {
    case unverified
    case unavailable
    case readyForAttempt
}

/// A proposal for an explicit selection, with no side effects. It never falls
/// back to another processor. The caller must use the existing physical-key
/// coordinator before saving whenever `requiredUnlock` is non-nil, and must
/// separately validate the chosen path and observe actual filtering.
public struct MediaProcessingProposal: Equatable, Sendable {
    public let selection: MediaProcessingLocation
    public let settings: MediaFilterSettings
    public let requiredUnlock: PhysicalUnlockAction?
    public let readiness: MediaProcessingReadiness

    public static func make(selection: MediaProcessingLocation, from current: MediaFilterSettings,
                            readiness: MediaProcessingReadiness = .unverified,
                            now: Date = Date()) -> MediaProcessingProposal {
        var proposed = current
        // A single backend means a failed selected processor cannot silently
        // redirect media to another device or service.
        proposed.backends = [selection.backend]
        let unlock = MediaFilterChange.requiredUnlock(from: current, to: proposed, now: now)
        return MediaProcessingProposal(selection: selection, settings: proposed,
                                       requiredUnlock: unlock, readiness: readiness)
    }
}

/// A checkpoint probe adapter may supply a fresh observation. It must not cache
/// results across launches or treat the observation as proof of media filtering.
/// (The app saves the last result as a `CheckpointProbeRecord` for the protection
/// check to show, with its time. Nothing reads that back as readiness.)
public enum DesktopProcessingObservation: Equatable, Sendable {
    case unverified, endpointReady, notRouted, certificateNotTrusted, connectionRefused
    case unreachable, checkpointMisconfigured, platformNotFiltered, classificationOff
    case classifierUnavailable, invalidResponse
}

public protocol DesktopProcessingReadinessProbe: Sendable {
    /// One fresh probe, with the checkpoint's version when it's ready.
    func readiness() async -> CheckpointReadiness
}

extension DesktopProcessingReadinessProbe {
    public func check() async -> DesktopProcessingObservation {
        LiveDesktopProcessingProbe.map(await readiness())
    }
}

/// Production bridge to the fresh, uncached checkpoint probe. An endpoint-ready
/// result proves this URLSession route only, not filtering inside the X app.
public struct LiveDesktopProcessingProbe: DesktopProcessingReadinessProbe {
    private let send: @Sendable (URLRequest) async -> CheckpointProbeOutcome
    public init(send: @escaping @Sendable (URLRequest) async -> CheckpointProbeOutcome = CheckpointProbe.send) {
        self.send = send
    }
    public func readiness() async -> CheckpointReadiness {
        await CheckpointProbe.run(send: send)
    }
    public static func map(_ result: CheckpointReadiness) -> DesktopProcessingObservation {
        switch result {
        case .ready: return .endpointReady
        case .notRouted: return .notRouted
        case .certificateNotTrusted: return .certificateNotTrusted
        case .connectionRefused: return .connectionRefused
        case .unreachable: return .unreachable
        case .checkpointMisconfigured: return .checkpointMisconfigured
        case .platformNotFiltered: return .platformNotFiltered
        case .classificationOff: return .classificationOff
        case .classifierUnavailable: return .classifierUnavailable
        case .invalidResponse: return .invalidResponse
        }
    }
}

/// Transient UI check state. Each run gets a generation; a result from an
/// earlier selection or a disappeared screen cannot replace a newer result.
public struct DesktopCheckState: Equatable, Sendable {
    public private(set) var observation: DesktopProcessingObservation = .unverified
    private var generation: UInt64 = 0

    public init() {}

    public mutating func begin(isDesktopSelected: Bool) -> UInt64? {
        generation &+= 1
        observation = .unverified
        return isDesktopSelected ? generation : nil
    }

    /// True when this result was taken: it's from the newest run, with Desktop PC still selected.
    @discardableResult
    public mutating func finish(_ value: DesktopProcessingObservation, generation resultGeneration: UInt64,
                                isDesktopSelected: Bool) -> Bool {
        guard isDesktopSelected, generation == resultGeneration else { return false }
        observation = value
        return true
    }

    public mutating func invalidate() {
        generation &+= 1
        observation = .unverified
    }
}
