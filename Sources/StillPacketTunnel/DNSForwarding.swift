import Foundation
import StillTunnelCore

/// A literal upstream resolver endpoint. Host names are rejected because a
/// name lookup from inside the packet tunnel could recurse into the tunnel.
public struct DNSUpstreamEndpoint: Equatable, Sendable {
    public let host: String
    public let port: UInt16

    public init?(host: String, port: UInt16 = 53) {
        guard port == 53 else { return nil }
        let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let v4 = StillTunnelCore.IPv4Address(normalized) else {
            guard let v6 = StillTunnelCore.IPv6Address(normalized),
                  v6.description != "::", v6.description != "::1",
                  !SyntheticAddressPool.Configuration.defaultIPv6Network.contains(v6),
                  !(v6.high == 0 && v6.low >> 32 == 0xFFFF),
                  v6.bytes[0] != 0xFF else { return nil }
            self.host = v6.description
            self.port = port
            return
        }
        // Loopback and the synthetic tunnel range can never be upstreams.
        guard v4.bytes[0] != 0, v4.bytes[0] != 127, v4.bytes[0] < 224,
              !SyntheticAddressPool.Configuration.defaultIPv4Network.contains(v4) else { return nil }
        self.host = v4.description
        self.port = port
    }
}

public enum DNSForwardingResult: Error, Equatable, Sendable {
    case malformedUpstreamResponse
    case mismatchedTransaction
    case truncatedResponse
    case responseTooLarge
    case upstreamFailed
}

/// A transport for one bounded DNS datagram. The caller must select and
/// verify a non-tunnel path before using it in an actual provider.
protocol DNSUpstreamTransport: AnyObject {
    func send(_ query: [UInt8], completion: @escaping (Result<[UInt8], Error>) -> Void)
}

/// Validates an upstream response and converts it through StillTunnelCore's
/// existing safety policy. It never passes upstream bytes straight back to
/// the app, which prevents a resolver from injecting synthetic addresses or
/// leaking records for another question.
enum DNSForwardingValidator {
    static let maximumDatagram = 1_232
    static let maximumTTL: UInt32 = 300

    static func response(for query: DNSQuery, upstream bytes: [UInt8], responder: TunnelDNSResponder,
                         expectedID: UInt16? = nil) -> [UInt8] {
        guard bytes.count <= maximumDatagram else { return responder.forwardFailed(for: query) }
        guard query.question.type == .a || query.question.type == .aaaa,
              let message = try? DNSMessage(parsing: bytes),
              message.header.isResponse,
              message.header.opcode == 0,
              !message.header.truncated,
              message.header.id == (expectedID ?? query.id),
              message.questions.count == 1,
              message.questions[0] == query.question,
              message.header.responseCode == 0 || message.header.responseCode == 3,
              !message.additionals.contains(where: { $0.type == .opt && $0.ttl >> 24 != 0 }) else {
            return responder.forwardFailed(for: query)
        }
        if message.header.responseCode == 3 {
            guard message.answers.isEmpty else { return responder.forwardFailed(for: query) }
            return responder.forwardedNameError(for: query)
        }

        guard let (addresses, ttl) = validatedAddresses(for: query, message: message,
                                                       policy: responder.policy) else {
            return responder.forwardFailed(for: query)
        }
        return responder.forwardedAnswer(for: query, addresses: addresses, ttl: ttl)
    }

    /// Resolve one bounded CNAME chain without ever accepting an answer for a
    /// different question. A target that the tunnel would synthesize is
    /// rejected: forwarding its real address under a direct alias would
    /// bypass interception of that media hostname.
    private static func validatedAddresses(for query: DNSQuery, message: DNSMessage,
                                           policy: ResolverPolicy)
        -> ([StillTunnelCore.IPAddress], UInt32)? {
        let records = message.answers
        if records.isEmpty { return ([], maximumTTL) }
        guard records.allSatisfy({ $0.recordClass == DNSClass.internet }) else { return nil }
        var aliases: [String: (String, UInt32)] = [:]
        var addresses: [(String, StillTunnelCore.IPAddress, UInt32)] = []
        for record in records {
            let owner = record.name.normalized
            switch record.type {
            case .cname:
                guard let target = record.canonicalName?.normalized,
                      target != owner,
                      ResolverPolicy.isHostName(target),
                      !isSyntheticTarget(target, policy: policy),
                      aliases[owner] == nil else { return nil }
                aliases[owner] = (target, record.ttl)
            case .a:
                guard let address = StillTunnelCore.IPv4Address(bytes: record.data) else { return nil }
                addresses.append((owner, .v4(address), record.ttl))
            case .aaaa:
                guard let address = StillTunnelCore.IPv6Address(bytes: record.data) else { return nil }
                addresses.append((owner, .v6(address), record.ttl))
            default:
                return nil
            }
        }

        var name = query.question.name.normalized
        var seen = Set<String>()
        var ttl = maximumTTL
        while let alias = aliases[name] {
            guard seen.insert(name).inserted, seen.count <= 8 else { return nil }
            name = alias.0
            ttl = min(ttl, alias.1)
        }
        guard seen.insert(name).inserted else { return nil }
        // Every record must belong to this one complete chain. Unrelated
        // aliases, branches, intermediate addresses, mixed address types or
        // an incomplete alias-only response fail closed.
        guard aliases.count == seen.count - 1,
              !addresses.isEmpty,
              addresses.allSatisfy({ owner, address, _ in
                  guard owner == name else { return false }
                  switch (query.question.type, address) {
                  case (.a, .v4), (.aaaa, .v6): return true
                  default: return false
                  }
              }) else { return nil }
        ttl = addresses.reduce(ttl) { min($0, $1.2) }
        return (addresses.map { $0.1 }, ttl)
    }

