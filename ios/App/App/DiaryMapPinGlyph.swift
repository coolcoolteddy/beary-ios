import Foundation

/// 地图针体字形（篇数）共享出口：簇针、单针、就地刷新三处同走。
/// 超 99 篇显 99+，针体字形不挤爆；读屏 label 仍用完整总数，
/// 不经本出口封顶。纯逻辑无 UIKit 依赖，App 与测试 target 同编。
enum DiaryMapPinGlyph {
    static func text(count: Int) -> String {
        count > 99 ? "99+" : "\(count)"
    }

    /// A multi-group region pin has its own already-filtered total and may not
    /// resolve to a single group. Do not replace that total with one.
    static func representedCount(aggregateCount: Int?, fallbackGroupCount: () -> Int?) -> Int {
        if let count = aggregateCount, count > 0 { return count }
        return fallbackGroupCount() ?? 1
    }

    /// Keep exact count and current place separate from the compact pin glyph.
    static func accessibilityText(placeName: String, count: Int, format: String) -> String {
        String(format: format, placeName, count)
    }
}
