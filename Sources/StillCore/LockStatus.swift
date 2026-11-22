import Foundation

// The home surface of the App Store v1 build: the Screen Time lock with the physical key.
// Like MediaProtectionStatus, everything here is Foundation-only,
// so the state and its copy are tested on Linux. The SwiftUI that shows it is ProtectionHome.swift.

/// Everything the lock home needs to know, gathered from Screen Time, the App Group and the Keychain.
public struct LockInput: Equatable, Sendable {
    /// FamilyControls authorisation for this person on their own device (`.individual`).
    public var screenTimeAllowed: Bool
    public var appCount: Int
    public var categoryCount: Int
    public var keyPaired: Bool
    /// The shield and delete protection are meant to be applied right now.
    public var locked: Bool
    public init(screenTimeAllowed: Bool = false, appCount: Int = 0, categoryCount: Int = 0, keyPaired: Bool = false, locked: Bool = false) {
        self.screenTimeAllowed = screenTimeAllowed; self.appCount = appCount; self.categoryCount = categoryCount
        self.keyPaired = keyPaired; self.locked = locked
    }
    public var hasSelection: Bool { appCount > 0 || categoryCount > 0 }
}

public struct LockPrimaryAction: Equatable, Sendable {
    public enum Kind: String, Sendable { case allowScreenTime, chooseApps, makeKey, turnOn, turnOffWithKey }
    public var kind: Kind
    public var title: String
    /// Turning the lock off asks for the key; the button says so in its title.
    public var needsKey: Bool { kind == .turnOffWithKey }
}

public struct LockStatus: Equatable, Sendable {
    public var tone: MediaProtectionTone
    public var headline: String
    public var detail: String
    public var screenTime: String
    public var apps: String
    public var key: String
    public var primary: LockPrimaryAction

    /// Setup runs in a fixed order: Screen Time, then the apps, then the key. The lock can only be
    /// turned on once a key exists, because nothing else can turn it off.
    public static func resolve(_ input: LockInput) -> LockStatus {
        let rows = (screenTime: input.screenTimeAllowed ? "allowed" : "not allowed", apps: selection(input), key: input.keyPaired ? "paired" : "not paired")
        func status(_ tone: MediaProtectionTone, _ headline: String, _ detail: String, _ kind: LockPrimaryAction.Kind, _ title: String) -> LockStatus {
            LockStatus(tone: tone, headline: headline, detail: detail, screenTime: rows.screenTime, apps: rows.apps, key: rows.key,
                       primary: LockPrimaryAction(kind: kind, title: title))
        }
        if input.locked {
            // Screen Time access can be withdrawn in Settings. iOS then drops the shield, and the home says so.
            guard input.screenTimeAllowed else {
                return status(.attention, "Screen Time is off.", "allow it to relock.", .allowScreenTime, "allow Screen Time")
            }
            return status(.on, "all locked.", "only your key loosens it.", .turnOffWithKey, "turn off with your key")
        }
        if !input.screenTimeAllowed {
            return status(.off, "allow Screen Time.", "iOS asks once.", .allowScreenTime, "allow Screen Time")
        }
        if !input.hasSelection {
            return status(.off, "pick what should wait.", "", .chooseApps, "choose apps")
        }
        if !input.keyPaired {
            return status(.off, "make your key.", "it's the only way to loosen this.", .makeKey, "make key")
        }
        return status(.off, "the lock is off.", "turning it on is free. off takes your key.", .turnOn, "lock it")
    }

    /// "3 apps", "1 app, 2 categories", "None chosen". The choices themselves are opaque to Crossed.
    public static func selection(_ input: LockInput) -> String {
        var parts: [String] = []
        if input.appCount > 0 { parts.append("\(input.appCount) \(input.appCount == 1 ? "app" : "apps")") }
        if input.categoryCount > 0 { parts.append("\(input.categoryCount) \(input.categoryCount == 1 ? "category" : "categories")") }
        return parts.isEmpty ? "none chosen" : parts.joined(separator: ", ")
    }
}

