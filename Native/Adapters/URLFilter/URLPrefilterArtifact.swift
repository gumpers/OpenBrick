import Foundation
import CryptoKit

/// Manifest metadata is not a category-list format. It describes an independently
/// produced Apple-compatible binary, paired with the same real PIR dataset.
struct URLPrefilterManifest: Decodable {
    let appBundleIdentifier: String
    let pirUsecase: String
    let schemaVersion: Int
    let format: String
    let datasetRevision: String
    let generatedAt: Date
    let expiresAt: Date
    let binaryFilename: String
    let sha256: String
    let bitCount: Int
    let hashCount: Int
    let murmurSeed: UInt32
    let pirServerURL: URL
    let pirPrivacyPassIssuerURL: URL
}

struct URLPrefilterArtifact {
    let manifest: URLPrefilterManifest
    let bytes: Data

    func isExpired(at now: Date = Date()) -> Bool { manifest.expiresAt <= now }

    static let format = "apple-neurlfilter-fnv1a32-murmur3-32-doublehash"
    static let maximumBytes = 16_777_216

    /// `allowExpired` is for the copy bundled in the signed extension only: an out-of-date list keeps
    /// blocking rather than the filter stopping (which, failing open, would unblock everything).
    /// A mutable App Group manifest must still be in date, so an old signed manifest can't be replayed.
    static func validate(manifestData: Data, binary: Data, at now: Date = Date(), allowExpired: Bool = false) throws -> Self {
        guard !manifestData.isEmpty, manifestData.count <= 16_384,
              !binary.isEmpty, binary.count <= maximumBytes else { throw URLArtifactError.invalidArtifact }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(URLPrefilterManifest.self, from: manifestData)
        guard manifest.appBundleIdentifier.range(of: "^[A-Za-z0-9][A-Za-z0-9-]*(\\.[A-Za-z0-9][A-Za-z0-9-]*)+$", options: .regularExpression) != nil,
              manifest.pirUsecase == manifest.appBundleIdentifier + ".url.filtering",
              manifest.schemaVersion == 1, manifest.format == format,
              manifest.binaryFilename == "prefilter.bin",
              manifest.datasetRevision.range(of: "^[a-f0-9]{40,64}$", options: .regularExpression) != nil,
              manifest.sha256.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
              manifest.generatedAt <= now.addingTimeInterval(300),
              (allowExpired || manifest.expiresAt > now), manifest.expiresAt > manifest.generatedAt,
              manifest.bitCount > 0, manifest.bitCount <= maximumBytes * 8,
              (1...32).contains(manifest.hashCount),
              binary.count == (manifest.bitCount + 7) / 8,
              PIRServiceEndpoint.isAllowed(manifest.pirServerURL, allowDevelopmentHTTP: PIRServiceEndpoint.allowsDevelopmentHTTP),
              manifest.pirServerURL.host != nil,
              manifest.pirServerURL.user == nil, manifest.pirServerURL.password == nil,
              manifest.pirServerURL.query == nil, manifest.pirServerURL.fragment == nil,
              PIRServiceEndpoint.isAllowed(manifest.pirPrivacyPassIssuerURL, allowDevelopmentHTTP: PIRServiceEndpoint.allowsDevelopmentHTTP),
              SHA256.hash(data: binary).map({ String(format: "%02x", $0) }).joined() == manifest.sha256 else {
            throw URLArtifactError.invalidArtifact
        }
        return Self(manifest: manifest, bytes: binary)
    }

    static func load(bundle: Bundle = .main, at now: Date = Date()) throws -> Self {
        // Prefer a bundle resource. It has no live updater and is covered by the
        // extension's code signature when properly distributed.
        if let manifestURL = bundle.url(forResource: "url-prefilter", withExtension: "json") {
            let manifestData = try boundedRead(manifestURL, maximum: 16_384)
            let binaryURL = manifestURL.deletingLastPathComponent().appendingPathComponent("prefilter.bin")
            return try validate(manifestData: manifestData,
                                binary: boundedRead(binaryURL, maximum: maximumBytes), at: now, allowExpired: true)
        }
        // No group is supplied in this project. If a real group is later configured,
        // mutable manifests additionally require a signature verified against a
        // public key anchored in the signed extension bundle.
        guard let group = bundle.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String,
              !group.isEmpty,
              let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
              let keyText = bundle.object(forInfoDictionaryKey: "StillURLPrefilterSigningPublicKey") as? String,
              let keyData = Data(base64Encoded: keyText), keyData.count == 32 else {
            throw URLArtifactError.missingArtifact
        }
        let artifactDirectory = directory.appendingPathComponent("URLFilter", isDirectory: true)
        let manifestData = try boundedRead(artifactDirectory.appendingPathComponent("url-prefilter.json"), maximum: 16_384)
        let signature = try boundedRead(artifactDirectory.appendingPathComponent("url-prefilter.signature"), maximum: 64)
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: keyData)
        guard signature.count == 64, key.isValidSignature(signature, for: manifestData) else {
            throw URLArtifactError.invalidSignature
        }
        // Mutable updates must be in date, so an old signed manifest can't be replayed.
        return try validate(manifestData: manifestData,
                            binary: boundedRead(artifactDirectory.appendingPathComponent("prefilter.bin"), maximum: maximumBytes), at: now, allowExpired: false)
    }

    private static func boundedRead(_ url: URL, maximum: Int) throws -> Data {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= maximum else { throw URLArtifactError.invalidArtifact }
        let data = try Data(contentsOf: url)
        guard data.count <= maximum else { throw URLArtifactError.invalidArtifact }
        return data
    }
}

/// Startup pairing rules for the control provider. The host app enforces the full
/// manifest/server/bundle pairing before it saves anything; here we only refuse a
/// configuration we can positively see is wrong. Fields the system does not expose
/// to the extension (nil) are not treated as failures.
enum URLFilterPairing {
    static func problem(manifest: URLPrefilterManifest, ownIdentifier: String?,
                        savedControlProvider: String?, savedServerURL: URL?, savedIssuerURL: URL?) -> String? {
        guard let ownIdentifier, ownIdentifier == manifest.appBundleIdentifier + ".url-filter" else {
            return "extension bundle identifier does not match the manifest host"
        }
        if let savedControlProvider, savedControlProvider != ownIdentifier {
            return "saved control provider belongs to another extension"
        }
        if let savedServerURL, savedServerURL != manifest.pirServerURL {
            return "saved PIR server does not match the bundled dataset"
        }
        if let savedIssuerURL, savedIssuerURL != manifest.pirPrivacyPassIssuerURL {
            return "saved Privacy Pass issuer does not match the bundled dataset"
        }
        return nil
    }
}

enum URLArtifactError: Error {
    case missingArtifact
    case invalidArtifact
    case invalidSignature
    case missingPIRConfiguration
}
