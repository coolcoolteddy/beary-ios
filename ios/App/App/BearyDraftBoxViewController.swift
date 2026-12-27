import UIKit

// ===== 草稿箱弹层（网页草稿箱移植；对应审计 G1）=====
// 网页对照：~/workspace/teddy_site/beary.html 内 #draftModal。
// 形态：系统底部 sheet（UISheetPresentationController，见 BearySystemSheet；
// 2026-11-25 Li 定：所有弹窗都改系统，自研容器退役）；点遮罩关闭与下滑关闭
// 走系统（outside-tap＋抓手）；iPad 宽屏走系统 sheet 宽（600）；
// 面板高度按内容算、320 封顶（第 13 项）；v3 更轻版（2026-12-17）：标题左对齐＋灰份数、右上新建小胶囊、分隔线行只留标题＋时间，高度变化时 refreshDetentsIfNeeded。
// 数据只读草稿 v3（BearyDraftFiles.swift）：v3 存储是多槽数组文件 beary_draft_v3.json，
// 本弹层按 updatedAt 倒序列出全部草稿；旧 v2 单槽由存储层首次读取时迁入 v3，
// 本文件不做迁移、不改存储结构本身。
// 卡片操作：整卡点按打开（onOpen）；垃圾桶常显（2026-12-20 Li 定 B 版），点按/左滑/长按均可删；删除为本地操作：只删该篇（图片文件不动，6 秒撤销期内可原样恢复），
// 删后出 6 秒撤销条，超时丢弃暂存；不碰服务端。
// 调用约定：点“新建日记”只回调 onNew，点卡片只回调 onOpen 并传出该篇草稿；
// 弹窗审计 E1-18 统一退场（第 13 项）：关闭、打开、新建三路共用同一退场
// （dismissWithExitAnimation）——退场走系统 sheet 动画、dismiss 后再调回调，
// 编辑器侧不再另行 dismiss；关闭路回调为空，不重复播动画；关闭与打开/新建均不删任何草稿。
// 约束：颜色只用 BearyColors；面板底色透明、走系统 sheet 自带液态玻璃
// （2026-11-25 Li 定：底部弹窗要不带颜色的液态玻璃效果）；
// 动画遵守 reduced-motion；部署目标 iOS 16.0、Swift 5.0——只用闭包回调，
// 不用 async/await，不用 if-let 简写。

final class BearyDraftBoxViewController: UIViewController, BearySystemSheetSizing, UIGestureRecognizerDelegate {

    // MARK: - 对外 API（编辑器代理按此调用，勿改名）

    init(onNew: @escaping () -> Void, onOpen: @escaping (BearyDraft) -> Void) {
        self.onNewHandler = onNew
        self.onOpenHandler = onOpen
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 状态

    // Also covers interactive dismissal with no onNew/onOpen callback.
    var onBoxDismissed: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed || presentingViewController == nil else { return }
        let resume = onBoxDismissed
        onBoxDismissed = nil
        DispatchQueue.main.async { resume?() }
    }

