import SwiftUI
import WidgetKit

// The Lock Screen and StandBy widget (docs/LOCK-SCREEN.md). It shows state only: whether protection
// is on, whether strict hours or a tighten are running, and until when. Never an app name, a site,
// the person's reason or a count. It reads the App Group through W2's read-only protection state
// model and never writes, and nothing on it can loosen anything: a tap only opens OpenBrick.

struct PresenceEntry: TimelineEntry {
    let date: Date
    let presence: LockScreenPresence
}

struct PresenceProvider: TimelineProvider {
    /// The App Group container, from the same Info.plist key the app and the monitor use.
    private var directory: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    /// The timeline from W2's protection state model, read-only. The widget can't ask iOS about
    /// Screen Time access, so it passes nil (trust the files). No App Group is unknown.
    /// How far ahead the timeline reaches, and how soon a new one is asked for. The timeline reaches
    /// well past the reload, because WidgetKit treats the reload time as a minimum and may come
    /// hours late; every entry it would need meanwhile is already there.
    static let horizon: TimeInterval = 48 * 60 * 60
    static let reloadAfter: TimeInterval = 24 * 60 * 60

    /// The entries, and when to ask for the next timeline: after the last W2 entry's next change (the
    /// entry limit may cut the timeline short), and never later than a day.
    private func entries(from now: Date) -> (shown: [LockScreenPresence.Entry], reload: Date) {
        let day = now.addingTimeInterval(Self.reloadAfter)
        guard let directory else { return ([LockScreenPresence.Entry(date: now, presence: .unknown)], day) }
        // nil: W2's model then uses the app's record of Screen Time access (screen-time-access.json).
        let states = ProtectionStateModel.timeline(directory: directory, screenTimeAllowed: nil, from: now,
                                                   horizon: Self.horizon, limit: 24, calendar: .current)
        let shown = LockScreenPresence.timeline(states)
        let reload = min(states.last?.state.nextChange ?? day, day)
        return (shown.isEmpty ? [LockScreenPresence.Entry(date: now, presence: .unknown)] : shown, reload)
    }

    /// The widget gallery always shows this sample, never the person's real state, so the gallery
    /// can't be read as "you're protected" when they aren't.
    private static let sample = LockScreenPresence(kind: .locked, sky: .day, wall: .complete)

    /// Before the first timeline: the mark alone, which claims nothing.
    func placeholder(in context: Context) -> PresenceEntry { PresenceEntry(date: Date(), presence: .unknown) }

    func getSnapshot(in context: Context, completion: @escaping (PresenceEntry) -> Void) {
        let now = Date()
        completion(PresenceEntry(date: now, presence: context.isPreview ? Self.sample : entries(from: now).shown[0].presence))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PresenceEntry>) -> Void) {
        let now = Date()
        let (shown, reload) = entries(from: now)
        // Unknown is usually the files being locked before the first unlock after a restart: ask
        // again soon. Otherwise every change ahead is an entry, and the app (and W2's monitor)
        // reloads the widget whenever something changes.
        let refresh = shown[0].presence.kind == .unknown ? min(now.addingTimeInterval(15 * 60), reload) : reload
        completion(Timeline(entries: shown.map { PresenceEntry(date: $0.date, presence: $0.presence) }, policy: .after(refresh)))
    }
}

struct PresenceWidget: Widget {
    static let kind = LockScreenPresence.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: PresenceProvider()) { entry in
            PresenceWidgetView(presence: entry.presence)
        }
        .configurationDisplayName("openbrick")
        .description("the wall, and whether it's up.")
        .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline, .systemSmall])
        // The small widget can appear on CarPlay's widget screen; it's not meant for a car.
        .disfavoredLocations([.carPlay], for: [.systemSmall])
    }
}

struct PresenceWidgetView: View {
    let presence: LockScreenPresence
    @Environment(\.widgetFamily) private var family

    private func time(_ date: Date) -> String { PresenceClock.time(date) }

    var body: some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(presence.accessibilityLabel(time: time))
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryInline:
            // Inline takes one image and one line of text; the image must be a symbol.
            Label(presence.inline(time: time), systemImage: symbol)
                .containerBackground(for: .widget) {}
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                if presence.kind == .off || presence.kind == .screenTimeOff {
                    // No words here, so "off" is said in the circle too, not left to two missing bricks.
                    VStack(spacing: 1) {
                        PresenceArt(presence: presence, style: .glyph).frame(height: 18).widgetAccentable()
                        Text("off").font(.system(size: 11, weight: .semibold, design: .rounded))
                    }
                    .padding(8)
                } else {
                    PresenceArt(presence: presence, style: .glyph).padding(11).widgetAccentable()
                }
            }
            .containerBackground(for: .widget) {}
        case .accessoryRectangular:
            // A small glyph, so the quiet line fits beside it on one line ("only your key loosens it").
            HStack(spacing: 6) {
                PresenceArt(presence: presence, style: .glyph).frame(width: 24, height: 24).widgetAccentable()
                VStack(alignment: .leading, spacing: 1) {
                    Text(presence.headline(time: time)).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                    Text(presence.detail(time: time)).font(.caption).lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .containerBackground(for: .widget) {}
        default:
            SmallPresenceView(presence: presence, time: time)
        }
    }

    /// The inline widget's symbol. SF Symbols, since inline can't draw the wall.
    private var symbol: String {
        switch presence.kind {
        case .strict: return "moon.fill"
        case .tightened: return "bolt.fill"
        case .locked: return "lock.fill"
        case .strictLater: return "moon"
        case .off: return "lock.open"
        case .screenTimeOff: return "hourglass"
        case .unknown: return "questionmark.circle"
        }
    }
}

/// StandBy and the Home Screen: the scene on top, the words under it, so the text never sits on
/// the wall. The scene is content, not background, so it stays when StandBy removes the removable
/// background (the flat sky colour). When iOS draws the widget in one tint (accented Home Screen,
/// StandBy in low light) the scene becomes the monochrome wall.
private struct SmallPresenceView: View {
    let presence: LockScreenPresence
    let time: (Date) -> String
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if renderingMode == .fullColor {
                    PresenceArt(presence: presence, style: .scene)
                } else {
                    PresenceArt(presence: presence, style: .glyph).padding(12).widgetAccentable()
                }
            }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(presence.headline(time: time))
                    .font(.system(.headline, design: .rounded)).lineLimit(2).minimumScaleFactor(0.75)
                Text(presence.detail(time: time))
                    .font(.caption).lineLimit(1).minimumScaleFactor(0.8).opacity(0.85)
            }
            .modifier(Ink(colour: renderingMode == .fullColor ? ink : nil))
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .containerBackground(for: .widget) { background }
    }

    /// Night's sky is dark in both appearances, so its words are light. Every other sky follows
    /// the appearance, and so does ink.
    private var ink: Color { presence.sky == .night ? BrickWallPalette.moon : StillDesign.Colour.ink }

    /// The top band of the scene's own sky (W4's palette), so the removable background matches the art.
    private var background: Color {
        guard let state = presence.brickWall else { return StillDesign.Colour.surface }
        return BrickWallPalette.scene(state.sky).sky[0]
    }
}

/// A fixed text colour in full colour only. In the one-tint modes (`.vibrant`, `.accented`) the
/// system's own styles apply, since a fixed colour's brightness would become opacity there.
private struct Ink: ViewModifier {
    let colour: Color?
    func body(content: Content) -> some View {
        if let colour { content.foregroundStyle(colour) } else { content }
    }
}
