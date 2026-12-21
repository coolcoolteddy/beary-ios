import UIKit

// O-2 拆分：与过去的自己对话（渲染／撰写／回复）（自 BearyProfileViewController.swift 纯搬移，零行为变化）

extension BearyProfileViewController {

    // MARK: 批 D —— 与过去的自己对话（不新开页，不走 AI）
    //
    // 两处 UI，同一存储（PastSelfStore，按 viewer 用户 id 隔离）：
    // - 那年今日卡内（或往年无篇时独立留话行，锚今天篇）：入口 / 输入 / 已留话 / 撤回 / 送达提示（仅本人、仅锚点篇在时）。
    // - 模块栈顶送达卡：明年同一天并排推送（左原篇、右留话）+ 「再回一句」成年份链。
    // 送达只由留话驱动：无留话不推；送达日未打开不丢（deliverOn <= 今天即送达态，
    // 直到「再回一句」才进入下一年的等待态）。原篇删除 / 私密翻转不删存储行，
    // 可见性每渲染重算（见 PastSelfVisibility），回收站恢复后串自动重现。

    func pastSelfStore() -> PastSelfStore? {
        // 留话是纯本地功能，游客同样可用（2026-12-21 Li 定）：游客走
        // 本地桶 -1（存储本就是单桶 key），登录后同一桶不丢；服务端
        // 补推仍只在登录云路线（pastSelfAllowsServerSync）。
        let userId = viewerUserIdValue ?? SessionManager.shared.currentUser?.id
            ?? SessionManager.localAccountId
        return PastSelfStore(userId: userId)
    }

    func pastSelfToday() -> String {
        // 开发者模式时间旅行（仅内存）：读路径跟假日；写路径 pastSelfNowMs() 保持真实。
        // r25-44：留话送达日按北京时间算，与送达提醒排程（BearyBeijingDay.calendar）
        // 同一口径；设备时区≠北京时，页面送达态与提醒不再各判各的“今天”。
        PastSelfLogic.localDateString(from: BearyDevPreviewState.fakeTodayDate() ?? Date(), calendar: Self.beijingCalendar)
    }

    func pastSelfNowMs() -> Int {
        Date.nowMs
    }

    /// 2026-11-21 日期完全本地化：中文沿用既有插值，非中文走共享 helper。
    func pastSelfDisplayDate(_ yyyyMMdd: String) -> String {
        let parts = yyyyMMdd.split(separator: "-")
        guard parts.count == 3,
              let month = Int(parts[1]), let day = Int(parts[2]) else { return yyyyMMdd }
        if !BearyLocalizedDate.isChinese, let year = Int(parts[0]),
           let date = BearyLocalizedDate.dateFromComponents(year: year, month: month, day: day) {
            return BearyLocalizedDate.yearMonthDayString(from: date)
        }
        return String(format: NSLocalizedString("date.year_month_day", comment: ""), String(parts[0]), month, day)
    }

    func pastSelfDisplayMonthDay(_ yyyyMMdd: String) -> String {
        let parts = yyyyMMdd.split(separator: "-")
        guard parts.count == 3,
              let month = Int(parts[1]), let day = Int(parts[2]) else { return yyyyMMdd }
        if !BearyLocalizedDate.isChinese, let year = Int(parts[0]),
           let date = BearyLocalizedDate.dateFromComponents(year: year, month: month, day: day) {
            return BearyLocalizedDate.monthDayString(from: date)
        }
        return String(format: NSLocalizedString("date.month_day", comment: ""), month, day)
    }

    func pastSelfYearWord(for yyyyMMdd: String) -> String {
        // 等待态年份口径（第 25 轮 45）：目标年与当年比较，跨年后自动变“今年”。
        guard let year = Int(yyyyMMdd.prefix(4)) else { return NSLocalizedString("pastself.next_year_word", comment: "") }
        return year <= Calendar.current.component(.year, from: Date()) ? NSLocalizedString("pastself.this_year_word", comment: "") : NSLocalizedString("pastself.next_year_word", comment: "")
    }

    func pastSelfRefreshLayout() {
        if headerWidthValue > 0 { layoutHeaderForced(widthValue: headerWidthValue) }
        // 01：留话区 / 那年今日卡住在脚部容器内，只重算表头会让旧脚部
        // 高度钉住（见 2922 行注释）——变化后重算脚部。
        refreshFooterPreservingInputFocus()
    }

    /// 脚部容器内正在输入的文本框（那年今日留话框 / 送达卡回复框）：
    /// 递归找 firstResponder 的 UITextView；没有则返回 nil。
    func firstResponderTextView(in view: UIView) -> UITextView? {
        if view.isFirstResponder, let textView = view as? UITextView {
            return textView
        }
        for subview in view.subviews {
            if let found = firstResponderTextView(in: subview) {
                return found
            }
        }
        return nil
    }

    /// 脚部重建会把模块容器摘到新容器（短暂离窗），正在输入的框会被迫
    /// resign：先记下焦点与选区，重建后恢复，键盘不断。
    func refreshFooterPreservingInputFocus() {
        let editingTextView = firstResponderTextView(in: modulesContainer)
        let editingSelection = editingTextView?.selectedRange
        refreshFooter()
        if let editingTextView = editingTextView,
           let selection = editingSelection,
           editingTextView.window != nil {
            editingTextView.becomeFirstResponder()
            // r25-47：NSRange 按 UTF-16 计，须用 utf16.count 截断；用 Swift 字符数
            // .count 时，含组合字符/表情的文本会把光标截到错误位置。
            let length = (editingTextView.text ?? "").utf16.count
            let location = min(selection.location, length)
            editingTextView.selectedRange = NSRange(location: location, length: min(selection.length, max(length - location, 0)))
        }
    }

    func pastSelfDenyShake(_ view: UIView) {
        BearyIconMotion.denyShake(on: view, key: "pastSelfDenyShake")
    }

