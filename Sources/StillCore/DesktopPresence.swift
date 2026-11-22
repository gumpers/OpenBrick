import Foundation

// Desktop parity, Mac step 3:
// What the Mac menu bar extra (and later the Windows tray) shows and says: whether a tighten or
// strict hours is in force, the countdown until it ends, and an honest line about the Mac filter.
// Built directly on `ProtectionStateModel` and `LockScreenPresence` so wall-clock, DST, overlap
// and early-start rules stay in one place. Pure and Foundation-only, so it runs on Linux
// (scripts/test-portable-core.sh) and carries over to Windows.
//
// Nothing here can loosen anything. It describes `DesktopTightenRead` and the filter's last known
// state, and never claims filtering is active or draws a verified wall when the filter is off,
// unchecked, unknown, or needs attention.

/// The last known state of the Mac website filter, from `NativeProtection`.
public enum DesktopFilterState: String, Codable, Equatable, Sendable {
    /// Not read yet, or rules changed since the last check.
    case unknown
    /// Explicitly read as off, or disabled.
    case off
    /// Enabled in preferences, not yet verified by a loopback probe.
    case onUnchecked
    /// Passed its loopback probe.
    case verified
    /// Probe failed, status couldn't be read, or waiting on System Settings approval.
    case needsAttention
}

