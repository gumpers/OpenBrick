import Foundation
import SceneKit
import AppKit
import CoreGraphics

// The fixed synthetic test set (docs/PHOTO-KEY.md, "Measurement"). Every room, thing and texture is
// drawn here from a seed, so the set is the same on every run and holds no photo of anyone or
// anything real.

/// SplitMix64: small, fast and the same everywhere.
struct Seeded {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func range(_ low: Double, _ high: Double) -> Double { low + (high - low) * unit() }
    mutating func int(_ count: Int) -> Int { Int(next() % UInt64(count)) }
    mutating func pick<T>(_ items: [T]) -> T { items[int(items.count)] }
}

enum Paint {
    static func colour(_ rng: inout Seeded, saturation: ClosedRange<Double> = 0.25...0.85, brightness: ClosedRange<Double> = 0.35...0.95) -> NSColor {
        NSColor(calibratedHue: rng.unit(), saturation: rng.range(saturation.lowerBound, saturation.upperBound),
                brightness: rng.range(brightness.lowerBound, brightness.upperBound), alpha: 1)
    }

    static func context(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    /// A surface pattern: stripes, dots, checks, speckle, bands with a printed label, or plain.
    static func pattern(_ rng: inout Seeded, size: Int = 256) -> CGImage {
        let c = context(size, size)
        let base = colour(&rng), ink = colour(&rng), third = colour(&rng)
        c.setFillColor(base.cgColor); c.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let s = CGFloat(size)
        switch rng.int(6) {
        case 0: // stripes
            let count = 3 + rng.int(10), vertical = rng.unit() < 0.5
            c.setFillColor(ink.cgColor)
            for k in 0..<count where k % 2 == 0 {
                let a = CGFloat(k) / CGFloat(count) * s, w = s / CGFloat(count)
                c.fill(vertical ? CGRect(x: a, y: 0, width: w, height: s) : CGRect(x: 0, y: a, width: s, height: w))
            }
        case 1: // dots
            let count = 6 + rng.int(30)
            for _ in 0..<count {
                c.setFillColor((rng.unit() < 0.5 ? ink : third).cgColor)
                let r = CGFloat(rng.range(6, 28))
                c.fillEllipse(in: CGRect(x: CGFloat(rng.unit()) * s, y: CGFloat(rng.unit()) * s, width: r, height: r))
            }
        case 2: // checks
            let n = 2 + rng.int(7), w = s / CGFloat(n)
            c.setFillColor(ink.cgColor)
            for i in 0..<n { for j in 0..<n where (i + j) % 2 == 0 { c.fill(CGRect(x: CGFloat(i) * w, y: CGFloat(j) * w, width: w, height: w)) } }
        case 3: // speckle, like stone or terrazzo
            for _ in 0..<600 {
                c.setFillColor((rng.unit() < 0.6 ? ink : third).withAlphaComponent(rng.range(0.3, 0.9)).cgColor)
                let r = CGFloat(rng.range(1, 6))
                c.fill(CGRect(x: CGFloat(rng.unit()) * s, y: CGFloat(rng.unit()) * s, width: r, height: r))
            }
        case 4: // a band and a printed label
            c.setFillColor(ink.cgColor); c.fill(CGRect(x: 0, y: s * 0.35, width: s, height: s * 0.3))
            let words = ["tea", "rice", "oats", "salt", "flour", "jam", "honey", "coffee", "lentils", "basil"]
            let text = NSAttributedString(string: rng.pick(words) + " " + String(rng.int(90) + 10),
                                          attributes: [.font: NSFont.boldSystemFont(ofSize: CGFloat(rng.range(28, 44))), .foregroundColor: third])
            let line = CTLineCreateWithAttributedString(text)
            c.textPosition = CGPoint(x: s * 0.08, y: s * 0.44)
            CTLineDraw(line, c)
        default: // plain, with a faint grain
            for _ in 0..<200 {
                c.setFillColor(ink.withAlphaComponent(0.08).cgColor)
                c.fill(CGRect(x: CGFloat(rng.unit()) * s, y: CGFloat(rng.unit()) * s, width: 3, height: 3))
            }
        }
        return c.makeImage()!
    }

    /// Wood boards for floors and tables.
    static func wood(_ rng: inout Seeded) -> CGImage {
        let size = 256, c = context(size, size)
        let hue = rng.range(0.05, 0.11), bright = rng.range(0.35, 0.75)
        for k in 0..<8 {
            c.setFillColor(NSColor(calibratedHue: hue, saturation: rng.range(0.35, 0.6), brightness: bright + rng.range(-0.08, 0.08), alpha: 1).cgColor)
            c.fill(CGRect(x: 0, y: k * 32, width: size, height: 32))
            c.setFillColor(NSColor(calibratedWhite: 0, alpha: 0.25).cgColor)
            c.fill(CGRect(x: 0, y: k * 32, width: size, height: 1))
        }
        return c.makeImage()!
    }
}

/// A room: walls, floor, a table, and a few things around that aren't the key.
struct Room {
    let index: Int
    let wall: NSColor
    let wallPattern: CGImage?
    let floor: CGImage
    let table: CGImage
    let clutterSeeds: [UInt64]

