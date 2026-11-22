import XCTest
@testable import StillCore

// The photo key's rules (docs/PHOTO-KEY.md). Foundation-only, so these also run on Linux
// (scripts/test-portable-core.sh). Vision's own part is in PhotoKeyVisionTests.
final class PhotoKeyTests: XCTestCase {
    /// A small deterministic generator, so the noisy depth maps are the same on every run.
    struct Noise {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        /// Roughly normal, from the sum of 4 uniforms.
        mutating func normal(_ sigma: Double) -> Double { ((next() + next() + next() + next()) - 2) * sigma * 1.73 }
    }

    static func feature(_ values: [Float], revision: Int = 2) -> PhotoKeyFeature { PhotoKeyFeature(revision: revision, values: values) }

    /// A unit vector pointing `angle` radians away from the x axis in the x-y plane, padded to 4.
    static func direction(_ angle: Double, revision: Int = 2) -> PhotoKeyFeature {
        feature([Float(cos(angle)), Float(sin(angle)), 0, 0], revision: revision)
    }

    static func map(width: Int = 48, height: Int = 36, seed: UInt64 = 1, sigma: Double = 0.004, depth: (Double, Double) -> Double) -> PhotoKeyDepthMap {
        var noise = Noise(state: seed)
        var depths: [Float] = []
        for row in 0..<height {
            for column in 0..<width {
                let x = 2 * (Double(column) + 0.5) / Double(width) - 1
                let y = 2 * (Double(row) + 0.5) / Double(height) - 1
                let z = depth(x, y)
                depths.append(Float(z + noise.normal(sigma * z)))
            }
        }
        return PhotoKeyDepthMap(width: width, height: height, depths: depths)
    }

    // MARK: Features

    func testDistanceIsEuclideanAndNeverComparesAcrossRevisionsOrLengths() {
        let a = Self.feature([1, 0, 0]), b = Self.feature([0, 1, 0])
        XCTAssertEqual(a.distance(to: a), 0)
        XCTAssertEqual(a.distance(to: b), Float(2).squareRoot())
        XCTAssertNil(a.distance(to: Self.feature([1, 0, 0], revision: 1)))
        XCTAssertNil(a.distance(to: Self.feature([1, 0])))
        XCTAssertNil(Self.feature([]).distance(to: Self.feature([])))
        XCTAssertNil(a.distance(to: Self.feature([.nan, 0, 0])))
        var otherPreparation = a
        otherPreparation.preparation = PhotoKeyPreparation(framing: .whole, evenLight: false)
        XCTAssertNil(a.distance(to: otherPreparation))
    }

    func testTemplateDistanceIsTheNearestPairedView() {
        let template = PhotoKeyTemplate(views: [Self.direction(0), Self.direction(0.5), Self.direction(1.0)])
        XCTAssertEqual(template.distance(to: Self.direction(1.0)), 0)
        XCTAssertNil(template.distance(to: Self.direction(0, revision: 1)))
        let near = template.distance(to: Self.direction(0.6)) ?? 9
        XCTAssertTrue(near > 0.09 && near < 0.11)
    }

    func testTemplateKeepsOnlyTheFeaturePrints() throws {
        let template = PhotoKeyTemplate(views: [Self.direction(0), Self.direction(0.3), Self.direction(0.6)])
        let data = try JSONEncoder().encode(template)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(Set(object?.keys.map { $0 } ?? []), ["version", "views"])
        XCTAssertEqual(try JSONDecoder().decode(PhotoKeyTemplate.self, from: data), template)
        // A template from another format version isn't read.
        let later = String(data: data, encoding: .utf8)!.replacingOccurrences(of: "\"version\":1", with: "\"version\":2")
        XCTAssertTrue(later != String(data: data, encoding: .utf8))
        XCTAssertNil(try? JSONDecoder().decode(PhotoKeyTemplate.self, from: Data(later.utf8)))
    }

    // MARK: Depth

    func testAFlatScreenOrPrintReadsFlatHeadOnTiltedOrBent() {
        let check = PhotoKeyDepthCheck()
        // A screen 40 cm away, head on.
        XCTAssertEqual(check.read(Self.map { _, _ in 0.4 }).verdict, .flat)
        // Tilted 35 degrees: a plane, so linear in disparity.
        XCTAssertEqual(check.read(Self.map(seed: 2) { x, _ in 1 / (2.5 + 0.9 * x) }).verdict, .flat)
        // A print bent around a 30 cm radius.
        XCTAssertEqual(check.read(Self.map(seed: 3) { x, _ in 0.4 + 0.3 - (0.09 - pow(0.12 * x, 2)).squareRoot() }).verdict, .flat)
        // Noisier depth, like the dual camera's: 1.5% of distance.
        XCTAssertEqual(check.read(Self.map(seed: 4, sigma: 0.015) { _, _ in 0.5 }).verdict, .flat)
        // A tablet held 17 cm away, with about a centimetre of LiDAR noise: 6% of the distance.
        XCTAssertEqual(check.read(Self.map(seed: 6, sigma: 0.06) { _, _ in 0.17 }).verdict, .flat)
    }

