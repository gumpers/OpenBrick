import Foundation

// Desktop parity, Mac step 6: the phone as
// the desktop's key, fully offline.
//
// 1. The desktop shows a challenge QR: its own ID, the action asked for, a one-time nonce and the
//    time, on its own clock.
// 2. The phone scans it, asks for the phone's own physical key (so the phone in your hand isn't the
//    key on its own), then shows a reply QR: the challenge signed with a P-256 key that never leaves
//    the phone (Secure Enclave), paired once.
// 3. The desktop's webcam reads the reply and checks it: a challenge it issued, not expired, not
//    used, from a paired phone that hasn't been revoked, and a good signature over exactly that
//    challenge. One reply approves one action, once.
//
// A lost phone: the desktop's own printed QR key (webcam) and the 72-hour recovery still work.
// Pairing a phone is adding a key and revoking one is removing a key, so both need a key read now
// (the desktop's key or another paired phone), and the last key can't go. A finished recovery
// replaces every paired phone with the new one, never an old key beside it (as `KeyCustody`).
//
// Storage: the paired phones are a key store like `PhysicalKeySet`, so the app keeps them in the
// Keychain, never in a file the person can edit (adding a public key there would be a working key).
// Waiting challenges live in memory only: a challenge lasts 2 minutes, and a saved copy could be
// put back to replay a reply.
//
// Foundation only (tested on Linux, scripts/test-portable-core.sh). The signature check is a
// protocol: CryptoKit on Apple platforms (`PhoneKeyCryptoKit.swift`), a fake in the Linux tests.

/// Checks an ECDSA P-256 signature (DER) over `message` with a public key (X9.63, 65 bytes), and
/// names a public key: its key ID, or nil when it isn't a valid point on the curve.
public protocol PhoneKeySignatureVerifier: Sendable {
    func verify(signature: Data, message: Data, publicKey: Data) -> Bool
    func keyID(for publicKey: Data) -> String?
}

public enum PhoneKeyText {
    public static let scheme = "openbrick-desk"

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func data(base64url text: String) -> Data? {
        guard !text.isEmpty, text.count <= 512,
              text.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" }) else { return nil }
        var value = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while value.count % 4 != 0 { value += "=" }
        return Data(base64Encoded: value)
    }

    /// Lower-case hex of 16 to 64 characters: desktop IDs, key IDs and nonces.
    static func isHexID(_ text: String) -> Bool {
        (16...64).contains(text.count) && text.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// 128 random bits as 32 hex characters.
    public static func randomID<G: RandomNumberGenerator>(using generator: inout G) -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }
}

/// What the desktop shows as a QR.
public struct PhoneKeyChallenge: Codable, Equatable, Sendable {
    /// How long a challenge can be answered, on the desktop's clock.
    public static let lifetime: TimeInterval = 120

    public var desktopID: String
    public var action: PhysicalUnlockAction
    public var nonce: String
    /// Whole seconds, so the QR and the signed message agree exactly.
    public var issuedAt: Date

    public init(desktopID: String, action: PhysicalUnlockAction, nonce: String, issuedAt: Date) {
        self.desktopID = desktopID
        self.action = action
        self.nonce = nonce
        self.issuedAt = Date(timeIntervalSince1970: issuedAt.timeIntervalSince1970.rounded(.down))
    }

    /// `openbrick-desk:c1:<desktop>:<action>:<nonce>:<unix seconds>`
    public var qrText: String {
        "\(PhoneKeyText.scheme):c1:\(desktopID):\(action.rawValue):\(nonce):\(Int(issuedAt.timeIntervalSince1970))"
    }

