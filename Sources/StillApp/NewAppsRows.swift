import SwiftUI
import StillCore

// Build 4, part 2: the lock-down's install block (LockdownState.blockAppInstalls, off by default)
// and the 2-minute window the key opens (AppInstallWindow). Rows for settings › advanced, placed
// with one line next to "delete an app". Switching it on while locked is free; off needs a release.

#if os(iOS)
struct NewAppsRows: View {
    @ObservedObject var lockdown: ScreenTimeLockdown
    @ObservedObject var key: PhysicalUnlockCoordinator
    let fixtureLaunch: Bool
    /// The result line, shown where settings shows its messages.
    let say: (String) -> Void

    /// A fixture launch shows the rows as for a phone that hasn't switched it on, whatever this
    /// simulator has saved.
    private var blocking: Bool { !fixtureLaunch && lockdown.blockAppInstalls }
    private var locked: Bool { !fixtureLaunch && lockdown.locked }

    private var installUntil: Date? {
        guard !fixtureLaunch, let until = lockdown.appInstallOpenUntil, until > Date() else { return nil }
        return until
    }

    var body: some View {
        StillInsetHairline()
        HStack(spacing: StillDesign.Space.unit * 1.5) {
            StillBadge(symbol: "square.and.arrow.down", tint: .sky)
            StillSwitch("block new apps", isOn: Binding(get: { blocking }, set: { on in
                guard !fixtureLaunch else { return }
                lockdown.blockAppInstalls = on
                if lockdown.saveAppInstallChoice() {
                    if on && lockdown.locked { say("openbrick now asks iOS to block new installs while locked. your key lifts that for 2 minutes. iOS may also hide the App Store and hold back updates, openbrick's included.") }
                } else if on || !lockdown.locked {
                    // Switching on is free; refused only when the lock-down can't be read.
                    say(lockdown.locked ? "openbrick couldn’t read the lock-down, so nothing changed. it stays on."
                                        : "openbrick couldn’t read its saved settings, so nothing changed.")
                } else {
                    say("letting new apps in needs your key: turn protection off first.")
                }
            }), accessibilityHint: locked && blocking ? "needs your key" : nil) {
                HStack(spacing: StillDesign.Space.unit) {
                    Text("block new apps")
                    if locked && blocking { StillKeyGlyph() }
                }
            }
            // Switching it on while locked is free (#136); off is a release, which needs the key.
            .disabled(lockdown.busy || (locked && blocking))
            .accessibilityIdentifier("settings.advanced.block-installs")
        }
        .padding(.horizontal, StillDesign.Space.unit * 1.5)
        .frame(minHeight: StillDesign.Space.cardRow)
        if locked && blocking {
            StillInsetHairline()
            Button { installAnApp() } label: {
                StillCardRow(label: "install an app", value: installUntil.map { "till \(HomeCopy.time($0))" } ?? "",
                             symbol: "plus.app", tint: .sky, needsKey: true, opens: true)
            }
            .buttonStyle(StillRowButtonStyle())
            .disabled(lockdown.busy || key.isAwaitingKey || installUntil != nil)
            .accessibilityIdentifier("settings.advanced.install-app")
        }
    }

    private func installAnApp() {
        guard !fixtureLaunch else { return }
        Task {
            if await lockdown.allowAppInstall(using: key), let until = lockdown.appInstallOpenUntil {
                say("openbrick's install block is lifted till \(HomeCopy.time(until)). a tighten or strict hours still blocks installs.")
            } else {
                say(lockdown.statusDetail)
            }
        }
    }
}
#endif
