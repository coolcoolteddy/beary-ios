import ImageIO
import Network
import UIKit


// ===== 暗格页（2026-12-09 暗格；2026-12-13 Li 定入口挪位＋精简）=====
// 卡片／详情页 ⋯ 菜单「移入暗格／移出暗格」开的一页，选项行按当前
// 状态给：未进暗格首屏直接给同步范围两行（移入暗格并同步／移入暗格
// 且只留在这台手机），不再先点一行再弹一层；已在暗格给「移出暗格」
// 与改同步范围（改为只留在
// 这台手机／关闭只留在这台手机恢复同步）；存量未进暗格但已只留本机
// 的篇（旧编辑页开关留下的）另给关闭只留本机的路，不困死。编辑页
// 不再有只留本机开关。放进暗格＝从时间线拿走＋Face ID 才能打开；
// 「只留在这台手机」打开后这篇不上云，与暗格可叠加，数据层口径不变。
// 已归档日记留在云上，只改名叫暗格。
// 选项即时生效：放进暗格本地落盘＋bump updatedAt 随同步路传播，
// 服务端 archive/unarchive 降为可选镜像、不决定成败回滚；只留本机
// 打开时先把服务端媒体副本搬到本地，再对每条已生效同步路删已有
// 副本（见 setDeviceOnly 与 BearyDeviceOnlyRemotePurge），删不掉的
// 路在页内明说并给重试。
// 容器（详情页）接 onChanged：更新本页 entry、刷新时间线；移入暗格后容器关详情。
// 呈现走 BearySystemSheet（快照列表同款底 sheet）；部署目标 iOS 15.0、
// Swift 5.0——只用闭包回调，不用 async/await。

/// 暗格页度量（裸数值一律收这里，不散落各处）。
private enum BearyDiaryVaultSheetMetrics {
    static let rowMinHeight = BearySheetChrome.listRowMinHeight
}

final class BearyDiaryVaultSheetViewController: UIViewController {

    /// 变化后通知容器（详情页接：更新本页 entry、刷新时间线、放进暗格后关详情）。
    var onChanged: ((Entry) -> Void)?

    private var entry: Entry
    private var archiveBusy = false
    private var deviceOnlyBusy = false

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let subtitleLabel = UILabel()
    private let cardView = BearySettingsUI.makeCardView()
    private let cardStack = UIStackView()
    /// 当前选项行对应的动作（按钮 tag 即下标，refreshActionRows 重排）。
    private var currentActions: [VaultAction] = []

    private enum VaultAction {
        case moveInSync
        case moveInDeviceOnly
        case moveOut
        case turnDeviceOnlyOn
        case turnDeviceOnlyOff
    }
    private let noteLabel = UILabel()
    private let warningLabel = UILabel()
    private let pendingLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private var sheetHeightCache = BearySystemSheet.HeightCache()

    init(entry: Entry) {
        self.entry = entry
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 微明度分组只换色（2026-12-14 首期）：白/亮卡，行结构不动；
        // 弹窗灰底在 viewWillAppear 设（present 后写 surface3 会覆盖）。
        cardView.backgroundColor = BearyColors.sheetCard
        cardView.layer.cornerRadius = BearyCorners.groupedCard
        buildViews()
        buildConstraints()
        refreshWarningVisibility()
        // 已是只留本机：打开页面即对各已生效路删一次远端副本——
        // 覆盖 pending 重试，也覆盖存量只留本机篇（本修复前打开的，
        // 从没删过远端副本、无 pending 记录）与落盘后崩溃的窗口。
        if entry.isDeviceOnly, let entryId = entry.id {
            let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
            if let stored = BearyEntrySyncStore.readCommittedEntry(accountId: accountId, candidate: entry),
               stored.isDeviceOnly, BearyDeviceOnlyConverter.hasPendingServerMedia(stored) {
                BearyDeviceOnlyMediaBackfill.mark(entryId: entryId, accountId: accountId)
            }
            purgeRemoteCopies(entryId: entryId, accountId: accountId, toastOnFailure: false)
            BearyDeviceOnlyMediaBackfill.retryPending(accountId: accountId, force: true)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        view.backgroundColor = BearyColors.groupedSheetBackground
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            sheetHeightCache.invalidate()
        }
    }

    // MARK: - 视图搭建

