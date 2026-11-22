import SwiftUI
// A target that compiles Sources/StillCore/BrickWall.swift itself, instead of linking StillCore (a
// widget extension may), sets STILL_BRICK_WALL_STANDALONE. This file and that one are then all it needs.
#if !STILL_BRICK_WALL_STANDALONE
import StillCore
#endif

/// The one brick-wall drawing (docs/design/BRAND-SYSTEM.md): a small brick wall under a sky that
/// shows the time of day. Everything that draws the wall uses this view; nobody copies the art.
///
///     BrickWallView(.day)                                  // the scene, filling its frame
///     BrickWallView(.night).brickWallFrame(.band)          // a band across a screen
///     BrickWallView(.gap(2), style: .wall)                 // the wall alone, no sky
///     BrickWallView(.day, style: .glyph)                   // one colour, for accessory widgets
///     BrickWallView(.withKey, label: "")                   // decoration: hidden from VoiceOver
///
/// - `state` is a `BrickWallState` (StillCore): a sky (day, dawn, gold, dusk, night, grey), a wall
///   (complete, gap(n), tightened and the building-up states) and whether the key stands beside it.
/// - `style`: `.scene` fills and crops like a photograph; `.wall` and `.glyph` fit inside the frame.
///   The scene keeps the wall's foot, the sun, the moon and the key inside any frame from a square to
///   a wide band (StillCore `BrickWallScene`); narrower than a square, use `.wall`.
/// - `label`: what VoiceOver says. `nil` says `state.spokenDescription(for: style)`, which names only
///   what that style draws; an empty string hides the drawing as decoration.
/// - `animated`: pass `false` where nothing can move (widgets, Live Activities, snapshots). Reduce
///   Motion always stills it, whatever is passed.
/// - `laidAt`: when the top row was laid, so it drops in brick by brick (onboarding).
///
/// It has no app model behind it and reads only the environment (colour scheme, Reduce Motion, scene
/// phase), so an extension can compile this file with StillCore's BrickWall.swift. Colours are the
/// scene tokens below, light and dark. The wall never grows or decays with use, and nothing here is a score.
struct BrickWallView: View {
    /// `.scene`, `.wall` or `.glyph` (StillCore `BrickWallStyle`).
    typealias Style = BrickWallStyle

    /// How large the drawing is, following Dynamic Type. See `brickWallFrame(_:)`.
    enum Size: Equatable {
        /// A band across the screen: 190 pt tall, and 140 pt at accessibility sizes so the words keep the room.
        case band
        /// Beside a line of text: as tall as that text style's line, growing with Dynamic Type.
        case inline(Font.TextStyle)
    }

    var state: BrickWallState
    var style: Style
    var label: String?
    var animated: Bool
    var laidAt: Date?

    init(_ state: BrickWallState = .day, style: Style = .scene, label: String? = nil, animated: Bool = true, laidAt: Date? = nil) {
        self.state = state
        self.style = style
        self.label = label
        self.animated = animated
        self.laidAt = laidAt
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @State private var visible = false
    /// A row is dropping in (about 0.7 s): the timer runs smoothly until it has landed.
    @State private var settling = false
    /// The sky being left and when the change started, while the new sky fades in over it.
    @State private var fadingFrom: BrickWallState.Sky? = nil
    @State private var fadeStart: Date? = nil

    var body: some View {
        let fading = fadingFrom != nil && fadeStart != nil
        BrickWallCanvas(state: state, style: style, laidAt: laidAt, moves: moves,
                        paused: !(state.sky != .grey || settling || fading) || !visible || scenePhase != .active,
                        settling: settling, fadingFrom: fadingFrom, fadeStart: fadeStart)
            // A change of appearance redraws even a paused scene.
            .id(colorScheme)
            .modifier(BrickWallFit(style: style, aspect: BrickWallDrawing(state: state, style: style).box))
            .onAppear { visible = true }
            .onDisappear { visible = false }
            .onChange(of: state.sky) { old, new in
                // The new sky fades in over the old one, which stays whole underneath, so the page
                // never shows through. Under Reduce Motion, or where nothing moves, it simply changes.
                // A change during a fade starts again from the sky that shows most, so it jumps by at most half.
                guard moves else { fadingFrom = nil; fadeStart = nil; return }
                let progress = fadeStart.map { BrickWallScene.skyFadeProgress(elapsed: Date().timeIntervalSince($0)) } ?? 1
                fadingFrom = BrickWallScene.skyFadeOrigin(previous: old, new: new, fadingFrom: fadingFrom, progress: progress)
                fadeStart = fadingFrom == nil ? nil : Date()
            }
            .onChange(of: moves) { _, allowed in
                if !allowed { fadingFrom = nil; fadeStart = nil }
            }
            .task(id: fadeStart) {
                guard let start = fadeStart else { return }
                let remaining = BrickWallMotion.skyDuration + 0.05 - Date().timeIntervalSince(start)
                if remaining > 0 {
                    do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) } catch { return }
                }
                fadingFrom = nil
                fadeStart = nil
            }
            .task(id: laidAt) {
                // Nothing to drop (no row, a row already landed, or nothing may move): make sure the
                // fast timer is off, even if an older row was cancelled before it landed.
                guard moves, let laidAt, Date().timeIntervalSince(laidAt) < 1.5 else { settling = false; return }
                settling = true
                // A newer row cancels this one; it keeps the timer running until that row lands.
                let remaining = 1.5 - Date().timeIntervalSince(laidAt)
                do { try await Task.sleep(nanoseconds: UInt64(max(remaining, 0) * 1_000_000_000)) } catch { return }
                settling = false
            }
            .accessibilityIgnoresInvertColors(style != .glyph)
            .modifier(BrickWallAccessibility(label: label ?? state.spokenDescription(for: style)))
    }

    /// Whether anything may move at all: only the scene, only when asked, never under Reduce Motion.
    private var moves: Bool { animated && style == .scene && !reduceMotion }
}

