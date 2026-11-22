import Foundation

// The protection check (docs/PRODUCT-ROADMAP.md, F3): every way round OpenBrick that this build
// can see, whether each one is closed, and what closes it. Pure, so every state is tested here;
// the app only gathers the snapshot and lays the items out.
//
// It fails closed. Anything that can't be read is "can't check", and that never counts as closed.
// There is no score: just "7 of 8 gaps closed".

/// What the app read, at one moment. A nil part means this build doesn't have that route at all,
/// so its items are left out; a part that is present but couldn't be read is `.unreadable`.
public struct ProtectionCheckInput: Equatable, Sendable {
    /// Screen Time: the lock-down and what the ManagedSettings store holds. Nil on a build without
    /// Screen Time (the Mac).
    public var screenTime: ScreenTime?
    public var passcode: Passcode?
    public var key: Key
    /// Extension point for the spare key (roadmap F2, built elsewhere). Nil until that model
    /// exists, and the item is left out.
    public var spareKey: Key?
    /// The bundled website list's state. Nil when this build has no URL filter.
    public var websiteList: URLDatasetFreshness?
    /// The URL filter extension. Nil when this build has no URL filter.
    public var urlFilter: URLFilter?
    /// The media filter settings, for the Desktop checkpoint item.
    public var mediaFilter: MediaFilterSettings
    /// The last Desktop PC probe saved in the App Group, for the Desktop checkpoint item. Display only.
    public var checkpointProbe: StoredCheckpointProbe
    public var now: Date

    public init(screenTime: ScreenTime? = nil, passcode: Passcode? = nil, key: Key = .notPaired, spareKey: Key? = nil,
                websiteList: URLDatasetFreshness? = nil, urlFilter: URLFilter? = nil,
                mediaFilter: MediaFilterSettings = MediaFilterSettings(), checkpointProbe: StoredCheckpointProbe = .none,
                now: Date = Date()) {
        self.checkpointProbe = checkpointProbe
        self.screenTime = screenTime
        self.passcode = passcode
        self.key = key
        self.spareKey = spareKey
        self.websiteList = websiteList
        self.urlFilter = urlFilter
        self.mediaFilter = mediaFilter
        self.now = now
    }

    public struct ScreenTime: Equatable, Sendable {
        /// FamilyControls authorization. Nil when it can't be told.
        public var approved: Bool?
        /// The saved lock-down. Nil when the file exists but can't be read. A missing file is a
        /// default `LockdownState()`: nothing set up.
        public var lockdown: LockdownState?
        /// What the ManagedSettings store actually holds. Nil when it can't be read.
        public var applied: Applied?

        public init(approved: Bool?, lockdown: LockdownState?, applied: Applied?) {
            self.approved = approved
            self.lockdown = lockdown
            self.applied = applied
        }
    }

    public struct Applied: Equatable, Sendable {
        public var adultWebFilter: Bool
        public var denyAppRemoval: Bool
        public var automaticDateAndTime: Bool
        /// Whether every media app chosen for the gate is in the store's shield right now. Nil when
        /// it can't be told (no readable selection). Only read when the gate says they're locked.
        public var mediaAppsShielded: Bool?
        /// A key-opened window for deleting apps is open now (AppDeletionWindow), which is why
        /// `denyAppRemoval` is off.
        public var appDeletionWindowOpen: Bool

        public init(adultWebFilter: Bool, denyAppRemoval: Bool, automaticDateAndTime: Bool, mediaAppsShielded: Bool? = nil,
                    appDeletionWindowOpen: Bool = false) {
            self.adultWebFilter = adultWebFilter
            self.denyAppRemoval = denyAppRemoval
            self.automaticDateAndTime = automaticDateAndTime
            self.mediaAppsShielded = mediaAppsShielded
            self.appDeletionWindowOpen = appDeletionWindowOpen
        }
    }

    /// The Screen Time passcode vault, from `ScreenTimePasscodeVault.Phase`.
    public enum Passcode: Equatable, Sendable {
        case unreadable
        case empty
        /// A first code was made and is showing, but hasn't been confirmed as typed into Settings.
        case shownNotConfirmed
        case kept
    }

    public enum Key: Equatable, Sendable { case paired, notPaired, unreadable }

    public enum URLFilter: Equatable, Sendable { case turnedOn, off, unreadable }
}

