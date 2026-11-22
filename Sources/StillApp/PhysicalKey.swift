import Foundation
import SwiftUI
import StillCore
#if canImport(Security)
import Security
#endif
#if os(iOS) && canImport(CoreNFC)
import CoreNFC
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if os(iOS) && canImport(UIKit)
import UIKit
#elseif os(macOS) && canImport(AppKit)
import AppKit
#endif

/// Local Keychain-backed secret storage. Errors are distinguished from an absent key so a
/// Keychain failure cannot silently turn rotation into an unrestricted first pairing.
/// The primary key keeps the original account, so an existing single-key install reads as one
/// primary key and no spare (PhysicalKeySet).
@MainActor final class PhysicalKeyStore {
    private let service = Bundle.main.bundleIdentifier ?? "dev.openbrick.still"
    private static let keyAccounts: [PhysicalKeySlot: String] = [.primary: "physical-unlock-token", .spare: "physical-unlock-token.spare"]
    private let recoveryAccount = "physical-key-recovery"
    enum ReadResult { case absent, value(Data), unavailable }
    enum KeysResult { case value(PhysicalKeySet), unavailable }
    enum RecoveryResult { case value(KeyRecoveryState), unavailable }

    func readKeys() -> KeysResult {
        var tokens: [PhysicalKeySlot: String] = [:]
        for slot in PhysicalKeySlot.allCases {
            switch read(account: Self.keyAccounts[slot]!) {
            case .absent: break
            case let .value(data):
                guard let token = String(data: data, encoding: .utf8) else { return .unavailable }
                tokens[slot] = token
            case .unavailable: return .unavailable
            }
        }
        return .value(PhysicalKeySet(primary: tokens[.primary], spare: tokens[.spare]))
    }

    /// Writes the key set. Normally the primary goes first, then the spare (or its removal), so a
    /// failure part way leaves keys the person already held. With `revokingFirst` (a new key that
    /// replaces every old one) the spare is removed before the primary is overwritten, so a failure
    /// part way never leaves an old spare working beside the new key. Either way it's reported.
    func write(_ keys: PhysicalKeySet, revokingFirst: Bool = false) -> Bool {
        guard let primary = keys.primary else { return false }
        if revokingFirst {
            guard keys.spare == nil, delete(account: Self.keyAccounts[.spare]!) else { return false }
            return save(Data(primary.utf8), account: Self.keyAccounts[.primary]!)
        }
        guard save(Data(primary.utf8), account: Self.keyAccounts[.primary]!) else { return false }
        if let spare = keys.spare { return save(Data(spare.utf8), account: Self.keyAccounts[.spare]!) }
        return delete(account: Self.keyAccounts[.spare]!)
    }

    /// Recovery state lives in the Keychain too (this device only), so it survives app kill and
    /// reboot. A state that can't be decoded reads as the default, which is off: the tight side.
    func readRecovery() -> RecoveryResult {
        switch read(account: recoveryAccount) {
        case .absent: return .value(KeyRecoveryState())
        case let .value(data): return .value((try? JSONDecoder().decode(KeyRecoveryState.self, from: data)) ?? KeyRecoveryState())
        case .unavailable: return .unavailable
        }
    }

    func saveRecovery(_ state: KeyRecoveryState) -> Bool {
        guard let data = try? JSONEncoder().encode(state) else { return false }
        return save(data, account: recoveryAccount)
    }

    private func read(account: String) -> ReadResult {
        #if canImport(Security)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrService as String: service,
                                     kSecAttrAccount as String: account,
                                     kSecReturnData as String: true]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return .absent }
        guard status == errSecSuccess, let data = result as? Data else { return .unavailable }
        return .value(data)
        #else
        return .unavailable
        #endif
    }

    private func save(_ data: Data, account: String) -> Bool {
        #if canImport(Security)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrService as String: service,
                                     kSecAttrAccount as String: account]
        let attributes: [String: Any] = [kSecValueData as String: data,
                                          kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query; attributes.forEach { item[$0.key] = $0.value }
            return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
        #else
        return false
        #endif
    }

    private func delete(account: String) -> Bool {
        #if canImport(Security)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrService as String: service,
                                     kSecAttrAccount as String: account]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
        #else
        return false
        #endif
    }
}

