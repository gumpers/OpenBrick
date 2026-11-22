import CryptoKit
import Foundation

// Live readiness check for Desktop PC mode.
//
// In Desktop PC mode the phone does not tunnel anything itself. Tailscale's split DNS sends the
// X media hosts to the checkpoint on the maintainer's PC, which terminates TLS with a name-constrained
// CA the phone trusts, classifies media and blocks explicit items (Server/MediaCheckpoint). Any
// of those links can silently break: Tailscale off, split DNS missing, CA not trusted, device
// paused, PC asleep, classifier down.
//
// One request proves the whole path from this phone:
//
//     GET https://pbs.twimg.com/.openbrick/probe?n=<nonce>
//
// The checkpoint answers it locally with a JSON marker echoing the nonce
// (Server/MediaCheckpoint/checkpoint/probe.py). The real CDN cannot produce that marker, an
// untrusted CA fails TLS before any request, and an unlisted device is dropped. Nothing else
// counts as ready: a saved "Desktop PC" choice, a healthy container or a reachable PC are not
// evidence that this phone's media is filtered.

// `CheckpointReadiness` lives in CheckpointProbeRecord.swift, which is Foundation-only so the
// protection check can use it in scripts/test-portable-core.sh.

/// What the transport saw. Kept separate from URLSession so classification is testable.
public enum CheckpointProbeOutcome: Equatable, Sendable {
    case response(status: Int, body: Data)
    case failure(URLError.Code)
}

public enum CheckpointProbe {
    public static let host = "pbs.twimg.com"
    public static let path = "/.openbrick/probe"
    public static let marker = "openbrick-checkpoint"
    public static let schema = 1
    /// Bounded so an unreachable PC fails quickly instead of hanging the settings screen.
    public static let timeout: TimeInterval = 8
    /// Larger bodies are not the checkpoint's answer.
    public static let maxBodyBytes = 4096

