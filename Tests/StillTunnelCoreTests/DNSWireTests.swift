import XCTest
@testable import StillTunnelCore

final class DNSWireTests: XCTestCase {
    static let header = "1234 0100 0001 0000 0000 0000"
    static let pbs = "03 706273 05 7477696d67 03 636f6d 00" // pbs.twimg.com, offsets 12...26
    static let aIN = "0001 0001"

    func parse(_ hexString: String) -> Result<DNSQuery, DNSWireError> {
        Result { () throws(DNSWireError) in try DNSQuery(parsing: bytes(hex: hexString)) }
    }

    func error(_ hexString: String) -> DNSWireError? {
        if case .failure(let e) = parse(hexString) { return e }
        return nil
    }

    func testParsesASimpleQuery() throws {
        let q = try DNSQuery(parsing: bytes(hex: Self.header + Self.pbs + Self.aIN))
        XCTAssertEqual(q.id, 0x1234)
        XCTAssertTrue(q.recursionDesired)
        XCTAssertEqual(q.question.name.description, "pbs.twimg.com")
        XCTAssertEqual(q.question.type, .a)
        XCTAssertEqual(q.question.recordClass, DNSClass.internet)
        XCTAssertNil(q.edns)
    }

    func testBuildMatchesTheWireFormat() {
        XCTAssertEqual(hex(query("pbs.twimg.com")), hex(bytes(hex: Self.header + Self.pbs + Self.aIN)))
    }

    func testKeepsQuestionCaseForZeroX20Resolvers() throws {
        let q = try DNSQuery(parsing: query("PbS.TwImG.cOm", .aaaa))
        XCTAssertEqual(q.question.name.description, "PbS.TwImG.cOm")
        XCTAssertEqual(q.question.name.normalized, "pbs.twimg.com")
    }

    func testToleratesEDNS0() throws {
        let q = try DNSQuery(parsing: query("pbs.twimg.com", edns: DNSEDNS(udpPayloadSize: 4096, version: 0, dnssecOK: true)))
        XCTAssertEqual(q.edns, DNSEDNS(udpPayloadSize: 4096, version: 0, dnssecOK: true))
    }

    /// OPT's root name written as a pointer to the question's terminator
    /// (offset 26): legal compression, read correctly.
    func testReadsACompressedName() throws {
        let packet = "1234 0100 0001 0000 0000 0001" + Self.pbs + Self.aIN + "c01a 0029 1000 00000000 0000"
        let q = try DNSQuery(parsing: bytes(hex: packet))
        XCTAssertEqual(q.edns?.udpPayloadSize, 4096)
    }

    func testReadsPointerChainsInAnswers() throws {
        // Answer 1 at offset 31 points to the question; answer 2 points to
        // answer 1's pointer, a backwards chain of two jumps.
        let packet = "1234 8180 0001 0002 0000 0000" + Self.pbs + Self.aIN
            + "c00c 0001 0001 0000003c 0004 c6120003"
            + "c01f 0001 0001 0000003c 0004 c6120004"
        let m = try DNSMessage(parsing: bytes(hex: packet))
        XCTAssertEqual(m.answers.map(\.name.description), ["pbs.twimg.com", "pbs.twimg.com"])
        XCTAssertEqual(m.answers[1].data, [198, 18, 0, 4])
    }

    func testRejectsCompressionLoops() {
        XCTAssertEqual(error(Self.header + "c00c" + Self.aIN), .compressionLoop, "pointer to itself")
        XCTAssertEqual(error(Self.header + "c00e 0000" + Self.aIN), .compressionLoop, "forward pointer")
        // A label followed by a pointer back to the label: a -> a -> a ...
        let packet = "1234 8180 0001 0001 0000 0000" + Self.pbs + Self.aIN + "01 61 c01f 0001 0001 00000000 0000"
        XCTAssertThrowsError(try DNSMessage(parsing: bytes(hex: packet))) { XCTAssertEqual($0 as? DNSWireError, .compressionLoop) }
    }