    private func buildViews() {
        scrollView.delaysContentTouches = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.md
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        // 去大标题：只留副标题小灰字，标题语义进副标题读屏（refresh 同步）。
        subtitleLabel.text = NSLocalizedString("vault.sheet.subtitle", comment: "")
        subtitleLabel.accessibilityTraits.insert(.header)
        subtitleLabel.font = BearyDynamicType.secondaryFont()
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = BearyColors.gray

        cardStack.axis = .vertical
        cardStack.spacing = BearySpace.md
        cardStack.translatesAutoresizingMaskIntoConstraints = false

        refreshActionRows()

        noteLabel.text = NSLocalizedString("vault.note", comment: "")
        noteLabel.font = BearyDynamicType.secondaryFont()
        noteLabel.adjustsFontForContentSizeCategory = true
        noteLabel.textColor = BearyColors.gray
        noteLabel.numberOfLines = 0

        warningLabel.text = NSLocalizedString("vault.device_only.warning", comment: "")
        warningLabel.font = BearyDynamicType.secondaryFont()
        warningLabel.adjustsFontForContentSizeCategory = true
        warningLabel.textColor = BearyColors.gray
        warningLabel.numberOfLines = 0

        pendingLabel.font = BearyDynamicType.secondaryFont()
        pendingLabel.adjustsFontForContentSizeCategory = true
        pendingLabel.textColor = BearyColors.gray
        pendingLabel.numberOfLines = 0

        retryButton.setTitle(NSLocalizedString("vault.device_only.remote_purge_retry", comment: ""), for: .normal)
        retryButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        retryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        retryButton.setTitleColor(BearyColors.ink, for: .normal)
        retryButton.contentHorizontalAlignment = .leading
        retryButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.md, left: 0, bottom: BearySpace.md, right: 0)
        retryButton.addTarget(self, action: #selector(retryRemotePurgeTapped), for: .touchUpInside)
        retryButton.bearyApplyUnifiedButtonRules(minimumHeight: BearySheetChrome.listRowMinHeight)

        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)
        contentStack.addArrangedSubview(subtitleLabel)
        contentStack.addArrangedSubview(cardView)
        contentStack.addArrangedSubview(noteLabel)
        contentStack.addArrangedSubview(warningLabel)
        contentStack.addArrangedSubview(pendingLabel)
        contentStack.addArrangedSubview(retryButton)
        cardView.addSubview(cardStack)
    }

    private func buildConstraints() {
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: BearySheetChrome.titleTopInset),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -BearySpace.sm),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -BearySpace.lg * 2),
            cardStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: BearySpace.lg),
            cardStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -BearySpace.lg),
            cardStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: BearySpace.lg),
            cardStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -BearySpace.lg),
        ])
        contentStack.setCustomSpacing(BearySpace.md, after: subtitleLabel)
    }

    /// 选项行按当前状态重排（2026-12-13 精简）：未进暗格首屏直接给
    /// 同步范围两行；已在暗格给改同步范围＋移出；存量未进
    /// 暗格但已只留本机的篇另给关闭只留本机。忙碌（转换／落盘在途）
    /// 时整组禁用，防重复点按把状态拨叉。
    private func refreshActionRows() {
        subtitleLabel.accessibilityLabel = NSLocalizedString(entry.isArchived ? "vault.sheet.title" : "diary.archive", comment: "") + "。" + NSLocalizedString("vault.sheet.subtitle", comment: "")
        for view in cardStack.arrangedSubviews {
            cardStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        var rows: [(title: String, desc: String?, action: VaultAction)] = []
        if entry.isArchived {
            if entry.isDeviceOnly {
                rows.append((NSLocalizedString("vault.device_only.turn_off", comment: ""),
                             NSLocalizedString("vault.device_only.off.message", comment: ""),
                             .turnDeviceOnlyOff))
            } else {
                rows.append((NSLocalizedString("vault.device_only.turn_on", comment: ""),
                             NSLocalizedString("vault.device_only.desc", comment: ""),
                             .turnDeviceOnlyOn))
            }
            rows.append((NSLocalizedString("vault.move_out", comment: ""), nil, .moveOut))
        } else {
            rows.append((NSLocalizedString("vault.move_in.sync", comment: ""),
                         String(format: NSLocalizedString("vault.move_in.desc", comment: ""), BearyAppLockSettings.biometryName),
                         .moveInSync))
            rows.append((NSLocalizedString("vault.move_in.device_only", comment: ""),
                         NSLocalizedString("vault.device_only.desc", comment: ""),
                         .moveInDeviceOnly))
            if entry.isDeviceOnly {
                rows.append((NSLocalizedString("vault.device_only.turn_off", comment: ""),
                             NSLocalizedString("vault.device_only.off.message", comment: ""),
                             .turnDeviceOnlyOff))
            }
        }
        currentActions = rows.map { $0.action }
        let busy = archiveBusy || deviceOnlyBusy
        let detailed = rows.contains { !($0.desc ?? "").isEmpty }
        let floor = detailed ? BearySheetChrome.listRowTwoLineMinHeight : BearyDiaryVaultSheetMetrics.rowMinHeight
        for (index, row) in rows.enumerated() {
            let item = makeActionRow(title: row.title, desc: row.desc, index: index, isEnabled: !busy)
            let sibling = cardStack.arrangedSubviews.first
            cardStack.addArrangedSubview(item)
            item.heightAnchor.constraint(greaterThanOrEqualToConstant: floor).isActive = true
            if let sibling {
                let equal = item.heightAnchor.constraint(equalTo: sibling.heightAnchor)
                equal.priority = UILayoutPriority(rawValue: 990)
                equal.isActive = true
            }
        }
        sheetHeightCache.invalidate()
    }

    /// 选项行：标题＋说明左对齐，整行可点（44pt 命中目标之上）。
    private func makeActionRow(title: String, desc: String?, index: Int, isEnabled: Bool) -> UIView {
        let button = UIButton(type: .system)
        button.tag = index
        button.isEnabled = isEnabled
        button.accessibilityLabel = title
        button.accessibilityHint = desc
        button.addTarget(self, action: #selector(actionRowTapped(_:)), for: .touchUpInside)
        button.bearyAddPressFeedback()
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = BearyDynamicType.diaryBodyFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = isEnabled ? BearyColors.ink : BearyColors.gray
        titleLabel.numberOfLines = 0
        titleLabel.isAccessibilityElement = false
        let textStack = UIStackView(arrangedSubviews: [titleLabel])
        textStack.axis = .vertical
        textStack.spacing = BearySpace.xs
        textStack.isUserInteractionEnabled = false
        textStack.translatesAutoresizingMaskIntoConstraints = false
        if let desc = desc {
            let descLabel = UILabel()
            descLabel.text = desc
            descLabel.font = BearyDynamicType.secondaryFont()
            descLabel.adjustsFontForContentSizeCategory = true
            descLabel.textColor = BearyColors.gray
            descLabel.numberOfLines = 0
            descLabel.isAccessibilityElement = false
            textStack.addArrangedSubview(descLabel)
        }
        button.addSubview(textStack)
        NSLayoutConstraint.activate([
            textStack.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            textStack.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: button.topAnchor, constant: BearySpace.sm),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor, constant: -BearySpace.sm),
            textStack.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        ])
        return button
    }

    @objc private func actionRowTapped(_ sender: UIButton) {
        guard currentActions.indices.contains(sender.tag) else { return }
        switch currentActions[sender.tag] {
        case .moveInSync:
            moveIn(deviceOnly: false)
        case .moveInDeviceOnly:
            moveIn(deviceOnly: true)
        case .moveOut:
            setArchived(false)
        case .turnDeviceOnlyOn:
            setDeviceOnly(true)
        case .turnDeviceOnlyOff:
            setDeviceOnly(false)
        }
    }

    /// 移入暗格选同步范围（2026-12-13 Li 定，精简后页内直选）：顺序
    /// 先定同步范围、再移入——详情页容器在移入后关详情（本 sheet
    /// 随之收掉），只留本机的媒体转换若排在移入之后会被关页截断；
    /// 存量已只留本机却选并同步的，先走关闭确认再移入，取消确认
    /// 则不移入（不静默恢复同步）。
    private func moveIn(deviceOnly: Bool) {
        if deviceOnly {
            if entry.isDeviceOnly {
                setArchived(true)
            } else {
                setDeviceOnly(true) { [weak self] in self?.setArchived(true) }
            }
        } else if entry.isDeviceOnly {
            setDeviceOnly(false) { [weak self] in self?.setArchived(true) }
        } else {
            setArchived(true)
        }
    }

    // MARK: - 内容高（底 sheet detent 用）

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高（快照列表同款口径）；
    /// 宽／底安全区／警告显隐变了才重算，其余布局轮次直接复用上次量到的高。
    private func updatePreferredContentSize() {
        // 带缓存分段量高收一处：三键宽／警告与待处理显隐／底
        // 安全区不变不重跑 fitting。底空白统一 24：底距 sm 8＋
        // 有效安全区 16（原 lg 16＋16＝32）。
        BearySystemSheet.applyCachedFittingContentSize(
            for: self,
            cache: sheetHeightCache,
            contentKey: CGFloat((warningLabel.isHidden ? 2 : 0) + (pendingLabel.isHidden ? 1 : 0)),
            segments: [BearySystemSheet.FittingSegment(contentStack, widthInset: BearySpace.lg * 2)],
            bottomPadding: BearySheetChrome.titleTopInset + BearySpace.sm
        )
    }

    // MARK: - 暗格／只留本机

    /// 移入／移出暗格：本地落盘＋bump updatedAt 即终态，随同步路
    /// （iCloud／WebDAV／局域网）传播——同步推阶段只认 updatedAt
    /// 变大才推，不 bump 暗格标记可能永远推不出去（上锁同款口径，
    /// 见 BearyDiaryLock.setLocked）。服务端 archive/unarchive 降为
    /// 可选镜像：成功只对齐 archivedAt，失败不回滚、不 toast
    ///（本地优先下篇可能根本不在服务端，接口失败不该把暗格弹回去）。
    private func setArchived(_ target: Bool) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        _ = entryId
        guard !archiveBusy else { return }
        archiveBusy = true
        refreshActionRows()
        let previous = entry
        entry.archived = target ? 1 : 0
        entry.archivedAt = target ? Date.nowMs : nil
        entry.updatedAt = Date.nowMs
        persistLocally { [weak self] success in
            guard let self else { return }
            guard success else {
                self.privacyWriteFailed(previous: previous)
                return
            }
            self.archiveBusy = false
            self.onChanged?(self.entry)
            self.refreshActionRows()
            BearyEntrySync.shared.kickForCurrentUser(force: true)
        }
        // 本地先行（批2 D）：暗格只落本地桶 + kick 同步路对账，
        // 不再镜像 archive/unarchive 到 Beary 服务器。
    }

    /// 只留在这台手机：打开时先把服务端媒体副本搬到本地（字节进内容缓存、
    /// 引用改成本地哈希 key）再调删除接口；本地重指做不到时只设标记、不删
    ///（删了就看不了图）。关闭时只改标记（服务端副本不恢复，见 SUMMARY 缺口）。
    /// 验收（2026-12-11 13:54）：转换后的篇看图读本地、不等服务器下载。
    /// completion 只在目标态真正落定后调（移入暗格选同步范围时排在
    /// 移入之前用）；忙碌／取消确认不调，调用方不得据此继续移入。
    private func setDeviceOnly(_ target: Bool, completion: (() -> Void)? = nil) {
        // 转换在途（busy）时不接受关闭确认：确认落盘会被转换收尾覆盖，
        // 界面态与真实态分叉。
        guard !deviceOnlyBusy else { return }
        guard entry.id?.isEmpty == false else { return }
        if target {
            convertToDeviceOnly(completion: completion)
            return
        }
        // 关闭即恢复同步，隐私后果与打开不对称：先确认，取消/划掉不动。
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("vault.device_only.off.title", comment: ""),
            message: NSLocalizedString("vault.device_only.off.message", comment: ""),
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("vault.device_only.off.confirm", comment: ""), style: .default, handler: { [weak self] in
                    guard let self = self else { return }
                    guard !self.deviceOnlyBusy else { return }
                    let previous = self.entry
                    self.deviceOnlyBusy = true
                    self.refreshActionRows()
                    self.entry.deviceOnly = false
                    self.entry.updatedAt = Date.nowMs
                    // 关闭即取消待删并重新同步：旧 pending 不能把重新上传的
                    // 副本删掉，bump updatedAt 让各路重新推这篇。
                    let entryId = self.entry.id
                    let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
                    self.persistLocally { success in
                        guard success else {
                            self.privacyWriteFailed(previous: previous)
                            return
                        }
                        self.deviceOnlyBusy = false
                        if let entryId = entryId {
                            BearyDeviceOnlyRemotePurge.cancel(entryId: entryId, accountId: accountId)
                            BearyDeviceOnlyMediaBackfill.cancel(entryId: entryId, accountId: accountId)
                        }
                        // 只留本机期间日记本指派被拦着没推、水位可能已越过
                        // 它：落盘后（真实态已非只留本机）有关联记录就同值
                        // 重记一笔新时间戳，恢复同步后指派能推上去；落盘前
                        // 重记会被 BookSync 的只留本机过滤再次拦下。
                        if let entryId = entryId {
                            BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
                                let bookState = BearyDiaryBookStore.loadState(accountId: accountId)
                                if bookState.assignmentUpdatedAt[entryId] != nil {
                                    BearyDiaryBookStore.assign(accountId: accountId, entryId: entryId, bookId: bookState.assignments[entryId])
                                }
                            }
                        }
                        self.onChanged?(self.entry)
                        self.refreshWarningVisibility()
                        self.refreshActionRows()
                        BearyEntrySync.shared.kickForCurrentUser(force: true)
                        completion?()
                    }
                }),
                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel, handler: nil)
            ]
        )
    }

    /// 打开只留本机（Li 2026-12-17 定先标记重试）：先标 deviceOnly
    /// ＋待补字节状态并落盘，再逐项下载补字节——下载中途被杀／离线
    /// 失败，标记与待补状态都在，联网／回前台／下次同步自动重试
    /// （见 BearyDeviceOnlyMediaBackfill），不再弹本地字节缺失的死
    /// 胡同提示。已补项引用改哈希落盘，重试只补剩下的服务器 key。
    private func convertToDeviceOnly(completion: (() -> Void)? = nil) {
        guard !deviceOnlyBusy else { return }
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        deviceOnlyBusy = true
        refreshActionRows()
        if !BearyDeviceOnlyConverter.hasPendingServerMedia(entry) {
            finishDeviceOnlyOn(convertedEntry: entry, completion: completion)
            return
        }
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let previous = entry
        entry.deviceOnly = true
        entry.updatedAt = Date.nowMs
        persistLocally { [weak self] success in
            guard let self else { return }
            guard success else {
                self.privacyWriteFailed(previous: previous)
                return
            }
            BearyDeviceOnlyMediaBackfill.mark(entryId: entryId, accountId: accountId)
            // Record the existing cleanup intent now; the read-back/media gate
            // defers all remote work until conversion is complete.
            self.purgeRemoteCopies(entryId: entryId, accountId: accountId, toastOnFailure: false)
            self.onChanged?(self.entry)
            self.refreshWarningVisibility()
            self.convertCommittedMedia(entryId: entryId, accountId: accountId, completion: completion)
        }
    }

    private func convertCommittedMedia(entryId: String, accountId: Int, completion: (() -> Void)?) {
        let snapshot = entry
        BearyDeviceOnlyConverter.convert(entry: snapshot) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self,
                      (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == accountId else { return }
                guard case .success(let outcome) = result else {
                    self.deviceOnlyBusy = false
                    self.refreshActionRows()
                    BearyDeviceOnlyMediaBackfill.recordFailure(entryId: entryId, accountId: accountId)
                    return
                }
                let previous = self.entry
                BearyDeviceOnlyConverter.applyReplacements(outcome.replacements, to: &self.entry)
                self.entry.deviceOnly = true
                self.entry.updatedAt = Date.nowMs
                if !BearyDeviceOnlyConverter.hasPendingServerMedia(self.entry) {
                    self.finishDeviceOnlyOn(convertedEntry: self.entry, previous: previous, completion: {
                        self.deleteCommittedMedia(keys: outcome.keysToDelete, entryId: entryId, accountId: accountId)
                        completion?()
                    })
                } else {
                    // 部分没补上：已补项哈希引用照常落盘，标记不回滚，
                    // 待补状态记失败次数＋退避，轻提示联网后自动补完。
                    BearyDeviceOnlyMediaBackfill.recordFailure(entryId: entryId, accountId: accountId)
                    self.persistLocally { [weak self] success in
                        guard let self else { return }
                        guard success else {
                            self.privacyWriteFailed(previous: previous)
                            return
                        }
                        self.deleteCommittedMedia(keys: outcome.keysToDelete, entryId: entryId, accountId: accountId)
                        // The remaining server media is still needed; do not
                        // dispatch full replica deletion from a partial conversion.
                        self.onChanged?(self.entry)
                        self.refreshWarningVisibility()
                        self.deviceOnlyBusy = false
                        self.refreshActionRows()
                        self.showToast(message: NSLocalizedString("vault.device_only.media_pending", comment: ""))
                        completion?()
                    }
                }
            }
        }
    }

    private func deleteCommittedMedia(keys: [String], entryId: String, accountId: Int) {
        guard !keys.isEmpty, SessionManager.shared.isLoggedIn,
              SessionManager.shared.currentUser?.id == accountId else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard BearyEntrySync.accountMatchesCurrentUser(accountId),
                  BearyPrivateReplicaSafety.localStatus(entryId: entryId, accountId: accountId) == .ready else { return }
            BearyAPI.shared.deleteImages(keys: keys, entryId: entryId) { [weak self] deleteResult in
                DispatchQueue.main.async {
                guard let self else { return }
                var skipped = false
                if case .success(let resp) = deleteResult, let skippedKeys = resp.skipped, !skippedKeys.isEmpty {
                    skipped = true
                } else if case .failure = deleteResult {
                    skipped = true
                }
                    if skipped {
                        self.showToast(message: NSLocalizedString("vault.device_only.delete_skipped", comment: ""))
                    }
                }
            }
        }
    }

    /// 打开只留本机收尾（转换成功或无服务端媒体时）：设标记、落盘、通知容器。
    private func finishDeviceOnlyOn(convertedEntry: Entry, previous: Entry? = nil, completion: (() -> Void)? = nil) {
        let rollback = previous ?? entry
        entry = convertedEntry
        entry.deviceOnly = true
        entry.updatedAt = Date.nowMs
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        persistLocally { [weak self] success in
            guard let self, let entryId = self.entry.id else { return }
            guard success else {
                self.privacyWriteFailed(previous: rollback)
                return
            }
            BearyDeviceOnlyMediaBackfill.clear(entryId: entryId, accountId: accountId)
            self.purgeRemoteCopies(entryId: entryId, accountId: accountId, toastOnFailure: true)
            self.onChanged?(self.entry)
            self.refreshWarningVisibility()
            self.deviceOnlyBusy = false
            self.refreshActionRows()
            completion?()
        }
    }

    /// 删各已生效同步路上的已有副本；删不掉的路记 pending、页内
    /// 明说并给重试（见 refreshWarningVisibility）。
    private func purgeRemoteCopies(entryId: String, accountId: Int, toastOnFailure: Bool) {
        BearyDeviceOnlyRemotePurge.purge(
            entryId: entryId, accountId: accountId,
            includeServer: SessionManager.shared.isLoggedIn) { [weak self] remaining in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.refreshWarningVisibility()
                if toastOnFailure, !remaining.isEmpty {
                    self.showToast(message: NSLocalizedString("vault.device_only.remote_purge_failed", comment: ""))
                }
            }
        }
    }

    @objc private func retryRemotePurgeTapped() {
        guard let entryId = entry.id else { return }
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        purgeRemoteCopies(entryId: entryId, accountId: accountId, toastOnFailure: true)
    }

    private func refreshWarningVisibility() {
        BearyMotion.setHidden(!entry.isDeviceOnly, on: warningLabel)
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let pending = entry.id.map {
            BearyDeviceOnlyRemotePurge.pendingRoads(entryId: $0, accountId: accountId)
        } ?? []
        let showPending = entry.isDeviceOnly && !pending.isEmpty
        BearyMotion.setHidden(!showPending, on: pendingLabel)
        BearyMotion.setHidden(!showPending, on: retryButton)
        if showPending {
            let names = pending.map { road -> String in
                switch road {
                case .iCloud: return NSLocalizedString("settings.sync_status.road_icloud", comment: "")
                case .lan: return NSLocalizedString("settings.sync_status.road_lan", comment: "")
                case .server: return NSLocalizedString("vault.device_only.road_server", comment: "")
                }
            }.joined(separator: NSLocalizedString("common.list_separator", comment: ""))
            pendingLabel.text = String(
                format: NSLocalizedString("vault.device_only.remote_copy_pending", comment: ""), names)
        }
    }

    /// 本地落盘：按当前账号（未登录走本地 -1 桶）写日文件；与编辑保存
    /// 的 upsertEdited 不同——后者有登录态守卫，游客写盘会被丢掉。
    private func persistLocally(completion: @escaping (Bool) -> Void) {
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let entryToSave = entry
        BearyEntrySync.shared.runDiaryDiskWriteResult(accountId: accountId, work: {
            // MCP 止血同类：篇只在服务端库、本地无副本时，落盘
            // 副本打 localOrigin＋基线，同步清理保留、暗格列表
            // 读得到；本地已有副本不改标记（正常同步篇不误标）。
            var entryToSave = entryToSave
            if let entryId = entryToSave.id, !entryId.isEmpty,
               let createdAt = entryToSave.createdAt,
               let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entryToSave.tzName),
               BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey)?
                   .first(where: { $0.id == entryId }) == nil,
               !entryToSave.isDeviceOnly {
                entryToSave.localOrigin = true
                if entryToSave.serverBaselineFingerprint == nil {
                    entryToSave.serverBaselineFingerprint =
                        BearyEntrySyncStore.contentFingerprint(entryToSave)
                }
            }
            guard BearyEntrySyncStore.commitPrivacyEntry(accountId: accountId, proposal: entryToSave) else {
                return false
            }
            // 隐私变更即时重算小组件快照（落盘后重算，读到的已是新态）：
            // 移入暗格的今天篇摘要不得残留在主屏／锁屏。
            BearyWidgetSnapshotWriter.refresh()
            // 隐私 a：暗格变更即重排本地通知——刚进暗格的往年篇不得再
            // 触发那年今日通知（排程后状态变化靠此处撤除）。
            BearyLocalNotifications.shared.refreshAll(force: true)
            return true
        }, completion: { result in
            DispatchQueue.main.async {
                completion(result == true && (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == accountId)
            }
        })
    }

    private func privacyWriteFailed(previous: Entry) {
        entry = previous
        archiveBusy = false
        deviceOnlyBusy = false
        refreshWarningVisibility()
        refreshActionRows()
        showToast(message: NSLocalizedString("composer.save_failed_retry", comment: ""))
    }

    private func showToast(message: String) {
        BearyToast.show(in: view, message: message)
    }

    // MARK: - 弹出

    static func show(from presenter: UIViewController, entry: Entry, onChanged: ((Entry) -> Void)?) {
        let sheet = BearyDiaryVaultSheetViewController(entry: entry)
        sheet.onChanged = onChanged
        BearySystemSheet.present(sheet, from: presenter)
    }
}

