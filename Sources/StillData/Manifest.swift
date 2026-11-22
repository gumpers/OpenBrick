import Foundation
import StillMedia

/// A single public data file. Names are simple ASCII filenames, not paths.
public struct DataArtifact: Codable, Equatable, Sendable {
    public let name: String
    public let size: Int
    public let sha256: String
    public let mediaType: String

    public init(name: String, size: Int, sha256: String, mediaType: String) {
        self.name = name
        self.size = size
        self.sha256 = sha256
        self.mediaType = mediaType
    }
}

/// Version 1 timestamps are whole Unix seconds. The signature covers
/// `canonicalBytes()`, not a reserialized interpretation of arbitrary JSON.
public struct DataManifest: Codable, Equatable, Sendable {
    public let formatVersion: Int
    public let sequence: UInt64
    public let createdAt: Int64
    public let expiresAt: Int64
    public let artifacts: [DataArtifact]

    public init(formatVersion: Int = 1, sequence: UInt64, createdAt: Int64, expiresAt: Int64, artifacts: [DataArtifact]) {
        self.formatVersion = formatVersion
        self.sequence = sequence
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.artifacts = artifacts
    }

    public func canonicalBytes() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// The verifier must check ECDSA P-256/SHA-256 and a DER X9.62 signature
/// against the public key pinned by the app. It must not trust a downloaded key.
public protocol SignatureVerifier: Sendable {
    func verify(signature: Data, message: Data) throws -> Bool
}

public enum DataVerificationError: Error, Equatable {
    case invalidManifest, invalidSignature, expired, rollback, tooLarge
    case invalidArtifact, invalidHostTable, outOfZone
}

public struct DataLimits: Sendable {
    public var manifestBytes: Int
    public var signatureBytes: Int
    public var artifactBytes: Int
    public var totalArtifactBytes: Int
    public var artifactCount: Int

    public init(manifestBytes: Int = 64_000, signatureBytes: Int = 128,
                artifactBytes: Int = 16_000_000, totalArtifactBytes: Int = 48_000_000,
                artifactCount: Int = 32) {
        self.manifestBytes = manifestBytes
        self.signatureBytes = signatureBytes
        self.artifactBytes = artifactBytes
        self.totalArtifactBytes = totalArtifactBytes
        self.artifactCount = artifactCount
    }
}

public struct VerifiedDataBundle: Sendable {
    public let manifest: DataManifest
    public let artifacts: [String: Data]
}

public struct DataBundleVerifier: Sendable {
    public let signatureVerifier: any SignatureVerifier
    public let limits: DataLimits

    public init(signatureVerifier: any SignatureVerifier, limits: DataLimits = DataLimits()) {
        self.signatureVerifier = signatureVerifier
        self.limits = limits
    }

    /// Callers must also bound downloads while receiving them, before making Data.
    public func verify(manifestBytes: Data, signature: Data, artifacts: [String: Data],
                       after sequence: UInt64? = nil, now: Date = Date()) throws -> VerifiedDataBundle {
        try verify(manifestBytes: manifestBytes, signature: signature, artifacts: artifacts,
                   after: sequence, now: now, enforceExpiry: true)
    }

    func verify(manifestBytes: Data, signature: Data, artifacts: [String: Data],
                after sequence: UInt64?, now: Date, enforceExpiry: Bool) throws -> VerifiedDataBundle {
        guard limits.manifestBytes > 0, limits.signatureBytes > 0, limits.artifactBytes > 0,
              limits.totalArtifactBytes > 0, limits.artifactCount > 0,
              manifestBytes.count <= limits.manifestBytes, signature.count <= limits.signatureBytes else {
            throw DataVerificationError.tooLarge
        }
        guard !signature.isEmpty, try signatureVerifier.verify(signature: signature, message: manifestBytes) else {
            throw DataVerificationError.invalidSignature
        }
        guard let manifest = try? JSONDecoder().decode(DataManifest.self, from: manifestBytes),
              let canonical = try? manifest.canonicalBytes(), canonical == manifestBytes,
              manifest.formatVersion == 1, manifest.sequence > 0,
              manifest.createdAt < manifest.expiresAt,
              !manifest.artifacts.isEmpty, manifest.artifacts.count <= limits.artifactCount else {
            throw DataVerificationError.invalidManifest
        }
        if let sequence, manifest.sequence <= sequence { throw DataVerificationError.rollback }
        if enforceExpiry && (Double(manifest.expiresAt) <= now.timeIntervalSince1970 ||
                             Double(manifest.createdAt) > now.timeIntervalSince1970 + 3600) {
            throw DataVerificationError.expired
        }
        var names = Set<String>()
        var total = 0
        for entry in manifest.artifacts {
            guard Self.validName(entry.name), names.insert(entry.name).inserted,
                  entry.size >= 0, entry.sha256.count == 64,
                  entry.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  !entry.mediaType.isEmpty, entry.mediaType.utf8.count <= 128,
                  entry.mediaType.utf8.allSatisfy({ (32...126).contains($0) }) else {
                throw DataVerificationError.invalidManifest
            }
            guard entry.size <= limits.artifactBytes, entry.size <= limits.totalArtifactBytes, total <= limits.totalArtifactBytes - entry.size else {
                throw DataVerificationError.tooLarge
            }
            total += entry.size
            guard let data = artifacts[entry.name], data.count == entry.size,
                  Digest.sha256(data).hex == entry.sha256 else { throw DataVerificationError.invalidArtifact }
        }
        guard artifacts.count == names.count else { throw DataVerificationError.invalidArtifact }
        if let media = artifacts["media-hosts.json"] {
            guard let table = try? JSONDecoder().decode(MediaHostTable.self, from: media) else {
                throw DataVerificationError.invalidHostTable
            }
            _ = try table.platformTable()
        }
        return VerifiedDataBundle(manifest: manifest, artifacts: artifacts)
    }

    private static func validName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 128 && name != "." && name != ".." &&
        name.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || $0 == 45 || $0 == 46 || $0 == 95 }
    }
}
