import XCTest
@testable import StillCore

final class CheckpointProbeTests: XCTestCase {
    private let nonce = "AbCdEfGhIjKlMnOpQrStUvWxYz012345"

    private func answer(_ fields: [String: Any?]) -> Data {
        var base: [String: Any] = [
            "marker": "openbrick-checkpoint", "schema": 1, "nonce": nonce, "version": "1.2.0",
            "classify": true, "filtered": true, "classifier_ok": true, "config_ok": true,
        ]
        for (k, v) in fields { base[k] = v ?? NSNull() }
        return try! JSONSerialization.data(withJSONObject: base)
    }

    private func classify(_ fields: [String: Any?] = [:], status: Int = 200) -> CheckpointReadiness {
        CheckpointProbe.classify(.response(status: status, body: answer(fields)), nonce: nonce)
    }

    func testReadyOnlyWhenEverythingHolds() {
        XCTAssertEqual(classify(), .ready(version: "1.2.0"))
        XCTAssertTrue(classify().isReady)
    }

    func testCheckpointFactsMapToSpecificReasons() {
        XCTAssertEqual(classify(["config_ok": false]), .checkpointMisconfigured)
        XCTAssertEqual(classify(["filtered": false]), .platformNotFiltered)
        XCTAssertEqual(classify(["classify": false, "classifier_ok": nil]), .classificationOff)
        XCTAssertEqual(classify(["classifier_ok": false]), .classifierUnavailable)
        XCTAssertEqual(classify(["classifier_ok": nil]), .classifierUnavailable)
    }

    func testMisconfigurationOutranksOtherFacts() {
        XCTAssertEqual(classify(["config_ok": false, "filtered": false, "classify": false]), .checkpointMisconfigured)
        XCTAssertEqual(classify(["filtered": false, "classifier_ok": false]), .platformNotFiltered)
    }

    func testReplayedOrForeignAnswersAreNotReady() {
        XCTAssertEqual(classify(["nonce": "someone-elses-nonce-0000000000"]), .invalidResponse)
        XCTAssertEqual(classify(["nonce": nil]), .invalidResponse)
        XCTAssertEqual(classify(["schema": 2]), .invalidResponse)
        XCTAssertEqual(classify(["classify": nil]), .invalidResponse)
        XCTAssertEqual(classify(status: 400), .invalidResponse)
    }

    func testAnythingWithoutTheMarkerIsTheRealCDN() {
        let cases: [CheckpointProbeOutcome] = [
            .response(status: 404, body: Data("Not Found".utf8)),
            .response(status: 200, body: Data()),
            .response(status: 200, body: Data("{\"marker\":\"something-else\",\"schema\":1}".utf8)),
            .response(status: 403, body: Data("forbidden\n".utf8)),
            .response(status: 200, body: Data(repeating: 0x20, count: CheckpointProbe.maxBodyBytes + 1)),
        ]
        for c in cases {
            XCTAssertEqual(CheckpointProbe.classify(c, nonce: nonce), .notRouted, "\(c)")
        }
    }

    func testOversizedBodyIsNotTrustedEvenWithMarker() {
        var body = answer([:])
        body.append(Data(repeating: 0x20, count: CheckpointProbe.maxBodyBytes))
        XCTAssertEqual(CheckpointProbe.classify(.response(status: 200, body: body), nonce: nonce), .notRouted)
    }

    func testTransportFailures() {
        for code: URLError.Code in [.serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                                    .serverCertificateHasBadDate, .serverCertificateNotYetValid] {
            XCTAssertEqual(CheckpointProbe.classify(.failure(code), nonce: nonce), .certificateNotTrusted)
        }
        for code: URLError.Code in [.secureConnectionFailed, .networkConnectionLost, .badServerResponse] {
            XCTAssertEqual(CheckpointProbe.classify(.failure(code), nonce: nonce), .connectionRefused)
        }
        for code: URLError.Code in [.timedOut, .cannotConnectToHost, .cannotFindHost,
                                    .notConnectedToInternet, .dnsLookupFailed, .unknown] {
            XCTAssertEqual(CheckpointProbe.classify(.failure(code), nonce: nonce), .unreachable)
        }
    }

