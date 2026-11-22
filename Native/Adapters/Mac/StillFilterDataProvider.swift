#if os(macOS)
import Foundation
import NetworkExtension
import Network
import StillCore
import Darwin
import Security

/// Apple-supported interception. No payload logging, TLS decryption or certificate changes.
final class StillFilterDataProvider: NEFilterDataProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: SharedPolicySnapshot?
    /// Tighten now and strict hours, from the app's tighten.json (StillCore `DesktopSiteRules`).
    /// Unlike the policy, an unreadable file isn't replaced by the last good one: it reads as fully
    /// tightened, the same as the app shows it, until the key clears it.
    private var tighten: DesktopTightenRead = .missing
    private var buffers: [UUID: Data] = [:]
    private var timer: DispatchSourceTimer?
    private var directory: URL?
    private var signature: String = ""
    private let reloadQueue = DispatchQueue(label: "still.native-policy")
    /// Signing identifiers by audit token, so each process is looked up once. Bounded.
    private var identifiers: [Data: String] = [:]
    /// The web scope worked out for one minute of one read of tighten.json, so each new flow doesn't
    /// redo it. `tightenGeneration` moves on with every read.
    private var tightenGeneration = 0
    private var scopeCache: (generation: Int, minute: Int, scope: DesktopWebScope)?
    /// Heartbeat state, accessed on `reloadQueue` only (desktop parity, Mac step 4).
    private var filterStartedAt: Date?
    private var filterStartedAwake: TimeInterval?
    /// What the previous instance last wrote, copied into every sample of this one.
    private var previousHeartbeat: DesktopHeartbeatPrevious?
    /// Set by `stopFilter`, so a start completing late never writes "running" after a stop.
    private var stopped = false
    private var lastHeartbeatWrite = Date.distantPast
    private var heartbeatActive = false

    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        // The system may start the same provider object again after a stop.
        reloadQueue.sync { stopped = false; previousHeartbeat = nil }
        do {
            // A system extension can run as root. Do not accidentally read root's separate
            // Group Container while the host saved the user's policy in its own container.
            guard let identifier = Bundle.main.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String,
                  let path = filterConfiguration.vendorConfiguration?["stillSharedDirectory"] as? String else { throw AdapterInputError.invalidPolicy }
            let supplied = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            guard supplied.path == path, supplied.lastPathComponent == identifier,
                  supplied.deletingLastPathComponent().lastPathComponent == "Group Containers",
                  (try supplied.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).isDirectory == true,
                  (try supplied.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw AdapterInputError.invalidPolicy }
            directory = supplied
            let loaded = try SharedPolicySnapshot.load(directory: supplied)
            let tightened = Self.readTighten(directory: supplied)
            lock.lock(); snapshot = loaded; tighten = tightened; tightenGeneration += 1; lock.unlock()
            let timer = DispatchSource.makeTimerSource(queue: reloadQueue)
            timer.schedule(deadline: .now() + 1, repeating: 1)
            timer.setEventHandler { [weak self] in self?.reloadIfChanged() }
            self.timer = timer; timer.resume()
            // Apple normally excludes loopback from the default action. Explicitly route
            // only loopback TCP to our synthetic probe gate; ordinary loopback is allowed.
            let loop4 = NENetworkRule(destinationNetworkEndpoint: .hostPort(host: "127.0.0.1", port: .any), prefix: 32, protocol: .TCP)
            let loop6 = NENetworkRule(destinationNetworkEndpoint: .hostPort(host: "::1", port: .any), prefix: 128, protocol: .TCP)
            let settings = NEFilterSettings(rules: [NEFilterRule(networkRule: loop4, action: .filterData), NEFilterRule(networkRule: loop6, action: .filterData)], defaultAction: .filterData)
            apply(settings) { [weak self] error in
                if error != nil {
                    self?.timer?.cancel(); self?.timer = nil
                } else {
                    self?.reloadQueue.async {
                        guard let self, !self.stopped else { return }
                        if case .readable(let old) = DesktopHeartbeatRead.fromDisk(directory: supplied) {
                            self.previousHeartbeat = old.asPrevious
                        }
                        let clock = DesktopClock.now()
                        self.heartbeatActive = true
                        self.filterStartedAt = clock.wall
                        self.filterStartedAwake = clock.awakeSeconds
                        self.writeHeartbeat(running: true, directory: supplied)
                    }
                }
                completionHandler(error)
            }
        } catch { completionHandler(error) }
    }
    override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        timer?.cancel(); timer = nil
        reloadQueue.sync {
            self.stopped = true
            if self.heartbeatActive, let dir = self.directory {
                self.heartbeatActive = false
                self.writeHeartbeat(running: false, directory: dir)
            }
        }
        lock.lock(); snapshot = nil; buffers.removeAll(); tighten = .missing; identifiers.removeAll(); scopeCache = nil; lock.unlock()
        completionHandler()
    }
    private func current() -> SharedPolicySnapshot? { lock.lock(); defer { lock.unlock() }; return snapshot }
    /// What a tighten or strict hours block now, on this Mac's wall clock. Worked out once a minute.
    private func webScope(at now: Date) -> DesktopWebScope {
        let minute = Int(now.timeIntervalSince1970 / 60)
        lock.lock()
        if let cache = scopeCache, cache.generation == tightenGeneration, cache.minute == minute { lock.unlock(); return cache.scope }
        let read = tighten, generation = tightenGeneration
        lock.unlock()
        let scope = DesktopSiteRules.webScope(read, now: now, calendar: .autoupdatingCurrent)
        lock.lock(); if generation == tightenGeneration { scopeCache = (generation, minute, scope) }; lock.unlock()
        return scope
    }
    /// The ordinary policy plus whatever a tighten or strict hours block now.
    private func blocks(_ host: String, flow: NEFilterFlow, state: SharedPolicySnapshot) -> Bool {
        let now = Date()
        let scope = webScope(at: now)
        // Which app is asking only matters for "every site in browsers", so it's only looked up then.
        let app = scope.blockWeb ? sourceApp(flow) : nil
        return DesktopSiteRules.decide(host, sourceApp: app, scope: scope,
                                       policy: state.policy, engine: state.engine, at: now).action == .block
    }
    private func decision(_ host: String, flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        guard let state = current() else { return .allow() }
        return blocks(host, flow: flow, state: state) ? .drop() : .allow()
    }
    /// The signing identifier of the app responsible for the flow (`sourceAppIdentifier` is iOS only).
    /// Nil when it can't be found, which `DesktopBrowsers` treats as a browser.
    private func sourceApp(_ flow: NEFilterFlow) -> String? {
        guard let token = flow.sourceAppAuditToken else { return nil }
        lock.lock(); let cached = identifiers[token]; lock.unlock()
        if let cached { return cached }
        guard let found = Self.signingIdentifier(auditToken: token) else { return nil }
        lock.lock(); if identifiers.count >= 1024 { identifiers.removeAll() }; identifiers[token] = found; lock.unlock()
        return found
    }
    static func signingIdentifier(auditToken: Data) -> String? {
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit: auditToken] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, [], &information) == errSecSuccess,
              let values = information as? [String: Any] else { return nil }
        return values[kSecCodeInfoIdentifier as String] as? String
    }
    /// Only "no such file" reads as missing. Anything else that stops a read (a symbolic link, no
    /// permission, too big, not decodable) reads as `.unreadable`, never as missing.
    static func readTighten(directory: URL) -> DesktopTightenRead {
        DesktopTightenRead.fromDisk(directory: directory)
    }
    /// Reread tighten.json. A file removed by hand while it protected something stays unreadable.
    private func reloadTighten(directory: URL) {
        let read = Self.readTighten(directory: directory)
        lock.lock(); tighten = read.following(tighten, now: Date()); tightenGeneration += 1; lock.unlock()
    }
    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        if let probe = probeVerdict(flow) { return probe }
        if let socket = flow as? NEFilterSocketFlow, let endpoint = socket.remoteFlowEndpoint,
           case let .hostPort(host, _) = endpoint, ["127.0.0.1", "::1"].contains(String(describing: host)) { return .allow() }
        // Before any hostname: a browser while every site is blocked, and a browser's QUIC while any
        // site is, so neither its own DNS, QUIC nor an encrypted hello gets round a tighten.
        let scope = webScope(at: Date())
        if !scope.isEmpty {
            var isQUIC = false
            if let socket = flow as? NEFilterSocketFlow, socket.socketProtocol == IPPROTO_UDP,
               let endpoint = socket.remoteFlowEndpoint, case let .hostPort(_, port) = endpoint { isQUIC = port.rawValue == 443 }
            // The app is looked up only when it can matter, so most connections cost no code-signing lookup.
            if scope.blockWeb || isQUIC,
               DesktopSiteRules.dropsBeforeHostname(scope: scope, sourceApp: sourceApp(flow), isQUIC: isQUIC) { return .drop() }
        }
        if let host = flow.url?.host, !NetworkPrelude.isIPAddress(host) { return decision(host, flow: flow) }
        guard let socket = flow as? NEFilterSocketFlow else { return .allow() }
        if let host = socket.remoteHostname, !NetworkPrelude.isIPAddress(host) { return decision(host, flow: flow) }
        guard socket.socketProtocol == IPPROTO_TCP else { return .allow() }
        lock.lock(); let capacityAvailable = buffers.count < 512; lock.unlock()
        guard capacityAvailable else { return .allow() } // Bounded fail-open; never freeze the owner offline.
        return .filterDataVerdict(withFilterInbound: false, peekInboundBytes: 0, filterOutbound: true, peekOutboundBytes: 4096)
    }
    private func probeVerdict(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict? {
        guard let socket = flow as? NEFilterSocketFlow,
              let endpoint = socket.remoteFlowEndpoint, case let .hostPort(host, endpointPort) = endpoint,
              ["127.0.0.1", "::1"].contains(String(describing: host)),
              let directory,
              let data = try? Data(contentsOf: directory.appendingPathComponent("probe.json")), data.count <= 4096,
              let plan = try? JSONDecoder().decode(NativeProbePlan.self, from: data), plan.valid() else { return nil }
        let port = endpointPort.rawValue
        if port == plan.allowPort { return .allow() }
        guard port == plan.denyPort, let state = current(), let fingerprint = try? PolicyFingerprint.value(state.policy) else { return nil }
        let receipt = NativeProbeReceipt(nonce: plan.nonce, policyFingerprint: fingerprint)
        if let bytes = try? JSONEncoder().encode(receipt) { try? bytes.write(to: directory.appendingPathComponent("probe-receipt.json"), options: .atomic) }
        return .drop()
    }
    override func handleOutboundData(from flow: NEFilterFlow, readBytesStartOffset offset: Int, readBytes: Data) -> NEFilterDataVerdict {
        guard let state = current() else { return .allow() }
        lock.lock()
        if buffers[flow.identifier] == nil && buffers.count >= 512 { lock.unlock(); return .allow() }
        var data = buffers[flow.identifier] ?? Data()
        if offset == 0 { data = readBytes }
        else if offset == data.count { data.append(readBytes) }
        else { buffers.removeValue(forKey: flow.identifier); lock.unlock(); return .allow() }
        if data.count > NetworkPrelude.maximumBytes { buffers.removeValue(forKey: flow.identifier); lock.unlock(); return .allow() }
        buffers[flow.identifier] = data
        lock.unlock()
        switch NetworkPrelude.inspect(data) {
        case .hostname(let host, _):
            discard(flow)
            return blocks(host, flow: flow, state: state) ? .drop() : .allow()
        case .needMore:
            if data.count >= NetworkPrelude.maximumBytes { discard(flow); return .allow() }
            return NEFilterDataVerdict(passBytes: 0, peekBytes: min(4096, NetworkPrelude.maximumBytes - data.count))
        case .unavailable:
            discard(flow)
            // Unknown binary traffic, ECH and unavailable metadata are explicit coverage gaps.
            // Fail open rather than disrupt unrelated protocols or silently disable connectivity.
            return .allow()
        }
    }
    override func handleOutboundDataComplete(for flow: NEFilterFlow) -> NEFilterDataVerdict { discard(flow); return .allow() }
    private func discard(_ flow: NEFilterFlow) { lock.lock(); buffers.removeValue(forKey: flow.identifier); lock.unlock() }
    private func reloadIfChanged() {
        guard let directory else { return }
        if heartbeatActive {
            let now = Date()
            if abs(now.timeIntervalSince(lastHeartbeatWrite)) >= DesktopHeartbeatSample.interval {
                writeHeartbeat(running: true, directory: directory)
            }
        }
        let paths = ["preferences.json", "pack.json", TightenFile.fileName]
        let next = paths.map { name in
            let attributes = try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path)
            return "\(attributes?[.modificationDate] ?? "missing"):\(attributes?[.size] ?? 0)"
        }.joined(separator: "|")
        guard next != signature else { return }
        reloadTighten(directory: directory)
        do {
            let loaded = try SharedPolicySnapshot.load(directory: directory)
            lock.lock(); snapshot = loaded; lock.unlock(); signature = next
        } catch { /* Keep the last good immutable policy. No destinations or raw errors are retained. */ }
    }
    /// Atomic heartbeat write on `reloadQueue`. Timestamps and monotonic uptime only.
    private func writeHeartbeat(running: Bool, directory: URL) {
        let clock = DesktopClock.now()
        let sample = DesktopHeartbeatSample(clock: clock, running: running, startedAt: filterStartedAt,
                                            startedAwakeSeconds: filterStartedAwake, previous: previousHeartbeat)
        guard let bytes = try? DesktopHeartbeatSample.encode(sample) else { return }
        let target = directory.appendingPathComponent(DesktopHeartbeatSample.fileName)
        if (try? bytes.write(to: target, options: .atomic)) != nil {
            lastHeartbeatWrite = clock.wall
        }
    }
}
#endif