/// A random value kept in a file excluded from backups, matched against the recovery wait
/// (KeyRecoveryState.checkAnchor). Restoring a backup brings the Keychain state back without it.
enum RecoveryAnchor {
    private static var url: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("OpenBrick", isDirectory: true).appendingPathComponent("key-recovery-anchor")
    }

    static func read() -> String? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String) -> Bool {
        guard var url else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(value.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            return read() == value
        } catch {
            return false
        }
    }
}

/// Wall time plus a continuous clock that counts sleep and resets at boot, for KeyRecoveryState.
enum RecoveryClock {
    static func now() -> RecoveryClockReading {
        RecoveryClockReading(wall: Date(), sinceBoot: Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000,
                             bootSession: bootSession)
    }

    /// kern.bootsessionuuid changes at every boot. When it can't be read, KeyRecoveryState treats an
    /// unchanged continuous clock as the same boot, which can only make the wait longer.
    private static let bootSession: String? = {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        let value = String(cString: buffer)
        return value.isEmpty ? nil : value
    }()
}

@MainActor final class PhysicalUnlockCoordinator: ObservableObject {
    /// What the coordinator says while it waits for a key. The prompts leave it out, since their own
    /// words already ask for the key.
    static let waitingMessage: String = {
        #if os(macOS)
        return "Scan the printed QR with this Mac’s camera."
        #else
        return "Read your key here, with its NFC tag or its QR."
        #endif
    }()
    /// A key link opened from another app while a key is awaited. It never counts, so a copy of the link isn't a key.
    static let linkRefusedMessage = "A link opened outside OpenBrick doesn’t count. Read your key here."
    /// A key link opened from another app while nothing is waiting for a key.
    static let linkRefusedIdleMessage = "A link opened outside OpenBrick doesn’t count, and nothing is waiting for a key."
    @Published private(set) var configured = false
    @Published private(set) var hasSpare = false
    /// Whether the spare is a photo key (docs/PHOTO-KEY.md). Then "keep only the spare" is refused:
    /// a photo key exists in test builds only, so as the only key it would lock its owner out of a
    /// Release or Crossed build of this app.
    @Published private(set) var spareIsPhotoKey = false
    /// The spare is known to be a photo key (for its label). `spareIsPhotoKey` is also true when
    /// OpenBrick can't tell.
    @Published private(set) var spareKnownPhotoKey = false
    @Published private(set) var isAwaitingKey = false
    @Published private(set) var isVerifyingPairing = false
    @Published private(set) var pairingURL: URL?
    @Published private(set) var recovery = KeyRecoveryState()
    @Published var message: String?
    private let store = PhysicalKeyStore()
    private var pending: CheckedContinuation<PhysicalUnlockAction?, Never>?
    private var pairingVerification: CheckedContinuation<Bool, Never>?
    private var pendingPairing: PendingKeyPairing?
    private var approvalTimeout: Task<Void, Never>?
    private var pairingTimeout: Task<Void, Never>?
    private var gate = PhysicalUnlockGate()
    /// What the key protects right now. AppModel sets this; until then everything counts as protected.
    var protectionNow: @MainActor () -> KeyProtectedState = { .assumeProtected }

    /// Delayed recovery is offered on iPhone only. There the lock-down can require automatic date and
    /// time; a Mac administrator can set the clock and edit the login keychain.
    static var recoveryAvailable: Bool {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }

    init() {
        if case let .value(keys) = store.readKeys() { publish(keys) }
        if case let .value(state) = store.readRecovery() { recovery = state }
    }
    var pairingPending: Bool { pendingPairing != nil }

