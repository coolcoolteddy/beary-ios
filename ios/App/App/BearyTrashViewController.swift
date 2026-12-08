import UIKit

// ===== 回收站页（网页回收站移植）=====
// 网页对照：~/workspace/teddy_site/beary.html 内 #trashPage（标题 / 说明 / .trash-item /
// .trash-btns / #trashCfm 确认框）；设计稿：~/workspace/previews/layout_rest.html 回收站帧。
// 后端对照：~/workspace/teddy_beary/worker.js（GET /beary/api/trash、
// POST /beary/api/trash/:entryIdentifier/restore、DELETE /beary/api/trash/:entryIdentifier）。
// 接口层：三个请求走 BearyAPI 的 trash 方法（fetchTrash / restoreTrash / purgeTrash，
// 由 API 路在 BearyAPI.swift 内统一实现；本文件不再自带私有网络层）。
// 注意：本文件引用的三个 BearyAPI 方法在 API 路落地前尚不存在，
// 在此之前本文件单独编译不过——总协调收尾时须先合入 API 路再构建（见交回说明）。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。
// 颜色一律走 BearyColors，不新增字面量颜色；不新增 UIGlassEffect；图标只走
// BearyIconImages 与已有 icon_* 资产；无 force unwrap；无裸 id 变量名。

final class BearyTrashViewController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {

    // MARK: - 对外 API（调用方按此接线，勿改名）

    /// 未登录（401）时调用：调用方接登录页（与详情/列表页的 onRequireLogin 同口径）。
    var onRequireLogin: (() -> Void)?
    /// 关闭钮回调；7-5 常驻：为 nil 时不再藏钮（未来调用点漏接线即无按钮页），
    /// 点按走默认 dismiss；didSet 不再改显隐。
    var onClose: (() -> Void)? {
        didSet { closeButton.isHidden = false }
    }
    /// TR-1：恢复/彻底删除成功后通知容器（容器接线由总协调收尾，本页只留回调）：
    /// 容器收到后应刷新时间线、回收站角标与日历圆点/统计（网页 restoreTrash /
    /// closeTrash 的 syncOpenSurfaces + setTrashCount(-1) 口径）。
    var onRestored: ((TrashItem) -> Void)?
    var onPurged: ((TrashItem) -> Void)?
    /// 恢复成功 toast 的「查看日记」：调用方接详情页（与 onRequireLogin 同口径）。
    var onOpenEntry: ((String) -> Void)?

    // MARK: - 状态

    private var trashItems: [TrashItem] = []
    private var trashHasMore = false
    private var trashLoading = false
    private var trashLoadingMore = false
    /// 第 7 轮属实项 7：翻页失败持续态。true 时尾部多一节直接重试入口；
    /// 由新一轮翻页开始时清掉（点按重试与滚动触发同路）、翻页成功
    /// 或首屏重拉时确认为清掉；本轮若再失败，失败分支重新立节
    ///（照片墙 #729 同款口径：失败不 reload 已有行，保内容与滚动位置）。
    /// 401 不进此态（走登录门）。
    private var trashLoadMoreFailed = false
    /// 翻页失败静默自动重试一次（2026-11-22 Li 定；盲盒 poolSilentRetried 同款口径）：
    /// 每轮翻页首次失败先静默重拉同一页（游标/页码不动），再失败才亮尾部重试节；
    /// 新一轮翻页开始时清掉（滚动触发与点按重试同路），每轮各一次。
    private var trashLoadMoreSilentRetried = false
    private var trashSilentRefreshing = false {
        didSet {
            // 下拉刷新终点：静默刷新链的任何终态（成功收尾／失败／过期／强制态）
            // 都把本旗清掉，顺手收下拉指示器；未下拉时 completion 为 nil，无动作。
            if !trashSilentRefreshing {
                pullRefreshCompletion?()
                pullRefreshCompletion = nil
            }
        }
    }
    private var pullRefreshCompletion: (() -> Void)?

    // 下拉刷新：通知页同款自定义下拉头，复用 #2044 的实现（固定高 116、
    // 手指行程 ×0.48 阻尼、32pt 官方刷新图标），不用系统 UIRefreshControl。
    /// 自定义下拉指示器图标（32pt 官方刷新图标、灰色；平时 alpha 0，
    /// 下拉时淡入＋跟随旋转，刷新中常亮连续旋转）。
    private lazy var pullIconView = BearyRefreshIconView()

    /// 自定义下拉指示器（通知页同款）：固定高 116、藏在表内容上方
    /// （content y=-116..0），指示高按手指行程 ×0.48 阻尼（上限 116），
    /// 不拦截触摸；刷新中改固定 84 高。
    private lazy var pullView: UIView = {
        let pull = UIView()
        pull.backgroundColor = BearyColors.bg
        pull.isUserInteractionEnabled = false
        pull.frame = CGRect(x: 0, y: -116, width: 0, height: 116)
        pull.addSubview(pullIconView)
        NSLayoutConstraint.activate([
            pullIconView.centerXAnchor.constraint(equalTo: pull.centerXAnchor),
            pullIconView.bottomAnchor.constraint(equalTo: pull.bottomAnchor, constant: -14),
            pullIconView.widthAnchor.constraint(equalToConstant: 32),
            pullIconView.heightAnchor.constraint(equalToConstant: 32),
        ])
        return pull
    }()

    private var isCustomPullRefreshing = false
    /// 下拉收回动画在途旗：收回动画全程仍持刷新旗，跟随侧不中途重写 pullView.frame。
    private var customPullEndInFlight = false
    /// 一次拖动的 engage 锚点：只锁一次，中途不再凭 offset/inset 阈值清掉。
    private var pullEngageTranslation: CGFloat?
    /// 下拉头拉入高度（指示固定 84 高，CustomPullRefreshController.pullInHeight 同款口径）。
    private static let pullInHeight: CGFloat = 84
    /// 静默刷新代次守卫（全量同步 trash 腿同款口径，见 BearyEntrySync）：
    /// 刷新开始时记下回收站写盘代际，终态提交前比对——期间发生过任何
    /// trash.json 写盘（恢复/彻底删除清桶、删帖进桶、全量同步提交），
    /// 旧快照即已过期，丢弃本次提交保旧盘，下次进页重刷。
    private var trashSilentRefreshStartSequence: Int?
    /// 本轮静默刷新期间恢复/彻底删除成功的 id：恢复/删除的落盘写
    /// 已改走后台串行队列，主线程终态检查时那笔写可能尚未执行、
    /// 代际尚未 +1，故另记一份主线程同步可见的已移除集合防回插。
    /// 刷新开始时清空、终态（成功/失败/游标缺失）时清空，只活一轮。
    /// 同一集合也守网络首拉：首屏请求在途时恢复/删除成功的 id 一并记入，
    /// 迟到首屏回包过滤后即消费（见 loadFirstPageFromNetwork）。
    private var trashRemovedDuringSilentRefresh: Set<String> = []
    /// 本地桶后台读在途：loadFirstPage 改异步后防重复进页（重试/
    /// reload 在读桶完成前再调直接丢弃，下次进页重读）。
    private var trashBucketLoading = false
    private var trashFirstLoadFailed = false
    /// C-P1-6：本地桶快照标注——本次列表来自磁盘桶（非新鲜网络回包）时
    /// 置位，noteRow 下亮「上次数据·X 前」；静默刷新成功提交或网络
    /// 首拉成功后清掉。飞行模式下静默刷新失败，标注常驻。
    private var trashShowingLocalSnapshot = false
    private var trashSnapshotSavedAt: Date?
    private var trashLoginEmpty = false
    /// 旧空缓存未确认态：本地桶为空、静默刷新失败（非 401），服务器未确认
    /// 列表为空——此时不显示「回收站是空的」，改显「回收站内容暂时看不了」
    /// ＋重试；服务器确认（静默刷新成功提交／网络首拉成功）后清掉。
    private var trashStaleEmpty = false
    private var trashBusyIdentifiers: Set<String> = []
    /// 恢复请求网络失败后未确认态的 id：请求可能已送达、只是回包丢了，
    /// 恢复与否未知——行按钮改成「重新检查」，点按先核对服务端状态，
    /// 确认仍在回收站才可再次恢复；核对完成（在／不在）即清掉。
    private var trashRecheckIdentifiers: Set<String> = []
    private var restoreEntries = BearyRowButtonLookup<TrashItem>(id: \.entryIdentifier)
    private var purgeEntries = BearyRowButtonLookup<TrashItem>(id: \.entryIdentifier)
    private var rowViewsByIdentifier: [String: UIView] = [:]
    /// 行摘要内联 GIF 覆盖层（卡片同款）：按行视图登记，行移除时一并清理。
    private var rowGIFOverlays: [ObjectIdentifier: BearyInlineGIFOverlay] = [:]
    /// A8：meta 行标签——复用行靠它找到 metaLabel 重算日期/天数（本文件内无其他 tag 使用）。
    private static let trashMetaLabelTag = 9917
    /// 真跟手左滑：当前正在被手指拖动的行（同一时刻只可能有一行在拖）；
    /// 新一行开始拖时，上一行若还停在偏移处先瞬间复位，避免两行同偏。
    private var trashDraggingRow: UIView?
    /// 审计-时间线：拖动期间被冻结的静默刷新（拖动结束后再应用，见 trashCardDragged）。
    private var trashSilentRefreshDeferred = false
    /// 审计-时间线：回收站 401 登录门本页去重（容器 presentLogin 另有顶层去重兜底）；显式“去登录”点按不走本守卫。
    private var trashLoginNotified = false
    /// 松手出菜单的左滑距离（卡片左移满此值才弹菜单，不满则弹回原位）。
    private let trashDragMenuThreshold: CGFloat = 60
    /// 手指跟手的最大左移量（再往左拖也不跟，防卡片被拖出屏）。
    private let trashDragMaxOffset: CGFloat = 140
    /// 列宽必需约束（宽 ≥821 取 600、宽 ≤820 取全宽减 32，值由 updateColumnWidth 在
    /// viewDidLayoutSubviews 里按 bounds 直接派生；设置页 #92 同款，不再走 @750 协商）。
    private var trashColWidthConstraint: NSLayoutConstraint?

    // MARK: - 视图

