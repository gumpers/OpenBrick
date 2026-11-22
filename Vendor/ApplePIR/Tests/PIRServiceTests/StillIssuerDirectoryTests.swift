import Foundation
import Logging
@testable import PIRService
import Testing

struct StillIssuerDirectoryTests {
    @Test func configuredAbsoluteIssuerReachesDirectory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = directory.appendingPathComponent("config.json")
        let expected = "http://my-mac.local:8080/issue"
        let data: [String: Any] = ["issuerRequestUri": expected, "tokens": [], "usecases": []]
        try JSONSerialization.data(withJSONObject: data).write(to: config)
        let state = try PrivacyPassState()
        let reload = ReloadService(configFile: config, usecaseStore: UsecaseStore(), privacyPassState: state, reportStore: ReportStore(), logger: Logger(label: "issuer-test"))
        try await reload.reloadConfiguration()
        let response = try await PrivacyPassController(state: state).issuerDirectory()
        #expect(response.issuerRequestUri.absoluteString == expected)
    }
    @Test func invalidIssuerRejectedWithoutChangingPreviousValue() async throws {
        let state = try PrivacyPassState()
        try await state.setIssuerRequestURI("http://my-mac.local:8080/issue")
        for invalid in ["/issue", "http://my-mac.local:8080/", "http://user:secret@my-mac.local/issue", "https://example.test/issue?token=example"] {
            do { try await state.setIssuerRequestURI(invalid); Issue.record("Invalid issuer accepted") } catch {}
        }
        #expect(await state.issuerRequestURI.absoluteString == "http://my-mac.local:8080/issue")
    }
}
