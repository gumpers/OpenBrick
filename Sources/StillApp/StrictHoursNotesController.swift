import SwiftUI
#if canImport(UserNotifications)
import UserNotifications
#endif
#if canImport(FamilyControls) && os(iOS)
import FamilyControls
#endif
import StillCore

/// Schedules the optional notes at the start and end of strict hours (docs/LOCK-SCREEN.md, L4).
/// Off by default. The rules are StillCore's `StrictHoursNotes`; this asks for permission only when
/// the person turns them on, and keeps the two repeating local notes in line with strict hours.
/// Passive: no sound, no screen wake. No server, no push. It reads strict hours; it changes nothing.
@MainActor
enum StrictHoursNotesController {
    static let enabledKey = "strictHours.notes.enabled"

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// Bumped on every switch change, so an answer to an older permission prompt (on, then off
    /// before the prompt was answered) can't turn the notes back on.
    private static var generation = 0

    /// Turn the notes on or off. Turning on asks for notification permission; if it's refused, they
    /// stay off and this returns false. Returns whether the notes are now as asked, or nil when the
    /// switch changed again before this finished (the later change decides).
    @discardableResult
    static func setEnabled(_ on: Bool) async -> Bool? {
        generation += 1
        let ticket = generation
        guard on else {
            UserDefaults.standard.set(false, forKey: enabledKey)
            await refresh()
            return true
        }
        #if canImport(UserNotifications) && os(iOS)
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) == true
        // Changed again while the prompt was up: the later change wins.
        guard ticket == generation else { return nil }
        UserDefaults.standard.set(granted, forKey: enabledKey)
        await refresh()
        // And again after the refresh's own wait.
        return ticket == generation ? granted : nil
        #else
        return false
        #endif
    }

    private static var refreshing = false
    private static var refreshAgain = false

    /// Bring the scheduled notes in line with strict hours. Called with the Live Activity refresh
    /// (`LockScreenPresenceSync.changed()`): on launch, after a tighten or strict-hours save, and
    /// after a clock or time-zone change.
    static func refresh() async {
        #if canImport(UserNotifications) && os(iOS)
        // One at a time: a refresh asked for meanwhile runs once more afterwards, with what's true then
        // (a failed strict-hours save writes, then writes back, in the same moment).
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            await apply()
        } while refreshAgain
        #endif
    }

    #if canImport(UserNotifications) && os(iOS)
    private static func apply() async {
        let center = UNUserNotificationCenter.current()
        let ids = [StrictHoursNotes.startIdentifier, StrictHoursNotes.endIdentifier]
        let notes = StrictHoursNotes.notes(enabled: isEnabled, strict: savedStrictHours, screenTimeAllowed: screenTimeAllowed,
                                           time: { hour, minute in wallClockTime(hour, minute) })
        let pending = await center.pendingNotificationRequests().filter { ids.contains($0.identifier) }
        guard !same(pending, notes) else { return }
        center.removePendingNotificationRequests(withIdentifiers: ids)
        // A note already delivered tonight no longer says what's true.
        center.removeDeliveredNotifications(withIdentifiers: ids)
        for note in notes {
            let content = UNMutableNotificationContent()
            content.body = note.body
            content.interruptionLevel = .passive
            if let image = attachment(note) { content.attachments = [image] }
            let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: note.hour, minute: note.minute), repeats: true)
            try? await center.add(UNNotificationRequest(identifier: note.identifier, content: content, trigger: trigger))
        }
    }

    /// Whether what's scheduled already says exactly this, so a refresh on every launch is free.
    private static func same(_ pending: [UNNotificationRequest], _ notes: [StrictHoursNotes.Note]) -> Bool {
        guard pending.count == notes.count else { return false }
        return notes.allSatisfy { note in
            pending.contains { request in
                guard request.identifier == note.identifier, request.content.body == note.body,
                      let trigger = request.trigger as? UNCalendarNotificationTrigger else { return false }
                return trigger.repeats && trigger.dateComponents.hour == note.hour && trigger.dateComponents.minute == note.minute
            }
        }
    }

    /// The wall as the note's picture: night at the start, day at the end. Rendered once per
    /// schedule into a temporary file, which the notification centre takes over.
    private static func attachment(_ note: StrictHoursNotes.Note) -> UNNotificationAttachment? {
        let state: BrickWallState = note.moment == .start ? .night : .day
        let renderer = ImageRenderer(content: BrickWallView(state, style: .scene, label: "", animated: false).frame(width: 350, height: 190))
        renderer.scale = 3
        guard let data = renderer.uiImage?.pngData() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(note.identifier)-\(UUID().uuidString).png")
        guard (try? data.write(to: url)) != nil else { return nil }
        do {
            return try UNNotificationAttachment(identifier: note.identifier, url: url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }
    #endif

    /// Strict hours as saved, read with W2's decoder. Unreadable or missing: none, so no notes.
    private static var savedStrictHours: StrictHours? {
        guard let url = ScreenTimeLockdown.stateDirectory?.appendingPathComponent(TightenFile.fileName),
              let data = try? Data(contentsOf: url) else { return nil }
        return (try? TightenFile.decode(data))?.strict
    }

    /// A wall-clock time in the phone's format, worked out on a fixed day in UTC, so a time that
    /// doesn't exist today (inside a clocks-forward gap) isn't moved.
    private static func wallClockTime(_ hour: Int, _ minute: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0)!
        calendar.timeZone = utc
        let date = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: hour, minute: minute)) ?? Date()
        return PresenceClock.time(date, timeZone: utc)
    }

    /// Not determined counts as not allowed, as in `ScreenTimeLockdown`: withdrawing access in
    /// Settings can leave it not determined, and the shields are down either way.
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

