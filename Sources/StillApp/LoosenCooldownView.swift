import Foundation
import StillCore
#if canImport(SwiftUI)
import SwiftUI
#endif

/// Build 6: the wait between the key and loosening (StillCore `LoosenCooldown`), in the App Group.
/// Read and written by the app only. Missing or unreadable means no wait is running, so the key is
/// asked for again: that only ever adds friction.
enum LoosenCooldownStore {
    private static var url: URL? {
        DNSProtectionProbe.stateDirectory?.appendingPathComponent(LoosenCooldowns.fileName)
    }

    static func load() -> LoosenCooldowns {
        guard let url, let data = try? Data(contentsOf: url), let saved = try? LoosenCooldowns.decode(data) else { return LoosenCooldowns() }
        return saved
    }

    static func entry(_ action: LoosenCooldown.Action) -> LoosenCooldown? { load().entry(for: action) }

    /// Start the wait. False when it couldn't be saved: then nothing loosens later either.
    @discardableResult
    static func start(_ entry: LoosenCooldown) -> Bool {
        var all = load()
        all.start(entry)
        return save(all)
    }

    static func remove(_ action: LoosenCooldown.Action) {
        var all = load()
        guard all.entry(for: action) != nil else { return }
        all.remove(action)
        _ = save(all)
    }

    private static func save(_ all: LoosenCooldowns) -> Bool {
        guard let url, let data = try? all.encoded() else { return false }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    /// What a loosening button should do now.
    enum Step: Equatable {
        /// Ask for the key, then start the wait.
        case needsKey
        /// The key was given; finishing is possible from then.
        case waiting(until: Date)
        /// Finish now, no key, until then.
        case finish(until: Date)
    }

    /// `sessionStart`: for an early end, the tighten it's for. A wait for another one doesn't count.
    /// Read-only: a lapsed wait reads as needing the key, and starting a new one replaces it.
    static func step(_ action: LoosenCooldown.Action, sessionStart: Date? = nil, now: Date = Date()) -> Step {
        guard let entry = entry(action), entry.isFor(sessionStart: sessionStart) else { return .needsKey }
        switch entry.phase(at: now) {
        case .waiting(let until): return .waiting(until: until)
        case .ready(let until): return .finish(until: until)
        case .expired: return .needsKey
        }
    }

    /// Whether finishing needs no key now (the wait is over), for the confirm dialogs' words.
    static func isReady(_ action: LoosenCooldown.Action, sessionStart: Date? = nil, now: Date = Date()) -> Bool {
        if case .finish = step(action, sessionStart: sessionStart, now: now) { return true }
        return false
    }

    /// The confirm dialog's line: the key and the wait, or, once the wait is over, neither.
    static func dialogLine(_ action: LoosenCooldown.Action, sessionStart: Date? = nil) -> String {
        if isReady(action, sessionStart: sessionStart) { return "your wait is over. no key needed now." }
        return action == .releaseLockdown ? "you'll need your key, then a 10-minute wait before it turns off."
                                          : "you'll need your key, then a 10-minute wait before it ends."
    }

    /// A clock time the way the rest of the app writes it.
    static func waitWords(_ until: Date) -> String { HomeCopy.time(until) }
}

#if canImport(SwiftUI)
/// One line under the controls that loosen, while a wait runs: when it can finish, and a free
/// cancel. Shows nothing otherwise. Placed with a single line in settings and the tighten sheet.
struct LoosenCooldownNote: View {
    let action: LoosenCooldown.Action
    var sessionStart: Date? = nil
    @State private var revision = 0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let _ = revision
            switch LoosenCooldownStore.step(action, sessionStart: sessionStart, now: context.date) {
            case .needsKey:
                EmptyView()
            case .waiting(let until):
                line("\(what) from \(LoosenCooldownStore.waitWords(until)). no key then.")
            case .finish(let until):
                line("\(what) now, no key, until \(LoosenCooldownStore.waitWords(until)).")
            }
        }
    }

    private var what: String {
        switch action {
        case .releaseLockdown: return "you can finish turning protection off"
        case .endTightenEarly: return "you can finish ending it early"
        }
    }

    private func line(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: StillDesign.Space.unit) {
            Text(text)
                .font(StillDesign.Typeface.note)
                .foregroundStyle(StillDesign.Colour.quiet)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("cancel") {
                LoosenCooldownStore.remove(action)
                revision += 1
            }
            .buttonStyle(StillLinkButtonStyle())
            .accessibilityHint(action == .releaseLockdown ? "keeps protection on. turning it off later needs your key again."
                                                          : "keeps it on. ending it early later needs your key again.")
        }
        .accessibilityIdentifier("cooldown.\(action.rawValue)")
    }
}
#endif
