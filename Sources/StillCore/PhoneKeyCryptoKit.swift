#if canImport(CryptoKit)
import Foundation
import CryptoKit

// Desktop parity, Mac step 6: the P-256 parts of the phone-as-key protocol (PhoneKey.swift) on Apple
// platforms. The phone keeps its private key in the Secure Enclave where there is one; the desktop
// only ever holds public keys.

/// Checks a reply's ECDSA P-256 signature (DER) with CryptoKit.
public struct CryptoKitPhoneKeyVerifier: PhoneKeySignatureVerifier {
    public init() {}
    public func verify(signature: Data, message: Data, publicKey: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
              let parsed = try? P256.Signing.ECDSASignature(derRepresentation: signature) else { return false }
        return key.isValidSignature(parsed, for: message)
    }

    /// Nil unless the bytes are a valid P-256 point (CryptoKit checks it's on the curve).
    public func keyID(for publicKey: Data) -> String? {
        guard (try? P256.Signing.PublicKey(x963Representation: publicKey)) != nil else { return nil }
        return PhoneKeyCrypto.keyID(publicKey: publicKey)
    }
}

public enum PhoneKeyCrypto {
    /// A phone key's ID: the first 16 bytes of the SHA-256 of its public key, as hex.
    public static func keyID(publicKey: Data) -> String {
        SHA256.hash(data: publicKey).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The phone's reply to a challenge, signed with its key.
    public static func reply(to challenge: PhoneKeyChallenge, signer: P256.Signing.PrivateKey) throws -> PhoneKeyReply {
        let id = keyID(publicKey: signer.publicKey.x963Representation)
        let signature = try signer.signature(for: challenge.message(keyID: id))
        return PhoneKeyReply(keyID: id, nonce: challenge.nonce, signature: signature.derRepresentation)
    }

    /// The phone's answer to a pairing offer: its public key, signed over the offer to show it holds it.
    public static func pairingReply(to offer: PhoneKeyPairingOffer, signer: P256.Signing.PrivateKey) throws -> PhoneKeyPairingReply {
        let publicKey = signer.publicKey.x963Representation
        let signature = try signer.signature(for: offer.message(keyID: keyID(publicKey: publicKey)))
        return PhoneKeyPairingReply(publicKey: publicKey, signature: signature.derRepresentation)
    }

    public static func pairingReply(to offer: PhoneKeyPairingOffer, enclaveSigner signer: SecureEnclave.P256.Signing.PrivateKey) throws -> PhoneKeyPairingReply {
        let publicKey = signer.publicKey.x963Representation
        let signature = try signer.signature(for: offer.message(keyID: keyID(publicKey: publicKey)))
        return PhoneKeyPairingReply(publicKey: publicKey, signature: signature.derRepresentation)
    }

    /// The same, with a Secure Enclave key (iPhone, and Macs with one).
    public static func reply(to challenge: PhoneKeyChallenge, enclaveSigner signer: SecureEnclave.P256.Signing.PrivateKey) throws -> PhoneKeyReply {
        let id = keyID(publicKey: signer.publicKey.x963Representation)
        let signature = try signer.signature(for: challenge.message(keyID: id))
        return PhoneKeyReply(keyID: id, nonce: challenge.nonce, signature: signature.derRepresentation)
    }
}
#endif
