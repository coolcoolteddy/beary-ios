import UIKit

// O-2 拆分：图片条捏合／槽位／渲染（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）

/// 卡片图片条单图（读屏）：整图即一个按钮元素，报第几张共几张，
/// 双击进灯箱（与点按手势同路 imageTapped，含上锁先验锁）。加载失败时
/// 重试钮在图内居中亮起——整图已是无障碍元素、子钮不单独进读屏树，
/// 故失败态并入本元素：名称带加载失败、双击改为重试（时间线同口径）。
final class BearyDiaryCardImageSlotView: UIImageView {
    var onAccessibilityActivate: (() -> Void)?
    weak var retryButton: UIButton?
    private var baseAccessibilityLabel: String?
    private var baseAccessibilityHint: String?

    private var showsRetry: Bool {
        guard let retryButton = retryButton else { return false }
        return retryButton.isHidden == false
    }

    override var accessibilityLabel: String? {
        get {
            guard let base = baseAccessibilityLabel else { return nil }
            return showsRetry ? base + NSLocalizedString("diary.image.accessibility_failed_suffix", comment: "") : base
        }
        set { baseAccessibilityLabel = newValue }
    }

    override var accessibilityHint: String? {
        get {
            showsRetry ? NSLocalizedString("diary.image.accessibility_hint_retry", comment: "") : baseAccessibilityHint
        }
        set { baseAccessibilityHint = newValue }
    }

