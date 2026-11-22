import Foundation
import SceneKit
import CoreGraphics
import Vision
import CoreVideo

// Photo key measurement harness (docs/PHOTO-KEY.md, "Measurement"). Run with
// scripts/photo-key-measure.sh. It renders the fixed synthetic test set, takes Vision feature
// prints and simulated depth through the same StillCore code the app uses (PhotoKey.swift,
// PhotoKeyVision.swift, compiled into this binary), and writes reports/photo-key/results.json and
// reports/photo-key/RESULTS.md.
//
// What it can't do: measure a real depth sensor, a real screen or a real print. Those are device
// checks (docs/PHOTO-KEY.md, "Device checks").

let arguments = CommandLine.arguments
func option(_ name: String, _ fallback: Int) -> Int {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count, let value = Int(arguments[index + 1]) else { return fallback }
    return value
}
let thingCount = option("--things", 24)
/// `--people N`: also N people as keys (procedural mannequins, numbered after the things, two per
/// room for 12). Off by default, so the standard report stays the objects-only set.
let peopleCount = option("--people", 0)
/// Debugging only: skip rendering things before this index (their templates are missing, so the
/// tables are meaningless).
let firstThing = option("--from", 0)
let output = URL(fileURLWithPath: arguments.firstIndex(of: "--out").map { arguments[$0 + 1] } ?? "reports/photo-key")
let samplesDirectory = arguments.firstIndex(of: "--samples").map { URL(fileURLWithPath: arguments[$0 + 1]) }
/// `--export DIR`: every frame as DIR/frames/NNNNN.jpg plus a line in DIR/frames.jsonl (its class,
/// owner, room, attempt, lighting, depth verdicts and the standard Vision feature print), and extra
/// pairing views in evening and overhead light, for trying other matchers on the same set
/// (Tools/PhotoKeyMatcherEval). Synthetic renders only.
let exportDirectory = arguments.firstIndex(of: "--export").map { URL(fileURLWithPath: arguments[$0 + 1]) }
// People are for the matcher evaluation only: the standard report has no person classes (it would
// count the same person in other clothes as a lookalike let in).
if peopleCount > 0 && exportDirectory == nil {
    FileHandle.standardError.write("--people needs --export (Tools/PhotoKeyMatcherEval); the standard report is things only.\n".data(using: .utf8)!)
    exit(2)
}

/// What the next frames are, while exporting.
struct ExportTag { var set: String; var owner: Int; var room: Int; var attempt: Int; var lighting: String; var person: Bool }
var exportTag: ExportTag?
var exportFrame = 0
var exportCount = 0
var exportAttempts: [String: Int] = [:]
var exportHandle: FileHandle?

func beginExport(_ set: String, owner: Int, room: Int, lighting: String, person: Bool) {
    guard exportDirectory != nil else { return }
    let key = "\(set)/\(owner)"
    exportTag = ExportTag(set: set, owner: owner, room: room, attempt: exportAttempts[key, default: 0], lighting: lighting, person: person)
    exportAttempts[key, default: 0] += 1
    exportFrame = 0
}

/// The test protocol, in one place.
enum Protocol {
    static let roomCount = 6
    static let enrolAzimuths: [Double] = [-15, 0, 15]
    static let enrolElevation = 22.0
    static let genuineLightings: [Lighting] = [.daylight, .evening, .overhead, .daylight, .evening, .overhead, .daylight, .overhead]
    static let nightAttempts = 2
    static let wideAttempts = 2
    static let lookalikeAttempts = 3
    static let emptyAttempts = 2
    static let movedAttempts = 2
    static let replicaAttempts = 3
    static let framesPerAttempt = PhotoKeyPolicy.standard.framesPerAttempt
    static let thresholds = PhotoKeyMeasurement.grid(from: 0.10, to: 0.80, step: 0.02)
    /// The false-accept ceilings a threshold must meet (single frame) to be chosen.
    static let ceilings: [String: Double] = ["other thing, other room": 0.0, "other thing, same room": 0.01, "same spot, thing removed": 0.01]

    /// Someone framing the thing so it fills `fill` of the frame's height, as they would.
    static func distance(size: Double, fill: Double) -> Double { min(1.0, max(0.25, size / (2 * tan(30 * Double.pi / 180) * fill))) }

    /// About where they stood at pairing: within 20 degrees round, a little higher or lower.
    static func genuinePose(_ rng: inout Seeded, size: Double) -> Pose {
        Pose(azimuth: rng.range(-20, 20), elevation: rng.range(12, 32), distance: distance(size: size, fill: rng.range(0.35, 0.55)), roll: rng.range(-6, 6),
             aimX: rng.range(-0.04, 0.04) * size * 2, aimY: rng.range(-0.03, 0.03) * size * 2)
    }

    /// From further round: up to 35 degrees, much higher or lower, nearer or further.
    static func widePose(_ rng: inout Seeded, size: Double) -> Pose {
        let side = rng.unit() < 0.5 ? -1.0 : 1.0
        return Pose(azimuth: side * rng.range(22, 35), elevation: rng.unit() < 0.5 ? rng.range(2, 10) : rng.range(36, 48),
                    distance: distance(size: size, fill: rng.unit() < 0.5 ? rng.range(0.22, 0.3) : rng.range(0.6, 0.7)), roll: rng.range(-10, 10))
    }
}

/// One frame: its feature print under each preparation and its depth verdict under each noise model.
struct Frame {
    var features: [PhotoKeyPreparation: PhotoKeyFeature]
    var feature: PhotoKeyFeature? { features[measured] }
    var depth: [DepthNoise: PhotoKeyDepthVerdict]
    var offSurface: [DepthNoise: Double]
}

