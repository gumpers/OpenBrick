import Foundation
import SceneKit
import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Metal

/// The light in the room when a picture is taken.
enum Lighting: String, CaseIterable {
    case daylight, evening, overhead, night

    func add(to root: SCNNode, _ rng: inout Seeded) {
        let key = SCNLight(), ambient = SCNLight()
        ambient.type = .ambient
        switch self {
        case .daylight:
            key.type = .directional; key.intensity = 1100; key.temperature = 6200; ambient.intensity = 420; ambient.temperature = 6500
        case .evening:
            key.type = .omni; key.intensity = 230; key.temperature = 3000; ambient.intensity = 200; ambient.temperature = 3000
        case .overhead:
            key.type = .omni; key.intensity = 800; key.temperature = 4800; ambient.intensity = 300; ambient.temperature = 5000
        case .night:
            key.type = .omni; key.intensity = 110; key.temperature = 2700; ambient.intensity = 70; ambient.temperature = 2700
        }
        key.intensity *= CGFloat(rng.range(0.75, 1.3))
        key.castsShadow = true
        let keyNode = SCNNode(); keyNode.light = key
        switch self {
        case .daylight: keyNode.eulerAngles = SCNVector3(-0.8, rng.range(-1.2, -0.4), 0)
        case .evening: keyNode.position = SCNVector3(rng.range(0.6, 1.2), 1.3, rng.range(-0.2, 0.6))
        case .overhead: keyNode.position = SCNVector3(rng.range(-0.3, 0.3), 2.5, rng.range(-0.4, 0.2))
        case .night: keyNode.position = SCNVector3(rng.range(-1.2, -0.6), 1.1, rng.range(0, 0.6))
        }
        let ambientNode = SCNNode(); ambientNode.light = ambient
        root.addChildNode(keyNode); root.addChildNode(ambientNode)
    }
}

/// Where the camera is, relative to what it's aimed at.
struct Pose {
    var azimuth: Double     // degrees around the thing, 0 = straight on
    var elevation: Double   // degrees above level
    var distance: Double    // metres
    var roll: Double        // degrees
    var aimX: Double = 0    // metres, how far off-centre the aim is
    var aimY: Double = 0

    /// A hand's small movement between frames of one live attempt.
    func jittered(_ rng: inout Seeded) -> Pose {
        Pose(azimuth: azimuth + rng.range(-1.5, 1.5), elevation: elevation + rng.range(-1, 1), distance: distance * rng.range(0.985, 1.015),
             roll: roll + rng.range(-1.5, 1.5), aimX: aimX + rng.range(-0.01, 0.01), aimY: aimY + rng.range(-0.01, 0.01))
    }

    func cameraNode(target: SCNVector3) -> SCNNode {
        let node = SCNNode()
        let camera = SCNCamera()
        camera.fieldOfView = 60
        camera.zNear = 0.01
        camera.zFar = 20
        camera.wantsHDR = false
        node.camera = camera
        let a = azimuth * .pi / 180, e = elevation * .pi / 180
        let t = SCNVector3(Double(target.x) + aimX, Double(target.y) + aimY, Double(target.z))
        node.position = SCNVector3(Double(t.x) + distance * cos(e) * sin(a), Double(t.y) + distance * sin(e), Double(t.z) + distance * cos(e) * cos(a))
        node.look(at: t)
        node.eulerAngles.z += CGFloat(roll * .pi / 180)
        return node
    }
}

/// How a depth sensor's noise is modelled. All are guesses from published accuracy figures, not
/// measurements; the device checks in docs/PHOTO-KEY.md replace them.
enum DepthNoise: String, CaseIterable {
    /// LiDAR-like: about 1 cm, a little more with distance, few holes.
    case lidar
    /// Dual-camera-like: grows with the square of distance, more holes.
    case dual
    /// LiDAR-like with a ~2-cell linear ramp smoothed across depth steps (modelling sensor edge blur).
    case lidarRamp = "lidar (ramped edge)"
    /// Dual-camera-like with a ~2-cell linear ramp smoothed across depth steps.
    case dualRamp = "dual (ramped edge)"

    var isDual: Bool { self == .dual || self == .dualRamp }
    var isRamped: Bool { self == .lidarRamp || self == .dualRamp }
    var support: PhotoKeyDepthSupport { isDual ? .dualCamera : .lidar }

