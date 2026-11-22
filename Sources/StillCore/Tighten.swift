import Foundation

// F4: Tighten now and Strict hours (docs/PRODUCT-ROADMAP.md).
//
// The rule: tightening is never gated, and loosening always needs the physical key. Everything
// here is pure and Foundation-only, so the app and the DeviceActivity monitor make the same
// decisions and the rules are tested on Linux (scripts/test-portable-core.sh).
//
// Apps are named by the encoded form of their opaque Screen Time token (the app turns each
// `ApplicationToken` into a string and back). This module never looks inside them; it only
// compares them, which is all the loosening rules need.

/// The sets a person can choose. A preset only builds a `TightenScope`; the rules look at the scope.
public enum TightenPreset: String, Codable, CaseIterable, Sendable {
    /// The media apps chosen in the lock-down (X and Instagram).
    case media
    /// Every website in Safari and in-app browsers, plus the other browsers the person picked.
    case browsers
    /// Every app except the ones Apple always allows and the person's allow list.
    case allApps
    /// Every app except the allow list, every website, and Siri.
    case callsOnly
}

/// What a tighten or a strict-hours window shields. Built from a preset; compared and merged here.
public struct TightenScope: Codable, Equatable, Hashable, Sendable {
    /// Apps shielded by name, whatever `allApps` says.
    public var apps: Set<String>
    /// Shield every app and category except `allowed`.
    public var allApps: Bool
    /// Apps left open when `allApps` is on. Always empty when it's off.
    public var allowed: Set<String>
    /// Block every website in Safari and WebKit views, and shield all web domains.
    public var blockWeb: Bool
    /// Turn Siri off, so it can't read out web results.
    public var denySiri: Bool
    /// Websites blocked in Safari and WebKit views (Apple's `.auto` policy, which also turns on its
    /// adult filter). `blockWeb` blocks these and every other site.
    public var blockedDomains: Set<String>

    public init(apps: Set<String> = [], allApps: Bool = false, allowed: Set<String> = [], blockWeb: Bool = false, denySiri: Bool = false,
                blockedDomains: Set<String> = []) {
        self.apps = apps
        self.allApps = allApps
        self.allowed = allApps ? allowed : []
        self.blockWeb = blockWeb
        self.denySiri = denySiri
        self.blockedDomains = blockedDomains
    }

    private enum CodingKeys: String, CodingKey { case apps, allApps, allowed, blockWeb, denySiri, blockedDomains }

