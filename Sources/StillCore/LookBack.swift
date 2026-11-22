import Foundation

/// F5, the private look-back (docs/PRODUCT-ROADMAP.md). Plain figures for the last 7 days, kept on
/// this phone and never sent anywhere. No streaks, scores or comparisons: one period, counted.
///
/// What it holds is deliberately thin: a kind, times, and for a gap which protection item was open or
/// for strict hours which window was set. No app names, sites, URLs or key material. Media re-locks
/// live in their own file, written by the monitor (MediaRelockLog).
public struct LookBackEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// The physical key approved a protected action (pairing checks don't count).
        case keyUse
        /// A "Tighten now" session (F4). From its start to its planned end, or to the moment it ended early.
        case tighten
        /// Strict hours were set (F4). An interval while that window was the setting; `item` is
        /// "startMinute-endMinute". The windows it overlapped are counted from this, once per night.
        case strictHours
        /// A protection-check item was Open. An interval; `item` names it (F3).
        case gap
        /// Screen Time access was found withdrawn while the lock-down was on (build 5, the tamper
        /// record). An interval, from the first time the app saw it off to the first time it saw it
        /// back. OpenBrick's shields need Screen Time access. Timed between the app's looks, like a gap.
        case screenTimeOff
    }

    public var kind: Kind
    public var start: Date
    /// Intervals only. nil while still running (a gap not yet seen closed, a tighten still on).
    public var end: Date?
    /// Gaps: `ProtectionCheck.ItemID.rawValue`. Strict hours: "startMinute-endMinute".
    public var item: String?

    public init(kind: Kind, start: Date, end: Date? = nil, item: String? = nil) {
        self.kind = kind
        self.start = start
        self.end = end
        self.item = item
    }
}

/// The on-device record the look-back counts from. Stored as JSON in the App Group container.
public struct LookBackLedger: Codable, Equatable, Sendable {
    public static let fileName = "look-back.json"
    /// Long enough for any 7-day view, short enough that nothing older lingers.
    public static let keepFor: TimeInterval = 35 * 86400
    /// Hard cap, newest kept.
    public static let maxEvents = 2000

    public private(set) var events: [LookBackEvent]

    public init(events: [LookBackEvent] = []) {
        self.events = events
    }

    public mutating func record(_ kind: LookBackEvent.Kind, at date: Date = Date()) {
        append(LookBackEvent(kind: kind, start: date))
    }

    /// Records a finished or running interval (for example a tighten session).
    public mutating func recordInterval(_ kind: LookBackEvent.Kind, from start: Date, to end: Date?) {
        append(LookBackEvent(kind: kind, start: start, end: end))
    }

    /// Feed every protection-check result from the Protection check screen here. An item newly Open
    /// starts a gap; an item seen closed ends its gap at this check. Gaps are therefore timed between
    /// checks: one that closed in between is counted until the next check saw it closed. An item that
    /// can't be read is never taken as closed: its gap keeps running, and no new gap starts for it.
    public mutating func observeGaps(open items: Set<String>, unreadable: Set<String> = [], at date: Date = Date()) {
        var running = Set<String>()
        for index in events.indices where events[index].kind == .gap && events[index].end == nil {
            guard let item = events[index].item else { continue }
            if items.contains(item) || unreadable.contains(item) { running.insert(item) }
            else { events[index].end = max(date, events[index].start) }
        }
        for item in items.subtracting(running).sorted() {
            append(LookBackEvent(kind: .gap, start: date, item: item))
        }
    }

    /// Feed F4's tighten.json here every time it's saved. `session` is the running session's start
    /// and planned end; `strictWindow` the strict-hours setting, both nil when there's none.
    /// - A session is one interval, keyed by its start. Adding to it (F4 keeps the start) moves its end.
    /// - A recorded session that's gone, or replaced, before its planned end ended early, now.
    /// - Strict hours: the setting is an interval per window. A new window, or none, ends the old one now.
    public mutating func observeTighten(session: DateInterval?, strictWindow: (startMinute: Int, endMinute: Int)?,
                                        at now: Date = Date()) {
        for index in events.indices where events[index].kind == .tighten {
            if let session, events[index].start == session.start {
                events[index].end = session.end
            } else if (events[index].end ?? .distantFuture) > now {
                events[index].end = max(events[index].start, now)
            }
        }
        if let session, !events.contains(where: { $0.kind == .tighten && $0.start == session.start }) {
            append(LookBackEvent(kind: .tighten, start: session.start, end: session.end))
        }
        let window = strictWindow.map { "\($0.startMinute)-\($0.endMinute)" }
        var kept = false
        for index in events.indices where events[index].kind == .strictHours && events[index].end == nil {
            if events[index].item == window { kept = true } else { events[index].end = max(events[index].start, now) }
        }
        if let window, !kept { append(LookBackEvent(kind: .strictHours, start: now, item: window)) }
    }

