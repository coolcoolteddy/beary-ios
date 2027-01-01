import UIKit

// 许愿墙原生列表页（2026-12-08）：App 干净风，功能与网页版 1:1。
// 结构照快照列表同款底 sheet 口径：标题＋副标题＋发起钮＋表单在表头，
// 愿望卡片走表体，页脚只留一行说明文字（网页版三链接去掉，Li 2026-12-08 定，
// App 不加载网页内容）；下拉刷新不做（网页版也没有，列表靠进页／发愿后重拉＋失败重试）。
// 投票乐观更新＋失败回滚＋单条串行，照网页版逻辑；排序服务端定序，客户端不排序。
final class BearyWishWallViewController: UIViewController, BearySystemSheetSizing {

    /// 空态行区高下限（快照列表同款：加载态即按此预留，面板打开就
    /// 不以 0 高亮相；实际行区高按空态实测高撑开，见 currentRowHeight）。
    private static let emptyRowHeight: CGFloat = 116
    /// 失败态行区高下限：StateView 多一行重试钮（间距 12＋钮高 44）。
    private static let failedRowHeight: CGFloat = 172
    /// 行区封顶高：最多露约 3 张卡，超出滚动；sheet 本身另有 88% 屏高封顶。
    /// 表头与页脚不算进行区（2026-12-12 预览定版：sheet 高按内容撑开）。
    private static let maxRowHeight: CGFloat = 420

    private var wishes: [BearyWish] = []
    private var isLoading = false
    private var loadFailed = false
    private var isFormOpen = false
    private var pageID: UUID?
    private var formID = UUID()
    private enum PendingWish: Equatable {
        case posting(UUID)
        case checking(UUID)
    }
    private var pendingWish: PendingWish?
    // 仅在本控制器内记住重开后未编辑原稿的结果，不写草稿或账号存储。
    private var preservedResult: (request: WishSubmission, confirmed: Bool)?

    // 仅限定回包能否操作原界面。发布仍走匿名请求，不传账号或会话信息。
    private struct WishSession {
        let accountID = SessionManager.shared.currentUser?.id
        let generation = SessionManager.shared.currentSessionGeneration
        let authEpoch = SessionManager.shared.currentAuthEpoch
        let clearTicket = BearyLocalClearDurableState.captureLocalMutation()

        var isCurrent: Bool {
            accountID == SessionManager.shared.currentUser?.id
                && generation == SessionManager.shared.currentSessionGeneration
                && authEpoch == SessionManager.shared.currentAuthEpoch
                && BearyLocalClearDurableState.acceptsLocalMutation(clearTicket)
        }
    }

    private struct WishSubmission {
        let id = UUID()
        let session = WishSession()
        let pageID: UUID
        let formID: UUID
        let input: BearyWishWallFormView.Input

        // 60 秒内同设备同标题会返回旧行。仅凭 POST 的 id 无法确认后来改过的说明。
        func matches(_ rows: [BearyWish], rowID: Int) -> Bool {
            // 只回 ok 时仍按成功刷新，但不能用墙上已有的同文愿望替本次确认。
            guard rowID > 0 else { return false }
            let candidates = rows.filter { $0.id == rowID }
            guard candidates.count == 1, let row = candidates.first,
                  (row.authorId ?? 0) == 0, (row.authorKey ?? "").isEmpty || row.isMine else { return false }
            return row.title.utf8.elementsEqual(input.rawTitle.trimmed.utf8)
                && (row.detail ?? "").utf8.elementsEqual(input.detail.utf8)
        }
    }

