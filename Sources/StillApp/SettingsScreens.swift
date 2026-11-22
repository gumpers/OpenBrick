#if os(iOS)
import SwiftUI
import StillCore
#if canImport(FamilyControls)
import FamilyControls
#endif

// Settings, about and privacy, open sky (docs/design/IA-2.md): one level below home, three labelled
// groups (protection, you, more) and an advanced disclosure row for rare controls. Developer and
// spike tools appear only in Debug builds (STILL_DEVELOPER_TOOLS).

struct SettingsScreen: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var lockdown: ScreenTimeLockdown
    @ObservedObject var key: PhysicalUnlockCoordinator
    @Binding var path: [MediaRoute]
    var fixtureOverride: SettingsSnapshot? = nil

    @State private var showingAdvanced = false
    @State private var confirmingOff = false
    @State private var message: String?
    @State private var check: (closed: Int, total: Int)?
    @State private var tightenRevision = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var fixture: SettingsSnapshot? { fixtureOverride ?? SettingsFixture.current }
    private var fixtureLaunch: Bool { fixture != nil || CommandLine.arguments.contains("--fixture-ui") }
    private var isLocked: Bool { fixture?.lock.locked ?? lockdown.locked }
    private var canDeleteAnApp: Bool {
        if let fixture { return fixture.lock.locked || fixture.tightened || fixture.strict != nil }
        return lockdown.locked || model.tighten.active() != nil || model.tighten.file.strict != nil
    }
    private var deleteWindowUntil: Date? {
        guard !fixtureLaunch, let until = lockdown.appDeletionOpenUntil, until > Date() else { return nil }
        return until
    }
    private var displayedCheck: (closed: Int, total: Int)? { fixture != nil ? fixture?.check : check }
    private var checkValue: String { displayedCheck.map { "\($0.closed) of \($0.total)" } ?? "" }
    private var checkTone: Color? {
        guard let displayedCheck, displayedCheck.closed < displayedCheck.total else { return nil }
        return StillDesign.Colour.attention
    }
    /// The Screen Time passcode's state in two words, from the same reading the protection check uses.
    private var passcodeValue: String {
        if fixture != nil { return "kept" }
        switch ProtectionCheckSnapshot.passcode(model.passcodeVault.phase) {
        case .kept: return "kept"
        case .shownNotConfirmed: return "not confirmed"
        case .empty: return "none"
        case .unreadable: return "can’t read"
        }
    }
    /// No passcode, or one not yet typed into Settings, is an open gap in the protection check too.
    private var passcodeTone: Color? {
        guard fixture == nil else { return nil }
        switch ProtectionCheckSnapshot.passcode(model.passcodeVault.phase) {
        case .empty, .shownNotConfirmed: return StillDesign.Colour.attention
        case .kept, .unreadable: return nil
        }
    }
    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        let _ = tightenRevision
        let deleteValue = deleteWindowUntil.map { "till \(HomeCopy.time($0))" } ?? ""
        ScrollView {
            VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
                ProtectionSettingsGroup(lockdown: lockdown, key: key, fixture: fixture,
                                        openStrictHours: { path.append(.strictHours) },
                                        openLockScreen: { path.append(.lockScreen) },
                                        openKey: { path.append(.key) },
                                        onChange: refresh)

                StillSectionLabel("you").padding(.top, StillDesign.Space.unit)
                StillCard {
                    CommitmentReasonCardRow()
                    StillInsetHairline()
                    row("look back", "last 7 days", "calendar", .sky, id: "settings.lookback") { path.append(.lookBack) }
                }

                StillSectionLabel("more").padding(.top, StillDesign.Space.unit)
                StillCard {
                    row("protection check", checkValue, "checkmark", .mint, tone: checkTone, id: "settings.check") { path.append(.protectionCheck) }
                    StillInsetHairline()
                    row("about", appVersion, "info", .sky, id: "settings.about") { path.append(.about) }
                    StillInsetHairline()
                    Button { showingAdvanced.toggle() } label: {
                        HStack(spacing: StillDesign.Space.unit * 1.5) {
                            StillBadge(symbol: "ellipsis", tint: .lilac)
                            Text("advanced")
                                .font(StillDesign.Typeface.body)
                                .foregroundStyle(StillDesign.Colour.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: showingAdvanced ? "chevron.up" : "chevron.down")
                                .font(StillDesign.Typeface.note.weight(.semibold))
                                .foregroundStyle(StillDesign.Colour.faint)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, StillDesign.Space.unit * 1.5)
                        .padding(.vertical, StillDesign.Space.unit)
                        .frame(maxWidth: .infinity, minHeight: StillDesign.Space.cardRow, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(StillRowButtonStyle())
                    .accessibilityValue(showingAdvanced ? "expanded" : "collapsed")
                    .accessibilityIdentifier("settings.advanced")

                    if showingAdvanced {
                        StillInsetHairline()
                        row("Screen Time passcode", passcodeValue, "lock.shield", .sky, tone: passcodeTone, id: "settings.advanced.passcode") {
                            path.append(.screenTimePasscode)
                        }
                        StillInsetHairline()
                        row("X and Instagram", "in testing", "eye", .peach, id: "settings.media") {
                            path.append(.mediaApps)
                        }
                        if canDeleteAnApp {
                            StillInsetHairline()
                            Button { deleteAnApp() } label: {
                                StillCardRow(label: "delete an app", value: deleteValue, symbol: "trash", tint: .peach, needsKey: true, opens: true)
                            }
                            .buttonStyle(StillRowButtonStyle())
                            .disabled(lockdown.busy || key.isAwaitingKey || deleteWindowUntil != nil)
                            .accessibilityIdentifier("protection.delete-app")
                        }
                        // Build 4: the lock-down's install block and the key's 2-minute window.
                        NewAppsRows(lockdown: lockdown, key: key, fixtureLaunch: fixtureLaunch) { message = $0 }
                    }
                }
                .animation(reduceMotion ? nil : StillDesign.Motion.standard, value: showingAdvanced)

                if isLocked {
                    Button { confirmingOff = true } label: {
                        HStack(spacing: StillDesign.Space.unit) {
                            Text("turn off protection")
                            StillKeyGlyph()
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(StillLinkButtonStyle())
                    .disabled(lockdown.busy || key.isAwaitingKey)
                    .padding(.top, StillDesign.Space.unit)
                    .accessibilityIdentifier("protection.turn-off")
                    // Build 6: while the wait runs, when it can finish, and a free cancel.
                    if !fixtureLaunch { LoosenCooldownNote(action: .releaseLockdown) }
                }

                // Results of delete an app and turn off, next to the controls that cause them.
                if let message {
                    Text(message)
                        .font(StillDesign.Typeface.note)
                        .foregroundStyle(StillDesign.Colour.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.message")
                }

                #if STILL_DEVELOPER_TOOLS
                StillSectionLabel("developer (Debug builds only)").padding(.top, StillDesign.Space.unit)
                StillCard {
                    row("advanced and spikes", "", "wrench.and.screwdriver", .butter, id: "settings.developer") { path.append(.advanced) }
                }
                #endif
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.top, StillDesign.Space.unit)
            .padding(.bottom, StillDesign.Space.section)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .navigationTitle("settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let fixture { showingAdvanced = fixture.advancedOpen }
            refresh()
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { refresh() } }
        .onReceive(model.tighten.objectWillChange) { _ in tightenRevision += 1 }
        .stillAnnounces(message)
        .confirmationDialog("turn off protection?", isPresented: $confirmingOff, titleVisibility: .visible) {
            Button(LoosenCooldownStore.isReady(.releaseLockdown) ? "turn off now" : "turn off with your key", role: .destructive) {
                guard !fixtureLaunch else { return }
                message = nil
                Task {
                    await lockdown.releaseLockdown(using: key)
                    if lockdown.locked { message = lockdown.statusDetail }
                    else { refresh() }
                }
            }
            Button("keep it on", role: .cancel) {}
        } message: { Text(LoosenCooldownStore.dialogLine(.releaseLockdown)) }
    }

    private func refresh() {
        guard !fixtureLaunch else { return }
        lockdown.refreshAuthorization()
        Task { @MainActor in
            let result = ProtectionCheck.evaluate(await ProtectionCheckSnapshot.gather(model))
            check = (result.closedCount, result.items.count)
        }
    }

    /// iOS blocks deleting every app or none, so deleting one of the locked apps opens a 2-minute window, with the key.
    private func deleteAnApp() {
        guard !fixtureLaunch else { return }
        message = nil
        Task {
            if await lockdown.allowAppDeletion(using: key), let until = lockdown.appDeletionOpenUntil {
                message = "any app can be deleted till \(HomeCopy.time(until)), openbrick included. then deleting is blocked again."
            } else {
                message = lockdown.statusDetail
            }
            refresh()
        }
    }

    private func row(_ label: String, _ value: String, _ symbol: String, _ tint: StillDesign.Tint, tone: Color? = nil,
                     id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { StillCardRow(label: label, value: value, symbol: symbol, tint: tint, tone: tone, opens: true) }
            .buttonStyle(StillRowButtonStyle())
            .accessibilityIdentifier(id)
    }
}

/// Shared privacy facts, shown as a sheet from about (Release) and as a page for legacy Debug routes.
private struct PrivacyFactsContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
            Text("what stays on this phone.").stillDisplay().padding(.bottom, StillDesign.Space.unit)
            StillCard {
                fact("no account", "checkmark", .mint)
                StillInsetHairline()
                fact("no tracking, no ads", "checkmark", .mint)
                StillInsetHairline()
                fact("counts stay on this phone", "chart.bar", .sky)
                StillInsetHairline()
                fact("key in this phone's Keychain, not synced", "key.horizontal", .butter)
                StillInsetHairline()
                fact("your reason stays here", "heart", .peach)
            }
            if AppModel.networkFeatures {
                // The full app's own requests, named (docs/PRIVACY.md). The App Store build makes none.
                StillSectionLabel("what this build fetches").padding(.top, StillDesign.Space.unit)
                StillCard {
                    fact("the website list, from GitHub, which sees the request", "arrow.down.circle", .sky)
                    StillInsetHairline()
                    fact("a DNS check every 5 minutes while openbrick is open", "network", .lilac)
                }
            }
            Text("the on-iPhone X and Instagram media filter is in testing. it hasn't looked at or hidden anything on this phone.")
                .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func fact(_ text: String, _ symbol: String, _ tint: StillDesign.Tint) -> some View {
        StillCardRow(label: text, symbol: symbol, tint: tint)
    }
}

/// What stays on this phone, shown as a sheet from about.
struct PrivacySheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        StillSheetPage {
            PrivacyFactsContent()
        } actions: {
            Button("done") { dismiss() }.buttonStyle(StillPrimaryButtonStyle())
        }
    }
}

