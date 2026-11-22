import Foundation
import SwiftUI
import StillCore
#if canImport(FamilyControls) && os(iOS)
import FamilyControls
import ManagedSettings
import DeviceActivity
#endif

// F4 Tighten now and Strict hours (docs/PRODUCT-ROADMAP.md). Tightening is never gated; loosening
// always needs the physical key. The rules are TightenPolicy in StillCore; the stores are
// TightenShield; this file is the wiring and the views. Copy is collected in docs/COPY.md.

enum TightenCopy {
    static func name(_ preset: TightenPreset) -> String {
        switch preset {
        case .media: return "X and Instagram"
        case .browsers: return "Browsers"
        case .allApps: return "All apps"
        case .callsOnly: return "Calls only"
        }
    }

    static func length(_ length: TightenLength) -> String {
        switch length {
        case .oneHour: return "For 1 hour"
        case .fourHours: return "For 4 hours"
        case .untilMorning: return "Until 06:00"
        }
    }

    static func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }

    static func window(_ strict: StrictHours) -> String {
        "\(clock(strict.startMinute)) to \(clock(strict.endMinute)), \(name(strict.scope.label))"
    }

    /// What iOS keeps working whatever OpenBrick asks. Shown wherever All apps or Calls only is offered.
    /// Why OpenBrick asks to be left open. Its own token can't be looked up or checked: Screen Time
    /// only names apps by opaque tokens, and only the picker hands those out.
    static let openBrickPrompt = "All apps and Calls only shield every app, and that can include OpenBrick. Choose OpenBrick in the next list, so you can still open it and end early with your key. OpenBrick can’t see which app you pick, so pick only OpenBrick. Either way, it ends on time by itself."

    static let alwaysAllowed = "iOS always keeps Phone and emergency calls working, and may keep Settings and a few other Apple apps open. Notifications and Lock Screen widgets can still show what’s in them, and Spotlight can still show web results. Calls only also turns off Siri."
}

@MainActor final class TightenController: ObservableObject {
    /// The last tighten.json read or written.
    @Published private(set) var file = TightenFile()
    /// tighten.json is there but can't be read. Shields stay as they are; only the key clears them.
    @Published private(set) var unreadable = false
    @Published var message: String?
    @Published private(set) var busy = false
    #if canImport(FamilyControls) && os(iOS)
    /// Picker selections for the two defaults. Saved as token strings in tighten.json.
    @Published var browserSelection = FamilyActivitySelection()
    @Published var allowSelection = FamilyActivitySelection()
    private let center = DeviceActivityCenter()
    #endif
    private let lockdown: ScreenTimeLockdown
    /// False for screenshot and fixture launches, which must never change Screen Time.
    private let live: Bool

    init(lockdown: ScreenTimeLockdown, live: Bool = true) {
        self.lockdown = lockdown
        self.live = live
        guard live else { return }
        load()
        reconcile()
        schedule()
    }

    /// Last desktop read in memory and persisted anchor, so a missing/corrupt tighten.json on Mac
    /// follows the exact same rules as `StillFilterDataProvider` (`DesktopTightenRead`).
    private static let desktopAnchorKey = "still.tighten.macAnchor"
    private var lastDesktopRead: DesktopTightenRead = .missing
    private var lastSavedAnchor: DesktopTightenAnchor?

    /// Where tighten.json lives: the App Group folder the Mac filter reads, on the Mac filter build.
    static var sharedDirectory: URL? {
        if sitesOnly {
            guard let group = Bundle.main.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String else { return nil }
            return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        }
        return ScreenTimeLockdown.stateDirectory
    }

    private static var fileURL: URL? { sharedDirectory?.appendingPathComponent(TightenFile.fileName) }

    static func readDesktopAnchor() -> DesktopTightenAnchor? {
        guard let data = UserDefaults.standard.data(forKey: desktopAnchorKey) else { return nil }
        return try? DesktopTightenAnchor.decode(data)
    }

    private func saveDesktopAnchor(_ anchor: DesktopTightenAnchor) {
        guard lastSavedAnchor != anchor else { return }
        if let data = try? DesktopTightenAnchor.encode(anchor) {
            UserDefaults.standard.set(data, forKey: Self.desktopAnchorKey)
            lastSavedAnchor = anchor
        }
    }