    func testAThingInFrontOfItsSurroundingsReadsSolid() {
        let check = PhotoKeyDepthCheck()
        // A mug 45 cm away in front of a wall at 90 cm, a third of the middle of the frame.
        let mug = Self.map { x, y in abs(x) < 0.25 && y > -0.4 ? 0.45 : 0.9 }
        let reading = check.read(mug)
        XCTAssertEqual(reading.verdict, .solid)
        XCTAssertTrue(reading.offSurface > check.minOffSurfaceShare)
        // A lamp on a table: the table slopes away, the lamp stands up, the wall is behind.
        let lamp = Self.map(seed: 5) { x, y in
            if abs(x) < 0.15 && y < 0.3 { return 0.6 }
            return y > 0.3 ? 0.5 + 0.4 * (1 - y) : 1.4
        }
        XCTAssertEqual(check.read(lamp).verdict, .solid)
    }

    /// The middle 60% of a 48 x 36 map is columns 9..<39 and rows 7..<29.
    static func inMiddle(_ column: Int, _ row: Int) -> Bool { (9..<39).contains(column) && (7..<29).contains(row) }

    static func grid(seed: UInt64 = 1, sigma: Double = 0.004, depth: (Int, Int) -> Double) -> PhotoKeyDepthMap {
        var noise = Noise(state: seed)
        var depths: [Float] = []
        for row in 0..<36 { for column in 0..<48 { let z = depth(column, row); depths.append(Float(z + noise.normal(sigma * z))) } }
        return PhotoKeyDepthMap(width: 48, height: 36, depths: depths)
    }

    func testAScreenWithTheRoomShowingRoundItStillReadsFlat() {
        let check = PhotoKeyDepthCheck()
        // The room shows in the outer 2 columns of the middle (7% of it), then 4 (13%) and 5 (17%).
        for roomColumns in [2, 4, 5] {
            let map = Self.grid(seed: UInt64(roomColumns)) { column, _ in column < 9 + roomColumns ? 1.5 : 0.4 }
            XCTAssertEqual(check.read(map).verdict, .flat)
        }
        // Room on all four sides: a tablet held further off, covering 85% of the middle.
        let framed = Self.grid(seed: 9) { column, row in (10..<38).contains(column) && (8..<28).contains(row) ? 0.45 : 1.6 }
        XCTAssertEqual(check.read(framed).verdict, .flat)
    }

    func testSpikesThroughGlossyGlassDontReadAsDepth() {
        let check = PhotoKeyDepthCheck()
        // A screen filling the frame, with one reading in 7 passing through to the room behind.
        let spiky = Self.grid { column, row in (row * 48 + column) % 7 == 0 ? 1.8 : 0.4 }
        XCTAssertEqual(check.read(spiky).verdict, .flat)
        // And one in 7 as a hole.
        var holes = Self.grid { _, _ in 0.4 }
        for index in holes.depths.indices where index % 7 == 0 { holes.depths[index] = .nan }
        XCTAssertEqual(check.read(holes).verdict, .flat)
    }

    func testALaptopsKeyboardOrTheHandHoldingAPrintDoesntCount() {
        let check = PhotoKeyDepthCheck()
        // A laptop screen tilted back, its keyboard coming towards the camera across the bottom seventh of the middle.
        let laptop = Self.grid(seed: 3) { _, row in row >= 26 ? 0.3 + 0.02 * Double(29 - row) : 1 / (2.2 + 0.03 * Double(row - 18)) }
        XCTAssertEqual(check.read(laptop).verdict, .flat)
        // A print, with a hand over its lower left corner (11% of the middle), 10 cm nearer.
        let hand = Self.grid(seed: 4) { column, row in column < 18 && row > 20 ? 0.3 : 0.4 }
        XCTAssertEqual(check.read(hand).verdict, .flat)
    }

    func testHolesOnAScreenDontLetTheRoomCountForMore() {
        let check = PhotoKeyDepthCheck()
        // A screen over 87% of the middle (room in 13%), with 2x2 blocks of holes over about half
        // the screen, the way raw disparity leaves holes on plain areas.
        let holes = Self.grid(seed: 21) { column, row in
            if column < 13 { return 1.5 }
            return (column / 2 + row / 2) % 2 == 0 ? .nan : 0.4
        }
        let reading = check.read(holes)
        XCTAssertTrue(reading.verdict != .solid)
        // Room in 17%, holes over a third of the screen in 3x3 blocks.
        let blocks = Self.grid(seed: 22) { column, row in
            if column < 14 { return 1.5 }
            return (column / 3 + row / 3) % 3 == 0 ? .nan : 0.4
        }
        XCTAssertTrue(check.read(blocks).verdict != .solid)
    }

