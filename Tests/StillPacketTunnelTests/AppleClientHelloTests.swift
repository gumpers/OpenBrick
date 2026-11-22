import XCTest
import Network
import Security
import StillTunnelCore

/// Real Network.framework sockets, bound exclusively to loopback. The TLS client
/// emits a ClientHello to a raw TCP fixture; no server certificate, trust override,
/// external DNS request or successful TLS handshake is involved.
final class AppleClientHelloTests: XCTestCase {
    func testAppleTLSClientHelloPassesContiguousStreamGate() throws {
        let done = expectation(description: "Apple ClientHello parsed")
        let capture = try LoopbackClientHelloCapture { result in
            switch result {
            case .success(let hello):
                XCTAssertEqual(hello.serverName, "pbs.twimg.com")
                XCTAssertEqual(hello.legacyVersion, 0x0303)
            case .failure(let error): XCTFail("loopback capture failed: \(error)")
            }
            done.fulfill()
        }
        capture.start()
        wait(for: [done], timeout: 5)
        capture.stop()
    }
}

private final class LoopbackClientHelloCapture: @unchecked Sendable {
    private let queue = DispatchQueue(label: "still.test.clienthello")
    private let listener: NWListener
    private var client: NWConnection?
    private var peer: NWConnection?
    private var gate = TLSClientHelloGate(expectedHost: "pbs.twimg.com", now: 0, timeout: 4)!
    private var completed = false
    private let completion: (Result<TLSClientHello, Error>) -> Void
    private enum Failure: Error { case refused, eof, timedOut }

    init(completion: @escaping (Result<TLSClientHello, Error>) -> Void) throws {
        self.completion = completion
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        self.listener = try NWListener(using: parameters)
    }

    func start() {
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, !self.completed else { return }
            switch state {
            case .ready:
                guard self.client == nil, let port = self.listener.port else { return }
                let tls = NWProtocolTLS.Options()
                sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, "pbs.twimg.com")
                let client = NWConnection(host: "127.0.0.1", port: port, using: NWParameters(tls: tls))
                self.client = client
                client.start(queue: self.queue)
            case .failed(let error): self.finish(.failure(error))
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] peer in
            guard let self, !self.completed, self.peer == nil else { peer.cancel(); return }
            self.peer = peer
            peer.start(queue: self.queue)
            self.receive(peer)
        }
        listener.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 4) { [weak self] in self?.finish(.failure(Failure.timedOut)) }
    }

    func stop() { queue.sync { cancel() } }

    private func receive(_ peer: NWConnection) {
        peer.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, eof, error in
            guard let self, !self.completed else { return }
            if let error { return self.finish(.failure(error)) }
            // Fragment every received byte to exercise the real stream gate's buffering.
            if let data {
                for byte in data {
                    switch self.gate.consume([byte], now: 0) {
                    case .waiting: break
                    case .matched(let hello): return self.finish(.success(hello))
                    case .refused: return self.finish(.failure(Failure.refused))
                    }
                }
            }
            if eof { self.finish(.failure(Failure.eof)) }
            else { self.receive(peer) }
        }
    }

    private func finish(_ result: Result<TLSClientHello, Error>) {
        guard !completed else { return }
        completed = true
        cancel()
        completion(result)
    }

    private func cancel() { listener.cancel(); client?.cancel(); peer?.cancel() }
}