    /// Whether a token is a paired key, from one read of the key set, or nil when the key set can't
    /// be read. The photo key (PhotoKeyVault) uses it to forget photo keys whose token is no longer
    /// paired, and must forget nothing when it can't tell; it never reveals a token.
    func pairedTokenCheck() -> ((String) -> Bool)? {
        guard case let .value(keys) = store.readKeys() else { return nil }
        return { keys.slot(matching: $0) != nil }
    }
    var pairingPurpose: KeyPairingPurpose? { pendingPairing?.purpose }

    private func publish(_ keys: PhysicalKeySet) {
        configured = keys.isPaired
        hasSpare = keys.hasSpare
        let kind = Self.spareIsPhotoKey(in: keys)
        spareIsPhotoKey = kind != false
        spareKnownPhotoKey = kind == true
    }

    /// Whether a stored photo key holds the spare's token: nil when the photo keys can't be read,
    /// which the refusal below treats as a photo key (fail closed). Photo keys are only ever made
    /// on iOS and iPadOS (PhotoKeyScreens, PhotoKeyCamera), so anywhere else the answer is no; the
    /// Mac's file-based Keychain can't even run the photo store's query.
    private static func spareIsPhotoKey(in keys: PhysicalKeySet) -> Bool? {
        guard keys.hasSpare else { return false }
        #if os(iOS)
        guard let photoKeys = PhotoKeyVault.stored() else { return nil }
        return photoKeys.contains { keys.slot(matching: $0.token) == .spare }
        #else
        return false
        #endif
    }

    /// Reads again whether the spare is a photo key, for the key screens as they appear: a photo
    /// store that couldn't be read at launch shouldn't hide "keep only the spare" all session.
    func refreshPhotoSpare() {
        guard case let .value(keys) = store.readKeys() else { return }
        publish(keys)
    }

    /// Refuses removing the main key while the spare is, or may be, a photo key, and says why.
    private func refusesPhotoSpareRemoval(_ keys: PhysicalKeySet) -> Bool {
        switch Self.spareIsPhotoKey(in: keys) {
        case false?: return false
        case true?: message = "Your spare is a photo key, which only test builds can use, so it can’t be your only key. Remove the spare instead, or replace the main key."
        case nil: message = "OpenBrick can’t read its photo keys just now, so it can’t tell whether your spare is one. Try again later, or remove the spare instead."
        }
        return true
    }

    /// Arms exactly one action. A later URL is rejected when no action is waiting.
    func request(_ action: PhysicalUnlockAction) async -> Bool { await approval(for: action) == action }

