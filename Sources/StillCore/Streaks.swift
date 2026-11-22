import Foundation

/// Smart streaks (docs/design/SMART-STREAKS.md). A streak counts days without the thing someone is
/// quitting. Days settle themselves from what the phone saw: **verified** when protection was up all
/// day with no tampering, **self-reported** otherwise. A relapse starts a new course and never lowers
/// the longest streak or the total of clean days. Past days can only be edited towards relapse.
///
/// Everything here is on this phone (App Group storage). No URLs, images or sites are kept; the
/// subject's custom name and relapse notes stay on the device and are never sent anywhere.
/// Foundation only, so it runs in `scripts/test-portable-core.sh`.

// MARK: - Settings: the one config point for the maintainer's open choices

/// Each choice below is a **default in use, the maintainer can change** (SMART-STREAKS.md, "Defaults in
/// use"). Change it here, and only here.
public struct StreakSettings: Codable, Equatable, Sendable {
    public enum Look: String, Codable, Sendable { case pip, wallOnly }
    public enum AppLimitPassed: String, Codable, Sendable {
        /// Direct evidence of use the person defined: the streak breaks, with no undo.
        case breakStreak
        /// Ask "still clean?" as for a tamper signal.
        case ask
    }
    public enum UnansweredNoSpare: String, Codable, Sendable {
        /// The day becomes a gap and the streak restarts.
        case restart
        /// The day settles as self-reported.
        case selfReported
    }

    /// Q1: the streak wall is its own wall; the home wall still only means "protection is on".
    public var separateWall: Bool
    /// Q2.
    public var look: Look
    /// Q3: local hour a day ends at (0 = midnight).
    public var dayBoundaryHour: Int
    /// Q4.
    public var appLimitPassed: AppLimitPassed
    /// Q5.
    public var unansweredNoSpare: UnansweredNoSpare
    /// Q6: auto-tighten for a new streak. Turning it on is free; off needs the key.
    public var autoTightenDefault: Bool
    /// Q8.
    public var streakLineOnShield: Bool
    public var streakLineOnLiveActivity: Bool

    public static let defaults = StreakSettings(
        separateWall: true, look: .pip, dayBoundaryHour: 4, appLimitPassed: .breakStreak,
        unansweredNoSpare: .restart, autoTightenDefault: false,
        streakLineOnShield: false, streakLineOnLiveActivity: false)
}

/// Fixed rules from the design, not open questions.
public enum StreakRules {
    /// A "still clean?" question unanswered this long uses a spare, or ends the streak.
    public static let answerWindow: TimeInterval = 48 * 3600
    /// Protection gaps shorter than this are ignored for "verified" (the monitor can wake late).
    public static let ignoredGap: TimeInterval = 5 * 60
    /// Clock corrections smaller than this aren't a jump (same as key recovery).
    public static let clockTolerance: TimeInterval = RecoveryPolicy.clockTolerance
    public static let verifiedDaysPerSpare = 7
    public static let maxSpares = 2
    public static let milestones = [7, 30, 90, 180, 365]
    /// Risky hours come from the person's own relapses only once there are at least this many.
    public static let relapsesBeforeRiskyHours = 3
    /// Proactive control caps, for the evidence wiring (SMART-STREAKS.md, "Proactive control").
    public static let maxNudgesPerDay = 1
    public static let maxAutoTightensPerDay = 3
    public static let autoTightenLength: TimeInterval = 3600
}

// MARK: - Days

/// One streak day: a local calendar date whose day runs from the boundary hour to the next one.
/// Stored as a day number (days since 1970-01-01 of that calendar date), so it's comparable and
/// independent of the time zone once settled.
public struct StreakDay: Codable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public var number: Int
    public init(number: Int) { self.number = number }

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// The streak day `date` falls in, read in `timeZone`. Before the boundary hour it's still the
    /// previous calendar day ("last night").
    public init(containing date: Date, timeZone: TimeZone, boundaryHour: Int) {
        let boundary = min(max(boundaryHour, 0), 23)
        var local = Calendar(identifier: .gregorian)
        local.timeZone = timeZone
        var parts = local.dateComponents([.year, .month, .day, .hour], from: date)
        let hour = parts.hour ?? 0
        parts.hour = 12
        var noon = local.date(from: parts) ?? date
        if hour < boundary { noon = local.date(byAdding: .day, value: -1, to: noon) ?? noon }
        let ymd = local.dateComponents([.year, .month, .day], from: noon)
        let utcDate = Self.utc.date(from: DateComponents(year: ymd.year, month: ymd.month, day: ymd.day))!
        number = Int((utcDate.timeIntervalSince1970 / 86400).rounded(.down))
    }

    /// When this day ends (the next day's boundary), in `timeZone`. A 23- or 25-hour day is one day.
    public func end(timeZone: TimeZone, boundaryHour: Int) -> Date {
        let boundary = min(max(boundaryHour, 0), 23)
        let ymd = Self.utc.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(number + 1) * 86400))
        var local = Calendar(identifier: .gregorian)
        local.timeZone = timeZone
        let parts = DateComponents(year: ymd.year, month: ymd.month, day: ymd.day, hour: boundary)
        return local.date(from: parts)!
    }

    public var next: StreakDay { StreakDay(number: number + 1) }
    public var previous: StreakDay { StreakDay(number: number - 1) }
    public func advanced(_ days: Int) -> StreakDay { StreakDay(number: number + days) }
    public static func < (a: StreakDay, b: StreakDay) -> Bool { a.number < b.number }
    public var description: String { "day#\(number)" }

    /// The weekday name ("tuesday"), for copy. Locale-independent lower-case English, like the app.
    public var weekdayName: String {
        // 1970-01-01 was a thursday.
        ["thursday", "friday", "saturday", "sunday", "monday", "tuesday", "wednesday"][((number % 7) + 7) % 7]
    }
}

