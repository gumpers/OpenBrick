import Foundation
import SwiftUI
import StillCore
import os
#if canImport(FamilyControls) && os(iOS)
import FamilyControls
#endif
#if canImport(ManagedSettings)
import ManagedSettings
#endif
#if canImport(DeviceActivity)
import DeviceActivity
#endif

/// Screen Time lock-down (plan layer c). Wraps Apple's FamilyControls / ManagedSettings /
/// DeviceActivity so the owner can shield chosen apps, block their deletion, and have the shield
/// re-asserted when a monitor interval or threshold fires.
///
/// Honest scope. On a non-supervised device these public APIs can:
///   • shield selected apps and categories (`.shield.applications` / `.shield.applicationCategories`),
///   • block deletion of apps (`application.denyAppRemoval = true`),
///   • re-apply the shield on tamper via the DeviceActivity monitor extension.
/// They cannot lock the Screen Time passcode, nor VPN/DNS toggles. A Screen Time passcode held by
/// the physical key (PasscodeVault.swift) or by a partner may guard the Settings off-ramps; which
/// ones it guards is being checked on iPhone (docs/SCREEN-TIME-PASSCODE-CHECK.md). VPN/DNS locking
/// needs device supervision. This class never pretends its code
/// enforces the passcode; that gate belongs to the OS.
///
/// Everything OS-specific is wrapped in `#if canImport(FamilyControls) && os(iOS)`, so the SwiftPM macOS build
/// (which lacks these frameworks) still compiles with a clear "requires iPhone" fallback.
@MainActor final class ScreenTimeLockdown: ObservableObject {
    /// Calm one-line summary of FamilyControls authorization.
    @Published var authorizationSummary = "OpenBrick hasn’t asked for Screen Time access yet."
    /// Longer, selectable explanation shown under the summary.
    @Published var statusDetail = "Once you allow Screen Time access, OpenBrick can shield the apps you choose and stop them being deleted."
    /// The accountability-partner label or contact the owner recorded. Never a credential.
    @Published var partnerLabel = ""
    /// Human-readable summary of the current app/category selection.
    @Published var selectionSummary = "None yet"
    /// Whether the shield is currently applied.
    @Published var locked = false
    /// Whether applying the lock-down also turns on Apple's adult-website filter. Fixed while locked.
    @Published var limitAdultWebsites = true
    /// Whether the media apps stay shielded until the media filter passes a live check. Fixed while locked.
    @Published var mediaGateEnabled = true
    /// Summary of the media apps chosen for the gate.
    @Published var mediaSummary = "None yet"
    /// What the gate is doing right now, in a sentence.
    @Published var mediaGateStatus = MediaAppGate.summary(.inactive)
    /// Recent protection-drop markers recorded by the monitor extension, newest first.
    @Published var drops: [ProtectionDropEvent] = []
    /// In-flight async work, for disabling controls.
    @Published var busy = false
    /// When the key-opened window for deleting apps ends, while it's open (AppDeletionWindow).
    /// The switches as last saved, to put back when a change is refused before anything is read.
    private var committedSwitches = (websites: true, mediaGate: true, installs: false)
    @Published var appDeletionOpenUntil: Date?
    /// Block installing new apps while locked (`LockdownState.blockAppInstalls`). Off by default.
    @Published var blockAppInstalls = false
    /// A key-opened window for installing an app is open until then (`AppInstallWindow`).
    @Published var appInstallOpenUntil: Date?

    #if canImport(FamilyControls) && os(iOS)
    /// The app/category selection the owner picks with `FamilyActivityPicker`.
    @Published var selection = FamilyActivitySelection()
    /// The last choice saved or applied, to put back when a change while locked is refused and
    /// the saved one can't be read.
    private var committedSelection = FamilyActivitySelection()
    /// The media apps (X, Instagram) the gate shields while the media filter isn't verified.
    @Published var mediaSelection = FamilyActivitySelection()
    private var committedMediaSelection = FamilyActivitySelection()
    /// Named store so the lock-down's settings stay isolated from any other ManagedSettings use.
    private let store = ManagedSettingsStore(named: ManagedSettingsStore.Name("still.lockdown"))
    private let activityName = DeviceActivityName("still.lockdown")
    /// One-shot interval that ends when the media gate's open window does.
    private let freshActivityName = DeviceActivityName("still.media.fresh")
    /// Usage thresholds on the media apps, registered apart from the anti-tamper schedule.
    private let mediaUsageActivityName = DeviceActivityName("still.media.usage")
    private let mediaWindowActivityName = DeviceActivityName("still.media.window")
    private let monitorLog = Logger(subsystem: "OpenBrick", category: "lockdown-monitoring")
    private let monitorCenter = DeviceActivityCenter()
    let available = true
    #else
    let available = false
    #endif

