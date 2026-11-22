import Foundation
import SwiftUI
import NetworkExtension
import StillCore
#if os(macOS)
import SystemExtensions
#endif

/// No initializer, launch hook or probe writes device preferences. Mutations require an explicit UI confirmation.
@MainActor final class NativeProtection: NSObject, ObservableObject {
    @Published var status = "Not checked yet."
    @Published var detail = "OpenBrick being open isn’t proof that anything is filtered. Read the status to see what the system reports."
    @Published var server = ""
    @Published var token = "" // In-memory secure field only. Never encoded, printed, or saved in project files.
    @Published var busy = false
    @Published var activationReport = ""
    static var macIdentifier: String { (Bundle.main.bundleIdentifier ?? "dev.openbrick.still") + ".mac-filter" }
    static var urlIdentifier: String { (Bundle.main.bundleIdentifier ?? "dev.openbrick.still") + ".url-filter" }
    #if os(macOS)
    private var activation: CheckedContinuation<Void, Error>?
    #endif
    override init() {
        super.init()
        #if os(iOS)
        let extensionURL = Bundle.main.bundleURL.appendingPathComponent("Extensions/StillURLFilter.appex")
        if let bundle = Bundle(url: extensionURL),
           let manifest = bundle.url(forResource: "url-prefilter", withExtension: "json"),
           let data = try? Data(contentsOf: manifest),
           let metadata = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let endpoint = metadata["pirServerURL"] as? String {
            server = endpoint // Public endpoint only; token stays empty and in memory.
        }
        #endif
    }
    var packaged: Bool {
        #if STILL_PROTECTION_BUILD
        return true
        #else
        return false
        #endif
    }
    func policyChanged() {
        status = "Your rules changed. The filter hasn’t been checked since."
        #if os(macOS)
        detail = "The Mac filter reloads your rules within about 1 second. Run Probe Mac filter to see them applied."
        #else
        detail = "The URL filter works from a snapshot of your rules, made when this build was prepared. Changes to categories or exceptions don’t reach it until a matching dataset is rebuilt."
        #endif
    }
    func inspect() async {
        do {
            #if os(macOS)
            let manager = NEFilterManager.shared(); try await manager.loadFromPreferences()
            let ours = manager.providerConfiguration?.filterDataProviderBundleIdentifier == Self.macIdentifier
            status = ours && manager.isEnabled ? "The Mac filter is on. It hasn’t been checked." : "OpenBrick’s Mac filter is off."
            detail = "No check has passed since this was read. The Mac filter can’t see names hidden by Encrypted Client Hello, QUIC without a hostname, direct IP addresses or protocols it doesn’t support."
            #else
            if #available(iOS 26, *) {
                let manager = NEURLFilterManager.shared; try await manager.loadFromPreferences()
                _ = await describeURLFilter(manager)
            } else { status = "The URL filter needs iOS 26 or later." }
            #endif
        } catch { status = "Couldn’t read the filter’s status."; detail = "Reading the saved configuration failed (loadFromPreferences):\n" + ProtectionDiagnostics.error(error, secrets: [token]) }
    }
    func probeMac(policy: Policy) async {
        #if os(macOS)
        busy = true; defer { busy = false }
        do {
            let manager = NEFilterManager.shared(); try await manager.loadFromPreferences()
            guard manager.isEnabled, manager.providerConfiguration?.filterDataProviderBundleIdentifier == Self.macIdentifier,
                  let group = Bundle.main.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String,
                  let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { throw NativeError.missingGroup }
            let denied = try NativeProbeOrigin(), control = try NativeProbeOrigin()
            defer { denied.stop(); control.stop() }
            try await denied.start(); try await control.start()
            var plan = NativeProbePlan(denyPort: denied.port, allowPort: control.port)
            defer { plan.expiresAt = Date(); if let data = try? JSONEncoder().encode(plan) { try? data.write(to: directory.appendingPathComponent("probe.json"), options: .atomic) } }
            try JSONEncoder().encode(plan).write(to: directory.appendingPathComponent("probe.json"), options: .atomic)
            let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 4; config.timeoutIntervalForResource = 5
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let (allowed, response) = try await session.data(from: URL(string: "http://127.0.0.1:\(control.port)/control")!)
            guard allowed == Data("SAFE".utf8), (response as? HTTPURLResponse)?.statusCode == 200 else { throw NativeError.missingService }
            var denyFailed = false
            do { _ = try await session.data(from: URL(string: "http://127.0.0.1:\(denied.port)/deny")!) } catch { denyFailed = true }
            let receipt = try JSONDecoder().decode(NativeProbeReceipt.self, from: Data(contentsOf: directory.appendingPathComponent("probe-receipt.json")))
            guard denyFailed, denied.requests == 0, control.requests > 0, receipt.nonce == plan.nonce, receipt.policyFingerprint == (try PolicyFingerprint.value(policy)), receipt.at > Date().addingTimeInterval(-20) else { throw NativeError.missingService }
            status = "The Mac filter passed its check at \(Date().formatted(date: .omitted, time: .shortened))."
            detail = "A blocked request was stopped before it reached its server, an allowed one got through, and the filter’s receipt matched your rules. The check runs on this Mac only, so it doesn’t prove every app or protocol is covered. Run it again after your rules, network or system change."
        } catch { status = "The Mac filter didn’t pass its check."; detail = "The check didn’t see a blocked request, an allowed request and a matching receipt together. It never changes filter settings. If your connection is affected, use Disable OpenBrick." }
        #endif
    }
    @available(iOS 26, macOS 26, *)
    @discardableResult
    private func describeURLFilter(_ manager: NEURLFilterManager, context: String = "Read status") async -> Bool {
        let runState = await manager.status
        let disconnect = await manager.lastDisconnectError
        let savedToken = manager.pirAuthenticationToken ?? ""
        let ours = manager.controlProviderBundleIdentifier == Self.urlIdentifier
        let enabled = ours && manager.isEnabled
        let running = enabled && runState == .running
        // Turned on is not running, and neither one is off. The system starts the filter on first
        // use, so until then the sentence says so and claims nothing. The run state the system
        // reported stays in the readout below, not in the sentence.
        if running { status = "The URL filter is running. It hasn’t been checked." }
        else if enabled { status = "The URL filter is turned on but not running. iOS starts it on first use, so run the check." }
        else { status = "OpenBrick’s URL filter is off." }
        let name = manager.localizedDescription.map { String(localized: $0) } ?? "none"
        let endpoint = manager.pirServerURL.map { ProtectionDiagnostics.sanitized($0.absoluteString, secrets: [token, savedToken]) } ?? "none"
        detail = "\(context)\nisEnabled: \(manager.isEnabled)\nfilter description: \(ProtectionDiagnostics.sanitized(name, secrets: [token, savedToken]))\ncontrolProvider: \(manager.controlProviderBundleIdentifier ?? "none")\nexpectedProvider: \(Self.urlIdentifier)\nstatus: \(runState) (raw \(runState.rawValue))\npirServerURL: \(endpoint)\nsaved PIR token present: \(!savedToken.isEmpty)\nlastDisconnectError: "
        if let disconnect {
            detail += "\(disconnect) (raw \(disconnect.rawValue))\n" + ProtectionDiagnostics.error(disconnect, secrets: [token, savedToken])
        } else { detail += "none reported" }
        return running
    }
    func probeURLFilter(pack: ListPack?, policy: Policy) async {
        guard #available(iOS 26, macOS 26, *) else { return }
        busy = true; defer { busy = false }
        let manager = NEURLFilterManager.shared
        do {
            try await manager.loadFromPreferences()
            // Verdicts are read even when status is not running yet.
            let runningBefore = await describeURLFilter(manager, context: "Before probe")
            let before = detail
            let denied = await NEURLFilter.verdict(for: URL(string: "https://www.apple.com/url-filter-test")!)
            let probeHost = URLDataset.probeHost(pack: pack, policy: policy)
            var fixture: NEURLFilter.Verdict = .unknown
            if let probeHost, let probeURL = URL(string: "https://\(probeHost)/") { fixture = await NEURLFilter.verdict(for: probeURL) }
            let allowed = await NEURLFilter.verdict(for: URL(string: "https://education.fixture.test/")!)
            let stillRunning = await describeURLFilter(manager, context: "After probe")
            detail = before + "\n\n" + detail
            detail += "\nMandatory deny verdict: \(Self.name(denied)) (expected deny)\nDataset entry verdict (\(probeHost ?? "no pack entry")): \(Self.name(fixture)) (expected deny)\nBenign verdict: \(Self.name(allowed)) (expected allow)"
            // The system starts the filter on first use, so "invalid" before the first
            // verdict is expected. A pass requires running after the verdicts.
            if !runningBefore { detail += "\nStatus was not running before the probe; the system starts the filter on first use." }
            status = stillRunning && denied == .deny && fixture == .deny && allowed == .allow
                ? "The URL filter passed its check. It covers apps that use Apple’s networking, not every app."
                : "The URL filter didn’t pass its check."
        } catch {
            status = "Couldn’t run the check."
            detail = "The check couldn’t load the saved configuration (loadFromPreferences):\n" + ProtectionDiagnostics.error(error, secrets: [token])
        }
    }
    @available(iOS 26, macOS 26, *)
    private static func name(_ verdict: NEURLFilter.Verdict) -> String {
        switch verdict {
        case .allow: return "allow"
        case .deny: return "deny"
        case .unknown: return "unknown (validation failed)"
        @unknown default: return "raw \(verdict.rawValue)"
        }
    }
    func enable(policy: Policy, pack: ListPack?, using key: PhysicalUnlockCoordinator) async {
        guard key.configured else { status = "The filter needs a paired key first. Make a key and check it."; return }
        guard packaged else { status = "This build can’t turn the filter on. Use the signed protection build."; return }
        busy = true; defer { busy = false }
        var step = "preflight"
        activationReport = "Activation attempt started"
        do {
            #if os(macOS)
            guard let pack, let group = Bundle.main.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String,
                  let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { throw NativeError.missingGroup }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(policy).write(to: directory.appendingPathComponent("preferences.json"), options: .atomic)
            try ListStore.save(pack, to: directory.appendingPathComponent("pack.json"))
            let manager = NEFilterManager.shared(); try await manager.loadFromPreferences()
            if let existing = manager.providerConfiguration?.filterDataProviderBundleIdentifier, existing != Self.macIdentifier { throw NativeError.existingFilter }
            try await withCheckedThrowingContinuation { continuation in
                activation = continuation
                let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: Self.macIdentifier, queue: .main)
                request.delegate = self; OSSystemExtensionManager.shared.submitRequest(request)
            }
            let configuration = NEFilterProviderConfiguration(); configuration.filterSockets = true
            configuration.filterDataProviderBundleIdentifier = Self.macIdentifier
            configuration.vendorConfiguration = ["stillSharedDirectory": directory.path]
            manager.providerConfiguration = configuration; manager.localizedDescription = "OpenBrick local category filter"
            manager.isEnabled = true; try await manager.saveToPreferences()
            #else
            guard #available(iOS 26, *) else { throw NativeError.preflight("This needs iOS 26 or later.") }
            guard let url = URL(string: server), PIRServiceEndpoint.isAllowed(url, allowDevelopmentHTTP: PIRServiceEndpoint.allowsDevelopmentHTTP) else { throw NativeError.preflight("The service URL was rejected. Use HTTPS, or an approved local HTTP host in a Debug build.") }
            guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw NativeError.preflight("The service token is empty. Enter it under Service.") }
            guard let pack else { throw NativeError.preflight("The category list isn’t loaded.") }
            step = "preflight / policy compilation"
            let expected = try URLDataset(pack: pack, policy: policy)
            let extensionURL = Bundle.main.bundleURL.appendingPathComponent("Extensions/StillURLFilter.appex")
            step = "preflight / packaged manifest"
            guard let extensionBundle = Bundle(url: extensionURL), let manifestURL = extensionBundle.url(forResource: "url-prefilter", withExtension: "json"),
                  let dictionary = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any] else { throw NativeError.preflight("The bundled URL-filter manifest is missing or can’t be read.") }
            guard dictionary["policyFingerprint"] as? String == expected.policyFingerprint else { throw NativeError.preflight("Your rules don’t match the dataset in this build.") }
            guard let expiry = dictionary["expiresAt"] as? String, let expiresAt = ISO8601DateFormatter().date(from: expiry), expiresAt > Date() else { throw NativeError.preflight("The dataset in this build has expired, or its expiry can’t be read.") }
            guard dictionary["appBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else { throw NativeError.preflight("The manifest names a different app (bundle identifier).") }
            guard dictionary["pirUsecase"] as? String == (Bundle.main.bundleIdentifier ?? "") + ".url.filtering" else { throw NativeError.preflight("The manifest names a different PIR use case.") }
            guard dictionary["pirServerURL"] as? String == url.absoluteString else { throw NativeError.preflight("The service URL doesn’t exactly match the one in this build.") }
            guard let issuerText = dictionary["pirPrivacyPassIssuerURL"] as? String, let issuer = URL(string: issuerText),
                  PIRServiceEndpoint.isAllowed(issuer, allowDevelopmentHTTP: PIRServiceEndpoint.allowsDevelopmentHTTP) else { throw NativeError.preflight("The bundled manifest has no valid Privacy Pass issuer URL.") }
            // Checked-in manifests carry reserved .invalid hosts until a production domain is chosen.
            guard !PIRServiceEndpoint.isPlaceholder(url), !PIRServiceEndpoint.isPlaceholder(issuer) else { throw NativeError.preflight("This build has no website-filter service configured yet.") }
            // Apple documents a static NSPIRConfiguration in the host Info.plist as required for URL filtering.
            guard let pir = Bundle.main.object(forInfoDictionaryKey: "NSPIRConfiguration") as? [String: Any],
                  pir["PIRServerURL"] as? String == url.absoluteString,
                  pir["PrivacyPassIssuerURL"] as? String == issuer.absoluteString else { throw NativeError.preflight("The app’s NSPIRConfiguration is missing or names a different server or issuer.") }
            step = "loadFromPreferences before activation"
            let manager = NEURLFilterManager.shared; try await manager.loadFromPreferences()
            step = "preflight / configuration ownership"
            if let owner = manager.controlProviderBundleIdentifier, owner != Self.urlIdentifier { throw NativeError.existingFilter }
            // The extension validates that its bundled artifact matches this server exactly.
            step = "setConfiguration"
            try manager.setConfiguration(pirServerURL: url, pirPrivacyPassIssuerURL: issuer, pirAuthenticationToken: token, controlProviderBundleIdentifier: Self.urlIdentifier)
            // Give the system configuration a user-visible name before saving it.
            manager.localizedDescription = "OpenBrick URL filtering"
            manager.shouldFailClosed = false // Deliberate connectivity-preserving first deployment.
            manager.prefilterFetchInterval = 2700
            if #available(iOS 27, *) { manager.reportEndpoint = nil }
            manager.isEnabled = true
            step = "saveToPreferences"
            // configurationUnchanged means the identical configuration is already saved.
            // That is not a failure, but the system also does not restart the filter for it.
            var unchanged = false
            do { try await manager.saveToPreferences() } catch NEURLFilterManager.Error.configurationUnchanged { unchanged = true }
            step = "reloadFromPreferences after save"
            try await manager.loadFromPreferences()
            let running = await describeURLFilter(manager, context: unchanged ? "Already saved (configurationUnchanged); reloaded preferences" : "Save succeeded; reloaded preferences")
            let persisted = manager.isEnabled && manager.controlProviderBundleIdentifier == Self.urlIdentifier && manager.pirServerURL == url && manager.pirPrivacyPassIssuerURL == issuer
            if unchanged {
                activationReport = "saveToPreferences: configuration already saved, nothing new applied (configurationUnchanged). Persisted: \(persisted).\n" + detail
                if !running { status = "The filter was already saved, and it’s turned on but not running. Run the check first. If it doesn’t pass, use Disable OpenBrick, then turn it on again." }
            } else {
                activationReport = "saveToPreferences succeeded; enabled/provider/server/issuer persisted: \(persisted).\n" + detail
            }
            if !persisted { status = "The filter’s settings didn’t save as asked. Read the status before you rely on it." }
            // Apple recommends both after the server dataset is re-processed, so cached
            // answers and parameters from an older dataset are not reused. Failures here
            // are reported but do not undo the saved configuration.
            if persisted {
                var refresh: [String] = []
                do { try await manager.resetPIRCache(); refresh.append("resetPIRCache: ok") }
                catch { refresh.append("resetPIRCache failed: " + ProtectionDiagnostics.error(error, secrets: [token])) }
                do { try await manager.refreshPIRParameters(); refresh.append("refreshPIRParameters: ok") }
                catch { refresh.append("refreshPIRParameters failed: " + ProtectionDiagnostics.error(error, secrets: [token])) }
                activationReport += "\n" + refresh.joined(separator: "\n")
            }
            #endif
            #if os(macOS)
            await inspect()
            #endif
        } catch {
            status = "Couldn’t turn the filter on. It stopped at \(step)."
            detail = "Step: \(step)\n" + ProtectionDiagnostics.error(error, secrets: [token])
            if #available(iOS 26, macOS 26, *), let filterError = error as? NEURLFilterManager.Error {
                detail += "\nURL filter error: \(filterError)"
            }
            detail += "\nUse Read status to see what was saved. Disable OpenBrick and Remove OpenBrick configuration still work."
            activationReport = detail
        }
    }
    func disable(remove: Bool = false, using key: PhysicalUnlockCoordinator) async {
        guard await key.request(remove ? .removeFilter : .disableFilter) else {
            status = "The key wasn’t given, so the filter was left as it was."
            return
        }
        token = "" // Explicit user action clears the in-memory retry token.
        busy = true; defer { busy = false }
        do {
            #if os(macOS)
            let manager = NEFilterManager.shared(); try await manager.loadFromPreferences()
            guard manager.providerConfiguration?.filterDataProviderBundleIdentifier == Self.macIdentifier else { throw NativeError.existingFilter }
            manager.isEnabled = false; try await manager.saveToPreferences()
            if remove { try await manager.removeFromPreferences() }
            #else
            guard #available(iOS 26, *) else { return }
            let manager = NEURLFilterManager.shared; try await manager.loadFromPreferences()
            guard manager.controlProviderBundleIdentifier == Self.urlIdentifier else { throw NativeError.existingFilter }
            manager.isEnabled = false; try await manager.saveToPreferences()
            if remove { try await manager.removeFromPreferences() }
            #endif
            status = "OpenBrick’s filter is off."; detail = "Other filters and device settings weren’t changed."
        } catch { status = "Couldn’t change OpenBrick’s filter."; detail = "Turn it off yourself: on a Mac, System Settings › Network › VPN & Filters. On iPhone, Settings › Apps › Safari › Extensions, or Settings › General › VPN & Device Management. Restrictions set by a manager stay under the manager’s control." }
    }
    enum NativeError: LocalizedError {
        case missingGroup, existingFilter, missingService, preflight(String)
        var errorDescription: String? {
            switch self {
            case .missingGroup: return "OpenBrick couldn’t reach its shared App Group, or the rules in it."
            case .existingFilter: return "Another app owns the saved filter configuration. OpenBrick didn’t overwrite it."
            case .missingService: return "The matching service, or the evidence from the check, isn’t available."
            case .preflight(let reason): return reason
            }
        }
    }
}
#if os(macOS)
extension NativeProtection: OSSystemExtensionRequestDelegate {
    nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        Task { @MainActor in
            if result == .completed { activation?.resume() } else { activation?.resume(throwing: NativeError.missingGroup) }
            activation = nil
        }
    }
    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) { Task { @MainActor in activation?.resume(throwing: error); activation = nil } }
    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) { Task { @MainActor in status = "Waiting for you to approve OpenBrick in System Settings." } }
    nonisolated func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties, withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction { .replace }
}
#endif

