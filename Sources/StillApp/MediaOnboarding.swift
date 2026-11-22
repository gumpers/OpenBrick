#if os(iOS)
import SwiftUI
import StillCore
import UIKit
#if canImport(FamilyControls)
import FamilyControls
#endif

// Six short steps (docs/ON-DEVICE-MEDIA-FILTER.md, section 5), each with one primary action and the
// reason first. The key comes second so it's paired before anything can be switched off.
// User-facing strings are collected in docs/COPY.md.

/// The onboarding from `start` to the end, or a single step when `only` is set (from Settings or a home action).
struct MediaOnboarding: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var status: MediaFilterStatusModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let only: Bool
    let finish: () -> Void
    @State private var step: MediaSetupStep
    @State private var choosingApps = false

    init(start: MediaSetupStep, only: Bool = false, finish: @escaping () -> Void) {
        self.only = only
        self.finish = finish
        _step = State(initialValue: start)
    }

    var body: some View {
        MediaPage {
            if only {
                Spacer().frame(height: StillDesign.Space.unit * 2)
            } else {
                MediaStepProgress(step: step)
            }
            if CommandLine.arguments.contains("--fixture-ui") {
                Label("UI preview · simulated state", systemImage: "eye")
                    .font(StillDesign.Typeface.note)
                    .foregroundStyle(StillDesign.Colour.quiet)
                    .padding(.bottom, StillDesign.Space.unit * 2)
            }
            Group {
                switch step {
                case .still: MediaWelcomeStep(unavailable: unavailable)
                case .key: MediaKeyStep(key: model.physicalUnlock, unavailable: unavailable)
                case .certificate: MediaCertificateStep(certificate: status.runtime.certificate)
                case .filter: MediaFilterStep(tunnel: status.runtime.tunnel, apps: apps)
                case .keepOn: MediaKeepOnStep(lockdown: model.lockdown, apps: apps)
                case .check:
                    MediaCheckStep(check: status.check)
                    // A full setup ends on the protection check. Its fixes are on the home's
                    // Protection check, so nothing here leads out of setup.
                    if !only {
                        StillSection("Protection check") {
                            ProtectionCheckSection(opens: []) { _ in }
                                .padding(.top, StillDesign.Space.unit * 2)
                        }
                    }
                }
            }
            .id(step)
            .transition(.opacity)
            if let message = status.message {
                MediaProse(message, quiet: true)
            }
        } actions: {
            // Always after the content, so the screen reads top to bottom and ends on its one action.
            MediaStepActions(step: step, only: only, apps: apps, key: model.physicalUnlock, lockdown: model.lockdown,
                             choosingApps: $choosingApps, advance: advance, back: back)
        }
        .navigationTitle(step == .key ? "Your key" : "Setup")
        .toolbar(.visible, for: .navigationBar)
        .animation(reduceMotion ? nil : StillDesign.Motion.standard, value: step)
        #if canImport(FamilyControls)
        .familyActivityPicker(isPresented: $choosingApps, selection: Binding(get: { model.lockdown.selection }, set: { model.lockdown.selection = $0 }))
        .onChange(of: choosingApps) { _, presented in if !presented { model.lockdown.saveSelection() } }
        #endif
    }

    /// True while the shipped stand-in source is in place: nothing here can filter yet, and the copy says so.
    private var unavailable: Bool { status.source is UnconfiguredMediaFilterSource }

    /// "X", or "X and Instagram" when both are in the saved policy. The copy names what is actually filtered.
    private var apps: String {
        let platforms = model.mediaFilter.platforms
        return platforms.isEmpty ? "the apps you filter" : MediaProtectionStatus.appList(platforms)
    }

    private func advance() {
        status.message = nil
        guard !only, let next = MediaSetupStep(rawValue: step.rawValue + 1) else { finish(); return }
        step = next
    }

    private func back() {
        status.message = nil
        if let previous = MediaSetupStep(rawValue: step.rawValue - 1) { step = previous }
    }
}

