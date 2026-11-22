import Foundation
import XCTest
import StillMedia
@testable import StillCertificates
@testable import StillTunnelCore

/// Well-formed but meaningless signatures: these tests read structure only.
final class StructureSigner: CertificateSigner, @unchecked Sendable {
    let publicKeyX963: [UInt8] = [0x04] + (0..<64).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }

    func sign(_ tbs: [UInt8]) throws -> [UInt8] {
        DER.sequence(DER.integer(unsigned: [0x80] + Array(repeating: 1, count: 31)),
                     DER.integer(unsigned: Array(repeating: 2, count: 32)))
    }
}

/// StillMedia's table is the only host list. These tests fail if the
/// resolver, the network settings plan and the CA's name constraints ever
/// stop agreeing with it, or with each other.
final class ConsistencyTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_793_000_000)

    /// The dNSName subtrees actually written into a freshly minted CA.
    func caNameConstraints() throws -> [String] {
        let ca = try CertificateAuthority.generate(signer: StructureSigner(), now: now)
        let tbs = try DERElement(parsing: ca.certificate.der).children()[0].children()
        let extensions = try XCTUnwrap(tbs.last).children()[0].children()
        let oid = DERElement(tag: DER.Tag.objectIdentifier, content: Array(DER.oid(OID.nameConstraints).dropFirst(2)))
        let ext = try XCTUnwrap(extensions.first { try $0.children()[0] == oid })
        let value = try XCTUnwrap(ext.children().last)
        let permitted = try DERElement(parsing: value.content).children()[0].children()
        return try permitted.map { String(decoding: try $0.children()[0].content, as: UTF8.self) }
    }

    /// One concrete name per host pattern, covering every pattern kind.
    func sampleHosts(_ patterns: [HostPattern]) -> [String] {
        patterns.flatMap { pattern -> [String] in
            switch pattern {
            case .exact(let host): return [host]
            case .zone(let zone): return ["media-1.\(zone)", "a.b.\(zone)"]
            case .labelPrefix(let prefix, let zone): return ["\(prefix)-ams2-1.\(zone)", "\(prefix).xx.\(zone)"]
            }
        }
    }

    var allPatterns: [HostPattern] { PlatformTable.default.platforms.flatMap(\.hosts) + MediaPlatform.instagramShardHosts }

    func testZoneListsAreIdenticalEverywhere() throws {
        let zones = InterceptionZones.all
        XCTAssertFalse(zones.isEmpty)
        XCTAssertEqual(CertificateAuthority.permittedZones, zones)
        XCTAssertEqual(try caNameConstraints(), zones, "CA certificate DER")
        XCTAssertEqual(ResolverPolicy().zones, zones)
        XCTAssertEqual(TunnelNetworkSettingsPlan.syntheticAddress().dns?.matchDomains, zones)
    }

    func testEveryMediaHostIsSynthesizedAndCanGetALeaf() throws {
        let ca = try CertificateAuthority.generate(signer: StructureSigner(), now: now)
        let policy = ResolverPolicy(table: PlatformTable(PlatformTable.default.platforms + [
            MediaPlatform(name: "instagram-shards", hosts: MediaPlatform.instagramShardHosts),
        ]))
        for host in sampleHosts(allPatterns) {
            guard case .synthesize = policy.decide(host) else { return XCTFail("\(host) not synthesized") }
            XCTAssertNoThrow(try ca.issueLeaf(for: host, publicKeyX963: StructureSigner().publicKeyX963, now: now), host)
            XCTAssertNotNil(InterceptionZones.zone(containing: host), host)
        }
    }

    func testEveryZoneHoldsAMediaHost() {
        for zone in InterceptionZones.all {
            XCTAssertTrue(allPatterns.contains { pattern in
                switch pattern {
                case .exact(let host): return InterceptionZones.zone(containing: host) == zone
                case .zone(let z), .labelPrefix(_, let z): return InterceptionZones.zone(containing: z) == zone
                }
            }, "\(zone) has no media host: drop it from the zones, the CA and matchDomains")
        }
    }

    func testOutOfZoneNamesAreRefusedByBoth() throws {
        let ca = try CertificateAuthority.generate(signer: StructureSigner(), now: now)
        for host in ["api.x.com", "example.com", "nottwimg.com", "twimg.com.evil.net", "instagram.com"] {
            XCTAssertEqual(ResolverPolicy().decide(host), .refuse, host)
            XCTAssertThrowsError(try ca.issueLeaf(for: host, publicKeyX963: StructureSigner().publicKeyX963, now: now), host)
        }
    }

    /// The resolver synthesizes only names the CA would sign, so no
    /// synthetic flow can fail TLS for want of a leaf.
    func testHostNameRuleMatchesTheCA() {
        let corpus = ["pbs.twimg.com", "a-b.fbcdn.net", "_x.fbcdn.net", "-a.fbcdn.net", "a-.fbcdn.net", "A.fbcdn.net",
                      "fbcdn", "1.2.3.4", "a.123", "a..fbcdn.net", "", String(repeating: "a", count: 64) + ".fbcdn.net",
                      Array(repeating: "abcdefghi", count: 26).joined(separator: ".") + ".net", "x*.fbcdn.net"]
        for name in corpus {
            let ca = (try? CertificateAuthority.checkedHost(name)) == name
            XCTAssertEqual(ResolverPolicy.isHostName(name), ca, name)
        }
    }

    /// The App Store app installs the tunnel with NETunnelProviderManager
    /// and delivers no profile. `VPNProfile` is for contributor and
    /// self-hosted builds only; it should still name the same address.
    func testTunnelRemoteAddressMatchesTheContributorVPNProfile() throws {
        let ca = try CertificateAuthority.generate(signer: StructureSigner(), now: now)
        let profile = String(decoding: VPNProfile(authority: ca.certificate).mobileconfig(), as: UTF8.self)
        XCTAssertTrue(profile.contains("<key>RemoteAddress</key>\n\t\t\t\t<string>\(TunnelNetworkSettingsPlan.tunnelRemoteAddress)</string>"),
                      profile)
    }
}
