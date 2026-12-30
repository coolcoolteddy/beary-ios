import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText
import Mantis

// O-2 拆分：编辑器裁剪与上传画质（自 BearyComposerViewController.swift 纯搬移，零行为变化）

extension BearyComposerViewController {

    // MARK: - 裁剪调整（C11：点缩略图主体进页；确认替换、取消不动）

    func presentCropEditor(for item: ComposerImageItem, source: UIImage) {
        // 磁盘读图是异步的：回到主线程时若已有弹窗在上（草稿箱等），不再叠页。
        guard presentedViewController == nil, let scope = currentPickerPreviewScope(),
              imageItems.contains(where: { $0 === item }) else { return }
        item.cropRevision &+= 1
        let revision = item.cropRevision
        // Mantis 裁剪（3.1.1）：自由比例、可拖动，比例钮由库自带（原图／1:1／
        // 3:2／4:3／16:9 等）；确认先退场再回调；回调体（applyCroppedImage）未动。
        // 新写与编辑日记同走本入口（isEditMode 只区分标题与发布文案），一次改完。
        // 裁剪保原图（原画质定版）：有 .orig 时以原图字节全分辨率
        // 进裁剪器，不拿 1600px 预览图裁——裁完仍是原像素口径。
        // 原图读不出才用调用方给的预览图（旧草稿无 .orig 时）。
        var cropSource = source
        if let originalFile = item.originalFile,
           let originalData = BearyDraftImageStore.originalData(for: originalFile),
           let originalImage = UIImage(data: originalData) {
            cropSource = originalImage
        }
        let cropVC = BearyMantisCrop.makeFreeCropViewController(image: cropSource)
        let stillAspectRatio = cropSource.size.height > 0
            ? cropSource.size.width / cropSource.size.height : 0
        let handler = BearyMantisCropHandler(onCrop: { _ in },
            onCropDetailed: { [weak self, weak item] cropped, cropInfo, transformation in
            guard let self = self, let item = item, self.acceptsCrop(item, scope: scope, revision: revision) else { return }
            let isLive = item.liveVideoData != nil || item.liveVideoKey != nil || item.liveVideoFile != nil
            guard isLive else {
                self.applyCroppedImage(cropped, to: item, scope: scope, revision: revision)
                return
            }
            // 实况同裁（2026-12-19 Li 定）：本地有配对视频字节且裁剪
            // 无旋转／翻转／透视时，同一裁剪框套到视频逐帧裁、裁后
            // 仍是实况，不再弹变静态确认。本地无字节（只有远程
            // liveVideoKey）、变换保不住、或导出校验不过时，回落
            // 既有口径：先弹确认，确认才变静态落裁、取消不动。
            guard let normalizedRect = Self.normalizedCropRect(
                    cropInfo: cropInfo, transformation: transformation) else {
                self.presentLiveCropStaticConfirm(cropped: cropped, item: item, scope: scope, revision: revision)
                return
            }
            let liveData = item.liveVideoData
            let liveFile = item.liveVideoFile
            let liveKey = item.liveVideoKey
            let accountId = BearyDraftStore.currentAccountId
            // 导出期间标忙（转圈＋上传中态）：点图裁剪入口凭
            // uploading 拦二次裁剪，删图由下方身份守卫丢弃结果。
            self.markUploading(item)
            self.imagePrepQueue.async { [weak self, weak item] in
                let sourceData = liveData
                    ?? liveFile.flatMap {
                        BearyDraftImageStore.videoData(for: $0, accountId: accountId)
                    }
                    ?? liveKey.flatMap { BearyCloudKitSync.localMediaData(forKey: $0) }
                let croppedVideoData = sourceData.flatMap {
                    BearyLivePhoto.croppedVideoData(
                        $0, normalizedRect: normalizedRect,
                        stillAspectRatio: stillAspectRatio)
                }
                DispatchQueue.main.async {
                    guard let self = self, let item = item,
                          self.acceptsCrop(item, scope: scope, revision: revision) else { return }
                    self.markUploadIdle(item)
                    if let croppedVideoData = croppedVideoData {
                        self.applyCroppedImage(
                            cropped, to: item, scope: scope, revision: revision, croppedLiveVideoData: croppedVideoData)
                    } else {
                        self.presentLiveCropStaticConfirm(cropped: cropped, item: item, scope: scope, revision: revision)
                    }
                }
            }
        }, onFinished: { [weak self] in
            self?.mantisCropHandler = nil
        })
        mantisCropHandler = handler
        cropVC.delegate = handler
        present(cropVC, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    /// 实况裁剪回落确认（既有口径）：裁后只剩静态帧、动效移除，
    /// 用户确认才落裁剪，取消则原图原样不动。
    func presentLiveCropStaticConfirm(cropped: UIImage, item: ComposerImageItem, scope: BearyPickerPreviewScope, revision: UInt64) {
        guard acceptsCrop(item, scope: scope, revision: revision) else { return }
        BearyConfirmSheet.show(from: self,
            title: NSLocalizedString("composer.crop.livephoto_title", comment: ""),
            message: NSLocalizedString("composer.crop.livephoto_message", comment: ""),
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.crop.continue", comment: ""), style: .default) { [weak self, weak item] in
                    guard let self = self, let item = item, self.acceptsCrop(item, scope: scope, revision: revision) else { return }
                    self.applyCroppedImage(cropped, to: item, scope: scope, revision: revision)
                },
                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
            ])
    }

