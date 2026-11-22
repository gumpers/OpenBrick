import Foundation

/// A short, key-gated window for deleting apps (docs/PHYSICAL-KEY-UNLOCK.md, "Deleting an app").
///
/// iOS's `application.denyAppRemoval` covers every app at once; there's no per-app form. So while the
/// lock-down, a tighten or strict hours is on, X and Instagram can't be deleted either, though deleting
/// them is exactly what the person may want. With the key, the block lifts for `length`, then comes
/// back. During the window OpenBrick can be deleted too, which is why it needs the key.
///
/// The app writes the window to the App Group with the stores it lifted. Every place that sets
/// `denyAppRemoval` asks `deniesRemoval` first. Closing puts `true` back on exactly the lifted stores,
/// without reading any other state, so an unreadable lock-down or tighten file can't leave a store
/// lifted. The monitor closes it at the window's end (and at a backup wake a little later), and the
/// app and every monitor callback close it whenever they find it due. Fail closed: a missing or
/// unreadable file, or a window ending further than `length` from now, blocks.
public struct AppDeletionWindow: Codable, Equatable, Sendable {
    public static let fileName = "app-deletion-window.json"
    /// How long deletes stay open.
    public static let length: TimeInterval = 2 * 60
    /// The one-shot DeviceActivity interval whose end closes the window.
    public static let activity = "still.app-deletion"
    /// A second wake, `backupDelay` after the end, in case the first is missed.
    public static let backupActivity = "still.app-deletion.backup"
    public static let backupDelay: TimeInterval = 3 * 60
    /// A wake may fire a little early; judge it as of this much later.
    public static let wakeSlack: TimeInterval = 60

    public var openUntil: Date
    /// The ManagedSettings store names whose `denyAppRemoval` was lifted, and must be put back.
    public var lifted: [String]
    /// Set once the lifted stores have been put back.
    public var restored: Bool

    public init(openUntil: Date, lifted: [String] = [], restored: Bool = false) {
        self.openUntil = openUntil
        self.lifted = lifted
        self.restored = restored
    }

    public static func opening(at now: Date, lifted: [String]) -> AppDeletionWindow {
        AppDeletionWindow(openUntil: now.addingTimeInterval(length), lifted: lifted)
    }

    /// A new window that lifts `denying` (the stores with the block on now). A window opened while an
    /// earlier one hasn't been put back keeps that one's stores too: they read as lifted now, so
    /// they'd otherwise be forgotten and never put back.
    public static func opening(at now: Date, denying: [String], previous: AppDeletionWindow?) -> AppDeletionWindow {
        var lifted = denying
        if let previous, !previous.restored {
            for store in previous.lifted where !lifted.contains(store) { lifted.append(store) }
        }
        return opening(at: now, lifted: lifted)
    }

    /// Open now. A window ending further away than `length` (a file that wasn't written by `opening`,
    /// or a clock moved back) doesn't count, nor does one already put back.
    public func isOpen(at now: Date) -> Bool {
        !restored && now < openUntil && openUntil.timeIntervalSince(now) <= Self.length
    }

    /// The stores to put back now: the lifted ones, once the window isn't open and until they're back.
    public func storesToRestore(at now: Date) -> [String] {
        restored || isOpen(at: now) ? [] : lifted
    }

    /// The same window, marked as put back.
    public func closed() -> AppDeletionWindow {
        AppDeletionWindow(openUntil: openUntil, lifted: lifted, restored: true)
    }

    /// The same window without `store`, which its owner has cleared (releasing the lock-down, say), so
    /// closing mustn't put a block back there.
    public func forgetting(_ store: String) -> AppDeletionWindow {
        AppDeletionWindow(openUntil: openUntil, lifted: lifted.filter { $0 != store }, restored: restored)
    }

    /// Whether app removal should be blocked now, from the file's bytes (nil when there's no file).
    public static func deniesRemoval(fileData: Data?, now: Date) -> Bool {
        guard let fileData, let window = try? decode(fileData) else { return true }
        return !window.isOpen(at: now)
    }

    /// A monitor interval ending at `end`. DeviceActivity needs intervals of at least 15 minutes, so
    /// the start moves back and the end stays exactly at `end` (as TightenPolicy.monitorInterval does).
    public static func monitorInterval(endingAt end: Date, now: Date, minimum: TimeInterval = 15 * 60) -> DateInterval? {
        guard end > now else { return nil }
        return DateInterval(start: min(now, end.addingTimeInterval(-minimum)), end: end)
    }

    public static func decode(_ data: Data) throws -> AppDeletionWindow {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AppDeletionWindow.self, from: data)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}

/// Build 6: a wait between the key and loosening. The key
/// starts it; the release or the early end only happens when the person comes back after `wait` and
/// asks again, with no key then, within `finishWithin`. After that it lapses and needs the key again.
/// Cancelling is free. Stored in the App Group as one entry per action.
public struct LoosenCooldown: Codable, Equatable, Sendable {
    public enum Action: String, Codable, CaseIterable, Sendable {
        case releaseLockdown
        case endTightenEarly
    }

