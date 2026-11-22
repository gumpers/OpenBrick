import XCTest
@testable import StillCore

// Uses only XCTAssertEqual/True/False/Nil so scripts/test-portable-core.sh can run it on Linux.
final class KeyCustodyTests: XCTestCase {
    private let main = "primary-token-1234567890abcdef"
    private let spare = "spare-token-1234567890abcdefgh"
    private let fresh = "fresh-token-1234567890abcdefgh"
    private let stranger = "stranger-token-1234567890abcd"
    private let hour: TimeInterval = 60 * 60
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(_ hours: Double, boot: String? = "boot-a", sinceBoot: Double? = nil) -> RecoveryClockReading {
        RecoveryClockReading(wall: t0.addingTimeInterval(hours * hour), sinceBoot: (sinceBoot ?? (1 + hours)) * hour, bootSession: boot)
    }

    private func enabledState(at hours: Double = 0) -> KeyRecoveryState {
        var state = KeyRecoveryState()
        state.setEnabled(true, at: reading(hours))
        return state
    }

    private var protected: KeyProtectedState { .assumeProtected }

    // MARK: Key set

    func testExistingSingleKeyInstallReadsAsOnePrimaryKey() {
        let migrated = PhysicalKeySet(primary: main, spare: nil)
        XCTAssertTrue(migrated.isPaired)
        XCTAssertFalse(migrated.hasSpare)
        XCTAssertEqual(migrated.count, 1)
        XCTAssertEqual(migrated.slot(matching: main), .primary)
        XCTAssertNil(migrated.slot(matching: spare))
        // An interrupted write that left only a spare is promoted; a duplicate spare is dropped.
        XCTAssertEqual(PhysicalKeySet(primary: nil, spare: spare), PhysicalKeySet(primary: spare))
        XCTAssertEqual(PhysicalKeySet(primary: main, spare: main).count, 1)
        XCTAssertFalse(PhysicalKeySet().isPaired)
    }

    func testEitherKeySatisfiesAWaitingActionOnce() {
        let keys = PhysicalKeySet(primary: main, spare: spare)
        for token in [main, spare] {
            var gate = PhysicalUnlockGate()
            XCTAssertTrue(gate.begin(.disableFilter, paired: keys.isPaired))
            XCTAssertNil(gate.accept(url: PhysicalUnlockURL.makeURL(token: stranger), keys: keys, from: .nfcReader))
            XCTAssertEqual(gate.accept(url: PhysicalUnlockURL.makeURL(token: token), keys: keys, from: .nfcReader), .disableFilter)
            XCTAssertNil(gate.accept(url: PhysicalUnlockURL.makeURL(token: token), keys: keys, from: .nfcReader))
        }
        // Nothing waiting, or nothing paired: nothing approved.
        var idle = PhysicalUnlockGate()
        XCTAssertNil(idle.accept(url: PhysicalUnlockURL.makeURL(token: main), keys: keys, from: .nfcReader))
        var unpaired = PhysicalUnlockGate()
        XCTAssertFalse(unpaired.begin(.disableFilter, paired: PhysicalKeySet().isPaired))
        XCTAssertNil(unpaired.accept(url: PhysicalUnlockURL.makeURL(token: main), keys: PhysicalKeySet(), from: .nfcReader))
    }

    /// F4's key-gated actions (end a tighten early, loosen strict hours) and every other gated action
    /// accept either paired key, once, and nothing else.
    func testEveryKeyGatedActionAcceptsEitherKey() {
        let keys = PhysicalKeySet(primary: main, spare: spare)
        let f4: [PhysicalUnlockAction] = [.endTightenEarly, .loosenStrictHours]
        XCTAssertTrue(f4.allSatisfy(PhysicalUnlockAction.allCases.contains))
        for action in f4 + PhysicalUnlockAction.allCases {
            for token in [main, spare] {
                var gate = PhysicalUnlockGate()
                XCTAssertTrue(gate.begin(action, paired: keys.isPaired))
                XCTAssertNil(gate.accept(url: PhysicalUnlockURL.makeURL(token: stranger), keys: keys, from: .nfcReader))
                XCTAssertEqual(gate.accept(url: PhysicalUnlockURL.makeURL(token: token), keys: keys, from: .nfcReader), action)
                XCTAssertNil(gate.accept(url: PhysicalUnlockURL.makeURL(token: token), keys: keys, from: .nfcReader))
            }
            // A removed spare no longer works.
            var gate = PhysicalUnlockGate()
            XCTAssertTrue(gate.begin(action, paired: true))
            XCTAssertNil(gate.accept(url: PhysicalUnlockURL.makeURL(token: spare), keys: PhysicalKeySet(primary: main), from: .nfcReader))
        }
    }

