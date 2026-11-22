import Foundation

// The photo key (docs/PHOTO-KEY.md): a thing in the home, photographed with the live camera at
// pairing and again to unlock. A match only releases a random key token kept in the Keychain into
// the same gate the NFC tag and the QR use (PhysicalUnlockGate), so the spare-key and delayed
// recovery rules (KeyCustody.swift) apply unchanged.
//
// Everything here is Foundation-only and pure, so it runs on Linux (scripts/test-portable-core.sh).
// Vision lives behind `PhotoKeyFeatureExtracting` (PhotoKeyVision.swift), and the camera and depth
// sensors in the app. Nothing here keeps a photo: only derived numbers.

// MARK: - Features

/// One image's feature print: what Vision's `VNGenerateImageFeaturePrintRequest` returns, as plain
/// floats. Revision 2 (iOS 17 and later) is 768 floats of unit length, and Vision's own distance
/// is the Euclidean distance between them (checked in PhotoKeyVisionTests).
public struct PhotoKeyFeature: Codable, Equatable, Sendable {
    /// Vision's request revision. Prints from different revisions can't be compared.
    public var revision: Int
    /// How the frame was prepared before Vision saw it. Prints prepared differently can't be compared.
    public var preparation: PhotoKeyPreparation
    public var values: [Float]

    public init(revision: Int, preparation: PhotoKeyPreparation = .standard, values: [Float]) {
        self.revision = revision
        self.preparation = preparation
        self.values = values
    }

    /// Euclidean distance, or nil when the two can't be compared (another revision, preparation or
    /// length, or a value that isn't finite). nil never counts as a match.
    public func distance(to other: PhotoKeyFeature) -> Float? {
        guard revision == other.revision, preparation == other.preparation, values.count == other.values.count, !values.isEmpty else { return nil }
        var sum: Float = 0
        for index in values.indices {
            let difference = values[index] - other.values[index]
            sum += difference * difference
        }
        let result = sum.squareRoot()
        return result.isFinite ? result : nil
    }
}

/// What part of the frame Vision looks at, and whether the light is evened out first. The harness
/// compares these (scripts/photo-key-measure.sh); `standard` is the one the app uses.
public struct PhotoKeyPreparation: Codable, Hashable, Sendable {
    public enum Framing: String, Codable, CaseIterable, Sendable {
        /// The whole frame.
        case whole
        /// The middle of the frame, where the person aims.
        case centre
        /// The most eye-catching thing in the frame, with a margin (Vision's objectness saliency),
        /// or the middle when Vision finds nothing.
        case subject
    }
    public var framing: Framing
    /// Scale each colour channel so the frame averages grey, which takes out most of a lamp's colour.
    public var evenLight: Bool

    public init(framing: Framing, evenLight: Bool) {
        self.framing = framing
        self.evenLight = evenLight
    }

    public static let standard = PhotoKeyPreparation(framing: .centre, evenLight: true)
    public static let all: [PhotoKeyPreparation] = Framing.allCases.flatMap { framing in [false, true].map { PhotoKeyPreparation(framing: framing, evenLight: $0) } }
    public var name: String { framing.rawValue + (evenLight ? " + even light" : "") }
}

/// Turns a camera frame into a feature print. The app and the measurement harness use Vision
/// (VisionPhotoKeyFeatures); tests use a fake.
public protocol PhotoKeyFeatureExtracting {
    associatedtype Frame
    func feature(for frame: Frame) throws -> PhotoKeyFeature
}

// MARK: - Depth

