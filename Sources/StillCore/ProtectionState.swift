import Foundation

// The protection state read model: what's on, until when, and how strict. The lock engine (W2) owns it; the Lock
// Screen widget, StandBy and the Live Activity (W3) only read it.
//
// It's built from the same App Group files the app and the DeviceActivity monitor use
// (lockdown.json, tighten.json, app-deletion-window.json) and from the same decision the monitor
// applies (`TightenPlan.decide`), so a widget can't say something different from what the shields do.
// Foundation-only and pure, so every state is tested on Linux.
//
// It describes. It never decides a shield, and nothing reads it to loosen anything.

public struct ProtectionState: Codable, Equatable, Hashable, Sendable {
    /// Roughly how much is shielded right now, for display: a rank, not a coverage order. The sets
    /// shield different things (the browsers set doesn't shield X; all but essentials doesn't block
    /// the web inside the apps left open), so when two layers are on, `max` names the one ranked
    /// higher and the other is still in `tighten` or `strict`.
    ///
    /// Stored by name, so a level added later between two others doesn't change what saved states
    /// mean; `rank` orders them.
    public enum Strictness: String, Codable, Comparable, CaseIterable, Sendable {
        /// No apps are shielded. Strict hours may still be set (`strictHoursSet`), which keeps deleting
        /// apps blocked and the clock automatic all day.
        case off
        /// The lock-down: the chosen apps, the adult website filter, no deleting, automatic time.
        case locked
        /// The X and Instagram set (a tighten or strict hours).
        case media
        /// The browsers set: every website, and the other browsers picked.
        case browsers
        /// Every app but the ones left open.
        case allApps
        /// Every app but the ones left open, every website, and Siri.
        case callsOnly

        /// The order, for comparing. Not stored.
        public var rank: Int {
            switch self {
            case .off: return 0
            case .locked: return 1
            case .media: return 2
            case .browsers: return 3
            case .allApps: return 4
            case .callsOnly: return 5
            }
        }

        public static func < (a: Strictness, b: Strictness) -> Bool { a.rank < b.rank }

        /// The step a tighten or strict-hours set stands for.
        public init(_ preset: TightenPreset) {
            switch preset {
            case .media: self = .media
            case .browsers: self = .browsers
            case .allApps: self = .allApps
            case .callsOnly: self = .callsOnly
            }
        }
    }

    /// Something a widget should say instead of, or as well as, the state.
    public enum Attention: String, Codable, Hashable, Sendable {
        /// The lock-down is saved as on, but Screen Time access was withdrawn, so iOS dropped every
        /// shield. The state is `off`.
        case screenTimeOff
        /// A file couldn't be read. The shields stay as they were (fail closed), but this model can't
        /// say what they are, so it says so rather than guessing low.
        case cantRead
    }

    /// One layer on top of the lock-down that ends by itself: a tighten, or this window of strict hours.
    public struct Window: Codable, Equatable, Hashable, Sendable {
        public var set: TightenPreset
        /// Nil for strict hours that never go off: on since before now, with no fixed start.
        public var startedAt: Date?
        /// Nil for strict hours that never go off (a gap of `TightenPlan.earlyStartMinutes` or less
        /// between end and start). A tighten always has one.
        public var endsAt: Date?

        public init(set: TightenPreset, startedAt: Date?, endsAt: Date?) {
            self.set = set
            self.startedAt = startedAt
            self.endsAt = endsAt
        }

        public var strictness: Strictness { Strictness(set) }
        public var ends: Bool { endsAt != nil }
    }

    /// A widget timeline entry: the state from `date` on.
    public struct Entry: Codable, Equatable, Hashable, Sendable {
        public var date: Date
        public var state: ProtectionState

        public init(date: Date, state: ProtectionState) {
            self.date = date
            self.state = state
        }
    }