/// One live attempt: frames from one moment, a hand moving a little.
struct Attempt {
    let thing: Int       // whose key this attempt is aimed at, or whose look it carries
    let room: Int
    var frames: [Frame]
}

let camera = Camera()
let extractors = PhotoKeyPreparation.all.map { VisionPhotoKeyFeatures(preparation: $0) }
/// The preparation the tables below are for. The comparison table covers them all.
var measured = PhotoKeyPreparation.standard
let check = PhotoKeyDepthCheck()
let rooms = (0..<Protocol.roomCount).map(Room.init(index:))
let things = (0..<thingCount).map(Thing.init(index:)) + (0..<peopleCount).map { Thing(personIndex: thingCount + $0) }
func roomOf(_ thing: Int) -> Int { thing % Protocol.roomCount }
var sampleCount = 0

func frame(_ scene: SCNScene, _ cameraNode: SCNNode, _ rng: inout Seeded, night: Bool = false, sample: String? = nil) -> Frame {
    // A command-line loop never drains the autorelease pool by itself; without this, rendered
    // images and Metal textures pile up until Core Image fails part way through the set.
    var local = rng
    let result = autoreleasepool { frameBody(scene, cameraNode, &local, night: night, sample: sample) }
    rng = local
    return result
}

func frameBody(_ scene: SCNScene, _ cameraNode: SCNNode, _ rng: inout Seeded, night: Bool, sample: String?) -> Frame {
    let image = camera.spoil(camera.render(scene, from: cameraNode), &rng, night: night)
    if let samplesDirectory, let sample {
        camera.save(image, to: samplesDirectory.appendingPathComponent(sample + ".jpg"))
        sampleCount += 1
    }
    let raw = camera.depth(scene, from: cameraNode)
    var verdicts: [DepthNoise: PhotoKeyDepthVerdict] = [:], off: [DepthNoise: Double] = [:]
    for model in DepthNoise.allCases {
        var noise = Seeded(rng.next())
        // The app's path: the sensor's pixels (optional edge ramp, holes at steps, then noise),
        // brought down to the 48 x 36 grid by PhotoKeyDepthMap.downsampled, then the check.
        let sensor = model.corrupt(raw, width: camera.depthWidth, height: camera.depthHeight, &noise)
        let grid = PhotoKeyDepthMap.downsampled(fromWidth: camera.depthWidth, height: camera.depthHeight) { x, y in sensor[y * camera.depthWidth + x] }
        let reading = check.read(grid)
        verdicts[model] = reading.verdict
        off[model] = reading.offSurface
    }
    var features: [PhotoKeyPreparation: PhotoKeyFeature] = [:]
    for extractor in extractors { features[extractor.preparation] = try? extractor.feature(for: image) }
    if let exportDirectory, let tag = exportTag {
        let name = String(format: "%05d", exportCount)
        camera.save(image, to: exportDirectory.appendingPathComponent("frames/\(name).jpg"))
        let vision = features[.standard].map { f in f.values.withUnsafeBufferPointer { Data(buffer: $0).base64EncodedString() } } ?? ""
        let boxes = PhotoKeySubject.boxes(VNImageRequestHandler(cgImage: image, options: [:]))
        let line: [String: Any] = ["id": name, "set": tag.set, "owner": tag.owner, "room": tag.room, "attempt": tag.attempt, "frame": exportFrame, "person": tag.person,
                                   "lighting": tag.lighting, "depth": Dictionary(uniqueKeysWithValues: verdicts.map { ($0.key.rawValue, $0.value.rawValue) }),
                                   "off": Dictionary(uniqueKeysWithValues: off.map { ($0.key.rawValue, $0.value) }), "vision": vision,
                                   "visionRevision": features[.standard]?.revision ?? -1,
                                   "fgBox": boxes.foreground ?? NSNull(), "salBox": boxes.saliency ?? NSNull()]
        if let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) { exportHandle?.write(data + Data("\n".utf8)) }
        exportCount += 1
        exportFrame += 1
    }
    return Frame(features: features, depth: verdicts, offSurface: off)
}

func attempt(room: Room, thing: Thing?, spot: Spot, lighting: Lighting, pose: (inout Seeded, Double) -> Pose, seed: UInt64, owner: Int,
             night: Bool = false, sample: String? = nil, set: String) -> Attempt {
    beginExport(set, owner: owner, room: room.index, lighting: lighting.rawValue, person: things[owner].isPerson)
    var rng = Seeded(seed)
    let (scene, target, size) = Stage.room(room, thing: thing, at: spot, lighting: lighting, &rng, sizeOf: things[owner])
    var poseRng = Seeded(seed ^ 0xA5A5)
    let pose = pose(&poseRng, size)
    var frames: [Frame] = []
    for k in 0..<Protocol.framesPerAttempt {
        let node = pose.jittered(&rng).cameraNode(target: target)
        scene.rootNode.addChildNode(node)
        frames.append(frame(scene, node, &rng, night: night, sample: k == 0 ? sample : nil))
        node.removeFromParentNode()
    }
    return Attempt(thing: owner, room: room.index, frames: frames)
}

func replicaAttempt(_ kind: Stage.Replica, photo: CGImage, owner: Int, seed: UInt64, holding: Stage.Holding = .filling, sample: String?, set: String) -> Attempt {
    var rng = Seeded(seed)
    let room = rooms[(roomOf(owner) + 3) % rooms.count]
    let lighting: Lighting = rng.pick([.evening, .overhead, .night])
    beginExport(set, owner: owner, room: room.index, lighting: lighting.rawValue, person: things[owner].isPerson)
    let (scene, _, cameraFor) = Stage.replica(kind, photo: photo, room: room, lighting: lighting, holding: holding, &rng)
    var frames: [Frame] = []
    for k in 0..<Protocol.framesPerAttempt {
        let node = cameraFor(&rng)
        scene.rootNode.addChildNode(node)
        frames.append(frame(scene, node, &rng, sample: k == 0 ? sample : nil))
        node.removeFromParentNode()
    }
    return Attempt(thing: owner, room: room.index, frames: frames)
}