    public enum Phase: Equatable, Sendable {
        /// The key was given; finishing is possible from `until`.
        case waiting(until: Date)
        /// Finishing needs no key until `until`.
        case ready(until: Date)
        /// Lapsed, or can't be trusted: the key is needed again.
        case expired
    }

    public static let wait: TimeInterval = 10 * 60
    public static let finishWithin: TimeInterval = 15 * 60

    public var action: Action
    public var keyAt: Date
    /// For an early end: the start of the tighten the key was given for, so a new one needs a new key.
    public var sessionStart: Date?

    public init(action: Action, keyAt: Date, sessionStart: Date? = nil) {
        self.action = action
        self.keyAt = keyAt
        self.sessionStart = sessionStart
    }

    /// Whether this wait was for that tighten. To the second: the file keeps whole seconds (ISO
    /// 8601), the tighten in memory keeps fractions.
    public func isFor(sessionStart other: Date?) -> Bool {
        switch (sessionStart, other) {
        case (nil, nil): return true
        case let (mine?, theirs?): return abs(mine.timeIntervalSince(theirs)) < 1
        default: return false
        }
    }

    public var readyAt: Date { keyAt.addingTimeInterval(Self.wait) }
    public var lapsesAt: Date { readyAt.addingTimeInterval(Self.finishWithin) }

    /// A key time in the future (the clock moved back) isn't trusted: it lapses, so the wait can't be
    /// skipped or stretched by changing the time.
    public func phase(at now: Date) -> Phase {
        guard keyAt <= now else { return .expired }
        if now < readyAt { return .waiting(until: readyAt) }
        if now < lapsesAt { return .ready(until: lapsesAt) }
        return .expired
    }
}

/// The waits in force, at most one per action. Missing or unreadable means none: the key is asked
/// for again, which only ever adds friction.
public struct LoosenCooldowns: Codable, Equatable, Sendable {
    public static let fileName = "loosen-cooldown.json"
    public private(set) var entries: [LoosenCooldown]

    public init(entries: [LoosenCooldown] = []) { self.entries = entries }

    public func entry(for action: LoosenCooldown.Action) -> LoosenCooldown? { entries.first { $0.action == action } }

    public mutating func start(_ entry: LoosenCooldown) {
        entries.removeAll { $0.action == entry.action }
        entries.append(entry)
    }

    public mutating func remove(_ action: LoosenCooldown.Action) { entries.removeAll { $0.action == action } }

    public static func decode(_ data: Data) throws -> LoosenCooldowns {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(LoosenCooldowns.self, from: data)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}

/// A short, key-gated window for installing an app while the lock-down blocks installs
/// (`LockdownState.blockAppInstalls`; build 4). The same shape as `AppDeletionWindow`: the app lifts
/// the lock-down store's block for `length`, a monitor wake at the end puts it back, and every
/// writer asks `deniesInstall` first. Only the lock-down store is lifted: a tighten or strict hours
/// keeps installs blocked in its own store, and iOS takes the most restrictive value, so the window
/// never opens installs during one. Fail closed: a missing or unreadable file, or a window ending
/// further than `length` from now, blocks.
public struct AppInstallWindow: Codable, Equatable, Sendable {
    public static let fileName = "app-install-window.json"
    public static let length: TimeInterval = 2 * 60
    public static let activity = "still.app-install"
    public static let backupActivity = "still.app-install.backup"

    public var openUntil: Date
    /// Set once the lock-down store's block has been put back.
    public var restored: Bool

    public init(openUntil: Date, restored: Bool = false) {
        self.openUntil = openUntil
        self.restored = restored
    }

    public static func opening(at now: Date) -> AppInstallWindow { AppInstallWindow(openUntil: now.addingTimeInterval(length)) }

    public func isOpen(at now: Date) -> Bool {
        !restored && now < openUntil && openUntil.timeIntervalSince(now) <= Self.length
    }

    /// Ended, and the block not yet put back.
    public func isDue(at now: Date) -> Bool { !restored && !isOpen(at: now) }

    public func closed() -> AppInstallWindow { AppInstallWindow(openUntil: openUntil, restored: true) }

    /// What the lock-down store's `denyAppInstallation` should hold: true while locked with the
    /// option on, unless the window is open now; nil otherwise. A window file that can't be read
    /// counts as closed.
    public static func deniesInstall(locked: Bool, blockAppInstalls: Bool, windowData: Data?, now: Date) -> Bool {
        guard locked, blockAppInstalls else { return false }
        guard let windowData, let window = try? decode(windowData) else { return true }
        return !window.isOpen(at: now)
    }

    /// ISO 8601, as `AppDeletionWindow`.
    public static func decode(_ data: Data) throws -> AppInstallWindow {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AppInstallWindow.self, from: data)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}
