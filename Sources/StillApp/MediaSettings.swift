#if os(iOS)
import SwiftUI
import StillCore

// Settings for the media filter: everything the home leaves out. Any value that weakens
// protection carries a key glyph, and changing it goes through AppModel.updateMediaFilter,
// which waits for the physical key. User-facing strings are collected in docs/COPY.md.

/// Three named levels over the classifier threshold. A lower threshold hides more.
enum MediaStrictness: CaseIterable {
    case stricter, standard, lighter

    var name: String {
        switch self { case .stricter: return "Stricter"; case .standard: return "Standard"; case .lighter: return "Lighter" }
    }
    /// Placeholder values around the live checkpoint's 0.5 until the on-device model is measured (plan, section 3).
    var threshold: Double {
        switch self { case .stricter: return 0.4; case .standard: return 0.5; case .lighter: return 0.6 }
    }
    static func describe(_ threshold: Double) -> String {
        if let level = allCases.first(where: { abs($0.threshold - threshold) < 0.001 }) { return level.name }
        // Never show the raw number to ordinary users (docs/BRAND.md); a value set outside these levels is just "Custom".
        return "Custom"
    }
}

struct MediaSettings: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var status: MediaFilterStatusModel
    @ObservedObject var key: PhysicalUnlockCoordinator
    @Binding var path: [MediaRoute]
    @State private var confirmingStop = false
    @State private var desktopCheckState = DesktopCheckState()
    private let desktopProbe: (any DesktopProcessingReadinessProbe)?

    init(key: PhysicalUnlockCoordinator, path: Binding<[MediaRoute]>, desktopProbe: (any DesktopProcessingReadinessProbe)? = LiveDesktopProcessingProbe()) {
        self.key = key
        self._path = path
        self.desktopProbe = desktopProbe
    }

    private var settings: MediaFilterSettings { model.mediaFilter }

    private var unavailable: Bool { status.source is UnconfiguredMediaFilterSource }
    private var showsKeyAndTools: Bool {
        #if STILL_DEVELOPER_TOOLS
        return true
        #else
        return !unavailable
        #endif
    }

    var body: some View {
        MediaPage {
            if unavailable {
                VStack(alignment: .leading, spacing: StillDesign.Space.unit * 1.5) {
                    MediaStatusPill(tone: .off, text: "On-iPhone filter unavailable")
                    Text("The on-iPhone filter is still in development.")
                        .font(StillDesign.Typeface.note)
                        .foregroundStyle(StillDesign.Colour.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, StillDesign.Space.unit * 2)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("media.settings.status")
            } else {
                filter
                whenUnsure
            }
            #if STILL_DEVELOPER_TOOLS
            // Developer builds only: the processor preference, the desktop check and its notes.
            MediaSettingsSection("Media processing") {
                MediaMenuRow(label: "Preferred processor", value: processingValue, needsKey: true) {
                    Button("On iPhone · unavailable") { selectProcessor(.onPhone) }
                    Button("Desktop PC · preference only") { selectProcessor(.desktop) }
                    if !settings.enabled {
                        Button("Turn on Desktop PC") { Task { await status.change(model) { $0.enabled = true; $0.pausedUntil = nil; $0.backends = [.checkpoint] } } }
                    }
                }
                .disabled(status.busy)
                .accessibilityIdentifier("media.processing.choice")
            }
            MediaProse("You can save a preference with your key. This does not change your existing PC routing or start filtering on your iPhone.", quiet: true)
            MediaProse("For a fresh check, open a new private Safari tab. Previously loaded or cached content can remain visible. Clearing Safari history and website data is optional and may sign you out.", quiet: true)
            if MediaProcessingLocation.savedLocation(in: settings) == .desktop {
                StillRow(label: "Desktop check", value: desktopCheckText)
                StillRow(label: "Media app lock", value: model.lockdown.mediaGateStatus)
                Button("Check desktop again") { Task { await checkDesktop() } }
                    .buttonStyle(StillLinkButtonStyle())
                    .disabled(desktopProbe == nil)
                    .accessibilityIdentifier("media.processing.check-desktop")
            }
            #endif
            // In Release this page is reached from settings › advanced. Key, lock, reason, look back and
            // privacy each have one door in settings (docs/design/IA-2.md), so only Debug repeats them here.
            if showsKeyAndTools {
                MediaSettingsSection("Key and tools") {
                    #if STILL_DEVELOPER_TOOLS
                    navRow("Physical key", value: status.keyPaired(key.configured) ? "Paired" : "Not paired", id: "media.settings.key", route: .key,
                           tone: status.keyPaired(key.configured) ? nil : StillDesign.Colour.attention)
                    navRow("App lock", value: model.lockdown.isApproved ? "Allowed" : "Not allowed", id: "media.settings.lock", route: .legacy(.lockdown),
                           tone: model.lockdown.isApproved ? nil : StillDesign.Colour.attention)
                    CommitmentReasonRow()
                    navRow("Website filter", value: "Separate setup", id: "media.settings.url-filter", route: .urlFilter)
                    #endif
                    if !unavailable {
                        navRow("Certificate", value: MediaProtectionStatus.certificateValue(status.runtime.certificate), id: "media.settings.certificate", route: .step(.certificate),
                               tone: status.runtime.certificate == .trusted ? nil : StillDesign.Colour.attention)
                        navRow("Test the media filter", value: status.check.hasRun ? (status.check.passed ? "Passed" : "Didn't pass") : "Not run yet", id: "media.settings.check", route: .step(.check),
                               tone: status.check.hasRun && !status.check.passed ? StillDesign.Colour.attention : nil)
                    }
                }
            }
            MediaSettingsSection("More") {
                navRow("Filter status", value: "In testing", id: "media.settings.media-filter", route: .mediaFilter)
                #if STILL_DEVELOPER_TOOLS
                navRow("Look back", value: "Last 7 days", id: "media.settings.lookback", route: .lookBack)
                navRow("Privacy", value: "", id: "media.settings.privacy", route: .privacy)
                navRow("Advanced", value: "", id: "media.settings.advanced", route: .advanced)
                #endif
            }
            MediaSettingsSection("About OpenBrick") {
                StillRow(label: "Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
            }
            #if STILL_DEVELOPER_TOOLS
            MediaProse("OpenBrick is in development. This is not a public release.", quiet: true)
            MediaComparisonNote()
            #endif
            if let message = status.message {
                MediaProse(message, quiet: true)
            }
        } actions: {
            EmptyView()
        }
        .task(id: settings) { await checkDesktop() }
        .onDisappear { desktopCheckState.invalidate() }
        .navigationTitle("X and Instagram media")
        .toolbar(.visible, for: .navigationBar)
        .confirmationDialog("Turn the filter off?", isPresented: $confirmingStop, titleVisibility: .visible) {
            Button("Turn off", role: .destructive) { Task { await status.stop(model) } }
            Button("Keep it on", role: .cancel) {}
        } message: {
            Text("You'll need your key. Media won't be filtered until it's back on.")
        }
    }

    private var processingValue: String {
        switch MediaProcessingLocation.savedLocation(in: settings) {
        case .onPhone: return "On iPhone · unavailable"
        case .desktop: return "Desktop PC · preference only"
        case nil: return "No single processor selected"
        }
    }

    private var desktopCheckText: String {
        switch desktopCheckState.observation {
        case .unverified: return "Not checked"
        case .endpointReady: return "Checkpoint reachable · X filtering unverified"
        case .notRouted: return "Not routed to checkpoint"
        case .certificateNotTrusted: return "Certificate not trusted"
        case .connectionRefused: return "Connection refused"
        case .unreachable: return "Checkpoint unreachable"
        case .checkpointMisconfigured: return "Checkpoint configuration needs attention"
        case .platformNotFiltered: return "X not selected at checkpoint"
        case .classificationOff: return "Classification is off"
        case .classifierUnavailable: return "Classifier unavailable"
        case .invalidResponse: return "Checkpoint response invalid"
        }
    }

    @MainActor private func checkDesktop() async {
        let selected = MediaProcessingLocation.savedLocation(in: settings) == .desktop
        if !model.ephemeralForMediaChecks, MediaAppGate.selectedBackend(settings) == MediaBackend.checkpoint.rawValue {
            model.lockdown.recordMediaReadiness(backend: MediaBackend.checkpoint.rawValue, ready: false)
        }
        // A saved result belongs to the Desktop PC choice it was made under. Leaving Desktop PC
        // drops it, so choosing it again starts from "not checked yet".
        if !model.ephemeralForMediaChecks, !selected { CheckpointProbeStore.clear() }
        guard let generation = desktopCheckState.begin(isDesktopSelected: selected),
              let desktopProbe else { return }
        let started = Date()
        let readiness = await desktopProbe.readiness()
        guard !Task.isCancelled else { return }
        let accepted = desktopCheckState.finish(LiveDesktopProcessingProbe.map(readiness), generation: generation,
                                                isDesktopSelected: MediaProcessingLocation.savedLocation(in: settings) == .desktop)
        // Kept for the protection check to show, timed from when the probe started. Only the newest
        // run is saved, so a slow older probe can't replace a newer result. Display only: the media
        // app lock reads `mediaReadiness` below, never this.
        if accepted, !model.ephemeralForMediaChecks {
            CheckpointProbeStore.save(readiness, at: started)
        }
        // A successful URLSession probe does not establish that native X uses
        // the checkpoint or accepts its CA. Keep X shielded until that has an
        // independently verified, current signal.
        if !model.ephemeralForMediaChecks, MediaAppGate.selectedBackend(settings) == MediaBackend.checkpoint.rawValue {
            model.lockdown.recordMediaReadiness(backend: MediaBackend.checkpoint.rawValue, ready: false)
        }
    }

    private func selectProcessor(_ selection: MediaProcessingLocation) {
        // status.change calls AppModel.updateMediaFilter, which checks the
        // shared key gate and rechecks concurrent edits after authentication.
        Task { await status.change(model) { $0.backends = [selection.backend] } }
    }

    private func navRow(_ title: String, value: String, id: String, route: MediaRoute, tone: Color? = nil) -> some View {
        MediaNavRow(label: title, value: value, tone: tone) { path.append(route) }
            .accessibilityIdentifier(id)
    }

    // MARK: Sections

    private var filter: some View {
        MediaSettingsSection("Filter") {
            MediaMenuRow(label: "Filtering", value: filteringValue, needsKey: true) {
                switch currentMediaStatus.primary?.kind {
                case .start:
                    Button("Turn on") { Task { await status.start(model) } }
                case .resume:
                    Button("Resume now") { Task { await status.resume(model) } }
                    Button("Turn off…", role: .destructive) { confirmingStop = true }
                case .pauseWithKey, .pairKey:
                    Button("Pause for 15 minutes") { Task { await status.pause(model, minutes: 15) } }
                    Button("Pause for 1 hour") { Task { await status.pause(model, minutes: 60) } }
                    Button("Turn off…", role: .destructive) { confirmingStop = true }
                case .continueSetup:
                    Button("Continue setup") { path.append(.setup(MediaSetupStep.resume(for: status.input(settings: settings, keyPaired: key.configured)))) }
                case .openCertificateSettings:
                    Button("Open certificate settings") { path.append(.step(.certificate)) }
                case nil:
                    EmptyView()
                }
            }
            ForEach(MediaPlatform.allCases, id: \.self) { platform in
                platformRow(platform)
            }
            MediaMenuRow(label: "Strictness", value: MediaStrictness.describe(settings.threshold), needsKey: true) {
                ForEach(MediaStrictness.allCases, id: \.self) { level in
                    Button(level.name) { Task { await status.change(model) { $0.threshold = level.threshold } } }
                }
            }
        }
    }

    private var whenUnsure: some View {
        MediaSettingsSection("When OpenBrick can't decide") {
            MediaMenuRow(label: "If the model can't answer", value: settings.failMode == .closed ? "Hide it" : "Show it", needsKey: true) {
                Button("Hide it") { Task { await status.change(model) { $0.failMode = .closed } } }
                Button("Show it") { Task { await status.change(model) { $0.failMode = .open } } }
            }
            MediaMenuRow(label: "If a file can't be read", value: settings.undecodable == .block ? "Hide it" : "Show it", needsKey: true) {
                Button("Hide it") { Task { await status.change(model) { $0.undecodable = .block } } }
                Button("Show it") { Task { await status.change(model) { $0.undecodable = .pass } } }
            }
        }
    }

    // MARK: Pieces

    private var filteringValue: String {
        switch currentMediaTone {
        case .off: return "Off"
        case .paused:
            guard let until = settings.pausedUntil, until > status.now else { return "On" }
            return "Paused until \(MediaStatusFormat().time(until, relativeTo: status.now))"
        case .attention: return "Needs attention"
        case .on: return "On"
        }
    }

    private var currentMediaTone: MediaProtectionTone {
        currentMediaStatus.tone
    }

    private var currentMediaStatus: MediaProtectionStatus {
        MediaProtectionStatus.resolve(status.input(settings: settings, keyPaired: key.configured), now: status.now)
    }

    private func platformRow(_ platform: MediaPlatform) -> some View {
        let name = MediaProtectionStatus.appName(platform)
        let on = settings.platforms.contains(platform)
        let last = on && settings.platforms.count == 1
        // A saved selection does not establish that traffic is being filtered.
        let selected = platform == .instagram ? "Selected · not verified" : "Selected"
        return MediaMenuRow(label: name, value: on ? selected : "Not selected", needsKey: true) {
            if on {
                // Removing the last app would leave a filter with nothing to do. Turn the filter off instead.
                Button("Stop filtering \(name)") { Task { await status.change(model) { $0.platforms.remove(platform) } } }
                    .disabled(last)
            } else {
                Button("Filter \(name)") { Task { await status.change(model) { $0.platforms.insert(platform) } } }
            }
        }
    }
}

/// A label and its rows, 40 pt below the section before.
struct MediaSettingsSection<Rows: View>: View {
    private let title: String
    private let rows: Rows

    init(_ title: String, @ViewBuilder rows: () -> Rows) {
        self.title = title
        self.rows = rows()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StillSectionLabel(title)
            StillHairline()
            rows
        }
        .padding(.top, StillDesign.Space.section)
    }
}

