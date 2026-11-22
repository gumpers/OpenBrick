#if os(iOS) && canImport(ManagedSettings) && canImport(FamilyControls)
import Foundation
import ManagedSettings
import FamilyControls
import DeviceActivity
#if !STILL_ACTIVITY_MONITOR
import StillCore
#endif

/// F4 Tighten now and Strict hours, as ManagedSettings. Compiled into the app and into the
/// DeviceActivity monitor (scripts/generate_xcode.py), so both apply exactly the same thing.
///
/// Each feature has its own named store, apart from the lock-down's "still.lockdown". iOS combines
/// stores by taking the most restrictive value of each setting, so a tighten can only add to the
/// lock-down, and releasing the lock-down (which clears only its own store) leaves a tighten on.
///
/// Fail closed: an unreadable tighten.json leaves both stores as they are, and app tokens that
/// can't be read never shrink a shield. The way out of a stuck shield is the key ("End early"
/// clears both stores without reading the file) or turning off OpenBrick's Screen Time access.
enum TightenShield {
    static let tightenStore = ManagedSettingsStore.Name("still.tighten")
    static let strictStore = ManagedSettingsStore.Name("still.strict")
    /// While strict hours are set, all day: no deleting apps, clock automatic (TightenPlan.guardOn).
    static let guardStore = ManagedSettingsStore.Name("still.strict.guard")

    static func handles(_ activity: String) -> Bool { TightenPolicy.activities.contains(activity) }

    // MARK: Tokens

    /// The JSON form of a token, which is what StillCore compares.
    static func string(for token: ApplicationToken) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(token)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func strings(for tokens: Set<ApplicationToken>) -> Set<String> { Set(tokens.compactMap(string(for:))) }

    static func token(from string: String) -> ApplicationToken? {
        try? JSONDecoder().decode(ApplicationToken.self, from: Data(string.utf8))
    }

    /// The tokens, and whether every string could be read back.
    static func tokens(from strings: Set<String>) -> (tokens: Set<ApplicationToken>, complete: Bool) {
        var tokens = Set<ApplicationToken>()
        var complete = true
        for string in strings {
            if let token = token(from: string) { tokens.insert(token) } else { complete = false }
        }
        return (tokens, complete)
    }

    // MARK: Applying

    /// `denyRemoval`: AppDeletionShield.denyRemoval, so a key-opened window for deleting apps holds.
    static func apply(_ scope: TightenScope, to name: ManagedSettingsStore.Name, denyRemoval: Bool?) {
        let store = ManagedSettingsStore(named: name)
        let named = tokens(from: scope.apps)
        var apps = named.tokens
        // An app that can't be read back must not come out of the shield: keep what's there.
        if !named.complete, let current = store.shield.applications { apps.formUnion(current) }
        store.shield.applications = apps.isEmpty ? nil : apps
        if scope.allApps {
            // An allow list that can't be read leaves nothing open.
            let (allowed, allowedComplete) = tokens(from: scope.allowed)
            store.shield.applicationCategories = .all(except: allowedComplete ? allowed : [])
        } else {
            store.shield.applicationCategories = nil
        }
        if scope.blockWeb {
            store.webContent.blockedByFilter = .all()
            store.shield.webDomainCategories = .all()
        } else if !scope.blockedDomains.isEmpty {
            // X and Instagram's websites with the X and Instagram set (MediaWebDomains).
            // X's and Instagram's hosts first, so Apple's cap could never drop them.
            let ordered = MediaWebDomains.hosts.filter(scope.blockedDomains.contains)
                + scope.blockedDomains.subtracting(MediaWebDomains.hosts).sorted()
            store.webContent.blockedByFilter = .auto(Set(ordered.prefix(AdultWebFilter.maxBlockedDomains).map { WebDomain(domain: $0) }))
            store.shield.webDomainCategories = nil
        } else {
            store.webContent.blockedByFilter = nil
            store.shield.webDomainCategories = nil
        }
        store.siri.denySiri = scope.denySiri ? true : nil
        // No new apps while a set is on (TightenScope.deniesAppInstallation). Clearing the store
        // when the set ends lets installs back in.
        store.application.denyAppInstallation = scope.deniesAppInstallation ? true : nil
        // While it's on, OpenBrick can't be deleted (that would drop the shield), except in a
        // key-opened window for deleting apps, and the clock can't be moved forward to end it.
        store.application.denyAppRemoval = denyRemoval
        store.dateAndTime.requireAutomaticDateAndTime = true
    }

