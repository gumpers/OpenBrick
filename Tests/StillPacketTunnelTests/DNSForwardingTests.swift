import XCTest
import Darwin
import StillTunnelCore
@testable import StillPacketTunnel

final class DNSForwardingTests: XCTestCase {
    private func responder() -> TunnelDNSResponder {
        TunnelDNSResponder(pool: SyntheticAddressPool())
    }
    private final class FakeTransport: DNSUpstreamTransport {
        var response: Result<[UInt8], Error> = .failure(DNSForwardingResult.upstreamFailed)
        var sent: [[UInt8]] = []
        func send(_ query: [UInt8], completion: @escaping (Result<[UInt8], Error>) -> Void) {
            sent.append(query)
            switch response {
            case .success(var bytes):
                bytes[0] = query[0]; bytes[1] = query[1]
                completion(.success(bytes))
            case .failure(let error): completion(.failure(error))
            }
        }
    }

    private final class FakeFlow: PacketFlowIO {
        let readRequested: XCTestExpectation
        let wrote: XCTestExpectation
        var readHandler: (([Data], [NSNumber]) -> Void)?
        var written: [Data] = []
        init(readRequested: XCTestExpectation, wrote: XCTestExpectation) {
            self.readRequested = readRequested; self.wrote = wrote
        }
        func read(_ completion: @escaping ([Data], [NSNumber]) -> Void) {
            readHandler = completion
            if !readRequested.isInverted { readRequested.fulfill() }
        }
        func write(_ packets: [Data], protocols: [NSNumber]) -> Bool {
            written = packets; wrote.fulfill(); return true
        }
    }

    private final class DeferredTransport: DNSUpstreamTransport {
        var completion: ((Result<[UInt8], Error>) -> Void)?
        let sent: XCTestExpectation
        init(sent: XCTestExpectation) { self.sent = sent }
        func send(_ query: [UInt8], completion: @escaping (Result<[UInt8], Error>) -> Void) {
            self.completion = completion; sent.fulfill()
        }
    }

    private func query(_ name: String = "abs.twimg.com", type: DNSRecordType = .a) throws -> DNSQuery {
        try DNSQuery(parsing: DNSQuery.build(id: 0xBEEF, name: DNSName(name)!, type: type, edns: nil))
    }

    private func answer(for query: DNSQuery, address: IPv4Address = IPv4Address(151, 101, 0, 1)) -> [UInt8] {
        DNSResponse.answer(query, addresses: [.a(address)], ttl: 900)
    }

    private func cnameAnswer(for query: DNSQuery, target: String = "edge.twimg.com",
                             address: IPv4Address = IPv4Address(151, 101, 0, 1), cnameTTL: UInt32 = 900,
                             addressTTL: UInt32 = 120) -> [UInt8] {
        var packet = DNSQuery.build(id: query.id, name: query.question.name, type: query.question.type)
        packet[2] = 0x81; packet[3] = 0x80
        packet[6] = 0; packet[7] = 2
        let labels = target.split(separator: ".").map(String.init)
        var targetBytes = labels.flatMap { [UInt8($0.utf8.count)] + Array($0.utf8) }
        targetBytes.append(0)
        let targetOffset = packet.count + 12
        packet += [0xC0, 0x0C, 0, 5, 0, 1,
                   UInt8(truncatingIfNeeded: cnameTTL >> 24), UInt8(truncatingIfNeeded: cnameTTL >> 16),
                   UInt8(truncatingIfNeeded: cnameTTL >> 8), UInt8(truncatingIfNeeded: cnameTTL),
                   UInt8(targetBytes.count >> 8), UInt8(targetBytes.count)]
        packet += targetBytes
        packet += [0xC0, UInt8(targetOffset), 0, 1, 0, 1,
                   UInt8(truncatingIfNeeded: addressTTL >> 24), UInt8(truncatingIfNeeded: addressTTL >> 16),
                   UInt8(truncatingIfNeeded: addressTTL >> 8), UInt8(truncatingIfNeeded: addressTTL),
                   0, 4] + address.bytes
        return packet
    }

    private struct Record {
        let owner: String
        let type: DNSRecordType
        let data: [UInt8]
        var ttl: UInt32 = 60
        var recordClass: UInt16 = 1
    }