/// A row whose value is chosen from a menu.
struct MediaMenuRow<Items: View>: View {
    let label: String
    let value: String
    var needsKey = false
    private let items: Items

    init(label: String, value: String, needsKey: Bool = false, @ViewBuilder items: () -> Items) {
        self.label = label
        self.value = value
        self.needsKey = needsKey
        self.items = items()
    }

    var body: some View {
        Menu {
            items
        } label: {
            StillRow(label: label, value: value, needsKey: needsKey, accessory: "chevron.up.chevron.down")
        }
        .menuStyle(.button)
        .buttonStyle(StillRowButtonStyle())
    }
}

/// A row that opens another screen.
struct MediaNavRow: View {
    let label: String
    let value: String
    /// A status colour for the value, when the value is a step that still needs you.
    var tone: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            StillRow(label: label, value: value, tone: tone, accessory: "chevron.right")
        }
        .buttonStyle(StillRowButtonStyle())
    }
}

// MARK: - Advanced

#if STILL_DEVELOPER_TOOLS
struct MediaAdvanced: View {
    @EnvironmentObject var model: AppModel
    @Binding var path: [MediaRoute]
    #if STILL_MEDIA_TUNNEL && os(iOS)
    @State private var showingSpikes = false
    #endif
    #if os(iOS) && !STILL_APP_STORE_V1
    @State private var showingPhotoKeySession = false
    #endif

