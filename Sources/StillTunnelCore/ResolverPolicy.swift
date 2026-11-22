import StillMedia

/// What the tunnel resolver does with a query name.
public enum ResolverDecision: Equatable, Sendable {
    /// A media host: answer with a synthetic address so its TCP flows enter
    /// the tunnel.
    case synthesize(platform: String)
    /// Inside an intercepted zone but not a media host (`abs.twimg.com`):
    /// the iOS layer resolves it with the real resolver and answers with
    /// the real addresses, which are outside the tunnel's routes.
    case forwardUpstream(zone: String)
    /// Outside every intercepted zone. `matchDomains` should never send
    /// such a query here; if one comes, it gets REFUSED.
    case refuse
}

/// Maps names to `ResolverDecision`s using StillMedia's tables only:
/// `InterceptionZones.all` for the zones and `PlatformTable` for the media
/// hosts. Nothing here lists a host.
public struct ResolverPolicy: Sendable {
    public let table: PlatformTable
    /// Platforms to synthesize for. Nil means every platform in the table.
    /// Hosts of a platform left out are forwarded, so they go direct.
    public let enabledPlatforms: Set<String>?

    public init(table: PlatformTable = .default, enabledPlatforms: Set<String>? = nil) {
        self.table = table
        self.enabledPlatforms = enabledPlatforms
    }

    /// The zones the resolver serves, which are the tunnel's `matchDomains`.
    public var zones: [String] { InterceptionZones.all }

    public func decide(_ name: String) -> ResolverDecision {
        let host = MediaPath.normalizeHost(name)
        guard let zone = InterceptionZones.zone(containing: host) else { return .refuse }
        // A name the CA can't put in a leaf (an underscore label, say) would
        // only fail TLS inside the tunnel, so it goes direct instead.
        guard Self.isHostName(host), let platform = table.platform(for: host),
              enabledPlatforms?.contains(platform) ?? true else { return .forwardUpstream(zone: zone) }
        return .synthesize(platform: platform)
    }

    /// Lower-case LDH labels of 1 to 63 bytes, no leading or trailing
    /// hyphen, at least two labels, at most 253 bytes, and a last label that
    /// isn't all digits. The same rule as `CertificateAuthority`'s leaf
    /// check; a test keeps the two in step.
    public static func isHostName(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !host.isEmpty, host.utf8.count <= 253, labels.count >= 2 else { return false }
        let ldh = labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D }
        }
        return ldh && !labels.last!.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }
}

/// Whether AAAA queries for media hosts get a synthetic ULA address.
public enum IPv6AnswerPolicy: Sendable {
    case synthesize
    /// NOERROR with no answers, so apps use the synthetic IPv4 address.
    case suppress
}

/// What to do with one UDP/53 payload sent to the tunnel resolver.
public enum DNSResponderAction: Sendable {
    /// Send these bytes back as the UDP reply.
    case reply([UInt8])
    /// Resolve with the real resolver, then reply with
    /// `TunnelDNSResponder.forwardedAnswer(for:addresses:ttl:)`.
    case forward(DNSQuery, zone: String)
    /// No reply: shorter than a DNS header, or a response rather than a
    /// query (answering responses could start a loop).
    case drop
}

/// Parser, policy and pool together: query bytes in, action out.
///
/// For a synthetic host: A gets the IPv4 address, AAAA gets the ULA address
/// or NODATA (`ipv6Answers`), and every other type (HTTPS, SVCB, ANY, ...)
/// gets NODATA. HTTPS records in particular would carry the real
/// `ipv4hint`/`ipv6hint` and an `h3` ALPN, which would steer the app around
/// the tunnel or to QUIC. A full pool gives SERVFAIL.
public struct TunnelDNSResponder: Sendable {
    public var policy: ResolverPolicy
    public var pool: SyntheticAddressPool
    public var ipv6Answers: IPv6AnswerPolicy

