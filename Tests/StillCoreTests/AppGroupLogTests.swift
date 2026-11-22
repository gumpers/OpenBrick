import XCTest
@testable import StillCore

final class AppGroupLogTests: XCTestCase {
    func decodeDates(_ data: Data) throws -> [Date] { try MediaRelockLog.decode(data) }

    func testAMissingFileStartsEmpty() {
        guard case let .contents(value) = AppGroupLog.existing(fileExists: false, data: nil, empty: [Date](), decode: decodeDates) else {
            return XCTFail("a missing file must start empty")
        }
        XCTAssertEqual(value, [])
    }

    func testAReadableFileKeepsItsContents() throws {
        let dates = [Date(timeIntervalSince1970: 1_790_000_000)]
        guard case let .contents(value) = AppGroupLog.existing(fileExists: true, data: try MediaRelockLog.encode(dates), empty: [Date](), decode: decodeDates) else {
            return XCTFail("a readable file must be used")
        }
        XCTAssertEqual(value, dates)
    }

    func testAFileThatExistsButDoesntDecodeIsNeverReplaced() {
        guard case .unreadable = AppGroupLog.existing(fileExists: true, data: Data("{\"newer\":true}".utf8), empty: [Date](), decode: decodeDates) else {
            return XCTFail("an undecodable file must be reported unreadable, so the caller skips the write")
        }
    }

    func testAnEmptyFileIsUnreadableNotEmpty() {
        guard case .unreadable = AppGroupLog.existing(fileExists: true, data: Data(), empty: [Date](), decode: decodeDates) else {
            return XCTFail("a 0-byte file isn't valid JSON, so it must not be replaced")
        }
    }

    func testAFileThatExistsButCantBeReadIsNeverReplaced() {
        // Before the first unlock a protected file exists but its contents can't be read.
        guard case .unreadable = AppGroupLog.existing(fileExists: true, data: nil, empty: [ProtectionDropEvent](), decode: ProtectionDropLog.decode) else {
            return XCTFail("an unreadable file must be reported unreadable")
        }
    }

    func testTheURLFormReadsTheDisk() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(MediaRelockLog.fileName)
        guard case .contents(let empty) = AppGroupLog.existing(at: url, empty: [Date](), decode: decodeDates), empty.isEmpty else {
            return XCTFail("missing on disk must start empty")
        }
        try Data("not json".utf8).write(to: url)
        guard case .unreadable = AppGroupLog.existing(at: url, empty: [Date](), decode: decodeDates) else {
            return XCTFail("garbage on disk must be unreadable")
        }
    }
}
