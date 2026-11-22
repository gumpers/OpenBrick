import Foundation
import SwiftUI
import StillCore
#if os(iOS) && STILL_PROTECTION_BUILD && !STILL_APP_STORE_V1
import NetworkExtension
#endif
#if canImport(FamilyControls) && os(iOS)
import FamilyControls
#endif
#if canImport(ManagedSettings) && os(iOS)
import ManagedSettings
#endif

// The protection check (docs/PRODUCT-ROADMAP.md, F3). StillCore's ProtectionCheck decides every
// state and sentence; this file reads what's already there and lays it out. It asks for no
// permission and changes nothing: each fix only opens an existing screen.

/// Reads the existing state into a `ProtectionCheckInput`. Read-only: no prompts, no writes.
@MainActor enum ProtectionCheckSnapshot {
    static func gather(_ model: AppModel, now: Date = Date()) async -> ProtectionCheckInput {
        var input = ProtectionCheckInput(key: key(), spareKey: spareKey(), mediaFilter: model.mediaFilter,
                                         checkpointProbe: CheckpointProbeStore.load(), now: now)
        #if canImport(FamilyControls) && os(iOS)
        input.screenTime = screenTime()
        input.passcode = passcode(model.passcodeVault.phase)
        #endif
        #if os(iOS) && STILL_PROTECTION_BUILD && !STILL_APP_STORE_V1 && STILL_DEVELOPER_TOOLS
        // The URL filter and its list ship only in the protection build, never in App Store v1, and
        // its set-up (a service URL and token) is a developer screen, so a normal build doesn't
        // report a gap it couldn't close.
        input.websiteList = URLDatasetFreshness.state(expiresAt: PackagedURLDataset.current?.expiresAt, now: now)
        input.urlFilter = await urlFilter()
        #endif
        return input
    }

    private static func key() -> ProtectionCheckInput.Key {
        switch PhysicalKeyStore().readKeys() {
        case let .value(keys): return keys.isPaired ? .paired : .notPaired
        case .unavailable: return .unreadable
        }
    }

    /// The spare key (PhysicalKeySet). nil while no key is paired at all, so the item only shows
    /// once there's a main key to back up.
    private static func spareKey() -> ProtectionCheckInput.Key? {
        switch PhysicalKeyStore().readKeys() {
        case let .value(keys): return keys.isPaired ? (keys.hasSpare ? .paired : .notPaired) : nil
        case .unavailable: return .unreadable
        }
    }

    static func passcode(_ phase: ScreenTimePasscodeVault.Phase) -> ProtectionCheckInput.Passcode {
        switch phase {
        case .unavailable: return .unreadable
        case .empty: return .empty
        case .new: return .shownNotConfirmed
        case .hidden, .revealed: return .kept
        }
    }

    #if canImport(FamilyControls) && os(iOS)
    private static func screenTime() -> ProtectionCheckInput.ScreenTime {
        // Any status besides these three (newer SDKs add some) is "can't tell", which fails closed.
        let status = AuthorizationCenter.shared.authorizationStatus
        let approved: Bool? = status == .approved ? true : (status == .denied || status == .notDetermined) ? false : nil
        // A missing file is a lock-down never set up; a file that won't decode can't be checked.
        let file = ScreenTimeLockdown.stateDirectory?.appendingPathComponent(LockdownState.fileName)
        let exists = file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let lockdown = exists ? ScreenTimeLockdown.loadStateFromDisk() : LockdownState()
        // The same named store ScreenTimeLockdown writes. Only read here.
        let store = ManagedSettingsStore(named: ManagedSettingsStore.Name("still.lockdown"))
        var adultFilter = false
        if case .auto? = store.webContent.blockedByFilter { adultFilter = true }
        // Every media app chosen for the gate must be in the shield the store holds now.
        var mediaShielded: Bool?
        if let data = lockdown?.mediaAppsSelectionData,
           let selection = try? JSONDecoder().decode(FamilyActivitySelection.self, from: data) {
            mediaShielded = selection.applicationTokens.isSubset(of: store.shield.applications ?? [])
        }
        let applied = ProtectionCheckInput.Applied(adultWebFilter: adultFilter,
                                                   denyAppRemoval: store.application.denyAppRemoval == true,
                                                   automaticDateAndTime: store.dateAndTime.requireAutomaticDateAndTime == true,
                                                   mediaAppsShielded: mediaShielded,
                                                   appDeletionWindowOpen: AppDeletionShield.denyRemoval(directory: ScreenTimeLockdown.stateDirectory) == nil)
        return .init(approved: approved, lockdown: lockdown, applied: applied)
    }
    #endif

