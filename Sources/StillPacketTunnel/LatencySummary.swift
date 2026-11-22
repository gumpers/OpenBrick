import Foundation

/// Percentiles of a set of durations, by the nearest-rank method, so every
/// reported value is one that was actually measured.
public struct LatencySummary: Codable, Equatable, Sendable {
    public var count: Int
    public var p50: Double
    public var p95: Double
    public var p99: Double
    public var max: Double
    public var mean: Double

    /// Nil for an empty sample. Values are in milliseconds.
    public init?(milliseconds samples: [Double]) {
        let sorted = samples.filter { $0.isFinite }.sorted()
        guard !sorted.isEmpty else { return nil }
        func rank(_ p: Double) -> Double {
            let index = Int((p * Double(sorted.count)).rounded(.up)) - 1
            return sorted[Swift.max(0, Swift.min(sorted.count - 1, index))]
        }
        count = sorted.count
        p50 = rank(0.50)
        p95 = rank(0.95)
        p99 = rank(0.99)
        max = sorted[sorted.count - 1]
        mean = sorted.reduce(0, +) / Double(sorted.count)
    }
}