    /// The running tighten, if it hasn't ended.
    func active(at now: Date = Date()) -> TightenSession? { file.session.flatMap { $0.isActive(at: now) ? $0 : nil } }

    private var lastReconcile = Date.distantPast
    /// The tighten ended after the last reconcile, so its shield may still be on.
    var shieldMayBeStale: Bool { file.session.map { $0.endsAt > lastReconcile } ?? false }

    // MARK: Leaving OpenBrick open

    private static let askedAboutOpenBrickKey = "still.tighten.askedAboutOpenBrick"

    /// Build 8, the night tag (StartNightIntent): tonight's set until morning, through `tighten` and
    /// its checks. If that set would shield every app and the person hasn't yet been asked about
    /// leaving OpenBrick open, it doesn't start: OpenBrick could be shielded until morning with no
    /// way to end early. Says why in `message`. Never loosens.
    func startNight(key: PhysicalUnlockCoordinator, now: Date = Date(), calendar: Calendar = .current) {
        // Only in the evening and night: a tap in the day would hold the set until tomorrow morning.
        guard NightTag.isNight(now, calendar: calendar) else {
            message = "Not started. The night tag works from \(HomeCopy.clock(NightTag.eveningHour * 60)) to \(HomeCopy.clock(TightenLength.morningHour * 60))."
            return
        }
        let preset = NightTag.preset(strict: file.strict)
        if shouldAskAboutOpenBrick(for: preset) {
            message = "Not started. Open Tighten now once and choose \(TightenCopy.name(preset)), so you can leave OpenBrick open. Then the night tag can start it."
            return
        }
        tighten(preset, for: NightTag.length, key: key)
    }

    /// The first time All apps or Calls only is used with nothing left open, ask to leave OpenBrick
    /// open. Choosing it then is part of making the set: it goes into the allow list before any
    /// all-apps tighten or strict hours exist, so there's nothing for it to loosen.
    func shouldAskAboutOpenBrick(for preset: TightenPreset) -> Bool {
        // On a Mac, OpenBrick is never closed (DesktopAppRules), so there's nothing to ask.
        !sitesOnlyHere && (preset == .allApps || preset == .callsOnly) && file.allowedApps.isEmpty
            && !UserDefaults.standard.bool(forKey: Self.askedAboutOpenBrickKey)
    }

    func markAskedAboutOpenBrick() { UserDefaults.standard.set(true, forKey: Self.askedAboutOpenBrickKey) }

    /// For key rotation: something here is protecting (or can't be read, so assume it is).
    var protects: Bool { unreadable || active() != nil || file.strict != nil }

    func strictOn(at now: Date = Date()) -> Bool { file.strict.map { $0.isValid && $0.isActive(at: now, calendar: .current) } ?? false }

    /// The Mac protection build (desktop parity, Mac step 2). There's no Screen Time on the Mac, so
    /// tighten.json is the whole of it: the Mac website filter reads the file and blocks the sites
    /// (StillCore `DesktopSiteRules`). The rules for changing the file are the phone's, unchanged.
    static var sitesOnly: Bool {
        #if os(macOS) && STILL_PROTECTION_BUILD
        return true
        #else
        return false
        #endif
    }

    var available: Bool {
        #if canImport(FamilyControls) && os(iOS)
        return live
        #else
        return (live && Self.sitesOnly) || previewing
        #endif
    }

    /// Sites only here: the Mac filter build, or an offscreen render of it.
    var sitesOnlyHere: Bool { Self.sitesOnly || previewing }

    /// An offscreen render (SnapshotCapture) of the Mac filter build's screens: draws them as
    /// available with this file, and never writes anything. Only for a controller that isn't live.
    private(set) var previewing = false
    func preview(_ file: TightenFile) {
        guard !live else { return }
        previewing = true
        self.file = file
    }

    /// The sets this device can enforce. On the Mac, sites only, until it can block apps.
    var presets: [TightenPreset] { sitesOnlyHere ? DesktopAppRules.presets : TightenPreset.allCases }

    // MARK: Reading and writing

    private func observeForLookBack(_ file: TightenFile) {
        let session = file.session.map { DateInterval(start: $0.startedAt, end: max($0.endsAt, $0.startedAt)) }
        let window = file.strict.map { (startMinute: $0.startMinute, endMinute: $0.endMinute) }
        LookBackStore.update { $0.observeTighten(session: session, strictWindow: window) }
    }

