import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText

// O-2 拆分：编辑器草稿（自 BearyComposerViewController.swift 纯搬移，零行为变化）

extension BearyComposerViewController {

    // MARK: - 编辑模式回填（只读原值，不碰草稿）


    /// C12／功能本地化补审 2：quote 体缺失（quote 为空但有 quoteId、
    /// 或 quote 有 id 无正文）时本机先行——先查本机桶重建引用体，
    /// 查不到保留 quoteId 占位（暂时看不到行），不禁保存、不强制
    /// fetchEntry；只有 Beary 云路线才后台补拉单篇填体，失败仍留
    /// 占位，保存时保留原 quoteId（见 commitEditSave）。
    func setupEditContent() {
        guard let entry = editingEntry else { return }
        // 面板现为通顶底 sheet，回填直接写编辑器（顶栏无标题，2026-12-14 删）。
        // 正文/标题/心情/天气只首次回填：补拉二次调用 setupEditContent 时用户可能已在
        // 加载期间改过，补拉在途输入未冻结（见 refreshPublishingInputFreeze），无条件重填
        // 会把手改静默盖回服务端旧值；与气温/位置/@ 的 editQuoteFetchAttempted 守卫同款口径。
        if !editQuoteFetchAttempted {
            // 内联图预填：先从 entry.images 里分出内联图片键（只进 inlineGifKeys，
            // 不进图片条；[gif:] 记号引用的才是内联图，见 BearyGIF.isInlineImageKey），
            // 再 setBody/setHeadline——否则首渲时 [gif:] 解析不到 key。
            // 补拉二次调用不重置（用户可能已在加载期间增删自定义图）。
            inlineGifKeys = (entry.images ?? []).filter { BearyGIF.isInlineImageKey($0, content: entry.content ?? "", title: entry.title ?? "") }
            for key in inlineGifKeys { prefetchGIFFirstFrame(key: key) }
            setBodyAttributedText(entry.content)
            applyBodyLineHeight()
            // 109：编辑回填标题进新输入框（编辑永久可改）；无标题时字段留空。
            // 无标题时字段留空。
            setHeadlineText(entry.title)
            // 快照恢复进编辑器：以快照文字覆盖首次回填（只标题＋正文；心情/
            // 天气/位置/图片仍用原文，恢复只恢复文字）。只在首次回填跑，
            // 补拉二次调用不重填、不盖用户在加载期间的手改；用后即清。
            if let restored = restoredSnapshotText {
                restoredSnapshotText = nil
                setBodyAttributedText(restored.content)
                applyBodyLineHeight()
                setHeadlineText(restored.title)
            }
            selectedWeather = entry.weather
            // 标签完整版（2026-11-18）：编辑回填标签列，同时拍原快照（PUT 比对用）。
            selectedTags = entry.tags ?? []
            originalTags = selectedTags
        }
        // 气温只首次回填：补拉二次调用 setupEditContent 时用户可能已在加载
        // 期间手改气温，无条件重填会把手改静默盖回服务端旧值；与正文/标题/
        // 心情/天气/位置/@ 的 editQuoteFetchAttempted 守卫同款口径。
        if !editQuoteFetchAttempted {
            selectedTemperature = entry.temperatureC
        }
        refreshSelectedChips()
        refreshTagsRow()
        // 批 E：编辑回填位置（首次回填才以服务端原值为准；补拉二次调用时用户可能已改选，
        // 不覆盖——与 @ 的 editQuoteFetchAttempted 守卫同款口径）。
        if !editQuoteFetchAttempted {
            let editLocation = DiaryLocation(entry: entry)
            originalLocation = editLocation.isEmpty ? nil : editLocation
            selectedLocation = originalLocation
        }
        refreshMetaRow()
        // 编辑无已存天气时自动取当地天气（见 autoFillWeatherIfNeeded；有已存天气不重取）。
        autoFillWeatherIfNeeded()
        let quoteBodyMissing: Bool
        if let quote = entry.quote {
            quoteBodyMissing = quote.id != nil && quote.content == nil
        } else {
            quoteBodyMissing = entry.quoteId != nil
        }
        // 本机先行（补审 2）：引用体缺失一律先查本机桶（游客／
        // 只留本机／待同步／登录态同口径），命中即本地重建；
        // 查不到保留 quoteId 占位（暂时看不到行＋移除入口），
        // 不禁保存——占位 id 与原 quoteId 相同，未主动清时
        // commitEditSave 原样保留。只有 Beary 云路线才后台
        // 补拉填体（allowsBearyServerSync，非云路线服务器
        // 无此 id 或不该直连，补拉只会误锁保存）。
        if quoteBodyMissing, let quoteId = entry.quoteId ?? entry.quote?.id {
            if let localQuote = localQuoteEntry(quoteId: quoteId),
               let content = localQuote.content {
                lockedQuote = SelectedQuote(entryId: quoteId, content: content, createdAt: localQuote.createdAt, authorName: localQuote.authorName, authorAvatar: localQuote.authorAvatar, authorId: localQuote.authorId, isMine: localQuote.isMine, authorHandle: localQuote.authorHandle, images: localQuote.images ?? [], isPublic: localQuote.isPublic == true, publishAt: localQuote.publishAt, imgDims: localQuote.imgDims, isDeleted: false, visibility: localQuote.visibility)
            } else {
                lockedQuote = SelectedQuote(entryId: quoteId, content: "", createdAt: nil, authorName: nil, authorAvatar: nil, authorId: nil, isMine: nil, authorHandle: nil, images: [], isPublic: nil, publishAt: nil, imgDims: nil, isDeleted: false, isUnavailable: true)
                if !editQuoteFetchAttempted, !entry.isDeviceOnly,
                   let entryId = entry.id, !entryId.isEmpty,
                   let accountId = composerOriginAccountId ?? SessionManager.shared.currentUser?.id,
                   BearySyncRouter.allowsBearyServerSync(accountId: accountId) {
                    editQuoteFetchAttempted = true
                    fetchEditEntryForMissingQuote(entryId: entryId)
                }
            }
        }
        if let quote = entry.quote, let quoteId = quote.id, let content = quote.content {
            // 内容为空的引用 = 已删（服务端 gone 只剩 id，网页版同款：已删引用不回填，保存时即丢弃）。
            // 审计 2026-11-02 第十节：编辑锁定同样走公开态。
            lockedQuote = SelectedQuote(entryId: quoteId, content: content, createdAt: quote.createdAt, authorName: quote.authorName, authorAvatar: quote.authorAvatar, authorId: quote.authorId, isMine: quote.isMine, authorHandle: quote.authorHandle, images: quote.images ?? [], isPublic: quote.isEffectivelyPublic, publishAt: nil, imgDims: nil, isDeleted: false, visibility: quote.visibility)
        }
        refreshQuoteSection()
        refreshToolStrip()
        refreshStatusRowVisibility()
        // 2026-11-14（132 真机）：编辑回填按 key 去重后追加——补拉二次调用
        // setupEditContent 时图片回填段无守卫（正文/心情等段有 editQuoteFetchAttempted
        // 守卫），重复回填会把同一张图插两遍，条里看起来像“编辑一次多一张图”；
        // PUT 虽经服务端 ownImages 去重不落库，但条里重复项本身即错，去重后
        // 回填幂等，重复调用也不再多项。
        var seenImageKeys = Set(imageItems.compactMap { $0.key })
        for key in entry.images ?? [] where key.nonBlank != nil {
            // 内联图不进图片条（只进 inlineGifKeys，见上），否则条里会多一张静态图。
            guard BearyGIF.isInlineImageKey(key, content: entry.content ?? "", title: entry.title ?? "") == false else { continue }
            guard !seenImageKeys.contains(key) else { continue }
            seenImageKeys.insert(key)
            let item = createImageItem(localImage: nil, key: key, uploading: false, localFile: nil, failed: false)
            // 编辑回填带实况：原图实况 key 随项带回，不动的图 PUT 时原样
            // 发回 live_videos；删图/裁剪会清掉对应项，PUT 映射随之变。
            item.liveVideoKey = entry.liveVideos?[key]
            insertImageItem(item)
            if let url = BearyImageURLs.imageURL(key: key, thumb: true) {
                // B3-2：图片条单项 84×84，下采样到显示尺寸。
                item.imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 84 * UIScreen.main.scale)
            }
        }
        // 编辑回填视频：原篇有 video_key 即建已上传项；用户已移除时
        // 不再加回（editVideoRemoved），重复回填也不多建一项。
        if !editVideoRemoved, videoItem == nil {
            fillVideoItemFromEntry(entry)
        }
        // 编辑回填录音：原篇在语音库里有文件即建项；用户已移除时
        // 不再加回（editVoiceRemoved），重复回填也不多建一项。
        if !editVoiceRemoved, voiceItem == nil {
            fillVoiceItemFromEntry(entry)
        }
        // 文件附件回填（只跑一次：setupEditContent 可能二次调用，二次回填会把
        // 已删的附件从 meta.json 重新加回来；与图片回填同款按 id 幂等）。
        // 原列在此拍下，保存成功后按终态与原列比对提交（见 commitEditAttachments）。
        if !editAttachmentsBackfilled, let entryId = entry.id, !entryId.isEmpty {
            editAttachmentsBackfilled = true
            var seenAttachmentIds = Set(attachmentItems.map { $0.id })
            for item in BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId) {
                guard !seenAttachmentIds.contains(item.id) else { continue }
                seenAttachmentIds.insert(item.id)
                attachmentItems.append(item)
            }
            originalAttachments = attachmentItems
            refreshAttachmentRow()
        }
        refreshImageStripVisibility()
        updateTextViewHeight()
        // 扫一遍同款（4c）：补拉单篇后的第二次回填是 viewDidLoad 之后唯一的正文
        // 填充点，此前不调 updatePublishState，保存钮会留在空态灰直到用户输入。
        updatePublishState()
        // 审计四轮增量 09：回填完成后查一次编辑检查点（引用缺失补拉时提前
        // return，钩子只在完整回填后跑；每实例只弹一次见 maybeOfferEditCheckpointRestore）。
        // 只留本机（数据层）：编辑进入时按条目值承接状态，编辑页无开关
        // 可改（2026-12-13 入口挪到卡片 ••• 隐私流程）；已是只留本机
        // 的篇保存仍只存本地，关回去走隐私流程。
        composerDeviceOnly = entry.isDeviceOnly
        maybeOfferEditCheckpointRestore()
    }

    /// 本机桶查被引篇（媒体迁移片4／补审 2）：引用体先查
    /// 本机日文件，不走服务端；原账号桶与本地桶都查（单桶
    /// 口径下被引篇可能落在任一桶），同 id 取 updatedAt
    /// 较大者；坏日跳过不整查失败（loadReadableEntries）。
    /// 查不到回 nil，调用方保留 quoteId 占位、保存不误清。
    func localQuoteEntry(quoteId: String) -> Entry? {
        var accountIds: [Int] = []
        if let origin = isGuestLocalEdit ? SessionManager.localAccountId : (composerOriginAccountId ?? BearyDraftStore.currentAccountId) {
            accountIds.append(origin)
        }
        if !accountIds.contains(SessionManager.localAccountId) {
            accountIds.append(SessionManager.localAccountId)
        }
        let hits = accountIds.compactMap {
            BearyEntrySyncStore.loadReadableEntries(accountId: $0, byIds: [quoteId])?.first
        }
        return hits.max { ($0.updatedAt ?? 0) < ($1.updatedAt ?? 0) }
    }

    /// 编辑回填后台补拉单篇（仅 Beary 云路线，见 setupEditContent
    /// 的 allowsBearyServerSync 门）：补审 2 起不锁保存——占位
    /// quoteId 已在 lockedQuote，保存照常保留原引用；成功后以
    /// 新 entry 重填引用体（setupEditContent 二次调用，
    /// editQuoteFetchAttempted 仍为 true，正文/标题/心情/天气/
    /// 气温/位置/@ 守卫不变，不覆盖用户手改）；失败静默留占位，
    /// 不置失败态、不 toast。回包时用户已清／换引用则整单丢弃，
    /// 不复活已清引用。
    func fetchEditEntryForMissingQuote(entryId: String) {
        let placeholderQuoteId = lockedQuote?.entryId
        editQuoteFetchInFlight = true
        BearyAPI.shared.fetchEntry(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.editQuoteFetchInFlight = false
                guard !self.editQuoteClearedByUser,
                      self.lockedQuote?.entryId == placeholderQuoteId,
                      self.lockedQuote?.isUnavailable == true else { return }
                if case .success(let fetched) = result {
                    self.editQuoteFetchFailed = false
                    self.editingEntry = fetched
                    self.editBaselineUpdatedAt = fetched.updatedAt
                    self.setupEditContent()
                }
            }
        }
    }

    /// 用户手动改引用（选篇／取消／移除）时，检查点引用重试即作废：失败态
    /// 与待重试 id 一并复位——失败的旧篇已不在局内，不再禁发、不再重试拉回。
    /// 只在编辑态清（两旗标本就是编辑回填／检查点恢复专用）。
    func clearPendingCheckpointQuoteRetry() {
        guard isEditMode else { return }
        pendingCheckpointQuoteId = nil
        editQuoteFetchFailed = false
        updatePublishState()
    }

    /// 补拉失败行“重试”：只在失败态重拉，不碰其他编辑器功能；点击时若已在途
    /// （失败行在途暂隐，正常点按到不了这里）或已非编辑态，直接返回。
    /// #47：检查点引用换篇拉取失败后的重试只重拉该被引篇——旧口径重拉
    /// 被编日记会走 setupEditContent 全量回填（editQuoteFetchAttempted
    /// 在检查点恢复路径上从未立起），把检查点恢复的改动盖回服务端旧值，
    /// 防抖随后判不脏清掉检查点，换篇改动就丢了。
    @objc func didTapRetryEditQuoteFetch() {
        guard isEditMode, editQuoteFetchFailed, !editQuoteFetchInFlight else { return }
        if let quoteId = pendingCheckpointQuoteId {
            restoreCheckpointQuote(quoteId: quoteId)
            return
        }
        guard let entryId = editingEntry?.id, !entryId.isEmpty else { return }
        fetchEditEntryForMissingQuote(entryId: entryId)
    }

    /// 回填后原引用的 id（补审 2：引用体缺失时占位 id 即原
    /// id，改动判定按 id 比——没动过不误判脏，用户清掉／换
    /// 篇才算改动；quote 体为空不再把原 id 抹成 nil）。
    func originalQuoteId() -> String? {
        editingEntry?.quoteId ?? editingEntry?.quote?.id
    }

    /// 编辑期内的本地文件（本轮新选的图）：取消/保存成功后删本地文件，不留孤文件；
    /// 原日记的图 localFile 为 nil，不受影响。失败时不删，留着给重试用。
    /// P2-11：主线程只收文件名，删图走后台队列，不堵退场。
    func deleteEditLocalFiles() {
        let names = imageItems.compactMap { $0.localFile }
        BearyDraftImageStore.deletePairsIfUnreferencedAsync(names, forAccount: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
    }

    // MARK: - 草稿

    // P2：isEditDirty() 为死代码（无调用点），直接删除，不接入其比较口径。


    func scheduleDraftSave() {
        if todayMode { scheduleTodayAutoSave() }
        // 自动保存安静化（2026-12-22 Li 定）：输入期不显“保存中”，
        // 写盘慢过 400ms 才显形（见 saveDraftNow），快存全程不闪。
        // 5 秒上限：首次变脏起算，连打重置 400ms 防抖但不重置 5 秒，
        // 崩溃最多丢最后 5 秒。编辑检查点同口径。
        draftStatusHideWorkItem?.cancel()
        draftStatusHideWorkItem = nil
        if draftFirstDirtyAt == nil { draftFirstDirtyAt = Date() }
        let elapsed = Date().timeIntervalSince(draftFirstDirtyAt ?? Date())
        let delay = min(0.4, max(0.05, 5 - elapsed))
        if isEditMode {
            draftTimer?.invalidate()
            draftTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                guard let self = self else { return }
                self.draftTimer = nil
                self.draftFirstDirtyAt = nil
                self.saveEditCheckpointNow()
            }
            return
        }
        if isDraftExitSaving { return }
        draftTimer?.invalidate()
        draftTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.draftTimer = nil
            self.draftFirstDirtyAt = nil
            self.saveDraftNow()
        }
    }

    /// 慢保存才显“保存中…”：saveDraftNow 入队后 400ms 未完成才调。
    func showDraftSavingUI() {
        draftSavingShown = true
        draftStatusGroup.isHidden = false
        draftStatusIcon.image = BearyIconImages.image(named: "icon_refresh", pointSize: 15)
        draftStatusIcon.tintColor = BearyColors.gray
        draftStatusIcon.isHidden = false
        if draftStatusIcon.layer.animation(forKey: "bearyDraftSavingSpin") == nil {
            BearyIconMotion.startSpin(on: draftStatusIcon, duration: BearyIconMotion.spinDuration, key: "bearyDraftSavingSpin")
        }
        draftStatusLabel.text = NSLocalizedString("repeated.saving", comment: "")
        draftStatusLabel.textColor = BearyColors.deepBlueText
    }

    /// Y6：切语言换根前冲刷待保存草稿——与切后台同款路径（新建态 saveDraftNow／
    /// 编辑态 saveEditCheckpointNow）。换根会同步释放编辑器，deinit 只作废 timer
    /// 不落盘；必须在换根前调。写盘已入队 BearyDraftStore.ioQueue，调完即可换根，
    /// 不必等回调。
    func flushDraftBeforeLanguageChange() {
        flushDraftBeforeBackground()
    }

    /// 审计四轮 07：失活/入后台时立即冲刷一次未落盘的草稿——防抖 timer 只有
    /// 400ms，进程若在窗口内被终止，最后输入会丢。防抖本身不动，只在这里把
    /// 待触发的 timer 取消、直接调 saveDraftNow（已有串行队列＋原子写＋失败回传，
    /// 不重做保存链路）。后台执行时间不足时用后台任务兜底：保存完成（或系统
    /// 到期）即结束任务；版本未变说明冲刷后无新输入，不重复写盘。
    @objc func flushDraftBeforeBackground() {
        // 审计四轮增量 09：编辑模式不写草稿，但冲刷检查点（防最后 400ms
        // 窗口内切后台/被杀丢修改；与新建态同款后台任务兜底）。
        if isEditMode {
            flushEditCheckpointBeforeBackground()
            return
        }
        guard editorEditVersion != lastBackgroundFlushVersion, !backgroundFlushInFlight else { return }
        // 只记“最后成功持久化的版本”：保存前不推进标记，成功后才记下本次
        // 冲刷的版本；失败时标记不动，下次切后台再冲刷同一版本。
        let flushedVersion = editorEditVersion
        backgroundFlushInFlight = true
        draftTimer?.invalidate()
        draftTimer = nil
        if backgroundDraftTask == .invalid {
            backgroundDraftTask = UIApplication.shared.beginBackgroundTask(withName: "draft-flush") { [weak self] in
                guard let self = self else { return }
                self.backgroundFlushInFlight = false
                if self.backgroundDraftTask != .invalid {
                    UIApplication.shared.endBackgroundTask(self.backgroundDraftTask)
                    self.backgroundDraftTask = .invalid
                }
            }
        }
        saveDraftNow { [weak self] result in
            guard let self = self else { return }
            self.backgroundFlushInFlight = false
            if result.succeeded {
                self.lastBackgroundFlushVersion = flushedVersion
            }
            // 失败时标记不动（下次切后台重试）；失败红字已由 saveDraftNow
            // 经 draftStatusLevel 置 0 显示，回前台即见，无需另弹提示。
            if self.backgroundDraftTask != .invalid {
                UIApplication.shared.endBackgroundTask(self.backgroundDraftTask)
                self.backgroundDraftTask = .invalid
            }
        }
    }

    /// 编辑检查点入后台冲刷：取消防抖 timer、直接写一次检查点；版本未变
    /// 说明冲刷后无新输入，不重复写盘（与新建态 flush 同款守卫）。
    func flushEditCheckpointBeforeBackground() {
        guard editorEditVersion != lastBackgroundFlushVersion, !backgroundFlushInFlight else { return }
        let flushedVersion = editorEditVersion
        backgroundFlushInFlight = true
        draftTimer?.invalidate()
        draftTimer = nil
        if backgroundDraftTask == .invalid {
            backgroundDraftTask = UIApplication.shared.beginBackgroundTask(withName: "beary_edit_checkpoint_flush") { [weak self] in
                guard let self = self else { return }
                self.backgroundFlushInFlight = false
                if self.backgroundDraftTask != .invalid {
                    UIApplication.shared.endBackgroundTask(self.backgroundDraftTask)
                    self.backgroundDraftTask = .invalid
                }
            }
        }
        saveEditCheckpointNow { [weak self] succeeded in
            guard let self = self else { return }
            self.backgroundFlushInFlight = false
            if succeeded {
                self.lastBackgroundFlushVersion = flushedVersion
            } else {
                // 失败时标记不动（下次切后台重试）；编辑模式没有状态行可置红，
                // 记下来回前台时 toast 提示（见 presentBackgroundFlushFailureIfNeeded）。
                self.backgroundFlushFailed = true
            }
            if self.backgroundDraftTask != .invalid {
                UIApplication.shared.endBackgroundTask(self.backgroundDraftTask)
                self.backgroundDraftTask = .invalid
            }
        }
    }

    /// 后台冲刷失败的回前台提示：保存回调在后台触发时 toast 用户看不到，
    /// 只在编辑模式记下来（新建态失败已有失败红字状态行，不重复提示），
    /// 回前台时弹一次；继续编辑会经防抖重存检查点，提示只作告知。
    @objc func presentBackgroundFlushFailureIfNeeded() {
        guard backgroundFlushFailed else { return }
        backgroundFlushFailed = false
        showToast(message: NSLocalizedString("composer.edit_save_failed", comment: ""))
    }

    /// saveDraftNow 完成结果（主线程回调）。
    /// - succeeded：本次落盘是否成功。编辑模式走检查点（见 saveEditCheckpointNow），
    ///   检查点写成功/与原文一致无可写均记成功（无新输入待保存，关闭不拦）；
    ///   无内容删篇成功亦记成功；删篇失败、写盘失败、回读不到本篇均记失败。
    /// - hadPreviousSavedVersion：只在失败时用于文案区分——写盘前库里是否已有本篇旧版。
    ///   save 是原子写，失败时旧文件原样保留，故失败后回读仍命中本篇即等价于旧版在；
    ///   成功时该位恒真、无意义，调用方只在失败时读它。
    struct DraftSaveResult {
        let succeeded: Bool
        let hadPreviousSavedVersion: Bool
    }

    /// R14 P1-6：退出保存进行态开关（关闭／保留并新建两路共用）。
    /// 置位：待保存防抖计时器失效（退出保存调用时已拍下最新快照，计时器
    /// 再触发只是重复写同一版），状态行显“保存中…”＋转圈（与
    /// scheduleDraftSave 同款视觉），refreshPublishingInputFreeze 冻住
    /// 全部输入与入口钮；清位：停转、按保存级别刷新状态行、解冻。
    /// 只在终态调用（成功／失败），版本复核的重存中途保持置位。
    func setDraftExitSaving(_ saving: Bool) {
        guard isDraftExitSaving != saving else { return }
        isDraftExitSaving = saving
        if saving {
            draftTimer?.invalidate()
            draftTimer = nil
            draftStatusGroup.isHidden = false
            draftStatusIcon.image = BearyIconImages.image(named: "icon_refresh", pointSize: 15)
            draftStatusIcon.tintColor = BearyColors.gray
            draftStatusIcon.isHidden = false
            BearyIconMotion.startSpin(on: draftStatusIcon, duration: BearyIconMotion.spinDuration, key: "bearyDraftSavingSpin")
            draftStatusLabel.text = NSLocalizedString("repeated.saving", comment: "")
            draftStatusLabel.textColor = BearyColors.deepBlueText
        } else {
            BearyIconMotion.stopSpin(on: draftStatusIcon, key: "bearyDraftSavingSpin")
            updateDraftStatusLabel()
        }
        refreshPublishingInputFreeze()
    }

    /// R14 P1-6：带版本＋身份复核的退出保存（保留并新建路径；关闭路径的
    /// 版本复核由 #1002 的 performCloseSave 负责，本支不重复，
    /// 合入 rebase 时把本方法的冻结／状态接入 #1002 的 helper 终态分支）。
    /// 调用前记下 editorEditVersion；身份以调用前确认的 currentDraftId 为
    /// 准（为空时按 saveDraftNow 同款当场生成，事后无法反推）。成功回包时：
    /// 身份变了（已切到另一篇）按失败口径留页，绝不清空别人的篇；身份为空
    /// 是空内容删篇路径的正常终态（saveDraftNow 已清槽位），放行；版本变
    /// 了说明保存期间有新输入，首拍快照已过期，以最新内容再存一轮（冻结
    /// 已拦住手动输入，再存只为兜底程序性变化；最多重存 3 轮，停笔后收敛）。
    /// 失败仍按原口径留页重试；冻结／状态只在终态清，不在重存中途清。
    func saveDraftVersionedForExit(attempt: Int = 0, completion: @escaping (DraftSaveResult) -> Void) {
        let snapshotVersion = editorEditVersion
        if currentDraftId == nil {
            currentDraftId = BearyDraftStore.newDraftId()
            clearedCurrentDraftId = nil
            // 日记时区：草稿创建时取一次（见 saveDraftNow 同款口径）——退出保存先建 id 时一并取，
            // 之后 saveDraftNow 不再重复取；编辑模式取原日记的时区（编辑不改时区）。
            if draftTimeZoneName == nil {
                draftTimeZoneName = editingEntry?.tzName ?? TimeZone.current.identifier
            }
        }
        let snapshotDraftId = currentDraftId
        setDraftExitSaving(true)
        saveDraftNow { [weak self] result in
            guard let self = self else { return }
            guard result.succeeded else {
                self.setDraftExitSaving(false)
                completion(result)
                return
            }
            // 身份校验：保存期间已切篇时回包属于旧篇，不得按新篇成功处理。
            guard self.currentDraftId == snapshotDraftId || self.currentDraftId == nil else {
                self.setDraftExitSaving(false)
                completion(DraftSaveResult(succeeded: false, hadPreviousSavedVersion: true))
                return
            }
            // 版本校验：保存期间有新输入，再存一轮最新内容再走调用方终态。
            if self.editorEditVersion != snapshotVersion, attempt < 3 {
                self.saveDraftVersionedForExit(attempt: attempt + 1, completion: completion)
                return
            }
            self.setDraftExitSaving(false)
            completion(result)
        }
    }

    /// R14 P1-7：记一笔草稿写盘在途（入队时调）；回包时调 endDraftSaveFlight，
    /// 计数归零即放行排队等候的退后台补存回调。计数只在主线程读写。
    func beginDraftSaveFlight() {
        draftSaveInFlightCount += 1
    }

    func endDraftSaveFlight() {
        draftSaveInFlightCount = max(0, draftSaveInFlightCount - 1)
        guard draftSaveInFlightCount == 0 else { return }
        let waiting = draftSaveDrainCompletions
        draftSaveDrainCompletions = []
        waiting.forEach { $0() }
    }

    /// R14 P1-7：退后台前立即提交待保存版本（SceneDelegate 的
    /// sceneWillResignActive / sceneDidEnterBackground 调）。
    /// 只丢最后 400ms 防抖窗口内、计时器还没触发的那一段：计时器待触发
    /// 时当场失效并立即拍快照落盘（快照在 saveDraftNow 调用时主线程同步建，
    /// 已落字全在里面）；计时器已空、但写盘仍在途时不重复写，只等在途那笔
    /// 回包；无待保存内容时同步回调用。完成回调一律主线程。
    /// 注意：计时器发火后 draftTimer 已置 nil（见 scheduleDraftSave），
    /// 故 draftTimer != nil 即等价于“有待保存输入”；编辑模式不走草稿流，
    /// 直接回调用。调用方（SceneDelegate）持后台任务等完成回调，过期
    /// handler 兜底；编辑器已释放时回包不触发、由过期 handler 收尾。
    func flushPendingDraftSaveForBackground(completion: @escaping () -> Void) {
        guard !isEditMode else {
            completion()
            return
        }
        if draftTimer != nil {
            draftTimer?.invalidate()
            draftTimer = nil
            saveDraftNow { _ in completion() }
            return
        }
        if draftSaveInFlightCount > 0 {
            draftSaveDrainCompletions.append(completion)
            return
        }
        completion()
    }

    /// 立即落盘（主线程只拍快照，整库读/写走 BearyDraftStore.ioQueue；写盘本身已是原子替换）。
    /// completion 在主线程回调（存完才开草稿箱 / 保留后才关编辑器等顺序敏感路径用），
    /// 回调带 DraftSaveResult：关闭路径须按 succeeded 决定是否走 onCancelled，
    /// 失败时不关闭、留页提示重试（P0：此前无条件关闭，失败红字随页面消失）。
    func saveDraftNow(completion: ((DraftSaveResult) -> Void)? = nil) {
        // 审计四轮增量 09：编辑模式不写草稿，但写独立检查点（防崩溃丢修改）。
        // 此处不再假装成功——回传检查点的真实成败，关闭/保留路径按它决定
        // 是否留页重试（新建态同款口径）；写盘按入队账号分桶（见 saveEditCheckpointNow）。
        if isEditMode {
            saveEditCheckpointNow { succeeded in
                completion?(DraftSaveResult(succeeded: succeeded, hadPreviousSavedVersion: false))
            }
            return
        }
        // P1-4：已发布守卫——成功回包后待执行的自动保存若触发，
        // 不得把已发布内容当新草稿落盘；按成功回传（内容已发布，无新输入待保存）。
        if publishedCurrentDraft {
            completion?(DraftSaveResult(succeeded: true, hadPreviousSavedVersion: false))
            return
        }
        // 发布发起账号失配：不写盘、不生成新 draftId/clientReq、不碰
        // 当前账号的草稿桶。旧代码只在入队时捕获账号防“排队期间切号”，
        // 挡不住 401 重登后再次调用 saveDraftNow（此时当前账号已是新号，
        // 捕获到的就是新号，旧内容会原样写进新号文件）。失配时按失败回传，
        // 关闭/保留路径沿旧口径留页重试；状态行置红，不谎称已保存。
        // P0-1：首次发布前 publishOriginAccountId 未定，此时
        // isPublishOriginMismatch 认打开时绑定的 composerOriginAccountId，
        // 同样拦下——重登后自动保存不再把旧内容写进新号桶。
        // hadPreviousSavedVersion 计真：发布起点 didTapPublish 已落盘一次，
        // 原账号桶里已有本次发布前的版本，旧版未被本次调用覆盖。
        if isPublishOriginMismatch() {
            draftStatusLevel = 0
            updateDraftStatusLabel()
            completion?(DraftSaveResult(succeeded: false, hadPreviousSavedVersion: true))
            return
        }
        // clientReq 与 draftId 都是本篇草稿创建时生成一次，之后全程复用（含发布重试），
        // 成功拿到 entry id 前绝不换——服务端靠 clientReq 做发布幂等，本地靠 draftId 分篇。
        if draftClientReq == nil {
            draftClientReq = BearyDraftStore.newClientReq()
        }
        if currentDraftId == nil {
            currentDraftId = BearyDraftStore.newDraftId()
            clearedCurrentDraftId = nil
            // 日记时区：与 draftId 同款创建时取一次——编辑模式取原日记的时区（编辑不改时区）。
            if draftTimeZoneName == nil {
                draftTimeZoneName = editingEntry?.tzName ?? TimeZone.current.identifier
            }
        }
        guard let req = draftClientReq, let draftIdValue = currentDraftId else {
            // 上文刚生成过两者，此分支实际不可达；沿旧口径照常回调，不拦后续流程。
            completion?(DraftSaveResult(succeeded: true, hadPreviousSavedVersion: false))
            return
        }
        // C10 空判定（心情不算内容）：正文 trim 为空、且无图、无天气、
        // 无引用时，整篇视为空——已有草稿删篇并隐藏状态，不新建空草稿。
        // 审计四轮增量 08（新口径）：本地文件完整的未上传图也算内容、也进草稿
        // （pending 态，重进时续传/重试），故空判定与落盘图片都看“有 key 或有
        // 本地文件”的图；连本地文件都没有的内存项仍不进草稿。
        // 无用户内容不落盘（2026-12-22）：自动天气/地点无权单独建草稿，
        // 空着退出换地方再进重新定位；手动选的才算内容。
        var hasRealContent = !trimmedContent().isEmpty
            || (selectedWeather != nil && !weatherIsAutoFilled) || selectedQuote != nil
            || (selectedLocation != nil && !locationIsAutoFilled) || !headlineText.isEmpty || videoItem != nil || voiceItem != nil
            || !attachmentItems.isEmpty || selectedDiaryDate != nil || !selectedTags.isEmpty
        if !hasRealContent {
            for item in imageItems {
                if item.key != nil || item.localFile != nil {
                    hasRealContent = true
                    break
                }
            }
        }
        if !hasRealContent {
            let deletingId = draftIdValue
            currentDraftId = nil
            clearedCurrentDraftId = nil
            draftClientReq = nil
            draftTimeZoneName = nil
            selectedDiaryDate = nil
            refreshMetaRow()
            // 删篇走 deleteAsyncReporting（ioQueue 内删，完成后回主线程刷新状态与 pill，
            // 并回传成败——此前 deleteAsync 不回传，删篇失败会被关闭路径当成功关掉）。
            // 状态只在仍是空篇时清：删盘期间用户已开始写新篇（currentDraftId 已换）
            // 时不碰新篇的状态行，pill 宽度刷新无妨（审计第 25 项：纯图标固定 44，无计数）；删篇失败时置红，与写盘失败同口径。
            // R14 P1-7：在途计数（回包时 endDraftSaveFlight，退后台补存据此等）。
            self.beginDraftSaveFlight()
            BearyDraftStore.deleteAsyncReporting(draftId: deletingId, forAccount: composerOriginAccountId ?? BearyDraftStore.currentAccountId) { [weak self] deleted in
                guard let self = self else { return }
                if self.currentDraftId == nil {
                    self.draftStatusLevel = deleted ? nil : 0
                    self.updateDraftStatusLabel()
                }
                self.refreshDraftPillWidth()
                // 删篇失败时旧文件原样保留（见 deleteAsyncReporting 注释），
                // 故失败即按“旧版还在”计，关闭文案不夸大成整篇已丢。
                self.endDraftSaveFlight()
                completion?(DraftSaveResult(succeeded: deleted, hadPreviousSavedVersion: !deleted))
            }
            return
        }
        var images: [BearyDraftImageItem] = []
        for item in imageItems {
            guard item.key != nil || item.localFile != nil else { continue }
            // 审计四轮增量 08：已上传图 state .uploaded；本地文件完整、未上传
            // 成功的图 state .pending（失败态 .failed），随 localFile 进草稿，
            // 重进时按 state 续传/重试（见 restoreDraft/loadDraftFromBox）。
            // 实况已上传项随 liveVideoKey 进草稿：杀 App 后恢复仍能重建
            // live_videos 映射；B1：待传实况随 liveVideoFile 进草稿（视频
            // 已落盘），杀 App 后从草稿读回 liveVideoData 再续传（见
            // decodeRestoredImages），不再静默变静态。
            let state: BearyDraftImageState
            if item.key != nil {
                state = .uploaded
            } else if item.failed {
                state = .failed
            } else {
                state = .pending
            }
            images.append(BearyDraftImageItem(localFile: item.localFile, serverKey: item.key, state: state, liveVideoKey: item.liveVideoKey, liveVideoFile: item.liveVideoFile, uploadMode: item.uploadMode?.rawValue, originalFile: item.originalFile, originalBytes: item.originalBytes, originalOversize: item.originalOversize))
        }
        // 内联 GIF 随草稿走：以已上传态追加（无本地文件；恢复时只进
        // inlineGifKeys、不进图片条，见 restoreDraft/loadDraftFromBox）。
        for key in referencedGifKeys() {
            images.append(BearyDraftImageItem(localFile: nil, serverKey: key, state: .uploaded))
        }
        // 视频日记随草稿走（见 BearyDraft.video）：已上传项带 serverKey／
        // posterKey；待传项带 localFile／posterFile／duration／宽高，
        // 恢复时按 state 续传／重试；失败态原样带回。
        // 语音日记随草稿走（见 BearyDraft.voice）：只记 voiceId／duration／
        // 扩展名，文件在语音库里；恢复时文件不在即不建项。
        let transcriptRecord = transcriptRowView.currentRecord
        let draftVoice: BearyDraftVoiceItem? = voiceItem.map {
            BearyDraftVoiceItem(voiceId: $0.voiceId, duration: $0.duration, fileExtension: $0.fileExtension,
                                transcriptText: transcriptRecord.transcriptText,
                                transcriptState: transcriptRecord.state.rawValue,
                                transcriptInserted: transcriptRecord.inserted)
        }
        let draftVideo: BearyDraftVideoItem?
        if let item = videoItem {
            let videoState: BearyDraftImageState
            if item.serverKey != nil {
                videoState = .uploaded
            } else if item.failed {
                videoState = .failed
            } else {
                videoState = .pending
            }
            draftVideo = BearyDraftVideoItem(localFile: item.localFile, serverKey: item.serverKey, posterKey: item.posterKey, posterFile: item.posterFile, duration: item.duration, width: item.width, height: item.height, state: videoState, isOriginal: item.isOriginal, uploadId: item.uploadId, nextPartIndex: item.nextPartIndex, partSize: item.partSize, totalParts: item.totalParts, partEtags: item.partEtags, fileSize: item.fileSize > 0 ? item.fileSize : nil, mimeType: item.mimeType)
        } else {
            draftVideo = nil
        }
        let draft = BearyDraft(
            draftId: draftIdValue,
            // P1-15：草稿快照只存已落字（拼音组词期的未落字拼音不进草稿），
            // textView 本体不动，组词继续。
            content: committedContent(),
            title: headlineForCreate,
            images: images,
            video: draftVideo,
            voice: draftVoice,
            attachments: attachmentItems,
            clientReq: req,
            updatedAt: Date().timeIntervalSince1970,
            weather: selectedWeather,
            temperature: selectedTemperature,
            locationName: selectedLocation?.name,
            locationDistrict: selectedLocation?.district,
            locationLatitude: selectedLocation?.latitude,
            locationLongitude: selectedLocation?.longitude,
            locationCountry: selectedLocation?.country,
            locationRegion: selectedLocation?.region,
            locationCity: selectedLocation?.city,
            locationStreet: selectedLocation?.street,
            visibilitySegmentIndex: 0,
            tags: selectedTags,
            recipientId: nil,
            recipientName: nil,
            recipientAvatar: nil,
            quoteId: selectedQuote?.entryId,
            quoteAuthorName: selectedQuote?.authorName,
            quoteAuthorAvatar: selectedQuote?.authorAvatar,
            quoteCreatedAt: selectedQuote?.createdAt,
            quoteContent: selectedQuote?.content,
            quoteImages: selectedQuote?.images ?? [],
            quoteIsPublic: selectedQuote?.isPublic,
            quoteVisibility: selectedQuote?.visibility,
            quoteDeleted: selectedQuote?.isDeleted ?? false,
            tzName: draftTimeZoneName,
            deviceOnly: composerDeviceOnly,
            diaryDate: selectedDiaryDate,
            bookId: selectedBookId,
            weatherAutoFilled: weatherIsAutoFilled,
            locationAutoFilled: locationIsAutoFilled,
            syncBaseUpdatedAt: draftSyncBaseUpdatedAt)
        // 快照里的图片在途态拍在主线程（内存态），整库写 + 回读验证走后台队列。
        var hasUnsavedImageSnapshot = false
        for item in imageItems {
            // 媒体迁移片4：本地文件完整的图是正常态（保存／
            // 发布时才组装），新建／编辑都不算未保存；只有既
            // 无 key 又无本地文件（仍在读图／编码）才算。
            if item.key == nil && item.localFile == nil {
                hasUnsavedImageSnapshot = true
            }
        }
        // 写 + 回读验证都在 BearyDraftStore.ioQueue 内完成（saveAsync 只管写、不回
        // 传验证结果，故这里直接用同一队列；与草稿箱的写删串行，不会旧读回写复活
        // 已删草稿；快照本身只是单篇 struct，不含整库旧状态）。
        // 审计三轮第 2 项：入队前捕获账号，写与回读一律用捕获值，排队期间切号不串桶。
        // P0-1：优先用打开编辑器时绑定的账号（composerOriginAccountId），
        // 未绑定（老路径/游客）时退回全局当前账号；失配已在函数开头拦下，
        // 到这里的绑定账号与当前账号一致或当前账号未定。
        let saveAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        // 审计二轮 05：保存发起时拍下编辑版本，落盘期间继续输入会使版本 +1；
        // 完成回调须同时校验版本，旧保存不把新内容提前标成“已保存”。
        let saveBaselineVersion = editorEditVersion
        // R14 P1-7：在途计数（回包时 endDraftSaveFlight，退后台补存据此等）。
        beginDraftSaveFlight()
        draftSavingShown = false
        draftSavingShowWorkItem?.cancel()
        let showWork = DispatchWorkItem { [weak self] in self?.showDraftSavingUI() }
        draftSavingShowWorkItem = showWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: showWork)
        BearyDraftStore.ioQueue.async { [weak self] in
            let writeSucceeded = BearyDraftStore.save(draft, forAccount: saveAccountId)
            // 保存级别跟随图片状态：有失败/未上传的图 = 1（已保存，图片还没上传完），否则 2；
            // 落盘失败 = 0（失败红字）。saveAll 是原子写，失败时旧库原样保留，
            // 故已有草稿更新失败时回读仍命中旧版本——必须以 save 的 Bool 为准，
            // 回读只作辅助确认（save 成功仍回读不到本篇同样判失败），不得以回读
            // 命中掩盖写失败；多槽下必须按 draftId 查本篇，不能用“库非空”当成功信号。
            // 审计第 25 项：回读循环只确认本篇是否存在（foundCurrentDraft），
            // 不再计总数——总数此前只供已删除的 setDraftPillCount 使用。
            var foundCurrentDraft = false
            for savedDraft in BearyDraftStore.loadAll(forAccount: saveAccountId) {
                if savedDraft.draftId == draftIdValue {
                    foundCurrentDraft = true
                }
            }
            // 成功 = 写盘成功且回读确认本篇存在；任一不成立均为失败。
            let savedCurrentDraft = writeSucceeded && foundCurrentDraft
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 状态只在三项全对时写：仍是本篇、仍是入队时的账号、入队后
                // 无新输入（版本未变）。任一失配都说明这份回包已过期——
                // 新一轮保存已入队/在途，或排队期间已切号；旧回包不碰状态行，
                // “保存中…”留给新一轮的回包去覆盖成“已保存”。
                // pill 宽度刷新与 completion 照常：pill 与内容无关，本次落盘
                // 本身的成败关闭路径仍须知道。
                self.draftSavingShowWorkItem?.cancel()
                self.draftSavingShowWorkItem = nil
                if self.currentDraftId == draftIdValue,
                   BearyDraftStore.currentAccountId == saveAccountId,
                   self.editorEditVersion == saveBaselineVersion {
                    if savedCurrentDraft == false {
                        self.draftStatusLevel = 0
                        self.updateDraftStatusLabel(animated: true)
                    } else if self.draftSavingShown || self.isDraftExitSaving {
                        // 显形过才短显已保存后淡出；快存不补闪。
                        self.draftStatusLevel = hasUnsavedImageSnapshot ? 1 : 2
                        self.updateDraftStatusLabel(animated: true)
                        if !self.isDraftExitSaving {
                            let hideWork = DispatchWorkItem { [weak self] in
                                guard let self = self else { return }
                                self.draftStatusLevel = nil
                                self.updateDraftStatusLabel()
                            }
                            self.draftStatusHideWorkItem = hideWork
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: hideWork)
                        }
                    } else {
                        self.draftStatusLevel = nil
                        self.updateDraftStatusLabel()
                    }
                    self.draftSavingShown = false
                }
                self.refreshDraftPillWidth()
                // 原子写：失败时旧文件原样保留，故失败后回读仍命中本篇
                // 即等价于写盘前已有旧版；成功时该位恒真、无意义，关闭文案只在失败时读它。
                self.endDraftSaveFlight()
                completion?(DraftSaveResult(succeeded: savedCurrentDraft, hadPreviousSavedVersion: foundCurrentDraft))
            }
        }
    }

    /// FAB 打开时的草稿恢复（E1-3）：整库读 + 无主文件回收走 BearyDraftStore.ioQueue，
    /// 本地图解码走图片后台队列，主线程只填字段与建项；恢复完成 350ms 后 toast（网页同款）。
    func restoreDraft() {
        // 审计第 26 项：打开编辑器时记下编辑版本与草稿身份基线（主线程、
        // 入队前拍定）。读盘在后台队列，落地时任一基线变化都说明用户已
        // 动过编辑器或已切篇，整单跳过恢复，不覆盖已填字段。
        let restoreBaselineVersion = editorEditVersion
        let restoreBaselineDraftId = currentDraftId
        let restoreBaselineClearedDraftId = clearedCurrentDraftId
        // P0-1：恢复读盘认打开时绑定的账号（入队前捕获，执行中不再重读
        // 全局值，与 saveDraftNow 的捕获口径一致）；两次读都用同一捕获值，
        // 重登后不把新号桶的草稿恢复进旧编辑器。
        let restoreAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        BearyDraftStore.ioQueue.async { [weak self] in
            // P2-10：一次 loadAll 同时取最新草稿与引用集合——旧代码先 load()
            // （内部又是一次完整 loadAll 再取首项）再 loadAll()，两次读盘
            // 两倍成本；且两份结果独立，第二次读失败时 sweep 只保留最新一
            // 篇的图片、误删其他篇图片。恢复与清理现用同一份数据。
            // 第 11 轮审计 02：读失败时直接跳过恢复与清理（loadAllResult 的
            // failure 不得当成“无草稿”，见 loadAll 注释）。
            guard case .success(let allDrafts) = BearyDraftStore.loadAllResult(forAccount: restoreAccountId) else {
                // 读盘失败即按无草稿处理：新编辑器仍自动取当地天气（主线程调，见 autoFillWeatherIfNeeded）。
                DispatchQueue.main.async { [weak self] in self?.autoFillWeatherIfNeeded() }
                return
            }
            // 纯自动空稿不自动恢复（2026-12-22）：留在草稿箱可清理，
            // 新编辑器重新定位，换地方地址自然更新。
            guard let draft = allDrafts.first, draft.hasContent else {
                // 无草稿即新编辑器：自动取当地天气（主线程调，见 autoFillWeatherIfNeeded）。
                DispatchQueue.main.async { [weak self] in self?.autoFillWeatherIfNeeded() }
                return
            }
            // 回收无主文件（杀 App 后、首存前产生的孤文件）：多槽下必须保留全部草稿
            // 与全部编辑检查点的引用并集，只留本篇会误删其他篇与检查点的本地图片。
            // 检查点任一读失败时本轮跳过清理（宁留孤文件、不误删检查点图）。
            if let referenced = BearyDraftStore.referencedLocalFiles(drafts: allDrafts, forAccount: restoreAccountId) {
                BearyDraftImageStore.sweep(keeping: referenced, accountId: restoreAccountId)
            }
            // 文件附件同款回收（草稿附件目录里的无主文件）：只留全部草稿记录
            // 引用的 storedName；读库失败时上文已 return，本轮直接跳过清理。
            BearyDiaryAttachmentStore.sweep(drafts: allDrafts, accountId: restoreAccountId)
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 52 批补充：恢复竞态门——恢复是异步读盘，落地时用户可能已经打过字；
                // 此时整段覆盖会抹掉刚打的字（拼音组词中还会被 attributedText 重设打散）。
                // 用户已打字时整单跳过恢复（旧草稿仍在草稿箱，不丢），只字为空时才应用。
                // 审计第 26 项：正文空门只拦正文——已填标题/天气/位置等此前仍会被
                // 下文整单覆盖，故再加版本与身份双门：读盘期间任何字段变化
                // （didSet/正文/标题/图片入口均已递增版本）或草稿身份变化
                // （切篇、删正在写篇、保存建新篇）都整单跳过；旧草稿仍在箱里，不丢。
                // 2026-11-14 点仍要关闭后已删草稿复活修：再加已删门——
                // 快照是打开时拍的，落地前用户可能已在草稿箱里删了这篇；
                // 落地时它已在已删集合里就整单跳过，不把已删草稿填回来。
                guard self.editorEditVersion == restoreBaselineVersion,
                      self.currentDraftId == restoreBaselineDraftId,
                      self.clearedCurrentDraftId == restoreBaselineClearedDraftId,
                      !self.deletedDraftIdsSinceOpen.contains(draft.draftId) else { return }
                let wasEmptyBeforeRestore = self.textView.text.isEmpty
                guard wasEmptyBeforeRestore else { return }
                self.currentDraftId = draft.draftId
                self.clearedCurrentDraftId = nil
                self.draftClientReq = draft.clientReq
                self.draftTimeZoneName = draft.tzName
                self.selectedDiaryDate = draft.diaryDate
                if let bookId = draft.bookId { self.selectedBookId = bookId }
                self.weatherIsAutoFilled = draft.weatherAutoFilled ?? false
                self.locationIsAutoFilled = draft.locationAutoFilled ?? false
                self.draftSyncBaseUpdatedAt = draft.syncBaseUpdatedAt
                // 只留本机（数据层）：旧草稿的状态原样承接，发布仍只存
                // 本地；编辑页无开关可改，发布后走卡片 ••• 隐私流程改。
                self.composerDeviceOnly = draft.deviceOnly
                // 内联图预填：先从 draft.images 里分出内联图片键（只进 inlineGifKeys，
                // 不进图片条；[gif:] 记号引用的才是内联图，见 BearyGIF.isInlineImageKey），
                // 再 setBody/setHeadline——否则首渲时 [gif:] 解析不到 key。
                self.inlineGifKeys = draft.images.compactMap { $0.serverKey.nonBlank }.filter { BearyGIF.isInlineImageKey($0, content: draft.content, title: draft.title ?? "") }
                for key in self.inlineGifKeys { self.prefetchGIFFirstFrame(key: key) }
                self.setBodyAttributedText(draft.content)
                self.applyBodyLineHeight()
                // 恢复后光标置末尾（接着写）：未出现时由 viewDidAppear 兜底，已聚焦且
                // 恢复前为空时也置末尾；恢复前已有用户输入时不抢光标。
                if self.view.window == nil || (wasEmptyBeforeRestore && self.textView.isFirstResponder) {
                    // 同 viewDidAppear 兜底：selectedRange 用 UTF-16 单位，
                    // 含 emoji 的草稿用 .count 会把光标落在正文中间。
                    self.textView.selectedRange = NSRange(location: self.textView.attributedText.length, length: 0)
                }
                // 109：草稿标题回填进新输入框。
                self.setHeadlineText(draft.title)
                self.selectedWeather = BearyText.isValidWeatherKey(draft.weather) ? draft.weather : nil
                self.selectedTemperature = BearyText.validatedTemperatureC(draft.temperature)
                self.selectedTags = (draft.tags ?? []).normalizedTags
                // 草稿恢复先赋值后刷新：先刷新时天气还是旧值（nil），步进器与
                // 天气 chip 会被刷成隐藏、随后赋值却不再刷新（与草稿箱打开路径一致）。
                self.refreshSelectedChips()
                self.refreshTagsRow()
                self.selectedQuote = self.restoredQuote(from: draft)
                // 批 E：草稿位置恢复（两段文本＋经纬度，2026-11-14 Li 定改存经纬度）；双空即无位置，不留空行。
                let restoredLocation = DiaryLocation(name: draft.locationName, district: draft.locationDistrict, latitude: draft.locationLatitude, longitude: draft.locationLongitude, country: draft.locationCountry, region: draft.locationRegion, city: draft.locationCity, street: draft.locationStreet)
                self.selectedLocation = restoredLocation.isEmpty ? nil : restoredLocation
                self.refreshQuoteSection()
                self.refreshMetaRow()
                // 草稿无已存天气时自动取当地天气（见 autoFillWeatherIfNeeded；有已存天气不重取）。
                self.autoFillWeatherIfNeeded()
                // 视频日记恢复（有 serverKey 即已传、有 localFile 即待传，
                // 见 restoreVideoItem；无视频的草稿不建项）。
                if let draftVideo = draft.video {
                    self.restoreVideoItem(from: draftVideo, accountId: restoreAccountId)
                }
                // 语音日记恢复（语音库里文件在才建项，见 restoreVoiceItem；
                // 无录音的草稿不建项）。
                if let draftVoice = draft.voice {
                    self.restoreVoiceItem(from: draftVoice, accountId: restoreAccountId)
                }
                for img in draft.images {
                    // 内联图不进图片条（只进 inlineGifKeys，见上）。
                    guard img.serverKey.map({ BearyGIF.isInlineImageKey($0, content: draft.content, title: draft.title ?? "") }) != true else { continue }
                    // N119：空 serverKey 且无本地文件是无效项，跳过不堵保存；有本地文件按待传恢复。
                    guard img.serverKey.nonBlank != nil || img.localFile != nil || img.originalFile != nil else { continue }
                    // 媒体迁移片4：旧版 failed 项（预上传失败态）有
                    // 本地文件即归一化为闲置——保存／发布时统一
                    // 组装；无本地文件才是真失败。
                    let failed = img.state == .failed && img.localFile == nil && img.serverKey.nonBlank == nil
                    let item = self.createImageItem(localImage: nil, key: img.serverKey.nonBlank, uploading: false, localFile: img.localFile, failed: failed)
                    item.liveVideoKey = img.liveVideoKey
                    // B1：待传实况才带本地视频文件名（已上传项只留 liveVideoKey，
                    // 视频已在服务端，不再读本地 mov）；pending/failed 项按
                    // state 原样建项，续传/重试走下文解码后的同一格。
                    if img.liveVideoKey == nil {
                        item.liveVideoFile = img.liveVideoFile
                    }
                    // 上传画质：恢复上传方式标记。老草稿（无方式且无原图文件）
                    // 按压缩计；无方式但有原图文件时按设置走；原图文件已不在
                    // 时按压缩回落，不静默丢图。
                    item.uploadMode = BearyUploadMode(rawValue: img.uploadMode ?? "")
                    item.originalFile = img.originalFile
                    item.originalBytes = img.originalBytes
                    item.originalOversize = img.originalOversize
                    if item.uploadMode == .original, let originalFile = item.originalFile,
                       !BearyDraftImageStore.originalExists(originalFile) {
                        // 原图文件已不在：保持原图档＋失败态暂存待
                        // 重选，绝不静默回落压缩发布（原画质定版）。
                        if item.key == nil { item.failed = true }
                        item.fellBackFromOriginal = false
                    } else if item.uploadMode == nil, item.originalFile == nil {
                        item.uploadMode = .compressed
                    } else if item.uploadMode == nil {
                        item.uploadMode = BearyUploadQuality.modeForNewImage
                    }
                    self.insertImageItem(item)
                    // 只有 key 的老项（v1 迁移而来）走远程缩略图；有本地文件的项等后台解码后填图。
                    if img.localFile == nil, let key = img.serverKey.nonBlank,
                       let url = BearyImageURLs.imageURL(key: key, thumb: true) {
                        item.imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 84 * UIScreen.main.scale)
                    }
                }
                // 文件附件恢复：只认草稿目录里还在的文件（文件不在即丢项，不谎称有）；
                // 按 id 去重（恢复可能跑两次），恢复完刷新附件行。
                for item in draft.attachments ?? [] {
                    guard let url = BearyDiaryAttachmentStore.draftFileURL(for: item, accountId: restoreAccountId),
                          FileManager.default.fileExists(atPath: url.path),
                          !self.attachmentItems.contains(where: { $0.id == item.id }) else { continue }
                    self.attachmentItems.append(item)
                }
                self.refreshAttachmentRow()
                self.updateCountLabel()
                self.refreshToolStrip()
                self.refreshDraftPillWidth()
                self.updateTextViewHeight()
                self.updatePreferredContentSize()
                // 录屏批 (c)：恢复草稿后同步一次发布启用态，且放在全部刷新之后当
                // 最后一句——旧代码的 updatePublishState 在选择条刷新之前，恢复
                // 流程收尾时发布态不是最后一句，恢复后发布钮仍留空态灰，直到用户
                // 重新输入触发 textViewDidChange 才变白；放末尾保证收尾态即终态。
                self.updatePublishState()
                // 本地图后台解码：失败态不解码（重试时再读盘）；解码失败且有 key 时退回远程缩略图。
                // B1：待传实况视频同批读回内存（见 decodeRestoredImages），
                // 读不到的记 liveVideoMissing，续传时跳过、不静默变静态。
                // 内联图不进解码（无本地文件，见上）。
                let decodingImages = draft.images.filter { $0.serverKey.map({ BearyGIF.isInlineImageKey($0, content: draft.content, title: draft.title ?? "") }) != true }
                self.decodeRestoredImages(decodingImages, accountId: restoreAccountId) { [weak self] decoded, liveVideos in
                    guard let self = self else { return }
                    self.applyRestoredImages(decoded: decoded, liveVideos: liveVideos)
                    self.resumePendingUploads()
                    self.verifyRestoredQuote()
                    // 录屏批 (c) 同款：异步解码/续传完成后也同步一次发布态，
                    // 续传起的上传态经 startUpload 的同步 + 上传完成回调覆盖，
                    // 这里只保证恢复流程收尾时发布态与当前内容一致。
                    self.updatePublishState()
                }
            }
        }
    }



    /// v3 引用快照还原为选引用对象：quoteId 为空即无引用；已删标记照原样带回，
    /// 快照正文在已删态下不展示（见 refreshQuoteSection 的已删行）。
    /// 审计 26-2：非已删快照恢复即带 isPendingVerification 占位标记——
    /// 两条恢复路径（restoreDraft / 草稿箱）共用此处，验权通过前只露占位行，
    /// 不渲染旧正文与缩略图。
    func restoredQuote(from draft: BearyDraft) -> SelectedQuote? {
        guard let quoteEntryId = draft.quoteId else { return nil }
        return SelectedQuote(entryId: quoteEntryId, content: draft.quoteContent ?? "", createdAt: draft.quoteCreatedAt, authorName: draft.quoteAuthorName, authorAvatar: draft.quoteAuthorAvatar, authorId: nil, isMine: nil, authorHandle: nil, images: draft.quoteImages, isPublic: draft.quoteIsPublic, publishAt: nil, imgDims: nil, isDeleted: draft.quoteDeleted, visibility: draft.quoteVisibility, isPendingVerification: draft.quoteDeleted == false)
    }

    /// 恢复后校验引用是否还在（补审 2 本机先行）：先查本机
    /// 桶，命中按本地版验权刷新；本机查不到时只有 Beary 云
    /// 路线才走服务器验权（allowsBearyServerSync）——非云
    /// 路线被引篇本就不在服务器上，404/403 会误清引用，故
    /// 只保留 quoteId 占位（清旧快照正文/缩略图，ID 与移除
    /// 入口保留，发布仍带 quoteId），不判已删、不清引用。
    /// 云路线口径不变：仅 notFound 翻已删态并落盘，403 收起
    /// 引用卡并清除旧快照，其他失败保留快照不误判。
    /// 回包时若引用已被用户换掉或清除，不碰当前引用。
    func verifyRestoredQuote() {
        guard let quote = selectedQuote, quote.isDeleted == false else { return }
        let quoteEntryId = quote.entryId
        if let localQuote = localQuoteEntry(quoteId: quoteEntryId),
           localQuote.content != nil {
            if localQuote.placeholder == true {
                applyRestoredQuoteUnavailable(currentQuote: quote, fetched: localQuote)
            } else {
                applyRestoredQuoteVerified(currentQuote: quote, fetched: localQuote)
            }
            return
        }
        guard let accountId = SessionManager.shared.currentUser?.id,
              BearySyncRouter.allowsBearyServerSync(accountId: accountId) else {
            selectedQuote = SelectedQuote(entryId: quote.entryId, content: "", createdAt: quote.createdAt, authorName: nil, authorAvatar: nil, authorId: nil, isMine: nil, authorHandle: nil, images: [], isPublic: nil, publishAt: nil, imgDims: nil, isDeleted: false, isUnavailable: true)
            refreshQuoteSection()
            refreshToolStrip()
            saveDraftNow()
            return
        }
        BearyAPI.shared.fetchEntry(id: quoteEntryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let currentQuote = self.selectedQuote, currentQuote.entryId == quoteEntryId, currentQuote.isDeleted == false else { return }
                switch result {
                case .success(let fetched):
                    // B6：回包占位或明确无权限时收起旧预览；可预览时按 #6 同步
                    // 刷新正文/图片/createdAt（见 applyRestoredQuoteVerified）。
                    let viewerId = SessionManager.shared.currentUser?.id
                    let viewerIsAuthor = fetched.isMine == true || (fetched.authorId != nil && viewerId != nil && fetched.authorId == viewerId)
                    if fetched.placeholder == true || (!viewerIsAuthor && fetched.isPublic != true) {
                        self.applyRestoredQuoteUnavailable(currentQuote: currentQuote, fetched: fetched)
                        return
                    }
                    self.applyRestoredQuoteVerified(currentQuote: currentQuote, fetched: fetched)
                    return
                case .failure(let fetchError):
                    if case .notFound = fetchError {
                        self.selectedQuote = SelectedQuote(entryId: currentQuote.entryId, content: "", createdAt: nil, authorName: nil, authorAvatar: nil, authorId: nil, isMine: nil, authorHandle: nil, images: [], isPublic: nil, publishAt: nil, imgDims: nil, isDeleted: true)
                        self.refreshQuoteSection()
                        self.refreshToolStrip()
                        self.saveDraftNow()
                    } else if fetchError.isPermissionDenied {
                        // 审计 26-2：403 与 404 同等处理为终态——来源已无权查看，
                        // 收起引用卡并清除旧快照（selectedQuote 置空 + 落盘，
                        // 草稿不再带旧引用 id/正文/缩略图）；不是删除，不挂已删行。
                        self.selectedQuote = nil
                        self.refreshQuoteSection()
                        self.refreshToolStrip()
                        self.saveDraftNow()
                    }
                }
            }
        }
    }

    /// 恢复校验：回包可预览时刷新可见性等字段，并按 #6（第十轮）同步刷新正文/
    /// 图片/createdAt——引用是实时引用，草稿预览与发布后一致；来源后来改了正文
    /// 或图片，草稿里不再留旧预览。占位回包缺省时 ?? 兜底留旧快照；图片尺寸随
    /// 图片同刷（缺省留旧）。notFound→已删、离线→保留快照的口径不动。
    /// 补缺 P3-41：恢复后以最新有效可见性刷新快照并重算角标（原直接 return，快照恒旧）；
    /// 落盘使刷新跨杀 App 生效（已删分支同款 saveDraftNow）。
    func applyRestoredQuoteVerified(currentQuote: SelectedQuote, fetched: Entry) {
        selectedQuote = SelectedQuote(entryId: currentQuote.entryId, content: fetched.content ?? currentQuote.content, createdAt: fetched.createdAt ?? currentQuote.createdAt, authorName: currentQuote.authorName, authorAvatar: currentQuote.authorAvatar, authorId: fetched.authorId, isMine: fetched.isMine, authorHandle: fetched.authorHandle, images: fetched.images ?? currentQuote.images, isPublic: fetched.isPublic == true, publishAt: currentQuote.publishAt, imgDims: fetched.imgDims ?? currentQuote.imgDims, isDeleted: false, visibility: fetched.visibility)
        refreshQuoteSection()
        saveDraftNow()
    }

    /// B6 恢复校验：回包占位或明确无权限时收起旧预览——清掉正文和缩略图，
    /// 保留引用 ID 与移除入口（isDeleted 仍 false，下次恢复重新校验，可恢复）。
    func applyRestoredQuoteUnavailable(currentQuote: SelectedQuote, fetched: Entry) {
        selectedQuote = SelectedQuote(entryId: currentQuote.entryId, content: "", createdAt: currentQuote.createdAt, authorName: currentQuote.authorName, authorAvatar: currentQuote.authorAvatar, authorId: fetched.authorId, isMine: fetched.isMine, authorHandle: fetched.authorHandle, images: [], isPublic: fetched.isPublic == true, publishAt: currentQuote.publishAt, imgDims: nil, isDeleted: false, visibility: fetched.visibility, isUnavailable: true)
        refreshQuoteSection()
        refreshToolStrip()
        saveDraftNow()
    }

    /// 发布成功 / 丢弃草稿时：只清本篇草稿 + 本篇全部本地图片文件 + 换掉 clientReq。
    /// 多槽下绝不能整库清，否则会误删其他篇。服务端孤 key 无删除接口，残留是已知可接受项（见文末注）。
    /// 第九轮 05：删库走带成败回传的 deleteAsyncReporting，确认记录删除成功后
    /// 再清图——删库失败时记录仍在，图片必须保留（未上传的草稿图没有服务端 key，
    /// 删了无法恢复）；清理失败可留孤文件。发布成功路径传 notifyOnDeleteFailure: false：
    /// 发布已成功，失败 toast 会与“已发布”冲突，残留草稿仍在草稿箱可见、可手动删。
    /// P2-11：图片删除同样走 ioQueue——确认记录已删后把删图入队（删前再核对引用），
    /// 退场不再等删图；无记录时同样走后台队列。
    func clearDraftAndFiles(notifyOnDeleteFailure: Bool = true) {
        // 本地文件名先快照：删库是异步的，回调时 imageItems 可能已被重置。
        let localNames = imageItems.compactMap { $0.localFile }
        // 视频本地文件（mp4＋封面）随丢弃一起清：文件名是本篇专属 UUID，
        // 不会被其他草稿引用；发布成功不走这里（PublishCenter.succeed 清）。
        let discardVideoFile = videoItem?.localFile
        let discardVideoPosterFile = videoItem?.posterFile
        let discardVideoAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        let draftIdValue = currentDraftId
        // 归属账号先捕获再清绑定：删记录与删图须删打开时绑定账号的桶（清绑定后 composerOriginAccountId 已是 nil）。
        let clearAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        currentDraftId = nil
        clearedCurrentDraftId = nil
        draftClientReq = nil
        draftTimeZoneName = nil
        selectedDiaryDate = nil
        // 发布绑定与打开时绑定随篇清掉：丢弃/发布成功后不再有“本篇发起账号”，
        // 下一篇发布重新捕获，不被旧绑定误拦。
        publishOriginAccountId = nil
        composerOriginAccountId = nil
        draftStatusLevel = nil
        updateDraftStatusLabel()
        if let draftIdValue = draftIdValue {
            BearyDraftStore.deleteAsyncReporting(draftId: draftIdValue, forAccount: clearAccountId) { [weak self] deleted in
                guard let self = self else { return }
                if deleted {
                    // P2-11：记录已确认删除，删图走 ioQueue（删前再核对引用），不在主线程同步删。
                    BearyDraftImageStore.deletePairsIfUnreferencedAsync(localNames, excludingDraftId: nil, forAccount: clearAccountId)
                    BearyDraftStore.ioQueue.async {
                        BearyDraftImageStore.deleteDiaryVideo(videoFile: discardVideoFile, posterFile: discardVideoPosterFile, accountId: discardVideoAccountId)
                    }
                } else if notifyOnDeleteFailure {
                    self.showToast(message: NSLocalizedString("composer.draft.delete_failed", comment: ""))
                }
                self.refreshDraftPillWidth()
            }
        } else {
            // 无草稿记录：只有未落盘的本地图，同样走后台队列清掉。
            BearyDraftImageStore.deletePairsIfUnreferencedAsync(localNames, excludingDraftId: nil, forAccount: clearAccountId)
            BearyDraftStore.ioQueue.async {
                BearyDraftImageStore.deleteDiaryVideo(videoFile: discardVideoFile, posterFile: discardVideoPosterFile, accountId: discardVideoAccountId)
            }
            refreshDraftPillWidth()
        }
    }

    // MARK: - 草稿箱（BearyDraftBoxViewController 由草稿箱代理新建文件提供，只调用不定义）


    @objc func didTapDraftBox() {
        // 编辑态 pill 已隐藏（与日记本钮同口径），此处只作防御守卫：
        // 其他路径误调也不开箱、不 toast。
        if isEditMode { return }
        // P1-14：发布在途时不开箱（冻结已禁 pill，此为第二道守卫），
        // 否则切草稿会把在途发布的那篇换掉/删错篇。
        if isPublishing {
            showToast(message: BearyRepeatedCopy.publishing)
            return
        }
        // presented 守卫 + 在途标记（E4-3）：连点不叠开两个草稿箱。
        if presentedViewController != nil || isDraftBoxPresenting { return }
        // 有内容先落盘当前篇，再开箱（箱内计数含当前篇）；空白编辑器不建空草稿。
        // 落盘已走后台队列，开箱等存完回调再 present，计数不滞后。
        let openBox: () -> Void = { [weak self] in
            guard let self = self else { return }
            // P0-2：落盘排队期间用户已点发布（发布在途），此时不开箱——
            // 箱内切篇会换掉在途发布的那篇，之后回包清理就与新篇交错。
            if self.isPublishing {
                self.showToast(message: BearyRepeatedCopy.publishing)
                return
            }
            if self.presentedViewController != nil || self.isDraftBoxPresenting { return }
            self.isDraftBoxPresenting = true
            // 弹窗审计 E1-18：草稿箱内部已统一退场——新建/打开先退场、
            // dismiss 后再调回调，故编辑器侧不再另行 dismiss。
            let box = BearyDraftBoxViewController(
                onNew: { [weak self] in
                    self?.openBlankDraftFromBox()
                },
                onOpen: { [weak self] draft in
                    self?.loadDraftFromBox(draft)
                }
            )
            // DF-2 接线（收尾）：箱内删正在写草稿时通知编辑器，编辑器清 currentDraftId，
            // 下次落盘不再复活已删草稿；箱内“正在写”标记以 currentDraftId 为准。
            box.currentDraftId = self.currentDraftId
            // 无障碍：草稿箱纯关闭后焦点回草稿钮（新建／打开走回调时不发）。
            box.accessibilityFocusReturnElement = self.draftPillButton
            box.onDeleteCurrentDraft = { [weak self] deletedId in
                guard let self = self else { return }
                // 2026-11-14 点仍要关闭后已删草稿复活修：盒子删任何一篇都
                // 通知，先记进已删集合，拦住随后落地的 restoreDraft 快照。
                self.deletedDraftIdsSinceOpen.insert(deletedId)
                if self.currentDraftId == deletedId {
                    // 审计 P1-9：记下被清掉的那篇 id，供撤销恢复时比对绑回。
                    self.clearedCurrentDraftId = deletedId
                    // P1-16：只清 currentDraftId 会让新篇复用旧幂等键——
                    // 删“正在写”草稿时 clientReq 一并清掉，下次落盘重新生成。
                    self.draftClientReq = nil
                    // 2026-11-14：光清槽位不够——编辑器里还留着这篇内容，
                    // 下次落盘会以新 id 把它复活；整页清成空白。打开时绑定
                    // 的原账号不随空白重置（新篇落盘仍走原账号桶）。
                    let originAccount = self.composerOriginAccountId
                    self.resetEditorToBlank()
                    self.composerOriginAccountId = originAccount
                }
            }
            // 审计 P1-9：箱内撤销恢复正在写草稿时绑回编辑器——仅当恢复的正是
            // 刚被清掉的那篇（clearedCurrentDraftId 比对，防串篇）且编辑器未接新篇时；
            // 不满足时恢复的篇仍在箱里，点开即是原有 onOpen 路径，不丢数据。
            box.onUndoCurrentDraft = { [weak self] draft in
                guard let self = self else { return }
                // 2026-11-14：撤销后该篇又活了，从已删集合里摘掉，恢复落地不再拦它。
                self.deletedDraftIdsSinceOpen.remove(draft.draftId)
                if self.currentDraftId == nil, draft.draftId == self.clearedCurrentDraftId {
                    self.currentDraftId = draft.draftId
                    self.clearedCurrentDraftId = nil
                    // 审计 P1-9：幂等键成对绑回——只绑 draftId 不绑 clientReq 时，
                    // 下次自动保存（draftClientReq == nil 即生成新键）会以新键
                    // 落盘，覆盖箱内撤销刚写回的旧键；与 loadDraftFromBox /
                    // restoreDraft 的成对绑回一致。
                    self.draftClientReq = draft.clientReq
                    self.draftTimeZoneName = draft.tzName
                    self.selectedDiaryDate = draft.diaryDate
                    // 2026-11-14：删时已把编辑器清成空白（防落盘复活），撤销
                    // 后把内容接回来；编辑器已有新内容时不动，恢复的篇仍在
                    // 箱里、点开即是原有 onOpen 路径。
                    if !self.hasEditorContent() {
                        self.loadDraftFromBox(draft)
                    }
                }
            }
            BearySystemSheet.present(box, from: self) { [weak self] in
                self?.isDraftBoxPresenting = false
            }
        }
        if hasEditorContent() {
            // 保存失败时不开箱：失败时当前内容只在内存，箱内切篇
            // （loadDraftFromBox）无脏检查、直接覆盖编辑器，切篇即抹除。
            // 留页提示重试；成功时走原路径不变。
            saveDraftNow { [weak self] result in
                guard let self = self else { return }
                if result.succeeded {
                    openBox()
                }
                // 失败不开箱：失败态已由工具行原位状态行（“草稿保存失败”＋重试钮）
                // 原位提示，不再另弹全局 toast。
            }
        } else {
            openBox()
        }
    }

    /// 草稿箱“新建日记”：有内容先走守卫（继续写 / 保留并新建 / 丢弃并新建），
    /// 无内容直接重置。v3 多槽下“保留并新建”成立：先落盘当前篇，再开空白新篇，
    /// 当前篇留在箱里不删；取消与发布逻辑不在这里，不动。
    func openBlankDraftFromBox() {
        if isEditMode { return }
        // P0-2：发布在途不切篇，等回包后再切。
        if isPublishing {
            showToast(message: BearyRepeatedCopy.publishing)
            return
        }
        if hasEditorContent() {
            // 原 actionSheet 无标题，底 sheet 标题传空（只显说明＋按钮，不另起文案）。
            BearyConfirmSheet.show(from: self, title: "", message: NSLocalizedString("composer.new_blank.confirm_message", comment: ""), actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.new_blank.keep_writing", comment: ""), style: .cancel),
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.new_blank.keep_and_new", comment: ""), style: .default) { [weak self] in
                    guard let self = self else { return }
                    // 落盘走后台队列：存完回调里再重置（快照在 saveDraftNow 调用时已拍，
                    // 存完前切篇的状态守卫见 saveDraftNow 完成回调）。
                    // R14 P1-6：走带版本＋身份复核的退出保存（saveDraftVersionedForExit）——
                    // 等待期间输入的字若没进首拍快照，回包时版本已变就以最新内容再存一轮
                    // 再清空，清空前再比对 currentDraftId，确认保存的是最新版本才清空；
                    // 等待期间编辑器冻结＋状态行显“保存中…”，冲突操作被锁住。
                    // 完成回调带 DraftSaveResult：失败时不重置、内容原样保留并 toast
                    // 明示重试（关闭路径同款口径：拒绝震动＋拒绝音＋状态行已置红）；
                    // 成功才开空白新篇。
                    self.saveDraftVersionedForExit { [weak self] result in
                        guard let self = self else { return }
                        guard result.succeeded else {
                            BearyIconMotion.playDenyShake(on: self.cancelButton, key: "bearyDenyShake")
                            self.showToast(message: result.hadPreviousSavedVersion
                                ? NSLocalizedString("composer.new_blank.draft_save_failed_with_previous", comment: "")
                                : NSLocalizedString("composer.new_blank.draft_save_failed", comment: ""))
                            return
                        }
                        self.resetEditorToBlank()
                    }
                },
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.new_blank.discard_and_new", comment: ""), style: .destructive) { [weak self] in
                    guard let self = self else { return }
                    self.clearDraftAndFiles()
                    self.resetEditorToBlank()
                },
            ])
        } else {
            clearDraftAndFiles()
            resetEditorToBlank()
        }
    }

    /// 编辑器有无实质内容（C10：心情是常驻选择、不算内容——纯心情不建草稿；
    /// P2：正文按 trim 后算，纯空格不算有内容，与 saveDraftNow 的落盘口径一致；
    /// trimmedContent 本身已排除拼音组合串，纯组词也不算有内容）。
    func hasEditorContent() -> Bool {
        if !headlineText.isEmpty { return true }
        if !trimmedContent().isEmpty { return true }
        // 自动天气/地点不算内容（2026-12-22）；手动选的才算。
        if selectedWeather != nil && !weatherIsAutoFilled { return true }
        if selectedQuote != nil { return true }
        if selectedLocation != nil && !locationIsAutoFilled { return true }
        if !imageItems.isEmpty { return true }
        if videoItem != nil || voiceItem != nil || !attachmentItems.isEmpty { return true }
        if selectedDiaryDate != nil || !selectedTags.isEmpty { return true }
        return false
    }

    /// 重置为空白新日记：清字段与图片视图、当前篇槽位与 clientReq（存储删除由调用方决定：
    /// 丢弃路径先调 clearDraftAndFiles 删本篇，保留路径先调 saveDraftNow 落盘本篇，
    /// 这里只清视图与槽位，不重复删存文件）。
    func resetEditorToBlank() {
        draftTimer?.invalidate()
        setBodyAttributedText("")
        // 空白新日记：标题输入框同清（按无标题处理）。
        setHeadlineText("")
        selectedWeather = nil
        selectedTemperature = nil
        selectedTags = []
        originalTags = []
        // 切空白：上一篇在途自动填天气回包即过期作废，不写进新篇（见 weatherFetchGeneration）。
        weatherFetchGeneration += 1
        selectedQuote = nil
        // 批 E：重置为空白时位置与编辑原快照同清，行随之隐藏。
        selectedLocation = nil
        originalLocation = nil
        refreshMetaRow()
        refreshTagsRow()
        setQuotePanelOpen(false)
        removeAllImageViews()
        // 内联 GIF 随篇清掉（首帧缓存同清；上传在途的 GIF 回包后只进库，不插进正文）。
        inlineGifKeys = []
        gifFirstFrames = [:]
        // 只清视图与槽位，不碰存储：删篇由调用方决定（丢弃路径先调 clearDraftAndFiles
        // 删本篇，保留路径先调 saveDraftNow 落盘本篇）；这里再整库清会误删其他篇。
        currentDraftId = nil
        draftClientReq = nil
        draftTimeZoneName = nil
        selectedDiaryDate = nil
        weatherIsAutoFilled = false
        locationIsAutoFilled = false
        draftSyncBaseUpdatedAt = nil
        draftFirstDirtyAt = nil
        // P1-4：空白新篇重新计，已发布标记清掉。
        publishedCurrentDraft = false
        // 空白新篇不再继承上一篇的发布绑定。
        publishOriginAccountId = nil
        composerOriginAccountId = nil
        draftStatusLevel = nil
        updateCountLabel()
        updatePublishState()
        refreshQuoteSection()
        refreshToolStrip()
        updateDraftStatusLabel()
        refreshDraftPillWidth()
        // P1-17：重置为空白后同款同步——正文区回落下限高，缓存同步，
        // 避免残留旧篇高度导致空白编辑器正文区过高/过矮。
        updateTextViewHeight()
        lastTextViewContentHeight = textView.contentSize.height
        updatePreferredContentSize()
        // 空白新篇无天气：自动取当地天气（见 autoFillWeatherIfNeeded）。
        autoFillWeatherIfNeeded()
    }

    /// 草稿箱打开某篇：正文/心情/图片/天气/@/引用按 v3 原样恢复；之后再保存、
    /// 发布、丢弃都只针对这一篇（currentDraftId 已切到该篇）。
    /// 第 25 轮 18 项：容器侧草稿箱选篇后载入——与编辑器内草稿箱 onOpen 同路径。
    func openDraftFromBox(_ draft: BearyDraft) {
        loadDraftFromBox(draft)
    }

    func loadDraftFromBox(_ draft: BearyDraft) {
        if isEditMode { return }
        // P0-2：发布在途不切篇，等回包后再切——在途发布成功后只清提交的那篇，
        // 切篇本身须等回包，否则清理与新篇状态交错。
        if isPublishing {
            showToast(message: BearyRepeatedCopy.publishing)
            return
        }
        // 发布后台化：本篇正在发布中心跑发布（编辑器已退场），同样不切篇，
        // 等发布结束后再打开重发；否则新编辑器会与在途任务抢同一篇草稿。
        if BearyPublishCenter.shared.isPublishing(draftId: draft.draftId) {
            showToast(message: BearyRepeatedCopy.publishing)
            return
        }
        // 109：切篇先重置草稿状态——此前全程不碰 draftStatusLevel、不调
        // updateDraftStatusLabel()，工具栏状态行残留上一篇文案；对照组
        // resetEditorToBlank()/clearDraftAndFiles() 都会清状态并刷新。
        // 只清状态行，不改草稿保存逻辑（currentDraftId 等恢复原样走下文）。
        draftStatusLevel = nil
        updateDraftStatusLabel()
        draftTimer?.invalidate()
        removeAllImageViews()
        // 切篇即换发布绑定：上一篇的发起账号不带到新篇，新篇首次点发布时重新捕获。
        publishOriginAccountId = nil
        // P0-1：切篇即按箱内草稿所属的当前账号重绑打开时绑定——箱内
        // 草稿来自当前账号桶，之后自动保存写该账号的桶，不沿用旧绑定。
        composerOriginAccountId = currentAccountIdForPublish()
        // P1-4：切到新篇，已发布标记清掉。
        publishedCurrentDraft = false
        currentDraftId = draft.draftId
        draftClientReq = draft.clientReq
        draftTimeZoneName = draft.tzName
        selectedDiaryDate = draft.diaryDate
        if let bookId = draft.bookId { selectedBookId = bookId }
        weatherIsAutoFilled = draft.weatherAutoFilled ?? false
        locationIsAutoFilled = draft.locationAutoFilled ?? false
        draftSyncBaseUpdatedAt = draft.syncBaseUpdatedAt
        // 只留本机（数据层）：箱内切篇原样承接该草稿的状态。
        composerDeviceOnly = draft.deviceOnly
        // 内联图预填：先从 draft.images 里分出内联图片键（只进 inlineGifKeys，
        // 不进图片条；[gif:] 记号引用的才是内联图，见 BearyGIF.isInlineImageKey），
        // 再 setBody/setHeadline——否则首渲时 [gif:] 解析不到 key。
        inlineGifKeys = draft.images.compactMap { $0.serverKey.nonBlank }.filter { BearyGIF.isInlineImageKey($0, content: draft.content, title: draft.title ?? "") }
        for key in inlineGifKeys { prefetchGIFFirstFrame(key: key) }
        setBodyAttributedText(draft.content)
        applyBodyLineHeight()
        // 草稿续写：标题回填进新输入框。
        setHeadlineText(draft.title)
        selectedTags = (draft.tags ?? []).normalizedTags
        selectedWeather = BearyText.isValidWeatherKey(draft.weather) ? draft.weather : nil
        selectedTemperature = BearyText.validatedTemperatureC(draft.temperature)
        // 切草稿：上一篇在途自动填天气回包即过期作废，不覆盖新篇天气（见 weatherFetchGeneration）。
        weatherFetchGeneration += 1
        refreshSelectedChips()
        refreshTagsRow()
        selectedQuote = restoredQuote(from: draft)
        // 批 E：草稿箱打开某篇时位置同款恢复。
        let boxLocation = DiaryLocation(name: draft.locationName, district: draft.locationDistrict, latitude: draft.locationLatitude, longitude: draft.locationLongitude, country: draft.locationCountry, region: draft.locationRegion, city: draft.locationCity, street: draft.locationStreet)
        selectedLocation = boxLocation.isEmpty ? nil : boxLocation
        refreshMetaRow()
        setQuotePanelOpen(false)
        // 视频日记恢复（草稿箱切篇：旧项已由上方的 removeAllImageViews 清掉，
        // 见 restoreVideoItem；无视频的草稿不建项）。
        if let draftVideo = draft.video {
            restoreVideoItem(from: draftVideo, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
        }
        // 语音日记恢复（草稿箱切篇：旧项同款已清，见 restoreVoiceItem；
        // 无录音的草稿不建项）。
        if let draftVoice = draft.voice {
            restoreVoiceItem(from: draftVoice, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
        }
        for img in draft.images {
            // 内联图不进图片条（只进 inlineGifKeys，见上）。
            guard img.serverKey.map({ BearyGIF.isInlineImageKey($0, content: draft.content, title: draft.title ?? "") }) != true else { continue }
            // N119：空 serverKey 且无本地文件是无效项，跳过不堵保存；有本地文件按待传恢复。
            guard img.serverKey.nonBlank != nil || img.localFile != nil || img.originalFile != nil else { continue }
            // 媒体迁移片4：旧版 failed 项有本地文件即归一化为
            // 闲置（同 restoreDraft 口径）；无本地文件才真失败。
            let failed = img.state == .failed && img.localFile == nil && img.serverKey.nonBlank == nil
            let item = createImageItem(localImage: nil, key: img.serverKey.nonBlank, uploading: false, localFile: img.localFile, failed: failed)
            item.liveVideoKey = img.liveVideoKey
            // B1：待传实况才带本地视频文件名（已上传项只留 liveVideoKey，
            // 视频已在服务端，不再读本地 mov）；pending/failed 项按
            // state 原样建项，续传/重试走下文解码后的同一格。
            if img.liveVideoKey == nil {
                item.liveVideoFile = img.liveVideoFile
            }
            // 上传画质：恢复上传方式标记（与 restoreDraft 同款口径）。
            // 老草稿（无方式且无原图文件）按压缩计；无方式但有原图文件时按设置走；
            // 原图文件已不在时按压缩回落，不静默丢图。
            item.uploadMode = BearyUploadMode(rawValue: img.uploadMode ?? "")
            item.originalFile = img.originalFile
            item.originalBytes = img.originalBytes
            item.originalOversize = img.originalOversize
            if item.uploadMode == .original, let originalFile = item.originalFile,
               !BearyDraftImageStore.originalExists(originalFile) {
                if item.key == nil { item.failed = true }
                item.fellBackFromOriginal = false
            } else if item.uploadMode == nil, item.originalFile == nil {
                item.uploadMode = .compressed
            } else if item.uploadMode == nil {
                item.uploadMode = BearyUploadQuality.modeForNewImage
            }
            insertImageItem(item)
            // 只有 key 的老项走远程缩略图；有本地文件的项等后台解码后填图。
            if img.localFile == nil, let key = img.serverKey.nonBlank,
               let url = BearyImageURLs.imageURL(key: key, thumb: true) {
                item.imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 84 * UIScreen.main.scale)
            }
        }
        // 文件附件恢复（草稿箱切篇：先清旧篇行、再按新篇草稿恢复；只认草稿目录
        // 里还在的文件，文件不在即丢项，不谎称有）。
        attachmentItems = []
        for item in draft.attachments ?? [] {
            guard let url = BearyDiaryAttachmentStore.draftFileURL(for: item, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            attachmentItems.append(item)
        }
        refreshAttachmentRow()
        refreshImageStripVisibility()
        // 本地图后台解码（失败态不解码，重试点图时再读盘），解完再续传。
        // B1：待传实况视频同批读回内存（见 decodeRestoredImages），
        // 读不到的记 liveVideoMissing，续传时跳过、不静默变静态。
        // 内联图不进解码（无本地文件，见上）。
        let decodingImages = draft.images.filter { $0.serverKey.map({ BearyGIF.isInlineImageKey($0, content: draft.content, title: draft.title ?? "") }) != true }
        decodeRestoredImages(decodingImages, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId) { [weak self] decoded, liveVideos in
            guard let self = self else { return }
            self.applyRestoredImages(decoded: decoded, liveVideos: liveVideos)
            self.resumePendingUploads()
            // 录屏批 (c) 同款：草稿箱恢复的异步解码收尾时同步一次发布态。
            self.updatePublishState()
        }
        updateCountLabel()
        refreshQuoteSection()
        refreshToolStrip()
        refreshDraftPillWidth()
        verifyRestoredQuote()
        // 录屏批 (c) 同款：草稿箱恢复后同步一次发布启用态，放全部刷新之后。
        updatePublishState()
        // P1-17：切草稿后正文区高度同步（先按新正文定高、再同步高度缓存、
        // 最后按新高重算 sheet 高，避免正文区停在旧篇高度）。
        updateTextViewHeight()
        lastTextViewContentHeight = textView.contentSize.height
        updatePreferredContentSize()
        // 箱内草稿无已存天气时自动取当地天气（见 autoFillWeatherIfNeeded；有已存天气不重取）。
        autoFillWeatherIfNeeded()
    }

    /// 只拆视图不删文件（切草稿时旧篇文件仍归旧篇所有，删文件只在丢弃/发布成功时做）。
    func removeAllImageViews() {
        // 切篇时在途的选图准备一并作废——旧批的项不再记入待定集
        //（其后台回调仍会走 stillThere 门，不再收尾旧批）。
        pendingChoiceAwaiting = []
        pendingChoiceBatchItems = []
        // 切草稿/重置时撤销缓冲一并提交（旧缓冲项不跟进新篇，见 commitPendingRemoval）。
        commitPendingRemoval()
        for item in imageItems {
            imageStackView.removeArrangedSubview(item.container)
            item.container.removeFromSuperview()
        }
        imageItems = []
        refreshImageStripVisibility()
        // 视频同款：切篇／重置时行撤下、在途上传取消（不删本地文件——
        // 文件仍属旧篇草稿记录，sweep 按引用保留，见 referencedLocalFiles）。
        if let item = videoItem {
            cancelVideoUpload(for: item)
        }
        setVideoItem(nil)
    }
}

// MARK: - 今天页自动保存

extension BearyComposerViewController {

    /// 输入停顿 2.5 秒自动保存为今天的日记：走 didTapPublish 同一路径
    /// （新建成篇/编辑更新同一篇，媒体/天气/地点/模板口径全同），
    /// 不另造保存逻辑。组词中/录音中/发布中/空内容不触发，下一笔输入
    /// 重新排队；登录门等拦截仍走 didTapPublish 原口径出提示。
    func scheduleTodayAutoSave() {
        todayAutoSaveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.flushTodayAutoSave()
        }
        todayAutoSaveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: workItem) // beary-lint: allow
    }

    func flushTodayAutoSave() {
        todayAutoSaveWorkItem?.cancel()
        todayAutoSaveWorkItem = nil
        guard todayMode, !isPublishing, !isDraftExitSaving,
              voiceRecorder == nil, presentedViewController == nil else { return }
        guard !trimmedContent().isEmpty || hasPublishableContent() else { return }
        didTapPublish()
    }

    func scrollToTopForToday() {
        scrollView.setContentOffset(
            CGPoint(x: 0, y: -scrollView.contentInset.top),
            animated: BearyMotion.animated(true))
    }
}
