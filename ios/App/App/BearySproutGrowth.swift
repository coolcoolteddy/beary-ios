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
                remaining = gap >= 14 ? 0 : Self.recovery(gap)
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

    private static func recovery(_ gap: Int) -> Int {
        switch gap {
        case 1: return 1
        case 2...3: return 2
        case 4...7: return 3
        default: return min(7, (gap + 1) / 2)
        }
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

// A fresh identity on each visible change also fences A -> B -> A callbacks.
final class SproutPresentation {
    let growth: SproutGrowth

    init(_ growth: SproutGrowth) { self.growth = growth }

    func replacing(with next: SproutGrowth) -> SproutPresentation {
        growth == next ? self : SproutPresentation(next)
    }

    func bendDay(for opened: SproutPresentation, now: Date, deadline: Date) -> Int? {
        guard self === opened, now < deadline, (1..<100).contains(growth.heightDay) else { return nil }
        return growth.heightDay
    }
}

struct SproutMemory: Codable, Equatable {
    var turns: [Int: Int] = [:]
    private(set) var pending: Int?
    private var seen = 0
    private var proof: Data?

    mutating func observe(_ count: Int, published: Bool, proof newProof: Data? = nil) {
        if pending != nil && proof != newProof {
            // A replacement day, even at the same count, cannot inherit a badge.
            read()
        }
        turns = turns.filter { $0.key <= count }
        if let pending, pending > count { read() }
        let stage = SproutGrowth.milestones.last { $0 <= count } ?? 0
        if stage > seen && stage != pending {
            if published && count == stage {
                proof = newProof
                pending = stage
            } else {
                proof = nil
                pending = nil
                seen = stage
            }
        }
    }

    mutating func read() {
        proof = nil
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

struct SproutAuthority: Equatable {
    let owner: Int
    let generation: UInt64
    let epoch: Int
    let session: Int
}

struct SproutCommits<Ticket: Equatable> {
    struct Event {
        let authority: SproutAuthority
        let ticket: Ticket
        let revision: Int
        let timestamp: Int
    }
    private var events: [String: Event] = [:]

    mutating func add(_ id: String, event: Event) {
        guard !id.isEmpty else { return }
        events = events.filter { $0.value.authority == event.authority && $0.value.ticket == event.ticket }
        events[id] = event
    }

    // Only a complete authorized projection can acknowledge a batch.
    // An older snapshot cannot consume a newer receipt.
    mutating func take(today: [String: Int], authority: SproutAuthority, ticket: Ticket,
                       revision: Int, now: Int) -> Bool {
        var matching = Set<String>()
        var consumed = [String]()
        for (id, event) in events {
            guard event.authority == authority, event.ticket == ticket,
                  event.revision <= revision, event.timestamp <= now else { continue }
            if today[id] == event.timestamp {
                matching.insert(id)
                consumed.append(id)
            } else if revision > event.revision {
                consumed.append(id)
            }
        }
        for id in consumed { events.removeValue(forKey: id) }
        return !today.isEmpty && matching.count == today.count
    }
}

enum SproutDay {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    static func ordinal(_ date: Date, in calendar: Calendar) -> Int? {
        // Preserve the review calendar's civil day even when UTC is still yesterday.
        var civil = calendar.dateComponents([.era, .year, .month, .day], from: date)
        civil.hour = 12
        guard let noon = utc.date(from: civil) else { return nil }
        return utc.ordinality(of: .day, in: .era, for: noon)
    }

    static func feedback(current: Bool, attached: Bool, active: Bool, reduced: Bool) -> (show: Bool, animate: Bool) {
        let show = current && attached && active
        return (show, show && !reduced)
    }
}
