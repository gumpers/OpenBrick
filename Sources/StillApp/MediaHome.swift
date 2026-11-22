import Combine
import Foundation
#if canImport(UIKit) && os(iOS)
import UIKit
#endif

#if os(iOS)
import SwiftUI
import StillCore
import UIKit

// The App Store home for the on-device media filter (docs/BRAND.md, "The home surface").
// The state and every sentence come from StillCore's MediaProtectionStatus; this file only lays them out.
// User-facing strings are collected in docs/COPY.md.

/// What the tunnel, the certificate check and the model report. The key and the settings come from AppModel.
struct MediaFilterRuntime: Equatable {
    var tunnel: MediaTunnelState = .notInstalled
    var certificate: MediaCertificateState = .missing
    var model: MediaModelState = .loading
    var counts = MediaCounts()
}

/// Where the media screens get their facts and send their requests. The packet tunnel doesn't exist
/// yet, so the app ships `UnconfiguredMediaFilterSource`, which always reports "not set up".
@MainActor protocol MediaFilterStatusSource: AnyObject {
    func runtime() async -> MediaFilterRuntime
    /// Make the CA and return the URL Safari should open to download it as a plain certificate
    /// file (StillCertificates.CertificateFile, docs/ON-DEVICE-MEDIA-FILTER.md 2.2). Never a
    /// configuration profile. Nil when this build can't.
    func prepareCertificateFile() async -> URL?
    /// Save the tunnel's VPN configuration. iOS shows its own "Add VPN configurations" prompt.
    func installFilter() async -> Bool
    func startFilter() async -> Bool
    func stopFilter() async
    /// The protection check: tunnel, trust, a test image hidden, a clean image shown, model ready.
    func runCheck() async -> MediaProtectionCheck
}

/// The stand-in until the tunnel lands. Nothing here changes the device.
@MainActor final class UnconfiguredMediaFilterSource: MediaFilterStatusSource {
    func runtime() async -> MediaFilterRuntime { MediaFilterRuntime() }
    func prepareCertificateFile() async -> URL? {
        // TODO(StillCertificates): generate the P-256 CA (Secure Enclave or ThisDeviceOnly Keychain),
        // serve CertificateFile (Still.cer, application/x-x509-ca-cert) once from a loopback listener
        // and return that URL. Save to Files is the fallback. No .mobileconfig in the App Store build.
        nil
    }
    func installFilter() async -> Bool {
        // TODO(tunnel): NETunnelProviderManager for the .media-tunnel extension, with NEOnDemandRuleConnect.
        false
    }
    func startFilter() async -> Bool { false }
    func stopFilter() async {}
    func runCheck() async -> MediaProtectionCheck {
        MediaProtectionCheck(tunnelRunning: false, certificateTrusted: false, testImageBlocked: false, cleanImageAllowed: false, modelWarm: false)
    }
}

/// Synthetic states for simulator screenshots: `--fixture-ui --screen "Media home" --fixture-state media-on`.
/// Never used outside a fixture launch, and never touches the device.
struct MediaFixture {
    let screen: String
    let state: String

    static let current: MediaFixture? = {
        let arguments = CommandLine.arguments
        guard arguments.contains("--fixture-ui"), let index = arguments.firstIndex(of: "--screen"), arguments.count > index + 1,
              arguments[index + 1].hasPrefix("Media ") else { return nil }
        var state = "media-new"
        if let stateIndex = arguments.firstIndex(of: "--fixture-state"), arguments.count > stateIndex + 1 { state = arguments[stateIndex + 1] }
        return MediaFixture(screen: arguments[index + 1], state: state)
    }()

    /// "Media setup 3" opens the onboarding at the certificate step.
    var setupStep: MediaSetupStep? {
        guard screen.hasPrefix("Media setup "), let number = Int(screen.dropFirst("Media setup ".count)) else { return nil }
        return MediaSetupStep(rawValue: number - 1)
    }
    var opensSettings: Bool { screen == "Media settings" }
    var keyPaired: Bool { state != "media-new" }

