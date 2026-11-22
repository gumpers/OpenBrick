#if os(iOS)
import SwiftUI
import StillCore
#if canImport(FamilyControls)
import FamilyControls
#endif

// First run, open sky (docs/design/DIRECTION.md, mockup A2): a welcome, four numbered steps in the
// order Apple expects (Screen Time, then the apps, then the key), and the wall finishing itself.
// It uses ScreenTimeLockdown, PhysicalUnlockCoordinator and CommitmentReason unchanged; only the
// presentation is new. Turning protection on is free, and turning it off still needs the key.

enum SetupStep: Int, CaseIterable, Comparable {
    case welcome, why, screenTime, apps, key, finish
    static func < (a: SetupStep, b: SetupStep) -> Bool { a.rawValue < b.rawValue }
    /// The number shown in the progress bar, 1 to 4, for the four numbered steps.
    var number: Int? { (1...4).contains(rawValue) ? rawValue : nil }
}

/// Simulator screenshots of each step: `--fixture-ui --screen "Setup 2"`, and
/// `--fixture-state setup-keyed` for a paired, tested key. A fixture changes nothing.
struct SetupFixture {
    let step: SetupStep
    let keyed: Bool

    static let current: SetupFixture? = {
        let arguments = CommandLine.arguments
        guard arguments.contains("--fixture-ui"), let index = arguments.firstIndex(of: "--screen"), arguments.count > index + 1,
              arguments[index + 1].hasPrefix("Setup "), let number = Int(arguments[index + 1].dropFirst("Setup ".count)),
              let step = SetupStep(rawValue: number) else { return nil }
        let keyed = arguments.firstIndex(of: "--fixture-state").map { arguments.count > $0 + 1 && arguments[$0 + 1] == "setup-keyed" } ?? false
        return SetupFixture(step: step, keyed: keyed)
    }()
}

/// Whether first run still needs showing: never finished or set aside here, no key paired yet,
/// nothing locked, and the older media setup never finished. Someone updating who has already set
/// anything up goes straight to the home.
enum SetupGate {
    static let completedKey = "still.setup.completed"
    static let mediaSetupFinishedKey = "still.media.setupFinished"
    static func needed(completed: Bool, keyPaired: Bool, locked: Bool, mediaSetupFinished: Bool = false) -> Bool {
        !completed && !keyPaired && !locked && !mediaSetupFinished
            && !CommandLine.arguments.contains("--fixture-ui") && !CommandLine.arguments.contains("--screenshots")
    }
}