    override func accessibilityActivate() -> Bool {
        if showsRetry, let retryButton = retryButton {
            retryButton.sendActions(for: .touchUpInside)
            return true
        }
        guard let onAccessibilityActivate = onAccessibilityActivate else { return false }
        onAccessibilityActivate()
        return true
    }
}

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
        guard !isLockFoamActive else { return nil }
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
        guard !imageCarousel.isActive, !isLockFoamActive else {
            stripPinch.cancelForBlockedPresentation(slots: imageSlots, stack: imagesStack, normalizeRow: !imageCarousel.isActive)
            return
        }
        stripPinch.handle(gesture, slots: imageSlots, stack: imagesStack, scrollView: imagesScrollView, visibleCount: imageSlots.filter { !$0.isHidden }.count, settleDuration: BearyMotion.normal)
    }

    func resetImageStripPinch() {
        imageCarousel.setInteractionBlocked(isLockFoamActive)
        imageCarousel.cancelInteractionForReset()
        stripPinch.reset(slots: imageSlots, stack: imagesStack, scrollView: imagesScrollView, scrollEnabled: !isLockFoamActive && !imageCarousel.isActive)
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
            let slot = BearyDiaryCardImageSlotView()
            slot.translatesAutoresizingMaskIntoConstraints = false
            // 槽底色各保各的：首页 line、个人主页 surface2。
            slot.backgroundColor = cardMode == .feed ? BearyColors.line : BearyColors.surface2
            slot.contentMode = .scaleAspectFill
            slot.accessibilityIgnoresInvertColors = true
            slot.clipsToBounds = true
            slot.layer.cornerRadius = BearyCorners.single
            slot.isUserInteractionEnabled = true
            slot.tag = index
            let preview = UITapGestureRecognizer(target: self, action: #selector(imageTapped(_:)))
            let stay = UITapGestureRecognizer(target: self, action: #selector(keepCarouselPage(_:)))
            stay.require(toFail: preview)
            stay.isEnabled = false
            slot.addGestureRecognizer(preview)
            slot.addGestureRecognizer(stay)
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
            // 读屏：整图按钮元素，双击与点按同路（imageTapped 含验锁与
            // 实况长按压制）；序号／总数在 renderImages 按本篇定格。
            slot.isAccessibilityElement = true
            slot.accessibilityTraits = .button
            slot.accessibilityHint = NSLocalizedString("diary.image.accessibility_hint_view", comment: "")
            slot.retryButton = retry
            slot.onAccessibilityActivate = { [weak self, weak slot] in
                guard let self = self, let slot = slot else { return }
                self.activateImage(at: slot.tag, sourceView: slot)
            }
            imageSlots.append(slot)
        }
        imagesScrollView.delegate = self
        installImageStripPinch()
    }

    // MARK: - 图片条（94 包槽位复用，两页同款；失败重试 Feed 口径）

    /// 实况：调用方传本条 entry.liveVideos；无实况的图映射里无项，覆盖层
    /// 即清掉（旧静态图、纯静态新图一律走这里，不动原静态加载）。
    @objc private func keepCarouselPage(_ sender: UITapGestureRecognizer) {}

    func renderImages(keys: [String], dims: [String: [Int]]?, liveVideos: [String: String]? = nil) {
        guard !isLockFoamActive else { return }
        // 本地化批4支17：本人篇登记媒体进账号持久库（暗格篇反向逐出）。
        if let entry = currentEntry {
            BearyOwnMediaStore.registerForRendering(entry: entry, accountId: BearyImageLoader.shared.currentAccountId)
        }
        resetImageStripPinch()
        // 内联图不进图条：已插进正文/标题里播，再进图条会同一张图
        // 出现两次（正文动画＋图条静态）；图条只放照片。
        // 112：卡片图片条上限 9 张（详情侧同款 Array(allKeys.prefix(9))）。
        // 脏数据超 9 张时先截断再渲染，灯箱 keys 同步取截断后列表，
        // 第 10 张起既不渲染也不进灯箱；逐项再 guard 三池下标，防池化异常越界。
        let keys = Array(keys.filter { $0.nonBlank != nil && BearyGIF.isInlineImageKey($0, content: currentEntry?.content ?? "", title: currentEntry?.title ?? "") == false }.prefix(9))
        currentImageKeys = keys
        // 图片排版（2026-12-07 Li 定全局生效）：设置选九宫格时多图日记直接嵌
        // 3×3 网格，不走横向图片条；选轮播时多图日记一次只显示一张、撑满卡片宽，
        // 左右横滑切图、下方小圆点指示当前页；单图不受影响，仍走图片条。
        let useGrid = BearyImageLayout.current == .grid && keys.count > 1
        let useCarousel = BearyImageLayout.current == .carousel && keys.count > 1
        // 单图跟版式（与时间线／详情同口径）：九宫格／轮播档单图完整显示
        // （fit＋暖底＋统一高、列宽），不出圆点、不分页；横列单图仍图片条。
        let fitSingle = keys.count == 1 && BearyImageLayout.current != .row
        let fullWidth = BearyImageLayout.current == .carousel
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
                slot.accessibilityLabel = nil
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
        let page = min(keys.count - 1, max(0, imageCarousel.currentPage))
        let containerHeight = fullWidth
            ? BearyImageStrip.fullWidthHeight(forKey: keys[page], dims: dims, pageWidth: imagesScrollView.bounds.width)
            : (useCarousel || fitSingle) ? BearyImageStrip.carouselHeight(pageWidth: imagesScrollView.bounds.width) : BearyImageStrip.height
        imageHeightConstraint?.constant = containerHeight
        for heightConstraint in imageSlotHeightConstraints {
            heightConstraint.constant = containerHeight
        }
        for (slotIndex, slot) in imageSlots.enumerated() {
            let taps = (slot.gestureRecognizers ?? []).compactMap { $0 as? UITapGestureRecognizer }
            if taps.count == 2 {
                taps[0].numberOfTapsRequired = fullWidth ? 2 : 1
                taps[1].isEnabled = fullWidth
            }
            slot.layer.cornerRadius = fullWidth ? 0 : BearyCorners.single
            slot.contentMode = (useCarousel || fitSingle) ? .scaleAspectFit : .scaleAspectFill
            slot.backgroundColor = (useCarousel || fitSingle) ? BearyColors.carouselBackdrop
                : (cardMode == .feed ? BearyColors.line : BearyColors.surface2)
            if slotIndex < imageSlotLiveViews.count {
                imageSlotLiveViews[slotIndex].setPhotoContentMode((useCarousel || fitSingle) ? .aspectFit : .aspectFill)
            }
        }
        // 轮播档：条改整页滚动、槽间距 0；横列档：整页滚动关（间距 8 由顶部
        // resetImageStripPinch 恢复）。槽宽：轮播＝条宽（未落位先按条宽估），横列＝按图宽高比。
        let pageWidth = imagesScrollView.bounds.width
        if useCarousel || fitSingle {
            imagesScrollView.isPagingEnabled = useCarousel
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
            slot.accessibilityLabel = String(format: NSLocalizedString("diary.image.accessibility_label_total", comment: ""), imageIndex + 1, keys.count)
            let strip = bearyStripWidth(forKey: imageKey, dims: dims, height: BearyImageStrip.height)
            let slotWidth = (useCarousel || fitSingle) ? (pageWidth > 0 ? pageWidth : strip) : strip
            // 卡片糊修复：216 条直接走全尺寸图——缩略图长边只有 480px，
            // 3× 机上宽图条要 1438px，缩略图拉大 3 倍必糊；全尺寸 1600px 够用。
            // 图到后按实测尺寸纠宽（imgDims 恒 nil，初宽恒 280 会裁竖图）；
            // 缓存已命中时加载层直接返回不回调，同步按现图纠一次。
            // 降档只为省流量：本机已有原图字节或蜂窝时走原图；
            // 真要下载的旧图在低数据模式／离线才走缩略图，
            // blurUp 随之关掉（判定见 shouldUseThumbnailOnly）。
            // 默认示例日记：bundle: 图直接读本地，不走服务端 URL、不挂重试钮。
            // 锁态槽位留空撑高，仅由遮罩绘制脱敏预览。
            if let localImage = BearySampleDiaries.bundledImage(forKey: imageKey) {
                slot.bearySetImage(url: nil)
                slot.image = localImage
                if fullWidth { BearyStripDimsCache.record(key: imageKey, size: localImage.size) }
                imageSlotRetryButtons[imageIndex].isHidden = true
                imageSlotRetryButtons[imageIndex].retryURL = nil
                imageSlotWidthConstraints[imageIndex].constant = slotWidth
                applyStripWidthCorrection(imageIndex: imageIndex, imageKey: imageKey, image: localImage)
                slot.isHidden = false
                setLiveOverlay(index: imageIndex, staticKey: imageKey, liveKey: nil)
                continue
            }
            let thumbOnly = BearyImageLoader.shared.shouldUseThumbnailOnly(forKey: imageKey)
            bearyFeedLoadImage(into: slot, url: BearyImageURLs.imageURL(key: imageKey, thumb: thumbOnly), retryButton: imageSlotRetryButtons[imageIndex], downsampleToWidth: slotWidth * UIScreen.main.scale, blurUp: !thumbOnly && !fullWidth, onSuccess: { [weak self, weak slot] image in
                // 布局跳动批 12：异步到图只记实测尺寸供下次首帧定宽，
                // 不再当场纠宽横移后续槽位（同步缓存命中仍首帧纠宽）。
                BearyStripDimsCache.record(key: imageKey, size: image.size)
                guard fullWidth, let self, let slot, !self.isLockFoamActive,
                      self.currentImageKeys.indices.contains(imageIndex), self.currentImageKeys[imageIndex] == imageKey,
                      self.imageSlots.indices.contains(imageIndex), self.imageSlots[imageIndex] === slot else { return }
                self.imageCarousel.refreshCurrentPageGeometry()
            })
            imageSlotWidthConstraints[imageIndex].constant = slotWidth
            if let shownImage = slot.image {
                if fullWidth { BearyStripDimsCache.record(key: imageKey, size: shownImage.size) }
                applyStripWidthCorrection(imageIndex: imageIndex, imageKey: imageKey, image: shownImage)
            }
            slot.isHidden = false
            setLiveOverlay(index: imageIndex, staticKey: imageKey, liveKey: liveVideos?[imageKey])
        }
        for (slotIndex, slot) in imageSlots.dropFirst(keys.count).enumerated() {
            slot.bearySetImage(url: nil)
            slot.accessibilityLabel = nil
            slot.isHidden = true
            let retryIndex = keys.count + slotIndex
            if retryIndex < imageSlotRetryButtons.count {
                imageSlotRetryButtons[retryIndex].isHidden = true
                imageSlotRetryButtons[retryIndex].retryURL = nil
            }
            setLiveOverlay(index: retryIndex, staticKey: nil, liveKey: nil)
        }
        if useCarousel || fitSingle {
            imageCarousel.activate(scrollView: imagesScrollView, pageCount: keys.count, dotsView: carouselDotsView, showDots: useCarousel) { [weak self] width in
                guard let self = self else { return }
                for index in 0..<keys.count where index < self.imageSlotWidthConstraints.count {
                    self.imageSlotWidthConstraints[index].constant = width
                }
                guard keys.indices.contains(self.imageCarousel.currentPage) else { return }
                let height = fullWidth
                    ? BearyImageStrip.fullWidthHeight(forKey: keys[self.imageCarousel.currentPage], dims: dims, pageWidth: width)
                    : BearyImageStrip.carouselHeight(pageWidth: width)
                let changed = self.imageHeightConstraint?.constant != height
                self.imageHeightConstraint?.constant = height
                for heightConstraint in self.imageSlotHeightConstraints {
                    heightConstraint.constant = height
                }
                if changed && fullWidth { self.imageCarousel.scheduleHeightPass(for: self) }
            }
        } else {
            imageCarousel.deactivate(scrollView: imagesScrollView)
        }
    }

    /// 视频日记区：与时间线／详情共用 bearyRenderVideo 同一口径。
    func renderVideo(entry: Entry) {
        bearyRenderVideo(entry: entry, into: videoPlayerView) { [weak self] entryId in
            guard let self, self.currentEntry?.id == entryId, !self.isLockFoamActive else { return }
            let binding = self.lockBlurView.bindingGeneration
            BearyDiaryLock.refreshVideoURLs(for: entry) { [weak self] refreshed in
                guard let self, self.window != nil, self.lockBlurView.bindingGeneration == binding,
                      self.currentEntry?.id == entryId, self.currentEntry?.videoKey == refreshed.videoKey,
                      self.currentEntry?.faceLockedAt == refreshed.faceLockedAt, !self.isLockFoamActive else { return }
                self.renderVideo(entry: refreshed)
                self.videoPlayerView.playNow()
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
