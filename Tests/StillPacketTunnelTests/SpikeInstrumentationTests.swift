import XCTest
import NetworkExtension
import Darwin
@testable import StillTunnelCore
@testable import StillPacketTunnel

final class SpikeInstrumentationTests: XCTestCase {
    // MARK: Settings mapping

    func testSyntheticPlanMapsOnlyTheTunnelRanges() throws {
        let settings = try TunnelNetworkSettingsPlan.syntheticAddress().networkExtensionSettings()
        XCTAssertEqual(settings.tunnelRemoteAddress, "127.0.0.1")
        let v4 = try XCTUnwrap(settings.ipv4Settings)
        XCTAssertEqual(v4.includedRoutes?.map(\.destinationAddress), ["198.18.0.0"])
        XCTAssertEqual(v4.includedRoutes?.map(\.destinationSubnetMask), ["255.255.0.0"])
        XCTAssertEqual(v4.excludedRoutes?.count, 0)
        let v6 = try XCTUnwrap(settings.ipv6Settings)
        XCTAssertEqual(v6.includedRoutes?.count, 1)
        XCTAssertEqual(v6.includedRoutes?.first?.destinationNetworkPrefixLength, 64)
        let dns = try XCTUnwrap(settings.dnsSettings)
        XCTAssertEqual(dns.matchDomains, ["twimg.com", "cdninstagram.com", "fbcdn.net"].filter { dns.matchDomains?.contains($0) == true })
        XCTAssertFalse(dns.matchDomains?.contains("") ?? true)
        XCTAssertTrue(dns.matchDomainsNoSearch)
        XCTAssertNil(settings.proxySettings)
        XCTAssertEqual(settings.mtu, 1500)
    }

    func testCaptureNothingHasNoRoutesNoDNSNoProxy() throws {
        let settings = NEPacketTunnelNetworkSettings.captureNothing()
        XCTAssertEqual(settings.ipv4Settings?.includedRoutes?.count, 0)
        XCTAssertNil(settings.ipv6Settings)
        XCTAssertNil(settings.dnsSettings)
        XCTAssertNil(settings.proxySettings)
    }

    func testAPlanWithViolationsIsNeverApplied() {
        var plan = TunnelNetworkSettingsPlan.syntheticAddress()
        plan.ipv4.includedRoutes.append(IPv4Network(IPv4Address(0, 0, 0, 0), prefixLength: 0)!)
        XCTAssertThrowsError(try plan.networkExtensionSettings())
        var empty = TunnelNetworkSettingsPlan.syntheticAddress()
        empty.dns?.matchDomains = []
        XCTAssertThrowsError(try empty.networkExtensionSettings())
    }

    // MARK: DNS response builder through the validator

    private func query(_ host: String, type: DNSRecordType = .a) throws -> DNSQuery {
        try DNSQuery(parsing: DNSQuery.build(id: 7, name: DNSName(host)!, type: type))
    }

    func testScopedAnswerWithCNAMEChainPassesValidation() throws {
        let raw = DNSQuery.build(id: 7, name: DNSName("abs.twimg.com")!, type: .a)
        let cname = try XCTUnwrap(DNSResponseBuilder.encode(name: "cs2.wac.edgecastcdn.net"))
        let bytes = try XCTUnwrap(DNSResponseBuilder.response(to: raw, rcode: 0, answers: [
            .init(name: "abs.twimg.com.", type: DNSRecordType.cname.rawValue, ttl: 600, data: cname),
            .init(name: "cs2.wac.edgecastcdn.net.", type: DNSRecordType.a.rawValue, ttl: 120, data: [93, 184, 220, 70]),
        ]))
        let message = try DNSMessage(parsing: bytes)
        XCTAssertEqual(message.answers.count, 2)
        XCTAssertEqual(message.answers[0].canonicalName?.normalized, "cs2.wac.edgecastcdn.net")
        let responder = TunnelDNSResponder(pool: SyntheticAddressPool())
        let validated = DNSForwardingValidator.response(for: try query("abs.twimg.com"), upstream: bytes, responder: responder,
                                                         expectedID: 7)
        let answer = try DNSMessage(parsing: validated)
        XCTAssertEqual(answer.header.responseCode, 0)
        XCTAssertEqual(answer.answers.compactMap { $0.type == .a ? $0.data : nil }, [[93, 184, 220, 70]])
    }

