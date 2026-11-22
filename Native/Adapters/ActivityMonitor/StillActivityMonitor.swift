import Foundation
import DeviceActivity
import ManagedSettings
import FamilyControls
import Security
import os
import WidgetKit

/// DeviceActivity monitor extension for the Screen Time lock-down (plan layer c).
///
/// On interval and threshold events it re-applies the ManagedSettings shield that the Still app set
/// (anti-tamper: if the shield was cleared, the monitor puts it back) and appends a "protection
/// dropped" marker to the shared App Group so the app can show it.
///
/// Honest scope. This is the only tamper response the public, non-supervised APIs allow: it can
/// re-assert the shield and website filter Still itself owns. It cannot lock the Screen Time passcode or VPN/DNS
/// toggles — those remain protected only by a partner-held passcode (and, for VPN/DNS, by device
/// supervision, which is a later step). The shared `Lockdown.swift` model is compiled into this
/// target so the extension and the app read and write the same files.
final class StillActivityMonitor: DeviceActivityMonitor {
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "StillActivityMonitor", category: "monitor")
    private let store = ManagedSettingsStore(named: ManagedSettingsStore.Name("still.lockdown"))

    override func intervalDidStart(for activity: DeviceActivityName) {
        super.intervalDidStart(for: activity)
        defer { noteForWidgets() }
        closeAppDeletionWindowIfDue()
        // The window for deleting apps opens in the app; its starts need nothing here.
        if Self.isAppDeletionWake(activity) { return }
        if reconcileTighten(activity, didEnd: false) { return }
        // Spike S5: the app asked whether this extension can read the VPN status itself.
        // Not part of the lock-down, so it never touches the shield.
        if activity.rawValue == "still.spike.vpn-probe" { probeVPNStatus(); return }
        // Spike S6 activities only record timing; they never touch the shield.
        if activity.rawValue.hasPrefix("still.spike.relock") { return }
        // Opening a media window needs no action, and the media usage activity shares the main
        // schedule's times, which already re-asserts.
        if activity.rawValue == "still.media.fresh" || activity.rawValue == "still.media.usage"
            || activity.rawValue == "still.media.window" { return }
        reassert(kind: .intervalStart, detail: "Monitoring interval started; shield re-asserted.")
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        defer { noteForWidgets() }
        if Self.isAppDeletionWake(activity) {
            // The wake may fire a little early; a wake left over from an earlier window (a newer one
            // is still well inside its time) closes nothing. The slack applies only to the window
            // this wake belongs to: the other is judged at now.
            let slack = Date().addingTimeInterval(AppDeletionWindow.wakeSlack)
            let isInstall = Self.isAppInstallWake(activity)
            closeAppDeletionWindowIfDue(deletionAt: isInstall ? Date() : slack, installAt: isInstall ? slack : Date())
            return
        }
        closeAppDeletionWindowIfDue()
        if reconcileTighten(activity, didEnd: true) { return }
        if activity.rawValue == "still.spike.relock" { recordRelock(kind: "intervalEnd", name: activity.rawValue); return }
        if activity.rawValue.hasPrefix("still.spike.relock") { return }
        if activity.rawValue == "still.media.usage" || activity.rawValue == "still.media.window" { return }
        if activity.rawValue == "still.media.fresh" {
            // The media filter's last passing check just expired.
            // The OS can fire a little early; judge as of one minute later so the end of the window
            // always counts as expired.
            reassert(kind: .intervalEnd, detail: "Media filter check expired.", record: false,
                     now: Date().addingTimeInterval(60))
        } else {
            reassert(kind: .intervalEnd, detail: "Monitoring interval ended; shield re-asserted.")
        }
    }

    override func eventDidReachThreshold(_ event: DeviceActivityEvent.Name, activity: DeviceActivityName) {
        super.eventDidReachThreshold(event, activity: activity)
        defer { noteForWidgets() }
        closeAppDeletionWindowIfDue()
        if activity.rawValue == "still.spike.relock-usage" { recordRelock(kind: "threshold", name: event.rawValue); return }
        if activity.rawValue.hasPrefix("still.spike.relock") { return }
        if activity.rawValue == "still.media.usage" || activity.rawValue == "still.media.window" {
            // Routine re-check while the media apps are in use: only worth a line when it locks them.
            reassert(kind: .thresholdReached, detail: "Media filter check went stale while a media app was in use; media apps locked.",
                     recordOnlyIfMediaShielded: true)
        } else {
            reassert(kind: .thresholdReached, detail: "Usage threshold reached for \(event.rawValue); shield re-asserted.")
        }
    }

    /// Re-apply the lock-down from the persisted state and record a marker. Best effort: if the
    /// App Group is unreadable or the lock-down isn't on, it logs and leaves settings untouched.
    /// The website filter and deletion block are re-asserted even when no apps were chosen.
    /// `record: false` skips the drop log (routine expiry). `recordOnlyIfMediaShielded` logs only
    /// when a media app was in use with a stale check and got locked.
    /// `installAt`: when to judge the key-opened install window (AppInstallWindow), if not `now`. An
    /// early install wake judges only that window ahead; everything else stays at `now`.
    private func reassert(kind: ProtectionDropEvent.Kind, detail: String, record: Bool = true,
                          recordOnlyIfMediaShielded: Bool = false, now: Date = Date(), installAt: Date? = nil) {
        guard let state = loadState(), state.locked else {
            log.notice("reassert skipped: no active lock-down state")
            recordDrop(kind: kind, detail: detail + ProtectionDropEvent.notLockedNote)
            return
        }
        let selection = state.selectionData.flatMap { try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0) }
        let media = state.mediaAppsSelectionData.flatMap { try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0) }
        // Fail closed: the same gate decision the app makes, from the same file.
        let gate = MediaAppGate.decide(state, now: now)
        var apps: Set<ApplicationToken>
        if state.selectionData != nil && selection == nil {
            // Saved choices that can't be read (an OS update changed the format, say) must never
            // clear the shield: keep whatever is applied and only add the media apps.
            log.error("lock-down selection unreadable; keeping the current shield")
            apps = store.shield.applications ?? []
        } else {
            apps = selection?.applicationTokens ?? []
            if let selection, !selection.categoryTokens.isEmpty {
                store.shield.applicationCategories = .specific(selection.categoryTokens, except: selection.applicationTokens)
            } else {
                store.shield.applicationCategories = nil
            }
        }
        if gate.shields {
            if let media {
                apps.formUnion(media.applicationTokens)
            } else if state.mediaAppsSelectionData != nil, let current = store.shield.applications {
                apps.formUnion(current)  // media choices unreadable: don't drop anything already shielded
                log.error("media app selection unreadable; keeping the current shield")
            }
        }
        // F5 look-back: count the moment the media apps go from open to shielded (count only).
        let mediaTokens = media?.applicationTokens ?? []
        let mediaWasShielded = (store.shield.applications ?? []).isSuperset(of: mediaTokens)
        store.shield.applications = apps.isEmpty ? nil : apps
        if MediaRelockLog.isRelock(hasMediaApps: !mediaTokens.isEmpty, mediaWasShielded: mediaWasShielded, gateShields: gate.shields) {
            recordMediaRelock()
        }
        store.application.denyAppRemoval = AppDeletionShield.denyRemoval(directory: stateDirectory, now: now)
        // The lock-down's install block (off by default), lifted only in a key-opened window.
        store.application.denyAppInstallation = AppInstallShield.denyInstall(state: state, directory: stateDirectory, now: installAt ?? now)
        store.dateAndTime.requireAutomaticDateAndTime = true
        // Same plan the app applies (Lockdown.swift is compiled into this target), judged at the
        // same moment as the gate above.
        switch AdultWebFilter.plan(for: state, now: now) {
        case .off:
            store.webContent.blockedByFilter = nil
        case .limitAdult(let blocked):
            store.webContent.blockedByFilter = .auto(Set(blocked.map { WebDomain(domain: $0) }))
        }
        if !record || (recordOnlyIfMediaShielded && !gate.shields) {
            log.notice("media re-check: gate \(gate.shields ? "locked" : "open", privacy: .public)")
            return
        }
        log.notice("reassert applied: \(apps.count, privacy: .public) apps shielded, media gate \(gate.shields ? "shielding" : "open or inactive", privacy: .public), adult web filter \(state.limitAdultWebsites ? "on" : "off", privacy: .public)")
        recordDrop(kind: kind, detail: detail)
    }

    // MARK: - F4 Tighten now and Strict hours

    /// Tighten and strict-hours wake-ups have their own stores and file (TightenShield.swift) and
    /// never touch the lock-down. Which event woke the monitor decides a boundary that fires a
    /// little early (TightenPlan.decide). An unreadable file changes nothing.
    private func reconcileTighten(_ activity: DeviceActivityName, didEnd: Bool) -> Bool {
        guard TightenShield.handles(activity.rawValue) else { return false }
        let outcome = TightenShield.reconcile(directory: stateDirectory, now: Date(), activity: activity.rawValue, didEnd: didEnd)
        log.notice("tighten wake \(activity.rawValue, privacy: .public): \(String(describing: outcome), privacy: .public)")
        return true
    }

    // MARK: - Spike S5: can the monitor read the VPN status?

    /// Asks NetworkExtension for the tunnel managers from this process and records what came back.
    /// Loaded at run time, and only when the spike screen left a request file, so the App Store
    /// build neither links NetworkExtension nor runs this. The monitor has no Network Extension
    /// entitlement; the answer to "can it read the status" is whatever this records on a device.
    private func probeVPNStatus() {
        guard let folder = stateDirectory?.appendingPathComponent(MediaTunnelContract.Files.directory, isDirectory: true),
              FileManager.default.fileExists(atPath: folder.appendingPathComponent(MediaTunnelContract.Files.monitorProbeRequest).path)
        else { return }
        let started = Date()
        func write(_ probe: MonitorVPNProbe) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? encoder.encode(probe).write(to: folder.appendingPathComponent(MediaTunnelContract.Files.monitorVPNProbe), options: .atomic)
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(MediaTunnelContract.Files.monitorProbeRequest))
        }
        _ = dlopen("/System/Library/Frameworks/NetworkExtension.framework/NetworkExtension", RTLD_LAZY)
        guard let managerClass = NSClassFromString("NETunnelProviderManager") as? NSObject.Type else {
            write(MonitorVPNProbe(at: started, classAvailable: false, errorDomain: nil, errorCode: nil, managerCount: nil,
                                  statuses: [], seconds: Date().timeIntervalSince(started)))
            return
        }
        let done = DispatchSemaphore(value: 0)
        let completion: @convention(block) (NSArray?, NSError?) -> Void = { managers, error in
            let statuses = (managers as? [NSObject] ?? []).compactMap {
                ($0.value(forKey: "connection") as? NSObject)?.value(forKey: "status") as? Int
            }
            write(MonitorVPNProbe(at: started, classAvailable: true, errorDomain: error?.domain, errorCode: error?.code,
                                  managerCount: managers?.count, statuses: statuses,
                                  seconds: Date().timeIntervalSince(started)))
            done.signal()
        }
        managerClass.perform(NSSelectorFromString("loadAllFromPreferencesWithCompletionHandler:"), with: completion)
        if done.wait(timeout: .now() + 10) == .timedOut {
            write(MonitorVPNProbe(at: started, classAvailable: true, errorDomain: "timeout", errorCode: nil, managerCount: nil,
                                  statuses: [], seconds: 10))
        }
        log.notice("VPN status probe written")
    }

    // MARK: - Spike S6: re-lock timing

    /// Records when this wake-up fired and whether a readiness probe from this process completes
    /// within 8 s. Runs only while the spike screen's request file exists. Never touches the shield.
    private func recordRelock(kind: String, name: String) {
        let fired = Date()
        guard let folder = stateDirectory?.appendingPathComponent(MediaTunnelContract.Files.directory, isDirectory: true)
        else { return }
        let requestURL = folder.appendingPathComponent(MediaTunnelContract.Files.relockRequest)
        guard let requestData = try? Data(contentsOf: requestURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let expected = kind == "intervalEnd" ? (try? decoder.decode([String: Date].self, from: requestData))?["intervalEnd"] : nil
        // Under a lock-down the production re-checks fire on the same minutes of use: don't hold
        // the monitor for up to 9 s (or risk iOS ending it) for a spike probe. Timing only.
        if loadState()?.locked == true {
            appendRelock(RelockTimingEvent(kind: kind, name: name, expectedAt: expected, firedAt: fired,
                                           outcome: "skipped-locked", seconds: nil), folder: folder)
            return
        }
        // Same request the app's readiness check sends: fresh nonce, no cache, 8 s.
        var nonce = Data(count: 24)
        nonce.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, 24, $0.baseAddress!) }
        let n = nonce.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        var outcome = "timeout"
        let started = Date()
        if let url = URL(string: "https://pbs.twimg.com/.openbrick/probe?n=\(n)") {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.timeoutIntervalForRequest = 8
            let session = URLSession(configuration: config)
            let done = DispatchSemaphore(value: 0)
            let box = OutcomeBox()
            session.dataTask(with: url) { data, response, error in
                if let error = error as? URLError {
                    box.value = "error-\(error.code.rawValue)"
                } else {
                    box.value = RelockTimingEvent.probeOutcome(status: (response as? HTTPURLResponse)?.statusCode ?? 0,
                                                               body: data ?? Data())
                }
                done.signal()
            }.resume()
            if done.wait(timeout: .now() + 9) == .success { outcome = box.value ?? "timeout" }
            session.invalidateAndCancel()
        }
        appendRelock(RelockTimingEvent(kind: kind, name: name, expectedAt: expected, firedAt: fired,
                                       outcome: outcome, seconds: Date().timeIntervalSince(started)), folder: folder)
    }

    private func appendRelock(_ event: RelockTimingEvent, folder: URL) {
        let fileURL = folder.appendingPathComponent(MediaTunnelContract.Files.relockTiming)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard case let .contents(existing) = AppGroupLog.existing(at: fileURL, empty: [RelockTimingEvent](),
                                                                  decode: { try decoder.decode([RelockTimingEvent].self, from: $0) }) else {
            log.error("relock timing log unreadable; not overwriting it")
            return
        }
        try? encoder.encode(RelockTimingEvent.appending(event, to: existing)).write(to: fileURL, options: .atomic)
        log.notice("relock timing recorded: \(event.kind, privacy: .public) \(event.outcome ?? "-", privacy: .public)")
    }

    private final class OutcomeBox: @unchecked Sendable { var value: String? }

    /// A wake that only closes a key-opened window: for deleting apps, or for installing one.
    private static func isAppDeletionWake(_ activity: DeviceActivityName) -> Bool {
        [AppDeletionWindow.activity, AppDeletionWindow.backupActivity].contains(activity.rawValue) || isAppInstallWake(activity)
    }

    private static func isAppInstallWake(_ activity: DeviceActivityName) -> Bool {
        [AppInstallWindow.activity, AppInstallWindow.backupActivity].contains(activity.rawValue)
    }

    /// Any wake is a chance to end a key-opened window for deleting apps that's due (AppDeletionWindow):
    /// the block goes straight back on the stores it lifted, whatever else can or can't be read.
    private func closeAppDeletionWindowIfDue(deletionAt: Date = Date(), installAt: Date = Date()) {
        let judgedAt = deletionAt
        // The install window too (AppInstallWindow): its block goes back on the lock-down store.
        let installClosed = AppInstallShield.closeIfDue(directory: stateDirectory, judgedAt: installAt)
        if installClosed { log.notice("app install window closed") }
        guard AppDeletionShield.closeIfDue(directory: stateDirectory, judgedAt: judgedAt) else {
            if installClosed, loadState()?.locked == true {
                // Only the install window is judged at the wake's time, so a window file that couldn't
                // be marked closed still reads as ended; deletion and the media gate stay at now.
                reassert(kind: .intervalEnd, detail: "The time for installing an app ended; installs are blocked again.",
                         record: false, installAt: installAt)
            }
            return
        }
        log.notice("app deletion window closed")
        // Also covers a lock-down applied during the window, which its list didn't name.
        if loadState()?.locked == true {
            reassert(kind: .intervalEnd, detail: "The time for deleting apps ended; deleting is blocked again.", record: false,
                     installAt: installClosed ? installAt : nil)
        }
    }

    // MARK: - Shared App Group storage

    /// After each wake: record Screen Time access for the Lock Screen widget
    /// (`ScreenTimeAccessRecord`, written only when it changes; once access is withdrawn iOS likely
    /// stops these wakes, so the app is what usually sees that), then ask WidgetKit to reload, since
    /// a wake is when a tighten, strict hours or a deletion window changes. Reloads from here count
    /// against the widget's daily budget; wakes are a few a day.
    private func noteForWidgets() {
        if let directory = stateDirectory {
            let url = directory.appendingPathComponent(ScreenTimeAccessRecord.fileName)
            let allowed = AuthorizationCenter.shared.authorizationStatus == .approved
            if ScreenTimeAccessRecord.needsWrite(existing: try? Data(contentsOf: url), allowed: allowed),
               let data = try? ScreenTimeAccessRecord(allowed: allowed, changedAt: Date()).encoded() {
                try? data.write(to: url, options: .atomic)
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    private var stateDirectory: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    private func loadState() -> LockdownState? {
        guard let url = stateDirectory?.appendingPathComponent(LockdownState.fileName),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LockdownState.self, from: data)
    }

    private func recordMediaRelock() {
        guard let url = stateDirectory?.appendingPathComponent(MediaRelockLog.fileName) else { return }
        guard case let .contents(existing) = AppGroupLog.existing(at: url, empty: [Date](), decode: MediaRelockLog.decode) else {
            log.error("media re-lock log unreadable; not overwriting it")
            return
        }
        if let data = try? MediaRelockLog.encode(MediaRelockLog.appending(Date(), to: existing)) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func recordDrop(kind: ProtectionDropEvent.Kind, detail: String) {
        guard let url = stateDirectory?.appendingPathComponent(ProtectionDropLog.fileName) else { return }
        guard case let .contents(existing) = AppGroupLog.existing(at: url, empty: [ProtectionDropEvent](), decode: ProtectionDropLog.decode) else {
            log.error("protection drop log unreadable; not overwriting it")
            return
        }
        let next = ProtectionDropLog.appending(ProtectionDropEvent(kind: kind, detail: detail), to: existing)
        if let data = try? ProtectionDropLog.encode(next) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
