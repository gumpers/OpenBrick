import Foundation

// Framework-independent models for the Screen Time lock-down layer (plan layer c).
//
// Apple's FamilyControls, ManagedSettings and DeviceActivity types exist only on iOS 16+,
// so nothing here imports them. The on-device app encodes a `FamilyActivitySelection` to its
// own `Data` and hands those opaque bytes to `LockdownState.selectionData`; this module only
// stores and round-trips them. That keeps persistence, the protection-drop ledger, and their
// bounded-retention logic testable on any platform, including the SwiftPM macOS host build.

/// Persisted lock-down configuration, stored as JSON in the shared App Group container so the
/// app and the DeviceActivity monitor extension read the same picture. No credential is ever kept
/// here: `partnerLabel` is a human label the owner typed, not a password or token.
public struct LockdownState: Codable, Equatable, Sendable {
    /// File name inside the App Group container.
    public static let fileName = "lockdown.json"
    /// Archived `FamilyActivitySelection` bytes (its own Codable form). `nil` until apps are chosen.
    public var selectionData: Data?
    /// Whether the owner chose to shield whole categories as well as individual apps. UI honesty only.
    public var includesCategories: Bool
    /// Counts carried for calm status copy without re-opening the opaque selection.
    public var appCount: Int
    public var categoryCount: Int
    /// Accountability-partner label or contact the owner recorded. Never a secret.
    public var partnerLabel: String
    /// Whether the shield is meant to be applied right now.
    public var locked: Bool
    /// When the lock was last applied.
    public var lockedAt: Date?
    /// Whether the lock-down also turns on Apple's own adult-website filter (Screen Time's "Limit
    /// Adult Websites", `ManagedSettings.webContent.blockedByFilter = .auto`). It runs in WebKit on
    /// the phone, so it keeps working when Tailscale or the PC filter is off. On by default.
    public var limitAdultWebsites: Bool
    /// Extra domains blocked on top of Apple's filter while the lock-down is on. Normalized with
    /// `AdultWebFilter.normalize`; at most `AdultWebFilter.maxBlockedDomains` are applied.
    public var blockedWebDomains: [String]
    /// Archived `FamilyActivitySelection` of the apps whose media the media filter protects (X,
    /// Instagram). Opaque bytes, like `selectionData`. Kept separate because these apps are only
    /// shielded while the media filter isn't verified, not all the time.
    public var mediaAppsSelectionData: Data?
    public var mediaAppCount: Int
    /// While locked, shield the media apps unless the selected media filter was verified ready
    /// recently (`MediaAppGate`). On by default; changing it means releasing the lock-down.
    public var mediaGateEnabled: Bool
    /// The media filter currently chosen and switched on (`MediaBackend.rawValue`), nil when none
    /// is. Kept here, as a plain string, so the monitor extension needs only this file.
    public var mediaSelected: String?
    /// The latest readiness result for the selected media filter. Cleared when the selection changes.
    public var mediaReadiness: MediaReadinessRecord?
    /// How many in-use re-check events iOS accepted for the media apps at the last registration
    /// (`MediaAppGate.registerRechecks`). 0 or nil means none: the gate then never opens.
    public var mediaRecheckEvents: Int?
    /// While locked, block installing new apps (Apple's `application.denyAppInstallation`), except in
    /// a 2-minute window the key opens (`AppInstallWindow`; build 4,
    /// 8 and 10). Off by default. Switching it on while locked is free; off needs a release.
    public var blockAppInstalls: Bool

