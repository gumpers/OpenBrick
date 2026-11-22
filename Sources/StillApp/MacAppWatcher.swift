#if os(macOS)
import AppKit
import SwiftUI
import StillCore

// Desktop parity, Mac step 5: while All apps is
// on, OpenBrick quits other apps when they open, except the allow list, OpenBrick and the essentials
// (StillCore `DesktopAppRules`). Without Apple's Endpoint Security entitlement this is the fallback:
// a blocked app flashes open before it closes, and quitting OpenBrick stops it. The website filter
// cuts every browser's network meanwhile, which keeps working without the app.

@MainActor final class MacAppWatcher: ObservableObject {
    /// How many apps were closed since OpenBrick opened. Shown on the Lock-down screen; never saved.
    @Published private(set) var closedCount = 0
    private let live: Bool
    private var started = false
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    private let own = Bundle.main.bundleIdentifier
    /// Apps asked to quit and not gone yet, so a launch and a sweep don't close one twice.
    private var closing: Set<pid_t> = []
    /// The last read, so a file deleted while it protected something reads as unreadable, as the
    /// filter and the controller read it.
    private var lastRead: DesktopTightenRead = .missing

    init(live: Bool) { self.live = live }

    /// The Mac filter build only, and never on a screenshot or fixture launch.
    var available: Bool { live && TightenController.sitesOnly }

    func start() {
        guard available, !started else { return }
        started = true
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.check([app].compactMap { $0 }) }
        }
        // A sweep catches apps already open when a tighten or strict hours start.
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweep() }
        }
        // Common modes, so it keeps sweeping while a menu (the menu bar's included) is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        sweep()
    }

    func sweep() { check(NSWorkspace.shared.runningApplications) }

    private func scope() -> DesktopAppScope {
        guard let directory = TightenController.sharedDirectory else { return DesktopAppScope() }
        let now = Date()
        let afterMemory = DesktopTightenRead.fromDisk(directory: directory).following(lastRead, now: now)
        let read = afterMemory == .unreadable ? .unreadable : afterMemory.following(anchor: TightenController.readDesktopAnchor(), now: now)
        lastRead = read
        return DesktopAppRules.appScope(read, now: now, calendar: .autoupdatingCurrent)
    }

    private func check(_ apps: [NSRunningApplication]) {
        let candidates = apps.filter { $0.activationPolicy == .regular && !$0.isTerminated }
        guard !candidates.isEmpty else { return }
        let scope = scope()
        guard !scope.isEmpty else { return }
        for app in candidates where !closing.contains(app.processIdentifier) {
            let isSystemApp = app.bundleURL?.path.hasPrefix("/System/") ?? false
            guard DesktopAppRules.closes(bundleID: app.bundleIdentifier, scope: scope, own: own, isSystemApp: isSystemApp) else { continue }
            let pid = app.processIdentifier
            closing.insert(pid)
            closedCount += 1
            // Ask first, as Quit does; then force it if it's still open 3 s later.
            app.terminate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                if !app.isTerminated { app.forceTerminate() }
                self?.closing.remove(pid)
            }
        }
    }
}

/// One app in /Applications, for the allow list.
struct MacInstalledApp: Identifiable, Hashable {
    let id: String   // bundle identifier
    let name: String

    static let fixtures = [MacInstalledApp(id: "com.example.calendar", name: "Calendar"),
                           MacInstalledApp(id: "com.example.chat", name: "Chat"),
                           MacInstalledApp(id: "com.example.notes", name: "Notes"),
                           MacInstalledApp(id: "com.example.music", name: "Music")]

    /// Apps in /Applications and ~/Applications (one level, plus Utilities), by name. Reads only
    /// each bundle's Info.plist through `Bundle`.
    static func installed(excluding own: String?) -> [MacInstalledApp] {
        let fm = FileManager.default
        var folders = [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/Applications/Utilities"),
                       URL(fileURLWithPath: "/System/Applications"), URL(fileURLWithPath: "/System/Applications/Utilities")]
        if let home = fm.urls(for: .applicationDirectory, in: .userDomainMask).first { folders.append(home) }
        var seen = Set<String>(), result: [MacInstalledApp] = []
        for folder in folders {
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for url in items where url.pathExtension == "app" {
                guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, id != own,
                      !DesktopAppRules.essentials.contains(id), seen.insert(id).inserted else { continue }
                let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                result.append(MacInstalledApp(id: id, name: name))
            }
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// The allow list for All apps on the Mac, and what the watcher has done. Changing the list is free:
/// it applies the next time All apps starts or strict hours are saved, like the phone's.
struct MacAppsSection: View {
    @ObservedObject var tighten: TightenController
    @ObservedObject var watcher: MacAppWatcher
    @State private var apps: [MacInstalledApp] = []
    @State private var showAll = false

    var body: some View {
        StillSection("Apps left open") {
            if tighten.available {
                let allowed = tighten.allowedMacApps
                StillNote("All but essentials quits other apps when they open. OpenBrick, Finder and System Settings always stay. Choose any others to leave open. Changes apply the next time it starts.")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(showAll ? apps : Array(apps.prefix(8))) { app in
                        StillToggleRow(label: app.name, isOn: Binding(
                            get: { allowed.contains(app.id) },
                            set: { on in
                                let current = tighten.allowedMacApps
                                tighten.saveAllowedMacApps(on ? current.union([app.id]) : current.subtracting([app.id]))
                            }))
                            .disabled(tighten.busy || tighten.unreadable)
                            .accessibilityIdentifier("mac.apps.allow.\(app.id)")
                    }
                }
                if apps.count > 8 {
                    Button(showAll ? "show fewer" : "show all \(apps.count)") { showAll.toggle() }
                        .buttonStyle(StillLinkButtonStyle())
                }
                if watcher.closedCount > 0 {
                    StillNote("Closed \(watcher.closedCount) \(watcher.closedCount == 1 ? "app" : "apps") since OpenBrick opened.")
                        .accessibilityIdentifier("mac.apps.closed")
                }
                StillNote("Without Apple’s Endpoint Security permission, a closed app opens for a moment first, unsaved changes in it can be lost, and quitting OpenBrick stops this. The website filter keeps blocking browsers either way.")
            } else {
                StillNote("Closing apps on a Mac needs OpenBrick’s Mac filter build.")
            }
        }
        .onAppear {
            guard apps.isEmpty else { return }
            // An offscreen render shows made-up apps, never what's installed on this Mac.
            if tighten.previewing { apps = MacInstalledApp.fixtures; return }
            let own = Bundle.main.bundleIdentifier
            Task.detached(priority: .utility) {
                let found = MacInstalledApp.installed(excluding: own)
                await MainActor.run { apps = found }
            }
        }
    }
}
#endif