    init(index: Int) {
        var rng = Seeded(UInt64(1000 + index))
        self.index = index
        wall = Paint.colour(&rng, saturation: 0.05...0.35, brightness: 0.6...0.95)
        wallPattern = rng.unit() < 0.4 ? Paint.pattern(&rng) : nil
        floor = Paint.wood(&rng)
        table = Paint.wood(&rng)
        clutterSeeds = (0..<4).map { _ in rng.next() }
    }

    /// The table top is at y = 0.75, its centre at the origin.
    func build(into root: SCNNode) {
        let floorNode = SCNNode(geometry: SCNBox(width: 6, height: 0.02, length: 6, chamferRadius: 0))
        floorNode.position = SCNVector3(0, -0.01, 0)
        floorNode.geometry?.firstMaterial?.diffuse.contents = floor
        floorNode.geometry?.firstMaterial?.diffuse.contentsTransform = SCNMatrix4MakeScale(4, 4, 1)
        floorNode.geometry?.firstMaterial?.diffuse.wrapS = .repeat; floorNode.geometry?.firstMaterial?.diffuse.wrapT = .repeat
        root.addChildNode(floorNode)
        for (position, angle) in [(SCNVector3(0, 1.4, -1.2), 0.0), (SCNVector3(-2.0, 1.4, 0), Double.pi / 2)] {
            let wallNode = SCNNode(geometry: SCNBox(width: 6, height: 2.8, length: 0.04, chamferRadius: 0))
            wallNode.position = position
            wallNode.eulerAngles.y = CGFloat(angle)
            let material = wallNode.geometry!.firstMaterial!
            if let wallPattern { material.diffuse.contents = wallPattern; material.diffuse.contentsTransform = SCNMatrix4MakeScale(6, 3, 1)
                material.diffuse.wrapS = .repeat; material.diffuse.wrapT = .repeat; material.multiply.contents = wall
            } else { material.diffuse.contents = wall }
            root.addChildNode(wallNode)
        }
        let top = SCNNode(geometry: SCNBox(width: 1.6, height: 0.04, length: 0.9, chamferRadius: 0.005))
        top.position = SCNVector3(0, 0.73, -0.3)
        top.geometry?.firstMaterial?.diffuse.contents = table
        root.addChildNode(top)
        for (k, x) in [-0.75, 0.75].enumerated() {
            for z in [-0.7, 0.1] {
                let leg = SCNNode(geometry: SCNBox(width: 0.05, height: 0.71, length: 0.05, chamferRadius: 0))
                leg.position = SCNVector3(x, 0.355, z)
                leg.geometry?.firstMaterial?.diffuse.contents = table
                _ = k
                root.addChildNode(leg)
            }
        }
        // Background things: a frame on the wall, a shelf with books, a box, a chair-like block.
        for (k, seed) in clutterSeeds.enumerated() {
            var rng = Seeded(seed)
            let node: SCNNode
            switch k {
            case 0:
                node = SCNNode(geometry: SCNBox(width: CGFloat(rng.range(0.4, 0.8)), height: CGFloat(rng.range(0.3, 0.6)), length: 0.03, chamferRadius: 0))
                node.geometry?.firstMaterial?.diffuse.contents = Paint.pattern(&rng)
                node.position = SCNVector3(rng.range(-1.2, 1.2), rng.range(1.4, 1.8), -1.17)
            case 1:
                node = SCNNode()
                for b in 0..<6 {
                    let book = SCNNode(geometry: SCNBox(width: 0.05, height: CGFloat(rng.range(0.18, 0.28)), length: 0.18, chamferRadius: 0.003))
                    book.geometry?.firstMaterial?.diffuse.contents = Paint.colour(&rng)
                    book.position = SCNVector3(Double(b) * 0.055, 0.1, 0)
                    node.addChildNode(book)
                }
                node.position = SCNVector3(rng.range(-1.6, -1.0), 1.0, -1.05)
            case 2:
                node = SCNNode(geometry: SCNBox(width: CGFloat(rng.range(0.3, 0.6)), height: CGFloat(rng.range(0.3, 0.5)), length: 0.4, chamferRadius: 0.01))
                node.geometry?.firstMaterial?.diffuse.contents = Paint.pattern(&rng)
                node.position = SCNVector3(rng.range(1.0, 1.6), 0.2, -0.9)
            default:
                node = SCNNode(geometry: SCNCylinder(radius: 0.18, height: 0.45))
                node.geometry?.firstMaterial?.diffuse.contents = Paint.colour(&rng)
                node.position = SCNVector3(rng.range(-1.6, -1.1), 0.225, rng.range(-0.6, 0.3))
            }
            root.addChildNode(node)
        }
    }
}

/// A thing that could be a key: built from a kit of parts, with its own surface.
struct Thing {
    enum Kind: Int, CaseIterable { case mug, vase, lamp, plant, books, kettle, bottle, clock, sculpture, tin, figurine, candles }
    let index: Int
    let kind: Kind
    /// For a person, `shapeSeed` is who they are (build, skin, face, hair) and `surfaceSeed` is
    /// what they're wearing.
    let isPerson: Bool
    let shapeSeed: UInt64
    let surfaceSeed: UInt64

