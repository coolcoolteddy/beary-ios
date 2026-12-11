import UIKit

// ===== 时间线左滑抽屉（空壳子）=====
// 左边缘右滑＋顶栏菜单钮双入口打开的抽屉面板，现阶段只有壳子：
// 面板＋遮罩＋头行（关闭钮＋标题 label），无内容行、无快捷 pill。
// 标题：Li 定 2026-12-07 写「整理」两个字（xcstrings key timeline.drawer.title）。
// 后续改标题只改 catalog 值，或由调用方给 drawerTitle 赋值，不用改本文件结构。
// 内容行：合集／收藏／草稿箱／回收站／已归档五行（2026-12-09 Li 定：合集在最上面，
// 点按走 presentCollections；原日记本行改成合集行，回收站在后；草稿箱点按
// 走现成 presentDraftBoxFromChrome，已归档行不带篇数）；标签／写日记行已删
// （2026-12-09 v2 定版），不落抽屉；年度回顾不放进抽屉（我的页里
// 本来就有，避免重复）；设置行贴底（2026-12-10 Li 定：设置入口挪到抽屉，
// 回顾页齿轮已撤），与上面五行隔一条线。
// 手势：打开由宿主（Chrome）的左边缘 pan 驱动（begin／update／finish 三段）；
// 关闭由面板上的左滑 pan、遮罩点按、头行关闭钮触发；1:1 跟手，滑过抽屉宽
// 1/3 或一甩即完成，不够回弹；减动效时只淡入淡出（与全页视差同口径）。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await。

/// 时间线抽屉度量（裸数值一律收这里，不散落各处）。
private enum BearyTimelineDrawerMetrics {
    /// 面板宽：窄屏 320pt；iPad 上限 340pt；均不超过屏宽 80%。
    static let phoneWidth: CGFloat = 320
    static let padWidth: CGFloat = 340
    static let widthRatio: CGFloat = 0.8
    /// 面板右缘圆角（只圆右侧两角；20 与底 sheet 顶圆角同档，lint 放行值）。
    static let panelEdgeRadius: CGFloat = 20
    /// 遮罩最深 alpha（底部弹窗遮罩口径约 40%）。
    static let dimAlpha: CGFloat = 0.4
    /// 跟手完成阈值：滑过抽屉宽 1/3 即开／关（开比关容易，见 SCOPE §5）。
    static let completionThreshold: CGFloat = 1.0 / 3.0
    /// 一甩即开／关的松手速度（pt/s）。
    static let flickVelocity: CGFloat = 500
    /// 标题行高（与顶栏 60pt 同高，关闭钮落在与顶栏菜单钮同一位置）。
    static let headerHeight: CGFloat = 60
    /// 内容行高（44pt 命中目标之上，留 8pt 余量）。
    static let rowHeight: CGFloat = 52
    /// 标题行关闭钮尺寸（与顶栏钮 40×40 同款）。
    static let headerButtonSize: CGFloat = 40
    /// 抽屉底设置行分隔线高（1pt 细线，BearyColors.line）。
    static let settingsSeparatorHeight: CGFloat = 1
    /// 进度下限（关）／上限（开）。
    static let progressClosed: CGFloat = 0
    static let progressOpen: CGFloat = 1
}

