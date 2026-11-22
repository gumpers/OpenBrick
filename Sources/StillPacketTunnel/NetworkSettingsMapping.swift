import Foundation
import NetworkExtension
import StillTunnelCore

public enum NetworkSettingsMappingError: Error, Equatable {
    case violations([String])
}

extension TunnelNetworkSettingsPlan {
    /// `NEPacketTunnelNetworkSettings` for this plan, following the table in
    /// `docs/TUNNEL-DESIGN.md` section 2. Refuses a plan with violations, so
    /// a default route or an empty `matchDomains` can never reach iOS.
    public func networkExtensionSettings() throws -> NEPacketTunnelNetworkSettings {
        let problems = violations
        guard problems.isEmpty else { throw NetworkSettingsMappingError.violations(problems) }
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: tunnelRemoteAddress)
        let v4 = NEIPv4Settings(addresses: ipv4.addresses.map(\.description),
                                subnetMasks: ipv4.subnetMasks.map(\.description))
        v4.includedRoutes = ipv4.includedRoutes.map {
            NEIPv4Route(destinationAddress: $0.address.description, subnetMask: $0.subnetMask.description)
        }
        v4.excludedRoutes = []
        settings.ipv4Settings = v4
        if let ipv6 {
            let v6 = NEIPv6Settings(addresses: ipv6.addresses.map(\.description),
                                    networkPrefixLengths: ipv6.networkPrefixLengths.map { NSNumber(value: $0) })
            v6.includedRoutes = ipv6.includedRoutes.map {
                NEIPv6Route(destinationAddress: $0.address.description, networkPrefixLength: NSNumber(value: $0.prefixLength))
            }
            v6.excludedRoutes = []
            settings.ipv6Settings = v6
        }
        if let dns {
            let d = NEDNSSettings(servers: dns.servers)
            d.matchDomains = dns.matchDomains
            d.matchDomainsNoSearch = dns.matchDomainsNoSearch
            settings.dnsSettings = d
        }
        if let proxy {
            let p = NEProxySettings()
            p.httpsEnabled = true
            p.httpsServer = NEProxyServer(address: proxy.host, port: Int(proxy.port))
            p.matchDomains = proxy.matchDomains
            p.excludeSimpleHostnames = true
            settings.proxySettings = p
        }
        settings.mtu = NSNumber(value: mtu)
        return settings
    }
}

extension NEPacketTunnelNetworkSettings {
    /// S4's shape: an interface address and nothing else. No routes, no DNS
    /// and no proxy, so the tunnel captures no traffic at all. Built here
    /// rather than as a `TunnelNetworkSettingsPlan`, whose checks rightly
    /// refuse a plan that captures nothing.
    public static func captureNothing() -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: TunnelNetworkSettingsPlan.tunnelRemoteAddress)
        let probe = SyntheticAddressPool()
        let v4 = NEIPv4Settings(addresses: [probe.tunnelIPv4.description], subnetMasks: ["255.255.255.255"])
        v4.includedRoutes = []
        v4.excludedRoutes = []
        settings.ipv4Settings = v4
        settings.mtu = NSNumber(value: TunnelNetworkSettingsPlan.defaultMTU)
        return settings
    }
}
