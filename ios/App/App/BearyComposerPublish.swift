import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText

// O-2 拆分：编辑器发布（自 BearyComposerViewController.swift 纯搬移，零行为变化）

extension BearyComposerViewController {

    // MARK: - 编辑检查点（审计四轮增量 09）


    /// 当前编辑与服务端原文是否不一致（正文/标题/心情/天气/气温/位置/图片/实况/标签/引用）。
    /// 与原文一致时不写检查点（已有的也清掉），避免无意义的恢复提示；
    /// 编辑态保存钮的启用态也复用本口径（见 updatePublishState）。

    func isEditDirtyVsOriginal() -> Bool {
        guard let entry = editingEntry else { return false }
        if committedContent() != (entry.content ?? "") { return true }
        if headlineText != (entry.title ?? "") { return true }
        if selectedWeather != entry.weather { return true }
        if selectedTemperature != entry.temperatureC { return true }
        if selectedLocation != originalLocation { return true }
        if uploadedImageKeys() != (entry.images ?? []) { return true }
        if imageItems.contains(where: { $0.key == nil && $0.localFile != nil }) { return true }
        if uploadedLiveVideos() != (entry.liveVideos ?? [:]) { return true }
        // 视频：已上传 key 与原篇 video_key 比对；上传中／失败／未上传的
        // 视频行本身即改动（保存门已拦住上传中态，这里只判脏）。
        if uploadedVideo()?.key != entry.videoKey { return true }
        if videoItem != nil && uploadedVideo() == nil { return true }
        if selectedTags != originalTags { return true }
        // 引用：补拉在途/失败时 lockedQuote 尚未回填（nil），此时不判脏——
        // 否则打开即误判改过，退出会误弹丢弃提示；重试成功回填后即恢复准确。
        if !editQuoteFetchInFlight && !editQuoteFetchFailed && lockedQuote?.entryId != originalQuoteId() { return true }
        return false
    }

    /// 按当前编辑器状态拍检查点快照（图片条按 08 同款口径：有 key 或有本地文件
    /// 的项都进快照，未上传图 pending 态、失败图 failed 态）。
    func buildEditCheckpoint(entryId: String, accountId: Int) -> BearyDraftStore.BearyEditCheckpoint {
        var images: [BearyDraftImageItem] = []
        for item in imageItems {
            guard item.key != nil || item.localFile != nil else { continue }
            let state: BearyDraftImageState
            if item.key != nil {
                state = .uploaded
            } else if item.failed {
                state = .failed
            } else {
                state = .pending
            }
            // B1：待传实况随 liveVideoFile 进检查点（与草稿保存同款）；不带它，
            // 恢复时视频读不回、续传只剩静图，实况静默变静态。
            images.append(BearyDraftImageItem(localFile: item.localFile, serverKey: item.key, state: state, liveVideoKey: item.liveVideoKey, liveVideoFile: item.liveVideoFile, uploadMode: item.uploadMode?.rawValue, originalFile: item.originalFile, originalBytes: item.originalBytes, originalOversize: item.originalOversize))
        }
        return BearyDraftStore.BearyEditCheckpoint(
            entryId: entryId,
            accountId: accountId,
            content: committedContent(),
            title: headlineText.isEmpty ? nil : headlineText,
            weather: selectedWeather,
            temperature: selectedTemperature,
            tags: selectedTags,
            locationName: selectedLocation?.name,
            locationDistrict: selectedLocation?.district,
            locationLatitude: selectedLocation?.latitude,
            locationLongitude: selectedLocation?.longitude,
            locationCountry: selectedLocation?.country,
            locationRegion: selectedLocation?.region,
            locationCity: selectedLocation?.city,
            locationStreet: selectedLocation?.street,
            images: images,
            quoteId: lockedQuote?.entryId,
            mentionedUserId: editingEntry?.mentionedUserId,
            mentionCleared: false,
            updatedAt: Date().timeIntervalSince1970)
    }

