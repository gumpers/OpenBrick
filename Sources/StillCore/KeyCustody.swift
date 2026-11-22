import Foundation

// Spare key and delayed recovery (docs/PHYSICAL-KEY-UNLOCK.md, "Spare key" and "Delayed recovery").
//
// The physical key stays the only way to loosen protection. A device holds at most two keys, and
// either one satisfies a waiting action. Delayed recovery is the one route to a new key without a
// key: an opt-in countdown that, when it has run its full length, allows pairing a key that replaces
// every old key. It never turns anything off by itself.
//
// Everything here is Foundation-only and pure, so the rules run on Linux (scripts/test-portable-core.sh).

// MARK: - Key set

public enum PhysicalKeySlot: String, Codable, CaseIterable, Sendable {
    /// The original key. Existing installs keep their single key here unchanged.
    case primary
    case spare
}

/// The keys paired with this device: a primary and, optionally, a spare.
public struct PhysicalKeySet: Equatable, Sendable {
    public static let capacity = 2
    public private(set) var primary: String?
    public private(set) var spare: String?

    /// Migration and repair: a single-key install reads as a primary key with no spare. A spare with no
    /// primary (an interrupted write) is promoted, and a spare that repeats the primary is dropped.
    public init(primary: String? = nil, spare: String? = nil) {
        if let primary {
            self.primary = primary
            self.spare = spare == primary ? nil : spare
        } else {
            self.primary = spare
            self.spare = nil
        }
    }

    public var isPaired: Bool { primary != nil }
    public var hasSpare: Bool { spare != nil }
    public var count: Int { (primary == nil ? 0 : 1) + (spare == nil ? 0 : 1) }

    public func token(in slot: PhysicalKeySlot) -> String? { slot == .primary ? primary : spare }

    /// Which key a read token is. Both slots are always compared in constant time, with no early exit.
    public func slot(matching candidate: String) -> PhysicalKeySlot? {
        let isPrimary = primary.map { PhysicalUnlockVerifier(token: $0).verifies(candidate) } ?? false
        let isSpare = spare.map { PhysicalUnlockVerifier(token: $0).verifies(candidate) } ?? false
        return isPrimary ? .primary : (isSpare ? .spare : nil)
    }

    public func verifies(_ candidate: String) -> Bool { slot(matching: candidate) != nil }
}

// MARK: - Pairing and removal rules

/// Why a new key is being made. Each purpose has exactly one gate.
public enum KeyPairingPurpose: String, Codable, CaseIterable, Sendable {
    /// No key yet. Nothing to protect with a key, so no key is asked for.
    case first
    /// Replace the primary key and keep the spare. Needs a key read for `.rotateKey`.
    case replacePrimary
    /// Add the second key. Needs a key read for `.addSpareKey`.
    case addSpare
    /// Nothing is protected any more (KeyProtectedState), so a lost key doesn't stop the person
    /// starting again. Replaces every key.
    case startOver
    /// Delayed recovery ran its full length. Replaces every key. Needs no key read.
    case recovery
}

public enum KeyRuleRefusal: Error, Equatable, Sendable {
    case alreadyPaired
    case notPaired
    case needsKey
    case spareAlreadyPaired
    case stillProtected
    case recoveryNotReady
    case lastKey
    case noKeyInSlot
    case notTheNewKey
    case openedLink
}

/// A new key that has been made but not yet checked against its printed or written copy. The key set
/// doesn't change until the copy is read back (`PhysicalKeyRules.finish`).
public struct PendingKeyPairing: Equatable, Sendable {
    public let purpose: KeyPairingPurpose
    public let token: String
    public init(purpose: KeyPairingPurpose, token: String) {
        self.purpose = purpose
        self.token = token
    }
}

public enum PhysicalKeyRules {
    /// The key read a purpose needs before a new key can be made, if any.
    public static func requiredApproval(for purpose: KeyPairingPurpose) -> PhysicalUnlockAction? {
        switch purpose {
        case .replacePrimary: return .rotateKey
        case .addSpare: return .addSpareKey
        case .first, .startOver, .recovery: return nil
        }
    }

