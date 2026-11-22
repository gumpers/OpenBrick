import Foundation

/// Actions that can weaken or remove Still protection.
public enum PhysicalUnlockAction: String, Codable, CaseIterable, Sendable {
    case disableFilter
    case removeFilter
    case recoveryPause
    case releaseLockdown
    case rotateKey
    /// On-device media filter off-ramps (docs/ON-DEVICE-MEDIA-FILTER.md, section 4).
    case stopMediaFilter
    case pauseMediaFilter
    case weakenMediaPolicy
    case removeMediaFilter
    case replaceCertificate
    /// Show the Screen Time passcode OpenBrick keeps (docs/SCREEN-TIME-PASSCODE-CHECK.md).
    case revealScreenTimePasscode
    /// F4: end a Tighten now before its time, or clear an unreadable tighten.
    case endTightenEarly
    /// F4: remove, shorten or weaken strict hours (docs/PRODUCT-ROADMAP.md).
    case loosenStrictHours
    /// Pair a second key (docs/PHYSICAL-KEY-UNLOCK.md, "Spare key").
    case addSpareKey
    /// Remove one of two keys. The last key can't be removed.
    case removeKey
    /// Lift the block on deleting apps for two minutes (AppDeletionWindow).
    case allowAppDeletion
    /// Lift the lock-down's block on installing apps for two minutes (AppInstallWindow).
    case allowAppInstall
}

/// Strict parser for the local-only unlock URL written to the paired key.
public enum PhysicalUnlockURL {
    public static let scheme = "still"
    public static let host = "unlock"

    public static func token(from url: URL) -> String? {
        guard url.scheme?.lowercased() == scheme,
              url.host?.lowercased() == host,
              url.query == nil, url.fragment == nil,
              url.pathComponents.count == 2,
              url.pathComponents[0] == "/",
              let token = url.pathComponents.last,
              token.count >= 24, token.count <= 128,
              token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return token
    }

    public static func makeURL(token: String) -> URL { URL(string: "\(scheme)://\(host)/\(token)")! }
}

/// Constant-time verifier. The stored value is kept by the app's Keychain adapter; this type is
/// deliberately framework-independent so wrong-token and malformed-URL behavior is testable on Linux.
public struct PhysicalUnlockVerifier: Sendable {
    private let expected: [UInt8]

    public init(token: String) { expected = Array(token.utf8) }

    public func verifies(_ token: String) -> Bool {
        let candidate = Array(token.utf8)
        let count = max(expected.count, candidate.count)
        var difference = expected.count ^ candidate.count
        for index in 0..<count {
            let left = index < expected.count ? expected[index] : 0
            let right = index < candidate.count ? candidate[index] : 0
            difference |= Int(left ^ right)
        }
        return difference == 0
    }
}

/// What the physical key protects right now. A replacement key needs the current key only while
/// something is protected. When nothing is (for example, the person turned off Screen Time access in
/// Settings, so iOS removed the shields), a lost key must not stop them starting again. A new key
/// can't switch anything off that isn't already off.
public struct KeyProtectedState: Equatable, Sendable {
    public var lockApplied: Bool
    public var screenTimeApproved: Bool
    public var mediaFilterEnabled: Bool
    public var nativeFilterBundled: Bool
    /// F4: a tighten is running or strict hours are set. Like the lock, it protects only while
    /// Screen Time access is approved.
    public var tightenOrStrictHours: Bool

    public init(lockApplied: Bool, screenTimeApproved: Bool, mediaFilterEnabled: Bool, nativeFilterBundled: Bool,
                tightenOrStrictHours: Bool = false) {
        self.tightenOrStrictHours = tightenOrStrictHours
        self.lockApplied = lockApplied
        self.screenTimeApproved = screenTimeApproved
        self.mediaFilterEnabled = mediaFilterEnabled
        self.nativeFilterBundled = nativeFilterBundled
    }

    /// The safe default when the caller can't tell: treat everything as protected.
    public static let assumeProtected = KeyProtectedState(lockApplied: true, screenTimeApproved: true, mediaFilterEnabled: true, nativeFilterBundled: true)

    /// A Screen Time lock only protects while access is still approved; a bundled native filter is
    /// treated as protecting, because its state isn't readable synchronously.
    public var anythingProtected: Bool {
        ((lockApplied || tightenOrStrictHours) && screenTimeApproved) || mediaFilterEnabled || nativeFilterBundled
    }

    /// Whether making a new key must first be unlocked with the current one.
    public func newKeyNeedsCurrentKey(keyStored: Bool) -> Bool { keyStored && anythingProtected }
}

public enum PhysicalUnlockToken {
    /// 128 bits of UUID randomness encoded without punctuation so the URL is safe for NFC NDEF and QR.
    public static func generate() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
}

/// Where a key reading came from.
///
/// The key is a `still://unlock/<token>` link, so any NFC reader app can copy it off the tag, and a
/// photo of the printed QR holds it too. A copy opened as a link from another app (Notes, Messages,
/// the system Camera) never counts. iOS's background tag reading never opens it at all: Apple says
/// it doesn't support custom URL schemes (developer.apple.com/documentation/corenfc/adding-support-for-background-tag-reading). Only a reading OpenBrick took
/// itself, with its own NFC reader session or its own camera scanner, does. That doesn't make a
/// copy written to another tag or shown as a QR useless, but it ends "keep the link in Notes".
public enum PhysicalKeyRead: String, Sendable, CaseIterable {
    /// OpenBrick's own NFC reader session, started from its key prompt.
    case nfcReader
    /// OpenBrick's own camera scanner, inside its key prompt.
    case camera
    /// OpenBrick's own photo-key check (docs/PHOTO-KEY.md): a live match of the paired thing, with
    /// depth, inside its key prompt or its pairing test. It releases the photo key's stored token.
    case photoKey
    /// A `still://` link another app opened (`onOpenURL`).
    case openedLink

    /// Whether a reading from here may approve anything, or check a new key.
    public var isOpenBricksOwn: Bool { self != .openedLink }
}

/// A successful key reading authorizes only the action currently requested, once.
public struct PhysicalUnlockGate: Sendable {
    public private(set) var pending: PhysicalUnlockAction?
    public init() {}

    public mutating func begin(_ action: PhysicalUnlockAction, paired: Bool) -> Bool {
        guard paired, pending == nil else { return false }
        pending = action
        return true
    }

    /// A reading that isn't OpenBrick's own approves nothing and leaves the action waiting.
    public mutating func accept(url: URL, expectedToken: String?, from source: PhysicalKeyRead) -> PhysicalUnlockAction? {
        guard source.isOpenBricksOwn, let action = pending, let expectedToken, let token = PhysicalUnlockURL.token(from: url),
              PhysicalUnlockVerifier(token: expectedToken).verifies(token) else { return nil }
        pending = nil
        return action
    }

    /// Either paired key satisfies the waiting action (PhysicalKeySet), read by OpenBrick itself.
    public mutating func accept(url: URL, keys: PhysicalKeySet, from source: PhysicalKeyRead) -> PhysicalUnlockAction? {
        guard source.isOpenBricksOwn, let action = pending, keys.isPaired, let token = PhysicalUnlockURL.token(from: url),
              keys.verifies(token) else { return nil }
        pending = nil
        return action
    }

    public mutating func cancel() { pending = nil }
}
