import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// Desktop parity, Mac step 4:
// Heartbeat and tamper-gap ledger for the Mac website filter (and later the Windows service).
//
// Once the Mac filter is disabled in System Settings, the provider stops running and can't report
// future activity. Instead, the filter writes a tiny heartbeat file every 30 seconds (plus an
// explicit stop sample on clean shutdown), and on start it copies what the previous instance last
// wrote into its first sample. The host app reads it into `DesktopHeartbeatLedger`, recording:
// - Filter-off gaps: a stop, a heartbeat that went stale while the Mac was awake, or a restart
//   after the previous instance's last heartbeat (awake uptime, so Mac sleep and shutdown never
//   count). Gaps come from the filter's own readings, never from how often the app looked.
// - Clock jumps: the host's wall clock against its own continuous monotonic clock, between any two
//   of its readings in the same boot (so closing the app doesn't hide one), and large backward
//   jumps across a reboot.
// - Unreadable heartbeat or ledger files.
//
// Pure and Foundation-only (with POSIX `clock_gettime` only in `DesktopClock.now()`, zero Apple
// Required Reason APIs), so it compiles and passes on Linux (scripts/test-portable-core.sh).
// Stores timestamps and durations only: no hostnames, URLs, app names, or user identifiers.

/// One clock reading from the local machine: wall time, continuous monotonic time (includes sleep,
/// for clock-jump detection), awake uptime (pauses during sleep, so sleeping doesn't look like a
/// filter-off gap), and boot session identifier.
public struct DesktopClockReading: Codable, Equatable, Sendable {
    public var wall: Date
    public var continuousSeconds: TimeInterval?
    public var awakeSeconds: TimeInterval?
    public var bootSession: String?

    public init(wall: Date, continuousSeconds: TimeInterval? = nil,
                awakeSeconds: TimeInterval? = nil, bootSession: String? = nil) {
        self.wall = wall
        self.continuousSeconds = continuousSeconds
        self.awakeSeconds = awakeSeconds
        self.bootSession = bootSession
    }
}

/// Platform clock sampler using POSIX `clock_gettime` (not `systemUptime` or `mach_absolute_time`,
/// so `StillCore` and `StillMacFilter` stay free of Required Reason APIs).
public enum DesktopClock {
    public static func now() -> DesktopClockReading {
        DesktopClockReading(wall: Date(),
                            continuousSeconds: continuous(),
                            awakeSeconds: awake(),
                            bootSession: bootSession)
    }

    private static func continuous() -> TimeInterval? {
        #if canImport(Darwin)
        var ts = timespec()
        guard clock_gettime(CLOCK_MONOTONIC, &ts) == 0 else { return nil }
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000
        #elseif canImport(Glibc) || canImport(Musl)
        var ts = timespec()
        guard clock_gettime(CLOCK_BOOTTIME, &ts) == 0 else { return nil }
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000
        #else
        return nil
        #endif
    }

    private static func awake() -> TimeInterval? {
        #if canImport(Darwin)
        var ts = timespec()
        guard clock_gettime(CLOCK_UPTIME_RAW, &ts) == 0 else { return nil }
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000
        #elseif canImport(Glibc) || canImport(Musl)
        var ts = timespec()
        guard clock_gettime(CLOCK_MONOTONIC, &ts) == 0 else { return nil }
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000
        #else
        return nil
        #endif
    }

    private static let bootSession: String? = {
        #if canImport(Darwin)
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        let value = String(cString: buffer)
        return value.isEmpty ? nil : value
        #else
        guard let text = try? String(contentsOfFile: "/proc/sys/kernel/random/boot_id", encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
        #endif
    }()
}

/// What the previous filter instance last wrote, copied by a new instance into its samples so the
/// host can see a restart gap even if it never saw the old instance's last heartbeat.
public struct DesktopHeartbeatPrevious: Codable, Equatable, Sendable {
    public var at: Date
    public var awakeSeconds: TimeInterval?
    public var bootSession: String?
    public var running: Bool

