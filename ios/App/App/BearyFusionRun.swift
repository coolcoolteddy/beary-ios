import Foundation

/// Transient UTF-16 ranges in the real document. Never synthesize text from a motif.
struct BearyFusionRun: Equatable {
    var range: NSRange
    let kind: Motif
    var count = 1
    var pair: Int?
    var slice = 0

    static let kinds: [Motif] = [
        .rose, .heart, .pizza, .snow, .letter, .tulip, .berry, .balloon,
        .sunflower, .cloud, .gift, .candle, .moon, .star, .sun, .rain,
        .cake, .cherry, .coffee, .firework, .broken, .sprig, .clover, .dango
    ]
    private static let pairs: [(Motif, Motif)] = [
        (.sun, .cloud), (.cloud, .sun), (.moon, .star), (.star, .moon),
        (.cloud, .rain), (.rain, .cloud), (.letter, .heart), (.heart, .letter)
    ]
    private static let lookup: [Character: Motif] = {
        var table: [Character: Motif] = [:]
        for kind in kinds {
            table[Character(kind.rawValue)] = kind
            let base = kind.rawValue.replacingOccurrences(of: "\u{FE0F}", with: "")
            for c in [Character(base), Character(base + "\u{FE0F}")] where kind.matches(c) {
                table[c] = kind
            }
        }
        return table
    }()

    var duration: Double { pair.map { [0.76, 0.84, 0.80, 0.80][$0 / 2] } ?? kind.duration }

    static func units(_ text: String, preserving groups: [Self] = []) -> [Self] {
        var result = [Self]()
        var index = 0, ordinal = 0, g = 0
        for c in text {
            let length = c.utf16.count
            defer { index += length }
            if let last = result.last, index < NSMaxRange(last.range) { continue }
            while g < groups.count, groups[g].range.location < index { g += 1 }
            guard let kind = lookup[c] else { ordinal = 0; continue }
            if g < groups.count, groups[g].range.location == index, groups[g].kind == kind {
                let group = groups[g]
                result.append(group)
                ordinal = group.pair == nil ? group.count : 0
                continue
            }
            if result.last?.kind != kind { ordinal = 0 }
            result.append(Self(range: NSRange(location: index, length: length),
                               kind: kind, slice: ordinal % kind.limit))
            ordinal += 1
        }
        return result
    }

    /// A locked pair cannot participate again. A same-kind group can grow on its right.
    static func resolved(_ runs: [Self]) -> [Self] {
        var output = [Self]()
        for item in runs {
            if var left = output.last, NSMaxRange(left.range) == item.range.location,
               left.pair == nil, item.count == 1, left.count < left.kind.limit {
                if left.count == 1, let code = pairs.firstIndex(where: {
                    $0.0 == left.kind && $0.1 == item.kind
                }) {
                    left.pair = code
                } else if left.kind != item.kind {
                    output.append(item)
                    continue
                }
                left.count += 1
                left.slice = 0
                left.range.length += item.range.length
                output[output.count - 1] = left
            } else {
                output.append(item)
            }
        }
        return output
    }

    static func settled(_ runs: [Self], before caret: Int) -> [Self] {
        guard let end = runs.lastIndex(where: { NSMaxRange($0.range) == caret }),
              runs[end].count == 1 else { return runs }
        var first = end
        while first > 0, NSMaxRange(runs[first - 1].range) == runs[first].range.location,
              runs[first - 1].pair == nil {
            first -= 1
            if runs[first].count > 1 { break }
        }
        var result = runs
        result.replaceSubrange(first...end, with: resolved(Array(runs[first...end])))
        return result
    }

    /// NSTextStorage supplies the new range. Retain only groups outside the edit.
    static func afterEdit(_ runs: [Self], range: NSRange, delta: Int) -> [Self] {
        let oldEnd = NSMaxRange(range) - delta
        return runs.compactMap { item in
            guard item.count > 1 else { return nil }
            if NSMaxRange(item.range) <= range.location { return item }
            guard item.range.location >= oldEnd else { return nil }
            var shifted = item
            shifted.range.location += delta
            return shifted
        }
    }

    /// Validate all cached and clipboard boundaries against actual graphemes, including
    /// an adjacent joiner or selector that became part of the preceding character.
    static func validated(_ ranges: [NSRange], in text: String) -> [Self] {
        let body = text as NSString
        var end = 0
        var groups = [Self]()
        for range in ranges {
            guard range.location >= end, range.location <= body.length,
                  (2...32).contains(range.length), range.length <= body.length - range.location,
                  body.rangeOfComposedCharacterSequences(for: range) == range else { continue }
            let fragment = body.substring(with: range)
            let parsed = resolved(units(fragment))
            guard parsed.count == 1, var group = parsed.first,
                  group.count > 1, group.range == NSRange(location: 0, length: range.length) else { continue }
            group.range = range
            groups.append(group)
            end = NSMaxRange(range)
        }
        return groups
    }

    static func expanded(_ selection: NSRange, in runs: [Self]) -> NSRange {
        guard selection.location != NSNotFound else { return selection }
        var result = selection
        for run in runs where run.count > 1 {
            if selection.length == 0 {
                if selection.location > run.range.location && selection.location < NSMaxRange(run.range) {
                    return NSRange(location: NSMaxRange(run.range), length: 0)
                }
            } else if NSIntersectionRange(selection, run.range).length > 0 {
                result = NSUnionRange(result, run.range)
            }
        }
        return result
    }
}