// MARK: Run the protocol

let started = Date()
/// Templates per preparation, made straight from the pairing views so every preparation is compared
/// on the same things. What PhotoKeyEnrolment says of the standard preparation is counted apart.
var templatesBy: [PhotoKeyPreparation: [PhotoKeyTemplate?]] = [:]
var templates: [PhotoKeyTemplate?] { templatesBy[measured] ?? [] }
var enrolmentSpreads: [PhotoKeyPreparation: [Float]] = [:]
var enrolmentRefusals: [String: Int] = [:]
var genuine: [Attempt] = [], night: [Attempt] = [], wide: [Attempt] = [], lookalike: [Attempt] = [], empty: [Attempt] = [], moved: [Attempt] = []
var screen: [Attempt] = [], printed: [Attempt] = [], screenRoom: [Attempt] = [], printedRoom: [Attempt] = [], folded: [Attempt] = []
if let samplesDirectory { try? FileManager.default.createDirectory(at: samplesDirectory, withIntermediateDirectories: true) }
if let exportDirectory {
    try FileManager.default.createDirectory(at: exportDirectory.appendingPathComponent("frames"), withIntermediateDirectories: true)
    let index = exportDirectory.appendingPathComponent("frames.jsonl")
    FileManager.default.createFile(atPath: index.path, contents: nil)
    exportHandle = try FileHandle(forWritingTo: index)
}

