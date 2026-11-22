#if os(iOS)
import SwiftUI
import StillCore
#if canImport(FamilyControls)
import FamilyControls
#endif
#if canImport(Network) && !STILL_APP_STORE_V1
import Network
#endif

// The home, open sky (docs/design/DIRECTION.md, mockup A2). It answers "am I protected right now?"
// in one headline, offers the one next step if there is one, and keeps tightening (always free)
// in reach. The sky over the wall shows the state. The lock's words and setup order are LockStatus
// in StillCore; tightening and strict hours are TightenController; nothing here decides a rule.
// The full app and Crossed share it; Crossed (App Store v1, lock-only) leaves out tightening,
// strict hours and the protection check.

/// Everything the home shows, read in one place so a fixture can stand in for the device.
struct HomeSnapshot: Equatable {
    var lock = LockInput()
    var strict: StrictHours?
    var strictOn = false
    var tightened: TightenSession?
    var tightenUnreadable = false
    var deleteUntil: Date?
    var offline = false
    var spareKey = false
    var check: (closed: Int, total: Int)?

    static func == (a: HomeSnapshot, b: HomeSnapshot) -> Bool {
        a.lock == b.lock && a.strict == b.strict && a.strictOn == b.strictOn && a.tightened == b.tightened
            && a.tightenUnreadable == b.tightenUnreadable && a.deleteUntil == b.deleteUntil && a.offline == b.offline
            && a.spareKey == b.spareKey && a.check?.closed == b.check?.closed && a.check?.total == b.check?.total
    }
}

/// Synthetic homes for simulator screenshots: `--fixture-ui --screen "Home" --fixture-state home-night`.
/// Never used outside a fixture launch; it changes nothing.
enum HomeFixture {
    static let current: HomeSnapshot? = {
        let arguments = CommandLine.arguments
        guard arguments.contains("--fixture-ui"), let index = arguments.firstIndex(of: "--screen"), arguments.count > index + 1,
              arguments[index + 1] == "Home" else { return nil }
        let state = arguments.firstIndex(of: "--fixture-state").flatMap { arguments.count > $0 + 1 ? arguments[$0 + 1] : nil } ?? "home-locked"
        let now = Date()
        let strict = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60, scope: TightenScope(allApps: true, blockWeb: true, denySiri: true))
        var snapshot = HomeSnapshot(lock: LockInput(screenTimeAllowed: true, appCount: 3, categoryCount: 1, keyPaired: true, locked: true),
                                    strict: strict, spareKey: true, check: (7, 9))
        switch state {
        case "home-step": snapshot.lock = LockInput(screenTimeAllowed: true, appCount: 3, categoryCount: 1); snapshot.spareKey = false; snapshot.check = nil
        case "home-ready": snapshot.lock.locked = false
        case "home-empty": snapshot.lock = LockInput(screenTimeAllowed: true); snapshot.check = nil
        case "home-error": snapshot.lock.screenTimeAllowed = false
        case "home-night": snapshot.strictOn = true
        case "home-tightened":
            snapshot.tightened = TightenSession(scope: TightenScope(apps: ["x", "instagram"]), startedAt: now, endsAt: now.addingTimeInterval(60 * 60))
        case "home-delete": snapshot.deleteUntil = now.addingTimeInterval(15 * 60)
        case "home-offline": snapshot.offline = true
        default: break
        }
        return snapshot
    }()
}

/// Where a home row or button leads. Each root maps these onto its own routes.
enum HomeDestination { case settings, strictHours, key, protectionCheck, tighten }

