import XCTest
@testable import StillCore

final class MediaProcessingSelectionTests: XCTestCase {
    func testLocationChangeNeedsKeyEvenWhenFilterIsOff() {
        let current = MediaFilterSettings()
        let proposal = MediaProcessingProposal.make(selection: .desktop, from: current)
        XCTAssertEqual(proposal.settings.backends, [.checkpoint])
        XCTAssertEqual(proposal.requiredUnlock, .weakenMediaPolicy)
        XCTAssertEqual(proposal.readiness, .unverified)
        XCTAssertFalse(proposal.settings.enabled)
        XCTAssertEqual(current.backends, [.onDeviceModel])
    }

    func testEachDirectionAndFallbackRemovalNeedKey() {
        var desktop = MediaFilterSettings()
        desktop.enabled = true
        desktop.backends = [.checkpoint]
        XCTAssertEqual(MediaProcessingProposal.make(selection: .onPhone, from: desktop).requiredUnlock, .weakenMediaPolicy)
        desktop.backends = [.checkpoint, .onDeviceModel]
        let proposal = MediaProcessingProposal.make(selection: .desktop, from: desktop)
        XCTAssertEqual(proposal.settings.backends, [.checkpoint])
        XCTAssertEqual(proposal.requiredUnlock, .weakenMediaPolicy)
    }

    func testSameSelectionIsNoOpAndReadinessIsNotActiveState() {
        let current = MediaFilterSettings()
        for readiness in [MediaProcessingReadiness.unverified, .unavailable, .readyForAttempt] {
            let proposal = MediaProcessingProposal.make(selection: .onPhone, from: current, readiness: readiness)
            XCTAssertEqual(proposal.settings, current)
            XCTAssertNil(proposal.requiredUnlock)
            XCTAssertEqual(proposal.readiness, readiness)
            XCTAssertFalse(proposal.settings.enabled)
        }
    }

    func testProposalPreservesAllOtherProtectionAndOffRampSettings() {
        var current = MediaFilterSettings()
        current.enabled = true
        current.pausedUntil = Date(timeIntervalSince1970: 2_000_000_000)
        current.platforms = [.x]
        current.threshold = 0.3
        current.failMode = .closed
        current.undecodable = .block
        current.certificateFingerprint = "public-fingerprint"
        let proposal = MediaProcessingProposal.make(selection: .desktop, from: current)
        var expected = current
        expected.backends = [.checkpoint]
        XCTAssertEqual(proposal.settings, expected)
        XCTAssertEqual(proposal.requiredUnlock, .weakenMediaPolicy)
    }

    func testSavedLocationDoesNotMisrepresentFallbackChains() {
        var settings = MediaFilterSettings()
        XCTAssertEqual(MediaProcessingLocation.savedLocation(in: settings), .onPhone)
        settings.backends = [.checkpoint]
        XCTAssertEqual(MediaProcessingLocation.savedLocation(in: settings), .desktop)
        settings.backends = [.checkpoint, .onDeviceModel]
        XCTAssertNil(MediaProcessingLocation.savedLocation(in: settings))
        settings.backends = []
        XCTAssertNil(MediaProcessingLocation.savedLocation(in: settings))
    }

