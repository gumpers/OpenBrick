import Foundation
import StillMedia
#if canImport(CoreML)
import CoreML

public enum StudentModelError: Error, Equatable {
    /// The model has no valid `still.calibration` table. It must not filter.
    case uncalibrated(ScoreCalibration.Invalid)
    case noImageInput
    case noScoreOutput
}

/// The on-device student as the tunnel will use it for filtering: the Core ML model plus its
/// calibration. Loading fails for any model without a valid calibration table, so an
/// uncalibrated student can never sit behind the user's threshold (approved 17 November 2026).
/// Spike S4 measures raw speed and memory with `ModelProbe` and doesn't need this.
public struct StudentModel: @unchecked Sendable {
    public let model: MLModel
    public let calibration: ScoreCalibration
    public let inputName: String

    public init(contentsOf url: URL, configuration: MLModelConfiguration = MLModelConfiguration()) throws {
        let model = try MLModel(contentsOf: url, configuration: configuration)
        try self.init(model: model)
    }

    public init(model: MLModel) throws {
        let metadata = model.modelDescription.metadata[.creatorDefinedKey] as? [String: String]
        do {
            calibration = try ScoreCalibration(metadataJSON: metadata?[ScoreCalibration.metadataKey])
        } catch let invalid as ScoreCalibration.Invalid {
            throw StudentModelError.uncalibrated(invalid)
        }
        guard let input = model.modelDescription.inputDescriptionsByName.first(where: { $0.value.type == .image })?.key
        else { throw StudentModelError.noImageInput }
        guard model.modelDescription.outputDescriptionsByName["score"] != nil else { throw StudentModelError.noScoreOutput }
        self.model = model
        self.inputName = input
    }

    /// The calibrated score for one image, on the checkpoint's scale.
    public func score(_ pixelBuffer: CVPixelBuffer) throws -> Double {
        let output = try model.prediction(from: MLDictionaryFeatureProvider(
            dictionary: [inputName: MLFeatureValue(pixelBuffer: pixelBuffer)]))
        guard let raw = output.featureValue(for: "score")?.multiArrayValue, raw.count > 0 else {
            throw StudentModelError.noScoreOutput
        }
        return calibration.apply(raw[0].doubleValue)
    }
}
#endif
