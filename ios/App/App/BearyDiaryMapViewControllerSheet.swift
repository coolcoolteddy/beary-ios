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
        BearySystemSheet.present(sheet, from: self)
        listEntryButton.isHidden = true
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
        sheet.updatePreferredContentSize(extraBottomInset: view.safeAreaInsets.bottom)
        if sheet.preferredContentSize.height != oldHeight {
            BearySystemSheet.refreshDetentsIfNeeded(for: sheet)
        }
    }
}
