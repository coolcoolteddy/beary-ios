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

    var trashItems: [TrashItem] = []
    var trashHasMore = false
    var trashLoading = false
    var trashLoadingMore = false
    /// 第 7 轮属实项 7：翻页失败持续态。true 时尾部多一节直接重试入口；
    /// 由新一轮翻页开始时清掉（点按重试与滚动触发同路）、翻页成功
    /// 或首屏重拉时确认为清掉；本轮若再失败，失败分支重新立节
    ///（照片墙 #729 同款口径：失败不 reload 已有行，保内容与滚动位置）。
    /// 401 不进此态（走登录门）。
    var trashLoadMoreFailed = false
    /// 翻页失败静默自动重试一次（2026-11-22 Li 定；盲盒 poolSilentRetried 同款口径）：
    /// 每轮翻页首次失败先静默重拉同一页（游标/页码不动），再失败才亮尾部重试节；
    /// 新一轮翻页开始时清掉（滚动触发与点按重试同路），每轮各一次。
    var trashLoadMoreSilentRetried = false
    var trashSilentRefreshing = false {
        didSet {
            // 下拉刷新终点：静默刷新链的任何终态（成功收尾／失败／过期／强制态）
            // 都把本旗清掉，顺手收下拉指示器；未下拉时 completion 为 nil，无动作。
            if !trashSilentRefreshing {
                pullRefreshCompletion?()
                pullRefreshCompletion = nil
            }
        }
    }
    var pullRefreshCompletion: (() -> Void)?

    // 下拉刷新：通知页同款自定义下拉头，复用 #2044 的实现（固定高 116、
    // 手指行程 ×0.48 阻尼、32pt 官方刷新图标），不用系统 UIRefreshControl。
    /// 自定义下拉指示器图标（32pt 官方刷新图标、灰色；平时 alpha 0，
    /// 下拉时淡入＋跟随旋转，刷新中常亮连续旋转）。
    lazy var pullIconView = BearyRefreshIconView()

    /// 自定义下拉指示器（通知页同款）：固定高 116、藏在表内容上方
    /// （content y=-116..0），指示高按手指行程 ×0.48 阻尼（上限 116），
    /// 不拦截触摸；刷新中改固定 84 高。
    lazy var pullView: UIView = {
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

    var isCustomPullRefreshing = false
    /// 下拉收回动画在途旗：收回动画全程仍持刷新旗，跟随侧不中途重写 pullView.frame。
    var customPullEndInFlight = false
    /// 一次拖动的 engage 锚点：只锁一次，中途不再凭 offset/inset 阈值清掉。
    var pullEngageTranslation: CGFloat?
    /// 下拉头拉入高度（指示固定 84 高，CustomPullRefreshController.pullInHeight 同款口径）。
    static let pullInHeight: CGFloat = 84
    /// 静默刷新代次守卫（全量同步 trash 腿同款口径，见 BearyEntrySync）：
    /// 刷新开始时记下回收站写盘代际，终态提交前比对——期间发生过任何
    /// trash.json 写盘（恢复/彻底删除清桶、删帖进桶、全量同步提交），
    /// 旧快照即已过期，丢弃本次提交保旧盘，下次进页重刷。
    var trashSilentRefreshStartSequence: Int?
    /// 本轮静默刷新期间恢复/彻底删除成功的 id：恢复/删除的落盘写
    /// 已改走后台串行队列，主线程终态检查时那笔写可能尚未执行、
    /// 代际尚未 +1，故另记一份主线程同步可见的已移除集合防回插。
    /// 刷新开始时清空、终态（成功/失败/游标缺失）时清空，只活一轮。
    /// 同一集合也守网络首拉：首屏请求在途时恢复/删除成功的 id 一并记入，
    /// 迟到首屏回包过滤后即消费（见 loadFirstPageFromNetwork）。
    var trashRemovedDuringSilentRefresh: Set<String> = []
    /// 本地桶后台读在途：loadFirstPage 改异步后防重复进页（重试/
    /// reload 在读桶完成前再调直接丢弃，下次进页重读）。
    var trashBucketLoading = false
    var trashFirstLoadFailed = false
    /// C-P1-6：本地桶快照标注——本次列表来自磁盘桶（非新鲜网络回包）时
    /// 置位，noteRow 下亮「上次数据·X 前」；静默刷新成功提交或网络
    /// 首拉成功后清掉。飞行模式下静默刷新失败，标注常驻。
    var trashShowingLocalSnapshot = false
    var trashSnapshotSavedAt: Date?
    var trashLoginEmpty = false
    /// 旧空缓存未确认态：本地桶为空、静默刷新失败（非 401），服务器未确认
    /// 列表为空——此时不显示「回收站是空的」，改显「回收站内容暂时看不了」
    /// ＋重试；服务器确认（静默刷新成功提交／网络首拉成功）后清掉。
    var trashStaleEmpty = false
    var trashBusyIdentifiers: Set<String> = []
    /// 恢复请求网络失败后未确认态的 id：请求可能已送达、只是回包丢了，
    /// 恢复与否未知——行按钮改成「重新检查」，点按先核对服务端状态，
    /// 确认仍在回收站才可再次恢复；核对完成（在／不在）即清掉。
    var trashRecheckIdentifiers: Set<String> = []
    var restoreEntries = BearyRowButtonLookup<TrashItem>(id: \.entryIdentifier)
    var purgeEntries = BearyRowButtonLookup<TrashItem>(id: \.entryIdentifier)
    var rowViewsByIdentifier: [String: UIView] = [:]
    /// 行摘要内联 GIF 覆盖层（卡片同款）：按行视图登记，行移除时一并清理。
    var rowGIFOverlays: [ObjectIdentifier: BearyInlineGIFOverlay] = [:]
    /// A8：meta 行标签——复用行靠它找到 metaLabel 重算日期/天数（本文件内无其他 tag 使用）。
    static let trashMetaLabelTag = 9917
    /// 真跟手左滑：当前正在被手指拖动的行（同一时刻只可能有一行在拖）；
    /// 新一行开始拖时，上一行若还停在偏移处先瞬间复位，避免两行同偏。
    var trashDraggingRow: UIView?
    /// 审计-时间线：拖动期间被冻结的静默刷新（拖动结束后再应用，见 trashCardDragged）。
    var trashSilentRefreshDeferred = false
    /// 审计-时间线：回收站 401 登录门本页去重（容器 presentLogin 另有顶层去重兜底）；显式“去登录”点按不走本守卫。
    var trashLoginNotified = false
    /// 松手出菜单的左滑距离（卡片左移满此值才弹菜单，不满则弹回原位）。
    let trashDragMenuThreshold: CGFloat = 60
    /// 手指跟手的最大左移量（再往左拖也不跟，防卡片被拖出屏）。
    let trashDragMaxOffset: CGFloat = 140
    /// 列宽必需约束（宽 ≥821 取 600、宽 ≤820 取全宽减 32，值由 updateColumnWidth 在
    /// viewDidLayoutSubviews 里按 bounds 直接派生；设置页 #92 同款，不再走 @750 协商）。
    var trashColWidthConstraint: NSLayoutConstraint?

    // MARK: - 视图

    let scrollView = UIScrollView()
    let contentWrap = UIView()
    let contentStack = UIStackView()
    let headerRow = UIStackView()
    let titleLabel = UILabel()
    let closeButton = BearyHit44Button(type: .custom)
    /// C-P1-6：离线标注行（13pt 灰字，同搜索页横幅样式；隐藏即塌掉）。
    let trashStaleLabel = UILabel()
    let listStack = UIStackView()
    /// 首屏骨架（无缓存桶网络首拉时出；有缓存先读本地秒显、再静默重拉，不出骨架）。
    /// 回收站是 stack 列表、无 tableView，BearySkeletonCell（UITableViewCell）
    /// 没法直接复用；此处按真实回收站行结构拼骨架行，扫光走共享
    /// BearySkeletonShimmerView（私信／通知骨架行同款口径）。
    let skeletonStack = UIStackView()
    // 空态走 BearyStateView（contentStack 的 arranged subview）。
    let emptyStateView = BearyStateView()
    // B-G14: trash empty-state 40pt top pad (web trashEmptyHtml padding-top:40).
    let emptyTopSpacer = UIView()
    // B 批示范接入：失败态改走统一 BearyStateView（错误重试态），失败文案与重试动作不变；
    // 空态已走 BearyStateView（本批）；登录态 loginWrap 不动；Feed/Profile 各页的接入留给卡片线。
    // 失败块屏中居中：不进 contentStack（栈内位置随头行／列表走、不在屏中），
    // 改直接挂 view、centerX／centerY 对齐（地图页失败页同款）。
    let failureStateView = BearyStateView()
    /// 翻页加载脚部（广场同款 BearyLoadMoreFooterView）：翻页请求在途时亮
    /// 三个跳动点；失败仍走现有的 loadMoreRetryWrap 重试钮，不用脚部 failed 态；
    /// 成功／无更多页时藏起（B-G14：已到底无尾部文案）。
    let loadMoreFooterView = BearyLoadMoreFooterView()
    /// 翻页失败尾部重试节（照片墙 #729 同款：仅失败时出现的一节入口，
    /// 平时隐藏；已到底时仍无尾部，沿用 B-G14 网页对照——列表直接结束）。
    let loadMoreRetryWrap = UIStackView()
    let loadMoreRetryButton = BearyHit44Button(type: .custom)
    let loginWrap = UIStackView()
    // 审计-时间线：回收站“去登录”钮改 BearyHit44Button，视觉帧不动、热区扩至 44×44（纵向扩区受 loginWrap 栈界约束，见 PR 说明）。
    let loginButton = BearyHit44Button(type: .custom)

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
}
