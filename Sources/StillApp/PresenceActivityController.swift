import Foundation
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif
#if canImport(FamilyControls) && os(iOS)
import FamilyControls
#endif
import StillCore

/// Starts, schedules, updates and ends OpenBrick's Live Activity (docs/LOCK-SCREEN.md). Every rule is
/// in StillCore's `PresenceActivityPlan`; this only reads the App Group through W2's read model, asks
/// ActivityKit what's running, and carries out the plan. It reads protection and never changes it.
///
/// Called whenever the app becomes active and right after the app saves a tighten or strict hours
/// (`LockScreenPresenceSync.changed()`), so the activity always starts from the foreground.
@MainActor
enum PresenceActivityController {
    /// The person's switch for the Live Activity (L1: on unless turned off).
    static let enabledKey = "presence.liveActivity.enabled"
    /// The app's own note of the activities it started or scheduled (`PresenceActivityPlan.Record`).
    private static let recordsKey = "presence.liveActivity.records"
    /// Activities this app has asked to end. Ending is asynchronous, so a second refresh moments
    /// later (launch runs two; a failed strict-hours save writes twice) would still find them in
    /// `Activity.activities` and plan around them. They're left out until iOS stops listing them.
    private static var ending: Set<String> = []

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey); refresh() }
    }

    static func refresh(now: Date = Date()) {
        #if canImport(ActivityKit) && os(iOS)
        // Scheduled starts and the pending state are iOS 26; the phone apps require it.
        guard #available(iOS 26.0, *) else { return }
        guard let directory = appGroupDirectory else { return }
        let allowed = screenTimeAllowed
        let read: (Date) -> ProtectionState = {
            ProtectionStateModel.read(directory: directory, screenTimeAllowed: allowed, now: $0)
        }
        // Unknown: change nothing. The shields fail closed, and the next run will know more.
        guard let windows = PresenceActivityPlan.windows(now: now, read: read) else { return }

        let running = Activity<PresenceActivityAttributes>.activities
        ending.formIntersection(running.map(\.id))
        let observed = running.filter { !ending.contains($0.id) }.compactMap { activity -> PresenceActivityPlan.Observed? in
            guard let phase = phase(activity.activityState) else { return nil }
            return PresenceActivityPlan.Observed(id: activity.id, phase: phase, activityStart: activity.attributes.activityStart,
                                                 content: activity.attributes.activity(activity.content.state))
        }
        let plan = PresenceActivityPlan.plan(now: now, enabled: isEnabled && ActivityAuthorizationInfo().areActivitiesEnabled,
                                             strict: windows.strict, nextStrict: windows.nextStrict, tighten: windows.tighten,
                                             observed: observed, records: records)
        records = plan.records
        var failed: [PresenceActivity] = []

        for action in plan.actions {
            switch action {
            case .end(let id):
                guard let activity = running.first(where: { $0.id == id }) else { continue }
                ending.insert(id)
                Task { await activity.end(nil, dismissalPolicy: .immediate) }
            case .update(let id, let content):
                guard let activity = running.first(where: { $0.id == id }) else { continue }
                let state = PresenceActivityAttributes.state(content)
                Task { await activity.update(ActivityContent(state: state, staleDate: content.windowEnd)) }
            case .start(let content):
                if !request(content, activityStart: now, start: nil) { failed.append(content) }
            case .schedule(let content, let start):
                if !request(content, activityStart: start, start: start) { failed.append(content) }
            }
        }
        // A request iOS refused never showed, so it mustn't count as dismissed: drop its record and
        // the next run tries again.
        if !failed.isEmpty {
            records = records.filter { record in !failed.contains { $0.kind == record.kind && $0.windowStart == record.windowStart } }
        }
        #endif
    }

    #if canImport(ActivityKit) && os(iOS)
    @available(iOS 26.0, *)
    private static func request(_ content: PresenceActivity, activityStart: Date, start: Date?) -> Bool {
        let attributes = PresenceActivityAttributes(content, activityStart: activityStart)
        let state = ActivityContent(state: PresenceActivityAttributes.state(content), staleDate: content.windowEnd)
        do {
            if let start {
                // The scheduled start's alert (required by iOS): the expanded view, titled like the
                // activity, with a bundled half-second of silence so strict hours don't ping (L2).
                let time = PresenceClock.time(content.windowEnd)
                let alert = AlertConfiguration(title: "strict hours", body: "the wall's up till \(time).",
                                               sound: .named("openbrick-silent.caf"))
                _ = try Activity.request(attributes: attributes, content: state, pushType: nil, style: .standard,
                                         alertConfiguration: alert, start: start)
            } else {
                _ = try Activity.request(attributes: attributes, content: state, pushType: nil)
            }
            return true
        } catch {
            // Turned off in Settings, too many activities, or not allowed now: nothing complains.
            // The widget still carries it.
            return false
        }
    }

    @available(iOS 26.0, *)
    private static func phase(_ state: ActivityState) -> PresenceActivityPlan.Observed.Phase? {
        switch state {
        case .pending: return .pending
        case .active: return .active
        case .stale: return .stale
        case .ended: return .ended
        case .dismissed: return .dismissed
        @unknown default: return nil
        }
    }
    #endif

    private static var records: [PresenceActivityPlan.Record] {
        get {
            guard let data = UserDefaults.standard.data(forKey: recordsKey),
                  let decoded = try? JSONDecoder().decode([PresenceActivityPlan.Record].self, from: data) else { return [] }
            return decoded
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: recordsKey) }
    }

    private static var appGroupDirectory: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    /// What the app knows about Screen Time access. Not determined counts as not allowed, as in
    /// `ScreenTimeLockdown`: withdrawing access in Settings can leave it not determined, and the
    /// shields are down either way.
    private static var screenTimeAllowed: Bool? {
        #if canImport(FamilyControls) && os(iOS)
        switch AuthorizationCenter.shared.authorizationStatus {
        case .approved: return true
        case .denied, .notDetermined: return false
        // Newer kinds of approval (SDK 27's .approvedWithDataAccess): trust the files, as before.
        default: return nil
        }
        #else
        return nil
        #endif
    }
}
