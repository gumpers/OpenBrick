import Foundation
import SwiftUI
import StillCore
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Local notices for a recovery wait: when it starts, with a day left, and at the end. Nothing leaves
/// the device. The times are relative, so they follow the wait rather than the calendar clock, and
/// they're rescheduled from KeyRecoveryNotice whenever OpenBrick looks again.
enum KeyRecoveryNotifications {
    private static func identifier(_ kind: KeyRecoveryNotice.Kind) -> String { "openbrick.key-recovery.\(kind.rawValue)" }

    static func content(_ kind: KeyRecoveryNotice.Kind, endsAround: Date?) -> (title: String, body: String) {
        switch kind {
        case .started:
            let end = endsAround.map { " That’s around \($0.formatted(date: .abbreviated, time: .shortened))." } ?? ""
            return ("Key recovery started",
                    "You can pair a new key after \(KeyRecoveryCard.waitText).\(end) Protection stays on. Cancel it in OpenBrick at any time.")
        case .dayLeft:
            return ("1 day left on key recovery",
                    "Then you can pair a new key in OpenBrick. Protection stays on. If you’ve found your key, cancel it in OpenBrick.")
        case .ended:
            return ("You can pair a new key",
                    "The wait is over. Open OpenBrick to pair a new key. Your old keys stop working when you do. Nothing else changes.")
        }
    }

    /// `stillWaiting` is asked again after the authorization prompt, so a wait cancelled meanwhile
    /// doesn't get its notices back.
    @MainActor static func schedule(_ notices: [KeyRecoveryNotice], announceStart: Bool, stillWaiting: @MainActor () -> Bool) async {
        #if canImport(UserNotifications)
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true, stillWaiting() else { return }
        center.removePendingNotificationRequests(withIdentifiers: [identifier(.dayLeft), identifier(.ended)])
        let endsAround = notices.first(where: { $0.kind == .ended })?.fireAt
        var all = notices
        if announceStart { all.insert(KeyRecoveryNotice(kind: .started, fireAt: nil), at: 0) }
        for notice in all {
            let text = content(notice.kind, endsAround: endsAround)
            let body = UNMutableNotificationContent()
            body.title = text.title
            body.body = text.body
            let delay = max(1, notice.fireAt?.timeIntervalSinceNow ?? 1)
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            guard stillWaiting() else { clear(); return }
            try? await center.add(UNNotificationRequest(identifier: identifier(notice.kind), content: body, trigger: trigger))
        }
        // A cancel that landed while the last notice was being added.
        if !stillWaiting() { clear() }
        #endif
    }

    static func clear() {
        #if canImport(UserNotifications)
        let ids = KeyRecoveryNotice.Kind.allCases.map(identifier)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        #endif
    }
}

/// Diagnostics › Your key, continued: the spare key and delayed recovery. The rules are in StillCore
/// (KeyCustody.swift); this view only calls PhysicalUnlockCoordinator.
struct KeyRecoveryCard: View {
    @ObservedObject var key: PhysicalUnlockCoordinator
    @State private var confirmRequest = false
    @State private var confirmRemoval: PhysicalKeySlot?