/// A depth map from the camera's depth sensor (LiDAR, or the rear dual camera's disparity),
/// downsampled to a small grid. Values are distances in metres along the camera's axis. A value
/// that isn't finite or isn't above zero is a hole.
///
/// Each cell must be one real reading: the nearest reading, or the median of the readings in the
/// cell, and a hole when the cell straddles a depth step. Never an average: averaging a screen's
/// edge with the room behind it makes a depth that's on neither, and that reads as relief.
public struct PhotoKeyDepthMap: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var depths: [Float]

    public init(width: Int, height: Int, depths: [Float]) {
        self.width = width
        self.height = height
        self.depths = depths
    }

    /// A sensor's full-size depth map brought down to `width` by `height` the way the check needs:
    /// each cell is the median of the readable readings in it (a real reading, not an average), or a
    /// hole when fewer than half are readable or when fewer than 90% of its readable readings lie
    /// within the larger of `stepMetres` and `stepRelative` of the median. Requiring 90% within that
    /// band tolerates occasional sensor outliers and gentle slopes, while dropping both sharp steps
    /// and smoothed edge ramps where readings drift across a cell. `reading(x, y)` gives the
    /// sensor's depth in metres at a pixel. The source must be at least 3 times the grid each way
    /// (144 x 108 for 48 x 36); smaller sources, and out-of-range sizes or settings, give all holes.
    public static func downsampled(fromWidth sourceWidth: Int, height sourceHeight: Int, to width: Int = 48, by height: Int = 36,
                                   stepMetres: Float = 0.025, stepRelative: Float = 0.06,
                                   reading: (Int, Int) -> Float) -> PhotoKeyDepthMap {
        // At least 3 x 3 sensor pixels per cell: with fewer, one line of a smoothed edge ramp can fill
        // a cell with a depth on neither side and read as relief (review of #134 at 96 x 72).
        guard width > 0, height > 0, width <= 1024, height <= 1024, sourceWidth >= 3 * width, sourceHeight >= 3 * height,
              sourceWidth <= 16384, sourceHeight <= 16384,
              stepMetres.isFinite, stepMetres > 0, stepMetres < 0.5, stepRelative.isFinite, stepRelative > 0, stepRelative < 0.5 else {
            let count = (1...1024).contains(width) && (1...1024).contains(height) ? width * height : 0
            return PhotoKeyDepthMap(width: width, height: height, depths: [Float](repeating: .nan, count: count))
        }
        var depths = [Float](repeating: .nan, count: width * height)
        var cell: [Float] = []
        for row in 0..<height {
            for column in 0..<width {
                cell.removeAll(keepingCapacity: true)
                var total = 0
                for y in (row * sourceHeight / height)..<((row + 1) * sourceHeight / height) {
                    for x in (column * sourceWidth / width)..<((column + 1) * sourceWidth / width) {
                        total += 1
                        let depth = reading(x, y)
                        if depth.isFinite, depth > 0 { cell.append(depth) }
                    }
                }
                guard total > 0, cell.count * 2 >= total else { continue }
                cell.sort()
                let median = cell[(cell.count - 1) / 2]
                let limit = max(stepMetres, stepRelative * median)
                let close = cell.filter { abs($0 - median) <= limit }.count
                guard close * 10 >= cell.count * 9 else { continue }
                depths[row * width + column] = median
            }
        }
        return PhotoKeyDepthMap(width: width, height: height, depths: depths)
    }
}

/// Whether what's in front of the camera has real depth, or is flat like a screen or a printout.
public enum PhotoKeyDepthVerdict: String, Codable, Equatable, Sendable {
    /// No one smooth surface covers most of the middle of the frame.
    case solid
    /// Most of the middle of the frame lies on one smooth surface: a screen, a print, a wall.
    case flat
    /// Too many holes, or no depth at all.
    case unreadable
}

/// What the depth check measured. `offSurface` is the share of the middle of the frame that is
/// readable and off the largest smooth surface there; a hole never counts as off it.
public struct PhotoKeyDepthReading: Equatable, Sendable {
    public var verdict: PhotoKeyDepthVerdict
    public var validShare: Double
    public var offSurface: Double
    public init(verdict: PhotoKeyDepthVerdict, validShare: Double, offSurface: Double) {
        self.verdict = verdict
        self.validShare = validShare
        self.offSurface = offSurface
    }
}

