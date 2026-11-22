#if os(iOS)
import SwiftUI
import StillCore
#if canImport(FamilyControls)
import FamilyControls
#endif

// Protection group inside settings, open sky (docs/design/IA-2.md): the everyday controls of the
// lock-down sit directly in settings rather than behind a second page. Changing what's locked or
// switching off adult websites while locked is refused; turn off protection with your key first.
// Everything goes through ScreenTimeLockdown unchanged.

/// Synthetic settings state for simulator screenshots:
/// `--fixture-ui --screen "Settings" --fixture-state settings-locked|settings-advanced|settings-off|settings-no-st|settings-needs-you`.
/// Never used outside a fixture launch; it changes nothing.
struct SettingsSnapshot: Equatable {
    var lock = LockInput(screenTimeAllowed: true, appCount: 3, categoryCount: 1, keyPaired: true, locked: true)
    var adultWebsites = true
    var strict: StrictHours? = StrictHours(startMinute: 22 * 60, endMinute: 6 * 60,
                                           scope: TightenScope(allApps: true, blockWeb: true, denySiri: true))
    var tightened = false
    var spareKey = true
    var check: (closed: Int, total: Int)? = (7, 9)
    var advancedOpen = false

    static func == (a: SettingsSnapshot, b: SettingsSnapshot) -> Bool {
        a.lock == b.lock && a.adultWebsites == b.adultWebsites && a.strict == b.strict
            && a.tightened == b.tightened && a.spareKey == b.spareKey
            && a.check?.closed == b.check?.closed && a.check?.total == b.check?.total
            && a.advancedOpen == b.advancedOpen
    }
}

enum SettingsFixture {
    static let current: SettingsSnapshot? = {
        let arguments = CommandLine.arguments
        guard arguments.contains("--fixture-ui"), let index = arguments.firstIndex(of: "--screen"), arguments.count > index + 1,
              arguments[index + 1] == "Settings" else { return nil }
        let state = arguments.firstIndex(of: "--fixture-state").flatMap { arguments.count > $0 + 1 ? arguments[$0 + 1] : nil } ?? "settings-locked"
        var snapshot = SettingsSnapshot()
        switch state {
        case "settings-advanced":
            snapshot.advancedOpen = true
        case "settings-locked-no-websites":
            // Locked without the website filter: switching it on is free (#136).
            snapshot.adultWebsites = false
        case "settings-off":
            snapshot.lock.locked = false
            snapshot.strict = nil
            snapshot.spareKey = false
            snapshot.check = (4, 9)
        case "settings-needs-you":
            snapshot.lock.screenTimeAllowed = false
            snapshot.check = (3, 9)
        case "settings-no-st":
            snapshot.lock = LockInput(screenTimeAllowed: false, appCount: 0, categoryCount: 0, keyPaired: false, locked: false)
            snapshot.strict = nil
            snapshot.spareKey = false
            snapshot.check = (1, 9)
        default:
            break
        }
        return snapshot
    }()
}

