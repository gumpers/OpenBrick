import Foundation
import Network

public struct NativeProbePlan: Codable, Sendable {
    public var nonce: UUID
    public var denyPort: UInt16
    public var allowPort: UInt16
    public var expiresAt: Date
    public init(denyPort: UInt16, allowPort: UInt16) { nonce = UUID(); self.denyPort = denyPort; self.allowPort = allowPort; expiresAt = Date().addingTimeInterval(20) }
    public func valid(at now: Date = Date()) -> Bool { denyPort > 1024 && allowPort > 1024 && denyPort != allowPort && expiresAt > now && expiresAt.timeIntervalSince(now) <= 30 }
}
public struct NativeProbeReceipt: Codable, Sendable {
    public let nonce: UUID
    public let policyFingerprint: String
    public let at: Date
    public init(nonce: UUID, policyFingerprint: String) { self.nonce = nonce; self.policyFingerprint = policyFingerprint; at = Date() }
}
/// Short-lived local origins. This does not change routing or register an extension.
public final class NativeProbeOrigin: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var count = 0
    public var port: UInt16 { listener.port!.rawValue }
    public var requests: Int { lock.lock(); defer { lock.unlock() }; return count }
    public init() throws {
        let p = NWParameters.tcp; p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
    }
    public func start() async throws {
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                guard let self, data != nil else { connection.cancel(); return }
                self.lock.lock(); self.count += 1; self.lock.unlock()
                let response = Data("HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\nSAFE".utf8)
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: self?.listener.stateUpdateHandler = nil; continuation.resume()
                case .failed(let error): self?.listener.stateUpdateHandler = nil; continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
    }
    public func stop() { listener.cancel() }
}
