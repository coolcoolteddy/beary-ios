import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText

// O-2 拆分：编辑器草稿（自 BearyComposerViewController.swift 纯搬移，零行为变化）

extension BearyComposerViewController {

    /// The ordinary draft and edit checkpoint retain the same complete
    /// video snapshot, including pending local files and upload state.
    func makeDraftVideoSnapshot() -> BearyDraftVideoItem? {
        guard let item = videoItem else {
            // Editing an older video-only diary with incomplete poster/duration
            // may not produce a row. Retain its original reference in a
            // checkpoint so text/tag edits are not treated as empty.
            if !editVideoRemoved, let entry = editingEntry,
               let key = entry.videoKey, !key.isEmpty {
                return BearyDraftVideoItem(serverKey: key, posterKey: entry.videoPosterKey,
                    duration: entry.videoDuration, state: .uploaded)
            }
            return nil
        }
        let state: BearyDraftImageState
        if item.serverKey != nil {
            state = .uploaded
        } else if item.failed {
            state = .failed
        } else {
            state = .pending
        }
        return BearyDraftVideoItem(localFile: item.localFile, serverKey: item.serverKey,
            posterKey: item.posterKey, posterFile: item.posterFile, duration: item.checkpointDurationKnown ? item.duration : nil,
            width: item.width, height: item.height, state: state, isOriginal: item.isOriginal,
            uploadId: item.uploadId, nextPartIndex: item.nextPartIndex, partSize: item.partSize,
            totalParts: item.totalParts, partEtags: item.partEtags,
            fileSize: item.fileSize > 0 ? item.fileSize : nil, mimeType: item.mimeType)
    }

    // MARK: - 编辑模式回填（只读原值，不碰草稿）