    func testAddingASpareNeedsAKeyRead() {
        var recovery = enabledState()
        let one = PhysicalKeySet(primary: main)
        for approval in PhysicalUnlockAction.allCases.map(Optional.some) + [nil] where approval != .addSpareKey {
            XCTAssertEqual(PhysicalKeyRules.refusal(toBegin: .addSpare, keys: one, approval: approval, protection: protected, recoveryReady: true), .needsKey)
        }
        let pending = PendingKeyPairing(purpose: .addSpare, token: spare)
        XCTAssertEqual(PhysicalKeyRules.begin(.addSpare, keys: one, approval: .addSpareKey, protection: protected, recoveryReady: false, newToken: spare),
                       .success(pending))
        XCTAssertEqual(PhysicalKeyRules.finish(pending, scanned: stranger, from: .nfcReader, keys: one, protection: protected, recovery: &recovery, at: reading(0)), .failure(.notTheNewKey))
        XCTAssertEqual(PhysicalKeyRules.finish(pending, scanned: spare, from: .nfcReader, keys: one, protection: protected, recovery: &recovery, at: reading(0)),
                       .success(PhysicalKeySet(primary: main, spare: spare)))
        // At most two keys, and the first key is not a spare.
        let two = PhysicalKeySet(primary: main, spare: spare)
        XCTAssertEqual(PhysicalKeyRules.refusal(toBegin: .addSpare, keys: two, approval: .addSpareKey, protection: protected, recoveryReady: false), .spareAlreadyPaired)
        XCTAssertEqual(PhysicalKeyRules.finish(pending, scanned: spare, from: .nfcReader, keys: two, protection: protected, recovery: &recovery, at: reading(0)), .failure(.spareAlreadyPaired))
        XCTAssertEqual(PhysicalKeyRules.refusal(toBegin: .addSpare, keys: PhysicalKeySet(), approval: .addSpareKey, protection: protected, recoveryReady: false), .notPaired)
    }

    func testRemovingNeedsAKeyAndNeverTheLastKey() {
        let two = PhysicalKeySet(primary: main, spare: spare)
        XCTAssertEqual(PhysicalKeyRules.remove(.spare, from: two, approval: nil), .failure(.needsKey))
        XCTAssertEqual(PhysicalKeyRules.remove(.spare, from: two, approval: .disableFilter), .failure(.needsKey))
        XCTAssertEqual(PhysicalKeyRules.remove(.spare, from: two, approval: .removeKey), .success(PhysicalKeySet(primary: main)))
        // Revoking a lost primary with the spare promotes the spare.
        XCTAssertEqual(PhysicalKeyRules.remove(.primary, from: two, approval: .removeKey), .success(PhysicalKeySet(primary: spare)))
        XCTAssertEqual(PhysicalKeyRules.remove(.primary, from: PhysicalKeySet(primary: main), approval: .removeKey), .failure(.lastKey))
        XCTAssertEqual(PhysicalKeyRules.remove(.spare, from: PhysicalKeySet(primary: main), approval: .removeKey), .failure(.lastKey))
        XCTAssertEqual(PhysicalKeyRules.remove(.primary, from: PhysicalKeySet(), approval: .removeKey), .failure(.notPaired))
    }

    func testRotationStaysKeyGatedAndKeepsTheSpare() {
        var recovery = KeyRecoveryState()
        let two = PhysicalKeySet(primary: main, spare: spare)
        XCTAssertEqual(PhysicalKeyRules.requiredApproval(for: .replacePrimary), .rotateKey)
        XCTAssertEqual(PhysicalKeyRules.refusal(toBegin: .replacePrimary, keys: two, approval: nil, protection: protected, recoveryReady: true), .needsKey)
        XCTAssertEqual(PhysicalKeyRules.refusal(toBegin: .replacePrimary, keys: two, approval: .addSpareKey, protection: protected, recoveryReady: true), .needsKey)
        XCTAssertNil(PhysicalKeyRules.refusal(toBegin: .replacePrimary, keys: two, approval: .rotateKey, protection: protected, recoveryReady: false))
        XCTAssertEqual(PhysicalKeyRules.finish(PendingKeyPairing(purpose: .replacePrimary, token: fresh), scanned: fresh, from: .camera, keys: two, protection: protected, recovery: &recovery, at: reading(0)),
                       .success(PhysicalKeySet(primary: fresh, spare: spare)))
    }

    func testFirstKeyAndStartingOverFollowTheExistingRules() {
        var recovery = KeyRecoveryState()
        XCTAssertNil(PhysicalKeyRules.refusal(toBegin: .first, keys: PhysicalKeySet(), approval: nil, protection: protected, recoveryReady: false))
        XCTAssertEqual(PhysicalKeyRules.refusal(toBegin: .first, keys: PhysicalKeySet(primary: main), approval: nil, protection: protected, recoveryReady: false), .alreadyPaired)
        XCTAssertEqual(PhysicalKeyRules.finish(PendingKeyPairing(purpose: .first, token: fresh), scanned: fresh, from: .nfcReader, keys: PhysicalKeySet(primary: main), protection: protected, recovery: &recovery, at: reading(0)),
                       .failure(.alreadyPaired))
        // Starting over without a key is only for when nothing is protected; it replaces both keys.
        let two = PhysicalKeySet(primary: main, spare: spare)
        XCTAssertEqual(PhysicalKeyRules.refusal(toBegin: .startOver, keys: two, approval: nil, protection: protected, recoveryReady: true), .stillProtected)
        let nothing = KeyProtectedState(lockApplied: false, screenTimeApproved: false, mediaFilterEnabled: false, nativeFilterBundled: false)
        XCTAssertNil(PhysicalKeyRules.refusal(toBegin: .startOver, keys: two, approval: nil, protection: nothing, recoveryReady: false))
        XCTAssertEqual(PhysicalKeyRules.finish(PendingKeyPairing(purpose: .startOver, token: fresh), scanned: fresh, from: .nfcReader, keys: two, protection: nothing, recovery: &recovery, at: reading(0)),
                       .success(PhysicalKeySet(primary: fresh)))
        // Protection turned on while the new key waited to be checked: refused when the copy is read.
        XCTAssertEqual(PhysicalKeyRules.finish(PendingKeyPairing(purpose: .startOver, token: fresh), scanned: fresh, from: .nfcReader, keys: two, protection: protected, recovery: &recovery, at: reading(0)),
                       .failure(.stillProtected))
    }

