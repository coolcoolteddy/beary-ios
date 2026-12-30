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

/// Presentation only. No entries or action targets survive here.
/// Keep section/row cardinality unchanged for the source table. Duplicate
/// appearances of a picked ID occupy zero-height slots at the very end.
struct BearyPaperOrder {
    static func allowsTurn(motion: Bool, reduceMotion: Bool, voiceOver: Bool) -> Bool {
        motion && !reduceMotion && !voiceOver
    }

    mutating func finishTurn(from: String, to: String, ended: Bool, allowed: Bool,
                             progress: Double, velocity: Double) -> Bool {
        guard allowed, ended, !folded, focus == from,
              let a = shown.firstIndex(of: from), let b = shown.firstIndex(of: to),
              abs(a - b) == 1,
              progress > 0.46 || (progress > 0.12 && velocity > 520) else { return false }
        focus = to
        return true
    }

    private(set) var slots = [Int?]()
    private(set) var shown = [String]()
    var focus: String?
    var folded = false

    mutating func publish(_ source: [String], _ ordered: [String]) {
        let old = shown
        let rank = focus.flatMap { old.firstIndex(of: $0) } ?? 0
        let selected = Set(ordered)
        var first = [String: Int]()
        var rest = [Int]()
        for (index, id) in source.enumerated() {
            if selected.contains(id) {
                if first[id] == nil { first[id] = index }
            } else {
                rest.append(index)
            }
        }
        shown = ordered.filter { first[$0] != nil }
        if shown.isEmpty {
            folded = false
            focus = nil
        } else if !folded, shown.count == old.count + 1, let last = shown.last, !old.contains(last) {
            focus = last
        } else if focus.map({ first[$0] == nil }) ?? true {
            focus = shown[min(rank, shown.count - 1)]
        }
        let faces = folded ? Array(shown.suffix(1)) : shown
        slots = (faces.compactMap { first[$0] } + rest).map { Optional($0) }
        slots.append(contentsOf: repeatElement(nil, count: source.count - slots.count))
    }
}
