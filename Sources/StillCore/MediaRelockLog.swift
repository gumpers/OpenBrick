import Foundation

/// When the DeviceActivity monitor locked the media apps again (F5 look-back). Written by the monitor
/// at the moment it re-locks, read by the app. Times only: no app, site or reason. App Group file,
/// registered in scripts/check-app-group-keys.py. Compiled into the monitor extension as well as
/// StillCore, so it uses Foundation only.
public enum MediaRelockLog {
    public static let fileName = "media-relocks.json"
    /// Long enough for any 7-day look-back.
    public static let keepFor: TimeInterval = 35 * 86400
    public static let maxEntries = 1000

    /// A re-lock is the moment the media apps go from open to shielded. Re-applying a shield that
    /// was already on (the monitor does that on every in-use re-check) isn't one.
    public static func isRelock(hasMediaApps: Bool, mediaWasShielded: Bool, gateShields: Bool) -> Bool {
        hasMediaApps && gateShields && !mediaWasShielded
    }

    /// `existing` plus `date`, without entries older than `keepFor`, newest `maxEntries` kept.
    public static func appending(_ date: Date, to existing: [Date], now: Date = Date()) -> [Date] {
        let cutoff = now.addingTimeInterval(-keepFor)
        var next = existing.filter { $0 >= cutoff }
        next.append(date)
        next.sort()
        if next.count > maxEntries { next.removeFirst(next.count - maxEntries) }
        return next
    }

    public static func encode(_ dates: [Date]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(dates)
    }

    public static func decode(_ data: Data) throws -> [Date] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([Date].self, from: data)
    }
}

/// Where an append-only App Group log starts from, for the monitor and the app alike. A missing file
/// starts empty. A file that exists but can't be read or decoded (protected before the first unlock,
/// or written by a newer version) is `unreadable`: the caller must skip the write, or it would replace
/// the whole history with one entry.
public enum AppGroupLog {
    public enum Existing<T> {
        case contents(T)
        case unreadable
    }

    public static func existing<T>(fileExists: Bool, data: Data?, empty: T, decode: (Data) throws -> T) -> Existing<T> {
        guard fileExists else { return .contents(empty) }
        guard let data, let value = try? decode(data) else { return .unreadable }
        return .contents(value)
    }

    /// Reads `url` the same way.
    public static func existing<T>(at url: URL, empty: T, decode: (Data) throws -> T) -> Existing<T> {
        existing(fileExists: FileManager.default.fileExists(atPath: url.path), data: try? Data(contentsOf: url),
                 empty: empty, decode: decode)
    }
}
