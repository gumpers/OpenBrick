#if canImport(Vision) && canImport(CoreML) && canImport(CoreImage)
import Foundation
import CoreGraphics
import CoreImage
import CoreML
import Vision
#if canImport(CoreVideo)
import CoreVideo
#endif

// The second matcher in the photo key's session log: DINOv2-S's class
// token on the subject's crop, as the matcher evaluation measured it. Debug builds only use it, with
// a model side-loaded onto a test phone (scripts/photo-key-session-model.sh); nothing ships.

/// Where the subject is in a frame: Vision's foreground instance (the one under, or nearest, the
/// middle) and its objectness saliency. The measurement harness and the session log share this, so
/// the phone finds the subject as the evaluation did.
public enum PhotoKeySubject {
    /// Normalised boxes, origin top left: x, y, width, height. nil when Vision finds none.
    public static func boxes(_ handler: VNImageRequestHandler) -> (foreground: [Double]?, saliency: [Double]?) {
        let mask = VNGenerateForegroundInstanceMaskRequest(), saliency = VNGenerateObjectnessBasedSaliencyImageRequest()
        try? handler.perform([mask, saliency])
        var foreground: [Double]?
        if let observation = mask.results?.first {
            var best: (score: Double, box: [Double])?
            for instance in observation.allInstances {
                guard let buffer = try? observation.generateScaledMaskForImage(forInstances: [instance], from: handler) else { continue }
                CVPixelBufferLockBaseAddress(buffer, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
                let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), stride = CVPixelBufferGetBytesPerRow(buffer)
                guard let base = CVPixelBufferGetBaseAddress(buffer) else { continue }
                var x0 = w, y0 = h, x1 = -1, y1 = -1
                for y in Swift.stride(from: 0, to: h, by: 2) {
                    let row = (base + y * stride).assumingMemoryBound(to: Float32.self)
                    for x in Swift.stride(from: 0, to: w, by: 2) where row[x] > 0.5 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) }
                }
                guard x1 >= 0 else { continue }
                let box = [Double(x0) / Double(w), Double(y0) / Double(h), Double(x1 - x0 + 2) / Double(w), Double(y1 - y0 + 2) / Double(h)]
                let cx = box[0] + box[2] / 2, cy = box[1] + box[3] / 2
                let score = (cx - 0.5) * (cx - 0.5) + (cy - 0.5) * (cy - 0.5)
                if best == nil || score < best!.score { best = (score, box) }
            }
            foreground = best?.box
        }
        var salient: [Double]?
        if let object = saliency.results?.first?.salientObjects?.max(by: { $0.confidence < $1.confidence }) {
            let b = object.boundingBox  // Vision: origin bottom left
            salient = [Double(b.minX), Double(1 - b.maxY), Double(b.width), Double(b.height)]
        }
        return (foreground, salient)
    }
}

/// DINOv2-S on the subject's crop: the unit-length class token, 384 floats. The model is the one
/// Tools/PhotoKeyMatcherEval/dinov2_coreml.py makes (input `image`, 224 x 224 RGB; output `cls`).
public final class PhotoKeyDINOEmbedder: @unchecked Sendable {
    public enum Failure: Error, Equatable { case noImageInput, unrenderable, noOutput }

    public let modelName: String
    private let model: MLModel
    private let input: String
    private let constraint: MLImageConstraint
    private let context = CIContext(options: [.cacheIntermediates: false])

    /// `url` is a compiled model (`.mlmodelc`).
    public init(compiledModel url: URL) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        model = try MLModel(contentsOf: url, configuration: configuration)
        guard let (name, description) = model.modelDescription.inputDescriptionsByName.first(where: { $0.value.imageConstraint != nil }),
              let constraint = description.imageConstraint else { throw Failure.noImageInput }
        input = name
        self.constraint = constraint
        modelName = url.deletingPathExtension().lastPathComponent
    }

    public func embed(_ image: CGImage) throws -> [Float] {
        try embed(CIImage(cgImage: image))
    }

    #if canImport(CoreVideo)
    /// A camera frame, turned upright by `orientation`.
    public func embed(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) throws -> [Float] {
        try embed(CIImage(cvPixelBuffer: buffer).oriented(orientation))
    }
    #endif

    /// Finds the subject, crops as the evaluation did (PhotoKeySubjectCrop), resizes to 224 x 224
    /// and runs the model.
    public func embed(_ image: CIImage) throws -> [Float] {
        let upright = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        guard let picture = context.createCGImage(upright, from: upright.extent) else { throw Failure.unrenderable }
        return try embed(picture, boxes: PhotoKeySubject.boxes(VNImageRequestHandler(cgImage: picture, options: [:])))
    }

    /// With the subject's boxes already found (the parity test passes the evaluation's own).
    func embed(_ picture: CGImage, boxes: (foreground: [Double]?, saliency: [Double]?)) throws -> [Float] {
        let r = PhotoKeySubjectCrop.rect(foreground: boxes.foreground, saliency: boxes.saliency, width: picture.width, height: picture.height)
        let w = Double(picture.width), h = Double(picture.height)
        // Pixel edges as Python's int() truncation takes them, with at least 8 pixels each way.
        let x0 = Int(w * r.x0), y0 = Int(h * r.y0)
        let x1 = max(Int(w * r.x1), x0 + 8), y1 = max(Int(h * r.y1), y0 + 8)
        guard let cropped = picture.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)) else { throw Failure.unrenderable }
        let side = 224
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure.unrenderable }
        canvas.interpolationQuality = .high
        canvas.draw(cropped, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let resized = canvas.makeImage() else { throw Failure.unrenderable }
        let value = try MLFeatureValue(cgImage: resized, constraint: constraint, options: nil)
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [input: value]))
        guard let array = output.featureValue(for: "cls")?.multiArrayValue else { throw Failure.noOutput }
        var vector = (0..<array.count).map { Float(truncating: array[$0]) }
        let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard length > 0, length.isFinite else { throw Failure.noOutput }
        for i in vector.indices { vector[i] /= length }
        return vector
    }
}
#endif
