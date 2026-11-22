import Foundation

/// Where an fMP4 init came from (`_init_for`'s `how`).
public enum InitSource: String, Sendable {
    /// Same media key and resolution.
    case exact
    /// The latest init seen for the media key, at another resolution.
    case fallback
}

/// fMP4 init segments (ftyp+moov, no frames) so later fragments can be
/// decoded. Keyed by (media key, resolution), plus a pointer to the latest
/// resolution per media key as a fallback.
///
/// Memory: inits over `maxInitBytes` (1 MiB, the Python's disk cap) are not
/// kept; the store as a whole is capped by entries and `maxTotalBytes`.
/// The fallback pointer holds no bytes, so evicting an exact entry also
/// ends its fallback (the Python kept a second reference).
public struct InitSegmentStore: Sendable {
    struct Key: Hashable, Sendable {
        let mediaKey: String
        let resolution: String
    }

    public static let defaultMaxInitBytes = 1024 * 1024
    public static let defaultMaxEntries = 256
    public static let defaultMaxTotalBytes = 4 * 1024 * 1024

    public let maxInitBytes: Int
    private var inits: BoundedStore<Key, Data>
    private var latest: BoundedStore<String, String>

    public init(
        maxInitBytes: Int = InitSegmentStore.defaultMaxInitBytes,
        maxEntries: Int = InitSegmentStore.defaultMaxEntries,
        maxTotalBytes: Int = InitSegmentStore.defaultMaxTotalBytes
    ) {
        self.maxInitBytes = min(maxInitBytes, maxTotalBytes)
        self.inits = BoundedStore(maxEntries: maxEntries, maxTotalCost: maxTotalBytes)
        self.latest = BoundedStore(maxEntries: maxEntries)
    }

    public var count: Int { inits.count }
    public var totalBytes: Int { inits.totalCost }

    /// `_remember_init`. Returns false when the init is too large to keep.
    @discardableResult
    public mutating func remember(mediaKey: String, resolution: String, initSegment: Data) -> Bool {
        guard initSegment.count <= maxInitBytes else { return false }
        let key = Key(mediaKey: mediaKey, resolution: resolution)
        guard inits.set(key, ownedCopy(initSegment), cost: initSegment.count) else { return false }
        latest.set(mediaKey, resolution)
        return true
    }

    /// `_init_for`, memory tiers only.
    public func lookup(mediaKey: String, resolution: String) -> (data: Data, source: InitSource)? {
        if let exact = inits.peek(Key(mediaKey: mediaKey, resolution: resolution)), !exact.isEmpty {
            return (exact, .exact)
        }
        if let res = latest.peek(mediaKey), let fallback = inits.peek(Key(mediaKey: mediaKey, resolution: res)),
           !fallback.isEmpty {
            return (fallback, .fallback)
        }
        return nil
    }
}

/// Progressive-MP4 headers (ftyp..moov, no media) by file path, so a later
/// byte range of the same file can be decoded (`_remember_header` /
/// `_header_for`). Paths are stored hashed.
///
/// Memory: one header is at most `MP4Inspector.headerMaxBytes` (4 MiB, as
/// in Python); the store is capped by entries and `maxTotalBytes`.
public struct HeaderStore: Sendable {
    public static let defaultMaxEntries = 64
    public static let defaultMaxTotalBytes = 8 * 1024 * 1024

    private let digest: DigestFunction
    private var headers: BoundedStore<Digest256, Data>

    public init(
        maxEntries: Int = HeaderStore.defaultMaxEntries,
        maxTotalBytes: Int = HeaderStore.defaultMaxTotalBytes,
        digest: @escaping DigestFunction = Digest.portableSHA256
    ) {
        self.digest = digest
        self.headers = BoundedStore(maxEntries: maxEntries, maxTotalCost: maxTotalBytes)
    }

    public var count: Int { headers.count }
    public var totalBytes: Int { headers.totalCost }

    @discardableResult
    public mutating func remember(path: String, header: Data) -> Bool {
        guard header.count <= MP4Inspector.headerMaxBytes else { return false }
        return headers.set(key(path), ownedCopy(header), cost: header.count)
    }

    public func header(for path: String) -> Data? {
        headers.peek(key(path))
    }

    private func key(_ path: String) -> Digest256 {
        digest([Data(("hdr\0" + path).utf8)])
    }
}

/// A `Data` that owns exactly its bytes, so a stored slice never keeps a
/// whole response body alive.
func ownedCopy(_ data: Data) -> Data {
    data.withUnsafeBytes { buf in
        guard let base = buf.baseAddress, !buf.isEmpty else { return Data() }
        return Data(bytes: base, count: buf.count)
    }
}