    func testScopedAnswerAliasingAMediaHostFailsClosed() throws {
        let raw = DNSQuery.build(id: 7, name: DNSName("abs.twimg.com")!, type: .a)
        let bytes = try XCTUnwrap(DNSResponseBuilder.response(to: raw, rcode: 0, answers: [
            .init(name: "abs.twimg.com", type: DNSRecordType.cname.rawValue, ttl: 60,
                  data: DNSResponseBuilder.encode(name: "pbs.twimg.com")!),
            .init(name: "pbs.twimg.com", type: DNSRecordType.a.rawValue, ttl: 60, data: [1, 2, 3, 4]),
        ]))
        let responder = TunnelDNSResponder(pool: SyntheticAddressPool())
        let validated = DNSForwardingValidator.response(for: try query("abs.twimg.com"), upstream: bytes, responder: responder,
                                                         expectedID: 7)
        XCTAssertEqual(try DNSMessage(parsing: validated).header.responseCode, 2, "SERVFAIL, not the real pbs address")
    }

    func testNameErrorAndNameCodec() throws {
        let raw = DNSQuery.build(id: 9, name: DNSName("gone.twimg.com")!, type: .aaaa)
        let bytes = try XCTUnwrap(DNSResponseBuilder.response(to: raw, rcode: 3, answers: []))
        XCTAssertEqual(try DNSMessage(parsing: bytes).header.responseCode, 3)
        XCTAssertEqual(DNSResponseBuilder.decodeName(DNSResponseBuilder.encode(name: "a.b.c.")!), "a.b.c")
        XCTAssertNil(DNSResponseBuilder.decodeName([3, 97, 98]))
        XCTAssertNil(DNSResponseBuilder.encode(name: String(repeating: "x", count: 64) + ".com"))
    }

    // MARK: Recorder and pump

    private final class FakeFlow: PacketFlowIO {
        private let lock = NSLock()
        private var pending: (([Data], [NSNumber]) -> Void)?
        var onRead: (() -> Void)?
        var onWrite: (([Data], [NSNumber]) -> Void)?
        func read(_ completion: @escaping ([Data], [NSNumber]) -> Void) {
            lock.lock(); pending = completion; lock.unlock()
            onRead?()
        }
        func write(_ packets: [Data], protocols: [NSNumber]) -> Bool { onWrite?(packets, protocols); return true }
        func deliver(_ packets: [Data]) {
            lock.lock(); let callback = pending; pending = nil; lock.unlock()
            callback?(packets, packets.map { _ in NSNumber(value: AF_INET) })
        }
    }

    private func dnsPacket(_ host: String, type: DNSRecordType = .a) -> Data {
        let query = DNSQuery.build(id: 0x1234, name: DNSName(host)!, type: type)
        return Data(IPPacket.udp(from: .v4(IPv4Address(198, 18, 0, 1)), port: 1234,
                                 to: .v4(IPv4Address(198, 18, 0, 2)), port: 53, payload: query)!)
    }

    private func syn(to destination: StillTunnelCore.IPv4Address, port: UInt16 = 443) -> Data {
        var tcp: [UInt8] = [0xc0, 1, UInt8(port >> 8), UInt8(truncatingIfNeeded: port), 0, 0, 0, 1, 0, 0, 0, 0,
                            0x50, 0x02, 0xff, 0xff, 0, 0, 0, 0]
        let total = 20 + tcp.count
        var ip: [UInt8] = [0x45, 0, UInt8(total >> 8), UInt8(truncatingIfNeeded: total), 0, 0, 0x40, 0, 64, 6, 0, 0,
                           198, 18, 0, 1] + destination.bytes
        let pseudo = Array(ip[12..<20]) + [0, 6, 0, UInt8(tcp.count)]
        let sum = IPPacket.checksum(pseudo + tcp)
        tcp[16] = UInt8(sum >> 8); tcp[17] = UInt8(truncatingIfNeeded: sum)
        let ipSum = IPPacket.checksum(ip)
        ip[10] = UInt8(ipSum >> 8); ip[11] = UInt8(truncatingIfNeeded: ipSum)
        return Data(ip + tcp)
    }