/// What a settled day is. "Open" (today) isn't stored; it's any day not yet settled.
public enum StreakDayState: String, Codable, Sendable, CaseIterable {
    /// No relapse, and protection was up all day with no tampering.
    case verified
    /// No relapse, but the phone couldn't vouch for all of it.
    case selfReported
    /// A "still clean?" left unanswered, covered by an earned spare brick.
    case spare
    /// The person said so, or a hard signal (an app limit passed) said so.
    case relapse
    /// A "still clean?" left unanswered with no spare. Ends the streak, with kinder copy than relapse.
    case gap
    /// A tamper signal is waiting for "still clean?".
    case needsYou

    /// Days that keep a streak going.
    public var continuesStreak: Bool { self == .verified || self == .selfReported || self == .spare || self == .needsYou }
    /// Days that count in the total of clean days.
    public var isClean: Bool { self == .verified || self == .selfReported }
}

/// Why a day is a relapse.
public enum StreakRelapseSource: String, Codable, Sendable {
    /// The person said so (including "no, i relapsed").
    case reported
    /// The chosen app's daily limit was passed (DeviceActivity threshold). No undo.
    case appLimit
}

/// The chips on "what happened?". On this phone only; they feed the risky hours.
public enum StreakRelapseChip: String, Codable, Sendable, CaseIterable {
    case lateNight, bored, stressed, alone, sawSomething
}

public struct StreakRelapseNote: Codable, Equatable, Sendable {
    public var chips: [StreakRelapseChip]
    /// Optional free text. Never leaves the phone.
    public var text: String?
    public init(chips: [StreakRelapseChip] = [], text: String? = nil) {
        self.chips = chips
        self.text = text
    }
}

public struct StreakDayRecord: Codable, Equatable, Sendable {
    public var state: StreakDayState
    /// Relapses only.
    public var relapseSource: StreakRelapseSource?
    /// Relapses only: when it was reported (its hour feeds the risky hours).
    public var relapseAt: Date?
    public var note: StreakRelapseNote?
    /// needsYou only: when the question was asked; the answer window runs from here.
    public var askedAt: Date?
    /// Which tamper signals asked the question (for its copy), and how long Screen Time was off.
    public var askedBecause: StreakDayEvidence.Tamper?
    /// A strict-hours night kept or the night tag tapped (a small moon in history).
    public var nightKept: Bool
    /// Near-misses that day (blocks and shields). A count only; never breaks the day.
    public var nearMisses: Int

    public init(state: StreakDayState, relapseSource: StreakRelapseSource? = nil, relapseAt: Date? = nil,
                note: StreakRelapseNote? = nil, askedAt: Date? = nil, askedBecause: StreakDayEvidence.Tamper? = nil,
                nightKept: Bool = false, nearMisses: Int = 0) {
        self.state = state
        self.relapseSource = relapseSource
        self.relapseAt = relapseAt
        self.note = note
        self.askedAt = askedAt
        self.askedBecause = askedBecause
        self.nightKept = nightKept
        self.nearMisses = nearMisses
    }
}

// MARK: - Subjects

public enum StreakSubject: Codable, Equatable, Sendable {
    case porn
    /// One app or category, chosen with Apple's picker (the token lives with the monitor, not here).
    case app(limitMinutes: Int)
    case site
    case doomscrolling(limitMinutes: Int)
    /// Typed by the person and shown exactly as typed. On the person's word only.
    case custom(name: String)

    /// Whether a DeviceActivity limit belongs to this streak. Deleting it, or changing its app,
    /// loosens that limit, so it needs the key.
    public var carriesLimit: Bool {
        switch self {
        case .app, .doomscrolling: return true
        case .porn, .site, .custom: return false
        }
    }
    /// The phone can't see a custom habit, so its days are only ever self-reported.
    public var canBeVerified: Bool {
        if case .custom = self { return false }
        return true
    }
    public var limitMinutes: Int? {
        switch self {
        case .app(let m), .doomscrolling(let m): return m
        default: return nil
        }
    }
    public static let defaultAppLimitMinutes = 0
    public static let defaultDoomscrollLimitMinutes = 30
}

/// What a change to a streak's setup needs.
public enum StreakChangeGate: Equatable, Sendable {
    /// Free: it tightens or loosens nothing.
    case free
    /// Needs a confirmation only (deleting a streak that carries no limit).
    case confirm
    /// Needs the key, the same as any loosening. `effective` is when it applies.
    case key(effective: StreakChangeEffect)
}
public enum StreakChangeEffect: Equatable, Sendable { case now, tomorrow }

