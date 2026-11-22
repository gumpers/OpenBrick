#if os(iOS) && canImport(ManagedSettings) && canImport(FamilyControls)
import Foundation
import ManagedSettings
import DeviceActivity
#if !STILL_ACTIVITY_MONITOR
import StillCore
#endif

/// The key-gated window for deleting apps (StillCore AppDeletionWindow), as ManagedSettings.
/// Compiled into the app and the DeviceActivity monitor (scripts/generate_xcode.py).
///
/// iOS combines OpenBrick's named stores by taking the most restrictive value, so one store saying
/// "deny" keeps every app undeletable. Opening the window therefore lifts the setting in every store
/// that has it on, and each writer (ScreenTimeLockdown, the monitor's reassert, TightenShield) asks
/// `denyRemoval` before it sets the value again. Closing puts `true` straight back on the stores the
/// window lifted, then lets the tighten stores settle from their file.
enum AppDeletionShield {
    static let lockdownStore = ManagedSettingsStore.Name("still.lockdown")
    /// Every store that sets `application.denyAppRemoval`.
    static let stores: [ManagedSettingsStore.Name] = [
        lockdownStore, TightenShield.tightenStore, TightenShield.strictStore, TightenShield.guardStore,
    ]

    /// What `application.denyAppRemoval` should hold now: true, or nil while the window is open.
    static func denyRemoval(directory: URL?, now: Date = Date()) -> Bool? {
        let data = directory.flatMap { try? Data(contentsOf: $0.appendingPathComponent(AppDeletionWindow.fileName)) }
        return AppDeletionWindow.deniesRemoval(fileData: data, now: now) ? true : nil
    }

    /// Open the window: register the wakes that close it, write it with the stores it's about to lift,
    /// then lift them. Returns the window, or nil when nothing was opened. Fail closed: if iOS won't
    /// register the closing wake, or the file can't be written, the window doesn't open.
    static func open(directory: URL?, now: Date = Date()) -> AppDeletionWindow? {
        guard let directory else { return nil }
        // An earlier window that's due is closed first, so the monitor (woken by the new wakes) finds
        // nothing of it left to close over the new file.
        closeIfDue(directory: directory, judgedAt: now)
        let lifted = stores.filter { ManagedSettingsStore(named: $0).application.denyAppRemoval == true }
        // Stores an earlier window still holds open read as lifted now: keep them on the list.
        let window = AppDeletionWindow.opening(at: now, denying: lifted.map(\.rawValue), previous: read(directory))
        guard schedule(AppDeletionWindow.activity, endingAt: window.openUntil, now: now) else { return nil }
        // Best effort: the app and every monitor callback also close it when they find it due.
        _ = schedule(AppDeletionWindow.backupActivity, endingAt: window.openUntil.addingTimeInterval(AppDeletionWindow.backupDelay), now: now)
        guard write(window, to: directory) else {
            DeviceActivityCenter().stopMonitoring([DeviceActivityName(AppDeletionWindow.activity),
                                                   DeviceActivityName(AppDeletionWindow.backupActivity)])
            return nil
        }
        for name in lifted { ManagedSettingsStore(named: name).application.denyAppRemoval = nil }
        return window
    }

    /// If the window has ended and its stores aren't back yet, put `true` back on every store it lifted
    /// (no other file is read, so nothing unreadable can stop it), mark it closed, then bring the
    /// tighten stores in line with their file (one that ended meanwhile is cleared). `judgedAt` lets a
    /// closing wake that fires a little early still count. True when it closed the window; the caller
    /// then re-applies the lock-down if it's on, which covers a lock-down applied during the window.
    @discardableResult
    static func closeIfDue(directory: URL?, judgedAt: Date = Date()) -> Bool {
        guard let directory, let window = read(directory) else { return false }
        let names = window.storesToRestore(at: judgedAt)
        guard !window.restored, !window.isOpen(at: judgedAt) else { return false }
        for name in names { ManagedSettingsStore(named: ManagedSettingsStore.Name(name)).application.denyAppRemoval = true }
        // Mark it closed only if it's still the same window: the other process may have just opened
        // a new one, whose stores must stay listed.
        if let current = read(directory), current.openUntil == window.openUntil, !current.restored {
            _ = write(current.closed(), to: directory)
        }
        TightenShield.reconcile(directory: directory, now: Date())
        return true
    }

    /// `store` was cleared by its owner (the lock-down released, a tighten ended early), so closing
    /// mustn't put a block back on it.
    static func forget(_ store: ManagedSettingsStore.Name, directory: URL?) {
        guard let directory, let window = read(directory), !window.restored else { return }
        _ = write(window.forgetting(store.rawValue), to: directory)
    }