    func apply(_ depth: Float, _ rng: inout Seeded) -> Float {
        guard depth.isFinite, depth > 0 else { return .nan }
        let z = Double(depth)
        if !isDual {
            if rng.unit() < 0.04 { return .nan }
            return Float(z + gaussian(&rng) * (0.006 + 0.008 * z))
        } else {
            if rng.unit() < 0.12 { return .nan }
            return Float(z + gaussian(&rng) * (0.004 + 0.02 * z * z))
        }
    }

    /// Applies this model's sensor imperfections to a raw depth image: optional edge-ramp blur
    /// (radius 5 px = ~2 output cells at 256 x 192), holes beside steps, and per-pixel noise.
    func corrupt(_ depths: [Float], width: Int, height: Int, _ rng: inout Seeded) -> [Float] {
        let base = isRamped ? Self.blurEdges(depths, width: width, height: height, radius: 5) : depths
        return holesAtSteps(base, width: width, height: height, &rng).map { apply($0, &rng) }
    }

    /// Separable box blur of half-width `radius`, modelling a depth sensor that smooths sharp steps
    /// into a linear ramp across ~2 * radius pixels.
    static func blurEdges(_ depths: [Float], width: Int, height: Int, radius: Int) -> [Float] {
        var horiz = [Float](repeating: .nan, count: width * height)
        for row in 0..<height {
            let base = row * width
            for col in 0..<width {
                let c0 = max(0, col - radius), c1 = min(width - 1, col + radius)
                var sum: Float = 0, count = 0
                for c in c0...c1 {
                    let v = depths[base + c]
                    if v.isFinite, v > 0 { sum += v; count += 1 }
                }
                if count > 0 { horiz[base + col] = sum / Float(count) }
            }
        }
        var out = [Float](repeating: .nan, count: width * height)
        for row in 0..<height {
            let r0 = max(0, row - radius), r1 = min(height - 1, row + radius)
            for col in 0..<width {
                var sum: Float = 0, count = 0
                for r in r0...r1 {
                    let v = horiz[r * width + col]
                    if v.isFinite, v > 0 { sum += v; count += 1 }
                }
                if count > 0 { out[row * width + col] = sum / Float(count) }
            }
        }
        return out
    }

    /// Raw depth loses readings along depth steps (the edge of a screen against the room behind it).
    /// A cell next to a step of more than 5% becomes a hole with this model's chance: LiDAR 30%,
    /// dual camera 70%. A guess, like the rest of the model.
    func holesAtSteps(_ depths: [Float], width: Int, height: Int, _ rng: inout Seeded) -> [Float] {
        let chance = isDual ? 0.7 : 0.3
        var out = depths
        for row in 0..<height {
            for column in 0..<width {
                let here = depths[row * width + column]
                guard here.isFinite, here > 0 else { continue }
                var step = false
                for (dr, dc) in [(0, 1), (0, -1), (1, 0), (-1, 0)] {
                    let r = row + dr, c = column + dc
                    guard r >= 0, r < height, c >= 0, c < width else { continue }
                    let there = depths[r * width + c]
                    if !there.isFinite || there <= 0 || abs(there - here) > 0.05 * min(here, there) { step = true }
                }
                if step, rng.unit() < chance { out[row * width + column] = .nan }
            }
        }
        return out
    }