/// The canvas. A sky cross-fade is driven from `timeline.date` so it always runs reliably, even when
/// transitioning to or from `.grey`.
private struct BrickWallCanvas: View {
    let state: BrickWallState
    let style: BrickWallView.Style
    let laidAt: Date?
    let moves: Bool
    let paused: Bool
    let settling: Bool
    let fadingFrom: BrickWallState.Sky?
    let fadeStart: Date?

    var body: some View {
        if moves {
            // A row dropping in or a sky cross-fade runs at 30 frames a second and the stars' twinkle
            // at 12; elsewhere only the clouds drift, so once a second is enough. Nothing runs off
            // screen or in the background.
            let interval = (settling || fadeStart != nil) ? 1.0 / 30 : (state.sky == .night || state.sky == .dusk ? 1.0 / 12 : 1)
            TimelineView(.animation(minimumInterval: interval, paused: paused)) { timeline in
                Canvas { context, size in
                    let fade = fadeStart.map { BrickWallScene.skyFadeProgress(elapsed: timeline.date.timeIntervalSince($0)) } ?? 1
                    BrickWallDrawing(state: state, style: style, time: timeline.date.timeIntervalSinceReferenceDate,
                                     laying: laidAt.map { timeline.date.timeIntervalSince($0) },
                                     fadingFrom: fade < 1 ? fadingFrom : nil, fade: fade).draw(in: &context, size: size)
                }
            }
        } else {
            Canvas { context, size in
                BrickWallDrawing(state: state, style: style).draw(in: &context, size: size)
            }
        }
    }
}

extension View {
    /// Sizes a `BrickWallView` so it follows Dynamic Type: a band that gives way to the words at
    /// accessibility sizes, or a drawing as tall as a line of text that grows with it.
    func brickWallFrame(_ size: BrickWallView.Size) -> some View {
        modifier(BrickWallFrame(size: size))
    }
}

private struct BrickWallFrame: ViewModifier {
    let size: BrickWallView.Size
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric private var line: CGFloat

    init(size: BrickWallView.Size) {
        self.size = size
        if case .inline(let style) = size {
            _line = ScaledMetric(wrappedValue: Self.lineHeight(style), relativeTo: style)
        } else {
            _line = ScaledMetric(wrappedValue: 22)
        }
    }

    /// The line height of each text style at the default (Large) size, from Apple's type ramp.
    static func lineHeight(_ style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 41
        case .title: 34
        case .title2: 28
        case .title3: 25
        case .body, .headline: 22
        case .callout: 21
        case .subheadline: 20
        case .footnote: 18
        case .caption: 16
        case .caption2: 13
        default: 22
        }
    }

    func body(content: Content) -> some View {
        switch size {
        case .band: content.frame(maxWidth: .infinity).frame(height: typeSize.isAccessibilitySize ? 140 : 190)
        case .inline: content.frame(height: line)
        }
    }
}

/// The scene fills and clips; the wall and the glyph keep their shape inside the frame.
private struct BrickWallFit: ViewModifier {
    let style: BrickWallView.Style
    let aspect: CGSize
    func body(content: Content) -> some View {
        if style == .scene {
            content.clipped()
        } else {
            content.aspectRatio(aspect.width / aspect.height, contentMode: .fit)
        }
    }
}

private struct BrickWallAccessibility: ViewModifier {
    let label: String
    func body(content: Content) -> some View {
        if label.isEmpty {
            content.accessibilityHidden(true)
        } else {
            content.accessibilityElement().accessibilityLabel(label).accessibilityAddTraits(.isImage)
        }
    }
}

enum BrickWallMotion {
    /// The sky changing, for example from day to night when strict hours begin.
    static let skyDuration: Double = BrickWallScene.skyFadeDuration
    static let sky = Animation.easeOut(duration: skyDuration)
    /// One brick falling into place; bricks in a row start 80 ms apart.
    static let brickDrop: Double = 0.3
    static let brickStagger: Double = 0.08
}

// MARK: Tokens

/// The scene's colours, one palette per sky, light and dark (docs/design/BRAND-SYSTEM.md). Flat
/// layers, no gradients. Used only by the brick-wall drawings; none of these is a status.
struct BrickWallPalette {
    let sky: [Color]          // three bands, top to horizon
    let sun: Color, halo: Color
    let cloud: Color, cloudShade: Color
    let hills: [Color]        // far, middle, near
    let grass: Color
    let bricks: [Color]       // three bricks' faces
    let brickShade: Color, brickLight: Color, freshBrick: Color

    static func scene(_ sky: BrickWallState.Sky) -> BrickWallPalette {
        switch sky {
        case .day: return day
        case .dawn: return dawn
        case .gold: return gold
        case .dusk: return dusk
        case .night: return night
        case .grey: return grey
        }
    }