    /// Missing keys decode to "shields nothing more", so a file from another version still reads.
    /// Never add a key here that would make an old file decode as looser than it was written.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(apps: try c.decodeIfPresent(Set<String>.self, forKey: .apps) ?? [],
                  allApps: try c.decodeIfPresent(Bool.self, forKey: .allApps) ?? false,
                  allowed: try c.decodeIfPresent(Set<String>.self, forKey: .allowed) ?? [],
                  blockWeb: try c.decodeIfPresent(Bool.self, forKey: .blockWeb) ?? false,
                  denySiri: try c.decodeIfPresent(Bool.self, forKey: .denySiri) ?? false,
                  blockedDomains: try c.decodeIfPresent(Set<String>.self, forKey: .blockedDomains) ?? [])
    }

    /// The scope a preset stands for, from the person's current choices.
    public static func preset(_ preset: TightenPreset, mediaApps: Set<String>, browserApps: Set<String>,
                              allowed: Set<String>) -> TightenScope {
        switch preset {
        // X and Instagram's websites go with their apps, so a browser doesn't get round the set. With
        // no apps chosen the set stays empty, so the app still asks for them first.
        case .media: return mediaApps.isEmpty ? TightenScope() : TightenScope(apps: mediaApps, blockedDomains: Set(MediaWebDomains.hosts))
        case .browsers: return TightenScope(apps: browserApps, blockWeb: true)
        case .allApps: return TightenScope(allApps: true, allowed: allowed, blockedDomains: Set(MediaWebDomains.hosts))
        case .callsOnly: return TightenScope(allApps: true, allowed: allowed, blockWeb: true, denySiri: true)
        }
    }

    /// Whether this scope shields the app with this token. An app not named anywhere stands for
    /// "any other app", which only `allApps` shields.
    public func shields(app: String) -> Bool { apps.contains(app) || (allApps && !allowed.contains(app)) }

    /// Apps this scope leaves open although it shields every other app.
    public var openApps: Set<String> { allApps ? allowed.subtracting(apps) : [] }

    /// Shields nothing at all, so applying it would change nothing.
    public var isEmpty: Bool { apps.isEmpty && !allApps && !blockWeb && !denySiri && blockedDomains.isEmpty }

    /// Every set that shields something also stops new apps being installed while it's on
    /// (build 4), so a new browser, VPN or app with
    /// explicit media can't be added to get round it. Apple's `denyAppInstallation`: "whether to
    /// prevent the user from installing applications". It's tightening, so free, and it ends with
    /// the set. Not stored: an older file gets it too, which is only tighter.
    public var deniesAppInstallation: Bool { !isEmpty }

    /// True when everything `old` blocks, this blocks too: every app, the web and Siri.
    public func covers(_ old: TightenScope) -> Bool {
        if old.blockWeb && !blockWeb { return false }
        if old.denySiri && !denySiri { return false }
        // Blocking every site covers any list of sites.
        if !blockWeb && !old.blockedDomains.isSubset(of: blockedDomains) { return false }
        if old.allApps {
            // The old scope blocks every unnamed app, so the new one must too, and may leave open
            // only apps the old one also left open.
            return allApps && openApps.isSubset(of: old.openApps)
        }
        return old.apps.allSatisfy(shields(app:))
    }

    /// The smallest scope that covers both. Adding a set to a running tighten uses this, so it
    /// can only ever add.
    public func merged(with other: TightenScope) -> TightenScope {
        let allowed: Set<String>
        switch (allApps, other.allApps) {
        case (true, true): allowed = self.allowed.intersection(other.allowed)
        case (true, false): allowed = self.allowed
        case (false, true): allowed = other.allowed
        case (false, false): allowed = []
        }
        return TightenScope(apps: apps.union(other.apps), allApps: allApps || other.allApps, allowed: allowed,
                            blockWeb: blockWeb || other.blockWeb, denySiri: denySiri || other.denySiri,
                            blockedDomains: blockedDomains.union(other.blockedDomains))
    }

    /// The preset that best names this scope, for a one-word label.
    public var label: TightenPreset {
        if allApps { return blockWeb ? .callsOnly : .allApps }
        return blockWeb ? .browsers : .media
    }
}

/// One running tighten: what it shields and when it ends.
public struct TightenSession: Codable, Equatable, Sendable {
    public var scope: TightenScope
    public var startedAt: Date
    public var endsAt: Date

    public init(scope: TightenScope, startedAt: Date, endsAt: Date) {
        self.scope = scope
        self.startedAt = startedAt
        self.endsAt = endsAt
    }

    /// Active until it ends. A clock that went backwards keeps it on rather than off.
    public func isActive(at now: Date) -> Bool { now < endsAt }
}

/// The lengths offered for Tighten now.
public enum TightenLength: String, Codable, CaseIterable, Sendable {
    case oneHour, fourHours, untilMorning
    /// The hour "until morning" ends at, on the wall clock.
    public static let morningHour = 6
}

/// Build 8, the night tag: any NFC sticker, through a Shortcuts
/// NFC automation that runs OpenBrick's "start tonight's set" action (StartNightIntent), starts
/// tonight's set until morning with one tap, no key. It can only tighten. No URL is involved, so the
/// app's one link handler stays the key's, which refuses an opened link.
public enum NightTag {
    /// Tonight's set: the strict-hours set when strict hours are saved, otherwise all but essentials.
    public static func preset(strict: StrictHours?) -> TightenPreset { strict?.scope.label ?? .allApps }

    public static let length = TightenLength.untilMorning

    /// The night tag starts the set only from this hour until the morning hour: a tap in the day
    /// would otherwise hold it until tomorrow morning, nearly a day, with no free way to end it.
    public static let eveningHour = 18

    public static func isNight(_ date: Date, calendar: Calendar) -> Bool {
        let hour = calendar.component(.hour, from: date)
        return hour >= eveningHour || hour < TightenLength.morningHour
    }
}

