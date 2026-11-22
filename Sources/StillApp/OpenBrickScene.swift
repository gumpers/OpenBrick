import SwiftUI
import StillCore

/// The open-sky scene (docs/design/DIRECTION.md, mockup A2) under its first name. It is now a thin
/// front for `BrickWallView` (BrickWallView.swift), which holds the one drawing and its tokens; new
/// code should use `BrickWallView` with a `BrickWallState` directly.
///
/// The wall is the protection: a missing brick is a step left, an extra row is a tighten, night is
/// strict hours. It never grows or decays with use, and nothing here is a score.
struct OpenBrickScene: View {
    typealias Mood = BrickWallState.Sky
    enum Wall: Equatable {
        /// A few loose bricks, before anything is built.
        case pile
        /// The first brick laid.
        case firstBrick
        /// Some full rows, bottom up (1 to 3).
        case rows(Int)
        /// Three rows: protected.
        case complete
        /// Three rows with one brick missing and lying in the grass: a step left.
        case gap
        /// Three rows and a fresh row on top: tightened.
        case tightened
        /// Three rows with one brick lifted out under a small hourglass: the window for deleting apps.
        case lifted
        /// Two bricks gone from the top row: protection is off.
        case broken
    }

    var mood: Mood = .day
    var wall: Wall = .complete
    /// A small pixel bird on the finished wall.
    var bird = false
    /// What VoiceOver says. Empty hides the scene from VoiceOver.
    var label = ""
    /// When the top row was laid. A complete wall's top row then drops in, brick by brick, 80 ms
    /// apart. Under Reduce Motion the row is simply there.
    var laidAt: Date? = nil

    var body: some View {
        BrickWallView(BrickWallState(sky: mood, wall: state, bird: bird), label: label, laidAt: laidAt)
    }

    private var state: BrickWallState.Wall {
        switch wall {
        case .pile: return .pile
        case .firstBrick: return .firstBrick
        case .rows(let count): return .rows(count)
        case .complete: return .complete
        case .gap: return .gap(1)
        case .tightened: return .tightened
        case .lifted: return .lifted
        case .broken: return .broken
        }
    }
}

extension StillDesign {
    /// The scene's tokens under their first names. They live with the drawing (BrickWallView.swift).
    typealias ScenePalette = BrickWallPalette
    typealias Scene = BrickWallPalette
}

/// The key, drawn as the hero: a brick-coloured round NFC tag on a keyring, with a soft shadow and a
/// shine. Decoration; the screen around it says what it is.
struct OpenBrickKeyTag: View {
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 120, size.height / 132)
            context.translateBy(x: (size.width - 120 * scale) / 2, y: (size.height - 132 * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            BrickWallDrawing.keyTag(&context)
        }
        .id(colorScheme)
        .accessibilityHidden(true)
    }
}

/// The pixel hourglass of the lost-key wait. `running` empties the top bulb into the bottom one.
/// Decoration; the screen says how long is left.
struct OpenBrickHourglass: View {
    var running = false
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        Canvas { context, size in
            let rows = running
                ? ["XXXXXXX", ".X...X.", "..XSX..", "...S...", "..XSX..", ".XSSSX.", "XXXXXXX"]
                : ["XXXXXXX", ".XSSSX.", "..XSX..", "...X...", "..X.X..", ".X...X.", "XXXXXXX"]
            let cell = min(size.width, size.height) / 7
            let origin = CGPoint(x: (size.width - cell * 7) / 2, y: (size.height - cell * 7) / 2)
            for (r, row) in rows.enumerated() {
                for (c, character) in row.enumerated() {
                    let colour: Color
                    switch character {
                    case "X": colour = BrickWallPalette.glass
                    case "S": colour = BrickWallPalette.sand
                    default: continue
                    }
                    context.fill(Path(CGRect(x: origin.x + CGFloat(c) * cell, y: origin.y + CGFloat(r) * cell, width: cell, height: cell)), with: .color(colour))
                }
            }
        }
        .id(colorScheme)
        .accessibilityHidden(true)
    }
}