    /// The highest-ranked thing in force now. With `attention == .cantRead` it's a floor: the part
    /// that couldn't be read may be shielding more.
    public var strictness: Strictness
    /// The lock-down is on (saved as on, and Screen Time access isn't known to be withdrawn). False
    /// also when lockdown.json can't be read; `attention` then says `.cantRead`.
    public var lockdownOn: Bool
    /// Valid strict hours are saved, whether or not they're in force now. While they are, deleting
    /// apps stays blocked and the clock automatic all day (`TightenPlan.guardOn`).
    public var strictHoursSet: Bool
    /// A running Tighten now.
    public var tighten: Window?
    /// Strict hours in force now, as `TightenPlan.decide` applies them: from up to
    /// `TightenPlan.earlyStartMinutes` before the window's start. The real shields follow at the
    /// monitor's start wake, unless the app runs inside that early start, and an end wake may take
    /// them off up to `TightenPlan.endToleranceMinutes` early. Its `endsAt` is the minute `decide`
    /// turns them off, or nil when the gap before the next start is too short for them ever to go
    /// off (`startedAt` is nil then too).
    public var strict: Window?
    /// `strict` is in force by `decide`'s early start, before its `startedAt`: the shields usually
    /// come on at `startedAt`, so `headline` says "strict from" until then.
    public var strictComingOn: Bool
    /// When strict hours next come on, while they're set but not in force. Usually the start on the
    /// clock (22:00). When a repeated hour (the clocks going back) brings them back before tonight's
    /// start, it's instead the first minute `decide` puts them back in force, early start included.
    public var nextStrictStart: Date?
    /// A key-opened window for deleting apps is open until then.
    public var appDeletionOpenUntil: Date?
    public var attention: Attention?
    /// When the leading window ends. Another layer may carry on past it (a tighten handing over to
    /// strict hours, say); `nextChange` is exact. Nil while nothing but the lock-down is on, or while
    /// strict hours never go off.
    public var until: Date?
    /// The next moment this model would read differently: a window ending, strict hours coming on, the
    /// deletion window closing. Widgets put a timeline entry here. Nil when nothing is due.
    public var nextChange: Date?

    public init(strictness: Strictness = .off, lockdownOn: Bool = false, strictHoursSet: Bool = false, tighten: Window? = nil,
                strict: Window? = nil, strictComingOn: Bool = false, nextStrictStart: Date? = nil,
                appDeletionOpenUntil: Date? = nil, attention: Attention? = nil, until: Date? = nil, nextChange: Date? = nil) {
        self.strictness = strictness
        self.lockdownOn = lockdownOn
        self.strictHoursSet = strictHoursSet
        self.tighten = tighten
        self.strict = strict
        self.strictComingOn = strictComingOn
        self.nextStrictStart = nextStrictStart
        self.appDeletionOpenUntil = appDeletionOpenUntil
        self.attention = attention
        self.until = until
        self.nextChange = nextChange
    }

    // Every stored property must be listed here, or encoding drops it without an error.
    private enum CodingKeys: String, CodingKey {
        case strictness, lockdownOn, strictHoursSet, tighten, strict, strictComingOn, nextStrictStart
        case appDeletionOpenUntil, attention, until, nextChange
    }

