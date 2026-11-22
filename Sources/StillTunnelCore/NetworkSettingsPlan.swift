import StillMedia

/// Plain data the iOS layer turns into `NEPacketTunnelNetworkSettings`.
/// Field names follow the NetworkExtension classes they map to.
///
/// Two shapes:
/// - `syntheticAddress`: the shipping design (plan 2.1, option 2). Routes
///   only the synthetic ranges, and points the intercepted zones' DNS at
///   the tunnel resolver.
/// - `proxySpike`: spike S1 (plan 2.1, option 1). No routes and no DNS;
///   `NEProxySettings` sends matching hosts to a loopback listener in the
///   extension.
///
/// Neither ever routes anything outside the synthetic ranges, and
/// `violations` checks that, so the tunnel can't capture the phone's
/// other traffic by mistake.
public struct TunnelNetworkSettingsPlan: Equatable, Sendable {
    public struct IPv4: Equatable, Sendable {
        public var addresses: [IPv4Address]
        public var subnetMasks: [IPv4Address]
        public var includedRoutes: [IPv4Network]
    }

    public struct IPv6: Equatable, Sendable {
        public var addresses: [IPv6Address]
        public var networkPrefixLengths: [Int]
        public var includedRoutes: [IPv6Network]
    }

    /// `NEDNSSettings`.
    public struct DNS: Equatable, Sendable {
        public var servers: [String]
        public var matchDomains: [String]
        /// True: the zones are not added as search domains.
        public var matchDomainsNoSearch: Bool
    }

    /// `NEProxySettings`, HTTPS only.
    public struct Proxy: Equatable, Sendable {
        public var host: String
        public var port: UInt16
        public var matchDomains: [String]
    }

    /// `NETunnelNetworkSettings(tunnelRemoteAddress:)`. The tunnel has no
    /// server; the app saves the same value as
    /// `NETunnelProviderProtocol.serverAddress` when it installs the tunnel
    /// with `NETunnelProviderManager`.
    public static let tunnelRemoteAddress = "127.0.0.1"
    /// Design default, to be measured in S1 against larger values (fewer
    /// packets per image versus bigger lwIP buffers).
    public static let defaultMTU = 1500
    public static let mtuRange = 1280...9000

    public var tunnelRemoteAddress: String
    public var ipv4: IPv4
    public var ipv6: IPv6?
    public var dns: DNS?
    public var proxy: Proxy?
    public var mtu: Int
    public var traffic: TrafficPolicy

    /// The shipping shape, from the pool's ranges and `InterceptionZones`.
    public static func syntheticAddress(pool: SyntheticAddressPool.Configuration = .init(), includeIPv6: Bool = true,
                                        mtu: Int = defaultMTU) -> TunnelNetworkSettingsPlan {
        let probe = SyntheticAddressPool(configuration: pool, clock: MediaClock { 0 })
        var servers = [probe.resolverIPv4.description]
        if includeIPv6 { servers.append(probe.resolverIPv6.description) }
        return TunnelNetworkSettingsPlan(
            tunnelRemoteAddress: tunnelRemoteAddress,
            ipv4: IPv4(addresses: [probe.tunnelIPv4], subnetMasks: [pool.ipv4Network.subnetMask],
                       includedRoutes: [pool.ipv4Network]),
            ipv6: includeIPv6 ? IPv6(addresses: [probe.tunnelIPv6], networkPrefixLengths: [pool.ipv6Network.prefixLength],
                                     includedRoutes: [pool.ipv6Network]) : nil,
            dns: DNS(servers: servers, matchDomains: InterceptionZones.all, matchDomainsNoSearch: true),
            proxy: nil,
            mtu: mtu,
            traffic: TrafficPolicy(pool: pool, resolver: includeIPv6 ? [.v4(probe.resolverIPv4), .v6(probe.resolverIPv6)]
                                                                     : [.v4(probe.resolverIPv4)]))
    }

    /// Spike S1: a loopback HTTPS proxy for the media hosts of `platforms`.
    /// `NEProxySettings.matchDomains` matches a domain and its subdomains,
    /// so an exact host stays exact, a zone pattern becomes its zone, and a
    /// label-prefix pattern (`scontent*.fbcdn.net`) can only widen to its
    /// zone. The interface still needs an address, but there are no routes
    /// and no DNS settings.
    public static func proxySpike(listenerPort: UInt16, table: PlatformTable = .default,
                                  platforms: Set<String> = ["x"], mtu: Int = defaultMTU) -> TunnelNetworkSettingsPlan {
        var domains: [String] = []
        for platform in table.platforms where platforms.contains(platform.name) {
            for pattern in platform.hosts {
                let domain: String
                switch pattern {
                case .exact(let host): domain = host
                case .zone(let zone), .labelPrefix(_, let zone): domain = zone
                }
                if !domains.contains(domain) { domains.append(domain) }
            }
        }
        let pool = SyntheticAddressPool.Configuration()
        let probe = SyntheticAddressPool(configuration: pool, clock: MediaClock { 0 })
        return TunnelNetworkSettingsPlan(
            tunnelRemoteAddress: tunnelRemoteAddress,
            ipv4: IPv4(addresses: [probe.tunnelIPv4], subnetMasks: [IPv4Address(255, 255, 255, 255)], includedRoutes: []),
            ipv6: nil,
            dns: nil,
            proxy: Proxy(host: "127.0.0.1", port: listenerPort, matchDomains: domains),
            mtu: mtu,
            traffic: TrafficPolicy(pool: pool, resolver: []))
    }