    /// Like `request`, but returns the action the key approved (nil when it wasn't), so a caller
    /// can hand that proof to a model that checks it.
    func approval(for action: PhysicalUnlockAction) async -> PhysicalUnlockAction? {
        guard pendingPairing == nil else { message = "Finish or cancel pairing first."; return nil }
        guard case let .value(keys) = store.readKeys(), keys.isPaired else { message = "No paired key was found. Check Keychain access, or make a key first."; return nil }
        guard gate.begin(action, paired: true) else { message = "OpenBrick is already waiting for your key."; return nil }
        isAwaitingKey = true
        message = Self.waitingMessage
        approvalTimeout?.cancel()
        approvalTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.cancelApproval() }
        }
        let approved = await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in pending = continuation }
        }, onCancel: { [weak self] in
            Task { @MainActor in self?.cancelPending() }
        })
        if approved != nil { LookBackStore.update { $0.record(.keyUse) } }
        return approved
    }

    /// A key reading. `source` says where it came from: only OpenBrick's own NFC reader or camera
    /// counts (`PhysicalKeyRead`). A link opened from another app, a copy of the tag's link kept in
    /// Notes for example, approves nothing and checks no new key.
    func handle(url: URL, from source: PhysicalKeyRead) {
        guard let token = PhysicalUnlockURL.token(from: url) else {
            message = "That isn’t an OpenBrick key."
            return
        }
        // Checked before anything else, including a new key's check, and the waiting action stays armed.
        guard source.isOpenBricksOwn else {
            message = (isAwaitingKey || pendingPairing != nil) ? Self.linkRefusedMessage : Self.linkRefusedIdleMessage
            return
        }
        if let pendingPairing {
            guard PhysicalUnlockVerifier(token: pendingPairing.token).verifies(token), let verification = pairingVerification else {
                message = "That isn’t the new key."
                return
            }
            finishPairing(pendingPairing, scanned: token, from: source, verification: verification)
            return
        }
        guard case let .value(keys) = store.readKeys(),
              let approved = gate.accept(url: url, keys: keys, from: source),
              let pending else { message = "That key isn’t paired with OpenBrick, or nothing is waiting for it."; return }
        self.pending = nil
        approvalTimeout?.cancel(); approvalTimeout = nil
        isAwaitingKey = false
        message = "Key accepted."
        pending.resume(returning: approved)
    }

    /// The new key's copy was read back. The rules are checked again against what's stored now and
    /// what's protected now, and a recovery pairing completes the wait in the same step
    /// (PhysicalKeyRules.finish). For recovery, the completed wait is saved before any key changes,
    /// so a failure costs a new wait rather than leaving the wait open.
    private func finishPairing(_ pairing: PendingKeyPairing, scanned: String, from source: PhysicalKeyRead, verification: CheckedContinuation<Bool, Never>) {
        guard case let .value(keys) = store.readKeys(), var state = loadRecovery() else {
            message = "The Keychain isn’t available, so OpenBrick can’t save the new key. Your old key still works."
            return
        }
        let outcome = PhysicalKeyRules.commit(pairing, scanned: scanned, from: source, keys: keys, protection: protectionNow(), recovery: &state,
                                              at: RecoveryClock.now(), saveRecovery: { self.store.saveRecovery($0) },
                                              writeKeys: { self.store.write($0, revokingFirst: $1) })
        recovery = state
        switch outcome {
        case .refused(.openedLink):
            // Never reached while handle(url:from:) refuses opened links first; if it is, the new key
            // stays waiting for a real read instead of being cancelled.
            message = Self.linkRefusedMessage
        case let .refused(refusal):
            endPairing(message: Self.text(for: refusal), verified: false, verification: verification)
        case .recoveryNotRecorded:
            endPairing(message: "OpenBrick couldn’t record the finished wait, so the new key wasn’t saved. Your old keys still work.",
                       verified: false, verification: verification)
        case .keysNotSaved:
            if case let .value(now) = store.readKeys() { publish(now) }
            if pairing.purpose == .recovery { KeyRecoveryNotifications.clear() }
            let replacesAll = pairing.purpose == .recovery || pairing.purpose == .startOver
            endPairing(message: replacesAll
                       ? "OpenBrick couldn’t save the new key in the Keychain. Check which key still works before you rely on one."
                       : "OpenBrick couldn’t save the new key in the Keychain. Your old key still works.",
                       verified: false, verification: verification)
        case let .paired(updated):
            if pairing.purpose == .recovery { KeyRecoveryNotifications.clear() }
            publish(updated)
            let done: String
            switch pairing.purpose {
            case .addSpare: done = "Your spare key is paired. Either key works."
            case .replacePrimary: done = updated.hasSpare ? "Your new key is paired. Your spare still works." : "Your new key is paired."
            case .recovery, .startOver: done = "Your new key is paired. Your old keys no longer work."
            case .first: done = "Your new key is paired."
            }
            endPairing(message: done, verified: true, verification: verification)
        }
    }

    /// The stored recovery state, checked against this installation's anchor (RecoveryAnchor). A
    /// mismatch restarts the wait, and that is saved before anything uses the state. nil when the
    /// Keychain or the anchor can't be read or written.
    private func loadRecovery() -> KeyRecoveryState? {
        guard case var .value(state) = store.readRecovery() else { return nil }
        guard state.countdown != nil else { return state }
        let replacement = PhysicalUnlockToken.generate()
        let reading = RecoveryClock.now()
        var restarted = state
        guard restarted.checkAnchor(RecoveryAnchor.read(), replacement: replacement, at: reading) else { return state }
        guard RecoveryAnchor.write(replacement), store.saveRecovery(restarted) else { return nil }
        state = restarted
        recovery = state
        return state
    }

    private func endPairing(message text: String, verified: Bool, verification: CheckedContinuation<Bool, Never>) {
        pendingPairing = nil
        pairingVerification = nil
        pairingTimeout?.cancel(); pairingTimeout = nil
        isVerifyingPairing = false
        if !verified { pairingURL = nil }
        message = text
        verification.resume(returning: verified)
    }

    static func text(for refusal: KeyRuleRefusal) -> String {
        switch refusal {
        case .alreadyPaired: return "A key is already paired. Replacing it needs your key."
        case .notPaired: return "No key is paired yet. Make one first."
        case .needsKey: return "That needs your key."
        case .spareAlreadyPaired: return "There are already 2 keys. Remove one with your key first."
        case .stillProtected: return "Protection is on, so a new key needs your current key."
        case .recoveryNotReady: return "The wait isn’t over, so a new key can’t be paired yet."
        case .lastKey: return "That’s your only key, so it can’t be removed."
        case .noKeyInSlot: return "There’s no key there to remove."
        case .notTheNewKey: return "That isn’t the new key."
        case .openedLink: return Self.linkRefusedMessage
        }
    }

    /// Make a new key. While anything is protected, the current key must unlock this first; once
    /// nothing is (see KeyProtectedState), a lost key doesn't block starting again. Callers that can't
    /// tell pass nothing and get the safe default.
    func beginPairing(protection: KeyProtectedState = .assumeProtected) async {
        guard pendingPairing == nil, !isAwaitingKey else {
            message = "OpenBrick is already waiting to check the new key."
            return
        }
        guard case let .value(keys) = store.readKeys() else {
            message = "The Keychain isn’t available, so OpenBrick can’t make or replace a key."
            return
        }
        if !keys.isPaired {
            start(.first, approval: nil, protection: protection)
        } else if protection.newKeyNeedsCurrentKey(keyStored: true) {
            guard let approval = await approval(for: .rotateKey) else { return }
            start(.replacePrimary, approval: approval, protection: protection)
        } else {
            start(.startOver, approval: nil, protection: protection)
        }
    }

    /// Pair a second key. Needs a key you already have.
    func beginSparePairing() async {
        guard pendingPairing == nil else { message = "OpenBrick is already waiting to check the new key."; return }
        guard case let .value(keys) = store.readKeys() else { message = "The Keychain isn’t available, so OpenBrick can’t add a key."; return }
        if let refusal = PhysicalKeyRules.refusal(toBegin: .addSpare, keys: keys, approval: .addSpareKey, protection: .assumeProtected, recoveryReady: false) {
            message = Self.text(for: refusal)
            return
        }
        guard let approval = await approval(for: .addSpareKey) else { return }
        start(.addSpare, approval: approval, protection: .assumeProtected)
    }

    /// Remove one of two keys. Needs a key, and the last key stays.
    func removeKey(_ slot: PhysicalKeySlot) async {
        guard case let .value(before) = store.readKeys() else { message = "The Keychain isn’t available, so OpenBrick can’t remove a key."; return }
        if slot == .primary, refusesPhotoSpareRemoval(before) { return }
        if case let .failure(refusal) = PhysicalKeyRules.remove(slot, from: before, approval: .removeKey) {
            message = Self.text(for: refusal)
            return
        }
        guard let approval = await approval(for: .removeKey) else { return }
        guard case let .value(keys) = store.readKeys() else { message = "The Keychain isn’t available, so OpenBrick can’t remove a key."; return }
        // Checked again after the key was read: the spare may have changed while OpenBrick waited.
        if slot == .primary, refusesPhotoSpareRemoval(keys) { return }
        switch PhysicalKeyRules.remove(slot, from: keys, approval: approval) {
        case let .failure(refusal): message = Self.text(for: refusal)
        case let .success(updated):
            guard store.write(updated) else { message = "OpenBrick couldn’t update the Keychain. Both keys may still work."; return }
            publish(updated)
            message = slot == .spare ? "The spare key is removed. Your main key still works." : "The main key is removed. Your spare is now your only key."
        }
    }

    /// After a full recovery wait, pair a key that replaces every old key. No key is asked for; the
    /// wait is the gate, and it is checked again when the copy is read back.
    func beginRecoveryPairing() {
        guard Self.recoveryAvailable else { return }
        guard pendingPairing == nil, !isAwaitingKey else { message = "Finish or cancel what OpenBrick is waiting for first."; return }
        refreshRecovery()
        start(.recovery, approval: nil, protection: .assumeProtected)
    }

    private func start(_ purpose: KeyPairingPurpose, approval: PhysicalUnlockAction?, protection: KeyProtectedState) {
        // Checked again here: an approval was awaited on the way, and another flow may have started.
        guard pendingPairing == nil, !isAwaitingKey else { message = "Finish or cancel what OpenBrick is waiting for first."; return }
        guard case let .value(keys) = store.readKeys() else {
            message = "The Keychain isn’t available, so OpenBrick can’t make or replace a key."
            return
        }
        let ready: Bool
        if purpose == .recovery {
            guard let state = loadRecovery() else { message = "OpenBrick can’t read the recovery wait right now."; return }
            ready = state.isReady(at: RecoveryClock.now())
        } else {
            ready = false
        }
        switch PhysicalKeyRules.begin(purpose, keys: keys, approval: approval, protection: protection, recoveryReady: ready,
                                      newToken: PhysicalUnlockToken.generate()) {
        case let .failure(refusal):
            message = Self.text(for: refusal)
        case let .success(pairing):
            pendingPairing = pairing
            pairingURL = PhysicalUnlockURL.makeURL(token: pairing.token)
            message = purpose == .recovery || purpose == .startOver
                ? "Print the new key or write it to a tag, then scan it once to check the copy. Your old keys stop working then."
                : "Print the new key or write it to a tag, then scan it once to check the copy. Your old key works until then."
            pairingTimeout?.cancel()
            pairingTimeout = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { self?.cancelPairing() }
            }
        }
    }

    // MARK: Delayed recovery

    /// On and off both need no key: on loosens nothing until a full wait has run, and off tightens.
    func setRecoveryEnabled(_ on: Bool) {
        guard Self.recoveryAvailable || !on else { return }
        guard updateRecovery({ $0.setEnabled(on, at: RecoveryClock.now()) }) != nil else { return }
        if !on { KeyRecoveryNotifications.clear() }
    }

    /// Starts the wait. Protection stays on throughout.
    func requestRecovery() async {
        guard Self.recoveryAvailable else { return }
        let reading = RecoveryClock.now()
        // The anchor goes where backups don't reach before the state that names it is saved.
        let anchor = PhysicalUnlockToken.generate()
        guard RecoveryAnchor.write(anchor) else { message = "OpenBrick couldn’t start the wait. Nothing changed."; return }
        guard let started = updateRecovery({ $0.request(at: reading, anchor: anchor) }), started else { return }
        await KeyRecoveryNotifications.schedule(KeyRecoveryNotice.scheduled(for: recovery, at: reading), announceStart: true,
                                                stillWaiting: { [weak self] in self?.recovery.countdown != nil })
    }

    /// Cancels the wait at any time, without a key.
    func cancelRecovery() {
        guard updateRecovery({ $0.cancel(at: RecoveryClock.now()) }) != nil else { return }
        KeyRecoveryNotifications.clear()
    }

    /// Credit the time since the last look, and keep the notices in step with the estimated end.
    func refreshRecovery() {
        let reading = RecoveryClock.now()
        let before = recovery
        guard updateRecovery({ $0.observe(reading) }) != nil, recovery.countdown != nil || before.countdown != nil else { return }
        let notices = KeyRecoveryNotice.scheduled(for: recovery, at: reading)
        Task { [weak self] in
            await KeyRecoveryNotifications.schedule(notices, announceStart: false, stillWaiting: { self?.recovery.countdown != nil })
        }
    }

    @discardableResult
    private func updateRecovery<T>(_ change: (inout KeyRecoveryState) -> T) -> T? {
        guard var state = loadRecovery() else {
            message = "OpenBrick can’t read the recovery setting right now. Unlock your phone and try again."
            return nil
        }
        let stored = state
        let result = change(&state)
        guard state == stored || store.saveRecovery(state) else {
            message = "OpenBrick couldn’t save the recovery setting. Nothing changed."
            return nil
        }
        recovery = state
        return result
    }

    /// Waits for the new key's copy to be read back. Returns whether the new key was saved.
    @discardableResult
    func verifyPairing() async -> Bool {
        guard pendingPairing != nil, pairingVerification == nil else { return false }
        isVerifyingPairing = true
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in pairingVerification = continuation }
        }, onCancel: { [weak self] in
            Task { @MainActor in self?.cancelPending() }
        })
    }

    func finishPairingDisplay() {
        if pendingPairing != nil { cancelPending() }
        pairingURL = nil
    }

    func cancelPending() {
        if pendingPairing != nil { cancelPairing() } else { cancelApproval() }
    }

    private func cancelPairing() {
        guard pendingPairing != nil else { return }
        let verification = pairingVerification
        pairingVerification = nil
        pendingPairing = nil
        pairingURL = nil
        pairingTimeout?.cancel(); pairingTimeout = nil
        isVerifyingPairing = false
        message = "Cancelled. Your previous key still works."
        verification?.resume(returning: false)
    }

    private func cancelApproval() {
        gate.cancel()
        approvalTimeout?.cancel(); approvalTimeout = nil
        isAwaitingKey = false
        guard let pending else { return }
        self.pending = nil
        message = "Cancelled."
        pending.resume(returning: nil)
    }
}

