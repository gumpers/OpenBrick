import Foundation

// Lock screen presence (docs/LOCK-SCREEN.md): what the Lock Screen widgets, StandBy and the Live
// Activity say, which sky and wall they draw, and the widget's timeline. It reads W2's protection
// state model (`ProtectionState`, `ProtectionStateModel`) and adds only the lock screen's words and
// art. Pure and Foundation-only, so the widget extension compiles it directly and it's tested on
// Linux (scripts/test-portable-core.sh).
//
// Nothing here can loosen anything. It reads a `ProtectionState` and returns words and dates.

/// Never stored: the widget and the Live Activity store W2's `ProtectionState` (or their own
/// attributes) and resolve this when drawing, so its synthesized `Codable` is never decoded across
/// app versions.
public struct LockScreenPresence: Codable, Equatable, Hashable, Sendable {
    /// What's true, in order of precedence. Unknown and Screen Time being off come first: neither
    /// may be drawn as on.
    public enum Kind: String, Codable, Sendable {
        /// A file couldn't be read. Never shown as off or as on.
        case unknown
        /// The app saw Screen Time access withdrawn, so iOS dropped every shield.
        case screenTimeOff
        /// Strict hours in force (from their scheduled start, never early).
        case strict
        /// A tighten running.
        case tightened
        /// The lock-down on, nothing stricter now.
        case locked
        /// Strict hours saved but not in force now, with the lock-down off. Deleting apps stays
        /// blocked all day while they're set, so this isn't "off".
        case strictLater
        /// Nothing OpenBrick runs is on.
        case off
    }

    /// The scene's sky (docs/design/DIRECTION.md): night in strict hours, golden while tightened,
    /// day while on, overcast when off.
    public enum Sky: String, Codable, Sendable { case day, gold, night, grey }
    /// The wall: complete, a fresh course on top while tightened, two bricks gone when off (the
    /// app's own off scene).
    public enum Wall: String, Codable, Sendable { case complete, tightened, broken }

    public var kind: Kind
    /// When the window that names the state started, for the Live Activity's range.
    public var since: Date?
    /// When it ends. Nil for strict hours that never go off ("strict all day").
    public var until: Date?
    /// The next strict-hours start, shown when they're set and not on now.
    public var nextStrictStart: Date?
    /// The art. Nil for unknown, which draws the mark only, so it can't be read as on or off.
    public var sky: Sky?
    public var wall: Wall?

    public init(kind: Kind, since: Date? = nil, until: Date? = nil, nextStrictStart: Date? = nil, sky: Sky?, wall: Wall?) {
        self.kind = kind; self.since = since; self.until = until; self.nextStrictStart = nextStrictStart; self.sky = sky; self.wall = wall
    }

    public static let unknown = LockScreenPresence(kind: .unknown, sky: nil, wall: nil)

    /// The Lock Screen widget's WidgetKit kind, shared by the widget and the app's reloads so the two
    /// can't drift apart.
    public static let widgetKind = "openbrick.presence"

    /// A widget timeline entry: the presence from `date` on.
    public struct Entry: Codable, Equatable, Hashable, Sendable {
        public var date: Date
        public var presence: LockScreenPresence
        public init(date: Date, presence: LockScreenPresence) { self.date = date; self.presence = presence }
    }

    // MARK: Deciding

    /// What to show for a protection state at `date`.
    ///
    /// When strict hours and a tighten are both in force, the one that ends later names the state
    /// and gives the time (strict on a tie), so the time shown is never earlier than the end of
    /// whatever is in force now. Another layer may carry on after it (a tighten handing over to
    /// strict hours); the next timeline entry shows that. The sky is night while strict hours are in
    /// force, whichever names it.
    ///
    /// W2's model counts strict hours as in force up to `TightenPlan.earlyStartMinutes` (15 min)
    /// before their scheduled start, matching `TightenPlan.decide`, while the monitor's start wake
    /// fires at the scheduled start for starts up to 23:44 (`TightenPolicy.wake(atMinute:)`). To
    /// never overclaim protection before the shields go up, the lock screen waits until `startedAt`,
    /// so it can lag the shields (safe) but never lead them before the start wake. Strict hours that
    /// never go off have no `startedAt`, so they're never pending. At the end, shields may drop up to
    /// `TightenPlan.endToleranceMinutes` (5 min) before the time shown.
    ///
    /// `date` may be later than the moment `state` was read: a window that has ended by `date` is
    /// treated as gone, so a stale state never shows protection that's over.
    public static func resolve(_ state: ProtectionState, at date: Date) -> LockScreenPresence {
        if state.attention == .screenTimeOff { return LockScreenPresence(kind: .screenTimeOff, sky: .grey, wall: .broken) }
        guard state.isKnown else { return .unknown }

        // A window that has already ended at `date` is gone, whatever the state was read at.
        let tighten = state.tighten.flatMap { window in window.endsAt.map { $0 > date } ?? true ? window : nil }
        let strict = state.strict.flatMap { window in window.endsAt.map { $0 > date } ?? true ? window : nil }
        let pendingStart = strict?.startedAt.flatMap { $0 > date ? $0 : nil }
        let activeStrict = pendingStart == nil ? strict : nil
        let nextStrictStart = pendingStart ?? state.nextStrictStart

        if activeStrict != nil || tighten != nil {
            let wall: Wall = tighten != nil ? .tightened : .complete
            let sky: Sky = activeStrict != nil ? .night : .gold
            let named: (kind: Kind, window: ProtectionState.Window)
            // A missing end never comes: strict hours that never go off outrank any tighten.
            if let tighten,
               activeStrict.map({ (tighten.endsAt ?? .distantFuture) > ($0.endsAt ?? .distantFuture) }) ?? true {
                named = (.tightened, tighten)
            } else {
                named = (.strict, activeStrict!)
            }
            return LockScreenPresence(kind: named.kind, since: named.window.startedAt,
                                      until: named.window.endsAt, sky: sky, wall: wall)
        }
        if state.lockdownOn {
            return LockScreenPresence(kind: .locked, nextStrictStart: nextStrictStart, sky: .day, wall: .complete)
        }
        if state.strictHoursSet {
            return LockScreenPresence(kind: .strictLater, nextStrictStart: nextStrictStart, sky: .day, wall: .complete)
        }
        return LockScreenPresence(kind: .off, sky: .grey, wall: .broken)
    }

