import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText
import AVFoundation
import AVKit
import QuickLook

// O-2 拆分：编辑器图片／视频／文件附件／语音（自 BearyComposerViewController.swift 纯搬移，零行为变化）

extension BearyComposerViewController {

    // MARK: - 图片预览（网页 img-preview：无标题、无 + 块，空时整条隐藏）


    func buildImageRow() {
        imageScrollView.showsHorizontalScrollIndicator = false
        imageScrollView.delaysContentTouches = false
        imageStackView.axis = .horizontal
        imageStackView.spacing = BearySpace.sm // beary-lint: allow
        imageStackView.alignment = .center
        imageScrollView.translatesAutoresizingMaskIntoConstraints = false
        imageStackView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(imageScrollView)
        imageScrollView.addSubview(imageStackView)
        // 第二轮增量审计第 6 项：96 高约束单独存引用——无图隐藏整条时停用它，
        // 有图时恢复；不存引用就无法在隐藏态停用（同 statusRow 先例）。
        let imageStripHeight = imageScrollView.heightAnchor.constraint(equalToConstant: 96)
        imageStripHeightConstraint = imageStripHeight
        NSLayoutConstraint.activate([
            // C11：条高 96 = 单项 84 + 下 padding 12（顶 0）。
            imageStripHeight,
            imageStackView.topAnchor.constraint(equalTo: imageScrollView.contentLayoutGuide.topAnchor),
            imageStackView.bottomAnchor.constraint(equalTo: imageScrollView.contentLayoutGuide.bottomAnchor, constant: -12),
            imageStackView.leadingAnchor.constraint(equalTo: imageScrollView.contentLayoutGuide.leadingAnchor),
            imageStackView.trailingAnchor.constraint(equalTo: imageScrollView.contentLayoutGuide.trailingAnchor),
        ])
        refreshImageStripVisibility()
        // 图片条无图时隐藏，写死的 4pt 间距照算；藏起来归 0（refreshImageStripVisibility 内已同步写，此处同口径）。
        contentStack.setCustomSpacing(imageScrollView.isHidden ? 0 : 4, after: imageScrollView)
    }

    // MARK: - 视频日记（单段，最长 60 秒；入口已并进图片选择器）


    /// 视频行：图片条之后、内容栈内（无视频时隐藏、不占位）。
    /// 行内：封面缩略图＋时长＋状态文案＋重试／移除；上传中亮转圈，
    /// 失败亮红字重试（仿图片条失败态）。
    func buildVideoRow() {
        videoRowView.axis = .horizontal
        videoRowView.spacing = BearySpace.sm
        videoRowView.alignment = .center
        videoRowView.translatesAutoresizingMaskIntoConstraints = false
        videoRowView.isHidden = true
        contentStack.addArrangedSubview(videoRowView)
    }

    /// 视频行显隐：有视频项才显示；行高由内容撑起，不另钉高约束。
    func refreshVideoRowVisibility() {
        let shouldShow = videoItem != nil
        // R2 G-13/G-34：显式归零 customSpacing（contentStack spacing=0，
        // 现行无残留；写死防日后改栈间距时隐藏行留缝，图片条同口径）。
        contentStack.setCustomSpacing(0, after: videoRowView)
        guard videoRowView.isHidden == shouldShow else { return }
        BearyMotion.setHidden(!shouldShow, on: videoRowView)
        updateTextViewHeight()
        updatePreferredContentSize()
    }

    // MARK: - 文件附件（2026-12-08 Li 定做，最简版）


    /// 附件行：视频行之后、内容栈内（无附件时隐藏、不占位）；每文件一行，
    /// 见 refreshAttachmentRow。点内容段开系统预览，移除钮在段外。
    func buildAttachmentRow() {
        attachmentRowView.axis = .vertical
        attachmentRowView.spacing = BearySpace.sm
        attachmentRowView.alignment = .fill
        attachmentRowView.translatesAutoresizingMaskIntoConstraints = false
        attachmentRowView.isHidden = true
        contentStack.addArrangedSubview(attachmentRowView)
    }

    /// 附件行刷新：无附件时整行隐藏、不占位（视频行同款）；有附件时每文件
    /// 一行（图标＋文件名＋大小＋移除钮）。行按 tag 认序，重建时 tag 重排。
    func refreshAttachmentRow() {
        for view in attachmentRowView.arrangedSubviews {
            attachmentRowView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (index, item) in attachmentItems.enumerated() {
            if DiaryStamp.enabled && item.diaryStamp != nil && !stampBoard.unavailable.contains(item.id) { continue }
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = BearySpace.sm
            row.alignment = .center
            let icon = UIImageView(image: BearyIconImages.image(named: "icon_attachment", pointSize: 20))
            icon.tintColor = BearyColors.ink
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
            let nameLabel = UILabel()
            nameLabel.text = item.displayName
            nameLabel.font = BearyDynamicType.diaryBodyFont()
            nameLabel.textColor = BearyColors.ink
            nameLabel.lineBreakMode = .byTruncatingTail
            // 文件名先压缩（大小与移除钮不截尾、不被挤出）。
            nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let sizeLabel = UILabel()
            sizeLabel.text = BearyStorageMeter.formatted(bytes: Int64(item.size))
            sizeLabel.font = BearyDynamicType.captionFont()
            sizeLabel.textColor = BearyColors.gray
            sizeLabel.setContentHuggingPriority(.required, for: .horizontal)
            sizeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            let removeButton = BearyButton.smallIconButton(
                iconName: "icon_close", pointSize: 15, tintColor: BearyColors.gray,
                accessibilityLabel: String(
                    format: NSLocalizedString("attachment.delete.accessibility_label", comment: ""),
                    item.displayName))
            removeButton.accessibilityUserInputLabels = [NSLocalizedString("attachment.delete", comment: "")]
            removeButton.tag = index
            removeButton.addTarget(self, action: #selector(removeAttachment(_:)), for: .touchUpInside)
            // 内容段（图标＋文件名＋大小）点开系统预览，详情页同款；
            // 移除钮在段外，点按不进预览。
            let contentStack = BearyActivateStackView()
            contentStack.axis = .horizontal
            contentStack.spacing = BearySpace.sm
            contentStack.alignment = .center
            contentStack.isUserInteractionEnabled = true
            contentStack.tag = index
            contentStack.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(didTapAttachmentRow(_:))))
            contentStack.isAccessibilityElement = true
            contentStack.accessibilityTraits = .button
            contentStack.accessibilityLabel = String(
                format: NSLocalizedString("attachment.preview.accessibility_label", comment: ""),
                item.displayName,
                BearyStorageMeter.formatted(bytes: Int64(item.size))
            )
            contentStack.onActivate = { [weak self] in
                guard let self = self else { return false }
                return self.previewAttachment(index: index)
            }
            icon.isAccessibilityElement = false
            nameLabel.isAccessibilityElement = false
            sizeLabel.isAccessibilityElement = false
            contentStack.addArrangedSubview(icon)
            // Ordinary draft reference may be present before local bytes are.
            // Show that condition in place, not as an interrupting dialog.
            if !isEditMode, item.diaryStamp == nil, attachmentPreviewURL(for: item) == nil {
                let status = NSLocalizedString("attachment.preview_unavailable", comment: "")
                let statusLabel = UILabel()
                statusLabel.text = status
                statusLabel.font = BearyDynamicType.captionFont()
                statusLabel.textColor = BearyColors.gray
                statusLabel.numberOfLines = 0
                statusLabel.isAccessibilityElement = false
                let labels = UIStackView(arrangedSubviews: [nameLabel, statusLabel])
                labels.axis = .vertical
                labels.spacing = BearySpace.attachmentStatusGap
                labels.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                contentStack.addArrangedSubview(labels)
                contentStack.accessibilityLabel = [contentStack.accessibilityLabel, status].compactMap { $0 }.joined(separator: ", ")
            } else {
                contentStack.addArrangedSubview(nameLabel)
            }
            contentStack.addArrangedSubview(sizeLabel)
            row.addArrangedSubview(contentStack)
            row.addArrangedSubview(removeButton)
            attachmentRowView.addArrangedSubview(row)
        }
        contentStack.setCustomSpacing(0, after: attachmentRowView)
        BearyMotion.setHidden(attachmentRowView.arrangedSubviews.isEmpty, on: attachmentRowView)
        if DiaryStamp.enabled { stampBoard.refresh(self) }
        updateTextViewHeight()
        updatePreferredContentSize()
    }

    /// 文件附件钮：点开系统文件选择器（文档＋音频＋视频；图片走照片入口）。
    /// 音频文件回包时转语音项、视频文件转视频项（见 documentPicker 分流），
    /// 文档进附件列。151 反馈视频／录音不能导入：视频此前只在相册选择器
    /// 里可选、文件里的视频全灰，录音与视频落库又被 nil 账号守卫挡死。
    /// 发布在途时不接新文件（图片钮同款第一道守卫）；多选一次可加多份，
    /// 每份单独过上限（见 addAttachmentFile）。
    @objc func didTapAddFile() {
        guard editDocumentClearIsCurrent, !isPublishing, !isClosing,
              !isDraftExitSaving, !editOriginFrozen, !editDocumentCloseRequested,
              attachmentImportBatch == nil,
              !isPublishOriginMismatch(), presentedViewController == nil else { return }
        // Only advertise media that can be added to this document now.
        // Keep the existing extension allowlists and the callback checks:
        // the system picker may still return a disallowed or newly stale URL.
        let voiceCapture = voiceItem == nil && pendingVoiceItem == nil && voiceRecorder == nil
            ? captureVoice(.imported) : nil
        let extensions = (voiceCapture == nil ? [] : Array(BearyVoiceStore.supportedExtensions))
            + (videoItem == nil ? ["mp4", "mov", "m4v"] : [])
        let mediaTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: BearyDiaryAttachmentStore.pickerContentTypes() + mediaTypes, asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = true
        voiceImport = voiceCapture.map { (ObjectIdentifier(picker), $0) }
        bindVideoPicker(picker)
        present(picker, animated: BearyMotion.animated(true))
    }

    private enum AttachmentPreparation {
        case prepared(BearyDiaryAttachmentStore.PreparedDraftFile)
        case failed(String)
        case plusGated
    }

