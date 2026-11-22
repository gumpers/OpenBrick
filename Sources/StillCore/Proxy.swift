import Foundation
import Network

public struct ProxyRequest {
    public let host: String
    public let port: UInt16
    public let tunnel: Bool
    public let forwardedHeader: Data
    public static let maximumHeader = 16_384
    public init(header: Data) throws {
        guard header.count <= Self.maximumHeader, let text = String(data: header, encoding: .utf8) else { throw ListError.invalid("Invalid proxy request") }
        let lines = text.components(separatedBy: "\r\n"), first = lines.first?.split(separator: " ") ?? []
        guard first.count == 3, ["HTTP/1.0", "HTTP/1.1"].contains(String(first[2])) else { throw ListError.invalid("Invalid request line") }
        let headerToken = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-.^_`|~".utf8)
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                  line[..<colon].utf8.allSatisfy({ headerToken.contains($0) }),
                  line.utf8.allSatisfy({ $0 >= 32 || $0 == 9 }) else { throw ListError.invalid("Invalid HTTP header") }
        }
        tunnel = first[0] == "CONNECT"
        if tunnel {
            let parts = first[1].split(separator: ":")
            guard parts.count == 2, parts[1] == "443" else { throw ListError.invalid("CONNECT is restricted to port 443") }
            host = try Domain.normalize(String(parts[0])); port = 443; forwardedHeader = Data()
        } else {
            guard ["GET", "HEAD"].contains(String(first[0])) else { throw ListError.invalid("Plain HTTP supports GET and HEAD only; use HTTPS for other methods") }
            guard let url = URL(string: String(first[1])), url.scheme == "http", url.user == nil, url.password == nil,
                  let destination = url.host, (url.port ?? 80) == 80 else { throw ListError.invalid("HTTP proxy requires an absolute HTTP URL on port 80") }
            host = try Domain.normalize(destination); port = 80
            let hostHeaders = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
            guard hostHeaders.count == 1,
                  (try? Domain.normalize(String(hostHeaders[0].dropFirst(5)).trimmingCharacters(in: .whitespaces))) == host else { throw ListError.invalid("Host header does not match destination") }
            guard !lines.contains(where: { $0.lowercased().hasPrefix("transfer-encoding:") || ($0.lowercased().hasPrefix("content-length:") && $0.dropFirst(15).trimmingCharacters(in: .whitespaces) != "0") }) else { throw ListError.invalid("HTTP request bodies are not supported") }
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw ListError.invalid("Invalid HTTP URL") }
            let path = (components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath) + (components.percentEncodedQuery.map { "?" + $0 } ?? "")
            let kept = lines.dropFirst().filter { !$0.isEmpty && !$0.lowercased().hasPrefix("proxy-connection:") && !$0.lowercased().hasPrefix("proxy-authorization:") && !$0.lowercased().hasPrefix("connection:") }
            forwardedHeader = Data((["\(first[0]) \(path) \(first[2])"] + kept + ["Connection: close", "", ""]).joined(separator: "\r\n").utf8)
        }
    }
}

/// Explicit loopback proxy. It changes no system settings, never MITMs TLS and never logs hosts.
public final class LoopbackProxy {
    private let queue = DispatchQueue(label: "still.loopback")
    private var listener: NWListener?
    private var connections: [UUID: ProxySession] = [:]
    private let decide: (String) -> Decision
    private let fixturePort: UInt16?
    public var onState: ((String) -> Void)?
    /// Called if the listener fails, such as when its port is taken, with Network's reason.
    public var onFailure: ((NWError) -> Void)?
    public init(fixturePort: UInt16? = nil, decide: @escaping (String) -> Decision) { self.decide = decide; self.fixturePort = fixturePort }
    /// Port 0 asks for any free port; the ready message names the one it got.
    public func start(port: UInt16 = 18765) throws {
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)
        let newListener = try NWListener(using: parameters)
        listener = newListener
        newListener.stateUpdateHandler = { [weak self, weak newListener] state in
            switch state {
            case .ready: self?.onState?("Listening on 127.0.0.1:\(newListener?.port?.rawValue ?? port).")
            case .failed(let error): self?.onState?("The local proxy failed. Your device’s connection is unchanged."); self?.onFailure?(error)
            default: break
            }
        }
        newListener.newConnectionHandler = { [weak self] connection in
            guard let self, self.connections.count < 64 else { connection.cancel(); return }
            let id = UUID()
            let session = ProxySession(client: connection, queue: self.queue, fixturePort: self.fixturePort, decide: self.decide) { [weak self] in self?.connections.removeValue(forKey: id) }
            self.connections[id] = session; session.start()
        }
        newListener.start(queue: queue)
    }
    public func stop() {
        queue.async { [self] in
            self.listener?.cancel(); self.listener = nil
            Array(self.connections.values).forEach { $0.finish() }; self.connections.removeAll()
            self.onState?("The local proxy is stopped. Your device’s connection is unchanged.")
        }
    }
    deinit { listener?.cancel() }
}

private final class ProxySession {
    let client: NWConnection, queue: DispatchQueue, fixturePort: UInt16?, decide: (String) -> Decision, completion: () -> Void
    var remote: NWConnection?, header = Data(), ended = false
    var timeout: DispatchWorkItem?
    init(client: NWConnection, queue: DispatchQueue, fixturePort: UInt16?, decide: @escaping (String) -> Decision, completion: @escaping () -> Void) {
        self.client = client; self.queue = queue; self.fixturePort = fixturePort; self.decide = decide; self.completion = completion
    }
    func start() {
        client.stateUpdateHandler = { [weak self] state in if case .failed = state { self?.finish() } }
        client.start(queue: queue); resetTimeout(); readHeader()
    }
    func resetTimeout() {
        timeout?.cancel(); let work = DispatchWorkItem { [weak self] in self?.finish() }
        timeout = work; queue.asyncAfter(deadline: .now() + 60, execute: work)
    }
    func readHeader() {
        client.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
            guard let self, !self.ended else { return }
            if let data { self.header.append(data) }
            if let range = self.header.range(of: Data("\r\n\r\n".utf8)) {
                let prefix = self.header.subdata(in: 0..<range.upperBound)
                let remainder = self.header.subdata(in: range.upperBound..<self.header.count)
                do { try self.route(ProxyRequest(header: prefix), remainder: remainder) } catch { self.respond(400, "Invalid request") }
            } else if self.header.count > ProxyRequest.maximumHeader { self.respond(431, "Request header too large") }
            else if done || error != nil { self.finish() } else { self.readHeader() }
        }
    }
    func route(_ request: ProxyRequest, remainder: Data) throws {
        guard request.tunnel || remainder.isEmpty else { respond(400, "HTTP pipelining is not supported"); return }
        let decision = decide(request.host)
        guard decision.action == .allow else { respond(403, "OpenBrick blocked this destination. Reason: \(decision.reason). Open OpenBrick to add an exception or pause locally."); return }
        let target: String, port: UInt16
        if let fixturePort {
            // Test mode NEVER reaches the internet, including CONNECT tunnels.
            guard request.host.hasSuffix(".fixture.test") else { respond(502, "Fixture destination unavailable"); return }
            target = "127.0.0.1"; port = request.tunnel ? fixturePort + 1 : fixturePort
        } else { target = request.host; port = request.port }
        let upstream = NWConnection(host: NWEndpoint.Host(target), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        remote = upstream
        upstream.stateUpdateHandler = { [weak self] state in
            guard let self, !self.ended else { return }
            switch state {
            case .ready:
                upstream.stateUpdateHandler = { [weak self] state in if case .failed = state { self?.finish() } }
                if request.tunnel {
                    self.client.send(content: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8), completion: .contentProcessed { [weak self] error in
                        guard error == nil else { self?.finish(); return }; self?.relayStart(remainder: remainder, initial: Data(), tunnel: true)
                    })
                } else { self.relayStart(remainder: remainder, initial: request.forwardedHeader, tunnel: false) }
            case .failed, .waiting: self.respond(502, "Destination unavailable. OpenBrick has not changed your device connection.")
            default: break
            }
        }
        upstream.start(queue: queue)
    }
    func relayStart(remainder: Data, initial: Data, tunnel: Bool) {
        guard let remote else { return }
        remote.send(content: initial + remainder, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { self?.finish(); return }
            if tunnel { self.relay(self.client, to: remote) }
            self.relay(remote, to: self.client)
        })
    }
    func relay(_ input: NWConnection, to output: NWConnection) {
        input.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self, !self.ended else { return }
            if let data, !data.isEmpty {
                self.resetTimeout()
                output.send(content: data, completion: .contentProcessed { [weak self] sendError in
                    guard let self else { return }
                    if done || error != nil || sendError != nil { self.finish() } else { self.relay(input, to: output) }
                })
            } else if done || error != nil { self.finish() } else { self.relay(input, to: output) }
        }
    }
    func respond(_ status: Int, _ message: String) {
        let body = Data(message.utf8)
        let header = Data("HTTP/1.1 \(status) \(status == 403 ? "Forbidden" : "Error")\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n".utf8)
        client.send(content: header + body, completion: .contentProcessed { [weak self] _ in self?.finish() })
    }
    func finish() {
        guard !ended else { return }; ended = true; timeout?.cancel(); client.cancel(); remote?.cancel(); completion()
    }
}