    /// 立即写检查点（主线程只拍快照，写盘走 BearyDraftStore.ioQueue，主线程回传
    /// 真实成败）。与原文一致时不写盘、清掉旧检查点并回传成功。
    func saveEditCheckpointNow(completion: ((Bool) -> Void)? = nil) {
        guard let entryId = editingEntry?.id, !entryId.isEmpty else {
            completion?(false)
            return
        }
        // 第三轮审计第 5 项：切到另一账号后不写检查点——不把原账号的修改
        // 写进新号桶，内容仍在内存与原号检查点里；按失败回传，关闭／冲刷
        // 路径沿旧口径留页重试。
        guard !isEditOriginMismatch() else {
            completion?(false)
            return
        }
        guard isEditDirtyVsOriginal() else {
            // 冲突后留住检查点（见 editConflictCheckpointKept）：当前版已存盘，
            // 回填后现场与新版一致即判不脏，旧口径会清掉刚存的版。
            if !editConflictCheckpointKept {
                BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: editCheckpointAccountId())
            }
            completion?(true)
            return
        }
        guard let accountId = editCheckpointAccountId() else {
            completion?(false)
            return
        }
        let checkpoint = buildEditCheckpoint(entryId: entryId, accountId: accountId)
        // 空检查点（标题正文双空）不存盘：正文空时发布被禁、提交不到 PUT，
        // 快照无可恢复的修改；有旧检查点一并清掉，防它留到下次打开误弹恢复框。
        guard !checkpoint.isEmptyText else {
            BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: editCheckpointAccountId())
            completion?(true)
            return
        }
        BearyDraftStore.ioQueue.async {
            let ok = BearyDraftStore.saveEditCheckpoint(checkpoint, forAccount: accountId)
            DispatchQueue.main.async {
                completion?(ok)
            }
        }
    }

    /// 编辑器回填完成后查一次检查点（每实例只弹一次；补拉二次调用时回填
    /// 未完成不查，末尾钩子天然只在完整回填后跑）。检查点与服务端原文
    /// 一致时不提示、直接清掉；不一致才挂起提示（viewDidAppear 后弹）。
    /// 回包时若用户已开始改（editorEditVersion 已变），不再提示——新改动
    /// 已由防抖检查点接管，旧检查点已被覆盖，提示只会问用户自己的新输入。
    func maybeOfferEditCheckpointRestore() {
        guard isEditMode, !editCheckpointPromptShown, pendingEditCheckpoint == nil,
              let entryId = editingEntry?.id, !entryId.isEmpty else { return }
        // 第三轮审计第 5 项：恢复读盘认打开时绑定的原账号，不随重登改读新号桶。
        let accountId = editCheckpointAccountId()
        let baselineVersion = editorEditVersion
        BearyDraftStore.ioQueue.async { [weak self] in
            let checkpoint = BearyDraftStore.loadEditCheckpoint(entryId: entryId, forAccount: accountId)
            let checkpointError = BearyDraftStore.lastEditCheckpointError
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard let checkpoint = checkpoint else {
                    // 审计三轮 03：检查点已损坏——原始文件与备份都保留，告诉用户，
                    // 只有明确放弃才清掉，不自动删、不静默丢。
                    if let error = checkpointError, error.entryId == entryId {
                        self.editCheckpointPromptRetries = 0
                        self.maybePresentCorruptCheckpointPrompt(error: error, entryId: entryId)
                    }
                    return
                }
                guard self.isEditMode, self.editingEntry?.id == entryId,
                      self.editorEditVersion == baselineVersion,
                      self.pendingEditCheckpoint == nil else { return }
                // 空检查点（标题正文双空）直接丢弃、不弹恢复框：它是更早一次
                // 删光正文后防抖存下的快照，恢复只会把原文盖空；正文空本就发不出去。
                if checkpoint.isEmptyText {
                    BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: accountId)
                    return
                }
                guard self.editCheckpointDiffersFromOriginal(checkpoint) else {
                    BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: accountId)
                    return
                }
                self.editCheckpointPromptRetries = 0
                self.pendingEditCheckpoint = checkpoint
                self.maybePresentEditCheckpointPrompt()
            }
        }
    }

    /// 检查点与当前服务端原文是否不一致（与 isEditDirtyVsOriginal 同口径，
    /// 只是比对对象是检查点快照而非编辑器现场值）。
    func editCheckpointDiffersFromOriginal(_ checkpoint: BearyDraftStore.BearyEditCheckpoint) -> Bool {
        guard let entry = editingEntry else { return false }
        if checkpoint.content != (entry.content ?? "") { return true }
        if (checkpoint.title ?? "") != (entry.title ?? "") { return true }
        if checkpoint.weather != entry.weather { return true }
        if checkpoint.temperature != entry.temperatureC { return true }
        let checkpointLocation = DiaryLocation(name: checkpoint.locationName, district: checkpoint.locationDistrict, latitude: checkpoint.locationLatitude, longitude: checkpoint.locationLongitude, country: checkpoint.locationCountry, region: checkpoint.locationRegion, city: checkpoint.locationCity, street: checkpoint.locationStreet)
        let checkpointLocationValue: DiaryLocation? = checkpointLocation.isEmpty ? nil : checkpointLocation
        if checkpointLocationValue != originalLocation { return true }
        let checkpointKeys = checkpoint.images.compactMap { $0.serverKey }
        if checkpointKeys != (entry.images ?? []) { return true }
        if checkpoint.images.contains(where: { $0.serverKey == nil && $0.localFile != nil }) { return true }
        let checkpointLiveVideos = Dictionary(checkpoint.images.compactMap { img -> (String, String)? in
            guard let key = img.serverKey, let liveKey = img.liveVideoKey else { return nil }
            return (key, liveKey)
        }, uniquingKeysWith: { first, _ in first })
        if checkpointLiveVideos != (entry.liveVideos ?? [:]) { return true }
        if checkpoint.quoteId != originalQuoteId() { return true }
        if checkpoint.mentionedUserId != entry.mentionedUserId { return true }
        if checkpoint.mentionCleared, entry.mentionedUserId != nil { return true }
        return false
    }

    /// 弹恢复提示（viewDidAppear 后；存量引用提示在上时等 1 秒重试、最多 3 次，
    /// 仍被挡时放弃本次提示、检查点留盘，下次进编辑器再问）。
    func maybePresentEditCheckpointPrompt() {
        guard isEditMode, !editCheckpointPromptShown, let checkpoint = pendingEditCheckpoint else { return }
        guard composerDidAppear else { return }
        guard presentedViewController == nil else {
            guard editCheckpointPromptRetries < 3 else { return }
            editCheckpointPromptRetries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self = self else { return }
                self.maybePresentEditCheckpointPrompt()
            }
            return
        }
        editCheckpointPromptShown = true
        pendingEditCheckpoint = nil
        let message = NSLocalizedString("composer.edit_checkpoint.restore_message", comment: "")
        // 底部弹窗口径（#932）：新弹窗一律走通用确认底 sheet，不再新写居中 Alert。
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("composer.recover.title", comment: ""), message: message, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.recover.action", comment: ""), style: .default, handler: { [weak self] in
                guard let self = self else { return }
                self.applyEditCheckpoint(checkpoint)
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.recover.discard", comment: ""), style: .destructive, handler: { [weak self] in
                guard let self = self else { return }
                if let entryId = self.editingEntry?.id, !entryId.isEmpty {
                    BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: self.editCheckpointAccountId())
                }
            }),
        ])
    }

    /// 损坏检查点提示（审计三轮 03）：解码失败或身份不符时弹一次——原始文件与
    /// 损坏备份都保留在盘上，用户明确点“放弃并清除”才清掉；点“暂不处理”则留盘，
    /// 下次进编辑器再问。弹层被挡时与恢复提示同款 1 秒重试、最多 3 次。
    func maybePresentCorruptCheckpointPrompt(error: BearyDraftStore.EditCheckpointLoadError, entryId: String) {
        guard isEditMode, !editCheckpointPromptShown else { return }
        guard composerDidAppear else { return }
        guard presentedViewController == nil else {
            guard editCheckpointPromptRetries < 3 else { return }
            editCheckpointPromptRetries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self = self else { return }
                self.maybePresentCorruptCheckpointPrompt(error: error, entryId: entryId)
            }
            return
        }
        editCheckpointPromptShown = true
        let message: String
        switch error {
        case .corrupt:
            message = NSLocalizedString("composer.recover.damaged_message", comment: "")
        case .identityMismatch:
            message = NSLocalizedString("account.changed_checkpoint", comment: "")
        }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("composer.recover.failed_title", comment: ""), message: message, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.recover.discard_and_clear", comment: ""), style: .destructive, handler: { [weak self] in
                guard let self = self else { return }
                BearyDraftStore.clearEditCheckpointAsync(entryId: entryId)
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.recover.not_now", comment: ""), style: .cancel, handler: nil),
        ])
    }

    /// 把检查点内容应用回编辑器（正文/标题/天气/气温/位置/图片条）。
    /// 编辑永久可改，不再按期限冻结；检查点本身不清——仍是未提交的修改，
    /// 再崩溃仍可恢复；提交成功（performUpdate）或取消时才清。
    func applyEditCheckpoint(_ checkpoint: BearyDraftStore.BearyEditCheckpoint) {
        setBodyAttributedText(checkpoint.content)
        setHeadlineText(checkpoint.title)
        selectedWeather = checkpoint.weather
        selectedTemperature = checkpoint.temperature
        selectedTags = checkpoint.tags ?? []
        // 原快照仍以服务端原篇为准（不是检查点值），否则恢复后的标签改动
        // 与原快照相同、PUT 漏发 tags，改动丢了。
        originalTags = editingEntry?.tags ?? []
        let checkpointLocation = DiaryLocation(name: checkpoint.locationName, district: checkpoint.locationDistrict, latitude: checkpoint.locationLatitude, longitude: checkpoint.locationLongitude, country: checkpoint.locationCountry, region: checkpoint.locationRegion, city: checkpoint.locationCity, street: checkpoint.locationStreet)
        selectedLocation = checkpointLocation.isEmpty ? nil : checkpointLocation
        // 引用恢复（审计 #47）：引用被删 → 清 lockedQuote；引用换成别篇 → 按 id 拉回被引篇重建（见 restoreCheckpointQuote）。
        if checkpoint.quoteId != lockedQuote?.entryId {
            if checkpoint.quoteId == nil {
                lockedQuote = nil
                refreshQuoteSection()
            } else if let quoteId = checkpoint.quoteId {
                restoreCheckpointQuote(quoteId: quoteId)
            }
        }
        refreshSelectedChips()
        refreshTagsRow()
        refreshMetaRow()
        rebuildImageItemsFromCheckpoint(checkpoint.images, accountId: checkpoint.accountId)
        refreshImageStripVisibility()
        updateTextViewHeight()
        updatePublishState()
        // 检查点无已存天气时自动取当地天气（见 autoFillWeatherIfNeeded；有已存天气不重取）。
        autoFillWeatherIfNeeded()
    }

    /// 检查点引用换篇恢复：按 id 拉被引篇，按选引用页同款字段重建 lockedQuote；
    /// 失败时立 editQuoteFetchFailed 禁发（防 PUT 误清引用），检查点留盘不删，
    /// 下次重进编辑器可再问恢复。
    func restoreCheckpointQuote(quoteId: String) {
        editQuoteFetchInFlight = true
        refreshQuoteSection()
        updatePublishState()
        BearyAPI.shared.fetchEntry(id: quoteId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.editQuoteFetchInFlight = false
                switch result {
                case .success(let entry):
                    guard let entryId = entry.id, let content = entry.content else {
                        self.editQuoteFetchFailed = true
                        self.pendingCheckpointQuoteId = quoteId
                        self.refreshQuoteSection()
                        self.updatePublishState()
                        return
                    }
                    self.editQuoteFetchFailed = false
                    self.pendingCheckpointQuoteId = nil
                    self.lockedQuote = SelectedQuote(entryId: entryId, content: content, createdAt: entry.createdAt, authorName: entry.authorName, authorAvatar: entry.authorAvatar, authorId: entry.authorId, isMine: entry.isMine, authorHandle: entry.authorHandle, images: entry.images ?? [], isPublic: entry.isPublic == true, publishAt: entry.publishAt, imgDims: entry.imgDims, isDeleted: false, visibility: entry.visibility)
                    self.refreshQuoteSection()
                    self.updatePublishState()
                case .failure:
                    self.editQuoteFetchFailed = true
                    self.pendingCheckpointQuoteId = quoteId
                    self.refreshQuoteSection()
                    self.updatePublishState()
                }
            }
        }
    }

    /// 按检查点重建图片条：原图与未上传本地图都建项；本地缩略图后台解码后
    /// 贴回，随后按草稿恢复同款 resumePendingUploads（有本地文件、无 key、
    /// 非失败态自动重传；失败态等用户点图重试）。
    func rebuildImageItemsFromCheckpoint(_ images: [BearyDraftImageItem], accountId: Int? = nil) {
        removeAllImageViews()
        for img in images {
            let item = createImageItem(localImage: nil, key: img.serverKey, uploading: false, localFile: img.localFile, failed: img.state == .failed)
            item.liveVideoKey = img.liveVideoKey
            // B1：待传实况才带本地视频文件名（已上传项只留 liveVideoKey，
            // 视频已在服务端，不再读本地 mov）；pending/failed 项按
            // state 原样建项，续传/重试走下文解码后的同一格（与草稿恢复同款）。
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
                item.uploadMode = .compressed
                item.originalFile = nil
                item.originalBytes = nil
                item.originalOversize = false
                item.fellBackFromOriginal = true
            } else if item.uploadMode == nil, item.originalFile == nil {
                item.uploadMode = .compressed
            } else if item.uploadMode == nil {
                item.uploadMode = BearyUploadQuality.modeForNewImage
            }
            insertImageItem(item)
            if img.localFile == nil, let key = img.serverKey, let url = BearyImageURLs.imageURL(key: key, thumb: true) {
                item.imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 84 * UIScreen.main.scale)
            }
        }
        // 本地图后台解码与草稿恢复共用 decodeRestoredImages：待传实况视频同批
        // 读回内存，读不到的记 liveVideoMissing 并提示重选，不静默变静态。
        let decodingImages = images
        decodeRestoredImages(decodingImages, accountId: accountId) { [weak self] decoded, liveVideos in
            guard let self = self else { return }
            self.applyRestoredImages(decoded: decoded, liveVideos: liveVideos)
            self.resumePendingUploads()
            self.updatePublishState()
        }
    }

    // MARK: - 取消与发布


    /// 边缘右滑开拖前的预检谓词（与 didTapCancel 的三道即时拒绝门控同口径，
    /// 供 BearyEdgeDismiss 在手势 .began 调用）：发布/保存进行中、引用面板
    /// 开着、已有弹层在上时都返回 false，此时手势不启动跟手。
    /// 草稿保存失败只能在松手走原流程时才知道，预检拦不住——松手时被拒，
    /// 视图滑回原位（见 didTapCancel 保存失败分支的 transform 复位）。
    func canBeginEdgeCancel() -> Bool {
        // B2：关闭已在途时不启动第二段边缘关闭（与 didTapCancel 的守卫同口径）。
        if isClosing { return false }
        if isPublishing { return false }
        // R14 P1-6：退出保存进行中不另起一条边缘退出——第一笔退出已在等
        // 写盘回包，新手势进来只会与它抢同一篇快照；返回 false 让手势
        // 把视图滑回原位，第一笔退出照常走完。
        if isDraftExitSaving { return false }
        if quotePanelOpen { return false }
        if presentedViewController != nil { return false }
        return true
    }

    /// R14 P2-13：边缘返回的保存等待反馈入口（SceneDelegate 的
    /// onEdgeSwipeCompleted 改走这里，不再直调 didTapCancel）。
    /// 松手过阈值后编辑器维持偏移等写盘回包，旧流程等待期无任何可读反馈；
    /// 等待期的冻结＋状态行“保存中…”＋转圈由 didTapCancel 自身在新建态
    /// 调 performCloseSave 之前立态（setDraftExitSaving），
    /// 成功时随关页消失，失败时由 performCloseSave 的终态分支
    /// 清态、按保存级别刷新状态行（停转、红字“草稿保存失败”）；多轮重存
    /// （#1002 式版本复核）的等待同样覆盖，因为状态只在最终回包时才被刷新。
    /// 注意：这里不预立退出保存态——预立会在 didTapCancel 里撞上 P1-6
    /// 守卫（isDraftExitSaving 时只 toast、直接返回 true），保存根本没跑、
    /// 清态分支又因 proceeding 为 true 不触发，编辑器卡死在偏移位置
    /// （只能强退）。
    /// 编辑态取消是同步的（清临时文件后立即 onCancelled），无等待、不立反馈。
    /// 被拒（发布在途／面板开着／已有弹层）时没进保存流程，清态、不留反馈。
    @objc func didTapCancelFromEdgeSwipe() -> Bool {
        let proceeding = didTapCancel()
        if !proceeding && isDraftExitSaving {
            // 被拒（发布在途／面板开着／已有弹层）：没进保存流程，不留反馈。
            setDraftExitSaving(false)
        }
        return proceeding
    }

    /// 供容器边缘手势调用：与取消钮同一流程（发布在途只 toast、引用面板
    /// 开着只退面板、其余存草稿/清临时文件后经 onCancelled 关页），不得另起
    /// 一条直接 dismiss 的关闭路径。
    /// 返回值：true 表示退出已在进行（即将关页，或草稿保存已提交、关页随后发生），
    /// false 表示本次取消被拒，边缘手势应在 false 时把跟手滑走的视图滑回原位。
    /// 审计 M2：三道即时拒绝门控另见 canBeginEdgeCancel（手势 .began 预检同口径）。
    /// B2：关闭进行中守卫（isClosing）与 canBeginEdgeCancel 同口径。
    @objc func didTapCancel() -> Bool {
        // B2：关闭进行中守卫（取消钮与边缘关闭共用同一入口）：快速连点
        // 只接一次关闭流程；在途关闭再次点按直接忽略，不重走保存、
        // 不重复调 onCancelled。成功关闭随编辑器消失，不复位；失败或
        // 留页时由 performCloseSave 复位，之后再点关闭可重走流程。
        if isClosing { return false }
        // P1-7：发布/保存进行中时取消键不走取消流程，给进行中提示（与 didTapPublish
        // 首行 isPublishing 守卫同口径；真取消在途请求属结构改动，本批不做）。
        // 发布后台化：isPublishing 在交接给发布中心瞬间即置，随后编辑器
        // 直接退出；发布在后台完成，不存在半截退出的状态。
        // 编辑器现为底 sheet（试效果）：抓手下滑与左边缘右滑都经
        // didTapCancelFromEdgeSwipe 走本函数，容器侧 onCancelled 在新建态
        // 只从本函数触发，故不存在另一条在途关闭路径。
        if isPublishing {
            showToast(message: isEditMode ? BearyRepeatedCopy.saving : BearyRepeatedCopy.publishing)
            return false
        }
        // R14 P1-6：退出保存进行中再点取消不重走取消流程——第一笔退出已在
        // 等写盘回包，重入只会多写一轮、并可能把 onCancelled 调两次；只给
        // 进行中提示（状态行已显“保存中…”＋转圈）。返回 true 表示退出已在
        // 进行，边缘手势不复位、等第一笔走完。
        if isDraftExitSaving {
            showToast(message: NSLocalizedString("repeated.saving", comment: ""))
            return true
        }
        // qp-mode 下取消键是“返回”，只退面板，不走整编取消流程（网页同款）。
        if quotePanelOpen {
            setQuotePanelOpen(false)
            return false
        }
        // presented 守卫（选人器/裁剪/草稿箱同款）：已有弹层在上时不动作。
        if presentedViewController != nil { return false }
        // B2：到此已确定退出，立下进行中标记（编辑态同步关、新建态异步
        // 保存关，两分支都走本标记）。
        isClosing = true
        if isEditMode {
            // A2（Notion 2026-11-10）：取消时有未保存修改先确认；无修改按旧口径直接关。
            // 旧「决议第 4 项 B：取消直接关，不弹确认」已由 Li 2026-11-10 授权作废。
            // 脏判断用 isEditDirtyVsOriginal（现场值比原文，与检查点版同口径）。
            // 变基并集：清检查点走主线 forAccount 口径（#1215 第三轮审计第 5 项），
            // 切号后清原号文件、不误删新号文件。
            guard isEditDirtyVsOriginal() else {
                commitPendingRemoval()
                deleteEditLocalFiles()
                // 冲突后留住检查点（见 editConflictCheckpointKept）：看完另一版
                // 直接退出时不删刚存的当前版，下次打开经恢复提示找回。
                if let entryId = editingEntry?.id, !entryId.isEmpty, !editConflictCheckpointKept {
                    BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: editCheckpointAccountId())
                }
                onCancelled?()
                return true
            }
            // 有未保存修改：弹确认才丢弃；继续编辑／叉叉／遮罩／下滑关闭都留在编辑器。
            // B2：isClosing 已在上文立下，留页路径必须复位＋解冻，否则取消钮再也点不动。
            BearyConfirmSheet.show(from: self, title: NSLocalizedString("composer.discard.title", comment: ""), message: NSLocalizedString("composer.discard.message", comment: ""), actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.discard.action", comment: ""), style: .destructive, handler: { [weak self] in
                    guard let self = self else { return }
                    self.commitPendingRemoval()
                    self.deleteEditLocalFiles()
                    self.editConflictCheckpointKept = false
                    if let entryId = self.editingEntry?.id, !entryId.isEmpty {
                        BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: self.editCheckpointAccountId())
                    }
                    self.onCancelled?()
                }),
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.discard.keep_editing", comment: ""), style: .cancel, handler: { [weak self] in
                    guard let self = self else { return }
                    self.isClosing = false
                    self.updatePublishState()
                }),
            ], onDismissWithoutAction: { [weak self] in
                guard let self = self else { return }
                self.isClosing = false
                self.updatePublishState()
            })
            return false
        }
        // 决议第 4 项 B：取消不再弹三选、无丢弃路径，直接关 + 静默存草稿。
        // 草稿规则不动：saveDraftNow 原样走分级保存、纯心情不保存的现有逻辑。
        // C10：关闭时仍有 key 为空的图片（上传中／失败同算）——toast 挂 presenting 方，
        // 关编辑器后仍可见。审计四轮增量 08：本地文件完整的未上传图已随 localFile
        // 进草稿（pending／failed 态，重进续传／重试），故文案不说“没存进草稿”；
        // 新文案按未上传完的图数提示（见成功分支，P1-8：失败图计入，有失败图时
        // 指到点图重试上传）。
        // 该 toast 只在真正关闭时发（见成功分支）：保存失败留页时不发到
        // 看不见的 presenting 方，失败提示另由本页 toast 给。
        // 关闭即提交缓冲删除（草稿随即按删除后状态落盘，见 saveDraftNow）。
        commitPendingRemoval()
        // R14 P1-6：等待期间冻结输入＋状态行显“保存中…”；终态在
        // performCloseSave 的失败分支与版本复核通过后清，
        // 不在版本复核的重存中途清（重存期间用户已冻住）。
        // B2：关闭绑定当前内容版本并冻结输入（updatePublishState 施加冻结，
        // 见 refreshPublishingInputFreeze）：保存期间输入框不再可输入，
        // 发布钮同禁；版本核对与续存在 performCloseSave 里。
        setDraftExitSaving(true)
        updatePublishState()
        performCloseSave(closeVersion: editorEditVersion, retriesLeft: Self.closeSaveMaxRetries)
        return true
    }

    /// 审计 R13-02：取消退出保存草稿前复核编辑版本。
    /// 取消保存是异步落盘（快照主线程拍、写盘走 ioQueue），写盘期间编辑器
    /// 未冻结，用户继续输入会使首拍快照过期；旧代码成功回包即 onCancelled，
    /// 期间的新输入既没进快照、又随关页丢失。
    /// 修法以版本复核为主：每次保存前记下 editorEditVersion（正文/标题/
    /// 心情/天气/位置/@/引用/可见性/图片变化均已递增，见第 26 项；saveDraftNow
    /// 自身只改无 didSet 的草稿身份与状态字段，不递增、不误触发），成功回包
    /// 时再比对；版本变了说明保存期间有新输入，以最新内容再存一次再关；
    /// 失败仍留页，拒绝动效 + toast 不变（再点关闭即重试）。
    /// 再存只发生在异步完成回调里，不占调用栈；用户停笔后即收敛关页。
    /// 发布冻结逻辑不动：本方法不碰 refreshPublishingInputFreeze。
    /// B2：关闭保存重试上限——保存期间内容连续变化时最多再保存 3 次；
    /// 超过即留页（不再无声关掉丢新输入），由用户确认后再关。
    private static let closeSaveMaxRetries = 3

    /// B2：关闭流程的版本绑定保存。saveDraftNow 的快照在调用时拍下，
    /// 完成时 editorEditVersion 变了说明保存期间有新内容到达（键盘输入
    /// 已由冻结拦住，但上传完成回写 key、引用校验回填、天气自动填等
    /// 异步回包仍会递增版本），接着保存最新版，直到版本稳定才走
    /// onCancelled；失败沿旧口径留页重试；重试耗尽同样留页。
    /// 留页分支一律复位 isClosing 并调 updatePublishState() 解冻输入，
    /// 否则再点关闭会被守卫挡住；成功关闭随编辑器消失，不复位。
    func performCloseSave(closeVersion: Int, retriesLeft: Int) {
        saveDraftNow { [weak self] result in
            guard let self = self else { return }
            guard result.succeeded else {
                self.setDraftExitSaving(false)
                // P0：保存失败不再无条件走 onCancelled——编辑器与输入原样保留，
                // 状态行已由 saveDraftNow 置红（level 0），这里补拒绝动效 + toast
                // 明示重试（再点一次关闭即重走保存）；文案按原子写语义区分，
                // 旧版在时只说“本次修改没存上”，不夸大成整篇已丢。
                // 拒绝动效口径与详情页/卡片一致：摇头 + warning 震动 + refuse 音，
                // 减动效只跳过视觉抖动，震动与音照常。
                // B2：留页即复位关闭标记并解冻输入（见函数头）。
                self.isClosing = false
                self.updatePublishState()
                BearyIconMotion.playDenyShake(on: self.cancelButton, key: "bearyDenyShake")
                // 审计 M2：保存失败留页——边缘跟手若已把视图滑出，滑回原位
                //（与 BearyEdgeDismiss 的复位同口径：拖拽收尾统一弹簧 0.26s／
                // damping 0.7；保存回调里无松手速度可传，初速度取 0；减动效瞬时归位）。
                if self.view.transform != .identity {
                    UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: 0, options: [], animations: {
                        self.view.transform = .identity
                    })
                }
                self.showToast(message: result.hadPreviousSavedVersion
                    ? NSLocalizedString("composer.close.draft_save_failed_existing", comment: "")
                    : NSLocalizedString("composer.close.draft_save_failed_new", comment: ""))
                return
            }
            if self.editorEditVersion != closeVersion {
                if retriesLeft > 0 {
                    self.performCloseSave(closeVersion: self.editorEditVersion, retriesLeft: retriesLeft - 1)
                    return
                }
                // 上限耗尽：留在编辑器，解冻输入，让用户确认后再关。
                // A1：与保存失败分支同口径——清退出保存态（解冻输入＋发布钮，
                // 否则再点关闭撞 isDraftExitSaving 守卫只 toast“保存中…”）、
                // 边缘滑入时把视图滑回原位。
                self.setDraftExitSaving(false)
                self.isClosing = false
                self.updatePublishState()
                if self.view.transform != .identity {
                    UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: 0, options: [], animations: {
                        self.view.transform = .identity
                    })
                }
                self.showToast(message: NSLocalizedString("composer.close.content_changing", comment: ""))
                return
            }
            // P1-8：按未上传完的图片数提示。编辑模式沿旧口径：key 为空的图
            // 都还没上传完（本地文件完整的图已随 localFile 进草稿，
            // pending／failed 态，重进续传／重试，见 saveDraftNow 组装处）；
            // 失败图与上传中图同计；有失败图时指到页内现有重试入口
            // （点失败的图重传，见 didTapImageItem），纯上传中时只说还没传完
            // （上传中点图不可重试）。
            // 新模型：本地图是正常态、已随草稿落盘，不提示“还没上传完”；
            // 只有仍在读图/编码、无本地文件的占位项才提示不会存进草稿。
            if isEditMode {
                let unsavedImageCount = self.unsavedImageCount()
                if unsavedImageCount > 0 {
                    if self.hasFailedImage() {
                        self.showToastAfterClose(message: String(format: NSLocalizedString("composer.close.images_upload_failed", comment: ""), unsavedImageCount))
                    } else if self.imageItems.contains(where: { $0.uploading && $0.localFile == nil })
                        && !self.imageItems.contains(where: { $0.uploading && $0.localFile != nil }) {
                        // B1：只有连本地文件都没有的占位项（仍在读图/编码）才存不进
                        // 草稿，文案不说“已存进草稿”，仍走旧文案。
                        self.showToastAfterClose(message: NSLocalizedString("composer.close.images_not_uploaded_not_in_draft", comment: ""))
                    } else {
                        self.showToastAfterClose(message: String(format: NSLocalizedString("composer.close.images_not_uploaded_in_draft", comment: ""), unsavedImageCount))
                    }
                }
            } else if self.imageItems.contains(where: { $0.key == nil && $0.localFile == nil }) {
                self.showToastAfterClose(message: NSLocalizedString("composer.close.images_not_loaded_not_in_draft", comment: ""))
            }
            // R14 P1-6：版本复核通过后、关页前清退出保存态（解冻＋状态行
            // 按保存级别刷新）；重存走递归 performCloseSave 提前
            // return，不会在此清冻结。
            self.setDraftExitSaving(false)
            self.onCancelled?()
        }
    }

    @objc func didTapPublish() {
        if isPublishing {
            return
        }
        // R14 P1-6：退出保存进行中不发发布——发布钮已由 updatePublishState
        // 禁用，此处再拦一道（防启用态竞态），免得发布流与退出保存抢同一篇。
        if isDraftExitSaving {
            showToast(message: NSLocalizedString("repeated.saving", comment: ""))
            return
        }
        // 补拉在途/失败：保存钮已由 updatePublishState 禁用，此处再拦一道
        // （防按钮态竞态），不发 PUT——此时回填未完成，发 PUT 会误清原引用与原图。
        if isEditMode && (editQuoteFetchFailed || editQuoteFetchInFlight) {
            showToast(message: editQuoteFetchFailed ? NSLocalizedString("composer.quote.load_failed_save_retry", comment: "") : NSLocalizedString("composer.quote.loading_save_later", comment: ""))
            return
        }
        // 发布门（片1）：只留本机篇、游客本地篇编辑、游客新建
        // 本地发布都跳过登录门——游客发布落本地 -1 桶，登录
        // 不是写日记的前提。authUnknown 仍 toast 拦截（身份未
        // 证实不得按游客落桶）；未登录编辑非游客本地篇仍走
        // 登录入口，不放行服务端 PUT。
        switch BearyGuestPublishPolicy.editorGate(
            isLoggedIn: SessionManager.shared.isLoggedIn,
            authUnknown: SessionManager.shared.authUnknown,
            isEditMode: isEditMode,
            deviceOnly: composerDeviceOnly,
            isGuestLocalEdit: isGuestLocalEdit) {
        case .proceed:
            break
        case .blockAuthUnknown:
            showToast(message: NSLocalizedString("common.network_unstable", comment: ""))
            return
        case .blockRequireLogin:
            onRequireLogin?()
            return
        }
        let trimmed = trimmedContent()
        if trimmed.isEmpty && !hasPublishableImage() {
            // 空正文安全网：按钮现为真禁用（见 updatePublishState），正常流程到不了
            // 这里；仅防启用态竞态下仍能点到，拦住不发请求。有图时放行（2026-12-11
            // Li 定去限制：只加图、不打字也能发布），无图无字才拦。
            showToast(message: NSLocalizedString("composer.write_something_first", comment: ""))
            updatePublishState()
            return
        }
        // 决议第 5 项 A：有上传失败的图片时拦截不发（网页 beary.html 编辑器发布口径，
        // 文案逐字取自网页拦截 toast），出 toast 并停留在编辑器，不发请求。
        // 只留本机篇不拦：本地字节在，失败的只是预上传，发布照走本地。
        if !isLocalPublishMediaExempt, hasFailedImage() {
            showToast(message: NSLocalizedString("composer.images_upload_failed_publish", comment: ""))
            return
        }
        // 视频日记发布门（仿失败图口径）：视频上传中／失败时拦截不发
        //（只剩编辑态预上传会进此态，须等传完再保存；新建态视频
        // 闲置待发布、uploading/failed 均为 false 不误拦，发布时由
        // 发布中心上传；失败点视频行重试或移除后再发）。
        // 只留本机篇不拦：视频本地文件在，上传中只是预上传未完成。
        if !isLocalPublishMediaExempt, hasVideoUploading() {
            showToast(message: NSLocalizedString("composer.video.uploading_block_publish", comment: ""))
            return
        }
        // 只留本机篇不拦：失败的只是预上传，本地视频文件仍在。
        if !isLocalPublishMediaExempt, hasFailedVideo() {
            showToast(message: NSLocalizedString("composer.video.failed_block_publish", comment: ""))
            return
        }
        // 视频免费档统一规则（2026-12-11 Li 定）：免费用户视频须同时满足
        // ≤60 秒且 ≤100MB；超了也能选进编辑器，保存/发布时弹提示。
        // 放在视频上传中/失败门之后：上传中或失败时已有各自的拦截 toast，
        // 不重复弹。Plus 不限（门走 canUsePlusFeature，1.0 全开期恒开）。
        if !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser),
           let overage = videoFreeLimitOverage() {
            presentVideoFreeLimitPrompt(overage: overage)
            return
        }
        // 语音日记发布门：录音中时拦截不发（先停表再发布，免得
        // 录音一半的日记发出去、录音文件没归属）。
        if voiceRecorder != nil {
            showToast(message: NSLocalizedString("composer.voice.recording_block_publish", comment: ""))
            return
        }
        // B1：实况视频已丢的图拦截不发（与失败图同口径）：视频不在了还发，
        // 等于把用户明确选中的实况静默降级为静态图；须重新选择后再发布。
        if hasLiveVideoMissingImage() {
            showToast(message: NSLocalizedString("composer.livephoto.lost_reselect", comment: ""))
            return
        }
        // 上传画质：选图准备未完成时方式未定，先提示准备中，不直接发布。
        if !pendingChoiceAwaiting.isEmpty {
            showToast(message: NSLocalizedString("composer.photo_preparing", comment: ""))
            return
        }
        // 决议第 3 项 B：去掉发布/保存确认弹框，点发布/保存直接发（网页口径：
        // 网页 editorPublish 直接走校验与请求，无确认弹框）。
        if isEditMode {
            performUpdate(trimmed: trimmed)
            return
        }
        // quote-freeze：新建发布先拍完整快照（校验失败即返回）。
        // 快照后落盘一次草稿（clientReq 落盘，现移到
        // 请求链起点）；P1-5：等落盘成功回调再走请求链，使发请求前
        // 幂等键已持久化（不只是入队）。
        guard let snapshot = makePublishSnapshot(trimmed: trimmed) else { return }
        // 发布发起账号校验（本支新增，须在落盘与代次递增之前）：已有发起
        // 绑定且当前账号已变时，中止发布、不落盘、不递增代次——旧弹框的
        // “只重试新篇”回调仍认旧代次，不会被本次递增作废；同账号重登
        // id 不变，直接通过。首次发布在此定下绑定，之后重试不改写。
        if isPublishOriginMismatch() {
            showPublishAccountMismatchAlert()
            return
        }
        if publishOriginAccountId == nil {
            publishOriginAccountId = snapshot.originAccountId
        }
        publishGeneration += 1
        let generation = publishGeneration
        let snapshotVersion = editorEditVersion
        // #43：拍完快照立即冻结输入——写盘窗口内正文/标题/图片增删/
        // 可见性全不可改（performUpdate 同款：进函数即立 isPublishing）。
        // 冻结经 updatePublishState 施加；落盘失败回包时复位解冻
        //（见 persistPublishSnapshot 失败分支），交接失败分支同款复位。
        // 待触发的防抖保存一并失效：本次落盘即存最新内容，不再另起一笔。
        isPublishing = true
        updatePublishState()
        draftTimer?.invalidate()
        draftTimer = nil
        // P1-5：等本次快照的 clientReq 确认落盘，再发首个会改变服务端状态
        // 的请求（发布中心的 publishEntry）。
        // 落盘失败就停在编辑器、保留输入并提示重试，不发请求。
        let proceedAfterPersist: (PublishSnapshot) -> Void = { [weak self] snapshot in
            guard let self = self else { return }
            self.handOverToPublishCenter(snapshot: snapshot, generation: generation)
        }
        persistPublishSnapshot(snapshot: snapshot, generation: generation, snapshotVersion: snapshotVersion, attempt: 0, proceedAfterPersist: proceedAfterPersist)
    }

    /// 视频免费档超限明细（2026-12-11 Li 定统一规则）。
    struct VideoFreeLimitOverage {
        var overDuration: Bool
        var overSize: Bool
        /// 本地原文件还在，可走 [压成 720p 传]。
        var canCompress: Bool
    }

    /// 视频免费档检查：有视频且免费用户时，判时长/大小是否超限。
    /// 时长取视频项的 duration（发布时带的秒数）；大小取原图项的 fileSize，
    /// 压缩项或恢复项取本地文件实测；本地文件已不在且无 fileSize 时按不超
    /// 计（已上传过的项，服务端在上传时已按 Plus 分档验过）。都没超回 nil。
    /// 调用方在 didTapPublish 的视频上传中/失败门之后调。
    func videoFreeLimitOverage() -> VideoFreeLimitOverage? {
        guard let item = videoItem else { return nil }
        let overDuration = item.duration > Int(BearyVideoDiary.maxDuration)
        var size = item.fileSize
        if size <= 0, let localFile = item.localFile,
           let url = BearyDraftImageStore.diaryVideoFileURL(for: localFile, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId),
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let fileSize = attrs[.size] as? Int {
            size = fileSize
        }
        let overSize = size > BearyVideoDiary.maxOriginalBytes
        guard overDuration || overSize else { return nil }
        return VideoFreeLimitOverage(overDuration: overDuration, overSize: overSize, canCompress: item.localFile != nil)
    }

    /// 视频免费档超限提示（2026-12-11 Li 定）：点名超了哪一项。
    /// [压成 720p 传] 只在仅大小超、且本地文件还在时出现（时长超了压
    /// 720p 解决不了，不给这个按钮）；[开通 Plus 传原视频] 直接开 Plus
    /// 页（超限提示本身就是入口，1.0 藏 Plus 期也直接开）；[取消] 留在
    /// 编辑器。文案 key 见 composer.video.over_free_limit*。
    func presentVideoFreeLimitPrompt(overage: VideoFreeLimitOverage) {
        let messageKey: String
        if overage.overDuration && overage.overSize {
            messageKey = "composer.video.over_free_limit_both"
        } else if overage.overDuration {
            messageKey = "composer.video.over_free_limit_duration"
        } else {
            messageKey = "composer.video.over_free_limit"
        }
        let alert = UIAlertController(title: nil, message: NSLocalizedString(messageKey, comment: ""), preferredStyle: .alert)
        if overage.overSize && !overage.overDuration && overage.canCompress {
            alert.addAction(UIAlertAction(title: NSLocalizedString("composer.video.over_free_limit_compress", comment: ""), style: .default) { [weak self] _ in
                self?.compressCurrentVideoForLimit()
            })
        }
        alert.addAction(UIAlertAction(title: NSLocalizedString("composer.video.over_free_limit_plus", comment: ""), style: .default) { [weak self] _ in
            self?.presentPlusPageForVideoLimit()
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        present(alert, animated: BearyMotion.animated(true))
    }

    /// 超限提示里的 [压成 720p 传]：把当前视频压成 720p，替换视频项后
    /// 重新起传；压完不自动续发——新项上传中，发布门会拦住，提示用户
    /// 上传完成后点发布再试。旧项在途上传先取消、本地文件清掉（不走
    /// removeVideoItem：编辑态移除会记 editVideoRemoved，换片不是移除）。
    /// 压失败按失败 toast 留在编辑器。
    func compressCurrentVideoForLimit() {
        guard let item = videoItem, let localFile = item.localFile,
              let sourceURL = BearyDraftImageStore.diaryVideoFileURL(for: localFile, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId) else {
            showToast(message: NSLocalizedString("composer.video.save_failed", comment: ""))
            return
        }
        BearyVideoDiary.compressVideo(sourceURL: sourceURL) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                self.showToast(message: self.videoErrorMessage(error))
            case .success(let compressed):
                guard self.videoItem === item else { return }
                self.cancelVideoUpload(for: item, abortServerSession: true)
                BearyDraftImageStore.deleteDiaryVideo(videoFile: item.localFile, posterFile: item.posterFile, accountId: self.composerOriginAccountId ?? BearyDraftStore.currentAccountId)
                self.finishPickedVideo(compressed: compressed)
                self.showToast(message: NSLocalizedString("composer.video.uploading_block_publish", comment: ""))
            }
        }
    }

    /// 超限提示里的开 Plus 入口：直接开 Plus 页，不走 hidePlusForLaunch 门
    /// （2026-12-11 Li 定：超限提示本身就是开 Plus 的入口，1.0 藏 Plus 期
    /// 也直接开；与 #3231 待推的同名方法一致，合入时以先合入的一份为准）。
    /// alert 的 action 回调时 alert 还没完全消失，先异步一跳再开，否则
    /// presentedViewController 非空会被守卫挡住。
    func presentPlusPageForVideoLimit() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.presentedViewController == nil else { return }
            let page = BearyPlusPageViewController(isPlus: BearyPlusGate.isRealPlus(user: SessionManager.shared.currentUser))
            if self.traitCollection.horizontalSizeClass == .compact {
                page.modalPresentationStyle = .fullScreen
                let edgeDismiss = BearyEdgeDismissController()
                edgeDismiss.attach(to: page)
                page.transitioningDelegate = edgeDismiss
                self.plusPageEdgeDismiss = edgeDismiss
            }
            self.present(page, animated: BearyMotion.animated(true))
        }
    }

    /// #43：发布写盘＋版本复核（saveDraftVersionedForExit 同款模式）：
    /// 调用前须已立 isPublishing 冻结输入（见 didTapPublish）。
    /// 成功回包时比对 editorEditVersion：写盘期间有程序性变化
    /// （图片上传完成写 key、失败置态等仍会递增版本）时重拍快照、
    /// 重存一轮再交接，最多 3 轮；失败时复位解冻、留页提示重试。
    func persistPublishSnapshot(snapshot: PublishSnapshot, generation: Int, snapshotVersion: Int, attempt: Int, proceedAfterPersist: @escaping (PublishSnapshot) -> Void) {
        saveDraftNow { [weak self] result in
            guard let self = self else { return }
            guard result.succeeded else {
                self.unfreezePublish(for: generation)
                BearyHaptics.rejectionWarning()
                self.isPublishing = false
                self.updatePublishState()
                self.showAlert(message: NSLocalizedString("composer.draft.save_failed_not_published", comment: ""))
                return
            }
            if self.editorEditVersion != snapshotVersion, attempt < 3,
               let fresh = self.makePublishSnapshot(trimmed: self.trimmedContent()) {
                self.persistPublishSnapshot(snapshot: fresh, generation: generation, snapshotVersion: self.editorEditVersion, attempt: attempt + 1, proceedAfterPersist: proceedAfterPersist)
                return
            }
            proceedAfterPersist(snapshot)
        }
    }


    /// 第 25 轮 11 项：发布冻结的留页解冻（落盘失败／门禁取消／门禁未弹出）。
    /// 只解本轮代次——新一轮发布已开始时旧回调不碰新冻结。
    func unfreezePublish(for generation: Int) {
        guard generation == publishGeneration else { return }
        isPublishing = false
        updatePublishState()
    }

    /// 发布后台化交接（新建发布专用）：快照与图片清单交给发布中心，
    /// 编辑器立即退出，发布在后台继续跑。调用前须已落盘成功
    /// （saveDraftNow 回调里调）。代次过期（新一轮发布已开始）
    /// 的调用直接丢弃。
    /// 交接失败（同一草稿已有在途任务）时留页、解冻并 toast「发布中…」，
    /// 不退出编辑器。
    func handOverToPublishCenter(snapshot: PublishSnapshot, generation: Int) {
        guard generation == publishGeneration else { return }
        // 交接即冻结发布钮（防交接窗口内二次点按），编辑器随即退出，
        // 不再复位 isPublishing（编辑器析构即清态）。
        isPublishing = true
        updatePublishState()
        // P1-4：先使待执行的自动保存失效，再交接——否则退出动画期间
        // 计时器触发会把已交接的内容当全新草稿落盘。
        draftTimer?.invalidate()
        draftTimer = nil
        publishedCurrentDraft = true
        // P0-2：只提交快照记录的那一篇的待撤销删图；切篇后 pending
        // 撤销属于新篇，不在此提交。
        if currentDraftId == snapshot.draftId {
            commitPendingRemoval()
        }
        // #43：图片清单用点按时刻拍进快照的那份，不再从当前 imageItems
        // 现场组装——写盘窗口内新增/删除的图片不得混进本次发布。
        var images = snapshot.images
        // 审计 #45：新建发布也要把正文/标题实际引用的内联 GIF / 自定义心情图 key 带上——
        // 它们只存 [gif:<rand>] 记号、完整 key 随日记 images 走；只收图片条会漏 key，
        // 服务端收不到、渲染时 [gif:...] 留原文。已上传态（无本地文件），中心直接记结果；
        // 条内已有同 key 的不重复。
        var seenKeys = Set(images.compactMap { $0.serverKey })
        for key in referencedGifKeys() where !seenKeys.contains(key) {
            seenKeys.insert(key)
            images.append(BearyPublishImage(localFile: nil, serverKey: key, liveVideoKey: nil, liveVideoFile: nil, liveVideoData: nil))
        }
        // 2026-11-14：交接前取消编辑器侧在途上传——中心是唯一上传方。
        // 不取消时，编辑器在途的上传与中心对同一张图的上传会各落一个 key，
        // 多一个孤儿图（且浪费一份上行流量）；取消只 bump 代次（迟到回包由
        // 代次守卫丢弃），本地文件与已落盘的 prepared JPEG 不动，中心照常
        // 读盘上传；已传完的项 key 已定，中心直接跳过、不受影响。
        for item in imageItems where item.uploading {
            cancelUpload(for: item)
        }
        // onPublished/onRequireLogin 只取闭包值、不持有编辑器本身：
        // 编辑器退出后析构，发布中心仍能经闭包值调容器接线。
        // 日记本：发布成功后按选本落本地映射（只写本地，不动服务端与 Entry）；
        // 包一层只取选本 id 与快照账号，不持有编辑器本身；未选本不写映射。
        let publishBookId = selectedBookId
        let publishAccountId = snapshot.accountId ?? SessionManager.shared.currentUser?.id ?? -1
        // 语音：发布成功后录音文件改名 entryId（只写本地，不动服务端与 Entry）；
        // 包一层只取录音 id 与快照账号，不持有编辑器本身。
        let publishVoiceId = voiceItem?.voiceId
        let wrappedOnPublished: ((String, UUID) -> Void)? = onPublished.map { original in
            { entryId, token in
                if let bookId = publishBookId {
                    _ = BearyDiaryBookStore.assign(accountId: publishAccountId, entryId: entryId, bookId: bookId)
                }
                if let voiceId = publishVoiceId {
                    BearyVoiceStore.adopt(voiceId: voiceId, toEntryId: entryId, accountId: publishAccountId)
                    BearyTranscriptStore.adopt(voiceId: voiceId, toEntryId: entryId, accountId: publishAccountId)
                }
                original(entryId, token)
            }
        }
        let job = BearyPublishJob(
            snapshot: snapshot,
            images: images,
            publishToken: publishToken,
            hostView: presentingViewController?.view,
            onPublished: wrappedOnPublished,
            onRequireLogin: onRequireLogin,
            onOpenDraft: onOpenDraft)
        // 只留本机篇／游客本地桶篇不走三条路：本地-only 发布
        // 与 start() 同款返回值（false = 同一草稿已有在途
        // 任务），后续解冻/提示/dismiss 共用。
        let started = BearyGuestPublishPolicy.usesLocalPublish(deviceOnly: snapshot.deviceOnly, localBucket: snapshot.localBucket)
            ? BearyPublishCenter.shared.publishLocalOnly(job: job)
            : BearyPublishCenter.shared.start(job: job)
        guard started else {
            // 同一草稿已有在途任务：留页、解冻，提示发布中。
            isPublishing = false
            updatePublishState()
            publishedCurrentDraft = false
            showToast(message: BearyRepeatedCopy.publishing)
            return
        }
        // 编辑器退出：presenting 方（Chrome）关页，连同其上可能残留的
        // 门禁弹层一并收掉；发布中心已持有快照与闭包，退出不丢流程。
        if let presenter = presentingViewController {
            presenter.dismiss(animated: BearyMotion.animated(true))
        } else {
            dismiss(animated: BearyMotion.animated(true))
        }
    }

    func hasFailedImage() -> Bool {
        for item in imageItems {
            if item.failed {
                return true
            }
        }
        return false
    }

    /// B1：条里是否有实况视频已丢的图（草稿里有 liveVideoFile 但磁盘文件
    /// 不在）：发布须拦截，不静默降级为静态（见 didTapPublish）。
    func hasLiveVideoMissingImage() -> Bool {
        for item in imageItems {
            if item.liveVideoMissing {
                return true
            }
        }
        return false
    }

    /// B1：实况视频已丢的提示——恢复流程的“已恢复上次的草稿”toast 在
    /// 0.35s 后才发，直接当场发会被它盖掉，故延后 0.5s 再发；草稿箱
    /// 打开路径无此竞争，同款延后无害。
    func showLiveVideoMissingToast() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self, self.view.window != nil else { return }
            self.showToast(message: NSLocalizedString("composer.livephoto.reselect", comment: ""))
        }
    }

    // MARK: - 编辑保存（PUT；编辑永久可改，App 只展示与转文案）


    func performUpdate(trimmed: String, force: Bool = false) {
        guard let entryId = editingEntry?.id, !entryId.isEmpty else {
            showAlert(message: NSLocalizedString("composer.entry_to_edit_not_found", comment: ""))
            return
        }
        // 第三轮审计第 5 项：编辑 PUT 发前校验原账号——打开后切到另一账号时
        // 不发请求，内容保留在原账号，提示切回原账号（冻结态的提示同款文案）。
        guard !isEditOriginMismatch() else {
            editOriginMismatchAlertRetries = 0
            presentEditOriginMismatchAlert()
            return
        }
        // PUT 按原账号发出；回包清理检查点时认它，不认回包时刻的当前账号。
        let requestOriginAccountId = editCheckpointAccountId()
        isPublishing = true
        updatePublishState()
        // 只留本机不发服务端 PUT（2026-12-09 暗格）：这篇不上云，编辑直接
        // 走本地保存（与服务端成功同款收尾）；服务端仍留有旧副本时 v1 不删。
        if editingEntry?.isDeviceOnly == true || composerDeviceOnly || isGuestLocalEdit {
            finishLocalUpdate(entryId: entryId, trimmed: trimmed, requestOriginAccountId: requestOriginAccountId)
            return
        }
        // 109：编辑 PUT 带输入框标题（清空发显式空串，服务端归一化为 NULL 即清标题；
        // 有值发值；本支不再用“nil 省略保留原值”绕过清空——清空就是清标题）。
        // 批 E：编辑位置——与原快照比对，未动省略、改选两键算清（有值发值、无值发 null）、清除两键皆 null。
        let locationChanged = selectedLocation != originalLocation
        // 标签完整版（2026-11-18）：编辑标签——与原篇比对，未动省略（服务端保留原值）、
        // 动了发整组（空数组 = 清掉全部标签）。
        let tagsChanged = selectedTags != originalTags
        // 编辑实况映射：新映射非空即发；新映射为空但原篇有实况时发显式
        // 空映射清掉原实况；原篇本就无实况且新映射为空时省略（纯静态编辑
        // body 不变）。uploadedLiveVideos() 算两次是同一内存快照，无副作用。
        let editLiveVideos: [String: String]? = uploadedLiveVideos().isEmpty
            ? ((editingEntry?.liveVideos?.isEmpty == false) ? [:] : nil)
            : uploadedLiveVideos()
        // 编辑视频三态：新视频已上传完即发对象（设置/替换）；行已移除且
        // 原篇有视频时发显式 null 清掉；原篇本就无视频且行无视频时省略
        //（纯静态编辑 body 不变，与 liveVideos 同款口径）。
        let editVideo: EntryVideo? = uploadedVideo()
        let editClearVideo: Bool = editVideo == nil && editingEntry?.videoKey != nil && videoItem == nil
                BearyAPI.shared.updateEntry(id: entryId, content: trimmed, images: uploadedImageKeys(), weather: selectedWeather, quoteId: lockedQuote?.entryId, title: headlineText, locationName: locationChanged ? selectedLocation?.name : nil, locationDistrict: locationChanged ? selectedLocation?.district : nil, clearLocationName: locationChanged && selectedLocation?.name == nil, clearLocationDistrict: locationChanged && selectedLocation?.district == nil, locationLatitude: locationChanged ? selectedLocation?.latitude : nil, locationLongitude: locationChanged ? selectedLocation?.longitude : nil, clearLocationCoords: locationChanged && selectedLocation?.latitude == nil, locationCountry: locationChanged ? selectedLocation?.country : nil, locationRegion: locationChanged ? selectedLocation?.region : nil, locationCity: locationChanged ? selectedLocation?.city : nil, locationStreet: locationChanged ? selectedLocation?.street : nil, clearLocationDetail: locationChanged, temperature: selectedTemperature, liveVideos: editLiveVideos, tags: tagsChanged ? selectedTags : nil, baselineUpdatedAt: editBaselineUpdatedAt, force: force, video: editVideo, clearVideo: editClearVideo) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isPublishing = false
                self.updatePublishState()
                switch result {
                case .success:
                    self.finishLocalUpdate(entryId: entryId, trimmed: trimmed, requestOriginAccountId: requestOriginAccountId)
                case .failure(let error):
                    // 编辑冲突先分流（见 presentEditConflictSheet）：409 edit_conflict
                    // 弹底 sheet 让用户选，不走通用「保存失败」。
                    if Self.isEditConflict(error) {
                        self.presentEditConflictSheet()
                        return
                    }
                    if case .unauthorized = error {
                        self.onRequireLogin?()
                    } else if case .network = error {
                        self.showAlert(message: NSLocalizedString("composer.offline_changes_not_saved", comment: ""))
                    } else {
                        self.showAlert(message: self.message(forUpdateError: error))
                    }
                }
            }
        }
    }

    /// 本地保存收尾（2026-12-09 暗格）：服务端 PUT 成功分支原样抽出——
    /// 清检查点、提交本地附件与语音、建 updated Entry 交容器落盘；
    /// 只留本机篇的编辑走这里（不发服务端 PUT），与 PUT 成功共用同一收尾。
    /// 注意：updated 副本的 deviceOnly 随 editingEntry 原样带回（不改标记），
    /// 容器落盘时 saveDay 的显式值覆盖口径兜住它。
    private func finishLocalUpdate(entryId: String, trimmed: String, requestOriginAccountId: Int?) {
        isPublishing = false
        updatePublishState()
        deleteEditLocalFiles()
        commitVoiceEdit(entryId: entryId)
        commitEditAttachments()
        commitPendingRemoval()
        // 审计四轮增量 09：提交成功，检查点已无意义，清掉。第三轮审计
        // 第 5 项：按发出 PUT 时的原账号清，不按回包时刻的当前账号。
        editConflictCheckpointKept = false
        BearyDraftStore.clearEditCheckpointAsync(entryId: entryId, forAccount: requestOriginAccountId)
        // 在途切号：PUT 已按原账号落盘，不把结果回传给容器（当前账号
        // 已不是原账号），冻结编辑器并提示切回原账号查看。
        if isEditOriginMismatch() {
            refreshEditOriginFreeze()
            return
        }
        // D2：把编辑器终态写回原 Entry 副本传给容器（引用已清时 quoteId/quote
        /// 均为 nil，容器据此清行内引用卡；已删引用不按正常 quote 回传）。
        if var updated = editingEntry {
            updated.content = trimmed
            // 冲突清单第 4 条：编辑成功即本地记一笔编辑时刻（服务端 PUT 同步写
            // updated_at；列表行不靠重拉即显「编辑于 X」，重拉后以服务端值为准）。
            updated.updatedAt = Date.nowMs
            // 只留本机编辑：开关开着时落盘标记 deviceOnly = true（新开的
            // 只留本机篇编辑保存也走这里，标记须跟着开关走）。
            if composerDeviceOnly { updated.deviceOnly = true }
            // 编辑冲突基线随成功同步刷新：同一会话内再保存时按新版比对。
            editBaselineUpdatedAt = updated.updatedAt
            // 109：本地副本跟随输入框标题（空 = nil，与服务端归一化一致）。
            updated.title = headlineText.isEmpty ? nil : headlineText
            // 只留本机编辑保存：新加的图没经过预上传、item.key 为 nil，
            // uploadedImageKeys 会把它们丢掉——本地文件进内容缓存、按
            // 内容哈希 key 引用（与本地-only 发布同款口径）；已有 key 的
            // 项（旧图/内联 GIF）原样保留。视频日记同款重指。
            if composerDeviceOnly || isGuestLocalEdit {
                let media = deviceOnlyEditMedia()
                updated.images = media.images
                updated.liveVideos = media.liveVideos.isEmpty ? nil : media.liveVideos
                applyDeviceOnlyEditVideo(to: &updated)
            } else {
                updated.images = uploadedImageKeys()
                updated.liveVideos = uploadedLiveVideos().isEmpty ? nil : uploadedLiveVideos()
            }
            updated.weather = selectedWeather
            // 标签完整版（2026-11-18）：编辑成功后本地副本跟随标签终态。
            updated.tags = selectedTags
            updated.temperatureC = selectedTemperature
            // 批 E：编辑成功后本地副本跟随位置终态，列表行不靠重拉才变。
            updated.locationName = selectedLocation?.name
            updated.locationDistrict = selectedLocation?.district
            updated.locationLatitude = selectedLocation?.latitude
            updated.locationLongitude = selectedLocation?.longitude
            updated.quoteId = lockedQuote?.entryId
            if isGuestLocalEdit, lockedQuote == nil, let originalQuoteId = editingEntry?.quoteId {
                // 游客本地篇引用体没补拉（服务端无此 id），lockedQuote 为空
                // 不等于用户清了引用：原 quoteId/quote 原样保留，不误清。
                updated.quoteId = originalQuoteId
                updated.quote = editingEntry?.quote
            } else if let locked = lockedQuote, locked.isDeleted == false {
                updated.quote = Quote(
                    id: locked.entryId,
                    content: locked.content,
                    images: locked.images,
                    imgDims: locked.imgDims,
                    createdAt: locked.createdAt,
                    isPublic: locked.isPublic,
                    gone: nil,
                    locked: nil,
                    authorName: locked.authorName,
                    authorAvatar: locked.authorAvatar,
                    authorPlus: nil,
                    authorId: locked.authorId,
                    isMine: locked.isMine,
                    authorHandle: locked.authorHandle
                )
            } else {
                updated.quote = nil
            }
            onUpdated?(updated)
        }
    }

    func message(forUpdateError error: APIError) -> String {
        if case .server(let code, _) = error {
            if let shared = BearyServerErrorMessages.sharedMessage(forServerCode: code) {
                return shared
            }
            switch code {
            case "invalid image ownership":
                return NSLocalizedString("composer.image_ownership_error", comment: "")
            default:
                return NSLocalizedString("composer.save_failed_retry", comment: "")
            }
        }
        return NSLocalizedString("composer.save_failed_retry", comment: "")
    }

    // MARK: - 编辑冲突（另一台设备先改过）


    /// 服务端 409 edit_conflict：保存时基线 updated_at 已与服务端不一致，
    /// 说明另一台设备先改过本篇。服务端未上线前不回本码，平时走不到；
    /// 其他 409（如 update failed／image unavailable）不进这里。
    private static func isEditConflict(_ error: APIError) -> Bool {
        switch error {
        case .server(let code, _):
            return code == "edit_conflict"
        case .http(let status, let snippet):
            return status == 409 && (snippet?.contains("edit_conflict") == true)
        default:
            return false
        }
    }

    /// 409 冲突底 sheet：标题即提示，两个钮——覆盖（带 force 重发本台版本；
    /// 服务端写新版前会把另一版文字存为快照）／看另一版（当前版先存检查点，
    /// 再拉新版重填；当前版下次打开经恢复提示找回）。
    func presentEditConflictSheet() {
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("composer.edit_conflict.title", comment: ""), message: nil, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.edit_conflict.overwrite", comment: ""), style: .default, handler: { [weak self] in
                guard let self = self else { return }
                self.performUpdate(trimmed: self.trimmedContent(), force: true)
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.edit_conflict.view_other", comment: ""), style: .default, handler: { [weak self] in
                guard let self = self else { return }
                self.viewOtherVersionAfterConflict()
            }),
        ])
    }

    /// “先看看另一版”：有改动时先把当前版存进编辑检查点（防抖同款），
    /// 再拉服务端新版重填；无改动时没有可存的版，直接拉。
    func viewOtherVersionAfterConflict() {
        guard let entryId = editingEntry?.id, !entryId.isEmpty else { return }
        guard isEditDirtyVsOriginal() else {
            fetchOtherVersion(entryId: entryId)
            return
        }
        saveEditCheckpointNow { [weak self] ok in
            guard let self = self else { return }
            if ok { self.editConflictCheckpointKept = true }
            self.fetchOtherVersion(entryId: entryId)
        }
    }

    func fetchOtherVersion(entryId: String) {
        BearyAPI.shared.fetchEntry(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let fetched):
                    self.editingEntry = fetched
                    self.editBaselineUpdatedAt = fetched.updatedAt
                    self.refillWithOtherVersion()
                case .failure:
                    self.showToast(message: NSLocalizedString("composer.edit_conflict.load_failed", comment: ""))
                }
            }
        }
    }

    /// 以另一版重填编辑器：先清图片条（只拆视图、不删本地文件——当前版的图
    /// 随检查点留盘，恢复时还要用），再把 @／引用／首填旗标复位到新版，
    /// 最后走正常回填（回填会重拍原快照、重算脏检查）。
    /// 恢复提示只弹一次：本实例打开时已查过检查点，此处直接置旗标，
    /// 免得回填末尾的检查点钩子就地弹出恢复框、盖住刚换上的另一版。
    func refillWithOtherVersion() {
        for item in imageItems {
            cancelUpload(for: item)
            imageStackView.removeArrangedSubview(item.container)
            item.container.removeFromSuperview()
        }
        imageItems = []
        lockedQuote = nil
        inlineGifKeys = []
        editQuoteFetchAttempted = false
        editQuoteFetchFailed = false
        editQuoteFetchInFlight = false
        editCheckpointPromptShown = true
        setupEditContent()
    }
}