    /// The widget timeline from W2's model: one presence for now and one at every change in the
    /// horizon. Reload after the last W2 entry's `nextChange` (the entry added below may sit up to
    /// `earlyStartMinutes` past the horizon, which is fine). W2's entries flip at `earlyStartMinutes` before strict hours (to "strict from") and
    /// again at the scheduled start (`strict.startedAt`); the lock screen shows strict hours only from
    /// `startedAt`, so the early-start entry resolves like the one before it and is dropped. When the
    /// horizon ends inside an early start, an entry is added at `startedAt`. Entries
    /// can be closer than WidgetKit's suggested 5 minutes (a tighten ending just before strict hours
    /// start); WidgetKit then simply swaps them close together.
    public static func timeline(_ entries: [ProtectionState.Entry]) -> [Entry] {
        var out: [Entry] = []
        for (index, entry) in entries.enumerated() {
            let presence = resolve(entry.state, at: entry.date)
            if out.isEmpty || out.last?.presence != presence {
                out.append(Entry(date: entry.date, presence: presence))
            }
            // If this entry is in the early-start buffer before `strict.startedAt`, emit the strict
            // entry at `startedAt` unless another change comes first.
            if entry.state.isKnown, entry.state.attention != .screenTimeOff,
               let start = entry.state.strict?.startedAt, start > entry.date,
               (entry.state.strict?.endsAt).map({ start < $0 }) ?? true {
                // W2 makes the scheduled start a change of its own, so inside the horizon the next
                // entry is already there. Only the last entry (the start just past the horizon or the
                // entry limit, where `nextChange` is the start itself) needs one added.
                let startDue = index + 1 < entries.count ? start < entries[index + 1].date
                                                         : entry.state.nextChange.map { start <= $0 } ?? true
                if startDue {
                    let atStart = resolve(entry.state, at: start)
                    if out.last?.presence != atStart {
                        out.append(Entry(date: start, presence: atStart))
                    }
                }
            }
        }
        return out
    }

    // MARK: Words

    /// The line in bold: "strict until 6:00 am". `time` formats a date for the phone's locale.
    public func headline(time: (Date) -> String) -> String {
        switch kind {
        case .unknown: return "openbrick"
        case .screenTimeOff: return "Screen Time is off"
        case .strict: return until.map { "strict until \(time($0))" } ?? "strict all day"
        case .tightened: return until.map { "tightened until \(time($0))" } ?? "tightened"
        case .locked: return "all locked"
        case .strictLater: return nextStrictStart.map { "strict from \(time($0))" } ?? "strict hours set"
        case .off: return "protection is off"
        }
    }

    /// The quiet line under it.
    public func detail(time: (Date) -> String) -> String {
        switch kind {
        case .unknown: return "can’t read it. tap to check"
        case .screenTimeOff: return "allow it to relock"
        case .strict: return "only your key loosens it"
        // Nothing is shielded yet, but deleting apps stays blocked all day while strict hours are set.
        case .strictLater: return "deleting apps is blocked"
        case .tightened: return "free to add, key to end"
        case .locked: return nextStrictStart.map { "strict at \(time($0))" } ?? "only your key loosens it"
        case .off: return "tap to turn it on"
        }
    }

    /// The inline widget beside the date: a few words at most.
    public func inline(time: (Date) -> String) -> String {
        switch kind {
        case .off: return "protection off"
        default: return headline(time: time)
        }
    }

    /// What VoiceOver reads for the whole widget, as one sentence.
    public func accessibilityLabel(time: (Date) -> String) -> String {
        if kind == .unknown { return "openbrick. can’t read what’s on. tap to check." }
        return "openbrick, \(headline(time: time)). \(detail(time: time))."
    }
}

/// Times on the lock screen, in the phone's locale and lowercase: "6:00 am" or "06:00", never both
/// (DIRECTION.md, voice rule 4). Pass the time zone the timeline was worked out in.
public enum PresenceClock {
    public static func time(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        // ICU puts a narrow no-break space before "AM" in some locales; the app writes a plain one.
        return formatter.string(from: date).lowercased()
            .replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }
}
