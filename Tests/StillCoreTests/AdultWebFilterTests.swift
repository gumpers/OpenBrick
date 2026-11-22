import XCTest
@testable import StillCore

final class AdultWebFilterTests: XCTestCase {
    func testNewLockdownBlocksAdultWebsitesByDefault() {
        let state = LockdownState(locked: true)
        XCTAssertTrue(state.limitAdultWebsites)
        XCTAssertEqual(AdultWebFilter.plan(for: state), .limitAdult(blocked: expanded(AdultWebFilter.defaultBlockedDomains)))
    }

    private func expanded(_ d: [String]) -> [String] { d.flatMap { [$0, "www." + $0] } }

    func testPlanListsWwwFormsWithinTheCap() {
        let many = (0..<40).map { "site\($0).example" }
        guard case .limitAdult(let blocked) = AdultWebFilter.plan(for: LockdownState(locked: true, blockedWebDomains: many)) else {
            return XCTFail("expected a filter")
        }
        XCTAssertEqual(blocked.count, AdultWebFilter.maxBlockedDomains)
        XCTAssertEqual(Array(blocked.prefix(2)), ["site0.example", "www.site0.example"])
    }

    // MARK: X and Instagram's websites follow the media gate

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func gated(limitAdult: Bool = true, ready: Bool = false, domains: [String] = AdultWebFilter.defaultBlockedDomains) -> LockdownState {
        let backend = MediaBackend.checkpoint.rawValue
        return LockdownState(locked: true, limitAdultWebsites: limitAdult, blockedWebDomains: domains, mediaAppCount: 2,
                             mediaGateEnabled: true, mediaSelected: backend,
                             mediaReadiness: ready ? MediaReadinessRecord(backend: backend, ready: true, at: now) : nil,
                             mediaRecheckEvents: 144)
    }

    func testMediaSitesAreBlockedWhileTheGateShieldsTheApps() {
        let state = gated()
        XCTAssertTrue(MediaAppGate.decide(state, now: now).shields)
        XCTAssertEqual(AdultWebFilter.plan(for: state, now: now),
                       .limitAdult(blocked: MediaWebDomains.hosts + expanded(AdultWebFilter.defaultBlockedDomains)))
    }

    func testMediaSitesOpenOnlyWhileTheGateIsOpen() {
        // A fresh pass opens the apps and their sites together, for the same two minutes.
        let state = gated(ready: true)
        XCTAssertFalse(MediaAppGate.decide(state, now: now).shields)
        XCTAssertEqual(AdultWebFilter.plan(for: state, now: now), .limitAdult(blocked: expanded(AdultWebFilter.defaultBlockedDomains)))
        // When the pass goes stale, both close again.
        let later = now.addingTimeInterval(MediaAppGate.freshFor + 1)
        XCTAssertEqual(AdultWebFilter.plan(for: state, now: later),
                       .limitAdult(blocked: MediaWebDomains.hosts + expanded(AdultWebFilter.defaultBlockedDomains)))
    }

    func testMediaSitesAreBlockedEvenWithTheAdultFilterSwitchedOff() {
        XCTAssertEqual(AdultWebFilter.plan(for: gated(limitAdult: false), now: now), .limitAdult(blocked: MediaWebDomains.hosts))
        // With the gate open and the switch off, nothing is set, as before.
        XCTAssertEqual(AdultWebFilter.plan(for: gated(limitAdult: false, ready: true), now: now), .off)
    }

    func testTheCapNeverDropsTheMediaSites() {
        let many = (0..<40).map { "site\($0).example" }
        guard case .limitAdult(let blocked) = AdultWebFilter.plan(for: gated(domains: many), now: now) else { return XCTFail("expected a filter") }
        XCTAssertEqual(blocked.count, AdultWebFilter.maxBlockedDomains)
        XCTAssertEqual(Array(blocked.prefix(MediaWebDomains.hosts.count)), MediaWebDomains.hosts)
        // A media site the person also listed appears once.
        guard case .limitAdult(let once) = AdultWebFilter.plan(for: gated(domains: ["x.com"]), now: now) else { return XCTFail("expected a filter") }
        XCTAssertEqual(once.filter { $0 == "x.com" }.count, 1)
    }

