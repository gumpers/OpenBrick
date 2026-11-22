import XCTest
import StillCore
import NetworkExtension
@testable import StillPacketTunnel

final class MediaTunnelContractTests: XCTestCase {
    // MARK: Start decisions

    func testOnlyNamedSpikesStart() {
        XCTAssertEqual(MediaTunnelStartDecision.decide(options: nil), .refuse, "on-demand starts pass no options")
        XCTAssertEqual(MediaTunnelStartDecision.decide(options: [:]), .refuse)
        XCTAssertEqual(MediaTunnelStartDecision.decide(options: ["enable": true]), .refuse)
        XCTAssertEqual(MediaTunnelStartDecision.decide(options: [MediaTunnelContract.spikeOptionKey: "filter"]), .refuse)
        XCTAssertEqual(MediaTunnelStartDecision.decide(options: [MediaTunnelContract.spikeOptionKey: 1]), .refuse)
        XCTAssertEqual(MediaTunnelStartDecision.decide(options: [MediaTunnelContract.spikeOptionKey: "s1b"]),
                       .spike(.dnsPath, dns: .none, model: nil))
        XCTAssertEqual(MediaTunnelStartDecision.decide(options: [MediaTunnelContract.spikeOptionKey: "s1b",
                                                                 MediaTunnelContract.dnsCandidateOptionKey: "scopedDNSService"]),
                       .spike(.dnsPath, dns: .scopedDNSService, model: nil))
        XCTAssertEqual(MediaTunnelStartDecision.decide(options: [MediaTunnelContract.spikeOptionKey: "s1b",
                                                                 MediaTunnelContract.dnsCandidateOptionKey: "8.8.8.8"]),
                       .refuse, "an unknown candidate never falls back to something else")
        XCTAssertEqual(MediaTunnelStartDecision.decide(options: [MediaTunnelContract.spikeOptionKey: "s4",
                                                                 MediaTunnelContract.modelOptionKey: "Student-int8.mlmodelc"]),
                       .spike(.model, dns: .none, model: "Student-int8.mlmodelc"))
        for bad in ["../x.mlmodelc", "/tmp/a.mlmodelc", "a.mlpackage", "", "a b.mlmodelc"] {
            XCTAssertEqual(MediaTunnelStartDecision.decide(options: [MediaTunnelContract.spikeOptionKey: "s4",
                                                                     MediaTunnelContract.modelOptionKey: bad]), .refuse, bad)
        }
    }

    func testNoExtensionProcessMeansNoProvider() {
        // Why the provider itself isn't exercised here: outside an extension
        // `-[NEPacketTunnelProvider init]` returns nil, so a test calling it
        // would message nil and prove nothing. Its decisions live in
        // `MediaTunnelStartDecision` and `MediaTunnelSelfCheck`, tested above
        // and below; the provider only acts on them.
        let provider: NEPacketTunnelProvider? = StillPacketTunnelProvider()
        XCTAssertNil(provider as AnyObject? as? StillPacketTunnelProvider)
    }

    // MARK: Readiness

    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    private func perfect(nonce: String = "abc") -> MediaTunnelReadiness.Observation {
        let report = MediaTunnelSelfCheckReport(nonce: nonce, dataPathComplete: true, caKeyUsable: true, modelWarm: true,
                                                endToEndProbePassedAt: now.addingTimeInterval(-60), memoryNormal: true,
                                                checkedAt: now, spike: nil)
        return .init(installed: true, enabled: true, onDemandEnabled: true, status: .connected, sentNonce: nonce,
                     report: report, certificateTrusted: true)
    }

    func testNothingIsReadyWhileTheDataPathIsIncomplete() {
        XCTAssertFalse(MediaTunnelContract.dataPathComplete,
                       "flipping this needs M2 evidence from the maintainer's phone and a reviewed PR")
        // Even an extension that claims a complete data path can't make the app say ready.
        XCTAssertEqual(MediaTunnelReadiness.failures(perfect(), now: now), [.dataPathIncomplete])
        XCTAssertFalse(MediaTunnelReadiness.isReady(perfect(), now: now))
    }

    func testEveryConditionIsRequired() {
        typealias F = MediaTunnelReadiness.Failure
        let cases: [(F, (inout MediaTunnelReadiness.Observation) -> Void)] = [
            (.notInstalled, { $0.installed = false }),
            (.notEnabled, { $0.enabled = false }),
            (.onDemandOff, { $0.onDemandEnabled = false }),
            (.notConnected, { $0.status = .reasserting }),
            (.noSelfCheck, { $0.report = nil }),
            (.nonceMismatch, { $0.sentNonce = "other" }),
            (.spikeRunning, { $0.report?.spike = .dnsPath }),
            (.caKeyUnusable, { $0.report?.caKeyUsable = false }),
            (.modelCold, { $0.report?.modelWarm = false }),
            (.memoryPressure, { $0.report?.memoryNormal = false }),
            (.probeMissing, { $0.report?.endToEndProbePassedAt = nil }),
            (.probeStale, { $0.report?.endToEndProbePassedAt = self.now.addingTimeInterval(-3 * 60) }),
            (.probeInFuture, { $0.report?.endToEndProbePassedAt = self.now.addingTimeInterval(600) }),
            (.certificateNotTrusted, { $0.certificateTrusted = false }),
        ]
        XCTAssertEqual(Set(cases.map(\.0)).union([.dataPathIncomplete]), Set(F.allCases), "every failure has a case")
        for (failure, mutate) in cases {
            var o = perfect()
            mutate(&o)
            XCTAssertTrue(MediaTunnelReadiness.failures(o, now: now).contains(failure), "\(failure)")
            XCTAssertFalse(MediaTunnelReadiness.isReady(o, now: now))
        }
    }

