#if os(iOS) && STILL_APP_STORE_V1
import SwiftUI
import StillCore
#if canImport(FamilyControls)
import FamilyControls
#endif

// The App Store v1 surface: a Screen Time lock for the apps you
// choose, turned off only with the physical key. It uses ScreenTimeLockdown and
// PhysicalUnlockCoordinator unchanged. Only the presentation is new. The state and its copy are
// LockStatus in StillCore, tested on Linux. This file compiles only in the Crossed scheme, and
// nothing here reaches the media filter, the URL filter, the browser or the network.

enum LockRoute: Hashable { case key, about }

/// Synthetic states for simulator screenshots: `--fixture-ui --screen "Lock home" --fixture-state lock-on`.
/// Never used outside a fixture launch, and never changes Screen Time or the Keychain.
struct LockFixture {
    let screen: String
    let state: String

    static let current: LockFixture? = {
        let arguments = CommandLine.arguments
        guard arguments.contains("--fixture-ui"), let index = arguments.firstIndex(of: "--screen"), arguments.count > index + 1,
              arguments[index + 1].hasPrefix("Lock ") else { return nil }
        var state = "lock-new"
        if let stateIndex = arguments.firstIndex(of: "--fixture-state"), arguments.count > stateIndex + 1 { state = arguments[stateIndex + 1] }
        return LockFixture(screen: arguments[index + 1], state: state)
    }()

    var route: LockRoute? {
        switch screen {
        case "Lock key": return .key
        case "Lock about": return .about
        default: return nil
        }
    }
    var showsUnlockPrompt: Bool { screen == "Lock unlock" }

    var input: LockInput {
        switch state {
        case "lock-on": return LockInput(screenTimeAllowed: true, appCount: 3, categoryCount: 1, keyPaired: true, locked: true)
        case "lock-ready": return LockInput(screenTimeAllowed: true, appCount: 3, categoryCount: 1, keyPaired: true)
        case "lock-apps": return LockInput(screenTimeAllowed: true, appCount: 3, categoryCount: 1)
        case "lock-attention": return LockInput(appCount: 3, categoryCount: 1, keyPaired: true, locked: true)
        default: return LockInput()
        }
    }

    /// The code drawn in the key screenshot. It is not a key: no phone has it paired.
    static let sampleKey = URL(string: "still://unlock/SAMPLE-NOT-A-KEY")!
}

/// The App Store v1 root: the lock home, the key and a short about page. Nothing else is reachable.
struct LockRoot: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) var scenePhase
    @State private var path: [LockRoute] = {
        if let route = LockFixture.current?.route { return [route] }
        return []
    }()
    @State private var fixturePrompt = LockFixture.current?.showsUnlockPrompt == true
    @AppStorage(SetupGate.completedKey) private var setupCompleted = false
    /// Decided once, when the root first appears (see MediaRoot).
    @State private var showingSetup: Bool?

    var body: some View {
        Group {
            if let setup = SetupFixture.current {
                SetupFlow(lockdown: model.lockdown, key: model.physicalUnlock, start: setup.step) {}
            } else if showingSetup == nil {
                StillDesign.Colour.paper.ignoresSafeArea()
            } else if showingSetup == true {
                SetupFlow(lockdown: model.lockdown, key: model.physicalUnlock) {
                    setupCompleted = true
                    showingSetup = false
                }
            } else {
                home
            }
        }
        .onAppear {
            if showingSetup == nil { showingSetup = SetupGate.needed(completed: setupCompleted, keyPaired: model.physicalUnlock.configured, locked: model.lockdown.locked) }
        }
    }

    private var home: some View {
        NavigationStack(path: $path) {
            ProtectionHome(lockdown: model.lockdown, key: model.physicalUnlock,
                           fixtureOverride: LockFixture.current.map { HomeSnapshot(lock: $0.input) }) { destination in
                switch destination {
                case .key: path.append(.key)
                default: path.append(.about)
                }
            }
                .navigationDestination(for: LockRoute.self) { route in
                    switch route {
                    case .key:
                        KeyScreen(key: model.physicalUnlock, lockdown: model.lockdown,
                                  fixtureOverride: LockFixture.current.map { KeyFixture(screen: "Key", state: $0.input.keyPaired ? "key-paired" : "key-new", lockedOverride: $0.input.locked) }) {}
                    case .about: LockAbout()
                    }
                }
        }
        .tint(StillDesign.Colour.ink)
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .sheet(isPresented: $fixturePrompt) { MediaUnlockPrompt(key: model.physicalUnlock) }
        .onChange(of: scenePhase) { _, phase in
            // Screen Time access can change in Settings while Crossed is in the background.
            if phase == .active { model.lockdown.refreshAuthorization() }
        }
    }
}

/// What Crossed does, what it keeps, the way out without a key, and the notices the binary owes.
struct LockAbout: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        MediaPage {
            Text("About OpenBrick").stillDisplay().padding(.top, StillDesign.Space.unit * 2)
            MediaProse("OpenBrick locks the apps you choose, using Screen Time. The lock turns off when you tap your key and come back after a 10-minute wait.")
            MediaProse("While the lock is on, iOS won't delete any app on this phone. That includes OpenBrick.")
            StillSectionLabel("Privacy").padding(.top, StillDesign.Space.section)
            MediaProse("OpenBrick collects nothing and sends nothing. This version doesn't use the network.")
            MediaProse("iOS doesn't tell OpenBrick which apps you chose. Your choice is saved on this phone, and OpenBrick only sees how many there are.")
            MediaProse("Your key is stored in this phone's Keychain. It isn't backed up or synced.")
            if let policy = Self.privacyPolicy {
                Button("Privacy policy") { openURL(policy) }.buttonStyle(StillLinkButtonStyle())
            }
            StillSectionLabel("If you lose your key").padding(.top, StillDesign.Space.section)
            MediaProse("Open Settings, then Screen Time, and turn off OpenBrick's access. iOS drops the lock, and you can make a new key.")
            MediaProse("That way out is always there. If OpenBrick keeps your Screen Time passcode and iOS asks for it, use Forgot Passcode? and your Apple Account.", quiet: true)
            StillSectionLabel("Acknowledgements").padding(.top, StillDesign.Space.section)
            MediaProse(Self.appleSampleNotice, quiet: true)
        } actions: {
            EmptyView()
        }
    }

    /// The hosted policy, set when archiving (CROSSED_PRIVACY_POLICY_URL). Guideline 5.1.1(i) wants the
    /// link inside the app as well as on the listing. It opens in Safari; Crossed itself requests nothing.
    static var privacyPolicy: URL? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "CrossedPrivacyPolicyURL") as? String,
              let url = URL(string: text), url.scheme == "https" else { return nil }
        return url
    }

    /// StillCore includes code from Apple's URL filter sample. Its notice must ship with every copy
    /// (LICENSES/Apple-URLFilter-Sample.txt, docs/LICENSING-AND-PROVENANCE.md).
    static let appleSampleNotice = """
    Portions of this app are from Apple sample code. Copyright © 2026 Apple Inc.

    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
    """
}
#endif