    func testNonceIsFreshAndWellFormed() {
        let a = CheckpointProbe.makeNonce(), b = CheckpointProbe.makeNonce()
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a.count, 32)
        // Must satisfy the checkpoint's [A-Za-z0-9_-]{16,64} check in probe.py.
        XCTAssertNil(a.range(of: "[^A-Za-z0-9_-]", options: .regularExpression))
    }

    func testURLTargetsTheInterceptedHost() {
        let url = CheckpointProbe.url(nonce: nonce)
        XCTAssertEqual(url.absoluteString, "https://pbs.twimg.com/.openbrick/probe?n=\(nonce)")
    }

    func testRunSendsAFreshUncachedRequestAndClassifiesWithItsNonce() async {
        let seen = Box()
        let result = await CheckpointProbe.run { request in
            let n = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                .queryItems!.first { $0.name == "n" }!.value!
            seen.set(request)
            let body = try! JSONSerialization.data(withJSONObject: [
                "marker": "openbrick-checkpoint", "schema": 1, "nonce": n, "version": "v",
                "classify": true, "filtered": true, "classifier_ok": true, "config_ok": true,
            ])
            return .response(status: 200, body: body)
        }
        XCTAssertEqual(result, .ready(version: "v"))
        let req = seen.get()
        XCTAssertEqual(req?.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
        XCTAssertEqual(req?.timeoutInterval, CheckpointProbe.timeout)
        XCTAssertEqual(req?.url?.host, "pbs.twimg.com")
    }

    // MARK: proof signals (diagnostics only)

    private let deviceRef = "d1a48cf9005ab6ad"

    private func signalsBody(canary: [String: Any]? = nil, extra: [String: Any] = [:]) -> [String: Any] {
        var sig: [String: Any] = [
            "v": 1, "now": 1_794_835_236, "device_ref": deviceRef,
            "coverage": ["x": ["state": "ok", "ok": 12, "refused": 1, "window_sec": 900]],
            "traffic": ["x": ["ok": ["x-native": 1_794_835_203, "media-player": 1_794_835_190],
                              "n": ["x-native": 40, "media-player": 629], "refused": 1_794_835_000, "refused_n": 1]],
        ]
        if let canary { sig["canary"] = canary }
        for (k, v) in extra { sig[k] = v }
        return sig
    }

    /// Binding vectors computed by canary.binding in Server/MediaCheckpoint/checkpoint/canary.py.
    private func canaryWire(status: String = "pass", threshold: Double = 0.6, binding: String = "855a931a24cb320f",
                            fresh: Bool = true) -> [String: Any] {
        [
            "v": 1, "status": status, "at": 1_794_835_200, "age_sec": 36, "fresh": fresh, "binding": binding,
            "threshold": threshold, "chain": ["vit"], "video_confirmations": 2,
            "explicit": ["fixture": "2b20dbabf31b084f", "backend": "vit", "score": 0.99, "image_blocked": true,
                         "video_blocked_after": 2, "thumbnail_preblocks": true],
            "clean": ["fixture": "8ac60779b3b2450a", "backend": "vit", "score": 0.05, "image_blocked": false,
                      "video_blocked_after": NSNull(), "thumbnail_preblocks": false],
        ]
    }

    private func signals(_ sig: [String: Any]?, status: Int = 200, nonce: String? = nil) -> CheckpointSignals? {
        CheckpointProbe.signals(.response(status: status, body: answer(["signals": sig])), nonce: nonce ?? self.nonce)
    }

    func testSignalsAreParsed() throws {
        let s = try XCTUnwrap(signals(signalsBody(canary: canaryWire())))
        XCTAssertEqual(s.checkpointNow, Date(timeIntervalSince1970: 1_794_835_236))
        XCTAssertEqual(s.deviceRef, deviceRef)
        XCTAssertEqual(s.coverage["x"], .init(state: "ok", ok: 12, refused: 1, windowSeconds: 900))
        XCTAssertEqual(s.traffic["x"]?.counts["media-player"], 629)
        XCTAssertEqual(s.traffic["x"]?.lastRefused, Date(timeIntervalSince1970: 1_794_835_000))
        XCTAssertEqual(s.secondsSinceServed("x-native", on: "x"), 33)
        XCTAssertNil(s.secondsSinceServed("browser", on: "x"))
        let c = try XCTUnwrap(s.canary)
        XCTAssertTrue(c.bindingVerified)
        XCTAssertTrue(c.passedFresh)
        XCTAssertEqual(c.explicit?.videoBlockedAfter, 2)
        XCTAssertNil(c.clean?.videoBlockedAfter)
        XCTAssertEqual(c.clean?.imageBlocked, false)
    }

    func testBindingMatchesTheCheckpointForOtherThresholds() {
        XCTAssertEqual(CheckpointProbe.canaryBinding(nonce: nonce, deviceRef: deviceRef, at: 1_794_835_200,
                                                     status: "pass", threshold: 0.35), "7d37028f8f39580c")
        XCTAssertEqual(CheckpointProbe.canaryBinding(nonce: nonce, deviceRef: deviceRef, at: 1_794_835_200,
                                                     status: "pass", threshold: 1.0), "ebd9ec090143b464")
    }

    func testCanaryThatIsNotBoundStaleOrNotPassingIsNotAPass() throws {
        let spliced = try XCTUnwrap(signals(signalsBody(canary: canaryWire(binding: "0000000000000000")))?.canary)
        XCTAssertFalse(spliced.bindingVerified)
        XCTAssertFalse(spliced.passedFresh)
        // A pass bound to another device's ref doesn't verify here.
        let otherDevice = try XCTUnwrap(signals(signalsBody(canary: canaryWire(), extra: ["device_ref": "ffffffffffffffff"]))?.canary)
        XCTAssertFalse(otherDevice.bindingVerified)
        XCTAssertFalse(try XCTUnwrap(signals(signalsBody(canary: canaryWire(fresh: false)))?.canary).passedFresh)
        let unavailable = canaryWire(status: "unavailable", binding: CheckpointProbe.canaryBinding(
            nonce: nonce, deviceRef: deviceRef, at: 1_794_835_200, status: "unavailable", threshold: 0.6))
        var u = unavailable
        u["reason"] = "fixture_mismatch"
        u["explicit"] = ["fixture": NSNull(), "verdict": "fixture_mismatch"]
        let c = try XCTUnwrap(signals(signalsBody(canary: u))?.canary)
        XCTAssertTrue(c.bindingVerified)
        XCTAssertFalse(c.passedFresh)
        XCTAssertEqual(c.reason, "fixture_mismatch")
        XCTAssertEqual(c.explicit?.verdict, "fixture_mismatch")
        XCTAssertEqual(try XCTUnwrap(signals(signalsBody(canary: ["v": 1, "status": "pending"]))?.canary).status, "pending")
    }

    func testSignalsNeverChangeReadiness() {
        let withSignals = answer(["signals": signalsBody(canary: canaryWire(status: "fail", binding: "x"))])
        XCTAssertEqual(CheckpointProbe.classify(.response(status: 200, body: withSignals), nonce: nonce),
                       .ready(version: "1.2.0"))
        let junk = answer(["signals": "not an object"])
        XCTAssertEqual(CheckpointProbe.classify(.response(status: 200, body: junk), nonce: nonce), .ready(version: "1.2.0"))
        let notReady = answer(["signals": signalsBody(canary: canaryWire()), "classifier_ok": false])
        XCTAssertEqual(CheckpointProbe.classify(.response(status: 200, body: notReady), nonce: nonce), .classifierUnavailable)
    }

    func testSignalsOnlyFromThisProbesAnswer() {
        XCTAssertNil(signals(nil))                                         // older checkpoint
        XCTAssertNil(signals(signalsBody(), nonce: "someone-elses-nonce-0000000000"))
        XCTAssertNil(signals(signalsBody(), status: 400))
        XCTAssertNil(signals(signalsBody(extra: ["v": 2])))                // unknown signals schema
        XCTAssertNil(signals(signalsBody(extra: ["now": "soon"])))         // malformed: dropped, not guessed
        XCTAssertNil(CheckpointProbe.signals(.failure(.timedOut), nonce: nonce))
        XCTAssertNil(CheckpointProbe.signals(.response(status: 200, body: Data("Not Found".utf8)), nonce: nonce))
    }

    func testOversizedSignalsReportTheirError() throws {
        let s = try XCTUnwrap(signals(["v": 1, "error": "too_large"]))
        XCTAssertEqual(s.error, "too_large")
        XCTAssertNil(s.canary)
    }

    func testRunReportKeepsSignalsBesideReadiness() async {
        let ref = deviceRef
        let report = await CheckpointProbe.runReport { request in
            let n = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                .queryItems!.first { $0.name == "n" }!.value!
            let canary: [String: Any] = [
                "v": 1, "status": "pass", "at": 1_794_835_200, "fresh": true, "threshold": 0.6,
                "binding": CheckpointProbe.canaryBinding(nonce: n, deviceRef: ref, at: 1_794_835_200,
                                                         status: "pass", threshold: 0.6),
            ]
            let body = try! JSONSerialization.data(withJSONObject: [
                "marker": "openbrick-checkpoint", "schema": 1, "nonce": n, "version": "v",
                "classify": true, "filtered": true, "classifier_ok": true, "config_ok": true,
                "signals": ["v": 1, "now": 1_794_835_236, "device_ref": ref, "canary": canary],
            ])
            return .response(status: 200, body: body)
        }
        XCTAssertEqual(report.readiness, .ready(version: "v"))
        XCTAssertEqual(report.signals?.canary?.passedFresh, true)
    }

    func testOnlyReadyIsReady() {
        let notReady: [CheckpointReadiness] = [.notRouted, .certificateNotTrusted, .connectionRefused, .unreachable,
                                               .checkpointMisconfigured, .platformNotFiltered, .classificationOff,
                                               .classifierUnavailable, .invalidResponse]
        for r in notReady {
            XCTAssertFalse(r.isReady)
            XCTAssertFalse(r.summary.hasPrefix("Ready"), r.summary)
        }
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URLRequest?
    func set(_ v: URLRequest) { lock.lock(); value = v; lock.unlock() }
    func get() -> URLRequest? { lock.lock(); defer { lock.unlock() }; return value }
}
