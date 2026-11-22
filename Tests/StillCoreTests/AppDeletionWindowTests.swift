import XCTest
@testable import StillCore

final class AppDeletionWindowTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let all = ["still.lockdown", "still.tighten", "still.strict", "still.strict.guard"]

    func testOpeningLastsTwoMinutesThenBlocksAgain() throws {
        let data = try AppDeletionWindow.opening(at: now, lifted: all).encoded()
        XCTAssertFalse(AppDeletionWindow.deniesRemoval(fileData: data, now: now))
        XCTAssertFalse(AppDeletionWindow.deniesRemoval(fileData: data, now: now.addingTimeInterval(119)))
        XCTAssertTrue(AppDeletionWindow.deniesRemoval(fileData: data, now: now.addingTimeInterval(120)))
        XCTAssertTrue(AppDeletionWindow.deniesRemoval(fileData: data, now: now.addingTimeInterval(3600)))
    }

    func testNoFileOrUnreadableFileBlocks() {
        XCTAssertTrue(AppDeletionWindow.deniesRemoval(fileData: nil, now: now))
        XCTAssertTrue(AppDeletionWindow.deniesRemoval(fileData: Data("not json".utf8), now: now))
        XCTAssertTrue(AppDeletionWindow.deniesRemoval(fileData: Data("{}".utf8), now: now))
    }

    func testExactlyTwoMinutesAwayIsOpenAndAnyLongerIsNot() throws {
        // `opening` writes exactly `length` ahead, which must count; a hand-written or clock-moved file
        // ending further away never does.
        XCTAssertTrue(AppDeletionWindow(openUntil: now.addingTimeInterval(120)).isOpen(at: now))
        let data = try AppDeletionWindow(openUntil: now.addingTimeInterval(121)).encoded()
        XCTAssertTrue(AppDeletionWindow.deniesRemoval(fileData: data, now: now))
        XCTAssertFalse(AppDeletionWindow.deniesRemoval(fileData: data, now: now.addingTimeInterval(1)))
    }

    func testClosingPutsBackExactlyTheLiftedStoresOnce() {
        let window = AppDeletionWindow.opening(at: now, lifted: ["still.lockdown", "still.strict.guard"])
        XCTAssertEqual(window.storesToRestore(at: now.addingTimeInterval(60)), [])
        XCTAssertEqual(window.storesToRestore(at: now.addingTimeInterval(120)), ["still.lockdown", "still.strict.guard"])
        let closed = window.closed()
        XCTAssertFalse(closed.isOpen(at: now))
        XCTAssertEqual(closed.storesToRestore(at: now.addingTimeInterval(600)), [])
    }

    func testAnEarlyWakeJudgedWithSlackClosesButAWakeFromAnOlderWindowDoesNot() {
        let window = AppDeletionWindow.opening(at: now, lifted: all)
        // The end wake fires 30 s early: judged a minute later, it's due.
        let early = now.addingTimeInterval(90).addingTimeInterval(AppDeletionWindow.wakeSlack)
        XCTAssertEqual(window.storesToRestore(at: early), all)
        // A leftover wake just after a new window opened: still well inside it, so nothing closes.
        let leftover = now.addingTimeInterval(1).addingTimeInterval(AppDeletionWindow.wakeSlack)
        XCTAssertEqual(window.storesToRestore(at: leftover), [])
    }

    func testOpeningAgainKeepsTheStoresTheEarlierWindowLifted() {
        let first = AppDeletionWindow.opening(at: now, lifted: ["still.lockdown", "still.tighten"])
        // A minute in, the key again: those stores read as lifted now, so only the guard is denying.
        let second = AppDeletionWindow.opening(at: now.addingTimeInterval(60), denying: ["still.strict.guard"], previous: first)
        XCTAssertEqual(Set(second.lifted), ["still.lockdown", "still.tighten", "still.strict.guard"])
        XCTAssertEqual(Set(second.storesToRestore(at: now.addingTimeInterval(180))), ["still.lockdown", "still.tighten", "still.strict.guard"])
        // An earlier window already put back adds nothing, and nothing is listed twice.
        XCTAssertEqual(AppDeletionWindow.opening(at: now, denying: ["still.lockdown"], previous: first.closed()).lifted, ["still.lockdown"])
        XCTAssertEqual(AppDeletionWindow.opening(at: now, denying: ["still.lockdown"], previous: first).lifted, ["still.lockdown", "still.tighten"])
        XCTAssertEqual(AppDeletionWindow.opening(at: now, denying: ["still.lockdown"], previous: nil).lifted, ["still.lockdown"])
    }

    func testAStoreItsOwnerClearedIsNotPutBack() {
        let window = AppDeletionWindow.opening(at: now, lifted: all).forgetting("still.lockdown")
        XCTAssertEqual(window.storesToRestore(at: now.addingTimeInterval(120)), ["still.tighten", "still.strict", "still.strict.guard"])
        XCTAssertEqual(window.closed().forgetting("still.tighten").lifted, ["still.strict", "still.strict.guard"])
    }

    func testMonitorIntervalsEndExactlyWhenAsked() {
        let window = AppDeletionWindow.opening(at: now, lifted: all)
        let interval = AppDeletionWindow.monitorInterval(endingAt: window.openUntil, now: now)
        XCTAssertEqual(interval?.end, window.openUntil)
        XCTAssertEqual(interval?.duration, 15 * 60)
        // Less than the window left (a slow key tap): the end still holds, the start moves back.
        let late = now.addingTimeInterval(100)
        XCTAssertEqual(AppDeletionWindow.monitorInterval(endingAt: window.openUntil, now: late)?.end, window.openUntil)
        XCTAssertEqual(AppDeletionWindow.monitorInterval(endingAt: window.openUntil, now: now, minimum: 60)?.start, now)
        XCTAssertNil(AppDeletionWindow.monitorInterval(endingAt: window.openUntil, now: window.openUntil))
    }

    func testFileRoundTrips() throws {
        let window = AppDeletionWindow(openUntil: Date(timeIntervalSince1970: 1_800_000_120), lifted: ["still.lockdown"], restored: true)
        XCTAssertEqual(try AppDeletionWindow.decode(window.encoded()), window)
    }

    // MARK: The wait before loosening (build 6)

    func testTheKeyStartsATenMinuteWaitThenFifteenToFinish() {
        let key = Date(timeIntervalSince1970: 1_800_000_000)
        let wait = LoosenCooldown(action: .releaseLockdown, keyAt: key)
        XCTAssertEqual(wait.phase(at: key), .waiting(until: key.addingTimeInterval(600)))
        XCTAssertEqual(wait.phase(at: key.addingTimeInterval(599)), .waiting(until: key.addingTimeInterval(600)))
        XCTAssertEqual(wait.phase(at: key.addingTimeInterval(600)), .ready(until: key.addingTimeInterval(1500)))
        XCTAssertEqual(wait.phase(at: key.addingTimeInterval(1499)), .ready(until: key.addingTimeInterval(1500)))
        // Not finished in time: the key is needed again.
        XCTAssertEqual(wait.phase(at: key.addingTimeInterval(1500)), .expired)
        // A key time in the future (the clock moved back) isn't trusted.
        XCTAssertEqual(wait.phase(at: key.addingTimeInterval(-1)), .expired)
    }

    func testOneWaitPerActionAndTheFileRoundTrips() throws {
        let key = Date(timeIntervalSince1970: 1_800_000_000)
        var all = LoosenCooldowns()
        all.start(LoosenCooldown(action: .releaseLockdown, keyAt: key))
        all.start(LoosenCooldown(action: .endTightenEarly, keyAt: key, sessionStart: key.addingTimeInterval(-3600)))
        all.start(LoosenCooldown(action: .releaseLockdown, keyAt: key.addingTimeInterval(60)))
        XCTAssertEqual(all.entries.count, 2)
        XCTAssertEqual(all.entry(for: .releaseLockdown)?.keyAt, key.addingTimeInterval(60))
        XCTAssertEqual(all.entry(for: .endTightenEarly)?.sessionStart, key.addingTimeInterval(-3600))
        XCTAssertEqual(try LoosenCooldowns.decode(all.encoded()), all)
        all.remove(.releaseLockdown)
        XCTAssertNil(all.entry(for: .releaseLockdown))
    }

    func testAWaitBelongsToItsTightenToTheSecond() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000.734)
        let wait = LoosenCooldown(action: .endTightenEarly, keyAt: start.addingTimeInterval(60), sessionStart: start)
        // The file keeps whole seconds; the tighten in memory keeps the fraction. Still the same one.
        let saved = try LoosenCooldowns.decode(LoosenCooldowns(entries: [wait]).encoded()).entry(for: .endTightenEarly)
        XCTAssertTrue(saved?.isFor(sessionStart: start) ?? false)
        // Another tighten, or none, isn't.
        XCTAssertFalse(wait.isFor(sessionStart: start.addingTimeInterval(5)))
        XCTAssertFalse(wait.isFor(sessionStart: nil))
        XCTAssertTrue(LoosenCooldown(action: .releaseLockdown, keyAt: start).isFor(sessionStart: nil))
    }

    // MARK: Installing an app (build 4)

    func testInstallsAreBlockedOnlyWhileLockedWithTheOptionOn() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(AppInstallWindow.deniesInstall(locked: false, blockAppInstalls: true, windowData: nil, now: now))
        XCTAssertFalse(AppInstallWindow.deniesInstall(locked: true, blockAppInstalls: false, windowData: nil, now: now))
        XCTAssertTrue(AppInstallWindow.deniesInstall(locked: true, blockAppInstalls: true, windowData: nil, now: now))
        // An unreadable window file blocks.
        XCTAssertTrue(AppInstallWindow.deniesInstall(locked: true, blockAppInstalls: true, windowData: Data("{".utf8), now: now))
        // A key-opened window lifts it for two minutes, then it's back.
        let window = try AppInstallWindow.opening(at: now).encoded()
        XCTAssertFalse(AppInstallWindow.deniesInstall(locked: true, blockAppInstalls: true, windowData: window, now: now.addingTimeInterval(119)))
        XCTAssertTrue(AppInstallWindow.deniesInstall(locked: true, blockAppInstalls: true, windowData: window, now: now.addingTimeInterval(120)))
        // A window further than two minutes away (a clock moved back) doesn't count.
        let far = try AppInstallWindow(openUntil: now.addingTimeInterval(600)).encoded()
        XCTAssertTrue(AppInstallWindow.deniesInstall(locked: true, blockAppInstalls: true, windowData: far, now: now))
    }

    func testAnInstallWindowIsDueOnceUntilClosed() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = AppInstallWindow.opening(at: now)
        XCTAssertFalse(window.isDue(at: now))
        XCTAssertTrue(window.isDue(at: now.addingTimeInterval(120)))
        XCTAssertFalse(window.closed().isDue(at: now.addingTimeInterval(120)))
        XCTAssertFalse(window.closed().isOpen(at: now))
        XCTAssertEqual(try AppInstallWindow.decode(window.encoded()), window)
        // Exactly two minutes ahead is open; any further isn't. One put back early is shut.
        XCTAssertTrue(AppInstallWindow(openUntil: now.addingTimeInterval(120)).isOpen(at: now))
        XCTAssertFalse(AppInstallWindow(openUntil: now.addingTimeInterval(121)).isOpen(at: now))
        XCTAssertFalse(AppInstallWindow(openUntil: now.addingTimeInterval(60), restored: true).isOpen(at: now))
        // The clock moved back past the window: shut, and due, so the block goes back.
        XCTAssertTrue(AppInstallWindow(openUntil: now.addingTimeInterval(600)).isDue(at: now))
    }

    func testTheInstallBlockIsOffByDefaultAndOlderFilesStayOff() throws {
        XCTAssertFalse(LockdownState().blockAppInstalls)
        let old = try JSONDecoder().decode(LockdownState.self, from: Data(#"{"locked":true}"#.utf8))
        XCTAssertFalse(old.blockAppInstalls)
        var on = LockdownState(locked: true)
        on.blockAppInstalls = true
        let decoded = try JSONDecoder().decode(LockdownState.self, from: JSONEncoder().encode(on))
        XCTAssertTrue(decoded.blockAppInstalls)
        // Switching it on while locked is free; off needs a release.
        XCTAssertTrue(LockdownChange.allowsSwitch(from: false, to: true, locked: true))
        XCTAssertFalse(LockdownChange.allowsSwitch(from: true, to: false, locked: true))
    }
}
