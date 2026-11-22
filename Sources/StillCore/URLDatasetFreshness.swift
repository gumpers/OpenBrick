import Foundation

/// How current the website-filter list bundled in this build is. An out-of-date list keeps
/// blocking (the extension serves the last bundled list); the app tells the user to update.
public enum URLDatasetFreshness: Equatable, Sendable {
    case current
    case ageing(daysLeft: Int)
    case expired
    case unknown

    /// Warn this long before expiry, so an update can reach the phone in time.
    public static let warningWindow: TimeInterval = 14 * 86400

    public static func state(expiresAt: Date?, now: Date) -> Self {
        guard let expiresAt else { return .unknown }
        let left = expiresAt.timeIntervalSince(now)
        if left <= 0 { return .expired }
        if left < warningWindow { return .ageing(daysLeft: max(1, Int((left / 86400).rounded(.up)))) }
        return .current
    }

    /// For the checks shown before turning website filtering on. Activation refuses an expired list.
    public var readinessMessage: String? {
        switch self {
        case .expired: return "Website list expired. Update OpenBrick before turning it on."
        default: return message
        }
    }

    /// Plain-language status, or nil when nothing needs the user.
    public var message: String? {
        switch self {
        case .current: return nil
        case .ageing(let days):
            return "Website list out of date in \(days) \(days == 1 ? "day" : "days"). Update OpenBrick to keep it current."
        case .expired:
            return "Website list out of date. If website filtering is on, it keeps blocking with the last list. Update OpenBrick to get the current one."
        case .unknown:
            return "Can’t read the website list’s date. Update OpenBrick."
        }
    }
}
