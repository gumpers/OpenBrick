#if STILL_MEDIA_TUNNEL && os(iOS) && STILL_DEVELOPER_TOOLS
import SwiftUI
import StillPacketTunnel

/// M1 spike screen (development builds of the phone app only). Every action
/// here is explicit; nothing on this screen runs by itself.
struct MediaTunnelSpikeView: View {
    @ObservedObject var tunnel: MediaTunnelController
    @Environment(\.dismiss) private var dismiss
    @State private var candidate: DNSForwardingCandidate = .scopedDNSService
    @State private var model = "Student-pal6.mlmodelc"
    @State private var refresh = Date()

    private var storage: MediaTunnelStorage? { tunnel.storage }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Test build only. The tunnel never filters anything here and never marks the media filter ready. Starting it turns any other VPN, including Tailscale, off.")
                        .font(.footnote)
                }
                Section("VPN configuration") {
                    row("Installed", tunnel.installed ? "Yes" : "No")
                    row("Status", tunnel.status.rawValue)
                    row("On demand", tunnel.onDemand ? "On" : "Off")
                    Button("Save configuration") { Task { await tunnel.install() } }
                    Button("Stop tunnel", role: .destructive) { tunnel.stop() }
                        .disabled(tunnel.status == .disconnected || tunnel.status == .invalid)
                    Button("Remove configuration", role: .destructive) { Task { await tunnel.remove() } }
                        .disabled(!tunnel.installed)
                }
                Section("S1b · DNS path") {
                    Picker("Forwarding", selection: $candidate) {
                        ForEach(DNSForwardingCandidate.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Button("Start S1b") { tunnel.start(.dnsPath, dns: candidate) }.disabled(!tunnel.installed)
                    if let report = storage?.read(DNSPathReport.self, from: MediaTunnelContract.Files.s1bReport) {
                        s1b(report)
                    }
                }
                Section("S3 · Certificate") {
                    row("Key", tunnel.caStorage.map { $0 == .secureEnclave ? "Secure Enclave" : "Keychain" } ?? "None")
                    row("Fingerprint", tunnel.caFingerprint ?? "–")
                    Button("Create certificate") { tunnel.createCertificate() }.disabled(tunnel.caFingerprint != nil)
                    Button("Open in Safari to install") { tunnel.openCertificateInSafari() }.disabled(tunnel.caFingerprint == nil)
                    if let url = tunnel.certificateFileURL() { ShareLink("Save to Files", item: url) }
                    Button("Check full trust") { tunnel.trustCheck() }
                    if let trust = tunnel.trust {
                        row("Trusted", trust.trusted ? "Yes" : "No")
                        if let error = trust.error { Text(error).font(.caption2).foregroundStyle(.secondary) }
                    }
                }
                Section("S4 · Model in the extension") {
                    TextField("Model file", text: $model).font(.footnote.monospaced())
                    Button("Start S4") { tunnel.start(.model, model: model) }.disabled(!tunnel.installed)
                    if let data = storage.flatMap({ try? Data(contentsOf: $0.url(MediaTunnelContract.Files.s4Report)) }),
                       let text = String(data: data, encoding: .utf8) {
                        Text(text).font(.caption2.monospaced()).textSelection(.enabled)
                    }
                }
                Section("S5 · Stop and shield") {
                    let stops = storage?.read([MediaTunnelStopRecord].self, from: MediaTunnelContract.Files.stopLog) ?? []
                    ForEach(Array(stops.suffix(5).enumerated()), id: \.offset) { _, stop in
                        row(stop.at.formatted(date: .omitted, time: .standard), "\(stop.reasonName) · \(String(format: "%.3f", stop.handlerSeconds)) s")
                    }
                    let events = storage?.read([MediaTunnelController.StatusEvent].self, from: MediaTunnelController.statusEventsFile) ?? []
                    ForEach(Array(events.suffix(8).enumerated()), id: \.offset) { _, e in
                        row(e.at.formatted(date: .omitted, time: .standard), "\(e.status.rawValue) · app \(e.appState)")
                    }
                    Button("Ask the monitor to read VPN status") { tunnel.requestMonitorProbe() }
                    if let probe = storage?.read(MonitorVPNProbe.self, from: MediaTunnelContract.Files.monitorVPNProbe) {
                        row("Monitor saw", probe.classAvailable
                            ? (probe.errorDomain.map { "error \($0) \(probe.errorCode ?? 0)" } ?? "\(probe.managerCount ?? 0) managers, statuses \(probe.statuses)")
                            : "NETunnelProviderManager unavailable")
                    }
                }
                Section("S6 · Media gate re-lock timing") {
                    Button("Start re-lock timing run") { tunnel.requestRelockTiming() }
                    let timing = storage?.read([RelockTimingEvent].self, from: MediaTunnelContract.Files.relockTiming) ?? []
                    ForEach(Array(timing.suffix(10).enumerated()), id: \.offset) { _, e in
                        row(e.firedAt.formatted(date: .omitted, time: .standard),
                            "\(e.kind) \(e.name.split(separator: ".").last ?? "") · late \(e.lateBy.map { String(format: "%.0f s", $0) } ?? "–") · \(e.outcome ?? "–") \(e.seconds.map { String(format: "%.1f s", $0) } ?? "")")
                    }
                }
                Section("Readiness (On iPhone)") {
                    Button("Run readiness check") { Task { await tunnel.checkReadiness() } }
                    if let check = tunnel.lastSelfCheck {
                        row("Extension CA key", check.caKeyUsable ? "Usable" : "Not usable")
                        row("Data path complete", check.dataPathComplete ? "Yes" : "No")
                    }
                    ForEach(tunnel.lastFailures, id: \.self) { Text($0.rawValue).font(.caption.monospaced()) }
                }
                if let message = tunnel.message {
                    Section { Text(message).font(.footnote) }
                }
                if let export = exportURL() {
                    Section { ShareLink("Export spike results (numbers only)", item: export) }
                }
            }
            .id(refresh)
            .refreshable { await tunnel.reload(); tunnel.refreshCertificate(); refresh = Date() }
            .navigationTitle("Media tunnel spikes")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await tunnel.reload() }
        }
    }

    @ViewBuilder private func s1b(_ r: DNSPathReport) -> some View {
        row("Updated", r.updatedAt.formatted(date: .omitted, time: .standard))
        row("Interface", r.interface ?? "–")
        row("Resolver", r.resolverUsed ?? "none")
        if let error = r.error { Text(error).font(.caption).foregroundStyle(.red) }
        ForEach(r.hosts.keys.sorted().prefix(12), id: \.self) { host in
            let c = r.hosts[host]!
            VStack(alignment: .leading) {
                Text(host).font(.caption.bold())
                Text(c.outcomes.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
                    .font(.caption2.monospaced())
                if !c.syn.isEmpty || c.resets > 0 {
                    Text("SYN " + c.syn.map { "\($0.key)=\($0.value)" }.joined(separator: " ") + " RST=\(c.resets)")
                        .font(.caption2.monospaced())
                }
            }
        }
        ForEach(Array(r.selfLookups.suffix(4).enumerated()), id: \.offset) { _, l in
            row("Self lookup \(l.host)", l.synthetic ? "LOOPS (synthetic)" : (l.error ?? l.addresses.prefix(2).joined(separator: ", ")))
        }
        if let latency = r.forwardedLatency { row("Forwarding p50/p95", String(format: "%.0f / %.0f ms", latency.p50, latency.p95)) }
        if let low = r.lowestAvailableMemory { row("Lowest available", "\(low >> 20) MiB") }
        if let peak = r.peakFootprint { row("Peak footprint", "\(peak >> 20) MiB") }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack { Text(label); Spacer(); Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
            .font(.footnote)
    }

    /// One folder of the JSON reports, for the go/no-go notes.
    private func exportURL() -> URL? {
        guard let storage else { return nil }
        let names = [MediaTunnelContract.Files.s1bReport, MediaTunnelContract.Files.s4Report, MediaTunnelContract.Files.stopLog,
                     MediaTunnelContract.Files.monitorVPNProbe, MediaTunnelController.statusEventsFile,
                     MediaTunnelContract.Files.relockTiming]
        var bundle: [String: Any] = [:]
        for name in names {
            if let data = try? Data(contentsOf: storage.url(name)), let json = try? JSONSerialization.jsonObject(with: data) {
                bundle[name] = json
            }
        }
        guard !bundle.isEmpty, let data = try? JSONSerialization.data(withJSONObject: bundle, options: [.prettyPrinted, .sortedKeys])
        else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("openbrick-spikes.json")
        try? data.write(to: url, options: .atomic)
        return url
    }
}
#endif
