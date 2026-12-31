import UIKit

// 底栏官方 UITabBar 原型（Li 2026-12-19 同意原型）：独立 UITabBar
// （不用 UITabBarController）替换分段器，保持现行样子与行为——
// 252×80 居中（胶囊约 200）、两 item 纯图标无标题、滚动显隐、抽屉平移、
// 雪帽／模糊垫／提亮层层级、右下橙色 ＋钮全不动。
// tab bar 本体建置与外观见 BearyBottomTabBar；本文件管接线：
// 图标与读屏名供给、选中同步、点按与重拍回调。

extension BearyChromeViewController {

    /// 建底栏 tab bar：图标与旧分段器同源（描边版未选、填色版选中，
    /// 24pt template，见 segmentIcon），读屏名沿用时间线／回顾两 key；
    /// 选中态初值时间线，之后由 updateTabSelection 与 currentPage 同步。
    func buildBottomTabBar() -> UITabBar {
        let names = [
            NSLocalizedString("memory.tab.timeline", comment: ""),
            NSLocalizedString("date.relative.today", comment: ""),
            NSLocalizedString("memory.tab.review", comment: ""),
        ]
        let specs = (0..<names.count).map { index in
            return BearyBottomTabBar.ItemSpec(
                outline: outlineIcon(index: index),
                filled: segmentIcon(named: tabFilledIcons[index],
                                    officialFallback: tabFilledIcons[index]),
                name: names[index])
        }
        let tabBar = BearyBottomTabBar.make(items: specs)
        tabBar.selectedItem = tabBar.items?[1]
        tabBar.delegate = self
        return tabBar
    }

    /// 未选描边图标：次级灰烘进图（alwaysOriginal）。iOS 26 独立
    /// tab bar 的 appearance normal.iconColor 实测不生效（未选被
    /// 染近墨色），烘灰与分段器时代选中烘色同理；灰按当前 trait
    /// 解析，深浅切换由 refreshBottomTabIcons 重烘。
    func outlineIcon(index: Int) -> UIImage {
        let pair = tabOutlineIcons[index]
        // Beary-Tabs: all outline glyphs remain ink; selection is the filled silhouette.
        let gray = BearyBottomTabBar.selectedIconColor.resolvedColor(with: traitCollection)
        return segmentIcon(named: pair.0, officialFallback: pair.1)
            .withTintColor(gray, renderingMode: .alwaysOriginal)
    }

    /// 深浅切换重烘未选图标灰（选中墨色走动态色自动跟随）。
    func refreshBottomTabIcons() {
        guard let items = bottomTabBar?.items else { return }
        for (index, item) in items.enumerated() where index < tabOutlineIcons.count {
            item.image = BearyBottomTabBar.paddedIcon(outlineIcon(index: index), itemCount: items.count)
        }
    }

    /// 底栏选中态：tab bar 选中 item 与 currentPage 双向同步。当前页
    /// 不是 tab（搜索／个人主页）时 selectedItem 置 nil，对应旧
    /// noSegment「全部灰色、无水珠」口径。程序化设 selectedItem
    /// 不发 delegate 回调，不会与点按重入。
    func updateTabSelection() {
        guard let tabBar = bottomTabBar, let items = tabBar.items else { return }
        let target: UITabBarItem?
        switch currentPage {
        case .today: target = items[1]
        case .timeline, .search: target = items.first
        case .me: target = items.last
        default: target = nil
        }
        if tabBar.selectedItem !== target {
            tabBar.selectedItem = target
        }
        // 时间线抽屉入口只在时间线页显示（其他页没有抽屉）；左边缘手势同口径开关。
        if let drawerMenuButton = drawerMenuButton { BearyMotion.setHidden(currentPage != .timeline, on: drawerMenuButton) }
        drawerEdgePan?.isEnabled = currentPage == .timeline
    }
}

// MARK: - UITabBarDelegate

extension BearyChromeViewController: UITabBarDelegate {

    /// 底栏点按：切 tab 与重拍已选 tab 都进这里（UITabBar 的
    /// didSelect 对已选 item 的再次点按同样回调，分段器时代靠
    /// begin/endTracking 补的重拍路径不再需要）。重拍判定看
    /// currentPage 是否就是该 tab 的页——selectedItem=nil 态
    /// （搜索／个人主页）点任一 tab 都是切换。两路导航调用与
    /// 旧版完全一致（didTap* → showPage/goTab，showPage 对同页
    /// 自带回顶／刷新分支）；振动口径不变：切换 selection、
    /// 重拍 press，不叠震。
    func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
        let isRetap = (item.tag == 1 && currentPage == .today)
            || (item.tag == 0 && currentPage == .timeline)
            || (item.tag == 2 && currentPage == .me)
        if isRetap {
            BearyHaptics.press()
        } else {
            BearyHaptics.selection()
        }
        switch item.tag {
        case 1: showPage(.today)
        case 0: didTapTimeline()
        case 2: didTapMe()
        default: break
        }
        // 点按时 UIKit 已先把被点 item 设为 selected；导航若被拦
        // （两栏编辑器内嵌中 showPage 早退）selectedItem 会与
        // currentPage 不一致。异步以 currentPage 为准同步一次兜底：
        // 正常切换时 showPage 已同步过，这里是 no-op。
        DispatchQueue.main.async { [weak self] in self?.updateTabSelection() }
    }
}
