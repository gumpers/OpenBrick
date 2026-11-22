import XCTest
@testable import StillCore

final class MediaProtectionStatusTests: XCTestCase {
    // en_GB prints a 24-hour clock with no am/pm, so these strings are the same on every platform's ICU.
    private let london = MediaStatusFormat(locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "Europe/London")!)
    private var now: Date { at(15, 0) }

    private func at(_ hour: Int, _ minute: Int, day: Int = 10) -> Date {
        london.calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    /// Set up, running, key paired, model ready.
    private var running: MediaProtectionInput {
        var settings = MediaFilterSettings()
        settings.enabled = true
        return MediaProtectionInput(tunnel: .running, certificate: .trusted, keyPaired: true, settings: settings, model: .warm,
                                    counts: MediaCounts(images: 23, videos: 2, since: at(9, 0)))
    }

    private func resolve(_ change: (inout MediaProtectionInput) -> Void = { _ in }) -> MediaProtectionStatus {
        var input = running
        change(&input)
        return MediaProtectionStatus.resolve(input, now: now, format: london)
    }

    /// ICU puts a narrow no-break space before am/pm. Keep it in the UI (it stops "pm" wrapping), ignore it here.
    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    func testRunningFiltersBothApps() {
        let status = resolve()
        XCTAssertEqual(status.tone, .on)
        XCTAssertEqual(status.headline, "Filtering X and Instagram.")
        XCTAssertEqual(status.detail, "Since 09:00, 23 images and 2 videos were hidden. Nothing left this phone.")
        XCTAssertEqual(status.certificate, "Trusted")
        XCTAssertEqual(status.key, "Paired")
        XCTAssertEqual(status.model, "On device · ready")
        XCTAssertEqual(status.primary?.kind, .pauseWithKey)
        XCTAssertEqual(status.primary?.title, "Pause with your key")
        XCTAssertTrue(status.primary?.needsKey ?? false)
    }

    func testHeadlineNamesOnlyTheChosenApps() {
        XCTAssertEqual(resolve { $0.settings.platforms = [.x] }.headline, "Filtering X.")
        XCTAssertEqual(resolve { $0.settings.platforms = [.instagram] }.headline, "Filtering Instagram.")
        let none = resolve { $0.settings.platforms = [] }
        XCTAssertEqual(none.tone, .attention)
        XCTAssertEqual(none.headline, "No apps are being filtered.")
    }

    func testCountsLineGrammar() {
        func line(_ images: Int, _ videos: Int, since: Date?) -> String {
            MediaProtectionStatus.countsLine(MediaCounts(images: images, videos: videos, since: since), now: now, format: london)
        }
        XCTAssertEqual(line(1, 0, since: at(9, 0)), "Since 09:00, 1 image was hidden. Nothing left this phone.")
        XCTAssertEqual(line(0, 1, since: at(9, 0)), "Since 09:00, 1 video was hidden. Nothing left this phone.")
        XCTAssertEqual(line(1, 1, since: at(9, 0)), "Since 09:00, 1 image and 1 video were hidden. Nothing left this phone.")
        XCTAssertEqual(line(0, 0, since: at(9, 0)), "Nothing has been hidden since 09:00.")
        // Midnight, no start time, a start in the future or yesterday all read as "today".
        XCTAssertEqual(line(4, 0, since: at(0, 0)), "So far today, 4 images were hidden. Nothing left this phone.")
        XCTAssertEqual(line(4, 0, since: nil), "So far today, 4 images were hidden. Nothing left this phone.")
        XCTAssertEqual(line(4, 0, since: at(16, 0)), "So far today, 4 images were hidden. Nothing left this phone.")
        XCTAssertEqual(line(4, 0, since: at(9, 0, day: 9)), "So far today, 4 images were hidden. Nothing left this phone.")
        XCTAssertEqual(line(0, 0, since: nil), "Nothing has been hidden today.")
        XCTAssertEqual(line(-3, 0, since: nil), "Nothing has been hidden today.")
    }

    func testTimeFollowsTheInjectedLocale() {
        let us = MediaStatusFormat(locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "America/New_York")!)
        var settings = running.settings
        let pause = us.calendar.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 15, minute: 40))!
        settings.pausedUntil = pause
        var input = running
        input.settings = settings
        let status = MediaProtectionStatus.resolve(input, now: pause.addingTimeInterval(-600), format: us)
        XCTAssertEqual(plain(status.headline), "Paused until 3:40 PM.")
        // A pause that ends on another day names the day.
        XCTAssertEqual(plain(london.time(at(8, 30, day: 11), relativeTo: now)), "Wed 08:30")
    }

    func testPausedOffersResumeWithoutTheKey() {
        let status = resolve { $0.settings.pausedUntil = self.at(15, 40) }
        XCTAssertEqual(status.tone, .paused)
        XCTAssertEqual(status.headline, "Paused until 15:40.")
        XCTAssertEqual(status.detail, "X and Instagram load as normal until then. Resuming doesn't need your key.")
        XCTAssertEqual(status.primary?.kind, .resume)
        XCTAssertFalse(status.primary?.needsKey ?? true)
        XCTAssertEqual(resolve { $0.settings.platforms = [.x]; $0.settings.pausedUntil = self.at(15, 40) }.detail,
                       "X loads as normal until then. Resuming doesn't need your key.")
        // A pause that has run out is just filtering again.
        XCTAssertEqual(resolve { $0.settings.pausedUntil = self.at(14, 0) }.tone, .on)
        for tunnel in [MediaTunnelState.stopped, .failed] {
            let interrupted = resolve { $0.settings.pausedUntil = self.at(15, 40); $0.tunnel = tunnel }
            XCTAssertEqual(interrupted.tone, .off)
            XCTAssertEqual(interrupted.headline, "Filtering is off.")
            XCTAssertEqual(interrupted.primary?.kind, .start)
        }
        XCTAssertEqual(resolve { $0.settings.pausedUntil = self.at(15, 40); $0.tunnel = .starting }.headline, "Starting the filter.")
    }

    func testOffClosesTheAppsAndStartsWithoutTheKey() {
        let stopped = resolve { $0.settings.enabled = false; $0.tunnel = .stopped; $0.appsShielded = true }
        XCTAssertEqual(stopped.tone, .off)
        XCTAssertEqual(stopped.headline, "Filtering is off. X and Instagram are closed until it's back.")
        XCTAssertEqual(stopped.detail, "Turning it on doesn't need your key.")
        XCTAssertEqual(stopped.primary?.kind, .start)
        XCTAssertEqual(stopped.primary?.title, "Turn filtering on")

        let fromSettings = resolve { $0.tunnel = .stopped; $0.appsShielded = true }
        XCTAssertEqual(fromSettings.tone, .off)
        XCTAssertEqual(fromSettings.detail, "It was switched off outside OpenBrick. Turning it back on doesn't need your key.")

        let failed = resolve { $0.tunnel = .failed; $0.appsShielded = true }
        XCTAssertEqual(failed.detail, "The filter stopped with an error. Try turning it on again.")

        XCTAssertEqual(resolve { $0.tunnel = .stopped; $0.settings.platforms = [.instagram]; $0.appsShielded = true }.headline,
                       "Filtering is off. Instagram is closed until it's back.")
        // Without a shield, never claim the apps are closed.
        let unshielded = resolve { $0.settings.enabled = false; $0.tunnel = .stopped }
        XCTAssertEqual(unshielded.headline, "Filtering is off.")
        XCTAssertEqual(unshielded.detail, "X and Instagram photos and videos load unchecked. Turning it on doesn't need your key.")
        // Running but switched off in Still: the tunnel is on its way down.
        XCTAssertEqual(resolve { $0.settings.enabled = false }.tone, .off)
    }

    func testStartingHasNoAction() {
        let status = resolve { $0.tunnel = .starting }
        XCTAssertEqual(status.headline, "Starting the filter.")
        XCTAssertEqual(status.tone, .attention)
        XCTAssertNil(status.primary)
    }

    func testOneStepLeftTrustTheCertificate() {
        let status = resolve { $0.certificate = .installedUntrusted; $0.tunnel = .stopped; $0.settings.enabled = false }
        XCTAssertEqual(status.tone, .attention)
        XCTAssertEqual(status.headline, "One step left: trust the certificate.")
        XCTAssertEqual(status.detail, "Open Settings › General › About › Certificate Trust Settings and turn on Still on-device filter.")
        XCTAssertEqual(status.certificate, "Not trusted yet")
        XCTAssertEqual(status.primary?.kind, .openCertificateSettings)
        XCTAssertEqual(status.primary?.title, "Trust the certificate")
        // With the tunnel up, media fails TLS until trust is on. Say so.
        XCTAssertEqual(resolve { $0.certificate = .installedUntrusted }.detail, "X and Instagram media won't load until it's trusted.")
        let missing = resolve { $0.certificate = .missing; $0.tunnel = .stopped }
        XCTAssertEqual(missing.headline, "One step left: install the certificate.")
        XCTAssertEqual(missing.primary?.title, "Install the certificate")
        XCTAssertEqual(missing.certificate, "Not installed")
    }

    func testOneStepLeftAllowTheFilter() {
        let status = resolve { $0.tunnel = .notInstalled; $0.settings.enabled = false }
        XCTAssertEqual(status.headline, "One step left: allow the filter.")
        XCTAssertEqual(status.primary?.kind, .continueSetup)
        XCTAssertEqual(status.primary?.title, "Allow the filter")
    }

    func testNotSetUpIsTheStubState() {
        let fresh = MediaProtectionStatus.resolve(MediaProtectionInput(), now: now, format: london)
        XCTAssertEqual(fresh.tone, .attention)
        XCTAssertEqual(fresh.headline, "Filtering isn't set up yet.")
        XCTAssertEqual(fresh.detail, "It takes a few minutes, all on this phone.")
        XCTAssertEqual(fresh.primary?.kind, .continueSetup)
        XCTAssertEqual(fresh.primary?.title, "Set up")
        XCTAssertEqual(fresh.key, "Not paired")
        XCTAssertEqual(fresh.model, "On device · loading")
        let partway = MediaProtectionStatus.resolve(MediaProtectionInput(keyPaired: true), now: now, format: london)
        XCTAssertEqual(partway.primary?.title, "Continue setup")
    }

    func testRunningWithoutAKeyAsksForOne() {
        let status = resolve { $0.keyPaired = false }
        XCTAssertEqual(status.tone, .on)
        XCTAssertEqual(status.primary?.kind, .pairKey)
        XCTAssertEqual(status.key, "Not paired")
        XCTAssertTrue(status.detail.hasSuffix("Without a key, the filter can't be paused or turned off."))
    }

    func testModelOutageFollowsFailMode() {
        let closed = resolve { $0.model = .unavailable }
        XCTAssertEqual(closed.tone, .attention)
        XCTAssertEqual(closed.headline, "The model isn't available, so media is held back.")
        XCTAssertEqual(closed.model, "On device · not available")
        let open = resolve { $0.model = .unavailable; $0.settings.failMode = .open }
        XCTAssertEqual(open.tone, .off)
        XCTAssertEqual(open.headline, "The model isn't available, so nothing is being checked.")
        let checkpoint = resolve { $0.model = .unavailable; $0.settings.backends = [.checkpoint] }
        XCTAssertEqual(checkpoint.headline, "Your checkpoint isn't answering, so media is held back.")
        XCTAssertEqual(checkpoint.model, "Your checkpoint · not available")
        let loading = resolve { $0.model = .loading }
        XCTAssertEqual(loading.tone, .attention)
        XCTAssertEqual(loading.headline, "The model is loading.")
        XCTAssertEqual(loading.detail, "Filtering isn't ready yet.")
    }

    func testSetupResumesAtTheFirstMissingStep() {
        XCTAssertEqual(MediaSetupStep.resume(for: MediaProtectionInput()), .certificate)
        XCTAssertEqual(MediaSetupStep.resume(for: MediaProtectionInput(certificate: .trusted)), .filter)
        XCTAssertEqual(MediaSetupStep.resume(for: MediaProtectionInput(tunnel: .stopped, certificate: .trusted)), .key)
        XCTAssertEqual(MediaSetupStep.resume(for: running), .check)
    }

    func testProtectionCheckRowsAndSummary() {
        let empty = MediaProtectionCheck()
        XCTAssertFalse(empty.hasRun)
        XCTAssertEqual(empty.rows.map(\.value), ["Not checked", "Not checked", "Not checked", "Not checked", "Not checked"])
        XCTAssertEqual(empty.summary, "OpenBrick uses its own test images for this, not anything from your feed.")
        let pass = MediaProtectionCheck(tunnelRunning: true, certificateTrusted: true, testImageBlocked: true, cleanImageAllowed: true, modelWarm: true)
        XCTAssertTrue(pass.passed)
        XCTAssertEqual(pass.rows.map(\.value), ["Running", "Trusted", "Hidden", "Shown", "Ready"])
        var leak = pass
        leak.testImageBlocked = false
        XCTAssertFalse(leak.passed)
        XCTAssertEqual(leak.rows[2].value, "Got through")
        XCTAssertEqual(leak.summary, "The test image got through. Run the check again, and if it fails twice, turn the filter off and on.")
        var stopped = leak
        stopped.tunnelRunning = false
        XCTAssertEqual(stopped.summary, "The filter isn't running. Go back a step and allow it.")
    }
}
