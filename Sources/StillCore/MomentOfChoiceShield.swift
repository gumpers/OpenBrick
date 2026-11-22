import Foundation

// F1, the moment-of-choice shield (docs/PRODUCT-ROADMAP.md). When Screen Time shields a blocked app
// or website, OpenBrick's ShieldConfiguration extension shows the reason the person wrote for
// themselves, one quiet line and a single Close button. Nothing on the shield can unblock anything.
//
// Foundation only. This file is compiled into StillCore, into the ShieldConfiguration extension
// (which reads the reason and counts shields) and into the portable Linux test run, so the app and
// the extension read and write the same App Group defaults with the same rules. `ShieldCause` uses
// `LockdownState` and `MediaAppGate` from Lockdown.swift, which the extension compiles too.

/// The App Group defaults the app and the shield extensions share. Each key is listed in
/// `scripts/check-app-group-keys.py`.
public enum ShieldDefaultsKey {
    /// The person's reason, trimmed, at most `CommitmentReason.maxLength` characters.
    public static let reason = "still.shield.reason"
    /// Shields shown per day: a JSON object of `yyyy-MM-dd` → count. Nothing else.
    public static let shownByDay = "still.shield.shownByDay"
    public static let all = [reason, shownByDay]
}

/// The small part of `UserDefaults` the shield code uses, so tests can pass an in-memory store.
/// The app and the extension each declare `UserDefaults` conformance where they use it, so StillCore
/// itself never touches defaults (and needs no privacy manifest of its own).
public protocol ShieldDefaults: AnyObject {
    func string(forKey defaultName: String) -> String?
    func data(forKey defaultName: String) -> Data?
    func set(_ value: Any?, forKey defaultName: String)
    func removeObject(forKey defaultName: String)
}

/// What the person wrote for themselves at setup, in their own words. It's shown on the shield
/// verbatim, apart from the whitespace trimmed from its ends.
public struct CommitmentReason: Equatable, Sendable {
    /// Characters, as a person counts them (grapheme clusters, so an emoji is one).
    public static let maxLength = 280

    public let text: String

    /// The reason as it will be stored, or nil when nothing is left after trimming.
    /// Text over the limit is cut to `maxLength` characters, then trimmed again.
    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let limited = String(trimmed.prefix(Self.maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limited.isEmpty else { return nil }
        text = limited
    }

    /// Characters left before the limit, for the editor. Negative when over.
    public static func remaining(for raw: String) -> Int {
        maxLength - raw.trimmingCharacters(in: .whitespacesAndNewlines).count
    }

    /// The stored reason, if there is one. A stored value that no longer meets the rules (written
    /// by hand, or by an older build) is normalised the same way rather than shown as is.
    public static func load(from defaults: ShieldDefaults) -> CommitmentReason? {
        defaults.string(forKey: ShieldDefaultsKey.reason).flatMap(CommitmentReason.init)
    }

    /// Saves the reason, or removes it when `raw` is blank. Returns what was stored.
    @discardableResult
    public static func save(_ raw: String, to defaults: ShieldDefaults) -> CommitmentReason? {
        let reason = CommitmentReason(raw)
        if let reason {
            defaults.set(reason.text, forKey: ShieldDefaultsKey.reason)
        } else {
            defaults.removeObject(forKey: ShieldDefaultsKey.reason)
        }
        return reason
    }
}

/// The words on the shield. The extension maps them onto `ShieldConfiguration`; colours come from
/// `ShieldPalette`. There is only one button, and it closes.
public struct ShieldContent: Equatable, Sendable {
    /// The large line: the person's reason, or `fallbackTitle` when they haven't written one.
    public let title: String
    /// The quiet line under it.
    public let subtitle: String
    public let closeTitle: String
    /// Whether `title` is the person's own words.
    public let showsReason: Bool

    public static let quietLine = "blocked, as you asked."
    public static let fallbackTitle = "this can wait."
    public static let close = "close"

    /// The media gate's line, when an app is shielded because the media filter isn't ready.
    public static let mediaGateTitle = "this app stays locked until the media filter is ready."
    public static let mediaGateCheck = "check the filter in openbrick."

    public static func make(reason: CommitmentReason?, cause: ShieldCause = .commitment) -> ShieldContent {
        switch cause {
        case .commitment:
            return ShieldContent(title: reason?.text ?? fallbackTitle, subtitle: quietLine, closeTitle: close, showsReason: reason != nil)
        case .mediaGate:
            // The person's reason still comes with it, under the line that says why.
            let subtitle = reason.map { $0.text + "\n\n" + mediaGateCheck } ?? mediaGateCheck
            return ShieldContent(title: mediaGateTitle, subtitle: subtitle, closeTitle: close, showsReason: reason != nil)
        }
    }
}

/// Why an app is shielded, as far as the shield can tell. Display only: neither answer opens anything.
public enum ShieldCause: Equatable, Sendable {
    /// The lock-down the person set up, or anything the shield can't attribute.
    case commitment
    /// Only the media gate: the app is one of the media apps and the gate is shielding now.
    case mediaGate

