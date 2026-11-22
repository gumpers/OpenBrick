import Foundation

// The photo key's session log: a Debug-only way to measure matchers on
// a real phone. It runs today's matcher (Vision's feature print, as the app uses it) and DINOv2-S on
// the subject's crop side by side on the device checks D2–D8, and records only numbers: distances,
// depth verdicts and off-surface shares. No image and no feature vector is ever written; the paired
// views' features live in memory for the session and are gone when it ends.
//
// Foundation-only and pure, so it runs on Linux (scripts/test-portable-core.sh). The camera, Vision
// and Core ML parts are in PhotoKeySessionDINO.swift and the app.

// MARK: - Subject crop

/// The subject crop the matcher evaluation measured (Tools/PhotoKeyMatcherEval/eval.py, `crop_box`
/// with mode "subj"), so the phone crops exactly as the numbers it's checking were made.
public enum PhotoKeySubjectCrop {
    /// A box in normalised coordinates, origin top left: x, y, width, height.
    public typealias Box = [Double]

    /// Where to crop: Vision's foreground box, else its objectness box, else the middle 40%; grown
    /// to a square 1.5 times the box's longer side in pixels (at least 96 pixels of a 640-wide
    /// frame, scaled), centred on the box, then clamped to the frame. Returns x0, y0, x1, y1,
    /// normalised, origin top left. A box that isn't 4 finite numbers counts as no box.
    public static func rect(foreground: Box?, saliency: Box?, width: Int, height: Int) -> (x0: Double, y0: Double, x1: Double, y1: Double) {
        func usable(_ box: Box?) -> Box? {
            guard let box, box.count == 4, box.allSatisfy(\.isFinite), box[2] >= 0, box[3] >= 0 else { return nil }
            return box
        }
        let b = usable(foreground) ?? usable(saliency) ?? [0.3, 0.3, 0.4, 0.4]
        let w = Double(max(width, 1)), h = Double(max(height, 1))
        let cx = b[0] + b[2] / 2, cy = b[1] + b[3] / 2
        let side = max(max(b[2] * w, b[3] * h) * 1.5, 96 * w / 640)
        let hw = side / 2 / w, hh = side / 2 / h
        return (max(0, cx - hw), max(0, cy - hh), min(1, cx + hw), min(1, cy + hh))
    }
}

// MARK: - The cases measured

/// What the person points the camera at, one attempt at a time. The
/// raw values go into the log.
public enum PhotoKeySessionCase: String, CaseIterable, Codable, Sendable {
    case realDay = "D3 real thing, daylight"
    case realNight = "D3 real thing, lamp light (curtains closed, or night)"
    case laptopFilling = "D4 laptop, filling the frame"
    case tabletFilling = "D4 tablet, filling the frame"
    case phoneFilling = "D4 second phone, filling the frame"
    case screenRoomRound = "D4 screen at arm's length, room round it"
    case screenCropped = "D4 screen, photo cropped to the paired framing"
    case printFlat = "D5 print, flat, filling the frame"
    case printBent = "D5 print, gently bent"
    case printInHand = "D5 print in a hand, room round it"
    case printFolded = "D5 print, folded like a card"
    case screenClose = "D6 screen very close (10-20 cm)"
    case screenFar = "D6 screen far (60 cm)"
    case otherThing = "D7 another thing in the room"
    case emptySpot = "D7 the empty spot, thing moved away"
    case moved = "D8 the thing, moved to another room"
    // A person as the key (the maintainer's decision of 20 November), in a log of its own.
    case person = "P1 the person"
    case personLamp = "P1 the person, lamp light"
    /// The same person dressed differently: the synthetic set's people matched the outfit more than
    /// the person, so this is the case to watch.
    case personOtherClothes = "P1 the person, other clothes"
    case someoneElse = "P2 someone else, same spot"
    case personScreen = "P3 a photo of the person on a screen"
    case personPrint = "P4 a printed photo of the person"

