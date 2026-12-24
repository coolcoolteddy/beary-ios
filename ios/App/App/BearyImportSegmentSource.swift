import CoreFoundation
import Foundation

/// A model may suggest where source diary entries begin and end, but cannot
/// supply their date, title or content. An incomplete or ambiguous suggested
/// plan returns to the existing full-source manual mapping path.
enum BearyImportSegmentSource {
    static let maxSegments = 200

    struct Span: Equatable {
        let startLine: Int
        let endLine: Int
    }

    /// Reject booleans, fractional coordinates and overflow rather than
    /// coercing a model response into a different line number.
    static func exactPositiveIndex(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              let index = Int(exactly: number.doubleValue), index > 0 else { return nil }
        return index
    }

    /// Every nonblank original line must belong to exactly one ordered span.
    /// A truncated model input is not a complete import plan, even if all
    /// returned spans individually fit the sent prefix. Only gaps of actual
    /// source whitespace are harmless; unknown preface/tail content returns
    /// to the manual mapping of the entire file instead of a partial preview.
    static func validatedRanges(lines: [String], spans: [Span], visibleLineCount: Int) -> [Range<Int>]? {
        guard visibleLineCount == lines.count, !lines.isEmpty,
              !spans.isEmpty, spans.count <= maxSegments else { return nil }
        var cursor = 0
        var ranges: [Range<Int>] = []
        func blank(_ range: Range<Int>) -> Bool {
            lines[range].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        for span in spans {
            guard span.startLine >= 1, span.endLine >= span.startLine,
                  span.endLine <= lines.count else { return nil }
            let start = span.startLine - 1
            let end = span.endLine
            guard start >= cursor, blank(cursor..<start) else { return nil }
            let range = start..<end
            guard !blank(range) else { return nil }
            ranges.append(range)
            cursor = end
        }
        guard blank(cursor..<lines.count) else { return nil }
        return ranges
    }

    struct LocalDraft: Equatable {
        let createdAtMs: Int
        let title: String
        let content: String
        let tags: [String]
        let locationName: String?
        let skippedMedia: Int
    }

    private typealias Kind = BearyDiaryImportDesensitize.LineKind

    private static func parts(_ pattern: String, _ source: String) -> [String]? {
        guard let regex = BearyRegexCache.regex(pattern: pattern),
              let match = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: source).map { String(source[$0]) } ?? ""
        }
    }

    private static func rawValue(_ line: String, prefixes: [String]) -> String {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = text.firstIndex(where: { $0 == ":" || $0 == "\u{FF1A}" }),
              prefixes.contains(String(text[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()) else { return text }
        return String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Only a pure, fully matched year/month divider can precede an anchor.
    /// A heading that merely contains a year is not evidence that its other
    /// words can be omitted or assigned to the next diary.
    private struct Divider { let year: Int?; let month: Int? }
    private static func divider(_ line: String) -> Divider? {
        guard BearyDiaryImportDesensitize.classify(line) == .heading else { return nil }
        let text = BearyDiaryImportDesensitize.stripHeadingMarkers(line)
        if let result = parts("^(\\d{4})\\s*(?:\u{5E74})?$", text), let year = Int(result[1]) {
            return Divider(year: year, month: nil)
        }
        if let result = parts("^(\\d{4})\\s*(?:\u{5E74}|[-/])\\s*(\\d{1,2})\\s*(?:\u{6708})?$", text),
           let year = Int(result[1]), let month = Int(result[2]), (1...12).contains(month) {
            return Divider(year: year, month: month)
        }
        if let result = parts("^(\\d{1,2})\\s*\u{6708}$", text),
           let month = Int(result[1]), (1...12).contains(month) { return Divider(year: nil, month: month) }
        return nil
    }

    private static let datePrefixes = ["date", "created_at", "created", "datetime", "\u{65E5}\u{671F}", "\u{65F6}\u{95F4}"]

    /// Locate the exact original date token, not the model's metadata or a
    /// substring from elsewhere in the line. The tail must be accounted for
    /// below as an actual clock or an explicitly mapped title.
    private static func dateTail(_ line: String) -> String? {
        let text = rawValue(BearyDiaryImportDesensitize.stripHeadingMarkers(line), prefixes: datePrefixes)
        let patterns = ["^\\d{4}[\u{5E74}/-]\\d{1,2}[\u{6708}/-]\\d{1,2}\u{65E5}?(?![0-9])",
                        "^\\d{4}\\.\\d{1,2}\\.\\d{1,2}(?![0-9])", "^\\d{8}(?![0-9])",
                        "^\\d{1,2}\u{6708}\\d{1,2}\u{65E5}", "^\\d{1,2}/\\d{1,2}(?=\\s|$|[，,])"]
        for pattern in patterns {
            guard let matched = parts(pattern, text)?.first else { continue }
            return String(text.dropFirst(matched.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    /// Explicit zone syntax is not a source title. This importer uses the
    /// viewer's local calendar and cannot prove such timestamps automatically.
    private static func hasExplicitZone(_ tail: String) -> Bool {
        parts("(?i)^(?:[+-]\\d{2}(?::?\\d{2})?(?=$|\\s)|(?:Z|UTC|GMT)(?=$|\\s|[+-]))", tail) != nil
    }

    private struct Clock { let hour: Int; let minute: Int; let tail: String }
    private static func clock(_ text: String) -> Clock? {
        // The importer stores minute precision. An unsupported nonzero
        // seconds field is not silently discarded by an automatic plan.
        guard let result = parts("^(\\d{1,2}):(\\d{2})(?::00)?(?=$|\\s)", text),
              let hour = Int(result[1]), let minute = Int(result[2]),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return Clock(hour: hour, minute: minute,
                     tail: String(text.dropFirst(result[0].count)).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func tags(_ line: String, maxLength: Int) -> [String]? {
        let value = rawValue(line, prefixes: ["tags", "tag", "\u{6807}\u{7B7E}"])
        let words = value.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let pieces: [String]
        if !words.isEmpty, words.allSatisfy({ $0.hasPrefix("#") && !$0.contains(",") && !$0.contains(";") }) {
            pieces = words
        } else if value.contains(",") || value.contains(";") {
            pieces = value.components(separatedBy: CharacterSet(charactersIn: ",;"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard pieces.allSatisfy({ !$0.isEmpty && $0.rangeOfCharacter(from: .whitespacesAndNewlines) == nil }) else { return nil }
        } else {
            // Unmarked multiword text could be one tag or several; the model
            // does not have authority to assign that distinction.
            guard words.count == 1 else { return nil }
            pieces = words
        }
        guard !pieces.isEmpty else { return nil }
        var result: [String] = []
        for piece in pieces {
            let tag = piece.hasPrefix("#") ? String(piece.dropFirst()) : piece
            guard !tag.isEmpty, !tag.contains("#"), tag.count <= maxLength else { return nil }
            result.append(tag)
        }
        return result
    }

    /// Build the exact automatic entry fields from the original segment.
    /// Every substantive line is either a proven date/pure preceding divider
    /// or explicitly consumed by one mapped output field; unknown or repeated
    /// single-valued metadata is not guessed or silently omitted.
    static func buildChunk(lines: [String], dateRole: String?, titleRole: String?,
                           bodyRole: String?, tagsRole: String?, locationRole: String?,
                           timeZone: TimeZone, maxTagLength: Int) -> LocalDraft? {
        guard let dateRole, let dateKind = Kind(rawValue: dateRole),
              dateKind == .dateLine || dateKind == .heading,
              let bodyRole, let bodyKind = Kind(rawValue: bodyRole),
              bodyKind == .bodyLine || bodyKind == .quoteLine,
              titleRole == nil || titleRole == Kind.heading.rawValue || titleRole == dateKind.rawValue,
              tagsRole == nil || tagsRole == Kind.tagLine.rawValue,
              locationRole == nil || locationRole == Kind.locationLine.rawValue else { return nil }
        let titleKind = titleRole.flatMap { Kind(rawValue: $0) }
        var year: Int?
        var declaredMonth: Int?
        var dateComponents: (year: Int, month: Int, day: Int)?
        var sourceClock: Clock?
        var title: String?
        var body: [String] = []
        var sourceTags: [String]?
        var location: String?
        var skippedMedia = 0

        for line in lines {
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            skippedMedia += line.components(separatedBy: "![").count - 1
            let kind = BearyDiaryImportDesensitize.classify(line)
            if let date = BearyDiaryImportDesensitize.extractDateComponents(line, defaultYear: year) {
                // A bare missing-year date is a date-line once a real year
                // divider has supplied its context (the context-free line
                // classifier intentionally cannot recognize it beforehand).
                let actualRole: Kind? = kind == .bodyLine ? .dateLine : kind
                guard dateComponents == nil, actualRole == dateKind,
                      year == nil || year == date.year,
                      declaredMonth == nil || declaredMonth == date.month,
                      let initialTail = dateTail(line) else { return nil }
                dateComponents = date
                year = date.year
                var tail = initialTail
                let clockText = tail.hasPrefix("T") ? String(tail.dropFirst()) : tail
                if let parsed = clock(clockText) {
                    sourceClock = parsed
                    tail = parsed.tail
                } else if tail.hasPrefix("T") || parts("^\\d{1,2}:", tail) != nil {
                    return nil
                }
                if !tail.isEmpty {
                    guard !hasExplicitZone(tail) else { return nil }
                    guard titleKind == dateKind, title == nil else { return nil }
                    title = tail
                }
                continue
            }
            if dateComponents == nil {
                guard let divider = divider(line) else { return nil }
                if let newYear = divider.year {
                    guard year == nil || year == newYear else { return nil }
                    year = newYear
                }
                if let month = divider.month {
                    guard declaredMonth == nil || declaredMonth == month else { return nil }
                    declaredMonth = month
                }
                continue
            }
            // Structural year/month lines after an anchor may mark the next
            // diary, so do not consume them as an accidental body or title.
            guard divider(line) == nil else { return nil }
            if kind == .timeLine {
                let time = rawValue(line, prefixes: ["time", "\u{65F6}\u{95F4}"])
                guard sourceClock == nil, let parsed = clock(time), parsed.tail.isEmpty else { return nil }
                sourceClock = parsed
            } else if let titleKind, kind == titleKind {
                let text = BearyDiaryImportDesensitize.stripHeadingMarkers(line)
                guard title == nil, body.isEmpty, !text.isEmpty else { return nil }
                title = text
            } else if kind == bodyKind {
                body.append(line)
            } else if kind == .tagLine, tagsRole != nil {
                guard sourceTags == nil, let parsed = tags(line, maxLength: maxTagLength) else { return nil }
                sourceTags = parsed
            } else if kind == .locationLine, locationRole != nil {
                let value = rawValue(line, prefixes: ["location", "address", "place", "\u{5730}\u{70B9}", "\u{4F4D}\u{7F6E}", "\u{5730}\u{5740}"])
                guard location == nil, !value.isEmpty else { return nil }
                location = value
            } else {
                return nil
            }
        }
        guard let date = dateComponents else { return nil }
        let content = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let hour = sourceClock?.hour ?? 12
        let minute = sourceClock?.minute ?? 0
        var components = DateComponents()
        components.year = date.year
        components.month = date.month
        components.day = date.day
        components.hour = hour
        components.minute = minute
        components.second = 0
        guard let created = calendar.date(from: components) else { return nil }
        let roundtrip = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: created)
        guard roundtrip.year == date.year, roundtrip.month == date.month, roundtrip.day == date.day,
              roundtrip.hour == hour, roundtrip.minute == minute else { return nil }
        return LocalDraft(createdAtMs: Int(created.timeIntervalSince1970 * 1000), title: title ?? "", content: content,
                          tags: sourceTags ?? [], locationName: location, skippedMedia: skippedMedia)
    }
}