public enum ProtectionCheck {
    public enum ItemID: String, CaseIterable, Sendable {
        case websiteFilter, appDeletion, passcode, automaticTime, mediaApps, key, spareKey, websiteList, checkpoint, urlFilter
    }

    public enum State: Equatable, Sendable {
        case closed
        /// Closed now, but needs doing something soon (a website list near its end date).
        case closedForNow
        case open
        /// Couldn't be read. Never counted as closed.
        case cantCheck

        public var countsAsClosed: Bool { self == .closed || self == .closedForNow }

        /// The brand status tokens: `on`, `attention`, `off`.
        public var tone: MediaProtectionTone {
            switch self {
            case .closed: return .on
            case .closedForNow, .cantCheck: return .attention
            case .open: return .off
            }
        }

        public var label: String {
            switch self {
            case .closed: return "closed"
            case .closedForNow: return "closed for now"
            case .open: return "open"
            case .cantCheck: return "can’t check"
            }
        }

        fileprivate var rank: Int {
            switch self {
            case .open: return 0
            case .cantCheck: return 1
            case .closedForNow: return 2
            case .closed: return 3
            }
        }
    }

    /// Where the fix is. Every one opens an existing screen, apart from `updateApp`, which has
    /// steps in the item's detail and nothing to tap. None of them loosens anything.
    public enum Fix: Hashable, Sendable {
        case lockdown, passcode, key, spareKey, mediaSettings, urlFilter, updateApp
        /// Protection is on and Screen Time is allowed, but the store is missing what the saved
        /// lock-down asks for. Putting it back is tightening, so it's free: no key, no settings.
        case reapply

        /// The tap's title, or nil when the fix is steps only.
        public var title: String? {
            switch self {
            case .lockdown: return "fix"
            case .passcode: return "make one"
            case .key: return "pair"
            case .spareKey: return "add"
            case .mediaSettings: return "fix"
            case .urlFilter: return "fix"
            case .updateApp: return nil
            case .reapply: return "re-apply"
            }
        }
    }

    public struct Item: Equatable, Sendable, Identifiable {
        public let id: ItemID
        public let state: State
        public let title: String
        public let detail: String
        /// Nil once the gap is closed.
        public let fix: Fix?
    }

    public struct Result: Equatable, Sendable {
        /// Open gaps first, then the ones that can't be checked, then closed for now, then closed.
        public let items: [Item]
        public var closedCount: Int { items.filter(\.state.countsAsClosed).count }
        /// "7 of 8 gaps closed."
        public var summary: String {
            "\(closedCount) of \(items.count) \(items.count == 1 ? "gap" : "gaps") closed"
        }
    }

    public static func evaluate(_ input: ProtectionCheckInput) -> Result {
        var items: [Item] = []
        if let screenTime = input.screenTime {
            items.append(lockdownSetting(.websiteFilter, screenTime, applied: \.adultWebFilter, wanted: { $0.limitAdultWebsites },
                closed: "Apple’s adult website filter is on in Safari and in-app browsers.",
                notWanted: "protection is on without Apple’s adult website filter. adding it is free: switch it on in protection."))
            if screenTime.approved == true, screenTime.lockdown?.locked == true, screenTime.applied?.appDeletionWindowOpen == true {
                // Open on purpose, for at most 2 minutes. Said plainly, with nothing to fix.
                items.append(item(.appDeletion, .open, "apps can be deleted for up to 2 minutes, because you used your key. then deleting is blocked again.", fix: nil))
            } else {
                items.append(lockdownSetting(.appDeletion, screenTime, applied: \.denyAppRemoval, wanted: { _ in true },
                    closed: "apps can’t be deleted while protection is on, openbrick included. your key lets you delete one."))
            }
        }
        if let passcode = input.passcode { items.append(passcodeItem(passcode)) }
        if let screenTime = input.screenTime {
            items.append(lockdownSetting(.automaticTime, screenTime, applied: \.automaticDateAndTime, wanted: { _ in true },
                closed: "the date and time stay automatic, so a check’s time can’t be moved."))
            items.append(mediaAppsItem(screenTime, now: input.now))
        }
        items.append(keyItem(.key, input.key))
        if let spare = input.spareKey { items.append(keyItem(.spareKey, spare)) }
        if let list = input.websiteList { items.append(websiteListItem(list)) }
        // Same test as `MediaProcessingLocation.savedLocation(in:) == .desktop`, kept local so this
        // file stays Foundation-only for scripts/test-portable-core.sh.
        if input.mediaFilter.backends == [.checkpoint] {
            items.append(checkpointItem(input))
        }
        if let filter = input.urlFilter { items.append(urlFilterItem(filter)) }
        let ordered = items.enumerated().sorted { ($0.element.state.rank, $0.offset) < ($1.element.state.rank, $1.offset) }.map(\.element)
        return Result(items: ordered)
    }