    public init(at: Date, awakeSeconds: TimeInterval? = nil, bootSession: String? = nil, running: Bool) {
        self.at = at
        self.awakeSeconds = awakeSeconds
        self.bootSession = bootSession
        self.running = running
    }
}

/// One heartbeat written atomically by `StillFilterDataProvider` into the shared App Group folder.
public struct DesktopHeartbeatSample: Codable, Equatable, Sendable {
    public static let fileName = "mac-filter-heartbeat.json"
    public static let maximumBytes = 4096
    /// Cadence at which the running filter refreshes its heartbeat file.
    public static let interval: TimeInterval = 30

    public var at: Date
    public var continuousSeconds: TimeInterval?
    public var awakeSeconds: TimeInterval?
    public var bootSession: String?
    /// True while the filter is running; false on clean `stopFilter`.
    public var running: Bool
    /// When this filter instance started. The same for every sample of one instance.
    public var startedAt: Date?
    /// Awake uptime when this instance started, for a late start after a reboot.
    public var startedAwakeSeconds: TimeInterval?
    /// The previous instance's last heartbeat, read when this one started. Nil on a first start.
    public var previous: DesktopHeartbeatPrevious?

    public init(at: Date, continuousSeconds: TimeInterval? = nil, awakeSeconds: TimeInterval? = nil,
                bootSession: String? = nil, running: Bool = true, startedAt: Date? = nil,
                startedAwakeSeconds: TimeInterval? = nil, previous: DesktopHeartbeatPrevious? = nil) {
        self.at = at
        self.continuousSeconds = continuousSeconds
        self.awakeSeconds = awakeSeconds
        self.bootSession = bootSession
        self.running = running
        self.startedAt = startedAt
        self.startedAwakeSeconds = startedAwakeSeconds
        self.previous = previous
    }

    public init(clock: DesktopClockReading, running: Bool, startedAt: Date? = nil,
                startedAwakeSeconds: TimeInterval? = nil, previous: DesktopHeartbeatPrevious? = nil) {
        self.init(at: clock.wall, continuousSeconds: clock.continuousSeconds,
                  awakeSeconds: clock.awakeSeconds, bootSession: clock.bootSession,
                  running: running, startedAt: startedAt, startedAwakeSeconds: startedAwakeSeconds, previous: previous)
    }

    /// This sample as the `previous` of the next instance.
    public var asPrevious: DesktopHeartbeatPrevious {
        DesktopHeartbeatPrevious(at: at, awakeSeconds: awakeSeconds, bootSession: bootSession, running: running)
    }

    /// Whether two samples come from the same running filter instance.
    public func sameInstance(as other: DesktopHeartbeatSample) -> Bool {
        startedAt != nil && startedAt == other.startedAt && bootSession == other.bootSession
    }

    public static func encode(_ sample: DesktopHeartbeatSample) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(sample)
    }

    public static func decode(_ data: Data) throws -> DesktopHeartbeatSample {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DesktopHeartbeatSample.self, from: data)
    }
}

/// How the host read `mac-filter-heartbeat.json`.
public enum DesktopHeartbeatRead: Equatable, Sendable {
    case missing
    case readable(DesktopHeartbeatSample)
    case unreadable

    public static func from(_ data: Data?) -> DesktopHeartbeatRead {
        guard let data else { return .missing }
        guard !data.isEmpty, data.count <= DesktopHeartbeatSample.maximumBytes,
              let sample = try? DesktopHeartbeatSample.decode(data) else { return .unreadable }
        return .readable(sample)
    }

    public static func fromDisk(directory: URL) -> DesktopHeartbeatRead {
        fromDisk(path: directory.appendingPathComponent(DesktopHeartbeatSample.fileName).path)
    }