public enum StreakChanges {
    /// Lowering a limit is free. Raising one needs the key and starts tomorrow, so it can't rescue today.
    public static func changingLimit(from old: Int, to new: Int) -> StreakChangeGate {
        new <= old ? .free : .key(effective: .tomorrow)
    }
    /// Deleting an app or doomscrolling streak (or swapping its app) removes a limit: key. Others: confirm.
    public static func deleting(_ subject: StreakSubject) -> StreakChangeGate {
        subject.carriesLimit ? .key(effective: .now) : .confirm
    }
    /// Settings that would let a day count more easily need the key: asking instead of breaking on a
    /// passed limit, settling unanswered questions as self-reported, or moving the day boundary while
    /// a streak runs (it stretches the open day).
    public static func changingSettings(from old: StreakSettings, to new: StreakSettings, hasStreaks: Bool) -> StreakChangeGate {
        let loosens = (old.appLimitPassed == .breakStreak && new.appLimitPassed == .ask)
            || (old.unansweredNoSpare == .restart && new.unansweredNoSpare == .selfReported)
            || (hasStreaks && old.dayBoundaryHour != new.dayBoundaryHour)
        return loosens ? .key(effective: .now) : .free
    }
    /// Auto-tighten: on is free, off needs the key.
    public static func settingAutoTighten(to on: Bool) -> StreakChangeGate {
        on ? .free : .key(effective: .now)
    }
}

// MARK: - Evidence

/// What the phone saw for one streak on one past day. The evidence wiring builds this from the
/// tamper record, key uses, shield and checkpoint counts and DeviceActivity events.
public struct StreakDayEvidence: Codable, Equatable, Sendable {
    public struct Tamper: Codable, Equatable, Sendable {
        /// Seconds Screen Time access was off while locked (0 if it wasn't).
        public var screenTimeOff: TimeInterval
        /// Reinstalled while locked.
        public var reinstalled: Bool
        /// The key loosened something covering the subject, or ended a tighten or strict hours early.
        public var keyLoosened: Bool
        /// The app limit was passed and settings say to ask rather than break. A hard signal: a spare
        /// never covers it.
        public var limitReached: Bool
        public init(screenTimeOff: TimeInterval = 0, reinstalled: Bool = false, keyLoosened: Bool = false, limitReached: Bool = false) {
            self.screenTimeOff = screenTimeOff
            self.reinstalled = reinstalled
            self.keyLoosened = keyLoosened
            self.limitReached = limitReached
        }
        public var any: Bool { screenTimeOff > 0 || reinstalled || keyLoosened || limitReached }
    }

    /// The app saw the day: a monitor event or an app open after it ended.
    public var seen: Bool
    /// Total time protection covering the subject was off (short gaps are ignored by the engine).
    public var protectionGap: TimeInterval
    public var tamper: Tamper
    /// App and doomscrolling streaks: the DeviceActivity limit was reached.
    public var limitReached: Bool
    public var nearMisses: Int
    public var nightKept: Bool

    public init(seen: Bool, protectionGap: TimeInterval = 0, tamper: Tamper = Tamper(), limitReached: Bool = false,
                nearMisses: Int = 0, nightKept: Bool = false) {
        self.seen = seen
        self.protectionGap = protectionGap
        self.tamper = tamper
        self.limitReached = limitReached
        self.nearMisses = nearMisses
        self.nightKept = nightKept
    }

    /// The phone didn't see the day (off, or the app never ran).
    public static let unseen = StreakDayEvidence(seen: false)
}

// MARK: - One streak