/// 服务端媒体引用转本地哈希（只留本机转换＋历史迁移共用）：先保证
/// 本地有字节、把引用改成内容哈希 key，再由调用方删服务端副本。
/// 顺序不可换——先删再下，断网就丢图。内联自定义表情 key 不转：
/// 正文 [gif:rand] 记号靠 key 后缀找回，改哈希即断链，表情库
/// 本就是服务端例外（与头像封面同类，待 Li 定）。
struct BearyDeviceOnlyConverter {
    struct Outcome {
        var entry: Entry
        var keysToDelete: [String]
        /// 还没补上字节的服务器 key（引用原样保留在 entry 里待重试）。
        var pendingKeys: [String] = []
        /// 服务器 key → 本地哈希（重试落盘时只把仍指向旧 key 的
        /// 引用换掉，不覆盖下载期间的新编辑）。
        var replacements: [String: String] = [:]
    }

    /// 这篇还有没有待补字节的服务器媒体引用（内联表情不算，
    /// 口径与 convert 一致）。
    static func hasPendingServerMedia(_ entry: Entry) -> Bool {
        let content = entry.content ?? ""
        let title = entry.title ?? ""
        // 服务器 key、或哈希引用但本地字节缺失，都算待补
        // （convert 对两类都会下载补字节）。
        func lacksLocalBytes(_ key: String) -> Bool {
            !key.isEmpty
                && !(BearyCloudKitSync.isContentHash(key)
                     && BearyCloudKitSync.localMediaFileURL(forKey: key) != nil)
        }
        if (entry.images ?? []).contains(where: {
            lacksLocalBytes($0)
                && !BearyGIF.isInlineImageKey($0, content: content, title: title)
        }) { return true }
        if (entry.liveVideos ?? [:]).values.contains(where: lacksLocalBytes) { return true }
        if let key = entry.videoKey, lacksLocalBytes(key) { return true }
        if let key = entry.videoPosterKey, lacksLocalBytes(key) { return true }
        return false
    }

