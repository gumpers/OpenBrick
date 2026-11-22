import SwiftUI

@main enum StillEntry {
    static func main() {
        #if os(macOS)
        if CommandLine.arguments.contains("--screenshots") {
            StillScreenshotApp.main()
            return
        }
        #endif
        StillApplication.main()
    }
}

struct StillApplication: App {
    @StateObject private var model = AppModel(ephemeral: CommandLine.arguments.contains("--fixture-ui"))
    var body: some Scene {
        #if os(macOS)
        Window("OpenBrick", id: "main") {
            mainContent
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 820)

        MenuBarExtra {
            MacMenuBarPopover(model: model, tighten: model.tighten, native: model.nativeProtection)
        } label: {
            MacMenuBarLabel(tighten: model.tighten, native: model.nativeProtection)
        }
        .menuBarExtraStyle(.window)
        #else
        WindowGroup {
            mainContent
        }
        #endif
    }

    private var mainContent: some View {
        PhysicalUnlockRoot(key: model.physicalUnlock).environmentObject(model)
            .modifier(LockScreenPresenceSync())
            .task {
                while !Task.isCancelled {
                    model.clock = Date()
                    // A window for deleting apps whose monitor wake was missed ends here.
                    model.lockdown.closeAppDeletionWindowIfDue()
                    #if os(macOS)
                    model.macHeartbeat.refresh(tighten: model.tighten, native: model.nativeProtection)
                    #endif
                    await model.automaticRefreshIfDue()
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                }
            }
    }
}

#if os(macOS)
/// Headless offscreen screenshot runner (`--screenshots`). Omits `MenuBarExtra` so bare CLI
/// invocations render and exit without registering a status bar item.
struct StillScreenshotApp: App {
    @StateObject private var model = AppModel(ephemeral: true)
    var body: some Scene {
        WindowGroup {
            PhysicalUnlockRoot(key: model.physicalUnlock).environmentObject(model)
                .task { await SnapshotCapture.capture(model: model) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 820)
    }
}
#endif