    private func wireName(_ name: String) -> [UInt8] {
        name.split(separator: ".").flatMap { [UInt8($0.utf8.count)] + Array($0.utf8) } + [0]
    }

    private func alias(_ owner: String, _ target: String, ttl: UInt32 = 60) -> Record {
        Record(owner: owner, type: .cname, data: wireName(target), ttl: ttl)
    }

    private func address(_ owner: String, _ bytes: [UInt8] = [151, 101, 0, 1],
                         type: DNSRecordType = .a, ttl: UInt32 = 60) -> Record {
        Record(owner: owner, type: type, data: bytes, ttl: ttl)
    }

    private func response(_ q: DNSQuery, records: [Record]) -> [UInt8] {
        func u16(_ n: UInt16) -> [UInt8] { [UInt8(n >> 8), UInt8(truncatingIfNeeded: n)] }
        var packet = DNSQuery.build(id: q.id, name: q.question.name, type: q.question.type)
        packet[2] = 0x81; packet[3] = 0x80; packet[7] = UInt8(records.count)
        for record in records {
            packet += wireName(record.owner) + u16(record.type.rawValue) + u16(record.recordClass)
                + u16(UInt16(record.ttl >> 16)) + u16(UInt16(truncatingIfNeeded: record.ttl))
                + u16(UInt16(record.data.count)) + record.data
        }
        return packet
    }

    func testEndpointRejectsNamesLoopbackSyntheticRangeAndNonDNSPort() {
        XCTAssertNotNil(DNSUpstreamEndpoint(host: "1.1.1.1"))
        XCTAssertNotNil(DNSUpstreamEndpoint(host: "2001:4860:4860::8888"))
        XCTAssertNil(DNSUpstreamEndpoint(host: "resolver.example"))
        XCTAssertNil(DNSUpstreamEndpoint(host: "127.0.0.1"))
        XCTAssertNil(DNSUpstreamEndpoint(host: "198.18.0.2"))
        XCTAssertNil(DNSUpstreamEndpoint(host: "fd94:93ee:d913::2"))
        XCTAssertNil(DNSUpstreamEndpoint(host: "::"))
        XCTAssertNil(DNSUpstreamEndpoint(host: "::1"))
        XCTAssertNil(DNSUpstreamEndpoint(host: "::ffff:c612:0002"))
        XCTAssertNil(DNSUpstreamEndpoint(host: "224.0.0.1"))
        XCTAssertNil(DNSUpstreamEndpoint(host: "1.1.1.1", port: 853))
    }

    func testValidAnswerIsRebuiltWithCappedTTL() throws {
        let q = try query()
        let responder = responder()
        let bytes = DNSForwardingValidator.response(for: q, upstream: answer(for: q), responder: responder)
        let message = try DNSMessage(parsing: bytes)
        XCTAssertEqual(message.header.id, q.id)
        XCTAssertEqual(message.answers.first?.data, [151, 101, 0, 1])
        XCTAssertEqual(message.answers.first?.ttl, 300)
        XCTAssertEqual(message.header.flags & 0x0400, 0, "forwarded answer is non-authoritative")
    }

    func testSafeCNAMEChainIsCollapsedWithMinimumTTL() throws {
        let q = try query()
        let responder = responder()
        let bytes = DNSForwardingValidator.response(for: q, upstream: cnameAnswer(for: q), responder: responder)
        let message = try DNSMessage(parsing: bytes)
        XCTAssertEqual(message.answers.count, 1)
        XCTAssertEqual(message.answers[0].data, [151, 101, 0, 1])
        XCTAssertEqual(message.answers[0].ttl, 120)
    }

    func testCNAMEToSyntheticMediaHostFailsClosed() throws {
        let q = try query()
        let responder = responder()
        let bytes = DNSForwardingValidator.response(for: q,
                                                    upstream: cnameAnswer(for: q, target: "pbs.twimg.com"),
                                                    responder: responder)
        XCTAssertEqual(try DNSMessage(parsing: bytes).header.responseCode, 2)
    }