    #if os(iOS) && STILL_PROTECTION_BUILD && !STILL_APP_STORE_V1
    private static func urlFilter() async -> ProtectionCheckInput.URLFilter {
        guard #available(iOS 26, *) else { return .unreadable }
        let manager = NEURLFilterManager.shared
        do { try await manager.loadFromPreferences() } catch { return .unreadable }
        let ours = manager.controlProviderBundleIdentifier == NativeProtection.urlIdentifier
        return ours && manager.isEnabled ? .turnedOn : .off
    }
    #endif
}

/// A sample result for simulator screenshots (`--fixture-ui --screen "Check"`): two gaps open, the
/// rest closed. Built from StillCore's own rules; it reads and changes nothing on the device.
enum ProtectionCheckFixture {
    static let sample: ProtectionCheck.Result? = {
        let arguments = CommandLine.arguments
        guard arguments.contains("--fixture-ui"), let index = arguments.firstIndex(of: "--screen"), arguments.count > index + 1,
              arguments[index + 1] == "Check" else { return nil }
        var lockdown = LockdownState()
        lockdown.locked = true
        // `--fixture-state check-reapply`: the store has lost a setting the lock-down asks for (#136).
        let reapply = arguments.firstIndex(of: "--fixture-state").map { arguments.count > $0 + 1 && arguments[$0 + 1] == "check-reapply" } ?? false
        let applied = ProtectionCheckInput.Applied(adultWebFilter: true, denyAppRemoval: true, automaticDateAndTime: !reapply, mediaAppsShielded: true, appDeletionWindowOpen: false)
        let input = ProtectionCheckInput(screenTime: .init(approved: true, lockdown: lockdown, applied: applied), passcode: .empty,
                                         key: .paired, spareKey: .notPaired, mediaFilter: MediaFilterSettings(), checkpointProbe: .none, now: Date())
        return ProtectionCheck.evaluate(input)
    }()

    /// Shield events for the same fixture: the shield put back, and protection turned on before it.
    /// A Debug build also shows a DNS line, as the old page did.
    static let recently: [ProtectionDropEvent]? = {
        guard sample != nil else { return nil }
        let now = Date()
        // "Today" even just after midnight, so the frame always shows a time alone.
        let putBack = max(Calendar.current.startOfDay(for: now).addingTimeInterval(60), now.addingTimeInterval(-40 * 60))
        return [
            ProtectionDropEvent(kind: .monitorStarted, at: now.addingTimeInterval(-26 * 3600), detail: "Lock-down applied and monitoring started."),
            ProtectionDropEvent(kind: .dnsProtectionDropped, at: now.addingTimeInterval(-5 * 3600),
                                detail: "DNS probe: first system resolver 192.0.2.1 is not the filter; Tailscale DNS may be off."),
            ProtectionDropEvent(kind: .intervalStart, at: putBack, detail: "Monitoring interval started; shield re-asserted."),
        ]
    }()
}

/// Protection check › recently: the last few shield events, from the log the monitor and the app
/// keep (`ProtectionDropLog`), in plain words. It took over from the old lock-down page's "when the
/// shield dropped" (IA-2 step 2b). The DNS probe lines are Debug only. Hidden while there are none.
struct ShieldEventsRecentlyGroup: View {
    @ObservedObject var lockdown: ScreenTimeLockdown
    /// A screenshot fixture's events, shown instead of this phone's log. A preview with no
    /// fixture passes [], so it never shows the phone's own log.
    var fixtureEvents: [ProtectionDropEvent]? = nil
    /// Bumped by the host when "check again" runs, to read the log again too.
    var refreshTrigger = 0
    @Environment(\.scenePhase) private var scenePhase

    static var includesDNS: Bool {
        #if STILL_DEVELOPER_TOOLS
        return true
        #else
        return false
        #endif
    }

    var body: some View {
        let lines = ShieldEventsRecently.lines(fixtureEvents ?? lockdown.drops, includeDNS: Self.includesDNS)
        VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
            if !lines.isEmpty {
                StillSectionLabel("recently").padding(.top, StillDesign.Space.unit)
                StillCard {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        // No badge on these rows, so the line starts where their text does.
                        if index > 0 { StillInsetHairline(inset: StillDesign.Space.unit * 1.5) }
                        StillCardRow(label: line.words, value: Self.when(line.at))
                    }
                }
                .accessibilityIdentifier("protection-check-recently")
            }
        }
        .onAppear { if fixtureEvents == nil { lockdown.reloadDrops() } }
        .onChange(of: scenePhase) { _, phase in if phase == .active && fixtureEvents == nil { lockdown.reloadDrops() } }
        .onChange(of: refreshTrigger) { _, _ in if fixtureEvents == nil { lockdown.reloadDrops() } }
    }

    /// The time alone today, with the day and month before that (the log keeps 50 events, so no year).
    static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        calendar.isDate(date, inSameDayAs: now) ? date.formatted(date: .omitted, time: .shortened)
                                                : date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}

