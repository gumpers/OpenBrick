#if canImport(Vision) && canImport(CoreGraphics)
import XCTest
import CoreGraphics
import Vision
@testable import StillCore

// The Vision side of the photo key, on the Mac (Vision is the same framework on iOS). Checks that
// PhotoKeyFeature's distance is Vision's own, so the harness and the app agree.
final class PhotoKeyVisionTests: XCTestCase {
    /// A drawn picture: a background, a disc and a bar, so two pictures can differ in a known way.
    static func picture(background: CGColor, disc: CGColor, discAt x: CGFloat) -> CGImage {
        let context = CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(background)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        context.setFillColor(disc)
        context.fillEllipse(in: CGRect(x: x, y: 60, width: 120, height: 120))
        context.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 20, y: 20, width: 280, height: 16))
        return context.makeImage()!
    }

    func testFeaturePrintIsUnitLengthAndItsDistanceIsVisions() throws {
        let extractor = VisionPhotoKeyFeatures(preparation: PhotoKeyPreparation(framing: .whole, evenLight: false))
        let a = Self.picture(background: CGColor(red: 0.9, green: 0.85, blue: 0.8, alpha: 1), disc: CGColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1), discAt: 40)
        let b = Self.picture(background: CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1), disc: CGColor(red: 0.95, green: 0.9, blue: 0.2, alpha: 1), discAt: 160)
        let fa = try extractor.feature(for: a), fb = try extractor.feature(for: b)
        // Pinned, so a new SDK's default can't silently strand every paired key.
        XCTAssertEqual(fa.revision, VNGenerateImageFeaturePrintRequestRevision2)
        XCTAssertEqual(VisionPhotoKeyFeatures.revision, VNGenerateImageFeaturePrintRequestRevision2)
        XCTAssertEqual(fa.values.count, 768)
        let length = fa.values.reduce(0) { $0 + $1 * $1 }.squareRoot()
        XCTAssertEqual(length, 1, accuracy: 0.01)
        XCTAssertEqual(fa.distance(to: try extractor.feature(for: a)) ?? -1, 0, accuracy: 0.0001)

        // Vision's own distance between the same two prints.
        func observation(_ image: CGImage) throws -> VNFeaturePrintObservation {
            let request = VNGenerateImageFeaturePrintRequest()
            request.revision = VisionPhotoKeyFeatures.revision
            request.imageCropAndScaleOption = .scaleFill
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return try XCTUnwrap(request.results?.first)
        }
        var vision: Float = 0
        try observation(a).computeDistance(&vision, to: try observation(b))
        let ours = try XCTUnwrap(fa.distance(to: fb))
        XCTAssertTrue(ours > 0.05, "two different pictures should be apart: \(ours)")
        XCTAssertEqual(ours, vision, accuracy: 0.001)
    }

    func testEveryPreparationGivesAComparablePrintOnlyWithItself() throws {
        let image = Self.picture(background: CGColor(red: 0.9, green: 0.85, blue: 0.8, alpha: 1), disc: CGColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1), discAt: 100)
        var prints: [PhotoKeyFeature] = []
        for preparation in PhotoKeyPreparation.all {
            let print = try VisionPhotoKeyFeatures(preparation: preparation).feature(for: image)
            XCTAssertEqual(print.preparation, preparation)
            XCTAssertEqual(print.values.count, 768)
            XCTAssertEqual(print.distance(to: try VisionPhotoKeyFeatures(preparation: preparation).feature(for: image)) ?? -1, 0, accuracy: 0.001)
            prints.append(print)
        }
        XCTAssertNil(prints[0].distance(to: prints[1]))
        // Evening out the light makes a warm cast and a neutral picture closer than they were.
        let warm = Self.picture(background: CGColor(red: 1, green: 0.75, blue: 0.45, alpha: 1), disc: CGColor(red: 0.9, green: 0.3, blue: 0.05, alpha: 1), discAt: 100)
        let plain = VisionPhotoKeyFeatures(preparation: PhotoKeyPreparation(framing: .whole, evenLight: false))
        let even = VisionPhotoKeyFeatures(preparation: PhotoKeyPreparation(framing: .whole, evenLight: true))
        let before = try XCTUnwrap(try plain.feature(for: image).distance(to: try plain.feature(for: warm)))
        let after = try XCTUnwrap(try even.feature(for: image).distance(to: try even.feature(for: warm)))
        XCTAssertTrue(after < before, "even light \(after) should be under \(before)")
    }
}
#endif

#if canImport(Vision) && canImport(CoreML) && canImport(CoreGraphics)
import ImageIO

/// The session log's DINOv2-S path in Swift (subject box, crop, resize, Core ML) against PyTorch on
/// the same synthetic frames (Tools/PhotoKeyMatcherEval/dinov2_coreml.py writes the reference).
/// Needs the side-loaded model, so it's skipped unless PHOTO_KEY_DINO_DIR, or .build/dinov2, holds
/// DINOv2S.mlmodelc and reference.json.
final class PhotoKeyDINOParityTests: XCTestCase {
    func testSwiftCropAndModelMatchTheEvaluation() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dir = ProcessInfo.processInfo.environment["PHOTO_KEY_DINO_DIR"].map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent(".build/dinov2")
        let modelURL = dir.appendingPathComponent("DINOv2S.mlmodelc"), referenceURL = dir.appendingPathComponent("reference.json")
        guard FileManager.default.fileExists(atPath: modelURL.path), let data = try? Data(contentsOf: referenceURL),
              let reference = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let export = reference["export"] as? String, let frames = reference["frames"] as? [[String: Any]] else {
            throw XCTSkip("no side-loaded DINOv2-S model and reference here")
        }
        let embedder = try PhotoKeyDINOEmbedder(compiledModel: modelURL)
        var cosines: [Float] = [], found: [Float] = []
        for frame in frames {
            guard let id = frame["id"] as? String, let want = (frame["cls"] as? [Double])?.map(Float.init),
                  let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: export).appendingPathComponent("frames/\(id).jpg") as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            // The crop, resize and model, with the evaluation's own subject boxes.
            let boxes = (foreground: frame["fgBox"] as? [Double], saliency: frame["salBox"] as? [Double])
            cosines.append(1 - (PhotoKeySession.cosineDistance(want, try embedder.embed(image, boxes: boxes)) ?? 2))
            // The whole path, Vision finding the subject again on the saved frame.
            found.append(1 - (PhotoKeySession.cosineDistance(want, try embedder.embed(image)) ?? 2))
        }
        guard cosines.count >= 20 else { return XCTFail("only \(cosines.count) frames found under \(export)") }
        let sorted = cosines.sorted(), refound = found.sorted()
        print("DINOv2-S Swift vs PyTorch, \(sorted.count) frames: same boxes cosine min \(sorted.first ?? 0), median \(sorted[sorted.count / 2]); "
              + "boxes found again min \(refound.first ?? 0), median \(refound[refound.count / 2])")
        XCTAssertTrue((sorted.first ?? 0) > 0.99, "Swift crop, resize or model differ from the evaluation: min cosine \(sorted.first ?? 0)")
        XCTAssertTrue(refound[refound.count / 2] > 0.99, "Vision finds the subject differently: median cosine \(refound[refound.count / 2])")
    }
}
#endif
