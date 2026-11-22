import XCTest
@testable import StillCore

final class BrickWallTests: XCTestCase {
    func testEvenCoursesAreWholeBricks() {
        let slots = BrickWallLayout.slots(course: 0)
        XCTAssertEqual(slots.count, 5)
        XCTAssertTrue(slots.allSatisfy { $0.width == 28 })
        XCTAssertEqual(slots.map(\.x), [0, 31, 62, 93, 124])
        XCTAssertEqual(slots.last.map { $0.x + $0.width }, BrickWallLayout.width())
    }

    func testOddCoursesStartAndEndWithAHalfBrick() {
        let slots = BrickWallLayout.slots(course: 1)
        XCTAssertEqual(slots.count, 6)
        XCTAssertEqual(slots.first, BrickWallLayout.Slot(x: 0, width: 12.5))
        XCTAssertEqual(slots.last?.width, 12.5)
        XCTAssertEqual(slots[1], BrickWallLayout.Slot(x: 15.5, width: 28))
        // Both kinds of course are the same width, so the wall's ends are straight.
        XCTAssertEqual(slots.last.map { $0.x + $0.width }, BrickWallLayout.width())
    }

    func testEveryJointIsOneMortarWide() {
        for course in 0..<4 {
            for columns in [2, 3, 5] {
                let slots = BrickWallLayout.slots(course: course, columns: columns)
                for (left, right) in zip(slots, slots.dropFirst()) {
                    XCTAssertEqual(right.x - (left.x + left.width), BrickWallLayout.mortar, accuracy: 0.0001)
                }
                XCTAssertEqual(slots.last.map { $0.x + $0.width } ?? 0, BrickWallLayout.width(columns: columns), accuracy: 0.0001)
            }
        }
    }

    func testWallMeasures() {
        XCTAssertEqual(BrickWallLayout.width(), 152)
        XCTAssertEqual(BrickWallLayout.height(), 45)
        XCTAssertEqual(BrickWallLayout.width(columns: 2), 59)
        XCTAssertEqual(BrickWallLayout.height(courses: 2), 29)
        XCTAssertEqual(BrickWallLayout.halfBrick, 12.5)
    }

    func testGapsAreClampedSoTheWallIsNeverRuined() {
        XCTAssertEqual(BrickWallLayout.missing(-3), [])
        XCTAssertEqual(BrickWallLayout.missing(0), [])
        XCTAssertEqual(BrickWallLayout.missing(1).count, 1)
        XCTAssertEqual(BrickWallLayout.missing(9).count, BrickWallLayout.maximumGaps)
        XCTAssertEqual(BrickWallLayout.missing(Int.max).count, BrickWallLayout.maximumGaps)
        XCTAssertEqual(BrickWallLayout.shownGaps(9), 5)
        XCTAssertEqual(BrickWallLayout.shownGaps(9, columns: BrickWallLayout.compactColumns), 3)
        // The bottom course always stands.
        for count in 0...12 {
            XCTAssertFalse(BrickWallLayout.missing(count).contains { $0.course == 0 })
            XCTAssertFalse(BrickWallLayout.missing(count, columns: 3).contains { $0.course == 0 })
        }
    }

    func testEveryGapIsADistinctBrickThatExists() {
        for columns in [BrickWallLayout.columns, BrickWallLayout.compactColumns] {
            for count in 0...8 {
                let missing = BrickWallLayout.missing(count, columns: columns)
                XCTAssertEqual(Set(missing).count, missing.count)
                XCTAssertEqual(missing.count, BrickWallLayout.shownGaps(count, columns: columns))
                for position in missing {
                    XCTAssertTrue((0..<BrickWallLayout.courses).contains(position.course))
                    XCTAssertTrue(BrickWallLayout.slots(course: position.course, columns: columns).indices.contains(position.index))
                }
            }
        }
    }

    func testOneGapIsTheMiddleOfTheTopCourse() {
        XCTAssertEqual(BrickWallLayout.missing(1), [BrickWallLayout.Position(course: 2, index: 2)])
        XCTAssertEqual(BrickWallLayout.missing(1, columns: 3), [BrickWallLayout.Position(course: 2, index: 1)])
    }