    /// 把 replacements 应用到一篇的媒体引用上：只换当前仍等于旧
    /// key 的引用（下载期间被编辑换掉的引用不动），返回实际换掉
    /// 的旧 key（调用方据此删服务端副本）。
    @discardableResult
    static func applyReplacements(_ replacements: [String: String], to entry: inout Entry) -> [String] {
        var applied: [String] = []
        if let images = entry.images {
            entry.images = images.map { key in
                guard let hash = replacements[key] else { return key }
                if !applied.contains(key) { applied.append(key) }
                return hash
            }
        }
        if let dims = entry.imgDims {
            var newDims: [String: [Int]] = [:]
            for (key, value) in dims { newDims[replacements[key] ?? key] = value }
            entry.imgDims = newDims
        }
        if let live = entry.liveVideos {
            var newLive: [String: String] = [:]
            for (imageKey, liveKey) in live {
                if replacements[liveKey] != nil, !applied.contains(liveKey) { applied.append(liveKey) }
                newLive[replacements[imageKey] ?? imageKey] = replacements[liveKey] ?? liveKey
            }
            entry.liveVideos = newLive.nilIfEmpty
        }
        if let videoKey = entry.videoKey, let hash = replacements[videoKey] {
            entry.videoKey = hash
            entry.videoUrl = nil
            if !applied.contains(videoKey) { applied.append(videoKey) }
        }
        if let posterKey = entry.videoPosterKey, let hash = replacements[posterKey] {
            entry.videoPosterKey = hash
            entry.videoPosterUrl = nil
            if !applied.contains(posterKey) { applied.append(posterKey) }
        }
        return applied
    }

    enum Failure: Error {
        case localBytesUnavailable
    }

