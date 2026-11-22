import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// Desktop parity, Mac step 1.
//
// What Tighten now and strict hours add to a desktop site filter. On the iPhone, Screen Time
// enforces a set's web part (`blockWeb`, `blockedDomains`). A desktop has no Screen Time web
// filter, so its own filter (the Mac's NEFilterDataProvider today, a Windows service later) asks
// this file instead, from the same `tighten.json` the app writes. The rules about changing that
// file are unchanged and stay in the app: tightening is free, and loosening needs the key and, to
// end a tighten early, the 10-minute wait (`TightenPolicy`, `LoosenCooldown`).
//
// Foundation only, so the Mac filter, a Windows port and the Linux tests share it
// (scripts/test-portable-core.sh).

/// Where a site verdict came from, beyond the ordinary policy.
public enum DesktopSiteSource: String, Codable, Sendable {
    case tighten
    case strictHours
    /// `tighten.json` exists but can't be read. Treated as fully tightened until the key clears it.
    case unreadable
}

/// The web part of whatever is in force now.
public struct DesktopWebScope: Equatable, Sendable {
    /// Every site, for browsers and web views.
    public var blockWeb: Bool
    /// These sites and their subdomains, for every app (X and Instagram's websites go with their apps).
    public var blockedDomains: Set<String>
    /// What put it in force. The strongest source names the verdict.
    public var sources: Set<DesktopSiteSource>

    public init(blockWeb: Bool = false, blockedDomains: Set<String> = [], sources: Set<DesktopSiteSource> = []) {
        self.blockWeb = blockWeb
        self.blockedDomains = blockedDomains
        self.sources = sources
    }

    /// Blocks nothing, so the ordinary policy decides alone.
    public var isEmpty: Bool { !blockWeb && blockedDomains.isEmpty }

    /// The source a verdict names: unreadable first, then a tighten, then strict hours.
    public var leadingSource: DesktopSiteSource? {
        [.unreadable, .tighten, .strictHours].first(where: sources.contains)
    }
}

/// Shared POSIX bounded file reader for desktop App Group files (`tighten.json`, filter heartbeat
/// and tamper ledger). Uses `open(O_RDONLY | O_NOFOLLOW | O_NONBLOCK)` + `lseek(..., SEEK_CUR)` +
/// bounded `read` so symlinks, directories, FIFOs, oversized files and permission errors fail
/// closed without calling `stat`/`fstat`/`lstat` (which would add
/// `NSPrivacyAccessedAPICategoryFileTimestamp` to `StillCore` on Apple platforms).
enum DesktopBoundedFile {
    enum Result: Equatable {
        case missing
        case unreadable
        case data(Data)
    }

    static func read(path: String, maximumBytes: Int) -> Result {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 { return errno == ENOENT ? .missing : .unreadable }
        defer { close(fd) }
        guard lseek(fd, 0, SEEK_CUR) == 0 else { return .unreadable }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = posixRead(fd, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                return .unreadable
            }
            data.append(buffer, count: count)
            if data.count > maximumBytes { return .unreadable }
        }
        return .data(data)
    }

    private static func posixRead(_ fd: Int32, _ buf: UnsafeMutableRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        return Darwin.read(fd, buf, count)
        #elseif canImport(Glibc)
        return Glibc.read(fd, buf, count)
        #elseif canImport(Musl)
        return Musl.read(fd, buf, count)
        #else
        return -1
        #endif
    }
}

/// How the filter found `tighten.json`.
public enum DesktopTightenRead: Equatable, Sendable {
    /// No file: nothing is tightened and there are no strict hours.
    case missing
    case readable(TightenFile)
    /// The file is there but too big or doesn't decode. The app says so and only the key clears it.
    case unreadable

    /// Files bigger than this are unreadable. A real one holds two sets and a few app names.
    public static let maximumBytes = 262_144

