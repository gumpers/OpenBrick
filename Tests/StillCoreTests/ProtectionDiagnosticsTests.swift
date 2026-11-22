import XCTest
@testable import StillCore

final class ProtectionDiagnosticsTests: XCTestCase {
    func testErrorChainPreservesCauseWithoutCredentials() {
        let underlying = NSError(domain: "CipherML.AuthenticationError", code: 3, userInfo: [NSLocalizedDescriptionKey: "failed to fetch token Bearer private-example"])
        let error = NSError(domain: "com.apple.CipherML", code: 1100, userInfo: [
            NSLocalizedDescriptionKey: "Could not configure service", NSUnderlyingErrorKey: underlying,
            NSLocalizedFailureReasonErrorKey: "issuer unavailable", "rawToken": "never-print-user-info"])
        let message = ProtectionDiagnostics.error(error, secrets: ["private-example"])
        XCTAssertTrue(message.contains("com.apple.CipherML (code 1100)"))
        XCTAssertTrue(message.contains("CipherML.AuthenticationError (code 3)"))
        XCTAssertTrue(message.contains("failed to fetch token"))
        XCTAssertFalse(message.contains("private-example"))
        XCTAssertFalse(message.contains("never-print-user-info"))
    }
    func testEndpointCredentialsAreRemoved() {
        let text = ProtectionDiagnostics.sanitized("Failed https://user:password@example.test/issue?key=private-query#secret")
        XCTAssertTrue(text.contains("example.test/issue"))
        for secret in ["user:", "password", "private-query", "#secret"] { XCTAssertFalse(text.contains(secret)) }
    }
}