    /// Tolerant, so a state saved by another version (a Live Activity can outlive an app update)
    /// still decodes. Anything missing or not understood marks the state `.cantRead`, which reads as
    /// unknown and on, never as less protection than the shields give.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var unsure = false
        func field<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            guard c.contains(key) else { return nil }
            guard let value = try? c.decodeIfPresent(type, forKey: key) else {
                // Present but null is fine for optionals; present but not understood isn't.
                if (try? c.decodeNil(forKey: key)) != true { unsure = true }
                return nil
            }
            return value
        }
        func required<T: Decodable>(_ type: T.Type, _ key: CodingKeys, _ fallback: T) -> T {
            if let value = field(type, key) { return value }
            unsure = true
            return fallback
        }
        strictness = required(Strictness.self, .strictness, .off)
        lockdownOn = required(Bool.self, .lockdownOn, false)
        strictHoursSet = required(Bool.self, .strictHoursSet, false)
        tighten = field(Window.self, .tighten)
        strict = field(Window.self, .strict)
        strictComingOn = field(Bool.self, .strictComingOn) ?? false
        nextStrictStart = field(Date.self, .nextStrictStart)
        appDeletionOpenUntil = field(Date.self, .appDeletionOpenUntil)
        attention = field(Attention.self, .attention)
        until = field(Date.self, .until)
        nextChange = field(Date.self, .nextChange)
        if unsure && attention != .screenTimeOff { attention = .cantRead }
    }

    /// Whether every file could be read. When not, show the state as unknown, never as off or on.
    public var isKnown: Bool { attention != .cantRead }

    /// Whether anything is, or may be, on: something shielded, strict hours set (they block deleting
    /// all day), or a file that can't be read (fail closed).
    public var isOn: Bool { strictness > .off || strictHoursSet || !isKnown }

    /// The window that sets `strictness` and ends last, for "strict until 6:00 am" or "tightened
    /// until 11:30 pm". While strict hours are only coming on (`strictComingOn`), a tighten of the
    /// same rank leads instead, because it's already shielding. Nil when only the lock-down (or
    /// nothing) is on.
    public var leadingWindow: Window? {
        let candidates = [strict, tighten].compactMap { $0 }.filter { $0.strictness == strictness }
        if strictComingOn, let tighten, candidates.contains(tighten) { return tighten }
        // No end sorts after every end.
        return candidates.max { a, b in
            guard let aEnd = a.endsAt else { return false }
            guard let bEnd = b.endsAt else { return true }
            return aEnd < bEnd
        }
    }

    /// One short line for a widget or a Live Activity, in the app's voice. `time` formats a clock time
    /// the way the phone does (12 or 24 hours). Screens may use their own words; this is a default.
    public func headline(time: (Date) -> String) -> String {
        if attention == .screenTimeOff { return "Screen Time is off." }
        if !isKnown { return "can’t read what’s on." }
        if let window = leadingWindow {
            if window == strict {
                // A tighten already shielding says so before strict hours that are only coming on.
                if strictComingOn, let tighten, let end = tighten.endsAt { return "tightened until \(time(end))." }
                if strictComingOn, let start = window.startedAt { return "strict from \(time(start))." }
                if let end = window.endsAt { return "strict until \(time(end))." }
                return "strict all day."
            }
            if let end = window.endsAt { return "tightened until \(time(end))." }
            return "tightened."
        }
        if lockdownOn { return "all locked." }
        if let start = nextStrictStart { return "strict from \(time(start))." }
        return "protection is off."
    }

    /// The set's name, for the line under the headline. Nil when no tighten or strict hours are on.
    public var setName: String? {
        guard let set = leadingWindow?.set else { return nil }
        switch set {
        case .media: return "X and Instagram"
        case .browsers: return "browsers"
        case .allApps: return "all but essentials"
        case .callsOnly: return "calls only"
        }
    }
}

/// What came back from one App Group file.
public enum ProtectionFile<Contents: Equatable & Sendable>: Equatable, Sendable {
    /// No file: that part was never set up.
    case missing
    /// The file is there but can't be decoded.
    case unreadable
    case contents(Contents)
}

