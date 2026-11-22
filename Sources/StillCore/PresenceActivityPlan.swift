import Foundation

// The Live Activity's rules (docs/LOCK-SCREEN.md, "The overnight Live Activity" and "Tighten now"):
// what an activity says, and when the app starts, schedules, updates or ends one. Pure and
// Foundation-only, so the app only wires the result to ActivityKit and it's tested on Linux.
//
// Nothing here can loosen anything. It reads what's in force and returns ActivityKit calls.

/// What one OpenBrick Live Activity shows. The window's start is fixed for the activity's life; the
/// end and the quiet line can change by update.
public struct PresenceActivity: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case strict, tightened }

    public var kind: Kind
    /// The window shown as the range ("10:30 pm – 6:00 am"). For a tighten, when it started.
    public var windowStart: Date
    public var windowEnd: Date
    /// The present-tense line ("the wall's up till 6:00 am.", "ending early needs your key."). Only
    /// for spans iOS keeps active to the end, so it can't go false after iOS ends the activity.
    public var quietLine: Bool

    public init(kind: Kind, windowStart: Date, windowEnd: Date, quietLine: Bool) {
        self.kind = kind; self.windowStart = windowStart; self.windowEnd = windowEnd; self.quietLine = quietLine
    }

    // MARK: Words (lowercase, DIRECTION.md)

    public var headline: String { kind == .strict ? "strict hours" : "tightened" }
    public var staleHeadline: String { kind == .strict ? "strict hours are over." : "the tighten is over." }

    /// "10:30 pm – 6:00 am". True whatever state the activity is in.
    public func range(time: (Date) -> String) -> String { "\(time(windowStart)) – \(time(windowEnd))" }

    /// The Lock Screen's quiet line, or nil.
    public func lockScreenLine(time: (Date) -> String) -> String? {
        guard quietLine else { return nil }
        return kind == .strict ? "the wall's up till \(time(windowEnd))." : "ending early needs your key."
    }

    /// The expanded Dynamic Island's quiet line, or nil.
    public var expandedLine: String? { quietLine ? "ending early needs your key." : nil }

    /// What VoiceOver reads, as one sentence.
    public func accessibilityLabel(stale: Bool, time: (Date) -> String) -> String {
        let range = "\(time(windowStart)) to \(time(windowEnd))"
        if stale { return "openbrick, \(staleHeadline) \(range)." }
        let line = lockScreenLine(time: time).map { " \($0)" } ?? ""
        return "openbrick, \(headline), \(range).\(line)"
    }
}

/// When to start, schedule, update and end OpenBrick's Live Activities.
public enum PresenceActivityPlan {
    /// iOS keeps an activity active for at most 8 hours from its own start. A span this long or
    /// shorter (10 minutes' margin) is still active at its end, so it switches to its stale view
    /// on time and may carry the quiet line.
    public static let quietLineLimit: TimeInterval = (7 * 60 + 50) * 60
    /// iOS removes an activity from the Lock Screen at most 12 hours after its own start. Longer
    /// spans get no activity; the widget carries them.
    public static let longestSpan: TimeInterval = 12 * 60 * 60
    /// How long after its start a scheduled activity may still be pending before it's replaced.
    public static let pendingGrace: TimeInterval = 60

    /// A window in force or coming.
    public struct Window: Equatable, Hashable, Sendable {
        public var start: Date
        public var end: Date
        public init(start: Date, end: Date) { self.start = start; self.end = end }
    }

    /// One of OpenBrick's activities as ActivityKit reports it.
    public struct Observed: Equatable, Hashable, Sendable {
        public enum Phase: String, Sendable { case pending, active, stale, ended, dismissed }
        public var id: String
        public var phase: Phase
        /// When iOS's 8 and 12 hours count from: when it started, or its scheduled start.
        public var activityStart: Date
        public var content: PresenceActivity
        public init(id: String, phase: Phase, activityStart: Date, content: PresenceActivity) {
            self.id = id; self.phase = phase; self.activityStart = activityStart; self.content = content
        }
        /// Still on screen as a live activity, or about to be.
        var live: Bool { phase == .pending || phase == .active || phase == .stale }
    }