    public init(selectionData: Data? = nil, includesCategories: Bool = false, appCount: Int = 0,
                categoryCount: Int = 0, partnerLabel: String = "", locked: Bool = false, lockedAt: Date? = nil,
                limitAdultWebsites: Bool = true, blockedWebDomains: [String] = AdultWebFilter.defaultBlockedDomains,
                mediaAppsSelectionData: Data? = nil, mediaAppCount: Int = 0, mediaGateEnabled: Bool = true,
                mediaSelected: String? = nil, mediaReadiness: MediaReadinessRecord? = nil,
                mediaRecheckEvents: Int? = nil, blockAppInstalls: Bool = false) {
        self.blockAppInstalls = blockAppInstalls
        self.mediaRecheckEvents = mediaRecheckEvents
        self.mediaSelected = mediaSelected
        self.mediaAppsSelectionData = mediaAppsSelectionData
        self.mediaAppCount = mediaAppCount
        self.mediaGateEnabled = mediaGateEnabled
        self.mediaReadiness = mediaReadiness
        self.limitAdultWebsites = limitAdultWebsites
        self.blockedWebDomains = blockedWebDomains
        self.selectionData = selectionData
        self.includesCategories = includesCategories
        self.appCount = appCount
        self.categoryCount = categoryCount
        self.partnerLabel = partnerLabel
        self.locked = locked
        self.lockedAt = lockedAt
    }

    /// True when the owner has picked at least one app or category to shield.
    public var hasSelection: Bool { appCount > 0 || categoryCount > 0 }

    private enum CodingKeys: String, CodingKey {
        case selectionData, includesCategories, appCount, categoryCount, partnerLabel, locked, lockedAt
        case limitAdultWebsites, blockedWebDomains
        case mediaAppsSelectionData, mediaAppCount, mediaGateEnabled, mediaSelected, mediaReadiness
        case mediaRecheckEvents, blockAppInstalls
    }

    /// Files written before the website filter existed have neither key. They decode with the
    /// filter on and the default list, so an existing lock-down gains it on the next apply or
    /// monitor re-assert rather than failing to load and dropping the whole lock-down.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        selectionData = try c.decodeIfPresent(Data.self, forKey: .selectionData)
        includesCategories = try c.decodeIfPresent(Bool.self, forKey: .includesCategories) ?? false
        appCount = try c.decodeIfPresent(Int.self, forKey: .appCount) ?? 0
        categoryCount = try c.decodeIfPresent(Int.self, forKey: .categoryCount) ?? 0
        partnerLabel = try c.decodeIfPresent(String.self, forKey: .partnerLabel) ?? ""
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        lockedAt = try c.decodeIfPresent(Date.self, forKey: .lockedAt)
        limitAdultWebsites = try c.decodeIfPresent(Bool.self, forKey: .limitAdultWebsites) ?? true
        blockedWebDomains = try c.decodeIfPresent([String].self, forKey: .blockedWebDomains) ?? AdultWebFilter.defaultBlockedDomains
        mediaAppsSelectionData = try c.decodeIfPresent(Data.self, forKey: .mediaAppsSelectionData)
        mediaAppCount = try c.decodeIfPresent(Int.self, forKey: .mediaAppCount) ?? 0
        mediaGateEnabled = try c.decodeIfPresent(Bool.self, forKey: .mediaGateEnabled) ?? true
        mediaSelected = try c.decodeIfPresent(String.self, forKey: .mediaSelected)
        mediaReadiness = try c.decodeIfPresent(MediaReadinessRecord.self, forKey: .mediaReadiness)
        mediaRecheckEvents = try c.decodeIfPresent(Int.self, forKey: .mediaRecheckEvents)
        // Older files never had it: off, as they were.
        blockAppInstalls = try c.decodeIfPresent(Bool.self, forKey: .blockAppInstalls) ?? false
    }
}

/// Runs independent DeviceActivity registrations so one failure can't stop the others: the
/// anti-tamper schedule, the media re-check and the window re-lock each get their own attempt.
public enum MonitorRegistration {
    /// Each step in order; the result says which succeeded. Never throws.
    public static func each(_ steps: [(name: String, register: () throws -> Void)]) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for step in steps {
            do {
                try step.register()
                out[step.name] = true
            } catch {
                out[step.name] = false
            }
        }
        return out
    }
}