    func pastSelfVisibleEntries() -> [Entry] {
        BearyProfilePersonalLogic.visibleEntries(modulesCorpus, isOwn: isOwnProfile, isMutualFriend: isMutualFriend)
    }

    func renderPastSelf(visible: [Entry]) {
        guard modulesCorpusComplete, isOwnProfile, pastSelfStore() != nil else {
            pastSelfDeliveryCard.isHidden = true
            BearyMotion.setHidden(true, on: pastSelfThisDaySection)
            return
        }
        renderPastSelfThisDay(visible: visible)
        renderPastSelfDelivery(visible: visible)
    }

    func renderPastSelfThisDay(visible: [Entry]) {
        BearyMotion.setHidden(true, on: pastSelfEntryRow)
        BearyMotion.setHidden(true, on: pastSelfComposeSection)
        BearyMotion.setHidden(true, on: pastSelfWaitingSection)
        pastSelfSyncPendingLabel.isHidden = true
        pastSelfSyncRetryButton.isHidden = true
        pastSelfDueNoteLabel.isHidden = true
        // 锚点（渲染时冻结，见 pastSelfAnchorEntryId）：往年主显篇，或往年
        // 无篇时今天写的篇（独立留话行）。无锚不留入口、不硬推；开发者
        // 模式假篇（dev- 前缀）同样不留入口：留话会写真实存储，不能挂假篇上。
        guard let mainId = pastSelfAnchorEntryId, !mainId.isEmpty,
              !mainId.hasPrefix("dev-"), let store = pastSelfStore() else {
            BearyMotion.setHidden(true, on: pastSelfThisDaySection)
            return
        }
        // 入口文案/chevron 随语境：卡内原句；独立行「给明年的今天留句话」。
        pastSelfEntryButton.setTitle(NSLocalizedString(
            pastSelfAnchorIsTodayEntry ? "pastself.leave_for_next_year_today" : "pastself.leave_message_button",
            comment: ""), for: .normal)
        pastSelfEntryChevronView.isHidden = !pastSelfAnchorIsTodayEntry
        BearyMotion.setHidden(false, on: pastSelfThisDaySection)
        let all = store.loadAll()
        let today = pastSelfToday()
        switch PastSelfLogic.threadState(all, chainId: mainId, today: today) {
        case .none:
            if pastSelfComposingThisDay {
                BearyMotion.setHidden(false, on: pastSelfComposeSection)
                // 09：只在草稿真变了时重设 text——打字中触发渲染时重设会扰动光标。
                if pastSelfComposeView.text != pastSelfThisDayDraft {
                    pastSelfComposeView.text = pastSelfThisDayDraft
                }
                // 独立行上方无日记卡可指，提示换通用语；卡内原样。
                pastSelfComposeHintLabel.text = String(format: NSLocalizedString(
                    pastSelfAnchorIsTodayEntry ? "pastself.compose_hint_next_year_today" : "pastself.compose_hint",
                    comment: ""), pastSelfDisplayDate(pastSelfThisDayDeliverOn))
            } else {
                BearyMotion.setHidden(false, on: pastSelfEntryRow)
            }
        case .waiting(let message):
            BearyMotion.setHidden(false, on: pastSelfWaitingSection)
            // 未获任何一路同步确认（服务器 localOnly 且 iCloud/局域网
            // 未回显）时标明等待同步；任一路确认后后缀自动消失。
            // 年份词走 main 的 pastSelfYearWord（#1648 动态今年/明年），不写死“明年”。
            pastSelfWaitingStatusLabel.text = String(format: NSLocalizedString("pastself.waiting_status", comment: ""), pastSelfYearWord(for: message.deliverOn), pastSelfDisplayMonthDay(message.deliverOn)) + (message.localOnly && !message.deviceSynced ? NSLocalizedString("pastself.local_only_suffix", comment: "") : "")
            pastSelfWaitingBodyLabel.text = message.body
            // 等待态按同步确认区分：未确认行显「等待同步」，已确认行
            // 只留原句；网络/5xx 创建失败过的行改显「同步失败，点按
            // 重试」，点按重跑同步腿（见 pastSelfSyncRetryTapped）。
            if message.localOnly && !message.deviceSynced {
                pastSelfSyncPendingLabel.text = NSLocalizedString("profile.local_only_pending_sync", comment: "")
                let failed = pastSelfCreateFailedLocalIds.contains(message.id)
                BearyMotion.setHidden(failed, on: pastSelfSyncPendingLabel)
                BearyMotion.setHidden(!failed, on: pastSelfSyncRetryButton)
            } else {
                pastSelfSyncPendingLabel.isHidden = true
                pastSelfSyncRetryButton.isHidden = true
            }
        case .due:
            BearyMotion.setHidden(false, on: pastSelfDueNoteLabel)
            pastSelfDueNoteLabel.text = NSLocalizedString("pastself.due.note", comment: "")
        case .answered(let waiting, _):
            BearyMotion.setHidden(false, on: pastSelfDueNoteLabel)
            // 同上，未获同步确认时标明等待同步。
            pastSelfDueNoteLabel.text = String(format: NSLocalizedString("pastself.answered.note_format", comment: ""), pastSelfYearWord(for: waiting.deliverOn), pastSelfDisplayMonthDay(waiting.deliverOn)) + (waiting.localOnly && !waiting.deviceSynced ? NSLocalizedString("pastself.answered.local_only", comment: "") : "")
        }
        pastSelfRefreshLayout()
    }

    @objc func pastSelfEntryTapped() {
        guard pastSelfAnchorEntryId != nil, pastSelfStore() != nil else { return }
        guard let deliverOn = PastSelfLogic.nextYearDateString(fromMs: pastSelfNowMs(), calendar: Self.beijingCalendar) else {
            BearyToast.show(in: view, message: NSLocalizedString("pastself.date_failed_try_another_day", comment: ""))
            return
        }
        pastSelfThisDayDeliverOn = deliverOn
        pastSelfThisDayDraft = ""
        pastSelfComposingThisDay = true
        renderPastSelf(visible: pastSelfVisibleEntries())
    }

