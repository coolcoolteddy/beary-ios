import UIKit

enum BearyPhoneDock {
    static func inline(width: CGFloat, safeWidth: CGFloat, phone: Bool) -> Bool {
        phone && width == 320 && safeWidth == width
    }
    static let bar: CGFloat = 160
    static let button: CGFloat = 50
    static let trailing: CGFloat = 15
}

// 底栏官方 UITabBar 原型（Li 2026-12-19 同意原型）：独立 UITabBar
// （不用 UITabBarController）替换分段器，252×80 居中（胶囊约 200×58）（系统胶囊约 200 宽，见下）、两 item 纯图标
// 无标题。本文件只管 tab bar 本体的建置与外观，不依赖容器 VC，
// 以便 BearyCoreTests 直接编入验证排布／纯图标／selectedItem=nil；
// 导航、重拍与选中同步在 BearyChromeBottomBar。
//
// 图标双状态：未选描边版次级灰、选中填色版墨色（浅色黑、深色
// 纯白，与分段器时代同值）。选中图走 template + appearance
// selected.iconColor/tintColor 动态色；未选图由调用方把次级灰
// 烘进图（alwaysOriginal）——模拟器截图实测（2026-12-19 原型）
// iOS 26 独立 tab bar 的 appearance normal.iconColor 与
// unselectedItemTintColor 都不生效，未选图标被染成近墨色，
// 烘灰是唯一确定路径（深浅切换时调用方重烘，见
// BearyChromeBottomBar.refreshBottomTabIcons）。
// 两张填色图本就是单色剪影 alpha 蒙版（资产 template-rendering-intent
// 已是 template），template 化不丢细节。

enum BearyBottomTabBar {

    /// 两项画布宽 64，今天／日记／回顾三项画布宽 52。iOS 26 独立
    /// tab bar 胶囊按内容定宽，itemWidth/itemSpacing/imageInsets
    /// 实测全被忽略（2026-12-19 探针），只有栏框宽与图标画布宽
    /// 能撑：栏框 252＋画布 64 时两钮各 104、图标中心距正好 96
    /// （与分段器时代同距），胶囊约 200 宽（旧 192，每侧多 4）；
    /// 栏框 192 时胶囊只剩约 142、间距 67。图标本体仍 24 不放大。
    static func iconCanvasWidth(itemCount: Int) -> CGFloat { itemCount == 2 ? 64 : 52 }

    /// 把 24pt 图标居中垫进 iconCanvasWidth 宽透明画布；
    /// 渲染模式原样保留（未选烘灰 alwaysOriginal、选中 template）。
    /// 画布高不垫：垫高实测被系统忽略、胶囊高不变（2026-12-19
    /// 垫到 46 截图像素与不垫逐点相同），胶囊高改由栏框高撑，
    /// 见 BearyChromeMetrics.bottomBarHeight。
    static func paddedIcon(_ image: UIImage, itemCount: Int) -> UIImage {
        let size = CGSize(width: iconCanvasWidth(itemCount: itemCount), height: image.size.height)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = max(image.scale, 1)
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(at: CGPoint(x: (size.width - image.size.width) / 2, y: 0))
        }
        return rendered.withRenderingMode(image.renderingMode)
    }

    /// 一个 tab 的图标对与读屏名：描边版（未选，调用方已烘次级灰）、
    /// 填色版（选中，template）、
    /// VoiceOver 名（标题恒 nil，名字只走 accessibilityLabel）。
    struct ItemSpec {
        let outline: UIImage
        let filled: UIImage
        let name: String
    }

    /// 选中图标墨色：浅色黑、深色纯白（与旧静态换图烘色同值；
    /// 不用 BearyColors.ink——其深色是 0.92 白，选中图标会比旧版淡）。
    static var selectedIconColor: UIColor {
        UIColor { trait in trait.userInterfaceStyle == .dark ? .white : .black }
    }

    static func make(items specs: [ItemSpec]) -> UITabBar {
        let tabBar = UITabBar()
        // 所有 item 等分；不用 automatic——iPad 上 automatic 会居中
        // 收窄、排布不可控。尺寸撑法见 iconCanvasWidth。
        tabBar.itemPositioning = .fill
        tabBar.items = specs.enumerated().map { index, spec in
            let item = UITabBarItem(title: nil,
                                    image: paddedIcon(spec.outline, itemCount: specs.count),
                                    selectedImage: paddedIcon(spec.filled.withRenderingMode(.alwaysTemplate),
                                                              itemCount: specs.count))
            item.tag = index
            item.accessibilityLabel = spec.name
            return item
        }
        tabBar.selectedItem = tabBar.items?.first

        // 外观全走系统默认底（iOS 26 液态玻璃／低版本系统毛玻璃），
        // 只定图标双色；选中指示（水珠）不设 selectionIndicatorImage、
        // 不自绘，完全用系统那一层。standard 与 scrollEdge 同一份：
        // 独立 tab bar 没有关联滚动视图，scrollEdge 态何时生效不确定，
        // 两份同值保证任何态下底色一致、不透出衬底。
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        for layout in [appearance.stackedLayoutAppearance,
                       appearance.inlineLayoutAppearance,
                       appearance.compactInlineLayoutAppearance] {
            layout.normal.iconColor = BearyColors.gray
            layout.selected.iconColor = selectedIconColor
        }
        tabBar.standardAppearance = appearance
        tabBar.scrollEdgeAppearance = appearance
        // tintColor 只染选中 template 图（未选图已烘灰、
        // alwaysOriginal 不受 tint 影响）；unselectedItemTintColor
        // 实测不生效，不设。
        tabBar.tintColor = selectedIconColor
        return tabBar
    }
}
