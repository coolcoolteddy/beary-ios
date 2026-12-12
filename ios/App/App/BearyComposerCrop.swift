import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText

// O-2 拆分：编辑器裁剪与上传画质（自 BearyComposerViewController.swift 纯搬移，零行为变化）

extension BearyComposerViewController {

    // MARK: - 裁剪调整（C11：点缩略图主体进页；确认替换、取消不动）

    func presentCropEditor(for item: ComposerImageItem, source: UIImage) {
        // 磁盘读图是异步的：回到主线程时若已有弹窗在上（草稿箱等），不再叠页。
        if presentedViewController != nil { return }
        // Mantis 裁剪（3.1.1）：自由比例、可拖动，比例钮由库自带（原图／1:1／
        // 3:2／4:3／16:9 等）；确认先退场再回调；回调体（applyCroppedImage）未动。
        // 新写与编辑日记同走本入口（isEditMode 只区分标题与发布文案），一次改完。
        let cropVC = BearyMantisCrop.makeFreeCropViewController(image: source)
        let handler = BearyMantisCropHandler(onCrop: { [weak self, weak item] cropped in
            guard let self = self, let item = item else { return }
            self.applyCroppedImage(cropped, to: item)
        }, onFinished: { [weak self] in
            self?.mantisCropHandler = nil
        })
        mantisCropHandler = handler
        cropVC.delegate = handler
        present(cropVC, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    /// 确认裁剪：先在后台编一次码（失败则原图原样不动、只 toast），成功后才替换预览、
    /// 清掉旧 key（旧 key 指向未裁剪原图，不可复用；孤 key 残留与移除同款已知可接受）、
    /// 删旧本地对、落盘新图、走与选图同一份 uploadPrepared 上传；取消则全程不碰原项。
    /// 编辑模式同款：新 key 进 uploadedImageKeys，保存走 PUT，不碰草稿流。
    func applyCroppedImage(_ cropped: UIImage, to item: ComposerImageItem) {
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
            guard let full = BearyImagePrep.jpegData(cropped, maxSide: 1600, quality: 0.92),
                  let thumb = BearyImagePrep.thumbData(cropped, maxSide: 480) else {
                DispatchQueue.main.async {
                    self?.showToast(message: "裁剪保存失败，原图未改")
                }
                return
            }
            let saved = BearyDraftImageStore.save(fullData: full.data, thumbData: thumb, forAccount: pickAccountId)
            DispatchQueue.main.async {
                guard let self = self, let item = item else {
                    // 项已不在：本次落盘的临时文件清掉，不留孤文件。
                    if let saved = saved {
                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                    }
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
                if let saved = saved {
                    // A6：回填只认裁剪时固定的身份——切号/切篇后不把新图引用写进别的草稿，
                    // 本次临时文件直接清理（旧图、旧 key、旧预览一律不动）。
                    if BearyDraftStore.currentAccountId != pickAccountId || (pickDraftId != nil && self.currentDraftId != pickDraftId) {
                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                        return
                    }
                    // 落盘成功才替换预览、清旧 key、删旧本地对（旧 key 指向未裁剪
                    // 原图，不可复用；孤 key 残留与移除同款已知可接受）。
                    // 裁剪同样丢实况：帧已变，旧视频不再对应新帧，继续带旧视频
                    // 会播出与静态帧对不上的实况，故两字段同清、裁后按纯静态重传。
                    // B1：待传视频文件随旧本地对一起删（deletePair 按同 stem
                    // 删 mov，见 BearyDraftImageStore），字段与缺失旗标同清。
                    item.imageView.image = cropped
                    item.key = nil
                    item.liveVideoData = nil
                    item.liveVideoKey = nil
                    item.liveVideoFile = nil
                    item.liveVideoMissing = false
                    item.failed = false
                    item.localFile = saved
                    // 裁剪出的是新渲染图，无原图可保——方式定为压缩，
                    // 清原图引用，随后仍按现有路立即压缩上传。
                    item.uploadMode = .compressed
                    item.originalFile = nil
                    item.originalBytes = nil
                    item.originalOversize = false
                    item.fellBackFromOriginal = false
                    if let oldName = oldName, oldName != saved {
                        // P2-11：旧图走后台队列删（新图已替换进 imageItems，
                        // 随后 saveDraftNow 按替换后状态落盘）。
                        BearyDraftImageStore.deletePairsIfUnreferencedAsync([oldName], excludingDraftId: self.currentDraftId, forAccount: self.composerOriginAccountId ?? BearyDraftStore.currentAccountId)
                    }
                } else {
                    // P1-19：落盘失败时旧文件、旧 key、旧预览一律不动，只 toast，
                    // 不删原图、不走上传——失败的裁剪不丢原图。
                    self.showToast(message: "裁剪保存失败，原图未改")
                    return
                }
                if self.isEditMode {
                    self.markUploading(item)
                    self.saveDraftNow()
                    self.updatePublishState()
                    // R22-#6：裁剪重传同样先发令牌：编码期间删图作废令牌后，
                    // 编码完成也不起传。
                    let token = self.issueUploadToken(for: item)
                    self.imagePrepQueue.async { [weak self, weak item] in
                        self?.uploadPrepared(for: item, token: token, full: full, thumbData: thumb, image: cropped)
                    }
                } else {
                    // 新模型：裁剪只换本地文件，不上传；发布时统一上传。
                    self.saveDraftNow()
                    self.updatePublishState()
                }
            }
        }
    }

    @objc func didTapAddImage() {
        // P2：9 图上限到达时不再完全静默，给 toast（不改按钮置灰口径）。
        // 9 张只数照片条，自定义表情不占名额（2026-11-20 Li 定；发布时
        // 服务端同口径，内联 [gif:] key 不进 9 张计数）。
        // 视频入口已并进本选择器（2026-12-10 Li 定：视频按钮去掉，点图片
        // 按钮可同时选照片或视频）：9 图满且已有视频时才拦截；图满但无视频
        // 时仍开选择器供选视频（本轮只接一段视频，见 picker 回调里的视频分流）。
        if imageItems.count >= BearyComposerViewController.maxImages && videoItem != nil {
            showToast(message: NSLocalizedString("timeline.toast.max_images", comment: ""))
            return
        }
        var config = PHPickerConfiguration()
        // 无视频时多留 1 个名额给视频；已有视频时不再多留。
        config.selectionLimit = remainingImageSlots() + (videoItem == nil ? 1 : 0)
        // 实况：filter 含 livePhotos，实况资产才能以 PHLivePhoto 取到视频部分；
        // 非实况资产仍走原 UIImage 路径（见 picker 分流），filter 本身不改上限与顺序。
        // 视频：filter 含 videos，视频资产在回调里按条分流走视频日记路。
        config.filter = .any(of: [.images, .livePhotos, .videos])
        config.selection = .ordered
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: BearyMotion.animated(true))
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        // 自定义心情图分流：上传入口弹的相册走 handleGIFPickerResults（GIF 原始文件
        // 或常规图照片口径），不走下面照片/实况路。
        if gifPickerActive {
            handleGIFPickerResults(picker: picker, results: results)
            return
        }
        picker.dismiss(animated: BearyMotion.animated(true))
        // 视频分流用到的本轮标记：didRouteVideo 本轮已接一段视频；两个 toast
        // 各只弹一次（多余视频／超限照片都只提示一次，不逐条弹）。
        var didRouteVideo = false
        var didWarnVideoOnlyOne = false
        var didWarnImageLimit = false
        for result in results {
            let provider = result.itemProvider
            // 视频分流：纯视频资产走视频日记路（单段；已有视频或本轮已接一段
            // 时 toast 说明，不静默替换）。实况照片也带视频资源，用
            // canLoadObject(PHLivePhoto) 排除，仍走下面的实况路。
            if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
                && !provider.canLoadObject(ofClass: PHLivePhoto.self) {
                if videoItem != nil || didRouteVideo {
                    if !didWarnVideoOnlyOne {
                        didWarnVideoOnlyOne = true
                        showToast(message: NSLocalizedString("composer.video.only_one", comment: ""))
                    }
                } else {
                    didRouteVideo = true
                    handleVideoPickerResult(result)
                }
                continue
            }
            // 9 图满时照片不再 break：后面可能还有视频结果要分流；超限照片
            // 只 toast 一次、其余跳过。
            if imageItems.count >= BearyComposerViewController.maxImages {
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
            if provider.canLoadObject(ofClass: PHLivePhoto.self) {
                let item = createImageItem(localImage: nil, key: nil, uploading: true, localFile: nil, failed: false)
                insertImageItem(item)
                // 上传画质：本项进待定批（压缩落盘＋原图取文件都 settled 才收尾定方式）。
                pendingChoiceAwaiting.append(item)
                pendingChoiceBatchItems.append(item)
                provider.loadObject(ofClass: PHLivePhoto.self) { [weak self, weak item] object, _ in
                    guard let livePhoto = object as? PHLivePhoto else {
                        DispatchQueue.main.async {
                            guard let self = self, let item = item else { return }
                            self.removeImageItem(item)
                            self.showToast(message: NSLocalizedString("composer.livephoto.unread_video_not_added", comment: ""))
                        }
                        return
                    }
                    let resources = PHAssetResource.assetResources(for: livePhoto)
                    guard let videoResource = resources.first(where: { $0.type == .pairedVideo }) else {
                        DispatchQueue.main.async {
                            guard let self = self, let item = item else { return }
                            self.removeImageItem(item)
                            self.showToast(message: NSLocalizedString("composer.livephoto.unread_video_not_added", comment: ""))
                        }
                        return
                    }
                    // R22 #9：实况视频流式写临时文件 + 提前截断——dataReceivedHandler
                    // 每收到一块就追加写盘、只记字节数，整段视频不再常驻内存；
                    // 累计超 10MB 立即取消资源请求，不等读完；临时文件只活到本次
                    // 读取结束，各出口都删。10MB 上限本身不动（仍是上传接受上限）。
                    let videoTempURL = FileManager.default.temporaryDirectory.appendingPathComponent("beary-live-\(UUID().uuidString).mov")
                    guard FileManager.default.createFile(atPath: videoTempURL.path, contents: nil),
                          let videoHandle = try? FileHandle(forWritingTo: videoTempURL) else {
                        DispatchQueue.main.async {
                            guard let self = self, let item = item else { return }
                            self.removeImageItem(item)
                            self.showToast(message: NSLocalizedString("composer.livephoto.read_failed_not_added", comment: ""))
                        }
                        return
                    }
                    var videoBytes = 0
                    var videoOverLimit = false
                    var videoRequestID: PHAssetResourceDataRequestID = 0
                    // iCloud 照片：默认 options 不允许联网，原图只在本地时才
                    // 读得出；开了「优化储存空间」的实况会直接读失败、整张图被
                    // 移除。显式允许联网（PHPicker 的 loadObject 本就自动下载，
                    // 这里须手动开），失败口径与 toast 不变。
                    let videoOptions = PHAssetResourceRequestOptions()
                    videoOptions.isNetworkAccessAllowed = true
                    videoRequestID = PHAssetResourceManager.default().requestData(for: videoResource, options: videoOptions, dataReceivedHandler: { chunk in
                        guard !videoOverLimit else { return }
                        videoHandle.write(chunk)
                        videoBytes += chunk.count
                        if videoBytes > BearyLivePhoto.maxVideoBytes {
                            videoOverLimit = true
                            try? FileManager.default.removeItem(at: videoTempURL)
                            PHAssetResourceManager.default().cancelDataRequest(videoRequestID)
                        }
                    }, completionHandler: { [weak self, weak item] error in
                        // 读盘在后台线程做（completionHandler 本就不在主线程）：
                        // 先关句柄再读文件，超限/失败/读完都删临时文件。
                        try? videoHandle.close()
                        let rawVideoData: Data? = videoOverLimit ? nil : try? Data(contentsOf: videoTempURL)
                        try? FileManager.default.removeItem(at: videoTempURL)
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
                            guard let self = self, let item = item else { return }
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
                            if error != nil || videoStripFailed {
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
                                    guard let self = self, let item = item else { return }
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
                                    item.imageView.image = image
                                    // A6：选图时固定账号与草稿 ID——后台落盘与回填一律用这份身份。
                                    let pickAccountId = BearyDraftStore.currentAccountId
                                    let pickDraftId = self.currentDraftId
                                    // 原图确认：与静态路同款——先落盘再取原图，不上传，等用户
                                    // 在确认弹窗里选了原图/压缩再传（见本块末尾）。
                                    // 令牌不在此处发：上传在用户选定方式后才发起（见 startUpload /
                                    // startOriginalUpload 的 issueUploadToken），编码期间删图由
                                    // stillThere 门 + notePickPrepFinished 兜底。
                                    // 实况路用 livePhoto 自带的 .photo 资源取原图（不用再取一次）；
                                    // 无 .photo 资源时按取不到计。
                                    let photoResource = resources.first(where: { $0.type == .photo }) ?? resources.first(where: { $0.type == .fullSizePhoto })
                                    self.imagePrepQueue.async { [weak self, weak item] in
                                        guard let full = BearyImagePrep.jpegData(image, maxSide: 1600, quality: 0.92),
                                              let thumb = BearyImagePrep.thumbData(image, maxSide: 480) else {
                                            DispatchQueue.main.async {
                                                guard let self = self, let item = item else { return }
                                                self.markFailed(item)
                                                self.saveDraftNow()
                                                self.updatePublishState()
                                                self.notePickPrepFinished(item)
                                            }
                                            return
                                        }
                                        let saved = BearyDraftImageStore.save(fullData: full.data, thumbData: thumb, forAccount: pickAccountId)
                                        // B1：实况视频随静图落盘（与静图同 stem 的 <uuid>.mov，
                                        // 在 imagePrepQueue 上写盘，不占主线程；只写一次，
                                        // 之后 saveDraftNow 即带上 liveVideoFile，杀 App
                                        // 后仍可从草稿读回续传。写盘失败时 liveVideoFile
                                        // 留空，本轮仍凭内存 liveVideoData 上传。
                                        let videoFile: String?
                                        if let saved = saved, let videoData = item?.liveVideoData {
                                            videoFile = BearyDraftImageStore.saveVideo(data: videoData, forStill: saved)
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
                                                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                                                    }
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
                                                    self.notePickPrepFinished(item)
                                                    return
                                                }
                                                if item.localFile != nil {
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
                                                let finishPrep = { [weak self, weak item] in
                                                    guard let self = self, let item = item else { return }
                                                    if let videoFile = videoFile {
                                                        item.liveVideoFile = videoFile
                                                    }
                                                    // 准备完成即停占位转圈：建项时的 uploading=true 只是
                                                    // “正在准备图片”占位、不是在途上传；已定为压缩的项
                                                    // 也须清掉，否则批收尾的 !item.uploading 门禁拦住它、
                                                    // 上传从不起传，圈永久转。真正上传由批收尾起传
                                                    //（startUpload → markUploading）重新置态。
                                                    self.markUploadIdle(item)
                                                    self.saveDraftNow()
                                                    self.updatePublishState()
                                                    self.notePickPrepFinished(item)
                                                }
                                                if let saved = saved {
                                                    // A6：回填只认选图时固定的身份——切号/切篇后不把引用写进别的草稿，
                                                    // 本次临时文件直接清理。
                                                    if BearyDraftStore.currentAccountId != pickAccountId || (pickDraftId != nil && self.currentDraftId != pickDraftId) {
                                                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                                                        // 身份已变：本项只剩预览图可传，按压缩计。
                                                        item.uploadMode = .compressed
                                                        // 已定项也清占位上传态，否则批收尾跳过它、圈永久转。
                                                        self.markUploadIdle(item)
                                                        self.notePickPrepFinished(item)
                                                        return
                                                    }
                                                    item.localFile = saved
                                                    // 原图落点（见 applyOriginalData）：≤5MB 才存 .orig、保持方式未定；
                                                    // 超限打标回落；格式不限（截图等任何格式都可原图）。
                                                    if let fetchedData = fetchedData {
                                                        self.applyOriginalData(fetchedData, for: item, stillName: saved, completion: finishPrep)
                                                    } else if fetchedOversize {
                                                        item.originalOversize = true
                                                        item.uploadMode = .compressed
                                                        item.fellBackFromOriginal = true
                                                        finishPrep()
                                                    } else {
                                                        item.uploadMode = .compressed
                                                        finishPrep()
                                                    }
                                                } else {
                                                    // 压缩落盘失败：无本地文件即无原图可存，按压缩计；
                                                    // 上传时走 startUpload 的重编兜底（见上传入口）。
                                                    item.uploadMode = .compressed
                                                    finishPrep()
                                                }

                                            }
                                        }
                                    }
                                }
                            }
                        }
                    })
                }
                continue
            }
            if !provider.canLoadObject(ofClass: UIImage.self) {
                continue
            }
            // 先按选择顺序占位建项（转圈态），加载完成后再填图上传：
            // 异步加载各图快慢不一，旧写法按完成顺序建项会打乱用户选图顺序。
            // 占位项计入 9 张上限，发布在上传完成前保持禁用，与原有联动一致。
            let item = createImageItem(localImage: nil, key: nil, uploading: true, localFile: nil, failed: false)
            insertImageItem(item)
            // 上传画质：本项进待定批（压缩落盘＋原图取文件都 settled 才收尾定方式）。
            pendingChoiceAwaiting.append(item)
            pendingChoiceBatchItems.append(item)
            provider.loadObject(ofClass: UIImage.self) { [weak self, weak item] object, _ in
                DispatchQueue.main.async {
                    guard let self = self, let item = item else { return }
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
                    item.imageView.image = image
                    // A6：选图时固定账号与草稿 ID——后台落盘与回填一律用这份身份。
                    let pickAccountId = BearyDraftStore.currentAccountId
                    let pickDraftId = self.currentDraftId
                    // 原图确认：先落盘再取原图，选完图立刻有本地文件、杀 App 也不丢图，
                    // 但不上传——等用户在确认弹窗里选了原图/压缩再传（见本块末尾）。
                    // 编码 + 落盘 + 取原图序列化全走后台队列，只编一次（旧写法落盘编一次、
                    // startUpload 又编一次）；主线程只填图与更新 UI。
                    // 令牌不在此处发：上传在用户选定方式后才发起（见 startUpload /
                    // startOriginalUpload 的 issueUploadToken），编码期间删图由
                    // stillThere 门 + notePickPrepFinished 兜底。
                    self.imagePrepQueue.async { [weak self, weak item] in
                        guard let full = BearyImagePrep.jpegData(image, maxSide: 1600, quality: 0.92),
                              let thumb = BearyImagePrep.thumbData(image, maxSide: 480) else {
                            DispatchQueue.main.async {
                                guard let self = self, let item = item else { return }
                                self.markFailed(item)
                                self.saveDraftNow()
                                self.updatePublishState()
                                self.notePickPrepFinished(item)
                            }
                            return
                        }
                        let saved = BearyDraftImageStore.save(fullData: full.data, thumbData: thumb, forAccount: pickAccountId)
                        // 原图取文件（异步回调，仍在后台）：需 still 名派生 .orig 名，
                        // 故在压缩落盘之后；取不到/超限/格式不对都按已定口径落点，
                        // 见 fetchOriginalFile 的 completion 语义。
                        self?.fetchOriginalFile(provider: provider) { [weak self, weak item] fetchedData, fetchedOversize in
                            DispatchQueue.main.async {
                                guard let self = self, let item = item else {
                                    if let saved = saved {
                                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                                    }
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
                                    self.notePickPrepFinished(item)
                                    return
                                }
                                if item.localFile != nil {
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
                                let finishPrep = { [weak self, weak item] in
                                    guard let self = self, let item = item else { return }
                                    // 准备完成即停占位转圈：建项时的 uploading=true 只是
                                    // “正在准备图片”占位、不是在途上传；已定为压缩的项
                                    // 也须清掉，否则批收尾的 !item.uploading 门禁拦住它、
                                    // 上传从不起传，圈永久转。真正上传由批收尾起传
                                    //（startUpload → markUploading）重新置态。
                                    self.markUploadIdle(item)
                                    self.saveDraftNow()
                                    self.updatePublishState()
                                    self.notePickPrepFinished(item)
                                }
                                if let saved = saved {
                                    // A6：回填只认选图时固定的身份——切号/切篇后不把引用写进别的草稿，
                                    // 本次临时文件直接清理。
                                    if BearyDraftStore.currentAccountId != pickAccountId || (pickDraftId != nil && self.currentDraftId != pickDraftId) {
                                        BearyDraftImageStore.deletePair(fullName: saved, accountId: pickAccountId)
                                        // 身份已变：本项只剩预览图可传，按压缩计。
                                        item.uploadMode = .compressed
                                        // 已定项也清占位上传态，否则批收尾跳过它、圈永久转。
                                        self.markUploadIdle(item)
                                        self.notePickPrepFinished(item)
                                        return
                                    }
                                    item.localFile = saved
                                    // 原图落点（见 applyOriginalData）：≤5MB 才存 .orig、保持方式未定；
                                    // 超限打标回落；格式不限（截图等任何格式都可原图）。
                                    if let fetchedData = fetchedData {
                                        self.applyOriginalData(fetchedData, for: item, stillName: saved, completion: finishPrep)
                                    } else if fetchedOversize {
                                        item.originalOversize = true
                                        item.uploadMode = .compressed
                                        item.fellBackFromOriginal = true
                                        finishPrep()
                                    } else {
                                        item.uploadMode = .compressed
                                        finishPrep()
                                    }
                                } else {
                                    // 压缩落盘失败：无本地文件即无原图可存，按压缩计；
                                    // 上传时走 startUpload 的重编兜底（见上传入口）。
                                    item.uploadMode = .compressed
                                    finishPrep()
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
        // 只留本机开着／游客未登录不预上传服务端（照片/原图/
        // DNG 全拦）：本地字节在，发布走本地；旧失败态只是预
        // 上传失败，清掉不拦发布、不标新失败态。
        if !BearyGuestPublishPolicy.shouldPreuploadMedia(isLoggedIn: SessionManager.shared.isLoggedIn, deviceOnly: composerDeviceOnly) {
            if item.localFile != nil { item.failed = false }
            markUploadIdle(item)
            saveDraftNow()
            updatePublishState()
            return
        }
        // 全本地媒体第一片（2026-12-12）：新建态选图不起传——本地文件已落盘，
        // 发布时由发布中心按同步路统一处理，选图不等上传直接能用。编辑态
        // 保存仍走 PUT 需 server key，预上传暂留（后续片）。本地文件在时
        // 旧失败态只是预上传失败，清掉不拦发布；字节真坏时发布中心读盘
        // 失败会停单保留草稿，不静默发坏图。
        if !isEditMode {
            if item.localFile != nil { item.failed = false }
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
            // 旧草稿缺文件/读不出时走现有编码兜底。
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
            // 重试/续传：实况项带上内存里的 liveVideoData 一起重传；静态项
            // liveVideoData 为 nil，uploadPrepared 内不附带视频，路径不动。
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
        if !BearyGuestPublishPolicy.shouldPreuploadMedia(isLoggedIn: SessionManager.shared.isLoggedIn, deviceOnly: composerDeviceOnly) || !isEditMode {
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
        guard isEditMode else { return }
        let pending = imageItems
        for item in pending {
            if item.key != nil || item.uploading || item.failed || item.liveVideoMissing {
                continue
            }
            // 未定方式的项不自动续传——方式在选图收尾或草稿恢复时已定；
            // 万一仍为 nil，跳过，等下次恢复定方式后再续传。
            if item.uploadMode == nil {
                continue
            }
            guard let name = item.localFile else { continue }
            let ownerAccountId = composerOriginAccountId ?? BearyDraftStore.currentAccountId
            imagePrepQueue.async { [weak self, weak item] in
                let image = BearyDraftImageStore.image(for: name, accountId: ownerAccountId)
                DispatchQueue.main.async {
                    guard let self = self, let item = item else { return }
                    var stillThere = false
                    for existing in self.imageItems {
                        if existing === item {
                            stillThere = true
                        }
                    }
                    if !stillThere {
                        return
                    }
                    if let image = image {
                        self.startUpload(for: item, image: image)
                    } else {
                        self.markFailed(item)
                    }
                }
            }
        }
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
        item.removeButton.accessibilityLabel = "删除图片"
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

    /// 批内全部准备完成后的收尾：先起传本批已定项（准备中已回落压缩的项）；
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
        for item in batch {
            if item.key == nil, !item.uploading, !item.failed, item.uploadMode != nil,
               let image = item.imageView.image {
                startUpload(for: item, image: image)
            }
        }
        let undecided = liveBatch.filter { $0.key == nil && !$0.failed && $0.uploadMode == nil }
        if !undecided.isEmpty {
            applyUploadMode(BearyUploadQuality.modeForNewImage, for: undecided)
        }
        if oversizeCount > 0 {
            showToast(message: String(format: NSLocalizedString("composer.oversize_fallback", comment: ""), oversizeCount))
        }
    }

    /// 按设置定的方式逐项定模式并起传（起传经 startUpload 分流；原图档的
    /// Plus 门在那里把关，非 Plus 静默按压缩走）。
    func applyUploadMode(_ mode: BearyUploadMode, for items: [ComposerImageItem]) {
        for item in items {
            guard item.key == nil, !item.failed, item.uploadMode == nil else { continue }
            item.uploadMode = mode
            if let image = item.imageView.image {
                startUpload(for: item, image: image)
            } else {
                markFailed(item)
            }
        }
        saveDraftNow()
        updatePublishState()
    }

    /// 原图起传：读 .orig、剥 GPS、按实测格式发；任一步失败 → 回落压缩并提示，
    /// 绝不发带 GPS 或格式不明的原图。可发格式见
    /// BearyImagePrep.originalUploadMimeTypes（与服务端 allowlist 同口径）；
    /// DNG（ProRAW，2026-12-11 Li 定做）走分片上传（见本函数内 DNG 分支），
    /// 其余 RAW（TIFF/CR2/NEF/ARW）mimeType 认不出，仍回落压缩并提示。
    /// 读盘／剥 GPS／缩略图／base64 全走 imagePrepQueue（见 uploadPrepared），
    /// 主线程只读预览图、置上传态、发令牌；令牌先发（与压缩路 startUpload
    /// 同款）：准备期间删图／裁剪推高代次，后台完成后的 uploadPrepared 凭
    /// 令牌校验作废，不起传。
    func startOriginalUpload(for item: ComposerImageItem) {
        // 只留本机开着／游客未登录不预上传原图到服务端；新建
        // 态同停（见 startUpload）。
        if !BearyGuestPublishPolicy.shouldPreuploadMedia(isLoggedIn: SessionManager.shared.isLoggedIn, deviceOnly: composerDeviceOnly) || !isEditMode { return }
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
            // 回落压缩（主线程：UI 写 + 起传入口都在主线程）。DNG tmp
            // 写盘失败也走这里，与校验失败同一口径。
            let fallBackToCompressed: () -> Void = {
                DispatchQueue.main.async { [weak self, weak item] in
                    guard let self = self, let item = item else { return }
                    item.uploadMode = .compressed
                    item.fellBackFromOriginal = true
                    self.showToast(message: "原图处理失败，已按压缩上传")
                    if let image = item.imageView.image {
                        self.startUpload(for: item, image: image)
                    } else {
                        self.markFailed(item)
                        self.saveDraftNow()
                        self.updatePublishState()
                    }
                }
            }
            guard let strippedData = stripped, let mimeType = mime, let pixelSize = size,
                  let thumb = thumbData, let previewImage = previewImage else {
                fallBackToCompressed()
                return
            }
            // DNG 分片路（2026-12-11 ProRAW/DNG 支持）：剥完 GPS 的 DNG
            // 写 tmp 文件 → BearyImageChunkedUpload.upload 分片上传
            // （init→顺序传片→complete；init 带缩略图，complete 可选
            // liveVideoData）。成功走与 uploadPrepared 同款收尾：
            // markUploaded、记 liveVideoKey、删本地 .orig 与 mov、存草稿；
            // 失败只亮重试态（点图重试再起传）。其余格式一字不动。
            if mimeType == "image/dng" {
                let uploadGeneration = token.generation
                let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("beary-dng-\(UUID().uuidString)")
                do {
                    try strippedData.write(to: tempURL, options: .atomic)
                } catch {
                    fallBackToCompressed()
                    return
                }
                BearyImageChunkedUpload.upload(
                    fileURL: tempURL, width: pixelSize.width, height: pixelSize.height,
                    fileSize: strippedData.count, thumbData: thumb, liveVideoData: liveVideoData,
                    progress: { [weak self, weak item] sent, expected in
                        guard let self = self, let item = item else { return }
                        self.updateUploadProgress(for: item, generation: uploadGeneration, sent: sent, expected: expected)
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
                        return uploadGeneration != item.uploadGeneration
                    },
                    completion: { [weak self, weak item] result in
                        try? FileManager.default.removeItem(at: tempURL)
                        guard let self = self, let item = item else { return }
                        var stillThere = false
                        for existing in self.imageItems {
                            if existing === item {
                                stillThere = true
                            }
                        }
                        if !stillThere || uploadGeneration != self.lockedUploadGeneration(of: item) {
                            return
                        }
                        self.lockedClearUploadTask(of: item)
                        switch result {
                        case .success(let uploaded):
                            // 回包校验已在 BearyImageChunkedUpload 内完成：
                            // key 缺失走 .failure（见该文件），到这里 key 在。
                            guard let key = uploaded.key, !key.isEmpty else {
                                self.markFailed(item)
                                self.saveDraftNow()
                                self.updatePublishState()
                                return
                            }
                            self.markUploaded(item, key: key)
                            item.liveVideoKey = uploaded.liveKey
                            item.liveVideoData = nil
                            if let videoFile = item.liveVideoFile {
                                item.liveVideoFile = nil
                                BearyDraftImageStore.deleteVideo(videoFile)
                            }
                            if let originalFile = item.originalFile {
                                item.originalFile = nil
                                BearyDraftImageStore.deleteOriginal(originalFile)
                            }
                            item.imageView.image = previewImage
                            self.scheduleDraftSave()
                            self.updatePublishState()
                        case .failure(let error):
                            if case .cancelled = error { return }
                            self.markFailed(item)
                            self.saveDraftNow()
                            self.updatePublishState()
                        }
                    })
                return
            }
            // uploadPrepared 内做 base64（最大 5MB 原图 + 10MB 实况视频），
            // 与压缩路同款走 imagePrepQueue，不占主线程；令牌校验在内。
            self.uploadPrepared(for: item, token: token, full: (data: strippedData, w: pixelSize.width, h: pixelSize.height), thumbData: thumb, image: previewImage, liveVideoData: liveVideoData, mimeType: mimeType)
        }
    }

    /// 流式读原图资源（实况视频同款提前截断）：边收边写临时文件、只记字节数，
    /// 整段原图不常驻内存；累计超 maxOriginalBytes 立即取消请求。
    /// DNG 不限大小（2026-12-11 Li 定取消 5MB 上限；ProRAW 走分片上传）：
    /// 实况照片的 .photo 资源是 com.adobe.raw-image 时不截断；
    /// 其余格式仍按旧口径超限截断。
    /// completion 在后台线程回调 (data, oversize)：超限时 data 为 nil、
    /// oversize 为 true；取不到/读失败时 data 为 nil、oversize 为 false。
    /// 临时文件只活到本次读取结束，各出口都删。
    func fetchOriginalResourceData(_ resource: PHAssetResource, completion: @escaping (Data?, Bool) -> Void) {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("beary-original-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: tempURL.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: tempURL) else {
            completion(nil, false)
            return
        }
        var totalBytes = 0
        var overLimit = false
        var requestID: PHAssetResourceDataRequestID = 0
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        // DNG 不限大小：资源是 RAW 时不截断（见本函数头）。
        let isRAW = UTType(resource.uniformTypeIdentifier)?.conforms(to: .rawImage) ?? false
        requestID = PHAssetResourceManager.default().requestData(for: resource, options: options, dataReceivedHandler: { chunk in
            guard !overLimit else { return }
            handle.write(chunk)
            totalBytes += chunk.count
            if !isRAW, totalBytes > Self.maxOriginalBytes {
                overLimit = true
                try? FileManager.default.removeItem(at: tempURL)
                PHAssetResourceManager.default().cancelDataRequest(requestID)
            }
        }, completionHandler: { _ in
            try? handle.close()
            let data: Data? = overLimit ? nil : try? Data(contentsOf: tempURL)
            try? FileManager.default.removeItem(at: tempURL)
            completion(data, overLimit)
        })
    }

    /// 按 PHPicker 的 NSItemProvider 取原图文件（不走 PHAsset、不需相册权限）。
    /// 旧实现用 PHAsset.fetchAssets(withLocalIdentifiers:) 取原图，但 App 从未
    /// 请求过相册权限（只用 PHPicker 选图，不弹权限框），无权限时 fetch 直接
    /// 回空、每张静图都被静默定为压缩，确认弹窗永不出现（2026-11-14 132 真机；
    /// 实况不受影响，它的原图来自已加载的 PHLivePhoto 对象）。
    /// itemProvider 的 loadFileRepresentation 不需相册权限即可取回原图文件；
    /// 取首个注册的图片类型标识（原格式在前），超 5MB 按超限回、其余取不到
    /// 按取不到回，与旧接口同一 completion 语义（data, oversize）。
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
        // DNG 不限大小（2026-12-11 Li 定取消 5MB 上限；ProRAW 走分片上传）：
        // 类型标识是 RAW 时不按超限回；其余格式仍按旧口径超 5MB 回超限。
        let isRAW = UTType(typeIdentifier)?.conforms(to: .rawImage) ?? false
        provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
            guard let url = url, error == nil else {
                completion(nil, false)
                return
            }
            // 临时文件只在本次回调内有效：先判大小、再读字节。
            if !isRAW, let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
               size.intValue > Self.maxOriginalBytes {
                completion(nil, true)
                return
            }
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

    /// 原图落点判定（Li 2026-11-12 定：原图只放 5MB 以内；2026-12-11 Li 定
    /// 取消 5MB 上限：DNG（ProRAW）不限大小、走分片上传，其余格式仍走
    /// 5MB 单发上限；2026-11-18 Li 定：截图也要原图——格式门槛去掉，
    /// 任何格式都可存 .orig、进待确认集；
    /// 原图是否真能发由起传时按实测格式与服务端口径再判（见 startOriginalUpload），
    /// 发不出时按现有路回落压缩并提示。超限（>5MB）在取原图时已提前截断，
    /// 不进这里（见 fetchOriginalResourceData）。orig 落盘失败 → 按压缩计，不卡住。
    /// .orig 写盘（最大 5MB）走 imagePrepQueue，落点回主线程
    /// 写回 item；调用方在 completion（主线程）里继续收尾。
    func applyOriginalData(_ data: Data, for item: ComposerImageItem, stillName: String, completion: @escaping () -> Void) {
        imagePrepQueue.async {
            let savedOriginal = BearyDraftImageStore.saveOriginal(data: data, forStill: stillName)
            DispatchQueue.main.async {
                if let originalFile = savedOriginal {
                    item.originalFile = originalFile
                    item.originalBytes = data.count
                } else {
                    item.uploadMode = .compressed
                }
                completion()
            }
        }
    }

    /// Plus 页（个人页皇冠点按同款呈现：窄屏全屏＋左缘右滑、宽屏默认呈现）。
    func presentPlusPage() {
        guard !BearyPlusGate.hidePlusForLaunch else { return }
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
