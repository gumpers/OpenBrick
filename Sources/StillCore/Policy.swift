import Foundation

public enum Category: String, Codable, CaseIterable, Identifiable, Sendable {
    case adult, gambling, malware
    public var id: String { rawValue }
    public var title: String { switch self { case .adult: return "Adult content"; case .gambling: return "Gambling"; case .malware: return "Malware" } }
    public var symbol: String { switch self { case .adult: return "eye.slash"; case .gambling: return "suit.club"; case .malware: return "shield.lefthalf.filled" } }
}
public enum UnknownMode: String, Codable, CaseIterable, Sendable { case balanced, cautious, strict }
public enum RuleAction: String, Codable, Sendable { case allow, block }
public struct ExceptionRule: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var host: String
    public var action: RuleAction
    public var includesSubdomains: Bool
    public var expiresAt: Date?
    public init(host: String, action: RuleAction, includesSubdomains: Bool = true, expiresAt: Date? = nil) throws {
        self.host = try Domain.normalize(host); self.action = action
        self.includesSubdomains = includesSubdomains; self.expiresAt = expiresAt
    }
    public func matches(_ value: String, at date: Date) -> Bool {
        (expiresAt == nil || expiresAt! > date) && (value == host || (includesSubdomains && value.hasSuffix("." + host)))
    }
}
public struct FocusSchedule: Codable, Equatable, Sendable {
    public var enabled = false
    public var weekdays: Set<Int> = [1, 2, 3, 4, 5, 6, 7] // Calendar: Sunday = 1
    public var startMinute = 22 * 60
    public var endMinute = 7 * 60
    public var timeZoneID = TimeZone.current.identifier
    public var categories: Set<Category> = [.adult, .gambling]
    public init() {}
    public func active(at date: Date) -> Bool {
        guard enabled, (0..<1440).contains(startMinute), (0..<1440).contains(endMinute),
              let zone = TimeZone(identifier: timeZoneID) else { return false }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let c = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        let minute = c.hour! * 60 + c.minute!, day = c.weekday!
        if startMinute == endMinute { return weekdays.contains(day) }
        if startMinute < endMinute { return weekdays.contains(day) && minute >= startMinute && minute < endMinute }
        if minute >= startMinute { return weekdays.contains(day) }
        let yesterday = day == 1 ? 7 : day - 1
        return minute < endMinute && weekdays.contains(yesterday)
    }
}
public struct Policy: Codable, Equatable, Sendable {
    public var blockedCategories: Set<Category> = [.adult, .malware, .gambling]
    public var exceptions: [ExceptionRule] = []
    public var unknownMode: UnknownMode = .balanced
    public var schedule = FocusSchedule()
    public var recoveryUntil: Date?
    public var localModelEnabled = false
    public init() {}
}
public enum DomainError: Error, LocalizedError { case invalid
    public var errorDescription: String? { "Enter a valid host, such as example.com. Paths are not stored." }
}
public enum Domain {
    public static func normalize(_ input: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count < 4096, !trimmed.contains("\\"), !trimmed.contains("%") else { throw DomainError.invalid }
        let value = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil, var host = url.host?.lowercased() else { throw DomainError.invalid }
        if host.hasSuffix(".") { host.removeLast() }
        guard host.utf8.count <= 253, !host.isEmpty else { throw DomainError.invalid }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ label in !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 } }) else { throw DomainError.invalid }
        return host
    }
}
public struct Decision: Codable, Equatable, Sendable {
    public var action: RuleAction
    public var reason: String
    public var category: Category?
    public var source: String
    public var isUncertain: Bool = false
    public init(_ action: RuleAction, _ reason: String, category: Category? = nil, source: String, uncertain: Bool = false) {
        self.action = action; self.reason = reason; self.category = category; self.source = source; self.isUncertain = uncertain
    }
}
public struct DomainIndex: Sendable {
    public let entries: [Category: Set<String>]
    public init(entries: [Category: Set<String>]) { self.entries = entries }
    public func category(for host: String) -> Category? { categories(for: host).first }
    public func categories(for host: String) -> [Category] {
        // Threats win overlapping category matches. Match on label boundaries only.
        var matches: [Category] = []
        for category in [Category.malware, .adult, .gambling] {
            var candidate = host
            while true {
                if entries[category]?.contains(candidate) == true { matches.append(category); break }
                guard let dot = candidate.firstIndex(of: ".") else { break }
                candidate = String(candidate[candidate.index(after: dot)...])
            }
        }
        return matches
    }
    public var count: Int { entries.values.reduce(0) { $0 + $1.count } }
}
public struct PolicyEngine: Sendable {
    public let index: DomainIndex
    public init(index: DomainIndex) { self.index = index }
    public func decide(_ input: String, policy: Policy, at date: Date = Date()) -> Decision {
        guard let host = try? Domain.normalize(input) else { return Decision(.block, "Invalid destination", source: "Validation") }
        if let until = policy.recoveryUntil, until > date, until.timeIntervalSince(date) <= 900 {
            return Decision(.allow, "Recovery pause is active", source: "Recovery")
        }
        if policy.exceptions.contains(where: { $0.action == .block && $0.matches(host, at: date) }) {
            return Decision(.block, "Blocked by your exception", source: "Exception")
        }
        if policy.exceptions.contains(where: { $0.action == .allow && $0.matches(host, at: date) }) {
            return Decision(.allow, "Allowed by your exception", source: "Exception")
        }
        let active = policy.schedule.active(at: date)
        let matches = index.categories(for: host)
        for category in matches {
            if active && policy.schedule.categories.contains(category) {
                return Decision(.block, "Wind-down schedule", category: category, source: "Schedule")
            }
        }
        if let category = matches.first(where: { policy.blockedCategories.contains($0) }) {
            return Decision(.block, category.title + " is filtered", category: category, source: "Category list")
        }
        if let category = matches.first { return Decision(.allow, category.title + " is allowed", category: category, source: "Category list") }
        // A deliberately conservative, explainable domain-only fallback. Not an ML content verdict.
        let tokens = Set(host.split(whereSeparator: { !$0.isLetter }).map(String.init))
        let clues: [(Category, Set<String>)] = [(.adult, ["porn", "xxx", "hentai"]), (.gambling, ["casino", "betting", "sportsbook"])]
        for (category, words) in clues where !tokens.isDisjoint(with: words) {
            let selected = policy.blockedCategories.contains(category) || (active && policy.schedule.categories.contains(category))
            if policy.unknownMode == .cautious && selected {
                return Decision(.block, "Unfamiliar host has a strong category clue", category: category, source: "Local heuristic", uncertain: true)
            }
        }
        if policy.unknownMode == .strict { return Decision(.block, "Unfamiliar sites are restricted", source: "Unknown-site policy", uncertain: true) }
        return Decision(.allow, "Unfamiliar site · no reliable category", source: "Local fallback", uncertain: true)
    }
}

extension Policy {
    /// The default before 17 November 2026: Adult and Malware only.
    public static var legacyDefault: Policy { var policy = Policy(); policy.blockedCategories = [.adult, .malware]; return policy }
    /// Files an earlier install leaves in the app's state directory. `preferences.json` is written only
    /// when a setting changes, so an existing user who never changed one has none of their own.
    public static let priorStateFiles = ["updates.json", "pack.json", "media-filter.json"]
    /// The policy for a launch with no saved preferences. A fresh install gets today's default;
    /// an update keeps the default the user was already running, so nothing new is blocked unasked.
    public static func initial(existingFiles: Set<String>) -> Policy {
        priorStateFiles.contains(where: existingFiles.contains) ? legacyDefault : Policy()
    }
}