    private let scrollView = UIScrollView()
    private let contentWrap = UIView()
    private let contentStack = UIStackView()
    private let headerRow = UIStackView()
    private let titleLabel = UILabel()
    private let closeButton = BearyHit44Button(type: .custom)
    /// C-P1-6：离线标注行（13pt 灰字，同搜索页横幅样式；隐藏即塌掉）。
    private let trashStaleLabel = UILabel()
    private let listStack = UIStackView()
    /// 首屏骨架（无缓存桶网络首拉时出；有缓存先读本地秒显、再静默重拉，不出骨架）。
    /// 回收站是 stack 列表、无 tableView，BearySkeletonCell（UITableViewCell）
    /// 没法直接复用；此处按真实回收站行结构拼骨架行，扫光走共享
    /// BearySkeletonShimmerView（私信／通知骨架行同款口径）。
    private let skeletonStack = UIStackView()
    // 空态走 BearyStateView（contentStack 的 arranged subview）。
    private let emptyStateView = BearyStateView()
    // B-G14: trash empty-state 40pt top pad (web trashEmptyHtml padding-top:40).
    private let emptyTopSpacer = UIView()
    // B 批示范接入：失败态改走统一 BearyStateView（错误重试态），失败文案与重试动作不变；
    // 空态已走 BearyStateView（本批）；登录态 loginWrap 不动；Feed/Profile 各页的接入留给卡片线。
    // 失败块屏中居中：不进 contentStack（栈内位置随头行／列表走、不在屏中），
    // 改直接挂 view、centerX／centerY 对齐（地图页失败页同款）。
    private let failureStateView = BearyStateView()
    /// 翻页加载脚部（广场同款 BearyLoadMoreFooterView）：翻页请求在途时亮
    /// 三个跳动点；失败仍走现有的 loadMoreRetryWrap 重试钮，不用脚部 failed 态；
    /// 成功／无更多页时藏起（B-G14：已到底无尾部文案）。
    private let loadMoreFooterView = BearyLoadMoreFooterView()
    /// 翻页失败尾部重试节（照片墙 #729 同款：仅失败时出现的一节入口，
    /// 平时隐藏；已到底时仍无尾部，沿用 B-G14 网页对照——列表直接结束）。
    private let loadMoreRetryWrap = UIStackView()
    private let loadMoreRetryButton = BearyHit44Button(type: .custom)
    private let loginWrap = UIStackView()
    // 审计-时间线：回收站“去登录”钮改 BearyHit44Button，视觉帧不动、热区扩至 44×44（纵向扩区受 loginWrap 栈界约束，见 PR 说明）。
    private let loginButton = BearyHit44Button(type: .custom)

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        // 视觉清单第 12 项：玻璃背板已撤（见 buildViews），页底改 BearyColors.bg。
        view.backgroundColor = BearyColors.bg
        title = "回收站"
        buildViews()
        buildConstraints()
        // 第六轮 03：监听账号切换——切号时立即清空旧号回收站 UI，
        // 在途旧号回包凭发起时捕获的账号 ID＋鉴权代次丢弃（见 isStaleTrashRequest）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleUserChanged), name: .bearyUserDidChange, object: nil)
        // 开发者模式变化：强制空态 / 报错态 / 加载态（见 handleDevModeChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleDevModeChanged(_:)), name: .bearyDeveloperModeChanged, object: nil)
        loadFirstPage()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 7-5：关闭钮常驻，不再随 onClose 有无显隐。
        closeButton.isHidden = false
        // 审计-时间线：回页复位 401 去重（取消登录后再次 401 仍可提醒）。
        trashLoginNotified = false
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 列宽由 bounds 直接派生（见 updateColumnWidth）；值不变时不写，避免布局循环。
        updateColumnWidth()
        // 行摘要 GIF 跟帧刷新（行宽落位后算附件矩形，签名未变时内部短路）。
        for overlay in rowGIFOverlays.values { overlay.update() }
        if scrollView.bounds.width > 0 && pullView.frame.width != scrollView.bounds.width {
            pullView.frame.size.width = scrollView.bounds.width
        }
    }

    /// 列宽直派：仅 iPad 且宽 ≥821 取 600 居中、其余取全宽减 32（两侧各 16），与旧口径一致。
    /// 95 包实证：@750 协商宽 + 上限开关在加载态（无列表行撑宽）仍退化成内容拟合宽
    /// （列约 92pt、说明文案被截断），故改必需约束，协商余地清零。
    private func updateColumnWidth() {
        guard let widthConstraint = trashColWidthConstraint else { return }
        let boundsWidth = view.bounds.width
        guard boundsWidth > 0 else { return }
        let constant: CGFloat = BearyDesktop.isWide(boundsWidth) ? 600 - boundsWidth : -32
        if widthConstraint.constant != constant {
            widthConstraint.constant = constant
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // CGColor 只在赋值时解析一次：深浅切换时重刷行框与行内两钮描边；
        // 失败态重试钮边框改由 BearyStateView 内 trait 处理，本页不再重刷。
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            for rowView in rowViewsByIdentifier.values {
                rowView.layer.bearyDynamicBorderColor = BearyColors.line
            }
            for entry in restoreEntries {
                entry.button.layer.bearyDynamicBorderColor = BearyColors.line
            }
            for entry in purgeEntries {
                entry.button.layer.bearyDynamicBorderColor = BearyColors.line
            }
        }
    }

    /// 第六轮 03：账号切换时立即清空当前 UI、作废在途结果。
    /// 旧号回收站行不得残留到新号眼前；在途旧号请求回包已由切号时
    /// bump 的 authEpoch 代次丢弃（各加载回调的 isStaleTrashRequest 门）。
    /// 切号时容器不关回收站 modal，故本页当场为新身份重拉；已退出登录
    /// 时只显“请先登录”空态，不弹登录门（不替新身份做登录决定）。
    /// 在途确认框（彻底删除）一并收掉：框内标识属于旧号，切号后确认
    /// 会对着新号发旧号条目请求，宁可让用户重进再点。
    @objc private func handleUserChanged() {
        if presentedViewController != nil {
            dismiss(animated: false, completion: nil)
        }
        trashDraggingRow = nil
        trashItems = []
        trashHasMore = false
        trashShowingLocalSnapshot = false
        trashSnapshotSavedAt = nil
        trashFirstLoadFailed = false
        trashLoginEmpty = false
        trashLoadMoreFailed = false
        trashLoadMoreSilentRetried = false
        trashLoading = false
        trashLoadingMore = false
        trashSilentRefreshing = false
        trashBucketLoading = false
        trashSilentRefreshStartSequence = nil
        trashRemovedDuringSilentRefresh.removeAll()
        trashSilentRefreshDeferred = false
        updateTrashFooter()
        loadMoreRetryWrap.isHidden = true
        updateListRowsIncrementally()
        if SessionManager.shared.currentUser?.id != nil {
            loadFirstPage()
        } else {
            // 本地免登：从未登录过时不显登录空态，走正常空态；会话过期时保留登录空态。
            trashLoginEmpty = SessionManager.shared.hasPriorSession
            renderStateViews()
        }
    }

    // MARK: - 视图搭建

    private func buildViews() {
        // 视觉清单第 12 项：模态玻璃背板已撤（玻璃范围 Token 只允许栏/菜单，
        // 全屏页不在内）；页底改 BearyColors.bg（整页标准底色），行卡片底不动。
        scrollView.delegate = self
        scrollView.addSubview(pullView)
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollView.delaysContentTouches = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentWrap.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 0
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 8
        titleLabel.text = "回收站"
        // 扫查组：此前裸 16 粗体，标题不跟随大字号（栈行高自适应）。
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        closeButton.isHidden = false
        // L-04：全站返回钮统一共享件规格——裸 chevron（icon_back 24pt、
        // 墨色、44×44，无灰圆底）；此前是 18pt 图标装 32pt 灰圆底。
        if let backImage = BearyIconImages.image(named: "icon_back", pointSize: 24) {
            closeButton.setImage(backImage, for: .normal)
        } else {
            // I14：资产缺失时补文字回退，不留空白热区。
            closeButton.setTitle("返回", for: .normal)
            closeButton.setTitleColor(BearyColors.ink, for: .normal)
            closeButton.titleLabel?.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 15))
            closeButton.titleLabel?.adjustsFontForContentSizeCategory = true
        }
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = "返回"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()


        // C-P1-6：离线标注行（初始隐藏；updateTrashStaleLabel 按快照态显隐）。
        trashStaleLabel.font = BearyDynamicType.secondaryFont()
        trashStaleLabel.adjustsFontForContentSizeCategory = true
        trashStaleLabel.textColor = BearyColors.gray
        trashStaleLabel.numberOfLines = 0
        trashStaleLabel.isHidden = true

        listStack.axis = .vertical
        listStack.spacing = 10
        listStack.translatesAutoresizingMaskIntoConstraints = false

        // 首屏骨架：3 行回收站形骨架（间距 10 与 listStack 同），只在无缓存
        // 网络首拉时出；扫光由各行内 BearySkeletonShimmerView 自起停。
        skeletonStack.axis = .vertical
        skeletonStack.spacing = 10 // beary-lint: allow
        skeletonStack.isHidden = true
        skeletonStack.isUserInteractionEnabled = false
        for _ in 0..<3 {
            skeletonStack.addArrangedSubview(BearyTrashSkeletonRowView(frame: .zero))
        }
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        // Li 2026-11-23 定（第三批第 48 题）：页顶说明行删掉，保留期
        // 信息改写进空态副文案，不常驻页顶。
        // 保留期单档 30 天（Plus 已下线）。
        emptyStateView.configure(kind: .empty, title: NSLocalizedString("trash.empty.title", comment: ""), subtitle: String(format: NSLocalizedString("trash.empty.retention_subtitle", comment: ""), "30"), iconName: "icon_trash", actionTitle: nil)
        emptyStateView.isHidden = true

        // B 批示范：失败态由 BearyStateView 承载（标题“加载失败”+ 紧凑描边重试钮，
        // 动作复用 retryTapped；钮边框深浅重刷改由组件内 trait 处理，不再由本页重刷）。
        // 失败态统一：图标＋全站同一句副文案＋带图标重试钮（重配见 renderStateViews）。
        failureStateView.translatesAutoresizingMaskIntoConstraints = false
        failureStateView.configure(kind: .error, title: NSLocalizedString("trash.load_failed.title", comment: ""), subtitle: NSLocalizedString("common.network_seems_slow", comment: ""), iconName: "icon_cloud_off", actionTitle: NSLocalizedString("common.retry", comment: ""), actionIconName: "icon_refresh", onAction: { [weak self] in self?.retryTapped() })

        // 翻页脚部：广场同款三点加载态；失败仍走 loadMoreRetryWrap，
        // 不接脚部 onRetry。56 高与广场脚部同高；藏起时 stack 自动收起。
        loadMoreFooterView.translatesAutoresizingMaskIntoConstraints = false
        loadMoreFooterView.heightAnchor.constraint(equalToConstant: BearyLoadMoreFooterView.height).isActive = true
        loadMoreFooterView.isHidden = true

        // 翻页失败尾部重试节：居中一钮，44 高热区；平时隐藏，失败时才出现。
        loadMoreRetryWrap.axis = .vertical
        loadMoreRetryWrap.alignment = .center
        loadMoreRetryWrap.isHidden = true
        loadMoreRetryButton.setTitle(NSLocalizedString("trash.load_failed.title", comment: ""), for: .normal)
        loadMoreRetryButton.setTitleColor(BearyColors.ink, for: .normal)
        loadMoreRetryButton.titleLabel?.font = BearyDynamicType.smallBodyFont()
        loadMoreRetryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        loadMoreRetryButton.accessibilityLabel = "加载失败，点按重试加载更多"
        loadMoreRetryButton.addTarget(self, action: #selector(retryLoadMoreTapped), for: .touchUpInside)
        loadMoreRetryButton.bearyAddPressFeedback()
        loadMoreRetryButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        loadMoreRetryWrap.addArrangedSubview(loadMoreRetryButton)

        // W7：401 登录空态（与时间线“请先登录 + 去登录”同口径）。
        loginWrap.axis = .vertical
        loginWrap.alignment = .center
        loginWrap.spacing = 12
        loginWrap.isHidden = true
        let loginTitleLabel = UILabel()
        loginTitleLabel.text = BearyRepeatedCopy.loginRequired
        // 扫查组：此前裸 15pt，未登录空态标题不跟随大字号。
        loginTitleLabel.font = BearyDynamicType.smallBodyFont()
        loginTitleLabel.adjustsFontForContentSizeCategory = true
        loginTitleLabel.textColor = BearyColors.ink
        loginTitleLabel.textAlignment = .center
        loginButton.setTitle("去登录", for: .normal)
        loginButton.setTitleColor(BearyColors.ink, for: .normal)
        // 扫查组：此前裸 14pt；本钮无固定高，走 scaledFont 全跟随。
        loginButton.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        loginButton.titleLabel?.adjustsFontForContentSizeCategory = true
        loginButton.addTarget(self, action: #selector(loginTapped), for: .touchUpInside)
        loginButton.bearyAddPressFeedback()
        loginWrap.addArrangedSubview(loginTitleLabel)
        loginWrap.addArrangedSubview(loginButton)

        // toast 已委托 B 批统一 BearyToast（见 showToast），此处不再建常驻容器。
        view.addSubview(scrollView)
        scrollView.addSubview(contentWrap)
        contentWrap.addSubview(contentStack)
        let headerSpacer = UIView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // 全屏左箭头统一：返回钮放行首、标题紧随其后（此前返回钮在行尾）。
        headerRow.addArrangedSubview(closeButton)
        headerRow.addArrangedSubview(titleLabel)
        headerRow.addArrangedSubview(headerSpacer)
        contentStack.addArrangedSubview(headerRow)
        contentStack.addArrangedSubview(trashStaleLabel)
        contentStack.addArrangedSubview(listStack)
        contentStack.addArrangedSubview(skeletonStack)
        emptyTopSpacer.backgroundColor = .clear
        emptyTopSpacer.translatesAutoresizingMaskIntoConstraints = false
        emptyTopSpacer.heightAnchor.constraint(equalToConstant: 40).isActive = true
        emptyTopSpacer.isHidden = true
        contentStack.addArrangedSubview(emptyTopSpacer)
        contentStack.addArrangedSubview(emptyStateView)
        contentStack.addArrangedSubview(loginWrap)
        contentStack.addArrangedSubview(loadMoreFooterView)
        contentStack.addArrangedSubview(loadMoreRetryWrap)
        // 失败块屏中居中：直接挂 view（地图页失败页同款约束），不进 contentStack。
        view.addSubview(failureStateView)
        NSLayoutConstraint.activate([
            failureStateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            failureStateView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            failureStateView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.lg),
            failureStateView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.lg),
        ])
        contentStack.setCustomSpacing(6, after: headerRow)
        // C-P1-6：标注行与首行卡片留 8pt；标注隐藏时栈跳过隐藏视图，
        contentStack.setCustomSpacing(8, after: trashStaleLabel)
        contentStack.setCustomSpacing(10, after: listStack)
    }

    private func buildConstraints() {
        closeButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        closeButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        // Hit44：头行高放开到 44（钮 44 与行同高，视觉尺寸即热区）；标题跟随放大时行高随字长高，不裁字。
        headerRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true  // 32-17：标题跟随放大时行高随字长高，不裁字
        // 列宽 = 全宽减 32（两侧各 16），宽 ≥821 时取 600 居中；值由 updateColumnWidth
        // 在 viewDidLayoutSubviews 里按 bounds 直派（必需约束，设置页 #92 同款）。
        // 旧 @750 协商宽 + 上限开关在 95 包加载态实证失效（列退化成约 92pt 内容拟合宽，
        // 说明文案被截断），故整段替换，不再保留协商路径。
        let trashColWidth = contentStack.widthAnchor.constraint(equalTo: contentWrap.widthAnchor, constant: -32)
        trashColWidthConstraint = trashColWidth
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentWrap.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentWrap.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentWrap.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentWrap.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentWrap.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            contentStack.topAnchor.constraint(equalTo: contentWrap.topAnchor, constant: 0),
            contentStack.bottomAnchor.constraint(equalTo: contentWrap.bottomAnchor, constant: -16),
            contentStack.centerXAnchor.constraint(equalTo: contentWrap.centerXAnchor),
            trashColWidth,
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: contentWrap.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: contentWrap.trailingAnchor, constant: -16),
        ])
    }

    // MARK: - 交互

    @objc private func closeTapped() {
        // 7-5：无 onClose 时默认 dismiss，不留无出口页（现行容器有接线，走原回调）。
        if let handler = onClose {
            handler()
        } else {
            dismiss(animated: UIAccessibility.isReduceMotionEnabled == false, completion: nil)
        }
    }

    @objc private func retryTapped() {
        loadFirstPage()
    }

    /// 翻页失败尾部重试唯一入口：直接走已有翻页入口 loadMoreIfNeeded
    ///（只续拉下一页；入口内守门：加载中/静默刷新中/无更多页时不触发，
    /// 此时重试节保留；新一轮开始时入口先撤节，成功后节不再出现）。
    @objc private func retryLoadMoreTapped() {
        loadMoreIfNeeded()
    }

    @objc private func loginTapped() {
        onRequireLogin?()
    }

    // MARK: - 加载

    /// 开发者模式变化：强制态切换直接置态渲染；清除后走一次正常重拉。
    @objc private func handleDevModeChanged(_ note: Notification) {
        let kind = (note.userInfo?["kind"] as? String) ?? ""
        guard kind == "forcedTrash" else { return }
        applyDevForcedTrash()
    }

    /// 开发者模式回收站强制态（仅内存）：error / empty / loading 直接置旗渲染，不读桶、不发请求。
    private func applyDevForcedTrash() {
        // 强制态是精确态：旧空缓存未确认态不带入。
        trashStaleEmpty = false
        switch BearyDevPreviewState.forcedTrash {
        case .none:
            loadFirstPage()
        case .error:
            trashLoading = false
            trashBucketLoading = false
            trashFirstLoadFailed = true
            trashLoginEmpty = false
            trashItems = []
            updateListRowsIncrementally()
            renderStateViews()
        case .empty:
            trashLoading = false
            trashBucketLoading = false
            trashFirstLoadFailed = false
            trashLoginEmpty = false
            trashItems = []
            updateListRowsIncrementally()
            renderStateViews()
        case .loading:
            trashLoading = true
            trashBucketLoading = false
            trashFirstLoadFailed = false
            trashLoginEmpty = false
            renderStateViews()
        }
    }

    private func loadFirstPage() {
        // 开发者模式强制态（仅内存）：不读桶、不发请求，按强制态渲染。
        if BearyDevPreviewState.forcedTrash != .none {
            applyDevForcedTrash()
            return
        }
        if trashLoading || trashBucketLoading || trashSilentRefreshing {
            return
        }
        // 首屏重拉 supersede 翻页失败态：新一桶到来前先撤尾部重试节，
        // 免得旧失败节挂在新列表底下（翻页成功/首屏重拉均撤节）。
        trashLoadMoreFailed = false
        loadMoreRetryWrap.isHidden = true
        // 回收站同步落盘：桶已存在时先读本地秒显（不转菊花），再静默整桶重拉对齐；
        // 桶不存在时走现行网络首拉（骨架 + 失败态口径一字不动）。
        // 开页读改走同步串行后台队列（与恢复/删除写、静默刷新写同一队列，
        // 读到的是写队列已落地的整桶，不会读到恢复在途的半截状态）：
        // 读桶期间不转菊花（旧口径：本地秒显本来就不转菊花），读完回主线程
        // 再渲染；静默刷新在途时不再重读旧桶——重读会把本轮已恢复/删除
        // 的行从旧桶里捞回内存，静默终态丢弃旧快照后它仍赖在内存里。
        if let uid = SessionManager.shared.currentUser?.id {
            trashBucketLoading = true
            BearyEntrySync.shared.runDiskWrite(accountId: uid) { [weak self] in
                let localItems = BearyTrashSyncStore.loadAll(accountId: uid)
                // C-P1-6：保存时间随桶同在后台读（文件属性，不占主线程）。
                let bucketSavedAt = BearyTrashSyncStore.lastSavedAt(accountId: uid)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.trashBucketLoading = false
                    // 开发者模式强制态：在途读桶回包不接受，按强制态渲染。
                    if BearyDevPreviewState.forcedTrash != .none {
                        self.applyDevForcedTrash()
                        return
                    }
                    // 读桶期间切号：丢弃本桶结果，不渲染、不静默刷新，
                    // 防跨账号显错桶（静默刷新启动时捕获的 accountId 同理）。
                    guard SessionManager.shared.currentUser?.id == uid else { return }
                    guard let localItems = localItems else {
                        self.loadFirstPageFromNetwork()
                        return
                    }
                    self.trashFirstLoadFailed = false
                    self.trashLoginEmpty = false
                    self.trashHasMore = false
                    self.trashItems = localItems
                    // C-P1-6：本次列表来自本地桶，立快照标注；随后静默刷新
                    // 成功提交时再摘掉（失败则保留，飞行模式下常驻）。
                    self.trashShowingLocalSnapshot = true
                    self.trashSnapshotSavedAt = bucketSavedAt
                    self.updateListRowsIncrementally()
                    self.renderStateViews()
                    self.silentRefreshTrash()
                }
            }
            return
        }
        // 本地免登：从未登录过时回收站没有服务端内容——不发网络首拉（401 只会
        // 弹出登录空态），直接按本地空桶渲染正常空态；会话过期时仍走网络首拉，
        // 401 保留登录空态。
        if !SessionManager.shared.hasPriorSession {
            trashLoading = false
            trashFirstLoadFailed = false
            trashLoginEmpty = false
            trashStaleEmpty = false
            trashHasMore = false
            trashItems = []
            renderStateViews()
            return
        }
        loadFirstPageFromNetwork()
    }

    /// 网络首拉（桶不存在/未登录时走这里；骨架 + 失败态口径与旧 loadFirstPage 一字不动）。
    private func loadFirstPageFromNetwork() {
        trashLoading = true
        trashFirstLoadFailed = false
        trashLoginEmpty = false
        // 新一轮网络首拉即新的确认尝试：旧空缓存未确认态由本轮结果重新判定，
        // 失败走 trashFirstLoadFailed（「加载失败」）、成功即服务器已确认。
        trashStaleEmpty = false
        trashHasMore = false
        renderStateViews()
        // 在途切号门：发起时捕获账号 ID 与鉴权代际（与恢复/彻底删除同款口径）；
        // 回包先比对，失配即旧登录态回包，直接丢弃：不写 trashItems、不渲染，
        // 401 也不弹登录（旧号 401 不能把新号界面踢向登录页）。
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestAuthEpoch = BearyAPI.shared.authEpoch
        BearyAPI.shared.fetchTrash(before: nil, beforeId: nil) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.trashLoading = false
                if self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) {
                    return
                }
                switch result {
                case .success(let list):
                    // 防回插：首屏请求在途时恢复/彻底删除成功的 id 不得被
                    // 迟到回包写回（回包快照生成于恢复之前，仍含该篇）；
                    // 过滤后集合即消费——同 id 日后再次进桶时不再拦。
                    let filtered = list.items.filter { !self.trashRemovedDuringSilentRefresh.contains($0.id) }
                    self.trashRemovedDuringSilentRefresh.removeAll()
                    self.trashItems = filtered
                    // C-P1-6：网络首拉成功即新鲜内容，快照标注不亮。
                    self.trashShowingLocalSnapshot = false
                    self.trashSnapshotSavedAt = nil
                    self.trashHasMore = list.hasMore
                    self.updateListRowsIncrementally()
                    self.renderStateViews()
                    // 内容不足一屏时滚不到底，主动续拉下一页（有更多页才触发）。
                    DispatchQueue.main.async {
                        if self.scrollView.contentSize.height <= self.scrollView.bounds.height {
                            self.loadMoreIfNeeded()
                        }
                    }
                case .failure(let error):
                    if case .unauthorized = error {
                        self.notifyTrashLoginOnce()
                        // W7：401 单独出登录空态，不再与普通失败共用“加载失败”。
                        if self.trashItems.isEmpty {
                            self.trashLoginEmpty = true
                        } else {
                            self.showToast(message: "刷新失败，请重试")
                        }
                    } else if self.trashItems.isEmpty {
                        self.trashFirstLoadFailed = true
                    } else {
                        self.showToast(message: "刷新失败，请重试")
                    }
                    self.renderStateViews()
                }
            }
        }
    }

    /// 静默刷新对齐：整桶重拉（deleted_at DESC 游标翻页到空）后整批覆盖本地，
    /// 行变化走增量更新（无变化时各行原地不动，不碰表）；失败静默（401 仍走登录态），不弹 toast、不动菊花。
    private func silentRefreshTrash() {
        if trashSilentRefreshing || trashLoading || trashLoadingMore {
            return
        }
        // 审计-时间线：拖动期间冻结增量刷新，拖动结束后再应用，拖动中途不重排；
        // 拖动取消时 transform 已由 resetTrashDragRow 复位（既有逻辑，本支不改）。
        if trashDraggingRow != nil {
            trashSilentRefreshDeferred = true
            return
        }
        trashSilentRefreshDeferred = false
        guard let uid = SessionManager.shared.currentUser?.id else { return }
        trashSilentRefreshing = true
        // 代次基线：记下刷新开始时的回收站写盘代际（全量同步 trash 腿
        // kick 时同款记法）；终态比对，期间有写盘即旧快照过期。
        trashSilentRefreshStartSequence = BearyTrashSyncStore.currentWriteSequence()
        trashRemovedDuringSilentRefresh.removeAll()
        // 在途切号门：发起时捕获鉴权代际（账号 uid 已透传），与恢复/彻底删除
        // 同款口径；每页回包、发下一页前与提交快照前都比对，失配即旧登录态
        // 回包，整轮静默刷新作废。
        fetchTrashSilentPage(accountId: uid, requestAuthEpoch: BearyAPI.shared.authEpoch, before: nil, beforeId: nil, accumulated: [])
    }

    private func fetchTrashSilentPage(accountId: Int, requestAuthEpoch: Int, before: String?, beforeId: String?, accumulated: [TrashItem]) {
        BearyAPI.shared.fetchTrash(before: before, beforeId: beforeId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 在途切号门：每页回包先比对发起账号与鉴权代际，失配即旧登录态
                // 回包——整轮静默刷新作废：停刷、清代次与已移除集合，不写快照、
                // 不动内存/UI，401 也不弹登录。
                if self.isStaleTrashRequest(requestAccountId: accountId, requestAuthEpoch: requestAuthEpoch) {
                    self.trashSilentRefreshing = false
                    self.trashSilentRefreshStartSequence = nil
                    self.trashRemovedDuringSilentRefresh.removeAll()
                    return
                }
                switch result {
                case .failure(let error):
                    self.trashSilentRefreshing = false
                    self.trashSilentRefreshStartSequence = nil
                    self.trashRemovedDuringSilentRefresh.removeAll()
                    if case .unauthorized = error {
                        self.notifyTrashLoginOnce()
                    } else if self.trashItems.isEmpty {
                        // 其他失败静默：有旧条目时保留本地显示（现行口径不动）；
                        // 旧空缓存时不把「空」当成当前结果——立未确认态，
                        // 原位显示「回收站内容暂时看不了」＋重试，下次进页重刷。
                        // 401 不进此态（走登录门，重试只会反复 401）。
                        self.trashStaleEmpty = true
                        self.renderStateViews()
                    }
                    // 其他失败静默：保留本地显示，下次进页重刷。
                case .success(let page):
                    let all = accumulated + page.items
                    if page.items.count < 50 {
                        self.trashSilentRefreshing = false
                        // 去重保底（游标页理论上不交叠；重复 id 进桶会在页内渲染成两行，故先清掉）。
                        var seen: Set<String> = []
                        let deduped = BearyCursorPageLoad.fresh(all, id: { $0.id }, seen: &seen)
                        // 代次 + 已移除双重守卫（旧快照回插修复，全量同步同款口径）：
                        // 刷新开始后发生过任何 trash.json 写盘，或本轮已恢复/删除
                        // 的 id 仍在迟到快照里——旧快照已过期，整批丢弃：
                        // 内存与落盘都保持现状（恢复/删除的内存移除已生效、
                        // 后台落盘随后落地；删帖进桶的新篇也不被旧快照抹掉），
                        // 不调用 updateListRowsIncrementally，下次进页重刷再对齐。
                        // 双重才够：恢复/删除写已改走后台队列，终态检查时那笔
                        // 写可能尚未执行、代际尚未 +1，只看代际会漏网；只看已移除
                        // 集合又拦不住删帖进桶/全量同步提交这类写盘。
                        let startSequence = self.trashSilentRefreshStartSequence
                        self.trashSilentRefreshStartSequence = nil
                        let removedDuringRefresh = self.trashRemovedDuringSilentRefresh
                        self.trashRemovedDuringSilentRefresh.removeAll()
                        let sequenceChanged = startSequence != nil && startSequence != BearyTrashSyncStore.currentWriteSequence()
                        let snapshotContainsRemoved = deduped.contains(where: { removedDuringRefresh.contains($0.id) })
                        // 提交快照前再验一次账号与代际（与回包入口守卫同一口径）：
                        // 终态提交是静默链唯一写盘/写内存点，在途切号必须在此拦下，
                        // 不把旧账号快照写进当前内存与当前桶。
                        let requestStale = self.isStaleTrashRequest(requestAccountId: accountId, requestAuthEpoch: requestAuthEpoch)
                        if sequenceChanged || snapshotContainsRemoved || requestStale {
                            return
                        }
                        // uid 启动时捕获一路透传：中途切号也不把旧账号数据写进新账号桶。
                        // 开发者模式强制态：在途静默刷新回包不接受，按强制态渲染。
                        if BearyDevPreviewState.forcedTrash != .none {
                            self.trashSilentRefreshing = false
                            self.applyDevForcedTrash()
                            return
                        }
                        // 落盘写走同步队列（不卡主线程）；内存态已同步更新，UI 不等落盘。
                        BearyEntrySync.shared.runDiskWrite(accountId: accountId) {
                            // r17-C2：落盘写返回结果，失败记日志（内存态已更新，静默刷新会纠正）。
                            let ok = BearyTrashSyncStore.saveAll(accountId: accountId, items: deduped)
                            if !ok { BearyLog.debug(tag: "BearyEntrySync", "trash saveAll failed account=%d", accountId) }
                        }
                        // 增量更新：无变化时各行原地不动（见 updateListRowsIncrementally）。
                        // 服务器已确认本轮列表：旧空缓存未确认态清掉——空即真空。
                        self.trashStaleEmpty = false
                        self.trashItems = deduped
                        // C-P1-6：静默刷新成功提交即内容已对齐，摘掉快照标注
                        //（提交守卫丢弃旧快照的分支不走到这里，标注保留）。
                        self.trashShowingLocalSnapshot = false
                        self.trashSnapshotSavedAt = nil
                        self.trashHasMore = false
                        self.updateListRowsIncrementally()
                        self.renderStateViews()
                    } else {
                        // 发下一页前再验一次账号与代际（与回包入口守卫同一口径）：
                        // 页满递归是静默链唯一的续发点，在途切号必须在此断链，
                        // 不拿旧游标向新登录态继续请求。
                        if self.isStaleTrashRequest(requestAccountId: accountId, requestAuthEpoch: requestAuthEpoch) {
                            self.trashSilentRefreshing = false
                            self.trashSilentRefreshStartSequence = nil
                            self.trashRemovedDuringSilentRefresh.removeAll()
                            return
                        }
                        guard let last = page.items.last, let lastDeletedAt = last.deletedAt else {
                            // 游标缺失无法续翻：丢弃半截结果，保留旧桶与旧显示。
                            self.trashSilentRefreshing = false
                            self.trashSilentRefreshStartSequence = nil
                            self.trashRemovedDuringSilentRefresh.removeAll()
                            return
                        }
                        self.fetchTrashSilentPage(accountId: accountId, requestAuthEpoch: requestAuthEpoch, before: "\(lastDeletedAt)", beforeId: last.id, accumulated: all)
                    }
                }
            }
        }
    }

    /// 翻页脚部显隐（广场同款三点）：仅翻页请求在途时亮 loading；
    /// 失败仍亮现有的 loadMoreRetryWrap 重试钮，脚部藏起；成功后藏起。
    private func updateTrashFooter() {
        if trashLoadingMore {
            loadMoreFooterView.isHidden = false
            loadMoreFooterView.setState(.loading)
        } else {
            loadMoreFooterView.setState(.hidden)
            loadMoreFooterView.isHidden = true
        }
    }

    private func loadMoreIfNeeded() {
        if trashLoading || trashLoadingMore || trashHasMore == false {
            return
        }
        // 静默刷新在途时不互动续拉（它本来就要拉全桶，续拉只会交错写表）。
        if trashSilentRefreshing {
            return
        }
        guard let lastItem = trashItems.last else { return }
        // G18：末项 deletedAt 缺失时服务端无法用 beforeId 单独分页
        //（无 before 时服务端直接回第一页，续拉只会原地打转），
        // 故 hasMore 置 false 结束分页，不再静默断流（B-G14：无尾部文案）。
        guard let lastDeletedAt = lastItem.deletedAt else {
            trashHasMore = false
            renderStateViews()
            return
        }
        // 新一轮翻页开始即撤旧重试节（滚动触发与点按触发同路）；
        // 本轮若再失败，失败分支会重新立节，不丢重试入口。
        // 静默重试旗同轮清掉：每轮翻页各有一次静默重试机会。
        trashLoadMoreFailed = false
        trashLoadMoreSilentRetried = false
        loadMoreRetryWrap.isHidden = true
        trashLoadingMore = true
        updateTrashFooter()
        // 在途切号门：发起时捕获账号 ID 与鉴权代际（与恢复/彻底删除同款口径）；
        // 回包先比对，失配即旧登录态回包，直接丢弃：不 append、不渲染，
        // 401 也不弹登录。
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestAuthEpoch = BearyAPI.shared.authEpoch
        fetchTrashLoadMorePage(before: "\(lastDeletedAt)", beforeId: lastItem.entryIdentifier, requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch)
    }

    /// 翻页单页请求（loadMoreIfNeeded 与静默重试共用）：游标即入参，
    /// 重试不改页码、不改游标；静默重试时加载态与转圈保持在途，
    /// 滚动守卫（trashLoadingMore）继续拦重复触发。
    private func fetchTrashLoadMorePage(before: String, beforeId: String, requestAccountId: Int?, requestAuthEpoch: Int) {
        BearyAPI.shared.fetchTrash(before: before, beforeId: beforeId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) {
                    self.trashLoadingMore = false
                    self.updateTrashFooter()
                    return
                }
                switch result {
                case .success(let list):
                    self.trashLoadingMore = false
                    self.updateTrashFooter()
                    var seenIdentifiers: Set<String> = []
                    for existing in self.trashItems {
                        seenIdentifiers.insert(existing.entryIdentifier)
                    }
                    var appended: [TrashItem] = []
                    for candidate in list.items {
                        if seenIdentifiers.contains(candidate.entryIdentifier) == false {
                            seenIdentifiers.insert(candidate.entryIdentifier)
                            appended.append(candidate)
                        }
                    }
                    self.trashItems.append(contentsOf: appended)
                    self.trashHasMore = list.hasMore
                    self.appendListRows(appended)
                    // 成功即撤重试节（本轮开始时已撤，此处再确一次）；
                    // hasMore=false 时列表直接结束，不另立“已到底”尾部（B-G14）。
                    self.trashLoadMoreFailed = false
                    self.loadMoreRetryWrap.isHidden = true
                    self.renderStateViews()
                case .failure(let error):
                    // 失败静默自动重试一次（2026-11-22 Li 定）：每轮首次瞬时失败
                    // 先静默重拉同一页，加载态与转圈保持；再失败才落失败分支。
                    if self.isTransientTrashLoadMoreError(error), self.trashLoadMoreSilentRetried == false {
                        self.trashLoadMoreSilentRetried = true
                        self.fetchTrashLoadMorePage(before: before, beforeId: beforeId, requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch)
                        return
                    }
                    self.trashLoadingMore = false
                    self.updateTrashFooter()
                    if case .unauthorized = error {
                        self.notifyTrashLoginOnce()
                    } else {
                        self.showToast(message: "加载失败")
                        // 失败只立尾部重试节：不碰 trashItems、不重建行、
                        // 不动滚动位置；停在尾部无滚动余量时点此节即可重试，
                        // 不再只靠 scrollViewDidScroll 再次越过阈值。
                        self.trashLoadMoreFailed = true
                        self.loadMoreRetryWrap.isHidden = false
                    }
                }
            }
        }
    }

    /// 静默重试只认瞬时失败：取消、离线、鉴权失败、4xx/业务码/解码/
    /// 未找到都是确定性失败，重拉同一请求也不会成，直接走现有失败分支；
    /// 瞬时网络错与 5xx 才值得再拉一次。
    private func isTransientTrashLoadMoreError(_ error: APIError) -> Bool {
        switch error {
        case .cancelled, .unauthorized, .authFailure, .decoding, .notFound, .server:
            return false
        case .http(let status, _):
            return status >= 500
        case .network(let underlying):
            if let urlError = underlying as? URLError,
               urlError.code == .notConnectedToInternet || urlError.code == .cancelled {
                return false
            }
            return true
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateCustomPullIndicator()
        let threshold = scrollView.contentSize.height - scrollView.bounds.height - 200
        if threshold > 0 && scrollView.contentOffset.y > threshold {
            loadMoreIfNeeded()
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        // 自定义下拉触发：手指原始行程满 140pt 松手才刷新。
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        pullEngageTranslation = nil
        if fingerRaw >= 140 && !isCustomPullRefreshing && !trashLoading && !trashBucketLoading {
            // 自定义下拉触发（满 140pt 松手）给一次轻触觉；程序触发的刷新不走这里。
            BearyHaptics.press()
            beginCustomPullRefresh()
        }
    }

    /// 改 contentInset.top 或重载顶 offset，都会把阈值顶到手指下面，旧口径
    /// 一清锚点 fingerRaw 即归零、指示高塌掉，图标还没触发就缩回去。
    /// 锚点只在拖动结束清（scrollViewDidEndDragging 与下方 !isDragging 分支）。
    private func updateCustomPullIndicator() {
        if isCustomPullRefreshing {
            return
        }
        if !scrollView.isDragging {
            pullEngageTranslation = nil
            pullView.frame = CGRect(x: 0, y: -116, width: scrollView.bounds.width, height: 116)
            pullIconView.setPullProgress(0)
            return
        }
        let contentRaw = max(0, -(scrollView.contentOffset.y + scrollView.contentInset.top))
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        if scrollView.contentOffset.y <= -scrollView.contentInset.top && pullEngageTranslation == nil {
            pullEngageTranslation = panTranslation
        }
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        let indicatorHeight = min(fingerRaw * 0.48, 116)
        pullView.frame = CGRect(x: 0, y: indicatorHeight - 116 - contentRaw, width: scrollView.bounds.width, height: 116)
        if indicatorHeight <= 0 {
            pullIconView.setPullProgress(0)
        } else {
            let progress = min(1, indicatorHeight / 67.2)
            pullIconView.setPullProgress(progress)
        }
    }

    private func beginCustomPullRefresh() {
        if isCustomPullRefreshing || trashLoading || trashBucketLoading {
            return
        }
        isCustomPullRefreshing = true
        pullIconView.startSpinning()
        // 回程一次到位：先掐断松手后的表减速/回弹（位置不动、仅停掉动量）。
        // 否则表自带物理动画会与下面 easing 动画双路驱动 contentOffset：
        // 先随惯性多下一截、再被拉回 84 位，即“先下降一点再回去”。
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        let pullIn = {
            self.scrollView.contentInset.top = Self.pullInHeight
            self.scrollView.scrollIndicatorInsets.top = Self.pullInHeight
            self.scrollView.contentOffset = CGPoint(x: 0, y: -Self.pullInHeight)
            self.pullView.frame = CGRect(x: 0, y: -Self.pullInHeight, width: self.scrollView.bounds.width, height: Self.pullInHeight)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullIn()
        } else {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: pullIn)
        }
        pullRefreshCompletion = { [weak self] in self?.endCustomPullRefresh() }
        if trashSilentRefreshing {
            // 已在途的静默刷新跑完即调 completion 收指示器，不另起一轮。
            return
        }
        silentRefreshTrash()
        if !trashSilentRefreshing {
            // 未登录 / 行拖动中被 defer：本次静默刷新没跑起来，无终点会调 completion。
            pullRefreshCompletion = nil
            endCustomPullRefresh()
        }
    }

    private func endCustomPullRefresh() {
        if !isCustomPullRefreshing || customPullEndInFlight {
            return
        }
        customPullEndInFlight = true
        // 收回动画全程仍持刷新旗：跟随侧不中途重写 pullView.frame。
        // 结束时只收指示器——若刷新在途用户已滑到深处（或仍按住拖动），
        // 不再把 contentOffset 拽回 0 顶部，只复位内边距、藏指示头，留在原位置；
        // 仍停在下拉位的才按旧口径回到 0（指示区须收掉）。
        // 下拉位 = -84（见 beginCustomPullRefresh）；8pt 容差内算仍在下拉位。
        let stillAtPullPosition = !self.scrollView.isDragging
            && self.scrollView.contentOffset.y <= -Self.pullInHeight + 8
        // 动量截断（进入侧同款）：只在仍停在下拉位时——此时收回动画要接管
        // offset；松手后的表减速若还在跑，会与收回 easing 双路驱动
        // contentOffset，图标先往下掉一下再上去；先掐断再播动画。
        // 用户已滑走时 offset 不参与收回动画，不碰他的滚动。
        if stillAtPullPosition {
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        }
        let pullOut = {
            self.scrollView.contentInset.top = 0
            self.scrollView.scrollIndicatorInsets.top = 0
            if stillAtPullPosition {
                self.scrollView.contentOffset = CGPoint(x: 0, y: 0)
            }
            self.pullView.frame = CGRect(x: 0, y: -116, width: self.scrollView.bounds.width, height: 116)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullOut()
            self.isCustomPullRefreshing = false
            self.customPullEndInFlight = false
            self.pullIconView.stopSpinning()
        } else {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: pullOut, completion: { _ in
                self.isCustomPullRefreshing = false
                self.customPullEndInFlight = false
                self.pullIconView.stopSpinning()
            })
        }
    }

    // MARK: - 渲染（原地更新：只增删行视图，不整列重建、不滚顶）

    private func renderStateViews() {
        // 新规矩(b)：空/失败/登录态由隐藏变可见时淡入 0.25；列表行已有 stagger，不动。
        let emptyWasHidden = emptyStateView.isHidden
        let failureWasHidden = failureStateView.isHidden
        let loginWasHidden = loginWrap.isHidden
        let hasItems = trashItems.isEmpty == false
        // 首屏骨架：只在网络首拉在途且尚无行时出；有缓存秒显／静默重拉不出。
        let showSkeleton = trashLoading && hasItems == false
        skeletonStack.isHidden = showSkeleton == false
        for row in skeletonStack.arrangedSubviews {
            (row as? BearyTrashSkeletonRowView)?.setShimmerActive(showSkeleton)
        }
        emptyStateView.isHidden = hasItems || trashLoading || trashFirstLoadFailed || trashLoginEmpty || trashStaleEmpty
        emptyTopSpacer.isHidden = emptyStateView.isHidden
        // B-G14（页顶说明行已删，Li 2026-11-23 定）：空态下 headerRow 后的 6pt
        // 间距会叠在 40pt 垫上（46pt），故空态用 0、只剩垫的 40pt；非空态恢复 6。
        contentStack.setCustomSpacing(emptyStateView.isHidden ? 6 : 0, after: headerRow)
        // 失败态：首拉失败仍是「加载失败」；旧空缓存未确认时同一位置显示
        // 「回收站内容暂时看不了」，重试同走 retryTapped。副文案全站同一句、
        // 图标与带图标重试钮走统一失败态（标题／重试动作不变）。
        // configure 可重调（同样式不重建按钮），此处按当前失败旗取值。
        if trashFirstLoadFailed {
            failureStateView.configure(kind: .error, title: NSLocalizedString("trash.load_failed.title", comment: ""), subtitle: NSLocalizedString("common.network_seems_slow", comment: ""), iconName: "icon_cloud_off", actionTitle: NSLocalizedString("common.retry", comment: ""), actionIconName: "icon_refresh", onAction: { [weak self] in self?.retryTapped() })
        } else if trashStaleEmpty {
            failureStateView.configure(kind: .error, title: NSLocalizedString("trash.load_failed.unconfirmed", comment: ""), subtitle: NSLocalizedString("common.network_seems_slow", comment: ""), iconName: "icon_cloud_off", actionTitle: NSLocalizedString("common.retry", comment: ""), actionIconName: "icon_refresh", onAction: { [weak self] in self?.retryTapped() })
        }
        failureStateView.isHidden = (trashFirstLoadFailed == false && trashStaleEmpty == false) || trashLoginEmpty
        loginWrap.isHidden = trashLoginEmpty == false
        if UIAccessibility.isReduceMotionEnabled == false {
            for (view, wasHidden) in [(emptyStateView, emptyWasHidden), (failureStateView, failureWasHidden), (loginWrap, loginWasHidden)] {
                if wasHidden && view.isHidden == false {
                    view.alpha = 0
                    UIView.animate(withDuration: BearyMotion.normal) {
                        view.alpha = 1
                    }
                }
            }
        }
        listStack.isHidden = hasItems == false
        // B-G14: web trash has no trailing "已到底" footer (the list just ends);
        // this page no longer renders one.
        updateTrashStaleLabel()
    }

    /// C-P1-6：离线标注显隐——仅当 flag 开、本次列表来自本地桶、有保存
    /// 时间且列表非空时亮；静默刷新成功 / 网络首拉成功后标志已清，
    /// 这里自然摘掉。文案走 String Catalog（i18n-guard 口径）；相对
    /// 时间复用全站统一口径 publishedRelativeString（中文存量，英文
    /// 相对时间随本地化 v7 后续批次统一换）。
    private func updateTrashStaleLabel() {
        guard BearySnapshotFlags.isDiskSnapshotEnabled,
              trashShowingLocalSnapshot,
              trashItems.isEmpty == false,
              let savedAt = trashSnapshotSavedAt else {
            trashStaleLabel.isHidden = true
            return
        }
        let ms = Int(savedAt.timeIntervalSince1970 * 1000)
        guard let relative = BearyVisibilityText.publishedRelativeString(publishedAtMs: ms) else {
            trashStaleLabel.isHidden = true
            return
        }
        let format = NSLocalizedString("snapshot.stale_data", comment: "")
        trashStaleLabel.text = String(format: format, relative)
        trashStaleLabel.isHidden = false
    }

    /// B4-3：刷新改增量（分页追加仍走 appendListRows，不动）。
    /// 仍在新列表里的行复用原视图——不重建、不重播入场、不丢进行中的按钮态；
    /// 只建新增行（新行走追加同款错峰）、只删消失行，并按新顺序重排。
    /// 回收站条目删后内容不变，复用行只重算 meta 行（日期＋剩余天数，见 A8），其余文案不动；无 identifier 的行无法按键，
    /// 每次刷新重建（服务端条目正常都有 identifier，此为兜底）。
    private func updateListRowsIncrementally() {
        // 无 identifier 的旧行未登记在 rowViewsByIdentifier，先移除，随后按新行重建。
        let registeredViews = Set(rowViewsByIdentifier.values.map({ ObjectIdentifier($0) }))
        for arranged in listStack.arrangedSubviews where registeredViews.contains(ObjectIdentifier(arranged)) == false {
            listStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
            rowGIFOverlays[ObjectIdentifier(arranged)]?.clear()
            rowGIFOverlays[ObjectIdentifier(arranged)] = nil
        }
        // 未登记行只有无 identifier 的行：其按钮登记随行重建一并清掉，避免每刷攒一笔已离场按钮。
        restoreEntries.removeAll { $0.entryIdentifier.isEmpty }
        purgeEntries.removeAll { $0.entryIdentifier.isEmpty }
        let newIdentifiers = Set(trashItems.compactMap({ rowIdentifier(of: $0) }))
        for identifier in Array(rowViewsByIdentifier.keys) where newIdentifiers.contains(identifier) == false {
            if let rowView = rowViewsByIdentifier[identifier] {
                listStack.removeArrangedSubview(rowView)
                rowView.removeFromSuperview()
                rowGIFOverlays[ObjectIdentifier(rowView)]?.clear()
                rowGIFOverlays[ObjectIdentifier(rowView)] = nil
            }
            rowViewsByIdentifier[identifier] = nil
            restoreEntries.removeAll(id: identifier)
            purgeEntries.removeAll(id: identifier)
        }
        let staggerEnabled = UIAccessibility.isReduceMotionEnabled == false
        var placedIdentifiers = Set<String>()
        for (index, trashValue) in trashItems.enumerated() {
            if let identifier = rowIdentifier(of: trashValue),
               placedIdentifiers.contains(identifier) == false,
               let existing = rowViewsByIdentifier[identifier] {
                placedIdentifiers.insert(identifier)
                // A8：复用行重算 meta 行（日期＋剩余天数）：建行时算好的
                // “还剩 N 天”跨过天数边界后刷新也不变，现按当前时间重算；
                // 数字变了才做 0.18s 交叉淡变，不变不动，减动效时直接改文案。
                refreshTrashMetaLabel(in: existing, trashValue: trashValue)
                // 已在正确位置不动；否则移到新位置（按新顺序从左到右处理，
                // 每次落位后前 index + 1 行即为最终顺序）。
                if let current = listStack.arrangedSubviews.firstIndex(where: { $0 === existing }),
                   current != index {
                    listStack.removeArrangedSubview(existing)
                    listStack.insertArrangedSubview(existing, at: index)
                }
                continue
            }
            // 新增行（含重复 identifier 的第二行、无 identifier 行）：新建不登记，
            // 避免同一视图被两次移位、同一 identifier 被两行共用。
            let rowView = makeRowView(trashValue: trashValue)
            if let identifier = rowIdentifier(of: trashValue),
               placedIdentifiers.contains(identifier) == false {
                rowViewsByIdentifier[identifier] = rowView
                placedIdentifiers.insert(identifier)
            }
            listStack.insertArrangedSubview(rowView, at: index)
            if staggerEnabled {
                let delay = min(Double(index) * 0.03, 0.24)
                rowView.alpha = 0
                rowView.transform = CGAffineTransform(translationX: 0, y: 6)
                UIView.animate(withDuration: BearyMotion.normal, delay: delay, options: .curveEaseOut, animations: {
                    rowView.alpha = 1
                    rowView.transform = .identity
                }, completion: nil)
            }
        }
    }

    /// A8：复用行只重算 meta 行文案（TrashText.metaLine 按当前时间现算
    /// 日期与剩余天数），其余内容与按钮态不动；文案不变时不碰视图。
    private func refreshTrashMetaLabel(in rowView: UIView, trashValue: TrashItem) {
        guard let metaLabel = rowView.viewWithTag(Self.trashMetaLabelTag) as? UILabel else { return }
        let newText = TrashText.metaLine(trashValue: trashValue)
        guard metaLabel.text != newText else { return }
        if UIAccessibility.isReduceMotionEnabled {
            metaLabel.text = newText
        } else {
            UIView.transition(with: metaLabel, duration: BearyMotion.micro, options: .transitionCrossDissolve, animations: {
                metaLabel.text = newText
            }, completion: nil)
        }
    }

    private func appendListRows(_ rows: [TrashItem]) {
        // M17：追加行错峰滑入（减动效时直设终值）。
        let staggerEnabled = UIAccessibility.isReduceMotionEnabled == false
        for (index, trashValue) in rows.enumerated() {
            let rowView = makeRowView(trashValue: trashValue)
            if let identifier = rowIdentifier(of: trashValue) {
                rowViewsByIdentifier[identifier] = rowView
            }
            listStack.addArrangedSubview(rowView)
            if staggerEnabled {
                let delay = min(Double(index) * 0.03, 0.24)
                rowView.alpha = 0
                rowView.transform = CGAffineTransform(translationX: 0, y: 6)
                UIView.animate(withDuration: BearyMotion.normal, delay: delay, options: .curveEaseOut, animations: {
                    rowView.alpha = 1
                    rowView.transform = .identity
                }, completion: nil)
            }
        }
    }

    private func rowIdentifier(of trashValue: TrashItem) -> String? {
        let identifier = trashValue.entryIdentifier
        if identifier.isEmpty {
            return nil
        }
        return identifier
    }

    private func makeRowView(trashValue: TrashItem) -> UIView {
        let rowView = UIView()
        rowView.backgroundColor = BearyColors.surface1
        rowView.layer.borderWidth = 0
        rowView.layer.bearyDynamicBorderColor = BearyColors.line
        rowView.layer.cornerRadius = BearyCorners.single
        rowView.translatesAutoresizingMaskIntoConstraints = false

        let innerStack = UIStackView()
        innerStack.axis = .vertical
        innerStack.spacing = 0
        innerStack.translatesAutoresizingMaskIntoConstraints = false

        let summaryLabel = UILabel()
        summaryLabel.numberOfLines = 2
        summaryLabel.font = BearyDynamicType.diaryBodyFont()
        summaryLabel.adjustsFontForContentSizeCategory = true
        summaryLabel.textColor = BearyColors.ink
        // P3-3：日记摘要长串按字符断行，不溢出；字号行高不动（富文本段落同步见下）。
        summaryLabel.lineBreakMode = .byCharWrapping
        // 摘要是日记正文原文，含 [mood:]/[gif:] 记号：走卡片同款渲染，
        // 行高 1.6、字符断行口径与原来一致。
        let summaryStyle = NSMutableParagraphStyle()
        summaryStyle.lineHeightMultiple = 1.6
        summaryStyle.lineBreakMode = .byCharWrapping
        summaryLabel.attributedText = BearyText.inlineAttributedText(from: trashSummary(trashValue), font: BearyDynamicType.diaryBodyFont(), color: BearyColors.ink, paragraphStyle: summaryStyle, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: trashValue.imageKeys)
        // 摘要内联 GIF 覆盖层（卡片同款）：无本层时 [gif:] 只显首帧静图。
        let gifOverlay = BearyInlineGIFOverlay()
        gifOverlay.attach(to: summaryLabel, gifKeys: trashValue.imageKeys ?? [])
        rowGIFOverlays[ObjectIdentifier(rowView)] = gifOverlay

        let metaLabel = UILabel()
        metaLabel.numberOfLines = 0
        metaLabel.font = BearyDynamicType.secondaryFont()
        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.textColor = BearyColors.gray
        metaLabel.tag = Self.trashMetaLabelTag
        metaLabel.text = TrashText.metaLine(trashValue: trashValue)

        let buttonsRow = UIStackView()
        buttonsRow.axis = .horizontal
        buttonsRow.alignment = .center
        buttonsRow.spacing = 8

        let restoreButton = UIButton(type: .custom)
        restoreButton.setTitle("恢复", for: .normal)
        // C2：恢复钮文字与图标走 ink（此前错用蓝色）；彻底删除保持红。
        // 恢复钮图标用 icon_restore：放大看是垃圾桶 + 右侧回旋箭头，字面即“从回收站恢复”，
        // 是全仓唯一合法的 icon_restore 用处（重试/保存/加载/处理处一律不得用它，见 #224 回退）。
        restoreButton.setTitleColor(BearyColors.ink, for: .normal)
        if let restoreImage = BearyIconImages.image(named: "icon_restore", pointSize: 21) {
            restoreButton.setImage(restoreImage, for: .normal)
        }
        restoreButton.imageView?.contentMode = .scaleAspectFit
        restoreButton.tintColor = BearyColors.ink
        restoreButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 5, bottom: 0, right: 0)
        // 扫查组：此前裸 13pt；钮钉高 44，走 cappedFont（上限 20，不撑破）。
        restoreButton.titleLabel?.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 13))
        restoreButton.titleLabel?.adjustsFontForContentSizeCategory = true
        restoreButton.layer.applyLineBorder()
        restoreButton.layer.cornerRadius = BearyCorners.single
        restoreButton.backgroundColor = BearyColors.bg
        restoreButton.contentEdgeInsets = UIEdgeInsets(top: 7, left: 14, bottom: 7, right: 14)
        // B-G14: button fixed height 44 (was >= 44).
        restoreButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        restoreButton.addTarget(self, action: #selector(restoreTapped(_:)), for: .touchUpInside)
        restoreButton.accessibilityLabel = "恢复，\(trashRowTitle(trashValue))"
        restoreButton.bearyAddPressFeedback()
        // P2-4：照抄点赞钮修法——显式给足实测字宽，否则标题被裁：图宽 + titleEdgeInsets 左 5
        // + 实测标题宽 + contentEdgeInsets 左右各 14；取闲/忙两文案之宽的最大值，两态均不裁。
        // 扫查组：量宽字体须与钮字体同为 cappedFont，且等宽改下限（广场失败行 R8 同款）——
        // 等宽 + adjusts 会在档位变化时把变大的标题裁掉，下限则允许钮随字号向外生长。
        let restoreButtonFont = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 13))
        // 「重新检查」态文案更宽，一并计入下限，否则网络失败后切到该态标题被裁。
        let restoreTitleWidth = max(
            ceil(("恢复" as NSString).size(withAttributes: [NSAttributedString.Key.font: restoreButtonFont]).width),
            ceil((NSLocalizedString("trash.recheck.restoring", comment: "") as NSString).size(withAttributes: [NSAttributedString.Key.font: restoreButtonFont]).width),
            ceil((NSLocalizedString("trash.recheck.recheck", comment: "") as NSString).size(withAttributes: [NSAttributedString.Key.font: restoreButtonFont]).width),
            ceil((NSLocalizedString("trash.recheck.checking", comment: "") as NSString).size(withAttributes: [NSAttributedString.Key.font: restoreButtonFont]).width)
        )
        restoreButton.widthAnchor.constraint(greaterThanOrEqualToConstant: (restoreButton.currentImage?.size.width ?? 21) + 5 + restoreTitleWidth + 28).isActive = true

        let spacerView = UIView()
        spacerView.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let purgeButton = UIButton(type: .custom)
        purgeButton.setTitle("彻底删除", for: .normal)
        purgeButton.setTitleColor(BearyColors.destructiveText, for: .normal)
        // 扫查组：同恢复钮——钉高 44，走 cappedFont。
        purgeButton.titleLabel?.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 13))
        purgeButton.titleLabel?.adjustsFontForContentSizeCategory = true
        if let trashImage = BearyIconImages.image(named: "icon_trash", pointSize: 14) {
            purgeButton.setImage(trashImage, for: .normal)
        }
        purgeButton.imageView?.contentMode = .scaleAspectFit
        purgeButton.tintColor = BearyColors.destructiveText
        purgeButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 5, bottom: 0, right: 0)
        purgeButton.layer.applyLineBorder()
        purgeButton.layer.cornerRadius = BearyCorners.single
        purgeButton.backgroundColor = BearyColors.bg
        purgeButton.contentEdgeInsets = UIEdgeInsets(top: 7, left: 14, bottom: 7, right: 14)
        // B-G14: button fixed height 44 (was >= 44).
        purgeButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        purgeButton.addTarget(self, action: #selector(purgeTapped(_:)), for: .touchUpInside)
        purgeButton.accessibilityLabel = "彻底删除，\(trashRowTitle(trashValue))"
        purgeButton.bearyAddPressFeedback()
        // P2-4：同恢复钮修法——图宽 + titleEdgeInsets 左 5 + 实测标题宽 + contentEdgeInsets 左右各 14，
        // 取闲/忙两文案之宽的最大值，两态均不裁。
        // 扫查组：同恢复钮——量宽字体改 cappedFont、等宽改下限，防档位变化时裁字。
        let purgeButtonFont = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 13))
        let purgeTitleWidth = max(
            ceil(("彻底删除" as NSString).size(withAttributes: [NSAttributedString.Key.font: purgeButtonFont]).width),
            ceil(("删除中…" as NSString).size(withAttributes: [NSAttributedString.Key.font: purgeButtonFont]).width)
        )
        purgeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: (purgeButton.currentImage?.size.width ?? 14) + 5 + purgeTitleWidth + 28).isActive = true

        buttonsRow.addArrangedSubview(restoreButton)
        buttonsRow.addArrangedSubview(spacerView)
        buttonsRow.addArrangedSubview(purgeButton)
        innerStack.addArrangedSubview(summaryLabel)
        innerStack.addArrangedSubview(metaLabel)
        innerStack.addArrangedSubview(buttonsRow)
        innerStack.setCustomSpacing(6, after: summaryLabel)
        innerStack.setCustomSpacing(10, after: metaLabel)
        rowView.addSubview(innerStack)
        NSLayoutConstraint.activate([
            innerStack.topAnchor.constraint(equalTo: rowView.topAnchor, constant: 14),
            innerStack.bottomAnchor.constraint(equalTo: rowView.bottomAnchor, constant: -14),
            innerStack.leadingAnchor.constraint(equalTo: rowView.leadingAnchor, constant: 16),
            innerStack.trailingAnchor.constraint(equalTo: rowView.trailingAnchor, constant: -16),
        ])
        restoreEntries.append(button: restoreButton, value: trashValue)
        purgeEntries.append(button: purgeButton, value: trashValue)
        // 行是新建的，按钮文案回到「恢复」——若该篇曾留过未确认态标记，
        // 一并清掉，否则按钮写「恢复」、点按却走「重新检查」，文案与行为对不上。
        trashRecheckIdentifiers.remove(trashValue.entryIdentifier)
        // 真跟手左滑（扫 bug 第 7 项）：回收站为 stack 卡片、无 tableView
        // 滑动 API，故不用系统侧滑，改用每行一个 UIPanGestureRecognizer
        // 做 1:1 跟手拖动——手指左移卡片即左移，松手够 60pt 出菜单、
        // 不够弹回原位。菜单与恢复/彻底删除仍复用按钮路径（见
        // presentTrashActionMenu），不新增执行逻辑；资格与按钮一致：
        // 全部回收站条目均可恢复/彻底删除，仅 busy 守卫由按钮处理内把关。
        // 与上下滚动抢手势见 gestureRecognizerShouldBegin：横滑才接管，
        // 竖滑与滚动进行中一律放行给 scrollView（另见 scrollView 的
        // pan 须等本手势失败才启动，避免滚动半途被横滑抢走）。
        let drag = UIPanGestureRecognizer(target: self, action: #selector(trashCardDragged(_:)))
        drag.delegate = self
        rowView.addGestureRecognizer(drag)
        scrollView.panGestureRecognizer.require(toFail: drag)
        return rowView
    }

    /// 手势仲裁：只有左横滑才让行拖动手势接管；竖滑（|vy| ≥ |vx|）
    /// 与右滑放行给 scrollView；滚动进行中（拖动/减速）不抢，
    /// 避免手指刚松开滚势未消时误触一行把它拖偏。
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer is UIPanGestureRecognizer else { return true }
        if scrollView.isDragging || scrollView.isDecelerating { return false }
        let velocity = (gestureRecognizer as? UIPanGestureRecognizer)?.velocity(in: view) ?? .zero
        return velocity.x < 0 && abs(velocity.x) > abs(velocity.y)
    }

    @objc private func trashCardDragged(_ sender: UIPanGestureRecognizer) {
        guard let rowView = sender.view,
              let identifier = rowViewsByIdentifier.first(where: { $0.value === rowView })?.key,
              trashItems.contains(where: { $0.entryIdentifier == identifier }) else { return }
        switch sender.state {
        case .began:
            if let previous = trashDraggingRow, previous !== rowView {
                previous.transform = .identity
            }
            trashDraggingRow = rowView
            // 入场错峰动画若还在跑（transform/alpha 在途），先停掉它：
            // 动画模型值本就是终值（alpha 1、transform identity），停动画
            // 不会闪回，手指接管后 transform 只由拖动写。
            rowView.layer.removeAllAnimations()
        case .changed:
            let translation = sender.translation(in: view).x
            let offset = max(-trashDragMaxOffset, min(0, translation))
            rowView.transform = CGAffineTransform(translationX: offset, y: 0)
        case .ended:
            trashDraggingRow = nil
            let offset = rowView.transform.tx
            // 未过阈值弹簧复位：松手速度归一化后传弹簧（松手速度 ÷ 回程
            // 距离），慢拖速度近 0 即约等于 0，快甩则带上真实松手速度（草稿箱同款）。
            let distance = abs(offset)
            let springVelocity = distance > 0 ? sender.velocity(in: view).x / distance : 0
            if offset <= -trashDragMenuThreshold {
                resetTrashDragRow(rowView, initialSpringVelocity: springVelocity)
                presentTrashActionMenu(identifier: identifier, rowView: rowView)
            } else {
                resetTrashDragRow(rowView, initialSpringVelocity: springVelocity)
                // 审计-时间线：拖动结束（未出菜单）时应用被冻结的静默刷新。
                if trashSilentRefreshDeferred {
                    trashSilentRefreshDeferred = false
                    silentRefreshTrash()
                }
            }
        case .cancelled, .failed:
            trashDraggingRow = nil
            resetTrashDragRow(rowView)
            // 审计-时间线：拖动取消时复位 transform（resetTrashDragRow）并应用被冻结的静默刷新。
            if trashSilentRefreshDeferred {
                trashSilentRefreshDeferred = false
                silentRefreshTrash()
            }
        default:
            break
        }
    }

    /// 拖动结束/取消后卡片归位：减动效直设，其余以弹簧弹回（只走 transform）。
    private func resetTrashDragRow(_ rowView: UIView, initialSpringVelocity: CGFloat = 0) {
        if UIAccessibility.isReduceMotionEnabled {
            rowView.transform = .identity
            return
        }
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: initialSpringVelocity, options: .curveEaseOut, animations: {
            rowView.transform = .identity
        }, completion: nil)
    }

    /// 左滑菜单本体（原 trashCardSwiped 的弹菜单段原样抽出，触发方式
    /// 由“滑完才弹”改为“跟手拖动 + 松手够距才弹”，菜单内容与后续
    /// 按钮路径一字不动）。
    private func presentTrashActionMenu(identifier: String, rowView: UIView) {
        if presentedViewController != nil { return }
        // 回收站操作菜单改走共享确认底 sheet（原 UIAlertController
        // .actionSheet，标题/选项文案与回调一字不动；iPad popover 锚点
        // 随容器走，不再单独设；rowView 参数保留以免改动调用方）。
        BearyConfirmSheet.show(
            from: self,
            title: "",
            message: nil,
            actions: [
                BearyConfirmSheet.Action(title: "恢复", style: .default) { [weak self] in
                    guard let self = self,
                          let button = self.restoreEntries.button(forID: identifier) else { return }
                    self.restoreTapped(button)
                },
                BearyConfirmSheet.Action(title: "彻底删除", style: .destructive) { [weak self] in
                    guard let self = self,
                          let button = self.purgeEntries.button(forID: identifier) else { return }
                    self.purgeTapped(button)
                },
            ]
        )
    }

    /// 在途切号校验：发起时捕获的账号 ID 与鉴权代际，任一对不上即旧登录态回包。
    /// 账号 ID 拦 A→B 切号；代际拦 A→退出→A 同号重登（id 不变但 SessionManager
    /// 在权威变迁时 bump 了 BearyAPI.authEpoch，见通知页 P1-21）。401 门与同行
    /// 互斥（trashBusyIdentifiers）本身不动，只在调用前加这道门：失配的 401
    /// 也不弹登录，避免旧号 401 把新号界面踢向登录页（BearyAPI 侧已压住全局
    /// onUnauthorized，本地 notifyTrashLoginOnce 是另一条需同门控的路径）。
    private func isStaleTrashRequest(requestAccountId: Int?, requestAuthEpoch: Int) -> Bool {
        return BearyAPI.isStaleAccountLoad(
            requestAccountId: requestAccountId, requestEpoch: requestAuthEpoch,
            currentAccountId: SessionManager.shared.currentUser?.id, currentEpoch: BearyAPI.shared.authEpoch)
    }

    /// 审计-时间线：回收站 401 登录门本页去重；回页时复位（见 viewWillAppear），取消登录后再次 401 仍可提醒。
    private func notifyTrashLoginOnce() {
        if !trashLoginNotified {
            trashLoginNotified = true
            onRequireLogin?()
        }
    }

    /// 回收站摘要兜底（与草稿箱同款链）：标题优先 → 正文摘要 → 图片数量 → 无文字。
    private func trashSummary(_ trashValue: TrashItem) -> String {
        let title = (trashValue.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        let body = (trashValue.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { return body }
        if let count = trashValue.imageKeys?.count, count > 0 { return "（\(count) 张图片）" }
        return "（无文字）"
    }

    /// 回收站按钮无障碍 label 带条目标识——与卡片摘要同款命名顺序：
    /// 标题优先 → 净化后的正文前 20 字 →「这篇日记」；当前列表里另有
    /// 同名篇时补写作日期（标题字段服务端透传；旧缓存缺本键时按 nil 解码）。
    /// 读屏不读记号原文：[mood:]/[gif:] 记号（含尾部截断一半的）先去掉。
    private func trashRowTitle(_ trashValue: TrashItem) -> String {
        let base = trashRowTitleBase(trashValue)
        guard let createdAt = trashValue.createdAt,
              trashItems.contains(where: { $0.id != trashValue.id && trashRowTitleBase($0) == base }) else {
            return base
        }
        return "\(base) · \(TrashText.createdLabel(ms: createdAt, timeZone: trashValue.diaryTimeZone))"
    }

    /// 命名顺序本体：标题 → 净化后正文前 20 字 →「这篇日记」。
    private func trashRowTitleBase(_ trashValue: TrashItem) -> String {
        let title = sanitizedTrashLabelText(trashValue.title ?? "")
        if !title.isEmpty { return title }
        let body = sanitizedTrashLabelText(trashValue.content ?? "")
        if body.isEmpty { return NSLocalizedString("trash.recheck.this_entry", comment: "") }
        return String(body.prefix(20))
    }

    /// 读屏不读记号原文：[mood:]/[gif:] 记号（含尾部截断一半的）先去掉，换行折成空格。
    private func sanitizedTrashLabelText(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if let regex = try? NSRegularExpression(pattern: "\\[mood:[a-z]+\\]|\\[gif:[a-z0-9]+\\]|\\[(mood|gif):[a-z0-9]*$", options: []) {
            text = regex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
            text = text.trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    // MARK: - 恢复 / 彻底删除

    /// U17：进行中按钮置灰/降透明度 + 文案改“恢复中…/删除中…”，结束恢复原态。
    private func setRowButtonBusy(_ button: UIButton, busy: Bool, busyTitle: String, idleTitle: String) {
        button.isEnabled = !busy
        button.alpha = busy ? 0.5 : 1
        button.setTitle(busy ? busyTitle : idleTitle, for: .normal)
    }

    @objc private func restoreTapped(_ sender: UIButton) {
        guard let trashValue = restoreEntries.value(for: sender) else { return }
        let identifier = trashValue.entryIdentifier
        if identifier.isEmpty || trashBusyIdentifiers.contains(identifier) {
            return
        }
        // 未确认恢复态：按钮是「重新检查」，点按走核对流程，不再直接发恢复请求。
        if trashRecheckIdentifiers.contains(identifier) {
            recheckTrashRestore(identifier: identifier, trashValue: trashValue, button: sender)
            return
        }
        trashBusyIdentifiers.insert(identifier)
        // 乐观恢复（本批 ⑧）：行先走，不等回包——点按即退场，失败时按原位
        // 插回＋toast，可再点重试。行既已摘掉，同行彻底删除钮随行消失，
        // 不再另行禁用；purge 确认处的复验守卫（trashBusyIdentifiers）仍拦
        // 住在途期间经刷新重现的行，不会双请求齐飞。
        let restoreIndex = trashItems.firstIndex(where: { $0.entryIdentifier == identifier }) ?? trashItems.count
        removeRow(identifier: identifier)
        // 在途切号门：发起时捕获账号 ID 与鉴权代际（通知页 P1-21 同款口径）。
        // 回调先比对两者，任一对不上即旧登录态回包：只清在途标记（行已乐观
        // 摘掉、落盘未动，切回账号后重拉即恢复），其余一律丢弃，不动当前页、
        // 不清任何桶。
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestAuthEpoch = BearyAPI.shared.authEpoch
        requestRestoreTrash(identifier: identifier, trashValue: trashValue, restoreIndex: restoreIndex, requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch, retryUsed: false)
    }

    /// 乐观恢复请求（本批 ⑧）：4xx 立刻回滚；5xx／超时／连接丢失后台重试一次
    /// （BearyRetryPolicy.publishBackoffInitialDelay，1 秒），重试成功不再回滚，
    /// 仍失败再插回原位＋toast。在途标记只在落定时清：重试窗口内行虽已摘掉，
    /// 刷新重现的行仍被标记拦住，不会重发恢复。
    private func requestRestoreTrash(identifier: String, trashValue: TrashItem, restoreIndex: Int, requestAccountId: Int?, requestAuthEpoch: Int, retryUsed: Bool) {
        BearyAPI.shared.restoreTrashDetail(id: identifier) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) {
                    self.trashBusyIdentifiers.remove(identifier)
                    return
                }
                switch result {
                case .success(let resp):
                    self.trashBusyIdentifiers.remove(identifier)
                    self.handleRestoreTrashSuccess(identifier: identifier, trashValue: trashValue, resp: resp, requestAccountId: requestAccountId)
                case .failure(let error):
                    if Self.isRetryableRestoreError(error), !retryUsed {
                        // 可重试且未试过：1 秒后重发一次。重发前再验一次账号／
                        // 代际——窗口内切号则不发新请求（新号 cookie 下发旧号
                        // 恢复无意义），只清标记，行随切回重拉恢复。
                        DispatchQueue.main.asyncAfter(deadline: .now() + BearyRetryPolicy.publishBackoffInitialDelay) { [weak self] in
                            guard let self = self else { return }
                            if self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) {
                                self.trashBusyIdentifiers.remove(identifier)
                                return
                            }
                            self.requestRestoreTrash(identifier: identifier, trashValue: trashValue, restoreIndex: restoreIndex, requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch, retryUsed: true)
                        }
                    } else {
                        self.trashBusyIdentifiers.remove(identifier)
                        self.handleRestoreTrashFailure(identifier: identifier, trashValue: trashValue, restoreIndex: restoreIndex, error: error)
                    }
                }
            }
        }
    }

    /// 本乐观写点专用的重试判定（与删日记 #2806 同款）：5xx 与超时／连接
    /// 丢失可重试一次；4xx、401、离线、取消、解析失败立刻回滚（离线重试必败，
    /// 不追试；重试 404 不按成功算——服务端恢复语义未核实，404 仍走失败回滚，
    /// 行插回后用户可点恢复重试，或走「重新检查」核对）。
    private static func isRetryableRestoreError(_ error: APIError) -> Bool {
        switch error {
        case .server(_, let status):
            return (status ?? 0) >= 500
        case .http(let status, _):
            return status >= 500
        case .network:
            return error.isTimeoutOrUnknownResult
        default:
            return false
        }
    }

    /// 乐观恢复成功分支（原 restoreTapped 成功分支原样抽出，减去已提前做的
    /// removeRow）：toast 上挂「查看日记」，点按打开刚恢复的那篇；随后记
    /// 防回插、清桶、回调 onRestored。
    private func handleRestoreTrashSuccess(identifier: String, trashValue: TrashItem, resp: RestoreResponse, requestAccountId: Int?) {
        // iCity：恢复回原可见性——服务端返回 published/isPublic 时按其分流，
        // 均缺失时用通用文案，时间线重拉为准，不猜原态。
        // 好友第一期：visibility=friends 时显“仅好友”文案（恢复回仅好友）。
        let restoredMessage: String
        if BearyVisibility.isFriendsOnlyValue(resp.visibility) {
            restoredMessage = NSLocalizedString("trash.restored.friends_only", comment: "")
        } else if resp.published == 1 || resp.isPublic == true {
            restoredMessage = NSLocalizedString("trash.restored.public", comment: "")
        } else if resp.published == 0 || resp.isPublic == false {
            restoredMessage = NSLocalizedString("trash.restored.private", comment: "")
        } else {
            restoredMessage = NSLocalizedString("trash.restored.generic", comment: "")
        }
        // 恢复后行已乐观移除、唯一一篇时随即变空态：toast 上挂「查看日记」，
        // 点了才打开刚恢复的那篇（不点则留在列表，连续恢复多篇不受影响）。
        self.showToast(message: restoredMessage, actionTitle: NSLocalizedString("trash.restored.view_entry", comment: "")) { [weak self] in
            self?.onOpenEntry?(identifier)
        }
        // 防回插：先在主线程记下本轮已移除 id（静默终态检查时
        // 后台落盘写可能尚未执行、代际尚未 +1，只靠代际会漏网），
        // 再把整桶读→过滤→编码→写盘投到同步串行后台队列——
        // 与静默刷新写同一队列，先后顺序即落盘顺序，迟到快照
        // 若已先入队，恢复写随后读桶再清，终态仍不含本篇。
        // 不走 run TrashDiskWrite：removeItem 内部 saveAll 已记
        // 一次代际，再记一次会重复计数。
        // 不限静默刷新在途：首屏请求在途时恢复同样记入，迟到
        // 首屏回包过滤后即消费（见 loadFirstPageFromNetwork）。
        self.trashRemovedDuringSilentRefresh.insert(identifier)
        // 清桶用发起账号，不再读回调时刻账号（已门控，两者此时相等，
        // 但发起值才是本次请求的归属，避免校验与写盘之间再被切号钻空）。
        if let uid = requestAccountId {
            BearyEntrySync.shared.runDiskWrite(accountId: uid) {
                // r17-C2：落盘写返回结果，失败记日志（内存态已更新，静默刷新会纠正）。
                let ok = BearyTrashSyncStore.removeItem(accountId: uid, entryId: identifier)
                if !ok { NSLog("[BearyEntrySync] trash removeItem failed account=%d entry=%@", uid, identifier) }
                // 恢复后重算提醒：在落盘闭包里调，保证读到已移除本篇的新桶，
                // 重算即撤掉该篇的到期提醒（同日到期的其余篇按新篇数重排）。
                BearyLocalNotifications.shared.refreshAll(force: true)
            }
        }
        self.onRestored?(trashValue)
    }

    /// 乐观恢复失败回滚（本批 ⑧）：行已摘掉，先按原位插回（行已在时不重复插），
    /// 再按原有口径 toast；用户可再点恢复重试，在途标记已清。
    /// 网络错误仍走原有「未确认」态：行插回后按钮改成「重新检查」，点按先
    /// 核对状态（请求可能已送达、只是回包丢了，不报“恢复失败”）。
    private func handleRestoreTrashFailure(identifier: String, trashValue: TrashItem, restoreIndex: Int, error: APIError) {
        reinsertRestoredRow(trashValue: trashValue, at: restoreIndex)
        if case .unauthorized = error {
            self.notifyTrashLoginOnce()
        } else if case .network = error {
            self.trashRecheckIdentifiers.insert(identifier)
            if let button = self.restoreEntries.button(forID: identifier) {
                button.setTitle(NSLocalizedString("trash.recheck.recheck", comment: ""), for: .normal)
                button.accessibilityLabel = String(format: NSLocalizedString("trash.recheck.recheck_entry_format", comment: ""), self.trashRowTitle(trashValue))
            }
            self.showToast(message: NSLocalizedString("trash.recheck.unconfirmed", comment: ""))
        } else {
            self.shakeFailedRow(identifier: identifier)
            self.showToast(message: NSLocalizedString("trash.restore.failed", comment: ""))
        }
    }

    /// 乐观恢复回滚：把该篇按原位插回回收站列表（原位按点按时在 trashItems
    /// 里的下标，越界时夹到末尾；行已在时不重复插）。新行走增量刷新同款
    /// 错峰滑入，空态随 renderStateViews 复位。
    private func reinsertRestoredRow(trashValue: TrashItem, at index: Int) {
        let identifier = trashValue.entryIdentifier
        guard trashItems.contains(where: { $0.entryIdentifier == identifier }) == false else { return }
        let clampedIndex = max(0, min(index, trashItems.count))
        trashItems.insert(trashValue, at: clampedIndex)
        updateListRowsIncrementally()
        renderStateViews()
    }

    /// 未确认恢复态的核对：点「重新检查」后翻页查服务端回收站列表，
    /// 确认该篇是否仍在回收站——在才可再次恢复，不在则行已失效。
    private func recheckTrashRestore(identifier: String, trashValue: TrashItem, button: UIButton) {
        trashBusyIdentifiers.insert(identifier)
        setRowButtonBusy(button, busy: true, busyTitle: NSLocalizedString("trash.recheck.checking", comment: ""), idleTitle: NSLocalizedString("trash.recheck.recheck", comment: ""))
        // 扫荡 B 同款：核对期间同行彻底删除钮一并禁用，否则核对在途时
        // 点彻底删除会弹出确认框，与核对结果双请求齐飞。
        let purgeSibling = purgeEntries.button(forID: identifier)
        purgeSibling?.isEnabled = false
        purgeSibling?.alpha = 0.5
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestAuthEpoch = BearyAPI.shared.authEpoch
        recheckTrashRestorePage(identifier: identifier, trashValue: trashValue, button: button, purgeSibling: purgeSibling, requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch, before: nil, beforeId: nil)
    }

    private func recheckTrashRestorePage(identifier: String, trashValue: TrashItem, button: UIButton, purgeSibling: UIButton?, requestAccountId: Int?, requestAuthEpoch: Int, before: String?, beforeId: String?) {
        BearyAPI.shared.fetchTrash(before: before, beforeId: beforeId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) {
                    // 旧登录态回包：busy 复位仍执行（否则行按钮永久置灰），
                    // 未确认态保留，下次点按可再核对。
                    self.trashBusyIdentifiers.remove(identifier)
                    self.setRowButtonBusy(button, busy: false, busyTitle: NSLocalizedString("trash.recheck.checking", comment: ""), idleTitle: NSLocalizedString("trash.recheck.recheck", comment: ""))
                    purgeSibling?.isEnabled = true
                    purgeSibling?.alpha = 1
                    return
                }
                switch result {
                case .success(let page):
                    if page.items.contains(where: { $0.id == identifier }) {
                        // 仍在回收站：回到可恢复态，按钮恢复「恢复」。
                        self.trashRecheckIdentifiers.remove(identifier)
                        self.trashBusyIdentifiers.remove(identifier)
                        self.setRowButtonBusy(button, busy: false, busyTitle: NSLocalizedString("trash.recheck.checking", comment: ""), idleTitle: NSLocalizedString("trash.recheck.restore", comment: ""))
                        button.accessibilityLabel = String(format: NSLocalizedString("trash.recheck.restore_entry_format", comment: ""), self.trashRowTitle(trashValue))
                        purgeSibling?.isEnabled = true
                        purgeSibling?.alpha = 1
                        self.showToast(message: NSLocalizedString("trash.recheck.still_in_trash", comment: ""))
                        return
                    }
                    if page.items.count < 50 {
                        // 翻到底仍无该篇：已不在回收站，行失效——移除本行并清本地桶，
                        // 下次进页不再从旧快照把它带回来。是否恢复过无法区分，
                        // 不猜“已恢复”，只说不在回收站。
                        self.trashRecheckIdentifiers.remove(identifier)
                        self.trashBusyIdentifiers.remove(identifier)
                        purgeSibling?.isEnabled = true
                        purgeSibling?.alpha = 1
                        self.removeRow(identifier: identifier)
                        self.trashRemovedDuringSilentRefresh.insert(identifier)
                        if let uid = requestAccountId {
                            BearyEntrySync.shared.runDiskWrite(accountId: uid) {
                                let ok = BearyTrashSyncStore.removeItem(accountId: uid, entryId: identifier)
                                if !ok { BearyLog.debug(tag: "BearyEntrySync", "trash removeItem failed account=%d entry=%@", uid, identifier) }
                            }
                        }
                        self.showToast(message: NSLocalizedString("trash.recheck.no_longer_in_trash", comment: ""))
                        return
                    }
                    guard let last = page.items.last, let lastDeletedAt = last.deletedAt else {
                        // 游标缺失无法续翻：状态仍未确认，留在「重新检查」态。
                        self.trashBusyIdentifiers.remove(identifier)
                        self.setRowButtonBusy(button, busy: false, busyTitle: NSLocalizedString("trash.recheck.checking", comment: ""), idleTitle: NSLocalizedString("trash.recheck.recheck", comment: ""))
                        purgeSibling?.isEnabled = true
                        purgeSibling?.alpha = 1
                        self.showToast(message: NSLocalizedString("trash.recheck.unconfirmed", comment: ""))
                        return
                    }
                    self.recheckTrashRestorePage(identifier: identifier, trashValue: trashValue, button: button, purgeSibling: purgeSibling, requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch, before: "\(lastDeletedAt)", beforeId: last.id)
                case .failure(let error):
                    self.trashBusyIdentifiers.remove(identifier)
                    self.setRowButtonBusy(button, busy: false, busyTitle: NSLocalizedString("trash.recheck.checking", comment: ""), idleTitle: NSLocalizedString("trash.recheck.recheck", comment: ""))
                    purgeSibling?.isEnabled = true
                    purgeSibling?.alpha = 1
                    if case .unauthorized = error {
                        self.notifyTrashLoginOnce()
                    } else if case .network = error {
                        // 核对本身也断网：状态仍未确认，留在「重新检查」态。
                        self.showToast(message: NSLocalizedString("trash.recheck.unconfirmed", comment: ""))
                    } else {
                        self.shakeFailedRow(identifier: identifier)
                        self.showToast(message: NSLocalizedString("trash.recheck.check_failed", comment: ""))
                    }
                }
            }
        }
    }

    @objc private func purgeTapped(_ sender: UIButton) {
        guard let trashValue = purgeEntries.value(for: sender) else { return }
        let identifier = trashValue.entryIdentifier
        if identifier.isEmpty || trashBusyIdentifiers.contains(identifier) {
            return
        }
        let summary = trashSummary(trashValue)
        let shortSummary = summary.count > 60 ? String(summary.prefix(60)) + "…" : summary
        // 审计 r16 第 16 项：改走共享确认底 sheet（原系统 UIAlertController
        // .alert，标题/正文/按钮文案一字不动；“彻底删除”为危险动作红底）。
        // 叉叉/遮罩/下滑关闭与点“取消”同义（不发请求）。
        BearyConfirmSheet.show(
            from: self,
            title: "彻底删除？",
            message: "\(shortSummary)\n这篇日记和它的图片会被永久删除，无法恢复。",
            actions: [
                BearyConfirmSheet.Action(title: "彻底删除", style: .destructive) { [weak self] in
            guard let self = self else { return }
            // 扫荡 B：确认时再验一次 busy。入口处守卫拦不住已弹出的确认框：
            // 框在屏时点恢复可正常在途，确认后若不复验，恢复与彻底删除
            // 双请求齐飞，恢复成功后删除回 409 还会误弹“删除失败，请重试”。
            // 复验拦住时直接收框、不发请求、不弹 toast（行已由恢复带走）。
            guard !self.trashBusyIdentifiers.contains(identifier) else { return }
            self.trashBusyIdentifiers.insert(identifier)
            self.setRowButtonBusy(sender, busy: true, busyTitle: "删除中…", idleTitle: "彻底删除")
            // 扫荡 B：同行恢复钮在途期间一并禁用（与 restoreTapped 对称），
            // 标题不动，只禁点按，结束时与删除钮一起恢复。
            let restoreSibling = self.restoreEntries.button(forID: identifier)
            restoreSibling?.isEnabled = false
            restoreSibling?.alpha = 0.5
            // 在途切号门：确认框可能横跨一次切号，故在真正发起处（而非
            // purgeTapped 入口）捕获账号 ID 与鉴权代际；失配口径与恢复处一致。
            let requestAccountId = SessionManager.shared.currentUser?.id
            let requestAuthEpoch = BearyAPI.shared.authEpoch
            BearyAPI.shared.purgeTrash(id: identifier) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.trashBusyIdentifiers.remove(identifier)
                    self.setRowButtonBusy(sender, busy: false, busyTitle: "删除中…", idleTitle: "彻底删除")
                    restoreSibling?.isEnabled = true
                    restoreSibling?.alpha = 1
                    if self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) {
                        return
                    }
                    switch result {
                    case .success:
                        // 静态性能修复：彻底删除成功即逐出该篇图片的本机缓存
                        //（trashValue.imageKeys 为服务端透传的原篇图片 keys；
                        // 此前只靠 24 小时 TTL 自然过期）。只清本机缓存。
                        BearyImageLoader.shared.evictEntryImages(keys: trashValue.imageKeys ?? [])
                        // 文件附件：彻底删除成功即清该篇的附件 sidecar 整目录
                        //（恢复不删，只清彻底删除；账号用草稿桶的当前账号，与附件落盘桶一致）。
                        BearyDiaryAttachmentStore.deleteEntryAttachments(entryId: identifier, accountId: BearyDraftStore.currentAccountId)
                        self.removeRow(identifier: identifier)
                        // 防回插 + 后台落盘：口径与恢复成功处完全一致
                        // （主线程先记已移除 id，再走同步串行后台队列清桶）。
                        // 不限静默刷新在途：首屏请求在途时删除同样记入，迟到
                        // 首屏回包过滤后即消费（见 loadFirstPageFromNetwork）。
                        self.trashRemovedDuringSilentRefresh.insert(identifier)
                        // 清桶用发起账号，口径与恢复成功处一致。
                        if let uid = requestAccountId {
                            BearyEntrySync.shared.runDiskWrite(accountId: uid) {
                                // r17-C2：落盘写返回结果，失败记日志（内存态已更新，静默刷新会纠正）。
                                let ok = BearyTrashSyncStore.removeItem(accountId: uid, entryId: identifier)
                                if !ok { BearyLog.debug(tag: "BearyEntrySync", "trash removeItem failed account=%d entry=%@", uid, identifier) }
                                // 彻底删除后重算提醒：在落盘闭包里调，保证读到已移除本篇的新桶，
                                // 重算即撤掉该篇的到期提醒（同日到期的其余篇按新篇数重排）。
                                BearyLocalNotifications.shared.refreshAll(force: true)
                            }
                        }
                        self.onPurged?(trashValue)
                    case .failure(let error):
                        if case .unauthorized = error {
                            self.notifyTrashLoginOnce()
                        } else {
                            self.shakeFailedRow(identifier: identifier)
                            self.showToast(message: BearyRepeatedCopy.deleteFailedRetry)
                        }
                    }
                }
            }
                },
            ]
        )
        // 审计-时间线：此处不加 presentedViewController 守卫——本确认框可由左滑菜单的 action 回调触发，
        // 回调执行时菜单尚未完成 dismiss，守卫会误拦；菜单本身已有守卫，叠页风险已由调用链控制。
        // （BearyConfirmSheet.show 本身亦不另加守卫，与原 alert 同口径。）
    }

    /// 成功后原地移除该行：只动该行视图，不重建列表、不滚顶；空了则出空态。
    private func removeRow(identifier: String) {
        trashItems.removeAll(where: { $0.entryIdentifier == identifier })
        restoreEntries.removeAll(id: identifier)
        purgeEntries.removeAll(id: identifier)
        guard let rowView = rowViewsByIdentifier[identifier] else {
            renderStateViews()
            return
        }
        if trashDraggingRow === rowView {
            trashDraggingRow = nil
        }
        rowViewsByIdentifier[identifier] = nil
        let rowHeight = rowView.bounds.height
        if UIAccessibility.isReduceMotionEnabled || rowHeight <= 0 {
            listStack.removeArrangedSubview(rowView)
            rowView.removeFromSuperview()
            renderStateViews()
            return
        }
        // M17：移除行先淡出 + 高度收起再移除（网页 collapseOut 口径），其余行跟随补位。
        // 2026-10-28 Li 定：高度收到 0 允许改约束，算例外——能走 transform 的走 transform，高度必须收到 0 的例外。
        rowView.clipsToBounds = true
        let heightConstraint = rowView.heightAnchor.constraint(equalToConstant: rowHeight)
        heightConstraint.isActive = true
        UIView.animate(withDuration: BearyMotion.normal, animations: {
            rowView.alpha = 0
            heightConstraint.constant = 0
            self.view.layoutIfNeeded()
        }, completion: { [weak self] _ in
            guard let self = self else { return }
            self.listStack.removeArrangedSubview(rowView)
            rowView.removeFromSuperview()
            self.renderStateViews()
        })
    }

    // MARK: - 轻提示：委托统一 BearyToast。回收站是全屏模态，盖住
    // Chrome，落点由组件回落安全区 -32；展示时长由旧 1.6s 统一为
    // 2.0s，调用签名与文案、触发时机不变。

    /// r21-A6：恢复／彻底删除失败时仍可见的操作行补 0.38s 拒绝摇头
    /// （与私信 shakeFailedRow 同口径：values [0,-8,8,-5,5,0] / BearyMotion.screen；
    /// 减动效时跳过摇头，只留 toast；行已不在屏时不做任何事）。
    private func shakeFailedRow(identifier: String) {
        guard let rowView = rowViewsByIdentifier[identifier] else { return }
        guard BearyMotion.animated(true) else { return }
        rowView.layer.removeAnimation(forKey: "bearyTrashFailShake")
        let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
        shake.values = [0, -8, 8, -5, 5, 0]
        shake.keyTimes = [0, 0.2, 0.4, 0.6, 0.8, 1]
        shake.duration = BearyMotion.screen
        rowView.layer.add(shake, forKey: "bearyTrashFailShake")
    }

    private func showToast(message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        BearyToast.show(in: view, message: message, actionTitle: actionTitle, action: action)
    }
}