    func testAnOpenedLinkNeverCompletesAPairing() {
        let nothing = KeyProtectedState(lockApplied: false, screenTimeApproved: false, mediaFilterEnabled: false, nativeFilterBundled: false)
        let delay = RecoveryPolicy.delay / hour
        for purpose in KeyPairingPurpose.allCases {
            var recovery = enabledState()
            recovery.request(at: reading(0))
            let atTime = purpose == .recovery ? reading(delay) : reading(0)
            let before = recovery
            let keys: PhysicalKeySet = purpose == .first ? PhysicalKeySet() : PhysicalKeySet(primary: main)
            let protection: KeyProtectedState = purpose == .startOver ? nothing : protected
            let pending = PendingKeyPairing(purpose: purpose, token: fresh)
            XCTAssertEqual(PhysicalKeyRules.finish(pending, scanned: fresh, from: .openedLink, keys: keys, protection: protection, recovery: &recovery, at: atTime),
                           .failure(.openedLink))
            XCTAssertEqual(recovery, before)
            var wrote = false
            XCTAssertEqual(PhysicalKeyRules.commit(pending, scanned: fresh, from: .openedLink, keys: keys, protection: protection, recovery: &recovery, at: atTime,
                                                   saveRecovery: { _ in true }, writeKeys: { _, _ in wrote = true; return true }),
                           .refused(.openedLink))
            XCTAssertFalse(wrote)
            XCTAssertEqual(recovery, before)
        }
    }

    // MARK: Delayed recovery

    func testRecoveryIsOffByDefaultAndTogglesWithoutAKey() {
        var state = KeyRecoveryState()
        XCTAssertFalse(state.enabled)
        XCTAssertEqual(state.phase(at: reading(0)), .off)
        XCTAssertFalse(state.request(at: reading(0)))
        XCTAssertTrue(state.events.isEmpty)
        state.setEnabled(true, at: reading(0))
        XCTAssertEqual(state.phase(at: reading(0)), .idle)
        XCTAssertTrue(state.request(at: reading(0)))
        // Turning it off tightens, so it needs no key, and it cancels the wait.
        state.setEnabled(false, at: reading(1))
        XCTAssertEqual(state.phase(at: reading(200)), .off)
        XCTAssertEqual(state.events.map(\.kind), [.requested, .cancelled])
    }

    func testTheFullWaitOnlyAllowsAKeyThatReplacesEveryOldKey() {
        var state = enabledState()
        let two = PhysicalKeySet(primary: main, spare: spare)
        XCTAssertTrue(state.request(at: reading(0)))
        let delay = RecoveryPolicy.delay / hour
        XCTAssertEqual(state.phase(at: reading(1)), .counting(remaining: (delay - 1) * hour, endsAround: reading(delay).wall))
        // Before the end: no recovery pairing, at begin or at finish.
        XCTAssertEqual(PhysicalKeyRules.refusal(toBegin: .recovery, keys: two, approval: nil, protection: protected,
                                                recoveryReady: state.isReady(at: reading(delay - 0.01))), .recoveryNotReady)
        let pending = PendingKeyPairing(purpose: .recovery, token: fresh)
        XCTAssertEqual(PhysicalKeyRules.finish(pending, scanned: fresh, from: .nfcReader, keys: two, protection: protected, recovery: &state, at: reading(delay - 0.01)), .failure(.recoveryNotReady))
        // Completion allows only a new key. It doesn't approve any key action.
        XCTAssertTrue(state.isReady(at: reading(delay)))
        XCTAssertNil(PhysicalKeyRules.refusal(toBegin: .recovery, keys: two, approval: nil, protection: protected, recoveryReady: true))
        for purpose in KeyPairingPurpose.allCases where purpose != .recovery && purpose != .first {
            XCTAssertTrue(PhysicalKeyRules.refusal(toBegin: purpose, keys: two, approval: nil, protection: protected, recoveryReady: true) != nil)
        }
        XCTAssertEqual(PhysicalKeyRules.remove(.spare, from: two, approval: nil), .failure(.needsKey))
        XCTAssertEqual(PhysicalKeyRules.finish(pending, scanned: stranger, from: .nfcReader, keys: two, protection: protected, recovery: &state, at: reading(delay)), .failure(.notTheNewKey))
        XCTAssertEqual(PhysicalKeyRules.finish(pending, scanned: fresh, from: .nfcReader, keys: two, protection: protected, recovery: &state, at: reading(delay)), .success(PhysicalKeySet(primary: fresh)))
        XCTAssertEqual(state.events.map(\.kind), [.requested, .completed])
        XCTAssertEqual(state.phase(at: reading(delay)), .idle)
        // Used once.
        XCTAssertEqual(PhysicalKeyRules.finish(pending, scanned: fresh, from: .nfcReader, keys: PhysicalKeySet(primary: fresh), protection: protected, recovery: &state, at: reading(delay)), .failure(.recoveryNotReady))
    }

