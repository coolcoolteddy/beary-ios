import UIKit

// 底栏只留官方分段器本体（Li 2026-12-14 定 B 方案）：玻璃衬底＋高光拉伸、
// 水珠跟手填色覆盖层、渐进模糊垫三层自绘全部拆除，选中填色改静态换图。

extension BearyChromeViewController {

    /// 底栏选中格底色（系统指示器的 selectedSegmentTintColor）。
    static var bottomSelectedTintColor: UIColor {
        UIColor { trait in
            if trait.userInterfaceStyle == .dark {
                return BearyColors.bg.withAlphaComponent(0.52).resolvedColor(with: trait)
            }
            return UIColor.black.withAlphaComponent(0.12)
        }
    }

    /// 底栏段图标静态填色：选中段换填色版、未选段描边版，noSegment
    /// 两段全描边。填色版颜色烘进图里（浅色黑、深色纯白，与系统选中
    /// 描边同色同浓度），不走分段器 tintColor——tintColor 已定次级灰
    /// 管未选段，烘色才不会被它带偏。拖动过程中填色不跟手裁剪，
    /// 落段（valueChanged）与程序化同步（updateTabSelection）时换图，
    /// 是拆自绘层的预期取舍。深浅切换时由 traitCollectionDidChange
    /// 重调本函数重烘颜色。
    func refreshBottomSegmentIcons() {
        guard let seg = bottomSegmented else { return }
        let selected = seg.selectedSegmentIndex
        for index in 0..<2 {
            if index == selected {
                let filled = segmentIcon(named: tabFilledIcons[index],
                                         officialFallback: tabFilledIcons[index])
                let ink = UIColor { trait in
                    trait.userInterfaceStyle == .dark ? .white : .black
                }
                seg.setImage(filled.withTintColor(ink, renderingMode: .alwaysOriginal),
                             forSegmentAt: index)
            } else {
                let pair = tabOutlineIcons[index]
                seg.setImage(segmentIcon(named: pair.0, officialFallback: pair.1),
                             forSegmentAt: index)
            }
        }
    }

    /// 底栏选中态：分段器选段与 currentPage 双向同步。当前页不是 tab（搜索 /
    /// 个人主页）时选段置 noSegment，对应旧“全部灰色、无 pill”口径。
    /// 程序化设 selectedSegmentIndex 不发 valueChanged，不会与点按手势重入。
    func updateTabSelection() {
        guard let seg = bottomSegmented else { return }
        let index: Int
        switch currentPage {
        case .timeline: index = 0
        case .me: index = 1
        default: index = UISegmentedControl.noSegment
        }
        if seg.selectedSegmentIndex != index {
            seg.selectedSegmentIndex = index
            refreshBottomSegmentIcons()
        }
        // 时间线抽屉入口只在时间线页显示（其他页没有抽屉）；左边缘手势同口径开关。
        if let drawerMenuButton = drawerMenuButton { BearyMotion.setHidden(currentPage != .timeline, on: drawerMenuButton) }
        drawerEdgePan?.isEnabled = currentPage == .timeline
    }
}