/// The depth check. It finds the largest smooth surface (a quadratic in disparity, 1/depth) in the
/// middle of the frame and reads `flat` when that one surface covers most of it. A screen or print
/// is exactly a plane in disparity, and a gently bent print is close to a quadratic.
///
/// The fit is robust (RANSAC from planes, then a quadratic refit on the points that agree), so the
/// room showing round a screen held at arm's length, a laptop's keyboard or the hand holding a print
/// can't drag the surface off the screen and make the screen's own points look like depth. A 3x3
/// median first takes out single readings that pass through glass or catch an edge.
///
/// What depth can't do: a flat panel standing in a room is, to a depth sensor, the same as a
/// flat-faced thing standing in a room. So when a screen or print covers only part of the middle,
/// it's the look check that has to refuse it, because most of what Vision sees is then the room
/// it's held up in. The harness measures that case ("room round it"). The thresholds are
/// provisional until measured on a real iPhone (docs/PHOTO-KEY.md).
public struct PhotoKeyDepthCheck: Equatable, Sendable {
    /// The middle share of the frame, on each axis, that's checked: the part the look check sees
    /// (PhotoKeyPreparation.Framing.centre). Clamped to 0.2...1.
    public var centre: Double = 0.6
    /// Below this share of readable points the reading is unreadable.
    public var minValidShare: Double = 0.5
    /// A point is on a surface when its depth is within this of the surface's depth there: the
    /// larger of `offSurfaceMetres` and `offSurfaceRelative` of the distance. The floor keeps
    /// sensor noise on a screen held close (LiDAR is about a centimetre) from reading as depth.
    public var offSurfaceMetres: Double = 0.025
    public var offSurfaceRelative: Double = 0.06
    /// More than this share of the middle must be off the largest smooth surface to count as solid.
    /// So a flat screen or print covering a little over 80% of the middle reads flat whatever else is in
    /// shot, holes included, as long as the sensor reads the screen itself about right (what it
    /// does on a glossy screen is device check D4). A print folded like an open card has real relief and can read solid;
    /// the look has to refuse that (docs/PHOTO-KEY.md, "What depth can't do").
    /// Lower would let more of the room round a replica count as depth; higher would refuse more real
    /// things (scripts/photo-key-measure.sh, "Share of the middle off the largest smooth surface").
    public var minOffSurfaceShare: Double = 0.20
    /// Planes tried by the robust fit. Sampling is seeded, so a reading is the same every time.
    public var hypotheses: Int = 256

    public init() {}

    /// Whether these settings can decide anything. Out of range, every reading is unreadable: a
    /// zero `minOffSurfaceShare`, say, would make every readable frame solid.
    public var isValid: Bool {
        minValidShare.isFinite && minValidShare >= 0.25 && minValidShare <= 1
            && offSurfaceMetres.isFinite && offSurfaceMetres > 0 && offSurfaceMetres < 0.5
            && offSurfaceRelative.isFinite && offSurfaceRelative > 0 && offSurfaceRelative < 0.5
            && minOffSurfaceShare.isFinite && minOffSurfaceShare >= 0.05 && minOffSurfaceShare < 1
            && hypotheses >= 32 && hypotheses <= 10_000
    }

    public func read(_ map: PhotoKeyDepthMap) -> PhotoKeyDepthReading {
        guard isValid, map.width >= 4, map.height >= 4, map.width <= 1024, map.height <= 1024,
              map.depths.count == map.width * map.height else {
            return PhotoKeyDepthReading(verdict: .unreadable, validShare: 0, offSurface: 0)
        }
        let filtered = Self.median3x3(map)
        let share = min(max(centre.isFinite ? centre : 0.6, 0.2), 1)
        let x0 = Int((Double(map.width) * (1 - share) / 2).rounded(.down)), x1 = map.width - x0
        let y0 = Int((Double(map.height) * (1 - share) / 2).rounded(.down)), y1 = map.height - y0
        var points: [Point] = []
        var total = 0
        for row in y0..<y1 {
            for column in x0..<x1 {
                total += 1
                let depth = filtered[row * map.width + column]
                guard depth.isFinite, depth > 0 else { continue }
                let raw = map.depths[row * map.width + column]
                // Normalised image coordinates in [-1, 1] keep the fit well conditioned.
                let x = 2 * (Double(column) + 0.5) / Double(map.width) - 1
                let y = 2 * (Double(row) + 0.5) / Double(map.height) - 1
                points.append(Point(x: x, y: y, depth: Double(depth), raw: Double(raw)))
            }
        }
        let validShare = total == 0 ? 0 : Double(points.count) / Double(total)
        guard validShare >= minValidShare, points.count >= 12 else {
            return PhotoKeyDepthReading(verdict: .unreadable, validShare: validShare, offSurface: 0)
        }
        guard let surface = largestSurface(points) else {
            return PhotoKeyDepthReading(verdict: .unreadable, validShare: validShare, offSurface: 0)
        }
        // Over the whole middle, holes included: a hole is never depth. Counted over readable points
        // only, holes on a screen would shrink the screen's share and let the room's edge count for more.
        let off = Double(points.count - surface) / Double(total)
        return PhotoKeyDepthReading(verdict: off > minOffSurfaceShare ? .solid : .flat, validShare: validShare, offSurface: off)
    }

    /// `depth` is the filtered reading the surface is fitted to; `raw` is the sensor's own.
    struct Point { var x: Double; var y: Double; var depth: Double; var raw: Double }

