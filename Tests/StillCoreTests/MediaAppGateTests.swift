import XCTest
@testable import StillCore

final class MediaAppGateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let desktop = MediaBackend.checkpoint.rawValue
    private let phone = MediaBackend.onDeviceModel.rawValue

    private func state(locked: Bool = true, gate: Bool = true, apps: Int = 2, selected: String? = MediaBackend.checkpoint.rawValue,
                       record: MediaReadinessRecord? = nil, rechecks: Int? = 144) -> LockdownState {
        LockdownState(locked: locked, mediaAppCount: apps, mediaGateEnabled: gate, mediaSelected: selected, mediaReadiness: record,
                      mediaRecheckEvents: rechecks)
    }

    func testInactiveUnlessLockedEnabledAndAppsChosen() {
        XCTAssertEqual(MediaAppGate.decide(state(locked: false), now: now), .inactive)
        XCTAssertEqual(MediaAppGate.decide(state(gate: false), now: now), .inactive)
        XCTAssertEqual(MediaAppGate.decide(state(apps: 0), now: now), .inactive)
    }

    func testFailsClosedWithoutAFreshPassForTheSelectedFilter() {
        XCTAssertEqual(MediaAppGate.decide(state(), now: now), .shield(.unverified))
        // Media filter off or no mode chosen: locked, even with an old pass on record.
        XCTAssertEqual(MediaAppGate.decide(state(selected: nil, record: .init(backend: desktop, ready: true, at: now)), now: now),
                       .shield(.unverified))
        XCTAssertEqual(MediaAppGate.decide(state(record: .init(backend: desktop, ready: false, at: now)), now: now),
                       .shield(.notReady))
        // A pass for the other mode doesn't open the apps.
        XCTAssertEqual(MediaAppGate.decide(state(record: .init(backend: phone, ready: true, at: now)), now: now),
                       .shield(.otherFilter))
    }

    func testFreshPassOpensUntilItExpires() {
        let at = now.addingTimeInterval(-60)
        let s = state(record: .init(backend: desktop, ready: true, at: at))
        XCTAssertEqual(MediaAppGate.decide(s, now: now), .open(until: at.addingTimeInterval(MediaAppGate.freshFor)))
        XCTAssertFalse(MediaAppGate.decide(s, now: now).shields)
        // Exactly at expiry it's stale, and stays stale.
        XCTAssertEqual(MediaAppGate.decide(s, now: at.addingTimeInterval(MediaAppGate.freshFor)), .shield(.stale))
        XCTAssertEqual(MediaAppGate.decide(s, now: at.addingTimeInterval(MediaAppGate.freshFor * 10)), .shield(.stale))
    }

    func testFutureStampedResultIsRejected() {
        let s = state(record: .init(backend: desktop, ready: true, at: now.addingTimeInterval(MediaAppGate.futureTolerance + 1)))
        XCTAssertEqual(MediaAppGate.decide(s, now: now), .shield(.clock))
        let within = state(record: .init(backend: desktop, ready: true, at: now.addingTimeInterval(MediaAppGate.futureTolerance)))
        XCTAssertFalse(MediaAppGate.decide(within, now: now).shields)
    }

    func testSelectedBackendFollowsTheMediaSettings() {
        var settings = MediaFilterSettings()
        settings.backends = [.checkpoint]
        settings.enabled = false
        XCTAssertNil(MediaAppGate.selectedBackend(settings))
        settings.enabled = true
        XCTAssertEqual(MediaAppGate.selectedBackend(settings), desktop)
        settings.backends = []
        XCTAssertNil(MediaAppGate.selectedBackend(settings))
        // Paused counts as not selected while the pause lasts.
        settings.backends = [.checkpoint]
        settings.pausedUntil = now.addingTimeInterval(600)
        XCTAssertNil(MediaAppGate.selectedBackend(settings, now: now))
        XCTAssertEqual(MediaAppGate.selectedBackend(settings, now: now.addingTimeInterval(601)), desktop)
    }

    func testWindowIsTwoMinutes() {
        XCTAssertEqual(MediaAppGate.freshFor, 120)
        XCTAssertEqual(MediaAppGate.freshForWords, "2 minutes")
        XCTAssertTrue(MediaAppGate.summary(.open(until: now)).contains("2 minutes"))
        // Stale one second after the window: shielded, never open.
        let at = now.addingTimeInterval(-121)
        XCTAssertEqual(MediaAppGate.decide(state(record: .init(backend: desktop, ready: true, at: at)), now: now), .shield(.stale))
        let fresh = now.addingTimeInterval(-119)
        XCTAssertEqual(MediaAppGate.decide(state(record: .init(backend: desktop, ready: true, at: fresh)), now: now),
                       .open(until: fresh.addingTimeInterval(120)))
    }

    func testRecheckThresholdsAreDenseThenSparseAndBounded() {
        let t = MediaAppGate.recheckThresholds
        XCTAssertEqual(Array(t.prefix(60)), Array(1...60))
        XCTAssertEqual(t[60], 65)
        XCTAssertEqual(t.last, MediaAppGate.recheckUpToMinutes)
        XCTAssertTrue(zip(t.dropFirst(60), t.dropFirst(61)).allSatisfy { $1 - $0 == 5 })
        XCTAssertEqual(t.count, 144)
        XCTAssertEqual(Set(t).count, t.count)
        // During dense coverage a stale check is caught within one step, which is shorter than the window.
        XCTAssertLessThan(Double(MediaAppGate.recheckEveryMinutes * 60), MediaAppGate.freshFor)
    }

    // MARK: in-use re-check registration (fallback and fail-closed)

    private struct Refused: Error {}

    func testFullListAcceptedFirst() {
        var tried: [Int] = []
        let r = MediaAppGate.registerRechecks { tried.append($0.count) }
        XCTAssertEqual(tried, [144])
        XCTAssertEqual(r.events, 144)
        XCTAssertFalse(r.usedFallback)
        XCTAssertEqual(r.note, "In-use re-check registered (144 accepted).")
    }

    func testFallsBackToTheFortyEightEventList() {
        var tried: [Int] = []
        let r = MediaAppGate.registerRechecks { plan in
            tried.append(plan.count)
            if plan.count > 48 { throw Refused() }
        }
        XCTAssertEqual(tried, [144, 48])
        XCTAssertEqual(r.events, 48)
        XCTAssertTrue(r.usedFallback)
        XCTAssertEqual(r.note, "In-use re-check registered (144 refused, 48 accepted).")
        let fallback = MediaAppGate.recheckFallbackThresholds
        XCTAssertEqual(fallback.count, 48)
        XCTAssertEqual(Array(fallback.prefix(15)), Array(1...15))
        XCTAssertTrue(zip(fallback.dropFirst(15), fallback.dropFirst(16)).allSatisfy { $1 - $0 == 5 })
        XCTAssertEqual(fallback[15], 20)
        // The open state with the fallback still opens on a fresh pass.
        let s = state(record: .init(backend: desktop, ready: true, at: now), rechecks: 48)
        XCTAssertFalse(MediaAppGate.decide(s, now: now).shields)
    }

    func testBothRefusedKeepsTheGateShutWithAVisibleReason() {
        let r = MediaAppGate.registerRechecks { _ in throw Refused() }
        XCTAssertEqual(r.events, 0)
        XCTAssertEqual(r.attempts.map(\.accepted), [false, false])
        XCTAssertEqual(r.note, "In-use re-check refused (144 refused, 48 refused).")
        // Even a fresh pass can't open without a re-check; nil (older files) counts as none.
        for rechecks in [0, nil] as [Int?] {
            let s = state(record: .init(backend: desktop, ready: true, at: now), rechecks: rechecks)
            XCTAssertEqual(MediaAppGate.decide(s, now: now), .shield(.noRecheck))
        }
        XCTAssertTrue(MediaAppGate.summary(.shield(.noRecheck)).hasPrefix("Locked."))
        XCTAssertTrue(MediaAppGate.summary(.shield(.noRecheck)).contains("in-use re-check"))
        // Not applicable when the gate itself is off.
        XCTAssertEqual(MediaAppGate.decide(state(gate: false, rechecks: 0), now: now), .inactive)
    }

    func testOneFailingRegistrationDoesNotStopTheOthers() {
        var ran: [String] = []
        let result = MonitorRegistration.each([
            ("lockdown", { ran.append("lockdown") }),
            ("media-usage", { ran.append("media-usage"); throw Refused() }),
            ("media-fresh", { ran.append("media-fresh") }),
        ])
        XCTAssertEqual(ran, ["lockdown", "media-usage", "media-fresh"])
        XCTAssertEqual(result, ["lockdown": true, "media-usage": false, "media-fresh": true])
        let first = MonitorRegistration.each([("lockdown", { throw Refused() }), ("media-usage", {})])
        XCTAssertEqual(first, ["lockdown": false, "media-usage": true])
    }

    func testWindowOpensOnlyWithAtLeastOneOfItsOwnRelocks() {
        XCTAssertTrue(MediaAppGate.mayOpenWindow(inUseRelock: true, expiryRelock: true))
        XCTAssertTrue(MediaAppGate.mayOpenWindow(inUseRelock: true, expiryRelock: false))
        XCTAssertTrue(MediaAppGate.mayOpenWindow(inUseRelock: false, expiryRelock: true))
        XCTAssertFalse(MediaAppGate.mayOpenWindow(inUseRelock: false, expiryRelock: false))
        // What the app then records keeps the monitor's decision shut too, even with a fresh pass.
        var s = state(record: .init(backend: desktop, ready: true, at: now))
        XCTAssertFalse(MediaAppGate.decide(s, now: now).shields)
        s.mediaRecheckEvents = 0
        XCTAssertEqual(MediaAppGate.decide(s, now: now), .shield(.noRecheck))
        XCTAssertTrue(MediaAppGate.summary(.shield(.noRecheck)).contains("Release the lock-down"))
    }

    func testWindowRecheckCoversTheWindow() {
        XCTAssertEqual(MediaAppGate.windowRecheckMinutes.first, 1)
        XCTAssertGreaterThan(Double(MediaAppGate.windowRecheckMinutes.last! * 60), MediaAppGate.freshFor)
    }

    func testRecheckCountRoundTripsAndOldFilesHaveNone() throws {
        let s = state(rechecks: 48)
        XCTAssertEqual(try JSONDecoder().decode(LockdownState.self, from: JSONEncoder().encode(s)).mediaRecheckEvents, 48)
        let old = try JSONDecoder().decode(LockdownState.self, from: Data(#"{"locked":true,"mediaAppCount":2}"#.utf8))
        XCTAssertNil(old.mediaRecheckEvents)
    }

    func testReadinessFalseNeverOpensWhateverTheWindow() {
        for age in [0.0, 1, 60, 119] {
            let s = state(record: .init(backend: desktop, ready: false, at: now.addingTimeInterval(-age)))
            XCTAssertEqual(MediaAppGate.decide(s, now: now), .shield(.notReady))
        }
    }

    func testGateStateRoundTripsAndOldFilesDefaultToGateOn() throws {
        let s = state(record: .init(backend: desktop, ready: true, at: now))
        XCTAssertEqual(try JSONDecoder().decode(LockdownState.self, from: JSONEncoder().encode(s)), s)
        let old = try JSONDecoder().decode(LockdownState.self, from: Data(#"{"locked":true,"appCount":1}"#.utf8))
        XCTAssertTrue(old.mediaGateEnabled)
        XCTAssertEqual(old.mediaAppCount, 0)
        XCTAssertNil(old.mediaReadiness)
    }

    func testEverySummaryForALockedStateSaysLocked() {
        for reason: MediaAppGate.Reason in [.unverified, .notReady, .stale, .otherFilter, .clock] {
            XCTAssertTrue(MediaAppGate.summary(.shield(reason)).hasPrefix("Locked."), "\(reason)")
        }
        XCTAssertTrue(MediaAppGate.summary(.open(until: now)).hasPrefix("Open."))
    }
}
