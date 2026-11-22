import Foundation
#if canImport(CoreML) && canImport(CoreVideo)
import CoreML
import CoreVideo

/// Spike S4 (`docs/ON-DEVICE-MODEL.md` section 6): load the student inside
/// the extension and measure latency and memory. Numbers only; inputs are
/// synthetic, so no photo is shipped or read.
public struct ModelProbeReport: Codable, Equatable, Sendable {
    public struct ComputeRun: Codable, Equatable, Sendable {
        public var computeUnits: String
        public var loadSeconds: Double
        /// `phys_footprint` before the load, after it, and the peak while predicting.
        public var footprintBefore: Int?
        public var footprintAfterLoad: Int?
        public var footprintPeak: Int?
        public var availableAtEnd: Int?
        public var coldMilliseconds: Double
        public var warm: LatencySummary?
        /// `peak - before`: gate D2 (≤ 10 MiB).
        public var residentDelta: Int? {
            guard let footprintBefore, let footprintPeak else { return nil }
            return footprintPeak - footprintBefore
        }
        public var scoreRange: [Double]
    }

    public var modelName: String
    public var modelBytes: Int?
    public var startedAt: Date
    public var finishedAt: Date?
    public var systemVersion: String
    public var deviceModel: String
    public var thermalStateStart: String
    public var thermalStateEnd: String?
    public var memoryAtStart: ProcessMemory.Reading
    public var runs: [ComputeRun]
    public var error: String?
}

public enum ModelProbe {
    public static let syntheticInputs = 20
    public static let warmUp = 50
    public static let timed = 1_000
    public static let sampleEvery = 50

    /// Runs `.cpuAndNeuralEngine` and then `.cpuOnly`, as S4 asks. Blocking:
    /// call it off the provider's main queue.
    public static func run(modelURL: URL, timed: Int = timed, warmUp: Int = warmUp,
                           deviceModel: String, systemVersion: String) -> ModelProbeReport {
        var report = ModelProbeReport(
            modelName: modelURL.lastPathComponent, modelBytes: directorySize(modelURL), startedAt: Date(),
            finishedAt: nil, systemVersion: systemVersion, deviceModel: deviceModel,
            thermalStateStart: thermal(), thermalStateEnd: nil, memoryAtStart: ProcessMemory.read(), runs: [], error: nil)
        let inputs = (0..<syntheticInputs).compactMap { makeInput(seed: $0) }
        guard inputs.count == syntheticInputs else {
            report.error = "could not create synthetic pixel buffers"
            return report
        }
        for (name, units) in [("cpuAndNeuralEngine", MLComputeUnits.cpuAndNeuralEngine), ("cpuOnly", .cpuOnly)] {
            do {
                report.runs.append(try measure(modelURL: modelURL, units: units, name: name, inputs: inputs,
                                               timed: timed, warmUp: warmUp))
            } catch {
                report.error = "\(name): \(error)"
                break
            }
        }
        report.thermalStateEnd = thermal()
        report.finishedAt = Date()
        return report
    }

    private static func measure(modelURL: URL, units: MLComputeUnits, name: String, inputs: [CVPixelBuffer],
                                timed: Int, warmUp: Int) throws -> ModelProbeReport.ComputeRun {
        let before = ProcessMemory.physicalFootprint()
        let configuration = MLModelConfiguration()
        configuration.computeUnits = units
        let clock = ContinuousClock()
        var model: MLModel?
        let load = try clock.measure { model = try MLModel(contentsOf: modelURL, configuration: configuration) }
        guard let model else { throw ModelProbeError.loadFailed }
        let afterLoad = ProcessMemory.physicalFootprint()
        guard let inputName = model.modelDescription.inputDescriptionsByName.first(where: { $0.value.type == .image })?.key else {
            throw ModelProbeError.noImageInput
        }
        func provider(_ i: Int) throws -> MLFeatureProvider {
            try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(pixelBuffer: inputs[i % inputs.count])])
        }
        var peak = afterLoad ?? 0
        var low = Double.infinity, high = -Double.infinity
        func note(_ output: MLFeatureProvider) {
            if let score = output.featureValue(for: "score")?.multiArrayValue, score.count > 0 {
                let v = score[0].doubleValue
                low = min(low, v); high = max(high, v)
            }
        }
        let firstInput = try provider(0)
        var firstOutput: MLFeatureProvider?
        let cold = try clock.measure { firstOutput = try model.prediction(from: firstInput) }
        if let firstOutput { note(firstOutput) }
        for i in 0..<warmUp { _ = try model.prediction(from: provider(i)) }
        var samples: [Double] = []
        samples.reserveCapacity(timed)
        for i in 0..<timed {
            let input = try provider(i)
            var output: MLFeatureProvider?
            let elapsed = try clock.measure { output = try model.prediction(from: input) }
            samples.append(milliseconds(elapsed))
            if let output { note(output) }
            if i % sampleEvery == 0, let now = ProcessMemory.physicalFootprint() { peak = max(peak, now) }
        }
        if let now = ProcessMemory.physicalFootprint() { peak = max(peak, now) }
        return ModelProbeReport.ComputeRun(
            computeUnits: name, loadSeconds: milliseconds(load) / 1000, footprintBefore: before,
            footprintAfterLoad: afterLoad, footprintPeak: peak == 0 ? nil : peak, availableAtEnd: ProcessMemory.available(),
            coldMilliseconds: milliseconds(cold), warm: LatencySummary(milliseconds: samples),
            scoreRange: low.isFinite ? [low, high] : [])
    }

    static func milliseconds(_ d: Duration) -> Double {
        let c = d.components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }

    /// 224 × 224 BGRA gradients and noise, generated in code (S4 step 3).
    public static func makeInput(seed: Int, size: Int = 224) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]] as CFDictionary
        guard CVPixelBufferCreate(nil, size, size, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        var state = UInt32(truncatingIfNeeded: 2_654_435_761 &* (seed + 1))
        for y in 0..<size {
            let line = base.advanced(by: y * row).assumingMemoryBound(to: UInt8.self)
            for x in 0..<size {
                state = state &* 1_664_525 &+ 1_013_904_223
                let noise = UInt8(truncatingIfNeeded: state >> 24)
                let p = line.advanced(by: x * 4)
                p[0] = seed % 2 == 0 ? UInt8(x * 255 / size) : noise
                p[1] = UInt8(y * 255 / size)
                p[2] = seed % 3 == 0 ? noise : UInt8((x + y) * 255 / (2 * size))
                p[3] = 255
            }
        }
        return buffer
    }

    static func thermal() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    static func directorySize(_ url: URL) -> Int? {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return nil }
        var total = 0
        for case let file as URL in e { total += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return total
    }
}

public enum ModelProbeError: Error, Equatable {
    case noImageInput
    case loadFailed
}
#endif
