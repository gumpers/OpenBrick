import Foundation

/// Limits for the small ordered-byte seam that will feed the TLS ClientHello
/// gate. These are transport bytes only; media buffers have their own budget.
public struct TCPReassemblyLimits: Equatable, Sendable {
    public let maxBufferedBytes: Int
    public let maxPendingSegments: Int
    public let maxSegmentBytes: Int

    public init(maxBufferedBytes: Int = TunnelMemoryBudget.perFlowBufferCap,
                maxPendingSegments: Int = 16,
                maxSegmentBytes: Int = 65_535) {
        precondition((1...TunnelMemoryBudget.perFlowBufferCap).contains(maxBufferedBytes))
        precondition((1...64).contains(maxPendingSegments) && (1...65_535).contains(maxSegmentBytes))
        self.maxBufferedBytes = maxBufferedBytes
        self.maxPendingSegments = maxPendingSegments
        self.maxSegmentBytes = maxSegmentBytes
    }
}

/// A parsed TCP segment. TCP header validation and checksum verification remain
/// the userspace stack's job; this type only carries the sequence-bearing part.
public struct TCPStreamSegment: Equatable, Sendable {
    public let sequenceNumber: UInt32
    public let payload: [UInt8]
    public let syn: Bool
    public let fin: Bool
    public let rst: Bool

    public init(sequenceNumber: UInt32, payload: [UInt8] = [], syn: Bool = false,
                fin: Bool = false, rst: Bool = false) {
        self.sequenceNumber = sequenceNumber
        self.payload = payload
        self.syn = syn
        self.fin = fin
        self.rst = rst
    }
}

public enum TCPReassemblyError: Error, Equatable, Sendable {
    case payloadTooLarge
    case invalidFlags
    case notEstablished
    case sequenceGap
    case ambiguousSequence
    case overlap
    case bufferOverflow
    case tooManySegments
    case closed
}

public enum TCPReassemblyEvent: Equatable, Sendable {
    case started
    case waiting
    case accepted([UInt8], finished: Bool)
    case duplicate
    case finished
}

/// Bounded, single-direction TCP byte ordering for a future userspace stack.
///
/// It deliberately refuses ambiguous overlaps and out-of-order FINs. A caller
/// must supply only validated segments from one flow and must keep one instance
/// per direction, schedule an idle/deadline cancellation, and validate reset
/// acceptability before calling. This is not a TCP stack: no handshake, ACK,
/// window, checksum, retransmission timer or packet parsing is implemented.
/// All errors are terminal and release pending bytes; `cancel` does the same.
/// Pending payload is capped at maxBufferedBytes; an emitted chunk is at most
/// maxSegmentBytes + maxBufferedBytes and must be budgeted by the caller.
/// No socket is opened and no packet is written by this type.
public struct TCPStreamReassembler: Sendable {
    public let limits: TCPReassemblyLimits
    public private(set) var bufferedBytes = 0
    public private(set) var pendingSegmentCount = 0

    private var expectedSequence: UInt32?
    private var initialSequence: UInt32?
    private var pending: [UInt32: TCPStreamSegment] = [:]
    private var closed = false

    public init(limits: TCPReassemblyLimits = TCPReassemblyLimits()) {
        self.limits = limits
    }

    public mutating func consume(_ segment: TCPStreamSegment) throws(TCPReassemblyError) -> TCPReassemblyEvent {
        guard !closed else { throw .closed }
        do {
            return try order(segment)
        } catch {
            cancel()
            throw error
        }
    }

    /// The owner must call this on stop, EOF, expiry or downstream refusal.
    public mutating func cancel() {
        pending.removeAll(keepingCapacity: false)
        bufferedBytes = 0
        pendingSegmentCount = 0
        closed = true
    }

    private mutating func order(_ segment: TCPStreamSegment) throws(TCPReassemblyError) -> TCPReassemblyEvent {
        guard segment.payload.count <= limits.maxSegmentBytes else { throw .payloadTooLarge }
        guard !(segment.syn && (segment.fin || segment.rst)) else { throw .invalidFlags }

        if segment.rst {
            guard segment.payload.isEmpty, !segment.syn, !segment.fin else { throw .invalidFlags }
            cancel()
            return .finished
        }

        if expectedSequence == nil {
            guard segment.syn, !segment.fin, segment.payload.isEmpty else { throw .notEstablished }
            initialSequence = segment.sequenceNumber
            expectedSequence = segment.sequenceNumber &+ 1
            return .started
        }
        if segment.syn {
            guard segment.sequenceNumber == initialSequence, segment.payload.isEmpty else { throw .invalidFlags }
            return .duplicate
        }
        guard let expected = expectedSequence else { throw .notEstablished }

        let distance = signedDistance(segment.sequenceNumber, from: expected)
        guard distance != Int64(Int32.min) else { throw .ambiguousSequence }
        if distance > 0 {
            guard !segment.fin else { throw .sequenceGap }
            guard !segment.payload.isEmpty else { throw .sequenceGap }
            guard distance + Int64(segment.payload.count) <= Int64(limits.maxBufferedBytes) else { throw .sequenceGap }
            guard pending[segment.sequenceNumber] == nil else {
                if pending[segment.sequenceNumber] == segment { return .duplicate }
                throw .overlap
            }
            guard !pending.values.contains(where: { overlaps(segment, $0) }) else { throw .overlap }
            guard pendingSegmentCount < limits.maxPendingSegments else { throw .tooManySegments }
            guard bufferedBytes + segment.payload.count <= limits.maxBufferedBytes else { throw .bufferOverflow }
            pending[segment.sequenceNumber] = segment
            bufferedBytes += segment.payload.count
            pendingSegmentCount += 1
            return .waiting
        }

        if distance < 0 {
            let endDistance = distance + Int64(segment.payload.count)
            if endDistance <= 0, !segment.fin { return .duplicate }
            throw .overlap
        }

        // Even an in-order segment may overlap an already queued range.
        // Refuse before emitting anything, rather than choosing conflicting bytes.
        guard !pending.values.contains(where: { overlaps(segment, $0) }) else { throw .overlap }
        guard !segment.fin || pending.isEmpty else { throw .sequenceGap }
        var bytes = segment.payload
        expectedSequence = expected &+ UInt32(segment.payload.count)
        if segment.fin {
            expectedSequence = expectedSequence! &+ 1
            closed = true
            pending.removeAll(keepingCapacity: false)
            bufferedBytes = 0
            pendingSegmentCount = 0
            return .accepted(bytes, finished: true)
        }

        while let next = pending.removeValue(forKey: expectedSequence!) {
            bufferedBytes -= next.payload.count
            pendingSegmentCount -= 1
            bytes += next.payload
            expectedSequence = expectedSequence! &+ UInt32(next.payload.count)
        }
        return bytes.isEmpty ? .waiting : .accepted(bytes, finished: false)
    }

    private func signedDistance(_ sequence: UInt32, from expected: UInt32) -> Int64 {
        Int64(Int32(bitPattern: sequence &- expected))
    }

    private func overlaps(_ lhs: TCPStreamSegment, _ rhs: TCPStreamSegment) -> Bool {
        let start = signedDistance(lhs.sequenceNumber, from: rhs.sequenceNumber)
        let end = start + Int64(lhs.payload.count)
        return start < Int64(rhs.payload.count) && end > 0
    }
}