/// The last Desktop PC probe, as a file in the App Group container (`CheckpointProbeRecord.fileName`).
/// Written by Settings' desktop check; read only by the protection check. It never opens the media
/// app lock: that still reads `LockdownState.mediaReadiness`.
enum CheckpointProbeStore {
    private static var url: URL? {
        DNSProtectionProbe.stateDirectory?.appendingPathComponent(CheckpointProbeRecord.fileName)
    }

    static func save(_ readiness: CheckpointReadiness, at now: Date = Date()) {
        guard let url else { return }
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        let version = short.map { short in build.map { "\(short)+\($0)" } ?? short }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try CheckpointProbeRecord(readiness, at: now, appVersion: version).encoded().write(to: url, options: .atomic)
        } catch {
            // An older passing result must not stand in for this one, so drop it: the protection
            // check then says the checkpoint hasn't been checked.
            clear()
        }
    }

    static func clear() {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func load() -> StoredCheckpointProbe {
        guard let url else { return .unreadable }
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        let data = try? Data(contentsOf: url)
        return StoredCheckpointProbe.read(data, readable: data != nil)
    }
}

/// The count, then the open gaps first, each with its one fix, then the closed ones, folded away.
/// `opens` is the fixes this host can take someone to; the rest show their steps only.
struct ProtectionCheckSection: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    let opens: Set<ProtectionCheck.Fix>
    /// Only the Protection check screen records gaps for the look-back. The set-up steps reuse this
    /// section, and items not set up yet aren't gaps.
    var recordsLookBack = false
    /// Bumped by the host screen after an in-place fix (such as Screen Time access) to re-run the check.
    var refreshTrigger = 0
    /// The result of the last in-place fix, shown under the count so it's in view of the fixes.
    var note: String? = nil
    /// Told when someone taps "check again", so the host can refresh what it shows beside the check.
    var onCheckAgain: (() -> Void)? = nil
    let open: (ProtectionCheck.Item, ProtectionCheck.Fix) -> Void
    @State private var result: ProtectionCheck.Result?
    /// Only the newest read is shown, however the reads finish.
    @State private var generation = 0
    @State private var showingClosed = false
    @Environment(\.dynamicTypeSize) private var typeSize

    init(opens: Set<ProtectionCheck.Fix>, recordsLookBack: Bool = false, refreshTrigger: Int = 0, note: String? = nil,
         onCheckAgain: (() -> Void)? = nil, open: @escaping (ProtectionCheck.Item, ProtectionCheck.Fix) -> Void) {
        self.opens = opens
        self.recordsLookBack = recordsLookBack
        self.refreshTrigger = refreshTrigger
        self.note = note
        self.onCheckAgain = onCheckAgain
        self.open = open
    }

    init(opens: Set<ProtectionCheck.Fix>, recordsLookBack: Bool = false,
         open: @escaping (ProtectionCheck.Fix) -> Void) {
        self.init(opens: opens, recordsLookBack: recordsLookBack) { _, fix in open(fix) }
    }

    var body: some View {
        let shown = result ?? ProtectionCheckFixture.sample
        VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
            if let shown {
                Text("\(shown.closedCount) of \(shown.items.count)")
                    .font(StillDesign.Typeface.figure).foregroundStyle(StillDesign.Colour.ink)
                    .accessibilityLabel(shown.summary)
                    .accessibilityIdentifier("protection-check-count")
                Text(shown.items.count == 1 ? "gap closed." : "gaps closed.").stillDisplay().accessibilityHidden(true)
                if let note {
                    Text(note)
                        .font(StillDesign.Typeface.note)
                        .foregroundStyle(StillDesign.Colour.attention)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("protection-check-note")
                }
                // "closed for now" carries a warning (an ageing website list), so it stays in view with the gaps.
                let gaps = shown.items.filter { $0.state != .closed }
                let closed = shown.items.filter { $0.state == .closed }
                if !gaps.isEmpty {
                    StillSectionLabel(gaps.allSatisfy { $0.state == .closedForNow } ? "to look at" : "open").padding(.top, StillDesign.Space.unit)
                    StillCard {
                        ForEach(Array(gaps.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { StillInsetHairline(inset: StillDesign.Space.unit * 5) }
                            gapRow(item)
                        }
                    }
                }
                if !closed.isEmpty {
                    StillSectionLabel("closed").padding(.top, StillDesign.Space.unit)
                    StillCard {
                        ForEach(Array((showingClosed ? closed : Array(closed.prefix(2))).enumerated()), id: \.element.id) { index, item in
                            if index > 0 { StillInsetHairline(inset: StillDesign.Space.unit * 5) }
                            closedRow(item)
                        }
                        if closed.count > 2 {
                            StillInsetHairline(inset: StillDesign.Space.unit * 5)
                            Button { showingClosed.toggle() } label: {
                                StillCardRow(label: showingClosed ? "show less" : "\(closed.count - 2) more closed", opens: !showingClosed)
                            }
                            .buttonStyle(StillRowButtonStyle())
                            .accessibilityIdentifier("protection-check-more")
                        }
                    }
                }
            } else {
                Text(model.ephemeralForMediaChecks ? "a preview doesn't read this phone's settings." : "checking…")
                    .font(StillDesign.Typeface.lede).foregroundStyle(StillDesign.Colour.quiet)
                    .accessibilityIdentifier("protection-check-count")
            }
            Button("check again") { onCheckAgain?(); Task { await refresh() } }
                .buttonStyle(StillLinkButtonStyle())
                .accessibilityIdentifier("protection-check-again")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { Task { await refresh() } }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await refresh() } } }
        .onChange(of: refreshTrigger) { _, _ in Task { await refresh() } }
    }

    /// A gap, or something closed only for now: the glyph, the name, why, and its fix.
    private func gapRow(_ item: ProtectionCheck.Item) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: StillDesign.Space.unit))
                                                  : AnyLayout(HStackLayout(alignment: .center, spacing: StillDesign.Space.unit * 1.5))
        return layout {
            StillStatusChip.Glyph(kind: Self.glyph(item.state)).frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: StillDesign.Space.unit / 2) {
                Text(item.title).font(StillDesign.Typeface.body.weight(.medium)).foregroundStyle(StillDesign.Colour.ink)
                    .fixedSize(horizontal: false, vertical: true)
                // "closed for now" counts as closed but needs a look soon; it says so in words.
                if item.state == .closedForNow {
                    Text(item.state.label).font(StillDesign.Typeface.label).foregroundStyle(StillDesign.Colour.attention)
                }
                Text(item.detail).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(item.title), \(item.state.label). \(item.detail)")
            .accessibilityIdentifier("protection-check-\(item.id.rawValue)")
            if let fix = item.fix, let title = fix.title, opens.contains(fix) {
                Button(title) { open(item, fix) }
                    .buttonStyle(StillMiniButtonStyle())
                    .accessibilityLabel("\(title): \(item.title)")
                    .accessibilityIdentifier("protection-check-fix-\(item.id.rawValue)")
            }
        }
        .padding(.horizontal, StillDesign.Space.unit * 2)
        .padding(.vertical, StillDesign.Space.unit * 1.5)
        .frame(minHeight: StillDesign.Space.cardRow)
    }

    private func closedRow(_ item: ProtectionCheck.Item) -> some View {
        HStack(spacing: StillDesign.Space.unit * 1.5) {
            StillStatusChip.Glyph(kind: .on).frame(width: 12, height: 12)
            Text(item.title).font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(item.state.label).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.on)
        }
        .padding(.horizontal, StillDesign.Space.unit * 2)
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
        .accessibilityHint(item.detail)
        .accessibilityIdentifier("protection-check-\(item.id.rawValue)")
    }

    private func refresh() async {
        // Screenshot and fixture sessions show no device state as if it were real.
        guard !model.ephemeralForMediaChecks else { return }
        generation += 1
        let mine = generation
        let next = ProtectionCheck.evaluate(await ProtectionCheckSnapshot.gather(model))
        guard mine == generation else { return }
        result = next
        if recordsLookBack {
            let open = Set(next.items.filter { $0.state == .open }.map(\.id.rawValue))
            let unknown = Set(next.items.filter { $0.state == .cantCheck }.map(\.id.rawValue))
            LookBackStore.update { $0.observeGaps(open: open, unreadable: unknown) }
        }
    }

    /// Ring for open, half dot for can't check or closed for now, filled dot for closed.
    static func glyph(_ state: ProtectionCheck.State) -> StillStatusChip.Kind {
        switch state {
        case .open: return .off
        case .cantCheck: return .attention
        case .closedForNow: return .attention
        case .closed: return .on
        }
    }

    static func colour(_ tone: MediaProtectionTone) -> Color {
        switch tone {
        case .on: return StillDesign.Colour.on
        case .attention, .paused: return StillDesign.Colour.attention
        case .off: return StillDesign.Colour.off
        }
    }
}

