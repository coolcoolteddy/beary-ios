import Foundation

/// 搜索摘要：优先显示命中词附近的句子，而不是正文开头。
///
/// 服务端未下发 `snippet` 时客户端就地算（全文已在搜索回包里，不多发请求）；
/// 服务端下发后（见后端备 diff）优先用服务端字段，本函数只作回退。
/// 纯逻辑、无 UIKit，可进 BearyCoreTests。
///
/// 记号口径：一切切片按“可见字”算——一个完整 `[mood:]/[gif:]` 记号算 1 字，
/// 切片只在可见单元边界上落刀，记号永不被切开（切口落在记号中间时整段记号
/// 不取，不留半截原文给 highlightedMoodText 渲染露出）。
enum BearySearchSnippet {

    /// 摘要上限（字符数；含首尾省略号）。
    static let maxLength = 120

    /// 命中词前后各留约 40 字作上下文；单句过长时不整句吞进窗口。
    private static let contextBeforeHit = 40

    /// limit/context 可调：引用搜索行传更短窗口，让命中段居中（5A）；
    /// 默认值即主搜索现行口径，调用方不传时行为不变。
    static func snippet(for text: String, query: String,
                        limit: Int = maxLength,
                        context: Int = contextBeforeHit) -> String {
        // 只对命中附近窗口算（2026-12-21 搜索卡死）：先在原文找命中，
        // 只切窗口折叠空白/分可见单元，不再逐行全文折叠+全文切片。
        // 窗口按可见字预算放大取（记号 raw 长、只算 1 可见字，留足
        // 余量），窗口边缘的半截记号离命中远超窗口预算、进不了摘要。
        let trimmedQuery = query.trimmed
        guard !trimmedQuery.isEmpty,
              let hitRange = firstHitRange(in: text, query: trimmedQuery) else {
            return prefixSnippet(text, maxLength: limit)
        }
        let window = windowSlice(of: text, around: hitRange, limit: limit, context: context)
        let collapsed = collapseWhitespace(window.text)
        guard !collapsed.isEmpty else { return "" }
        guard let collapsedHit = firstHitRange(in: collapsed, query: trimmedQuery) else {
            // 命中在原文靠分词定位、窗口折叠后仍找不到（极端空白形态）：
            // 退到窗口前缀，不回退全文处理。
            return prefixSnippet(window.text, maxLength: limit)
        }
        return windowSnippet(collapsed, hitRange: collapsedHit,
                             maxLength: limit, contextBeforeHit: context,
                             hasLeadingText: window.hasLeadingText,
                             hasTrailingText: window.hasTrailingText)
    }

