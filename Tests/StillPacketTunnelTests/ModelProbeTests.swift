import XCTest
import CoreVideo
@testable import StillPacketTunnel
import StillMedia

final class ModelProbeTests: XCTestCase {
    func testSyntheticInputsAreDistinct224BGRA() throws {
        let a = try XCTUnwrap(ModelProbe.makeInput(seed: 0)), b = try XCTUnwrap(ModelProbe.makeInput(seed: 1))
        XCTAssertEqual(CVPixelBufferGetWidth(a), 224)
        XCTAssertEqual(CVPixelBufferGetHeight(a), 224)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(a), kCVPixelFormatType_32BGRA)
        func bytes(_ p: CVPixelBuffer) -> Data {
            CVPixelBufferLockBaseAddress(p, .readOnly); defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
            return Data(bytes: CVPixelBufferGetBaseAddress(p)!, count: CVPixelBufferGetDataSize(p))
        }
        XCTAssertNotEqual(bytes(a), bytes(b))
    }

    /// The filtering loader refuses an uncalibrated export and accepts a calibrated one:
    /// `STILL_STUDENT_MODEL` (raw export) and `STILL_STUDENT_CALIBRATED_MODEL`.
    func testOnlyACalibratedStudentLoadsForFiltering() throws {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["STILL_STUDENT_MODEL"], let calibrated = env["STILL_STUDENT_CALIBRATED_MODEL"] else {
            throw XCTSkip("set STILL_STUDENT_MODEL and STILL_STUDENT_CALIBRATED_MODEL to compiled .mlmodelc")
        }
        XCTAssertThrowsError(try StudentModel(contentsOf: URL(fileURLWithPath: raw))) { error in
            XCTAssertEqual(error as? StudentModelError, .uncalibrated(.missing))
        }
        let student = try StudentModel(contentsOf: URL(fileURLWithPath: calibrated))
        let input = try XCTUnwrap(ModelProbe.makeInput(seed: 4))
        let score = try student.score(input)
        XCTAssertTrue((0...1).contains(score))
        XCTAssertEqual(student.calibration.apply(0), 0)
        XCTAssertEqual(student.calibration.apply(1), 1)
    }

    /// Runs the real harness on a compiled student when one is given:
    /// `STILL_STUDENT_MODEL=/path/Student-pal6.mlmodelc`. Mac numbers check
    /// the harness; they are not the iPhone's (spike S4 measures those).
    func testHarnessOnACompiledStudent() throws {
        guard let path = ProcessInfo.processInfo.environment["STILL_STUDENT_MODEL"] else {
            throw XCTSkip("set STILL_STUDENT_MODEL to a compiled .mlmodelc")
        }
        let report = ModelProbe.run(modelURL: URL(fileURLWithPath: path), timed: 200, warmUp: 20,
                                    deviceModel: "mac", systemVersion: ProcessInfo.processInfo.operatingSystemVersionString)
        XCTAssertNil(report.error)
        XCTAssertEqual(report.runs.map(\.computeUnits), ["cpuAndNeuralEngine", "cpuOnly"])
        for run in report.runs {
            XCTAssertEqual(run.warm?.count, 200)
            XCTAssertEqual(run.scoreRange.count, 2)
            XCTAssertTrue((0...1).contains(run.scoreRange[0]) && (0...1).contains(run.scoreRange[1]))
        }
        if let out = ProcessInfo.processInfo.environment["STILL_STUDENT_REPORT"] {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(report).write(to: URL(fileURLWithPath: out))
        }
    }
}
