import Foundation

// The home surface for the on-device media filter (docs/BRAND.md, "The home surface").
// Everything here is Foundation-only so the state and its copy are tested on Linux.
// All user-facing strings for the media screens are collected in docs/COPY.md.

public enum MediaTunnelState: String, Codable, Sendable { case notInstalled, stopped, starting, running, failed }
public enum MediaCertificateState: String, Codable, Sendable { case missing, installedUntrusted, trusted }
public enum MediaModelState: String, Codable, Sendable { case loading, warm, unavailable }

/// Today's hidden media. `since` is when counting began today (midnight, or when filtering started).
public struct MediaCounts: Equatable, Sendable {
    public var images: Int
    public var videos: Int
    public var since: Date?
    public init(images: Int = 0, videos: Int = 0, since: Date? = nil) {
        self.images = images; self.videos = videos; self.since = since
    }
}

/// Everything the home surface needs to know, gathered from the tunnel, the Keychain and the App Group.
public struct MediaProtectionInput: Equatable, Sendable {
    public var tunnel: MediaTunnelState
    public var certificate: MediaCertificateState
    public var keyPaired: Bool
    public var settings: MediaFilterSettings
    public var model: MediaModelState
    public var counts: MediaCounts
    /// True only when a Screen Time shield is actually applied to the filtered apps (spike S5).
    /// The off state promises the apps are closed only when this is true.
    public var appsShielded: Bool
    public init(tunnel: MediaTunnelState = .notInstalled, certificate: MediaCertificateState = .missing, keyPaired: Bool = false,
                settings: MediaFilterSettings = MediaFilterSettings(), model: MediaModelState = .loading, counts: MediaCounts = MediaCounts(), appsShielded: Bool = false) {
        self.tunnel = tunnel; self.certificate = certificate; self.keyPaired = keyPaired
        self.settings = settings; self.model = model; self.counts = counts; self.appsShielded = appsShielded
    }

    /// The certificate and the VPN configuration are required. The key is not: setup lets you
    /// skip it, but then nothing can be paused or turned off until one is paired.
    public var setupComplete: Bool { certificate == .trusted && tunnel != .notInstalled }
}

/// The four colours of the home surface. Status colour is the only colour on the screen.
public enum MediaProtectionTone: String, Sendable { case on, attention, off, paused }

public struct MediaPrimaryAction: Equatable, Sendable {
    public enum Kind: String, Sendable { case start, continueSetup, pairKey, openCertificateSettings, pauseWithKey, resume }
    public var kind: Kind
    public var title: String
    /// Pausing asks for the key; the button says so in its title, and the UI adds the key glyph.
    public var needsKey: Bool { kind == .pauseWithKey }
}

/// The six onboarding steps (docs/ON-DEVICE-MEDIA-FILTER.md, section 5).
public enum MediaSetupStep: Int, CaseIterable, Sendable {
    case still, key, certificate, filter, keepOn, check

    /// Where "Continue setup" should land: the first required step that isn't done yet.
    public static func resume(for input: MediaProtectionInput) -> MediaSetupStep {
        if input.certificate != .trusted { return .certificate }
        if input.tunnel == .notInstalled { return .filter }
        if !input.keyPaired { return .key }
        return .check
    }
}

/// Locale-aware short times. Inject the locale, time zone and calendar so tests are deterministic.
public struct MediaStatusFormat: Sendable {
    public var locale: Locale
    public var timeZone: TimeZone

    public init(locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) {
        self.locale = locale; self.timeZone = timeZone
    }

    public var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = timeZone
        return calendar
    }

    /// "3:40 pm" today, "Thu 3:40 pm" on another day. Uses the locale's own clock and am/pm style.
    public func time(_ date: Date, relativeTo now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.calendar = calendar
        formatter.setLocalizedDateFormatFromTemplate(calendar.isDate(date, inSameDayAs: now) ? "jmm" : "EEEjmm")
        return formatter.string(from: date)
    }

    public func isStartOfDay(_ date: Date) -> Bool { calendar.startOfDay(for: date) == date }
}

public struct MediaProtectionStatus: Equatable, Sendable {
    public var tone: MediaProtectionTone
    /// One sentence, set in the display face.
    public var headline: String
    /// One quiet line under the headline: today's counts, or what to do next.
    public var detail: String
    public var certificate: String
    public var key: String
    public var model: String
    /// Nil only while the filter is starting.
    public var primary: MediaPrimaryAction?