    private func load() {
        if Self.sitesOnly {
            refreshFromDisk(initial: true)
            return
        }
        guard let url = Self.fileURL, FileManager.default.fileExists(atPath: url.path) else {
            file = TightenFile(); unreadable = false
            return
        }
        if let data = try? Data(contentsOf: url), let decoded = try? TightenFile.decode(data) {
            file = decoded
            unreadable = false
            // A session or strict hours saved before the look-back existed (or while it wasn't
            // recording) is picked up here. Observing the same file twice changes nothing.
            observeForLookBack(decoded)
        } else {
            unreadable = true
            message = "OpenBrick couldn’t read what you tightened, so everything stays shielded. Your key clears it."
        }
        #if canImport(FamilyControls) && os(iOS)
        browserSelection.applicationTokens = TightenShield.tokens(from: file.browserApps).tokens
        allowSelection.applicationTokens = TightenShield.tokens(from: file.allowedApps).tokens
        #endif
    }

    /// Re-read `tighten.json` on the Mac filter build using the exact same validation and missing-file
    /// transition rules as `StillFilterDataProvider` (`DesktopTightenRead`). Called on launch, when
    /// the screen appears or returns to the foreground, and before every write so an external delete
    /// or edit can't be quietly overwritten by a free action.
    private func refreshFromDisk(now: Date = Date(), initial: Bool = false) {
        guard live, Self.sitesOnly else { return }
        guard let directory = Self.sharedDirectory else { return }
        let raw = DesktopTightenRead.fromDisk(directory: directory)
        let afterMemory = raw.following(lastDesktopRead, now: now)
        let resolved = afterMemory == .unreadable ? .unreadable : afterMemory.following(anchor: Self.readDesktopAnchor(), now: now)
        lastDesktopRead = resolved
        switch resolved {
        case .missing:
            let empty = TightenFile()
            if file != empty { file = empty }
            if unreadable { unreadable = false }
            saveDesktopAnchor(DesktopTightenAnchor.from(.missing))
        case .readable(let decoded):
            let changed = initial || file != decoded
            if file != decoded { file = decoded }
            if unreadable { unreadable = false }
            saveDesktopAnchor(DesktopTightenAnchor.from(.readable(decoded)))
            if changed { observeForLookBack(decoded) }
        case .unreadable:
            let becameUnreadable = !unreadable
            if becameUnreadable { unreadable = true }
            saveDesktopAnchor(DesktopTightenAnchor.from(.unreadable))
            if becameUnreadable || message == nil {
                message = raw == .missing
                    ? "OpenBrick couldn’t find what you tightened, so the website filter keeps everything blocked. Your key clears it."
                    : "OpenBrick couldn’t read what you tightened, so the website filter keeps everything blocked. Your key clears it."
            }
        }
    }

    /// Write first, then change the stores, so the monitor never finds a shield its file doesn't explain.
    private func persist(_ next: TightenFile) -> Bool {
        guard live else { return false }
        guard let url = Self.fileURL else { message = "OpenBrick couldn’t find its shared folder. Nothing changed."; return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // No file protection: the monitor must read it at a strict-hours start even before
            // the phone is first unlocked after a restart. It holds opaque app tokens and times.
            #if os(iOS)
            try TightenFile.encode(next).write(to: url, options: [.atomic, .noFileProtection])
            #else
            try TightenFile.encode(next).write(to: url, options: .atomic)
            #endif
            file = next
            unreadable = false
            if Self.sitesOnly {
                let read = DesktopTightenRead.readable(next)
                lastDesktopRead = read
                saveDesktopAnchor(DesktopTightenAnchor.from(read))
            }
            observeForLookBack(next)
            // W3: the lock screen widget and Live Activity read this file; bring them in line.
            LockScreenPresenceSync.changed()
            return true
        } catch {
            message = "OpenBrick couldn’t save that. Nothing changed."
            return false
        }
    }

