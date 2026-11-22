#if os(macOS)
import AppKit
import SwiftUI
import StillCore

// Desktop parity, Mac step 3:
// Menu bar presence for the Mac app. Plays the Live Activity's part on macOS: shows the current
// state and countdown from `DesktopPresence` in StillCore, with quick doors to Lock-down and
// Diagnostics. Never claims filtering is active when the Mac filter is off or unchecked.

extension DesktopFilterState {
    /// Map the single source of truth (`NativeProtectionPanel.tone`) into StillCore's filter state.
    @MainActor static func from(_ native: NativeProtection) -> DesktopFilterState {
        switch NativeProtectionPanel.tone(native.status) {
        case .verified: return .verified
        case .running: return .onUnchecked
        case .off: return .off
        case .needsYou: return .needsAttention
        case .notStarted, .unknown: return .unknown
        }
    }
}

extension DesktopPresence {
    /// Resolve live Mac presence from the shared controllers at `date`. On the plain Mac `Still`
    /// build (`!tighten.available`), ignores any non-App-Group file and resolves as `.missing`.
    @MainActor static func current(tighten: TightenController, native: NativeProtection,
                                   at date: Date, calendar: Calendar = .current) -> DesktopPresence {
        let read: DesktopTightenRead
        if !tighten.available {
            read = .missing
        } else if tighten.unreadable {
            read = .unreadable
        } else if tighten.file.session == nil && tighten.file.strict == nil {
            read = .missing
        } else {
            read = .readable(tighten.file)
        }
        return DesktopPresence.resolve(read: read, filter: .from(native), at: date, calendar: calendar)
    }

    var brickWallState: BrickWallState? {
        guard let sky, let wall else { return nil }
        let brickSky: BrickWallState.Sky
        switch sky {
        case .day: brickSky = .day
        case .gold: brickSky = .gold
        case .night: brickSky = .night
        case .grey: brickSky = .grey
        }
        let brickWall: BrickWallState.Wall
        switch wall {
        case .complete: brickWall = .complete
        case .tightened: brickWall = .tightened
        case .gap: brickWall = .gap(1)
        case .broken: brickWall = .broken
        }
        return BrickWallState(sky: brickSky, wall: brickWall)
    }
}

/// Compact menu bar icon and optional countdown, refreshed every 30 seconds and synced with disk.
struct MacMenuBarLabel: View {
    @ObservedObject var tighten: TightenController
    @ObservedObject var native: NativeProtection

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let presence = DesktopPresence.current(tighten: tighten, native: native, at: context.date)
            HStack(spacing: StillDesign.Space.unit / 2) {
                Image(systemName: presence.symbolName)
                if let text = presence.menuBarText {
                    Text(text).monospacedDigit()
                }
            }
            .accessibilityLabel(presence.accessibilityLabel { PresenceClock.time($0) })
        }
        .onAppear { tighten.reconcile() }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in tighten.reconcile() }
    }
}

/// Menu bar window showing the brick scene (when known), state headline, honest filter line, and
/// quick actions to open Lock-down, Diagnostics, or quit.
struct MacMenuBarPopover: View {
    @ObservedObject var model: AppModel
    @ObservedObject var tighten: TightenController
    @ObservedObject var native: NativeProtection
    /// Optional fixed state for offscreen renders (SnapshotCapture); nil reads live controllers.
    var previewPresence: DesktopPresence? = nil
    var previewDate: Date? = nil
    /// Whether this build can tighten and run the Mac filter (true for StillMacProtection or previews).
    var previewFilterBuild: Bool? = nil
    @Environment(\.openWindow) private var openWindow

