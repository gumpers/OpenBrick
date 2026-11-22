import Foundation

/// One atomically replaced envelope holds both the sequence and the bytes it
/// authenticates. Serialize access to a store across processes and threads.
public struct DataStore: Sendable {
    public let url: URL
    public let verifier: DataBundleVerifier

    public init(url: URL, verifier: DataBundleVerifier) {
        self.url = url
        self.verifier = verifier
    }

    /// A failed verification or atomic write leaves the installed bundle alone.
    @discardableResult
    public func install(manifestBytes: Data, signature: Data, artifacts: [String: Data],
                        now: Date = Date()) throws -> VerifiedDataBundle {
        let current = try load()
        let candidate = try verifier.verify(manifestBytes: manifestBytes, signature: signature,
                                            artifacts: artifacts, after: current?.manifest.sequence, now: now)
        let envelope = Envelope(manifest: manifestBytes, signature: signature, artifacts: artifacts)
        let bytes = try JSONEncoder().encode(envelope)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url, options: .atomic)
        return candidate
    }

    /// Previously accepted data remains available past expiry. Recheck its
    /// signature and hashes on every load; expiry only blocks new installs.
    public func load() throws -> VerifiedDataBundle? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let limits = verifier.limits
        guard limits.totalArtifactBytes > 0, limits.manifestBytes > 0, limits.signatureBytes > 0,
              limits.totalArtifactBytes <= (Int.max - 16_384) / 2,
              limits.manifestBytes <= (Int.max - 16_384) / 2 - limits.totalArtifactBytes,
              limits.signatureBytes <= (Int.max - 16_384) / 2 - limits.totalArtifactBytes - limits.manifestBytes else {
            throw DataVerificationError.tooLarge
        }
        let limit = limits.totalArtifactBytes + limits.manifestBytes + limits.signatureBytes
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: limit * 2 + 16_384) ?? Data()
        guard bytes.count < limit * 2 + 16_384 else { throw DataVerificationError.tooLarge }
        let envelope = try JSONDecoder().decode(Envelope.self, from: bytes)
        return try verifier.verify(manifestBytes: envelope.manifest, signature: envelope.signature,
                                   artifacts: envelope.artifacts, after: nil, now: Date(), enforceExpiry: false)
    }

    private struct Envelope: Codable {
        let manifest: Data
        let signature: Data
        let artifacts: [String: Data]
    }
}
