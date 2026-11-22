import Foundation
import XCTest
@testable import StillCertificates

final class LeafCertificateCacheTests: XCTestCase {
    func makeCache(capacity: Int = 4) throws -> (LeafCertificateCache, FakeSigner, ManualDate) {
        let signer = FakeSigner()
        let clock = ManualDate(fixedNow)
        let ca = try CertificateAuthority.generate(signer: signer, now: fixedNow)
        let cache = LeafCertificateCache(authority: ca, leafPublicKeyX963: FakeSigner(seed: 3).publicKeyX963,
                                         capacity: capacity, clock: { clock.now })
        return (cache, signer, clock)
    }

    func testHitsReuseTheLeaf() throws {
        let (cache, signer, _) = try makeCache()
        let first = try cache.certificate(for: "pbs.twimg.com")
        XCTAssertEqual(try cache.certificate(for: "pbs.twimg.com"), first)
        XCTAssertEqual(try cache.certificate(for: "PBS.twimg.com."), first, "keys are normalised")
        XCTAssertEqual(signer.signedCount, 2, "the CA and one leaf")
        XCTAssertEqual(cache.count, 1)
    }

    func testRemintsShortlyBeforeExpiry() throws {
        let (cache, signer, clock) = try makeCache()
        let first = try cache.certificate(for: "video.twimg.com")
        clock.advance(6 * 86_400 - 1) // just over a day left
        XCTAssertEqual(try cache.certificate(for: "video.twimg.com"), first)
        clock.advance(2)
        let second = try cache.certificate(for: "video.twimg.com")
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(second.notAfter, clock.now.addingTimeInterval(7 * 86_400))
        XCTAssertEqual(signer.signedCount, 3)
    }

    func testRemintsWhenTheClockGoesBack() throws {
        let (cache, signer, clock) = try makeCache()
        clock.advance(86_400)
        _ = try cache.certificate(for: "pbs.twimg.com")
        clock.advance(-2 * 3600)
        let leaf = try cache.certificate(for: "pbs.twimg.com")
        XCTAssertLessThanOrEqual(leaf.notBefore, clock.now)
        XCTAssertEqual(signer.signedCount, 3)
    }

    func testLeastRecentlyUsedHostIsEvicted() throws {
        let (cache, _, _) = try makeCache(capacity: 2)
        let a = try cache.certificate(for: "a.fbcdn.net")
        _ = try cache.certificate(for: "b.fbcdn.net")
        XCTAssertEqual(try cache.certificate(for: "a.fbcdn.net"), a) // a is now most recent
        _ = try cache.certificate(for: "c.fbcdn.net")
        XCTAssertEqual(cache.hostsLeastRecentFirst, ["a.fbcdn.net", "c.fbcdn.net"])
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
    }

    func testOutOfZoneHostsAreNotCached() throws {
        let (cache, signer, _) = try makeCache()
        XCTAssertThrowsError(try cache.certificate(for: "example.com")) {
            XCTAssertEqual($0 as? CertificateError, .hostOutsidePermittedZones("example.com"))
        }
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(signer.signedCount, 1)
    }

    func testLeafNearCAExpiryDoesNotRemintOnEveryHit() throws {
        let (cache, signer, clock) = try makeCache()
        clock.advance(cache.authority.certificate.notAfter.timeIntervalSince(clock.now) - 3600)
        let leaf = try cache.certificate(for: "pbs.twimg.com")
        XCTAssertEqual(leaf.notAfter, cache.authority.certificate.notAfter)
        XCTAssertEqual(try cache.certificate(for: "pbs.twimg.com"), leaf)
        XCTAssertEqual(signer.signedCount, 2)
    }
}

final class VPNProfileTests: XCTestCase {
    func makeProfile() throws -> (VPNProfile, CertificateAuthority) {
        let ca = try CertificateAuthority.generate(signer: FakeSigner(), now: fixedNow)
        return (VPNProfile(authority: ca.certificate), ca)
    }

    func parse(_ data: Data) throws -> [String: Any] {
        var format = PropertyListSerialization.PropertyListFormat.binary
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        XCTAssertEqual(format, .xml)
        return try XCTUnwrap(plist as? [String: Any])
    }