    public static func title(_ id: ItemID) -> String {
        switch id {
        case .websiteFilter: return "adult websites"
        case .appDeletion: return "app deletion"
        case .passcode: return "Screen Time passcode"
        case .automaticTime: return "automatic date and time"
        case .mediaApps: return "X and Instagram"
        case .key: return "key"
        case .spareKey: return "spare key"
        case .websiteList: return "website list"
        case .checkpoint: return "desktop checkpoint"
        case .urlFilter: return "URL filter"
        }
    }

    // MARK: Items

    private static func item(_ id: ItemID, _ state: State, _ detail: String, fix: Fix?) -> Item {
        Item(id: id, state: state, title: title(id), detail: detail, fix: state == .closed ? nil : fix)
    }

    /// The gaps the lock-down closes. Each needs Screen Time access, the lock-down on, and the
    /// setting really in the ManagedSettings store, not just saved.
    private static func lockdownSetting(_ id: ItemID, _ screenTime: ProtectionCheckInput.ScreenTime,
                                        applied: KeyPath<ProtectionCheckInput.Applied, Bool>, wanted: (LockdownState) -> Bool,
                                        closed: String, notWanted: String = "") -> Item {
        if let gap = screenTimeGap(id, screenTime) { return gap }
        guard let lockdown = screenTime.lockdown else { return cantRead(id) }
        guard lockdown.locked else {
            return item(id, .open, "protection is off. this comes on with it.", fix: .lockdown)
        }
        guard wanted(lockdown) else { return item(id, .open, notWanted, fix: .lockdown) }
        guard let store = screenTime.applied else {
            return item(id, .cantCheck, "Screen Time’s settings can’t be read right now.", fix: .lockdown)
        }
        guard store[keyPath: applied] else {
            return item(id, .open, "protection is on, but Screen Time doesn’t have this set. re-applying it is free.", fix: .reapply)
        }
        return item(id, .closed, closed, fix: nil)
    }

    private static func screenTimeGap(_ id: ItemID, _ screenTime: ProtectionCheckInput.ScreenTime) -> Item? {
        switch screenTime.approved {
        case nil: return item(id, .cantCheck, "openbrick can’t tell if Screen Time access is allowed.", fix: .lockdown)
        case false?: return item(id, .open, "Screen Time access isn’t allowed, so protection can’t do this.", fix: .lockdown)
        case true?: return nil
        }
    }

    private static func cantRead(_ id: ItemID) -> Item {
        item(id, .cantCheck, "protection’s settings can’t be read.", fix: .lockdown)
    }

    private static func passcodeItem(_ passcode: ProtectionCheckInput.Passcode) -> Item {
        switch passcode {
        case .kept:
            return item(.passcode, .closed, "openbrick keeps your Screen Time passcode, and only your key shows it. it can’t check that Settings has the same one.", fix: nil)
        case .shownNotConfirmed:
            return item(.passcode, .open, "type the new passcode into Settings, then choose I’ve set it in Settings.", fix: .passcode)
        case .empty:
            return item(.passcode, .open, "openbrick doesn’t keep a Screen Time passcode. make one, then type it into Settings.", fix: .passcode)
        case .unreadable:
            return item(.passcode, .cantCheck, "the Keychain can’t be read right now.", fix: .passcode)
        }
    }

    private static func mediaAppsItem(_ screenTime: ProtectionCheckInput.ScreenTime, now: Date) -> Item {
        let id = ItemID.mediaApps
        if let gap = screenTimeGap(id, screenTime) { return gap }
        guard let lockdown = screenTime.lockdown else { return cantRead(id) }
        switch MediaAppGate.decide(lockdown, now: now) {
        case .open:
            return item(id, .closed, "covered. your media filter passed a check in the last \(MediaAppGate.freshForWords).", fix: nil)
        case .shield:
            // Locked in the saved state isn't enough: the store has to be shielding them now.
            guard let shielded = screenTime.applied?.mediaAppsShielded else {
                return item(id, .cantCheck, "Screen Time’s settings can’t be read right now.", fix: .lockdown)
            }
            guard shielded else {
                return item(id, .open, "they should be locked, but Screen Time isn’t shielding them right now. re-applying it is free.", fix: .reapply)
            }
            return item(id, .closed, "locked until your media filter passes a check.", fix: nil)
        case .inactive:
            if !lockdown.locked { return item(id, .open, "protection is off, so they aren’t locked.", fix: .lockdown) }
            if !lockdown.mediaGateEnabled { return item(id, .open, "the media app lock is off. turning it on is free.", fix: .lockdown) }
            return item(id, .open, "they aren’t chosen for the media app lock. adding them is free.", fix: .lockdown)
        }
    }