    init(index: Int) {
        self.index = index
        kind = Kind(rawValue: index % Kind.allCases.count)!
        isPerson = false
        shapeSeed = UInt64(2000 + index)
        surfaceSeed = UInt64(3000 + index)
    }

    /// A person as the key: a procedural mannequin (upper body, head with simple face features,
    /// hair, clothes). Not a face model: it stands for "a person, here", nothing more.
    init(personIndex index: Int) {
        self.index = index
        kind = .figurine
        isPerson = true
        shapeSeed = UInt64(5000 + index)
        surfaceSeed = UInt64(6000 + index)
    }

    /// Same shape, another surface and colour. For a thing, the "other one like it"; for a person,
    /// the same person in other clothes.
    func lookalike() -> Thing { Thing(kind: kind, index: index, isPerson: isPerson, shapeSeed: shapeSeed, surfaceSeed: surfaceSeed &+ 77_777) }

    /// For a person: someone else wearing the same clothes.
    func otherPersonSameClothes() -> Thing { Thing(kind: kind, index: index, isPerson: true, shapeSeed: shapeSeed &+ 99_991, surfaceSeed: surfaceSeed) }

    private init(kind: Kind, index: Int, isPerson: Bool, shapeSeed: UInt64, surfaceSeed: UInt64) {
        self.kind = kind; self.index = index; self.isPerson = isPerson; self.shapeSeed = shapeSeed; self.surfaceSeed = surfaceSeed
    }

