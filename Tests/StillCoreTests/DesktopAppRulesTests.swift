import XCTest
@testable import StillCore

/// Desktop parity, Mac step 5: which apps a tighten or strict hours keep closed on a Mac.
/// Runs on Linux too (scripts/test-portable-core.sh), so no assertion messages.
final class DesktopAppRulesTests: XCTestCase {
    private let noon = ISO8601DateFormatter().date(from: "2026-11-20T12:00:00Z")!
    private let own = "dev.openbrick.still"
    private let discord = "com.hnc.Discord", notes = "com.apple.Notes", slack = "com.tinyspeck.slackmacgap"

    private func utc() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func at(_ time: String) -> Date { ISO8601DateFormatter().date(from: "2026-11-20T\(time):00Z")! }
    private func t(_ id: String) -> String { DesktopAppRules.token(bundleID: id) }

    private func allApps(allowed: [String]) -> TightenScope { DesktopAppRules.scope(.allApps, allowed: Set(allowed.map(t)))! }

    private func scope(_ file: TightenFile, now: Date? = nil) -> DesktopAppScope {
        DesktopAppRules.appScope(.readable(file), now: now ?? noon, calendar: utc())
    }

    func testTokensRoundTripAndPhoneTokensNeverMatch() {
        XCTAssertEqual(DesktopAppRules.bundleID(token: t(discord)), discord)
        XCTAssertNil(DesktopAppRules.bundleID(token: "opaque-phone-token"))
        XCTAssertNil(DesktopAppRules.bundleID(token: "mac-app:"))
        XCTAssertNil(DesktopAppRules.bundleID(token: "mac-app:bad id/../x"))
    }

    func testTheMacOffersAllAppsAndItsScopeKeepsTheSitesToo() {
        XCTAssertEqual(DesktopAppRules.presets, [.media, .browsers, .allApps])
        XCTAssertNil(DesktopAppRules.scope(.callsOnly, allowed: []))
        XCTAssertEqual(DesktopAppRules.scope(.media, allowed: []), DesktopSiteRules.scope(.media))
        let all = allApps(allowed: [notes])
        XCTAssertTrue(all.allApps)
        XCTAssertEqual(all.allowed, [t(notes)])
        XCTAssertEqual(all.blockedDomains, Set(MediaWebDomains.hosts))
        // Phone tokens in the allow list don't carry over.
        XCTAssertEqual(DesktopAppRules.scope(.allApps, allowed: ["phone-token", t(notes)])?.allowed, [t(notes)])
        // On the site filter, All apps is every site in browsers too.
        let file = TightenFile(session: TightenSession(scope: all, startedAt: noon, endsAt: at("13:00")))
        XCTAssertTrue(DesktopSiteRules.webScope(.readable(file), now: noon, calendar: utc()).blockWeb)
        // The phone's rules about changing it apply: leaving another app open loosens.
        XCTAssertTrue(TightenPolicy.isLoosening(all, to: allApps(allowed: [notes, discord])))
        XCTAssertFalse(TightenPolicy.isLoosening(all, to: allApps(allowed: [])))
    }

    func testAllAppsClosesEverythingButTheAllowListOpenBrickAndTheEssentials() {
        let file = TightenFile(session: TightenSession(scope: allApps(allowed: [notes]), startedAt: noon, endsAt: at("13:00")))
        let on = scope(file)
        XCTAssertEqual(on.sources, [.tighten])
        XCTAssertTrue(DesktopAppRules.closes(bundleID: discord, scope: on, own: own))
        XCTAssertTrue(DesktopAppRules.closes(bundleID: "com.google.Chrome", scope: on, own: own))
        XCTAssertFalse(DesktopAppRules.closes(bundleID: notes, scope: on, own: own))
        XCTAssertFalse(DesktopAppRules.closes(bundleID: own, scope: on, own: own))
        XCTAssertFalse(DesktopAppRules.closes(bundleID: "com.apple.finder", scope: on, own: own))
        XCTAssertFalse(DesktopAppRules.closes(bundleID: "com.apple.systempreferences", scope: on, own: own))
        XCTAssertTrue(DesktopAppRules.closes(bundleID: "", scope: on, own: own))
        // At its end, nothing is closed.
        XCTAssertTrue(scope(file, now: at("13:00")).isEmpty)
        XCTAssertFalse(DesktopAppRules.closes(bundleID: discord, scope: scope(file, now: at("13:00")), own: own))
    }

    func testSiteOnlySetsCloseNoApps() {
        for preset in [TightenPreset.media, .browsers] {
            let file = TightenFile(session: TightenSession(scope: DesktopSiteRules.scope(preset)!, startedAt: noon, endsAt: at("13:00")))
            XCTAssertTrue(scope(file).isEmpty)
        }
    }