    public static func fromDisk(path: String) -> DesktopHeartbeatRead {
        switch DesktopBoundedFile.read(path: path, maximumBytes: DesktopHeartbeatSample.maximumBytes) {
        case .missing: return .missing
        case .unreadable: return .unreadable
        case .data(let data): return from(data)
        }
    }
}

/// One tamper record entry: timestamps and durations only, never hostnames or app names.
public struct DesktopTamperEvent: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable {
        /// The Mac filter stopped, went stale, or started late while protection was on.
        case filterOff
        /// The Mac's wall clock jumped relative to monotonic time while protection was on.
        case clockJump
        /// The heartbeat file existed but couldn't be read (symlink, corrupt, oversized).
        case heartbeatUnreadable
        /// The tamper record itself existed but couldn't be read, so it started again.
        case ledgerUnreadable
    }

    public var id: UUID
    public var kind: Kind
    public var start: Date
    /// Nil while a `filterOff` gap is still open.
    public var end: Date?
    /// Signed seconds for `clockJump` (negative = clock moved back, positive = moved forward).
    public var driftSeconds: Int?

    public init(id: UUID = UUID(), kind: Kind, start: Date, end: Date? = nil, driftSeconds: Int? = nil) {
        self.id = id
        self.kind = kind
        self.start = start
        self.end = end
        self.driftSeconds = driftSeconds
    }

    /// The later of its two times, so a clock moved back still sorts and expires by when it was seen.
    public func latest(now: Date) -> Date { max(start, end ?? now) }

    /// Plain summary in OpenBrick's voice (no shame, scores or exclamation marks).
    public func summary(time: (Date) -> String, day: ((Date) -> String)? = nil, calendar: Calendar = .current) -> String {
        switch kind {
        case .filterOff:
            if let end {
                let sameDay = calendar.isDate(start, inSameDayAs: end)
                if !sameDay, let day {
                    return "Mac filter was off, \(day(start)) \(time(start)) to \(day(end)) \(time(end))."
                }
                return "Mac filter was off, \(time(start)) to \(time(end))."
            }
            return "Mac filter has been off since \(time(start))."
        case .clockJump:
            let drift = driftSeconds ?? 0
            let span = Self.formatDuration(abs(drift))
            let seen = end ?? start
            if drift < 0 {
                return "Clock moved back by \(span), seen at \(time(seen))."
            }
            return "Clock jumped forward by \(span), seen at \(time(seen))."
        case .heartbeatUnreadable:
            return "Mac filter heartbeat couldn’t be read at \(time(start))."
        case .ledgerUnreadable:
            return "This record couldn’t be read at \(time(start)), so it started again."
        }
    }

    public static func formatDuration(_ seconds: Int) -> String {
        let clamped = max(1, seconds)
        let minutes = max(1, (clamped + 30) / 60)
        let hours = minutes / 60
        let rem = minutes % 60
        if hours == 0 { return "\(rem) m" }
        if rem == 0 { return "\(hours) h" }
        return "\(hours) h \(rem) m"
    }
}

/// Whether a tighten or strict hours is in force now, as the filter enforces it, and since when.
/// The tamper record counts filter gaps only then, and never from before `since`.
public enum DesktopProtection {
    public static func inForce(_ read: DesktopTightenRead, now: Date, calendar: Calendar) -> (on: Bool, since: Date?) {
        switch read {
        case .missing: return (false, nil)
        case .unreadable: return (true, nil)
        case .readable(let file):
            let plan = TightenPlan.decide(file, now: now, calendar: calendar)
            var starts: [Date] = []
            if plan.tighten != nil, let session = file.session { starts.append(session.startedAt) }
            if plan.strict != nil, let strict = file.strict { starts.append(strictStart(strict, before: now, calendar: calendar)) }
            guard plan.tighten != nil || plan.strict != nil else { return (false, nil) }
            return (true, starts.min())
        }
    }