    let onNewHandler: () -> Void
    let onOpenHandler: (BearyDraft) -> Void
    var drafts: [BearyDraft] = []
    var cardEntries: [(button: UIButton, draftValue: BearyDraft)] = []
    /// 卡片标题/摘要内联 GIF 覆盖层（卡片同款）：按卡片登记，重渲染时一并清理。
    var cardGIFOverlays: [ObjectIdentifier: [BearyInlineGIFOverlay]] = [:]
    /// 草稿卡左滑跟手拖动：当前正在被手指拖动的卡片（同一时刻只可能有一张在拖）；
    /// 新卡开始拖时，上一张若还停在偏移处先瞬间复位，避免两张同偏（复用回收站口径）。
    var draftDraggingCard: UIButton?
    /// 松手执行删除的左滑距离（回收站 trashDragMenuThreshold 同值：卡片左移满此值才删，不满弹回原位）。
    let draftDragDeleteThreshold: CGFloat = BearySwipeDrag.threshold
    /// 手指跟手的最大左移量（回收站 trashDragMaxOffset 同值：再往左拖也不跟，防卡片被拖出屏）。
    let draftDragMaxOffset: CGFloat = BearySwipeDrag.maxOffset
    /// 新规矩 (b)：草稿列表入场动效只播一次（首渲），后续重渲不重播已有卡片。
    /// 审计第 12 项起由 tryPlayEntrance 统一置位（原 renderDrafts 首轮置位已移走）。
    var draftCardsAnimatedOnce = false
    var deleteEntries = BearyRowButtonLookup<BearyDraft>(id: \.draftId)
    var lostEntries = BearyRowButtonLookup<BearyDraft>(id: \.draftId)
    /// 发布失败重试钮（草稿持久标记 lastPublishFailure 非空的卡才有）：
    /// 与 lostEntries 同款行操作按钮查表。
    var retryEntries = BearyRowButtonLookup<BearyDraft>(id: \.draftId)
    /// DF-1/DF-2：编辑器当前正在写的那篇 draftId（由容器/编辑器在呈现草稿箱后设置；
    /// 未设置时“正在写”标记不显示、删正在写回调不触发）。容器接线由总协调收尾。
    var currentDraftId: String?
    /// DF-2：箱内删掉正在写的那篇时通知编辑器（编辑器侧清 draftId、换新 req，
    /// 即网页 deleteDraft 里 edDraftId=null 的等价动作）。容器接线由总协调收尾。
    var onDeleteCurrentDraft: ((String) -> Void)?
    /// 审计 P1-9：箱内撤销恢复草稿时通知容器（恢复写盘成功后才发，容器按 clearedCurrentDraftId 过滤绑回）。
    var onUndoCurrentDraft: ((BearyDraft) -> Void)?
    /// 审计 P1-8：撤销槽改多笔队列（LIFO）——连续删多篇时新删不再杀上一笔的撤销；
    /// 每笔自带 6 秒计时器，到期只清本笔；撤销恢复最近一笔，余笔仍在队列里。
    struct PendingUndo {
        let id: UUID
        let draft: BearyDraft
        let index: Int
        let ticket: BearyLocalClearDurableState.LocalMutationTicket
        let sessionGeneration: Int
        let authEpoch: Int
        var timer: Timer?

        var isCurrent: Bool {
            BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                && SessionManager.shared.currentSessionGeneration == sessionGeneration
                && SessionManager.shared.currentAuthEpoch == authEpoch
        }
    }
    var pendingUndos: [PendingUndo] = []
    var restoringUndoIDs: [String: UUID] = [:]
    // The actual displayed list must belong to the same clear generation
    // before an old row can create a new delete/undo intent.
    var draftsClearTicket: BearyLocalClearDurableState.LocalMutationTicket?
    var draftsSessionGeneration: Int?
    var draftsAuthEpoch: Int?
    var displayedDraftScopeIsCurrent: Bool {
        BearyLocalClearDurableState.acceptsLocalMutation(draftsClearTicket)
            && draftsSessionGeneration == SessionManager.shared.currentSessionGeneration
            && draftsAuthEpoch == SessionManager.shared.currentAuthEpoch
    }
    /// Immutable continuation authority for a row action, not a fresh
    /// ticket acquired after a confirmation or async callback.
    struct DisplayedDraftActionScope {
        let ticket: BearyLocalClearDurableState.LocalMutationTicket
        let sessionGeneration: Int
        let authEpoch: Int
        let card: UIButton
        let draftId: String
    }

    func displayedDraftActionScope(card: UIButton, draftId: String) -> DisplayedDraftActionScope? {
        guard displayedDraftScopeIsCurrent, let ticket = draftsClearTicket,
              let session = draftsSessionGeneration, let auth = draftsAuthEpoch,
              cardEntries.contains(where: { $0.button === card && $0.draftValue.draftId == draftId }) else { return nil }
        return DisplayedDraftActionScope(ticket: ticket, sessionGeneration: session, authEpoch: auth,
                                         card: card, draftId: draftId)
    }

    func isCurrentDisplayedDraftAction(_ scope: DisplayedDraftActionScope) -> Bool {
        BearyLocalClearDurableState.acceptsLocalMutation(scope.ticket)
            && SessionManager.shared.currentSessionGeneration == scope.sessionGeneration
            && SessionManager.shared.currentAuthEpoch == scope.authEpoch
            && cardEntries.contains(where: { $0.button === scope.card && $0.draftValue.draftId == scope.draftId })
    }

