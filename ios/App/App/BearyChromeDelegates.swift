import UIKit

// O-2 拆分：手势守卫与 popover 代理（自 SceneDelegate.swift 纯搬移，零行为变化）

// MARK: - 时间线抽屉手势守卫
// 左边缘手势只在时间线页放行：其他页（我页／搜索／他人主页）抽屉不存在，
// 左缘手势若放行会凭空滑出抽屉；同时不抢其他手势（卡片右滑／日历／
// EdgeDismiss 的 modal 手势都不在同一层级，各自 recognizer 独立裁决）。
extension BearyChromeViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === drawerEdgePan {
            // 抽屉已开时左缘右滑不再放行：beginInteractiveOpen 对已开态
            // 直接 return、不刷新基线，后续 .changed 会拿旧基线算进度，
            // 抽屉瞬间跳回近关闭位。已开时收抽屉走内容左滑／点按。
            return currentPage == .timeline && timelineDrawerVC?.isOpen != true
        }
        if gestureRecognizer === drawerClosePan {
            // 内容左滑收抽屉：只在抽屉开着、时间线页、触点落在内容上（面板
            // 区域的左滑由面板自己的手势接）、且左滑横向主导时放行；竖滑留给时间线表。
            guard let drawer = timelineDrawerVC, drawer.isOpen, currentPage == .timeline else { return false }
            guard gestureRecognizer.location(in: view).x >= drawer.drawerWidth else { return false }
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let translation = pan.translation(in: view)
            return translation.x < 0 && abs(translation.x) > abs(translation.y)
        }
        if gestureRecognizer === drawerCloseTap {
            // 点时间线收抽屉：只在抽屉开着、时间线页、触点落在内容上时放行；
            // 面板区域的点按留给抽屉行。
            guard let drawer = timelineDrawerVC, drawer.isOpen, currentPage == .timeline else { return false }
            return gestureRecognizer.location(in: view).x >= drawer.drawerWidth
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