    /// Whether this case is the real key, so a refusal is a false reject.
    public var isGenuine: Bool { [.realDay, .realNight, .person, .personLamp, .personOtherClothes].contains(self) }
    /// Whether an acceptance is a false accept. D8 (the thing moved) is recorded, not judged.
    public var isImpostor: Bool { !isGenuine && self != .moved }

    /// A few characters each, for the screen's running tally (the raw values share prefixes).
    public var short: String {
        switch self {
        case .realDay: return "D3 day"
        case .realNight: return "D3 lamp"
        case .laptopFilling: return "D4 laptop"
        case .tabletFilling: return "D4 tablet"
        case .phoneFilling: return "D4 phone"
        case .screenRoomRound: return "D4 room"
        case .screenCropped: return "D4 cropped"
        case .printFlat: return "D5 flat"
        case .printBent: return "D5 bent"
        case .printInHand: return "D5 hand"
        case .printFolded: return "D5 folded"
        case .screenClose: return "D6 close"
        case .screenFar: return "D6 far"
        case .otherThing: return "D7 other"
        case .emptySpot: return "D7 empty"
        case .moved: return "D8 moved"
        case .person: return "P1 day"
        case .personLamp: return "P1 lamp"
        case .personOtherClothes: return "P1 clothes"
        case .someoneElse: return "P2 else"
        case .personScreen: return "P3 screen"
        case .personPrint: return "P4 print"
        }
    }
}

/// The pairing sets the evaluation compared, built from the views captured in the session.
/// `day` is today's pairing: the 3 daylight views. `sweep3` is the candidate's: day, the sweep, and
/// the 3 views again in each other light.
public enum PhotoKeySessionPairing: String, CaseIterable, Codable, Sendable {
    case day
    case sweep3

    /// The capture sets each pairing uses.
    public var sets: [PhotoKeySessionViewSet] {
        switch self {
        case .day: return [.day]
        case .sweep3: return PhotoKeySessionViewSet.allCases
        }
    }
}

/// The pairing views captured at the start of a session.
public enum PhotoKeySessionViewSet: String, CaseIterable, Codable, Sendable {
    /// Straight on, a step left, a step right, in daylight: today's pairing.
    case day
    /// 10 views: 5 positions round the thing at 2 heights, daylight.
    case sweep
    /// The 3 day views again with the room's lamps on and the curtains closed.
    case lamp
    /// The 3 day views again under the ceiling light.
    case overhead

    public var views: Int { self == .sweep ? 10 : 3 }
}

// MARK: - Scores

/// The numbers for one frame. Distances are to the nearest paired view of each pairing; nil when
/// the matcher couldn't run on that frame.
public struct PhotoKeySessionFrame: Codable, Equatable, Sendable {
    public var vision: [String: Float?]
    public var dino: [String: Float?]
    public var depth: PhotoKeyDepthVerdict
    public var offSurface: Double

    public init(vision: [String: Float?], dino: [String: Float?], depth: PhotoKeyDepthVerdict, offSurface: Double) {
        self.vision = vision
        self.dino = dino
        self.depth = depth
        self.offSurface = offSurface
    }
}

/// The thresholds the log judges each attempt with, for reading it at a glance. The decision that
/// counts is made afterwards from the distances, with thresholds set on the session's own numbers.
public struct PhotoKeySessionThresholds: Codable, Equatable, Sendable {
    /// Today's matcher: `PhotoKeyPolicy.standard.threshold`, on the Vision feature print.
    public var vision: Float
    /// DINOv2-S class token, cosine distance, on the subject crop with sweep3 pairing: the
    /// evaluation's thresholds for its two policies.
    public var dinoFramePolicy: Float
    public var dinoAttemptPolicy: Float
    public var matchingFramesRequired: Int

    public init(vision: Float, dinoFramePolicy: Float, dinoAttemptPolicy: Float, matchingFramesRequired: Int) {
        self.vision = vision
        self.dinoFramePolicy = dinoFramePolicy
        self.dinoAttemptPolicy = dinoAttemptPolicy
        self.matchingFramesRequired = matchingFramesRequired
    }