    /// Feed every Screen Time authorization read here, with whether the lock-down is saved as on.
    /// Off while locked starts an interval if none is running; allowed, or the lock-down released,
    /// ends it now. Access withdrawn while the lock-down is off isn't a tamper and isn't recorded.
    public mutating func observeScreenTimeAccess(allowed: Bool, locked: Bool, at now: Date = Date()) {
        let running = events.indices.filter { events[$0].kind == .screenTimeOff && events[$0].end == nil }
        if !allowed && locked {
            if running.isEmpty { append(LookBackEvent(kind: .screenTimeOff, start: now)) }
        } else {
            for index in running { events[index].end = max(events[index].start, now) }
        }
    }

    /// Ends a running interval that has gone past its kind's longest possible run (a tighten whose
    /// end was never recorded), then drops what ended more than `keepFor` ago. A gap still running
    /// stays: it's still open.
    public mutating func prune(now: Date = Date()) {
        for index in events.indices where events[index].end == nil {
            if let longest = events[index].kind.longestRun, now.timeIntervalSince(events[index].start) > longest {
                events[index].end = events[index].start.addingTimeInterval(longest)
            }
        }
        let cutoff = now.addingTimeInterval(-Self.keepFor)
        events.removeAll { event in
            if event.end == nil && event.kind.isInterval { return false }
            return (event.end ?? event.start) < cutoff
        }
        trim()
    }

    private mutating func append(_ event: LookBackEvent) {
        events.append(event)
        trim()
    }

    /// Keeps at most `maxEvents`, oldest finished events first to go. A running interval is never
    /// dropped, or it would start again later and be undercounted.
    private mutating func trim() {
        var excess = events.count - Self.maxEvents
        guard excess > 0 else { return }
        events.removeAll { event in
            guard excess > 0, !(event.end == nil && event.kind.isInterval) else { return false }
            excess -= 1
            return true
        }
    }

    public static func decode(_ data: Data) throws -> LookBackLedger {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(LookBackLedger.self, from: data)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}

extension LookBackEvent.Kind {
    var isInterval: Bool { self == .tighten || self == .gap || self == .strictHours || self == .screenTimeOff }
    /// The longest a running interval of this kind can really last. F4's longest tighten is "until
    /// tomorrow morning", so 36 hours is a safe ceiling. A gap lasts until a check sees it closed, and
    /// a strict-hours setting until it's changed, so neither has one.
    var longestRun: TimeInterval? { self == .tighten ? 36 * 3600 : nil }
}

/// The figures for one period. A nil figure means this build doesn't count it yet; it's shown as
/// "not counted yet", never as 0.
public struct LookBackSummary: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public let label: String
        public let value: String
    }

    public var period: DateInterval
    public var shieldsShown: Int?
    public var keyUses: Int?
    public var tightenSessions: Int?
    public var tightenTime: TimeInterval?
    /// Nights (or days) strict hours applied: windows the setting overlapped, once per night.
    public var strictHoursApplied: Int?
    public var gaps: Int?
    public var gapTime: TimeInterval?
    public var mediaGateLocks: Int?
    /// Times Screen Time access was found off while locked, and for how long (build 5).
    public var screenTimeOff: Int?
    public var screenTimeOffTime: TimeInterval?

    public static let notCounted = "not counted yet"

    public var rows: [Row] {
        func count(_ value: Int?) -> String { value.map { "\($0)" } ?? Self.notCounted }
        func withTime(_ value: Int?, _ time: TimeInterval?, _ suffix: String) -> String {
            guard let value else { return Self.notCounted }
            guard value > 0, let time else { return "\(value)" }
            return "\(value) · \(LookBack.duration(time)) \(suffix)"
        }
        return [
            Row(label: "shields shown", value: count(shieldsShown)),
            Row(label: "key used", value: count(keyUses)),
            Row(label: "tightened", value: withTime(tightenSessions, tightenTime, "in all")),
            Row(label: "strict hours applied", value: count(strictHoursApplied)),
            Row(label: "gaps found", value: withTime(gaps, gapTime, "open in all")),
            Row(label: "media apps locked again", value: count(mediaGateLocks)),
            Row(label: "Screen Time off while locked", value: withTime(screenTimeOff, screenTimeOffTime, "off in all")),
        ]
    }
}

enum StrictHoursMinutes { static let perDay = 24 * 60 }

public enum LookBack {
    /// The last 7 days: from the start of the day 6 days ago until now.
    public static func lastSevenDays(now: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        return DateInterval(start: start, end: max(now, start))
    }