/// Whether a request for the tighten sheet from outside the app's own buttons (W3's Control Center
/// control, through the app's `TightenEntry`) may take the person to the home and open it. Agreed
/// by W5, W2 and W3 on 20 November 2026. It only ever opens the sheet the home's button opens, and
/// it never tightens: that still needs a tap. It never takes someone home for nothing: if the
/// home's button wouldn't be there or couldn't open, the request is dropped where they are.
///
/// Only the full app's root (`MediaRoot`) takes requests. Crossed (App Store v1) has no such root,
/// so nothing takes a request there; `appStore` is a backstop.
///
/// The app takes every request, so one dropped now can never fire later, and asks `decide` once
/// the app is active and its first screen is decided. On `.popAndDeliver` it goes back to the home,
/// waits for the pop to finish, then asks `mayDeliver` again before the home's button is asked.
/// Times are seconds of system uptime, so setting the clock can't make a request fresh or stale.
public enum TightenEntryGate {
    /// A request older than this is dropped, so one that waited in the background never fires later.
    public static let freshFor: TimeInterval = 5

    public struct Input: Equatable, Sendable {
        public var requestedAt: TimeInterval
        public var now: TimeInterval
        /// App Store v1 (Crossed) has no tightening.
        public var appStore = false
        /// First run or onboarding is on screen.
        public var setupShowing = false
        /// A fixture, screenshot or preview session.
        public var preview = false
        /// A key prompt is up.
        public var awaitingKey = false
        /// A new key is part-way through pairing; leaving its screen would cancel it.
        public var pairingPending = false
        /// A newly paired key is being checked.
        public var verifyingPairing = false
        /// The app's own alert is showing.
        public var alertShowing = false
        /// Something is presented over the app's window: a sheet, picker or dialog.
        public var presented = false
        /// The home wouldn't show its tighten button, or a tap on it couldn't open the sheet
        /// (tightening unavailable or busy).
        public var buttonUnavailable = false

        public init(requestedAt: TimeInterval, now: TimeInterval) {
            self.requestedAt = requestedAt
            self.now = now
        }
    }

    public enum Reason: String, Equatable, Sendable {
        case stale, appStore, setup, preview, keyPrompt, pairing, alert, presented, noButton
    }

    public enum Decision: Equatable, Sendable {
        case drop(Reason)
        /// Go back to the home, then (after `mayDeliver`) ask its button to open the sheet.
        case popAndDeliver
    }

    public static func decide(_ input: Input) -> Decision {
        let age = input.now - input.requestedAt
        if age < 0 || age > freshFor { return .drop(.stale) }
        if input.appStore { return .drop(.appStore) }
        if input.setupShowing { return .drop(.setup) }
        if input.preview { return .drop(.preview) }
        if input.buttonUnavailable { return .drop(.noButton) }
        if let reason = blocker(awaitingKey: input.awaitingKey, pairingPending: input.pairingPending,
                                verifyingPairing: input.verifyingPairing, alertShowing: input.alertShowing,
                                presented: input.presented) {
            return .drop(reason)
        }
        return .popAndDeliver
    }

    /// The second check, after the pop and just before the home's button is asked. The wait for the
    /// pop is a guess; this check is what makes a late delivery safe.
    public static func mayDeliver(awaitingKey: Bool, pairingPending: Bool, verifyingPairing: Bool,
                                  alertShowing: Bool, presented: Bool) -> Bool {
        blocker(awaitingKey: awaitingKey, pairingPending: pairingPending, verifyingPairing: verifyingPairing,
                alertShowing: alertShowing, presented: presented) == nil
    }

    private static func blocker(awaitingKey: Bool, pairingPending: Bool, verifyingPairing: Bool,
                                alertShowing: Bool, presented: Bool) -> Reason? {
        if awaitingKey { return .keyPrompt }
        if pairingPending || verifyingPairing { return .pairing }
        if alertShowing { return .alert }
        if presented { return .presented }
        return nil
    }
}
