import XCTest
import StillMedia
@testable import StillTunnelCore

final class FlowTableTests: XCTestCase {
    func key(_ port: UInt16, _ last: UInt8 = 3) -> FlowKey {
        FlowKey(destination: .v4(IPv4Address(198, 18, 0, last)), destinationPort: 443, sourcePort: port)
    }

    func testDefaultsComeFromTheBudget() {
        let l = FlowTable.Limits()
        XCTAssertEqual(l.maxFlows, 64)
        XCTAssertEqual(l.perFlowBufferCap, 64 * 1024)
        XCTAssertEqual(l.totalBufferCap, 2 * 1024 * 1024)
    }

    func testOpenTracksHostAndRetransmittedSYN() {
        var t = FlowTable(clock: ManualClock().mediaClock)
        XCTAssertEqual(t.open(key(1), host: "pbs.twimg.com"), .opened)
        XCTAssertEqual(t.open(key(1), host: "pbs.twimg.com"), .existing)
        XCTAssertEqual(t[key(1)]?.host, "pbs.twimg.com")
        XCTAssertEqual(t.count, 1)
        XCTAssertTrue(t.hasFlow(to: .v4(IPv4Address(198, 18, 0, 3))))
        XCTAssertFalse(t.hasFlow(to: .v4(IPv4Address(198, 18, 0, 4))))
    }

    func testFullTableOfActiveFlowsRefusesNewcomers() {
        let clock = ManualClock()
        var t = FlowTable(clock: clock.mediaClock)
        for p in 1...64 { XCTAssertEqual(t.open(key(UInt16(p)), host: "h"), .opened) }
        clock.advance(14)
        XCTAssertEqual(t.open(key(100), host: "h"), .refused, "nobody idle 15 s")
        XCTAssertEqual(t.count, 64)
    }

    func testEvictsClosingFlowsFirstThenTheLeastRecentlyActiveIdleOne() {
        let clock = ManualClock()
        var t = FlowTable(clock: clock.mediaClock)
        for p in 1...64 { _ = t.open(key(UInt16(p)), host: "h"); clock.advance(1) }
        t.markClosing(key(40))
        XCTAssertEqual(t.open(key(100), host: "h"), .openedAfterEvicting(key(40)), "closing goes first even though fresh")
        clock.advance(20)
        t.touch(key(1))
        XCTAssertEqual(t.open(key(101), host: "h"), .openedAfterEvicting(key(2)), "oldest activity; key 1 was touched")
        XCTAssertNil(t[key(2)])
        XCTAssertEqual(t.count, 64)
    }

    func testBufferCapsApplyBackpressure() {
        let limits = FlowTable.Limits(maxFlows: 4, perFlowBufferCap: 100, totalBufferCap: 150)
        var t = FlowTable(limits: limits, clock: ManualClock().mediaClock)
        _ = t.open(key(1), host: "h")
        _ = t.open(key(2), host: "h")
        XCTAssertEqual(t.reserve(key(1), .toClient, bytes: 100), .granted)
        XCTAssertEqual(t.reserve(key(1), .toClient, bytes: 1), .backpressure, "per flow, per direction")
        XCTAssertEqual(t.reserve(key(1), .toUpstream, bytes: 40), .granted, "other direction has its own cap")
        XCTAssertEqual(t.reserve(key(2), .toClient, bytes: 20), .backpressure, "total cap")
        XCTAssertEqual(t.reserve(key(2), .toClient, bytes: 10), .granted)
        XCTAssertEqual(t.totalBuffered, 150)
        t.release(key(1), .toClient, bytes: 1_000)
        XCTAssertEqual(t[key(1)]?.bufferedToClient, 0, "release clamps at zero")
        XCTAssertEqual(t.totalBuffered, 50)
        XCTAssertEqual(t.reserve(key(9), .toClient, bytes: 1), .unknownFlow)
        t.close(key(1))
        XCTAssertEqual(t.totalBuffered, 10, "closing frees the flow's bytes")
    }

