import Foundation

// Build 8, the night tag (StillCore NightTag). A Shortcuts NFC automation on any sticker runs
// "start tonight's set": OpenBrick opens and starts tonight's set until morning through Tighten
// now, with its own checks. It only tightens, takes no arguments and never touches the key. No URL
// is involved, so the app's one link handler stays the key's. Not in Crossed (App Store v1).

#if os(iOS) && !STILL_APP_STORE_V1
import Combine
#if canImport(AppIntents)
import AppIntents
#endif

/// The intent's request, handed to the app's root view, which owns the tighten controller.
@MainActor
final class NightTagEntry: ObservableObject {
    static let shared = NightTagEntry()
    @Published private(set) var request: UUID?

    func start() {
        // A fixture or screenshot launch draws only; it never starts anything.
        let arguments = CommandLine.arguments
        guard !arguments.contains("--fixture-ui"), !arguments.contains("--screenshots") else { return }
        request = UUID()
    }

    func consume() { request = nil }
}

#if canImport(AppIntents)
struct StartNightIntent: AppIntent {
    static let title: LocalizedStringResource = "start tonight's set"
    static let description = IntentDescription("Starts tonight's set in OpenBrick until morning. Free, no key. It never turns anything off.")
    /// Opens OpenBrick, which starts the set. (`supportedModes = .foreground` is the iOS 26 form;
    /// this target set still includes iOS 17 builds, where only `openAppWhenRun` exists.)
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        NightTagEntry.shared.start()
        return .result()
    }
}
#endif
#endif