#if os(iOS) && canImport(CoreNFC)
final class NFCKeyWriter: NSObject, ObservableObject, NFCNDEFReaderSessionDelegate {
    @Published var message = ""
    private var session: NFCNDEFReaderSession?
    private var url: URL?
    private var written = false

    func write(url: URL) {
        self.url = url
        written = false
        message = "Hold the NFC tag near the top of your phone."
        let session = NFCNDEFReaderSession(delegate: self, queue: nil, invalidateAfterFirstRead: false)
        session.alertMessage = message
        self.session = session
        session.begin()
    }

    func readerSession(_ session: NFCNDEFReaderSession, didInvalidateWithError error: Error) {
        Task { @MainActor in self.message = self.written ? "The key is on the tag." : "The tag wasn’t written. Try again." }
    }

    func readerSession(_ session: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {}

    func readerSession(_ session: NFCNDEFReaderSession, didDetect tags: [NFCNDEFTag]) {
        guard let tag = tags.first else { return }
        session.connect(to: tag) { error in
            guard error == nil else { session.invalidate(errorMessage: "Couldn’t connect to that tag. Hold it still and try again."); return }
            tag.queryNDEFStatus { status, capacity, error in
                guard error == nil, status == .readWrite, let url = self.url,
                      let payload = NFCNDEFPayload.wellKnownTypeURIPayload(url: url) else {
                    session.invalidate(errorMessage: "That tag can’t be written. Use a writable NDEF tag."); return
                }
                tag.writeNDEF(NFCNDEFMessage(records: [payload])) { error in
                    if error == nil { self.written = true; session.alertMessage = "The key is on the tag."; session.invalidate() }
                    else { session.invalidate(errorMessage: "Couldn’t write to this tag. Try again, or use another tag.") }
                }
            }
        }
    }
}
#endif

#if os(iOS) && canImport(CoreNFC)
final class NFCKeyReader: NSObject, ObservableObject, NFCNDEFReaderSessionDelegate {
    private var session: NFCNDEFReaderSession?
    private var onURL: ((URL, PhysicalKeyRead) -> Void)?
    private var found = false
    @Published var message = ""