/// One primary action and at most one plain link, chosen from the step and what's already done.
private struct MediaStepActions: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var status: MediaFilterStatusModel
    @Environment(\.openURL) private var openURL
    let step: MediaSetupStep
    let only: Bool
    let apps: String
    @ObservedObject var key: PhysicalUnlockCoordinator
    @ObservedObject var lockdown: ScreenTimeLockdown
    @Binding var choosingApps: Bool
    let advance: () -> Void
    let back: () -> Void

    var body: some View {
        primary
        secondary
    }

    private var doneTitle: String { only ? "Done" : "Continue" }

    @ViewBuilder private var primary: some View {
        switch step {
        case .still:
            button("Start with your key", action: advance)
        case .key:
            if key.pairingPending {
                button("Check the key") { Task { await key.verifyPairing() } }
            } else if !key.configured {
                button("Make a key") { Task { await key.beginPairing() } }
            } else {
                button(doneTitle, action: advance)
            }
        case .certificate:
            switch status.runtime.certificate {
            case .missing:
                button("Get the certificate") {
                    Task { if let url = await status.prepareCertificate() { openURL(url) } }
                }
            case .installedUntrusted:
                // iOS has no public link to Certificate Trust Settings; this opens the Settings app.
                button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            case .trusted:
                button(doneTitle, action: advance)
            }
        case .filter:
            if status.runtime.tunnel == .notInstalled {
                button("Allow the filter") { Task { await status.installFilter(model) } }
            } else {
                button(doneTitle, action: advance)
            }
        case .keepOn:
            if !lockdown.isApproved {
                button("Allow Screen Time") { Task { await lockdown.requestAuthorization() } }.disabled(lockdown.busy)
            } else if !lockdown.hasSelection {
                button("Choose \(apps)") { choosingApps = true }
            } else {
                // TODO(S5): shield the chosen apps only while the filter is off, and protect Still from
                // deletion while it's on. The existing lock-down shields them all the time, so it isn't applied here.
                button(doneTitle, action: advance)
            }
        case .check:
            if !status.check.hasRun {
                button("Run the check") { Task { await status.runCheck() } }
            } else if status.check.passed {
                button("Done", action: advance)
            } else {
                button("Run it again") { Task { await status.runCheck() } }
            }
        }
    }

    @ViewBuilder private var secondary: some View {
        if step == .key && key.pairingPending {
            link("Cancel") { key.finishPairingDisplay() }
        } else if step == .key && !key.configured {
            link("Skip for now", action: advance)
        } else if step == .key && only {
            // Making a new key asks for the current one first (PhysicalUnlockCoordinator.beginPairing).
            link("Make a new key") { Task { await key.beginPairing() } }
        } else if step == .keepOn && !(lockdown.isApproved && lockdown.hasSelection) {
            link("Skip for now", action: advance)
        } else if !only && step == .certificate && status.runtime.certificate != .trusted {
            // The home says what's left and offers "Continue setup", so skipping never strands anyone.
            link("Skip for now", action: advance)
        } else if !only && step == .filter && status.runtime.tunnel == .notInstalled {
            link("Skip for now", action: advance)
        } else if step == .check && status.check.hasRun && !status.check.passed {
            link("Finish anyway", action: advance)
        } else if !only && step != .still {
            link("Back", action: back)
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(StillPrimaryButtonStyle())
            .disabled(status.busy || key.isAwaitingKey)
            .accessibilityIdentifier("media.setup.primary")
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(StillLinkButtonStyle())
    }
}

// MARK: - Pieces

/// A paragraph of body text, 16 pt below the one before.
struct MediaProse: View {
    private let text: Text
    private let quiet: Bool

    init(_ string: String, quiet: Bool = false) {
        text = Text(string)
        self.quiet = quiet
    }

    init(_ text: Text, quiet: Bool = false) {
        self.text = text
        self.quiet = quiet
    }

