import Foundation
import StillMedia

/// Signs a TBSCertificate with an ECDSA P-256 key.
///
/// On iOS this wraps a Secure Enclave or Keychain `SecKey`:
/// `SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, tbs)` hashes
/// the message with SHA-256 and already returns a DER ECDSA-Sig-Value, and
/// `SecKeyCopyExternalRepresentation` of the public key is the X9.63 point.
/// Tests use OpenSSL or a fake.
public protocol CertificateSigner: Sendable {
    /// ECDSA-with-SHA256 over `tbs` (the signer hashes), as a DER
    /// `ECDSA-Sig-Value ::= SEQUENCE { r INTEGER, s INTEGER }`.
    func sign(_ tbs: [UInt8]) throws -> [UInt8]
    /// Uncompressed P-256 public key: `04 || X || Y`, 65 bytes.
    var publicKeyX963: [UInt8] { get }
}

public enum CertificateError: Error, Equatable {
    /// The host isn't under any zone the CA's name constraints permit.
    case hostOutsidePermittedZones(String)
    /// Not a plain DNS host name (wildcards, IP addresses, bad labels).
    case invalidHost(String)
    /// Not a 65-byte uncompressed P-256 point.
    case invalidPublicKey
    /// The signer didn't return a DER ECDSA-Sig-Value.
    case invalidSignature
    /// The CA has expired or is not valid yet.
    case authorityNotValid
    /// A leaf validity that is empty or longer than Apple's 398-day limit.
    case invalidValidity
    /// The certificate given to reopen a CA doesn't match the signer's key.
    case authorityKeyMismatch
    /// The bytes aren't a certificate in the shape this module writes.
    case malformedCertificate
}

/// A subject or issuer name: `O=<organization>, CN=<commonName>`.
public struct DistinguishedName: Sendable, Hashable {
    public var organization: String
    public var commonName: String?

    public init(organization: String, commonName: String?) {
        self.organization = organization
        self.commonName = commonName
    }

    /// RDNs in DER order, most significant first: O, then CN. Written in
    /// RFC 4514 string order that's `CN=..., O=...`.
    public var der: [UInt8] {
        var rdns = [attribute(OID.organizationName, organization)]
        if let commonName { rdns.append(attribute(OID.commonName, commonName)) }
        return DER.sequence(rdns)
    }

    private func attribute(_ oid: String, _ value: String) -> [UInt8] {
        DER.set(DER.sequence(DER.oid(oid), DER.utf8String(value)))
    }
}

/// A signed certificate and the few fields this module reads back.
public struct Certificate: Sendable, Hashable {
    public let der: [UInt8]
    public let notBefore: Date
    public let notAfter: Date
    /// The subject's public key as an X9.63 point.
    public let publicKeyX963: [UInt8]

    /// Parse a DER certificate. Reads only validity and the public key;
    /// it does not check the signature.
    public init(der: [UInt8]) throws {
        do {
            let cert = try DERElement(parsing: der).children()
            guard cert.count == 3, cert[0].tag == DER.Tag.sequence else { throw CertificateError.malformedCertificate }
            let tbs = try cert[0].children()
            // version [0], serial, signature, issuer, validity, subject, spki, ...
            guard tbs.count >= 7, tbs[0].tag == DER.Tag.constructedContext(0) else { throw CertificateError.malformedCertificate }
            let validity = try tbs[4].children()
            guard validity.count == 2 else { throw CertificateError.malformedCertificate }
            let spki = try tbs[6].children()
            guard spki.count == 2, spki[1].tag == DER.Tag.bitString, spki[1].content.first == 0 else {
                throw CertificateError.malformedCertificate
            }
            self.der = der
            self.notBefore = try validity[0].time()
            self.notAfter = try validity[1].time()
            self.publicKeyX963 = Array(spki[1].content.dropFirst())
        } catch let error as CertificateError {
            throw error
        } catch {
            throw CertificateError.malformedCertificate
        }
    }

    public var pem: String { PEM.encode(der, label: "CERTIFICATE") }

    /// SHA-256 of the DER, as shown in Settings and by
    /// `openssl x509 -fingerprint -sha256`.
    public var sha256Fingerprint: [UInt8] { sha256(der) }
}

public enum PEM {
    /// RFC 7468 text: base64 in 64-character lines between BEGIN and END.
    public static func encode(_ der: [UInt8], label: String) -> String {
        let base64 = Data(der).base64EncodedString()
        var lines: [Substring] = []
        var rest = Substring(base64)
        while !rest.isEmpty {
            lines.append(rest.prefix(64))
            rest = rest.dropFirst(64)
        }
        return "-----BEGIN \(label)-----\n" + lines.joined(separator: "\n") + "\n-----END \(label)-----\n"
    }