    /// The latest start of strict hours (with the early start) at or before `now`.
    static func strictStart(_ strict: StrictHours, before now: Date, calendar: Calendar) -> Date {
        let early = TimeInterval(TightenPlan.earlyStartMinutes * 60)
        let day = calendar.startOfDay(for: now)
        // Tomorrow first: a start just after midnight is already in force 15 minutes before it.
        for offset in -1...2 {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: day),
                  let start = calendar.date(bySettingHour: strict.startMinute / 60, minute: strict.startMinute % 60, second: 0, of: date) else { continue }
            if start.addingTimeInterval(-early) <= now { return start.addingTimeInterval(-early) }
        }
        return now
    }
}

/// How the host read its own `mac-filter-ledger.json`.
public enum DesktopLedgerRead: Equatable, Sendable {
    case missing
    case readable(DesktopHeartbeatLedger)
    case unreadable
}

/// On-device tamper record for the Mac filter. Kept in the App Group container (`mac-filter-ledger.json`).
public struct DesktopHeartbeatLedger: Codable, Equatable, Sendable {
    public static let fileName = "mac-filter-ledger.json"
    public static let maximumBytes = 262_144
    /// Retention window matching `LookBackLedger`. Clock jumps are kept whatever their age (up to the
    /// cap), so setting the clock far forward can't wipe the record of doing it.
    public static let keepFor: TimeInterval = 35 * 86400
    /// Hard cap, newest kept; an open `filterOff` gap is never dropped.
    public static let maxEvents = 200
    /// Awake seconds without a heartbeat before recording a filter-off gap (filter writes every 30 s).
    public static let staleThreshold: TimeInterval = 120
    /// Wall-vs-monotonic divergence treated as a deliberate clock change rather than NTP drift.
    public static let clockJumpTolerance: TimeInterval = 120
    /// Cooldown between repeated unreadable-heartbeat entries so polling never spams the ledger.
    public static let unreadableCooldown: TimeInterval = 60

    /// The last heartbeat sample the host read, running or not.
    public var lastSeen: DesktopHeartbeatSample?
    /// The host's previous clock reading, for clock-jump detection between the app's own readings.
    public var lastHostClock: DesktopClockReading?
    /// Whether protection was on at the previous reading, so a clock change that ends a tighten is
    /// still recorded.
    public var wasProtecting: Bool
    /// When the current stretch of protection began, as this app saw it. No gap starts before it,
    /// so time when nothing was protected never counts.
    public var protectedSince: Date?
    public private(set) var events: [DesktopTamperEvent]

    public init(lastSeen: DesktopHeartbeatSample? = nil, lastHostClock: DesktopClockReading? = nil,
                wasProtecting: Bool = false, protectedSince: Date? = nil, events: [DesktopTamperEvent] = []) {
        self.lastSeen = lastSeen
        self.lastHostClock = lastHostClock
        self.wasProtecting = wasProtecting
        self.protectedSince = protectedSince
        self.events = events
    }

