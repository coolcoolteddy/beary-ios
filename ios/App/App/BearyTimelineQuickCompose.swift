import UIKit

// O-2 拆分：时间线写一笔键盘处理／写一笔发布（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

extension BearyTimelineViewController {

    // MARK: - 写一笔键盘处理（v14 改版）


    /// 键盘升起：底部内边距顶起键盘高（减安全区底），速写器聚焦时把
    /// 写一笔行滚入可见区（速写器在当日面板首行，frame 经 convert
    /// 换算到表坐标后用 contentOffset 直设）；只在速写器聚焦时顶，
    /// 其他输入源（如搜索）不抢。
    @objc func handleKeyboardWillShow(_ note: Notification) {
        guard inlineComposerFocused,
              let frameValue = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        let keyboardHeight = frameValue.cgRectValue.height
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? BearyMotion.normal
        let curveRaw = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue ?? Int(UIView.AnimationOptions.curveEaseOut.rawValue)
        let options = UIView.AnimationOptions(rawValue: UInt(curveRaw << 16))
        let bottomInset = max(keyboardHeight - view.safeAreaInsets.bottom, 0)
        UIView.animate(withDuration: duration, delay: 0, options: options, animations: {
            self.tableView.contentInset.bottom = bottomInset
            self.tableView.scrollIndicatorInsets.bottom = bottomInset
        }, completion: nil)
        // 速写器在当日面板首行：键盘升起后把它滚到键盘上方可见区。
        let composerFrame = inlineComposer.convert(inlineComposer.bounds, to: tableView)
        let visibleBottom = tableView.bounds.height - bottomInset
        if composerFrame.maxY > visibleBottom {
            var offset = tableView.contentOffset
            offset.y += composerFrame.maxY - visibleBottom + 12
            tableView.setContentOffset(offset, animated: true)
        }
    }

    @objc func handleKeyboardWillHide(_ note: Notification) {
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? BearyMotion.normal
        let curveRaw = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue ?? Int(UIView.AnimationOptions.curveEaseOut.rawValue)
        let options = UIView.AnimationOptions(rawValue: UInt(curveRaw << 16))
        UIView.animate(withDuration: duration, delay: 0, options: options, animations: {
            self.tableView.contentInset.bottom = 0
            self.tableView.scrollIndicatorInsets.bottom = 0
        }, completion: nil)
    }

    // MARK: - 写一笔发布（v14 改版）


    /// 速写器日期同步：选中日、该天有无日记、是否未来日（锁输入）。
    /// 漏斗：selectDay（两处）＋fetchDayEntries 回包（成功/失败）＋首屏初建。
    func updateInlineComposerDay() {
        let key = selectedDayKey
        var isFuture = false
        if let key = key {
            let parts = key.split(separator: "-")
            if parts.count == 3,
               let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
               let todayNumber = BearyBeijingDay.todayNumber(),
               let dayNumber = BearyBeijingDay.dayNumber(year: year, month: month, day: day) {
                isFuture = dayNumber > todayNumber
            }
        }
        inlineComposer.updateDay(selectedDayKey: key, hasEntries: !dayEntries.isEmpty, isFuture: isFuture)
    }

    /// 写一笔行显隐（2026-12-01 Li 定：游客态隐藏写日记入口）。
    /// 口径与容器 FAB 一致（isComposeEntryAllowedByLoginState 的同款判断，
    /// 本地免登（2026-12-07 Li 定）：写一笔行常显——未登录也能写日记，
    /// 草稿存本地 -1 桶；发布仍走服务端，编辑器内发布时未登录会走登录门。
    /// 写一笔行在当日面板占 1 行，显隐即增/删该行：分区已建起时
    /// 重载面板分区；分区尚未建起（未选日）时只改标志，后续建分区即按新态行数渲染。
    func updateInlineComposerVisibility() {
        let shouldShow = true
        guard shouldShow != composerRowVisible else { return }
        // 行数快照：显隐翻转前当日面板分区的已渲染行数（条目数＋旧写一笔行），
        // 供分区重载核对——/me 回包等异步回调里翻转时，若当日回包／删帖批
        // 更新还没落定，直接 reloadSections(面板分区）会 Invalid number of rows。
        let oldPanelRowCount = dayEntries.count + composerRowCount
        composerRowVisible = shouldShow
        guard selectedDayKey != nil, tableView.numberOfSections > 0 else { return }
        if !reloadDayPanelSectionIfRenderedMatches(oldRowCount: oldPanelRowCount, with: .none) {
            tableView.reloadData()
        }
    }

    /// 写一笔行高度重算：速写器内容变高（多行文字／发布行展开）时，
    /// 以 begin/endUpdates 重算自动行高（旧口径 refreshHeaderHeight
    /// 随速写器移出表头而废止）。
    func refreshComposerRowHeight() {
        guard composerRowVisible, selectedDayKey != nil, tableView.numberOfSections > 0 else { return }
        tableView.beginUpdates()
        tableView.endUpdates()
    }

    /// 账号变化（登录／退出／切号）时重算速写器显隐（见 updateInlineComposerVisibility）。
    @objc func handleUserChanged() {
        updateInlineComposerVisibility()
        inlineComposer.handleAccountChanged()
    }

    /// 图片排版切档：重载各行，configure 按新档排版图片区（行高自动重算）。
    @objc func handleImageLayoutChanged() {
        tableView.reloadData()
    }