    /// 命中附近的原文窗口：左取 context、右取 limit 个可见字的
    /// 放大预算（每可见字按 24 raw 字留记号余量），并报窗口外
    /// 是否还有正文（省略号口径与全文版一致）。
    private static func windowSlice(of text: String, around hitRange: Range<String.Index>,
                                    limit: Int, context: Int)
        -> (text: String, hasLeadingText: Bool, hasTrailingText: Bool) {
        let leftBudget = context * 24 + 64
        let rightBudget = limit * 24 + 64
        var start = text.index(hitRange.lowerBound, offsetBy: -leftBudget,
                               limitedBy: text.startIndex) ?? text.startIndex
        var end = text.index(hitRange.upperBound, offsetBy: rightBudget,
                             limitedBy: text.endIndex) ?? text.endIndex
        // 窗口边缘切在记号中间时向外扩到记号边界：正文大段空白
        // 折叠后窗口单元很少，半截记号也可能进摘要，不留半截原文。
        if start > text.startIndex {
            let lookback = text.index(start, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
            if let bracket = text[lookback..<start].lastIndex(of: "["),
               !text[bracket..<start].contains("]"),
               !text[bracket..<start].contains(where: { $0.isWhitespace }) {
                start = bracket
            }
        }
        if end < text.endIndex {
            let lookahead = text.index(end, offsetBy: 40, limitedBy: text.endIndex) ?? text.endIndex
            if let bracket = text[end..<lookahead].firstIndex(of: "]"),
               !text[end..<bracket].contains("["),
               !text[end..<bracket].contains(where: { $0.isWhitespace }) {
                end = text.index(after: bracket)
            }
        }
        return (String(text[start..<end]), start > text.startIndex, end < text.endIndex)
    }

    // MARK: - 内部

    private static func collapseWhitespace(_ text: String) -> String {
        let parts = text.components(separatedBy: CharacterSet.whitespacesAndNewlines).filter { !$0.isEmpty }
        return parts.joined(separator: " ")
    }

    /// 先整词找，找不到再按空白拆词、取最早命中的分词。
    private static func firstHitRange(in text: String, query: String) -> Range<String.Index>? {
        if let range = text.range(of: query, options: [.caseInsensitive]) {
            return characterBoundedHit(range, in: text)
        }
        // With no separator scalar, splitting would search this exact term again.
        // Use the same CharacterSet as components, including CRLF, NBSP and
        // whitespace scalars inside an extended grapheme cluster.
        let separators = CharacterSet.whitespacesAndNewlines
        guard query.unicodeScalars.contains(where: { separators.contains($0) }) else { return nil }
        var earliest: Range<String.Index>?
        for token in query.components(separatedBy: separators).filter({ !$0.isEmpty }) {
            guard let range = text.range(of: token, options: [.caseInsensitive]) else { continue }
            if let current = earliest {
                if range.lowerBound < current.lowerBound {
                    earliest = range
                }
            } else {
                earliest = range
            }
        }
        return earliest.flatMap { characterBoundedHit($0, in: text) }
    }

    /// Foundation matching may return a scalar inside an extended grapheme
    /// (e.g. a pasted combining mark or one person in a family emoji). The
    /// window/sentence helpers advance by Character and need real boundaries.
    /// Expand only such hits; keep ordinary matching and term priority intact.
    private static func characterBoundedHit(_ hit: Range<String.Index>, in text: String) -> Range<String.Index>? {
        if let start = hit.lowerBound.samePosition(in: text),
           let end = hit.upperBound.samePosition(in: text) {
            return start..<end
        }
        let composed = (text as NSString).rangeOfComposedCharacterSequences(for: NSRange(hit, in: text))
        // If Foundation and Swift disagree about a composed-character
        // boundary, use the existing safe no-hit fallback instead.
        guard let expanded = Range(composed, in: text),
              let start = expanded.lowerBound.samePosition(in: text),
              let end = expanded.upperBound.samePosition(in: text) else { return nil }
        return start..<end
    }

    /// 前缀摘要只切头部窗口（maxLength 可见字的放大预算）折叠/切片，
    /// 不全文处理；窗口外还有正文时补省略号。
    private static func prefixSnippet(_ text: String, maxLength: Int) -> String {
        let headEnd = text.index(text.startIndex, offsetBy: maxLength * 24 + 64,
                                 limitedBy: text.endIndex) ?? text.endIndex
        let hasMore = headEnd < text.endIndex
        var head = String(text[..<headEnd])
        if hasMore {
            // 头部窗口尾部可能切在记号中间：去掉半截，不露原文。
            head = BearyInlineToken.stripTrailingPartial(head)
        }
        let collapsed = collapseWhitespace(head)
        guard !collapsed.isEmpty else { return "" }
        let units = visibleUnits(in: collapsed)
        guard units.count > maxLength else {
            return hasMore ? collapsed + "…" : collapsed
        }
        return units.prefix(maxLength).map { String(collapsed[$0]) }.joined() + "…"
    }

    private static func windowSnippet(_ text: String, hitRange: Range<String.Index>,
                                      maxLength: Int, contextBeforeHit: Int,
                                      hasLeadingText: Bool = false,
                                      hasTrailingText: Bool = false) -> String {
        let units = visibleUnits(in: text)
        // 命中词所在的可见单元；命中词落在记号里时命中单元即该记号本身。
        let hitUnit = units.firstIndex(where: { $0.contains(hitRange.lowerBound) }) ?? 0
        // 起点：命中句的句首；该句在命中词前超过 40 字时只往前取 40 字，
        // 避免一整段长句把窗口撑满、命中词被挤出 120 字上限。
        // 长度按可见字算，落点只在单元边界上。
        var startUnit = unitIndex(at: sentenceStart(in: text, before: hitRange.lowerBound), in: units)
        if hitUnit - startUnit > contextBeforeHit {
            startUnit = hitUnit - contextBeforeHit
        }
        // 终点：命中句的句尾；句尾超出上限时在上限处截断（同上按可见字）。
        var endUnit = unitIndex(at: sentenceEnd(in: text, after: hitRange.upperBound), in: units)
        if endUnit - startUnit > maxLength {
            endUnit = startUnit + maxLength
        }
        var result = units[startUnit..<endUnit].map { String(text[$0]) }.joined()
        // 窗口外还有正文同样补省略号（窗口版与全文版口径一致）。
        if startUnit > 0 || hasLeadingText {
            result = "…" + result
        }
        if endUnit < units.count || hasTrailingText {
            result += "…"
        }
        return result
    }

    private static func isSentenceEnd(_ character: Character) -> Bool {
        return character == "。" || character == "！" || character == "？" || character == "!" || character == "?" || character == "；"
    }

    /// 可见单元：一个完整记号为一单元，其余每字（grapheme）一单元。
    /// 一切切片只在单元边界上落刀，记号永不被切开。
    private static func visibleUnits(in text: String) -> [Range<String.Index>] {
        let tokenRanges = BearyInlineToken.ranges(in: text)
        var units: [Range<String.Index>] = []
        var cursor = text.startIndex
        var tokenIdx = 0
        while cursor < text.endIndex {
            while tokenIdx < tokenRanges.count && tokenRanges[tokenIdx].upperBound <= cursor {
                tokenIdx += 1
            }
            if tokenIdx < tokenRanges.count && tokenRanges[tokenIdx].lowerBound == cursor {
                units.append(tokenRanges[tokenIdx])
                cursor = tokenRanges[tokenIdx].upperBound
                tokenIdx += 1
            } else {
                let next = text.index(after: cursor)
                units.append(cursor..<next)
                cursor = next
            }
        }
        return units
    }

    /// index 之前已完整的可见单元数（index 本身是单元边界时即其序号；
    /// 落在单元内部时退到该单元起点——不留半截记号）。
    private static func unitIndex(at index: String.Index, in units: [Range<String.Index>]) -> Int {
        for (i, unit) in units.enumerated() {
            if index <= unit.lowerBound { return i }
            if index < unit.upperBound { return i }
        }
        return units.count
    }

    /// 命中词之前最后一个句末标点之后的位置；没有则全文开头。
    private static func sentenceStart(in text: String, before index: String.Index) -> String.Index {
        var cursor = index
        while cursor > text.startIndex {
            let prev = text.index(before: cursor)
            if isSentenceEnd(text[prev]) {
                return cursor
            }
            cursor = prev
        }
        return text.startIndex
    }

    /// 命中词之后第一个句末标点之后的位置；没有则全文结尾。
    private static func sentenceEnd(in text: String, after index: String.Index) -> String.Index {
        var cursor = index
        while cursor < text.endIndex {
            let next = text.index(after: cursor)
            if isSentenceEnd(text[cursor]) {
                return next
            }
            cursor = next
        }
        return text.endIndex
    }
}


/// Process-wide FTS generation authority. A stale scene may cancel only the
/// lease it actually owns, never a replacement begun by another scene.
final class BearySearchIndexGeneration {
    private let lock = NSLock()
    private var generation = 0

