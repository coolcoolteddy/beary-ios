import Foundation

/// 条目可见性纯判定（2026-12-20 专家审计 15 主要 4／6）：
/// MCP 出口与引用搜索的过滤原先埋在 BearyMCPInboxSync／
/// BearyComposerQuote 里，两文件都进不了无宿主单测 target，
/// 「暗格／上锁／只留本机原文不得出现」零守卫。本文件只依赖
/// Entry 模型（BearyAPIModels 已在单测 target），进 App＋单测
/// target 钉过滤口径；调用方组装数据后走这里，行为不变。
/// 改日期挪移不在这里：main 已收口 BearyMCPDateMove（严／宽
/// 两路原语义），本支原 BearyDateMoveLogic 变基时去掉。

/// MCP 可见篇口径（定版）：仅本机（deviceOnly）、暗格
/// （archived）、上锁（faceLocked）、示例、占位篇对 MCP 一律不可见，
/// 查／改／删／评论／快照／计数全走同一入口，与不存在不可区分。
enum BearyMCPEntryVisibility {
    static func isVisible(_ entry: Entry, sampleEntryIds: Set<String>) -> Bool {
        // 占位篇（私密占位）同样不可见：isContentExposable 全排除
        // 暗格/上锁/示例/占位（R3-05-03，此前占位漏进 MCP 计数）。
        !entry.isDeviceOnly && entry.isContentExposable
            && !sampleEntryIds.contains(entry.id ?? "")
    }

    /// 可见篇按 createdAt 倒序（与 MCP search／list 原口径一致）。
    static func visibleEntries(from entries: [Entry],
                               sampleEntryIds: Set<String>) -> [Entry] {
        entries
            .filter { isVisible($0, sampleEntryIds: sampleEntryIds) }
            .sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
    }
}

/// 引用搜索口径（2026-12-20 Li 点头）：搜全部可见日记，滤
/// 暗格／上锁／排除本篇（与默认最近列表同口径），标题／正文／
/// 标签大小写＋去音符命中即入选（与高亮同口径，评论不搜，
/// 标签命中行内显标签名），标题命中加权（D8）排前、同档显式
/// 新到旧排序、不依赖加载序（调用方取前 50 渲染）。
/// 只留本机篇是本人本地引用，不在此滤（与 MCP 出口口径不同）。
enum BearyQuoteSearchLogic {
    static func canPreview(_ entry: Entry) -> Bool {
        entry.isContentVisible && !entry.isPlaceholder && entry.id?.isEmpty == false && entry.content != nil
    }

    static func candidates(from entries: [Entry], excludingId: String?) -> [Entry] {
        entries.filter { canPreview($0) && $0.id != excludingId }
    }

    static func hits(in candidates: [Entry], query: String) -> [Entry] {
        candidates.filter { entry in
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            return (entry.title ?? "").range(of: query, options: options) != nil
                || (entry.content ?? "").range(of: query, options: options) != nil
                || (entry.tags ?? []).contains { $0.range(of: query, options: options) != nil }
        }.sorted { lhs, rhs in
            let lhsTitle = (lhs.title ?? "").range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            let rhsTitle = (rhs.title ?? "").range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            if lhsTitle != rhsTitle { return lhsTitle }
            return (lhs.createdAt ?? 0) > (rhs.createdAt ?? 0)
        }
    }
}