/// One streak's record. Its mutating rules are internal: the app changes a streak only through
/// `StreakBook`, which supplies the trusted "today" and "now".
public struct Streak: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let subject: StreakSubject
    /// The first day of the streak. Days before it don't exist for this streak.
    public private(set) var startDay: StreakDay
    public private(set) var days: [StreakDay: StreakDayRecord]
    public private(set) var sparesHeld: Int
    /// The day the last spare was earned on. The next needs 7 verified days in a row after it.
    public private(set) var lastSpareEarned: StreakDay?
    /// Never lowered by a relapse or an edit. Counted from settled days only (a day still waiting
    /// for "still clean?" doesn't extend it).
    public private(set) var longestEver: Int
    /// The engine has settled every day from the start up to and including this one.
    public private(set) var settledThrough: StreakDay?
    /// The highest milestone already shown in the current course, and the day it was awarded.
    public private(set) var milestoneShown: Int
    public private(set) var milestoneDay: StreakDay?
    /// Turning it on is free; turning it off needs the key (`StreakBook.setAutoTighten`).
    public private(set) var autoTighten: Bool

    init(id: UUID, subject: StreakSubject, startDay: StreakDay, settings: StreakSettings) {
        self.id = id
        self.subject = subject
        self.startDay = startDay
        self.days = [:]
        self.sparesHeld = 0
        self.lastSpareEarned = nil
        self.longestEver = 0
        self.settledThrough = nil
        self.milestoneShown = 0
        self.milestoneDay = nil
        self.autoTighten = settings.autoTightenDefault
    }

    public func record(for day: StreakDay) -> StreakDayRecord? { days[day] }

    // MARK: Counts (from recorded days only; an unsettled day never counts)

    /// The current course: verified, self-reported and spare days back from the latest recorded day
    /// to the last relapse or gap. A day still waiting for "still clean?" doesn't break the course and
    /// isn't counted until it's answered. A relapse reported today makes it empty ("day 0").
    public var currentRun: [StreakDay] {
        guard var day = days.keys.max() else { return [] }
        var run: [StreakDay] = []
        while day >= startDay, let r = days[day], r.state.continuesStreak {
            if r.state != .needsYou { run.append(day) }
            day = day.previous
        }
        return run.reversed()
    }
    public var current: Int { currentRun.count }
    /// The part of the current course after the latest waiting day: what can't be taken back.
    var confirmedCurrent: Int {
        guard var day = days.keys.max() else { return 0 }
        var n = 0
        while day >= startDay, let r = days[day], r.state.continuesStreak, r.state != .needsYou {
            n += 1
            day = day.previous
        }
        return n
    }
    /// First day of the current non-broken course (including waiting days), or nil after a relapse/gap.
    var courseStart: StreakDay? {
        guard var day = days.keys.max(), let latest = days[day], latest.state.continuesStreak else { return nil }
        var first = day
        while day >= startDay, let r = days[day], r.state.continuesStreak {
            first = day
            day = day.previous
        }
        return first
    }
    /// Every verified or self-reported day, ever. A relapse never lowers it.
    public var totalClean: Int { days.values.filter { $0.state.isClean }.count }
    /// "best": from settled days only, so it never goes down when a waiting day turns into a gap
    /// (while a waiting day is pending, `current` can temporarily sit above `longest` until answered).
    public var longest: Int { longestEver }
    /// "38 of 42 verified": verified days in the current course.
    public var verifiedInCurrent: Int { currentRun.filter { days[$0]?.state == .verified }.count }

    /// The longest run of settled days (verified, self-reported, spare) with no hole.
    func longestSettled() -> Int {
        var best = 0, run = 0
        var previous: StreakDay?
        for day in days.keys.sorted() {
            let r = days[day]!
            let continues = r.state == .verified || r.state == .selfReported || r.state == .spare
            if continues, let p = previous, p.next == day, run > 0 { run += 1 } else { run = continues ? 1 : 0 }
            best = max(best, run)
            previous = day
        }
        return best
    }

    // MARK: Settling (StreakBook only)

    /// Settles one past day from its evidence. A day already recorded (a relapse reported that day)
    /// is left alone. `unverifiable` marks days a clock jump, a reboot gap or a restore touched.
    mutating func settle(_ day: StreakDay, evidence e: StreakDayEvidence, unverifiable: Bool,
                         settings: StreakSettings, at now: Date) {
        guard day >= startDay else { return }
        settledThrough = max(settledThrough ?? day, day)
        guard days[day] == nil else { return }
        var r = StreakDayRecord(state: .selfReported, nightKept: e.nightKept, nearMisses: e.nearMisses)
        let limitHit = subject.carriesLimit && e.limitReached
        // `StreakDayEvidence.limitReached` is the one input for the limit; the tamper flag is output only.
        var tamper = e.tamper
        tamper.limitReached = false
        if limitHit && settings.appLimitPassed == .breakStreak {
            r.state = .relapse
            r.relapseSource = .appLimit
        } else if subject.canBeVerified && (tamper.any || limitHit) {
            // A custom habit is on the person's word whatever the phone saw, so it isn't asked.
            r.state = .needsYou
            r.askedAt = now
            var because = tamper
            because.limitReached = limitHit
            r.askedBecause = because
        } else if subject.canBeVerified && e.seen && !unverifiable && e.protectionGap < StreakRules.ignoredGap {
            r.state = .verified
        }
        put(day, r)
    }

    /// Questions left unanswered past the window use a spare, or end the course (or settle as
    /// self-reported, per settings). A passed app limit is a hard signal: never a spare, always a gap.
    /// Oldest first, so spares go to the earliest day.
    mutating func expireQuestions(settings: StreakSettings, at now: Date, checkClockBack: Bool = true) {
        for day in days.keys.sorted() {
            guard var r = days[day], r.state == .needsYou, let asked = r.askedAt else { continue }
            let age = now.timeIntervalSince(asked)
            // Also expire if the clock moved backwards past when the question was asked (a reboot
            // with the calendar set back can't keep a question open indefinitely).
            guard age >= StreakRules.answerWindow || (checkClockBack && age < -StreakRules.clockTolerance) else { continue }
            let hard = r.askedBecause?.limitReached ?? false
            if !hard && sparesHeld > 0 {
                sparesHeld -= 1
                r.state = .spare
            } else if hard || settings.unansweredNoSpare == .restart {
                r.state = .gap
            } else {
                r.state = .selfReported
            }
            put(day, r)
        }
    }

    /// When a reboot rolls the calendar back behind a time already observed, any question asked
    /// before that time can't keep its 48 h window from the rolled-back clock.
    mutating func expireQuestionsForClockRollback(before trusted: Date) {
        for day in days.keys where days[day]?.state == .needsYou {
            if let asked = days[day]?.askedAt, asked <= trusted {
                days[day]?.askedAt = .distantPast
            }
        }
    }

    /// "still clean?" → yes, inside the answer window. Only a day waiting for that answer can become
    /// clean, and only self-reported.
    mutating func answerStillClean(_ day: StreakDay, at now: Date) -> Bool {
        guard var r = days[day], r.state == .needsYou, let asked = r.askedAt else { return false }
        let age = now.timeIntervalSince(asked)
        guard age >= -StreakRules.clockTolerance, age < StreakRules.answerWindow else { return false }
        r.state = .selfReported
        put(day, r)
        return true
    }

    /// "i relapsed" for `day`: today, or an earlier day, since edits only go towards relapse.
    mutating func reportRelapse(on day: StreakDay, today: StreakDay, at now: Date, note: StreakRelapseNote?) -> Bool {
        guard day >= startDay, day <= today else { return false }
        if var existing = days[day], existing.state == .relapse {
            guard let note else { return false }
            existing.note = note
            days[day] = existing
            return true
        }
        var r = days[day] ?? StreakDayRecord(state: .relapse)
        r.state = .relapse
        r.relapseSource = .reported
        // Only a same-day report has a time worth learning risky hours from.
        r.relapseAt = day == today ? now : nil
        r.note = note
        r.askedAt = nil
        put(day, r)
        return true
    }

    /// The milestone to show now, once per course, counted on days that can't be taken back.
    /// `allowed` is false when the latest settled day was touched by a clock jump or reboot gap; the
    /// milestone then waits for a day that wasn't.
    mutating func takeMilestone(allowed: Bool) -> Int? {
        let start = courseStart
        if start == nil || (start != nil && milestoneDay.map({ start! > $0 }) ?? false) {
            milestoneShown = 0
            milestoneDay = nil
        }
        let inCourse = StreakRules.milestones.last { $0 <= current } ?? 0
        if inCourse < milestoneShown { milestoneShown = inCourse }
        let reached = StreakRules.milestones.last { $0 <= confirmedCurrent } ?? 0
        guard allowed, reached > milestoneShown else { return nil }
        milestoneShown = reached
        milestoneDay = days.keys.max()
        return reached
    }

    mutating func setAutoTighten(_ on: Bool) { autoTighten = on }

    private mutating func put(_ day: StreakDay, _ r: StreakDayRecord) {
        days[day] = r
        // Spares: one per 7 verified days in a row, at most 2, read from the records so a waiting,
        // self-reported or relapse day anywhere in the 7 breaks the run.
        if r.state == .verified {
            var run = 0
            var d = day
            while days[d]?.state == .verified, lastSpareEarned.map({ d > $0 }) ?? true {
                run += 1
                d = d.previous
            }
            if run >= StreakRules.verifiedDaysPerSpare {
                sparesHeld = min(StreakRules.maxSpares, sparesHeld + 1)
                lastSpareEarned = day
            }
        }
        longestEver = max(longestEver, longestSettled())
    }

    /// A streak restored from an export: the file could have been edited, so every day comes back
    /// self-reported at best, spares start again, the longest is recomputed from the days, and the
    /// start can't sit before the first recorded day.
    func restoredFromExport() -> Streak {
        var copy = self
        copy.days = days.mapValues { r in
            var r = r
            if r.state == .verified { r.state = .selfReported }
            // A waiting question's time could have been edited: it expires at the first settle.
            if r.state == .needsYou { r.askedAt = .distantPast }
            return r
        }
        copy.sparesHeld = 0
        copy.lastSpareEarned = copy.days.keys.max()
        if let first = copy.days.keys.min(), first > copy.startDay { copy.startDay = first }
        copy.longestEver = copy.longestSettled()
        copy.milestoneShown = StreakRules.milestones.last { $0 <= copy.confirmedCurrent } ?? 0
        copy.milestoneDay = copy.milestoneShown > 0 ? copy.days.keys.max() : nil
        return copy
    }

    /// Hours (0–23) of the person's own same-day relapse reports, once there are enough of them.
    /// The night window is added by the caller from strict hours.
    public func riskyHours(timeZone: TimeZone) -> Set<Int> {
        let times = days.values.compactMap { $0.relapseSource == .reported ? $0.relapseAt : nil }
        guard times.count >= StreakRules.relapsesBeforeRiskyHours else { return [] }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        return Set(times.map { c.component(.hour, from: $0) })
    }
}

