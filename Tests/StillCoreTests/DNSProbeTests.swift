import XCTest
@testable import StillCore

/// Pure tests for the DNS protection probe models. The libresolv read and the timed lookups live
/// in the app layer and are injected there; nothing here touches the network.
final class DNSProbeTests: XCTestCase {
    private func sample(filter: Bool, resolvers: [String]? = nil, tailnet: Bool, tailnetMs: Double? = 20,
                        publicOK: Bool = true, at: TimeInterval = 1_730_000_000) -> DNSProbeSample {
        DNSProbeSample(at: Date(timeIntervalSince1970: at), resolverIsFilter: filter,
                       resolvers: resolvers ?? (filter ? [FilterDNS.tailscaleResolver] : ["192.168.1.1"]),
                       tailnetMs: tailnet ? tailnetMs : nil, publicMs: publicOK ? 35 : nil,
                       tailnetOK: tailnet, publicOK: publicOK)
    }

    // MARK: Sample and log round-trip

    func testSampleRoundTripThroughLog() throws {
        let first = sample(filter: true, resolvers: ["100.100.100.100", "fd7a::1"], tailnet: true, tailnetMs: 23.5)
        let second = sample(filter: false, tailnet: false, publicOK: false, at: 1_730_000_300)
        let log = DNSProbeLog().appending(first).appending(second)
        let data = try DNSProbeLog.encode(log)
        let decoded = try DNSProbeLog.decode(data)
        XCTAssertEqual(decoded, log)
        XCTAssertEqual(decoded.latest, second)
        XCTAssertEqual(decoded.samples.first?.resolvers, ["100.100.100.100", "fd7a::1"])
        XCTAssertEqual(decoded.samples.first?.tailnetMs, 23.5)
        XCTAssertNil(decoded.samples.last?.publicMs)
        // Dates are ISO-8601 so the file stays readable and stable across platforms.
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("2024-10-27T"))
    }

    func testEmptyLogHasNoLatestAndUnknownVerdict() {
        let log = DNSProbeLog()
        XCTAssertNil(log.latest)
        XCTAssertEqual(log.verdict, .unknown)
        XCTAssertEqual(log.consecutiveTailnetFailures, 0)
        XCTAssertNil(log.medianTailnetMs(last: 12))
    }

    // MARK: Ring bound

    func testLogIsBoundedToMaxSamplesOldestFirst() {
        var log = DNSProbeLog()
        for index in 0..<(DNSProbeLog.maxSamples + 10) {
            log = log.appending(sample(filter: true, tailnet: true, at: TimeInterval(index)))
        }
        XCTAssertEqual(log.samples.count, DNSProbeLog.maxSamples)
        XCTAssertEqual(log.samples.first?.at, Date(timeIntervalSince1970: 10))
        XCTAssertEqual(log.latest?.at, Date(timeIntervalSince1970: TimeInterval(DNSProbeLog.maxSamples + 9)))
    }

    // MARK: Verdict matrix

    func testVerdictFilterResolverAndTailnetOKRemainsUnverified() {
        XCTAssertEqual(DNSProtectionVerdict.verdict(for: sample(filter: true, tailnet: true)), .unknown)
    }

    func testVerdictFilterResolverButTailnetFailedIsUnreachable() {
        XCTAssertEqual(DNSProtectionVerdict.verdict(for: sample(filter: true, tailnet: false)), .tailnetUnreachable)
    }

    func testVerdictNonFilterResolverIsNotFilterRegardlessOfTailnet() {
        // A tailnet name can resolve through public DNS, so a working lookup never upgrades the verdict.
        XCTAssertEqual(DNSProtectionVerdict.verdict(for: sample(filter: false, tailnet: true)), .resolverNotFilter)
        XCTAssertEqual(DNSProtectionVerdict.verdict(for: sample(filter: false, tailnet: false)), .resolverNotFilter)
    }

    func testVerdictIsUnknownWhenResolversUnreadableOrNoSample() {
        XCTAssertEqual(DNSProtectionVerdict.verdict(for: nil), .unknown)
        XCTAssertEqual(DNSProtectionVerdict.verdict(for: sample(filter: false, resolvers: [], tailnet: true)), .unknown)
        XCTAssertEqual(DNSProtectionVerdict.verdict(for: sample(filter: false, resolvers: [], tailnet: false)), .unknown)
    }

    func testVerdictHeadlinesAreCalmAndDistinct() {
        let headlines = [DNSProtectionVerdict.active, .resolverNotFilter, .tailnetUnreachable, .unknown].map(\.headline)
        XCTAssertEqual(Set(headlines).count, 4)
        XCTAssertEqual(DNSProtectionVerdict.active.headline, "Filter DNS active")
    }

    // MARK: Consecutive failures and median

    func testConsecutiveTailnetFailuresCountBackFromNewest() {
        var log = DNSProbeLog()
        for (index, ok) in [true, false, false, true, false, false, false].enumerated() {
            log = log.appending(sample(filter: true, tailnet: ok, at: TimeInterval(index)))
        }
        XCTAssertEqual(log.consecutiveTailnetFailures, 3)
        XCTAssertGreaterThanOrEqual(log.consecutiveTailnetFailures, DNSProbeLog.dropThreshold)
        log = log.appending(sample(filter: true, tailnet: true, at: 7))
        XCTAssertEqual(log.consecutiveTailnetFailures, 0)
    }

    func testMedianTailnetMsIgnoresFailuresAndHonoursWindow() {
        var log = DNSProbeLog()
        for (index, ms) in [100.0, 10.0, 30.0, 20.0, 40.0].enumerated() {
            log = log.appending(sample(filter: true, tailnet: true, tailnetMs: ms, at: TimeInterval(index)))
        }
        log = log.appending(sample(filter: true, tailnet: false, at: 5)) // failed lookup: no timing
        XCTAssertEqual(log.medianTailnetMs(last: 3), 30) // samples 20, 40 and the failure -> median of [20, 40]
        XCTAssertEqual(log.medianTailnetMs(last: 6), 30) // [10, 20, 30, 40, 100] -> 30
        XCTAssertEqual(log.medianTailnetMs(last: 1), nil) // only the failed sample
        XCTAssertNil(log.medianTailnetMs(last: 0))
    }

    // MARK: Resolver classification

    func testResolverIsNotTrustedWithoutOperatorConfiguration() {
        XCTAssertFalse(FilterDNS.isFilter(resolvers: ["100.100.100.100"]))
        XCTAssertFalse(FilterDNS.isFilter(resolvers: ["100.64.0.53", "1.1.1.1"]))
        XCTAssertFalse(FilterDNS.isFilter(resolvers: [" 100.100.100.100 "]))
    }

    func testFirstResolverRuleRejectsFilterListedSecondOrAbsent() {
        XCTAssertFalse(FilterDNS.isFilter(resolvers: ["192.168.1.1", "100.100.100.100"]))
        XCTAssertFalse(FilterDNS.isFilter(resolvers: ["1.1.1.1"]))
        XCTAssertFalse(FilterDNS.isFilter(resolvers: ["100.100.100.1"]))
    }

    func testEmptyResolverListIsNotFilter() {
        XCTAssertFalse(FilterDNS.isFilter(resolvers: []))
    }

    func testFilterConstantsMatchThePlannedPath() {
        XCTAssertEqual(FilterDNS.tailscaleResolver, "100.100.100.100")
        XCTAssertEqual(FilterDNS.pcResolver, "configured filter resolver")
        XCTAssertEqual(FilterDNS.tailnetCanary, "tailnet-canary.invalid")
        XCTAssertEqual(FilterDNS.publicCanary, "www.apple.com")
        XCTAssertEqual(DNSProbeLog.fileName, "dns-probe.json")
    }

    // MARK: Ledger compatibility

    func testDNSDropKindRoundTripsAlongsideExistingKinds() throws {
        let events = [
            ProtectionDropEvent(kind: .shieldReapplied, at: Date(timeIntervalSince1970: 1), detail: "shield"),
            ProtectionDropEvent(kind: .dnsProtectionDropped, at: Date(timeIntervalSince1970: 2), detail: "dns"),
        ]
        let data = try ProtectionDropLog.encode(events)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"dnsProtectionDropped\""))
        XCTAssertEqual(try ProtectionDropLog.decode(data), events)
        XCTAssertEqual(ProtectionDropEvent.Kind.shieldReapplied.rawValue, "shieldReapplied")
    }
}