    var body: some View {
        text
            .font(quiet ? StillDesign.Typeface.note : StillDesign.Typeface.body)
            .foregroundStyle(quiet ? StillDesign.Colour.quiet : StillDesign.Colour.ink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, StillDesign.Space.unit * 2)
    }
}

/// A numbered instruction with its figure in the margin.
private struct MediaNumbered: View {
    let number: Int
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: StillDesign.Space.unit * 2) {
            Text("\(number)").font(StillDesign.Typeface.figures).foregroundStyle(StillDesign.Colour.quiet).accessibilityHidden(true)
            Text(text).font(StillDesign.Typeface.body).foregroundStyle(StillDesign.Colour.ink).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, StillDesign.Space.unit * 1.5)
        .accessibilityElement(children: .combine)
    }
}

/// Live rows under a step, with a hairline above the first.
private struct MediaStatusRows<Rows: View>: View {
    private let rows: Rows
    init(@ViewBuilder rows: () -> Rows) { self.rows = rows() }
    var body: some View {
        VStack(spacing: 0) {
            StillHairline()
            rows
        }
        .padding(.top, StillDesign.Space.section)
    }
}

private func domain(_ name: String) -> Text {
    Text(verbatim: name).font(StillDesign.Typeface.code)
}

/// Where you are in setup: six short segments and the count in words.
private struct MediaStepProgress: View {
    let step: MediaSetupStep
    private var total: Int { MediaSetupStep.allCases.count }

    var body: some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
            HStack(spacing: 4) {
                ForEach(0..<total, id: \.self) { index in
                    Capsule().fill(index <= step.rawValue ? StillDesign.Colour.ink : StillDesign.Colour.rule).frame(height: 3)
                }
            }
            Text("\(step.rawValue + 1) of \(total)")
                .font(StillDesign.Typeface.figures)
                .foregroundStyle(StillDesign.Colour.quiet)
        }
        .padding(.top, StillDesign.Space.unit)
        .padding(.bottom, StillDesign.Space.unit * 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(step.rawValue + 1) of \(total)")
    }
}

// MARK: - Steps

private struct MediaWelcomeStep: View {
    let unavailable: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Made for the official X app.").stillDisplay()
            MediaProse("OpenBrick is made to block explicit photos and videos inside the official X app, on this phone. There is no account to create.")
            if unavailable {
                MediaProse("That filter isn't in this build yet. You can pair your key now; pairing a key doesn't turn on filtering.")
            } else {
                MediaProse("Setup is a key you hold, a certificate, the filter itself, then a check that it works.")
            }
            MediaProse("Instagram is added only when it's verified.", quiet: true)
            #if STILL_DEVELOPER_TOOLS
            MediaComparisonNote()
            #endif
        }
    }
}

private struct MediaKeyStep: View {
    @ObservedObject var key: PhysicalUnlockCoordinator
    let unavailable: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if key.pairingPending {
                // The code is on screen: keep the page short so the copy actions and the check stay in reach.
                Text("Copy it, then check it.").stillDisplay()
            } else {
                Text("A key you hold.").stillDisplay()
                MediaProse("Your key is an NFC tag you supply or a QR code you print. Make one here, copy it, then read the copy back to finish pairing.")
                OpenBrickKeyFigure().padding(.top, StillDesign.Space.unit * 3)
                MediaProse("Changing a protected setting asks for this key. Face ID and your passcode can't replace it.", quiet: true)
            }
            // PR #1's pairing logic in the media style: make, copy (NFC or print), then check the copy.
            MediaKeyPairing(key: key)
            if unavailable && !key.configured && !key.pairingPending {
                MediaProse("Pairing a key doesn't turn on any filter. Media filtering is still in development.", quiet: true)
            }
        }
    }
}

