import Foundation
import StillTunnelCore

/// Spike S1b's evidence (`docs/TUNNEL-DESIGN.md` section 4): what reached the
/// tunnel's resolver, what it answered, which SYNs followed, and whether the
/// extension's own lookups loop back. Host names, counts and outcomes only.
public struct DNSPathReport: Codable, Equatable, Sendable {
    public struct HostCounts: Codable, Equatable, Sendable {
        /// Keyed by `"A synthetic"`, `"AAAA forwarded-answer"`, `"HTTPS nodata"` and so on.
        public var outcomes: [String: Int] = [:]
        public var syn: [String: Int] = [:]
        public var resets = 0
    }

    /// The provider resolving a media host for itself (its future upstream
    /// connection). A synthetic answer here means a forwarding loop.
    public struct SelfLookup: Codable, Equatable, Sendable {
        public var host: String
        public var addresses: [String]
        public var synthetic: Bool
        public var error: String?
        public var seconds: Double
    }

    public var startedAt: Date
    public var updatedAt: Date
    public var candidate: DNSForwardingCandidate
    /// The physical path as the extension saw it: interface name and gateways.
    public var pathGateways: [String] = []
    /// The resolver forwarding actually used, if any.
    public var resolverUsed: String?
    public var interface: String?
    public var hosts: [String: HostCounts] = [:]
    /// Names past the cap are counted here instead.
    public var otherHosts = 0
    public var drops: [String: Int] = [:]
    public var forwardedSeconds: [Double] = []
    public var forwardedLatency: LatencySummary?
    public var selfLookups: [SelfLookup] = []
    public var lowestAvailableMemory: Int?
    public var peakFootprint: Int?
    public var packets = 0
    public var error: String?

    public init(startedAt: Date, candidate: DNSForwardingCandidate) {
        self.startedAt = startedAt
        self.updatedAt = startedAt
        self.candidate = candidate
    }
}

/// Folds pump events into a `DNSPathReport`. Not thread-safe; the pump calls
/// it on its own queue.
public final class DNSPathRecorder {
    public static let maxHosts = 256
    public static let maxForwardSamples = 2_000
    public private(set) var report: DNSPathReport
    private let pool: SyntheticAddressPool.Configuration

    public init(candidate: DNSForwardingCandidate, pool: SyntheticAddressPool.Configuration = .init(),
                now: Date = Date()) {
        self.report = DNSPathReport(startedAt: now, candidate: candidate)
        self.pool = pool
    }

    public func record(_ event: PacketPumpEvent, now: Date = Date()) {
        report.updatedAt = now
        report.packets += 1
        switch event {
        case .routed(let action, let host):
            switch action {
            case .reply(let packet):
                recordReply(packet)
            case .forwardDNS:
                break // counted when the answer comes back
            case .tcp(let info, let disposition):
                guard info.isConnectionRequest else { return }
                count(host: host ?? info.destination.description) {
                    $0.syn["\(info.destination.isV6 ? "v6" : "v4"):\(info.destinationPort) \(disposition)", default: 0] += 1
                }
            case .resetTCP(let info):
                guard info.isConnectionRequest else { return }
                count(host: host ?? "unmapped") {
                    $0.syn["\(info.destination.isV6 ? "v6" : "v4"):\(info.destinationPort) unmapped-or-closed", default: 0] += 1
                }
            case .drop(let reason):
                // Reasons embed addresses; keep the stable prefix.
                let key = reason.hasPrefix("UDP to") ? "UDP to tunnel (non-DNS)" : reason
                report.drops[key, default: 0] += 1
            }
        case .forwarded(_, let response, let seconds):
            if report.forwardedSeconds.count < Self.maxForwardSamples { report.forwardedSeconds.append(seconds * 1000) }
            report.forwardedLatency = LatencySummary(milliseconds: report.forwardedSeconds)
            recordPayload(response, forwarded: true)
        case .reset(_, let host):
            count(host: host ?? "unmapped") { $0.resets += 1 }
        }
    }

    public func noteMemory(_ reading: ProcessMemory.Reading) {
        if let a = reading.available { report.lowestAvailableMemory = min(report.lowestAvailableMemory ?? a, a) }
        if let f = reading.footprint { report.peakFootprint = max(report.peakFootprint ?? f, f) }
    }

    public func noteResolvers(seen: [String], used: String?, interface: String?) {
        report.pathGateways = seen
        report.resolverUsed = used
        report.interface = interface
    }

    public func noteSelfLookup(host: String, addresses: [String], error: String?, seconds: Double) {
        let synthetic = addresses.contains { text in
            if let v4 = IPv4Address(text) { return pool.ipv4Network.contains(v4) }
            if let v6 = IPv6Address(text) { return pool.ipv6Network.contains(v6) }
            return false
        }
        report.selfLookups.append(.init(host: host, addresses: addresses, synthetic: synthetic, error: error, seconds: seconds))
        if report.selfLookups.count > 20 { report.selfLookups.removeFirst(report.selfLookups.count - 20) }
    }

    public func noteError(_ text: String) { report.error = text }

    private func recordReply(_ packet: [UInt8]) {
        guard let info = try? IPPacket.parse(packet) else { return }
        recordPayload(Array(packet[info.payload]), forwarded: false)
    }

    private func recordPayload(_ payload: [UInt8], forwarded: Bool) {
        guard let message = try? DNSMessage(parsing: payload), let question = message.questions.first else { return }
        let outcome: String
        switch message.header.responseCode {
        case 0:
            let addresses = message.answers.compactMap { record -> Bool? in
                if record.type == .a, let a = IPv4Address(bytes: record.data) { return pool.ipv4Network.contains(a) }
                if record.type == .aaaa, let a = IPv6Address(bytes: record.data) { return pool.ipv6Network.contains(a) }
                return nil
            }
            if addresses.isEmpty { outcome = forwarded ? "forwarded-nodata" : "nodata" }
            else if addresses.allSatisfy({ $0 }) { outcome = forwarded ? "forwarded-SYNTHETIC(bug)" : "synthetic" }
            else if addresses.contains(true) { outcome = "mixed(bug)" }
            else { outcome = forwarded ? "forwarded-answer" : "real-answer" }
        case 2: outcome = forwarded ? "forwarded-servfail" : "servfail"
        case 3: outcome = forwarded ? "forwarded-nxdomain" : "nxdomain"
        case 5: outcome = "refused"
        default: outcome = "rcode-\(message.header.responseCode)"
        }
        count(host: question.name.normalized) { $0.outcomes["\(question.type) \(outcome)", default: 0] += 1 }
    }

    private func count(host: String, _ update: (inout DNSPathReport.HostCounts) -> Void) {
        if report.hosts[host] == nil && report.hosts.count >= Self.maxHosts {
            report.otherHosts += 1
            return
        }
        update(&report.hosts[host, default: .init()])
    }
}

private extension StillTunnelCore.IPAddress {
    var isV6: Bool { if case .v6 = self { return true } else { return false } }
}
