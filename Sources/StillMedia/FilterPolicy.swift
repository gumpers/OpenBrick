/// What to do when no classifier answers (`fail_mode`).
public enum FailMode: String, Sendable {
    /// Block: nothing unchecked is shown. The default.
    case closed
    /// Pass the media through.
    case open
}

/// What to do with media no classifier could decode (`undecodable`).
public enum UndecodableMode: String, Sendable {
    case pass
    case block
}

public enum FilterPolicyError: Error, Equatable {
    case thresholdOutOfRange(Double)
}

/// One device's filtering rules (`policy.DevicePolicy`, minus the fields
/// that only matter to the server: ips, reporting, backend, group).
public struct FilterPolicy: Sendable, Equatable {
    public var threshold: Double
    public var failMode: FailMode
    public var undecodable: UndecodableMode
    /// Platform names from the `PlatformTable` this device filters.
    public var platforms: Set<String>
    /// On device, a disabled policy passes everything through unfiltered.
    /// (The server instead refuses a paused device's connections.)
    public var enabled: Bool

    public init(
        threshold: Double = 0.5,
        failMode: FailMode = .closed,
        undecodable: UndecodableMode = .pass,
        platforms: Set<String> = ["x", "instagram"],
        enabled: Bool = true
    ) throws {
        guard threshold.isFinite, (0.0...1.0).contains(threshold) else {
            throw FilterPolicyError.thresholdOutOfRange(threshold)
        }
        self.threshold = threshold
        self.failMode = failMode
        self.undecodable = undecodable
        self.platforms = platforms
        self.enabled = enabled
    }

    public var failOpen: Bool { failMode == .open }

    /// `DevicePolicy.decide`: a score is compared with the threshold; a
    /// backend that gives no score is trusted on its own explicit call.
    public func decide(score: Double?, explicit: Bool?) -> Bool {
        if let score { return score >= threshold }
        return explicit ?? false
    }
}
