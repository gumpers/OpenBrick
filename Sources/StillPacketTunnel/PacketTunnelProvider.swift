import Foundation
import NetworkExtension
import Network
import os
import StillCertificates
import StillTunnelCore

/// The `.media-tunnel` provider.
///
/// In normal use it refuses to start (`incompleteDataPath`): the data path
/// isn't finished, so it must never look like a working filter. The only
/// starts it accepts are M1 spikes the app requests by name from its spike
/// screen (`MediaTunnelStartDecision`). On-demand starts carry no options, so
/// they are refused too. A spike never reports itself ready
/// (`MediaTunnelReadiness`).
open class StillPacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    private let log = Logger(subsystem: "dev.openbrick.still.media-tunnel", category: "provider")
    private let queue = DispatchQueue(label: "still.media-tunnel.provider")
    private let storage = MediaTunnelStorage()
    private var spike: MediaTunnelSpike?
    private var pump: PacketFlowPump?
    private var recorder: DNSPathRecorder?
    private var pathMonitor: NWPathMonitor?
    private var timer: DispatchSourceTimer?
    private var startedAt = Date()

    public override init() { super.init() }

    open override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        startedAt = Date()
        switch MediaTunnelStartDecision.decide(options: options) {
        case .refuse:
            log.notice("start refused: not a named spike")
            completionHandler(TunnelStartError.incompleteDataPath)
        case .spike(.dnsPath, let candidate, _):
            spike = .dnsPath
            startDNSPathSpike(candidate: candidate, completion: completionHandler)
        case .spike(.model, _, let model):
            spike = .model
            startModelSpike(model: model, completion: completionHandler)
        }
    }

    open override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        let called = Date()
        queue.async {
            self.timer?.cancel(); self.timer = nil
            self.pathMonitor?.cancel(); self.pathMonitor = nil
            self.flushDNSReport()
            let record = MediaTunnelStopRecord(reason: reason.rawValue, reasonName: Self.name(reason), at: called,
                                               spike: self.spike, handlerSeconds: Date().timeIntervalSince(called))
            if let storage = self.storage {
                let existing = storage.read([MediaTunnelStopRecord].self, from: MediaTunnelContract.Files.stopLog) ?? []
                try? storage.write(MediaTunnelStopRecord.appending(record, to: existing), to: MediaTunnelContract.Files.stopLog)
            }
            self.log.notice("stopped: \(Self.name(reason), privacy: .public)")
            guard let pump = self.pump else { completionHandler(); return }
            self.pump = nil
            pump.stop { completionHandler() }
        }
    }

    open override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        guard let request = try? JSONDecoder().decode(MediaTunnelSelfCheckRequest.self, from: messageData),
              request.kind == MediaTunnelSelfCheckRequest.kind else { completionHandler?(nil); return }
        queue.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            completionHandler?(try? encoder.encode(self.selfCheck(nonce: request.nonce)))
        }
    }

    func selfCheck(nonce: String) -> MediaTunnelSelfCheckReport {
        MediaTunnelSelfCheck.report(nonce: nonce, storage: storage, spike: spike, available: ProcessMemory.available())
    }

    // MARK: - S1b: synthetic-address DNS on the real path

    private func startDNSPathSpike(candidate: DNSForwardingCandidate, completion: @escaping (Error?) -> Void) {
        let plan = TunnelNetworkSettingsPlan.syntheticAddress()
        let settings: NEPacketTunnelNetworkSettings
        do { settings = try plan.networkExtensionSettings() } catch { completion(error); return }
        let recorder = DNSPathRecorder(candidate: candidate)
        self.recorder = recorder
        // Find the physical path before applying settings, so forwarding has
        // an interface that isn't the tunnel.
        physicalPath { [weak self] path in
            guard let self else { return }
            let forwarder = self.forwarder(for: candidate, path: path, recorder: recorder)
            self.setTunnelNetworkSettings(settings) { error in
                self.queue.async {
                    if let error {
                        recorder.noteError("setTunnelNetworkSettings: \(error.localizedDescription)")
                        self.flushDNSReport()
                        completion(error); return
                    }
                    let pump = PacketFlowPump(flow: ApplePacketFlow(self.packetFlow), dnsForwarder: forwarder,
                                              resetsTCP: true,
                                              observer: { [weak provider = self] event in
                                                  provider?.queue.async { provider?.recorder?.record(event) }
                                              },
                                              failed: { [weak provider = self] failure in
                                                  provider?.queue.async {
                                                      provider?.recorder?.noteError("pump failed: \(failure)")
                                                      provider?.flushDNSReport()
                                                      provider?.cancelTunnelWithError(failure)
                                                  }
                                              })
                    self.pump = pump
                    pump.start { started in
                        guard started else { completion(PacketPumpFailure.invalidBatch); return }
                        completion(nil)
                        self.queue.async { self.scheduleDNSReports() }
                    }
                }
            }
        }
    }

    private func physicalPath(_ completion: @escaping (Network.NWPath?) -> Void) {
        let monitor = NWPathMonitor(prohibitedInterfaceTypes: [.other, .loopback])
        pathMonitor = monitor
        var delivered = false
        monitor.pathUpdateHandler = { [weak self] path in
            self?.queue.async {
                guard !delivered else { return }
                delivered = true
                completion(path)
            }
        }
        monitor.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 2) {
            guard !delivered else { return }
            delivered = true
            completion(nil)
        }
    }

    private func forwarder(for candidate: DNSForwardingCandidate, path: Network.NWPath?, recorder: DNSPathRecorder) -> DNSForwarder? {
        let interface = path?.availableInterfaces.first { [.wifi, .cellular, .wiredEthernet].contains($0.type) }
        let gateways = path?.gateways.compactMap { endpoint -> String? in
            if case .hostPort(let host, _) = endpoint { return "\(host)".split(separator: "%").first.map(String.init) }
            return nil
        } ?? []
        switch candidate {
        case .none:
            recorder.noteResolvers(seen: gateways, used: nil, interface: interface.map { "\($0.name) \($0.type)" })
            return nil
        case .scopedDNSService:
            guard let interface, let transport = ScopedDNSServiceTransport(interfaceIndex: UInt32(interface.index)) else {
                recorder.noteError("no physical interface for a scoped query")
                return nil
            }
            recorder.noteResolvers(seen: gateways, used: "mDNSResponder scoped to \(interface.name) (index \(interface.index))",
                                   interface: "\(interface.name) \(interface.type)")
            return DNSForwarder(transport: transport)
        case .gatewayUDP:
            guard let interface, let gateway = gateways.lazy.compactMap({ DNSUpstreamEndpoint(host: $0) }).first,
                  let transport = NetworkDNSUpstreamTransport(endpoint: gateway, requiredInterface: interface) else {
                recorder.noteError("no usable gateway on the physical interface")
                recorder.noteResolvers(seen: gateways, used: nil, interface: interface.map { "\($0.name) \($0.type)" })
                return nil
            }
            recorder.noteResolvers(seen: gateways, used: "\(gateway.host):53 via \(interface.name)",
                                   interface: "\(interface.name) \(interface.type)")
            return DNSForwarder(transport: transport)
        }
    }

    private func scheduleDNSReports() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        var ticks = 0
        timer.schedule(deadline: .now() + 3, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.recorder?.noteMemory(ProcessMemory.read())
            // The provider's own lookups, every minute: do they come back synthetic?
            if ticks % 12 == 0 {
                DispatchQueue.global(qos: .utility).async {
                    for host in ["pbs.twimg.com", "video.twimg.com"] {
                        let result = SelfLookup.resolve(host)
                        self.queue.async {
                            self.recorder?.noteSelfLookup(host: host, addresses: result.addresses, error: result.error,
                                                          seconds: result.seconds)
                        }
                    }
                }
            }
            ticks += 1
            self.flushDNSReport()
        }
        timer.resume()
        self.timer = timer
    }

    private func flushDNSReport() {
        guard let recorder, let storage else { return }
        try? storage.write(recorder.report, to: MediaTunnelContract.Files.s1bReport)
    }

    // MARK: - S4: the student in the extension, capturing nothing

    private func startModelSpike(model: String?, completion: @escaping (Error?) -> Void) {
        setTunnelNetworkSettings(NEPacketTunnelNetworkSettings.captureNothing()) { error in
            guard error == nil else { completion(error); return }
            completion(nil)
            #if canImport(CoreML)
            // One-shot; holding the provider until the probe finishes is intended.
            DispatchQueue.global(qos: .userInitiated).async {
                let name = model ?? "Student-pal6.mlmodelc"
                guard let url = Bundle.main.url(forResource: (name as NSString).deletingPathExtension, withExtension: "mlmodelc") else {
                    try? self.storage?.write(["error": "\(name) is not in the extension bundle"], to: MediaTunnelContract.Files.s4Report)
                    return
                }
                let report = ModelProbe.run(modelURL: url, deviceModel: Self.hardwareModel(),
                                            systemVersion: ProcessInfo.processInfo.operatingSystemVersionString)
                try? self.storage?.write(report, to: MediaTunnelContract.Files.s4Report)
                self.log.notice("S4 finished")
            }
            #endif
        }
    }

    static func hardwareModel() -> String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.machine", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }

    static func name(_ reason: NEProviderStopReason) -> String {
        switch reason {
        case .none: return "none"
        case .userInitiated: return "userInitiated"
        case .providerFailed: return "providerFailed"
        case .noNetworkAvailable: return "noNetworkAvailable"
        case .unrecoverableNetworkChange: return "unrecoverableNetworkChange"
        case .providerDisabled: return "providerDisabled"
        case .authenticationCanceled: return "authenticationCanceled"
        case .configurationFailed: return "configurationFailed"
        case .idleTimeout: return "idleTimeout"
        case .configurationDisabled: return "configurationDisabled"
        case .configurationRemoved: return "configurationRemoved"
        case .superceded: return "superceded"
        case .userLogout: return "userLogout"
        case .userSwitch: return "userSwitch"
        case .connectionFailed: return "connectionFailed"
        case .sleep: return "sleep"
        case .appUpdate: return "appUpdate"
        case .internalError: return "internalError"
        @unknown default: return "unknown(\(reason.rawValue))"
        }
    }
}

/// The extension's own observations. Until M2 there is no classifier and no
/// end-to-end probe in the extension, so those fields are honestly false and
/// nil. Separate from the provider because `NEPacketTunnelProvider` can only
/// be created inside an extension process (outside one its `init` returns nil).
public enum MediaTunnelSelfCheck {
    public static func report(nonce: String, storage: MediaTunnelStorage?, spike: MediaTunnelSpike?,
                              available: Int?) -> MediaTunnelSelfCheckReport {
        var caKeyUsable = false
        if let storage, let authority = try? storage.loadAuthority(), let leafKey = try? SecKeyCertificateSigner.ephemeral(),
           (try? authority.issueLeaf(for: "pbs.twimg.com", publicKeyX963: leafKey.publicKeyX963)) != nil {
            caKeyUsable = true
        }
        let level = available.map(TunnelLoadLevel.forAvailableMemory) ?? .critical
        return MediaTunnelSelfCheckReport(nonce: nonce, caKeyUsable: caKeyUsable, modelWarm: false,
                                          endToEndProbePassedAt: nil, memoryNormal: level == .normal, spike: spike)
    }
}

public enum TunnelStartError: Error, Equatable {
    case incompleteDataPath
}
