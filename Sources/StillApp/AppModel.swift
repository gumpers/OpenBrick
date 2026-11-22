import Foundation
import SwiftUI
import StillCore

enum Screen: String, CaseIterable, Identifiable {
    case overview = "Overview", browser = "Private browser", categories = "Categories", exceptions = "Exceptions", schedule = "Schedule", coverage = "App coverage", diagnostics = "Diagnostics", lab = "Traffic lab", lockdown = "Lock-down", privacy = "Privacy & recovery"
    var id: String { rawValue }
    var symbol: String { switch self { case .browser: return "safari"; case .overview: return "circle.grid.2x2"; case .categories: return "slider.horizontal.3"; case .exceptions: return "line.3.horizontal.decrease.circle"; case .schedule: return "moon"; case .coverage: return "square.stack.3d.up"; case .diagnostics: return "waveform.path.ecg"; case .lab: return "flask"; case .lockdown: return "lock.shield"; case .privacy: return "lock" } }
    var subtitle: String { switch self { case .browser: return "Blocked sites are stopped before they load."; case .overview: return "Where your rules and filters stand."; case .categories: return "What to filter."; case .exceptions: return "Sites you always allow or always block."; case .schedule: return "Extra filtering at set hours."; case .coverage: return "What OpenBrick covers, and what it can’t."; case .diagnostics: return "Your key, the filters and their checks."; case .lab: return "Test your rules against made-up sites."; case .lockdown: return "Shield apps and stop them being deleted."; case .privacy: return "How to pause, and what stays on this device." } }
}
struct LabResult: Identifiable {
    let id = UUID(); let title: String; let host: String; let decision: Decision
}