    var didPlayEntrance = false
    // 88 包 M8：入场错峰交汇门控——首轮 loadDrafts 回调完成 + 已 Appear 才播，
    // 避免 viewDidAppear 对尚未渲染的空栈空跑、卡片随后硬切出现。
    var draftBoxAppeared = false
    var draftsInitialLoaded = false
    var isDismissing = false
    /// 系统 sheet 下滑／点遮罩关闭经 delegate 守门（撤销确认）：用户在确认框里
    /// 点“仍要关闭”后置位，第二次 shouldDismiss 不再拦截。
    var undoExitConfirmed = false
    /// 无障碍：关闭后焦点返回的触发入口（编辑器草稿钮，由打开方在 present
    /// 前传入；未传入时不发焦点通知）。新建／打开草稿走回调开新界面时不
    /// 用它（新界面自己接管焦点）。
    var accessibilityFocusReturnElement: UIView?
    /// 无障碍：打开首焦点只发一次（viewDidAppear 会在上层弹框关闭回来时
    /// 再触发，不重复抢焦点）。
    var didPostDraftBoxOpenFocus = false
    var bottomSpacerHeight: NSLayoutConstraint?
    /// G5：草稿库读取失败标记（loadAllResult 失败时置位，渲染时出失败态，不出空态）。
    var draftsLoadFailed = false
    /// 审计四轮 06：草稿箱读取代次——每次 loadDrafts +1；回包时校验代次与账号，
    /// 旧结果直接舍弃，不应用到已切号或已有新一轮读取的界面上。
    var draftsLoadGeneration = 0
    /// 草稿库损坏态（lastLoadError 为 corruptStore 时）：失败态下出清除按钮；v2/v1 旧源损坏不属此态。
    var draftsLoadCorrupt = false
    /// 系统抓手占位：14pt（顶距 10 + 抓手 4），与旧把手行同高、标题位置不动；
    /// 抓手本身由系统 sheet 绘制（prefersGrabberVisible），下滑关闭走系统。
    let handleWrapView = UIView()

    // MARK: - 视图

    // 审计第 9 项：滚动取消走共享类（见 BearyNativeCommon.BearyCancellableScrollView）——
    // 从卡片/删除等按钮上起滑时滚动视图能抢到 pan，点按行为不变。
    let sheetScrollView = BearyCancellableScrollView()
    let contentStack = UIStackView()
    let fixedHeaderView = UIView()
    let headerWrap = UIView()
    let titleLabel = UILabel()
    /// 标题旁灰色份数（2026-12-17 v3 更轻版：删副行，份数并入标题行）。
    let countLabel = UILabel()
    let newButton = BearyButton(style: .secondaryOutline(.compact))
    let undoWrap = UIView()
    let undoBar = UIView()
    let undoLabel = UILabel()
    /// 撤销条内联 GIF 覆盖层：单笔文案里的 [gif:] 附件只显首帧，靠它播动画。
    let undoGIFOverlay = BearyInlineGIFOverlay()
    let undoButton = BearyHit44Button(type: .custom)
    let listWrap = UIView()
    let listStack = UIStackView()
    /// 弹窗审计 E1-19：数据未到时的加载占位（复用图片加载同款细圆环
    /// BearyWebRingSpinnerView，不新增图标/文案）。renderDrafts 清空
    /// listStack 时随之一并摘掉，数据到达后不残留。
    let loadingWrap = UIView()
    let loadingSpinner = BearyWebRingSpinnerView()
    let bottomSpacer = UIView()

    /// 第 13 项：面板高度只按内容算，320 只作封顶（不再写死 320 高）。
    let draftBoxMaxHeight: CGFloat = 320

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        // 面板透明，底色与圆角由 BearySystemSheet.configure 统一设。
        view.backgroundColor = .clear
        buildViews()
        buildConstraints()
        // 弹窗审计 E1-19（未覆盖的一半）：无缓存时数据未到先呈现面板框架 + 加载图标，
        // 不等首轮 loadDrafts。副文案在数据到达前先藏起（无卡片可点时提示会误导），
        // renderDrafts 按实际态（列表/空态/失败态）再决定显隐；加载占位由 renderDrafts
        // 清空 listStack 时一并摘掉。
        // 缓存优先 18（Li 2026-11-29 定：有缓存先画缓存、后台再刷新，加载中
        // 不留白转圈）：先同步试读内存缓存，命中即直接画表、不立加载态，
        // 后台读盘只做对齐；无缓存时才进加载态、等读盘回包。
        let cachedSession = SessionManager.shared.currentSessionGeneration
        let cachedAuth = SessionManager.shared.currentAuthEpoch
        if let ticket = BearyLocalClearDurableState.captureLocalMutation(),
           let cached = BearyDraftStore.cachedDrafts(forAccount: BearyDraftStore.currentAccountId),
           BearyLocalClearDurableState.acceptsLocalMutation(ticket),
           cachedSession == SessionManager.shared.currentSessionGeneration,
           cachedAuth == SessionManager.shared.currentAuthEpoch {
            draftsClearTicket = ticket
            draftsSessionGeneration = cachedSession
            draftsAuthEpoch = cachedAuth
            drafts = cached
            renderDrafts()
            draftsInitialLoaded = true
            updatePreferredContentSize()
            tryPlayEntrance()
        }
        // 纯本地直接显示（Li 2026-12-16）：无缓存也不出加载圈，
        // 读盘回来直接画表。
        NotificationCenter.default.addObserver(self, selector: #selector(handleDraftBoxUserChanged), name: .bearyUserDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleDraftBoxUserChanged), name: .bearyLocalDataDidClear, object: nil)
        loadDrafts { [weak self] in
            self?.hideLoadingState()
            self?.renderDrafts()
            self?.draftsInitialLoaded = true
            self?.updatePreferredContentSize()
            self?.tryPlayEntrance()
        }
    }

