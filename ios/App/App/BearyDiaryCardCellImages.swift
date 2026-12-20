import UIKit

// O-2 拆分：图片条捏合／槽位／渲染（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）

extension BearyDiaryCardCell {

    func installImageStripPinch() {
        stripPinch.install(target: self, action: #selector(imageStripPinched(_:)), delegate: self, on: imagesScrollView)
    }

    /// 捏合跟手圆角（共享状态机入口）。
    func applyImageStripCornerRadius(progress: CGFloat) {
        stripPinch.applyCornerRadius(imageSlots, progress: progress)
    }

    /// 展示审计 G7-07：灯箱关场回当前图——按下标取槽位在 window 下的矩形与焦点视图；
    /// 槽位隐藏（未用）或被图片条横向滚出视口时返回 nil，走淡出兜底。
    func imageSlotOrigin(at index: Int) -> (frame: CGRect, element: UIView?)? {
        // 九宫格档：原处在内联网格里（图片条已隐藏），走网格的同款回位。
        if !inlineGridView.isHidden {
            return inlineGridView.origin(at: index)
        }
        guard index >= 0, index < imageSlots.count else { return nil }
        let slot = imageSlots[index]
        guard !slot.isHidden else { return nil }
        let frame = slot.convert(slot.bounds, to: nil)
        let visible = imagesScrollView.convert(imagesScrollView.bounds, to: nil)
        guard frame.intersects(visible) else { return nil }
        return (frame: frame, element: slot)
    }

    @objc func imageStripPinched(_ gesture: UIPinchGestureRecognizer) {
        // 轮播档不捏合（整页滚动，间距恒 0；捏合只在横列档）。
        // 日记上锁泡沫盖着时不捏合（图在泡沫下变形漏轮廓）。
        guard !imageCarousel.isActive, !isLockFoamActive else { return }
        stripPinch.handle(gesture, slots: imageSlots, stack: imagesStack, scrollView: imagesScrollView, visibleCount: imageSlots.filter { !$0.isHidden }.count, settleDuration: BearyMotion.normal)
    }

    func resetImageStripPinch() {
        stripPinch.reset(slots: imageSlots, stack: imagesStack, scrollView: imagesScrollView)
    }

    /// 内联九宫格点格：与图片条 imageTapped 同款分发——feed 走 onImageTapped，
    /// 个人页走 onTapImages（下标与 keys 均与图片条同一口径，容器开灯箱）。
    func inlineGridCellTapped(index: Int, frame: CGRect?, thumbnail: UIImage?) {
        guard index >= 0, index < currentImageKeys.count else { return }
        // 日记上锁：九宫格点格先验锁，泡沫消散后才开灯箱。
        guardLockAccessThen { [weak self] in
            guard let self = self else { return }
            if self.cardMode == .feed {
                self.onImageTapped?(index, frame, thumbnail)
            } else {
                self.onTapImages?(self.currentImageKeys, index, frame, thumbnail)
            }
        }
    }

    func makeImageSlots() {
        guard imageSlots.isEmpty else { return }
        for index in 0..<9 {
            let slot = UIImageView()
            slot.translatesAutoresizingMaskIntoConstraints = false
            // 槽底色各保各的：首页 line、个人主页 surface2。
            slot.backgroundColor = cardMode == .feed ? BearyColors.line : BearyColors.surface2
            slot.contentMode = .scaleAspectFill
            slot.accessibilityIgnoresInvertColors = true
            slot.clipsToBounds = true
            slot.layer.cornerRadius = BearyCorners.single
            slot.isUserInteractionEnabled = true
            slot.tag = index
            slot.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(imageTapped(_:))))
            slot.isHidden = true
            let liveView = BearyLivePhotoView(contentMode: .aspectFill)
            slot.addSubview(liveView)
            NSLayoutConstraint.activate([
                liveView.topAnchor.constraint(equalTo: slot.topAnchor),
                liveView.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
                liveView.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
                liveView.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
            ])
            imageSlotLiveViews.append(liveView)
            imageSlotLivePresses.append(nil)
            imagesStack.addArrangedSubview(slot)
            let widthConstraint = slot.widthAnchor.constraint(equalToConstant: 280)
            // 隐藏槽位时 UIStackView 的 UISV-hiding 约束需压过槽位宽度：
            // 宽约束降到 999（仍主导宽度、捏合改 constant 不受影响），
            // 高度约束不动。
            widthConstraint.priority = UILayoutPriority(999)
            imageSlotWidthConstraints.append(widthConstraint)
            let slotHeight = slot.heightAnchor.constraint(equalToConstant: BearyImageStrip.height)
            imageSlotHeightConstraints.append(slotHeight)
            NSLayoutConstraint.activate([
                widthConstraint,
                slotHeight,
            ])
            let retry = bearyFeedRetryButton(target: self, action: #selector(feedRetryTapped(_:)))
            slot.addSubview(retry)
            NSLayoutConstraint.activate([
                retry.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
                retry.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
                retry.widthAnchor.constraint(equalToConstant: 28),
                retry.heightAnchor.constraint(equalToConstant: 28),
            ])
            imageSlotRetryButtons.append(retry)
            imageSlots.append(slot)
        }
        imagesScrollView.delegate = self
        installImageStripPinch()
    }