    func testNamedStates() {
        XCTAssertEqual(BrickWallState.day, BrickWallState(sky: .day, wall: .complete, key: false, bird: false))
        XCTAssertEqual(BrickWallState.dusk.sky, .dusk)
        XCTAssertEqual(BrickWallState.night.sky, .night)
        XCTAssertTrue(BrickWallState.withKey.key)
        XCTAssertEqual(BrickWallState.gap(2).wall, .gap(2))
        XCTAssertEqual(BrickWallState.gap(2, sky: .night).sky, .night)
        XCTAssertEqual(BrickWallState.gap().wall, .gap(1))
    }

    func testGapShorthandKeepsStatesThatLookTheSameEqual() {
        XCTAssertEqual(BrickWallState.gap(0), .day)
        XCTAssertEqual(BrickWallState.gap(-4), .day)
        XCTAssertEqual(BrickWallState.gap(40), .gap(5))
        XCTAssertEqual(BrickWallState.gap(0, sky: .night), .night)
    }

    func testEachStyleSaysOnlyWhatItDraws() {
        // The wall alone has no sky.
        XCTAssertEqual(BrickWallState.night.spokenDescription(for: .wall), "a whole brick wall")
        XCTAssertEqual(BrickWallState.withKey.spokenDescription(for: .wall), "a whole brick wall, with its key beside it")
        XCTAssertEqual(BrickWallState.gap(4, sky: .dusk).spokenDescription(for: .wall), "a brick wall with 4 bricks missing")
        XCTAssertEqual(BrickWallState(wall: .lifted).spokenDescription(for: .wall), "a brick wall with 1 brick lifted out under a small hourglass")
        // The glyph has no sky, key, hourglass or brick colours, and shows at most 3 gaps.
        XCTAssertEqual(BrickWallState.night.spokenDescription(for: .glyph), "a whole brick wall")
        XCTAssertEqual(BrickWallState.withKey.spokenDescription(for: .glyph), "a whole brick wall")
        XCTAssertEqual(BrickWallState.gap(5).spokenDescription(for: .glyph), "a brick wall with 3 bricks missing")
        XCTAssertEqual(BrickWallState(wall: .gap(9)).spokenDescription(for: .glyph), "a brick wall with 3 bricks missing")
        XCTAssertEqual(BrickWallState(wall: .lifted).spokenDescription(for: .glyph), "a brick wall with 1 brick missing")
        XCTAssertEqual(BrickWallState(wall: .broken).spokenDescription(for: .glyph), "a brick wall with 2 bricks missing")
        XCTAssertEqual(BrickWallState(wall: .pile).spokenDescription(for: .glyph), "2 loose bricks")
        XCTAssertEqual(BrickWallState(sky: .gold, wall: .tightened).spokenDescription(for: .glyph), "a brick wall with an extra row on top")
        XCTAssertEqual(BrickWallState.gap(5).missingBricks(for: .glyph), 3)
        XCTAssertEqual(BrickWallState.gap(5).missingBricks(for: .wall), 5)
        // The scene is the default.
        XCTAssertEqual(BrickWallState.night.spokenDescription(for: .scene), BrickWallState.night.spokenDescription)
        for style in BrickWallStyle.allCases where style != .scene {
            for sky in BrickWallState.Sky.allCases {
                let words = BrickWallState(sky: sky).spokenDescription(for: style)
                for skyWord in ["sky", "night", "moon", "sunrise", "dusk", "golden"] { XCTAssertFalse(words.contains(skyWord), words) }
            }
        }
    }

    func testAFrameOfTheScenesOwnShapeShowsAllOfIt() {
        let window = BrickWallScene.window(frameWidth: 350, frameHeight: 190)
        XCTAssertEqual(window, BrickWallScene.Window(minX: 0, minY: 0, width: 350, height: 190, scale: 1))
        XCTAssertEqual(BrickWallScene.skyDrop(in: window), 0)
        XCTAssertEqual(BrickWallScene.keyX(onLeft: true, in: window), 50)
        XCTAssertEqual(BrickWallScene.keyX(onLeft: false, in: window), 298)
        // The brick in the grass is where the app has always drawn it: 117 wall units right of centre.
        XCTAssertEqual((BrickWallScene.lyingBrickX(in: window) - BrickWallScene.wallCentre) / BrickWallScene.wallScale, 117, accuracy: 0.0001)
        let doubled = BrickWallScene.window(frameWidth: 700, frameHeight: 380)
        XCTAssertEqual(doubled.scale, 2)
        XCTAssertEqual(doubled.width, 350)
    }