    private var isFilterBuild: Bool { previewFilterBuild ?? (tighten.available && native.packaged) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = previewDate ?? context.date
            let presence = previewPresence ?? DesktopPresence.current(tighten: tighten, native: native, at: now)
            content(presence: presence, at: now)
        }
        .onAppear {
            if previewPresence == nil { tighten.reconcile() }
        }
    }

    private func content(presence: DesktopPresence, at now: Date) -> some View {
        let timeText: (Date) -> String = { PresenceClock.time($0) }
        return VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
            if let scene = presence.brickWallState {
                BrickWallView(scene, label: "", animated: previewPresence == nil)
                    .frame(height: 88)
                    .clipShape(RoundedRectangle(cornerRadius: StillDesign.Radius.stage, style: .continuous))
                VStack(alignment: .leading, spacing: StillDesign.Space.unit / 2) {
                    Text(presence.headline(time: timeText))
                        .font(StillDesign.Typeface.title)
                        .foregroundStyle(presence.needsAttention ? StillDesign.Colour.attention : StillDesign.Colour.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("mac.menubar.headline")
                    Text(detailText(for: presence))
                        .font(StillDesign.Typeface.note)
                        .foregroundStyle(StillDesign.Colour.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("mac.menubar.detail")
                }
            } else {
                VStack(alignment: .leading, spacing: StillDesign.Space.unit / 2) {
                    HStack(spacing: StillDesign.Space.unit) {
                        OpenBrickMark().frame(width: 24, height: 24)
                        Text(presence.headline(time: timeText))
                            .font(StillDesign.Typeface.title)
                            .foregroundStyle(presence.needsAttention ? StillDesign.Colour.attention : StillDesign.Colour.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("mac.menubar.headline")
                    }
                    Text(detailText(for: presence))
                        .font(StillDesign.Typeface.note)
                        .foregroundStyle(StillDesign.Colour.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("mac.menubar.detail")
                }
            }

            VStack(alignment: .leading, spacing: StillDesign.Space.unit) {
                if isFilterBuild {
                    Button(primaryTitle(for: presence)) {
                        openMain(screen: primaryScreen(for: presence))
                    }
                    .buttonStyle(StillPrimaryButtonStyle())
                    .accessibilityIdentifier("mac.menubar.primary")

                    Button("open openbrick") {
                        openMain(screen: nil)
                    }
                    .buttonStyle(StillSecondaryButtonStyle())
                    .accessibilityIdentifier("mac.menubar.open")
                } else {
                    Button("open openbrick") {
                        openMain(screen: nil)
                    }
                    .buttonStyle(StillPrimaryButtonStyle())
                    .accessibilityIdentifier("mac.menubar.open")
                }
            }

            Divider()

            HStack {
                if isFilterBuild {
                    Text("quitting doesn’t stop the Mac filter.")
                        .font(StillDesign.Typeface.note)
                        .foregroundStyle(StillDesign.Colour.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: StillDesign.Space.unit)
                Button("quit openbrick") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(StillLinkButtonStyle())
                    .accessibilityIdentifier("mac.menubar.quit")
            }
        }
        .padding(StillDesign.Space.unit * 2)
        .frame(width: 300)
        .background(StillDesign.Colour.paper)
    }

    private func detailText(for presence: DesktopPresence) -> String {
        isFilterBuild ? presence.detail : "tighten now needs openbrick’s Mac filter build."
    }

    private func primaryTitle(for presence: DesktopPresence) -> String {
        switch presence.kind {
        case .unreadable: return "clear with your key…"
        case .filterOff: return "check diagnostics…"
        case .tightened: return presence.needsAttention ? "check diagnostics…" : "tighten more…"
        case .strict, .strictLater, .ready:
            return presence.needsAttention ? "check diagnostics…" : "tighten now…"
        }
    }

    private func primaryScreen(for presence: DesktopPresence) -> Screen {
        switch presence.kind {
        case .unreadable: return .lockdown
        case .filterOff: return .diagnostics
        case .tightened: return presence.needsAttention ? .diagnostics : .lockdown
        case .strict, .strictLater, .ready:
            return presence.needsAttention ? .diagnostics : .lockdown
        }
    }

    private func openMain(screen: Screen?) {
        if let screen { model.screen = screen }
        NSApplication.shared.activate()
        if let window = NSApplication.shared.windows.first(where: { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
    }
}
#endif