/// The lock screen's two switches, for W5 to place beside strict hours (docs/LOCK-SCREEN.md, L1 and
/// L4): the Live Activity (on unless turned off) and the notes (off unless turned on). Neither
/// changes protection, so neither needs the key.
struct LockScreenSettingsSection: View {
    /// A fixture launch draws the defaults and writes nothing: no stored choice, no permission prompt.
    private static var fixtureLaunch: Bool { CommandLine.arguments.contains("--fixture-ui") }
    static let notesRefusedLine = "notifications are off for openbrick in Settings."
    @State private var liveActivity = fixtureLaunch ? true : PresenceActivityController.isEnabled
    @State private var notes = fixtureLaunch ? false : StrictHoursNotesController.isEnabled
    @State private var notesRefused = false

    var body: some View {
        // House switch rows (StillSwitch) with a hairline between them, inside the host's card.
        VStack(alignment: .leading, spacing: 0) {
            StillSwitch("show strict hours on the lock screen", isOn: Binding(
                get: { liveActivity },
                set: { on in
                    liveActivity = on
                    if !Self.fixtureLaunch { PresenceActivityController.isEnabled = on }
                })) {
                Text("show strict hours on the lock screen").fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, StillDesign.Space.unit * 1.5)
            .padding(.vertical, StillDesign.Space.unit)
            .accessibilityIdentifier("lock-screen.live-activity")
            StillInsetHairline(inset: StillDesign.Space.unit * 1.5)
            // A binding, not onChange: putting the switch back after a refusal mustn't count as the
            // person turning it off.
            StillSwitch("a note when strict hours start and end", isOn: Binding(
                get: { notes },
                set: { on in
                    notes = on
                    notesRefused = false
                    guard !Self.fixtureLaunch else { return }
                    Task {
                        // nil: the switch changed again meanwhile, and that change decides.
                        if on, await StrictHoursNotesController.setEnabled(on) == false {
                            notes = false
                            notesRefused = true
                        } else if !on {
                            await StrictHoursNotesController.setEnabled(false)
                        }
                    }
                })) {
                Text("a note when strict hours start and end").fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, StillDesign.Space.unit * 1.5)
            .padding(.vertical, StillDesign.Space.unit)
            .accessibilityIdentifier("lock-screen.notes")
            if notesRefused {
                Text(Self.notesRefusedLine)
                    .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.attention)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, StillDesign.Space.unit * 1.5)
                    .padding(.bottom, StillDesign.Space.unit * 1.5)
                    .accessibilityIdentifier("lock-screen.notes-refused")
            }
        }
        .font(StillDesign.Typeface.body)
        .foregroundStyle(StillDesign.Colour.ink)
        // The switch flips back by itself when notifications are off, so say why out loud.
        .stillAnnounces(notesRefused ? Self.notesRefusedLine : nil)
    }
}