    public static func resolve(_ input: MediaProtectionInput, now: Date, format: MediaStatusFormat = MediaStatusFormat()) -> MediaProtectionStatus {
        let rows = (certificate: certificateValue(input.certificate),
                    key: input.keyPaired ? "Paired" : "Not paired",
                    model: modelValue(input.model, backend: input.settings.backends.first))
        func status(_ tone: MediaProtectionTone, _ headline: String, _ detail: String, _ primary: MediaPrimaryAction?) -> MediaProtectionStatus {
            MediaProtectionStatus(tone: tone, headline: headline, detail: detail, certificate: rows.certificate, key: rows.key, model: rows.model, primary: primary)
        }
        let settings = input.settings
        let apps = appList(settings.platforms)

        // 1. Setup isn't finished.
        if !input.setupComplete {
            var left: [String] = []
            if input.certificate == .missing { left.append("install the certificate") }
            if input.certificate == .installedUntrusted { left.append("trust the certificate") }
            if input.tunnel == .notInstalled { left.append("allow the filter") }
            if left.count == 1, input.certificate != .trusted {
                let detail = input.tunnel == .running
                    ? "X and Instagram media won't load until it's trusted."
                    : input.certificate == .missing
                        ? "OpenBrick makes it on this phone. It only works for X and Instagram media."
                        : "Open Settings › General › About › Certificate Trust Settings and turn on Still on-device filter."
                return status(.attention, "One step left: \(left[0]).", detail,
                              MediaPrimaryAction(kind: .openCertificateSettings, title: input.certificate == .missing ? "Install the certificate" : "Trust the certificate"))
            }
            if left.count == 1 {
                return status(.attention, "One step left: allow the filter.", "iOS will call it a VPN. Only X and Instagram media go through it.",
                              MediaPrimaryAction(kind: .continueSetup, title: "Allow the filter"))
            }
            let started = input.keyPaired || input.certificate != .missing
            return status(.attention, "Filtering isn't set up yet.", "It takes a few minutes, all on this phone.",
                          MediaPrimaryAction(kind: .continueSetup, title: started ? "Continue setup" : "Set up"))
        }

        // 2. Paused with the key. The tunnel stays up and lets media through until the time passes.
        if settings.enabled, input.tunnel == .running, let until = settings.pausedUntil, until > now {
            return status(.paused, "Paused until \(format.time(until, relativeTo: now)).",
                          "\(apps) \(settings.platforms.count == 1 ? "loads" : "load") as normal until then. Resuming doesn't need your key.",
                          MediaPrimaryAction(kind: .resume, title: "Resume now"))
        }

        // 3. Starting.
        if settings.enabled && input.tunnel == .starting {
            return status(.attention, "Starting the filter.", "This takes a few seconds.", nil)
        }

        // 4. Running.
        if settings.enabled && input.tunnel == .running {
            let keyAction = input.keyPaired
                ? MediaPrimaryAction(kind: .pauseWithKey, title: "Pause with your key")
                : MediaPrimaryAction(kind: .pairKey, title: "Pair a key")
            if settings.platforms.isEmpty {
                return status(.attention, "No apps are being filtered.", "Choose X or Instagram in Settings.", keyAction)
            }
            if input.model == .loading {
                return status(.attention, "The model is loading.", "Filtering isn't ready yet.", keyAction)
            }
            if input.model == .unavailable {
                let checker = settings.backends.first == .checkpoint ? "Your checkpoint isn't answering" : "The model isn't available"
                return settings.failMode == .closed
                    ? status(.attention, "\(checker), so media is held back.", "\(apps) photos and videos won't load until it's back.", keyAction)
                    : status(.off, "\(checker), so nothing is being checked.", "\(apps) media loads unchecked until it's back.", keyAction)
            }
            let detail = countsLine(input.counts, now: now, format: format)
            return status(.on, "Filtering \(apps).", input.keyPaired ? detail : "\(detail) Without a key, the filter can't be paused or turned off.", keyAction)
        }

        // 5. Off: switched off with the key, stopped from iOS Settings, or failed.
        // Screen Time keeps the filtered apps closed meanwhile once that shield exists (spike S5);
        // until it is applied, say plainly that media loads unchecked.
        let closedApps = settings.platforms.isEmpty ? Set(MediaPlatform.allCases) : settings.platforms
        let detail: String
        if input.tunnel == .failed { detail = "The filter stopped with an error. Try turning it on again." }
        else if settings.enabled { detail = "It was switched off outside OpenBrick. Turning it back on doesn't need your key." }
        else { detail = "Turning it on doesn't need your key." }
        let headline = input.appsShielded
            ? "Filtering is off. \(appList(closedApps)) \(closedApps.count == 1 ? "is" : "are") closed until it's back."
            : "Filtering is off."
        let unchecked = input.appsShielded ? "" : "\(appList(closedApps)) photos and videos load unchecked. "
        return status(.off, headline, unchecked + detail,
                      MediaPrimaryAction(kind: .start, title: "Turn filtering on"))
    }

    // MARK: - Pieces