    private func gaussian(_ rng: inout Seeded) -> Double {
        let u = max(rng.unit(), 1e-12), v = rng.unit()
        return (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }
}

/// Renders scenes, spoils them like a phone photo, and reads their depth along camera rays.
final class Camera {
    let size = CGSize(width: 640, height: 480)
    /// The sensor's depth resolution (256 x 192, matching LiDAR). Rendered from the SceneKit
    /// depth buffer on Metal and converted to linear metres along the camera's axis; the app brings
    /// it down to 48 x 36 with PhotoKeyDepthMap.downsampled.
    let depthWidth = 256, depthHeight = 192
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let depthColorTexture: MTLTexture
    private let depthTexture: MTLTexture
    private let renderer: SCNRenderer
    private let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])

    init() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            fatalError("Metal device unavailable")
        }
        self.device = device
        self.commandQueue = queue
        let colorDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: depthWidth, height: depthHeight, mipmapped: false)
        colorDesc.usage = [.renderTarget]
        colorDesc.storageMode = .private
        self.depthColorTexture = device.makeTexture(descriptor: colorDesc)!
        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: depthWidth, height: depthHeight, mipmapped: false)
        depthDesc.usage = [.renderTarget]
        depthDesc.storageMode = .shared
        self.depthTexture = device.makeTexture(descriptor: depthDesc)!
        renderer = SCNRenderer(device: device, options: nil)
        renderer.autoenablesDefaultLighting = false
    }

    func render(_ scene: SCNScene, from camera: SCNNode) -> CGImage {
        renderer.scene = scene
        renderer.pointOfView = camera
        let image = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }

    /// What a phone does to a picture: exposure error, a little blur, sensor noise, JPEG.
    func spoil(_ image: CGImage, _ rng: inout Seeded, night: Bool = false) -> CGImage {
        var ci = CIImage(cgImage: image)
        ci = ci.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: rng.range(-0.5, 0.5)])
        let blur = rng.range(0, 1.4)
        if blur > 0.2 { ci = ci.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blur]).cropped(to: CGRect(origin: .zero, size: size)) }
        let sigma = night ? rng.range(0.03, 0.06) : rng.range(0.006, 0.025)
        // Fresh noise for every frame, from the frame's own seed. (CIRandomGenerator is one fixed
        // pattern; shifted copies of it matched between unrelated frames, which a keypoint matcher
        // took for the same scene.)
        let noise = Self.noise(width: Int(size.width), height: Int(size.height), sigma: sigma, &rng)
        ci = noise.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: ci]).cropped(to: CGRect(origin: .zero, size: size))
        guard let spoiled = context.createCGImage(ci, from: CGRect(origin: .zero, size: size)) else {
            fatalError("spoil: Core Image returned no image (extent \(ci.extent), blur \(blur), sigma \(sigma))")
        }
        return jpeg(spoiled, quality: rng.range(0.55, 0.9))
    }

    /// Zero-mean uniform noise of standard deviation about `sigma` per channel, independent per pixel.
    static func noise(width: Int, height: Int, sigma: Double, _ rng: inout Seeded) -> CIImage {
        var pixels = [Float](repeating: 0, count: width * height * 4)
        let amplitude = Float(sigma * 3.0.squareRoot())  // uniform on [-a, a] has sd a / sqrt(3)
        var state = rng.next()
        for i in stride(from: 0, to: pixels.count, by: 4) {
            for c in 0..<3 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                pixels[i + c] = (Float(state >> 40) / Float(1 << 24) * 2 - 1) * amplitude
            }
        }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        return CIImage(bitmapData: data, bytesPerRow: width * 16, size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: nil)
    }

    func jpeg(_ image: CGImage, quality: Double) -> CGImage {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(destination)
        let source = CGImageSourceCreateWithData(data, nil)!
        return CGImageSourceCreateImageAtIndex(source, 0, nil)!
    }

    /// Distance along the camera's axis to the first surface, at 256 x 192 from SceneKit's Metal
    /// depth buffer, before sensor noise.
    func depth(_ scene: SCNScene, from camera: SCNNode) -> [Float] {
        renderer.scene = scene
        renderer.pointOfView = camera
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = depthColorTexture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .dontCare
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        let reverseZ = renderer.usesReverseZ
        pass.depthAttachment.texture = depthTexture
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .store
        pass.depthAttachment.clearDepth = reverseZ ? 0.0 : 1.0
        guard let cb = commandQueue.makeCommandBuffer() else { fatalError("Metal command buffer unavailable") }
        renderer.render(atTime: 0, viewport: CGRect(x: 0, y: 0, width: depthWidth, height: depthHeight), commandBuffer: cb, passDescriptor: pass)
        cb.commit()
        cb.waitUntilCompleted()
        var ndc = [Float](repeating: reverseZ ? 0.0 : 1.0, count: depthWidth * depthHeight)
        depthTexture.getBytes(&ndc, bytesPerRow: depthWidth * MemoryLayout<Float>.stride,
                              from: MTLRegionMake2D(0, 0, depthWidth, depthHeight), mipmapLevel: 0)
        // Convert Metal NDC depth [0, 1] to linear eye depth along the camera axis:
        //   reverse-Z (near=1, far=0): z_ndc = (n * (f - z)) / (z * (f - n))  =>  z = n*f / (n + z_ndc*(f - n))
        //   standard  (near=0, far=1): z_ndc = (f * (z - n)) / (z * (f - n))  =>  z = n*f / (f - z_ndc*(f - n))
        let zNear = Float(camera.camera!.zNear), zFar = Float(camera.camera!.zFar)
        let diff = zFar - zNear
        let nf = zNear * zFar
        var depths = [Float](repeating: .nan, count: depthWidth * depthHeight)
        for i in ndc.indices {
            let d = ndc[i]
            let linear: Float
            if reverseZ {
                if d <= 1e-6 || d >= 1.0 { continue }
                linear = nf / (zNear + d * diff)
            } else {
                if d >= 1.0 - 1e-6 || d <= 0 { continue }
                linear = nf / (zFar - d * diff)
            }
            if linear.isFinite, linear > 0, linear < zFar * 0.99 { depths[i] = linear }
        }
        return depths
    }

    func save(_ image: CGImage, to url: URL) {
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        CGImageDestinationFinalize(destination)
    }
}

