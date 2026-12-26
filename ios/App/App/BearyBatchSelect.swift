import UIKit

// ===== 批量多选（长按进入、点按勾选）=====
// 统一选择模式：长按卡片进入（该卡选中），点按勾选/取消，滑动只滚动，
// 顶部黑胶囊计数 + 全选动态图标，底部悬浮胶囊操作条。选中卡右移露
// 选中图标、未选卡不动（Li 2026-12-13 纠正），不改各页 cell 布局。
// 接入方提供：条目列、可见行 frame、操作列与执行回调；离开页面清空选择。

/// 多选右移落点：表格行须把右移加在 contentView 内层视图上——
/// UITableView 滑动时重写 cell.frame，frame setter 按 transform
/// 反推 center 抵消右移，卡片滑着滑着回原位而 transform 仍是
/// 让位量（151 反馈 #13）。内层视图由约束定位、表格不碰，
/// transform 稳定保留。勾选圈仍挂行本体，不随卡右移。
/// 未遵循的行（stack 页行视图，约束定位）右移直接加行本体。
protocol BearyBatchShiftable: AnyObject {
    var batchShiftViews: [UIView] { get }
}

struct BearyBatchAction {
    let key: String
    let title: String
    let iconName: String
    var isDestructive: Bool = false
}

final class BearyBatchSelectController: NSObject, UIGestureRecognizerDelegate {

    struct Config {
        var actions: [BearyBatchAction]
        var allowsSelectAll: Bool
        /// 当前可选条目 id 列（顺序即列表顺序）。
        var allIds: () -> [String]
        /// 可见行：id + 在宿主 view 坐标系的 frame。
        var visibleRows: () -> [(String, CGRect, UIView?)]
        /// 执行操作；completion(true) 后退出选择模式，false 保留选择。
        var onAction: (String, [String], @escaping (Bool) -> Void) -> Void
        var onActiveChanged: ((Bool) -> Void)?
    }

    private weak var host: UIViewController?
    private let config: Config
    private(set) var isActive = false
    /// 覆盖层代次：退出淡出与重进竞态时旧 completion 不摘新栏。
    private var overlayGeneration = 0
    // Dynamic Type rebuilds the overlay but not the selection.
    private var selectionGeneration = UUID()
    private var isExecuting = false
    private var selected = BearyBatchSelection()