    /// 转换：图片/实况/视频逐项取本地字节（缓存命中直接用，否则下载），
    /// 进内容缓存后改引用。逐项独立成败：补上的改哈希引用，补不上的
    /// 原样保留服务器 key 进 pendingKeys 待重试——已补项不因一项失败
    /// 被回滚，重试也不重复下载已补项。
    static func convert(entry: Entry, markDeviceOnly: Bool = true,
                        historical: BearyCloudKitSync.HistoricalMediaScope? = nil,
                        completion: @escaping (Result<Outcome, Failure>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var converted = entry
            var keysToDelete: [String] = []
            var pendingKeys: [String] = []
            var replacements: [String: String] = [:]
            var oldToNewImageKey: [String: String] = [:]
            var newImages: [String] = []
            for key in entry.images ?? [] {
                if BearyGIF.isInlineImageKey(key, content: entry.content ?? "", title: entry.title ?? "") {
                    oldToNewImageKey[key] = key
                    newImages.append(key)
                    continue
                }
                guard let hash = Self.localImageHash(for: key, historical: historical) else {
                    oldToNewImageKey[key] = key
                    newImages.append(key)
                    pendingKeys.append(key)
                    continue
                }
                oldToNewImageKey[key] = hash
                newImages.append(hash)
                if hash != key {
                    keysToDelete.append(key)
                    replacements[key] = hash
                }
            }
            converted.images = newImages
            if let dims = entry.imgDims {
                var newDims: [String: [Int]] = [:]
                for (key, value) in dims { newDims[oldToNewImageKey[key] ?? key] = value }
                converted.imgDims = newDims
            }
            var newLive: [String: String] = [:]
            for (imageKey, liveKey) in entry.liveVideos ?? [:] {
                guard let newImageKey = oldToNewImageKey[imageKey] else { continue }
                guard let liveHash = Self.localLiveHash(for: liveKey, historical: historical) else {
                    newLive[newImageKey] = liveKey
                    pendingKeys.append(liveKey)
                    continue
                }
                newLive[newImageKey] = liveHash
                if liveHash != liveKey {
                    keysToDelete.append(liveKey)
                    replacements[liveKey] = liveHash
                }
            }
            converted.liveVideos = newLive.nilIfEmpty
            if let videoKey = entry.videoKey, !videoKey.isEmpty {
                if let videoHash = Self.localVideoHash(entry: entry, historical: historical) {
                    converted.videoKey = videoHash
                    converted.videoUrl = nil
                    if videoHash != videoKey {
                        keysToDelete.append(videoKey)
                        replacements[videoKey] = videoHash
                    }
                } else {
                    pendingKeys.append(videoKey)
                }
                // 封面与视频本体独立成败，取不到进待补、联网后重试。
                if let posterKey = entry.videoPosterKey, !posterKey.isEmpty {
                    if let posterHash = Self.localImageHash(for: posterKey, historical: historical) {
                        converted.videoPosterKey = posterHash
                        converted.videoPosterUrl = nil
                        if posterHash != posterKey {
                            keysToDelete.append(posterKey)
                            replacements[posterKey] = posterHash
                        }
                    } else {
                        pendingKeys.append(posterKey)
                    }
                }
            }
            converted.deviceOnly = markDeviceOnly ? true : entry.deviceOnly
            completion(.success(Outcome(entry: converted, keysToDelete: keysToDelete,
                                        pendingKeys: pendingKeys, replacements: replacements)))
        }
    }

    private static let historicalSession = BearyPrivateImageSession.makeSession(maxConnectionsPerHost: 6)

    private static func historicalHash(_ key: String, image: Bool,
                                       scope: BearyCloudKitSync.HistoricalMediaScope) -> String? {
        guard scope.current() else { return nil }
        if BearyCloudKitSync.isContentHash(key) {
            return BearyCloudKitSync.editorLocalMediaURL(forKey: key, clearTicket: scope.ticket) == nil ? nil : key
        }
        guard let url = image ? BearyImageURLs.imageURL(key: key, thumb: false) : BearyImageURLs.liveVideoURL(liveKey: key),
              let data = scope.fetch({ () -> Data? in
                  if image, let cached = BearyImageLoader.shared.historicalImageBytes(url: url, accountId: scope.accountId) {
                      return cached
                  }
                  guard scope.current() else { return nil }
                  return downloadData(from: url, historical: scope, image: image)
              }) else { return nil }
        let hash = BearyCloudKitSync.cacheMediaData(data, historical: scope)
        guard scope.current(), BearyCloudKitSync.editorLocalMediaURL(forKey: hash, clearTicket: scope.ticket) != nil else { return nil }
        return hash
    }

    /// 图片 key → 本地内容哈希：已是哈希且字节在缓存即原样；否则下载后进缓存。
    private static func localImageHash(for key: String, historical: BearyCloudKitSync.HistoricalMediaScope?) -> String? {
        if let historical { return historicalHash(key, image: true, scope: historical) }
        if BearyCloudKitSync.isContentHash(key),
           BearyCloudKitSync.localMediaFileURL(forKey: key) != nil {
            return key
        }
        guard let url = BearyImageURLs.imageURL(key: key, thumb: false),
              let data = loadImageBytes(url: url) else { return nil }
        let hash = BearyCloudKitSync.cacheMediaData(data)
        // 验落盘才接受哈希引用：写盘失败时整体失败、不删服务端副本。
        return BearyCloudKitSync.localMediaFileURL(forKey: hash) != nil ? hash : nil
    }

    /// 实况视频 key → 本地内容哈希（≤10MB，全量进内存无妨）。
    private static func localLiveHash(for liveKey: String, historical: BearyCloudKitSync.HistoricalMediaScope?) -> String? {
        if let historical { return historicalHash(liveKey, image: false, scope: historical) }
        if BearyCloudKitSync.isContentHash(liveKey),
           BearyCloudKitSync.localMediaFileURL(forKey: liveKey) != nil {
            return liveKey
        }
        guard let url = BearyImageURLs.liveVideoURL(liveKey: liveKey),
              let data = downloadData(from: url) else { return nil }
        let hash = BearyCloudKitSync.cacheMediaData(data)
        return BearyCloudKitSync.localMediaFileURL(forKey: hash) != nil ? hash : nil
    }

    /// 视频日记 key → 本地内容哈希：签名链接下载到临时文件、流式进缓存。
    private static func localVideoHash(entry: Entry, historical: BearyCloudKitSync.HistoricalMediaScope?) -> String? {
        guard let videoKey = entry.videoKey, !videoKey.isEmpty else { return nil }
        if let historical {
            guard historical.current() else { return nil }
            if BearyCloudKitSync.isContentHash(videoKey) {
                return BearyCloudKitSync.editorLocalMediaURL(forKey: videoKey, clearTicket: historical.ticket) == nil ? nil : videoKey
            }
            guard let raw = entry.videoUrl, let url = URL(string: raw),
                  let temp = historical.fetch({ downloadToTempFile(from: url, historical: historical) },
                                              discard: { try? FileManager.default.removeItem(at: $0) }) else { return nil }
            defer { try? FileManager.default.removeItem(at: temp) }
            guard let size = fileSize(of: temp), historical.current() else { return nil }
            return try? BearyCloudKitSync.cacheMediaFile(at: temp, totalBytes: size, progress: nil,
                isCancelled: { !historical.current() }, historical: historical)
        }
        if BearyCloudKitSync.isContentHash(videoKey),
           BearyCloudKitSync.localMediaFileURL(forKey: videoKey) != nil {
            return videoKey
        }
        guard let urlString = entry.videoUrl, let url = URL(string: urlString),
              let tempURL = downloadToTempFile(from: url) else { return nil }
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard let size = fileSize(of: tempURL),
              let hash = try? BearyCloudKitSync.cacheMediaFile(at: tempURL, totalBytes: size, progress: nil, isCancelled: { false }) else { return nil }
        return hash
    }

