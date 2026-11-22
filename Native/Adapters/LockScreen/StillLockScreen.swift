import SwiftUI
import WidgetKit

// OpenBrick's widget extension (docs/LOCK-SCREEN.md): the Lock Screen and StandBy widget, and the
// strict-hours and tighten Live Activity. The tighten-now control joins this bundle later.
// App Groups only: no Family Controls, and it never writes to the App Group.

@main
struct StillLockScreen: WidgetBundle {
    var body: some Widget {
        PresenceWidget()
        PresenceLiveActivity()
    }
}