    private static func c(_ light: UInt32, _ dark: UInt32) -> Color { adaptive(light: light, dark: dark) }
    private static let dayBricks = [c(0xC2502F, 0xA9472C), c(0xB0432A, 0x964029), c(0xCF6243, 0xB85A3E)]
    private static let shade = c(0x8E3520, 0x6E2A19), light = c(0xF0A487, 0xE58E70), fresh = c(0xEE9A7C, 0xC9775B)
    static let day = BrickWallPalette(sky: [c(0xBFD8FF, 0x1F2F57), c(0xD2E4FF, 0x283B69), c(0xE4EFFF, 0x33497C)],
                                      sun: c(0xFFD27A, 0xE9C46A), halo: c(0xFFF0C9, 0x3E4E78),
                                      cloud: c(0xFFFFFF, 0x46578A), cloudShade: c(0xE3ECF9, 0x3A4A7C),
                                      hills: [c(0xCBE6D7, 0x22403A), c(0xB4DCC2, 0x1D3A2E), c(0xC9EAD3, 0x25483A)], grass: c(0x7DBB93, 0x3B7055),
                                      bricks: dayBricks, brickShade: shade, brickLight: light, freshBrick: fresh)
    static let dawn = BrickWallPalette(sky: [c(0xFFD4C2, 0x2C2340), c(0xFFE2D2, 0x3A2C4C), c(0xFFEFE4, 0x4A3757)],
                                       sun: c(0xFFBE7A, 0xE8A06A), halo: c(0xFFE3C4, 0x5A3F5A),
                                       cloud: c(0xFFF8F2, 0x5A4868), cloudShade: c(0xFBE3D6, 0x4A3A5A),
                                       hills: [c(0xE2E6CC, 0x2C3A34), c(0xCFE2C0, 0x26372E), c(0xDCEDCF, 0x2E4437)], grass: c(0x97BF8E, 0x4A6E55),
                                       bricks: dayBricks, brickShade: shade, brickLight: light, freshBrick: fresh)
    static let gold = BrickWallPalette(sky: [c(0xFFC7A0, 0x4A2C36), c(0xFFD8BA, 0x5A3640), c(0xFFE8D4, 0x6B434A)],
                                       sun: c(0xFFAE52, 0xE9A15A), halo: c(0xFFD9AE, 0x6E4A48),
                                       cloud: c(0xFFF3E8, 0x7A5858), cloudShade: c(0xF8DCC8, 0x664848),
                                       hills: [c(0xE4E0BC, 0x3A3B2C), c(0xD2DFB2, 0x323A28), c(0xE0EBC4, 0x3B4630)], grass: c(0xA3BE80, 0x66764A),
                                       bricks: dayBricks, brickShade: shade, brickLight: light, freshBrick: fresh)
    /// The sun has set: lilac down to peach, and the first stars.
    static let dusk = BrickWallPalette(sky: [c(0xCBC2F4, 0x221E46), c(0xE4D5F6, 0x33274F), c(0xFFDCCB, 0x4D3258)],
                                       sun: .clear, halo: .clear,
                                       cloud: c(0xFBF0F6, 0x4B3D66), cloudShade: c(0xE6D3E8, 0x3D3157),
                                       hills: [c(0xC9D6D6, 0x26333B), c(0xB2CCC3, 0x20302F), c(0xC4DBCD, 0x293F3A)], grass: c(0x7FAA93, 0x46685A),
                                       bricks: dayBricks, brickShade: shade, brickLight: light, freshBrick: fresh)
    static let grey = BrickWallPalette(sky: [c(0xCDD2DA, 0x1F232B), c(0xD9DDE3, 0x272C35), c(0xE5E8EC, 0x30353F)],
                                       sun: .clear, halo: .clear,
                                       cloud: c(0xF1F2F4, 0x3C424D), cloudShade: c(0xC9CED6, 0x323842),
                                       hills: [c(0xCFD8D2, 0x26302B), c(0xBCCCC2, 0x212A25), c(0xCCD9D0, 0x29342E)], grass: c(0x94A99C, 0x43574B),
                                       bricks: dayBricks, brickShade: shade, brickLight: light, freshBrick: fresh)
    static let night = BrickWallPalette(sky: [c(0x111932, 0x0A0F22), c(0x172140, 0x0F1630), c(0x1E2A4D, 0x141D3C)],
                                        sun: .clear, halo: .clear, cloud: .clear, cloudShade: .clear,
                                        hills: [c(0x1A2D33, 0x1A2D33), c(0x16282A, 0x16282A), c(0x1C3430, 0x1C3430)], grass: c(0x2C4E42, 0x2C4E42),
                                        bricks: [c(0x7A3E36, 0x7A3E36), c(0x6C362F, 0x6C362F), c(0x864838, 0x864838)],
                                        brickShade: c(0x4A2520, 0x4A2520), brickLight: c(0x9C5E4C, 0x9C5E4C), freshBrick: c(0x9C5E4C, 0x9C5E4C))
    /// The wall alone on the canvas. With no sky to dim with, dark mode uses the bright brick family
    /// around the `brick` token, so the wall keeps 3:1 against the night canvas.
    static let canvasWall = BrickWallPalette(sky: [.clear, .clear, .clear], sun: .clear, halo: .clear, cloud: .clear, cloudShade: .clear,
                                             hills: [.clear, .clear, .clear], grass: .clear,
                                             bricks: [c(0xC2502F, 0xE27A5B), c(0xB0432A, 0xF0896B), c(0xCF6243, 0xD56F51)],
                                             brickShade: c(0x8E3520, 0xA9513A), brickLight: c(0xF0A487, 0xFBBBA6), freshBrick: fresh)

