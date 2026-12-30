import Foundation

/// 行内记号 `[mood:xxx]` / `[gif:xxx]` 的纯逻辑处理（Foundation only）。
///
/// BearyNativeCommon 不进测试 target，而本文件的调用点（搜索摘要、星图字数、
/// 离线标题）都在测试 target 里，故不用 BearyText.stripTrailingPartialInlineToken，
/// 把同一口径的正则收在一处；广场标题（仅 App target）为求一致也走这里。
/// 记号形态与 BearyText.inlineAttributedText 一致：mood key 全小写字母，
/// gif key 小写字母/数字。未知 mood key 渲染时原文保留，此处按语法形态一律
/// 视作记号——手打未知 key 极少，且往“看不见”处理比半截原文露出更安全。
enum BearyInlineToken {

    /// 完整记号。
    static let pattern = #"\[mood:[a-z]+\]|\[gif:[a-z0-9]+\]"#

    /// 尾部半截记号（截断口可能正好切在记号中间）。
    /// 比 BearyText.stripTrailingPartialInlineToken 多一档：后者只认冒号之后
    /// 的半截（`\[(mood|gif):[a-z0-9]*$`），截断口落在冒号之前（如 "[moo"）
    /// 时仍会漏；此处把 "[mood:" / "[gif:" 的任一真前缀都认作半截。
    /// 完整记号以 ] 结尾，不会被误伤；"[go"、"[moodx" 这类非记号前缀也不动。
    private static let trailingPartialPattern = #"\[(m(o(o(d)?)?)?|g(i(f)?)?)?(:[a-z0-9]*)?$"#
    private static func regex(for pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [])
    }

    /// 全部完整记号的范围（按出现顺序，不重叠）。
    static func ranges(in text: String) -> [Range<String.Index>] {
        guard let regex = regex(for: pattern) else { return [] }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.matches(in: text, options: [], range: range).compactMap { Range($0.range, in: text) }
    }

    /// 去掉全部完整记号（计数用：记号不占字数）。
    static func strippingTokens(_ text: String) -> String {
        guard let regex = regex(for: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    /// 记号形态文本里全部完整记号的 UTF-16 范围（按出现顺序，不重叠）。
    static func utf16Ranges(in text: String) -> [NSRange] {
        guard let regex = regex(for: pattern) else { return [] }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.matches(in: text, options: [], range: range).map(\.range)
    }

    /// 记号形态 UTF-16 偏移 → 编辑器 UTF-16 偏移：能转成附件的记号在
    /// 编辑器里只占 1 格（U+FFFC），其余文字逐格对应。偏移落在记号
    /// 内部时吸附到附件之后（光标不进附件内部）；落在记号起点时停在
    /// 附件之前。`collapses` 判定记号是否真会转附件——未知心情 key、
    /// 无对应图片 key 的 GIF 渲染时留原文，占格数与记号原文相同，
    /// 调用方须按渲染口径传入，不能一律按附件算。
    static func editorUTF16Offset(forTokenUTF16Offset offset: Int, in text: String,
                                  collapses: (String) -> Bool) -> Int {
        let ns = text as NSString
        let clamped = min(max(offset, 0), ns.length)
        var editorOffset = clamped
        for range in utf16Ranges(in: text) {
            guard collapses(ns.substring(with: range)) else { continue }
            if clamped <= range.location { break }
            if clamped < range.location + range.length {
                // 记号内部：吸附到附件之后，前面的记号已按差值扣过。
                return editorOffset - (clamped - range.location) + 1
            }
            editorOffset -= range.length - 1
        }
        return editorOffset
    }

    /// 编辑器 UTF-16 偏移 → 记号形态 UTF-16 偏移（上函数的逆映射）：
    /// 附件格展开回整段记号长度。偏移正落在附件格上（光标在附件
    /// 之前）时停在记号起点，越过附件格才算到记号之后。
    static func tokenUTF16Offset(forEditorUTF16Offset offset: Int, in text: String,
                                 collapses: (String) -> Bool) -> Int {
        let ns = text as NSString
        var tokenOffset = 0
        var editorOffset = 0
        for range in utf16Ranges(in: text) {
            let plainLength = range.location - tokenOffset
            if offset <= editorOffset + plainLength {
                return tokenOffset + max(offset - editorOffset, 0)
            }
            tokenOffset = range.location
            editorOffset += plainLength
            let editorLength = collapses(ns.substring(with: range)) ? 1 : range.length
            if offset < editorOffset + editorLength {
                return tokenOffset + (offset - editorOffset)
            }
            if offset == editorOffset + editorLength {
                return tokenOffset + range.length
            }
            tokenOffset += range.length
            editorOffset += editorLength
        }
        return min(tokenOffset + max(offset - editorOffset, 0), ns.length)
    }

    /// 读屏纯文本：心情记号换心情名（名字由调用方按现行语言给，未知 key
    /// 直接去掉、不读英文 key），GIF 记号无现成读法文案、直接去掉；
    /// 尾部半截记号一并去掉，截断摘要不读半个记号。
    static func accessibilityText(_ text: String, moodName: (String) -> String?) -> String {
        let pattern = #"\[mood:([a-z]+)\]|\[gif:([a-z0-9]+)\]"#
        guard let regex = regex(for: pattern) else { return stripTrailingPartial(text) }
        let ns = text as NSString
        var result = ""
        var cursor = 0
        for match in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            if match.range(at: 1).location != NSNotFound {
                result += moodName(ns.substring(with: match.range(at: 1))) ?? ""
            }
            cursor = match.range.location + match.range.length
        }
        result += ns.substring(from: cursor)
        return stripTrailingPartial(result)
    }

    /// 去掉尾部半截记号（截断用：切点落在记号中间时不留半截原文）。
    /// 完整记号以 ] 结尾，不会被误伤。
    static func stripTrailingPartial(_ text: String) -> String {
        guard let regex = regex(for: trailingPartialPattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }
}