    /// Mantis 裁剪框 → 显示空间归一化矩形（cropRegion 四角本就是
    /// 0–1 归一化坐标）。有旋转／翻转／透视时四角不再是轴对齐
    /// 矩形、同裁映射保不住，返回 nil 回落变静态确认。
    static func normalizedCropRect(cropInfo: CropInfo,
                                   transformation: Transformation) -> CGRect? {
        let rotation = abs(transformation.rotation)
            .truncatingRemainder(dividingBy: 2 * .pi)
        let infoRotation = abs(cropInfo.rotation)
            .truncatingRemainder(dividingBy: 2 * .pi)
        guard rotation < 0.001 || rotation > 2 * .pi - 0.001,
              infoRotation < 0.001 || infoRotation > 2 * .pi - 0.001,
              !transformation.horizontallyFlipped,
              !transformation.verticallyFlipped,
              abs(transformation.horizontalSkewDegrees) < 0.001,
              abs(transformation.verticalSkewDegrees) < 0.001,
              abs(cropInfo.horizontalSkewDegrees) < 0.001,
              abs(cropInfo.verticalSkewDegrees) < 0.001 else { return nil }
        let region = cropInfo.cropRegion
        let points = [region.topLeft, region.topRight,
                      region.bottomLeft, region.bottomRight]
        guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        // 轴对齐校验：上边两角同高、下边两角同高、左边两角同宽。
        guard abs(region.topLeft.y - region.topRight.y) < 0.01,
              abs(region.bottomLeft.y - region.bottomRight.y) < 0.01,
              abs(region.topLeft.x - region.bottomLeft.x) < 0.01,
              abs(region.topRight.x - region.bottomRight.x) < 0.01 else { return nil }
        let minX = points.map { $0.x }.min() ?? 0
        let maxX = points.map { $0.x }.max() ?? 0
        let minY = points.map { $0.y }.min() ?? 0
        let maxY = points.map { $0.y }.max() ?? 0
        guard maxX > minX, maxY > minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// 确认裁剪：先在后台编一次码（失败则原图原样不动、只 toast），成功后才替换预览、
    /// 清掉旧 key（旧 key 指向未裁剪原图，不可复用；孤 key 残留与移除同款已知可接受）、
    /// 删旧本地对、落盘新图、走与选图同一份 uploadPrepared 上传；取消则全程不碰原项。
    /// 编辑模式同款：新 key 进 uploadedImageKeys，保存走 PUT，不碰草稿流。
    /// croppedLiveVideoData 非空即实况同裁产物：静图与视频一起
    /// 替换、liveVideoKey 清掉待重传（旧 key 指向未裁视频），
    /// 新 mov 与新静图同 stem 落盘；为空走既有纯静态口径。
    private func acceptsCrop(_ item: ComposerImageItem, scope: BearyPickerPreviewScope, revision: UInt64) -> Bool {
        scope == currentPickerPreviewScope(allowBusyCompletion: true)
            && item.cropRevision == revision && imageItems.contains(where: { $0 === item })
    }

    func applyCroppedImage(_ cropped: UIImage, to item: ComposerImageItem,
                           scope: BearyPickerPreviewScope, revision: UInt64, croppedLiveVideoData: Data? = nil) {
        guard acceptsCrop(item, scope: scope, revision: revision) else { return }
        let clearTicket = scope.localMutationTicket
        var stillThere = false
        for existing in imageItems {
            if existing === item {
                stillThere = true
            }
        }
        if !stillThere { return }
        let oldName = item.localFile
        // A6：裁剪确认时固定账号与草稿 ID——后台落盘、删旧对与回填一律用这份身份。
        let pickAccountId = BearyDraftStore.currentAccountId
        let pickDraftId = currentDraftId
        imagePrepQueue.async { [weak self, weak item] in
            // 裁剪保原图：原图档裁剪产物按原像素无损 PNG 落盘
            // （不缩边、不 JPEG 二次压缩），同一份字节既作本地
            // 静图也作 .orig；用户主动选省空间档时按压缩口径
            // 编码、不存 .orig。缩略图仍可降（480px）。
            let cropWantsOriginal = BearyUploadQuality.current == .original
            let croppedFullData: Data? = cropWantsOriginal
                ? cropped.pngData()
                : BearyImagePrep.jpegData(cropped, maxSide: 1600, quality: 0.92)?.data
            guard let fullData = croppedFullData,
                  let thumb = BearyImagePrep.thumbData(cropped, maxSide: 480) else {
                DispatchQueue.main.async {
                    self?.showToast(message: NSLocalizedString("composer.crop_save_failed", comment: ""))
                }
                return
            }
            guard let result = BearyLocalClearDurableState.withLocalMutation(clearTicket, {
                let saved = BearyDraftImageStore.save(fullData: fullData, thumbData: thumb, forAccount: pickAccountId)
                // .orig 与静图同字节同账号桶；写失败则整次裁剪按失败
                // 处理（下方 savedOriginal 为 nil 时不替换旧图）。
                let savedOriginal = cropWantsOriginal
                    ? saved.flatMap { BearyDraftImageStore.saveOriginal(data: fullData, forStill: $0, accountId: pickAccountId) }
                    : nil
                if cropWantsOriginal, savedOriginal == nil, let saved = saved {
                    BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                }
                // 同裁视频与新静图同 stem 落盘（捕获账号版）；写失败
                // 整次裁剪按失败处理，不留静图已裁、视频还是旧帧的
                // 对不上实况（下方 savedVideoFile 为 nil 时不替换）。
                let savedVideoFile = croppedLiveVideoData.flatMap { videoData in
                    saved.flatMap {
                        BearyDraftImageStore.saveVideo(
                            data: videoData, forStill: $0, accountId: pickAccountId)
                    }
                }
                if croppedLiveVideoData != nil, savedVideoFile == nil, let saved = saved {
                    BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                }
                return (saved, savedOriginal, savedVideoFile)
            }) else { return }
            let (saved, savedOriginal, savedVideoFile) = result
            DispatchQueue.main.async {
                guard let self = self, let item = item, self.acceptsCrop(item, scope: scope, revision: revision) else {
                    if let saved { Self.discardPickerPair(saved, accountId: pickAccountId, scope: scope) }
                    return
                }
                var stillThere = false
                for existing in self.imageItems {
                    if existing === item {
                        stillThere = true
                    }
                }
                if !stillThere {
                    if let saved = saved {
                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                    }
                    return
                }
                if let saved = saved, !cropWantsOriginal || savedOriginal != nil,
                   croppedLiveVideoData == nil || savedVideoFile != nil {
                    // A6：回填只认裁剪时固定的身份——切号/切篇后不把新图引用写进别的草稿，
                    // 本次临时文件直接清理（旧图、旧 key、旧预览一律不动）。
                    if BearyDraftStore.currentAccountId != pickAccountId || (pickDraftId != nil && self.currentDraftId != pickDraftId) {
                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                        return
                    }
                    // 落盘成功才替换预览、清旧 key、删旧本地对（旧 key 指向未裁剪
                    // 原图，不可复用；孤 key 残留与移除同款已知可接受）。
                    // 纯静态裁剪丢实况：帧已变，旧视频不再对应新帧，
                    // 继续带旧视频会播出与静态帧对不上的实况，故字段
                    // 同清、裁后按纯静态重传。同裁产物则换上新视频
                    // （内存字节＋同 stem 文件）、只清旧 liveVideoKey
                    // 待重传，发布组装凭 liveVideoData／File 重新
                    // 哈希引用，与新选实况同一条路（同步／导出兼容）。
                    // B1：旧待传视频文件随旧本地对一起删（deletePair
                    // 按同 stem 删 mov，见 BearyDraftImageStore）。
                    item.imageView.image = cropped
                    item.key = nil
                    item.liveVideoData = croppedLiveVideoData
                    item.liveVideoKey = nil
                    item.liveVideoFile = savedVideoFile
                    item.liveVideoMissing = false
                    item.failed = false
                    item.localFile = saved
                    // 裁剪产物即新原图（全像素 PNG，见上）：方式定
                    // 原图、原图引用指向新 .orig，发布原样发这份。
                    item.uploadMode = cropWantsOriginal ? .original : .compressed
                    item.originalFile = savedOriginal
                    item.originalBytes = cropWantsOriginal ? fullData.count : nil
                    item.originalOversize = false
                    item.fellBackFromOriginal = false
                    if let oldName = oldName, oldName != saved {
                        // P2-11：旧图走后台队列删（新图已替换进 imageItems，
                        // 随后 saveDraftNow 按替换后状态落盘）。
                        BearyDraftImageStore.deletePairsIfUnreferencedAsync([oldName], excludingDraftId: self.currentDraftId, forAccount: self.composerOriginAccountId ?? BearyDraftStore.currentAccountId, clearTicket: clearTicket)
                    }
                } else {
                    // P1-19：落盘失败时旧文件、旧 key、旧预览一律不动，只 toast，
                    // 不删原图、不走上传——失败的裁剪不丢原图。
                    self.showToast(message: NSLocalizedString("composer.crop_save_failed", comment: ""))
                    return
                }
                // 媒体迁移片4：裁剪只换本地文件，新建／编辑都不
                // 预上传；保存／发布时统一本地组装＋transport。
                // 作废在途旧任务代次，旧回包不回写旧 key 盖裁剪。
                self.cancelUpload(for: item)
                self.markUploadIdle(item)
                self.saveDraftNow()
                self.updatePublishState()
            }
        }
    }

    @objc func didTapAddImage() {
        guard presentedViewController == nil, !isPublishOriginMismatch() else { return }
        let presentation = currentVideoPickerPresentation(includeLocalPreviewScope: true)
        guard presentation.localPreviewScope != nil else { return }

        // 旧篇即使超过九图也不裁减。图满时只收一段视频，两个名额都满时不开选择器。
        let capacity = albumPickerCapacity
        guard let selection = capacity.selection else {
            showToast(message: NSLocalizedString("timeline.toast.max_images", comment: ""))
            return
        }
        var config = PHPickerConfiguration()
        config.selectionLimit = selection.limit
        switch selection.filter {
        case .videos: config.filter = .videos
        case .photos: config.filter = .any(of: [.images, .livePhotos])
        case .mixed: config.filter = .any(of: [.images, .livePhotos, .videos])
        }
        config.selection = .ordered
        // 原图口径：钉住原始表示，系统自动模式可能转码丢 HDR。
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        videoPickerBinding.bind(controller: ObjectIdentifier(picker), scope: presentation, albumCapacity: capacity)
        present(picker, animated: BearyMotion.animated(true))
    }

    /// 相机钮（2026-12-19 Li 选 A 独立钮）：只拍照、不拍视频，调系统
    /// 相机，拍完进本篇图片条走相册同管线；不写系统相册。9 图满
    /// 点按先拦截（不拍完才拒绝）；无相机设备钮已隐藏，此处再守一道。
    @objc func didTapCamera() {
        if imageItems.count >= BearyComposerViewController.maxImages {
            showToast(message: NSLocalizedString("timeline.toast.max_images", comment: ""))
            return
        }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return }
        BearyCameraPermission.request(
            authorized: { [weak self] in self?.presentCamera() },
            denied: { [weak self] in self?.presentCameraDeniedSheet() }
        )
    }