    /// 图片加载器取字节（缓存优先、会话 cookie；后台队列上信号量等回包）。
    private static func loadImageBytes(url: URL) -> Data? {
        let box = BearySemaphoreBox<Data>()
        let sem = DispatchSemaphore(value: 0)
        BearyImageLoader.shared.loadImageData(url: url) { r in
            if case .success(let data) = r { box.complete(data) }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 60)
        return box.sealAndTake()
    }

    /// URLSession 取字节（实况视频 ≤10MB；共享 cookie，60 秒超时）。
    private static func downloadData(from url: URL, historical: BearyCloudKitSync.HistoricalMediaScope? = nil, image: Bool = false) -> Data? {
        let box = BearySemaphoreBox<Data>()
        let sem = DispatchSemaphore(value: 0)
        let session = historical == nil ? URLSession.shared : historicalSession
        let task = session.dataTask(with: url) { data, response, error in
            defer { sem.signal() }
            if let historical {
                guard historical.current(), error == nil, let data, !data.isEmpty,
                      let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                      !image || (http.mimeType?.hasPrefix("image/") == true && BearyImageLoader.isDecodableImageData(data)) else { return }
                box.complete(data)
            } else if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                box.complete(data)
            }
        }
        guard historical?.current() != false else { task.cancel(); return nil }
        task.resume()
        if sem.wait(timeout: .now() + 60) == .timedOut {
            task.cancel()
        }
        return box.sealAndTake()
    }

    /// URLSession 下载到临时文件（视频日记可达 100MB，不进内存）。
    private static func downloadToTempFile(from url: URL, historical: BearyCloudKitSync.HistoricalMediaScope? = nil) -> URL? {
        let tempURL = BearyPaths.temporary.appendingPathComponent("beary-deviceonly-\(UUID().uuidString).tmp")
        let box = BearySemaphoreBox<URL>()
        let sem = DispatchSemaphore(value: 0)
        let session = historical == nil ? URLSession.shared : historicalSession
        let task = session.downloadTask(with: url) { location, response, error in
            defer { sem.signal() }
            guard historical == nil || (historical?.current() == true && error == nil), let location = location,
                  let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return }
            // move 失败不报成功（14 L2）：此前 tempURL 不存在
            // 也赋值，调用方拿坏路径当下载完成。
            do {
                if let historical {
                    guard historical.install(staged: location, destination: tempURL) else { return }
                } else {
                    try FileManager.default.moveItem(at: location, to: tempURL)
                }
                if !box.complete(tempURL) { try? FileManager.default.removeItem(at: tempURL) }
            } catch {
                box.complete(nil)
            }
        }
        guard historical?.current() != false else { task.cancel(); return nil }
        task.resume()
        if sem.wait(timeout: .now() + 300) == .timedOut {
            task.cancel()
            try? FileManager.default.removeItem(at: tempURL)
        }
        return box.sealAndTake()
    }

    private static func fileSize(of url: URL) -> Int64? {
        FileManager.default.fileSize(at: url)
    }
}


/// 只留本机待补字节的自动重试（Li 2026-12-17 定先标记重试）：
/// 转只留本机时媒体还在服务器 key、离线下载失败的篇，先标
/// deviceOnly＋待补状态（UserDefaults 按账号持久化，杀进程可续），
/// 联网（NWPathMonitor）／回前台／下次同步 kick／打开暗格页时
/// 自动重试补字节，补完清待补状态。重试逐项进行：已补项引用已
/// 是哈希、convert 直接跳过，不重复下载；失败次数退避（1 分钟起
/// 翻倍、封顶 6 小时），触发式重试另有 60 秒最小间隔，防打爆。
/// 待补期间篇恒为 deviceOnly，同步路一律不外发（各路既有过滤）；
/// 落盘前重读最新篇、只换仍指向旧 key 的引用且仍是只留本机才写，
/// 关闭只留本机即 cancel，不覆盖新编辑、不把恢复同步的篇改回去。
enum BearyDeviceOnlyMediaBackfill {
    private static let queue = DispatchQueue(label: "com.beary.deviceonly-media-backfill", qos: .utility)
    private static let lock = NSLock()
    private static var inFlight: Set<String> = []
    private static var monitor: NWPathMonitor?
    private static var lastPathRetryAt: TimeInterval = 0
    /// 触发式重试的最小间隔（秒）：联网抖动／频繁 kick 不连环打。
    private static let minRetryInterval: TimeInterval = 60
    /// 退避封顶（秒）。
    private static let maxBackoff: TimeInterval = 6 * 60 * 60

    private static func pendingKey(accountId: Int) -> String {
        "beary.deviceOnly.pendingMedia.\(accountId)"
    }

    /// entryId → [失败次数, 下次到期毫秒, 上次尝试毫秒]。
    private static func loadPending(accountId: Int) -> [String: [Double]] {
        UserDefaults.standard.dictionary(forKey: pendingKey(accountId: accountId)) as? [String: [Double]] ?? [:]
    }

    private static func savePending(accountId: Int, _ pending: [String: [Double]]) {
        if pending.isEmpty {
            UserDefaults.standard.removeObject(forKey: pendingKey(accountId: accountId))
        } else {
            UserDefaults.standard.set(pending, forKey: pendingKey(accountId: accountId))
        }
    }

    /// 转换开始先记待补（已有记录保留失败次数，不清退避）。
    static func mark(entryId: String, accountId: Int) {
        lock.lock()
        var pending = loadPending(accountId: accountId)
        if pending[entryId] == nil {
            pending[entryId] = [0, 0, 0]
            savePending(accountId: accountId, pending)
        }
        lock.unlock()
        startMonitorIfNeeded()
    }

    /// 补完／关闭只留本机：清待补状态。
    static func clear(entryId: String, accountId: Int) {
        lock.lock()
        var pending = loadPending(accountId: accountId)
        pending.removeValue(forKey: entryId)
        savePending(accountId: accountId, pending)
        lock.unlock()
    }

    static func cancel(entryId: String, accountId: Int) {
        clear(entryId: entryId, accountId: accountId)
    }

