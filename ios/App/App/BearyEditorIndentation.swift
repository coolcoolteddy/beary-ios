import UIKit

/// Body text's display-only indentation planner. A single processed character
/// edit has a trustworthy post-edit UTF-16 range; multiple edits or an IME
/// composition are deliberately handled by one full pass after commit.
struct BearyIndentationEdits {
    private enum Pending {
        case none
        case single(NSRange)
        case full
    }

    private var pending = Pending.none
    private var formattedFontSize: CGFloat?

    mutating func recordCharacters(in range: NSRange) {
        switch pending {
        case .none: pending = .single(range)
        case .single, .full: pending = .full
        }
    }

    mutating func requireFullPass() { pending = .full }

    mutating func reset() {
        pending = .none
        formattedFontSize = nil
    }

    mutating func didFormatFull(fontSize: CGFloat, enabled: Bool = true) {
        pending = .none
        // Turning the preference on after an unindented rebuild must not
        // treat the old disabled layout as an enabled baseline.
        formattedFontSize = enabled ? fontSize : nil
    }

    /// nil means full correction, never "skip." Consume only on an unmarked
    /// body-text change, with font size unchanged since the previous pass.
    mutating func consume(fontSize: CGFloat) -> NSRange? {
        defer { didFormatFull(fontSize: fontSize) }
        guard formattedFontSize == fontSize, case .single(let range) = pending else { return nil }
        return range
    }
}

enum BearyEditorIndentation {
    /// Keep the existing exception policy; no changes to stored text.
    static func exempt(_ line: String) -> Bool {
        let s = line.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return true }
        if s.hasPrefix(">") || s.hasPrefix("#") || s.hasPrefix("- ") || s.hasPrefix("* ")
            || s.hasPrefix("•") || s.hasPrefix("【") { return true }
        if s.range(of: #"^\d+[.、)]\s"#, options: .regularExpression) != nil { return true }
        if s.range(of: #"^[+\-]?[¥$€£]\s*[\d,.]+$"#, options: .regularExpression) != nil { return true }
        return false
    }

    /// Expand the processed post-edit region to whole lines, including a
    /// neighbour on each side: deleting or inserting a newline can join or
    /// split two paragraphs and alter the inherited indentation.
    static func affectedLines(in text: NSString, editedRange: NSRange?) -> NSRange {
        let full = NSRange(location: 0, length: text.length)
        guard let range = editedRange, text.length > 0,
              range.location >= 0, range.length >= 0,
              range.location <= text.length, range.length <= text.length - range.location else { return full }
        let start = max(0, range.location - 1)
        let end = range.location + range.length
        let expandedEnd = end < text.length ? end + 1 : end
        return text.lineRange(for: NSRange(location: start, length: expandedEnd - start))
    }

    /// Change only differing paragraph styles, preserving the existing style's
    /// other properties. Return touched paragraph count for synthetic tests.
    @discardableResult
    static func apply(to attr: NSMutableAttributedString, fontSize: CGFloat, enabled: Bool,
                      editedRange: NSRange? = nil) -> Int {
        // Read through the attributed string backing text; do not copy the
        // full document just to find a changed line. Only attributes change.
        let ns = attr.mutableString
        let affected = affectedLines(in: ns, editedRange: editedRange)
        var start = affected.location
        let end = NSMaxRange(affected)
        var changes = 0
        attr.beginEditing()
        defer { attr.endEditing() }
        while start < end && start < ns.length {
            let range = ns.lineRange(for: NSRange(location: start, length: 0))
            if range.length > 0 {
                let line = ns.substring(with: range)
                let base = (attr.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)
                    ?? NSParagraphStyle.default
                let style = base.mutableCopy() as! NSMutableParagraphStyle
                style.firstLineHeadIndent = (enabled && !exempt(line)) ? fontSize * 2 : 0
                var needsChange = false
                attr.enumerateAttribute(.paragraphStyle, in: range, options: []) { value, _, stop in
                    if (value as? NSParagraphStyle)?.isEqual(style) != true {
                        needsChange = true
                        stop.pointee = true
                    }
                }
                if needsChange {
                    attr.addAttribute(.paragraphStyle, value: style, range: range)
                    changes += 1
                }
            }
            let next = NSMaxRange(range)
            guard next > start else { break }
            start = next
        }
        return changes
    }
}