struct ProtectionHome: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var lockdown: ScreenTimeLockdown
    @ObservedObject var key: PhysicalUnlockCoordinator
    /// A fixture snapshot from the root (Crossed's `Lock home` screenshots), ahead of `HomeFixture`.
    var fixtureOverride: HomeSnapshot? = nil
    let open: (HomeDestination) -> Void

    /// Crossed (App Store v1) is lock-only: no tightening, strict hours or protection check, and
    /// none of their code is reached.
    private var lockOnly: Bool {
        #if STILL_APP_STORE_V1
        return true
        #else
        return false
        #endif
    }

    @State private var choosingApps = false
    @State private var message: String?
    @State private var check: (closed: Int, total: Int)?
    @State private var confirmingOff = false
    @StateObject private var connection = ConnectionWatch()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Bumped when the tighten file changes, so the home redraws at once rather than at the next tick.
    @State private var tightenRevision = 0

    private var fixture: HomeSnapshot? { fixtureOverride ?? HomeFixture.current }
    /// Any fixture launch, whichever screen it asked for, draws and never changes the device.
    private var fixtureLaunch: Bool { fixture != nil || CommandLine.arguments.contains("--fixture-ui") }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let _ = tightenRevision
            let snapshot = fixture ?? live(at: timeline.date)
            let state = HomeState.resolve(snapshot, now: timeline.date)
            page(snapshot, state)
        }
        .toolbar(.hidden, for: .navigationBar)
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .onAppear { refresh() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { refresh() } }
        #if !STILL_APP_STORE_V1
        .onReceive(model.tighten.objectWillChange) { _ in tightenRevision += 1 }
        #endif
        #if canImport(FamilyControls)
        .familyActivityPicker(isPresented: $choosingApps, selection: Binding(get: { lockdown.selection }, set: { lockdown.selection = $0 }))
        .onChange(of: choosingApps) { _, presented in if !presented && !fixtureLaunch { lockdown.saveSelection() } }
        #endif
        .confirmationDialog("turn off protection?", isPresented: $confirmingOff, titleVisibility: .visible) {
            Button(LoosenCooldownStore.isReady(.releaseLockdown) ? "turn off now" : "turn off with your key", role: .destructive) { turnOff() }
            Button("keep it on", role: .cancel) {}
        } message: { Text(LoosenCooldownStore.dialogLine(.releaseLockdown)) }
    }

    private func refresh() {
        guard !fixtureLaunch else { return }
        lockdown.refreshAuthorization()
        #if !STILL_APP_STORE_V1
        model.tighten.reconcile()
        Task { @MainActor in
            let result = ProtectionCheck.evaluate(await ProtectionCheckSnapshot.gather(model))
            check = (result.closedCount, result.items.count)
        }
        #endif
    }

    private func live(at now: Date) -> HomeSnapshot {
        var snapshot = HomeSnapshot()
        #if canImport(FamilyControls)
        snapshot.lock = LockInput(screenTimeAllowed: lockdown.isApproved, appCount: lockdown.selection.applicationTokens.count,
                                  categoryCount: lockdown.selection.categoryTokens.count, keyPaired: key.configured, locked: lockdown.locked)
        #else
        snapshot.lock = LockInput(keyPaired: key.configured, locked: lockdown.locked)
        #endif
        snapshot.deleteUntil = lockdown.appDeletionOpenUntil
        snapshot.spareKey = key.hasSpare
        snapshot.offline = connection.offline
        #if !STILL_APP_STORE_V1
        snapshot.strict = model.tighten.file.strict
        snapshot.strictOn = model.tighten.strictOn(at: now)
        snapshot.tightened = model.tighten.active(at: now)
        snapshot.tightenUnreadable = model.tighten.unreadable
        snapshot.check = check
        #endif
        return snapshot
    }

    // MARK: Page

    @ViewBuilder private func page(_ snapshot: HomeSnapshot, _ state: HomeState) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                topBar
                if snapshot.offline && snapshot.lock.locked {
                    Label("offline. still protected.", systemImage: "wifi.slash")
                        .font(StillDesign.Typeface.label)
                        .foregroundStyle(StillDesign.Colour.quiet)
                        .padding(.vertical, StillDesign.Space.unit)
                        .frame(maxWidth: .infinity)
                        .background(StillDesign.Colour.wash, in: Capsule())
                        .padding(.bottom, StillDesign.Space.unit)
                        .accessibilityIdentifier("home.offline")
                }
                OpenBrickScene(mood: state.mood, wall: state.wall, bird: state.bird, label: state.sceneLabel)
                    .frame(height: typeSize.isAccessibilitySize ? 140 : 220)
                    .clipShape(RoundedRectangle(cornerRadius: StillDesign.Radius.stage, style: .continuous))
                    .padding(.bottom, StillDesign.Space.group)
                StillStatusChip(kind: state.chipKind, text: state.chip)
                    .padding(.bottom, StillDesign.Space.unit * 1.5)
                    .accessibilityIdentifier("home.status")
                Text(state.headline).stillDisplay().accessibilityIdentifier("home.headline")
                if !state.lede.isEmpty {
                    Text(state.lede).font(StillDesign.Typeface.lede).foregroundStyle(StillDesign.Colour.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, StillDesign.Space.unit)
                }
                actions(snapshot, state)
                    .padding(.top, StillDesign.Space.group)
                rows(snapshot, state)
                    .padding(.top, StillDesign.Space.unit * 2)
                if let message {
                    Text(message).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, StillDesign.Space.unit * 2)
                }
                // Build 6: while a wait to turn protection off runs, when it can finish, and a free cancel.
                if !fixtureLaunch && snapshot.lock.locked {
                    LoosenCooldownNote(action: .releaseLockdown).padding(.top, StillDesign.Space.unit)
                }
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.bottom, StillDesign.Space.section)
        }
        .scrollBounceBehavior(.basedOnSize)
        .animation(reduceMotion ? nil : StillDesign.Motion.standard, value: state)
    }

    private var topBar: some View {
        HStack(spacing: StillDesign.Space.unit) {
            OpenBrickMark().frame(width: 28, height: 28)
            Text("openbrick").font(StillDesign.Typeface.title).tracking(-0.4).foregroundStyle(StillDesign.Colour.ink)
                .lineLimit(1).minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button { open(.settings) } label: { Image(systemName: lockOnly ? "info" : "slider.horizontal.3") }
                .buttonStyle(StillIconButtonStyle())
                .accessibilityLabel(lockOnly ? "about" : "settings")
                .accessibilityIdentifier("home.settings")
        }
        .frame(minHeight: 56)
        .padding(.bottom, StillDesign.Space.unit)
    }

    // MARK: Actions

    @ViewBuilder private func actions(_ snapshot: HomeSnapshot, _ state: HomeState) -> some View {
        VStack(spacing: StillDesign.Space.unit) {
            switch state {
            case .setup(let status, _), .screenTimeOff(let status):
                Button { perform(status.primary.kind) } label: {
                    Label(status.primary.title, systemImage: symbol(status.primary.kind))
                }
                .buttonStyle(StillPrimaryButtonStyle())
                .disabled(lockdown.busy || key.isAwaitingKey)
                .accessibilityIdentifier("home.primary")
                #if !STILL_APP_STORE_V1
                // Tightening is free and doesn't wait for the lock: with a key it's always in reach,
                // and an unreadable tighten file can always be cleared with the key.
                if snapshot.lock.keyPaired || snapshot.tightenUnreadable {
                    TightenNowControls(tighten: model.tighten, key: key, showsStatus: false, preview: fixture.map { _ in false },
                                       answersEntry: true)
                }
                #endif
            case .locked, .strict, .tightened, .deleteWindow:
                #if STILL_APP_STORE_V1
                Button { confirmingOff = true } label: {
                    HStack(spacing: StillDesign.Space.unit) { Text("turn off"); StillKeyGlyph() }
                }
                .buttonStyle(StillLinkButtonStyle())
                .disabled(lockdown.busy || key.isAwaitingKey)
                .accessibilityIdentifier("home.turn-off")
                #else
                if !snapshot.lock.locked {
                    // A tighten or strict hours is running with the lock off: the next setup step stays in reach.
                    let status = LockStatus.resolve(snapshot.lock)
                    Button { perform(status.primary.kind) } label: { Label(status.primary.title, systemImage: symbol(status.primary.kind)) }
                        .buttonStyle(StillSecondaryButtonStyle())
                        .disabled(lockdown.busy || key.isAwaitingKey)
                        .accessibilityIdentifier("home.primary")
                }
                TightenNowControls(tighten: model.tighten, key: key, prominent: !state.isTightened && snapshot.lock.locked, showsStatus: false,
                                   preview: fixture.map { _ in state.isTightened }, answersEntry: true)
                #endif
            }
        }
    }

    private func symbol(_ kind: LockPrimaryAction.Kind) -> String {
        switch kind {
        case .allowScreenTime: return "hourglass"
        case .chooseApps: return "plus"
        case .makeKey: return "key.horizontal"
        case .turnOn: return "lock"
        case .turnOffWithKey: return "key.horizontal"
        }
    }

    // MARK: Rows

    @ViewBuilder private func rows(_ snapshot: HomeSnapshot, _ state: HomeState) -> some View {
        StillCard {
            if case .setup = state {
                setupRows(snapshot)
            } else {
                if !lockOnly {
                    row("strict hours", snapshot.strict.map(HomeCopy.window) ?? "off", "moon", .lilac) { open(.strictHours) }
                    StillInsetHairline()
                }
                row(lockOnly ? "key" : "your key", HomeCopy.keys(paired: snapshot.lock.keyPaired, spare: snapshot.spareKey), "key.horizontal", .butter,
                    tone: snapshot.lock.keyPaired ? nil : StillDesign.Colour.attention) { open(.key) }
                if !lockOnly, let check = snapshot.check {
                    StillInsetHairline()
                    row("protection check", "\(check.closed) of \(check.total)", "checkmark", .mint,
                        tone: check.closed < check.total ? StillDesign.Colour.attention : nil) { open(.protectionCheck) }
                }
                if lockOnly {
                    StillInsetHairline()
                    CommitmentReasonCardRow()
                    if snapshot.lock.locked, !state.isDeleteWindow {
                        StillInsetHairline()
                        // iOS blocks deleting every app or none, so deleting one of the locked apps opens a
                        // short window, with the key.
                        Button { deleteAnApp() } label: {
                            StillCardRow(label: "delete an app", symbol: "trash", tint: .peach, needsKey: true, opens: true)
                        }
                        .buttonStyle(StillRowButtonStyle())
                        .disabled(lockdown.busy || key.isAwaitingKey)
                        .accessibilityIdentifier("home.delete-app")
                    }
                }
            }
        }
    }

    /// Before the lock is on, the rows are the setup checklist, in Apple's order.
    @ViewBuilder private func setupRows(_ snapshot: HomeSnapshot) -> some View {
        let status = LockStatus.resolve(snapshot.lock)
        row("Screen Time", status.screenTime, snapshot.lock.screenTimeAllowed ? "checkmark" : "hourglass", .sky,
            tone: snapshot.lock.screenTimeAllowed ? nil : StillDesign.Colour.attention, opens: false) {}
        StillInsetHairline()
        row("apps", status.apps, "lock", .sky, tone: snapshot.lock.hasSelection ? nil : StillDesign.Colour.attention,
            opens: snapshot.lock.screenTimeAllowed) { if !fixtureLaunch && snapshot.lock.screenTimeAllowed { choosingApps = true } }
        StillInsetHairline()
        row("key", status.key, "key.horizontal", .butter, tone: snapshot.lock.keyPaired ? nil : StillDesign.Colour.attention) { open(.key) }
        StillInsetHairline()
        CommitmentReasonCardRow()
    }

    private func row(_ label: String, _ value: String, _ symbol: String, _ tint: StillDesign.Tint, tone: Color? = nil,
                     opens: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            StillCardRow(label: label, value: value, symbol: symbol, tint: tint, tone: tone, opens: opens)
        }
        .buttonStyle(StillRowButtonStyle())
        .disabled(!opens)
        .accessibilityIdentifier("home.row.\(label.replacingOccurrences(of: " ", with: "-").lowercased())")
    }

    // MARK: Doing

    @MainActor private func perform(_ kind: LockPrimaryAction.Kind) {
        guard !fixtureLaunch else { return }
        message = nil
        switch kind {
        case .allowScreenTime:
            Task {
                await lockdown.requestAuthorization()
                if !lockdown.isApproved {
                    message = "Screen Time wasn't allowed. nothing changed."
                } else if lockdown.locked {
                    // Access came back while the lock was meant to be on, so put the lock back.
                    lockdown.applyLockdown(using: key)
                }
            }
        case .chooseApps: choosingApps = true
        case .makeKey: open(.key)
        case .turnOn:
            lockdown.applyLockdown(using: key)
            if !lockdown.locked { message = "the lock didn't turn on. check Screen Time, then try again." }
        case .turnOffWithKey: turnOff()
        }
    }

    private func deleteAnApp() {
        guard !fixtureLaunch else { return }
        message = nil
        Task {
            if await lockdown.allowAppDeletion(using: key), let until = lockdown.appDeletionOpenUntil {
                message = "any app can be deleted till \(HomeCopy.time(until)), openbrick included. then deleting is blocked again."
            } else {
                message = lockdown.statusDetail
            }
        }
    }

    private func turnOff() {
        guard !fixtureLaunch else { return }
        Task {
            await lockdown.releaseLockdown(using: key)
            // The key starts a 10-minute wait (build 6); the message says when to come back.
            message = lockdown.locked ? lockdown.statusDetail : nil
        }
    }
}

