import StillMedia

/// One intercepted TCP flow, as the client sees it. The client's own
/// address is always the tunnel's (one per family), and the destination
/// address carries the family, so the source address isn't part of the key.
public struct FlowKey: Hashable, Sendable, CustomStringConvertible {
    public let destination: IPAddress
    public let destinationPort: UInt16
    public let sourcePort: UInt16

    public init(destination: IPAddress, destinationPort: UInt16, sourcePort: UInt16) {
        self.destination = destination
        self.destinationPort = destinationPort
        self.sourcePort = sourcePort
    }

    public init(_ packet: IPPacketInfo) {
        self.init(destination: packet.destination, destinationPort: packet.destinationPort, sourcePort: packet.sourcePort)
    }

    public var description: String { "\(destination):\(destinationPort)<-\(sourcePort)" }
}

public enum FlowDirection: Sendable {
    /// Bytes from the app waiting to go to the real host.
    case toUpstream
    /// Bytes from the real host waiting to go to the app.
    case toClient
}

public enum FlowState: Sendable {
    case open
    /// Either side has sent FIN or the upstream connection ended; the flow
    /// is only draining.
    case closing
}

public struct Flow: Sendable {
    public let key: FlowKey
    /// The real media host, from the address pool when the flow opened.
    /// Kept here so the flow survives the pool reclaiming its address.
    public let host: String
    public let openedAt: Double
    public fileprivate(set) var lastActivity: Double
    public fileprivate(set) var state: FlowState
    public fileprivate(set) var bufferedToUpstream: Int
    public fileprivate(set) var bufferedToClient: Int

    public var buffered: Int { bufferedToUpstream + bufferedToClient }
}

/// Bounded table of intercepted TCP flows.
///
/// Limits (defaults from `TunnelMemoryBudget`):
/// - `maxFlows` (64) flows at once.
/// - `perFlowBufferCap` bytes queued per flow per direction. These are
///   transport bytes in transit (TLS records, lwIP send queues), not media
///   held for classification, which `TunnelMemoryBudget` admits separately.
/// - `totalBufferCap` bytes queued across all flows.
///
/// Rules:
/// 1. A flow idle for `idleTimeout` is expired by `expireIdle`.
/// 2. Opening a flow when the table is full evicts one victim, chosen in
///    this order: the least recently active `closing` flow; otherwise the
///    least recently active flow idle for at least `minIdleForEviction`.
///    If there is none, the new flow is refused (the SYN gets RST) so that
///    active transfers are never cut for a newcomer.
/// 3. A reservation that would pass either buffer cap is refused; the
///    caller stops reading from that side until bytes are released
///    (backpressure, never a drop).
/// 4. Removing a flow (close, evict, expire) releases its buffered bytes.
///
/// The iOS layer must reset an evicted or expired flow's connection in
/// lwIP and cancel its upstream connection.
public struct FlowTable: Sendable {
    public struct Limits: Equatable, Sendable {
        public var maxFlows: Int
        public var perFlowBufferCap: Int
        public var totalBufferCap: Int
        public var idleTimeout: Double
        public var minIdleForEviction: Double

        public init(maxFlows: Int = TunnelMemoryBudget.maxTCPFlows,
                    perFlowBufferCap: Int = TunnelMemoryBudget.perFlowBufferCap,
                    totalBufferCap: Int = TunnelMemoryBudget.flowBufferTotal,
                    idleTimeout: Double = 300, minIdleForEviction: Double = 15) {
            self.maxFlows = maxFlows
            self.perFlowBufferCap = perFlowBufferCap
            self.totalBufferCap = totalBufferCap
            self.idleTimeout = idleTimeout
            self.minIdleForEviction = minIdleForEviction
        }
    }

    public enum OpenResult: Equatable, Sendable {
        case opened
        /// The key was already open (a retransmitted SYN); marked active.
        case existing
        /// Opened after removing the given flow, which the caller must reset.
        case openedAfterEvicting(FlowKey)
        /// Table full of active flows: reset the new connection.
        case refused
    }

    public enum Reservation: Equatable, Sendable {
        case granted
        /// Over a cap: stop reading this side until `release`.
        case backpressure
        case unknownFlow
    }

    public let limits: Limits
    private let clock: MediaClock
    private var flows: [FlowKey: Flow] = [:]
    public private(set) var totalBuffered = 0

