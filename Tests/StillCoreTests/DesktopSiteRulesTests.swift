import XCTest
@testable import StillCore

/// Desktop parity, Mac step 1: what Tighten now and strict hours add to a desktop site filter.
/// Runs on Linux too (scripts/test-portable-core.sh), so no assertion messages.
final class DesktopSiteRulesTests: XCTestCase {
    private let index = DomainIndex(entries: [.adult: ["adult.fixture.test"], .gambling: ["casino.fixture.test"]])
    private let noon = ISO8601DateFormatter().date(from: "2026-11-20T12:00:00Z")!
    private let chrome = "com.google.Chrome.helper"
    private let mail = "com.apple.mail"

    private func utc() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func at(_ time: String) -> Date { ISO8601DateFormatter().date(from: "2026-11-20T\(time):00Z")! }

    private func tighten(_ preset: TightenPreset, until end: Date) -> TightenFile {
        TightenFile(session: TightenSession(scope: DesktopSiteRules.scope(preset)!, startedAt: noon.addingTimeInterval(-60), endsAt: end))
    }

    private func decide(_ host: String, app: String?, _ scope: DesktopWebScope, policy: Policy = Policy()) -> Decision {
        DesktopSiteRules.decide(host, sourceApp: app, scope: scope, policy: policy, engine: PolicyEngine(index: index), at: noon)
    }

    // MARK: Sets on a desktop

    func testDesktopSetsAreSitesOnlyAndAppSetsArentOfferedYet() {
        XCTAssertEqual(DesktopSiteRules.presets, [.media, .browsers])
        XCTAssertEqual(DesktopSiteRules.scope(.media), TightenScope(blockedDomains: Set(MediaWebDomains.hosts)))
        XCTAssertEqual(DesktopSiteRules.scope(.browsers), TightenScope(blockWeb: true))
        XCTAssertNil(DesktopSiteRules.scope(.allApps))
        XCTAssertNil(DesktopSiteRules.scope(.callsOnly))
        // The phone's rules about changing them apply unchanged: dropping the media sites loosens.
        XCTAssertTrue(TightenPolicy.isLoosening(DesktopSiteRules.scope(.media)!, to: TightenScope()))
        XCTAssertFalse(TightenPolicy.isLoosening(DesktopSiteRules.scope(.media)!, to: DesktopSiteRules.scope(.browsers)!.merged(with: DesktopSiteRules.scope(.media)!)))
    }

    // MARK: Reading tighten.json

    func testAMissingFileTightensNothing() {
        XCTAssertEqual(DesktopTightenRead.from(nil), .missing)
        XCTAssertTrue(DesktopSiteRules.webScope(.missing, now: noon, calendar: utc()).isEmpty)
    }

    func testAnUnreadableFileBlocksEverySiteInBrowsersAndTheMediaSitesEverywhere() throws {
        XCTAssertEqual(DesktopTightenRead.from(Data()), .unreadable)
        XCTAssertEqual(DesktopTightenRead.from(Data("not json".utf8)), .unreadable)
        XCTAssertEqual(DesktopTightenRead.from(Data(repeating: 32, count: DesktopTightenRead.maximumBytes + 1)), .unreadable)
        let scope = DesktopSiteRules.webScope(.unreadable, now: noon, calendar: utc())
        XCTAssertEqual(scope.leadingSource, .unreadable)
        XCTAssertEqual(decide("example.org", app: chrome, scope).action, .block)
        XCTAssertEqual(decide("x.com", app: mail, scope).action, .block)
        XCTAssertEqual(decide("example.org", app: mail, scope).action, .allow)
        // A real file reads.
        let data = try TightenFile.encode(tighten(.media, until: at("13:00")))
        XCTAssertEqual(DesktopTightenRead.from(data), .readable(tighten(.media, until: at("13:00"))))
    }