#if os(iOS)
/// The screen reached from the home or settings. Every fix either acts in place or resets the
/// navigation stack to a level-1 or level-2 destination, never pushing a third level (IA-2.md).
struct ProtectionCheckScreen: View {
    @EnvironmentObject private var model: AppModel
    @Binding var path: [MediaRoute]
    @State private var refreshTrigger = 0
    @State private var checkedAgain = 0
    @State private var message: String?

    enum FixAction: Equatable {
        case requestScreenTime
        case reset([MediaRoute])
        /// Put the saved lock-down back in place: tightening, so no key and no settings (#136).
        case reapply
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
                ProtectionCheckSection(opens: Self.opens, recordsLookBack: true, refreshTrigger: refreshTrigger, note: message,
                                       onCheckAgain: { checkedAgain += 1 }) { item, fix in
                    handleFix(item: item, fix: fix)
                }
                ShieldEventsRecentlyGroup(lockdown: model.lockdown,
                                          fixtureEvents: ProtectionCheckFixture.recently ?? (model.ephemeralForMediaChecks ? [] : nil),
                                          refreshTrigger: refreshTrigger + checkedAgain)
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.bottom, StillDesign.Space.section)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .navigationTitle("protection check")
        .navigationBarTitleDisplayMode(.inline)
        .stillAnnounces(message)
    }

    private func handleFix(item: ProtectionCheck.Item, fix: ProtectionCheck.Fix) {
        guard !model.ephemeralForMediaChecks else { return }
        message = nil
        guard let next = Self.action(for: item, fix: fix,
                                     screenTimeAllowed: model.lockdown.isApproved,
                                     locked: model.lockdown.locked) else { return }
        switch next {
        case .requestScreenTime:
            Task {
                await model.lockdown.requestAuthorization()
                if !model.lockdown.isApproved {
                    message = "Screen Time wasn't allowed. nothing changed."
                } else if model.lockdown.locked {
                    model.lockdown.applyLockdown(using: model.physicalUnlock)
                }
                refreshTrigger += 1
            }
        case .reset(let routes):
            path = routes
        case .reapply:
            message = model.lockdown.reapplyLockdown() ? "protection is re-applied." : model.lockdown.statusDetail
            refreshTrigger += 1
        }
    }

    /// The fixes this screen can open. The desktop checkpoint and website filter are developer screens.
    /// The old media settings page, where the checkpoint is set, is Debug only (IA-2 step 2a), so
    /// Release leaves checkpoint gaps without a fix button: only phones that once ran a Debug build
    /// have a checkpoint set. W2 decides whether Release should hide that gap (docs/design/IA-2.md).
    static var opens: Set<ProtectionCheck.Fix> {
        #if STILL_DEVELOPER_TOOLS
        return [.lockdown, .passcode, .key, .spareKey, .mediaSettings, .urlFilter, .reapply]
        #else
        return [.lockdown, .passcode, .key, .spareKey, .reapply]
        #endif
    }

    static func action(for item: ProtectionCheck.Item, fix: ProtectionCheck.Fix,
                       screenTimeAllowed: Bool, locked: Bool) -> FixAction? {
        switch fix {
        case .lockdown:
            if !screenTimeAllowed { return .requestScreenTime }
            if !locked { return .reset([]) }
            // Locked: adding media apps and switching their lock on are free (#136), on their own page.
            if item.id == .mediaApps { return .reset([.settings, .mediaApps]) }
            // Every other lock-down gap goes to settings, where what's locked and "turn off protection" are.
            return .reset([.settings])
        case .passcode:
            return .reset([.settings, .screenTimePasscode])
        case .key, .spareKey:
            return .reset([.key])
        case .mediaSettings:
            #if STILL_DEVELOPER_TOOLS
            return .reset([.settings, .mediaSettings])
            #else
            return nil
            #endif
        case .urlFilter:
            #if STILL_DEVELOPER_TOOLS
            return .reset([.settings, .urlFilter])
            #else
            return nil
            #endif
        case .updateApp:
            return nil
        case .reapply:
            if !screenTimeAllowed { return .requestScreenTime }
            // Protection went off since the check ran: settings, where it can be turned on.
            return locked ? .reapply : .reset([.settings])
        }
    }
}
#endif
