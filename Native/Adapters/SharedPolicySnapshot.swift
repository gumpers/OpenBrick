import Foundation
import StillCore

/// Read-only input for an extension. This never creates a container or registers an App Group.
struct SharedPolicySnapshot {
    let engine: PolicyEngine
    let policy: Policy

    static func load(bundle: Bundle = .main, directory suppliedDirectory: URL? = nil) throws -> SharedPolicySnapshot {
        let bundled = try ListStore.bundled()
        guard let directory = suppliedDirectory ?? configuredDirectory(bundle: bundle) else {
            return SharedPolicySnapshot(engine: PolicyEngine(index: bundled.index), policy: Policy())
        }
        let policyURL = directory.appendingPathComponent("preferences.json")
        let policy = try readPolicy(policyURL)
        let packURL = directory.appendingPathComponent("pack.json")
        let pack: ListPack
        if let saved = try? ListStore.load(from: packURL),
           (try? ListStore.validateReplacement(saved, current: bundled)) != nil {
            pack = saved
        } else {
            pack = bundled
        }
        return SharedPolicySnapshot(engine: PolicyEngine(index: pack.index), policy: policy)
    }

    /// Missing entitlement, absent identifier or inaccessible container all return nil.
    static func configuredDirectory(bundle: Bundle = .main) -> URL? {
        guard let identifier = bundle.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String,
              !identifier.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    static func readPolicy(_ url: URL) throws -> Policy {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 131_072 else { throw AdapterInputError.invalidPolicy }
        let data = try Data(contentsOf: url)
        guard data.count <= 131_072 else { throw AdapterInputError.invalidPolicy }
        let policy = try JSONDecoder().decode(Policy.self, from: data)
        guard policy.exceptions.count <= 512,
              (0..<1440).contains(policy.schedule.startMinute),
              (0..<1440).contains(policy.schedule.endMinute),
              policy.schedule.weekdays.allSatisfy({ (1...7).contains($0) }),
              TimeZone(identifier: policy.schedule.timeZoneID) != nil,
              policy.exceptions.allSatisfy({ (try? Domain.normalize($0.host)) == $0.host }) else {
            throw AdapterInputError.invalidPolicy
        }
        return policy
    }
}

enum AdapterInputError: Error {
    case invalidPolicy
    case missingArtifact
    case invalidArtifact
    case invalidSignature
    case missingPIRConfiguration
}