    func testAnUnknownKeyInTheFileStillReads() {
        let data = Data(#"{"strict":null,"later":{"anything":true},"browserApps":[],"allowedApps":[]}"#.utf8)
        XCTAssertEqual(DesktopTightenRead.from(data), .readable(TightenFile()))
    }

    // MARK: Tighten now

    func testTheMediaSetBlocksXAndInstagramInEveryAppUntilItEnds() {
        let file = tighten(.media, until: at("13:00"))
        let on = DesktopSiteRules.webScope(.readable(file), now: noon, calendar: utc())
        XCTAssertEqual(on.sources, [.tighten])
        for host in ["x.com", "www.x.com", "api.x.com", "twitter.com", "www.instagram.com", "i.instagram.com"] {
            XCTAssertEqual(decide(host, app: mail, on).action, .block)
            XCTAssertEqual(decide(host, app: mail, on).source, "Tighten")
        }
        // Label boundaries only, and other sites are the ordinary policy's.
        XCTAssertEqual(decide("notx.com", app: chrome, on).action, .allow)
        XCTAssertEqual(decide("example.org", app: chrome, on).action, .allow)
        XCTAssertEqual(decide("adult.fixture.test", app: chrome, on).source, "Category list")
        // At its end it's over.
        let after = DesktopSiteRules.webScope(.readable(file), now: at("13:00"), calendar: utc())
        XCTAssertTrue(after.isEmpty)
        XCTAssertEqual(decide("x.com", app: mail, after).action, .allow)
    }

    func testTheBrowsersSetBlocksEverySiteInBrowsersOnly() {
        let on = DesktopSiteRules.webScope(.readable(tighten(.browsers, until: at("16:00"))), now: noon, calendar: utc())
        XCTAssertTrue(on.blockWeb)
        for app in ["com.apple.Safari", "com.apple.WebKit.Networking", chrome, "org.mozilla.firefox", "ABCDE12345.com.brave.Browser"] {
            XCTAssertEqual(decide("example.org", app: app, on).action, .block)
        }
        // Other apps and the system keep working.
        for app in [mail, "com.apple.softwareupdated", "com.apple.bird", "com.google.Chromecast"] {
            XCTAssertEqual(decide("example.org", app: app, on).action, .allow)
        }
        // A connection the platform can't attribute is blocked rather than let through.
        XCTAssertEqual(decide("example.org", app: nil, on).action, .block)
        XCTAssertEqual(decide("example.org", app: " ", on).action, .block)
    }

    func testNothingInTheOrdinaryPolicyOpensATightenedSite() throws {
        let on = DesktopSiteRules.webScope(.readable(tighten(.media, until: at("13:00"))), now: noon, calendar: utc())
        var policy = Policy()
        policy.exceptions = [try ExceptionRule(host: "x.com", action: .allow)]
        policy.recoveryUntil = noon.addingTimeInterval(300)
        XCTAssertEqual(decide("x.com", app: chrome, on, policy: policy).action, .block)
        // Without the tighten the same policy allows it: the order is what keeps it closed.
        XCTAssertEqual(decide("x.com", app: chrome, DesktopWebScope(), policy: policy).action, .allow)
    }

    func testAnInvalidDestinationIsTheOrdinaryPolicysBlock() {
        let on = DesktopSiteRules.webScope(.readable(tighten(.browsers, until: at("16:00"))), now: noon, calendar: utc())
        XCTAssertEqual(decide("not a host", app: mail, on).source, "Validation")
    }

    // MARK: Strict hours

    func testStrictHoursFollowTheWallClockWithTheEarlyStart() {
        let strict = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: DesktopSiteRules.scope(.browsers)!)
        let read = DesktopTightenRead.readable(TightenFile(strict: strict))
        XCTAssertTrue(DesktopSiteRules.webScope(read, now: at("21:44"), calendar: utc()).isEmpty)
        // The phone's 15-minute early start applies too, so the filter and the phone agree.
        XCTAssertEqual(DesktopSiteRules.webScope(read, now: at("21:45"), calendar: utc()).sources, [.strictHours])
        XCTAssertEqual(DesktopSiteRules.webScope(read, now: at("23:30"), calendar: utc()).leadingSource, .strictHours)
        let early = ISO8601DateFormatter().date(from: "2026-11-21T05:59:00Z")!
        XCTAssertTrue(DesktopSiteRules.webScope(read, now: early, calendar: utc()).blockWeb)
        let morning = ISO8601DateFormatter().date(from: "2026-11-21T06:00:00Z")!
        XCTAssertTrue(DesktopSiteRules.webScope(read, now: morning, calendar: utc()).isEmpty)
        let scope = DesktopSiteRules.webScope(read, now: at("23:30"), calendar: utc())
        XCTAssertEqual(decide("example.org", app: chrome, scope).reason, "Blocked in strict hours")
    }