    /// Bring both shields in line with the file. Safe at any time: it only ever applies what the
    /// file says is on now, and an unreadable file changes nothing.
    func reconcile() {
        guard live else { return }
        lastReconcile = Date()
        if Self.sitesOnly {
            refreshFromDisk(now: lastReconcile)
        }
        #if canImport(FamilyControls) && os(iOS)
        TightenShield.reconcile(directory: ScreenTimeLockdown.stateDirectory, now: Date())
        // A tighten that's still on keeps an end wake registered, even if an early one already fired.
        if let session = active() { _ = TightenShield.scheduleTightenEnd(session.endsAt, now: Date()) }
        objectWillChange.send()
        #endif
    }

    // MARK: Scheduling

    private func schedule() {
        scheduleTighten()
        if !scheduleStrict() { message = "Strict hours are saved, but iOS wouldn’t schedule them. They apply when you open OpenBrick." }
    }

    private func scheduleTighten() {
        #if canImport(FamilyControls) && os(iOS)
        guard let session = active() else {
            center.stopMonitoring([DeviceActivityName(TightenPolicy.tightenActivity)])
            return
        }
        if !TightenShield.scheduleTightenEnd(session.endsAt, now: Date()) {
            message = "It’s on, but iOS wouldn’t schedule the end. It ends when you next open OpenBrick after then, or with your key."
        }
        #endif
    }

    /// Register both strict-hours wake-ups. Each replaces the old one without stopping it first,
    /// so a refusal leaves the working schedule in place. True when iOS accepted both.
    @discardableResult
    private func scheduleStrict() -> Bool {
        #if canImport(FamilyControls) && os(iOS)
        let start = DeviceActivityName(TightenPolicy.strictStartActivity), end = DeviceActivityName(TightenPolicy.strictEndActivity)
        guard let strict = file.strict, strict.isValid else { center.stopMonitoring([start, end]); return true }
        let wakes = TightenPolicy.wakes(for: strict)
        func components(_ minute: Int) -> DateComponents { DateComponents(hour: minute / 60, minute: minute % 60) }
        var accepted = true
        for (name, wake) in [(start, wakes.start), (end, wakes.end)] {
            let schedule = DeviceActivitySchedule(intervalStart: components(wake.startMinute), intervalEnd: components(wake.endMinute), repeats: true)
            if (try? center.startMonitoring(name, during: schedule)) != nil { continue }
            center.stopMonitoring([name])
            if (try? center.startMonitoring(name, during: schedule)) == nil { accepted = false }
        }
        return accepted
        #else
        return true
        #endif
    }

    // MARK: Sets

    private func scope(for preset: TightenPreset) -> TightenScope {
        #if canImport(FamilyControls) && os(iOS)
        return .preset(preset, mediaApps: TightenShield.strings(for: lockdown.mediaSelection.applicationTokens),
                       browserApps: file.browserApps, allowed: file.allowedApps)
        #else
        if sitesOnlyHere { return DesktopAppRules.scope(preset, allowed: file.allowedApps) ?? TightenScope() }
        return .preset(preset, mediaApps: [], browserApps: file.browserApps, allowed: file.allowedApps)
        #endif
    }

    private func unavailableReason(_ scope: TightenScope) -> String? {
        guard available else { return "Tighten now needs an iPhone, or OpenBrick’s Mac filter." }
        guard !unreadable else { return "Clear what you tightened with your key first." }
        if Self.sitesOnly {
            return scope.isEmpty ? "That set blocks apps, which OpenBrick can’t do on a Mac yet." : nil
        }
        guard lockdown.isApproved else { return "Allow Screen Time access first, in Lock-down." }
        guard !scope.isEmpty else { return "Choose X and Instagram in Lock-down first." }
        return nil
    }

    private func isLoosening(_ old: TightenSession?, to new: TightenSession?, now: Date) -> Bool {
        sitesOnlyHere ? DesktopAppRules.isLoosening(old, to: new, now: now) : TightenPolicy.isLoosening(old, to: new, now: now)
    }

    private func isLoosening(_ old: StrictHours?, to new: StrictHours?) -> Bool {
        sitesOnlyHere ? DesktopAppRules.isLoosening(old, to: new) : TightenPolicy.isLoosening(old, to: new)
    }

    // MARK: Tighten now