// MARK: - 网页文案口径（fmtDayTime / fmtDelLabel / trash-meta）

private enum TrashText {

    static func lineSpaced(text: String, font: UIFont, lineHeightMultiple: CGFloat, color: UIColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = lineHeightMultiple
        // P3-3：富文本段落样式会覆盖 label 的 lineBreakMode，此处同步按字符断行（字号行高不动）。
        style.lineBreakMode = .byCharWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
        return NSAttributedString(string: text, attributes: attributes)
    }

    /// [24] 小项 6：日记创建日期一律“/”绝对日期（2026-11-30 Li 定，广场外一律绝对；
    /// 同年 M/d、跨年 yyyy/M/d，按篇时区；见 BearyLocalizedDate.slashDateString）。
    /// 2026-11-25：日记创建日期走 diaryTimeString；2026-11-30 改走 slashDateString 绝对日期；
    /// 删除日期（deletedLabel）仍走 G8 北京口径，不动。
    /// 日记时区（2026-11-21 v20 §二）：“写于”是日记时间，按原篇时区显示。
    static func createdLabel(ms: Int, timeZone: TimeZone? = nil) -> String {
        let date = Date(millisecondsSince1970: ms)
        return BearyLocalizedDate.slashDateString(from: date, timeZone: timeZone)
    }