    func testAnOrdinaryBandIsCentredAndDropsSkyWhenShort() {
        // 390 by 190 stays centred with zero sky drop, matching the earlier app drawing.
        let standard = BrickWallScene.window(frameWidth: 390, frameHeight: 190)
        XCTAssertEqual(standard.minY, (190 - standard.height) / 2, accuracy: 0.0001)
        XCTAssertEqual(standard.minX, (350 - standard.width) / 2, accuracy: 0.0001)
        XCTAssertEqual(BrickWallScene.skyDrop(in: standard), 0)
        // Shorter bands (390 by 180, and 390 by 140 at AX5) stay vertically centred while dropping
        // the moon and high sun into view so the top edge doesn't clip them.
        for height in [180.0, 140] {
            let window = BrickWallScene.window(frameWidth: 390, frameHeight: height)
            XCTAssertEqual(window.minY, (190 - window.height) / 2, accuracy: 0.0001, "height \(height)")
            XCTAssertEqual(window.minX, (350 - window.width) / 2, accuracy: 0.0001)
            let drop = BrickWallScene.skyDrop(in: window)
            XCTAssertGreaterThan(drop, 0, "height \(height)")
            XCTAssertGreaterThanOrEqual(22 + drop, window.minY, "height \(height)")
        }
    }