/// What the home is showing, in the order it is decided: setup first, then a lock that iOS
/// dropped, then the window for deleting apps, strict hours, a tighten, and plain locked.
enum HomeState: Equatable {
    case setup(LockStatus, missing: Int)
    case screenTimeOff(LockStatus)
    case deleteWindow(until: Date)
    case strict(StrictHours, until: Date)
    case tightened(TightenSession)
    case locked

    static func resolve(_ snapshot: HomeSnapshot, now: Date, calendar: Calendar = .current) -> HomeState {
        let status = LockStatus.resolve(snapshot.lock)
        let tightened = snapshot.tightened.flatMap { $0.isActive(at: now) ? $0 : nil }
        let strict = snapshot.strictOn ? snapshot.strict.map { ($0, HomeCopy.end(of: $0, after: now, calendar: calendar)) } : nil
        /// Strict hours or a tighten, whichever ends later. They apply with or without the lock.
        func tighter() -> HomeState? {
            switch (strict, tightened) {
            case let ((hours, end)?, session?): return session.endsAt > end ? .tightened(session) : .strict(hours, until: end)
            case let ((hours, end)?, nil): return .strict(hours, until: end)
            case let (nil, session?): return .tightened(session)
            default: return nil
            }
        }
        // Without Screen Time access nothing is enforced, so a tighten isn't claimed either.
        guard snapshot.lock.locked else {
            guard snapshot.lock.screenTimeAllowed else { return .setup(status, missing: Self.missing(snapshot.lock)) }
            return tighter() ?? .setup(status, missing: Self.missing(snapshot.lock))
        }
        guard snapshot.lock.screenTimeAllowed else { return .screenTimeOff(status) }
        if let until = snapshot.deleteUntil, until > now { return .deleteWindow(until: until) }
        return tighter() ?? .locked
    }

