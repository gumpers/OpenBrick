import XCTest
import StillMedia
@testable import StillTunnelCore

final class NetworkPlanTests: XCTestCase {
    let v4Synthetic = IPv4Network(IPv4Address(198, 18, 0, 0), prefixLength: 16)!
    let v6Synthetic = IPv6Network(IPv6Address("fd94:93ee:d913::")!, prefixLength: 64)!

    var plans: [TunnelNetworkSettingsPlan] {
        [.syntheticAddress(), .syntheticAddress(includeIPv6: false), .proxySpike(listenerPort: 8443),
         .proxySpike(listenerPort: 8443, platforms: ["x", "instagram"])]
    }

    func testShippingPlan() {
        let plan = TunnelNetworkSettingsPlan.syntheticAddress()
        XCTAssertEqual(plan.violations, [])
        XCTAssertEqual(plan.tunnelRemoteAddress, "127.0.0.1")
        XCTAssertEqual(plan.ipv4.addresses.map(\.description), ["198.18.0.1"])
        XCTAssertEqual(plan.ipv4.subnetMasks.map(\.description), ["255.255.0.0"])
        XCTAssertEqual(plan.ipv4.includedRoutes.map(\.description), ["198.18.0.0/16"])
        XCTAssertEqual(plan.ipv6?.addresses.map(\.description), ["fd94:93ee:d913::1"])
        XCTAssertEqual(plan.ipv6?.networkPrefixLengths, [64])
        XCTAssertEqual(plan.ipv6?.includedRoutes.map(\.description), ["fd94:93ee:d913::/64"])
        XCTAssertEqual(plan.dns?.servers, ["198.18.0.2", "fd94:93ee:d913::2"])
        XCTAssertEqual(plan.dns?.matchDomains, ["twimg.com", "cdninstagram.com", "fbcdn.net"])
        XCTAssertEqual(plan.dns?.matchDomainsNoSearch, true)
        XCTAssertEqual(plan.mtu, 1500)
        XCTAssertNil(plan.proxy)

        let v4Only = TunnelNetworkSettingsPlan.syntheticAddress(includeIPv6: false)
        XCTAssertEqual(v4Only.violations, [])
        XCTAssertNil(v4Only.ipv6)
        XCTAssertEqual(v4Only.dns?.servers, ["198.18.0.2"])
    }

    func testProxySpikePlan() {
        let plan = TunnelNetworkSettingsPlan.proxySpike(listenerPort: 8443)
        XCTAssertEqual(plan.violations, [])
        XCTAssertEqual(plan.proxy, .init(host: "127.0.0.1", port: 8443, matchDomains: ["pbs.twimg.com", "video.twimg.com"]))
        XCTAssertNil(plan.dns)
        XCTAssertEqual(plan.ipv4.includedRoutes, [])
        XCTAssertEqual(TunnelNetworkSettingsPlan.proxySpike(listenerPort: 1, platforms: ["x", "instagram"]).proxy?.matchDomains,
                       ["pbs.twimg.com", "video.twimg.com", "cdninstagram.com", "fbcdn.net"])
    }

    /// The tunnel must never take the phone's other traffic.
    func testNoPlanEverIncludesADefaultRoute() {
        for plan in plans {
            for route in plan.ipv4.includedRoutes {
                XCTAssertNotEqual(route.prefixLength, 0, "\(route)")
                XCTAssertTrue(v4Synthetic.covers(route), "\(route) is outside the synthetic range")
            }
            for route in plan.ipv6?.includedRoutes ?? [] {
                XCTAssertNotEqual(route.prefixLength, 0, "\(route)")
                XCTAssertTrue(v6Synthetic.covers(route), "\(route) is outside the synthetic range")
            }
            XCTAssertFalse(plan.dns?.matchDomains.isEmpty ?? false, "empty matchDomains = default resolver")
            XCTAssertFalse(plan.dns?.matchDomains.contains("") ?? false)
            XCTAssertEqual(plan.violations, [])
        }
    }

