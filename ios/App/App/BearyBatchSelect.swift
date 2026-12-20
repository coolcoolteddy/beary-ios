import UIKit

// ===== 批量多选（长按进入、点按勾选）=====
// 统一选择模式：长按卡片进入（该卡选中），点按勾选/取消，滑动只滚动，
// 顶部黑胶囊计数 + 全选动态图标，底部悬浮胶囊操作条。选中卡右移露
// 选中图标、未选卡不动（Li 2026-12-13 纠正），不改各页 cell 布局。
// 接入方提供：条目列、可见行 frame、操作列与执行回调；离开页面清空选择。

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
    private var isExecuting = false
    private var selected: Set<String> = []
    private var orderedSelection: [String] = []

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
    /// 静止暂停（补修组 D）：布局签名与行 frame 活动签名连续无
    /// 变化满 stablePauseInterval 后 refreshLink.isPaused=true，
    /// 不再 30fps 空转取可见行比签名。行 frame 进活动签名是为
    /// 惯性滚动：手指离屏后行还在动、布局签名却不变，只看布局
    /// 签名会在惯性中途误暂停、新行滚入无人补勾选圈。恢复条件
    /// 明确：host 上 pan 观察者 began/changed（滚动起手）、host
    /// bounds KVO（旋转/分屏）、非 displayLink 的显式 layoutChecks
    /// 调用（点选/全选/宿主主动刷新）；activate 新建 link 本就运行。
    private var lastActivitySignature: Int?
    private var stableSince: CFTimeInterval?
    private static let stablePauseInterval: CFTimeInterval = 0.4
    private var resumePan: UIPanGestureRecognizer?
    private var hostBoundsObservation: NSKeyValueObservation?
    /// displayLink 强持有 target，弱代理防控制器被 link 吊住不释放。
    private final class RefreshTarget {
        weak var owner: BearyBatchSelectController?
        @objc func tick() { owner?.layoutChecks(fromDisplayLink: true) }
    }
    private let refreshTarget = RefreshTarget()
    /// 任一多选控制器是否在多选态：时间线/九宫格实况长按凭此让位，
    /// 多选态长按不播实况、点选不被抬手压制窗吞掉。
    private(set) static var isAnyActive = false
    private var entryGesture: UILongPressGestureRecognizer?
    private var tapGesture: UITapGestureRecognizer?
    /// 多选态卡片右移让位量：勾选圈落在卡片外侧左侧留白区（预览 v3）。
    private let rowShift: CGFloat = 42
    /// 操作条／计数胶囊固定高，L1 影形圆角取各自半高。
    private let actionBarHeight: CGFloat = 60
    private let countPillHeight: CGFloat = 28
    /// L1 影跟随缓存：layoutChecks 逐帧跑，只在尺寸／深浅真变时重算，
    /// 不逐帧重建 shadowPath。
    private var shadowedActionBarSize: CGSize = .zero
    private var shadowedStyle: UIUserInterfaceStyle = .unspecified
    private let shiftedViews = NSHashTable<UIView>.weakObjects()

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
        hostBoundsObservation?.invalidate()
    }

    /// 唤醒静止暂停的 refreshLink 并重新计静止时长。
    private func resumeRefreshLink() {
        stableSince = nil
        refreshLink?.isPaused = false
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
        isActive = true
        Self.isAnyActive = true
        selected.removeAll()
        orderedSelection.removeAll()
        if let entryId = entryId, !entryId.isEmpty {
            selected.insert(entryId)
            orderedSelection.append(entryId)
        }
        lastAllSelected = nil
        lastAnnouncedCount = selected.count
        BearyAccessibilityActivate.interceptor = { [weak self] view in
            guard let self = self, self.isActive else { return false }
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
            guard let rowView = rowView, rowView.transform.tx != 0 else { continue }
            var target = rowView.transform
            target.tx = 0
            rowView.transform = target
        }
        shiftedViews.removeAllObjects()
        applyRowShift(animated: true)
        // 逐帧同步（2026-12-14 真机：原 0.12s Timer 在 .default 模式，
        // 滚动 tracking 中停摆，勾选圈冻结压错行、复用 cell 带旧右移
        // 漂移）；CADisplayLink .common 模式滚动中也跑，逐帧纠正右移。
        let link = CADisplayLink(target: refreshTarget, selector: #selector(RefreshTarget.tick))
        // 勾选圈挂行内随滚动同帧移动，逐帧只需纠正新滚入/复用行；
        // 30fps 足够且静止期签名早退（性能口径批 20）。
        link.preferredFramesPerSecond = 30
        link.add(to: .main, forMode: .common)
        refreshLink = link
        lastLayoutSignature = nil
        lastActivitySignature = nil
        stableSince = nil
        hostBoundsObservation?.invalidate()
        hostBoundsObservation = host.view.observe(\.bounds, options: [.new]) { [weak self] _, _ in
            self?.resumeRefreshLink()
        }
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
        guard isActive else { return }
        isActive = false
        BearyAccessibilityActivate.interceptor = nil
        lastAnnouncedCount = nil
        clearAccessibilitySelection()
        Self.isAnyActive = false
        selected.removeAll()
        orderedSelection.removeAll()
        refreshLink?.invalidate()
        refreshLink = nil
        stableSince = nil
        lastActivitySignature = nil
        hostBoundsObservation?.invalidate()
        hostBoundsObservation = nil
        if let resumePan { host?.view.removeGestureRecognizer(resumePan) }
        resumePan = nil
        if let tapGesture = tapGesture { host?.view.removeGestureRecognizer(tapGesture) }
        tapGesture = nil
        removeRowShift(animated: true)
        // 淡出中栏不可点（旧写法 allowUserInteraction＋钮未禁用，
        // 退出动画里还能点完成/操作）；重进时 buildOverlay 恢复。
        topBar.isUserInteractionEnabled = false
        actionBar.isUserInteractionEnabled = false
        overlayGeneration += 1
        let generation = overlayGeneration
        // 顶栏上滑淡出、操作条下滑淡出，与行复位同 normal 档；
        // 动画中重新进入多选时完成回调不摘新覆盖层（代次守卫）。
        if BearyMotion.animated(true), topBar.window != nil {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                self.topBar.alpha = 0
                self.topBar.transform = CGAffineTransform(translationX: 0, y: -12)
                self.actionBar.alpha = 0
                self.actionBar.transform = CGAffineTransform(translationX: 0, y: 12)
            }, completion: { [weak self] _ in
                guard let self = self, !self.isActive, self.overlayGeneration == generation else { return }
                self.topBar.removeFromSuperview()
                self.actionBar.removeFromSuperview()
                self.topBar.alpha = 1
                self.actionBar.alpha = 1
                self.topBar.transform = .identity
                self.actionBar.transform = .identity
            })
        } else {
            topBar.removeFromSuperview()
            actionBar.removeFromSuperview()
        }
        for view in checkViews.values { view.removeFromSuperview() }
        checkViews.removeAll()
        // 退出多选恢复容器栏；搜索页本就藏栏（容器切页口径），不误恢复。
        if host?.parent === SceneDelegate.chrome,
           SceneDelegate.chrome?.currentPage != .search {
            SceneDelegate.chrome?.setBarsVisible(true, animated: true)
        }
        config.onActiveChanged?(false)
    }

    // MARK: - 覆盖层

    private func buildOverlay(in container: UIView) {
        overlayGeneration += 1
        topBar.isUserInteractionEnabled = true
        actionBar.isUserInteractionEnabled = true
        topBar.backgroundColor = BearyColors.alpha(BearyColors.bg, 0.92)
        topBar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(topBar)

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
        actionBar.layer.cornerRadius = 999
        // 悬浮操作条走 L1 三层暖灰影（2026-12-14 统一口径，旧单层黑影
        // .12/12/4 作废）；影形圆角取半高。尺寸／深浅跟随
        // 在 layoutChecks 里按变化重算（本控制器无 layoutSubviews）。
        BearyShadow.applyL1(to: actionBar, cornerRadius: actionBarHeight / 2)
        actionBar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(actionBar)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        actionBar.addSubview(stack)
        actionButtons.removeAll()
        for action in config.actions {
            let button = UIButton(type: .system)
            button.tag = actionButtons.count
            let color = action.isDestructive ? BearyColors.destructiveText : BearyColors.ink
            button.setImage(BearyIconImages.image(named: action.iconName, pointSize: 24), for: .normal)
            button.setTitle(action.title, for: .normal)
            button.titleLabel?.font = BearyDynamicType.captionFont()
            button.tintColor = color
            button.setTitleColor(color, for: .normal)
            button.accessibilityLabel = action.title
            // 图标在上、文字在下。
            button.titleEdgeInsets = UIEdgeInsets(top: 28, left: -24, bottom: 0, right: 0) // beary-lint: allow
            button.imageEdgeInsets = UIEdgeInsets(top: -16, left: 0, bottom: 0, right: -24) // beary-lint: allow
            button.addTarget(self, action: #selector(actionTapped(_:)), for: .touchUpInside)
            stack.addArrangedSubview(button)
            actionButtons.append(button)
        }
        NSLayoutConstraint.activate([
            actionBar.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: BearySpace.lg),
            actionBar.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -BearySpace.lg),
            actionBar.bottomAnchor.constraint(equalTo: container.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.md),
            actionBar.heightAnchor.constraint(equalToConstant: actionBarHeight),
            stack.topAnchor.constraint(equalTo: actionBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: actionBar.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: actionBar.leadingAnchor, constant: BearySpace.sm),
            stack.trailingAnchor.constraint(equalTo: actionBar.trailingAnchor, constant: -BearySpace.sm),
        ])
        layoutChecks(animatedShift: true)
        // 顶栏自上滑入淡入、操作条自下滑入淡入（transform+opacity，
        // 与行右移同 normal 档，可打断）；减动效直落终值。
        if BearyMotion.animated(true), container.window != nil {
            topBar.alpha = 0
            topBar.transform = CGAffineTransform(translationX: 0, y: -12)
            actionBar.alpha = 0
            actionBar.transform = CGAffineTransform(translationX: 0, y: 12)
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                self.topBar.alpha = 1
                self.topBar.transform = .identity
                self.actionBar.alpha = 1
                self.actionBar.transform = .identity
            })
        }
    }

    @objc private func cancelTapped() { deactivate() }

    @objc private func selectAllTapped() {
        let ids = config.allIds().filter { !$0.isEmpty }
        if selected.count == ids.count {
            selected.removeAll()
            orderedSelection.removeAll()
        } else {
            selected = Set(ids)
            orderedSelection = ids
        }
        BearyHaptics.selection()
        updateChrome()
        layoutChecks(animatedShift: true)
    }

    @objc private func actionTapped(_ sender: UIButton) {
        guard !isExecuting, sender.tag < config.actions.count, !orderedSelection.isEmpty else { return }
        isExecuting = true
        actionButtons.forEach { $0.isEnabled = false }
        let action = config.actions[sender.tag]
        let ids = orderedSelection
        var completed = false
        config.onAction(action.key, ids) { [weak self] success in
            guard !completed else { return }
            completed = true
            self?.isExecuting = false
            self?.actionButtons.forEach { $0.isEnabled = true }
            if success { self?.deactivate() }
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
        // pan 观察者只唤醒静止暂停的 refreshLink（滚动起手），
        // 不拦触摸、不改选择：不取消/不延迟触摸、与列表滚动
        // 同时识别（delegate 对它单独放行，见下方）。
        let pan = UIPanGestureRecognizer(target: self, action: #selector(resumePanChanged(_:)))
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        container.addGestureRecognizer(pan)
        resumePan = pan
    }

    @objc private func resumePanChanged(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began || gesture.state == .changed {
            resumeRefreshLink()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // pan 观察者与滚动同时识别（只唤醒 displayLink）；
        // 入口长按、点选都不与滚动/实况长按/卡内控件手势共存：
        // 滚动一动点按即失败，不会在滑动中误选或误取消。
        return gestureRecognizer === resumePan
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
        guard isActive else { return false }
        if gestureRecognizer === resumePan {
            return true
        }
        if gestureRecognizer === tapGesture {
            // 顶栏与操作条区域的点按交给按钮。
            return !topBar.frame.contains(point) && !actionBar.frame.contains(point)
        }
        return true
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard isActive, let host = host, gesture.state == .ended else { return }
        let point = gesture.location(in: host.view)
        guard let entryId = rowId(at: point) else { return }
        toggle(entryId)
    }

    private func toggle(_ entryId: String) {
        if selected.contains(entryId) {
            selected.remove(entryId)
            orderedSelection.removeAll { $0 == entryId }
        } else {
            selected.insert(entryId)
            orderedSelection.append(entryId)
        }
        BearyHaptics.selection()
        updateChrome()
        layoutChecks(animatedShift: true)
    }

    private func rowId(at point: CGPoint) -> String? {
        for (entryId, frame, _) in config.visibleRows() {
            // 多选态命中区：左界统一扩到勾选区（原位左侧 rowShift），
            // 右界取当前 frame 右缘。选中卡 frame 已含右移 rowShift，
            // 左扩须叠加这段右移，右缘才不被截回原位——否则选中卡
            // 右侧 rowShift 一条点不到，取消后同一处又能点。
            // 未选 [minX-rowShift, maxX]、选中 [minX-2*rowShift, maxX]，
            // 左界同为原位左侧 rowShift，取消后原地再点仍命中。
            let hit: CGRect
            if isActive {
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

    /// 选中卡右移露勾、未选卡不动（Li 2026-12-13 纠正：长按一卡
    /// 其余没选也右移很混乱，要右滑编辑那种选中那块区域右移）。
    /// 新滚入/复用的行由 layoutChecks 逐帧补位（不动画，动画中途不打断）。
    private func applyRowShift(animated: Bool, rows: [(String, CGRect, UIView?)]? = nil) {
        for (entryId, _, rowView) in rows ?? config.visibleRows() {
            guard let rowView = rowView else { continue }
            let targetTx = selected.contains(entryId) ? rowShift : 0
            if targetTx == rowShift { shiftedViews.add(rowView) }
            guard rowView.transform.tx != targetTx else { continue }
            // tx 不是 0/rowShift 的是复用、左滑或入场动画残留，逐帧
            // 直接纠正到目标位；旧写法跳过这类行，残留左移永远不
            // 复位、未选卡内容停在屏幕左侧外（2026-12-16 Li 真机）。
            // 动画中 model tx 已是目标值，不会被这里打断。
            var target = rowView.transform
            target.tx = targetTx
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
    }

    private func removeRowShift(animated: Bool) {
        // 退出复位不只靠 shiftedViews：滚出屏/复用过的行可能不在
        // 表里，可见行一并归零，选中与未选都回原位。
        var views = shiftedViews.allObjects
        for (_, _, rowView) in config.visibleRows() {
            if let rowView = rowView, !views.contains(rowView) { views.append(rowView) }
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

    // MARK: - 勾选圈与计数

    func layoutChecks(animatedShift: Bool = false, fromDisplayLink: Bool = false) {
        guard isActive, let host = host else { return }
        // 非 displayLink 的显式调用（点选/全选/宿主刷新）即活动，
        // 唤醒静止暂停的 link，后续帧继续跟随到再次停稳。
        if !fromDisplayLink { resumeRefreshLink() }
        refreshFloatingShadows()
        // 单次取可见行（此前 applyRowShift＋本函数各取一遍，逐帧
        // 两轮 frame convert）；签名无变化早退：滚动中行 frame 的
        // y 变不进签名（勾选圈在行内自动跟随），新行/复用/选中/
        // 右移/行高/顶层子视图变化才全量重排。
        let rows = config.visibleRows()
        var hasher = Hasher()
        hasher.combine(host.view.bounds.width)
        hasher.combine(host.view.bounds.height)
        hasher.combine(host.view.subviews.count)
        if let top = host.view.subviews.last { hasher.combine(ObjectIdentifier(top)) }
        // 活动签名另含行 frame 位置：滚动（含惯性）中布局签名
        // 不变、活动签名逐帧变，据此不误暂停（见 stableSince）。
        var activityHasher = Hasher()
        for (entryId, frame, rowView) in rows {
            hasher.combine(entryId)
            hasher.combine(selected.contains(entryId))
            activityHasher.combine(frame.minX)
            activityHasher.combine(frame.minY)
            if let rowView {
                hasher.combine(ObjectIdentifier(rowView))
                hasher.combine(rowView.transform.tx)
                hasher.combine(rowView.bounds.height)
            }
        }
        let signature = hasher.finalize()
        let activitySignature = activityHasher.finalize()
        if !animatedShift, signature == lastLayoutSignature {
            if fromDisplayLink {
                if activitySignature == lastActivitySignature {
                    let now = CACurrentMediaTime()
                    if let since = stableSince {
                        if now - since >= Self.stablePauseInterval {
                            refreshLink?.isPaused = true
                        }
                    } else {
                        stableSince = now
                    }
                } else {
                    stableSince = nil
                }
            }
            lastActivitySignature = activitySignature
            return
        }
        stableSince = nil
        lastActivitySignature = activitySignature
        lastLayoutSignature = signature
        refreshAccessibilitySelection(rows: rows)
        applyRowShift(animated: animatedShift, rows: rows)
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
            let checkFrame = CGRect(x: BearySpace.sm - rowShift,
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
            BearyShadow.applyL1(to: actionBar, cornerRadius: actionBarHeight / 2)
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
        let ids = config.allIds().filter { !$0.isEmpty }
        let allSelected = config.allowsSelectAll && !ids.isEmpty
            && Set(ids).isSubset(of: selected)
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
        let enabled = !selected.isEmpty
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