/// Plan for the lock-down's website filter. Pure: the app and the DeviceActivity monitor turn the
/// result into `ManagedSettings.WebContentSettings`, so both apply exactly the same thing.
///
/// Apple's adult filter is a system classifier we can't inspect or test off-device. A domain list
/// can only add to it. Neither covers apps that don't use WebKit, content inside allowed sites
/// (a subreddit, for example), or anything already cached in a tab before the filter came on.
public enum AdultWebFilter {
    /// Apple's limit for `.auto`: "Your app can block up to 50 web domains" (FilterPolicy.auto(_:except:)).
    public static let maxBlockedDomains = 50

    /// Adult sites that got past the PC's DNS blocklists (HaGeZi Pro + NSFW) in a check of 100
    /// popular adult domains on 16 November 2026. Apple's filter may already cover them; listing
    /// them makes sure. Domains only, no paths.
    public static let defaultBlockedDomains = ["motherless.com", "coomer.su", "kemono.su"]

    public enum Plan: Equatable, Sendable {
        /// Leave the web content setting unset.
        case off
        /// Apple's adult filter plus these extra blocked domains (normalized, deduplicated, capped).
        case limitAdult(blocked: [String])
    }

    /// Each domain is listed bare and with `www.`: Apple doesn't document whether blocking a
    /// domain covers its subdomains, so the common form is listed too. Both count toward the cap.
    ///
    /// While the media gate shields the X and Instagram apps, their websites are blocked too
    /// (`MediaWebDomains`), so leaving the app for a browser doesn't get round the gate. They come
    /// first, so the cap never drops them. Blocking a domain needs Apple's `.auto` policy, so this
    /// turns Apple's adult filter on even when `limitAdultWebsites` is off: only ever tighter.
    public static func plan(for state: LockdownState, now: Date = Date()) -> Plan {
        guard state.locked else { return .off }
        let media = MediaAppGate.decide(state, now: now).shields ? MediaWebDomains.hosts : []
        guard state.limitAdultWebsites || !media.isEmpty else { return .off }
        let extra = state.limitAdultWebsites ? normalizedList(state.blockedWebDomains).flatMap { [$0, "www." + $0] } : []
        let blocked = media + extra.filter { !media.contains($0) }
        return .limitAdult(blocked: Array(blocked.prefix(maxBlockedDomains)))
    }

    /// Valid, unique, normalized domains in their original order, capped at `maxBlockedDomains`.
    public static func normalizedList(_ domains: [String]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for raw in domains {
            guard let d = normalize(raw), seen.insert(d).inserted else { continue }
            out.append(d)
            if out.count == maxBlockedDomains { break }
        }
        return out
    }

    /// A bare lowercase host for what someone typed or pasted: scheme, path, port, `www.` and a
    /// trailing dot removed. Nil for anything that isn't a plausible public domain name.
    public static func normalize(_ input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        if let i = s.firstIndex(where: { "/?#".contains($0) }) { s = String(s[..<i]) }
        if let at = s.lastIndex(of: "@") { s = String(s[s.index(after: at)...]) }
        if let colon = s.lastIndex(of: ":") { s = String(s[..<colon]) }
        while s.hasSuffix(".") { s.removeLast() }
        if s.hasPrefix("www.") { s.removeFirst(4) }
        let labels = s.split(separator: ".", omittingEmptySubsequences: false)
        guard s.count <= 253, labels.count >= 2,
              labels.allSatisfy({ label in
                  (1...63).contains(label.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
                      && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }),
              labels.last!.contains(where: { $0.isLetter }) else { return nil }
        return s
    }
}

/// The websites of X and Instagram. Blocked whenever
/// the media gate shields their apps, and by the X and Instagram set of a tighten or strict hours.
/// Hosts as Apple's `WebDomain` takes them. Apple doesn't document whether blocking a domain covers
/// its subdomains, so the forms people type or get sent to are listed. Not `t.co`: X's link
/// shortener carries links to everything else too.
public enum MediaWebDomains {
    public static let hosts = ["x.com", "www.x.com", "mobile.x.com",
                               "twitter.com", "www.twitter.com", "mobile.twitter.com",
                               "instagram.com", "www.instagram.com"]
}

/// One recorded "protection dropped" marker. The DeviceActivity monitor appends these when it
/// re-asserts the shield after an interval or threshold event, and the app's DNS probe appends one
/// when the filter DNS path is off or sustainedly unreachable; the app reads them for its status
/// readout. These describe what Still's own layer observed, not a guarantee about the whole device.
public struct ProtectionDropEvent: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case monitorStarted      // scheduling (re)started from the app
        case intervalStart       // DeviceActivity interval began; shield re-asserted
        case intervalEnd         // DeviceActivity interval ended; shield re-asserted
        case thresholdReached    // a usage threshold fired; shield re-asserted
        case shieldReapplied     // generic anti-tamper re-assertion
        case dnsProtectionDropped // the DNS probe saw the filter DNS path off or sustainedly unreachable
    }
    public var id: UUID
    public var kind: Kind
    public var at: Date
    public var detail: String

    public init(id: UUID = UUID(), kind: Kind, at: Date = Date(), detail: String) {
        self.id = id
        self.kind = kind
        self.at = at
        self.detail = detail
    }

    /// Ends the detail when the monitor woke with no lock-down on, so it put nothing back.
    public static let notLockedNote = " (no active lock-down to re-apply)"
    /// The detail when the app puts a dropped setting back while protection is on (#136).
    /// Logged as `.shieldReapplied`; builds before IA-2 step 2b logged it as `.monitorStarted`.
    public static let reappliedDetail = "Lock-down re-applied without the key (tightening only)."
}