    /// 记一次失败：次数＋1、退避到期时间落盘，并排一个到期重试
    /// （进程活着时不用等下一次触发；被杀则靠持久化的到期时间＋
    /// 下次启动的 kick 续上）。
    static func recordFailure(entryId: String, accountId: Int) {
        lock.lock()
        var pending = loadPending(accountId: accountId)
        let attempts = (pending[entryId]?.first ?? 0) + 1
        let delay = min(maxBackoff, minRetryInterval * pow(2, min(attempts - 1, 9)))
        let nowMs = Double(Date.nowMs)
        pending[entryId] = [attempts, nowMs + delay * 1000, nowMs]
        savePending(accountId: accountId, pending)
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) {
            retryPending(accountId: accountId)
        }
    }

    /// 部分补上且落盘成功：失败次数清零、上次尝试记现在，
    /// 剩下的等下一次触发（最小间隔照常防连环打）。
    static func noteProgress(entryId: String, accountId: Int) {
        lock.lock()
        var pending = loadPending(accountId: accountId)
        if pending[entryId] != nil {
            let nowMs = Double(Date.nowMs)
            pending[entryId] = [0, nowMs + minRetryInterval * 1000, nowMs]
            savePending(accountId: accountId, pending)
        }
        lock.unlock()
    }

    /// 重试全部待补篇。force（联网恢复／回前台／同步 kick／打开
    /// 暗格页）不等退避到期，但距上次尝试不足最小间隔的不打；
    /// 非 force（退避定时器）只重试已到期的。
    static func retryPending(accountId: Int, force: Bool = false) {
        lock.lock()
        let pending = loadPending(accountId: accountId)
        lock.unlock()
        guard !pending.isEmpty else { return }
        startMonitorIfNeeded()
        let nowMs = Double(Date.nowMs)
        let due = pending.filter { _, state in
            let nextMs = state.count > 1 ? state[1] : 0
            let lastMs = state.count > 2 ? state[2] : 0
            return force ? nowMs - lastMs >= minRetryInterval * 1000 : nowMs >= nextMs
        }.map { $0.key }
        guard !due.isEmpty else { return }
        queue.async {
            for entryId in due {
                attempt(entryId: entryId, accountId: accountId)
            }
        }
    }

    /// 联网恢复即重试当前账号的待补篇（30 秒节流防网络抖动连环打）。
    private static func startMonitorIfNeeded() {
        lock.lock()
        guard monitor == nil else {
            lock.unlock()
            return
        }
        let pathMonitor = NWPathMonitor()
        monitor = pathMonitor
        lock.unlock()
        pathMonitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            lock.lock()
            let now = Date().timeIntervalSince1970
            let throttled = now - lastPathRetryAt < 30
            if !throttled { lastPathRetryAt = now }
            lock.unlock()
            guard !throttled else { return }
            let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
            retryPending(accountId: accountId, force: true)
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.beary.deviceonly-path-monitor", qos: .utility))
    }

    /// 单篇重试（串行队列上跑）：重读最新篇确认仍只留本机且仍有
    /// 待补引用，再逐项下载；落盘在日记写盘串行队列里重读重验，
    /// 只换仍指向旧 key 的引用。补完清状态并删已补项服务端副本，
    /// 没补完记失败退避。
    private static func attempt(entryId: String, accountId: Int) {
        let flightKey = "\(accountId)|\(entryId)"
        lock.lock()
        guard !inFlight.contains(flightKey) else {
            lock.unlock()
            return
        }
        inFlight.insert(flightKey)
        lock.unlock()
        defer {
            lock.lock()
            inFlight.remove(flightKey)
            lock.unlock()
        }
        guard BearyEntrySync.accountMatchesCurrentUser(accountId) else { return }
        let status = BearyPrivateReplicaSafety.localStatus(entryId: entryId, accountId: accountId)
        if status == .ordinary {
            clear(entryId: entryId, accountId: accountId)
            return
        }
        if status == .ready {
            BearyDeviceOnlyRemotePurge.purge(
                entryId: entryId, accountId: accountId, includeServer: SessionManager.shared.isLoggedIn)
            clear(entryId: entryId, accountId: accountId)
            return
        }
        guard let stored = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [entryId])?
            .first(where: { $0.id == entryId }), stored.isDeviceOnly,
              BearyDeviceOnlyConverter.hasPendingServerMedia(stored) else {
            // Missing/corrupt local bytes or unavailable account are not success.
            recordFailure(entryId: entryId, accountId: accountId)
            return
        }
        let outcomeBox = BearySemaphoreBox<BearyDeviceOnlyConverter.Outcome>()
        let convertSem = DispatchSemaphore(value: 0)
        BearyDeviceOnlyConverter.convert(entry: stored) { result in
            if case .success(let value) = result {
                outcomeBox.complete(value)
            } else {
                outcomeBox.complete(nil)
            }
            convertSem.signal()
        }
        _ = convertSem.wait(timeout: .now() + 300)
        guard let outcome = outcomeBox.sealAndTake() else {
            recordFailure(entryId: entryId, accountId: accountId)
            return
        }
        var appliedKeys: [String] = []
        var stillPending = true
        let wrote = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
            guard var fresh = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [entryId])?
                .first(where: { $0.id == entryId }), fresh.isDeviceOnly else { return false }
            appliedKeys = BearyDeviceOnlyConverter.applyReplacements(outcome.replacements, to: &fresh)
            stillPending = BearyDeviceOnlyConverter.hasPendingServerMedia(fresh)
            if !appliedKeys.isEmpty {
                fresh.updatedAt = Date.nowMs
                return BearyEntrySyncStore.commitPrivacyEntry(accountId: accountId, proposal: fresh)
            }
            return false
        }
        // An uncommitted or cancelled write cannot clear pending or remove media.
        guard wrote else {
            recordFailure(entryId: entryId, accountId: accountId)
            return
        }
        let ready = BearyEntrySync.accountMatchesCurrentUser(accountId)
            && BearyPrivateReplicaSafety.localStatus(entryId: entryId, accountId: accountId) == .ready
        if !stillPending && ready {
            BearyDeviceOnlyRemotePurge.purge(
                entryId: entryId, accountId: accountId, includeServer: SessionManager.shared.isLoggedIn)
            clear(entryId: entryId, accountId: accountId)
        } else if !stillPending || appliedKeys.isEmpty || !wrote {
            // 一项没补上或落盘失败：记失败退避。部分补上且落盘
            // 成功的不算失败，下一次触发继续补剩下的。
            recordFailure(entryId: entryId, accountId: accountId)
        } else {
            noteProgress(entryId: entryId, accountId: accountId)
        }
        // 已实际换掉引用的旧 key 删服务端副本（字节已在本机）；
        // 只删当前登录账号自己的，游客／切账号不误删。
        if ready, !appliedKeys.isEmpty, SessionManager.shared.isLoggedIn,
           SessionManager.shared.currentUser?.id == accountId {
            BearyAPI.shared.deleteImages(keys: appliedKeys, entryId: entryId) { _ in }
        }
    }
}

/// 媒体迁移片6：历史服务端副本迁移。本地条目里仍引用服务端
/// key 的图／实况／视频，后台逐篇取回字节进本地内容缓存、改哈希
/// 引用落盘（bump updatedAt＋置 localOrigin，随 iCloud／局域网／
/// WebDAV 同步路带走）。
/// 止血（140 照片全加载失败）：转换后绝不删服务端副本——旧版
/// 落盘后立即 deleteImages，转换版又无本地独有保护，同步拉回的
/// 旧服务端 key 把哈希版盖回后，图在服务端已删、本地引用已丢，
/// 照片全加载失败。服务端旧副本留着当兜底，清理等媒体迁移全量
/// 落地后再议。扫前先跑 .bak 哈希版恢复（recoverHashMediaFromBackup），
/// 把已被盖回的篇先救回来。
/// 每轮上限 30 篇，本进程试过的篇不重试（离线失败下次启动再扫）；
/// 只留本机篇已转过，不扫。游客（-1 本地桶）无服务端副本可转，
/// 但孤儿字节保全与挂回同样覆盖（本地优先 P0-1：游客字节
/// 曾只在 Caches 且无保全扫，系统回收即真丢），游客轮只做
/// 恢复＋保全＋挂回、跳过服务端 key 转换。触发口在
/// BearyEntrySync.onKickForLoggedInUser（AppDelegate 接线）与
/// AppDelegate 启动（游客轮）。
enum BearyHistoricalMediaMigration {
    private static let queue = DispatchQueue(label: "com.beary.historical-media-migration", qos: .utility)
    private static let lock = NSLock()
    private static var running = false
    private static var attempted: Set<String> = []
    private static let maxEntriesPerRound = 30