    /// The wait in words, from the one constant, so the copy stays true if the delay changes.
    static var waitText: String {
        let hours = Int((RecoveryPolicy.delay / 3600).rounded())
        return hours == 1 ? "1 hour" : "\(hours) hours"
    }
    /// "72-hour", for "a 72-hour wait".
    static var waitAdjective: String { "\(Int((RecoveryPolicy.delay / 3600).rounded()))-hour" }
    private static var windowText: String {
        let hours = Int((RecoveryPolicy.readyWindow / 3600).rounded())
        return hours == 1 ? "1 hour" : "\(hours) hours"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            spare
            if PhysicalUnlockCoordinator.recoveryAvailable { recoverySection }
        }
        .task {
            while !Task.isCancelled {
                key.refreshRecovery()
                key.refreshPhotoSpare()
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
        .confirmationDialog("Start the \(Self.waitAdjective) wait?", isPresented: $confirmRequest, titleVisibility: .visible) {
            Button("Start the wait") { Task { await key.requestRecovery() } }
            Button("Keep my keys", role: .cancel) {}
        } message: {
            Text("You can pair a new key after \(Self.waitText). You can cancel at any time, and the wait can’t be shortened. Protection stays on the whole time.")
        }
        .confirmationDialog("Remove this key?", isPresented: Binding(get: { confirmRemoval != nil }, set: { if !$0 { confirmRemoval = nil } }),
                            titleVisibility: .visible, presenting: confirmRemoval) { slot in
            Button(slot == .spare ? "Remove the spare key" : "Remove the main key", role: .destructive) { Task { await key.removeKey(slot) } }
            Button("Keep both keys", role: .cancel) {}
        } message: { slot in
            Text(slot == .spare ? "The spare stops working. Your main key still works. This needs your key." : "The main key stops working. Your spare becomes your only key. This needs your key.")
        }
    }

    @ViewBuilder private var spare: some View {
        StillSection("Spare key") {
            StillState(tone: key.hasSpare ? StillDesign.Colour.ink : StillDesign.Colour.quiet,
                       headline: key.hasSpare ? "2 keys are paired. Either one works." : "No spare key.",
                       detail: "Keep a spare somewhere else, like a drawer or a friend’s place. Adding or removing a key needs a key you already have.",
                       identifier: "key-spare-status")
            if key.hasSpare {
                StillActionRow(title: "Remove the spare key", needsKey: true) { confirmRemoval = .spare }
                    .disabled(key.isAwaitingKey || key.pairingPending)
                if !key.spareIsPhotoKey {
                    StillActionRow(title: "Remove the main key and keep the spare", needsKey: true) { confirmRemoval = .primary }
                        .disabled(key.isAwaitingKey || key.pairingPending)
                }
            } else {
                StillActionRow(title: "Add a spare key", needsKey: true) { Task { await key.beginSparePairing() } }
                    .disabled(!key.configured || key.isAwaitingKey || key.pairingPending)
            }
        }
    }

    @ViewBuilder private var recoverySection: some View {
        StillSection("If you lose your key") {
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                recoveryState(key.recovery.phase(at: RecoveryClock.now()))
            }
            StillToggleRow(label: "Allow a new key after a \(Self.waitAdjective) wait",
                           isOn: Binding(get: { key.recovery.enabled }, set: { key.setRecoveryEnabled($0) }))
            StillNote("Off unless you turn it on. Turning it on or off doesn’t need your key. Asking for a new key starts a \(Self.waitAdjective) wait. You can cancel it at any time, and it can’t be shortened. Protection stays fully on during the wait and after it. When it’s over you have \(Self.windowText) to pair a new key, and your old keys stop working. Nothing is turned off.")
            StillNote("If the phone restarts during the wait, the time since you last opened OpenBrick may not count, so the wait can run longer. A restart after the wait is over closes it.")
            history
        }
    }

    @ViewBuilder private func recoveryState(_ phase: KeyRecoveryState.Phase) -> some View {
        switch phase {
        case .off:
            StillState(tone: StillDesign.Colour.quiet, headline: "Recovery without a key is off.",
                       detail: "Turn it on now if you’d want a way back after losing every key.", identifier: "key-recovery-status")
        case .idle:
            StillState(tone: StillDesign.Colour.ink, headline: "Recovery without a key is on. Nothing is waiting.",
                       identifier: "key-recovery-status")
            StillActionRow(title: "Ask for a new key") { confirmRequest = true }
                .disabled(key.pairingPending)
        case let .counting(remaining, endsAround):
            StillState(tone: StillDesign.Colour.attention, headline: "A new key can be paired in about \(Self.hours(remaining)).",
                       detail: "Around \(endsAround.formatted(date: .abbreviated, time: .shortened)). Protection stays on. If the clock is set back, the wait starts again.",
                       identifier: "key-recovery-status")
            StillActionRow(title: "Cancel the wait") { key.cancelRecovery() }
        case let .ready(closesAround):
            StillState(tone: StillDesign.Colour.attention, headline: "The wait is over. You can pair a new key.",
                       detail: "It replaces every old key and turns nothing off. This stays open until around \(closesAround.formatted(date: .abbreviated, time: .shortened)), or until the phone restarts. After that, ask again.",
                       identifier: "key-recovery-status")
            StillActionRow(title: "Make the new key") { key.beginRecoveryPairing() }
                .disabled(key.pairingPending || key.isAwaitingKey)
            StillActionRow(title: "Cancel and keep my keys") { key.cancelRecovery() }
        }
    }

    /// Count-only, from the on-device event list.
    @ViewBuilder private var history: some View {
        let recovery = key.recovery
        if !recovery.events.isEmpty {
            StillRow(label: "Asked for a new key", value: "\(recovery.count(of: .requested))")
            StillRow(label: "Cancelled", value: "\(recovery.count(of: .cancelled))")
            StillRow(label: "New key paired after the wait", value: "\(recovery.count(of: .completed))")
            if let last = recovery.events.last {
                StillNote("Last change \(last.at.formatted(date: .abbreviated, time: .shortened)). This history stays on this device.")
            }
        }
    }

    private static func hours(_ interval: TimeInterval) -> String {
        if interval < 3600 {
            let minutes = max(1, Int((interval / 60).rounded(.up)))
            return minutes == 1 ? "1 minute" : "\(minutes) minutes"
        }
        let hours = Int((interval / 3600).rounded(.up))
        return hours == 1 ? "1 hour" : "\(hours) hours"
    }
}