    func testStrictHoursUseTheMacsTimeZone() {
        var sydney = Calendar(identifier: .gregorian)
        sydney.timeZone = TimeZone(identifier: "Australia/Sydney")!
        let strict = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: DesktopSiteRules.scope(.media)!)
        // 12:00 UTC is 23:00 in Sydney in November (UTC+11).
        XCTAssertFalse(DesktopSiteRules.webScope(.readable(TightenFile(strict: strict)), now: noon, calendar: sydney).isEmpty)
        XCTAssertTrue(DesktopSiteRules.webScope(.readable(TightenFile(strict: strict)), now: noon, calendar: utc()).isEmpty)
    }

    func testInvalidStrictHoursBlockNothingHere() {
        // The app never saves these; the shields ignore them, and so does the filter.
        let tooShort = StrictHours(startMinute: 600, endMinute: 610, scope: DesktopSiteRules.scope(.browsers)!)
        XCTAssertTrue(DesktopSiteRules.webScope(.readable(TightenFile(strict: tooShort)), now: at("10:05"), calendar: utc()).isEmpty)
    }

    func testATightenAndStrictHoursTogetherBlockBothAndTheTightenNamesIt() {
        let strict = StrictHours(startMinute: 11 * 60, endMinute: 14 * 60, scope: DesktopSiteRules.scope(.browsers)!)
        var file = tighten(.media, until: at("13:00"))
        file.strict = strict
        let both = DesktopSiteRules.webScope(.readable(file), now: noon, calendar: utc())
        XCTAssertEqual(both.sources, [.tighten, .strictHours])
        XCTAssertEqual(both.leadingSource, .tighten)
        XCTAssertEqual(decide("x.com", app: mail, both).action, .block)
        XCTAssertEqual(decide("example.org", app: chrome, both).action, .block)
        XCTAssertEqual(decide("example.org", app: mail, both).action, .allow)
    }

    func testAppScopesFromThePhonesSetsAreEverySiteHere() {
        // All apps shields every browser on the phone, so here it blocks every site in browsers.
        let all = TightenScope.preset(.allApps, mediaApps: ["x"], browserApps: [], allowed: ["maps"])
        let file = TightenFile(session: TightenSession(scope: all, startedAt: noon, endsAt: at("16:00")))
        let on = DesktopSiteRules.webScope(.readable(file), now: noon, calendar: utc())
        XCTAssertTrue(on.blockWeb)
        XCTAssertEqual(decide("example.org", app: chrome, on).action, .block)
        XCTAssertEqual(decide("instagram.com", app: mail, on).action, .block)
        XCTAssertEqual(decide("example.org", app: mail, on).action, .allow)
        // App tokens alone (no all-apps) have no web part.
        let named = TightenFile(session: TightenSession(scope: TightenScope(apps: ["x"]), startedAt: noon, endsAt: at("16:00")))
        XCTAssertTrue(DesktopSiteRules.webScope(.readable(named), now: noon, calendar: utc()).isEmpty)
    }

    // MARK: A file removed by hand

    func testAFileThatDisappearsWhileProtectingReadsAsUnreadable() {
        let on = DesktopTightenRead.readable(tighten(.media, until: at("13:00")))
        XCTAssertEqual(DesktopTightenRead.missing.following(on, now: noon), .unreadable)
        // Once it has ended, or when it never protected anything, missing is missing.
        XCTAssertEqual(DesktopTightenRead.missing.following(on, now: at("13:00")), .missing)
        XCTAssertEqual(DesktopTightenRead.missing.following(.readable(TightenFile()), now: noon), .missing)
        XCTAssertEqual(DesktopTightenRead.missing.following(.missing, now: noon), .missing)
        // Strict hours protect all day, not only in their window.
        let strict = DesktopTightenRead.readable(TightenFile(strict: StrictHours(scope: DesktopSiteRules.scope(.browsers)!)))
        XCTAssertEqual(DesktopTightenRead.missing.following(strict, now: noon), .unreadable)
        // An unreadable file that then goes missing stays unreadable; only a new file ends it.
        XCTAssertEqual(DesktopTightenRead.missing.following(.unreadable, now: noon), .unreadable)
        XCTAssertEqual(DesktopTightenRead.readable(TightenFile()).following(.unreadable, now: noon), .readable(TightenFile()))
    }

    // MARK: Before the hostname

    func testBrowserConnectionsAreDroppedBeforeTheHostnameWhenEverySiteIsBlocked() {
        let every = DesktopSiteRules.webScope(.readable(tighten(.browsers, until: at("16:00"))), now: noon, calendar: utc())
        XCTAssertTrue(DesktopSiteRules.dropsBeforeHostname(scope: every, sourceApp: chrome, isQUIC: false))
        XCTAssertTrue(DesktopSiteRules.dropsBeforeHostname(scope: every, sourceApp: nil, isQUIC: false))
        XCTAssertFalse(DesktopSiteRules.dropsBeforeHostname(scope: every, sourceApp: mail, isQUIC: true))
        // The media sites alone: only a browser's QUIC, so it falls back to TCP where the name shows.
        let media = DesktopSiteRules.webScope(.readable(tighten(.media, until: at("13:00"))), now: noon, calendar: utc())
        XCTAssertTrue(DesktopSiteRules.dropsBeforeHostname(scope: media, sourceApp: chrome, isQUIC: true))
        XCTAssertFalse(DesktopSiteRules.dropsBeforeHostname(scope: media, sourceApp: chrome, isQUIC: false))
        XCTAssertFalse(DesktopSiteRules.dropsBeforeHostname(scope: media, sourceApp: mail, isQUIC: true))
        // Nothing tightened: nothing dropped.
        XCTAssertFalse(DesktopSiteRules.dropsBeforeHostname(scope: DesktopWebScope(), sourceApp: chrome, isQUIC: true))
        // An unreadable file blocks every site in browsers, including connections with no app.
        XCTAssertTrue(DesktopSiteRules.dropsBeforeHostname(scope: DesktopSiteRules.unreadableScope, sourceApp: nil, isQUIC: false))
        XCTAssertEqual(decide("example.org", app: nil, DesktopSiteRules.unreadableScope).action, .block)
    }

    func testDomainsInTheFileAreNormalisedAndJunkIsDropped() {
        let scope = TightenScope(blockedDomains: ["Example.ORG.", "not a host"])
        let file = TightenFile(session: TightenSession(scope: scope, startedAt: noon, endsAt: at("13:00")))
        let on = DesktopSiteRules.webScope(.readable(file), now: noon, calendar: utc())
        XCTAssertEqual(on.blockedDomains, ["example.org"])
        XCTAssertEqual(decide("www.example.org", app: mail, on).action, .block)
    }

    // MARK: Browsers

    func testBrowserIdentifiersMatchThemselvesAndTheirHelpersOnly() {
        XCTAssertTrue(DesktopBrowsers.isBrowser("com.google.Chrome"))
        XCTAssertTrue(DesktopBrowsers.isBrowser("com.google.Chrome.helper.renderer"))
        XCTAssertTrue(DesktopBrowsers.isBrowser("EQHXZ8M8AV.com.google.Chrome"))
        XCTAssertFalse(DesktopBrowsers.isBrowser("com.google.Chromecast"))
        XCTAssertFalse(DesktopBrowsers.isBrowser("com.apple.Safaribooks"))
        XCTAssertFalse(DesktopBrowsers.isBrowser("eqhxz8m8av.com.apple.mail"))
        XCTAssertFalse(DesktopBrowsers.isBrowser("eqhxz8m8av.com.google.Chrome"))
        XCTAssertTrue(DesktopBrowsers.isBrowser("com.operasoftware.OperaGX"))
        XCTAssertEqual(DesktopBrowsers.withoutTeamPrefix("com.apple.Safari"), "com.apple.Safari")
    }

    // MARK: Desktop loosening rules

    func testDesktopLooseningRequiresKeyWhenSwitchingBetweenMediaAndBrowsers() {
        let media = DesktopSiteRules.scope(.media)!
        let browsers = DesktopSiteRules.scope(.browsers)!
        let both = browsers.merged(with: media)
        // On desktop, browsers-only does not cover media-in-every-app, and vice versa.
        XCTAssertFalse(DesktopSiteRules.covers(browsers, media))
        XCTAssertFalse(DesktopSiteRules.covers(media, browsers))
        XCTAssertTrue(DesktopSiteRules.covers(both, media))
        XCTAssertTrue(DesktopSiteRules.covers(both, browsers))
        // Subdomain coverage uses normalized domains.
        XCTAssertTrue(DesktopSiteRules.covers(TightenScope(blockedDomains: ["X.COM."]), TightenScope(blockedDomains: ["api.x.com"])))
        XCTAssertFalse(DesktopSiteRules.covers(TightenScope(blockedDomains: ["api.x.com"]), TightenScope(blockedDomains: ["x.com"])))
        // Strict hours: switching media <-> browsers needs the key; extending the same set is free.
        let mediaStrict = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: media)
        let browsersStrict = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: browsers)
        let longerMediaStrict = StrictHours(startMinute: 21 * 60, endMinute: 7 * 60, scope: media)
        let shorterMediaStrict = StrictHours(startMinute: 23 * 60, endMinute: 6 * 60, scope: media)
        XCTAssertTrue(DesktopSiteRules.isLoosening(mediaStrict, to: browsersStrict))
        XCTAssertTrue(DesktopSiteRules.isLoosening(browsersStrict, to: mediaStrict))
        XCTAssertFalse(DesktopSiteRules.isLoosening(mediaStrict, to: longerMediaStrict))
        XCTAssertTrue(DesktopSiteRules.isLoosening(mediaStrict, to: shorterMediaStrict))
        XCTAssertFalse(DesktopSiteRules.isLoosening(nil, to: mediaStrict))
        XCTAssertTrue(DesktopSiteRules.isLoosening(mediaStrict, to: nil))
        // Sessions: adding browsers onto media merges and is free; replacing media with browsers only loosens.
        let running = TightenSession(scope: media, startedAt: noon.addingTimeInterval(-60), endsAt: at("13:00"))
        let added = TightenPolicy.adding(browsers, until: at("14:00"), to: running, now: noon)
        XCTAssertFalse(DesktopSiteRules.isLoosening(running, to: added, now: noon))
        let replaced = TightenSession(scope: browsers, startedAt: running.startedAt, endsAt: at("14:00"))
        XCTAssertTrue(DesktopSiteRules.isLoosening(running, to: replaced, now: noon))
        let shortened = TightenSession(scope: both, startedAt: running.startedAt, endsAt: at("12:30"))
        XCTAssertTrue(DesktopSiteRules.isLoosening(running, to: shortened, now: noon))
        XCTAssertFalse(DesktopSiteRules.isLoosening(running, to: nil, now: at("13:00")))
    }

    // MARK: Anchor and disk validation

    func testDesktopAnchorFollowsProtectionAndSurvivesRoundTrip() throws {
        let activeAnchor = DesktopTightenAnchor.from(.readable(tighten(.media, until: at("13:00"))))
        let roundTripped = try DesktopTightenAnchor.decode(try DesktopTightenAnchor.encode(activeAnchor))
        XCTAssertEqual(roundTripped, activeAnchor)
        XCTAssertEqual(DesktopTightenRead.missing.following(anchor: roundTripped, now: noon), .unreadable)
        // Once the tighten has ended, a missing file reads as missing rather than stuck unreadable.
        XCTAssertEqual(DesktopTightenRead.missing.following(anchor: roundTripped, now: at("13:00")), .missing)
        // Strict hours protect all day.
        let strictAnchor = DesktopTightenAnchor.from(.readable(TightenFile(strict: StrictHours(scope: DesktopSiteRules.scope(.browsers)!))))
        XCTAssertEqual(DesktopTightenRead.missing.following(anchor: strictAnchor, now: noon), .unreadable)
        // Clearing with the key produces an empty file anchor that does not flag a later missing file.
        let clearedAnchor = DesktopTightenAnchor.from(.readable(TightenFile()))
        XCTAssertEqual(DesktopTightenRead.missing.following(anchor: clearedAnchor, now: noon), .missing)
        // Once unreadable, stays unreadable until a valid file is written.
        let unreadableAnchor = DesktopTightenAnchor.from(.unreadable)
        XCTAssertEqual(DesktopTightenRead.missing.following(anchor: unreadableAnchor, now: at("16:00")), .unreadable)
        XCTAssertEqual(DesktopTightenRead.readable(TightenFile()).following(anchor: unreadableAnchor, now: at("16:00")), .readable(TightenFile()))
    }

    func testFromDiskValidatesRegularFileSymlinkDirectorySizeAndCorrupt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("still-desktop-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent(TightenFile.fileName)
        // Missing.
        XCTAssertEqual(DesktopTightenRead.fromDisk(directory: dir), .missing)
        // Valid regular file.
        let saved = tighten(.media, until: at("13:00"))
        try TightenFile.encode(saved).write(to: fileURL)
        XCTAssertEqual(DesktopTightenRead.fromDisk(directory: dir), .readable(saved))
        // Empty file.
        try Data().write(to: fileURL)
        XCTAssertEqual(DesktopTightenRead.fromDisk(directory: dir), .unreadable)
        // Corrupt JSON.
        try Data("{bad".utf8).write(to: fileURL)
        XCTAssertEqual(DesktopTightenRead.fromDisk(directory: dir), .unreadable)
        // Oversized valid JSON (> maximumBytes).
        let padding = String(repeating: " ", count: DesktopTightenRead.maximumBytes)
        try Data((padding + "{}").utf8).write(to: fileURL)
        XCTAssertEqual(DesktopTightenRead.fromDisk(directory: dir), .unreadable)
        // Symlink to a valid file is rejected (O_NOFOLLOW).
        let target = dir.appendingPathComponent("real.json")
        try TightenFile.encode(saved).write(to: target)
        try FileManager.default.removeItem(at: fileURL)
        try FileManager.default.createSymbolicLink(at: fileURL, withDestinationURL: target)
        XCTAssertEqual(DesktopTightenRead.fromDisk(directory: dir), .unreadable)
        // Broken symlink is also unreadable, not missing.
        try FileManager.default.removeItem(at: target)
        XCTAssertEqual(DesktopTightenRead.fromDisk(directory: dir), .unreadable)
        // Directory at tighten.json is unreadable.
        try FileManager.default.removeItem(at: fileURL)
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: true)
        XCTAssertEqual(DesktopTightenRead.fromDisk(directory: dir), .unreadable)
    }
}