    /// Whether a new key may be made now. `approval` is what the key gate just approved (nil when no
    /// key was read). `recoveryReady` comes from `KeyRecoveryState.isReady(at:)`.
    public static func refusal(toBegin purpose: KeyPairingPurpose, keys: PhysicalKeySet, approval: PhysicalUnlockAction?,
                               protection: KeyProtectedState, recoveryReady: Bool) -> KeyRuleRefusal? {
        switch purpose {
        case .first:
            return keys.isPaired ? .alreadyPaired : nil
        case .replacePrimary:
            guard keys.isPaired else { return .notPaired }
            return approval == .rotateKey ? nil : .needsKey
        case .addSpare:
            guard keys.isPaired else { return .notPaired }
            guard !keys.hasSpare else { return .spareAlreadyPaired }
            return approval == .addSpareKey ? nil : .needsKey
        case .startOver:
            guard keys.isPaired else { return .notPaired }
            return protection.newKeyNeedsCurrentKey(keyStored: true) ? .stillProtected : nil
        case .recovery:
            return recoveryReady ? nil : .recoveryNotReady
        }
    }

    public static func begin(_ purpose: KeyPairingPurpose, keys: PhysicalKeySet, approval: PhysicalUnlockAction?,
                             protection: KeyProtectedState, recoveryReady: Bool,
                             newToken: String) -> Result<PendingKeyPairing, KeyRuleRefusal> {
        if let refusal = refusal(toBegin: purpose, keys: keys, approval: approval, protection: protection, recoveryReady: recoveryReady) {
            return .failure(refusal)
        }
        return .success(PendingKeyPairing(purpose: purpose, token: newToken))
    }

    /// The key set once the new key's copy has been read back. Rechecks the state the pairing began
    /// from, so nothing that changed in between (a spare added elsewhere, protection turned on, a
    /// cancelled recovery) is overridden. `protection` must be read fresh at this moment. Only a
    /// reading OpenBrick took itself (`PhysicalKeyRead.isOpenBricksOwn`) counts: a link opened from
    /// another app never completes a pairing. A recovery pairing completes the countdown here, in the
    /// same step that replaces the keys; the caller persists both. (A desktop's paired phones are
    /// replaced the same way by `PhoneKeyRegistry.commitRecovery`; one finished wait completes one.)
    public static func finish(_ pending: PendingKeyPairing, scanned: String, from source: PhysicalKeyRead,
                              keys: PhysicalKeySet, protection: KeyProtectedState,
                              recovery: inout KeyRecoveryState, at reading: RecoveryClockReading) -> Result<PhysicalKeySet, KeyRuleRefusal> {
        guard source.isOpenBricksOwn else { return .failure(.openedLink) }
        guard PhysicalUnlockVerifier(token: pending.token).verifies(scanned) else { return .failure(.notTheNewKey) }
        switch pending.purpose {
        case .first:
            guard !keys.isPaired else { return .failure(.alreadyPaired) }
            return .success(PhysicalKeySet(primary: pending.token))
        case .replacePrimary:
            guard keys.isPaired else { return .failure(.notPaired) }
            return .success(PhysicalKeySet(primary: pending.token, spare: keys.spare))
        case .addSpare:
            guard keys.isPaired else { return .failure(.notPaired) }
            guard !keys.hasSpare else { return .failure(.spareAlreadyPaired) }
            return .success(PhysicalKeySet(primary: keys.primary, spare: pending.token))
        case .startOver:
            guard !protection.newKeyNeedsCurrentKey(keyStored: keys.isPaired) else { return .failure(.stillProtected) }
            return .success(PhysicalKeySet(primary: pending.token))
        case .recovery:
            guard recovery.complete(at: reading) else { return .failure(.recoveryNotReady) }
            return .success(PhysicalKeySet(primary: pending.token))
        }
    }

    /// The result of reading back a new key's copy and saving it (`commit`).
    public enum CommitOutcome: Equatable, Sendable {
        case paired(PhysicalKeySet)
        case refused(KeyRuleRefusal)
        /// The finished recovery couldn't be recorded as used, so no key was changed.
        case recoveryNotRecorded
        /// Saving the keys failed part way. What's stored may be the old keys, or (for a pairing that
        /// replaces every key) fewer of them; never an old key beside the new one.
        case keysNotSaved
    }