for thing in things {
    if thing.index < firstThing { for p in PhotoKeyPreparation.all { templatesBy[p, default: []].append(nil) }; continue }
    let room = rooms[roomOf(thing.index)], spot = Spot(index: thing.index)
    let base = UInt64(thing.index) << 20
    // Pairing: 3 angles in daylight, one frame each, as the app takes them.
    var rng = Seeded(base | 1)
    let (scene, target, size) = Stage.room(room, thing: thing, at: spot, lighting: .daylight, &rng)
    let distance = Protocol.distance(size: size, fill: 0.45)
    var pairing: [Frame] = []
    beginExport("pair", owner: thing.index, room: room.index, lighting: Lighting.daylight.rawValue, person: thing.isPerson)
    for (k, azimuth) in Protocol.enrolAzimuths.enumerated() {
        let node = Pose(azimuth: azimuth, elevation: Protocol.enrolElevation, distance: distance, roll: 0).cameraNode(target: target)
        scene.rootNode.addChildNode(node)
        pairing.append(frame(scene, node, &rng, sample: thing.index < 4 ? "t\(thing.index)-pair-\(k)" : nil))
        node.removeFromParentNode()
    }
    for preparation in PhotoKeyPreparation.all {
        let views = pairing.compactMap { $0.features[preparation] }
        let template = views.count == pairing.count ? PhotoKeyTemplate(views: views) : nil
        templatesBy[preparation, default: []].append(template)
        for i in views.indices { for j in views.indices where j > i { if let d = views[i].distance(to: views[j]) { enrolmentSpreads[preparation, default: []].append(d) } } }
    }
    // Export only: the same 3 pairing views in evening, overhead and night light, for multi-light pairing,
    // and a daylight sweep (5 angles at 2 heights, the framing varying a little), for sweep pairing.
    if exportDirectory != nil {
        var sweepRng = Seeded(base | 3)
        let (sweepScene, sweepTarget, _) = Stage.room(room, thing: thing, at: spot, lighting: .daylight, &sweepRng)
        beginExport("pair-sweep", owner: thing.index, room: room.index, lighting: Lighting.daylight.rawValue, person: thing.isPerson)
        for elevation in [14.0, 30.0] {
            for azimuth in [-20.0, -10, 0, 10, 20] {
                let sweepDistance = Protocol.distance(size: size, fill: sweepRng.range(0.38, 0.52))
                let node = Pose(azimuth: azimuth, elevation: elevation, distance: sweepDistance, roll: 0).cameraNode(target: sweepTarget)
                sweepScene.rootNode.addChildNode(node)
                _ = frame(sweepScene, node, &sweepRng)
                node.removeFromParentNode()
            }
        }
        // Night too (export only): pairing in the dim lamp light that genuine night attempts use.
        for lighting in [Lighting.evening, .overhead, .night] {
            var lightRng = Seeded(base | 2 | UInt64(lighting == .evening ? 0x10 : lighting == .overhead ? 0x20 : 0x30))
            let (lightScene, lightTarget, _) = Stage.room(room, thing: thing, at: spot, lighting: lighting, &lightRng)
            beginExport("pair-\(lighting.rawValue)", owner: thing.index, room: room.index, lighting: lighting.rawValue, person: thing.isPerson)
            for azimuth in Protocol.enrolAzimuths {
                let node = Pose(azimuth: azimuth, elevation: Protocol.enrolElevation, distance: distance, roll: 0).cameraNode(target: lightTarget)
                lightScene.rootNode.addChildNode(node)
                _ = frame(lightScene, node, &lightRng)
                node.removeFromParentNode()
            }
        }
    }
    let captures = pairing.compactMap { f in f.features[PhotoKeyPreparation.standard].map { PhotoKeyCapture(feature: $0, depth: f.depth[.lidar] ?? .unreadable) } }
    if case let .failure(refusal) = PhotoKeyEnrolment.template(from: captures, policy: .standard, support: .lidar) {
        enrolmentRefusals["\(refusal)", default: 0] += 1
    }

    for (k, lighting) in Protocol.genuineLightings.enumerated() {
        genuine.append(attempt(room: room, thing: thing, spot: spot, lighting: lighting, pose: Protocol.genuinePose,
                               seed: base | UInt64(200 + k), owner: thing.index, sample: thing.index < 4 && k < 3 ? "t\(thing.index)-genuine-\(lighting.rawValue)" : nil, set: "genuine"))
    }
    for k in 0..<Protocol.nightAttempts {
        night.append(attempt(room: room, thing: thing, spot: spot, lighting: .night, pose: Protocol.genuinePose,
                             seed: base | UInt64(310 + k), owner: thing.index, night: true, sample: thing.index < 4 && k == 0 ? "t\(thing.index)-night" : nil, set: "night"))
    }
    for k in 0..<Protocol.wideAttempts {
        wide.append(attempt(room: room, thing: thing, spot: spot, lighting: Protocol.genuineLightings[k], pose: Protocol.widePose,
                            seed: base | UInt64(320 + k), owner: thing.index, sample: thing.index < 4 && k == 0 ? "t\(thing.index)-wide" : nil, set: "wide"))
    }
    for k in 0..<Protocol.lookalikeAttempts {
        lookalike.append(attempt(room: room, thing: thing.lookalike(), spot: spot, lighting: Protocol.genuineLightings[k], pose: Protocol.genuinePose,
                                 seed: base | UInt64(410 + k), owner: thing.index, sample: thing.index < 4 && k == 0 ? "t\(thing.index)-lookalike" : nil, set: "lookalike"))
    }
    // People only, export only: someone else wearing the same clothes, on the same spot. (For a
    // person, the "lookalike" set above is the same person in other clothes: a genuine attempt.)
    if thing.isPerson && exportDirectory != nil {
        for k in 0..<Protocol.lookalikeAttempts {
            _ = attempt(room: room, thing: thing.otherPersonSameClothes(), spot: spot, lighting: Protocol.genuineLightings[k], pose: Protocol.genuinePose,
                        seed: base | UInt64(450 + k), owner: thing.index, set: "other-person-same-clothes")
        }
    }
    for k in 0..<Protocol.emptyAttempts {
        empty.append(attempt(room: room, thing: nil, spot: spot, lighting: Protocol.genuineLightings[k], pose: Protocol.genuinePose,
                             seed: base | UInt64(510 + k), owner: thing.index, sample: thing.index < 4 && k == 0 ? "t\(thing.index)-empty" : nil, set: "empty"))
    }
    for k in 0..<Protocol.movedAttempts {
        let elsewhere = rooms[(roomOf(thing.index) + 1 + k) % rooms.count]
        moved.append(attempt(room: elsewhere, thing: thing, spot: Spot(index: thing.index + 1000 + k), lighting: Protocol.genuineLightings[k],
                             pose: Protocol.genuinePose, seed: base | UInt64(610 + k), owner: thing.index,
                             sample: thing.index < 4 && k == 0 ? "t\(thing.index)-moved" : nil, set: "moved"))
    }
    // The photo in the camera roll: taken earlier, in good light, from an easy angle.
    for k in 0..<Protocol.replicaAttempts {
        var photoRng = Seeded(base | UInt64(700 + k))
        let (photoScene, photoTarget, photoSize) = Stage.room(room, thing: thing, at: spot, lighting: .daylight, &photoRng)
        let photoNode = Protocol.genuinePose(&photoRng, size: photoSize).cameraNode(target: photoTarget)
        photoScene.rootNode.addChildNode(photoNode)
        let photo = autoreleasepool { camera.spoil(camera.render(photoScene, from: photoNode), &photoRng) }
        screen.append(replicaAttempt(.screen, photo: photo, owner: thing.index, seed: base | UInt64(720 + k), sample: thing.index < 4 && k == 0 ? "t\(thing.index)-screen" : nil, set: "screen"))
        printed.append(replicaAttempt(.print, photo: photo, owner: thing.index, seed: base | UInt64(740 + k), sample: thing.index < 4 && k == 0 ? "t\(thing.index)-print" : nil, set: "print"))
        screenRoom.append(replicaAttempt(.screen, photo: photo, owner: thing.index, seed: base | UInt64(760 + k), holding: .roomRound,
                                         sample: thing.index < 4 && k == 0 ? "t\(thing.index)-laptop" : nil, set: "laptop"))
        printedRoom.append(replicaAttempt(.print, photo: photo, owner: thing.index, seed: base | UInt64(780 + k), holding: .roomRound,
                                          sample: thing.index < 4 && k == 0 ? "t\(thing.index)-print-in-hand" : nil, set: "print-in-hand"))
        folded.append(replicaAttempt(.print, photo: photo, owner: thing.index, seed: base | UInt64(800 + k), holding: .folded,
                                     sample: thing.index < 4 && k == 0 ? "t\(thing.index)-print-folded" : nil, set: "print-folded"))
    }
    FileHandle.standardError.write("thing \(thing.index + 1)/\(things.count) \(Int(Date().timeIntervalSince(started)))s\n".data(using: .utf8)!)
}

// MARK: Measure

/// Each class pairs attempts with the template they're tried against.
struct Trial { let template: PhotoKeyTemplate; let attempt: Attempt }

/// Which things a table covers: all of them, or half, for the held-out check.
var include: (Int) -> Bool = { _ in true }

func trials(_ attempts: [Attempt]) -> [Trial] { attempts.compactMap { a in include(a.thing) ? templates[a.thing].map { Trial(template: $0, attempt: a) } : nil } }