    /// Each reading replaced by a median of the readable ones in its 3x3 neighbourhood, or a hole
    /// when fewer than half of them (5 of 9, or of what's inside the map at an edge) are readable.
    /// A hole stays a hole, and the median is always one of the readings, never an average: filling
    /// a hole on a screen's edge, or averaging screen and room there, would invent a depth that's on
    /// neither and read as relief.
    static func median3x3(_ map: PhotoKeyDepthMap) -> [Float] {
        var out = [Float](repeating: .nan, count: map.depths.count)
        var window: [Float] = []
        window.reserveCapacity(9)
        for row in 0..<map.height {
            for column in 0..<map.width {
                window.removeAll(keepingCapacity: true)
                var inside = 0
                for dy in -1...1 {
                    for dx in -1...1 {
                        let r = row + dy, c = column + dx
                        guard r >= 0, r < map.height, c >= 0, c < map.width else { continue }
                        inside += 1
                        let depth = map.depths[r * map.width + c]
                        if depth.isFinite, depth > 0 { window.append(depth) }
                    }
                }
                let own = map.depths[row * map.width + column]
                guard own.isFinite, own > 0, window.count * 2 > inside else { continue }
                window.sort()
                out[row * map.width + column] = window[(window.count - 1) / 2]
            }
        }
        return out
    }

    /// On the surface when either the filtered or the raw reading is. So a point is off only when
    /// both are: the median removes lone spikes, but where holes thin out a screen's side of its
    /// edge, the median can come out at the room's depth, and that alone must not count as relief.
    func agrees(_ point: Point, _ coefficients: [Double]) -> Bool { agreeingDepth(point, coefficients) != nil }

    /// The reading that puts the point on the surface: the filtered one if it does, else the raw
    /// one, else nil. The refit uses this reading, so a point kept on the surface by its raw reading
    /// is never fitted at the room's depth its median took (which would pull the fit off a bent print).
    func agreeingDepth(_ point: Point, _ coefficients: [Double]) -> Double? {
        let fitted = Self.evaluate(coefficients, point.x, point.y)
        // A surface at or behind infinity here isn't a surface this point can be on.
        guard fitted > 0, fitted.isFinite else { return nil }
        let surface = 1 / fitted
        func near(_ depth: Double) -> Bool { abs(depth - surface) <= max(offSurfaceMetres, offSurfaceRelative * depth) }
        if near(point.depth) { return point.depth }
        return near(point.raw) ? point.raw : nil
    }

    /// The number of points on the largest smooth surface, or nil when no surface could be fitted.
    func largestSurface(_ points: [Point]) -> Int? {
        var rng = SplitMix(seed: UInt64(points.count))
        var best: [Double]?
        var bestCount = 0
        for _ in 0..<max(hypotheses, 1) {
            let a = points[rng.below(points.count)], b = points[rng.below(points.count)], c = points[rng.below(points.count)]
            guard let plane = Self.plane(through: a, b, c) else { continue }
            let count = points.reduce(0) { $0 + (agrees($1, plane) ? 1 : 0) }
            if count > bestCount { best = plane; bestCount = count }
        }
        guard var surface = best else { return nil }
        // Refit a quadratic to the points that agree, so a gently bent print counts as one surface.
        for _ in 0..<3 {
            let inliers = points.compactMap { point in agreeingDepth(point, surface).map { (x: point.x, y: point.y, d: 1 / $0) } }
            guard inliers.count >= 12, let refit = Self.fitQuadratic(inliers) else { break }
            let count = points.reduce(0) { $0 + (agrees($1, refit) ? 1 : 0) }
            guard count >= bestCount else { break }
            surface = refit
            bestCount = count
        }
        return bestCount
    }