    var body: some View {
        MediaPage {
            Text("Advanced").stillDisplay().padding(.top, StillDesign.Space.unit * 2)
            MediaSettingsSection("Your own checkpoint") {
                // TODO(checkpoint backend): HTTPS client with a per-device token, off by default (plan, section 3).
                StillRow(label: "Checkpoint", value: "Not set up")
            }
            Text("If you run OpenBrick's checkpoint on your own computer, this phone can send media to it instead of checking it here. This version of OpenBrick can't do that yet.")
                .font(StillDesign.Typeface.note)
                .foregroundStyle(StillDesign.Colour.quiet)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, StillDesign.Space.unit * 2)
            MediaSettingsSection("Set-up and checks") {
                tool(.diagnostics)
                Button { path.append(.legacy(.lockdown)) } label: { LockdownStatusSummary(lockdown: model.lockdown) }
                    .buttonStyle(StillRowButtonStyle())
                // The old media settings page, Debug only since IA-2 step 2 (settings › advanced has the new one).
                MediaNavRow(label: "Media settings (old)", value: "") { path.append(.mediaSettings) }
                    .accessibilityIdentifier("media.advanced.media-settings")
                tool(.coverage)
                tool(.lab)
                #if STILL_MEDIA_TUNNEL && os(iOS)
                MediaNavRow(label: "Media tunnel spikes (test)", value: "") { showingSpikes = true }
                    .accessibilityIdentifier("media.advanced.spikes")
                #endif
                #if os(iOS) && !STILL_APP_STORE_V1
                // The photo key's session log: scores only, never a photo.
                MediaNavRow(label: "Photo key session log (test)", value: "") { showingPhotoKeySession = true }
                    .accessibilityIdentifier("media.advanced.photo-key-session")
                #endif
            }
            MediaSettingsSection("Rules for sites") {
                tool(.categories, "\(model.policy.blockedCategories.count) of \(StillCore.Category.allCases.count) on")
                tool(.exceptions, model.policy.exceptions.isEmpty ? "None" : "\(model.policy.exceptions.count)")
                tool(.schedule, model.policy.schedule.enabled ? "On" : "Off")
                tool(.browser)
            }
            MediaSettingsSection("More") {
                tool(.overview)
                tool(.privacy)
            }
            Text("These are from the earlier OpenBrick: the URL filter, the private browser and lock-down. They work separately from the media filter.")
                .font(StillDesign.Typeface.note)
                .foregroundStyle(StillDesign.Colour.quiet)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, StillDesign.Space.unit * 2)
        } actions: {
            EmptyView()
        }
        #if STILL_MEDIA_TUNNEL && os(iOS)
        .sheet(isPresented: $showingSpikes) { MediaTunnelSpikeView(tunnel: model.mediaTunnel) }
        #endif
        #if os(iOS) && !STILL_APP_STORE_V1
        .sheet(isPresented: $showingPhotoKeySession) { PhotoKeySessionScreen() }
        #endif
    }

    private func tool(_ screen: Screen, _ value: String = "") -> some View {
        MediaNavRow(label: screen.rawValue, value: value) { path.append(.legacy(screen)) }
    }
}