    func read(onURL: @escaping (URL, PhysicalKeyRead) -> Void) {
        self.onURL = onURL
        found = false
        message = "Hold your paired NFC tag near the top of your phone."
        let session = NFCNDEFReaderSession(delegate: self, queue: nil, invalidateAfterFirstRead: true)
        session.alertMessage = message
        self.session = session
        session.begin()
    }

    func readerSession(_ session: NFCNDEFReaderSession, didInvalidateWithError error: Error) {
        // The session also ends this way after a good read. The key says what came of that one.
        Task { @MainActor in self.message = self.found ? "" : "The tag wasn’t read. Try again." }
    }

    func readerSession(_ session: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {
        consume(messages, session: session)
    }

    func readerSession(_ session: NFCNDEFReaderSession, didDetect tags: [NFCNDEFTag]) {
        guard let tag = tags.first else { return }
        session.connect(to: tag) { error in
            guard error == nil else { session.invalidate(errorMessage: "Couldn’t read that tag. Hold it still and try again."); return }
            tag.readNDEF { message, error in
                guard error == nil, let message else { session.invalidate(errorMessage: "That tag doesn’t hold an OpenBrick key."); return }
                self.consume([message], session: session)
            }
        }
    }

    private func consume(_ messages: [NFCNDEFMessage], session: NFCNDEFReaderSession) {
        for message in messages {
            for record in message.records {
                if let url = record.wellKnownTypeURIPayload() {
                    found = true
                    onURL?(url, .nfcReader)
                    session.invalidate()
                    return
                }
            }
        }
        session.invalidate(errorMessage: "That tag doesn’t hold an OpenBrick key.")
    }

}
#endif

#if os(iOS) && canImport(AVFoundation) && canImport(UIKit)
struct QRScannerView: UIViewControllerRepresentable {
    let onCode: (String, PhysicalKeyRead) -> Void
    func makeUIViewController(context: Context) -> QRScannerController { QRScannerController(onCode: onCode) }
    func updateUIViewController(_ controller: QRScannerController, context: Context) {}
}

final class QRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let onCode: (String, PhysicalKeyRead) -> Void
    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    init(onCode: @escaping (String, PhysicalKeyRead) -> Void) { self.onCode = onCode; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output); output.setMetadataObjectsDelegate(self, queue: .main); output.metadataObjectTypes = [.qr]
        let preview = AVCaptureVideoPreviewLayer(session: session); preview.videoGravity = .resizeAspectFill; preview.frame = view.bounds; view.layer.addSublayer(preview); self.preview = preview
        DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
    }
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); preview?.frame = view.bounds }
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let value = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        session.stopRunning(); onCode(value, .camera)
    }
}
#endif

