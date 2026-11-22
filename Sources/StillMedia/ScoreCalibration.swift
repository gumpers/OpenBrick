import Foundation

/// The student's score calibration (`Server/MediaCheckpoint/tests/eval/student/calibration.py`):
/// a monotone piecewise-linear map from the on-device model's raw score to the checkpoint's
/// `vit` scale, so one user-facing threshold means the same on both backends.
///
/// A model is used for filtering only with a table that passes every rule here. A missing or
/// broken table is an error, never "use the raw score": the raw score sits on a different
/// scale, and at the device threshold of 0.6 it would miss about 6 points more recall
/// than the threshold promises (v1, `docs/ON-DEVICE-MODEL.md` section 8).
public struct ScoreCalibration: Equatable, Sendable {
    public static let format = "still.calibration.v1"
    public static let metadataKey = "still.calibration"
    public static let maxKnots = 32

    public enum Invalid: Error, Equatable {
        case missing
        case malformed
        case wrongFormat(String)
        case knotCount(Int)
        case notAnchored
        case xNotIncreasing
        case yDecreasing
        case outOfRange
    }

    public let xs: [Double]
    public let ys: [Double]

    public init(knots: [[Double]]) throws {
        guard (2...Self.maxKnots).contains(knots.count) else { throw Invalid.knotCount(knots.count) }
        guard knots.allSatisfy({ $0.count == 2 && $0[0].isFinite && $0[1].isFinite }) else { throw Invalid.malformed }
        guard knots.first! == [0, 0], knots.last! == [1, 1] else { throw Invalid.notAnchored }
        for (a, b) in zip(knots, knots.dropFirst()) {
            guard b[0] > a[0] else { throw Invalid.xNotIncreasing }
            guard b[1] >= a[1] else { throw Invalid.yDecreasing }
            guard (0...1).contains(b[1]) else { throw Invalid.outOfRange }
        }
        xs = knots.map { $0[0] }
        ys = knots.map { $0[1] }
    }

    /// Parses the JSON stored under `still.calibration` in the model's metadata.
    public init(metadataJSON: String?) throws {
        guard let text = metadataJSON, let data = text.data(using: .utf8) else { throw Invalid.missing }
        struct Table: Decodable { var format: String; var knots: [[Double]] }
        guard let table = try? JSONDecoder().decode(Table.self, from: data) else { throw Invalid.malformed }
        guard table.format == Self.format else { throw Invalid.wrongFormat(table.format) }
        try self.init(knots: table.knots)
    }

    /// The calibrated score, in [0, 1]. Non-finite input fails closed to 1.
    public func apply(_ raw: Double) -> Double {
        guard raw.isFinite else { return 1 }
        let x = min(1, max(0, raw))
        var hi = 1
        while hi < xs.count - 1 && xs[hi] < x { hi += 1 }
        let lo = hi - 1
        let span = xs[hi] - xs[lo]
        return span == 0 ? ys[lo] : ys[lo] + (ys[hi] - ys[lo]) * (x - xs[lo]) / span
    }
}
