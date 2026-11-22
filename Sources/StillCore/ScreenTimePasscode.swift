import Foundation

// The passcode vault: OpenBrick makes a Screen Time passcode, shows it once so it can be typed into
// Settings → Screen Time → Lock Screen Time Settings, and from then on shows it only after a key scan.
//
// Framework-independent so the rules are testable anywhere. The app supplies the Keychain store
// (this device only, never synced). The code is never logged, and `description` hides it so it
// can't slip into string interpolation by accident.

/// A 4-digit Screen Time passcode.
public struct ScreenTimePasscode: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let digits: String

    /// Exactly four ASCII digits, or nil.
    public init?(digits: String) {
        guard digits.count == 4, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        self.digits = digits
    }

    public var description: String { "••••" }
    public var debugDescription: String { "ScreenTimePasscode(••••)" }

    /// Codes someone could guess: one digit repeated (1111), runs up or down (1234, 9876, 8901),
    /// two pairs (1212, 1122), a year from 1900 to 2099, or one of the most-picked codes.
    public static func isGuessable(_ digits: String) -> Bool {
        let d = digits.compactMap { $0.wholeNumberValue }
        guard d.count == 4 else { return true }
        if Set(d).count == 1 { return true }
        let steps = zip(d, d.dropFirst()).map { ($1 - $0 + 10) % 10 }
        if steps.allSatisfy({ $0 == 1 }) || steps.allSatisfy({ $0 == 9 }) { return true }
        if d[0] == d[2] && d[1] == d[3] { return true }
        if d[0] == d[1] && d[2] == d[3] { return true }
        if let year = Int(digits), (1900...2099).contains(year) { return true }
        return ["0007", "1004", "2580", "0852", "1010", "6969", "4321", "1001", "0101", "7777"].contains(digits)
    }

    /// A random code that isn't guessable. Draws again until one passes, so every code that passes is
    /// equally likely.
    public static func generate<R: RandomNumberGenerator>(using rng: inout R) -> ScreenTimePasscode {
        while true {
            let digits = String(format: "%04d", Int.random(in: 0...9999, using: &rng))
            if !isGuessable(digits), let code = ScreenTimePasscode(digits: digits) { return code }
        }
    }

    public static func generate() -> ScreenTimePasscode {
        var rng = SystemRandomNumberGenerator()
        return generate(using: &rng)
    }
}

/// What the vault keeps. `pending` is a new code offered but not yet confirmed as typed into
/// Settings, and `previous` the code a confirmed change replaced. Both are kept so that whichever
/// code Settings really has, the vault has it too.
public struct ScreenTimePasscodeRecord: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var current: String
    public var previous: String?
    public var pending: String?
    public var createdAt: Date

    public init(current: String, previous: String? = nil, pending: String? = nil, createdAt: Date) {
        self.current = current
        self.previous = previous
        self.pending = pending
        self.createdAt = createdAt
    }

    public var description: String {
        "ScreenTimePasscodeRecord(••••, previous: \(previous == nil ? "none" : "••••"), pending: \(pending == nil ? "none" : "••••"))"
    }
    public var debugDescription: String { description }
}

/// Where the record lives. The app's adapter is the Keychain; tests use memory. An unreadable store
/// is told apart from an empty one, so a Keychain failure can't turn into "make a new code" and
/// silently lose the one Settings has.
public protocol ScreenTimePasscodeStore {
    func read() -> ScreenTimePasscodeStoreRead
    func write(_ data: Data) -> Bool
}

public enum ScreenTimePasscodeStoreRead: Equatable {
    case absent
    case value(Data)
    case unavailable
}

/// The vault's rules. Pure apart from the store it's given.
///
/// Every code is saved before it's shown, so a crash, a lost write or an unconfirmed change can't
/// leave Settings holding a code the vault doesn't have.
public struct ScreenTimePasscodeVault {
    /// How long a code shows after a key scan.
    public static let revealFor: TimeInterval = 60
    /// How long a new code shows: long enough to switch to Settings and type it.
    public static let showNewFor: TimeInterval = 10 * 60

    public enum Phase: Equatable, Sendable {
        /// The store can't be read. Nothing is offered until it can.
        case unavailable
        /// No code yet. Making one needs no key: there's nothing to protect until Settings has it.
        case empty
        /// A code is kept and hidden.
        case hidden
        /// The first code, shown once until `until`. Not shown again without the key.
        case new(ScreenTimePasscode, until: Date)
        /// Shown after a key scan until `until`, with any earlier or not-yet-confirmed code.
        case revealed(current: ScreenTimePasscode, previous: ScreenTimePasscode?, pending: ScreenTimePasscode?, until: Date)
    }

    public enum Failure: Error, Equatable {
        case notAllowedNow
        case wrongKeyAction
        case storeUnavailable
        case saveFailed
    }

    public private(set) var phase: Phase
    private let store: ScreenTimePasscodeStore

