import UIKit
import XCTest

/// 底栏官方 UITabBar 原型验证（Li 2026-12-19 同意原型）：独立
/// UITabBar 本体在 252×80 下的两 item 排布、纯图标无标题＋读屏名、
/// selectedItem=nil 置空与恢复、已选 item 再点 delegate 回调、
/// appearance 双色深浅解析。工厂文件 BearyBottomTabBar.swift 直接
/// 编入本 target（不依赖容器 VC）；导航接线不在此测。
final class BearyBottomTabBarTests: XCTestCase {
    func testPhoneDockLimits() {
        XCTAssertTrue(BearyPhoneDock.inline(width: 320, safeWidth: 320, phone: true))
        XCTAssertFalse(BearyPhoneDock.inline(width: 320, safeWidth: 320, phone: false))
        XCTAssertFalse(BearyPhoneDock.inline(width: 320, safeWidth: 300, phone: true))
        XCTAssertFalse(BearyPhoneDock.inline(width: 393, safeWidth: 393, phone: true))
        XCTAssertEqual((320 - BearyPhoneDock.bar) / 2 - BearyPhoneDock.button - BearyPhoneDock.trailing, 15)
    }


    private final class DelegateRecorder: NSObject, UITabBarDelegate {
        var selectedTags: [Int] = []
        func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
            selectedTags.append(item.tag)
        }
    }

    private func dummyIcon() -> UIImage {
        let size = CGSize(width: 24, height: 24)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func makeTabBar() -> UITabBar {
        let icon = dummyIcon()
        return BearyBottomTabBar.make(items: [
            BearyBottomTabBar.ItemSpec(outline: icon, filled: icon, name: "timeline-name"),
            BearyBottomTabBar.ItemSpec(outline: icon, filled: icon, name: "review-name"),
        ])
    }

    /// 纯图标无标题、每 item 一读屏名、双图 template、tag 顺序。
    func testPureIconItemsWithAccessibilityNames() {
        let tabBar = makeTabBar()
        XCTAssertEqual(tabBar.itemPositioning, .fill)
        XCTAssertEqual(tabBar.items?.count, 2)
        XCTAssertEqual(tabBar.items?[0].title, nil)
        XCTAssertEqual(tabBar.items?[1].title, nil)
        XCTAssertEqual(tabBar.items?[0].accessibilityLabel, "timeline-name")
        XCTAssertEqual(tabBar.items?[1].accessibilityLabel, "review-name")
        XCTAssertEqual(tabBar.items?[0].tag, 0)
        XCTAssertEqual(tabBar.items?[1].tag, 1)
        for item in tabBar.items ?? [] {
            // 未选图原样保留（调用方烘灰 alwaysOriginal），
            // 选中图 template 走动态墨色。
            XCTAssertEqual(item.selectedImage?.renderingMode, .alwaysTemplate)
        }
        XCTAssertTrue(tabBar.selectedItem === tabBar.items?.first)
    }

    func testThreeTabCanvasAndTouchTargetsAt252x80() {
        let names = ["today-name", "timeline-name", "review-name"]
        let icon = dummyIcon()
        let bar = BearyBottomTabBar.make(items: names.map {
            BearyBottomTabBar.ItemSpec(outline: icon.withRenderingMode(.alwaysOriginal), filled: icon, name: $0)
        })
        let recorder = DelegateRecorder()
        bar.delegate = recorder
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        bar.frame = CGRect(x: 70, y: 700, width: 252, height: 80)
        window.addSubview(bar)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        bar.layoutIfNeeded()
        let frames = uniqueItemFrames(in: bar)
        XCTAssertEqual(frames.count, 3)
        guard frames.count == 3, let items = bar.items, items.count == 3 else { return }
        let rtl = bar.effectiveUserInterfaceLayoutDirection == .rightToLeft
        for (index, item) in items.enumerated() {
            XCTAssertEqual(item.tag, index)
            XCTAssertEqual(item.accessibilityLabel, names[index])
            XCTAssertEqual(item.image?.size, CGSize(width: 52, height: 24))
            XCTAssertEqual(item.selectedImage?.size, CGSize(width: 52, height: 24))
            XCTAssertEqual(item.selectedImage?.renderingMode, .alwaysTemplate)
            let frame = frames[rtl ? 2 - index : index]
            let target = frame.intersection(bar.bounds)
            XCTAssertGreaterThanOrEqual(target.width, 44)
            XCTAssertGreaterThanOrEqual(target.height, 44)
            let before = recorder.selectedTags.count
            tapControls(at: frame, in: bar)
            XCTAssertGreaterThan(recorder.selectedTags.count, before)
            XCTAssertEqual(recorder.selectedTags.last, index)
        }
        XCTAssertEqual(frames[1].midX, bar.bounds.midX, accuracy: 2)
    }

    /// selectedItem=nil（对应旧 noSegment）可置空、可恢复选中。
    func testSelectedItemNilAndRestore() {
        let tabBar = makeTabBar()
        tabBar.selectedItem = nil
        XCTAssertNil(tabBar.selectedItem)
        tabBar.selectedItem = tabBar.items?[1]
        XCTAssertTrue(tabBar.selectedItem === tabBar.items?[1])
        tabBar.selectedItem = nil
        XCTAssertNil(tabBar.selectedItem)
    }

    /// appearance 双色：未选次级灰、选中浅黑深白（动态色解析核对）。
    func testAppearanceIconColors() {
        let tabBar = makeTabBar()
        let stacked = tabBar.standardAppearance.stackedLayoutAppearance
        let light = UITraitCollection(userInterfaceStyle: .light)
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        XCTAssertEqual(stacked.normal.iconColor?.resolvedColor(with: light),
                       BearyColors.gray.resolvedColor(with: light))
        XCTAssertEqual(stacked.normal.iconColor?.resolvedColor(with: dark),
                       BearyColors.gray.resolvedColor(with: dark))
        XCTAssertEqual(stacked.selected.iconColor?.resolvedColor(with: light),
                       UIColor.black.resolvedColor(with: light))
        XCTAssertEqual(stacked.selected.iconColor?.resolvedColor(with: dark),
                       UIColor.white.resolvedColor(with: dark))
        XCTAssertNotNil(tabBar.scrollEdgeAppearance)
    }

    /// 252×80 下两 item 按钮排布：两钮等宽、中心对称于栏心、
    /// 图标中心距 96（与分段器时代同距，Li 2026-12-19 要求）；
    /// 精确帧（换算到 tab bar 坐标）打印到测试日志作证据。
    func testLayoutAt252x80() {
        let tabBar = makeTabBar()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        tabBar.frame = CGRect(x: 70, y: 700, width: 252, height: 80)
        window.addSubview(tabBar)
        window.makeKeyAndVisible()
        tabBar.layoutIfNeeded()

        let controls = itemButtons(in: tabBar)
        for control in controls {
            let converted = control.convert(control.bounds, to: tabBar)
            let icons = imageViews(in: control).map {
                NSCoder.string(for: $0.convert($0.bounds, to: tabBar))
            }
            print("TABBAR_PROTO control class=\(type(of: control)) frame=\(NSCoder.string(for: converted)) label=\(control.accessibilityLabel ?? "nil") traits=\(control.accessibilityTraits.rawValue) icons=\(icons)")
        }
        print("TABBAR_PROTO a11y elements=\(String(describing: tabBar.accessibilityElements)) count=\(tabBar.accessibilityElementCount())")
        for i in 0..<tabBar.accessibilityElementCount() {
            if let el = tabBar.accessibilityElement(at: i) as? NSObject {
                print("TABBAR_PROTO a11y[\(i)] class=\(type(of: el)) label=\(el.accessibilityLabel ?? "nil") traits=\(el.accessibilityTraits.rawValue) frame=\(NSCoder.string(for: el.accessibilityFrame))")
            }
        }
        let frames = uniqueItemFrames(in: tabBar)
        print("TABBAR_PROTO unique frames=\(frames.map { NSCoder.string(for: $0) })")
        XCTAssertEqual(frames.count, 2)
        guard frames.count == 2 else { return }
        XCTAssertEqual(frames[0].width, frames[1].width, accuracy: 1)
        XCTAssertEqual(frames[0].midX + frames[1].midX, 252, accuracy: 2)
        XCTAssertEqual(frames[1].midX - frames[0].midX, 96, accuracy: 2)
        XCTAssertGreaterThanOrEqual(frames[0].width, 44)
        XCTAssertGreaterThanOrEqual(frames[0].height, 44)
    }

    /// 已选 item 再点：delegate didSelect 仍回调（重拍路径根基）。
    /// 经 item 位置上全部控件的 touchUpInside 动作模拟点按；
    /// 若系统按钮不走 target-action，本条会红——那本身就是
    /// 原型要核的证据（改走截图 UI 点按或真机核）。
    func testRetapSelectedItemFiresDelegate() {
        let tabBar = makeTabBar()
        let recorder = DelegateRecorder()
        tabBar.delegate = recorder
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        tabBar.frame = CGRect(x: 70, y: 700, width: 252, height: 80)
        window.addSubview(tabBar)
        window.makeKeyAndVisible()
        tabBar.layoutIfNeeded()

        let frames = uniqueItemFrames(in: tabBar)
        XCTAssertEqual(frames.count, 2)
        guard frames.count == 2 else { return }
        // 先切到第二个 item，再点已选的第二个（重拍）。
        tapControls(at: frames[1], in: tabBar)
        print("TABBAR_PROTO after switch tap tags=\(recorder.selectedTags) selected=\(tabBar.selectedItem?.tag ?? -1)")
        let afterSwitchCount = recorder.selectedTags.count
        tapControls(at: frames[1], in: tabBar)
        XCTAssertGreaterThan(recorder.selectedTags.count, afterSwitchCount)
        print("TABBAR_PROTO after retap tags=\(recorder.selectedTags) selected=\(tabBar.selectedItem?.tag ?? -1)")
        // 同一 item 有两个同帧 _UITabButton 都响应动作（真机触摸
        // 只命中最上层一个、回调一次）；此处断言两拍都回调且
        // tag 恒为 1，第二拍（重拍）确实新增回调。
        XCTAssertFalse(recorder.selectedTags.isEmpty)
        XCTAssertTrue(recorder.selectedTags.allSatisfy { $0 == 1 })
    }

    // MARK: - 私有层级探查（只读帧与标签，不依赖类名）

    private func itemButtons(in tabBar: UITabBar) -> [UIControl] {
        var found: [UIControl] = []
        func walk(_ view: UIView) {
            for sub in view.subviews {
                if let control = sub as? UIControl, control.bounds.width > 0 {
                    found.append(control)
                }
                walk(sub)
            }
        }
        walk(tabBar)
        return found.sorted { $0.frame.minX < $1.frame.minX }
    }

    /// item 钮去重帧：iOS 26 玻璃层级下同一 item 可能有嵌套的
    /// 两个控件同帧，按换算到 tab bar 坐标的帧去重后应剩两钮。
    private func uniqueItemFrames(in tabBar: UITabBar) -> [CGRect] {
        var frames: [CGRect] = []
        for control in itemButtons(in: tabBar) {
            let converted = control.convert(control.bounds, to: tabBar)
            if !frames.contains(where: { abs($0.minX - converted.minX) < 1 && abs($0.width - converted.width) < 1 }) {
                frames.append(converted)
            }
        }
        return frames.sorted { $0.minX < $1.minX }
    }

    private func tapControls(at frame: CGRect, in tabBar: UITabBar) {
        for control in itemButtons(in: tabBar) {
            let converted = control.convert(control.bounds, to: tabBar)
            if abs(converted.midX - frame.midX) < 1 {
                control.sendActions(for: .touchUpInside)
            }
        }
    }

    private func imageViews(in view: UIView) -> [UIImageView] {
        var found: [UIImageView] = []
        func walk(_ v: UIView) {
            for sub in v.subviews {
                if let iv = sub as? UIImageView { found.append(iv) }
                walk(sub)
            }
        }
        walk(view)
        return found
    }
}