    /// The brand colour and the canvas, as StillDesign.Colour has them (scripts/check-ui-copy.py keeps them equal).
    static let brick = adaptive(light: 0xB0432A, dark: 0xF0896B)
    static let canvas = adaptive(light: 0xFFFFFF, dark: 0x0F1117)
    /// Moon, stars, pixel bird, hourglass and flowers.
    static let moon = c(0xF7E7B0, 0xF7E7B0), moonEye = c(0x8C7A3E, 0x8C7A3E), moonCheek = c(0xEFB8A0, 0xEFB8A0)
    static let bird = c(0x56688F, 0x8FA3CF), birdWing = c(0x3F4E70, 0x6C7FAB), birdEye = c(0x16161B, 0x0F1117)
    static let glass = c(0x6A6772, 0xB7B4BF), sand = c(0xE2A93B, 0xE8B65A)
    static let flowers = [c(0xE8578A, 0xB0577A), c(0xF2B33D, 0xC9A045)]
    static let wallShadow = c(0x2A1E14, 0x000000)
    /// The key tag's ring and shine.
    static let ring = c(0x8D877C, 0x9A98A4), ringLight = c(0xC9C4BA, 0x5A5A66), keyShade = c(0x7E2F1D, 0x9A4A33), keyShine = c(0xD97A5E, 0xF6B19B)

    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        #if os(iOS)
        return Color(UIColor { $0.userInterfaceStyle == .dark ? platformColour(dark) : platformColour(light) })
        #else
        return Color(NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? platformColour(dark) : platformColour(light) })
        #endif
    }

    #if os(iOS)
    private static func platformColour(_ rgb: UInt32) -> UIColor {
        UIColor(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
    #else
    private static func platformColour(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
    #endif
}

// MARK: Drawing

/// The drawing itself, separate from the view so the geometry reads top to bottom. The scene is drawn
/// in a 350 by 190 space, as in the SVG sources (Native/Design/brand/build_brand.py).
struct BrickWallDrawing {
    var state: BrickWallState
    let style: BrickWallView.Style
    /// Seconds, for the small movements. 0 is the drawing at rest.
    var time: TimeInterval = 0
    /// Seconds since the top row started to drop, or nil for a wall at rest.
    var laying: TimeInterval? = nil
    /// The sky being left and how far the new one has faded in over it (0 to 1), or nil at rest.
    var fadingFrom: BrickWallState.Sky? = nil
    var fade: Double = 1

    private var palette: BrickWallPalette { style == .scene ? .scene(state.sky) : .canvasWall }
    private var brickWidth: CGFloat { CGFloat(BrickWallLayout.brickWidth) }
    private var brickHeight: CGFloat { CGFloat(BrickWallLayout.brickHeight) }
    private var pitch: CGFloat { CGFloat(BrickWallLayout.coursePitch) }
    /// The scene's wall: 152 wide, centred on x 173, with its foot at y 150.
    private let centre: CGFloat = 173, foot: CGFloat = 150
    private var left: CGFloat { centre - CGFloat(BrickWallLayout.width()) / 2 }
    private func top(_ course: Int) -> CGFloat { foot - 1 - brickHeight - CGFloat(course) * pitch }

    /// The space this style is drawn in before it is scaled to its frame.
    var box: CGSize {
        switch style {
        case .scene: return CGSize(width: 350, height: 190)
        case .wall: return CGSize(width: state.key ? 252 : 200, height: state.wall == .lifted ? 112 : 76)
        case .glyph: return CGSize(width: CGFloat(BrickWallLayout.width(columns: BrickWallLayout.compactColumns)),
                                   height: CGFloat(BrickWallLayout.height(courses: state.wall == .tightened ? 4 : 3)))
        }
    }

    func draw(in context: inout GraphicsContext, size: CGSize) {
        let box = self.box
        guard style == .scene else {
            let scale = min(size.width / box.width, size.height / box.height)
            context.translateBy(x: (size.width - box.width * scale) / 2, y: (size.height - box.height * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            if style == .glyph { glyph(&context) } else { wallAlone(&context, box: box) }
            return
        }
        // The scene fills the frame. `window` is the part of it the frame shows (StillCore BrickWallScene).
        let window = BrickWallScene.window(frameWidth: Double(size.width), frameHeight: Double(size.height))
        context.scaleBy(x: CGFloat(window.scale), y: CGFloat(window.scale))
        context.translateBy(x: CGFloat(-window.minX), y: CGFloat(-window.minY))
        // The key stands at the foot of the wall, on the side away from a low sun; the brick out of
        // a gap lies on the other side. Drawn once on top so fading to or from gold never doubles it.
        let keyOnLeft = state.sky != .gold
        let brickOnLeft = state.key && !keyOnLeft
        if let fadingFrom, fade < 1 {
            // The sky being left, whole, and the new one fading in over it as one layer.
            var old = self
            old.state.sky = fadingFrom
            old.fadingFrom = nil
            old.sceneBody(&context, window: window, brickOnLeft: brickOnLeft)
            var next = context
            next.opacity = fade
            next.drawLayer { layer in sceneBody(&layer, window: window, brickOnLeft: brickOnLeft) }
        } else {
            sceneBody(&context, window: window, brickOnLeft: brickOnLeft)
        }
        if state.key {
            var keyContext = context
            keyContext.translateBy(x: CGFloat(BrickWallScene.keyX(onLeft: keyOnLeft, in: window)), y: 153)
            keyContext.rotate(by: .degrees(keyOnLeft ? 6 : -6))
            keyContext.scaleBy(x: 0.6, y: 0.6)
            keyContext.translateBy(x: -60, y: -124)
            Self.keyTag(&keyContext)
        }
    }

    private func sceneBody(_ context: inout GraphicsContext, window: BrickWallScene.Window, brickOnLeft: Bool) {
        sky(&context, window: window)
        land(&context)
        // The wall group is drawn 22% larger around the foot of the wall.
        var wallContext = context
        wallContext.translateBy(x: centre, y: foot)
        wallContext.scaleBy(x: CGFloat(BrickWallScene.wallScale), y: CGFloat(BrickWallScene.wallScale))
        wallContext.translateBy(x: -centre, y: -foot)
        let lyingX = (BrickWallScene.lyingBrickX(onLeft: brickOnLeft, in: window) - BrickWallScene.wallCentre) / BrickWallScene.wallScale
        standingWall(&wallContext, lyingBrickAt: centre + CGFloat(lyingX), lyingOnLeft: brickOnLeft)
    }

    /// The same wall with its foot 14 pt above the bottom edge and room for the key on the left.
    private func wallAlone(_ context: inout GraphicsContext, box: CGSize) {
        var wallContext = context
        wallContext.translateBy(x: box.width - 100 - centre, y: box.height - 14 - foot)
        standingWall(&wallContext, lyingBrickAt: nil, lyingOnLeft: false)
        if state.key {
            var keyContext = context
            keyContext.translateBy(x: 44, y: box.height - 11)
            keyContext.rotate(by: .degrees(6))
            keyContext.scaleBy(x: 0.5, y: 0.5)
            keyContext.translateBy(x: -60, y: -124)
            Self.keyTag(&keyContext)
        }
    }

    // MARK: Sky

    /// The high sun and the moon move down when a short frame would cut them, and every sun and the
    /// moon step in from the sides of a narrow one (StillCore `BrickWallScene`).
    private func sky(_ context: inout GraphicsContext, window: BrickWallScene.Window) {
        let drop = CGFloat(BrickWallScene.skyDrop(in: window))
        func stepped(_ x: CGFloat, reach: Double) -> CGFloat { CGFloat(BrickWallScene.skyBodyX(Double(x), reach: reach, in: window)) }
        context.fill(Path(CGRect(x: 0, y: 0, width: 350, height: 190)), with: .color(palette.sky[0]))
        context.fill(Path(CGRect(x: 0, y: 46, width: 350, height: 144)), with: .color(palette.sky[1]))
        context.fill(Path(CGRect(x: 0, y: 92, width: 350, height: 98)), with: .color(palette.sky[2]))
        switch state.sky {
        case .night:
            for (index, star) in Self.stars.enumerated() {
                var twinkle = context
                twinkle.opacity = 0.6 + 0.4 * cos(time * 2 * .pi / 3 + Double(index) * 1.7)
                twinkle.fill(Path(CGRect(x: star.x, y: star.y, width: star.size, height: star.size)), with: .color(BrickWallPalette.moon))
            }
            // The moon is 32 wide around x 282; the zz ride 22 to its right.
            let moonX = stepped(282, reach: 22)
            pixels(&context, Self.moonRows, x: moonX - 16, y: 22 + drop, cell: 3.2, colours: ["X": BrickWallPalette.moon, "e": BrickWallPalette.moonEye, "c": BrickWallPalette.moonCheek])
            // The zz rise and fade every 4 seconds.
            let phase = time.truncatingRemainder(dividingBy: 4) / 4
            var zz = context
            zz.opacity = phase < 0.6 ? 0 : (phase < 0.75 ? (phase - 0.6) / 0.15 : (1 - phase) / 0.25)
            zz.translateBy(x: 0, y: CGFloat(3 - 7 * phase) + drop)
            pixels(&zz, Self.zRows, x: moonX + 22, y: 12, cell: 2, colours: ["X": BrickWallPalette.moon])
        case .grey:
            cloud(&context, x: 90, y: 52, scale: 1.5, in: window)
            cloud(&context, x: 250, y: 40, scale: 1.8, in: window)
            cloud(&context, x: 170, y: 76, scale: 1.2, in: window)
        default:
            if state.sky == .dusk {
                // No sun: the first three stars, brightening and dimming a little.
                for (index, star) in Self.duskStars.enumerated() {
                    var twinkle = context
                    twinkle.opacity = 0.9 - 0.2 * (1 - cos(time * 2 * .pi / (4 + Double(index)))) / 2
                    twinkle.fill(Path(CGRect(x: star.x, y: star.y, width: star.size, height: star.size)), with: .color(BrickWallPalette.moon))
                }
            } else {
                let sun: CGPoint
                switch state.sky {
                // A low sun keeps its disc in the frame and lifts clear of the wall when stepped in;
                // the high sun keeps its halo too.
                case .dawn:
                    let x = stepped(268, reach: 20)
                    sun = CGPoint(x: x, y: CGFloat(BrickWallScene.lowSunY(restingY: 98, restingX: 268, steppedX: Double(x), in: window)))
                case .gold:
                    let x = stepped(46, reach: 20)
                    sun = CGPoint(x: x, y: CGFloat(BrickWallScene.lowSunY(restingY: 96, restingX: 46, steppedX: Double(x), in: window)))
                default: sun = CGPoint(x: stepped(284, reach: 34), y: 46 + drop)
                }
                context.fill(circle(sun, 30), with: .color(palette.halo))
                context.fill(circle(sun, 18), with: .color(palette.sun))
            }
            // Clouds drift 6 pt over a minute and back.
            let drift = CGFloat(3 - 3 * cos(time * 2 * .pi / 120))
            cloud(&context, x: 72 + drift, y: 50, scale: 1, in: window)
            cloud(&context, x: 196 + drift * 0.7, y: 30, scale: 0.7, in: window)
        }
    }

    private func cloud(_ context: inout GraphicsContext, x: CGFloat, y: CGFloat, scale: CGFloat, in window: BrickWallScene.Window) {
        // Leave out a cloud that a short frame would clip down to a sliver at the top edge.
        let top = Double(y - 18 * scale), bottom = Double(y + 16 * scale)
        let visible = min(bottom, window.maxY) - max(top, window.minY)
        guard visible >= (bottom - top) / 2 else { return }
        var cloud = context
        cloud.translateBy(x: x, y: y)
        cloud.scaleBy(x: scale, y: scale)
        cloud.fill(Path(roundedRect: CGRect(x: -26, y: 2, width: 56, height: 14), cornerRadius: 7), with: .color(palette.cloudShade))
        for (centre, radius) in [(CGPoint(x: -12, y: 2), CGFloat(11)), (CGPoint(x: 6, y: -4), 14), (CGPoint(x: 21, y: 4), 9)] {
            cloud.fill(circle(centre, radius), with: .color(palette.cloud))
        }
        cloud.fill(Path(roundedRect: CGRect(x: -24, y: 2, width: 52, height: 11), cornerRadius: 5.5), with: .color(palette.cloud))
    }

    // MARK: Land

    private func land(_ context: inout GraphicsContext) {
        var far = Path()
        far.move(to: CGPoint(x: 0, y: 120))
        far.addCurve(to: CGPoint(x: 160, y: 116), control1: CGPoint(x: 50, y: 104), control2: CGPoint(x: 110, y: 106))
        far.addCurve(to: CGPoint(x: 350, y: 112), control1: CGPoint(x: 210, y: 126), control2: CGPoint(x: 270, y: 100))
        var middle = Path()
        middle.move(to: CGPoint(x: 0, y: 138))
        middle.addCurve(to: CGPoint(x: 210, y: 136), control1: CGPoint(x: 70, y: 124), control2: CGPoint(x: 150, y: 128))
        middle.addCurve(to: CGPoint(x: 350, y: 134), control1: CGPoint(x: 270, y: 144), control2: CGPoint(x: 310, y: 128))
        var near = Path()
        near.move(to: CGPoint(x: 0, y: 152))
        near.addCurve(to: CGPoint(x: 350, y: 150), control1: CGPoint(x: 90, y: 144), control2: CGPoint(x: 240, y: 146))
        for (index, outline) in [far, middle, near].enumerated() {
            var hill = outline
            hill.addLine(to: CGPoint(x: 350, y: 190))
            hill.addLine(to: CGPoint(x: 0, y: 190))
            hill.closeSubpath()
            context.fill(hill, with: .color(palette.hills[index]))
        }
        var tufts = Path()
        for (x, y) in [(54.0, 168.0), (88, 162), (258, 160), (300, 174), (140, 172), (196, 176)] {
            tufts.move(to: CGPoint(x: x, y: y)); tufts.addLine(to: CGPoint(x: x + 2, y: y - 6)); tufts.addLine(to: CGPoint(x: x + 4, y: y))
            tufts.move(to: CGPoint(x: x + 4, y: y)); tufts.addLine(to: CGPoint(x: x + 6, y: y - 4)); tufts.addLine(to: CGPoint(x: x + 7, y: y))
        }
        context.stroke(tufts, with: .color(palette.grass), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        for (index, flower) in [(40.0, 166.0), (64, 172), (292, 170), (318, 164), (262, 176), (24, 178)].enumerated() {
            context.fill(Path(CGRect(x: flower.0, y: flower.1, width: 2.2, height: 2.2)), with: .color(BrickWallPalette.flowers[index % 2]))
        }
    }

    // MARK: Wall

    /// The wall on the ground, with its shadow and whatever sits on or beside it, in the scene's own
    /// coordinates (centre 173, foot 150).
    /// `lyingBrickAt` is the x of the middle of the brick in the grass, or nil to leave it out.
    private func standingWall(_ context: inout GraphicsContext, lyingBrickAt: CGFloat?, lyingOnLeft: Bool) {
        var shadow = context
        shadow.opacity = 0.2
        shadow.fill(Path(ellipseIn: CGRect(x: 81, y: 145.5, width: 184, height: 9)), with: .color(BrickWallPalette.wallShadow))
        bricks(&context)
        if let lyingBrickAt, case .gap(let count) = state.wall, BrickWallLayout.shownGaps(count) > 0 {
            // One of the missing bricks lies in the grass, ready to go back.
            var lying = context
            lying.rotate(around: CGPoint(x: lyingBrickAt, y: 160), by: lyingOnLeft ? 11 : -11)
            brick(&lying, x: lyingBrickAt - brickWidth / 2, y: 154, width: brickWidth, face: palette.bricks[0])
        }
        if state.bird && (laying ?? 2) > 0.9 {
            pixels(&context, Self.birdRows, x: 214, y: 91.5, cell: 2.4,
                   colours: ["B": BrickWallPalette.bird, "E": BrickWallPalette.birdEye, "K": style == .scene && [.day, .dawn, .gold].contains(state.sky) ? palette.sun : BrickWallPalette.moon,
                             "W": BrickWallPalette.birdWing, "L": BrickWallPalette.birdEye])
        }
    }

    private func bricks(_ context: inout GraphicsContext) {
        switch state.wall {
        case .pile:
            brick(&context, x: 128, y: 140, width: brickWidth, face: palette.bricks[0])
            brick(&context, x: 159, y: 140, width: brickWidth, face: palette.bricks[1])
            brick(&context, x: 143, y: 126, width: brickWidth, face: palette.bricks[2])
            var tilted = context
            tilted.rotate(around: CGPoint(x: 220, y: 150), by: 9)
            brick(&tilted, x: 206, y: 142, width: brickWidth, face: palette.bricks[1])
        case .firstBrick:
            row(&context, 0, only: [0])
        case .rows(let count):
            for index in 0..<min(max(count, 0), BrickWallLayout.courses) { row(&context, index) }
        case .complete:
            row(&context, 0); row(&context, 1)
            if let laying, laying < 1.2 { droppingRow(&context, 2, elapsed: laying) } else { row(&context, 2) }
        case .gap(let count):
            let missing = BrickWallLayout.missing(count)
            for index in 0..<BrickWallLayout.courses {
                row(&context, index, skipping: Set(missing.filter { $0.course == index }.map(\.index)))
            }
        case .tightened:
            for index in 0..<3 { row(&context, index) }
            row(&context, 3, fresh: true)
        case .lifted:
            row(&context, 0); row(&context, 1); row(&context, 2, skipping: [2])
            let slot = layout(2)[2]
            var lifted = context
            lifted.translateBy(x: 0, y: -9)
            lifted.rotate(around: CGPoint(x: slot.x + slot.width / 2, y: top(2)), by: -4)
            brick(&lifted, x: slot.x, y: top(2), width: slot.width, face: palette.bricks[(2 + 2) % 3])
            pixels(&context, Self.hourglassRows, x: 166, y: 58, cell: 3, colours: ["X": BrickWallPalette.glass, "S": BrickWallPalette.sand])
        case .broken:
            row(&context, 0); row(&context, 1); row(&context, 2, skipping: [1, 3])
        }
    }

    /// Where each brick of a course sits in the scene.
    private func layout(_ course: Int, columns: Int = BrickWallLayout.columns, from origin: CGFloat? = nil) -> [(x: CGFloat, width: CGFloat)] {
        BrickWallLayout.slots(course: course, columns: columns).map { ((origin ?? left) + CGFloat($0.x), CGFloat($0.width)) }
    }

    private func row(_ context: inout GraphicsContext, _ index: Int, skipping: Set<Int> = [], only: Set<Int>? = nil, fresh: Bool = false) {
        for (position, slot) in layout(index).enumerated() where !skipping.contains(position) && (only?.contains(position) ?? true) {
            let face = fresh ? palette.freshBrick : palette.bricks[(position + index) % 3]
            brick(&context, x: slot.x, y: top(index), width: slot.width, face: face)
        }
    }

    /// The top row falling into place: each brick drops 28 pt and fades in over 300 ms, ease-out.
    private func droppingRow(_ context: inout GraphicsContext, _ index: Int, elapsed: TimeInterval) {
        for (position, slot) in layout(index).enumerated() {
            let linear = min(max((elapsed - Double(position) * BrickWallMotion.brickStagger) / BrickWallMotion.brickDrop, 0), 1)
            let eased = 1 - (1 - linear) * (1 - linear)
            var falling = context
            falling.opacity = eased
            falling.translateBy(x: 0, y: CGFloat(-28 * (1 - eased)))
            brick(&falling, x: slot.x, y: top(index), width: slot.width, face: palette.bricks[(position + index) % 3])
        }
    }

    /// A brick with a darker base and a light top edge, for a little depth without a gradient.
    private func brick(_ context: inout GraphicsContext, x: CGFloat, y: CGFloat, width: CGFloat, face: Color) {
        context.fill(Path(roundedRect: CGRect(x: x, y: y, width: width, height: brickHeight), cornerRadius: 2.2), with: .color(face))
        context.fill(Path(roundedRect: CGRect(x: x + 1, y: y + brickHeight - 3, width: width - 2, height: 2.4), cornerRadius: 1), with: .color(palette.brickShade))
        var light = context
        light.opacity = 0.7
        light.fill(Path(roundedRect: CGRect(x: x + 2, y: y + 1.4, width: max(width - 8, 3), height: 1.4), cornerRadius: 0.7), with: .color(palette.brickLight))
    }

    // MARK: Glyph

    /// The wall as one flat shape, three bricks wide, in the foreground style. No base, no highlight:
    /// at this size they would only blur.
    private func glyph(_ context: inout GraphicsContext) {
        let columns = BrickWallLayout.compactColumns
        var courses = BrickWallLayout.courses
        var skipping: [BrickWallLayout.Position] = []
        var only: Set<Int>? = nil
        switch state.wall {
        case .pile: courses = 1; only = [0, 1]
        case .firstBrick: courses = 1; only = [0]
        case .rows(let count): courses = min(max(count, 0), BrickWallLayout.courses)
        case .complete: break
        case .gap(let count): skipping = BrickWallLayout.missing(count, columns: columns)
        case .tightened: courses = 4
        case .lifted: skipping = BrickWallLayout.missing(1, columns: columns)
        case .broken: skipping = BrickWallLayout.missing(2, columns: columns)
        }
        let height = box.height
        var shape = Path()
        for course in 0..<courses {
            let y = height - brickHeight - CGFloat(course) * pitch
            for (position, slot) in layout(course, columns: columns, from: 0).enumerated() {
                if skipping.contains(BrickWallLayout.Position(course: course, index: position)) { continue }
                if let only, !only.contains(position) { continue }
                shape.addRoundedRect(in: CGRect(x: slot.x, y: y, width: slot.width, height: brickHeight), cornerSize: CGSize(width: 2.2, height: 2.2))
            }
        }
        context.fill(shape, with: .foreground)
    }

    // MARK: Key

    /// The key, drawn as the hero in a 120 by 132 space: a brick-coloured round NFC tag on a keyring,
    /// with a soft shadow and a shine.
    static func keyTag(_ context: inout GraphicsContext) {
        var shadow = context
        shadow.opacity = 0.2
        shadow.fill(Path(ellipseIn: CGRect(x: 30, y: 120, width: 60, height: 8)), with: .color(BrickWallPalette.wallShadow))
        let ring = Path(ellipseIn: CGRect(x: 50, y: 6, width: 20, height: 20))
        context.stroke(ring, with: .color(BrickWallPalette.ring), lineWidth: 5)
        context.stroke(ring, with: .color(BrickWallPalette.ringLight), lineWidth: 1.6)
        context.fill(Path(roundedRect: CGRect(x: 56.5, y: 24, width: 7, height: 20), cornerRadius: 2), with: .color(BrickWallPalette.ring))
        context.fill(Path(ellipseIn: CGRect(x: 20, y: 40, width: 80, height: 80)), with: .color(BrickWallPalette.keyShade))
        context.fill(Path(ellipseIn: CGRect(x: 20, y: 37, width: 80, height: 80)), with: .color(BrickWallPalette.brick))
        var shine = Path()
        shine.addArc(center: CGPoint(x: 60, y: 77), radius: 34, startAngle: .degrees(205), endAngle: .degrees(250), clockwise: false)
        context.stroke(shine, with: .color(BrickWallPalette.keyShine), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        context.fill(Path(ellipseIn: CGRect(x: 53, y: 45, width: 14, height: 14)), with: .color(BrickWallPalette.canvas))
        var waves = Path()
        for radius in [6.0, 12, 18] {
            waves.move(to: CGPoint(x: 60 - radius, y: 84))
            waves.addArc(center: CGPoint(x: 60, y: 84), radius: radius, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
        }
        var waveContext = context
        waveContext.opacity = 0.9
        waveContext.stroke(waves, with: .color(BrickWallPalette.canvas), style: StrokeStyle(lineWidth: 3, lineCap: .round))
    }

    // MARK: Pixel touches

    private func pixels(_ context: inout GraphicsContext, _ rows: [String], x: CGFloat, y: CGFloat, cell: CGFloat, colours: [Character: Color]) {
        for (r, row) in rows.enumerated() {
            for (c, character) in row.enumerated() {
                guard let colour = colours[character] else { continue }
                context.fill(Path(CGRect(x: x + CGFloat(c) * cell, y: y + CGFloat(r) * cell, width: cell, height: cell)), with: .color(colour))
            }
        }
    }

    private func circle(_ centre: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
    }

    private static let moonRows = ["...XXXX...", "..XXXXXX..", ".XXXXXXXX.", "XXXXXXXXXX", "XXeeXXeeXX", "XXXXXXXXXX", "XXXXccXXXX", ".XXXXXXXX.", "..XXXXXX..", "...XXXX..."]
    private static let zRows = ["XXX", "..X", ".X.", "X..", "XXX"]
    private static let birdRows = ["..BB....", ".BBBBEK.", "BBBBBB..", ".WBBBB..", "..L..L.."]
    private static let hourglassRows = ["XXXXXXX", ".XSSSX.", "..XSX..", "...X...", "..XSX..", ".XSSSX.", "XXXXXXX"]
    private static let stars: [(x: CGFloat, y: CGFloat, size: CGFloat)] = [(28, 26, 2), (60, 14, 1.5), (104, 38, 2), (146, 18, 1.5), (192, 30, 2), (226, 12, 1.5),
                                                                          (54, 60, 1.5), (172, 56, 1.5), (332, 58, 2), (240, 48, 1.5), (12, 48, 1.5)]
    private static let duskStars: [(x: CGFloat, y: CGFloat, size: CGFloat)] = [(300, 22, 2), (258, 40, 1.5), (322, 54, 1.5)]
}

private extension GraphicsContext {
    /// Turns the drawing by `degrees` around a point instead of the origin.
    mutating func rotate(around point: CGPoint, by degrees: Double) {
        translateBy(x: point.x, y: point.y)
        rotate(by: .degrees(degrees))
        translateBy(x: -point.x, y: -point.y)
    }
}