    func testS1bPumpResetsSYNsAndTheRecorderCountsByHost() throws {
        let flow = FakeFlow()
        let recorder = DNSPathRecorder(candidate: .none)
        let lock = NSLock()
        var reads = 0
        let readyForSecond = expectation(description: "second read")
        let readyForThird = expectation(description: "third read")
        let firstRead = expectation(description: "first read")
        flow.onRead = {
            lock.lock(); reads += 1; let n = reads; lock.unlock()
            if n == 1 { firstRead.fulfill() } else if n == 2 { readyForSecond.fulfill() } else if n == 3 { readyForThird.fulfill() }
        }
        var written: [[UInt8]] = []
        flow.onWrite = { packets, _ in lock.lock(); written += packets.map { Array($0) }; lock.unlock() }
        let pump = PacketFlowPump(flow: flow, resetsTCP: true,
                                  observer: { event in lock.lock(); recorder.record(event); lock.unlock() },
                                  failed: { _ in XCTFail("pump failed") })
        pump.start { XCTAssertTrue($0) }
        wait(for: [firstRead], timeout: 2)
        flow.deliver([dnsPacket("pbs.twimg.com"), dnsPacket("pbs.twimg.com", type: .https), dnsPacket("api.x.com")])
        wait(for: [readyForSecond], timeout: 2)
        // pbs.twimg.com got the first synthetic address after the resolver's own.
        flow.deliver([syn(to: IPv4Address(198, 18, 0, 3)), syn(to: IPv4Address(198, 18, 0, 3), port: 80),
                      dnsPacket("abs.twimg.com")])
        wait(for: [readyForThird], timeout: 2)
        let stopped = expectation(description: "stopped")
        pump.stop { stopped.fulfill() }
        wait(for: [stopped], timeout: 2)

        lock.lock(); defer { lock.unlock() }
        let report = recorder.report
        let pbs = try XCTUnwrap(report.hosts["pbs.twimg.com"])
        XCTAssertEqual(pbs.outcomes["A synthetic"], 1)
        XCTAssertEqual(pbs.outcomes["HTTPS nodata"], 1)
        XCTAssertEqual(pbs.resets, 2, "the SYN to 443 and the one to a closed port both get RST")
        XCTAssertEqual(pbs.syn.values.reduce(0, +), 2)
        XCTAssertEqual(report.hosts["api.x.com"]?.outcomes["A refused"], 1)
        XCTAssertEqual(report.hosts["abs.twimg.com"]?.outcomes["A forwarded-servfail"], 1, "no forwarder: SERVFAIL, never a guess")
        // Replies: 3 DNS, 2 RST, 1 SERVFAIL.
        let resets = written.filter { (try? IPPacket.parse($0))?.transportProtocol == IPPacketInfo.tcp }
        XCTAssertEqual(resets.count, 2)
        for reset in resets { XCTAssertEqual(reset[33] & 0x04, 0x04, "RST flag") }
    }

    func testRecorderFlagsALoopingSelfLookup() {
        let recorder = DNSPathRecorder(candidate: .scopedDNSService)
        recorder.noteSelfLookup(host: "pbs.twimg.com", addresses: ["198.18.0.3"], error: nil, seconds: 0.01)
        recorder.noteSelfLookup(host: "pbs.twimg.com", addresses: ["fd94:93ee:d913::7"], error: nil, seconds: 0.01)
        recorder.noteSelfLookup(host: "pbs.twimg.com", addresses: ["151.101.0.159"], error: nil, seconds: 0.01)
        XCTAssertEqual(recorder.report.selfLookups.map(\.synthetic), [true, true, false])
    }

    func testRecorderBoundsHostCount() {
        let recorder = DNSPathRecorder(candidate: .none)
        var router = TunnelPacketRouter(responder: TunnelDNSResponder(pool: SyntheticAddressPool()),
                                        traffic: TunnelNetworkSettingsPlan.syntheticAddress().traffic)
        for i in 0..<(DNSPathRecorder.maxHosts + 10) {
            recorder.record(.routed(router.route(Array(dnsPacket("h\(i).example.com"))), host: nil))
        }
        XCTAssertEqual(recorder.report.hosts.count, DNSPathRecorder.maxHosts)
        XCTAssertEqual(recorder.report.otherHosts, 10)
    }
}
