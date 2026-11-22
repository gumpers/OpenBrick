import XCTest
@testable import StillCore

/// Protection check › recently (IA-2 step 2b): shield events in plain words, DNS lines Debug only.
/// Also run on Linux by scripts/test-portable-core.sh, so it uses only the shim's assertions.
final class ShieldEventsRecentlyTests: XCTestCase {
    func testPlainWordsNewestFirst() {
        let old = ProtectionDropEvent(kind: .monitorStarted, at: Date(timeIntervalSince1970: 100), detail: "Lock-down applied and monitoring started.")
        let new = ProtectionDropEvent(kind: .intervalEnd, at: Date(timeIntervalSince1970: 200), detail: "Monitoring interval ended; shield re-asserted.")
        let lines = ShieldEventsRecently.lines([old, new], includeDNS: false)
        XCTAssertEqual(lines.map(\.words), ["the shield was put back", "protection was turned on"])
        XCTAssertEqual(lines.map(\.id), [new.id, old.id])
    }

    func testDNSLinesOnlyWhenAskedAndWordForWord() {
        let dns = ProtectionDropEvent(kind: .dnsProtectionDropped, detail: "DNS probe: first system resolver 192.0.2.1 is not the filter; Tailscale DNS may be off.")
        XCTAssertTrue(ShieldEventsRecently.lines([dns], includeDNS: false).isEmpty)
        XCTAssertEqual(ShieldEventsRecently.lines([dns], includeDNS: true).map(\.words), [dns.detail])
    }

    func testAWakeWithNoLockdownOnIsNotAShieldEvent() {
        for kind in [ProtectionDropEvent.Kind.intervalStart, .intervalEnd, .thresholdReached, .shieldReapplied] {
            let idle = ProtectionDropEvent(kind: kind, detail: "Monitoring interval started; shield re-asserted." + ProtectionDropEvent.notLockedNote)
            XCTAssertNil(ShieldEventsRecently.words(for: idle, includeDNS: true))
            let real = ProtectionDropEvent(kind: kind, detail: "Monitoring interval started; shield re-asserted.")
            XCTAssertEqual(ShieldEventsRecently.words(for: real, includeDNS: false), "the shield was put back")
        }
    }

    func testOnlyTheNewestFewAndSkippedEventsDontUseUpTheLimit() {
        let events = (0..<12).map { ProtectionDropEvent(kind: .shieldReapplied, at: Date(timeIntervalSince1970: Double($0)), detail: "x") }
        let lines = ShieldEventsRecently.lines(events, includeDNS: false)
        XCTAssertEqual(lines.count, ShieldEventsRecently.limit)
        XCTAssertEqual(lines.first?.at, Date(timeIntervalSince1970: 11))
        let dns = (20..<30).map { ProtectionDropEvent(kind: .dnsProtectionDropped, at: Date(timeIntervalSince1970: Double($0)), detail: "d") }
        let mixed = ShieldEventsRecently.lines(events + dns, includeDNS: false)
        XCTAssertEqual(mixed.count, ShieldEventsRecently.limit)
        XCTAssertEqual(mixed.first?.at, Date(timeIntervalSince1970: 11))
    }

    func testAReapplyWhileOnIsTheShieldPutBackNotATurnOn() {
        // Builds before IA-2 step 2b logged it as a start; newer ones as a re-apply.
        let old = ProtectionDropEvent(kind: .monitorStarted, detail: ProtectionDropEvent.reappliedDetail)
        let new = ProtectionDropEvent(kind: .shieldReapplied, detail: ProtectionDropEvent.reappliedDetail)
        XCTAssertEqual(ShieldEventsRecently.words(for: old, includeDNS: false), "the shield was put back")
        XCTAssertEqual(ShieldEventsRecently.words(for: new, includeDNS: false), "the shield was put back")
    }

    func testANegativeLimitShowsNothing() {
        let event = ProtectionDropEvent(kind: .shieldReapplied, detail: "x")
        XCTAssertTrue(ShieldEventsRecently.lines([event], includeDNS: false, limit: -1).isEmpty)
    }
}