    /// 权限被拒：给去设置与改选相册两条退路，不只弹一句没法办。
    func presentCameraDeniedSheet() {
        BearyConfirmSheet.show(from: self,
            title: NSLocalizedString("composer.camera.denied_title", comment: ""),
            message: NSLocalizedString("composer.camera.denied_message", comment: ""),
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("local_notifications.go_to_settings", comment: ""), style: .default) {
                    BearySystemSettings.open()
                },
                BearyConfirmSheet.Action(title: NSLocalizedString("composer.video.choose", comment: ""), style: .default) { [weak self] in
                    self?.didTapAddImage()
                },
                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
            ])
    }

    func presentCamera() {
        guard let scope = currentPickerPreviewScope() else { return }
        // 拍前存草稿＋记光标键盘态：系统相机全屏盖住编辑器，取消或
        // 拍完回来恢复落点；草稿先落盘，拍照期间杀 App 不丢已写内容。
        saveDraftNow()
        cameraSavedSelectedRange = textView.selectedRange
        cameraSavedWasFirstResponder = textView.isFirstResponder
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = ["public.image"]
        picker.delegate = self
        cameraPreviewScope = scope
        cameraPickerIdentity = ObjectIdentifier(picker)
        present(picker, animated: BearyMotion.animated(true))
    }

    func restoreCameraFocus() {
        if let range = cameraSavedSelectedRange {
            let length = textView.attributedText?.length ?? 0
            let location = min(range.location, length)
            textView.selectedRange = NSRange(location: location, length: min(range.length, length - location))
        }
        cameraSavedSelectedRange = nil
        if cameraSavedWasFirstResponder { textView.becomeFirstResponder() }
        cameraSavedWasFirstResponder = false
    }

    private func consumeCameraScope(_ picker: UIImagePickerController) -> BearyPickerPreviewScope? {
        guard cameraPickerIdentity == ObjectIdentifier(picker) else { return nil }
        defer { cameraPickerIdentity = nil; cameraPreviewScope = nil }
        return cameraPreviewScope
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        let scope = consumeCameraScope(picker)
        picker.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            guard let self, let scope, scope == self.currentPickerPreviewScope(allowBusyCompletion: true) else { return }
            self.restoreCameraFocus()
        }
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let image = info[.originalImage] as? UIImage
        let scope = consumeCameraScope(picker)
        picker.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            guard let self, let scope, scope == self.currentPickerPreviewScope(allowBusyCompletion: true) else { return }
            self.restoreCameraFocus()
            guard let image else { return }
            self.ingestCameraPhoto(image, scope: scope)
        }
    }

    /// 拍完进本篇：与相册静态图同管线——占位建项计入 9 张、待定批
    /// 收尾定画质、压缩落盘＋原图落 .orig。原图字节由 UIImage 重编
    /// JPEG（不带 EXIF）再过 strippedGPSData 双保险剥定位；压缩图
    /// 同样重编无 EXIF。不写系统相册（全程不调 PHPhotoLibrary 保存）。
    func ingestCameraPhoto(_ image: UIImage, scope: BearyPickerPreviewScope) {
        guard scope == currentPickerPreviewScope(allowBusyCompletion: true) else { return }
        let clearTicket = scope.localMutationTicket
        if imageItems.count >= BearyComposerViewController.maxImages {
            showToast(message: NSLocalizedString("timeline.toast.max_images", comment: ""))
            return
        }
        let item = createImageItem(localImage: nil, key: nil, uploading: true, localFile: nil, failed: false)
        insertImageItem(item)
        pendingChoiceAwaiting.append(item)
        pendingChoiceBatchItems.append(item)
        item.imageView.image = image
        let pickAccountId = BearyDraftStore.currentAccountId
        let pickDraftId = currentDraftId
        imagePrepQueue.async { [weak self, weak item] in
            guard let full = BearyImagePrep.jpegData(image, maxSide: 1600, quality: 0.92),
                  let thumb = BearyImagePrep.thumbData(image, maxSide: 480) else {
                DispatchQueue.main.async {
                    guard let self = self, scope == self.currentPickerPreviewScope(allowBusyCompletion: true), let item = item else { return }
                    self.markFailed(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                    self.notePickPrepFinished(item)
                }
                return
            }
            let saved = BearyLocalClearDurableState.withLocalMutation(clearTicket) {
                BearyDraftImageStore.save(fullData: full.data, thumbData: thumb, forAccount: pickAccountId)
            } ?? nil
            // 原图：全尺寸重编 JPEG 后剥 GPS；编不出按取不到原图计，
            // 与相册路同口径（原图档暂存失败、省空间档按压缩走）。
            let originalData = image.jpegData(compressionQuality: 0.95).flatMap { BearyImagePrep.strippedGPSData($0) }
            DispatchQueue.main.async {
                guard let self = self, scope == self.currentPickerPreviewScope(allowBusyCompletion: true), let item = item else { return }
                guard self.imageItems.contains(where: { $0 === item }) else {
                    if let saved = saved {
                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                    }
                    self.notePickPrepFinished(item)
                    return
                }
                if item.localFile != nil {
                    self.notePickPrepFinished(item)
                    return
                }
                // markAsFailed：原图档取不到原图/落盘失败时，失败态须在批收尾
                // （notePickPrepFinished）前置位，批收尾才不会把失败项起传；
                // 置位在 markUploadIdle 之后，失败 UI 不被 idle 隐藏。
                let finishPrep = { [weak self, weak item] (markAsFailed: Bool) in
                    guard let self = self, scope == self.currentPickerPreviewScope(allowBusyCompletion: true), let item = item else { return }
                    self.markUploadIdle(item)
                    if markAsFailed { self.markFailed(item) }
                    self.saveDraftNow()
                    self.updatePublishState()
                    self.notePickPrepFinished(item)
                }
                if let saved = saved {
                    if BearyDraftStore.currentAccountId != pickAccountId || (pickDraftId != nil && self.currentDraftId != pickDraftId) {
                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                        item.uploadMode = BearyUploadQuality.modeForNewImage
                        self.markUploadIdle(item)
                        if BearyUploadQuality.current == .original { self.markFailed(item) }
                        self.updatePublishState()
                        self.notePickPrepFinished(item)
                        return
                    }
                    item.localFile = saved
                    if let originalData = originalData {
                        self.applyOriginalData(originalData, for: item, stillName: saved, completion: { finishPrep(false) })
                    } else {
                        item.uploadMode = BearyUploadQuality.modeForNewImage
                        finishPrep(BearyUploadQuality.current == .original)
                    }
                } else {
                    item.uploadMode = BearyUploadQuality.modeForNewImage
                    finishPrep(BearyUploadQuality.current == .original)
                }
            }
        }
    }

    func currentPickerPreviewScope(allowBusyCompletion: Bool = false) -> BearyPickerPreviewScope? {
        let session = SessionManager.shared
        let document = currentImageReorderScope()
        // An already bound local document need not wait on cloud identity.
        // Fresh requests capture the current epoch, not the view's opening epoch.
        guard (allowBusyCompletion || (!isClosing && !isPublishing && !isDraftExitSaving)), !editOriginFrozen,
              editDocumentClearIsCurrent, let ticket = editDocumentClearTicket,
              let owner = BearyPickerPreviewScope.localOwner(document: document,
                  localAccountId: SessionManager.localAccountId,
                  clearRunning: BearySettingsViewController.isLocalDataClearRunning) else { return nil }
        return BearyPickerPreviewScope(document: document, sessionGeneration: session.currentSessionGeneration,
            verifiedOwner: owner, localMutationTicket: ticket)
    }

    /// Recover UI pixels from the same committed local pair. A failed
    /// preview decode is not proof of an original-media failure.
    @discardableResult
    func recoverPickerLocalPreview(_ item: ComposerImageItem, completion: ((UIImage?) -> Void)? = nil) -> Bool {
        guard let name = item.localFile, item.imageView.image == nil, item.localPreviewRequest == nil,
              imageItems.contains(where: { $0 === item }), let scope = currentPickerPreviewScope(),
              item.pickerPreviewOriginScope.map({ $0 == scope }) ?? true else { return false }
        let request = UUID()
        item.localPreviewRequest = request
        imagePrepQueue.async { [weak self, weak item] in
            let image = BearyDraftImageStore.boundedPreparedPreview(fullName: name)
            DispatchQueue.main.async {
                guard let self, let item, item.localPreviewRequest == request else { return }
                item.localPreviewRequest = nil
                guard item.pickerPreviewOriginScope.map({ $0 == scope }) ?? true,
                      scope.permits(current: self.currentPickerPreviewScope(),
                    itemStillPresent: self.imageItems.contains(where: { $0 === item }),
                    untouched: item.localFile == name && item.imageView.image == nil) else { return }
                if let image { item.imageView.image = image }
                completion?(image)
            }
        }
        return true
    }

    /// Local-first media admission is independent of a UI bitmap.
    private func settlePickerLocalImage(_ item: ComposerImageItem) -> Bool {
        guard !BearyGuestPublishPolicy.shouldPreuploadMedia(isLoggedIn: SessionManager.shared.isLoggedIn,
                    deviceOnly: composerDeviceOnly), item.localFile != nil else { return false }
        markUploadIdle(item)
        if item.imageView.image == nil { recoverPickerLocalPreview(item) }
        return true
    }

    /// Only the independently decoded preview may enter the current editor
    /// view. The exact selection-time document/session must still own it.
    private func installPickerPreview(_ preview: UIImage?, item: ComposerImageItem?, scope: BearyPickerPreviewScope?) {
        guard let preview, let item, let scope,
              scope.permits(current: currentPickerPreviewScope(),
                  itemStillPresent: imageItems.contains(where: { $0 === item }),
                  untouched: item.localFile == nil && item.imageView.image == nil) else { return }
        item.imageView.image = preview
    }

    /// Album writes use the original presentation's ticket, never one captured
    /// in the provider callback. The existing draft clear drains this lock.
    private static func admittedPickerMediaWrite<T>(_ scope: BearyPickerPreviewScope,
                                                     _ mutation: () -> T?) -> T? {
        BearyLocalClearDurableState.withLocalMutation(scope.localMutationTicket) { mutation() } ?? nil
    }

    private static func discardPickerPair(_ name: String, accountId: Int?, scope: BearyPickerPreviewScope) {
        _ = BearyLocalClearDurableState.withLocalMutation(scope.localMutationTicket) {
            BearyDraftImageStore.deletePair(fullName: name, accountId: accountId)
        }
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: BearyMotion.animated(true))
        guard !results.isEmpty else {
            cancelVideoPicker(picker)
            return
        }
        // The mixed album picker is bound before presentation. Do not turn
        // a pre-clear selection into a new post-clear source when it returns.
        let initialCapacity = videoPickerBinding.albumCapacity(for: ObjectIdentifier(picker))
        guard let presentation = consumeVideoPicker(picker),
              let pickerPreviewScope = presentation.localPreviewScope,
              pickerPreviewScope == currentPickerPreviewScope() else { return }
        let pickAccountId = BearyDraftStore.currentAccountId
        let pickDraftId = currentDraftId
        if presentation.replacementItem != nil {
            if let result = results.first {
                handleVideoPickerResult(result, presentation: presentation)
            }
            return
        }
        // 同时受打开时的名额和当前附件约束。视频异步准备，路由时就占本轮名额。
        guard var budget = initialCapacity else { return }
        var didWarnVideoOnlyOne = false
        var didWarnImageLimit = false
        for result in results {
            let provider = result.itemProvider
            // 视频分流：纯视频资产走视频日记路（单段；已有视频或本轮已接一段
            // 时 toast 说明，不静默替换）。实况照片也带视频资源，用
            // canLoadObject(PHLivePhoto) 排除，仍走下面的实况路。
            let isLivePhoto = provider.canLoadObject(ofClass: PHLivePhoto.self)
            if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) && !isLivePhoto {
                if !budget.takeVideo(current: albumPickerCapacity) {
                    if !didWarnVideoOnlyOne {
                        didWarnVideoOnlyOne = true
                        showToast(message: NSLocalizedString("composer.video.only_one", comment: ""))
                    }
                } else {
                    handleVideoPickerResult(result, presentation: presentation)
                }
                continue
            }
            // 9 图满时照片不再 break：后面可能还有视频结果要分流；超限照片
            // 只 toast 一次、其余跳过。
            guard isLivePhoto || provider.canLoadObject(ofClass: UIImage.self) else { continue }
            if !budget.takeImage(current: albumPickerCapacity) {
                if !didWarnImageLimit {
                    didWarnImageLimit = true
                    showToast(message: NSLocalizedString("timeline.toast.max_images", comment: ""))
                }
                continue
            }
            // 实况分流：能取 PHLivePhoto 的资产先走实况路（视频部分经
            // PHAssetResource 导出 mov，静态帧仍走下面同款 JPEG 路径）；
            // 取不到 PHLivePhoto 的资产一律走原静态路，下面的静态分支一字不动。
            // 实况视频读不出 / 超 10MB 时占位项直接移除 + toast，不静默降级
            // 为静态图（降级需用户确认，本处不擅自加降级 UI，失败即不发实况）。
            if isLivePhoto {
                let item = createImageItem(localImage: nil, key: nil, uploading: true, localFile: nil, failed: false)
                item.pickerPreviewOriginScope = pickerPreviewScope
                insertImageItem(item)
                // 上传画质：本项进待定批（压缩落盘＋原图取文件都 settled 才收尾定方式）。
                pendingChoiceAwaiting.append(item)
                pendingChoiceBatchItems.append(item)
                provider.loadObject(ofClass: PHLivePhoto.self) { [weak self, weak item] object, _ in
                    guard let livePhoto = object as? PHLivePhoto else {
                        DispatchQueue.main.async {
                            guard let self = self, let item = item,
                                  pickerPreviewScope == self.currentPickerPreviewScope(allowBusyCompletion: true) else { return }
                            self.removeImageItem(item)
                            self.showToast(message: NSLocalizedString("composer.livephoto.unread_video_not_added", comment: ""))
                        }
                        return
                    }
                    let resources = PHAssetResource.assetResources(for: livePhoto)
                    guard let videoResource = resources.first(where: { $0.type == .pairedVideo }) else {
                        DispatchQueue.main.async {
                            guard let self = self, let item = item,
                                  pickerPreviewScope == self.currentPickerPreviewScope(allowBusyCompletion: true) else { return }
                            self.removeImageItem(item)
                            self.showToast(message: NSLocalizedString("composer.livephoto.unread_video_not_added", comment: ""))
                        }
                        return
                    }
                    // Live video uses the same throwing/verified temporary
                    // stream as the original still. The 10MB limit and GPS
                    // removal remain unchanged; failure never adds a static fallback.
                    self?.readAssetResource(videoResource, maxBytes: BearyLivePhoto.maxVideoBytes) { [weak self, weak item] outcome in
                        let rawVideoData: Data?
                        let videoOverLimit: Bool
                        let videoReadFailed: Bool
                        switch outcome {
                        case .data(let data):
                            rawVideoData = data; videoOverLimit = false; videoReadFailed = false
                        case .oversize:
                            rawVideoData = nil; videoOverLimit = true; videoReadFailed = false
                        case .readFailed:
                            rawVideoData = nil; videoOverLimit = false; videoReadFailed = true
                        }
                        // R12C：上传前清掉 MOV 里的 GPS 位置元数据（见 BearyLivePhoto
                        // videoDataByStrippingLocation）：拍摄时定位会写进文件级
                        // QuickTime 元数据，原始字节原样上传会把经纬度存上服务端，
                        // 违背 Info.plist「只保存地点文字、不保存经纬度」的承诺；
                        // 只删位置项，配对用的 content-identifier 等其余元数据原样
                        // 保留。本处剥离后进内存的才是无 GPS 的字节：随后落盘
                        // （saveVideo）与上传（uploadPrepared）都只认这份数据。
                        // 剥离失败按读取失败处理，不把带 GPS 的原始字节发出。
                        let videoData: Data? = rawVideoData.flatMap { BearyLivePhoto.videoDataByStrippingLocation($0) }
                        let videoStripFailed = rawVideoData != nil && videoData == nil
                        DispatchQueue.main.async {
                            guard let self = self, let item = item,
                                  pickerPreviewScope == self.currentPickerPreviewScope(allowBusyCompletion: true) else { return }
                            var stillThere = false
                            for existing in self.imageItems {
                                if existing === item {
                                    stillThere = true
                                }
                            }
                            if !stillThere {
                                return
                            }
                            if videoOverLimit {
                                self.removeImageItem(item)
                                self.showToast(message: NSLocalizedString("composer.livephoto.oversize_not_added", comment: ""))
                                return
                            }
                            if videoReadFailed || videoStripFailed {
                                self.removeImageItem(item)
                                self.showToast(message: NSLocalizedString("composer.livephoto.read_failed_not_added", comment: ""))
                                return
                            }
                            guard let videoData = videoData, !videoData.isEmpty else {
                                self.removeImageItem(item)
                                self.showToast(message: NSLocalizedString("composer.livephoto.read_failed_not_added", comment: ""))
                                return
                            }
                            if videoData.count > BearyLivePhoto.maxVideoBytes {
                                self.removeImageItem(item)
                                self.showToast(message: NSLocalizedString("composer.livephoto.oversize_not_added", comment: ""))
                                return
                            }
                            item.liveVideoData = videoData
                            // 静态帧：与静态分支同款 UIImage 加载 + 编码落盘，
                            // 唯一差别是上传时附带 liveVideoData（见 uploadPrepared）。
                            provider.loadObject(ofClass: UIImage.self) { [weak self, weak item] stillObject, _ in
                                DispatchQueue.main.async {
                                    guard let self = self, let item = item,
                                          pickerPreviewScope == self.currentPickerPreviewScope(allowBusyCompletion: true) else { return }
                                    var stillThere = false
                                    for existing in self.imageItems {
                                        if existing === item {
                                            stillThere = true
                                        }
                                    }
                                    if !stillThere {
                                        return
                                    }
                                    guard let image = stillObject as? UIImage else {
                                        self.removeImageItem(item)
                                        return
                                    }
                                    // A6：选图时固定账号与草稿 ID——后台落盘与回填一律用这份身份。
                                    // 原图确认：与静态路同款——先落盘再取原图，不上传，等用户
                                    // 在确认弹窗里选了原图/压缩再传（见本块末尾）。
                                    // 令牌不在此处发：上传在用户选定方式后才发起（见 startUpload /
                                    // startOriginalUpload 的 issueUploadToken），编码期间删图由
                                    // stillThere 门 + notePickPrepFinished 兜底。
                                    // 实况路用 livePhoto 自带的 .photo 资源取原图（不用再取一次）；
                                    // 无 .photo 资源时按取不到计。
                                    let photoResource = resources.first(where: { $0.type == .photo }) ?? resources.first(where: { $0.type == .fullSizePhoto })
                                    self.imagePrepQueue.async { [weak self, weak item] in
                                        guard let prepared = BearyImagePrep.preparePickerPreview(image) else {
                                            DispatchQueue.main.async {
                                                guard let self = self, let item = item,
                                                      pickerPreviewScope == self.currentPickerPreviewScope(allowBusyCompletion: true) else { return }
                                                self.markFailed(item)
                                                self.saveDraftNow()
                                                self.updatePublishState()
                                                self.notePickPrepFinished(item)
                                            }
                                            return
                                        }
                                        let saved = Self.admittedPickerMediaWrite(pickerPreviewScope) {
                                            BearyDraftImageStore.save(fullData: prepared.full.data, thumbData: prepared.thumb, forAccount: pickAccountId)
                                        }
                                        let preview = prepared.preview
                                        DispatchQueue.main.async { [weak self, weak item] in
                                            self?.installPickerPreview(preview, item: item, scope: pickerPreviewScope)
                                        }
                                        // B1：实况视频随静图落盘（与静图同 stem 的 <uuid>.mov，
                                        // 在 imagePrepQueue 上写盘，不占主线程；只写一次，
                                        // 之后 saveDraftNow 即带上 liveVideoFile，杀 App
                                        // 后仍可从草稿读回续传。写盘失败时 liveVideoFile
                                        // 留空，本轮仍凭内存 liveVideoData 上传。
                                        let videoFile: String?
                                        if let saved = saved {
                                            videoFile = Self.admittedPickerMediaWrite(pickerPreviewScope) {
                                                BearyDraftImageStore.saveVideo(data: videoData, forStill: saved, accountId: pickAccountId)
                                            }
                                        } else {
                                            videoFile = nil
                                        }
                                        // 原图取文件（异步回调，仍在后台）：需 still 名派生 .orig 名，
                                        // 故在压缩落盘之后；取不到/超限/格式不对都按已定口径落点，
                                        // 见 fetchOriginalPhotoResource 的 completion 语义。
                                        self?.fetchOriginalPhotoResource(photoResource) { [weak self, weak item] fetchedData, fetchedOversize in
                                            DispatchQueue.main.async {
                                                guard let self = self, let item = item else {
                                                    if let saved = saved {
                                                        Self.discardPickerPair(saved, accountId: pickAccountId, scope: pickerPreviewScope)
                                                    }
                                                    return
                                                }
                                                guard pickerPreviewScope == self.currentPickerPreviewScope(allowBusyCompletion: true) else {
                                                    if let saved { Self.discardPickerPair(saved, accountId: pickAccountId, scope: pickerPreviewScope) }
                                                    return
                                                }
                                                var stillThere = false
                                                for existing in self.imageItems {
                                                    if existing === item {
                                                        stillThere = true
                                                    }
                                                }
                                                if !stillThere {
                                                    if let saved = saved {
                                                        Self.discardPickerPair(saved, accountId: pickAccountId, scope: pickerPreviewScope)
                                                    }
                                                    self.notePickPrepFinished(item)
                                                    return
                                                }
                                                if item.localFile != nil {
                                                    if let saved, saved != item.localFile { Self.discardPickerPair(saved, accountId: pickAccountId, scope: pickerPreviewScope) }
                                                    // 准备期间用户已裁剪（裁剪已回填新文件并定为压缩）：
                                                    // 本批的旧编码结果不再回填，只记完成，不覆盖裁剪结果。
                                                    self.notePickPrepFinished(item)
                                                    return
                                                }
                                                // 收尾（视频回填 + 待定项停转圈 + 存草稿 + 记完成）：
                                                // 原图写盘走后台（见 applyOriginalData），取到原图时
                                                // 在 completion 里调同一份收尾，其余分支直接调；
                                                // 弱引用：准备期间删图由 removeImageItem 记完成（幂等），
                                                // 收尾不再碰已离页的项。
                                                // markAsFailed：原图档取不到原图/落盘失败时，失败态须在批收尾
                                                // （notePickPrepFinished）前置位，批收尾才不会把失败项起传；
                                                // 置位在 markUploadIdle 之后，失败 UI 不被 idle 隐藏。
                                                let finishPrep = { [weak self, weak item] (markAsFailed: Bool) in
                                                    guard let self = self, let item = item,
                                                          pickerPreviewScope == self.currentPickerPreviewScope(allowBusyCompletion: true) else { return }
                                                    if let videoFile = videoFile {
                                                        item.liveVideoFile = videoFile
                                                    }
                                                    // 准备完成即停占位转圈：建项时的 uploading=true 只是
                                                    // “正在准备图片”占位、不是在途上传；已定为压缩的项
                                                    // 也须清掉，否则批收尾的 !item.uploading 门禁拦住它、
                                                    // 上传从不起传，圈永久转。真正上传由批收尾起传
                                                    //（startUpload → markUploading）重新置态。
                                                    self.markUploadIdle(item)
                                                    if markAsFailed { self.markFailed(item) }
                                                    self.saveDraftNow()
                                                    self.updatePublishState()
                                                    self.notePickPrepFinished(item)
                                                }
                                                if let saved = saved {
                                                    // A6：回填只认选图时固定的身份——切号/切篇后不把引用写进别的草稿，
                                                    // 本次临时文件直接清理。
                                                    if BearyDraftStore.currentAccountId != pickAccountId || (pickDraftId != nil && self.currentDraftId != pickDraftId) {
                                                        Self.discardPickerPair(saved, accountId: pickAccountId, scope: pickerPreviewScope)
                                                        // 身份已变：原图无处落盘，暂存失败态待重选，
                                                        // 不拿预览图压缩顶替（原画质定版）。
                                                        item.uploadMode = BearyUploadQuality.modeForNewImage
                                                        // 已定项也清占位上传态，否则批收尾跳过它、圈永久转。
                                                        self.markUploadIdle(item)
                                                        if BearyUploadQuality.current == .original { self.markFailed(item) }
                                                        self.updatePublishState()
                                                        self.notePickPrepFinished(item)
                                                        return
                                                    }
                                                    item.localFile = saved
                                                    // 原图落点（见 applyOriginalData）：不限大小存 .orig、保持方式未定；
                                                    // 超限打标回落；格式不限（截图等任何格式都可原图）。
                                                    if let fetchedData = fetchedData {
                                                        self.applyOriginalData(fetchedData, for: item, stillName: saved, pickerScope: pickerPreviewScope, accountId: pickAccountId, completion: { finishPrep(false) })
                                                    } else if fetchedOversize {
                                                        item.originalOversize = true
                                                        item.uploadMode = BearyUploadQuality.modeForNewImage
                                                        item.fellBackFromOriginal = false
                                                        finishPrep(BearyUploadQuality.current == .original)
                                                    } else {
                                                        // 原图取不到：暂存失败态待重试／重选，不回落压缩。
                                                        item.uploadMode = BearyUploadQuality.modeForNewImage
                                                        finishPrep(BearyUploadQuality.current == .original)
                                                    }
                                                } else {
                                                    // 预览落盘失败：暂存失败态待重试，不重编压缩顶替。
                                                    item.uploadMode = BearyUploadQuality.modeForNewImage
                                                    finishPrep(BearyUploadQuality.current == .original)
                                                }

                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                continue
            }
            // 先按选择顺序占位建项（转圈态），加载完成后再填图上传：
            // 异步加载各图快慢不一，旧写法按完成顺序建项会打乱用户选图顺序。
            // 占位项计入 9 张上限，发布在上传完成前保持禁用，与原有联动一致。
            let item = createImageItem(localImage: nil, key: nil, uploading: true, localFile: nil, failed: false)
            item.pickerPreviewOriginScope = pickerPreviewScope
            insertImageItem(item)
            // 上传画质：本项进待定批（压缩落盘＋原图取文件都 settled 才收尾定方式）。
            pendingChoiceAwaiting.append(item)
            pendingChoiceBatchItems.append(item)
            provider.loadObject(ofClass: UIImage.self) { [weak self, weak item] object, _ in
                DispatchQueue.main.async {
                    guard let self = self, let item = item,
                          pickerPreviewScope == self.currentPickerPreviewScope(allowBusyCompletion: true) else { return }
                    var stillThere = false
                    for existing in self.imageItems {
                        if existing === item {
                            stillThere = true
                        }
                    }
                    if !stillThere {
                        return
                    }
                    guard let image = object as? UIImage else {
                        // 读不出图：占位项直接移除，不留转圈、不留误导的重试态。
                        self.removeImageItem(item)
                        return
                    }
                    // A6：选图时固定账号与草稿 ID——后台落盘与回填一律用这份身份。
                    // 原图确认：先落盘再取原图，选完图立刻有本地文件、杀 App 也不丢图，
                    // 但不上传——等用户在确认弹窗里选了原图/压缩再传（见本块末尾）。
                    // 编码 + 落盘 + 取原图序列化全走后台队列，只编一次（旧写法落盘编一次、
                    // startUpload 又编一次）；主线程只填图与更新 UI。
                    // 令牌不在此处发：上传在用户选定方式后才发起（见 startUpload /
                    // startOriginalUpload 的 issueUploadToken），编码期间删图由
                    // stillThere 门 + notePickPrepFinished 兜底。
                    self.imagePrepQueue.async { [weak self, weak item] in
                        guard let prepared = BearyImagePrep.preparePickerPreview(image) else {
                            DispatchQueue.main.async {
                                guard let self = self, let item = item,
                                      pickerPreviewScope == self.currentPickerPreviewScope(allowBusyCompletion: true) else { return }
                                self.markFailed(item)
                                self.saveDraftNow()
                                self.updatePublishState()
                                self.notePickPrepFinished(item)
                            }
                            return
                        }
                        let saved = Self.admittedPickerMediaWrite(pickerPreviewScope) {
                            BearyDraftImageStore.save(fullData: prepared.full.data, thumbData: prepared.thumb, forAccount: pickAccountId)
                        }
                        let preview = prepared.preview
                        DispatchQueue.main.async { [weak self, weak item] in
                            self?.installPickerPreview(preview, item: item, scope: pickerPreviewScope)
                        }
                        // 原图取文件（异步回调，仍在后台）：需 still 名派生 .orig 名，
                        // 故在压缩落盘之后；取不到/超限/格式不对都按已定口径落点，
                        // 见 fetchOriginalFile 的 completion 语义。
                        self?.fetchOriginalFile(provider: provider) { [weak self, weak item] fetchedData, fetchedOversize in
                            DispatchQueue.main.async {
                                guard let self = self, let item = item else {
                                    if let saved = saved {
                                        Self.discardPickerPair(saved, accountId: pickAccountId, scope: pickerPreviewScope)
                                    }
                                    return
                                }
                                guard pickerPreviewScope == self.currentPickerPreviewScope(allowBusyCompletion: true) else {
                                    if let saved { Self.discardPickerPair(saved, accountId: pickAccountId, scope: pickerPreviewScope) }
                                    return
                                }
                                var stillThere = false
                                for existing in self.imageItems {
                                    if existing === item {
                                        stillThere = true
                                    }
                                }
                                if !stillThere {
                                    if let saved = saved {
                                        Self.discardPickerPair(saved, accountId: pickAccountId, scope: pickerPreviewScope)
                                    }
                                    self.notePickPrepFinished(item)
                                    return
                                }
                                if item.localFile != nil {
                                    if let saved, saved != item.localFile { Self.discardPickerPair(saved, accountId: pickAccountId, scope: pickerPreviewScope) }
                                    // 准备期间用户已裁剪（裁剪已回填新文件并定为压缩）：
                                    // 本批的旧编码结果不再回填，只记完成，不覆盖裁剪结果。
                                    self.notePickPrepFinished(item)
                                    return
                                }
                                // 收尾（待定项停转圈 + 存草稿 + 记完成）：
                                // 原图写盘走后台（见 applyOriginalData），取到原图时
                                // 在 completion 里调同一份收尾，其余分支直接调；
                                // 弱引用：准备期间删图由 removeImageItem 记完成（幂等），
                                // 收尾不再碰已离页的项。
                                // markAsFailed：原图档取不到原图/落盘失败时，失败态须在批收尾
                                // （notePickPrepFinished）前置位，批收尾才不会把失败项起传；
                                // 置位在 markUploadIdle 之后，失败 UI 不被 idle 隐藏。
                                let finishPrep = { [weak self, weak item] (markAsFailed: Bool) in
                                    guard let self = self, let item = item,
                                          pickerPreviewScope == self.currentPickerPreviewScope(allowBusyCompletion: true) else { return }
                                    // 准备完成即停占位转圈：建项时的 uploading=true 只是
                                    // “正在准备图片”占位、不是在途上传；已定为压缩的项
                                    // 也须清掉，否则批收尾的 !item.uploading 门禁拦住它、
                                    // 上传从不起传，圈永久转。真正上传由批收尾起传
                                    //（startUpload → markUploading）重新置态。
                                    self.markUploadIdle(item)
                                    if markAsFailed { self.markFailed(item) }
                                    self.saveDraftNow()
                                    self.updatePublishState()
                                    self.notePickPrepFinished(item)
                                }
                                if let saved = saved {
                                    // A6：回填只认选图时固定的身份——切号/切篇后不把引用写进别的草稿，
                                    // 本次临时文件直接清理。
                                    if BearyDraftStore.currentAccountId != pickAccountId || (pickDraftId != nil && self.currentDraftId != pickDraftId) {
                                        Self.discardPickerPair(saved, accountId: pickAccountId, scope: pickerPreviewScope)
                                        // 身份已变：原图无处落盘，暂存失败态待重选，
                                        // 不拿预览图压缩顶替（原画质定版）。
                                        item.uploadMode = BearyUploadQuality.modeForNewImage
                                        // 已定项也清占位上传态，否则批收尾跳过它、圈永久转。
                                        self.markUploadIdle(item)
                                        if BearyUploadQuality.current == .original { self.markFailed(item) }
                                        self.updatePublishState()
                                        self.notePickPrepFinished(item)
                                        return
                                    }
                                    item.localFile = saved
                                    // 原图落点（见 applyOriginalData）：不限大小存 .orig、保持方式未定；
                                    // 超限打标回落；格式不限（截图等任何格式都可原图）。
                                    if let fetchedData = fetchedData {
                                        self.applyOriginalData(fetchedData, for: item, stillName: saved, pickerScope: pickerPreviewScope, accountId: pickAccountId, completion: { finishPrep(false) })
                                    } else if fetchedOversize {
                                        item.originalOversize = true
                                        item.uploadMode = BearyUploadQuality.modeForNewImage
                                        item.fellBackFromOriginal = false
                                        finishPrep(BearyUploadQuality.current == .original)
                                    } else {
                                        // 原图取不到：暂存失败态待重试／重选，不回落压缩。
                                        item.uploadMode = BearyUploadQuality.modeForNewImage
                                        finishPrep(BearyUploadQuality.current == .original)
                                    }
                                } else {
                                    // 预览落盘失败：暂存失败态待重试，不重编压缩顶替。
                                    item.uploadMode = BearyUploadQuality.modeForNewImage
                                    finishPrep(BearyUploadQuality.current == .original)
                                }

                            }
                        }
                    }
                }
            }
        }
    }

    /// 上传入口（重试/续传）：主线程只置上传态，编码 + base64 + 上传序列化走后台队列。
    func startUpload(for item: ComposerImageItem, image: UIImage) {
        // 媒体迁移片4：新建／编辑一律不预上传（照片／原图／
        // DNG 全拦）——本地文件已落盘，保存／发布时统一本地
        // 组装＋transport，选图不等上传。本地文件在时旧失败
        // 态只是旧预上传失败，清掉不拦保存；字节真坏时保存
        // 组装读盘失败会停单保留检查点，不静默丢图。
        if !BearyGuestPublishPolicy.shouldPreuploadMedia(isLoggedIn: SessionManager.shared.isLoggedIn, deviceOnly: composerDeviceOnly) {
            if item.localFile != nil {
                item.failed = false
                if item.imageView.image == nil { recoverPickerLocalPreview(item) }
            }
            markUploadIdle(item)
            saveDraftNow()
            updatePublishState()
            return
        }
        // B1：实况视频已丢的项不起传——无视频重传会把实况静默降级为静态，
        // 须用户重新选择；续传入口已跳过本态，此处是点图重试的第二道守卫。
        if item.liveVideoMissing {
            showToast(message: NSLocalizedString("composer.livephoto.reselect", comment: ""))
            return
        }
        // 上传画质：原图档的项走原图路（读 .orig、剥 GPS、按实测格式发）；
        // 压缩项走下文现有路（复用已落盘 JPEG 或重编）。原图人人可用
        //（2026-12-08 Li 定去掉 Plus 门），不再按 Plus 静默降级。
        if item.uploadMode == nil {
            item.uploadMode = BearyUploadQuality.modeForNewImage
        }
        if item.uploadMode == .original {
            startOriginalUpload(for: item)
            return
        }
        markUploading(item)
        // 扫一遍同款（4c）：置上传态即改发布启用态，旧代码只在上传完成回调里
        // 同步，续传/重试起传后到完成前发布态是陈旧的（应禁用时仍显可用）。
        updatePublishState()
        // B4：重试/续传先复用已落盘的 JPEG——账号在主线程捕获（与读图同一身份），
        // 两份文件齐全时直接读已有字节与尺寸，不再对已压缩过的图重编一次。
        let retryAccountId = BearyDraftStore.currentAccountId
        let retryLocalFile = item.localFile
        // R22-#6：重试/续传入口同样先发令牌：编码期间删图作废令牌后，
        // 编码完成也不起传。
        let token = issueUploadToken(for: item)
        imagePrepQueue.async { [weak self, weak item] in
            if let retryLocalFile = retryLocalFile,
               let prepared = BearyDraftImageStore.existingPreparedJPEG(fullName: retryLocalFile, accountId: retryAccountId) {
                self?.uploadPrepared(for: item, token: token, full: prepared.full, thumbData: prepared.thumb, image: image, liveVideoData: item?.liveVideoData)
                return
            }
            // 本分支只在用户主动选省空间（压缩）档时走到：本地
            // 文件缺失时按压缩口径重编兜底；原图档走上方
            // startOriginalUpload，失败暂存重试、绝不进这里降质。
            guard let full = BearyImagePrep.jpegData(image, maxSide: 1600, quality: 0.92),
                  let thumb = BearyImagePrep.thumbData(image, maxSide: 480) else {
                DispatchQueue.main.async {
                    guard let self = self, let item = item else { return }
                    self.markFailed(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                }
                return
            }
            self?.uploadPrepared(for: item, token: token, full: full, thumbData: thumb, image: image, liveVideoData: item?.liveVideoData)
        }
    }

    /// 用已编好的数据上传（调用方已在后台线程上；base64 与 BearyAPI 的 JSON 序列化
    /// 都发生在本线程，回调回主线程后只更新 UI 与落盘）。
    /// R22-#6：起传门控——编码完成后、建网络任务前，先校验发起时捕获的
    /// 令牌（代次）与所属账号（发起时绑定的鉴权账号 vs 当前鉴权账号）：
    /// 删图/取消已作废令牌、或切号后账号已变时一律不起传。校验与建任务
    /// 在上传锁内原子完成，取消无法插进两者之间；代次认领改在发起时
    /// （issueUploadToken），此处不再递增。
    func uploadPrepared(for item: ComposerImageItem?, token: (generation: Int, accountId: Int?), full: (data: Data, w: Int, h: Int), thumbData: Data, image: UIImage, liveVideoData: Data? = nil, mimeType: String = "image/jpeg") {
        // 只留本机最后一道门：编辑态裁剪直接调本函数、开关中途打开时编码
        // 可能已在途，须在此拦下（代次不一定已失效，不能只靠代次守卫）。
        if !BearyGuestPublishPolicy.shouldPreuploadMedia(isLoggedIn: SessionManager.shared.isLoggedIn, deviceOnly: composerDeviceOnly) {
            if let item = item {
                DispatchQueue.main.async {
                    if item.localFile != nil { item.failed = false }
                    self.markUploadIdle(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                }
            }
            return
        }
        guard let item = item else { return }
        // dataURL 三件套的备齐见下文 BearyImageUploadAttempt.upload。
        // 门控 + 建任务原子段：锁内校验令牌与当前鉴权账号，通过才建任务
        // 并持有句柄；取消（同锁内作废令牌 + cancel 任务）无法插进校验与
        // 建任务之间，故删图后编码完成必不发起上传。实况超限口径在门控
        // 之后：已取消的项先由门控静默拦下，不再 toast、不改态。
        // 锁内只做整数校验与任务创建（authAccountId 的读走 authStateQueue，
        // 不回调编辑器，无死锁环；uploadImage 只建任务，不同步回主线程）。
        // 2026-11-14（132 真机）：门控失败不再一律静默丢弃——代次已变说明
        // 新一轮起传已接管本项状态，仍静默丢弃（新一轮的回包会清态）；代次
        // 未变（只是账号已变）时本项再无后续回包会来清态，静默丢弃即转圈
        // 永久卡住，须当场置失败、让用户可点图重试。
        uploadStateLock.lock()
        defer { uploadStateLock.unlock() }
        guard token.generation == item.uploadGeneration,
              token.accountId == nil || BearyAPI.shared.authAccountId == token.accountId else {
            if token.generation == item.uploadGeneration {
                DispatchQueue.main.async {
                    self.markFailed(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                }
            }
            return
        }
        // 实况上传失败口径（防静默降级）：视频超限在选图时已拒收，这里再守
        // 一道；上传失败、或回包缺 live_key（后端未上线/不匹配）时一律按失败
        // 处理——只亮图上红底重试块（超限另 toast 明说原因，其余失败不弹全局框），
        // 发布亦被失败图拦截，绝不把实况当静态图发出；点图重试走 startUpload，
        // 仍带 liveVideoData 重传。
        if let liveVideoData = liveVideoData, liveVideoData.count > BearyLivePhoto.maxVideoBytes {
            DispatchQueue.main.async {
                // uploadPrepared 入口已解包 item、self 本就是强引用，
                // 此处再 guard let 会因“非 Optional 不能条件绑定”编译失败，
                // 故直接用已解包的 item/self（与本函数其他同步段同款）。
                self.markFailed(item)
                self.showToast(message: NSLocalizedString("composer.livephoto.oversize_not_uploaded", comment: ""))
                self.saveDraftNow()
                self.updatePublishState()
            }
            return
        }
        let uploadGeneration = token.generation
        // F7：预上传字节进度接缩略图底边进度条（发布中心同款 uploadProgress
        // 接线；代次认领与完成回调同款，过期回调不写回新一轮的条）。
        item.uploadTask = BearyImageUploadAttempt.upload(full: full, thumbData: thumbData, liveVideoData: liveVideoData, mimeType: mimeType, uploadProgress: { [weak self, weak item] sent, expected in
            guard let self, let item else { return }
            self.updateUploadProgress(for: item, generation: uploadGeneration, sent: sent, expected: expected)
        }) { [weak self, weak item] result in
            DispatchQueue.main.async {
                guard let self = self, let item = item else { return }
                var stillThere = false
                for existing in self.imageItems {
                    if existing === item {
                        stillThere = true
                    }
                }
                // 代次门控：取消/删图/重传已推高代次时，过期回包直接丢弃，
                // 不得把旧 key 写回新一轮上传的项（9 图竞态即此类）。代次
                // 在上传锁内读、任务句柄在上传锁内清，与主线程取消/后台
                // 认领走同一同步边界。
                if !stillThere || uploadGeneration != self.lockedUploadGeneration(of: item) {
                    return
                }
                self.lockedClearUploadTask(of: item)
                switch result {
                case .success(let uploaded):
                    // 回包校验已在 BearyImageUploadAttempt 内完成：key 缺失、
                    // 附带实况时 liveKey 缺失都走 .failure（见函数头），
                    // 到这里 key 在、实况已落下，直接记成功态。
                    self.markUploaded(item, key: uploaded.key)
                    item.liveVideoKey = uploaded.liveKey
                    item.liveVideoData = nil
                    // B1：视频已在服务端，本地 mov 不再需要，随即删掉；
                    // 草稿随 scheduleDraftSave 重存为 liveVideoKey、
                    // 不再引用该文件。重存恰好失败又杀 App 的极窄
                    // 窗口里，旧版草稿仍指已删的 mov，恢复时按
                    // “视频已丢”提示重新选择，不静默变静态。
                    if let videoFile = item.liveVideoFile {
                        item.liveVideoFile = nil
                        BearyDraftImageStore.deleteVideo(videoFile)
                    }
                    // 原图已在服务端，本地 .orig 不再需要，随即删掉；
                    // 草稿随 scheduleDraftSave 重存，不再引用该文件。
                    if let originalFile = item.originalFile {
                        item.originalFile = nil
                        BearyDraftImageStore.deleteOriginal(originalFile)
                    }
                    item.imageView.image = image
                    self.scheduleDraftSave()
                    self.updatePublishState()
                case .failure(let failure):
                    // 失败只亮重试态：图留在条里，点图重试；不弹全局框、不删项。
                    // 实况与静态同口径——图上重试块已明说失败（发布时失败图拦截 toast 仍在）。
                    self.markFailed(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                }
            }
        }
    }

    /// B1：恢复草稿的后台解码（restoreDraft 与 loadDraftFromBox 共用）：
    /// 静图按 localFile 解码（失败态不解码，重试点图时再读盘）；待传实况
    /// 视频按 liveVideoFile 读回内存——失败态的视频也要读（点图重试须带
    /// 上视频重传，否则失败的实况会被静默降级为静态重传）。
    /// liveVideoKey 已有时视频已在服务端，不读本地 mov。回调在主线程。
    func decodeRestoredImages(_ images: [BearyDraftImageItem], accountId: Int? = BearyDraftStore.currentAccountId, completion: @escaping (_ decodedStills: [(name: String, image: UIImage?)], _ liveVideos: [(videoName: String, data: Data?)]) -> Void) {
        imagePrepQueue.async {
            var decoded: [(name: String, image: UIImage?)] = []
            var liveVideos: [(videoName: String, data: Data?)] = []
            for img in images {
                if img.state != .failed, let name = img.localFile {
                    decoded.append((name: name, image: BearyDraftImageStore.image(for: name, accountId: accountId)))
                }
                if img.liveVideoKey == nil, let videoName = img.liveVideoFile {
                    // R12C：旧版草稿落盘的 mov 仍带 GPS（本修之前未剥离）：恢复时
                    // 同样剥离后再进内存续传；剥离失败按读不到处理（data 为 nil →
                    // liveVideoMissing，提示重新选择），不把带 GPS 的旧文件发出。
                    // 已剥离过的文件走 helper 的无位置项快路径，原样返回，不重写。
                    let restoredVideo = BearyDraftImageStore.videoData(for: videoName, accountId: accountId).flatMap { BearyLivePhoto.videoDataByStrippingLocation($0) }
                    liveVideos.append((videoName: videoName, data: restoredVideo))
                }
            }
            DispatchQueue.main.async {
                completion(decoded, liveVideos)
            }
        }
    }

    /// B1：把解码结果填回图片条：静图填预览（解码失败且有 key 时退回远程
    /// 缩略图）；实况视频填回内存供续传，读不到的记 liveVideoMissing
    ///（保留预览、不自动续传、不静默降级）并提示重新选择。
    /// 调用方在填完后再调 resumePendingUploads。
    func applyRestoredImages(decoded: [(name: String, image: UIImage?)], liveVideos: [(videoName: String, data: Data?)]) {
        for entry in decoded {
            for item in imageItems {
                if item.localFile == entry.name {
                    if let image = entry.image {
                        item.imageView.image = image
                    } else if let key = item.key,
                              let url = BearyImageURLs.imageURL(key: key, thumb: true) {
                        item.imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: 84 * UIScreen.main.scale)
                    }
                }
            }
        }
        var missing = false
        for entry in liveVideos {
            for item in imageItems {
                if item.liveVideoFile == entry.videoName {
                    if let data = entry.data {
                        item.liveVideoData = data
                    } else {
                        item.liveVideoMissing = true
                        missing = true
                    }
                }
            }
        }
        if missing {
            showLiveVideoMissingToast()
        }
    }

    /// 重开编辑器时续传：有本地文件、无 key、非失败态的项自动重新上传。
    /// 失败态的项不自动续传，等用户点图重试；本地文件读不出的项置失败态。
    /// B1：实况视频已丢的项（liveVideoMissing）不自动续传——无视频重传
    /// 会把实况静默降级为静态，须用户重新选择。
    /// 一律后台读盘解码（不复用条内图：解码失败时条内可能是远程缩略图，复用会把
    /// 缩略图当原图上传）。
    /// 新模型：新建态不续传——本地图只存本地，发布时由发布中心统一上传。
    func resumePendingUploads() {
        // 媒体迁移片4：编辑态也不续传预上传——本地图保存时
        // 统一组装。保留入口供恢复路径调用，恒为空操作。
    }

    // MARK: - 上传画质（选完图后按设置定方式；2026-11-29 Li 定）


    /// 待传闲态：停转圈、露预览，不占上传态（发布钮不被 hasUploadingImage 锁死）；方式已定、等批收尾起传的项先闲置于此。
    func markUploadIdle(_ item: ComposerImageItem) {
        item.uploading = false
        item.failView.isHidden = true
        item.imageView.isHidden = false
        item.imageView.alpha = 1.0
        item.spinner.stopSpinning()
        // F7：上传挂起（等发布时统一传）不亮进度条。
        item.uploadProgressValue = 0
        item.progressView.setProgress(0, animated: false)
        item.progressView.isHidden = true
        item.removeButton.accessibilityLabel = NSLocalizedString("composer.delete_image", comment: "")
        refreshAttachmentAccessibilityLabels()
    }

    /// 本批某项准备完成（压缩落盘＋原图取文件都 settled，或任一出口失败/
    /// 项被删）：从待定集里划掉；待定集空时收尾（见 finishPickBatchUploads）。
    /// 幂等：同一项多次调用只划一次；从未进待定集的项不触发收尾。
    func notePickPrepFinished(_ item: ComposerImageItem) {
        var removed = false
        var kept: [ComposerImageItem] = []
        for existing in pendingChoiceAwaiting {
            if existing === item {
                removed = true
            } else {
                kept.append(existing)
            }
        }
        pendingChoiceAwaiting = kept
        guard removed else { return }
        if pendingChoiceAwaiting.isEmpty {
            finishPickBatchUploads()
        }
    }

    /// 批内全部准备完成后的收尾：先起传本批已定项；
    /// 未定方式的项按设置里的上传画质定方式并起传；有超限项时 toast 一句。
    /// 计数只算仍在条里的项（准备中被删的项已不在 imageItems，不计入总数）。
    func finishPickBatchUploads() {
        let batch = pendingChoiceBatchItems
        pendingChoiceBatchItems = []
        guard !batch.isEmpty else { return }
        let liveBatch = batch.filter { item in imageItems.contains { $0 === item } }
        var oversizeCount = 0
        for item in liveBatch where item.originalOversize {
            oversizeCount += 1
        }
        for item in liveBatch where item.key == nil && !item.uploading && !item.failed && item.uploadMode != nil {
            if settlePickerLocalImage(item) { continue }
            if let image = item.imageView.image { startUpload(for: item, image: image) }
        }
        let undecided = liveBatch.filter { $0.key == nil && !$0.failed && $0.uploadMode == nil }
        if !undecided.isEmpty {
            applyUploadMode(BearyUploadQuality.modeForNewImage, for: undecided)
        }
        if oversizeCount > 0 {
            showToast(message: NSString.localizedStringWithFormat(NSLocalizedString("composer.oversize_fallback", comment: "") as NSString, oversizeCount) as String)
        }
    }

    /// 按设置定的方式逐项定模式并起传（起传经 startUpload 分流；原图档的
    /// Plus 门在那里把关，非 Plus 静默按压缩走）。
    func applyUploadMode(_ mode: BearyUploadMode, for items: [ComposerImageItem]) {
        for item in items {
            guard item.key == nil, !item.failed, item.uploadMode == nil else { continue }
            item.uploadMode = mode
            if settlePickerLocalImage(item) { continue }
            if let image = item.imageView.image {
                startUpload(for: item, image: image)
            } else {
                markFailed(item)
            }
        }
        saveDraftNow()
        updatePublishState()
    }

    /// 原图起传：读 .orig、剥 GPS、按实测格式发；任一步失败 →
    /// 暂存失败态待重试，绝不回落压缩、绝不发带 GPS 原图。
    /// 可发格式见 BearyImagePrep.originalUploadMimeTypes
    /// （含 DNG 与 TIFF 系 RAW）；认不出的格式 .orig 原样暂存。
    /// 读盘／剥 GPS／缩略图／base64 全走 imagePrepQueue（见 uploadPrepared），
    /// 主线程只读预览图、置上传态、发令牌；令牌先发（与压缩路 startUpload
    /// 同款）：准备期间删图／裁剪推高代次，后台完成后的 uploadPrepared 凭
    /// 令牌校验作废，不起传。
    func startOriginalUpload(for item: ComposerImageItem) {
        // 只留本机开着／游客未登录不预上传原图到服务端；新建
        // 态同停（见 startUpload）。
        if !BearyGuestPublishPolicy.shouldPreuploadMedia(isLoggedIn: SessionManager.shared.isLoggedIn, deviceOnly: composerDeviceOnly) { return }
        if item.liveVideoMissing {
            showToast(message: NSLocalizedString("composer.livephoto.reselect", comment: ""))
            return
        }
        let previewImage = item.imageView.image
        let liveVideoData = item.liveVideoData
        let ownerAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId

        markUploading(item)
        updatePublishState()
        let token = issueUploadToken(for: item)
        imagePrepQueue.async { [weak self, weak item] in
            guard let self = self, let item = item else { return }
            var stripped: Data?
            var mime: String?
            var size: (width: Int, height: Int)?
            if let originalFile = item.originalFile,
               let rawData = BearyDraftImageStore.originalData(for: originalFile),
               let strippedData = BearyImagePrep.strippedGPSData(rawData),
               let detectedMime = BearyImagePrep.mimeType(of: strippedData),
               BearyImagePrep.originalUploadMimeTypes.contains(detectedMime),
               let pixelSize = BearyImagePrep.pixelSize(of: strippedData),
               pixelSize.width > 0, pixelSize.height > 0 {
                stripped = strippedData
                mime = detectedMime
                size = pixelSize
            }
            // 缩略图：复用已落盘的 480 thumb；读不到时从预览图现编。
            var thumbData: Data?
            if let name = item.localFile,
               let prepared = BearyDraftImageStore.existingPreparedJPEG(fullName: name, accountId: ownerAccountId) {
                thumbData = prepared.thumb
            }
            if thumbData == nil, let previewImage = previewImage {
                thumbData = BearyImagePrep.thumbData(previewImage, maxSide: 480)
            }
            // 原图不可用（读盘／剥 GPS／格式／尺寸任一失败）：暂存
            // 失败态待重试，绝不回落压缩（原画质定版）；.orig 字节
            // 原样留在盘上，用户重试或重选，不静默降质发布。
            let failOriginal: () -> Void = {
                DispatchQueue.main.async { [weak self, weak item] in
                    guard let self = self, let item = item else { return }
                    item.uploadMode = .original
                    item.fellBackFromOriginal = false
                    self.showToast(message: NSLocalizedString("composer.image.original_failed", comment: ""))
                    self.markFailed(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                }
            }
            guard let strippedData = stripped, let mimeType = mime, let pixelSize = size,
                  let thumb = thumbData, let previewImage = previewImage else {
                failOriginal()
                return
            }
            // DNG 与其余原图同路：本地／transport，不再走服务器分片（片5）。
            // uploadPrepared 内做 base64（原图不限大小＋实况视频），
            // 与压缩路同款走 imagePrepQueue，不占主线程；令牌校验在内。
            self.uploadPrepared(for: item, token: token, full: (data: strippedData, w: pixelSize.width, h: pixelSize.height), thumbData: thumb, image: previewImage, liveVideoData: liveVideoData, mimeType: mimeType)
        }
    }

    /// 流式读原图资源：边收边写临时文件，整段原图不常驻内存。
    /// 原图不限大小（媒体迁移片5：5MB 门拆除，含 DNG）——任何格式
    /// 都不截断。completion 在后台线程回调 (data, oversize)：oversize
    /// 恒为 false（保留签名兼容旧调用方）；取不到/读失败 data 为 nil。
    /// 临时文件只活到本次读取结束，各出口都删。
    func fetchOriginalResourceData(_ resource: PHAssetResource, completion: @escaping (Data?, Bool) -> Void) {
        readAssetResource(resource, maxBytes: nil) { outcome in
            if case .data(let data) = outcome {
                completion(data, false)
            } else {
                completion(nil, false)
            }
        }
    }

    /// Both Photos streams share one throwing writer and one success proof.
    /// Only a Live Photo paired video uses a byte limit.
    private func readAssetResource(_ resource: PHAssetResource, maxBytes: Int?,
                                   completion: @escaping (BearyResourceWriteSink.Outcome) -> Void) {
        let tempURL = BearyPaths.temporary.appendingPathComponent("beary-resource-\(UUID().uuidString)")
        guard let sink = BearyResourceWriteSink(url: tempURL, maxBytes: maxBytes) else {
            completion(.readFailed)
            return
        }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        let manager = PHAssetResourceManager.default()
        let requestID = manager.requestData(for: resource, options: options, dataReceivedHandler: { chunk in
            sink.append(chunk)
        }, completionHandler: { error in
            guard let outcome = sink.finish(resourceSucceeded: error == nil) else { return }
            completion(outcome)
        })
        sink.setCancellation { manager.cancelDataRequest(requestID) }
    }

    /// 按 PHPicker 的 NSItemProvider 取原图文件（不走 PHAsset、不需相册权限）。
    /// 旧实现用 PHAsset.fetchAssets(withLocalIdentifiers:) 取原图，但 App 从未
    /// 请求过相册权限（只用 PHPicker 选图，不弹权限框），无权限时 fetch 直接
    /// 回空、每张静图都被静默定为压缩，确认弹窗永不出现（2026-11-14 132 真机；
    /// 实况不受影响，它的原图来自已加载的 PHLivePhoto 对象）。
    /// itemProvider 的 loadFileRepresentation 不需相册权限即可取回原图文件；
    /// 取首个注册的图片类型标识（原格式在前）；原图不限大小（片5），
    /// oversize 恒为 false，取不到按取不到回。
    func fetchOriginalFile(provider: NSItemProvider, completion: @escaping (Data?, Bool) -> Void) {
        // 注册类型里第一个图片类型即原格式（heic/jpeg/png…）；通用 public.image
        // 在后，只在没有更具体的标识时才用它（此时系统可能转码，mime 判定兜底）。
        var typeIdentifier: String?
        for identifier in provider.registeredTypeIdentifiers {
            guard let type = UTType(identifier), type.conforms(to: .image) else { continue }
            if typeIdentifier == nil || type != .image {
                typeIdentifier = identifier
                if type != .image { break }
            }
        }
        guard let typeIdentifier = typeIdentifier else {
            completion(nil, false)
            return
        }
        provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
            guard let url = url, error == nil else {
                completion(nil, false)
                return
            }
            // 临时文件只在本次回调内有效：直接读字节（不限大小）。
            completion(try? Data(contentsOf: url), false)
        }
    }

    /// 按已取到的 .photo 资源取原图（实况路：livePhoto 自带资源，不用再取一次）。
    /// resource 为 nil 时直接按取不到回。
    func fetchOriginalPhotoResource(_ resource: PHAssetResource?, completion: @escaping (Data?, Bool) -> Void) {
        guard let resource = resource else {
            completion(nil, false)
            return
        }
        fetchOriginalResourceData(resource, completion: completion)
    }

    /// 原图落点判定（媒体迁移片5：原图不限大小，含 DNG；截图也要原图，
    /// 任何格式都可存 .orig）。原图最终走本地／transport（见发布中心
    /// 组装）；格式认不出仍原样存 .orig，发布时停单暂存重试。
    /// orig 落盘失败 → 原图档暂存失败态，省空间档按压缩计。
    /// .orig 写盘走 imagePrepQueue，落点回主线程
    /// 写回 item；调用方在 completion（主线程）里继续收尾。
    func applyOriginalData(_ data: Data, for item: ComposerImageItem, stillName: String,
                           pickerScope: BearyPickerPreviewScope? = nil, accountId: Int? = nil,
                           completion: @escaping () -> Void) {
        let clearTicket = editDocumentClearTicket
        let pinnedAccountId = accountId ?? composerOriginAccountId ?? BearyDraftStore.currentAccountId
        guard editDocumentClearIsCurrent else { return }
        imagePrepQueue.async { [weak self] in
            let savedOriginal: String?
            if let pickerScope {
                savedOriginal = Self.admittedPickerMediaWrite(pickerScope) {
                    BearyDraftImageStore.saveOriginal(data: data, forStill: stillName, accountId: accountId)
                }
            } else {
                savedOriginal = BearyLocalClearDurableState.withLocalMutation(clearTicket) {
                    BearyDraftImageStore.saveOriginal(data: data, forStill: stillName, accountId: pinnedAccountId)
                } ?? nil
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.editDocumentClearIsCurrent else { return }
                if let pickerScope {
                    guard pickerScope == self.currentPickerPreviewScope(allowBusyCompletion: true),
                          self.imageItems.contains(where: { $0 === item }),
                          item.localFile == stillName else {
                        Self.discardPickerPair(stillName, accountId: accountId, scope: pickerScope)
                        return
                    }
                }
                if let originalFile = savedOriginal {
                    item.originalFile = originalFile
                    item.originalBytes = data.count
                } else {
                    // 原图落盘失败：暂存失败态待重试，不按压缩计。
                    item.uploadMode = BearyUploadQuality.modeForNewImage
                }
                completion()
                if savedOriginal == nil, BearyUploadQuality.current == .original {
                    self.markFailed(item)
                    self.saveDraftNow()
                }
            }
        }
    }

    /// Plus 页（个人页皇冠点按同款呈现：窄屏全屏＋左缘右滑、宽屏默认呈现）。
    func presentPlusPage() {
        guard presentedViewController == nil else { return }
        let page = BearyPlusPageViewController(isPlus: BearyPlusGate.isRealPlus(user: SessionManager.shared.currentUser))
        if traitCollection.horizontalSizeClass == .compact {
            page.modalPresentationStyle = .fullScreen
            let edgeDismiss = BearyEdgeDismissController()
            edgeDismiss.attach(to: page)
            page.transitioningDelegate = edgeDismiss
            plusPageEdgeDismiss = edgeDismiss
        }
        present(page, animated: BearyMotion.animated(true))
    }

    func uploadedImageKeys() -> [String] {
        var keys: [String] = []
        // 2026-11-14：按 key 去重后返回——条里同 key 两项时 PUT 只发一次，
        // 服务端 ownImages 虽也去重，但本地先去重、不把重复项发出去。
        var seen = Set<String>()
        for item in imageItems {
            if let key = item.key, !seen.contains(key) {
                seen.insert(key)
                keys.append(key)
            }
        }
        // 内联图也进 images（按引用顺序，见 referencedGifKeys）：
        // 发布/更新/脏检查都走这里，删掉 GIF 后 key 不再进，GC 可回收。
        keys.append(contentsOf: referencedGifKeys())
        return keys
    }

    /// 已上传实况映射：静态图 key → 视频 key；无实况的图不进映射。
    /// 只有 key 与 liveVideoKey 双全的项才算实况已就绪（上传中/失败项本
    /// 就被发布拦截，不会走到这里；裁剪/删图后 liveVideoKey 已清）。
    func uploadedLiveVideos() -> [String: String] {
        var map: [String: String] = [:]
        for item in imageItems {
            if let key = item.key, let liveKey = item.liveVideoKey, !liveKey.isEmpty {
                map[key] = liveKey
            }
        }
        return map
    }
}
