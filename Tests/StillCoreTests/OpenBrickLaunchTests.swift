import XCTest
@testable import StillCore

final class OpenBrickLaunchTests: XCTestCase {
    func testNamedComparisonIsOffByDefault() {
        #if OPENBRICK_NAMED_COMPARISON
        XCTAssertNotNil(OpenBrickLaunch.namedComparison)
        #else
        XCTAssertNil(OpenBrickLaunch.namedComparison)
        #endif
    }

    func testUserFacingStatusCopyUsesTheOpenBrickName() {
        let check = MediaProtectionCheck()
        XCTAssertFalse(check.summary.contains("Crossed"))
        XCTAssertFalse(LockStatus.resolve(LockInput()).detail.contains("Crossed"))
    }
}