    func testDecodesCompressedCNAMETargetAgainstTheOriginalPacket() throws {
        let packet = "1234 8180 0001 0001 0000 0000" + Self.pbs + Self.aIN
            + "c00c 0005 0001 0000003c 0007 04 65646765 c010"
        let m = try DNSMessage(parsing: bytes(hex: packet))
        XCTAssertEqual(m.answers[0].canonicalName?.normalized, "edge.twimg.com")
        XCTAssertEqual(m.answers[0].data, bytes(hex: "04 65646765 c010"))
    }

    func testCNAMEEncodingMustConsumeItsRDATAExactly() {
        let prefix = "1234 8180 0001 0001 0000 0000" + Self.pbs + Self.aIN
            + "c00c 0005 0001 0000003c "
        for tail in ["0001 c0", "0003 c00c 00", "0001 00 00", "0000"] {
            XCTAssertThrowsError(try DNSMessage(parsing: bytes(hex: prefix + tail)))
        }
    }

    func testCNAMECompressionRefusesSelfAndForwardPointers() {
        let prefix = "1234 8180 0001 0001 0000 0000" + Self.pbs + Self.aIN
            + "c00c 0005 0001 0000003c 0002 "
        for pointer in ["c02b", "c02c"] {
            XCTAssertThrowsError(try DNSMessage(parsing: bytes(hex: prefix + pointer)))
        }
    }

    func testRejectsPointersOutsideThePacket() {
        XCTAssertEqual(error(Self.header + "c005" + Self.aIN), .pointerOutOfRange, "into the header")
        XCTAssertEqual(error(Self.header + "c0ff" + Self.aIN), .pointerOutOfRange, "past the end")
        XCTAssertEqual(error(Self.header + "c0"), .truncated, "half a pointer")
    }

    func testRejectsLongLabelsAndNames() {
        let label64 = "40" + String(repeating: "61", count: 64) + "00"
        XCTAssertEqual(error(Self.header + label64 + Self.aIN), .labelTooLong(64))
        XCTAssertEqual(error(Self.header + "80 00" + Self.aIN), .labelTooLong(128))
        let label63 = "3f" + String(repeating: "61", count: 63)
        XCTAssertEqual(error(Self.header + String(repeating: label63, count: 4) + "00" + Self.aIN), .nameTooLong)
        // 3 x 64 + 62 + 1 = 255 wire bytes: the longest legal name.
        let longest = String(repeating: label63, count: 3) + "3d" + String(repeating: "62", count: 61) + "00"
        XCTAssertNoThrow(try DNSQuery(parsing: bytes(hex: Self.header + longest + Self.aIN)))
        XCTAssertNil(DNSName(String(repeating: "a", count: 64) + ".com"))
        XCTAssertNil(DNSName(Array(repeating: String(repeating: "a", count: 63), count: 4).joined(separator: ".")))
    }

    func testRejectsLabelBytesThatCouldForgeANameOrAreNotHostText() {
        XCTAssertEqual(error(Self.header + "0d 7062732e7477696d672e636f6d 00" + Self.aIN), .invalidLabelCharacter,
                       "one label 'pbs.twimg.com'")
        XCTAssertEqual(error(Self.header + "03 612062 00" + Self.aIN), .invalidLabelCharacter, "space")
        XCTAssertEqual(error(Self.header + "02 c3a9 00" + Self.aIN), .invalidLabelCharacter, "UTF-8")
        XCTAssertNil(DNSName("a b.com"))
        XCTAssertNil(DNSName("a..com"))
    }

    func testRejectsQueriesOfTheWrongShape() {
        XCTAssertEqual(error("1234 8100 0001 0000 0000 0000" + Self.pbs + Self.aIN), .notAQuery)
        XCTAssertEqual(error("1234 2100 0001 0000 0000 0000" + Self.pbs + Self.aIN), .unsupportedOpcode(4))
        XCTAssertEqual(error("1234 0100 0000 0000 0000 0000"), .questionCount(0))
        XCTAssertEqual(error("1234 0100 0002 0000 0000 0000" + Self.pbs + Self.aIN + "c00c" + Self.aIN), .questionCount(2))
        XCTAssertEqual(error("1234 0100 0001 0001 0000 0000" + Self.pbs + Self.aIN + "c00c 0001 0001 00000000 0000"),
                       .unexpectedRecords)
        XCTAssertEqual(error("1234 0100 0001 0000 0000 0001" + Self.pbs + Self.aIN + "c00c 0001 0001 00000000 0000"),
                       .unexpectedRecords, "additional record that isn't OPT")
        let opt = "00 0029 1000 00000000 0000"
        XCTAssertEqual(error("1234 0100 0001 0000 0000 0002" + Self.pbs + Self.aIN + opt + opt), .malformedOPT)
        XCTAssertEqual(error("1234 0100 0001 0000 0000 0001" + Self.pbs + Self.aIN + "c00c 0029 1000 00000000 0000"),
                       .malformedOPT, "OPT not at the root")
    }

