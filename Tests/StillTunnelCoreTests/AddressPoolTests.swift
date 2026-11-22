import XCTest
import StillMedia
@testable import StillTunnelCore

final class AddressPoolTests: XCTestCase {
    func pool(_ clock: ManualClock, maxEntries: Int = 2_048) -> SyntheticAddressPool {
        SyntheticAddressPool(configuration: .init(maxEntries: maxEntries), clock: clock.mediaClock)
    }

    func testFirstAddressesSkipNetworkTunnelAndResolver() throws {
        var p = pool(ManualClock())
        XCTAssertEqual(p.tunnelIPv4.description, "198.18.0.1")
        XCTAssertEqual(p.resolverIPv4.description, "198.18.0.2")
        XCTAssertEqual(p.tunnelIPv6.description, "fd94:93ee:d913::1")
        XCTAssertEqual(p.resolverIPv6.description, "fd94:93ee:d913::2")
        let a = try XCTUnwrap(p.assign(host: "pbs.twimg.com"))
        XCTAssertEqual(a.ipv4.description, "198.18.0.3")
        XCTAssertEqual(a.ipv6.description, "fd94:93ee:d913::3")
        let b = try XCTUnwrap(p.assign(host: "video.twimg.com"))
        XCTAssertEqual(b.ipv4.description, "198.18.0.4")
    }

    func testMappingIsStableAndBidirectional() throws {
        var p = pool(ManualClock())
        let a = try XCTUnwrap(p.assign(host: "pbs.twimg.com"))
        XCTAssertEqual(p.assign(host: "PBS.twimg.com."), a, "normalised like StillMedia")
        XCTAssertEqual(p.host(for: .v4(a.ipv4)), "pbs.twimg.com")
        XCTAssertEqual(p.host(for: .v6(a.ipv6)), "pbs.twimg.com")
        XCTAssertEqual(p.count, 1)
        XCTAssertNil(p.host(for: .v4(IPv4Address(198, 18, 0, 9))), "unassigned")
        XCTAssertNil(p.host(for: .v4(p.resolverIPv4)), "reserved")
        XCTAssertNil(p.host(for: .v4(IPv4Address(198, 19, 0, 3))), "outside the /16")
        XCTAssertNil(p.host(for: .v6(IPv6Address("fd94:93ee:d913:0:1::3")!)), "inside the /64 but beyond 16 bits")
        XCTAssertNil(p.assign(host: ""))
        XCTAssertNil(p.assign(host: String(repeating: "a", count: 250) + ".com"))
    }

    func testFullPoolRefusesUntilAnEntryHasBeenIdleLongEnough() throws {
        let clock = ManualClock()
        var p = pool(clock, maxEntries: 2)
        let a = try XCTUnwrap(p.assign(host: "a.fbcdn.net"))
        clock.advance(10)
        _ = p.assign(host: "b.fbcdn.net")
        clock.advance(SyntheticAddressPool.Configuration.defaultReclaimAfter - 11)
        XCTAssertNil(p.assign(host: "c.fbcdn.net"), "nobody idle for 30 minutes yet")
        clock.advance(1)
        let c = try XCTUnwrap(p.assign(host: "c.fbcdn.net"))
        XCTAssertNil(p.peekAssignment(host: "a.fbcdn.net"), "least recently used went")
        XCTAssertNotNil(p.peekAssignment(host: "b.fbcdn.net"))
        XCTAssertNotEqual(c.offset, a.offset, "freed address isn't handed straight back")
        XCTAssertNil(p.peekHost(for: .v4(a.ipv4)))
    }

    func testReverseLookupsCountAsUse() throws {
        let clock = ManualClock()
        var p = pool(clock, maxEntries: 2)
        let a = try XCTUnwrap(p.assign(host: "a.fbcdn.net"))
        _ = p.assign(host: "b.fbcdn.net")
        clock.advance(1_799)
        _ = p.host(for: .v4(a.ipv4)) // a TCP flow opens to a
        clock.advance(1)
        XCTAssertNotNil(p.assign(host: "c.fbcdn.net"))
        XCTAssertNotNil(p.peekAssignment(host: "a.fbcdn.net"))
        XCTAssertNil(p.peekAssignment(host: "b.fbcdn.net"))
    }

    func testInUseAddressesAreNeverReclaimed() throws {
        let clock = ManualClock()
        var p = pool(clock, maxEntries: 2)
        let a = try XCTUnwrap(p.assign(host: "a.fbcdn.net"))
        _ = p.assign(host: "b.fbcdn.net")
        clock.advance(3_600)
        XCTAssertNotNil(p.assign(host: "c.fbcdn.net") { $0 == a })
        XCTAssertNotNil(p.peekAssignment(host: "a.fbcdn.net"))
        clock.advance(3_600)
        XCTAssertNil(p.assign(host: "d.fbcdn.net") { _ in true }, "everything busy")
    }

