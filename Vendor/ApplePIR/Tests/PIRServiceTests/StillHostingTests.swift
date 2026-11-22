import Foundation
import HomomorphicEncryptionProtobuf
import Hummingbird
import PrivateInformationRetrievalProtobuf
@testable import PIRService
import PrivacyPass
import Testing

/// Still's hosting changes (STILL-CHANGES.md): a durable issuer key, and idle expiry for evaluation keys.
struct StillHostingTests {
    @Test func issuerKeyComesFromTheNamedFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("issuer-key.pem")
        let key = try PrivacyPass.PrivateKey()
        try key.pemRepresentation.write(to: file, atomically: true, encoding: .utf8)
        let environment = ["PIR_ISSUER_PRIVATE_KEY_FILE": file.path, "PIR_REQUIRE_ISSUER_KEY": "1"]
        let first = try PrivacyPassState.issuerPrivateKey(environment: environment)
        let second = try PrivacyPassState.issuerPrivateKey(environment: environment)
        #expect(try first.publicKey.spki() == key.publicKey.spki())
        #expect(try second.publicKey.spki() == key.publicKey.spki())
    }

    @Test func aRequiredKeyThatIsMissingStopsTheService() {
        #expect(throws: (any Error).self) { try PrivacyPassState.issuerPrivateKey(environment: ["PIR_REQUIRE_ISSUER_KEY": "1"]) }
        #expect(throws: (any Error).self) {
            try PrivacyPassState.issuerPrivateKey(environment: ["PIR_REQUIRE_ISSUER_KEY": "1", "PIR_ISSUER_PRIVATE_KEY_FILE": "/nonexistent/issuer-key.pem"])
        }
        #expect(throws: (any Error).self) {
            try PrivacyPassState.issuerPrivateKey(environment: ["PIR_ISSUER_PRIVATE_KEY_FILE": "/nonexistent/issuer-key.pem"])
        }
    }

    @Test func withoutEitherVariableEachStartMakesANewKey() throws {
        let first = try PrivacyPassState.issuerPrivateKey(environment: [:])
        let second = try PrivacyPassState.issuerPrivateKey(environment: [:])
        #expect(try first.publicKey.spki() != second.publicKey.spki())
    }

    @Test func evaluationKeyExpiryIsAPositiveNumberOfSecondsOrNone() {
        #expect(PIRServiceController.evaluationKeyTTL(environment: [:]) == nil)
        #expect(PIRServiceController.evaluationKeyTTL(environment: ["PIR_EVALUATION_KEY_TTL_SECONDS": "604800"]) == .seconds(604_800))
        for invalid in ["0", "-5", "7d", ""] {
            #expect(PIRServiceController.evaluationKeyTTL(environment: ["PIR_EVALUATION_KEY_TTL_SECONDS": invalid]) == nil)
        }
    }

    private typealias EvaluationKey = Apple_SwiftHomomorphicEncryption_Api_Shared_V1_EvaluationKey

    private func evaluationKey(timestamp: UInt64) -> EvaluationKey {
        var key = EvaluationKey()
        key.metadata.timestamp = timestamp
        key.metadata.identifier = Data("config".utf8)
        return key
    }

    private func stored(_ store: some PersistDriver, _ name: String) async throws -> UInt64? {
        let value: Protobuf<EvaluationKey>? = try await store.get(key: name, as: Protobuf<EvaluationKey>.self)
        return value?.message.metadata.timestamp
    }

    @Test func idleKeysExpireAndAKeyUploadedAgainIsUsable() async throws {
        let store = MemoryPersistDriver()
        var controller = PIRServiceController(usecases: UsecaseStore(), evaluationKeyStore: store)
        controller.evaluationKeyTTL = .milliseconds(300)
        try await controller.store(key: "user/config", evaluationKey(timestamp: 1))
        #expect(try await stored(store, "user/config") == 1)
        try await Task.sleep(for: .milliseconds(900))
        #expect(try await stored(store, "user/config") == nil)
        // The device sees the key missing and uploads it again: it must get a fresh deadline.
        try await controller.store(key: "user/config", evaluationKey(timestamp: 2))
        #expect(try await stored(store, "user/config") == 2)
    }

    @Test func aQueryKeepsItsKeyAliveButNeverRestoresAnOlderOne() async throws {
        let store = MemoryPersistDriver()
        var controller = PIRServiceController(usecases: UsecaseStore(), evaluationKeyStore: store)
        controller.evaluationKeyTTL = .seconds(1)
        let used = evaluationKey(timestamp: 1)
        try await controller.store(key: "user/config", used)
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(400))
            try await controller.refresh(key: "user/config", used: used)
        }
        #expect(try await stored(store, "user/config") == 1)  // 1.2 s in, past the first deadline, kept alive by use
        // The device uploaded a newer key while a query that used the old one was running.
        try await controller.store(key: "user/config", evaluationKey(timestamp: 2))
        try await controller.refresh(key: "user/config", used: used)
        #expect(try await stored(store, "user/config") == 2)
    }

    @Test func withoutExpiryKeysStayAndStoringDoesNotRecurse() async throws {
        let store = MemoryPersistDriver()
        var controller = PIRServiceController(usecases: UsecaseStore(), evaluationKeyStore: store)
        controller.evaluationKeyTTL = nil
        try await controller.store(key: "user/config", evaluationKey(timestamp: 3))
        try await controller.refresh(key: "user/config", used: evaluationKey(timestamp: 3))
        #expect(try await stored(store, "user/config") == 3)
    }
}
