#if canImport(Security)
import Foundation
import Security
import XCTest
@testable import StillCertificates

final class SecKeyTrustTests: XCTestCase {
    private struct Signer: CertificateSigner, @unchecked Sendable {
        let key: SecKey
        let publicKeyX963: [UInt8]

        init() throws {
            var error: Unmanaged<CFError>?
            let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                                             kSecAttrKeySizeInBits as String: 256]
            guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
                throw error!.takeRetainedValue() as Error
            }
            self.key = key
            guard let publicKey = SecKeyCopyPublicKey(key),
                  let bytes = SecKeyCopyExternalRepresentation(publicKey, &error) else {
                throw error!.takeRetainedValue() as Error
            }
            publicKeyX963 = Array(bytes as Data)
        }

        func sign(_ tbs: [UInt8]) throws -> [UInt8] {
            var error: Unmanaged<CFError>?
            guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, Data(tbs) as CFData, &error) else {
                throw error!.takeRetainedValue() as Error
            }
            return Array(signature as Data)
        }
    }

    func testAppleTrustEnforcesNameConstraints() throws {
        let caSigner = try Signer(), leafSigner = try Signer()
        let ca = try CertificateAuthority.generate(signer: caSigner)
        let allowed = try ca.issueLeaf(for: "pbs.twimg.com", publicKeyX963: leafSigner.publicKeyX963)
        let outside = try ca.issueLeaf(for: "example.com", publicKeyX963: leafSigner.publicKeyX963,
                                       now: Date(), serial: [1], enforcingZones: false)
        func trusted(_ leaf: Certificate, host: String) throws -> Bool {
            let leafCert = try XCTUnwrap(SecCertificateCreateWithData(nil, Data(leaf.der) as CFData))
            let anchor = try XCTUnwrap(SecCertificateCreateWithData(nil, Data(ca.certificate.der) as CFData))
            var trust: SecTrust?
            XCTAssertEqual(SecTrustCreateWithCertificates(leafCert, SecPolicyCreateSSL(true, host as CFString), &trust), errSecSuccess)
            let evaluator = try XCTUnwrap(trust)
            XCTAssertEqual(SecTrustSetAnchorCertificates(evaluator, [anchor] as CFArray), errSecSuccess)
            XCTAssertEqual(SecTrustSetAnchorCertificatesOnly(evaluator, true), errSecSuccess)
            return SecTrustEvaluateWithError(evaluator, nil)
        }
        XCTAssertTrue(try trusted(allowed, host: "pbs.twimg.com"))
        XCTAssertFalse(try trusted(outside, host: "example.com"))
    }
}
#endif