    var runtime: MediaFilterRuntime {
        let nine = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date())
        let counts = MediaCounts(images: 23, videos: 2, since: nine)
        switch state {
        case "media-on", "media-paused": return MediaFilterRuntime(tunnel: .running, certificate: .trusted, model: .warm, counts: counts)
        case "media-off": return MediaFilterRuntime(tunnel: .stopped, certificate: .trusted, model: .warm, counts: counts)
        case "media-attention": return MediaFilterRuntime(tunnel: .stopped, certificate: .installedUntrusted, model: .warm)
        default: return MediaFilterRuntime()
        }
    }
}

@MainActor final class FixtureMediaFilterSource: MediaFilterStatusSource {
    private let fixture: MediaFixture
    init(_ fixture: MediaFixture) { self.fixture = fixture }
    func runtime() async -> MediaFilterRuntime { fixture.runtime }
    func prepareCertificateFile() async -> URL? { nil }
    func installFilter() async -> Bool { false }
    func startFilter() async -> Bool { false }
    func stopFilter() async {}
    func runCheck() async -> MediaProtectionCheck {
        let on = fixture.state == "media-on"
        return MediaProtectionCheck(tunnelRunning: on, certificateTrusted: on || fixture.state == "media-off", testImageBlocked: on, cleanImageAllowed: on, modelWarm: true)
    }
}

/// Holds the latest runtime facts and runs the filter's actions. Every change to the policy goes
/// through `AppModel.updateMediaFilter`, which waits for the physical key when the change weakens it.
@MainActor final class MediaFilterStatusModel: ObservableObject {
    @Published private(set) var runtime = MediaFilterRuntime()
    @Published private(set) var now = Date()
    @Published private(set) var check = MediaProtectionCheck()
    @Published private(set) var busy = false
    /// A plain sentence after an action didn't work. Cleared by the next action.
    @Published var message: String?
    let source: any MediaFilterStatusSource
    let fixture: MediaFixture?

    init(source: any MediaFilterStatusSource, fixture: MediaFixture? = nil) {
        self.source = source
        self.fixture = fixture
    }

    static func make() -> MediaFilterStatusModel {
        if let fixture = MediaFixture.current { return MediaFilterStatusModel(source: FixtureMediaFilterSource(fixture), fixture: fixture) }
        return MediaFilterStatusModel(source: UnconfiguredMediaFilterSource())
    }

    func refresh() async {
        let next = await source.runtime()
        if next != runtime { runtime = next }
        now = Date()
    }

    func input(settings: MediaFilterSettings, keyPaired: Bool) -> MediaProtectionInput {
        MediaProtectionInput(tunnel: runtime.tunnel, certificate: runtime.certificate, keyPaired: self.keyPaired(keyPaired),
                             settings: settings, model: runtime.model, counts: runtime.counts)
    }

    // MARK: Actions

    /// Starting never needs the key.
    func start(_ model: AppModel) async {
        await perform {
            guard await model.updateMediaFilter({ $0.enabled = true; $0.pausedUntil = nil }) else { return }
            if !(await source.startFilter()) { message = "The filter didn't start. Check that OpenBrick's VPN is allowed in Settings › VPN, then try again." }
        }
    }

    func stop(_ model: AppModel) async {
        await perform {
            guard await model.updateMediaFilter({ $0.enabled = false; $0.pausedUntil = nil }) else { explainRefusal(model); return }
            await source.stopFilter()
        }
    }

    func pause(_ model: AppModel, minutes: Int) async {
        await perform {
            let until = Date().addingTimeInterval(TimeInterval(minutes * 60))
            if !(await model.updateMediaFilter({ $0.pausedUntil = until })) { explainRefusal(model) }
        }
    }

    func resume(_ model: AppModel) async {
        await perform { _ = await model.updateMediaFilter { $0.pausedUntil = nil } }
    }

