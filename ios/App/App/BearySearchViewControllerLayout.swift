import UIKit

// O-2 拆分：顶栏 inset＋列布局（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    /// 顶栏透度批（容器调用，见 SceneDelegate.applyHeaderTopInsets）：主滚动视图即 scrollView。
    /// 本页滚动框顶锚页安全区（容器页顶改 view.top 后，页安全区顶仍为容器安全区顶，框绝对位置不变），
    /// 故属性内边距只需 60/0：显示 60、收起 0，视觉顶距即安全区顶 + 60 / 安全区顶。
    /// 本页在容器里恒收起，显示值只经容器统一发一次；sticky 框逻辑（safeTop 与占位同移 S）不受影响。
    /// 本页无公开回顶方法、无 contentOffset 在顶判定（容器回顶走 BFS 的 -contentInset.top，收起态为 0）。
    func applyHeaderTopInset(visible: Bool) {
        headerTopInsetVisible = visible
        // 下拉刷新进行中不改顶内边距（刷新占 84，收尾时 endCustomPullRefresh 按记录值恢复）。
        guard !isCustomPullRefreshing else { return }
        let top: CGFloat = (visible ? 60 : 0) + BearyDeveloperMode.shared.devBannerInset
        if scrollView.contentInset.top != top {
            scrollView.contentInset.top = top
            scrollView.scrollIndicatorInsets.top = top
        }
    }

    /// P2-1：仅 iPad 且宽 ≥821 时内容列 600 / 搜索框 568 居中，其余内容列满宽 /
    /// 搜索框 = 屏宽 -32；与个人主页 isDesktopColumn（仅 iPad ≥821）同口径，不自创第三种。
    func updateColumnLayout() {
        let desktop = BearyDesktop.isWide(view.bounds.width)
        contentStackWidthCap?.isActive = desktop
        contentStackFullWidth?.isActive = !desktop
        searchBoxWidthCap?.isActive = desktop
        searchBoxFullWidth?.isActive = !desktop
    }
}