    /// Read from the bytes on disk (nil when the file is missing).
    public static func from(_ data: Data?) -> DesktopTightenRead {
        guard let data else { return .missing }
        guard !data.isEmpty, data.count <= maximumBytes, let file = try? TightenFile.decode(data) else { return .unreadable }
        return .readable(file)
    }

    /// Only "no such file" reads as missing. Anything else that stops a read (a symbolic link, a
    /// directory, a special file, no permission, too big, not decodable) reads as `.unreadable`,
    /// never as missing. Shared by the Mac filter extension and the Mac host app so both validate
    /// `tighten.json` the exact same way.
    public static func fromDisk(directory: URL) -> DesktopTightenRead {
        fromDisk(path: directory.appendingPathComponent(TightenFile.fileName).path)
    }

    public static func fromDisk(path: String) -> DesktopTightenRead {
        switch DesktopBoundedFile.read(path: path, maximumBytes: maximumBytes) {
        case .missing: return .missing
        case .unreadable: return .unreadable
        case .data(let data): return from(data)
        }
    }

    /// Whether this read holds something the key guards: a tighten still on, or strict hours.
    public func protects(at now: Date) -> Bool {
        switch self {
        case .missing: return false
        case .unreadable: return true
        case .readable(let file):
            return file.session?.isActive(at: now) == true || file.strict?.isValid == true
        }
    }

    /// This read, given the one before it. The app never deletes tighten.json (it writes an empty
    /// one when the key clears it), so a file that disappears while it was protecting something was
    /// removed by hand: it reads as unreadable, never as nothing tightened. Rewriting the file is
    /// still possible without the key until the tamper record.
    public func following(_ previous: DesktopTightenRead, now: Date) -> DesktopTightenRead {
        if self == .missing && previous.protects(at: now) { return .unreadable }
        return self
    }

    /// Same rule against a persisted anchor from an earlier launch of the desktop host app.
    public func following(anchor: DesktopTightenAnchor?, now: Date) -> DesktopTightenRead {
        if self == .missing && anchor?.protects(at: now) == true { return .unreadable }
        return self
    }
}

/// What the desktop host remembers across launches about the last `tighten.json` it read or wrote,
/// matching `DesktopTightenRead.protects(at:)`: a missing file while a tighten was active, strict
/// hours were set, or the file was already unreadable stays `.unreadable`; a missing file after a
/// tighten expired or was cleared with the key reads as `.missing`.
public struct DesktopTightenAnchor: Codable, Equatable, Sendable {
    public var protectedUntil: Date?
    public var hasStrict: Bool
    public var unreadable: Bool

    public init(protectedUntil: Date? = nil, hasStrict: Bool = false, unreadable: Bool = false) {
        self.protectedUntil = protectedUntil
        self.hasStrict = hasStrict
        self.unreadable = unreadable
    }

    public static func from(_ read: DesktopTightenRead) -> DesktopTightenAnchor {
        switch read {
        case .missing:
            return DesktopTightenAnchor()
        case .unreadable:
            return DesktopTightenAnchor(unreadable: true)
        case .readable(let file):
            return DesktopTightenAnchor(protectedUntil: file.session?.endsAt,
                                        hasStrict: file.strict?.isValid == true,
                                        unreadable: false)
        }
    }

    public func protects(at now: Date) -> Bool {
        unreadable || hasStrict || (protectedUntil.map { now < $0 } ?? false)
    }

    public static func encode(_ anchor: DesktopTightenAnchor) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(anchor)
    }

    public static func decode(_ data: Data) throws -> DesktopTightenAnchor {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DesktopTightenAnchor.self, from: data)
    }
}

public enum DesktopSiteRules {
    /// What an unreadable file stands for: every site in browsers, and the media sites everywhere.
    /// The phone leaves its shields as they were; a desktop filter that restarts can't know what they
    /// were, so it assumes the most. The app shows the file as unreadable and the key clears it.
    public static let unreadableScope = DesktopWebScope(blockWeb: true, blockedDomains: Set(MediaWebDomains.hosts), sources: [.unreadable])

