import Foundation
import NetworkExtension
import Darwin
import StillTunnelCore

/// A narrow seam over the SDK packet flow, so the exact loop can be driven
/// with synthetic input.
public protocol PacketFlowIO: AnyObject {
    func read(_ completion: @escaping ([Data], [NSNumber]) -> Void)
    func write(_ packets: [Data], protocols: [NSNumber]) -> Bool
}

public final class ApplePacketFlow: PacketFlowIO {
    private let flow: NEPacketTunnelFlow
    public init(_ flow: NEPacketTunnelFlow) { self.flow = flow }
    public func read(_ completion: @escaping ([Data], [NSNumber]) -> Void) {
        flow.readPackets(completionHandler: completion)
    }
    public func write(_ packets: [Data], protocols: [NSNumber]) -> Bool {
        flow.writePackets(packets, withProtocols: protocols)
    }
}

public enum PacketPumpFailure: Error, Equatable {
    case invalidBatch
    case writeFailed
}

/// What the pump did with one packet, for spike logging. Delivered on the
/// pump's queue; the observer must not block.
public enum PacketPumpEvent: Sendable {
    /// `host` is the media host the destination maps to, for TCP.
    case routed(PacketAction, host: String?)
    /// A forwarded query's final payload and how long upstream took.
    case forwarded(DNSQuery, response: [UInt8], seconds: Double)
    /// A RST written back for a TCP packet (`resetsTCP`).
    case reset(IPPacketInfo, host: String?)
}

/// Single-use, serialized read/route/write loop. It never forwards a packet
/// outside the tunnel. A failed write or malformed batch ends the loop; a
/// pending read after stop is ignored. Without a TCP stack, TCP is dropped,
/// or answered with RST when `resetsTCP` is set (spike S1b), and other UDP
/// is dropped.
public final class PacketFlowPump: @unchecked Sendable {
    private let queue = DispatchQueue(label: "still.packet-pump")
    private let flow: PacketFlowIO
    private let failed: (PacketPumpFailure) -> Void
    private let dnsForwarder: DNSForwarder?
    private let resetsTCP: Bool
    private let observer: ((PacketPumpEvent) -> Void)?
    private var router: TunnelPacketRouter
    private enum State { case idle, running, stopped }
    private var state = State.idle
    private static let maxBatchPackets = 256
    private static let maxBatchBytes = 512 * 1024
    private static let maxPacketBytes = 65_575
    private static let maxForwardedQueriesPerBatch = 8

    init(flow: PacketFlowIO, dnsForwarder: DNSForwarder? = nil, resetsTCP: Bool = false,
         observer: ((PacketPumpEvent) -> Void)? = nil,
         failed: @escaping (PacketPumpFailure) -> Void) {
        self.flow = flow
        self.dnsForwarder = dnsForwarder
        self.resetsTCP = resetsTCP
        self.observer = observer
        self.failed = failed
        let plan = TunnelNetworkSettingsPlan.syntheticAddress()
        self.router = TunnelPacketRouter(responder: TunnelDNSResponder(pool: SyntheticAddressPool()), traffic: plan.traffic)
    }

    public func start(completion: @escaping (Bool) -> Void) {
        queue.async {
            guard self.state == .idle else { completion(false); return }
            self.state = .running
            self.readNext()
            completion(true)
        }
    }

    public func stop(completion: @escaping () -> Void) {
        queue.async {
            self.state = .stopped
            completion()
        }
    }

    private func readNext() {
        guard state == .running else { return }
        flow.read { [weak self] packets, protocols in
            guard let self else { return }
            self.queue.async { self.consume(packets, protocols: protocols) }
        }
    }

    private func consume(_ packets: [Data], protocols: [NSNumber]) {
        guard state == .running else { return }
        guard !packets.isEmpty, packets.count == protocols.count, packets.count <= Self.maxBatchPackets,
              packets.reduce(0, { $0 + $1.count }) <= Self.maxBatchBytes,
              packets.allSatisfy({ $0.count <= Self.maxPacketBytes }) else {
            return fail(.invalidBatch)
        }
        process(packets, protocols: protocols, index: 0, forwarded: 0, replies: [], families: [])
    }

    private func process(_ packets: [Data], protocols: [NSNumber], index: Int, forwarded: Int,
                         replies initialReplies: [Data], families initialFamilies: [NSNumber]) {
        guard state == .running else { return }
        var replies = initialReplies
        var families = initialFamilies
        var offset = index
        while offset < packets.count {
            let packet = packets[offset], family = protocols[offset]
            offset += 1
            let version = packet.first.map { $0 >> 4 }
            guard (version == 4 && family.int32Value == AF_INET) ||
                  (version == 6 && family.int32Value == AF_INET6) else { continue }
            let bytes = Array(packet)
            let result = router.route(bytes)
            if let observer {
                var host: String?
                switch result {
                case .tcp(let info, _), .resetTCP(let info): host = router.responder.pool.host(for: info.destination)
                default: break
                }
                observer(.routed(result, host: host))
            }
            let response: [UInt8]?
            switch result {
            case .reply(let bytes): response = bytes
            case .forwardDNS(let query, _, let pending):
                if let dnsForwarder {
                    guard forwarded < Self.maxForwardedQueriesPerBatch else {
                        response = pending.packet(router.responder.forwardFailed(for: query));
                        if let response { replies.append(Data(response)); families.append(family) }
                        continue
                    }
                    let responder = router.responder
                    let nextOffset = offset, previousReplies = replies, previousFamilies = families
                    let started = DispatchTime.now()
                    dnsForwarder.resolve(query: query, responder: responder) { [weak self] payload in
                        guard let self else { return }
                        self.queue.async {
                            guard self.state == .running else { return }
                            let seconds = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9
                            self.observer?(.forwarded(query, response: payload, seconds: seconds))
                            guard let packet = pending.packet(payload) else { self.fail(.invalidBatch); return }
                            self.process(packets, protocols: protocols, index: nextOffset, forwarded: forwarded + 1,
                                         replies: previousReplies + [Data(packet)], families: previousFamilies + [family])
                        }
                    }
                    return
                }
                // No upstream resolver configured. SERVFAIL prevents leakage.
                let failed = router.responder.forwardFailed(for: query)
                observer?(.forwarded(query, response: failed, seconds: 0))
                response = pending.packet(failed)
            case .tcp(let info, _), .resetTCP(let info):
                // No TCP stack: answer with RST only when asked, so apps fail fast.
                if resetsTCP, let reset = TCPReset.reply(to: bytes) {
                    observer?(.reset(info, host: router.responder.pool.host(for: info.destination)))
                    response = reset
                } else {
                    response = nil
                }
            case .drop: response = nil
            }
            if let response {
                replies.append(Data(response)); families.append(family)
            }
        }
        if !replies.isEmpty && !flow.write(replies, protocols: families) { return fail(.writeFailed) }
        readNext()
    }

    private func fail(_ error: PacketPumpFailure) {
        state = .stopped
        failed(error)
    }
}
