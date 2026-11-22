import Foundation

/// The unsigned `.mobileconfig` that installs Still's packet-tunnel VPN
/// configuration together with the Still CA.
///
/// **Not used by the App Store app.** Following Apple's published text
/// (Apple's certificate delivery rules), the App Store app installs the
/// tunnel with NETunnelProviderManager and hands the CA over as a plain
/// certificate file (`CertificateFile`). It never delivers a consumer
/// configuration profile. This builder stays for contributor and self-hosted
/// testing, and as the fallback if that path changes.
///
/// Why the CA travels inside a VPN profile: DPLA 3.3.5(A) lets apps deliver
/// configuration profiles to consumers only "for the purposes of
/// configuration of Wi-Fi, APN, VPN, or MDM settings". A profile holding
/// just a root certificate is outside that list, so the certificate goes in
/// the VPN profile for Still's own tunnel, and removing the profile removes
/// both. Apple has NOT confirmed that this is acceptable, and request H is
/// not being sent. Don't build App Store onboarding on it.
///
/// Payload keys follow Apple's Device Management reference, "VPN"
/// (developer.apple.com/documentation/devicemanagement/vpn), checked
/// 10 November 2026. The minimum for a third-party packet tunnel:
/// - `VPNType` (required) = `VPN`, for a network extension provider.
/// - `UserDefinedName` (required): the name shown in Settings › VPN.
/// - `VPNSubType`: required when `VPNType` is `VPN`. Apple: "If the
///   configuration targets a VPN solution that uses a network extension
///   provider, then this field contains the bundle identifier of the app
///   that contains the provider." So it is the phone app's ID, not the
///   extension's.
/// - `VPN` dictionary ("VPN.VPN"): `RemoteAddress` (required). Still's
///   tunnel has no server, so it is `127.0.0.1`. `AuthenticationMethod` is
///   `Password` with no `AuthPassword`; the tunnel ignores both.
///   `ProviderBundleIdentifier` names the packet-tunnel extension and
///   `ProviderType` is `packet-tunnel` (both optional, given explicitly).
/// The certificate payload is `com.apple.security.root` ("CertificateRoot"):
/// `PayloadContent` is the DER certificate. Only the public certificate is
/// ever written; the type can't hold a key.
public struct VPNProfile: Sendable {
    public static let defaultAppBundleID = "dev.openbrick.still.phone-protection"
    public static let defaultTunnelBundleID = "dev.openbrick.still.phone-protection.media-tunnel"
    public static let defaultProfileIdentifier = "dev.openbrick.still.phone-protection.media-filter"

    public let authority: Certificate
    /// `VPNSubType`: the app that contains the tunnel.
    public let appBundleID: String
    /// `VPN.ProviderBundleIdentifier`: the packet-tunnel extension.
    public let tunnelBundleID: String
    /// Stable across CA rotations, so a new profile replaces the old one.
    public let profileIdentifier: String

    public init(authority: Certificate, appBundleID: String = defaultAppBundleID,
                tunnelBundleID: String = defaultTunnelBundleID, profileIdentifier: String = defaultProfileIdentifier) {
        self.authority = authority
        self.appBundleID = appBundleID
        self.tunnelBundleID = tunnelBundleID
        self.profileIdentifier = profileIdentifier
    }

    public static let displayName = "Still"

    public static var payloadDescription: String {
        let zones = CertificateAuthority.permittedZones
        let zoneList = zones.dropLast().joined(separator: ", ") + " and " + zones.last!
        return "Sets up Still's media filter on this iPhone. It adds a VPN configuration for Still's filter, which "
            + "runs on this iPhone, and a certificate that Still created on this iPhone. The certificate can only be "
            + "used for \(zoneList), the servers X and Instagram use for images and video. Removing this profile "
            + "removes both."
    }

