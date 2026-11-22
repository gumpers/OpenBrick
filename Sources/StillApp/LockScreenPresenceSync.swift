import SwiftUI
import StillCore
#if canImport(WidgetKit) && os(iOS)
import WidgetKit
#endif

/// Keeps the Lock Screen widget current (docs/LOCK-SCREEN.md). Its timeline already holds every
/// scheduled change (strict hours starting and ending, a tighten ending), so it only needs a reload
/// when something changes in the app, and everything that changes protection happens in the app.
/// Reloading as the app becomes active and as it leaves (inactive comes before background) covers
/// every such change, and reloads while the app is in the foreground don't count against the
/// widget's budget. It only asks WidgetKit to read the App Group again; it changes nothing.
///
/// The Live Activity is brought in line at the same moments (`PresenceActivityController`): on launch,
/// whenever the app becomes active, after a time-zone or clock change, and right after the app saves
/// a tighten or strict hours (`changed()`), so it always starts from the foreground.
struct LockScreenPresenceSync: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task { Self.changed() }
            .onChange(of: scenePhase) { _, phase in
                if phase != .background { Self.reload() }
                if phase == .active {
                    // Back from Settings, Screen Time access or the clock format may have changed.
                    PresenceActivityController.refresh()
                    Task { await StrictHoursNotesController.refresh() }
                }
            }
            // Strict hours follow the wall clock, so after travel or a clock change the widget's
            // dates are rebuilt in the new zone.
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: RunLoop.main)) { _ in Self.changed() }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange).receive(on: RunLoop.main)) { _ in Self.changed() }
    }

    /// Something that shows on the lock screen changed (a tighten, strict hours, the clock): reload
    /// the widget and bring the Live Activity in line. Read-only.
    @MainActor static func changed() {
        reload()
        PresenceActivityController.refresh()
        Task { await StrictHoursNotesController.refresh() }
    }

    static func reload() {
        #if canImport(WidgetKit) && os(iOS)
        WidgetCenter.shared.reloadTimelines(ofKind: LockScreenPresence.widgetKind)
        #endif
    }
}