// MARK: - The book: every streak plus the clock it trusts

/// All of the person's streaks, stored as JSON in the App Group container. Every change goes
/// through here, so "today" and "now" always come from the trusted clock, never the caller.
public struct StreakBook: Codable, Equatable, Sendable {
    public static let fileName = "streaks.json"

    /// Change with `changeSettings`; loosening ones need the key.
    public private(set) var settings: StreakSettings
    public private(set) var streaks: [Streak]
    /// The last clock reading, and the latest time the book has credited.
    public private(set) var lastReading: RecoveryClockReading?
    public private(set) var trustedNow: Date?
    /// The first day not yet over, the time zone it started in, and when it started (the previous
    /// day's end). It ends at its boundary in that zone, so changing time zone never ends a day
    /// early, counts one twice, or leaves a gap or overlap between consecutive evidence windows.
    public private(set) var openDay: StreakDay?
    public private(set) var openZone: String?
    public private(set) var openStart: Date?
    /// Days touched by a clock jump, a reboot gap or a restore: never verified.
    public private(set) var unverifiableDays: [ClosedRangeCodable] = []
    /// How far the calendar ran ahead of trusted time at the last reading, so a calendar left fast
    /// marks days once, not at every reading.
    private(set) var lastSkew: TimeInterval = 0
    /// The exact window of each day that has ended but isn't settled for every streak yet, in the
    /// zone it started in, for the evidence lookups.
    public private(set) var closedWindows: [StreakDay: DateInterval] = [:]
    /// A random value also kept in storage that isn't backed up (see `checkAnchor`). A restored
    /// device backup brings the file back without it, so every day comes back self-reported.
    public private(set) var anchor: String?