    func testRejectsTruncationTrailingBytesAndHugeCounts() {
        XCTAssertEqual(error(""), .truncated)
        XCTAssertEqual(error("1234 0100 0001"), .truncated)
        XCTAssertEqual(error(Self.header + Self.pbs), .truncated)
        XCTAssertEqual(error(Self.header + Self.pbs + Self.aIN + "00"), .trailingBytes)
        XCTAssertEqual(error("1234 0100 0001 0000 0000 ffff" + Self.pbs + Self.aIN), .tooManyRecords)
        XCTAssertEqual(error("1234 0100 0001 0000 0000 0001" + Self.pbs + Self.aIN + "00 0029 1000 00000000 0010 00"),
                       .truncated, "RDATA longer than the packet")
        XCTAssertThrowsError(try DNSQuery(parsing: Array(repeating: 0, count: 70_000))) {
            XCTAssertEqual($0 as? DNSWireError, .tooLarge(70_000))
        }
    }

    // MARK: - Responses

    func testAAnswerIsByteExact() throws {
        let q = try DNSQuery(parsing: query("pbs.twimg.com"))
        let r = DNSResponse.answer(q, addresses: [.a(IPv4Address(198, 18, 0, 3))], ttl: 60)
        // QR AA RD RA, one answer by pointer to offset 12, TTL 60.
        XCTAssertEqual(hex(r), hex(bytes(hex: "1234 8580 0001 0001 0000 0000" + Self.pbs + Self.aIN
                                           + "c00c 0001 0001 0000003c 0004 c6120003")))
    }

    func testAAAAAnswerAndCasePreservation() throws {
        let q = try DNSQuery(parsing: query("VIDEO.twimg.com", .aaaa, id: 7))
        let v6 = IPv6Address("fd94:93ee:d913::3")!
        let m = try DNSMessage(parsing: DNSResponse.answer(q, addresses: [.aaaa(v6), .a(IPv4Address(1, 2, 3, 4))], ttl: 60))
        XCTAssertEqual(m.header.id, 7)
        XCTAssertEqual(m.questions.first?.name.description, "VIDEO.twimg.com")
        XCTAssertEqual(m.answers.count, 1, "an A record never answers an AAAA question")
        XCTAssertEqual(m.answers.first?.type, .aaaa)
        XCTAssertEqual(m.answers.first?.data, v6.bytes)
    }

    func testNegativeAndErrorResponses() throws {
        let q = try DNSQuery(parsing: query("pbs.twimg.com", .aaaa))
        let cases: [([UInt8], UInt8, Bool)] = [
            (DNSResponse.noData(q), 0, true),
            (DNSResponse.nameError(q), 3, true),
            (DNSResponse.serverFailure(q), 2, false),
            (DNSResponse.refused(q), 5, false),
        ]
        for (packet, rcode, aa) in cases {
            let m = try DNSMessage(parsing: packet)
            XCTAssertTrue(m.header.isResponse)
            XCTAssertEqual(m.header.responseCode, rcode)
            XCTAssertEqual(m.header.flags & 0x0400 != 0, aa)
            XCTAssertTrue(m.answers.isEmpty)
            XCTAssertEqual(m.questions.count, 1)
            XCTAssertTrue(m.header.recursionDesired)
        }
        let formErr = DNSResponse.headerOnly(replyingTo: DNSMessage.header(of: query("x.twimg.com"))!, rcode: .formatError)
        XCTAssertEqual(hex(formErr), "123481810000000000000000")
    }

