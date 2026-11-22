import XCTest
@testable import StillCore

final class LockStatusTests: XCTestCase {
    private let ready = LockInput(screenTimeAllowed: true, appCount: 2, categoryCount: 0, keyPaired: true, locked: false)

    func testSetupRunsScreenTimeThenAppsThenKey() {
        XCTAssertEqual(LockStatus.resolve(LockInput()).primary.kind, .allowScreenTime)
        XCTAssertEqual(LockStatus.resolve(LockInput(screenTimeAllowed: true)).primary.kind, .chooseApps)
        XCTAssertEqual(LockStatus.resolve(LockInput(screenTimeAllowed: true, appCount: 1)).primary.kind, .makeKey)
        XCTAssertEqual(LockStatus.resolve(LockInput(screenTimeAllowed: true, categoryCount: 1, keyPaired: true)).primary.kind, .turnOn)
    }

    func testNothingIsLockedUntilTheLockIsOn() {
        let headlines = ["allow Screen Time.", "pick what should wait.", "make your key."]
        for (input, headline) in zip([LockInput(), LockInput(screenTimeAllowed: true), LockInput(screenTimeAllowed: true, appCount: 1)], headlines) {
            let status = LockStatus.resolve(input)
            XCTAssertEqual(status.headline, headline)
            XCTAssertEqual(status.tone, .off)
        }
        XCTAssertEqual(LockStatus.resolve(ready).headline, "the lock is off.")
    }

    func testTheLockCannotBeTurnedOnWithoutAKey() {
        var input = ready
        input.keyPaired = false
        let status = LockStatus.resolve(input)
        XCTAssertEqual(status.primary.kind, .makeKey)
        XCTAssertEqual(status.key, "not paired")
    }

    func testTurningOnNeedsNoKeyAndTurningOffDoes() {
        XCTAssertFalse(LockStatus.resolve(ready).primary.needsKey)
        var input = ready
        input.locked = true
        let status = LockStatus.resolve(input)
        XCTAssertEqual(status.tone, .on)
        XCTAssertEqual(status.headline, "all locked.")
        XCTAssertEqual(status.primary.kind, .turnOffWithKey)
        XCTAssertEqual(status.primary.title, "turn off with your key")
        XCTAssertTrue(status.primary.needsKey)
    }

    func testWithdrawnScreenTimeAccessIsNotShownAsLocked() {
        var input = ready
        input.locked = true
        input.screenTimeAllowed = false
        let status = LockStatus.resolve(input)
        XCTAssertEqual(status.tone, .attention)
        XCTAssertEqual(status.headline, "Screen Time is off.")
        XCTAssertEqual(status.primary.kind, .allowScreenTime)
        XCTAssertEqual(status.screenTime, "not allowed")
    }

    func testSelectionLineGrammar() {
        XCTAssertEqual(LockStatus.selection(LockInput()), "none chosen")
        XCTAssertEqual(LockStatus.selection(LockInput(appCount: 1)), "1 app")
        XCTAssertEqual(LockStatus.selection(LockInput(appCount: 3)), "3 apps")
        XCTAssertEqual(LockStatus.selection(LockInput(categoryCount: 1)), "1 category")
        XCTAssertEqual(LockStatus.selection(LockInput(appCount: 1, categoryCount: 2)), "1 app, 2 categories")
    }

    func testCopyMakesNoClaimAboutFilteringOrNamedApps() {
        let inputs = [LockInput(), LockInput(screenTimeAllowed: true), LockInput(screenTimeAllowed: true, appCount: 1), ready,
                      LockInput(screenTimeAllowed: true, appCount: 1, keyPaired: true, locked: true), LockInput(appCount: 1, keyPaired: true, locked: true)]
        for input in inputs {
            let status = LockStatus.resolve(input)
            let copy = [status.headline, status.detail, status.primary.title].joined(separator: " ").lowercased()
            for word in ["filter", "instagram", "vpn", "certificate", "!"] { XCTAssertFalse(copy.contains(word)) }
        }
    }
}