    func testIdleFlowsExpire() {
        let clock = ManualClock()
        var t = FlowTable(clock: clock.mediaClock)
        _ = t.open(key(1), host: "h")
        _ = t.reserve(key(1), .toClient, bytes: 10)
        clock.advance(200)
        _ = t.open(key(2), host: "h")
        clock.advance(99)
        XCTAssertEqual(t.expireIdle(), [])
        clock.advance(1)
        XCTAssertEqual(t.expireIdle(), [key(1)])
        XCTAssertEqual(t.totalBuffered, 0)
        XCTAssertEqual(t.removeAll(), [key(2)])
    }
}

final class TunnelMemoryBudgetTests: XCTestCase {
    let MiB = 1 << 20

    func testTableMatchesThePlan() {
        XCTAssertEqual(TunnelMemoryBudget.table.map { $0.bytes / MiB }, [10, 4, 12, 4, 10, 10])
        XCTAssertEqual(TunnelMemoryBudget.table.reduce(0) { $0 + $1.bytes }, TunnelMemoryBudget.assumedProcessLimit)
        XCTAssertEqual(TunnelMemoryBudget.assumedProcessLimit, 50 * MiB)
    }

    func testConnectionStateFitsItsLine() {
        let parts = TunnelMemoryBudget.lwIPState + TunnelMemoryBudget.flowBufferTotal + TunnelMemoryBudget.addressPool
        XCTAssertEqual(parts, TunnelMemoryBudget.connections.bytes)
        XCTAssertEqual(SyntheticAddressPool.Configuration().estimatedMaxBytes, TunnelMemoryBudget.addressPool)
        XCTAssertEqual(TunnelMemoryBudget.maxTCPFlows, 64)
    }

    func testMediaSlotsFitTheirLine() {
        let images = TunnelMemoryBudget.maxBufferedImages * TunnelMemoryBudget.maxImageBytes
        let video = TunnelMemoryBudget.maxBufferedVideoSegments * TunnelMemoryBudget.maxVideoSegmentBytes
        XCTAssertEqual(images + video, TunnelMemoryBudget.mediaInFlight.bytes)
        XCTAssertEqual(TunnelMemoryBudget.maxBufferedImages, 3)
        XCTAssertEqual(TunnelMemoryBudget.maxBufferedVideoSegments, 1)
    }

    func testThresholds() {
        XCTAssertEqual(TunnelLoadLevel.forAvailableMemory(40 * MiB), .normal)
        XCTAssertEqual(TunnelLoadLevel.forAvailableMemory(16 * MiB), .normal)
        XCTAssertEqual(TunnelLoadLevel.forAvailableMemory(16 * MiB - 1), .noNewVideo)
        XCTAssertEqual(TunnelLoadLevel.forAvailableMemory(8 * MiB), .noNewVideo)
        XCTAssertEqual(TunnelLoadLevel.forAvailableMemory(8 * MiB - 1), .noNewMedia)
        XCTAssertEqual(TunnelLoadLevel.forAvailableMemory(4 * MiB), .noNewMedia)
        XCTAssertEqual(TunnelLoadLevel.forAvailableMemory(4 * MiB - 1), .critical)
        XCTAssertEqual(TunnelLoadLevel.forAvailableMemory(0), .critical)
        XCTAssertEqual(TunnelLoadLevel.forAvailableMemory(-1), .critical)
        XCTAssertGreaterThan(TunnelMemoryBudget.noNewVideoBelow, TunnelMemoryBudget.noNewImagesBelow)
        XCTAssertGreaterThan(TunnelMemoryBudget.noNewImagesBelow, TunnelMemoryBudget.criticalBelow)
        XCTAssertGreaterThanOrEqual(TunnelMemoryBudget.noNewVideoBelow,
                                    TunnelMemoryBudget.headroom.bytes + TunnelMemoryBudget.maxVideoSegmentBytes)
    }