/// Page version of privacy, kept for the Debug-only rows in X and Instagram settings.
struct PrivacyScreen: View {
    var body: some View {
        ScrollView {
            PrivacyFactsContent()
                .padding(.horizontal, StillDesign.Space.margin)
                .padding(.bottom, StillDesign.Space.section)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .navigationTitle("privacy")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// settings › advanced › Screen Time passcode: the passcode vault (PasscodeVault.swift, unchanged
/// rules) and who holds the passcode, moved out of the old lock-down page (IA-2 step 2).
struct ScreenTimePasscodeScreen: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var lockdown: ScreenTimeLockdown
    @FocusState private var editingHolder: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
                PasscodeVaultSection(vault: model.passcodeVault)
                StillSectionLabel("someone else holds it").padding(.top, StillDesign.Space.section)
                StillCard {
                    TextField("who holds it", text: $lockdown.partnerLabel)
                        .font(StillDesign.Typeface.body)
                        .foregroundStyle(StillDesign.Colour.ink)
                        .focused($editingHolder)
                        .submitLabel(.done)
                        .onSubmit { saveHolder() }
                        .padding(.horizontal, StillDesign.Space.unit * 1.5)
                        .frame(minHeight: StillDesign.Space.cardRow)
                        .accessibilityIdentifier("lockdown-partner")
                }
                Text("if someone you trust keeps the passcode instead of your key, note who.")
                    .font(StillDesign.Typeface.note)
                    .foregroundStyle(StillDesign.Colour.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.bottom, StillDesign.Space.section)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .navigationTitle("Screen Time passcode")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: editingHolder) { _, editing in if !editing { saveHolder() } }
        .onDisappear { saveHolder() }
    }

