// Still integration regression tests. Apple PIR implementation remains under Apache-2.0.
import Foundation
import HomomorphicEncryption
import Hummingbird
import HummingbirdTesting
@testable import PIRService
import PIRServiceTesting
import PrivateInformationRetrieval
import Testing

struct StillIntegrationTests {
    @Test func actualURLDatabaseEncryptedLookups() async throws {
        guard let directory = ProcessInfo.processInfo.environment["STILL_PIR_DATASET"] else { throw StillTestError.missingDataset }
        let source = URL(fileURLWithPath: directory, isDirectory: true)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: source.appendingPathComponent("url-prefilter.json"))) as! [String: Any]
        #expect((manifest["entryCount"] as? Int ?? 0) > 0)
        let usecaseName = manifest["pirUsecase"] as? String ?? "dev.openbrick.still.phone-protection.url.filtering"
        let shardCount = try FileManager.default.contentsOfDirectory(atPath: directory).filter { $0.hasPrefix("url-") && $0.hasSuffix(".bin") }.count
        #expect(shardCount > 0)
        let json: [String: Any] = ["tokens": [], "usecases": [["fileStem": source.appendingPathComponent("url").path, "shardCount": shardCount, "name": usecaseName]]]
        let configuration = try JSONDecoder().decode(ServerConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
        let store = UsecaseStore()
        for usecase in configuration.usecases { try await store.set(name: usecase.name, usecase: loadUsecase(usecase: usecase)) }
        let app = try await buildApplication(configuration: .init(address: .hostname("127.0.0.1", port: 0)), usecaseStore: store)
        try await app.test(.live) { transport in
            var client = PIRClient<MulPirClient<Bfv<UInt32>>>(connection: transport)
            let rows = try String(contentsOf: source.appendingPathComponent("input.txtpb"), encoding: .utf8).split(separator: "\n")
            let known = rows.compactMap { line -> String? in let parts = line.split(separator: "\""); return parts.count >= 2 ? String(parts[1]) : nil }.filter { $0 != "apple.com/url-filter-test" }
            let names = Array(known.prefix(2)) + ["health.fixture.test", "art.fixture.test", "education.fixture.test", "apple.com/url-filter-test"]
            let clock = ContinuousClock()
            let started = clock.now
            let results = try await client.request(keywords: names.map { Array($0.utf8) }, usecase: usecaseName)
            #expect(results[0] == Array("1".utf8))
            #expect(results[1] == Array("1".utf8))
            #expect(results[2] == nil && results[3] == nil && results[4] == nil)
            #expect(results[5] == Array("1".utf8))
            // Reports are deliberately unavailable, not accepted and logged by the upstream sample.
            let report = try await transport.execute(uri: "/report", method: .post)
            #expect(report.status == .notFound)
            print("Still real encrypted PIR: 3 deny matches, 3 benign misses; report endpoint404; elapsed \(started.duration(to: clock.now))")
        }
    }
    enum StillTestError: Error { case missingDataset }
}