/// 时间线左滑抽屉（空壳子）：面板＋遮罩＋头行，无内容。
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

    private let dimView = UIView()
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
        buildDimView()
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

    private func buildDimView() {
        dimView.backgroundColor = .black
        dimView.alpha = BearyTimelineDrawerMetrics.progressClosed
        dimView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dimView)
        NSLayoutConstraint.activate([
            dimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimView.topAnchor.constraint(equalTo: view.topAnchor),
            dimView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(didTapDim))
        dimView.addGestureRecognizer(tap)
    }

    private func buildPanel() {
        panelView.backgroundColor = BearyColors.bg
        panelView.layer.cornerRadius = BearyTimelineDrawerMetrics.panelEdgeRadius
        panelView.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        panelView.clipsToBounds = true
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
        // 头行：关闭钮＋标题 label。关闭钮与顶栏菜单钮同一位置（安全区顶＋60 行、
        // 左 16），抽屉打开时它接手菜单钮的关闭动作；标题写「整理」。
        headerView.translatesAutoresizingMaskIntoConstraints = false
        panelView.addSubview(headerView)
        NSLayoutConstraint.activate([
            headerView.leadingAnchor.constraint(equalTo: panelView.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: panelView.trailingAnchor),
            headerView.topAnchor.constraint(equalTo: panelView.safeAreaLayoutGuide.topAnchor),
            headerView.heightAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.headerHeight),
        ])
        let closeButton = BearyHit44Button(type: .custom)
        closeButton.setImage(BearyIconImages.image(named: "icon_list", pointSize: 24), for: .normal)
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = NSLocalizedString("publish.status_sheet.close", comment: "")
        closeButton.addTarget(self, action: #selector(didTapCloseButton), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(closeButton)
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.textColor = BearyColors.ink
        titleLabel.text = drawerTitle
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(titleLabel)
        NSLayoutConstraint.activate([
            closeButton.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: BearySpace.lg),
            closeButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.headerButtonSize),
            closeButton.heightAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.headerButtonSize),
            titleLabel.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: BearySpace.sm),
            titleLabel.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -BearySpace.lg),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
        ])
    }

    private func buildBody() {
        // 内容区：合集／收藏／草稿箱／回收站／已归档五行（2026-12-09 Li 定；
        // 合集在最上面，点按走 presentCollections；收藏在合集之后，点按走
        // presentFavorites；草稿箱点按走现成 presentDraftBoxFromChrome，
        // 已归档行不带篇数）；标签／写日记行已删，不落抽屉；年度回顾不放（我的页里已有）；
        // 设置行贴底另放（见本函数末尾），不在本栈里。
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

    /// 内容行：图标＋标题左对齐，整行可点；左 16 与头行关闭钮对齐。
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
        button.addTarget(self, action: action, for: .touchUpInside)
        button.bearyAddPressFeedback()
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: BearyTimelineDrawerMetrics.rowHeight).isActive = true
        return button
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

    /// 打开抽屉（已打开时 no-op；减动效时瞬时到位，只淡入淡出）。
    func open(animated: Bool) {
        if isOpen && progress >= BearyTimelineDrawerMetrics.progressOpen { return }
        isOpen = true
        view.isHidden = false
        view.setNeedsLayout()
        view.layoutIfNeeded()
        animateProgress(to: BearyTimelineDrawerMetrics.progressOpen, animated: animated) { [weak self] in
            self?.onOpenStateChanged?(true)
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

    // MARK: - 内部

    /// 按当前进度摆面板与遮罩（减动效时面板原地淡入，不滑位置）。
    private func applyProgress() {
        let width = drawerWidth
        if UIAccessibility.isReduceMotionEnabled {
            panelView.transform = .identity
            panelView.alpha = progress
        } else {
            panelView.alpha = BearyTimelineDrawerMetrics.progressOpen
            panelView.transform = CGAffineTransform(
                translationX: -width * (BearyTimelineDrawerMetrics.progressOpen - progress), y: 0)
        }
        dimView.alpha = BearyTimelineDrawerMetrics.dimAlpha * progress
    }

    /// 进度动画（弹簧与全页退场同档；减动效时 duration 0 即瞬时到位）。
    private func animateProgress(to target: CGFloat, animated: Bool, completion: (() -> Void)? = nil) {
        let duration: TimeInterval = (animated && !UIAccessibility.isReduceMotionEnabled) ? BearyMotion.normal : 0
        UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: 0, options: [.beginFromCurrentState], animations: {
            self.progress = target
            self.applyProgress()
        }, completion: { _ in completion?() })
    }

    @objc private func didTapDim() {
        close(animated: true)
    }

    @objc private func didTapCloseButton() {
        close(animated: true)
    }

    /// 面板左滑关闭（1:1 跟手；滑回超 1/3 或向左一甩即关，不够弹回打开态）。
    /// 位移取在不动的容器 view 坐标系里量（与 BearyEdgeDismiss 同口径）。
    @objc private func handleClosePan(_ pan: UIPanGestureRecognizer) {
        let width = drawerWidth
        guard width > BearyTimelineDrawerMetrics.progressClosed else { return }
        switch pan.state {
        case .began:
            closePanStartProgress = progress
        case .changed:
            let translation = pan.translation(in: view).x
            progress = min(max(closePanStartProgress + translation / width, BearyTimelineDrawerMetrics.progressClosed), BearyTimelineDrawerMetrics.progressOpen)
            applyProgress()
        case .ended, .cancelled, .failed:
            let translation = pan.translation(in: view).x
            let velocity = pan.velocity(in: view).x
            progress = min(max(closePanStartProgress + translation / width, BearyTimelineDrawerMetrics.progressClosed), BearyTimelineDrawerMetrics.progressOpen)
            if progress < BearyTimelineDrawerMetrics.progressOpen - BearyTimelineDrawerMetrics.completionThreshold || velocity < -BearyTimelineDrawerMetrics.flickVelocity {
                close(animated: true)
            } else {
                open(animated: true)
            }
        default:
            break
        }
    }
}