@MainActor final class AppModel: ObservableObject {
    let nativeProtection = NativeProtection()
    let lockdown = ScreenTimeLockdown()
    let physicalUnlock = PhysicalUnlockCoordinator()
    let passcodeVault = PasscodeVaultModel()
    let dnsProbe = DNSProtectionProbe()
    /// F4 Tighten now and Strict hours. Made on first use; screenshot launches never touch Screen Time.
    private(set) lazy var tighten = TightenController(lockdown: lockdown, live: !ephemeral)
    #if os(macOS)
    /// Desktop parity, Mac step 4: Mac filter heartbeat and clock-jump tamper ledger.
    private(set) lazy var macHeartbeat = MacHeartbeatMonitor(live: !ephemeral)
    /// Desktop parity, Mac step 5: closes apps while All apps is on (fallback without Endpoint Security).
    private(set) lazy var macApps = MacAppWatcher(live: !ephemeral)
    #endif
    #if STILL_MEDIA_TUNNEL && os(iOS)
    /// The `.media-tunnel` extension's configuration, CA and readiness. Made at
    /// launch so a VPN status change revokes On iPhone readiness straight away.
    private(set) lazy var mediaTunnel = MediaTunnelController(lockdown: lockdown)
    #endif
    @Published var screen: Screen = .overview
    @Published var policy = Policy()
    @Published var pack: ListPack?
    @Published var packError: String?
    @Published var updateMessage = "The built-in list is verified and works offline."
    @Published var updating = false
    @Published var proxyRunning = false
    @Published var proxyStatus = "The local proxy isn’t running."
    @Published var permissionState = "Not requested"
    @Published var results: [LabResult] = []
    @Published var modelResult = "No model request made"
    @Published var notice: String?
    @Published var automaticUpdates = true
    @Published var clock = Date()
    /// On-device media filter policy, read by the tunnel extension from the App Group.
    @Published private(set) var mediaFilter = MediaFilterSettings()
    private var proxy: LoopbackProxy?
    private var engine: PolicyEngine?
    private let ephemeral: Bool
    var ephemeralForMediaChecks: Bool { ephemeral }
    private let stateDirectory: URL
    private var lastUpdate: Date?
    private var lastAttempt: Date?
    init(ephemeral: Bool = false) {
        self.ephemeral = ephemeral
        if ephemeral, let index = CommandLine.arguments.firstIndex(of: "--screen"), CommandLine.arguments.count > index + 1,
           let selected = Screen.allCases.first(where: { $0.rawValue == CommandLine.arguments[index + 1] }) { screen = selected }
        if let index = CommandLine.arguments.firstIndex(of: "--state-directory"), CommandLine.arguments.count > index + 1 {
            stateDirectory = URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
        } else if let group = Bundle.main.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String, let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) { stateDirectory = directory }
        else { stateDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Still", isDirectory: true) }
        if !ephemeral, let data = try? Data(contentsOf: stateDirectory.appendingPathComponent("preferences.json")), let saved = try? JSONDecoder().decode(Policy.self, from: data) { policy = saved }
        else if !ephemeral {
            // No saved preferences: a fresh install, or an update from a user who never changed a setting.
            let present = Set(Policy.priorStateFiles.filter { FileManager.default.fileExists(atPath: stateDirectory.appendingPathComponent($0).path) })
            policy = Policy.initial(existingFiles: present)
            if !present.isEmpty, let data = try? JSONEncoder().encode(policy) {
                try? data.write(to: stateDirectory.appendingPathComponent("preferences.json"), options: .atomic)
            }
        }
        if !ephemeral, let data = try? Data(contentsOf: stateDirectory.appendingPathComponent(Self.mediaFilterFile)), let saved = try? JSONDecoder().decode(MediaFilterSettings.self, from: data) { mediaFilter = saved }
        if !ephemeral, let data = try? Data(contentsOf: stateDirectory.appendingPathComponent("updates.json")), let settings = try? JSONDecoder().decode(UpdatePreferences.self, from: data) { automaticUpdates = settings.enabled; lastUpdate = settings.lastSuccess; lastAttempt = settings.lastAttempt }
        do {
            let bundled = try ListStore.bundled()
            if !ephemeral, let saved = try? ListStore.load(from: stateDirectory.appendingPathComponent("pack.json")), (try? ListStore.validateReplacement(saved, current: bundled)) != nil { pack = saved }
            else { pack = bundled }
            engine = PolicyEngine(index: pack!.index)
        } catch { packError = error.localizedDescription; updateMessage = "No trusted list is loaded, so your rules can’t be matched." }
        if ephemeral, let i = CommandLine.arguments.firstIndex(of: "--fixture-state"), CommandLine.arguments.count > i + 1 {
            switch CommandLine.arguments[i+1] {
            case "strict": policy.unknownMode = .strict
            case "schedule": policy.schedule.enabled = true
            case "recovery": policy.recoveryUntil = Date().addingTimeInterval(300)
            case "denied": permissionState = "Denied (simulation)"
            case "update-failure": updateMessage = "The update failed. The last good list stays. This is a simulation."
            case "exception": policy.exceptions = [(try? ExceptionRule(host: "health.fixture.test", action: .allow))].compactMap { $0 }
            // Media home fixtures (MediaFixture in MediaHome.swift). Ephemeral: nothing is saved.
            // They draw the X-first product; Instagram stays out of a screenshot until it is verified.
            case "media-new", "media-off": mediaFilter.platforms = [.x]
            case "media-on", "media-attention": mediaFilter.enabled = true; mediaFilter.platforms = [.x]
            case "media-paused": mediaFilter.enabled = true; mediaFilter.platforms = [.x]; mediaFilter.pausedUntil = Date().addingTimeInterval(40 * 60)
            default: break
            }
        }
        if !ephemeral {
            let selected = MediaAppGate.selectedBackend(mediaFilter)
            lockdown.mediaSelectionChanged(to: selected)
            // A previous process's ready result is not a current observation.
            if let selected { lockdown.recordMediaReadiness(backend: selected, ready: false) }
        }
        physicalUnlock.protectionNow = { [weak self] in self?.keyProtectedState ?? .assumeProtected }
        if ephemeral && screen == .lab { runLab() }
        #if STILL_MEDIA_TUNNEL && os(iOS)
        if !ephemeral { _ = mediaTunnel }
        #endif
        #if os(macOS)
        // Started with the app, not a window, so it keeps working from the menu bar.
        if !ephemeral { macApps.start() }
        #endif
    }
    struct UpdatePreferences: Codable { var enabled: Bool; var lastSuccess: Date?; var lastAttempt: Date? }
    func save() {
        nativeProtection.policyChanged()
        guard !ephemeral else { return }
        do {
            try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(policy).write(to: stateDirectory.appendingPathComponent("preferences.json"), options: .atomic)
            try JSONEncoder().encode(UpdatePreferences(enabled: automaticUpdates, lastSuccess: lastUpdate, lastAttempt: lastAttempt)).write(to: stateDirectory.appendingPathComponent("updates.json"), options: .atomic)
        } catch { notice = "Couldn’t save your settings. They apply until OpenBrick closes." }
    }
    /// The App Store v1 build makes no network requests: no list
    /// update, no DNS probe, no loopback listener. Its root, LockRoot, has no route to the browser or Diagnostics.
    static var networkFeatures: Bool {
        #if STILL_APP_STORE_V1
        return false
        #else
        return true
        #endif
    }
    func automaticRefreshIfDue() async {
        guard Self.networkFeatures else { return }
        // The DNS protection probe runs on first launch and then at most every 5 minutes; it never runs for fixture/screenshot sessions.
        if !ephemeral { await dnsProbe.runIfDue(interval: 300) }
        guard !ephemeral, automaticUpdates, Date().timeIntervalSince(max(lastUpdate ?? .distantPast, lastAttempt ?? .distantPast)) > 86400 else { return }
        await refresh()
    }
    func refresh() async {
        guard Self.networkFeatures, !updating, let current = pack else { return }
        updating = true; updateMessage = "Checking the source over HTTPS…"; lastAttempt = Date(); save()
        defer { updating = false }
        do {
            let next = try await ListUpdater().refresh(current: current)
            if !ephemeral { try ListStore.save(next, to: stateDirectory.appendingPathComponent("pack.json")) }
            pack = next; engine = PolicyEngine(index: next.index); lastUpdate = Date(); save()
            updateMessage = next.revision == current.revision ? "The list is up to date. The latest revision is verified." : "A new list is installed. Your rules are unchanged."
        } catch { updateMessage = "The update failed. The last good list stays."; notice = error.localizedDescription }
    }
    func setCategory(_ category: StillCore.Category, enabled: Bool) {
        if enabled { policy.blockedCategories.insert(category) } else { policy.blockedCategories.remove(category) }; save()
    }
    func startProxy() {
        guard Self.networkFeatures, proxy == nil else { return }
        guard engine != nil else { notice = "No trusted list is loaded, so the local proxy can’t start."; return }
        let adapter = LoopbackProxy { [weak self] host in
            // Network queue reads an immutable snapshot; refreshed at each request on main.
            var result = Decision(.allow, "App unavailable · fail open", source: "Recovery", uncertain: true)
            DispatchQueue.main.sync { if let self, let engine = self.engine { result = engine.decide(host, policy: self.policy) } }
            return result
        }
        adapter.onState = { [weak self] state in Task { @MainActor in self?.proxyStatus = state; self?.proxyRunning = state.hasPrefix("Listening") } }
        do { try adapter.start(); proxy = adapter; proxyStatus = "Starting the local proxy…" }
        catch { proxyStatus = "The local proxy couldn’t start. No settings were changed."; notice = error.localizedDescription }
    }
    func stopProxy() { proxy?.stop(); proxy = nil; proxyRunning = false; proxyStatus = "The local proxy is stopped. Your device’s connection is unchanged." }
    func handleUnlockURL(_ url: URL, from source: PhysicalKeyRead) { physicalUnlock.handle(url: url, from: source) }

