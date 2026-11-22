import ActivityKit
import SwiftUI
import WidgetKit

// The Live Activity (docs/LOCK-SCREEN.md, mockups/lock-screen.html): strict hours under a night sky,
// a tighten under a golden-hour sky, the window as a range, and, for spans iOS keeps active to the
// end, one quiet line. At the window's end (`staleDate`) every presentation turns to daylight and
// says it's over, with no app running. State only; nothing on it can be tapped except the whole
// card, which opens OpenBrick. Nothing on it loosens anything.

struct PresenceLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PresenceActivityAttributes.self) { context in
            let look = ActivityLook(context)
            ActivityLockScreenView(look: look)
                .activityBackgroundTint(look.background)
                .activitySystemActionForegroundColor(look.ink)
        } dynamicIsland: { context in
            let look = ActivityLook(context)
            return DynamicIsland {
                // Everything sits in the bottom region, which has the island's full width; the
                // leading and trailing regions beside the camera are too narrow for the words.
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            ActivityGlyph(look: look).frame(width: 22, height: 22)
                            Text(look.headline).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 8)
                            Text(look.range).font(.subheadline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        // The scene in about 2:1, inside the range W4's scene keeps the moon and sun in.
                        HStack(alignment: .center, spacing: 12) {
                            BrickWallView(look.wall, style: .scene, label: "", animated: false)
                                .frame(width: 120, height: 62)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            if let line = look.expandedLine {
                                Text(line).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(0.8)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(.horizontal, 6)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(look.accessibilityLabel)
                }
            } compactLeading: {
                // The compact and minimal views read the whole sentence; the end time beside it is hidden.
                ActivityGlyph(look: look, label: look.accessibilityLabel).frame(width: 20, height: 20)
            } compactTrailing: {
                // The end time stays, stale or not: the range is true either way.
                Text(look.endTime).font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(look.glyphTint)
                    .accessibilityHidden(true)
            } minimal: {
                ActivityGlyph(look: look, label: look.accessibilityLabel).frame(width: 18, height: 18)
            }
            .keylineTint(look.glyphTint)
        }
    }
}

/// Everything one activity shows, worked out once from its context.
private struct ActivityLook {
    let activity: PresenceActivity
    let stale: Bool

    init(_ context: ActivityViewContext<PresenceActivityAttributes>) {
        activity = context.attributes.activity(context.state)
        stale = context.isStale
    }

    private func time(_ date: Date) -> String { PresenceClock.time(date) }

    var headline: String { stale ? activity.staleHeadline : activity.headline }
    var range: String { activity.range(time: time) }
    var endTime: String { time(activity.windowEnd) }
    /// No quiet line once it's over: the line is present tense.
    var lockScreenLine: String? { stale ? nil : activity.lockScreenLine(time: time) }
    var expandedLine: String? { stale ? nil : activity.expandedLine }
    var accessibilityLabel: String { activity.accessibilityLabel(stale: stale, time: time) }

    /// Night for strict hours, golden hour for a tighten, daylight once it's over.
    var wall: BrickWallState {
        if stale { return BrickWallState(sky: .day, wall: .complete) }
        return activity.kind == .strict ? BrickWallState(sky: .night, wall: .complete) : BrickWallState(sky: .gold, wall: .tightened)
    }
    var background: Color { BrickWallPalette.scene(wall.sky).sky[0] }
    /// Night's sky is dark in both appearances, so its words are light; other skies follow the appearance.
    var ink: Color { wall.sky == .night ? BrickWallPalette.moon : StillDesign.Colour.ink }
    /// The Dynamic Island is always black: the moon by night, the sun's gold for a tighten, white by day.
    var glyphTint: Color {
        if stale { return .white }
        return activity.kind == .strict ? BrickWallPalette.moon : BrickWallPalette.scene(.gold).sun
    }
}

private struct ActivityGlyph: View {
    let look: ActivityLook
    /// What VoiceOver says for it; empty hides it as decoration.
    var label = ""
    var body: some View {
        BrickWallView(look.wall, style: .glyph, label: label, animated: false).foregroundStyle(look.glyphTint)
    }
}

private struct ActivityLockScreenView: View {
    let look: ActivityLook

    var body: some View {
        HStack(spacing: 14) {
            BrickWallView(look.wall, style: .scene, label: "", animated: false)
                .frame(width: 92, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(look.headline).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                Text(look.range).font(.subheadline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
                if let line = look.lockScreenLine {
                    Text(line).font(.caption).lineLimit(1).minimumScaleFactor(0.8).opacity(0.85)
                }
            }
            .foregroundStyle(look.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(look.accessibilityLabel)
    }
}