    // The document picker is asCopy. Prepare its local copy on a worker;
    // only the existing short publish/rename is allowed on main, after
    // rechecking the exact originating editor, account and clear ticket.
    private nonisolated static func prepareAttachmentFile(url: URL, isPlus: Bool,
        clearTicket: BearyLocalClearDurableState.LocalMutationTicket?) -> AttachmentPreparation {
        guard BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) else { return .failed("attachment.add_failed") }
        let fileName = url.lastPathComponent
        guard BearyDiaryAttachmentStore.isAllowedExtension(fileName) else { return .failed("attachment.unsupported") }
        guard let size = BearyDiaryAttachmentStore.regularFileSize(at: url), size > 0 else {
            return .failed("attachment.add_failed")
        }
        if !isPlus, size > BearyPlusGate.freeAttachmentMaxBytes { return .plusGated }
        if !isPlus, size > BearyDiaryAttachmentStore.maxSingleFileBytes { return .failed("attachment.too_large") }
        guard let prepared = BearyDiaryAttachmentStore.prepareDraftFile(sourceURL: url, fileName: fileName,
            isPlus: isPlus), BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) else {
            return .failed("attachment.add_failed")
        }
        return .prepared(prepared)
    }

    private func addAttachmentFiles(_ urls: [URL], presentation: BearyVideoPickerPresentation,
        isBatch: Bool, initialFailed: Int, initialPlusGated: Int) {
        guard !urls.isEmpty else {
            reportAttachmentBatch(isBatch: isBatch, failedCount: initialFailed, plusGatedCount: initialPlusGated)
            return
        }
        guard attachmentImportBatch == nil, editDocumentClearIsCurrent, !isPublishing, !isClosing,
              !isDraftExitSaving, !editOriginFrozen, !editDocumentCloseRequested, !isPublishOriginMismatch(),
              currentVideoPickerPresentation(replacementItem: presentation.replacementItem) == presentation else { return }
        let batchID = UUID()
        attachmentImportBatch = batchID
        updatePublishState()
        let clearTicket = editDocumentClearTicket
        let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        let isPlus = BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
        let owner = BearyBookmarkStore.currentOwner()
        let sessionGeneration = SessionManager.shared.currentSessionGeneration
        let authEpoch = SessionManager.shared.currentAuthEpoch
        let scopeCurrent = {
            BearyLocalClearDurableState.acceptsLocalMutation(clearTicket)
                && BearyBookmarkStore.currentOwner() == owner
                && SessionManager.shared.currentSessionGeneration == sessionGeneration
                && SessionManager.shared.currentAuthEpoch == authEpoch
        }

        @MainActor func stillCurrent(_ editor: BearyComposerViewController) -> Bool {
            editor.attachmentImportBatch == batchID && editor.editDocumentClearIsCurrent
                && !editor.isPublishing && !editor.isClosing && !editor.isDraftExitSaving
                && !editor.editOriginFrozen && !editor.editDocumentCloseRequested
                && !editor.isPublishOriginMismatch() && !editor.isBeingDismissed
                && !editor.isMovingFromParent && !editor.closeAfterKeyboardScheduled
                && !editor.publishedCurrentDraft && !editor.initialHandoffRejected
                && scopeCurrent()
                && editor.currentVideoPickerPresentation(replacementItem: presentation.replacementItem) == presentation
        }

        @MainActor func next(_ editor: BearyComposerViewController, _ index: Int, failed: Int, plusGated: Int) {
            guard editor.attachmentImportBatch == batchID else { return }
            guard stillCurrent(editor) else {
                editor.attachmentImportBatch = nil
                editor.updatePublishState()
                return
            }
            guard index < urls.count else {
                editor.attachmentImportBatch = nil
                editor.updatePublishState()
                editor.reportAttachmentBatch(isBatch: isBatch, failedCount: failed, plusGatedCount: plusGated)
                return
            }
            let url = urls[index]
            // At most one staged file; a multi-file pick cannot accumulate an
            // entire second copy of all files in private temporary storage.
            editor.attachmentImportQueue.async { [weak editor] in
                let preparation: AttachmentPreparation = scopeCurrent()
                    ? BearyComposerViewController.prepareAttachmentFile(url: url, isPlus: isPlus, clearTicket: clearTicket)
                    : .failed("attachment.add_failed")
                DispatchQueue.main.async { [weak editor] in
                    guard let editor, editor.attachmentImportBatch == batchID else { return }
                    guard stillCurrent(editor) else {
                        editor.attachmentImportBatch = nil
                        editor.updatePublishState()
                        return
                    }
                    var failed = failed
                    var plusGated = plusGated
                    switch preparation {
                    case .failed(let key):
                        failed += 1
                        if !isBatch { editor.showToast(message: NSLocalizedString(key, comment: "")) }
                    case .plusGated:
                        plusGated += 1
                        if !isBatch { editor.presentPlusPageAfterAttachmentToast() }
                    case .prepared(let prepared):
                        // Membership can expire during a long copy. Do not
                        // publish a newly disallowed large file after admission.
                        let currentPlus = BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
                        if !currentPlus && Int64(prepared.item.size) > BearyPlusGate.freeAttachmentMaxBytes {
                            plusGated += 1
                            if !isBatch { editor.presentPlusPageAfterAttachmentToast() }
                        } else if let item = prepared.publish(accountId: accountId, clearTicket: clearTicket,
                            authorized: { stillCurrent(editor) }) {
                            // The move and append are one main-thread delivery;
                            // no closed/replaced document can acquire the file.
                            guard stillCurrent(editor) else {
                                editor.attachmentImportBatch = nil
                                editor.updatePublishState()
                                return
                            }
                            editor.attachmentItems.append(item)
                            editor.refreshAttachmentRow()
                            editor.scheduleDraftSave()
                            editor.updatePublishState()
                        } else {
                            failed += 1
                            if !isBatch { editor.showToast(message: NSLocalizedString("attachment.add_failed", comment: "")) }
                        }
                    }
                    next(editor, index + 1, failed: failed, plusGated: plusGated)
                }
            }
        }
        next(self, 0, failed: initialFailed, plusGated: initialPlusGated)
    }

    /// 免费超 10MB：先 toast 说明上限，再跳 Plus 页（说明先看清，
    /// 不直接被 Plus 页盖住）。
    func presentPlusPageAfterAttachmentToast() {
        showToast(message: NSLocalizedString("attachment.plus_size_limit", comment: ""))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self = self, self.presentedViewController == nil else { return }
            BearyPlusGate.presentPlusPage(from: self)
        }
    }

    /// 附件内容段点按：系统预览打开（QLPreviewController，数据源
    /// 见文件尾扩展；多份时可在预览里左右翻）。
    @objc func didTapAttachmentRow(_ gesture: UITapGestureRecognizer) {
        guard let index = gesture.view?.tag else { return }
        _ = previewAttachment(index: index)
    }

    @discardableResult
    private func previewAttachment(index: Int) -> Bool {
        guard attachmentItems.indices.contains(index),
              presentedViewController == nil else { return false }
        guard attachmentPreviewURL(for: attachmentItems[index]) != nil else {
            showToast(message: NSLocalizedString("attachment.preview_unavailable", comment: ""))
            return false
        }
        let preview = QLPreviewController()
        preview.dataSource = self
        preview.currentPreviewItemIndex = index
        present(preview, animated: BearyMotion.animated(true))
        return true
    }

    /// 附件文件 URL：编辑态原篇附件在日记目录，其余在草稿目录；
    /// 两处都探（编辑态新加的在草稿目录），文件不在回 nil。
    func attachmentPreviewURL(for item: BearyDiaryAttachment) -> URL? {
        let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        var candidates: [URL] = []
        if isEditMode, let entryId = editingEntry?.id, !entryId.isEmpty,
           let url = BearyDiaryAttachmentStore.entryFileURL(for: item, entryId: entryId, accountId: accountId) {
            candidates.append(url)
        }
        if let url = BearyDiaryAttachmentStore.draftFileURL(for: item, accountId: accountId) {
            candidates.append(url)
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// 附件行移除钮：复用图片 10 秒撤销条（不确认、可撤销）。
    /// 缓冲期内文件不删盘；提交时原篇附件仍不删盘——保存成功时由
    /// commitEditAttachments 按终态比对删（保存失败则原样保留）；
    /// 其余项（草稿期／编辑态新加）提交时删草稿目录文件，不留孤儿。
    @objc func removeAttachment(_ sender: UIButton) {
        let index = sender.tag
        guard editDocumentClearIsCurrent, !isPublishOriginMismatch(), !isEditOriginMismatch(),
              !isPublishing, !isClosing, !isDraftExitSaving, !editOriginFrozen,
              attachmentItems.indices.contains(index) else { return }
        commitPendingRemoval()
        let item = attachmentItems.remove(at: index)
        pendingRemovedAttachment = PendingRemovedAttachment(
            item: item, index: index,
            wasOriginal: originalAttachments.contains(where: { $0.id == item.id }),
            wasUnavailableOrdinaryDraftReference: !isEditMode && item.diaryStamp == nil
                && BearyDiaryAttachmentStore.isValidStoredNameShape(item.storedName)
                && attachmentPreviewURL(for: item) == nil,
            owner: BearyBookmarkStore.currentOwner(), document: draftDocumentIdentity.generation,
            accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
        startPendingUndoTimer()
        refreshImageUndoBar()
        refreshAttachmentRow()
        updatePublishState()
        scheduleDraftSave()
    }

    /// 撤销删文件：按原位插回、重新落盘。
    func undoRemovedAttachment() {
        guard let pending = pendingRemovedAttachment, !isPublishing, !isClosing, !isDraftExitSaving else { return }
        guard editDocumentClearIsCurrent else { retireClearedEditDocument(); return }
        guard pending.owner == BearyBookmarkStore.currentOwner(),
              draftDocumentIdentity.matches(pending.document),
              pending.accountId == (composerOriginAccountId ?? BearyDraftStore.currentAccountId),
              !isPublishOriginMismatch(), !isEditOriginMismatch(), !editOriginFrozen else {
            pendingUndoTimer?.invalidate()
            pendingUndoTimer = nil
            pendingRemovedAttachment = nil
            refreshImageUndoBar()
            return
        }
        // An already-unavailable ordinary draft reference can be restored as a
        // reference (not a promise of recovered bytes). Otherwise preserve the
        // existing verified-byte undo rule.
        let canRestore: Bool
        if let url = attachmentPreviewURL(for: pending.item) {
            canRestore = BearyDiaryAttachmentStore.regularFileSize(at: url) == Int64(pending.item.size)
        } else {
            canRestore = pending.wasUnavailableOrdinaryDraftReference
        }
        guard canRestore else {
            pendingUndoTimer?.invalidate()
            pendingUndoTimer = nil
            pendingRemovedAttachment = nil
            refreshImageUndoBar()
            showToast(message: NSLocalizedString("attachment.preview_unavailable", comment: ""))
            return
        }
        pendingUndoTimer?.invalidate()
        pendingUndoTimer = nil
        pendingRemovedAttachment = nil
        attachmentItems.insert(pending.item, at: min(pending.index, attachmentItems.count))
        refreshImageUndoBar()
        refreshAttachmentRow()
        updatePublishState()
        scheduleDraftSave()
    }

    /// 提交删文件缓冲：非原篇附件删草稿文件；原篇附件等保存成功比对删。
    func commitPendingAttachmentRemoval() {
        guard let pending = pendingRemovedAttachment else { return }
        pendingRemovedAttachment = nil
        // Switching documents may commit the old slot but must not use a
        // new owner/account or write beyond the local clear barrier.
        guard !pending.wasOriginal, pending.owner == BearyBookmarkStore.currentOwner() else { return }
        _ = BearyLocalClearDurableState.withLocalMutation(editDocumentClearTicket) {
            guard pending.owner == BearyBookmarkStore.currentOwner() else { return }
            BearyDiaryAttachmentStore.deleteDraftFile(pending.item, accountId: pending.accountId)
        }
    }

    /// 编辑保存成功后提交附件终态（见 BearyDiaryAttachmentStore.commitEditAttachments）：
    /// 新增的从草稿目录搬进日记目录，删掉的连文件一起删，meta.json 按终态重写。
    /// 保存失败不提交——终态未落服务端，本地附件也不动。
    func finishCommittedEditAttachments() {
        let originalIds = Set(originalAttachments.map(\.id))
        BearyDiaryAttachmentStore.deleteDraftFiles(
            attachmentItems.filter { !originalIds.contains($0.id) },
            accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
        originalAttachments = attachmentItems
    }

    func currentVideoPickerPresentation(replacementItem: ObjectIdentifier? = nil,
                                        includeLocalPreviewScope: Bool = false) -> BearyVideoPickerPresentation {
        BearyVideoPickerPresentation(documentGeneration: draftDocumentIdentity.generation,
            ownerAccountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId,
            currentAccountId: currentAccountIdForPublish(), authEpoch: BearyAPI.shared.authEpoch, // local-first: allow local auth epoch getter only, no network
            replacementItem: replacementItem,
            localPreviewScope: includeLocalPreviewScope ? currentPickerPreviewScope() : nil)
    }

    func currentVideoPickScope() -> BearyVideoPickScope {
        currentVideoPickerPresentation(replacementItem: videoItem.map { ObjectIdentifier($0) }).operation(generation: videoPickGeneration)
    }

    func beginVideoPickScope() -> BearyVideoPickScope {
        videoPickGeneration &+= 1
        return currentVideoPickScope()
    }

    func bindVideoPicker(_ controller: UIViewController, replacing item: ComposerVideoItem? = nil) {
        let presentation = currentVideoPickerPresentation(replacementItem: item.map { ObjectIdentifier($0) },
            includeLocalPreviewScope: controller is PHPickerViewController)
        videoPickerBinding.bind(controller: ObjectIdentifier(controller), scope: presentation)
    }

    func consumeVideoPicker(_ controller: UIViewController) -> BearyVideoPickerPresentation? {
        guard editDocumentClearIsCurrent, let presentation = videoPickerBinding.take(controller: ObjectIdentifier(controller)),
              !isPublishing, !isPublishOriginMismatch(),
              currentVideoPickerPresentation(replacementItem: presentation.replacementItem,
                  includeLocalPreviewScope: controller is PHPickerViewController) == presentation,
              presentation.replacementItem == nil || videoItem.map({ ObjectIdentifier($0) }) == presentation.replacementItem else { return nil }
        return presentation
    }

    func cancelVideoPicker(_ controller: UIViewController) {
        // Consume just the controller binding, not the accepted video.
        _ = videoPickerBinding.take(controller: ObjectIdentifier(controller))
    }

    func acceptVideoSelection(from presentation: BearyVideoPickerPresentation) -> BearyVideoPickScope? {
        guard editDocumentClearIsCurrent, !isPublishing, !isClosing, !isDraftExitSaving,
              !isDraftBoxPresenting, !isPublishOriginMismatch(),
              videoItem.map({ ObjectIdentifier($0) }) == presentation.replacementItem else { return nil }
        let current = currentVideoPickerPresentation(replacementItem: presentation.replacementItem,
            includeLocalPreviewScope: presentation.localPreviewScope != nil)
        guard let scope = presentation.acceptVideo(current: current, activeGeneration: &videoPickGeneration) else { return nil }
        pendingVideoPick = scope
        updatePublishState()
        return scope
    }

    // Keep the existing video until its replacement is ready. An old request
    // must never unlock a newer selection or a different document.
    var hasPendingVideoSelection: Bool {
        guard let pendingVideoPick else { return false }
        return pendingVideoPick == currentVideoPickScope()
    }

    // A selection is not a draft attachment until its local pair is installed.
    // Offer an escape if the file provider stalls. Never discard an installed clip
    // or close the editor on behalf of a delayed choice.
    func canLeavePendingVideoSelection() -> Bool {
        guard let scope = pendingVideoPick, scope == currentVideoPickScope() else { return true }
        guard presentedViewController == nil else { return false }
        BearyConfirmSheet.show(from: self, title: "",
            message: NSLocalizedString("composer.video.uploading_block_publish", comment: ""), actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.discard.keep_editing", comment: ""), style: .cancel),
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.cancel_upload", comment: ""), style: .destructive) { [weak self] in
                    guard let self, self.editDocumentClearIsCurrent,
                          self.pendingVideoPick == scope, self.currentVideoPickScope() == scope else { return }
                    self.videoPickGeneration &+= 1
                    self.pendingVideoPick = nil
                    self.updatePublishState()
                },
            ])
        return false
    }

    private func finishVideoSelection(_ scope: BearyVideoPickScope) {
        guard pendingVideoPick == scope else { return }
        pendingVideoPick = nil
        guard videoPickGeneration == scope.generation, editDocumentClearIsCurrent else { return }
        updatePublishState()
    }

    func acceptsVideoPick(_ scope: BearyVideoPickScope) -> Bool {
        editDocumentClearIsCurrent && !isPublishing && !isPublishOriginMismatch() && currentVideoPickScope() == scope
    }

    /// 相册视频单条处理（图片选择器混选分流用；picker 由调用方统一 dismiss，
    /// 本处不再 dismiss）：loadFileRepresentation 取文件（给的是临时文件，
    /// 先拷一份到自有 tmp 再处理，防回调后被清）。
    func handleVideoPickerResult(_ result: PHPickerResult, presentation: BearyVideoPickerPresentation) {
        let provider = result.itemProvider
        guard provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) else {
            showToast(message: NSLocalizedString("composer.video.unsupported_format", comment: ""))
            return
        }
        guard let scope = acceptVideoSelection(from: presentation) else { return }
        provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { [weak self] url, error in
            guard let self = self else { return }
            guard let url = url, error == nil else {
                DispatchQueue.main.async {
                    defer { self.finishVideoSelection(scope) }
                    guard self.acceptsVideoPick(scope) else { return }
                    self.showToast(message: NSLocalizedString("composer.video.read_failed", comment: ""))
                }
                return
            }
            let tmpURL = BearyPaths.temporary
                .appendingPathComponent("beary-video-pick-\(UUID().uuidString).mov")
            do {
                try FileManager.default.copyItem(at: url, to: tmpURL)
            } catch {
                DispatchQueue.main.async {
                    defer { self.finishVideoSelection(scope) }
                    guard self.acceptsVideoPick(scope) else { return }
                    self.showToast(message: NSLocalizedString("composer.video.read_failed", comment: ""))
                }
                return
            }
            DispatchQueue.main.async { self.handleVideoFile(url: tmpURL, scope: scope) }
        }
    }

    /// 本次选视频是否走原图路：设置选原图即走原图（2026-12-11 Li 定
    /// 原图人人可用，吸收 #3231；免费档 60 秒／100MB 门在选视频时
    /// 先查、超限 toast 且不加入，Plus 不限）。
    var wantsOriginalVideo: Bool {
        BearyUploadQuality.current == .original
    }

    /// 接一段视频文件：免费档先在选视频时查时长与大小，超 60 秒或
    /// 100MB 立即 toast 且不加入编辑器（2026-12-18 Li 定；Plus 不限，
    /// 保存／发布时原检查保留兜底存量与恢复项）。通过后原图路先直通、
    /// 不重编码；其余一律压缩到 720p H.264 mp4＋首帧封面（后台做，
    /// 主线程只收结果）；非 HEVC/H.264／无视频轨等失败直接 toast，
    /// 不静默截断或转码。源 tmp 文件处理完即删。
    func handleVideoFile(url: URL, scope: BearyVideoPickScope) {
        let origin = BearyVideoDiary.Origin(clear: editDocumentClearTicket)
        guard url.isFileURL, let file = BearyDraftImageStore.VideoFileFingerprint.read(url) else {
            if acceptsVideoPick(scope) { showToast(message: videoErrorMessage(.readFailed)) }
            finishVideoSelection(scope)
            return
        }
        guard acceptsVideoPick(scope), origin.current(for: scope.ownerAccountId), origin.epoch == scope.authEpoch else {
            file.discardIfCurrent(at: url)
            finishVideoSelection(scope)
            return
        }
        BearyVideoDiary.duration(of: url) { [weak self] result in
            var handedOff = false
            defer { if !handedOff { self?.finishVideoSelection(scope) } }
            guard let self = self, self.acceptsVideoPick(scope), origin.current(for: scope.ownerAccountId) else {
                file.discardIfCurrent(at: url)
                return
            }
            switch result {
            case .failure(let error):
                file.discardIfCurrent(at: url)
                self.showToast(message: self.videoErrorMessage(error))
            case .success(let duration):
                guard duration.isFinite, duration > 0, file == BearyDraftImageStore.VideoFileFingerprint.read(url) else {
                    file.discardIfCurrent(at: url)
                    self.showToast(message: self.videoErrorMessage(.readFailed))
                    return
                }
                if case let .overLimit(overDuration, overSize) = BearyPlusGateLogic.videoAdmission(
                    seconds: duration, bytes: file.bytes,
                    plus: BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)) {
                    file.discardIfCurrent(at: url)
                    let messageKey = overDuration && overSize
                        ? "composer.video.over_free_limit_both"
                        : (overDuration ? "composer.video.over_free_limit_duration" : "composer.video.over_free_limit")
                    self.showToast(message: NSLocalizedString(messageKey, comment: ""))
                    return
                }
                handedOff = true
                self.proceedPickedVideo(url: url, scope: scope, source: .init(file: file, seconds: duration), origin: origin)
            }
        }
    }

    /// 选时免费档检查通过（或 Plus 不限）后，按原图／压缩设置继续接视频。
    private func proceedPickedVideo(url: URL, scope: BearyVideoPickScope, source: BearyVideoDiary.Measurement, origin: BearyVideoDiary.Origin) {
        guard acceptsVideoPick(scope) else {
            source.file.discardIfCurrent(at: url)
            finishVideoSelection(scope)
            return
        }
        guard wantsOriginalVideo else {
            compressPickedVideo(url: url, scope: scope, source: source, origin: origin)
            return
        }
        BearyVideoDiary.prepareOriginal(sourceURL: url) { [weak self] result in
            var handedOff = false
            defer { if !handedOff { self?.finishVideoSelection(scope) } }
            guard let self = self, self.acceptsVideoPick(scope), origin.current(for: scope.ownerAccountId) else {
                if case .success(let original) = result {
                    original.pickerStamp?.discardIfCurrent(at: original.fileURL)
                }
                source.file.discardIfCurrent(at: url)
                return
            }
            switch result {
            case .failure(let error):
                switch error {
                case .prepareFailed, .posterFailed:
                    // 原图档直通失败：提示重选，绝不回落 720p 压缩
                    // （原画质定版）；压缩只在用户主动选省空间档时走。
                    source.file.discardIfCurrent(at: url)
                    self.showToast(message: NSLocalizedString("composer.video.original_failed", comment: ""))
                default:
                    source.file.discardIfCurrent(at: url)
                    self.showToast(message: self.videoErrorMessage(error))
                }
            case .success(let original):
                guard BearyDraftImageStore.VideoFileFingerprint.read(url) == source.file else {
                    original.pickerStamp?.discardIfCurrent(at: original.fileURL)
                    source.file.discardIfCurrent(at: url)
                    self.showToast(message: self.videoErrorMessage(.readFailed))
                    return
                }
                handedOff = true
                self.finishPickedOriginalVideo(original: original, sourceURL: url, scope: scope, source: source, origin: origin)
            }
        }
    }

    /// 压缩路（原 handleVideoFile 本体）：压缩到 720p H.264 mp4＋首帧封面；
    /// 源 tmp 文件处理完即删。
    func compressPickedVideo(url: URL, scope: BearyVideoPickScope, source: BearyVideoDiary.Measurement, origin: BearyVideoDiary.Origin) {
        BearyVideoDiary.compressVideo(sourceURL: url) { [weak self] result in
            var handedOff = false
            defer { if !handedOff { self?.finishVideoSelection(scope) } }
            guard let self = self, self.acceptsVideoPick(scope), origin.current(for: scope.ownerAccountId) else {
                if case .success(let compressed) = result {
                    compressed.discardTemporaryFile()
                }
                source.file.discardIfCurrent(at: url)
                return
            }
            defer { source.file.discardIfCurrent(at: url) }
            switch result {
            case .failure(let error):
                self.showToast(message: self.videoErrorMessage(error))
            case .success(let compressed):
                guard BearyDraftImageStore.VideoFileFingerprint.read(url) == source.file else {
                    compressed.discardTemporaryFile()
                    self.showToast(message: self.videoErrorMessage(.readFailed))
                    return
                }
                handedOff = true
                self.finishPickedVideo(compressed: compressed, scope: scope, from: .picked(source, origin))
            }
        }
    }

    /// Check the final output before retiring an existing item. A remux may
    /// be larger than the source that passed the picker.
    private func admitsPickedVideo(_ ticket: BearyDraftImageStore.VideoPairTicket?,
                                   origin: BearyVideoDiary.Origin, source: BearyVideoDiary.Measurement?) -> Bool {
        guard let ticket, let seconds = ticket.measuredSeconds else { return false }
        return origin.allows(.init(file: ticket.video, seconds: seconds), source: source)
    }

    /// 压缩产物落盘（草稿图片目录，整文件拷、不读进内存）后建
    /// 视频项。落盘与封面解码走后台（专家07 M-07-02：此前主线程
    /// Data(contentsOf:) 读整段 mp4 再原子写，插入大视频卡 UI）；
    /// 回主线程凭选视频代次认领，过期结果删文件丢弃。
    func finishPickedVideo(compressed: BearyCompressedVideo, scope: BearyVideoPickScope,
                           from request: BearyVideoDiary.CompressionSource) {
        let expectedItem = scope.expectedVideoItem
        let accountId = scope.ownerAccountId
        let generation = scope.generation
        let clearTicket = editDocumentClearTicket
        let source: BearyVideoDiary.Measurement?
        let compression: BearyVideoDiary.CompressionInput?
        let origin: BearyVideoDiary.Origin
        switch request {
        case .picked(let measured, let captured):
            source = measured
            compression = nil
            origin = captured
        case .existing(let input):
            source = nil
            compression = input
            origin = input.origin
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let saved = BearyVideoDiary.savePreparedPick(url: compressed.fileURL, posterData: compressed.posterData,
                ext: "mp4", scope: scope, clearTicket: clearTicket, origin: origin, source: source,
                compression: compression, expectedOutput: compressed.stamp)
            compressed.discardTemporaryFile()
            let posterImage = saved.flatMap { _ in Self.decodedPosterImage(compressed.posterData) }
            DispatchQueue.main.async { [weak self] in
                defer { self?.finishVideoSelection(scope) }
                var installed = false
                defer {
                    if !installed, let saved {
                        _ = BearyLocalClearDurableState.withLocalMutation(origin.clear) {
                            saved.ticket.video.discardIfCurrent(at: saved.ticket.videoURL)
                            saved.ticket.poster.discardIfCurrent(at: saved.ticket.posterURL)
                        }
                    }
                }
                guard let self, self.acceptsVideoPick(scope) else { return }
                guard let saved, let posterImage else {
                    self.showToast(message: NSLocalizedString("composer.video.save_failed", comment: ""))
                    return
                }
                let item = self.createVideoItem(
                    duration: saved.ticket.duration, width: compressed.width, height: compressed.height,
                    posterImage: posterImage, localFile: saved.videoFile, posterFile: saved.posterFile,
                    serverKey: nil, posterKey: nil, uploading: true, failed: false)
                // Building the new view can take time. Validate both pairs
                // immediately before touching the old item or its upload.
                guard self.acceptsVideoPick(scope), BearyVideoReplacementGate.canInstall(
                    expectedGeneration: generation, currentGeneration: self.videoPickGeneration,
                    expectedItem: expectedItem, currentItem: self.videoItem.map { ObjectIdentifier($0) },
                    hasDurableVideo: saved.ticket.isCurrent(), hasPoster: true),
                      compression.map({ self.acceptsCompression($0) }) != false,
                      origin.current(for: accountId), self.admitsPickedVideo(saved.ticket, origin: origin, source: source) else {
                    self.showToast(message: NSLocalizedString("composer.video.save_failed", comment: ""))
                    return
                }
                installed = true
                if let old = self.videoItem {
                    self.cancelVideoUpload(for: old, abortServerSession: true)
                }
                // Keep the previous checkpoint files until a durable snapshot
                // replaces their references; the draft sweeper owns cleanup.
                item.validationTicket = saved.ticket
                item.draftMediaLease = saved.lease
                self.setVideoItem(item)
                self.markVideoUploaded(item)
                self.scheduleDraftSave()
                self.updatePublishState()
            }
        }
    }

    /// 封面解码（后台调用）：preparingThumbnail 同步解码并缩到
    /// 行内显示尺寸两倍（84pt×3 再留裁切余量），回主线程只贴图不再解码。
    private static func decodedPosterImage(_ posterData: Data) -> UIImage? {
        guard let image = UIImage(data: posterData) else { return nil }
        return image.preparingThumbnail(of: CGSize(width: 504, height: 504)) ?? image
    }

    /// 原图产物落盘（草稿图片目录，整文件拷、不读进内存）后建
    /// 视频项、闲置待保存／发布。落盘与封面解码走后台（同
    /// finishPickedVideo）；直通 tmp 文件与源 tmp 文件处理完即删，
    /// 回主线程凭代次认领，过期结果删文件丢弃。
    func finishPickedOriginalVideo(original: BearyOriginalVideo, sourceURL: URL, scope: BearyVideoPickScope, source: BearyVideoDiary.Measurement, origin: BearyVideoDiary.Origin) {
        let accountId = scope.ownerAccountId
        let clearTicket = editDocumentClearTicket
        guard let output = original.pickerStamp else {
            source.file.discardIfCurrent(at: sourceURL)
            showToast(message: videoErrorMessage(.readFailed))
            finishVideoSelection(scope)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let saved = BearyVideoDiary.savePreparedPick(url: original.fileURL, posterData: original.posterData,
                ext: original.fileExtension, scope: scope, clearTicket: clearTicket, origin: origin,
                source: source, expectedOutput: output)
            output.discardIfCurrent(at: original.fileURL)
            source.file.discardIfCurrent(at: sourceURL)
            let posterImage = saved.flatMap { _ in Self.decodedPosterImage(original.posterData) }
            DispatchQueue.main.async { [weak self] in
                defer { self?.finishVideoSelection(scope) }
                var installed = false
                defer {
                    if !installed, let saved {
                        _ = BearyLocalClearDurableState.withLocalMutation(origin.clear) {
                            saved.ticket.video.discardIfCurrent(at: saved.ticket.videoURL)
                            saved.ticket.poster.discardIfCurrent(at: saved.ticket.posterURL)
                        }
                    }
                }
                guard let self, self.acceptsVideoPick(scope) else { return }
                guard let saved, let posterImage else {
                    self.showToast(message: NSLocalizedString("composer.video.save_failed", comment: ""))
                    return
                }
                let item = self.createVideoItem(
                    duration: saved.ticket.duration, width: original.width, height: original.height,
                    posterImage: posterImage, localFile: saved.videoFile, posterFile: saved.posterFile,
                    serverKey: nil, posterKey: nil, uploading: true, failed: false,
                    isOriginal: true, fileSize: original.fileSize, mimeType: original.mimeType)
                guard self.acceptsVideoPick(scope), saved.ticket.isCurrent(), origin.current(for: accountId),
                      self.admitsPickedVideo(saved.ticket, origin: origin, source: source) else {
                    self.showToast(message: NSLocalizedString("composer.video.save_failed", comment: ""))
                    return
                }
                installed = true
                if let old = self.videoItem {
                    self.cancelVideoUpload(for: old, abortServerSession: true)
                }
                item.validationTicket = saved.ticket
                item.draftMediaLease = saved.lease
                self.setVideoItem(item)
                self.markVideoUploaded(item)
                self.scheduleDraftSave()
                self.updatePublishState()
            }
        }
    }

    /// 视频错误 → toast 文案（key 见 composer.video.*，agent 拟、非 Li 定版）。
    func videoErrorMessage(_ error: BearyVideoDiaryError) -> String {
        switch error {
        case .tooLong:
            return NSLocalizedString("composer.video.too_long", comment: "")
        case .unsupportedFormat:
            return NSLocalizedString("composer.video.unsupported_format", comment: "")
        case .noVideoTrack:
            return NSLocalizedString("composer.video.no_video_track", comment: "")
        case .compressFailed:
            return NSLocalizedString("composer.video.compress_failed", comment: "")
        case .posterFailed:
            return NSLocalizedString("composer.video.poster_failed", comment: "")
        case .readFailed:
            return NSLocalizedString("composer.video.read_failed", comment: "")
        case .saveFailed:
            return NSLocalizedString("composer.video.save_failed", comment: "")
        case .prepareFailed:
            return NSLocalizedString("composer.video.original_failed", comment: "")
        }
    }

    /// 建视频项并把行视图装进 videoRowView（封面 96×54＋时长／状态两行
    /// 文案＋转圈＋重试／移除；封面为竖视频时 scaleAspectFill 裁切显示）。
    func createVideoItem(duration: Int, width: Int, height: Int, posterImage: UIImage?, localFile: String?, posterFile: String?, serverKey: String?, posterKey: String?, uploading: Bool, failed: Bool, isOriginal: Bool = false, uploadId: String? = nil, nextPartIndex: Int = 0, partSize: Int = 0, totalParts: Int = 0, partEtags: [Int: String] = [:], fileSize: Int = 0, mimeType: String? = nil) -> ComposerVideoItem {
        let posterView = UIImageView()
        posterView.translatesAutoresizingMaskIntoConstraints = false
        posterView.contentMode = .scaleAspectFill
        posterView.clipsToBounds = true
        posterView.layer.cornerRadius = BearyCorners.single
        posterView.backgroundColor = BearyColors.surface2
        posterView.image = posterImage
        posterView.isAccessibilityElement = false
        posterView.isUserInteractionEnabled = true
        // 点海报播放（系统播放器）：整面透明播放钮，移除钮压在其上。
        let playButton = UIButton(type: .custom)
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.accessibilityLabel = NSLocalizedString("video_diary.play", comment: "")
        playButton.addTarget(self, action: #selector(didTapVideoPoster), for: .touchUpInside)
        posterView.addSubview(playButton)
        NSLayoutConstraint.activate([
            playButton.topAnchor.constraint(equalTo: posterView.topAnchor),
            playButton.bottomAnchor.constraint(equalTo: posterView.bottomAnchor),
            playButton.leadingAnchor.constraint(equalTo: posterView.leadingAnchor),
            playButton.trailingAnchor.constraint(equalTo: posterView.trailingAnchor),
        ])
        // 跟图片条同款：84×84 海报缩略图＋居中播放标＋右下时长
        // 角标，不露文件名（时长/播放标/移除钮都压在海报上）。
        let playBadge = UIView()
        playBadge.translatesAutoresizingMaskIntoConstraints = false
        playBadge.backgroundColor = UIColor(white: 0, alpha: 0.55)
        playBadge.layer.cornerRadius = BearyCorners.groupedCard
        playBadge.clipsToBounds = true
        playBadge.isUserInteractionEnabled = false
        let playIcon = UIImageView(image: UIImage(named: "icon_play"))
        playIcon.translatesAutoresizingMaskIntoConstraints = false
        playIcon.tintColor = .white
        playIcon.contentMode = .scaleAspectFit
        playBadge.addSubview(playIcon)
        let durationLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: .white, alignment: .natural, lineBreakMode: .byTruncatingTail)
        durationLabel.textAlignment = .center
        // 时长角标与播放器同形：badge 容器＋药丸圆角＋xs/sm 内边距（UI133 N15）。
        let durationBadge = UIView()
        durationBadge.translatesAutoresizingMaskIntoConstraints = false
        durationBadge.backgroundColor = UIColor(white: 0, alpha: 0.55)
        durationBadge.layer.cornerRadius = 12 // beary-lint: allow（高 24 药丸半高）
        durationBadge.clipsToBounds = true
        durationBadge.isUserInteractionEnabled = false
        durationBadge.addSubview(durationLabel)
        NSLayoutConstraint.activate([
            durationLabel.topAnchor.constraint(equalTo: durationBadge.topAnchor, constant: BearySpace.xs),
            durationLabel.bottomAnchor.constraint(equalTo: durationBadge.bottomAnchor, constant: -BearySpace.xs),
            durationLabel.leadingAnchor.constraint(equalTo: durationBadge.leadingAnchor, constant: BearySpace.sm),
            durationLabel.trailingAnchor.constraint(equalTo: durationBadge.trailingAnchor, constant: -BearySpace.sm),
        ])
        durationLabel.text = BearyVideoDiary.formattedDuration(TimeInterval(duration))
        durationLabel.isAccessibilityElement = false
        let statusLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, alignment: .natural, lineBreakMode: .byTruncatingTail)
        statusLabel.isHidden = true
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        let retryButton = BearyButton.retryInline(title: NSLocalizedString("composer.video.retry", comment: ""),
                                                  font: BearyDynamicType.secondaryFont(),
                                                  color: BearyColors.ink,
                                                  alignment: .center)
        retryButton.accessibilityLabel = NSLocalizedString("composer.video.retry", comment: "")
        retryButton.addTarget(self, action: #selector(didTapVideoRetry), for: .touchUpInside)
        retryButton.bearyAddPressFeedback()
        retryButton.isHidden = true
        // 移除钮跟图片条同款：右上 × 圆（44 热区全收进海报内）。
        let removeButton = BearyHit44Button(type: .system)
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        removeButton.accessibilityLabel = NSLocalizedString("composer.video.remove", comment: "")
        let removeCircle = UIView()
        removeCircle.translatesAutoresizingMaskIntoConstraints = false
        removeCircle.backgroundColor = BearyColors.imageScrim
        removeCircle.layer.cornerRadius = 11 // beary-lint: allow
        removeCircle.layer.masksToBounds = true
        removeCircle.isUserInteractionEnabled = false
        let removeIcon = UIImageView(image: BearyIconImages.image(named: "icon_close", pointSize: 12))
        removeIcon.translatesAutoresizingMaskIntoConstraints = false
        removeIcon.tintColor = UIColor.white
        removeIcon.contentMode = .scaleAspectFit
        removeCircle.addSubview(removeIcon)
        removeButton.addSubview(removeCircle)
        NSLayoutConstraint.activate([
            removeCircle.topAnchor.constraint(equalTo: removeButton.topAnchor, constant: 4),
            removeCircle.trailingAnchor.constraint(equalTo: removeButton.trailingAnchor, constant: -4),
            removeCircle.widthAnchor.constraint(equalToConstant: 22),
            removeCircle.heightAnchor.constraint(equalToConstant: 22),
            removeIcon.centerXAnchor.constraint(equalTo: removeCircle.centerXAnchor),
            removeIcon.centerYAnchor.constraint(equalTo: removeCircle.centerYAnchor),
            removeIcon.widthAnchor.constraint(equalToConstant: 12),
            removeIcon.heightAnchor.constraint(equalToConstant: 12),
        ])
        removeButton.addTarget(self, action: #selector(didTapVideoRemove), for: .touchUpInside)
        removeButton.bearyAddPressFeedback()
        posterView.addSubview(playBadge)
        posterView.addSubview(durationBadge)
        posterView.addSubview(removeButton)
        NSLayoutConstraint.activate([
            playBadge.centerXAnchor.constraint(equalTo: posterView.centerXAnchor),
            playBadge.centerYAnchor.constraint(equalTo: posterView.centerYAnchor),
            playBadge.widthAnchor.constraint(equalToConstant: 32),
            playBadge.heightAnchor.constraint(equalToConstant: 32),
            playIcon.centerXAnchor.constraint(equalTo: playBadge.centerXAnchor),
            playIcon.centerYAnchor.constraint(equalTo: playBadge.centerYAnchor),
            playIcon.widthAnchor.constraint(equalToConstant: 16),
            playIcon.heightAnchor.constraint(equalToConstant: 16),
            durationBadge.trailingAnchor.constraint(equalTo: posterView.trailingAnchor, constant: -BearySpace.xs),
            durationBadge.bottomAnchor.constraint(equalTo: posterView.bottomAnchor, constant: -BearySpace.xs),
            durationBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
            durationBadge.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
            removeButton.topAnchor.constraint(equalTo: posterView.topAnchor),
            removeButton.trailingAnchor.constraint(equalTo: posterView.trailingAnchor),
            removeButton.widthAnchor.constraint(equalToConstant: 44),
            removeButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        // 行内只剩状态文案（上传中/失败），时长已进海报角标。
        let textStack = UIStackView(arrangedSubviews: [statusLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = BearySpace.xs
        textStack.alignment = .leading
        // 同录音行口径：文案栈唯一弹性项，封面/转圈/重试/移除
        // required 抗拉/抗压，不被 stack .fill 拉伸飘远。
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [posterView, spinner, retryButton] as [UIView] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let item = ComposerVideoItem(
            duration: duration, width: width, height: height,
            localFile: localFile, posterFile: posterFile,
            serverKey: serverKey, posterKey: posterKey,
            uploading: uploading, failed: failed,
            posterView: posterView, durationLabel: durationLabel, statusLabel: statusLabel,
            spinner: spinner, retryButton: retryButton, removeButton: removeButton,
            textStack: textStack)
        item.isOriginal = isOriginal
        item.uploadId = uploadId
        item.nextPartIndex = nextPartIndex
        item.partSize = partSize
        item.totalParts = totalParts
        item.partEtags = partEtags
        item.fileSize = fileSize
        item.mimeType = mimeType
        NSLayoutConstraint.activate([
            // 与图片条单项同尺寸 84×84。
            posterView.widthAnchor.constraint(equalToConstant: 84),
            posterView.heightAnchor.constraint(equalToConstant: 84),
        ])
        return item
    }

    /// 换视频项：旧行视图撤下、新行视图装进 videoRowView；nil 即整行隐藏。
    func setVideoItem(_ item: ComposerVideoItem?) {
        invalidateVideoPreview()
        for view in videoRowView.arrangedSubviews {
            videoRowView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        videoItem = item
        editorEditVersion += 1
        if let item = item {
            videoRowView.addArrangedSubview(item.posterView)
            videoRowView.addArrangedSubview(item.textStack)
            videoRowView.addArrangedSubview(item.spinner)
            videoRowView.addArrangedSubview(item.retryButton)
            // 移除钮在海报右上（图片条同款），不单独进行。
            if item.uploading {
                markVideoUploading(item)
            } else if item.failed {
                markVideoFailed(item)
            } else {
                markVideoUploaded(item)
            }
        }
        refreshVideoRowVisibility()
    }

    /// Preview is read-only. Do not turn a saved content hash into a draft
    /// filename or restart media transfer just to play an unchanged video.
    @objc func didTapVideoPoster() {
        guard let item = videoItem, presentedViewController == nil,
              viewIfLoaded?.window != nil, !videoPreviewPending,
              !videoPreviewOwnerIsClosing(), !isPublishing, !isDraftExitSaving,
              !isPublishOriginMismatch(),
              let accountId = composerOriginAccountId,
              accountId == currentAccountIdForPublish(),
              videoPreviewOriginClearEpoch == BearyCloudKitCheckpointStore.currentClearEpoch else { return }
        invalidateVideoPreview()
        let scope = currentVideoPickScope()
        let generation = videoPreviewGeneration
        let sessionGeneration = SessionManager.shared.currentSessionGeneration
        let purge = BearyEntrySync.shared.purgeGeneration(forAccountId: accountId)
        let localFile = item.localFile
        let videoKey = item.serverKey
        let original = editingEntry
        // The unchanged saved-media fallback deliberately does not expand
        // the existing authenticated editing paths for locked/vault entries.
        let needsSavedMedia = localFile == nil
        guard !needsSavedMedia || (!SessionManager.shared.authUnknown
              && videoPreviewOriginSession == sessionGeneration
              && videoPreviewOriginAuthEpoch == SessionManager.shared.currentAuthEpoch) else {
            showVideoPreviewUnavailable()
            return
        }
        videoPreviewUsesSavedMedia = needsSavedMedia
        let publication = BearyPeoplePublicationFence.shared.current()
        let trashSequence = BearyTrashSyncStore.currentWriteSequence()
        let tombstoneRevision = BearyTombstoneStore.currentPeopleExposureRevision()
        videoPreviewPending = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let url: URL?
            if let localFile {
                // Keep the existing draft/selected-media path first. A
                // missing draft file must not play a previously replaced key.
                url = BearyDraftImageStore.diaryVideoFileURL(for: localFile, accountId: accountId)
            } else if let original, let id = original.id?.nonBlank,
                      original.isContentExposable,
                      let videoKey = videoKey?.nonBlank, original.videoKey == videoKey,
                      let publication,
                      let rows = BearyEntrySyncStore.strictReceiptEntries(accountId: accountId, matching: [id]),
                      rows.count == 1, let stored = rows.first,
                      stored.isContentExposable, stored.videoKey == videoKey,
                      stored.isDeviceOnly == original.isDeviceOnly,
                      let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                          expectedSequence: trashSequence, expectedPublication: publication),
                      !trash.contains(id),
                      let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
                      !blocked.contains(id),
                      BearyPeoplePublicationFence.shared.current() == publication,
                      BearyTombstoneStore.currentPeopleExposureRevision() == tombstoneRevision {
                url = bearyLocalVideoURL(videoKey: videoKey, accountId: accountId)
            } else {
                url = nil
            }
            let fingerprint = url.flatMap { BearyDraftImageStore.VideoFileFingerprint.read($0) }
            let validHash: Bool
            if needsSavedMedia, let videoKey, BearyCloudKitSync.isContentHash(videoKey), let url {
                validHash = BearyCloudKitSync.verifyMediaFile(at: url, expectedHash: videoKey)
            } else {
                validHash = true
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.videoPreviewGeneration == generation else { return }
                self.videoPreviewPending = false
                guard self.acceptsVideoPick(scope), self.videoItem === item,
                      item.localFile == localFile, item.serverKey == videoKey,
                      self.editingEntry?.id == original?.id,
                      self.editingEntry?.videoKey == original?.videoKey,
                      !needsSavedMedia || !SessionManager.shared.authUnknown,
                      sessionGeneration == SessionManager.shared.currentSessionGeneration,
                      self.videoPreviewOriginClearEpoch == BearyCloudKitCheckpointStore.currentClearEpoch,
                      purge == BearyEntrySync.shared.purgeGeneration(forAccountId: accountId),
                      UIApplication.shared.applicationState == .active,
                      self.viewIfLoaded?.window != nil, !self.videoPreviewOwnerIsClosing(),
                      !self.isDraftExitSaving, self.presentedViewController == nil else { return }
                if needsSavedMedia {
                    guard self.editingEntry?.isContentExposable == true,
                          self.editingEntry?.isDeviceOnly == original?.isDeviceOnly,
                          let publication,
                          BearyPeoplePublicationFence.shared.current() == publication,
                          BearyTrashSyncStore.currentWriteSequence() == trashSequence,
                          BearyTombstoneStore.currentPeopleExposureRevision() == tombstoneRevision else {
                        self.showVideoPreviewUnavailable()
                        return
                    }
                }
                guard let url, url.isFileURL, let fingerprint, validHash,
                      BearyDraftImageStore.VideoFileFingerprint.read(url) == fingerprint else {
                    self.showVideoPreviewUnavailable()
                    return
                }
                // Reuse the shared format sniffing and MIME override without
                // ever making a hard link/copy of a user's recording in tmp.
                let asset = BearyVideoPlayerView.playableAsset(for: url, allowTemporaryLink: false)
                guard asset.url == url,
                      BearyDraftImageStore.VideoFileFingerprint.read(asset.url) == fingerprint else {
                    self.showVideoPreviewUnavailable()
                    return
                }
                let playerItem = AVPlayerItem(asset: asset) // local-first: allow current verified file URL only, no remote link
                let player = AVPlayer(playerItem: playerItem)
                let playerVC = AVPlayerViewController() // local-first: allow verified local file playback only
                playerVC.player = player
                if needsSavedMedia {
                    playerVC.allowsPictureInPicturePlayback = false
                    player.allowsExternalPlayback = false
                }
                self.videoPreviewPlayer = playerVC
                self.videoPreviewStatusObservation = playerItem.observe(\.status, options: [.initial, .new]) { [weak self, weak playerVC] observed, _ in
                    guard observed.status == .failed else { return }
                    DispatchQueue.main.async {
                        guard let self = self, self.videoPreviewGeneration == generation,
                              self.videoPreviewPlayer === playerVC else { return }
                        self.invalidateVideoPreview()
                        self.showVideoPreviewUnavailable()
                    }
                }
                self.present(playerVC, animated: BearyMotion.animated(true)) { [weak self, weak playerVC] in
                    guard let self = self, self.videoPreviewGeneration == generation,
                          self.videoPreviewPlayer === playerVC,
                          self.acceptsVideoPick(scope), !self.videoPreviewOwnerIsClosing(),
                          !self.isDraftExitSaving, playerVC?.presentingViewController != nil,
                          playerVC?.isBeingDismissed == false,
                          !needsSavedMedia || (UIApplication.shared.applicationState == .active
                            && !SessionManager.shared.authUnknown),
                          sessionGeneration == SessionManager.shared.currentSessionGeneration,
                          self.videoPreviewOriginClearEpoch == BearyCloudKitCheckpointStore.currentClearEpoch,
                          purge == BearyEntrySync.shared.purgeGeneration(forAccountId: accountId),
                          !needsSavedMedia || (BearyPeoplePublicationFence.shared.current() == publication
                            && BearyTrashSyncStore.currentWriteSequence() == trashSequence
                            && BearyTombstoneStore.currentPeopleExposureRevision() == tombstoneRevision) else {
                        if self?.videoPreviewGeneration == generation { self?.invalidateVideoPreview() }
                        return
                    }
                    player.play()
                }
            }
        }
    }

    private func showVideoPreviewUnavailable() {
        showToast(message: NSLocalizedString("composer.video.preview_unavailable", comment: ""))
    }

    /// A composer embedded in the split pane or navigation stack can be
    /// removed by its ancestor; don't mistake the player's own presentation
    /// for the composer closing.
    func videoPreviewOwnerIsClosing() -> Bool {
        if isClosing { return true }
        var current: UIViewController? = self
        var seen = Set<ObjectIdentifier>()
        while let controller = current, seen.insert(ObjectIdentifier(controller)).inserted {
            if controller.isBeingDismissed || controller.isMovingFromParent
                || controller.navigationController?.isBeingDismissed == true { return true }
            current = controller.parent ?? controller.presentingViewController
        }
        return false
    }

    @objc func invalidateSavedVideoPreview() {
        if videoPreviewUsesSavedMedia { invalidateVideoPreview() }
    }

    @objc func invalidateVideoPreview() {
        videoPreviewUsesSavedMedia = false
        videoPreviewGeneration &+= 1
        videoPreviewPending = false
        videoPreviewStatusObservation?.invalidate()
        videoPreviewStatusObservation = nil
        let controller = videoPreviewPlayer
        videoPreviewPlayer = nil
        controller?.player?.pause()
        controller?.player = nil
        if controller?.presentingViewController != nil { controller?.dismiss(animated: false) }
    }

    /// 删视频：取消在途上传、删本地 mp4 与封面、行撤下、重存草稿。
    /// 服务端孤 key 残留与图片同款已知可接受项，不调服务端删。
    func removeVideoItem() {
        videoPickGeneration += 1
        guard let item = videoItem else { return }
        // 编辑态移除即记下（setupEditContent 二次回填不再加回原视频）。
        if isEditMode {
            editVideoRemoved = true
        }
        cancelVideoUpload(for: item, abortServerSession: true)
        // The last durable draft/checkpoint may still reference these bytes.
        // Leave cleanup to the reference-aware draft sweeper.
        setVideoItem(nil)
        scheduleDraftSave()
        updatePublishState()
    }

    @objc func didTapVideoRemove() {
        removeVideoItem()
    }

    /// A failed row retains its references. Retry uses the same validation
    /// as publish; if bytes are missing, let the user choose a replacement
    /// without deleting the current item on cancel or failed preparation.
    @objc func didTapVideoRetry() {
        guard let item = videoItem, !isPublishing, !isPublishOriginMismatch(),
              presentedViewController == nil else { return }
        let scope = currentVideoPickScope()
        let draftVideo = makeDraftVideoSnapshot()
        let accountId = scope.ownerAccountId
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let checked = BearyDraftImageStore.validatedVideoIntent(draftVideo, accountId: accountId)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.acceptsVideoPick(scope),
                      self.videoItem === item, self.presentedViewController == nil else { return }
                item.validationTicket = checked.ticket
                if self.currentVideoIntent() != .unresolved {
                    self.markVideoUploaded(item)
                    self.updatePublishState()
                    return
                }
                self.markVideoFailed(item)
                var config = PHPickerConfiguration()
                config.filter = .videos
                config.selectionLimit = 1
                // 原图口径：钉住原始表示，系统自动模式可能转码。
                config.preferredAssetRepresentationMode = .current
                let picker = PHPickerViewController(configuration: config)
                picker.delegate = self
                self.bindVideoPicker(picker, replacing: item)
                self.present(picker, animated: BearyMotion.animated(true))
            }
        }
    }

    func currentVideoIntent() -> BearyDraftVideoRecovery.Intent {
        guard videoItem != nil else { return .none }
        return BearyDraftImageStore.ticketVideoIntent(makeDraftVideoSnapshot(),
            accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId,
            ticket: videoItem?.validationTicket)
    }

    /// 取消在途视频上传：cancel 任务＋代次 +1（迟到回包由代次守卫丢弃）
    /// ＋清任务句柄与发起账号（与 cancelUpload 同款口径）。
    /// abortServerSession 为旧分片会话兼容参数（片5 服务器分片路
    /// 已删，旧会话由服务端过期清理），现仅作忽略。
    func cancelVideoUpload(for item: ComposerVideoItem, abortServerSession: Bool = false) {
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        item.uploadTask?.cancel()
        item.uploadTask = nil
        item.uploadGeneration += 1
        item.uploadAccountId = nil
        _ = abortServerSession
    }

    func markVideoUploading(_ item: ComposerVideoItem) {
        item.uploading = true
        item.failed = false
        item.statusLabel.text = NSLocalizedString("composer.video.uploading", comment: "")
        BearyMotion.setHidden(false, on: item.statusLabel)
        item.spinner.startAnimating()
        BearyMotion.setHidden(true, on: item.retryButton)
    }

    func markVideoUploaded(_ item: ComposerVideoItem) {
        item.uploading = false
        item.failed = false
        item.statusLabel.text = nil
        BearyMotion.setHidden(true, on: item.statusLabel)
        item.spinner.stopAnimating()
        BearyMotion.setHidden(true, on: item.retryButton)
    }

    func markVideoFailed(_ item: ComposerVideoItem) {
        item.uploading = false
        item.failed = true
        item.statusLabel.text = NSLocalizedString("composer.video.upload_failed", comment: "")
        BearyMotion.setHidden(false, on: item.statusLabel)
        item.spinner.stopAnimating()
        BearyMotion.setHidden(false, on: item.retryButton)
    }

    /// 发布门：视频上传中时拦截不发（只剩编辑态预上传会进此态；
    /// 新建态视频闲置待发布、uploading=false 不误拦，发布时由
    /// 发布中心上传；图片上传中仍可发、由发布中心后台续传）。
    func hasVideoUploading() -> Bool {
        return hasPendingVideoSelection || videoItem?.uploading == true
    }

    /// 已上传完的视频载荷（供新建快照／编辑 PUT）；新建态未预传
    /// （无 serverKey）、上传中／失败／无视频时为 nil——新建发布
    /// 不靠本值判有无视频，快照另带本地文件与时长，发布中心
    /// 据此上传；编辑 PUT 仍靠本值（发布门已先拦上传中／失败）。
    func uploadedVideo() -> EntryVideo? {
        guard let item = videoItem, item.checkpointDurationKnown, !item.failed, !item.uploading,
              let key = item.serverKey?.nonBlank, let posterKey = item.posterKey?.nonBlank else { return nil }
        return EntryVideo(key: key, posterKey: posterKey, duration: item.duration)
    }

    /// 草稿视频恢复：有 serverKey 即已传；新建态有 localFile 无
    /// serverKey 即闲置待发布（不续传、不标失败，旧预上传失败态
    /// 不带回来，发布时由发布中心上传）；编辑态有 localFile 即
    /// 待传（恢复后自动续传）；本地文件不在时按失败态留行，
    /// 点重试可重选，不静默丢视频。isEditMode 由 editingEntry
    /// 在 init 时定（见 BearyComposerViewController.init(entry:)），
    /// 草稿/编辑检查点恢复共用：已上传项凭 poster_key 补封面；
    /// 待传项缺视频或封面时保留引用及失败态，不隐式删除原始字节。
    func restoreVideoItem(from draftVideo: BearyDraftVideoItem, accountId: Int?) {
        // 旧项先取消在途上传（其回包由 videoItem 身份守卫丢弃，不回写新项）。
        // 旧会话只在与新草稿不是同一个上传时 abort——同 uploadId 时新项
        // 还要凭它续传，abort 会把续传路断掉。
        if let old = videoItem {
            cancelVideoUpload(for: old, abortServerSession: old.uploadId != draftVideo.uploadId)
        }
        let lease = BearyDraftImageStore.mediaLeases.acquire(
            Set([draftVideo.localFile, draftVideo.posterFile].compactMap { $0 }))
        let duration = draftVideo.duration ?? 0
        let posterImage: UIImage?
        if let posterFile = draftVideo.posterFile {
            posterImage = BearyDraftImageStore.diaryVideoPosterImage(for: posterFile, accountId: accountId)
        } else {
            posterImage = nil
        }
        let hasLocalIntent = draftVideo.localFile != nil || draftVideo.posterFile != nil
        if hasLocalIntent || BearyDraftVideoRecovery.intent(draftVideo, hasLocalVideo: false,
            hasLocalPoster: false) == .unresolved {
            let item = createVideoItem(duration: duration, width: draftVideo.width ?? 0,
                height: draftVideo.height ?? 0, posterImage: posterImage,
                localFile: draftVideo.localFile, posterFile: draftVideo.posterFile,
                serverKey: draftVideo.serverKey, posterKey: draftVideo.posterKey,
                uploading: false, failed: true, isOriginal: draftVideo.isOriginal,
                uploadId: draftVideo.uploadId, nextPartIndex: draftVideo.nextPartIndex,
                partSize: draftVideo.partSize, totalParts: draftVideo.totalParts,
                partEtags: draftVideo.partEtags, fileSize: draftVideo.fileSize ?? 0,
                mimeType: draftVideo.mimeType)
            item.checkpointDurationKnown = draftVideo.duration != nil
            item.draftMediaLease = lease
            setVideoItem(item)
            if hasLocalIntent, draftVideo.duration != nil {
                let scope = currentVideoPickScope()
                markVideoUploading(item)
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let checked = BearyDraftImageStore.validatedVideoIntent(draftVideo, accountId: accountId)
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, self.acceptsVideoPick(scope), self.videoItem === item else { return }
                        item.validationTicket = checked.ticket
                        if self.currentVideoIntent() == .unresolved { self.markVideoFailed(item) }
                        else { self.markVideoUploaded(item) }
                        self.updatePublishState()
                    }
                }
            }
            return
        }
        guard let posterImage = posterImage else {
            if draftVideo.serverKey != nil, let posterKey = draftVideo.posterKey {
                let item = createVideoItem(duration: duration, width: draftVideo.width ?? 0, height: draftVideo.height ?? 0,
                    posterImage: nil, localFile: draftVideo.localFile, posterFile: draftVideo.posterFile,
                    serverKey: draftVideo.serverKey, posterKey: posterKey, uploading: false, failed: false,
                    isOriginal: draftVideo.isOriginal, uploadId: draftVideo.uploadId, nextPartIndex: draftVideo.nextPartIndex,
                    partSize: draftVideo.partSize, totalParts: draftVideo.totalParts,
                    partEtags: draftVideo.partEtags, fileSize: draftVideo.fileSize ?? 0, mimeType: draftVideo.mimeType)
                item.draftMediaLease = lease
                setVideoItem(item)
                if let url = BearyImageURLs.imageURL(key: posterKey, thumb: false) {
                    item.posterView.bearySetImage(url: url, placeholder: nil)
                }
            }
            return
        }
        let width = draftVideo.width ?? posterImage.cgImage?.width ?? 0
        let height = draftVideo.height ?? posterImage.cgImage?.height ?? 0
        let item = createVideoItem(duration: duration, width: width, height: height, posterImage: posterImage, localFile: draftVideo.localFile, posterFile: draftVideo.posterFile, serverKey: draftVideo.serverKey, posterKey: draftVideo.posterKey, uploading: false, failed: false,
            isOriginal: draftVideo.isOriginal, uploadId: draftVideo.uploadId, nextPartIndex: draftVideo.nextPartIndex, partSize: draftVideo.partSize, totalParts: draftVideo.totalParts, partEtags: draftVideo.partEtags, fileSize: draftVideo.fileSize ?? 0, mimeType: draftVideo.mimeType)
        item.draftMediaLease = lease
        setVideoItem(item)
        if draftVideo.serverKey != nil {
            markVideoUploaded(item)
        } else if draftVideo.localFile != nil {
            // 媒体迁移片4：本地文件在即闲置待保存／发布（新建
            // 走发布中心、编辑走本地保存组装），旧预上传失败
            // 态不带回来、不起传。
            markVideoUploaded(item)
        } else {
            markVideoFailed(item)
        }
    }

    /// 编辑回填视频：原篇有 video_key 即建已上传项（封面走服务端
    /// poster_url／poster_key 远程图）；无视频时不行（调用方先清旧项）。
    func fillVideoItemFromEntry(_ entry: Entry) {
        guard let key = entry.videoKey, let posterKey = entry.videoPosterKey,
              let duration = entry.videoDuration else { return }
        let item = createVideoItem(duration: duration, width: 0, height: 0, posterImage: nil, localFile: nil, posterFile: nil, serverKey: key, posterKey: posterKey, uploading: false, failed: false)
        setVideoItem(item)
        let posterURL: URL?
        if let urlString = entry.videoPosterUrl, let url = URL(string: urlString) {
            posterURL = url
        } else {
            posterURL = BearyImageURLs.imageURL(key: posterKey, thumb: false)
        }
        item.posterView.bearySetImage(url: posterURL, placeholder: nil)
    }

    // ===== 语音日记（录音＋文件导入＋播放，不转录；见 BearyVoiceDiary.swift）=====


    /// 语音行：视频行之后、内容栈内（无录音时隐藏、不占位）。
    /// 行内只有已录完的播放行（播放钮＋静置曲线＋左右时长）＋移除；
    /// 录音全程在弹窗三态里（见 BearyVoiceRecordSheetViewController），
    /// 录好了的播放卡关闭时飞进本行落定。
    func buildVoiceRow() {
        voiceRowView.axis = .horizontal
        voiceRowView.spacing = BearySpace.sm
        voiceRowView.alignment = .center
        voiceRowView.translatesAutoresizingMaskIntoConstraints = false
        voiceRowView.isHidden = true
        contentStack.addArrangedSubview(voiceRowView)
        // 转录入口行紧跟录音条下方（定版固定一行约 44pt）。
        transcriptRowView.onInsert = { [weak self] text in
            guard let self = self else { return false }
            // 衔接动效：转写文字插入正文时橙底淡出标出新落的字，
            // 不是整段突然出现；减动效直接落字。
            let insertLocation: Int
            if let range = self.textView.selectedTextRange {
                insertLocation = self.textView.offset(from: self.textView.beginningOfDocument, to: range.start)
                self.textView.replace(range, withText: text)
            } else {
                insertLocation = (self.textView.text as NSString?)?.length ?? 0
                self.textView.text = (self.textView.text ?? "") + text
            }
            self.refreshFullBodyIndentation()
            if !UIAccessibility.isReduceMotionEnabled, !text.isEmpty {
                let inserted = NSRange(location: insertLocation, length: (text as NSString).length)
                let storage = self.textView.textStorage
                if NSMaxRange(inserted) <= storage.length {
                    storage.addAttribute(.backgroundColor,
                                         value: BearyColors.orange.withAlphaComponent(0.28),
                                         range: inserted)
                    UIView.animate(withDuration: BearyMotion.screen, delay: 0.15,
                                   options: [.beginFromCurrentState, .curveEaseOut], animations: {
                        storage.addAttribute(.backgroundColor,
                                             value: BearyColors.orange.withAlphaComponent(0),
                                             range: inserted)
                    }, completion: { _ in
                        if NSMaxRange(inserted) <= storage.length {
                            storage.removeAttribute(.backgroundColor, range: inserted)
                        }
                    })
                }
            }
            self.scheduleDraftSave()
            self.updatePublishState()
            return true
        }
        transcriptRowView.onRecordChanged = { [weak self] _ in
            self?.scheduleDraftSave()
        }
        transcriptRowView.onAudioProofUpdated = { [weak self] in
            guard let self, self.voiceItem != nil, !self.isPublishOriginMismatch() else { return }
            self.scheduleDraftSave()
        }
        transcriptRowView.onRequireLogin = { [weak self] in
            self?.showToast(message: NSLocalizedString("transcript.refine_unavailable", comment: ""))
        }
        contentStack.addArrangedSubview(transcriptRowView)
    }

    /// 语音行显隐：有录音项才显示；行高由内容撑起，不另钉高约束。
    func refreshVoiceRowVisibility() {
        let shouldShow = voiceItem != nil
        contentStack.setCustomSpacing(0, after: voiceRowView)
        guard voiceRowView.isHidden == shouldShow else { return }
        BearyMotion.setHidden(!shouldShow, on: voiceRowView)
        updateTextViewHeight()
        updatePreferredContentSize()
    }

    /// 语音钮：弹录音弹窗三态（Li 2026-12-18 定版曲线版），点
    /// 「开始录音」才起录；不再选「录音／从文件导入」，音频文件
    /// 从文件入口上传。发布中不接新录音；录音中不再接第二段；
    /// 已有录音时不再接第二段（toast 说明，不静默替换）。
    /// 直达编辑器初始态（小组件／控制中心／快捷指令）：
    /// voice 进录音态、photo 进选图态、其余键盘弹起可写。
    /// 复用工具栏同款入口，权限与上限口径与手动点按一致。
    func performCaptureAction(_ action: String) {
        loadViewIfNeeded()
        switch action {
        case "voice": didTapVoice()
        case "photo": didTapAddImage()
        default: textView.becomeFirstResponder()
        }
    }

    @objc func didTapVoice() {
        if isPublishing {
            showToast(message: NSLocalizedString(isEditMode ? "composer.voice.save_in_progress" : "composer.voice.publish_in_progress", comment: ""))
            return
        }
        if voiceRecorder != nil {
            showToast(message: NSLocalizedString("composer.voice.recording_in_progress", comment: ""))
            return
        }
        if voiceItem != nil {
            showToast(message: NSLocalizedString("composer.voice.only_one", comment: ""))
            return
        }
        guard let capture = captureVoice(.microphone) else {
            showToast(message: NSLocalizedString("composer.voice.save_failed", comment: ""))
            return
        }
        let sheet = BearyVoiceRecordSheetViewController()
        sheet.onStart = { [weak self] in self?.startVoiceRecording(capture) }
        sheet.onStop = { [weak self] in self?.stopVoiceRecording() }
        sheet.onCancelRecording = { [weak self] in self?.cancelVoiceRecording() }
        sheet.onRetry = { [weak self] in self?.startVoiceRecording(capture) }
        sheet.onTranscribe = { [weak self] in self?.dismissVoiceSheetAndFly(transcribeAfter: true) }
        sheet.onWillDismiss = { [weak self] in self?.voiceSheetWillDismiss() }
        voiceRecordSheet = sheet
        BearySystemSheet.present(sheet, from: self)
    }

    private func acceptsVoiceDocument(_ document: BearyRecordingRecovery.EditorDocument) -> Bool {
        editDocumentClearIsCurrent && !isPublishOriginMismatch() &&
            document.accepts(draftDocumentIdentity, current: BearyBookmarkStore.currentOwner(),
                             ticket: editDocumentClearTicket)
    }

    private func captureVoice(_ action: BearyRecordingRecovery.Origin.Action) -> BearyRecordingRecovery.Capture? {
        guard let voiceDocument, acceptsVoiceDocument(voiceDocument) else { return nil }
        return voiceDocument.capture(action, accountId: composerOriginAccountId, fresh: metadataFreshDocumentOwner,
                                     owner: BearyVoiceRecovery.localOwner(), entry: editingEntry, draftId: currentDraftId,
                                     request: draftClientReq, deviceOnly: composerDeviceOnly)
    }

    /// 开始录音：弹窗已切录音中、同一条线开始波动，这里只起
    /// 录音器喂电平；权限被拒／起录失败由 onFinish 统一走
    /// error 态（线拉平＋原因＋重试）。
    func startVoiceRecording(_ capture: BearyRecordingRecovery.Capture) {
        guard acceptsVoiceDocument(capture.document) else {
            voiceRecordSheet?.showError(message: NSLocalizedString("composer.voice.save_failed", comment: ""))
            return
        }
        guard editDocumentClearIsCurrent else { return }
        voiceSuccessToken += 1
        voiceRecorder?.cancel()
        voiceRecorder = nil
        let recorder = BearyVoiceRecorder(clearTicket: capture.document.ticket)
        recorder.recoveryOrigin = capture.origin
        recorder.acceptsCapture = { [weak self] in self?.acceptsVoiceDocument(capture.document) == true }
        let token = voiceSuccessToken
        if currentDraftId == nil, pendingVoiceItem == nil, voiceItem == nil {
            recorder.bindNewDraft(capture) { [weak self] requireForeground in
                guard let self, self.voiceSuccessToken == token,
                      self.acceptsVoiceDocument(capture.document),
                      self.voiceDocument?.generation == capture.document.generation,
                      !self.isEditMode, self.editingEntry == nil, !self.composerDeviceOnly,
                      !self.isClosing, !self.isBeingDismissed, !self.closeAfterKeyboardScheduled,
                      !self.isPublishing, !self.publishedCurrentDraft, !self.isDraftExitSaving,
                      !self.initialHandoffRejected, let window = self.viewIfLoaded?.window
                else { return false }
                // An interruption can finish a recording before the scene reactivates.
                return !requireForeground || (!BearyAppLockManager.shared.isLocked
                    && UIApplication.shared.applicationState == .active
                    && window.windowScene?.activationState == .foregroundActive)
            }
        }
        recorder.onElapsed = { [weak self] elapsed, level in
            guard let self, self.voiceSuccessToken == token, self.acceptsVoiceDocument(capture.document) else { return }
            self.voiceRecordSheet?.updateElapsed(elapsed, level: level)
        }
        recorder.onFinish = { [weak self, weak recorder] result in
            guard let self, let recorder, self.voiceRecorder === recorder,
                  self.voiceSuccessToken == token else { return }
            guard self.acceptsVoiceDocument(capture.document) else {
                self.voiceRecorder = nil
                self.voiceRecordSheet?.showError(message: NSLocalizedString("composer.voice.save_failed", comment: ""))
                return
            }
            self.pendingVoiceCapture = capture
            self.handleVoiceRecordFinish(result, reachedLimit: recorder.reachedMaxDuration)
        }
        voiceRecorder = recorder
        recorder.start(accountId: capture.origin.accountId)
    }

    /// 取消录音：录音器停表删文件（不回调 onFinish）、弹窗回
    /// 未录态（线拉平），不建项；代次递增作废在途成功回调。
    func cancelVoiceRecording() {
        voiceSuccessToken += 1
        voiceRecorder?.cancel()
        voiceRecorder = nil
    }

    /// 停表：弹窗已切 processing（冻结最后手绘曲线＋完成钮转圈），录音器停表
    /// 回调后再切录好了／error（见 handleVoiceRecordFinish）。
    func stopVoiceRecording() {
        voiceRecorder?.stop()
    }

    /// 录音停表回调：成功即建播放项、把将要进编辑器的同一个
    /// 播放卡塞进弹窗录好了态（关闭时整卡飞进录音行）；失败即
    /// 弹窗切 error（原因＋重试），文件已由录音器清掉，不再
    /// 叠 toast（原因已在弹窗里摆明）。
    func handleVoiceRecordFinish(_ result: Result<(voiceId: String, duration: Int), BearyVoiceRecorder.Failure>, reachedLimit: Bool = false) {
        guard editDocumentClearIsCurrent else { return }
        let requiresProof = voiceRecorder?.requiresDraftPlayback == true
        let playback = voiceRecorder?.draftPlayback
        voiceRecorder = nil
        switch result {
        case .success(let (voiceId, duration)):
            guard !requiresProof || playback != nil,
                  playback == nil || (pendingVoiceItem == nil && voiceItem == nil),
                  let item = createVoiceItem(voiceId: voiceId, duration: duration, fileExtension: "m4a",
                                             newDraftPlayback: playback) else {
                voiceRecordSheet?.showError(message: NSLocalizedString("composer.voice.play_failed", comment: ""))
                return
            }
            pendingVoiceItem = item
            if reachedLimit {
                // 30 分钟上限自动停录：已录部分照常成稿，提示一句
                //（弹窗开着时 toast 落弹窗上，不被盖住）。
                let message = NSLocalizedString("composer.voice.max_duration_reached", comment: "")
                if let sheet = voiceRecordSheet {
                    BearyToast.show(in: sheet.view, message: message)
                } else {
                    showToast(message: message)
                }
            }
            if let sheet = voiceRecordSheet {
                sheet.showRecorded(playerView: item.playerView, duration: duration)
            } else {
                // 弹窗已不在（极端时序）：直接装进录音行，不丢录音。
                pendingVoiceItem = nil
                setVoiceItem(item)
                scheduleDraftSave()
            }
        case .failure(let failure):
            if let sheet = voiceRecordSheet {
                sheet.showError(
                    message: NSLocalizedString(voiceFailureKey(failure), comment: ""),
                    opensSettings: failure == .permissionDenied)
            } else {
                showToast(message: NSLocalizedString(voiceFailureKey(failure), comment: ""))
            }
        }
    }

    /// 录音失败原因 → 文案 key（mic_denied 走设置引导文案）。
    func voiceFailureKey(_ failure: BearyVoiceRecorder.Failure) -> String {
        switch failure {
        case .permissionDenied: return "composer.voice.mic_denied"
        case .tooShort: return "composer.voice.too_short"
        case .saveFailed: return "composer.voice.save_failed"
        case .sessionFailed, .startFailed: return "composer.voice.record_failed"
        }
    }

    /// 点「转成文字」：关弹窗、播放卡飞进录音行，落定后起转写。
    func dismissVoiceSheetAndFly(transcribeAfter: Bool) {
        guard let sheet = voiceRecordSheet else { return }
        voiceTranscribeAfterFly = transcribeAfter
        sheet.dismiss(animated: BearyMotion.animated(true))
    }

    /// 弹窗关闭接管（下滑／遮罩／程序关闭都走这里）：录好了的
    /// 播放卡以共享元素飞到编辑器录音行落定——同一个
    /// BearyVoicePlayerView 从弹窗位置动画到行内位置，曲线随卡
    /// 一起压缩成行内静置曲线；不是弹窗消失＋行突然出现。
    /// 减动效直接装行淡入。未录／error 关闭无卡可飞，直接清。
    func voiceSheetWillDismiss() {
        let sheet = voiceRecordSheet
        voiceRecordSheet = nil
        let capture = pendingVoiceCapture
        pendingVoiceCapture = nil
        guard let item = pendingVoiceItem, let capture, acceptsVoiceDocument(capture.document) else {
            pendingVoiceItem = nil
            voiceTranscribeAfterFly = false
            return
        }
        pendingVoiceItem = nil
        let transcribeAfter = voiceTranscribeAfterFly
        voiceTranscribeAfterFly = false
        let startFrame = sheet?.playerCardFrameInWindow()
        // 先把项装进录音行量出落点，再把卡提上窗口层飞过去；
        // 行内留同尺寸占位，飞的过程中正文不跳。
        setVoiceItem(item)
        scheduleDraftSave()
        guard let startFrame = startFrame,
              let window = view.window,
              !UIAccessibility.isReduceMotionEnabled else {
            if transcribeAfter { transcriptRowView.beginTranscription() }
            return
        }
        view.layoutIfNeeded()
        let targetFrame = item.playerView.convert(item.playerView.bounds, to: window)
        guard !targetFrame.isEmpty, startFrame != targetFrame else {
            if transcribeAfter { transcriptRowView.beginTranscription() }
            return
        }
        let placeholder = UIView()
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        placeholder.widthAnchor.constraint(equalToConstant: targetFrame.width).isActive = true
        placeholder.heightAnchor.constraint(equalToConstant: targetFrame.height).isActive = true
        if let index = voiceRowView.arrangedSubviews.firstIndex(of: item.playerView) {
            voiceRowView.removeArrangedSubview(item.playerView)
            item.playerView.removeFromSuperview()
            voiceRowView.insertArrangedSubview(placeholder, at: index)
        }
        item.playerView.translatesAutoresizingMaskIntoConstraints = true
        item.playerView.frame = startFrame
        window.addSubview(item.playerView)
        let documentGeneration = draftDocumentIdentity.generation
        UIView.animate(withDuration: BearyMotion.screen, delay: 0,
                       usingSpringWithDamping: BearyMotion.springDampingCalm,
                       initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .curveEaseOut],
                       animations: {
            item.playerView.frame = targetFrame
        }, completion: { [weak self] _ in
            item.playerView.removeFromSuperview()
            item.playerView.translatesAutoresizingMaskIntoConstraints = false
            guard let self, self.draftDocumentIdentity.matches(documentGeneration),
                  self.voiceItem === item else {
                placeholder.removeFromSuperview()
                return
            }
            if let index = self.voiceRowView.arrangedSubviews.firstIndex(of: placeholder) {
                self.voiceRowView.removeArrangedSubview(placeholder)
                placeholder.removeFromSuperview()
                self.voiceRowView.insertArrangedSubview(item.playerView, at: index)
            } else {
                self.voiceRowView.insertArrangedSubview(item.playerView, at: 0)
            }
            self.view.layoutIfNeeded()
            if transcribeAfter { self.transcriptRowView.beginTranscription() }
        })
    }

    /// 导入落库：拷进语音库（新 voiceId，跟源文件扩展名），读不到时长
    /// 即当导入失败（文件删掉，不建项）；成功即建播放项、重存草稿。
    func handleImportedVoiceFile(url: URL, capture: BearyRecordingRecovery.Capture) {
        guard acceptsVoiceDocument(capture.document) else { return }
        let clearTicket = editDocumentClearTicket
        let accountId = capture.origin.accountId
        // 先判格式（文件选择器已只收音频，这里是第二道关：改了扩展名的
        // 非音频文件走到这里时给明确提示，不当成笼统的导入失败）。
        guard BearyVoiceStore.supportedExtensions.contains(url.pathExtension.lowercased()) else {
            showToast(message: NSLocalizedString("composer.voice.unsupported_format", comment: ""))
            return
        }
        guard let (voiceId, ext) = BearyVoiceStore.importAudio(from: url, accountId: accountId,
                                                               origin: capture.origin, clearTicket: clearTicket),
              let fileURL = BearyVoiceStore.fileURL(forVoiceId: voiceId, fileExtension: ext, accountId: accountId),
              let duration = BearyVoiceStore.duration(of: fileURL) else {
            showToast(message: NSLocalizedString("composer.voice.import_failed", comment: ""))
            return
        }
        guard acceptsVoiceDocument(capture.document) else { return }
        guard let item = createVoiceItem(voiceId: voiceId, duration: Int(duration.rounded()), fileExtension: ext) else {
            _ = BearyLocalClearDurableState.withLocalMutation(clearTicket) {
                BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)
            }
            showToast(message: NSLocalizedString("composer.voice.import_failed", comment: ""))
            return
        }
        setVoiceItem(item)
        scheduleDraftSave()
    }

    /// 建语音项并把播放条＋移除钮装进 voiceRowView；文件不在或
    /// 播放条配不起来时返回 nil（调用方不建项、不留空行）。
    func createVoiceItem(voiceId: String, duration: Int, fileExtension: String,
                         newDraftPlayback: BearyVoiceRecorder.DraftPlayback? = nil) -> ComposerVoiceItem? {
        let accountId = composerOriginAccountId ?? newDraftPlayback?.owner ?? BearyDraftStore.currentAccountId
        guard let fileURL = BearyVoiceStore.fileURL(forVoiceId: voiceId, fileExtension: fileExtension, accountId: accountId) else { return nil }
        let playerView = BearyVoicePlayerView()
        let saved = editingEntry.flatMap { entry in
            entry.id.map { BearyVoiceStore.sanitizedId($0) == voiceId } == true ? entry : nil
        }
        let voiceDocumentGeneration = draftDocumentIdentity.generation
        let voiceClearTicket = editDocumentClearTicket
        if let newDraftPlayback {
            guard saved == nil, editingEntry == nil, !isEditMode,
                  UUID(uuidString: voiceId)?.uuidString == voiceId, fileExtension == "m4a",
                  playerView.configureNewDraft(newDraftPlayback, fileURL: fileURL, ownerAccountId: accountId,
                      durationHint: TimeInterval(duration), mayAccess: { [weak self, weak playerView] in
                          guard let self, let playerView, let window = playerView.window,
                                window === self.viewIfLoaded?.window,
                                window.windowScene?.activationState == .foregroundActive else { return false }
                          return self.pendingVoiceItem?.playerView === playerView
                              || self.voiceItem?.playerView === playerView
                      }) else { return nil }
        } else {
            guard playerView.configure(fileURL: fileURL, name: NSLocalizedString("composer.voice.default_name", comment: ""), ownerAccountId: accountId,
                durationHint: TimeInterval(duration), savedEntry: saved, mayAccess: { [weak self] in
                    guard let self, self.draftDocumentIdentity.matches(voiceDocumentGeneration),
                          self.editDocumentClearTicket == voiceClearTicket, self.editDocumentClearIsCurrent,
                          !self.isPublishOriginMismatch() else { return false }
                    guard let saved else { return true }
                    return self.editingEntry?.id == saved.id && self.editingEntry?.voiceKey == saved.voiceKey
                        && (!saved.isFaceLocked || BearyDiaryLock.isRevealed(entry: saved))
                }) else { return nil }
        }
        // 行内宽分配：播放卡是唯一弹性项吃满余宽，移除钮 required
        // 抗拉/抗压只占标题宽——否则 stack .fill 把余宽给移除钮、
        // 卡被压到内部最小宽（2026-12-13 真机：卡窄、移除飘远）。
        playerView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        playerView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let removeButton = BearyButton.smallTextButton(title: NSLocalizedString("composer.voice.remove", comment: ""))
        removeButton.setContentHuggingPriority(.required, for: .horizontal)
        removeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        removeButton.addTarget(self, action: #selector(didTapVoiceRemove), for: .touchUpInside)
        removeButton.bearyAddPressFeedback()
        return ComposerVoiceItem(voiceId: voiceId, duration: duration, fileExtension: fileExtension, playerView: playerView, removeButton: removeButton)
    }

    /// 换语音项：旧行视图撤下、新行视图装进 voiceRowView；nil 即整行隐藏。
    /// 录音中换项不碰录音器（录音行与播放行不同时出现，见 refreshVoiceRowVisibility）。
    func setVoiceItem(_ item: ComposerVoiceItem?) {
        guard editDocumentClearIsCurrent else { return }
        if voiceItem !== item {
            if item == nil, let old = voiceItem, pendingRemovedVoice === old {
                old.playerView.suspendNewDraftForUndo()
            } else {
                voiceItem?.playerView.revokeNewDraftPlayback()
            }
        }
        if item != nil { pendingRemovedVoice?.playerView.revokeNewDraftPlayback() }
        voiceItem?.playerView.stopPlayback()
        for view in voiceRowView.arrangedSubviews {
            voiceRowView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        voiceItem = item
        editorEditVersion += 1
        if let item = item {
            voiceRowView.addArrangedSubview(item.playerView)
            voiceRowView.addArrangedSubview(item.removeButton)
            let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
            if let fileURL = BearyVoiceStore.fileURL(forVoiceId: item.voiceId, fileExtension: item.fileExtension, accountId: accountId) {
                transcriptRowView.configure(key: item.voiceId, audioURL: fileURL, durationSeconds: Double(item.duration), accountId: accountId, presenter: self, editorClearTicket: editDocumentClearTicket)
            } else {
                transcriptRowView.clear()
            }
        } else {
            transcriptRowView.clear()
        }
        refreshVoiceRowVisibility()
    }

    /// 删录音：复用图片 10 秒撤销条（不确认、可撤销），缓冲期内文件不删。
    /// 编辑态先记移除（保存成功 commitVoiceEdit 删文件，撤销时清标记——
    /// 语音只存本地、无服务端备份，未保存的移除不删文件）；新建态提交时
    /// 删草稿期文件与转写。行先撤下、重存草稿。
    func removeVoiceItem() {
        guard let item = voiceItem else { return }
        commitPendingRemoval()
        // Recovered-unknown scope cannot display a verified original.
        // Cancelling a staged recording is not deletion of that original.
        if isEditMode, !editVoiceRefillUnknown {
            editVoiceRemoved = true
        }
        pendingRemovedVoice = item
        startPendingUndoTimer()
        setVoiceItem(nil)
        refreshImageUndoBar()
        scheduleDraftSave()
        updatePublishState()
    }

    /// 撤销删录音：原项装回录音行（其间已录新段则不顶替，缓冲提交）。
    func undoRemovedVoice() {
        guard let item = pendingRemovedVoice else { return }
        if voiceItem != nil {
            commitPendingRemoval()
            showToast(message: NSLocalizedString("composer.voice.only_one", comment: ""))
            return
        }
        guard item.playerView.restoreNewDraftForUndo() else {
            item.playerView.revokeNewDraftPlayback()
            pendingRemovedVoice = nil
            pendingUndoTimer?.invalidate()
            pendingUndoTimer = nil
            refreshImageUndoBar()
            return
        }
        pendingUndoTimer?.invalidate()
        pendingUndoTimer = nil
        pendingRemovedVoice = nil
        if isEditMode {
            editVoiceRemoved = false
        }
        setVoiceItem(item)
        refreshImageUndoBar()
        scheduleDraftSave()
        updatePublishState()
    }

    /// 提交删录音缓冲：新建态删文件与转写；编辑态文件等保存成功删。
    func commitPendingVoiceRemoval() {
        guard let item = pendingRemovedVoice else { return }
        item.playerView.revokeNewDraftPlayback()
        pendingRemovedVoice = nil
        if !isEditMode {
            let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
            BearyVoiceStore.deleteVoiceId(item.voiceId, accountId: accountId)
            BearyTranscriptStore.delete(forKey: item.voiceId, accountId: accountId)
        }
    }

    @objc func didTapVoiceRemove() {
        removeVoiceItem()
    }

    /// 草稿录音恢复：语音库里文件在才建项（文件不在即不建项、不留空行；
    /// 录音只存本地、无服务端备份，丢了无法续传）。切篇恢复先停在途
    /// 录音（与视频恢复先取消在途上传同款）：旧录音不带进新篇，
    /// 录音器也不再往新篇回写。
    func restoreVoiceItem(from draftVoice: BearyDraftVoiceItem, accountId: Int?) {
        voiceRecorder?.cancel()
        voiceRecorder = nil
        guard let item = createVoiceItem(voiceId: draftVoice.voiceId, duration: draftVoice.duration, fileExtension: draftVoice.fileExtension) else { return }
        setVoiceItem(item)
        transcriptRowView.seedIfNeeded(transcriptText: draftVoice.transcriptText, inserted: draftVoice.transcriptInserted, sourceHash: draftVoice.transcriptSourceHash)
    }

    /// 编辑回填录音：原篇在语音库里有文件即建项（voiceId 记 sanitized
    /// entryId，与已归属的文件名一致；无录音时不行，调用方先清旧项）。
    func fillVoiceItemFromEntry(_ entry: Entry) {
        guard !editVoiceRefillUnknown, let entryId = entry.id, !entryId.isEmpty,
              let url = BearyVoiceStore.audioURL(for: entry, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId),
              let duration = BearyVoiceStore.duration(of: url) else { return }
        guard let item = createVoiceItem(voiceId: BearyVoiceStore.sanitizedId(entryId), duration: Int(duration.rounded()), fileExtension: url.pathExtension) else { return }
        setVoiceItem(item)
        transcriptRowView.seedIfNeeded(transcriptText: entry.transcriptText, inserted: false, sourceHash: entry.voiceKey)
    }

    /// 编辑态录音落盘（PUT 成功后调）：新录音改名 entryId、移除即删文件；
    /// 无改动时不动；只写本地，不动服务端。
    func finishCommittedVoiceEdit(entryId: String) -> BearyDraftVoiceItem? {
        var source: BearyDraftVoiceItem?
        if let item = voiceItem {
            let target = BearyVoiceStore.sanitizedId(entryId)
            if item.voiceId != target {
                source = BearyDraftVoiceItem(voiceId: item.voiceId, duration: item.duration, fileExtension: item.fileExtension)
                item.voiceId = target
            }
        }
        editVoiceRemoved = false
        editVoiceRefillUnknown = false
        return source
    }

    // MARK: - UIDocumentPickerDelegate


    /// 文件选择器回包：视频文件转视频项、音频文件转语音项（各只收
    /// 一段，已有／多选第二段 toast 说明、不静默替换），其余逐个进
    /// 附件列（asCopy 临时拷贝直接搬进草稿目录，不读安全域；视频
    /// 拷贝由 handleVideoFile 处理完删除，与相册路 tmp 同口径）。
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let capture = takeVoiceImport(controller)
        controller.dismiss(animated: BearyMotion.animated(true))
        guard !urls.isEmpty else {
            cancelVideoPicker(controller)
            return
        }
        guard let presentation = consumeVideoPicker(controller) else { return }
        // 多选批量：单份失败不逐个弹 toast，收尾汇总一句；
        // 单选保持原口径（具体原因 toast／Plus 说明）。
        let isBatch = urls.count > 1
        var failedCount = 0
        let plusGatedCount = 0
        var didRouteVideo = false
        var attachmentURLs: [URL] = []
        for url in urls {
            if ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased()) {
                if videoItem != nil || didRouteVideo {
                    if isBatch { failedCount += 1 } else {
                        showToast(message: NSLocalizedString("composer.video.only_one", comment: ""))
                    }
                    try? FileManager.default.removeItem(at: url)
                } else {
                    didRouteVideo = true
                    if let scope = acceptVideoSelection(from: presentation) {
                        handleVideoFile(url: url, scope: scope)
                    }
                }
            } else if BearyVoiceStore.supportedExtensions.contains(url.pathExtension.lowercased()) {
                if voiceRecorder != nil {
                    if isBatch { failedCount += 1 } else {
                        showToast(message: NSLocalizedString("composer.voice.recording_in_progress", comment: ""))
                    }
                } else if voiceItem != nil || pendingVoiceItem != nil {
                    if isBatch { failedCount += 1 } else {
                        showToast(message: NSLocalizedString("composer.voice.only_one", comment: ""))
                    }
                } else if let capture, acceptsVoiceDocument(capture.document) {
                    handleImportedVoiceFile(url: url, capture: capture)
                } else if isBatch {
                    failedCount += 1
                } else {
                    showToast(message: NSLocalizedString("composer.voice.import_failed", comment: ""))
                }
            } else if let type = UTType(filenameExtension: url.pathExtension),
                      type.conforms(to: .movie) || type.conforms(to: .audio) {
                // 选择器已按可导入格式收窄，此处是第二道关：音视频
                // 扩展名不在白名单时给格式提示，不落附件不支持。
                if isBatch { failedCount += 1 } else {
                    let key = type.conforms(to: .movie)
                        ? "composer.video.unsupported_format"
                        : "composer.voice.unsupported_format"
                    showToast(message: NSLocalizedString(key, comment: ""))
                }
                try? FileManager.default.removeItem(at: url)
            } else {
                attachmentURLs.append(url)
            }
        }
        addAttachmentFiles(attachmentURLs, presentation: presentation,
            isBatch: isBatch, initialFailed: failedCount, initialPlusGated: plusGatedCount)
    }

    private func reportAttachmentBatch(isBatch: Bool, failedCount: Int, plusGatedCount: Int) {
        guard isBatch else { return }
        if plusGatedCount > 0 {
            // 有超免费上限的：说明 toast＋跳 Plus 页（汇总失败数并入同一句）。
            if failedCount > 0 {
                showToast(message: String(
                    format: NSLocalizedString("attachment.batch_failed_plus", comment: ""),
                    failedCount + plusGatedCount))
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    guard let self = self, self.presentedViewController == nil else { return }
                    BearyPlusGate.presentPlusPage(from: self)
                }
            } else {
                presentPlusPageAfterAttachmentToast()
            }
        } else if failedCount > 0 {
            showToast(message: String(
                format: NSLocalizedString("attachment.batch_failed", comment: ""),
                failedCount))
        }
    }

    private func takeVoiceImport(_ controller: UIDocumentPickerViewController) -> BearyRecordingRecovery.Capture? {
        guard voiceImport?.picker == ObjectIdentifier(controller) else { return nil }
        defer { voiceImport = nil }
        return voiceImport?.capture
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        _ = takeVoiceImport(controller)
        cancelVideoPicker(controller)
        controller.dismiss(animated: BearyMotion.animated(true))
    }

    /// 图片条显隐：有图才显示（网页 img-preview 空时 display:none）。
    /// 第二轮增量审计第 6 项：96 必需高随显隐启停——隐藏时停用，否则隐藏的
    /// arranged 子项仍被自身必需高撑住、与 stack 的隐藏折叠冲突（UISV-hiding）。
    func refreshImageStripVisibility() {
        let shouldShow = !imageItems.isEmpty
        // 藏起来的条不占间距（同 refreshQuoteSection 口径）：有图留 4，无图归 0；
        // 放函数头、无条件写，动画中途的早返也不留旧间距。
        contentStack.setCustomSpacing(shouldShow ? 4 : 0, after: imageScrollView)
        let heightActive = imageStripHeightConstraint?.isActive ?? false
        // 减弱动效开启时不做动画，直接落到终态。
        let duration = UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal
        if shouldShow {
            // 已显示或正在显示中：不重复开动画。
            guard imageScrollView.isHidden || !heightActive else { return }
            // 先取消隐藏再长高：若先启 96 高再取消隐藏，stack 的隐藏折叠会
            // 把正文先顶下去、图片条后出现，顺序反了。
            imageScrollView.isHidden = false
            UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState], animations: {
                self.imageStripHeightConstraint?.isActive = true
                self.view.layoutIfNeeded()
            })
        } else {
            // 已隐藏或正在隐藏中：不重复开动画。
            guard !imageScrollView.isHidden && heightActive else { return }
            // 先缩高度、动画走完再隐藏：若先 isHidden = true，stack 的
            // UISV-hiding 会立即把整条折掉，正文先跳、动画后跑，顺序反了。
            UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState], animations: {
                self.imageStripHeightConstraint?.isActive = false
                self.view.layoutIfNeeded()
            }, completion: { _ in
                // 完成时若中途又加了图，不藏。
                if self.imageItems.isEmpty {
                    self.imageScrollView.isHidden = true
                }
            })
        }
        // 图片条显隐改内容栈高（96 高约束启停）：正文高滞留则底部留空；
        // 插图/删图/撤销恢复都走本函数，一处重算全覆盖（insert/remove 两处另有直调）。
        updateTextViewHeight()
    }
}

// MARK: - 附件系统预览数据源（编辑器内点文件打开，详情页同款）

extension BearyComposerViewController: QLPreviewControllerDataSource {

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        attachmentItems.count
    }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        let item = attachmentItems[index]
        if let url = attachmentPreviewURL(for: item) {
            return url as QLPreviewItem
        }
        // 文件已不在（打开前已核，理论不可达）：仍回一个 URL，
        // 预览层报错，不崩。
        return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(item.storedName) as QLPreviewItem
    }
}