private struct MediaCertificateStep: View {
    let certificate: MediaCertificateState
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Trust OpenBrick's certificate").stillDisplay()
            MediaProse("X sends its photos and videos encrypted. To check one, OpenBrick has to open it, so it makes a certificate on this phone.")
            MediaProse(Text("It only works for \(domain("twimg.com")), which is X, and for \(domain("cdninstagram.com")) and \(domain("fbcdn.net")). It can't open your bank, your email or anything else, and it never leaves this phone."))
            MediaProse("The last two are Instagram's media addresses. They are in the certificate, but Instagram support isn't verified.", quiet: true)
            MediaProse("iOS needs two things from you in Settings:")
            MediaNumbered(number: 1, text: "Install it. Open Settings and tap Profile Downloaded near the top. iOS lists certificates there too.")
            MediaNumbered(number: 2, text: "Turn on trust. Go to General › About › Certificate Trust Settings and switch on Still on-device filter.")
            MediaProse("It's called Still on-device filter. If you remove it later, filtered photos and videos stop loading while the filter is on.", quiet: true)
            MediaStatusRows {
                StillRow(label: "Certificate", value: MediaProtectionStatus.certificateValue(certificate),
                         tone: certificate == .trusted ? StillDesign.Colour.on : StillDesign.Colour.attention)
            }
        }
    }
}

private struct MediaFilterStep: View {
    let tunnel: MediaTunnelState
    let apps: String
    private var value: String {
        switch tunnel {
        case .notInstalled: return "Not added yet"
        case .stopped: return "Added, not running"
        case .starting: return "Starting"
        case .running: return "Running"
        case .failed: return "Stopped with an error"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Allow the filter").stillDisplay()
            MediaProse("iOS will call this a VPN. Only \(apps) media goes through it, and the checking happens on this phone.")
            MediaProse("It doesn't hide where you are or change how other apps connect. Everything else goes straight to the internet, as it does now.")
            MediaProse("Next, iOS asks to add a VPN configuration. Tap Allow, then enter your passcode.")
            MediaStatusRows {
                StillRow(label: "Filter", value: value, tone: tunnel == .running ? StillDesign.Colour.on : StillDesign.Colour.attention)
            }
        }
    }
}

private struct MediaKeepOnStep: View {
    @ObservedObject var lockdown: ScreenTimeLockdown
    let apps: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Keep it on").stillDisplay()
            MediaProse("If the filter stops, OpenBrick closes \(apps) until it's running again. It uses Screen Time for this.")
            MediaProse("Screen Time also stops apps being deleted from this phone, so OpenBrick can't be removed on a whim.")
            MediaProse("iOS will ask for Screen Time permission. Then choose \(apps), so OpenBrick knows what to close.")
            MediaProse("Later, under App lock, OpenBrick can make a Screen Time passcode that only your key shows.", quiet: true)
            MediaStatusRows {
                StillRow(label: "Screen Time", value: lockdown.isApproved ? "Allowed" : "Not allowed yet",
                         tone: lockdown.isApproved ? StillDesign.Colour.on : StillDesign.Colour.attention)
                StillRow(label: "Apps to close", value: lockdown.hasSelection ? "Chosen" : "None yet",
                         tone: lockdown.hasSelection ? StillDesign.Colour.on : StillDesign.Colour.attention)
                CommitmentReasonRow()
            }
            MediaProse("Your reason is optional. OpenBrick shows it when a blocked app or website is opened.", quiet: true)
        }
        .onAppear { lockdown.refreshAuthorization() }
    }
}

private struct MediaCheckStep: View {
    let check: MediaProtectionCheck
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Check it works").stillDisplay()
            MediaProse("OpenBrick sends a test image it should hide, and a clean one it should show, through the real filter.")
            MediaStatusRows {
                ForEach(check.rows, id: \.label) { row in
                    StillRow(label: row.label, value: row.value, tone: row.passed.map { $0 ? StillDesign.Colour.on : StillDesign.Colour.off })
                }
            }
            MediaProse(check.summary, quiet: !check.hasRun || check.passed)
        }
    }
}
#endif