    /// E1-19 加载态：列表区只放细圆环（上下各 30pt，与空态文案上边距同口径），
    /// 圆环不拦截点按（BearyWebRingSpinnerView 自带 isUserInteractionEnabled=false）。
    private func showLoadingState() {
        loadingWrap.translatesAutoresizingMaskIntoConstraints = false
        loadingWrap.addSubview(loadingSpinner)
        NSLayoutConstraint.activate([
            loadingSpinner.centerXAnchor.constraint(equalTo: loadingWrap.centerXAnchor),
            loadingSpinner.topAnchor.constraint(equalTo: loadingWrap.topAnchor, constant: 30),
            loadingSpinner.bottomAnchor.constraint(equalTo: loadingWrap.bottomAnchor, constant: -30),
        ])
        listStack.addArrangedSubview(loadingWrap)
        loadingSpinner.startSpinning()
    }

    func hideLoadingState() {
        loadingSpinner.stopSpinning()
        listStack.removeArrangedSubview(loadingWrap)
        loadingWrap.removeFromSuperview()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        draftBoxAppeared = true
        // 系统 sheet 下滑／点遮罩关闭经 delegate 守门（撤销确认）：
        // presentationController 在呈现后才存在，首次 appear 时挂上
        // （之后重复出现时重复挂也无害）；待撤销笔只在箱内删卡后才产生，
        // 此时 appear 早已跑完，守门不会迟到。
        presentationController?.delegate = self
        // 卡片随 sheet 入场、不再自播错峰（见 tryPlayEntrance）。
        tryPlayEntrance()
        // 无障碍：打开首焦点只发一次，落到面板标题“草稿箱”；上层弹框关闭
        // 回来时不再重发抢焦点。未开 VoiceOver 时 post 为空操作。
        if !didPostDraftBoxOpenFocus {
            didPostDraftBoxOpenFocus = true
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.isDismissing else { return }
                UIAccessibility.post(notification: .layoutChanged, argument: self.titleLabel)
            }
        }
    }

    /// 动效叠加修复（2026-12-21）：卡片不再自播入场错峰——sheet 上滑
    /// 本身就是内容入场，落位后再清透明上浮 8pt 逐张错峰等于升两次。
    /// 卡片随 sheet 一层升入、直接落终值；本函数只留已播标记，
    /// 调用点（缓存/读盘/viewDidAppear）不变，后续重渲照常不重播。
    func tryPlayEntrance() {
        guard !didPlayEntrance, draftBoxAppeared, draftsInitialLoaded else { return }
        didPlayEntrance = true
        draftCardsAnimatedOnce = true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateBottomSpacer()
        updatePreferredContentSize()
        // 卡片标题/摘要 GIF 跟帧刷新（卡宽落位后算附件矩形，签名未变时内部短路）。
        for overlays in cardGIFOverlays.values { for overlay in overlays { overlay.update() } }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // CGColor 只在赋值时解析一次：深浅切换时重刷卡片描边。
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            for entry in cardEntries {
                entry.button.layer.bearyDynamicBorderColor = BearyColors.line
            }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self, name: .bearyUserDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyLocalDataDidClear, object: nil)
        for pending in pendingUndos { pending.timer?.invalidate() }
    }
}