    /// Lowering protection (removing an app, less strict, letting media through) waits for the key.
    func change(_ model: AppModel, _ edit: @escaping (inout MediaFilterSettings) -> Void) async {
        await perform { if !(await model.updateMediaFilter(edit)) { explainRefusal(model) } }
    }

    /// The key prompt explains a wrong or cancelled key itself. With no key paired there's no prompt, so say it here.
    private func explainRefusal(_ model: AppModel) {
        if !keyPaired(model.physicalUnlock.configured) {
            message = "That needs your key, and there isn't one yet. Pair one in Settings › Key."
        }
    }

    /// Fixtures stand in for a paired key so screenshots show the real states.
    func keyPaired(_ configured: Bool) -> Bool { fixture?.keyPaired ?? configured }

    func installFilter(_ model: AppModel) async {
        await perform {
            guard await source.installFilter() else {
                message = "This version of OpenBrick can't add the filter yet."
                return
            }
            _ = await model.updateMediaFilter { $0.enabled = true }
            _ = await source.startFilter()
        }
    }

    func prepareCertificate() async -> URL? {
        message = nil
        let url = await source.prepareCertificateFile()
        if url == nil { message = "This version of OpenBrick can't make the certificate yet." }
        return url
    }

    func runCheck() async {
        await perform { check = await source.runCheck() }
    }

    private func perform(_ work: () async -> Void) async {
        guard !busy else { return }
        busy = true
        message = nil
        await work()
        await refresh()
        busy = false
    }
}

enum MediaRoute: Hashable {
    case settings
    /// The onboarding from this step to the end.
    case setup(MediaSetupStep)
    /// One onboarding step on its own, from Settings or a home action.
    case step(MediaSetupStep)
    case advanced
    case legacy(Screen)
    case privacy
    case urlFilter
    case protectionCheck
    case lookBack
    /// The X and Instagram media filter's own page (MediaHome), in testing. Reached from Settings.
    case mediaFilter
    /// Strict hours on their own page (StrictHoursScreen.swift).
    case strictHours
    /// Your key, the spare and the lost key plan (KeyScreens.swift).
    case key
    case lostKey
    /// The X and Instagram media filter's settings (MediaSettings), in testing. Debug only since IA-2 step 2.
    case mediaSettings
    case about
    /// settings › advanced › Screen Time passcode (SettingsScreens.swift).
    case screenTimePasscode
    /// settings › advanced › X and Instagram: the media apps and the media gate (SettingsScreens.swift).
    case mediaApps
    /// settings › lock screen, beside strict hours: W3's switches (SettingsScreens.swift).
    case lockScreen
}

/// Whether the media home replaces the existing tabs: the iPhone Shield build, or a media fixture launch.
enum MediaSurface {
    static var isRoot: Bool { AppIdentity.isShield || MediaFixture.current != nil }
}