    func testSkyFadeProgressFollowsEaseOutCurve() {
        XCTAssertEqual(BrickWallScene.skyFadeProgress(elapsed: -0.2), 0, accuracy: 0.0001)
        XCTAssertEqual(BrickWallScene.skyFadeProgress(elapsed: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(BrickWallScene.skyFadeProgress(elapsed: BrickWallScene.skyFadeDuration / 2), 0.75, accuracy: 0.0001)
        XCTAssertEqual(BrickWallScene.skyFadeProgress(elapsed: BrickWallScene.skyFadeDuration), 1, accuracy: 0.0001)
        XCTAssertEqual(BrickWallScene.skyFadeProgress(elapsed: 2.0), 1, accuracy: 0.0001)
    }

    func testAnInterruptedSkyFadeRestartsFromTheSkyThatShowsMost() {
        // No fade running: fade from the sky that was set.
        XCTAssertEqual(BrickWallScene.skyFadeOrigin(previous: .day, new: .night, fadingFrom: nil, progress: 1), .day)
        // Day to night, interrupted early by dusk: day still shows most, so dusk fades in over day.
        XCTAssertEqual(BrickWallScene.skyFadeOrigin(previous: .night, new: .dusk, fadingFrom: .day, progress: 0.3), .day)
        // Interrupted late: night shows most, so dusk fades in over night.
        XCTAssertEqual(BrickWallScene.skyFadeOrigin(previous: .night, new: .dusk, fadingFrom: .day, progress: 0.7), .night)
        // Day to night, back to day early: day already shows most, so there is no flash of night.
        XCTAssertNil(BrickWallScene.skyFadeOrigin(previous: .night, new: .day, fadingFrom: .day, progress: 0.2))
        // Back to day late: night shows most, so day fades in over it.
        XCTAssertEqual(BrickWallScene.skyFadeOrigin(previous: .night, new: .day, fadingFrom: .day, progress: 0.8), .night)
    }

    func testLowSunLiftsClearOfWallInNarrowFrames() {
        let whole = BrickWallScene.window(frameWidth: 350, frameHeight: 190)
        XCTAssertEqual(BrickWallScene.lowSunY(restingY: 98, restingX: 268, steppedX: 268, in: whole), 98)
        let square = BrickWallScene.window(frameWidth: 160, frameHeight: 160)
        let dawnX = BrickWallScene.skyBodyX(268, reach: 20, in: square)
        let dawnY = BrickWallScene.lowSunY(restingY: 98, restingX: 268, steppedX: dawnX, in: square)
        XCTAssertLessThan(dawnY + 18, 94)
        let goldX = BrickWallScene.skyBodyX(46, reach: 20, in: square)
        let goldY = BrickWallScene.lowSunY(restingY: 96, restingX: 46, steppedX: goldX, in: square)
        XCTAssertLessThan(goldY, 70)
    }

    func testAShortStripKeepsTheWallsFootAndDropsTheMoonIntoView() {
        let window = BrickWallScene.window(frameWidth: 390, frameHeight: 100)
        // Centred, the strip would end above the wall's foot. It slides down to keep grass under it.
        XCTAssertEqual(window.maxY, BrickWallScene.wallFoot + 6, accuracy: 0.0001)
        XCTAssertGreaterThan(window.minY, (190 - window.height) / 2)
        // The moon's top edge is at 22 before it drops; afterwards it is inside the window.
        let drop = BrickWallScene.skyDrop(in: window)
        XCTAssertGreaterThan(drop, 0)
        XCTAssertLessThanOrEqual(drop, 48)
        XCTAssertGreaterThanOrEqual(22 + drop + 6, window.minY)
    }

    func testTheWindowNeverLeavesTheScene() {
        for (width, height) in [(390.0, 100.0), (390, 60), (160, 160), (120, 300), (1000, 80), (0, 0), (-5, 20)] {
            let window = BrickWallScene.window(frameWidth: width, frameHeight: height)
            XCTAssertGreaterThanOrEqual(window.minX, -0.0001)
            XCTAssertGreaterThanOrEqual(window.minY, -0.0001)
            XCTAssertLessThanOrEqual(window.maxX, 350.0001)
            XCTAssertLessThanOrEqual(window.maxY, 190.0001)
            XCTAssertGreaterThan(window.scale, 0)
        }
    }

    func testInASquareFrameTheKeyAndTheLooseBrickStepInside() {
        let window = BrickWallScene.window(frameWidth: 160, frameHeight: 160)
        XCTAssertEqual(window.width, 190, accuracy: 0.0001)
        // The key is 28 units to its edge and the brick 22: both are inside the window, on either side.
        XCTAssertGreaterThanOrEqual(BrickWallScene.keyX(onLeft: true, in: window) - 28, window.minX - 0.0001)
        XCTAssertLessThanOrEqual(BrickWallScene.keyX(onLeft: false, in: window) + 28, window.maxX + 0.0001)
        XCTAssertLessThanOrEqual(BrickWallScene.lyingBrickX(in: window) + 22, window.maxX + 0.0001)
        XCTAssertGreaterThanOrEqual(BrickWallScene.lyingBrickX(onLeft: true, in: window) - 22, window.minX - 0.0001)
        // The whole wall (152 units, drawn 22% larger) is inside it too.
        let halfWall = BrickWallLayout.width() / 2 * BrickWallScene.wallScale
        XCTAssertGreaterThanOrEqual(BrickWallScene.wallCentre - halfWall, window.minX)
        XCTAssertLessThanOrEqual(BrickWallScene.wallCentre + halfWall, window.maxX)
        XCTAssertEqual(BrickWallScene.skyDrop(in: window), 0)
    }

    func testTheSunAndMoonStepInFromTheSidesOfANarrowFrame() {
        let whole = BrickWallScene.window(frameWidth: 350, frameHeight: 190)
        // In the scene's own shape nothing moves: the moon is at 282, the suns at 284, 268 and 46.
        XCTAssertEqual(BrickWallScene.skyBodyX(282, reach: 22, in: whole), 282)
        XCTAssertEqual(BrickWallScene.skyBodyX(284, reach: 34, in: whole), 284)
        XCTAssertEqual(BrickWallScene.skyBodyX(268, reach: 20, in: whole), 268)
        XCTAssertEqual(BrickWallScene.skyBodyX(46, reach: 20, in: whole), 46)
        let square = BrickWallScene.window(frameWidth: 160, frameHeight: 160)
        for (x, reach) in [(282.0, 22.0), (284, 34), (268, 20), (46, 20)] {
            let stepped = BrickWallScene.skyBodyX(x, reach: reach, in: square)
            XCTAssertGreaterThanOrEqual(stepped - reach, square.minX - 0.0001)
            XCTAssertLessThanOrEqual(stepped + reach, square.maxX + 0.0001)
        }
        // A frame narrower than the body centres it instead of crossing over.
        let sliver = BrickWallScene.window(frameWidth: 30, frameHeight: 190)
        XCTAssertEqual(BrickWallScene.skyBodyX(284, reach: 34, in: sliver), sliver.minX + sliver.width / 2, accuracy: 0.0001)
    }

    func testMissingBricksFollowsTheDrawing() {
        XCTAssertEqual(BrickWallState.day.missingBricks, 0)
        XCTAssertEqual(BrickWallState(wall: .gap(0)).missingBricks, 0)
        XCTAssertEqual(BrickWallState.gap(3).missingBricks, 3)
        XCTAssertEqual(BrickWallState(wall: .gap(40)).missingBricks, 5)
        XCTAssertEqual(BrickWallState(wall: .gap(-1)).missingBricks, 0)
        XCTAssertEqual(BrickWallState(wall: .broken).missingBricks, 2)
        XCTAssertEqual(BrickWallState(wall: .lifted).missingBricks, 1)
        XCTAssertEqual(BrickWallState(wall: .tightened).missingBricks, 0)
    }

    func testSpokenDescriptions() {
        XCTAssertEqual(BrickWallState.day.spokenDescription, "a whole brick wall under a blue sky")
        XCTAssertEqual(BrickWallState.dusk.spokenDescription, "a whole brick wall at dusk")
        XCTAssertEqual(BrickWallState.night.spokenDescription, "a whole brick wall at night under a sleeping moon")
        XCTAssertEqual(BrickWallState.gap(1).spokenDescription, "a brick wall with 1 brick missing under a blue sky")
        XCTAssertEqual(BrickWallState.gap(2, sky: .grey).spokenDescription, "a brick wall with 2 bricks missing under an overcast sky")
        XCTAssertEqual(BrickWallState(wall: .gap(0)).spokenDescription, BrickWallState.day.spokenDescription)
        XCTAssertEqual(BrickWallState(wall: .gap(12)).spokenDescription, "a brick wall with 5 bricks missing under a blue sky")
        XCTAssertEqual(BrickWallState.withKey.spokenDescription, "a whole brick wall at sunrise, with its key beside it")
        XCTAssertEqual(BrickWallState(sky: .gold, wall: .tightened).spokenDescription, "a brick wall with a fresh row on top at golden hour")
        XCTAssertEqual(BrickWallState(sky: .dawn, wall: .pile).spokenDescription, "a few loose bricks at sunrise")
        XCTAssertEqual(BrickWallState(wall: .rows(1)).spokenDescription, "1 row of bricks under a blue sky")
        XCTAssertEqual(BrickWallState(wall: .rows(2)).spokenDescription, "2 rows of bricks under a blue sky")
        XCTAssertEqual(BrickWallState(wall: .rows(7)).spokenDescription, "a whole brick wall under a blue sky")
    }

    /// The voice is lowercase with no shame, score or streak words, and no full stop to trip VoiceOver.
    func testDescriptionsKeepTheVoice() {
        let walls: [BrickWallState.Wall] = [.pile, .firstBrick, .rows(0), .rows(1), .rows(2), .rows(3), .complete, .gap(0), .gap(1), .gap(4), .tightened, .lifted, .broken]
        for sky in BrickWallState.Sky.allCases {
            for wall in walls {
                for key in [false, true] {
                    for style in BrickWallStyle.allCases {
                        let words = BrickWallState(sky: sky, wall: wall, key: key).spokenDescription(for: style)
                        XCTAssertEqual(words, words.lowercased())
                        XCTAssertFalse(words.contains("!"))
                        XCTAssertFalse(words.hasSuffix("."))
                        for banned in ["streak", "score", "level", "failed", "slipped", "broken", "ruin"] {
                            XCTAssertFalse(words.contains(banned), "\(words) says \(banned)")
                        }
                    }
                }
            }
        }
    }

    func testStateRoundTripsThroughCodable() throws {
        let states = [BrickWallState.day, .night, .withKey, .gap(3, sky: .dusk), BrickWallState(sky: .gold, wall: .tightened, bird: true), BrickWallState(wall: .rows(2))]
        for state in states {
            let data = try JSONEncoder().encode(state)
            XCTAssertEqual(try JSONDecoder().decode(BrickWallState.self, from: data), state)
        }
    }
}
