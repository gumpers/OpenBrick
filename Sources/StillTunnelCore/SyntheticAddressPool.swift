import StillMedia

/// Hands media hosts synthetic addresses inside the tunnel's routes and maps
/// them back when a TCP flow arrives.
///
/// Address space: `198.18.0.0/16` and a ULA `/64`. A host gets one 16-bit
/// offset and both families use it: offset `0x1234` is `198.18.18.52` and
/// `<prefix>::1234`. Offsets 0 (network), 1 (the tunnel's own address),
/// 2 (the resolver) and 0xFFFF (IPv4 broadcast) are never handed out, which
/// leaves 65,532.
///
/// Mapping lifetime:
/// - DNS answers carry `answerTTL` (60 s by default).
/// - Looking a host up, or an address up, marks the entry used.
/// - An entry may be reclaimed only after `reclaimAfter` idle (30 min by
///   default). `init` requires it to be at least ten answer TTLs, so an
///   answer still in a stub's cache never points at a reassigned address.
/// - Offsets are handed out next-fit, cycling through all 65,532, so a freed
///   address is reused only after the cursor has gone round the space.
/// - An address with a live flow can be protected through `inUse`.
///
/// Size cap: `maxEntries` (2,048 by default) bounds memory, not the address
/// space. Each entry holds a host of at most 253 bytes, a list node and two
/// dictionary slots; `estimatedBytesPerEntry` (512, a design estimate, not a
/// measurement) puts the default pool at 1 MiB worst case, inside the 4 MiB
/// "lwIP and connection state" line of `TunnelMemoryBudget`. X uses two
/// media hosts and Instagram a few dozen CDN shards, so the cap should
/// never be reached in normal use.
public struct SyntheticAddressPool: Sendable {
    public struct Configuration: Sendable {
        public var ipv4Network: IPv4Network
        public var ipv6Network: IPv6Network
        public var maxEntries: Int
        public var answerTTL: UInt32
        public var reclaimAfter: Double

        public static let defaultIPv4Network = IPv4Network(IPv4Address(198, 18, 0, 0), prefixLength: 16)!
        /// RFC 4193 ULA with a randomly drawn global ID. A per-install ID
        /// would be better still; the iOS layer can pass one.
        public static let defaultIPv6Network = IPv6Network(IPv6Address("fd94:93ee:d913::")!, prefixLength: 64)!
        public static let defaultMaxEntries = 2_048
        public static let defaultAnswerTTL: UInt32 = 60
        public static let defaultReclaimAfter: Double = 30 * 60
        /// Design estimate of one entry's worst-case heap use, in bytes.
        public static let estimatedBytesPerEntry = 512

        public init(ipv4Network: IPv4Network = defaultIPv4Network, ipv6Network: IPv6Network = defaultIPv6Network,
                    maxEntries: Int = defaultMaxEntries, answerTTL: UInt32 = defaultAnswerTTL,
                    reclaimAfter: Double = defaultReclaimAfter) {
            self.ipv4Network = ipv4Network
            self.ipv6Network = ipv6Network
            self.maxEntries = maxEntries
            self.answerTTL = answerTTL
            self.reclaimAfter = reclaimAfter
        }

        public var estimatedMaxBytes: Int { maxEntries * Self.estimatedBytesPerEntry }
    }

    /// The tunnel interface's own addresses (offset 1).
    public static let tunnelOffset: UInt16 = 1
    /// The DNS server address the tunnel advertises (offset 2).
    public static let resolverOffset: UInt16 = 2
    static let reservedOffsets: Set<UInt16> = [0, tunnelOffset, resolverOffset, 0xFFFF]
    public static let usableAddressCount = 65_536 - 4

    public struct Assignment: Hashable, Sendable {
        public let host: String
        public let offset: UInt16
        public let ipv4: IPv4Address
        public let ipv6: IPv6Address
    }

    private struct Entry {
        var host: String
        var offset: UInt16
        var lastUsed: Double
        var older: Int
        var newer: Int
    }

    public let configuration: Configuration
    private let clock: MediaClock
    private var entries: [Entry?] = []
    private var free: [Int] = []
    private var byHost: [String: Int] = [:]
    private var byOffset: [UInt16: Int] = [:]
    private var oldest = -1
    private var newest = -1
    private var cursor: UInt16 = resolverOffset

    public init(configuration: Configuration = Configuration(), clock: MediaClock = .system) {
        precondition(configuration.ipv4Network.prefixLength == 16, "the pool uses a /16")
        precondition(configuration.ipv6Network.prefixLength == 64, "the pool uses a /64")
        precondition((1...Self.usableAddressCount).contains(configuration.maxEntries), "maxEntries out of range")
        precondition(configuration.answerTTL > 0)
        precondition(configuration.reclaimAfter >= 10 * Double(configuration.answerTTL),
                     "reclaimAfter must be much longer than the answer TTL")
        self.configuration = configuration
        self.clock = clock
    }

    public var count: Int { byHost.count }

    public var tunnelIPv4: IPv4Address { ipv4(Self.tunnelOffset) }
    public var tunnelIPv6: IPv6Address { ipv6(Self.tunnelOffset) }
    public var resolverIPv4: IPv4Address { ipv4(Self.resolverOffset) }
    public var resolverIPv6: IPv6Address { ipv6(Self.resolverOffset) }