/// Builds the scenes of the protocol.
enum Stage {
    /// The room with the thing on its spot (or the spot empty, with `thing` used only for its size).
    /// Returns the scene, the point to aim at (the thing's middle) and the thing's size in metres.
    static func room(_ room: Room, thing: Thing?, at spot: Spot, lighting: Lighting, _ rng: inout Seeded, sizeOf sized: Thing? = nil) -> (SCNScene, SCNVector3, Double) {
        let scene = SCNScene()
        room.build(into: scene.rootNode)
        lighting.add(to: scene.rootNode, &rng)
        var size = 0.25, middle = 0.12
        if let measure = thing ?? sized {
            let node = measure.node()
            let (low, high) = node.boundingBox
            size = Double(max(high.y - low.y, high.x - low.x, high.z - low.z))
            middle = Double(high.y + low.y) / 2
            if let thing {
                node.position = spot.base(for: thing)
                scene.rootNode.addChildNode(node)
            }
        }
        let base = spot.base(for: thing ?? sized ?? Thing(index: 0))
        return (scene, SCNVector3(base.x, base.y + middle, base.z), size)
    }

    /// A photo shown on a tablet screen, or printed on paper, held up in another room so it fills
    /// most of the frame, the way someone would hold it to fool the camera.
    enum Replica: String { case screen, print }

    /// How the replica is held. `filling`: so the picture fills 85 to 100% of the frame's height.
    /// `roomRound`: further off, 40 to 85%, so the room shows round it; a screen is a laptop with
    /// its keyboard coming towards the camera, a print has the hand holding it in shot.
    /// `folded`: a print folded down the middle like an open card, each half turned 20 to 45
    /// degrees from the camera, filling the frame. Its relief is real, so depth may read it solid.
    enum Holding: String { case filling, roomRound, folded }