    @objc func pastSelfComposeCancelTapped() {
        // r25-46：无内容直接收起；有内容先确认，防误触丢字（叉叉/下滑关 sheet
        // 不跑回调，草稿原样保留，下次打开还在）。
        let hasContent = !pastSelfThisDayDraft.trimmed.isEmpty
            || !(pastSelfComposeView.text ?? "").trimmed.isEmpty
        guard hasContent else {
            pastSelfComposingThisDay = false
            pastSelfThisDayDraft = ""
            renderPastSelf(visible: pastSelfVisibleEntries())
            return
        }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("pastself.discard_title", comment: ""), message: NSLocalizedString("pastself.discard_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.recover.discard", comment: ""), style: .destructive) { [weak self] in
                guard let strongSelf = self else { return }
                strongSelf.pastSelfComposingThisDay = false
                strongSelf.pastSelfThisDayDraft = ""
                strongSelf.renderPastSelf(visible: strongSelf.pastSelfVisibleEntries())
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.new_blank.keep_writing", comment: ""), style: .cancel),
        ])
    }

    @objc func pastSelfComposeSubmitTapped() {
        guard let mainId = pastSelfAnchorEntryId, let store = pastSelfStore() else { return }
        // 开发者模式假篇（dev- 前缀）：纵深防御，留话不写真实存储。
        guard !mainId.hasPrefix("dev-") else {
            BearyToast.show(in: view, message: NSLocalizedString("pastself.preview_cannot_leave", comment: ""))
            return
        }
        let text = pastSelfComposeView.text.trimmed
        guard !text.isEmpty else {
            BearyHaptics.rejectionWarning()
            pastSelfDenyShake(pastSelfComposeSubmitButton)
            BearyToast.show(in: view, message: NSLocalizedString("pastself.write_first", comment: ""))
            return
        }
        guard text.count <= PastSelfLogic.maxBodyLength else {
            BearyHaptics.rejectionWarning()
            pastSelfDenyShake(pastSelfComposeSubmitButton)
            BearyToast.show(in: view, message: NSString.localizedStringWithFormat(NSLocalizedString("pastself.max_length", comment: "") as NSString, PastSelfLogic.maxBodyLength) as String)
            return
        }
        let originDeviceOnly = pastSelfVisibleEntries().first { $0.id == mainId }?.isDeviceOnly ?? false
        guard let message = store.add(originEntryId: mainId, body: text, createdAtMs: pastSelfNowMs(), calendar: Self.beijingCalendar, originDeviceOnly: originDeviceOnly) else {
            BearyHaptics.rejectionWarning()
            pastSelfDenyShake(pastSelfComposeSubmitButton)
            // 审计登录杂项：等待中超限时拒绝新留话并行内提示（不关编辑器、不清草稿，
            // 用户撤回一句或等送达后可再写）；其余拒绝（该链已有等待中）沿用旧文案。
            if store.lastRejection == .waitingCapped {
                BearyToast.show(in: view, message: NSLocalizedString("pastself.full_200", comment: ""))
                return
            }
            // 审计新一轮 05：本地存储读不出来，旧留话还保留着，先别写新的。
            if store.lastRejection == .storeCorrupt {
                BearyToast.show(in: view, message: NSLocalizedString("pastself.unreadable", comment: ""))
                return
            }
            pastSelfComposingThisDay = false
            renderPastSelf(visible: pastSelfVisibleEntries())
            return
        }
        pastSelfComposingThisDay = false
        pastSelfThisDayDraft = ""
        // 裁剪发生时给一次提示（不是只说“满了”）：旧留话仍在服务端，
        // 换设备登录可恢复。未裁剪时沿用旧的成功提示；新 toast 会清掉
        // 旧 toast，两者只取其一。计数在 add 刚返回时立刻读走——后续
        // 的创建回包还会走 save，读晚了计数会被清零。
        let trimmed = store.takeTrimmedCount()
        pastSelfPushCreate(message)
        BearyPastSelfSync.shared.noteLocalChange(accountId: viewerUserIdValue ?? SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId)
        BearyHaptics.publishSuccess()
        if trimmed > 0 {
            BearyToast.show(in: view, message: NSLocalizedString("pastself.kept_recent_200", comment: ""))
        } else {
        }
        // 本地通知：新留话排一条送达日早上 9:00 的提醒。
        BearyLocalNotifications.shared.refreshAll(force: true)
        renderPastSelf(visible: pastSelfVisibleEntries())
    }

    @objc func pastSelfRevokeTapped() {
        guard let mainId = pastSelfAnchorEntryId, let store = pastSelfStore() else { return }
        let today = pastSelfToday()
        guard let waiting = PastSelfLogic.waitingMessage(store.loadAll(), chainId: mainId, today: today) else {
            renderPastSelf(visible: pastSelfVisibleEntries())
            return
        }
        if store.revoke(messageId: waiting.id, nowMs: pastSelfNowMs(), today: today) {
            if waiting.localOnly {
                // 服务端从未签发该 id：不拿本地 ps_… id 发撤回（无行可撤），
                // 先记待撤回；创建回包一到即按服务端 id 补发（见 pastSelfPushCreate）。
                // 界面先收起留话（见下 render），只提示正在同步，不谎称已撤回。
                pastSelfPendingRevokeLocalIds.insert(waiting.id)
                BearyToast.show(in: view, message: NSLocalizedString("pastself.withdrawing_sync", comment: ""))
            } else {
                // 服务端已知行：先记待确认，撤回确认回包到了才提示「已撤回」，
                // 不在发请求前谎称已撤回；失败在 pastSelfPushRevoke 里明示。
                // r25-49 点按处语义已由 main 的待确认集实现，PR 的回调版不再另加
                // （与待确认集机制重复弹「已撤回」）；直接点按仍报“正在同步撤回”。
                pastSelfPendingRevokeLocalIds.insert(waiting.id)
                pastSelfPushRevoke(waiting.id)
                BearyToast.show(in: view, message: NSLocalizedString("pastself.withdrawing_sync", comment: ""))
            }
            BearyPastSelfSync.shared.noteLocalChange(accountId: viewerUserIdValue ?? SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId)
            // 本地通知：撤回即取消该留话的送达提醒。
            BearyLocalNotifications.shared.refreshAll(force: true)
        } else {
            BearyToast.show(in: view, message: NSLocalizedString("pastself.already_delivered", comment: ""))
        }
        renderPastSelf(visible: pastSelfVisibleEntries())
    }

    /// 等待态同步失败重试：只重发当前这条等待中的留话创建（走留话自己的
    /// pastSelfPushCreate，不复用日记/回收站的 kickForCurrentUser）。
    /// 点按即把行切回「等待同步」并重跑同步腿（在途守卫防重复提交；
    /// 再失败时回包会把重试钮带回来，成功则行变已同步态）。
    @objc func pastSelfSyncRetryTapped() {
        guard let mainId = pastSelfAnchorEntryId, let store = pastSelfStore() else { return }
        let today = pastSelfToday()
        guard let waiting = PastSelfLogic.waitingMessage(store.loadAll(), chainId: mainId, today: today),
              waiting.localOnly, !waiting.deviceSynced else { return }
        pastSelfCreateFailedLocalIds.remove(waiting.id)
        pastSelfPushCreate(waiting)
        BearyPastSelfSync.shared.kickIfNeeded(
            userId: viewerUserIdValue ?? SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId,
            force: true)
        renderPastSelf(visible: pastSelfVisibleEntries())
    }

    /// 单链的送达节数据：有已送达行才返回；纯等待串返回 nil（只在那年今日卡内出现）。
    /// 全量渲染与回前台定点插入共用同一份算口，不各写一套状态机。
    func pastSelfDeliveredSectionData(chainId: String, all: [PastSelfMessage], today: String, visible: [Entry]) -> (messages: [PastSelfMessage], latestDelivered: PastSelfMessage, origin: Entry?, visibility: PastSelfContentVisibility, isAnswered: Bool, waiting: PastSelfMessage?)? {
        let state = PastSelfLogic.threadState(all, chainId: chainId, today: today)
        let messages: [PastSelfMessage]
        let isAnswered: Bool
        let waiting: PastSelfMessage?
        switch state {
        case .due(let chainMessages, _):
            messages = chainMessages
            isAnswered = false
            waiting = nil
        case .answered(let waitingMessage, let chainMessages):
            messages = chainMessages
            isAnswered = true
            waiting = waitingMessage
        case .none, .waiting:
            return nil
        }
        // 送达卡只放已送达过的串；纯等待串只在那年今日卡内出现。
        let delivered = messages.filter { PastSelfLogic.isDue(deliverOn: $0.deliverOn, today: today) }
        guard let latestDelivered = delivered.last else { return nil }
        // 原篇在到齐语料里找不到 = 已删（占位态，不渲染任何正文与留话）。
        let origin = visible.first { $0.id == chainId }
        let visibility = PastSelfVisibility.viewerVisibility(origin: origin, viewerIsAuthor: true, corpusComplete: true) ?? .deleted
        return (messages, latestDelivered, origin, visibility, isAnswered, waiting)
    }

    func renderPastSelfDelivery(visible: [Entry]) {
        // 09：重建前记下正在输入的串与选区——各节重建会把输入框摘出
        // 窗口（丢焦点），重建后凭缓存的同一个框恢复。
        let editingChainId = pastSelfReplyingChainId
        var editingSelection: NSRange?
        if let editingChainId = editingChainId,
           let editingCompose = pastSelfReplyComposeViews[editingChainId],
           editingCompose.textView.isFirstResponder {
            editingSelection = editingCompose.textView.selectedRange
        }
        for arrangedView in pastSelfDeliveryStack.arrangedSubviews {
            pastSelfDeliveryStack.removeArrangedSubview(arrangedView)
            arrangedView.removeFromSuperview()
        }
        // 送达卡全量重建：旧节连同旧 bodyLabel 一起丢弃，先清掉各链的
        // 原篇 GIF 覆盖视图，防旧覆盖视图泄漏；重建后只留仍有节的链。
        for overlay in pastSelfOriginGIFOverlays.values { overlay.clear() }
        guard let store = pastSelfStore() else {
            pastSelfDeliveryCard.isHidden = true
            pastSelfDeliveredChainIds = []
            pastSelfOriginGIFOverlays = [:]
            return
        }
        var all = store.loadAll()
        let today = pastSelfToday()
        // 开发者模式模拟送达卡（仅内存）：在栈顶插一句今天送达的假留话；
        // chainId 取首篇可见原篇 id，回复提交时凭它拦截写操作。
        if BearyDevPreviewState.pastSelfDeliveryPreview,
           let originId = visible.first?.id, !originId.isEmpty {
            all.append(BearyDeveloperMode.shared.makeFakePastSelfMessage(chainId: originId, today: today))
            BearyDevPreviewState.fakePastSelfChainId = originId
        } else {
            BearyDevPreviewState.fakePastSelfChainId = nil
        }
        var chainIds: [String] = []
        for message in all where !chainIds.contains(message.chainId) {
            chainIds.append(message.chainId)
        }
        var sections: [UIView] = []
        var sectionChainIds: [String] = []
        for chainId in chainIds {
            guard let data = pastSelfDeliveredSectionData(chainId: chainId, all: all, today: today, visible: visible) else { continue }
            sections.append(pastSelfDeliverySection(
                chainId: chainId, messages: data.messages, latestDelivered: data.latestDelivered,
                origin: data.origin, visibility: data.visibility, isAnswered: data.isAnswered, waiting: data.waiting))
            sectionChainIds.append(chainId)
            // 已送达基线：全量重建时见过的到期行都记下，回前台复核时只有
            // 新到期的行才滑入，旧行不再重复动画。
            for message in data.messages where PastSelfLogic.isDue(deliverOn: message.deliverOn, today: today) {
                pastSelfKnownDeliveredIds.insert(message.id)
            }
        }
        for section in sections {
            pastSelfDeliveryStack.addArrangedSubview(section)
        }
        pastSelfDeliveredChainIds = sectionChainIds
        pastSelfOriginGIFOverlays = pastSelfOriginGIFOverlays.filter { sectionChainIds.contains($0.key) }
        pastSelfDeliveryCard.isHidden = sections.isEmpty
        pastSelfRefreshLayout()
        // 09：输入框已随新节回到窗口（同一对象），焦点与选区恢复；
        // 串已不在（删串 / 已回过）时不恢复。缓存只留仍有节的串。
        if let editingChainId = editingChainId,
           let selection = editingSelection,
           let compose = pastSelfReplyComposeViews[editingChainId],
           compose.window != nil {
            compose.textView.becomeFirstResponder()
            // r25-47：同上，NSRange 按 UTF-16 计。
            let length = (compose.textView.text ?? "").utf16.count
            let location = min(selection.location, length)
            compose.textView.selectedRange = NSRange(location: location, length: min(selection.length, max(length - location, 0)))
        }
        pastSelfReplyComposeViews = pastSelfReplyComposeViews.filter { sectionChainIds.contains($0.key) }
    }

    /// 送达卡原篇栏 GIF 覆盖层跟帧刷新：建节时 bodyLabel 尚未落位（宽为
    /// 0，attach 内部直接短路），布局落位后按当前文本 / 宽度重算矩形；
    /// 签名未变时内部短路，不重载。只刷原篇栏，右栏留话不配覆盖层。
    func refreshPastSelfOriginGIFs() {
        for overlay in pastSelfOriginGIFOverlays.values { overlay.update() }
    }

    // MARK: 过去的自己对话 —— 回前台 / 时间显著变化时复核送达日
    //
    // 此前 renderPastSelfDelivery 是全量销毁重建（每次渲染重读日期、重建已送达
    // 列表），回前台或系统时间显著变化时从不复核日期（viewWillAppear /
    // pageDidReturn 均不调 renderModules / renderPastSelf），跨过送达日回来
    // 也不会出现那句话。此处只复核日期：按留话 id 找出刚到期的那条，定点插入
    // 它的节并 0.25 秒短距滑入；其余节不动，正在「再回一句」的串留在原位。

    @objc func pastSelfRecheckDue(_ notification: Notification) {
        guard modulesCorpusComplete, isOwnProfile, let store = pastSelfStore() else { return }
        let all = store.loadAll()
        let today = pastSelfToday()
        // 刚到期：今天已送达、且此前从未在送达卡里出现过的留话 id。
        let newlyDue = all.filter { PastSelfLogic.isDue(deliverOn: $0.deliverOn, today: today) && !pastSelfKnownDeliveredIds.contains($0.id) }
        guard !newlyDue.isEmpty else { return }
        for message in newlyDue { pastSelfKnownDeliveredIds.insert(message.id) }
        // 那年今日卡的状态也可能翻了（等待中 → 已送达提示），一并重算；
        // 送达卡本身只定点插新节 / 原位换旧节，不整栈重建。
        renderPastSelfThisDay(visible: pastSelfVisibleEntries())
        let visible = pastSelfVisibleEntries()
        var chainIds: [String] = []
        for message in all where !chainIds.contains(message.chainId) {
            chainIds.append(message.chainId)
        }
        // 已送达链的顺序与全量渲染一致（首次出现序）；新节按此顺序插到栈内对应位置。
        var deliveredChainIds: [String] = []
        for chainId in chainIds {
            guard pastSelfDeliveredSectionData(chainId: chainId, all: all, today: today, visible: visible) != nil else { continue }
            deliveredChainIds.append(chainId)
        }
        var newlyDueChainIds: [String] = []
        for message in newlyDue where !newlyDueChainIds.contains(message.chainId) {
            newlyDueChainIds.append(message.chainId)
        }
        for chainId in newlyDueChainIds {
            guard let data = pastSelfDeliveredSectionData(chainId: chainId, all: all, today: today, visible: visible) else { continue }
            let section = pastSelfDeliverySection(
                chainId: chainId, messages: data.messages, latestDelivered: data.latestDelivered,
                origin: data.origin, visibility: data.visibility, isAnswered: data.isAnswered, waiting: data.waiting)
            if let existingIndex = pastSelfDeliveredChainIds.firstIndex(of: chainId) {
                // 该串已在卡内（再回一句的跟进到期）：只换本节，旧节原位替换，
                // 其余串不动；草稿仍在 pastSelfReplyDrafts 里，重建时恢复。
                let old = pastSelfDeliveryStack.arrangedSubviews[existingIndex]
                pastSelfDeliveryStack.removeArrangedSubview(old)
                old.removeFromSuperview()
                pastSelfDeliveryStack.insertArrangedSubview(section, at: existingIndex)
            } else {
                let index = deliveredChainIds.firstIndex(of: chainId) ?? pastSelfDeliveryStack.arrangedSubviews.count
                let clamped = min(index, pastSelfDeliveryStack.arrangedSubviews.count)
                pastSelfDeliveryStack.insertArrangedSubview(section, at: clamped)
                pastSelfDeliveredChainIds.insert(chainId, at: clamped)
            }
            // 刚到期那条单节滑入：0.25 秒短距（只走 transform / opacity 合成层，
            // 不触发布局）；减动效开启时直接出现，不做位移动画。
            if UIAccessibility.isReduceMotionEnabled {
                section.alpha = 1
            } else {
                section.alpha = 0
                section.transform = CGAffineTransform(translationX: 0, y: 8)
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut], animations: {
                    section.alpha = 1
                    section.transform = .identity
                })
            }
        }
        pastSelfDeliveryCard.isHidden = pastSelfDeliveryStack.arrangedSubviews.isEmpty
        // 送达卡从空变有、且模块容器此前因各卡全空而塌掉时，把容器一并恢复，
        // 否则新节插进了隐藏的容器里、用户仍看不见（与 renderModules 的显隐口径一致）。
        if !pastSelfDeliveryCard.isHidden, modulesContainer.isHidden {
            modulesContainer.isHidden = false
            modulesHeightConstraint.isActive = false
            if headerWidthValue > 0 { layoutHeaderForced(widthValue: headerWidthValue) }
        }
        pastSelfRefreshLayout()
    }

    /// 字号档变化时留话并排双栏同步翻转单列／双栏（UI133 N2）。
    func updatePastSelfSideRowsLayout() {
        let singleColumn = traitCollection.preferredContentSizeCategory >= .accessibilityMedium
        func walk(_ view: UIView) {
            if let stack = view as? UIStackView, stack.accessibilityIdentifier == "pastSelfSideRow" {
                stack.axis = singleColumn ? .vertical : .horizontal
                stack.distribution = singleColumn ? .fill : .fillEqually
                stack.alignment = singleColumn ? .fill : .top
            }
            for subview in view.subviews { walk(subview) }
        }
        walk(pastSelfDeliveryStack)
    }

    func pastSelfSideColumn(title: String, body: NSAttributedString, barColor: UIColor) -> UIView {
        pastSelfSideColumnWithBodyLabel(title: title, body: body, barColor: barColor).view
    }

    func pastSelfSideColumnWithBodyLabel(title: String, body: NSAttributedString, barColor: UIColor) -> (view: UIView, bodyLabel: UILabel) {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = BearyColors.surface2
        container.layer.cornerRadius = BearyCorners.single
        container.clipsToBounds = true
        let bar = UIView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.backgroundColor = barColor
        container.addSubview(bar)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 6 // beary-lint: allow
        let titleLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0, alignment: .natural, lineBreakMode: .byTruncatingTail)
        titleLabel.text = title
        let bodyLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.ink, lines: 0, alignment: .natural, lineBreakMode: .byTruncatingTail)
        bodyLabel.attributedText = body
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(bodyLabel)
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: container.topAnchor),
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            bar.widthAnchor.constraint(equalToConstant: 3),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: BearySpace.compactInset),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -BearySpace.compactInset),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -BearySpace.compactInset),
        ])
        return (container, bodyLabel)
    }

    func pastSelfMetaLabel() -> UILabel {
        let labelValue = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0, alignment: .natural, lineBreakMode: .byTruncatingTail)
        return labelValue
    }

    func pastSelfDeliverySection(chainId: String, messages: [PastSelfMessage], latestDelivered: PastSelfMessage, origin: Entry?, visibility: PastSelfContentVisibility, isAnswered: Bool, waiting: PastSelfMessage?) -> UIView {
        let section = UIStackView()
        section.translatesAutoresizingMaskIntoConstraints = false
        section.axis = .vertical
        section.spacing = 10 // beary-lint: allow
        // 推送头：compare 图标（待注册时为占位标注）+ 送达日期。
        let headerRow = UIStackView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.axis = .horizontal
        headerRow.spacing = BearySpace.sm
        headerRow.alignment = .center
        headerRow.addArrangedSubview(PastSelfIconView(imagesetName: "icon_compare", pointSize: 20))
        let headerLabel = pastSelfMetaLabel()
        headerLabel.text = String(format: NSLocalizedString("pastself.delivered_header", comment: ""), pastSelfDisplayDate(latestDelivered.deliverOn))
        headerRow.addArrangedSubview(headerLabel)
        section.addArrangedSubview(headerRow)
        // 原篇已删：整节只留占位，不渲染原篇正文与留话内容（存储行保留，
        // 回收站恢复后原篇重回语料，串自动重现）。
        if visibility == .deleted {
            let deletedRow = UIStackView()
            deletedRow.translatesAutoresizingMaskIntoConstraints = false
            deletedRow.axis = .horizontal
            deletedRow.spacing = BearySpace.sm
            deletedRow.alignment = .center
            let trashView = UIImageView(image: BearyIconImages.image(named: "icon_trash", pointSize: 20))
            trashView.translatesAutoresizingMaskIntoConstraints = false
            trashView.tintColor = BearyColors.gray
            deletedRow.addArrangedSubview(trashView)
            let deletedLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.sectionTitleFont(), color: BearyColors.ink, alignment: .natural, lineBreakMode: .byTruncatingTail)
            deletedLabel.text = NSLocalizedString("pastself.origin_deleted", comment: "")
            deletedRow.addArrangedSubview(deletedLabel)
            section.addArrangedSubview(deletedRow)
            let deletedNote = pastSelfMetaLabel()
            deletedNote.text = NSLocalizedString("pastself.conversation_hidden_note", comment: "")
            section.addArrangedSubview(deletedNote)
            return section
        }
        // 并排对照：左边去年原篇、右边今年留话。AX 大字号切单列
        // （与统计格同一阈值，UI133 N2），字号档变化时由
        // updatePastSelfSideRowsLayout 复核。
        let sideRow = UIStackView()
        sideRow.translatesAutoresizingMaskIntoConstraints = false
        sideRow.accessibilityIdentifier = "pastSelfSideRow"
        let singleColumn = traitCollection.preferredContentSizeCategory >= .accessibilityMedium
        sideRow.axis = singleColumn ? .vertical : .horizontal
        sideRow.spacing = 10 // beary-lint: allow
        sideRow.distribution = singleColumn ? .fill : .fillEqually
        sideRow.alignment = singleColumn ? .fill : .top
        let originDate = origin.map { personalDateString(timestampMs: $0.createdAt) }
        let originBody = origin.map { personalExcerptAttributed(entry: $0, limit: 200, font: BearyDynamicType.captionFont()) } ?? NSAttributedString(string: "")
        let originText = originBody.length == 0 ? (origin.map { personalTitleAttributed(entry: $0, font: BearyDynamicType.captionFont()) } ?? NSAttributedString(string: "")) : originBody
        // 外层括号只为让标题行与原行逐字节一致：存量文案不动，
        // i18n-guard 只扫新增行，右栏「今年留话」行同款未动。
        let originColumn = (pastSelfSideColumnWithBodyLabel(
            title: String(format: NSLocalizedString("pastself.origin_title", comment: ""), originDate ?? ""), body: originText, barColor: BearyColors.gray))
        sideRow.addArrangedSubview(originColumn.view)
        // 去年原篇栏的 [gif:] 动图：UILabel 附件只剩首帧，覆盖层逐帧播；
        // 右栏今年留话没有图片 key，不配。单节重建（回前台复核原位换节）
        // 时先清掉旧覆盖视图再绑新 label，防旧视图串位到新节。
        let originGIFOverlay = pastSelfOriginGIFOverlays[chainId] ?? BearyInlineGIFOverlay()
        pastSelfOriginGIFOverlays[chainId] = originGIFOverlay
        originGIFOverlay.clear()
        originGIFOverlay.attach(to: originColumn.bodyLabel, gifKeys: origin?.images ?? [])
        let writtenDate = pastSelfDisplayDate(PastSelfLogic.localDateString(fromMs: latestDelivered.createdAtMs, calendar: Self.beijingCalendar))
        let deliveredParagraph = NSMutableParagraphStyle()
        deliveredParagraph.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
        sideRow.addArrangedSubview(pastSelfSideColumn(
            title: String(format: NSLocalizedString("pastself.reply_title", comment: ""), writtenDate), body: BearyText.inlineAttributedText(from: latestDelivered.body, font: BearyDynamicType.captionFont(), color: BearyColors.ink, paragraphStyle: deliveredParagraph, dark: traitCollection.userInterfaceStyle == .dark), barColor: BearyColors.gray)) // beary-lint: allow
        section.addArrangedSubview(sideRow)
        // 年份链：原篇年 + 每条留话的送达年（已撤回行已在 liveChainMessages 里排除）。
        var chainParts: [String] = []
        if let createdAt = origin?.createdAt {
            let year = Self.beijingCalendar.component(.year, from: Date(millisecondsSince1970: createdAt))
            chainParts.append(String(format: NSLocalizedString("pastself.chain_origin", comment: ""), year))
        }
        for message in messages {
            chainParts.append(String(format: NSLocalizedString("pastself.chain_message", comment: ""), String(message.deliverOn.prefix(4))))
        }
        if !chainParts.isEmpty {
            let chainLabel = pastSelfMetaLabel()
            chainLabel.text = chainParts.joined(separator: " → ")
            section.addArrangedSubview(chainLabel)
        }
        // 下方动作：未回过 → 「再回一句」；已回过 → 明年见提示，不再出按钮。
        if isAnswered, let waiting = waiting {
            let answeredNote = pastSelfMetaLabel()
            // 同上，未获同步确认时标明等待同步。
            answeredNote.text = String(format: NSLocalizedString("pastself.answered.note_format", comment: ""), pastSelfYearWord(for: waiting.deliverOn), pastSelfDisplayMonthDay(waiting.deliverOn)) + (waiting.localOnly && !waiting.deviceSynced ? NSLocalizedString("pastself.answered.local_only", comment: "") : "")
            section.addArrangedSubview(answeredNote)
        } else if pastSelfReplyingChainId == chainId {
            // 09：按 chainId 复用输入框——服务端回包重建各节时不再新建
            // （新建会丢焦点与选区）；复用时只在草稿真变了时重设 text，
            // 避免重设扰动光标。焦点与选区由 renderPastSelfDelivery 在
            // 重建前后恢复。
            let compose: PastSelfComposeView
            if let cached = pastSelfReplyComposeViews[chainId] {
                compose = cached
            } else {
                compose = PastSelfComposeView(placeholder: NSLocalizedString("pastself.reply_placeholder", comment: ""))
                pastSelfReplyComposeViews[chainId] = compose
            }
            compose.accessibilityIdentifier = chainId
            let draft = pastSelfReplyDrafts[chainId] ?? ""
            if compose.text != draft {
                compose.text = draft
            }
            compose.onTextChange = { [weak self] text in
                self?.pastSelfReplyDrafts[chainId] = text
            }
            section.addArrangedSubview(compose)
            let buttonsRow = UIStackView()
            buttonsRow.translatesAutoresizingMaskIntoConstraints = false
            buttonsRow.axis = .horizontal
            buttonsRow.spacing = 10 // beary-lint: allow
            let submitButton = BearyButton.make(style: .primaryPill(.ink), title: NSLocalizedString("pastself.reply_button", comment: ""))
            submitButton.translatesAutoresizingMaskIntoConstraints = false
            submitButton.accessibilityIdentifier = chainId
            submitButton.addAction(UIAction { [weak self, weak submitButton] _ in guard let submitButton else { return }; self?.pastSelfReplySubmit(chainId: chainId, sender: submitButton) }, for: .touchUpInside)
            submitButton.bearyAddPressFeedback()
            let cancelButton = BearyButton.make(style: .secondaryOutline(.regular), title: NSLocalizedString("common.cancel", comment: ""))
            cancelButton.translatesAutoresizingMaskIntoConstraints = false
            cancelButton.accessibilityIdentifier = chainId
            cancelButton.addAction(UIAction { [weak self] _ in self?.pastSelfReplyCancel(chainId: chainId) }, for: .touchUpInside)
            cancelButton.bearyAddPressFeedback()
            buttonsRow.addArrangedSubview(submitButton)
            buttonsRow.addArrangedSubview(cancelButton)
            // UI 审查二轮 A10：固定 44 改最小 44＋竖向内边距，大字号随字长高；
            // 默认 intrinsic（16pt 行高约 20＋上下 sm）小于 44，视觉不变。
            submitButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.sm, left: BearySpace.lg, bottom: BearySpace.sm, right: BearySpace.lg)
            cancelButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.sm, left: BearySpace.lg, bottom: BearySpace.sm, right: BearySpace.lg)
            NSLayoutConstraint.activate([
            ])
            section.addArrangedSubview(buttonsRow)
        } else {
            let replyButton = BearyButton.make(style: .primaryPill(.ink), title: NSLocalizedString("pastself.reply_button", comment: ""))
            replyButton.translatesAutoresizingMaskIntoConstraints = false
            replyButton.accessibilityIdentifier = chainId
            replyButton.addAction(UIAction { [weak self] _ in self?.pastSelfReplyTapped(chainId: chainId) }, for: .touchUpInside)
            replyButton.bearyAddPressFeedback()
            section.addArrangedSubview(replyButton)
            replyButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.sm, left: BearySpace.lg, bottom: BearySpace.sm, right: BearySpace.lg)
            NSLayoutConstraint.activate([
            ])
        }
        return section
    }

    func pastSelfReplyTapped(chainId: String) {
        guard !chainId.isEmpty else { return }
        pastSelfReplyingChainId = chainId
        renderPastSelf(visible: pastSelfVisibleEntries())
        // 点按后把输入框滚进视口并聚焦：卡在滚动层里，输入框长高后
        // 可能落在折叠线下，不滚不聚焦会像按钮点不了。
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let compose = self.pastSelfReplyComposeViews[chainId], compose.window != nil else { return }
            let rect = compose.convert(compose.bounds, to: self.moduleScrollView)
            self.moduleScrollView.scrollRectToVisible(rect.insetBy(dx: 0, dy: -BearySpace.lg), animated: true)
            compose.textView.becomeFirstResponder()
        }
    }

    func pastSelfReplyCancel(chainId: String) {
        // r25-46：同留话输入取消——无内容直接收起，有内容先确认再清草稿。
        guard !chainId.isEmpty else {
            pastSelfReplyingChainId = nil
            renderPastSelf(visible: pastSelfVisibleEntries())
            return
        }
        let draft = pastSelfReplyDrafts[chainId] ?? ""
        guard !draft.trimmed.isEmpty else {
            pastSelfReplyDrafts[chainId] = nil
            pastSelfReplyingChainId = nil
            renderPastSelf(visible: pastSelfVisibleEntries())
            return
        }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("pastself.discard_title", comment: ""), message: NSLocalizedString("pastself.discard_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.recover.discard", comment: ""), style: .destructive) { [weak self] in
                guard let strongSelf = self else { return }
                strongSelf.pastSelfReplyDrafts[chainId] = nil
                strongSelf.pastSelfReplyingChainId = nil
                strongSelf.renderPastSelf(visible: strongSelf.pastSelfVisibleEntries())
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.new_blank.keep_writing", comment: ""), style: .cancel),
        ])
    }

    func pastSelfReplySubmit(chainId: String, sender: UIView) {
        guard !chainId.isEmpty,
              let store = pastSelfStore() else { return }
        // 开发者模式模拟送达卡：假串的回复不写库（假留话只在内存里）。
        if BearyDevPreviewState.pastSelfDeliveryPreview,
           let fakeChainId = BearyDevPreviewState.fakePastSelfChainId,
           chainId == fakeChainId {
            BearyToast.show(in: view, message: NSLocalizedString("pastself.preview_cannot_reply", comment: ""))
            return
        }
        let text = (pastSelfReplyDrafts[chainId] ?? "").trimmed
        guard !text.isEmpty else {
            BearyHaptics.rejectionWarning()
            pastSelfDenyShake(sender)
            BearyToast.show(in: view, message: NSLocalizedString("pastself.write_first", comment: ""))
            return
        }
        guard text.count <= PastSelfLogic.maxBodyLength else {
            BearyHaptics.rejectionWarning()
            pastSelfDenyShake(sender)
            BearyToast.show(in: view, message: NSString.localizedStringWithFormat(NSLocalizedString("pastself.max_length", comment: "") as NSString, PastSelfLogic.maxBodyLength) as String)
            return
        }
        let originDeviceOnly = pastSelfVisibleEntries().first { $0.id == chainId }?.isDeviceOnly ?? false
        guard let message = store.add(originEntryId: chainId, body: text, createdAtMs: pastSelfNowMs(), calendar: Self.beijingCalendar, originDeviceOnly: originDeviceOnly) else {
            BearyHaptics.rejectionWarning()
            pastSelfDenyShake(sender)
            // 审计登录杂项：同上，等待中超限时只提示、不清回复态与草稿。
            if store.lastRejection == .waitingCapped {
                BearyToast.show(in: view, message: NSLocalizedString("pastself.full_200", comment: ""))
                return
            }
            // 审计新一轮 05：本地存储读不出来，旧留话还保留着，先别写新的。
            if store.lastRejection == .storeCorrupt {
                BearyToast.show(in: view, message: NSLocalizedString("pastself.unreadable", comment: ""))
                return
            }
            pastSelfReplyingChainId = nil
            pastSelfReplyDrafts[chainId] = nil
            renderPastSelf(visible: pastSelfVisibleEntries())
            return
        }
        pastSelfReplyingChainId = nil
        pastSelfReplyDrafts[chainId] = nil
        // 同上：裁剪发生时给一次提示，旧留话仍在服务端；计数在 add 刚返回时
        // 立刻读走，后续的创建回包还会走 save，读晚了计数会被清零。
        let trimmed = store.takeTrimmedCount()
        pastSelfPushCreate(message)
        BearyPastSelfSync.shared.noteLocalChange(accountId: viewerUserIdValue ?? SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId)
        BearyHaptics.publishSuccess()
        if trimmed > 0 {
            BearyToast.show(in: view, message: NSLocalizedString("pastself.kept_recent_200", comment: ""))
        } else {
        }
        // 本地通知：续一年留话排一条新送达日早上 9:00 的提醒。
        BearyLocalNotifications.shared.refreshAll(force: true)
        renderPastSelf(visible: pastSelfVisibleEntries())
    }
}
