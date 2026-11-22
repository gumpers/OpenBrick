import XCTest
@testable import StillCore

// The photo key's session log. Foundation-only, so these also run on
// Linux (scripts/test-portable-core.sh).
final class PhotoKeySessionTests: XCTestCase {
    static func near(_ a: (x0: Double, y0: Double, x1: Double, y1: Double), _ b: [Double]) -> Bool {
        zip([a.x0, a.y0, a.x1, a.y1], b).allSatisfy { abs($0 - $1) < 0.000_01 }
    }

    /// The expected rectangles are eval.py's own `crop_box(row, "subj")` on a 640 x 480 frame, so the
    /// phone crops as the numbers it checks were made.
    func testSubjectCropMatchesTheEvaluation() {
        XCTAssertTrue(Self.near(PhotoKeySubjectCrop.rect(foreground: [0.396875, 0.3333333, 0.20625, 0.3625], saliency: nil, width: 640, height: 480),
                                [0.296094, 0.242708, 0.703906, 0.786458]))
        XCTAssertTrue(Self.near(PhotoKeySubjectCrop.rect(foreground: nil, saliency: [0.1, 0.05, 0.2, 0.1], width: 640, height: 480),
                                [0.05, 0, 0.35, 0.3]))
        XCTAssertTrue(Self.near(PhotoKeySubjectCrop.rect(foreground: nil, saliency: nil, width: 640, height: 480), [0.2, 0.1, 0.8, 0.9]))
        XCTAssertTrue(Self.near(PhotoKeySubjectCrop.rect(foreground: [0.9, 0.9, 0.05, 0.05], saliency: nil, width: 640, height: 480),
                                [0.85, 0.825, 1, 1]))
        XCTAssertTrue(Self.near(PhotoKeySubjectCrop.rect(foreground: [0, 0, 1, 1], saliency: nil, width: 640, height: 480), [0, 0, 1, 1]))
        // A phone frame of the same shape crops the same share of it.
        XCTAssertTrue(Self.near(PhotoKeySubjectCrop.rect(foreground: [0.396875, 0.3333333, 0.20625, 0.3625], saliency: nil, width: 1920, height: 1440),
                                [0.296094, 0.242708, 0.703906, 0.786458]))
        // A malformed box is no box.
        XCTAssertTrue(Self.near(PhotoKeySubjectCrop.rect(foreground: [.nan, 0, 1, 1], saliency: [0.1, 0.05, 0.2], width: 640, height: 480), [0.2, 0.1, 0.8, 0.9]))
    }

    func testWouldMatchIsTheAppsRuleOnDistances() {
        let solid = [true, true, true, false, true]
        XCTAssertTrue(PhotoKeySession.wouldMatch(distances: [0.1, 0.1, 0.1, 0.9, 0.9], solid: solid, threshold: 0.2, required: 3))
        // A frame that looks right but isn't solid doesn't count.
        XCTAssertFalse(PhotoKeySession.wouldMatch(distances: [0.1, 0.1, 0.9, 0.1, 0.9], solid: solid, threshold: 0.2, required: 3))
        // Missing or non-finite distances never count; the threshold is inclusive.
        XCTAssertFalse(PhotoKeySession.wouldMatch(distances: [nil, .nan, 0.2, 0.2, 0.2], solid: [true, true, true, false, false], threshold: 0.2, required: 3))
        XCTAssertTrue(PhotoKeySession.wouldMatch(distances: [0.2, 0.2, 0.2], solid: [true, true, true], threshold: 0.2, required: 3))
        XCTAssertFalse(PhotoKeySession.wouldMatch(distances: [0.1, 0.1, 0.1], solid: [true, true, true], threshold: .nan, required: 3))
        XCTAssertFalse(PhotoKeySession.wouldMatch(distances: [], solid: [], threshold: 1, required: 0))
    }

    func testCosineDistanceAndNearest() {
        XCTAssertEqual(PhotoKeySession.cosineDistance([1, 0], [1, 0]), 0)
        XCTAssertEqual(PhotoKeySession.cosineDistance([1, 0], [0, 2]), 1)
        XCTAssertNil(PhotoKeySession.cosineDistance([1, 0], [1, 0, 0]))
        XCTAssertNil(PhotoKeySession.cosineDistance([0, 0], [1, 0]))
        XCTAssertEqual(PhotoKeySession.nearest([1, 0] as [Float], among: [[0, 1], [1, 1], [1, 0]], distance: PhotoKeySession.cosineDistance), 0)
        XCTAssertNil(PhotoKeySession.nearest([1, 0] as [Float], among: [], distance: PhotoKeySession.cosineDistance))
    }

    /// The log holds numbers and labels only: no image, no feature vector, no free text.
    func testARecordHoldsScoresOnly() throws {
        let frame = PhotoKeySessionFrame(vision: ["day": 0.3, "sweep3": 0.25], dino: ["day": 0.2, "sweep3": 0.08], depth: .solid, offSurface: 0.31)
        let record = PhotoKeySessionRecord(at: Date(timeIntervalSince1970: 0), case: .realDay, attempt: 2,
                                           frames: Array(repeating: frame, count: 5), thresholds: .standard)
        XCTAssertEqual(record.wouldMatch["vision day"], true)
        XCTAssertEqual(record.wouldMatch["dino sweep3, frame policy"], true)
        let line = try PhotoKeySession.line(record)
        XCTAssertTrue(line.hasSuffix("\n"))
        let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        XCTAssertEqual(Set(object?.keys.map { $0 } ?? []), ["at", "case", "attempt", "frames", "wouldMatch"])
        let frames = object?["frames"] as? [[String: Any]]
        XCTAssertEqual(Set(frames?.first?.keys.map { $0 } ?? []), ["vision", "dino", "depth", "offSurface"])
        XCTAssertEqual(try JSONDecoder.session.decode(PhotoKeySessionRecord.self, from: Data(line.utf8)), record)
    }

    func testCasesAndPairingSets() {
        XCTAssertEqual(PhotoKeySessionCase.allCases.filter(\.isGenuine), [.realDay, .realNight, .person, .personLamp, .personOtherClothes])
        // The report script reads genuine cases by prefix (D3, P1); the raw values must keep to it.
        XCTAssertTrue(PhotoKeySessionCase.allCases.allSatisfy { $0.isGenuine == ($0.rawValue.hasPrefix("D3 ") || $0.rawValue.hasPrefix("P1 ")) })
        XCTAssertEqual(Set(PhotoKeySessionCase.allCases.map(\.short)).count, PhotoKeySessionCase.allCases.count)
        XCTAssertFalse(PhotoKeySessionCase.moved.isImpostor)
        XCTAssertTrue(PhotoKeySessionCase.someoneElse.isImpostor && PhotoKeySessionCase.personScreen.isImpostor)
        XCTAssertEqual(PhotoKeySessionCase.allCases.filter { !$0.isGenuine && !$0.isImpostor }, [.moved])
        XCTAssertEqual(Set(PhotoKeySessionCase.allCases.map(\.rawValue)).count, PhotoKeySessionCase.allCases.count)
        XCTAssertEqual(PhotoKeySessionPairing.day.sets, [.day])
        XCTAssertEqual(PhotoKeySessionPairing.sweep3.sets.map(\.views).reduce(0, +), 19)
        XCTAssertEqual(PhotoKeySessionThresholds.standard.vision, PhotoKeyPolicy.standard.threshold)
    }
}

extension JSONDecoder {
    static let session: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