    public init(settings: StreakSettings = .defaults) {
        self.settings = settings
        self.streaks = []
    }

    /// Compares the book's anchor with the one kept in storage that isn't backed up (like key
    /// recovery). If they differ — a restored device backup, or that storage was cleared — every
    /// day comes back self-reported via `restoredFromExport()`. Returns whether the anchor changed,
    /// meaning the caller must store `replacement` in non-backed-up storage and save the book.
    @discardableResult
    public mutating func checkAnchor(_ stored: String?, replacement: String) -> Bool {
        if let anchor, anchor == stored { return false }
        self = restoredFromExport()
        anchor = replacement
        return true
    }

    /// Today by the trusted clock (nil before the first settle).
    public var today: StreakDay? { openDay }

    public func streak(_ id: UUID) -> Streak? { streaks.first { $0.id == id } }

    public func day(containing date: Date, timeZone: TimeZone) -> StreakDay {
        StreakDay(containing: date, timeZone: timeZone, boundaryHour: settings.dayBoundaryHour)
    }

    /// Changes the settings. Loosening ones need the key (`StreakChanges.changingSettings`).
    @discardableResult
    public mutating func changeSettings(_ new: StreakSettings, keyApproved: Bool) -> Bool {
        guard (0..<24).contains(new.dayBoundaryHour) else { return false }
        if case .key = StreakChanges.changingSettings(from: settings, to: new, hasStreaks: !streaks.isEmpty), !keyApproved { return false }
        settings = new
        return true
    }

    /// Starts a streak today by the trusted clock. Auto-tighten starts at its default.
    @discardableResult
    public mutating func start(_ subject: StreakSubject, at reading: RecoveryClockReading, timeZone: TimeZone, id: UUID = UUID()) -> Streak {
        observe(reading, timeZone: timeZone)
        let s = Streak(id: id, subject: subject, startDay: openDay!, settings: settings)
        streaks.append(s)
        return s
    }

    /// "i relapsed", for today or (an edit) an earlier day. Never a later one.
    @discardableResult
    public mutating func reportRelapse(_ id: UUID, on day: StreakDay? = nil, note: StreakRelapseNote? = nil,
                                       at reading: RecoveryClockReading, timeZone: TimeZone) -> Bool {
        observe(reading, timeZone: timeZone)
        guard let today = openDay, let now = trustedNow, let i = streaks.firstIndex(where: { $0.id == id }) else { return false }
        return streaks[i].reportRelapse(on: day ?? today, today: today, at: now, note: note)
    }

    /// "still clean?" → yes.
    @discardableResult
    public mutating func answerStillClean(_ id: UUID, day: StreakDay, at reading: RecoveryClockReading, timeZone: TimeZone) -> Bool {
        observe(reading, timeZone: timeZone)
        guard let now = trustedNow, let i = streaks.firstIndex(where: { $0.id == id }) else { return false }
        return streaks[i].answerStillClean(day, at: now)
    }

    /// On is free; off needs the key.
    @discardableResult
    public mutating func setAutoTighten(_ id: UUID, on: Bool, keyApproved: Bool) -> Bool {
        guard let i = streaks.firstIndex(where: { $0.id == id }) else { return false }
        if case .key = StreakChanges.settingAutoTighten(to: on), !keyApproved { return false }
        streaks[i].setAutoTighten(on)
        return true
    }

    /// Deleting a streak drops its days and counts with it. One carrying an app limit needs the key.
    @discardableResult
    public mutating func delete(_ id: UUID, keyApproved: Bool) -> Bool {
        guard let s = streak(id) else { return false }
        if case .key = StreakChanges.deleting(s.subject), !keyApproved { return false }
        streaks.removeAll { $0.id == id }
        return true
    }