    func testLevelCapabilities() {
        XCTAssertTrue(TunnelLoadLevel.normal.buffersVideo && TunnelLoadLevel.normal.buffersImages)
        XCTAssertFalse(TunnelLoadLevel.noNewVideo.buffersVideo)
        XCTAssertTrue(TunnelLoadLevel.noNewVideo.buffersImages)
        XCTAssertFalse(TunnelLoadLevel.noNewMedia.buffersImages)
        XCTAssertTrue(TunnelLoadLevel.noNewMedia.acceptsNewFlows)
        XCTAssertFalse(TunnelLoadLevel.critical.acceptsNewFlows)
        XCTAssertTrue(TunnelLoadLevel.critical.purgesCaches)
        XCTAssertFalse(TunnelLoadLevel.noNewMedia.purgesCaches)
    }

    func testShedderWorsensAtOnceAndEasesPastHysteresis() {
        var s = TunnelLoadShedder()
        XCTAssertEqual(s.update(availableMemory: 30 * MiB), .normal)
        XCTAssertEqual(s.update(availableMemory: 3 * MiB), .critical, "straight to critical")
        XCTAssertEqual(s.update(availableMemory: 5 * MiB), .critical, "inside the band")
        XCTAssertEqual(s.update(availableMemory: 6 * MiB), .noNewMedia)
        XCTAssertEqual(s.update(availableMemory: 9 * MiB), .noNewMedia, "above 8 but inside the band")
        XCTAssertEqual(s.update(availableMemory: 10 * MiB), .noNewVideo)
        XCTAssertEqual(s.update(availableMemory: 17 * MiB), .noNewVideo)
        XCTAssertEqual(s.update(availableMemory: 18 * MiB), .normal)
        XCTAssertEqual(s.update(availableMemory: 15 * MiB), .noNewVideo)
        XCTAssertEqual(s.update(availableMemory: 40 * MiB), .normal, "a big recovery eases every level")
    }

    func testAdmissionShedsVideoThenImagesPerFailMode() {
        func decide(_ kind: BufferedMediaKind, _ level: TunnelLoadLevel, _ mode: FailMode) -> MediaAdmission {
            MediaBufferSlots.admission(for: kind, declaredLength: 1_000, level: level, failMode: mode, images: 0, videoSegments: 0)
        }
        XCTAssertEqual(decide(.videoSegment, .normal, .closed), .buffer)
        XCTAssertEqual(decide(.videoSegment, .noNewVideo, .closed), .block)
        XCTAssertEqual(decide(.videoSegment, .noNewVideo, .open), .passUnclassified)
        XCTAssertEqual(decide(.image, .noNewVideo, .closed), .buffer, "images still buffered")
        XCTAssertEqual(decide(.image, .noNewMedia, .closed), .block)
        XCTAssertEqual(decide(.image, .noNewMedia, .open), .passUnclassified)
        XCTAssertEqual(decide(.image, .critical, .open), .passUnclassified)
    }

    func testSlotsWaitAndOversizeStreams() {
        var slots = MediaBufferSlots()
        for _ in 0..<3 { XCTAssertEqual(slots.admit(.image, declaredLength: nil, level: .normal, failMode: .closed), .buffer) }
        XCTAssertEqual(slots.admit(.image, declaredLength: nil, level: .normal, failMode: .closed), .wait)
        slots.release(.image)
        XCTAssertEqual(slots.admit(.image, declaredLength: 500_000, level: .normal, failMode: .closed), .buffer)
        XCTAssertEqual(slots.admit(.videoSegment, declaredLength: 7 * MiB, level: .normal, failMode: .closed), .streamThenSample)
        XCTAssertEqual(slots.admit(.videoSegment, declaredLength: 6 * MiB, level: .normal, failMode: .closed), .buffer)
        XCTAssertEqual(slots.admit(.videoSegment, declaredLength: 1, level: .normal, failMode: .closed), .wait)
        XCTAssertEqual(slots.images, 3)
        XCTAssertEqual(slots.videoSegments, 1)
        slots.release(.videoSegment); slots.release(.videoSegment)
        XCTAssertEqual(slots.videoSegments, 0, "release clamps at zero")
    }
}