    /// Setup steps still to do, in Apple's order. Turning the lock on is not counted: it's one tap.
    static func missing(_ lock: LockInput) -> Int {
        [!lock.screenTimeAllowed, !lock.hasSelection, !lock.keyPaired].filter { $0 }.count
    }

    var isTightened: Bool { if case .tightened = self { return true } else { return false } }
    var isDeleteWindow: Bool { if case .deleteWindow = self { return true } else { return false } }

    var mood: OpenBrickScene.Mood {
        switch self {
        case .setup(let status, _): return status.primary.kind == .allowScreenTime || status.primary.kind == .chooseApps ? .dawn : .day
        case .screenTimeOff: return .grey
        case .strict: return .night
        case .tightened: return .gold
        case .deleteWindow, .locked: return .day
        }
    }

    var wall: OpenBrickScene.Wall {
        switch self {
        case .setup(let status, _):
            switch status.primary.kind {
            case .allowScreenTime, .chooseApps: return .pile
            case .makeKey: return .gap
            default: return .rows(2)
            }
        case .screenTimeOff: return .broken
        case .deleteWindow: return .lifted
        case .tightened: return .tightened
        case .strict, .locked: return .complete
        }
    }

    var bird: Bool { self == .locked }

    var sceneLabel: String {
        switch self {
        case .setup: return "a brick wall, not finished yet"
        case .screenTimeOff: return "an overcast sky, two bricks gone from the wall"
        case .deleteWindow: return "one brick lifted out of the wall under a small hourglass"
        case .strict: return "the wall at night under a sleeping moon"
        case .tightened: return "the wall at golden hour with a fresh row on top"
        case .locked: return "a complete brick wall under a blue sky"
        }
    }