    /// One tap, no key. Adds to whatever is running and keeps the later end.
    func tighten(_ preset: TightenPreset, for length: TightenLength, key: PhysicalUnlockCoordinator) {
        message = nil
        refreshFromDisk()
        let scope = scope(for: preset)
        if let reason = unavailableReason(scope) { message = reason; return }
        // Not a key tap: a paired key, so that ending early, or clearing a file that can't be
        // read, is always possible.
        guard key.configured else { message = "Make a key first, so you can end it early if you need to."; return }
        let now = Date()
        let next = TightenPolicy.adding(scope, until: TightenPolicy.endDate(length, from: now, calendar: .current), to: file.session, now: now)
        // `adding` never loosens; this is a guard against a future change to it.
        guard !isLoosening(file.session, to: next, now: now) else { return }
        var updated = file
        updated.session = next
        guard persist(updated) else { return }
        #if canImport(FamilyControls) && os(iOS)
        TightenShield.apply(next.scope, to: TightenShield.tightenStore,
                           denyRemoval: AppDeletionShield.denyRemoval(directory: ScreenTimeLockdown.stateDirectory, now: now))
        scheduleTighten()
        #endif
        // Tightening more cancels a wait to end early: the key and the wait start again for what's on now.
        LoosenCooldownStore.remove(.endTightenEarly)
        if message == nil { message = "Tightened until \(next.endsAt.formatted(date: .omitted, time: .shortened))." }
    }

    /// Ending early needs the key, then a 10-minute wait (build 6, `LoosenCooldown`): the key starts
    /// it, and the early end happens when the person comes back after it and asks again, with no key
    /// then. With an unreadable file, the key tap clears both shields at once and starts the file
    /// again, so nothing can be stuck for good.
    func endEarly(using key: PhysicalUnlockCoordinator) async {
        message = nil
        refreshFromDisk()
        guard live, unreadable || active() != nil else { return }
        if !unreadable, let session = active() {
            switch LoosenCooldownStore.step(.endTightenEarly, sessionStart: session.startedAt) {
            case .waiting(let until):
                message = "Still waiting. You can finish ending it from \(LoosenCooldownStore.waitWords(until)), with no key."
                return
            case .needsKey:
                guard await key.request(.endTightenEarly) else { message = "The key wasn’t given, so it’s still on."; return }
                refreshFromDisk()
                guard !unreadable else { message = "Clear what you tightened with your key first."; return }
                guard let current = active(), current.startedAt == session.startedAt else { message = "What you tightened changed meanwhile. Try again."; return }
                let entry = LoosenCooldown(action: .endTightenEarly, keyAt: Date(), sessionStart: current.startedAt)
                guard LoosenCooldownStore.start(entry) else { message = "OpenBrick couldn’t start the wait, so it’s still on. Try again."; return }
                message = "Your key worked. It stays on for a 10-minute wait. Come back from \(LoosenCooldownStore.waitWords(entry.readyAt)) and end it again to finish, with no key, before \(LoosenCooldownStore.waitWords(entry.lapsesAt))."
                return
            case .finish:
                break
            }
        } else {
            guard await key.request(.endTightenEarly) else { message = "The key wasn’t given, so it’s still on."; return }
            refreshFromDisk()
            guard unreadable else { message = "What you tightened changed meanwhile. Try again."; return }
        }
        if unreadable {
            #if canImport(FamilyControls) && os(iOS)
            TightenShield.clear(TightenShield.tightenStore)
            TightenShield.clear(TightenShield.strictStore)
            // Cleared with the key: a window for deleting apps mustn't put the block back on them,
            // even if the file below can't be saved.
            for store in [TightenShield.tightenStore, TightenShield.strictStore, TightenShield.guardStore] {
                AppDeletionShield.forget(store, directory: ScreenTimeLockdown.stateDirectory)
            }
            #endif
            // On the Mac the filter reads an unreadable file as fully tightened; only a new one ends that.
            let saved = persist(TightenFile())
            if Self.sitesOnly && !saved { return }
            schedule()
            message = "Cleared. Nothing is tightened, and strict hours are off."
            return
        }
        var updated = file
        updated.session = nil
        // Only clear once the file agrees, or the monitor would put it back at its next wake-up.
        guard persist(updated) else { return }
        #if canImport(FamilyControls) && os(iOS)
        TightenShield.clear(TightenShield.tightenStore)
        scheduleTighten()
        #endif
        LoosenCooldownStore.remove(.endTightenEarly)
        message = "Ended early."
    }

    // MARK: Strict hours