    /// A fixture launch draws state and writes none.
    private func saveHolder() {
        guard !CommandLine.arguments.contains("--fixture-ui") else { return }
        lockdown.savePartnerLabel()
    }
}

/// settings › advanced › X and Instagram: which apps count as media apps, and whether they stay
/// locked until the media filter works. While locked, adding apps and switching the lock on are
/// free; removing an app or switching it off needs your key (#136). ScreenTimeLockdown decides and
/// puts back anything it refuses; this page says so.
struct MediaAppsScreen: View {
    @ObservedObject var lockdown: ScreenTimeLockdown
    @State private var choosing = false
    @State private var message: String?

    private var fixtureLaunch: Bool { CommandLine.arguments.contains("--fixture-ui") }
    private var locked: Bool { SettingsFixture.current?.lock.locked ?? lockdown.locked }
    private var canChange: Bool { !fixtureLaunch && lockdown.available && !lockdown.busy }
    private var apps: String { SettingsFixture.current != nil ? "2 apps" : lockdown.mediaSummary.lowercased() }
    private var gateOn: Bool { SettingsFixture.current != nil ? true : lockdown.mediaGateEnabled }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
                Text("the media filter is in testing.")
                    .font(StillDesign.Typeface.lede)
                    .foregroundStyle(StillDesign.Colour.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, StillDesign.Space.unit)
                StillCard {
                    Button { if canChange { choosing = true } } label: {
                        StillCardRow(label: "media apps", value: apps, symbol: "eye", tint: .peach, opens: true)
                    }
                    .buttonStyle(StillRowButtonStyle())
                    .disabled(!canChange)
                    .accessibilityIdentifier("lockdown-media-pick")
                    StillInsetHairline()
                    StillSwitch("keep X and Instagram locked until the media filter works", isOn: Binding(get: { gateOn }, set: { on in
                        guard !fixtureLaunch else { return }
                        lockdown.mediaGateEnabled = on
                        message = lockdown.saveMediaGateChoice() ? nil : "switching it off needs your key."
                    }), accessibilityHint: locked && gateOn ? "needs your key" : nil) {
                        HStack(spacing: StillDesign.Space.unit) {
                            Text("keep X and Instagram locked until the media filter works")
                                .fixedSize(horizontal: false, vertical: true)
                            if locked && gateOn { StillKeyGlyph() }
                        }
                    }
                    // Switching it on is free while locked; off needs your key (#136), the same as adult websites.
                    .disabled((locked && gateOn) || (!fixtureLaunch && !canChange))
                    .padding(.horizontal, StillDesign.Space.unit * 1.5)
                    .padding(.vertical, StillDesign.Space.unit)
                    .accessibilityIdentifier("lockdown-media-gate")
                }
                // What a refused change did, next to the controls (word budget 25, IA-2).
                if let message {
                    Text(message)
                        .font(StillDesign.Typeface.note)
                        .foregroundStyle(StillDesign.Colour.attention)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("media-apps.message")
                }
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.bottom, StillDesign.Space.section)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .navigationTitle("X and Instagram")
        .navigationBarTitleDisplayMode(.inline)
        .stillAnnounces(message)
        #if canImport(FamilyControls)
        .familyActivityPicker(isPresented: $choosing, selection: $lockdown.mediaSelection)
        .onChange(of: choosing) { _, presented in
            guard !presented && !fixtureLaunch else { return }
            message = lockdown.saveMediaSelection() ? nil : "removing an app needs your key, so nothing changed. adding one is free."
        }
        #endif
    }
}

