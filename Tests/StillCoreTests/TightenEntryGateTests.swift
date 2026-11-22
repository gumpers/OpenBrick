import XCTest
@testable import StillCore

/// The tighten sheet's outside door (TightenEntryGate): when a Control Center request may go home
/// and open the sheet. Also run on Linux by scripts/test-portable-core.sh, so it uses only the
/// shim's assertions.
final class TightenEntryGateTests: XCTestCase {
    private func input(age: TimeInterval = 1) -> TightenEntryGate.Input {
        TightenEntryGate.Input(requestedAt: 100, now: 100 + age)
    }

    func testAFreshRequestWithNothingInTheWayGoesHomeAndOpens() {
        XCTAssertEqual(TightenEntryGate.decide(input()), .popAndDeliver)
        XCTAssertEqual(TightenEntryGate.decide(input(age: 0)), .popAndDeliver)
        XCTAssertEqual(TightenEntryGate.decide(input(age: TightenEntryGate.freshFor)), .popAndDeliver)
    }

    func testAStaleRequestIsDroppedAndSoIsOneStampedLaterThanNow() {
        XCTAssertEqual(TightenEntryGate.decide(input(age: TightenEntryGate.freshFor + 0.1)), .drop(.stale))
        XCTAssertEqual(TightenEntryGate.decide(input(age: -1)), .drop(.stale))
    }

    func testEachReasonDropsIt() {
        var i = input(); i.appStore = true
        XCTAssertEqual(TightenEntryGate.decide(i), .drop(.appStore))
        i = input(); i.setupShowing = true
        XCTAssertEqual(TightenEntryGate.decide(i), .drop(.setup))
        i = input(); i.preview = true
        XCTAssertEqual(TightenEntryGate.decide(i), .drop(.preview))
        i = input(); i.awaitingKey = true
        XCTAssertEqual(TightenEntryGate.decide(i), .drop(.keyPrompt))
        i = input(); i.pairingPending = true
        XCTAssertEqual(TightenEntryGate.decide(i), .drop(.pairing))
        i = input(); i.verifyingPairing = true
        XCTAssertEqual(TightenEntryGate.decide(i), .drop(.pairing))
        i = input(); i.alertShowing = true
        XCTAssertEqual(TightenEntryGate.decide(i), .drop(.alert))
        i = input(); i.presented = true
        XCTAssertEqual(TightenEntryGate.decide(i), .drop(.presented))
        i = input(); i.buttonUnavailable = true
        XCTAssertEqual(TightenEntryGate.decide(i), .drop(.noButton))
    }

    func testCrossedAlwaysDropsWhateverElseIsTrue() {
        var i = input(); i.appStore = true
        XCTAssertEqual(TightenEntryGate.decide(i), .drop(.appStore))
        i.setupShowing = true; i.preview = true; i.awaitingKey = true; i.pairingPending = true
        i.verifyingPairing = true; i.alertShowing = true; i.presented = true; i.buttonUnavailable = true
        XCTAssertEqual(TightenEntryGate.decide(i), .drop(.appStore))
    }

    func testTheSecondCheckBlocksOnTheSameThings() {
        XCTAssertTrue(TightenEntryGate.mayDeliver(awaitingKey: false, pairingPending: false, verifyingPairing: false, alertShowing: false, presented: false))
        XCTAssertFalse(TightenEntryGate.mayDeliver(awaitingKey: true, pairingPending: false, verifyingPairing: false, alertShowing: false, presented: false))
        XCTAssertFalse(TightenEntryGate.mayDeliver(awaitingKey: false, pairingPending: true, verifyingPairing: false, alertShowing: false, presented: false))
        XCTAssertFalse(TightenEntryGate.mayDeliver(awaitingKey: false, pairingPending: false, verifyingPairing: true, alertShowing: false, presented: false))
        XCTAssertFalse(TightenEntryGate.mayDeliver(awaitingKey: false, pairingPending: false, verifyingPairing: false, alertShowing: true, presented: false))
        XCTAssertFalse(TightenEntryGate.mayDeliver(awaitingKey: false, pairingPending: false, verifyingPairing: false, alertShowing: false, presented: true))
    }
}