    /// A fresh unguessable nonce: 24 random bytes, base64url without padding (32 characters).
    public static func makeNonce() -> String {
        var g = SystemRandomNumberGenerator()
        let bytes = (0..<24).map { _ in UInt8.random(in: .min ... .max, using: &g) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func url(nonce: String) -> URL {
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        c.path = path
        c.queryItems = [URLQueryItem(name: "n", value: nonce)]
        return c.url!
    }

    private struct Answer: Decodable {
        let marker: String
        let schema: Int
        let nonce: String?
        let version: String?
        let classify: Bool?
        let filtered: Bool?
        let classifier_ok: Bool?
        let config_ok: Bool?
    }

    /// Classify one outcome for the nonce that was sent.
    public static func classify(_ outcome: CheckpointProbeOutcome, nonce: String) -> CheckpointReadiness {
        switch outcome {
        case .failure(let code):
            return classify(failure: code)
        case .response(let status, let body):
            guard body.count <= maxBodyBytes,
                  let answer = try? JSONDecoder().decode(Answer.self, from: body),
                  answer.marker == marker else {
                // Anything without the marker came from somewhere other than the checkpoint.
                return .notRouted
            }
            guard status == 200, answer.schema == schema, answer.nonce == nonce,
                  let classify = answer.classify, let filtered = answer.filtered,
                  let configOK = answer.config_ok else {
                return .invalidResponse
            }
            if !configOK { return .checkpointMisconfigured }
            if !filtered { return .platformNotFiltered }
            if !classify { return .classificationOff }
            if answer.classifier_ok != true { return .classifierUnavailable }
            return .ready(version: answer.version ?? "unknown")
        }
    }

    static func classify(failure code: URLError.Code) -> CheckpointReadiness {
        switch code {
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateHasBadDate, .serverCertificateNotYetValid:
            return .certificateNotTrusted
        case .secureConnectionFailed, .networkConnectionLost, .badServerResponse:
            return .connectionRefused
        default:
            return .unreachable
        }
    }

    /// Run the probe. `send` performs the request; the default uses an ephemeral URLSession.
    public static func run(
        send: @Sendable (URLRequest) async -> CheckpointProbeOutcome = CheckpointProbe.send
    ) async -> CheckpointReadiness {
        await runReport(send: send).readiness
    }

    /// Run the probe and keep the checkpoint's diagnostic signals beside the readiness result.
    public static func runReport(
        send: @Sendable (URLRequest) async -> CheckpointProbeOutcome = CheckpointProbe.send
    ) async -> CheckpointProbeReport {
        let nonce = makeNonce()
        var request = URLRequest(url: url(nonce: nonce), cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: timeout)
        request.httpMethod = "GET"
        let outcome = await send(request)
        return CheckpointProbeReport(readiness: classify(outcome, nonce: nonce),
                                     signals: signals(outcome, nonce: nonce))
    }

    /// Ephemeral, cache-free, no cookies, no redirects: only a direct answer counts.
    @Sendable public static func send(_ request: URLRequest) async -> CheckpointProbeOutcome {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return .response(status: status, body: data.prefix(maxBodyBytes + 1))
        } catch let error as URLError {
            return .failure(error.code)
        } catch {
            return .failure(.unknown)
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}

// MARK: - Proof signals (diagnostics only)
//
// The checkpoint may add a `signals` object to its probe answer (docs/x-proof-signals.md): native-app
// attribution, the per-device coverage tripwire and a classifier canary. These are evidence for a
// later decision about X under Lock-down. They never change `CheckpointReadiness`, and nothing in the
// app reads them to unlock anything; `MediaAppGate` stays fail-closed. Answers without `signals`
// (older checkpoints) parse exactly as before.

/// Readiness plus whatever diagnostics came with it.
public struct CheckpointProbeReport: Equatable, Sendable {
    public let readiness: CheckpointReadiness
    /// Nil when the answer had no signals, or they didn't belong to this probe.
    public let signals: CheckpointSignals?
}

public struct CheckpointSignals: Equatable, Sendable {
    public static let version = 1

    /// The pinning tripwire over this device's own TLS connections for one platform.
    public struct Coverage: Equatable, Sendable {
        /// "ok", "idle" or "degraded".
        public let state: String
        public let ok: Int
        public let refused: Int
        public let windowSeconds: Int
    }

    /// Requests served through the checkpoint for one platform, by User-Agent class.
    public struct Traffic: Equatable, Sendable {
        /// Class ("x-native", "instagram-native", "browser", "media-player", "other") -> last served.
        public let lastServed: [String: Date]
        public let counts: [String: Int]
        /// Last TLS refusal on this platform. Refusals have no User-Agent, so no class.
        public let lastRefused: Date?
        public let refusedCount: Int
    }

    public struct CanaryFixture: Equatable, Sendable {
        /// First 16 hex characters of the fixture's SHA-256.
        public let fixture: String?
        /// Set when no score exists: "unavailable", "undecodable", "fixture_missing", "fixture_mismatch".
        public let verdict: String?
        public let score: Double?
        public let imageBlocked: Bool?
        /// Distinct segment windows played before the video was stopped; nil if it never was.
        public let videoBlockedAfter: Int?
        public let thumbnailPreblocks: Bool?
    }

    /// The classifier canary run through this device's own decision path.
    public struct Canary: Equatable, Sendable {
        /// "pass", "fail", "unavailable", "pending" or "off".
        public let status: String
        public let reason: String?
        public let at: Date?
        public let ageSeconds: Int?
        public let fresh: Bool
        /// The binding digest matched this probe's nonce and device.
        public let bindingVerified: Bool
        public let threshold: Double?
        public let chain: [String]
        public let videoConfirmations: Int?
        public let explicit: CanaryFixture?
        public let clean: CanaryFixture?

        /// A fresh, bound pass. Still only evidence; never a readiness verdict.
        public var passedFresh: Bool { status == "pass" && fresh && bindingVerified }
    }

    /// The checkpoint's clock when it answered. Age timestamps against this, not the phone's clock.
    public let checkpointNow: Date
    /// Pseudonym of the device policy that answered.
    public let deviceRef: String?
    public let coverage: [String: Coverage]
    public let traffic: [String: Traffic]
    public let canary: Canary?
    /// Set when the checkpoint dropped its signals to keep the answer small.
    public let error: String?

    /// Seconds since the last request from `userAgentClass` on `platform`, by the checkpoint's clock.
    public func secondsSinceServed(_ userAgentClass: String, on platform: String) -> TimeInterval? {
        traffic[platform]?.lastServed[userAgentClass].map { checkpointNow.timeIntervalSince($0) }
    }
}

extension CheckpointProbe {
    private struct SignalsEnvelope: Decodable {
        let marker: String
        let nonce: String?
        let signals: Wire?
    }

    private struct Wire: Decodable {
        let v: Int
        let now: Int?
        let device_ref: String?
        let coverage: [String: CoverageWire]?
        let traffic: [String: TrafficWire]?
        let canary: CanaryWire?
        let error: String?
    }

    private struct CoverageWire: Decodable {
        let state: String
        let ok: Int
        let refused: Int
        let window_sec: Int
    }

    private struct TrafficWire: Decodable {
        let ok: [String: Int]?
        let n: [String: Int]?
        let refused: Int?
        let refused_n: Int?
    }

    private struct FixtureWire: Decodable {
        let fixture: String?
        let verdict: String?
        let score: Double?
        let image_blocked: Bool?
        let video_blocked_after: Int?
        let thumbnail_preblocks: Bool?
    }

    private struct CanaryWire: Decodable {
        let status: String
        let reason: String?
        let at: Int?
        let age_sec: Int?
        let fresh: Bool?
        let binding: String?
        let threshold: Double?
        let chain: [String]?
        let video_confirmations: Int?
        let explicit: FixtureWire?
        let clean: FixtureWire?
    }

    /// The diagnostic signals in a probe outcome, or nil. Only an answer that carries the marker,
    /// status 200 and this probe's nonce counts; malformed signals are dropped, never guessed.
    public static func signals(_ outcome: CheckpointProbeOutcome, nonce: String) -> CheckpointSignals? {
        guard case .response(let status, let body) = outcome, status == 200, body.count <= maxBodyBytes,
              let env = try? JSONDecoder().decode(SignalsEnvelope.self, from: body),
              env.marker == marker, env.nonce == nonce,
              let w = env.signals, w.v == CheckpointSignals.version else { return nil }
        if let error = w.error {
            return CheckpointSignals(checkpointNow: Date(timeIntervalSince1970: TimeInterval(w.now ?? 0)),
                                     deviceRef: nil, coverage: [:], traffic: [:], canary: nil, error: error)
        }
        guard let now = w.now else { return nil }
        func date(_ t: Int?) -> Date? { t.map { Date(timeIntervalSince1970: TimeInterval($0)) } }
        let coverage = (w.coverage ?? [:]).mapValues {
            CheckpointSignals.Coverage(state: $0.state, ok: $0.ok, refused: $0.refused, windowSeconds: $0.window_sec)
        }
        let traffic = (w.traffic ?? [:]).mapValues {
            CheckpointSignals.Traffic(lastServed: ($0.ok ?? [:]).mapValues { Date(timeIntervalSince1970: TimeInterval($0)) },
                                      counts: $0.n ?? [:], lastRefused: date($0.refused), refusedCount: $0.refused_n ?? 0)
        }
        func fixture(_ f: FixtureWire?) -> CheckpointSignals.CanaryFixture? {
            f.map {
                .init(fixture: $0.fixture, verdict: $0.verdict, score: $0.score, imageBlocked: $0.image_blocked,
                      videoBlockedAfter: $0.video_blocked_after, thumbnailPreblocks: $0.thumbnail_preblocks)
            }
        }
        let canary = w.canary.map { c in
            CheckpointSignals.Canary(
                status: c.status, reason: c.reason, at: date(c.at), ageSeconds: c.age_sec, fresh: c.fresh ?? false,
                bindingVerified: c.binding != nil && c.binding == canaryBinding(
                    nonce: nonce, deviceRef: w.device_ref, at: c.at, status: c.status, threshold: c.threshold),
                threshold: c.threshold, chain: c.chain ?? [], videoConfirmations: c.video_confirmations,
                explicit: fixture(c.explicit), clean: fixture(c.clean))
        }
        return CheckpointSignals(checkpointNow: Date(timeIntervalSince1970: TimeInterval(now)), deviceRef: w.device_ref,
                                 coverage: coverage, traffic: traffic, canary: canary, error: nil)
    }

    /// Mirrors `canary.binding` in Server/MediaCheckpoint/checkpoint/canary.py: SHA-256 over nonce,
    /// device_ref, at, status and threshold joined by NUL, first 16 hex characters. Not a MAC.
    static func canaryBinding(nonce: String, deviceRef: String?, at: Int?, status: String, threshold: Double?) -> String {
        let parts = [nonce, deviceRef ?? "None", at.map(String.init) ?? "None", status,
                     threshold.map { "\($0)" } ?? "None"]
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\0").utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(16).description
    }
}