    // MARK: - 图片条（94 包槽位复用，两页同款；失败重试 Feed 口径）

    /// 实况：调用方传本条 entry.liveVideos；无实况的图映射里无项，覆盖层
    /// 即清掉（旧静态图、纯静态新图一律走这里，不动原静态加载）。
    func renderImages(keys: [String], dims: [String: [Int]]?, liveVideos: [String: String]? = nil) {
        // 本地化批4支17：本人篇登记媒体进账号持久库（暗格篇反向逐出）。
        if let entry = currentEntry {
            BearyOwnMediaStore.register(entry: entry, accountId: BearyImageLoader.shared.currentAccountId)
        }
        resetImageStripPinch()
        // 内联图不进图条：已插进正文/标题里播，再进图条会同一张图
        // 出现两次（正文动画＋图条静态）；图条只放照片。
        // 112：卡片图片条上限 9 张（详情侧同款 Array(allKeys.prefix(9))）。
        // 脏数据超 9 张时先截断再渲染，灯箱 keys 同步取截断后列表，
        // 第 10 张起既不渲染也不进灯箱；逐项再 guard 三池下标，防池化异常越界。
        let keys = Array(keys.filter { BearyGIF.isInlineImageKey($0, content: currentEntry?.content ?? "", title: currentEntry?.title ?? "") == false }.prefix(9))
        currentImageKeys = keys
        // 图片排版（2026-12-07 Li 定全局生效）：设置选九宫格时多图日记直接嵌
        // 3×3 网格，不走横向图片条；选轮播时多图日记一次只显示一张、撑满卡片宽，
        // 左右横滑切图、下方小圆点指示当前页；单图不受影响，仍走图片条。
        let locked = currentEntry.map { BearyDiaryLock.isLockedUnrevealed(entry: $0) } ?? false
        let useGrid = !locked && BearyImageLayout.current == .grid && keys.count > 1
        let useCarousel = !locked && BearyImageLayout.current == .carousel && keys.count > 1
        inlineGridView.isHidden = !useGrid
        if useGrid {
            imagesScrollView.isHidden = true
            imageHeightConstraint?.constant = 0
            imageCarousel.deactivate(scrollView: imagesScrollView)
            inlineGridView.configure(imageKeys: keys, liveVideos: isLockFoamActive ? nil : liveVideos)
            return
        }
        if imageSlots.isEmpty { makeImageSlots() }
        if keys.isEmpty {
            imagesScrollView.isHidden = true
            imageHeightConstraint?.constant = 0
            imageCarousel.deactivate(scrollView: imagesScrollView)
            for (slotIndex, slot) in imageSlots.enumerated() {
                slot.bearySetImage(url: nil)
                slot.isHidden = true
                if slotIndex < imageSlotRetryButtons.count {
                    imageSlotRetryButtons[slotIndex].isHidden = true
                    imageSlotRetryButtons[slotIndex].retryURL = nil
                }
                setLiveOverlay(index: slotIndex, staticKey: nil, liveKey: nil)
            }
            return
        }
        imagesScrollView.isHidden = false
        // 轮播统一高（完整显示不裁切）／横列 216，与详情／时间线同公式。
        let containerHeight = useCarousel
            ? BearyImageStrip.carouselHeight(pageWidth: imagesScrollView.bounds.width)
            : BearyImageStrip.height
        imageHeightConstraint?.constant = containerHeight
        for heightConstraint in imageSlotHeightConstraints {
            heightConstraint.constant = containerHeight
        }
        for (slotIndex, slot) in imageSlots.enumerated() {
            slot.contentMode = useCarousel ? .scaleAspectFit : .scaleAspectFill
            slot.backgroundColor = useCarousel ? BearyColors.carouselBackdrop
                : (cardMode == .feed ? BearyColors.line : BearyColors.surface2)
            if slotIndex < imageSlotLiveViews.count {
                imageSlotLiveViews[slotIndex].setPhotoContentMode(useCarousel ? .aspectFit : .aspectFill)
            }
        }
        // 轮播档：条改整页滚动、槽间距 0；横列档：整页滚动关（间距 8 由顶部
        // resetImageStripPinch 恢复）。槽宽：轮播＝条宽（未落位先按条宽估），横列＝按图宽高比。
        let pageWidth = imagesScrollView.bounds.width
        if useCarousel {
            imagesScrollView.isPagingEnabled = true
            imagesStack.spacing = 0
        } else {
            imagesScrollView.isPagingEnabled = false
        }
        for (imageIndex, imageKey) in keys.enumerated() {
            // 详情侧同款守卫：槽位池、重试钮池、宽约束池须同下标，任一池短了都跳过该图、不下标越界。
            guard imageIndex < imageSlots.count, imageIndex < imageSlotRetryButtons.count,
                  imageIndex < imageSlotWidthConstraints.count else { continue }
            let slot = imageSlots[imageIndex]
            slot.tag = imageIndex
            let strip = bearyStripWidth(forKey: imageKey, dims: dims, height: BearyImageStrip.height)
            let slotWidth = useCarousel ? (pageWidth > 0 ? pageWidth : strip) : strip
            // 卡片糊修复：216 条直接走全尺寸图——缩略图长边只有 480px，
            // 3× 机上宽图条要 1438px，缩略图拉大 3 倍必糊；全尺寸 1600px 够用。
            // 图到后按实测尺寸纠宽（imgDims 恒 nil，初宽恒 280 会裁竖图）；
            // 缓存已命中时加载层直接返回不回调，同步按现图纠一次。
            // 当前网络是弱网档（蜂窝／低数据模式）时只加载缩略图、
            // 不加载原图（画质下降换流量），点开大图才加载原图；
            // blurUp 也随之关掉（否则 blurUp 会接着拉原图）。
            // 默认示例日记：bundle: 图直接读本地，不走服务端 URL、不挂重试钮。
            // 上锁未揭示：原图不加载，槽位留空撑高，泡泡彩点替代。
            if locked {
                slot.bearySetImage(url: nil)
                slot.image = nil
                imageSlotRetryButtons[imageIndex].isHidden = true
                imageSlotRetryButtons[imageIndex].retryURL = nil
                imageSlotWidthConstraints[imageIndex].constant = slotWidth
                slot.isHidden = false
                setLiveOverlay(index: imageIndex, staticKey: nil, liveKey: nil)
                continue
            }
            if let localImage = BearySampleDiaries.bundledImage(forKey: imageKey) {
                slot.image = localImage
                imageSlotRetryButtons[imageIndex].isHidden = true
                imageSlotRetryButtons[imageIndex].retryURL = nil
                imageSlotWidthConstraints[imageIndex].constant = slotWidth
                applyStripWidthCorrection(imageIndex: imageIndex, imageKey: imageKey, image: localImage)
                slot.isHidden = false
                setLiveOverlay(index: imageIndex, staticKey: imageKey, liveKey: nil)
                continue
            }
            bearyFeedLoadImage(into: slot, url: BearyImageURLs.imageURL(key: imageKey, thumb: BearyConnectivity.shouldLoadThumbnailOnly), retryButton: imageSlotRetryButtons[imageIndex], downsampleToWidth: slotWidth * UIScreen.main.scale, blurUp: !BearyConnectivity.shouldLoadThumbnailOnly, onSuccess: { image in
                // 布局跳动批 12：异步到图只记实测尺寸供下次首帧定宽，
                // 不再当场纠宽横移后续槽位（同步缓存命中仍首帧纠宽）。
                BearyStripDimsCache.record(key: imageKey, size: image.size)
            })
            imageSlotWidthConstraints[imageIndex].constant = slotWidth
            if let shownImage = slot.image {
                applyStripWidthCorrection(imageIndex: imageIndex, imageKey: imageKey, image: shownImage)
            }
            slot.isHidden = false
            setLiveOverlay(index: imageIndex, staticKey: imageKey, liveKey: liveVideos?[imageKey])
        }
        for (slotIndex, slot) in imageSlots.dropFirst(keys.count).enumerated() {
            slot.bearySetImage(url: nil)
            slot.isHidden = true
            let retryIndex = keys.count + slotIndex
            if retryIndex < imageSlotRetryButtons.count {
                imageSlotRetryButtons[retryIndex].isHidden = true
                imageSlotRetryButtons[retryIndex].retryURL = nil
            }
            setLiveOverlay(index: retryIndex, staticKey: nil, liveKey: nil)
        }
        if useCarousel {
            imageCarousel.activate(scrollView: imagesScrollView, pageCount: keys.count, dotsView: carouselDotsView) { [weak self] width in
                guard let self = self else { return }
                for index in 0..<keys.count where index < self.imageSlotWidthConstraints.count {
                    self.imageSlotWidthConstraints[index].constant = width
                }
                let height = BearyImageStrip.carouselHeight(pageWidth: width)
                self.imageHeightConstraint?.constant = height
                for heightConstraint in self.imageSlotHeightConstraints {
                    heightConstraint.constant = height
                }
            }
        } else {
            imageCarousel.deactivate(scrollView: imagesScrollView)
        }
    }