    /// Credits time the way key recovery does: within one boot only the continuous clock counts, so
    /// the calendar can't push days forward (in one jump or many small ones), and a calendar set back
    /// doesn't stop the clock either. Across a reboot nothing better than the calendar exists, so it's
    /// believed, but every day the unseen stretch touched is marked unverifiable.
    mutating func credit(_ reading: RecoveryClockReading, timeZone: TimeZone) -> (now: Date, jump: (from: Date, to: Date)?, rolledBackBefore: Date?) {
        guard let last = lastReading, let trusted = trustedNow else {
            lastReading = reading
            trustedNow = reading.wall
            return (reading.wall, nil, nil)
        }
        // When either boot session is unknown, the continuous clock alone decides (like key
        // recovery): fail closed so a clock jump can't settle days early if sysctl fails.
        let sessionsDiffer = reading.bootSession != nil && last.bootSession != nil && reading.bootSession != last.bootSession
        let sameBoot = !sessionsDiffer && reading.sinceBoot >= last.sinceBoot
        let credited: Date
        var jump: (from: Date, to: Date)?
        var rolledBackBefore: Date?
        if sameBoot {
            credited = trusted.addingTimeInterval(reading.sinceBoot - last.sinceBoot)
            let skew = reading.wall.timeIntervalSince(credited)
            if skew > StreakRules.clockTolerance && skew - lastSkew > StreakRules.clockTolerance {
                jump = (credited, reading.wall)
                // Only advance `lastSkew` when a jump is actually recorded, so repeated small
                // nudges under `clockTolerance` can't creep past the threshold unmarked.
                lastSkew = skew
            } else if skew < lastSkew {
                lastSkew = max(0, skew)
            }
        } else {
            // The calendar is all there is. Believed both ways, so a calendar put right after a jump
            // brings trusted time back (days already over stay over; "today" never moves back).
            credited = reading.wall
            if reading.wall.timeIntervalSince(trusted) - reading.sinceBoot > StreakRules.clockTolerance {
                jump = (trusted, reading.wall)
            }
            if reading.wall < trusted.addingTimeInterval(-StreakRules.clockTolerance) {
                rolledBackBefore = trusted
            }
            lastSkew = 0
        }
        lastReading = reading
        trustedNow = credited
        return (credited, jump, rolledBackBefore)
    }

    private mutating func markUnverifiable(_ a: StreakDay, _ b: StreakDay) {
        guard a <= b else { return }
        if let last = unverifiableDays.last, a.number <= last.upper.number + 1, b >= last.lower {
            unverifiableDays[unverifiableDays.count - 1] = ClosedRangeCodable(min(a, last.lower), max(b, last.upper))
        } else {
            unverifiableDays.append(ClosedRangeCodable(a, b))
        }
    }

    func isUnverifiable(_ day: StreakDay) -> Bool {
        unverifiableDays.contains { $0.lower <= day && day <= $0.upper }
    }

    /// Credits the clock and moves "today" on past every day that has ended, without settling.
    /// The monitor extension should call this on its events too, so trusted time stays fresh and a
    /// reboot is measured from the last time anything ran, not the last app open.
    @discardableResult
    public mutating func observe(_ reading: RecoveryClockReading, timeZone: TimeZone) -> Date {
        let firstReading = trustedNow == nil
        let beforeOpen = openDay
        let (now, jump, rolledBackBefore) = credit(reading, timeZone: timeZone)
        if let rolledBackBefore {
            for i in streaks.indices {
                streaks[i].expireQuestionsForClockRollback(before: rolledBackBefore)
            }
        }
        if openDay == nil {
            let d = day(containing: now, timeZone: timeZone)
            openDay = d
            openZone = timeZone.identifier
            openStart = d.previous.end(timeZone: timeZone, boundaryHour: settings.dayBoundaryHour)
        }
        var open = openDay!
        let initialZone = openZone.flatMap(TimeZone.init(identifier:)) ?? timeZone
        var start = openStart ?? open.previous.end(timeZone: initialZone, boundaryHour: settings.dayBoundaryHour)
        while true {
            let zone = (open == openDay ? openZone.flatMap(TimeZone.init(identifier:)) : nil) ?? timeZone
            let end = open.end(timeZone: zone, boundaryHour: settings.dayBoundaryHour)
            guard now >= end else { break }
            let clampedEnd = max(start, end)
            closedWindows[open] = DateInterval(start: start, end: clampedEnd)
            start = clampedEnd
            open = open.next
        }
        if open != openDay {
            openDay = open
            openZone = timeZone.identifier
            openStart = start
        }
        let afterOpen = openDay!
        let todayInZone = day(containing: now, timeZone: timeZone)
        if let jump {
            let lo = [beforeOpen, day(containing: jump.from, timeZone: timeZone), todayInZone].compactMap { $0 }.min()!
            let hi = max(afterOpen, max(day(containing: jump.to, timeZone: timeZone), todayInZone))
            markUnverifiable(lo, hi)
        }
        if let rolledBackBefore {
            let rolledDay = day(containing: rolledBackBefore, timeZone: timeZone)
            let lo = [beforeOpen, rolledDay, todayInZone].compactMap { $0 }.min()!
            let hi = max(afterOpen, max(rolledDay, todayInZone))
            markUnverifiable(lo, hi)
        }
        if firstReading && (beforeOpen != nil || !streaks.isEmpty) {
            // After a restore: every unsettled day through the first reading wasn't watched.
            let earliestUnsettled = streaks.map { max($0.startDay, $0.settledThrough?.next ?? $0.startDay) }.min()
            let lo = [earliestUnsettled, beforeOpen, todayInZone].compactMap { $0 }.min()!
            let hi = max(afterOpen, todayInZone)
            markUnverifiable(lo, hi)
        }
        return now
    }