/// The Shield root opens on actual availability; setup fixtures remain explicitly opt-in.
struct MediaRoot: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) var scenePhase
    @StateObject private var status = MediaFilterStatusModel.make()
    @AppStorage(SetupGate.mediaSetupFinishedKey) private var setupFinished = false
    @State private var path: [MediaRoute] = {
        if MediaFixture.current?.opensSettings == true { return [.mediaSettings] }
        if SettingsFixture.current != nil { return [.settings] }
        return []
    }()
    @AppStorage(SetupGate.completedKey) private var setupCompleted = false
    /// Decided once, when the root first appears, so pairing a key part-way through first run
    /// doesn't pull the flow away before "lock it".
    @State private var showingSetup: Bool?
    @ObservedObject private var tightenEntry = TightenEntry.shared
    /// The delivery waiting for a pop (or, on a cold launch, the home) to finish.
    @State private var tightenDelivery: Task<Void, Never>?

    /// The component gallery (DesignGallery.swift). Debug builds only (STILL_DEVELOPER_TOOLS); a release build shows nothing here.
    private var galleryRequested: Bool { MediaFixture.current?.screen == "Media gallery" }

    private var onboardingStep: MediaSetupStep? {
        if let fixture = MediaFixture.current { return fixture.setupStep }
        // An incomplete media build opens on honest status, not a setup promise.
        return nil
    }

    var body: some View {
        Group {
            if galleryRequested {
                #if STILL_DEVELOPER_TOOLS
                if MediaFixture.current?.state == "shield" { ShieldPreview() } else if MediaFixture.current?.state == "brick-wall" { BrickWallGallery() } else if MediaFixture.current?.state == "brick-wall-frames" { BrickWallFramesGallery() } else { DesignGallery() }
                #endif
            } else if let setup = SetupFixture.current {
                SetupFlow(lockdown: model.lockdown, key: model.physicalUnlock, start: setup.step) {}
            } else if showingSetup == nil {
                StillDesign.Colour.paper.ignoresSafeArea()
            } else if showingSetup == true {
                SetupFlow(lockdown: model.lockdown, key: model.physicalUnlock) {
                    setupCompleted = true
                    showingSetup = false
                }
            } else if let step = onboardingStep {
                MediaOnboarding(start: step) { if MediaFixture.current == nil { setupFinished = true } }
            } else {
                NavigationStack(path: $path) {
                    rootPage
                        .navigationDestination(for: MediaRoute.self) { destination($0) }
                }
            }
        }
        .environmentObject(status)
        .onAppear {
            if showingSetup == nil { showingSetup = SetupGate.needed(completed: setupCompleted, keyPaired: model.physicalUnlock.configured, locked: model.lockdown.locked, mediaSetupFinished: setupFinished) }
            // A cold launch from the Control Center control: the request came before the root.
            answerTightenEntry()
        }
        .onChange(of: tightenEntry.request) { _, request in if request != nil { answerTightenEntry() } }
        // A push or leaving the foreground cancels a delivery still waiting.
        .onChange(of: path) { _, path in if !path.isEmpty { cancelTightenDelivery() } }
        .tint(StillDesign.Colour.ink)
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .animation(StillDesign.Motion.standard, value: onboardingStep)
        .alert("OpenBrick", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK") { model.notice = nil }
        } message: { Text(model.notice ?? "") }
        .task {
            while !Task.isCancelled {
                await status.refresh()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await status.refresh() }; answerTightenEntry() } else { cancelTightenDelivery() }
        }
    }

    /// Takes any tighten request (TightenEntry). It's dropped during setup and in fixture or preview
    /// sessions; otherwise the stack goes back to the home, and once any pop has finished the home's
    /// tighten button is asked to open its sheet.
    private func answerTightenEntry() {
        // Wait until the app is active and its first screen is decided; onAppear and the scene
        // phase change call this again. take() clears the request; the gate drops it if stale.
        guard tightenEntry.request != nil, showingSetup != nil, scenePhase == .active else { return }
        guard let requestedAt = tightenEntry.take() else { return }
        cancelTightenDelivery()
        let key = model.physicalUnlock
        var input = TightenEntryGate.Input(requestedAt: requestedAt, now: TightenEntry.uptime)
        #if STILL_APP_STORE_V1
        input.appStore = true
        #endif
        input.setupShowing = showingSetup != false || onboardingStep != nil
        input.preview = model.ephemeralForMediaChecks
        input.awaitingKey = key.isAwaitingKey
        input.pairingPending = key.pairingPending
        input.verifyingPairing = key.isVerifyingPairing
        input.alertShowing = model.notice != nil
        // Before the pop: popping would dismiss an open sheet or picker and lose what's in it.
        input.presented = TightenEntry.somethingPresented
        // Never take someone home for nothing. The home shows the button with a key, with an
        // unreadable tighten file, or, when Screen Time is allowed, while locked, tightened or in
        // strict hours (HomeState.resolve and ProtectionHome.actions); without Screen Time it's a
        // setup state. A tap opens it only when tightening is available and idle. The home redraws
        // every 30 s, so right at a boundary the two can disagree; the worst case is going home
        // and nothing opening.
        let tighten = model.tighten
        let homeShowsButton = key.configured || tighten.unreadable
            || (model.lockdown.isApproved && (model.lockdown.locked || tighten.active() != nil || tighten.strictOn()))
        input.buttonUnavailable = !homeShowsButton || !tighten.available || tighten.busy
        guard TightenEntryGate.decide(input) == .popAndDeliver else { return }
        path = []
        let model = model
        tightenDelivery = Task { @MainActor in
            // 0.45 s is a guess at how long a pop (or, on a cold launch, the home appearing) takes.
            // The second check is what makes a late delivery safe.
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled,
                  TightenEntryGate.mayDeliver(awaitingKey: key.isAwaitingKey, pairingPending: key.pairingPending,
                                              verifyingPairing: key.isVerifyingPairing, alertShowing: model.notice != nil,
                                              presented: TightenEntry.somethingPresented) else { return }
            TightenEntry.shared.deliver()
        }
    }

    private func cancelTightenDelivery() {
        tightenDelivery?.cancel()
        tightenDelivery = nil
    }

    /// The full app opens on protection (ProtectionHome). The media filter's page is one tap into
    /// Settings; its own fixtures (`Media home`, `Media settings`) still open on it for screenshots.
    @ViewBuilder private var rootPage: some View {
        if ProtectionCheckFixture.sample != nil {
            ProtectionCheckScreen(path: $path)
        } else if let keyFixture = KeyFixture.current {
            if keyFixture.screen == "Lost key" { LostKeyScreen(key: model.physicalUnlock) }
            else { KeyScreen(key: model.physicalUnlock, lockdown: model.lockdown) { path.append(.lostKey) } }
        } else if let fixture = MediaFixture.current, fixture.screen == "Media home" || fixture.opensSettings {
            MediaHome(key: model.physicalUnlock, path: $path)
        } else {
            ProtectionHome(lockdown: model.lockdown, key: model.physicalUnlock) { destination in
                switch destination {
                case .settings: path.append(.settings)
                case .strictHours, .tighten: path.append(.strictHours)
                case .key: path.append(.key)
                case .protectionCheck: path.append(.protectionCheck)
                }
            }
        }
    }

    @ViewBuilder private func destination(_ route: MediaRoute) -> some View {
        switch route {
        case .settings: SettingsScreen(lockdown: model.lockdown, key: model.physicalUnlock, path: $path)
        case .mediaSettings: MediaSettings(key: model.physicalUnlock, path: $path)
        case .about: AboutScreen()
        case .setup(let step): MediaOnboarding(start: step) { path.removeAll() }
        case .step(let step): MediaOnboarding(start: step, only: true) { if !path.isEmpty { path.removeLast() } }
        case .advanced:
            #if STILL_DEVELOPER_TOOLS
            MediaAdvanced(path: $path)
            #else
            EmptyView()
            #endif
        // The earlier screens, the old lock-down page included, are Debug only (IA-2 step 2b).
        // Developer › advanced and spikes opens them.
        #if STILL_DEVELOPER_TOOLS
        case .legacy(let screen): LegacyScreenHost(screen: screen)
        #else
        case .legacy: EmptyView()
        #endif
        case .privacy: PrivacyScreen()
        case .urlFilter:
            #if STILL_DEVELOPER_TOOLS
            MediaURLFilterSetup()
            #else
            EmptyView()
            #endif
        case .protectionCheck: ProtectionCheckScreen(path: $path)
        case .lookBack: LookBackScreen()
        case .mediaFilter: MediaHome(key: model.physicalUnlock, path: $path, embedded: true)
        case .strictHours: StrictHoursScreen(key: model.physicalUnlock)
        case .key: KeyScreen(key: model.physicalUnlock, lockdown: model.lockdown) { path.append(.lostKey) }
        case .lostKey: LostKeyScreen(key: model.physicalUnlock)
        case .screenTimePasscode: ScreenTimePasscodeScreen(lockdown: model.lockdown)
        case .mediaApps: MediaAppsScreen(lockdown: model.lockdown)
        case .lockScreen: LockScreenScreen()
        }
    }
}

