import Foundation

/// Derived interpretation only: Entry.tags keeps its original strings.
enum BearyTagPath {
    static let maximumLength = 20
    static func key(_ raw: String) -> String { raw.lowercased() }

    private static func validSegment(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { c in
            c != "#" && c != "@" && c != "/" && c != "／" && c != "\u{FFFC}" && !c.isWhitespace
                && !c.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                && (c == "_" || c == "-" || String(c).rangeOfCharacter(from: .punctuationCharacters) == nil)
        }
    }

    static func components(_ raw: String) -> (parent: String, child: String)? {
        guard raw.count <= maximumLength else { return nil }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, validSegment(parts[0]), validSegment(parts[1]) else { return nil }
        return (parts[0], parts[1])
    }

    static func acceptsNew(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= maximumLength else { return false }
        return raw.contains("/") || raw.contains("／") ? components(raw) != nil : true
    }

    static func acceptsParent(_ name: String) -> Bool {
        validSegment(name) && name.count + 2 <= maximumLength
    }

    static func childPath(parent: String, input: String) -> String? {
        let child = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = parent + "/" + child
        return components(path) == nil ? nil : path
    }

    /// Suggest only the entire committed run, never the prefix before a moved caret.
    static func creationQuery(body: String, selection: NSRange, marked: Bool, authoritative: Bool,
                              known: [String], selected: [String]) -> String? {
        guard authoritative, !marked, let query = editingQuery(body: body, selection: selection),
              acceptsNew(query.text), let range = Range(query.range, in: body) else { return nil }
        if range.upperBound < body.endIndex {
            let next = body[range.upperBound]
            guard next.isWhitespace || (next != "/" && next != "／" && next != "_" && next != "-"
                && String(next).rangeOfCharacter(from: .punctuationCharacters) != nil) else { return nil }
        }
        let candidate = key(query.text)
        guard !known.contains(where: { key($0) == candidate }),
              !selected.contains(where: { key($0) == candidate }) else { return nil }
        return query.text
    }

    /// A staged key must not prove its own prior existence at confirmation.
    static func permitsCreation(existing: Set<String>, pending: Set<String>, limit: Int) -> Bool {
        pending.isSubset(of: existing) || (existing.count < limit && existing.union(pending).count <= limit)
    }

    /// Picker-local membership only. No enumeration or display API for private tags.
    struct CreationQuota {
        private var keys: Set<String>

        init(initialKeys: Set<String>) {
            keys = initialKeys
        }

        mutating func include(_ tags: [String], trim: Bool) {
            for tag in tags {
                let name = trim ? tag.trimmingCharacters(in: .whitespacesAndNewlines) : tag
                if !name.isEmpty { keys.insert(BearyTagPath.key(name)) }
            }
        }

        enum Decision: Equatable { case allowed, incomplete, overLimit }

        func decision(_ pending: Set<String>, serverKeys: Set<String>, sourceReady: Bool, limit: Int) -> Decision {
            if pending.allSatisfy({ keys.contains($0) || serverKeys.contains($0) }) { return .allowed }
            guard sourceReady else { return .incomplete }
            guard keys.count < limit else { return .overLimit }
            return BearyTagPath.permitsCreation(existing: keys.union(serverKeys), pending: pending,
                                                limit: limit) ? .allowed : .overLimit
        }
    }

    static func matches(_ raw: String, query: String, includeDescendants: Bool) -> Bool {
        if key(raw) == key(query) { return true }
        guard includeDescendants, !query.contains("/"), !query.contains("／"),
              let path = components(raw) else { return false }
        return key(path.parent) == key(query)
    }

    static func matchesBranch(_ raw: String, query: String) -> Bool {
        matches(raw, query: query, includeDescendants: true)
    }

    static func searchQuery(_ query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        let raw = String(trimmed.dropFirst())
        guard !raw.isEmpty, raw.count <= maximumLength, !raw.contains("#"),
              !raw.contains("\n"), !raw.contains("\r") else { return nil }
        return raw
    }

    struct Group {
        let name: String
        let directCount: Int
        let aggregateCount: Int
        let children: [(name: String, count: Int)]
    }