    /// 视频日记区：只在有 video_key 且有 video_url 时显示（否则与旧版一致，
    /// 整区隐藏、不占位）；封面优先用服务端下发的 video_poster_url，
    /// 没有时用 poster key 走现有图片加载器；长宽比取封面图实际尺寸，
    /// 回落 16:9（见 BearyVideoPlayerView）。
    func renderVideo(entry: Entry) {
        // 上锁未揭示：视频封面与本体都不加载，整区藏起（图片泡泡区暗示媒体）。
        if BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            videoPlayerView.clear()
            return
        }
        BearyOwnMediaStore.register(entry: entry, accountId: BearyImageLoader.shared.currentAccountId)
        guard let videoKey = entry.videoKey, !videoKey.isEmpty else {
            videoPlayerView.clear()
            return
        }
        // 媒体迁移片6：卡片与详情同口径——内容哈希 key 且本地有
        // 字节时播本地文件（此前卡片只认服务端 video_url，本地
        // 视频在卡片上整区隐藏）；未同步（无本地字节、无服务端
        // 链接）整区隐藏，不转圈等服务器。
        // 本地化批4支17：本人视频已按 videoKey 落盘即播本地文件。
        if let ownFileURL = BearyOwnMediaStore.videoFileURL(videoKey: videoKey, accountId: BearyImageLoader.shared.currentAccountId) {
            let posterURL = entry.videoPosterKey.flatMap { BearyImageURLs.imageURL(key: $0, thumb: false) }
            let duration = entry.videoDuration.map { TimeInterval($0) }
            videoPlayerView.configure(posterURL: posterURL, videoURL: ownFileURL, duration: duration, posterSize: bearyPosterSize(entry: entry))
            return
        }
        if let localFileURL = BearyCloudKitSync.localMediaFileURL(forKey: videoKey) {
            let posterURL = entry.videoPosterKey.flatMap { BearyImageURLs.imageURL(key: $0, thumb: false) }
            let duration = entry.videoDuration.map { TimeInterval($0) }
            videoPlayerView.configure(posterURL: posterURL, videoURL: localFileURL, duration: duration, posterSize: bearyPosterSize(entry: entry))
            return
        }
        guard let videoURL = BearyImageURLs.allowedMediaURL(entry.videoUrl) else {
            videoPlayerView.clear()
            return
        }
        let posterURL: URL?
        if let url = BearyImageURLs.allowedMediaURL(entry.videoPosterUrl) {
            posterURL = url
        } else if let posterKey = entry.videoPosterKey {
            posterURL = BearyImageURLs.imageURL(key: posterKey, thumb: false)
        } else {
            posterURL = nil
        }
        let duration = entry.videoDuration.map { TimeInterval($0) }
        videoPlayerView.configure(posterURL: posterURL, videoURL: videoURL, duration: duration, posterSize: bearyPosterSize(entry: entry))
        // 本地化批4支17：本人视频后台按 videoKey 落盘（签名只作下载
        // 地址）；签名过期播放失败时重拉条目只刷新签名再续播，卡片
        // 已复用到别的篇则不续（凭 entry id 核对）。
        BearyOwnMediaStore.persistVideo(videoKey: videoKey, remoteURL: videoURL, accountId: BearyImageLoader.shared.currentAccountId)
        let entryId = entry.id
        videoPlayerView.onSignedURLExpired = { [weak self] in
            guard let entryId = entryId, !entryId.isEmpty else { return }
            BearyAPI.shared.fetchEntry(id: entryId) { result in
                DispatchQueue.main.async {
                    guard let self = self, self.currentEntry?.id == entryId,
                          case .success(let fetched) = result else { return }
                    self.currentEntry = fetched
                    self.renderVideo(entry: fetched)
                    self.videoPlayerView.playNow()
                }
            }
        }
    }

    /// 实况覆盖层开关：有 liveKey 时配覆盖层并给槽位挂长按手势（只挂实况槽，
    /// 静态槽不挂、点按无延迟）；无 liveKey 时清覆盖层并摘长按手势。
    func setLiveOverlay(index: Int, staticKey: String?, liveKey: String?) {
        BearyLiveLongPress.setLiveOverlay(index: index, staticKey: staticKey, liveKey: liveKey,
                                          liveViews: imageSlotLiveViews, slots: imageSlots,
                                          presses: &imageSlotLivePresses,
                                          target: self, action: #selector(liveLongPressed(_:)))
    }

    @objc func liveLongPressed(_ sender: UILongPressGestureRecognizer) {
        // 日记上锁：实况长按先验锁（泡沫下播放看不见也漏轮廓），
        // 验过泡沫消散；长按手势此时多半已抬起，揭示后用户再长按即播。
        guard !isLockFoamActive else {
            if sender.state == .began {
                guardLockAccessThen {}
            }
            return
        }
        BearyLiveLongPress.handleLongPress(sender, liveViews: imageSlotLiveViews)
    }

    /// 图片重试（头像与图片条共用）：先藏图标再重载，成功保持隐藏、再失败重新亮起。
    @objc func feedRetryTapped(_ sender: BearyFeedRetryButton) {
        bearyFeedPerformRetry(sender)
    }
}