    func testEmptyNonceNeverMatches() {
        var o = perfect(nonce: "")
        o.sentNonce = ""
        XCTAssertTrue(MediaTunnelReadiness.failures(o, now: now).contains(.nonceMismatch))
    }

    func testAnyNonConnectedStatusRevokesAtOnce() {
        for status in [MediaTunnelStatus.invalid, .disconnected, .connecting, .reasserting, .disconnecting] {
            XCTAssertTrue(MediaTunnelReadiness.statusRevokesReadiness(status), status.rawValue)
        }
        XCTAssertFalse(MediaTunnelReadiness.statusRevokesReadiness(.connected))
    }

    func testSelfCheckRoundTripsAndNoncesAreFresh() throws {
        let a = MediaTunnelSelfCheckRequest.fresh(), b = MediaTunnelSelfCheckRequest.fresh()
        XCTAssertNotEqual(a.nonce, b.nonce)
        XCTAssertEqual(a.nonce.count, 32)
        let decoded = try JSONDecoder().decode(MediaTunnelSelfCheckRequest.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(decoded, a)
    }

    func testSelfCheckIsHonestBeforeM2() {
        let report = MediaTunnelSelfCheck.report(nonce: "n1", storage: nil, spike: nil, available: 200 << 20)
        XCTAssertEqual(report.nonce, "n1")
        XCTAssertFalse(report.dataPathComplete)
        XCTAssertFalse(report.caKeyUsable, "no CA stored")
        XCTAssertFalse(report.modelWarm)
        XCTAssertNil(report.endToEndProbePassedAt)
        XCTAssertTrue(report.memoryNormal)
        XCTAssertNil(report.spike)
        XCTAssertFalse(MediaTunnelSelfCheck.report(nonce: "n", storage: nil, spike: .dnsPath, available: nil).memoryNormal,
                       "an unknown memory reading is not normal")
    }

    func testStopLogIsBounded() {
        var log: [MediaTunnelStopRecord] = []
        for i in 0..<60 {
            log = MediaTunnelStopRecord.appending(.init(reason: i, reasonName: "r", at: now, spike: nil, handlerSeconds: 0), to: log)
        }
        XCTAssertEqual(log.count, MediaTunnelStopRecord.maxEntries)
        XCTAssertEqual(log.last?.reason, 59)
    }

    // MARK: Measurement helpers

    func testLatencyPercentilesAreMeasuredValues() throws {
        let s = try XCTUnwrap(LatencySummary(milliseconds: (1...100).map(Double.init)))
        XCTAssertEqual(s.count, 100)
        XCTAssertEqual(s.p50, 50)
        XCTAssertEqual(s.p95, 95)
        XCTAssertEqual(s.p99, 99)
        XCTAssertEqual(s.max, 100)
        XCTAssertEqual(s.mean, 50.5)
        XCTAssertNil(LatencySummary(milliseconds: []))
        XCTAssertEqual(LatencySummary(milliseconds: [7])?.p95, 7)
    }

    func testProcessMemoryReadsAFootprint() {
        let reading = ProcessMemory.read()
        XCTAssertGreaterThan(reading.footprint ?? 0, 0)
        #if os(macOS)
        XCTAssertNil(reading.available, "os_proc_available_memory is iOS only")
        XCTAssertNil(reading.effectiveLimit)
        #endif
    }

    // MARK: S6 re-lock timing

    func testRelockProbeOutcomeNeedsTheMarker() {
        XCTAssertEqual(RelockTimingEvent.probeOutcome(status: 200, body: Data(#"{"marker":"openbrick-checkpoint"}"#.utf8)), "marker")
        XCTAssertEqual(RelockTimingEvent.probeOutcome(status: 200, body: Data("real CDN".utf8)), "no-marker")
        XCTAssertEqual(RelockTimingEvent.probeOutcome(status: 404, body: Data("openbrick-checkpoint".utf8)), "http-404")
    }

    func testRelockLatenessAndBoundedLog() throws {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let e = RelockTimingEvent(kind: "intervalEnd", name: "still.spike.relock", expectedAt: t,
                                  firedAt: t.addingTimeInterval(37), outcome: "marker", seconds: 0.4)
        XCTAssertEqual(e.lateBy, 37)
        XCTAssertNil(RelockTimingEvent(kind: "threshold", name: "x.1", expectedAt: nil, firedAt: t, outcome: nil, seconds: nil).lateBy)
        var log: [RelockTimingEvent] = []
        for _ in 0..<(RelockTimingEvent.maxEntries + 5) { log = RelockTimingEvent.appending(e, to: log) }
        XCTAssertEqual(log.count, RelockTimingEvent.maxEntries)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try dec.decode(RelockTimingEvent.self, from: enc.encode(e)), e)
    }

    func testRelockFilesAreSeparateFromOtherSpikes() {
        let names = [MediaTunnelContract.Files.relockTiming, MediaTunnelContract.Files.relockRequest,
                     MediaTunnelContract.Files.monitorVPNProbe, MediaTunnelContract.Files.monitorProbeRequest,
                     MediaTunnelContract.Files.stopLog]
        XCTAssertEqual(Set(names).count, names.count)
    }

    func testOnIPhoneProbeWindowMatchesTheMediaGate() {
        // On iPhone readiness and the media gate must age out together.
        XCTAssertEqual(MediaTunnelContract.probeFreshFor, MediaAppGate.freshFor)
    }
}