    /// `finish`, then save, in the order that fails closed: a finished recovery is recorded as used
    /// before any key changes, and a pairing that replaces every key removes the old spare before
    /// writing the new primary (`writeKeys`'s second argument). `saveRecovery` returns whether the
    /// state was stored; `recovery` ends as what was stored.
    public static func commit(_ pending: PendingKeyPairing, scanned: String, from source: PhysicalKeyRead,
                              keys: PhysicalKeySet, protection: KeyProtectedState,
                              recovery: inout KeyRecoveryState, at reading: RecoveryClockReading,
                              saveRecovery: (KeyRecoveryState) -> Bool,
                              writeKeys: (PhysicalKeySet, Bool) -> Bool) -> CommitOutcome {
        let stored = recovery
        var working = recovery
        switch finish(pending, scanned: scanned, from: source, keys: keys, protection: protection, recovery: &working, at: reading) {
        case let .failure(refusal):
            // The reading may have restarted or lapsed the wait; keep that if it can be stored.
            if working != stored, saveRecovery(working) { recovery = working }
            return .refused(refusal)
        case let .success(updated):
            if pending.purpose == .recovery {
                guard saveRecovery(working) else { return .recoveryNotRecorded }
                recovery = working
            }
            let replacesAll = pending.purpose == .recovery || pending.purpose == .startOver
            guard writeKeys(updated, replacesAll) else { return .keysNotSaved }
            return .paired(updated)
        }
    }

    /// Remove one key. Needs a key read for `.removeKey`, and the last key can't be removed. Removing
    /// the primary promotes the spare, so a lost primary can be revoked with the spare.
    public static func remove(_ slot: PhysicalKeySlot, from keys: PhysicalKeySet,
                              approval: PhysicalUnlockAction?) -> Result<PhysicalKeySet, KeyRuleRefusal> {
        guard approval == .removeKey else { return .failure(.needsKey) }
        guard keys.count == PhysicalKeySet.capacity else { return .failure(keys.isPaired ? .lastKey : .notPaired) }
        switch slot {
        case .primary: return .success(PhysicalKeySet(primary: keys.spare))
        case .spare: return .success(PhysicalKeySet(primary: keys.primary))
        }
    }
}

// MARK: - Delayed recovery

public enum RecoveryPolicy {
    /// How long a recovery request waits before a new key can be paired. The single place this is set.
    /// 72 hours is the roadmap default (docs/PRODUCT-ROADMAP.md, F2).
    public static let delay: TimeInterval = 72 * 60 * 60
    /// Once the wait is over, a new key can be paired for this long. After that the request lapses and
    /// a new one starts the full wait again, so a finished recovery isn't a standing way round the key.
    public static let readyWindow: TimeInterval = 24 * 60 * 60
    /// When the "1 day left" notice fires, before the end.
    public static let reminderBeforeEnd: TimeInterval = 24 * 60 * 60
    /// Clock corrections smaller than this (network time nudges) aren't treated as tampering.
    public static let clockTolerance: TimeInterval = 5 * 60
    /// The on-device event list keeps at most this many entries, oldest dropped first.
    public static let eventLimit = 500
}

/// One look at the clocks. `wall` is the calendar time; `sinceBoot` is a continuous clock that counts
/// sleep and resets at boot (CLOCK_MONOTONIC on Darwin); `bootSession` identifies the boot when the
/// platform says so (kern.bootsessionuuid). Within one boot, credited time can't outrun `sinceBoot`,
/// so setting the calendar clock forward doesn't shorten the wait.
public struct RecoveryClockReading: Codable, Equatable, Sendable {
    public var wall: Date
    public var sinceBoot: TimeInterval
    public var bootSession: String?
    public init(wall: Date, sinceBoot: TimeInterval, bootSession: String?) {
        self.wall = wall
        self.sinceBoot = sinceBoot
        self.bootSession = bootSession
    }
}

/// Count-only, timestamped. No key material, reason text or anything else is recorded.
public struct KeyRecoveryEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case requested
        case cancelled
        case completed
        /// The calendar clock went backwards past the stored state, so the wait started again.
        case restartedClockMovedBack
        /// The state didn't match this installation's storage that isn't backed up (a restored
        /// backup, for example), so the wait started again.
        case restartedNotOnThisInstall
        /// The wait finished but no new key was paired within `RecoveryPolicy.readyWindow`, or the
        /// device restarted after it finished.
        case lapsed
    }
    public var kind: Kind
    public var at: Date
    public init(kind: Kind, at: Date) {
        self.kind = kind
        self.at = at
    }
}