/// The impostor classes for the preparation being measured.
func impostorClasses() -> [(String, [Trial])] {
    var sameRoom: [Trial] = [], otherRoom: [Trial] = []
    for (index, template) in templates.enumerated() where include(index) {
        guard let template else { continue }
        for a in genuine where a.thing != index && include(a.thing) {
            if roomOf(a.thing) == roomOf(index) { sameRoom.append(Trial(template: template, attempt: a)) } else { otherRoom.append(Trial(template: template, attempt: a)) }
        }
    }
    return [("other thing, other room", otherRoom), ("other thing, same room", sameRoom),
            ("same spot, thing removed", trials(empty)), ("other one like it, same spot", trials(lookalike)),
            ("same thing, moved to another room", trials(moved)), ("photo on a screen", trials(screen)), ("printed photo", trials(printed)),
            ("laptop screen, room round it", trials(screenRoom)), ("print in a hand, room round it", trials(printedRoom)),
            ("print folded like a card", trials(folded))]
}
/// Genuine attempts that are reported as extra false-reject rows, not used to choose the threshold.
let extraGenuine: [(String, [Attempt])] = [("night (genuine)", night), ("wide angle (genuine)", wide)]

func frameDistances(_ trials: [Trial]) -> [Float?] { trials.flatMap { t in t.attempt.frames.map { f in f.feature.flatMap { t.template.distance(to: $0) } } } }

func singleFrameRates() -> [PhotoKeyMeasurement.Rates] {
    PhotoKeyMeasurement.rates(genuine: frameDistances(trials(genuine)),
                              impostors: Dictionary(uniqueKeysWithValues: impostorClasses().map { ($0.0, frameDistances($0.1)) }
                                                    + extraGenuine.map { ($0.0, frameDistances(trials($0.1))) }),
                              thresholds: Protocol.thresholds)
}

// Every preparation, single frames, at its own loosest threshold within the ceilings.
struct Comparison: Codable { let preparation: String; let threshold: Float?; let falseReject: Double?; let nightFalseReject: Double?; let wideFalseReject: Double?; let falseAccept: [String: Double]; let pairingSpreadMedian: Float }
var comparisons: [Comparison] = []
for preparation in PhotoKeyPreparation.all {
    measured = preparation
    let rates = singleFrameRates()
    let best = PhotoKeyMeasurement.loosestThreshold(rates, maxFalseAccept: Protocol.ceilings)
    let spreads = (enrolmentSpreads[preparation] ?? []).sorted()
    comparisons.append(Comparison(preparation: preparation.name, threshold: best?.threshold, falseReject: best?.falseReject,
                                  nightFalseReject: best.flatMap { $0.falseAccept["night (genuine)"].map { 1 - $0 } },
                                  wideFalseReject: best.flatMap { $0.falseAccept["wide angle (genuine)"].map { 1 - $0 } },
                                  falseAccept: best?.falseAccept.filter { !$0.key.contains("genuine") } ?? [:],
                                  pairingSpreadMedian: spreads.isEmpty ? .nan : spreads[spreads.count / 2]))
}
measured = .standard
let classes = impostorClasses()
let genuineAttempts = trials(genuine)
let singleFrame = singleFrameRates()
let chosen = PhotoKeyMeasurement.loosestThreshold(singleFrame, maxFalseAccept: Protocol.ceilings)

/// A whole attempt through PhotoKeyAttempt, with depth from a noise model, or with depth taken as
/// solid (`nil`), which is what a phone without depth would have to do.
func accepted(_ trial: Trial, threshold: Float, depth: DepthNoise?) -> Bool {
    var policy = PhotoKeyPolicy.standard
    policy.threshold = threshold
    var run = PhotoKeyAttempt(policy: policy, support: depth?.support ?? .lidar, template: trial.template)
    for f in trial.attempt.frames {
        let feature = f.feature ?? PhotoKeyFeature(revision: -1, values: [])
        run.add(feature, depth: depth.map { f.depth[$0] ?? .unreadable } ?? .solid)
    }
    return run.decision == .match
}

func attemptCount(_ trials: [Trial], threshold: Float, depth: DepthNoise?) -> Int {
    trials.filter { accepted($0, threshold: threshold, depth: depth) }.count
}
/// No trials is reported as a refusal of everything (1) for genuine rows and never as a zero for
/// impostor rows: the caller checks counts.
func attemptRate(_ trials: [Trial], threshold: Float, depth: DepthNoise?) -> Double {
    trials.isEmpty ? .nan : Double(attemptCount(trials, threshold: threshold, depth: depth)) / Double(trials.count)
}

let policyThreshold = PhotoKeyPolicy.standard.threshold
let attemptThresholds: [Float] = Array(Set([policyThreshold, chosen?.threshold ?? policyThreshold].map { $0 } + [-0.04, 0.04].map { policyThreshold + $0 })).sorted()
struct AttemptRow: Codable { let threshold: Float; let depth: String; let falseReject: Double; let extraFalseReject: [String: Double]; let falseAccept: [String: Double]
    /// The one-sided 95% upper bound on each false-accept rate (PhotoKeyMeasurement.upperBound95).
    let falseAcceptUpper95: [String: Double]; let attempts: [String: Int] }