    /// The DER inside the first block with `label`, or nil.
    public static func decode(_ text: String, label: String) -> [UInt8]? {
        let begin = "-----BEGIN \(label)-----", end = "-----END \(label)-----"
        guard let start = text.range(of: begin), let stop = text.range(of: end, range: start.upperBound..<text.endIndex) else {
            return nil
        }
        let body = text[start.upperBound..<stop.lowerBound].filter { !$0.isWhitespace }
        return Data(base64Encoded: String(body)).map { Array($0) }
    }
}

/// Assembly shared by the CA and leaf builders.
enum X509 {
    static let ecdsaWithSHA256 = DER.sequence(DER.oid(OID.ecdsaWithSHA256))

    /// SubjectPublicKeyInfo for an uncompressed P-256 point.
    static func subjectPublicKeyInfo(_ x963: [UInt8]) throws -> [UInt8] {
        guard x963.count == 65, x963[0] == 0x04 else { throw CertificateError.invalidPublicKey }
        return DER.sequence(
            DER.sequence(DER.oid(OID.ecPublicKey), DER.oid(OID.prime256v1)),
            DER.bitString(x963))
    }

    /// RFC 7093 section 2, method 1: the leftmost 160 bits of the SHA-256
    /// of the subjectPublicKey bit string's value. (RFC 5280's SHA-1 method
    /// would need SHA-1, which nothing else here uses.)
    static func keyIdentifier(_ x963: [UInt8]) -> [UInt8] {
        Array(sha256(x963).prefix(20))
    }

    static func validity(notBefore: Date, notAfter: Date) -> [UInt8] {
        DER.sequence(DER.time(notBefore), DER.time(notAfter))
    }

    static func extensions(_ items: [[UInt8]]) -> [UInt8] {
        DER.explicit(3, DER.sequence(items))
    }

    static func `extension`(_ oid: String, critical: Bool, value: [UInt8]) -> [UInt8] {
        // critical BOOLEAN DEFAULT FALSE: DER leaves out the default.
        var parts = [DER.oid(oid)]
        if critical { parts.append(DER.boolean(true)) }
        parts.append(DER.octetString(value))
        return DER.sequence(parts)
    }

    static func tbsCertificate(serial: [UInt8], issuer: DistinguishedName, notBefore: Date, notAfter: Date,
                               subject: DistinguishedName, publicKeyX963: [UInt8], extensions items: [[UInt8]]) throws -> [UInt8] {
        DER.sequence(
            DER.explicit(0, DER.integer(2)), // v3
            DER.integer(unsigned: serial),
            ecdsaWithSHA256,
            issuer.der,
            validity(notBefore: notBefore, notAfter: notAfter),
            subject.der,
            try subjectPublicKeyInfo(publicKeyX963),
            extensions(items))
    }

    /// Sign `tbs` and wrap it as a Certificate.
    static func sign(_ tbs: [UInt8], with signer: any CertificateSigner) throws -> Certificate {
        let signature = try signer.sign(tbs)
        try checkECDSASignature(signature)
        return try Certificate(der: DER.sequence(tbs, ecdsaWithSHA256, DER.bitString(signature)))
    }

    /// `SEQUENCE { r INTEGER, s INTEGER }`, both positive and at most 33
    /// bytes (32 plus a sign byte).
    static func checkECDSASignature(_ signature: [UInt8]) throws {
        guard let seq = try? DERElement(parsing: signature), seq.tag == DER.Tag.sequence,
              let parts = try? seq.children(), parts.count == 2 else { throw CertificateError.invalidSignature }
        for part in parts {
            guard part.tag == DER.Tag.integer, (1...33).contains(part.content.count), part.content[0] & 0x80 == 0,
                  part.content.contains(where: { $0 != 0 }) else { throw CertificateError.invalidSignature }
        }
    }

    /// 16 random bytes with the top bit clear (positive) and a non-zero
    /// first byte (so the INTEGER stays 16 bytes long).
    static func randomSerial() -> [UInt8] {
        var rng = SystemRandomNumberGenerator()
        var bytes = (0..<16).map { _ in UInt8.random(in: 0...255, using: &rng) }
        bytes[0] = max(bytes[0] & 0x7F, 1)
        return bytes
    }
}

func sha256(_ bytes: [UInt8]) -> [UInt8] {
    var hash = SHA256()
    hash.update(bytes)
    return hash.finalize().bytes
}