/// Protection check › recently (IA-2): the last few shield events, in plain words. The DNS probe
/// lines name resolvers and hosts, so only Debug builds show them (`includeDNS`), word for word.
public enum ShieldEventsRecently {
    public struct Line: Equatable, Identifiable, Sendable {
        public var id: UUID
        public var at: Date
        public var words: String
    }

    /// How many lines the group shows.
    public static let limit = 5

    /// The words for one event, or nil when it isn't shown. A wake with no lock-down on put
    /// nothing back, so it isn't a shield event.
    public static func words(for event: ProtectionDropEvent, includeDNS: Bool) -> String? {
        switch event.kind {
        case .monitorStarted:
            // Older builds logged a re-apply while on as a start: the shield was put back.
            return event.detail == ProtectionDropEvent.reappliedDetail ? "the shield was put back" : "protection was turned on"
        case .intervalStart, .intervalEnd, .thresholdReached, .shieldReapplied:
            return event.detail.hasSuffix(ProtectionDropEvent.notLockedNote) ? nil : "the shield was put back"
        case .dnsProtectionDropped:
            return includeDNS ? event.detail : nil
        }
    }

    /// Newest first, at most `limit`, whatever order the log is in.
    public static func lines(_ events: [ProtectionDropEvent], includeDNS: Bool, limit: Int = limit) -> [Line] {
        events.sorted { $0.at > $1.at }
            .compactMap { event in words(for: event, includeDNS: includeDNS).map { Line(id: event.id, at: event.at, words: $0) } }
            .prefix(max(0, limit))
            .map { $0 }
    }
}

/// Append-only ledger of protection-drop markers, bounded so it never grows without limit.
public enum ProtectionDropLog {
    /// File name inside the App Group container.
    public static let fileName = "protection-drops.json"
    /// Most recent markers to retain; older ones are discarded on append.
    public static let maxEntries = 50

    public static func encode(_ events: [ProtectionDropEvent]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(events)
    }

    public static func decode(_ data: Data) throws -> [ProtectionDropEvent] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([ProtectionDropEvent].self, from: data)
    }

    /// Returns `existing` with `event` appended, newest last, trimmed to `maxEntries`.
    public static func appending(_ event: ProtectionDropEvent, to existing: [ProtectionDropEvent]) -> [ProtectionDropEvent] {
        var next = existing
        next.append(event)
        if next.count > maxEntries { next.removeFirst(next.count - maxEntries) }
        return next
    }
}

