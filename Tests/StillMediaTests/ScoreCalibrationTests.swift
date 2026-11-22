import XCTest
@testable import StillMedia

final class ScoreCalibrationTests: XCTestCase {
    private let table = #"{"format":"still.calibration.v1","knots":[[0.0,0.0],[0.35,0.5],[0.5,0.62],[1.0,1.0]]}"#

    func testAppliesPiecewiseLinearAndClamps() throws {
        let c = try ScoreCalibration(metadataJSON: table)
        XCTAssertEqual(c.apply(0), 0)
        XCTAssertEqual(c.apply(1), 1)
        XCTAssertEqual(c.apply(0.35), 0.5, accuracy: 1e-12)
        XCTAssertEqual(c.apply(0.175), 0.25, accuracy: 1e-12)
        XCTAssertEqual(c.apply(-3), 0)
        XCTAssertEqual(c.apply(7), 1)
        XCTAssertEqual(c.apply(.nan), 1, "a broken score fails closed")
        let samples = stride(from: 0.0, through: 1.0, by: 0.01).map(c.apply)
        XCTAssertEqual(samples, samples.sorted(), "monotone")
    }

    func testRefusesMissingOrBrokenTables() {
        let cases: [(String?, ScoreCalibration.Invalid)] = [
            (nil, .missing),
            ("not json", .malformed),
            (#"{"format":"other","knots":[[0,0],[1,1]]}"#, .wrongFormat("other")),
            (#"{"format":"still.calibration.v1","knots":[[0,0]]}"#, .knotCount(1)),
            (#"{"format":"still.calibration.v1","knots":[[0,0.1],[1,1]]}"#, .notAnchored),
            (#"{"format":"still.calibration.v1","knots":[[0,0],[0.5,0.4],[0.5,0.6],[1,1]]}"#, .xNotIncreasing),
            (#"{"format":"still.calibration.v1","knots":[[0,0],[0.4,0.6],[0.6,0.5],[1,1]]}"#, .yDecreasing),
            (#"{"format":"still.calibration.v1","knots":[[0,0],[0.5,1.5],[1,1]]}"#, .outOfRange),
            (#"{"format":"still.calibration.v1","knots":[[0,0],[0.5],[1,1]]}"#, .malformed),
        ]
        for (json, expected) in cases {
            XCTAssertThrowsError(try ScoreCalibration(metadataJSON: json), json ?? "nil") { error in
                XCTAssertEqual(error as? ScoreCalibration.Invalid, expected, json ?? "nil")
            }
        }
        let tooMany = (0...ScoreCalibration.maxKnots).map { [Double($0) / Double(ScoreCalibration.maxKnots), Double($0) / Double(ScoreCalibration.maxKnots)] }
        XCTAssertThrowsError(try ScoreCalibration(knots: tooMany))
    }
}