    /// 编辑回填：引用只按当前本地源实时显示，缺失或不可见保留 ID 占位。
    func setupEditContent() {
        guard editDocumentClearIsCurrent, let entry = editingEntry else { return }
        // 面板现为通顶底 sheet，回填直接写编辑器（顶栏无标题，2026-12-14 删）。
        // 正文/标题/心情/天气只首次回填：补拉二次调用 setupEditContent 时用户可能已在
        // 加载期间改过，补拉在途输入未冻结（见 refreshPublishingInputFreeze），无条件重填
        // 会把手改静默盖回服务端旧值；与气温/位置/@ 的 editQuoteFetchAttempted 守卫同款口径。
        if !editQuoteFetchAttempted {
            resetMetadataForDocumentReplacement()
            loadOriginalEditSongIfNeeded()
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
        // Editing is a readback of the saved diary, not permission to sample today's environment.
        // A host entry can contain a legacy quote snapshot. It is never
        // authorization to show the source: resolve the source itself now.
        if let quoteId = entry.quoteId ?? entry.quote?.id {
            lockedQuote = resolvedLocalQuote(quoteId: quoteId)
        }
        refreshQuoteSection()
        refreshToolStrip()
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
        if !editVoiceRemoved, !editVoiceRefillUnknown, voiceItem == nil {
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

    /// The daily archive is a single local bucket. Resolve exactly once;
    /// display fallback and partial reads cannot authorize quoted content.
    func localQuoteEntry(quoteId: String) -> Entry? {
        let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId ?? SessionManager.localAccountId
        return BearyEntrySyncStore.strictQuoteSource(accountId: accountId, entryId: quoteId)
    }

    /// The preview is transient; only the ID survives persistence. Resolve
    /// the newest source before projecting it (do not fall back to an older,
    /// visible duplicate when the newest copy is locked).
    func resolvedLocalQuote(quoteId: String) -> SelectedQuote {
        guard let entry = localQuoteEntry(quoteId: quoteId),
              let quote = SelectedQuote(visibleSource: entry) else {
            return SelectedQuote.reference(quoteId: quoteId)
        }
        return quote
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
                guard self.editDocumentClearIsCurrent, !self.editQuoteClearedByUser,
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
        guard editDocumentClearIsCurrent else { return }
        let names = imageItems.compactMap { $0.localFile }
        BearyDraftImageStore.deletePairsIfUnreferencedAsync(names, forAccount: composerOriginAccountId ?? BearyDraftStore.currentAccountId,
                                                          clearTicket: editDocumentClearTicket)
    }

    // MARK: - 草稿

    // P2：isEditDirty() 为死代码（无调用点），直接删除，不接入其比较口径。


    struct DraftScope: Equatable {
        let document: Int
        let editing: Bool
        let entry: String?
        let origin: Int?
        let account: Int?
        let owner: BearyBookmarkProjection.Owner
    }

    private var draftScope: DraftScope {
        DraftScope(document: draftDocumentIdentity.generation, editing: isEditMode,
                   entry: editingEntry?.id, origin: composerOriginAccountId,
                   account: BearyDraftStore.currentAccountId, owner: BearyBookmarkStore.currentOwner())
    }

    struct DraftRevision: Equatable {
        let scope: DraftScope
        let draftId: String?
        let request: String?
        let version: Int
        let change: UInt64
    }

    private var draftRevision: DraftRevision {
        DraftRevision(scope: draftScope, draftId: currentDraftId, request: draftClientReq,
                      version: editorEditVersion, change: draftChangeSerial)
    }

    // 主队列一次性调度。到达上限的工作项一旦排好，后续输入不能再撤掉它。
    // 单调时钟只约束主线程可运行时拍快照的时间，不约束后台暂停或落盘耗时。
    final class DraftSaveTimer {
        let scope: DraftScope
        private let limit: DispatchTime
        private var deadline: DispatchTime?
        private var pending: DispatchWorkItem?

        init(scope: DraftScope, now: DispatchTime) {
            self.scope = scope
            limit = now + .seconds(5)
        }

        func invalidate() {
            pending?.cancel()
            pending = nil
            deadline = nil
        }

        func arm(now: DispatchTime, action: @escaping () -> Void) {
            if deadline == limit { return }
            let target = min(limit, now + .milliseconds(400))
            invalidate()
            deadline = target
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.deadline == target else { return }
                self.pending = nil
                self.deadline = nil
                action()
            }
            pending = item
            DispatchQueue.main.asyncAfter(deadline: target, execute: item)
        }
    }

    func scheduleDraftSave() {
        if !editDocumentClearIsCurrent { retireClearedEditDocument(); return }
        guard !isDraftExitSaving, !initialHandoffRejected, !hasMarkedText else { return }
        draftStatusHideWorkItem?.cancel()
        draftStatusHideWorkItem = nil
        draftChangeSerial &+= 1
        let now = DispatchTime.now()
        let scope = draftScope
        if draftTimer?.scope != scope {
            draftTimer?.invalidate()
            draftTimer = DraftSaveTimer(scope: scope, now: now)
        }
        guard let timer = draftTimer else { return }
        timer.arm(now: now) { [weak self, weak timer] in
            guard let self, let timer, self.draftTimer === timer else { return }
            // 组字期间保留原期限，等下一次已提交变更或显式补存，不轮询。
            guard !self.hasMarkedText, self.draftScope == timer.scope else { return }
            self.draftTimer = nil
            if isEditMode {
                self.saveEditCheckpointNow()
            } else {
                self.saveDraftNow()
            }
        }
    }

    /// 慢保存才显“保存中…”：saveDraftNow 入队后 400ms 未完成才调。
    func showDraftSavingUI() {
        draftSavingShown = true
        showSavingBanner()
    }

    /// Y6：切语言换根前冲刷待保存草稿——与切后台同款路径（新建态 saveDraftNow／
    /// 编辑态 saveEditCheckpointNow）。换根会同步释放编辑器，deinit 只作废 timer
    /// 不落盘；必须在换根前调。写盘已入队 BearyDraftStore.ioQueue，调完即可换根，
    /// 不必等回调。
    func flushDraftBeforeLanguageChange() {
        flushDraftBeforeBackground()
    }

    // 一次入队对应一个独立对象。串行写队列的完成闭包持有它，即使编辑器
    // 已释放，任务仍能由该笔完成或到期准确收尾。旧对象永远读不到新句柄。
    @MainActor final class DraftFlight {
        let revision: DraftRevision
        let deletionId: String?
        private let onExpiry: (DraftFlight) -> Void
        private var task: UIBackgroundTaskIdentifier = .invalid
        private var request = 0
        private(set) var expired = false
        private(set) var finished = false
        private(set) var succeeded = false
        var failurePresented = false
        var requestedBackground: Bool { request != 0 }

        init(_ revision: DraftRevision, deletionId: String?, onExpiry: @escaping (DraftFlight) -> Void) {
            self.revision = revision
            self.deletionId = deletionId
            self.onExpiry = onExpiry
        }

        func protect() {
            guard !finished, !expired, task == .invalid else { return }
            request &+= 1
            let attempt = request
            let name = revision.scope.editing ? "beary_edit_checkpoint_flush" : "draft-flush"
            let id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
                guard let self, self.request == attempt, !self.finished, !self.expired else { return }
                self.expired = true
                self.endTask()
                self.onExpiry(self)
            }
            task = id
            if expired || finished { endTask() }
        }

        private func endTask() {
            let id = task
            task = .invalid
            if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
        }

        @discardableResult
        func finish(_ ok: Bool) -> Bool {
            guard !finished else { return false }
            finished = true
            succeeded = ok && !expired
            endTask()
            return true
        }
    }

    private func acceptsDraftFlight(_ flight: DraftFlight) -> Bool {
        draftFlight === flight && !flight.expired && !initialHandoffRejected &&
            !publishedCurrentDraft && editDocumentClearIsCurrent && flight.revision == draftRevision
    }

    @objc func flushDraftBeforeBackground() {
        cancelImageReorderPreview()
        guard editDocumentClearIsCurrent else { retireClearedEditDocument(); return }
        guard !initialHandoffRejected, !publishedCurrentDraft else { return }
        // 即使正在组字/退出，也可以保护已经入队的已提交快照。
        if let flight = draftFlight, flight.revision.scope == draftScope { flight.protect() }
        guard !hasMarkedText, !isDraftExitSaving else { return }
        if let timer = draftTimer, timer.scope != draftScope { return }
        if let flight = draftFlight {
            if acceptsDraftFlight(flight), !flight.finished || flight.succeeded { return }
            if draftTimer == nil, flight.revision.scope != draftScope { return }
        }
        saveDraftNow(background: true)
    }

    @objc func presentBackgroundFlushFailureIfNeeded() {
        guard let flight = draftFlight, acceptsDraftFlight(flight), flight.revision.scope.editing,
              flight.requestedBackground, flight.finished, !flight.succeeded,
              !flight.failurePresented else { return }
        flight.failurePresented = true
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
            showSavingBanner()
        } else {
            updateDraftStatusLabel()
        }
        refreshPublishingInputFreeze()
    }

    /// The draft ID and its time zone are captured together on the first use.
    /// Exit saving, regular saving and direct publish all reuse the same identity.
    func ensureCurrentDraftIdentity() {
        guard currentDraftId == nil else { return }
        currentDraftId = BearyDraftStore.newDraftId()
        clearedCurrentDraftId = nil
        if draftTimeZoneName == nil {
            draftTimeZoneName = editingEntry?.tzName ?? TimeZone.current.identifier
        }
    }