public enum ProtectionStateModel {
    /// Build the state from what was read. `screenTimeAllowed` is the FamilyControls authorization
    /// when the caller can read it, nil when it can't (a widget may not be able to): nil trusts the
    /// files, false means iOS dropped every shield.
    public static func resolve(lockdown: ProtectionFile<LockdownState>, tighten: ProtectionFile<TightenFile>,
                               appDeletion: AppDeletionWindow? = nil, screenTimeAllowed: Bool?,
                               now: Date, calendar: Calendar) -> ProtectionState {
        var state = ProtectionState()
        var cantRead = false

        let savedLocked: Bool
        switch lockdown {
        case .missing: savedLocked = false
        case .unreadable: savedLocked = false; cantRead = true
        case .contents(let saved): savedLocked = saved.locked
        }

        // Without Screen Time access iOS applies none of OpenBrick's stores. A file that can't be read
        // might have had something on, so it says the same.
        if screenTimeAllowed == false {
            if savedLocked || cantRead || tighten == .unreadable || tightenSaysOn(tighten, now: now, calendar: calendar) {
                state.attention = .screenTimeOff
            }
            // Still step the timeline when a tighten ends or strict hours turn, so `.screenTimeOff`
            // comes and goes with them.
            if case .contents(let file) = tighten {
                var changes: [Date] = []
                let plan = TightenPlan.decide(file, now: now, calendar: calendar)
                if plan.tighten != nil, let session = file.session { changes.append(session.endsAt) }
                if let strict = file.strict, strict.isValid, let change = nextStrictChange(strict, after: now, calendar: calendar) {
                    changes.append(change)
                }
                state.nextChange = changes.filter { $0 > now }.min()
            }
            return state
        }

        state.lockdownOn = savedLocked
        var strictness: ProtectionState.Strictness = savedLocked ? .locked : .off
        var changes: [Date] = []

        switch tighten {
        case .missing: break
        case .unreadable: cantRead = true
        case .contents(let file):
            let plan = TightenPlan.decide(file, now: now, calendar: calendar)
            // A tighten that shields nothing (only a hand-edited file) doesn't count.
            if plan.tighten != nil, let session = file.session, !session.scope.isEmpty {
                let window = ProtectionState.Window(set: session.scope.label, startedAt: session.startedAt, endsAt: session.endsAt)
                state.tighten = window
                strictness = max(strictness, window.strictness)
                changes.append(session.endsAt)
            }
            if let strict = file.strict, strict.isValid {
                state.strictHoursSet = true
                // The exact minute `decide` changes its answer, early start and clock changes included.
                let change = nextStrictChange(strict, after: now, calendar: calendar)
                if let scope = plan.strict {
                    var window = strictWindow(strict, set: scope.label, now: now, calendar: calendar)
                    if let change {
                        window.endsAt = change
                    } else {
                        // Never goes off: a wall-clock start would move each day with nothing to say so.
                        window.startedAt = nil
                        window.endsAt = nil
                    }
                    if let start = window.startedAt, start > now {
                        // The early start: the shields usually follow at the start wake.
                        state.strictComingOn = true
                        changes.append(start)
                    }
                    state.strict = window
                    strictness = max(strictness, window.strictness)
                } else {
                    let wallStart = nextDate(minute: strict.startMinute, after: now, calendar: calendar)
                    let early = wallStart?.addingTimeInterval(-Double(TightenPlan.earlyStartMinutes * 60))
                    // A repeated hour can bring them back before tonight's early start.
                    if let change, early.map({ change < $0 }) ?? true { state.nextStrictStart = change } else { state.nextStrictStart = wallStart }
                }
                if let change { changes.append(change) }
            }
        }

        if let window = appDeletion, window.isOpen(at: now) {
            state.appDeletionOpenUntil = window.openUntil
            changes.append(window.openUntil)
        }

        state.strictness = strictness
        state.until = state.leadingWindow?.endsAt
        state.nextChange = changes.filter { $0 > now }.min()
        if cantRead { state.attention = .cantRead }
        return state
    }

    /// Read the files from the App Group folder and resolve. A widget or the app calls this.
    /// Read-only: it never writes to the folder. With `screenTimeAllowed` nil (a widget can't ask
    /// iOS), the last check the app or the monitor recorded (`ScreenTimeAccessRecord`) stands in.
    public static func read(directory: URL, screenTimeAllowed: Bool?, now: Date = Date(),
                            calendar: Calendar = .current) -> ProtectionState {
        let files = load(directory)
        return resolve(lockdown: files.lockdown, tighten: files.tighten, appDeletion: files.appDeletion,
                       screenTimeAllowed: screenTimeAllowed ?? files.screenTimeLastSeen, now: now, calendar: calendar)
    }