    init() {
        let state = Self.loadStateFromDisk() ?? LockdownState()
        partnerLabel = state.partnerLabel
        locked = state.locked
        limitAdultWebsites = state.limitAdultWebsites
        mediaGateEnabled = state.mediaGateEnabled
        blockAppInstalls = state.blockAppInstalls
        committedSwitches = (state.limitAdultWebsites, state.mediaGateEnabled, state.blockAppInstalls)
        #if canImport(FamilyControls) && os(iOS)
        if let data = state.selectionData,
           let decoded = try? JSONDecoder().decode(FamilyActivitySelection.self, from: data) {
            selection = decoded
        }
        if let data = state.mediaAppsSelectionData,
           let decoded = try? JSONDecoder().decode(FamilyActivitySelection.self, from: data) {
            mediaSelection = decoded
        }
        committedSelection = selection
        committedMediaSelection = mediaSelection
        // An install window opened before a relaunch still shows until it ends.
        if let directory = Self.stateDirectory, let window = AppInstallShield.read(directory), window.isOpen(at: Date()) {
            appInstallOpenUntil = window.openUntil
        }
        #endif
        selectionSummary = Self.summary(for: state)
        mediaSummary = state.mediaAppCount == 0 ? "None yet" : "\(state.mediaAppCount) app\(state.mediaAppCount == 1 ? "" : "s")"
        mediaGateStatus = MediaAppGate.summary(MediaAppGate.decide(state))
        refreshAuthorization()
        reloadDrops()
    }

    // MARK: - Authorization

    /// Request FamilyControls authorization for this individual. The OS shows its own prompt.
    func requestAuthorization() async {
        #if canImport(FamilyControls) && os(iOS)
        busy = true; defer { busy = false }
        do {
            try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
            refreshAuthorization()
        } catch {
            authorizationSummary = "Screen Time access wasn’t allowed."
            statusDetail = "OpenBrick can’t shield apps until you approve the Screen Time prompt. Nothing was changed."
        }
        #else
        authorizationSummary = "Lock-down needs an iPhone."
        statusDetail = "This Mac build can’t ask for Screen Time access."
        #endif
    }

    /// For the media onboarding's "Keep it on" step. Read-only.
    var isApproved: Bool {
        #if canImport(FamilyControls) && os(iOS)
        return AuthorizationCenter.shared.authorizationStatus == .approved
        #else
        return false
        #endif
    }

    /// Whether any app or category has been chosen to shield. Read-only.
    var hasSelection: Bool {
        #if canImport(FamilyControls) && os(iOS)
        return !selection.applicationTokens.isEmpty || !selection.categoryTokens.isEmpty
        #else
        return false
        #endif
    }

    /// Read the current authorization status into calm copy. Safe to call any time.
    func refreshAuthorization() {
        #if canImport(FamilyControls) && os(iOS)
        let allowed = AuthorizationCenter.shared.authorizationStatus == .approved
        Self.recordAccess(allowed)
        Self.recordTamper(allowed: allowed)
        switch AuthorizationCenter.shared.authorizationStatus {
        case .approved:
            authorizationSummary = "Screen Time access is allowed."
            statusDetail = "OpenBrick can shield the apps you choose and stop them being deleted. Releasing the lock-down asks Screen Time again."
        case .denied:
            authorizationSummary = "Screen Time access isn’t allowed."
            statusDetail = "Open Settings › Screen Time and allow OpenBrick, or ask the person who holds your passcode to do it."
        case .notDetermined:
            authorizationSummary = "OpenBrick hasn’t asked for Screen Time access yet."
            statusDetail = "Allow Screen Time access so OpenBrick can shield the apps you choose and stop them being deleted."
        @unknown default:
            authorizationSummary = "OpenBrick can’t tell if Screen Time access is allowed."
            statusDetail = "Screen Time gave an answer OpenBrick doesn’t know. Try Allow Screen Time access again."
        }
        #else
        authorizationSummary = "Lock-down needs an iPhone."
        statusDetail = "It uses Apple’s Screen Time, which this Mac build doesn’t have."
        #endif
    }

    // MARK: - Selection

    /// Persist the current picker selection and the partner label to the shared App Group container.
    /// While locked, adding is free and taking away needs a release with the key
    /// (`LockdownChange`, #136): a choice that drops anything is put back as it was.
    @discardableResult func saveSelection() -> Bool {
        #if canImport(FamilyControls) && os(iOS)
        if locked {
            let saved = Self.savedSelection(\.selectionData)
            guard let saved,
                  LockdownChange.allowsChoice(from: saved.applicationTokens, to: selection.applicationTokens, locked: true),
                  LockdownChange.allowsChoice(from: saved.categoryTokens, to: selection.categoryTokens, locked: true),
                  LockdownChange.allowsChoice(from: saved.webDomainTokens, to: selection.webDomainTokens, locked: true),
                  LockdownChange.fitsShield(shieldedApps: selection.applicationTokens.union(mediaSelection.applicationTokens).count) else {
                selection = saved ?? committedSelection
                // Anything that shielded from the changed choice in the meantime is put back too.
                if saved != nil, let state = Self.loadStateFromDisk() { applyShield(for: state) }
                statusDetail = "Adding apps is free while locked. Removing one needs your key, so nothing changed."
                return false
            }
        }
        guard var state = stateForChange() else { selection = committedSelection; return false }
        state.selectionData = try? JSONEncoder().encode(selection)
        state.appCount = selection.applicationTokens.count
        state.categoryCount = selection.categoryTokens.count
        state.includesCategories = !selection.categoryTokens.isEmpty
        state.partnerLabel = partnerLabel
        // Not saved: nothing changes, and the choice goes back to what's committed.
        guard persist(state) else { selection = committedSelection; return false }
        selectionSummary = Self.summary(for: state)
        // If already locked, re-apply so a changed selection takes effect immediately.
        committedSelection = selection
        if locked {
            applyShield(for: state)
            // Adding while a wait to turn it off runs starts that wait again: the key was given for less.
            LoosenCooldownStore.remove(.releaseLockdown)
            statusDetail = "Added. It’s locked now."
        }
        return true
        #else
        guard !locked else { statusDetail = "Release the lock-down with your key before you change what’s chosen."; return false }
        return true
        #endif
    }