    /// Payload UUIDs derived from the CA fingerprint: the same CA always
    /// gives the same profile.
    public func payloadUUID(_ role: String) -> UUID {
        let digest = sha256(authority.sha256Fingerprint + Array("\0still-profile\0\(role)".utf8))
        var b = Array(digest.prefix(16))
        b[6] = (b[6] & 0x0F) | 0x80 // RFC 9562 version 8 (custom)
        b[8] = (b[8] & 0x3F) | 0x80 // RFC 9562 variant
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    var propertyList: PropertyList {
        let vpn: PropertyList = .dict([
            ("PayloadType", .string("com.apple.vpn.managed")),
            ("PayloadVersion", .integer(1)),
            ("PayloadIdentifier", .string(profileIdentifier + ".vpn")),
            ("PayloadUUID", .string(payloadUUID("vpn").uuidString)),
            ("PayloadDisplayName", .string("Still media filter VPN")),
            ("UserDefinedName", .string(Self.displayName)),
            ("VPNType", .string("VPN")),
            ("VPNSubType", .string(appBundleID)),
            ("VPN", .dict([
                ("AuthenticationMethod", .string("Password")),
                ("RemoteAddress", .string("127.0.0.1")),
                ("ProviderBundleIdentifier", .string(tunnelBundleID)),
                ("ProviderType", .string("packet-tunnel")),
            ])),
        ])
        let root: PropertyList = .dict([
            ("PayloadType", .string("com.apple.security.root")),
            ("PayloadVersion", .integer(1)),
            ("PayloadIdentifier", .string(profileIdentifier + ".ca")),
            ("PayloadUUID", .string(payloadUUID("ca").uuidString)),
            ("PayloadDisplayName", .string("Still on-device filter certificate")),
            ("PayloadCertificateFileName", .string("Still.cer")),
            ("PayloadContent", .data(authority.der)),
        ])
        return .dict([
            ("PayloadType", .string("Configuration")),
            ("PayloadVersion", .integer(1)),
            ("PayloadIdentifier", .string(profileIdentifier)),
            ("PayloadUUID", .string(payloadUUID("profile").uuidString)),
            ("PayloadDisplayName", .string(Self.displayName)),
            ("PayloadDescription", .string(Self.payloadDescription)),
            ("PayloadOrganization", .string("Still")),
            ("PayloadRemovalDisallowed", .bool(false)),
            ("PayloadContent", .array([vpn, root])),
        ])
    }

    /// The profile as an XML property list, ready to serve as
    /// `application/x-apple-aspen-config`.
    public func mobileconfig() -> Data { Data(propertyList.xmlDocument.utf8) }
}

/// Just enough of an XML property-list writer for the profile. Keys keep
/// their order, so the output is stable and readable.
indirect enum PropertyList {
    case string(String)
    case integer(Int)
    case bool(Bool)
    case data([UInt8])
    case array([PropertyList])
    case dict([(String, PropertyList)])

    var xmlDocument: String {
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">

        """
        write(to: &out, indent: "")
        return out + "</plist>\n"
    }

    private func write(to out: inout String, indent: String) {
        switch self {
        case .string(let s): out += "\(indent)<string>\(Self.escape(s))</string>\n"
        case .integer(let i): out += "\(indent)<integer>\(i)</integer>\n"
        case .bool(let b): out += "\(indent)<\(b ? "true" : "false")/>\n"
        case .data(let bytes):
            out += "\(indent)<data>\n"
            let base64 = Data(bytes).base64EncodedString()
            var rest = Substring(base64)
            while !rest.isEmpty {
                out += "\(indent)\(rest.prefix(64))\n"
                rest = rest.dropFirst(64)
            }
            out += "\(indent)</data>\n"
        case .array(let items):
            out += "\(indent)<array>\n"
            for item in items { item.write(to: &out, indent: indent + "\t") }
            out += "\(indent)</array>\n"
        case .dict(let pairs):
            out += "\(indent)<dict>\n"
            for (key, value) in pairs {
                out += "\(indent)\t<key>\(Self.escape(key))</key>\n"
                value.write(to: &out, indent: indent + "\t")
            }
            out += "\(indent)</dict>\n"
        }
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
