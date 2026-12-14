import UIKit

// O-2 拆分：数据状态分项页（private 放宽）（自 BearySettingsViewController.swift 纯搬移，零行为变化）


/// 设置页存储与数据组“同步状态”行点开的分项页（与法律文字页同款全屏子页）：
/// 只列范围、不暗示全设备一致——
///   - 日记与回收站：组合状态（日记腿与回收站腿共同决定）＋上次同步时间
///     （两腿状态文件都 complete 时较晚的 updatedAt，任一腿 partial/缺失
///     即无确认过的整合同步时间，只显状态文案）；
///   - 草稿：登录时随账号同步，未登录仅保存在本设备；
///   - 同步失败：只在组合状态为失败时出现，列失败腿（日记/回收站）＋
///     “重新同步”钮（走现有 kickForCurrentUser 重试入口）。
/// 页脚一句定范围：“已同步”指日记与回收站已在所列时间同步完成，
/// 不包括草稿。
final class BearyDataStatusViewController: UIViewController {
    private let closeButton = BearyGlassButton.navCircle(type: .system)
    private let titleLabel = UILabel()
    private let scrollView = UIScrollView()
    private let retryButton = BearyHit44Button(type: .system)
    private var topBarColumnWidth: NSLayoutConstraint?
    private var contentColumnWidth: NSLayoutConstraint?
    private let subpageLayoutGuard = BearySubpageLayoutGuard()
    private var topBarView: UIView?
    /// 日记行说明文案（上次同步时间后台读到后补进本行，不重建页面）。
    private var diaryDetailLabel: UILabel?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: .bearySyncStateDidChange, object: nil
        )
        // 游客轮次只发组合态发布广播（见同步页同款注），靠它刷新本页。
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: .bearySyncStateDidPublish, object: nil
        )

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setTitle(nil, for: .normal)
        closeButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.textAlignment = .center
        titleLabel.text = NSLocalizedString("settings.sync_status.title", comment: "")

        let topBar = UIView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(closeButton)
        topBar.addSubview(titleLabel)

        let sync = BearyEntrySync.shared
        let state = sync.displaySyncState
        let stateText = state.displayText
        let failedLegs = sync.displayFailedLegTitles
        var rows: [UIView] = []
        // 日记与回收站：状态文案先显，上次同步时间后台读到后再补进本行
        // （两腿状态文件不在主线程读盘；无确认过的整合同步时间时只显状态，
        // 与旧口径一致）。
        let diaryRow = BearySettingsUI.makeStatusRow(title: NSLocalizedString("settings.data_status.diary_trash", comment: ""), detail: stateText, lines: 0, lineBreakMode: .byTruncatingTail)
        diaryDetailLabel = diaryRow.detailLabel
        rows.append(diaryRow.row)
        // 留话：未同步条数（localOnly 行；含已撤回未同步行，撤回本身也未同步）。
        // 0 条即全部已同步；有未同步时提醒换设备前先打开个人页同步——留话
        // 同步只在个人页语料加载完成时触发，不走本页「重新同步」的日记/
        // 回收站入口（kickForCurrentUser 不推留话）。
        let pastSelfUnsynced: Int = {
            guard let userId = SessionManager.shared.currentUser?.id else { return 0 }
            return PastSelfStore(userId: userId).unsyncedCount
        }()
        let pastSelfDetail = pastSelfUnsynced == 0
            ? NSLocalizedString("settings.data_status.notes_all_synced", comment: "")
            : String(format: NSLocalizedString("settings.data_status.notes_unsynced", comment: ""), pastSelfUnsynced)
        rows.append(BearySettingsUI.makeStatusRow(title: NSLocalizedString("settings.data_status.notes", comment: ""), detail: pastSelfDetail, lines: 0, lineBreakMode: .byTruncatingTail).row)
        // 草稿同步已在跑（BearyDraftSync 按账号同步）：登录显随账号
        // 同步，游客无账号才显仅保存在本设备，不再一律写死旧文案。
        let draftDetail = SessionManager.shared.currentUser != nil
            ? NSLocalizedString("settings.data_status.draft_account_sync", comment: "")
            : NSLocalizedString("settings.data_status.draft_local_only", comment: "")
        rows.append(BearySettingsUI.makeStatusRow(title: NSLocalizedString("settings.data_status.drafts", comment: ""), detail: draftDetail, lines: 0, lineBreakMode: .byTruncatingTail).row)
        // 失败行只在组合状态为失败时出现（失败腿标题与状态同批更新，
        // 状态非失败时不认残留标题，避免切号后的旧失败腿误显）。
        let isFailed = state == .failed && !failedLegs.isEmpty
        if isFailed {
            rows.append(BearySettingsUI.makeStatusRow(title: NSLocalizedString("settings.data_status.sync_failed", comment: ""), detail: String(format: NSLocalizedString("settings.data_status.sync_failed_detail", comment: ""), failedLegs.joined(separator: "、")), lines: 0, lineBreakMode: .byTruncatingTail).row)
        }

        let cardStack = UIStackView(arrangedSubviews: rows)
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.spacing = BearySpace.md
        cardStack.isLayoutMarginsRelativeArrangement = true
        cardStack.layoutMargins = UIEdgeInsets(top: BearySpace.lg, left: BearySpace.lg, bottom: BearySpace.lg, right: BearySpace.lg)
        let card = BearySettingsUI.makeCardView()
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])

        let footnoteLabel = UILabel()
        footnoteLabel.translatesAutoresizingMaskIntoConstraints = false
        footnoteLabel.font = BearyDynamicType.captionFont()
        footnoteLabel.adjustsFontForContentSizeCategory = true
        footnoteLabel.textColor = BearyColors.gray
        footnoteLabel.numberOfLines = 0
        footnoteLabel.text = NSLocalizedString("settings.data_status.footnote", comment: "")

        let contentStack = UIStackView(arrangedSubviews: [card, footnoteLabel])
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.md
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.layoutMargins = UIEdgeInsets(top: BearySpace.lg, left: 0, bottom: BearySpace.lg, right: 0)
        if isFailed {
            retryButton.translatesAutoresizingMaskIntoConstraints = false
            retryButton.setTitle(NSLocalizedString("settings.data_status.resync", comment: ""), for: .normal)
            retryButton.setTitleColor(BearyColors.ink, for: .normal)
            retryButton.titleLabel?.font = BearyDynamicType.smallActionFont()
            retryButton.titleLabel?.adjustsFontForContentSizeCategory = true
            retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
            retryButton.bearyAddPressFeedback()
            contentStack.addArrangedSubview(retryButton)
        }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)
        view.addSubview(topBar)
        view.addSubview(scrollView)
        topBarView = topBar
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            closeButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 0),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            titleLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            closeButton.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: 0),
            closeButton.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: 0),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: 6),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: -6),
            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scrollView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            // 2026-12-14 键盘批：内容钉 contentLayoutGuide、宽走
            // frameLayoutGuide，等价收口、数值不变。
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
        ] + BearySubpageTopBarHeight.constraints(for: topBar, titleLabel: titleLabel))
        topBarColumnWidth = topBar.widthAnchor.constraint(equalToConstant: 0)
        topBarColumnWidth?.isActive = true
        contentColumnWidth = scrollView.widthAnchor.constraint(equalToConstant: 0)
        contentColumnWidth?.isActive = true
        updateSubpageColumnWidths()
        // 上次同步时间后台读：读到且两腿都 complete 时补进日记行，否则只显状态。
        BearyEntrySync.shared.lastCombinedSyncDate { [weak self] lastSync in
            guard let self = self, let lastSync = lastSync else { return }
            guard let label = self.diaryDetailLabel else { return }
            label.text = String(format: NSLocalizedString("settings.data_status.diary_last_sync", comment: ""), stateText, BearyText.monthDayHourMinuteFormatter.string(from: lastSync))
        }
    }

    // 分项行走 BearySettingsUI.makeStatusRow（审查批3 G组 96）。

    @objc private func closeTapped() {
        dismiss(animated: BearyMotion.animated(true))
    }

    /// 重试走现有同步重跑入口（失败后 synced 标志未置，kick 会重跑；
    /// 已同步/在途时 kick 内部去重不重复跑）。点按即关页回设置页，
    /// 行尾状态随广播自动更新。
    @objc private func retryTapped() {
        // 同步中连点不重复报“正在重新同步”；留在本页看状态变迁，
        // toast 不随关页消失。
        guard BearyEntrySync.shared.displaySyncState != .syncing else { return }
        BearyEntrySync.shared.kickForCurrentUser()
        retryButton.isEnabled = false
        retryButton.alpha = BearyButton.disabledAlpha
        BearyToast.show(in: view, message: NSLocalizedString("settings.data_status.resyncing", comment: ""))
    }

    @objc private func syncStateChanged() {
        // 状态变迁即原地刷新日记行文案与重试钮可用态，不整页重建。
        let state = BearyEntrySync.shared.displaySyncState
        diaryDetailLabel?.text = state.displayText
        retryButton.isEnabled = state != .syncing
        retryButton.alpha = state != .syncing ? 1 : BearyButton.disabledAlpha
        if state != .syncing {
            BearyEntrySync.shared.lastCombinedSyncDate { [weak self] lastSync in
                guard let self = self, let lastSync = lastSync else { return }
                guard BearyEntrySync.shared.displaySyncState == state else { return }
                self.diaryDetailLabel?.text = String(format: NSLocalizedString("settings.data_status.diary_last_sync", comment: ""), state.displayText, BearyText.monthDayHourMinuteFormatter.string(from: lastSync))
            }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateSubpageColumnWidths()
        subpageLayoutGuard.applyIfNeeded(page: "数据状态", view: view, topView: topBarView, contentViews: [scrollView], presentation: "fullScreen+fadeRise")
    }

    private func updateSubpageColumnWidths() {
        let w = view.bounds.width
        guard w > 0 else { return }
        let target = BearySettingsUI.columnWidth(forViewWidth: w)
        if topBarColumnWidth?.constant != target {
            topBarColumnWidth?.constant = target
        }
        if contentColumnWidth?.constant != target {
            contentColumnWidth?.constant = target
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        subpageLayoutGuard.applyAfterAppearance(page: "数据状态", view: view, topView: topBarView, contentViews: [scrollView], presentation: "fullScreen+fadeRise")
    }
}