    #if canImport(FamilyControls) && os(iOS)
    /// The selection saved in the lock-down file. While locked an empty one stands for "nothing
    /// chosen"; one that's there but can't be decoded is nil, so nothing is compared against it.
    private static func savedSelection(_ field: KeyPath<LockdownState, Data?>) -> FamilyActivitySelection? {
        // No readable file: nothing to compare against (nil), never "nothing chosen".
        guard let state = loadStateFromDisk() else { return nil }
        guard let data = state[keyPath: field] else { return FamilyActivitySelection() }
        return try? JSONDecoder().decode(FamilyActivitySelection.self, from: data)
    }
    #endif

    /// Persist the media apps picked for the gate. While locked, adding is free and removing needs
    /// the key (#136); an addition is re-applied at once, with its in-use re-checks registered.
    /// Returns false when it was refused and put back.
    @discardableResult func saveMediaSelection() -> Bool {
        #if canImport(FamilyControls) && os(iOS)
        if locked {
            let saved = Self.savedSelection(\.mediaAppsSelectionData)
            guard let saved,
                  LockdownChange.allowsChoice(from: saved.applicationTokens, to: mediaSelection.applicationTokens, locked: true),
                  LockdownChange.fitsShield(shieldedApps: selection.applicationTokens.union(mediaSelection.applicationTokens).count) else {
                mediaSelection = saved ?? committedMediaSelection
                if saved != nil, let state = Self.loadStateFromDisk() { applyShield(for: state) }
                statusDetail = "Adding media apps is free while locked. Removing one needs your key, so nothing changed."
                return false
            }
        }
        guard var state = stateForChange() else { mediaSelection = committedMediaSelection; return false }
        state.mediaAppsSelectionData = try? JSONEncoder().encode(mediaSelection)
        state.mediaAppCount = mediaSelection.applicationTokens.count
        guard persist(state) else { mediaSelection = committedMediaSelection; return false }
        mediaSummary = state.mediaAppCount == 0 ? "None yet" : "\(state.mediaAppCount) app\(state.mediaAppCount == 1 ? "" : "s")"
        committedMediaSelection = mediaSelection
        if locked { reapplyLockdown(logged: false); LoosenCooldownStore.remove(.releaseLockdown) }
        return true
        #else
        guard !locked else { statusDetail = "Release the lock-down with your key before you change the media apps."; return false }
        return true
        #endif
    }

    /// Persist the gate choice. While locked, turning it on is free and turning it off needs a
    /// release with the key (#136).
    /// Returns false when it was refused and put back.
    @discardableResult func saveMediaGateChoice() -> Bool {
        guard var state = stateForChange() else { mediaGateEnabled = committedSwitches.mediaGate; return false }
        guard LockdownChange.allowsSwitch(from: state.mediaGateEnabled, to: mediaGateEnabled, locked: locked) else {
            mediaGateEnabled = state.mediaGateEnabled
            statusDetail = "Turning this off needs your key: release the lock-down first."
            return false
        }
        state.mediaGateEnabled = mediaGateEnabled
        guard persist(state) else { mediaGateEnabled = committedSwitches.mediaGate; return false }
        if locked { reapplyLockdown(logged: false); if mediaGateEnabled { LoosenCooldownStore.remove(.releaseLockdown) } }
        return true
    }

    /// Call after every media settings save and once at launch. Any earlier result may describe
    /// a different policy, so it's always dropped, even when the backend is unchanged, and the
    /// media apps re-shield until a new check passes. `backend` is
    /// `MediaAppGate.selectedBackend(settings)`.
    func mediaSelectionChanged(to backend: String?) {
        guard var state = stateForChange() else { return }
        state.mediaSelected = backend
        state.mediaReadiness = nil
        persist(state)
        reapplyGate(state)
    }

    /// Record a live readiness result for the media filter. Only a result for the currently
    /// selected filter counts; anything else is ignored, so a check of another mode can't open
    /// the media apps. Allowed while locked: it reports, it doesn't change the configuration.
    func recordMediaReadiness(backend: String, ready: Bool, at: Date = Date()) {
        guard var state = stateForChange() else { return }
        guard state.mediaSelected == backend else { return }
        state.mediaReadiness = MediaReadinessRecord(backend: backend, ready: ready, at: at)
        persist(state)
        reapplyGate(state)
    }