#if os(macOS) && canImport(AVFoundation) && canImport(AppKit)
struct QRScannerView: NSViewRepresentable {
    let onCode: (String, PhysicalKeyRead) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }
    func makeNSView(context: Context) -> QRPreviewView {
        let view = QRPreviewView()
        guard let camera = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: camera),
              context.coordinator.session.canAddInput(input) else { return view }
        let session = context.coordinator.session
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return view }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(context.coordinator, queue: .main)
        output.metadataObjectTypes = [.qr]
        view.wantsLayer = true
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        view.layer?.addSublayer(preview)
        view.preview = preview
        DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
        return view
    }
    func updateNSView(_ view: QRPreviewView, context: Context) {}
    static func dismantleNSView(_ view: QRPreviewView, coordinator: Coordinator) {
        let session = coordinator.session
        DispatchQueue.global(qos: .userInitiated).async { session.stopRunning() }
    }
    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let session = AVCaptureSession()
        let onCode: (String, PhysicalKeyRead) -> Void
        private var completed = false
        init(onCode: @escaping (String, PhysicalKeyRead) -> Void) { self.onCode = onCode }
        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !completed, let value = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
            completed = true
            onCode(value, .camera)
        }
    }
}

final class QRPreviewView: NSView {
    var preview: AVCaptureVideoPreviewLayer?
    override func layout() { super.layout(); preview?.frame = bounds }
}
#endif
