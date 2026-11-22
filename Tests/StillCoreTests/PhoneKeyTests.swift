import XCTest
@testable import StillCore

/// Desktop parity, Mac step 6: the offline phone-as-key protocol. Runs on Linux too
/// (scripts/test-portable-core.sh), so no assertion messages and a stand-in for P-256.
final class PhoneKeyTests: XCTestCase {
    /// Stands in for P-256: a "public key" is 0x04 + 64 bytes, its ID is a checksum of it, and a
    /// signature is a 32-byte checksum (FNV-1a lanes) of the public key and the message together.
    struct FakeVerifier: PhoneKeySignatureVerifier {
        func verify(signature: Data, message: Data, publicKey: Data) -> Bool {
            signature == PhoneKeyTests.fakeSign(message, publicKey: publicKey)
        }
        func keyID(for publicKey: Data) -> String? {
            guard publicKey.count == 65, publicKey.first == 0x04, publicKey.last != 0xff else { return nil }
            return PhoneKeyTests.checksum(publicKey).prefix(16).map { String(format: "%02x", $0) }.joined()
        }
    }
    static func checksum(_ data: Data) -> Data {
        var out = Data()
        for lane in 0..<4 {
            var hash: UInt64 = 0xcbf29ce484222325 &+ UInt64(lane)
            for byte in data { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
            withUnsafeBytes(of: hash.bigEndian) { out.append(contentsOf: $0) }
        }
        return out
    }
    static func fakeSign(_ message: Data, publicKey: Data) -> Data { checksum(publicKey + message) }

    private let now = Date(timeIntervalSince1970: 1_795_000_000)
    private let desktop = String(repeating: "d", count: 32)
    private let v = FakeVerifier()
    private func phone(_ n: UInt8) -> Data { Data([0x04] + [UInt8](repeating: n, count: 64)) }
    private func id(_ key: Data) -> String { v.keyID(for: key)! }
    private func nonce(_ n: Int) -> String {
        let hex = String(n, radix: 16)
        return String(repeating: "0", count: 32 - hex.count) + hex
    }

    private func reply(_ challenge: PhoneKeyChallenge, key: Data, asID: String? = nil, tamper: Bool = false) -> String {
        let keyID = asID ?? id(key)
        var signature = Self.fakeSign(challenge.message(keyID: keyID), publicKey: key)
        if tamper { signature[0] ^= 1 }
        return PhoneKeyReply(keyID: keyID, nonce: challenge.nonce, signature: signature).qrText
    }

    private func paired() -> PhoneKeyRegistry {
        var registry = PhoneKeyRegistry(desktopID: desktop)
        XCTAssertEqual(registry.pair(publicKey: phone(1), now: now, approval: .desktopKey(for: .addSpareKey), verifier: v), id(phone(1)))
        return registry
    }

    func testChallengeAndReplyTextsRoundTripAndRejectJunk() {
        let challenge = PhoneKeyChallenge(desktopID: desktop, action: .endTightenEarly, nonce: nonce(1), issuedAt: now.addingTimeInterval(0.7))
        XCTAssertEqual(PhoneKeyChallenge.parse(challenge.qrText), challenge)
        XCTAssertEqual(challenge.issuedAt, now)
        for junk in ["", "openbrick-desk:c1", "openbrick-desk:c2:\(desktop):endTightenEarly:\(nonce(1)):1", "openbrick-desk:c1:\(desktop):notAnAction:\(nonce(1)):1",
                     "openbrick-desk:c1:XYZ:endTightenEarly:\(nonce(1)):1", "still://unlock/\(desktop)", String(repeating: "a", count: 600)] {
            XCTAssertNil(PhoneKeyChallenge.parse(junk))
        }
        let r = PhoneKeyReply(keyID: id(phone(1)), nonce: nonce(1), signature: Data(repeating: 9, count: 70))
        XCTAssertEqual(PhoneKeyReply.parse(r.qrText), r)
        XCTAssertNil(PhoneKeyReply.parse("openbrick-desk:r1:\(id(phone(1))):\(nonce(1)):***"))
        XCTAssertNil(PhoneKeyReply.parse("openbrick-desk:r1:\(id(phone(1))):\(nonce(1)):AA"))
        XCTAssertNil(PhoneKeyReply.parse("openbrick-desk:r1:\(id(phone(1))):\(nonce(1)):ÄÄÄÄÄÄÄÄÄÄÄÄ"))
    }

    func testTheSignedMessageCoversEveryFieldAndTheKey() {
        let c = PhoneKeyChallenge(desktopID: desktop, action: .endTightenEarly, nonce: nonce(1), issuedAt: now)
        var other = c; other.action = .loosenStrictHours
        XCTAssertFalse(c.message(keyID: id(phone(1))) == other.message(keyID: id(phone(1))))
        XCTAssertFalse(c.message(keyID: id(phone(1))) == c.message(keyID: id(phone(2))))
    }

    func testAGoodReplyApprovesItsActionOnceAndNamesThePhone() {
        var registry = paired()
        let c = registry.issue(.endTightenEarly, nonce: nonce(1), now: now)!
        XCTAssertEqual(registry.accept(reply(c, key: phone(1)), now: now.addingTimeInterval(30), verifier: v),
                       .success(PhoneKeyApproved(action: .endTightenEarly, keyID: id(phone(1)))))
        XCTAssertEqual(registry.accept(reply(c, key: phone(1)), now: now.addingTimeInterval(31), verifier: v), .failure(.notAsked))
    }

    func testRefusals() {
        var registry = paired()
        XCTAssertEqual(registry.accept("hello", now: now, verifier: v), .failure(.unreadable))
        let notIssued = PhoneKeyChallenge(desktopID: desktop, action: .endTightenEarly, nonce: nonce(9), issuedAt: now)
        XCTAssertEqual(registry.accept(reply(notIssued, key: phone(1)), now: now, verifier: v), .failure(.notAsked))
        let c1 = registry.issue(.endTightenEarly, nonce: nonce(1), now: now)!
        XCTAssertEqual(registry.accept(reply(c1, key: phone(1)), now: now.addingTimeInterval(120), verifier: v), .failure(.expired))
        let c2 = registry.issue(.endTightenEarly, nonce: nonce(2), now: now)!
        XCTAssertEqual(registry.accept(reply(c2, key: phone(1)), now: now.addingTimeInterval(-60), verifier: v), .failure(.expired))
        let c3 = registry.issue(.endTightenEarly, nonce: nonce(3), now: now)!
        XCTAssertEqual(registry.accept(reply(c3, key: phone(2)), now: now, verifier: v), .failure(.unknownPhone))
        XCTAssertEqual(registry.accept(reply(c3, key: phone(1), tamper: true), now: now, verifier: v), .failure(.badSignature))
        XCTAssertEqual(registry.accept(reply(c3, key: phone(1)), now: now, verifier: v), .failure(.notAsked))
        // A reply signed for another action doesn't pass.
        let c4 = registry.issue(.endTightenEarly, nonce: nonce(4), now: now)!
        var forged = c4; forged.action = .removeKey
        let forgedReply = PhoneKeyReply(keyID: id(phone(1)), nonce: c4.nonce, signature: Self.fakeSign(forged.message(keyID: id(phone(1))), publicKey: phone(1))).qrText
        XCTAssertEqual(registry.accept(forgedReply, now: now, verifier: v), .failure(.badSignature))
        XCTAssertFalse(PhoneKeyRefusal.badSignature.words.isEmpty)
    }

    func testChallengesNeedAWellFormedNonceAndOnlyAFewWait() {
        var registry = paired()
        XCTAssertNil(registry.issue(.endTightenEarly, nonce: "short", now: now))
        XCTAssertNil(registry.issue(.endTightenEarly, nonce: String(repeating: "Z", count: 32), now: now))
        var bad = PhoneKeyRegistry(desktopID: "not hex")
        XCTAssertNil(bad.issue(.endTightenEarly, nonce: nonce(1), now: now))
        for n in 1...6 { _ = registry.issue(.endTightenEarly, nonce: nonce(n), now: now) }
        XCTAssertEqual(registry.pending.count, PhoneKeyRegistry.maxPending)
        XCTAssertEqual(registry.pending.first?.nonce, nonce(3))
        _ = registry.issue(.endTightenEarly, nonce: nonce(7), now: now.addingTimeInterval(500))
        XCTAssertEqual(registry.pending.count, 1)
        var generator = SystemRandomNumberGenerator()
        XCTAssertEqual(registry.issue(.endTightenEarly, now: now, using: &generator)?.nonce.count, 32)
    }

    func testPairingNeedsAKeyReadAValidKeyAndItsOwnID() {
        var registry = PhoneKeyRegistry(desktopID: desktop)
        XCTAssertNil(registry.pair(publicKey: phone(1), now: now, approval: nil, verifier: v))
        // The first phone needs the desktop's own key; there is no other phone to approve it.
        XCTAssertNil(registry.pair(publicKey: phone(1), now: now, approval: .pairedPhone(PhoneKeyApproved(action: .addSpareKey, keyID: id(phone(2)))), verifier: v))
        // Not a valid point.
        XCTAssertNil(registry.pair(publicKey: Data([0x04] + [UInt8](repeating: 0xff, count: 64)), now: now, approval: .desktopKey(for: .addSpareKey), verifier: v))
        XCTAssertNotNil(registry.pair(publicKey: phone(1), now: now, approval: .desktopKey(for: .addSpareKey), verifier: v))
        // The same key again (it can't be paired twice under any ID).
        XCTAssertNil(registry.pair(publicKey: phone(1), now: now, approval: .desktopKey(for: .addSpareKey), verifier: v))
        // A second phone, approved by the first.
        XCTAssertNotNil(registry.pair(publicKey: phone(2), now: now, approval: .pairedPhone(PhoneKeyApproved(action: .addSpareKey, keyID: id(phone(1)))), verifier: v))
        XCTAssertEqual(registry.activePairings.count, 2)
        // An approval from a phone that isn't paired counts for nothing.
        XCTAssertNil(registry.pair(publicKey: phone(3), now: now, approval: .pairedPhone(PhoneKeyApproved(action: .addSpareKey, keyID: id(phone(9)))), verifier: v))
    }

    func testRevokingNeedsAnotherKeyAndNeverTheLastOne() {
        var registry = paired()
        _ = registry.issue(.endTightenEarly, nonce: nonce(1), now: now)
        XCTAssertFalse(registry.revoke(keyID: id(phone(1)), now: now, approval: nil, desktopKeyStored: true))
        XCTAssertFalse(registry.revoke(keyID: id(phone(1)), now: now, approval: .pairedPhone(PhoneKeyApproved(action: .removeKey, keyID: id(phone(1)))), desktopKeyStored: true))
        XCTAssertFalse(registry.revoke(keyID: id(phone(1)), now: now, approval: .desktopKey(for: .removeKey), desktopKeyStored: false))
        XCTAssertTrue(registry.revoke(keyID: id(phone(1)), now: now, approval: .desktopKey(for: .removeKey), desktopKeyStored: true))
        XCTAssertTrue(registry.pending.isEmpty)
        let c = registry.issue(.endTightenEarly, nonce: nonce(2), now: now)!
        XCTAssertEqual(registry.accept(reply(c, key: phone(1)), now: now, verifier: v), .failure(.revokedPhone))
        // It comes back only with a key read, and its replies work again.
        XCTAssertNotNil(registry.pair(publicKey: phone(1), now: now, approval: .desktopKey(for: .addSpareKey), verifier: v))
        let c3 = registry.issue(.endTightenEarly, nonce: nonce(3), now: now)!
        XCTAssertEqual(registry.accept(reply(c3, key: phone(1)), now: now, verifier: v), .success(PhoneKeyApproved(action: .endTightenEarly, keyID: id(phone(1)))))
        // Another active phone may approve removing this one.
        XCTAssertNotNil(registry.pair(publicKey: phone(2), now: now, approval: .desktopKey(for: .addSpareKey), verifier: v))
        XCTAssertTrue(registry.revoke(keyID: id(phone(1)), now: now, approval: .pairedPhone(PhoneKeyApproved(action: .removeKey, keyID: id(phone(2)))), desktopKeyStored: false))
    }

    func testOneKeyCantPoseAsAnotherPhoneToApproveItsOwnRemoval() {
        // Review finding: a key paired under two IDs could sign as one to remove the other.
        var registry = paired()
        XCTAssertNil(registry.pair(publicKey: phone(1), now: now, approval: .desktopKey(for: .addSpareKey), verifier: v))
        let c = registry.issue(.removeKey, nonce: nonce(1), now: now)!
        // Claiming another ID with the same key fails: there's no such pairing.
        XCTAssertEqual(registry.accept(reply(c, key: phone(1), asID: id(phone(2))), now: now, verifier: v), .failure(.unknownPhone))
    }

    // MARK: Pairing exchange

    private func pairingReply(_ offer: PhoneKeyPairingOffer, key: Data, tamper: Bool = false) -> String {
        var signature = Self.fakeSign(offer.message(keyID: id(key)), publicKey: key)
        if tamper { signature[0] ^= 1 }
        return PhoneKeyPairingReply(publicKey: key, signature: signature).qrText
    }

    private func offer(_ registry: inout PhoneKeyRegistry, _ approval: PhoneKeyApproval = .desktopKey(for: .addSpareKey)) -> PhoneKeyPairingOffer? {
        var g = SystemRandomNumberGenerator()
        if case .success(let offer) = registry.offerPairing(now: now, approval: approval, using: &g) { return offer }
        return nil
    }

    func testThePairingExchangeProvesTheKeyAndUsesItsApprovalOnce() {
        var registry = PhoneKeyRegistry(desktopID: desktop)
        let first = offer(&registry)!
        XCTAssertEqual(PhoneKeyPairingOffer.parse(first.qrText), first)
        XCTAssertEqual(PhoneKeyPairingReply.parse(pairingReply(first, key: phone(1)))?.publicKey, phone(1))
        // Signed with another key than the one it carries: refused, and the offer (and its approval) used up.
        XCTAssertEqual(registry.completePairing(pairingReply(first, key: phone(1), tamper: true), now: now, verifier: v), .failure(.badSignature))
        XCTAssertEqual(registry.completePairing(pairingReply(first, key: phone(1)), now: now, verifier: v), .failure(.notAsked))
        // Expired.
        let late = offer(&registry)!
        XCTAssertEqual(registry.completePairing(pairingReply(late, key: phone(1)), now: now.addingTimeInterval(200), verifier: v), .failure(.expired))
        // An approval given for something else opens no offer.
        var g = SystemRandomNumberGenerator()
        XCTAssertEqual(registry.offerPairing(now: now, approval: .desktopKey(for: .endTightenEarly), using: &g).map(\.nonce), .failure(.notApproved))
        // The right one pairs one phone, once: the same approval doesn't pair a second.
        let good = offer(&registry)!
        XCTAssertEqual(registry.completePairing(pairingReply(good, key: phone(1)), now: now, verifier: v), .success(id(phone(1))))
        XCTAssertNil(registry.pairingOffer)
        XCTAssertNil(registry.offerPurpose)
        XCTAssertEqual(registry.completePairing(pairingReply(good, key: phone(2)), now: now, verifier: v), .failure(.notAsked))
        // A recovery offer can't be used to pair, nor a pairing offer to recover.
        var g2 = SystemRandomNumberGenerator()
        let recoveryOffer = registry.offerRecoveryPairing(now: now, using: &g2)!
        XCTAssertEqual(registry.completePairing(pairingReply(recoveryOffer, key: phone(2)), now: now, verifier: v), .failure(.notAsked))
        // No room past the limit.
        var full = PhoneKeyRegistry(desktopID: desktop)
        for n in 1...UInt8(PhoneKeyRegistry.maxPairings) { XCTAssertNotNil(full.pair(publicKey: phone(n), now: now, approval: .desktopKey(for: .addSpareKey), verifier: v)) }
        XCTAssertEqual(full.offerPairing(now: now, approval: .desktopKey(for: .addSpareKey), using: &g).map(\.nonce), .failure(.tooManyPhones))
    }

    func testApprovalsCountOnlyForTheActionTheyWereGivenFor() {
        // Re-check point 1: a phone's or the desktop key's approval names its action.
        var registry = paired()
        XCTAssertNil(registry.pair(publicKey: phone(2), now: now, approval: .pairedPhone(PhoneKeyApproved(action: .endTightenEarly, keyID: id(phone(1)))), verifier: v))
        XCTAssertNil(registry.pair(publicKey: phone(2), now: now, approval: .desktopKey(for: .removeKey), verifier: v))
        XCTAssertNotNil(registry.pair(publicKey: phone(2), now: now, approval: .pairedPhone(PhoneKeyApproved(action: .addSpareKey, keyID: id(phone(1)))), verifier: v))
        XCTAssertFalse(registry.revoke(keyID: id(phone(1)), now: now, approval: .pairedPhone(PhoneKeyApproved(action: .addSpareKey, keyID: id(phone(2)))), desktopKeyStored: true))
        XCTAssertFalse(registry.revoke(keyID: id(phone(1)), now: now, approval: .desktopKey(for: .loosenStrictHours), desktopKeyStored: true))
        XCTAssertTrue(registry.revoke(keyID: id(phone(1)), now: now, approval: .pairedPhone(PhoneKeyApproved(action: .removeKey, keyID: id(phone(2)))), desktopKeyStored: true))
    }

    // MARK: Recovery (re-check point 2)

    private func recoveryReady() -> (KeyRecoveryState, RecoveryClockReading) {
        var state = KeyRecoveryState()
        let start = RecoveryClockReading(wall: now, sinceBoot: 1000, bootSession: "b")
        state.setEnabled(true, at: start)
        XCTAssertTrue(state.request(at: start))
        let later = RecoveryClockReading(wall: now.addingTimeInterval(RecoveryPolicy.delay + 60), sinceBoot: 1000 + RecoveryPolicy.delay + 60, bootSession: "b")
        return (state, later)
    }

    func testARecoveryReplacesEveryPhoneOnlyOnceTheWaitHasRunAndIsRecordedFirst() {
        var registry = paired()
        XCTAssertNotNil(registry.pair(publicKey: phone(2), now: now, approval: .desktopKey(for: .addSpareKey), verifier: v))
        var g = SystemRandomNumberGenerator()
        var (recovery, ready) = recoveryReady()
        var order: [String] = []

        // Not yet: an hour in, nothing changes.
        var early = recovery
        let offer1 = registry.offerRecoveryPairing(now: now, using: &g)!
        let hourIn = RecoveryClockReading(wall: now.addingTimeInterval(3600), sinceBoot: 4600, bootSession: "b")
        XCTAssertEqual(registry.commitRecovery(pairingReply(offer1, key: phone(3)), now: now, verifier: v, recovery: &early, at: hourIn,
                                               saveRecovery: { _ in true }, saveRegistry: { _ in true }), .recoveryNotReady)
        XCTAssertEqual(registry.activePairings.count, 2)

        // Setting the wall clock forward doesn't count: no time passed on the continuous clock.
        var skipped = recovery
        let clockForward = RecoveryClockReading(wall: now.addingTimeInterval(RecoveryPolicy.delay + 60), sinceBoot: 1010, bootSession: "b")
        let offer2 = registry.offerRecoveryPairing(now: now, using: &g)!
        XCTAssertEqual(registry.commitRecovery(pairingReply(offer2, key: phone(3)), now: now, verifier: v, recovery: &skipped, at: clockForward,
                                               saveRecovery: { _ in true }, saveRegistry: { _ in true }), .recoveryNotReady)

        // Done, but the recovery can't be recorded as used: no phone changes.
        var unrecorded = recovery
        let offer3 = registry.offerRecoveryPairing(now: now, using: &g)!
        XCTAssertEqual(registry.commitRecovery(pairingReply(offer3, key: phone(3)), now: now, verifier: v, recovery: &unrecorded, at: ready,
                                               saveRecovery: { _ in false }, saveRegistry: { _ in XCTFail(); return true }), .recoveryNotRecorded)
        XCTAssertEqual(unrecorded, recovery)
        XCTAssertEqual(registry.activePairings.count, 2)

        // Done: recorded first, then the phones replaced.
        let offer4 = registry.offerRecoveryPairing(now: now, using: &g)!
        let outcome = registry.commitRecovery(pairingReply(offer4, key: phone(3)), now: now, verifier: v, recovery: &recovery, at: ready,
                                              saveRecovery: { _ in order.append("recovery"); return true },
                                              saveRegistry: { _ in order.append("phones"); return true })
        XCTAssertEqual(outcome, .replaced(keyID: id(phone(3))))
        XCTAssertEqual(order, ["recovery", "phones"])
        XCTAssertEqual(registry.activePairings.map(\.keyID), [id(phone(3))])
        let c = registry.issue(.endTightenEarly, nonce: nonce(2), now: now)!
        XCTAssertEqual(registry.accept(reply(c, key: phone(1)), now: now, verifier: v), .failure(.revokedPhone))

        // The recovery is used: a second one can't replace again.
        let offer5 = registry.offerRecoveryPairing(now: now, using: &g)!
        XCTAssertEqual(registry.commitRecovery(pairingReply(offer5, key: phone(4)), now: now, verifier: v, recovery: &recovery, at: ready,
                                               saveRecovery: { _ in true }, saveRegistry: { _ in true }), .recoveryNotReady)
    }

    func testARecoveryWhosePhonesCantBeSavedChangesNothingStored() {
        var registry = paired()
        var g = SystemRandomNumberGenerator()
        var (recovery, ready) = recoveryReady()
        let offer = registry.offerRecoveryPairing(now: now, using: &g)!
        XCTAssertEqual(registry.commitRecovery(pairingReply(offer, key: phone(3)), now: now, verifier: v, recovery: &recovery, at: ready,
                                               saveRecovery: { _ in true }, saveRegistry: { _ in false }), .notSaved)
        // The offer is used up, so the same signed reply can't be tried again.
        XCTAssertNil(registry.pairingOffer)
        XCTAssertEqual(registry.commitRecovery(pairingReply(offer, key: phone(3)), now: now, verifier: v, recovery: &recovery, at: ready,
                                               saveRecovery: { _ in true }, saveRegistry: { _ in true }), .refused(.notAsked))
        XCTAssertEqual(registry.activePairings.map(\.keyID), [id(phone(1))])
    }

    func testALapsedRecoveryReplacesNothing() {
        var registry = paired()
        var g = SystemRandomNumberGenerator()
        var (recovery, _) = recoveryReady()
        // Past the window after the wait (72 h plus the 24 h ready window, plus a little).
        let lapsed = RecoveryClockReading(wall: now.addingTimeInterval(RecoveryPolicy.delay + RecoveryPolicy.readyWindow + 600),
                                          sinceBoot: 1000 + RecoveryPolicy.delay + RecoveryPolicy.readyWindow + 600, bootSession: "b")
        let offer = registry.offerRecoveryPairing(now: now, using: &g)!
        XCTAssertEqual(registry.commitRecovery(pairingReply(offer, key: phone(3)), now: now, verifier: v, recovery: &recovery, at: lapsed,
                                               saveRecovery: { _ in true }, saveRegistry: { _ in XCTFail(); return true }), .recoveryNotReady)
        XCTAssertEqual(registry.activePairings.map(\.keyID), [id(phone(1))])
    }

    // MARK: Storage (re-check points 3 and 4)

    func testABrokenStoredListMeansNoPhonesAndOneBadEntryDropsAlone() throws {
        XCTAssertTrue(PhoneKeyRegistry.load(nil, desktopID: desktop).pairings.isEmpty)
        XCTAssertTrue(PhoneKeyRegistry.load(Data("{not json".utf8), desktopID: desktop).pairings.isEmpty)
        XCTAssertTrue(PhoneKeyRegistry.load(Data(#"{"pairings":[]}"#.utf8), desktopID: desktop).pairings.isEmpty)
        // Another desktop's list isn't this one's.
        let stored = try PhoneKeyRegistry.encode(paired())
        XCTAssertEqual(PhoneKeyRegistry.load(stored, desktopID: desktop).activePairings.count, 1)
        XCTAssertTrue(PhoneKeyRegistry.load(stored, desktopID: String(repeating: "e", count: 32)).pairings.isEmpty)
        // A structurally broken entry beside a good one: the good one stays.
        let good = String(data: try PhoneKeyRegistry.encode(paired()), encoding: .utf8)!
        let mixed = good.replacingOccurrences(of: "\"pairings\":[", with: "\"pairings\":[{\"keyID\":7},")
        XCTAssertEqual(PhoneKeyRegistry.load(Data(mixed.utf8), desktopID: desktop).activePairings.count, 1)
        // A null entry, and pairings that aren't a list.
        let withNull = good.replacingOccurrences(of: "\"pairings\":[", with: "\"pairings\":[null,")
        XCTAssertEqual(PhoneKeyRegistry.load(Data(withNull.utf8), desktopID: desktop).activePairings.count, 1)
        let notList = Data("{\"desktopID\":\"\(desktop)\",\"pairings\":7}".utf8)
        XCTAssertTrue(PhoneKeyRegistry.load(notList, desktopID: desktop).pairings.isEmpty)
        // The same key ID twice: the last one stored stands (here, revoked).
        let one = PhoneKeyPairing(keyID: id(phone(1)), publicKey: phone(1), pairedAt: now)
        var revoked = one; revoked.revokedAt = now
        let twice = try PhoneKeyRegistry.encode(PhoneKeyRegistry(desktopID: desktop, pairings: [one, revoked]))
        XCTAssertTrue(PhoneKeyRegistry.load(twice, desktopID: desktop).activePairings.isEmpty)
    }

    func testTheStoredCapNeverDropsAnActivePhone() {
        var entries: [PhoneKeyPairing] = []
        // Eight active phones paired first, then 40 revoked entries after them.
        for n in 0..<8 { entries.append(PhoneKeyPairing(keyID: String(format: "%032d", n), publicKey: phone(UInt8(n)), pairedAt: now)) }
        for n in 100..<140 { entries.append(PhoneKeyPairing(keyID: String(format: "%032d", n), publicKey: phone(1), pairedAt: now, revokedAt: now)) }
        let registry = PhoneKeyRegistry(desktopID: desktop, pairings: entries)
        XCTAssertEqual(registry.activePairings.count, 8)
        XCTAssertEqual(registry.pairings.count, PhoneKeyRegistry.maxStored)
        // The revoked entries kept are the newest.
        XCTAssertEqual(registry.pairings.last?.keyID, String(format: "%032d", 139))
        // And through storage.
        let restored = PhoneKeyRegistry.load(try? PhoneKeyRegistry.encode(registry), desktopID: desktop)
        XCTAssertEqual(restored.activePairings.count, 8)
        // Revoking many over time never loses the active ones.
        var r = paired()
        for n in 2...60 {
            XCTAssertNotNil(r.pair(publicKey: phone(UInt8(n)), now: now, approval: .desktopKey(for: .addSpareKey), verifier: v))
            XCTAssertTrue(r.revoke(keyID: id(phone(UInt8(n))), now: now, approval: .desktopKey(for: .removeKey), desktopKeyStored: true))
        }
        XCTAssertEqual(r.activePairings.map(\.keyID), [id(phone(1))])
        XCTAssertLessThanOrEqualShim(r.pairings.count, PhoneKeyRegistry.maxStored)
    }

    private func XCTAssertLessThanOrEqualShim(_ a: Int, _ b: Int) { XCTAssertTrue(a <= b) }

    func testThePhoneAnswersAPairingOfferOnlyAfterItsOwnKeyRead() {
        let offer = PhoneKeyPairingOffer(desktopID: desktop, nonce: nonce(1), issuedAt: now)
        XCTAssertEqual(PhoneKeyApprover.checkPairing(offer.qrText, keyRead: .camera), .success(offer))
        XCTAssertEqual(PhoneKeyApprover.checkPairing(offer.qrText, keyRead: .openedLink), .failure(.keyNotRead))
        XCTAssertEqual(PhoneKeyApprover.checkPairing(offer.qrText, keyRead: nil), .failure(.keyNotRead))
        XCTAssertEqual(PhoneKeyApprover.checkPairing("junk", keyRead: .camera), .failure(.unreadable))
    }

    func testThePhoneSignsOnlyForAPairedDesktopAfterItsOwnKeyRead() {
        let c = PhoneKeyChallenge(desktopID: desktop, action: .endTightenEarly, nonce: nonce(1), issuedAt: now)
        XCTAssertEqual(PhoneKeyApprover.check(c.qrText, pairedDesktops: [desktop], keyRead: .nfcReader), .success(c))
        XCTAssertEqual(PhoneKeyApprover.check(c.qrText, pairedDesktops: [], keyRead: .nfcReader), .failure(.unknownDesktop))
        XCTAssertEqual(PhoneKeyApprover.check(c.qrText, pairedDesktops: [desktop], keyRead: nil), .failure(.keyNotRead))
        XCTAssertEqual(PhoneKeyApprover.check(c.qrText, pairedDesktops: [desktop], keyRead: .openedLink), .failure(.keyNotRead))
        XCTAssertEqual(PhoneKeyApprover.check("nope", pairedDesktops: [desktop], keyRead: .camera), .failure(.unreadable))
    }

    func testStorageKeepsPhonesNeverChallengesAndDropsMalformedEntries() throws {
        var registry = paired()
        _ = registry.issue(.endTightenEarly, nonce: nonce(1), now: now)
        let restored = try PhoneKeyRegistry.decode(PhoneKeyRegistry.encode(registry))
        XCTAssertEqual(restored.pairings, registry.pairings)
        XCTAssertTrue(restored.pending.isEmpty)
        let junk = Data(#"{"desktopID":"dd","pairings":[{"keyID":"XYZ","publicKey":"AQI=","pairedAt":"2026-11-20T00:00:00Z"}]}"#.utf8)
        let cleaned = try PhoneKeyRegistry.decode(junk)
        XCTAssertTrue(cleaned.pairings.isEmpty)
        var generator = SystemRandomNumberGenerator()
        let random = PhoneKeyText.randomID(using: &generator)
        XCTAssertTrue(PhoneKeyText.isHexID(random))
        XCTAssertEqual(random.count, 32)
    }
}