/// Shows one of the earlier screens. It opens on `screen` and then follows `model.screen`, so
/// those screens' own links still move between them.
struct LegacyScreenHost: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.colorScheme) private var systemScheme
    let screen: Screen
    @State private var opened = false

    private var shown: Screen { opened ? model.screen : screen }

    /// Screens drawn wholly from the tokens follow the system appearance. The rest still lean on
    /// system switches and pickers tinted for light, so they stay light until they are rewritten.
    private var followsSystem: Bool {
        switch shown {
        case .overview, .diagnostics, .lockdown, .lab, .privacy: return true
        default: return false
        }
    }

    var body: some View {
        Group {
            if shown == .browser {
                // The web view scrolls itself.
                StillBrowserView().padding(.horizontal, 16).padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: StillDesign.Space.unit * 3) {
                        RecoveryBanner()
                        ScreenContent(screen: shown)
                        AppFooter()
                    }
                    .padding(.horizontal, StillDesign.Space.margin).padding(.vertical, StillDesign.Space.unit * 2)
                }
            }
        }
        // Paper and tint sit inside the scheme override so they resolve in the same appearance as
        // the screen they are behind.
        .tint(StillDesign.Colour.ink)
        .background(StillDesign.Colour.paper.ignoresSafeArea())
        .environment(\.colorScheme, followsSystem ? systemScheme : .light)
        .navigationTitle(shown.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.screen = screen; opened = true }
    }
}

#endif

// MARK: - Privacy

#if STILL_DEVELOPER_TOOLS
/// Honest bridge to the existing URL-filter path. The media tunnel does not
/// claim to provide this protection; this screen keeps the two products clear.
struct MediaURLFilterSetup: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        MediaPage {
            Text("Website filtering").stillDisplay()
            MediaProse("The Apple URL filter is a separate protection path. It can filter domains, but it does not inspect images inside X or Instagram.")
            MediaProse("Review the packaged dataset and service before enabling it. A signed build alone does not prove protection on this phone.", quiet: true)
            if let warning = URLDatasetFreshness.state(expiresAt: PackagedURLDataset.current?.expiresAt, now: model.clock).message,
               PackagedURLDataset.current != nil {
                MediaProse(warning)
                    .accessibilityIdentifier("media.url-filter.list-out-of-date")
            }
            NativeProtectionPanel(native: model.nativeProtection)
                .padding(.top, 24)
        } actions: {
            EmptyView()
        }
        .navigationTitle("Website filtering")
    }
}
#endif
#endif