    /// The publication request and draft ID must be allocated before the snapshot
    /// is persisted; exit saving only needs the ID until saveDraftNow runs.
    func ensureCurrentDraftPublicationIdentity() {
        if draftClientReq == nil {
            draftClientReq = BearyDraftStore.newClientReq()
        }
        ensureCurrentDraftIdentity()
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
        let snapshotGeneration = draftDocumentIdentity.generation
        ensureCurrentDraftIdentity()
        let snapshotDraftId = currentDraftId
        setDraftExitSaving(true)
        saveDraftNow { [weak self] result in
            guard let self = self else { return }
            guard self.draftDocumentIdentity.matches(snapshotGeneration) else {
                completion(DraftSaveResult(succeeded: false, hadPreviousSavedVersion: true))
                return
            }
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
            if self.editorEditVersion != snapshotVersion {
                if attempt < 3 {
                    self.saveDraftVersionedForExit(attempt: attempt + 1, completion: completion)
                } else {
                    // 最新内容仍未确认落盘时，绝不放行切篇/重置。
                    self.draftStatusLevel = 0
                    self.setDraftExitSaving(false)
                    completion(DraftSaveResult(succeeded: false, hadPreviousSavedVersion: true))
                }
                return
            }
            self.setDraftExitSaving(false)
            completion(result)
        }
    }

    func beginDraftSaveFlight(background: Bool, deletionId: String? = nil) -> DraftFlight {
        draftTimer?.invalidate()
        draftTimer = nil
        let flight = DraftFlight(draftRevision, deletionId: deletionId) { [weak self] expired in
            guard let self, self.draftFlight === expired, self.editDocumentClearIsCurrent,
                  !self.publishedCurrentDraft, !self.initialHandoffRejected,
                  self.draftRevision == expired.revision, self.draftSavingShown,
                  !self.isDraftExitSaving else { return }
            self.draftSavingShown = false
            self.draftStatusLevel = nil
            self.updateDraftStatusLabel()
        }
        draftFlight = flight
        if background { flight.protect() }
        return flight
    }

    func flushPendingDraftSaveForBackground() {
        guard draftTimer != nil || draftFlight != nil else { return }
        flushDraftBeforeBackground()
    }

