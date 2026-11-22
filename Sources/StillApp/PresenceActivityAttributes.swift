#if canImport(ActivityKit) && os(iOS)
import ActivityKit
import Foundation
#if !STILL_LOCK_SCREEN
import StillCore
#endif

/// The Live Activity's data (docs/LOCK-SCREEN.md), shared by the app, which starts and ends it, and
/// the lock screen extension, which draws it. State only: what kind of window, and when. Never an app
/// name, a site or a reason.
struct PresenceActivityAttributes: ActivityAttributes {
    /// What can change by update: a later end (tighten more), and whether the quiet line fits.
    struct ContentState: Codable, Hashable {
        var windowEnd: Date
        var quietLine: Bool
    }

    var kind: PresenceActivity.Kind
    /// The range's start, fixed for the activity's life.
    var windowStart: Date
    /// When iOS's 8 and 12 hours count from: when it was started, or its scheduled start.
    var activityStart: Date

    init(_ activity: PresenceActivity, activityStart: Date) {
        kind = activity.kind
        windowStart = activity.windowStart
        self.activityStart = activityStart
    }

    func activity(_ state: ContentState) -> PresenceActivity {
        PresenceActivity(kind: kind, windowStart: windowStart, windowEnd: state.windowEnd, quietLine: state.quietLine)
    }

    static func state(_ activity: PresenceActivity) -> ContentState {
        ContentState(windowEnd: activity.windowEnd, quietLine: activity.quietLine)
    }
}
#endif
