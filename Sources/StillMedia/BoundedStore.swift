/// An insertion-ordered map with a hard entry cap and an optional byte budget.
///
/// Recency follows writes only: `set` moves a key to the newest end and
/// `peek` does not reorder. That matches the Python's `OrderedDict` use
/// (`move_to_end` on write, plain `.get` on read). When either limit is
/// exceeded the oldest entries are evicted first.
public struct BoundedStore<Key: Hashable, Value> {
    fileprivate struct Node {
        var key: Key
        var value: Value
        var cost: Int
        var older: Int
        var newer: Int
    }

    public let maxEntries: Int
    public let maxTotalCost: Int?

    private var nodes: [Node?] = []
    private var free: [Int] = []
    private var index: [Key: Int] = [:]
    private var oldest = -1
    private var newest = -1
    public private(set) var totalCost = 0

    public init(maxEntries: Int, maxTotalCost: Int? = nil) {
        precondition(maxEntries > 0, "maxEntries must be positive")
        self.maxEntries = maxEntries
        self.maxTotalCost = maxTotalCost
    }

    public var count: Int { index.count }
    public var isEmpty: Bool { index.isEmpty }

    public func peek(_ key: Key) -> Value? {
        guard let i = index[key] else { return nil }
        return nodes[i]?.value
    }

    public func contains(_ key: Key) -> Bool { index[key] != nil }

    /// Insert or replace, making `key` the newest entry. An entry whose cost
    /// alone exceeds the byte budget is not stored (and evicts nothing).
    @discardableResult
    public mutating func set(_ key: Key, _ value: Value, cost: Int = 0) -> Bool {
        if let maxTotalCost, cost > maxTotalCost {
            removeValue(forKey: key)
            return false
        }
        if let i = index[key] {
            totalCost += cost - nodes[i]!.cost
            nodes[i]!.value = value
            nodes[i]!.cost = cost
            unlink(i)
            linkNewest(i)
        } else {
            let node = Node(key: key, value: value, cost: cost, older: -1, newer: -1)
            let i: Int
            if let reused = free.popLast() {
                nodes[reused] = node
                i = reused
            } else {
                nodes.append(node)
                i = nodes.count - 1
            }
            index[key] = i
            totalCost += cost
            linkNewest(i)
        }
        evict()
        return true
    }

    @discardableResult
    public mutating func removeValue(forKey key: Key) -> Value? {
        guard let i = index.removeValue(forKey: key) else { return nil }
        unlink(i)
        let node = nodes[i]!
        nodes[i] = nil
        free.append(i)
        totalCost -= node.cost
        return node.value
    }

    public mutating func removeAll() {
        nodes.removeAll()
        free.removeAll()
        index.removeAll()
        oldest = -1
        newest = -1
        totalCost = 0
    }

    /// Keys from oldest to newest (tests and diagnostics).
    public var keysOldestFirst: [Key] {
        var out: [Key] = []
        var i = oldest
        while i >= 0, let node = nodes[i] {
            out.append(node.key)
            i = node.newer
        }
        return out
    }

    private mutating func evict() {
        while index.count > maxEntries || (maxTotalCost.map { totalCost > $0 } ?? false) {
            guard oldest >= 0, let key = nodes[oldest]?.key else { return }
            removeValue(forKey: key)
        }
    }

    private mutating func unlink(_ i: Int) {
        let older = nodes[i]!.older
        let newer = nodes[i]!.newer
        if older >= 0 { nodes[older]!.newer = newer } else { oldest = newer }
        if newer >= 0 { nodes[newer]!.older = older } else { newest = older }
        nodes[i]!.older = -1
        nodes[i]!.newer = -1
    }

    private mutating func linkNewest(_ i: Int) {
        nodes[i]!.older = newest
        nodes[i]!.newer = -1
        if newest >= 0 { nodes[newest]!.newer = i }
        newest = i
        if oldest < 0 { oldest = i }
    }
}

extension BoundedStore: Sendable where Key: Sendable, Value: Sendable {}
extension BoundedStore.Node: Sendable where Key: Sendable, Value: Sendable {}