    /// The upper body of a person, waist at y = 0, facing +z (the camera) give or take.
    func personNode() -> SCNNode {
        var who = Seeded(shapeSeed), wear = Seeded(surfaceSeed)
        let root = SCNNode()
        func material(_ contents: Any, rough: Double = 0.8) -> SCNMaterial {
            let m = SCNMaterial(); m.diffuse.contents = contents; m.roughness.contents = rough; m.lightingModel = .physicallyBased; return m
        }
        func add(_ geometry: SCNGeometry, _ m: SCNMaterial, at p: SCNVector3, scale: SCNVector3 = SCNVector3(1, 1, 1), euler: SCNVector3 = SCNVector3(0, 0, 0)) {
            geometry.materials = [m]
            let n = SCNNode(geometry: geometry); n.position = p; n.scale = scale; n.eulerAngles = euler; root.addChildNode(n)
        }
        let h = who.range(0.9, 1.1), w = who.range(0.36, 0.46) * h
        let skin = material(NSColor(calibratedHue: who.range(0.03, 0.1), saturation: who.range(0.25, 0.6), brightness: who.range(0.3, 0.95), alpha: 1), rough: 0.6)
        let hairColour = who.pick([NSColor(calibratedWhite: 0.08, alpha: 1), NSColor(calibratedHue: 0.07, saturation: 0.6, brightness: 0.3, alpha: 1),
                                   NSColor(calibratedHue: 0.11, saturation: 0.5, brightness: 0.75, alpha: 1), NSColor(calibratedWhite: 0.7, alpha: 1),
                                   NSColor(calibratedHue: 0.04, saturation: 0.75, brightness: 0.5, alpha: 1)])
        let hair = material(hairColour, rough: 0.9)
        let top = material(Paint.pattern(&wear)), sleeve = material(Paint.colour(&wear))
        let torsoH = 0.55 * h
        add(SCNBox(width: CGFloat(w), height: CGFloat(torsoH), length: CGFloat(0.22 * h), chamferRadius: CGFloat(0.06 * h)), top, at: SCNVector3(0, torsoH / 2, 0))
        for side in [-1.0, 1.0] {
            add(SCNCapsule(capRadius: CGFloat(0.045 * h), height: CGFloat(0.5 * h)), sleeve, at: SCNVector3(side * (w / 2 + 0.04 * h), torsoH * 0.55, 0),
                euler: SCNVector3(0, 0, side * who.range(0.05, 0.15)))
        }
        add(SCNCylinder(radius: CGFloat(0.05 * h), height: CGFloat(0.09 * h)), skin, at: SCNVector3(0, torsoH + 0.04 * h, 0))
        let headY = torsoH + 0.08 * h + 0.12 * h, r = 0.105 * h
        let sx = who.range(0.85, 1.0), sy = who.range(1.1, 1.3)
        add(SCNSphere(radius: CGFloat(r)), skin, at: SCNVector3(0, headY, 0), scale: SCNVector3(sx, sy, 1))
        // Hair: short (a cap) or long (a cap and a fall behind the head).
        add(SCNSphere(radius: CGFloat(r * 1.04)), hair, at: SCNVector3(0, headY + r * who.range(0.15, 0.35), -r * 0.12), scale: SCNVector3(sx, sy * 0.8, 0.95))
        if who.unit() < 0.5 {
            add(SCNBox(width: CGFloat(2 * r * sx * 0.95), height: CGFloat(who.range(0.15, 0.3) * h), length: CGFloat(0.05 * h), chamferRadius: CGFloat(0.02 * h)), hair,
                at: SCNVector3(0, headY - 0.08 * h, -r * 0.8))
        }
        // Face: eyes, brows, nose, mouth, ears; set by who the person is.
        let eyeGap = who.range(0.028, 0.042) * h, eyeY = headY + who.range(0.0, 0.03) * h
        let dark = material(NSColor(calibratedHue: who.range(0.05, 0.6), saturation: 0.5, brightness: who.range(0.1, 0.35), alpha: 1), rough: 0.3)
        for side in [-1.0, 1.0] {
            add(SCNSphere(radius: CGFloat(0.012 * h)), dark, at: SCNVector3(side * eyeGap, eyeY, r * 0.93))
            add(SCNBox(width: CGFloat(0.03 * h), height: CGFloat(0.006 * h), length: CGFloat(0.01 * h), chamferRadius: 0.002), hair,
                at: SCNVector3(side * eyeGap, eyeY + 0.022 * h, r * 0.92), euler: SCNVector3(0, 0, side * who.range(-0.2, 0.2)))
            add(SCNSphere(radius: CGFloat(0.025 * h)), skin, at: SCNVector3(side * r * sx, headY, 0), scale: SCNVector3(0.5, 1.2, 1))
        }
        add(SCNCone(topRadius: 0.004, bottomRadius: CGFloat(who.range(0.012, 0.02) * h), height: CGFloat(who.range(0.025, 0.04) * h)), skin,
            at: SCNVector3(0, eyeY - 0.03 * h, r * 0.98), euler: SCNVector3(Double.pi / 2, 0, 0))
        let lips = material(NSColor(calibratedHue: who.range(0.95, 1.0), saturation: who.range(0.3, 0.6), brightness: who.range(0.35, 0.7), alpha: 1), rough: 0.5)
        add(SCNCapsule(capRadius: CGFloat(0.007 * h), height: CGFloat(who.range(0.035, 0.055) * h)), lips, at: SCNVector3(0, eyeY - 0.065 * h, r * 0.9),
            euler: SCNVector3(0, 0, Double.pi / 2))
        if who.unit() < 0.25 {  // glasses
            let frame = material(NSColor(calibratedWhite: 0.1, alpha: 1), rough: 0.3)
            for side in [-1.0, 1.0] {
                add(SCNTorus(ringRadius: CGFloat(0.02 * h), pipeRadius: CGFloat(0.003 * h)), frame, at: SCNVector3(side * eyeGap, eyeY, r * 0.97), euler: SCNVector3(Double.pi / 2, 0, 0))
            }
        }
        root.eulerAngles.y = CGFloat(who.range(-0.3, 0.3))
        return root
    }