    /// The plane in disparity through three points, as quadratic coefficients, or nil when they
    /// don't pin one down.
    static func plane(through a: Point, _ b: Point, _ c: Point) -> [Double]? {
        // Solve d = p + q x + r y by Cramer's rule.
        let det = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)
        guard abs(det) > 1e-9 else { return nil }
        let da = 1 / a.depth, db = 1 / b.depth, dc = 1 / c.depth
        let q = ((db - da) * (c.y - a.y) - (dc - da) * (b.y - a.y)) / det
        let r = ((b.x - a.x) * (dc - da) - (c.x - a.x) * (db - da)) / det
        let p = da - q * a.x - r * a.y
        let result = [p, q, r, 0, 0, 0]
        return result.allSatisfy(\.isFinite) ? result : nil
    }

    /// SplitMix64, so sampling is the same on every platform and every run.
    struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
        mutating func next() -> UInt64 {
            state = state &+ 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ count: Int) -> Int { Int(next() % UInt64(count)) }
    }

    static func terms(_ x: Double, _ y: Double) -> [Double] { [1, x, y, x * x, x * y, y * y] }

    static func evaluate(_ c: [Double], _ x: Double, _ y: Double) -> Double {
        // Written out, so the hot loop doesn't build an array per point.
        c[0] + c[1] * x + c[2] * y + c[3] * x * x + c[4] * x * y + c[5] * y * y
    }

    /// Least squares through the normal equations, solved by Gaussian elimination with partial
    /// pivoting. nil when the points don't pin the surface down.
    static func fitQuadratic(_ points: [(x: Double, y: Double, d: Double)]) -> [Double]? {
        let n = 6
        var a = [[Double]](repeating: [Double](repeating: 0, count: n + 1), count: n)
        for point in points {
            let t = terms(point.x, point.y)
            for i in 0..<n {
                for j in 0..<n { a[i][j] += t[i] * t[j] }
                a[i][n] += t[i] * point.d
            }
        }
        for column in 0..<n {
            guard let pivot = (column..<n).max(by: { abs(a[$0][column]) < abs(a[$1][column]) }), abs(a[pivot][column]) > 1e-12 else { return nil }
            a.swapAt(column, pivot)
            for row in 0..<n where row != column {
                let factor = a[row][column] / a[column][column]
                guard factor != 0 else { continue }
                for k in column...n { a[row][k] -= factor * a[column][k] }
            }
        }
        let solution = (0..<n).map { a[$0][n] / a[$0][$0] }
        return solution.allSatisfy(\.isFinite) ? solution : nil
    }
}

// MARK: - Policy

/// Whether this phone can check depth, and with what, which decides whether the photo key is
/// offered. Both kinds can check; a release needs both to pass the device checks
/// (docs/PHOTO-KEY.md, "Decisions for the maintainer").
public enum PhotoKeyDepthSupport: String, Codable, Equatable, Sendable {
    /// The rear LiDAR scanner (Pro iPhones).
    case lidar
    /// A rear dual or triple camera that reports depth from disparity.
    case dualCamera
    /// No rear depth. The photo key isn't offered (docs/PHOTO-KEY.md, "Phones without depth").
    case none

    /// Whether there's rear depth at all. Without it, pairing and every attempt are refused.
    public var sensesDepth: Bool { self != .none }
}

/// The numbers that decide a match. One place, so the harness and the app use the same values.
public struct PhotoKeyPolicy: Codable, Equatable, Sendable {
    /// A frame matches when its distance to the nearest paired view is at or below this.
    /// Provisional: chosen from the synthetic set (scripts/photo-key-measure.sh) and to be checked
    /// against real photos on an iPhone before the photo key is offered in Release.
    public var threshold: Float
    /// Frames a live attempt collects.
    public var framesPerAttempt: Int
    /// Frames out of `framesPerAttempt` that must both match and read solid in depth. Depth is
    /// required whenever the photo key is offered.
    public var matchingFramesRequired: Int
    /// Pairing: the 3 views must be at least this far apart somewhere (really different angles),
    /// and no two further apart than `enrolmentMaxSpread` (the same thing).
    public var enrolmentMinSpread: Float
    public var enrolmentMaxSpread: Float
    public var enrolmentViews: Int

    public init(threshold: Float, framesPerAttempt: Int, matchingFramesRequired: Int,
                enrolmentMinSpread: Float, enrolmentMaxSpread: Float, enrolmentViews: Int) {
        self.threshold = threshold
        self.framesPerAttempt = framesPerAttempt
        self.matchingFramesRequired = matchingFramesRequired
        self.enrolmentMinSpread = enrolmentMinSpread
        self.enrolmentMaxSpread = enrolmentMaxSpread
        self.enrolmentViews = enrolmentViews
    }

    /// Whether these numbers can decide anything. A policy that fails this refuses every pairing
    /// and every attempt: a zero frame count or an unbounded threshold would accept anything.
    public var isValid: Bool {
        threshold.isFinite && threshold > 0 && threshold < 2
            && framesPerAttempt >= 1 && framesPerAttempt <= 30
            && matchingFramesRequired >= 1 && matchingFramesRequired <= framesPerAttempt
            && enrolmentViews >= 2 && enrolmentViews <= 6
            && enrolmentMinSpread.isFinite && enrolmentMaxSpread.isFinite
            && enrolmentMinSpread >= 0 && enrolmentMinSpread < enrolmentMaxSpread && enrolmentMaxSpread < 2
    }