    func testEDNSResponsesCarryOPTAndBadVersion() throws {
        let q = try DNSQuery(parsing: query("pbs.twimg.com", edns: DNSEDNS(udpPayloadSize: 4096, version: 0, dnssecOK: true)))
        let m = try DNSMessage(parsing: DNSResponse.answer(q, addresses: [.a(IPv4Address(198, 18, 0, 3))], ttl: 60))
        let opt = try XCTUnwrap(m.additionals.first)
        XCTAssertEqual(opt.type, .opt)
        XCTAssertEqual(opt.recordClass, DNSResponse.udpPayloadSize)
        XCTAssertEqual(opt.ttl, 0x8000, "version 0, DO copied")

        let v1 = try DNSQuery(parsing: query("pbs.twimg.com", edns: DNSEDNS(udpPayloadSize: 1232, version: 1, dnssecOK: false)))
        let bad = try DNSMessage(parsing: DNSResponse.answer(v1, addresses: [.a(IPv4Address(198, 18, 0, 3))], ttl: 60))
        XCTAssertEqual(bad.header.responseCode, 0)
        XCTAssertEqual(bad.additionals.first?.ttl, 0x0100_0000, "extended RCODE 1 -> BADVERS (16)")
        XCTAssertTrue(bad.answers.isEmpty)
    }

    func testAnswersStayInsideTheClientsUDPLimit() throws {
        let q = try DNSQuery(parsing: query("abs.twimg.com"))
        let many = (0..<100).map { DNSAnswerData.a(IPv4Address(10, 0, 0, UInt8($0))) }
        let r = DNSResponse.answer(q, addresses: many, ttl: 30, authoritative: false)
        XCTAssertLessThanOrEqual(r.count, 512)
        let m = try DNSMessage(parsing: r)
        XCTAssertEqual(m.answers.count, (512 - 12 - 19) / 16)
        XCTAssertFalse(m.header.truncated, "fewer addresses, not TC")
    }

    // MARK: - Fuzzing

    func testRandomBytesNeverCrashTheParserOrResponder() {
        var rng = SplitMix64(seed: 0x5717)
        var responder = makeResponder()
        for _ in 0..<20_000 {
            let length = Int.random(in: 0...600, using: &rng)
            var packet = (0..<length).map { _ in UInt8.random(in: 0...255, using: &rng) }
            // Bias half the cases toward plausible headers so the fuzz gets
            // past the counts check and into names and records.
            if packet.count >= 12, Bool.random(using: &rng) {
                packet[2] &= 0x07 // query, opcode 0
                packet[4] = 0; packet[5] = UInt8.random(in: 0...2, using: &rng)
                for i in 6..<12 { packet[i] = i % 2 == 0 ? 0 : UInt8.random(in: 0...2, using: &rng) }
            }
            _ = try? DNSMessage(parsing: packet)
            _ = try? DNSQuery(parsing: packet)
            _ = responder.respond(to: packet)
        }
    }

    func testMutatedValidQueriesNeverCrash() {
        var rng = SplitMix64(seed: 42)
        var responder = makeResponder()
        let seeds = [
            query("pbs.twimg.com"),
            query("scontent-ams2-1.cdninstagram.com", .aaaa, edns: DNSEDNS(udpPayloadSize: 1232, version: 0, dnssecOK: false)),
            bytes(hex: "1234 0100 0001 0000 0000 0001" + Self.pbs + Self.aIN + "c01a 0029 1000 00000000 0000"),
        ]
        for i in 0..<20_000 {
            var packet = seeds[i % seeds.count]
            for _ in 0..<Int.random(in: 1...4, using: &rng) {
                switch Int.random(in: 0...3, using: &rng) {
                case 0: packet[Int.random(in: 0..<packet.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
                case 1: packet = Array(packet.prefix(Int.random(in: 0...packet.count, using: &rng)))
                case 2: packet.insert(UInt8.random(in: 0...255, using: &rng), at: Int.random(in: 0...packet.count, using: &rng))
                default: packet[Int.random(in: 0..<packet.count, using: &rng)] = [0xC0, 0x3F, 0x40, 0x00].randomElement(using: &rng)!
                }
                if packet.isEmpty { packet = [0] }
            }
            if let reply = responder.respond(to: packet).replyBytes {
                XCTAssertNoThrow(try DNSMessage(parsing: reply), "every reply we build parses")
            }
        }
    }
}