/// One readiness result for the media filter, as the app observed it. `ready` is true only for a
/// live pass (Desktop PC: a CheckpointProbe `.ready`; on iPhone: the running filter's own check).
/// A saved mode, a healthy PC or a reachable server is never recorded as ready.
public struct MediaReadinessRecord: Codable, Equatable, Sendable {
    /// `MediaBackend.rawValue` of the filter that was checked.
    public var backend: String
    public var ready: Bool
    public var at: Date

    public init(backend: String, ready: Bool, at: Date = Date()) {
        self.backend = backend
        self.ready = ready
        self.at = at
    }
}

/// Fail-closed gate for the media apps (X, Instagram) under the lock-down.
///
/// Switching Tailscale off, deleting the checkpoint certificate or stopping the media filter
/// leaves X's media unfiltered. None of those can be prevented on an unsupervised iPhone, so the
/// lock-down makes them pointless instead: while it's on, the media apps stay shielded unless
/// the selected media filter passed a live check within `freshFor`. Getting into X without a
/// working filter means releasing the lock-down, which needs the physical key.
///
/// Pure, so the app and the DeviceActivity monitor make the same decision. The monitor
/// re-evaluates on usage thresholds of the media apps, so a result going stale while X is open
/// re-shields it at the next threshold.
public enum MediaAppGate {
    /// How long a passing check keeps the media apps open. Short on purpose: if Tailscale drops
    /// while X is open, nothing on the phone can see it (Server/MediaCheckpoint/docs/
    /// x-prompt-staleness.md), so the window itself bounds how long media can go unfiltered.
    /// The re-lock primitives and their worst cases are listed with `recheckThresholds`.
    public static let freshFor: TimeInterval = 2 * 60
    /// Results stamped further in the future than this are treated as tampered or clock-skewed.
    public static let futureTolerance: TimeInterval = 2 * 60
    /// Usage-threshold spacing for the monitor's re-evaluation events, in minutes of cumulative
    /// media-app use, for the first `recheckDenseUpToMinutes` of the day. One minute of actual use
    /// is the finest step DeviceActivity offers, and it wakes the monitor only while X or Instagram
    /// is really in use, which is when staleness matters.
    public static let recheckEveryMinutes = 1
    /// Dense (1-minute) events cover this much daily use; after it, events are `recheckSparseEveryMinutes` apart.
    public static let recheckDenseUpToMinutes = 60
    public static let recheckSparseEveryMinutes = 5
    /// Upper bound on cumulative daily use covered by re-evaluation events (60 + 84 = 144 events).
    /// Registered apart from the anti-tamper schedule, so a failure here can't stop it. Whether
    /// iOS accepts this many events, and how promptly it delivers them, is measured in the M1
    /// session (an on-device timing check).
    public static let recheckUpToMinutes = 8 * 60

    public enum Reason: String, Equatable, Sendable {
        case unverified, notReady, stale, otherFilter, clock
        /// No in-use re-check is registered, so nothing would re-lock a stale window during use.
        case noRecheck
    }

    public enum Decision: Equatable, Sendable {
        /// The gate doesn't apply: lock-down off, gate off, or no media apps chosen.
        case inactive
        /// Shield the media apps.
        case shield(Reason)
        /// Leave the media apps open until this time, then re-shield.
        case open(until: Date)

        public var shields: Bool {
            if case .shield = self { return true }
            return false
        }
    }

    public static func decide(_ state: LockdownState, now: Date = Date()) -> Decision {
        guard state.locked, state.mediaGateEnabled, state.mediaAppCount > 0 else { return .inactive }
        // Checked first so the status says why: with no in-use re-check, nothing would re-lock a
        // window that goes stale while X is open, so it never opens.
        guard (state.mediaRecheckEvents ?? 0) > 0 else { return .shield(.noRecheck) }
        guard let selected = state.mediaSelected, let record = state.mediaReadiness else { return .shield(.unverified) }
        guard record.backend == selected else { return .shield(.otherFilter) }
        guard record.at <= now.addingTimeInterval(futureTolerance) else { return .shield(.clock) }
        guard record.ready else { return .shield(.notReady) }
        let until = record.at.addingTimeInterval(freshFor)
        guard now < until else { return .shield(.stale) }
        return .open(until: until)
    }

