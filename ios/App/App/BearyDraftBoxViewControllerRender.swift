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
        let requestAccountId = BearyDraftStore.currentAccountId
        draftsLoadGeneration += 1
        let requestGeneration = draftsLoadGeneration
        BearyDraftStore.ioQueue.async { [weak self] in
            let result = BearyDraftStore.loadAllResult(forAccount: requestAccountId)
            DispatchQueue.main.async { [weak self] in
                guard let strongSelf = self else { return }
                // 账号已切或已有新一轮读取发出时，旧结果直接舍弃、不碰界面、
                // 不调 completion（新一轮读取会自己结算渲染）。
                guard requestAccountId == BearyDraftStore.currentAccountId,
                      requestGeneration == strongSelf.draftsLoadGeneration else { return }
                switch result {
                case .success(let loaded):
                    strongSelf.drafts = loaded
                    strongSelf.draftsLoadFailed = false
                    strongSelf.draftsLoadCorrupt = false
                    // A1：部分恢复写实际结果——好草稿已回写、坏的只留备份时，
                    // 报实际找回数，不报“全部找回”也不报“全部丢失”。
                    if let recovered = BearyDraftStore.lastPartialRecovery, recovered.skipped > 0 {
                        strongSelf.showDraftToast(message: String(format: NSLocalizedString("draftbox.recovered_partial", comment: ""), recovered.kept, recovered.skipped))
                    }
                case .failure(let err):
                    if case .partialSaveFailed(let recovered, let kept, let skipped, _) = err {
                        // A1：回写失败——原文件与备份都在，好草稿先预览，
                        // 不进失败态、不把好草稿藏起来；报实际找回数。
                        strongSelf.drafts = recovered
                        strongSelf.draftsLoadFailed = false
                        strongSelf.draftsLoadCorrupt = false
                        strongSelf.showDraftToast(message: String(format: NSLocalizedString("draftbox.recovered_partial", comment: ""), kept, skipped))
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

    /// 第一轮审计 21：草稿份数变化时 0.18s opacity 交叉淡变
    /// （BearyMotion.micro，许愿墙票数同款 transitionCrossDissolve）；
    /// 数值未变、减动效开、或视图未进窗口时直设终值。
    func setSubLabelCountText(_ text: String) {
        guard subLabel.text != text, !UIAccessibility.isReduceMotionEnabled, subLabel.window != nil else {
            subLabel.text = text
            return
        }
        UIView.transition(with: subLabel, duration: BearyMotion.micro, options: .transitionCrossDissolve, animations: { self.subLabel.text = text })
    }

    /// 草稿卡复用签名：卡面可见字段（标题/摘要/时间/图数与 key/写给/
    /// 失败文案/正在写/保存状态）任一变化即重建，未变原样复用旧卡，
    /// 重渲染不再整列闪烁、GIF 覆盖层不重挂。
    private func draftCardSignature(_ draftValue: BearyDraft) -> String {
        let imageKeys = draftValue.images.compactMap { $0.serverKey }.joined(separator: ",")
        return [draftValue.draftId, String(draftValue.updatedAt), draftValue.title ?? "",
                draftValue.content, draftValue.recipientName ?? "",
                draftValue.lastPublishFailure ?? "", String(draftValue.sourcePublished),
                String(draftValue.images.count), imageKeys,
                String(currentDraftId == draftValue.draftId),
                saveStatusText(saveStatus(for: draftValue)),
                String(hasUnrecoverableImage(for: draftValue)),
                String(traitCollection.userInterfaceStyle.rawValue),
                traitCollection.preferredContentSizeCategory.rawValue].joined(separator: "\u{1}")
    }

    func renderDrafts() {
        // 复用未变的旧卡（按 draftId + 签名认领）：旧卡的操作钮登记
        // （删除/忽略丢失/重试）与 GIF 覆盖层随卡一并保留，只清被
        // 换掉/消失的卡的覆盖层。
        var reusableCards: [String: (button: UIButton, signature: String)] = [:]
        for entry in cardEntries where reusableCards[entry.draftValue.draftId] == nil {
            reusableCards[entry.draftValue.draftId] = (entry.button, draftCardSignature(entry.draftValue))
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
            subLabel.text = nil
            BearyMotion.setHidden(true, on: subWrap)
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
                failedStateView.configure(kind: .error, title: NSLocalizedString("draftbox.corrupt_title", comment: ""), subtitle: corruptSubtitle, iconName: nil, actionTitle: NSLocalizedString("draftbox.clear_corrupt_drafts", comment: ""), actionStyle: .destructiveOutline(.regular), onAction: { [weak self] in self?.clearCorruptStoreTapped() })
            } else {
                failedStateView.configure(kind: .error, title: NSLocalizedString("draftbox.load_failed_title", comment: ""), subtitle: NSLocalizedString("draftbox.load_failed_subtitle", comment: ""), iconName: nil, actionTitle: NSLocalizedString("draftbox.retry_load", comment: ""), onAction: { [weak self] in self?.retryLoadDraftsTapped() })
            }
            listStack.addArrangedSubview(failedStateView)
            return
        }
        if drafts.isEmpty {
            subLabel.text = nil
            BearyMotion.setHidden(true, on: subWrap)
            // 审查 G16：草稿箱空态同款统一（熊脸＋标题＋「去写一篇」，走「新建日记」同路）。
            let emptyStateView = BearyEmptyStateView()
            emptyStateView.translatesAutoresizingMaskIntoConstraints = false
            emptyStateView.configure(title: NSLocalizedString("draftbox.empty.title", comment: ""), subtitle: NSLocalizedString("draftbox.empty.subtitle", comment: ""), actionTitle: NSLocalizedString("draftbox.empty.action", comment: ""), onAction: { [weak self] in self?.newDraftTapped() })
            listStack.addArrangedSubview(emptyStateView)
        } else {
            BearyMotion.setHidden(false, on: subWrap)
            // Q10：App 草稿只存本机，副文案改“仅保存在本设备”
            //（原网页口径“仅保存在当前浏览器”不适用于 App 本机存储）。
            setSubLabelCountText(String(format: NSLocalizedString("draftbox.count_on_device", comment: ""), drafts.count))
            for draftValue in drafts {
                if let reused = reusableCards[draftValue.draftId],
                   reused.signature == draftCardSignature(draftValue) {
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
                let card = makeCard(for: draftValue)
                cardEntries.append((button: card, draftValue: draftValue))
                listStack.addArrangedSubview(card)
            }
            // 审计第 12 项：渲染只建卡片终态，不在此播入场动画——入场动画
            // 唯一入口是 tryPlayEntrance（数据就绪 + 面板可见时才播首屏卡片）。
            // 新规矩 (b) 的“后续重渲不重播”由 tryPlayEntrance 的 didPlayEntrance /
            // draftCardsAnimatedOnce 门控承接，减动效下卡片同样直显终态。
        }
    }

    func makeCard(for draftValue: BearyDraft) -> UIButton {
        let card = UIButton(type: .custom)
        card.backgroundColor = BearyColors.surface1
        card.layer.borderWidth = 0
        card.layer.cornerRadius = BearyCorners.single
        card.addTarget(self, action: #selector(cardTapped(_:)), for: .touchUpInside)
        card.bearyAddRowPressFeedback()

        let inner = UIStackView()
        inner.axis = .vertical
        inner.spacing = 6 // beary-lint: allow
        inner.alignment = .fill
        inner.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.cardInset),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.cardInset),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
        ])

        let topRow = UIStackView()
        topRow.axis = .horizontal
        topRow.spacing = BearySpace.sm // beary-lint: allow
        topRow.alignment = .center
        let timeLabel = UILabel()
        timeLabel.text = draftTimeText(updatedAtSeconds: draftValue.updatedAt)
        timeLabel.font = BearyDynamicType.captionFont()
        timeLabel.adjustsFontForContentSizeCategory = true
        // 113：卡片时间改全 App 时间文案同款灰（此前误用蓝）；同卡“草稿已保存”
        // 状态行蓝色不动（见下方 saveStatus 分支）。
        timeLabel.textColor = BearyColors.gray
        topRow.addArrangedSubview(timeLabel)
        let spacer = UIView()
        topRow.addArrangedSubview(spacer)
        if !draftValue.images.isEmpty {
            let imageRow = UIStackView()
            imageRow.axis = .horizontal
            imageRow.spacing = BearySpace.xs // beary-lint: allow
            imageRow.alignment = .center
            if let photoImage = BearyIconImages.image(named: "icon_image", pointSize: 12) {
                let photoView = UIImageView(image: photoImage)
                photoView.tintColor = BearyColors.gray
                photoView.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    photoView.widthAnchor.constraint(equalToConstant: 12),
                    photoView.heightAnchor.constraint(equalToConstant: 12),
                ])
                imageRow.addArrangedSubview(photoView)
            }
            let countLabel = UILabel()
            countLabel.text = String(draftValue.images.count)
            countLabel.font = BearyDynamicType.numberFont()
            countLabel.adjustsFontForContentSizeCategory = true
            countLabel.textColor = BearyColors.gray
            imageRow.addArrangedSubview(countLabel)
            topRow.addArrangedSubview(imageRow)
        }
        // 卡片操作钮（网页 .df-trash 同款）：删除钮本地删卡；打开只走整卡点按。
        // 展示审计 G5-10：删除钮由红色弱化为灰色——每卡顶行常驻红色钮是全卡
        // 最抢眼的元素，喧宾夺主；左滑删除已存在，弱化后仍保留常驻钮（44 热区
        // 与无障碍名不动），不只留左滑。
        let deleteButton = UIButton(type: .custom)
        if let trashImage = BearyIconImages.image(named: "icon_trash", pointSize: 24) {
            deleteButton.setImage(trashImage, for: .normal)
        }
        deleteButton.imageView?.contentMode = .scaleAspectFit
        deleteButton.tintColor = BearyColors.gray
        // 无障碍：照抄回收站口径，把草稿标题拼进按钮名（“删除草稿，标题”）；
        // 无标题草稿用时间文案兜底，不读出空名；删除行为本身不动。
        let draftName = (draftValue.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        deleteButton.accessibilityLabel = draftName.isEmpty
            ? String(format: NSLocalizedString("draftbox.delete_accessibility_dated", comment: ""), draftTimeText(updatedAtSeconds: draftValue.updatedAt))
            : String(format: NSLocalizedString("draftbox.delete_accessibility_named", comment: ""), draftName)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        // U19：删除钮触摸区域扩到 44×44（图标 8-12 改为 21pt 档，视觉随档变大）。
        NSLayoutConstraint.activate([
            deleteButton.widthAnchor.constraint(equalToConstant: 44),
            deleteButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        deleteButton.addTarget(self, action: #selector(deleteTapped(_:)), for: .touchUpInside)
        deleteButton.bearyAddPressFeedback()
        topRow.addArrangedSubview(deleteButton)
        deleteEntries.append(button: deleteButton, value: draftValue)
        inner.addArrangedSubview(topRow)

        // 2026-11-14（132 真机）：标题独立成行（卡片标题字、粗体），不再挤进
        // 正文摘要槽——此前标题靠 summaryText 兜底进摘要，正文被标题顶掉、
        // 标题也看不出是标题，上方还空出一大段。无标题时整行 isHidden，
        // UIStackView 不留高度（不要只设空文字留着槽位）。
        let titleText = (draftValue.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let titleLabel = UILabel()
        titleLabel.font = BearyDynamicType.cardTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textAlignment = .left
        titleLabel.isHidden = titleText.isEmpty
        if !titleText.isEmpty {
            // 标题里的记号同样转回熊脸附件（与卡片标题同款）。
            titleLabel.attributedText = BearyText.inlineAttributedText(from: titleText, font: BearyDynamicType.cardTitleFont(), color: BearyColors.ink, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: draftValue.images.compactMap { $0.serverKey })
        }
        inner.addArrangedSubview(titleLabel)

        let summaryLabel = UILabel()
        summaryLabel.font = BearyDynamicType.diaryBodyFont()
        summaryLabel.adjustsFontForContentSizeCategory = true
        summaryLabel.textColor = BearyColors.ink
        summaryLabel.numberOfLines = 2
        summaryLabel.textAlignment = .left
        let summary = bodyPreviewText(for: draftValue)
        // 摘要是草稿正文原文，含 [mood:]/[gif:] 记号：走卡片同款渲染，
        // 行高走正文统一口径、尾部截断口径与原来一致。
        let summaryStyle = NSMutableParagraphStyle()
        summaryStyle.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
        summaryStyle.lineBreakMode = .byTruncatingTail
        summaryLabel.attributedText = BearyText.inlineAttributedText(from: summary, font: summaryLabel.font, color: BearyColors.ink, paragraphStyle: summaryStyle, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: draftValue.images.compactMap { $0.serverKey })
        inner.addArrangedSubview(summaryLabel)
        // 标题/摘要内联 GIF 覆盖层（卡片同款）：无本层时 [gif:] 只显首帧静图。
        let cardImageKeys = draftValue.images.compactMap { $0.serverKey }
        let titleGIFOverlay = BearyInlineGIFOverlay()
        if !titleText.isEmpty {
            titleGIFOverlay.attach(to: titleLabel, gifKeys: cardImageKeys)
        }
        let summaryGIFOverlay = BearyInlineGIFOverlay()
        summaryGIFOverlay.attach(to: summaryLabel, gifKeys: cardImageKeys)
        cardGIFOverlays[ObjectIdentifier(card)] = [titleGIFOverlay, summaryGIFOverlay]

        // 审计第 2 项：meta 区改流式布局 + 状态独立成行。顺序与原来一致：
        // 字数 → 写给 chip → 心情 chip → “忽略丢失图片”钮 → 正在写（流式区内自然换行），
        // 保存状态放末尾下一行，不再与 chip 挤同一行；字号与 chip 上限宽均不动。
        let metaFlow = BearyDraftMetaFlowView()
        let wordLabel = UILabel()
        // 草稿卡字数走可见口径：一个心情记号算 1 字（图占 1 格），与编辑器
        // 圆环一致（圆环按 textView.text 计，附件字符本身就是 1 格）。
        // #399 的 editorWordCount 是落盘串原串 count，含记号的草稿会把
        // "[mood:happy]" 这类记号原串全算进去，与圆环对不上，故此处不用它；
        // 去组词串一节已由落盘 committedContent 保证，不在此重复。
        wordLabel.text = String(format: NSLocalizedString("draftbox.word_count", comment: ""), BearyText.inlineVisibleCount(of: draftValue.content))
        wordLabel.font = BearyDynamicType.numberFont()
        wordLabel.textColor = BearyColors.gray
        wordLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        // 流式子项用手动 frame（见 BearyDraftMetaFlowView），不参与 Auto Layout。
        wordLabel.translatesAutoresizingMaskIntoConstraints = false
        metaFlow.addSubview(wordLabel)
        // DF-1 写给 chip（@ 图标 + 名，网页 buildDraftCard 的 d.to chip 口径）。
        if let recipientName = draftValue.recipientName, !recipientName.isEmpty {
            let chip = recipientChip(name: recipientName)
            chip.translatesAutoresizingMaskIntoConstraints = false
            metaFlow.addSubview(chip)
        }
        // DF-1 “忽略丢失图片”清除操作（展示审计 G5-12）：只针对已无物可续传
        // 的失败图（本地文件与服务端 key 皆无，网页 imgs_lost 的等价情形）；
        // 点一下清掉这些图项与提示，可续传的失败图仍走“图片已存本机，待上传”
        // 状态行。原先做成 meta 流里的 chip，与状态 chip（字数／写给／心情／
        // 正在写）同一视觉权重、操作与状态不分；现收到卡片操作区（状态行右端，
        // 与发布失败重试钮同排），见下方 statusRow 段；meta 流里只留状态。
        // DF-1 正在写标记：编辑器当前正在写的那篇（currentDraftId 由容器设置）。
        if let current = currentDraftId, current == draftValue.draftId {
            let writingLabel = UILabel()
            writingLabel.text = NSLocalizedString("draftbox.writing", comment: "")
            writingLabel.font = BearyDynamicType.captionFont()
            writingLabel.adjustsFontForContentSizeCategory = true
            writingLabel.textColor = BearyColors.gray
            writingLabel.translatesAutoresizingMaskIntoConstraints = false
            metaFlow.addSubview(writingLabel)
        }
        let status = saveStatus(for: draftValue)
        let statusLabel = UILabel()
        // L7：状态文案必保全，不被长 chip 挤走。
        statusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusLabel.font = BearyDynamicType.captionSemiboldFont()
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.text = saveStatusText(status)
        switch status {
        case .saved, .partial:
            statusLabel.textColor = BearyColors.blue
        case .unreadable, .failed:
            statusLabel.textColor = BearyColors.destructiveText
        }
        // 保存状态独立成行、左对齐（末尾 spacer 撑满行宽，视觉位置与原来行内左置一致）。
        let statusRow = UIStackView()
        statusRow.axis = .horizontal
        statusRow.spacing = BearySpace.sm // beary-lint: allow
        statusRow.alignment = .center
        statusRow.addArrangedSubview(statusLabel)
        let metaSpacer = UIView()
        statusRow.addArrangedSubview(metaSpacer)
        // 展示审计 G5-12：“忽略丢失图片”清除操作收进卡片操作区（状态行右端，
        // 与发布失败重试钮同排），不再混在 meta 流 chip 里；样式与重试钮同款
        // （surface2 底 pill），操作与状态视觉区分。
        if hasUnrecoverableImage(for: draftValue) {
            // D-G13：网页 .df-chip.df-lost 为 faint 底 + 灰字 + 500 字重；
            // 原 App 红底红字 semibold 改齐。
            let lostButton = makeDraftPillButton(title: NSLocalizedString("draftbox.ignore_lost_images", comment: ""), titleColor: BearyColors.gray, font: BearyDynamicType.captionMediumFont(), accessibilityLabel: NSLocalizedString("draftbox.remove_unrecoverable_images_accessibility", comment: ""), action: #selector(clearLostTapped(_:)))
            statusRow.addArrangedSubview(lostButton)
            lostEntries.append(button: lostButton, value: draftValue)
        }
        // 发布失败行：草稿箱是失败的持久落点——失败文案红字（单行截断，
        // 全文见 pill 状态表／失败 toast）＋重试钮；原日记已公开时钮文
        // “只重试新篇”，点按走发布中心一键重试，不重开编辑器。
        // 带钮时状态文案须可截断（原 required 抗压会把钮挤出卡外），钮本身不截断。
        if let failureMessage = draftValue.lastPublishFailure {
            statusLabel.text = failureMessage
            statusLabel.textColor = BearyColors.destructiveText
            statusLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            // 贴紧度 required（搜索 pill #1869 同款）：statusRow 是默认 .fill，
            // spacer 与钮贴紧度并列 250 时剩余宽度会被两者均分，pill 被拉宽；
            // 钮贴紧后剩余宽度全进 spacer，pill 只取内容宽。状态文案抗压仍
            // 是 defaultHigh（可截断），与本行不冲突。
            let retryButton = makeDraftPillButton(title: draftValue.sourcePublished ? NSLocalizedString("publish.retry_new_only", comment: "") : NSLocalizedString("common.retry", comment: ""), titleColor: BearyColors.ink, font: BearyDynamicType.captionSemiboldFont(), accessibilityLabel: draftValue.sourcePublished ? NSLocalizedString("draftbox.retry_new_only_accessibility", comment: "") : NSLocalizedString("draftbox.retry_publish_accessibility", comment: ""), action: #selector(retryPublishTapped(_:)), huggingRequired: true)
            statusRow.addArrangedSubview(retryButton)
            retryEntries.append(button: retryButton, value: draftValue)
        }
        // 状态行与字数/心情行之间留 8pt（与内层 spacing 的 6pt 叠加后接近网页 meta 的 8pt 上边距）。
        // metaColumn 上边距仍取原 metaRow 的 2pt，行距 6pt 与内层 spacing 一致。
        let metaColumn = UIStackView()
        metaColumn.axis = .vertical
        metaColumn.spacing = 6 // beary-lint: allow
        metaColumn.alignment = .fill
        metaColumn.addArrangedSubview(metaFlow)
        metaColumn.addArrangedSubview(statusRow)
        let metaWrap = UIView()
        metaWrap.translatesAutoresizingMaskIntoConstraints = false
        metaWrap.addSubview(metaColumn)
        metaColumn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            metaColumn.topAnchor.constraint(equalTo: metaWrap.topAnchor, constant: 2),
            metaColumn.bottomAnchor.constraint(equalTo: metaWrap.bottomAnchor),
            metaColumn.leadingAnchor.constraint(equalTo: metaWrap.leadingAnchor),
            metaColumn.trailingAnchor.constraint(equalTo: metaWrap.trailingAnchor),
        ])
        inner.addArrangedSubview(metaWrap)
        // C7 改跟手拖动（视觉批 4-4，复用回收站拖拽模式）：草稿箱为 stack
        // 卡片、无 tableView 滑动 API，故左滑删除不用系统侧滑，改用每卡一个
        // UIPanGestureRecognizer 做 1:1 跟手拖动——手指左移卡片即左移，松手
        // 够 60pt 执行删除（复用删除钮路径：直接删卡 + 6 秒撤销条，与按钮
        // 一致，无确认框）、不够弹簧弹回原位。删除钮本身保留；点按打开
        // 不动。与上下滚动抢手势见 gestureRecognizerShouldBegin：横滑才
        // 接管，竖滑与滚动进行中一律放行给滚动视图（另见滚动视图的 pan
        // 须等本手势失败才启动，避免滚动半途被横滑抢走）。
        let drag = UIPanGestureRecognizer(target: self, action: #selector(draftCardDragged(_:)))
        drag.delegate = self
        card.addGestureRecognizer(drag)
        sheetScrollView.panGestureRecognizer.require(toFail: drag)
        // 审计第三轮无障碍：整卡是唯一打开入口，卡名须区分各卡——含标题、
        // 摘要、时间、保存状态；摘要过长时截断，读屏名不念全文。
        var nameParts = [NSLocalizedString("settings.data_status.drafts", comment: "")]
        let nameTitle = (draftValue.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !nameTitle.isEmpty { nameParts.append(nameTitle) }
        let nameSummary = summary.count > 80 ? String(summary.prefix(80)) + "…" : summary
        nameParts.append(nameSummary)
        nameParts.append(draftTimeText(updatedAtSeconds: draftValue.updatedAt))
        // 发布失败的卡：读屏名念失败全文，不念通用保存状态。
        if let failureMessage = draftValue.lastPublishFailure {
            nameParts.append(failureMessage)
        } else {
            nameParts.append(saveStatusText(status))
        }
        card.accessibilityLabel = nameParts.joined(separator: "，")
        return card
    }

    /// 草稿卡 pill 钮工厂（批3 F组条84）：「忽略丢失图片」与发布失败
    /// 重试钮共用同一外壳（surface2 底、全圆角、2.5/9 内边距），只差
    /// 标题/字色/字重与贴紧度；recipient chip 的外壳见 chipShell，
    /// 内边距同为 2.5/9。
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

    private func chipShell() -> UIView {
        let chip = UIView()
        chip.backgroundColor = BearyColors.surface2
        chip.layer.cornerRadius = 999
        chip.layer.masksToBounds = true
        return chip
    }

    /// I16：emote 可用性与播放器回退链同口径——Lottie JSON（当前深浅）或 PNG
    /// 任一存在即有图；两者皆无时播放器只会留 14px 空白，故不放 emote 视图。
    /// （JSON 存在但解析失败的极端情形不在此判定内，属资产损坏而非缺失。）
    private func isEmoteAssetAvailable(key: String) -> Bool {
        let dark = traitCollection.userInterfaceStyle == .dark
        let jsonName = dark ? key + "_dark" : key
        if Bundle.main.url(forResource: jsonName, withExtension: "json") != nil {
            return true
        }
        return BearyEmoteImages.image(for: key, dark: dark) != nil
    }

    private func recipientChip(name: String) -> UIView {
        let chip = chipShell()
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = BearySpace.xs // beary-lint: allow
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        // D-G12：网页 .df-chip .icon 为 12px，原 14 改 12。
        if let atImage = BearyIconImages.image(named: "icon_at", pointSize: 12) {
            let imageView = UIImageView(image: atImage)
            imageView.tintColor = BearyColors.ink
            imageView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                imageView.widthAnchor.constraint(equalToConstant: 12),
                imageView.heightAnchor.constraint(equalToConstant: 12),
            ])
            row.addArrangedSubview(imageView)
        }
        // 2-5：@ 名拆成独立 label 单行截断、最大宽 80pt（“@”前缀
        // 另起一 label 保全不截断）；长名不再把 meta 行状态文案顶到换行边缘，
        // 状态文案的 required 抗压缩不动。chip 整体 180 上限保留作兜底。
        let prefixLabel = UILabel()
        prefixLabel.text = "@"
        prefixLabel.font = BearyDynamicType.captionSemiboldFont()
        prefixLabel.adjustsFontForContentSizeCategory = true
        prefixLabel.textColor = BearyColors.ink
        prefixLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.addArrangedSubview(prefixLabel)
        let label = UILabel()
        label.text = name
        label.font = BearyDynamicType.captionSemiboldFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 80).isActive = true
        row.addArrangedSubview(label)
        chip.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: chip.topAnchor, constant: 2.5),
            row.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -2.5),
            row.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -9),
            chip.widthAnchor.constraint(lessThanOrEqualToConstant: 180),
        ])
        return chip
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
    @objc private func clearLostTapped(_ sender: UIButton) {
        guard var draftValue = lostEntries.value(for: sender) else { return }
        draftValue.images = draftValue.images.filter { [weak self] item in
            guard let strongSelf = self else { return true }
            return strongSelf.isUnrecoverableImage(item) == false
        }
        for offset in 0..<drafts.count {
            if drafts[offset].draftId == draftValue.draftId {
                drafts[offset] = draftValue
            }
        }
        // 清除后立即只刷新这一张卡（图片计数、状态行、“忽略丢失图片”按钮
        // 都随新卡重算），不等磁盘写盘回包；其余卡片不动、滚动位置由锚点保留。
        replaceCard(for: draftValue)
        // G5：改用带 Bool 回调的写盘；写盘成功直接结束，不再重渲；
        // 失败时从磁盘重读恢复该卡并 toast，不让“已清除”的 UI 盖住实际仍在的内容。
        BearyDraftStore.saveAsyncReporting(draftValue) { [weak self] ok in
            guard let strongSelf = self else { return }
            if ok {
                return
            }
            strongSelf.loadDrafts {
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
        // makeCard 会把删除钮／丢失图钮登记进 deleteEntries／lostEntries（与 renderDrafts 同路），
        // 卡片登记追加在末尾，再挪回旧卡的位置，保持卡片数组与栈内顺序一致。
        let card = makeCard(for: draftValue)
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
        let title = (draftValue.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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
        let trimmed = draftValue.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if !draftValue.images.isEmpty {
            let district = (draftValue.locationDistrict ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let place = district.isEmpty ? (draftValue.locationName ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : district
            if place.isEmpty {
                return String(format: NSLocalizedString("draftbox.summary_images", comment: ""), draftValue.images.count)
            }
            return String(format: NSLocalizedString("draftbox.summary_images_place", comment: ""), draftValue.images.count, place)
        }
        if draftValue.quoteId != nil {
            return NSLocalizedString("draftbox.summary_quote_only", comment: "")
        }
        // G19：recipientName 口径收紧为非空（空字符串不再触发“还没写字”兜底，
        // 与存储层 hasContent 的 recipientName 非空判定一致）。
        // 只有标题、无正文时同样给“（还没写字）”——标题行已显示标题，
        // 摘要不谎称“（空白草稿）”。
        if draftValue.weather != nil || draftValue.recipientId != nil || !(draftValue.recipientName ?? "").isEmpty
            || !(draftValue.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
        let ms = Int(updatedAtSeconds * 1000)
        return BearyVisibilityText.publishedRelativeString(publishedAtMs: ms)
            ?? BearyDiaryCardCell.feedTimeString(ms: ms)
    }

}