    /// 网页 fmtDelLabel：今天 → 今天 H:mm；昨天 → 昨天；否则 M月d日。
    /// [24] 小项 6：今天态小时亦不补零，与上条同口径。
    /// G8：今天/昨天判定与显示均走北京日历/时区，不用设备时区。
    /// 2026-11-21 日期完全本地化：今天／昨天词与日期跟 App 语言（见 BearyLocalizedDate），
    /// 时区沿用既有 GMT+8；中文输出与改前一致。
    static func deletedLabel(ms: Int) -> String {
        let date = Date(millisecondsSince1970: ms)
        let calendar = BearyBeijingDay.calendar
        if calendar.isDateInToday(date) {
            return BearyLocalizedDate.todayWord(timeZone: BearyLocalizedDate.gmt8) + " " + BearyLocalizedDate.timeString(from: date, timeZone: BearyLocalizedDate.gmt8)
        }
        if calendar.isDateInYesterday(date) {
            return BearyLocalizedDate.yesterdayWord(timeZone: BearyLocalizedDate.gmt8)
        }
        // 跨年显示年份（规范 §12）：同年「M月d日」，跨年「yyyy年M月d日」。
        let year = calendar.component(.year, from: date)
        let currentYear = calendar.component(.year, from: Date())
        return year == currentYear
            ? BearyLocalizedDate.monthDayString(from: date, timeZone: BearyLocalizedDate.gmt8)
            : BearyLocalizedDate.yearMonthDayString(from: date, timeZone: BearyLocalizedDate.gmt8)
    }