    func testNamedAppsCloseWhateverAllAppsSays() {
        let named = TightenScope(apps: [t(discord), "phone-token"])
        let file = TightenFile(session: TightenSession(scope: named, startedAt: noon, endsAt: at("13:00")))
        let on = scope(file)
        XCTAssertEqual(on.named, [discord])
        XCTAssertTrue(DesktopAppRules.closes(bundleID: discord, scope: on, own: own))
        XCTAssertFalse(DesktopAppRules.closes(bundleID: slack, scope: on, own: own))
        // A phone file with only phone tokens closes nothing here.
        let phone = TightenFile(session: TightenSession(scope: TightenScope(apps: ["phone-token"]), startedAt: noon, endsAt: at("13:00")))
        XCTAssertTrue(scope(phone).isEmpty)
    }

    func testStrictHoursAndATightenTogetherLeaveOpenOnlyWhatBothAllow() {
        var file = TightenFile(session: TightenSession(scope: allApps(allowed: [notes, slack]), startedAt: noon, endsAt: at("13:00")))
        file.strict = StrictHours(startMinute: 11 * 60, endMinute: 14 * 60, scope: allApps(allowed: [notes]))
        let on = scope(file)
        XCTAssertEqual(on.sources, [.tighten, .strictHours])
        XCTAssertEqual(on.allowed, [notes])
        XCTAssertTrue(DesktopAppRules.closes(bundleID: slack, scope: on, own: own))
        // Strict hours alone, in their window and the 15-minute early start, and not outside it.
        let strictOnly = TightenFile(strict: StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: allApps(allowed: [])))
        XCTAssertTrue(scope(strictOnly, now: at("21:45")).allApps)
        XCTAssertTrue(scope(strictOnly, now: at("21:44")).isEmpty)
    }

    func testAMissingFileClosesNothingAndAnUnreadableOneClosesAllButEssentials() {
        XCTAssertTrue(DesktopAppRules.appScope(.missing, now: noon, calendar: utc()).isEmpty)
        let unreadable = DesktopAppRules.appScope(.unreadable, now: noon, calendar: utc())
        XCTAssertTrue(unreadable.allApps)
        XCTAssertEqual(unreadable.sources, [.unreadable])
        XCTAssertTrue(DesktopAppRules.closes(bundleID: discord, scope: unreadable, own: own))
        XCTAssertFalse(DesktopAppRules.closes(bundleID: own, scope: unreadable, own: own))
        XCTAssertFalse(DesktopAppRules.closes(bundleID: "com.apple.finder", scope: unreadable, own: own))
    }

    func testAnEssentialIsSparedOnlyAsTheSystemsOwnCopyAndAnAppWithNoIDCloses() {
        let on = scope(TightenFile(session: TightenSession(scope: allApps(allowed: []), startedAt: noon, endsAt: at("13:00"))))
        XCTAssertFalse(DesktopAppRules.closes(bundleID: "com.apple.finder", scope: on, own: own, isSystemApp: true))
        XCTAssertTrue(DesktopAppRules.closes(bundleID: "com.apple.finder", scope: on, own: own, isSystemApp: false))
        XCTAssertTrue(DesktopAppRules.closes(bundleID: nil, scope: on, own: own))
        XCTAssertFalse(DesktopAppRules.closes(bundleID: nil, scope: DesktopAppScope(named: [discord]), own: own))
    }

    // MARK: Loosening on the Mac (the path the Mac app uses)

    func testLeavingMoreAppsOpenIsLooseningForStrictHoursAndSessions() {
        // Review finding: strict hours saved again with a wider allow list, no key.
        let old = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: allApps(allowed: []))
        let wider = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: allApps(allowed: [discord]))
        XCTAssertTrue(DesktopAppRules.isLoosening(old, to: wider))
        XCTAssertFalse(DesktopAppRules.isLoosening(wider, to: old))
        XCTAssertFalse(DesktopAppRules.isLoosening(old, to: old))
        // From All apps to a site set is loosening; from a site set to All apps isn't.
        let browsers = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: DesktopSiteRules.scope(.browsers)!)
        XCTAssertTrue(DesktopAppRules.isLoosening(old, to: browsers))
        XCTAssertFalse(DesktopAppRules.isLoosening(browsers, to: old))
        // A shorter window is still loosening, through the site rules.
        let shorter = StrictHours(startMinute: 23 * 60, endMinute: 6 * 60, scope: allApps(allowed: []))
        XCTAssertTrue(DesktopAppRules.isLoosening(old, to: shorter))
        // Sessions: a named app dropped, or the allow list widened, while it runs.
        let session = TightenSession(scope: TightenScope(apps: [t(discord)], blockWeb: true), startedAt: noon, endsAt: at("13:00"))
        var dropped = session; dropped.scope = TightenScope(blockWeb: true)
        XCTAssertTrue(DesktopAppRules.isLoosening(session, to: dropped, now: noon))
        let all = TightenSession(scope: allApps(allowed: [notes]), startedAt: noon, endsAt: at("13:00"))
        var allWider = all; allWider.scope = allApps(allowed: [notes, slack])
        XCTAssertTrue(DesktopAppRules.isLoosening(all, to: allWider, now: noon))
        // Merging, as Tighten more does, never loosens.
        XCTAssertFalse(DesktopAppRules.isLoosening(all, to: TightenPolicy.adding(allApps(allowed: [slack]), until: at("14:00"), to: all, now: noon), now: noon))
    }
}
