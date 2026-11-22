import XCTest
import StillMedia
@testable import StillTunnelCore

final class ResolverPolicyTests: XCTestCase {
    func testDefaultTableDecisions() {
        let p = ResolverPolicy()
        XCTAssertEqual(p.decide("pbs.twimg.com"), .synthesize(platform: "x"))
        XCTAssertEqual(p.decide("VIDEO.twimg.com."), .synthesize(platform: "x"))
        XCTAssertEqual(p.decide("abs.twimg.com"), .forwardUpstream(zone: "twimg.com"), "X app JS/CSS goes direct")
        XCTAssertEqual(p.decide("twimg.com"), .forwardUpstream(zone: "twimg.com"))
        XCTAssertEqual(p.decide("scontent-ams2-1.cdninstagram.com"), .synthesize(platform: "instagram"))
        XCTAssertEqual(p.decide("scontent.xx.fbcdn.net"), .synthesize(platform: "instagram"))
        XCTAssertEqual(p.decide("static.cdninstagram.com"), .synthesize(platform: "instagram"),
                       "the default Instagram entry is the whole zone")
        XCTAssertEqual(p.decide("api.x.com"), .refuse, "not in an intercepted zone")
        XCTAssertEqual(p.decide("api.twitter.com"), .refuse)
        XCTAssertEqual(p.decide("nottwimg.com"), .refuse)
        XCTAssertEqual(p.decide("example.com"), .refuse)
        XCTAssertEqual(p.decide(""), .refuse)
    }

    func testNarrowInstagramTableForwardsNonShardHosts() {
        let table = PlatformTable([.x, MediaPlatform(name: "instagram", hosts: MediaPlatform.instagramShardHosts)])
        let p = ResolverPolicy(table: table)
        XCTAssertEqual(p.decide("scontent-ams2-1.cdninstagram.com"), .synthesize(platform: "instagram"))
        XCTAssertEqual(p.decide("scontent.xx.fbcdn.net"), .synthesize(platform: "instagram"))
        XCTAssertEqual(p.decide("static.cdninstagram.com"), .forwardUpstream(zone: "cdninstagram.com"))
        XCTAssertEqual(p.decide("video.xx.fbcdn.net"), .forwardUpstream(zone: "fbcdn.net"))
    }

    func testDisabledPlatformsGoDirect() {
        let p = ResolverPolicy(enabledPlatforms: ["x"])
        XCTAssertEqual(p.decide("pbs.twimg.com"), .synthesize(platform: "x"))
        XCTAssertEqual(p.decide("scontent.xx.fbcdn.net"), .forwardUpstream(zone: "fbcdn.net"))
    }

    func testNamesTheCACannotCoverGoDirect() {
        let p = ResolverPolicy()
        XCTAssertEqual(p.decide("_dns.fbcdn.net"), .forwardUpstream(zone: "fbcdn.net"))
        XCTAssertEqual(p.decide("-bad.fbcdn.net"), .forwardUpstream(zone: "fbcdn.net"))
    }
}

final class TunnelDNSResponderTests: XCTestCase {
    func testMediaHostGetsASyntheticAnswer() throws {
        var r = makeResponder()
        let m = try XCTUnwrap(r.respond(to: query("pbs.twimg.com")).reply)
        XCTAssertEqual(m.header.responseCode, 0)
        XCTAssertNotEqual(m.header.flags & 0x0400, 0, "authoritative")
        XCTAssertEqual(m.answers.first?.data, [198, 18, 0, 3])
        XCTAssertEqual(m.answers.first?.ttl, 60)

        let v6 = try XCTUnwrap(r.respond(to: query("pbs.twimg.com", .aaaa)).reply)
        XCTAssertEqual(v6.answers.first?.data, IPv6Address("fd94:93ee:d913::3")!.bytes, "same offset in both families")
    }

    func testAAAACanBeSuppressed() throws {
        var r = makeResponder(ipv6: .suppress)
        let m = try XCTUnwrap(r.respond(to: query("pbs.twimg.com", .aaaa)).reply)
        XCTAssertEqual(m.header.responseCode, 0)
        XCTAssertTrue(m.answers.isEmpty)
    }