    /// Input contains admitted entries. Sets prevent parent+children in a
    /// single diary counting more than once. No virtual parent is persisted.
    static func groups(_ entries: [(id: String, tags: [String])]) -> [Group] {
        var names = [String: String]()
        var direct = [String: Set<String>]()
        var aggregate = [String: Set<String>]()
        var children = [String: Set<String>]()
        for entry in entries where !entry.id.isEmpty {
            for raw in entry.tags where !raw.isEmpty {
                let childKey = key(raw)
                names[childKey] = names[childKey] ?? raw
                direct[childKey, default: []].insert(entry.id)
                if let path = components(raw) {
                    let parentKey = key(path.parent)
                    names[parentKey] = names[parentKey] ?? path.parent
                    aggregate[parentKey, default: []].insert(entry.id)
                    children[parentKey, default: []].insert(childKey)
                } else {
                    aggregate[childKey, default: []].insert(entry.id)
                }
            }
        }
        return aggregate.map { pair in
            let root = pair.key
            let descendants = (children[root] ?? []).compactMap { child -> (name: String, count: Int)? in
                guard let name = names[child] else { return nil }
                return (name, direct[child]?.count ?? 0)
            }.sorted { lhs, rhs in
                lhs.count != rhs.count ? lhs.count > rhs.count : lhs.name < rhs.name
            }
            return Group(name: names[root] ?? root, directCount: direct[root]?.count ?? 0,
                         aggregateCount: pair.value.count, children: descendants)
        }.sorted { lhs, rhs in
            lhs.aggregateCount != rhs.aggregateCount
                ? lhs.aggregateCount > rhs.aggregateCount : lhs.name < rhs.name
        }
    }

    /// UITextView uses UTF-16; scan whole graphemes instead of surrogate units.
    static func editingQuery(body: String, selection: NSRange) -> (range: NSRange, text: String)? {
        guard selection.length == 0, let selected = Range(selection, in: body),
              selected.lowerBound != body.startIndex else { return nil }
        let cursor = selected.lowerBound
        var start = cursor
        var count = 0
        while start > body.startIndex, count <= maximumLength {
            let prior = body.index(before: start)
            let c = body[prior]
            if c == "#" {
                if prior > body.startIndex && !body[body.index(before: prior)].isWhitespace { return nil }
                return (NSRange(prior..<cursor, in: body), String(body[start..<cursor]))
            }
            if c.isWhitespace || c == "\u{FFFC}" || c == "@"
                || (c != "/" && c != "_" && c != "-" && String(c).rangeOfCharacter(from: .punctuationCharacters) != nil) {
                return nil
            }
            count += 1
            start = prior
        }
        return nil
    }

    /// Keep known longest match, except a prefix immediately before a slash
    /// is not a token. This rejects partial/third-level paths.
    static func tokenRanges(body: String, candidates: [String]) -> [(name: String, range: NSRange)] {
        guard !candidates.isEmpty else { return [] }
        var ordered: [String] = []
        let ns = body as NSString
        var result: [(name: String, range: NSRange)] = []
        var matchedEnd = body.startIndex
        for index in body.indices where body[index] == "#" {
            guard index >= matchedEnd,
                  index == body.startIndex || body[body.index(before: index)].isWhitespace else { continue }
            // Only order candidates for a real token start. The order lives
            // for this scan alone, including ties between known and selected.
            if ordered.isEmpty {
                ordered = candidates.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
                guard !ordered.isEmpty else { return [] }
            }
            let start = body.index(after: index)
            let location = NSRange(index..<start, in: body).location
            var runEnd = start
            while runEnd < body.endIndex {
                let c = body[runEnd]
                if c.isWhitespace || c == "\u{FFFC}" || c == "@" || c == "#"
                    || (c != "/" && c != "／" && c != "_" && c != "-"
                        && String(c).rangeOfCharacter(from: .punctuationCharacters) != nil) { break }
                runEnd = body.index(after: runEnd)
            }
            let run = body[start..<runEnd]
            let pathRun = run.contains("/") || run.contains("／")
            for name in ordered {
                let length = (name as NSString).length
                let candidate = NSRange(location: location + 1, length: length)
                guard candidate.location + candidate.length <= ns.length,
                      let range = Range(candidate, in: body),
                      key(String(body[range])) == key(name) else { continue }
                let pathName = name.contains("/") || name.contains("／")
                if pathRun || pathName {
                    // Never bind a prefix of a partially typed child or a
                    // multi-slash token. Exact malformed legacy literals
                    // (including a space) may still match their full raw value.
                    if range.upperBound != runEnd {
                        guard pathName, components(name) == nil, range.upperBound > runEnd,
                              range.upperBound == body.endIndex || body[range.upperBound].isWhitespace
                        else { continue }
                    }
                }
                if range.upperBound != body.endIndex {
                    let next = body[range.upperBound]
                    if next == "/" || next == "／" { continue }
                }
                result.append((name, NSRange(location: location, length: length + 1)))
                matchedEnd = range.upperBound
                break
            }
        }
        return result
    }
}
