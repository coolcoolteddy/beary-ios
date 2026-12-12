import UIKit

// ===== 时间线抽屉：压在时间线下面 =====
// 2026-12-11 新形态（Li 定，按预览 v5 第 2 项）：抽屉压在时间线下面，
// 时间线右滑露出抽屉、无遮罩；左滑或点时间线收回。
// 结构：抽屉视图沉在 Chrome 内容下面（宿主插到底层，见 BearyChromeDrawer）；
// 面板静止在抽屉位不动，进度只通知宿主把内容（顶栏＋各页）右移面板宽。
// 头行：只有「整理」纯文字（左上，约 22pt），不再放关闭钮；关闭靠面板左滑、
// 内容左滑、点时间线、顶栏菜单钮。
// 内容行：合集／收藏／草稿箱／回收站／暗格五行（2026-12-09 Li 定顺序；
// 合集在最上面，点按走 presentCollections；草稿箱点按走现成
// presentDraftBoxFromChrome，暗格行不带篇数）；标签／写日记行已删
// （2026-12-09 v2 定版），不落抽屉；年度回顾不放进抽屉（回顾页里本来就有）。
// 底部贴底一行「设置」（2026-12-10 Li 定：设置入口挪到抽屉；与上面五行
// 隔一条线，图标走官方手绘包设置图标，点按走 presentSettings）。
// 手势：打开由宿主（Chrome）的左边缘 pan 驱动（begin／update／finish 三段）；
// 关闭由面板上的左滑 pan、宿主内容上的左滑 pan、点时间线触发；1:1 跟手，
// 滑过抽屉宽 1/3 或一甩即完成，不够回弹；减动效时位移动画 duration 0 瞬时到位。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await。

/// 时间线抽屉度量（裸数值一律收这里，不散落各处）。
private enum BearyTimelineDrawerMetrics {
    /// 面板宽：窄屏 320pt；iPad 上限 340pt；均不超过屏宽 80%。
    static let phoneWidth: CGFloat = 320
    static let padWidth: CGFloat = 340
    static let widthRatio: CGFloat = 0.8
    /// 跟手完成阈值：滑过抽屉宽 1/3 即开／关（开比关容易，见 SCOPE §5）。
    static let completionThreshold: CGFloat = 1.0 / 3.0
    /// 一甩即开／关的松手速度（pt/s）。
    static let flickVelocity: CGFloat = 500
    /// 标题行高（与顶栏 60pt 同高，标题落在与顶栏 logo 行同一高度）。
    static let headerHeight: CGFloat = 60
    /// 标题字号（约 22pt，Threads 截图折算；走 title2 缩放曲线跟系统字号）。
    static let titleFontSize: CGFloat = 22
    /// 内容行高（44pt 命中目标之上，留 8pt 余量）。
    static let rowHeight: CGFloat = 52
    /// 抽屉底设置行分隔线高（1pt 细线，BearyColors.line）。
    static let settingsSeparatorHeight: CGFloat = 1
    /// 进度下限（关）／上限（开）。
    static let progressClosed: CGFloat = 0
    static let progressOpen: CGFloat = 1
}

/// 时间线抽屉（压在时间线下面）：面板＋头行＋内容行，面板自身不动，
/// 进度由宿主把内容右移来呈现。
final class BearyTimelineDrawerViewController: UIViewController {

    /// 抽屉标题（Li 定 2026-12-07：写「整理」，走 xcstrings key
    /// timeline.drawer.title；后续改标题只改 catalog 值，或由调用方
    /// 给 drawerTitle 赋值，label 文本随之更新，不用改本文件）。
    var drawerTitle: String = NSLocalizedString("timeline.drawer.title", comment: "") {
        didSet { titleLabel.text = drawerTitle }
    }

    /// 抽屉是否处于打开态（打开中途跟手时也算打开，避免重复触发）。
    private(set) var isOpen = false

