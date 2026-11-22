import Foundation
import StillCertificates

/// The `media-tunnel` folder in the App Group, shared by the app, the
/// extension and the monitor. Holds the CA's public certificate and spike
/// reports. Never media, never keys.
public struct MediaTunnelStorage: Sendable {
    public static let caCertificateFile = "ca.cer"
    public static let caStorageFile = "ca-storage.json"

    public let directory: URL
    public let appGroup: String

    /// From the bundle's `StillAppGroupIdentifier`, as the rest of Still does.
    public init?(bundle: Bundle = .main) {
        guard let group = bundle.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        self.init(directory: container.appendingPathComponent(MediaTunnelContract.Files.directory, isDirectory: true),
                  appGroup: group)
    }

    public init(directory: URL, appGroup: String) {
        self.directory = directory
        self.appGroup = appGroup
    }

    public func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    public func write<T: Encodable>(_ value: T, to name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(value).write(to: url(name), options: .atomic)
    }

    public func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: url(name)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    public func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url(name).path) }

    public func remove(_ name: String) { try? FileManager.default.removeItem(at: url(name)) }

    public func caCertificate() -> Certificate? {
        guard let data = try? Data(contentsOf: url(Self.caCertificateFile)) else { return nil }
        return try? Certificate(der: Array(data))
    }

    public func saveCACertificate(_ certificate: Certificate) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(certificate.der).write(to: url(Self.caCertificateFile), options: .atomic)
    }

    /// The Keychain access group for the CA key: the App Group itself.
    public var keyStore: CAKeyStore { CAKeyStore(accessGroup: appGroup) }

    /// The CA as the extension uses it: the saved certificate with the
    /// stored key. Fails if either is missing or they don't match.
    public func loadAuthority() throws -> CertificateAuthority {
        guard let certificate = caCertificate() else { throw CertificateKeyError.notFound }
        return try CertificateAuthority(certificate: certificate, signer: keyStore.load())
    }
}