    func testOtherTypesAtMediaHostsGetNoData() throws {
        var r = makeResponder()
        for type in [DNSRecordType.https, .svcb, .any, .cname, DNSRecordType(rawValue: 16)] {
            let m = try XCTUnwrap(r.respond(to: query("video.twimg.com", type)).reply, "\(type)")
            XCTAssertEqual(m.header.responseCode, 0)
            XCTAssertTrue(m.answers.isEmpty, "\(type) must not leak real hints")
        }
    }

    func testInZoneNonMediaIsForwarded() throws {
        var r = makeResponder()
        guard case .forward(let q, let zone) = r.respond(to: query("abs.twimg.com", .https)) else {
            return XCTFail("expected forward")
        }
        XCTAssertEqual(zone, "twimg.com")
        XCTAssertEqual(q.question.type, .https)
        XCTAssertEqual(r.pool.count, 0, "forwarded names take no address")
    }

    func testOutOfZoneIsRefused() throws {
        var r = makeResponder()
        XCTAssertEqual(r.respond(to: query("api.x.com")).reply?.header.responseCode, 5)
        XCTAssertEqual(r.respond(to: query("example.com", .aaaa)).reply?.header.responseCode, 5)
    }

    func testNonInternetClassIsRefused() throws {
        var packet = query("pbs.twimg.com")
        packet[packet.count - 1] = 3 // CHAOS
        var r = makeResponder()
        XCTAssertEqual(r.respond(to: packet).reply?.header.responseCode, 5)
        XCTAssertEqual(r.pool.count, 0)
    }

    func testMalformedQueriesGetFormErrNotImpOrNothing() {
        var r = makeResponder()
        var bad = query("pbs.twimg.com")
        bad[12] = 0x40 // label length 64
        XCTAssertEqual(r.respond(to: bad).reply?.header.responseCode, 1)
        var notify = query("pbs.twimg.com")
        notify[2] = 0x20 // opcode 4
        XCTAssertEqual(r.respond(to: notify).reply?.header.responseCode, 4)
        var response = query("pbs.twimg.com")
        response[2] |= 0x80
        XCTAssertTrue(r.respond(to: response).isDrop, "never answer a response")
        XCTAssertTrue(r.respond(to: [1, 2, 3]).isDrop)
    }

    func testFullPoolGivesServFail() throws {
        var r = makeResponder(maxEntries: 1)
        XCTAssertEqual(r.respond(to: query("pbs.twimg.com")).reply?.header.responseCode, 0)
        XCTAssertEqual(r.respond(to: query("video.twimg.com")).reply?.header.responseCode, 2)
    }

    func testForwardedAnswersNeverPointIntoTheTunnel() throws {
        let r = makeResponder()
        let a = try DNSQuery(parsing: query("abs.twimg.com"))
        let real = IPv4Address(151, 101, 0, 1)
        let mixed = try DNSMessage(parsing: r.forwardedAnswer(for: a, addresses: [.v4(IPv4Address(198, 18, 0, 3)), .v4(real)], ttl: 300))
        XCTAssertEqual(mixed.answers.map(\.data), [real.bytes])
        XCTAssertEqual(mixed.header.flags & 0x0400, 0, "not authoritative")

        let fake = try DNSMessage(parsing: r.forwardedAnswer(for: a, addresses: [.v4(IPv4Address(198, 18, 7, 7))], ttl: 300))
        XCTAssertEqual(fake.header.responseCode, 2, "only tunnel addresses: SERVFAIL")

        let aaaa = try DNSQuery(parsing: query("abs.twimg.com", .aaaa))
        let ula = try DNSMessage(parsing: r.forwardedAnswer(for: aaaa, addresses: [.v6(IPv6Address("fd94:93ee:d913::99")!)], ttl: 300))
        XCTAssertEqual(ula.header.responseCode, 2)

        let none = try DNSMessage(parsing: r.forwardedAnswer(for: aaaa, addresses: [.v4(real)], ttl: 300))
        XCTAssertEqual(none.header.responseCode, 0)
        XCTAssertTrue(none.answers.isEmpty, "no AAAA upstream: NODATA")

        XCTAssertEqual(try DNSMessage(parsing: r.forwardedNameError(for: a)).header.responseCode, 3)
        XCTAssertEqual(try DNSMessage(parsing: r.forwardFailed(for: a)).header.responseCode, 2)
    }
}