    /// The default, from the synthetic measurement (scripts/photo-key-measure.sh).
    public static let standard = PhotoKeyPolicy(threshold: 0.46, framesPerAttempt: 5, matchingFramesRequired: 3,
                                                enrolmentMinSpread: 0.04, enrolmentMaxSpread: 0.85, enrolmentViews: 3)
}

// MARK: - Pairing

/// What's kept for a photo key: the feature prints of the paired views, nothing else. No photo,
/// no thumbnail, no depth. Stored in the Keychain on this device only, beside the key token it
/// releases (docs/PHOTO-KEY.md, "What's stored").
public struct PhotoKeyTemplate: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var version: Int
    public var views: [PhotoKeyFeature]

    public init(views: [PhotoKeyFeature]) {
        version = Self.currentVersion
        self.views = views
    }

    enum CodingKeys: String, CodingKey { case version, views }

    /// A template from a later or unknown format isn't read, so it's never compared by rules it
    /// wasn't made for. The app still counts its token (PhotoKeyVault.stored).
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: container, debugDescription: "Unknown photo key template version \(version)")
        }
        views = try container.decode([PhotoKeyFeature].self, forKey: .views)
    }

    /// The distance from a frame to the nearest paired view. nil when nothing compares.
    public func distance(to frame: PhotoKeyFeature) -> Float? {
        views.compactMap { $0.distance(to: frame) }.min()
    }
}

/// One captured pairing view: its feature print and what the depth check made of it.
public struct PhotoKeyCapture: Equatable, Sendable {
    public var feature: PhotoKeyFeature
    public var depth: PhotoKeyDepthVerdict
    public init(feature: PhotoKeyFeature, depth: PhotoKeyDepthVerdict) {
        self.feature = feature
        self.depth = depth
    }
}

public enum PhotoKeyEnrolmentRefusal: Error, Equatable, Sendable {
    /// This phone can't check depth, so a photo key isn't offered.
    case noDepthSupport
    /// Fewer views than the policy asks for.
    case needsMoreViews
    /// A view had no real depth: a screen, a print, a wall or a flat thing.
    case flat
    /// A view's depth couldn't be read.
    case depthUnreadable
    /// The views are too alike: photograph from different angles.
    case anglesTooAlike
    /// The views don't look like the same thing.
    case notTheSameThing
    /// The prints can't be compared (another Vision revision).
    case incomparable
    /// The policy's numbers are out of range (`PhotoKeyPolicy.isValid`).
    case invalidPolicy
}

public enum PhotoKeyEnrolment {
    /// Checks the pairing views and makes the template. Every view must read solid: a photo key
    /// paired from a screen would be a picture you could carry anywhere.
    public static func template(from captures: [PhotoKeyCapture], policy: PhotoKeyPolicy,
                                support: PhotoKeyDepthSupport) -> Result<PhotoKeyTemplate, PhotoKeyEnrolmentRefusal> {
        guard policy.isValid else { return .failure(.invalidPolicy) }
        guard support.sensesDepth else { return .failure(.noDepthSupport) }
        // Exactly the views asked for: every extra view kept would be one more chance for
        // something else to sit near the template.
        guard captures.count == policy.enrolmentViews else { return .failure(.needsMoreViews) }
        if captures.contains(where: { $0.depth == .flat }) { return .failure(.flat) }
        if captures.contains(where: { $0.depth != .solid }) { return .failure(.depthUnreadable) }
        // Every pair must be the same thing, and every pair must be a different angle: two copies of
        // one angle and a third view would otherwise pass.
        var narrowest = Float.infinity
        for i in captures.indices {
            for j in captures.indices where j > i {
                guard let distance = captures[i].feature.distance(to: captures[j].feature) else { return .failure(.incomparable) }
                if distance > policy.enrolmentMaxSpread { return .failure(.notTheSameThing) }
                narrowest = min(narrowest, distance)
            }
        }
        guard narrowest >= policy.enrolmentMinSpread else { return .failure(.anglesTooAlike) }
        return .success(PhotoKeyTemplate(views: captures.map(\.feature)))
    }
}

// MARK: - Unlocking

