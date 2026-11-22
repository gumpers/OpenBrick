#if os(iOS)
import SwiftUI
import StillCore

// The key, open sky (docs/design/DIRECTION.md, mockup A2): the hero of the app. Your key, a spare
// and the lost key plan in one place, out of Diagnostics. Every rule is PhysicalUnlockCoordinator and
// KeyCustody in StillCore, unchanged: adding or removing a key needs a key you already have, the
// plan can be turned on or off freely, the wait can be cancelled at any time and never shortened,
// and protection stays on throughout.

/// Simulator screenshots: `--fixture-ui --screen "Key" --fixture-state key-paired|key-spare|key-new`
/// and `--screen "Lost key" --fixture-state lost-off|lost-idle|lost-counting|lost-ready`. Drawn only.
/// The photo key (PhotoKeyScreens.swift): `--screen "Key" --fixture-state photo-kind|photo-pair|photo-test|photo-unlock`.
struct KeyFixture {
    let screen: String
    let state: String
    /// Whether the lock is on in this picture. Crossed's own fixtures say; the full app's key
    /// fixtures draw a locked phone once a key is paired.
    var lockedOverride: Bool? = nil
    var locked: Bool { lockedOverride ?? paired }
    static let current: KeyFixture? = {
        let arguments = CommandLine.arguments
        guard arguments.contains("--fixture-ui"), let index = arguments.firstIndex(of: "--screen"), arguments.count > index + 1,
              ["Key", "Lost key"].contains(arguments[index + 1]) else { return nil }
        let state = arguments.firstIndex(of: "--fixture-state").flatMap { arguments.count > $0 + 1 ? arguments[$0 + 1] : nil } ?? ""
        return KeyFixture(screen: arguments[index + 1], state: state)
    }()
    /// The photo key fixtures draw a spare being made, so a main key is paired.
    var paired: Bool { state != "key-new" }
    var photoStep: PhotoKeyPairingModel.Step? {
        switch state {
        case "photo-pair": return .views(taken: 1)
        case "photo-test": return .test
        default: return nil
        }
    }
    var spare: Bool { state == "key-spare" }
    var phase: KeyRecoveryState.Phase {
        let now = Date()
        switch state {
        case "lost-idle": return .idle
        case "lost-counting": return .counting(remaining: 71 * 3600 + 1800, endsAround: now.addingTimeInterval(71 * 3600 + 1800))
        case "lost-ready": return .ready(closesAround: now.addingTimeInterval(20 * 3600))
        default: return .off
        }
    }
}

enum KeyCopy {
    /// "2 d 23 h", "5 h", "40 min".
    static func remaining(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int((interval / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes) min" }
        let hours = Int((interval / 3600).rounded(.up))
        return hours < 24 ? "\(hours) h" : (hours % 24 == 0 ? "\(hours / 24) d" : "\(hours / 24) d \(hours % 24) h")
    }

    /// The same, spelled out for VoiceOver: "2 days 23 hours".
    static func spoken(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int((interval / 60).rounded(.up)))
        if minutes < 60 { return minutes == 1 ? "1 minute" : "\(minutes) minutes" }
        let hours = Int((interval / 3600).rounded(.up))
        func unit(_ n: Int, _ word: String) -> String { n == 1 ? "1 \(word)" : "\(n) \(word)s" }
        if hours < 24 { return unit(hours, "hour") }
        return hours % 24 == 0 ? unit(hours / 24, "day") : "\(unit(hours / 24, "day")) \(unit(hours % 24, "hour"))"
    }

    static func spokenPlan(_ phase: KeyRecoveryState.Phase) -> String {
        if case let .counting(left, _) = phase { return spoken(left) + " left" }
        return plan(phase)
    }

    static func plan(_ phase: KeyRecoveryState.Phase) -> String {
        switch phase {
        case .off: return "off"
        case .idle: return "on"
        case let .counting(left, _): return remaining(left) + " left"
        case .ready: return "ready"
        }
    }
}