    /// The strict hours a draft would save, built from the current defaults.
    func draft(start: Int, end: Int, preset: TightenPreset) -> StrictHours {
        StrictHours(startMinute: start, endMinute: end, scope: scope(for: preset))
    }

    func strictChangeNeedsKey(_ new: StrictHours?) -> Bool { isLoosening(file.strict, to: new) }

    /// Save or remove (nil) strict hours. Adding or tightening is free; anything that loosens asks
    /// for the key first.
    @discardableResult
    func saveStrict(_ new: StrictHours?, using key: PhysicalUnlockCoordinator) async -> Bool {
        message = nil
        refreshFromDisk()
        guard available else { message = "Strict hours need an iPhone, or OpenBrick’s Mac filter."; return false }
        guard !unreadable else { message = "Clear what you tightened with your key first."; return false }
        if let new {
            if let reason = unavailableReason(new.scope) { message = reason; return false }
            guard new.durationMinutes >= StrictHours.minimumMinutes, new.isValid else { message = "Make the window at least 15 minutes long."; return false }
            // Without a key they could never be changed or removed again.
            guard key.configured else { message = "Make a key first. You’ll need it to change or remove strict hours."; return false }
        }
        let old = file.strict
        if isLoosening(old, to: new) {
            busy = true
            let given = await key.request(.loosenStrictHours)
            busy = false
            guard given else { message = "The key wasn’t given, so strict hours haven’t changed."; return false }
            refreshFromDisk()
            guard !unreadable else { message = "Clear what you tightened with your key first."; return false }
            // Something else changed them while the key was being read: start again.
            guard file.strict == old else { message = "Strict hours changed meanwhile. Try again."; return false }
        }
        let before = file
        var updated = file
        updated.strict = new
        guard persist(updated) else { return false }
        reconcile()
        guard scheduleStrict() else {
            // Without both wake-ups strict hours would only work while OpenBrick is open. Put
            // the old ones back; that's never looser than what was asked for.
            if persist(before) { reconcile(); scheduleStrict() }
            message = "iOS wouldn’t schedule strict hours, so nothing changed. Try again."
            return false
        }
        if message == nil { message = new.map { "Strict hours saved: \(TightenCopy.window($0))." } ?? "Strict hours removed." }
        return true
    }

    /// The defaults for the next tighten or save. Changing them changes nothing already running or
    /// saved, so they're free.
    func saveBrowsers() {
        #if canImport(FamilyControls) && os(iOS)
        guard live, !unreadable else { return }
        var updated = file
        updated.browserApps = TightenShield.strings(for: browserSelection.applicationTokens)
        _ = persist(updated)
        #endif
    }

    /// Mac: the apps left open under All apps (DesktopAppRules tokens). A default for the next
    /// tighten or save, like the phone's, so changing it is free; nothing running changes.
    func saveAllowedMacApps(_ bundleIDs: Set<String>) {
        guard live, Self.sitesOnly, !unreadable else { return }
        var updated = file
        updated.allowedApps = Set(bundleIDs.map(DesktopAppRules.token(bundleID:)))
        _ = persist(updated)
    }

    /// The bundle identifiers in the Mac allow list.
    var allowedMacApps: Set<String> { Set(file.allowedApps.compactMap(DesktopAppRules.bundleID(token:))) }

    func saveAllowed() {
        #if canImport(FamilyControls) && os(iOS)
        guard live, !unreadable else { return }
        var updated = file
        updated.allowedApps = TightenShield.strings(for: allowSelection.applicationTokens)
        _ = persist(updated)
        #endif
    }
}

// MARK: - Home

/// "Tighten now" on the home: pick a set, then a length. Shows what's on and how to end it.
struct TightenNowControls: View {
    @ObservedObject var tighten: TightenController
    @ObservedObject var key: PhysicalUnlockCoordinator
    /// The home's main action when nothing else needs doing: an ink pill instead of a soft one.
    var prominent = false
    /// The line saying what's tightened and until when. The home says it in its headline instead.
    var showsStatus = true
    /// A fixture launch: draw the button as if available (true while "tightened"), and do nothing.
    var preview: Bool? = nil
    /// The home's button answers W3's Control Center control (TightenEntry, MediaHome.swift): on a
    /// delivery it opens the sheet only when a tap would, and only if the sheet isn't already up.
    var answersEntry = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmEnd = false
    @State private var choosing = false
    @ObservedObject private var entry = TightenEntry.shared

