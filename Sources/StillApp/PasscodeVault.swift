import Foundation
import SwiftUI
import StillCore
#if canImport(Security)
import Security
#endif

/// Keychain home for the Screen Time passcode. This device only, never synced to iCloud Keychain,
/// readable only while the phone is unlocked. The code itself is never logged.
struct KeychainPasscodeStore: ScreenTimePasscodeStore {
    private let service = Bundle.main.bundleIdentifier ?? "dev.openbrick.still"
    private let account = "screen-time-passcode"

    func read() -> ScreenTimePasscodeStoreRead {
        #if canImport(Security)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrService as String: service,
                                     kSecAttrAccount as String: account,
                                     kSecAttrSynchronizable as String: false,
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

    func write(_ data: Data) -> Bool {
        #if canImport(Security)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrService as String: service,
                                     kSecAttrAccount as String: account,
                                     kSecAttrSynchronizable as String: false]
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
}

/// Drives `ScreenTimePasscodeVault` for the lock-down screen. Reveals go through the key coordinator,
/// and the action the key approved is handed to the vault, which checks it. Codes stay up while
/// the app is in the background, because they're typed into Settings; each hides on its own timer.
@MainActor final class PasscodeVaultModel: ObservableObject {
    @Published private(set) var phase: ScreenTimePasscodeVault.Phase
    @Published private(set) var note: String?
    private var vault: ScreenTimePasscodeVault
    private var expiry: Task<Void, Never>?

    init(store: ScreenTimePasscodeStore = KeychainPasscodeStore()) {
        vault = ScreenTimePasscodeVault(store: store)
        phase = vault.phase
    }

    func create() {
        var rng = SystemRandomNumberGenerator()
        run("OpenBrick couldn’t save a passcode in the Keychain, so it didn’t make one. Try again.") { try $0.create(now: Date(), using: &rng) }
    }

    func reveal(using key: PhysicalUnlockCoordinator) async {
        let approved = await key.approval(for: .revealScreenTimePasscode)
        guard approved != nil else { note = "The key wasn’t given, so the passcode stays hidden."; return }
        run("OpenBrick couldn’t read the passcode from the Keychain.") { try $0.reveal(approvedBy: approved, now: Date()) }
    }

    func prepareReplacement() {
        var rng = SystemRandomNumberGenerator()
        run("OpenBrick couldn’t save a new passcode, so nothing changed. Show the passcode with your key and try again.") { try $0.prepareReplacement(now: Date(), using: &rng) }
    }

    func confirmReplacement() {
        run("OpenBrick couldn’t save that. It still keeps both passcodes: show them again with your key.") { try $0.confirmReplacement(now: Date()) }
        if phase == .hidden { note = "OpenBrick keeps the new passcode. Your key shows it." }
    }

    func discardReplacement() {
        run("OpenBrick couldn’t save that. It still keeps both passcodes: show them again with your key.") { try $0.discardReplacement(now: Date()) }
    }

    func hide() {
        expiry?.cancel()
        vault.hide()
        phase = vault.phase
    }

    private func run(_ failure: String, _ step: (inout ScreenTimePasscodeVault) throws -> Void) {
        do { try step(&vault); note = nil } catch { note = failure }
        phase = vault.phase
        scheduleExpiry()
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        let until: Date
        switch phase {
        case .new(_, let end), .revealed(_, _, _, let end): until = end
        case .unavailable, .empty, .hidden: return
        }
        expiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, until.timeIntervalSinceNow) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.vault.expire(now: Date())
            self.phase = self.vault.phase
        }
    }
}

/// The lock-down screen's Screen Time passcode section.
struct PasscodeVaultSection: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var vault: PasscodeVaultModel

    var body: some View {
        StillSection("Screen Time passcode") {
            Text("A Screen Time passcode stops Screen Time settings being changed without it. OpenBrick can make one, show it to you once, then keep it so that only your key shows it again.")
                .font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.ink)
                .fixedSize(horizontal: false, vertical: true).padding(.top, StillDesign.Space.unit * 2)
            switch vault.phase {
            case .unavailable:
                StillNote("The Keychain can’t be read right now, so OpenBrick can’t make or show a passcode.")
                    .accessibilityIdentifier("passcode-unavailable")
            case .empty:
                StillActionRow(title: "Make a Screen Time passcode") { vault.create() }
                    .accessibilityIdentifier("passcode-make")
            case .new(let code, _):
                codeRow(code, label: "Your passcode")
                StillNote("In Settings, go to Screen Time, then Lock Screen Time Settings, and type this passcode twice. If Settings already has a passcode, use Change Screen Time Passcode instead. When asked, enter your Apple Account: it’s how you get back in if the key is lost. This hides in 10 minutes, and OpenBrick won’t show it again without your key.")
                StillActionRow(title: "I’ve set it in Settings") { vault.hide() }
                    .accessibilityIdentifier("passcode-done")
            case .hidden:
                StillRow(label: "Passcode", value: "Kept by OpenBrick")
                StillActionRow(title: "Show passcode…", needsKey: true) { Task { await vault.reveal(using: model.physicalUnlock) } }
                    .accessibilityIdentifier("passcode-reveal")
            case .revealed(let current, let previous, let pending, _):
                codeRow(current, label: pending == nil ? "Your passcode" : "Current")
                if let pending {
                    codeRow(pending, label: "New")
                    StillNote("In Settings, go to Screen Time, then Change Screen Time Passcode. Type the current passcode, then the new one twice. Then tell OpenBrick which one Settings has.")
                    StillActionRow(title: "Settings has the new one") { vault.confirmReplacement() }
                        .accessibilityIdentifier("passcode-confirm")
                    StillActionRow(title: "Settings still has the current one") { vault.discardReplacement() }
                        .accessibilityIdentifier("passcode-discard")
                } else {
                    if let previous { codeRow(previous, label: "Before that") }
                    StillNote(previous == nil ? "This hides in a minute." : "If Settings doesn’t take the first one, try the one before. This hides in a minute.")
                    StillActionRow(title: "Make a new passcode") { vault.prepareReplacement() }
                        .accessibilityIdentifier("passcode-replace")
                }
                StillActionRow(title: "Hide") { vault.hide() }
                    .accessibilityIdentifier("passcode-hide")
            }
            if let note = vault.note { StillNote(note) }
            StillNote("If your key is lost: in Settings, go to Screen Time, then Change Screen Time Passcode, then Forgot Passcode?, and sign in with the Apple Account you gave when you set the passcode. It takes a few deliberate minutes, on purpose.")
                .accessibilityIdentifier("passcode-recovery")
        }
    }

    private func codeRow(_ code: ScreenTimePasscode, label: String) -> some View {
        StillReadout(label: label, text: code.digits)
            .privacySensitive()
            .accessibilityIdentifier("passcode-code")
    }
}