    /// The sets a desktop can enforce today. All apps and Calls only need app blocking, which the
    /// Mac doesn't have yet, so they aren't offered.
    public static let presets: [TightenPreset] = [.media, .browsers]

    /// The scope a set stands for on a desktop. Sites only: there are no Screen Time app tokens, so
    /// X and Instagram is their websites in every app, and Browsers is every site in every browser.
    /// Nil for a set a desktop can't enforce yet.
    public static func scope(_ preset: TightenPreset) -> TightenScope? {
        switch preset {
        case .media: return TightenScope(blockedDomains: Set(MediaWebDomains.hosts))
        case .browsers: return TightenScope(blockWeb: true)
        case .allApps, .callsOnly: return nil
        }
    }

    /// True when every site connection `old` blocks on a desktop is also blocked by `new`.
    /// Unlike iOS (where both apply to Safari/WebKit), on a desktop `blockWeb` blocks browsers
    /// only while `blockedDomains` blocks those sites in every app — so `blockWeb` alone does not
    /// cover `blockedDomains`.
    public static func covers(_ new: TightenScope, _ old: TightenScope) -> Bool {
        let oldWeb = old.blockWeb || old.allApps
        let newWeb = new.blockWeb || new.allApps
        if oldWeb && !newWeb { return false }
        let oldDomains = Set(old.blockedDomains.compactMap { try? Domain.normalize($0) })
        let newDomains = Set(new.blockedDomains.compactMap { try? Domain.normalize($0) })
        return oldDomains.allSatisfy { domain in
            newDomains.contains(where: { domain == $0 || domain.hasSuffix("." + $0) })
        }
    }

    /// Desktop loosening check for a running tighten: ending early, shortening, or blocking fewer
    /// site connections than `old`.
    public static func isLoosening(_ old: TightenSession?, to new: TightenSession?, now: Date) -> Bool {
        guard let old, old.isActive(at: now) else { return false }
        guard let new else { return true }
        return new.endsAt < old.endsAt || !covers(new.scope, old.scope)
    }

    /// Desktop loosening check for strict hours: removing them, leaving any minute uncovered, or
    /// blocking fewer site connections (including switching from X and Instagram to browsers only).
    public static func isLoosening(_ old: StrictHours?, to new: StrictHours?) -> Bool {
        guard let old else { return false }
        guard let new, new.isValid else { return true }
        return !new.windowCovers(old) || !covers(new.scope, old.scope)
    }

    /// The web part of the tighten and strict hours in force at `now`. The same decision the phone's
    /// shields make (`TightenPlan.decide`), including strict hours' 15-minute early start.
    public static func webScope(_ read: DesktopTightenRead, now: Date, calendar: Calendar) -> DesktopWebScope {
        switch read {
        case .missing: return DesktopWebScope()
        case .unreadable: return unreadableScope
        case .readable(let file):
            let plan = TightenPlan.decide(file, now: now, calendar: calendar)
            var scope = DesktopWebScope()
            for (part, source) in [(plan.tighten, DesktopSiteSource.tighten), (plan.strict, .strictHours)] {
                // All apps shields every browser on the phone, so on a desktop it's every site.
                let everySite = part.map { $0.blockWeb || $0.allApps } ?? false
                guard let part, everySite || !part.blockedDomains.isEmpty else { continue }
                scope.blockWeb = scope.blockWeb || everySite
                scope.blockedDomains.formUnion(part.blockedDomains.compactMap { try? Domain.normalize($0) })
                scope.sources.insert(source)
            }
            return scope
        }
    }