    /// `countRelock`: a gate that shuts here counts as a media re-lock for look-back. Applying or
    /// re-applying the lock-down isn't one, so those pass false. That includes a window that shuts
    /// there because iOS refused its re-locks: it isn't counted.
    private func reapplyGate(_ saved: LockdownState, countRelock: Bool = true) {
        var state = saved
        var decision = MediaAppGate.decide(state)
        var note = ""
        #if canImport(FamilyControls) && os(iOS)
        guard state.locked else { mediaGateStatus = MediaAppGate.summary(decision); return }
        // Register the window's re-locks before the shield is lifted. If iOS refuses both, the
        // window never opens (fail closed); see MediaAppGate.mayOpenWindow.
        monitorCenter.stopMonitoring([freshActivityName, mediaWindowActivityName])
        if case .open(let until) = decision {
            let calendar = Calendar.current
            let parts: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
            // Re-check after each of the next minutes of use, counted from now, on an activity of its
            // own: the all-day usage counters are left alone, so nothing resets or delays them.
            let now = Date()
            let windowSchedule = DeviceActivitySchedule(
                intervalStart: calendar.dateComponents(parts, from: now),
                intervalEnd: calendar.dateComponents(parts, from: now.addingTimeInterval(20 * 60)),
                repeats: false)
            // Wake the monitor exactly when the window ends, even if no media app is in use.
            // DeviceActivity needs intervals of at least 15 minutes. The end must stay exactly at
            // `until`, so a short remainder moves the start back instead of the end forward.
            let freshSchedule = DeviceActivitySchedule(
                intervalStart: calendar.dateComponents(parts, from: min(now, until.addingTimeInterval(-15 * 60))),
                intervalEnd: calendar.dateComponents(parts, from: until),
                repeats: false)
            let registered = MonitorRegistration.each([
                ("media-window", {
                    try self.monitorCenter.startMonitoring(self.mediaWindowActivityName, during: windowSchedule,
                                                           events: self.usageEvents(MediaAppGate.windowRecheckMinutes,
                                                                                    prefix: "still.media.window"))
                }),
                ("media-fresh", { try self.monitorCenter.startMonitoring(self.freshActivityName, during: freshSchedule) }),
            ])
            monitorLog.notice("window re-locks: in-use \(registered["media-window"] == true, privacy: .public), expiry \(registered["media-fresh"] == true, privacy: .public)")
            if !MediaAppGate.mayOpenWindow(inUseRelock: registered["media-window"] == true,
                                           expiryRelock: registered["media-fresh"] == true) {
                // Neither re-lock exists: record "no re-check" so the monitor decides the same way.
                state.mediaRecheckEvents = 0
                persist(state)
                decision = MediaAppGate.decide(state)
            } else if registered["media-fresh"] != true {
                note = " OpenBrick couldn’t schedule the re-lock, so it happens at the next in-use re-check instead."
            }
        }
        applyShield(for: state, countRelock: countRelock)
        // X and Instagram's websites follow the gate (AdultWebFilter.plan, MediaWebDomains).
        applyWebFilter(for: state)
        #endif
        mediaGateStatus = MediaAppGate.summary(decision) + note
    }

    /// Persist the website-filter choice. While locked, switching it on is free and applies at once;
    /// switching it off is a release, which needs the key (#136).
    @discardableResult func saveWebsiteFilterChoice() -> Bool {
        guard var state = stateForChange() else { limitAdultWebsites = committedSwitches.websites; return false }
        guard LockdownChange.allowsSwitch(from: state.limitAdultWebsites, to: limitAdultWebsites, locked: locked) else {
            limitAdultWebsites = state.limitAdultWebsites
            statusDetail = "Switching the website filter off needs your key: release the lock-down first."
            return false
        }
        state.limitAdultWebsites = limitAdultWebsites
        guard persist(state) else { limitAdultWebsites = committedSwitches.websites; return false }
        #if canImport(FamilyControls) && os(iOS)
        if locked {
            applyWebFilter(for: state)
            if limitAdultWebsites {
                LoosenCooldownStore.remove(.releaseLockdown)
                statusDetail = "Adult websites are blocked now. Switching this off needs your key."
            }
        }
        #endif
        return true
    }