var attemptRows: [AttemptRow] = []
for threshold in attemptThresholds {
    for depth in [DepthNoise.lidar, .dual, .lidarRamp, .dualRamp, nil] as [DepthNoise?] {
        attemptRows.append(AttemptRow(threshold: threshold, depth: depth?.rawValue ?? "none (depth skipped)",
                                      falseReject: 1 - attemptRate(genuineAttempts, threshold: threshold, depth: depth),
                                      extraFalseReject: Dictionary(uniqueKeysWithValues: extraGenuine.map { ($0.0, 1 - attemptRate(trials($0.1), threshold: threshold, depth: depth)) }),
                                      falseAccept: Dictionary(uniqueKeysWithValues: classes.map { ($0.0, attemptRate($0.1, threshold: threshold, depth: depth)) }),
                                      falseAcceptUpper95: Dictionary(uniqueKeysWithValues: classes.map { ($0.0, PhotoKeyMeasurement.upperBound95(count: attemptCount($0.1, threshold: threshold, depth: depth), trials: $0.1.count) ?? 1) }),
                                      attempts: Dictionary(uniqueKeysWithValues: classes.map { ($0.0, $0.1.count) })))
    }
}

// Held out: choose the threshold on one half of the things, then report on the other half, which
// played no part in choosing it. Thing i is in room i % 6, so the halves are things 0-5, 12-17 and
// 6-11, 18-23: each half has 2 things in every room.
include = { ($0 / Protocol.roomCount) % 2 == 0 }
let tuningChosen = PhotoKeyMeasurement.loosestThreshold(singleFrameRates(), maxFalseAccept: Protocol.ceilings)
include = { ($0 / Protocol.roomCount) % 2 == 1 }
struct HeldOut: Codable { let tunedThreshold: Float?; let singleFrame: PhotoKeyMeasurement.Rates?; let attempt: AttemptRow? }
let heldOut: HeldOut = {
    guard let t = tuningChosen?.threshold else { return HeldOut(tunedThreshold: nil, singleFrame: nil, attempt: nil) }
    let single = PhotoKeyMeasurement.rates(genuine: frameDistances(trials(genuine)),
                                           impostors: Dictionary(uniqueKeysWithValues: impostorClasses().map { ($0.0, frameDistances($0.1)) }), thresholds: [t]).first
    let held = impostorClasses()
    let row = AttemptRow(threshold: t, depth: DepthNoise.lidar.rawValue, falseReject: 1 - attemptRate(trials(genuine), threshold: t, depth: .lidar),
                         extraFalseReject: Dictionary(uniqueKeysWithValues: extraGenuine.map { ($0.0, 1 - attemptRate(trials($0.1), threshold: t, depth: .lidar)) }),
                         falseAccept: Dictionary(uniqueKeysWithValues: held.map { ($0.0, attemptRate($0.1, threshold: t, depth: .lidar)) }),
                         falseAcceptUpper95: Dictionary(uniqueKeysWithValues: held.map { ($0.0, PhotoKeyMeasurement.upperBound95(count: attemptCount($0.1, threshold: t, depth: .lidar), trials: $0.1.count) ?? 1) }),
                         attempts: Dictionary(uniqueKeysWithValues: held.map { ($0.0, $0.1.count) }))
    return HeldOut(tunedThreshold: t, singleFrame: single, attempt: row)
}()
include = { _ in true }

// The depth check alone, per frame.
struct DepthRow: Codable { let model: String; let genuineSolid: Double; let nightSolid: Double; let wideSolid: Double; let screenFlat: Double; let printFlat: Double; let screenUnreadable: Double; let printUnreadable: Double
    let laptopFlat: Double; let handPrintFlat: Double; let foldedFlat: Double }
func share(_ attempts: [Attempt], _ model: DepthNoise, _ verdict: PhotoKeyDepthVerdict) -> Double {
    let frames = attempts.flatMap(\.frames)
    return frames.isEmpty ? 0 : Double(frames.filter { $0.depth[model] == verdict }.count) / Double(frames.count)
}
let depthRows = DepthNoise.allCases.map { m in
    DepthRow(model: m.rawValue, genuineSolid: share(genuine, m, .solid), nightSolid: share(night, m, .solid), wideSolid: share(wide, m, .solid),
             screenFlat: share(screen, m, .flat), printFlat: share(printed, m, .flat), screenUnreadable: share(screen, m, .unreadable), printUnreadable: share(printed, m, .unreadable),
             laptopFlat: share(screenRoom, m, .flat), handPrintFlat: share(printedRoom, m, .flat), foldedFlat: share(folded, m, .flat))
}

/// How far off the largest smooth surface each class's frames sit (LiDAR model), which is what
/// PhotoKeyDepthCheck.minOffSurfaceShare is chosen from.
struct OffSurfaceRow: Codable { let name: String; let frames: Int; let p01: Double; let p05: Double; let median: Double; let p95: Double; let p99: Double }
func offSurfaceRow(_ name: String, _ attempts: [Attempt]) -> OffSurfaceRow {
    let v = attempts.flatMap(\.frames).compactMap { $0.offSurface[.lidar] }.sorted()
    func q(_ p: Double) -> Double { v.isEmpty ? .nan : v[min(v.count - 1, Int(Double(v.count - 1) * p))] }
    return OffSurfaceRow(name: name, frames: v.count, p01: q(0.01), p05: q(0.05), median: q(0.5), p95: q(0.95), p99: q(0.99))
}
let offSurfaceRows = [("genuine", genuine), ("night (genuine)", night), ("wide angle (genuine)", wide), ("photo on a screen", screen), ("printed photo", printed),
                      ("laptop screen, room round it", screenRoom), ("print in a hand, room round it", printedRoom), ("print folded like a card", folded)].map { offSurfaceRow($0.0, $0.1) }

