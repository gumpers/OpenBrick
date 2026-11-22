import Foundation
import os
import StillCore
#if canImport(SwiftUI)
import SwiftUI
#endif

/// The look-back ledger in the App Group container (F5). On this phone only; nothing is sent.
enum LookBackStore {
    /// What this build records in the ledger. Media re-locks come from the monitor's own file. Shields
    /// read "not counted yet" until F1's counter is merged and seen working on a phone.
    static let counted: Set<LookBackEvent.Kind> = [.keyUse, .gap, .tighten, .strictHours, .screenTimeOff]

    /// Serial: every read waits for the writes queued before it.
    private static let queue = DispatchQueue(label: "openbrick.look-back")

    private static var fileURL: URL? {
        DNSProtectionProbe.stateDirectory?.appendingPathComponent(LookBackLedger.fileName)
    }

    static func load() -> LookBackLedger {
        queue.sync { if case let .ledger(ledger) = read() { return ledger } else { return LookBackLedger() } }
    }

    /// Read, change and write back, off the main thread. Never a gate on anything: a failed write
    /// loses one record. A file that exists but can't be read (for example one written by a newer
    /// version) is left alone rather than replaced with an empty history.
    static func update(_ change: @escaping @Sendable (inout LookBackLedger) -> Void) {
        queue.async {
            guard case let .ledger(existing) = read(), let url = fileURL else { return }
            var ledger = existing
            change(&ledger)
            ledger.prune()
            guard let data = try? ledger.encoded() else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    /// The monitor's re-lock times. Empty when it hasn't re-locked yet; nil if the file can't be read,
    /// which the screen shows as "not counted yet" rather than as 0.
    static func mediaRelocks() -> [Date]? {
        guard let url = DNSProtectionProbe.stateDirectory?.appendingPathComponent(MediaRelockLog.fileName) else { return nil }
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return (try? Data(contentsOf: url)).flatMap { try? MediaRelockLog.decode($0) }
    }

    /// The app also re-locks the media apps (a gate re-check while it's open), and the monitor then
    /// finds them already shielded, so the app records its own re-locks in the same file.
    static func recordMediaRelock() {
        queue.async {
            guard let url = DNSProtectionProbe.stateDirectory?.appendingPathComponent(MediaRelockLog.fileName) else { return }
            guard case let .contents(existing) = AppGroupLog.existing(at: url, empty: [Date](), decode: MediaRelockLog.decode) else {
                Logger(subsystem: "OpenBrick", category: "look-back").error("media re-lock log unreadable; not overwriting it")
                return
            }
            if let data = try? MediaRelockLog.encode(MediaRelockLog.appending(Date(), to: existing)) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private enum ReadResult { case ledger(LookBackLedger), unreadable }

    private static func read() -> ReadResult {
        guard let url = fileURL else { return .unreadable }
        guard FileManager.default.fileExists(atPath: url.path) else { return .ledger(LookBackLedger()) }
        guard let data = try? Data(contentsOf: url), let ledger = try? LookBackLedger.decode(data) else { return .unreadable }
        return .ledger(ledger)
    }
}

#if os(iOS)
/// Plain figures for the last 7 days. No streaks, scores or comparisons. Reached from Settings in
/// the full app (MediaRoute.lookBack); the App Store v1 build has no route to it.
struct LookBackScreen: View {
    @State private var summary: LookBackSummary?

    private var symbols: [String: (String, StillDesign.Tint)] {
        ["shields shown": ("lock", .sky), "key used": ("key.horizontal", .butter), "tightened": ("bolt", .peach),
         "strict hours applied": ("moon", .lilac), "gaps found": ("circle.dashed", .lilac), "media apps locked again": ("eye", .peach),
         "Screen Time off while locked": ("hourglass", .peach)]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
                Text("the last 7 days.").stillDisplay()
                Text("counted on this phone.").font(StillDesign.Typeface.lede).foregroundStyle(StillDesign.Colour.quiet)
                if let summary {
                    // Plain rows at body size: figures, not a scoreboard, and nothing to compare.
                    StillCard {
                        ForEach(Array(summary.rows.enumerated()), id: \.element.label) { index, row in
                            if index > 0 { StillInsetHairline() }
                            StillCardRow(label: row.label, value: row.value, symbol: symbols[row.label]?.0 ?? "circle", tint: symbols[row.label]?.1 ?? .sky)
                        }
                    }
                    .accessibilityIdentifier("lookback.rows")
                }
                Text("gaps are the protection check's open items, timed from the check that found one to the check that found it closed.")
                    .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint).fixedSize(horizontal: false, vertical: true)
                Text("Screen Time off while locked is timed from when openbrick first saw it off to when it saw it back. openbrick's shields need Screen Time access.")
                    .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint).fixedSize(horizontal: false, vertical: true)
                Text("\u{201C}not counted yet\u{201D} means this version doesn't keep that figure.")
                    .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint).fixedSize(horizontal: false, vertical: true)
                Label("stays on this phone", systemImage: "lock")
                    .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint)
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.bottom, StillDesign.Space.section)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .task {
            summary = LookBack.summary(ledger: LookBackStore.load(), counted: LookBackStore.counted,
                                       shieldsPerDay: nil, mediaRelocks: LookBackStore.mediaRelocks())
        }
    }
}
#endif