    func testReclaimIdleSweepsOnlyStaleEntries() {
        let clock = ManualClock()
        var p = pool(clock)
        _ = p.assign(host: "a.fbcdn.net")
        _ = p.assign(host: "b.fbcdn.net")
        clock.advance(1_000)
        _ = p.assign(host: "c.fbcdn.net")
        clock.advance(800)
        XCTAssertEqual(p.reclaimIdle(), 2)
        XCTAssertEqual(p.count, 1)
        XCTAssertNotNil(p.peekAssignment(host: "c.fbcdn.net"))
    }

    /// Run the cursor all the way round the /16: reserved offsets are never
    /// handed out, and it wraps back to the first usable one.
    func testCursorWrapsAndSkipsReservedOffsets() {
        let clock = ManualClock()
        var p = pool(clock, maxEntries: 1)
        var seen = Set<UInt16>()
        for i in 0..<SyntheticAddressPool.usableAddressCount {
            clock.advance(1_800)
            let a = p.assign(host: "h\(i).fbcdn.net")!
            XCTAssertFalse([0, 1, 2, 0xFFFF].contains(a.offset))
            seen.insert(a.offset)
        }
        XCTAssertEqual(seen.count, SyntheticAddressPool.usableAddressCount, "every usable address once")
        clock.advance(1_800)
        XCTAssertEqual(p.assign(host: "again.fbcdn.net")?.ipv4.description, "198.18.0.3")
    }

    /// The point of the two timers: an answer cached for its TTL can't
    /// outlive the mapping it names.
    func testCachedAnswersCanNeverPointAtAReassignedAddress() {
        let c = SyntheticAddressPool.Configuration()
        XCTAssertEqual(c.answerTTL, 60)
        XCTAssertEqual(c.reclaimAfter, 1_800)
        XCTAssertGreaterThanOrEqual(c.reclaimAfter, 10 * Double(c.answerTTL))
    }

    func testSizeCapMatchesTheMemoryBudget() {
        let c = SyntheticAddressPool.Configuration()
        XCTAssertEqual(c.maxEntries, 2_048)
        XCTAssertEqual(c.estimatedMaxBytes, TunnelMemoryBudget.addressPool)
    }
}

final class IPAddressTests: XCTestCase {
    func testIPv4() {
        XCTAssertEqual(IPv4Address("198.18.0.3")?.description, "198.18.0.3")
        XCTAssertNil(IPv4Address("198.18.0"))
        XCTAssertNil(IPv4Address("198.18.0.256"))
        XCTAssertNil(IPv4Address("198.18.0.03"))
        let net = IPv4Network(IPv4Address(198, 18, 0, 0), prefixLength: 16)!
        XCTAssertEqual(net.subnetMask.description, "255.255.0.0")
        XCTAssertTrue(net.contains(IPv4Address(198, 18, 255, 255)))
        XCTAssertFalse(net.contains(IPv4Address(198, 19, 0, 0)))
        XCTAssertNil(IPv4Network(IPv4Address(198, 18, 0, 1), prefixLength: 16), "host bits set")
        XCTAssertEqual(IPv4Network(IPv4Address(0), prefixLength: 0)?.subnetMask.description, "0.0.0.0")
    }

    func testIPv6TextFollowsRFC5952() {
        XCTAssertEqual(IPv6Address("fd94:93ee:d913::3")?.description, "fd94:93ee:d913::3")
        XCTAssertEqual(IPv6Address("2001:db8:0:0:1:0:0:1")?.description, "2001:db8::1:0:0:1")
        XCTAssertEqual(IPv6Address("2001:db8:0:1:1:1:1:1")?.description, "2001:db8:0:1:1:1:1:1")
        XCTAssertEqual(IPv6Address("::")?.description, "::")
        XCTAssertEqual(IPv6Address("::1")?.description, "::1")
        XCTAssertEqual(IPv6Address("FD94::")?.description, "fd94::")
        XCTAssertNil(IPv6Address("1::2::3"))
        XCTAssertNil(IPv6Address("1:2:3:4:5:6:7:8:9"))
        XCTAssertNil(IPv6Address("12345::"))
        let net = IPv6Network(IPv6Address("fd94:93ee:d913::")!, prefixLength: 64)!
        XCTAssertTrue(net.contains(IPv6Address("fd94:93ee:d913::ffff")!))
        XCTAssertFalse(net.contains(IPv6Address("fd94:93ee:d914::1")!))
        XCTAssertNil(IPv6Network(IPv6Address("fd94:93ee:d913::1")!, prefixLength: 64))
    }
}