/// A daily window, on the wall clock, when a set applies. `end <= start` crosses midnight.
public struct StrictHours: Codable, Equatable, Sendable {
    public static let minutesPerDay = 24 * 60
    /// DeviceActivity won't schedule anything shorter, so neither will strict hours.
    public static let minimumMinutes = 15
    public static let defaultStart = 22 * 60
    public static let defaultEnd = 6 * 60

    /// Minutes after midnight, 0..<1440.
    public var startMinute: Int
    public var endMinute: Int
    public var scope: TightenScope

    public init(startMinute: Int = StrictHours.defaultStart, endMinute: Int = StrictHours.defaultEnd, scope: TightenScope) {
        self.startMinute = startMinute
        self.endMinute = endMinute
        self.scope = scope
    }

    /// Length of the window in minutes. 0 when start and end are the same.
    public var durationMinutes: Int { ((endMinute - startMinute) % Self.minutesPerDay + Self.minutesPerDay) % Self.minutesPerDay }

    public var crossesMidnight: Bool { endMinute <= startMinute }

    /// Both ends on the clock, at least 15 minutes long, and something to shield.
    public var isValid: Bool {
        (0..<Self.minutesPerDay).contains(startMinute) && (0..<Self.minutesPerDay).contains(endMinute)
            && durationMinutes >= Self.minimumMinutes && !scope.isEmpty
    }

    /// Whether this minute after midnight falls in the window. The start is in, the end is out.
    public func contains(minuteOfDay minute: Int) -> Bool {
        guard durationMinutes > 0 else { return false }
        if startMinute < endMinute { return minute >= startMinute && minute < endMinute }
        return minute >= startMinute || minute < endMinute
    }

    /// Whether the window is on at this moment, read off the local wall clock. On the night the
    /// clocks change it follows the clock on the wall, as the DeviceActivity schedule does.
    public func isActive(at date: Date, calendar: Calendar) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return contains(minuteOfDay: (parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }

    /// Every minute the old window covers, this one covers too.
    public func windowCovers(_ old: StrictHours) -> Bool {
        (0..<Self.minutesPerDay).allSatisfy { !old.contains(minuteOfDay: $0) || contains(minuteOfDay: $0) }
    }

    /// Covers the old window in time and in what it shields.
    public func covers(_ old: StrictHours) -> Bool { windowCovers(old) && scope.covers(old.scope) }
}

/// A DeviceActivity interval used only to wake the monitor at a strict-hours boundary. Each one
/// stays within a single day, so nothing depends on how iOS treats an interval across midnight.
public struct StrictWake: Equatable, Sendable {
    public var startMinute: Int
    public var endMinute: Int
    /// The boundary is the interval's end, not its start.
    public var wakesAtEnd: Bool
}

public enum TightenPolicy {
    /// DeviceActivity intervals must be at least this long.
    public static let minimumInterval: TimeInterval = 15 * 60

    // MARK: Loosening

    /// Ending a running tighten early, making it shorter, or shielding less. Anything else,
    /// including a tighten that has already ended, is free.
    public static func isLoosening(_ old: TightenSession?, to new: TightenSession?, now: Date) -> Bool {
        guard let old, old.isActive(at: now) else { return false }
        guard let new else { return true }
        return new.endsAt < old.endsAt || !new.scope.covers(old.scope)
    }

    /// Removing strict hours, leaving any minute of the old window uncovered, or shielding less.
    /// Adding strict hours where there were none is free. An invalid new window counts as loosening.
    public static func isLoosening(_ old: StrictHours?, to new: StrictHours?) -> Bool {
        guard let old else { return false }
        guard let new, new.isValid else { return true }
        return !new.covers(old)
    }

    /// Whether changing a scope (a set, or the allow list) shields less. Adding an app to the allow
    /// list of an all-apps scope is loosening.
    public static func isLoosening(_ old: TightenScope, to new: TightenScope) -> Bool { !new.covers(old) }

    // MARK: Tighten now

