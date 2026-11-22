import Foundation
import XCTest
@testable import StillMedia

/// Ports of Mp4KindTests, Mp4HeaderTests and test_byte_range.
final class MP4InspectorTests: XCTestCase {
    func kind(_ bytes: [UInt8]) -> MP4Kind { MP4Inspector.kind(Data(bytes)) }

    func testInitSegment() {
        XCTAssertEqual(kind(box("ftyp", Array("iso5".utf8)) + box("moov", [UInt8](repeating: 0, count: 32))), .initSegment)
    }

    func testFragment() {
        XCTAssertEqual(kind(box("styp") + box("moof", [UInt8](repeating: 0, count: 16)) + box("mdat", [UInt8](repeating: 1, count: 64))), .segment)
        XCTAssertEqual(kind(box("moof", [UInt8](repeating: 0, count: 16)) + box("mdat", [UInt8](repeating: 1, count: 64))), .segment)
    }

    func testFullFile() {
        XCTAssertEqual(kind(box("ftyp") + box("moov") + box("mdat", [UInt8](repeating: 1, count: 8))), .full)
    }

    func testTsAndGarbage() {
        let packet: [UInt8] = [0x47] + [UInt8](repeating: 0, count: 187)
        let ts = packet + packet + packet
        XCTAssertEqual(kind(ts), .ts)
        XCTAssertEqual(kind([0xff, 0xd8, 0xff, 0xe0] + Array(" jpeg".utf8)), .other)
        XCTAssertEqual(kind([]), .other)
    }

    func testTruncatedRangeDoesNotCrash() {
        let body = box("ftyp") + bigEndian32(10_000_000) + Array("mdat".utf8) + [UInt8](repeating: 0, count: 10)
        XCTAssertEqual(kind(body), .other)
    }

    func testLargeSizeAndZeroSizeBoxes() {
        // size == 1: 64-bit largesize follows the type.
        let large: [UInt8] = bigEndian32(1) + Array("moov".utf8) + [0, 0, 0, 0] + bigEndian32(16)
        XCTAssertEqual(kind(large + box("mdat", [1])), .full)
        // size == 0: box runs to the end of the body.
        XCTAssertEqual(kind(box("moof") + bigEndian32(0) + Array("mdat".utf8) + [1, 2, 3]), .segment)
        // Huge 64-bit size never overflows.
        let huge: [UInt8] = bigEndian32(1) + Array("moov".utf8) + [UInt8](repeating: 0xff, count: 8)
        XCTAssertEqual(kind(huge), .initSegment)
        XCTAssertNil(MP4Inspector.header(Data(box("ftyp") + huge)))
    }

    func testSlicedBodyIsRead() {
        let bytes = [UInt8](repeating: 9, count: 5) + box("ftyp") + box("moov")
        let data = Data(bytes)[5...]
        XCTAssertEqual(MP4Inspector.kind(data), .initSegment)
    }

    func testFaststartFirstRangeYieldsHeaderOnly() {
        let hdr = box("ftyp", Array("isom".utf8)) + box("free") + box("moov", [UInt8](repeating: 0, count: 40))
        let firstRange = hdr + bigEndian32(10_000_000) + Array("mdat".utf8) + [UInt8](repeating: 1, count: 100)
        XCTAssertEqual(MP4Inspector.header(Data(firstRange)), Data(hdr))
    }

    func testNoHeaderWhenMediaPrecedesMoov() {
        let body = box("ftyp") + box("mdat", [UInt8](repeating: 1, count: 16)) + box("moov", [UInt8](repeating: 0, count: 8))
        XCTAssertNil(MP4Inspector.header(Data(body)))
    }

    func testNoHeaderWhenMoovTruncated() {
        let body = box("ftyp") + bigEndian32(5000) + Array("moov".utf8) + [UInt8](repeating: 0, count: 10)
        XCTAssertNil(MP4Inspector.header(Data(body)))
        XCTAssertNil(MP4Inspector.header(Data([0xff, 0xd8, 0xff] + Array(" jpeg".utf8))))
        XCTAssertNil(MP4Inspector.header(Data()))
    }

    func testNoHeaderOverFourMiB() {
        var body = box("ftyp")
        let moovSize = MP4Inspector.headerMaxBytes  // ftyp + this > cap
        body += bigEndian32(UInt32(moovSize)) + Array("moov".utf8) + [UInt8](repeating: 0, count: moovSize - 8)
        XCTAssertNil(MP4Inspector.header(Data(body)))
    }

    func testByteRange() {
        func r(_ q: String, _ cr: String) -> [Int?] {
            let (s, t) = MP4Inspector.byteRange(query: q, contentRange: cr)
            return [s, t]
        }
        XCTAssertEqual(r("", "bytes 1000-1999/50000"), [1000, 50000])
        XCTAssertEqual(r("", "bytes 0-9/*"), [0, nil])
        XCTAssertEqual(r("efg=x&bytestart=884736&byteend=1769471", ""), [884736, nil])
        XCTAssertEqual(r("", ""), [nil, nil])
        // Edge cases checked against media.py.
        XCTAssertEqual(r("a=1&bytestart=12x&bytestart=5", ""), [12, nil])
        XCTAssertEqual(r("xbytestart=5", ""), [nil, nil])
        XCTAssertEqual(r("", "foo bytes 1-2/3"), [1, 3])
        XCTAssertEqual(r("bytestart=9", "bytes x"), [9, nil])
        XCTAssertEqual(r("", "bytes 5-9/*"), [5, nil])
        XCTAssertEqual(r("", "bytes5-9/10"), [nil, nil])
    }
}