    func testSelectionRoundTrips() throws {
        for location in MediaProcessingLocation.allCases {
            XCTAssertEqual(try JSONDecoder().decode(MediaProcessingLocation.self, from: JSONEncoder().encode(location)), location)
        }
    }
    func testLiveDesktopProbeMapsEveryResultWithoutClaimingNativeXFiltering() {
        let cases: [(CheckpointReadiness, DesktopProcessingObservation)] = [
            (.ready(version: "test"), .endpointReady), (.notRouted, .notRouted),
            (.certificateNotTrusted, .certificateNotTrusted), (.connectionRefused, .connectionRefused),
            (.unreachable, .unreachable), (.checkpointMisconfigured, .checkpointMisconfigured),
            (.platformNotFiltered, .platformNotFiltered), (.classificationOff, .classificationOff),
            (.classifierUnavailable, .classifierUnavailable), (.invalidResponse, .invalidResponse)
        ]
        for (result, expected) in cases { XCTAssertEqual(LiveDesktopProcessingProbe.map(result), expected) }
    }
    func testDesktopCheckRequiresCurrentSelectionAndRejectsStaleResults() throws {
        var state = DesktopCheckState()
        XCTAssertNil(state.begin(isDesktopSelected: false))
        let old = try XCTUnwrap(state.begin(isDesktopSelected: true))
        let current = try XCTUnwrap(state.begin(isDesktopSelected: true))
        // Only an accepted result is saved for the protection check, so a slow older ready can't win.
        XCTAssertFalse(state.finish(.endpointReady, generation: old, isDesktopSelected: true))
        XCTAssertEqual(state.observation, .unverified)
        XCTAssertTrue(state.finish(.notRouted, generation: current, isDesktopSelected: true))
        XCTAssertEqual(state.observation, .notRouted)
        let closing = try XCTUnwrap(state.begin(isDesktopSelected: true))
        state.invalidate()
        XCTAssertFalse(state.finish(.endpointReady, generation: closing, isDesktopSelected: true))
        XCTAssertEqual(state.observation, .unverified)
        let switched = try XCTUnwrap(state.begin(isDesktopSelected: true))
        XCTAssertFalse(state.finish(.endpointReady, generation: switched, isDesktopSelected: false))
        XCTAssertEqual(state.observation, .unverified)
    }
    func testSelectedDesktopRunsRealProbeAndPublishesFreshState() async throws {
        let probe = LiveDesktopProcessingProbe { request in
            let nonce = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "n" }!.value!
            let body = try! JSONSerialization.data(withJSONObject: ["marker": "openbrick-checkpoint", "schema": 1, "nonce": nonce, "version": "test", "classify": true, "filtered": true, "classifier_ok": true, "config_ok": true])
            return .response(status: 200, body: body)
        }
        var settings = MediaFilterSettings(); settings.backends = [.checkpoint]
        var state = DesktopCheckState()
        let generation = try XCTUnwrap(state.begin(isDesktopSelected: MediaProcessingLocation.savedLocation(in: settings) == .desktop))
        XCTAssertEqual(state.observation, .unverified)
        let result = await probe.check()
        state.finish(result, generation: generation, isDesktopSelected: MediaProcessingLocation.savedLocation(in: settings) == .desktop)
        XCTAssertEqual(state.observation, .endpointReady)
        XCTAssertEqual(DesktopCheckState().observation, .unverified)
    }
    func testDesktopProbeFailureDoesNotShowReady() async {
        let probe = LiveDesktopProcessingProbe { _ in .failure(.serverCertificateUntrusted) }
        let result = await probe.check()
        XCTAssertEqual(result, .certificateNotTrusted)
    }
    func testPausedOrSwitchedModeNeverReusesDesktopReadiness() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var settings = MediaFilterSettings(); settings.enabled = true; settings.backends = [.checkpoint]
        var gate = LockdownState(locked: true, mediaAppCount: 1, mediaSelected: MediaBackend.checkpoint.rawValue,
                                 mediaReadiness: MediaReadinessRecord(backend: MediaBackend.checkpoint.rawValue, ready: true, at: now),
                                 mediaRecheckEvents: 144)
        XCTAssertFalse(MediaAppGate.decide(gate, now: now).shields)
        settings.pausedUntil = now.addingTimeInterval(300)
        XCTAssertNil(MediaAppGate.selectedBackend(settings, now: now))
        gate.mediaSelected = MediaAppGate.selectedBackend(settings, now: now)
        XCTAssertTrue(MediaAppGate.decide(gate, now: now).shields)
        settings.pausedUntil = nil; settings.backends = [.onDeviceModel]
        gate.mediaSelected = MediaAppGate.selectedBackend(settings, now: now)
        XCTAssertTrue(MediaAppGate.decide(gate, now: now).shields)
    }
}
