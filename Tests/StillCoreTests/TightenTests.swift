import XCTest
@testable import StillCore

/// F4 rules: tightening is free, loosening needs the key. The property tests check `isLoosening`
/// against a separate, brute-force model of "blocks at least as much, for at least as long".
final class TightenTests: XCTestCase {
    private let x = "x", instagram = "ig", firefox = "firefox", maps = "maps"

    private func utc() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func london() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    // MARK: Sets

    func testEverySetStopsNewAppsWhileItsOn() {
        for preset in TightenPreset.allCases {
            let scope = TightenScope.preset(preset, mediaApps: [x, instagram], browserApps: [firefox], allowed: [maps])
            XCTAssertTrue(scope.deniesAppInstallation)
        }
        // A set that shields nothing changes nothing, installs included.
        XCTAssertFalse(TightenScope().deniesAppInstallation)
        XCTAssertFalse(TightenScope.preset(.media, mediaApps: [], browserApps: [], allowed: []).deniesAppInstallation)
        // An older file, written before this, gets it too: only tighter.
        let old = try! JSONDecoder().decode(TightenScope.self, from: Data(#"{"apps":["x"],"allApps":false,"allowed":[],"blockWeb":false,"denySiri":false}"#.utf8))
        XCTAssertTrue(old.deniesAppInstallation)
    }

    func testTheNightTagStartsTonightsSet() {
        // Tonight's set: the strict-hours set, or all but essentials.
        XCTAssertEqual(NightTag.preset(strict: nil), .allApps)
        let calls = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: TightenScope.preset(.callsOnly, mediaApps: [x], browserApps: [], allowed: []))
        XCTAssertEqual(NightTag.preset(strict: calls), .callsOnly)
        XCTAssertEqual(NightTag.length, .untilMorning)
        // Only from 18:00 until 06:00.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        let at = { (hour: Int, minute: Int) in calendar.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: hour, minute: minute))! }
        XCTAssertTrue(NightTag.isNight(at(18, 0), calendar: calendar))
        XCTAssertTrue(NightTag.isNight(at(23, 30), calendar: calendar))
        XCTAssertTrue(NightTag.isNight(at(5, 59), calendar: calendar))
        XCTAssertFalse(NightTag.isNight(at(6, 0), calendar: calendar))
        XCTAssertFalse(NightTag.isNight(at(12, 0), calendar: calendar))
        XCTAssertFalse(NightTag.isNight(at(17, 59), calendar: calendar))
    }

    func testPresetsBuildTheirScopes() {
        let media = TightenScope.preset(.media, mediaApps: [x, instagram], browserApps: [firefox], allowed: [maps])
        let sites = Set(MediaWebDomains.hosts)
        XCTAssertEqual(media, TightenScope(apps: [x, instagram], blockedDomains: sites))
        let browsers = TightenScope.preset(.browsers, mediaApps: [x], browserApps: [firefox], allowed: [maps])
        XCTAssertEqual(browsers, TightenScope(apps: [firefox], blockWeb: true))
        let all = TightenScope.preset(.allApps, mediaApps: [x], browserApps: [firefox], allowed: [maps])
        XCTAssertEqual(all, TightenScope(allApps: true, allowed: [maps], blockedDomains: sites))
        let calls = TightenScope.preset(.callsOnly, mediaApps: [x], browserApps: [firefox], allowed: [])
        XCTAssertEqual(calls, TightenScope(allApps: true, blockWeb: true, denySiri: true))
        XCTAssertEqual(calls.label, .callsOnly)
        XCTAssertEqual(all.label, .allApps)
        XCTAssertEqual(browsers.label, .browsers)
        XCTAssertEqual(media.label, .media)
        XCTAssertTrue(TightenScope.preset(.media, mediaApps: [], browserApps: [], allowed: []).isEmpty)
        // An allow list means nothing unless every app is shielded.
        XCTAssertEqual(TightenScope(apps: [x], allowed: [maps]).allowed, [])
    }

    /// X and Instagram's websites go with the X and Instagram set.
    func testTheMediaSetBlocksItsWebsitesAndDroppingThemIsLoosening() {
        let sites = Set(MediaWebDomains.hosts)
        let media = TightenScope.preset(.media, mediaApps: [x, instagram], browserApps: [], allowed: [])
        XCTAssertEqual(media.blockedDomains, sites)
        // Dropping a site, or every site, needs the key; blocking the whole web covers them.
        var fewer = media
        fewer.blockedDomains.remove("x.com")
        XCTAssertTrue(TightenPolicy.isLoosening(media, to: fewer))
        XCTAssertTrue(TightenPolicy.isLoosening(media, to: TightenScope(apps: [x, instagram])))
        XCTAssertFalse(TightenPolicy.isLoosening(media, to: TightenScope(apps: [x, instagram], blockWeb: true)))
        XCTAssertFalse(TightenPolicy.isLoosening(TightenScope(apps: [x, instagram]), to: media))
        // Merging keeps every site.
        XCTAssertEqual(TightenScope(apps: [x]).merged(with: media).blockedDomains, sites)
        // Strict hours saved before sites were part of the set decode without them, which is how
        // they were applied; saving them again adds the sites, and that's tightening.
        let old = try! JSONDecoder().decode(TightenScope.self, from: Data(#"{"apps":["x"],"allApps":false,"allowed":[],"blockWeb":false,"denySiri":false}"#.utf8))
        XCTAssertEqual(old.blockedDomains, [])
        XCTAssertFalse(TightenPolicy.isLoosening(old, to: TightenScope.preset(.media, mediaApps: [x], browserApps: [], allowed: [])))
        // A scope that blocks only sites isn't empty.
        XCTAssertFalse(TightenScope(blockedDomains: ["x.com"]).isEmpty)
    }

    func testSetsThatBlockTheWebCoverTheSitesAndLabelsIgnoreThem() {
        let preset = { (p: TightenPreset) in TightenScope.preset(p, mediaApps: [self.x, self.instagram], browserApps: [self.firefox], allowed: [self.maps]) }
        // Strict hours moving from X and Instagram (or all but essentials) to a set that blocks the
        // whole web keep every site, so it's free; the other way needs the key.
        for weaker in [TightenPreset.media, .allApps] {
            for stronger in [TightenPreset.callsOnly] {
                let old = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: preset(weaker))
                let new = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: preset(stronger))
                XCTAssertFalse(TightenPolicy.isLoosening(old, to: new))
                XCTAssertTrue(TightenPolicy.isLoosening(new, to: old))
            }
        }
        // Browsers blocks every site, so it covers the sites (but not the X and Instagram apps).
        XCTAssertTrue(preset(.browsers).blockWeb)
        XCTAssertTrue(TightenScope(apps: [x, instagram], blockWeb: true).covers(preset(.media)))
        // All but essentials merged with X and Instagram keeps the sites.
        XCTAssertEqual(preset(.allApps).merged(with: preset(.media)).blockedDomains, Set(MediaWebDomains.hosts))
        // The sites don't change a set's name.
        XCTAssertEqual(preset(.media).label, .media)
        XCTAssertEqual(preset(.allApps).label, .allApps)
        XCTAssertEqual(TightenScope(apps: [x], blockedDomains: ["x.com"]).label, TightenScope(apps: [x]).label)
    }

    func testCallsOnlyCoversEverySet() {
        let calls = TightenScope.preset(.callsOnly, mediaApps: [], browserApps: [], allowed: [])
        for preset in TightenPreset.allCases {
            let other = TightenScope.preset(preset, mediaApps: [x, instagram], browserApps: [firefox], allowed: [maps])
            XCTAssertTrue(calls.covers(other))
            XCTAssertFalse(TightenPolicy.isLoosening(other, to: calls))
        }
        // With the same allow list, Calls only still covers every set.
        let callsWithMaps = TightenScope.preset(.callsOnly, mediaApps: [], browserApps: [], allowed: [maps])
        for preset in TightenPreset.allCases {
            XCTAssertTrue(callsWithMaps.covers(.preset(preset, mediaApps: [x, instagram], browserApps: [firefox], allowed: [maps])))
        }
    }

    func testWeakerSetsDontCoverStrongerOnes() {
        let media = TightenScope(apps: [x, instagram])
        let browsers = TightenScope(apps: [firefox], blockWeb: true)
        let all = TightenScope(allApps: true)
        let calls = TightenScope(allApps: true, blockWeb: true, denySiri: true)
        XCTAssertFalse(media.covers(browsers))
        XCTAssertFalse(browsers.covers(media))
        XCTAssertFalse(all.covers(browsers))   // all apps doesn't block websites in other apps
        XCTAssertFalse(all.covers(calls))
        XCTAssertFalse(media.covers(all))
        XCTAssertTrue(all.covers(media))
        XCTAssertFalse(TightenScope(apps: [x]).covers(media))
    }

    func testAddingToTheAllowListIsLoosening() {
        let calls = TightenScope(allApps: true, blockWeb: true, denySiri: true)
        let callsWithMaps = TightenScope(allApps: true, allowed: [maps], blockWeb: true, denySiri: true)
        XCTAssertTrue(TightenPolicy.isLoosening(calls, to: callsWithMaps))
        XCTAssertFalse(TightenPolicy.isLoosening(callsWithMaps, to: calls))
        // Allowing an app that's also shielded by name leaves nothing more open.
        let callsMapsShielded = TightenScope(apps: [maps], allApps: true, allowed: [maps], blockWeb: true, denySiri: true)
        XCTAssertFalse(TightenPolicy.isLoosening(calls, to: callsMapsShielded))
        // A media set doesn't cover an allowed app the old set shielded.
        XCTAssertTrue(TightenPolicy.isLoosening(TightenScope(apps: [x]), to: TightenScope(allApps: true, allowed: [x])))
    }

    func testLeavingOpenBrickOpenIsFreeOnlyWhenTheSetIsMade() {
        let openBrick = "openbrick"
        // Made with OpenBrick left open: nothing existed to loosen.
        let made = StrictHours(scope: .preset(.callsOnly, mediaApps: [], browserApps: [], allowed: [openBrick]))
        XCTAssertFalse(TightenPolicy.isLoosening(nil, to: made))
        // A tighten made the same way is free too, and adding it to a stricter running one keeps that one's list.
        let now = date("2026-11-17T20:00:00Z")
        let strictest = TightenSession(scope: TightenScope(allApps: true, blockWeb: true, denySiri: true), startedAt: now, endsAt: now.addingTimeInterval(3600))
        let added = TightenPolicy.adding(made.scope, until: now.addingTimeInterval(3600), to: strictest, now: now)
        XCTAssertEqual(added.scope.allowed, [])
        XCTAssertFalse(TightenPolicy.isLoosening(strictest, to: added, now: now))
        // Leaving it open later, once Calls only exists without it, needs the key.
        let without = StrictHours(scope: .preset(.callsOnly, mediaApps: [], browserApps: [], allowed: []))
        XCTAssertTrue(TightenPolicy.isLoosening(without, to: made))
    }

    // MARK: Tighten now

    func testEndingEarlyShorteningOrWeakeningNeedsTheKey() {
        let now = date("2026-11-17T20:00:00Z")
        let running = TightenSession(scope: TightenScope(apps: [x, instagram]), startedAt: now, endsAt: now.addingTimeInterval(3600))
        XCTAssertTrue(TightenPolicy.isLoosening(running, to: nil, now: now))
        var shorter = running; shorter.endsAt = now.addingTimeInterval(1800)
        XCTAssertTrue(TightenPolicy.isLoosening(running, to: shorter, now: now))
        var fewer = running; fewer.scope = TightenScope(apps: [x])
        XCTAssertTrue(TightenPolicy.isLoosening(running, to: fewer, now: now))
        var longer = running; longer.endsAt = now.addingTimeInterval(7200)
        XCTAssertFalse(TightenPolicy.isLoosening(running, to: longer, now: now))
        var more = running; more.scope = TightenScope(apps: [x, instagram, firefox], blockWeb: true)
        XCTAssertFalse(TightenPolicy.isLoosening(running, to: more, now: now))
        // Once it has ended there's nothing to loosen.
        XCTAssertFalse(TightenPolicy.isLoosening(running, to: nil, now: now.addingTimeInterval(3600)))
        // Starting one is free.
        XCTAssertFalse(TightenPolicy.isLoosening(nil, to: running, now: now))
    }

    func testAddingMergesAndKeepsTheLaterEnd() {
        let now = date("2026-11-17T20:00:00Z")
        let running = TightenSession(scope: TightenScope(apps: [x]), startedAt: now, endsAt: now.addingTimeInterval(4 * 3600))
        let added = TightenPolicy.adding(TightenScope(apps: [firefox], blockWeb: true), until: now.addingTimeInterval(3600), to: running, now: now.addingTimeInterval(60))
        XCTAssertEqual(added.endsAt, running.endsAt)
        XCTAssertEqual(added.startedAt, running.startedAt)
        XCTAssertEqual(added.scope, TightenScope(apps: [x, firefox], blockWeb: true))
        // After the old one ended, a new one starts fresh.
        let later = now.addingTimeInterval(5 * 3600)
        let fresh = TightenPolicy.adding(TightenScope(apps: [firefox]), until: later.addingTimeInterval(3600), to: running, now: later)
        XCTAssertEqual(fresh, TightenSession(scope: TightenScope(apps: [firefox]), startedAt: later, endsAt: later.addingTimeInterval(3600)))
    }

    func testEndDates() {
        let calendar = utc()
        let evening = date("2026-11-17T22:30:00Z")
        XCTAssertEqual(TightenPolicy.endDate(.oneHour, from: evening, calendar: calendar), date("2026-11-17T23:30:00Z"))
        XCTAssertEqual(TightenPolicy.endDate(.fourHours, from: evening, calendar: calendar), date("2026-11-18T02:30:00Z"))
        XCTAssertEqual(TightenPolicy.endDate(.untilMorning, from: evening, calendar: calendar), date("2026-11-18T06:00:00Z"))
        // After midnight, "until morning" is this morning.
        XCTAssertEqual(TightenPolicy.endDate(.untilMorning, from: date("2026-11-18T02:00:00Z"), calendar: calendar), date("2026-11-18T06:00:00Z"))
        // At 06:00 exactly, it's the next morning.
        XCTAssertEqual(TightenPolicy.endDate(.untilMorning, from: date("2026-11-18T06:00:00Z"), calendar: calendar), date("2026-11-19T06:00:00Z"))
    }

    func testEndDatesAcrossClockChanges() {
        let calendar = london()
        // Clocks go forward at 01:00 GMT on 29 March 2026: 06:00 BST is 05:00 UTC, 7 hours after 22:00 GMT.
        let spring = date("2026-03-28T22:00:00Z")
        XCTAssertEqual(TightenPolicy.endDate(.untilMorning, from: spring, calendar: calendar), date("2026-03-29T05:00:00Z"))
        // An hour is an hour of real time, even across the gap.
        let beforeGap = date("2026-03-29T00:30:00Z")
        XCTAssertEqual(TightenPolicy.endDate(.oneHour, from: beforeGap, calendar: calendar).timeIntervalSince(beforeGap), 3600)
        // Clocks go back at 02:00 BST on 25 October 2026: 06:00 GMT is 06:00 UTC, 9 hours after 22:00 BST.
        let autumn = date("2026-10-24T21:00:00Z")
        XCTAssertEqual(TightenPolicy.endDate(.untilMorning, from: autumn, calendar: calendar), date("2026-10-25T06:00:00Z"))
        XCTAssertEqual(TightenPolicy.endDate(.fourHours, from: autumn, calendar: calendar).timeIntervalSince(autumn), 4 * 3600)
    }

    func testMonitorIntervalKeepsTheEndAndMovesTheStartBack() {
        let now = date("2026-11-17T20:00:00Z")
        let hour = TightenPolicy.monitorInterval(endingAt: now.addingTimeInterval(3600), now: now)
        XCTAssertEqual(hour, DateInterval(start: now, end: now.addingTimeInterval(3600)))
        let soon = TightenPolicy.monitorInterval(endingAt: now.addingTimeInterval(300), now: now)
        XCTAssertEqual(soon?.end, now.addingTimeInterval(300))
        XCTAssertEqual(soon?.duration, 15 * 60)
        XCTAssertNil(TightenPolicy.monitorInterval(endingAt: now, now: now))
    }

    // MARK: Strict hours

    func testWindowsAcrossMidnight() {
        let strict = StrictHours(scope: TightenScope(apps: [x]))
        XCTAssertTrue(strict.crossesMidnight)
        XCTAssertEqual(strict.durationMinutes, 8 * 60)
        XCTAssertTrue(strict.isValid)
        let calendar = utc()
        XCTAssertFalse(strict.isActive(at: date("2026-11-17T21:59:00Z"), calendar: calendar))
        XCTAssertTrue(strict.isActive(at: date("2026-11-17T22:00:00Z"), calendar: calendar))
        XCTAssertTrue(strict.isActive(at: date("2026-11-18T00:00:00Z"), calendar: calendar))
        XCTAssertTrue(strict.isActive(at: date("2026-11-18T05:59:00Z"), calendar: calendar))
        XCTAssertFalse(strict.isActive(at: date("2026-11-18T06:00:00Z"), calendar: calendar))
        let day = StrictHours(startMinute: 9 * 60, endMinute: 17 * 60, scope: TightenScope(apps: [x]))
        XCTAssertFalse(day.crossesMidnight)
        XCTAssertTrue(day.contains(minuteOfDay: 9 * 60))
        XCTAssertFalse(day.contains(minuteOfDay: 17 * 60))
        XCTAssertFalse(day.contains(minuteOfDay: 23 * 60))
    }

    func testStrictHoursFollowTheWallClockWhenClocksChange() {
        let calendar = london()
        let strict = StrictHours(startMinute: 60, endMinute: 3 * 60, scope: TightenScope(apps: [x]))
        // 29 March 2026: 01:00 GMT becomes 02:00 BST.
        XCTAssertFalse(strict.isActive(at: date("2026-03-29T00:59:00Z"), calendar: calendar))
        XCTAssertTrue(strict.isActive(at: date("2026-03-29T01:00:00Z"), calendar: calendar))   // 02:00 BST
        XCTAssertFalse(strict.isActive(at: date("2026-03-29T02:00:00Z"), calendar: calendar))  // 03:00 BST
    }

    func testInvalidWindows() {
        XCTAssertFalse(StrictHours(startMinute: 600, endMinute: 600, scope: TightenScope(apps: [x])).isValid)
        XCTAssertFalse(StrictHours(startMinute: 600, endMinute: 614, scope: TightenScope(apps: [x])).isValid)
        XCTAssertTrue(StrictHours(startMinute: 600, endMinute: 615, scope: TightenScope(apps: [x])).isValid)
        XCTAssertTrue(StrictHours(startMinute: 1430, endMinute: 5, scope: TightenScope(apps: [x])).isValid)
        XCTAssertFalse(StrictHours(startMinute: 1440, endMinute: 60, scope: TightenScope(apps: [x])).isValid)
        XCTAssertFalse(StrictHours(scope: TightenScope()).isValid)
    }

    func testStrictHoursChanges() {
        let base = StrictHours(scope: TightenScope(apps: [x, instagram]))
        XCTAssertFalse(TightenPolicy.isLoosening(nil, to: base))            // adding is free
        XCTAssertTrue(TightenPolicy.isLoosening(base, to: nil))             // removing needs the key
        var earlier = base; earlier.startMinute = 21 * 60
        XCTAssertFalse(TightenPolicy.isLoosening(base, to: earlier))        // longer
        var later = base; later.startMinute = 23 * 60
        XCTAssertTrue(TightenPolicy.isLoosening(base, to: later))           // shorter
        var moved = base; moved.startMinute = 20 * 60; moved.endMinute = 4 * 60
        XCTAssertTrue(TightenPolicy.isLoosening(base, to: moved))           // same length, moved
        var calls = base; calls.scope = TightenScope(allApps: true, blockWeb: true, denySiri: true)
        XCTAssertFalse(TightenPolicy.isLoosening(base, to: calls))          // stronger set
        XCTAssertTrue(TightenPolicy.isLoosening(calls, to: base))           // weaker set
        var allowMaps = calls; allowMaps.scope.allowed = [maps]
        XCTAssertTrue(TightenPolicy.isLoosening(calls, to: allowMaps))      // allow list grew
        var broken = base; broken.endMinute = broken.startMinute
        XCTAssertTrue(TightenPolicy.isLoosening(base, to: broken))          // invalid counts as loosening
        var allDay = base; allDay.startMinute = 0; allDay.endMinute = 1439
        XCTAssertTrue(TightenPolicy.isLoosening(base, to: allDay))          // misses 23:59
    }

    func testWakesStayInOneDayAndLastAtLeastFifteenMinutes() {
        XCTAssertEqual(TightenPolicy.wake(atMinute: 0), StrictWake(startMinute: 0, endMinute: 1439, wakesAtEnd: false))
        XCTAssertEqual(TightenPolicy.wake(atMinute: 22 * 60), StrictWake(startMinute: 1320, endMinute: 1439, wakesAtEnd: false))
        XCTAssertEqual(TightenPolicy.wake(atMinute: 1424), StrictWake(startMinute: 1424, endMinute: 1439, wakesAtEnd: false))
        XCTAssertEqual(TightenPolicy.wake(atMinute: 1425), StrictWake(startMinute: 1410, endMinute: 1425, wakesAtEnd: true))
        XCTAssertEqual(TightenPolicy.wake(atMinute: 1439), StrictWake(startMinute: 1424, endMinute: 1439, wakesAtEnd: true))
        for boundary in 0..<StrictHours.minutesPerDay {
            let wake = TightenPolicy.wake(atMinute: boundary)
            XCTAssertTrue(wake.startMinute >= 0 && wake.endMinute < StrictHours.minutesPerDay)
            XCTAssertTrue(wake.endMinute - wake.startMinute >= 15)
            XCTAssertEqual(wake.wakesAtEnd ? wake.endMinute : wake.startMinute, boundary)
        }
    }

    // MARK: The file and the plan

    func testPlanFollowsTheFile() throws {
        let calendar = utc()
        let now = date("2026-11-17T23:00:00Z")
        let session = TightenSession(scope: TightenScope(apps: [x]), startedAt: now, endsAt: now.addingTimeInterval(3600))
        let strict = StrictHours(scope: TightenScope(allApps: true, blockWeb: true, denySiri: true))
        let file = TightenFile(session: session, strict: strict, browserApps: [firefox], allowedApps: [])
        XCTAssertEqual(TightenPlan.decide(file, now: now, calendar: calendar), TightenPlan(tighten: session.scope, strict: strict.scope, guardOn: true))
        XCTAssertEqual(TightenPlan.decide(file, now: now.addingTimeInterval(3600), calendar: calendar), TightenPlan(strict: strict.scope, guardOn: true))
        // Outside the window the guard stays on all day: no deleting apps, no moving the clock.
        XCTAssertEqual(TightenPlan.decide(file, now: date("2026-11-18T06:00:00Z"), calendar: calendar), TightenPlan(guardOn: true))
        XCTAssertEqual(TightenPlan.decide(TightenFile(), now: now, calendar: calendar), TightenPlan())
        XCTAssertEqual(try TightenFile.decode(try TightenFile.encode(file)), file)
    }

    func testFilesFromOtherVersionsStillRead() throws {
        let file = try TightenFile.decode(Data(#"{"strict":{"startMinute":1320,"endMinute":360,"scope":{"apps":["x"]}}}"#.utf8))
        XCTAssertEqual(file.strict, StrictHours(scope: TightenScope(apps: ["x"])))
        XCTAssertEqual(file.browserApps, [])
        XCTAssertEqual(try TightenFile.decode(Data("{}".utf8)), TightenFile())
    }

    func testWakeEventsNameTheirBoundary() {
        let strict = StrictHours(startMinute: 22 * 60, endMinute: 1430, scope: TightenScope(apps: [x]))
        // 22:00 wakes at its interval's start; 23:50 (after 23:44) wakes at its interval's end.
        XCTAssertEqual(TightenPolicy.wakeEvent(activity: TightenPolicy.strictStartActivity, didEnd: false, strict: strict), .strictStart)
        XCTAssertEqual(TightenPolicy.wakeEvent(activity: TightenPolicy.strictStartActivity, didEnd: true, strict: strict), TightenWake.none)
        XCTAssertEqual(TightenPolicy.wakeEvent(activity: TightenPolicy.strictEndActivity, didEnd: true, strict: strict), .strictEnd)
        XCTAssertEqual(TightenPolicy.wakeEvent(activity: TightenPolicy.strictEndActivity, didEnd: false, strict: strict), TightenWake.none)
        XCTAssertEqual(TightenPolicy.wakeEvent(activity: TightenPolicy.tightenActivity, didEnd: true, strict: nil), .tightenEnd)
        XCTAssertEqual(TightenPolicy.wakeEvent(activity: TightenPolicy.strictEndActivity, didEnd: true, strict: nil), TightenWake.none)
        XCTAssertEqual(TightenPolicy.wakeEvent(activity: "still.lockdown", didEnd: true, strict: strict), TightenWake.none)
    }

    func testEarlyWakesAtBoundaries() {
        let calendar = utc()
        let strict = StrictHours(scope: TightenScope(apps: [x]))   // 22:00 to 06:00
        let file = TightenFile(strict: strict)
        // A start wake up to 15 minutes early applies it, and so does the app opened then.
        XCTAssertEqual(TightenPlan.decide(file, now: date("2026-11-17T21:50:00Z"), calendar: calendar, wake: .strictStart).strict, strict.scope)
        XCTAssertEqual(TightenPlan.decide(file, now: date("2026-11-17T21:50:00Z"), calendar: calendar).strict, strict.scope)
        XCTAssertNil(TightenPlan.decide(file, now: date("2026-11-17T21:40:00Z"), calendar: calendar).strict)
        // An end wake up to 5 minutes early ends it; the clock alone doesn't.
        XCTAssertNil(TightenPlan.decide(file, now: date("2026-11-18T05:57:00Z"), calendar: calendar, wake: .strictEnd).strict)
        XCTAssertEqual(TightenPlan.decide(file, now: date("2026-11-18T05:57:00Z"), calendar: calendar).strict, strict.scope)
        // Any earlier, an end wake doesn't end it: the next clock check does.
        XCTAssertEqual(TightenPlan.decide(file, now: date("2026-11-18T05:50:00Z"), calendar: calendar, wake: .strictEnd).strict, strict.scope)
        XCTAssertNil(TightenPlan.decide(file, now: date("2026-11-18T06:00:00Z"), calendar: calendar).strict)

        let now = date("2026-11-17T12:00:00Z")
        let session = TightenSession(scope: TightenScope(apps: [x]), startedAt: now, endsAt: now.addingTimeInterval(3600))
        let tightened = TightenFile(session: session)
        let nearEnd = now.addingTimeInterval(3600 - 120)
        XCTAssertEqual(TightenPlan.decide(tightened, now: nearEnd, calendar: calendar, wake: .tightenEnd), TightenPlan())
        XCTAssertEqual(TightenPlan.decide(tightened, now: nearEnd, calendar: calendar).tighten, session.scope)
        // Far too early: keep it, and register another end wake.
        let early = TightenPlan.decide(tightened, now: now.addingTimeInterval(1800), calendar: calendar, wake: .tightenEnd)
        XCTAssertEqual(early, TightenPlan(tighten: session.scope, rescheduleTightenEnd: session.endsAt))
    }

    // MARK: Properties

    /// Small deterministic generator, so a failure always reproduces.
    private struct SplitMix {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func int(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
        mutating func bool() -> Bool { next() & 1 == 1 }
    }

    private let universe = ["a", "b", "c", "d"]
    /// Stands for every app no scope names.
    private let unnamed = "unnamed-app"

    private func randomScope(_ rng: inout SplitMix) -> TightenScope {
        func subset(_ rng: inout SplitMix) -> Set<String> { Set(universe.filter { _ in rng.int(3) == 0 }) }
        return TightenScope(apps: subset(&rng), allApps: rng.bool(), allowed: subset(&rng), blockWeb: rng.bool(), denySiri: rng.bool())
    }

    /// Brute-force model of what a scope blocks, written apart from `covers`.
    private func blocked(_ scope: TightenScope) -> Set<String> {
        var out = Set<String>()
        for app in universe + [unnamed] where scope.apps.contains(app) || (scope.allApps && !scope.allowed.contains(app)) { out.insert(app) }
        if scope.blockWeb { out.insert("web") }
        if scope.denySiri { out.insert("siri") }
        return out
    }

    private func modelContains(_ start: Int, _ end: Int, _ minute: Int) -> Bool {
        // Walk forward from the start; the window is the minutes reached before the end.
        var m = start
        while m != end {
            if m == minute { return true }
            m = (m + 1) % 1440
        }
        return false
    }

    func testPropertyScopesJudgedNotLooseningBlockAtLeastAsMuch() {
        var rng = SplitMix(state: 4)
        var notLoosening = 0
        for _ in 0..<4000 {
            let old = randomScope(&rng), new = randomScope(&rng)
            let superset = blocked(new).isSuperset(of: blocked(old))
            XCTAssertEqual(TightenPolicy.isLoosening(old, to: new), !superset)
            if superset { notLoosening += 1 }
            // Merging never loosens either side.
            let merged = old.merged(with: new)
            XCTAssertTrue(blocked(merged).isSuperset(of: blocked(old).union(blocked(new))))
            XCTAssertFalse(TightenPolicy.isLoosening(old, to: merged))
            XCTAssertFalse(TightenPolicy.isLoosening(new, to: merged))
        }
        XCTAssertTrue(notLoosening > 200)   // the property isn't passing vacuously
    }

    func testPropertySessionsJudgedNotLooseningBlockAtLeastAsMuchForAtLeastAsLong() {
        var rng = SplitMix(state: 7)
        let now = date("2026-11-17T20:00:00Z")
        var checked = 0
        for _ in 0..<3000 {
            let old = TightenSession(scope: randomScope(&rng), startedAt: now.addingTimeInterval(-3600),
                                     endsAt: now.addingTimeInterval(Double(rng.int(9) - 2) * 900))
            let new: TightenSession? = rng.int(10) == 0 ? nil
                : TightenSession(scope: randomScope(&rng), startedAt: now, endsAt: now.addingTimeInterval(Double(rng.int(9) - 2) * 900))
            // Model: every remaining minute of the old one is covered, app by app.
            var superset = true
            var t = now
            while t < old.endsAt {
                if let new, t < new.endsAt, blocked(new.scope).isSuperset(of: blocked(old.scope)) {} else { superset = false }
                t = t.addingTimeInterval(60)
            }
            XCTAssertEqual(TightenPolicy.isLoosening(old, to: new, now: now), !superset)
            if superset, new != nil, old.isActive(at: now) { checked += 1 }
            // Adding never loosens.
            let added = TightenPolicy.adding(randomScope(&rng), until: now.addingTimeInterval(Double(rng.int(8)) * 900), to: old, now: now)
            XCTAssertFalse(TightenPolicy.isLoosening(old, to: added, now: now))
        }
        XCTAssertTrue(checked > 50)
    }

    func testPropertyStrictHoursJudgedNotLooseningCoverEveryMinuteAndApp() {
        var rng = SplitMix(state: 11)
        var checked = 0
        func window(_ rng: inout SplitMix) -> (Int, Int) {
            // Mostly on the quarter hour, so windows overlap often; sometimes any minute.
            rng.bool() ? (rng.int(96) * 15, rng.int(96) * 15) : (rng.int(1440), rng.int(1440))
        }
        for _ in 0..<600 {
            let (os, oe) = window(&rng), (ns, ne) = window(&rng)
            let old = StrictHours(startMinute: os, endMinute: oe, scope: randomScope(&rng))
            let new = StrictHours(startMinute: ns, endMinute: ne, scope: randomScope(&rng))
            guard old.isValid else { continue }
            var superset = new.isValid && blocked(new.scope).isSuperset(of: blocked(old.scope))
            for minute in 0..<1440 where superset {
                XCTAssertEqual(old.contains(minuteOfDay: minute), modelContains(os, oe, minute))
                if modelContains(os, oe, minute) && !modelContains(ns, ne, minute) { superset = false }
            }
            XCTAssertEqual(TightenPolicy.isLoosening(old, to: new), !superset)
            if superset { checked += 1 }
        }
        XCTAssertTrue(checked > 10)
    }
}