    /// What the physical key protects at this moment, read when the person asks for a new key.
    var keyProtectedState: KeyProtectedState {
        #if STILL_APP_STORE_V1
        let nativeBundled = false // v1 bundles no URL filter.
        #else
        let nativeBundled = nativeProtection.packaged
        #endif
        return KeyProtectedState(lockApplied: lockdown.locked, screenTimeApproved: lockdown.isApproved,
                                 mediaFilterEnabled: mediaFilter.enabled, nativeFilterBundled: nativeBundled,
                                 tightenOrStrictHours: tighten.protects)
    }

    func requirePhysicalUnlock(_ action: PhysicalUnlockAction) async -> Bool {
        await physicalUnlock.request(action)
    }

    func pause() async {
        guard await requirePhysicalUnlock(.recoveryPause) else { return }
        policy.recoveryUntil = Date().addingTimeInterval(300); save()
    }
    func resume() { policy.recoveryUntil = nil; save() }

    static let mediaFilterFile = "media-filter.json"

    /// Every media-filter edit goes through here. A change that weakens protection waits for the
    /// physical key (MediaFilterChange.requiredUnlock); starting or tightening the filter does not.
    @discardableResult func updateMediaFilter(_ change: (inout MediaFilterSettings) -> Void) async -> Bool {
        let before = mediaFilter
        var next = before
        change(&next)
        guard next != before else { return true }
        if let action = MediaFilterChange.requiredUnlock(from: before, to: next) {
            // Re-check after the key: an edit made while waiting must not be overwritten.
            guard await requirePhysicalUnlock(action), mediaFilter == before else { return false }
        }
        mediaFilter = next
        guard !ephemeral else { return true }
        let selected = MediaAppGate.selectedBackend(next)
        lockdown.mediaSelectionChanged(to: selected)
        // Every change invalidates old evidence, including same-backend policy edits.
        if let selected { lockdown.recordMediaReadiness(backend: selected, ready: false) }
        do {
            try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: stateDirectory.appendingPathComponent(Self.mediaFilterFile), options: .atomic)
        } catch { notice = "Couldn't save the media filter settings. The change applies until OpenBrick closes." }
        return true
    }
    /// Returns the saved host on success; the screen confirms inline. Errors still surface as a notice.
    @discardableResult func addException(host: String, action: RuleAction, temporary: Bool) -> String? {
        do {
            var rule = try ExceptionRule(host: host, action: action, expiresAt: temporary ? Date().addingTimeInterval(3600) : nil)
            // Store hosts only, never a URL path, query, or page content.
            rule.includesSubdomains = true
            policy.exceptions.append(rule); save(); return rule.host
        } catch { notice = error.localizedDescription; return nil }
    }
    func runLab() {
        let fixture = PolicyEngine(index: DomainIndex(entries: [.adult: ["adult.fixture.test"], .malware: ["malware.fixture.test"], .gambling: ["casino.fixture.test"]]))
        let cases = [("Known adult category", "adult.fixture.test"), ("Known malware category", "malware.fixture.test"), ("Gambling preference", "casino.fixture.test"), ("Health false positive check", "sexual-health.fixture.test"), ("Unfamiliar destination", "new.fixture.test"), ("Boundary check", "notadult.fixture.test")]
        results = cases.map { LabResult(title: $0.0, host: $0.1, decision: fixture.decide($0.1, policy: policy)) }
    }
    func advisory() async { modelResult = "Checking locally…"; modelResult = await LocalModel.classify(host: "new.fixture.test", consent: policy.localModelEnabled) }
    /// Whether there are local rules to match against: a category list and the engine built from it.
    var rulesLoaded: Bool { pack != nil && engine != nil }
    var recoveryActive: Bool { policy.recoveryUntil.map { $0 > clock && $0.timeIntervalSince(clock) <= 900 } ?? false }
    var packCount: Int { pack?.lists.values.reduce(0) { $0 + $1.count } ?? 0 }
}