    func testAScreenWithARingOfHolesAtItsEdgeStillReadsFlat() {
        let check = PhotoKeyDepthCheck()
        // A screen over 85% of the middle, the room on all sides, and a ring of holes along the
        // screen's edge, as raw depth leaves at a depth step. Filling those holes with a mix of
        // screen and room would invent relief.
        let screen = { (c: Int, r: Int) in (10..<38).contains(c) && (8..<28).contains(r) }
        let ring = Self.grid(seed: 25) { column, row in
            let inside = screen(column, row)
            let edge = inside && (!screen(column - 1, row) || !screen(column + 1, row) || !screen(column, row - 1) || !screen(column, row + 1))
            return edge ? .nan : inside ? 0.45 : 1.6
        }
        XCTAssertEqual(check.read(ring).verdict, .flat)
        // The full width, the room above and below, holes along both edges.
        let band = Self.grid(seed: 26) { _, row in row == 8 || row == 27 ? .nan : (8..<28).contains(row) ? 0.45 : 1.6 }
        XCTAssertEqual(check.read(band).verdict, .flat)
        // The room in 5 of 30 columns of the middle, a column of holes at the screen's edge.
        let side = Self.grid(seed: 27) { column, _ in column < 14 ? 1.6 : column == 14 ? .nan : 0.45 }
        XCTAssertEqual(check.read(side).verdict, .flat)
        // A real thing with holes round its edge still reads solid.
        let mug = Self.map(seed: 28) { x, y in
            let inside = abs(x) < 0.25 && y > -0.4
            let edge = abs(abs(x) - 0.25) < 0.04 || abs(y + 0.4) < 0.05
            return edge ? .nan : inside ? 0.45 : 0.9
        }
        XCTAssertEqual(check.read(mug).verdict, .solid)
    }

    func testDownsamplingKeepsRealReadingsAndDropsCellsOnAStep() {
        // 96 x 72 down to 48 x 36: 2 x 2 pixels per cell. A screen at 0.45 m, the room at 1.6 m, the
        // screen's edge at x = 41 so the cells at columns 20 straddle it.
        let map = PhotoKeyDepthMap.downsampled(fromWidth: 144, height: 108) { x, _ in x < 61 ? 1.6 : 0.45 }
        XCTAssertEqual(map.width, 48)
        XCTAssertEqual(map.depths.count, 48 * 36)
        XCTAssertEqual(map.depths[5 * 48 + 10], 1.6)
        XCTAssertEqual(map.depths[5 * 48 + 30], 0.45)
        XCTAssertTrue(map.depths[5 * 48 + 20].isNaN)
        // Never an average: no cell holds a depth between the two.
        XCTAssertTrue(map.depths.allSatisfy { $0.isNaN || $0 == 1.6 || $0 == 0.45 })
        // Mostly holes is a hole; a small spread (noise on one surface) is kept as a real reading.
        let holes = PhotoKeyDepthMap.downsampled(fromWidth: 144, height: 108) { x, y in (x + y) % 4 == 0 ? 0.5 : .nan }
        XCTAssertTrue(holes.depths.allSatisfy(\.isNaN))
        let noisy = PhotoKeyDepthMap.downsampled(fromWidth: 144, height: 108) { x, y in 0.5 + Float((x * 7 + y * 3) % 5) * 0.002 }
        XCTAssertTrue(noisy.depths.allSatisfy { $0 >= 0.5 && $0 <= 0.508 })
        // Too small a source gives all holes, not a crash.
        XCTAssertTrue(PhotoKeyDepthMap.downsampled(fromWidth: 10, height: 10) { _, _ in 0.5 }.depths.allSatisfy(\.isNaN))
        // Fewer than 3 x 3 pixels per cell gives all holes: a 2-pixel cell can hold one line of a
        // smoothed edge ramp, a depth on neither side.
        XCTAssertTrue(PhotoKeyDepthMap.downsampled(fromWidth: 96, height: 72) { _, _ in 0.5 }.depths.allSatisfy(\.isNaN))
        XCTAssertTrue(PhotoKeyDepthMap.downsampled(fromWidth: 143, height: 108) { _, _ in 0.5 }.depths.allSatisfy(\.isNaN))
        XCTAssertTrue(PhotoKeyDepthMap.downsampled(fromWidth: 144, height: 108) { _, _ in 0.5 }.depths.allSatisfy { $0 == 0.5 })
        // A framed screen through the whole path, with every straddling cell dropped, reads flat.
        let framed = PhotoKeyDepthMap.downsampled(fromWidth: 480, height: 360) { x, y in
            (100..<380).contains(x) && (80..<280).contains(y) ? 0.45 : 1.6
        }
        XCTAssertEqual(PhotoKeyDepthCheck().read(framed).verdict, .flat)
    }

    func testDownsamplingKeepsNoisyAndSlopingSurfaces() {
        // 256 x 192, like LiDAR, with about a centimetre of noise per pixel: one surface, no step,
        // so every cell is kept, not turned into a hole.
        var noise = Noise(state: 31)
        var pixels = [Float](repeating: 0, count: 256 * 192)
        for i in pixels.indices { pixels[i] = Float(0.6 + noise.normal(0.01)) }
        let noisy = PhotoKeyDepthMap.downsampled(fromWidth: 256, height: 192) { x, y in pixels[y * 256 + x] }
        XCTAssertTrue(noisy.depths.filter(\.isNaN).count < 20)
        // A table seen from 22 degrees above: depth climbs steadily down the frame, no step.
        let table = PhotoKeyDepthMap.downsampled(fromWidth: 256, height: 192) { _, y in 0.4 + 1.2 * Float(191 - y) / 191 }
        XCTAssertTrue(table.depths.allSatisfy { !$0.isNaN })
        // Bad settings or sizes give holes, not a crash.
        XCTAssertTrue(PhotoKeyDepthMap.downsampled(fromWidth: 144, height: 108, stepMetres: .infinity) { _, _ in 0.5 }.depths.allSatisfy(\.isNaN))
        XCTAssertEqual(PhotoKeyDepthMap.downsampled(fromWidth: 144, height: 108, to: 0, by: 36) { _, _ in 0.5 }.depths.count, 0)
        XCTAssertEqual(PhotoKeyDepthMap.downsampled(fromWidth: 4096, height: 4096, to: 2048, by: 36) { _, _ in 0.5 }.depths.count, 0)
    }

