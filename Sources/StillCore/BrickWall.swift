import Foundation

/// How the wall is drawn. The words VoiceOver says depend on it, because the wall alone has no sky
/// and the glyph has neither sky nor key.
public enum BrickWallStyle: String, CaseIterable, Codable, Sendable {
    /// Sky, meadow and wall. Fills its frame and crops, like the band at the top of the home.
    case scene
    /// The wall alone on whatever is behind it, with its soft ground shadow. Fits its frame.
    case wall
    /// The wall as one flat shape in the foreground style, three bricks wide. For accessory
    /// widgets, the Dynamic Island and anywhere the system tints the drawing. Fits its frame.
    case glyph
}

/// What the brick-wall drawing shows (docs/design/BRAND-SYSTEM.md). A plain value with no app model
/// behind it, so the app, a widget and a Live Activity can all describe the same wall.
///
/// The wall is the protection, the sky is the time of day, a missing brick is a gap to close and the
/// key stands beside the wall. It is never a score: nothing here counts use, and the wall never grows
/// or decays with it.
public struct BrickWallState: Equatable, Hashable, Codable, Sendable {
    /// The sky over the wall.
    public enum Sky: String, CaseIterable, Codable, Sendable {
        /// Blue sky and a high sun: protected.
        case day
        /// Sunrise: onboarding and empty states.
        case dawn
        /// Golden hour, a low sun: tightened.
        case gold
        /// The sun has set and the first stars are out.
        case dusk
        /// Night with the sleeping moon: strict hours.
        case night
        /// Overcast: something is off or couldn't be checked.
        case grey
    }

    /// The wall itself.
    public enum Wall: Equatable, Hashable, Codable, Sendable {
        /// A few loose bricks, before anything is built.
        case pile
        /// The first brick laid.
        case firstBrick
        /// Some whole rows, bottom up (1 to 3).
        case rows(Int)
        /// Three rows: protected.
        case complete
        /// Three rows with this many bricks missing, and one of them lying in the grass. The drawing
        /// shows at most `BrickWallLayout.maximumGaps`; 0 is a whole wall.
        case gap(Int)
        /// Three rows and a fresh row on top: tightened.
        case tightened
        /// One brick lifted out under a small hourglass: the window for deleting apps.
        case lifted
        /// Two bricks gone from the top row and none in the grass: protection is off.
        case broken
    }

    public var sky: Sky
    public var wall: Wall
    /// The key standing at the foot of the wall.
    public var key: Bool
    /// A small pixel bird on the finished wall.
    public var bird: Bool

    public init(sky: Sky = .day, wall: Wall = .complete, key: Bool = false, bird: Bool = false) {
        self.sky = sky
        self.wall = wall
        self.key = key
        self.bird = bird
    }

    /// A whole wall by day.
    public static let day = BrickWallState()
    /// A whole wall at dusk.
    public static let dusk = BrickWallState(sky: .dusk)
    /// A whole wall at night: strict hours.
    public static let night = BrickWallState(sky: .night)
    /// A whole wall at sunrise with its key beside it.
    public static let withKey = BrickWallState(sky: .dawn, key: true)

    /// A wall with `missing` bricks out, for open gaps in the protection check. The count is brought
    /// into what the drawing can show (0 is `.complete`, and never more than
    /// `BrickWallLayout.maximumGaps`), so two states that look the same are equal.
    public static func gap(_ missing: Int = 1, sky: Sky = .day) -> BrickWallState {
        let shown = BrickWallLayout.shownGaps(missing)
        return BrickWallState(sky: sky, wall: shown == 0 ? .complete : .gap(shown))
    }

    /// How many bricks the scene leaves out of the wall.
    public var missingBricks: Int { missingBricks(for: .scene) }

    /// How many bricks a drawing in `style` leaves out of the wall. The glyph is three bricks wide
    /// and shows at most 3 gaps.
    public func missingBricks(for style: BrickWallStyle) -> Int {
        let columns = style == .glyph ? BrickWallLayout.compactColumns : BrickWallLayout.columns
        switch wall {
        case .gap(let count): return BrickWallLayout.shownGaps(count, columns: columns)
        case .lifted: return 1
        case .broken: return 2
        default: return 0
        }
    }

    /// The scene in words. See `spokenDescription(for:)`.
    public var spokenDescription: String { spokenDescription(for: .scene) }