    /// The button's one enabled test, shared by a tap and by TightenEntry.
    private var buttonDisabled: Bool { preview == nil && (!tighten.available || tighten.busy || key.isAwaitingKey) }

    /// One button that opens the tighten sheet (TightenSheet.swift). On the Mac, where there is no
    /// Screen Time, it stays disabled.
    @ViewBuilder private func tightenButton(running: TightenSession?) -> some View {
        Button { choosing = true } label: {
            Label(running == nil ? "tighten now" : "tighten more", systemImage: "bolt")
        }
        .modifier(TightenButtonLook(prominent: prominent && running == nil))
        .disabled(buttonDisabled)
        .accessibilityIdentifier("media.home.tighten")
        // Never in a preview; never over its own open sheet; never when a tap couldn't open it.
        .onChange(of: entry.delivery) { _, delivery in
            guard answersEntry, delivery != nil, preview == nil, !choosing, !confirmEnd, !buttonDisabled else { return }
            choosing = true
        }
        #if os(iOS)
        .sheet(isPresented: $choosing) {
            TightenSheet(tighten: tighten, key: key, preview: preview != nil, previewRunning: running)
        }
        #endif
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let running = preview.map { $0 ? TightenSession(scope: TightenScope(), startedAt: context.date, endsAt: context.date) : nil } ?? tighten.active(at: context.date)
            VStack(alignment: .leading, spacing: StillDesign.Space.unit) {
                tightenButton(running: running)
                if let running, showsStatus {
                    Text("\(TightenCopy.name(running.scope.label)) until \(running.endsAt.formatted(date: .omitted, time: .shortened)). Ending early needs your key, then a 10-minute wait.")
                        .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("media.home.tighten-status")
                }
                if running != nil || tighten.unreadable {
                    Button { if preview == nil { confirmEnd = true } } label: {
                        HStack(spacing: StillDesign.Space.unit) {
                            Text(tighten.unreadable ? "clear with your key" : "end early")
                            StillKeyGlyph()
                        }
                    }
                    .buttonStyle(StillLinkButtonStyle())
                    .disabled(key.isAwaitingKey)
                    .accessibilityIdentifier("media.home.tighten-end")
                    if preview == nil, let running, !tighten.unreadable {
                        LoosenCooldownNote(action: .endTightenEarly, sessionStart: running.startedAt)
                    }
                }
                if let message = tighten.message {
                    Text(message).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onAppear { tighten.reconcile() }
        // Take the shield off on time while the home is open, rather than at the next return.
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
            if let session = tighten.file.session, !session.isActive(at: Date()), tighten.shieldMayBeStale { tighten.reconcile() }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { tighten.reconcile() } }
        .confirmationDialog("end it early?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("end early", role: .destructive) { Task { await tighten.endEarly(using: key) } }
            Button("keep it on", role: .cancel) {}
        } message: { Text(tighten.unreadable ? "you'll need your key. it clears at once." : LoosenCooldownStore.dialogLine(.endTightenEarly, sessionStart: tighten.active()?.startedAt)) }
    }
}

/// The tighten button's pill: ink when it is the home's one action, soft beside another.
private struct TightenButtonLook: ViewModifier {
    let prominent: Bool
    func body(content: Content) -> some View {
        if prominent { content.buttonStyle(StillPrimaryButtonStyle()) } else { content.buttonStyle(StillSecondaryButtonStyle()) }
    }
}

/// An action held back while OpenBrick asks to be left open.
struct TightenStep: Identifiable {
    let id = UUID()
    let run: @MainActor () -> Void
}

/// Asks to leave OpenBrick open, then carries on with the held-back step whatever the answer.
struct OpenBrickEscapePrompt: ViewModifier {
    @ObservedObject var tighten: TightenController
    @Binding var pending: TightenStep?
    @State private var choosing = false

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Leave OpenBrick open?", isPresented: Binding(
                get: { pending != nil && !choosing },
                set: { if !$0 && !choosing { pending = nil } }), titleVisibility: .visible) {
                #if canImport(FamilyControls) && os(iOS)
                Button("Choose OpenBrick") { choosing = true }
                #endif
                Button("Continue without it") { finish() }
                Button("Cancel", role: .cancel) { pending = nil }
            } message: { Text(TightenCopy.openBrickPrompt) }
            #if canImport(FamilyControls) && os(iOS)
            .familyActivityPicker(isPresented: $choosing, selection: $tighten.allowSelection)
            .onChange(of: choosing) { _, presented in
                if !presented {
                    tighten.saveAllowed()
                    finish()
                }
            }
            #endif
    }

    private func finish() {
        tighten.markAskedAboutOpenBrick()
        let step = pending
        pending = nil
        step?.run()
    }
}

