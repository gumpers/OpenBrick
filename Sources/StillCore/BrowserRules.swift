import Foundation

/// WebKit request blocking. No injected screenshot capture, page upload or post-render classifier.
public enum BrowserRules {
    public static func batches(pack: ListPack, policy: Policy, at date: Date = Date(), batchSize: Int = 30000, hideMedia: Bool = false) throws -> [String] {
        let datasetPolicy = PolicySnapshot(policy: policy, date: date)
        var domains = Set<String>()
        for category in datasetPolicy.categories { domains.formUnion(pack.lists[category.rawValue] ?? []) }
        if datasetPolicy.paused { domains.removeAll() }
        let allows = policy.exceptions.filter { $0.action == .allow && $0.expiresAt.map({ $0 > date }) != false }
        let blocks = policy.exceptions.filter { $0.action == .block && $0.expiresAt.map({ $0 > date }) != false }
        // Rules execute in order. Broad allows are followed by explicit blocks to preserve precedence.
        let tail: [[String: Any]] = allows.map { entry($0.host, subdomains: $0.includesSubdomains, action: "ignore-previous-rules") } + (datasetPolicy.paused ? [] : blocks.map { entry($0.host, subdomains: $0.includesSubdomains, action: "block") })
        let hosts = domains.sorted(); let width = max(1, min(batchSize, 30000))
        var result: [String] = []
        for offset in stride(from: 0, to: max(hosts.count, 1), by: width) {
            var rules: [[String: Any]] = hosts.dropFirst(offset).prefix(width).map { entry($0, subdomains: true, action: "block") }
            rules += tail
            // Optional blanket pre-request media suppression, not selective AI or universal image filtering.
            if hideMedia { rules.append(["trigger": ["url-filter": ".*", "resource-type": ["image", "media"]], "action": ["type": "block"]]) }
            if rules.isEmpty { rules.append(["trigger": ["url-filter": "^https://never-match.invalid/"], "action": ["type": "block"]]) }
            result.append(String(decoding: try JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys]), as: UTF8.self))
        }
        return result
    }
    private static func entry(_ host: String, subdomains: Bool, action: String) -> [String: Any] {
        let escaped = host.replacingOccurrences(of: ".", with: "\\.")
        let pattern = "^https?://" + (subdomains ? "([a-z0-9-]+\\.)*" : "") + escaped + "[:/]"
        return ["trigger": ["url-filter": pattern, "url-filter-is-case-sensitive": false], "action": ["type": action]]
    }
    private struct PolicySnapshot {
        let categories: Set<Category>; let paused: Bool
        init(policy: Policy, date: Date) {
            paused = policy.recoveryUntil.map { $0 > date && $0.timeIntervalSince(date) <= 900 } ?? false
            categories = policy.blockedCategories.union(policy.schedule.active(at: date) ? policy.schedule.categories : [])
        }
    }
}