struct NativeProtectionView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var native: NativeProtection
    @State private var approval = false
    var body: some View {
        Card {
            Eyebrow("Apple native protection")
            Text(native.status).font(.system(size: 15, weight: .semibold)).accessibilityIdentifier("native-status")
            Text(native.detail).font(.system(size: 12)).foregroundStyle(Palette.muted).textSelection(.enabled)
            if !native.activationReport.isEmpty { Text("Last activation attempt\n" + native.activationReport).font(.system(size: 11)).textSelection(.enabled) }
            #if os(iOS)
            TextField("HTTPS or local development PIR service", text: $native.server).textFieldStyle(.roundedBorder)
            SecureField("Existing service authentication token", text: $native.token).textFieldStyle(.roundedBorder)
            #endif
            HStack {
                Button("Read status") { Task { await native.inspect() } }.disabled(native.busy)
                #if os(macOS)
                Button("Probe Mac filter") { Task { await native.probeMac(policy: model.policy) } }.disabled(native.busy)
                #else
                Button("Probe URL filter") { Task { await native.probeURLFilter(pack: model.pack, policy: model.policy) } }.disabled(native.busy)
                #endif
            }.font(.system(size: 12))
            Button("Review activation…") { approval = true }.disabled(!native.packaged || native.busy)
            HStack { Button("Disable OpenBrick") { Task { await native.disable(using: model.physicalUnlock) } }; Button("Remove OpenBrick configuration") { Task { await native.disable(remove: true, using: model.physicalUnlock) } } }.font(.system(size: 12))
            Text("App-only builds cannot enable protection. Activation changes filtering settings only after your confirmation and Apple's permission dialog. No VPN, DNS or certificate changes. Disable OpenBrick turns off only its configuration; removal deletes that configuration. An installed Mac system extension can be removed later with the signed app or System Settings.").font(.system(size: 11)).foregroundStyle(Palette.muted)
        }.confirmationDialog("Enable native OpenBrick filtering?", isPresented: $approval, titleVisibility: .visible) {
            Button("Enable OpenBrick filtering") { Task { await native.enable(policy: model.policy, pack: model.pack, using: model.physicalUnlock) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Mac: register OpenBrick's bundled Apple system extension and enable its socket filter using your shared policy. iPhone: enable the bundled URL filter with the matching PIR service. This changes network filtering. Roll back with Disable OpenBrick or remove its configuration in System Settings. Initial iPhone service failures allow requests to preserve connectivity. No removal lock is applied.") }
    }
}
