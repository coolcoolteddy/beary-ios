import UIKit
import MapKit
import CoreLocation

// O-2 拆分：列表弹窗管理（自 BearyDiaryMapViewController.swift 纯搬移，零行为变化）

extension BearyDiaryMapViewController {

    /// 列表 sheet：复用同一实例（dismiss 后可再次 present；承载的
    /// tableView／statusStackView 随 sheet 实例常驻，不用来回搬家）。
    func makeListSheetIfNeeded() -> DiaryMapListSheetViewController {
        if let sheet = listSheetViewController { return sheet }
        let sheet = DiaryMapListSheetViewController(tableView: tableView, statusStackView: statusStackView)
        sheet.onDismiss = { [weak self] in self?.listSheetDidDismiss() }
        listSheetViewController = sheet
        return sheet
    }

    /// 弹出列表 sheet（已有 presented VC 或失败页在位时不动，不抢呈现）。
    func presentListSheet() {
        guard presentedViewController == nil else { return }
        guard failureStateView.isHidden else { return }
        let sheet = makeListSheetIfNeeded()
        // present 被守卫吞掉（回 false）时入口钮不能跟着藏：sheet 没
        // 弹出、onDismiss 也不会来，钮会一直没。失败恢复原显隐；
        // 退场中补弹那条路 present 先回 false、稍后真弹出，completion
        // 在真呈现完成时再藏钮。
        let wasHidden = listEntryButton.isHidden
        let didPresent = BearySystemSheet.present(sheet, from: self) { [weak self] in
            self?.listEntryButton.isHidden = true
        }
        listEntryButton.isHidden = didPresent ? true : wasHidden
    }

    /// 收起列表 sheet（未弹出时直接走 completion，不重复 dismiss）。
    func dismissListSheet(completion: (() -> Void)? = nil) {
        guard let sheet = listSheetViewController, presentedViewController === sheet else {
            completion?()
            return
        }
        dismiss(animated: BearyMotion.animated(true), completion: completion)
    }

    /// sheet 被收起（下滑／点外／点篇进详情前）：地图上重开入口显出来。
    func listSheetDidDismiss() {
        listEntryButton.isHidden = false
    }

    /// 地图上的列表入口：弹出列表 sheet。
    @objc func didTapListEntry() {
        presentListSheet()
    }

    /// 列表内容变了（重算／回包／选中）后重算 sheet 高：custom detent
    /// 按 preferredContentSize 取高，内容变了须同步刷新 detent；高度
    /// 没变时不碰 detent，不反复触发 sheet 动画。
    func refreshListSheetSizing() {
        guard let sheet = listSheetViewController, sheet.isViewLoaded else { return }
        let oldHeight = sheet.preferredContentSize.height
        // extra 只认 present 进场前传的那份；刷新时传 0、由 sheet
        // 读自身真实安全区封顶，不把地图页安全区（可达 34）叠进量高。
        sheet.updatePreferredContentSize(extraBottomInset: 0)
        if sheet.preferredContentSize.height != oldHeight {
            BearySystemSheet.refreshDetentsIfNeeded(for: sheet)
        }
    }
}