/// A readable page with actions immediately after the content, reachable by scrolling at large text sizes.
struct MediaPage<Content: View, Actions: View>: View {
    private let content: Content
    private let actions: Actions

    init(@ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions) {
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                content
                // Left-aligned like the text above: the pill fills the width, the quiet links sit under its edge.
                VStack(alignment: .leading, spacing: StillDesign.Space.unit) { actions }
                    .padding(.top, StillDesign.Space.unit * 3.5)
            }
                .padding(.horizontal, StillDesign.Space.margin)
                .padding(.top, StillDesign.Space.unit * 3)
                .padding(.bottom, StillDesign.Space.section)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(StillDesign.Colour.paper, for: .navigationBar)
    }
}

/// A short line in the status colour, like the mark on the app icon. The headline carries the meaning.
struct MediaToneMark: View {
    let tone: MediaProtectionTone
    var body: some View {
        Rectangle().fill(tone.colour).frame(width: StillDesign.Space.unit * 3, height: 2).accessibilityHidden(true)
    }
}

/// The tone as a small shape, so the state never depends on hue alone: solid when filtering,
/// a ring with a centre when a step is waiting, two bars when paused, an empty ring when off.
struct MediaToneDot: View {
    let tone: MediaProtectionTone
    var body: some View {
        Group {
            switch tone {
            case .on:
                Circle().fill(tone.colour)
            case .attention:
                Circle().strokeBorder(tone.colour, lineWidth: 1.5).overlay(Circle().fill(tone.colour).padding(3.5))
            case .paused:
                HStack(spacing: 2.5) {
                    Capsule().fill(tone.colour).frame(width: 3)
                    Capsule().fill(tone.colour).frame(width: 3)
                }
            case .off:
                Circle().strokeBorder(tone.colour, lineWidth: 1.5)
            }
        }
        .frame(width: 10, height: 10)
        .accessibilityHidden(true)
    }
}