    /// 打开完成／关闭完成时通知宿主（宿主据此同步入口状态）。
    var onOpenStateChanged: ((Bool) -> Void)?

    /// 进度变化时通知宿主（宿主据此平移内容＋交界柔影；交互跟手时每帧调一次，
    /// 动画时在动画块内调一次、与内容位移动画同拍）。
    var onProgressChanged: ((CGFloat) -> Void)?

    /// 回收站行点按（宿主接线：打开回收站页；与时间线旧 pill 同口径，
    /// 本文件只定义回调，不做页面跳转）。
    var onOpenTrash: (() -> Void)?
    /// 合集行点按（宿主接线：打开合集页；与 onOpenTrash 同口径）。
    var onOpenCollections: (() -> Void)?

    /// 草稿箱行点按（宿主接线：打开草稿箱页；与 onOpenTrash 同口径，
    /// 本文件只定义回调，不做页面跳转）。
    var onOpenDrafts: (() -> Void)?

    /// 已归档行点按（宿主接线：打开已归档列表；与 onOpenTrash 同口径，
    /// 本文件只定义回调，不做页面跳转）。
    var onOpenArchived: (() -> Void)?

    /// 收藏行点按（宿主接线：打开收藏列表；与 onOpenTrash 同口径，
    /// 本文件只定义回调，不做页面跳转）。
    var onOpenFavorites: (() -> Void)?

    /// 设置行点按（2026-12-10 Li 定：设置入口挪到抽屉；宿主接线 presentSettings，
    /// 与 onOpenTrash 同口径，本文件只定义回调，不做页面跳转）。
    var onOpenSettings: (() -> Void)?

    /// 当前面板宽（窄屏 320／iPad 上限 340／不超过屏宽 80%）。
    var drawerWidth: CGFloat {
        let boundsWidth = view.bounds.width
        guard boundsWidth > BearyTimelineDrawerMetrics.progressClosed else {
            return BearyTimelineDrawerMetrics.phoneWidth
        }
        let cap: CGFloat
        if UIDevice.current.userInterfaceIdiom == .pad {
            cap = BearyTimelineDrawerMetrics.padWidth
        } else {
            cap = BearyTimelineDrawerMetrics.phoneWidth
        }
        return min(boundsWidth * BearyTimelineDrawerMetrics.widthRatio, cap)
    }

    private var progress: CGFloat = BearyTimelineDrawerMetrics.progressClosed
    private var interactiveStartProgress: CGFloat = BearyTimelineDrawerMetrics.progressClosed
    private var closePanStartProgress: CGFloat = BearyTimelineDrawerMetrics.progressOpen