    /// The picture in words, for VoiceOver, in the app's lowercase voice. It says only what a drawing
    /// in `style` shows: the wall alone has no sky, and the glyph has no sky, key, hourglass or
    /// brick colours. It makes no claim about protection; the screen around it says what the state means.
    public func spokenDescription(for style: BrickWallStyle) -> String {
        let missing = missingBricks(for: style)
        let wallWords: String
        switch wall {
        case .pile: wallWords = style == .glyph ? "2 loose bricks" : "a few loose bricks"
        case .firstBrick: wallWords = "the first brick laid"
        case .rows(let count):
            let rows = min(max(count, 0), BrickWallLayout.courses)
            switch rows {
            case 0: wallWords = "no bricks yet"
            case 1: wallWords = "1 row of bricks"
            case BrickWallLayout.courses: wallWords = "a whole brick wall"
            default: wallWords = "\(rows) rows of bricks"
            }
        case .complete: wallWords = "a whole brick wall"
        case .gap: wallWords = Self.gapWords(missing)
        case .tightened: wallWords = style == .glyph ? "a brick wall with an extra row on top" : "a brick wall with a fresh row on top"
        case .lifted: wallWords = style == .glyph ? Self.gapWords(missing) : "a brick wall with 1 brick lifted out under a small hourglass"
        case .broken: wallWords = style == .glyph ? Self.gapWords(missing) : "a brick wall with 2 bricks gone"
        }
        guard style != .glyph else { return wallWords }
        let keyWords = key ? ", with its key beside it" : ""
        guard style == .scene else { return wallWords + keyWords }
        let skyWords: String
        switch sky {
        case .day: skyWords = "under a blue sky"
        case .dawn: skyWords = "at sunrise"
        case .gold: skyWords = "at golden hour"
        case .dusk: skyWords = "at dusk"
        case .night: skyWords = "at night under a sleeping moon"
        case .grey: skyWords = "under an overcast sky"
        }
        return "\(wallWords) \(skyWords)" + keyWords
    }

    private static func gapWords(_ missing: Int) -> String {
        switch missing {
        case 0: return "a whole brick wall"
        case 1: return "a brick wall with 1 brick missing"
        default: return "a brick wall with \(missing) bricks missing"
        }
    }
}

/// How the 350 by 190 scene sits in a frame of another shape (docs/design/BRAND-SYSTEM.md, "Sizes and
/// clear space"). The scene fills its frame and crops. The crop never cuts the wall's foot, and the
/// high sun, the moon, the key and the brick in the grass move so they stay inside the frame.
public enum BrickWallScene {
    public static let width: Double = 350
    public static let height: Double = 190
    /// The wall's centre line and its foot, and how much larger than the unit grid it is drawn.
    public static let wallCentre: Double = 173
    public static let wallFoot: Double = 150
    public static let wallScale: Double = 1.22

    /// The part of the scene a frame shows, in the scene's own units.
    public struct Window: Equatable, Sendable {
        public let minX: Double, minY: Double, width: Double, height: Double
        public var maxX: Double { minX + width }
        public var maxY: Double { minY + height }
        /// Frame points to one scene unit.
        public let scale: Double
    }

    /// The window for a frame: the scene scaled to fill it, centred across. Up and down it is
    /// centred too, unless that would cut the wall's foot; then it slides down to keep 6 units of
    /// grass under the wall.
    public static func window(frameWidth: Double, frameHeight: Double) -> Window {
        guard frameWidth > 0, frameHeight > 0 else { return Window(minX: 0, minY: 0, width: width, height: height, scale: 1) }
        let scale = max(frameWidth / width, frameHeight / height)
        let shownWidth = frameWidth / scale, shownHeight = frameHeight / scale
        var minY = (height - shownHeight) / 2
        let keep = wallFoot + 6
        if minY + shownHeight < keep { minY = min(keep, height) - shownHeight }
        return Window(minX: (width - shownWidth) / 2, minY: max(minY, 0), width: shownWidth, height: shownHeight, scale: scale)
    }

    /// How far the high sun and the moon move down so a short frame doesn't cut them: nothing until
    /// the crop comes within 10 units of them, and never more than 48, which keeps them in the sky.
    public static func skyDrop(in window: Window) -> Double {
        min(max(window.minY - 10, 0), 48)
    }

    /// The x of the middle of the sun or the moon, stepped in from the sides of a narrow frame.
    /// `reach` is how far the body extends either side of its middle, with a little air.
    public static func skyBodyX(_ x: Double, reach: Double, in window: Window) -> Double {
        guard window.width >= reach * 2 else { return window.minX + window.width / 2 }
        return min(max(x, window.minX + reach), window.maxX - reach)
    }

    /// The y of a low sun (dawn or gold), raised clear of the wall when a narrow frame steps it
    /// inward from its resting x. In wide frames (`steppedX == restingX`) it stays at `restingY`.
    public static func lowSunY(restingY: Double, restingX: Double, steppedX: Double, in window: Window) -> Double {
        let lift = min(abs(steppedX - restingX) * 1.5, 32)
        return max(restingY - lift, window.minY + 24)
    }

    /// Duration in seconds of a sky cross-fade (docs/design/DIRECTION.md, "Motion").
    public static let skyFadeDuration: Double = 0.6

    /// Ease-out progress (0 to 1) of a sky cross-fade after `elapsed` seconds.
    public static func skyFadeProgress(elapsed: Double) -> Double {
        let linear = min(max(elapsed / skyFadeDuration, 0), 1)
        return 1 - (1 - linear) * (1 - linear)
    }