    /// The node stands on y = 0; its height is about 0.15 to 0.45 m (a person: 0.9 to 1.1 m of upper body).
    func node() -> SCNNode {
        if isPerson { return personNode() }
        var shape = Seeded(shapeSeed), surface = Seeded(surfaceSeed)
        let main = SCNMaterial(); main.diffuse.contents = Paint.pattern(&surface); main.roughness.contents = surface.range(0.45, 0.95)
        let second = SCNMaterial(); second.diffuse.contents = Paint.colour(&surface); second.roughness.contents = 0.7
        main.lightingModel = .physicallyBased; second.lightingModel = .physicallyBased
        let root = SCNNode()
        func add(_ geometry: SCNGeometry, _ material: SCNMaterial, at position: SCNVector3, euler: SCNVector3 = SCNVector3(0, 0, 0)) {
            geometry.materials = [material]
            let n = SCNNode(geometry: geometry); n.position = position; n.eulerAngles = euler; root.addChildNode(n)
        }
        let s = CGFloat(shape.range(0.8, 1.25))
        switch kind {
        case .mug:
            add(SCNCylinder(radius: 0.045 * s, height: 0.1 * s), main, at: SCNVector3(0, 0.05 * s, 0))
            add(SCNTorus(ringRadius: 0.03 * s, pipeRadius: 0.008 * s), second, at: SCNVector3(0.05 * s, 0.05 * s, 0), euler: SCNVector3(Double.pi / 2, 0, 0))
        case .vase:
            add(SCNCone(topRadius: 0.03 * s, bottomRadius: 0.07 * s, height: 0.22 * s), main, at: SCNVector3(0, 0.11 * s, 0))
            add(SCNCylinder(radius: 0.03 * s, height: 0.06 * s), second, at: SCNVector3(0, 0.25 * s, 0))
        case .lamp:
            add(SCNCylinder(radius: 0.07 * s, height: 0.02), second, at: SCNVector3(0, 0.01, 0))
            add(SCNCylinder(radius: 0.008, height: 0.3 * s), second, at: SCNVector3(0, 0.15 * s, 0))
            add(SCNCone(topRadius: 0.06 * s, bottomRadius: 0.11 * s, height: 0.14 * s), main, at: SCNVector3(0, 0.33 * s, 0))
        case .plant:
            add(SCNCone(topRadius: 0.08 * s, bottomRadius: 0.06 * s, height: 0.12 * s), main, at: SCNVector3(0, 0.06 * s, 0))
            let leaf = SCNMaterial(); leaf.diffuse.contents = NSColor(calibratedHue: shape.range(0.25, 0.4), saturation: 0.6, brightness: shape.range(0.3, 0.6), alpha: 1)
            for _ in 0..<(5 + shape.int(6)) {
                add(SCNSphere(radius: CGFloat(shape.range(0.03, 0.06))), leaf,
                    at: SCNVector3(shape.range(-0.07, 0.07), 0.12 * Double(s) + shape.range(0.02, 0.16), shape.range(-0.07, 0.07)))
            }
        case .books:
            var y = 0.0
            for _ in 0..<(2 + shape.int(3)) {
                let h = shape.range(0.025, 0.05), m = SCNMaterial(); m.diffuse.contents = Paint.pattern(&surface)
                add(SCNBox(width: CGFloat(shape.range(0.15, 0.24)), height: CGFloat(h), length: CGFloat(shape.range(0.11, 0.17)), chamferRadius: 0.002), m,
                    at: SCNVector3(shape.range(-0.02, 0.02), y + h / 2, 0), euler: SCNVector3(0, shape.range(-0.3, 0.3), 0))
                y += h
            }
        case .kettle:
            add(SCNSphere(radius: 0.08 * s), main, at: SCNVector3(0, 0.08 * s, 0))
            add(SCNCone(topRadius: 0.008, bottomRadius: 0.02, height: 0.08 * s), second, at: SCNVector3(0.09 * s, 0.1 * s, 0), euler: SCNVector3(0, 0, -0.9))
            add(SCNTorus(ringRadius: 0.05 * s, pipeRadius: 0.008), second, at: SCNVector3(0, 0.16 * s, 0), euler: SCNVector3(Double.pi / 2, 0, 0))
        case .bottle:
            add(SCNCylinder(radius: 0.04 * s, height: 0.2 * s), main, at: SCNVector3(0, 0.1 * s, 0))
            add(SCNCapsule(capRadius: 0.015, height: 0.09 * s), second, at: SCNVector3(0, 0.23 * s, 0))
        case .clock:
            add(SCNCylinder(radius: 0.1 * s, height: 0.04), main, at: SCNVector3(0, 0.1 * s + 0.02, 0), euler: SCNVector3(Double.pi / 2, 0, 0))
            add(SCNBox(width: 0.12 * s, height: 0.02, length: 0.06, chamferRadius: 0.004), second, at: SCNVector3(0, 0.01, 0))
        case .sculpture:
            add(SCNTorus(ringRadius: 0.08 * s, pipeRadius: 0.02 * s), main, at: SCNVector3(0, 0.12 * s, 0), euler: SCNVector3(Double.pi / 2, shape.range(0, 1), 0))
            add(SCNSphere(radius: 0.035 * s), second, at: SCNVector3(0, 0.035 * s, 0))
        case .tin:
            add(SCNBox(width: 0.12 * s, height: 0.14 * s, length: 0.09 * s, chamferRadius: 0.006), main, at: SCNVector3(0, 0.07 * s, 0))
        case .figurine:
            add(SCNCapsule(capRadius: 0.035 * s, height: 0.16 * s), main, at: SCNVector3(0, 0.08 * s, 0))
            add(SCNSphere(radius: 0.035 * s), second, at: SCNVector3(0, 0.2 * s, 0))
        case .candles:
            for k in 0..<3 {
                let h = shape.range(0.08, 0.2)
                add(SCNCylinder(radius: 0.025, height: CGFloat(h)), k == 1 ? second : main, at: SCNVector3(Double(k - 1) * 0.06, h / 2, shape.range(-0.02, 0.02)))
            }
        }
        root.eulerAngles.y = CGFloat(shape.range(0, 2 * Double.pi))
        return root
    }
}

/// Where a thing sits on its room's table.
struct Spot {
    let x: Double
    let z: Double
    init(index: Int) {
        var rng = Seeded(UInt64(4000 + index))
        x = rng.range(-0.45, 0.45)
        z = rng.range(-0.45, -0.15)
    }
    var position: SCNVector3 { SCNVector3(x, 0.75, z) }
    /// Where a person stands: on the floor in front of the table, waist about 0.95 m up.
    var personPosition: SCNVector3 { SCNVector3(x, 0.95, 0.45 + (z + 0.45)) }
    func base(for thing: Thing) -> SCNVector3 { thing.isPerson ? personPosition : position }
}
