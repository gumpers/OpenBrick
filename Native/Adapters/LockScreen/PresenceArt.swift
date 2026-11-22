import SwiftUI

// The brick art on the lock screen, behind one type (docs/LOCK-SCREEN.md, "Honest limits").
//
// Drawn with W4's shared brick-wall component (`BrickWallView`, docs/design/BRAND-SYSTEM.md). This
// extension compiles BrickWallView.swift and StillCore's BrickWall.swift directly
// (STILL_BRICK_WALL_STANDALONE), so it never copies the art.

struct PresenceArt: View {
    enum Style {
        /// Lock Screen accessory widgets, and the small widget when iOS draws it in one tint
        /// (accented Home Screen, StandBy in low light): the wall as one flat shape.
        case glyph
        /// StandBy, the Home Screen and the Live Activity: the full-colour scene.
        case scene
    }

    let presence: LockScreenPresence
    var style: Style = .scene

    var body: some View {
        if let state = presence.brickWall {
            // Decoration: the widget's own label says what it means. Nothing moves in a widget.
            BrickWallView(state, style: style == .glyph ? .glyph : .scene, label: "", animated: false)
        } else {
            // Unknown draws no wall and no sky, so it can't be read as on or off.
            OpenBrickMark().padding(style == .glyph ? 4 : 18).accessibilityHidden(true)
        }
    }
}

extension LockScreenPresence {
    /// The wall to draw, or nil for unknown (the mark alone).
    var brickWall: BrickWallState? {
        guard let sky, let wall else { return nil }
        let skyState: BrickWallState.Sky
        switch sky {
        case .day: skyState = .day
        case .gold: skyState = .gold
        case .night: skyState = .night
        case .grey: skyState = .grey
        }
        let wallState: BrickWallState.Wall
        switch wall {
        case .complete: wallState = .complete
        case .tightened: wallState = .tightened
        case .broken: wallState = .broken
        }
        return BrickWallState(sky: skyState, wall: wallState)
    }
}