    /// When a tighten of this length, started now, ends. One and four hours are real elapsed time,
    /// whatever the clocks do. "Until morning" is the next 06:00 on the wall clock; on a night the
    /// clocks change, that's an hour more or less of real time. Where 06:00 doesn't exist that day,
    /// it's the first moment after the gap.
    public static func endDate(_ length: TightenLength, from now: Date, calendar: Calendar) -> Date {
        switch length {
        case .oneHour: return now.addingTimeInterval(60 * 60)
        case .fourHours: return now.addingTimeInterval(4 * 60 * 60)
        case .untilMorning:
            let morning = DateComponents(hour: TightenLength.morningHour, minute: 0, second: 0)
            return calendar.nextDate(after: now, matching: morning, matchingPolicy: .nextTime, direction: .forward)
                ?? now.addingTimeInterval(24 * 60 * 60)
        }
    }

    /// Add a set and an end time to whatever is running. The result shields everything both do,
    /// until the later of the two ends, so adding can never loosen.
    public static func adding(_ scope: TightenScope, until end: Date, to running: TightenSession?, now: Date) -> TightenSession {
        guard let running, running.isActive(at: now) else { return TightenSession(scope: scope, startedAt: now, endsAt: end) }
        return TightenSession(scope: running.scope.merged(with: scope), startedAt: running.startedAt, endsAt: max(running.endsAt, end))
    }

    /// The one-shot DeviceActivity interval whose end clears the tighten. The end stays exactly at
    /// `end`; when less than 15 minutes are left, the start moves back instead (as the media gate's
    /// re-lock does). Nil when the tighten has already ended.
    public static func monitorInterval(endingAt end: Date, now: Date) -> DateInterval? {
        guard end > now else { return nil }
        return DateInterval(start: min(now, end.addingTimeInterval(-minimumInterval)), end: end)
    }

    // MARK: Strict hours

    /// The wake-up interval for one boundary (minutes after midnight). Up to 23:44 it starts at the
    /// boundary and runs to 23:59. Later than that, it ends at the boundary and starts 15 minutes
    /// before. Either way it's at least 15 minutes and never crosses midnight.
    public static func wake(atMinute boundary: Int) -> StrictWake {
        let lastMinute = StrictHours.minutesPerDay - 1
        let minimum = Int(minimumInterval / 60)
        if boundary <= lastMinute - minimum { return StrictWake(startMinute: boundary, endMinute: lastMinute, wakesAtEnd: false) }
        return StrictWake(startMinute: boundary - minimum, endMinute: boundary, wakesAtEnd: true)
    }

    /// The two wake-ups a window needs: when it starts and when it ends.
    public static func wakes(for strict: StrictHours) -> (start: StrictWake, end: StrictWake) {
        (wake(atMinute: strict.startMinute), wake(atMinute: strict.endMinute))
    }

    // MARK: DeviceActivity names, shared by the app and the monitor

    /// One-shot interval that ends when the tighten does.
    public static let tightenActivity = "still.tighten"
    /// Daily wake-ups at the strict-hours boundaries.
    public static let strictStartActivity = "still.strict.start"
    public static let strictEndActivity = "still.strict.end"
    public static let activities: Set<String> = [tightenActivity, strictStartActivity, strictEndActivity]

    /// Which boundary a monitor callback stands for. Each strict wake-up interval has one boundary
    /// event (its start, or its end when `wakesAtEnd`); its other event is only a clock check.
    public static func wakeEvent(activity: String, didEnd: Bool, strict: StrictHours?) -> TightenWake {
        switch activity {
        case tightenActivity: return didEnd ? .tightenEnd : .none
        case strictStartActivity:
            guard let strict else { return .none }
            return wake(atMinute: strict.startMinute).wakesAtEnd == didEnd ? .strictStart : .none
        case strictEndActivity:
            guard let strict else { return .none }
            return wake(atMinute: strict.endMinute).wakesAtEnd == didEnd ? .strictEnd : .none
        default: return .none
        }
    }
}

/// The boundary a monitor callback marks, if any.
public enum TightenWake: Equatable, Sendable {
    /// Not a boundary: judge by the clock alone. The app always uses this.
    case none
    case strictStart, strictEnd, tightenEnd
}

/// The App Group file the app writes and the monitor reads. Only the app writes it.
public struct TightenFile: Codable, Equatable, Sendable {
    public static let fileName = "tighten.json"