    /// The app's own note of an activity it started or scheduled, kept in its container, so a
    /// swipe made while the app wasn't running can be told from one that never started.
    public struct Record: Codable, Equatable, Hashable, Sendable {
        public var kind: PresenceActivity.Kind
        public var windowStart: Date
        public var windowEnd: Date
        public init(kind: PresenceActivity.Kind, windowStart: Date, windowEnd: Date) {
            self.kind = kind; self.windowStart = windowStart; self.windowEnd = windowEnd
        }
        func matches(_ content: PresenceActivity) -> Bool { content.kind == kind && content.windowStart == windowStart }
    }

    public enum Action: Equatable, Hashable, Sendable {
        /// Request one now, in the foreground. Stale at the window's end.
        case start(PresenceActivity)
        /// Request one for a future start (`request(…start:)`). Stale at the window's end.
        case schedule(PresenceActivity, at: Date)
        case update(id: String, PresenceActivity)
        /// End with `.immediate`.
        case end(id: String)
    }

    public struct Plan: Equatable, Sendable {
        public var actions: [Action]
        /// The records to keep: one for each activity started or scheduled, until a day after its end.
        public var records: [Record]
    }

    /// The plan for now.
    ///
    /// - `enabled`: the person's switch for the overnight activity (L1) and iOS allowing them.
    /// - `strict`: strict hours in force now, from their scheduled start (never the early start),
    ///   with an end. Strict hours that never go off have no window here and get no activity.
    /// - `nextStrict`: the next strict-hours window, when it starts after now.
    /// - `tighten`: a tighten running now.
    public static func plan(now: Date, enabled: Bool, strict: Window?, nextStrict: Window?, tighten: Window?,
                            observed: [Observed], records: [Record]) -> Plan {
        var actions: [Action] = []
        var keep = records.filter { $0.windowEnd.addingTimeInterval(24 * 60 * 60) > now }
        var live = observed.filter(\.live)

        /// End one. Unless its time has simply passed, its record goes too: an end the app made is
        /// never taken later for the person dismissing it (strict hours removed and put back, a
        /// tighten ended early handing back to strict hours).
        func end(_ activity: Observed, expired: Bool = false) {
            actions.append(.end(id: activity.id))
            live.removeAll { $0.id == activity.id }
            if !expired { keep.removeAll { $0.matches(activity.content) } }
        }
        func record(_ content: PresenceActivity) {
            keep.removeAll { $0.matches(content) }
            keep.append(Record(kind: content.kind, windowStart: content.windowStart, windowEnd: content.windowEnd))
        }

        guard enabled else {
            // Turned off: nothing shows, and nothing is remembered as dismissed for when it's back on.
            for activity in live { end(activity) }
            return Plan(actions: actions, records: [])
        }

        // Anything whose time has passed. iOS would remove it within 12 hours anyway.
        for activity in live where activity.content.windowEnd <= now { end(activity, expired: true) }

        // What should be live now: the window that ends later names it, strict on a tie.
        let leading: (kind: PresenceActivity.Kind, window: Window)?
        switch (strict.flatMap { $0.start <= now && now < $0.end ? $0 : nil }, tighten.flatMap { now < $0.end ? $0 : nil }) {
        case let (s?, t?): leading = t.end > s.end ? (.tightened, t) : (.strict, s)
        case let (s?, nil): leading = (.strict, s)
        case let (nil, t?): leading = (.tightened, t)
        case (nil, nil): leading = nil
        }

        // The current activity.
        let current = live.filter { $0.phase != .pending || $0.activityStart <= now }
        if let leading {
            let match = current.first { $0.content.kind == leading.kind && $0.content.windowStart == leading.window.start }
            for activity in current where activity.id != match?.id { end(activity) }
            if let match {
                if match.phase == .pending && now < match.activityStart.addingTimeInterval(pendingGrace) {
                    // Its start has only just passed; iOS may not have shown it yet. Leave it.
                } else if match.phase == .pending {
                    // Scheduled, its start has passed, and it never showed: replace it now.
                    end(match)
                    if let fresh = fresh(leading.kind, leading.window, from: now) { actions.append(.start(fresh)); record(fresh) }
                } else if match.content.windowEnd != leading.window.end {
                    // Tighten more (or a changed end): update while the span from the activity's own
                    // start still fits the quiet-line limit, else replace it with one counted from now.
                    let span = leading.window.end.timeIntervalSince(match.activityStart)
                    var updated = match.content
                    updated.windowEnd = leading.window.end
                    if span <= quietLineLimit && match.content.quietLine {
                        actions.append(.update(id: match.id, updated)); record(updated)
                    } else {
                        end(match)
                        if let fresh = fresh(leading.kind, leading.window, from: now) { actions.append(.start(fresh)); record(fresh) }
                    }
                }
            } else {
                let dismissed = keep.contains { $0.kind == leading.kind && $0.windowStart == leading.window.start }
                    && !observed.contains { $0.live && $0.content.kind == leading.kind && $0.content.windowStart == leading.window.start }
                if !dismissed, let fresh = fresh(leading.kind, leading.window, from: now) {
                    actions.append(.start(fresh)); record(fresh)
                }
            }
        } else {
            for activity in current { end(activity) }
        }

        // The next strict-hours activity, scheduled for its start.
        let pending = live.filter { $0.phase == .pending && $0.activityStart > now }
        let wanted: PresenceActivity? = nextStrict.flatMap { next in
            guard next.start > now else { return nil }
            return fresh(.strict, next, from: next.start)
        }
        let kept = pending.first { activity in
            guard let wanted else { return false }
            return activity.content == wanted && activity.activityStart == nextStrict?.start
        }
        for activity in pending where activity.id != kept?.id { end(activity) }
        if let wanted, kept == nil, let start = nextStrict?.start {
            actions.append(.schedule(wanted, at: start)); record(wanted)
        }

        return Plan(actions: actions, records: keep)
    }