    func testOutOfOrderMultihopChainAndAAAAKeepLowestTTLAndOriginalQuestion() throws {
        let q = try query("ABS.twimg.com", type: .aaaa)
        let ipv6 = IPv6Address("2001:db8::42")!
        let records = [address("cdn.fixture.test", ipv6.bytes, type: .aaaa, ttl: 200),
                       alias("edge.twimg.com", "cdn.fixture.test", ttl: 0),
                       alias("abs.twimg.com", "EDGE.twimg.com", ttl: 900)]
        let result = try DNSMessage(parsing: DNSForwardingValidator.response(for: q,
            upstream: response(q, records: records), responder: responder()))
        XCTAssertEqual(result.header.responseCode, 0)
        XCTAssertEqual(result.questions, [q.question])
        XCTAssertEqual(result.answers.count, 1)
        XCTAssertEqual(result.answers.first?.name, q.question.name)
        XCTAssertEqual(result.answers.first?.data, ipv6.bytes)
        XCTAssertEqual(result.answers.first?.ttl, 0)
    }

    func testLoopsBranchesUnrelatedAndIncompleteChainsFailClosed() throws {
        let q = try query(), h = q.question.name.normalized
        let cases: [[Record]] = [
            [alias(h, h), address(h)],
            [alias(h, "edge.fixture.test"), alias("edge.fixture.test", h)],
            [alias(h, "edge.fixture.test"), alias(h, "other.fixture.test"), address("edge.fixture.test")],
            [alias(h, "edge.fixture.test"), alias(h, "edge.fixture.test"), address("edge.fixture.test")],
            [alias(h, "edge.fixture.test"), address(h), address("edge.fixture.test")],
            [alias(h, "edge.fixture.test"), address("unrelated.fixture.test")],
            [alias(h, "edge.fixture.test"), address("edge.fixture.test"), alias("unrelated.fixture.test", "cdn.fixture.test")],
            [alias(h, "edge.fixture.test")],
            [address("unrelated.fixture.test")],
            [alias(h, "edge.fixture.test"), address("edge.fixture.test", [198, 18, 9, 9])],
            [alias(h, "video.twimg.com"), address("video.twimg.com")],
            [alias(h, "scontent.fixture.cdninstagram.com"), address("scontent.fixture.cdninstagram.com")],
            [alias(h, "bad_.fixture.test"), address("bad_.fixture.test")],
            [alias(h, "edge.fixture.test"), address("edge.fixture.test", [0, 1, 2])],
            [alias(h, "edge.fixture.test"), address("edge.fixture.test", IPv6Address("2001:db8::1")!.bytes, type: .aaaa)]
        ]
        for (index, records) in cases.enumerated() {
            let result = try DNSMessage(parsing: DNSForwardingValidator.response(for: q,
                upstream: response(q, records: records), responder: responder()))
            XCTAssertEqual(result.header.responseCode, 2, "case \(index)")
            XCTAssertTrue(result.answers.isEmpty, "case \(index)")
        }
    }

    func testChainDepthIsBoundedAndTTLIsCappedAcrossAllLinks() throws {
        let q = try query()
        func chain(_ count: Int) -> [Record] {
            let names = [q.question.name.normalized] + (1...count).map { "n\($0).fixture.test" }
            return (0..<count).map { alias(names[$0], names[$0 + 1], ttl: 900) }
                + [address(names.last!, ttl: 1000)]
        }
        let allowed = try DNSMessage(parsing: DNSForwardingValidator.response(for: q,
            upstream: response(q, records: chain(8)), responder: responder()))
        XCTAssertEqual(allowed.header.responseCode, 0)
        XCTAssertEqual(allowed.answers.first?.ttl, 300)
        let refused = try DNSMessage(parsing: DNSForwardingValidator.response(for: q,
            upstream: response(q, records: chain(9)), responder: responder()))
        XCTAssertEqual(refused.header.responseCode, 2)
    }

    func testNoDataIsPreservedAndNonInternetAliasClassIsRefused() throws {
        let q = try query()
        let empty = try DNSMessage(parsing: DNSForwardingValidator.response(for: q,
            upstream: DNSResponse.noData(q), responder: responder()))
        XCTAssertEqual(empty.header.responseCode, 0)
        XCTAssertTrue(empty.answers.isEmpty)
        var record = alias(q.question.name.normalized, "edge.fixture.test")
        record.recordClass = 3
        let refused = try DNSMessage(parsing: DNSForwardingValidator.response(for: q,
            upstream: response(q, records: [record, address("edge.fixture.test")]), responder: responder()))
        XCTAssertEqual(refused.header.responseCode, 2)
    }