    private static func isSyntheticTarget(_ name: String, policy: ResolverPolicy) -> Bool {
        if case .synthesize = policy.decide(name) { return true }
        return false
    }
}

/// Resolves one forwarded query. The Network transport bounds its own lifetime;
/// errors and invalid upstream responses become a Core-generated SERVFAIL.
final class DNSForwarder: @unchecked Sendable {
    private let transport: DNSUpstreamTransport

    init(transport: DNSUpstreamTransport) { self.transport = transport }

    func resolve(query: DNSQuery, responder: TunnelDNSResponder,
                 completion: @escaping ([UInt8]) -> Void) {
        guard case .forwardUpstream = responder.policy.decide(query.question.name.normalized),
              query.question.recordClass == DNSClass.internet,
              query.question.type == .a || query.question.type == .aaaa,
              query.edns?.version ?? 0 == 0 else {
            completion(responder.forwardFailed(for: query)); return
        }
        var bytes = DNSQuery.build(id: query.id, name: query.question.name,
                                   type: query.question.type,
                                   recursionDesired: query.recursionDesired, edns: query.edns)
        if query.checkingDisabled { bytes[3] |= 0x10 }
        // Do not reuse a client-controlled transaction ID on the wire.
        let upstreamID = UInt16.random(in: .min ... .max)
        bytes[0] = UInt8(upstreamID >> 8); bytes[1] = UInt8(truncatingIfNeeded: upstreamID)
        let once = CompletionOnce { result in
            switch result {
            case .success(let response):
                completion(DNSForwardingValidator.response(for: query, upstream: response, responder: responder,
                                                          expectedID: upstreamID))
            case .failure:
                completion(responder.forwardFailed(for: query))
            }
        }
        transport.send(bytes) { once($0) }
    }
}

#if canImport(Network)
import Network

/// A bounded UDP transport requiring a Wi-Fi, cellular or Ethernet interface.
/// Whether that interface bypasses the tunnel remains a device test; the
/// provider does not construct this while startup is refused.
final class NetworkDNSUpstreamTransport: DNSUpstreamTransport {
    private let endpoint: DNSUpstreamEndpoint
    private let interface: NWInterface
    private let queue: DispatchQueue
    private let timeout: TimeInterval

    init?(endpoint: DNSUpstreamEndpoint, requiredInterface: NWInterface,
         timeout: TimeInterval = 1.5, queue: DispatchQueue = DispatchQueue(label: "still.dns-upstream")) {
        guard [.wifi, .cellular, .wiredEthernet].contains(requiredInterface.type),
              timeout > 0, timeout <= 10 else { return nil }
        self.endpoint = endpoint
        self.interface = requiredInterface
        self.timeout = timeout
        self.queue = queue
    }

    func send(_ query: [UInt8], completion: @escaping (Result<[UInt8], Error>) -> Void) {
        guard query.count <= DNSForwardingValidator.maximumDatagram else {
            completion(.failure(DNSForwardingResult.responseTooLarge)); return
        }
        let parameters = NWParameters.udp
        parameters.requiredInterface = interface
        let connection = NWConnection(host: NWEndpoint.Host(endpoint.host),
                                      port: NWEndpoint.Port(rawValue: endpoint.port)!, using: parameters)
        let once = CompletionOnce(completion)
        let timer = DispatchWorkItem { connection.cancel(); once(.failure(DNSForwardingResult.upstreamFailed)) }
        queue.asyncAfter(deadline: .now() + timeout, execute: timer)
        var sent = false
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                guard !sent else { return }; sent = true
                connection.send(content: Data(query), completion: .contentProcessed { error in
                    if let error { timer.cancel(); connection.cancel(); once(.failure(error)); return }
                    connection.receiveMessage { data, _, _, error in
                        timer.cancel(); connection.cancel()
                        if let error { once(.failure(error)) }
                        else if let data { once(.success(Array(data))) }
                        else { once(.failure(DNSForwardingResult.upstreamFailed)) }
                    }
                })
            case .failed(let error):
                timer.cancel(); connection.cancel(); once(.failure(error))
            case .cancelled:
                timer.cancel()
            default: break
            }
        }
        connection.start(queue: queue)
    }
}

private final class CompletionOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private let body: (Result<[UInt8], Error>) -> Void
    init(_ body: @escaping (Result<[UInt8], Error>) -> Void) { self.body = body }
    func callAsFunction(_ result: Result<[UInt8], Error>) {
        lock.lock()
        guard !completed else { lock.unlock(); return }
        completed = true; lock.unlock()
        body(result)
    }
}
#endif