    /// Cumulative-use thresholds, in minutes, for the monitor's re-evaluation events.
    ///
    /// Re-lock primitives, worst-case time media can stay open after the check goes stale
    /// (all fail closed: a stale or missing check shields; none can open anything):
    /// - one-shot `still.media.fresh` interval ending at `until` (start back-dated to meet the
    ///   15-minute minimum): about 0 plus OS delivery delay, even with no use. Unproven on device.
    /// - usage events: at most 1 minute of further use in the first hour of daily use, then 5.
    /// - app launch or foreground of OpenBrick, and every monitor event: immediate, but only if
    ///   one of those happens.
    public static var recheckThresholds: [Int] {
        let dense = Array(stride(from: recheckEveryMinutes, through: recheckDenseUpToMinutes, by: recheckEveryMinutes))
        let sparse = Array(stride(from: recheckDenseUpToMinutes + recheckSparseEveryMinutes,
                                  through: recheckUpToMinutes, by: recheckSparseEveryMinutes))
        return dense + sparse
    }

    /// Usage events, in minutes of use after a window opens, on their own activity whose interval
    /// starts at the opening. Usage thresholds count from an interval's start, so these fire after
    /// each of the next minutes of use whatever the day's total, without restarting (and so
    /// resetting) the all-day `still.media.usage` counters. Covers the window and some slack.
    public static let windowRecheckMinutes = Array(1...5)

    /// Whether an open window may actually be shown, given which of its own re-locks iOS
    /// accepted: the per-window in-use re-check, and the one-shot interval ending at `until`.
    /// With neither, a stale window would rely on the all-day list alone (up to 5 minutes of use
    /// between events later in the day), so it stays shut instead.
    public static func mayOpenWindow(inUseRelock: Bool, expiryRelock: Bool) -> Bool {
        inUseRelock || expiryRelock
    }

    /// Fallback list when iOS refuses the full one: 1-minute events for the first 15 minutes of
    /// use, then 5-minute events, 48 in all (the size the media usage activity used before).
    public static var recheckFallbackThresholds: [Int] {
        Array(1...15) + Array(stride(from: 20, through: 15 + 33 * 5, by: 5))
    }

    /// Lists to try, in order.
    public static var recheckPlans: [[Int]] { [recheckThresholds, recheckFallbackThresholds] }

    /// Which re-check list iOS accepted, if any.
    public struct RecheckRegistration: Equatable, Sendable {
        /// Events accepted; 0 when every list was refused (the gate then stays shut).
        public let events: Int
        /// Event count of each list tried, and whether it was accepted, in order.
        public let attempts: [Attempt]

        public struct Attempt: Equatable, Sendable {
            public let events: Int
            public let accepted: Bool

            public init(events: Int, accepted: Bool) {
                self.events = events
                self.accepted = accepted
            }
        }

        public init(events: Int, attempts: [Attempt]) {
            self.events = events
            self.attempts = attempts
        }

        public var usedFallback: Bool { events > 0 && events != MediaAppGate.recheckThresholds.count }

        /// Line for logs and the status screen.
        public var note: String {
            let tried = attempts.map { "\($0.events) \($0.accepted ? "accepted" : "refused")" }.joined(separator: ", ")
            return events > 0 ? "In-use re-check registered (\(tried))." : "In-use re-check refused (\(tried))."
        }
    }

    /// Try each plan with `register` (which throws when iOS refuses) until one is accepted.
    public static func registerRechecks(_ register: ([Int]) throws -> Void) -> RecheckRegistration {
        var attempts: [RecheckRegistration.Attempt] = []
        for plan in recheckPlans {
            do {
                try register(plan)
                attempts.append(.init(events: plan.count, accepted: true))
                return RecheckRegistration(events: plan.count, attempts: attempts)
            } catch {
                attempts.append(.init(events: plan.count, accepted: false))
            }
        }
        return RecheckRegistration(events: 0, attempts: attempts)
    }