    func advance() -> Int {
        lock.lock()
        defer { lock.unlock() }
        generation += 1
        return generation
    }

    @discardableResult
    func compareAndCancel(expectedGeneration: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard generation == expectedGeneration else { return false }
        generation += 1
        return true
    }

    func current() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }
}

/// Search presentation intent is independent of a busy icon or skeleton.
/// The UI supplies the current owner and query generation on its main queue.
struct BearySearchPresentationIntent {
    struct Owner: Equatable {
        let accountId: Int?
        let sessionGeneration: Int
        let authEpoch: Int
    }

    struct Ticket: Equatable {
        let owner: Owner
        let query: String
        let sequence: Int
        let indexGeneration: Int?

        init(owner: Owner, query: String, sequence: Int, indexGeneration: Int? = nil) {
            self.owner = owner
            self.query = query
            self.sequence = sequence
            self.indexGeneration = indexGeneration
        }
    }

    enum Resume: Equatable {
        case none
        case discarded
        case query(String)
    }

    enum Completion: Equatable {
        case accepted
        case discarded
        case invalidated
        case obsolete
    }

    private(set) var pending: Ticket?
    private var interrupted: Ticket?

    mutating func begin(owner: Owner, query: String, sequence: Int, indexGeneration: Int? = nil) -> Ticket {
        let ticket = Ticket(owner: owner, query: query, sequence: sequence, indexGeneration: indexGeneration)
        pending = ticket
        interrupted = nil
        return ticket
    }

    /// Only the still-owned ticket can be discarded on an identity change.
    /// A previously superseded or hidden request cannot touch new UI state.
    private mutating func validate(_ ticket: Ticket, owner: Owner, sequence: Int) -> Completion {
        guard pending == ticket, ticket.sequence == sequence else { return .obsolete }
        guard ticket.owner == owner else {
            pending = nil
            return .discarded
        }
        return .accepted
    }

