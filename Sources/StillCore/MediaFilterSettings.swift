import Foundation

public enum MediaPlatform: String, Codable, CaseIterable, Sendable { case x, instagram }
public enum MediaFailMode: String, Codable, Sendable { case closed, open }
public enum MediaUndecodableMode: String, Codable, Sendable { case pass, block }
public enum MediaBackend: String, Codable, Sendable { case appleSensitiveContent, onDeviceModel, checkpoint }

/// The media filter's user-facing policy, shared with the tunnel extension through the App Group.
/// Defaults match the live checkpoint device: classification on, threshold 0.5, fail-closed.
public struct MediaFilterSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var pausedUntil: Date?
    public var platforms: Set<MediaPlatform> = [.x, .instagram]
    public var threshold = 0.5
    public var failMode = MediaFailMode.closed
    public var undecodable = MediaUndecodableMode.pass
    public var backends: [MediaBackend] = [.onDeviceModel]
    /// SHA-256 of the installed Still CA certificate (public part only).
    public var certificateFingerprint: String?

    public init() {}

    public func isPaused(at now: Date) -> Bool { pausedUntil.map { $0 > now } ?? false }
}

public enum MediaFilterChange {
    /// The physical-key action needed to go from `old` to `new`, or nil when the change keeps
    /// or strengthens protection. Starting the filter, ending a pause, lowering the threshold,
    /// adding a platform, and fail-open → closed all stay in-app. Backend changes require the key, except starting the desktop path from off.
    ///
    /// One key tap authorises the whole edit, so a change that weakens several things at once
    /// reports the most significant action.
    public static func requiredUnlock(from old: MediaFilterSettings, to new: MediaFilterSettings, now: Date = Date()) -> PhysicalUnlockAction? {
        if old.enabled && !new.enabled { return .stopMediaFilter }
        if old.certificateFingerprint != nil && new.certificateFingerprint != old.certificateFingerprint { return .replaceCertificate }
        if let until = new.pausedUntil, until > now, until > (old.pausedUntil ?? now) { return .pauseMediaFilter }
        var desktopStart = old
        desktopStart.enabled = true
        desktopStart.pausedUntil = nil
        desktopStart.backends = [.checkpoint]
        // Starting the Desktop PC path from off is not an off-ramp. Any other
        // simultaneous policy change still goes through the normal key gate.
        let startingDesktop = !old.enabled && new == desktopStart
        let weakened = !old.platforms.isSubset(of: new.platforms)
            || new.threshold > old.threshold
            || (old.failMode == .closed && new.failMode == .open)
            || (old.undecodable == .block && new.undecodable == .pass)
            // A change can alter privacy or fallback behaviour, including when no backend was selected.
            || (new.backends != old.backends && !startingDesktop)
        return weakened ? .weakenMediaPolicy : nil
    }
}

extension MediaAppGate {
    /// The chosen media filter from the media settings, for `LockdownState.mediaSelected`: the
    /// deciding (first) backend, only while the filter is switched on and not paused.
    public static func selectedBackend(_ settings: MediaFilterSettings, now: Date = Date()) -> String? {
        guard settings.enabled else { return nil }
        if let until = settings.pausedUntil, until > now { return nil }
        return settings.backends.first?.rawValue
    }
}
