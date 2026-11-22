// Copyright 2024-2026 Apple Inc. and the Swift Homomorphic Encryption project authors
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation
import PrivacyPass

actor PrivacyPassState {
    var issuerRequestURI = URL(string: "/issue")!
    var allowList: Set<String>
    let issuer: PrivacyPass.Issuer
    /// map from truncated key id to verifier
    var verifiers: [UInt8: PrivacyPass.Verifier<InMemoryNonceStore>]

    init() throws {
        let issuer = try PrivacyPass.Issuer(privateKey: Self.issuerPrivateKey())
        self.allowList = []
        self.issuer = issuer
        self.verifiers = [
            issuer.truncatedTokenKeyId: PrivacyPass.Verifier(
                publicKey: issuer.publicKey,
                nonceStore: InMemoryNonceStore()),
        ]
    }

    /// Still: a deployment gives the issuer a durable key, so tokens issued before a restart or by
    /// the standby machine stay valid. `PIR_ISSUER_PRIVATE_KEY_FILE` names a PEM file (a deployment
    /// secret mounted as a file). With `PIR_REQUIRE_ISSUER_KEY=1` the service refuses to start without
    /// it; otherwise, for local development, it falls back to a new key on every start, as upstream.
    static func issuerPrivateKey(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> PrivacyPass.PrivateKey {
        if let path = environment["PIR_ISSUER_PRIVATE_KEY_FILE"], !path.isEmpty {
            let pem = try String(contentsOfFile: path, encoding: .utf8)
            return try PrivacyPass.PrivateKey(pemRepresentation: pem)
        }
        if environment["PIR_REQUIRE_ISSUER_KEY"] == "1" {
            throw NSError(domain: "Still.PIRConfiguration", code: 2, userInfo: [NSLocalizedDescriptionKey: "PIR_REQUIRE_ISSUER_KEY=1 but PIR_ISSUER_PRIVATE_KEY_FILE is not set"])
        }
        return try PrivacyPass.PrivateKey()
    }

    func setIssuerRequestURI(_ value: String?) throws {
        guard let value else { issuerRequestURI = URL(string: "/issue")!; return }
        guard let url = URL(string: value), ["http", "https"].contains(url.scheme ?? ""),
              let host = url.host, !host.isEmpty, url.path == "/issue",
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw NSError(domain: "Still.PIRConfiguration", code: 1, userInfo: [NSLocalizedDescriptionKey: "issuerRequestUri must be an absolute HTTP(S) URL ending in /issue, without credentials or query"])
        }
        issuerRequestURI = url
    }

    func authenticate(userToken: String) -> Bool {
        allowList.contains(userToken)
    }

    func add(token: String) {
        allowList.insert(token)
    }

    func update(allowList: Set<String>) {
        self.allowList = allowList
    }
}