    func testViolationsCatchDefaultRoutesAndCatchAllDNS() {
        var plan = TunnelNetworkSettingsPlan.syntheticAddress()
        plan.ipv4.includedRoutes.append(IPv4Network(IPv4Address(0), prefixLength: 0)!)
        XCTAssertTrue(plan.violations.contains("IPv4 default route 0.0.0.0/0"))

        plan = .syntheticAddress()
        plan.ipv6?.includedRoutes.append(IPv6Network(IPv6Address("::")!, prefixLength: 0)!)
        XCTAssertTrue(plan.violations.contains("IPv6 default route ::/0"))

        plan = .syntheticAddress()
        plan.ipv4.includedRoutes = [IPv4Network(IPv4Address(198, 18, 0, 0), prefixLength: 15)!]
        XCTAssertFalse(plan.violations.isEmpty, "/15 reaches past the pool")

        plan = .syntheticAddress()
        plan.dns?.matchDomains = [""]
        XCTAssertTrue(plan.violations.contains("DNS matchDomains would match everything"))

        plan = .syntheticAddress()
        plan.dns?.servers = ["8.8.8.8"]
        XCTAssertTrue(plan.violations.contains("DNS server 8.8.8.8 is not inside the tunnel routes"))

        plan = .syntheticAddress()
        plan.dns?.matchDomainsNoSearch = false
        XCTAssertFalse(plan.violations.isEmpty)

        plan = .syntheticAddress(mtu: 576)
        XCTAssertFalse(plan.violations.isEmpty)

        plan = .proxySpike(listenerPort: 1)
        plan.proxy?.matchDomains.append("example.com")
        XCTAssertTrue(plan.violations.contains("proxy domain example.com outside InterceptionZones"))
    }

    func testUDPPolicy() {
        let t = TunnelNetworkSettingsPlan.syntheticAddress().traffic
        let resolver4 = IPAddress.v4(IPv4Address(198, 18, 0, 2))
        let resolver6 = IPAddress.v6(IPv6Address("fd94:93ee:d913::2")!)
        let media = IPAddress.v4(IPv4Address(198, 18, 0, 3))
        XCTAssertEqual(t.udp(destination: resolver4, port: 53), .resolveDNS)
        XCTAssertEqual(t.udp(destination: resolver6, port: 53), .resolveDNS)
        XCTAssertEqual(t.udp(destination: media, port: 443), .dropQUIC)
        XCTAssertEqual(t.udp(destination: .v6(IPv6Address("fd94:93ee:d913::3")!), port: 443), .dropQUIC)
        XCTAssertEqual(t.udp(destination: media, port: 53), .drop)
        XCTAssertEqual(t.udp(destination: resolver4, port: 443), .drop)
        XCTAssertEqual(t.udp(destination: .v4(IPv4Address(198, 18, 0, 1)), port: 53), .drop, "the tunnel's own address")
    }

    func testTCPPolicy() {
        let t = TunnelNetworkSettingsPlan.syntheticAddress().traffic
        XCTAssertEqual(t.tcp(destination: .v4(IPv4Address(198, 18, 0, 3)), port: 443), .intercept)
        XCTAssertEqual(t.tcp(destination: .v4(IPv4Address(198, 18, 255, 254)), port: 443), .intercept)
        XCTAssertEqual(t.tcp(destination: .v4(IPv4Address(198, 18, 255, 255)), port: 443), .reset, "broadcast")
        XCTAssertEqual(t.tcp(destination: .v4(IPv4Address(198, 18, 0, 3)), port: 80), .reset)
        XCTAssertEqual(t.tcp(destination: .v4(IPv4Address(198, 18, 0, 2)), port: 53), .dnsOverTCP)
        XCTAssertEqual(t.tcp(destination: .v4(IPv4Address(198, 18, 0, 2)), port: 443), .reset)
    }
}