    static func clear(_ name: ManagedSettingsStore.Name) {
        ManagedSettingsStore(named: name).clearAllSettings()
    }

    // MARK: Reconciling

    enum Outcome: Equatable {
        /// No tighten.json: nothing was ever tightened. Every store left alone.
        case noFile
        /// tighten.json is there but can't be read. Every store left alone (fail closed).
        case unreadable
        case applied(TightenPlan)
    }

    /// Read tighten.json. `nil` file with `.noFile` or `.unreadable`.
    static func read(directory: URL?) -> (file: TightenFile?, outcome: Outcome) {
        guard let url = directory?.appendingPathComponent(TightenFile.fileName),
              FileManager.default.fileExists(atPath: url.path) else { return (nil, .noFile) }
        guard let data = try? Data(contentsOf: url), let file = try? TightenFile.decode(data) else { return (nil, .unreadable) }
        return (file, .applied(TightenPlan()))
    }

    /// Put every store in line with tighten.json as of `now`. The app calls it with no activity
    /// (clock only); the monitor passes the activity and event that woke it, so a boundary that
    /// fires a little early still counts (TightenPlan.decide).
    @discardableResult
    static func reconcile(directory: URL?, now: Date, calendar: Calendar = .current,
                          activity: String? = nil, didEnd: Bool = false) -> Outcome {
        let read = read(directory: directory)
        guard let file = read.file else { return read.outcome }
        let wake = activity.map { TightenPolicy.wakeEvent(activity: $0, didEnd: didEnd, strict: file.strict) } ?? TightenWake.none
        let plan = TightenPlan.decide(file, now: now, calendar: calendar, wake: wake)
        let denyRemoval = AppDeletionShield.denyRemoval(directory: directory, now: now)
        if let scope = plan.tighten { apply(scope, to: tightenStore, denyRemoval: denyRemoval) } else { clear(tightenStore) }
        if let scope = plan.strict { apply(scope, to: strictStore, denyRemoval: denyRemoval) } else { clear(strictStore) }
        if plan.guardOn {
            let guardSettings = ManagedSettingsStore(named: guardStore)
            guardSettings.application.denyAppRemoval = denyRemoval
            guardSettings.dateAndTime.requireAutomaticDateAndTime = true
        } else {
            clear(guardStore)
        }
        if let end = plan.rescheduleTightenEnd { _ = scheduleTightenEnd(end, now: now) }
        return .applied(plan)
    }

    /// Register the one-shot interval that ends the tighten. Replaces any earlier one without
    /// stopping it first, so a failure leaves the old one in place. True when iOS accepted it.
    static func scheduleTightenEnd(_ end: Date, now: Date) -> Bool {
        guard let interval = TightenPolicy.monitorInterval(endingAt: end, now: now) else { return true }
        let parts: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        let schedule = DeviceActivitySchedule(intervalStart: Calendar.current.dateComponents(parts, from: interval.start),
                                              intervalEnd: Calendar.current.dateComponents(parts, from: interval.end),
                                              repeats: false)
        let center = DeviceActivityCenter()
        let name = DeviceActivityName(TightenPolicy.tightenActivity)
        if (try? center.startMonitoring(name, during: schedule)) != nil { return true }
        // Some iOS versions refuse to replace a running activity: stop it and try once more.
        center.stopMonitoring([name])
        return (try? center.startMonitoring(name, during: schedule)) != nil
    }
}
#endif
