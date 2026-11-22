import Foundation

/// The CA as a plain certificate file, which is how the App Store app hands it to iOS.
///
/// The app never builds or delivers a configuration profile. DPLA 3.3.5(A) limits consumer
/// profiles to Wi-Fi, APN, VPN and MDM settings, and the tunnel itself is installed with
/// NETunnelProviderManager. Safari or Files opens this file, iOS shows its own install and
/// full-trust screens, and the user decides. Still never overrides them. Treating a certificate
/// file as outside 3.3.5(A) is our reading of Apple's text, not an Apple approval
/// (Apple's certificate delivery rules).
public struct CertificateFile: Sendable, Equatable {
    public static let fileName = "Still.cer"
    /// The type iOS recognises for a downloadable CA certificate.
    public static let mimeType = "application/x-x509-ca-cert"

    /// DER of the public certificate only. The type has no place for a key.
    public let data: Data

    public init(_ certificate: Certificate) { data = Data(certificate.der) }
}