    func testProfileContents() throws {
        let (profile, ca) = try makeProfile()
        let top = try parse(profile.mobileconfig())
        XCTAssertEqual(top["PayloadType"] as? String, "Configuration")
        XCTAssertEqual((top["PayloadVersion"] as? NSNumber)?.intValue, 1)
        XCTAssertEqual(top["PayloadDisplayName"] as? String, "Still")
        XCTAssertEqual(top["PayloadIdentifier"] as? String, "dev.openbrick.still.phone-protection.media-filter")
        XCTAssertEqual((top["PayloadRemovalDisallowed"] as? NSNumber)?.boolValue, false)
        let description = try XCTUnwrap(top["PayloadDescription"] as? String)
        XCTAssertTrue(description.contains("twimg.com, cdninstagram.com and fbcdn.net"), description)

        let payloads = try XCTUnwrap(top["PayloadContent"] as? [[String: Any]])
        XCTAssertEqual(payloads.map { $0["PayloadType"] as? String }, ["com.apple.vpn.managed", "com.apple.security.root"])

        let vpn = payloads[0]
        XCTAssertEqual(vpn["VPNType"] as? String, "VPN")
        XCTAssertEqual(vpn["VPNSubType"] as? String, "dev.openbrick.still.phone-protection")
        XCTAssertEqual(vpn["UserDefinedName"] as? String, "Still")
        let vpnDict = try XCTUnwrap(vpn["VPN"] as? [String: Any])
        XCTAssertEqual(vpnDict["AuthenticationMethod"] as? String, "Password")
        XCTAssertEqual(vpnDict["RemoteAddress"] as? String, "127.0.0.1")
        XCTAssertEqual(vpnDict["ProviderBundleIdentifier"] as? String, "dev.openbrick.still.phone-protection.media-tunnel")
        XCTAssertEqual(vpnDict["ProviderType"] as? String, "packet-tunnel")
        XCTAssertNil(vpnDict["AuthPassword"])

        let root = payloads[1]
        XCTAssertEqual((root["PayloadContent"] as? Data).map { Array($0) }, ca.certificate.der)

        for payload in [top] + payloads {
            XCTAssertNotNil(UUID(uuidString: payload["PayloadUUID"] as? String ?? ""))
            XCTAssertEqual((payload["PayloadVersion"] as? NSNumber)?.intValue, 1)
            XCTAssertNotNil(payload["PayloadIdentifier"] as? String)
        }
        let text = String(decoding: profile.mobileconfig(), as: UTF8.self)
        XCTAssertFalse(text.contains("PRIVATE"))
        XCTAssertFalse(text.contains("Password</key>"), "no password value, only the method")
    }

    func testBundleIDsAreParameters() throws {
        let (_, ca) = try makeProfile()
        let profile = VPNProfile(authority: ca.certificate, appBundleID: "com.example.app", tunnelBundleID: "com.example.app.tunnel")
        let vpn = try XCTUnwrap((parse(profile.mobileconfig())["PayloadContent"] as? [[String: Any]])?.first)
        XCTAssertEqual(vpn["VPNSubType"] as? String, "com.example.app")
        XCTAssertEqual((vpn["VPN"] as? [String: Any])?["ProviderBundleIdentifier"] as? String, "com.example.app.tunnel")
    }

    func testUUIDsAreStableAndFollowTheCA() throws {
        let (profile, ca) = try makeProfile()
        let again = VPNProfile(authority: ca.certificate)
        XCTAssertEqual(profile.mobileconfig(), again.mobileconfig())
        let uuids = ["profile", "vpn", "ca"].map { profile.payloadUUID($0) }
        XCTAssertEqual(Set(uuids).count, 3)
        for uuid in uuids {
            let s = uuid.uuidString
            XCTAssertEqual(Array(s)[14], "8", "version 8")
            XCTAssertTrue("89AB".contains(Array(s)[19]), "RFC 9562 variant")
        }
        let otherCA = try CertificateAuthority.generate(signer: FakeSigner(), now: fixedNow)
        XCTAssertNotEqual(VPNProfile(authority: otherCA.certificate).payloadUUID("profile"), uuids[0])
    }

    func testXMLEscaping() throws {
        let doc = PropertyList.dict([("a&b", .string("<x> & y")), ("n", .array([.bool(true), .integer(-3)]))]).xmlDocument
        let parsed = try parse(Data(doc.utf8))
        XCTAssertEqual(parsed["a&b"] as? String, "<x> & y")
        XCTAssertEqual((parsed["n"] as? [Any])?.count, 2)
    }
}