struct KeyScreen: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var key: PhysicalUnlockCoordinator
    @ObservedObject var lockdown: ScreenTimeLockdown
    /// A root's own fixture (Crossed's `Lock key`), ahead of `KeyFixture.current`.
    var fixtureOverride: KeyFixture? = nil
    let openLostKey: () -> Void
    @State private var confirmRemoval: PhysicalKeySlot?
    @State private var message: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    // The photo key's one entry point (docs/PHOTO-KEY.md): which kind of key to make, then its own pairing.
    @StateObject private var livePhoto = PhotoKeyPairingModel()
    @StateObject private var fixturePhoto = PhotoKeyPairingModel(fixture: KeyFixture.current?.photoStep ?? .views(taken: 0))
    @State private var chooseKind: PhotoKeyPairingModel.Purpose?
    private var photo: PhotoKeyPairingModel { fixture?.photoStep != nil ? fixturePhoto : livePhoto }
    private var photoPairing: Bool { fixture?.photoStep != nil || (fixture == nil && livePhoto.active) }

    private var fixture: KeyFixture? { fixtureOverride ?? KeyFixture.current }
    private var paired: Bool { fixture?.paired ?? key.configured }
    private var spare: Bool { fixture?.spare ?? key.hasSpare }
    private var pending: Bool { photoPairing || (fixture == nil && key.pairingPending) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
                if !pending {
                    OpenBrickKeyTag()
                        .frame(width: 140, height: 154)
                        .frame(maxWidth: .infinity, minHeight: typeSize.isAccessibilitySize ? 180 : 240)
                        .background(StillDesign.Tint.butter.background, in: RoundedRectangle(cornerRadius: StillDesign.Radius.stage, style: .continuous))
                        .padding(.bottom, StillDesign.Space.unit)
                }
                Text(photoPairing ? "make a spare key." : paired ? "your key." : "make your key.").stillDisplay()
                Text(photoPairing ? "a thing in your home. somewhere far from bed."
                     : paired ? (spare ? "two keys. either one works." : "only this key loosens protection.") : "a sticker or a printout. keep it somewhere far.")
                    .font(StillDesign.Typeface.lede).foregroundStyle(StillDesign.Colour.quiet).fixedSize(horizontal: false, vertical: true)
                if pending {
                    if photoPairing { PhotoKeyPairingView(model: photo, key: key) } else { MediaKeyPairing(key: key, firstKey: !key.configured) }
                }
                if paired && !pending { rows }
                if let note = message ?? (pending || fixture != nil ? nil : key.message) {
                    Text(note).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.bottom, StillDesign.Space.section)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: StillDesign.Space.unit) { actions }
                .padding(.horizontal, StillDesign.Space.margin)
                .padding(.vertical, StillDesign.Space.unit * 1.5)
                .background(StillDesign.Colour.paper)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            guard fixture == nil else { return }
            if livePhoto.active { livePhoto.cancel(key: key) }
            key.finishPairingDisplay()
        }
        .photoKeyKindChoice($chooseKind, tagOrQR: { purpose in
            guard fixture == nil else { return }
            Task { purpose == .spare ? await key.beginSparePairing() : await beginPairing() }
        }, photo: { purpose in
            guard fixture == nil else { return }
            Task { await livePhoto.begin(purpose, key: key) }
        })
        .sheet(isPresented: .constant(fixture?.state == "photo-unlock")) { PhotoKeyUnlockSheet(key: key, fixture: true) }
        .onAppear {
            if fixture?.state == "photo-kind" { chooseKind = .spare }
            // In every build: forget stored photo keys whose key was removed or replaced, including
            // ones a test build left behind, so their feature prints don't outlive the key.
            if fixture == nil { _ = PhotoKeyVault.paired(key.pairedTokenCheck()); key.refreshPhotoSpare() }
        }
        .task {
            // Crossed has no recovery, so there is nothing to keep in step.
            guard fixture == nil, offersSpareAndRecovery else { return }
            while !Task.isCancelled {
                key.refreshRecovery()
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
        .confirmationDialog("remove this key?", isPresented: Binding(get: { confirmRemoval != nil }, set: { if !$0 { confirmRemoval = nil } }),
                            titleVisibility: .visible, presenting: confirmRemoval) { slot in
            Button(slot == .spare ? "remove the spare" : "remove the main key", role: .destructive) { Task { await key.removeKey(slot) } }
            Button("keep both", role: .cancel) {}
        } message: { slot in
            Text(slot == .spare ? "the spare stops working. your main key still works. needs your key." : "the main key stops working. the spare becomes your only key. needs your key.")
        }
    }

    /// The spare key and the lost key plan are full-app features. Crossed (App Store v1) keeps the
    /// key it shipped with: one key, no recovery.
    private var offersSpareAndRecovery: Bool {
        #if STILL_APP_STORE_V1
        return false
        #else
        return true
        #endif
    }

    @ViewBuilder private var rows: some View {
        // In the full app, delete an app lives only in settings › advanced (docs/design/IA-2.md).
        // Crossed is out of scope there, so its key page keeps the row.
        #if STILL_APP_STORE_V1
        if fixture?.locked ?? lockdown.locked {
            StillCard {
                Button { deleteAnApp() } label: {
                    StillCardRow(label: "delete an app", symbol: "trash", tint: .peach, needsKey: true, opens: true)
                }
                .buttonStyle(StillRowButtonStyle())
                .disabled(lockdown.busy || key.isAwaitingKey)
                .accessibilityIdentifier("key.delete-app")
            }
        }
        #endif
        if offersSpareAndRecovery {
            StillCard {
                if spare {
                    StillCardRow(label: "spare", value: key.spareKnownPhotoKey ? "photo key" : "paired", symbol: key.spareKnownPhotoKey ? "camera" : "qrcode", tint: .butter)
                        .accessibilityIdentifier("key.spare")
                } else {
                    Button { if fixture == nil { message = nil; make(.spare) } } label: {
                        StillCardRow(label: "add a spare", value: "either key works", symbol: "plus", tint: .butter, needsKey: true, opens: true)
                    }
                    .buttonStyle(StillRowButtonStyle())
                    .disabled(fixture == nil && (!key.configured || key.isAwaitingKey || key.pairingPending))
                    .accessibilityIdentifier("key.add-spare")
                }
                if PhysicalUnlockCoordinator.recoveryAvailable || fixture != nil {
                    StillInsetHairline()
                    let phase = fixture?.phase ?? key.recovery.phase(at: RecoveryClock.now())
                    Button(action: openLostKey) {
                        StillCardRow(label: "lost key plan", value: KeyCopy.plan(phase), symbol: "hourglass", tint: .lilac, opens: true)
                    }
                    .buttonStyle(StillRowButtonStyle())
                    .accessibilityValue(KeyCopy.spokenPlan(phase))
                    .accessibilityIdentifier("key.lost")
                }
            }
        }
        StillCard {
            Button { if fixture == nil { make(.main) } } label: {
                StillCardRow(label: "make a new key", value: "replaces this one", symbol: "key.horizontal", tint: .sky, needsKey: true, opens: true)
            }
            .buttonStyle(StillRowButtonStyle())
            .disabled(key.isAwaitingKey)
            .accessibilityIdentifier("key.replace")
            if offersSpareAndRecovery && spare {
                StillInsetHairline()
                Button { if fixture == nil { message = nil; confirmRemoval = .spare } } label: {
                    StillCardRow(label: "remove the spare", symbol: "minus", tint: .peach, needsKey: true, opens: true)
                }
                .buttonStyle(StillRowButtonStyle())
                .disabled(key.isAwaitingKey || key.pairingPending)
                .accessibilityIdentifier("key.remove-spare")
                // A photo spare can't be the only key (PhysicalUnlockCoordinator.spareIsPhotoKey).
                if !key.spareIsPhotoKey {
                    StillInsetHairline()
                    Button { if fixture == nil { message = nil; confirmRemoval = .primary } } label: {
                        StillCardRow(label: "keep only the spare", value: "removes the main key", symbol: "minus", tint: .peach, needsKey: true, opens: true)
                    }
                    .buttonStyle(StillRowButtonStyle())
                    .disabled(key.isAwaitingKey || key.pairingPending)
                    .accessibilityIdentifier("key.remove-main")
                }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if photoPairing {
            PhotoKeyPairingActions(model: photo, key: key)
        } else if pending {
            pendingActions
        } else if !paired {
            makeKeyButton
        }
    }

    @ViewBuilder private var pendingActions: some View {
        Button("test it") { Task { await key.verifyPairing() } }
            .buttonStyle(StillPrimaryButtonStyle())
            .disabled(key.isVerifyingPairing)
            .accessibilityIdentifier("key.test")
        Button("cancel") { key.finishPairingDisplay() }.buttonStyle(StillLinkButtonStyle())
    }

    private var makeKeyButton: some View {
        Button { if fixture == nil { make(.main) } } label: {
            Label("make key", systemImage: "key.horizontal")
        }
        .buttonStyle(StillPrimaryButtonStyle())
        .disabled(key.isAwaitingKey)
        .accessibilityIdentifier("key.make")
    }

    /// Make a key, or a spare. Where the photo key is offered, ask which kind first.
    private func make(_ purpose: PhotoKeyPairingModel.Purpose) {
        message = nil
        if PhotoKeyAvailability.offered(for: purpose) { chooseKind = purpose; return }
        Task { purpose == .spare ? await key.beginSparePairing() : await beginPairing() }
    }

    #if STILL_APP_STORE_V1
    private func deleteAnApp() {
        guard fixture == nil else { return }
        message = nil
        Task {
            if await lockdown.allowAppDeletion(using: key), let until = lockdown.appDeletionOpenUntil {
                message = "any app can be deleted till \(HomeCopy.time(until)), openbrick included. then deleting is blocked again."
            } else {
                message = lockdown.statusDetail
            }
        }
    }
    #endif

    /// Crossed asks for the current key only while protection is on (as before); the full app always
    /// asks for it when replacing a key (as its Settings key step did).
    private func beginPairing() async {
        message = nil
        #if STILL_APP_STORE_V1
        await key.beginPairing(protection: model.keyProtectedState)
        #else
        await key.beginPairing()
        #endif
    }
}

/// The lost key plan: off, on, waiting, or ready to pair a new key.
struct LostKeyScreen: View {
    @ObservedObject var key: PhysicalUnlockCoordinator
    @State private var confirmStart = false
    @State private var confirmCancel = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var fixture: KeyFixture? { KeyFixture.current }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            let phase = fixture?.phase ?? key.recovery.phase(at: RecoveryClock.now())
            page(phase)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { if fixture == nil { key.finishPairingDisplay() } }
        // Credits the time since the last look and keeps the notices in step, as the older card did.
        .task {
            guard fixture == nil else { return }
            while !Task.isCancelled {
                key.refreshRecovery()
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
        .confirmationDialog("cancel the wait?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("cancel the wait", role: .destructive) { key.cancelRecovery() }
            Button("keep waiting", role: .cancel) {}
        } message: { Text("the time waited so far is lost. asking again starts a new \(KeyRecoveryCard.waitAdjective) wait.") }
        .confirmationDialog("start the \(KeyRecoveryCard.waitAdjective) wait?", isPresented: $confirmStart, titleVisibility: .visible) {
            Button("start the wait") { Task { await key.requestRecovery() } }
            Button("keep my keys", role: .cancel) {}
        } message: {
            Text("you can pair a new key after \(KeyRecoveryCard.waitText). cancel any time; it can't be shortened. protection stays on the whole time.")
        }
    }

    @ViewBuilder private func page(_ phase: KeyRecoveryState.Phase) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
                OpenBrickHourglass(running: { if case .counting = phase { return true } else { return false } }())
                    .frame(width: 84, height: 84)
                    .frame(maxWidth: .infinity, minHeight: typeSize.isAccessibilitySize ? 140 : 190)
                    .background(StillDesign.Tint.lilac.background, in: RoundedRectangle(cornerRadius: StillDesign.Radius.stage, style: .continuous))
                    .padding(.bottom, StillDesign.Space.unit)
                switch phase {
                case .off:
                    Text("lost key plan.").stillDisplay()
                    lede("if every key is lost, wait \(KeyRecoveryCard.waitText), then pair a new one.")
                    StillCard {
                        HStack(spacing: StillDesign.Space.unit * 1.5) {
                            StillBadge(symbol: "hourglass", tint: .lilac)
                            StillSwitch("lost key plan", isOn: Binding(get: { false }, set: { on in if fixture == nil { key.setRecoveryEnabled(on) } })) {
                                Text("lost key plan")
                            }
                        }
                        .padding(.horizontal, StillDesign.Space.unit * 1.5)
                        .frame(minHeight: StillDesign.Space.cardRow)
                    }
                    promises
                case .idle:
                    Text("lost your key?").stillDisplay()
                    lede("wait \(KeyRecoveryCard.waitText), then pair a new one.")
                    promises
                case let .counting(remaining, endsAround):
                    Text(KeyCopy.remaining(remaining)).font(StillDesign.Typeface.figure).foregroundStyle(StillDesign.Colour.ink)
                        .accessibilityLabel("about \(KeyCopy.spoken(remaining)) left")
                    Text("until a new key.").stillDisplay()
                    lede("around \(endsAround.formatted(date: .abbreviated, time: .shortened)). protection stays on.")
                    note("if the clock is set back, the wait starts again.")
                case let .ready(closesAround):
                    Text("you can pair a new key.").stillDisplay()
                    lede("it replaces every old key. nothing turns off.")
                    note("open till around \(closesAround.formatted(date: .abbreviated, time: .shortened)), or until the phone restarts. after that, ask again.")
                    if fixture == nil && key.pairingPending { MediaKeyPairing(key: key) }
                }
                if let message = fixture == nil ? key.message : nil {
                    Text(message).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet).fixedSize(horizontal: false, vertical: true)
                }
                history
                Text("if the phone restarts during the wait, it may run longer.")
                    .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.bottom, StillDesign.Space.section)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: StillDesign.Space.unit) { actions(phase) }
                .padding(.horizontal, StillDesign.Space.margin)
                .padding(.vertical, StillDesign.Space.unit * 1.5)
                .background(StillDesign.Colour.paper)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint).fixedSize(horizontal: false, vertical: true)
    }

    private func lede(_ text: String) -> some View {
        Text(text).font(StillDesign.Typeface.lede).foregroundStyle(StillDesign.Colour.quiet).fixedSize(horizontal: false, vertical: true)
    }

    private var promises: some View {
        StillCard {
            StillCardRow(label: "protection stays on", symbol: "lock", tint: .sky)
            StillInsetHairline()
            StillCardRow(label: "cancel any time", symbol: "checkmark", tint: .mint)
        }
    }

    @ViewBuilder private func actions(_ phase: KeyRecoveryState.Phase) -> some View {
        switch phase {
        case .off:
            EmptyView()
        case .idle:
            Button("start the wait") { if fixture == nil { confirmStart = true } }
                .buttonStyle(StillPrimaryButtonStyle())
                .disabled(key.pairingPending)
                .accessibilityIdentifier("lost.start")
            Button("turn the plan off") { if fixture == nil { key.setRecoveryEnabled(false) } }.buttonStyle(StillLinkButtonStyle())
        case .counting:
            Button("cancel the wait") { if fixture == nil { confirmCancel = true } }
                .buttonStyle(StillSecondaryButtonStyle())
                .accessibilityIdentifier("lost.cancel")
        case .ready:
            if fixture == nil && key.pairingPending {
                Button("test it") { Task { await key.verifyPairing() } }
                    .buttonStyle(StillPrimaryButtonStyle())
                    .disabled(key.isVerifyingPairing)
                // Stops showing this code; the wait's result is kept.
                Button("cancel") { key.finishPairingDisplay() }.buttonStyle(StillLinkButtonStyle())
            } else {
                Button("make the new key") { if fixture == nil { key.beginRecoveryPairing() } }
                    .buttonStyle(StillPrimaryButtonStyle())
                    .disabled(key.pairingPending || key.isAwaitingKey)
                    .accessibilityIdentifier("lost.make")
                Button("cancel and keep my keys") { if fixture == nil { confirmCancel = true } }.buttonStyle(StillLinkButtonStyle())
            }
        }
    }

    /// Count-only, from the on-device event list.
    @ViewBuilder private var history: some View {
        let recovery = key.recovery
        if fixture == nil && !recovery.events.isEmpty {
            StillSectionLabel("on this phone").padding(.top, StillDesign.Space.unit)
            StillCard {
                StillCardRow(label: "asked for a new key", value: "\(recovery.count(of: .requested))")
                StillInsetHairline(inset: StillDesign.Space.unit * 1.5)
                StillCardRow(label: "cancelled", value: "\(recovery.count(of: .cancelled))")
                StillInsetHairline(inset: StillDesign.Space.unit * 1.5)
                StillCardRow(label: "new key after the wait", value: "\(recovery.count(of: .completed))")
            }
            if let last = recovery.events.last {
                note("last change \(last.at.formatted(date: .abbreviated, time: .shortened)). this stays on this phone.")
            }
        }
    }
}
#endif