    func testDownsamplingDropsLinearRampsAcrossAScreenEdge() {
        // Sensor-sized maps (LiDAR 256x192, dual 640x480) where the sensor smooths a screen's edge
        // into a linear ramp 1 to 3 output cells wide. A framed screen covering ~85% of the middle
        // (10..<38 x 8..<28 on the 48x36 grid, at 0.4 m against a room at 2.0 m) must still read flat.
        let check = PhotoKeyDepthCheck()
        for (sourceWidth, sourceHeight) in [(256, 192), (640, 480)] {
            let cellW = Double(sourceWidth) / 48.0, cellH = Double(sourceHeight) / 36.0
            for (near, far) in [(0.4, 2.0), (0.8, 3.0)] {
                for rampCells in [1.0, 2.0, 3.0] {
                    let halfRampX = rampCells * cellW / 2.0, halfRampY = rampCells * cellH / 2.0
                    // Framed rectangle covering ~85% of the middle (all four edges ramped).
                    let x0 = 10.0 * cellW, x1 = 38.0 * cellW, y0 = 8.0 * cellH, y1 = 28.0 * cellH
                    let framed = PhotoKeyDepthMap.downsampled(fromWidth: sourceWidth, height: sourceHeight) { x, y in
                        let dx = max(x0 - Double(x), Double(x) - x1)
                        let dy = max(y0 - Double(y), Double(y) - y1)
                        let tx = min(1, max(0, (dx + halfRampX) / (2 * halfRampX)))
                        let ty = min(1, max(0, (dy + halfRampY) / (2 * halfRampY)))
                        let t = max(tx, ty)
                        return Float(near + t * (far - near))
                    }
                    XCTAssertEqual(check.read(framed).verdict, .flat)
                    // Straight vertical edge covering ~85% of the middle (x >= 13.5 cells).
                    let edgeX = 13.5 * cellW
                    let straight = PhotoKeyDepthMap.downsampled(fromWidth: sourceWidth, height: sourceHeight) { x, _ in
                        let t = min(1, max(0, (edgeX - Double(x) + halfRampX) / (2 * halfRampX)))
                        return Float(near + t * (far - near))
                    }
                    XCTAssertEqual(check.read(straight).verdict, .flat)
                }
            }
        }
    }

    func testBothKindsOfDepthCanCheckButNoneCant() {
        let template = PhotoKeyTemplate(views: [Self.direction(0), Self.direction(0.1), Self.direction(0.2)])
        for support in [PhotoKeyDepthSupport.lidar, .dualCamera] {
            var attempt = PhotoKeyAttempt(policy: .standard, support: support, template: template)
            for _ in 0..<5 { attempt.add(Self.direction(0.1), depth: .solid) }
            XCTAssertEqual(attempt.decision, .match)
        }
        XCTAssertFalse(PhotoKeyDepthSupport.none.sensesDepth)
    }

    func testExactlyEightyPercentReadsFlat() {
        // The room in 6 of 30 columns of the middle: exactly 20% off the screen, which isn't more than
        // 20%. (A screen whose corners sit inside the middle needs a little more: the median gives a
        // corner cell, with more room than screen round it, the room's depth.)
        let map = Self.grid(seed: 29, sigma: 0) { column, _ in column < 15 ? 1.6 : 0.45 }
        XCTAssertEqual(PhotoKeyDepthCheck().read(map).verdict, .flat)
    }

    func testAPanelJustOverTheLineWithDualCameraNoiseReadsFlat() {
        // 85% of the middle, 1.5% noise like the dual camera's at a metre, the room at 3 m.
        let panel = Self.grid(seed: 23, sigma: 0.015) { column, row in (10..<38).contains(column) && (8..<28).contains(row) ? 1.0 : 3.0 }
        XCTAssertEqual(PhotoKeyDepthCheck().read(panel).verdict, .flat)
    }

    func testDepthCantRefuseAPrintFoldedLikeAnOpenCard() {
        // Another limit the look check has to cover (docs/PHOTO-KEY.md): a print folded down the
        // middle, each half turned 40 degrees to the camera, has real relief.
        // Each half is a plane z = z0 + |X| tan(40°), X = x z tan(30°) 4/3 across the frame.
        let k = tan(40 * Double.pi / 180) * tan(30 * Double.pi / 180) * 4 / 3
        let folded = Self.map(seed: 24) { x, _ in 0.35 / (1 - k * abs(x)) }
        XCTAssertEqual(PhotoKeyDepthCheck().read(folded).verdict, .solid)
    }

