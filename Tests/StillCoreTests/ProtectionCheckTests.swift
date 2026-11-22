import XCTest
@testable import StillCore

// Uses only XCTAssertEqual/Nil/True/False so scripts/test-portable-core.sh can run it on Linux.
final class ProtectionCheckTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let allApplied = ProtectionCheckInput.Applied(adultWebFilter: true, denyAppRemoval: true, automaticDateAndTime: true, mediaAppsShielded: true)

    private func lockedState(media: Bool = true) -> LockdownState {
        LockdownState(appCount: 1, locked: true, lockedAt: now, mediaAppCount: media ? 2 : 0)
    }

    private func desktop(enabled: Bool = true) -> MediaFilterSettings {
        var settings = MediaFilterSettings()
        settings.enabled = enabled
        settings.backends = [.checkpoint]
        return settings
    }

    /// Everything this build can close, closed.
    private func closedInput() -> ProtectionCheckInput {
        ProtectionCheckInput(screenTime: .init(approved: true, lockdown: lockedState(), applied: allApplied),
                             passcode: .kept, key: .paired, websiteList: .current, urlFilter: .turnedOn, now: now)
    }

    private func item(_ input: ProtectionCheckInput, _ id: ProtectionCheck.ItemID) -> ProtectionCheck.Item? {
        ProtectionCheck.evaluate(input).items.first { $0.id == id }
    }

    func testEverythingClosedCountsEveryGap() {
        let result = ProtectionCheck.evaluate(closedInput())
        XCTAssertEqual(result.items.count, 8)
        XCTAssertEqual(result.closedCount, 8)
        XCTAssertEqual(result.summary, "8 of 8 gaps closed")
        XCTAssertTrue(result.items.allSatisfy { $0.state == .closed && $0.fix == nil && $0.state.tone == .on })
        XCTAssertEqual(result.items.map(\.id), [.websiteFilter, .appDeletion, .passcode, .automaticTime, .mediaApps, .key, .websiteList, .urlFilter])
    }

    func testSummaryGrammarAndNoScore() {
        var input = ProtectionCheckInput(key: .paired, now: now)
        XCTAssertEqual(ProtectionCheck.evaluate(input).summary, "1 of 1 gap closed")
        input.key = .notPaired
        XCTAssertEqual(ProtectionCheck.evaluate(input).summary, "0 of 1 gap closed")
        var some = closedInput()
        some.key = .notPaired
        let summary = ProtectionCheck.evaluate(some).summary
        XCTAssertEqual(summary, "7 of 8 gaps closed")
        XCTAssertFalse(summary.contains("%") || summary.contains("!"))
    }

    func testOpenGapsComeFirstThenCantCheckThenClosedForNow() {
        var input = closedInput()
        input.urlFilter = .unreadable        // can't check
        input.websiteList = .ageing(daysLeft: 3) // closed for now
        input.key = .notPaired               // open
        input.passcode = .empty              // open
        let ids = ProtectionCheck.evaluate(input).items.map(\.id)
        XCTAssertEqual(ids, [.passcode, .key, .urlFilter, .websiteList, .websiteFilter, .appDeletion, .automaticTime, .mediaApps])
    }

    func testCantCheckFailsClosed() {
        XCTAssertFalse(ProtectionCheck.State.cantCheck.countsAsClosed)
        XCTAssertFalse(ProtectionCheck.State.open.countsAsClosed)
        XCTAssertTrue(ProtectionCheck.State.closedForNow.countsAsClosed)
        XCTAssertEqual(ProtectionCheck.State.cantCheck.tone, .attention)
        XCTAssertEqual(ProtectionCheck.State.open.tone, .off)
        XCTAssertEqual(ProtectionCheck.State.cantCheck.label, "can’t check")
        var input = closedInput()
        input.screenTime?.approved = nil
        let result = ProtectionCheck.evaluate(input)
        XCTAssertEqual(result.closedCount, 4)
        for id in [ProtectionCheck.ItemID.websiteFilter, .appDeletion, .automaticTime, .mediaApps] {
            XCTAssertEqual(item(input, id)?.state, .cantCheck)
            // The state says "can’t check"; the detail says why, without repeating it.
            XCTAssertFalse(item(input, id)?.detail.isEmpty ?? true)
            XCTAssertFalse(item(input, id)?.detail.lowercased().hasPrefix("can’t check") ?? true)
        }
    }

    func testLockdownSettingsNeedAccessTheLockAndTheStore() {
        for id in [ProtectionCheck.ItemID.websiteFilter, .appDeletion, .automaticTime] {
            var input = closedInput()
            input.screenTime?.approved = false
            XCTAssertEqual(item(input, id)?.state, .open)
            XCTAssertEqual(item(input, id)?.fix, .lockdown)

            input = closedInput()
            input.screenTime?.lockdown = nil
            XCTAssertEqual(item(input, id)?.state, .cantCheck)

            input = closedInput()
            input.screenTime?.lockdown?.locked = false
            XCTAssertEqual(item(input, id)?.state, .open)
            XCTAssertEqual(item(input, id)?.detail, "protection is off. this comes on with it.")

            input = closedInput()
            input.screenTime?.applied = nil
            XCTAssertEqual(item(input, id)?.state, .cantCheck)
        }
        // Saved but not in the store is open, per setting.
        var input = closedInput()
        input.screenTime?.applied = .init(adultWebFilter: false, denyAppRemoval: true, automaticDateAndTime: false)
        XCTAssertEqual(item(input, .websiteFilter)?.state, .open)
        XCTAssertEqual(item(input, .appDeletion)?.state, .closed)
        XCTAssertEqual(item(input, .automaticTime)?.state, .open)
        // Putting it back is tightening: re-apply in place, no key and no settings (#136).
        XCTAssertEqual(item(input, .websiteFilter)?.fix, .reapply)
        XCTAssertEqual(item(input, .automaticTime)?.fix, .reapply)
        XCTAssertTrue(item(input, .websiteFilter)?.detail.contains("free") ?? false)
    }

    func testAKeyOpenedWindowForDeletingAppsIsOpenAndSaysWhy() {
        var input = closedInput()
        input.screenTime?.applied = .init(adultWebFilter: true, denyAppRemoval: false, automaticDateAndTime: true, mediaAppsShielded: true,
                                          appDeletionWindowOpen: true)
        XCTAssertEqual(item(input, .appDeletion)?.state, .open)
        XCTAssertNil(item(input, .appDeletion)?.fix)
        XCTAssertTrue(item(input, .appDeletion)?.detail.contains("you used your key") ?? false)
        // Without the window, the same store reading is a gap, put back in place for free.
        input.screenTime?.applied?.appDeletionWindowOpen = false
        XCTAssertEqual(item(input, .appDeletion)?.fix, .reapply)
        // The window explains nothing when the lock-down is off.
        input.screenTime?.applied?.appDeletionWindowOpen = true
        input.screenTime?.lockdown?.locked = false
        XCTAssertEqual(item(input, .appDeletion)?.detail, "protection is off. this comes on with it.")
    }

    func testWebsiteFilterChosenOffIsOpen() {
        var input = closedInput()
        input.screenTime?.lockdown?.limitAdultWebsites = false
        let web = item(input, .websiteFilter)
        XCTAssertEqual(web?.state, .open)
        // Switching it on is tightening, so it's free in protection, not a release with the key.
        XCTAssertEqual(web?.fix, .lockdown)
        XCTAssertFalse(web?.detail.contains("key") ?? true)
        XCTAssertEqual(item(input, .appDeletion)?.state, .closed)
    }

    func testPasscodeStates() {
        var input = closedInput()
        XCTAssertEqual(item(input, .passcode)?.state, .closed)
        input.passcode = .empty
        XCTAssertEqual(item(input, .passcode)?.state, .open)
        XCTAssertEqual(item(input, .passcode)?.fix, .passcode)
        input.passcode = .shownNotConfirmed
        XCTAssertEqual(item(input, .passcode)?.state, .open)
        input.passcode = .unreadable
        XCTAssertEqual(item(input, .passcode)?.state, .cantCheck)
        input.passcode = nil
        XCTAssertNil(item(input, .passcode))
    }

    func testMediaAppsCoveredOrLocked() {
        var input = closedInput()
        XCTAssertEqual(item(input, .mediaApps)?.detail, "locked until your media filter passes a check.")
        // The gate only opens with in-use re-checks registered (MediaAppGate.decide).
        input.screenTime?.lockdown?.mediaRecheckEvents = 48
        input.screenTime?.lockdown?.mediaSelected = MediaBackend.onDeviceModel.rawValue
        input.screenTime?.lockdown?.mediaReadiness = MediaReadinessRecord(backend: MediaBackend.onDeviceModel.rawValue, ready: true, at: now)
        XCTAssertEqual(item(input, .mediaApps)?.state, .closed)
        XCTAssertTrue(item(input, .mediaApps)?.detail.hasPrefix("covered.") ?? false)

        input = closedInput()
        input.screenTime?.lockdown?.locked = false
        XCTAssertEqual(item(input, .mediaApps)?.state, .open)
        input = closedInput()
        input.screenTime?.lockdown?.mediaGateEnabled = false
        XCTAssertEqual(item(input, .mediaApps)?.detail, "the media app lock is off. turning it on is free.")
        input = closedInput()
        input.screenTime?.lockdown = lockedState(media: false)
        XCTAssertEqual(item(input, .mediaApps)?.state, .open)
        XCTAssertEqual(item(input, .mediaApps)?.fix, .lockdown)
        input.screenTime?.approved = false
        XCTAssertEqual(item(input, .mediaApps)?.state, .open)
    }

    func testLockedMediaAppsMustBeShieldedInTheStore() {
        var input = closedInput()
        input.screenTime?.applied?.mediaAppsShielded = false
        XCTAssertEqual(item(input, .mediaApps)?.state, .open)
        XCTAssertEqual(item(input, .mediaApps)?.fix, .reapply)
        input.screenTime?.applied?.mediaAppsShielded = nil
        XCTAssertEqual(item(input, .mediaApps)?.state, .cantCheck)
        input = closedInput()
        input.screenTime?.applied = nil
        XCTAssertEqual(item(input, .mediaApps)?.state, .cantCheck)
        // A stale check: the gate says shield, and the store hasn't caught up yet.
        input = closedInput()
        input.screenTime?.lockdown?.mediaRecheckEvents = 48
        input.screenTime?.lockdown?.mediaSelected = MediaBackend.onDeviceModel.rawValue
        input.screenTime?.lockdown?.mediaReadiness = MediaReadinessRecord(backend: MediaBackend.onDeviceModel.rawValue, ready: true,
                                                                          at: now.addingTimeInterval(-MediaAppGate.freshFor - 1))
        input.screenTime?.applied?.mediaAppsShielded = false
        XCTAssertEqual(item(input, .mediaApps)?.state, .open)
        // Covered: open on purpose after a passing check, so the store isn't asked.
        input.screenTime?.lockdown?.mediaReadiness = MediaReadinessRecord(backend: MediaBackend.onDeviceModel.rawValue, ready: true, at: now)
        XCTAssertEqual(item(input, .mediaApps)?.state, .closed)
    }

    func testKeyAndSpareKey() {
        var input = closedInput()
        XCTAssertNil(item(input, .spareKey))
        input.key = .unreadable
        XCTAssertEqual(item(input, .key)?.state, .cantCheck)
        input.key = .notPaired
        XCTAssertEqual(item(input, .key)?.fix, .key)
        input.spareKey = .notPaired
        XCTAssertEqual(item(input, .spareKey)?.state, .open)
        XCTAssertEqual(item(input, .spareKey)?.fix, .spareKey)
        XCTAssertEqual(ProtectionCheck.evaluate(input).items.count, 9)
        input.spareKey = .paired
        XCTAssertEqual(item(input, .spareKey)?.state, .closed)
    }

    func testWebsiteListStates() {
        var input = closedInput()
        input.websiteList = .ageing(daysLeft: 5)
        XCTAssertEqual(item(input, .websiteList)?.state, .closedForNow)
        XCTAssertEqual(item(input, .websiteList)?.state.tone, .attention)
        XCTAssertEqual(item(input, .websiteList)?.fix, .updateApp)
        XCTAssertNil(ProtectionCheck.Fix.updateApp.title)
        input.websiteList = .expired
        XCTAssertEqual(item(input, .websiteList)?.state, .open)
        input.websiteList = .unknown
        XCTAssertEqual(item(input, .websiteList)?.state, .cantCheck)
        input.websiteList = nil
        XCTAssertNil(item(input, .websiteList))
    }

    func testURLFilterStates() {
        var input = closedInput()
        input.urlFilter = .off
        XCTAssertEqual(item(input, .urlFilter)?.state, .open)
        XCTAssertEqual(item(input, .urlFilter)?.fix, .urlFilter)
        input.urlFilter = .unreadable
        XCTAssertEqual(item(input, .urlFilter)?.state, .cantCheck)
        input.urlFilter = nil
        XCTAssertNil(item(input, .urlFilter))
    }

    func testCheckpointOnlyWhenDesktopIsChosen() {
        var input = closedInput()
        XCTAssertNil(item(input, .checkpoint))
        var phone = MediaFilterSettings()
        phone.enabled = true
        phone.backends = [.onDeviceModel]
        input.mediaFilter = phone
        XCTAssertNil(item(input, .checkpoint))
        input.mediaFilter = desktop()
        XCTAssertEqual(item(input, .checkpoint)?.state, .open)
        XCTAssertEqual(item(input, .checkpoint)?.fix, .mediaSettings)
        XCTAssertEqual(ProtectionCheck.evaluate(input).summary, "8 of 9 gaps closed")
    }

    /// Desktop PC chosen and on, with this probe saved `ago` seconds before `now`.
    private func desktopInput(_ result: CheckpointReadiness?, ago: TimeInterval = 30) -> ProtectionCheckInput {
        var input = closedInput()
        input.mediaFilter = desktop()
        if let result {
            input.checkpointProbe = .saved(CheckpointProbeRecord(result, at: now.addingTimeInterval(-ago), appVersion: "0.1.0+1"))
        }
        return input
    }

    func testCheckpointFresh() {
        let input = desktopInput(.ready(version: "1.4"), ago: 60)
        XCTAssertEqual(item(input, .checkpoint)?.state, .closed)
        XCTAssertEqual(item(input, .checkpoint)?.fix, nil)
        XCTAssertEqual(item(input, .checkpoint)?.detail, "your PC’s checkpoint answered this phone in the last 2 minutes. that checks the route, not filtering inside the X app.")
        XCTAssertEqual(ProtectionCheck.evaluate(input).summary, "9 of 9 gaps closed")
    }

    func testCheckpointStale() {
        // The window is the media gate's own, so the two can't disagree about what's recent.
        let input = desktopInput(.ready(version: "1.4"), ago: MediaAppGate.freshFor)
        XCTAssertEqual(item(input, .checkpoint)?.state, .open)
        XCTAssertEqual(item(input, .checkpoint)?.fix, .mediaSettings)
        XCTAssertEqual(item(input, .checkpoint)?.detail, "the last check passed, but it’s more than 2 minutes old. check again in settings.")
        XCTAssertEqual(item(desktopInput(.ready(version: "1.4"), ago: MediaAppGate.freshFor - 1), .checkpoint)?.state, .closed)
        XCTAssertEqual(item(desktopInput(.ready(version: "1.4"), ago: 86_400), .checkpoint)?.state, .open)
    }

    func testCheckpointNotReady() {
        let failures: [CheckpointReadiness] = [.notRouted, .certificateNotTrusted, .connectionRefused, .unreachable,
                                               .checkpointMisconfigured, .platformNotFiltered, .classificationOff,
                                               .classifierUnavailable, .invalidResponse]
        for result in failures {
            let input = desktopInput(result, ago: 5)
            XCTAssertEqual(item(input, .checkpoint)?.state, .open)
            XCTAssertEqual(item(input, .checkpoint)?.detail, "last check: \(result.summary)")
            XCTAssertEqual(item(input, .checkpoint)?.fix, .mediaSettings)
        }
        XCTAssertEqual(item(desktopInput(.notRouted), .checkpoint)?.detail,
                       "last check: Not routed. X media goes straight to X, not through your PC. Check that Tailscale is on.")
    }

    func testCheckpointUnreadable() {
        var input = desktopInput(nil)
        input.checkpointProbe = .unreadable
        XCTAssertEqual(item(input, .checkpoint)?.state, .cantCheck)
        XCTAssertEqual(item(input, .checkpoint)?.detail, "the last check’s result can’t be read.")
        XCTAssertFalse(ProtectionCheck.State.cantCheck.countsAsClosed)
        // A file that won't decode, a case this build doesn't know, or a newer schema.
        XCTAssertEqual(StoredCheckpointProbe.read(Data("not json".utf8)), .unreadable)
        XCTAssertEqual(StoredCheckpointProbe.read(Data(#"{"schema":1,"readiness":"teleported","at":"2027-01-15T08:00:00Z"}"#.utf8)), .unreadable)
        XCTAssertEqual(StoredCheckpointProbe.read(Data(#"{"schema":2,"readiness":"ready","at":"2027-01-15T08:00:00Z"}"#.utf8)), .unreadable)
        XCTAssertEqual(StoredCheckpointProbe.read(nil, readable: false), .unreadable)
        XCTAssertEqual(StoredCheckpointProbe.read(nil), StoredCheckpointProbe.none)
        // A record from the future can't be trusted for its age.
        let future = desktopInput(.ready(version: "1.4"), ago: -(MediaAppGate.futureTolerance + 60))
        XCTAssertEqual(item(future, .checkpoint)?.state, .cantCheck)
        XCTAssertEqual(item(future, .checkpoint)?.detail, "the last check has a time in the future.")
    }

    func testCheckpointNotCheckedOrOff() {
        let unchecked = desktopInput(nil)
        XCTAssertEqual(item(unchecked, .checkpoint)?.state, .open)
        XCTAssertEqual(item(unchecked, .checkpoint)?.detail, "the checkpoint hasn’t been checked yet. check it in settings.")
        // A Mac or other build without Screen Time still reads the saved probe.
        var noScreenTime = desktopInput(.ready(version: "1.4"))
        noScreenTime.screenTime = nil
        XCTAssertEqual(item(noScreenTime, .checkpoint)?.state, .closed)
        var off = desktopInput(.ready(version: "1.4"))
        off.mediaFilter = desktop(enabled: false)
        XCTAssertEqual(item(off, .checkpoint)?.state, .open)
        var paused = desktopInput(.ready(version: "1.4"))
        paused.mediaFilter.pausedUntil = now.addingTimeInterval(600)
        XCTAssertEqual(item(paused, .checkpoint)?.state, .open)
    }

    func testCheckpointRecordRoundTripKeepsNoURLOrNonce() throws {
        let record = CheckpointProbeRecord(.ready(version: "1.4 https://x.example/?n=abc"), at: now, appVersion: "0.1.0+7")
        let data = try record.encoded()
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(StoredCheckpointProbe.read(data), .saved(record))
        // A version can't carry a URL or a query in: only letters, digits and .-+_ are kept.
        XCTAssertEqual(record.result, .ready(version: "1.4httpsx.examplenabc"))
        XCTAssertFalse(json.contains("://") || json.contains("?n=") || json.contains("twimg") || json.contains("nonce"))
        let long = CheckpointProbeRecord(.ready(version: String(repeating: "9", count: 500)), at: now, appVersion: nil)
        XCTAssertEqual(long.checkpointVersion?.count, CheckpointProbeRecord.maxVersionLength)
        let failed = CheckpointProbeRecord(.unreachable, at: now, appVersion: nil)
        XCTAssertNil(failed.checkpointVersion)
        XCTAssertEqual(failed.result, .unreachable)
        // Every case survives storage under its own stable name.
        let all: [CheckpointReadiness] = [.ready(version: "2"), .notRouted, .certificateNotTrusted, .connectionRefused, .unreachable,
                                          .checkpointMisconfigured, .platformNotFiltered, .classificationOff,
                                          .classifierUnavailable, .invalidResponse]
        XCTAssertEqual(all.map { CheckpointReadiness(code: $0.code, version: "2") }, all.map { Optional($0) })
    }

    func testMacBuildShowsOnlyWhatItHas() {
        let input = ProtectionCheckInput(key: .paired, now: now)
        XCTAssertEqual(ProtectionCheck.evaluate(input).items.map(\.id), [.key])
    }

    func testWhileLockedOnlyAddingIsFree() {
        // Switches: on is free, off needs the key; unlocked, anything goes.
        XCTAssertTrue(LockdownChange.allowsSwitch(from: false, to: true, locked: true))
        XCTAssertTrue(LockdownChange.allowsSwitch(from: true, to: true, locked: true))
        XCTAssertFalse(LockdownChange.allowsSwitch(from: true, to: false, locked: true))
        XCTAssertTrue(LockdownChange.allowsSwitch(from: true, to: false, locked: false))
        // Choices: only growing is free.
        XCTAssertTrue(LockdownChange.allowsChoice(from: ["x"], to: ["x", "reddit"], locked: true))
        XCTAssertTrue(LockdownChange.allowsChoice(from: ["x"], to: ["x"], locked: true))
        XCTAssertFalse(LockdownChange.allowsChoice(from: ["x", "reddit"], to: ["x"], locked: true))
        XCTAssertFalse(LockdownChange.allowsChoice(from: ["x"], to: ["reddit"], locked: true))
        XCTAssertTrue(LockdownChange.allowsChoice(from: ["x"], to: [], locked: false))
        // Past Apple's 50, some apps could go unshielded, so it isn't tightening.
        XCTAssertTrue(LockdownChange.fitsShield(shieldedApps: 50))
        XCTAssertFalse(LockdownChange.fitsShield(shieldedApps: 51))
    }

    func testTheMediaLockOffOrEmptyIsFreeToTurnOn() {
        var input = closedInput()
        input.screenTime?.lockdown?.mediaGateEnabled = false
        XCTAssertEqual(item(input, .mediaApps)?.fix, .lockdown)
        XCTAssertTrue(item(input, .mediaApps)?.detail.contains("free") ?? false)
        input.screenTime?.lockdown = lockedState(media: false)
        XCTAssertEqual(item(input, .mediaApps)?.fix, .lockdown)
        XCTAssertTrue(item(input, .mediaApps)?.detail.contains("free") ?? false)
    }

    func testEveryFixOpensAScreenOrGivesSteps() {
        for fix in [ProtectionCheck.Fix.lockdown, .passcode, .key, .spareKey, .mediaSettings, .urlFilter, .reapply] {
            XCTAssertFalse(fix.title?.isEmpty ?? true)
        }
        var input = closedInput()
        input.screenTime?.approved = false
        input.passcode = .empty
        input.key = .notPaired
        input.websiteList = .expired
        input.urlFilter = .off
        input.mediaFilter = desktop()
        let result = ProtectionCheck.evaluate(input)
        XCTAssertEqual(result.closedCount, 0)
        XCTAssertTrue(result.items.allSatisfy { $0.fix != nil && !$0.detail.isEmpty && !$0.detail.contains("!") })
    }
}
