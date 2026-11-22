import XCTest
@testable import StillTunnelCore

final class TCPReassemblyTests: XCTestCase {
    private func started(_ limits: TCPReassemblyLimits = .init(), sequence: UInt32 = 10) throws -> TCPStreamReassembler {
        var stream = TCPStreamReassembler(limits: limits)
        XCTAssertEqual(try stream.consume(.init(sequenceNumber: sequence, syn: true)), .started)
        return stream
    }

    private func refuses(_ error: TCPReassemblyError, stream: inout TCPStreamReassembler,
                         segment: TCPStreamSegment, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try stream.consume(segment), file: file, line: line) {
            XCTAssertEqual($0 as? TCPReassemblyError, error, file: file, line: line)
        }
        XCTAssertEqual(stream.bufferedBytes, 0, file: file, line: line)
        XCTAssertEqual(stream.pendingSegmentCount, 0, file: file, line: line)
        XCTAssertThrowsError(try stream.consume(.init(sequenceNumber: 11, payload: [9])), file: file, line: line) {
            XCTAssertEqual($0 as? TCPReassemblyError, .closed, file: file, line: line)
        }
    }

    func testOrderedBytesAndRetransmittedSYN() throws {
        var stream = try started()
        XCTAssertEqual(try stream.consume(.init(sequenceNumber: 10, syn: true)), .duplicate)
        XCTAssertEqual(try stream.consume(.init(sequenceNumber: 11, payload: [1, 2])), .accepted([1, 2], finished: false))
        XCTAssertEqual(try stream.consume(.init(sequenceNumber: 13)), .waiting)
        XCTAssertEqual(stream.bufferedBytes, 0)
    }

    func testMultipleGapsDrainInOrder() throws {
        var stream = try started(sequence: 100)
        XCTAssertEqual(try stream.consume(.init(sequenceNumber: 107, payload: [7, 8])), .waiting)
        XCTAssertEqual(try stream.consume(.init(sequenceNumber: 105, payload: [5, 6])), .waiting)
        XCTAssertEqual(stream.pendingSegmentCount, 2)
        XCTAssertEqual(try stream.consume(.init(sequenceNumber: 101, payload: [1, 2, 3, 4])),
                       .accepted([1, 2, 3, 4, 5, 6, 7, 8], finished: false))
        XCTAssertEqual(stream.pendingSegmentCount, 0)
        XCTAssertEqual(stream.bufferedBytes, 0)
    }

    func testQueuedDuplicatesDoNotConsumeBudgetButConflictsRefuse() throws {
        var stream = try started()
        let segment = TCPStreamSegment(sequenceNumber: 13, payload: [3, 4])
        _ = try stream.consume(segment)
        XCTAssertEqual(try stream.consume(segment), .duplicate)
        XCTAssertEqual(stream.bufferedBytes, 2)
        XCTAssertEqual(stream.pendingSegmentCount, 1)
        refuses(.overlap, stream: &stream, segment: .init(sequenceNumber: 13, payload: [9, 9]))
    }

    func testOldDuplicateIgnoredAndPartialOverlapRefused() throws {
        var stream = try started()
        _ = try stream.consume(.init(sequenceNumber: 11, payload: [1, 2, 3]))
        XCTAssertEqual(try stream.consume(.init(sequenceNumber: 11, payload: [1, 2, 3])), .duplicate)
        refuses(.overlap, stream: &stream, segment: .init(sequenceNumber: 13, payload: [9, 10]))
    }

    func testInOrderOverlapWithQueuedSegmentNeverEmits() throws {
        var stream = try started()
        _ = try stream.consume(.init(sequenceNumber: 13, payload: [3, 4]))
        refuses(.overlap, stream: &stream, segment: .init(sequenceNumber: 11, payload: [1, 2, 9]))
    }

    func testWindowBoundsEntireSegmentAndHalfSequenceSpace() throws {
        for sequence: UInt32 in [14, 11 &+ 0x8000_0000] {
            var stream = try started(.init(maxBufferedBytes: 4, maxPendingSegments: 2, maxSegmentBytes: 4))
            // The first range starts inside the four-byte window but ends beyond it.
            let error: TCPReassemblyError = sequence == 14 ? .sequenceGap : .ambiguousSequence
            refuses(error, stream: &stream, segment: .init(sequenceNumber: sequence, payload: [1, 2]))
        }
    }

    func testPendingSegmentCapIsTerminal() throws {
        var stream = try started(.init(maxBufferedBytes: 8, maxPendingSegments: 1, maxSegmentBytes: 4))
        _ = try stream.consume(.init(sequenceNumber: 13, payload: [1]))
        refuses(.tooManySegments, stream: &stream, segment: .init(sequenceNumber: 15, payload: [3]))
    }

    func testFINAcrossSequenceWrapAndLateDataRefused() throws {
        var stream = try started(sequence: UInt32.max)
        XCTAssertEqual(try stream.consume(.init(sequenceNumber: 0, payload: [7], fin: true)), .accepted([7], finished: true))
        refuses(.closed, stream: &stream, segment: .init(sequenceNumber: 2, payload: [8]))
        var empty = try started()
        XCTAssertEqual(try empty.consume(.init(sequenceNumber: 11, fin: true)), .accepted([], finished: true))
    }

    func testOutOfOrderFINAndFINBeforeQueuedBytesRefuse() throws {
        var ahead = try started()
        refuses(.sequenceGap, stream: &ahead, segment: .init(sequenceNumber: 12, fin: true))
        var pending = try started()
        _ = try pending.consume(.init(sequenceNumber: 13, payload: [3]))
        refuses(.sequenceGap, stream: &pending, segment: .init(sequenceNumber: 11, payload: [1], fin: true))
    }

    func testResetAndCancellationClearBudgetAndCannotRestart() throws {
        for reset in [false, true] {
            var stream = try started()
            _ = try stream.consume(.init(sequenceNumber: 13, payload: [3]))
            if reset { XCTAssertEqual(try stream.consume(.init(sequenceNumber: 11, rst: true)), .finished) }
            else { stream.cancel() }
            XCTAssertEqual(stream.bufferedBytes, 0)
            XCTAssertEqual(stream.pendingSegmentCount, 0)
            refuses(.closed, stream: &stream, segment: .init(sequenceNumber: 10, syn: true))
        }
        var beforeSYN = TCPStreamReassembler()
        XCTAssertEqual(try beforeSYN.consume(.init(sequenceNumber: 10, rst: true)), .finished)
        refuses(.closed, stream: &beforeSYN, segment: .init(sequenceNumber: 10, syn: true))
    }

    func testBadFlagsUnseededDataAndOversizeAreTerminal() throws {
        for bad in [TCPStreamSegment(sequenceNumber: 10, syn: true, fin: true),
                    .init(sequenceNumber: 10, syn: true, rst: true),
                    .init(sequenceNumber: 10, payload: [1], rst: true),
                    .init(sequenceNumber: 10, fin: true, rst: true)] {
            var stream = TCPStreamReassembler()
            refuses(.invalidFlags, stream: &stream, segment: bad)
        }
        var unseeded = TCPStreamReassembler()
        refuses(.notEstablished, stream: &unseeded, segment: .init(sequenceNumber: 11, payload: [1]))
        var oversized = try started(.init(maxBufferedBytes: 4, maxPendingSegments: 1, maxSegmentBytes: 2))
        refuses(.payloadTooLarge, stream: &oversized, segment: .init(sequenceNumber: 11, payload: [1, 2, 3]))
    }

    func testOutOfOrderDataAcrossSequenceWrap() throws {
        var stream = try started(sequence: UInt32.max - 2)
        _ = try stream.consume(.init(sequenceNumber: 0, payload: [3, 4]))
        XCTAssertEqual(try stream.consume(.init(sequenceNumber: UInt32.max - 1, payload: [1, 2])),
                       .accepted([1, 2, 3, 4], finished: false))
    }
}