/// The persisted recovery state. Persist it after every call that takes a reading: each one can
/// advance the credited time or add an event.
public struct KeyRecoveryState: Codable, Equatable, Sendable {
    public struct Countdown: Codable, Equatable, Sendable {
        public var requestedAt: Date
        /// The delay in force when the request was made. The wait is the longer of this and the
        /// current policy, so even an update with a shorter constant can't shorten a running wait.
        public var delay: TimeInterval
        /// Time credited towards the wait so far.
        public var credited: TimeInterval
        /// The last reading, with `wall` held at its high-water mark.
        public var last: RecoveryClockReading
        /// A random value also kept in storage that isn't backed up (see `checkAnchor`). A restored
        /// backup brings the state back without it, so the wait starts again.
        public var anchor: String?

        public var effectiveDelay: TimeInterval { max(delay, RecoveryPolicy.delay) }
    }

    public enum Phase: Equatable, Sendable {
        /// The setting is off.
        case off
        /// On, with nothing requested.
        case idle
        /// Waiting. `endsAround` is an estimate from this reading.
        case counting(remaining: TimeInterval, endsAround: Date)
        /// The wait is over: a new key may be paired until `closesAround`.
        case ready(closesAround: Date)
    }

    public private(set) var enabled: Bool
    public private(set) var countdown: Countdown?
    public private(set) var events: [KeyRecoveryEvent]

    public init() {
        enabled = false
        countdown = nil
        events = []
    }

    /// Turning it on needs no key: it loosens nothing until a full wait has run. Turning it off
    /// tightens, so it needs no key either, and it cancels a running wait.
    public mutating func setEnabled(_ on: Bool, at reading: RecoveryClockReading) {
        if !on, countdown != nil { _ = cancel(at: reading) }
        enabled = on
    }

    /// Start the wait. Asking again while one runs changes nothing (it neither restarts nor shortens it).
    /// `anchor` must already be stored where backups don't reach before this state is saved.
    @discardableResult
    public mutating func request(at reading: RecoveryClockReading, anchor: String? = nil) -> Bool {
        observe(reading)
        guard enabled, countdown == nil else { return false }
        countdown = Countdown(requestedAt: reading.wall, delay: RecoveryPolicy.delay, credited: 0, last: reading, anchor: anchor)
        log(.requested, at: reading.wall)
        return true
    }

    /// Compare the running wait's anchor with the one in storage that isn't backed up. If they differ
    /// (a restored backup, or that storage was cleared), the wait starts again from this reading with
    /// `replacement`, which the caller must then store. Returns whether that happened.
    @discardableResult
    public mutating func checkAnchor(_ stored: String?, replacement: String, at reading: RecoveryClockReading) -> Bool {
        guard let current = countdown, current.anchor != stored else { return false }
        countdown = Countdown(requestedAt: reading.wall, delay: current.effectiveDelay, credited: 0, last: reading, anchor: replacement)
        log(.restartedNotOnThisInstall, at: reading.wall)
        return true
    }

    /// Stop the wait at any time, without a key.
    @discardableResult
    public mutating func cancel(at reading: RecoveryClockReading) -> Bool {
        guard countdown != nil else { return false }
        countdown = nil
        log(.cancelled, at: reading.wall)
        return true
    }

