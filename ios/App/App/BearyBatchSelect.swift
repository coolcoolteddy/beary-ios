import UIKit

// ===== 批量多选（长按进入、点按勾选）=====
// 统一选择模式：长按卡片进入（该卡选中），点按勾选/取消，滑动只滚动，
// 今日和日记按 PaperFinal 显示全选、完成，底部为篇数和四个入口。
// 其他宿主保留原有多选外观及操作。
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

/// PaperFinal opens a single choice near the pressed paper, not a bottom sheet.
private final class BearyPaperSelectionPopover: UIViewController, UIPopoverPresentationControllerDelegate {
    private let choose: () -> Void
    private var resolved = false

    init(choose: @escaping () -> Void) {
        self.choose = choose
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .popover
        let title = NSLocalizedString("batch.select", comment: "")
        let font = BearyDynamicType.buttonCompactFont()
        preferredContentSize = CGSize(
            width: max(160, min(280, ceil((title as NSString).size(withAttributes: [.font: font]).width) + 32)),
            height: max(52, ceil(font.lineHeight) + 16))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.surface1Warm
        view.accessibilityViewIsModal = true
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(NSLocalizedString("batch.select", comment: ""), for: .normal)
        button.titleLabel?.font = BearyDynamicType.buttonCompactFont()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 0
        button.setTitleColor(BearyColors.ink, for: .normal)
        button.addTarget(self, action: #selector(didChoose), for: .touchUpInside)
        view.addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            button.topAnchor.constraint(equalTo: view.topAnchor),
            button.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    func adaptivePresentationStyle(for controller: UIPresentationController) -> UIModalPresentationStyle { .none }

    @objc private func didChoose() {
        guard !resolved else { return }
        resolved = true
        dismiss(animated: BearyMotion.animated(true), completion: choose)
    }

    override func accessibilityPerformEscape() -> Bool {
        resolved = true
        dismiss(animated: BearyMotion.animated(true))
        return true
    }
}

private final class BearyBatchCountPillHost: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
    }
}

final class BearyBatchSelectController: NSObject, UIGestureRecognizerDelegate, BearyBatchRowInvalidationOwner {

    // PaperFinal: the bar, count and check are separate tracks, not one generic spring.
    private enum PaperTiming {
        static let header: TimeInterval = 0.29
        static let toolbar: TimeInterval = 0.26
        static let check: TimeInterval = 0.265
        static let count: TimeInterval = 0.185
        static let dismiss: TimeInterval = 0.145
    }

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
    private static let paperReuse = "Beary.SelectedPaper"
    private weak var paperTable: UITableView?
    private var paperSource: (() -> [[Entry]])?
    private var order = BearyPaperOrder()
    private var paperPaths = [IndexPath: IndexPath]()
    private var paperEstimates = [IndexPath: String]()
    private var retiringPapers = false
    private var awaitingPapers = false
    private var emptyPaths = Set<IndexPath>()
    private var savedPaperInset: CGFloat?
    private var hasPendingUnfoldRows = false
    private weak var paperPan: UIPanGestureRecognizer?
    private var turn: (from: BearyTimelineCell, to: BearyTimelineCell, destination: String, direction: CGFloat)?
    private let foldButton = UIButton(type: .system)
    private var selected = BearyBatchSelection()

