import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText

// O-2 拆分：编辑器图片／视频／文件附件／语音（自 BearyComposerViewController.swift 纯搬移，零行为变化）

extension BearyComposerViewController {

    // MARK: - 图片预览（网页 img-preview：无标题、无 + 块，空时整条隐藏）


    func buildImageRow() {
        imageScrollView.showsHorizontalScrollIndicator = false
        imageScrollView.delaysContentTouches = false
        imageStackView.axis = .horizontal
        imageStackView.spacing = 8 // beary-lint: allow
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

    // MARK: - 视频日记（单段，最长 60 秒，Plus 权益）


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
        guard videoRowView.isHidden == shouldShow else { return }
        videoRowView.isHidden = !shouldShow
        updateTextViewHeight()
        updatePreferredContentSize()
    }

    // MARK: - 文件附件（2026-12-08 Li 定做，最简版）


    /// 附件行：视频行之后、内容栈内（无附件时隐藏、不占位）；每文件一行，
    /// 见 refreshAttachmentRow。行内只有展示＋移除钮，预览只在详情页。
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
            nameLabel.text = item.fileName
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
            let removeButton = UIButton(type: .system)
            removeButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 15), for: .normal)
            removeButton.tintColor = BearyColors.gray
            removeButton.accessibilityLabel = NSLocalizedString("attachment.delete", comment: "")
            removeButton.tag = index
            removeButton.addTarget(self, action: #selector(removeAttachment(_:)), for: .touchUpInside)
            removeButton.translatesAutoresizingMaskIntoConstraints = false
            removeButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
            removeButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
            row.addArrangedSubview(icon)
            row.addArrangedSubview(nameLabel)
            row.addArrangedSubview(sizeLabel)
            row.addArrangedSubview(removeButton)
            attachmentRowView.addArrangedSubview(row)
        }
        attachmentRowView.isHidden = attachmentItems.isEmpty
        updateTextViewHeight()
        updatePreferredContentSize()
    }

    /// 文件附件钮：点开系统文件选择器（只收文档；图片走照片入口、音频走语音路）。
    /// 发布在途时不接新文件（图片钮同款第一道守卫）；多选一次可加多份，
    /// 每份单独过上限（见 addAttachmentFile）。
    @objc func didTapAddFile() {
        if isPublishing {
            return
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: BearyDiaryAttachmentStore.pickerContentTypes(), asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = true
        present(picker, animated: BearyMotion.animated(true))
    }

    /// 单份文件入库：先给分得清的 toast（类型／单文件上限／合计上限），
    /// 再由 store 做最终校验与拷贝（双重校验，防并发误判）。
    /// 成功即进附件列、刷新行、排一次草稿保存。
    func addAttachmentFile(url: URL) {
        let fileName = url.lastPathComponent
        guard BearyDiaryAttachmentStore.isAllowedExtension(fileName) else {
            showToast(message: NSLocalizedString("attachment.unsupported", comment: ""))
            return
        }
        let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let sizeNumber = attrs[.size] as? NSNumber else {
            showToast(message: NSLocalizedString("attachment.add_failed", comment: ""))
            return
        }
        let size = sizeNumber.int64Value
        if size > BearyDiaryAttachmentStore.maxSingleFileBytes {
            showToast(message: NSLocalizedString("attachment.too_large", comment: ""))
            return
        }
        if BearyDiaryAttachmentStore.totalBytes(accountId: accountId) + size > BearyDiaryAttachmentStore.maxTotalBytes {
            showToast(message: NSLocalizedString("attachment.storage_full", comment: ""))
            return
        }
        guard let item = BearyDiaryAttachmentStore.saveDraftFile(sourceURL: url, fileName: fileName, accountId: accountId) else {
            showToast(message: NSLocalizedString("attachment.add_failed", comment: ""))
            return
        }
        attachmentItems.append(item)
        refreshAttachmentRow()
        scheduleDraftSave()
    }

    /// 附件行移除钮：编辑器内直接移除（图片条同款不确认）。
    /// 原篇附件（编辑态原列里的项）不删盘——保存成功时由 commitEditAttachments
    /// 按终态比对删（保存失败则原样保留）；其余项（草稿期／编辑态新加）的
    /// 文件在草稿目录，当即删盘，不留孤儿。
    @objc func removeAttachment(_ sender: UIButton) {
        let index = sender.tag
        guard attachmentItems.indices.contains(index) else { return }
        let item = attachmentItems.remove(at: index)
        if !originalAttachments.contains(where: { $0.id == item.id }) {
            BearyDiaryAttachmentStore.deleteDraftFile(item, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
        }
        refreshAttachmentRow()
        scheduleDraftSave()
    }

    /// 编辑保存成功后提交附件终态（见 BearyDiaryAttachmentStore.commitEditAttachments）：
    /// 新增的从草稿目录搬进日记目录，删掉的连文件一起删，meta.json 按终态重写。
    /// 保存失败不提交——终态未落服务端，本地附件也不动。
    func commitEditAttachments() {
        guard isEditMode, let entryId = editingEntry?.id, !entryId.isEmpty else { return }
        BearyDiaryAttachmentStore.commitEditAttachments(current: attachmentItems, original: originalAttachments, entryId: entryId, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
        originalAttachments = attachmentItems
    }

    /// 视频钮：先过 Plus 门（非 Plus 进 Plus 页，走 BearyPlusGate 唯一
    /// 入口），再出 action sheet「拍摄／从相册选择」。单段口径：已有
    /// 视频时不再接第二段（toast 说明，不静默替换）。
    @objc func didTapAddVideo() {
        if isPublishing {
            showToast(message: NSLocalizedString(isEditMode ? "composer.video.save_in_progress" : "composer.video.publish_in_progress", comment: ""))
            return
        }
        if videoItem != nil {
            showToast(message: NSLocalizedString("composer.video.only_one", comment: ""))
            return
        }
        // 视频日记是 Plus 权益（2026-11-26 Li 令）。1.0 上线期默认非 Plus，
        // 点按只弹 coming-soon toast；Plus 上线后进 Plus 页。
        guard BearyPlusGate.requirePlus(user: SessionManager.shared.currentUser, in: view, fallback: { [weak self] in
            self?.presentPlusPage()
        }) else { return }
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: NSLocalizedString("composer.video.shoot", comment: ""), style: .default) { [weak self] _ in
            self?.presentVideoCameraPicker()
        })
        sheet.addAction(UIAlertAction(title: NSLocalizedString("composer.video.choose", comment: ""), style: .default) { [weak self] _ in
            self?.presentVideoLibraryPicker()
        })
        sheet.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = videoToolButton
            popover.sourceRect = videoToolButton.bounds
        }
        present(sheet, animated: BearyMotion.animated(true))
    }

    /// 拍摄：系统拍摄器（sourceType .camera，mediaTypes 只收 mov，
    /// videoMaximumDuration=60）。原图路用最高画质录制（4K HDR 原样进
    /// 文件，之后直通不重编码）；压缩路沿用 medium（720p 压完用不上更高源）。
    /// 麦克风权限见 Info.plist NSMicrophoneUsageDescription（有声视频拍摄用）。
    func presentVideoCameraPicker() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            showToast(message: NSLocalizedString("composer.video.no_camera", comment: ""))
            return
        }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.movie.identifier]
        picker.videoMaximumDuration = BearyVideoDiary.maxDuration
        picker.videoQuality = wantsOriginalVideo ? .typeHigh : .typeMedium
        picker.allowsEditing = false
        picker.delegate = self
        present(picker, animated: BearyMotion.animated(true))
    }

    /// 相册：PHPicker 只收视频、单选（仿 didTapAddImage 的 picker 分流，
    /// 回调走 videoPickerActive 分支）。
    func presentVideoLibraryPicker() {
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .videos
        config.selection = .ordered
        videoPickerActive = true
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: BearyMotion.animated(true))
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: BearyMotion.animated(true))
        guard let url = info[.mediaURL] as? URL else { return }
        handleVideoFile(url: url)
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: BearyMotion.animated(true))
    }

    /// 相册视频回调：loadFileRepresentation 取文件（给的是临时文件，
    /// 先拷一份到自有 tmp 再处理，防回调后被清）。
    func handleVideoPickerResults(picker: PHPickerViewController, results: [PHPickerResult]) {
        picker.dismiss(animated: BearyMotion.animated(true))
        guard let result = results.first else { return }
        let provider = result.itemProvider
        guard provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) else {
            showToast(message: NSLocalizedString("composer.video.unsupported_format", comment: ""))
            return
        }
        provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { [weak self] url, error in
            guard let self = self else { return }
            guard let url = url, error == nil else {
                DispatchQueue.main.async {
                    self.showToast(message: NSLocalizedString("composer.video.read_failed", comment: ""))
                }
                return
            }
            let tmpURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("beary-video-pick-\(UUID().uuidString).mov")
            do {
                try FileManager.default.copyItem(at: url, to: tmpURL)
            } catch {
                DispatchQueue.main.async {
                    self.showToast(message: NSLocalizedString("composer.video.read_failed", comment: ""))
                }
                return
            }
            DispatchQueue.main.async { self.handleVideoFile(url: tmpURL) }
        }
    }

    /// 本次选视频是否走原图路：设置选原图且当前仍是 Plus（Plus 过期兜底：
    /// 静默按压缩走，不改设置值，与照片原图同款口径，见 startUpload；
    /// 非 Plus 进不到这里——视频钮本身已过 Plus 门，设置行另有原图提示）。
    var wantsOriginalVideo: Bool {
        BearyUploadQuality.current == .original
            && BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
    }

    /// 接一段视频文件：原图路（Plus＋设置选原图）先直通、不重编码，
    /// 超 100MB 或直通失败回落 720p 压缩路并 toast；其余一律压缩到
    /// 720p H.264 mp4＋首帧封面（后台做，主线程只收结果）；超 60 秒／
    /// 非 HEVC/H.264／无视频轨等失败直接 toast，不静默截断或转码。
    /// 源 tmp 文件处理完即删。
    func handleVideoFile(url: URL) {
        guard videoItem == nil else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard wantsOriginalVideo else {
            compressPickedVideo(url: url)
            return
        }
        BearyVideoDiary.prepareOriginal(sourceURL: url) { [weak self] result in
            guard let self = self else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            switch result {
            case .failure(let error):
                switch error {
                case .prepareFailed, .posterFailed:
                    // 直通失败不丢视频：回落 720p 压缩路并告诉用户。
                    self.showToast(message: NSLocalizedString("composer.video.original_failed", comment: ""))
                    self.compressPickedVideo(url: url)
                default:
                    try? FileManager.default.removeItem(at: url)
                    self.showToast(message: self.videoErrorMessage(error))
                }
            case .success(let original):
                if original.fileSize > BearyVideoDiary.maxOriginalBytes {
                    // 超 100MB 不传原图：回落 720p 压缩路并告诉用户。
                    try? FileManager.default.removeItem(at: original.fileURL)
                    self.showToast(message: NSLocalizedString("composer.video.original_too_large", comment: ""))
                    self.compressPickedVideo(url: url)
                } else {
                    self.finishPickedOriginalVideo(original: original, sourceURL: url)
                }
            }
        }
    }

    /// 压缩路（原 handleVideoFile 本体）：压缩到 720p H.264 mp4＋首帧封面；
    /// 源 tmp 文件处理完即删。
    func compressPickedVideo(url: URL) {
        BearyVideoDiary.compressVideo(sourceURL: url) { [weak self] result in
            guard let self = self else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            defer { try? FileManager.default.removeItem(at: url) }
            switch result {
            case .failure(let error):
                self.showToast(message: self.videoErrorMessage(error))
            case .success(let compressed):
                self.finishPickedVideo(compressed: compressed)
            }
        }
    }

    /// 压缩产物落盘（草稿图片目录，见 BearyDraftImageStore.saveDiaryVideo）
    /// 后建视频项、起上传；落盘失败按保存失败处理。
    func finishPickedVideo(compressed: BearyCompressedVideo) {
        let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        guard let mp4Data = try? Data(contentsOf: compressed.fileURL), !mp4Data.isEmpty,
              let saved = BearyDraftImageStore.saveDiaryVideo(data: mp4Data, posterData: compressed.posterData, forAccount: accountId),
              let posterImage = UIImage(data: compressed.posterData) else {
            try? FileManager.default.removeItem(at: compressed.fileURL)
            showToast(message: NSLocalizedString("composer.video.save_failed", comment: ""))
            return
        }
        try? FileManager.default.removeItem(at: compressed.fileURL)
        let item = createVideoItem(
            duration: Int(compressed.duration.rounded()), width: compressed.width, height: compressed.height,
            posterImage: posterImage, localFile: saved.videoFile, posterFile: saved.posterFile,
            serverKey: nil, posterKey: nil, uploading: true, failed: false)
        setVideoItem(item)
        startVideoUpload(for: item)
        scheduleDraftSave()
        updatePublishState()
    }

    /// 原图产物落盘（草稿图片目录，整文件拷、不读进内存）后建视频项、
    /// 起分片上传；落盘失败按保存失败处理。直通 tmp 文件与源 tmp 文件
    /// 处理完即删。
    func finishPickedOriginalVideo(original: BearyOriginalVideo, sourceURL: URL) {
        let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        defer {
            try? FileManager.default.removeItem(at: original.fileURL)
            try? FileManager.default.removeItem(at: sourceURL)
        }
        guard let saved = BearyDraftImageStore.saveDiaryVideoOriginalFile(sourceURL: original.fileURL, posterData: original.posterData, fileExtension: original.fileExtension, forAccount: accountId),
              let posterImage = UIImage(data: original.posterData) else {
            showToast(message: NSLocalizedString("composer.video.save_failed", comment: ""))
            return
        }
        let item = createVideoItem(
            duration: Int(original.duration.rounded()), width: original.width, height: original.height,
            posterImage: posterImage, localFile: saved.videoFile, posterFile: saved.posterFile,
            serverKey: nil, posterKey: nil, uploading: true, failed: false,
            isOriginal: true, fileSize: original.fileSize, mimeType: original.mimeType)
        setVideoItem(item)
        startVideoUpload(for: item)
        scheduleDraftSave()
        updatePublishState()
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
        posterView.isAccessibilityElement = true
        posterView.accessibilityLabel = NSLocalizedString("composer.video.poster", comment: "")
        let durationLabel = UILabel()
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        durationLabel.font = BearyDynamicType.secondaryFont()
        durationLabel.adjustsFontForContentSizeCategory = true
        durationLabel.textColor = BearyColors.ink
        durationLabel.text = BearyVideoDiary.formattedDuration(TimeInterval(duration))
        let statusLabel = UILabel()
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = BearyDynamicType.captionFont()
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = BearyColors.gray
        statusLabel.isHidden = true
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        let retryButton = BearyHit44Button(type: .system)
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.setTitle(NSLocalizedString("composer.video.retry", comment: ""), for: .normal)
        retryButton.setTitleColor(BearyColors.ink, for: .normal)
        retryButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        retryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        retryButton.accessibilityLabel = NSLocalizedString("composer.video.retry", comment: "")
        retryButton.addTarget(self, action: #selector(didTapVideoRetry), for: .touchUpInside)
        retryButton.bearyAddPressFeedback()
        retryButton.isHidden = true
        let removeButton = BearyHit44Button(type: .system)
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        removeButton.setTitle(NSLocalizedString("composer.video.remove", comment: ""), for: .normal)
        removeButton.setTitleColor(BearyColors.ink, for: .normal)
        removeButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        removeButton.titleLabel?.adjustsFontForContentSizeCategory = true
        removeButton.accessibilityLabel = NSLocalizedString("composer.video.remove", comment: "")
        removeButton.addTarget(self, action: #selector(didTapVideoRemove), for: .touchUpInside)
        removeButton.bearyAddPressFeedback()
        let textStack = UIStackView(arrangedSubviews: [durationLabel, statusLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = BearySpace.xs
        textStack.alignment = .leading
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
            posterView.widthAnchor.constraint(equalToConstant: BearyImageStrip.height * 4 / 9),
            posterView.heightAnchor.constraint(equalToConstant: BearyImageStrip.height / 4),
        ])
        return item
    }

    /// 换视频项：旧行视图撤下、新行视图装进 videoRowView；nil 即整行隐藏。
    func setVideoItem(_ item: ComposerVideoItem?) {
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
            videoRowView.addArrangedSubview(item.removeButton)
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

    /// 删视频：取消在途上传、删本地 mp4 与封面、行撤下、重存草稿。
    /// 服务端孤 key 残留与图片同款已知可接受项，不调服务端删。
    func removeVideoItem() {
        guard let item = videoItem else { return }
        // 编辑态移除即记下（setupEditContent 二次回填不再加回原视频）。
        if isEditMode {
            editVideoRemoved = true
        }
        cancelVideoUpload(for: item, abortServerSession: true)
        BearyDraftImageStore.deleteDiaryVideo(videoFile: item.localFile, posterFile: item.posterFile, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
        setVideoItem(nil)
        scheduleDraftSave()
        updatePublishState()
    }

    @objc func didTapVideoRemove() {
        removeVideoItem()
    }

    /// 视频重试：本地文件还在即重传；文件不在（已被清掉）即移除该项。
    @objc func didTapVideoRetry() {
        guard let item = videoItem else { return }
        guard item.localFile != nil else {
            removeVideoItem()
            return
        }
        startVideoUpload(for: item)
    }

    /// 视频上传令牌（仿 issueUploadToken）：代次 +1 并绑定当前鉴权账号，
    /// 读盘＋base64 期间删视频作废令牌后不起传。
    func issueVideoUploadToken(for item: ComposerVideoItem) -> (generation: Int, accountId: Int?) {
        let accountId = BearyAPI.shared.authAccountId
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        item.uploadGeneration += 1
        item.uploadAccountId = accountId
        return (item.uploadGeneration, accountId)
    }

    /// 视频上传：读盘＋base64 走 imagePrepQueue（与图片上传同款后台队列），
    /// 起传门控与回包认领仿 uploadPrepared（令牌代次＋发起账号双校验；
    /// 删视频／切号后过期回包一律丢弃，不回写 key）。
    func startVideoUpload(for item: ComposerVideoItem) {
        let token = issueVideoUploadToken(for: item)
        let accountId = token.accountId
        markVideoUploading(item)
        updatePublishState()
        if item.isOriginal {
            startOriginalVideoUpload(for: item, token: token)
            return
        }
        imagePrepQueue.async { [weak self, weak item] in
            guard let self = self, let item = item else { return }
            guard let localFile = item.localFile, let posterFile = item.posterFile,
                  let mp4Data = BearyDraftImageStore.diaryVideoData(for: localFile, accountId: accountId),
                  let posterData = BearyDraftImageStore.diaryVideoData(for: posterFile, accountId: accountId),
                  !mp4Data.isEmpty, !posterData.isEmpty else {
                DispatchQueue.main.async {
                    self.markVideoFailed(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                }
                return
            }
            let dataUrl = BearyImagePrep.dataURL(mp4Data, mimeType: "video/mp4")
            let posterUrl = BearyImagePrep.dataURL(posterData)
            self.uploadStateLock.lock()
            guard token.generation == item.uploadGeneration,
                  token.accountId == nil || BearyAPI.shared.authAccountId == token.accountId else {
                self.uploadStateLock.unlock()
                if token.generation == item.uploadGeneration {
                    DispatchQueue.main.async {
                        self.markVideoFailed(item)
                        self.saveDraftNow()
                        self.updatePublishState()
                    }
                }
                return
            }
            let uploadGeneration = token.generation
            item.uploadTask = BearyAPI.shared.uploadVideo(dataUrl: dataUrl, poster: posterUrl, duration: item.duration, width: item.width, height: item.height) { [weak self, weak item] result in
                DispatchQueue.main.async {
                    guard let self = self, let item = item else { return }
                    guard self.videoItem === item, uploadGeneration == item.uploadGeneration else { return }
                    self.uploadStateLock.lock()
                    item.uploadTask = nil
                    self.uploadStateLock.unlock()
                    switch result {
                    case .success(let resp):
                        if let key = resp.key, let posterKey = resp.posterKey {
                            item.serverKey = key
                            item.posterKey = posterKey
                            self.markVideoUploaded(item)
                            self.scheduleDraftSave()
                            self.updatePublishState()
                        } else {
                            self.markVideoFailed(item)
                            self.saveDraftNow()
                            self.updatePublishState()
                        }
                    case .failure(let error):
                        // 失败只留视频行失败态、不弹全局框（见 markVideoFailed）。
                        self.markVideoFailed(item)
                        self.saveDraftNow()
                        self.updatePublishState()
                    }
                }
            }
            self.uploadStateLock.unlock()
        }
    }

    /// 原图分片上传：按片流式读盘、不整文件进内存；每确认一片即把续传态
    /// 写回草稿（杀 App 后从下一片续传，etag 一起带回）；取消／切号由代次
    /// 门控（见 startVideoUpload 的令牌口径）。分片会话不存在时报
    /// unavailable，按失败态留行重试，不静默降级 720p。
    func startOriginalVideoUpload(for item: ComposerVideoItem, token: (generation: Int, accountId: Int?)) {
        guard let localFile = item.localFile, let posterFile = item.posterFile,
              let mimeType = item.mimeType, item.fileSize > 0 else {
            markVideoFailed(item)
            saveDraftNow()
            updatePublishState()
            return
        }
        let accountId = token.accountId
        guard let fileURL = BearyDraftImageStore.diaryVideoFileURL(for: localFile, accountId: accountId),
              let posterData = BearyDraftImageStore.diaryVideoData(for: posterFile, accountId: accountId),
              !posterData.isEmpty else {
            markVideoFailed(item)
            saveDraftNow()
            updatePublishState()
            return
        }
        let resume = BearyVideoChunkedUpload.ResumeState(
            uploadId: item.uploadId, nextPartIndex: item.nextPartIndex,
            partSize: item.partSize, totalParts: item.totalParts,
            etags: item.partEtags)
        BearyVideoChunkedUpload.upload(
            fileURL: fileURL, mimeType: mimeType, duration: item.duration,
            width: item.width, height: item.height, fileSize: item.fileSize,
            posterData: posterData, resume: resume,
            progress: { [weak self, weak item] sent, total in
                guard let self = self, let item = item else { return }
                DispatchQueue.main.async {
                    guard self.videoItem === item else { return }
                    let percent = total > 0 ? Int((Double(sent) / Double(total) * 100).rounded()) : 0
                    item.statusLabel.text = String(format: NSLocalizedString("composer.video.uploading_percent", comment: ""), percent)
                }
            },
            onResumeState: { [weak self, weak item] state in
                guard let self = self, let item = item else { return }
                // 续传态写回走主线程（scheduleDraftSave 用 Timer）；
                // 防抖保存若没赶上杀 App，至多重发几片（片上传幂等）。
                DispatchQueue.main.async {
                    guard self.videoItem === item else { return }
                    item.uploadId = state.uploadId
                    item.nextPartIndex = state.nextPartIndex
                    item.partSize = state.partSize
                    item.totalParts = state.totalParts
                    item.partEtags = state.etags
                    self.scheduleDraftSave()
                }
            },
            onTask: { [weak self, weak item] task in
                guard let self = self, let item = item else { return }
                self.uploadStateLock.lock()
                item.uploadTask = task
                self.uploadStateLock.unlock()
            },
            isCancelled: { [weak self, weak item] in
                guard let self = self, let item = item else { return true }
                self.uploadStateLock.lock()
                defer { self.uploadStateLock.unlock() }
                return token.generation != item.uploadGeneration
            },
            completion: { [weak self, weak item] result in
                guard let self = self, let item = item else { return }
                guard self.videoItem === item, token.generation == item.uploadGeneration else { return }
                self.uploadStateLock.lock()
                item.uploadTask = nil
                self.uploadStateLock.unlock()
                switch result {
                case .success(let resp):
                    item.serverKey = resp.key
                    item.posterKey = resp.posterKey
                    self.markVideoUploaded(item)
                    self.scheduleDraftSave()
                    self.updatePublishState()
                case .failure(let error):
                    if case .unavailable = error {
                        self.showToast(message: NSLocalizedString("composer.video.original_unavailable", comment: ""))
                    }
                    self.markVideoFailed(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                }
            })
    }

    /// 取消在途视频上传：cancel 任务＋代次 +1（迟到回包由代次守卫丢弃）
    /// ＋清任务句柄与发起账号（与 cancelUpload 同款口径）。
    /// abortServerSession=true 时同时调服务端 abort 清掉分片会话
    /// （只用于视频真的不要了：删视频行、或换片后旧会话已无主；
    /// 切篇／重置时不 abort——草稿仍留着续传态，回来还能续传，
    /// 服务端 7 天未完成自动清理）。
    func cancelVideoUpload(for item: ComposerVideoItem, abortServerSession: Bool = false) {
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        item.uploadTask?.cancel()
        item.uploadTask = nil
        item.uploadGeneration += 1
        item.uploadAccountId = nil
        if abortServerSession, item.isOriginal, let uploadId = item.uploadId,
           !uploadId.isEmpty, item.serverKey == nil {
            BearyVideoChunkedUpload.abort(uploadId: uploadId)
        }
    }

    func markVideoUploading(_ item: ComposerVideoItem) {
        item.uploading = true
        item.failed = false
        item.statusLabel.text = NSLocalizedString("composer.video.uploading", comment: "")
        item.statusLabel.isHidden = false
        item.spinner.startAnimating()
        item.retryButton.isHidden = true
    }

    func markVideoUploaded(_ item: ComposerVideoItem) {
        item.uploading = false
        item.failed = false
        item.statusLabel.text = nil
        item.statusLabel.isHidden = true
        item.spinner.stopAnimating()
        item.retryButton.isHidden = true
    }

    func markVideoFailed(_ item: ComposerVideoItem) {
        item.uploading = false
        item.failed = true
        item.statusLabel.text = NSLocalizedString("composer.video.upload_failed", comment: "")
        item.statusLabel.isHidden = false
        item.spinner.stopAnimating()
        item.retryButton.isHidden = false
    }

    /// 发布门（仿 hasFailedImage 口径）：有失败视频时拦截不发。
    func hasFailedVideo() -> Bool {
        return videoItem?.failed == true
    }

    /// 发布门：视频上传中时拦截不发（视频不走发布中心后台上传，
    /// 须等传完再发；图片上传中仍可发、由发布中心后台续传）。
    func hasVideoUploading() -> Bool {
        return videoItem?.uploading == true
    }

    /// 已上传完的视频载荷（供新建快照／编辑 PUT）；上传中／失败／无视频
    /// 时为 nil（调用方按无视频处理，发布门已先拦住上传中／失败态）。
    func uploadedVideo() -> EntryVideo? {
        guard let item = videoItem, !item.failed, !item.uploading,
              let key = item.serverKey, let posterKey = item.posterKey else { return nil }
        return EntryVideo(key: key, posterKey: posterKey, duration: item.duration)
    }

    /// 视频本地文件名（发布成功后随草稿一起清，见 PublishSnapshot.videoLocalFiles）。
    func videoLocalFiles() -> [String] {
        guard let item = videoItem else { return [] }
        return [item.localFile, item.posterFile].compactMap { $0 }
    }

    /// 草稿视频恢复：有 serverKey 即已传、有 localFile 即待传（恢复后
    /// 自动续传）；本地文件不在时按失败态留行，点重试可重选，不静默丢视频。
    /// 封面不在时：已上传项凭服务端 poster_key 走远程封面；待传项无封面
    /// 即丢（本地文件已不在，无法续传）。
    func restoreVideoItem(from draftVideo: BearyDraftVideoItem, accountId: Int?) {
        // 旧项先取消在途上传（其回包由 videoItem 身份守卫丢弃，不回写新项）。
        // 旧会话只在与新草稿不是同一个上传时 abort——同 uploadId 时新项
        // 还要凭它续传，abort 会把续传路断掉。
        if let old = videoItem {
            cancelVideoUpload(for: old, abortServerSession: old.uploadId != draftVideo.uploadId)
        }
        guard let duration = draftVideo.duration else { return }
        let posterImage: UIImage?
        if let posterFile = draftVideo.posterFile {
            posterImage = BearyDraftImageStore.diaryVideoPosterImage(for: posterFile, accountId: accountId)
        } else {
            posterImage = nil
        }
        guard let posterImage = posterImage else {
            if draftVideo.serverKey != nil, let posterKey = draftVideo.posterKey {
                let item = createVideoItem(duration: duration, width: draftVideo.width ?? 0, height: draftVideo.height ?? 0, posterImage: nil, localFile: nil, posterFile: nil, serverKey: draftVideo.serverKey, posterKey: posterKey, uploading: false, failed: false)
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
        setVideoItem(item)
        if draftVideo.serverKey != nil {
            markVideoUploaded(item)
        } else if draftVideo.state == .failed || draftVideo.localFile == nil {
            markVideoFailed(item)
        } else {
            startVideoUpload(for: item)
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

    // ===== 语音日记（录音＋导入＋播放，不转录；见 BearyVoiceDiary.swift）=====


    /// 语音行：视频行之后、内容栈内（无录音时隐藏、不占位）。
    /// 行内只有已录完的播放行（黑圆播放钮＋录音名＋进度条＋左右时长）
    /// ＋移除；录音中的录音条不在这里，贴在工具栏下方
    /// （见 voiceRecordingBarContainer 与 setVoiceRecordingBarVisible）。
    func buildVoiceRow() {
        voiceRowView.axis = .horizontal
        voiceRowView.spacing = BearySpace.sm
        voiceRowView.alignment = .center
        voiceRowView.translatesAutoresizingMaskIntoConstraints = false
        voiceRowView.isHidden = true
        contentStack.addArrangedSubview(voiceRowView)
    }

    /// 语音行显隐：有录音项才显示；行高由内容撑起，不另钉高约束。
    func refreshVoiceRowVisibility() {
        let shouldShow = voiceItem != nil
        guard voiceRowView.isHidden == shouldShow else { return }
        voiceRowView.isHidden = !shouldShow
        updateTextViewHeight()
        updatePreferredContentSize()
    }

    /// 录音条（工具栏下方）显隐：显示时工具栏底锚从键盘顶换到录音条顶，
    /// 工具栏整体上移一行、录音条贴在工具栏下方（底锚键盘顶，随键盘走）；
    /// 隐藏时换回。进出跟 BearyMotion.normal 走，不跳变。
    func setVoiceRecordingBarVisible(_ visible: Bool, animated: Bool = true) {
        guard voiceRecordingBarVisible != visible else { return }
        voiceRecordingBarVisible = visible
        if visible {
            voiceRecordingBarContainer.alpha = 0
            voiceRecordingBarContainer.isHidden = false
            toolbarBottomToKeyboardConstraint?.isActive = false
            toolbarBottomToSafeAreaConstraint?.isActive = false
            toolbarBottomToRecordingConstraint?.isActive = true
            voiceRecordingBarBottomToKeyboardConstraint?.isActive = true
        } else {
            toolbarBottomToRecordingConstraint?.isActive = false
            voiceRecordingBarBottomToKeyboardConstraint?.isActive = false
            toolbarBottomToKeyboardConstraint?.isActive = true
            toolbarBottomToSafeAreaConstraint?.isActive = false
        }
        let apply = {
            self.voiceRecordingBarContainer.alpha = visible ? 1 : 0
            self.view.layoutIfNeeded()
        }
        if animated {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState], animations: apply, completion: { _ in
                if !visible {
                    self.voiceRecordingBarContainer.isHidden = true
                }
            })
        } else {
            apply()
            voiceRecordingBarContainer.isHidden = !visible
        }
    }

    /// 语音钮：发布中不接新录音；录音中不再接第二段；已有录音时不再接
    /// 第二段（toast 说明，不静默替换）。出 action sheet「录音／从文件导入」。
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
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: NSLocalizedString("composer.voice.record", comment: ""), style: .default) { [weak self] _ in
            self?.startVoiceRecording()
        })
        sheet.addAction(UIAlertAction(title: NSLocalizedString("composer.voice.import", comment: ""), style: .default) { [weak self] _ in
            self?.presentVoiceImportPicker()
        })
        sheet.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = voiceToolButton
            popover.sourceRect = voiceToolButton.bounds
        }
        present(sheet, animated: BearyMotion.animated(true))
    }

    /// 开始录音：先清旧录音行（失败重试也走这里重开），再起录音器；
    /// 权限被拒／起录失败由 onFinish 统一走 error 态＋toast。
    func startVoiceRecording() {
        voiceSuccessToken += 1
        voiceRecorder?.cancel()
        voiceRecorder = nil
        voiceRecordingView?.removeFromSuperview()
        voiceRecordingView = nil
        let recordingView = BearyVoiceRecordingView()
        recordingView.onDone = { [weak self] in self?.stopVoiceRecording() }
        recordingView.onRetry = { [weak self] in self?.startVoiceRecording() }
        voiceRecordingView = recordingView
        voiceRecordingBarContainer.addSubview(recordingView)
        NSLayoutConstraint.activate([
            recordingView.topAnchor.constraint(equalTo: voiceRecordingBarContainer.topAnchor),
            recordingView.leadingAnchor.constraint(equalTo: voiceRecordingBarContainer.leadingAnchor),
            recordingView.trailingAnchor.constraint(equalTo: voiceRecordingBarContainer.trailingAnchor),
            recordingView.bottomAnchor.constraint(equalTo: voiceRecordingBarContainer.bottomAnchor),
        ])
        recordingView.setState(.recording)
        setVoiceRecordingBarVisible(true)
        let recorder = BearyVoiceRecorder()
        recorder.onElapsed = { [weak self] elapsed, level in
            self?.voiceRecordingView?.updateElapsed(elapsed, level: level)
        }
        recorder.onFinish = { [weak self] result in
            self?.handleVoiceRecordFinish(result)
        }
        voiceRecorder = recorder
        recorder.start(accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
    }

    /// 停表：录音行先切 processing（转圈），录音器停表回调后再切
    /// success／error（见 handleVoiceRecordFinish）。
    func stopVoiceRecording() {
        voiceRecordingView?.setState(.processing)
        voiceRecorder?.stop()
    }

    /// 录音停表回调：成功即录音行亮对勾、0.6 秒后自动换成播放行
    /// （换行代次守卫：期间又开新录音时旧换行作废）；失败即录音行
    /// 切 error（红字＋重试）＋toast 说明原因，文件已由录音器清掉。
    func handleVoiceRecordFinish(_ result: Result<(voiceId: String, duration: Int), BearyVoiceRecorder.Failure>) {
        voiceRecorder = nil
        switch result {
        case .success(let (voiceId, duration)):
            voiceRecordingView?.setState(.success)
            let item = createVoiceItem(voiceId: voiceId, duration: duration, fileExtension: "m4a")
            let token = voiceSuccessToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self = self, token == self.voiceSuccessToken else { return }
                self.voiceRecordingView?.removeFromSuperview()
                self.voiceRecordingView = nil
                self.setVoiceRecordingBarVisible(false)
                if let item = item {
                    self.setVoiceItem(item)
                    self.scheduleDraftSave()
                } else {
                    self.showToast(message: NSLocalizedString("composer.voice.play_failed", comment: ""))
                    self.refreshVoiceRowVisibility()
                }
            }
        case .failure(let failure):
            voiceRecordingView?.setState(.error)
            showToast(message: NSLocalizedString(voiceFailureKey(failure), comment: ""))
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

    /// 从文件导入：系统文件选择器（只收音频，asCopy 拷进语音库；
    /// Voice Memos／文件 App 里的录音都能导进来）。
    func presentVoiceImportPicker() {
        voiceImportPickerActive = true
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.audio], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: BearyMotion.animated(true))
    }

    /// 导入落库：拷进语音库（新 voiceId，跟源文件扩展名），读不到时长
    /// 即当导入失败（文件删掉，不建项）；成功即建播放项、重存草稿。
    func handleImportedVoiceFile(url: URL) {
        let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        // 先判格式（文件选择器已只收音频，这里是第二道关：改了扩展名的
        // 非音频文件走到这里时给明确提示，不当成笼统的导入失败）。
        guard BearyVoiceStore.supportedExtensions.contains(url.pathExtension.lowercased()) else {
            showToast(message: NSLocalizedString("composer.voice.unsupported_format", comment: ""))
            return
        }
        guard let (voiceId, ext) = BearyVoiceStore.importAudio(from: url, accountId: accountId),
              let fileURL = BearyVoiceStore.fileURL(forVoiceId: voiceId, fileExtension: ext, accountId: accountId),
              let duration = BearyVoiceStore.duration(of: fileURL) else {
            showToast(message: NSLocalizedString("composer.voice.import_failed", comment: ""))
            return
        }
        guard let item = createVoiceItem(voiceId: voiceId, duration: Int(duration.rounded()), fileExtension: ext) else {
            BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)
            showToast(message: NSLocalizedString("composer.voice.import_failed", comment: ""))
            return
        }
        setVoiceItem(item)
        scheduleDraftSave()
    }

    /// 建语音项并把播放条＋移除钮装进 voiceRowView；文件不在或
    /// 播放条配不起来时返回 nil（调用方不建项、不留空行）。
    func createVoiceItem(voiceId: String, duration: Int, fileExtension: String) -> ComposerVoiceItem? {
        let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        guard let fileURL = BearyVoiceStore.fileURL(forVoiceId: voiceId, fileExtension: fileExtension, accountId: accountId) else { return nil }
        let playerView = BearyVoicePlayerView()
        guard playerView.configure(fileURL: fileURL, name: NSLocalizedString("composer.voice.default_name", comment: "")) else { return nil }
        let removeButton = BearyHit44Button(type: .system)
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        removeButton.setTitle(NSLocalizedString("composer.voice.remove", comment: ""), for: .normal)
        removeButton.setTitleColor(BearyColors.ink, for: .normal)
        removeButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        removeButton.titleLabel?.adjustsFontForContentSizeCategory = true
        removeButton.accessibilityLabel = NSLocalizedString("composer.voice.remove", comment: "")
        removeButton.addTarget(self, action: #selector(didTapVoiceRemove), for: .touchUpInside)
        removeButton.bearyAddPressFeedback()
        return ComposerVoiceItem(voiceId: voiceId, duration: duration, fileExtension: fileExtension, playerView: playerView, removeButton: removeButton)
    }

    /// 换语音项：旧行视图撤下、新行视图装进 voiceRowView；nil 即整行隐藏。
    /// 录音中换项不碰录音器（录音行与播放行不同时出现，见 refreshVoiceRowVisibility）。
    func setVoiceItem(_ item: ComposerVoiceItem?) {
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
        }
        refreshVoiceRowVisibility()
    }

    /// 删录音：编辑态只记移除（文件等 PUT 成功后删，见 commitVoiceEdit——
    /// 语音只存本地、无服务端备份，未保存的移除不删文件）；新建态删
    /// 草稿期文件、行撤下、重存草稿。
    func removeVoiceItem() {
        guard let item = voiceItem else { return }
        if isEditMode {
            editVoiceRemoved = true
        } else {
            BearyVoiceStore.deleteVoiceId(item.voiceId, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId)
        }
        setVoiceItem(nil)
        scheduleDraftSave()
        updatePublishState()
    }

    @objc func didTapVoiceRemove() {
        removeVoiceItem()
    }

    /// 草稿录音恢复：语音库里文件在才建项（文件不在即不建项、不留空行；
    /// 录音只存本地、无服务端备份，丢了无法续传）。切篇恢复先停在途
    /// 录音（与视频恢复先取消在途上传同款）：旧录音不带进新篇，
    /// 录音器也不再往新篇回写；录音条一并收回。
    func restoreVoiceItem(from draftVoice: BearyDraftVoiceItem, accountId: Int?) {
        voiceRecorder?.cancel()
        voiceRecorder = nil
        voiceRecordingView?.removeFromSuperview()
        voiceRecordingView = nil
        setVoiceRecordingBarVisible(false)
        guard let item = createVoiceItem(voiceId: draftVoice.voiceId, duration: draftVoice.duration, fileExtension: draftVoice.fileExtension) else { return }
        setVoiceItem(item)
    }

    /// 编辑回填录音：原篇在语音库里有文件即建项（voiceId 记 sanitized
    /// entryId，与已归属的文件名一致；无录音时不行，调用方先清旧项）。
    func fillVoiceItemFromEntry(_ entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty,
              let url = BearyVoiceStore.audioURL(forEntryId: entryId, accountId: composerOriginAccountId ?? BearyDraftStore.currentAccountId),
              let duration = BearyVoiceStore.duration(of: url) else { return }
        guard let item = createVoiceItem(voiceId: BearyVoiceStore.sanitizedId(entryId), duration: Int(duration.rounded()), fileExtension: url.pathExtension) else { return }
        setVoiceItem(item)
    }

    /// 编辑态录音落盘（PUT 成功后调）：新录音改名 entryId、移除即删文件；
    /// 无改动时不动；只写本地，不动服务端。
    func commitVoiceEdit(entryId: String) {
        let accountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
        defer { editVoiceRemoved = false }
        if let item = voiceItem {
            let target = BearyVoiceStore.sanitizedId(entryId)
            if item.voiceId != target {
                BearyVoiceStore.adopt(voiceId: item.voiceId, toEntryId: entryId, accountId: accountId)
                item.voiceId = target
            }
            return
        }
        if editVoiceRemoved {
            BearyVoiceStore.deleteVoice(forEntryId: entryId, accountId: accountId)
        }
    }

    // MARK: - UIDocumentPickerDelegate


    /// 文件选择器回包：语音导入与附件共用同一 delegate（两边各一个同名实现会编译红），
    /// 按 voiceImportPickerActive 分流——语音只取首个（asCopy 临时拷贝进语音库），
    /// 附件逐个入库（asCopy 临时拷贝直接搬进草稿目录，不读安全域）。
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        controller.dismiss(animated: BearyMotion.animated(true))
        if voiceImportPickerActive {
            voiceImportPickerActive = false
            guard let url = urls.first else { return }
            handleImportedVoiceFile(url: url)
            return
        }
        for url in urls {
            addAttachmentFile(url: url)
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        voiceImportPickerActive = false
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