    /// 网页 trash-meta：写于 … · 删除于 … · 还剩 N 天。
    /// W8：任一字段缺失时该段值显示“—”，不得用 1970 年日期或 0 天填充。
    static func metaLine(trashValue: TrashItem) -> String {
        let createdPart: String
        if let createdAt = trashValue.createdAt {
            createdPart = String(format: NSLocalizedString("trash.meta.created", comment: ""), createdLabel(ms: createdAt, timeZone: trashValue.diaryTimeZone))
        } else {
            createdPart = String(format: NSLocalizedString("trash.meta.created", comment: ""), "—")
        }
        let deletedPart: String
        if let deletedAt = trashValue.deletedAt {
            deletedPart = String(format: NSLocalizedString("trash.meta.deleted", comment: ""), deletedLabel(ms: deletedAt))
        } else {
            deletedPart = String(format: NSLocalizedString("trash.meta.deleted", comment: ""), "—")
        }
        // 扫荡 B：倒计时按 deletedAt 现算，不直接沿用服务端快照。
        // 本地桶的 daysLeft 是上次同步时的快照：离线多日后再进回收站，
        // 快照会把已过去的天数继续算在内（越放越大）。现算公式与服务端
        // GET /beary/api/trash 的 days_left 同款（ceil，不足一天算一天）；
        // 两者都有时取较小值——倒计时只会减少，既纠正陈旧快照，又不因
        // 设备时钟偏慢而多算；只有快照时沿用快照，两者皆无时显“—”。
        let computedDaysLeft: Int? = {
            guard let deletedAt = trashValue.deletedAt else { return nil }
            let nowMs = Date().timeIntervalSince1970 * 1000.0
            // 保留期单档 30 天（Plus 已下线）。
            let remainingDays = ceil((Double(deletedAt) + 30 * 24 * 3600 * 1000 - nowMs) / (24 * 3600 * 1000))
            return max(0, Int(remainingDays))
        }()
        let daysPart: String
        if let stored = trashValue.daysLeft, let computed = computedDaysLeft {
            daysPart = "还剩 \(min(stored, computed)) 天"
        } else if let daysLeft = computedDaysLeft ?? trashValue.daysLeft {
            daysPart = "还剩 \(daysLeft) 天"
        } else {
            daysPart = "还剩 — 天"
        }
        return createdPart + " · " + deletedPart + " · " + daysPart
    }
}