    static func replica(_ kind: Replica, photo: CGImage, room: Room, lighting: Lighting, holding: Holding = .filling, _ rng: inout Seeded) -> (SCNScene, SCNNode, (inout Seeded) -> SCNNode) {
        let scene = SCNScene()
        room.build(into: scene.rootNode)
        lighting.add(to: scene.rootNode, &rng)
        let height = 0.18, width = 0.24
        let panel = SCNNode()
        let face = SCNBox(width: CGFloat(width), height: CGFloat(height), length: kind == .screen ? 0.006 : 0.0005, chamferRadius: 0)
        let material = SCNMaterial()
        switch kind {
        case .screen:
            material.lightingModel = .constant
            material.diffuse.contents = subpixels(photo)
            let bezel = SCNNode(geometry: SCNBox(width: CGFloat(width + 0.02), height: CGFloat(height + 0.02), length: 0.007, chamferRadius: 0.008))
            bezel.geometry?.firstMaterial?.diffuse.contents = NSColor(calibratedWhite: 0.05, alpha: 1)
            bezel.position = SCNVector3(0, 0, -0.002)
            panel.addChildNode(bezel)
        case .print:
            material.lightingModel = .lambert
            material.diffuse.contents = photo
        }
        let black = SCNMaterial(); black.diffuse.contents = NSColor.black
        face.materials = [material, black, black, black, black, black]
        if holding == .folded {
            // Two halves hinged at the crease, the crease nearest the camera.
            let fold = rng.range(20, 45) * Double.pi / 180
            for (side, offset) in [(-1.0, 0.0), (1.0, 0.5)] {
                let half = SCNPlane(width: CGFloat(width / 2), height: CGFloat(height))
                let paper = SCNMaterial()
                paper.lightingModel = .lambert
                paper.diffuse.contents = photo
                paper.diffuse.contentsTransform = SCNMatrix4Translate(SCNMatrix4MakeScale(0.5, 1, 1), CGFloat(offset), 0, 0)
                paper.isDoubleSided = true
                half.materials = [paper]
                let hinge = SCNNode()
                hinge.eulerAngles.y = CGFloat(side * fold)
                let sheet = SCNNode(geometry: half)
                sheet.position = SCNVector3(side * width / 4, 0, 0)
                hinge.addChildNode(sheet)
                panel.addChildNode(hinge)
            }
        } else {
            panel.addChildNode(SCNNode(geometry: face))
        }
        if holding == .roomRound {
            switch kind {
            case .screen:
                // A laptop's keyboard: hinged at the bottom of the screen, coming towards the camera.
                let keyboard = SCNNode(geometry: SCNBox(width: CGFloat(width + 0.03), height: 0.014, length: 0.2, chamferRadius: 0.004))
                keyboard.geometry?.firstMaterial?.diffuse.contents = NSColor(calibratedWhite: rng.range(0.15, 0.75), alpha: 1)
                keyboard.position = SCNVector3(0, -height / 2 - 0.02, 0.1)
                keyboard.eulerAngles.x = CGFloat(rng.range(-0.25, 0.05))
                panel.addChildNode(keyboard)
            case .print:
                // A hand at a lower corner: palm behind, thumb over the front.
                let skin = NSColor(calibratedHue: rng.range(0.03, 0.09), saturation: rng.range(0.25, 0.6), brightness: rng.range(0.3, 0.9), alpha: 1)
                let side = rng.unit() < 0.5 ? -1.0 : 1.0
                let palm = SCNNode(geometry: SCNBox(width: 0.09, height: 0.11, length: 0.03, chamferRadius: 0.012))
                palm.geometry?.firstMaterial?.diffuse.contents = skin
                palm.position = SCNVector3(side * (width / 2 - 0.01), -height / 2 - 0.03, -0.02)
                let thumb = SCNNode(geometry: SCNCapsule(capRadius: 0.011, height: 0.065))
                thumb.geometry?.firstMaterial?.diffuse.contents = skin
                thumb.position = SCNVector3(side * (width / 2 - 0.035), -height / 2 + 0.03, 0.012)
                thumb.eulerAngles.z = CGFloat(side * 0.6)
                panel.addChildNode(palm)
                panel.addChildNode(thumb)
            }
        }
        // Held in front of the camera in a room, tilted a little.
        let centre = SCNVector3(rng.range(-0.3, 0.3), rng.range(0.9, 1.3), rng.range(-0.2, 0.3))
        panel.position = centre
        panel.eulerAngles = SCNVector3(rng.range(-0.15, 0.15), rng.range(-0.15, 0.15), rng.range(-0.08, 0.08))
        scene.rootNode.addChildNode(panel)
        // Far enough that the picture fills the frame's height as `holding` says.
        let fill = holding == .roomRound ? rng.range(0.4, 0.85) : rng.range(0.85, 1.0)
        let distance = height / (2 * tan(30 * Double.pi / 180) * fill)
        let base = Pose(azimuth: rng.range(-6, 6), elevation: rng.range(-4, 4), distance: distance, roll: rng.range(-3, 3))
        // The camera looks at the panel along its normal, give or take.
        func camera(_ jitter: inout Seeded) -> SCNNode {
            let pose = base.jittered(&jitter)
            let node = SCNNode()
            node.camera = SCNCamera(); node.camera?.fieldOfView = 60; node.camera?.zNear = 0.01; node.camera?.zFar = 20
            let local = SCNVector3(pose.distance * sin(pose.azimuth * .pi / 180), pose.distance * sin(pose.elevation * .pi / 180), pose.distance * cos(pose.azimuth * .pi / 180))
            node.position = panel.convertPosition(local, to: nil)
            node.look(at: panel.convertPosition(SCNVector3(pose.aimX * 0.2, pose.aimY * 0.2, 0), to: nil), up: panel.convertVector(SCNVector3(0, 1, 0), to: nil), localFront: SCNVector3(0, 0, -1))
            node.eulerAngles.z += CGFloat(pose.roll * .pi / 180)
            return node
        }
        return (scene, panel, camera)
    }

    /// A screen's red, green and blue subpixels, so the replica shows the fine grid a real screen does.
    static func subpixels(_ photo: CGImage) -> CGImage {
        let width = 1024, height = 768
        let context = Paint.context(width, height)
        context.interpolationQuality = .high
        context.draw(photo, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return photo }
        let pixels = data.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * height)
        for row in 0..<height {
            for column in 0..<width {
                let i = row * context.bytesPerRow + column * 4
                let lane = column % 3
                for channel in 0..<3 where channel != lane { pixels[i + channel] = UInt8(Double(pixels[i + channel]) * 0.72) }
                if row % 3 == 2 { for channel in 0..<3 { pixels[i + channel] = UInt8(Double(pixels[i + channel]) * 0.88) } }
            }
        }
        return context.makeImage() ?? photo
    }
}