    private var expandedWishIds = Set<Int>()
    private var voteBusyWishIds = Set<Int>()
    private let api = BearyWishWallAPI()
    private var moderationObservers: [NSObjectProtocol] = []
    private var appliedRevision: UInt64?
    private var reporting = Set<Int>()
    // 临时隐藏与已确认记录分开，避免失败回滚覆盖刷新、投票或其他举报。
    private var blocking: [Int: BearyWishBlockTarget] = [:]
    private var visibleWishes: [BearyWish] {
        guard !blocking.isEmpty else { return wishes }
        let keys = Set(blocking.values.map(\.key))
        return wishes.filter { wish in
            blocking[wish.id] == nil && !(wish.blockKey.map(keys.contains) ?? false)
        }
    }

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let headerView = UIView()
    private let subtitleLabel = UILabel()
    private let startButton = BearyButton(style: .primaryPill(.orange))
    private let formView = BearyWishWallFormView()
    private let footerLabel = UILabel()
    private let emptyStateView = BearyStateView()
    private let loadingIndicator = BearyThreeDotsView()
    private var keyboardAvoidance: BearySheetKeyboardAvoidance?
    private var emptyCenterYConstraint: NSLayoutConstraint?
    private var loadingCenterYConstraint: NSLayoutConstraint?

    /// 表头／页脚实测高：detent 高显式相加（表头是 tableHeaderView 滚动内容，
    /// 不进整 view 的 AutoLayout 量高，旧口径只量到行区把内容全裁掉）。
    private var headerHeight: CGFloat = 0
    private var footerHeight: CGFloat = 0
    private var lastHeaderWidth: CGFloat = -1
    private var lastFooterWidth: CGFloat = -1

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        buildHeader()
        buildTable()