    func testMediaHostsAreValidAndFitUnderTheCap() {
        XCTAssertEqual(Set(MediaWebDomains.hosts).count, MediaWebDomains.hosts.count)
        XCTAssertTrue(MediaWebDomains.hosts.count + 2 * AdultWebFilter.defaultBlockedDomains.count <= AdultWebFilter.maxBlockedDomains)
        for host in MediaWebDomains.hosts { XCTAssertTrue(AdultWebFilter.normalize(host) != nil) }
        XCTAssertFalse(MediaWebDomains.hosts.contains("t.co"))
    }

    func testFilterOnlyAppliesWhileLocked() {
        XCTAssertEqual(AdultWebFilter.plan(for: LockdownState(locked: false)), .off)
        var unlocked = gated()
        unlocked.locked = false
        XCTAssertEqual(AdultWebFilter.plan(for: unlocked, now: now), .off)
        XCTAssertEqual(AdultWebFilter.plan(for: LockdownState(locked: true, limitAdultWebsites: false)), .off)
    }

    func testLockdownFileWrittenBeforeTheFilterStillLoadsWithTheFilterOn() throws {
        // Exactly what an earlier build wrote: no limitAdultWebsites or blockedWebDomains keys.
        let old = #"{"includesCategories":false,"appCount":2,"categoryCount":0,"partnerLabel":"Sam","locked":true}"#
        let state = try JSONDecoder().decode(LockdownState.self, from: Data(old.utf8))
        XCTAssertTrue(state.locked)
        XCTAssertEqual(state.appCount, 2)
        XCTAssertEqual(state.partnerLabel, "Sam")
        XCTAssertTrue(state.limitAdultWebsites)
        XCTAssertEqual(state.blockedWebDomains, AdultWebFilter.defaultBlockedDomains)
        XCTAssertEqual(AdultWebFilter.plan(for: state), .limitAdult(blocked: expanded(AdultWebFilter.defaultBlockedDomains)))
    }

    func testEmptyFileDecodesToDefaults() throws {
        let state = try JSONDecoder().decode(LockdownState.self, from: Data("{}".utf8))
        XCTAssertEqual(state, LockdownState())
    }

    func testChoiceRoundTrips() throws {
        let state = LockdownState(locked: true, limitAdultWebsites: false, blockedWebDomains: ["example.org"])
        let decoded = try JSONDecoder().decode(LockdownState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded, state)
        XCTAssertFalse(decoded.limitAdultWebsites)
    }

    func testNormalize() {
        XCTAssertEqual(AdultWebFilter.normalize("Example.COM"), "example.com")
        XCTAssertEqual(AdultWebFilter.normalize("  https://www.example.com/path?q=1#x "), "example.com")
        XCTAssertEqual(AdultWebFilter.normalize("http://user@sub.example.co.uk:8443/"), "sub.example.co.uk")
        XCTAssertEqual(AdultWebFilter.normalize("example.com."), "example.com")
        XCTAssertEqual(AdultWebFilter.normalize("xn--bcher-kva.example"), "xn--bcher-kva.example")
        for bad in ["", "localhost", "example", ".com", "exa mple.com", "-bad.com", "bad-.com",
                    "a..com", "1.2.3.4", "bücher.de", String(repeating: "a", count: 64) + ".com"] {
            XCTAssertNil(AdultWebFilter.normalize(bad), bad)
        }
    }

    func testListIsNormalizedDeduplicatedAndCapped() {
        let many = (0..<80).map { "site\($0).example" }
        let list = AdultWebFilter.normalizedList(["WWW.A.com", "a.com", "bad", "https://b.com/x"] + many)
        XCTAssertEqual(Array(list.prefix(2)), ["a.com", "b.com"])
        XCTAssertEqual(list.count, AdultWebFilter.maxBlockedDomains)
        XCTAssertEqual(Set(list).count, list.count)
    }

    func testDefaultListIsValid() {
        XCTAssertEqual(AdultWebFilter.normalizedList(AdultWebFilter.defaultBlockedDomains), AdultWebFilter.defaultBlockedDomains)
    }
}