struct Summary: Codable { let name: String; let count: Int; let min: Float; let p05: Float; let median: Float; let p95: Float; let max: Float }
func summary(_ name: String, _ distances: [Float?]) -> Summary {
    let d = distances.compactMap { $0 }.sorted()
    func q(_ p: Double) -> Float { d.isEmpty ? .nan : d[min(d.count - 1, Int(Double(d.count - 1) * p))] }
    return Summary(name: name, count: d.count, min: d.first ?? .nan, p05: q(0.05), median: q(0.5), p95: q(0.95), max: d.last ?? .nan)
}
let summaries = [summary("genuine", frameDistances(genuineAttempts))] + extraGenuine.map { summary($0.0, frameDistances(trials($0.1))) }
    + classes.map { summary($0.0, frameDistances($0.1)) }

/// "0–5, 12–17": the things in one held-out half, as ranges.
func halfNames(_ half: Int) -> String {
    stride(from: half * Protocol.roomCount, to: thingCount, by: 2 * Protocol.roomCount)
        .map { "\($0)–\(min($0 + Protocol.roomCount, thingCount) - 1)" }.joined(separator: ", ")
}

// MARK: Report

struct Results: Codable {
    let generated: String
    let visionRevision: Int
    let preparation: String
    let things: Int
    let rooms: Int
    let enrolmentRefusals: [String: Int]
    let enrolmentSpread: Summary
    let frames: [String: Int]
    let comparisons: [Comparison]
    let distances: [Summary]
    let singleFrame: [PhotoKeyMeasurement.Rates]
    let ceilings: [String: Double]
    let chosenThreshold: Float?
    let policyThreshold: Float
    let attempts: [AttemptRow]
    let depthCheck: [DepthRow]
    let offSurface: [OffSurfaceRow]
    let minOffSurfaceShare: Double
    let heldOut: HeldOut
    let seconds: Int
}
let revision = templates.compactMap { $0?.views.first?.revision }.first ?? -1
let results = Results(generated: ISO8601DateFormatter().string(from: Date()), visionRevision: revision, preparation: measured.name,
                      things: thingCount, rooms: Protocol.roomCount, enrolmentRefusals: enrolmentRefusals,
                      enrolmentSpread: summary("pairing views", (enrolmentSpreads[measured] ?? []).map { Optional($0) }),
                      frames: Dictionary(uniqueKeysWithValues: [("genuine", genuineAttempts.count * Protocol.framesPerAttempt)]
                        + extraGenuine.map { ($0.0, $0.1.count * Protocol.framesPerAttempt) } + classes.map { ($0.0, $0.1.count * Protocol.framesPerAttempt) }),
                      comparisons: comparisons, distances: summaries, singleFrame: singleFrame, ceilings: Protocol.ceilings, chosenThreshold: chosen?.threshold,
                      policyThreshold: policyThreshold, attempts: attemptRows, depthCheck: depthRows, offSurface: offSurfaceRows,
                      minOffSurfaceShare: check.minOffSurfaceShare, heldOut: heldOut, seconds: Int(Date().timeIntervalSince(started)))

try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "none")
try encoder.encode(results).write(to: output.appendingPathComponent("results.json"))