    func testDepthSettingsOutOfRangeReadNothing() {
        let flat = Self.map { _, _ in 0.4 }
        for change in [{ (c: inout PhotoKeyDepthCheck) in c.minOffSurfaceShare = 0 }, { $0.minOffSurfaceShare = .nan }, { $0.offSurfaceMetres = 0 },
                       { $0.offSurfaceRelative = .infinity }, { $0.minValidShare = 0 }, { $0.hypotheses = 0 }] {
            var check = PhotoKeyDepthCheck()
            change(&check)
            XCTAssertFalse(check.isValid)
            XCTAssertEqual(check.read(flat).verdict, .unreadable)
        }
        XCTAssertTrue(PhotoKeyDepthCheck().isValid)
    }

    func testDepthCantRefuseAPanelCoveringOnlyPartOfTheMiddle() {
        // The limit the look check has to cover (docs/PHOTO-KEY.md): a panel over 40% of the middle,
        // in front of a wall, is to a depth sensor the same as a flat-faced box there.
        let panel = Self.grid(seed: 7) { column, row in (16..<32).contains(column) && (10..<26).contains(row) ? 0.5 : 1.6 }
        XCTAssertEqual(PhotoKeyDepthCheck().read(panel).verdict, .solid)
    }

    func testTheReadingIsTheSameEveryTime() {
        let check = PhotoKeyDepthCheck()
        let map = Self.map(seed: 11, sigma: 0.02) { x, y in abs(x) < 0.3 && abs(y) < 0.3 ? 0.5 : 1.0 }
        let first = check.read(map)
        for _ in 0..<5 { XCTAssertEqual(check.read(map), first) }
        // An out-of-range middle is clamped, not a crash.
        var wide = check
        wide.centre = 3
        XCTAssertEqual(wide.read(Self.map { _, _ in 0.4 }).verdict, .flat)
        wide.centre = -1
        XCTAssertTrue(wide.read(Self.map { _, _ in 0.4 }).verdict != .solid)
        wide.centre = .nan
        XCTAssertEqual(wide.read(Self.map { _, _ in 0.4 }).verdict, .flat)
    }

    /// Holes that thin out a screen's side of its edge used to let the 3x3 median take the room's
    /// depth there and count as relief (fifth-round review, finding 1). A point is now off only when
    /// its raw reading is off too.
    func testHolesBesideAScreenEdgeDontTurnItSolid() {
        let check = PhotoKeyDepthCheck()
        // A screen at 40 cm over 80% of the middle, the room at 1.2 m in columns 0-14.
        var edge = Self.map(sigma: 0) { x, _ in x < 2 * 15 / 48.0 - 1 ? 1.2 : 0.4 }
        XCTAssertEqual(check.read(edge).verdict, .flat)
        for row in 0..<edge.height {
            edge.depths[row * edge.width + 16] = .nan
            if row % 3 == 0 { edge.depths[row * edge.width + 15] = .nan }
        }
        XCTAssertEqual(check.read(edge).verdict, .flat)
        // A framed screen over 85% of the middle, with holes on the ring just inside its edge and on a
        // third of the edge itself.
        var framed = PhotoKeyDepthMap(width: 48, height: 36, depths: [Float](repeating: 1.2, count: 48 * 36))
        for row in 8...27 { for column in 10...37 { framed.depths[row * 48 + column] = 0.4 } }
        XCTAssertEqual(check.read(framed).verdict, .flat)
        for row in 8...27 {
            for column in 10...37 {
                let ring = min(row - 8, 27 - row, column - 10, 37 - column)
                if ring == 1 || (ring == 0 && (row + column) % 3 == 0) { framed.depths[row * 48 + column] = .nan }
            }
        }
        XCTAssertTrue(check.read(framed).validShare > 0.5)
        XCTAssertEqual(check.read(framed).verdict, .flat)
        // A print bent round (50 cm in the middle, 36 cm at the sides) over 85% of the middle, with
        // every 5th reading passing through to the room. The refit must use the reading that's on the
        // print, or it slides off the bend and the bend reads as relief (sixth-round review).
        var bent = PhotoKeyDepthMap(width: 48, height: 36, depths: [Float](repeating: 1.2, count: 48 * 36))
        for row in 8...27 {
            for column in 10...37 {
                let x = 2 * (Double(column) + 0.5) / 48 - 1
                bent.depths[row * 48 + column] = (row * 48 + column) % 5 == 0 ? 1.2 : Float(1 / (2.0 + 0.8 * x * x))
            }
        }
        XCTAssertEqual(check.read(bent).verdict, .flat)
    }

    func testHolesOrAMalformedMapAreUnreadable() {
        let check = PhotoKeyDepthCheck()
        var holes = Self.map { _, _ in 0.5 }
        for index in holes.depths.indices where index % 3 != 0 { holes.depths[index] = index % 2 == 0 ? .nan : 0 }
        XCTAssertEqual(check.read(holes).verdict, .unreadable)
        XCTAssertEqual(check.read(PhotoKeyDepthMap(width: 4, height: 4, depths: [0.5])).verdict, .unreadable)
        XCTAssertEqual(check.read(PhotoKeyDepthMap(width: 2, height: 2, depths: [0.5, 0.5, 0.5, 0.5])).verdict, .unreadable)
        XCTAssertEqual(check.read(PhotoKeyDepthMap(width: 8, height: 8, depths: [Float](repeating: .infinity, count: 64))).verdict, .unreadable)
    }