    /// Everything wrong with the plan. Empty means the iOS layer may apply it.
    public var violations: [String] {
        var out: [String] = []
        let v4Range = traffic.ipv4Network
        let v6Range = traffic.ipv6Network
        for route in ipv4.includedRoutes {
            if route.prefixLength == 0 { out.append("IPv4 default route \(route)") }
            if !v4Range.covers(route) { out.append("IPv4 route \(route) outside \(v4Range)") }
        }
        for route in ipv6?.includedRoutes ?? [] {
            if route.prefixLength == 0 { out.append("IPv6 default route \(route)") }
            if !v6Range.covers(route) { out.append("IPv6 route \(route) outside \(v6Range)") }
        }
        if ipv4.addresses.count != ipv4.subnetMasks.count { out.append("IPv4 addresses and masks differ in count") }
        if let ipv6, ipv6.addresses.count != ipv6.networkPrefixLengths.count {
            out.append("IPv6 addresses and prefix lengths differ in count")
        }
        if !Self.mtuRange.contains(mtu) { out.append("MTU \(mtu) outside \(Self.mtuRange)") }
        if tunnelRemoteAddress != Self.tunnelRemoteAddress { out.append("tunnelRemoteAddress is not \(Self.tunnelRemoteAddress)") }

        if let dns {
            // An empty matchDomains list, or an empty-string entry, would make
            // the tunnel resolver the phone's default resolver.
            if dns.matchDomains.isEmpty || dns.matchDomains.contains("") { out.append("DNS matchDomains would match everything") }
            if dns.matchDomains != InterceptionZones.all { out.append("DNS matchDomains differ from InterceptionZones.all") }
            if !dns.matchDomainsNoSearch { out.append("matchDomains would become search domains") }
            for server in dns.servers {
                let routed: Bool
                if let a = IPv4Address(server) {
                    routed = ipv4.includedRoutes.contains { $0.contains(a) }
                } else if let a = IPv6Address(server) {
                    routed = (ipv6?.includedRoutes ?? []).contains { $0.contains(a) }
                } else {
                    routed = false
                }
                if !routed { out.append("DNS server \(server) is not inside the tunnel routes") }
            }
            if proxy != nil { out.append("proxy and DNS interception together") }
        }
        if let proxy {
            if !ipv4.includedRoutes.isEmpty || !(ipv6?.includedRoutes ?? []).isEmpty { out.append("proxy plan has routes") }
            if proxy.matchDomains.isEmpty || proxy.matchDomains.contains("") { out.append("proxy matchDomains would match everything") }
            for domain in proxy.matchDomains where InterceptionZones.zone(containing: domain) == nil {
                out.append("proxy domain \(domain) outside InterceptionZones")
            }
            if proxy.host != "127.0.0.1" { out.append("proxy host is not loopback") }
        }
        if dns == nil && proxy == nil { out.append("plan captures nothing") }
        return out
    }
}

/// What happens to a UDP datagram entering the tunnel.
public enum UDPDisposition: Equatable, Sendable {
    /// UDP/53 to the resolver: answer with `TunnelDNSResponder`.
    case resolveDNS
    /// UDP/443 to a synthetic address: drop silently, so QUIC gives up and
    /// the app uses TCP (Alt-Svc is stripped and HTTPS records get NODATA,
    /// so apps shouldn't try QUIC in the first place).
    case dropQUIC
    /// Anything else. Nothing legitimate sends it.
    case drop
}

/// What happens to a TCP SYN entering the tunnel.
public enum TCPDisposition: Equatable, Sendable {
    /// Port 443 at an assigned synthetic address: accept, terminate TLS,
    /// run the media engine.
    case intercept
    /// TCP/53 to the resolver. Answers never set TC, so a stub shouldn't
    /// fall back to TCP, but if one does the iOS layer can serve it with
    /// the same responder (two-byte length prefix, RFC 1035 4.2.2).
    case dnsOverTCP
    /// Reply RST.
    case reset
}

/// UDP and TCP rules for packets that reach the tunnel. Only synthetic
/// addresses are routed here, so this only sorts the tunnel's own traffic.
public struct TrafficPolicy: Equatable, Sendable {
    public static let httpsPort: UInt16 = 443
    public static let dnsPort: UInt16 = 53

    public let ipv4Network: IPv4Network
    public let ipv6Network: IPv6Network
    public let resolverAddresses: [IPAddress]

    public init(pool: SyntheticAddressPool.Configuration, resolver: [IPAddress]) {
        ipv4Network = pool.ipv4Network
        ipv6Network = pool.ipv6Network
        resolverAddresses = resolver
    }

    func isSynthetic(_ a: IPAddress) -> Bool {
        guard !resolverAddresses.contains(a) else { return false }
        let offset: UInt16
        switch a {
        case .v4(let v4):
            guard ipv4Network.contains(v4) else { return false }
            offset = UInt16(truncatingIfNeeded: v4.value)
        case .v6(let v6):
            guard ipv6Network.contains(v6), v6.low <= 0xFFFF else { return false }
            offset = UInt16(v6.low)
        }
        return !SyntheticAddressPool.reservedOffsets.contains(offset)
    }

    public func udp(destination: IPAddress, port: UInt16) -> UDPDisposition {
        if resolverAddresses.contains(destination) && port == Self.dnsPort { return .resolveDNS }
        if isSynthetic(destination) && port == Self.httpsPort { return .dropQUIC }
        return .drop
    }

    public func tcp(destination: IPAddress, port: UInt16) -> TCPDisposition {
        if resolverAddresses.contains(destination) && port == Self.dnsPort { return .dnsOverTCP }
        if isSynthetic(destination) && port == Self.httpsPort { return .intercept }
        return .reset
    }
}
