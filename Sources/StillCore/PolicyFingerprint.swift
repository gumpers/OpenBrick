import Foundation

public enum PolicyFingerprint {
    /// Stable across process hash seeds and Set iteration order. Contains preferences, never requests.
    public static func value(_ policy: Policy) throws -> String {
        let rules: [[String: Any]] = policy.exceptions.sorted { a,b in
            [a.host, a.action.rawValue, String(a.includesSubdomains), String(a.expiresAt?.timeIntervalSince1970 ?? -1)].lexicographicallyPrecedes([b.host, b.action.rawValue, String(b.includesSubdomains), String(b.expiresAt?.timeIntervalSince1970 ?? -1)])
        }.map { rule in
            ["host": rule.host, "action": rule.action.rawValue, "subdomains": rule.includesSubdomains, "expiresAt": rule.expiresAt.map { $0.timeIntervalSince1970 } as Any? ?? NSNull()]
        }
        // A disabled schedule enforces nothing, so its defaults (including the device time zone)
        // must not make the worldwide bundled dataset mismatch a new user's policy.
        let schedule: [String: Any] = !policy.schedule.enabled ? ["enabled": false] : ["enabled": true, "weekdays": policy.schedule.weekdays.sorted(), "start": policy.schedule.startMinute, "end": policy.schedule.endMinute, "zone": policy.schedule.timeZoneID, "categories": policy.schedule.categories.map(\.rawValue).sorted()]
        let value: [String: Any] = ["categories": policy.blockedCategories.map(\.rawValue).sorted(), "unknown": policy.unknownMode.rawValue, "rules": rules, "schedule": schedule, "recoveryUntil": policy.recoveryUntil.map { $0.timeIntervalSince1970 } as Any? ?? NSNull()]
        return ListStore.digest(try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]))
    }
}