    /// What's in force and coming, for `plan`, read through W2's model. `read(date)` is the protection
    /// state at that moment (the app passes `ProtectionStateModel.read(directory:…, now: date)`).
    ///
    /// - Unknown (a file couldn't be read): nil, so the app changes nothing. The shields fail closed.
    /// - Screen Time withdrawn: no windows at all, so every activity ends. iOS has dropped the shields,
    ///   and an activity saying "strict hours" would claim more than they give.
    /// - Strict hours count from their scheduled start (`startedAt`), never the early start, as on the
    ///   widget. Strict hours that never go off have no start or end, so they get no activity.
    public static func windows(now: Date, read: (Date) -> ProtectionState) -> (strict: Window?, nextStrict: Window?, tighten: Window?)? {
        let state = read(now)
        if state.attention == .screenTimeOff { return (nil, nil, nil) }
        guard state.isKnown else { return nil }

        func window(_ w: ProtectionState.Window?) -> Window? {
            guard let start = w?.startedAt, let end = w?.endsAt, start < end else { return nil }
            return Window(start: start, end: end)
        }
        let strictWindow = window(state.strict)
        let strictNow = strictWindow.flatMap { $0.start <= now ? $0 : nil }
        let tighten = window(state.tighten).flatMap { now < $0.end ? $0 : nil }

        // The next strict-hours window: one coming on now (inside its early start), else the one
        // after the next start (or after tonight's ends).
        var next = strictWindow.flatMap { $0.start > now ? $0 : nil }
        if next == nil {
            var probe = state.nextStrictStart ?? strictNow?.end
            // At most two hops: past tonight's end to tomorrow's start, then into it.
            for _ in 0..<2 where next == nil {
                guard let at = probe, at > now else { break }
                let later = read(at)
                // Unknown ahead (a file being rewritten): change nothing rather than end tonight's.
                guard later.isKnown else { return nil }
                guard later.attention != .screenTimeOff else { break }
                if let w = window(later.strict), w.start > now, w.start != strictNow?.start {
                    next = w
                } else {
                    probe = later.nextStrictStart.flatMap { $0 > at ? $0 : nil }
                }
            }
        }
        return (strictNow, next, tighten)
    }

    /// A new activity for `window` whose span counts from `start`, or nil when it's over 12 hours.
    static func fresh(_ kind: PresenceActivity.Kind, _ window: Window, from start: Date) -> PresenceActivity? {
        let span = window.end.timeIntervalSince(start)
        guard span > 0, span <= longestSpan else { return nil }
        return PresenceActivity(kind: kind, windowStart: window.start, windowEnd: window.end, quietLine: span <= quietLineLimit)
    }
}