    /// 立即落盘（主线程只拍快照，整库读/写走 BearyDraftStore.ioQueue；写盘本身已是原子替换）。
    /// completion 在主线程回调（存完才开草稿箱 / 保留后才关编辑器等顺序敏感路径用），
    /// 回调带 DraftSaveResult：关闭路径须按 succeeded 决定是否走 onCancelled，
    /// 失败时不关闭、留页提示重试（P0：此前无条件关闭，失败红字随页面消失）。
    func saveDraftNow(background: Bool = false, completion: ((DraftSaveResult) -> Void)? = nil) {
        guard !initialHandoffRejected else {
            completion?(DraftSaveResult(succeeded: false, hadPreviousSavedVersion: false))
            return
        }
        guard editDocumentClearIsCurrent else {
            retireClearedEditDocument()
            completion?(DraftSaveResult(succeeded: false, hadPreviousSavedVersion: false))
            return
        }
        // 审计四轮增量 09：编辑模式不写草稿，但写独立检查点（防崩溃丢修改）。
        // 此处不再假装成功——回传检查点的真实成败，关闭/保留路径按它决定
        // 是否留页重试（新建态同款口径）；写盘按入队账号分桶（见 saveEditCheckpointNow）。
        if isEditMode {
            saveEditCheckpointNow(background: background) { succeeded in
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
        // 组字可能替换整篇，去掉 marked 范围后的空串不能作为删除依据。
        // 正文、标题落字后都会重新安排保存。未落盘时不放行依赖成功的操作。
        guard !hasMarkedText else {
            completion?(DraftSaveResult(succeeded: false, hadPreviousSavedVersion: false))
            return
        }
        // clientReq 与 draftId 都是本篇草稿创建时生成一次，之后全程复用（含发布重试），
        // 成功拿到 entry id 前绝不换——服务端靠 clientReq 做发布幂等，本地靠 draftId 分篇。
        // 空稿首次删除会先解绑当前 ID。仅同一文档、账号及版本的重试可复用原目标。
        let retryDeletionId: String?
        if let previous = draftFlight, previous.revision == draftRevision, !previous.succeeded {
            retryDeletionId = previous.deletionId
        } else {
            retryDeletionId = nil
        }
        ensureCurrentDraftPublicationIdentity()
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
            let deletingId = retryDeletionId ?? draftIdValue
            currentDraftId = nil
            clearedCurrentDraftId = nil
            draftClientReq = nil
            draftTimeZoneName = nil
            selectedDiaryDate = nil
            selectedDiaryInstantMs = nil
            refreshMetaRow()
            // 删篇走 deleteAsyncReporting（ioQueue 内删，完成后回主线程刷新状态与 pill，
            // 并回传成败——此前 deleteAsync 不回传，删篇失败会被关闭路径当成功关掉）。
            // 状态只在仍是空篇时清：删盘期间用户已开始写新篇（currentDraftId 已换）
            // 时不碰新篇的状态行，pill 宽度刷新无妨（审计第 25 项：纯图标固定 44，无计数）；删篇失败时置红，与写盘失败同口径。
            // R14 P1-7：在途计数（回包时 endDraftSaveFlight，退后台补存据此等）。
            let flight = beginDraftSaveFlight(background: background, deletionId: deletingId)
            let deletingAccount = composerOriginAccountId ?? BearyDraftStore.currentAccountId
            let deletingGeneration = draftDocumentIdentity.generation
            let ticket = editDocumentClearTicket
            // Capture before enqueue; undo may clear the live slot before
            // this queued row deletion executes.
            let retainedAttachment = pendingRemovedAttachment?.item
            BearyDraftStore.deleteAsyncReporting(draftId: deletingId, forAccount: deletingAccount, ticket: ticket,
                                                preservingAttachment: retainedAttachment) { [weak self] deleted in
                guard flight.finish(deleted) else { return }
                if deleted {
                    _ = BearyLocalClearDurableState.withLocalMutation(ticket) {
                        BearyDraftSongStore.set(nil, draftId: deletingId)
                    }
                }
                guard let self = self else { return }
                if self.acceptsDraftFlight(flight),
                   self.draftDocumentIdentity.matches(deletingGeneration), self.currentDraftId == nil {
                    self.draftStatusLevel = deleted ? nil : 0
                    self.updateDraftStatusLabel()
                    self.refreshDraftPillWidth()
                }
                // 删篇失败时旧文件原样保留（见 deleteAsyncReporting 注释），
                // 故失败即按“旧版还在”计，关闭文案不夸大成整篇已丢。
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
        let transcriptRecord: BearyTranscriptRecord
        if voiceItem != nil {
            guard let confirmed = transcriptRowView.snapshotForDraft() else {
                draftStatusLevel = 0
                updateDraftStatusLabel()
                completion?(DraftSaveResult(succeeded: false, hadPreviousSavedVersion: currentDraftId != nil))
                return
            }
            transcriptRecord = confirmed
        } else { transcriptRecord = BearyTranscriptRecord() }
        let draftVoice: BearyDraftVoiceItem? = voiceItem.map {
            BearyDraftVoiceItem(voiceId: $0.voiceId, duration: $0.duration, fileExtension: $0.fileExtension,
                                transcriptText: transcriptRecord.transcriptText,
                                transcriptState: transcriptRecord.state.rawValue,
                                transcriptInserted: transcriptRecord.inserted,
                                transcriptSourceHash: transcriptRecord.sourceHash)
        }
        let draftVideo = makeDraftVideoSnapshot()
        let videoLease = videoItem?.draftMediaLease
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
            quoteAuthorName: nil,
            quoteAuthorAvatar: nil,
            quoteCreatedAt: nil,
            quoteContent: nil,
            quoteImages: [],
            quoteIsPublic: nil,
            quoteVisibility: nil,
            quoteDeleted: selectedQuote?.isDeleted ?? false,
            tzName: draftTimeZoneName,
            deviceOnly: composerDeviceOnly,
            diaryDate: selectedDiaryDate,
            diaryInstantMs: selectedDiaryInstantMs,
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
        let ticket = editDocumentClearTicket
        let sessionGeneration = SessionManager.shared.currentSessionGeneration
        let authEpoch = SessionManager.shared.currentAuthEpoch
        let songSnapshot = selectedSong
        let saveDocumentGeneration = draftDocumentIdentity.generation
        // 审计二轮 05：保存发起时拍下编辑版本，落盘期间继续输入会使版本 +1；
        // 完成回调须同时校验版本，旧保存不把新内容提前标成“已保存”。
        let saveBaselineVersion = editorEditVersion
        // R14 P1-7：在途计数（回包时 endDraftSaveFlight，退后台补存据此等）。
        let flight = beginDraftSaveFlight(background: background)
        draftSavingShown = false
        draftSavingShowWorkItem?.cancel()
        let showWork = DispatchWorkItem { [weak self] in
            guard let self, self.acceptsDraftFlight(flight), !flight.finished else { return }
            self.showDraftSavingUI()
        }
        draftSavingShowWorkItem = showWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: showWork)
        BearyDraftStore.ioQueue.async { [weak self] in
            // Item may be removed before this queued snapshot commits.
            defer { withExtendedLifetime(videoLease) {} }
            var foundCurrentDraft = false
            let savedCurrentDraft = BearyLocalClearDurableState.withLocalMutation(ticket) {
                guard SessionManager.shared.currentSessionGeneration == sessionGeneration,
                      SessionManager.shared.currentAuthEpoch == authEpoch else { return false }
                // The outer finite claim already owns admission. A second
                // check after mark would split the admitted draft + song work.
                BearyDraftStore.writeLock.lock()
                defer { BearyDraftStore.writeLock.unlock() }
                let writeSucceeded = BearyDraftStore.save(draft, forAccount: saveAccountId)
                // 保存级别跟随图片状态：有失败/未上传的图 = 1（已保存，图片还没上传完），否则 2；
                // 落盘失败 = 0（失败红字）。saveAll 是原子写，失败时旧库原样保留，
                // 故已有草稿更新失败时回读仍命中旧版本——必须以 save 的 Bool 为准，
                // 回读只作辅助确认（save 成功仍回读不到本篇同样判失败），不得以回读
                // 命中掩盖写失败；多槽下必须按 draftId 查本篇，不能用“库非空”当成功信号。
                // 审计第 25 项：回读循环只确认本篇是否存在（foundCurrentDraft），
                // 不再计总数——总数此前只供已删除的 setDraftPillCount 使用。
                for savedDraft in BearyDraftStore.loadAll(forAccount: saveAccountId) {
                    if savedDraft.draftId == draftIdValue {
                        foundCurrentDraft = true
                    }
                }
                // 成功 = 写盘成功且回读确认本篇存在；任一不成立均为失败。
                let savedCurrentDraft = writeSucceeded && foundCurrentDraft
                guard savedCurrentDraft else { return false }
                return BearyDraftSongStore.set(songSnapshot, draftId: draftIdValue)
            } ?? false
            DispatchQueue.main.async {
                guard flight.finish(savedCurrentDraft), let self else { return }
                guard self.editDocumentClearIsCurrent else {
                    if self.draftFlight === flight { self.retireClearedEditDocument() }
                    completion?(DraftSaveResult(succeeded: false, hadPreviousSavedVersion: false))
                    return
                }
                // 显式关闭仍收到真实写入结果，后台回包只影响自己的任务。
                if self.draftSavingShowWorkItem === showWork {
                    self.draftSavingShowWorkItem?.cancel()
                    self.draftSavingShowWorkItem = nil
                }
                if self.acceptsDraftFlight(flight),
                   self.draftDocumentIdentity.matches(saveDocumentGeneration),
                   self.currentDraftId == draftIdValue,
                   BearyDraftStore.currentAccountId == saveAccountId,
                   self.editorEditVersion == saveBaselineVersion {
                    if savedCurrentDraft { self.proveHandoffDraft(draft, accountId: saveAccountId) }
                    if savedCurrentDraft == false {
                        self.draftStatusLevel = 0
                        self.updateDraftStatusLabel(animated: true)
                    } else if self.draftSavingShown || self.isDraftExitSaving {
                        // 显形过才短显已保存后淡出；快存不补闪。
                        self.draftStatusLevel = hasUnsavedImageSnapshot ? 1 : 2
                        self.updateDraftStatusLabel(animated: true)
                        if !self.isDraftExitSaving {
                            let hideWork = DispatchWorkItem { [weak self] in
                                guard let self, self.acceptsDraftFlight(flight) else { return }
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
                    self.refreshDraftPillWidth()
                }
                // 原子写：失败时旧文件原样保留，故失败后回读仍命中本篇
                // 即等价于写盘前已有旧版；成功时该位恒真、无意义，关闭文案只在失败时读它。
                completion?(DraftSaveResult(succeeded: savedCurrentDraft, hadPreviousSavedVersion: foundCurrentDraft))
            }
        }
    }

    /// FAB 打开时的草稿恢复（E1-3）：整库读与图片、视频回收走 BearyDraftStore.ioQueue，
    /// 本地图解码走图片后台队列，主线程只填字段与建项；恢复完成 350ms 后 toast（网页同款）。
    func restoreDraft() {
        // 审计第 26 项：打开编辑器时记下编辑版本与草稿身份基线（主线程、
        // 入队前拍定）。读盘在后台队列，落地时任一基线变化都说明用户已
        // 动过编辑器或已切篇，整单跳过恢复，不覆盖已填字段。
        let restoreBaselineVersion = editorEditVersion
        let restoreDocumentGeneration = draftDocumentIdentity.generation
        let restoreMetadataScope = currentMetadataScope()
        let restoreBaselineDraftId = currentDraftId
        let restoreBaselineClearedDraftId = clearedCurrentDraftId
        // P0-1：恢复读盘认打开时绑定的账号（入队前捕获，执行中不再重读
        // 全局值，与 saveDraftNow 的捕获口径一致）；两次读都用同一捕获值，
        // 重登后不把新号桶的草稿恢复进旧编辑器。
        let restoreAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        let ticket = editDocumentClearTicket
        BearyDraftStore.ioQueue.async { [weak self] in
            // 普通草稿快照只用于恢复。读取失败时跳过恢复与清理。
            guard let read = BearyLocalClearDurableState.withLocalMutation(ticket, {
                BearyDraftStore.loadAllResult(forAccount: restoreAccountId)
            }), case .success(let allDrafts) = read else {
                // An unreadable draft store is not proof that the current document is new.
                // Do not auto-fill, or enqueue a metadata save, from an unknown source.
                return
            }
            // 纯自动空稿不自动恢复（2026-12-22）：留在草稿箱可清理，
            // 新编辑器重新定位，换地方地址自然更新。
            guard let draft = allDrafts.first, draft.hasContent else {
                // 无草稿即新编辑器：自动取当地天气（主线程调，见 autoFillWeatherIfNeeded）。
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.draftDocumentIdentity.matches(restoreDocumentGeneration) else { return }
                    let current = self.currentMetadataScope()
                    guard current.owner == restoreMetadataScope.owner,
                          self.acceptsMetadata(current) else { return }
                    self.metadataFreshDocumentOwner = current.owner
                    self.autoFillWeatherIfNeeded()
                }
                return
            }
            // 只回收图片和视频，引用由草稿库在写锁内重新核对。
            // 共享附件目录还供编辑检查点和已导入但尚未存稿的文件使用。
            // 无法从草稿快照或文件年龄证明附件已无主，恢复时不清扫该目录。
            _ = BearyLocalClearDurableState.withLocalMutation(ticket) {
                BearyDraftStore.withStrictReferencedLocalFiles(forAccount: restoreAccountId) { referenced in
                    BearyDraftImageStore.sweep(keeping: referenced, accountId: restoreAccountId)
                }
            }
            DispatchQueue.main.async {
                guard let self = self, self.editDocumentClearIsCurrent else { return }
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
                guard self.draftDocumentIdentity.matches(restoreDocumentGeneration),
                      self.currentMetadataScope().owner == restoreMetadataScope.owner,
                      self.acceptsMetadata(self.currentMetadataScope()),
                      self.editorEditVersion == restoreBaselineVersion,
                      self.currentDraftId == restoreBaselineDraftId,
                      self.clearedCurrentDraftId == restoreBaselineClearedDraftId,
                      !self.deletedDraftIdsSinceOpen.contains(draft.draftId) else { return }
                let wasEmptyBeforeRestore = self.textView.text.isEmpty
                guard wasEmptyBeforeRestore else { return }
                self.replaceDraftDocument(with: draft, accountId: restoreAccountId)
                // 恢复续写光标置末尾，单位 UTF-16。
                if self.view.window == nil || self.textView.isFirstResponder {
                    self.textView.selectedRange = NSRange(location: self.textView.attributedText.length, length: 0)
                }
            }
        }
    }



    /// Restore the reference, not the old snapshot. The source may have been
    /// locked, archived or removed since this draft was last edited.
    func restoredQuote(from draft: BearyDraft) -> SelectedQuote? {
        guard let quoteId = draft.quoteId else { return nil }
        return SelectedQuote.reference(quoteId: quoteId, deleted: draft.quoteDeleted)
    }

    func verifyRestoredQuote() {
        guard let quote = selectedQuote, !quote.isDeleted else { return }
        selectedQuote = resolvedLocalQuote(quoteId: quote.entryId)
        refreshQuoteSection()
        refreshToolStrip()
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
        guard editDocumentClearIsCurrent else { retireClearedEditDocument(); return }
        draftTimer?.invalidate()
        draftTimer = nil
        draftFlight = nil
        let ticket = editDocumentClearTicket
        // 本地文件名先快照：删库是异步的，回调时 imageItems 可能已被重置。
        let localNames = imageItems.compactMap { $0.localFile }
        // 视频本地文件（mp4＋封面）随丢弃一起清，但仍需核共享桶
        // 引用与在途租约；发布成功同样走引用核对。
        let discardVideoFile = videoItem?.localFile
        let discardVideoPosterFile = videoItem?.posterFile
        let discardVideoAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        let draftIdValue = currentDraftId
        // 归属账号先捕获再清绑定：删记录与删图须删打开时绑定账号的桶（清绑定后 composerOriginAccountId 已是 nil）。
        let clearAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        stopWeatherIntro()
        currentDraftId = nil
        clearedCurrentDraftId = nil
        draftClientReq = nil
        draftTimeZoneName = nil
        selectedDiaryDate = nil
        selectedDiaryInstantMs = nil
        // 发布绑定与打开时绑定随篇清掉：丢弃/发布成功后不再有“本篇发起账号”，
        // 下一篇发布重新捕获，不被旧绑定误拦。
        publishOriginAccountId = nil
        composerOriginAccountId = nil
        draftStatusLevel = nil
        updateDraftStatusLabel()
        if let draftIdValue = draftIdValue {
            BearyDraftStore.deleteAsyncReporting(draftId: draftIdValue, forAccount: clearAccountId, ticket: ticket) { [weak self] deleted in
                guard BearyLocalClearDurableState.acceptsLocalMutation(ticket) else { return }
                if deleted {
                    _ = BearyLocalClearDurableState.withLocalMutation(ticket) {
                        BearyDraftSongStore.set(nil, draftId: draftIdValue)
                    }
                }
                guard let self = self else { return }
                if deleted {
                    // P2-11：记录已确认删除，删图走 ioQueue（删前再核对引用），不在主线程同步删。
                    BearyDraftImageStore.deletePairsIfUnreferencedAsync(localNames, excludingDraftId: nil, forAccount: clearAccountId, clearTicket: ticket)
                    BearyDraftImageStore.deleteDiaryVideoIfUnreferencedAsync(
                        [discardVideoFile, discardVideoPosterFile].compactMap { $0 }, accountId: discardVideoAccountId)
                } else if notifyOnDeleteFailure {
                    self.showToast(message: NSLocalizedString("composer.draft.delete_failed", comment: ""))
                }
                self.refreshDraftPillWidth()
            }
        } else {
            // 无草稿记录：只有未落盘的本地图，同样走后台队列清掉。
            BearyDraftImageStore.deletePairsIfUnreferencedAsync(localNames, excludingDraftId: nil, forAccount: clearAccountId, clearTicket: ticket)
            BearyDraftImageStore.deleteDiaryVideoIfUnreferencedAsync(
                [discardVideoFile, discardVideoPosterFile].compactMap { $0 }, accountId: discardVideoAccountId)
            refreshDraftPillWidth()
        }
    }

    // MARK: - 草稿箱（BearyDraftBoxViewController 由草稿箱代理新建文件提供，只调用不定义）


    @objc func didTapDraftBox() {
        guard attachmentImportBatch == nil else { showToast(message: BearyRepeatedCopy.saving); return }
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
        guard canLeavePendingVideoSelection() else { return }
        // 未选字时不能按空稿直接开箱，或预先分配切稿身份。
        if hasMarkedText {
            showToast(message: NSLocalizedString("composer.marked_text_unfinished", comment: ""))
            return
        }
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
            guard self.attachmentImportBatch == nil else { return }
            if self.presentedViewController != nil || self.isDraftBoxPresenting { return }
            guard self.canLeavePendingVideoSelection() else { return }
            // A page sheet need not call viewWillDisappear. No remote
            // edit may land between the exit save and the user's selection.
            self.stopWeatherIntro()
            self.retireRealtimeEditor()
            let boxID = UUID()
            self.realtimeDraftBox = boxID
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
                    // P1-16：只清 currentDraftId 会让新篇复用旧幂等键——
                    // 删“正在写”草稿时 clientReq 一并清掉，下次落盘重新生成。
                    self.draftClientReq = nil
                    // 2026-11-14：光清槽位不够——编辑器里还留着这篇内容，
                    // 下次落盘会以新 id 把它复活；整页清成空白。打开时绑定
                    // 的原账号不随空白重置（新篇落盘仍走原账号桶）。
                    let originAccount = self.composerOriginAccountId
                    self.resetEditorToBlank(preservingUndoDraftId: deletedId)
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
                if self.currentDraftId == nil, draft.draftId == self.clearedCurrentDraftId,
                   !self.hasEditorContent() {
                    self.loadDraftFromBox(draft)
                }
            }
            let resume: () -> Void = { [weak self] in
                guard let self, self.realtimeDraftBox == boxID else { return }
                self.realtimeDraftBox = nil
                self.isDraftBoxPresenting = false
                self.startRealtimeEditorIfEligible()
            }
            box.onBoxDismissed = resume
            let presented = BearySystemSheet.present(box, from: self) { [weak self] in
                guard let self, self.realtimeDraftBox == boxID else { return }
                self.isDraftBoxPresenting = false
            }
            if !presented { resume() }
        }
        if hasEditorContent() {
            // 保存失败时不开箱：失败时当前内容只在内存，箱内切篇
            // （loadDraftFromBox）无脏检查、直接覆盖编辑器，切篇即抹除。
            // 留页提示重试；成功时走原路径不变。
            saveDraftVersionedForExit { [weak self] result in
                guard self != nil else { return }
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
        guard canLeavePendingVideoSelection() else { return }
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
    func resetEditorToBlank(preservingUndoDraftId: String? = nil) {
        replaceDraftDocument(with: nil, accountId: nil, preservingUndoDraftId: preservingUndoDraftId)
    }

    func startBlankDraftForReminder() {
        replaceDraftDocument(with: nil, accountId: composerOriginAccountId)
    }

    /// 卸载上一文档的工作态；草稿记录/文件仍归上一文档，
    /// 保存/丢弃只由调用方决定，替换本身不删保留的媒体。
    private func beginDraftDocumentReplacement() {
        if DiaryStamp.enabled { stampBoard.reset() }
        retireRealtimeEditor()
        invalidateHandoffDonation(clearProof: true)
        draftDocumentIdentity.replace()
        attachmentImportBatch = nil
        editorEditVersion += 1
        draftTimer?.invalidate()
        draftTimer = nil
        draftFlight = nil
        draftSavingShowWorkItem?.cancel()
        draftSavingShowWorkItem = nil
        draftStatusHideWorkItem?.cancel()
        draftStatusHideWorkItem = nil
        draftSavingShown = false
        draftStatusLevel = nil
        setDraftExitSaving(false)
        resetMetadataForDocumentReplacement()
        videoPickGeneration += 1
        for item in imageItems { cancelUpload(for: item) }
        // 先在旧身份下结束撤销缓冲，再解绑旧媒体。
        removeAllImageViews()
        cancelVoiceRecording()
        voiceImport = nil
        pendingVoiceCapture = nil
        pendingVoiceItem?.playerView.stopPlayback()
        pendingVoiceItem = nil
        voiceTranscribeAfterFly = false
        setVoiceItem(nil)
        attachmentItems = []
        originalAttachments = []
        refreshAttachmentRow()
        inlineGifKeys = []
        gifFirstFrames = [:]
        hashTokenTagKeys = []
        lastTagHashBodyLength = 0
        hideTagHashBar()
        hideMentionBar()
        selectedSong = nil
        originalEditSong = nil
        editSongIntent = nil
        selectedBookId = nil
        bookSelectionChanged = false
        composerDeviceOnly = false
        originalTags = []
        originalLocation = nil
        // 不让上一篇的撤销历史回写正文或标题。
        textView.undoManager?.removeAllActions()
        headlineField.undoManager?.removeAllActions()
        inlineMoodRefreshPending = false
        publishOriginAccountId = nil
        publishedCurrentDraft = false
        clearedCurrentDraftId = nil
    }

    /// 草稿身份、字段、媒体一次替换。首开恢复、箱内切篇、空白新建
    /// 都走同一个入口，不在每条路径分别猜哪些可选字段需清空。
    private func replaceDraftDocument(with draft: BearyDraft?, accountId: Int?, preservingUndoDraftId: String? = nil) {
        beginDraftDocumentReplacement()
        let replacementOwner = BearyBookmarkStore.currentOwner()
        metadataFreshDocumentOwner = draft == nil ? replacementOwner : nil
        voiceDocument = .init(draftDocumentIdentity, session: replacementOwner, ticket: editDocumentClearTicket)
        // 新白稿按既有新建规则重取默认日记本，而不是继承旧篇当前字段。
        composerOriginAccountId = accountId
        currentDraftId = draft?.draftId
        clearedCurrentDraftId = preservingUndoDraftId
        draftClientReq = draft?.clientReq
        draftTimeZoneName = draft?.tzName
        selectedDiaryDate = draft?.diaryDate
        selectedDiaryInstantMs = draft?.diaryInstantMs
        weatherIsAutoFilled = draft?.weatherAutoFilled ?? false
        locationIsAutoFilled = draft?.locationAutoFilled ?? false
        draftSyncBaseUpdatedAt = draft?.syncBaseUpdatedAt
        composerDeviceOnly = draft?.deviceOnly ?? false
        selectedBookId = draft?.bookId
        if let draft {
            selectedSong = BearyDraftSongStore.song(draftId: draft.draftId)
        } else {
            restoreInitialBookSelection()
        }
        let content = draft?.content ?? ""
        let title = draft?.title
        inlineGifKeys = (draft?.images ?? []).compactMap { $0.serverKey.nonBlank }.filter {
            BearyGIF.isInlineImageKey($0, content: content, title: title ?? "")
        }
        for key in inlineGifKeys { prefetchGIFFirstFrame(key: key) }
        setBodyAttributedText(content)
        applyBodyLineHeight()
        setHeadlineText(title)
        textView.undoManager?.removeAllActions()
        headlineField.undoManager?.removeAllActions()
        selectedTags = (draft?.tags ?? []).normalizedTags
        // 从新正文重建其标签派生集；不把旧篇的 token 解绑规则带进来。
        let body = textView.attributedText?.string ?? ""
        hashTokenTagKeys = Set(hashTokenRanges(in: body).map { $0.name.lowercased() })
        lastTagHashBodyLength = (body as NSString).length
        selectedWeather = BearyText.isValidWeatherKey(draft?.weather) ? draft?.weather : nil
        selectedTemperature = BearyText.validatedTemperatureC(draft?.temperature)
        selectedQuote = draft.flatMap { restoredQuote(from: $0) }
        let location = DiaryLocation(name: draft?.locationName, district: draft?.locationDistrict,
                                     latitude: draft?.locationLatitude, longitude: draft?.locationLongitude,
                                     country: draft?.locationCountry, region: draft?.locationRegion,
                                     city: draft?.locationCity, street: draft?.locationStreet)
        selectedLocation = location.isEmpty ? nil : location
        setQuotePanelOpen(false)
        if let draftVideo = draft?.video {
            restoreVideoItem(from: draftVideo, accountId: accountId)
        }
        if let draftVoice = draft?.voice {
            restoreVoiceItem(from: draftVoice, accountId: accountId)
        }
        // 缺件不等于用户删除。保留合法引用，附件行按实际本地文件状态提示；
        // 后续写作和自动保存仍使用完整引用列。
        attachmentItems = BearyDiaryAttachmentStore.draftReferencesForEditor(draft?.attachments ?? [])
        refreshAttachmentRow()
        // 解码回包以文档代次为准；重新打开同一草稿也不能接旧工作。
        let generation = draftDocumentIdentity.generation
        if let draft {
            restoreDraftDocumentImages(draft, accountId: accountId, generation: generation)
        }
        refreshSelectedChips()
        refreshTagsRow()
        updateCountLabel()
        refreshMetaRow()
        refreshImageStripVisibility()
        refreshQuoteSection()
        refreshToolStrip()
        updateDraftStatusLabel()
        refreshDraftPillWidth()
        updatePublishState()
        updateTextViewHeight()
        lastTextViewContentHeight = textView.contentSize.height
        updatePreferredContentSize()
        // 此时新文档全部字段都明确落地，再允许后台任务写入。
        verifyRestoredQuote()
        if let draft { proveHandoffDraft(draft, accountId: accountId) }
        if draft == nil { autoFillWeatherIfNeeded() }
        startRealtimeEditorIfEligible()
    }


    /// 草稿箱打开某篇：正文/心情/图片/天气/@/引用按 v3 原样恢复；之后再保存、
    /// 发布、丢弃都只针对这一篇（currentDraftId 已切到该篇）。
    /// 第 25 轮 18 项：容器侧草稿箱选篇后载入——与编辑器内草稿箱 onOpen 同路径。
    func openDraftFromBox(_ draft: BearyDraft) {
        loadDraftFromBox(draft)
    }

    func loadDraftFromBox(_ draft: BearyDraft) {
        if isEditMode { return }
        guard canLeavePendingVideoSelection() else { return }
        guard attachmentImportBatch == nil else { showToast(message: BearyRepeatedCopy.saving); return }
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
        replaceDraftDocument(with: draft, accountId: currentAccountIdForPublish())
    }

    /// Both saved drafts and edit checkpoints restore the same Live Photo and
    /// original-image metadata. Their item admission and async ownership remain separate.
    func restoreImageItemMediaMetadata(_ img: BearyDraftImageItem, into item: ComposerImageItem) {
        item.liveVideoKey = img.liveVideoKey
        if img.liveVideoKey == nil {
            item.liveVideoFile = img.liveVideoFile
        }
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
    }

    private func restoreDraftDocumentImages(_ draft: BearyDraft, accountId: Int?, generation: Int) {
        for img in draft.images {
            // 内联图不进图片条（只进 inlineGifKeys，见上）。
            guard img.serverKey.map({ BearyGIF.isInlineImageKey($0, content: draft.content, title: draft.title ?? "") }) != true else { continue }
            // N119：空 serverKey 且无本地文件是无效项，跳过不堵保存；有本地文件按待传恢复。
            guard img.serverKey.nonBlank != nil || img.localFile != nil || img.originalFile != nil else { continue }
            // 媒体迁移片4：旧版 failed 项有本地文件即归一化为
            // 闲置（同 restoreDraft 口径）；无本地文件才真失败。
            let failed = img.state == .failed && img.localFile == nil && img.serverKey.nonBlank == nil
            let item = createImageItem(localImage: nil, key: img.serverKey.nonBlank, uploading: false, localFile: img.localFile, failed: failed)
            restoreImageItemMediaMetadata(img, into: item)
            insertImageItem(item)
            // 只有 key 的老项走远程缩略图；有本地文件的项等后台解码后填图。
            if img.localFile == nil, let key = img.serverKey.nonBlank,
               let url = BearyImageURLs.imageURL(key: key, thumb: true) {
                item.imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 84 * UIScreen.main.scale)
            }
        }
        let decodingImages = draft.images.filter {
            $0.serverKey.map { BearyGIF.isInlineImageKey($0, content: draft.content, title: draft.title ?? "") } != true
        }
        decodeRestoredImages(decodingImages, accountId: accountId) { [weak self] decoded, liveVideos in
            guard let self, self.draftDocumentIdentity.matches(generation) else { return }
            self.applyRestoredImages(decoded: decoded, liveVideos: liveVideos)
            self.resumePendingUploads()
            self.updatePublishState()
        }
    }


    /// 只拆视图不删文件（切草稿时旧篇文件仍归旧篇所有，删文件只在丢弃/发布成功时做）。
    func removeAllImageViews() {
        cancelImageReorderPreview()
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