    // MARK: Pairing

    func testPairingNeedsDepthSupportThreeSolidViewsAndRealAngles() {
        let policy = PhotoKeyPolicy.standard
        func captures(_ angles: [Double], depth: PhotoKeyDepthVerdict = .solid) -> [PhotoKeyCapture] {
            angles.map { PhotoKeyCapture(feature: Self.direction($0), depth: depth) }
        }
        let good = captures([0, 0.1, 0.2])
        XCTAssertEqual(PhotoKeyEnrolment.template(from: good, policy: policy, support: .none), .failure(.noDepthSupport))
        XCTAssertEqual(PhotoKeyEnrolment.template(from: Array(good.prefix(2)), policy: policy, support: .lidar), .failure(.needsMoreViews))
        XCTAssertEqual(PhotoKeyEnrolment.template(from: captures([0, 0.1, 0.2], depth: .flat), policy: policy, support: .lidar), .failure(.flat))
        var oneUnreadable = good
        oneUnreadable[1].depth = .unreadable
        XCTAssertEqual(PhotoKeyEnrolment.template(from: oneUnreadable, policy: policy, support: .lidar), .failure(.depthUnreadable))
        XCTAssertEqual(PhotoKeyEnrolment.template(from: captures([0, 0.001, 0.002]), policy: policy, support: .lidar), .failure(.anglesTooAlike))
        XCTAssertEqual(PhotoKeyEnrolment.template(from: captures([0, 0.1, 1.5]), policy: policy, support: .lidar), .failure(.notTheSameThing))
        var mixed = good
        mixed[2].feature.revision = 1
        XCTAssertEqual(PhotoKeyEnrolment.template(from: mixed, policy: policy, support: .lidar), .failure(.incomparable))
        XCTAssertEqual(PhotoKeyEnrolment.template(from: good, policy: policy, support: .lidar),
                       .success(PhotoKeyTemplate(views: good.map(\.feature))))
        // Exactly the views asked for: not more.
        XCTAssertEqual(PhotoKeyEnrolment.template(from: captures([0, 0.1, 0.2, 0.3]), policy: policy, support: .lidar), .failure(.needsMoreViews))
        // Two copies of one angle and a third view: every pair must be a different angle.
        XCTAssertEqual(PhotoKeyEnrolment.template(from: captures([0, 0, 0.3]), policy: policy, support: .lidar), .failure(.anglesTooAlike))
        var broken = policy
        broken.enrolmentMaxSpread = .infinity
        XCTAssertEqual(PhotoKeyEnrolment.template(from: good, policy: broken, support: .lidar), .failure(.invalidPolicy))
    }

    func testAPolicyOutOfRangeRefusesEverything() {
        let template = PhotoKeyTemplate(views: [Self.direction(0), Self.direction(0.1), Self.direction(0.2)])
        func decide(_ change: (inout PhotoKeyPolicy) -> Void) -> PhotoKeyDecision {
            var policy = PhotoKeyPolicy.standard
            change(&policy)
            var attempt = PhotoKeyAttempt(policy: policy, support: .lidar, template: template)
            // Five frames that are both wrong and flat.
            for _ in 0..<max(policy.framesPerAttempt, 5) { attempt.add(Self.direction(2.5), depth: .flat) }
            return attempt.decision
        }
        XCTAssertTrue(PhotoKeyPolicy.standard.isValid)
        XCTAssertEqual(decide { $0.matchingFramesRequired = 0 }, .miss(.invalidPolicy))
        XCTAssertEqual(decide { $0.matchingFramesRequired = 6 }, .miss(.invalidPolicy))
        XCTAssertEqual(decide { $0.threshold = .infinity }, .miss(.invalidPolicy))
        XCTAssertEqual(decide { $0.threshold = .nan }, .miss(.invalidPolicy))
        XCTAssertEqual(decide { $0.threshold = 2 }, .miss(.invalidPolicy))
        XCTAssertEqual(decide { $0.framesPerAttempt = 0 }, .miss(.invalidPolicy))
        var policy = PhotoKeyPolicy.standard
        policy.enrolmentViews = 1
        XCTAssertFalse(policy.isValid)
        policy = .standard
        policy.enrolmentMinSpread = policy.enrolmentMaxSpread
        XCTAssertFalse(policy.isValid)
    }

    // MARK: Unlocking