    func ipv4(_ offset: UInt16) -> IPv4Address { IPv4Address(configuration.ipv4Network.address.value | UInt32(offset)) }
    func ipv6(_ offset: UInt16) -> IPv6Address {
        IPv6Address(high: configuration.ipv6Network.address.high, low: UInt64(offset))
    }

    /// The host's addresses, assigning them if needed. Nil when the host
    /// name is unusable (empty, over 253 bytes) or the pool is full and no
    /// entry has been idle for `reclaimAfter`; the resolver then answers
    /// SERVFAIL and the app retries.
    ///
    /// `inUse` is asked before an entry is reclaimed; return true for
    /// addresses that still have flows, and they are kept and marked used.
    public mutating func assign(host: String, inUse: (Assignment) -> Bool = { _ in false }) -> Assignment? {
        let name = MediaPath.normalizeHost(host)
        guard !name.isEmpty, name.utf8.count <= 253 else { return nil }
        let now = clock.now()
        if let i = byHost[name] {
            touch(i, now)
            return assignment(i)
        }
        if byHost.count >= configuration.maxEntries, !reclaimOne(now: now, inUse: inUse) { return nil }
        let offset = nextFreeOffset()
        let entry = Entry(host: name, offset: offset, lastUsed: now, older: -1, newer: -1)
        let i: Int
        if let reused = free.popLast() {
            entries[reused] = entry
            i = reused
        } else {
            entries.append(entry)
            i = entries.count - 1
        }
        byHost[name] = i
        byOffset[offset] = i
        linkNewest(i)
        return assignment(i)
    }

    /// The host behind a synthetic address, marking it used. Nil for
    /// addresses outside the pool, reserved offsets and unassigned ones.
    public mutating func host(for address: IPAddress) -> String? {
        guard let offset = offset(of: address), let i = byOffset[offset] else { return nil }
        touch(i, clock.now())
        return entries[i]!.host
    }

    /// Like `host(for:)` without marking the entry used.
    public func peekHost(for address: IPAddress) -> String? {
        guard let offset = offset(of: address), let i = byOffset[offset] else { return nil }
        return entries[i]!.host
    }

    public func peekAssignment(host: String) -> Assignment? {
        byHost[MediaPath.normalizeHost(host)].map(assignment)
    }

    /// The pool offset of an address, or nil when it isn't a usable
    /// synthetic address.
    public func offset(of address: IPAddress) -> UInt16? {
        let offset: UInt16
        switch address {
        case .v4(let a):
            guard configuration.ipv4Network.contains(a) else { return nil }
            offset = UInt16(truncatingIfNeeded: a.value)
        case .v6(let a):
            guard configuration.ipv6Network.contains(a), a.low <= 0xFFFF else { return nil }
            offset = UInt16(a.low)
        }
        return Self.reservedOffsets.contains(offset) ? nil : offset
    }

    /// Drop every entry idle for at least `reclaimAfter`, oldest first.
    /// Returns how many were removed. Optional housekeeping: `assign`
    /// reclaims on demand anyway.
    @discardableResult
    public mutating func reclaimIdle(inUse: (Assignment) -> Bool = { _ in false }) -> Int {
        let now = clock.now()
        var removed = 0
        // Busy entries are moved to the newest end by the first pass, so
        // later passes start at the idle ones.
        while reclaimOne(now: now, inUse: inUse) { removed += 1 }
        return removed
    }

    // MARK: - Internals

    private func assignment(_ i: Int) -> Assignment {
        let e = entries[i]!
        return Assignment(host: e.host, offset: e.offset, ipv4: ipv4(e.offset), ipv6: ipv6(e.offset))
    }

    /// Reclaim the least recently used entry if it has been idle long
    /// enough. Entries `inUse` reports busy are touched (moved to newest)
    /// and the scan goes on, at most once round the list.
    private mutating func reclaimOne(now: Double, inUse: (Assignment) -> Bool) -> Bool {
        var scanned = 0
        let total = count
        while scanned < total, oldest >= 0 {
            scanned += 1
            let i = oldest
            if inUse(assignment(i)) {
                touch(i, now)
                continue
            }
            guard now - entries[i]!.lastUsed >= configuration.reclaimAfter else { return false }
            remove(i)
            return true
        }
        return false
    }

    /// Next unassigned, unreserved offset after the cursor. There is always
    /// one, since `maxEntries` is at most the usable count.
    private mutating func nextFreeOffset() -> UInt16 {
        repeat {
            cursor &+= 1
        } while Self.reservedOffsets.contains(cursor) || byOffset[cursor] != nil
        return cursor
    }

    private mutating func touch(_ i: Int, _ now: Double) {
        entries[i]!.lastUsed = now
        guard i != newest else { return }
        unlink(i)
        linkNewest(i)
    }

    private mutating func remove(_ i: Int) {
        let e = entries[i]!
        unlink(i)
        byHost[e.host] = nil
        byOffset[e.offset] = nil
        entries[i] = nil
        free.append(i)
    }

    private mutating func unlink(_ i: Int) {
        let e = entries[i]!
        if e.older >= 0 { entries[e.older]!.newer = e.newer } else { oldest = e.newer }
        if e.newer >= 0 { entries[e.newer]!.older = e.older } else { newest = e.older }
        entries[i]!.older = -1
        entries[i]!.newer = -1
    }

    private mutating func linkNewest(_ i: Int) {
        entries[i]!.older = newest
        entries[i]!.newer = -1
        if newest >= 0 { entries[newest]!.newer = i } else { oldest = i }
        newest = i
    }
}