/// Why a live attempt didn't match.
public enum PhotoKeyMiss: Equatable, Sendable {
    /// Depth isn't available on this phone.
    case noDepthSupport
    /// Not enough frames yet.
    case notEnoughFrames
    /// The depth says it's flat: a screen, a print or a wall.
    case flat
    /// The depth couldn't be read often enough.
    case depthUnreadable
    /// It doesn't look like the paired thing.
    case notTheSameThing
    /// The paired views can't be compared with what the camera gives now (an iOS update changed
    /// Vision's feature prints). Pair the photo key again.
    case incomparable
    /// The policy's numbers are out of range (`PhotoKeyPolicy.isValid`): this build can't check a
    /// photo key at all, and pairing again wouldn't help.
    case invalidPolicy
}

public enum PhotoKeyDecision: Equatable, Sendable {
    case match
    case miss(PhotoKeyMiss)
}

/// One live attempt: a short run of frames, each with its feature print and a depth reading taken
/// from the same moment. A match needs enough frames that both look like the paired thing and read
/// solid, so a run can't borrow its depth from the room and its look from a screen.
public struct PhotoKeyAttempt: Sendable {
    public let policy: PhotoKeyPolicy
    public let support: PhotoKeyDepthSupport
    /// The one key this attempt is judged against, fixed for the whole attempt.
    public let template: PhotoKeyTemplate
    public private(set) var distances: [Float?] = []
    public private(set) var depths: [PhotoKeyDepthVerdict] = []

    public init(policy: PhotoKeyPolicy, support: PhotoKeyDepthSupport, template: PhotoKeyTemplate) {
        self.policy = policy
        self.support = support
        self.template = template
    }

    public var isFull: Bool { distances.count >= policy.framesPerAttempt }

    /// Adds a frame. Frames past `framesPerAttempt` are ignored, so a long stream can't fish for a
    /// lucky run: the app starts a new attempt, from scratch, to try again.
    public mutating func add(_ frame: PhotoKeyFeature, depth: PhotoKeyDepthVerdict) {
        guard !isFull else { return }
        distances.append(template.distance(to: frame))
        depths.append(depth)
    }

    public var decision: PhotoKeyDecision {
        guard policy.isValid else { return .miss(.invalidPolicy) }
        guard support.sensesDepth else { return .miss(.noDepthSupport) }
        guard isFull else { return .miss(.notEnoughFrames) }
        let looksRight = distances.indices.filter { (distances[$0] ?? .infinity) <= policy.threshold }
        if looksRight.filter({ depths[$0] == .solid }).count >= policy.matchingFramesRequired { return .match }
        if looksRight.count >= policy.matchingFramesRequired {
            // The right look without the depth: say why, flat first.
            return .miss(looksRight.contains { depths[$0] == .flat } ? .flat : .depthUnreadable)
        }
        if depths.filter({ $0 == .flat }).count * 2 > depths.count { return .miss(.flat) }
        // Nothing compared at all: the stored views are from another Vision revision.
        if distances.allSatisfy({ $0 == nil }) { return .miss(.incomparable) }
        return .miss(.notTheSameThing)
    }
}

/// One live frame: its feature print and the depth reading from the same moment.
public struct PhotoKeyFrameReading: Equatable, Sendable {
    public var feature: PhotoKeyFeature
    public var depth: PhotoKeyDepthVerdict
    /// The depth check's off-surface share, kept for the developer readout (`readout`).
    public var offSurface: Double
    public init(feature: PhotoKeyFeature, depth: PhotoKeyDepthVerdict, offSurface: Double = 0) {
        self.feature = feature
        self.depth = depth
        self.offSurface = offSurface
    }

    /// One line of numbers for test builds and the phone session: each frame's distance to the
    /// nearest view of the nearest key, its depth verdict and its off-surface share.
    public static func readout(_ frames: [PhotoKeyFrameReading], templates: [PhotoKeyTemplate]) -> String {
        frames.map { frame in
            let distance = templates.compactMap { $0.distance(to: frame.feature) }.min()
            return (distance.map { String(format: "%.2f", $0) } ?? "–") + " " + frame.depth.rawValue + String(format: " %.0f%%", frame.offSurface * 100)
        }.joined(separator: " · ")
    }
}