    var chipKind: StillStatusChip.Kind {
        switch self {
        case .setup(let status, _): return status.primary.kind == .turnOn ? .off : .attention
        case .screenTimeOff: return .attention
        default: return .ink
        }
    }

    var chip: String {
        switch self {
        case .setup(let status, let missing):
            if status.primary.kind == .turnOn || missing == 0 { return "off" }
            return missing == 1 ? "1 step left" : "\(missing) steps left"
        case .screenTimeOff: return "needs you"
        case .deleteWindow: return "delete window"
        case .strict: return "strict hours"
        case .tightened: return "tightened"
        case .locked: return "locked"
        }
    }

    var headline: String {
        switch self {
        case .setup(let status, _), .screenTimeOff(let status): return status.headline
        case .deleteWindow(let until): return "delete apps till \(HomeCopy.time(until))."
        case .strict(let strict, let until): return "\(HomeCopy.scope(strict.scope)) till \(HomeCopy.time(until))."
        case .tightened(let session): return "tightened till \(HomeCopy.time(session.endsAt))."
        case .locked: return "all locked."
        }
    }

    var lede: String {
        switch self {
        case .setup(let status, _), .screenTimeOff(let status): return status.detail
        case .deleteWindow: return "everything else stays locked."
        case .tightened(let session): return HomeCopy.scope(session.scope) + "."
        case .strict, .locked: return ""
        }
    }
}