    /// Hosts call this when publishing a new list, including offscreen changes.
    /// Do not enumerate the whole timeline in the display link.
    private var pendingSource: UUID?
    func scheduleSourceChange() {
        guard ownsGlobalSelection, !selected.isEmpty, pendingSource != selectionGeneration else { return }
        let activation = selectionGeneration
        pendingSource = activation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingSource == activation else { return }
            self.pendingSource = nil
            if self.selectionGeneration == activation { self.sourceDidChange() }
        }
    }

    private func sourceDidChange() {
        guard ownsGlobalSelection, !isExecuting, !awaitingPapers else { return }
        selected.retain(Set(config.allIds()))
        publishPapers(animated: false)
        lastLayoutSignature = nil
        updateChrome()
    }

    private let topBar = UIView()

    /// Read-only geometry for the diary's sticky date. Respect a taller
    /// accessibility selection bar rather than placing dates behind its controls.
    func stickyDateBarBottom(in view: UIView) -> CGFloat? {
        guard ownsGlobalSelection, topBar.superview != nil, topBar.bounds.height > 0 else { return nil }
        return topBar.convert(topBar.bounds, to: view).maxY
    }
    private let cancelButton = UIButton(type: .system)
    private let countPill = UILabel()
    /// 计数胶囊影宿主：label 本体不接影子层（文字在 layer contents、
    /// 影子层在其上会压字），影挂透明容器、label 钉满容器。
    private let countPillHost = BearyBatchCountPillHost()
    private let selectAllButton = UIButton(type: .system)
    private let selectAllIcon = UIView()
    private let selectAllLines = UIImageView()
    private let selectAllBoxes = UIImageView()
    private var selectAllChecks: [UIImageView] = []
    private var lastAllSelected: Bool?
    private var lastAnnouncedCount: Int?
    private let actionBar = UIView()
    private var actionButtons: [UIButton] = []
    private weak var paperWordmark: UIImageView?
    private var paperMoreButton: UIButton?
    private lazy var standardPaperActions = config.actions.map(\.key) == ["move", "tag", "bookmark", "pin", "vault", "delete"]
    private var usesPaperMenu: Bool { paperTable != nil && standardPaperActions }
    private var visibleBindings = Set<BearyBatchRowBinding>()
    private var refreshLink: CADisplayLink?
    /// 上一帧 layoutChecks 签名（性能口径批 20）：可见行 id/视图/
    /// 右移量/选中态无变化时早退，不逐帧重排勾选圈＋bringSubview。
    private var lastLayoutSignature: Int?
    /// 表格内容右移时排除勾选圈，所有权由行绑定维护。
    private static let checkViewTag = 0xBEA12
    /// displayLink 强持有 target，弱代理防控制器被 link 吊住不释放。
    private final class RefreshTarget {
        weak var owner: BearyBatchSelectController?
        @objc func tick() {
            owner?.revealUnfoldRowsIfClear()
            owner?.layoutChecks()
        }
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
    private var actionBarHeight: CGFloat { usesPaperMenu ? 54 : 60 }
    private var actionBarHeightConstraint: NSLayoutConstraint?
    private var actionBarIsAccessibilityLayout: Bool?
    private var actionBarRowCount: Int {
        guard actionBarIsAccessibilityLayout == true, config.actions.count > 3 else { return 1 }
        return usesPaperMenu ? 2 : (config.actions.count + 2) / 3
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
        gesture.minimumPressDuration = usesPaperMenu ? 0.41 : 0.45
        if usesPaperMenu { gesture.allowableMovement = 7 }
        gesture.delegate = self
        host.view.addGestureRecognizer(gesture)
        entryGesture = gesture
        // Custom actions are available to all assistive input modes, not
        // just those with a public running-state flag. Rows install them
        // as they are configured/published; no idle timer or modality gate.
        refreshAccessibilityEntry()
    }

    private var pendingAccessibilityRefresh = false

    deinit {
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

    /// The row's physical lifecycle supplies its exact ID after configuration.
    /// The action itself still validates visibility, source membership and
    /// selection ownership at execution, including stale/reused rows.
    func installAccessibilityEntry(on row: UIView, entryID: String?) {
        guard !isActive, let entryID, !entryID.isEmpty else { return }
        if let active = Self.activeSelector, active !== self,
           active.visibleBindings.contains(where: { $0.row === row }) { return }
        updateAccessibility([BearyBatchRowBinding.bind(row, entryID: entryID, owner: self)])
    }

    /// In-place table configuration can invalidate a binding without a new
    /// willDisplay. Coalesce the actual invalidation(s) into one main turn.
    /// No timer or scroll-frame polling; active rows use the existing link.
    func scheduleAccessibilityEntryRefresh() {
        guard !isActive, !pendingAccessibilityRefresh else { return }
        pendingAccessibilityRefresh = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingAccessibilityRefresh = false
            guard !self.isActive else { return }
            self.refreshAccessibilityEntry()
        }
    }

    private func refreshAccessibilityEntry() {
        guard !isActive else {
            if ownsGlobalSelection { updateAccessibility(visibleBindings) }
            return
        }
        for (id, _, row) in config.visibleRows() {
            guard let row else { continue }
            installAccessibilityEntry(on: row, entryID: id)
        }
    }

    private func updateAccessibility(_ bindings: Set<BearyBatchRowBinding>) {
        let selecting = isActive
        let name = NSLocalizedString("batch.select", comment: "")
        for binding in bindings {
            guard let row = binding.row else { continue }
            let id = binding.entryID
            let picked = selected.contains(id)
            let value = selecting ? NSLocalizedString(picked ? "tag_picker.selected" : "tag_picker.unselected", comment: "") : nil
            for element in activateElements(in: row) {
                binding.update(element, name: name, selected: selecting ? picked : nil,
                               value: selecting ? value : nil) { [weak self, weak binding] in
                    guard let self, let row = binding?.row, !self.isExecuting,
                          self.isActive == selecting,
                          self.config.visibleRows().contains(where: { $0.0 == id && $0.2 === row }),
                          self.config.allIds().contains(id) else { return false }
                    if selecting {
                        guard self.ownsGlobalSelection else { return false }
                        self.toggle(id)
                    } else {
                        self.activate(preselecting: id)
                    }
                    return self.ownsGlobalSelection
                }
            }
        }
    }

    @objc private func handleEntryLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard !isActive, gesture.state == .began, let host = host else { return }
        let point = gesture.location(in: host.view)
        guard let entryId = rowId(at: point) else { return }
        BearyHaptics.medium()
        guard usesPaperMenu else {
            activate(preselecting: entryId)
            return
        }
        // The diary timeline selects directly; Today keeps its existing choice menu.
        guard host.presentedViewController == nil,
              let row = config.visibleRows().first(where: { $0.0 == entryId })?.2,
              let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return }
        let owner = BearyBookmarkStore.currentOwner()
        let generation = selectionGeneration
        let choose: () -> Void = { [weak self, weak row, weak host] in
            guard let self, let row, let host, self.host === host,
                  self.selectionGeneration == generation, !Self.isAnyActive, !self.isExecuting,
                  host.viewIfLoaded?.window != nil, row.window === host.viewIfLoaded?.window,
                  UIApplication.shared.applicationState == .active, !BearyAppLockManager.shared.isLocked,
                  owner == BearyBookmarkStore.currentOwner(),
                  BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                  self.config.visibleRows().contains(where: { $0.0 == entryId && $0.2 === row }),
                  self.config.allIds().contains(entryId) else { return }
            self.activate(preselecting: entryId)
        }
        if host is BearyTimelineViewController {
            choose()
            return
        }
        let select = BearyPaperSelectionPopover(choose: choose)
        guard let popover = select.popoverPresentationController else { return }
        popover.delegate = select
        popover.sourceView = host.view
        // Keep the menu centred like the reference, at the touched vertical position.
        popover.sourceRect = CGRect(x: host.view.bounds.midX, y: point.y, width: 1, height: 1)
        popover.permittedArrowDirections = [.up, .down]
        popover.backgroundColor = BearyColors.surface1Warm
        host.present(select, animated: BearyMotion.animated(true))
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
        retiringPapers = false
        selectionGeneration = UUID()
        isExecuting = false
        Self.activeSelector = self
        Self.activeActivation = selectionGeneration
        let activation = selectionGeneration
        selected.removeAll()
        if let entryId {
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
        if usesPaperMenu { (paperTable?.tableHeaderView as? TodayPaper)?.setPickingPapers(true) }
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
        (host as? BearyTimelineViewController)?.updateFooter()
        publishPapers(animated: true, reveal: entryId)
        (host as? BearyTimelineViewController)?.updateStickyHeader()
        if paperTable != nil { layoutChecks() }
        UIAccessibility.post(notification: .announcement,
                             argument: NSLocalizedString("batch.mode_on", comment: ""))
    }

    func deactivate() {
        deactivate(replacing: false)
    }

    private func deactivate(replacing: Bool) {
        guard isActive else { return }
        retireVisiblePaperReading()
        let activation = selectionGeneration
        isActive = false
        selectionGeneration = UUID()
        isExecuting = false
        if usesPaperMenu { (paperTable?.tableHeaderView as? TodayPaper)?.setPickingPapers(false) }
        config.onActiveChanged?(false)
        (host as? BearyTimelineViewController)?.updateFooter()
        lastAnnouncedCount = nil
        for binding in visibleBindings { binding.clearActions() }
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
        publishPapers(animated: !replacing)
        (host as? BearyTimelineViewController)?.updateStickyHeader()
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
        for binding in visibleBindings {
            hideCheck(binding, exiting: true, animated: !replacing)
        }
        visibleBindings.removeAll()
        // Restore the idle entry action after selection traits are restored,
        // before a replacement selector can claim the same physical row.
        refreshAccessibilityEntry()
        if !replacing, BearyMotion.animated(true), topBar.window != nil {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                self.topBar.alpha = 0
                self.actionBar.alpha = 0
                if self.usesPaperMenu {
                    self.actionBar.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
                }
            }, completion: { [weak self] _ in
                guard let self = self, !self.isActive, self.overlayGeneration == generation else { return }
                self.topBar.removeFromSuperview()
                self.actionBar.removeFromSuperview()
                self.topBar.alpha = 1
                self.actionBar.alpha = 1
                self.actionBar.transform = .identity
            })
        } else {
            topBar.removeFromSuperview()
            actionBar.removeFromSuperview()
            topBar.alpha = 1
            actionBar.alpha = 1
            actionBar.transform = .identity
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
        topBar.isHidden = false
        actionBar.isHidden = false
        topBar.isUserInteractionEnabled = true
        actionBar.isUserInteractionEnabled = true
        topBar.backgroundColor = usesPaperMenu ? BearyColors.bg : BearyColors.alpha(BearyColors.bg, 0.92)
        paperWordmark?.removeFromSuperview()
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
        countPillHost.layer.masksToBounds = true
        topBar.addSubview(countPillHost)
        if countPill.superview == nil {
            countPillHost.addSubview(countPill)
            // Let the bar grow vertically before clipping text, but yield width to Done.
            countPill.setContentCompressionResistancePriority(.required, for: .vertical)
            countPill.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                countPill.leadingAnchor.constraint(equalTo: countPillHost.leadingAnchor, constant: BearySpace.md),
                countPill.trailingAnchor.constraint(equalTo: countPillHost.trailingAnchor, constant: -BearySpace.md),
                countPill.topAnchor.constraint(equalTo: countPillHost.topAnchor, constant: BearySpace.xs),
                countPill.bottomAnchor.constraint(equalTo: countPillHost.bottomAnchor, constant: -BearySpace.xs),
            ])
        }

        // 全选图标两态（2026-12-13 Li 定，显示当前状态）：未全选=三行线+淡灰空框，
        // 已全选=三行线+每行橙勾。分层资产叠放，切换时橙勾依次缩放淡入/收起。
        selectAllButton.translatesAutoresizingMaskIntoConstraints = false
        selectAllButton.removeTarget(nil, action: nil, for: .allEvents)
        selectAllButton.addTarget(self, action: #selector(selectAllTapped), for: .touchUpInside)
        // removeTarget 会一并清掉按压挂载，每次 build 在其后重挂。
        selectAllButton.bearyAddPressFeedback()
        selectAllButton.isHidden = !config.allowsSelectAll
        topBar.addSubview(selectAllButton)
        selectAllIcon.isHidden = usesPaperMenu
        if usesPaperMenu {
            for button in [selectAllButton, cancelButton] {
                button.backgroundColor = BearyColors.alpha(BearyColors.surface1, 0.97)
                button.layer.cornerRadius = BearyCorners.paperControl
                button.layer.cornerCurve = .continuous
                BearyShadow.applyL1(to: button, cornerRadius: BearyCorners.paperControl)
            }
            selectAllButton.titleLabel?.font = BearyDynamicType.buttonCompactFont()
            selectAllButton.titleLabel?.adjustsFontForContentSizeCategory = true
            selectAllButton.titleLabel?.numberOfLines = 0
            selectAllButton.titleLabel?.textAlignment = .center
            selectAllButton.setTitleColor(BearyColors.ink, for: .normal)
        }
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

        let viewport = (container as? UITableView)?.frameLayoutGuide
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: viewport?.topAnchor ?? container.safeAreaLayoutGuide.topAnchor,
                                        constant: viewport == nil ? 0 : container.safeAreaInsets.top),
            topBar.leadingAnchor.constraint(equalTo: viewport?.leadingAnchor ?? container.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: viewport?.trailingAnchor ?? container.trailingAnchor),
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
            countPillHost.trailingAnchor.constraint(lessThanOrEqualTo: paperTable == nil ? selectAllButton.leadingAnchor : cancelButton.leadingAnchor, constant: -BearySpace.sm),
            cancelButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -BearySpace.lg),
            cancelButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            cancelButton.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: usesPaperMenu ? 6 : BearySpace.sm),
            cancelButton.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: usesPaperMenu ? -6 : -BearySpace.sm),
            cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            paperTable == nil ? selectAllButton.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -BearySpace.sm) : selectAllButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: BearySpace.sm),
            selectAllButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            usesPaperMenu ? selectAllButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 62) : selectAllButton.widthAnchor.constraint(equalToConstant: 44),
            usesPaperMenu ? selectAllButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 46) : selectAllButton.heightAnchor.constraint(equalToConstant: 44),
        ])

        if usesPaperMenu {
            NSLayoutConstraint.activate([
                cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 62),
                cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 46),
                selectAllButton.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: 6),
                selectAllButton.trailingAnchor.constraint(lessThanOrEqualTo: cancelButton.leadingAnchor, constant: BearySpace.sm * -1),
                selectAllButton.widthAnchor.constraint(lessThanOrEqualTo: topBar.widthAnchor, multiplier: 0.5),
                cancelButton.widthAnchor.constraint(lessThanOrEqualTo: topBar.widthAnchor, multiplier: 0.38)
            ])
        }
        // The normal navigation chrome is hidden in batch mode. Keep its wordmark
        // in the Diary slot only, never on top of the Today illustration.
        if usesPaperMenu, host is BearyTimelineViewController {
            let mark = UIImageView(image: UIImage(named: "DiaryWordmark")?.withRenderingMode(.alwaysTemplate))
            mark.tintColor = BearyColors.ink
            mark.contentMode = .scaleAspectFit
            mark.translatesAutoresizingMaskIntoConstraints = false
            mark.isAccessibilityElement = false
            mark.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            topBar.addSubview(mark)
            paperWordmark = mark
            let width = mark.widthAnchor.constraint(equalToConstant: 62)
            width.priority = .defaultLow
            let left = mark.leadingAnchor.constraint(greaterThanOrEqualTo: selectAllButton.trailingAnchor)
            let right = mark.trailingAnchor.constraint(lessThanOrEqualTo: cancelButton.leadingAnchor)
            left.priority = .defaultHigh
            right.priority = .defaultHigh
            NSLayoutConstraint.activate([
                width, left, right,
                mark.widthAnchor.constraint(greaterThanOrEqualToConstant: 0),
                mark.heightAnchor.constraint(equalToConstant: 29),
                mark.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
                mark.centerYAnchor.constraint(equalTo: topBar.centerYAnchor)
            ])
        }
        actionBar.backgroundColor = usesPaperMenu ? BearyColors.surface1Warm : BearyColors.surface1
        // N1：AX 大字号且钮多于 3 个时两行三列；钮少（回收站 2 钮）
        // 单行本就够宽，不硬凑两行留空。
        let accessibilityLayout = (container.traitCollection.preferredContentSizeCategory.isAccessibilityCategory || (paperTable != nil && container.bounds.width < (usesPaperMenu ? 300 : 384)))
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
        if paperTable != nil {
            countPillHost.isHidden = true
            foldButton.removeTarget(nil, action: nil, for: .allEvents)
            foldButton.addTarget(self, action: #selector(foldPapers), for: .touchUpInside)
            foldButton.tintColor = BearyColors.ink
            foldButton.titleLabel?.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedDigitSystemFont(ofSize: 16, weight: .semibold))
            foldButton.titleLabel?.adjustsFontForContentSizeCategory = true
            foldButton.titleLabel?.adjustsFontSizeToFitWidth = true
            foldButton.translatesAutoresizingMaskIntoConstraints = false
            actionBar.addSubview(foldButton)
            NSLayoutConstraint.activate([
                foldButton.leadingAnchor.constraint(equalTo: actionBar.leadingAnchor, constant: 4),
                foldButton.topAnchor.constraint(equalTo: actionBar.topAnchor),
                foldButton.bottomAnchor.constraint(equalTo: actionBar.bottomAnchor),
                foldButton.widthAnchor.constraint(equalToConstant: 60)
            ])
        }
        stack.axis = .vertical
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        actionBar.addSubview(stack)
        actionButtons.removeAll()
        var rowStacks: [UIStackView] = []
        func rowStack(at index: Int) -> UIStackView {
            let rowIndex = accessibilityLayout ? index / (usesPaperMenu ? 2 : 3) : 0
            while rowStacks.count <= rowIndex {
                let row = UIStackView()
                row.axis = .horizontal
                row.distribution = .fillEqually
                stack.addArrangedSubview(row)
                rowStacks.append(row)
            }
            return rowStacks[rowIndex]
        }
        paperMoreButton = nil
        for action in config.actions {
            let button = UIButton(type: .system)
            button.accessibilityIdentifier = "batch." + action.key
            button.tag = actionButtons.count
            let color = action.isDestructive ? BearyColors.destructiveText : BearyColors.ink
            button.setImage(BearyIconImages.image(named: action.iconName, pointSize: usesPaperMenu ? 22 : 24), for: .normal)
            button.setTitle(action.title, for: .normal)
            button.titleLabel?.font = BearyDynamicType.captionFont()
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
            button.titleLabel?.textAlignment = .center
            button.tintColor = color
            button.setTitleColor(color, for: .normal)
            button.accessibilityLabel = action.title
            // 图标在上、文字在下。
            if paperTable != nil {
                button.setTitle(nil, for: .normal)
            } else {
                button.titleEdgeInsets = UIEdgeInsets(top: BearySpace.xxl + BearySpace.xs, left: -BearySpace.xxl, bottom: 0, right: 0)
                button.imageEdgeInsets = UIEdgeInsets(top: -BearySpace.lg, left: 0, bottom: 0, right: -BearySpace.xxl)
            }
            button.addTarget(self, action: #selector(actionTapped(_:)), for: .touchUpInside)
            if !usesPaperMenu { rowStack(at: actionButtons.count).addArrangedSubview(button) }
            actionButtons.append(button)
        }
        if usesPaperMenu {
            let more = UIButton(type: .system)
            more.accessibilityIdentifier = "batch.more"
            more.accessibilityLabel = NSLocalizedString("settings.help.more_title", comment: "")
            more.setImage(UIImage(systemName: "ellipsis"), for: .normal)
            more.tintColor = BearyColors.ink
            more.showsMenuAsPrimaryAction = true
            paperMoreButton = more
            // The displayed order is independent of the original action indices.
            for (index, button) in [actionButtons[0], actionButtons[2], more, actionButtons[5]].enumerated() {
                rowStack(at: index).addArrangedSubview(button)
            }
            let rule = UIView()
            rule.backgroundColor = BearyColors.alpha(BearyColors.gray, 0.24)
            rule.translatesAutoresizingMaskIntoConstraints = false
            actionBar.addSubview(rule)
            NSLayoutConstraint.activate([
                rule.centerYAnchor.constraint(equalTo: foldButton.centerYAnchor),
                rule.trailingAnchor.constraint(equalTo: foldButton.trailingAnchor),
                rule.heightAnchor.constraint(equalToConstant: 22),
                rule.widthAnchor.constraint(equalToConstant: 1 / max(1, container.traitCollection.displayScale))
            ])
        }
        // 末行不足三列补空位保列宽齐；空位不进无障碍遍历。
        if accessibilityLayout, let lastRow = rowStacks.last {
            while lastRow.arrangedSubviews.count < (usesPaperMenu ? 2 : 3) {
                let spacer = UIView()
                spacer.isAccessibilityElement = false
                lastRow.addArrangedSubview(spacer)
            }
        }
        if usesPaperMenu {
            let relative = actionBar.widthAnchor.constraint(equalTo: topBar.widthAnchor, multiplier: 0.84)
            relative.priority = .defaultHigh
            let minimum = actionBar.widthAnchor.constraint(greaterThanOrEqualToConstant: 264)
            minimum.priority = UILayoutPriority(999)
            minimum.isActive = true
            NSLayoutConstraint.activate([
                actionBar.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
                actionBar.widthAnchor.constraint(lessThanOrEqualToConstant: 298),
                actionBar.widthAnchor.constraint(lessThanOrEqualTo: topBar.widthAnchor),
                relative
            ])
        } else {
            NSLayoutConstraint.activate([
                actionBar.leadingAnchor.constraint(equalTo: viewport?.leadingAnchor ?? container.leadingAnchor, constant: BearySpace.lg),
                actionBar.trailingAnchor.constraint(equalTo: viewport?.trailingAnchor ?? container.trailingAnchor, constant: -BearySpace.lg)
            ])
        }
        NSLayoutConstraint.activate([
            actionBar.bottomAnchor.constraint(equalTo: viewport?.bottomAnchor ?? container.safeAreaLayoutGuide.bottomAnchor,
                                              constant: -BearySpace.md - (viewport == nil ? 0 : container.safeAreaInsets.bottom)),
            stack.topAnchor.constraint(equalTo: actionBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: actionBar.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: actionBar.leadingAnchor, constant: paperTable == nil ? BearySpace.sm : 64),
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
            let freshBar = actionBar.alpha >= 1
            if freshBar {
                actionBar.alpha = 0
                if usesPaperMenu { actionBar.transform = CGAffineTransform(scaleX: 0.94, y: 0.94) }
            }
            topBar.transform = .identity
            if usesPaperMenu {
                UIView.animate(withDuration: PaperTiming.header, delay: 0,
                               options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                    self.topBar.alpha = 1
                }
                UIView.animate(withDuration: PaperTiming.toolbar, delay: freshBar ? 0.105 : 0,
                               options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                    self.actionBar.alpha = 1
                    self.actionBar.transform = .identity
                }
            } else {
                actionBar.transform = .identity
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                    self.topBar.alpha = 1
                    self.actionBar.alpha = 1
                })
            }
        } else {
            topBar.alpha = 1
            actionBar.alpha = 1
            topBar.transform = .identity
            actionBar.transform = .identity
        }
    }

    @objc func leavePapers() {
        guard paperTable != nil else { return }
        retireVisiblePaperReading()
        if isExecuting {
            retiringPapers = true
            topBar.isHidden = true
            actionBar.isHidden = true
            invalidatePaperPaths()
            return
        }
        deactivate()
    }

    @objc private func cancelTapped() {
        if paperTable != nil && isExecuting { return }
        deactivate()
    }

    @objc private func selectAllTapped() {
        guard ownsGlobalSelection, config.allowsSelectAll, !isExecuting, !awaitingPapers else { return }
        selected.toggleAll(config.allIds())
        publishPapers(animated: true)
        BearyHaptics.selection()
        updateChrome()
        layoutChecks(animatedShift: true)
    }

    @objc private func actionTapped(_ sender: UIButton) {
        guard ownsGlobalSelection, !isExecuting, config.actions.indices.contains(sender.tag),
              actionButtons.contains(where: { $0 === sender }) else { return }
        guard !awaitingPapers else { return }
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
            if success || self?.retiringPapers == true { self?.deactivate() } else { self?.sourceDidChange() }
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
        if let pan = paperPan, gestureRecognizer === pan { return canTurn(pan) }
        let point = gestureRecognizer.location(in: host.view)
        if gestureRecognizer === entryGesture {
            // 实况照片区域长按只播实况、不进多选（2026-12-15 Li 定）；
            // 正文/meta/非实况图长按照常进多选。
            let hit = host.view.hitTest(point, with: nil)
            guard !isActive, rowId(at: point) != nil,
                  !BearyLiveLongPress.isLivePhotoArea(hit) else { return false }
            if usesPaperMenu {
                // The final preview does not start selection from buttons or
                // the photo strip; their own tap/hold/pinch gestures remain intact.
                var target = hit
                while let view = target, !(view is UITableViewCell) {
                    if view is UIControl || view is UIImageView
                        || (view is UIScrollView && view !== paperTable) { return false }
                    target = view.superview
                }
            }
            return true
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
        #if DEBUG && targetEnvironment(simulator)
        if let table = paperTable, selected.contains(entryId),
           let cell = table.visibleCells.compactMap({ $0 as? BearyTimelineCell }).first(where: { $0.displayedEntryId == entryId }),
           let probe = cell.paperAXProbe {
            let x = gesture.location(in: table).x - table.bounds.minX
            let leading = table.effectiveUserInterfaceLayoutDirection == .rightToLeft ? table.bounds.width - x : x
            let succeeded = probe(leading >= 49 ? 0 : 1)
            foldButton.accessibilityValue = succeeded ? "handler.ok" : "handler.noop"
            return
        }
        #endif
        if let table = paperTable, selected.contains(entryId) {
            let x = gesture.location(in: table).x - table.bounds.minX
            let leading = table.effectiveUserInterfaceLayoutDirection == .rightToLeft ? table.bounds.width - x : x
            if leading < 49 { toggle(entryId); return }
            expandPaper(entryId)
            return
        }
        toggle(entryId)
    }

    private func toggle(_ entryId: String) {
        guard ownsGlobalSelection, !awaitingPapers, !isExecuting, !entryId.isEmpty else { return }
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
        publishPapers(animated: true, reveal: order.folded || !selected.contains(entryId) ? nil : entryId, moving: entryId)
        BearyHaptics.selection()
        updateChrome()
        layoutChecks(animatedShift: true)
    }

    private func rowId(at point: CGPoint) -> String? {
        for (entryId, original, rowView) in config.visibleRows() {
            if (rowView as? BearyTimelineCell)?.paperUnfoldPending == true { continue }
            var frame = original
            if paperTable != nil, let rowView, rowView.layer.animation(forKey: "paper.move") != nil,
               let live = rowView.layer.presentation() {
                frame.origin.y += live.frame.minY - rowView.frame.minY
                frame.size.height = live.frame.height
            }
            // 多选态命中区：左界统一扩到勾选区（原位左侧 rowShift），
            // 右界取当前 frame 右缘。选中卡 frame 已含右移 rowShift，
            // 左扩须叠加这段右移，右缘才不被截回原位——否则选中卡
            // 右侧 rowShift 一条点不到，取消后同一处又能点。
            // 未选 [minX-rowShift, maxX]、选中 [minX-2*rowShift, maxX]，
            // 左界同为原位左侧 rowShift，取消后原地再点仍命中。
            let hit: CGRect
            if isActive, usesPaperMenu, rowView is BearyTimelineCell {
                // A paper row spans its cell; the leading rail is inside it in both directions.
                hit = frame
            } else if isActive, rowView is BearyBatchShiftable {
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
            let amount = usesPaperMenu && rowView.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -rowShift : rowShift
            let targetTx: CGFloat = selected.contains(entryId) ? amount : 0
            for shiftView in shiftViews(for: rowView) {
                if targetTx != 0 { shiftedViews.add(shiftView) }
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
        guard !retiringPapers, ownsGlobalSelection, let host = host else { return }
        // N1：多选态开着时系统字号跨 AX 档（设置/快捷方式改字号回前台），
        // 操作条行列须跟着换——本控制器无 trait 回调，逐帧 tick 里比对
        // 档位，跨档才整条重建 overlay（选择态不动）。
        let wantsAccessibilityLayout = (host.view.traitCollection.preferredContentSizeCategory.isAccessibilityCategory || (paperTable != nil && host.view.bounds.width < (usesPaperMenu ? 300 : 384)))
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
        var bindings = Set<BearyBatchRowBinding>()
        var hasher = Hasher()
        hasher.combine(host.view.bounds.width)
        hasher.combine(host.view.bounds.height)
        hasher.combine(host.view.subviews.count)
        if let top = host.view.subviews.last { hasher.combine(ObjectIdentifier(top)) }
        for (entryId, _, rowView) in rows {
            hasher.combine(entryId)
            hasher.combine(selected.contains(entryId))
            if let rowView {
                let binding = BearyBatchRowBinding.bind(rowView, entryID: entryId, owner: self)
                bindings.insert(binding)
                hasher.combine(ObjectIdentifier(binding))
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
        for old in visibleBindings.subtracting(bindings) {
            old.clearActions()
            old.removeCheck()
        }
        visibleBindings = bindings
        updateAccessibility(bindings)
        applyRowShift(animated: animatedShift, rows: rows)
        for binding in bindings {
            guard let rowView = binding.row else { continue }
            let marked = selected.contains(binding.entryID)
            guard marked || usesPaperMenu else {
                hideCheck(binding, exiting: false, animated: true)
                continue
            }
            let previous = binding.check
            guard let view = binding.showCheck(make: makeCheckView) else { continue }
            var checkX = BearySpace.sm + 12 - (rowView is BearyBatchShiftable ? 0 : rowShift)
            var checkY = paperTable == nil ? rowView.bounds.midY : min(lip / 2, rowView.bounds.midY)
            if usesPaperMenu, let cell = rowView as? BearyTimelineCell {
                checkX = cell.paperCheckCenter
                checkY = min(marked ? 29 : 25, cell.bounds.midY)
                if cell.effectiveUserInterfaceLayoutDirection == .rightToLeft { checkX = cell.bounds.width - checkX }
                if let dot = view.subviews.first as? UIImageView {
                    let wasMarked = dot.image != nil
                    dot.backgroundColor = marked ? BearyColors.orange : BearyColors.surface1Warm
                    dot.layer.borderWidth = marked ? 1 : 1.55
                    dot.layer.bearyDynamicBorderColor = marked ? BearyColors.orange : BearyColors.alpha(BearyColors.gray, 0.6)
                    dot.image = marked ? UIImage(systemName: "checkmark", withConfiguration:
                        UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)) : nil
                    if view === previous, marked != wasMarked {
                        dot.layer.removeAllAnimations()
                        dot.transform = .identity
                        if BearyMotion.animated(true), dot.window != nil {
                            dot.transform = CGAffineTransform(scaleX: marked ? 0.82 : 0.85,
                                                              y: marked ? 0.82 : 0.85)
                            let peak: CGFloat = marked ? 1.09 : 1.015
                            UIView.animateKeyframes(withDuration: PaperTiming.check, delay: 0,
                                options: [.beginFromCurrentState, .allowUserInteraction], animations: {
                                    UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.55) {
                                        dot.transform = CGAffineTransform(scaleX: peak, y: peak)
                                    }
                                    UIView.addKeyframe(withRelativeStartTime: 0.55, relativeDuration: 0.45) {
                                        dot.transform = .identity
                                    }
                                })
                        }
                    }
                }
            }
            view.bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
            view.center = CGPoint(x: checkX, y: checkY)
            if view !== previous {
                BearyMotion.popIn(view)
            } else if view.alpha < 1 {
                let restore = {
                    view.alpha = 1
                    view.transform = CGAffineTransform.identity
                }
                if BearyMotion.animated(true), view.window != nil {
                    UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                                   options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                                   animations: restore)
                } else {
                    restore()
                }
            }
        }
        host.view.bringSubviewToFront(topBar)
        host.view.bringSubviewToFront(actionBar)
    }

    private func hideCheck(_ binding: BearyBatchRowBinding, exiting: Bool, animated: Bool) {
        guard let view = binding.check else { return }
        guard animated, BearyMotion.animated(true), view.window != nil else {
            binding.removeCheck()
            return
        }
        guard let ticket = binding.beginFade() else { return }
        let paperExit = usesPaperMenu && exiting
        UIView.animate(withDuration: paperExit ? PaperTiming.dismiss : (exiting ? BearyMotion.normal : BearyMotion.micro), delay: 0,
                       options: [paperExit ? .curveEaseIn : .curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
            view.alpha = 0
            if paperExit { view.transform = CGAffineTransform(scaleX: 0.78, y: 0.78) }
            else if !exiting { view.transform = CGAffineTransform(scaleX: 0.92, y: 0.92) }
        }, completion: { [weak binding] _ in binding?.finishFade(ticket) })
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
        if usesPaperMenu {
            let dot = UIImageView(frame: CGRect(x: 0.5, y: 0.5, width: 23, height: 23))
            dot.backgroundColor = BearyColors.orange
            dot.layer.cornerRadius = dot.bounds.height / 2
            dot.contentMode = .center
            dot.tintColor = .white
            dot.isAccessibilityElement = false
            view.isUserInteractionEnabled = false
            view.addSubview(dot)
            return view
        }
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
        if usesPaperMenu {
            if selectAllButton.title(for: .normal) != selectAllButton.accessibilityLabel {
                selectAllButton.setTitle(selectAllButton.accessibilityLabel, for: .normal)
            }
            return
        }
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
        if paperTable != nil {
            foldButton.accessibilityIdentifier = "batch.count"
            #if DEBUG && targetEnvironment(simulator)
            if BearyScreenshotSeed.isSeedEnabled && ProcessInfo.processInfo.arguments.contains("-BearyPileAX") {
                foldButton.accessibilityValue = UIAccessibility.isReduceMotionEnabled ? "system.rm" : "system.normal"
            }
            #endif
            let countTitle = String(format: NSLocalizedString("paper.count", comment: ""), selected.count)
            if foldButton.title(for: .normal) != countTitle {
                foldButton.setTitle(countTitle, for: .normal)
                if let previous = lastAnnouncedCount, previous != selected.count,
                   BearyMotion.animated(true), let label = foldButton.titleLabel, label.window != nil {
                    label.layer.removeAllAnimations()
                    label.alpha = 0.4
                    label.transform = CGAffineTransform(translationX: 0, y: selected.count > previous ? 5 : -5)
                    UIView.animate(withDuration: PaperTiming.count, delay: 0,
                                   options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                        label.alpha = 1
                        label.transform = .identity
                    }
                }
            }
            foldButton.accessibilityLabel = String(format: NSLocalizedString("batch.selected_count_format", comment: ""), selected.count)
            foldButton.accessibilityHint = NSLocalizedString(order.folded ? "wishwall.expand" : "wishwall.collapse", comment: "")
            foldButton.isEnabled = !selected.isEmpty && !isExecuting
        }
        let enabled = !selected.isEmpty && !isExecuting
        if let more = paperMoreButton {
            more.isEnabled = enabled
            let generation = overlayGeneration
            let selection = selected.ids
            let choices = [1, 3, 4].map { index in
                let action = config.actions[index]
                return UIAction(title: action.title, image: BearyIconImages.image(named: action.iconName, pointSize: 22),
                                identifier: UIAction.Identifier("batch.menu." + action.key)) { [weak self] _ in
                    guard let self, self.overlayGeneration == generation, self.ownsGlobalSelection,
                          self.selected.ids == selection, self.actionButtons.indices.contains(index) else { return }
                    self.actionTapped(self.actionButtons[index])
                }
            }
            more.menu = UIMenu(children: choices)
        }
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

// MARK: - Today and Diary use the host table's single scrolling surface.
extension Entry {
    var canJoinPaperSelection: Bool {
        isContentExposable && !isDeviceOnly && id?.isEmpty == false
    }
}

extension BearyBatchSelectController {
    func installPapers(in table: UITableView, source: @escaping () -> [[Entry]]) {
        paperTable = table
        paperSource = source
        table.register(BearyTimelineCell.self, forCellReuseIdentifier: Self.paperReuse)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(turnPaper(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        table.addGestureRecognizer(pan)
        table.panGestureRecognizer.require(toFail: pan)
        paperPan = pan
        for name in [UIAccessibility.reduceMotionStatusDidChangeNotification,
                     UIAccessibility.voiceOverStatusDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(paperAccessibilityChanged),
                                                   name: name, object: nil)
        }
        paperAccessibilityChanged()
    }

    private var permitsPaperMotion: Bool {
        BearyPaperOrder.allowsTurn(motion: BearyMotion.animated(true),
                                   reduceMotion: UIAccessibility.isReduceMotionEnabled,
                                   voiceOver: UIAccessibility.isVoiceOverRunning)
    }

    @objc private func paperAccessibilityChanged() {
        let enabled = permitsPaperMotion
        let interrupted = turn != nil
        turn = nil
        paperPan?.isEnabled = enabled
        guard !enabled, ownsGlobalSelection, !retiringPapers, !awaitingPapers else { return }
        clearPendingUnfoldRows()
        for cell in paperTable?.visibleCells ?? [] {
            for key in ["paper.move", "paper.edge", "paper.lift"] { cell.layer.removeAnimation(forKey: key) }
        }
        if interrupted {
            UIView.performWithoutAnimation {
                publishPapers(animated: false)
                layoutChecks()
            }
        }
    }

    func invalidatePaperPaths() {
        paperEstimates.removeAll()
        paperPaths.removeAll()
        emptyPaths.removeAll()
        turn = nil
    }

    func paperSourcePath(_ path: IndexPath) -> IndexPath? {
        if emptyPaths.contains(path) { return nil }
        return paperPaths[path] ?? path
    }

    private func retireVisiblePaperReading() {
        for case let cell as BearyTimelineCell in paperTable?.visibleCells ?? [] {
            cell.retirePaperReading()
        }
    }

    func waitForPaperSource(_ waiting: Bool) {
        if waiting { retireVisiblePaperReading() }
        awaitingPapers = waiting
        if waiting { invalidatePaperPaths() } else { sourceDidChange() }
    }

    func paperDisplayPath(for source: IndexPath) -> IndexPath? {
        if paperPaths.isEmpty { return source }
        return paperPaths.first { $0.value == source }?.key
    }

    func paperEstimate(_ path: IndexPath) -> CGFloat {
        if emptyPaths.contains(path) { return 0 }
        if let id = paperEstimates[path], order.folded || order.focus != id {
            return lip + (order.folded ? CGFloat(min(2, max(0, order.shown.count - 1))) * 5 : 0)
        }
        return 180
    }

    func paperHeight(_ path: IndexPath) -> CGFloat {
        if emptyPaths.contains(path) { return 0 }
        return UITableView.automaticDimension
    }

    private var lip: CGFloat { max(46, ceil(BearyDynamicType.diaryBodyFont().lineHeight) + 24) }

    func paperCell(_ table: UITableView, _ path: IndexPath, entry: Entry,
                   owner: BearyBookmarkProjection.Owner?, usesPlainPaperFallback: Bool = false) -> UITableViewCell? {
        guard ownsGlobalSelection, !retiringPapers, let id = entry.id, selected.contains(id) else { return nil }
        guard entry.canJoinPaperSelection,
              let cell = table.dequeueReusableCell(withIdentifier: Self.paperReuse, for: path)
                as? BearyTimelineCell else { return UITableViewCell() }
        cell.isHidden = false
        cell.prepareTodaySheet(usesPlainPaperFallback: usesPlainPaperFallback)
        cell.configure(entry: entry, paper: true, footerSourceOwner: owner)
        cell.setFoldedPaperDepth(order.folded ? min(2, max(0, order.shown.count - 1)) : 0)
        cell.setPaperExposure(order.folded || order.focus != id ? lip : nil)
        cell.accessibilityIdentifier = order.folded ? "paper.folded" : (order.focus == id ? "paper.open" : "paper.covered")
        cell.isAccessibilityElement = true
        cell.accessibilityTraits = [.button, .selected]
        cell.accessibilityElementsHidden = false
        let activation = selectionGeneration
        let sourceOwner = owner ?? BearyBookmarkStore.currentOwner()
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        cell.paperReadingAllowed = { [weak self, weak cell] in
            guard let self, let cell, let ticket, self.selectionGeneration == activation,
                  self.ownsGlobalSelection, !self.retiringPapers, !self.awaitingPapers,
                  UIApplication.shared.applicationState == .active, !BearyAppLockManager.shared.isLocked,
                  cell.displayedEntryId == id, self.selected.contains(id),
                  sourceOwner == BearyBookmarkStore.currentOwner(),
                  BearyLocalClearDurableState.acceptsLocalMutation(ticket) else { return false }
            return true
        }
        let originalPath = paperPaths[path]
        let revision = entry.updatedAt
        cell.paperSourceAllows = { [weak self] currentRevision in
            guard let self, let originalPath, self.paperPaths[path] == originalPath,
                  currentRevision == revision, let sections = self.paperSource?(),
                  sections.indices.contains(originalPath.section),
                  sections[originalPath.section].indices.contains(originalPath.row) else { return false }
            let source = sections[originalPath.section][originalPath.row]
            return source.id == id && source.updatedAt == revision && source.canJoinPaperSelection
        }
        let expand: (UIAccessibilityCustomAction) -> Bool = { [weak self, weak cell, weak table] action in
            guard let self, let cell, self.ownsGlobalSelection, !self.isExecuting,
                  cell.paperReadingAllowed?() == true, cell.displayedEntryId == id, table?.cellForRow(at: path) === cell,
                  cell.accessibilityCustomActions?.first === action, self.selected.contains(id) else { return false }
            return self.expandPaper(id)
        }
        let remove: (UIAccessibilityCustomAction) -> Bool = { [weak self, weak cell, weak table] action in
            guard let self, let cell, self.ownsGlobalSelection, !self.isExecuting, !self.retiringPapers,
                  cell.paperReadingAllowed?() == true, cell.displayedEntryId == id, table?.cellForRow(at: path) === cell,
                  cell.accessibilityCustomActions?.last === action,
                  self.selected.contains(id), !self.awaitingPapers else { return false }
            self.toggle(id)
            return !self.selected.contains(id)
        }
        cell.makePaperActions = {
            [
                UIAccessibilityCustomAction(name: NSLocalizedString("wishwall.expand", comment: ""), actionHandler: expand),
                UIAccessibilityCustomAction(name: NSLocalizedString("tag_picker.unselected", comment: ""), actionHandler: remove)
            ]
        }
        cell.accessibilityCustomActions = cell.makePaperActions?()
        #if DEBUG && targetEnvironment(simulator)
        if BearyScreenshotSeed.isSeedEnabled, BearyScreenshotSeed.requestedPage == .timeline,
           ProcessInfo.processInfo.arguments.contains("-BearyPileAX") {
            // XCUITest cannot drive the VoiceOver rotor. Exercise the exact registered handlers.
            cell.paperAXProbe = { [weak cell] index in
                if index == 0, ProcessInfo.processInfo.arguments.contains("-BearyPileReseal") {
                    guard let cell, let old = cell.accessibilityCustomActions, old.count == 2 else { return false }
                    return cell.probePaperReseal { !expand(old[0]) && !remove(old[1]) }
                }
                guard let actions = cell?.accessibilityCustomActions, actions.count == 2 else { return false }
                return index == 0 ? expand(actions[0]) : remove(actions[1])
            }
        }
        #endif
        return cell
    }

    private func clearPendingUnfoldRows() {
        hasPendingUnfoldRows = false
        for case let cell as BearyTimelineCell in paperTable?.visibleCells ?? [] {
            cell.setPaperUnfoldPending(false, animated: false)
        }
    }

    // The existing selection display link reveals an unfolded row only when
    // the moving front sheet has cleared that row's actual presentation frame.
    // No timer or fixed delay; an interrupted spring / Reduce Motion is safe.
    private func revealUnfoldRowsIfClear() {
        guard hasPendingUnfoldRows, let table = paperTable else { return }
        let cells = table.visibleCells.compactMap { $0 as? BearyTimelineCell }
        let animating = cells.filter { !$0.paperUnfoldPending && $0.layer.animation(forKey: "paper.move") != nil }
        // The spring may have been scheduled but not presented on the first tick.
        guard animating.allSatisfy({ $0.layer.presentation() != nil }) else { return }
        let moving = animating.compactMap { $0.layer.presentation()?.frame }
        for cell in cells where cell.paperUnfoldPending {
            let blocked = moving.contains { frame in
                let overlap = frame.intersection(cell.frame)
                return !overlap.isNull && overlap.height > 0.5 && overlap.width > 0.5
            }
            if !blocked {
                cell.setPaperUnfoldPending(false, animated: permitsPaperMotion)
            }
        }
        hasPendingUnfoldRows = cells.contains { $0.paperUnfoldPending }
    }

    private func publishPapers(animated: Bool, reveal: String? = nil, moving: String? = nil, unfolding: Bool = false) {
        guard let table = paperTable, let source = paperSource else { return }
        clearPendingUnfoldRows()
        let previous = order.focus
        let oldOffset = table.contentOffset
        var positions = [String: CGRect]()
        for case let cell as BearyTimelineCell in table.visibleCells {
            if let id = cell.displayedEntryId, positions[id] == nil {
                positions[id] = (cell.layer.presentation()?.frame ?? cell.frame).offsetBy(dx: 0, dy: -oldOffset.y)
            }
        }
        invalidatePaperPaths()
        var revealPath: IndexPath?
        if isActive && !selected.isEmpty {
            let sections = source()
            var paths = [IndexPath]()
            var ids = [String]()
            for (section, rows) in sections.enumerated() {
                for (row, entry) in rows.enumerated() {
                    paths.append(IndexPath(row: row, section: section))
                    ids.append(entry.canJoinPaperSelection ? (entry.id ?? "") : "")
                }
            }
            order.publish(ids, selected.ids)
            for (index, slot) in order.slots.enumerated() {
                let path = paths[index]
                guard let slot else { emptyPaths.insert(path); continue }
                paperPaths[path] = paths[slot]
                if selected.contains(ids[slot]) { paperEstimates[path] = ids[slot] }
                if ids[slot] == (reveal ?? order.focus) { revealPath = path }
            }
        } else {
            order = BearyPaperOrder()
            savedPaperInset = nil
        }
        let move = animated && permitsPaperMotion && table.window != nil
        UIView.performWithoutAnimation {
            table.reloadData()
            table.layoutIfNeeded()
            if let path = revealPath, animated, !order.folded || reveal != nil, (previous != order.focus || reveal != nil || order.folded) {
                let rect = table.rectForRow(at: path)
                let visibleTop = max(table.contentOffset.y + table.adjustedContentInset.top, topBar.convert(topBar.bounds, to: table).maxY)
                let visibleBottom = min(table.contentOffset.y + table.bounds.height - table.adjustedContentInset.bottom, actionBar.convert(actionBar.bounds, to: table).minY)
                if let inset = savedPaperInset, !order.folded {
                    let low = -table.adjustedContentInset.top
                    let high = table.contentSize.height - table.bounds.height + table.adjustedContentInset.bottom
                    table.contentOffset.y = max(low, min(high, rect.minY - inset))
                    savedPaperInset = nil
                } else if rect.minY < visibleTop || rect.minY + lip > visibleBottom {
                    table.scrollToRow(at: path, at: .middle, animated: false)
                }
                table.layoutIfNeeded()
            }
        }
        guard move else { return }
        for case let cell as BearyTimelineCell in table.visibleCells {
            guard let id = cell.displayedEntryId else { continue }
            guard let y = positions.removeValue(forKey: id) else {
                if unfolding, selected.contains(id) {
                    cell.setPaperUnfoldPending(true, animated: false)
                    hasPendingUnfoldRows = true
                }
                continue
            }
            let delta = y.minY + table.contentOffset.y - cell.frame.minY
            guard abs(delta) > 0.5 || abs(y.height - cell.bounds.height) > 0.5 else { continue }
            cell.animatePaperMove(from: delta, previousHeight: y.height, lifted: id == (moving ?? reveal))
        }
    }

    @objc private func foldPapers() {
        guard ownsGlobalSelection, !awaitingPapers, !isExecuting, !selected.isEmpty, let table = paperTable else { return }
        if !order.folded {
            savedPaperInset = paperEstimates.first { $0.value == order.focus }.map {
                table.rectForRow(at: $0.key).minY - table.contentOffset.y
            }
        }
        let unfolding = order.folded
        order.folded.toggle()
        updateChrome()
        publishPapers(animated: true, reveal: order.folded ? order.shown.last : order.focus, unfolding: unfolding)
        layoutChecks()
    }

    @discardableResult
    private func expandPaper(_ id: String) -> Bool {
        guard ownsGlobalSelection, !retiringPapers, !awaitingPapers, !isExecuting,
              selected.contains(id), order.shown.contains(id), paperTable != nil else { return false }
        if order.folded { foldPapers(); return !order.folded }
        guard order.focus != id else { return false }
        order.focus = id
        publishPapers(animated: true, reveal: id)
        layoutChecks()
        BearyHaptics.selection()
        return order.focus == id
    }

    private func canTurn(_ pan: UIPanGestureRecognizer) -> Bool {
        guard ownsGlobalSelection, !awaitingPapers, !isExecuting, !order.folded,
              !retiringPapers, permitsPaperMotion, turn == nil,
              let table = paperTable, let focus = order.focus,
              let index = order.shown.firstIndex(of: focus) else { return false }
        let velocity = pan.velocity(in: table)
        let point = pan.location(in: table)
        let start = CGPoint(x: point.x, y: point.y - pan.translation(in: table).y)
        let next = index + (velocity.y < 0 ? 1 : -1)
        let leading = table.effectiveUserInterfaceLayoutDirection == .rightToLeft
            ? table.bounds.maxX - start.x : start.x - table.bounds.minX
        guard abs(velocity.y) > abs(velocity.x), leading >= 49, order.shown.indices.contains(next),
              let path = table.indexPathForRow(at: start),
              let cell = table.cellForRow(at: path) as? BearyTimelineCell,
              cell.displayedEntryId == focus, start.y - cell.frame.minY < lip,
              let adjacent = table.visibleCells.compactMap({ $0 as? BearyTimelineCell })
                .first(where: { $0.displayedEntryId == order.shown[next] }) else { return false }
        turn = (cell, adjacent, order.shown[next], velocity.y < 0 ? -1 : 1)
        return true
    }

    @objc private func turnPaper(_ pan: UIPanGestureRecognizer) {
        guard let table = paperTable, let pair = turn else { return }
        guard permitsPaperMotion else { paperAccessibilityChanged(); return }
        guard ownsGlobalSelection, !retiringPapers, !awaitingPapers, !isExecuting,
              let origin = order.focus, pair.from.displayedEntryId == origin, let id = pair.to.displayedEntryId,
              id == pair.destination, selected.contains(id),
              table.indexPath(for: pair.from) != nil, table.indexPath(for: pair.to) != nil else {
            turn = nil
            if ownsGlobalSelection && !retiringPapers && !awaitingPapers { publishPapers(animated: false) }
            return
        }
        let distance = pan.translation(in: table).y * pair.direction
        let span = min(190, max(72, pair.from.paperNaturalHeight - lip))
        let progress = min(1, max(0, distance / span))
        let ending = pan.state == .ended || pan.state == .cancelled || pan.state == .failed
        var commit = false
        if ending {
            guard permitsPaperMotion else { paperAccessibilityChanged(); return }
            commit = order.finishTurn(from: origin, to: id, ended: pan.state == .ended && !isExecuting,
                                      allowed: permitsPaperMotion, progress: Double(progress),
                                      velocity: Double(pan.velocity(in: table).y * pair.direction))
        }
        let update = {
            pair.from.setPaperExposure(ending ? (commit ? self.lip : nil) :
                self.lip + (pair.from.paperNaturalHeight - self.lip) * (1 - progress))
            pair.to.setPaperExposure(ending ? (commit ? nil : self.lip) :
                self.lip + (pair.to.paperNaturalHeight - self.lip) * progress)
            table.beginUpdates()
            table.endUpdates()
            table.layoutIfNeeded()
        }
        if ending {
            turn = nil
            if commit {
                pair.from.accessibilityIdentifier = "paper.covered"
                pair.to.accessibilityIdentifier = "paper.open"
                BearyHaptics.selection()
            }
            guard pan.state == .ended, permitsPaperMotion else {
                UIView.performWithoutAnimation(update)
                return
            }
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, usingSpringWithDamping: 0.94,
                           initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: update)
        } else {
            guard permitsPaperMotion else { paperAccessibilityChanged(); return }
            UIView.performWithoutAnimation(update)
        }
    }
}
