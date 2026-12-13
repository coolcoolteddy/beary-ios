import UIKit

// O-2 拆分：时间线视图（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

extension BearyTimelineViewController {

    // MARK: - 视图
    /// 自定义下拉刷新进行中标志（消息页 isCustomPullRefreshing 同款）。
    var isCustomPullRefreshing: Bool { pullRefreshController.isRefreshing }
    /// 当日面板的写一笔行数（显示 1、隐藏 0）；其余组恒为 0。
    var composerRowCount: Int { composerRowVisible ? 1 : 0 }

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

    /// 是否写一笔行：当日面板的第 0 行，且行未被游客态隐藏。
    func isComposerRow(_ indexPath: IndexPath) -> Bool {
        isDayPanelSection(indexPath.section, in: currentSections()) && composerRowVisible && indexPath.row == 0
    }
    /// 条目序号 → 表行号：当日面板行号 = 序号 + 写一笔行（若有）；其余组行号即序号。
    func tableRow(forEntryRow row: Int, section: Int) -> Int {
        isDayPanelSection(section, in: currentSections()) ? row + composerRowCount : row
    }
    func tableIndexPath(forEntryRow row: Int, section: Int) -> IndexPath {
        IndexPath(row: tableRow(forEntryRow: row, section: section), section: section)
    }
    /// 表行号 → 条目序号：当日面板减去写一笔行；写一笔行本身返回 nil。
    func entryRow(forTableRow row: Int, section: Int) -> Int? {
        if isDayPanelSection(section, in: currentSections()) {
            let entryRow = row - composerRowCount
            return entryRow >= 0 ? entryRow : nil
        }
        return row
    }
    /// 当日面板期望行数（条目数 + 写一笔行）；其余组即条目数。供 diff／删行
    /// 的“表已渲染行数与旧快照一致”校验用。
    func expectedRowCount(for section: Int, entriesCount: Int) -> Int {
        isDayPanelSection(section, in: currentSections()) ? entriesCount + composerRowCount : entriesCount
    }
}