    public init(store: ScreenTimePasscodeStore) {
        self.store = store
        switch Self.load(store) {
        case .success(nil): phase = .empty
        case .success: phase = .hidden
        case .failure: phase = .unavailable
        }
    }

    /// The code Settings should have now, if it may be shown at `now`.
    public func visible(now: Date) -> ScreenTimePasscode? {
        switch phase {
        case .new(let code, let until): return now < until ? code : nil
        case .revealed(let code, _, _, let until): return now < until ? code : nil
        case .unavailable, .empty, .hidden: return nil
        }
    }

    /// Make the first code.
    public mutating func create<R: RandomNumberGenerator>(now: Date, using rng: inout R) throws {
        guard phase == .empty, case .success(nil) = Self.load(store) else { throw Failure.notAllowedNow }
        let code = ScreenTimePasscode.generate(using: &rng)
        try save(ScreenTimePasscodeRecord(current: code.digits, createdAt: now))
        phase = .new(code, until: now.addingTimeInterval(Self.showNewFor))
    }

    /// Show the kept code. Needs a key scan that approved exactly `.revealScreenTimePasscode`.
    public mutating func reveal(approvedBy action: PhysicalUnlockAction?, now: Date) throws {
        guard action == .revealScreenTimePasscode else { throw Failure.wrongKeyAction }
        guard phase != .unavailable, phase != .empty else { throw Failure.notAllowedNow }
        let record = try loaded()
        phase = try Self.revealed(record, until: now.addingTimeInterval(Self.revealFor))
    }

    /// Offer a new code to change to, while a key scan's reveal is showing. It's saved as pending
    /// first, so it's kept even if the change in Settings is never confirmed here.
    public mutating func prepareReplacement<R: RandomNumberGenerator>(now: Date, using rng: inout R) throws {
        guard case .revealed(_, _, nil, let until) = phase, now < until else { throw Failure.notAllowedNow }
        var record = try loaded()
        var code = ScreenTimePasscode.generate(using: &rng)
        while code.digits == record.current || code.digits == record.previous { code = ScreenTimePasscode.generate(using: &rng) }
        record.pending = code.digits
        try save(record)
        phase = try Self.revealed(record, until: now.addingTimeInterval(Self.showNewFor))
    }

    /// The new code is in Settings: it becomes current, and the old one previous.
    public mutating func confirmReplacement(now: Date) throws {
        guard case .revealed(_, _, .some, let until) = phase, now < until else { throw Failure.notAllowedNow }
        let record = try loaded()
        guard let pending = record.pending else { throw Failure.notAllowedNow }
        try save(ScreenTimePasscodeRecord(current: pending, previous: record.current, createdAt: now))
        phase = .hidden
    }

    /// Settings kept the current code: forget the offered one.
    public mutating func discardReplacement(now: Date) throws {
        guard case .revealed(_, _, .some, let until) = phase, now < until else { throw Failure.notAllowedNow }
        var record = try loaded()
        record.pending = nil
        try save(record)
        phase = try Self.revealed(record, until: until)
    }

    /// Hide whatever is showing. The first code can't be shown again without the key after this.
    public mutating func hide() {
        switch phase {
        case .new, .revealed: phase = .hidden
        case .unavailable, .empty, .hidden: break
        }
    }

    /// Hide whatever's showing once its time is up.
    public mutating func expire(now: Date) {
        switch phase {
        case .new(_, let until), .revealed(_, _, _, let until): if now >= until { phase = .hidden }
        case .unavailable, .empty, .hidden: break
        }
    }

    private func loaded() throws -> ScreenTimePasscodeRecord {
        guard case .success(let record?) = Self.load(store) else { throw Failure.storeUnavailable }
        return record
    }

    private func save(_ record: ScreenTimePasscodeRecord) throws {
        guard let data = try? JSONEncoder().encode(record), store.write(data) else { throw Failure.saveFailed }
    }

    private static func revealed(_ record: ScreenTimePasscodeRecord, until: Date) throws -> Phase {
        guard let current = ScreenTimePasscode(digits: record.current) else { throw Failure.storeUnavailable }
        return .revealed(current: current, previous: record.previous.flatMap { ScreenTimePasscode(digits: $0) },
                         pending: record.pending.flatMap { ScreenTimePasscode(digits: $0) }, until: until)
    }

    private static func load(_ store: ScreenTimePasscodeStore) -> Result<ScreenTimePasscodeRecord?, Failure> {
        switch store.read() {
        case .absent: return .success(nil)
        case .unavailable: return .failure(.storeUnavailable)
        case .value(let data):
            guard let record = try? JSONDecoder().decode(ScreenTimePasscodeRecord.self, from: data),
                  ScreenTimePasscode(digits: record.current) != nil,
                  record.previous.map({ ScreenTimePasscode(digits: $0) != nil }) ?? true,
                  record.pending.map({ ScreenTimePasscode(digits: $0) != nil }) ?? true else { return .failure(.storeUnavailable) }
            return .success(record)
        }
    }
}
