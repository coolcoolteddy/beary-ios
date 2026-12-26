/// Membership is the source of truth. The insertion rank preserves tap order
/// for limited actions (pin), independently of sorting or row reuse.
struct BearyBatchSelection {
    private var ranks: [String: Int] = [:]
    private var next = 0
    var count: Int { ranks.count }
    var isEmpty: Bool { ranks.isEmpty }
    var ids: [String] { ranks.sorted { $0.value < $1.value }.map { $0.key } }
    func contains(_ id: String) -> Bool { ranks[id] != nil }
    mutating func insert(_ id: String) {
        guard !id.isEmpty, ranks[id] == nil else { return }
        ranks[id] = next
        next += 1
    }
    mutating func remove(_ id: String) { ranks[id] = nil }
    mutating func removeAll() { self = Self() }
    mutating func retain(_ available: Set<String>) {
        for id in ranks.keys where !available.contains(id) { ranks[id] = nil }
    }
    func covers(_ available: Set<String>) -> Bool {
        !available.isEmpty && count == available.count && available.allSatisfy(contains)
    }
    mutating func toggleAll(_ ids: [String]) {
        let all = Set(ids).subtracting([""])
        retain(all)
        let clear = covers(all)
        removeAll()
        if !clear { for id in ids { insert(id) } }
    }
}