    static func read(_ directory: URL) -> AppDeletionWindow? {
        (try? Data(contentsOf: directory.appendingPathComponent(AppDeletionWindow.fileName))).flatMap { try? AppDeletionWindow.decode($0) }
    }

    private static func write(_ window: AppDeletionWindow, to directory: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try window.encoded().write(to: directory.appendingPathComponent(AppDeletionWindow.fileName), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    fileprivate static func schedule(_ activity: String, endingAt end: Date, now: Date) -> Bool {
        guard let interval = AppDeletionWindow.monitorInterval(endingAt: end, now: now) else { return false }
        let parts: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        let schedule = DeviceActivitySchedule(intervalStart: Calendar.current.dateComponents(parts, from: interval.start),
                                              intervalEnd: Calendar.current.dateComponents(parts, from: interval.end),
                                              repeats: false)
        let center = DeviceActivityCenter()
        let name = DeviceActivityName(activity)
        if (try? center.startMonitoring(name, during: schedule)) != nil { return true }
        // Some iOS versions refuse to replace a running activity: stop it and try once more.
        center.stopMonitoring([name])
        return (try? center.startMonitoring(name, during: schedule)) != nil
    }
}
/// The key-gated window for installing an app while the lock-down blocks installs (StillCore
/// AppInstallWindow; build 4). Only the lock-down store carries the lock-down's block, so only it is
/// lifted; a tighten or strict hours keeps its own block, and iOS takes the most restrictive value.
enum AppInstallShield {
    /// What the lock-down store's `application.denyAppInstallation` should hold now.
    static func denyInstall(state: LockdownState, directory: URL?, now: Date = Date()) -> Bool? {
        let data = directory.flatMap { try? Data(contentsOf: $0.appendingPathComponent(AppInstallWindow.fileName)) }
        return AppInstallWindow.deniesInstall(locked: state.locked, blockAppInstalls: state.blockAppInstalls,
                                              windowData: data, now: now) ? true : nil
    }

    /// Open the window: register the wakes that close it, write it, then lift the lock-down store's
    /// block. Nil when nothing opened. Fail closed: no closing wake, or no file, no window.
    static func open(directory: URL?, now: Date = Date()) -> AppInstallWindow? {
        guard let directory else { return nil }
        closeIfDue(directory: directory, judgedAt: now)
        let window = AppInstallWindow.opening(at: now)
        guard AppDeletionShield.schedule(AppInstallWindow.activity, endingAt: window.openUntil, now: now) else { return nil }
        _ = AppDeletionShield.schedule(AppInstallWindow.backupActivity,
                                       endingAt: window.openUntil.addingTimeInterval(AppDeletionWindow.backupDelay), now: now)
        guard write(window, to: directory) else {
            DeviceActivityCenter().stopMonitoring([DeviceActivityName(AppInstallWindow.activity),
                                                   DeviceActivityName(AppInstallWindow.backupActivity)])
            return nil
        }
        ManagedSettingsStore(named: AppDeletionShield.lockdownStore).application.denyAppInstallation = nil
        return window
    }

    /// If the window has ended and the block isn't back yet, put `true` back on the lock-down store,
    /// then mark it closed. The one exception: lockdown.json read cleanly says the block is off
    /// (released, or the option off), so nothing is stranded on an unlocked phone. An unreadable
    /// lockdown.json puts it back (fail closed). The caller re-applies the lock-down, which settles
    /// the value from lockdown.json. True when it closed the window.
    @discardableResult
    static func closeIfDue(directory: URL?, judgedAt: Date = Date()) -> Bool {
        guard let directory, let window = read(directory), window.isDue(at: judgedAt) else { return false }
        let lockdown = (try? Data(contentsOf: directory.appendingPathComponent(LockdownState.fileName)))
            .flatMap { try? JSONDecoder().decode(LockdownState.self, from: $0) }
        if lockdown.map({ $0.locked && $0.blockAppInstalls }) ?? true {
            ManagedSettingsStore(named: AppDeletionShield.lockdownStore).application.denyAppInstallation = true
        }
        if let current = read(directory), current.openUntil == window.openUntil, !current.restored {
            _ = write(current.closed(), to: directory)
        }
        return true
    }

    /// The lock-down was released, which cleared its store: closing mustn't put a block back there.
    static func forget(directory: URL?) {
        guard let directory, let window = read(directory), !window.restored else { return }
        _ = write(window.closed(), to: directory)
    }

    static func read(_ directory: URL) -> AppInstallWindow? {
        (try? Data(contentsOf: directory.appendingPathComponent(AppInstallWindow.fileName))).flatMap { try? AppInstallWindow.decode($0) }
    }

    private static func write(_ window: AppInstallWindow, to directory: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try window.encoded().write(to: directory.appendingPathComponent(AppInstallWindow.fileName), options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
#endif
