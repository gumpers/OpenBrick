#if canImport(Vision) && canImport(CoreGraphics) && canImport(CoreImage)
import Foundation
import CoreGraphics
import CoreImage
import Vision
#if canImport(CoreVideo)
import CoreVideo
#endif

/// Vision's image feature print (VNGenerateImageFeaturePrintRequest), as a PhotoKeyFeature, after
/// the frame is prepared as `preparation` says. The image is used for this call only; nothing is
/// kept but the floats.
public struct VisionPhotoKeyFeatures: PhotoKeyFeatureExtracting {
    public typealias Frame = CGImage
    public enum Failure: Error, Equatable { case noResult, unexpectedElementType, unrenderable }

    public var preparation: PhotoKeyPreparation
    /// The feature print revision, pinned so a later SDK's default can't silently make every paired
    /// photo key incomparable. Moving to a new revision means pairing again (PhotoKeyMiss.incomparable).
    public static let revision = VNGenerateImageFeaturePrintRequestRevision2
    private let context = CIContext(options: [.cacheIntermediates: false])

    public init(preparation: PhotoKeyPreparation = .standard) {
        self.preparation = preparation
    }

    public func feature(for frame: CGImage) throws -> PhotoKeyFeature {
        try feature(for: CIImage(cgImage: frame))
    }

    #if canImport(CoreVideo)
    /// A camera frame, turned upright by `orientation`.
    public func feature(for buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) throws -> PhotoKeyFeature {
        try feature(for: CIImage(cvPixelBuffer: buffer).oriented(orientation))
    }
    #endif

    public func feature(for image: CIImage) throws -> PhotoKeyFeature {
        var image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        if preparation.evenLight { image = Self.evenLight(image, context: context) }
        guard let picture = context.createCGImage(image, from: image.extent) else { throw Failure.unrenderable }
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = Self.revision
        request.imageCropAndScaleOption = .scaleFill
        switch preparation.framing {
        case .whole: break
        case .centre: request.regionOfInterest = Self.centre
        case .subject: request.regionOfInterest = try Self.subject(in: picture) ?? Self.centre
        }
        try VNImageRequestHandler(cgImage: picture, options: [:]).perform([request])
        guard let observation = request.results?.first else { throw Failure.noResult }
        return try Self.feature(from: observation, revision: request.revision, preparation: preparation)
    }

    /// The middle 60% each way, in Vision's normalised coordinates.
    static let centre = CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)

    /// The most salient object's box, with a 25% margin, clamped to the frame. nil when Vision sees none.
    static func subject(in picture: CGImage) throws -> CGRect? {
        let request = VNGenerateObjectnessBasedSaliencyImageRequest()
        try VNImageRequestHandler(cgImage: picture, options: [:]).perform([request])
        guard let box = request.results?.first?.salientObjects?.max(by: { $0.confidence < $1.confidence })?.boundingBox,
              box.width > 0.02, box.height > 0.02 else { return nil }
        let padded = box.insetBy(dx: -box.width * 0.25, dy: -box.height * 0.25).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return padded.isNull || padded.width < 0.05 || padded.height < 0.05 ? nil : padded
    }

    /// Grey world: scale each channel so the frame's average is grey. The average is taken on the
    /// CPU from a small copy of the frame, so a failed GPU render can't stop it. Both the average and
    /// the gains are in linear light, Core Image's working space.
    static func evenLight(_ image: CIImage, context: CIContext) -> CIImage {
        guard let linear = CGColorSpace(name: CGColorSpace.linearSRGB),
              let small = context.createCGImage(image.transformed(by: CGAffineTransform(scaleX: 32 / max(image.extent.width, 1), y: 24 / max(image.extent.height, 1))),
                                                from: CGRect(x: 0, y: 0, width: 32, height: 24), format: .RGBA8, colorSpace: linear),
              let average = averageColour(small) else { return image }
        let grey = (average[0] + average[1] + average[2]) / 3
        guard grey > 0.001, average.allSatisfy({ $0 > 0.001 }) else { return image }
        func gain(_ channel: Double) -> CGFloat { CGFloat(min(4, grey / channel)) }
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: gain(average[0]), y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: gain(average[1]), z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: gain(average[2]), w: 0)])
    }

    /// The mean red, green and blue (0 to 1, linear light) of a small image, drawn into an RGBA buffer.
    static func averageColour(_ image: CGImage) -> [Double]? {
        let width = image.width, height = image.height
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.linearSRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var sums = [0.0, 0.0, 0.0]
        for index in 0..<(width * height) { for channel in 0..<3 { sums[channel] += Double(bytes[index * 4 + channel]) } }
        return sums.map { $0 / Double(width * height) / 255 }
    }

    static func feature(from observation: VNFeaturePrintObservation, revision: Int, preparation: PhotoKeyPreparation) throws -> PhotoKeyFeature {
        guard observation.elementType == .float else { throw Failure.unexpectedElementType }
        let values = observation.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(observation.elementCount)) }
        return PhotoKeyFeature(revision: revision, preparation: preparation, values: values)
    }
}
#endif