    public static let standard = PhotoKeySessionThresholds(vision: PhotoKeyPolicy.standard.threshold, dinoFramePolicy: 0.085,
                                                           dinoAttemptPolicy: 0.11, matchingFramesRequired: PhotoKeyPolicy.standard.matchingFramesRequired)
}

/// One attempt in the log.
public struct PhotoKeySessionRecord: Codable, Equatable, Sendable {
    public var at: Date
    public var `case`: PhotoKeySessionCase
    public var attempt: Int
    public var frames: [PhotoKeySessionFrame]
    /// Whether each matcher would have let it in, at the thresholds in the log's header: the app's
    /// rule (enough frames that both look right and read solid).
    public var wouldMatch: [String: Bool]

    public init(at: Date, case: PhotoKeySessionCase, attempt: Int, frames: [PhotoKeySessionFrame], thresholds: PhotoKeySessionThresholds) {
        self.at = at
        self.case = `case`
        self.attempt = attempt
        self.frames = frames
        let solid = frames.map { $0.depth == .solid }
        func match(_ distances: [Float?], _ threshold: Float) -> Bool {
            PhotoKeySession.wouldMatch(distances: distances, solid: solid, threshold: threshold, required: thresholds.matchingFramesRequired)
        }
        wouldMatch = [
            "vision day": match(frames.map { $0.vision["day"] ?? nil }, thresholds.vision),
            "vision sweep3": match(frames.map { $0.vision["sweep3"] ?? nil }, thresholds.vision),
            "dino sweep3, frame policy": match(frames.map { $0.dino["sweep3"] ?? nil }, thresholds.dinoFramePolicy),
            "dino sweep3, attempt policy": match(frames.map { $0.dino["sweep3"] ?? nil }, thresholds.dinoAttemptPolicy),
        ]
    }
}

public enum PhotoKeySession {
    /// The app's rule on plain distances: at least `required` frames that are at or under the
    /// threshold and read solid. A missing distance never counts. Informational only: the photo
    /// key itself decides through PhotoKeyAttempt.
    public static func wouldMatch(distances: [Float?], solid: [Bool], threshold: Float, required: Int) -> Bool {
        guard required > 0, threshold.isFinite else { return false }
        var count = 0
        for index in distances.indices where index < solid.count {
            if let d = distances[index], d.isFinite, d <= threshold, solid[index] { count += 1 }
        }
        return count >= required
    }

    /// The nearest of `views` to `frame` by `distance`, or nil when there are no views or nothing
    /// compares.
    public static func nearest<V>(_ frame: V, among views: [V], distance: (V, V) -> Float?) -> Float? {
        views.compactMap { distance(frame, $0) }.filter(\.isFinite).min()
    }

    /// Cosine distance between two vectors (1 minus the cosine), or nil when they can't be compared.
    public static func cosineDistance(_ a: [Float], _ b: [Float]) -> Float? {
        guard a.count == b.count, !a.isEmpty else { return nil }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        guard na > 0, nb > 0 else { return nil }
        let d = 1 - dot / (na.squareRoot() * nb.squareRoot())
        return d.isFinite ? d : nil
    }

    /// The log file's first line: what was run, so the numbers can be read later without the app.
    public struct Header: Codable, Equatable, Sendable {
        public var log: String
        public var started: Date
        public var depth: PhotoKeyDepthSupport
        public var visionRevision: Int?
        public var dinoModel: String?
        public var thresholds: PhotoKeySessionThresholds
        public var pairingViews: [String: Int]

        public init(started: Date, depth: PhotoKeyDepthSupport, visionRevision: Int?, dinoModel: String?,
                    thresholds: PhotoKeySessionThresholds, pairingViews: [String: Int]) {
            log = "openbrick photo key session, scores only"
            self.started = started
            self.depth = depth
            self.visionRevision = visionRevision
            self.dinoModel = dinoModel
            self.thresholds = thresholds
            self.pairingViews = pairingViews
        }
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    /// One JSON line for the log.
    public static func line<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self) + "\n"
    }
}
