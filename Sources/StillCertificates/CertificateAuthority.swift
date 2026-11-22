import Foundation
import StillMedia

/// Still's per-device CA (docs/ON-DEVICE-MEDIA-FILTER.md 2.2).
///
/// The CA can only sign for the media zones: its name constraints are
/// critical and permit `dNSName` subtrees for `InterceptionZones.all` and
/// nothing else, with `pathLen 0`. Its private key stays behind the
/// `CertificateSigner`.
public struct CertificateAuthority: Sendable {
    public static let subject = DistinguishedName(organization: "Still", commonName: "Still on-device filter")
    /// The zones the name constraints permit. Same table as the tunnel's DNS
    /// match domains.
    public static var permittedZones: [String] { InterceptionZones.all }
    public static let lifetime: TimeInterval = 730 * 86_400
    public static let leafLifetime: TimeInterval = 7 * 86_400
    /// Both kinds of certificate start this far in the past, so a phone
    /// whose clock runs a little slow still accepts them.
    public static let clockSkew: TimeInterval = 3_600
    /// Apple's limit for TLS server certificates (support.apple.com/HT210176
    /// and HT211025): validity of at most 398 days.
    public static let maximumLeafValidity: TimeInterval = 398 * 86_400

    public let certificate: Certificate
    /// subjectKeyIdentifier, repeated as each leaf's authorityKeyIdentifier.
    public let keyIdentifier: [UInt8]
    private let signer: any CertificateSigner

    /// Mint a new self-signed CA for the signer's key.
    public static func generate(signer: any CertificateSigner, now: Date = Date()) throws -> CertificateAuthority {
        try generate(signer: signer, now: now, serial: X509.randomSerial())
    }

    static func generate(signer: any CertificateSigner, now: Date, serial: [UInt8]) throws -> CertificateAuthority {
        let notBefore = now.addingTimeInterval(-clockSkew)
        let tbs = try tbsCertificate(publicKeyX963: signer.publicKeyX963, serial: serial,
                                     notBefore: notBefore, notAfter: notBefore.addingTimeInterval(lifetime))
        return try CertificateAuthority(certificate: X509.sign(tbs, with: signer), signer: signer)
    }

    /// Reopen a CA minted earlier, for example in the tunnel extension. The
    /// certificate's key must be the signer's.
    public init(certificate: Certificate, signer: any CertificateSigner) throws {
        guard certificate.publicKeyX963 == signer.publicKeyX963 else { throw CertificateError.authorityKeyMismatch }
        self.certificate = certificate
        self.signer = signer
        self.keyIdentifier = X509.keyIdentifier(signer.publicKeyX963)
    }

    /// The CA's TBSCertificate: v3, self-issued, with basicConstraints
    /// (critical, CA, pathLen 0), keyUsage (critical, keyCertSign and
    /// cRLSign), nameConstraints (critical, permitted DNS zones) and
    /// subjectKeyIdentifier.
    public static func tbsCertificate(publicKeyX963: [UInt8], serial: [UInt8], notBefore: Date, notAfter: Date) throws -> [UInt8] {
        let permitted = permittedZones.map { zone in
            // GeneralSubtree ::= SEQUENCE { base GeneralName, ... }, with
            // dNSName [2] IA5String. A zone covers itself and every name
            // under it (RFC 5280 4.2.1.10).
            DER.sequence(DER.tlv(DER.Tag.context(2), Array(zone.utf8)))
        }
        return try X509.tbsCertificate(
            serial: serial, issuer: subject, notBefore: notBefore, notAfter: notAfter,
            subject: subject, publicKeyX963: publicKeyX963, extensions: [
                X509.extension(OID.basicConstraints, critical: true,
                               value: DER.sequence(DER.boolean(true), DER.integer(0))),
                X509.extension(OID.keyUsage, critical: true,
                               value: DER.namedBits([KeyUsage.keyCertSign, KeyUsage.cRLSign])),
                // NameConstraints ::= SEQUENCE { permittedSubtrees [0] GeneralSubtrees }
                X509.extension(OID.nameConstraints, critical: true,
                               value: DER.sequence(DER.tlv(DER.Tag.constructedContext(0), permitted.flatMap { $0 }))),
                X509.extension(OID.subjectKeyIdentifier, critical: false,
                               value: DER.octetString(X509.keyIdentifier(publicKeyX963))),
            ])
    }

