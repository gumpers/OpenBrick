// Open-loop load test for the hosted PIR service (Server/PIRHosting/README.md, "Load test").
// Simulated devices each upload their own evaluation key, then queries arrive at a fixed average rate
// (exponential gaps, seeded), each on the next device. A device answers one query at a time, like a
// phone. Every answer is decrypted and checked. Latency runs from when the query was due to when its
// answer is decrypted: any wait for the device, encrypt, send, server work, receive, decrypt.
//
// Environment: PIR_URL, PIR_USER_TOKEN, PIR_USECASE, PIR_KEYWORD (a keyword in the dataset),
// PIR_LOAD_RATE (queries/s), PIR_LOAD_SECONDS, PIR_LOAD_DEVICES, PIR_LOAD_SEED, PIR_PASS_P95_MS.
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
    var port: Int? { nil }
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

/// One simulated phone: its own keys, one query at a time. PIRClient isn't Sendable, so each device is
/// only ever used by one task: the warm-up loop, then its own task in the run.
final class Device: @unchecked Sendable {
    private var client: PIRClient<MulPirClient<Bfv<UInt32>>>
    init(connection: NetworkClient, userToken: String) {
        client = PIRClient(connection: connection, platform: .iOS18, userToken: userToken)
    }
    func query(_ keyword: [UInt8], usecase: String) async throws -> [UInt8]? {
        try await client.request(keywords: [keyword], usecase: usecase).first ?? nil
    }
}

/// Seeded so a run can be repeated exactly.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }

@main struct Main {
    static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let token = env["PIR_USER_TOKEN"], let keywordText = env["PIR_KEYWORD"] else {
            throw NSError(domain: "pir-loadtest", code: 1, userInfo: [NSLocalizedDescriptionKey: "set PIR_USER_TOKEN and PIR_KEYWORD"])
        }
        let usecase = env["PIR_USECASE"] ?? "dev.openbrick.still.phone-protection.url.filtering"
        let rate = Double(env["PIR_LOAD_RATE"] ?? "3.5")!
        let duration = Double(env["PIR_LOAD_SECONDS"] ?? "120")!
        let deviceCount = Int(env["PIR_LOAD_DEVICES"] ?? "16")!
        let passP95 = Double(env["PIR_PASS_P95_MS"] ?? "1500")!
        var rng = SplitMix64(state: UInt64(env["PIR_LOAD_SEED"] ?? "17") ?? 17)
        let keyword = Array(keywordText.utf8)
        // Let every device have its own connection; the default caps HTTP/1 connections per host at 8.
        var configuration = HTTPClient.Configuration()
        configuration.connectionPool = .init(idleTimeout: .seconds(60), concurrentHTTP1ConnectionsPerHostSoftLimit: max(8, deviceCount))
        let http = HTTPClient(eventLoopGroupProvider: .singleton, configuration: configuration)
        let connection = NetworkClient(client: http, baseURL: env["PIR_URL"] ?? "http://127.0.0.1:18090")

        // Each device fetches the config and uploads its key once, as a phone does on first use.
        var devices: [Device] = []
        let warmStart = ContinuousClock.now
        for _ in 0..<deviceCount {
            let device = Device(connection: connection, userToken: token)
            guard try await device.query(keyword, usecase: usecase) == Array("1".utf8) else {
                throw NSError(domain: "pir-loadtest", code: 2, userInfo: [NSLocalizedDescriptionKey: "warm-up answer was wrong; is PIR_KEYWORD in the dataset?"])
            }
            devices.append(device)
        }
        let warm = seconds(warmStart.duration(to: .now))

        let start = ContinuousClock.now
        var offsets: [Double] = []
        var t = 0.0
        while true {
            t += -log(1 - Double.random(in: 0..<1, using: &rng)) / rate
            if t >= duration { break }
            offsets.append(t)
        }
        // Query i goes to device i % count. Each device runs its own queries in order, so a query
        // that comes due while its device is busy waits, and that wait counts in its latency.
        let results = await withTaskGroup(of: [(Double, Bool)].self, returning: [(Double, Bool)].self) { group in
            for (d, device) in devices.enumerated() {
                let mine = stride(from: d, to: offsets.count, by: devices.count).map { offsets[$0] }
                group.addTask {
                    var out: [(Double, Bool)] = []
                    for offset in mine {
                        let due = start + .milliseconds(Int(offset * 1000))
                        try? await Task.sleep(until: due, clock: .continuous)
                        let ok = (try? await device.query(keyword, usecase: usecase)) == Array("1".utf8)
                        out.append((seconds(due.duration(to: .now)), ok))
                    }
                    return out
                }
            }
            var all: [(Double, Bool)] = []
            for await part in group { all += part }
            return all
        }
        let wall = seconds(start.duration(to: .now))
        try? await http.shutdown()

        let latencies = results.filter(\.1).map(\.0).sorted()
        let failures = results.count - latencies.count
        func pct(_ p: Double) -> Double { latencies.isEmpty ? .nan : latencies[min(latencies.count - 1, Int((Double(latencies.count - 1) * p).rounded(.up)))] * 1000 }
        let p95 = pct(0.95)
        let pass = failures == 0 && p95 < passP95
        print(String(format: "target_rate_qps=%.2f duration_s=%.0f devices=%d warmup_s=%.1f", rate, duration, deviceCount, warm))
        print(String(format: "queries=%d ok=%d failed=%d achieved_qps=%.2f wall_s=%.1f", results.count, latencies.count, failures, Double(latencies.count) / wall, wall))
        print(String(format: "p50_ms=%.0f p95_ms=%.0f p99_ms=%.0f max_ms=%.0f", pct(0.50), p95, pct(0.99), (latencies.last ?? .nan) * 1000))
        print(String(format: "pass_condition=p95<%.0fms and no failures: %@", passP95, pass ? "PASS" : "FAIL"))
        exit(pass ? 0 : 1)
    }
}