struct ProtectionSettingsGroup: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var lockdown: ScreenTimeLockdown
    @ObservedObject var key: PhysicalUnlockCoordinator
    var fixture: SettingsSnapshot? = nil
    let openStrictHours: () -> Void
    /// The lock screen's switches (W3), beside strict hours. nil leaves the row out.
    var openLockScreen: (() -> Void)? = nil
    let openKey: () -> Void
    /// Called after allow changes Screen Time, so settings re-reads its check count.
    let onChange: () -> Void

    @State private var message: String?
    @State private var choosingApps = false
    @State private var tightenRevision = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    private var fixtureLaunch: Bool { fixture != nil || CommandLine.arguments.contains("--fixture-ui") }

    private var input: LockInput {
        if let fixture { return fixture.lock }
        #if canImport(FamilyControls)
        return LockInput(screenTimeAllowed: lockdown.isApproved, appCount: lockdown.selection.applicationTokens.count,
                         categoryCount: lockdown.selection.categoryTokens.count, keyPaired: key.configured, locked: lockdown.locked)
        #else
        return LockInput(keyPaired: key.configured, locked: lockdown.locked)
        #endif
    }

    private var websitesOn: Bool { fixture?.adultWebsites ?? lockdown.limitAdultWebsites }
    private var strictHours: StrictHours? { fixture != nil ? fixture?.strict : model.tighten.file.strict }
    private var hasSpare: Bool { fixture?.spareKey ?? key.hasSpare }

    var body: some View {
        let status = LockStatus.resolve(input)
        let _ = tightenRevision
        VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
            // At accessibility sizes the chip goes under the label, so neither wraps mid-word.
            let header = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            header {
                StillSectionLabel("protection")
                if !typeSize.isAccessibilitySize { Spacer(minLength: StillDesign.Space.unit) }
                // Whether protection is on, at a glance (docs/BRAND.md, status). Refused Screen Time
                // while locked means nothing is enforced, so it reads "needs you", never "locked".
                StillStatusChip(kind: input.locked ? (input.screenTimeAllowed ? .ink : .attention) : .off,
                                text: input.locked ? (input.screenTimeAllowed ? "locked" : "needs you") : "off")
                    .padding(.bottom, StillDesign.Space.unit)
                    .accessibilityLabel("protection \(input.locked ? (input.screenTimeAllowed ? "locked" : "needs you") : "off")")
                    .accessibilityIdentifier("settings.status")
            }
            StillCard {
                Button { if !fixtureLaunch { choosingApps = true } } label: {
                    StillCardRow(label: "what's locked", value: status.apps, symbol: "lock", tint: .sky,
                                 tone: input.hasSelection ? nil : StillDesign.Colour.attention,
                                 opens: input.screenTimeAllowed)
                }
                .buttonStyle(StillRowButtonStyle())
                // While locked, adding apps is free and removing one needs the key (#136):
                // ScreenTimeLockdown.saveSelection puts back a choice that drops anything.
                .disabled(!input.screenTimeAllowed)
                .accessibilityIdentifier("protection.apps")
                StillInsetHairline()
                HStack(spacing: StillDesign.Space.unit * 1.5) {
                    StillBadge(symbol: "globe", tint: .mint)
                    StillSwitch("adult websites", isOn: Binding(get: { websitesOn }, set: { on in
                        guard !fixtureLaunch else { return }
                        lockdown.limitAdultWebsites = on
                        if !lockdown.saveWebsiteFilterChoice() { message = "switching it off needs your key." }
                    }), accessibilityHint: input.locked && websitesOn ? "needs your key" : nil) {
                        HStack(spacing: StillDesign.Space.unit) {
                            Text("adult websites")
                            if input.locked && websitesOn { StillKeyGlyph() }
                        }
                    }
                    // Switching it on while locked is free (#136); off is a release, which needs the key.
                    .disabled(input.locked && websitesOn)
                    .accessibilityIdentifier("protection.websites")
                }
                .padding(.horizontal, StillDesign.Space.unit * 1.5)
                .frame(minHeight: StillDesign.Space.cardRow)
                StillInsetHairline()
                Button(action: openStrictHours) {
                    StillCardRow(label: "strict hours", value: strictHours.map(HomeCopy.window) ?? "off",
                                 symbol: "moon", tint: .lilac, opens: true)
                }
                .buttonStyle(StillRowButtonStyle())
                .accessibilityIdentifier("settings.strict")
                if let openLockScreen {
                    // W3's lock screen switches sit with strict hours, which they show (docs/LOCK-SCREEN.md).
                    StillInsetHairline()
                    Button(action: openLockScreen) {
                        StillCardRow(label: "lock screen", symbol: "lock.rectangle", tint: .sky, opens: true)
                    }
                    .buttonStyle(StillRowButtonStyle())
                    .accessibilityIdentifier("settings.lock-screen")
                }
                // W2 entry point: modes row sits between lock screen and your key once shipped, so lock screen
                // stays next to the strict hours it shows.
                StillInsetHairline()
                Button(action: openKey) {
                    StillCardRow(label: "your key", value: HomeCopy.keys(paired: input.keyPaired, spare: hasSpare),
                                 symbol: "key.horizontal", tint: .butter,
                                 tone: input.keyPaired ? nil : StillDesign.Colour.attention, opens: true)
                }
                .buttonStyle(StillRowButtonStyle())
                .accessibilityIdentifier("settings.key")
            }
            footer(input, status: status)
            if let message {
                // Refused access reads in attention (docs/BRAND.md), as in the protection check.
                Text(message)
                    .font(StillDesign.Typeface.note)
                    .foregroundStyle(StillDesign.Colour.attention)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.protection-message")
            }
        }
        .stillAnnounces(message)
        // Allowed later from iOS Settings: the refusal no longer holds.
        .onChange(of: input.screenTimeAllowed) { _, allowed in if allowed { message = nil } }
        .onReceive(model.tighten.objectWillChange) { _ in tightenRevision += 1 }
        #if canImport(FamilyControls)
        .familyActivityPicker(isPresented: $choosingApps, selection: Binding(get: { lockdown.selection }, set: { lockdown.selection = $0 }))
        .onChange(of: choosingApps) { _, presented in
            guard !presented, !fixtureLaunch else { return }
            message = lockdown.saveSelection() ? nil : "removing an app needs your key, so nothing changed. adding one is free."
        }
        #endif
    }

    /// One contextual footer line, shown only when something prevents changing protection.
    @ViewBuilder private func footer(_ input: LockInput, status: LockStatus) -> some View {
        if !input.screenTimeAllowed {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: StillDesign.Space.unit))
                : AnyLayout(HStackLayout(alignment: .center, spacing: StillDesign.Space.unit * 1.5))
            layout {
                // Locked with Screen Time withdrawn, iOS has dropped the shield: say so, in attention.
                Text(input.locked ? "\(status.headline) \(status.detail)" : "Screen Time isn't allowed.")
                    .font(StillDesign.Typeface.note)
                    .foregroundStyle(StillDesign.Colour.attention)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("allow") { allowScreenTime() }
                    .buttonStyle(StillMiniButtonStyle())
                    .disabled(lockdown.busy)
                    .accessibilityIdentifier("settings.allow-screen-time")
            }
        } else if input.locked {
            Text("adding is free. removing needs your key.")
                .font(StillDesign.Typeface.note)
                .foregroundStyle(StillDesign.Colour.faint)
                .fixedSize(horizontal: false, vertical: true)
        } else if !input.keyPaired {
            Text("make your key first.")
                .font(StillDesign.Typeface.note)
                .foregroundStyle(StillDesign.Colour.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func allowScreenTime() {
        guard !fixtureLaunch else { return }
        message = nil
        Task {
            await lockdown.requestAuthorization()
            if !lockdown.isApproved {
                message = "Screen Time wasn't allowed. nothing changed."
            } else if lockdown.locked {
                lockdown.applyLockdown(using: key)
            }
            onChange()
        }
    }
}
#endif