    static func run(accountId: Int) {
        // 登录账号与游客本地桶（-1）都扫；其余负数不是真桶。
        guard accountId > 0 || accountId == BearyEntrySyncStore.localBucketAccountId else { return }
        guard let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return }
        let session = SessionManager.shared
        let generation = session.currentSessionGeneration
        let retirement = BearyEntrySyncStore.RowSnapshot.exportRetirement
        let epoch = accountId > 0 ? session.currentAuthEpoch : 0
        let purge = BearyEntrySync.shared.purgeGeneration(forAccountId: accountId)
        queue.async {
            func authorized() -> Bool {
                guard BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                      BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == purge else { return false }
                return accountId < 0 || (BearyEntrySyncStore.RowSnapshot.exportRetirement == retirement &&
                    session.currentSessionGeneration == generation &&
                    session.isCurrentAuthSession(accountId: accountId, epoch: epoch) &&
                    session.identityResolved && !session.authUnknown && !session.cloudSessionExpired)
            }
            guard BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                  BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == purge else { return }
            sweep(accountId: accountId, ticket: ticket, authorized: authorized)
        }
    }

    /// 先把旧 Caches／保全区字节校验迁入持久目录（迁好才清旧、
    /// 失败留原地双读），再扫持久目录哈希文件尺寸，返回
    /// hash -> [宽, 高]（读不出尺寸的跳过，如视频字节）。
    private static func preserveAndScanMediaCache(authorized: () -> Bool) -> [String: [Int]] {
        _ = BearyCloudKitSync.migrateLegacyMedia(shouldContinue: authorized)
        guard authorized() else { return [:] }
        let mediaDir = BearyCloudKitSync.mediaCacheDirectory()
        let names = FileManager.default.fileNames(in: mediaDir)
        var dims: [String: [Int]] = [:]
        for name in names where BearyCloudKitSync.isContentHash(name) {
            guard authorized() else { return [:] }
            let source = mediaDir.appendingPathComponent(name)
            guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int else { continue }
            dims[name] = [width, height]
        }
        return dims
    }

    private static func needsMigration(_ entry: Entry) -> Bool {
        if entry.isDeviceOnly { return false }
        let content = entry.content ?? ""
        let title = entry.title ?? ""
        if (entry.images ?? []).contains(where: {
            !BearyCloudKitSync.isContentHash($0)
                && !BearyGIF.isInlineImageKey($0, content: content, title: title)
        }) { return true }
        if (entry.liveVideos ?? [:]).values.contains(where: { !BearyCloudKitSync.isContentHash($0) }) { return true }
        if let key = entry.videoKey, !key.isEmpty, !BearyCloudKitSync.isContentHash(key) { return true }
        if let key = entry.videoPosterKey, !key.isEmpty, !BearyCloudKitSync.isContentHash(key) { return true }
        return false
    }

    private static func sweep(accountId: Int, ticket: BearyLocalClearDurableState.LocalMutationTicket,
                              authorized: @escaping () -> Bool) {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        lock.unlock()
        defer {
            lock.lock()
            running = false
            lock.unlock()
        }
        // 恢复路先行：已被旧服务端版盖回的哈希版先从 .bak 救回
        // 本地条目（置 localOrigin＋bump updatedAt），再扫待转换篇。
        // 下拉同时触发扫描和日记拉取。空扫不应作废在途页。
        // 两项扫描在每次尝试 saveDay 前已累计修复篇数（包括写失败）。
        // 与页合并、收尾同一串行队列，交还队列前为有写入尝试的扫描记代次。
        let sync = BearyEntrySync.shared
        var recoveredCount = 0
        let recoverSem = DispatchSemaphore(value: 0)
        sync.runDiskWrite(accountId: accountId) {
            defer { recoverSem.signal() }
            guard authorized() else { return }
            recoveredCount = BearyLocalClearDurableState.withLocalMutation(ticket) {
                BearyEntrySyncStore.recoverHashMediaFromBackup(accountId: accountId, authorized: authorized)
            } ?? 0
            if recoveredCount > 0 { sync.diaryWriteSequence += 1 }
        }
        guard recoverSem.wait(timeout: .now() + 60) == .success else { return }
        // 孤儿字节保全＋找回（142 旧图仍全失败）：.bak 引用也已被
        // 盖掉时只剩缓存孤儿字节与条目 imgDims。先把缓存哈希文件
        // 复制到非 Caches 保全区（防系统回收真丢），再按尺寸全局
        // 唯一解挂回（口径见 rescueOrphanHashMedia，撞尺寸不挂）。
        guard authorized(), let cacheHashDims = BearyLocalClearDurableState.withLocalMutation(ticket, {
            preserveAndScanMediaCache(authorized: authorized)
        }), authorized() else { return }
        if !cacheHashDims.isEmpty {
            var rescue: (reattached: Int, broken: Int, orphans: Int) = (0, 0, 0)
            let rescueSem = DispatchSemaphore(value: 0)
            sync.runDiskWrite(accountId: accountId) {
                defer { rescueSem.signal() }
                guard authorized() else { return }
                rescue = BearyLocalClearDurableState.withLocalMutation(ticket) {
                    BearyEntrySyncStore.rescueOrphanHashMedia(
                        accountId: accountId, cacheHashDims: cacheHashDims, authorized: authorized)
                } ?? (0, 0, 0)
                if rescue.reattached > 0 { sync.diaryWriteSequence += 1 }
            }
            guard rescueSem.wait(timeout: .now() + 60) == .success else { return }
            recoveredCount += rescue.reattached
            // 诊断计数（仅数字）：下一包真机仍失败时凭此分流——
            // 坏篇/孤儿/挂回各多少，决定人工认领还是字节已丢。
            BearyLog.debug(
                tag: "BearyHistoricalMediaMigration",
                "orphan rescue broken=%d orphans=%d reattached=%d",
                rescue.broken, rescue.orphans, rescue.reattached)
        }
        // 游客轮到此为止：无服务端副本可转，恢复＋保全＋挂回
        // 已覆盖；历史服务端 key 转换只给登录账号。
        guard accountId > 0 else {
            if recoveredCount > 0 {
                DispatchQueue.main.async {
                    BearyEntrySync.shared.kickForCurrentUser()
                }
            }
            return
        }
        // 用可读快照不用全量完整性口径：待同步篇使总数与标记对不上时
        // loadAllEntries 恒 nil，迁移会永远扫不到历史篇。
        guard authorized(), var source = BearyEntrySyncStore.RowSnapshot.capture(),
              let entries = BearyEntrySyncStore.loadReadableEntries(accountId: accountId),
              source.current() else { return }
        let historical = BearyCloudKitSync.HistoricalMediaScope(accountId: accountId, ticket: ticket, authorized: authorized)
        var convertedAny = recoveredCount > 0
        var attempts = 0
        for entry in entries where needsMigration(entry) {
            guard attempts < maxEntriesPerRound, authorized(), source.current() else { break }
            guard let entryId = entry.id, !entryId.isEmpty, entry.authorId == accountId,
                  entry.isContentExposable, entry.isLocked != true else { continue }
            let attemptKey = "\(accountId)|\(entryId)"
            guard attempted.insert(attemptKey).inserted else { continue }
            attempts += 1
            let mappingBox = BearySemaphoreBox<[String: String]>()
            let sem = DispatchSemaphore(value: 0)
            BearyDeviceOnlyConverter.convert(entry: entry, markDeviceOnly: false, historical: historical) { result in
                if case .success(let value) = result { mappingBox.complete(value.replacements) }
                else { mappingBox.complete(nil) }
                sem.signal()
            }
            // Do not inspect a late callback's result on timeout.
            let waited = sem.wait(timeout: .now() + 300)
            let mapping = mappingBox.sealAndTake()
            guard waited == .success, let replacements = mapping, !replacements.isEmpty else { continue }
            // Hash large files off the diary writer. Never publish a failed conversion.
            guard authorized(), source.current(), Set(replacements.values).allSatisfy({ hash in
                guard let url = BearyCloudKitSync.editorLocalMediaURL(forKey: hash, clearTicket: ticket) else { return false }
                return BearyCloudKitSync.verifyMediaFile(at: url, expectedHash: hash)
            }) else {
                attempted.remove(attemptKey)
                continue
            }
            let expected = source
            var receipt: BearyEntrySyncStore.RowReceipt?
            let installed = sync.runDiaryDiskWriteSync(accountId: accountId) {
                guard authorized(), expected.current() else { return false }
                return BearyLocalClearDurableState.withLocalMutation(ticket) {
                    receipt = BearyEntrySyncStore.commitHistoricalMedia(
                        accountId: accountId, original: entry, replacements: replacements,
                        source: expected, authorized: authorized)
                    return receipt != nil
                } ?? false
            }
            guard installed, let receipt else {
                attempted.remove(attemptKey)
                continue
            }
            // Advance only through our own verified publication, never a concurrent writer.
            source = .init(publication: receipt.publication, trash: expected.trash, tombstones: expected.tombstones)
            convertedAny = true
        }
        if convertedAny {
            DispatchQueue.main.async {
                guard authorized() else { return }
                BearyEntrySync.shared.kickForCurrentUser()
            }
        }
    }
}