    /// The running tighten, if any. Kept after it ends; `isActive` says whether it still applies.
    public var session: TightenSession?
    public var strict: StrictHours?
    /// The other browsers picked for the browsers set. A default for the next tighten or save;
    /// changing it changes nothing already running.
    public var browserApps: Set<String>
    /// Apps left open under All apps and Calls only. Empty by default. A default, like `browserApps`.
    public var allowedApps: Set<String>

    public init(session: TightenSession? = nil, strict: StrictHours? = nil, browserApps: Set<String> = [], allowedApps: Set<String> = []) {
        self.session = session
        self.strict = strict
        self.browserApps = browserApps
        self.allowedApps = allowedApps
    }

    private enum CodingKeys: String, CodingKey { case session, strict, browserApps, allowedApps }

    /// Tolerant of missing keys, so a file written by another version still reads. A file that
    /// can't be read at all leaves both shields as they are, which would stop strict hours
    /// starting, so new keys must always be optional here.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        session = try c.decodeIfPresent(TightenSession.self, forKey: .session)
        strict = try c.decodeIfPresent(StrictHours.self, forKey: .strict)
        browserApps = try c.decodeIfPresent(Set<String>.self, forKey: .browserApps) ?? []
        allowedApps = try c.decodeIfPresent(Set<String>.self, forKey: .allowedApps) ?? []
    }

    public static func encode(_ file: TightenFile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(file)
    }

    public static func decode(_ data: Data) throws -> TightenFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(TightenFile.self, from: data)
    }
}

/// What each store should hold right now. Nil clears that store.
public struct TightenPlan: Equatable, Sendable {
    public var tighten: TightenScope?
    public var strict: TightenScope?
    /// Strict hours are set: keep apps from being deleted and the clock automatic all day, not only
    /// in the window, or moving the clock or deleting OpenBrick before the window would skip it.
    public var guardOn: Bool
    /// The tighten's end wake came too early to end it: register another ending at this time.
    public var rescheduleTightenEnd: Date?

    public init(tighten: TightenScope? = nil, strict: TightenScope? = nil, guardOn: Bool = false, rescheduleTightenEnd: Date? = nil) {
        self.tighten = tighten
        self.strict = strict
        self.guardOn = guardOn
        self.rescheduleTightenEnd = rescheduleTightenEnd
    }

    /// Strict hours count as on this long before their start, so a start wake that comes a little
    /// early applies them, and the app opened just before the start doesn't take them off again.
    /// Starting early is only ever tighter.
    public static let earlyStartMinutes = 15
    /// An end wake this close to its end is trusted to end it. Never more: ending early is loosening.
    public static let endToleranceMinutes = 5

    /// Whether strict hours are in force at this minute of the wall clock, including the early
    /// start. The one rule `decide` uses, so anything describing strict hours (ProtectionState)
    /// agrees with the shields.
    public static func strictInForce(_ strict: StrictHours, minuteOfDay minute: Int, wake: TightenWake = .none) -> Bool {
        func until(_ boundary: Int) -> Int { ((boundary - minute) % StrictHours.minutesPerDay + StrictHours.minutesPerDay) % StrictHours.minutesPerDay }
        var on = strict.contains(minuteOfDay: minute) || (1...earlyStartMinutes).contains(until(strict.startMinute))
        if wake == .strictEnd && (1...endToleranceMinutes).contains(until(strict.endMinute)) { on = false }
        return on
    }

    /// Decide from the file. Callers that can't read the file must not call this: an unreadable
    /// file leaves every store exactly as it is (fail closed).
    public static func decide(_ file: TightenFile, now: Date, calendar: Calendar, wake: TightenWake = .none) -> TightenPlan {
        var plan = TightenPlan()
        if let session = file.session, session.isActive(at: now) {
            let remaining = session.endsAt.timeIntervalSince(now)
            if wake == .tightenEnd && remaining <= TimeInterval(endToleranceMinutes * 60) {
                plan.tighten = nil
            } else {
                plan.tighten = session.scope
                if wake == .tightenEnd { plan.rescheduleTightenEnd = session.endsAt }
            }
        }
        if let strict = file.strict, strict.isValid {
            plan.guardOn = true
            let parts = calendar.dateComponents([.hour, .minute], from: now)
            let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            plan.strict = strictInForce(strict, minuteOfDay: minute, wake: wake) ? strict.scope : nil
        }
        return plan
    }
}
