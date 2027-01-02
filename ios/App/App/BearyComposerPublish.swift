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

    func isEditDirtyVsOriginal(committedBody: String? = nil) -> Bool {
        guard let entry = editingEntry else { return false }
        if pendingEditPrimaryStamp != nil { return true }
        if (committedBody ?? committedContent()) != (entry.content ?? "") { return true }
        if headlineText != (entry.title ?? "") { return true }
        if selectedWeather != entry.weather { return true }
        if selectedTemperature != entry.temperatureC { return true }
        if selectedLocation != originalLocation { return true }
        if uploadedImageKeys() != (entry.images ?? []) { return true }
        if imageItems.contains(where: { $0.key == nil && $0.localFile != nil }) { return true }
        if uploadedLiveVideos() != (entry.liveVideos ?? [:]) { return true }
        if BearyEditVideoIntent.classify(makeDraftVideoSnapshot(),
            removed: editVideoRemoved, originalKey: entry.videoKey) != .unchanged { return true }
        if BearyEditCheckpointTagIdentity.differs(selectedTags, original: originalTags) { return true }
        // 引用：按 id 比（补审 2 占位 id 即原 id，没动过不判
        // 脏；用户清掉／换篇才算改动，后台补拉在途不影响）。
        if lockedQuote?.entryId != originalQuoteId() { return true }
        // 日期改选（选回原日期时 selectedDiaryDate 已清 nil，不判脏）。
        if selectedDiaryDate != nil || selectedDiaryInstantMs != nil { return true }
        // 语音：移除原录音、或新录一段（voiceId 不是原篇归属 id）都判脏。
        if editVoiceRemoved { return true }
        if let voiceItem, voiceItem.voiceId != BearyVoiceStore.sanitizedId(entry.id ?? "") { return true }
        if attachmentItems != originalAttachments { return true }
        // 归属改选（编辑模式选本/未分类/新建本）算改动：只改本也能保存、
        // 取消时同样弹丢弃确认。
        if bookSelectionChanged { return true }
        if editSongIntent != nil { return true }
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
            title: headlineText.nilIfEmpty,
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
            diaryDate: selectedDiaryDate,
            diaryInstantMs: selectedDiaryInstantMs,
            video: makeDraftVideoSnapshot(),
            videoRemoved: editVideoRemoved && videoItem == nil,
            voice: voiceItem.map {
                BearyDraftVoiceItem(voiceId: $0.voiceId, duration: $0.duration,
                                    fileExtension: $0.fileExtension)
            },
            voiceRemoved: editVoiceRemoved,
            voiceRefillUnknown: editVoiceRefillUnknown ? true : nil,
            attachments: attachmentItems,
            attachmentOriginals: originalAttachments,
            bookSelectionChanged: bookSelectionChanged,
            bookId: selectedBookId,
            songIntent: editSongIntent,
            originalEntryStamp: recoveredEditSourceUnproven ? nil : (recoveredEditSourceStamp ?? editingEntry.flatMap(BearyEntrySyncStore.editSourceStamp)),
            pendingPrimaryStamp: pendingEditPrimaryStamp,
            updatedAt: Date().timeIntervalSince1970)
    }

    /// 立即写检查点（主线程只拍快照，写盘走 BearyDraftStore.ioQueue，主线程回传
    /// 真实成败）。与原文一致时不写盘、清掉旧检查点并回传成功。
    func saveEditCheckpointNow(background: Bool = false, completion: ((Bool) -> Void)? = nil) {
        saveEditCheckpointNowCapturingReceipt(background: background, committedReceipt: nil, completion: completion)
    }

    private func saveEditCheckpointNowCapturingReceipt(background: Bool = false,
                               committedReceipt: ((BearyDraftStore.EditCheckpointReadReceipt?) -> Void)?,
                               completion: ((Bool) -> Void)? = nil) {
        guard editDocumentClearIsCurrent else { retireClearedEditDocument(); completion?(false); return }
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
        // 与草稿同一边界，组字快照也不能清除或覆盖原检查点。
        guard !hasMarkedText else { completion?(false); return }
        let flight = beginDraftSaveFlight(background: background)
        let finish: (Bool) -> Void = { ok in
            guard flight.finish(ok) else { return }
            completion?(ok)
        }
        guard isEditDirtyVsOriginal() else {
            clearCurrentEditCheckpointAsync(entryId: entryId, completion: finish)
            return
        }
        guard let accountId = editCheckpointAccountId() else {
            finish(false)
            return
        }
        let checkpoint = buildEditCheckpoint(entryId: entryId, accountId: accountId)
        // 空检查点（标题正文双空）不存盘：正文空时发布被禁、提交不到 PUT，
        // 快照无可恢复的修改；有旧检查点一并清掉，防它留到下次打开误弹恢复框。
        guard !checkpoint.isEmptyText else {
            clearCurrentEditCheckpointAsync(entryId: entryId, completion: finish)
            return
        }
        let videoLease = videoItem?.draftMediaLease
        let ticket = editDocumentClearTicket
        let sessionGeneration = SessionManager.shared.currentSessionGeneration
        let authEpoch = SessionManager.shared.currentAuthEpoch
        let ownership = editCheckpointOwnership
        BearyDraftStore.ioQueue.async {
            defer { withExtendedLifetime(videoLease) {} }
            var exactReceipt: BearyDraftStore.EditCheckpointReadReceipt?
            let ok = BearyDraftStore.performAdmittedAsyncMutation(ticket: ticket) {
                guard SessionManager.shared.currentSessionGeneration == sessionGeneration,
                      SessionManager.shared.currentAuthEpoch == authEpoch else { return false }
                // Every editor save must know the exact version it owns;
                // a later clean exit cannot clear a different writer's file.
                guard let saved = BearyDraftStore.saveOwnedEditCheckpointWithReceipt(checkpoint, forAccount: accountId,
                    owned: ownership.receipt) else { return false }
                ownership.receipt = saved
                exactReceipt = saved
                return true
            }
            let savedReceipt = exactReceipt
            DispatchQueue.main.async {
                let accepted = ok && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                if accepted { committedReceipt?(savedReceipt) }
                finish(accepted)
            }
        }
    }

    func clearCurrentEditCheckpointAsync(entryId: String, completion: ((Bool) -> Void)? = nil) {
        let ticket = editDocumentClearTicket
        let accountId = editCheckpointAccountId()
        let ownership = editCheckpointOwnership
        let sessionGeneration = SessionManager.shared.currentSessionGeneration
        let authEpoch = SessionManager.shared.currentAuthEpoch
        BearyDraftStore.ioQueue.async {
            let ok = BearyDraftStore.performAdmittedAsyncMutation(ticket: ticket) {
                guard SessionManager.shared.currentSessionGeneration == sessionGeneration,
                      SessionManager.shared.currentAuthEpoch == authEpoch else { return false }
                return BearyDraftStore.discardOwnedEditCheckpoint(ownership, entryId: entryId, accountId: accountId)
            }
            DispatchQueue.main.async {
                completion?(ok && BearyLocalClearDurableState.acceptsLocalMutation(ticket))
            }
        }
    }

    /// 编辑器回填完成后查一次检查点（每实例只弹一次；补拉二次调用时回填
    /// 未完成不查，末尾钩子天然只在完整回填后跑）。检查点与服务端原文
    /// 一致时不提示、直接清掉；不一致才挂起提示（viewDidAppear 后弹）。
    /// 回包时若用户已开始改（editorEditVersion 已变），不再提示——新改动
    /// 已由防抖检查点接管，旧检查点已被覆盖，提示只会问用户自己的新输入。
    func retireCheckpointPrompt() {
        // 关闭/发布/退出保存已经启动，即使之后失败或取消留页，也不再复用旧提示。
        checkpointPresentationGeneration &+= 1
        pendingEditCheckpoint = nil
    }

    func maybeOfferEditCheckpointRestore() {
        guard editDocumentClearIsCurrent, isEditMode, !editCheckpointPromptShown, pendingEditCheckpoint == nil,
              !isClosing, !isPublishing, !isDraftExitSaving,
              let entryId = editingEntry?.id, !entryId.isEmpty else { return }
        let accountId = editCheckpointAccountId()
        let scope = EditCheckpointPresentationScope(editorVersion: editorEditVersion,
            authEpoch: SessionManager.shared.currentAuthEpoch, documentGeneration: draftDocumentIdentity.generation,
            presentationGeneration: checkpointPresentationGeneration, metadataScope: currentMetadataScope())
        let admission = BearyDraftStore.currentCheckpointClearAdmission()
        let ticket = editDocumentClearTicket
        BearyDraftStore.ioQueue.async { [weak self] in
            let outcome = BearyLocalClearDurableState.withLocalMutation(ticket) {
                BearyDraftStore.readEditCheckpointResult(entryId: entryId, forAccount: accountId, admission: admission)
            } ?? .superseded
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.checkpointScopeIsCurrent(entryId: entryId, scope: scope,
                    admission: admission, requireVisible: false), self.pendingEditCheckpoint == nil else { return }
                switch outcome {
                case .superseded, .unavailable:
                    return
                case .damaged(let error, let receipt):
                    self.editCheckpointPromptRetries = 0
                    self.maybePresentCorruptCheckpointPrompt(error: error, receipt: receipt, scope: scope)
                case .loaded(let snapshot):
                    if snapshot.checkpoint.isEmptyText || !self.editCheckpointDiffersFromOriginal(snapshot.checkpoint) {
                        BearyDraftStore.discardReadCheckpointAsync(snapshot.receipt)
                        return
                    }
                    self.editCheckpointPromptRetries = 0
                    self.pendingEditCheckpoint = (snapshot, scope)
                    self.maybePresentEditCheckpointPrompt()
                }
            }
        }
    }

    private func checkpointScopeIsCurrent(entryId: String, scope: EditCheckpointPresentationScope,
                                          admission: UInt64, requireVisible: Bool) -> Bool {
        let current = currentMetadataScope()
        guard editDocumentClearIsCurrent, current.owner == scope.metadataScope.owner,
              current.document == scope.metadataScope.document, acceptsMetadata(current),
              isEditMode, editingEntry?.id == entryId,
              editorEditVersion == scope.editorVersion, !isEditOriginMismatch(),
              SessionManager.shared.currentAuthEpoch == scope.authEpoch,
              draftDocumentIdentity.matches(scope.documentGeneration),
              checkpointPresentationGeneration == scope.presentationGeneration,
              !isClosing, !isPublishing, !isDraftExitSaving,
              !isBeingDismissed, !isMovingFromParent, parent?.isBeingDismissed != true,
              navigationController?.isBeingDismissed != true,
              BearyDraftStore.isCheckpointClearAdmissionCurrent(admission) else { return false }
        if requireVisible {
            return composerDidAppear && viewIfLoaded?.window != nil && presentedViewController == nil
                && UIApplication.shared.applicationState == .active
        }
        // 初次查盘可早于 viewDidAppear；仅挂起提示，真实操作另核可见状态。
        return true
    }

    private func checkpointPromptIsCurrent(_ receipt: BearyDraftStore.EditCheckpointReadReceipt,
                                           scope: EditCheckpointPresentationScope, requireVisible: Bool) -> Bool {
        receipt.accountId == editCheckpointAccountId()
            && checkpointScopeIsCurrent(entryId: receipt.entryId, scope: scope,
                                        admission: receipt.clearAdmission, requireVisible: requireVisible)
    }

    /// 检查点与当前服务端原文是否不一致（与 isEditDirtyVsOriginal 同口径，
    /// 只是比对对象是检查点快照而非编辑器现场值）。
    func editCheckpointDiffersFromOriginal(_ checkpoint: BearyDraftStore.BearyEditCheckpoint) -> Bool {
        guard let entry = editingEntry else { return false }
        if checkpoint.pendingPrimaryStamp != nil { return true }
        if checkpoint.content != (entry.content ?? "") { return true }
        if (checkpoint.title ?? "") != (entry.title ?? "") { return true }
        if BearyEditCheckpointTagIdentity.differs(checkpoint.tags, original: originalTags) { return true }
        if BearyEditVideoIntent.classify(checkpoint.video,
            removed: checkpoint.videoRemoved, originalKey: entry.videoKey) != .unchanged { return true }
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
        if checkpoint.diaryDate != nil || checkpoint.diaryInstantMs != nil { return true }
        if checkpoint.voiceRemoved { return true }
        if let voice = checkpoint.voice,
           voice.voiceId != BearyVoiceStore.sanitizedId(entry.id ?? "") { return true }
        if let attachments = checkpoint.attachments, attachments != originalAttachments { return true }
        if let before = checkpoint.attachmentOriginals, let after = checkpoint.attachments, before != after { return true }
        if checkpoint.bookSelectionChanged == true { return true }
        if let songIntent = checkpoint.songIntent,
           originalEditSong.map({ songIntent.isCompleted(by: $0) }) != true { return true }
        return false
    }

    /// 弹恢复提示（viewDidAppear 后；存量引用提示在上时等 1 秒重试、最多 3 次，
    /// 仍被挡时放弃本次提示、检查点留盘，下次进编辑器再问）。
    func maybePresentEditCheckpointPrompt() {
        guard isEditMode, !editCheckpointPromptShown, let pending = pendingEditCheckpoint else { return }
        let snapshot = pending.snapshot
        guard checkpointPromptIsCurrent(snapshot.receipt, scope: pending.scope, requireVisible: false) else {
            pendingEditCheckpoint = nil
            return
        }
        guard composerDidAppear, viewIfLoaded?.window != nil,
              UIApplication.shared.applicationState == .active else { return }
        guard presentedViewController == nil else {
            guard editCheckpointPromptRetries < 3 else { return }
            editCheckpointPromptRetries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.maybePresentEditCheckpointPrompt()
            }
            return
        }
        editCheckpointPromptShown = true
        pendingEditCheckpoint = nil
        let message = NSLocalizedString("composer.edit_checkpoint.restore_message", comment: "")
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("composer.recover.title", comment: ""), message: message, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.recover.action", comment: ""), style: .default, handler: { [weak self] in
                guard let self = self, self.checkpointPromptIsCurrent(snapshot.receipt, scope: pending.scope, requireVisible: true) else { return }
                // 回执复核在后台，不让主线程读盘；回包再核关闭/切篇/清除代次。
                BearyDraftStore.validateReadCheckpointAsync(snapshot.receipt) { [weak self] valid in
                    guard let self = self, valid, self.checkpointPromptIsCurrent(snapshot.receipt, scope: pending.scope, requireVisible: true) else { return }
                    self.verifyRecoveredEditPrimary(snapshot, scope: pending.scope) { [weak self] valid, primary in
                        guard let self, valid,
                              self.checkpointPromptIsCurrent(snapshot.receipt, scope: pending.scope, requireVisible: true) else { return }
                        self.applyEditCheckpoint(snapshot.checkpoint, recoveredReceipt: snapshot.receipt,
                                                 verifiedPrimary: primary)
                    }
                }
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.recover.discard", comment: ""), style: .destructive, handler: { [weak self] in
                guard let self = self, self.checkpointPromptIsCurrent(snapshot.receipt, scope: pending.scope, requireVisible: true) else { return }
                BearyDraftStore.discardReadCheckpointAsync(snapshot.receipt)
            }),
        ])
    }

    /// The displayed row is not proof of a completed primary write: after a
    /// failed date migration, a list may resolve a duplicate for display. Recheck
    /// the strict unique live row on the background reader before changing the
    /// recovery baseline or clearing its pending date selection.
    private func verifyRecoveredEditPrimary(_ snapshot: BearyDraftStore.EditCheckpointReadSnapshot,
                                            scope: EditCheckpointPresentationScope,
                                            completion: @escaping (Bool, Entry?) -> Void) {
        guard snapshot.checkpoint.originalEntryStamp != nil,
              let target = snapshot.checkpoint.pendingPrimaryStamp else {
            completion(true, nil)
            return
        }
        guard let original = editingEntry, let ticket = editDocumentClearTicket,
              let bucket = isGuestLocalEdit ? SessionManager.localAccountId : editCheckpointAccountId()
        else {
            completion(false, nil)
            return
        }
        let sessionGeneration = SessionManager.shared.currentSessionGeneration
        let ownerID = SessionManager.shared.currentUser?.id
        let authorized = {
            BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                && SessionManager.shared.currentSessionGeneration == sessionGeneration
                && SessionManager.shared.currentAuthEpoch == scope.authEpoch
                && SessionManager.shared.currentUser?.id == ownerID
        }
        BearyDraftStore.ioQueue.async {
            let result = BearyLocalClearDurableState.withLocalMutation(ticket) { () -> (Bool, Entry?) in
                guard authorized(), BearyDraftStore.editCheckpointReceiptIsCurrent(snapshot.receipt) else { return (false, nil) }
                let verified: Entry?
                if let proof = BearyEntrySyncStore.RowSnapshot.capture(),
                   let row = BearyEntrySyncStore.currentEditSource(accountId: bucket, original: original,
                       source: proof, authorized: authorized),
                   BearyEntrySyncStore.editPrimaryReceiptStamp(row) == target {
                    verified = row
                } else {
                    // A paired read grants no mutation. The writer repeats
                    // every check under the current save receipt.
                    verified = BearyEntrySyncStore.checkedMoveDestination(account: bucket, original: original,
                        receipt: snapshot.receipt, finish: false, authorized: authorized)
                }
                guard authorized(), BearyDraftStore.editCheckpointReceiptIsCurrent(snapshot.receipt) else { return (false, nil) }
                return (true, verified)
            } ?? (false, nil)
            DispatchQueue.main.async { completion(result.0, result.1) }
        }
    }

    /// 损坏提示只消费一次读取自己的诊断/字节回执，旧提示不能清掉新版本。
    func maybePresentCorruptCheckpointPrompt(error: BearyDraftStore.EditCheckpointLoadError,
                                             receipt: BearyDraftStore.EditCheckpointReadReceipt,
                                             scope: EditCheckpointPresentationScope) {
        guard !editCheckpointPromptShown,
              checkpointPromptIsCurrent(receipt, scope: scope, requireVisible: false) else { return }
        guard composerDidAppear, viewIfLoaded?.window != nil,
              UIApplication.shared.applicationState == .active else { return }
        guard presentedViewController == nil else {
            guard editCheckpointPromptRetries < 3 else { return }
            editCheckpointPromptRetries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.maybePresentCorruptCheckpointPrompt(error: error, receipt: receipt, scope: scope)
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
                guard let self = self, self.checkpointPromptIsCurrent(receipt, scope: scope, requireVisible: true) else { return }
                BearyDraftStore.discardReadCheckpointAsync(receipt)
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("composer.recover.not_now", comment: ""), style: .cancel, handler: nil),
        ])
    }

    /// 把检查点内容应用回编辑器（正文/标题/天气/气温/位置/图片条）。
    /// 编辑永久可改，不再按期限冻结；检查点本身不清——仍是未提交的修改，
    /// 再崩溃仍可恢复；提交成功（performUpdate）或取消时才清。
    func applyEditCheckpoint(_ checkpoint: BearyDraftStore.BearyEditCheckpoint,
                             recoveredReceipt: BearyDraftStore.EditCheckpointReadReceipt? = nil,
                             verifiedPrimary: Entry? = nil) {
        guard isEditMode, editingEntry?.id == checkpoint.entryId,
              checkpoint.accountId == editCheckpointAccountId(),
              acceptsMetadata(currentMetadataScope()) else { return }
        // Claim only after all restore guards accepted this exact snapshot.
        if let recoveredReceipt {
            let ownership = editCheckpointOwnership
            BearyDraftStore.ioQueue.async { ownership.receipt = recoveredReceipt }
        }
        resetMetadataForDocumentReplacement()
        recoveredEditSourceStamp = checkpoint.originalEntryStamp
        recoveredEditSourceUnproven = checkpoint.originalEntryStamp == nil
        pendingEditPrimaryStamp = checkpoint.pendingPrimaryStamp
        // Only the exact planned primary can become the recovered baseline.
        // A legacy checkpoint without the original proof remains unproven.
        let primaryAlreadyInstalled = checkpoint.originalEntryStamp != nil
            && recoveredReceipt != nil
            && checkpoint.pendingPrimaryStamp.map { stamp in
                verifiedPrimary.flatMap(BearyEntrySyncStore.editPrimaryReceiptStamp) == stamp
                    && editingEntry.flatMap(BearyEntrySyncStore.editPrimaryReceiptStamp) == stamp
            } == true
        if primaryAlreadyInstalled {
            recoveredEditSourceStamp = editingEntry.flatMap(BearyEntrySyncStore.editSourceStamp)
        }
        setBodyAttributedText(checkpoint.content)
        setHeadlineText(checkpoint.title)
        selectedWeather = checkpoint.weather
        selectedTemperature = checkpoint.temperature
        if let tags = checkpoint.tags { selectedTags = tags }
        let installedDay = editingEntry.flatMap { entry in
            entry.createdAt.flatMap { BearyBeijingDay.dayKey(ofMs: $0, tzName: entry.tzName) }
        }
        selectedDiaryDate = primaryAlreadyInstalled && checkpoint.diaryDate == installedDay
            ? nil : checkpoint.diaryDate
        selectedDiaryInstantMs = primaryAlreadyInstalled && checkpoint.diaryInstantMs == editingEntry?.createdAt
            ? nil : checkpoint.diaryInstantMs
        // 原快照仍以服务端原篇为准（不是检查点值），否则恢复后的标签改动
        // 与原快照相同、PUT 漏发 tags，改动丢了。
        originalTags = editingEntry?.tags ?? []
        let checkpointLocation = DiaryLocation(name: checkpoint.locationName, district: checkpoint.locationDistrict, latitude: checkpoint.locationLatitude, longitude: checkpoint.locationLongitude, country: checkpoint.locationCountry, region: checkpoint.locationRegion, city: checkpoint.locationCity, street: checkpoint.locationStreet)
        selectedLocation = checkpointLocation.isEmpty ? nil : checkpointLocation
        // 引用恢复（审计 #47）：引用被删 → 清 lockedQuote；引用换成别篇 → 按 id 拉回被引篇重建（见 restoreCheckpointQuote）。
        if checkpoint.quoteId != lockedQuote?.entryId {
            if checkpoint.quoteId == nil {
                lockedQuote = nil
                editQuoteClearedByUser = true
                refreshQuoteSection()
            } else if let quoteId = checkpoint.quoteId {
                restoreCheckpointQuote(quoteId: quoteId)
            }
        }
        if let video = checkpoint.video {
            if BearyEditVideoIntent.classify(video, removed: false, originalKey: editingEntry?.videoKey) != .unchanged {
                editVideoRemoved = false
                restoreVideoItem(from: video, accountId: checkpoint.accountId)
            }
        } else if checkpoint.videoRemoved == true {
            editVideoRemoved = true
            if let old = videoItem { cancelVideoUpload(for: old, abortServerSession: true) }
            setVideoItem(nil)
        }
        if checkpoint.needsUnknownVoiceRefill {
            // The original identity is unknown. A stale Entry could point
            // to an old cached recording and materialize it under the current
            // entry ID, so suppress subsequent original auto-refill as well.
            // Only an independently staged recording can be restored here.
            editVoiceRemoved = false
            editVoiceRefillUnknown = true
            setVoiceItem(nil)
            if let voice = checkpoint.stagedVoiceAfterUnknownRefill,
               BearyVoiceStore.supportedExtensions.contains(voice.fileExtension.lowercased()) {
                restoreVoiceItem(from: voice, accountId: checkpoint.accountId)
            }
        } else if let voice = checkpoint.voice {
            editVoiceRemoved = false
            editVoiceRefillUnknown = false
            restoreVoiceItem(from: voice, accountId: checkpoint.accountId)
        }
        if checkpoint.bookSelectionChanged == true {
            selectedBookId = checkpoint.bookId
            bookSelectionChanged = true
        }
        // Legacy absence preserves the actual published value. A restored
        // change keeps its original CAS evidence unless already realized.
        if let songIntent = checkpoint.songIntent {
            if let baseline = originalEditSong, songIntent.isCompleted(by: baseline) {
                editSongIntent = nil
                selectedSong = baseline.song
            } else {
                editSongIntent = songIntent
                selectedSong = songIntent.desired
            }
        }
        if let attachments = checkpoint.attachments {
            if let before = checkpoint.attachmentOriginals { originalAttachments = before }
            attachmentItems = attachments
            refreshAttachmentRow()
        }
        refreshSelectedChips()
        refreshTagsRow()
        refreshMetaRow()
        rebuildImageItemsFromCheckpoint(checkpoint.images, accountId: checkpoint.accountId)
        refreshImageStripVisibility()
        updateTextViewHeight()
        updatePublishState()
        // A restored checkpoint keeps its recorded metadata, including explicitly absent values.
    }

    /// 检查点引用换篇恢复：先查本机桶（媒体迁移片4／补审
    /// 2），命中按选引用页同款字段重建 lockedQuote；查不到
    /// 保留检查点 quoteId 占位，不禁保存、不拉服务器，保存
    /// 时按占位 id 落盘（见 commitEditSave）。
    func restoreCheckpointQuote(quoteId: String) {
        lockedQuote = resolvedLocalQuote(quoteId: quoteId)
        editQuoteClearedByUser = false
        editQuoteFetchFailed = false
        pendingCheckpointQuoteId = nil
        refreshQuoteSection()
        updatePublishState()
    }

    /// 按检查点重建图片条：原图与未上传本地图都建项；本地缩略图后台解码后
    /// 贴回，随后按草稿恢复同款 resumePendingUploads（有本地文件、无 key、
    /// 非失败态自动重传；失败态等用户点图重试）。
    func rebuildImageItemsFromCheckpoint(_ images: [BearyDraftImageItem], accountId: Int? = nil) {
        removeAllImageViews()
        for img in images {
            // 媒体迁移片4：旧预上传 failed 有本地文件即闲置。
            let item = createImageItem(localImage: nil, key: img.serverKey, uploading: false, localFile: img.localFile, failed: img.state == .failed && img.localFile == nil && img.serverKey == nil)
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
                if item.key == nil { item.failed = true }
                item.fellBackFromOriginal = false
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
        if toolbarEditor != nil { return false }
        // B2：关闭已在途时不启动第二段边缘关闭（与 didTapCancel 的守卫同口径）。
        if isClosing { return false }
        if isPublishing || attachmentImportBatch != nil { return false }
        // R14 P1-6：退出保存进行中不另起一条边缘退出——第一笔退出已在等
        // 写盘回包，新手势进来只会与它抢同一篇快照；返回 false 让手势
        // 把视图滑回原位，第一笔退出照常走完。
        if isDraftExitSaving { return false }
        if quotePanelOpen { return false }
        if presentedViewController != nil { return false }
        // Both an edge start and an attempted sheet dismissal reach this gate.
        return canLeavePendingVideoSelection()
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
        if let toolbarEditor { toolbarEditor.abort(); return false }
        if !editDocumentClearIsCurrent { retireClearedEditDocument(); return true }
        // B2：关闭进行中守卫（取消钮与边缘关闭共用同一入口）：快速连点
        // 只接一次关闭流程；在途关闭再次点按直接忽略，不重走保存、
        // 不重复调 onCancelled。成功关闭随编辑器消失，不复位；失败或
        // 留页时由 performCloseSave 复位，之后再点关闭可重走流程。
        if isClosing { return false }
        if attachmentImportBatch != nil {
            showToast(message: BearyRepeatedCopy.saving)
            return false
        }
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
        guard canLeavePendingVideoSelection() else { return false }
        // The accepted close path must discard the drag preview before the
        // dirty check or confirmation can observe the committed image order.
        cancelImageReorderPreview()
        // 组词未落字先落字再走退出：新建态草稿带上这段拼音、编辑态
        // 脏判断算得上它，不静默丢（专家 r3 第 10 位）。
        commitMarkedText()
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
                if let entryId = editingEntry?.id, !entryId.isEmpty {
                    clearCurrentEditCheckpointAsync(entryId: entryId)
                }
                onCancelled?()
                return true
            }
            // 有未保存修改：弹确认才丢弃；继续编辑／叉叉／遮罩／下滑关闭都留在编辑器。
            // B2：isClosing 已在上文立下，留页路径必须复位＋解冻，否则取消钮再也点不动。
            BearyConfirmSheet.show(from: self, title: NSLocalizedString("composer.discard.title", comment: ""), message: NSLocalizedString("composer.discard.message", comment: ""), actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.discard.action", comment: ""), style: .destructive, handler: { [weak self] in
                    guard let self = self else { return }
                    guard self.editDocumentClearIsCurrent else { self.retireClearedEditDocument(); return }
                    self.commitPendingRemoval()
                    self.deleteEditLocalFiles()
                    if let entryId = self.editingEntry?.id, !entryId.isEmpty {
                        self.clearCurrentEditCheckpointAsync(entryId: entryId)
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
                //（与 BearyEdgeDismiss 的复位同口径：拖拽收尾先快后慢 0.26s（Li 2026-12-13）；保存回调里无松手速度可传，初速度取 0；减动效瞬时归位）。
                if self.view.transform != .identity {
                    UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal, delay: 0, options: [.curveEaseOut], animations: {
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
                    UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal, delay: 0, options: [.curveEaseOut], animations: {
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
                        self.showToastAfterClose(message: NSString.localizedStringWithFormat(NSLocalizedString("composer.close.images_upload_failed", comment: "") as NSString, unsavedImageCount) as String)
                    } else if self.imageItems.contains(where: { $0.uploading && $0.localFile == nil })
                        && !self.imageItems.contains(where: { $0.uploading && $0.localFile != nil }) {
                        // B1：只有连本地文件都没有的占位项（仍在读图/编码）才存不进
                        // 草稿，文案不说“已存进草稿”，仍走旧文案。
                        self.showToastAfterClose(message: NSLocalizedString("composer.close.images_not_uploaded_not_in_draft", comment: ""))
                    } else {
                        self.showToastAfterClose(message: NSString.localizedStringWithFormat(NSLocalizedString("composer.close.images_not_uploaded_in_draft", comment: "") as NSString, unsavedImageCount) as String)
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
        guard !stampBoard.isDraggingStamp else { return }
        // 编辑器保存量测：点保存到交接发布中心前的同步段（校验+
        // 快照+落盘发起）；异步落盘/发布不在此区间内。拦截早退
        // 同样收尾，区间时长即拦截点位置。
        let saveInterval = BearyPerf.begin(BearyPerf.Name.editorSave)
        defer { BearyPerf.end(saveInterval) }
        if !editDocumentClearIsCurrent { retireClearedEditDocument(); return }
        cancelImageReorderPreview()
        if attachmentImportBatch != nil { showToast(message: BearyRepeatedCopy.saving); return }
        if isPublishing {
            return
        }
        // R14 P1-6：退出保存进行中不发发布——发布钮已由 updatePublishState
        // 禁用，此处再拦一道（防启用态竞态），免得发布流与退出保存抢同一篇。
        if isDraftExitSaving {
            showToast(message: NSLocalizedString("repeated.saving", comment: ""))
            return
        }
        // 补审 2：引用体缺失占位／后台补拉在途都不拦保存——
        // quoteId 已保留，commitEditSave 未主动清即原样保留。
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
        case .blockRequireLogin:
            onRequireLogin?()
            return
        }
        // 组词中点发布：正文取数走已落字口径会把拼音串静默丢掉、
        // 标题又会把拼音串带出去。先拦住提示选字，组合串原样留着
        // 继续选，不丢字也不发拼音（专家 r3 第 10 位）。
        if hasMarkedText {
            showToast(message: NSLocalizedString("composer.marked_text_unfinished", comment: ""))
            return
        }
        // Ordinary new-diary adoption requires all attachment bytes. Do not
        // begin publication with a known missing file; keep the editable draft.
        if !isEditMode, attachmentItems.contains(where: {
            $0.diaryStamp == nil && attachmentPreviewURL(for: $0) == nil
        }) {
            refreshAttachmentRow()
            showToast(message: NSLocalizedString("attachment.preview_unavailable", comment: ""))
            return
        }
        let trimmed = trimmedContent()
        if trimmed.isEmpty && !hasPublishableContent() {
            // 空正文安全网：按钮现为真禁用（见 updatePublishState），正常流程到不了
            // 这里；仅防启用态竞态下仍能点到，拦住不发请求。有图时放行（2026-12-11
            // Li 定去限制：只加图、不打字也能发布），无图无字才拦。
            showToast(message: NSLocalizedString("composer.write_something_first", comment: ""))
            updatePublishState()
            return
        }
        // 决议第 5 项 A：有上传失败的图片时拦截不发（网页 beary.html 编辑器发布口径，
        // 文案逐字取自网页拦截 toast），出 toast 并停留在编辑器，不发请求。
        // 只留本机／编辑态不拦（媒体迁移片4）：本地字节在，
        // 失败的只是旧预上传，保存照走本地组装；字节真丢时
        // 组装失败保留编辑器与检查点。
        if !isLocalPublishMediaExempt, !isEditMode, hasFailedImage() {
            showToast(message: NSLocalizedString("composer.images_upload_failed_publish", comment: ""))
            return
        }
        // 视频准备门（媒体迁移片4）：视频压缩／落盘准备中
        // （uploading）时拦截不发，须等准备落盘闲置再保存／
        // 发布；预上传已停，闲置态 uploading/failed 均为
        // false 不误拦。只留本机篇不拦（本地文件在）。
        if hasVideoUploading() {
            showToast(message: NSLocalizedString("composer.video.uploading_block_publish", comment: ""))
            return
        }
        // 只留本机／编辑态不拦：失败的只是旧预上传，本地
        // 视频文件仍在，保存走本地组装（文件真丢组装失败保留）。
        if (isEditMode && currentEditVideoIntent() == .unresolved)
            || (!isEditMode && currentVideoIntent() == .unresolved) {
            if let item = videoItem { markVideoFailed(item) }
            updatePublishState()
            showToast(message: NSLocalizedString("composer.video.failed_block_publish", comment: ""))
            return
        }
        // 视频免费档统一规则（2026-12-11 Li 定）：免费用户视频须同时满足
        // ≤60 秒且 ≤100MB；选取时检查，保存时复核本地项。
        // 放在视频上传中/失败门之后：上传中或失败时已有各自的拦截 toast，
        // 不重复弹。Plus 不限（门走 canUsePlusFeature）。
        // 存量豁免（2026-12-13 Plus 阶段3修支C）：编辑态且视频未更换
        // （同一存量视频）时不拦——Plus 到期降级后改文字保存不被冻住；
        // 新建／换视频仍拦并弹原提示。只冻结新增，存量不删。
        if !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser),
           !isUnchangedExistingVideo, let item = videoItem {
            if item.localFile != nil {
                guard let ticket = item.validationTicket, ticket.isCurrent(),
                      let seconds = ticket.measuredSeconds else {
                    showToast(message: NSLocalizedString("composer.video.failed_block_publish", comment: ""))
                    return
                }
                switch BearyPlusGateLogic.videoAdmission(seconds: seconds, bytes: ticket.video.bytes, plus: false) {
                case .allowed: break
                case .unverifiable:
                    showToast(message: NSLocalizedString("composer.video.failed_block_publish", comment: ""))
                    return
                case let .overLimit(duration, size):
                    presentVideoFreeLimitPrompt(overage: VideoFreeLimitOverage(
                        overDuration: duration, overSize: size, canCompress: true))
                    return
                }
            } else if let overage = videoFreeLimitOverage() {
                presentVideoFreeLimitPrompt(overage: overage)
                return
            }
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

    /// 当前视频是否为编辑原篇的存量视频且未更换：编辑态、视频项的
    /// serverKey 与原篇 videoKey 同值（编辑回填 fillVideoItemFromEntry
    /// 即按原篇 videoKey 建项；换视频须先移除原项、新项 serverKey 为
    /// nil，检查点恢复的同一存量视频 serverKey 仍与原篇同值）。
    /// 新建态 editingEntry 为 nil、新加视频 serverKey 为 nil 或与原篇
    /// 不同，均不豁免。
    var isUnchangedExistingVideo: Bool {
        guard isEditMode,
              let existingKey = editingEntry?.videoKey, !existingKey.isEmpty,
              let currentKey = videoItem?.serverKey, !currentKey.isEmpty
        else { return false }
        return currentKey == existingKey
    }

    /// 只有历史上传键且不含本地文件的项沿用原来的提示逻辑。
    func videoFreeLimitOverage() -> VideoFreeLimitOverage? {
        guard let item = videoItem, item.localFile == nil else { return nil }
        let overDuration = item.duration > Int(BearyVideoDiary.maxDuration)
        let overSize = item.fileSize > BearyVideoDiary.maxOriginalBytes
        guard overDuration || overSize else { return nil }
        return VideoFreeLimitOverage(overDuration: overDuration, overSize: overSize, canCompress: false)
    }

    /// 视频免费档超限提示（2026-12-11 Li 定）：点名超了哪一项。
    /// [压成 720p 传] 只在仅大小超、且本地文件还在时出现（时长超了压
    /// 720p 解决不了，不给这个按钮）；[开通 Plus 传原视频] 直接开 Plus
    /// 页（超限提示本身就是入口）；无「取消」钮，
    /// 点弹窗外即留在编辑器。文案 key 见 composer.video.over_free_limit*。
    func presentVideoFreeLimitPrompt(overage: VideoFreeLimitOverage) {
        let messageKey: String
        if overage.overDuration && overage.overSize {
            messageKey = "composer.video.over_free_limit_both"
        } else if overage.overDuration {
            messageKey = "composer.video.over_free_limit_duration"
        } else {
            messageKey = "composer.video.over_free_limit"
        }
        var actions: [BearyConfirmSheet.Action] = []
        if overage.overSize && !overage.overDuration && overage.canCompress {
            actions.append(BearyConfirmSheet.Action(title: NSLocalizedString("composer.video.over_free_limit_compress", comment: ""), style: .default) { [weak self] in
                self?.compressCurrentVideoForLimit()
            })
        }
        actions.append(BearyConfirmSheet.Action(title: NSLocalizedString("composer.video.over_free_limit_plus", comment: ""), style: .default) { [weak self] in
            self?.presentPlusPageForVideoLimit()
        })
        BearyCenterDialog.show(from: self, title: "", message: NSLocalizedString(messageKey, comment: ""), actions: actions)
    }

    /// 用户主动压缩超大原片。成功后仍由用户决定是否发布。
    /// 原片与海报留给原有检查点和草稿清理机制管理。
    func compressCurrentVideoForLimit() {
        guard let item = videoItem, let ticket = item.validationTicket,
              case .localPair = currentVideoIntent(), ticket.isCurrent() else {
            showToast(message: NSLocalizedString("composer.video.save_failed", comment: ""))
            return
        }
        let scope = beginVideoPickScope()
        let origin = BearyVideoDiary.Origin(clear: editDocumentClearTicket)
        guard acceptsVideoPick(scope), origin.current(for: scope.ownerAccountId),
              origin.epoch == scope.authEpoch else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let input = BearyVideoDiary.CompressionInput(ticket: ticket, origin: origin)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.acceptsVideoPick(scope), self.videoItem === item else { return }
                guard let input, self.acceptsCompression(input) else {
                    self.showToast(message: NSLocalizedString("composer.video.save_failed", comment: ""))
                    return
                }
                BearyVideoDiary.compressVideo(sourceURL: input.copy.url) { [weak self] result in
                    guard let self, self.acceptsVideoPick(scope), self.videoItem === item,
                          self.acceptsCompression(input) else {
                        if case .success(let compressed) = result { compressed.discardTemporaryFile() }
                        if let self, self.acceptsVideoPick(scope), self.videoItem === item {
                            self.showToast(message: NSLocalizedString("composer.video.save_failed", comment: ""))
                        }
                        return
                    }
                    switch result {
                    case .failure(let error):
                        self.showToast(message: self.videoErrorMessage(error))
                    case .success(let compressed):
                        self.finishPickedVideo(compressed: compressed, scope: scope, from: .existing(input))
                    }
                }
            }
        }
    }

    func acceptsCompression(_ input: BearyVideoDiary.CompressionInput) -> Bool {
        guard input.current(), editDocumentClearTicket == input.origin.clear,
              videoItem?.validationTicket == input.ticket, case .localPair = currentVideoIntent()
        else { return false }
        return true
    }

    /// 超限提示里的开 Plus 入口：直接开 Plus 页
    /// （2026-12-11 Li 定：超限提示本身就是开 Plus 的入口）。
    /// 弹窗回调在退场后跑，仍先异步一跳再开，否则
    /// presentedViewController 非空会被守卫挡住。
    func presentPlusPageForVideoLimit() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.presentedViewController == nil else { return }
            let page = BearyPlusPageViewController(isPlus: BearyPlusGate.isRealPlus(user: SessionManager.shared.currentUser), allowsCatalogOnDisplay: true)
            if !page.configurePhoneSheet(from: self), self.traitCollection.horizontalSizeClass == .compact {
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
            if self.editorEditVersion != snapshotVersion {
                guard attempt < 3, let fresh = self.makePublishSnapshot(trimmed: self.trimmedContent()) else {
                    self.unfreezePublish(for: generation)
                    self.updatePublishState()
                    return
                }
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
        guard editDocumentClearIsCurrent, generation == publishGeneration else { return }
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
        let job = BearyPublishJob(
            snapshot: snapshot,
            images: images,
            publishToken: publishToken,
            hostView: presentingViewController?.view,
            onPublished: onPublished,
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
        // 先收键盘再关页面（与取消路同口径）：presenter.dismiss
        // 绕过本页 dismiss 重写，故在此先走同一 helper。
        dismissKeyboardThenClose { [weak self] in
            guard let self else { return }
            if let presenter = self.presentingViewController {
                let dismiss: (Bool) -> Void = { [weak self, weak presenter] folded in
                    guard let self, let presenter, self.presentingViewController === presenter,
                          !self.isBeingDismissed else { return }
                    presenter.dismiss(animated: !folded && BearyMotion.animated(true)) {
                        SceneDelegate.composerClosedForLanguageRefresh()
                    }
                }
                if let motion = self.todayPaperMotion {
                    motion.close(published: true, completion: dismiss)
                } else {
                    dismiss(false)
                }
            } else {
                // 已走过先收键盘 helper，终局直落 performDismiss，
                // 不再重入 dismiss 重写二次排队。
                self.performDismiss(animated: BearyMotion.animated(true))
            }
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

    // MARK: - 编辑保存（媒体迁移片4：本地保存＋transport，不走服务端 PUT）

    /// 编辑保存：只留本机／游客本地篇／待同步（pending）篇／
    /// 已同步篇统一走本地保存——新图片／视频本地组装成内容
    /// 哈希引用，有可用同步路时先经 transport 上传新媒体
    /// 字节，条目落本机日文件后 kick 同步轮次推条目；无路
    /// 时标记待同步（localOrigin），同步路可用后由同步轮次
    /// 带走。绝不发服务端 PUT（pending 篇服务端无此 id，
    /// 已同步篇也不再经服务器）。组装／落盘失败保留编辑器
    /// 与检查点，不删本地文件、不清检查点，用户可重试；
    /// transport 上传失败不丢内容——照常本地落盘待同步，
    /// 下一轮同步再推（WebDAV 推阶段补传媒体、iCloud 推
    /// 阶段挂 asset、LAN 对端按需取）。
    func currentEditVideoIntent() -> BearyEditVideoIntent {
        let intent = BearyEditVideoIntent.classify(makeDraftVideoSnapshot(),
            removed: editVideoRemoved, originalKey: editingEntry?.videoKey)
        if intent == .replacement, currentVideoIntent() == .unresolved { return .unresolved }
        return intent
    }

    func performUpdate(trimmed: String) {
        let copyRequested = editConflictCopyRequested
        editConflictCopyRequested = false
        guard editDocumentClearIsCurrent else { retireClearedEditDocument(); return }
        guard attachmentImportBatch == nil else { showToast(message: BearyRepeatedCopy.saving); return }
        guard currentEditVideoIntent() != .unresolved else {
            showToast(message: NSLocalizedString("composer.video.failed_block_publish", comment: ""))
            return
        }
        guard let entryId = editingEntry?.id, !entryId.isEmpty else {
            showAlert(message: NSLocalizedString("composer.entry_to_edit_not_found", comment: ""))
            return
        }
        // 编辑发前校验原账号——打开后切到另一账号时不保存，
        // 内容保留在原账号，提示切回原账号（冻结态同款文案）。
        guard !isEditOriginMismatch() else {
            editOriginMismatchAlertRetries = 0
            presentEditOriginMismatchAlert()
            return
        }
        let requestOriginAccountId = editCheckpointAccountId()
        let deviceOnly = copyRequested || editingEntry?.isDeviceOnly == true || composerDeviceOnly
        let guestLocal = isGuestLocalEdit
        let pendingLocal = isPendingLocalEdit
        // Edits first commit the verified persistent local media references.
        // The standard sync round can transfer only the committed eligible
        // diary, with its existing owner and per-row export admission. Saving
        // must never depend on a remote upload callback.
        let collectTransportUploads = false
        // 落盘桶：游客本地篇落 -1 桶，其余落发起账号桶；账号
        // 缺失停单保留，不误落游客桶与游客篇混桶。
        let bucketAccountId = guestLocal ? SessionManager.localAccountId : requestOriginAccountId
        guard let bucketAccountId = bucketAccountId else {
            showAlert(message: NSLocalizedString("composer.save_failed_retry", comment: ""))
            return
        }
        isPublishing = true
        updatePublishState()
        editSaveGeneration += 1
        let generation = editSaveGeneration
        // 主线程拍媒体快照（值类型），后台组装哈希引用；输入
        // 已随 isPublishing 冻结，快照后条目不再变。
        let mediaSnapshot = makeEditMediaSnapshot()
        let gifKeys = referencedGifKeys()
        let ticket = editDocumentClearTicket
        let currentAttachments = attachmentItems
        let beforeAttachments = originalAttachments
        let voice = voiceItem.map {
            BearyDraftVoiceItem(voiceId: $0.voiceId, duration: $0.duration, fileExtension: $0.fileExtension)
        }
        let voiceAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        let originalVoiceKey = editingEntry?.voiceKey
        let originalVoiceDuration = editingEntry?.voiceDuration
        let sameDayEdit = selectedDiaryDate == nil
        let priorMarkerReceipt = editVoiceMarkerReceipt
        // Do not silently overwrite an unresolved recovery receipt when the
        // user changes voice intent after a partial save. The original marker
        // must be settled or verifiably already absent first.
        if !copyRequested, let priorMarkerReceipt, voice?.voiceId != priorMarkerReceipt.voiceId,
           !priorMarkerReceipt.retireForChangedIntent(
                markerAbsent: BearyEditorPreparedFile.stamp(priorMarkerReceipt.url) == .absent) {
            failEditSave()
            return
        }
        let attachmentEffects = editAttachmentEffects
        guard let effectSnapshot = attachmentEffects.snapshot(entryId: entryId, original: beforeAttachments) else {
            failEditSave()
            return
        }
        let priorRemovalReceipt = editAttachmentRemovalReceipt.flatMap { receipt in
            receipt.entryId == entryId && receipt.original == beforeAttachments && receipt.current == currentAttachments
                ? receipt.removed : nil
        } ?? []
        let sessionGeneration = SessionManager.shared.currentSessionGeneration
        let authEpoch = SessionManager.shared.currentAuthEpoch
        let editOwner = SessionManager.shared.currentUser?.id
        let attemptIsCurrent = {
            BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                && SessionManager.shared.currentUser?.id == editOwner
                && SessionManager.shared.currentSessionGeneration == sessionGeneration
                && SessionManager.shared.currentAuthEpoch == authEpoch
        }
        let dateMoveGate: (() -> Bool)?
        if !copyRequested, let selectedDiaryDate, voiceItem == nil, !editVoiceRemoved, let original = editingEntry {
            let moved = selectedDiaryInstantMs ?? Self.diaryDateMovedMs(dayKey: selectedDiaryDate, originalMs: original.createdAt, tzName: original.tzName)
            let recoveredUnknown = editVoiceRefillUnknown
            dateMoveGate = {
                guard let moved else { return false }
                return BearyEntrySyncStore.dateMoveHasConfirmedAbsentVoice(
                    accountId: bucketAccountId, original: original, destinationMs: moved, recoveredUnknown: recoveredUnknown)
            }
        } else {
            dateMoveGate = nil
        }
        // The final cleanup must own this exact persisted checkpoint, not a
        // future editor's checkpoint for the same diary.
        var publicationCheckpointReceipt: BearyDraftStore.EditCheckpointReadReceipt?
        saveEditCheckpointNowCapturingReceipt(committedReceipt: { publicationCheckpointReceipt = $0 }) { [weak self] saved in
            guard let self, self.editSaveGeneration == generation else { return }
            let exactCheckpoint = publicationCheckpointReceipt
            guard self.editDocumentClearIsCurrent else { self.retireClearedEditDocument(); return }
            guard saved, attemptIsCurrent() else {
                self.failEditSave()
                return
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self = self else { return }
                let assembled: EditMediaAssembly?
                if let ticket, attemptIsCurrent(), dateMoveGate?() != false {
                    assembled = Self.assembleEditMedia(snapshot: mediaSnapshot,
                        gifKeys: gifKeys, accountId: requestOriginAccountId,
                        includePendingMedia: pendingLocal, collectTransportUploads: collectTransportUploads,
                        editorClearTicket: ticket, editorAttemptIsCurrent: attemptIsCurrent)
                } else {
                    assembled = nil
                }
                let attachments = copyRequested ? nil : assembled.flatMap { _ in
                    BearyDiaryAttachmentStore.prepareEditAttachments(current: currentAttachments,
                        original: beforeAttachments, entryId: entryId, accountId: bucketAccountId,
                        priorRemoved: priorRemovalReceipt, effects: attachmentEffects,
                        effectSnapshot: effectSnapshot, isCurrent: attemptIsCurrent)
                }
                var recordingReference: BearyEditorVoiceMarkerReceipt?
                let preparedVoice: BearyEditorPreparedFile? = {
                    guard let voice, let ticket, assembled != nil, (copyRequested || attachments != nil),
                          attemptIsCurrent(),
                          let sourceDirectory = BearyVoiceStore.readOnlyDirectory(forAccount: voiceAccountId),
                          let destinationDirectory = BearyVoiceStore.readOnlyDirectory(forAccount: bucketAccountId),
                          !voice.voiceId.isEmpty, BearyVoiceStore.sanitizedId(voice.voiceId) == voice.voiceId,
                          BearyVoiceStore.supportedExtensions.contains(voice.fileExtension) else { return nil }
                    let source = sourceDirectory.appendingPathComponent("\(voice.voiceId).\(voice.fileExtension)")
                    let target = destinationDirectory.appendingPathComponent("\(BearyVoiceStore.sanitizedId(entryId)).\(voice.fileExtension)")
                    guard let proof = BearyEditorPreparedFile.prepare(source: source, target: target,
                              allowReplacement: true, isCurrent: attemptIsCurrent) else { return nil }
                    if !copyRequested, source != target {
                        let marker = sourceDirectory.appendingPathComponent(voice.voiceId + BearyVoiceStore.recordingReferenceSuffix)
                        guard let stamp = BearyEditorPreparedFile.stamp(marker) else { return nil }
                        if let priorMarkerReceipt, priorMarkerReceipt.voiceId == voice.voiceId,
                           !priorMarkerReceipt.isRetired {
                            guard priorMarkerReceipt.sourceStamp == proof.sourceStamp,
                                  priorMarkerReceipt.url == marker, priorMarkerReceipt.entryId == entryId,
                                  priorMarkerReceipt.hash == proof.hash,
                                  stamp == .absent || stamp == priorMarkerReceipt.stamp else { return nil }
                            recordingReference = priorMarkerReceipt
                        } else {
                            recordingReference = BearyEditorVoiceMarkerReceipt(voiceId: voice.voiceId,
                                sourceStamp: proof.sourceStamp, url: marker, stamp: stamp, entryId: entryId, hash: proof.hash)
                        }
                    }
                    let bytes = proof.temporary ?? proof.source
                    guard let size = (try? FileManager.default.attributesOfItem(atPath: bytes.path))?[.size] as? NSNumber,
                          (try? BearyCloudKitSync.cacheMediaFile(at: bytes, totalBytes: size.int64Value,
                            progress: nil, isCancelled: { !attemptIsCurrent() }, editorClearTicket: ticket)) == proof.hash,
                          attemptIsCurrent(), proof.isUnchanged() else { return nil }
                    return proof
                }()
                let replacementRequired = !copyRequested && sameDayEdit && (preparedVoice.map {
                    $0.source != $0.target || originalVoiceKey?.lowercased() != $0.hash
                } == true)
                let voiceReplacement: BearyEditorVoiceReplacementPlan? = {
                    guard replacementRequired, let voice, let preparedVoice, let ticket else { return nil }
                    return BearyEditorVoiceReplacementPlan.prepare(audio: preparedVoice,
                        voiceId: voice.voiceId, entryId: entryId, originalVoiceKey: originalVoiceKey,
                        originalVoiceDuration: originalVoiceDuration, accountId: bucketAccountId,
                        clearTicket: ticket, isCurrent: attemptIsCurrent)
                }()
                let committedRecordingReference = recordingReference
                DispatchQueue.main.async {
                    guard self.editSaveGeneration == generation else { return }
                    guard self.editDocumentClearIsCurrent else { self.retireClearedEditDocument(); return }
                    guard attemptIsCurrent(), let assembled = assembled, (copyRequested || attachments != nil),
                          voice == nil || preparedVoice != nil,
                          !replacementRequired || voiceReplacement != nil else {
                        self.failEditSave()
                        return
                    }
                    if let attachments, !copyRequested {
                        self.editVoiceMarkerReceipt = committedRecordingReference
                        self.editAttachmentRemovalReceipt = (entryId, beforeAttachments, currentAttachments, attachments.removed)
                    }
                    self.commitEditSave(
                        entryId: entryId, trimmed: trimmed,
                        assembled: assembled,
                        bucketAccountId: bucketAccountId,
                        requestOriginAccountId: requestOriginAccountId,
                        deviceOnly: deviceOnly, guestLocal: guestLocal,
                        generation: generation, attemptIsCurrent: attemptIsCurrent, dateMoveGate: dateMoveGate,
                        attachments: attachments, copyRequested: copyRequested, voice: voice, preparedVoice: preparedVoice,
                        voiceReplacement: voiceReplacement, recordingReference: committedRecordingReference,
                        checkpointReceipt: exactCheckpoint)
                }
            }
        }

    }

    /// 编辑保存失败收尾：解冻、提示、检查点立即落盘保留，
    /// 本地文件与编辑内容原样留着可重试（失败保留不丢）。
    private func presentEditConflictCopy(confirmedChange: Bool = false) {
        guard !isPublishing, editDocumentClearIsCurrent, !isEditOriginMismatch(),
              viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        let owner = BearyBookmarkStore.currentOwner()
        let version = editorEditVersion
        let document = draftDocumentIdentity.generation
        let title = confirmedChange ? NSLocalizedString("composer.edit.conflict_title", comment: "")
            : NSLocalizedString("composer.edit.conflict_unconfirmed", comment: "")
        BearyConfirmSheet.show(from: self, title: title,
            message: NSLocalizedString("composer.edit.conflict_kept", comment: ""), actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.edit.conflict_save_copy", comment: ""), style: .default) { [weak self] in
                    guard let self, !self.isPublishing, self.editDocumentClearIsCurrent,
                          !self.isEditOriginMismatch(), !self.hasMarkedText,
                          BearyBookmarkStore.currentOwner() == owner, self.editorEditVersion == version,
                          self.draftDocumentIdentity.matches(document) else { return }
                    self.editConflictCopyRequested = true
                    self.performUpdate(trimmed: self.committedContent().trimmed)
                },
                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel)
            ])
    }

    // An explicit copy does not consume the old checkpoint, its media, or
    // any original diary sidecar. The deterministic ID makes interrupted
    // copies retryable without overwriting a previously completed copy.
    private func saveConflictCopy(proposed: Entry, original: Entry, account: Int, generation: Int,
                                  attemptIsCurrent: @escaping () -> Bool, voice: BearyDraftVoiceItem?,
                                  preparedVoice: BearyEditorPreparedFile?) {
        guard let id = original.id, let checkpointAccount = editCheckpointAccountId() else { failEditSave(); return }
        var checkpoint = buildEditCheckpoint(entryId: id, accountId: checkpointAccount)
        checkpoint.updatedAt = 0
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let song = selectedSong
        guard let checkpointBytes = try? encoder.encode(checkpoint),
              let songBytes = try? encoder.encode(song) else { failEditSave(); return }
        let stamp = BearyCrypto.sha256Hex(checkpointBytes + songBytes + Data(BearyEntrySyncStore.contentFingerprint(proposed).utf8))
        let copyID = "edit-copy-" + String(stamp.prefix(32))
        let ticket = editDocumentClearTicket
        let items = attachmentItems
        let explicitVoiceRemoval = editVoiceRemoved
        let uncertainVoice = editVoiceRefillUnknown
        BearyEntrySync.shared.runDiaryDiskWriteResult(accountId: account, work: {
            BearyLocalClearDurableState.withLocalMutation(ticket) {
                guard attemptIsCurrent(), let source = BearyEntrySyncStore.RowSnapshot.capture(),
                      let live = BearyEntrySyncStore.currentEditSource(accountId: account,
                          original: original, source: source, authorized: attemptIsCurrent),
                      live.authorId == original.authorId,
                      BearyTombstoneStore.publicationTombstonesAreClear(entryIds: [copyID], accountId: account, allowRestored: false)
                else { return false }
                let authorized = { attemptIsCurrent() && source.current() }
                guard var copy = BearyEntrySyncStore.conflictCopyEntry(proposed: proposed, original: original,
                              current: live, id: copyID) else { return false }
                // All photo and video references must already be locally verified
                // by the ordinary editor assembly, never fetched for this copy.
                var media = copy.images ?? []
                media += Array((copy.liveVideos ?? [:]).values)
                if let key = copy.videoKey { media.append(key) }
                if let key = copy.videoPosterKey { media.append(key) }
                guard media.allSatisfy({ key in
                    BearyCloudKitSync.isContentHash(key) && BearyCloudKitSync.localMediaFileURL(forKey: key).map {
                        BearyEditorPreparedFile.hashFile($0, isCurrent: authorized) == key.lowercased()
                    } == true
                }) else { return false }
                let existing = BearyEntrySyncStore.currentEditSource(accountId: account, original: copy,
                    source: source, authorized: attemptIsCurrent)
                if let existing {
                    // A completed copy is immutable from this request; even a
                    // later user edit must never be silently replaced on retry.
                    guard BearyEntrySyncStore.contentFingerprint(existing) == BearyEntrySyncStore.contentFingerprint(copy),
                          existing.authorId == copy.authorId, existing.isPublic != true, existing.visibility == "private",
                          existing.isDeviceOnly, existing.isFaceLocked == copy.isFaceLocked,
                          existing.isArchived == copy.isArchived, existing.createdAt == copy.createdAt else { return false }
                } else if !BearyEntrySyncStore.localPublicationIdIsUnused(accountId: account, entryId: copyID) {
                    return false
                }
                if explicitVoiceRemoval {
                    copy.voiceKey = nil; copy.voiceDuration = nil; copy.voiceFileExtension = nil; copy.transcriptText = nil
                } else if voice != nil || original.voiceKey != nil || original.voiceDuration != nil {
                    guard !uncertainVoice || preparedVoice != nil else { return false }
                    let originalVoiceID = BearyVoiceStore.sanitizedId(id)
                    let sourceURL: URL?
                    let expectedHash: String?
                    if let voice, let preparedVoice {
                        sourceURL = preparedVoice.source
                        expectedHash = preparedVoice.hash
                        if voice.voiceId == originalVoiceID, original.voiceKey?.lowercased() != expectedHash { return false }
                    } else {
                        sourceURL = original.voiceKey.flatMap { BearyCloudKitSync.localMediaFileURL(forKey: $0) }
                            ?? BearyVoiceStore.audioURL(forEntryId: id, accountId: account)
                        expectedHash = original.voiceKey?.lowercased()
                    }
                    guard let sourceURL, let expectedHash, BearyCloudKitSync.isContentHash(expectedHash),
                          let duration = voice?.duration ?? original.voiceDuration,
                          let ext = voice?.fileExtension ?? original.voiceFileExtension,
                          BearyVoiceStore.supportedExtensions.contains(ext),
                          let target = BearyVoiceStore.fileURL(forVoiceId: BearyVoiceStore.sanitizedId(copyID),
                                                               fileExtension: ext, accountId: account),
                          let plan = BearyEditorPreparedFile.prepare(source: sourceURL, target: target,
                                          allowReplacement: false, isCurrent: authorized),
                          plan.hash == expectedHash, authorized(),
                          existing == nil || (existing?.voiceKey == expectedHash && existing?.voiceDuration == duration
                            && existing?.voiceFileExtension == ext && plan.temporary == nil),
                          plan.installConflictCopy(),
                          BearyEditorPreparedFile.hashFile(target, isCurrent: authorized) == expectedHash else { return false }
                    copy.voiceKey = expectedHash; copy.voiceDuration = duration; copy.voiceFileExtension = ext
                    let transcriptID = voice?.voiceId ?? originalVoiceID
                    if let transcriptSource = BearyTranscriptStore.existingSidecarURL(forKey: transcriptID, accountId: account) {
                        guard let target = BearyTranscriptStore.conflictCopySidecarURL(forKey: copyID, accountId: account),
                              let plan = BearyEditorPreparedFile.prepare(source: transcriptSource, target: target,
                                            allowReplacement: false, isCurrent: authorized), authorized(),
                              existing == nil || plan.temporary == nil,
                              plan.installConflictCopy(), BearyEditorPreparedFile.hashFile(target, isCurrent: authorized) == plan.hash else { return false }
                    }
                    copy.transcriptText = BearyTranscriptStore.text(forKey: transcriptID, accountId: account)
                        ?? (voice == nil || voice?.voiceId == originalVoiceID ? copy.transcriptText : nil)
                } else if uncertainVoice || BearyVoiceStore.audioURL(forEntryId: id, accountId: account) != nil {
                    return false // Unknown legacy voice evidence cannot be discarded.
                }
                guard existing == nil || (existing?.voiceKey == copy.voiceKey && existing?.voiceDuration == copy.voiceDuration &&
                      existing?.voiceFileExtension == copy.voiceFileExtension && existing?.transcriptText == copy.transcriptText),
                      authorized(), BearyDiaryAttachmentStore.copyConflictAttachments(items, from: id, to: copyID,
                          accountId: account, readOnly: existing != nil, authorized: authorized) else { return false }
                if existing != nil {
                    guard let receipt = BearyPublishedSongStore.read(entryID: copyID), receipt.song == song else { return false }
                } else if let song {
                    guard let receipt = BearyPublishedSongStore.read(entryID: copyID) else { return false }
                    if receipt.song != song {
                        guard receipt.song == nil, existing == nil, authorized(),
                              BearyPublishedSongStore.setPublished(song, entryID: copyID, isCurrent: authorized),
                              BearyPublishedSongStore.read(entryID: copyID)?.song == song else { return false }
                    }
                }
                guard authorized() else { return false }
                if existing == nil {
                    guard BearyEntrySyncStore.upsertEntry(accountId: account, entry: copy, admitsEdit: authorized),
                          let actual = BearyEntrySyncStore.readCommittedEntry(accountId: account, candidate: copy),
                          actual.id == copyID, actual.createdAt == copy.createdAt, actual.isDeviceOnly,
                          actual.isPublic != true, actual.visibility == "private", actual.isFaceLocked == copy.isFaceLocked,
                          actual.isArchived == copy.isArchived, actual.voiceKey == copy.voiceKey,
                          actual.voiceDuration == copy.voiceDuration, actual.voiceFileExtension == copy.voiceFileExtension,
                          actual.transcriptText == copy.transcriptText, actual.imgDims == copy.imgDims,
                          BearyEntrySyncStore.contentFingerprint(actual) == BearyEntrySyncStore.contentFingerprint(copy) else { return false }
                }
                return attemptIsCurrent()
            } ?? false
        }, completion: { [weak self] saved in
            DispatchQueue.main.async {
                guard let self, self.editSaveGeneration == generation, attemptIsCurrent() else { return }
                self.editConflictCopyRequested = false
                self.isPublishing = false
                self.updatePublishState()
                if saved == true {
                    self.showAlert(message: NSLocalizedString("composer.edit.conflict_copy_saved", comment: ""))
                    BearyWidgetSnapshotWriter.refresh()
                } else {
                    self.showAlert(message: NSLocalizedString("composer.edit.conflict_copy_failed", comment: ""))
                }
            }
        })
    }

    private func failEditSave(message: String? = nil) {
        editConflictCopyRequested = false
        guard editDocumentClearIsCurrent else { retireClearedEditDocument(); return }
        isPublishing = false
        if isEditOriginMismatch() { refreshEditOriginFreeze(); return }
        updatePublishState()
        saveEditCheckpointNow()
        showAlert(message: message ?? NSLocalizedString("composer.save_failed_retry", comment: ""))
    }

    /// 选定日期（yyyy-MM-dd）＋原篇时分秒（篇时区）→ 新
    /// createdAt 毫秒；原篇无 createdAt 时取选定日正午（与新建
    /// 选日期的 localOnlyCreatedAtMs 同口径）。日期串不合法回 nil，
    /// 调用方中止保存并保留改选，不把篇挪到猜的日子。
    static func diaryDateMovedMs(dayKey: String, originalMs: Int?, tzName: String?) -> Int? {
        guard let (year, month, day) = BearyBeijingDay.parseDayKey(dayKey) else { return nil }
        let calendar = BearyBeijingDay.calendar(tzName: tzName)
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        if let originalMs = originalMs {
            let time = calendar.dateComponents([.hour, .minute, .second, .nanosecond],
                                               from: Date(millisecondsSince1970: originalMs))
            comps.hour = time.hour
            comps.minute = time.minute
            comps.second = time.second
            comps.nanosecond = time.nanosecond
        } else {
            comps.hour = 12
        }
        guard let date = calendar.date(from: comps) else { return nil }
        // 回读年月日防溢出归一（2026-02-31 被 Calendar 顺延到 3 月）：
        // 与选定日对不上即不挪。
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == year, back.month == month, back.day == day else { return nil }
        // 四舍五入转毫秒：截断会让浮点误差把整点时刻落到
        // 前一毫秒，午夜时分甚至跨到前一天。
        return Int((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// 本地落盘提交：组 updated 条目 → upsert 本机日文件 →
    /// 成功才清检查点／删编辑期本地文件／回传容器并 kick
    /// 同步；落盘失败保留编辑器与检查点重试。落盘走
    /// runDiaryDiskWrite 与同步收尾同队互斥并记写盘代际，
    /// 在途同步轮次的旧快照不会盖掉本次编辑。
    private func commitEditSave(entryId: String, trimmed: String, assembled: EditMediaAssembly, bucketAccountId: Int, requestOriginAccountId: Int?, deviceOnly: Bool, guestLocal: Bool, generation: Int, attemptIsCurrent: @escaping () -> Bool, dateMoveGate: (() -> Bool)?,
                                attachments: BearyDiaryAttachmentStore.PreparedEditAttachments?, copyRequested: Bool,
                                voice: BearyDraftVoiceItem?, preparedVoice: BearyEditorPreparedFile?,
                                voiceReplacement: BearyEditorVoiceReplacementPlan?,
                                recordingReference: BearyEditorVoiceMarkerReceipt?,
                                checkpointReceipt: BearyDraftStore.EditCheckpointReadReceipt?) {
        guard editDocumentClearIsCurrent else { retireClearedEditDocument(); return }
        // 上传期间切号：不把原账号编辑落进新账号桶，保留
        // 编辑器与检查点，冻结提示切回原账号。
        if isEditOriginMismatch() {
            isPublishing = false
            updatePublishState()
            saveEditCheckpointNow()
            refreshEditOriginFreeze()
            return
        }
        guard let original = editingEntry else {
            failEditSave()
            return
        }
        guard copyRequested || (!recoveredEditSourceUnproven &&
              recoveredEditSourceStamp.map({ $0 == BearyEntrySyncStore.editSourceStamp(original) }) != false) else {
            isPublishing = false
            updatePublishState()
            saveEditCheckpointNow { [weak self] saved in
                if saved { self?.presentEditConflictCopy() } else { self?.showAlert(message: NSLocalizedString("composer.save_failed_retry", comment: "")) }
            }
            return
        }
        var updated = original
        updated.content = trimmed
        updated.updatedAt = Date.nowMs
        // 日期改选：createdAt 挪到选定日（保留原时分秒、按篇时区
        // 计日），归档日文件／排序／月历／提醒全按 createdAt 走，
        // 随之跟新日期对；upsertEntry 负责摘掉旧日文件里的副本。
        if let instant = selectedDiaryInstantMs {
            guard BearyBeijingDay.dayKey(ofMs: instant, tzName: updated.tzName) == currentDiaryDateKey() else {
                failEditSave()
                return
            }
            updated.createdAt = instant
        } else if let selectedDiaryDate = selectedDiaryDate {
            // 改选日期算不出新时间戳（日期串不合法）时中止
            // 保存：failEditSave 保留检查点与改选值可重试，
            // 不静默按原日期落盘再清掉改选。
            guard let movedMs = Self.diaryDateMovedMs(dayKey: selectedDiaryDate,
                                                      originalMs: editingEntry?.createdAt,
                                                      tzName: updated.tzName) else {
                failEditSave()
                return
            }
            updated.createdAt = movedMs
        }
        if composerDeviceOnly { updated.deviceOnly = true }
        // 待同步标记：非只留本机／非游客的编辑在同步路拉回
        // 同 id 前标记 localOrigin，防同步收尾误删；只留本机
        // ／游客原标记原样保留。
        if BearyGuestPublishPolicy.shouldMarkEditPendingSync(deviceOnly: deviceOnly, guestLocalEdit: guestLocal) {
            updated.localOrigin = true
        }
        // MCP 止血：本地编辑分叉时记版本指纹基线——编辑前显示版
        // 不是本地独有版时，它的指纹即服务端版基线，同 id 合并
        // 凭基线判定谁改过、不恒胜。已是本地版且带基线则保留
        // 原基线；老分叉没基线不冒充（留空默认本地胜、合并补记）。
        if updated.serverBaselineFingerprint == nil,
           editingEntry?.isLocalOrigin != true,
           editingEntry?.isDeviceOnly != true,
           let editingEntry = editingEntry {
            updated.serverBaselineFingerprint =
                BearyEntrySyncStore.contentFingerprint(editingEntry)
        }
        updated.title = headlineText.nilIfEmpty
        updated.images = assembled.images
        updated.liveVideos = assembled.liveVideos.nilIfEmpty
        var dims = updated.imgDims ?? [:]
        for (key, value) in assembled.imgDims { dims[key] = value }
        updated.imgDims = dims.filter { assembled.images.contains($0.key) }
        switch assembled.videoIntent {
        case .unchanged:
            break // Keep legacy metadata even when refill is incomplete.
        case .removed:
            updated.videoKey = nil
            updated.videoPosterKey = nil
            updated.videoDuration = nil
            updated.videoUrl = nil
            updated.videoPosterUrl = nil
        case .replacement:
            guard let key = assembled.videoKey?.nonBlank,
                  let poster = assembled.videoPosterKey?.nonBlank,
                  let duration = assembled.videoDuration else {
                failEditSave()
                return
            }
            if key != updated.videoKey { updated.videoUrl = nil }
            if poster != updated.videoPosterKey { updated.videoPosterUrl = nil }
            updated.videoKey = key
            updated.videoPosterKey = poster
            updated.videoDuration = duration
        case .unresolved:
            failEditSave()
            return
        }
        // Missing refill differs from explicit removal. Preserve the
        // actual primary for same-day edits only; date migration and explicit
        // replacement/removal keep their existing writer behavior.
        if let voice {
            guard let preparedVoice else { failEditSave(); return }
            updated.voiceKey = preparedVoice.hash
            updated.voiceDuration = voice.duration
            updated.voiceFileExtension = voice.fileExtension
        } else if editVoiceRemoved || (selectedDiaryDate != nil && !copyRequested) {
            updated.voiceKey = nil
            updated.voiceDuration = nil
            updated.voiceFileExtension = nil
        }
        updated.weather = selectedWeather
        updated.tags = selectedTags
        updated.temperatureC = selectedTemperature
        updated.locationName = selectedLocation?.name
        updated.locationDistrict = selectedLocation?.district
        updated.locationLatitude = selectedLocation?.latitude
        updated.locationLongitude = selectedLocation?.longitude
        updated.locationCountry = selectedLocation?.country
        updated.locationRegion = selectedLocation?.region
        updated.locationCity = selectedLocation?.city
        updated.locationStreet = selectedLocation?.street
        updated.quoteId = lockedQuote?.entryId
        updated.quote = nil
        if lockedQuote == nil, !editQuoteClearedByUser {
            updated.quoteId = editingEntry?.quoteId ?? editingEntry?.quote?.id
        } else if let locked = lockedQuote, !locked.isDeleted {
            updated.quoteId = locked.entryId
        } else {
            // 已删引用／用户清引用：quoteId 与 quote 一并清，
            // 不留悬空引用。
            updated.quoteId = nil
            updated.quote = nil
        }
        // Report the real writer receipt, not elapsed wall-clock time. The
        // result entry point also returns nil when a queued write is retired
        // before running, so the old false-failure watchdog is unnecessary.
        if copyRequested {
            saveConflictCopy(proposed: updated, original: original, account: bucketAccountId,
                             generation: generation, attemptIsCurrent: attemptIsCurrent,
                             voice: voice, preparedVoice: preparedVoice)
            return
        }
        guard let attachments else { failEditSave(); return }
        let dateMoved = selectedDiaryDate != nil
        let timeChanged = selectedDiaryInstantMs != nil
        let writerVoiceReplacement: BearyEntrySyncStore.EditorVoiceReplacement?
        if let voiceReplacement {
            guard !dateMoved, let createdAt = updated.createdAt,
                  let day = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: updated.tzName),
                  updated.voiceKey == voiceReplacement.audio.hash else { failEditSave(); return }
            writerVoiceReplacement = .init(entryId: entryId, dayKey: day, voiceHash: voiceReplacement.audio.hash)
        } else {
            writerVoiceReplacement = nil
        }
        let writeBook = bookSelectionChanged
        let bookId = selectedBookId
        let songIntent = editSongIntent
        let retryStamp = pendingEditPrimaryStamp
        let removeVoice = editVoiceRemoved
        let preserveUnknownVoice = voice == nil && !removeVoice && !dateMoved
        let ticket = editDocumentClearTicket
        typealias EditWriteResult = (complete: Bool, committedEntry: Entry,
            beforeCommit: Entry, editConflict: Bool, hasNewRevision: Bool, committedSong: BearySongReceipt?, bookUnavailable: Bool,
            intentReceipt: BearyDraftStore.EditCheckpointReadReceipt?, plannedStamp: String?, installedPrimary: Entry?)
        BearyEntrySync.shared.runDiaryDiskWriteResult(accountId: bucketAccountId, work: { () -> EditWriteResult in
            var savedEntry = updated
            var previousEntry = original
            var conflict = false
            var confirmedChange = false
            var savedSong: BearySongReceipt?
            var bookUnavailable = false
            var intentReceipt: BearyDraftStore.EditCheckpointReadReceipt?
            var plannedStamp: String?
            // Wait for the existing metadata lock before admitting the short
            // clear claim. No large byte preparation or waiting on that lock
            // contributes to the clear drain.
            // A replacement publishes deletion records and can unlink originals.
            // Keep the old manifest live until every other edit write has succeeded.
            let replacingAttachments = attachments.replacementIndex != nil
            var complete = BearyDiaryAttachmentStore.withPreparedEditAttachments(attachments) {
                BearyLocalClearDurableState.withLocalMutation(ticket) {
                    guard attemptIsCurrent(), dateMoveGate?() != false,
                          preparedVoice?.isUnchanged() != false,
                          voiceReplacement?.isUnchanged() != false,
                          songIntent.map({ BearyPublishedSongStore.canCommit($0, entryID: entryId) }) != false
                    else { return false }
                    // Validate the book before finishing either half of a move.
                    if writeBook {
                        guard let catalog = BearyDiaryBookStore.completeExportState(accountId: bucketAccountId),
                              bookId.map({ id in catalog.books.contains { $0.id == id } }) ?? true else {
                            bookUnavailable = true
                            return false
                        }
                    }
                    guard let retryReceipt = checkpointReceipt,
                          BearyDraftStore.editCheckpointReceiptIsCurrent(retryReceipt) else { return false }
                    var baseline = original
                    var proposal = updated
                    var resumed = false
                    if let move = BearyDraftStore.pendingMove(retryReceipt),
                       let paired = BearyEntrySyncStore.checkedMoveDestination(account: bucketAccountId,
                           original: original, receipt: retryReceipt, finish: false, expected: move, authorized: attemptIsCurrent) {
                        // Selecting the original day clears selectedDiaryDate. Only
                        // the initiating draft can cancel a provisional install.
                        let returning = !dateMoved && retryStamp == move.newStamp && original.createdAt != paired.createdAt
                        let retained = returning ? original : paired
                        // The user may have edited again since the interruption.
                        // Check the new proposal before retiring the exact old copy.
                        // After Discard a new editor can still be showing the
                        // former day. Never replay its unchanged fields over
                        // the saved version. Apply the usual three-way merge.
                        var base = retained
                        if original.createdAt != paired.createdAt && retryStamp != move.newStamp {
                            base = original
                            base.updatedAt = original.updatedAt ?? original.createdAt
                            base.createdAt = paired.createdAt
                            if !dateMoved {
                                guard !timeChanged else {
                                    conflict = true
                                    confirmedChange = true
                                    return false
                                }
                                proposal.createdAt = paired.createdAt
                            }
                        }
                        guard let rebased = BearyEntrySyncStore.mergeEditProposal(
                            original: base, proposal: proposal, current: retained),
                              dateMoveGate?() != false, attemptIsCurrent() else { return false }
                        proposal = rebased
                        if !returning { plannedStamp = move.newStamp }
                        guard let installed = BearyEntrySyncStore.checkedMoveDestination(account: bucketAccountId,
                            original: original, receipt: retryReceipt, finish: true, expected: move,
                            keepOriginal: returning, authorized: attemptIsCurrent)
                        else { return false }
                        baseline = installed
                        resumed = true
                    }
                    guard let source = BearyEntrySyncStore.RowSnapshot.capture(),
                          let current = BearyEntrySyncStore.currentEditSource(accountId: bucketAccountId,
                              original: baseline, source: source, authorized: attemptIsCurrent) else {
                        conflict = true
                        return false
                    }
                    guard let merged = BearyEntrySyncStore.mergeEditProposal(original: baseline, proposal: proposal, current: current),
                          source.current(), attemptIsCurrent() else {
                        confirmedChange = source.current() && attemptIsCurrent()
                            && current.id == original.id && !BearyEntrySyncStore.sameDisplayedRow(baseline, current)
                        conflict = true
                        return false
                    }
                    // Media/date and sidecar commits carry their original exact receipts.
                    // Never combine such work with a concurrent primary revision.
                    if !BearyEntrySyncStore.sameDisplayedRow(baseline, current),
                       dateMoved || timeChanged || preparedVoice != nil || removeVoice || writeBook || songIntent != nil || attachments.hasChanges {
                        confirmedChange = true
                        conflict = true
                        return false
                    }
                    // Revalidate the exact read just before the publication fence begins,
                    // after write preparation. The shared diary queue serializes these writes.
                    let admitsEdit = {
                        attemptIsCurrent() && source.current()
                            && BearyDraftStore.editCheckpointReceiptIsCurrent(intentReceipt ?? retryReceipt)
                            && BearyEntrySyncStore.currentEditSource(accountId: bucketAccountId,
                                 original: baseline, source: source, authorized: attemptIsCurrent)
                               .map({ BearyEntrySyncStore.sameDisplayedRow($0, current) }) == true
                    }
                    guard admitsEdit() else { return false }
                    // Back up the exact prior text before changing it. Failure
                    // leaves the primary and the edit checkpoint untouched.
                    if (current.content ?? "") != (merged.content ?? "") || (current.title ?? "") != (merged.title ?? "") {
                        guard BearySnapshotCache.recordLocalSnapshotVerified(accountId: bucketAccountId,
                            entryId: entryId, title: current.title, content: current.content ?? "",
                            editClearTicket: ticket, authorized: { attemptIsCurrent() && source.current() }),
                              admitsEdit() else { return false }
                    }
                    previousEntry = current
                    savedEntry = merged
                    let preservePrimaryIntent: ([Entry]) -> Bool = { rows in
                        let matches = rows.filter { $0.id == entryId }
                        guard matches.count == 1, let originalReceipt = checkpointReceipt,
                              let stamp = BearyEntrySyncStore.editPrimaryReceiptStamp(matches[0]),
                              let recorded = BearyDraftStore.recordPendingEditPrimary(stamp, receipt: originalReceipt)
                        else { return false }
                        intentReceipt = recorded
                        plannedStamp = stamp
                        return true
                    }
                    let committed = BearyCommitCompletion.run(primary: {
                    guard let priorMS = current.createdAt, let nextMS = merged.createdAt,
                          let priorDay = BearyBeijingDay.dayKey(ofMs: priorMS, tzName: current.tzName),
                          let nextDay = BearyBeijingDay.dayKey(ofMs: nextMS, tzName: merged.tzName)
                    else { return false }
                    if priorDay != nextDay {
                        guard dateMoved, writerVoiceReplacement == nil, admitsEdit(),
                              recordingReference?.beginPrimaryAttempt() != false else { return false }
                        let moved = BearyEntrySyncStore.commitDayMove(account: bucketAccountId,
                            current: current, proposal: merged, source: source,
                            willWrite: { recordingReference?.noteWriteAttempt() },
                            verified: { recordingReference?.noteVerifiedRows($0) },
                            record: { move in
                                guard admitsEdit(), dateMoveGate?() != false,
                                      let receipt = BearyDraftStore.recordPendingEditPrimary(
                                        move.newStamp, receipt: retryReceipt, move: move) else { return nil }
                                intentReceipt = receipt
                                plannedStamp = move.newStamp
                                return receipt
                            }, authorized: attemptIsCurrent)
                        let recorded = recordingReference?.finishPrimaryAttempt() ?? true
                        return moved && recorded
                    }
                    if resumed, recordingReference == nil, writerVoiceReplacement == nil {
                        var comparable = merged
                        comparable.updatedAt = current.updatedAt
                        if BearyEntrySyncStore.sameDisplayedRow(comparable, current) {
                            savedEntry = current
                            return admitsEdit()
                        }
                    }
                    if preserveUnknownVoice {
                        guard let actual = BearyEntrySyncStore.commitLocalVoicePreservation(
                            accountId: bucketAccountId, proposal: merged, admitsEdit: admitsEdit,
                            primaryPreparedRows: preservePrimaryIntent, resumedMoveID: resumed ? entryId : nil) else { return false }
                        savedEntry = actual
                        return true
                    }
                    if let recordingReference {
                        guard recordingReference.beginPrimaryAttempt() else { return false }
                        let result = BearyEntrySyncStore.upsertEntry(
                            accountId: bucketAccountId, entry: merged, removeFromOtherDays: false,
                            admitsEdit: admitsEdit, primaryWriteAttempt: { recordingReference.noteWriteAttempt() },
                            primaryVerifiedRows: { recordingReference.noteVerifiedRows($0) },
                            primaryPreparedRows: preservePrimaryIntent, editorVoiceReplacement: writerVoiceReplacement, resumedMoveID: resumed ? entryId : nil)
                        let verifiedRecording = recordingReference.finishPrimaryAttempt()
                        return result && verifiedRecording
                    }
                    if let writerVoiceReplacement {
                        var verified = false
                        let result = BearyEntrySyncStore.upsertEntry(accountId: bucketAccountId, entry: merged,
                            admitsEdit: admitsEdit, primaryVerifiedRows: { rows in
                                let matching = rows.filter { $0.id == entryId }
                                verified = matching.count == 1
                                    && writerVoiceReplacement.matches(matching[0], dayKey: writerVoiceReplacement.dayKey)
                            }, primaryPreparedRows: preservePrimaryIntent, editorVoiceReplacement: writerVoiceReplacement, resumedMoveID: resumed ? entryId : nil)
                        return result && verified
                    }
                    return BearyEntrySyncStore.upsertEntry(accountId: bucketAccountId, entry: merged, removeFromOtherDays: false,
                        admitsEdit: admitsEdit, primaryPreparedRows: preservePrimaryIntent, resumedMoveID: resumed ? entryId : nil)
                }, sidecars: [
                    { !writeBook || BearyDiaryBookStore.assign(accountId: bucketAccountId, entryId: entryId, bookId: bookId) },
                    { replacingAttachments || BearyDiaryAttachmentStore.commitPreparedEditAttachments(attachments) },
                    {
                        if let voice {
                            if let voiceReplacement { return voiceReplacement.commit() }
                            return preparedVoice?.install() == true
                                && BearyTranscriptStore.copyForCommit(voiceId: voice.voiceId, toEntryId: entryId, accountId: bucketAccountId)
                        }
                        guard removeVoice else { return true }
                        BearyVoiceStore.deleteVoice(forEntryId: entryId, accountId: bucketAccountId)
                        BearyTranscriptStore.delete(forKey: entryId, accountId: bucketAccountId)
                        return BearyVoiceStore.audioURL(forEntryId: entryId, accountId: bucketAccountId) == nil
                            && BearyTranscriptStore.existingSidecarURL(forKey: entryId, accountId: bucketAccountId) == nil
                    }
                    ])
                    // The exact draft source was published, so its old crash
                    // recovery marker must not later revive it. Retain the
                    // source bytes: a complete unreferenced proof across all
                    // draft/trash/entry writers is not available here.
                    guard committed else { return false }
                    if let preparedVoice, let recordingReference {
                        guard BearyEditorPreparedFile.stamp(preparedVoice.source) == recordingReference.sourceStamp,
                              let actualStamp = BearyEditorPreparedFile.stamp(recordingReference.url) else { return false }
                        if actualStamp != .absent {
                            guard actualStamp == recordingReference.stamp else { return false }
                            do { try FileManager.default.removeItem(at: recordingReference.url) }
                            catch { return false }
                        }
                        guard BearyEditorPreparedFile.stamp(recordingReference.url) == .absent else { return false }
                    }
                    // Publish the song before finalizing any attachment replacement,
                    // after primary, media and receipt completion, still
                    // under the original document admission. No UI write.
                    guard let songIntent else { return true }
                    guard attemptIsCurrent() else { return false }
                    savedSong = BearyPublishedSongStore.commit(songIntent, entryID: entryId,
                        isCurrent: attemptIsCurrent)
                    return savedSong != nil
                } ?? false
            } ?? false
            // A fresh unique receipt read after the writer closes its publication
            // fence can prove that the exact planned primary survived even when
            // a subsequent sidecar failed. Duplicates, deletion, other writes,
            // unavailable files and a failed primary admission are never rebased.
            let installedPrimary: Entry?
            if let plannedStamp, attemptIsCurrent(), let source = BearyEntrySyncStore.RowSnapshot.capture(),
               let actual = BearyEntrySyncStore.currentEditSource(accountId: bucketAccountId, original: original,
                    source: source, authorized: attemptIsCurrent),
               BearyEntrySyncStore.editPrimaryReceiptStamp(actual) == plannedStamp {
                installedPrimary = actual
                if complete && replacingAttachments {
                    // Still on the diary writer. Reacquire the original lock order and
                    // recheck the plan, account, checkpoint and row after the readback.
                    complete = BearyDiaryAttachmentStore.withPreparedEditAttachments(attachments) {
                        BearyLocalClearDurableState.withLocalMutation(ticket) {
                            guard attemptIsCurrent(), source.current(),
                                  attachments.entryId == entryId, attachments.accountId == bucketAccountId,
                                  let receipt = intentReceipt ?? checkpointReceipt,
                                  BearyDraftStore.editCheckpointReceiptIsCurrent(receipt) else { return false }
                            return BearyDiaryAttachmentStore.commitPreparedEditAttachments(attachments)
                        } ?? false
                    } ?? false
                }
            } else {
                installedPrimary = nil
                if replacingAttachments { complete = false }
            }
            return (complete, savedEntry, previousEntry, conflict, confirmedChange, savedSong, bookUnavailable,
                    intentReceipt, plannedStamp, installedPrimary)
        }, completion: { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.editSaveGeneration == generation else { return }
                guard self.editDocumentClearIsCurrent else { self.retireClearedEditDocument(); return }
                guard let result else { self.failEditSave(); return }
                let (complete, committedEntry, beforeCommit, editConflict, hasNewRevision, committedSong, bookUnavailable,
                    intentReceipt, plannedStamp, installedPrimary) = result
                if let intentReceipt, let checkpointReceipt {
                    let ownership = self.editCheckpointOwnership
                    BearyDraftStore.ioQueue.async {
                        BearyDraftStore.advanceEditCheckpointOwnership(ownership, from: checkpointReceipt, to: intentReceipt)
                    }
                }
                if let plannedStamp { self.pendingEditPrimaryStamp = plannedStamp }
                guard complete, attemptIsCurrent() else {
                    if let installedPrimary, attemptIsCurrent() {
                        self.editingEntry = installedPrimary
                        self.editBaselineUpdatedAt = installedPrimary.updatedAt
                        self.recoveredEditSourceStamp = BearyEntrySyncStore.editSourceStamp(installedPrimary)
                        self.recoveredEditSourceUnproven = self.recoveredEditSourceStamp == nil
                        if dateMoved { self.selectedDiaryDate = nil }
                        self.selectedDiaryInstantMs = nil
                    }
                    if bookUnavailable && attemptIsCurrent() {
                        self.failEditSave(message: NSLocalizedString("composer.edit.book_unavailable", comment: ""))
                    } else if editConflict {
                        self.isPublishing = false
                        self.updatePublishState()
                        self.saveEditCheckpointNow { saved in
                            if saved { self.presentEditConflictCopy(confirmedChange: hasNewRevision) } else { self.showAlert(message: NSLocalizedString("composer.save_failed_retry", comment: "")) }
                        }
                    } else if installedPrimary != nil && attemptIsCurrent() {
                        self.failEditSave(message: NSLocalizedString("composer.edit.incomplete", comment: ""))
                    } else { self.failEditSave() }
                    return
                }
                self.editVoiceMarkerReceipt = nil
                self.editAttachmentRemovalReceipt = nil
                self.editAttachmentEffects.reset()
                _ = self.finishCommittedVoiceEdit(entryId: entryId)
                self.isPublishing = false
                self.updatePublishState()
                self.deleteEditLocalFiles()
                // 归属改选落盘：只在用户亲手改过时 assign（含 nil 解绑），
                // 没改过不重打时间戳；assign 自带同步记账。
                self.bookSelectionChanged = false
                if let committedSong {
                    self.originalEditSong = committedSong
                    self.editSongIntent = nil
                }
                self.finishCommittedEditAttachments()
                self.commitPendingRemoval()
                // The checkpoint could already have been replaced by a new
                // edit when this deferred cleanup runs. Never clear by ID.
                // The no-dirty path has already cleared its own checkpoint.
                if let finalReceipt = intentReceipt ?? checkpointReceipt {
                    BearyDraftStore.ioQueue.async {
                        _ = BearyDraftStore.performAdmittedAsyncMutation(ticket: ticket, mutation: {
                            BearyDraftStore.discardReadCheckpoint(finalReceipt)
                        })
                    }
                }
                self.editingEntry = committedEntry
                self.editBaselineUpdatedAt = committedEntry.updatedAt
                self.recoveredEditSourceStamp = nil
                self.recoveredEditSourceUnproven = false
                self.pendingEditPrimaryStamp = nil
                // 日期改选已落盘：清改选值（原篇日期即新日期，
                // 不再判脏）；提醒按新归档日重算（挪离今天要把
                // 今晚提醒排回来、挪到今天要撤掉，refreshAll
                // 按 createdAt 全量重算即对）。
                self.selectedDiaryDate = nil
                self.selectedDiaryInstantMs = nil
                self.refreshMetaRow()
                BearyLocalNotifications.shared.refreshAll(force: true)
                // 在途切号：编辑已按原账号落盘，不回传容器
                // （当前账号已不是原账号），冻结提示切回查看。
                if self.isEditOriginMismatch() {
                    self.refreshEditOriginFreeze()
                    return
                }
                self.onUpdated?(committedEntry)
                if !deviceOnly, committedEntry.isContentExposable, !committedEntry.isDeviceOnly,
                   committedEntry.isLocked != true, BearyWebDAV.trial {
                    BearyWebDAV.scheduleAutomatic(bucketAccountId)
                }
                // 非只留本机／非游客：kick 同步轮次推本次编辑
                // （无路时轮次自拦，条目待同步保留）。
                if BearyGuestPublishPolicy.shouldMarkEditPendingSync(deviceOnly: deviceOnly, guestLocalEdit: guestLocal) {
                    BearyEntrySync.shared.kickForCurrentUser(reason: .save)
                }
            }
        })
    }
}

// MARK: - 编辑媒体组装（媒体迁移片4）

extension BearyComposerViewController {

    /// 待经 transport 上传的新媒体字节（组装时收集）。
    enum EditMediaUpload {
        case image(data: Data, mimeType: String, width: Int, height: Int, liveVideoData: Data?)
        case video(fileURL: URL, mimeType: String, duration: Int, width: Int, height: Int, fileSize: Int, posterData: Data)
    }

    /// 编辑媒体组装结果：条目引用终态＋待上传字节。
    struct EditMediaAssembly {
        var images: [String]
        var liveVideos: [String: String]
        var imgDims: [String: [Int]]
        var videoKey: String?
        var videoPosterKey: String?
        var videoDuration: Int?
        var videoIntent: BearyEditVideoIntent
        var uploads: [EditMediaUpload]
    }

    /// 主线程拍的媒体快照（值类型，后台组装不碰 UI 项）。
    struct EditMediaSnapshot {
        struct Image {
            var key: String?
            var localFile: String?
            var uploadMode: BearyUploadMode?
            var originalFile: String?
            var liveVideoKey: String?
            var liveVideoFile: String?
            var liveVideoData: Data?
            var width: Int
            var height: Int
        }
        struct Video {
            var serverKey: String?
            var posterKey: String?
            var localFile: String?
            var posterFile: String?
            var duration: Int
            var width: Int
            var height: Int
            var mimeType: String?
        }
        var images: [Image]
        var video: Video?
        var videoIntent: BearyEditVideoIntent
    }

    func makeEditMediaSnapshot() -> EditMediaSnapshot {
        let images = imageItems.map { item in
            EditMediaSnapshot.Image(
                key: item.key,
                localFile: item.localFile,
                uploadMode: item.uploadMode,
                originalFile: item.originalFile,
                liveVideoKey: item.liveVideoKey,
                liveVideoFile: item.liveVideoFile,
                liveVideoData: item.liveVideoData,
                width: Int(item.imageView.image?.size.width ?? 0),
                height: Int(item.imageView.image?.size.height ?? 0))
        }
        let video = videoItem.map { item in
            EditMediaSnapshot.Video(
                serverKey: item.serverKey,
                posterKey: item.posterKey,
                localFile: item.localFile,
                posterFile: item.posterFile,
                duration: item.duration,
                width: item.width,
                height: item.height,
                mimeType: item.mimeType)
        }
        return EditMediaSnapshot(images: images, video: video, videoIntent: currentEditVideoIntent())
    }

    /// 本地组装（后台队列）：新图／新实况／新视频本地文件流
    /// 式进内容哈希缓存、按哈希引用并收集待上传字节；已有
    /// key 的项原样保留（旧 server key／哈希 key 都不重指，
    /// 不删旧 key）。pending 篇已有哈希媒体尚未上过任何同
    /// 步路，includePendingMedia 时一并收集上传。任一本地
    /// 文件进不了缓存／读不到字节／视频缺封面即返回 nil
    /// 整单失败，调用方保留编辑器与检查点，不写缺件条目、
    /// 不静默丢图。内联 GIF key 照常附在末尾。
    static func assembleEditMedia(snapshot: EditMediaSnapshot, gifKeys: [String], accountId: Int?, includePendingMedia: Bool, collectTransportUploads: Bool, editorClearTicket: BearyLocalClearDurableState.LocalMutationTicket? = nil, editorAttemptIsCurrent: () -> Bool = { true }) -> EditMediaAssembly? {
        guard snapshot.videoIntent != .unresolved else { return nil }
        let scoped = editorClearTicket != nil
        func stillCurrent() -> Bool {
            !scoped || (BearyLocalClearDurableState.acceptsLocalMutation(editorClearTicket) && editorAttemptIsCurrent())
        }
        func mediaURL(_ key: String) -> URL? {
            scoped ? BearyCloudKitSync.editorLocalMediaURL(forKey: key, clearTicket: editorClearTicket)
                : BearyCloudKitSync.localMediaFileURL(forKey: key)
        }
        func mediaData(_ key: String) -> Data? {
            if scoped {
                guard let url = mediaURL(key), url.isFileURL else { return nil }
                return try? Data(contentsOf: url) // local-first: allow scoped local media file only
            }
            return BearyCloudKitSync.localMediaData(forKey: key)
        }
        func ensure(_ key: String) -> Bool {
            scoped ? BearyCloudKitSync.editorEnsurePersistentMedia(forKey: key, clearTicket: editorClearTicket)
                : BearyCloudKitSync.ensurePersistentMedia(forKey: key)
        }
        guard stillCurrent() else { return nil }
        var images: [String] = []
        var liveVideos: [String: String] = [:]
        var imgDims: [String: [Int]] = [:]
        var uploads: [EditMediaUpload] = []
        // Do not retain a batch of transport-only Data for a definitely local
        // edit. All existing per-item preparation/validation still runs before
        // the committed hash references and dimensions are returned.
        func collectUpload(_ upload: @autoclosure () -> EditMediaUpload) {
            if collectTransportUploads { uploads.append(upload()) }
        }
        var seen = Set<String>()
        for item in snapshot.images {
            guard stillCurrent() else { return nil }
            var imageKey = item.key
            var uploadData: Data?
            var uploadMimeType = "image/jpeg"
            var uploadWidth = item.width
            var uploadHeight = item.height
            var liveUploadData: Data?
            if imageKey == nil {
                // 新图原图档：剥 GPS 的原图字节（含 DNG、不限
                // 大小）进缓存＋transport，不发压缩版。原画质
                // 定版：原图不可用整单失败、检查点暂存待重试，
                // 绝不回落下方压缩本地文件；省空间档才走下方。
                var assembledOriginal = false
                if item.uploadMode == .original, let originalFile = item.originalFile,
                   let rawData = BearyDraftImageStore.originalData(for: originalFile, accountId: accountId),
                   let stripped = BearyImagePrep.strippedGPSData(rawData),
                   let mime = BearyImagePrep.mimeType(of: stripped),
                   BearyImagePrep.originalUploadMimeTypes.contains(mime),
                   let pixelSize = BearyImagePrep.pixelSize(of: stripped),
                   pixelSize.width > 0, pixelSize.height > 0 {
                    let hashKey = BearyCloudKitSync.cacheMediaData(stripped, editorClearTicket: editorClearTicket)
                    if mediaURL(hashKey) != nil {
                        imageKey = hashKey
                        uploadData = stripped
                        uploadMimeType = mime
                        uploadWidth = pixelSize.width
                        uploadHeight = pixelSize.height
                        imgDims[hashKey] = [pixelSize.width, pixelSize.height]
                        assembledOriginal = true
                    }
                }
                if item.uploadMode == .original, !assembledOriginal {
                    return nil
                }
                if !assembledOriginal {
                    // 省空间档新图：本地文件必须在且进得了
                    // 缓存，否则整单失败保留，不丢图假成功。
                    guard let name = item.localFile,
                          let fileURL = BearyDraftImageStore.fileURL(for: name, accountId: accountId, createDirectory: false),
                          let size = fileSize(of: fileURL),
                          let hashKey = try? BearyCloudKitSync.cacheMediaFile(at: fileURL, totalBytes: size, progress: nil, isCancelled: { !stillCurrent() }, editorClearTicket: editorClearTicket),
                          mediaURL(hashKey) != nil,
                          let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
                        return nil
                    }
                    imageKey = hashKey
                    uploadData = data
                    if item.width > 0, item.height > 0 {
                        imgDims[hashKey] = [item.width, item.height]
                    }
                }
            } else if includePendingMedia, let key = imageKey,
                      BearyCloudKitSync.isContentHash(key),
                      let data = mediaData(key) {
                uploadData = data
                // 缓存里可能是原图字节（DNG/HEIC/PNG，片5）：mime 按实测，
                // 不写死 jpeg 错标。
                uploadMimeType = BearyImagePrep.mimeType(of: data) ?? "image/jpeg"
            }
            guard let imageKey = imageKey, !imageKey.isEmpty else { return nil }
            // 实况终态：已有 live key 原样；新实况本地 mov／
            // 内存 mov 进缓存按哈希引用；pending 已有哈希实况
            // 一并收集上传。
            var liveKey = item.liveVideoKey
            if liveKey == nil || liveKey?.isEmpty == true {
                liveKey = nil
                if let liveData = item.liveVideoData, !liveData.isEmpty {
                    let hash = BearyCloudKitSync.cacheMediaData(liveData, editorClearTicket: editorClearTicket)
                    guard mediaURL(hash) != nil else { return nil }
                    liveKey = hash
                    liveUploadData = liveData
                } else if let liveFile = item.liveVideoFile {
                    guard let liveURL = BearyDraftImageStore.fileURL(for: liveFile, accountId: accountId, createDirectory: false),
                          let liveSize = fileSize(of: liveURL),
                          let liveHash = try? BearyCloudKitSync.cacheMediaFile(at: liveURL, totalBytes: liveSize, progress: nil, isCancelled: { !stillCurrent() }, editorClearTicket: editorClearTicket),
                          mediaURL(liveHash) != nil,
                          let liveData = try? Data(contentsOf: liveURL), !liveData.isEmpty else {
                        return nil
                    }
                    liveKey = liveHash
                    liveUploadData = liveData
                }
            } else if includePendingMedia, let key = liveKey,
                      BearyCloudKitSync.isContentHash(key) {
                liveUploadData = mediaData(key)
            }
            if !seen.contains(imageKey) {
                seen.insert(imageKey)
                images.append(imageKey)
                if let liveKey = liveKey, !liveKey.isEmpty {
                    liveVideos[imageKey] = liveKey
                }
                if let uploadData = uploadData {
                    collectUpload(.image(data: uploadData, mimeType: uploadMimeType, width: uploadWidth, height: uploadHeight, liveVideoData: liveUploadData))
                } else if let liveUploadData = liveUploadData,
                          let data = mediaData(imageKey) {
                    // 图本身已在路上、只有新实况要传：图字节随
                    // 同一次 uploadMedia 带上（内容寻址去重）。
                    collectUpload(.image(data: data, mimeType: BearyImagePrep.mimeType(of: data) ?? "image/jpeg", width: item.width, height: item.height, liveVideoData: liveUploadData))
                }
            }
        }
        for key in gifKeys where !seen.contains(key) {
            seen.insert(key)
            images.append(key)
        }
        // 视频组装：无项不产生引用；提交处区分显式移除与未回填。新视频本地文件进缓存按哈希
        // 引用、封面同款，缺任一整单失败；已有 key 原样，
        // pending 哈希视频一并收集上传。
        var videoKey: String?
        var videoPosterKey: String?
        var videoDuration: Int?
        if snapshot.videoIntent == .replacement, let video = snapshot.video {
            let intent = BearyDraftImageStore.videoIntent(BearyDraftVideoItem(
                localFile: video.localFile, serverKey: video.serverKey,
                posterKey: video.posterKey, posterFile: video.posterFile, duration: video.duration),
                accountId: accountId)
            guard intent != .unresolved, intent != .none else { return nil }
            videoDuration = video.duration
            if case .uploadedReference(let serverKey, _, _) = intent {
                videoKey = serverKey
                videoPosterKey = video.posterKey
                if includePendingMedia, BearyCloudKitSync.isContentHash(serverKey),
                   let fileURL = mediaURL(serverKey),
                   let size = fileSize(of: fileURL),
                   let posterKey = video.posterKey,
                   let posterData = mediaData(posterKey) {
                    collectUpload(.video(fileURL: fileURL, mimeType: video.mimeType ?? "video/mp4", duration: video.duration, width: video.width, height: video.height, fileSize: Int(size), posterData: posterData))
                }
            } else {
                guard let name = video.localFile,
                      let fileURL = BearyDraftImageStore.diaryVideoFileURL(for: name, accountId: accountId),
                      let size = fileSize(of: fileURL), size > 0,
                      let hashKey = try? BearyCloudKitSync.cacheMediaFile(at: fileURL, totalBytes: size, progress: nil, isCancelled: { !stillCurrent() }, editorClearTicket: editorClearTicket),
                      mediaURL(hashKey) != nil else {
                    return nil
                }
                videoKey = hashKey
                var posterData: Data?
                if let posterName = video.posterFile {
                    // 新封面文件在但进不了缓存／读不到：整单
                    // 失败保留，不回退旧封面拼新视频假成功。
                    guard let posterURL = BearyDraftImageStore.fileURL(for: posterName, accountId: accountId, createDirectory: false),
                          let posterSize = fileSize(of: posterURL),
                          let posterHash = try? BearyCloudKitSync.cacheMediaFile(at: posterURL, totalBytes: posterSize, progress: nil, isCancelled: { !stillCurrent() }, editorClearTicket: editorClearTicket),
                          mediaURL(posterHash) != nil,
                          let data = try? Data(contentsOf: posterURL), !data.isEmpty else {
                        return nil
                    }
                    videoPosterKey = posterHash
                    posterData = data
                } else if let posterKey = video.posterKey, !posterKey.isEmpty {
                    videoPosterKey = posterKey
                    posterData = mediaData(posterKey)
                }
                guard let videoPosterKey = videoPosterKey, !videoPosterKey.isEmpty,
                      let posterData = posterData, !posterData.isEmpty else {
                    return nil
                }
                let mimeType = video.mimeType ?? (name.lowercased().hasSuffix(".mov") ? "video/quicktime" : "video/mp4")
                collectUpload(.video(fileURL: fileURL, mimeType: mimeType, duration: video.duration, width: video.width, height: video.height, fileSize: Int(size), posterData: posterData))
            }
            guard let videoKey = videoKey, !videoKey.isEmpty else { return nil }
        }
        if snapshot.videoIntent == .unchanged, includePendingMedia, let video = snapshot.video,
           let serverKey = video.serverKey, BearyCloudKitSync.isContentHash(serverKey),
           let fileURL = mediaURL(serverKey),
           let size = fileSize(of: fileURL), size > 0,
           let posterKey = video.posterKey,
           let posterData = mediaData(posterKey) {
            // Keep opportunistic upload of intact pending original video,
            // without making its current availability a condition of text edits.
            collectUpload(.video(fileURL: fileURL, mimeType: video.mimeType ?? "video/mp4",
                duration: video.duration, width: video.width, height: video.height,
                fileSize: Int(size), posterData: posterData))
        }
        if snapshot.videoIntent == .replacement {
            guard videoKey?.nonBlank != nil, videoPosterKey?.nonBlank != nil, videoDuration != nil else { return nil }
        }
        // 哈希引用须已有校验通过的持久副本（旧 Caches 副本同步
        // 迁入再判）：编辑保存后草稿原文件会被清，字节只在
        // Caches 即原图真丢；缺一整单失败保留编辑器与检查点。
        var hashKeys = images + Array(liveVideos.values)
        if let videoKey { hashKeys.append(videoKey) }
        if let videoPosterKey { hashKeys.append(videoPosterKey) }
        for key in hashKeys where BearyCloudKitSync.isContentHash(key) {
            guard ensure(key) else { return nil }
        }
        // 入库 dims 补齐（补修组C）：已有 key 的存量图／省空间档
        // 快照尺寸为 0／内联 GIF 上面没记 dims 的，落盘前先认快照
        // 实测、再量本机媒体文件头；都量不到留空（首帧回落 280）。
        // commitEditSave 与旧 imgDims 合并，本处实测值优先。
        for key in images where imgDims[key] == nil {
            if let item = snapshot.images.first(where: { $0.key == key }),
               item.width > 0, item.height > 0 {
                imgDims[key] = [item.width, item.height]
            } else if let url = mediaURL(key),
                      let size = BearyImagePrep.pixelSize(ofFileAt: url),
                      size.width > 0, size.height > 0 {
                imgDims[key] = [size.width, size.height]
            }
        }
        guard stillCurrent() else { return nil }
        return EditMediaAssembly(
            images: images, liveVideos: liveVideos, imgDims: imgDims,
            videoKey: videoKey, videoPosterKey: videoPosterKey,
            videoDuration: videoDuration, videoIntent: snapshot.videoIntent, uploads: uploads)
    }

    private static func fileSize(of url: URL) -> Int64? {
        FileManager.default.fileSize(at: url)
    }
}