/// Tries one live run of frames against every paired photo key. Each key is judged on its own
/// attempt, so frames can't be pooled across keys.
public enum PhotoKeyUnlock {
    /// The index of the first key the frames match, or the reason none did. With several misses,
    /// the one that helps most is given: flat, then unreadable depth, then not the same thing.
    public static func match(_ frames: [PhotoKeyFrameReading], templates: [PhotoKeyTemplate], policy: PhotoKeyPolicy,
                             support: PhotoKeyDepthSupport) -> (index: Int?, decision: PhotoKeyDecision) {
        var misses: [PhotoKeyMiss] = []
        for (index, template) in templates.enumerated() {
            var attempt = PhotoKeyAttempt(policy: policy, support: support, template: template)
            for frame in frames { attempt.add(frame.feature, depth: frame.depth) }
            switch attempt.decision {
            case .match: return (index, .match)
            case let .miss(miss): misses.append(miss)
            }
        }
        let order: [PhotoKeyMiss] = [.invalidPolicy, .noDepthSupport, .notEnoughFrames, .flat, .depthUnreadable, .notTheSameThing, .incomparable]
        return (nil, .miss(order.first(where: misses.contains) ?? .notTheSameThing))
    }
}

// MARK: - Measurement

/// False-accept and false-reject rates at candidate thresholds, for the harness
/// (Tools/PhotoKeyHarness) and its report. A distance at or below the threshold is accepted.
public enum PhotoKeyMeasurement {
    public struct Rates: Codable, Equatable, Sendable {
        public var threshold: Float
        /// Genuine attempts refused.
        public var falseReject: Double
        /// Impostor attempts accepted, by impostor class. A class with no attempts is left out,
        /// so it can never meet a ceiling.
        public var falseAccept: [String: Double]
    }

    /// Share of distances accepted at `threshold`, or nil when there are none: no data is not a
    /// rate of zero. A nil distance is never accepted.
    public static func acceptRate(_ distances: [Float?], threshold: Float) -> Double? {
        guard !distances.isEmpty else { return nil }
        return Double(distances.filter { ($0 ?? .infinity) <= threshold }.count) / Double(distances.count)
    }

    /// With no genuine data the false-reject rate is 1.
    public static func rates(genuine: [Float?], impostors: [String: [Float?]], thresholds: [Float]) -> [Rates] {
        thresholds.map { threshold in
            Rates(threshold: threshold, falseReject: 1 - (acceptRate(genuine, threshold: threshold) ?? 0),
                  falseAccept: impostors.compactMapValues { acceptRate($0, threshold: threshold) })
        }
    }

    /// The loosest threshold whose false-accept rate stays within `maxFalseAccept` for every listed
    /// class, which is also the one with the lowest false-reject rate among those. A class with no
    /// data fails its ceiling. nil when no threshold meets them all.
    public static func loosestThreshold(_ rates: [Rates], maxFalseAccept: [String: Double]) -> Rates? {
        rates.filter { rate in maxFalseAccept.allSatisfy { (rate.falseAccept[$0.key] ?? 1) <= $0.value } }
            .max { $0.threshold < $1.threshold }
    }

    /// The one-sided 95% upper confidence bound on a rate seen as `count` of `trials` (exact
    /// Clopper-Pearson). For 0 of n it is 1 - 0.05^(1/n), about 3/n: a zero over 72 attempts still
    /// allows about 4%. nil with no trials.
    public static func upperBound95(count: Int, trials: Int) -> Double? {
        guard trials > 0, count >= 0, count <= trials else { return nil }
        if count == trials { return 1 }
        // The p at which P(X <= count) = 0.05, by bisection on the binomial tail. Terms are summed
        // in log space so large trial counts don't underflow (1 - p)^n to zero.
        func cdf(_ p: Double) -> Double {
            let n = Double(trials), logP = log(p), logQ = log1p(-p)
            var logTerm = n * logQ, logs = [logTerm]
            if count > 0 {
                for k in 1...count {
                    logTerm += log(Double(trials - k + 1) / Double(k)) + logP - logQ
                    logs.append(logTerm)
                }
            }
            let top = logs.max() ?? 0
            return exp(top) * logs.reduce(0) { $0 + exp($1 - top) }
        }
        var low = Double(count) / Double(trials), high = 1.0
        for _ in 0..<60 {
            let mid = (low + high) / 2
            if cdf(mid) > 0.05 { low = mid } else { high = mid }
        }
        return high
    }

    /// Thresholds from `from` to `to` in `step`, rounded to avoid float drift in labels.
    public static func grid(from: Float, to: Float, step: Float) -> [Float] {
        guard step > 0, to >= from else { return [] }
        let count = Int(((to - from) / step).rounded()) + 1
        return (0..<count).map { (Float(Int(((from + Float($0) * step) * 1000).rounded())) / 1000) }
    }
}
