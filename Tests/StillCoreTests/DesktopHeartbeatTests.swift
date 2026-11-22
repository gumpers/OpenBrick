import XCTest
@testable import StillCore

/// Desktop parity, Mac step 4: Mac filter heartbeat and clock-jump tamper ledger.
/// Runs on Linux too (scripts/test-portable-core.sh), so no assertion messages.
///
/// Times are offsets in seconds from `base`. In boot-1 the clocks start at 1000 s, so by default
/// wall, continuous and awake time all move together (an awake Mac with a correct clock).
final class DesktopHeartbeatTests: XCTestCase {
    private let base = ISO8601DateFormatter().date(from: "2026-11-20T22:00:00Z")!

    private func utc() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func time(_ date: Date) -> String {
        PresenceClock.time(date, locale: Locale(identifier: "en_AU"), timeZone: TimeZone(identifier: "UTC")!)
    }

    private func at(_ offset: TimeInterval) -> Date { base.addingTimeInterval(offset) }

    private func clock(_ offset: TimeInterval, continuous: TimeInterval? = nil,
                       awake: TimeInterval? = nil, boot: String? = "boot-1") -> DesktopClockReading {
        DesktopClockReading(wall: at(offset), continuousSeconds: continuous ?? (1000 + offset),
                            awakeSeconds: awake ?? (1000 + offset), bootSession: boot)
    }

    /// A sample from the instance that started at `started` (default: the one started at 0).
    private func sample(_ offset: TimeInterval, continuous: TimeInterval? = nil, awake: TimeInterval? = nil,
                        boot: String? = "boot-1", running: Bool = true, started: TimeInterval = 0,
                        startedAwake: TimeInterval? = nil, previous: DesktopHeartbeatPrevious? = nil) -> DesktopHeartbeatSample {
        DesktopHeartbeatSample(at: at(offset), continuousSeconds: continuous ?? (1000 + offset),
                               awakeSeconds: awake ?? (1000 + offset), bootSession: boot, running: running,
                               startedAt: at(started), startedAwakeSeconds: startedAwake ?? (1000 + started),
                               previous: previous)
    }

    private func filterOff(_ ledger: DesktopHeartbeatLedger) -> [DesktopTamperEvent] { ledger.events.filter { $0.kind == .filterOff } }
    private func jumps(_ ledger: DesktopHeartbeatLedger) -> [DesktopTamperEvent] { ledger.events.filter { $0.kind == .clockJump } }

    // MARK: No false records

    func testHealthyHeartbeatsAndSleepRecordNothing() {
        var ledger = DesktopHeartbeatLedger()
        for t in stride(from: 0.0, through: 90, by: 30) {
            ledger.observe(.readable(sample(t)), hostClock: clock(t), protecting: true)
        }
        XCTAssertTrue(ledger.events.isEmpty)
        // Asleep 8 h: wall and continuous move 8 h, awake 5 s. The app wakes before the filter writes.
        let h8: TimeInterval = 8 * 3600
        ledger.observe(.readable(sample(90)), hostClock: clock(90 + h8, continuous: 1090 + h8, awake: 1095), protecting: true)
        ledger.observe(.readable(sample(100 + h8, continuous: 1100 + h8, awake: 1100)),
                       hostClock: clock(100 + h8, continuous: 1100 + h8, awake: 1100), protecting: true)
        XCTAssertTrue(ledger.events.isEmpty)
    }