    private static func keyItem(_ id: ItemID, _ key: ProtectionCheckInput.Key) -> Item {
        let spare = id == .spareKey
        switch key {
        case .paired:
            return item(id, .closed, spare ? "a spare key is paired." : "your key is paired.", fix: nil)
        case .notPaired:
            return item(id, .open, spare
                        ? "no spare key is paired. keep one somewhere else in case the first is lost."
                        : "no key is paired. turning protection off needs one, so pair it first.",
                        fix: spare ? .spareKey : .key)
        case .unreadable:
            return item(id, .cantCheck, "the Keychain can’t be read right now.", fix: spare ? .spareKey : .key)
        }
    }

    private static func websiteListItem(_ list: URLDatasetFreshness) -> Item {
        let id = ItemID.websiteList
        switch list {
        case .current: return item(id, .closed, "the website list in this version is in date.", fix: nil)
        case .ageing: return item(id, .closedForNow, list.message ?? "", fix: .updateApp)
        case .expired: return item(id, .open, list.message ?? "", fix: .updateApp)
        case .unknown: return item(id, .cantCheck, "the website list’s date can’t be read. update openbrick.", fix: .updateApp)
        }
    }

    /// Only a passing Desktop PC probe from this phone counts, within the same window the media
    /// app lock uses (`MediaAppGate.freshFor`). The probe is saved by Settings' desktop check
    /// (`CheckpointProbeRecord`); this reads it for display and never decides the media app lock.
    private static func checkpointItem(_ input: ProtectionCheckInput) -> Item {
        let id = ItemID.checkpoint
        guard input.mediaFilter.enabled else {
            return item(id, .open, "desktop PC is chosen, but the media filter is off.", fix: .mediaSettings)
        }
        if let until = input.mediaFilter.pausedUntil, until > input.now {
            return item(id, .open, "the media filter is paused.", fix: .mediaSettings)
        }
        let record: CheckpointProbeRecord
        switch input.checkpointProbe {
        case .none:
            return item(id, .open, "the checkpoint hasn’t been checked yet. check it in settings.", fix: .mediaSettings)
        case .unreadable:
            return item(id, .cantCheck, "the last check’s result can’t be read.", fix: .mediaSettings)
        case .saved(let saved):
            record = saved
        }
        guard let result = record.result else {
            return item(id, .cantCheck, "the last check’s result can’t be read.", fix: .mediaSettings)
        }
        guard record.at <= input.now.addingTimeInterval(MediaAppGate.futureTolerance) else {
            return item(id, .cantCheck, "the last check has a time in the future.", fix: .mediaSettings)
        }
        guard result.isReady else {
            return item(id, .open, "last check: \(result.summary)", fix: .mediaSettings)
        }
        guard input.now < record.at.addingTimeInterval(MediaAppGate.freshFor) else {
            return item(id, .open, "the last check passed, but it’s more than \(MediaAppGate.freshForWords) old. check again in settings.", fix: .mediaSettings)
        }
        return item(id, .closed, "your PC’s checkpoint answered this phone in the last \(MediaAppGate.freshForWords). that checks the route, not filtering inside the X app.", fix: nil)
    }

    private static func urlFilterItem(_ filter: ProtectionCheckInput.URLFilter) -> Item {
        let id = ItemID.urlFilter
        switch filter {
        case .turnedOn:
            return item(id, .closed, "openbrick’s URL filter is turned on. its own check, in website filtering, shows whether it’s running.", fix: nil)
        case .off:
            return item(id, .open, "openbrick’s URL filter is off.", fix: .urlFilter)
        case .unreadable:
            return item(id, .cantCheck, "the filter’s settings can’t be read right now.", fix: .urlFilter)
        }
    }
}