        keyboardAvoidance = BearySheetKeyboardAvoidance(view: view) { [weak self] keyboardTop, _ in
            self?.adjustForKeyboard(keyboardTop)
        }
        // 旧页面退出后仍可能收到真实回执。两种入口共用本页的观察与过滤。
        for name in [BearyWishWallModeration.didConfirm, UIApplication.didBecomeActiveNotification] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.reconcileModeration()
            }
            moderationObservers.append(observer)
        }
        loadWishes()
    }

    deinit {
        for observer in moderationObservers { NotificationCenter.default.removeObserver(observer) }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        pageID = UUID()
        reconcileModeration()
    }

    override func viewWillDisappear(_ animated: Bool) {
        pageID = nil
        super.viewWillDisappear(animated)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 确认退出才取消，避免下滑后回弹或弹出菜单误伤本页。
        if isBeingDismissed { api.close() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if abs(tableView.bounds.width - lastHeaderWidth) > 0.5 {
            lastHeaderWidth = tableView.bounds.width
            updateHeaderView()
        }
        if abs(tableView.bounds.width - lastFooterWidth) > 0.5 {
            lastFooterWidth = tableView.bounds.width
            updateFooterView()
        }
        updatePreferredContentSize()
    }

    /// 字号档变化时量高缓存失效，下一帧按新字号重算。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            lastHeaderWidth = -1
            lastFooterWidth = -1
            updateHeaderView()
            updateFooterView()
            tableView.reloadData()
            tableView.layoutIfNeeded()
            updatePreferredContentSize()
        }
    }

    /// detent 高显式相加：表头实测高＋行区高（封顶）＋页脚实测高＋底边距＋
    /// 底安全区。表只钉顶／底，detent 决定高、表内滚动。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let rowHeight = currentRowHeight()
        // 空态／加载锚到表头以下的行区中心，行区高随空态实测高走，
        // 不再居中压在表头区（有行时空态隐藏，中心位置不显）。
        emptyCenterYConstraint?.constant = headerHeight + rowHeight / 2
        loadingCenterYConstraint?.constant = headerHeight + rowHeight / 2
        BearySystemSheet.applyComposedContentSize(
            for: self,
            fittingHeights: [headerHeight + rowHeight + footerHeight],
            bottomPadding: BearySheetChrome.listBottomPadding,
            extraBottomInset: extraBottomInset
        )
    }

    private func currentRowHeight() -> CGFloat {
        if loadFailed || visibleWishes.isEmpty {
            // 行区高取下限与空态实测高＋上下留白的较大者（快照列表
            // 同款）：写死高在大字号标题换行时会溢出压表头副标题。
            // refreshEmptyState 已 configure 到目标态后才量。
            let baseHeight = loadFailed ? Self.failedRowHeight : Self.emptyRowHeight
            let availableWidth = tableView.bounds.width > 0
                ? tableView.bounds.width - BearySpace.xxxl
                : max(bearyFallbackWidth(for: view) - BearySpace.xxxl, 0)
            return max(baseHeight, emptyStateView.fittingHeight(forWidth: availableWidth) + BearySpace.lg)
        }
        let rowsHeight = tableView.contentSize.height - headerHeight - footerHeight
        return min(max(rowsHeight, Self.emptyRowHeight), Self.maxRowHeight)
    }

    private func buildHeader() {
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = BearyDynamicType.secondaryFont()
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = BearyColors.gray
        subtitleLabel.numberOfLines = 0
        subtitleLabel.text = NSLocalizedString("wishwall.subtitle", comment: "")

        startButton.translatesAutoresizingMaskIntoConstraints = false
        startButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowMinHeight).bearyPriority998().isActive = true
        startButton.setTitle(NSLocalizedString("wishwall.start", comment: ""), for: .normal)
        startButton.addTarget(self, action: #selector(startTapped), for: .touchUpInside)
        startButton.bearyAddPressFeedback()

        formView.isHidden = true
        formView.onCancel = { [weak self] in self?.setFormOpen(false) }
        formView.onSubmit = { [weak self] input in self?.submitWish(input) }
        formView.onHeightChange = { [weak self] in
            self?.updateHeaderView()
            self?.updatePreferredContentSize()
        }

        // 去大标题：只留副标题小灰字，标题语义进副标题读屏。
        subtitleLabel.accessibilityLabel = NSLocalizedString("wishwall.title", comment: "") + "。" + NSLocalizedString("wishwall.subtitle", comment: "")
        subtitleLabel.accessibilityTraits.insert(.header)
        let stack = UIStackView(arrangedSubviews: [subtitleLabel, startButton, formView])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearySpace.sm
        stack.alignment = .fill
        stack.setCustomSpacing(BearySpace.xxl, after: subtitleLabel)
        stack.setCustomSpacing(BearySpace.lg, after: startButton)
        headerView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: headerView.topAnchor, constant: BearySheetChrome.titleTopInset),
            stack.leadingAnchor.constraint(equalTo: headerView.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            stack.trailingAnchor.constraint(equalTo: headerView.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            stack.bottomAnchor.constraint(equalTo: headerView.bottomAnchor, constant: -BearySpace.sm),
        ])

        footerLabel.translatesAutoresizingMaskIntoConstraints = false
        footerLabel.font = BearyDynamicType.captionFont()
        footerLabel.adjustsFontForContentSizeCategory = true
        footerLabel.textColor = BearyColors.gray
        footerLabel.textAlignment = .left
        footerLabel.numberOfLines = 0
        footerLabel.text = NSLocalizedString("wishwall.footer_note", comment: "")
    }

    private func buildTable() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 120
        tableView.keyboardDismissMode = .interactive
        view.bearyInstallTapToDismissKeyboard()
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(BearyWishWallCell.self, forCellReuseIdentifier: "BearyWishWallCell")
        view.addSubview(tableView)

        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.isHidden = true
        view.addSubview(emptyStateView)

        loadingIndicator.isHidden = true
        view.addSubview(loadingIndicator)

        let emptyCenterY = emptyStateView.centerYAnchor.constraint(equalTo: view.topAnchor)
        emptyCenterYConstraint = emptyCenterY
        let loadingCenterY = loadingIndicator.centerYAnchor.constraint(equalTo: view.topAnchor)
        loadingCenterYConstraint = loadingCenterY
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySheetChrome.listBottomPadding),

            emptyStateView.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            emptyCenterY,
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg),

            loadingIndicator.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            loadingCenterY,

        ])
        updateHeaderView()
        updateFooterView()
    }

    /// 表头是表的一部分：表单展开／收起改高度后重挂一次，表才认新高。
    /// 只在高度真变时重挂——无条件重挂会把表滚回顶部。
    private func updateHeaderView() {
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : 375
        headerView.frame = CGRect(x: 0, y: 0, width: width, height: 0)
        headerView.setNeedsLayout()
        headerView.layoutIfNeeded()
        let height = ceil(headerView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height)
        headerView.frame.size.height = height
        let changed = abs(height - headerHeight) > 0.5
        headerHeight = height
        guard changed || tableView.tableHeaderView == nil else { return }
        tableView.tableHeaderView = headerView
    }

    private func updateFooterView() {
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : 375
        let footer = UIView(frame: CGRect(x: 0, y: 0, width: width, height: 0))
        footer.addSubview(footerLabel)
        NSLayoutConstraint.activate([
            footerLabel.topAnchor.constraint(equalTo: footer.topAnchor, constant: BearySpace.lg),
            footerLabel.leadingAnchor.constraint(equalTo: footer.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            footerLabel.trailingAnchor.constraint(equalTo: footer.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            footerLabel.bottomAnchor.constraint(equalTo: footer.bottomAnchor, constant: -BearySpace.sm),
        ])
        footer.setNeedsLayout()
        footer.layoutIfNeeded()
        let height = footer.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        footer.frame.size.height = ceil(height)
        footerHeight = footer.frame.size.height
        tableView.tableFooterView = footer
    }

    @objc private func retryTapped() {
        loadWishes()
    }

    @objc private func startTapped() {
        setFormOpen(!isFormOpen)
        if isFormOpen {
            formView.focusTitle()
        }
    }

    private func setFormOpen(_ open: Bool) {
        guard isFormOpen != open else { return }
        formID = UUID()
        isFormOpen = open
        if !open {
            // 收起／取消只藏表单、不清内容：写一半误点收起，重开
            // 还在；发布成功后才 reset（verifySubmission 核实后）。
            view.endEditing(true)
        }
        startButton.setTitle(
            NSLocalizedString(open ? "wishwall.collapse" : "wishwall.start", comment: ""),
            for: .normal
        )
        let changes = {
            self.formView.isHidden = !open
            self.updateHeaderView()
            self.view.layoutIfNeeded()
        }
        if UIAccessibility.isReduceMotionEnabled {
            changes()
        } else {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: changes)
        }
        updatePreferredContentSize()
    }

    private func loadWishes(checking submission: (request: WishSubmission, rowID: Int)? = nil) {
        // 已在途的旧列表不能证明后发的写入。沿用原来的单次刷新，不额外请求。
        guard !isLoading else {
            if let submission {
                verifySubmission(submission.request, rowID: submission.rowID, rows: nil)
            }
            return
        }
        isLoading = true
        let presents = submission == nil || submission?.request.pageID == pageID
        if presents {
            loadFailed = false
            loadingIndicator.startAnimating()
            refreshEmptyState()
        }
        api.fetchWishes { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, !self.api.isClosed else { return }
                if let submission, self.pendingWish != .checking(submission.request.id) { return }
                self.isLoading = false
                if presents { self.loadingIndicator.stopAnimating() }
                guard self.api.isCurrentDevice else {
                    if submission != nil { self.finishSubmission() }
                    self.wishes = []
                    self.loadFailed = true
                    self.refreshEmptyState()
                    self.tableView.reloadData()
                    return
                }
                defer {
                    if let submission {
                        self.verifySubmission(submission.request, rowID: submission.rowID, rows: try? result.get())
                    }
                }
                // 离页又返回，原请求仍可核实是否已提交，但不把旧列表或提示装到新页面。
                if let submission, self.pageID != submission.request.pageID || !submission.request.session.isCurrent {
                    if presents { self.refreshEmptyState() }
                    return
                }
                switch result {
                case .success(let wishes):
                    self.loadFailed = false
                    for target in self.blocking.values { target.checkRefresh(wishes) }
                    // 按本设备已有的本地保护过滤。列表缺席不能补造成功回执。
                    self.wishes = BearyWishWallModeration.visibleWishes(in: wishes)
                    self.appliedRevision = BearyWishWallModeration.revision
                case .failure(let error):
                    // 断网降级：已有列表不清空（发愿后重拉失败不
                    // 把整墙抹掉），保留＋toast 明示已过期；首次
                    // 无列表才走失败空态＋重试。关停显维护文案。
                    if error.isDisabled {
                        self.loadFailed = self.visibleWishes.isEmpty
                        BearyToast.show(in: self.view, message: NSLocalizedString("common.feature_maintenance", comment: ""))
                    } else if self.visibleWishes.isEmpty {
                        self.loadFailed = true
                    } else {
                        self.loadFailed = false
                        BearyToast.show(in: self.view, message: NSLocalizedString("wishwall.load_failed", comment: ""))
                    }
                }
                self.refreshEmptyState()
                self.tableView.reloadData()
                self.tableView.layoutIfNeeded()
                self.updatePreferredContentSize()
            }
        }
    }

    private func refreshEmptyState() {
        if isLoading {
            emptyStateView.isHidden = true
        } else if loadFailed {
            emptyStateView.configure(
                kind: .error,
                title: NSLocalizedString("wishwall.load_failed", comment: ""),
                subtitle: nil,
                iconName: "icon_sparkles",
                actionTitle: NSLocalizedString("common.retry", comment: ""),
                actionIconName: "icon_refresh",
                onAction: { [weak self] in self?.retryTapped() }
            )
            emptyStateView.isHidden = false
        } else if visibleWishes.isEmpty {
            emptyStateView.configure(
                kind: .empty,
                title: NSLocalizedString("wishwall.empty", comment: ""),
                subtitle: nil,
                iconName: "icon_sparkles",
                actionTitle: nil
            )
            emptyStateView.isHidden = false
        } else {
            emptyStateView.isHidden = true
        }
    }

    private func submitWish(_ input: BearyWishWallFormView.Input) {
        guard let pageID = pageID, isFormOpen, pendingWish == nil else { return }
        if let result = preservedResult, result.request.session.isCurrent, result.request.input == input {
            if result.confirmed {
                formView.showError(NSLocalizedString("wishwall.already_submitted", comment: ""))
            } else {
                // 退页时没机会看到结果。先告知尚未确认，用户看过后仍能明确重试。
                preservedResult = nil
                formView.showError(NSLocalizedString("wishwall.publish_unconfirmed", comment: ""))
            }
            return
        }
        preservedResult = nil
        let title = input.rawTitle.trimmed
        let detail = input.detail
        if title.isEmpty {
            formView.showError(NSLocalizedString("wishwall.error_empty_title", comment: ""))
            return
        }
        if title.count > BearyWishWallFormView.titleMaxLength || detail.count > BearyWishWallFormView.detailMaxLength {
            formView.showError(NSLocalizedString("wishwall.error_length", comment: ""))
            return
        }
        let request = WishSubmission(pageID: pageID, formID: formID, input: input)
        pendingWish = .posting(request.id)
        formView.hideError()
        formView.setSubmitting(true)
        api.createWish(title: title, detail: detail) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, !self.api.isClosed, self.pendingWish == .posting(request.id) else { return }
                guard request.session.isCurrent else {
                    self.finishSubmission()
                    return
                }
                switch result {
                case .success(let rowID):
                    self.pendingWish = .checking(request.id)
                    self.loadWishes(checking: (request, rowID))
                case .failure(let error):
                    defer { self.finishSubmission() }
                    if self.ownsForm(request) {
                        self.showSubmissionError(error, sameInput: self.formView.input == request.input)
                    } else if error.isUnconfirmed, self.formView.input == request.input {
                        self.preservedResult = (request, false)
                    }
                }
            }
        }
    }

    private func ownsForm(_ request: WishSubmission) -> Bool {
        pageID == request.pageID && isFormOpen && formID == request.formID
    }

    private func verifySubmission(_ request: WishSubmission, rowID: Int, rows: [BearyWish]?) {
        guard pendingWish == .checking(request.id) else { return }
        defer { finishSubmission() }
        guard request.session.isCurrent else { return }
        let confirmed = rows.map { request.matches($0, rowID: rowID) } ?? false
        guard ownsForm(request) else {
            if formView.input == request.input { preservedResult = (request, confirmed) }
            return
        }
        guard confirmed else {
            formView.showError(NSLocalizedString("wishwall.publish_unconfirmed", comment: ""))
            return
        }
        guard formView.input == request.input else { return }
        formView.reset()
        setFormOpen(false)
    }

    private func finishSubmission() {
        pendingWish = nil
        formView.setSubmitting(false)
    }

    private func showSubmissionError(_ error: BearyWishWallError, sameInput: Bool) {
        switch error {
        case _ where error.isDisabled:
            formView.showError(NSLocalizedString("common.feature_maintenance", comment: ""))
        case .rateLimited:
            formView.showError(NSLocalizedString("repeated.too_frequent_retry_later", comment: ""))
        case .badWish where sameInput:
            formView.showError(NSLocalizedString("wishwall.error_length", comment: ""))
        case .contentBlocked where sameInput:
            formView.showError(NSLocalizedString("wishwall.error_content_blocked", comment: ""))
        case _ where error.isUnconfirmed:
            formView.showError(NSLocalizedString("wishwall.publish_unconfirmed", comment: ""))
        default:
            formView.showError(NSLocalizedString("wishwall.error_publish_failed", comment: ""))
        }
    }

    /// 投票：网页版逻辑——再点同票取消、点按即改数、失败回滚、每条同时只一个请求在途。
    private func vote(wish: BearyWish, target: Int) {
        guard let visibleRow = currentRow(for: wish), !voteBusyWishIds.contains(wish.id) else { return }
        guard let row = wishes.firstIndex(where: { $0.id == wish.id }) else { return }
        let next = (wishes[row].myVote == target) ? 0 : target
        let prevVote = wishes[row].myVote
        let prevUp = wishes[row].upCount
        let prevDown = wishes[row].downCount
        applyVoteState(row: row, next: next)
        voteBusyWishIds.insert(wish.id)
        tableView.reloadRows(at: [IndexPath(row: visibleRow, section: 0)], with: .none)
        api.vote(wishId: wish.id, vote: next) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, !self.api.isClosed else { return }
                self.voteBusyWishIds.remove(wish.id)
                guard let row = self.wishes.firstIndex(where: { $0.id == wish.id }) else { return }
                switch result {
                case .success(let response):
                    self.wishes[row].upCount = response.up ?? self.wishes[row].upCount
                    self.wishes[row].downCount = response.down ?? self.wishes[row].downCount
                    if let myVote = response.myVote {
                        self.wishes[row].myVote = (myVote == 1 || myVote == -1) ? myVote : nil
                    } else {
                        self.wishes[row].myVote = nil
                    }
                case .failure(let error):
                    self.wishes[row].myVote = prevVote
                    self.wishes[row].upCount = prevUp
                    self.wishes[row].downCount = prevDown
                    switch error {
                    case _ where error.isDisabled:
                        BearyToast.show(in: self.view, message: NSLocalizedString("common.feature_maintenance", comment: ""))
                    case .rateLimited:
                        BearyToast.show(in: self.view, message: NSLocalizedString("repeated.too_frequent_retry_later", comment: ""))
                    case .wishClosed:
                        BearyToast.show(in: self.view, message: NSLocalizedString("wishwall.toast_wish_closed", comment: ""))
                        // 愿望已完成：重拉一次，卡片翻成已完成态（网页版只 toast，本处多做一步）。
                        self.loadWishes()
                    default:
                        BearyToast.show(in: self.view, message: NSLocalizedString("wishwall.toast_vote_failed", comment: ""))
                    }
                }
                guard let visibleRow = self.visibleWishes.firstIndex(where: { $0.id == wish.id }) else { return }
                self.tableView.reloadRows(at: [IndexPath(row: visibleRow, section: 0)], with: .none)
            }
        }
    }

    /// 乐观改数（网页版 applyVoteState 同款）：先撤旧票、再计新票。
    private func applyVoteState(row: Int, next: Int) {
        let prev = wishes[row].myVote ?? 0
        if prev == 1 { wishes[row].upCount = max(0, wishes[row].upCount - 1) }
        if prev == -1 { wishes[row].downCount = max(0, wishes[row].downCount - 1) }
        if next == 1 { wishes[row].upCount = max(0, wishes[row].upCount).saturatingAdd(1) }
        if next == -1 { wishes[row].downCount = max(0, wishes[row].downCount).saturatingAdd(1) }
        wishes[row].myVote = next == 0 ? nil : next
    }

    // MARK: - 举报／拉黑（UGC 治理，2026-12-20）

    /// ••• 菜单：举报这条愿望／拉黑作者（底 sheet 分组行，日记菜单同款）。
    private func presentWishMenu(for wish: BearyWish) {
        let report = BearyConfirmSheet.Action(
            title: NSLocalizedString("wishwall.report", comment: ""),
            style: .default,
            handler: { [weak self] in self?.presentReportReasons(for: wish) },
            iconName: "icon_flag"
        )
        let block = BearyConfirmSheet.Action(
            title: NSLocalizedString("wishwall.block_author", comment: ""),
            style: .destructive,
            handler: { [weak self] in self?.confirmBlockAuthor(of: wish) },
            iconName: "icon_ban"
        )
        let cancel = BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel)
        BearyConfirmSheet.showGrouped(
            from: self,
            title: NSLocalizedString("detail.more_actions", comment: ""),
            message: nil,
            groups: [[report, block], [cancel]]
        )
    }

    /// 举报理由沿用客户端四个枚举码，服务端映射待核。
    private func presentReportReasons(for wish: BearyWish) {
        let reasons: [(key: String, code: String)] = [
            ("wishwall.report_reason_violation", "violation"),
            ("wishwall.report_reason_spam", "spam"),
            ("wishwall.report_reason_harassment", "harassment"),
            ("wishwall.report_reason_other", "other"),
        ]
        var actions = reasons.map { reason in
            BearyConfirmSheet.Action(
                title: NSLocalizedString(reason.key, comment: ""),
                style: .default,
                handler: { [weak self] in self?.report(wish: wish, reason: reason.code) }
            )
        }
        actions.append(BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("wishwall.report", comment: ""),
            message: NSLocalizedString("wishwall.report_reason_message", comment: ""),
            actions: actions
        )
    }

    /// 举报成功才本地隐藏（失败保留可见、可重试，不假装已举报）。
    private func report(wish: BearyWish, reason: String) {
        guard currentRow(for: wish) != nil, !wish.isMine,
              reporting.insert(wish.id).inserted else { return }
        api.reportWish(wishId: wish.id, reason: reason) { [weak self] result in
            guard let self, !self.api.isClosed, self.reporting.remove(wish.id) != nil,
                  self.api.isCurrentDevice else { return }
            switch result {
            case .success:
                self.reconcileModeration()
                BearyToast.show(in: self.view, message: NSLocalizedString("wishwall.toast_reported", comment: ""))
            case .failure(let error):
                if case .rateLimited = error {
                    BearyToast.show(in: self.view, message: NSLocalizedString("repeated.too_frequent_retry_later", comment: ""))
                } else if case .cannotReportOwn = error {
                    BearyToast.show(in: self.view, message: NSLocalizedString("wishwall.toast_own_wish", comment: ""))
                } else {
                    BearyToast.show(in: self.view, message: NSLocalizedString("wishwall.toast_report_failed", comment: ""))
                }
            }
        }
    }

    private func confirmBlockAuthor(of wish: BearyWish) {
        let block = BearyConfirmSheet.Action(
            title: NSLocalizedString("wishwall.block_author", comment: ""),
            style: .destructive,
            handler: { [weak self] in self?.blockAuthor(of: wish) }
        )
        let cancel = BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel)
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("wishwall.block_author", comment: ""),
            message: NSLocalizedString("wishwall.block_confirm_message", comment: ""),
            actions: [block, cancel]
        )
    }

    private func blockAuthor(of wish: BearyWish) {
        guard currentRow(for: wish) != nil, !wish.isMine else { return }
        // 缺失或无效的 author_key 无法核对目标。旧部署兼容性待核，不猜测、不发送。
        guard let target = BearyWishBlockTarget(wish) else {
            BearyToast.show(in: view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            return
        }
        blocking[wish.id] = target
        refreshModeration()
        api.blockAuthor(target) { [weak self] result in
            guard let self, !self.api.isClosed, self.blocking.removeValue(forKey: wish.id) === target else { return }
            guard self.api.isCurrentDevice else {
                self.refreshModeration()
                return
            }
            let message: String
            switch result {
            case .success:
                self.reconcileModeration()
                message = NSLocalizedString("wishwall.toast_blocked", comment: "")
            case .failure(.rateLimited):
                message = NSLocalizedString("repeated.too_frequent_retry_later", comment: "")
            default:
                message = NSLocalizedString("common.operation_failed_retry", comment: "")
            }
            if case .failure = result { self.refreshModeration() }
            BearyToast.show(in: self.view, message: message)
        }
    }

    private func reconcileModeration() {
        guard !api.isClosed, api.isCurrentDevice else { return }
        let revision = BearyWishWallModeration.revision
        guard appliedRevision != revision else { return }
        appliedRevision = revision
        guard !wishes.isEmpty else { return }
        let filtered = BearyWishWallModeration.visibleWishes(in: wishes)
        guard filtered.count != wishes.count else { return }
        wishes = filtered
        refreshModeration()
    }

    // 菜单、确认按钮和旧 cell 闭包可能持有旧行。操作前核对当前设备和可见目标。
    private func currentRow(for wish: BearyWish) -> Int? {
        guard !api.isClosed, api.isCurrentDevice else { return nil }
        reconcileModeration()
        return visibleWishes.firstIndex { $0.id == wish.id && $0.authorKey == wish.authorKey }
    }

    private func refreshModeration() {
        if !visibleWishes.isEmpty { loadFailed = false }
        refreshEmptyState()
        tableView.reloadData()
        tableView.layoutIfNeeded()
        updatePreferredContentSize()
    }

    /// 停靠键盘顶升：只改滚动区底边距（BearySheetKeyboardAvoidance 口径），
    /// 表单被键盘盖住时把表滚上去，让发布钮露出来。overlap 是 view 底到
    /// 键盘顶的全量（含安全区那截，contentInset 口径），与回调回传的 lift
    ///（只算安全区上方遮挡、贴底钮用）不是一回事，故此处按键盘顶边自算。
    private func adjustForKeyboard(_ keyboardTop: CGFloat?) {
        let overlap: CGFloat
        if let keyboardTop {
            overlap = max(0, view.bounds.height - keyboardTop)
        } else {
            overlap = 0
        }
        tableView.contentInset.bottom = overlap
        tableView.scrollIndicatorInsets.bottom = overlap
        guard overlap > 0, isFormOpen else { return }
        // 表单在表头内：换算到表内容坐标，把整块表单滚进键盘上方可见区。
        let formRect = formView.convert(formView.bounds, to: headerView)
        tableView.scrollRectToVisible(
            formRect.insetBy(dx: 0, dy: -BearySpace.sm),
            animated: BearyMotion.animated(true)
        )
    }
}

// MARK: - UITableViewDataSource / UITableViewDelegate

extension BearyWishWallViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        visibleWishes.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "BearyWishWallCell", for: indexPath) as? BearyWishWallCell else {
            return UITableViewCell()
        }
        let wish = visibleWishes[indexPath.row]
        cell.configure(
            with: wish,
            isExpanded: expandedWishIds.contains(wish.id),
            isVoteBusy: voteBusyWishIds.contains(wish.id),
            tableWidth: tableView.bounds.width
        )
        cell.onMore = { [weak self] in
            guard let self, self.currentRow(for: wish) != nil else { return }
            self.presentWishMenu(for: wish)
        }
        cell.onVote = { [weak self] target in
            guard let self else { return }
            self.vote(wish: wish, target: target)
        }
        cell.onToggleExpand = { [weak self] in
            guard let self, let row = self.currentRow(for: wish) else { return }
            if self.expandedWishIds.contains(wish.id) {
                self.expandedWishIds.remove(wish.id)
            } else {
                self.expandedWishIds.insert(wish.id)
            }
            self.tableView.reloadRows(at: [IndexPath(row: row, section: 0)], with: .none)
            self.tableView.layoutIfNeeded()
            self.updatePreferredContentSize()
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }
}
