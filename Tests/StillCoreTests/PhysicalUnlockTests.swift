import XCTest
@testable import StillCore

final class PhysicalUnlockTests: XCTestCase {
    func testTokenVerifierAcceptsOnlyThePairedToken() {
        let verifier = PhysicalUnlockVerifier(token: "paired-token-123456789012345678")
        XCTAssertTrue(verifier.verifies("paired-token-123456789012345678"))
        XCTAssertFalse(verifier.verifies("wrong-token-123456789012345678"))
        XCTAssertFalse(verifier.verifies("paired-token-123456789012345678-extra"))
    }

    func testUnlockURLRejectsWrongShapeAndExtractsToken() {
        let url = PhysicalUnlockURL.makeURL(token: "abc123456789012345678901")
        XCTAssertEqual(PhysicalUnlockURL.token(from: url), "abc123456789012345678901")
        XCTAssertNil(PhysicalUnlockURL.token(from: URL(string: "https://unlock/abc123456789012345678901")!))
        XCTAssertNil(PhysicalUnlockURL.token(from: URL(string: "still://unlock/short")!))
        XCTAssertNil(PhysicalUnlockURL.token(from: URL(string: "still://unlock/abc123456789012345678901?next=1")!))
    }

    func testActionRequiresPairedKeyAndGrantIsOneShot() {
        let token = "paired-token-123456789012345678"
        let correct = PhysicalUnlockURL.makeURL(token: token)
        let wrong = PhysicalUnlockURL.makeURL(token: "wrong-token-123456789012345678")
        var gate = PhysicalUnlockGate()
        XCTAssertNil(gate.accept(url: correct, expectedToken: token, from: .nfcReader))
        XCTAssertFalse(gate.begin(.disableFilter, paired: false))
        XCTAssertTrue(gate.begin(.disableFilter, paired: true))
        XCTAssertNil(gate.accept(url: wrong, expectedToken: token, from: .nfcReader))
        XCTAssertNil(gate.accept(url: correct, expectedToken: nil, from: .nfcReader))
        XCTAssertEqual(gate.accept(url: correct, expectedToken: token, from: .nfcReader), .disableFilter)
        XCTAssertNil(gate.accept(url: correct, expectedToken: token, from: .nfcReader))
        XCTAssertTrue(gate.begin(.removeFilter, paired: true))
        gate.cancel()
        XCTAssertNil(gate.accept(url: correct, expectedToken: token, from: .nfcReader))
    }

    /// A key read only counts when OpenBrick read it itself, with its NFC reader or its camera. A link
    /// opened from another app (a copy of the tag's link kept in Notes, say) never approves anything,
    /// and doesn't use up the waiting action either, so the real key still works afterwards.
    func testALinkOpenedFromElsewhereIsNeverTheKey() {
        let token = "paired-token-123456789012345678"
        let url = PhysicalUnlockURL.makeURL(token: token)
        let keys = PhysicalKeySet(primary: token)
        var gate = PhysicalUnlockGate()
        XCTAssertTrue(gate.begin(.releaseLockdown, paired: true))
        XCTAssertNil(gate.accept(url: url, keys: keys, from: .openedLink))
        XCTAssertNil(gate.accept(url: url, expectedToken: token, from: .openedLink))
        XCTAssertEqual(gate.pending, .releaseLockdown)
        XCTAssertEqual(gate.accept(url: url, keys: keys, from: .camera), .releaseLockdown)
        XCTAssertTrue(gate.begin(.endTightenEarly, paired: true))
        XCTAssertEqual(gate.accept(url: url, keys: keys, from: .nfcReader), .endTightenEarly)
        // Every action, whatever it is.
        for action in PhysicalUnlockAction.allCases {
            var each = PhysicalUnlockGate()
            XCTAssertTrue(each.begin(action, paired: true))
            XCTAssertNil(each.accept(url: url, keys: keys, from: .openedLink))
        }
        XCTAssertTrue(PhysicalKeyRead.nfcReader.isOpenBricksOwn)
        XCTAssertTrue(PhysicalKeyRead.camera.isOpenBricksOwn)
        XCTAssertTrue(PhysicalKeyRead.photoKey.isOpenBricksOwn)
        XCTAssertFalse(PhysicalKeyRead.openedLink.isOpenBricksOwn)
    }

    func testActionsAreExplicitlyEnumerated() {
        XCTAssertEqual(Set(PhysicalUnlockAction.allCases), [.disableFilter, .removeFilter, .recoveryPause, .releaseLockdown, .rotateKey, .addSpareKey, .removeKey,
                                                            .stopMediaFilter, .pauseMediaFilter, .weakenMediaPolicy, .removeMediaFilter, .replaceCertificate,
                                                            .revealScreenTimePasscode, .endTightenEarly, .loosenStrictHours, .allowAppDeletion, .allowAppInstall])
    }

    func testNewKeyNeedsTheCurrentKeyOnlyWhileSomethingIsProtected() {
        let nothing = KeyProtectedState(lockApplied: false, screenTimeApproved: false, mediaFilterEnabled: false, nativeFilterBundled: false)
        XCTAssertFalse(nothing.newKeyNeedsCurrentKey(keyStored: true))
        XCTAssertFalse(nothing.newKeyNeedsCurrentKey(keyStored: false))
        // The lost-key route: the lock was applied, then Screen Time access was turned off in Settings.
        var revoked = nothing; revoked.lockApplied = true
        XCTAssertFalse(revoked.newKeyNeedsCurrentKey(keyStored: true))
        // While the lock holds, or any other protection is on, the current key is required.
        var holding = revoked; holding.screenTimeApproved = true
        XCTAssertTrue(holding.newKeyNeedsCurrentKey(keyStored: true))
        // F4: a running tighten or saved strict hours count too, while Screen Time access holds.
        var tightened = nothing; tightened.tightenOrStrictHours = true
        XCTAssertFalse(tightened.newKeyNeedsCurrentKey(keyStored: true))
        tightened.screenTimeApproved = true
        XCTAssertTrue(tightened.newKeyNeedsCurrentKey(keyStored: true))
        var filter = nothing; filter.mediaFilterEnabled = true
        XCTAssertTrue(filter.newKeyNeedsCurrentKey(keyStored: true))
        var native = nothing; native.nativeFilterBundled = true
        XCTAssertTrue(native.newKeyNeedsCurrentKey(keyStored: true))
        XCTAssertTrue(KeyProtectedState.assumeProtected.newKeyNeedsCurrentKey(keyStored: true))
        // With no key stored there's nothing to ask for.
        XCTAssertFalse(KeyProtectedState.assumeProtected.newKeyNeedsCurrentKey(keyStored: false))
    }
}