// MARK: - 回收站模型（收尾去重）

// TrashItem / TrashPage 的唯一定义在 BearyAPI.swift（TR-3 收进 BearyAPI）；
// 本文件只补一个别名属性，让行内旧称 entryIdentifier 继续可用，不改行逻辑。
extension TrashItem {
    var entryIdentifier: String { id }
}

// TR-3：三个请求调 BearyAPI 的 fetchTrash(before:beforeId:completion:) /
// restoreTrash(id:completion:) / purgeTrash(id:completion:)，游标 before 为
// deletedAt 的字符串形式（API 侧签名 before: String?）。

// MARK: - 回收站首屏骨架行

/// 回收站首屏骨架行：与真实回收站行同结构——surface1 卡片内两行摘要条、
/// 一行 meta 条、底下一行两个按钮条；扫光走共享 BearySkeletonShimmerView，
/// 与私信／通知骨架行同口径。无文字、不冒充内容，读屏跳过。
private final class BearyTrashSkeletonRowView: UIView {

    private let summaryBar1 = BearySkeletonShimmerView.bar(height: 16)
    private let summaryBar2 = BearySkeletonShimmerView.bar(height: 16)
    private let metaBar = BearySkeletonShimmerView.bar(width: 120, height: 12)
    private let restoreBar = UIView()
    private let purgeBar = UIView()
    private lazy var shimmerView = BearySkeletonShimmerView(blocks: [summaryBar1, summaryBar2, metaBar, restoreBar, purgeBar])

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = BearyColors.surface1
        layer.cornerRadius = BearyCorners.single
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        isUserInteractionEnabled = false
        for bar in [restoreBar, purgeBar] {
            bar.backgroundColor = BearySkeletonShimmerView.baseColor()
            bar.layer.cornerRadius = BearyCorners.single
        }
        let spacerView = UIView()
        spacerView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttonsRow = UIStackView(arrangedSubviews: [restoreBar, spacerView, purgeBar])
        buttonsRow.axis = .horizontal
        buttonsRow.alignment = .center
        buttonsRow.spacing = BearySpace.sm
        summaryBar1.translatesAutoresizingMaskIntoConstraints = false
        summaryBar2.translatesAutoresizingMaskIntoConstraints = false
        metaBar.translatesAutoresizingMaskIntoConstraints = false
        restoreBar.translatesAutoresizingMaskIntoConstraints = false
        purgeBar.translatesAutoresizingMaskIntoConstraints = false
        buttonsRow.translatesAutoresizingMaskIntoConstraints = false
        shimmerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(summaryBar1)
        addSubview(summaryBar2)
        addSubview(metaBar)
        addSubview(buttonsRow)
        addSubview(shimmerView)
        NSLayoutConstraint.activate([
            // 与真实行同几何：内边距上 14／下 14、左右 16；摘要两行、meta 行、
            // 按钮行 44（间距 8／10／10 与 makeRowView 的 6／10 同量级）。
            summaryBar1.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            summaryBar1.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            summaryBar1.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            summaryBar2.topAnchor.constraint(equalTo: summaryBar1.bottomAnchor, constant: 8),
            summaryBar2.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            summaryBar2.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.7, constant: -16),
            metaBar.topAnchor.constraint(equalTo: summaryBar2.bottomAnchor, constant: 10),
            metaBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            buttonsRow.topAnchor.constraint(equalTo: metaBar.bottomAnchor, constant: 10),
            buttonsRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            buttonsRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            buttonsRow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            restoreBar.widthAnchor.constraint(equalToConstant: 84),
            restoreBar.heightAnchor.constraint(equalToConstant: 44),
            purgeBar.widthAnchor.constraint(equalToConstant: 104),
            purgeBar.heightAnchor.constraint(equalToConstant: 44),
            shimmerView.topAnchor.constraint(equalTo: topAnchor),
            shimmerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            shimmerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            shimmerView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 骨架显隐时由页里显式起停扫光（stack 内隐藏行不离窗口，
    /// didMoveToWindow 不会补停；显现时若布局未跑完，layoutSubviews 会补起）。
    func setShimmerActive(_ active: Bool) {
        if active {
            shimmerView.startShimmer()
        } else {
            shimmerView.stopShimmer()
        }
    }
}