/// settings › lock screen, beside strict hours: W3's two switches (`LockScreenSettingsSection`,
/// docs/LOCK-SCREEN.md L1 and L4), the strict hours Live Activity and the start and end notes.
/// Neither changes protection, so neither needs the key.
struct LockScreenScreen: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
                StillCard { LockScreenSettingsSection() }
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.top, StillDesign.Space.unit)
            .padding(.bottom, StillDesign.Space.section)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .navigationTitle("lock screen")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The mark, the version, what openbrick can't do, privacy and the notices it owes.
struct AboutScreen: View {
    @State private var showingLimits = false
    @State private var showingPrivacy = false
    @State private var showingNotices = false

    var body: some View {
        ScrollView {
            VStack(spacing: StillDesign.Space.unit * 1.5) {
                OpenBrickMark().frame(width: 84, height: 84).padding(.top, StillDesign.Space.group)
                Text("openbrick").stillDisplay()
                Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
                    .font(StillDesign.Typeface.lede).monospacedDigit().foregroundStyle(StillDesign.Colour.quiet)
                StillCard {
                    Button { showingLimits = true } label: { StillCardRow(label: "what it can't do", symbol: "info", tint: .sky, opens: true) }
                        .buttonStyle(StillRowButtonStyle()).accessibilityIdentifier("about.limits")
                    StillInsetHairline()
                    Button { showingPrivacy = true } label: { StillCardRow(label: "privacy", symbol: "hand.raised", tint: .mint, opens: true) }
                        .buttonStyle(StillRowButtonStyle()).accessibilityIdentifier("about.privacy")
                    StillInsetHairline()
                    Button { showingNotices = true } label: { StillCardRow(label: "acknowledgements", symbol: "doc.text", tint: .peach, opens: true) }
                        .buttonStyle(StillRowButtonStyle()).accessibilityIdentifier("about.notices")
                }
                .padding(.top, StillDesign.Space.unit)
                #if STILL_DEVELOPER_TOOLS
                Text("a development build. not a public release.").font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.faint)
                #endif
            }
            .padding(.horizontal, StillDesign.Space.margin)
            .padding(.bottom, StillDesign.Space.section)
        }
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .navigationTitle("about")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingLimits) { SetupLimitsSheet() }
        .sheet(isPresented: $showingPrivacy) { PrivacySheet() }
        .sheet(isPresented: $showingNotices) { NoticesSheet() }
    }
}

/// The notices this app owes, verbatim.
struct NoticesSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        StillSheetPage {
            Text("acknowledgements").font(StillDesign.Typeface.title).foregroundStyle(StillDesign.Colour.ink).accessibilityAddTraits(.isHeader)
            Text(OpenBrickNotices.appleSample).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        } actions: {
            Button("done") { dismiss() }.buttonStyle(StillPrimaryButtonStyle())
        }
    }
}

/// StillCore includes code from Apple's URL filter sample. Its notice must ship with every copy
/// (LICENSES/Apple-URLFilter-Sample.txt, docs/LICENSING-AND-PROVENANCE.md).
enum OpenBrickNotices {
    static let appleSample = """
    Portions of this app are from Apple sample code. Copyright © 2026 Apple Inc.

    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
    """
}
#endif
