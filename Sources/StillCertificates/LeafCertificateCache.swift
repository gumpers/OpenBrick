import Foundation
import StillMedia

/// Bounded LRU of leaf certificates by host, for the tunnel's TLS server.
///
/// A hit within `renewalMargin` of the leaf's expiry (or before its start,
/// if the clock moved back) mints a new leaf. Minting happens under the lock,
/// so two connections to the same host never mint twice; on iOS that means
/// one Secure Enclave signature per host per renewal.
public final class LeafCertificateCache: @unchecked Sendable {
    public typealias Clock = @Sendable () -> Date

    public let authority: CertificateAuthority
    public let leafPublicKeyX963: [UInt8]
    public let renewalMargin: TimeInterval
    private let clock: Clock
    private let lock = NSLock()
    private var store: BoundedStore<String, Certificate>

    /// - Parameters:
    ///   - leafPublicKeyX963: the key every leaf certifies; the tunnel's TLS
    ///     server holds the private half.
    ///   - capacity: hosts kept. A leaf is about 600 bytes, so 256 is
    ///     ~150 KiB, well inside the extension's 50 MiB.
    ///   - renewalMargin: re-mint when less than this is left (capped at
    ///     half the leaf's lifetime, so a leaf clamped by a CA near its own
    ///     expiry doesn't re-mint on every hit).
    public init(authority: CertificateAuthority, leafPublicKeyX963: [UInt8], capacity: Int = 256,
                renewalMargin: TimeInterval = 86_400, clock: @escaping Clock = { Date() }) {
        self.authority = authority
        self.leafPublicKeyX963 = leafPublicKeyX963
        self.renewalMargin = renewalMargin
        self.clock = clock
        self.store = BoundedStore(maxEntries: capacity)
    }

    /// The leaf for `host`, minted if absent or due for renewal. Throws for
    /// hosts outside the CA's zones; nothing is cached then.
    public func certificate(for host: String) throws -> Certificate {
        let key = MediaPath.normalizeHost(host)
        let now = clock()
        lock.lock()
        defer { lock.unlock() }
        if let cached = store.peek(key), isFresh(cached, at: now) {
            store.set(key, cached) // a read counts as use
            return cached
        }
        let leaf = try authority.issueLeaf(for: key, publicKeyX963: leafPublicKeyX963, now: now)
        store.set(key, leaf)
        return leaf
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return store.count
    }

    /// Hosts from least to most recently used (tests and diagnostics).
    public var hostsLeastRecentFirst: [String] {
        lock.lock()
        defer { lock.unlock() }
        return store.keysOldestFirst
    }

    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        store.removeAll()
    }

    private func isFresh(_ leaf: Certificate, at now: Date) -> Bool {
        // Half the leaf's forward lifetime (validity less the back-dated skew).
        let lifetime = leaf.notAfter.timeIntervalSince(leaf.notBefore) - CertificateAuthority.clockSkew
        let margin = min(renewalMargin, lifetime / 2)
        return now >= leaf.notBefore && now < leaf.notAfter.addingTimeInterval(-margin)
    }
}