    /// `inMediaApps` and `inLockdownApps` say whether the shielded app's token is in each saved
    /// selection; nil when it couldn't be read. Anything unread or unclear is `.commitment`, so the
    /// fallback is always the plain reason shield. An app in the lock-down's own choice is
    /// `.commitment` even when the gate is shielding too, because it would be locked either way.
    public static func decide(state: LockdownState?, inMediaApps: Bool?, inLockdownApps: Bool?,
                              now: Date = Date()) -> ShieldCause {
        guard let state, inMediaApps == true, inLockdownApps == false,
              MediaAppGate.decide(state, now: now).shields else { return .commitment }
        return .mediaGate
    }
}

/// The brand tokens the shield uses, as 0xRRGGBB. They must match `StillDesign.Colour` in
/// `Sources/StillApp/StillDesign.swift`; `scripts/check-ui-copy.py` compares them.
public enum ShieldPalette {
    public struct Pair: Equatable, Sendable {
        public let light: UInt32
        public let dark: UInt32
    }
    public static let paper = Pair(light: 0xFFFFFF, dark: 0x0F1117)
    public static let ink = Pair(light: 0x16161B, dark: 0xF3F1EC)
    public static let quiet = Pair(light: 0x4A4852, dark: 0xB7B4BF)
    /// The shield's background (StillDesign.Colour.wash) and the three bricks of its icon (StillDesign.Scene.day).
    public static let wash = Pair(light: 0xF5F3EE, dark: 0x191C25)
    public static let bricks = [Pair(light: 0xC2502F, dark: 0xA9472C), Pair(light: 0xB0432A, dark: 0x964029), Pair(light: 0xCF6243, dark: 0xB85A3E)]
}

/// Shields shown per day, counted on the phone. It stores a calendar date and a number, and no app
/// name, bundle identifier, domain or URL: `record` takes no argument that could carry one.
/// Days older than `retainedDays` are dropped whenever it's written.
public enum ShieldShownCounter {
    public static let retainedDays = 30

    /// Adds one to today's count and prunes old days. Returns the counts as stored.
    @discardableResult
    public static func record(at now: Date = Date(), calendar: Calendar = .current, in defaults: ShieldDefaults) -> [String: Int] {
        let calendar = gregorian(like: calendar)
        var counts = load(from: defaults)
        let today = dayKey(now, calendar: calendar)
        counts[today, default: 0] += 1
        counts = pruned(counts, now: now, calendar: calendar)
        if let data = try? JSONEncoder().encode(counts) {
            defaults.set(data, forKey: ShieldDefaultsKey.shownByDay)
        }
        return counts
    }

    /// The stored counts, keeping only entries that are a well-formed date with a positive count.
    public static func load(from defaults: ShieldDefaults) -> [String: Int] {
        guard let data = defaults.data(forKey: ShieldDefaultsKey.shownByDay),
              let decoded = try? JSONDecoder().decode([String: Int].self, from: data) else { return [:] }
        return decoded.filter { isDayKey($0.key) && $0.value > 0 }
    }

    /// One day's count, for the app to show later (F5).
    public static func count(on day: Date, calendar: Calendar = .current, in defaults: ShieldDefaults) -> Int {
        load(from: defaults)[dayKey(day, calendar: gregorian(like: calendar))] ?? 0
    }

    /// Day keys are Gregorian dates in the phone's time zone, whatever calendar the phone shows.
    static func gregorian(like calendar: Calendar) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }

    /// Keeps today and the 29 days before it. Anything else, including a day in the future after
    /// the clock went back, is dropped.
    static func pruned(_ counts: [String: Int], now: Date, calendar: Calendar) -> [String: Int] {
        let today = dayKey(now, calendar: calendar)
        let start = calendar.startOfDay(for: now)
        guard let first = calendar.date(byAdding: .day, value: -(retainedDays - 1), to: start) else { return counts }
        let oldest = dayKey(first, calendar: calendar)
        // yyyy-MM-dd sorts as text in date order.
        return counts.filter { isDayKey($0.key) && $0.key >= oldest && $0.key <= today }
    }

    /// The date in `calendar`, as `yyyy-MM-dd`. Callers pass `gregorian(like:)`.
    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func isDayKey(_ key: String) -> Bool {
        let scalars = Array(key.unicodeScalars)
        guard scalars.count == 10, scalars[4] == "-", scalars[7] == "-" else { return false }
        return scalars.enumerated().allSatisfy { index, scalar in
            index == 4 || index == 7 || ("0"..."9").contains(scalar)
        }
    }
}