// MARK: - Lock-down settings

/// The Strict hours section of the older lock-down screen: the same editor as the strict hours page.
struct StrictHoursSection: View {
    @ObservedObject var tighten: TightenController
    @ObservedObject var key: PhysicalUnlockCoordinator

    var body: some View {
        StillSection("Strict hours") {
            StrictHoursEditor(tighten: tighten, key: key, showsMessage: !tighten.sitesOnlyHere).padding(.top, StillDesign.Space.unit * 2)
        }
    }
}

#if os(macOS)
/// Tighten now on the Mac (desktop parity, Mac step 2). The phone opens a sheet; the Mac shows the
/// choice in place. Same controller, same rules: tightening is free, ending early needs the key and
/// then the 10-minute wait. OpenBrick's website filter enforces it by reading tighten.json.
struct MacTightenSection: View {
    @ObservedObject var tighten: TightenController
    @ObservedObject var key: PhysicalUnlockCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @State private var preset = TightenPreset.media
    @State private var length = TightenLength.oneHour
    @State private var confirmEnd = false

    var body: some View {
        StillSection("Tighten now") {
            if tighten.available {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    controls(running: tighten.active(at: context.date))
                }
            } else {
                StillNote("Tighten now on a Mac needs OpenBrick’s Mac filter build.")
            }
        }
        .onAppear { tighten.reconcile() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { tighten.reconcile() } }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in tighten.reconcile() }
        .confirmationDialog("end it early?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("end early", role: .destructive) { Task { await tighten.endEarly(using: key) } }
            Button("keep it on", role: .cancel) {}
        } message: { Text(tighten.unreadable ? "you'll need your key. it clears at once." : LoosenCooldownStore.dialogLine(.endTightenEarly, sessionStart: tighten.active()?.startedAt)) }
    }

    @ViewBuilder private func controls(running: TightenSession?) -> some View {
        VStack(alignment: .leading, spacing: StillDesign.Space.unit) {
            ForEach(tighten.presets, id: \.self) { option in
                StillChoiceRow(title: TightenCopy.choice(option), note: TightenCopy.stays(option, sitesOnly: true), selected: preset == option) { preset = option }
                    .accessibilityIdentifier("mac.tighten.preset.\(option.rawValue)")
            }
            Picker("for", selection: $length) {
                ForEach(TightenLength.allCases, id: \.self) { Text(TightenCopy.shortLength($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("mac.tighten.length")
            Button(running == nil ? "tighten now" : "tighten more") { tighten.tighten(preset, for: length, key: key) }
                .buttonStyle(StillPrimaryButtonStyle())
                .disabled(tighten.busy || key.isAwaitingKey)
                .accessibilityIdentifier("mac.tighten.start")
            if let running {
                Text("\(TightenCopy.name(running.scope.label)) until \(running.endsAt.formatted(date: .omitted, time: .shortened)). Ending early needs your key, then a 10-minute wait.")
                    .font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("mac.tighten.status")
            }
            if running != nil || tighten.unreadable {
                Button { confirmEnd = true } label: {
                    HStack(spacing: StillDesign.Space.unit) {
                        Text(tighten.unreadable ? "clear with your key" : "end early")
                        StillKeyGlyph()
                    }
                }
                .buttonStyle(StillLinkButtonStyle())
                .disabled(key.isAwaitingKey)
                .accessibilityIdentifier("mac.tighten.end")
                if let running, !tighten.unreadable { LoosenCooldownNote(action: .endTightenEarly, sessionStart: running.startedAt) }
            }
            if let message = tighten.message {
                Text(message).font(StillDesign.Typeface.note).foregroundStyle(StillDesign.Colour.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            StillNote("Tightening is free and adds to whatever is on. OpenBrick’s website filter blocks the sites, so it needs to be on (Diagnostics). It follows this Mac’s clock.")
        }
    }
}
#endif