    /// Credit elapsed time, as a lower bound on the real time that has passed.
    /// - Within one boot, only the continuous clock is credited: setting the calendar forward adds
    ///   nothing, and a small step back doesn't stop the count.
    /// - Across a reboot, at most the time since this boot is credited: the gap before the reboot
    ///   can't be checked, so it doesn't count. A reboot after the wait is over closes it (lapsed),
    ///   because the time since then can't be checked either.
    /// - The calendar more than `RecoveryPolicy.clockTolerance` behind its high-water mark means it
    ///   was set back: the wait starts again.
    public mutating func observe(_ reading: RecoveryClockReading) {
        guard var current = countdown else { return }
        let wallStep = reading.wall.timeIntervalSince(current.last.wall)
        if wallStep < -RecoveryPolicy.clockTolerance {
            countdown = Countdown(requestedAt: reading.wall, delay: current.effectiveDelay, credited: 0, last: reading, anchor: current.anchor)
            log(.restartedClockMovedBack, at: reading.wall)
            return
        }
        // When either boot session is unknown, the continuous clock alone decides. Mistaking a reboot
        // for the same boot only under-credits, so the wait runs longer.
        let sessionsDiffer = reading.bootSession != nil && current.last.bootSession != nil && reading.bootSession != current.last.bootSession
        let sameBoot = !sessionsDiffer && reading.sinceBoot >= current.last.sinceBoot
        // For closing a finished wait, an unknown session plus a calendar that moved further than the
        // continuous clock counts as a possible reboot.
        let sessionUnknown = reading.bootSession == nil || current.last.bootSession == nil
        let possiblyRebooted = !sameBoot
            || (sessionUnknown && wallStep > reading.sinceBoot - current.last.sinceBoot + RecoveryPolicy.clockTolerance)
        if possiblyRebooted, current.credited >= current.effectiveDelay {
            countdown = nil
            log(.lapsed, at: reading.wall)
            return
        }
        let step = sameBoot ? reading.sinceBoot - current.last.sinceBoot : min(max(0, wallStep), max(0, reading.sinceBoot))
        current.credited += step
        current.last = RecoveryClockReading(wall: max(reading.wall, current.last.wall), sinceBoot: reading.sinceBoot,
                                            bootSession: reading.bootSession)
        if current.credited >= current.effectiveDelay + RecoveryPolicy.readyWindow {
            countdown = nil
            log(.lapsed, at: reading.wall)
            return
        }
        countdown = current
    }

    public func phase(at reading: RecoveryClockReading) -> Phase {
        var copy = self
        copy.observe(reading)
        guard copy.enabled else { return .off }
        guard let countdown = copy.countdown else { return .idle }
        let remaining = countdown.effectiveDelay - countdown.credited
        if remaining > 0 { return .counting(remaining: remaining, endsAround: reading.wall.addingTimeInterval(remaining)) }
        return .ready(closesAround: reading.wall.addingTimeInterval(remaining + RecoveryPolicy.readyWindow))
    }

    public func isReady(at reading: RecoveryClockReading) -> Bool {
        if case .ready = phase(at: reading) { return true }
        return false
    }

    /// Called by `PhysicalKeyRules.finish` when the new key is checked, and by
    /// `PhoneKeyRegistry.commitRecovery` when a phone replaces the paired phones. Refuses unless the full
    /// wait has been credited at this reading, including after a backwards clock check.
    mutating func complete(at reading: RecoveryClockReading) -> Bool {
        observe(reading)
        guard enabled, let countdown, countdown.credited >= countdown.effectiveDelay else { return false }
        self.countdown = nil
        log(.completed, at: reading.wall)
        return true
    }

    public func count(of kind: KeyRecoveryEvent.Kind) -> Int { events.lazy.filter { $0.kind == kind }.count }

    private mutating func log(_ kind: KeyRecoveryEvent.Kind, at date: Date) {
        events.append(KeyRecoveryEvent(kind: kind, at: date))
        if events.count > RecoveryPolicy.eventLimit { events.removeFirst(events.count - RecoveryPolicy.eventLimit) }
    }
}

/// The local notifications a recovery wait should have scheduled from this reading.
public struct KeyRecoveryNotice: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case started
        case dayLeft
        case ended
    }
    public var kind: Kind
    /// nil means now.
    public var fireAt: Date?
    public init(kind: Kind, fireAt: Date?) {
        self.kind = kind
        self.fireAt = fireAt
    }

    /// The later notices for a running wait. `started` is shown once, by the caller, when the request is made.
    public static func scheduled(for state: KeyRecoveryState, at reading: RecoveryClockReading) -> [KeyRecoveryNotice] {
        guard case let .counting(remaining, endsAround) = state.phase(at: reading) else { return [] }
        var notices: [KeyRecoveryNotice] = []
        if remaining > RecoveryPolicy.reminderBeforeEnd {
            notices.append(KeyRecoveryNotice(kind: .dayLeft, fireAt: endsAround.addingTimeInterval(-RecoveryPolicy.reminderBeforeEnd)))
        }
        notices.append(KeyRecoveryNotice(kind: .ended, fireAt: endsAround))
        return notices
    }
}