    public static func parse(_ text: String) -> PhoneKeyChallenge? {
        guard text.count <= 512 else { return nil }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 6, parts[0] == PhoneKeyText.scheme, parts[1] == "c1",
              PhoneKeyText.isHexID(parts[2]), let action = PhysicalUnlockAction(rawValue: parts[3]),
              PhoneKeyText.isHexID(parts[4]), let seconds = Int(parts[5]), seconds > 0 else { return nil }
        return PhoneKeyChallenge(desktopID: parts[2], action: action, nonce: parts[4], issuedAt: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    /// Exactly what the phone signs: every field of the challenge, and which phone key answers it.
    public func message(keyID: String) -> Data {
        Data("openbrick-desk-reply-v1\n\(qrText)\n\(keyID)".utf8)
    }

    /// Answerable from issue until `lifetime` later. A desktop clock moved back before the issue
    /// time makes it unanswerable rather than longer-lived.
    public func isOpen(at now: Date) -> Bool {
        now >= issuedAt.addingTimeInterval(-5) && now < issuedAt.addingTimeInterval(Self.lifetime)
    }
}

/// What the phone shows back as a QR.
public struct PhoneKeyReply: Equatable, Sendable {
    public var keyID: String
    public var nonce: String
    public var signature: Data

    public init(keyID: String, nonce: String, signature: Data) {
        self.keyID = keyID
        self.nonce = nonce
        self.signature = signature
    }

    /// `openbrick-desk:r1:<key>:<nonce>:<signature, base64url DER>`
    public var qrText: String { "\(PhoneKeyText.scheme):r1:\(keyID):\(nonce):\(PhoneKeyText.base64url(signature))" }

    public static func parse(_ text: String) -> PhoneKeyReply? {
        guard text.count <= 512 else { return nil }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, parts[0] == PhoneKeyText.scheme, parts[1] == "r1",
              PhoneKeyText.isHexID(parts[2]), PhoneKeyText.isHexID(parts[3]),
              let signature = PhoneKeyText.data(base64url: parts[4]), (8...80).contains(signature.count) else { return nil }
        return PhoneKeyReply(keyID: parts[2], nonce: parts[3], signature: signature)
    }
}

/// One phone paired with this desktop.
public struct PhoneKeyPairing: Codable, Equatable, Sendable {
    public var keyID: String
    /// X9.63 uncompressed P-256 public key (65 bytes).
    public var publicKey: Data
    public var pairedAt: Date
    public var revokedAt: Date?

    public init(keyID: String, publicKey: Data, pairedAt: Date, revokedAt: Date? = nil) {
        self.keyID = keyID
        self.publicKey = publicKey
        self.pairedAt = pairedAt
        self.revokedAt = revokedAt
    }

    public var isActive: Bool { revokedAt == nil }
}

/// Why the desktop refused a reply, in words the screen can show.
public enum PhoneKeyRefusal: String, Error, Equatable, Sendable {
    case unreadable, notAsked, expired, unknownPhone, revokedPhone, badSignature, notApproved, tooManyPhones
    public var words: String {
        switch self {
        case .unreadable: return "That isn’t an OpenBrick reply. Scan the code your phone shows."
        case .notAsked: return "That reply isn’t for a code this Mac is showing. Start again."
        case .expired: return "That code ran out. Start again and scan the new one."
        case .unknownPhone: return "That phone isn’t paired with this Mac."
        case .revokedPhone: return "That phone was removed from this Mac."
        case .badSignature: return "That reply didn’t check out, so nothing changed."
        case .notApproved: return "Pairing needs your key first, and a phone can only be paired once."
        case .tooManyPhones: return "This Mac already has \(PhoneKeyRegistry.maxPairings) phones. Remove one first."
        }
    }
}

/// How a pairing change was approved now. Each names the action it was given for, so an approval
/// for one change (ending a tighten, say) is never taken for another (adding or removing a phone).
///
/// Trust contract: the app builds `.desktopKey(for:)` only from the key prompt's answer
/// (`PhysicalUnlockGate` granted exactly that action, once, just now), and only `accept` makes the
/// `PhoneKeyApproved` inside `.pairedPhone`. The registry uses each approval once: a pairing
/// approval is bound to the one offer it opens (`offerPairing`), a removal to the one `revoke`.
public enum PhoneKeyApproval: Equatable, Sendable {
    /// The desktop's own key, read by OpenBrick with the webcam, for this action.
    case desktopKey(for: PhysicalUnlockAction)
    /// A paired phone answered a challenge (`accept`).
    case pairedPhone(PhoneKeyApproved)

    public var action: PhysicalUnlockAction {
        switch self {
        case .desktopKey(let action): return action
        case .pairedPhone(let approved): return approved.action
        }
    }
}

/// A reply the desktop accepted: the action it approves, and which phone approved it.
public struct PhoneKeyApproved: Equatable, Sendable {
    public var action: PhysicalUnlockAction
    public var keyID: String
    /// Only `accept` makes one in the app (internal), so a phone approval can't be made up.
    init(action: PhysicalUnlockAction, keyID: String) {
        self.action = action
        self.keyID = keyID
    }
}

/// The desktop's pairing offer, shown as a QR once the desktop's key was read for `.addSpareKey`.
public struct PhoneKeyPairingOffer: Equatable, Sendable {
    public var desktopID: String
    public var nonce: String
    public var issuedAt: Date

    public init(desktopID: String, nonce: String, issuedAt: Date) {
        self.desktopID = desktopID
        self.nonce = nonce
        self.issuedAt = Date(timeIntervalSince1970: issuedAt.timeIntervalSince1970.rounded(.down))
    }

    /// `openbrick-desk:p1:<desktop>:<nonce>:<unix seconds>`
    public var qrText: String { "\(PhoneKeyText.scheme):p1:\(desktopID):\(nonce):\(Int(issuedAt.timeIntervalSince1970))" }

    public static func parse(_ text: String) -> PhoneKeyPairingOffer? {
        guard text.count <= 512 else { return nil }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, parts[0] == PhoneKeyText.scheme, parts[1] == "p1",
              PhoneKeyText.isHexID(parts[2]), PhoneKeyText.isHexID(parts[3]), let seconds = Int(parts[4]), seconds > 0 else { return nil }
        return PhoneKeyPairingOffer(desktopID: parts[2], nonce: parts[3], issuedAt: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    /// What the phone signs to show it holds the key it's pairing.
    public func message(keyID: String) -> Data { Data("openbrick-desk-pair-v1\n\(qrText)\n\(keyID)".utf8) }

    public func isOpen(at now: Date) -> Bool {
        now >= issuedAt.addingTimeInterval(-5) && now < issuedAt.addingTimeInterval(PhoneKeyChallenge.lifetime)
    }
}

/// The phone's answer to a pairing offer: its public key, and a signature with it over the offer.
public struct PhoneKeyPairingReply: Equatable, Sendable {
    public var publicKey: Data
    public var signature: Data

    public init(publicKey: Data, signature: Data) {
        self.publicKey = publicKey
        self.signature = signature
    }

    /// `openbrick-desk:q1:<public key, base64url X9.63>:<signature, base64url DER>`
    public var qrText: String { "\(PhoneKeyText.scheme):q1:\(PhoneKeyText.base64url(publicKey)):\(PhoneKeyText.base64url(signature))" }

    public static func parse(_ text: String) -> PhoneKeyPairingReply? {
        guard text.count <= 512 else { return nil }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == PhoneKeyText.scheme, parts[1] == "q1",
              let key = PhoneKeyText.data(base64url: parts[2]), key.count == 65, key.first == 0x04,
              let signature = PhoneKeyText.data(base64url: parts[3]), (8...80).contains(signature.count) else { return nil }
        return PhoneKeyPairingReply(publicKey: key, signature: signature)
    }
}

/// How a recovery that replaces every phone went (`commitRecovery`), in the fail-closed order of
/// `PhysicalKeyRules.commit`.
public enum PhoneKeyRecoveryOutcome: Equatable, Sendable {
    case replaced(keyID: String)
    /// The 72-hour wait hasn't been credited in full at this reading (or recovery is off).
    case recoveryNotReady
    /// The finished recovery couldn't be recorded as used, so no phone was changed.
    case recoveryNotRecorded
    /// The new phone's reply didn't check out.
    case refused(PhoneKeyRefusal)
    /// Saving the phones failed; the stored ones are as before.
    case notSaved
}

/// The desktop's record: paired phones (a key store, kept in the Keychain) and, in memory only, the
/// challenges and pairing offer it's showing.
public struct PhoneKeyRegistry: Codable, Equatable, Sendable {
    /// At most this many challenges wait at once; the oldest goes.
    public static let maxPending = 4
    /// At most this many phones paired at once.
    public static let maxPairings = 8
    /// Stored entries, active and revoked. Active ones are always kept, then the newest revoked ones,
    /// so the cap can never drop a working phone.
    public static let maxStored = 32

    public var desktopID: String
    public private(set) var pairings: [PhoneKeyPairing]
    /// Never stored: see the note at the top of this file.
    public private(set) var pending: [PhoneKeyChallenge] = []
    public private(set) var pairingOffer: PhoneKeyPairingOffer?
    /// What the offer on screen is for: pairing under this approval, or a recovery. In memory only.
    public enum OfferPurpose: Equatable, Sendable { case pairing(PhoneKeyApproval), recovery }
    public private(set) var offerPurpose: OfferPurpose?

    private enum CodingKeys: String, CodingKey { case desktopID, pairings }

    public init(desktopID: String, pairings: [PhoneKeyPairing] = []) {
        self.desktopID = desktopID
        self.pairings = Self.compacted(pairings)
    }

    /// One stored entry that decodes, or nil when it's malformed, so one bad entry drops alone.
    private struct LossyPairing: Decodable {
        let value: PhoneKeyPairing?
        init(from decoder: Decoder) throws { value = try? PhoneKeyPairing(from: decoder) }
    }

    /// A stored registry: anything malformed is dropped, so a bad entry is never a key.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        desktopID = try c.decode(String.self, forKey: .desktopID)
        let stored = (try? c.decodeIfPresent([LossyPairing].self, forKey: .pairings)) ?? []
        let valid = stored.compactMap(\.value).filter { PhoneKeyText.isHexID($0.keyID) && $0.publicKey.count == 65 && $0.publicKey.first == 0x04 }
        // One entry per key ID: the last one stored stands.
        var lastIndex: [String: Int] = [:]
        for (index, entry) in valid.enumerated() { lastIndex[entry.keyID] = index }
        pairings = Self.compacted(valid.enumerated().filter { lastIndex[$0.element.keyID] == $0.offset }.map(\.element))
    }

    /// Every active phone is kept; the room left under `maxStored` goes to the most recently added
    /// revoked entries. Order is kept otherwise. (Only edited storage could hold more than
    /// `maxPairings` active phones; they're all kept, so nothing working is ever dropped.)
    static func compacted(_ pairings: [PhoneKeyPairing]) -> [PhoneKeyPairing] {
        let active = pairings.indices.filter { pairings[$0].isActive }
        let revoked = pairings.indices.filter { !pairings[$0].isActive }.suffix(max(0, maxStored - active.count))
        let keep = Set(active).union(revoked)
        return pairings.indices.filter(keep.contains).map { pairings[$0] }
    }

    /// The stored registry, or a fresh one. Missing or structurally broken bytes mean no phones are
    /// paired: that fails closed, since only a key read pairs one again.
    public static func load(_ data: Data?, desktopID: String) -> PhoneKeyRegistry {
        guard let data, let registry = try? decode(data), registry.desktopID == desktopID else { return PhoneKeyRegistry(desktopID: desktopID) }
        return registry
    }

    public var activePairings: [PhoneKeyPairing] { pairings.filter(\.isActive) }

    // MARK: Challenges

    /// Show a new challenge for this action, with a fresh random nonce.
    public mutating func issue<G: RandomNumberGenerator>(_ action: PhysicalUnlockAction, now: Date, using generator: inout G) -> PhoneKeyChallenge? {
        issue(action, nonce: PhoneKeyText.randomID(using: &generator), now: now)
    }

    /// Show a new challenge with this nonce (128-bit hex). Expired ones are dropped; at most
    /// `maxPending` wait. Nil for a malformed desktop ID or nonce.
    public mutating func issue(_ action: PhysicalUnlockAction, nonce: String, now: Date) -> PhoneKeyChallenge? {
        guard PhoneKeyText.isHexID(desktopID), PhoneKeyText.isHexID(nonce), nonce.count >= 32 else { return nil }
        let challenge = PhoneKeyChallenge(desktopID: desktopID, action: action, nonce: nonce, issuedAt: now)
        pending.removeAll { !$0.isOpen(at: now) || $0.nonce == nonce }
        pending.append(challenge)
        if pending.count > Self.maxPending { pending.removeFirst(pending.count - Self.maxPending) }
        return challenge
    }

    /// Check a reply. On success the challenge is used up, once only, and the action and the phone
    /// that approved it come back.
    public mutating func accept(_ replyText: String, now: Date, verifier: PhoneKeySignatureVerifier) -> Result<PhoneKeyApproved, PhoneKeyRefusal> {
        guard let reply = PhoneKeyReply.parse(replyText) else { return .failure(.unreadable) }
        guard let index = pending.firstIndex(where: { $0.nonce == reply.nonce }) else { return .failure(.notAsked) }
        let challenge = pending[index]
        guard challenge.isOpen(at: now) else {
            pending.remove(at: index)
            return .failure(.expired)
        }
        guard let pairing = pairings.last(where: { $0.keyID == reply.keyID }) else { return .failure(.unknownPhone) }
        guard pairing.isActive else { return .failure(.revokedPhone) }
        guard verifier.verify(signature: reply.signature, message: challenge.message(keyID: reply.keyID), publicKey: pairing.publicKey) else {
            // A wrong signature uses the challenge up too, so it can't be tried again and again.
            pending.remove(at: index)
            return .failure(.badSignature)
        }
        pending.remove(at: index)
        return .success(PhoneKeyApproved(action: challenge.action, keyID: reply.keyID))
    }

    // MARK: Pairing

    /// Show a pairing offer, opened by an approval for adding a key (the desktop's key for the first
    /// phone; the desktop's key or another active phone after that). The approval is used up with
    /// the offer: one key read, one offer, one phone, within 2 minutes. One offer at a time; a new
    /// one replaces the last. Nil when the approval doesn't allow pairing.
    public mutating func offerPairing<G: RandomNumberGenerator>(now: Date, approval: PhoneKeyApproval, using generator: inout G) -> Result<PhoneKeyPairingOffer, PhoneKeyRefusal> {
        guard PhoneKeyText.isHexID(desktopID) else { return .failure(.unreadable) }
        guard mayPair(approval) else { return .failure(.notApproved) }
        guard activePairings.count < Self.maxPairings else { return .failure(.tooManyPhones) }
        let offer = PhoneKeyPairingOffer(desktopID: desktopID, nonce: PhoneKeyText.randomID(using: &generator), issuedAt: now)
        pairingOffer = offer
        offerPurpose = .pairing(approval)
        return .success(offer)
    }

    /// Show an offer for the phone that replaces every paired phone after a finished recovery
    /// (`commitRecovery` checks the recovery). No key is asked for: that's what the wait stands in for.
    public mutating func offerRecoveryPairing<G: RandomNumberGenerator>(now: Date, using generator: inout G) -> PhoneKeyPairingOffer? {
        guard PhoneKeyText.isHexID(desktopID) else { return nil }
        let offer = PhoneKeyPairingOffer(desktopID: desktopID, nonce: PhoneKeyText.randomID(using: &generator), issuedAt: now)
        pairingOffer = offer
        offerPurpose = .recovery
        return offer
    }

    public mutating func cancelOffer() {
        pairingOffer = nil
        offerPurpose = nil
    }

    /// Read the phone's pairing reply: for the pairing offer on screen, still open, signed by the key
    /// it carries (so the phone holds it). Then pair it under the offer's approval. The offer and its
    /// approval are used up once a reply is read, whatever the outcome.
    public mutating func completePairing(_ replyText: String, now: Date, verifier: PhoneKeySignatureVerifier) -> Result<String, PhoneKeyRefusal> {
        guard let reply = PhoneKeyPairingReply.parse(replyText) else { return .failure(.unreadable) }
        guard let offer = pairingOffer, case .pairing(let approval)? = offerPurpose else { return .failure(.notAsked) }
        cancelOffer()
        guard offer.isOpen(at: now) else { return .failure(.expired) }
        guard let keyID = verifier.keyID(for: reply.publicKey),
              verifier.verify(signature: reply.signature, message: offer.message(keyID: keyID), publicKey: reply.publicKey) else {
            return .failure(.badSignature)
        }
        guard activePairings.count < Self.maxPairings else { return .failure(.tooManyPhones) }
        guard let paired = pair(publicKey: reply.publicKey, now: now, approval: approval, verifier: verifier) else { return .failure(.notApproved) }
        return .success(paired)
    }

    /// An approval that may open a pairing: for adding a key, from an active phone or the desktop's
    /// key, and the desktop's key for the first phone.
    private func mayPair(_ approval: PhoneKeyApproval) -> Bool {
        approval.action == .addSpareKey && approvalIsValid(approval)
            && !(activePairings.isEmpty && approval != .desktopKey(for: .addSpareKey))
    }

    /// Pairing a phone adds a key: an approval for `.addSpareKey`. The first phone needs the desktop's
    /// own key; later ones the desktop's key or another active paired phone. The key ID is worked out
    /// from the public key, which must be a valid P-256 point not already paired.
    /// Internal: the app pairs only through an offer and the phone's signed reply (`completePairing`).
    @discardableResult
    mutating func pair(publicKey: Data, now: Date, approval: PhoneKeyApproval?, verifier: PhoneKeySignatureVerifier) -> String? {
        guard let approval, mayPair(approval),
              let keyID = verifier.keyID(for: publicKey), PhoneKeyText.isHexID(keyID),
              !activePairings.contains(where: { $0.keyID == keyID || $0.publicKey == publicKey }),
              activePairings.count < Self.maxPairings else { return nil }
        pairings.removeAll { $0.keyID == keyID }
        pairings.append(PhoneKeyPairing(keyID: keyID, publicKey: publicKey, pairedAt: now))
        pairings = Self.compacted(pairings)
        return keyID
    }

    // MARK: Recovery

    /// After a finished 72-hour recovery, the new phone (its pairing reply, for the recovery offer on
    /// screen) replaces every paired phone at once, never beside an old one, so a lost phone stops
    /// working. It replaces phones only: the desktop's own printed keys are replaced by their own
    /// recovery (`PhysicalKeyRules`), and one finished wait completes one of the two, since
    /// `complete` closes it. The offer is used up once a reply is read, whatever the outcome; the
    /// phones change only on `.replaced`.
    /// In the order that fails closed (`PhysicalKeyRules.commit`): the reply is checked, the wait must
    /// be credited in full at this reading, the recovery is recorded as used, and only then are the
    /// phones changed and saved. `recovery` ends as what was stored; `self` changes only on success.
    public mutating func commitRecovery(_ replyText: String, now: Date, verifier: PhoneKeySignatureVerifier,
                                        recovery: inout KeyRecoveryState, at reading: RecoveryClockReading,
                                        saveRecovery: (KeyRecoveryState) -> Bool,
                                        saveRegistry: (PhoneKeyRegistry) -> Bool) -> PhoneKeyRecoveryOutcome {
        guard let reply = PhoneKeyPairingReply.parse(replyText) else { return .refused(.unreadable) }
        guard let offer = pairingOffer, offerPurpose == .recovery else { return .refused(.notAsked) }
        cancelOffer()
        guard offer.isOpen(at: now) else { return .refused(.expired) }
        guard let keyID = verifier.keyID(for: reply.publicKey), PhoneKeyText.isHexID(keyID),
              verifier.verify(signature: reply.signature, message: offer.message(keyID: keyID), publicKey: reply.publicKey) else {
            return .refused(.badSignature)
        }
        var working = recovery
        guard working.complete(at: reading) else {
            if working != recovery, saveRecovery(working) { recovery = working }
            return .recoveryNotReady
        }
        guard saveRecovery(working) else { return .recoveryNotRecorded }
        recovery = working
        var updated = self
        updated.pending.removeAll()
        for index in updated.pairings.indices where updated.pairings[index].isActive { updated.pairings[index].revokedAt = now }
        updated.pairings.removeAll { $0.keyID == keyID }
        updated.pairings.append(PhoneKeyPairing(keyID: keyID, publicKey: reply.publicKey, pairedAt: now))
        updated.pairings = Self.compacted(updated.pairings)
        guard saveRegistry(updated) else { return .notSaved }
        self = updated
        return .replaced(keyID: keyID)
    }

    // MARK: Revoking

    /// Revoking a phone removes a key: an approval for `.removeKey`, from the desktop's key or another
    /// active phone (it might be the stolen one, so never itself). The last key can't go: with no
    /// desktop key stored, the only paired phone stays.
    public mutating func revoke(keyID: String, now: Date, approval: PhoneKeyApproval?, desktopKeyStored: Bool) -> Bool {
        guard let approval, approval.action == .removeKey, approvalIsValid(approval),
              let index = pairings.lastIndex(where: { $0.keyID == keyID && $0.isActive }) else { return false }
        if case .pairedPhone(let approver) = approval, approver.keyID == keyID { return false }
        guard desktopKeyStored || activePairings.count > 1 else { return false }
        pairings[index].revokedAt = now
        pending.removeAll()
        pairings = Self.compacted(pairings)
        return true
    }

    /// A paired phone may approve only while it's active.
    private func approvalIsValid(_ approval: PhoneKeyApproval) -> Bool {
        switch approval {
        case .desktopKey: return true
        case .pairedPhone(let approved): return activePairings.contains { $0.keyID == approved.keyID }
        }
    }

    // MARK: Storage (the Keychain item's bytes)

    public static func encode(_ registry: PhoneKeyRegistry) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(registry)
    }

    public static func decode(_ data: Data) throws -> PhoneKeyRegistry {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PhoneKeyRegistry.self, from: data)
    }
}

/// The phone's side: whether it may sign a challenge it scanned.
public enum PhoneKeyApprover {
    public enum Refusal: String, Error, Equatable, Sendable {
        case unreadable, unknownDesktop, keyNotRead
    }

    /// The phone signs only for a desktop it paired with, and only after OpenBrick itself read the
    /// phone's own key for this request (never an opened link). Expiry is the desktop's to judge:
    /// the two clocks may differ.
    public static func check(_ challengeText: String, pairedDesktops: Set<String>, keyRead: PhysicalKeyRead?) -> Result<PhoneKeyChallenge, Refusal> {
        guard let challenge = PhoneKeyChallenge.parse(challengeText) else { return .failure(.unreadable) }
        guard pairedDesktops.contains(challenge.desktopID) else { return .failure(.unknownDesktop) }
        guard let keyRead, keyRead.isOpenBricksOwn else { return .failure(.keyNotRead) }
        return .success(challenge)
    }

    /// The phone answers a pairing offer only after OpenBrick itself read the phone's own key, so a
    /// phone left unlocked on a desk can't be paired to someone else's Mac.
    public static func checkPairing(_ offerText: String, keyRead: PhysicalKeyRead?) -> Result<PhoneKeyPairingOffer, Refusal> {
        guard let offer = PhoneKeyPairingOffer.parse(offerText) else { return .failure(.unreadable) }
        guard let keyRead, keyRead.isOpenBricksOwn else { return .failure(.keyNotRead) }
        return .success(offer)
    }
}