/// The reason as a card row, opening the same editor as before.
struct CommitmentReasonCardRow: View {
    @State private var reason = CommitmentReason.load(from: CommitmentReasonStorage.defaults)
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            StillCardRow(label: "your reason", value: reason == nil ? "not written" : "written", symbol: "heart", tint: .peach, opens: true)
        }
        .buttonStyle(StillRowButtonStyle())
        .accessibilityIdentifier("shield.reason.row")
        .onAppear { reason = CommitmentReason.load(from: CommitmentReasonStorage.defaults) }
        .sheet(isPresented: $editing, onDismiss: { reason = CommitmentReason.load(from: CommitmentReasonStorage.defaults) }) {
            CommitmentReasonEditor(initial: reason?.text ?? "")
        }
    }
}

/// Whether the phone has a network path, for the "offline. still protected." note. It reads the
/// path only; it never connects. Crossed makes no network use at all, so it is always online here.
@MainActor final class ConnectionWatch: ObservableObject {
    @Published private(set) var offline = false
    #if canImport(Network) && !STILL_APP_STORE_V1
    private let monitor = NWPathMonitor()
    init() {
        guard !CommandLine.arguments.contains("--fixture-ui") else { return }
        monitor.pathUpdateHandler = { [weak self] path in
            let offline = path.status != .satisfied
            Task { @MainActor in self?.offline = offline }
        }
        monitor.start(queue: DispatchQueue(label: "openbrick.connection"))
    }
    deinit { monitor.cancel() }
    #endif
}
#endif