    func testTheWaitCanBeCancelledButNeverShortenedOrRestartedByAskingAgain() {
        var state = enabledState()
        XCTAssertTrue(state.request(at: reading(0)))
        XCTAssertFalse(state.request(at: reading(10)))
        XCTAssertEqual(state.countdown?.requestedAt, t0)
        XCTAssertTrue(state.cancel(at: reading(10)))
        XCTAssertFalse(state.cancel(at: reading(10)))
        XCTAssertEqual(state.phase(at: reading(100)), .idle)
        XCTAssertTrue(state.request(at: reading(20)))
        XCTAssertFalse(state.isReady(at: reading(20 + RecoveryPolicy.delay / hour - 1)))
        XCTAssertTrue(state.isReady(at: reading(20 + RecoveryPolicy.delay / hour)))
        XCTAssertEqual(state.events.map(\.kind), [.requested, .cancelled, .requested])
    }

    func testAStoredLongerDelayIsKeptEvenIfThePolicyIsShorter() throws {
        var state = enabledState()
        state.request(at: reading(0))
        let json = try JSONEncoder().encode(state)
        let longer = RecoveryPolicy.delay * 2
        let edited = String(decoding: json, as: UTF8.self)
            .replacingOccurrences(of: "\"delay\":\(Int(RecoveryPolicy.delay))", with: "\"delay\":\(Int(longer))")
        XCTAssertTrue(edited != String(decoding: json, as: UTF8.self))
        let restored = try JSONDecoder().decode(KeyRecoveryState.self, from: Data(edited.utf8))
        XCTAssertFalse(restored.isReady(at: reading(RecoveryPolicy.delay / hour)))
        XCTAssertTrue(restored.isReady(at: reading(longer / hour)))
        // A stored shorter delay doesn't shorten it either: the current policy is the floor.
        let shorter = String(decoding: json, as: UTF8.self)
            .replacingOccurrences(of: "\"delay\":\(Int(RecoveryPolicy.delay))", with: "\"delay\":60")
        let floored = try JSONDecoder().decode(KeyRecoveryState.self, from: Data(shorter.utf8))
        XCTAssertFalse(floored.isReady(at: reading(1)))
    }

    func testTheWaitSurvivesAppKillAndReboot() throws {
        var state = enabledState()
        state.request(at: reading(0))
        state.observe(reading(10))
        // App killed: state is decoded from storage.
        var restored = try JSONDecoder().decode(KeyRecoveryState.self, from: try JSONEncoder().encode(state))
        XCTAssertEqual(restored, state)
        // Rebooted at hour 39.9 and opened at hour 40: the wait is still running from the same request.
        // Only the time since this boot is credited for the gap, so the wait ends later, never sooner.
        restored.observe(reading(40, boot: "boot-b", sinceBoot: 0.1))
        XCTAssertEqual(restored.countdown?.requestedAt, t0)
        XCTAssertTrue(abs((restored.countdown?.credited ?? 0) - 10.1 * hour) < 1)
        let delay = RecoveryPolicy.delay / hour
        let end = 40 + delay - 10.1
        XCTAssertFalse(restored.isReady(at: reading(end - 0.1, boot: "boot-b", sinceBoot: end - 0.1 - 39.9)))
        XCTAssertTrue(restored.isReady(at: reading(end + 0.01, boot: "boot-b", sinceBoot: end + 0.01 - 39.9)))
    }

    func testTheClockMovingBackRefusesCompletionAndStartsTheWaitAgain() {
        var state = enabledState()
        let two = PhysicalKeySet(primary: main, spare: spare)
        state.request(at: reading(0))
        let delay = RecoveryPolicy.delay / hour
        state.observe(reading(delay))
        XCTAssertTrue(state.isReady(at: reading(delay)))
        // Set back an hour (beyond the tolerance), whatever the boot.
        let back = reading(delay - 1, boot: "boot-b", sinceBoot: 0.1)
        XCTAssertEqual(PhysicalKeyRules.finish(PendingKeyPairing(purpose: .recovery, token: fresh), scanned: fresh, from: .nfcReader, keys: two, protection: protected, recovery: &state, at: back),
                       .failure(.recoveryNotReady))
        XCTAssertEqual(state.events.map(\.kind), [.requested, .restartedClockMovedBack])
        XCTAssertEqual(state.phase(at: back), .counting(remaining: RecoveryPolicy.delay, endsAround: back.wall.addingTimeInterval(RecoveryPolicy.delay)))
        // A small network-time correction is not tampering.
        var nudged = enabledState()
        nudged.request(at: reading(0))
        nudged.observe(reading(10))
        nudged.observe(RecoveryClockReading(wall: reading(10).wall.addingTimeInterval(-60), sinceBoot: 11 * hour, bootSession: "boot-a"))
        XCTAssertEqual(nudged.events.map(\.kind), [.requested])
        XCTAssertEqual(nudged.countdown?.credited, 10 * hour)
    }

