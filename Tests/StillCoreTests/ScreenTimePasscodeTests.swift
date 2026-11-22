import XCTest
@testable import StillCore

private struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Returns the values it's given, in order, then falls back to a seeded stream.
private struct ScriptedRNG: RandomNumberGenerator {
    var script: [UInt64]
    var rest = SeededRNG(state: 1)
    mutating func next() -> UInt64 { script.isEmpty ? rest.next() : script.removeFirst() }
}

private final class MemoryStore: ScreenTimePasscodeStore {
    var stored: ScreenTimePasscodeStoreRead = .absent
    var writes = 0
    var failWrites = false
    func read() -> ScreenTimePasscodeStoreRead { stored }
    func write(_ data: Data) -> Bool {
        guard !failWrites else { return false }
        writes += 1
        stored = .value(data)
        return true
    }
    var record: ScreenTimePasscodeRecord? {
        guard case .value(let data) = stored else { return nil }
        return try? JSONDecoder().decode(ScreenTimePasscodeRecord.self, from: data)
    }
}

final class ScreenTimePasscodeTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Generation

    func testOnlyFourASCIIDigitsMakeAPasscode() {
        XCTAssertNotNil(ScreenTimePasscode(digits: "4831"))
        for bad in ["", "483", "48310", "48a1", "４８３１", " 483", "-483"] {
            XCTAssertNil(ScreenTimePasscode(digits: bad), bad)
        }
    }

    func testGuessableCodesAreRecognised() {
        for code in ["0000", "7777", "1234", "6789", "8901", "9876", "3210", "1212", "1122", "1987", "2026", "2580", "6969"] {
            XCTAssertTrue(ScreenTimePasscode.isGuessable(code), code)
        }
        for code in ["4831", "7305", "0461", "5928"] {
            XCTAssertFalse(ScreenTimePasscode.isGuessable(code), code)
        }
    }

    func testGenerationIsNeverGuessableAndSpreadsOut() {
        var rng = SeededRNG(state: 42)
        var seen = Set<String>()
        for _ in 0..<5000 {
            let code = ScreenTimePasscode.generate(using: &rng)
            XCTAssertNotNil(ScreenTimePasscode(digits: code.digits))
            XCTAssertFalse(ScreenTimePasscode.isGuessable(code.digits), code.digits)
            seen.insert(code.digits)
        }
        XCTAssertGreaterThan(seen.count, 3000, "5000 draws from ~9,600 codes should rarely repeat")
        var firstDigits = Set<Character>()
        seen.forEach { firstDigits.insert($0.first!) }
        XCTAssertEqual(firstDigits.count, 10, "every leading digit, including 0, turns up")
    }

    func testGenerationDrawsAgainWhenTheFirstDrawIsGuessable() {
        // A stream of zeros makes Int.random(in: 0...9999) draw 0, which is "0000": guessable, so
        // generation has to draw again until the scripted zeros run out.
        var rng = ScriptedRNG(script: Array(repeating: 0, count: 64))
        let code = ScreenTimePasscode.generate(using: &rng)
        XCTAssertFalse(ScreenTimePasscode.isGuessable(code.digits))
        XCTAssertNotEqual(code.digits, "0000")
    }

    func testTheCodeNeverPrintsItself() {
        let code = ScreenTimePasscode(digits: "4831")!
        XCTAssertFalse("\(code)".contains("4831"))
        XCTAssertFalse(String(reflecting: code).contains("4831"))
        let record = ScreenTimePasscodeRecord(current: "4831", previous: "7305", createdAt: t0)
        XCTAssertFalse("\(record)".contains("4831"))
        XCTAssertFalse(String(reflecting: record).contains("7305"))
    }

    // MARK: First code, shown once

    func testAnEmptyVaultMakesACodeSavesItFirstAndShowsItOnce() throws {
        let store = MemoryStore()
        var vault = ScreenTimePasscodeVault(store: store)
        XCTAssertEqual(vault.phase, .empty)
        XCTAssertNil(vault.visible(now: t0))

        var rng = SeededRNG(state: 7)
        try vault.create(now: t0, using: &rng)
        guard case .new(let code, _) = vault.phase else { return XCTFail("expected the new code to show") }
        XCTAssertEqual(store.writes, 1, "saved before it's shown")
        XCTAssertEqual(store.record?.current, code.digits)
        XCTAssertNil(store.record?.previous)
        XCTAssertEqual(vault.visible(now: t0.addingTimeInterval(9 * 60)), code, "long enough to type it into Settings")

        vault.hide()
        XCTAssertEqual(vault.phase, .hidden)
        XCTAssertNil(vault.visible(now: t0))
    }

    func testTheFirstCodeHidesItselfAfterTenMinutes() throws {
        var vault = ScreenTimePasscodeVault(store: MemoryStore())
        var rng = SeededRNG(state: 7)
        try vault.create(now: t0, using: &rng)
        XCTAssertNil(vault.visible(now: t0.addingTimeInterval(ScreenTimePasscodeVault.showNewFor)))
        vault.expire(now: t0.addingTimeInterval(ScreenTimePasscodeVault.showNewFor - 1))
        XCTAssertNotEqual(vault.phase, .hidden)
        vault.expire(now: t0.addingTimeInterval(ScreenTimePasscodeVault.showNewFor))
        XCTAssertEqual(vault.phase, .hidden)
    }

    func testOnceHiddenTheFirstCodeCantBeShownOrRemadeWithoutTheKey() throws {
        let store = MemoryStore()
        var vault = ScreenTimePasscodeVault(store: store)
        var rng = SeededRNG(state: 7)
        try vault.create(now: t0, using: &rng)
        vault.hide()

        XCTAssertThrowsError(try vault.create(now: t0, using: &rng)) { XCTAssertEqual($0 as? ScreenTimePasscodeVault.Failure, .notAllowedNow) }
        XCTAssertThrowsError(try vault.prepareReplacement(now: t0, using: &rng))
        XCTAssertEqual(store.writes, 1)

        // Relaunching the app reads the store: hidden, not new.
        let relaunched = ScreenTimePasscodeVault(store: store)
        XCTAssertEqual(relaunched.phase, .hidden)
        XCTAssertNil(relaunched.visible(now: t0))
    }

    func testAFailedSaveShowsNothing() {
        let store = MemoryStore()
        store.failWrites = true
        var vault = ScreenTimePasscodeVault(store: store)
        var rng = SeededRNG(state: 7)
        XCTAssertThrowsError(try vault.create(now: t0, using: &rng)) { XCTAssertEqual($0 as? ScreenTimePasscodeVault.Failure, .saveFailed) }
        XCTAssertEqual(vault.phase, .empty)
        XCTAssertNil(vault.visible(now: t0))
    }

    func testAnUnreadableStoreOffersNothingAndIsNeverTreatedAsEmpty() {
        let store = MemoryStore()
        store.stored = .unavailable
        var vault = ScreenTimePasscodeVault(store: store)
        XCTAssertEqual(vault.phase, .unavailable)
        var rng = SeededRNG(state: 7)
        XCTAssertThrowsError(try vault.create(now: t0, using: &rng))
        XCTAssertThrowsError(try vault.reveal(approvedBy: .revealScreenTimePasscode, now: t0))
        XCTAssertEqual(store.writes, 0)

        store.stored = .value(Data("not json".utf8))
        XCTAssertEqual(ScreenTimePasscodeVault(store: store).phase, .unavailable, "a damaged record isn't overwritten by a new code")
        store.stored = .value(try! JSONEncoder().encode(ScreenTimePasscodeRecord(current: "4831", pending: "12", createdAt: t0)))
        XCTAssertEqual(ScreenTimePasscodeVault(store: store).phase, .unavailable, "a damaged pending code counts as damage too")
    }

    func testAStoreThatFillsAfterLaunchIsNotOverwritten() {
        let store = MemoryStore()
        var vault = ScreenTimePasscodeVault(store: store)
        store.stored = .value(try! JSONEncoder().encode(ScreenTimePasscodeRecord(current: "4831", createdAt: t0)))
        var rng = SeededRNG(state: 7)
        XCTAssertThrowsError(try vault.create(now: t0, using: &rng))
        XCTAssertEqual(store.record?.current, "4831")
    }

    // MARK: Key gating

    func testRevealNeedsExactlyTheRevealAction() throws {
        let store = MemoryStore()
        store.stored = .value(try JSONEncoder().encode(ScreenTimePasscodeRecord(current: "4831", createdAt: t0)))
        var vault = ScreenTimePasscodeVault(store: store)
        XCTAssertEqual(vault.phase, .hidden)

        XCTAssertThrowsError(try vault.reveal(approvedBy: nil, now: t0)) { XCTAssertEqual($0 as? ScreenTimePasscodeVault.Failure, .wrongKeyAction) }
        for other in PhysicalUnlockAction.allCases where other != .revealScreenTimePasscode {
            XCTAssertThrowsError(try vault.reveal(approvedBy: other, now: t0), "\(other)")
        }
        XCTAssertEqual(vault.phase, .hidden)

        try vault.reveal(approvedBy: .revealScreenTimePasscode, now: t0)
        XCTAssertEqual(vault.visible(now: t0)?.digits, "4831")
    }

    func testTheRevealFlowsThroughTheRealKeyGate() throws {
        let store = MemoryStore()
        store.stored = .value(try JSONEncoder().encode(ScreenTimePasscodeRecord(current: "4831", createdAt: t0)))
        var vault = ScreenTimePasscodeVault(store: store)
        let token = PhysicalUnlockToken.generate()

        var gate = PhysicalUnlockGate()
        XCTAssertTrue(gate.begin(.revealScreenTimePasscode, paired: true))
        let wrong = gate.accept(url: PhysicalUnlockURL.makeURL(token: PhysicalUnlockToken.generate()), expectedToken: token, from: .nfcReader)
        XCTAssertThrowsError(try vault.reveal(approvedBy: wrong, now: t0))
        XCTAssertNil(vault.visible(now: t0))

        let right = gate.accept(url: PhysicalUnlockURL.makeURL(token: token), expectedToken: token, from: .nfcReader)
        try vault.reveal(approvedBy: right, now: t0)
        XCTAssertEqual(vault.visible(now: t0)?.digits, "4831")

        // A key armed for something else doesn't reveal the code.
        vault.hide()
        XCTAssertTrue(gate.begin(.releaseLockdown, paired: true))
        let release = gate.accept(url: PhysicalUnlockURL.makeURL(token: token), expectedToken: token, from: .nfcReader)
        XCTAssertEqual(release, .releaseLockdown)
        XCTAssertThrowsError(try vault.reveal(approvedBy: release, now: t0))
    }

    func testARevealHidesItselfAfterAMinute() throws {
        let store = MemoryStore()
        store.stored = .value(try JSONEncoder().encode(ScreenTimePasscodeRecord(current: "4831", createdAt: t0)))
        var vault = ScreenTimePasscodeVault(store: store)
        try vault.reveal(approvedBy: .revealScreenTimePasscode, now: t0)
        XCTAssertNotNil(vault.visible(now: t0.addingTimeInterval(59)))
        XCTAssertNil(vault.visible(now: t0.addingTimeInterval(60)))
        vault.expire(now: t0.addingTimeInterval(30))
        XCTAssertNotEqual(vault.phase, .hidden)
        vault.expire(now: t0.addingTimeInterval(60))
        XCTAssertEqual(vault.phase, .hidden)
    }

    func testAnEmptyVaultHasNothingToReveal() {
        var vault = ScreenTimePasscodeVault(store: MemoryStore())
        XCTAssertThrowsError(try vault.reveal(approvedBy: .revealScreenTimePasscode, now: t0)) { XCTAssertEqual($0 as? ScreenTimePasscodeVault.Failure, .notAllowedNow) }
    }

    // MARK: Changing the code

    func testReplacingNeedsALiveRevealSavesTheNewCodeFirstAndKeepsThePreviousOne() throws {
        let store = MemoryStore()
        store.stored = .value(try JSONEncoder().encode(ScreenTimePasscodeRecord(current: "4831", createdAt: t0)))
        var vault = ScreenTimePasscodeVault(store: store)
        var rng = SeededRNG(state: 9)

        XCTAssertThrowsError(try vault.prepareReplacement(now: t0, using: &rng), "hidden: no")
        try vault.reveal(approvedBy: .revealScreenTimePasscode, now: t0)
        XCTAssertThrowsError(try vault.prepareReplacement(now: t0.addingTimeInterval(61), using: &rng), "an expired reveal: no")

        try vault.prepareReplacement(now: t0.addingTimeInterval(10), using: &rng)
        guard case .revealed(let current, nil, let new?, let until) = vault.phase else { return XCTFail("expected a pending code") }
        XCTAssertEqual(current.digits, "4831")
        XCTAssertNotEqual(new, current)
        XCTAssertEqual(until, t0.addingTimeInterval(10 + ScreenTimePasscodeVault.showNewFor), "time to change it in Settings")
        XCTAssertEqual(store.record?.current, "4831", "still current until confirmed")
        XCTAssertEqual(store.record?.pending, new.digits, "but saved before it's shown")
        XCTAssertThrowsError(try vault.prepareReplacement(now: t0.addingTimeInterval(20), using: &rng), "one change at a time")

        try vault.confirmReplacement(now: t0.addingTimeInterval(20))
        XCTAssertEqual(vault.phase, .hidden)
        XCTAssertEqual(store.record?.current, new.digits)
        XCTAssertEqual(store.record?.previous, "4831")
        XCTAssertNil(store.record?.pending)

        try vault.reveal(approvedBy: .revealScreenTimePasscode, now: t0.addingTimeInterval(30))
        guard case .revealed(let shown, let previous, nil, _) = vault.phase else { return XCTFail("expected a reveal") }
        XCTAssertEqual(shown, new)
        XCTAssertEqual(previous?.digits, "4831")
    }

    func testAnUnconfirmedChangeSurvivesHidingAndRelaunch() throws {
        let store = MemoryStore()
        store.stored = .value(try JSONEncoder().encode(ScreenTimePasscodeRecord(current: "4831", createdAt: t0)))
        var vault = ScreenTimePasscodeVault(store: store)
        var rng = SeededRNG(state: 9)
        try vault.reveal(approvedBy: .revealScreenTimePasscode, now: t0)
        try vault.prepareReplacement(now: t0, using: &rng)
        guard case .revealed(_, _, let new?, _) = vault.phase else { return XCTFail("expected a pending code") }
        vault.hide()
        XCTAssertThrowsError(try vault.confirmReplacement(now: t0), "confirming needs the key again once hidden")

        var relaunched = ScreenTimePasscodeVault(store: store)
        XCTAssertEqual(relaunched.phase, .hidden)
        try relaunched.reveal(approvedBy: .revealScreenTimePasscode, now: t0.addingTimeInterval(3600))
        guard case .revealed(let current, _, let pending?, _) = relaunched.phase else { return XCTFail("the pending code is still there") }
        XCTAssertEqual(current.digits, "4831")
        XCTAssertEqual(pending, new)
    }

    func testDiscardingAChangeKeepsTheCurrentCode() throws {
        let store = MemoryStore()
        store.stored = .value(try JSONEncoder().encode(ScreenTimePasscodeRecord(current: "4831", previous: "7305", createdAt: t0)))
        var vault = ScreenTimePasscodeVault(store: store)
        var rng = SeededRNG(state: 9)
        XCTAssertThrowsError(try vault.discardReplacement(now: t0), "nothing to discard while hidden")
        try vault.reveal(approvedBy: .revealScreenTimePasscode, now: t0)
        XCTAssertThrowsError(try vault.discardReplacement(now: t0), "nothing pending")
        try vault.prepareReplacement(now: t0, using: &rng)
        try vault.discardReplacement(now: t0.addingTimeInterval(5))
        guard case .revealed(let current, let previous, nil, _) = vault.phase else { return XCTFail("expected the reveal to stay") }
        XCTAssertEqual(current.digits, "4831")
        XCTAssertEqual(previous?.digits, "7305")
        XCTAssertEqual(store.record, ScreenTimePasscodeRecord(current: "4831", previous: "7305", createdAt: t0))
    }

    func testAFailedSaveDuringAChangeLeavesTheRecordAlone() throws {
        let store = MemoryStore()
        store.stored = .value(try JSONEncoder().encode(ScreenTimePasscodeRecord(current: "4831", createdAt: t0)))
        var vault = ScreenTimePasscodeVault(store: store)
        var rng = SeededRNG(state: 9)
        try vault.reveal(approvedBy: .revealScreenTimePasscode, now: t0)
        store.failWrites = true
        XCTAssertThrowsError(try vault.prepareReplacement(now: t0, using: &rng)) { XCTAssertEqual($0 as? ScreenTimePasscodeVault.Failure, .saveFailed) }
        guard case .revealed(_, _, nil, _) = vault.phase else { return XCTFail("no new code is shown when it couldn't be saved") }
        XCTAssertEqual(store.record?.current, "4831")
        XCTAssertNil(store.record?.pending)
    }
}