/// The state in two or three words. A label, not a button: it has no fill of its own beyond a status tint.
struct MediaStatusPill: View {
    let tone: MediaProtectionTone
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            MediaToneDot(tone: tone)
            Text(text).font(StillDesign.Typeface.label).foregroundStyle(StillDesign.Colour.ink)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(tone.colour.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// Shown only in a build compiled with `OPENBRICK_NAMED_COMPARISON` (see `OpenBrickLaunch`). Off by default.
struct MediaComparisonNote: View {
    var body: some View {
        if let lines = OpenBrickLaunch.namedComparison {
            VStack(alignment: .leading, spacing: StillDesign.Space.unit) {
                ForEach(lines, id: \.self) { line in
                    Text(line).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, StillDesign.Space.unit * 2)
            .accessibilityIdentifier("media.comparison")
        }
    }
}

extension MediaProtectionTone {
    var colour: Color {
        switch self {
        case .on: return StillDesign.Colour.on
        case .attention, .paused: return StillDesign.Colour.attention
        case .off: return StillDesign.Colour.off
        }
    }
}

/// Status first: what is and isn't happening, one primary action, then the quiet routes.
struct MediaHome: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var status: MediaFilterStatusModel
    @ObservedObject var key: PhysicalUnlockCoordinator
    @Binding var path: [MediaRoute]
    /// Pushed from Settings rather than shown as the root: a back button, no brand bar, no tighten.
    var embedded = false
    @State private var choosingPause = false
    private var unavailable: Bool { status.source is UnconfiguredMediaFilterSource }

    var body: some View {
        let input = status.input(settings: model.mediaFilter, keyPaired: key.configured)
        let current = MediaProtectionStatus.resolve(input, now: status.now)
        MediaPage {
            if !embedded {
            HStack(spacing: 10) {
                OpenBrickMark().frame(width: 28, height: 28)
                Text("OpenBrick")
                    .font(StillDesign.Typeface.title)
                    .tracking(-0.3)
                    .foregroundStyle(StillDesign.Colour.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { path.append(.settings) } label: {
                    Image(systemName: "gearshape")
                        .font(.body)
                        .foregroundStyle(StillDesign.Colour.ink)
                        .frame(width: 44, height: 44)
                        .overlay(Circle().strokeBorder(StillDesign.Colour.rule, lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
                .accessibilityIdentifier("media.home.settings")
            }
            }
            if CommandLine.arguments.contains("--fixture-ui") {
                Label("UI preview · simulated state", systemImage: "eye")
                    .font(StillDesign.Typeface.note)
                    .foregroundStyle(StillDesign.Colour.quiet)
                    .padding(.top, StillDesign.Space.unit * 2)
            }
            MediaStatusPill(tone: unavailable ? .off : current.tone,
                            text: unavailable ? "Not filtering" : statusLabel(current.tone))
                .accessibilityIdentifier("media.home.status")
                .padding(.top, StillDesign.Space.section)
            // The headline is always a true sentence about this phone, never a promise.
            Text(unavailable ? "Explicit media in X isn't blocked yet." : current.headline)
                .stillDisplay()
                .padding(.top, StillDesign.Space.unit * 2)
            Text(unavailable
                 ? "OpenBrick is being built to block explicit photos and videos inside the official X app, on this phone. This build doesn't filter anything."
                 : current.detail)
                .font(StillDesign.Typeface.body)
                .foregroundStyle(StillDesign.Colour.quiet)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, StillDesign.Space.unit * 1.5)
            VStack(spacing: 0) {
                StillHairline()
                if unavailable {
                    StillRow(label: "X media filter", value: "In development")
                    StillRow(label: "Instagram", value: "Only when verified")
                    StillRow(label: "Your key", value: key.configured ? "Paired" : "Not paired",
                             tone: key.configured ? nil : StillDesign.Colour.attention)
                } else {
                    StillRow(label: "Certificate", value: current.certificate, tone: input.certificate == .trusted ? nil : StillDesign.Colour.attention)
                    StillRow(label: "Key", value: current.key, tone: input.keyPaired ? nil : StillDesign.Colour.attention)
                    StillRow(label: "Model", value: current.model, tone: input.model == .unavailable ? StillDesign.Colour.off : nil)
                }
            }
            .padding(.top, StillDesign.Space.unit * 3.5)
        } actions: {
            if unavailable {
                Button { path.append(.step(.key)) } label: {
                    HStack {
                        Text(key.configured ? "View your key" : "Set up your key")
                        Spacer()
                        Image(systemName: "arrow.right").accessibilityHidden(true)
                    }
                }
                .buttonStyle(StillPrimaryButtonStyle())
                .accessibilityIdentifier("media.home.setup-key")
                Text("Pairing a key doesn't turn on filtering. No account to make: bring your own NFC tag or a printed QR.")
                    .font(StillDesign.Typeface.note)
                    .foregroundStyle(StillDesign.Colour.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, StillDesign.Space.unit)
                Button("Protection tools") { path.append(.settings) }
                    .buttonStyle(StillLinkButtonStyle())
                    .accessibilityIdentifier("media.home.tools")
                StillHairline().padding(.top, StillDesign.Space.unit)
            } else if let primary = current.primary {
                Button { perform(primary.kind, input: input) } label: {
                    HStack(spacing: StillDesign.Space.unit) {
                        Text(primary.title)
                        // Pausing asks for the key; the button says so before the prompt does.
                        if primary.needsKey { Image(systemName: "key").accessibilityHidden(true) }
                    }
                }
                .buttonStyle(StillPrimaryButtonStyle())
                .disabled(status.busy || key.isAwaitingKey)
                .accessibilityIdentifier("media.home.primary")
            }
            Button("Protection check") { path.append(.protectionCheck) }
                .buttonStyle(StillLinkButtonStyle())
                .accessibilityIdentifier("media.home.protection-check")
            if let message = status.message {
                Text(message).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            if !embedded { TightenNowControls(tighten: model.tighten, key: key) }  // F4 (Tighten.swift)
        }
        .toolbar(embedded ? .visible : .hidden, for: .navigationBar)
        .navigationTitle(embedded ? "X and Instagram" : "")
        .confirmationDialog("Pause filtering?", isPresented: $choosingPause, titleVisibility: .visible) {
            Button("15 minutes") { Task { await status.pause(model, minutes: 15) } }
            Button("1 hour") { Task { await status.pause(model, minutes: 60) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll need your key. \(pausedApps(input)) as normal until the time is up.")
        }
    }

    /// "X loads" or "X and Instagram load", from the apps actually being filtered.
    private func pausedApps(_ input: MediaProtectionInput) -> String {
        let platforms = input.settings.platforms
        guard !platforms.isEmpty else { return "Media loads" }
        return "\(MediaProtectionStatus.appList(platforms)) \(platforms.count == 1 ? "loads" : "load")"
    }

    private func statusLabel(_ tone: MediaProtectionTone) -> String {
        switch tone {
        case .on: return "Filtering on"
        case .paused: return "Paused"
        case .attention: return "Setup needed"
        case .off: return "Filtering off"
        }
    }

    private func perform(_ kind: MediaPrimaryAction.Kind, input: MediaProtectionInput) {
        switch kind {
        case .start: Task { await status.start(model) }
        case .continueSetup: path.append(.setup(MediaSetupStep.resume(for: input)))
        case .pairKey: path.append(.step(.key))
        case .openCertificateSettings: path.append(.step(.certificate))
        case .pauseWithKey: choosingPause = true
        case .resume: Task { await status.resume(model) }
        }
    }
}
#endif

// Outside the iOS-only block: TightenNowControls (Tighten.swift) reads it on every platform.
/// The one in-app way to ask for the tighten sheet from outside the app's own buttons: W3's
/// Control Center control runs an argument-free App Intent (`OpenTightenIntent`) whose `perform()`
/// calls `open()`. It is never a URL (`onOpenURL` stays the key's path), and it never tightens,
/// chooses or extends anything: only the sheet does that, after a tap. Agreed with W2 and W3,
/// 20 November 2026.
///
/// `MediaRoot` takes every request once the app is active and its first screen is decided, and
/// StillCore's `TightenEntryGate` decides: drop it (stale, Crossed, setup, a preview, no tighten
/// button on the home or one that couldn't open, a key prompt or pairing, an alert, or anything
/// presented), or go back to the home. After the pop the gate
/// checks again before `deliver()`; a new request, a push or leaving the foreground cancels that.
/// The home's tighten button opens its sheet on a delivery only if a tap would
/// (`TightenNowControls`, `answersEntry`).
@MainActor final class TightenEntry: ObservableObject {
    static let shared = TightenEntry()
    private init() {}
    /// When `open()` was called, in seconds of system uptime (StillCore's TightenEntryGate decides
    /// freshness from it, so setting the clock can't change it). Cleared by `take()`.
    @Published private(set) var request: TimeInterval?
    /// One per request that reached the home; the tighten button answers each at most once. The
    /// app has a single scene, so one shared delivery is enough.
    @Published private(set) var delivery: UUID?

    nonisolated static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func open(now: TimeInterval = TightenEntry.uptime) { request = now }

    /// Clears a pending request and returns when it was made; nil if there wasn't one.
    func take() -> TimeInterval? {
        guard let request else { return nil }
        self.request = nil
        return request
    }

    func deliver() { delivery = UUID() }

    /// Whether anything (a sheet, picker, alert or key prompt) is presented over the app's window.
    /// A delivery then does nothing: two modals can't share a presenter.
    static var somethingPresented: Bool {
        #if canImport(UIKit) && os(iOS)
        // Every window of every foreground scene, not just the key one: no window may be key yet
        // on a cold launch, and being cautious here costs nothing.
        return UIApplication.shared.connectedScenes
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .contains { $0.rootViewController?.presentedViewController != nil }
        #else
        return false
        #endif
    }
}