    private let panelView = UIView()
    private let headerView = UIView()
    private let titleLabel = UILabel()
    private let bodyView = UIView()
    private let settingsSeparatorView = UIView()
    private var panelWidthConstraint: NSLayoutConstraint!

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isHidden = true
        // 读屏：抽屉打开时焦点留在抽屉内，不读到后面被遮住的 feed。
        view.accessibilityViewIsModal = true
        buildPanel()
        buildHeader()
        buildBody()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        panelWidthConstraint.constant = drawerWidth
        applyProgress()
    }

    // MARK: - 搭建

    private func buildPanel() {
        // 面板：静止在抽屉位（左缘贴屏左、全高），自身不滑、不圆角——
        // 内容右移后露出的就是它，右缘与内容左缘贴合为一条直线。
        panelView.backgroundColor = BearyColors.bg
        panelView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panelView)
        panelWidthConstraint = panelView.widthAnchor.constraint(equalToConstant: drawerWidth)
        NSLayoutConstraint.activate([
            panelView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panelView.topAnchor.constraint(equalTo: view.topAnchor),
            panelView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            panelWidthConstraint,
        ])
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleClosePan(_:)))
        panelView.addGestureRecognizer(pan)
    }

    private func buildHeader() {
        // 头行：只有「整理」纯文字（左上，约 22pt），不再放关闭钮
        // （2026-12-11 新形态：关闭靠左滑／点时间线／菜单钮）。
        headerView.translatesAutoresizingMaskIntoConstraints = false
        panelView.addSubview(headerView)
        NSLayoutConstraint.activate([
            headerView.leadingAnchor.constraint(equalTo: panelView.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: panelView.trailingAnchor),
            headerView.topAnchor.constraint(equalTo: panelView.safeAreaLayoutGuide.topAnchor),
            headerView.heightAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.headerHeight),
        ])
        titleLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: BearyTimelineDrawerMetrics.titleFontSize, weight: .bold), textStyle: .title2)
        titleLabel.textColor = BearyColors.ink
        titleLabel.text = drawerTitle
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        // 读屏：标题是抽屉的落点（打开时焦点移到这里，见 open）；
        // 抽屉无可见关闭钮，关闭走自定义动作（标题与每行都有）与
        // 系统 escape 手势（accessibilityPerformEscape）。
        titleLabel.isAccessibilityElement = true
        titleLabel.accessibilityTraits = .header
        titleLabel.accessibilityCustomActions = [makeCloseAccessibilityAction()]
        headerView.addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: BearySpace.lg),
            titleLabel.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -BearySpace.lg),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
        ])
    }

    private func buildBody() {
        // 内容区：合集／收藏／草稿箱／回收站／暗格五行（2026-12-09 Li 定；
        // 合集在最上面，点按走 presentCollections；收藏在合集之后，点按走
        // presentFavorites；草稿箱点按走现成 presentDraftBoxFromChrome，
        // 暗格行不带篇数）；标签／写日记行已删，不落抽屉；年度回顾不放进抽屉（回顾页里本来就有）。
        bodyView.translatesAutoresizingMaskIntoConstraints = false
        panelView.addSubview(bodyView)
        NSLayoutConstraint.activate([
            bodyView.leadingAnchor.constraint(equalTo: panelView.leadingAnchor),
            bodyView.trailingAnchor.constraint(equalTo: panelView.trailingAnchor),
            bodyView.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            bodyView.bottomAnchor.constraint(equalTo: panelView.bottomAnchor),
        ])
        let stack = UIStackView(arrangedSubviews: [
            makeRow(iconName: "icon_layers", titleKey: "collections.title", action: #selector(didTapCollectionsRow)),
            makeRow(iconName: "icon_bookmark", titleKey: "drawer.favorites", action: #selector(didTapFavoritesRow)),
            makeRow(iconName: "icon_tray", titleKey: "timeline.drawer.drafts", action: #selector(didTapDraftsRow)),
            makeRow(iconName: "icon_trash", titleKey: "timeline.drawer.trash", action: #selector(didTapTrashRow)),
            makeRow(iconName: "icon_archive", titleKey: "drawer.archived", action: #selector(didTapArchivedRow)),
        ])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        bodyView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bodyView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: bodyView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bodyView.topAnchor, constant: BearySpace.sm),
        ])
        // 设置行（2026-12-10 Li 定：设置入口挪到抽屉）：贴底、与上面五行
        // 隔一条线（BearyColors.line 1pt）；点按走 onOpenSettings。
        settingsSeparatorView.translatesAutoresizingMaskIntoConstraints = false
        settingsSeparatorView.backgroundColor = BearyColors.line
        bodyView.addSubview(settingsSeparatorView)
        let settingsRow = makeRow(iconName: "icon_settings", titleKey: "drawer.settings", action: #selector(didTapSettingsRow))
        bodyView.addSubview(settingsRow)
        NSLayoutConstraint.activate([
            settingsRow.leadingAnchor.constraint(equalTo: bodyView.leadingAnchor),
            settingsRow.trailingAnchor.constraint(equalTo: bodyView.trailingAnchor),
            settingsRow.bottomAnchor.constraint(equalTo: bodyView.safeAreaLayoutGuide.bottomAnchor),
            settingsSeparatorView.leadingAnchor.constraint(equalTo: bodyView.leadingAnchor),
            settingsSeparatorView.trailingAnchor.constraint(equalTo: bodyView.trailingAnchor),
            settingsSeparatorView.bottomAnchor.constraint(equalTo: settingsRow.topAnchor),
            settingsSeparatorView.heightAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.settingsSeparatorHeight),
        ])
    }

    /// 内容行：图标＋标题左对齐，整行可点；左 16 与标题对齐。
    private func makeRow(iconName: String, titleKey: String, action: Selector) -> UIButton {
        let button = BearyHit44Button(type: .system)
        button.setImage(BearyIconImages.image(named: iconName, pointSize: 24), for: .normal)
        button.imageView?.contentMode = .scaleAspectFit
        button.tintColor = BearyColors.ink
        button.imageEdgeInsets = UIEdgeInsets.zero
        button.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.md, bottom: 0, right: 0)
        button.contentHorizontalAlignment = .left
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.lg, bottom: 0, right: BearySpace.lg)
        button.setTitle(NSLocalizedString(titleKey, comment: ""), for: .normal)
        button.setTitleColor(BearyColors.ink, for: .normal)
        button.titleLabel?.font = BearyDynamicType.smallBodyFont()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.accessibilityLabel = NSLocalizedString(titleKey, comment: "")
        button.accessibilityCustomActions = [makeCloseAccessibilityAction()]
        button.addTarget(self, action: action, for: .touchUpInside)
        button.bearyAddPressFeedback()
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.rowHeight).isActive = true
        return button
    }

    /// 读屏关闭动作（标题与内容行共用）：抽屉 modal 锁焦点、无可见
    /// 关闭钮，读屏用户靠它（或 escape 手势）关抽屉。
    private func makeCloseAccessibilityAction() -> UIAccessibilityCustomAction {
        UIAccessibilityCustomAction(name: NSLocalizedString("timeline.drawer.close", comment: ""), target: self, selector: #selector(closeViaAccessibilityAction))
    }

    @objc private func closeViaAccessibilityAction() -> Bool {
        guard isOpen else { return false }
        close(animated: true)
        return true
    }

    /// 系统 escape 手势（双指 Z）关抽屉。
    override func accessibilityPerformEscape() -> Bool {
        guard isOpen else { return false }
        close(animated: true)
        return true
    }

    @objc private func didTapTrashRow() {
        onOpenTrash?()
    }

    @objc private func didTapCollectionsRow() {
        onOpenCollections?()
    }

    @objc private func didTapDraftsRow() {
        onOpenDrafts?()
    }

    @objc private func didTapArchivedRow() {
        onOpenArchived?()
    }

    @objc private func didTapFavoritesRow() {
        onOpenFavorites?()
    }

    @objc private func didTapSettingsRow() {
        onOpenSettings?()
    }

    // MARK: - 开／关

    /// 打开抽屉（已打开时 no-op；减动效时 duration 0 瞬时到位）。
    func open(animated: Bool) {
        if isOpen && progress >= BearyTimelineDrawerMetrics.progressOpen { return }
        // 只有从关到开的真过渡才移读屏焦点；交互关闭不够弹回打开态
        // 时焦点本就在抽屉内，不抢。
        let wasOpen = isOpen
        isOpen = true
        view.isHidden = false
        view.setNeedsLayout()
        view.layoutIfNeeded()
        animateProgress(to: BearyTimelineDrawerMetrics.progressOpen, animated: animated) { [weak self] in
            guard let self = self else { return }
            self.onOpenStateChanged?(true)
            if wasOpen == false {
                UIAccessibility.post(notification: .screenChanged, argument: self.titleLabel)
            }
        }
    }

    /// 关闭抽屉（已关好时 no-op；交互打开中途取消也走这里滑回并隐藏）。
    func close(animated: Bool) {
        if !isOpen && progress <= BearyTimelineDrawerMetrics.progressClosed { return }
        isOpen = false
        animateProgress(to: BearyTimelineDrawerMetrics.progressClosed, animated: animated) { [weak self] in
            guard let self = self else { return }
            self.view.isHidden = true
            self.onOpenStateChanged?(false)
        }
    }

    /// 交互打开开始（宿主左边缘 pan .began）：记下起播进度、亮出视图。
    func beginInteractiveOpen() {
        guard !isOpen else { return }
        interactiveStartProgress = progress
        view.isHidden = false
        view.setNeedsLayout()
        view.layoutIfNeeded()
        applyProgress()
    }

    /// 交互打开跟手（宿主左边缘 pan .changed）：进度＝起播进度＋手指位移／面板宽。
    func updateInteractiveOpen(translationX: CGFloat) {
        let width = drawerWidth
        guard width > BearyTimelineDrawerMetrics.progressClosed else { return }
        progress = min(max(interactiveStartProgress + translationX / width, BearyTimelineDrawerMetrics.progressClosed), BearyTimelineDrawerMetrics.progressOpen)
        applyProgress()
    }

    /// 交互打开松手（宿主左边缘 pan .ended）：滑过 1/3 或一甩即开，不够滑回。
    func finishInteractiveOpen(velocity: CGFloat) {
        if progress > BearyTimelineDrawerMetrics.completionThreshold || velocity > BearyTimelineDrawerMetrics.flickVelocity {
            open(animated: true)
        } else {
            close(animated: true)
        }
    }

    /// 交互关闭开始（面板左滑／内容左滑的 .began）：记下起播进度。
    func beginInteractiveClose() {
        closePanStartProgress = progress
    }

    /// 交互关闭跟手（.changed）：进度＝起播进度＋手指位移／面板宽。
    func updateInteractiveClose(translationX: CGFloat) {
        let width = drawerWidth
        guard width > BearyTimelineDrawerMetrics.progressClosed else { return }
        progress = min(max(closePanStartProgress + translationX / width, BearyTimelineDrawerMetrics.progressClosed), BearyTimelineDrawerMetrics.progressOpen)
        applyProgress()
    }

    /// 交互关闭松手（.ended）：滑回超 1/3 或向左一甩即关，不够弹回打开态。
    func finishInteractiveClose(velocity: CGFloat) {
        if progress < BearyTimelineDrawerMetrics.progressOpen - BearyTimelineDrawerMetrics.completionThreshold || velocity < -BearyTimelineDrawerMetrics.flickVelocity {
            close(animated: true)
        } else {
            open(animated: true)
        }
    }

    // MARK: - 内部

    /// 按当前进度摆内容（面板自身不动，静止在抽屉位；进度只通知宿主平移
    /// 内容，减动效时动画 duration 已为 0，位移瞬时到位，不另分支）。
    private func applyProgress() {
        onProgressChanged?(progress)
    }

    /// 进度动画（弹簧与全页退场同档；减动效时 duration 0 即瞬时到位）。
    private func animateProgress(to target: CGFloat, animated: Bool, completion: (() -> Void)? = nil) {
        let duration: TimeInterval = (animated && !UIAccessibility.isReduceMotionEnabled) ? BearyMotion.normal : 0
        UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: 0, options: [.beginFromCurrentState], animations: {
            self.progress = target
            self.applyProgress()
        }, completion: { _ in completion?() })
    }

    /// 面板左滑关闭（1:1 跟手；滑回超 1/3 或向左一甩即关，不够弹回打开态）。
    /// 位移取在不动的容器 view 坐标系里量（与 BearyEdgeDismiss 同口径）。
    @objc private func handleClosePan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            beginInteractiveClose()
        case .changed:
            updateInteractiveClose(translationX: pan.translation(in: view).x)
        case .ended, .cancelled, .failed:
            updateInteractiveClose(translationX: pan.translation(in: view).x)
            finishInteractiveClose(velocity: pan.velocity(in: view).x)
        default:
            break
        }
    }
}