    func testAMatchNeedsEnoughFramesThatBothLookRightAndReadSolid() {
        let policy = PhotoKeyPolicy.standard
        let template = PhotoKeyTemplate(views: [Self.direction(0), Self.direction(0.1), Self.direction(0.2)])
        let right = Self.direction(0.15), wrong = Self.direction(1.4)
        func attempt(_ frames: [(PhotoKeyFeature, PhotoKeyDepthVerdict)], support: PhotoKeyDepthSupport = .lidar) -> PhotoKeyDecision {
            var attempt = PhotoKeyAttempt(policy: policy, support: support, template: template)
            for frame in frames { attempt.add(frame.0, depth: frame.1) }
            return attempt.decision
        }
        let live = [(PhotoKeyFeature, PhotoKeyDepthVerdict)](repeating: (right, .solid), count: 5)
        XCTAssertEqual(attempt(live), .match)
        XCTAssertEqual(attempt(live, support: .none), .miss(.noDepthSupport))
        XCTAssertEqual(attempt(Array(live.prefix(4))), .miss(.notEnoughFrames))
        // The right thing on a screen or a print.
        XCTAssertEqual(attempt(Array(repeating: (right, .flat), count: 5)), .miss(.flat))
        XCTAssertEqual(attempt(Array(repeating: (right, .unreadable), count: 5)), .miss(.depthUnreadable))
        // Depth borrowed from the room while a screen shows the right thing: never 3 frames with both.
        XCTAssertEqual(attempt([(wrong, .solid), (wrong, .solid), (right, .flat), (right, .flat), (right, .flat)]), .miss(.flat))
        XCTAssertEqual(attempt([(wrong, .solid), (wrong, .solid), (wrong, .solid), (right, .flat), (right, .solid)]), .miss(.notTheSameThing))
        // Something else, really there.
        XCTAssertEqual(attempt(Array(repeating: (wrong, .solid), count: 5)), .miss(.notTheSameThing))
        XCTAssertEqual(attempt(Array(repeating: (wrong, .flat), count: 5)), .miss(.flat))
        // Exactly the required number of live matches is enough; one fewer isn't.
        XCTAssertEqual(attempt([(right, .solid), (right, .solid), (right, .solid), (wrong, .solid), (wrong, .solid)]), .match)
        XCTAssertEqual(attempt([(right, .solid), (right, .solid), (right, .flat), (wrong, .solid), (wrong, .solid)]), .miss(.flat))
        // A frame Vision couldn't compare never matches, and says to pair again.
        XCTAssertEqual(attempt(Array(repeating: (Self.direction(0.1, revision: 1), .solid), count: 5)), .miss(.incomparable))
        // A distance exactly at the threshold matches; just over it doesn't.
        let edge = PhotoKeyTemplate(views: [Self.feature([0, 0, 0, 0])])
        func atDistance(_ d: Float) -> PhotoKeyDecision {
            var run = PhotoKeyAttempt(policy: policy, support: .lidar, template: edge)
            for _ in 0..<5 { run.add(Self.feature([d, 0, 0, 0]), depth: .solid) }
            return run.decision
        }
        XCTAssertEqual(atDistance(policy.threshold), .match)
        XCTAssertEqual(atDistance(policy.threshold.nextUp), .miss(.notTheSameThing))
    }

    func testFramesPastTheAttemptAreIgnoredSoAStreamCantFishForALuckyRun() {
        let template = PhotoKeyTemplate(views: [Self.direction(0), Self.direction(0.1), Self.direction(0.2)])
        var attempt = PhotoKeyAttempt(policy: .standard, support: .lidar, template: template)
        for _ in 0..<5 { attempt.add(Self.direction(1.4), depth: .solid) }
        XCTAssertTrue(attempt.isFull)
        for _ in 0..<20 { attempt.add(Self.direction(0.1), depth: .solid) }
        XCTAssertEqual(attempt.distances.count, 5)
        XCTAssertEqual(attempt.decision, .miss(.notTheSameThing))
    }

    func testTheStandardPolicyIsCoherent() {
        let policy = PhotoKeyPolicy.standard
        XCTAssertTrue(policy.matchingFramesRequired * 2 > policy.framesPerAttempt)
        XCTAssertTrue(policy.matchingFramesRequired <= policy.framesPerAttempt)
        XCTAssertTrue(policy.enrolmentViews == 3)
        XCTAssertTrue(policy.enrolmentMinSpread < policy.threshold && policy.threshold < policy.enrolmentMaxSpread)
    }

    func testUnlockTriesEachKeyOnItsOwnAndSaysTheMostHelpfulMiss() {
        let first = PhotoKeyTemplate(views: [Self.direction(0), Self.direction(0.1), Self.direction(0.2)])
        let second = PhotoKeyTemplate(views: [Self.direction(1.4), Self.direction(1.5), Self.direction(1.6)])
        func frames(_ angles: [Double], _ depth: PhotoKeyDepthVerdict = .solid) -> [PhotoKeyFrameReading] {
            angles.map { PhotoKeyFrameReading(feature: Self.direction($0), depth: depth) }
        }
        let policy = PhotoKeyPolicy.standard
        XCTAssertEqual(PhotoKeyUnlock.match(frames([1.5, 1.5, 1.5, 1.5, 1.5]), templates: [first, second], policy: policy, support: .lidar).index, 1)
        XCTAssertEqual(PhotoKeyUnlock.match(frames([0.1, 0.1, 0.1, 0.1, 0.1]), templates: [first, second], policy: policy, support: .lidar).index, 0)
        // Two frames of each key never add up to a match.
        let split = PhotoKeyUnlock.match(frames([0.1, 0.1, 1.5, 1.5, 3.0]), templates: [first, second], policy: policy, support: .lidar)
        XCTAssertNil(split.index)
        XCTAssertEqual(split.decision, .miss(.notTheSameThing))
        // The right look on a screen says flat, even though the other key just doesn't match.
        XCTAssertEqual(PhotoKeyUnlock.match(frames([0.1, 0.1, 0.1, 0.1, 0.1], .flat), templates: [first, second], policy: policy, support: .lidar).decision, .miss(.flat))
        XCTAssertEqual(PhotoKeyUnlock.match(frames([0.1, 0.1, 0.1, 0.1, 0.1]), templates: [], policy: policy, support: .lidar).decision, .miss(.notTheSameThing))
        XCTAssertEqual(PhotoKeyUnlock.match(frames([0.1, 0.1, 0.1, 0.1, 0.1]), templates: [first], policy: policy, support: .none).decision, .miss(.noDepthSupport))
    }

