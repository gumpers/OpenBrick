import Foundation
import Security
import StillCertificates

public enum CertificateKeyError: Error, Equatable {
    case keyGenerationFailed(String)
    case publicKeyUnavailable
    case signingFailed(String)
    case keychain(OSStatus)
    case notFound
    case invalidCertificate
}

/// A `CertificateSigner` over a P-256 `SecKey`: a Secure Enclave key, a
/// Keychain key, or (in tests) a key that lives only in memory.
public struct SecKeyCertificateSigner: CertificateSigner, @unchecked Sendable {
    public let privateKey: SecKey
    public let publicKeyX963: [UInt8]

    public init(privateKey: SecKey) throws {
        guard let publicKey = SecKeyCopyPublicKey(privateKey),
              let data = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?,
              data.count == 65, data.first == 0x04 else { throw CertificateKeyError.publicKeyUnavailable }
        self.privateKey = privateKey
        self.publicKeyX963 = Array(data)
    }

    /// ECDSA with SHA-256 over `tbs`; Security returns the DER
    /// `ECDSA-Sig-Value` X.509 wants.
    public func sign(_ tbs: [UInt8]) throws -> [UInt8] {
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(privateKey, .ecdsaSignatureMessageX962SHA256,
                                                    Data(tbs) as CFData, &error) as Data? else {
            throw CertificateKeyError.signingFailed(error?.takeRetainedValue().localizedDescription ?? "unknown")
        }
        return Array(signature)
    }

    /// A P-256 key that is never stored. Tests and leaf keys only.
    public static func ephemeral() throws -> SecKeyCertificateSigner {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrIsPermanent as String: false,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw CertificateKeyError.keyGenerationFailed(error?.takeRetainedValue().localizedDescription ?? "unknown")
        }
        return try SecKeyCertificateSigner(privateKey: key)
    }
}

/// Where the per-device CA key lives (plan 2.2). The key never leaves the
/// Keychain: it is created `ThisDeviceOnly`, in an access group the app and
/// the extension share, and is never exported, backed up or synced. The App
/// Group identifier doubles as the Keychain access group, so no further
/// entitlement is needed.
public struct CAKeyStore: Sendable {
    public enum Storage: String, Codable, Sendable { case secureEnclave, keychain }

    public static let tag = Data("dev.openbrick.still.media-ca.v1".utf8)
    public let accessGroup: String?

    public init(accessGroup: String?) { self.accessGroup = accessGroup }

    private func query() -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrApplicationTag as String: Self.tag,
            kSecReturnRef as String: true,
        ]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    /// The stored key, if any.
    public func load() throws -> SecKeyCertificateSigner {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query() as CFDictionary, &item)
        guard status == errSecSuccess, let item else {
            throw status == errSecItemNotFound ? CertificateKeyError.notFound : CertificateKeyError.keychain(status)
        }
        // SecItemCopyMatching with kSecReturnRef on kSecClassKey yields a SecKey.
        return try SecKeyCertificateSigner(privateKey: item as! SecKey)
    }

    /// A new key. Tries the Secure Enclave first, then the Keychain. Refuses
    /// to replace an existing key: replacing the CA is a key-gated action.
    public func create(preferSecureEnclave: Bool = true) throws -> (SecKeyCertificateSigner, Storage) {
        if (try? load()) != nil { throw CertificateKeyError.keychain(errSecDuplicateItem) }
        if preferSecureEnclave, let signer = try? generate(secureEnclave: true) { return (signer, .secureEnclave) }
        return (try generate(secureEnclave: false), .keychain)
    }

    private func generate(secureEnclave: Bool) throws -> SecKeyCertificateSigner {
        var flags: SecAccessControlCreateFlags = []
        if secureEnclave { flags.insert(.privateKeyUsage) }
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                                           flags, &error) else {
            throw CertificateKeyError.keyGenerationFailed(error?.takeRetainedValue().localizedDescription ?? "access control")
        }
        var privateAttributes: [String: Any] = [
            kSecAttrIsPermanent as String: true,
            kSecAttrApplicationTag as String: Self.tag,
            kSecAttrAccessControl as String: access,
        ]
        if let accessGroup { privateAttributes[kSecAttrAccessGroup as String] = accessGroup }
        var attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: privateAttributes,
        ]
        if secureEnclave { attributes[kSecAttrTokenID as String] = kSecAttrTokenIDSecureEnclave }
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw CertificateKeyError.keyGenerationFailed(error?.takeRetainedValue().localizedDescription ?? "unknown")
        }
        return try SecKeyCertificateSigner(privateKey: key)
    }

    /// Whether the stored key lives in the Secure Enclave.
    public func storage() -> Storage? {
        var q = query()
        q[kSecReturnRef as String] = nil
        q[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let attributes = item as? [String: Any] else { return nil }
        let token = attributes[kSecAttrTokenID as String] as? String
        return token == (kSecAttrTokenIDSecureEnclave as String) ? .secureEnclave : .keychain
    }

    /// Removes the key. Only for the key-gated "replace certificate" action.
    public func delete() throws {
        var q = query()
        q[kSecReturnRef as String] = nil
        let status = SecItemDelete(q as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CertificateKeyError.keychain(status) }
    }
}

/// Checks a leaf the way a TLS client on this device would.
public enum CertificateTrust {
    public struct Result: Equatable, Sendable {
        public var trusted: Bool
        public var error: String?
        public init(trusted: Bool, error: String? = nil) {
            self.trusted = trusted
            self.error = error
        }
    }

    /// `SecTrustEvaluateWithError` with the default SSL policy for `host`.
    /// With `anchors` nil the system's trust store decides, which includes a
    /// user-installed CA only when full trust is on; that is the on-device
    /// check. Tests pass the CA as the only anchor.
    public static func evaluate(leaf: Certificate, chain: [Certificate] = [], host: String,
                                anchors: [Certificate]? = nil, at date: Date = Date()) throws -> Result {
        let certificates = try ([leaf] + chain).map(secCertificate)
        var trust: SecTrust?
        let policy = SecPolicyCreateSSL(true, host as CFString)
        let status = SecTrustCreateWithCertificates(certificates as CFArray, policy, &trust)
        guard status == errSecSuccess, let trust else { throw CertificateKeyError.keychain(status) }
        if let anchors {
            SecTrustSetAnchorCertificates(trust, try anchors.map(secCertificate) as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, true)
        }
        SecTrustSetNetworkFetchAllowed(trust, false)
        SecTrustSetVerifyDate(trust, date as CFDate)
        var error: CFError?
        let ok = SecTrustEvaluateWithError(trust, &error)
        return Result(trusted: ok, error: ok ? nil : (error.map { CFErrorCopyDescription($0) as String } ?? "untrusted"))
    }

    public static func secCertificate(_ certificate: Certificate) throws -> SecCertificate {
        guard let sec = SecCertificateCreateWithData(nil, Data(certificate.der) as CFData) else {
            throw CertificateKeyError.invalidCertificate
        }
        return sec
    }
}
