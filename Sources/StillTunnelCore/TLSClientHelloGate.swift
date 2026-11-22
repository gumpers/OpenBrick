/// A single-use gate for contiguous bytes from a future userspace TCP stack.
/// It is not TCP reassembly: callers must verify sequence numbers and deliver
/// the stream in order. No bytes are released before exact DNS-map/SNI equality.
public struct TLSClientHelloGate: Sendable {
    public enum Result: Equatable, Sendable {
        case waiting
        case matched(TLSClientHello)
        case refused
    }

    private let expectedHost: String
    private let deadline: Double
    private var lastTime: Double
    private var buffer: [UInt8] = []
    private var state = Result.waiting
    public var retainedBytes: Int { buffer.count }

    /// Times must be monotonic seconds from the same clock; timeout <= 10 s.
    public init?(expectedHost: String, now: Double, timeout: Double = 2) {
        guard TLSClientHelloParser.validHost(expectedHost), now.isFinite, timeout.isFinite,
              timeout > 0, timeout <= 10, (now + timeout).isFinite else { return nil }
        self.expectedHost = expectedHost.lowercased()
        self.deadline = now + timeout
        self.lastTime = now
    }

    public mutating func consume(_ chunk: [UInt8], now: Double) -> Result {
        guard state == .waiting else { return state }
        guard now.isFinite, now >= lastTime, now < deadline,
              chunk.count <= TLSClientHelloParser.maximumRecordPayload + 5 - buffer.count else { return refuse() }
        lastTime = now
        buffer += chunk
        guard buffer.count >= 5 else { return .waiting }
        let length = Int(buffer[3]) << 8 | Int(buffer[4])
        // Fail immediately on impossible headers rather than waiting for a deadline.
        guard buffer[0] == 22, buffer[1] == 3, (1...4).contains(buffer[2]),
              length >= 4, length <= TLSClientHelloParser.maximumRecordPayload else { return refuse() }
        guard buffer.count >= length + 5 else { return .waiting }
        guard let hello = try? TLSClientHelloParser.parse(buffer), hello.serverName == expectedHost else { return refuse() }
        buffer.removeAll(keepingCapacity: false)
        state = .matched(hello)
        return state
    }

    /// Called by the future flow's timeout/EOF/stop handler, even with no more bytes.
    public mutating func finish() -> Result {
        guard state == .waiting else { return state }
        return refuse()
    }

    private mutating func refuse() -> Result {
        buffer.removeAll(keepingCapacity: false)
        state = .refused
        return state
    }
}
