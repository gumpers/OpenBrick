import AsyncHTTPClient
import Foundation
import HTTPTypes
import HomomorphicEncryption
@testable import HummingbirdTesting
import NIOCore
import PIRServiceTesting
import PrivateInformationRetrieval
import PrivacyPass

struct NetworkClient: TestClientProtocol {
    let client: HTTPClient
    let baseURL: String
    var port: Int? { 18082 }
    func executeRequest(uri: String, method: HTTPRequest.Method, headers: HTTPFields, body: ByteBuffer?) async throws -> TestResponse {
        var request = HTTPClientRequest(url: baseURL + (uri.hasPrefix("/") ? uri : "/" + uri))
        request.method = .RAW(value: method.rawValue)
        for header in headers { request.headers.add(name: header.name.rawName, value: header.value) }
        request.body = body.map { .bytes($0) }
        let response = try await client.execute(request, deadline: .now() + .seconds(90))
        let bytes = try await response.body.collect(upTo: 128 * 1024 * 1024)
        return TestResponse(head: HTTPResponse(status: .init(code: Int(response.status.code))), body: bytes, trailerHeaders: nil)
    }
}

@main struct Main {
    static func main() async throws {
        let count = Int(ProcessInfo.processInfo.environment["PIR_LOAD_COUNT"] ?? "8")!
        guard let userToken = ProcessInfo.processInfo.environment["PIR_USER_TOKEN"] else { throw NSError(domain: "PIRLoad.missingToken", code: 1) }
        let usecase = ProcessInfo.processInfo.environment["PIR_USECASE"] ?? "dev.openbrick.still.phone-protection.url.filtering"
        let http = HTTPClient(eventLoopGroupProvider: .singleton)
        defer { Task { try? await http.shutdown() } }
        let connection = NetworkClient(client: http, baseURL: ProcessInfo.processInfo.environment["PIR_URL"] ?? "http://127.0.0.1:18082")
        var pir = PIRClient<MulPirClient<Bfv<UInt32>>>(connection: connection, platform: .iOS18, userToken: userToken)
        _ = try await pir.request(keywords: [Array("staging.example.test".utf8)], usecase: usecase)
        var samples: [Double] = []; samples.reserveCapacity(count)
        var successes = 0
        for _ in 0..<count {
            let start = ContinuousClock.now
            let values = try await pir.request(keywords: [Array("staging.example.test".utf8)], usecase: usecase)
            let elapsed = start.duration(to: .now)
            guard values.count == 1 && values[0] == Array("1".utf8) else { throw NSError(domain: "PIRLoad", code: 1) }
            successes += 1
            samples.append(Double(elapsed.components.attoseconds) / 1e18 + Double(elapsed.components.seconds))
        }
        samples.sort()
        func percentile(_ p: Double) -> Double { samples[min(samples.count - 1, Int(Double(samples.count - 1) * p))] * 1000 }
        print(String(format: "queries=%d successes=%d p50_ms=%.2f p95_ms=%.2f total_s=%.3f qps=%.3f", count, successes, percentile(0.50), percentile(0.95), samples.reduce(0,+), Double(successes) / samples.reduce(0,+)))
    }
}