    public init(limits: Limits = Limits(), clock: MediaClock = .system) {
        precondition(limits.maxFlows > 0 && limits.perFlowBufferCap > 0 && limits.totalBufferCap >= limits.perFlowBufferCap)
        precondition(limits.idleTimeout > limits.minIdleForEviction && limits.minIdleForEviction >= 0)
        self.limits = limits
        self.clock = clock
    }

    public var count: Int { flows.count }
    public subscript(key: FlowKey) -> Flow? { flows[key] }

    public mutating func open(_ key: FlowKey, host: String) -> OpenResult {
        let now = clock.now()
        if flows[key] != nil {
            flows[key]!.lastActivity = now
            return .existing
        }
        var evicted: FlowKey?
        if flows.count >= limits.maxFlows {
            guard let victim = evictionCandidate(now: now) else { return .refused }
            remove(victim)
            evicted = victim
        }
        flows[key] = Flow(key: key, host: host, openedAt: now, lastActivity: now, state: .open,
                          bufferedToUpstream: 0, bufferedToClient: 0)
        return evicted.map(OpenResult.openedAfterEvicting) ?? .opened
    }

    /// Mark the flow active without moving bytes (an ACK, a keepalive).
    public mutating func touch(_ key: FlowKey) {
        flows[key]?.lastActivity = clock.now()
    }

    public mutating func markClosing(_ key: FlowKey) {
        flows[key]?.state = .closing
        touch(key)
    }

    public mutating func reserve(_ key: FlowKey, _ direction: FlowDirection, bytes: Int) -> Reservation {
        precondition(bytes >= 0)
        guard var flow = flows[key] else { return .unknownFlow }
        let current = direction == .toUpstream ? flow.bufferedToUpstream : flow.bufferedToClient
        guard current + bytes <= limits.perFlowBufferCap, totalBuffered + bytes <= limits.totalBufferCap else {
            return .backpressure
        }
        if direction == .toUpstream { flow.bufferedToUpstream += bytes } else { flow.bufferedToClient += bytes }
        flow.lastActivity = clock.now()
        flows[key] = flow
        totalBuffered += bytes
        return .granted
    }

    /// Bytes delivered; clamps at zero so a double release can't go negative.
    public mutating func release(_ key: FlowKey, _ direction: FlowDirection, bytes: Int) {
        guard var flow = flows[key] else { return }
        let freed: Int
        if direction == .toUpstream {
            freed = min(bytes, flow.bufferedToUpstream)
            flow.bufferedToUpstream -= freed
        } else {
            freed = min(bytes, flow.bufferedToClient)
            flow.bufferedToClient -= freed
        }
        flow.lastActivity = clock.now()
        flows[key] = flow
        totalBuffered -= freed
    }

    @discardableResult
    public mutating func close(_ key: FlowKey) -> Flow? { remove(key) }

    /// Remove flows idle for `idleTimeout`. Returns them so the caller can
    /// reset their connections.
    public mutating func expireIdle() -> [FlowKey] {
        let now = clock.now()
        let expired = flows.values.filter { now - $0.lastActivity >= limits.idleTimeout }
            .sorted { $0.lastActivity < $1.lastActivity }.map(\.key)
        for key in expired { remove(key) }
        return expired
    }

    /// True when a live flow uses this destination: pass to the pool's
    /// `inUse` so it never reclaims an address under a flow.
    public func hasFlow(to destination: IPAddress) -> Bool {
        flows.keys.contains { $0.destination == destination }
    }

    /// Drop every flow (memory critical, or the tunnel stopping).
    public mutating func removeAll() -> [FlowKey] {
        let keys = Array(flows.keys)
        flows.removeAll()
        totalBuffered = 0
        return keys
    }

    private func evictionCandidate(now: Double) -> FlowKey? {
        let byAge = flows.values.sorted {
            ($0.lastActivity, $0.openedAt, $0.key.sourcePort) < ($1.lastActivity, $1.openedAt, $1.key.sourcePort)
        }
        if let closing = byAge.first(where: { $0.state == .closing }) { return closing.key }
        return byAge.first { now - $0.lastActivity >= limits.minIdleForEviction }?.key
    }

    @discardableResult
    private mutating func remove(_ key: FlowKey) -> Flow? {
        guard let flow = flows.removeValue(forKey: key) else { return nil }
        totalBuffered -= flow.buffered
        return flow
    }
}