    func testMismatchedIDTruncatedAndOversizeResponsesBecomeSERVFAIL() throws {
        let q = try query()
        let responder = responder()
        var wrongID = answer(for: q); wrongID[0] = 0; wrongID[1] = 1
        XCTAssertEqual(try DNSMessage(parsing: DNSForwardingValidator.response(for: q, upstream: wrongID, responder: responder)).header.responseCode, 2)
        var truncated = answer(for: q); truncated[2] |= 0x02
        XCTAssertEqual(try DNSMessage(parsing: DNSForwardingValidator.response(for: q, upstream: truncated, responder: responder)).header.responseCode, 2)
        let oversized = Array(repeating: UInt8(0), count: 1_233)
        XCTAssertEqual(try DNSMessage(parsing: DNSForwardingValidator.response(for: q, upstream: oversized, responder: responder)).header.responseCode, 2)
    }

    func testSyntheticAndMalformedAnswersNeverPassThrough() throws {
        let q = try query()
        let responder = responder()
        let synthetic = answer(for: q, address: IPv4Address(198, 18, 9, 9))
        XCTAssertEqual(try DNSMessage(parsing: DNSForwardingValidator.response(for: q, upstream: synthetic, responder: responder)).header.responseCode, 2)
        var malformed = answer(for: q); malformed[malformed.count - 1] = 0
        malformed.removeLast()
        XCTAssertEqual(try DNSMessage(parsing: DNSForwardingValidator.response(for: q, upstream: malformed, responder: responder)).header.responseCode, 2)
    }

    func testForwarderRebuildsQueryAndCompletesWithSERVFAILOnTransportError() throws {
        let q = try query()
        let transport = FakeTransport()
        let forwarder = DNSForwarder(transport: transport)
        let done = expectation(description: "success")
        transport.response = .success(answer(for: q))
        forwarder.resolve(query: q, responder: responder()) { bytes in
            let message = try! DNSMessage(parsing: bytes)
            XCTAssertEqual(message.header.responseCode, 0)
            done.fulfill()
        }
        wait(for: [done], timeout: 1)
        XCTAssertEqual(transport.sent.count, 1)
        XCTAssertEqual(try DNSQuery(parsing: transport.sent[0]).question.name.normalized, "abs.twimg.com")

        transport.response = .failure(DNSForwardingResult.upstreamFailed)
        let failed = expectation(description: "failure")
        forwarder.resolve(query: q, responder: responder()) { bytes in
            XCTAssertEqual(try! DNSMessage(parsing: bytes).header.responseCode, 2)
            failed.fulfill()
        }
        wait(for: [failed], timeout: 1)
    }

    func testMismatchedQuestionAndCNAMEFailClosed() throws {
        let q = try query()
        let other = try query("other.twimg.com")
        let responder = responder()
        XCTAssertEqual(try DNSMessage(parsing: DNSForwardingValidator.response(for: q, upstream: answer(for: other), responder: responder)).header.responseCode, 2)
        var cname = answer(for: q)
        // Change the answer type A to CNAME; the incomplete chain must not become NODATA.
        let questionSize = DNSQuery.build(id: q.id, name: q.question.name, type: .a).count
        cname[questionSize + 3] = 5
        XCTAssertEqual(try DNSMessage(parsing: DNSForwardingValidator.response(for: q, upstream: cname, responder: responder)).header.responseCode, 2)
    }

    func testMediaAndUnsupportedQueriesAreNeverSentUpstream() throws {
        let transport = FakeTransport()
        let forwarder = DNSForwarder(transport: transport)
        let media = try query("pbs.twimg.com")
        let https = try DNSQuery(parsing: DNSQuery.build(id: 7, name: DNSName("abs.twimg.com")!, type: .https))
        for q in [media, https] {
            forwarder.resolve(query: q, responder: responder()) { bytes in
                XCTAssertEqual(try! DNSMessage(parsing: bytes).header.responseCode, 2)
            }
        }
        XCTAssertTrue(transport.sent.isEmpty)
    }