// MARK: - 只留本机编辑：本地媒体重指内容哈希 key（2026-12-11）

extension BearyComposerViewController {

    /// 只留本机编辑保存时的图片 key 列与实况映射：有 server key 的项原样
    /// 保留；无 key 但有本地文件的项把文件流式进内容缓存、按内容哈希引用；
    /// 缓存失败的项丢掉（无 key 又无本地字节，引用它只会断图）。内联 GIF
    /// key 照常附在末尾（见 uploadedImageKeys）。
    func deviceOnlyEditMedia() -> (images: [String], liveVideos: [String: String]) {
        var keys: [String] = []
        var live: [String: String] = [:]
        var seen = Set<String>()
        let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        for item in imageItems {
            var imageKey = item.key
            if imageKey == nil, let name = item.localFile,
               let fileURL = BearyDraftImageStore.fileURL(for: name, accountId: accountId),
               let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value,
               let hashKey = try? BearyCloudKitSync.cacheMediaFile(at: fileURL, totalBytes: size, progress: nil, isCancelled: { false }) {
                imageKey = hashKey
            }
            guard let imageKey = imageKey, !imageKey.isEmpty, !seen.contains(imageKey) else { continue }
            seen.insert(imageKey)
            keys.append(imageKey)
            if let liveKey = item.liveVideoKey, !liveKey.isEmpty {
                live[imageKey] = liveKey
            } else if let liveFile = item.liveVideoFile,
                      let liveURL = BearyDraftImageStore.fileURL(for: liveFile, accountId: accountId),
                      let liveSize = (try? FileManager.default.attributesOfItem(atPath: liveURL.path)[.size] as? NSNumber)?.int64Value,
                      let liveHash = try? BearyCloudKitSync.cacheMediaFile(at: liveURL, totalBytes: liveSize, progress: nil, isCancelled: { false }) {
                live[imageKey] = liveHash
            }
        }
        keys.append(contentsOf: referencedGifKeys())
        return (keys, live)
    }

