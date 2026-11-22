#if os(macOS)
import Foundation
import SwiftUI
import StillCore

// Desktop parity, Mac step 4:
// Host-side monitor for the Mac website filter's heartbeat (`mac-filter-heartbeat.json`) and
// tamper ledger (`mac-filter-ledger.json`), strictly inside the App Group container on
// `STILL_PROTECTION_BUILD`. Records filter-off gaps and clock jumps while protection is active;
// never writes on ephemeral/screenshot launches.

@MainActor final class MacHeartbeatMonitor: ObservableObject {
    @Published private(set) var events: [DesktopTamperEvent] = []
    @Published private(set) var hasOpenGap = false
    private let live: Bool
    private var previewing = false
    private var ledger: DesktopHeartbeatLedger

    /// A saved ledger that couldn't be read: it starts again with an entry saying so, written at the
    /// next refresh, rather than being silently replaced.
    private var restartedUnsaved = false

    init(live: Bool = true) {
        self.live = live
        self.ledger = DesktopHeartbeatLedger()
        guard live, let dir = Self.sharedDirectory else { return }
        switch DesktopHeartbeatLedger.fromDisk(directory: dir) {
        case .readable(let saved): ledger = saved
        case .unreadable: ledger = .restarted(at: Date()); restartedUnsaved = true
        case .missing: break
        }
        events = ledger.recent()
        hasOpenGap = ledger.hasOpenFilterGap
    }

    /// The Mac filter build, where the filter and this record share the App Group folder.
    var available: Bool { previewing || (live && Self.sharedDirectory != nil) }

    /// Whether to watch the clock: a tighten or strict hours, or the filter reported on. Filter gaps
    /// only count during a tighten or strict hours, so turning the filter off with nothing tightened
    /// is the person's own choice and leaves no entry.
    static func watchingClock(tighten: TightenController, native: NativeProtection) -> Bool {
        let tone = NativeProtectionPanel.tone(native.status)
        return tighten.protects || tone == .verified || tone == .running
    }

    /// The last write, so the record isn't rewritten every 30 s when only the clock reading moved.
    private var lastWrite = Date.distantPast

    private static var sharedDirectory: URL? {
        #if STILL_PROTECTION_BUILD
        guard let group = Bundle.main.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        #else
        return nil
        #endif
    }

    /// Observe the current heartbeat file against this Mac's clock and persist what changed.
    func refresh(tighten: TightenController, native: NativeProtection) {
        guard live, !previewing, let dir = Self.sharedDirectory else { return }
        let read = DesktopHeartbeatRead.fromDisk(directory: dir)
        let before = ledger
        let clock = DesktopClock.now()
        // In force now, as the filter enforces it: a running tighten, strict hours (with their early
        // start), or a file that can't be read. Saved strict hours outside their window don't count.
        let tightenRead = TightenController.sharedDirectory.map { DesktopTightenRead.fromDisk(directory: $0) } ?? .missing
        let inForce = DesktopProtection.inForce(tightenRead, now: clock.wall, calendar: .autoupdatingCurrent)
        ledger.observe(read, hostClock: clock, protecting: inForce.on,
                       watchingClock: inForce.on || Self.watchingClock(tighten: tighten, native: native),
                       protectedSince: inForce.since)
        let updated = ledger.recent()
        if events != updated { events = updated }
        if hasOpenGap != ledger.hasOpenFilterGap { hasOpenGap = ledger.hasOpenFilterGap }
        // The clock reading and the last sample change at every refresh; the rest only when
        // something happened. Those are saved at once, the clock reading every 5 minutes.
        let significant = ledger.events != before.events || ledger.wasProtecting != before.wasProtecting
            || ledger.protectedSince != before.protectedSince
            || ledger.lastSeen?.startedAt != before.lastSeen?.startedAt || ledger.lastSeen?.running != before.lastSeen?.running
        let due = significant || restartedUnsaved || abs(Date().timeIntervalSince(lastWrite)) >= 300
        if due, ledger != before || restartedUnsaved, let data = try? DesktopHeartbeatLedger.encode(ledger) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if (try? data.write(to: dir.appendingPathComponent(DesktopHeartbeatLedger.fileName), options: .atomic)) != nil {
                restartedUnsaved = false
                lastWrite = Date()
            }
        }
    }

    /// Populate fixed tamper events for offscreen renders (SnapshotCapture); never writes to disk.
    func preview(_ sampleEvents: [DesktopTamperEvent]) {
        guard !live else { return }
        previewing = true
        events = sampleEvents
        hasOpenGap = sampleEvents.contains { $0.kind == .filterOff && $0.end == nil }
    }
}

/// Mac tamper record section on the Lock-down screen, showing recent filter-off gaps and clock
/// jumps recorded by `DesktopHeartbeatLedger`.
struct MacTamperSection: View {
    @ObservedObject var monitor: MacHeartbeatMonitor
    @ObservedObject var tighten: TightenController
    @ObservedObject var native: NativeProtection

    var body: some View {
        StillSection("When the Mac filter was off") {
            if !monitor.available {
                StillNote("This record needs OpenBrick’s Mac filter build.")
                    .accessibilityIdentifier("mac.tamper.unavailable")
            } else if monitor.events.isEmpty {
                StillNote("Nothing recorded yet. While you have a tighten or strict hours on, OpenBrick logs filter gaps and clock jumps here.")
                    .accessibilityIdentifier("mac.tamper.empty")
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(monitor.events.prefix(8)) { event in
                        StillReadout(label: event.start.formatted(date: .abbreviated, time: .shortened),
                                     text: event.summary(time: { PresenceClock.time($0) },
                                                         day: { $0.formatted(.dateTime.month(.abbreviated).day()) }))
                    }
                }
                .padding(.top, StillDesign.Space.unit * 2)
                .accessibilityIdentifier("mac.tamper.list")
            }
            if monitor.available {
                StillNote("Mac sleep and shutdown don’t count as gaps. This record stays on this Mac.")
            }
        }
        .onAppear { monitor.refresh(tighten: tighten, native: native) }
        // The app's own 30-second loop (StillApp.swift) keeps it current; this only reads on opening.
    }
}
#endif