    func testPumpRetainsBothSidesOfForwardedPacketInBatch() throws {
        let read = expectation(description: "first read"); read.assertForOverFulfill = false
        let wrote = expectation(description: "batch written")
        let flow = FakeFlow(readRequested: read, wrote: wrote)
        let transport = FakeTransport()
        let q = try query()
        transport.response = .success(cnameAnswer(for: q))
        let pump = PacketFlowPump(flow: flow, dnsForwarder: DNSForwarder(transport: transport)) { _ in XCTFail("pump failed") }
        pump.start { XCTAssertTrue($0) }
        wait(for: [read], timeout: 1)
        func packet(_ host: String, id: UInt16) -> Data {
            let dns = DNSQuery.build(id: id, name: DNSName(host)!, type: .a)
            return Data(IPPacket.udp(from: .v4(IPv4Address(198, 18, 0, 1)), port: 1234,
                                     to: .v4(IPv4Address(198, 18, 0, 2)), port: 53, payload: dns)!)
        }
        flow.readHandler?([packet("pbs.twimg.com", id: 1), packet("abs.twimg.com", id: 0xBEEF),
                           packet("video.twimg.com", id: 2)], Array(repeating: NSNumber(value: AF_INET), count: 3))
        wait(for: [wrote], timeout: 1)
        let ids = try flow.written.map { data in
            let bytes = Array(data), info = try IPPacket.parse(bytes)
            return try DNSMessage(parsing: Array(bytes[info.payload])).header.id
        }
        XCTAssertEqual(ids, [1, 0xBEEF, 2])
        let forwarded = Array(flow.written[1]), info = try IPPacket.parse(forwarded)
        let message = try DNSMessage(parsing: Array(forwarded[info.payload]))
        XCTAssertEqual(message.answers.first?.data, [151, 101, 0, 1])
        XCTAssertEqual(message.answers.first?.ttl, 120)
        XCTAssertFalse(message.answers.contains { $0.type == .cname }, "no upstream aliases or raw records escape")
        pump.stop {}
    }

    func testPumpBoundsForwardedQueriesPerBatch() throws {
        let read = expectation(description: "read"); read.assertForOverFulfill = false
        let wrote = expectation(description: "write")
        let flow = FakeFlow(readRequested: read, wrote: wrote)
        let transport = FakeTransport(), q = try query()
        transport.response = .success(answer(for: q))
        let pump = PacketFlowPump(flow: flow, dnsForwarder: DNSForwarder(transport: transport)) { _ in XCTFail("pump failed") }
        pump.start { _ in }
        wait(for: [read], timeout: 1)
        let packet = Data(IPPacket.udp(from: .v4(IPv4Address(198, 18, 0, 1)), port: 1234,
                                       to: .v4(IPv4Address(198, 18, 0, 2)), port: 53,
                                       payload: DNSQuery.build(id: q.id, name: q.question.name, type: .a))!)
        flow.readHandler?(Array(repeating: packet, count: 9), Array(repeating: NSNumber(value: AF_INET), count: 9))
        wait(for: [wrote], timeout: 1)
        XCTAssertEqual(transport.sent.count, 8)
        let last = Array(try XCTUnwrap(flow.written.last)), info = try IPPacket.parse(last)
        XCTAssertEqual(try DNSMessage(parsing: Array(last[info.payload])).header.responseCode, 2)
        pump.stop {}
    }

    func testStoppedPumpIgnoresLateUpstreamResponse() throws {
        let read = expectation(description: "read"), sent = expectation(description: "sent")
        let noWrite = expectation(description: "no write"); noWrite.isInverted = true
        let flow = FakeFlow(readRequested: read, wrote: noWrite), transport = DeferredTransport(sent: sent)
        let q = try query()
        let pump = PacketFlowPump(flow: flow, dnsForwarder: DNSForwarder(transport: transport)) { _ in XCTFail("pump failed") }
        pump.start { _ in }
        wait(for: [read], timeout: 1)
        let packet = Data(IPPacket.udp(from: .v4(IPv4Address(198, 18, 0, 1)), port: 1234,
                                       to: .v4(IPv4Address(198, 18, 0, 2)), port: 53,
                                       payload: DNSQuery.build(id: q.id, name: q.question.name, type: .a))!)
        flow.readHandler?([packet], [NSNumber(value: AF_INET)])
        wait(for: [sent], timeout: 1)
        let stopped = expectation(description: "stopped")
        pump.stop { stopped.fulfill() }
        wait(for: [stopped], timeout: 1)
        transport.completion?(.success(answer(for: q)))
        wait(for: [noWrite], timeout: 0.2)
    }
}
