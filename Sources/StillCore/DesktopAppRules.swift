import Foundation

// Desktop parity, Mac step 5 (fallback until Apple grants
// Endpoint Security): which apps a tighten or strict hours keep closed on a desktop.
//
// On the phone, Screen Time shields apps by opaque tokens. On a desktop, an app is named by its
// bundle identifier, stored in the same `TightenScope` fields with a `mac-app:` prefix, so the
// phone's rules for changing a set (tightening free, loosening needs the key) apply unchanged.
// A phone token in the same file never matches a desktop app.
//
// The fallback enforcer is the Mac app: it quits a blocked app when it opens (and the website filter
// already cuts every browser's network). That's weaker than the phone: the app flashes open first,
// and quitting OpenBrick stops it. Endpoint Security would stop the app before it starts.
//
// Foundation only, tested on Linux (scripts/test-portable-core.sh).

/// The apps part of whatever is in force now.
public struct DesktopAppScope: Equatable, Sendable {
    /// Keep every app closed except `allowed` and the essentials.
    public var allApps: Bool
    /// Bundle identifiers left open under `allApps`.
    public var allowed: Set<String>
    /// Bundle identifiers kept closed whatever `allApps` says.
    public var named: Set<String>
    public var sources: Set<DesktopSiteSource>

    public init(allApps: Bool = false, allowed: Set<String> = [], named: Set<String> = [], sources: Set<DesktopSiteSource> = []) {
        self.allApps = allApps
        self.allowed = allApps ? allowed : []
        self.named = named
        self.sources = sources
    }

    public var isEmpty: Bool { !allApps && named.isEmpty }
}

public enum DesktopAppRules {
    public static let tokenPrefix = "mac-app:"

    /// The sets a Mac can enforce: the two site sets, and All apps with this fallback.
    public static let presets: [TightenPreset] = [.media, .browsers, .allApps]

    /// Apps never closed, whatever the set: what you need to end it early or fix the Mac. OpenBrick
    /// itself is added by the caller (`own`). Like the phone's "phone stays".
    public static let essentials: Set<String> = [
        "com.apple.finder", "com.apple.systempreferences", "com.apple.Settings",
        "com.apple.FaceTime", "com.apple.ActivityMonitor", "com.apple.Console",
        "com.apple.loginwindow", "com.apple.dock", "com.apple.controlcenter", "com.apple.notificationcenterui",
        "com.apple.Spotlight", "com.apple.SecurityAgent", "com.apple.coreservices.uiagent",
        // Hotel and café Wi-Fi sign-in, and accessibility.
        "com.apple.CaptiveNetworkAssistant", "com.apple.VoiceOverUtility", "com.apple.VoiceOver",
    ]

    public static func token(bundleID: String) -> String { tokenPrefix + bundleID }

    /// The bundle identifier in a desktop token; nil for a phone token or junk.
    public static func bundleID(token: String) -> String? {
        guard token.hasPrefix(tokenPrefix) else { return nil }
        let id = String(token.dropFirst(tokenPrefix.count))
        guard !id.isEmpty, id.count <= 255,
              id.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-" || $0 == "_" }) else { return nil }
        return id
    }

    /// The scope a set stands for on a Mac. All apps leaves open the apps chosen in `allowed`
    /// (desktop tokens) and, like the phone's, blocks X and Instagram's sites and every site in browsers.
    public static func scope(_ preset: TightenPreset, allowed: Set<String>) -> TightenScope? {
        switch preset {
        case .media, .browsers: return DesktopSiteRules.scope(preset)
        case .allApps:
            return TightenScope(allApps: true, allowed: Set(allowed.filter { bundleID(token: $0) != nil }),
                                blockedDomains: Set(MediaWebDomains.hosts))
        case .callsOnly: return nil
        }
    }

    /// The apps part of the tighten and strict hours in force at `now` (`TightenPlan.decide`).
    /// An unreadable file (or one removed by hand, `DesktopTightenRead.following`) closes every app
    /// but OpenBrick and the essentials, as the website filter blocks every site in browsers: the
    /// key, read inside OpenBrick, clears it.
    public static func appScope(_ read: DesktopTightenRead, now: Date, calendar: Calendar) -> DesktopAppScope {
        if read == .unreadable { return DesktopAppScope(allApps: true, sources: [.unreadable]) }
        guard case .readable(let file) = read else { return DesktopAppScope() }
        let plan = TightenPlan.decide(file, now: now, calendar: calendar)
        var result = DesktopAppScope()
        var allowedSets: [Set<String>] = []
        for (part, source) in [(plan.tighten, DesktopSiteSource.tighten), (plan.strict, .strictHours)] {
            guard let part else { continue }
            let named = Set(part.apps.compactMap(bundleID(token:)))
            guard part.allApps || !named.isEmpty else { continue }
            result.named.formUnion(named)
            if part.allApps {
                result.allApps = true
                allowedSets.append(Set(part.allowed.compactMap(bundleID(token:))))
            }
            result.sources.insert(source)
        }
        // Both say All apps: only what both leave open stays open, as `TightenScope.merged` does.
        if result.allApps { result.allowed = allowedSets.dropFirst().reduce(allowedSets.first ?? []) { $0.intersection($1) } }
        return result
    }

    /// Whether this app should be closed now. `own` is OpenBrick's bundle identifier, never closed.
    /// An essential is spared only when it's the system's own copy (`isSystemApp`, under /System),
    /// so another app can't borrow Finder's identifier. An app with no identifier is closed under
    /// All apps.
    public static func closes(bundleID: String?, scope: DesktopAppScope, own: String?, isSystemApp: Bool = true) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return scope.allApps }
        guard bundleID != own, !(isSystemApp && essentials.contains(bundleID)) else { return false }
        if scope.named.contains(bundleID) { return true }
        return scope.allApps && !scope.allowed.contains(bundleID)
    }

    // MARK: Loosening on a desktop

    /// Every app `old` keeps closed, `new` keeps closed too: All apps stays All apps and leaves open
    /// no app `old` didn't, and every named app stays closed. Desktop tokens only.
    public static func appsCovered(by new: TightenScope, old: TightenScope) -> Bool {
        func ids(_ tokens: Set<String>) -> Set<String> { Set(tokens.compactMap(bundleID(token:))) }
        let newAllowed = new.allApps ? ids(new.allowed) : []
        func closesInNew(_ id: String) -> Bool { ids(new.apps).contains(id) || (new.allApps && !newAllowed.contains(id)) }
        if old.allApps {
            guard new.allApps, newAllowed.isSubset(of: ids(old.allowed)) else { return false }
        }
        return ids(old.apps).allSatisfy(closesInNew)
    }

    /// A desktop change is loosening if it blocks fewer sites (`DesktopSiteRules`) or keeps fewer
    /// apps closed. What the Mac app asks before saving.
    public static func isLoosening(_ old: TightenSession?, to new: TightenSession?, now: Date) -> Bool {
        if DesktopSiteRules.isLoosening(old, to: new, now: now) { return true }
        guard let old, old.isActive(at: now), let new else { return false }
        return !appsCovered(by: new.scope, old: old.scope)
    }

    public static func isLoosening(_ old: StrictHours?, to new: StrictHours?) -> Bool {
        if DesktopSiteRules.isLoosening(old, to: new) { return true }
        guard let old, let new else { return false }
        return !appsCovered(by: new.scope, old: old.scope)
    }
}
