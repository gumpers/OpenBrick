import Foundation

// Framework-independent models for the DNS protection probe.
//
// The phone's DNS is meant to flow through AdGuard Home on the PC over Tailscale: the system
// resolver should be the tailnet resolver (100.100.100.100), which forwards to the PC. AdGuard's
// own logs cannot see that first hop, and when Tailscale DNS is off or unreachable the filter is
// silently bypassed. These types describe one on-device observation of that path and the bounded
// ledger of recent observations. Nothing here touches the network; `DNSProtectionProbe` in the
// app layer performs the lookups and hands results in as a `DNSProbeSample`.

/// Fixed names and addresses that define "the filter DNS path".
public enum FilterDNS {
    /// Tailscale's tailnet resolver. When MagicDNS is on, the OS lists this as its nameserver.
    public static let tailscaleResolver = "100.100.100.100"
    /// The PC running AdGuard Home, by tailnet IP. iOS may list the configured nameserver directly.
    public static let pcResolver = "configured filter resolver"
    /// A canary name supplied by a future operator configuration. No personal hostname is embedded.
    public static let tailnetCanary = "tailnet-canary.invalid"
    /// A public name used to confirm that ordinary resolution still works at all.
    public static let publicCanary = "www.apple.com"
    /// Resolver addresses that count as "the filter". Either means DNS reaches AdGuard Home.
    /// Empty until an operator supplies a filter-owned resolver configuration.
    public static let acceptedResolvers: Set<String> = []

    /// A resolver set is "filter" when its FIRST entry is one of the accepted addresses. The OS
    /// tries nameservers in order, so a filter address listed second is not protection.
    public static func isFilter(resolvers: [String]) -> Bool {
        guard let first = resolvers.first else { return false }
        return acceptedResolvers.contains(first.trimmingCharacters(in: .whitespaces))
    }
}

/// One probe observation. Timings are milliseconds for a single `getaddrinfo` of each canary.
public struct DNSProbeSample: Codable, Equatable, Sendable {
    public var at: Date
    /// Whether the first system resolver was one of `FilterDNS.acceptedResolvers`.
    public var resolverIsFilter: Bool
    /// The system resolver addresses as dotted / colon strings, in OS order. Empty when unreadable.
    public var resolvers: [String]
    /// Lookup time for the tailnet canary, or `nil` when it failed or timed out.
    public var tailnetMs: Double?
    /// Lookup time for the public canary, or `nil` when it failed or timed out.
    public var publicMs: Double?
    public var tailnetOK: Bool
    public var publicOK: Bool

    public init(at: Date = Date(), resolverIsFilter: Bool, resolvers: [String],
                tailnetMs: Double?, publicMs: Double?, tailnetOK: Bool, publicOK: Bool) {
        self.at = at
        self.resolverIsFilter = resolverIsFilter
        self.resolvers = resolvers
        self.tailnetMs = tailnetMs
        self.publicMs = publicMs
        self.tailnetOK = tailnetOK
        self.publicOK = publicOK
    }
}

/// What one sample says about the filter DNS path. `active` is the only state that counts as
/// protection; everything else is "unverified" in Still's voice.
public enum DNSProtectionVerdict: String, Codable, Sendable {
    /// First resolver is the filter and the tailnet canary resolved.
    case active
    /// The OS is not sending DNS to the filter. Tailscale DNS is probably off.
    case resolverNotFilter
    /// The resolver looks right but the tailnet name did not resolve: PC or tunnel unreachable.
    case tailnetUnreachable
    /// No sample yet, or the resolver list could not be read.
    case unknown

    public static func verdict(for sample: DNSProbeSample?) -> DNSProtectionVerdict {
        guard let sample else { return .unknown }
        // Resolver choice plus a MagicDNS lookup cannot prove that the destination filter saw the request.
        // Keep the result unverified until a configured filter-owned canary is added.
        if sample.resolverIsFilter { return sample.tailnetOK ? .unknown : .tailnetUnreachable }
        // An empty resolver list means the check could not run, not that the filter is off.
        return sample.resolvers.isEmpty ? .unknown : .resolverNotFilter
    }

    /// Short status line in Still's voice.
    public var headline: String {
        switch self {
        case .active: return "Filter DNS active"
        case .resolverNotFilter: return "DNS is not going through the filter"
        case .tailnetUnreachable: return "Filter DNS unreachable"
        case .unknown: return "DNS protection unverified"
        }
    }
}

/// Bounded ring of recent samples, newest last. 288 samples is about 24 hours at a 5-minute cadence.
public struct DNSProbeLog: Codable, Equatable, Sendable {
    /// File name inside the App Group container.
    public static let fileName = "dns-probe.json"
    public static let maxSamples = 288
    /// Consecutive tailnet failures that count as a sustained drop rather than a blip.
    public static let dropThreshold = 3

    public var samples: [DNSProbeSample]

    public init(samples: [DNSProbeSample] = []) {
        self.samples = samples
    }

    public static func encode(_ log: DNSProbeLog) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(log)
    }

    public static func decode(_ data: Data) throws -> DNSProbeLog {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DNSProbeLog.self, from: data)
    }

    /// Returns this log with `sample` appended, trimmed to `maxSamples` oldest-first.
    public func appending(_ sample: DNSProbeSample) -> DNSProbeLog {
        var next = samples
        next.append(sample)
        if next.count > Self.maxSamples { next.removeFirst(next.count - Self.maxSamples) }
        return DNSProbeLog(samples: next)
    }

    public var latest: DNSProbeSample? { samples.last }

    public var verdict: DNSProtectionVerdict { DNSProtectionVerdict.verdict(for: latest) }

    /// How many of the most recent samples, counting back from the newest, failed the tailnet lookup.
    public var consecutiveTailnetFailures: Int {
        var count = 0
        for sample in samples.reversed() {
            if sample.tailnetOK { break }
            count += 1
        }
        return count
    }

    /// Median tailnet lookup time over the last `n` samples that actually returned a timing.
    public func medianTailnetMs(last n: Int) -> Double? {
        guard n > 0 else { return nil }
        let timings = samples.suffix(n).compactMap(\.tailnetMs).sorted()
        guard !timings.isEmpty else { return nil }
        let middle = timings.count / 2
        return timings.count.isMultiple(of: 2) ? (timings[middle - 1] + timings[middle]) / 2 : timings[middle]
    }
}
