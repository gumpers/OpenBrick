import AppIntents
import SwiftUI
import WidgetKit

// The Control Center control (docs/LOCK-SCREEN.md): "tighten now", free, no key. A tap opens
// OpenBrick on the tighten sheet (OpenTightenIntent, then W5's TightenEntry); it never tightens by
// itself, and there is no control that loosens anything. A button has no state, so the control shows
// nothing about protection. Embedded only in StillPhoneProtection.

@main
struct StillControls: WidgetBundle {
    var body: some Widget {
        TightenNowControl()
    }
}

struct TightenNowControl: ControlWidget {
    static let kind = "openbrick.tighten-now"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenTightenIntent()) {
                // The same symbol as the tighten button in the app.
                Label("tighten now", systemImage: "bolt")
            }
        }
        .displayName("tighten now")
        .description("opens openbrick to tighten. free, no key.")
    }
}
