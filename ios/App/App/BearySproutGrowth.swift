import Foundation

struct SproutGrowth: Equatable {
    static let milestones = [1, 7, 14, 30, 45, 60, 75, 90, 100]
    let heightDay: Int
    let energy: Double
    var stage: Int { Self.milestones.last { $0 <= heightDay } ?? 0 }

    init(_ days: [Int], today: Int) {
        let ordered = Set(days.filter { $0 <= today }).sorted()
        heightDay = min(100, ordered.count)
        var level = 0.0
        var previous: Int?
        var increment = 0.0
        var remaining = 0
        for day in ordered {
            defer { previous = day }
            guard let last = previous else { continue }
            let gap = day - last - 1
            if gap > 0 {
                let retained = Self.retention(gap)
                remaining = gap >= 14 ? 0 : min(7, max(min(gap, 2), (gap + 1) / 2))
                increment = level * (1 - retained) / Double(max(1, remaining))
                level *= retained
            }
            if remaining > 0 {
                level += increment
                remaining -= 1
            } else if gap < 14 {
                level = min(1, level + 1.0 / 13)
            }
        }
        energy = min(1, level * Self.retention(today - (previous ?? today) - 1))
    }

    private static func retention(_ gap: Int) -> Double {
        switch gap {
        case ...0: return 1
        case 1: return 0.95
        case 2: return 0.85
        case 3...7: return 0.70 - Double(gap - 3) * 0.075
        default: return max(0, Double(14 - gap) * 0.4 / 7)
        }
    }
}

struct SproutMemory: Codable, Equatable {
    var turns: [Int: Int] = [:]
    private(set) var pending: Int?
    private var seen = 0

    mutating func observe(_ count: Int, published: Bool) {
        turns = turns.filter { $0.key <= count }
        if let pending, pending > count { self.pending = nil }
        let stage = SproutGrowth.milestones.last { $0 <= count } ?? 0
        if stage > seen && stage != pending {
            if published && count == stage {
                pending = stage
            } else {
                pending = nil
                seen = stage
            }
        }
    }

    mutating func read() {
        seen = max(seen, pending ?? 0)
        pending = nil
    }

    mutating func bend(after day: Int, direction: Int) {
        guard (1..<100).contains(day) else { return }
        turns[day] = direction.signum()
    }

    func offset(_ day: Int) -> Double {
        guard day > 0 else { return 0 }
        var x = 0.0
        var velocity = 0.0
        for step in 0..<min(day, 100) {
            if let direction = turns[step] { velocity = Double(direction) * 5 }
            x = max(-64, min(64, x + velocity))
            velocity *= 0.92
        }
        return x
    }
}

enum SproutGate {
    static func accepts(_ id: String?, eligible: String?, epoch: Int?, currentEpoch: Int,
                        session: Int?, currentSession: Int, currentWrite: Bool) -> Bool {
        guard let id, !id.isEmpty else { return false }
        return currentWrite && id == eligible && epoch == currentEpoch && session == currentSession
    }
}
