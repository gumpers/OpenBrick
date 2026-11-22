#if STILL_MEDIA_TUNNEL && os(iOS)
import Foundation
import NetworkExtension
import Network
import UIKit
import CryptoKit
import StillCore
import StillPacketTunnel
import StillCertificates
#if canImport(DeviceActivity)
import DeviceActivity
#endif
#if canImport(FamilyControls)
import FamilyControls
#endif

/// The app's side of the `.media-tunnel` extension: its VPN configuration,
/// the CA, the spike starts, and the On iPhone readiness signal.
///
/// The tunnel only runs when started from the spike screen. The configuration
/// is saved with on-demand off, so iOS never starts it by itself, and the
/// provider refuses any start that doesn't name a spike.
@MainActor final class MediaTunnelController: ObservableObject {
    static let backend = MediaBackend.onDeviceModel.rawValue

    @Published private(set) var installed = false
    @Published private(set) var enabled = false
    @Published private(set) var onDemand = false
    @Published private(set) var status: MediaTunnelStatus = .invalid
    @Published private(set) var caStorage: CAKeyStore.Storage?
    @Published private(set) var caFingerprint: String?
    @Published private(set) var trust: CertificateTrust.Result?
    @Published private(set) var lastSelfCheck: MediaTunnelSelfCheckReport?
    @Published private(set) var lastFailures: [MediaTunnelReadiness.Failure] = []
    @Published var message: String?

    let storage = MediaTunnelStorage()
    private var manager: NETunnelProviderManager?
    private var observer: NSObjectProtocol?
    private let lockdown: ScreenTimeLockdown
    private let certificateServer = CertificateFileServer()

    static var providerBundleIdentifier: String { (Bundle.main.bundleIdentifier ?? "") + ".media-tunnel" }

    init(lockdown: ScreenTimeLockdown) {
        self.lockdown = lockdown
        Task { await reload() }
        refreshCertificate()
    }

    // MARK: Configuration