    /// The sky a new cross-fade starts from, so a change that interrupts a fade jumps by at most half
    /// the fade (a truly smooth restart would need a third layer).
    /// `previous` is the sky that was set before this change; `fadingFrom` and `progress` describe
    /// the fade still running, if any. The fade restarts from whichever sky shows most: the one
    /// being left while under halfway, the one fading in after that. `nil` means nothing to fade,
    /// because the sky that shows most is already the new one.
    public static func skyFadeOrigin(previous: BrickWallState.Sky, new: BrickWallState.Sky,
                                     fadingFrom: BrickWallState.Sky?, progress: Double) -> BrickWallState.Sky? {
        let origin = (fadingFrom != nil && progress < 0.5) ? fadingFrom! : previous
        return origin == new ? nil : origin
    }

    /// The x of the key's foot. It stands clear of the wall when the frame is wide enough and steps
    /// in front of the wall's end when it isn't.
    public static func keyX(onLeft: Bool, in window: Window) -> Double {
        onLeft ? max(50, window.minX + 28) : min(298, window.maxX - 28)
    }

    /// The x of the middle of the brick lying in the grass, on the right unless `onLeft`.
    public static func lyingBrickX(onLeft: Bool = false, in window: Window) -> Double {
        let reach = (BrickWallLayout.width() / 2 + 41) * wallScale
        return onLeft ? max(wallCentre - reach, window.minX + 22) : min(wallCentre + reach, window.maxX - 22)
    }
}

/// The wall's geometry, in the drawing's own units (docs/design/BRAND-SYSTEM.md): a brick is 28 by
/// 13, mortar is 3, courses are 16 apart, and every other course starts and ends with a half brick.
/// The SVG sources (Native/Design/brand/build_brand.py) use the same numbers.
public enum BrickWallLayout {
    public static let brickWidth: Double = 28
    public static let brickHeight: Double = 13
    public static let mortar: Double = 3
    public static let coursePitch: Double = 16
    /// The wall in a scene: 5 bricks wide, 3 courses high.
    public static let columns = 5
    public static let courses = 3
    /// The small cut for glyphs, where 5 bricks would be too fine.
    public static let compactColumns = 3
    /// The most bricks the drawing ever leaves out. The wall is never shown ruined.
    public static let maximumGaps = 5

    public struct Slot: Equatable, Sendable {
        public let x: Double
        public let width: Double
    }

    /// A brick's place: its course, counted from the ground, and its index along the course.
    public struct Position: Hashable, Sendable {
        public let course: Int
        public let index: Int
        public init(course: Int, index: Int) {
            self.course = course
            self.index = index
        }
    }

    public static var halfBrick: Double { (brickWidth - mortar) / 2 }

    public static func width(columns: Int = columns) -> Double {
        Double(max(columns, 1)) * (brickWidth + mortar) - mortar
    }

    public static func height(courses: Int = courses) -> Double {
        Double(max(courses, 1) - 1) * coursePitch + brickHeight
    }

    /// Where each brick of a course sits, from x = 0. Odd courses start and end with a half brick.
    public static func slots(course: Int, columns: Int = columns) -> [Slot] {
        let columns = max(columns, 1)
        let step = brickWidth + mortar
        if course % 2 == 0 {
            return (0..<columns).map { Slot(x: Double($0) * step, width: brickWidth) }
        }
        let first = halfBrick + mortar
        return [Slot(x: 0, width: halfBrick)]
            + (0..<(columns - 1)).map { Slot(x: first + Double($0) * step, width: brickWidth) }
            + [Slot(x: first + Double(columns - 1) * step, width: halfBrick)]
    }

    /// The number of gaps the drawing shows for `count` open gaps: never negative, never more than
    /// `maximumGaps` (3 in the compact cut).
    public static func shownGaps(_ count: Int, columns: Int = columns) -> Int {
        min(max(count, 0), columns == compactColumns ? compactGaps.count : maximumGaps)
    }

    /// Which bricks leave the wall for `count` gaps. The order is chosen for the picture: gaps open
    /// from the top course, spread out, and only then reach the course below.
    public static func missing(_ count: Int, columns: Int = columns) -> [Position] {
        let shown = shownGaps(count, columns: columns)
        guard shown > 0 else { return [] }
        return columns == compactColumns ? compactGaps[shown - 1] : gaps[shown - 1]
    }

    private static func at(_ course: Int, _ index: Int) -> Position { Position(course: course, index: index) }
    private static let gaps: [[Position]] = [
        [at(2, 2)],
        [at(2, 1), at(2, 3)],
        [at(2, 0), at(2, 2), at(2, 4)],
        [at(2, 0), at(2, 2), at(2, 4), at(1, 2)],
        [at(2, 0), at(2, 2), at(2, 4), at(1, 2), at(1, 3)]
    ]
    private static let compactGaps: [[Position]] = [
        [at(2, 1)],
        [at(2, 0), at(2, 2)],
        [at(2, 0), at(2, 2), at(1, 1)]
    ]
}