    /// Issue a seven-day TLS server certificate for one media host.
    ///
    /// Every leaf for a tunnel session can share one key pair; pass its
    /// public key here and give the private key to the TLS server.
    public func issueLeaf(for host: String, publicKeyX963: [UInt8], now: Date = Date()) throws -> Certificate {
        try issueLeaf(for: host, publicKeyX963: publicKeyX963, now: now, serial: X509.randomSerial(), enforcingZones: true)
    }

    /// `enforcingZones: false` exists only so tests can prove that a
    /// verifier rejects an out-of-zone leaf because of the name constraints.
    func issueLeaf(for host: String, publicKeyX963: [UInt8], now: Date, serial: [UInt8], enforcingZones: Bool) throws -> Certificate {
        let notBefore = now.addingTimeInterval(-Self.clockSkew)
        let notAfter = min(now.addingTimeInterval(Self.leafLifetime), certificate.notAfter)
        guard now >= certificate.notBefore, now < certificate.notAfter else { throw CertificateError.authorityNotValid }
        let tbs = try Self.leafTBSCertificate(host: host, publicKeyX963: publicKeyX963, issuerKeyIdentifier: keyIdentifier,
                                              serial: serial, notBefore: notBefore, notAfter: notAfter,
                                              enforcingZones: enforcingZones)
        return try X509.sign(tbs, with: signer)
    }

    /// A leaf TBSCertificate. Apple requires a server certificate to carry
    /// its DNS name in subjectAltName (CN is ignored), to include
    /// extendedKeyUsage serverAuth, and to be valid for at most 398 days
    /// (HT210176, HT211025). It also gets keyUsage digitalSignature,
    /// basicConstraints CA:FALSE and authorityKeyIdentifier.
    public static func leafTBSCertificate(host: String, publicKeyX963: [UInt8], issuerKeyIdentifier: [UInt8],
                                          serial: [UInt8], notBefore: Date, notAfter: Date) throws -> [UInt8] {
        try leafTBSCertificate(host: host, publicKeyX963: publicKeyX963, issuerKeyIdentifier: issuerKeyIdentifier,
                               serial: serial, notBefore: notBefore, notAfter: notAfter, enforcingZones: true)
    }

    static func leafTBSCertificate(host: String, publicKeyX963: [UInt8], issuerKeyIdentifier: [UInt8],
                                   serial: [UInt8], notBefore: Date, notAfter: Date, enforcingZones: Bool) throws -> [UInt8] {
        let name = try checkedHost(host)
        if enforcingZones, InterceptionZones.zone(containing: name) == nil {
            throw CertificateError.hostOutsidePermittedZones(name)
        }
        guard notAfter > notBefore, notAfter.timeIntervalSince(notBefore) <= maximumLeafValidity else {
            throw CertificateError.invalidValidity
        }
        // ub-common-name is 64. SAN carries the name either way.
        let subject = DistinguishedName(organization: "Still", commonName: name.utf8.count <= 64 ? name : nil)
        return try X509.tbsCertificate(
            serial: serial, issuer: Self.subject, notBefore: notBefore, notAfter: notAfter,
            subject: subject, publicKeyX963: publicKeyX963, extensions: [
                X509.extension(OID.basicConstraints, critical: true, value: DER.sequence()),
                X509.extension(OID.keyUsage, critical: true, value: DER.namedBits([KeyUsage.digitalSignature])),
                X509.extension(OID.extendedKeyUsage, critical: false, value: DER.sequence(DER.oid(OID.serverAuth))),
                X509.extension(OID.subjectAltName, critical: false,
                               value: DER.sequence(DER.tlv(DER.Tag.context(2), Array(name.utf8)))),
                // AuthorityKeyIdentifier ::= SEQUENCE { keyIdentifier [0] OCTET STRING }
                X509.extension(OID.authorityKeyIdentifier, critical: false,
                               value: DER.sequence(DER.tlv(DER.Tag.context(0), issuerKeyIdentifier))),
            ])
    }

    /// Lower-cased host without a trailing dot, made of LDH labels. Rejects
    /// wildcards, IP literals and anything an IA5String dNSName can't hold.
    static func checkedHost(_ host: String) throws -> String {
        let name = MediaPath.normalizeHost(host)
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        let valid = !name.isEmpty && name.utf8.count <= 253 && labels.count >= 2
            && labels.allSatisfy { label in
                (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
                    && label.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D }
            }
            && !(labels.last!.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }) // last label numeric: an IPv4 literal
        guard valid else { throw CertificateError.invalidHost(host) }
        return name
    }
}

/// KeyUsage bit numbers (RFC 5280 4.2.1.3).
enum KeyUsage {
    static let digitalSignature = 0
    static let keyCertSign = 5
    static let cRLSign = 6
}
