import UIKit

// O-2 拆分：手势守卫与 popover 代理（自 SceneDelegate.swift 纯搬移，零行为变化）

// MARK: - 时间线抽屉手势守卫
// 左边缘手势只在时间线页放行：其他页（我页／搜索／他人主页）抽屉不存在，
// 左缘手势若放行会凭空滑出抽屉；同时不抢其他手势（卡片右滑／日历／
// EdgeDismiss 的 modal 手势都不在同一层级，各自 recognizer 独立裁决）。
extension BearyChromeViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === drawerEdgePan {
            return currentPage == .timeline
        }
        return true
    }
}


// MARK: - 审计 5 三档外观开关（与 BearyChromeViewController 同文件）

extension BearyChromeViewController: UIPopoverPresentationControllerDelegate {
    /// 玻璃菜单/开关卡在 iPhone 上也保持 popover 形态，不自适应为底 sheet
    ///（菜单锚在头像、卡片居中，sheet 会改写两者的锚定表现）。
    func adaptivePresentationStyle(for controller: UIPresentationController) -> UIModalPresentationStyle {
        return .none
    }
}