    /// The verdict for one destination. A tighten or strict hours block first: nothing in the
    /// ordinary policy (an allow exception, the recovery pause, an allowed category) opens a site
    /// they block. Otherwise the ordinary policy decides, exactly as without them.
    ///
    /// `sourceApp` is the signing identifier of the app making the connection, if the platform gives
    /// one. "Every site" applies to browsers and web views (`DesktopBrowsers`) and, failing closed, to
    /// a connection whose app isn't known. It never applies to other apps, so the system's own
    /// services, updates and iCloud keep working.
    public static func decide(_ input: String, sourceApp: String?, scope: DesktopWebScope,
                              policy: Policy, engine: PolicyEngine, at date: Date) -> Decision {
        if !scope.isEmpty, let host = try? Domain.normalize(input), let source = scope.leadingSource {
            if scope.blockedDomains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
                return Decision(.block, reason(source), source: label(source))
            }
            if scope.blockWeb && DesktopBrowsers.isBrowser(sourceApp) {
                return Decision(.block, reason(source), source: label(source))
            }
        }
        return engine.decide(input, policy: policy, at: date)
    }

    /// For a connection whose site can't be seen (no hostname yet, or none at all), decided before
    /// looking: every connection from a browser while every site is blocked, and a browser's QUIC
    /// (UDP 443) while any site is blocked, so it falls back to TCP where the filter sees the name.
    /// QUIC's hostname is encrypted, and Encrypted Client Hello hides it over TCP too.
    public static func dropsBeforeHostname(scope: DesktopWebScope, sourceApp: String?, isQUIC: Bool) -> Bool {
        guard !scope.isEmpty, DesktopBrowsers.isBrowser(sourceApp) else { return false }
        return scope.blockWeb || isQUIC
    }

    static func reason(_ source: DesktopSiteSource) -> String {
        switch source {
        case .tighten: return "Blocked while you've tightened"
        case .strictHours: return "Blocked in strict hours"
        case .unreadable: return "Blocked until your key clears what you tightened"
        }
    }

    static func label(_ source: DesktopSiteSource) -> String {
        switch source {
        case .tighten: return "Tighten"
        case .strictHours: return "Strict hours"
        case .unreadable: return "Tighten (unreadable)"
        }
    }
}

/// Browsers and web views, by the signing identifier the platform reports for a connection.
/// To check on a signed Mac: the exact identifiers
/// `NEFilterFlow.sourceAppIdentifier` reports for each browser's networking process.
public enum DesktopBrowsers {
    /// Each matches itself and anything under it (`com.google.Chrome.helper`).
    public static let identifiers: [String] = [
        // Safari and every app's web views load through WebKit's networking process.
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.apple.WebKit.Networking",
        "com.google.Chrome", "org.chromium.Chromium", "org.chromium.Thorium", "com.microsoft.edgemac", "com.brave.Browser",
        "company.thebrowser.Browser", "company.thebrowser.dia", "com.operasoftware.Opera", "com.operasoftware.OperaGX",
        "com.vivaldi.Vivaldi", "ru.yandex.desktop.yandex-browser",
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly", "org.mozilla.plugincontainer",
        "io.gitlab.librewolf-community", "net.waterfox.waterfox", "one.ablaze.floorp",
        "org.torproject.torbrowser", "app.zen-browser.zen", "com.kagi.kagimacOS", "com.duckduckgo.macos.browser",
    ]

    /// Whether a connection from this app gets "every site". Unknown (nil or empty) counts, so a
    /// connection the platform can't attribute is blocked rather than let through.
    public static func isBrowser(_ sourceApp: String?) -> Bool {
        guard let raw = sourceApp?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return true }
        let id = withoutTeamPrefix(raw)
        return identifiers.contains { id == $0 || id.hasPrefix($0 + ".") }
    }

    /// Some platforms report `TEAMID.bundle.id`; a team ID is ten upper-case letters or digits.
    static func withoutTeamPrefix(_ id: String) -> String {
        let parts = id.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, parts[0].count == 10,
              parts[0].allSatisfy({ ($0.isUppercase || $0.isNumber) && $0.isASCII }) else { return id }
        return String(parts[1])
    }
}