    public static func appName(_ platform: MediaPlatform) -> String {
        switch platform { case .x: return "X"; case .instagram: return "Instagram" }
    }

    /// "X", "Instagram" or "X and Instagram", always in that order.
    public static func appList(_ platforms: Set<MediaPlatform>) -> String {
        MediaPlatform.allCases.filter(platforms.contains).map(appName).joined(separator: " and ")
    }

    public static func certificateValue(_ state: MediaCertificateState) -> String {
        switch state {
        case .missing: return "Not installed"
        case .installedUntrusted: return "Not trusted yet"
        case .trusted: return "Trusted"
        }
    }

    public static func modelValue(_ state: MediaModelState, backend: MediaBackend?) -> String {
        let place: String
        switch backend ?? .onDeviceModel {
        case .onDeviceModel: place = "On device"
        case .checkpoint: place = "Your checkpoint"
        case .appleSensitiveContent: place = "Apple"
        }
        switch state {
        case .loading: return "\(place) · loading"
        case .warm: return "\(place) · ready"
        case .unavailable: return "\(place) · not available"
        }
    }

    /// "Since 9:00 am, 23 images and 2 videos were hidden. Nothing left this phone."
    /// Counting from midnight reads "So far today" instead of "Since 12:00 am".
    public static func countsLine(_ counts: MediaCounts, now: Date, format: MediaStatusFormat) -> String {
        let images = max(0, counts.images), videos = max(0, counts.videos)
        var since: String?
        if let start = counts.since, start <= now, !format.isStartOfDay(start), format.calendar.isDate(start, inSameDayAs: now) {
            since = format.time(start, relativeTo: now)
        }
        guard images + videos > 0 else { return "Nothing has been hidden \(since.map { "since \($0)" } ?? "today")." }
        var parts: [String] = []
        if images > 0 { parts.append("\(images) \(images == 1 ? "image" : "images")") }
        if videos > 0 { parts.append("\(videos) \(videos == 1 ? "video" : "videos")") }
        let verb = images + videos == 1 ? "was" : "were"
        return "\(since.map { "Since \($0)" } ?? "So far today"), \(parts.joined(separator: " and ")) \(verb) hidden. Nothing left this phone."
    }
}

/// The last onboarding step: the protection check from docs/ON-DEVICE-MEDIA-FILTER.md, section 5.
/// Each item is nil until it has run.
public struct MediaProtectionCheck: Equatable, Sendable {
    public var tunnelRunning: Bool?
    public var certificateTrusted: Bool?
    public var testImageBlocked: Bool?
    public var cleanImageAllowed: Bool?
    public var modelWarm: Bool?

    public init(tunnelRunning: Bool? = nil, certificateTrusted: Bool? = nil, testImageBlocked: Bool? = nil, cleanImageAllowed: Bool? = nil, modelWarm: Bool? = nil) {
        self.tunnelRunning = tunnelRunning; self.certificateTrusted = certificateTrusted
        self.testImageBlocked = testImageBlocked; self.cleanImageAllowed = cleanImageAllowed; self.modelWarm = modelWarm
    }

    public struct Row: Equatable, Sendable {
        public var label: String
        public var value: String
        /// Nil when not run yet.
        public var passed: Bool?
    }

    public var rows: [Row] {
        func row(_ label: String, _ result: Bool?, pass: String, fail: String) -> Row {
            Row(label: label, value: result.map { $0 ? pass : fail } ?? "Not checked", passed: result)
        }
        return [
            row("Filter", tunnelRunning, pass: "Running", fail: "Not running"),
            row("Certificate", certificateTrusted, pass: "Trusted", fail: "Not trusted"),
            row("Test image", testImageBlocked, pass: "Hidden", fail: "Got through"),
            row("Clean image", cleanImageAllowed, pass: "Shown", fail: "Hidden by mistake"),
            row("Model", modelWarm, pass: "Ready", fail: "Not ready"),
        ]
    }

    public var hasRun: Bool { rows.allSatisfy { $0.passed != nil } }
    public var passed: Bool { rows.allSatisfy { $0.passed == true } }

    /// One plain sentence under the rows.
    public var summary: String {
        if !hasRun { return "OpenBrick uses its own test images for this, not anything from your feed." }
        if passed { return "Everything works. You can close OpenBrick now." }
        if tunnelRunning == false { return "The filter isn't running. Go back a step and allow it." }
        if certificateTrusted == false { return "The certificate isn't trusted yet. Open Settings › General › About › Certificate Trust Settings and turn on Still on-device filter." }
        if testImageBlocked == false { return "The test image got through. Run the check again, and if it fails twice, turn the filter off and on." }
        if modelWarm == false { return "The model is still loading. Give it a moment and run the check again." }
        return "Something didn't pass. Run the check again."
    }
}