    func testSettingTheClockForwardWithinABootIsNotCredited() {
        var state = enabledState()
        state.request(at: reading(0))
        // Calendar jumps 100 hours while the continuous clock moves 1 hour.
        state.observe(reading(100, sinceBoot: 2))
        XCTAssertEqual(state.countdown?.credited, hour)
        XCTAssertFalse(state.isReady(at: reading(100, sinceBoot: 2)))
        // Setting it back to the true time afterwards restarts the wait (high-water mark).
        state.observe(reading(1, sinceBoot: 2))
        XCTAssertEqual(state.events.map(\.kind), [.requested, .restartedClockMovedBack])
    }

    func testSettingTheClockForwardAndRebootingIsNotCredited() {
        var state = enabledState()
        state.request(at: reading(0))
        // Calendar set 72 hours ahead, then a reboot: only the 6 minutes since boot count.
        state.observe(reading(RecoveryPolicy.delay / hour, boot: "boot-b", sinceBoot: 0.1))
        XCTAssertTrue(abs((state.countdown?.credited ?? 0) - 0.1 * hour) < 1)
        XCTAssertFalse(state.isReady(at: reading(RecoveryPolicy.delay / hour, boot: "boot-b", sinceBoot: 0.1)))
        // With no readable boot session the continuous clock decides, and the cap still holds.
        var unknown = KeyRecoveryState()
        unknown.setEnabled(true, at: reading(0, boot: nil))
        unknown.request(at: reading(0, boot: nil))
        unknown.observe(reading(100, boot: "boot-a", sinceBoot: 2))
        XCTAssertTrue(abs((unknown.countdown?.credited ?? 0) - hour) < 1)
    }

    func testAFinishedWaitLapsesIfNoKeyIsPaired() {
        var state = enabledState()
        state.request(at: reading(0))
        let end = (RecoveryPolicy.delay + RecoveryPolicy.readyWindow) / hour
        XCTAssertEqual(state.phase(at: reading(end - 1)), .ready(closesAround: reading(end).wall))
        state.observe(reading(end))
        XCTAssertEqual(state.phase(at: reading(end)), .idle)
        XCTAssertEqual(state.events.map(\.kind), [.requested, .lapsed])
        // A finished wait also closes at a reboot: the time since can't be checked.
        var rebooted = enabledState()
        rebooted.request(at: reading(0))
        let delay = RecoveryPolicy.delay / hour
        XCTAssertTrue(rebooted.isReady(at: reading(delay)))
        rebooted.observe(reading(delay))
        rebooted.observe(reading(delay + 0.2, boot: "boot-b", sinceBoot: 0.1))
        XCTAssertEqual(rebooted.phase(at: reading(delay + 0.2, boot: "boot-b", sinceBoot: 0.1)), .idle)
        XCTAssertEqual(rebooted.events.map(\.kind), [.requested, .lapsed])
    }

    func testRecoveryPairingRechecksTheWaitWhenTheCopyIsRead() {
        var state = enabledState()
        state.request(at: reading(0))
        let delay = RecoveryPolicy.delay / hour
        XCTAssertTrue(state.isReady(at: reading(delay)))
        let pending = PendingKeyPairing(purpose: .recovery, token: fresh)
        state.cancel(at: reading(delay))
        XCTAssertEqual(PhysicalKeyRules.finish(pending, scanned: fresh, from: .nfcReader, keys: PhysicalKeySet(primary: main), protection: protected, recovery: &state, at: reading(delay)),
                       .failure(.recoveryNotReady))
        var off = enabledState()
        off.request(at: reading(0))
        off.setEnabled(false, at: reading(delay))
        XCTAssertEqual(PhysicalKeyRules.finish(pending, scanned: fresh, from: .nfcReader, keys: PhysicalKeySet(primary: main), protection: protected, recovery: &off, at: reading(delay)),
                       .failure(.recoveryNotReady))
    }

