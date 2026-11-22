import XCTest
import Foundation
import Darwin
import StillTunnelCore
@testable import StillPacketTunnel

final class PacketTunnelRuntimeTests: XCTestCase {
    private final class FakeFlow: PacketFlowIO {
        private let lock = NSLock()
        private var pending: (([Data], [NSNumber]) -> Void)?
        var writeOK = true
        var onRead: (() -> Void)?
        var onWrite: (([Data], [NSNumber]) -> Void)?
        func read(_ completion: @escaping ([Data], [NSNumber]) -> Void) {
            lock.lock(); pending = completion; lock.unlock()
            onRead?()
        }
        func write(_ packets: [Data], protocols: [NSNumber]) -> Bool {
            onWrite?(packets, protocols)
            return writeOK
        }
        func deliver(_ packets: [Data], _ families: [NSNumber]) {
            lock.lock(); let callback = pending; pending = nil; lock.unlock()
            XCTAssertNotNil(callback)
            callback?(packets, families)
        }
    }

    private func dnsPacket(_ host: String) -> Data {
        let query = DNSQuery.build(id: 0x1234, name: DNSName(host)!, type: .a)
        return Data(IPPacket.udp(from: .v4(IPv4Address(198, 18, 0, 1)), port: 1234,
                                 to: .v4(IPv4Address(198, 18, 0, 2)), port: 53, payload: query)!)
    }

    // The refusal is tested in MediaTunnelContractTests through
    // MediaTunnelStartDecision. The provider can't be created outside an
    // extension process (its init returns nil), so the earlier test here
    // messaged nil and passed without running the provider.

    func testSyntheticDNSPacketReadRoutesWritesAndRearms() throws {
        let flow = FakeFlow()
        let firstRead = expectation(description: "read")
        let secondRead = expectation(description: "rearmed")
        var reads = 0
        flow.onRead = { reads += 1; (reads == 1 ? firstRead : secondRead).fulfill() }
        let written = expectation(description: "write")
        flow.onWrite = { packets, protocols in
            XCTAssertEqual(protocols, [NSNumber(value: AF_INET)])
            XCTAssertEqual(packets.count, 1)
            let reply = Array(packets[0])
            let info = try! IPPacket.parse(reply)
            XCTAssertEqual(info.sourcePort, 53)
            XCTAssertEqual(info.destinationPort, 1234)
            let dns = try! DNSMessage(parsing: Array(reply[info.payload]))
            XCTAssertEqual(dns.answers.first?.data, [198, 18, 0, 3])
            written.fulfill()
        }
        let pump = PacketFlowPump(flow: flow) { _ in XCTFail("unexpected pump failure") }
        pump.start { XCTAssertTrue($0) }
        wait(for: [firstRead], timeout: 2)
        flow.deliver([dnsPacket("pbs.twimg.com")], [NSNumber(value: AF_INET)])
        wait(for: [written, secondRead], timeout: 2)
        let stopped = expectation(description: "stopped")
        pump.stop { stopped.fulfill() }
        wait(for: [stopped], timeout: 2)
    }

    func testForwardingFailsClosedWithSERVFAIL() {
        let flow = FakeFlow()
        let read = expectation(description: "read")
        flow.onRead = { read.fulfill(); flow.onRead = nil }
        let written = expectation(description: "servfail")
        flow.onWrite = { packets, _ in
            let bytes = Array(packets[0]); let packet = try! IPPacket.parse(bytes)
            let message = try! DNSMessage(parsing: Array(bytes[packet.payload]))
            XCTAssertEqual(message.header.responseCode, 2)
            written.fulfill()
        }
        let pump = PacketFlowPump(flow: flow) { _ in XCTFail("unexpected failure") }
        pump.start { _ in }
        wait(for: [read], timeout: 2)
        flow.deliver([dnsPacket("abs.twimg.com")], [NSNumber(value: AF_INET)])
        wait(for: [written], timeout: 2)
        pump.stop {}
    }

    func testStopIgnoresLateReadAndPreventsRestart() {
        let flow = FakeFlow()
        let read = expectation(description: "read")
        flow.onRead = { read.fulfill() }
        let noWrite = expectation(description: "no write"); noWrite.isInverted = true
        flow.onWrite = { _, _ in noWrite.fulfill() }
        let pump = PacketFlowPump(flow: flow) { _ in XCTFail("unexpected failure") }
        pump.start { _ in }
        wait(for: [read], timeout: 2)
        let stopped = expectation(description: "stop")
        pump.stop { stopped.fulfill() }
        wait(for: [stopped], timeout: 2)
        flow.deliver([dnsPacket("pbs.twimg.com")], [NSNumber(value: AF_INET)])
        let restart = expectation(description: "restart rejected")
        pump.start { XCTAssertFalse($0); restart.fulfill() }
        wait(for: [restart, noWrite], timeout: 0.3)
    }

    func testMismatchedBatchAndWriteFailureStopPump() {
        for failWrite in [false, true] {
            let flow = FakeFlow(); flow.writeOK = !failWrite
            let read = expectation(description: "read")
            flow.onRead = { read.fulfill() }
            let failed = expectation(description: "failure")
            let pump = PacketFlowPump(flow: flow) { error in
                XCTAssertEqual(error, failWrite ? .writeFailed : .invalidBatch)
                failed.fulfill()
            }
            pump.start { _ in }
            wait(for: [read], timeout: 2)
            flow.deliver([dnsPacket("pbs.twimg.com")], failWrite ? [NSNumber(value: AF_INET)] : [])
            wait(for: [failed], timeout: 2)
            let restart = expectation(description: "restart rejected")
            pump.start { XCTAssertFalse($0); restart.fulfill() }
            wait(for: [restart], timeout: 2)
        }
    }
}
