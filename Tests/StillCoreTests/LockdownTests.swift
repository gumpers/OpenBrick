import XCTest
@testable import StillCore

/// Tests for the framework-independent lock-down models only. The FamilyControls / ManagedSettings /
/// DeviceActivity behaviour itself is an OS responsibility and is not tested here.
final class LockdownTests: XCTestCase {
    func testLockdownStateRoundTrip() throws {
        // selectionData stands in for an archived FamilyActivitySelection: opaque bytes we persist.
        let state = LockdownState(selectionData: Data([0x01, 0x02, 0x03, 0xFF]),
                                  includesCategories: true, appCount: 3, categoryCount: 2,
                                  partnerLabel: "Alex (partner)", locked: true,
                                  lockedAt: Date(timeIntervalSince1970: 1_730_600_000))
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(LockdownState.self, from: data)
        XCTAssertEqual(decoded, state)
        XCTAssertEqual(decoded.selectionData, Data([0x01, 0x02, 0x03, 0xFF]))
        XCTAssertTrue(decoded.hasSelection)
    }

    func testLockdownStateDefaultsHaveNoSelection() {
        let state = LockdownState()
        XCTAssertFalse(state.hasSelection)
        XCTAssertFalse(state.locked)
        XCTAssertNil(state.selectionData)
        XCTAssertEqual(state.partnerLabel, "")
    }

    func testHasSelectionCountsCategoriesOnly() {
        XCTAssertTrue(LockdownState(categoryCount: 1).hasSelection)
        XCTAssertTrue(LockdownState(appCount: 1).hasSelection)
        XCTAssertFalse(LockdownState(appCount: 0, categoryCount: 0).hasSelection)
    }

    func testProtectionDropEventRoundTrip() throws {
        let event = ProtectionDropEvent(id: UUID(), kind: .thresholdReached,
                                        at: Date(timeIntervalSince1970: 1_730_000_000),
                                        detail: "Usage threshold reached; shield re-asserted.")
        let data = try ProtectionDropLog.encode([event])
        let decoded = try ProtectionDropLog.decode(data)
        XCTAssertEqual(decoded, [event])
    }

    func testAppendingKeepsOrderNewestLast() {
        let first = ProtectionDropEvent(kind: .monitorStarted, at: Date(timeIntervalSince1970: 1), detail: "a")
        let second = ProtectionDropEvent(kind: .intervalStart, at: Date(timeIntervalSince1970: 2), detail: "b")
        let log = ProtectionDropLog.appending(second, to: [first])
        XCTAssertEqual(log, [first, second])
    }

    func testAppendingIsBoundedToMaxEntries() {
        var log: [ProtectionDropEvent] = []
        for index in 0..<(ProtectionDropLog.maxEntries + 20) {
            log = ProtectionDropLog.appending(
                ProtectionDropEvent(kind: .shieldReapplied, at: Date(timeIntervalSince1970: TimeInterval(index)), detail: "\(index)"),
                to: log)
        }
        XCTAssertEqual(log.count, ProtectionDropLog.maxEntries)
        // Oldest entries are dropped; the newest is retained last.
        XCTAssertEqual(log.last?.detail, "\(ProtectionDropLog.maxEntries + 19)")
        XCTAssertEqual(log.first?.detail, "\(20)")
    }
}