    mutating func finish(_ ticket: Ticket, owner: Owner, sequence: Int,
                         indexGeneration: Int? = nil) -> Completion {
        let result = validate(ticket, owner: owner, sequence: sequence)
        guard result == .accepted else { return result }
        pending = nil
        // A globally invalidated index returns an empty payload, not a
        // successful empty search. Only the matching owned ticket expires.
        return ticket.indexGeneration == indexGeneration ? .accepted : .invalidated
    }

    mutating func validateDebounce(_ ticket: Ticket, owner: Owner, sequence: Int,
                                   currentQuery: String, composing: Bool) -> Completion {
        let result = validate(ticket, owner: owner, sequence: sequence)
        guard result == .accepted else { return result }
        guard !composing, ticket.query == currentQuery else { return .obsolete }
        return .accepted
    }

    mutating func leave() {
        // Both a container hide and a view disappearance may be delivered.
        // A second leave cannot erase a previously interrupted intent.
        if let pending { interrupted = pending }
        pending = nil
    }

    mutating func resume(owner: Owner, currentQuery: String, composing: Bool) -> Resume {
        guard let ticket = interrupted else { return .none }
        interrupted = nil
        guard ticket.owner == owner, ticket.query == currentQuery, !composing else { return .discarded }
        return .query(ticket.query)
    }

    mutating func reset() {
        pending = nil
        interrupted = nil
    }
}


/// Pagination belongs to an accepted first-page result, not to whichever
/// owner or search text happens to be current when the footer fires.
struct BearySearchPaginationIntent {
    typealias Owner = BearySearchPresentationIntent.Owner
    typealias ResultTicket = BearySearchPresentationIntent.Ticket

    struct Ticket: Equatable {
        let result: ResultTicket
        let sequence: Int
        let indexGeneration: Int
        let offset: Int
    }

    enum Completion: Equatable { case accepted, obsolete, ownerChanged, invalidated }

    private(set) var result: ResultTicket?
    private(set) var pending: Ticket?
    private(set) var interrupted = false
    private(set) var indexLease: Int?
    private var needsReturnLease = false

    mutating func commitFirst(_ ticket: ResultTicket) {
        result = ticket
        pending = nil
        interrupted = false
        indexLease = ticket.indexGeneration
        needsReturnLease = false
    }

    mutating func begin(owner: Owner, query: String, sequence: Int,
                        indexGeneration: Int, offset: Int) -> Ticket? {
        guard let result, result.owner == owner, result.query == query,
              pending == nil, indexLease == indexGeneration else { return nil }
        let ticket = Ticket(result: result, sequence: sequence, indexGeneration: indexGeneration, offset: offset)
        pending = ticket
        interrupted = false
        return ticket
    }

    mutating func finish(_ ticket: Ticket, owner: Owner, query: String,
                         sequence: Int, indexGeneration: Int, offset: Int) -> Completion {
        guard pending == ticket, result == ticket.result, ticket.sequence == sequence else { return .obsolete }
        pending = nil
        guard ticket.result.owner == owner else { reset(); return .ownerChanged }
        guard ticket.result.query == query, ticket.indexGeneration == indexGeneration,
              indexLease == indexGeneration, ticket.offset == offset else { return .invalidated }
        return .accepted
    }

    mutating func leave() {
        if pending != nil { interrupted = true }
        pending = nil
        indexLease = nil
        needsReturnLease = result != nil
    }

    /// Returning to the same accepted result deliberately opens a fresh
    /// query lease. A random global generation is never borrowed by paging.
    mutating func renewAfterReturn(owner: Owner, query: String, begin: () -> Int) {
        guard needsReturnLease, let result, result.owner == owner,
              result.query == query, pending == nil else { return }
        needsReturnLease = false
        indexLease = begin()
    }

    mutating func consumeInterrupted(owner: Owner, query: String) -> Bool {
        guard interrupted else { return false }
        interrupted = false
        return result?.owner == owner && result?.query == query
    }

    mutating func reset() {
        result = nil
        pending = nil
        interrupted = false
        indexLease = nil
        needsReturnLease = false
    }
}

/// Zero-hit repair only. Preserve matching across the content/transcript boundary.
enum BearySearchBody {
    static func matches(_ query: String, content: String, transcript: @autoclosure () -> String) -> Bool {
        if content.localizedCaseInsensitiveContains(query) { return true }
        let text = transcript()
        return !text.isEmpty && (content + "\n" + text).localizedCaseInsensitiveContains(query)
    }
}
