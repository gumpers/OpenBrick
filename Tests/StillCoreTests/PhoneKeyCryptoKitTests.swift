#if canImport(CryptoKit)
import XCTest
import CryptoKit
@testable import StillCore

/// Desktop parity, Mac step 6: the real P-256 signature check (Apple platforms only).
final class PhoneKeyCryptoKitTests: XCTestCase {
    func testARealSignatureIsAcceptedOnceAndAnotherKeysIsRefused() throws {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        let phone = P256.Signing.PrivateKey(), other = P256.Signing.PrivateKey()
        let publicKey = phone.publicKey.x963Representation
        let keyID = PhoneKeyCrypto.keyID(publicKey: publicKey)
        var registry = PhoneKeyRegistry(desktopID: String(repeating: "d", count: 32))
        XCTAssertEqual(registry.pair(publicKey: publicKey, now: now, approval: .desktopKey(for: .addSpareKey), verifier: CryptoKitPhoneKeyVerifier()), keyID)
        // Not a point on the curve.
        XCTAssertNil(CryptoKitPhoneKeyVerifier().keyID(for: Data([0x04] + [UInt8](repeating: 0, count: 64))))
        let challenge = registry.issue(.loosenStrictHours, nonce: String(repeating: "1", count: 32), now: now)!
        let good = try PhoneKeyCrypto.reply(to: challenge, signer: phone)
        XCTAssertLessThanOrEqual(good.qrText.count, 200)
        // Another key's signature, presented under this phone's ID.
        let forged = try PhoneKeyCrypto.reply(to: challenge, signer: other)
        let wrong = PhoneKeyReply(keyID: keyID, nonce: challenge.nonce, signature: forged.signature)
        var copy = registry
        XCTAssertEqual(copy.accept(wrong.qrText, now: now, verifier: CryptoKitPhoneKeyVerifier()), .failure(.badSignature))
        XCTAssertEqual(registry.accept(good.qrText, now: now.addingTimeInterval(10), verifier: CryptoKitPhoneKeyVerifier()), .success(PhoneKeyApproved(action: .loosenStrictHours, keyID: keyID)))
        XCTAssertEqual(registry.accept(good.qrText, now: now.addingTimeInterval(11), verifier: CryptoKitPhoneKeyVerifier()), .failure(.notAsked))
    }
}
#endif
