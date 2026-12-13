import UIKit

// O-2 拆分：时间线视图（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

extension BearyTimelineViewController {

    // MARK: - 视图
    /// 自定义下拉刷新进行中标志（消息页 isCustomPullRefreshing 同款）。
    var isCustomPullRefreshing: Bool { pullRefreshController.isRefreshing }

    /// 是否置顶区：按哨兵 dayKey 认；调用方传对应快照（新／旧）。
    func isPinnedSection(_ section: Int, in sections: [DaySection]) -> Bool {
        sections.indices.contains(section) && sections[section].dayKey == Self.pinnedSectionDayKey
    }

    /// 是否当日面板：dayKey == selectedDayKey。日期组永不取该键（循环里
    /// 已跳过选中日），置顶区取哨兵键，故唯一；调用方传对应快照。
    func isDayPanelSection(_ section: Int, in sections: [DaySection]) -> Bool {
        // 标签筛选态无当日面板（日期组 dayKey 可能等于选中日，不得误认）。
        guard selectedTagFilter == nil, let key = selectedDayKey else { return false }
        return sections.indices.contains(section) && sections[section].dayKey == key
    }

    /// 当日面板在给定快照里的序号；无选中日时为 nil。
    func dayPanelSectionIndex(in sections: [DaySection]) -> Int? {
        guard selectedTagFilter == nil, let key = selectedDayKey else { return nil }
        return sections.firstIndex { $0.dayKey == key }
    }

    /// 条目序号 → 表行号（写一笔行已去掉，2026-12-13 Li 定：恒等）。
    func tableRow(forEntryRow row: Int, section: Int) -> Int { row }
    func tableIndexPath(forEntryRow row: Int, section: Int) -> IndexPath {
        IndexPath(row: row, section: section)
    }
    /// 表行号 → 条目序号（恒等）。
    func entryRow(forTableRow row: Int, section: Int) -> Int? { row }
    /// 分区期望行数即条目数。供 diff／删行的“表已渲染行数与旧快照
    /// 一致”校验用。
    func expectedRowCount(for section: Int, entriesCount: Int) -> Int { entriesCount }
}