    /// `timeline(...)` from the App Group folder, reading each file once with the same loader as
    /// `read(directory:)`, so the two can't decode differently. Read-only. Its first entry is `read`.
    public static func timeline(directory: URL, screenTimeAllowed: Bool?, from now: Date = Date(),
                                horizon: TimeInterval = 24 * 60 * 60, limit: Int = 8,
                                calendar: Calendar = .current) -> [ProtectionState.Entry] {
        let files = load(directory)
        return timeline(lockdown: files.lockdown, tighten: files.tighten, appDeletion: files.appDeletion,
                        screenTimeAllowed: screenTimeAllowed ?? files.screenTimeLastSeen, from: now, horizon: horizon, limit: limit, calendar: calendar)
    }

    /// The one place the files are read and decoded. An unreadable deletion window counts as
    /// no window open, which is the closed state: deleting stays blocked.
    private static func load(_ directory: URL) -> (lockdown: ProtectionFile<LockdownState>, tighten: ProtectionFile<TightenFile>,
                                                   appDeletion: AppDeletionWindow?, screenTimeLastSeen: Bool?) {
        let lockdown: ProtectionFile<LockdownState> = file(directory.appendingPathComponent(LockdownState.fileName)) {
            // ScreenTimeLockdown.persist writes it with a plain JSONEncoder.
            try JSONDecoder().decode(LockdownState.self, from: $0)
        }
        let tighten: ProtectionFile<TightenFile> = file(directory.appendingPathComponent(TightenFile.fileName), decode: TightenFile.decode)
        let deletion: ProtectionFile<AppDeletionWindow> = file(directory.appendingPathComponent(AppDeletionWindow.fileName),
                                                              decode: AppDeletionWindow.decode)
        let access = ScreenTimeAccessRecord.lastSeen(
            fileData: try? Data(contentsOf: directory.appendingPathComponent(ScreenTimeAccessRecord.fileName)))
        if case .contents(let window) = deletion { return (lockdown, tighten, window, access) }
        return (lockdown, tighten, nil, access)
    }

    /// The times a widget timeline should hold, from `now` until `horizon`: now, then every change
    /// in between, each re-read from the same inputs. At most `limit` entries. Reload after the last
    /// entry's `nextChange`, or at the horizon when it has none.
    public static func timeline(lockdown: ProtectionFile<LockdownState>, tighten: ProtectionFile<TightenFile>,
                                appDeletion: AppDeletionWindow? = nil, screenTimeAllowed: Bool?, from now: Date,
                                horizon: TimeInterval = 24 * 60 * 60, limit: Int = 8,
                                calendar: Calendar) -> [ProtectionState.Entry] {
        var out: [ProtectionState.Entry] = []
        var at = now
        let end = now.addingTimeInterval(horizon)
        while out.count < limit {
            let state = resolve(lockdown: lockdown, tighten: tighten, appDeletion: appDeletion,
                                screenTimeAllowed: screenTimeAllowed, now: at, calendar: calendar)
            out.append(ProtectionState.Entry(date: at, state: state))
            guard let next = state.nextChange, next > at, next <= end else { break }
            at = next
        }
        return out
    }

    // MARK: Helpers

    /// Strict hours in force at this moment, read off the wall clock the way `TightenPlan.decide`
    /// reads it, through the same rule (`TightenPlan.strictInForce`).
    static func strictInForce(_ strict: StrictHours, at date: Date, calendar: Calendar) -> Bool {
        let offset = Double(calendar.timeZone.secondsFromGMT(for: date))
        let localMinutes = Int(((date.timeIntervalSince1970 + offset) / 60).rounded(.down))
        let minute = ((localMinutes % StrictHours.minutesPerDay) + StrictHours.minutesPerDay) % StrictHours.minutesPerDay
        return TightenPlan.strictInForce(strict, minuteOfDay: minute)
    }