    /// Hosts call this when publishing a new list, including offscreen changes.
    /// Do not enumerate the whole timeline in the display link.
    private var pendingSource: UUID?
    func scheduleSourceChange() {
        guard ownsGlobalSelection, pendingSource != selectionGeneration else { return }
        let activation = selectionGeneration
        pendingSource = activation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingSource == activation else { return }
            self.pendingSource = nil
            if self.selectionGeneration == activation { self.sourceDidChange() }
        }
    }

    private func sourceDidChange() {
        guard ownsGlobalSelection, !isExecuting else { return }
        selected.retain(Set(config.allIds()))
        lastLayoutSignature = nil
        updateChrome()
    }

    private let topBar = UIView()
    private let cancelButton = UIButton(type: .system)
    private let countPill = UILabel()
    /// 计数胶囊影宿主：label 本体不接影子层（文字在 layer contents、
    /// 影子层在其上会压字），影挂透明容器、label 钉满容器。
    private let countPillHost = UIView()
    private let selectAllButton = UIButton(type: .system)
    private let selectAllIcon = UIView()
    private let selectAllLines = UIImageView()
    private let selectAllBoxes = UIImageView()
    private var selectAllChecks: [UIImageView] = []
    private var lastAllSelected: Bool?
    private var lastAnnouncedCount: Int?
    private var entryActionEntryIds: [ObjectIdentifier: String] = [:]
    private var originalTraits: [ObjectIdentifier: UIAccessibilityTraits] = [:]
    private let actionBar = UIView()
    private var actionButtons: [UIButton] = []
    private var checkViews: [String: UIView] = [:]
    private var refreshLink: CADisplayLink?
    /// 上一帧 layoutChecks 签名（性能口径批 20）：可见行 id/视图/
    /// 右移量/选中态无变化时早退，不逐帧重排勾选圈＋bringSubview。
    private var lastLayoutSignature: Int?
    /// 勾选圈标记：圈挂在可复用行内，复用后靠标记认领孤儿圈清掉。
    private static let checkViewTag = 0xBEA12
    /// displayLink 强持有 target，弱代理防控制器被 link 吊住不释放。
    private final class RefreshTarget {
        weak var owner: BearyBatchSelectController?
        @objc func tick() { owner?.layoutChecks() }
    }
    private let refreshTarget = RefreshTarget()
    /// 任一多选控制器是否在多选态：时间线/九宫格实况长按凭此让位，
    /// 多选态长按不播实况、点选不被抬手压制窗吞掉。
    private static weak var activeSelector: BearyBatchSelectController?
    private static var activeActivation: UUID?
    static var isAnyActive: Bool { activeSelector?.ownsGlobalSelection == true }

    /// The local overlay and the app-wide interceptor/bar gate are owned
    /// by one exact activation, never a last-writer-wins global Bool.
    private var ownsGlobalSelection: Bool {
        isActive && Self.activeSelector === self && Self.activeActivation == selectionGeneration
    }
    private var entryGesture: UILongPressGestureRecognizer?
    private var tapGesture: UITapGestureRecognizer?
    /// 多选态卡片右移让位量：勾选圈落在卡片外侧左侧留白区（预览 v3）。
    private let rowShift: CGFloat = 42
    /// 操作条单行高／计数胶囊固定高，L1 影形圆角取各自半高。
    /// AX 大字号（N1）：操作钮改两行三列，条高按行数算（行高同单行档），
    /// 圆角改 groupedCard 不再全圆药丸；非 AX 保持单行药丸原样。
    private let actionBarHeight: CGFloat = 60
    private var actionBarHeightConstraint: NSLayoutConstraint?
    private var actionBarIsAccessibilityLayout: Bool?
    private var actionBarRowCount: Int {
        guard actionBarIsAccessibilityLayout == true, config.actions.count > 3 else { return 1 }
        return (config.actions.count + 2) / 3
    }
    private let countPillHeight: CGFloat = 28
    /// L1 影跟随缓存：layoutChecks 逐帧跑，只在尺寸／深浅真变时重算，
    /// 不逐帧重建 shadowPath。
    private var shadowedActionBarSize: CGSize = .zero
    private var shadowedStyle: UIUserInterfaceStyle = .unspecified
    private let shiftedViews = NSHashTable<UIView>.weakObjects()
    /// 多选态行触摸接管（2026-12-22 Li 真机：多选点引用卡进了详情，
    /// 返回后顶/底栏与多选条合并）：激活期间可见行整行禁触摸，点选只走
    /// host 手势、滚动只走 scrollView 本体 pan，卡内引用/标签/回应/更多
    /// 等入口不再逐个漏守卫。原值弱键记一次，退出按原值恢复并清表。
    private let rowInteractionOriginals = NSMapTable<UIView, NSNumber>.weakToStrongObjects()

    init(host: UIViewController, config: Config) {
        self.host = host
        self.config = config
        super.init()
        refreshTarget.owner = self
    }

    /// 长按入口（2026-12-13 Li 定 v3）：默认无「选择」按钮，
    /// 长按任意卡片进入多选且该卡选中。宿主 install 时调用一次。
    func installEntryGesture() {
        guard entryGesture == nil, let host = host else { return }
        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(handleEntryLongPress(_:)))
        gesture.minimumPressDuration = 0.45
        gesture.delegate = self
        host.view.addGestureRecognizer(gesture)
        entryGesture = gesture
        // VoiceOver 无长按入口，补自定义操作进多选。挂 host.view 不可达
        // （非 accessibility element），改挂到可见行上，VO 开启时定时补挂新行。
        refreshAccessibilityEntry()
        accessibilityTimer?.invalidate()
        accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard UIAccessibility.isVoiceOverRunning else { return }
            self?.refreshAccessibilityEntry()
        }
    }

    private var accessibilityTimer: Timer?

    deinit {
        accessibilityTimer?.invalidate()
        refreshLink?.invalidate()
        // A departing controller may lose its weak slot before teardown.
        // An asynchronous cleanup must not release a replacement token.
        if isActive {
            let activation = selectionGeneration
            DispatchQueue.main.async {
                guard BearyBatchSelectController.activeSelector == nil, BearyBatchSelectController.activeActivation == activation else { return }
                BearyBatchSelectController.activeActivation = nil
                BearyAccessibilityActivate.interceptor = nil
                if SceneDelegate.chrome?.currentPage != .search {
                    SceneDelegate.chrome?.setBarsVisible(true, animated: true)
                }
            }
        }
    }

    /// 行内可激活元素：合并朗读元素/整行 Activate 视图。入口动作与
    /// 选中态都挂它们身上，挂 rowView 本体（非元素）读屏够不着。
    private func activateElements(in rowView: UIView) -> [UIView] {
        var result: [UIView] = []
        func walk(_ view: UIView) {
            if view is BearyActivateView || view is BearyActivateStackView
                || view is BearyActivateLabel {
                result.append(view)
                return
            }
            for subview in view.subviews { walk(subview) }
        }
        walk(rowView)
        if result.isEmpty, rowView.isAccessibilityElement { result = [rowView] }
        return result
    }

    private func refreshAccessibilityEntry() {
        guard !isActive else { return }
        for (entryId, _, rowView) in config.visibleRows() {
            guard let rowView = rowView else { continue }
            for element in activateElements(in: rowView) {
                // cell 复用后同一元素换了篇，入口动作须按新 entryId 重挂
                // （旧闭包预选的是上一行）；同篇不重复挂，防转子每秒重置。
                guard entryActionEntryIds[ObjectIdentifier(element)] != entryId else { continue }
                entryActionEntryIds[ObjectIdentifier(element)] = entryId
                let name = NSLocalizedString("batch.select", comment: "")
                let actions = (element.accessibilityCustomActions ?? []).filter { $0.name != name }
                element.accessibilityCustomActions = actions + [UIAccessibilityCustomAction(
                    name: name) { [weak self] _ in
                    guard let self = self, !self.isActive else { return false }
                    self.activate(preselecting: entryId)
                    return true
                }]
            }
        }
    }

    /// 多选态选中读法：元素补 button＋selected trait 与已选/未选值，
    /// 双击经 Activate 拦截器勾选（与点按同一 toggle）。
    private func refreshAccessibilitySelection(rows: [(String, CGRect, UIView?)]) {
        for (entryId, _, rowView) in rows {
            guard let rowView = rowView else { continue }
            for element in activateElements(in: rowView) {
                if originalTraits[ObjectIdentifier(element)] == nil {
                    originalTraits[ObjectIdentifier(element)] = element.accessibilityTraits
                }
                var traits = element.accessibilityTraits
                traits.insert(.button)
                if selected.contains(entryId) { traits.insert(.selected) } else { traits.remove(.selected) }
                element.accessibilityTraits = traits
                element.accessibilityValue = NSLocalizedString(
                    selected.contains(entryId) ? "tag_picker.selected" : "tag_picker.unselected",
                    comment: "")
            }
        }
    }

    private func clearAccessibilitySelection() {
        for (_, _, rowView) in config.visibleRows() {
            guard let rowView = rowView else { continue }
            for element in activateElements(in: rowView) {
                if let traits = originalTraits[ObjectIdentifier(element)] {
                    element.accessibilityTraits = traits
                }
                element.accessibilityValue = nil
            }
        }
        originalTraits.removeAll()
    }

    @objc private func handleEntryLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard !isActive, gesture.state == .began, let host = host else { return }
        let point = gesture.location(in: host.view)
        guard let entryId = rowId(at: point) else { return }
        BearyHaptics.medium()
        activate(preselecting: entryId)
    }

    func activate(preselecting entryId: String? = nil) {
        guard !isActive, let host = host else { return }
        // Handoff removes the old bars, dim, shifts, checks and touch gate
        // synchronously before the replacement can bind the same rows.
        if let entryId, entryId.isEmpty || !config.allIds().contains(entryId) { return }
        if let previous = Self.activeSelector, previous !== self {
            guard !previous.isExecuting else { return }
            previous.deactivate(replacing: true)
        }
        guard Self.activeSelector == nil else { return }
        isActive = true
        selectionGeneration = UUID()
        isExecuting = false
        Self.activeSelector = self
        Self.activeActivation = selectionGeneration
        let activation = selectionGeneration
        selected.removeAll()
        if let entryId = entryId, !entryId.isEmpty {
            selected.insert(entryId)
        }
        lastAllSelected = nil
        lastAnnouncedCount = selected.count
        BearyAccessibilityActivate.interceptor = { [weak self] view in
            guard let self = self, self.ownsGlobalSelection,
                  self.selectionGeneration == activation else { return false }
            for (entryId, _, rowView) in self.config.visibleRows() {
                guard let rowView = rowView else { continue }
                if view === rowView || view.isDescendant(of: rowView) {
                    self.toggle(entryId)
                    return true
                }
            }
            return false
        }
        buildOverlay(in: host.view)
        installGestures(in: host.view)
        // 进多选先清可见行横向残留（复用/左滑/入场动画留下的 tx），
        // 再从原位动画右移选中卡；残留不先清，未选卡会停在屏外左侧。
        for (_, _, rowView) in config.visibleRows() {
            guard let rowView = rowView else { continue }
            for view in [rowView] + shiftViews(for: rowView) where view.transform.tx != 0 {
                var target = view.transform
                target.tx = 0
                view.transform = target
            }
        }
        shiftedViews.removeAllObjects()
        enforceRowInteractionGate()
        applyRowShift(animated: true)
        // 逐帧同步（2026-12-14 真机：原 0.12s Timer 在 .default 模式，
        // 滚动 tracking 中停摆，勾选圈冻结压错行、复用 cell 带旧右移
        // 漂移）；CADisplayLink .common 模式滚动中也跑，逐帧纠正右移。
        let link = CADisplayLink(target: refreshTarget, selector: #selector(RefreshTarget.tick))
        // 勾选圈挂行内随滚动同帧移动，逐帧只需纠正新滚入/复用行；
        // 30fps 足够且签名早退（性能口径批 20）。不做静止暂停：
        // 暂停后靠手势唤醒不可靠，滚动复用行复位了却无人纠正，
        // 日记回原位仍显勾选（2026-12-20 Li 真机）。多选态才跑。
        link.preferredFramesPerSecond = 30
        link.add(to: .main, forMode: .common)
        refreshLink = link
        lastLayoutSignature = nil
        updateChrome()
        // 多选操作条与容器底栏同占底部（Li 2026-12-13 真机：底栏挡住
        // 底部选择区域）：容器直属页（时间线/搜索）进多选先藏顶栏、
        // 底栏与悬浮 + 给操作条让位；弹窗页的栏在弹窗后，不碰。
        if host.parent === SceneDelegate.chrome {
            SceneDelegate.chrome?.setBarsVisible(false, animated: true)
        }
        config.onActiveChanged?(true)
        UIAccessibility.post(notification: .announcement,
                             argument: NSLocalizedString("batch.mode_on", comment: ""))
    }

    func deactivate() {
        deactivate(replacing: false)
    }

    private func deactivate(replacing: Bool) {
        guard isActive else { return }
        let activation = selectionGeneration
        isActive = false
        selectionGeneration = UUID()
        isExecuting = false
        config.onActiveChanged?(false)
        lastAnnouncedCount = nil
        clearAccessibilitySelection()
        let releasesGlobal = Self.activeSelector === self && Self.activeActivation == activation
        if releasesGlobal {
            Self.activeSelector = nil
            Self.activeActivation = nil
            BearyAccessibilityActivate.interceptor = nil
        }
        selected.removeAll()
        refreshLink?.invalidate()
        refreshLink = nil
        restoreRowInteractionGate()
        if let tapGesture = tapGesture { host?.view.removeGestureRecognizer(tapGesture) }
        tapGesture = nil
        removeRowShift(animated: !replacing)
        // 淡出中栏不可点（旧写法 allowUserInteraction＋钮未禁用，
        // 退出动画里还能点完成/操作）；重进时 buildOverlay 恢复。
        topBar.isUserInteractionEnabled = false
        actionBar.isUserInteractionEnabled = false
        overlayGeneration += 1
        let generation = overlayGeneration
        // 动效叠加修复（2026-12-21）：顶栏/操作条退出只淡出、不再
        // 上/下滑——与行左移复位、底栏恢复同 normal 档同曲线，
        // 收敛为同钟单转场（进场同口径，见 buildOverlay）。
        // 勾选圈随行同块淡出，不再瞬时消失；动画中重新进入多选时
        // 完成回调不摘新覆盖层（代次守卫），圈由 layoutChecks 接管。
        // 孤儿圈（淡出中被摘出字典、或随复用行串走）一并收集淡出，
        // 只清字典会留勾选态在已复位的行上。
        var fadingChecks = Array(checkViews.values)
        for (_, _, rowView) in config.visibleRows() {
            for orphan in rowView?.subviews.filter({ $0.tag == Self.checkViewTag }) ?? []
            where !fadingChecks.contains(where: { $0 === orphan }) {
                fadingChecks.append(orphan)
            }
        }
        if !replacing, BearyMotion.animated(true), topBar.window != nil {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                self.topBar.alpha = 0
                self.actionBar.alpha = 0
                for view in fadingChecks { view.alpha = 0 }
            }, completion: { [weak self] _ in
                guard let self = self, !self.isActive, self.overlayGeneration == generation else { return }
                self.topBar.removeFromSuperview()
                self.actionBar.removeFromSuperview()
                self.topBar.alpha = 1
                self.actionBar.alpha = 1
                for view in fadingChecks { view.removeFromSuperview() }
                self.checkViews.removeAll()
            })
        } else {
            topBar.removeFromSuperview()
            actionBar.removeFromSuperview()
            topBar.alpha = 1
            actionBar.alpha = 1
            for view in fadingChecks { view.removeFromSuperview() }
            checkViews.removeAll()
        }
        // 退出多选恢复容器栏；搜索页本就藏栏（容器切页口径），不误恢复。
        // 不再要求 host 是容器直属页：多选期间 setBarsVisible 仲裁会拦下
        // 一切恢复请求（见 BearyChromeTopBar），退出时须统一恢复一次，
        // 否则弹窗页多选后栏会一直藏着。
        if releasesGlobal, !replacing, Self.activeSelector == nil,
           Self.activeActivation == nil, SceneDelegate.chrome?.currentPage != .search {
            SceneDelegate.chrome?.setBarsVisible(true, animated: true)
        }
    }

    // MARK: - 覆盖层

    private func buildOverlay(in container: UIView) {
        overlayGeneration += 1
        topBar.isUserInteractionEnabled = true
        actionBar.isUserInteractionEnabled = true
        topBar.backgroundColor = BearyColors.alpha(BearyColors.bg, 0.92)
        topBar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(topBar)

        cancelButton.accessibilityIdentifier = "batch.done"
        selectAllButton.accessibilityIdentifier = "batch.all"
        countPill.accessibilityIdentifier = "batch.count"
        cancelButton.setTitle(NSLocalizedString("common.done", comment: ""), for: .normal)
        cancelButton.titleLabel?.font = BearyDynamicType.buttonCompactFont()
        cancelButton.titleLabel?.adjustsFontForContentSizeCategory = true
        cancelButton.titleLabel?.numberOfLines = 0
        cancelButton.setTitleColor(BearyColors.deepOrangeText, for: .normal)
        cancelButton.accessibilityLabel = NSLocalizedString("common.done", comment: "")
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.removeTarget(nil, action: nil, for: .allEvents)
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        topBar.addSubview(cancelButton)

        countPill.font = BearyDynamicType.captionSemiboldFont()
        countPill.adjustsFontForContentSizeCategory = true
        countPill.numberOfLines = 1
        countPill.lineBreakMode = .byTruncatingTail
        countPill.textColor = BearyColors.bg
        countPill.textAlignment = .center
        countPill.translatesAutoresizingMaskIntoConstraints = false
        countPillHost.translatesAutoresizingMaskIntoConstraints = false
        // 胶囊本体色落宿主（2026-12-14 真机：只剩一团灰影、计数不可见，
        // label 本体底色没落出来）；宿主实色圆角裁剪，不再挂 L1 影子层。
        countPillHost.backgroundColor = BearyColors.ink
        countPillHost.layer.cornerRadius = countPillHeight / 2
        countPillHost.layer.masksToBounds = true
        topBar.addSubview(countPillHost)
        countPillHost.addSubview(countPill)
        NSLayoutConstraint.activate([
            countPill.leadingAnchor.constraint(equalTo: countPillHost.leadingAnchor),
            countPill.trailingAnchor.constraint(equalTo: countPillHost.trailingAnchor),
            countPill.topAnchor.constraint(equalTo: countPillHost.topAnchor),
            countPill.bottomAnchor.constraint(equalTo: countPillHost.bottomAnchor),
        ])

        // 全选图标两态（2026-12-13 Li 定，显示当前状态）：未全选=三行线+淡灰空框，
        // 已全选=三行线+每行橙勾。分层资产叠放，切换时橙勾依次缩放淡入/收起。
        selectAllButton.translatesAutoresizingMaskIntoConstraints = false
        selectAllButton.removeTarget(nil, action: nil, for: .allEvents)
        selectAllButton.addTarget(self, action: #selector(selectAllTapped), for: .touchUpInside)
        // removeTarget 会一并清掉按压挂载，每次 build 在其后重挂。
        selectAllButton.bearyAddPressFeedback()
        selectAllButton.isHidden = !config.allowsSelectAll
        topBar.addSubview(selectAllButton)
        selectAllIcon.isUserInteractionEnabled = false
        selectAllIcon.translatesAutoresizingMaskIntoConstraints = false
        selectAllButton.addSubview(selectAllIcon)
        selectAllLines.image = BearyIconImages.image(named: "icon_list_lines", pointSize: 24)
        selectAllLines.tintColor = BearyColors.ink
        selectAllBoxes.image = BearyIconImages.image(named: "icon_list_boxes", pointSize: 24)
        selectAllBoxes.tintColor = BearyColors.gray
        selectAllChecks.forEach { $0.removeFromSuperview() }
        selectAllChecks = ["icon_list_check_1", "icon_list_check_2", "icon_list_check_3"].map { name in
            let view = UIImageView(image: BearyIconImages.image(named: name, pointSize: 24))
            view.tintColor = BearyColors.deepOrangeText
            return view
        }
        for layer in [selectAllLines, selectAllBoxes] + selectAllChecks {
            layer.contentMode = .scaleAspectFit
            layer.translatesAutoresizingMaskIntoConstraints = false
            selectAllIcon.addSubview(layer)
            NSLayoutConstraint.activate([
                layer.leadingAnchor.constraint(equalTo: selectAllIcon.leadingAnchor),
                layer.trailingAnchor.constraint(equalTo: selectAllIcon.trailingAnchor),
                layer.topAnchor.constraint(equalTo: selectAllIcon.topAnchor),
                layer.bottomAnchor.constraint(equalTo: selectAllIcon.bottomAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            selectAllIcon.centerXAnchor.constraint(equalTo: selectAllButton.centerXAnchor),
            selectAllIcon.centerYAnchor.constraint(equalTo: selectAllButton.centerYAnchor),
            selectAllIcon.widthAnchor.constraint(equalToConstant: 24),
            selectAllIcon.heightAnchor.constraint(equalToConstant: 24),
        ])

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            // UI 审查二轮第 34 项：批量顶栏 52 改最小 60（全站顶栏统一），随字长高。
            topBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 60),
            // 等高 999 防约束欠定被 solver 撑高（同抽屉/年度回顾头行根因）。
            { let c = topBar.heightAnchor.constraint(equalToConstant: 60)
              c.priority = UILayoutPriority(999); return c }(),
            countPillHost.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: BearySpace.lg),
            countPillHost.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            countPillHost.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: BearySpace.sm),
            countPillHost.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: -BearySpace.sm),
            countPillHost.heightAnchor.constraint(greaterThanOrEqualToConstant: countPillHeight),
            countPillHost.widthAnchor.constraint(greaterThanOrEqualToConstant: 76),
            // 计数胶囊不压全选钮：右界让到全选钮左侧 8pt，计数文字截断。
            countPillHost.trailingAnchor.constraint(lessThanOrEqualTo: selectAllButton.leadingAnchor, constant: -BearySpace.sm),
            cancelButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -BearySpace.lg),
            cancelButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            cancelButton.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: BearySpace.sm),
            cancelButton.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: -BearySpace.sm),
            cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            selectAllButton.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -BearySpace.sm),
            selectAllButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            selectAllButton.widthAnchor.constraint(equalToConstant: 44),
            selectAllButton.heightAnchor.constraint(equalToConstant: 44),
        ])

        actionBar.backgroundColor = BearyColors.surface1
        // N1：AX 大字号且钮多于 3 个时两行三列；钮少（回收站 2 钮）
        // 单行本就够宽，不硬凑两行留空。
        let accessibilityLayout = container.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            && config.actions.count > 3
        actionBarIsAccessibilityLayout = accessibilityLayout
        // AX 行高加到 76：caption 大字号两行＋图标，60 会截字（互审）。
        let rowHeight: CGFloat = accessibilityLayout ? 76 : actionBarHeight
        let barHeight = rowHeight * CGFloat(actionBarRowCount)
        actionBar.layer.cornerRadius = accessibilityLayout ? BearyCorners.groupedCard : 999
        // 悬浮操作条走 L1 三层暖灰影（2026-12-14 统一口径，旧单层黑影
        // .12/12/4 作废）；影形圆角取半高（AX 两行取 groupedCard）。
        // 尺寸／深浅跟随在 layoutChecks 里按变化重算（本控制器无 layoutSubviews）。
        BearyShadow.applyL1(to: actionBar, cornerRadius: accessibilityLayout ? BearyCorners.groupedCard : actionBarHeight / 2)
        actionBar.translatesAutoresizingMaskIntoConstraints = false
        // 重建（重进多选/字号跨档）先清旧钮栈，防两套钮叠放。
        actionBar.subviews.forEach { $0.removeFromSuperview() }
        container.addSubview(actionBar)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        actionBar.addSubview(stack)
        actionButtons.removeAll()
        var rowStacks: [UIStackView] = []
        func rowStack(at index: Int) -> UIStackView {
            let rowIndex = accessibilityLayout ? index / 3 : 0
            while rowStacks.count <= rowIndex {
                let row = UIStackView()
                row.axis = .horizontal
                row.distribution = .fillEqually
                stack.addArrangedSubview(row)
                rowStacks.append(row)
            }
            return rowStacks[rowIndex]
        }
        for action in config.actions {
            let button = UIButton(type: .system)
            button.accessibilityIdentifier = "batch." + action.key
            button.tag = actionButtons.count
            let color = action.isDestructive ? BearyColors.destructiveText : BearyColors.ink
            button.setImage(BearyIconImages.image(named: action.iconName, pointSize: 24), for: .normal)
            button.setTitle(action.title, for: .normal)
            button.titleLabel?.font = BearyDynamicType.captionFont()
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
            button.titleLabel?.textAlignment = .center
            button.tintColor = color
            button.setTitleColor(color, for: .normal)
            button.accessibilityLabel = action.title
            // 图标在上、文字在下。
            button.titleEdgeInsets = UIEdgeInsets(top: 28, left: -24, bottom: 0, right: 0) // beary-lint: allow
            button.imageEdgeInsets = UIEdgeInsets(top: -16, left: 0, bottom: 0, right: -24) // beary-lint: allow
            button.addTarget(self, action: #selector(actionTapped(_:)), for: .touchUpInside)
            rowStack(at: actionButtons.count).addArrangedSubview(button)
            actionButtons.append(button)
        }
        // 末行不足三列补空位保列宽齐；空位不进无障碍遍历。
        if accessibilityLayout, let lastRow = rowStacks.last {
            while lastRow.arrangedSubviews.count < 3 {
                let spacer = UIView()
                spacer.isAccessibilityElement = false
                lastRow.addArrangedSubview(spacer)
            }
        }
        NSLayoutConstraint.activate([
            actionBar.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: BearySpace.lg),
            actionBar.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -BearySpace.lg),
            actionBar.bottomAnchor.constraint(equalTo: container.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.md),
            stack.topAnchor.constraint(equalTo: actionBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: actionBar.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: actionBar.leadingAnchor, constant: BearySpace.sm),
            stack.trailingAnchor.constraint(equalTo: actionBar.trailingAnchor, constant: -BearySpace.sm),
        ])
        actionBarHeightConstraint?.isActive = false
        actionBarHeightConstraint = actionBar.heightAnchor.constraint(equalToConstant: barHeight)
        actionBarHeightConstraint?.isActive = true
        updateChrome()
        layoutChecks(animatedShift: true)
        // 动效叠加修复（2026-12-21）：顶栏/操作条只淡入、不再上/下滑
        // ——与行右移、底栏隐藏同 normal 档同曲线，收敛为同钟单转场。
        // 退出淡出中重进时栏还在层级里：不直设 alpha 初值，
        // beginFromCurrentState 从呈现值接续淡入，不 snap；
        // 首次进入（栏刚挂上、alpha 为终值 1）才先置透明再淡入。
        if BearyMotion.animated(true), container.window != nil {
            if topBar.alpha >= 1 { topBar.alpha = 0 }
            if actionBar.alpha >= 1 { actionBar.alpha = 0 }
            topBar.transform = .identity
            actionBar.transform = .identity
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                self.topBar.alpha = 1
                self.actionBar.alpha = 1
            })
        } else {
            topBar.alpha = 1
            actionBar.alpha = 1
            topBar.transform = .identity
            actionBar.transform = .identity
        }
    }

    @objc private func cancelTapped() { deactivate() }

    @objc private func selectAllTapped() {
        guard ownsGlobalSelection, config.allowsSelectAll, !isExecuting else { return }
        selected.toggleAll(config.allIds())
        BearyHaptics.selection()
        updateChrome()
        layoutChecks(animatedShift: true)
    }

    @objc private func actionTapped(_ sender: UIButton) {
        guard ownsGlobalSelection, !isExecuting, config.actions.indices.contains(sender.tag),
              actionButtons.contains(where: { $0 === sender }) else { return }
        let before = selected.count
        sourceDidChange()
        guard !selected.isEmpty, selected.count == before else { return }
        isExecuting = true
        updateChrome()
        let action = config.actions[sender.tag]
        let ids = selected.ids
        let executionSelection = selectionGeneration
        var completed = false
        config.onAction(action.key, ids) { [weak self] success in
            guard !completed else { return }
            completed = true
            guard self?.ownsGlobalSelection == true, self?.selectionGeneration == executionSelection else { return }
            self?.isExecuting = false
            if success { self?.deactivate() } else { self?.sourceDidChange() }
        }
    }

    // MARK: - 手势（长按进入 + 点按勾选，滑动只滚动）

    private func installGestures(in container: UIView) {
        // 只装点按：旧拖选涂抹 pan 与列表滚动同手势，左侧起手滑动
        // 会逐行改选择，轻微移动时 pan 与 tap 又各切换一次互相抵消，
        // 取消后再点同一处时灵时不灵（2026-12-16 Li 真机）。滑动
        // 一律归滚动，选择只由点按切换。
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        container.addGestureRecognizer(tap)
        tapGesture = tap
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // 入口长按、点选都不与滚动/实况长按/卡内控件手势共存：
        // 滚动一动点按即失败，不会在滑动中误选或误取消。
        return false
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let host = host else { return false }
        let point = gestureRecognizer.location(in: host.view)
        if gestureRecognizer === entryGesture {
            // 实况照片区域长按只播实况、不进多选（2026-12-15 Li 定）；
            // 正文/meta/非实况图长按照常进多选。
            return !isActive && rowId(at: point) != nil
                && !BearyLiveLongPress.isLivePhotoArea(host.view.hitTest(point, with: nil))
        }
        guard ownsGlobalSelection else { return false }
        if gestureRecognizer === tapGesture {
            // 顶栏与操作条区域的点按交给按钮。
            return !topBar.frame.contains(point) && !actionBar.frame.contains(point)
        }
        return true
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard ownsGlobalSelection, let host = host, gesture.state == .ended else { return }
        let point = gesture.location(in: host.view)
        guard let entryId = rowId(at: point) else { return }
        toggle(entryId)
    }

    private func toggle(_ entryId: String) {
        guard ownsGlobalSelection, !isExecuting, !entryId.isEmpty else { return }
        let available = Set(config.allIds())
        selected.retain(available)
        guard available.contains(entryId) else {
            lastLayoutSignature = nil
            updateChrome()
            return
        }
        if selected.contains(entryId) {
            selected.remove(entryId)
        } else {
            selected.insert(entryId)
        }
        BearyHaptics.selection()
        updateChrome()
        layoutChecks(animatedShift: true)
    }

    private func rowId(at point: CGPoint) -> String? {
        for (entryId, frame, rowView) in config.visibleRows() {
            // 多选态命中区：左界统一扩到勾选区（原位左侧 rowShift），
            // 右界取当前 frame 右缘。选中卡 frame 已含右移 rowShift，
            // 左扩须叠加这段右移，右缘才不被截回原位——否则选中卡
            // 右侧 rowShift 一条点不到，取消后同一处又能点。
            // 未选 [minX-rowShift, maxX]、选中 [minX-2*rowShift, maxX]，
            // 左界同为原位左侧 rowShift，取消后原地再点仍命中。
            let hit: CGRect
            if isActive, rowView is BearyBatchShiftable {
                // 表格行 frame 不含右移（右移在内层）：选中卡视觉
                // 右缘在 frame 右缘外 rowShift，勾选圈在 frame 内
                // 左侧，命中区右扩 rowShift、左界取 frame 左界；
                // 未选行即 frame 本身。
                hit = selected.contains(entryId)
                    ? CGRect(x: frame.minX, y: frame.minY,
                             width: frame.width + rowShift, height: frame.height)
                    : frame
            } else if isActive {
                let leftExpand = selected.contains(entryId) ? rowShift * 2 : rowShift
                hit = CGRect(x: frame.minX - leftExpand, y: frame.minY,
                             width: frame.width + leftExpand, height: frame.height)
            } else {
                hit = frame
            }
            if hit.contains(point) { return entryId }
        }
        return nil
    }

    /// 行的右移落点：表格行取内层视图列，其余行取行本体。
    /// 未遵循协议的表格行兜底取 contentView 子视图（除勾选圈），
    /// 绝不回退到 cell 本体——那正是滑动回位的根因落点。
    private func shiftViews(for rowView: UIView) -> [UIView] {
        if let shiftable = rowView as? BearyBatchShiftable {
            return shiftable.batchShiftViews
        }
        if let cell = rowView as? UITableViewCell {
            return cell.contentView.subviews.filter { $0.tag != Self.checkViewTag }
        }
        return [rowView]
    }

    /// 选中卡右移露勾、未选卡不动（Li 2026-12-13 纠正：长按一卡
    /// 其余没选也右移很混乱，要右滑编辑那种选中那块区域右移）。
    /// 新滚入/复用的行由 layoutChecks 逐帧补位（不动画，动画中途不打断）。
    private func applyRowShift(animated: Bool, rows: [(String, CGRect, UIView?)]? = nil) {
        for (entryId, _, rowView) in rows ?? config.visibleRows() {
            guard let rowView = rowView else { continue }
            let targetTx = selected.contains(entryId) ? rowShift : 0
            for shiftView in shiftViews(for: rowView) {
                if targetTx == rowShift { shiftedViews.add(shiftView) }
                guard shiftView.transform.tx != targetTx else { continue }
                // tx 不是 0/rowShift 的是复用、左滑或入场动画残留，逐帧
                // 直接纠正到目标位；旧写法跳过这类行，残留左移永远不
                // 复位、未选卡内容停在屏幕左侧外（2026-12-16 Li 真机）。
                // 动画中 model tx 已是目标值，不会被这里打断。
                var target = shiftView.transform
                target.tx = targetTx
                if animated && !UIAccessibility.isReduceMotionEnabled {
                    // Li 2026-12-13：横向位移落位先快后慢、无过冲（对勾缩放不动）。
                    UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                                   options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                        shiftView.transform = target
                    }
                } else {
                    shiftView.transform = target
                }
            }
        }
    }

    private func removeRowShift(animated: Bool) {
        // 退出复位不只靠 shiftedViews：滚出屏/复用过的行可能不在
        // 表里，可见行一并归零，选中与未选都回原位。
        var views = shiftedViews.allObjects
        for (_, _, rowView) in config.visibleRows() {
            guard let rowView = rowView else { continue }
            for shiftView in shiftViews(for: rowView) where !views.contains(shiftView) {
                views.append(shiftView)
            }
        }
        for rowView in views where rowView.transform.tx != 0 {
            var target = rowView.transform
            target.tx = 0
            if animated && !UIAccessibility.isReduceMotionEnabled {
                // Li 2026-12-13：横向位移落位先快后慢、无过冲（对勾缩放不动）。
                UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                               options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                    rowView.transform = target
                }
            } else {
                rowView.transform = target
            }
        }
        shiftedViews.removeAllObjects()
    }

    /// 行触摸门：可见行整行禁触摸（原值只记第一次，复用行保持禁用，
    /// 退出统一恢复）。勾选圈本就不可点，host 点选手势与列表滚动不受影响。
    private func enforceRowInteractionGate(rows: [(String, CGRect, UIView?)]? = nil) {
        guard isActive else { return }
        for (_, _, rowView) in rows ?? config.visibleRows() {
            guard let rowView = rowView else { continue }
            if rowInteractionOriginals.object(forKey: rowView) == nil {
                rowInteractionOriginals.setObject(
                    NSNumber(value: rowView.isUserInteractionEnabled), forKey: rowView)
            }
            if rowView.isUserInteractionEnabled {
                rowView.isUserInteractionEnabled = false
            }
        }
    }

    private func restoreRowInteractionGate() {
        for rowView in rowInteractionOriginals.keyEnumerator().allObjects.compactMap({ $0 as? UIView }) {
            if let original = rowInteractionOriginals.object(forKey: rowView) {
                rowView.isUserInteractionEnabled = original.boolValue
            }
        }
        rowInteractionOriginals.removeAllObjects()
    }

    // MARK: - 勾选圈与计数

    func layoutChecks(animatedShift: Bool = false) {
        guard ownsGlobalSelection, let host = host else { return }
        // N1：多选态开着时系统字号跨 AX 档（设置/快捷方式改字号回前台），
        // 操作条行列须跟着换——本控制器无 trait 回调，逐帧 tick 里比对
        // 档位，跨档才整条重建 overlay（选择态不动）。
        let wantsAccessibilityLayout = host.view.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            && config.actions.count > 3
        if let current = actionBarIsAccessibilityLayout, current != wantsAccessibilityLayout,
           actionBar.superview != nil {
            topBar.removeFromSuperview()
            actionBar.removeFromSuperview()
            buildOverlay(in: host.view)
            return
        }
        refreshFloatingShadows()
        // 单次取可见行（此前 applyRowShift＋本函数各取一遍，逐帧
        // 两轮 frame convert）；签名无变化早退：滚动中行 frame 的
        // y 变不进签名（勾选圈在行内自动跟随），新行/复用/选中/
        // 右移/行高/顶层子视图变化才全量重排。
        let rows = config.visibleRows()
        // 行触摸门逐帧强制（在签名早退之前）：新滚入/复用行下一帧即禁，
        // 不被签名早退漏掉；签名另含行对象身份，换 cell 不漏。
        enforceRowInteractionGate(rows: rows)
        var hasher = Hasher()
        hasher.combine(host.view.bounds.width)
        hasher.combine(host.view.bounds.height)
        hasher.combine(host.view.subviews.count)
        if let top = host.view.subviews.last { hasher.combine(ObjectIdentifier(top)) }
        for (entryId, _, rowView) in rows {
            hasher.combine(entryId)
            hasher.combine(selected.contains(entryId))
            if let rowView {
                hasher.combine(ObjectIdentifier(rowView))
                for shiftView in shiftViews(for: rowView) {
                    hasher.combine(shiftView.transform.tx)
                }
                hasher.combine(rowView.bounds.height)
            }
        }
        let signature = hasher.finalize()
        if !animatedShift, signature == lastLayoutSignature { return }
        lastLayoutSignature = signature
        refreshAccessibilitySelection(rows: rows)
        applyRowShift(animated: animatedShift, rows: rows)
        // 清孤儿圈：行复用时 prepareForReuse 复位 transform、圈却
        // 留在行内串到新条目（日记回原位仍显勾选）。字典外的标记
        // 圈一律摘；字典内的由下方按选中态处置。
        let ownedChecks = Set(checkViews.values.map { ObjectIdentifier($0) })
        for (_, _, rowView) in rows {
            rowView?.subviews
                .filter { $0.tag == Self.checkViewTag && !ownedChecks.contains(ObjectIdentifier($0)) }
                .forEach { $0.removeFromSuperview() }
        }
        let visibleIds = Set(rows.map { $0.0 })
        for (entryId, view) in checkViews
        where !visibleIds.contains(entryId) || !selected.contains(entryId) {
            checkViews.removeValue(forKey: entryId)
            if !selected.contains(entryId), visibleIds.contains(entryId),
               BearyMotion.animated(true), view.window != nil {
                // 取消勾选：勾选圈 micro 缩小淡出后摘除；滚出屏的直接摘。
                UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                    view.alpha = 0
                    view.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
                }, completion: { _ in view.removeFromSuperview() })
            } else {
                view.removeFromSuperview()
            }
        }
        for (entryId, _, rowView) in rows where selected.contains(entryId) {
            guard let rowView = rowView else { continue }
            let view = checkViews[entryId] ?? makeCheckView()
            // 勾选圈挂进行 view 本体随滚动同帧移动（2026-12-14 真机：
            // 挂 host 覆盖层靠定时器追赶，滚动 tracking 中 Timer 停摆，
            // 圈冻结在旧坐标压错行、还透过半透明顶栏压日历/sticky 头；
            // 挂行内后由列表自身裁剪与层级管辖）。本地 x 取负让位量
            // + 左边距，行右移后圈落在屏幕左侧留白区垂直居中。
            let isNewCheck = checkViews[entryId] == nil
            if view.superview !== rowView {
                rowView.addSubview(view)
                checkViews[entryId] = view
                if isNewCheck { BearyMotion.popIn(view) }
            }
            // 退出淡出中重进：复用的圈 alpha 模型值已被淡出写成 0，
            // 从呈现值接续淡回，不 snap 也不留隐形圈。
            if !isNewCheck, view.alpha < 1 {
                UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                               options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                    view.alpha = 1
                }
            }
            // 表格行本体不右移，圈落在行内左侧留白；stack 行本体
            // 右移 rowShift，圈本地 x 须减让位量才落在同一留白区。
            let checkX = rowView is BearyBatchShiftable
                ? BearySpace.sm : BearySpace.sm - rowShift
            let checkFrame = CGRect(x: checkX,
                                    y: rowView.bounds.midY - 12, width: 24, height: 24)
            if view.frame != checkFrame { view.frame = checkFrame }
        }
        host.view.bringSubviewToFront(topBar)
        host.view.bringSubviewToFront(actionBar)
    }

    /// 操作条 L1 影跟随：深浅变了重 apply 换档（深色单层
    /// 黑影＋悬浮边），尺寸变了只跟 shadowPath。layoutChecks 逐帧调用，
    /// 值不变即空转。
    private func refreshFloatingShadows() {
        let style = actionBar.traitCollection.userInterfaceStyle
        if style != shadowedStyle {
            shadowedStyle = style
            BearyShadow.applyL1(to: actionBar, cornerRadius: actionBarIsAccessibilityLayout == true ? BearyCorners.groupedCard : actionBarHeight / 2)
            shadowedActionBarSize = actionBar.bounds.size
            return
        }
        if actionBar.bounds.size != shadowedActionBarSize {
            shadowedActionBarSize = actionBar.bounds.size
            BearyShadow.updateLayeredShadow(on: actionBar)
        }
    }

    /// 选中图标用资产库 icon_check_circle（Li 2026-12-13：选中图标
    /// 今天新做了），深橙手绘圈勾（浅色小面积前景走 deepOrangeText），不再自绘圆底+白勾。
    private func makeCheckView() -> UIView {
        // 实色圆底垫在图标下：勾选圈压时间线竖线时遮住线段，不穿线。
        let view = UIView()
        view.tag = Self.checkViewTag
        view.backgroundColor = BearyColors.bg
        view.layer.cornerRadius = BearyCorners.single
        view.isUserInteractionEnabled = false
        let icon = UIImageView(
            image: BearyIconImages.image(named: "icon_check_circle", pointSize: 24))
        icon.tintColor = BearyColors.deepOrangeText
        icon.contentMode = .scaleAspectFit
        icon.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        view.addSubview(icon)
        return view
    }

    /// 全选图标两态切换：橙勾错峰约 50ms、单勾约 0.28s 弹簧缩放淡入，
    /// 取消时依次收起变空框；Reduce Motion 或首次显示直接切换。
    private func updateSelectAllIcon() {
        guard config.allowsSelectAll else { return }
        let available = Set(config.allIds()).subtracting([""])
        selectAllButton.isEnabled = !isExecuting && !available.isEmpty
        let allSelected = selected.covers(available)
        selectAllButton.accessibilityLabel = NSLocalizedString(
            allSelected ? "batch.deselect_all" : "batch.select_all", comment: "")
        guard lastAllSelected != allSelected else { return }
        let animated = lastAllSelected != nil && !UIAccessibility.isReduceMotionEnabled
        lastAllSelected = allSelected
        if !animated {
            selectAllBoxes.alpha = allSelected ? 0 : 1
            for check in selectAllChecks {
                check.alpha = allSelected ? 1 : 0
                check.transform = .identity
            }
            return
        }
        // 快速来回切换先取消旧动画，防延迟动画晚到与状态不一致。
        selectAllBoxes.layer.removeAllAnimations()
        selectAllChecks.forEach { $0.layer.removeAllAnimations() }
        UIView.animate(withDuration: BearyMotion.micro, delay: allSelected ? 0 : 0.08,
                       options: [.beginFromCurrentState]) {
            self.selectAllBoxes.alpha = allSelected ? 0 : 1
        }
        for (index, check) in selectAllChecks.enumerated() {
            if allSelected, check.alpha == 0 {
                check.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
            }
            UIView.animate(withDuration: BearyMotion.normal, delay: Double(index) * 0.05,
                           usingSpringWithDamping: 0.7, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState]) {
                check.alpha = allSelected ? 1 : 0
                check.transform = allSelected ? .identity
                    : CGAffineTransform(scaleX: 0.5, y: 0.5)
            }
        }
    }

    private func updateChrome() {
        updateSelectAllIcon()
        BearyLabelFade.setText(String(format: NSLocalizedString("batch.selected_count_format", comment: ""),
                                selected.count), on: countPill, duration: BearyMotion.micro)
        countPill.accessibilityLabel = countPill.text
        let enabled = !selected.isEmpty && !isExecuting
        for button in actionButtons {
            button.isEnabled = enabled
            BearyMotion.animateAlpha(button, to: enabled ? 1 : 0.35)
        }
        // 计数变化才播报，取消到 0 篇也播（旧口径 0 篇静默，读屏不知已清空）。
        if isActive, lastAnnouncedCount != selected.count {
            lastAnnouncedCount = selected.count
            UIAccessibility.post(notification: .announcement, argument: countPill.text ?? "")
        }
    }
}
