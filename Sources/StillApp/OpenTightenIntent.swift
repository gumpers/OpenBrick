import Foundation

// W3's Control Center control (docs/LOCK-SCREEN.md, "Control Center: tighten now"). The control in
// the StillControls extension runs this intent; it opens OpenBrick and asks for the tighten sheet
// through W5's TightenEntry (MediaHome.swift). It takes no arguments and does nothing else: it never
// tightens, chooses a set or a length, ends anything or touches the key. Only the sheet tightens,
// after a tap. No URL is involved, so the app's one link handler stays the key's.
//
// Compiled into the phone apps and into StillControls, which embeds only in StillPhoneProtection.
// Not in Crossed (App Store v1), where TightenEntry's delivery is compiled out and a control would
// do nothing. In the extension, `perform()` is never the one that runs: `openAppWhenRun` makes the
// system open the app and perform the intent there.

#if os(iOS) && !STILL_APP_STORE_V1 && canImport(AppIntents)
import AppIntents

struct OpenTightenIntent: AppIntent {
    static let title: LocalizedStringResource = "tighten now"
    static let description = IntentDescription("opens openbrick on the tighten sheet. free, no key. it never turns anything off.")
    /// Opens OpenBrick, which shows the sheet. (`supportedModes = .foreground` is the iOS 26 form;
    /// the app targets still include iOS 17 builds, where only `openAppWhenRun` exists.)
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !STILL_CONTROLS
        // The default uptime, held only in memory by TightenEntry, so the app's SystemBootTime
        // declaration (35F9.1, an in-app time span) stays true. Never pass or store a timestamp here.
        TightenEntry.shared.open()
        #endif
        return .result()
    }
}
#endif
