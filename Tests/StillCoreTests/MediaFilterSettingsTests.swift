import XCTest
@testable import StillCore

final class MediaFilterSettingsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var running: MediaFilterSettings {
        var settings = MediaFilterSettings()
        settings.enabled = true
        settings.undecodable = .block
        settings.backends = [.appleSensitiveContent, .onDeviceModel]
        settings.certificateFingerprint = "a1"
        return settings
    }

    private func unlock(_ change: (inout MediaFilterSettings) -> Void, from old: MediaFilterSettings? = nil) -> PhysicalUnlockAction? {
        let old = old ?? running
        var new = old
        change(&new)
        return MediaFilterChange.requiredUnlock(from: old, to: new, now: now)
    }

    func testDefaultsMatchTheLiveCheckpointDevice() {
        let settings = MediaFilterSettings()
        XCTAssertEqual(settings.threshold, 0.5)
        XCTAssertEqual(settings.failMode, .closed)
        XCTAssertEqual(settings.platforms, [.x, .instagram])
        XCTAssertFalse(settings.enabled)
    }

    func testStartingAndStrengtheningStayInApp() {
        var stopped = running
        stopped.enabled = false
        XCTAssertNil(unlock({ $0.enabled = true }, from: stopped))
        XCTAssertNil(unlock({ $0.threshold = 0.4 }))
        XCTAssertEqual(unlock({ $0.backends.append(.checkpoint) }), .weakenMediaPolicy)
        var open = running
        open.failMode = .open
        XCTAssertNil(unlock({ $0.failMode = .closed }, from: open))
        var paused = running
        paused.pausedUntil = now.addingTimeInterval(300)
        XCTAssertNil(unlock({ $0.pausedUntil = nil }, from: paused))
        XCTAssertNil(unlock({ $0.pausedUntil = now.addingTimeInterval(60) }, from: paused))
        XCTAssertNil(unlock({ _ in }))
    }

    func testStartingDesktopFromOffNeedsNoKeyButStoppingDoes() {
        let off = MediaFilterSettings()
        var desktop = off
        desktop.enabled = true
        desktop.backends = [.checkpoint]
        XCTAssertNil(MediaFilterChange.requiredUnlock(from: off, to: desktop, now: now))
        XCTAssertEqual(MediaFilterChange.requiredUnlock(from: desktop, to: off, now: now), .stopMediaFilter)
        var weakened = desktop
        weakened.failMode = .open
        XCTAssertEqual(MediaFilterChange.requiredUnlock(from: off, to: weakened, now: now), .weakenMediaPolicy)
    }

    func testEveryOffRampNeedsTheKey() {
        XCTAssertEqual(unlock({ $0.enabled = false }), .stopMediaFilter)
        XCTAssertEqual(unlock({ $0.pausedUntil = now.addingTimeInterval(300) }), .pauseMediaFilter)
        XCTAssertEqual(unlock({ $0.failMode = .open }), .weakenMediaPolicy)
        XCTAssertEqual(unlock({ $0.undecodable = .pass }), .weakenMediaPolicy)
        XCTAssertEqual(unlock({ $0.threshold = 0.9 }), .weakenMediaPolicy)
        XCTAssertEqual(unlock({ $0.platforms.remove(.instagram) }), .weakenMediaPolicy)
        XCTAssertEqual(unlock({ $0.backends = [.onDeviceModel] }), .weakenMediaPolicy)
        XCTAssertEqual(unlock({ $0.backends = [.checkpoint, .appleSensitiveContent, .onDeviceModel] }), .weakenMediaPolicy)
        XCTAssertEqual(unlock({ $0.certificateFingerprint = nil }), .replaceCertificate)
        XCTAssertEqual(unlock({ $0.certificateFingerprint = "b2" }), .replaceCertificate)
    }

    func testEveryBackendChainChangeRequiresKeyEvenFromEmpty() {
        var empty = running
        empty.backends = []
        XCTAssertEqual(unlock({ $0.backends = [.onDeviceModel] }, from: empty), .weakenMediaPolicy)
        XCTAssertNil(unlock({ _ in }, from: empty))
        XCTAssertNil(unlock({ _ in }, from: running))
    }

    func testFirstCertificateIsNotAReplacement() {
        var fresh = running
        fresh.certificateFingerprint = nil
        XCTAssertNil(unlock({ $0.certificateFingerprint = "a1" }, from: fresh))
    }

    func testCombinedWeakeningReportsTheMostSignificantAction() {
        XCTAssertEqual(unlock({ $0.enabled = false; $0.threshold = 0.9 }), .stopMediaFilter)
        XCTAssertEqual(unlock({ $0.pausedUntil = now.addingTimeInterval(300); $0.failMode = .open }), .pauseMediaFilter)
    }

    func testSettingsRoundTripThroughJSON() throws {
        let data = try JSONEncoder().encode(running)
        XCTAssertEqual(try JSONDecoder().decode(MediaFilterSettings.self, from: data), running)
    }
}