    /// 只留本机编辑保存时的视频日记重指：新加的视频（有本地文件、无
    /// server key）进内容缓存按哈希引用，封面同款；已有 server key 的
    /// 项不动（编辑时没换视频）。无视频时不碰原值。
    func applyDeviceOnlyEditVideo(to updated: inout Entry) {
        guard let video = videoItem, video.localFile != nil, video.serverKey == nil else { return }
        let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        if let name = video.localFile,
           let fileURL = BearyDraftImageStore.diaryVideoFileURL(for: name, accountId: accountId),
           let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value,
           let hashKey = try? BearyCloudKitSync.cacheMediaFile(at: fileURL, totalBytes: size, progress: nil, isCancelled: { false }) {
            updated.videoKey = hashKey
            updated.videoUrl = nil
            updated.videoDuration = video.duration
        }
        if let posterName = video.posterFile,
           let posterURL = BearyDraftImageStore.fileURL(for: posterName, accountId: accountId),
           let posterSize = (try? FileManager.default.attributesOfItem(atPath: posterURL.path)[.size] as? NSNumber)?.int64Value,
           let posterHash = try? BearyCloudKitSync.cacheMediaFile(at: posterURL, totalBytes: posterSize, progress: nil, isCancelled: { false }) {
            updated.videoPosterKey = posterHash
            updated.videoPosterUrl = nil
        }
    }
}