/// Resolved menu bar / tray presence at one instant.
public struct DesktopPresence: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        /// `tighten.json` couldn't be read or disappeared while protecting.
        case unreadable
        /// A tighten or strict hours is in force, but the Mac filter was read as off.
        case filterOff
        /// Tighten now is active (and the Mac filter isn't known to be off).
        case tightened
        /// Strict hours are active from their scheduled start (and the filter isn't known off).
        case strict
        /// Valid strict hours are saved, not active right now.
        case strictLater
        /// Nothing tightened and no strict hours saved.
        case ready
    }

    public enum Wall: String, Equatable, Sendable {
        case complete
        case tightened
        case gap
        case broken
    }

    public var kind: Kind
    public var filter: DesktopFilterState
    /// When the active tighten or strict hours window ends (nil for all-day strict hours or idle).
    public var until: Date?
    /// Next strict-hours start when saved and not currently active.
    public var nextStrictStart: Date?
    /// Short countdown or attention badge shown beside the menu bar icon; nil when calm/idle.
    public var menuBarText: String?
    /// SF Symbol name for the menu bar icon.
    public var symbolName: String
    /// True when the user should check Lock-down or Diagnostics (unreadable file, filter off/error).
    public var needsAttention: Bool
    /// Brick-wall scene sky, or nil to show the mark only (unreadable or unknown filter state).
    public var sky: LockScreenPresence.Sky?
    /// Brick-wall scene wall, or nil to show the mark only.
    public var wall: Wall?

    public init(kind: Kind, filter: DesktopFilterState, until: Date? = nil, nextStrictStart: Date? = nil,
                menuBarText: String? = nil, symbolName: String, needsAttention: Bool,
                sky: LockScreenPresence.Sky?, wall: Wall?) {
        self.kind = kind
        self.filter = filter
        self.until = until
        self.nextStrictStart = nextStrictStart
        self.menuBarText = menuBarText
        self.symbolName = symbolName
        self.needsAttention = needsAttention
        self.sky = sky
        self.wall = wall
    }

    /// Resolve desktop presence from the current `tighten.json` read and Mac filter state.
    public static func resolve(read: DesktopTightenRead, filter: DesktopFilterState,
                               at now: Date, calendar: Calendar) -> DesktopPresence {
        let tightenFile: ProtectionFile<TightenFile>
        switch read {
        case .missing: tightenFile = .missing
        case .unreadable: tightenFile = .unreadable
        case .readable(let file): tightenFile = .contents(desktopWebOnly(file))
        }
        let state = ProtectionStateModel.resolve(lockdown: .missing, tighten: tightenFile,
                                                 screenTimeAllowed: nil, now: now, calendar: calendar)
        let presence = LockScreenPresence.resolve(state, at: now)

        switch presence.kind {
        case .unknown:
            return DesktopPresence(kind: .unreadable, filter: filter, menuBarText: "key needed",
                                   symbolName: "exclamationmark.triangle", needsAttention: true,
                                   sky: nil, wall: nil)

        case .tightened, .strict:
            if filter == .off {
                return DesktopPresence(kind: .filterOff, filter: filter, until: presence.until,
                                       menuBarText: "filter off", symbolName: "exclamationmark.triangle",
                                       needsAttention: true, sky: .grey, wall: .broken)
            }
            let isTightened = presence.kind == .tightened
            let text = presence.until.flatMap { countdown(until: $0, from: now) } ?? (isTightened ? "tightened" : "strict")
            let attention = filter == .needsAttention
            let symbol: String
            let sky: LockScreenPresence.Sky?
            let wall: Wall?
            switch filter {
            case .verified:
                symbol = isTightened ? "lock.fill" : "moon.fill"
                sky = presence.sky
                wall = presence.wall == .tightened ? .tightened : .complete
            case .onUnchecked:
                // Enabled in preferences but not verified by a probe yet: show a gap rather than
                // claiming a complete verified wall.
                symbol = "lock"
                sky = presence.sky
                wall = .gap
            case .needsAttention:
                symbol = "exclamationmark.triangle"
                sky = .grey
                wall = .gap
            case .unknown, .off:
                // Status never read yet: show mark only, matching idle `.unknown`, so active states
                // never draw a healthier wall than idle states before the filter is checked.
                symbol = "lock"
                sky = nil
                wall = nil
            }
            return DesktopPresence(kind: isTightened ? .tightened : .strict, filter: filter,
                                   until: presence.until, menuBarText: text, symbolName: symbol,
                                   needsAttention: attention, sky: sky, wall: wall)

        case .strictLater:
            let attention = filter == .off || filter == .needsAttention
            let symbol = attention ? "exclamationmark.triangle" : "lock"
            let (sky, wall) = idleScene(for: filter)
            return DesktopPresence(kind: .strictLater, filter: filter,
                                   nextStrictStart: presence.nextStrictStart, menuBarText: nil,
                                   symbolName: symbol, needsAttention: attention, sky: sky, wall: wall)

        case .off, .locked, .screenTimeOff:
            let attention = filter == .needsAttention
            let symbol: String
            switch filter {
            case .off: symbol = "lock.open"
            case .needsAttention: symbol = "exclamationmark.triangle"
            case .unknown, .onUnchecked, .verified: symbol = "lock"
            }
            let (sky, wall) = idleScene(for: filter)
            return DesktopPresence(kind: .ready, filter: filter, menuBarText: nil,
                                   symbolName: symbol, needsAttention: attention, sky: sky, wall: wall)
        }
    }

    /// Drop any session or strict hours that has no web part on a desktop (matching
    /// `DesktopSiteRules.webScope`), so an app-only scope never shows as active on Mac.
    private static func desktopWebOnly(_ file: TightenFile) -> TightenFile {
        func hasWebPart(_ scope: TightenScope) -> Bool {
            scope.blockWeb || scope.allApps || !scope.blockedDomains.isEmpty
        }
        var filtered = file
        if let session = filtered.session, !hasWebPart(session.scope) { filtered.session = nil }
        if let strict = filtered.strict, !hasWebPart(strict.scope) { filtered.strict = nil }
        return filtered
    }

    private static func idleScene(for filter: DesktopFilterState) -> (LockScreenPresence.Sky?, Wall?) {
        switch filter {
        case .verified: return (.day, .complete)
        case .onUnchecked: return (.day, .gap)
        case .off: return (.grey, .broken)
        case .needsAttention: return (.grey, .gap)
        case .unknown: return (nil, nil)
        }
    }

    /// Compact remaining time for the menu bar: "< 1 m", "42 m", "2 h", "1 h 15 m".
    /// Never displays "0 m" while still active; returns nil once `until <= now`.
    public static func countdown(until end: Date, from now: Date) -> String? {
        let remaining = end.timeIntervalSince(now)
        guard remaining > 0 else { return nil }
        let seconds = Int(ceil(remaining))
        if seconds < 60 { return "< 1 m" }
        let totalMinutes = (seconds + 59) / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours == 0 { return "\(minutes) m" }
        if minutes == 0 { return "\(hours) h" }
        return "\(hours) h \(minutes) m"
    }

    // MARK: Words

    /// Short lowercase headline in OpenBrick's voice, matching `LockScreenPresence`.
    public func headline(time: (Date) -> String) -> String {
        switch kind {
        case .unreadable: return "can’t read what you tightened"
        case .filterOff: return "Mac filter is off"
        case .tightened: return until.map { "tightened until \(time($0))" } ?? "tightened"
        case .strict: return until.map { "strict until \(time($0))" } ?? "strict all day"
        case .strictLater: return nextStrictStart.map { "strict from \(time($0))" } ?? "strict hours set"
        case .ready: return "openbrick"
        }
    }

    /// Quiet note under the headline. Honest about the Mac filter's checked state.
    public var detail: String {
        switch kind {
        case .unreadable:
            switch filter {
            case .verified: return "Mac filter keeps everything blocked. clear with your key in lock-down."
            case .onUnchecked: return "if the Mac filter is running, it keeps everything blocked. clear with your key in lock-down."
            case .off: return "Mac filter is off. clear with your key in lock-down."
            case .needsAttention: return "Mac filter needs you in diagnostics. clear what you tightened with your key."
            case .unknown: return "Mac filter hasn’t been checked yet. clear with your key in lock-down."
            }
        case .filterOff:
            return "your rules are saved, but the Mac filter is off. turn it on in diagnostics."
        case .tightened:
            switch filter {
            case .verified: return "free to add, key and 10-minute wait to end."
            case .onUnchecked: return "Mac filter is on, not checked yet. key and 10-minute wait to end."
            case .needsAttention: return "Mac filter needs you in diagnostics."
            case .unknown, .off: return "Mac filter hasn’t been checked yet. key and 10-minute wait to end."
            }
        case .strict:
            switch filter {
            case .verified: return "only your key loosens it."
            case .onUnchecked: return "Mac filter is on, not checked yet. follows this Mac’s clock."
            case .needsAttention: return "Mac filter needs you in diagnostics."
            case .unknown, .off: return "Mac filter hasn’t been checked yet. follows this Mac’s clock."
            }
        case .strictLater:
            switch filter {
            case .verified: return "Mac filter passed its check. every day on this Mac’s clock."
            case .onUnchecked: return "Mac filter is on, not checked yet. every day on this Mac’s clock."
            case .off: return "Mac filter is off. turn it on in diagnostics."
            case .needsAttention: return "Mac filter needs you in diagnostics."
            case .unknown: return "Mac filter hasn’t been checked yet. every day on this Mac’s clock."
            }
        case .ready:
            switch filter {
            case .verified: return "Mac filter passed its check."
            case .onUnchecked: return "Mac filter is on. it hasn’t been checked."
            case .off: return "Mac filter is off."
            case .needsAttention: return "Mac filter needs you in diagnostics."
            case .unknown: return "Mac filter hasn’t been checked yet."
            }
        }
    }

    /// One-sentence VoiceOver label for the menu bar item.
    public func accessibilityLabel(time: (Date) -> String) -> String {
        "openbrick, \(headline(time: time)). \(detail)"
    }
}