    func reload() async {
        let managers = (try? await NETunnelProviderManager.loadAllFromPreferences()) ?? []
        manager = managers.first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.providerBundleIdentifier
        }
        observeStatus()
        publish()
    }

    /// Saves the spike configuration. iOS shows its own "Add VPN
    /// Configurations" prompt the first time. On-demand stays off.
    func install() async {
        let manager = self.manager ?? NETunnelProviderManager()
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = Self.providerBundleIdentifier
        proto.serverAddress = TunnelNetworkSettingsPlanAddress.remote
        manager.protocolConfiguration = proto
        manager.localizedDescription = "OpenBrick media filter (test)"
        manager.isEnabled = true
        manager.isOnDemandEnabled = false
        manager.onDemandRules = []
        do {
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            self.manager = manager
            message = "VPN configuration saved. It only runs when a spike starts it."
        } catch {
            message = "Couldn't save the VPN configuration: \(error.localizedDescription)"
        }
        observeStatus()
        publish()
    }

    /// Removes the spike configuration. It has never filtered anything
    /// (`dataPathComplete` is false), so removing it weakens nothing.
    func remove() async {
        guard let manager else { return }
        do {
            try await manager.removeFromPreferences()
            self.manager = nil
            message = "VPN configuration removed."
        } catch {
            message = "Couldn't remove it: \(error.localizedDescription)"
        }
        publish()
    }

    func start(_ spike: MediaTunnelSpike, dns: DNSForwardingCandidate = .none, model: String? = nil) {
        guard let manager else { message = "Install the VPN configuration first."; return }
        var options: [String: NSObject] = [MediaTunnelContract.spikeOptionKey: spike.rawValue as NSString,
                                           MediaTunnelContract.dnsCandidateOptionKey: dns.rawValue as NSString]
        if let model { options[MediaTunnelContract.modelOptionKey] = model as NSString }
        do {
            try manager.connection.startVPNTunnel(options: options)
            message = "Started spike \(spike.rawValue)."
        } catch {
            message = "Couldn't start: \(error.localizedDescription)"
        }
    }

    func stop() { manager?.connection.stopVPNTunnel() }

    // MARK: Status and readiness

    private func observeStatus() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: manager?.connection,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.statusChanged() }
        }
    }

    private func statusChanged() {
        publish()
        logStatusEvent()
        // Approved rule: any status but connected revokes readiness at once,
        // so a disconnect shields the media apps now, not when the window ends.
        if MediaTunnelReadiness.statusRevokesReadiness(status) {
            lockdown.recordMediaReadiness(backend: Self.backend, ready: false)
        }
    }

    private func publish() {
        installed = manager != nil
        enabled = manager?.isEnabled ?? false
        onDemand = manager?.isOnDemandEnabled ?? false
        status = Self.status(manager?.connection.status ?? .invalid)
    }

    static func status(_ s: NEVPNStatus) -> MediaTunnelStatus {
        switch s {
        case .invalid: return .invalid
        case .disconnected: return .disconnected
        case .connecting: return .connecting
        case .connected: return .connected
        case .reasserting: return .reasserting
        case .disconnecting: return .disconnecting
        @unknown default: return .invalid
        }
    }

    /// The one pass the readiness rule asks for. Records the result for the
    /// On iPhone backend (ignored by the lock-down unless that's selected).
    @discardableResult func checkReadiness() async -> Bool {
        await reload()
        let request = MediaTunnelSelfCheckRequest.fresh()
        let report = await selfCheck(request)
        lastSelfCheck = report
        let trusted = trustCheck().trusted
        let observation = MediaTunnelReadiness.Observation(
            installed: installed, enabled: enabled, onDemandEnabled: onDemand, status: status,
            sentNonce: request.nonce, report: report, certificateTrusted: trusted)
        lastFailures = MediaTunnelReadiness.failures(observation)
        let ready = lastFailures.isEmpty
        lockdown.recordMediaReadiness(backend: Self.backend, ready: ready)
        return ready
    }

    func selfCheck(_ request: MediaTunnelSelfCheckRequest = .fresh()) async -> MediaTunnelSelfCheckReport? {
        guard let session = manager?.connection as? NETunnelProviderSession, status == .connected,
              let data = try? JSONEncoder().encode(request) else { return nil }
        return await withCheckedContinuation { continuation in
            let once = Once(continuation)
            do {
                try session.sendProviderMessage(data) { reply in
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .iso8601
                    once.resume(reply.flatMap { try? decoder.decode(MediaTunnelSelfCheckReport.self, from: $0) })
                }
            } catch {
                once.resume(nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + MediaTunnelContract.selfCheckTimeout) { once.resume(nil) }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<MediaTunnelSelfCheckReport?, Never>?
        init(_ c: CheckedContinuation<MediaTunnelSelfCheckReport?, Never>) { continuation = c }
        func resume(_ value: MediaTunnelSelfCheckReport?) {
            lock.lock(); let c = continuation; continuation = nil; lock.unlock()
            c?.resume(returning: value)
        }
    }

    // MARK: Certificate (S3)

    func refreshCertificate() {
        guard let storage else { return }
        caStorage = storage.caCertificate() == nil ? nil : storage.keyStore.storage()
        caFingerprint = storage.caCertificate().map { Self.fingerprint($0) }
    }

    /// Creates the per-device CA once. Replacing it is a key-gated action
    /// and isn't offered here.
    func createCertificate() {
        guard let storage else { message = "App Group unavailable."; return }
        if storage.caCertificate() != nil, (try? storage.keyStore.load()) != nil {
            message = "The certificate already exists."; return
        }
        do {
            let (signer, kind) = try storage.keyStore.create()
            let authority = try CertificateAuthority.generate(signer: signer)
            try storage.saveCACertificate(authority.certificate)
            message = "Certificate created (\(kind == .secureEnclave ? "Secure Enclave" : "Keychain") key)."
        } catch {
            message = "Couldn't create the certificate: \(error)"
        }
        refreshCertificate()
    }

    /// The app's own check: a fresh leaf for pbs.twimg.com against the
    /// system's anchors. Passes only once full trust is on.
    @discardableResult func trustCheck() -> CertificateTrust.Result {
        let result: CertificateTrust.Result
        if let storage, let authority = try? storage.loadAuthority(), let key = try? SecKeyCertificateSigner.ephemeral(),
           let leaf = try? authority.issueLeaf(for: "pbs.twimg.com", publicKeyX963: key.publicKeyX963),
           let evaluated = try? CertificateTrust.evaluate(leaf: leaf, chain: [authority.certificate], host: "pbs.twimg.com") {
            result = evaluated
        } else {
            result = CertificateTrust.Result(trusted: false, error: "No certificate or key")
        }
        trust = result
        return result
    }

    /// Opens Still.cer in Safari from a one-shot loopback server (plan 2.2).
    func openCertificateInSafari() {
        guard let certificate = storage?.caCertificate() else { message = "Create the certificate first."; return }
        do {
            let port = try certificateServer.serve(CertificateFile(certificate).data)
            // Safari takes the foreground; keep the app serving until the server's own two-minute limit.
            var task = UIBackgroundTaskIdentifier.invalid
            task = UIApplication.shared.beginBackgroundTask(withName: "Serve Still.cer") {
                UIApplication.shared.endBackgroundTask(task)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 115) { UIApplication.shared.endBackgroundTask(task) }
            UIApplication.shared.open(URL(string: "http://127.0.0.1:\(port)/\(CertificateFile.fileName)")!)
        } catch {
            message = "Couldn't serve the certificate: \(error.localizedDescription)"
        }
    }

    /// A copy for Save to Files, the fallback.
    func certificateFileURL() -> URL? {
        guard let certificate = storage?.caCertificate() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(CertificateFile.fileName)
        try? CertificateFile(certificate).data.write(to: url, options: .atomic)
        return url
    }

    static func fingerprint(_ c: Certificate) -> String {
        SHA256.hash(data: Data(c.der)).prefix(8).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    // MARK: S5 evidence

    struct StatusEvent: Codable { var at: Date; var status: MediaTunnelStatus; var appState: String }
    static let statusEventsFile = "app-status-events.json"

    private func logStatusEvent() {
        guard let storage else { return }
        let state: String
        switch UIApplication.shared.applicationState {
        case .active: state = "active"
        case .inactive: state = "inactive"
        case .background: state = "background"
        @unknown default: state = "unknown"
        }
        var events = storage.read([StatusEvent].self, from: Self.statusEventsFile) ?? []
        events.append(StatusEvent(at: Date(), status: status, appState: state))
        try? storage.write(Array(events.suffix(100)), to: Self.statusEventsFile)
    }

    /// Asks the DeviceActivity monitor to try reading the VPN status itself,
    /// on its next interval start (a 15-minute schedule starting in a minute).
    func requestMonitorProbe() {
        guard let storage else { return }
        try? storage.write(["requestedAt": Date()], to: MediaTunnelContract.Files.monitorProbeRequest)
        storage.remove(MediaTunnelContract.Files.monitorVPNProbe)
        #if canImport(DeviceActivity)
        let calendar = Calendar.current
        let start = Date().addingTimeInterval(60), end = start.addingTimeInterval(16 * 60)
        let schedule = DeviceActivitySchedule(
            intervalStart: calendar.dateComponents([.hour, .minute, .second], from: start),
            intervalEnd: calendar.dateComponents([.hour, .minute, .second], from: end), repeats: false)
        do {
            try DeviceActivityCenter().startMonitoring(DeviceActivityName(Self.monitorProbeActivity), during: schedule)
            message = "The monitor probe runs in about a minute."
        } catch {
            message = "Couldn't schedule the monitor probe: \(error.localizedDescription)"
        }
        #endif
    }

    static let monitorProbeActivity = "still.spike.vpn-probe"

    // MARK: - Spike S6: media gate re-lock timing

    static let relockIntervalActivity = "still.spike.relock"
    static let relockUsageActivity = "still.spike.relock-usage"
    static let relockCapacityActivity = "still.spike.relock-capacity"
    /// Usage events for S6, in minutes of media-app use after the run starts.
    static let relockUsageMinutes = Array(1...5)

    /// Starts an S6 run. Touches no shield: the monitor only records when each wake-up fired and
    /// whether a readiness probe from its own process completed.
    /// - a one-shot interval ending in `MediaAppGate.freshFor`, its start back-dated to meet the
    ///   15-minute minimum (the production re-lock shape);
    /// - usage events at 1 to 5 minutes of X/Instagram use (the production threshold primitive);
    /// - whether iOS accepts the production event list (`MediaAppGate.recheckThresholds`).
    func requestRelockTiming() {
        guard let storage else { return }
        #if canImport(DeviceActivity) && canImport(FamilyControls)
        let center = DeviceActivityCenter()
        let now = Date(), end = now.addingTimeInterval(MediaAppGate.freshFor)
        try? storage.write(["startedAt": now, "intervalEnd": end], to: MediaTunnelContract.Files.relockRequest)
        storage.remove(MediaTunnelContract.Files.relockTiming)
        let calendar = Calendar.current
        let parts: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        center.stopMonitoring([DeviceActivityName(Self.relockIntervalActivity), DeviceActivityName(Self.relockUsageActivity),
                               DeviceActivityName(Self.relockCapacityActivity)])
        var notes: [String] = []
        do {
            try center.startMonitoring(DeviceActivityName(Self.relockIntervalActivity), during: DeviceActivitySchedule(
                intervalStart: calendar.dateComponents(parts, from: end.addingTimeInterval(-15 * 60)),
                intervalEnd: calendar.dateComponents(parts, from: end), repeats: false))
            notes.append("interval ends in \(MediaAppGate.freshForWords)")
        } catch {
            notes.append("interval refused: \(error.localizedDescription)")
        }
        let media = ScreenTimeLockdown.loadStateFromDisk()?.mediaAppsSelectionData
            .flatMap { try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0) }
        if let apps = media?.applicationTokens, !apps.isEmpty {
            func events(_ minutes: [Int], prefix: String) -> [DeviceActivityEvent.Name: DeviceActivityEvent] {
                Dictionary(uniqueKeysWithValues: minutes.map {
                    (DeviceActivityEvent.Name("\(prefix).\($0)"), DeviceActivityEvent(applications: apps, threshold: DateComponents(minute: $0)))
                })
            }
            let usage = DeviceActivitySchedule(intervalStart: calendar.dateComponents(parts, from: now),
                                               intervalEnd: calendar.dateComponents(parts, from: now.addingTimeInterval(20 * 60)),
                                               repeats: false)
            do {
                try center.startMonitoring(DeviceActivityName(Self.relockUsageActivity), during: usage,
                                           events: events(Self.relockUsageMinutes, prefix: Self.relockUsageActivity))
                notes.append("usage events set")
            } catch {
                notes.append("usage events refused: \(error.localizedDescription)")
            }
            // Capacity: does iOS accept the production list? Registered, recorded, then stopped at once.
            // The activities already registered share iOS's per-app limit, so record them alongside.
            let all = MediaAppGate.recheckThresholds
            let registered = center.activities.map(\.rawValue).sorted().joined(separator: ",")
            var outcome: String
            do {
                try center.startMonitoring(DeviceActivityName(Self.relockCapacityActivity), during: usage,
                                           events: events(all, prefix: Self.relockCapacityActivity))
                outcome = "accepted-\(all.count) alongside \(registered)"
            } catch {
                outcome = "refused-\(all.count) alongside \(registered)"
            }
            center.stopMonitoring([DeviceActivityName(Self.relockCapacityActivity)])
            var log = storage.read([RelockTimingEvent].self, from: MediaTunnelContract.Files.relockTiming) ?? []
            log = RelockTimingEvent.appending(RelockTimingEvent(kind: "capacity", name: Self.relockCapacityActivity,
                                                                expectedAt: nil, firedAt: Date(), outcome: outcome, seconds: nil), to: log)
            try? storage.write(log, to: MediaTunnelContract.Files.relockTiming)
            notes.append("event list \(outcome)")
        } else {
            notes.append("no media apps chosen, so no usage events")
        }
        message = "S6 started: " + notes.joined(separator: "; ") + "."
        #endif
    }
}

/// `TunnelNetworkSettingsPlan.tunnelRemoteAddress`, without importing the
/// core into the app's namespace twice.
enum TunnelNetworkSettingsPlanAddress { static let remote = "127.0.0.1" }

/// Serves one certificate file to Safari over loopback, then stops (after a
/// download or two minutes). Plain HTTP on 127.0.0.1: the file is public.
final class CertificateFileServer: @unchecked Sendable {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "still.certificate-server")

    func serve(_ body: Data) throws -> UInt16 {
        listener?.cancel()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: self?.queue ?? .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in
                var head = "HTTP/1.1 200 OK\r\n"
                head += "Content-Type: \(CertificateFile.mimeType)\r\n"
                head += "Content-Disposition: attachment; filename=\"\(CertificateFile.fileName)\"\r\n"
                head += "Content-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 2)
        guard let port = listener.port?.rawValue, port != 0 else { listener.cancel(); throw NWError.posix(.EADDRNOTAVAIL) }
        self.listener = listener
        queue.asyncAfter(deadline: .now() + 120) { [weak listener] in listener?.cancel() }
        return port
    }
}
#endif