    // MARK: Measurement

    func testRatesCountNilAsRefusedAndPickTheLoosestSafeThreshold() {
        let genuine: [Float?] = [0.1, 0.2, 0.3, nil]
        let impostors: [String: [Float?]] = ["other": [0.25, 0.5, 0.9, nil], "screen": [0.05, 0.1, 0.2, 0.3]]
        XCTAssertEqual(PhotoKeyMeasurement.acceptRate(genuine, threshold: 0.2), 0.5)
        XCTAssertNil(PhotoKeyMeasurement.acceptRate([], threshold: 1))
        let rates = PhotoKeyMeasurement.rates(genuine: genuine, impostors: impostors, thresholds: [0.1, 0.2, 0.3])
        XCTAssertEqual(rates.map(\.falseReject), [0.75, 0.5, 0.25])
        XCTAssertEqual(rates.map { $0.falseAccept["other"] ?? -1 }, [0, 0, 0.25])
        XCTAssertEqual(rates.map { $0.falseAccept["screen"] ?? -1 }, [0.5, 0.75, 1])
        XCTAssertEqual(PhotoKeyMeasurement.loosestThreshold(rates, maxFalseAccept: ["other": 0])?.threshold, 0.2)
        XCTAssertNil(PhotoKeyMeasurement.loosestThreshold(rates, maxFalseAccept: ["screen": 0.1]))
        // A class with no attempts can't meet its ceiling, so it can't let the loosest threshold through.
        let empty = PhotoKeyMeasurement.rates(genuine: genuine, impostors: ["other": []], thresholds: [0.1, 0.9])
        XCTAssertNil(empty[1].falseAccept["other"])
        XCTAssertNil(PhotoKeyMeasurement.loosestThreshold(empty, maxFalseAccept: ["other": 0]))
        XCTAssertEqual(PhotoKeyMeasurement.rates(genuine: [], impostors: [:], thresholds: [0.5]).first?.falseReject, 1)
        XCTAssertEqual(PhotoKeyMeasurement.grid(from: 0.1, to: 0.3, step: 0.1), [0.1, 0.2, 0.3])
        XCTAssertEqual(PhotoKeyMeasurement.grid(from: 0.3, to: 0.1, step: 0.1), [])
    }

    func testTheUpperBoundOnAZeroIsNotZero() {
        // 1 - 0.05^(1/n): about 3/n.
        // (Plain comparisons: the portable XCTest shim has no `accuracy:`.)
        XCTAssertTrue(abs((PhotoKeyMeasurement.upperBound95(count: 0, trials: 72) ?? 0) - (1 - pow(0.05, 1.0 / 72))) < 1e-6)
        XCTAssertTrue(abs((PhotoKeyMeasurement.upperBound95(count: 0, trials: 48) ?? 0) - 0.0605) < 0.0005)
        // 1 of 10: the exact one-sided bound is 0.3942.
        XCTAssertTrue(abs((PhotoKeyMeasurement.upperBound95(count: 1, trials: 10) ?? 0) - 0.3942) < 0.0005)
        XCTAssertEqual(PhotoKeyMeasurement.upperBound95(count: 5, trials: 5), 1)
        XCTAssertNil(PhotoKeyMeasurement.upperBound95(count: 0, trials: 0))
        XCTAssertNil(PhotoKeyMeasurement.upperBound95(count: 3, trials: 2))
        // Large counts don't underflow: 1000 of 2000 is about 0.518.
        XCTAssertTrue(abs((PhotoKeyMeasurement.upperBound95(count: 1000, trials: 2000) ?? 0) - 0.5184) < 0.001)
    }

    func testTheReadoutGivesEachFramesDistanceDepthAndShare() {
        let template = PhotoKeyTemplate(views: [Self.feature([0, 0, 0, 0])])
        let frames = [PhotoKeyFrameReading(feature: Self.feature([0.25, 0, 0, 0]), depth: .solid, offSurface: 0.42),
                      PhotoKeyFrameReading(feature: Self.feature([0, 0], revision: 1), depth: .flat, offSurface: 0)]
        XCTAssertEqual(PhotoKeyFrameReading.readout(frames, templates: [template]), "0.25 solid 42% · – flat 0%")
    }
}