    /// 写一笔发布：快照字段顺序照抄编辑器 makePublishSnapshot；date 只在
    /// 选中日非今天时填 YYYY-MM-DD，今天填 nil 走旧口径；visibility 私密；
    /// 标题/心情/天气不填（正文里的 [mood:]/[gif:] 内联记号由服务端渲染口径
    /// 处理）；发布中心 pill 负责失败重试；成功回包清空速写器并刷新当日
    /// 面板、日历圆点与统计行。
    func publishInlineComposer(_ draft: BearyInlineComposerDraft) {
        // authUnknown 不按游客落 -1 桶（与编辑器同口径）：身份
        // 未证实先 toast，文字与 clientReq 保留可重发。
        if SessionManager.shared.currentUser == nil, SessionManager.shared.authUnknown {
            inlineComposer.endPublishing(token: UUID())
            showTimelineToast(message: NSLocalizedString("common.network_unstable", comment: ""))
            return
        }
        // 幂等键认速写器保留的那枚：失败后原样重发复用同一
        // clientReq，本地 upsert 同 id 替换、不重复两篇。
        let clientReq = draft.clientReq
        // 快照账号归一（片1）：游客 origin=nil、accountId=-1
        // 显式、localBucket=true 走本地发布；登录态原样。
        let identity = BearyGuestPublishPolicy.snapshotIdentity(
            isLoggedIn: SessionManager.shared.isLoggedIn,
            currentAccountId: SessionManager.shared.currentUser?.id ?? BearyDraftStore.currentAccountId)
        var publishDate: String?
        if let key = draft.dayKey,
           let today = BearyBeijingDay.todayComponents(),
           key != BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day) {
            publishDate = key
        }
        let snapshot = PublishSnapshot(
            content: draft.text,
            weather: nil,
            temperature: nil,
            quoteId: draft.quoteId,
            published: 0,
            visibility: "private",
            title: nil,
            tags: draft.tags.isEmpty ? nil : draft.tags,
            date: publishDate,
            locationName: draft.location?.name,
            locationDistrict: draft.location?.district,
            locationLatitude: draft.location?.latitude,
            locationLongitude: draft.location?.longitude,
            locationCountry: draft.location?.country,
            locationRegion: draft.location?.region,
            locationCity: draft.location?.city,
            locationStreet: draft.location?.street,
            tzName: TimeZone.current.identifier,
            clientReq: clientReq,
            originAccountId: identity.originAccountId,
            draftId: nil,
            accountId: identity.accountId,
            imageLocalFiles: draft.imageLocalFiles,
            images: draft.images,
            localBucket: identity.localBucket
        )
        // publishToken 与内容指纹在点按瞬间定格：旧任务重试复用同一
        // token 与回调，在途标记与清框判定都认这一对，不认现值。
        let publishToken = UUID()
        let publishedFingerprint = BearyInlineComposerView.fingerprint(for: draft)
        let job = BearyPublishJob(
            snapshot: snapshot,
            images: draft.images,
            publishToken: publishToken,
            sourceAlreadyPublished: false,
            hostView: view,
            onPublished: { [weak self] _, _ in
                guard let self = self else { return }
                self.inlineComposer.endPublishing(token: publishToken)
                // 只在当前内容仍与本次发布快照一致时清框：失败后改了
                // 新文字、再点旧任务重试成功时，新文字保留不被清掉；
                // 改回原样指纹一致，照常清框。已换到别的日时只删
                // 发布那天的草稿（opt-A11）。
                self.inlineComposer.handlePublishSuccess(
                    dayKey: draft.dayKey, accountId: draft.accountId,
                    publishedFingerprint: publishedFingerprint)
                self.showTimelineToast(message: NSLocalizedString("timeline.toast.published", comment: ""))
                self.invalidateStatsLine()
                if identity.localBucket {
                    // 游客本地发布成功：从 -1 桶本地重读，不走
                    // 服务端拉取（必 401 且看不到刚发的篇）。
                    self.refreshGuestLocalAfterPublish()
                } else {
                    self.fetchCalendarMonthsForCurrentView()
                    if let key = self.selectedDayKey {
                        self.fetchDayEntries(key: key, clear: false)
                    }
                    self.reloadTimeline()
                }
            },
            onRequireLogin: { [weak self] in
                self?.onRequireLogin?()
            },
            onOpenDraft: nil,
            onFailed: { [weak self] in
                // 失败只摘本任务的在途标记，文字与图片留在速写器里
                // 可改可重发；不走 reset()（那是成功清框）。
                // 失败原因由发布中心 pill／toast 说。
                self?.inlineComposer.endPublishing(token: publishToken)
            },
            onStarted: { [weak self] in
                // 首次发布与旧任务重试同路起跑：置发布中，发布钮被拦，
                // 不再生成新 clientReq 重复发布；终态由
                // onPublished／onFailed 摘标记。
                self?.inlineComposer.beginPublishing(token: publishToken)
            }
        )
        // 游客走本地发布、登录态走服务端三条路（start() 内另
        // 有防御分流兜底）。本地路失败经 onFailed 摘在途标记，
        // 文字保留、同一 clientReq 可重发，不灰死。
        let started = BearyGuestPublishPolicy.usesLocalPublish(deviceOnly: snapshot.deviceOnly, localBucket: snapshot.localBucket)
            ? BearyPublishCenter.shared.publishLocalOnly(job: job)
            : BearyPublishCenter.shared.start(job: job)
        if !started {
            // 同 key 已有在途任务被拒收：摘本 token 复位（onStarted
            // 未调、门里无此 token 时无操作），别让速写器永久灰死，
            // 也不误清其他在途任务的发布中状态。
            inlineComposer.endPublishing(token: publishToken)
        }
    }

}