    /// Settles every day that has ended by trusted time, for every streak, and expires unanswered
    /// questions. Days the phone didn't see settle as self-reported, never verified. Returns what
    /// changed, for notifications.
    @discardableResult
    public mutating func settle(at reading: RecoveryClockReading, timeZone: TimeZone,
                                evidence: (Streak, StreakDay, DateInterval) -> StreakDayEvidence?) -> [StreakSettleEvent] {
        let now = observe(reading, timeZone: timeZone)
        let open = openDay!

        var events: [StreakSettleEvent] = []
        for i in streaks.indices {
            let before = streaks[i]
            var d = max(before.startDay, before.settledThrough?.next ?? before.startDay)
            while d < open {
                let window = closedWindows[d] ?? DateInterval(
                    start: d.previous.end(timeZone: timeZone, boundaryHour: settings.dayBoundaryHour),
                    end: d.end(timeZone: timeZone, boundaryHour: settings.dayBoundaryHour))
                // Expire pending questions chronologically before settling later days, so future
                // verified days can't earn a spare to rescue an already-expired question.
                streaks[i].expireQuestions(settings: settings, at: min(window.end, now), checkClockBack: false)
                streaks[i].settle(d, evidence: evidence(streaks[i], d, window) ?? .unseen,
                                  unverifiable: isUnverifiable(d), settings: settings, at: now)
                d = d.next
            }
            streaks[i].expireQuestions(settings: settings, at: now, checkClockBack: true)
            let after = streaks[i]
            for day in after.days.keys.sorted() {
                guard let r = after.days[day], before.days[day]?.state != r.state else { continue }
                switch r.state {
                case .needsYou: events.append(.askStillClean(streak: after.id, day: day, because: r.askedBecause ?? .init()))
                case .spare: events.append(.spareUsed(streak: after.id, day: day))
                case .gap: events.append(.gap(streak: after.id, day: day))
                case .relapse where r.relapseSource == .appLimit: events.append(.limitPassed(streak: after.id, day: day))
                default: break
                }
            }
            let clean = streaks[i].settledThrough.map { !isUnverifiable($0) } ?? true
            if let m = streaks[i].takeMilestone(allowed: clean) { events.append(.milestone(streak: after.id, days: m)) }
        }
        let oldest = streaks.compactMap(\.settledThrough).min() ?? open.previous
        closedWindows = closedWindows.filter { $0.key > oldest }
        return events
    }

    /// A book restored from an export: every streak via `Streak.restoredFromExport`. Clock trust starts
    /// again, and every day from the export's last settled day to the first reading after the restore
    /// is marked unverifiable. Known limit: a calendar set forward at that first reading settles those
    /// days early, as self-reported (SMART-STREAKS.md, "Edge cases").
    public func restoredFromExport() -> StreakBook {
        // Settings in the file could have been edited to loosen the rules: only the look carries over.
        var restoredSettings = StreakSettings.defaults
        restoredSettings.look = settings.look
        var b = StreakBook(settings: restoredSettings)
        b.streaks = streaks.map { $0.restoredFromExport() }
        let settled = b.streaks.compactMap(\.settledThrough).max()
        b.openDay = b.streaks.isEmpty ? nil : (settled?.next ?? openDay)
        b.openZone = b.openDay == nil ? nil : openZone
        return b
    }
}

public struct ClosedRangeCodable: Codable, Equatable, Sendable {
    public var lower: StreakDay
    public var upper: StreakDay
    public init(_ lower: StreakDay, _ upper: StreakDay) { self.lower = lower; self.upper = upper }
}

public enum StreakSettleEvent: Equatable, Sendable {
    case askStillClean(streak: UUID, day: StreakDay, because: StreakDayEvidence.Tamper)
    case spareUsed(streak: UUID, day: StreakDay)
    case gap(streak: UUID, day: StreakDay)
    case limitPassed(streak: UUID, day: StreakDay)
    case milestone(streak: UUID, days: Int)
}

// MARK: - Copy (lower case, plain, no shame; COPY.md)

public enum StreakCopy {
    public static func figure(current: Int) -> String { "day \(current)" }
    /// "best 61 · 214 clean"
    public static func line(longest: Int, totalClean: Int) -> String { "best \(longest) · \(totalClean) clean" }
    /// "38 of 42 verified"
    public static func verified(_ v: Int, of n: Int) -> String { "\(v) of \(n) verified" }
    /// After a relapse the big figure is the total, so the screen never reads as zero.
    public static func afterRelapse(totalClean: Int) -> (figure: String, line: String) {
        ("\(totalClean) clean \(totalClean == 1 ? "day" : "days")", "day 0 · a new course")
    }
    public static let relapseThanks = "thanks for being honest."
    public static let whatHappened = "what happened?"
    public static let gap = "missed a day. the wall's still here."
    public static let customOnYourWord = "openbrick can't see this one. it's on your word."
    public static let verifiedMeaning = "verified · protection was up all day"
    public static func spareCovered(_ day: StreakDay) -> String { "a spare brick covered \(day.weekdayName)." }
    public static func milestone(_ days: Int) -> String { "\(days) days." }

    /// "Screen Time was off for 2 h. still clean?"
    public static func stillClean(_ t: StreakDayEvidence.Tamper) -> String {
        if t.screenTimeOff > 0 { return "Screen Time was off for \(duration(t.screenTimeOff)). still clean?" }
        if t.reinstalled { return "openbrick was reinstalled. still clean?" }
        if t.limitReached { return "you went past your limit. still clean?" }
        if t.keyLoosened { return "the key opened things up. still clean?" }
        return "still clean?"
    }

    static func duration(_ s: TimeInterval) -> String {
        let minutes = max(1, Int((s / 60).rounded()))
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }
}