    private enum CodingKeys: String, CodingKey { case lastSeen, lastHostClock, wasProtecting, protectedSince, events }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lastSeen = try c.decodeIfPresent(DesktopHeartbeatSample.self, forKey: .lastSeen)
        lastHostClock = try c.decodeIfPresent(DesktopClockReading.self, forKey: .lastHostClock)
        wasProtecting = try c.decodeIfPresent(Bool.self, forKey: .wasProtecting) ?? false
        protectedSince = try c.decodeIfPresent(Date.self, forKey: .protectedSince)
        events = try c.decodeIfPresent([DesktopTamperEvent].self, forKey: .events) ?? []
    }

    /// A ledger started again because the saved one couldn't be read.
    public static func restarted(at now: Date) -> DesktopHeartbeatLedger {
        DesktopHeartbeatLedger(events: [DesktopTamperEvent(kind: .ledgerUnreadable, start: now, end: now)])
    }

    /// True if a `filterOff` gap is currently open.
    public var hasOpenFilterGap: Bool {
        events.contains { $0.kind == .filterOff && $0.end == nil }
    }

    /// Observe one read of `mac-filter-heartbeat.json` against the host's current clock.
    /// `protecting` (a tighten or strict hours) decides filter gaps; `watchingClock` (default: the
    /// same) decides whether a clock change is recorded, so the app can also watch the clock while
    /// the filter is merely on.
    /// `protectedSince`: when the current protection began, if the caller knows (a tighten's start,
    /// strict hours' start). Otherwise the previous reading's time stands in, since protection
    /// began after it: never later, so a gap the app didn't see while it was closed still counts.
    public mutating func observe(_ read: DesktopHeartbeatRead, hostClock: DesktopClockReading, protecting: Bool,
                                 watchingClock: Bool? = nil, protectedSince since: Date? = nil) {
        let now = hostClock.wall
        let previousReading = lastHostClock?.wall
        detectHostClockJump(hostClock, protecting: (watchingClock ?? protecting) || wasProtecting)
        lastHostClock = hostClock
        if protecting {
            if let since { protectedSince = since }
            else if !wasProtecting { protectedSince = min(previousReading ?? now, now) }
        }
        wasProtecting = protecting

        guard protecting else {
            // Nothing is protected now: a gap still open ends here, and nothing new starts.
            closeOpenGaps(at: now)
            protectedSince = nil
            if case .readable(let sample) = read { lastSeen = sample }
            prune(now: now)
            return
        }

        switch read {
        case .unreadable:
            recordUnreadable(at: now)

        case .missing:
            if let prev = lastSeen, prev.running, isStale(sample: prev, hostClock: hostClock) {
                openGapIfNeeded(startingAt: staleGapStart(prev, hostClock: hostClock))
            }

        case .readable(let sample):
            if let prev = lastSeen, sample == prev {
                // Nothing new from the filter: only whether it has now gone quiet matters. A gap is
                // never closed by a sample already seen.
                if let start = quietGapStart(sample, hostClock: hostClock) { openGapIfNeeded(startingAt: start) }
            } else {
                observeNew(sample, previousSeen: lastSeen, hostClock: hostClock)
                lastSeen = sample
            }
        }
        prune(now: now)
    }

    /// Where a gap starts for a sample that says the filter isn't running now, or nil if it may still
    /// be starting: a stop (from this boot) at the stop; a stale heartbeat, or a stop left from an
    /// earlier boot (written at shutdown), once the filter has had `staleThreshold` of awake time.
    private func quietGapStart(_ sample: DesktopHeartbeatSample, hostClock: DesktopClockReading) -> Date? {
        let earlierBoot = sample.bootSession != nil && hostClock.bootSession != nil && sample.bootSession != hostClock.bootSession
        if !sample.running && !earlierBoot { return sample.at }
        guard isStale(sample: sample, hostClock: hostClock) else { return nil }
        return staleGapStart(sample, hostClock: hostClock)
    }

    private mutating func observeNew(_ sample: DesktopHeartbeatSample, previousSeen: DesktopHeartbeatSample?,
                                     hostClock: DesktopClockReading) {
        guard sample.running else {
            if let start = quietGapStart(sample, hostClock: hostClock) { openGapIfNeeded(startingAt: start) }
            return
        }
        let continuing = previousSeen.map { sample.sameInstance(as: $0) && $0.running } ?? false
        if continuing {
            // The same instance kept writing in between, whatever the app saw. An open gap here can
            // only be one opened because it went quiet: it ends now that it writes again.
            if hasOpenFilterGap { closeOpenGaps(at: sample.at) }
        } else if let restart = restartGap(sample, previousSeen: previousSeen) {
            if hasOpenFilterGap {
                closeOpenGaps(at: restart.end)
            } else {
                let start = clampedStart(restart.start)
                if start < restart.end { append(DesktopTamperEvent(kind: .filterOff, start: start, end: restart.end)) }
            }
        } else if hasOpenFilterGap {
            closeOpenGaps(at: sample.startedAt.map { min($0, sample.at) } ?? sample.at)
        }
        if let start = quietGapStart(sample, hostClock: hostClock) { openGapIfNeeded(startingAt: start) }
    }

    /// The gap before a new instance started, from what it copied of the previous one: at least
    /// `staleThreshold` of awake time in the same boot, or a start that late after a reboot.
    /// If the heartbeat file was deleted before this instance started, it copied nothing: the last
    /// sample the app saw stands in.
    private func restartGap(_ sample: DesktopHeartbeatSample, previousSeen: DesktopHeartbeatSample?) -> (start: Date, end: Date)? {
        guard let started = sample.startedAt else { return nil }
        let end = min(started, sample.at)
        guard let previous = sample.previous ?? previousSeen?.asPrevious else { return nil }
        if let prevBoot = previous.bootSession, let boot = sample.bootSession, prevBoot == boot,
           let prevAwake = previous.awakeSeconds, let startAwake = sample.startedAwakeSeconds, startAwake >= prevAwake {
            guard startAwake - prevAwake >= Self.staleThreshold else { return nil }
            return (min(previous.at, end), end)
        }
        if let prevBoot = previous.bootSession, let boot = sample.bootSession, prevBoot != boot {
            // A new boot: only a late start counts, from about when the Mac came up.
            guard let startAwake = sample.startedAwakeSeconds, startAwake >= Self.staleThreshold else { return nil }
            return (end.addingTimeInterval(-startAwake), end)
        }
        // No boot or uptime readings: wall time only.
        guard end.timeIntervalSince(previous.at) >= Self.staleThreshold else { return nil }
        return (previous.at, end)
    }

    /// Events overlapping the last `days` days (default 7), newest first.
    public func recent(days: Int = 7, at now: Date = Date()) -> [DesktopTamperEvent] {
        let cutoff = now.addingTimeInterval(-TimeInterval(max(1, days)) * 86400)
        return events
            .filter { $0.latest(now: now) >= cutoff }
            .sorted { $0.latest(now: now) > $1.latest(now: now) }
    }

    /// Drops closed gaps older than `keepFor`, counting age without any time the clock was moved
    /// forward since (recorded clock jumps), so setting the clock ahead doesn't age the record.
    public mutating func prune(now: Date = Date()) {
        let jumps = events.filter { $0.kind == .clockJump && ($0.driftSeconds ?? 0) > 0 }
        events.removeAll { event in
            guard event.end != nil, event.kind != .clockJump else { return false }
            let latest = event.latest(now: now)
            let skipped = jumps.filter { $0.latest(now: now) >= latest }.reduce(0) { $0 + TimeInterval($1.driftSeconds ?? 0) }
            return now.timeIntervalSince(latest) - skipped > Self.keepFor
        }
        guard events.count > Self.maxEvents else { return }
        let open = events.filter { $0.end == nil }
        let closed = events.filter { $0.end != nil }
        let keepClosed = max(0, Self.maxEvents - open.count)
        events = Array(closed.suffix(keepClosed)) + open
    }

    // MARK: Persistence

    public static func encode(_ ledger: DesktopHeartbeatLedger) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(ledger)
    }

    public static func decode(_ data: Data) throws -> DesktopHeartbeatLedger {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DesktopHeartbeatLedger.self, from: data)
    }

    public static func fromDisk(directory: URL) -> DesktopLedgerRead {
        let path = directory.appendingPathComponent(fileName).path
        switch DesktopBoundedFile.read(path: path, maximumBytes: maximumBytes) {
        case .missing: return .missing
        case .unreadable: return .unreadable
        case .data(let data):
            guard !data.isEmpty, let ledger = try? decode(data) else { return .unreadable }
            return .readable(ledger)
        }
    }

    // MARK: Detection helpers

    /// Compares this reading with the previous one. Same boot: wall time against continuous time,
    /// which runs through sleep, so any gap between readings (app closed, Mac asleep) is fine. A new
    /// boot: only a large move back.
    private mutating func detectHostClockJump(_ clock: DesktopClockReading, protecting: Bool) {
        guard let last = lastHostClock else { return }
        let wallDelta = clock.wall.timeIntervalSince(last.wall)
        var drift: TimeInterval?
        if let lastBoot = last.bootSession, let boot = clock.bootSession, lastBoot == boot,
           let lastMono = last.continuousSeconds, let mono = clock.continuousSeconds, mono >= lastMono {
            let value = wallDelta - (mono - lastMono)
            if abs(value) >= Self.clockJumpTolerance { drift = value }
        } else if wallDelta <= -Self.clockJumpTolerance {
            drift = wallDelta
        }
        guard let drift else { return }
        if protecting {
            append(DesktopTamperEvent(kind: .clockJump, start: last.wall, end: clock.wall, driftSeconds: Int(drift.rounded())))
        }
    }

    /// Whether a heartbeat has gone stale while the machine is awake.
    private func isStale(sample: DesktopHeartbeatSample, hostClock: DesktopClockReading) -> Bool {
        if let sampleBoot = sample.bootSession, let hostBoot = hostClock.bootSession {
            if sampleBoot == hostBoot,
               let sampleAwake = sample.awakeSeconds, let hostAwake = hostClock.awakeSeconds,
               hostAwake >= sampleAwake {
                return (hostAwake - sampleAwake) >= Self.staleThreshold
            }
            if sampleBoot != hostBoot {
                // From a previous boot: the filter has had `staleThreshold` of awake time to start.
                if let hostAwake = hostClock.awakeSeconds { return hostAwake >= Self.staleThreshold }
            }
        }
        return hostClock.wall.timeIntervalSince(sample.at) >= Self.staleThreshold
    }

    /// Where a stale gap starts: the last heartbeat in this boot, or about when this boot began
    /// (so a shutdown overnight never counts).
    private func staleGapStart(_ sample: DesktopHeartbeatSample, hostClock: DesktopClockReading) -> Date {
        if let sampleBoot = sample.bootSession, let hostBoot = hostClock.bootSession, sampleBoot != hostBoot,
           let hostAwake = hostClock.awakeSeconds {
            return max(sample.at, hostClock.wall.addingTimeInterval(-hostAwake))
        }
        return sample.at
    }

    private mutating func openGapIfNeeded(startingAt start: Date) {
        guard !hasOpenFilterGap else { return }
        append(DesktopTamperEvent(kind: .filterOff, start: clampedStart(start), end: nil))
    }

    /// A gap never starts before protection began, nor before the end of the previous gap, so two
    /// gaps never overlap and unprotected time never counts.
    private func clampedStart(_ start: Date) -> Date {
        var result = start
        if let since = protectedSince { result = max(result, since) }
        if let lastEnd = events.filter({ $0.kind == .filterOff }).compactMap(\.end).max() { result = max(result, lastEnd) }
        return result
    }

    private mutating func closeOpenGaps(at end: Date) {
        for idx in events.indices where events[idx].kind == .filterOff && events[idx].end == nil {
            events[idx].end = max(events[idx].start, end)
        }
    }

    private mutating func recordUnreadable(at now: Date) {
        if let last = events.last(where: { $0.kind == .heartbeatUnreadable }),
           abs(now.timeIntervalSince(last.start)) < Self.unreadableCooldown {
            return
        }
        append(DesktopTamperEvent(kind: .heartbeatUnreadable, start: now, end: now))
    }

    private mutating func append(_ event: DesktopTamperEvent) {
        events.append(event)
    }
}
