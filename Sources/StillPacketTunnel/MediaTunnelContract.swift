import Foundation

/// What the app and the `.media-tunnel` extension agree on: how a start is
/// requested, the self-check message, and when the app may call the filter
/// ready. Pure, so the rules are unit-tested on a Mac.
public enum MediaTunnelContract {
    /// True only once the whole data path (DNS, TCP, TLS, HTTP, classifier)
    /// is proven on the maintainer's phone (milestone M2). While false, no
    /// self-check can pass and the app can never record the filter ready.
    /// Changing it is a reviewed code change, never a runtime setting.
    public static let dataPathComplete = false

    /// `startVPNTunnel(options:)` key that names a spike. A start without it
    /// (including any on-demand start, which passes no options) is refused.
    public static let spikeOptionKey = "still.spike"
    /// Optional S1b forwarding candidate (`DNSForwardingCandidate.rawValue`).
    public static let dnsCandidateOptionKey = "still.spike.dns"
    /// Optional S4 model file name inside the extension bundle.
    public static let modelOptionKey = "still.spike.model"

    /// How long a self-check's end-to-end probe counts. Matches the media
    /// gate's freshness window (`MediaAppGate.freshFor` in StillCore, which this
    /// module doesn't import; `testOnIPhoneProbeWindowMatchesTheMediaGate` keeps them equal).
    public static let probeFreshFor: TimeInterval = 2 * 60
    /// How long the app waits for the extension to answer a self-check.
    public static let selfCheckTimeout: TimeInterval = 5

    /// App Group file names. Reports hold numbers, host names and outcomes
    /// only, never media bytes or URLs beyond the host.
    public enum Files {
        public static let directory = "media-tunnel"
        public static let s1bReport = "s1b-dns-path.json"
        public static let s4Report = "s4-model.json"
        public static let stopLog = "tunnel-stops.json"
        public static let monitorVPNProbe = "monitor-vpn-probe.json"
        /// Present only while the spike screen wants the monitor probe to run.
        public static let monitorProbeRequest = "monitor-vpn-probe.request"
        /// S6: when the monitor's re-lock wake-ups really fire, and whether a probe from the
        /// monitor completes (an on-device timing check).
        public static let relockTiming = "relock-timing.json"
        /// Present only while an S6 run is wanted; holds the run's start and expected interval end.
        public static let relockRequest = "relock-timing.request"
    }
}

/// The spikes this build can run. Each must be asked for by name.
public enum MediaTunnelSpike: String, Codable, Sendable, CaseIterable {
    /// S1b: synthetic-address DNS on the real network path. TCP SYNs to
    /// synthetic addresses are logged and reset; no TCP stack exists yet.
    case dnsPath = "s1b"
    /// S4: Core ML student load and prediction inside the extension, with no
    /// routes, so no traffic is captured.
    case model = "s4"
}

/// Upstream resolver candidates for S1b (`docs/TUNNEL-DESIGN.md`, open
/// question 1). Each is recorded so the note can compare them.
public enum DNSForwardingCandidate: String, Codable, Sendable, CaseIterable {
    /// No upstream: in-zone non-media names get SERVFAIL. Tests synthesis alone.
    case none
    /// `DNSServiceQueryRecord` scoped to the physical interface's index, so
    /// mDNSResponder should use that interface's resolvers, not the tunnel's.
    case scopedDNSService
    /// UDP to the physical path's gateway, pinned to that interface with
    /// `NWParameters.requiredInterface`. Works only where the router resolves.
    case gatewayUDP
}

/// What the provider does with a start request.
public enum MediaTunnelStartDecision: Equatable, Sendable {
    case refuse
    case spike(MediaTunnelSpike, dns: DNSForwardingCandidate, model: String?)

    /// Anything unrecognised, and every start without the spike key, is refused.
    public static func decide(options: [String: Any]?) -> MediaTunnelStartDecision {
        guard let raw = options?[MediaTunnelContract.spikeOptionKey] as? String,
              let spike = MediaTunnelSpike(rawValue: raw) else { return .refuse }
        let dnsRaw = options?[MediaTunnelContract.dnsCandidateOptionKey] as? String
        let dns: DNSForwardingCandidate
        if let dnsRaw {
            guard let parsed = DNSForwardingCandidate(rawValue: dnsRaw) else { return .refuse }
            dns = parsed
        } else {
            dns = DNSForwardingCandidate.none
        }
        var model: String?
        if let name = options?[MediaTunnelContract.modelOptionKey] as? String {
            // A bare file name in the bundle. No paths.
            guard name.range(of: #"^[A-Za-z0-9_-]{1,64}\.mlmodelc$"#, options: .regularExpression) != nil else { return .refuse }
            model = name
        }
        return .spike(spike, dns: dns, model: model)
    }
}

/// App to extension: "check yourself now". The nonce proves the answer came
/// from the running process in reply to this request.
public struct MediaTunnelSelfCheckRequest: Codable, Equatable, Sendable {
    public static let kind = "self-check"
    public var kind: String = MediaTunnelSelfCheckRequest.kind
    public var nonce: String