    /// - Parameters:
    ///   - counted: the kinds this build records. Anything else reads "not counted yet".
    ///   - shieldsPerDay: F1's per-day shield counts (`yyyy-MM-dd` → count), or nil when this build
    ///     has no shield counter.
    ///   - mediaRelocks: the monitor's re-lock times (MediaRelockLog), or nil when this build doesn't
    ///     record them.
    public static func summary(ledger: LookBackLedger, counted: Set<LookBackEvent.Kind>,
                               shieldsPerDay: [String: Int]?, mediaRelocks: [Date]? = nil,
                               now: Date = Date(), calendar: Calendar = .current) -> LookBackSummary {
        let period = lastSevenDays(now: now, calendar: calendar)
        func points(_ kind: LookBackEvent.Kind) -> Int? {
            guard counted.contains(kind) else { return nil }
            return ledger.events.filter { $0.kind == kind && period.contains($0.start) }.count
        }
        func intervals(_ kind: LookBackEvent.Kind) -> (Int, TimeInterval)? {
            guard counted.contains(kind) else { return nil }
            var count = 0, total: TimeInterval = 0
            for event in ledger.events where event.kind == kind {
                let start = event.start, end = max(event.end ?? now, event.start)
                // Any interval that touches the period counts once; only its time inside the period adds up.
                guard end >= period.start, start <= period.end else { continue }
                count += 1
                total += max(0, min(end, period.end).timeIntervalSince(max(start, period.start)))
            }
            return (count, total)
        }
        let tighten = intervals(.tighten), gaps = intervals(.gap), screenTimeOff = intervals(.screenTimeOff)
        return LookBackSummary(period: period,
                               shieldsShown: shieldsPerDay.map { shieldCount(perDay: $0, in: period, calendar: calendar) },
                               keyUses: points(.keyUse),
                               tightenSessions: tighten?.0, tightenTime: tighten?.1,
                               strictHoursApplied: counted.contains(.strictHours) ? strictWindows(ledger, in: period, now: now, calendar: calendar) : nil,
                               gaps: gaps?.0, gapTime: gaps?.1,
                               mediaGateLocks: mediaRelocks.map { dates in dates.filter { period.contains($0) }.count },
                               screenTimeOff: screenTimeOff?.0, screenTimeOffTime: screenTimeOff?.1)
    }

    /// Nights (or days) strict hours applied inside `period`: each window that the setting overlapped,
    /// counted once by the date its window starts. A setting saved part-way through a window counts
    /// that window; changing the window on the same night still counts that night once. Window ends and
    /// starts follow the wall clock of their own day, so daylight saving moves them with the clock.
    static func strictWindows(_ ledger: LookBackLedger, in period: DateInterval, now: Date, calendar: Calendar) -> Int {
        var nights = Set<Date>()
        for event in ledger.events where event.kind == .strictHours {
            let parts = (event.item ?? "").split(separator: "-").compactMap { Int($0) }
            guard parts.count == 2, parts.allSatisfy({ (0..<StrictHoursMinutes.perDay).contains($0) }), parts[0] != parts[1] else { continue }
            let (startMinute, endMinute) = (parts[0], parts[1])
            let setFrom = event.start, setTo = max(event.end ?? now, event.start)
            let low = max(setFrom, period.start), high = min(setTo, period.end)
            guard low < high else { continue }
            // A window that starts the day before `low` can still be running at `low`.
            var day = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: low)) ?? low
            while day <= high {
                let next = calendar.date(byAdding: .day, value: 1, to: day) ?? high.addingTimeInterval(1)
                defer { day = next }
                guard let windowStart = calendar.date(bySettingHour: startMinute / 60, minute: startMinute % 60, second: 0, of: day),
                      let windowEnd = calendar.date(bySettingHour: endMinute / 60, minute: endMinute % 60, second: 0,
                                                    of: endMinute > startMinute ? day : next) else { continue }
                // The part of this window during which this setting was saved, inside the period.
                let from = max(windowStart, low), to = min(windowEnd, high)
                if from < to { nights.insert(calendar.startOfDay(for: windowStart)) }
            }
        }
        return nights.count
    }

    /// Sums F1-style per-day counts for the days inside `period`. Malformed keys are ignored.
    public static func shieldCount(perDay: [String: Int], in period: DateInterval, calendar: Calendar = .current) -> Int {
        // F1 writes its keys with a Gregorian calendar whatever the phone's calendar is (a Buddhist
        // calendar would read 2026 as a year 543 years away). Parse them the same way.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let formatter = DateFormatter()
        formatter.calendar = gregorian
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        var total = 0
        for (key, value) in perDay where value > 0 {
            guard let day = formatter.date(from: key), day >= calendar.startOfDay(for: period.start), day < period.end else { continue }
            total += value
        }
        return total
    }

    /// "under a minute", "45 min", "2 h", "1 h 20 min". Figures, no rounding up of a short gap.
    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "under a minute" }
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }
}