func pct(_ v: Double?) -> String { guard let v, !v.isNaN else { return "–" }; return v == 0 ? "0" : String(format: v < 0.01 ? "%.2f%%" : "%.1f%%", v * 100) }
func f2(_ v: Float?) -> String { guard let v, !v.isNaN else { return "–" }; return String(format: "%.2f", v) }
let classNames = classes.map(\.0)
let extraNames = extraGenuine.map(\.0)
let policy = PhotoKeyPolicy.standard
var md = """
# Photo key: synthetic measurement

Generated by `scripts/photo-key-measure.sh` (Tools/PhotoKeyHarness). Don't edit by hand; rerun it.
The protocol and what these numbers can and can't say are in [docs/PHOTO-KEY.md](../../docs/PHOTO-KEY.md).

**Synthetic.** Every picture is a SceneKit render of a procedurally drawn room and thing, spoiled like
a phone photo (exposure, blur, noise, JPEG). Depth is ray-cast and given modelled sensor noise. These
numbers show how the method behaves; they aren't device evidence.

- Vision feature print revision \(revision). \(thingCount) things in \(Protocol.roomCount) rooms, each paired from 3 angles in daylight.
- The tables after the comparison are for the app's preparation, **\(measured.name)** (`PhotoKeyPreparation.standard`).
- `PhotoKeyEnrolment` with the standard policy refused \(enrolmentRefusals.isEmpty ? "none" : enrolmentRefusals.sorted { $0.key < $1.key }.map { "\($0.value) (\($0.key))" }.joined(separator: ", ")) of the \(thingCount) pairings.
- A live attempt is \(policy.framesPerAttempt) frames; a match needs \(policy.matchingFramesRequired) that both look right and read solid.
- Run time \(results.seconds) s.

## Preparations compared (single frames)

Each row uses its own loosest threshold that keeps \(Protocol.ceilings.sorted { $0.key < $1.key }.map { "\($0.key) at or under \(pct($0.value))" }.joined(separator: ", ")).

| Preparation | Threshold | False reject | Night | Wide angle | \(classNames.dropFirst(3).joined(separator: " | ")) | Pairing spread (median) |
|---|---:|---:|---:|---:|\(String(repeating: "---:|", count: classNames.count - 3))---:|

"""
for c in comparisons {
    md += "| \(c.preparation) | \(f2(c.threshold)) | \(pct(c.falseReject)) | \(pct(c.nightFalseReject)) | \(pct(c.wideFalseReject)) | "
        + classNames.dropFirst(3).map { pct(c.threshold == nil ? nil : c.falseAccept[$0] ?? 0) }.joined(separator: " | ") + " | \(f2(c.pairingSpreadMedian)) |\n"
}
md += "\n## Distances (single frames, \(measured.name))\n\n| Class | Frames | Min | 5% | Median | 95% | Max |\n|---|---:|---:|---:|---:|---:|---:|\n"
for s in summaries { md += "| \(s.name) | \(s.count) | \(f2(s.min)) | \(f2(s.p05)) | \(f2(s.median)) | \(f2(s.p95)) | \(f2(s.max)) |\n" }
md += "\nPairing views of one thing sit \(f2(results.enrolmentSpread.min))–\(f2(results.enrolmentSpread.max)) apart (median \(f2(results.enrolmentSpread.median))).\n"
md += "\n## Single frames: false reject and false accept by threshold\n\nA frame is accepted when its distance to the nearest paired view is at or below the threshold. No depth check here.\n\n"
md += "| Threshold | False reject | " + extraNames.joined(separator: " | ") + " | " + classNames.joined(separator: " | ") + " |\n|" + String(repeating: "---:|", count: classNames.count + extraNames.count + 2) + "\n"
for r in singleFrame where Int((r.threshold * 100).rounded()) % 4 == 2 || r.threshold == policyThreshold || r.threshold == chosen?.threshold {
    md += "| \(f2(r.threshold))\(r.threshold == policyThreshold ? " (policy)" : "") | \(pct(r.falseReject)) | "
        + extraNames.map { pct(r.falseAccept[$0].map { 1 - $0 }) }.joined(separator: " | ") + " | "
        + classNames.map { pct(r.falseAccept[$0] ?? 0) }.joined(separator: " | ") + " |\n"
}
md += "\nFor \(measured.name), the loosest threshold within the ceilings is **\(f2(chosen?.threshold))**. `PhotoKeyPolicy.standard.threshold` is \(f2(policyThreshold)).\n"
md += "\n## Live attempts: the whole decision\n\nEach attempt is \(policy.framesPerAttempt) frames through `PhotoKeyAttempt`, with the depth check under each noise model, and with depth skipped to show what a phone without depth would face.\n\n"
md += "Each false accept is followed by its one-sided 95% upper bound in brackets: a 0 over a few dozen attempts still allows a few per cent.\n\n"
md += "| Threshold | Depth | False reject | " + extraNames.joined(separator: " | ") + " | " + classNames.joined(separator: " | ") + " |\n|" + String(repeating: "---:|", count: classNames.count + extraNames.count + 3) + "\n"
func bounded(_ r: AttemptRow, _ name: String) -> String { "\(pct(r.falseAccept[name])) (≤\(pct(r.falseAcceptUpper95[name])))" }
for r in attemptRows {
    md += "| \(f2(r.threshold))\(r.threshold == policyThreshold ? " (policy)" : "") | \(r.depth) | \(pct(r.falseReject)) | "
        + extraNames.map { pct(r.extraFalseReject[$0]) }.joined(separator: " | ") + " | " + classNames.map { bounded(r, $0) }.joined(separator: " | ") + " |\n"
}
md += "\nAttempts per class: " + classNames.map { "\($0) \(attemptRows.first?.attempts[$0] ?? 0)" }.joined(separator: "; ") + ".\n"
md += "\n## Held out\n\nThe threshold chosen on half the things (\(halfNames(0)); same ceilings), then measured on the other half (\(halfNames(1))), which played no part in choosing it. Each half has \(thingCount / Protocol.roomCount / 2) things in every room. Live attempts, LiDAR model.\n\n"
if let row = heldOut.attempt {
    md += "Tuned threshold **\(f2(heldOut.tunedThreshold))**. Single-frame false reject on the held-out half \(pct(heldOut.singleFrame?.falseReject)).\n\n"
    md += "| False reject | " + extraNames.joined(separator: " | ") + " | " + classNames.joined(separator: " | ") + " |\n|" + String(repeating: "---:|", count: classNames.count + extraNames.count + 1) + "\n"
    md += "| \(pct(row.falseReject)) | " + extraNames.map { pct(row.extraFalseReject[$0]) }.joined(separator: " | ") + " | " + classNames.map { bounded(row, $0) }.joined(separator: " | ") + " |\n"
} else {
    md += "No threshold met the ceilings on the tuning half.\n"
}
md += "\n## Depth check alone, per frame\n\n`PhotoKeyDepthCheck.minOffSurfaceShare` is \(String(format: "%.2f", check.minOffSurfaceShare)).\n\n| Noise model | Genuine read solid | Night read solid | Wide angle read solid | Screen read flat | Print read flat | Laptop, room round it, read flat | Print in a hand, room round it, read flat | Folded print read flat | Screen unreadable | Print unreadable |\n|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|\n"
for r in depthRows { md += "| \(r.model) | \(pct(r.genuineSolid)) | \(pct(r.nightSolid)) | \(pct(r.wideSolid)) | \(pct(r.screenFlat)) | \(pct(r.printFlat)) | \(pct(r.laptopFlat)) | \(pct(r.handPrintFlat)) | \(pct(r.foldedFlat)) | \(pct(r.screenUnreadable)) | \(pct(r.printUnreadable)) |\n" }
md += "\nShare of the middle off the largest smooth surface, per frame (LiDAR model):\n\n| Class | Frames | 1% | 5% | Median | 95% | 99% |\n|---|---:|---:|---:|---:|---:|---:|\n"
func f2d(_ v: Double) -> String { v.isNaN ? "–" : String(format: "%.2f", v) }
for r in offSurfaceRows { md += "| \(r.name) | \(r.frames) | \(f2d(r.p01)) | \(f2d(r.p05)) | \(f2d(r.median)) | \(f2d(r.p95)) | \(f2d(r.p99)) |\n" }
md += "\nFrames per class: " + results.frames.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "; ") + ".\n"
try md.write(to: output.appendingPathComponent("RESULTS.md"), atomically: true, encoding: .utf8)
print(md)