    func testTheSameInstanceSeenAfterTheAppWasClosedIsNoGap() {
        // Review finding 2: the app closed for 3 h while the filter kept running.
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: true)
        ledger.observe(.readable(sample(3 * 3600)), hostClock: clock(3 * 3600 + 5), protecting: true)
        XCTAssertTrue(ledger.events.isEmpty)
    }

    func testANormalRebootIsNoGapEvenIfTheAppOpensLater() {
        // Review finding 2: shut down overnight, the filter starts 5 s after boot, the app opens 5 min later.
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: true)
        let morning: TimeInterval = 10 * 3600
        let previous = sample(60).asPrevious
        let first = sample(morning + 285, continuous: 285, awake: 285, boot: "boot-2", started: morning + 5, startedAwake: 5, previous: previous)
        ledger.observe(.readable(first), hostClock: clock(morning + 300, continuous: 300, awake: 300, boot: "boot-2"), protecting: true)
        XCTAssertTrue(filterOff(ledger).isEmpty)
    }

    // MARK: Real gaps

    func testAStopOpensAGapThatTheRestartClosesAtItsStart() {
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: true)
        ledger.observe(.readable(sample(60, running: false)), hostClock: clock(60), protecting: true)
        XCTAssertTrue(ledger.hasOpenFilterGap)
        XCTAssertEqual(filterOff(ledger).first?.start, at(60))
        XCTAssertTrue(ledger.events[0].summary(time: time, calendar: utc()).contains("has been off since"))
        // Polling the same stopped sample again changes nothing (finding 4's pattern).
        for t in [90.0, 120, 150] { ledger.observe(.readable(sample(60, running: false)), hostClock: clock(t), protecting: true) }
        XCTAssertEqual(ledger.events.count, 1)
        let restarted = sample(630, started: 600, previous: sample(60, running: false).asPrevious)
        ledger.observe(.readable(restarted), hostClock: clock(630), protecting: true)
        XCTAssertEqual(ledger.events.count, 1)
        XCTAssertEqual(ledger.events[0].end, at(600))
        XCTAssertFalse(ledger.hasOpenFilterGap)
    }

    func testARestartTheAppNeverSawIsFoundFromWhatTheFilterCopied() {
        // The filter was turned off at 100 and on again at 2000, all while the app was closed.
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: true)
        let restarted = sample(2030, started: 2000, previous: sample(100, running: false).asPrevious)
        ledger.observe(.readable(restarted), hostClock: clock(2040), protecting: true)
        XCTAssertEqual(filterOff(ledger).count, 1)
        XCTAssertEqual(filterOff(ledger).first?.start, at(100))
        XCTAssertEqual(filterOff(ledger).first?.end, at(2000))
        // A quick restart (under 2 minutes awake) isn't a gap.
        var quick = DesktopHeartbeatLedger()
        quick.observe(.readable(sample(0)), hostClock: clock(0), protecting: true)
        quick.observe(.readable(sample(190, started: 160, previous: sample(100).asPrevious)), hostClock: clock(190), protecting: true)
        XCTAssertTrue(quick.events.isEmpty)
    }

    func testALateStartAfterARebootCountsFromAboutTheBoot() {
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: true)
        let morning: TimeInterval = 10 * 3600
        let late = sample(morning + 630, continuous: 630, awake: 630, boot: "boot-2", started: morning + 600, startedAwake: 600,
                          previous: sample(60).asPrevious)
        ledger.observe(.readable(late), hostClock: clock(morning + 640, continuous: 640, awake: 640, boot: "boot-2"), protecting: true)
        XCTAssertEqual(filterOff(ledger).count, 1)
        XCTAssertEqual(filterOff(ledger).first?.start, at(morning))
        XCTAssertEqual(filterOff(ledger).first?.end, at(morning + 600))
    }

    func testAStaleHeartbeatOpensOneGapHoweverOftenItIsPolled() {
        // Review finding 3: no close-and-reopen on every poll.
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: true)
        for t in stride(from: 150.0, through: 1500, by: 30) {
            ledger.observe(.readable(sample(0)), hostClock: clock(t), protecting: true)
        }
        XCTAssertEqual(ledger.events.count, 1)
        XCTAssertEqual(ledger.events[0].start, at(0))
        XCTAssertNil(ledger.events[0].end)
        // The same instance writing again (it had hung) closes it.
        ledger.observe(.readable(sample(1530)), hostClock: clock(1530), protecting: true)
        XCTAssertEqual(ledger.events.count, 1)
        XCTAssertEqual(ledger.events[0].end, at(1530))
    }

    func testAHeartbeatLeftFromBeforeARebootStartsItsGapAtTheBoot() {
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: true)
        let morning: TimeInterval = 10 * 3600
        // 60 s after boot: the filter still has time to start.
        ledger.observe(.readable(sample(0)), hostClock: clock(morning + 60, continuous: 60, awake: 60, boot: "boot-2"), protecting: true)
        XCTAssertTrue(ledger.events.isEmpty)
        // 10 min after boot, it still hasn't: a gap from about the boot, not from last night.
        for t in [600.0, 630, 660] {
            ledger.observe(.readable(sample(0)), hostClock: clock(morning + t, continuous: t, awake: t, boot: "boot-2"), protecting: true)
        }
        XCTAssertEqual(ledger.events.count, 1)
        XCTAssertEqual(ledger.events[0].start, at(morning))
    }

    func testAMissingHeartbeatOpensAGapOnlyOnceStale() {
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: true)
        ledger.observe(.missing, hostClock: clock(60), protecting: true)
        XCTAssertTrue(ledger.events.isEmpty)
        ledger.observe(.missing, hostClock: clock(200), protecting: true)
        ledger.observe(.missing, hostClock: clock(230), protecting: true)
        XCTAssertEqual(ledger.events.count, 1)
        XCTAssertEqual(ledger.events[0].start, at(0))
        // Never seen a heartbeat at all: nothing to say.
        var fresh = DesktopHeartbeatLedger()
        fresh.observe(.missing, hostClock: clock(500), protecting: true)
        XCTAssertTrue(fresh.events.isEmpty)
    }

    // MARK: Clock jumps

    func testClockJumpsAreSeenFromTheAppsOwnClockEvenWithTheFilterOff() {
        // Review finding 5: the filter stopped, then the clock was moved.
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.missing, hostClock: clock(0), protecting: true)
        // Wall moved back 2 h while 60 s really passed.
        ledger.observe(.missing, hostClock: clock(60 - 7200, continuous: 1060, awake: 1060), protecting: true)
        XCTAssertEqual(jumps(ledger).count, 1)
        XCTAssertEqual(jumps(ledger).first?.driftSeconds, -7200)
        XCTAssertEqual(jumps(ledger).first?.summary(time: time, calendar: utc()).hasPrefix("Clock moved back by 2 h"), true)
        // Recorded once: the next reading compares with the jumped one.
        ledger.observe(.missing, hostClock: clock(90 - 7200, continuous: 1090, awake: 1090), protecting: true)
        XCTAssertEqual(jumps(ledger).count, 1)
    }

    func testAJumpWhileTheAppWasClosedOrTheMacSleptIsMeasuredExactly() {
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.missing, hostClock: clock(0), protecting: true)
        // 5 h later in continuous time (closed app, some of it asleep), wall says 5 h: fine.
        ledger.observe(.missing, hostClock: clock(18000, continuous: 19000, awake: 2000), protecting: true)
        XCTAssertTrue(jumps(ledger).isEmpty)
        // Next: continuous +60 s, wall +3 h.
        ledger.observe(.missing, hostClock: clock(18060 + 10800, continuous: 19060, awake: 2060), protecting: true)
        XCTAssertEqual(jumps(ledger).first?.driftSeconds, 10800)
    }

    func testAForwardJumpThatEndsATightenIsStillRecorded() {
        // Review finding 5: the jump makes `protecting` false before the app looks.
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: true)
        ledger.observe(.readable(sample(30)), hostClock: clock(30 + 7200, continuous: 1030, awake: 1030), protecting: false)
        XCTAssertEqual(jumps(ledger).count, 1)
        XCTAssertEqual(jumps(ledger).first?.driftSeconds, 7200)
        // With nothing protected before or after, a clock change isn't recorded.
        ledger.observe(.readable(sample(60)), hostClock: clock(60 + 20000, continuous: 1060, awake: 1060), protecting: false)
        XCTAssertEqual(jumps(ledger).count, 1)
    }

    func testAJumpBeforeACleanStopIsRecordedOnce() {
        // Review finding 4.
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: true)
        ledger.observe(.readable(sample(30 + 3600, continuous: 1030, running: false)), hostClock: clock(30 + 3600, continuous: 1030), protecting: true)
        for t in [60.0, 90, 120] {
            ledger.observe(.readable(sample(30 + 3600, continuous: 1030, running: false)), hostClock: clock(t + 3600, continuous: 1000 + t), protecting: true)
        }
        XCTAssertEqual(jumps(ledger).count, 1)
        XCTAssertEqual(filterOff(ledger).count, 1)
    }

    func testABackwardJumpAcrossARebootIsRecordedAndSmallDriftIsNot() {
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.missing, hostClock: clock(0), protecting: true)
        ledger.observe(.missing, hostClock: clock(-86400, continuous: 50, awake: 50, boot: "boot-2"), protecting: true)
        XCTAssertEqual(jumps(ledger).count, 1)
        var drift = DesktopHeartbeatLedger()
        drift.observe(.missing, hostClock: clock(0), protecting: true)
        drift.observe(.missing, hostClock: clock(3630, continuous: 4600, awake: 4600), protecting: true)
        XCTAssertTrue(jumps(drift).isEmpty)
    }

    func testAFarForwardJumpCantWipeTheRecord() {
        // Review finding 5: +40 days must not prune the last 35 days, nor the jump itself.
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: true)
        ledger.observe(.readable(sample(30, running: false)), hostClock: clock(30), protecting: true)
        ledger.observe(.readable(sample(330, started: 300, previous: sample(30, running: false).asPrevious)), hostClock: clock(330), protecting: true)
        XCTAssertEqual(filterOff(ledger).count, 1)
        let forty: TimeInterval = 40 * 86400
        ledger.observe(.readable(sample(360)), hostClock: clock(360 + forty, continuous: 1360, awake: 1360), protecting: true)
        XCTAssertEqual(filterOff(ledger).count, 1)
        XCTAssertEqual(jumps(ledger).count, 1)
        // Later readings at the new time don't age the gap by the skipped days, and the jump shows.
        ledger.observe(.readable(sample(360)), hostClock: clock(390 + forty, continuous: 1390, awake: 1390), protecting: false)
        ledger.observe(.readable(sample(360)), hostClock: clock(86400 + forty, continuous: 87400, awake: 87400), protecting: false)
        XCTAssertEqual(jumps(ledger).count, 1)
        XCTAssertEqual(filterOff(ledger).count, 1)
        // 36 real days later it goes, as any gap does; the jump is kept.
        ledger.prune(now: at(36 * 86400 + forty))
        XCTAssertEqual(filterOff(ledger).count, 0)
        XCTAssertEqual(jumps(ledger).count, 1)
        XCTAssertEqual(ledger.recent(at: at(400 + forty)).first?.kind, .clockJump)
    }

    func testABackwardJumpStillShowsAsRecent() {
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.missing, hostClock: clock(0), protecting: true)
        let back: TimeInterval = -10 * 86400
        ledger.observe(.missing, hostClock: clock(60 + back, continuous: 1060, awake: 1060), protecting: true)
        XCTAssertEqual(ledger.recent(at: at(60 + back)).count, 1)
    }

    // MARK: Not protecting, unreadable files, storage

    func testUnprotectedTimeRecordsNoGapAndClosesAnOpenOne() {
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: false)
        ledger.observe(.readable(sample(60, running: false)), hostClock: clock(60), protecting: false)
        XCTAssertTrue(ledger.events.isEmpty)
        ledger.observe(.readable(sample(60, running: false)), hostClock: clock(90), protecting: true)
        XCTAssertTrue(ledger.hasOpenFilterGap)
        ledger.observe(.readable(sample(60, running: false)), hostClock: clock(400), protecting: false)
        XCTAssertFalse(ledger.hasOpenFilterGap)
        XCTAssertEqual(ledger.events[0].end, at(400))
    }

    func testProtectionEndingAndStartingAgainNeverOverlapsOrCountsTheTimeBetween() {
        // Re-check B1: stopped during a tighten, the tighten ends, strict hours start later.
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: true)
        ledger.observe(.readable(sample(60, running: false)), hostClock: clock(60), protecting: true)
        ledger.observe(.readable(sample(60, running: false)), hostClock: clock(3600), protecting: false)
        ledger.observe(.readable(sample(60, running: false)), hostClock: clock(36000), protecting: true, protectedSince: at(36000))
        let gaps = filterOff(ledger)
        XCTAssertEqual(gaps.count, 2)
        XCTAssertEqual(gaps[0].start, at(60))
        XCTAssertEqual(gaps[0].end, at(3600))
        XCTAssertEqual(gaps[1].start, at(36000))
        XCTAssertNil(gaps[1].end)
        // A restart gap from what the filter copied never reaches back before protection began.
        var later = DesktopHeartbeatLedger()
        later.observe(.readable(sample(0)), hostClock: clock(0), protecting: false)
        later.observe(.readable(sample(0)), hostClock: clock(5000), protecting: true, protectedSince: at(5000))
        later.observe(.readable(sample(6030, started: 6000, previous: sample(100, running: false).asPrevious)), hostClock: clock(6040), protecting: true)
        XCTAssertEqual(filterOff(later).first?.start, at(5000))
        XCTAssertEqual(filterOff(later).first?.end, at(6000))
    }

    func testAGapWhileTheAppWasntLookingStillCountsOnceProtectionHadBegun() {
        // Re-check R1: unprotected at 0, a tighten starts at 60 and the window closes, the filter is
        // off 100 to 7300, the app looks at 8000.
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: false)
        let back = sample(8000, started: 7300, previous: sample(100, running: false).asPrevious)
        ledger.observe(.readable(back), hostClock: clock(8000), protecting: true, protectedSince: at(60))
        XCTAssertEqual(filterOff(ledger).first?.start, at(100))
        XCTAssertEqual(filterOff(ledger).first?.end, at(7300))
        // Without the start from the caller, the previous reading's time stands in.
        var guessed = DesktopHeartbeatLedger()
        guessed.observe(.readable(sample(0)), hostClock: clock(0), protecting: false)
        guessed.observe(.readable(back), hostClock: clock(8000), protecting: true)
        XCTAssertEqual(filterOff(guessed).first?.start, at(100))
    }

    func testProtectionIsInForceDuringATightenOrStrictHoursOnly() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let scope = TightenScope(blockWeb: true)
        // base is 22:00 UTC. A tighten started at 21:30, on until 23:00.
        let tighten = TightenFile(session: TightenSession(scope: scope, startedAt: at(-1800), endsAt: at(3600)))
        XCTAssertTrue(DesktopProtection.inForce(.readable(tighten), now: base, calendar: cal).on)
        XCTAssertEqual(DesktopProtection.inForce(.readable(tighten), now: base, calendar: cal).since, at(-1800))
        XCTAssertFalse(DesktopProtection.inForce(.readable(tighten), now: at(3600), calendar: cal).on)
        // Strict hours 23:00 to 06:00: off at 22:00 though saved, on from 22:45 (early start).
        let strict = TightenFile(strict: StrictHours(startMinute: 23 * 60, endMinute: 6 * 60, scope: scope))
        XCTAssertFalse(DesktopProtection.inForce(.readable(strict), now: base, calendar: cal).on)
        XCTAssertTrue(DesktopProtection.inForce(.readable(strict), now: at(2700), calendar: cal).on)
        XCTAssertEqual(DesktopProtection.inForce(.readable(strict), now: at(3 * 3600), calendar: cal).since, at(2700))
        // Strict hours from 00:05: at 23:55 the early start began at 23:50 today, not yesterday.
        let pastMidnight = TightenFile(strict: StrictHours(startMinute: 5, endMinute: 6 * 60, scope: scope))
        XCTAssertEqual(DesktopProtection.inForce(.readable(pastMidnight), now: at(6900), calendar: cal).since, at(6600))
        XCTAssertEqual(DesktopProtection.inForce(.unreadable, now: base, calendar: cal).on, true)
        XCTAssertEqual(DesktopProtection.inForce(.missing, now: base, calendar: cal).on, false)
    }

    func testAStopWrittenAtShutdownIsNoGapAfterTheReboot() {
        // Re-check B2: the app reads last night's stop before the new filter writes.
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.readable(sample(0)), hostClock: clock(0), protecting: true)
        let stop = sample(60, running: false)
        ledger.observe(.readable(stop), hostClock: clock(60), protecting: true)
        XCTAssertEqual(filterOff(ledger).count, 1)
        // Fresh ledger: the stop is first seen after the reboot.
        var morning = DesktopHeartbeatLedger()
        let m: TimeInterval = 10 * 3600
        morning.observe(.readable(stop), hostClock: clock(m + 20, continuous: 20, awake: 20, boot: "boot-2"), protecting: true)
        XCTAssertTrue(morning.events.isEmpty)
        morning.observe(.readable(sample(m + 35, continuous: 35, awake: 35, boot: "boot-2", started: m + 5, startedAwake: 5, previous: stop.asPrevious)),
                        hostClock: clock(m + 40, continuous: 40, awake: 40, boot: "boot-2"), protecting: true)
        XCTAssertTrue(morning.events.isEmpty)
        // If the filter never comes up, the gap counts from about the boot, not from the shutdown.
        var never = DesktopHeartbeatLedger()
        never.observe(.readable(stop), hostClock: clock(m + 20, continuous: 20, awake: 20, boot: "boot-2"), protecting: true)
        never.observe(.readable(stop), hostClock: clock(m + 300, continuous: 300, awake: 300, boot: "boot-2"), protecting: true)
        XCTAssertEqual(filterOff(never).first?.start, at(m + 20))
    }

    func testTheClockIsWatchedWhileTheFilterIsOnEvenWithNothingTightened() {
        var ledger = DesktopHeartbeatLedger()
        ledger.observe(.missing, hostClock: clock(0), protecting: false, watchingClock: true)
        ledger.observe(.missing, hostClock: clock(60 + 7200, continuous: 1060, awake: 1060), protecting: false, watchingClock: true)
        XCTAssertEqual(jumps(ledger).count, 1)
        XCTAssertTrue(filterOff(ledger).isEmpty)
    }

    func testAnUnreadableHeartbeatIsRecordedAtMostOnceAMinute() {
        var ledger = DesktopHeartbeatLedger()
        for t in [0.0, 30, 59] { ledger.observe(.unreadable, hostClock: clock(t), protecting: true) }
        XCTAssertEqual(ledger.events.count, 1)
        ledger.observe(.unreadable, hostClock: clock(61), protecting: true)
        XCTAssertEqual(ledger.events.count, 2)
        ledger.observe(.unreadable, hostClock: clock(200), protecting: false)
        XCTAssertEqual(ledger.events.count, 2)
    }

    func testFilesOnDiskAndPruning() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("still-hb-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertEqual(DesktopHeartbeatRead.fromDisk(directory: dir), .missing)
        let hbURL = dir.appendingPathComponent(DesktopHeartbeatSample.fileName)
        let s = sample(0, previous: sample(-500, running: false).asPrevious)
        try DesktopHeartbeatSample.encode(s).write(to: hbURL)
        XCTAssertEqual(DesktopHeartbeatRead.fromDisk(directory: dir), .readable(s))
        let realFile = dir.appendingPathComponent("real-hb.json")
        try DesktopHeartbeatSample.encode(s).write(to: realFile)
        try FileManager.default.removeItem(at: hbURL)
        try FileManager.default.createSymbolicLink(at: hbURL, withDestinationURL: realFile)
        XCTAssertEqual(DesktopHeartbeatRead.fromDisk(directory: dir), .unreadable)
        try FileManager.default.removeItem(at: hbURL)
        try Data("not json".utf8).write(to: hbURL)
        XCTAssertEqual(DesktopHeartbeatRead.fromDisk(directory: dir), .unreadable)
        // A sample from the earlier version (no start uptime or previous) still reads.
        try Data(#"{"at":"2026-11-20T22:00:00Z","running":true}"#.utf8).write(to: hbURL)
        XCTAssertEqual(DesktopHeartbeatRead.fromDisk(directory: dir), .readable(DesktopHeartbeatSample(at: base)))

        // Pruning keeps an open gap and any clock jump, drops old closed gaps.
        let old = at(-40 * 86400)
        var ledger = DesktopHeartbeatLedger(events: [
            DesktopTamperEvent(kind: .filterOff, start: old, end: old.addingTimeInterval(300)),
            DesktopTamperEvent(kind: .clockJump, start: old, end: old.addingTimeInterval(60), driftSeconds: 3600),
            DesktopTamperEvent(kind: .filterOff, start: old, end: nil),
        ])
        ledger.prune(now: base)
        XCTAssertEqual(ledger.events.count, 2)

        let ledgerURL = dir.appendingPathComponent(DesktopHeartbeatLedger.fileName)
        XCTAssertEqual(DesktopHeartbeatLedger.fromDisk(directory: dir), .missing)
        try DesktopHeartbeatLedger.encode(ledger).write(to: ledgerURL)
        XCTAssertEqual(DesktopHeartbeatLedger.fromDisk(directory: dir), .readable(ledger))
        // An unreadable record is reported as such, never as missing, and starts again saying so.
        try Data("{".utf8).write(to: ledgerURL)
        XCTAssertEqual(DesktopHeartbeatLedger.fromDisk(directory: dir), .unreadable)
        let restarted = DesktopHeartbeatLedger.restarted(at: base)
        XCTAssertEqual(restarted.events.first?.kind, .ledgerUnreadable)
        XCTAssertTrue(restarted.events[0].summary(time: time, calendar: utc()).contains("started again"))
        // A ledger saved by the earlier version still reads.
        try Data(#"{"events":[]}"#.utf8).write(to: ledgerURL)
        XCTAssertEqual(DesktopHeartbeatLedger.fromDisk(directory: dir), .readable(DesktopHeartbeatLedger()))
    }
}
