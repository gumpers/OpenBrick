#if os(macOS)
import AppKit
import SwiftUI
import StillCore

/// Offscreen native SwiftUI renders for visual regression. These are not device screenshots.
@MainActor enum SnapshotCapture {
    static func capture(model: AppModel) async {
        let output: URL
        if let index = CommandLine.arguments.firstIndex(of: "--output"), CommandLine.arguments.count > index + 1 { output = URL(fileURLWithPath: CommandLine.arguments[index + 1]) }
        else { output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("screenshots") }
        do {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let compactOutput = output.deletingLastPathComponent().appendingPathComponent("compact-layout-previews")
            try FileManager.default.createDirectory(at: compactOutput, withIntermediateDirectories: true)
            for (number, screen) in Screen.allCases.enumerated() {
                model.screen = screen
                if screen == .lab { model.runLab() }
                try render(model, name: String(format: "%02d", number + 1) + "-" + screen.id.lowercased().replacingOccurrences(of: " ", with: "-"), output: output)
                try render(model, name: String(format: "%02d", number + 1) + "-" + screen.id.lowercased().replacingOccurrences(of: " ", with: "-"), output: compactOutput, compact: true)
            }
            model.screen = .exceptions
            model.policy.exceptions = [try ExceptionRule(host: "health.fixture.test", action: .allow), try ExceptionRule(host: "distraction.fixture.test", action: .block)]
            try render(model, name: "09-exceptions-populated", output: output)
            model.screen = .categories; model.policy.unknownMode = .strict
            try render(model, name: "10-strict-mode", output: output)
            model.screen = .schedule; model.policy.schedule.enabled = true
            try render(model, name: "11-schedule-enabled", output: output)
            model.screen = .diagnostics; model.permissionState = "Denied (simulation)"
            try render(model, name: "12-permission-denied-simulation", output: output)
            model.updateMessage = "The update failed. The last good list stays."
            try render(model, name: "13-update-failure-simulation", output: output)
            model.screen = .privacy; model.policy.recoveryUntil = Date().addingTimeInterval(300)
            try render(model, name: "14-recovery-pause", output: output)
            model.policy.recoveryUntil = nil; model.screen = .diagnostics
            model.pack = nil; model.updateMessage = "No trusted list is loaded, so your rules can’t be matched."
            try render(model, name: "15-missing-pack-simulation", output: output)
            // Desktop parity, Mac step 2: Tighten now and strict hours on the Mac filter build. Drawn
            // from a file in memory in any Mac build; the ephemeral model writes nothing.
            do {
                model.screen = .lockdown
                model.tighten.preview(TightenFile())
                try render(model, name: "16-mac-tighten-off", output: output)
                try render(model, name: "16-mac-tighten-off-dark", output: output, dark: true)
                let now = Date()
                model.tighten.preview(TightenFile(session: TightenSession(scope: DesktopSiteRules.scope(.browsers)!, startedAt: now, endsAt: now.addingTimeInterval(3600)),
                                                  strict: StrictHours(scope: DesktopSiteRules.scope(.media)!)))
                try render(model, name: "17-mac-tighten-on", output: output)
                try render(model, name: "17-mac-tighten-on-dark", output: output, dark: true)
            }
            // Desktop parity, Mac step 3: menu bar popover renders (tightened and filter-off states,
            // light and dark). Uses fixed preview states so nothing on disk is read or written.
            do {
                let now = Date()
                let active = DesktopPresence.resolve(
                    read: .readable(TightenFile(session: TightenSession(scope: DesktopSiteRules.scope(.browsers)!, startedAt: now, endsAt: now.addingTimeInterval(3600)))),
                    filter: .verified, at: now, calendar: .current)
                try renderMenuBar(model, presence: active, at: now, name: "18-mac-menubar-tightened", output: output)
                try renderMenuBar(model, presence: active, at: now, name: "18-mac-menubar-tightened-dark", output: output, dark: true)
                let filterOff = DesktopPresence.resolve(
                    read: .readable(TightenFile(session: TightenSession(scope: DesktopSiteRules.scope(.browsers)!, startedAt: now, endsAt: now.addingTimeInterval(3600)))),
                    filter: .off, at: now, calendar: .current)
                try renderMenuBar(model, presence: filterOff, at: now, name: "19-mac-menubar-filter-off", output: output)
                try renderMenuBar(model, presence: filterOff, at: now, name: "19-mac-menubar-filter-off-dark", output: output, dark: true)
                let defaultLaunch = DesktopPresence.resolve(read: .missing, filter: .unknown, at: now, calendar: .current)
                try renderMenuBar(model, presence: defaultLaunch, at: now, name: "20-mac-menubar-default", output: output, height: 300)
                try renderMenuBar(model, presence: defaultLaunch, at: now, name: "20-mac-menubar-default-dark", output: output, dark: true, height: 300)
            }
            // Desktop parity, Mac step 4: Mac tamper record populated with a filter-off gap and a clock jump.
            do {
                let now = Date()
                let sampleEvents = [
                    DesktopTamperEvent(kind: .clockJump, start: now.addingTimeInterval(-1800), end: now.addingTimeInterval(-1800), driftSeconds: -7200),
                    DesktopTamperEvent(kind: .filterOff, start: now.addingTimeInterval(-5400), end: now.addingTimeInterval(-3120)),
                ]
                model.macHeartbeat.preview(sampleEvents)
                try renderTamper(model, name: "21-mac-tamper-populated", output: output)
                try renderTamper(model, name: "21-mac-tamper-populated-dark", output: output, dark: true)
            }
            // Desktop parity, Mac step 5: All but essentials on, and the Mac allow list (made-up apps).
            do {
                let now = Date()
                let allowed: Set<String> = [DesktopAppRules.token(bundleID: "com.example.notes")]
                model.tighten.preview(TightenFile(session: TightenSession(scope: DesktopAppRules.scope(.allApps, allowed: allowed)!, startedAt: now, endsAt: now.addingTimeInterval(3600)),
                                                  allowedApps: allowed))
                try renderApps(model, name: "22-mac-apps-all-but-essentials", output: output)
                try renderApps(model, name: "22-mac-apps-all-but-essentials-dark", output: output, dark: true)
            }
            print("Native SwiftUI renders saved to \(output.path)")
        } catch { fputs("Snapshot render failed: \(error)\n", stderr) }
        NSApplication.shared.terminate(nil)
    }
    static func render(_ model: AppModel, name: String, output: URL, compact: Bool = false, dark: Bool = false) throws {
        // Tall canvas intentionally captures all content, including controls below a normal viewport.
        let width: CGFloat = compact ? 393 : 1180, height: CGFloat = compact ? 1600 : 1200
        let root = RootView(compactRender: compact)
            .environmentObject(model)
            .environment(\.horizontalSizeClass, compact ? .compact : .regular)
            .preferredColorScheme(dark ? .dark : .light)
            .frame(width: width, height: height)
        let view = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false; window.contentView = view
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        view.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw ListError.invalid("Native renderer returned no image") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw ListError.invalid("PNG encoding failed") }
        try png.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
        window.close()
    }
    static func renderMenuBar(_ model: AppModel, presence: DesktopPresence, at date: Date,
                              name: String, output: URL, dark: Bool = false, height: CGFloat = 384) throws {
        let width: CGFloat = 300
        let root = MacMenuBarPopover(model: model, tighten: model.tighten, native: model.nativeProtection,
                                     previewPresence: presence, previewDate: date, previewFilterBuild: true)
            .preferredColorScheme(dark ? .dark : .light)
            .frame(width: width, height: height, alignment: .top)
            .background(StillDesign.Colour.paper)
        let view = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false; window.contentView = view
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        view.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw ListError.invalid("Native renderer returned no image") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw ListError.invalid("PNG encoding failed") }
        try png.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
        window.close()
    }
    static func renderApps(_ model: AppModel, name: String, output: URL, dark: Bool = false) throws {
        let width: CGFloat = 680, height: CGFloat = 1000
        let root = VStack(alignment: .leading, spacing: 0) {
            MacTightenSection(tighten: model.tighten, key: model.physicalUnlock)
            MacAppsSection(tighten: model.tighten, watcher: model.macApps)
        }
        try renderSection(root, width: width, height: height, name: name, output: output, dark: dark)
    }

    private static func renderSection<V: View>(_ content: V, width: CGFloat, height: CGFloat, name: String, output: URL, dark: Bool) throws {
        let root = content
            .padding(StillDesign.Space.unit * 3)
            .frame(width: width, height: height, alignment: .topLeading)
            .background(StillDesign.Colour.paper)
            .preferredColorScheme(dark ? .dark : .light)
        let view = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false; window.contentView = view
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        view.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw ListError.invalid("Native renderer returned no image") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw ListError.invalid("PNG encoding failed") }
        try png.write(to: output.appendingPathComponent(name + ".png"))
    }

    static func renderTamper(_ model: AppModel, name: String, output: URL, dark: Bool = false) throws {
        let width: CGFloat = 680, height: CGFloat = 340
        let root = MacTamperSection(monitor: model.macHeartbeat, tighten: model.tighten, native: model.nativeProtection)
            .padding(StillDesign.Space.unit * 3)
            .frame(width: width, height: height, alignment: .topLeading)
            .background(StillDesign.Colour.paper)
            .preferredColorScheme(dark ? .dark : .light)
        let view = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false; window.contentView = view
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        view.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw ListError.invalid("Native renderer returned no image") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw ListError.invalid("PNG encoding failed") }
        try png.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
        window.close()
    }
}
#endif