    public init(nonce: String) { self.nonce = nonce }

    public static func fresh() -> MediaTunnelSelfCheckRequest {
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in bytes.indices { bytes[i] = UInt8.random(in: .min ... .max) }
        return MediaTunnelSelfCheckRequest(nonce: bytes.map { String(format: "%02x", $0) }.joined())
    }
}

/// Extension to app. Every field is the extension's own observation.
public struct MediaTunnelSelfCheckReport: Codable, Equatable, Sendable {
    public var nonce: String
    /// `MediaTunnelContract.dataPathComplete` as compiled into the extension.
    public var dataPathComplete: Bool
    /// The CA private key was usable: a leaf was minted and signed just now.
    public var caKeyUsable: Bool
    /// The classifier is loaded and made a warm prediction.
    public var modelWarm: Bool
    /// Last time a known test image was blocked and a clean one allowed
    /// through the real interception path. Nil if never.
    public var endToEndProbePassedAt: Date?
    /// `TunnelLoadLevel` was `.normal` at the time of the check.
    public var memoryNormal: Bool
    public var checkedAt: Date
    /// The spike running, if any. A spike is never a working filter.
    public var spike: MediaTunnelSpike?

    public init(nonce: String, dataPathComplete: Bool = MediaTunnelContract.dataPathComplete, caKeyUsable: Bool,
                modelWarm: Bool, endToEndProbePassedAt: Date?, memoryNormal: Bool, checkedAt: Date = Date(),
                spike: MediaTunnelSpike?) {
        self.nonce = nonce
        self.dataPathComplete = dataPathComplete
        self.caKeyUsable = caKeyUsable
        self.modelWarm = modelWarm
        self.endToEndProbePassedAt = endToEndProbePassedAt
        self.memoryNormal = memoryNormal
        self.checkedAt = checkedAt
        self.spike = spike
    }
}

/// `NEVPNStatus`, mirrored so the rule is testable without NetworkExtension.
public enum MediaTunnelStatus: String, Codable, Sendable {
    case invalid, disconnected, connecting, connected, reasserting, disconnecting
}

/// The approved On iPhone readiness signal. The app records `ready: true` only
/// when every condition holds in one pass; anything missing, failed, stale
/// or timed out is `false`.
public enum MediaTunnelReadiness {
    public enum Failure: String, Equatable, Sendable, CaseIterable {
        case notInstalled, notEnabled, onDemandOff, notConnected
        case noSelfCheck, nonceMismatch, spikeRunning, dataPathIncomplete
        case caKeyUnusable, modelCold, probeMissing, probeStale, probeInFuture, memoryPressure
        case certificateNotTrusted
    }

    public struct Observation: Sendable {
        public var installed: Bool
        public var enabled: Bool
        public var onDemandEnabled: Bool
        public var status: MediaTunnelStatus
        public var sentNonce: String
        public var report: MediaTunnelSelfCheckReport?
        /// The app's own `SecTrustEvaluateWithError` of a test leaf, with the
        /// system's anchors only.
        public var certificateTrusted: Bool

        public init(installed: Bool, enabled: Bool, onDemandEnabled: Bool, status: MediaTunnelStatus,
                    sentNonce: String, report: MediaTunnelSelfCheckReport?, certificateTrusted: Bool) {
            self.installed = installed
            self.enabled = enabled
            self.onDemandEnabled = onDemandEnabled
            self.status = status
            self.sentNonce = sentNonce
            self.report = report
            self.certificateTrusted = certificateTrusted
        }
    }

    /// Every reason the filter isn't ready. Empty means ready.
    public static func failures(_ o: Observation, now: Date = Date()) -> [Failure] {
        var out: [Failure] = []
        if !o.installed { out.append(.notInstalled) }
        if !o.enabled { out.append(.notEnabled) }
        if !o.onDemandEnabled { out.append(.onDemandOff) }
        if o.status != .connected { out.append(.notConnected) }
        if let r = o.report {
            if r.nonce != o.sentNonce || o.sentNonce.isEmpty { out.append(.nonceMismatch) }
            if r.spike != nil { out.append(.spikeRunning) }
            if !r.dataPathComplete || !MediaTunnelContract.dataPathComplete { out.append(.dataPathIncomplete) }
            if !r.caKeyUsable { out.append(.caKeyUnusable) }
            if !r.modelWarm { out.append(.modelCold) }
            if !r.memoryNormal { out.append(.memoryPressure) }
            if let at = r.endToEndProbePassedAt {
                if at > now.addingTimeInterval(120) { out.append(.probeInFuture) }
                else if now.timeIntervalSince(at) > MediaTunnelContract.probeFreshFor { out.append(.probeStale) }
            } else {
                out.append(.probeMissing)
            }
        } else {
            out.append(.noSelfCheck)
        }
        if !o.certificateTrusted { out.append(.certificateNotTrusted) }
        return out
    }