    /// The saved lock-down, to change. While locked, a file that can't be read refuses the change
    /// (nil): writing a fresh default over it would read as unlocked, without the key.
    private func stateForChange() -> LockdownState? {
        if let saved = Self.loadStateFromDisk() { return saved }
        // Nowhere to read or save it: change nothing.
        guard Self.stateDirectory != nil else {
            statusDetail = "OpenBrick couldn’t reach its saved settings, so nothing changed."
            return nil
        }
        // A file that's there but can't be read refuses too, even if this launch read it as unlocked.
        let exists = Self.stateDirectory.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(LockdownState.fileName).path) } ?? false
        guard !locked && !exists else {
            statusDetail = locked ? "OpenBrick couldn’t read the lock-down, so nothing changed. It stays on."
                                  : "OpenBrick couldn’t read the lock-down, so nothing changed."
            return nil
        }
        return LockdownState()
    }

    /// Persist just the partner label (called as the owner types it).
    func savePartnerLabel() {
        guard var state = stateForChange() else { return }
        state.partnerLabel = partnerLabel
        persist(state)
    }

    // MARK: - Lock-down

    /// Apply the shield from the current selection, block app removal, and start the monitor.
    func applyLockdown(using key: PhysicalUnlockCoordinator) {
        guard key.configured else { statusDetail = "Make a key and check it before you apply the lock-down."; return }
        #if canImport(FamilyControls) && os(iOS)
        guard case .approved = AuthorizationCenter.shared.authorizationStatus else {
            statusDetail = "Allow Screen Time access first, then apply the lock-down."
            return
        }
        // Already locked (the protection check calls this once Screen Time access is back): put the
        // saved lock-down back, never what's in memory, which could choose less.
        if Self.loadStateFromDisk()?.locked == true {
            reapplyLockdown()
            return
        }
        // An existing lock-down file that can't be read is never replaced by a fresh one here.
        guard var state = stateForChange() else { return }
        // A fresh lock-down starts fresh: a wait left from turning an earlier one off doesn't carry over.
        LoosenCooldownStore.remove(.releaseLockdown)
        state.locked = true
        state.lockedAt = Date()
        state.partnerLabel = partnerLabel
        state.limitAdultWebsites = limitAdultWebsites
        state.mediaGateEnabled = mediaGateEnabled
        state.blockAppInstalls = blockAppInstalls
        // Register first: the gate stays shut unless an in-use re-check was accepted.
        startMonitoring(&state)
        locked = true
        persist(state)
        applyWebFilter(for: state)
        // The media apps through the gate's own path, as in reapplyLockdown: a window opens only
        // with its re-locks registered (MediaAppGate.mayOpenWindow).
        reapplyGate(state, countRelock: false)
        recordDrop(.monitorStarted, state.limitAdultWebsites
            ? "Lock-down applied with the adult-website filter, and monitoring started."
            : "Lock-down applied and monitoring started.")
        // Blocking X's and Instagram's sites needs Apple's `.auto` policy, which brings its adult-site
        // filter with it (AdultWebFilter.plan), so say so even when that setting is off.
        let mediaSites = state.mediaGateEnabled && state.mediaAppCount > 0
            ? " While X and Instagram are locked, their websites are blocked too, and Apple’s adult-site filter comes on with them." : ""
        let websites = (state.limitAdultWebsites ? " Adult websites are blocked in Safari and in-app browsers, even with Tailscale off." : "") + mediaSites
        statusDetail = partnerLabel.isEmpty
            ? "Lock-down is on.\(websites)"
            : "Lock-down is on.\(websites) \(partnerLabel) holds your Screen Time passcode."
        #else
        statusDetail = "Lock-down needs an iPhone."
        #endif
    }

    /// Put the saved lock-down back in the store without the key: it only adds back what the saved
    /// lock-down already asks for, so it's tightening (#136). The protection check's re-apply and
    /// every free addition while locked use it. Re-registers the monitor and the media re-checks.
    /// `logged`: record it in the protection-drop log (the check's re-apply does; a free addition
    /// doesn't, so adding apps doesn't fill the log).
    @discardableResult func reapplyLockdown(logged: Bool = true) -> Bool {
        #if canImport(FamilyControls) && os(iOS)
        guard case .approved = AuthorizationCenter.shared.authorizationStatus else {
            statusDetail = "Allow Screen Time access first."
            return false
        }
        guard var state = Self.loadStateFromDisk(), state.locked else {
            statusDetail = "Protection is off, so there’s nothing to re-apply."
            return false
        }
        // From what's saved, never from what's in memory: a refused or half-made choice can't shrink
        // the shield. A saved choice that can't be read changes nothing.
        guard let savedApps = Self.savedSelection(\.selectionData),
              let savedMedia = Self.savedSelection(\.mediaAppsSelectionData) else {
            statusDetail = "OpenBrick couldn’t read what’s chosen, so nothing changed."
            return false
        }
        selection = savedApps
        mediaSelection = savedMedia
        committedSelection = savedApps
        committedMediaSelection = savedMedia
        startMonitoring(&state)
        persist(state)
        applyWebFilter(for: state)
        // The media apps through the gate's own path: a window opens only with its re-locks
        // registered, and stays shut otherwise (MediaAppGate.mayOpenWindow). startMonitoring alone
        // would overwrite the "no re-check" it records when iOS refuses them.
        reapplyGate(state, countRelock: false)
        if logged { recordDrop(.shieldReapplied, ProtectionDropEvent.reappliedDetail) }
        statusDetail = "Protection is re-applied."
        return true
        #else
        statusDetail = "Lock-down needs an iPhone."
        return false
        #endif
    }

    /// Gated release. Re-confirms Screen Time authorization before clearing the shield.
    ///
    /// This is deliberately not a one-tap off switch. On a device whose Screen Time passcode is held
    /// by an accountability partner, changing FamilyControls authorization and disabling Screen Time
    /// both sit behind that passcode — that is where the partner's control actually bites. The code
    /// cannot read or verify the passcode itself, so it only re-asserts authorization and is honest
    /// that the real lock is the partner-held passcode.
    ///
    /// Build 6: the key starts a 10-minute wait (`LoosenCooldown`). The release happens only when
    /// the person comes back after it and asks again, with no key then, within 15 minutes.
    func releaseLockdown(using key: PhysicalUnlockCoordinator) async {
        switch LoosenCooldownStore.step(.releaseLockdown) {
        case .waiting(let until):
            statusDetail = "Still waiting. You can finish turning it off from \(LoosenCooldownStore.waitWords(until)), with no key."
            return
        case .needsKey:
            guard await key.request(.releaseLockdown) else { statusDetail = "The key wasn’t given, so the lock-down is still on."; return }
            let entry = LoosenCooldown(action: .releaseLockdown, keyAt: Date())
            guard LoosenCooldownStore.start(entry) else {
                statusDetail = "OpenBrick couldn’t start the wait, so the lock-down is still on. Try again."
                return
            }
            statusDetail = "Your key worked. The lock-down stays on for a 10-minute wait. Come back from \(LoosenCooldownStore.waitWords(entry.readyAt)) and turn it off again to finish, with no key, before \(LoosenCooldownStore.waitWords(entry.lapsesAt)). Cancel any time."
            return
        case .finish:
            break
        }
        #if canImport(FamilyControls) && os(iOS)
        busy = true; defer { busy = false }
        do {
            try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
        } catch {
            statusDetail = "Screen Time didn’t confirm, so the lock-down is still on."
            return
        }
        // Saved as released first: a monitor wake that lands from here on reads "not locked" and
        // puts nothing back on the store this is about to clear.
        locked = false
        var state = Self.loadStateFromDisk() ?? LockdownState()
        state.locked = false
        state.lockedAt = nil
        persist(state)
        // A window for deleting apps that's open now mustn't put the block back on this store. Done
        // before clearing, so closing can't put a block back on a store just released.
        AppDeletionShield.forget(AppDeletionShield.lockdownStore, directory: Self.stateDirectory)
        AppInstallShield.forget(directory: Self.stateDirectory)
        appInstallOpenUntil = nil
        store.shield.applications = nil
        store.shield.applicationCategories = nil
        store.application.denyAppRemoval = false
        store.webContent.blockedByFilter = nil
        store.dateAndTime.requireAutomaticDateAndTime = nil
        store.clearAllSettings()
        stopMonitoring()
        // Released: a running "Screen Time off while locked" ends here.
        Self.recordTamper(allowed: AuthorizationCenter.shared.authorizationStatus == .approved)
        mediaGateStatus = MediaAppGate.summary(MediaAppGate.decide(state))
        LoosenCooldownStore.remove(.releaseLockdown)
        statusDetail = "The lock-down is released. OpenBrick no longer shields apps, blocks adult websites or stops apps being deleted."
        #else
        statusDetail = "Lock-down needs an iPhone."
        #endif
    }

    /// With the key, let apps be deleted for 2 minutes. iOS blocks deleting every app or none, so
    /// this is how X or Instagram can be deleted while a lock is on. OpenBrick can be deleted in that
    /// time too, which is why it asks for the key. True when the window opened; `statusDetail` says why
    /// not otherwise.
    @discardableResult
    func allowAppDeletion(using key: PhysicalUnlockCoordinator) async -> Bool {
        #if canImport(FamilyControls) && os(iOS)
        guard !busy else { return false }
        busy = true; defer { busy = false }
        appDeletionOpenUntil = nil
        guard await key.request(.allowAppDeletion) else { statusDetail = "The key wasn’t given, so apps still can’t be deleted."; return false }
        guard let window = AppDeletionShield.open(directory: Self.stateDirectory) else {
            statusDetail = "iOS wouldn’t schedule the end of the 2 minutes, so apps still can’t be deleted. Try again."
            return false
        }
        appDeletionOpenUntil = window.openUntil
        statusDetail = "Any app can be deleted until \(window.openUntil.formatted(date: .omitted, time: .shortened)). Deleting OpenBrick would end its locks."
        // While OpenBrick is open, close it on time here too; the monitor's wakes cover the rest.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, window.openUntil.timeIntervalSinceNow)))
            self?.closeAppDeletionWindowIfDue()
        }
        return true
        #else
        statusDetail = "Lock-down needs an iPhone."
        return false
        #endif
    }

    /// Persist the install-block choice. While locked, switching it on is free and applies at once;
    /// switching it off is a release, which needs the key (#136, `LockdownChange`).
    @discardableResult func saveAppInstallChoice() -> Bool {
        guard var state = stateForChange() else { blockAppInstalls = committedSwitches.installs; return false }
        guard LockdownChange.allowsSwitch(from: state.blockAppInstalls, to: blockAppInstalls, locked: locked) else {
            blockAppInstalls = state.blockAppInstalls
            statusDetail = "Letting new apps in needs your key: release the lock-down first."
            return false
        }
        state.blockAppInstalls = blockAppInstalls
        guard persist(state) else { blockAppInstalls = committedSwitches.installs; return false }
        #if canImport(FamilyControls) && os(iOS)
        if locked {
            store.application.denyAppInstallation = AppInstallShield.denyInstall(state: state, directory: Self.stateDirectory)
            if blockAppInstalls {
                // Adding protection starts a wait to turn it off again, as #153's other additions do.
                LoosenCooldownStore.remove(.releaseLockdown)
                statusDetail = "OpenBrick now asks iOS to block new installs. Your key lifts that for 2 minutes. Letting them in again needs your key."
            }
        }
        #endif
        return true
    }

    /// With the key, let one app be installed: the lock-down's block lifts for 2 minutes. A tighten
    /// or strict hours keeps installs blocked meanwhile. True when the window opened.
    @discardableResult
    func allowAppInstall(using key: PhysicalUnlockCoordinator) async -> Bool {
        #if canImport(FamilyControls) && os(iOS)
        guard !busy else { return false }
        busy = true; defer { busy = false }
        appInstallOpenUntil = nil
        guard await key.request(.allowAppInstall) else { statusDetail = "The key wasn’t given, so installs are still blocked."; return false }
        guard let window = AppInstallShield.open(directory: Self.stateDirectory) else {
            statusDetail = "iOS wouldn’t schedule the end of the 2 minutes, so installs are still blocked. Try again."
            return false
        }
        appInstallOpenUntil = window.openUntil
        statusDetail = "OpenBrick has lifted its install block until \(window.openUntil.formatted(date: .omitted, time: .shortened)). A tighten or strict hours still blocks installs."
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, window.openUntil.timeIntervalSinceNow)))
            self?.closeAppDeletionWindowIfDue()
        }
        return true
        #else
        statusDetail = "Lock-down needs an iPhone."
        return false
        #endif
    }

    /// End a window for deleting apps that's due, and stop showing one that has ended. Called on a timer
    /// at the window's end and from the app's refresh loop, so a missed monitor wake is caught whenever
    /// OpenBrick runs.
    func closeAppDeletionWindowIfDue(now: Date = Date()) {
        #if canImport(FamilyControls) && os(iOS)
        // The install window too: its block goes back on the lock-down store, then the lock-down
        // settles it from lockdown.json.
        let installClosed = AppInstallShield.closeIfDue(directory: Self.stateDirectory, judgedAt: now)
        let deletionClosed = AppDeletionShield.closeIfDue(directory: Self.stateDirectory, judgedAt: now)
        if installClosed || deletionClosed,
           let state = Self.loadStateFromDisk(), state.locked {
            // Also covers a lock-down applied during the window, which its list didn't name.
            applyShield(for: state)
        }
        #endif
        if let until = appDeletionOpenUntil, until <= now { appDeletionOpenUntil = nil }
        if let until = appInstallOpenUntil, until <= now { appInstallOpenUntil = nil }
    }

    #if canImport(FamilyControls) && os(iOS)
    /// Push the lock-down into the ManagedSettings store: the chosen apps, plus the media apps
    /// while `MediaAppGate` says so, block deletion, and keep the clock automatic so a check's
    /// freshness can't be stretched by changing the time.
    /// `countRelock`: the gate re-check path. Media apps going from open to shielded there is a
    /// re-lock for the look-back; turning the lock-down on isn't.
    private func applyShield(for state: LockdownState, countRelock: Bool = false) {
        // Saved choices that can't be read (an OS update changed the format, say) must never clear
        // the shield, as in the monitor's reassert: keep whatever is applied and only add to it.
        let selectionUnreadable = state.selectionData.map { (try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0)) == nil } ?? false
        let mediaUnreadable = state.mediaAppsSelectionData.map { (try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0)) == nil } ?? false
        var apps = selection.applicationTokens
        if selectionUnreadable || mediaUnreadable { apps.formUnion(store.shield.applications ?? []) }
        let gateShields = MediaAppGate.decide(state).shields
        if gateShields { apps.formUnion(mediaSelection.applicationTokens) }
        let mediaWasShielded = (store.shield.applications ?? []).isSuperset(of: mediaSelection.applicationTokens)
        store.shield.applications = apps.isEmpty ? nil : apps
        if countRelock, MediaRelockLog.isRelock(hasMediaApps: !mediaSelection.applicationTokens.isEmpty,
                                                mediaWasShielded: mediaWasShielded, gateShields: gateShields) {
            LookBackStore.recordMediaRelock()
        }
        if selectionUnreadable {
            // Leave the category shield as it is.
        } else if selection.categoryTokens.isEmpty {
            store.shield.applicationCategories = nil
        } else {
            // Shield the chosen categories; apps the owner picked individually are listed as exceptions
            // so the two selections do not fight each other.
            store.shield.applicationCategories = .specific(selection.categoryTokens, except: selection.applicationTokens)
        }
        store.application.denyAppRemoval = AppDeletionShield.denyRemoval(directory: Self.stateDirectory)
        // The lock-down's install block (off by default), lifted only in a key-opened window.
        store.application.denyAppInstallation = AppInstallShield.denyInstall(state: state, directory: Self.stateDirectory)
        store.dateAndTime.requireAutomaticDateAndTime = true
    }

    /// Apple's adult-website filter plus the extra blocked list, from the shared plan. The monitor
    /// extension applies the same plan when it re-asserts, so the two can't drift apart.
    private func applyWebFilter(for state: LockdownState) {
        switch AdultWebFilter.plan(for: state) {
        case .off:
            store.webContent.blockedByFilter = nil
        case .limitAdult(let blocked):
            store.webContent.blockedByFilter = .auto(Set(blocked.map { WebDomain(domain: $0) }))
        }
    }

    private var allDaySchedule: DeviceActivitySchedule {
        DeviceActivitySchedule(intervalStart: DateComponents(hour: 0, minute: 0),
                               intervalEnd: DateComponents(hour: 23, minute: 59), repeats: true)
    }

    private func usageEvents(_ minutes: [Int], prefix: String) -> [DeviceActivityEvent.Name: DeviceActivityEvent] {
        Dictionary(uniqueKeysWithValues: minutes.map {
            (DeviceActivityEvent.Name("\(prefix).\($0)"),
             DeviceActivityEvent(applications: mediaSelection.applicationTokens, threshold: DateComponents(minute: $0)))
        })
    }

    /// Starts the anti-tamper schedule and the media in-use re-check, each on its own so a refusal
    /// of one can't stop the other, and records in `state` how many re-check events iOS accepted.
    /// No accepted re-check means the media gate stays shut (`MediaAppGate.Reason.noRecheck`).
    private func startMonitoring(_ state: inout LockdownState) {
        // A single all-day repeating interval. intervalDidStart re-asserts the shield each day, which
        // is the anti-tamper hook: if the shield was cleared, the monitor puts it back.
        var recheck = MediaAppGate.RecheckRegistration(events: 0, attempts: [])
        let hasMediaApps = !mediaSelection.applicationTokens.isEmpty
        let results = MonitorRegistration.each([
            ("lockdown", {
                self.monitorCenter.stopMonitoring([self.activityName])
                try self.monitorCenter.startMonitoring(self.activityName, during: self.allDaySchedule)
            }),
            // Usage thresholds on the media apps wake the monitor after each minute of use (then every
            // 5), so a check that goes stale while X is open re-locks it. Falls back to the shorter
            // list if iOS refuses the full one.
            ("media-usage", {
                self.monitorCenter.stopMonitoring([self.mediaUsageActivityName])
                guard hasMediaApps else { return }
                recheck = MediaAppGate.registerRechecks { minutes in
                    try self.monitorCenter.startMonitoring(self.mediaUsageActivityName, during: self.allDaySchedule,
                                                           events: self.usageEvents(minutes, prefix: "still.media"))
                }
            }),
        ])
        if results["lockdown"] != true {
            statusDetail = "The shield is on, but OpenBrick couldn’t start watching for drops."
        }
        state.mediaRecheckEvents = hasMediaApps ? recheck.events : nil
        if hasMediaApps {
            monitorLog.notice("\(recheck.note, privacy: .public)")
            if recheck.events == 0 {
                mediaGateStatus = MediaAppGate.summary(.shield(.noRecheck))
            }
        }
    }

    private func stopMonitoring() {
        monitorCenter.stopMonitoring([activityName, freshActivityName, mediaUsageActivityName, mediaWindowActivityName,
                                      DeviceActivityName(AppInstallWindow.activity), DeviceActivityName(AppInstallWindow.backupActivity)])
    }
    #endif

    // MARK: - Protection-drop ledger

    /// Re-read the protection-drop markers the monitor extension recorded to the App Group.
    func reloadDrops() {
        guard let url = Self.stateDirectory?.appendingPathComponent(ProtectionDropLog.fileName),
              let data = try? Data(contentsOf: url),
              let events = try? ProtectionDropLog.decode(data) else {
            drops = []
            return
        }
        drops = events.sorted { $0.at > $1.at }
    }

    private func recordDrop(_ kind: ProtectionDropEvent.Kind, _ detail: String) {
        guard let url = Self.stateDirectory?.appendingPathComponent(ProtectionDropLog.fileName) else { return }
        // An existing log that can't be read is left alone rather than replaced (AppGroupLog).
        guard case let .contents(existing) = AppGroupLog.existing(at: url, empty: [ProtectionDropEvent](), decode: ProtectionDropLog.decode) else {
            Logger(subsystem: "OpenBrick", category: "lockdown").error("protection drop log unreadable; not overwriting it")
            return
        }
        let next = ProtectionDropLog.appending(ProtectionDropEvent(kind: kind, detail: detail), to: existing)
        if let data = try? ProtectionDropLog.encode(next) {
            try? data.write(to: url, options: .atomic)
            drops = next.sorted { $0.at > $1.at }
        }
    }

    // MARK: - Shared storage

    /// Shared App Group container, falling back to Application Support for the plain macOS build.
    static var stateDirectory: URL? {
        if let group = Bundle.main.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String,
           let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
            return directory
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Still", isDirectory: true)
    }

    /// Record what Screen Time access is now, for the Lock Screen widget, which can't ask iOS
    /// (`ScreenTimeAccessRecord`). Written only when it changes.
    static func recordAccess(_ allowed: Bool, now: Date = Date()) {
        // A fixture or screenshot launch draws only; it never writes what this simulator says.
        let arguments = CommandLine.arguments
        guard !arguments.contains("--fixture-ui"), !arguments.contains("--screenshots") else { return }
        guard let directory = stateDirectory else { return }
        let url = directory.appendingPathComponent(ScreenTimeAccessRecord.fileName)
        guard ScreenTimeAccessRecord.needsWrite(existing: try? Data(contentsOf: url), allowed: allowed),
              let data = try? ScreenTimeAccessRecord(allowed: allowed, changedAt: now).encoded() else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// The tamper record (build 5): Screen Time access found off while the lock-down is on is timed
    /// in look-back, from the first time the app sees it off to the first time it sees it back.
    static func recordTamper(allowed: Bool, now: Date = Date()) {
        let arguments = CommandLine.arguments
        guard !arguments.contains("--fixture-ui"), !arguments.contains("--screenshots") else { return }
        // No file is "not locked". A file that's there but can't be read says nothing, so a running
        // interval is left as it is rather than ended on a misread.
        guard let directory = stateDirectory else { return }
        let url = directory.appendingPathComponent(LockdownState.fileName)
        let locked: Bool
        if !FileManager.default.fileExists(atPath: url.path) {
            locked = false
        } else if let data = try? Data(contentsOf: url), let state = try? JSONDecoder().decode(LockdownState.self, from: data) {
            locked = state.locked
        } else {
            return
        }
        LookBackStore.update { $0.observeScreenTimeAccess(allowed: allowed, locked: locked, at: now) }
    }

    static func loadStateFromDisk() -> LockdownState? {
        guard let url = stateDirectory?.appendingPathComponent(LockdownState.fileName),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LockdownState.self, from: data)
    }

    @discardableResult
    private func persist(_ state: LockdownState) -> Bool {
        guard let directory = Self.stateDirectory else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: directory.appendingPathComponent(LockdownState.fileName), options: .atomic)
            committedSwitches = (state.limitAdultWebsites, state.mediaGateEnabled, state.blockAppInstalls)
            return true
        } catch {
            statusDetail = "Couldn’t save the lock-down settings. They’re kept for now, but may be gone when OpenBrick reopens."
            return false
        }
    }

    private static func summary(for state: LockdownState) -> String {
        guard state.hasSelection else { return "None yet" }
        var parts: [String] = []
        if state.appCount > 0 { parts.append("\(state.appCount) app\(state.appCount == 1 ? "" : "s")") }
        if state.categoryCount > 0 { parts.append("\(state.categoryCount) categor\(state.categoryCount == 1 ? "y" : "ies")") }
        return parts.joined(separator: " · ")
    }
}