    /// Plain wording of `freshFor`, for the status line and the setup note.
    public static var freshForWords: String {
        let minutes = Int(freshFor / 60)
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    public static func summary(_ decision: Decision) -> String {
        switch decision {
        case .inactive: return "Not in use."
        case .open: return "Open. Your media filter passed a check in the last \(freshForWords)."
        case .shield(.unverified): return "Locked. Your media filter hasn’t been checked yet."
        case .shield(.notReady): return "Locked. Your media filter isn’t working right now."
        case .shield(.stale): return "Locked. Open OpenBrick to check your media filter again."
        case .shield(.otherFilter): return "Locked. Check the media filter you just chose."
        case .shield(.clock): return "Locked. The last check has a time in the future."
        case .shield(.noRecheck): return "Locked. OpenBrick couldn’t set up the in-use re-check, so the media apps stay locked. Release the lock-down with your key and apply it again to retry."
        }
    }
}

/// The Screen Time authorization the app last saw (docs/LOCK-SCREEN.md, "Honest limits"). Without
/// it iOS drops every shield, but a widget can't ask iOS, so it reads this through
/// `ProtectionStateModel.read`. The app records it at launch and whenever it becomes active. The
/// monitor records it at each wake too, but once access is withdrawn iOS likely stops waking the
/// monitor (**untested**), so in practice a withdrawal is seen when the app next opens. A change in
/// Settings in between isn't seen, in either direction: a stale withdrawal reads as "Screen Time
/// is off" until the app opens again.
public struct ScreenTimeAccessRecord: Codable, Equatable, Sendable {
    public static let fileName = "screen-time-access.json"
    /// FamilyControls said `.approved`. Not determined or denied both mean no shields.
    public var allowed: Bool
    /// When the recorded answer last changed. It isn't rewritten while the answer stays the same.
    public var changedAt: Date

    public init(allowed: Bool, changedAt: Date) {
        self.allowed = allowed
        self.changedAt = changedAt
    }

    public static func decode(_ data: Data) throws -> ScreenTimeAccessRecord {
        try JSONDecoder().decode(ScreenTimeAccessRecord.self, from: data)
    }

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }

    /// Write only when the answer changes (or there's no readable record), so a check each time
    /// the app opens doesn't rewrite the file.
    public static func needsWrite(existing: Data?, allowed: Bool) -> Bool {
        guard let existing, let record = try? decode(existing) else { return true }
        return record.allowed != allowed
    }

    /// For a reader that can't ask iOS: false when the last check saw access withdrawn, so it says
    /// "Screen Time is off"; nil otherwise (allowed, never checked, or unreadable), which trusts
    /// the saved files as before.
    public static func lastSeen(fileData: Data?) -> Bool? {
        guard let fileData, let record = try? decode(fileData), !record.allowed else { return nil }
        return false
    }
}

/// What may change while the lock-down is on (tightening is always free,
/// loosening needs the key; issue #136). Anything that only adds protection is allowed without the
/// key; anything that takes some away is refused and needs a release with the key.
public enum LockdownChange {
    /// Apple's limit on `shield.applications`: "Your app can shield up to 50 application tokens at
    /// once" (ManagedSettings `ShieldSettings.applications`).
    /// An addition past it could leave apps unshielded, so it isn't a tightening.
    public static let maxShieldedApps = 50

    /// Switching a protection on is free; switching it off isn't.
    public static func allowsSwitch(from old: Bool, to new: Bool, locked: Bool) -> Bool {
        !locked || !old || new
    }

    /// A chosen set may only grow while locked.
    public static func allowsChoice<T: Hashable>(from old: Set<T>, to new: Set<T>, locked: Bool) -> Bool {
        !locked || old.isSubset(of: new)
    }

    /// `shieldedApps` is how many different apps the lock-down can shield at once: the chosen apps
    /// and the media apps together, each counted once. While locked, a choice that takes this past
    /// Apple's limit is refused.
    public static func fitsShield(shieldedApps: Int) -> Bool { shieldedApps <= maxShieldedApps }
}