struct SetupFlow: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var lockdown: ScreenTimeLockdown
    @ObservedObject var key: PhysicalUnlockCoordinator
    let finish: () -> Void

    @State private var step: SetupStep
    @State private var forward = true
    @State private var reason: String
    @State private var choosingApps = false
    @State private var showingLimits = false
    @State private var message: String?
    @State private var laidAt: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase

    init(lockdown: ScreenTimeLockdown, key: PhysicalUnlockCoordinator, start: SetupStep = .welcome, finish: @escaping () -> Void) {
        self.lockdown = lockdown
        self.key = key
        self.finish = finish
        _step = State(initialValue: start)
        _reason = State(initialValue: CommitmentReason.load(from: CommitmentReasonStorage.defaults)?.text ?? (SetupFixture.current.map { _ in "I want my evenings back." } ?? ""))
        // A fixture of the last step shows the wall already finished, so a screenshot never catches it mid-drop.
        if SetupFixture.current?.step == .finish { _laidAt = State(initialValue: Date().addingTimeInterval(-5)) }
    }

    private var fixture: SetupFixture? { SetupFixture.current }
    private var keyPaired: Bool { fixture?.keyed ?? key.configured }
    private var screenTimeAllowed: Bool { fixture.map { $0.step > .screenTime } ?? lockdown.isApproved }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    stage
                        .padding(.bottom, StillDesign.Space.group)
                    content
                        .id(step)
                        .transition(stepTransition)
                }
                .padding(.horizontal, StillDesign.Space.margin)
                .padding(.bottom, StillDesign.Space.group)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actions
                .padding(.horizontal, StillDesign.Space.margin)
                .padding(.top, StillDesign.Space.unit * 1.5)
                .padding(.bottom, StillDesign.Space.unit)
                .background(StillDesign.Colour.paper)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .animation(reduceMotion ? nil : StillDesign.Motion.step, value: step)
        .sheet(isPresented: $showingLimits) { SetupLimitsSheet() }
        #if canImport(FamilyControls)
        .familyActivityPicker(isPresented: $choosingApps, selection: Binding(get: { lockdown.selection }, set: { lockdown.selection = $0 }))
        .onChange(of: choosingApps) { _, presented in if !presented && fixture == nil { lockdown.saveSelection() } }
        #endif
        .onAppear { if fixture == nil { lockdown.refreshAuthorization() } }
        // Screen Time can be allowed in Settings while OpenBrick is in the background.
        .onChange(of: scenePhase) { _, phase in if phase == .active && fixture == nil { lockdown.refreshAuthorization() } }
    }

    private var stepTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(insertion: .opacity.combined(with: .offset(x: forward ? 24 : -24)), removal: .opacity)
    }

    // MARK: Header and stage

    @ViewBuilder private var header: some View {
        HStack(spacing: StillDesign.Space.unit * 1.5) {
            if let number = step.number {
                Button { go(SetupStep(rawValue: step.rawValue - 1) ?? .welcome) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(StillIconButtonStyle())
                    .accessibilityLabel("back")
                HStack(spacing: StillDesign.Space.unit * 0.75) {
                    ForEach(1...4, id: \.self) { index in
                        Capsule().fill(index <= number ? StillDesign.Colour.ink : StillDesign.Colour.rule).frame(height: 6)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("step \(number) of 4")
                Text("\(number)/4").font(StillDesign.Typeface.label).monospacedDigit().foregroundStyle(StillDesign.Colour.faint)
                    .accessibilityHidden(true)
            } else {
                OpenBrickMark().frame(width: 28, height: 28)
                Text("openbrick").font(StillDesign.Typeface.title).tracking(-0.4).foregroundStyle(StillDesign.Colour.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
        }
        .frame(minHeight: 56)
        .padding(.horizontal, StillDesign.Space.margin)
    }

    @ViewBuilder private var stage: some View {
        if step == .key {
            SetupKeyStage(tested: keyPaired)
        } else {
            OpenBrickScene(mood: mood, wall: wall, bird: step == .finish, label: sceneLabel, laidAt: laidAt)
                .frame(height: typeSize.isAccessibilitySize ? 140 : (step == .welcome || step == .finish ? 240 : 200))
                .clipShape(RoundedRectangle(cornerRadius: StillDesign.Radius.stage, style: .continuous))
                .animation(reduceMotion ? nil : StillDesign.Motion.brick, value: step)
        }
    }

    private var mood: OpenBrickScene.Mood { step <= .why ? .dawn : .day }

    private var wall: OpenBrickScene.Wall {
        switch step {
        case .welcome: return .pile
        case .why: return .firstBrick
        case .screenTime: return .rows(1)
        case .apps: return .rows(2)
        case .key, .finish: return .complete
        }
    }

    private var sceneLabel: String {
        switch step {
        case .welcome: return "a few loose bricks in a meadow at sunrise"
        case .why: return "the first brick laid"
        case .screenTime: return "one row of bricks"
        case .apps: return "two rows of bricks"
        case .key, .finish: return "a finished brick wall under a blue sky"
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
            switch step {
            case .welcome:
                title("put a brick in the way.", "only your key takes it out.")
                StillFlowLayout(spacing: StillDesign.Space.unit) {
                    SetupChip(symbol: "checkmark", text: "lock apps")
                    SetupChip(symbol: "checkmark", text: "block adult sites")
                    SetupChip(symbol: "checkmark", text: "stop deleting")
                    SetupChip(symbol: "eye.slash", text: "never sees your screen")
                    Button { showingLimits = true } label: { SetupChip(symbol: "info.circle", text: "not unbreakable") }
                        .buttonStyle(.plain)
                        .accessibilityHint("what openbrick can't do")
                }
            case .why:
                title("why are you here?", "future you will see this.")
                TextField("I want my evenings back.", text: $reason, axis: .vertical)
                    .font(StillDesign.Typeface.lede)
                    .foregroundStyle(StillDesign.Colour.ink)
                    .lineLimit(2...5)
                    .padding(StillDesign.Space.unit * 2)
                    .background(StillDesign.Colour.wash, in: RoundedRectangle(cornerRadius: StillDesign.Radius.card, style: .continuous))
                    .accessibilityLabel("your reason")
                    .accessibilityIdentifier("setup.reason")
                if CommitmentReason.remaining(for: reason) < 40 {
                    Text("\(CommitmentReason.remaining(for: reason)) left")
                        .font(StillDesign.Typeface.figures)
                        .foregroundStyle(CommitmentReason.remaining(for: reason) < 0 ? StillDesign.Colour.attention : StillDesign.Colour.faint)
                }
                SetupShieldPreview(reason: reason)
            case .screenTime:
                title("allow Screen Time.", "iOS asks once. openbrick never sees what you do.")
            case .apps:
                title("what should wait?", nil)
                StillCard {
                    Button { if fixture == nil { choosingApps = true } } label: {
                        StillCardRow(label: "apps", value: appsValue, symbol: "lock", tint: .sky, opens: true)
                    }
                    .buttonStyle(StillRowButtonStyle())
                    .accessibilityIdentifier("setup.apps")
                    StillInsetHairline()
                    HStack(spacing: StillDesign.Space.unit * 1.5) {
                        StillBadge(symbol: "globe", tint: .mint)
                        StillSwitch("adult websites", isOn: Binding(get: { lockdown.limitAdultWebsites }, set: { on in
                            lockdown.limitAdultWebsites = on
                            if fixture == nil { lockdown.saveWebsiteFilterChoice() }
                        })) { Text("adult websites") }
                        .accessibilityIdentifier("setup.websites")
                    }
                    .padding(.horizontal, StillDesign.Space.unit * 1.5)
                    .frame(minHeight: StillDesign.Space.cardRow)
                }
            case .key:
                title("make your key.", "keep it somewhere far.")
                if fixture == nil && key.pairingPending {
                    MediaKeyPairing(key: key, firstKey: true)
                } else if fixture == nil, let note = key.message {
                    // A refusal (for example, the Keychain can't be read) must not be a silent tap. On
                    // a first key there is no previous key, so a cancelled pairing says so plainly.
                    Text(!key.configured && note.contains("previous key") ? "cancelled. nothing changed." : note)
                        .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if keyPaired && PhysicalUnlockCoordinator.recoveryAvailable {
                    StillCard {
                        HStack(spacing: StillDesign.Space.unit * 1.5) {
                            StillBadge(symbol: "hourglass", tint: .lilac)
                            StillSwitch("lost key plan, 72 hour wait", isOn: Binding(get: { key.recovery.enabled }, set: { on in if fixture == nil { key.setRecoveryEnabled(on) } })) {
                                HStack {
                                    Text("lost key plan")
                                    Spacer(minLength: StillDesign.Space.unit)
                                    Text("72 h wait").monospacedDigit().foregroundStyle(StillDesign.Colour.quiet)
                                }
                            }
                            .accessibilityHint("if every key is lost, wait 72 hours, then pair a new one. protection stays on.")
                        }
                        .padding(.horizontal, StillDesign.Space.unit * 1.5)
                        .frame(minHeight: StillDesign.Space.cardRow)
                    }
                }
            case .finish:
                StillStatusChip(kind: .ink, text: "locked")
                title("you're protected.", "only your key loosens it.")
            }
            if let message {
                Text(message).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func title(_ headline: String, _ lede: String?) -> some View {
        Text(headline).stillDisplay()
        if let lede {
            Text(lede).font(StillDesign.Typeface.lede).foregroundStyle(StillDesign.Colour.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var appsValue: String {
        if fixture != nil { return "3 apps, 1 category" }
        #if canImport(FamilyControls)
        let input = LockInput(screenTimeAllowed: true, appCount: lockdown.selection.applicationTokens.count,
                              categoryCount: lockdown.selection.categoryTokens.count)
        return LockStatus.resolve(input).apps.lowercased()
        #else
        return ""
        #endif
    }

    // MARK: Actions

    @ViewBuilder private var actions: some View {
        VStack(spacing: StillDesign.Space.unit) {
            switch step {
            case .welcome:
                Button("start") { go(.why) }.buttonStyle(StillPrimaryButtonStyle()).accessibilityIdentifier("setup.start")
                Text("no account").font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint)
            case .why:
                Button("next") { saveReason(); go(.screenTime) }
                    .buttonStyle(StillPrimaryButtonStyle())
                    .disabled(CommitmentReason.remaining(for: reason) < 0)
                Button("skip") { go(.screenTime) }.buttonStyle(StillLinkButtonStyle())
            case .screenTime:
                if screenTimeAllowed {
                    Button("next") { go(.apps) }.buttonStyle(StillPrimaryButtonStyle())
                } else {
                    Button("allow") { allowScreenTime() }.buttonStyle(StillPrimaryButtonStyle()).disabled(lockdown.busy)
                        .accessibilityIdentifier("setup.allow")
                }
                notNow
            case .apps:
                // Something has to wait before "next": an app or category, or adult websites.
                Button("next") { go(.key) }.buttonStyle(StillPrimaryButtonStyle())
                    .disabled(fixture == nil && !lockdown.hasSelection && !lockdown.limitAdultWebsites)
                notNow
            case .key:
                if fixture == nil && key.pairingPending {
                    Button("test it") { Task { await key.verifyPairing() } }
                        .buttonStyle(StillPrimaryButtonStyle())
                        .disabled(key.isVerifyingPairing)
                    Button("cancel") { key.finishPairingDisplay() }.buttonStyle(StillLinkButtonStyle())
                } else if keyPaired {
                    Button("lock it") { lockIt() }.buttonStyle(StillPrimaryButtonStyle()).disabled(lockdown.busy || key.isAwaitingKey)
                        .accessibilityIdentifier("setup.lock")
                } else {
                    Button { if fixture == nil { Task { await key.beginPairing(protection: model.keyProtectedState) } } } label: {
                        Label("make key", systemImage: "key.horizontal")
                    }
                    .buttonStyle(StillPrimaryButtonStyle())
                    .disabled(key.isAwaitingKey)
                    .accessibilityIdentifier("setup.make-key")
                    notNow
                }
            case .finish:
                Button("done") { finish() }.buttonStyle(StillPrimaryButtonStyle()).accessibilityIdentifier("setup.done")
            }
        }
    }

    /// Leaves setup for the home, which carries on as a checklist. Nothing is half-applied: the lock
    /// only turns on at "lock it".
    private var notNow: some View {
        Button("not now") { finish() }.buttonStyle(StillLinkButtonStyle()).accessibilityIdentifier("setup.not-now")
    }

    private func go(_ next: SetupStep) {
        message = nil
        forward = next > step
        step = next
    }

    private func saveReason() {
        guard fixture == nil else { return }
        CommitmentReason.save(reason, to: CommitmentReasonStorage.defaults)
    }

    private func allowScreenTime() {
        guard fixture == nil else { go(.apps); return }
        Task {
            await lockdown.requestAuthorization()
            if lockdown.isApproved { go(.apps) } else { message = "Screen Time wasn't allowed. nothing changed." }
        }
    }

    /// Turning protection on is free. Turning it off later needs the key.
    private func lockIt() {
        guard fixture == nil else { laidAt = Date(); go(.finish); return }
        lockdown.applyLockdown(using: key)
        if lockdown.locked {
            laidAt = Date()
            go(.finish)
        } else {
            message = "the lock didn't turn on. check Screen Time, then try again."
        }
    }
}

/// A short chip on the welcome screen. At least 44 pt tall, whether or not it is tappable.
private struct SetupChip: View {
    let symbol: String
    let text: String
    var body: some View {
        HStack(spacing: StillDesign.Space.unit * 0.75) {
            Image(systemName: symbol).font(StillDesign.Typeface.note.weight(.semibold)).accessibilityHidden(true)
            Text(text).font(StillDesign.Typeface.body)
        }
        .foregroundStyle(StillDesign.Colour.ink)
        .padding(.horizontal, StillDesign.Space.unit * 1.5)
        .frame(minHeight: 44)
        .background(StillDesign.Colour.wash, in: Capsule())
        .contentShape(Capsule())
    }
}

/// What the shield will say, drawn from the same StillCore content the shield extension uses.
private struct SetupShieldPreview: View {
    let reason: String
    var body: some View {
        let content = ShieldContent.make(reason: CommitmentReason(reason))
        VStack(spacing: StillDesign.Space.unit) {
            OpenBrickMark().frame(width: 36, height: 36)
            Text(content.title).font(StillDesign.Typeface.title).foregroundStyle(StillDesign.Colour.ink)
            Text(content.subtitle).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(StillDesign.Space.unit * 2)
        .overlay(RoundedRectangle(cornerRadius: StillDesign.Radius.card, style: .continuous)
            .strokeBorder(StillDesign.Colour.rule, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("preview of the shield: \(content.title) \(content.subtitle)")
    }
}

/// The key as the hero of step 4, with a "tested" chip once a key is paired and checked.
private struct SetupKeyStage: View {
    let tested: Bool
    var body: some View {
        OpenBrickKeyTag()
            .frame(width: 132, height: 145)
            .frame(maxWidth: .infinity, minHeight: 220)
            .background(StillDesign.Colour.wash, in: RoundedRectangle(cornerRadius: StillDesign.Radius.stage, style: .continuous))
            .overlay(alignment: .bottom) {
                if tested {
                    Label("tested", systemImage: "checkmark")
                        .font(StillDesign.Typeface.label)
                        .foregroundStyle(StillDesign.Colour.on)
                        .padding(.horizontal, StillDesign.Space.unit * 1.5)
                        .padding(.vertical, StillDesign.Space.unit * 0.75)
                        .background(StillDesign.Colour.paper, in: Capsule())
                        .padding(.bottom, StillDesign.Space.unit * 2)
                }
            }
    }
}

/// The honest limit, one tap from the welcome screen.
struct SetupLimitsSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit * 2) {
            Text("not unbreakable.").stillDisplay()
            Text("turning off Screen Time access in Settings drops the lock. openbrick makes that slow and visible, not impossible.")
                .font(StillDesign.Typeface.lede).foregroundStyle(StillDesign.Colour.quiet).fixedSize(horizontal: false, vertical: true)
            Text("it never sees your screen, and nothing leaves this phone.")
                .font(StillDesign.Typeface.lede).foregroundStyle(StillDesign.Colour.quiet).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: StillDesign.Space.unit)
            Button("ok") { dismiss() }.buttonStyle(StillPrimaryButtonStyle())
        }
        .padding(StillDesign.Space.margin)
        .padding(.top, StillDesign.Space.unit * 2)
        .presentationDetents([.medium, .large])
        .background(StillDesign.Colour.sheet)
    }
}
#endif