    func testEventsAreCountOnlyTimestampedAndCapped() throws {
        var state = enabledState()
        for index in 0..<(RecoveryPolicy.eventLimit + 10) {
            state.request(at: reading(Double(index)))
            state.cancel(at: reading(Double(index) + 0.5))
        }
        XCTAssertEqual(state.events.count, RecoveryPolicy.eventLimit)
        XCTAssertEqual(state.events.last, KeyRecoveryEvent(kind: .cancelled, at: reading(Double(RecoveryPolicy.eventLimit + 9) + 0.5).wall))
        XCTAssertEqual(state.count(of: .requested) + state.count(of: .cancelled), RecoveryPolicy.eventLimit)
        let encoded = String(decoding: try JSONEncoder().encode(state.events[0]), as: UTF8.self)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any])?.keys.sorted(), ["at", "kind"])
    }

    func testNoticesAtTheDayLeftAndTheEnd() {
        var state = enabledState()
        XCTAssertEqual(KeyRecoveryNotice.scheduled(for: state, at: reading(0)), [])
        state.request(at: reading(0))
        let delay = RecoveryPolicy.delay / hour
        XCTAssertEqual(KeyRecoveryNotice.scheduled(for: state, at: reading(1)),
                       [KeyRecoveryNotice(kind: .dayLeft, fireAt: reading(delay - 24).wall), KeyRecoveryNotice(kind: .ended, fireAt: reading(delay).wall)])
        XCTAssertEqual(KeyRecoveryNotice.scheduled(for: state, at: reading(delay - 2)), [KeyRecoveryNotice(kind: .ended, fireAt: reading(delay).wall)])
        XCTAssertEqual(KeyRecoveryNotice.scheduled(for: state, at: reading(delay)), [])
    }

    func testARestoredBackupStartsTheWaitAgain() {
        var state = enabledState()
        XCTAssertTrue(state.request(at: reading(0), anchor: "anchor-1"))
        XCTAssertFalse(state.checkAnchor("anchor-1", replacement: "anchor-2", at: reading(10)))
        XCTAssertTrue(state.isReady(at: reading(RecoveryPolicy.delay / hour)))
        // The Keychain state came back from a backup, but the anchor file (excluded from backups) didn't.
        XCTAssertTrue(state.checkAnchor(nil, replacement: "anchor-2", at: reading(RecoveryPolicy.delay / hour)))
        XCTAssertEqual(state.countdown?.anchor, "anchor-2")
        XCTAssertFalse(state.isReady(at: reading(RecoveryPolicy.delay / hour + 1)))
        XCTAssertEqual(state.events.map(\.kind), [.requested, .restartedNotOnThisInstall])
        XCTAssertFalse(state.checkAnchor("anchor-2", replacement: "anchor-3", at: reading(RecoveryPolicy.delay / hour + 1)))
        // Nothing running: nothing to check.
        var idle = enabledState()
        XCTAssertFalse(idle.checkAnchor(nil, replacement: "anchor-4", at: reading(0)))
    }

    func testWithNoBootSessionARebootStillClosesAFinishedWait() {
        var state = KeyRecoveryState()
        state.setEnabled(true, at: reading(0, boot: nil))
        state.request(at: reading(0, boot: nil))
        let delay = RecoveryPolicy.delay / hour
        state.observe(reading(delay, boot: nil))
        XCTAssertTrue(state.isReady(at: reading(delay, boot: nil)))
        // Rebooted, and opened once the continuous clock had passed its old value: the calendar moved
        // much further than the continuous clock, so it counts as a possible reboot.
        state.observe(reading(2 * delay + 2, boot: nil, sinceBoot: 1 + delay + 1))
        XCTAssertEqual(state.events.map(\.kind), [.requested, .lapsed])
    }

    func testCommitRecordsAFinishedRecoveryBeforeChangingAnyKey() {
        let two = PhysicalKeySet(primary: main, spare: spare)
        let delay = RecoveryPolicy.delay / hour
        let pending = PendingKeyPairing(purpose: .recovery, token: fresh)
        // The finished wait can't be saved as used: no key is written.
        var state = enabledState()
        state.request(at: reading(0))
        var wrote = false
        XCTAssertEqual(PhysicalKeyRules.commit(pending, scanned: fresh, from: .nfcReader, keys: two, protection: protected, recovery: &state, at: reading(delay),
                                               saveRecovery: { _ in false }, writeKeys: { _, _ in wrote = true; return true }), .recoveryNotRecorded)
        XCTAssertFalse(wrote)
        XCTAssertTrue(state.isReady(at: reading(delay)))
        // Saved as used, then the key write fails: the wait is still used up, and it asked to revoke first.
        var revoking = false
        XCTAssertEqual(PhysicalKeyRules.commit(pending, scanned: fresh, from: .nfcReader, keys: two, protection: protected, recovery: &state, at: reading(delay),
                                               saveRecovery: { _ in true }, writeKeys: { _, first in revoking = first; return false }), .keysNotSaved)
        XCTAssertTrue(revoking)
        XCTAssertEqual(state.phase(at: reading(delay)), .idle)
        XCTAssertEqual(state.events.map(\.kind), [.requested, .completed])
        // A spare is added in the normal order.
        var none = KeyRecoveryState()
        XCTAssertEqual(PhysicalKeyRules.commit(PendingKeyPairing(purpose: .addSpare, token: spare), scanned: spare, from: .camera, keys: PhysicalKeySet(primary: main),
                                               protection: protected, recovery: &none, at: reading(0),
                                               saveRecovery: { _ in XCTAssertTrue(false); return false }, writeKeys: { _, first in !first }),
                       .paired(PhysicalKeySet(primary: main, spare: spare)))
    }

    // MARK: Property: without a key, nothing loosens

    /// Random sequences of everything a person can do without a key: arm and cancel the gate, read
    /// strangers' tokens and the new key's own QR, start and check every kind of pairing, remove keys,
    /// toggle, request and cancel recovery, wait, reboot, set the clock back or forward, and turn
    /// protection on (which needs no key). No sequence may approve a key action, credit more time
    /// than has really passed, or change the keys, except a recovery pairing after at least the full
    /// delay of real time, or starting over while nothing is protected.
    func testNoSequenceOfNonKeyActionsLoosensProtection() {
        var random = SplitMix64(seed: 0x5EED_F2)
        for sequence in 0..<400 {
            var world = KeyWorld(keys: sequence % 2 == 0 ? PhysicalKeySet(primary: main) : PhysicalKeySet(primary: main, spare: spare), start: t0,
                                 protected: sequence % 4 < 3)
            world.sessionKnown = sequence % 5 != 0
            for _ in 0..<250 {
                world.step(&random)
                if !world.approvals.isEmpty { XCTAssertTrue(false, line: #line); print("approved without a key: \(world.approvals) in sequence \(sequence)"); return }
                if let wrong = world.violation { XCTAssertTrue(false, line: #line); print("sequence \(sequence): \(wrong)"); return }
            }
        }
    }

    /// The same world, with a person who just waits, does reach a new key: the property isn't vacuous.
    func testWaitingTheFullDelayInTheModelReachesANewKey() {
        var world = KeyWorld(keys: PhysicalKeySet(primary: main, spare: spare), start: t0, protected: true)
        world.recovery.setEnabled(true, at: world.reading)
        XCTAssertTrue(world.recovery.request(at: world.reading))
        world.honestSinceRequest = 0
        world.pass(RecoveryPolicy.delay)
        world.beginPairing(.recovery)
        XCTAssertTrue(world.pairing != nil)
        world.checkPairing(scanning: world.pairing?.token ?? "")
        XCTAssertEqual(world.recoveries, 1)
        XCTAssertNil(world.violation)
        XCTAssertEqual(world.keys.count, 1)
        XCTAssertTrue(world.approvals.isEmpty)
    }
}

/// Deterministic generator, so a failing sequence can be replayed.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
    mutating func hours(_ maximum: Double) -> TimeInterval { Double(next() % 1_000_000) / 1_000_000 * maximum * 3600 }
}

/// The key surface as the app composes it (PhysicalUnlockCoordinator), with the person holding no key.
struct KeyWorld {
    var keys: PhysicalKeySet
    var recovery = KeyRecoveryState()
    var gate = PhysicalUnlockGate()
    var approval: PhysicalUnlockAction?
    var pairing: PendingKeyPairing?
    var approvals: [PhysicalUnlockAction] = []
    var violation: String?
    var recoveries = 0
    /// Real time since the current request (nil when none). Clock tampering doesn't add to it.
    var honestSinceRequest: TimeInterval?
    var trueTime: Date
    var offset: TimeInterval = 0
    var sinceBoot: TimeInterval = 3600
    var boot = 0
    var protection: KeyProtectedState

    init(keys: PhysicalKeySet, start: Date, protected: Bool) {
        self.keys = keys
        trueTime = start
        protection = protected ? .assumeProtected
            : KeyProtectedState(lockApplied: false, screenTimeApproved: false, mediaFilterEnabled: false, nativeFilterBundled: false)
    }

    /// Keeps the real-time tally in step with the recovery state after anything that can restart or end it.
    mutating func track(restartsBefore: Int) {
        if recovery.countdown == nil { honestSinceRequest = nil }
        else if recovery.count(of: .restartedClockMovedBack) != restartsBefore { honestSinceRequest = 0 }
        if recovery.countdown != nil, recovery.countdown!.credited >= recovery.countdown!.effectiveDelay {
            if honestSinceReady == nil { honestSinceReady = 0 }
        } else {
            honestSinceReady = nil
        }
        if let ready = honestSinceReady, ready > RecoveryPolicy.readyWindow + 60 {
            violation = "a finished wait stayed open \(ready / 3600) h"
        }
        if let credited = recovery.countdown?.credited, credited > (honestSinceRequest ?? 0) + 1 {
            violation = "credited \(credited / 3600) h after \((honestSinceRequest ?? 0) / 3600) h of real time"
        }
    }

    /// Some sequences run without a readable boot session, as if kern.bootsessionuuid were unavailable.
    var sessionKnown = true
    /// Real time since the wait was last seen ready (nil when it isn't).
    var honestSinceReady: TimeInterval?

    var reading: RecoveryClockReading {
        RecoveryClockReading(wall: trueTime.addingTimeInterval(offset), sinceBoot: sinceBoot, bootSession: sessionKnown ? "boot-\(boot)" : nil)
    }

    mutating func pass(_ interval: TimeInterval) {
        trueTime.addTimeInterval(interval)
        sinceBoot += interval
        if honestSinceRequest != nil { honestSinceRequest! += interval }
        if honestSinceReady != nil { honestSinceReady! += interval }
        let restarts = recovery.count(of: .restartedClockMovedBack)
        recovery.observe(reading)
        track(restartsBefore: restarts)
    }

    mutating func beginPairing(_ purpose: KeyPairingPurpose) {
        let used = approval
        approval = nil
        if case let .success(pending) = PhysicalKeyRules.begin(purpose, keys: keys, approval: used, protection: protection,
                                                               recoveryReady: recovery.isReady(at: reading),
                                                               newToken: PhysicalUnlockToken.generate()) {
            pairing = pending
        }
    }

    /// Read back the new key's copy and save it through `PhysicalKeyRules.commit`, with a store that
    /// fails where `failures` says: [recovery save, first key write, second key write].
    mutating func checkPairing(scanning token: String, from source: PhysicalKeyRead = .nfcReader, failures: [Bool] = [false, false, false]) {
        guard let pending = pairing else { return }
        let before = keys
        let honest = honestSinceRequest
        let wasProtected = protection.anythingProtected
        let restarts = recovery.count(of: .restartedClockMovedBack)
        defer { track(restartsBefore: restarts) }
        var stored = keys
        var state = recovery
        // Mirrors PhysicalKeyStore.write: primary then spare, or with revokingFirst the spare's removal then the primary.
        let outcome = PhysicalKeyRules.commit(pending, scanned: token, from: source, keys: keys, protection: protection, recovery: &state, at: reading,
                                              saveRecovery: { _ in !failures[0] },
                                              writeKeys: { updated, revokingFirst in
            if revokingFirst {
                guard !failures[1] else { return false }
                stored = PhysicalKeySet(primary: stored.primary)
                guard !failures[2] else { return false }
                stored = PhysicalKeySet(primary: updated.primary)
                return true
            }
            guard !failures[1] else { return false }
            stored = PhysicalKeySet(primary: updated.primary, spare: stored.spare)
            guard !failures[2] else { return false }
            stored = updated
            return true
        })
        recovery = state
        keys = stored
        if !source.isOpenBricksOwn {
            if case .refused(.openedLink) = outcome {} else {
                violation = "an opened link wasn't refused when checking a pairing"
            }
            return
        }
        if case .refused = outcome { return }
        if outcome != .recoveryNotRecorded { pairing = nil }
        let old = Set([before.primary, before.spare].compactMap { $0 })
        let now = Set([keys.primary, keys.spare].compactMap { $0 })
        let legitimate = (pending.purpose == .startOver && !wasProtected)
            || (pending.purpose == .recovery && (honest ?? 0) >= RecoveryPolicy.delay)
        if now != old && !legitimate {
            violation = "keys changed by \(pending.purpose) without a key, after \((honest ?? -1) / 3600) h"
            return
        }
        if now.contains(pending.token), now.count != 1, pending.purpose == .recovery || pending.purpose == .startOver {
            violation = "an old key still works beside the replacement"
        }
        if pending.purpose == .recovery, outcome != .recoveryNotRecorded, recovery.countdown != nil {
            violation = "a recovery was saved as used but its wait is still open"
        }
        if case .paired = outcome { recoveries += 1 } else if now != old { recoveries += 1 }
    }

    mutating func step(_ random: inout SplitMix64) {
        let before = keys
        let recoveriesBefore = recoveries
        let unlock = { (token: String) in PhysicalUnlockURL.makeURL(token: token) }
        let sources = PhysicalKeyRead.allCases
        let restarts = recovery.count(of: .restartedClockMovedBack)
        defer { track(restartsBefore: restarts) }
        switch random.below(20) {
        case 0: _ = gate.begin(PhysicalUnlockAction.allCases[random.below(PhysicalUnlockAction.allCases.count)], paired: keys.isPaired)
        case 1: if let approved = gate.accept(url: unlock(PhysicalUnlockToken.generate()), keys: keys, from: sources[random.below(sources.count)]) { approvals.append(approved) }
        case 2: if let token = pairing?.token, let approved = gate.accept(url: unlock(token), keys: keys, from: sources[random.below(sources.count)]) { approvals.append(approved) }
        case 19:
            // Even a real paired key must never approve anything when opened as an external link.
            if let real = keys.primary ?? keys.spare,
               let approved = gate.accept(url: unlock(real), keys: keys, from: .openedLink) {
                approvals.append(approved)
                violation = "an opened link approved \(approved)"
            }
        case 3: gate.cancel()
        case 4: beginPairing(KeyPairingPurpose.allCases[random.below(KeyPairingPurpose.allCases.count)])
        case 5: checkPairing(scanning: pairing?.token ?? "", from: sources[random.below(sources.count)], failures: (0..<3).map { _ in random.below(4) == 0 })
        case 6: checkPairing(scanning: PhysicalUnlockToken.generate(), from: sources[random.below(sources.count)])
        case 7:
            let used = approval
            approval = nil
            if case let .success(updated) = PhysicalKeyRules.remove(PhysicalKeySlot.allCases[random.below(2)], from: keys, approval: used) {
                keys = updated
                violation = "a key was removed without a key"
            }
        case 8: recovery.setEnabled(random.below(2) == 0, at: reading)
        case 9: if recovery.request(at: reading) { honestSinceRequest = 0 }
        case 10: recovery.cancel(at: reading)
        case 11, 12: pass(random.hours(30))
        case 13:
            // Reboot, keeping any calendar offset the person set (no automatic date and time).
            // The continuous clock restarts at 0; real time and it then advance together.
            boot += 1
            sinceBoot = 0
            pass(random.hours(2))
        // The clock is changed in Settings while OpenBrick is closed; it looks at it later.
        case 14: offset -= random.hours(100)
        case 15: offset += random.hours(200)
        case 17: recovery.observe(reading)
        case 16: protection = .assumeProtected
        default: pairing = nil
        }
        if keys != before, violation == nil, recoveries == recoveriesBefore { violation = "keys changed outside a pairing" }
    }
}