    /// The first whole minute after `now` when strict hours go in or out of force. It steps through
    /// real minutes, so a skipped or repeated hour when the clocks change is followed exactly as the
    /// shields' rule sees it. Two days and an hour covers every case, including a window whose only
    /// off minutes fall in the skipped hour, so it stays on for two nights. It stops at the first
    /// change, so the usual cost is a few hundred steps.
    static func nextStrictChange(_ strict: StrictHours, after now: Date, calendar: Calendar) -> Date? {
        let zone = calendar.timeZone
        let current = strictInForce(strict, at: now, calendar: calendar)
        let firstMinute = (now.timeIntervalSince1970 / 60).rounded(.down) * 60 + 60
        // The offset only changes at a clock change, so look it up again only there.
        var offset = Double(zone.secondsFromGMT(for: Date(timeIntervalSince1970: firstMinute)))
        var nextTransition = zone.nextDaylightSavingTimeTransition(after: Date(timeIntervalSince1970: firstMinute))
        for step in 0...(2 * StrictHours.minutesPerDay + 60) {
            let date = Date(timeIntervalSince1970: firstMinute + Double(step * 60))
            if let transition = nextTransition, date >= transition {
                offset = Double(zone.secondsFromGMT(for: date))
                nextTransition = zone.nextDaylightSavingTimeTransition(after: date)
            }
            let localMinutes = Int(((date.timeIntervalSince1970 + offset) / 60).rounded(.down))
            let minute = ((localMinutes % StrictHours.minutesPerDay) + StrictHours.minutesPerDay) % StrictHours.minutesPerDay
            if TightenPlan.strictInForce(strict, minuteOfDay: minute) != current { return date }
        }
        return nil
    }

    private static func tightenSaysOn(_ tighten: ProtectionFile<TightenFile>, now: Date, calendar: Calendar) -> Bool {
        guard case .contents(let file) = tighten else { return false }
        let plan = TightenPlan.decide(file, now: now, calendar: calendar)
        return plan.tighten != nil || plan.strict != nil
    }

    /// The strict-hours window in force at `now`: from the latest start at or before it (or the start
    /// just ahead, when it came on early) to the next end after that start. The caller replaces the
    /// end with the minute `decide` turns them off.
    private static func strictWindow(_ strict: StrictHours, set: TightenPreset, now: Date, calendar: Calendar) -> ProtectionState.Window {
        let start: Date
        if strict.isActive(at: now, calendar: calendar) {
            start = previousDate(minute: strict.startMinute, atOrBefore: now, calendar: calendar) ?? now
        } else {
            start = nextDate(minute: strict.startMinute, after: now, calendar: calendar) ?? now
        }
        let end = nextDate(minute: strict.endMinute, after: max(start, now), calendar: calendar)
            ?? now.addingTimeInterval(Double(strict.durationMinutes * 60))
        return ProtectionState.Window(set: set, startedAt: start, endsAt: end)
    }

    private static func components(_ minute: Int) -> DateComponents {
        DateComponents(hour: minute / 60, minute: minute % 60, second: 0)
    }

    static func nextDate(minute: Int, after date: Date, calendar: Calendar) -> Date? {
        calendar.nextDate(after: date, matching: components(minute), matchingPolicy: .nextTime, direction: .forward)
    }

    static func previousDate(minute: Int, atOrBefore date: Date, calendar: Calendar) -> Date? {
        // `nextDate(after:)` is exclusive, so look from one second later to include `date` itself.
        calendar.nextDate(after: date.addingTimeInterval(1), matching: components(minute), matchingPolicy: .nextTime,
                          direction: .backward)
    }

    private static func file<T: Equatable & Sendable>(_ url: URL, decode: (Data) throws -> T) -> ProtectionFile<T> {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url), let value = try? decode(data) else { return .unreadable }
        return .contents(value)
    }
}