    public init(policy: ResolverPolicy = ResolverPolicy(), pool: SyntheticAddressPool,
                ipv6Answers: IPv6AnswerPolicy = .synthesize) {
        self.policy = policy
        self.pool = pool
        self.ipv6Answers = ipv6Answers
    }

    public mutating func respond(to packet: [UInt8],
                                 inUse: (SyntheticAddressPool.Assignment) -> Bool = { _ in false }) -> DNSResponderAction {
        let query: DNSQuery
        do throws(DNSWireError) {
            query = try DNSQuery(parsing: packet)
        } catch {
            guard let header = DNSMessage.header(of: packet), !header.isResponse else { return .drop }
            if case .unsupportedOpcode = error { return .reply(DNSResponse.headerOnly(replyingTo: header, rcode: .notImplemented)) }
            return .reply(DNSResponse.headerOnly(replyingTo: header, rcode: .formatError))
        }
        guard query.question.recordClass == DNSClass.internet else { return .reply(DNSResponse.refused(query)) }

        switch policy.decide(query.question.name.normalized) {
        case .refuse:
            return .reply(DNSResponse.refused(query))
        case .forwardUpstream(let zone):
            return .forward(query, zone: zone)
        case .synthesize:
            guard let assignment = pool.assign(host: query.question.name.normalized, inUse: inUse) else {
                return .reply(DNSResponse.serverFailure(query))
            }
            let ttl = pool.configuration.answerTTL
            switch query.question.type {
            case .a:
                return .reply(DNSResponse.answer(query, addresses: [.a(assignment.ipv4)], ttl: ttl))
            case .aaaa where ipv6Answers == .synthesize:
                return .reply(DNSResponse.answer(query, addresses: [.aaaa(assignment.ipv6)], ttl: ttl))
            default:
                return .reply(DNSResponse.noData(query))
            }
        }
    }

    /// True for any address inside the tunnel's synthetic ranges, reserved
    /// offsets included.
    public func isTunnelAddress(_ address: IPAddress) -> Bool {
        switch address {
        case .v4(let a): return pool.configuration.ipv4Network.contains(a)
        case .v6(let a): return pool.configuration.ipv6Network.contains(a)
        }
    }

    /// The reply to a forwarded query, given the real resolver's addresses.
    ///
    /// Addresses inside the tunnel's ranges are dropped: an upstream that
    /// already hands out `198.18.0.0/15` (fake-IP proxies do) would
    /// otherwise route a non-media host into the tunnel, where it could
    /// collide with a synthetic address. If that leaves nothing of the
    /// asked family, the reply is SERVFAIL; if upstream had nothing of that
    /// family to begin with, it's NODATA. Non-address types get NODATA.
    /// The answer is not authoritative.
    public func forwardedAnswer(for query: DNSQuery, addresses: [IPAddress], ttl: UInt32) -> [UInt8] {
        let records: [DNSAnswerData] = addresses.compactMap {
            switch $0 {
            case .v4(let a) where query.question.type == .a: return .a(a)
            case .v6(let a) where query.question.type == .aaaa: return .aaaa(a)
            default: return nil
            }
        }
        let safe = records.filter {
            switch $0 {
            case .a(let a): return !isTunnelAddress(.v4(a))
            case .aaaa(let a): return !isTunnelAddress(.v6(a))
            }
        }
        if safe.isEmpty && !records.isEmpty { return DNSResponse.serverFailure(query) }
        if safe.isEmpty { return DNSResponse.noData(query) }
        return DNSResponse.answer(query, addresses: safe, ttl: ttl, authoritative: false)
    }

    /// The reply when the real resolver says the name doesn't exist.
    public func forwardedNameError(for query: DNSQuery) -> [UInt8] { DNSResponse.nameError(query) }

    /// The reply when the real resolver fails or times out.
    public func forwardFailed(for query: DNSQuery) -> [UInt8] { DNSResponse.serverFailure(query) }
}