    public static func isReady(_ o: Observation, now: Date = Date()) -> Bool { failures(o, now: now).isEmpty }

    /// A status change the app must answer with `ready: false` straight away.
    public static func statusRevokesReadiness(_ status: MediaTunnelStatus) -> Bool { status != .connected }
}

/// Why and when the tunnel stopped, written by the extension (spike S5).
public struct MediaTunnelStopRecord: Codable, Equatable, Sendable {
    /// `NEProviderStopReason.rawValue`.
    public var reason: Int
    public var reasonName: String
    public var at: Date
    public var spike: MediaTunnelSpike?
    /// Seconds from `stopTunnel` being called to the record being written.
    public var handlerSeconds: Double

    public init(reason: Int, reasonName: String, at: Date, spike: MediaTunnelSpike?, handlerSeconds: Double) {
        self.reason = reason
        self.reasonName = reasonName
        self.at = at
        self.spike = spike
        self.handlerSeconds = handlerSeconds
    }

    public static let maxEntries = 50

    public static func appending(_ record: MediaTunnelStopRecord, to existing: [MediaTunnelStopRecord]) -> [MediaTunnelStopRecord] {
        Array((existing + [record]).suffix(maxEntries))
    }
}

/// S6: one monitor wake-up during a re-lock timing run. Times and outcomes only.
public struct RelockTimingEvent: Codable, Equatable, Sendable {
    /// "intervalEnd" (back-dated one-shot interval), "threshold" (1-minute usage event),
    /// "capacity" (whether iOS accepted the production event list; recorded by the app).
    public var kind: String
    /// Event or activity name, e.g. "still.spike.relock-usage.3".
    public var name: String
    /// When it should have fired, if known (interval end). Nil for usage events.
    public var expectedAt: Date?
    public var firedAt: Date
    /// Probe from the monitor process: "marker", "no-marker", "http-<status>", "error-<URLError code>",
    /// "timeout", "skipped-locked" (a lock-down was on, so the monitor didn't wait on a probe),
    /// or nil when not attempted. For "capacity": "accepted-<n>" or "refused-<n>".
    public var outcome: String?
    public var seconds: Double?

    public init(kind: String, name: String, expectedAt: Date?, firedAt: Date, outcome: String?, seconds: Double?) {
        self.kind = kind
        self.name = name
        self.expectedAt = expectedAt
        self.firedAt = firedAt
        self.outcome = outcome
        self.seconds = seconds
    }

    /// How late the wake-up was against `expectedAt` (negative = early).
    public var lateBy: TimeInterval? { expectedAt.map { firedAt.timeIntervalSince($0) } }

    public static let maxEntries = 200

    public static func appending(_ event: RelockTimingEvent, to existing: [RelockTimingEvent]) -> [RelockTimingEvent] {
        Array((existing + [event]).suffix(maxEntries))
    }

    /// The probe outcome from a status code and body: the checkpoint's marker or not.
    public static func probeOutcome(status: Int, body: Data) -> String {
        guard status == 200 else { return "http-\(status)" }
        return body.range(of: Data("openbrick-checkpoint".utf8)) != nil ? "marker" : "no-marker"
    }
}

/// What the DeviceActivity monitor saw when it asked NetworkExtension for the
/// tunnel's status (the supervisor's question: can the monitor read it?).
public struct MonitorVPNProbe: Codable, Equatable, Sendable {
    public var at: Date
    /// `NETunnelProviderManager` was loadable in the monitor process.
    public var classAvailable: Bool
    public var errorDomain: String?
    public var errorCode: Int?
    public var managerCount: Int?
    /// `NEVPNStatus` raw values of the managers it could see.
    public var statuses: [Int]
    public var seconds: Double

    public init(at: Date, classAvailable: Bool, errorDomain: String?, errorCode: Int?, managerCount: Int?,
                statuses: [Int], seconds: Double) {
        self.at = at
        self.classAvailable = classAvailable
        self.errorDomain = errorDomain
        self.errorCode = errorCode
        self.managerCount = managerCount
        self.statuses = statuses
        self.seconds = seconds
    }
}
