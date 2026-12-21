import UIKit

// O-2 拆分：顶栏 inset＋列布局（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    /// 顶栏透度批（容器调用，见 SceneDelegate.applyHeaderTopInsets）：主滚动视图即 scrollView。
    /// 本页滚动框顶锚页安全区（容器页顶改 view.top 后，页安全区顶仍为容器安全区顶，框绝对位置不变），
    /// 故属性内边距只需 60/0：显示 60、收起 0，视觉顶距即安全区顶 + 60 / 安全区顶。
    /// 本页在容器里恒收起，显示值只经容器统一发一次；固定顶栏在安全区顶、占位 60 在流内，不受影响。
    /// 本页无公开回顶方法、无 contentOffset 在顶判定（容器回顶走 BFS 的 -contentInset.top，收起态为 0）。
    func applyHeaderTopInset(visible: Bool) {
        headerTopInsetVisible = visible
        let top: CGFloat = (visible ? 60 : 0)
            + (SceneDelegate.chrome?.devBannerReservedHeight
                ?? BearyDeveloperMode.shared.devBannerInset)
        if scrollView.contentInset.top != top {
            scrollView.contentInset.top = top
            scrollView.scrollIndicatorInsets.top = top
        }
    }

    /// P2-1：仅 iPad 且宽 ≥821 时内容列 600 居中，其余满宽；顶栏同列宽
    /// （≤600 居中约束自适应，不随此处开关）；与个人主页 isDesktopColumn
    /// （仅 iPad ≥821）同口径，不自创第三种。
    func updateColumnLayout() {
        let desktop = BearyDesktop.isWide(view.bounds.width)
        contentStackWidthCap?.isActive = desktop
        contentStackFullWidth?.isActive = !desktop
    }
}
