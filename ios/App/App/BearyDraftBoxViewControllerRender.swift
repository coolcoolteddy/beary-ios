import UIKit

// O-2 拆分：数据与渲染＋文案推导（自 BearyDraftBoxViewController.swift 纯搬移，零行为变化）

extension BearyDraftBoxViewController {

    // MARK: - 数据与渲染（只读 v3 多槽，存储层已按 updatedAt 倒序）

    /// G5：改用 loadAllResult——读取失败时置失败标记，渲染走失败态，
    /// 绝不以空数组冒充“暂无草稿”。
    /// 旧 23：读盘 + 解码在 BearyDraftStore.ioQueue（串行后台队列，与
    /// save/deleteAsync 同队列，读不到写一半的库）上执行；状态赋值与
    /// completion 一律回主线程，调用方在 completion 里做 UI 渲染。
    /// R23-#1：入队时（主线程）捕获当前账号与代次；ioQueue 内改用捕获
    /// 账号版 loadAllResult(forAccount:)，执行中不再重读 currentAccountId；
    /// 回主线程双核对（代次仍最新 且 会话账号仍为捕获账号），否则丢弃、
    /// 不调 completion——排队后切号读不到 B 的草稿，已读到 A 的结果也
    /// 不会在切号后贴到 B 的箱里。
    func loadDrafts(completion: (() -> Void)? = nil) {
        // 草稿损坏预览（开发者模式难触发）：强制损坏态，
        // 不读真实草稿库；清除确认只关预览重读（见 clearCorruptStoreTapped）。
        if BearyDevPreviewState.draftCorruptPreview {
            draftsLoadGeneration += 1
            drafts = []
            draftsLoadFailed = true
            draftsLoadCorrupt = true
            completion?()
            return
        }
        // 审计四轮 06：入队时捕获账号与页面代次；后台读库直接用捕获账号，
        // 不再读执行时刻的当前账号。回包时两项都校验，不匹配就舍弃旧结果。
        guard let clearTicket = BearyLocalClearDurableState.captureLocalMutation() else { return }
        let requestAccountId = BearyDraftStore.currentAccountId
        let requestSession = SessionManager.shared.currentSessionGeneration
        let requestAuth = SessionManager.shared.currentAuthEpoch
        draftsLoadGeneration += 1
        let requestGeneration = draftsLoadGeneration
        BearyDraftStore.ioQueue.async { [weak self] in
            guard let result = BearyDraftStore.loadAllResult(forAccount: requestAccountId, admittedTicket: clearTicket) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let strongSelf = self else { return }
                // 账号已切或已有新一轮读取发出时，旧结果直接舍弃、不碰界面、
                // 不调 completion（新一轮读取会自己结算渲染）。
                guard requestAccountId == BearyDraftStore.currentAccountId,
                      requestGeneration == strongSelf.draftsLoadGeneration,
                      requestSession == SessionManager.shared.currentSessionGeneration,
                      requestAuth == SessionManager.shared.currentAuthEpoch,
                      BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) else { return }
                strongSelf.draftsClearTicket = clearTicket
                strongSelf.draftsSessionGeneration = requestSession
                strongSelf.draftsAuthEpoch = requestAuth
                switch result {
                case .success(let loaded):
                    strongSelf.drafts = loaded
                    strongSelf.draftsLoadFailed = false
                    strongSelf.draftsLoadCorrupt = false
                    // A1：部分恢复写实际结果——好草稿已回写、坏的只留备份时，
                    // 报实际找回数，不报“全部找回”也不报“全部丢失”。
                    if let recovered = BearyDraftStore.lastPartialRecovery, recovered.skipped > 0 {
                        strongSelf.showDraftToast(message: NSString.localizedStringWithFormat(NSLocalizedString("draftbox.recovered_partial", comment: "") as NSString, recovered.kept, recovered.skipped) as String)
                    }
                case .failure(let err):
                    if case .partialSaveFailed(let recovered, let kept, let skipped, _) = err {
                        // A1：回写失败——原文件与备份都在，好草稿先预览，
                        // 不进失败态、不把好草稿藏起来；报实际找回数。
                        strongSelf.drafts = recovered
                        strongSelf.draftsLoadFailed = false
                        strongSelf.draftsLoadCorrupt = false
                        strongSelf.showDraftToast(message: NSString.localizedStringWithFormat(NSLocalizedString("draftbox.recovered_partial", comment: "") as NSString, kept, skipped) as String)
                    } else {
                        strongSelf.drafts = []
                        strongSelf.draftsLoadFailed = true
                        if case .corruptStore(_) = err {
                            strongSelf.draftsLoadCorrupt = true
                        } else {
                            strongSelf.draftsLoadCorrupt = false
                        }
                    }
                }
                completion?()
            }
        }
    }

    /// R23-#1：账号切换——旧号模型立即清掉（在途旧读由 loadDrafts 的
    /// 代次 + 账号双核对丢弃；这里再把代次 +1，使已排队未执行的旧读
    /// 连主线程回包都进不来）。撤销队列一并清掉：旧号草稿不得经撤销
    /// 写盘进新号（saveAsyncReporting 按调用时账号写）。随后下一
    /// runloop 按新会话重读——此时容器 onUserChanged 已跑完 setAccount，
    /// loadDrafts 捕获的即新账号；若箱已在关闭则不重读。
    @objc func handleDraftBoxUserChanged() {
        guard isViewLoaded else { return }
        draftsLoadGeneration += 1
        draftsClearTicket = nil
        draftsSessionGeneration = nil
        draftsAuthEpoch = nil
        restoringUndoIDs.removeAll()
        draftDraggingCard = nil
        drafts = []
        draftsLoadFailed = false
        draftsLoadCorrupt = false
        currentDraftId = nil
        for pending in pendingUndos { pending.timer?.invalidate() }
        pendingUndos = []
        refreshUndoBar()
        renderDrafts()
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.isDismissing else { return }
            self.loadDrafts { [weak self] in
                self?.hideLoadingState()
                self?.renderDrafts()
                self?.draftsInitialLoaded = true
                self?.updatePreferredContentSize()
                self?.tryPlayEntrance()
            }
        }
    }

    /// 草稿库损坏态清除：先弹确认底 sheet（App 现有确认口径），确认后删当前
    /// 账号的坏 v3 文件（.bak 备份不动），成功后重读 → 空态；失败则留失败态＋toast。
    /// 审计四轮 13：确认框里把不可逆后果讲清——损坏的草稿删掉后在 App 里找不回来。
    @objc private func clearCorruptStoreTapped() {
        // A1：清除前先确认 .bak 真的存在；不存在时不承诺备份、文案如实说。
        // 审计四轮 13：确认框里把不可逆后果讲清——损坏的草稿删掉后在 App 里找不回来。
        // 第十轮审计 dsh II-1：与失败态副文案共用同一句（有／无备份各一句）。
        let backupKept = BearyDraftStore.hasCorruptBackup()
        let message = backupKept
            ? NSLocalizedString("draftbox.corrupt_subtitle_with_backup", comment: "")
            : NSLocalizedString("draftbox.corrupt_subtitle_no_backup", comment: "")
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("draftbox.clear_unreadable_title", comment: ""), message: message, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("common.clear", comment: ""), style: .destructive) { [weak self] in
                // 损坏预览确认只关预览并重读真实草稿，绝不删真实草稿库。
                if BearyDevPreviewState.draftCorruptPreview {
                    BearyDevPreviewState.draftCorruptPreview = false
                    self?.loadDrafts { [weak self] in
                        self?.renderDrafts()
                    }
                    return
                }
                BearyDraftStore.clearCorruptStoreAsync { [weak self] ok in
                    guard let self = self else { return }
                    if ok {
                        self.loadDrafts { [weak self] in
                            self?.renderDrafts()
                        }
                    } else {
                        self.showDraftToast(message: NSLocalizedString("offline_save.clear_all_failed", comment: ""))
                    }
                }
            },
        ])
    }

    /// 112：非损坏型读取失败的重试：只重读草稿库、不删任何文件；
    /// 成功回列表、仍失败则留失败态（可再次点按重试）。
    @objc private func retryLoadDraftsTapped() {
        loadDrafts { [weak self] in
            self?.renderDrafts()
        }
    }

    /// v3：份数并入标题行灰字；0 份／失败态不显份数。
    func updateDraftCountLabel() {
        countLabel.text = (!draftsLoadFailed && !drafts.isEmpty) ? String(drafts.count) : nil
    }

    /// 草稿卡复用签名：卡面可见字段（标题/摘要/时间/图数与 key/写给/
    /// 失败文案/正在写/保存状态）任一变化即重建，未变原样复用旧卡，
    /// 重渲染不再整列闪烁、GIF 覆盖层不重挂。
    private func draftCardSignature(_ draftValue: BearyDraft, isLast: Bool) -> String {
        let imageKeys = draftValue.images.compactMap { $0.serverKey }.joined(separator: ",")
        return [draftValue.draftId, String(draftValue.updatedAt), draftValue.title ?? "",
                draftValue.content, draftValue.recipientName ?? "",
                draftValue.lastPublishFailure ?? "", String(draftValue.sourcePublished),
                String(draftValue.images.count), imageKeys,
                String(currentDraftId == draftValue.draftId),
                saveStatusText(saveStatus(for: draftValue)),
                String(hasUnrecoverableImage(for: draftValue)), String(isLast),
                String(traitCollection.userInterfaceStyle.rawValue),
                traitCollection.preferredContentSizeCategory.rawValue].joined(separator: "\u{1}")
    }

    func renderDrafts() {
        // 复用未变的旧卡（按 draftId + 签名认领）：旧卡的操作钮登记
        // （忽略丢失/重试）与 GIF 覆盖层随卡一并保留，只清被
        // 换掉/消失的卡的覆盖层。
        var reusableCards: [String: (button: UIButton, signature: String)] = [:]
        for (index, entry) in cardEntries.enumerated() where reusableCards[entry.draftValue.draftId] == nil {
            reusableCards[entry.draftValue.draftId] = (entry.button, draftCardSignature(entry.draftValue, isLast: index == cardEntries.count - 1))
        }
        let oldDeleteEntries = deleteEntries
        let oldLostEntries = lostEntries
        let oldRetryEntries = retryEntries
        let oldOverlays = cardGIFOverlays
        var keptCardIds: Set<ObjectIdentifier> = []
        for arranged in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        cardEntries = []
        deleteEntries.removeAll()
        lostEntries.removeAll()
        retryEntries.removeAll()
        cardGIFOverlays = [:]
        defer {
            for (cardId, overlays) in oldOverlays where !keptCardIds.contains(cardId) {
                for overlay in overlays { overlay.clear() }
            }
        }
        if draftsLoadFailed {
            updateDraftCountLabel()
            let failedStateView = BearyStateView()
            failedStateView.translatesAutoresizingMaskIntoConstraints = false
            // 两种失败态文案分开：损坏态讲清清除结果（删坏 v3 文件、只留 .bak，
            // 清除后重读回空态）；非损坏态沿用原话 +“重新读取”，确认框口径不动。
            // Li 2026-11-23 定（第三批第 39 题）：损坏态按规范底子写——说清
            // “无法恢复”、提 .bak 备份在手机里、补“清除后回到空态”一句。
            // （此前审计四轮 13 刻意不提这两句的口径已废止。）
            if draftsLoadCorrupt {
                // A1：损坏态副文案同样先确认 .bak 真的存在；没有备份时
                // 不谎称备份保留在手机里，文案如实说。
                let corruptSubtitle = BearyDraftStore.hasCorruptBackup()
                    ? NSLocalizedString("draftbox.corrupt_subtitle_with_backup", comment: "")
                    : NSLocalizedString("draftbox.corrupt_subtitle_no_backup", comment: "")
                failedStateView.configure(kind: .error, title: NSLocalizedString("draftbox.corrupt_title", comment: ""), subtitle: corruptSubtitle, iconName: "icon_draft_box_28", actionTitle: NSLocalizedString("draftbox.clear_corrupt_drafts", comment: ""), actionStyle: .destructiveOutline(.regular), onAction: { [weak self] in self?.clearCorruptStoreTapped() })
            } else {
                failedStateView.configure(kind: .error, title: NSLocalizedString("draftbox.load_failed_title", comment: ""), subtitle: NSLocalizedString("draftbox.load_failed_subtitle", comment: ""), iconName: "icon_draft_box_28", actionTitle: NSLocalizedString("draftbox.retry_load", comment: ""), onAction: { [weak self] in self?.retryLoadDraftsTapped() })
            }
            listStack.addArrangedSubview(failedStateView)
            return
        }
        if drafts.isEmpty {
            updateDraftCountLabel()
            // 整页空态一句定版（2026-12-17）：只留主文案，无副文无按钮；
            // 图标走统一 BearyStateView，插图缺失时沿用原图标。
            let emptyStateView = BearyStateView()
            emptyStateView.translatesAutoresizingMaskIntoConstraints = false
            emptyStateView.configure(kind: .empty, title: NSLocalizedString("draftbox.empty.title", comment: ""), subtitle: nil, iconName: "icon_draft_box_28", actionTitle: nil, illustration: .clipnote)
            listStack.addArrangedSubview(emptyStateView)
        } else {
            updateDraftCountLabel()
            for (index, draftValue) in drafts.enumerated() {
                if let reused = reusableCards[draftValue.draftId],
                   reused.signature == draftCardSignature(draftValue, isLast: index == drafts.count - 1) {
                    let card = reused.button
                    keptCardIds.insert(ObjectIdentifier(card))
                    if let overlays = oldOverlays[ObjectIdentifier(card)] {
                        cardGIFOverlays[ObjectIdentifier(card)] = overlays
                    }
                    if let button = oldDeleteEntries.button(forID: draftValue.draftId) {
                        deleteEntries.append(button: button, value: draftValue)
                    }
                    if let button = oldLostEntries.button(forID: draftValue.draftId) {
                        lostEntries.append(button: button, value: draftValue)
                    }
                    if let button = oldRetryEntries.button(forID: draftValue.draftId) {
                        retryEntries.append(button: button, value: draftValue)
                    }
                    cardEntries.append((button: card, draftValue: draftValue))
                    listStack.addArrangedSubview(card)
                    continue
                }
                let card = makeCard(for: draftValue, isLast: index == drafts.count - 1)
                cardEntries.append((button: card, draftValue: draftValue))
                listStack.addArrangedSubview(card)
            }
            // 渲染只建卡片终态，不播入场动画——卡片随 sheet 一层升入
            // （动效叠加修复 2026-12-21，见 tryPlayEntrance）。
        }
    }

    /// 删除/恢复后末行变了，只刷各卡分隔线显隐，不重建卡片。
    func refreshLastDivider() {
        for (index, entry) in cardEntries.enumerated() {
            entry.button.subviews.first(where: { $0.accessibilityIdentifier == "draftDivider" })?.isHidden = index == cardEntries.count - 1
        }
    }

    func makeCard(for draftValue: BearyDraft, isLast: Bool) -> UIButton {
        // v3 更轻版（2026-12-17）：去卡底改分隔线行，只留标题＋时间；
        // 正常态不报「已保存」，异常态第二行红字，发布失败整行点按重试。
        let card = UIButton(type: .custom)
        card.backgroundColor = .clear
        card.addTarget(self, action: #selector(cardTapped(_:)), for: .touchUpInside)
        card.bearyAddRowPressFeedback()

        let titleText = (draftValue.title ?? "").trimmed
        let summary = bodyPreviewText(for: draftValue)
        let headlineText = titleText.isEmpty ? summary : titleText
        let headlineLabel = UILabel()
        headlineLabel.font = BearyDynamicType.draftRowTitleFont()
        headlineLabel.adjustsFontForContentSizeCategory = true
        headlineLabel.textColor = BearyColors.ink
        headlineLabel.numberOfLines = 1
        headlineLabel.lineBreakMode = .byTruncatingTail
        headlineLabel.textAlignment = .left
        headlineLabel.attributedText = BearyText.inlineAttributedText(from: headlineText, font: BearyDynamicType.draftRowTitleFont(), color: BearyColors.ink, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: draftValue.images.compactMap { $0.serverKey })
        let headlineGIFOverlay = BearyInlineGIFOverlay()
        headlineGIFOverlay.attach(to: headlineLabel, gifKeys: draftValue.images.compactMap { $0.serverKey })
        cardGIFOverlays[ObjectIdentifier(card)] = [headlineGIFOverlay]

        // 第二行：时间为主；正在写／写给／图数作灰字后缀同行（不另起行），
        // 异常状态替换后缀并转红。正常已保存不写。
        let status = saveStatus(for: draftValue)
        var metaParts = [draftTimeText(updatedAtSeconds: draftValue.updatedAt)]
        var metaIsFailure = false
        if let failureMessage = draftValue.lastPublishFailure {
            metaParts.append(failureMessage)
            metaIsFailure = true
        } else if status == .failed || status == .unreadable {
            metaParts.append(saveStatusText(status))
            metaIsFailure = true
        } else {
            if let current = currentDraftId, current == draftValue.draftId {
                metaParts.append(NSLocalizedString("draftbox.writing", comment: ""))
            }
            if let recipientName = draftValue.recipientName, !recipientName.isEmpty {
                metaParts.append("@" + recipientName)
            }
            if !draftValue.images.isEmpty {
                metaParts.append(NSString.localizedStringWithFormat(NSLocalizedString("draftbox.summary_images", comment: "") as NSString, draftValue.images.count) as String)
            }
            if status == .partial {
                metaParts.append(saveStatusText(status))
            }
        }
        let metaLabel = UILabel()
        metaLabel.text = metaParts.joined(separator: " · ")
        metaLabel.font = BearyDynamicType.captionFont()
        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.textColor = metaIsFailure ? BearyColors.destructiveText : BearyColors.gray
        metaLabel.numberOfLines = 1
        metaLabel.lineBreakMode = .byTruncatingTail

        let textColumn = UIStackView(arrangedSubviews: [headlineLabel, metaLabel])
        textColumn.axis = .vertical
        textColumn.spacing = BearySpace.xs
        textColumn.alignment = .fill
        textColumn.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(textColumn)

        // 垃圾桶常显（2026-12-20 Li 定 B 版）：点按直接删，左滑过阈值删（见 Drag），
        // 长按出菜单删（见 Actions draftCardLongPressed）。
        // 丢失图片清除操作只在异常时出现，挂行尾，不占正常行高。
        // B 更轻版：垃圾桶常显（Li 2026-12-20 定，覆盖 12-17 不常显）；
        // 点按直接删（撤销条兜底），左滑/长按删除保留。
        let deleteButton = BearyHit44Button(type: .system)
        deleteButton.setImage(BearyIconImages.image(named: "icon_trash", pointSize: 20), for: .normal)
        deleteButton.tintColor = BearyColors.gray
        // 手势仲裁靠 tag 认垃圾桶区（见 Drag），不用 accessibilityIdentifier：
        // 多行同名标识会让 UI 自动化命中多行。
        deleteButton.tag = 7341
        // 读屏删除走卡片自定义动作一处，嵌套钮不单独暴露防双入口。
        deleteButton.isAccessibilityElement = false
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.addTarget(self, action: #selector(deleteButtonTapped(_:)), for: .touchUpInside)
        card.addSubview(deleteButton)
        deleteEntries.append(button: deleteButton, value: draftValue)
        NSLayoutConstraint.activate([
            deleteButton.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            deleteButton.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 44),
            deleteButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        var trailingAnchor = deleteButton.leadingAnchor
        if hasUnrecoverableImage(for: draftValue) {
            let lostButton = makeDraftPillButton(title: NSLocalizedString("draftbox.ignore_lost_images", comment: ""), titleColor: BearyColors.gray, font: BearyDynamicType.captionMediumFont(), accessibilityLabel: NSLocalizedString("draftbox.remove_unrecoverable_images_accessibility", comment: ""), action: #selector(clearLostTapped(_:)))
            card.addSubview(lostButton)
            lostEntries.append(button: lostButton, value: draftValue)
            NSLayoutConstraint.activate([
                lostButton.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor),
                lostButton.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            ])
            trailingAnchor = lostButton.leadingAnchor
        }
        // 发布失败整行重试：行本身登记为重试入口（cardTapped 分流）。
        if draftValue.lastPublishFailure != nil {
            retryEntries.append(button: card, value: draftValue)
        }

        // 左滑露出的删除图标：藏在行尾外侧（alpha 0），拖动时随位移渐显、
        // 过阈值转红（见 Drag）；静止时不占位、不进读屏。
        let swipeDeleteIcon = UIImageView(image: BearyIconImages.image(named: "icon_trash", pointSize: 24))
        swipeDeleteIcon.contentMode = .center
        swipeDeleteIcon.tintColor = BearyColors.gray
        swipeDeleteIcon.alpha = 0
        swipeDeleteIcon.isAccessibilityElement = false
        swipeDeleteIcon.accessibilityIdentifier = "draftSwipeDeleteIcon"
        swipeDeleteIcon.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(swipeDeleteIcon)
        NSLayoutConstraint.activate([
            swipeDeleteIcon.leadingAnchor.constraint(equalTo: card.trailingAnchor, constant: BearySpace.xs),
            swipeDeleteIcon.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            swipeDeleteIcon.widthAnchor.constraint(equalToConstant: 44),
            swipeDeleteIcon.heightAnchor.constraint(equalToConstant: 44),
        ])

        let divider = BearyDividerView.make()
        divider.isHidden = isLast
        divider.accessibilityIdentifier = "draftDivider"
        card.addSubview(divider)
        NSLayoutConstraint.activate([
            textColumn.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            textColumn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.xs),
            textColumn.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.sm),
            textColumn.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.sm),
            divider.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            card.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowTwoLineMinHeight),
        ])
        // 左滑删除跟手（口径不变）：横滑接管、竖滑放行滚动。
        let drag = UIPanGestureRecognizer(target: self, action: #selector(draftCardDragged(_:)))
        drag.name = "draftCardDrag"
        drag.delegate = self
        card.addGestureRecognizer(drag)
        sheetScrollView.panGestureRecognizer.require(toFail: drag)
        // 长按出菜单（打开/重试＋删除）：cancelsTouchesInView 默认开，
        // 长按成立即取消整卡点按，松手不误打开。
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(draftCardLongPressed(_:)))
        longPress.name = "draftCardLongPress"
        longPress.delegate = self
        card.addGestureRecognizer(longPress)
        // 读屏：删除走卡片自定义动作一处，常显钮不单独暴露。
        let deleteActionName = titleText.isEmpty
            ? String(format: NSLocalizedString("draftbox.delete_accessibility_dated", comment: ""), draftTimeText(updatedAtSeconds: draftValue.updatedAt))
            : String(format: NSLocalizedString("draftbox.delete_accessibility_named", comment: ""), titleText)
        let draftId = draftValue.draftId
        let actionTicket = draftsClearTicket
        card.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: deleteActionName) { [weak self, weak card] _ in
                guard let strongSelf = self, let card,
                      BearyLocalClearDurableState.acceptsLocalMutation(actionTicket),
                      let target = strongSelf.cardEntries.first(where: { $0.button === card })?.draftValue else { return false }
                strongSelf.deleteDraft(target)
                return true
            },
        ]
        // 读屏名保留全信息（标题／摘要／时间／状态），视觉减法不减无障碍。
        var nameParts = [NSLocalizedString("settings.data_status.drafts", comment: "")]
        if !titleText.isEmpty { nameParts.append(titleText) }
        let nameSummary = summary.truncated(to: 80)
        nameParts.append(nameSummary)
        nameParts.append(draftTimeText(updatedAtSeconds: draftValue.updatedAt))
        if let failureMessage = draftValue.lastPublishFailure {
            nameParts.append(failureMessage)
            nameParts.append(draftValue.sourcePublished ? NSLocalizedString("draftbox.retry_new_only_accessibility", comment: "") : NSLocalizedString("draftbox.retry_publish_accessibility", comment: ""))
        } else if status != .saved {
            nameParts.append(saveStatusText(status))
        }
        card.accessibilityLabel = nameParts.joined(separator: "，")
        return card
    }

    /// 草稿卡 pill 钮工厂（批3 F组条84）：「忽略丢失图片」与发布失败
    /// 重试钮共用同一外壳（surface2 底、全圆角、2.5/9 内边距），只差
    /// 标题/字色/字重与贴紧度。
    private func makeDraftPillButton(title: String, titleColor: UIColor, font: UIFont, accessibilityLabel: String, action: Selector, huggingRequired: Bool = false) -> BearyHit44Button {
        let button = BearyHit44Button(type: .custom)
        button.setTitle(title, for: .normal)
        button.setTitleColor(titleColor, for: .normal)
        button.titleLabel?.font = font
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.backgroundColor = BearyColors.surface2
        button.layer.cornerRadius = 999
        button.layer.masksToBounds = true
        button.contentEdgeInsets = UIEdgeInsets(top: 2.5, left: 9, bottom: 2.5, right: 9) // beary-lint: allow（草稿 pill 既定 2.5/9 内边距，无对应 BearySpace token）
        button.accessibilityLabel = accessibilityLabel
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        if huggingRequired {
            button.setContentHuggingPriority(.required, for: .horizontal)
        }
        button.addTarget(self, action: action, for: .touchUpInside)
        button.bearyAddPressFeedback()
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    /// 5-19：无物可续传的唯一判定（失败且本地文件与服务端 key 皆无）——
    /// chip 显隐（hasUnrecoverableImage）与清除过滤共用同一判定，口径差一位
    /// 就可能清掉可续传图或漏清，本处收敛为一处。
    private func isUnrecoverableImage(_ item: BearyDraftImageItem) -> Bool {
        return item.state == .failed && item.localFile == nil && item.serverKey == nil
    }

    private func hasUnrecoverableImage(for draftValue: BearyDraft) -> Bool {
        for item in draftValue.images {
            if isUnrecoverableImage(item) {
                return true
            }
        }
        return false
    }

    /// “忽略丢失图片”按钮点按：清掉已无物可续传的失败图项并后台写盘、只刷新这一张卡
    /// （网页点 imgs_lost chip 清标记 + 重渲的等价动作；可续传图项不受影响）。
    /// 审计第 8 轮第 9 项：旧流程先 renderDrafts() 又在写盘成功回调里再
    /// renderDrafts()，整列卡片重建两次、可见位置也无保留；现只原位替换
    /// 这一张卡，写盘成功直接结束，失败才按磁盘重读恢复该卡并 toast。
    @objc private func deleteButtonTapped(_ sender: UIButton) {
        guard let draftValue = deleteEntries.value(for: sender) else { return }
        deleteDraft(draftValue)
    }

    @objc private func clearLostTapped(_ sender: UIButton) {
        guard let registered = lostEntries.value(for: sender),
              let entry = cardEntries.first(where: {
                  sender.isDescendant(of: $0.button) && $0.draftValue.draftId == registered.draftId
              }),
              let scope = displayedDraftActionScope(card: entry.button, draftId: registered.draftId) else { return }
        var draftValue = entry.draftValue
        draftValue.images = draftValue.images.filter { [weak self] item in
            guard let strongSelf = self else { return true }
            return strongSelf.isUnrecoverableImage(item) == false
        }
        sender.isUserInteractionEnabled = false
        // Do not optimistically replace the row or change its identity.
        // Confirm the actual write before showing the modified projection.
        BearyDraftStore.saveAsyncReporting(draftValue, ticket: scope.ticket) { [weak self, weak sender] ok in
            guard let strongSelf = self, strongSelf.isCurrentDisplayedDraftAction(scope) else { return }
            sender?.isUserInteractionEnabled = true
            if ok {
                guard let index = strongSelf.drafts.firstIndex(where: { $0.draftId == draftValue.draftId }) else { return }
                strongSelf.drafts[index] = draftValue
                strongSelf.replaceCard(for: draftValue)
                return
            }
            strongSelf.loadDrafts { [weak self] in
                guard let strongSelf = self, strongSelf.isCurrentDisplayedDraftAction(scope) else { return }
                if let restored = strongSelf.drafts.first(where: { $0.draftId == draftValue.draftId }) {
                    strongSelf.replaceCard(for: restored)
                } else {
                    strongSelf.renderDrafts()
                }
                strongSelf.showDraftToast(message: NSLocalizedString("draftbox.save_failed_lost_image_hint_remains", comment: ""))
            }
        }
    }

    /// 审计第 8 轮第 9 项：只原位替换 draftId 对应的那一张卡，不重建整列。
    /// 旧卡摘掉、新卡按 drafts 里的排位插回同一位置（复用 insertRestoredCard
    /// 的可见锚点口径，卡片变矮不再把正在看的内容推走）；其余卡片、滚动
    /// 位置都不动。失败态／找不到旧卡时退回全量渲染。
    private func replaceCard(for draftValue: BearyDraft) {
        guard !draftsLoadFailed else {
            renderDrafts()
            return
        }
        guard let oldEntryIndex = cardEntries.firstIndex(where: { $0.draftValue.draftId == draftValue.draftId }),
              let stackIndex = listStack.arrangedSubviews.firstIndex(where: { $0 === cardEntries[oldEntryIndex].button }) else {
            renderDrafts()
            return
        }
        let oldCard = cardEntries[oldEntryIndex].button
        // 插卡前采样当前可见卡片锚点（见 insertRestoredCard）：替换布局后
        // 按锚点恢复偏移，卡片变矮不推走正在看的内容。
        let anchor = firstVisibleCardAnchor()
        listStack.removeArrangedSubview(oldCard)
        oldCard.removeFromSuperview()
        cardEntries.removeAll { $0.draftValue.draftId == draftValue.draftId }
        deleteEntries.removeAll(id: draftValue.draftId)
        lostEntries.removeAll(id: draftValue.draftId)
        retryEntries.removeAll(id: draftValue.draftId)
        // makeCard 会把丢失图钮登记进 lostEntries（与 renderDrafts 同路），
        // 卡片登记追加在末尾，再挪回旧卡的位置，保持卡片数组与栈内顺序一致。
        let card = makeCard(for: draftValue, isLast: drafts.last?.draftId == draftValue.draftId)
        if let appendedIndex = cardEntries.firstIndex(where: { $0.draftValue.draftId == draftValue.draftId }),
           appendedIndex != oldEntryIndex {
            let entry = cardEntries.remove(at: appendedIndex)
            cardEntries.insert(entry, at: min(oldEntryIndex, cardEntries.count))
        }
        listStack.insertArrangedSubview(card, at: min(stackIndex, listStack.arrangedSubviews.count))
        restoreVisibleCardAnchor(anchor, restoredCard: card)
    }

    // MARK: - 文案推导（网页口径移植）

    /// 撤销条用摘要：标题优先（标题最能认出是哪篇），无标题走正文预览。
    func summaryText(for draftValue: BearyDraft) -> String {
        let title = (draftValue.title ?? "").trimmed
        if !title.isEmpty {
            return title
        }
        return bodyPreviewText(for: draftValue)
    }

    /// 卡片正文预览（DF-1 兜底顺序改网页口径 buildDraftCard）：
    /// 正文 > 只有图片 > 只有引用 > 只有心情 > 有天气/写给则“（还没写字）” > “（空白草稿）”。
    /// 标题不在这里——标题另有独立标题行（见 makeCard）。只有标题、无正文时
    /// 给“（还没写字）”，不谎称“（空白草稿）”。
    private func bodyPreviewText(for draftValue: BearyDraft) -> String {
        let trimmed = draftValue.content.trimmed
        if !trimmed.isEmpty {
            return trimmed
        }
        if !draftValue.images.isEmpty {
            let district = (draftValue.locationDistrict ?? "").trimmed
            let place = district.isEmpty ? (draftValue.locationName ?? "").trimmed : district
            if place.isEmpty {
                return NSString.localizedStringWithFormat(NSLocalizedString("draftbox.summary_images", comment: "") as NSString, draftValue.images.count) as String
            }
            return NSString.localizedStringWithFormat(NSLocalizedString("draftbox.summary_images_place", comment: "") as NSString, draftValue.images.count, place) as String
        }
        if draftValue.quoteId != nil {
            return NSLocalizedString("draftbox.summary_quote_only", comment: "")
        }
        // G19：recipientName 口径收紧为非空（空字符串不再触发“还没写字”兜底，
        // 与存储层 hasContent 的 recipientName 非空判定一致）。
        // 只有标题、无正文时同样给“（还没写字）”——标题行已显示标题，
        // 摘要不谎称“（空白草稿）”。
        if draftValue.weather != nil || draftValue.recipientId != nil || !(draftValue.recipientName ?? "").isEmpty
            || !(draftValue.title ?? "").trimmed.isEmpty {
            return NSLocalizedString("draftbox.summary_no_text", comment: "")
        }
        return NSLocalizedString("draftbox.summary_blank", comment: "")
    }

    enum DraftSaveStatus {
        case saved
        case partial
        case unreadable
        case failed
    }

    /// v3 没有显式的保存失败标记，状态由图片项推导：
    /// 失败且本地文件与服务端 key 皆无（无物可续传）→ 失败红字“草稿保存失败，请重试”；
    /// 本地文件在但读不出（归一化派生的 .unreadable）→ 红字“有图片无法恢复，请重新选择”；
    /// 其余失败项（本地文件尚在、可续传）与 pending 项（已落盘引用、尚未上传）
    /// → 蓝字“图片已存本机，待上传”——文件已存本机，只是还没上传，不说“未保存”；
    /// 无失败/待传/损坏项 → 草稿已保存。
    /// 优先级：无物可续传 > 读不出 > 待上传；与编辑器口径一致（本地文件完整的图
    /// 是正常态，不算未保存）。
    private func saveStatus(for draftValue: BearyDraft) -> DraftSaveStatus {
        var hasFailedImage = false
        var hasUnrecoverableImage = false
        var hasPendingImage = false
        var hasUnreadableImage = false
        for item in draftValue.images {
            if item.state == .unreadable {
                hasUnreadableImage = true
            }
            if item.state == .failed {
                hasFailedImage = true
                if item.localFile == nil && item.serverKey == nil {
                    hasUnrecoverableImage = true
                }
            }
            if item.state == .pending {
                hasPendingImage = true
            }
        }
        if hasUnrecoverableImage {
            return .failed
        }
        if hasUnreadableImage {
            return .unreadable
        }
        if hasFailedImage || hasPendingImage {
            return .partial
        }
        return .saved
    }

    /// 保存状态文案（状态行与卡片读屏名同款，不另起第二套说法）。
    private func saveStatusText(_ status: DraftSaveStatus) -> String {
        switch status {
        case .saved: return NSLocalizedString("draftbox.state_saved", comment: "")
        case .partial: return NSLocalizedString("draftbox.state_partial", comment: "")
        case .unreadable: return NSLocalizedString("draftbox.state_unreadable", comment: "")
        case .failed: return NSLocalizedString("draftbox.state_failed", comment: "")
        }
    }

    /// 草稿箱时间与全站统一：7 天口径走 BearyVisibilityText.publishedRelativeString
    /// （7 天内相对时间，7 天外绝对时间；与私信／通知行同款）。
    /// 旧口径是本地实现：2–7 天直接显示“M月d日”、7 天外无年份，与全站不一致。
    /// v3 updatedAt 为秒，转毫秒后传入；无效值回落 feedTimeString，
    /// 与卡片／详情同款兜底。签名与三处调用点不动。
    private func draftTimeText(updatedAtSeconds: TimeInterval) -> String {
        guard updatedAtSeconds.isFinite, updatedAtSeconds > 0, updatedAtSeconds < 4_102_444_800 else {
            return BearyDiaryCardCell.feedTimeString(ms: Date.nowMs)
        }
        let ms = Int(updatedAtSeconds * 1000)
        return BearyVisibilityText.publishedRelativeString(publishedAtMs: ms)
            ?? BearyDiaryCardCell.feedTimeString(ms: ms)
    }

}
