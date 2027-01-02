import UIKit

// O-2 拆分：视频/语音/图片渲染＋定位/引用渲染（自 BearyDetailViewController.swift 纯搬移，零行为变化）

extension BearyDetailViewController {

    /// 首页图片条同款（F5）：高 216、间距 8、圆角 12、槽底色 line、横向滚动、
    /// 宽按宽高比（0.55–2.22 倍高夹取，无尺寸老图默认 280）、无图高度压 0；
    /// 槽位复用（上限 9 张；超 9 张只显前 9 张，旧详情纵向无上限，见 PR 说明）。
    /// 条内走 thumb 图（首页同款），点图进灯箱仍按原图 key 打开。
    /// 视频日记区：与时间线／卡片共用 bearyRenderVideo 同一口径。
    func renderVideo() {
        bearyRenderVideo(entry: entry, into: videoPlayerView) { [weak self] entryId in
            BearyAPI.shared.fetchEntry(id: entryId) { result in
                DispatchQueue.main.async {
                    guard let self = self, self.entry.id == entryId,
                          case .success(let fetched) = result else { return }
                    self.entry = fetched
                    self.renderVideo()
                    self.videoPlayerView.playNow()
                }
            }
        }
    }

    /// 语音日记区（视频区之后）：本地有该篇录音才显示（否则整区隐藏、
    /// 不占位）；播本地文件，不走服务端（见 BearyVoiceStore）。
    func renderVoice() {
        let expected = entry
        // Reuse the render lookup, including recordings resolved by ID without a voice key.
        let id = entry.id.flatMap { $0.isEmpty ? nil : $0 }
        let audio = id.flatMap { _ in BearyVoiceStore.audioURL(for: expected, accountId: BearyDraftStore.currentAccountId) }
        paperVoiceAbsentFor = audio == nil ? id : nil
        guard let entryId = id, let url = audio,
              voicePlayerView.configure(fileURL: url, name: voiceRecordingName(),
                durationHint: expected.voiceDuration.map { TimeInterval($0) }, savedEntry: expected,
                mayAccess: { [weak self] in
                    guard let self, self.entry.id == entryId, self.entry.voiceKey == expected.voiceKey,
                          self.entry.isArchived == expected.isArchived,
                          self.entry.isFaceLocked == expected.isFaceLocked else { return false }
                    return !expected.isFaceLocked || BearyDiaryLock.isRevealed(entry: expected)
                }) else {
            voicePlayerView.clear()
            transcriptRowView.clear()
            return
        }
        // The existing transcript pipeline uses AVAudioPlayer's verified
        // duration/fingerprint; do not substitute display metadata or
        // reconfigure it on a late playback header callback. Its independent
        // eager detail-only probe remains outside this playback-row change.
        guard !BearySettingsViewController.hasUnresolvedLocalClear else {
            transcriptRowView.clear()
            return
        }
        let accountId = BearyDraftStore.currentAccountId
        let duration = BearyVoiceStore.duration(of: url) ?? 0
        // 详情只查看转写：不显插入到光标处／云端精修（Li 2026-12-22 定）。
        transcriptRowView.showsActions = false
        transcriptRowView.onInsert = nil
        transcriptRowView.onRecordChanged = { [weak self] record in
            guard let self = self else { return }
            // 转录独立字段镜像进 Entry 并落盘，本地搜索据此可搜。
            self.entry.transcriptText = record.transcriptText
            if let accountId = accountId {
                BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: self.entry)
            }
        }
        transcriptRowView.onRequireLogin = { [weak self] in
            self?.onRequireLogin?()
        }
        transcriptRowView.configure(key: entryId, audioURL: url, durationSeconds: duration, accountId: accountId, presenter: self)
        transcriptRowView.seedIfNeeded(transcriptText: entry.transcriptText, inserted: false)
    }

    /// 详情页录音名：有标题用标题，没有用默认名「录音」。
    func voiceRecordingName() -> String {
        if let title = entry.title, !title.isEmpty {
            return title
        }
        return NSLocalizedString("composer.voice.default_name", comment: "")
    }

    func renderImages() {
        resetImageStripPinch()
        // 内联图不进图条（与卡片同款：已插进正文/标题里播，再进图条
        // 会同一张图出现两次）；图条只放照片。
        let allKeys = (entry.images ?? []).filter { !$0.isEmpty && BearyGIF.isInlineImageKey($0, content: entry.content ?? "", title: entry.title ?? "") == false }
        imageKeys = allKeys
        let keys = Array(allKeys.prefix(9))
        // 图片排版（2026-12-07 Li 定全局生效）：设置选九宫格时多图日记直接嵌
        // 3×3 网格，不走横向图片条；选轮播时多图日记一次只显示一张、撑满卡片宽，
        // 左右横滑切图、下方小圆点指示当前页；单图不受影响，仍走图片条。
        let useGrid = BearyImageLayout.current == .grid && keys.count > 1
        let useCarousel = BearyImageLayout.current == .carousel && keys.count > 1
        // 撑满屏宽只认轮播档（2026-12-16 Li 纠正：昨天定的只有轮播
        // 撑满两边；九宫格／默认横列按各自显示方式走列宽，单图也
        // 不例外——此前单图无条件撑满，九宫格／默认单图被误扩）。
        // 单图完整显示（aspect fit＋暖底＋统一高）保留，只是不撑满：
        // 九宫格／默认单图列宽＋圆角，轮播单图屏宽无圆角。
        imageStripFullBleed = BearyImageLayout.current == .carousel && !keys.isEmpty
        imageStripFitDisplay = imageStripFullBleed || keys.count == 1
        updateImageStripBleedConstraints()
        inlineGridView.isHidden = !useGrid
        if useGrid {
            // 九宫格无页码／偏移，待定位置直接作废，不留到切档后误用。
            pendingInitialImagePage = nil
            pendingInitialImageStripOffset = nil
            imageStripShouldShow = false
            imagesScrollView.isHidden = true
            imageHeightConstraint?.constant = 0
            imageCarousel.deactivate(scrollView: imagesScrollView)
            inlineGridView.configure(imageKeys: keys, liveVideos: entry.liveVideos)
            return
        }
        if imageSlots.isEmpty { makeImageSlots() }
        if keys.isEmpty {
            imageStripShouldShow = false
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
        imageStripShouldShow = true
        imagesScrollView.isHidden = false
        // 容器高：完整显示档统一高（条宽 3:4 夹 [216,340]，滑动不跳高），
        // 横列多图 216。条宽未落位时按落位后的条宽估：宽屏轮播收进
        // 600 内容列、按列宽估，窄屏撑满按屏宽估，layout 后 syncLayout 纠。
        let estimatedPageWidth = imagesScrollView.bounds.width > 0
            ? imagesScrollView.bounds.width
            : (BearyDesktop.isWide(view.bounds.width) ? BearyDesktop.columnWidth : view.bounds.width)
        let page = min(keys.count - 1, max(0, pendingInitialImagePage ?? imageCarousel.currentPage))
        let containerHeight = imageStripFullBleed ? BearyImageStrip.fullWidthHeight(forKey: keys[page], dims: entry.imgDims, pageWidth: estimatedPageWidth)
            : imageStripFitDisplay ? BearyImageStrip.carouselHeight(pageWidth: estimatedPageWidth) : BearyImageStrip.height
        imageHeightConstraint?.constant = containerHeight
        for heightConstraint in imageSlotHeightConstraints {
            heightConstraint.constant = containerHeight
        }
        // 轮播档：条改整页滚动、槽间距 0；横列档：整页滚动关（间距 8 由顶部
        // resetImageStripPinch 恢复）。槽宽：撑满档＝条宽，横列＝按图宽高比。
        let pageWidth = imagesScrollView.bounds.width
        if useCarousel {
            imagesScrollView.isPagingEnabled = true
            imagesStack.spacing = 0
        } else {
            imagesScrollView.isPagingEnabled = false
        }
        // 撑满档圆角归零（边到边不留圆角切口）；完整显示档 fit＋暖底
        // （含九宫格／默认单图，圆角 12）；横列多图 aspectFill、底色
        // 回 line。实况覆盖层同口径。
        for (slotIndex, slot) in imageSlots.enumerated() {
            for tap in (slot.gestureRecognizers ?? []).compactMap({ $0 as? UITapGestureRecognizer }) {
                tap.numberOfTapsRequired = imageStripFullBleed ? 2 : 1
            }
            slot.layer.cornerRadius = imageStripFullBleed ? 0 : BearyCorners.single
            slot.contentMode = imageStripFitDisplay ? .scaleAspectFit : .scaleAspectFill
            slot.backgroundColor = imageStripFitDisplay ? BearyColors.carouselBackdrop : BearyColors.line
            if slotIndex < imageSlotLiveViews.count {
                imageSlotLiveViews[slotIndex].setPhotoContentMode(imageStripFitDisplay ? .aspectFit : .aspectFill)
            }
        }
        for (imageIndex, imageKey) in keys.enumerated() {
            // 详情闪退加固：槽位池、重试钮池、宽约束池须同下标，任一池短了都跳过该图、
            // 不下标越界（正常路径三池同为 9，守卫只防池化异常，不改渲染）。
            guard imageIndex < imageSlots.count, imageIndex < imageSlotRetryButtons.count,
                  imageIndex < imageSlotWidthConstraints.count else { continue }
            let slot = imageSlots[imageIndex]
            slot.tag = imageIndex
            (slot as? BearyDetailImageSlotView)?.updateAccessibility(index: imageIndex, total: keys.count)
            let strip = bearyStripWidth(forKey: imageKey, dims: entry.imgDims, height: BearyImageStrip.height)
            let slotWidth = imageStripFitDisplay ? (pageWidth > 0 ? pageWidth : estimatedPageWidth) : strip
            // 卡片糊同款：详情条也是 216 高，直接走全尺寸图（缩略图 480px 在 3× 机上要拉大到 1438px）。
            // 图到后按实测尺寸纠宽（imgDims 恒 nil，初宽恒 280 会裁竖图）；
            // 缓存已命中时加载层直接返回不回调，同步按现图纠一次。
            // 降档只为省流量：本机已有原图字节或蜂窝时走原图；
            // 真要下载的旧图在低数据模式／离线才走缩略图，
            // blurUp 随之关掉（判定见 shouldUseThumbnailOnly）。
            // 默认示例日记：bundle: 图直接读本地，不走服务端 URL、不挂重试钮。
            if let localImage = BearySampleDiaries.bundledImage(forKey: imageKey) {
                slot.bearySetImage(url: nil)
                slot.image = localImage
                if imageStripFullBleed { BearyStripDimsCache.record(key: imageKey, size: localImage.size) }
                imageSlotRetryButtons[imageIndex].isHidden = true
                imageSlotRetryButtons[imageIndex].retryURL = nil
                imageSlotWidthConstraints[imageIndex].constant = slotWidth
                applyStripWidthCorrection(imageIndex: imageIndex, imageKey: imageKey, image: localImage)
                slot.isHidden = false
                setLiveOverlay(index: imageIndex, staticKey: imageKey, liveKey: nil)
                continue
            }
            let thumbOnly = BearyImageLoader.shared.shouldUseThumbnailOnly(forKey: imageKey)
            bearyFeedLoadImage(into: slot, url: BearyImageURLs.imageURL(key: imageKey, thumb: thumbOnly), retryButton: imageSlotRetryButtons[imageIndex], downsampleToWidth: slotWidth * UIScreen.main.scale, blurUp: !thumbOnly && !imageStripFullBleed, onSuccess: { [weak self, weak slot] image in
                // 布局跳动批 12：异步到图只记实测尺寸供下次首帧定宽，
                // 不再当场纠宽横移后续槽位（同步缓存命中仍首帧纠宽）。
                BearyStripDimsCache.record(key: imageKey, size: image.size)
                guard let self, let slot, self.imageStripFullBleed,
                      self.imageKeys.indices.contains(imageIndex), self.imageKeys[imageIndex] == imageKey,
                      self.imageSlots.indices.contains(imageIndex), self.imageSlots[imageIndex] === slot else { return }
                if self.imageCarousel.isActive {
                    self.imageCarousel.refreshCurrentPageGeometry()
                } else {
                    self.updateFullWidthMediaHeight(page: 0, width: self.imagesScrollView.bounds.width)
                }
            })
            imageSlotWidthConstraints[imageIndex].constant = slotWidth
            if let shownImage = slot.image {
                if imageStripFullBleed { BearyStripDimsCache.record(key: imageKey, size: shownImage.size) }
                applyStripWidthCorrection(imageIndex: imageIndex, imageKey: imageKey, image: shownImage)
            }
            slot.isHidden = false
            setLiveOverlay(index: imageIndex, staticKey: imageKey, liveKey: entry.liveVideos?[imageKey])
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
            // 时间线当前页定详情首显页（消费后清，重渲染 keepPage 保用户页）。
            let initialPage = pendingInitialImagePage
            pendingInitialImagePage = nil
            pendingInitialImageStripOffset = nil
            imageCarousel.activate(scrollView: imagesScrollView, pageCount: keys.count, dotsView: carouselDotsView, initialPage: initialPage) { [weak self] width in
                guard let self = self else { return }
                for index in 0..<keys.count where index < self.imageSlotWidthConstraints.count {
                    self.imageSlotWidthConstraints[index].constant = width
                }
                // 页宽变（旋转／宽窄切换）统一高同公式跟走，不跳档。
                self.updateFullWidthMediaHeight(page: self.imageCarousel.currentPage, width: width)
            }
        } else {
            imageCarousel.deactivate(scrollView: imagesScrollView)
            if imageStripFullBleed { updateFullWidthMediaHeight(page: 0, width: estimatedPageWidth) }
            // 横列档：时间线横滚偏移定详情首显位置。内容尺寸未落位时
            // 不消费 pending（此刻定偏移会被系统钳回首图），留到
            // viewDidLayoutSubviews 内容尺寸落位后再钳制落位。
            consumePendingInitialImageStripOffsetIfReady()
        }
    }

    /// Rendering and the later layout pass may both arrive before the strip
    /// has its size. Consume the same pending position only when it is ready.
    func consumePendingInitialImageStripOffsetIfReady() {
        guard let pendingOffset = pendingInitialImageStripOffset,
              imagesScrollView.bounds.width > 0, imagesScrollView.contentSize.width > 0 else { return }
        pendingInitialImageStripOffset = nil
        pendingInitialImagePage = nil
        let maxOffset = max(0, imagesScrollView.contentSize.width - imagesScrollView.bounds.width)
        imagesScrollView.setContentOffset(CGPoint(x: max(0, min(maxOffset, pendingOffset)), y: 0), animated: false)
    }

    func updateFullWidthMediaHeight(page: Int, width: CGFloat) {
        guard imageStripFullBleed, width > 0, imageKeys.indices.contains(page) else { return }
        let height = BearyImageStrip.fullWidthHeight(forKey: imageKeys[page], dims: entry.imgDims, pageWidth: width)
        guard imageHeightConstraint?.constant != height else { return }
        imageHeightConstraint?.constant = height
        for constraint in imageSlotHeightConstraints { constraint.constant = height }
        view.setNeedsLayout()
    }

    /// 当前图片位置（轮播页码＋横列偏移）：退场前兜底同步回时间线卡用。
    var currentImageStripPosition: (page: Int, offset: CGFloat) {
        (page: imageCarousel.isActive ? imageCarousel.currentPage : 0,
         offset: imagesScrollView.contentOffset.x)
    }

    /// 共享转场目标元素（2026-12-13 Li 定全做）：详情在顶部、未占位、
    /// 未上锁才成立；逐元素查可见（目标在折叠下方即该元素降级随页），
    /// 正文／标题高度封顶到可视区底（长篇只飞可见段，落地换真 label）。
    func sharedElementTargets() -> [BearySharedHeroTarget] {
        guard entry.placeholder != true, !entry.isFaceLocked else { return [] }
        guard !scrollView.isDragging, !scrollView.isDecelerating,
              scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top + 1 else { return [] }
        let visibleRect = view.bounds.inset(by: view.safeAreaInsets)
        var targets: [BearySharedHeroTarget] = []
        func add(key: String, view elementView: UIView, hideViews: [UIView]? = nil, frame overrideFrame: CGRect? = nil, makeFlyView: (() -> UIView)? = nil) {
            guard !elementView.isHidden, elementView.alpha > 0 else { return }
            var frame = overrideFrame ?? elementView.convert(elementView.bounds, to: view)
            guard frame.width > 0, frame.height > 0, frame.intersects(visibleRect) else { return }
            // 高度封顶可视区底：长正文／多行标题只飞可见段。
            if frame.maxY > visibleRect.maxY {
                frame.size.height = max(visibleRect.maxY - frame.minY, 0)
                guard frame.height > 0 else { return }
            }
            let snapshot = makeFlyView ?? { bearySharedSnapshot(of: elementView) }
            targets.append(BearySharedHeroTarget(
                key: key,
                frameInDetailView: frame,
                hideViews: (hideViews ?? [elementView]).map { BearyWeakViewBox($0) },
                makeFlyView: snapshot
            ))
        }
        if !readingTime.isHidden { add(key: "time", view: readingTime) }
        // 三点不作飞图目标。
        if !titleLabel.isHidden, titleLabel.attributedText != nil {
            let clone = bearySharedLabelClone(of: titleLabel)
            add(key: "title", view: titleLabel, makeFlyView: { clone })
        }
        if !bodyLabel.isHidden, bodyLabel.attributedText != nil {
            // 正文已是可选中文本框：飞行动画克隆手工建 label 复制富文本。
            let clone = UILabel()
            clone.numberOfLines = 0
            clone.lineBreakMode = .byWordWrapping
            clone.clipsToBounds = true
            clone.backgroundColor = .clear
            clone.isUserInteractionEnabled = false
            clone.attributedText = bodyLabel.attributedText
            add(key: "body", view: bodyLabel, makeFlyView: { clone })
        }
        // 图片逐张对应（视频封面作 image-0，播放钮／时长角标随页滑）；
        // Live 槽位飞静态图。目标飞层 nil：单份飞图裁剪插值。
        if !videoPlayerView.isHidden {
            let poster = videoPlayerView.heroPosterImageView
            let frame = poster.convert(poster.bounds, to: view)
            if frame.width > 0, frame.height > 0, visibleRect.insetBy(dx: -0.5, dy: -0.5).contains(frame) {
                targets.append(BearySharedHeroTarget(key: "image-0", frameInDetailView: frame, hideViews: [BearyWeakViewBox(poster)]))
            }
        } else if !inlineGridView.isHidden {
            // 九宫格不逐格飞：整组作元数据项淡入兜底（与卡片端
            // 同 key "grid"，元数据路只淡入淡出、不进飞行）。
            add(key: "grid", view: inlineGridView)
        } else if !imagesScrollView.isHidden, inlineGridView.isHidden {
            let stripVisible = imagesScrollView.convert(imagesScrollView.bounds, to: view)
            for (index, slot) in imageSlots.enumerated() where index < imageKeys.count {
                guard !slot.isHidden else { continue }
                let frame = slot.convert(slot.bounds, to: view)
                guard frame.width > 0, frame.height > 0,
                      stripVisible.insetBy(dx: -0.5, dy: -0.5).contains(frame),
                      visibleRect.insetBy(dx: -0.5, dy: -0.5).contains(frame) else { continue }
                // 目标飞层跟目标槽样式走（fit＋暖底／fill），与源飞层
                // 中段交叉淡化：两端填充方式不同也不跳裁。图未到时
                // 飞行组装垫源图（见 bearyMakeSharedFlight）。
                let slotImage = slot.image
                let slotContentMode = slot.contentMode
                let slotBackground = slot.backgroundColor
                let slotRadius = slot.layer.cornerRadius
                targets.append(BearySharedHeroTarget(key: "image-\(index)", frameInDetailView: frame, hideViews: [BearyWeakViewBox(slot)], makeFlyView: {
                    let fly = UIImageView(image: slotImage)
                    fly.contentMode = slotContentMode
                    fly.backgroundColor = slotBackground
                    fly.clipsToBounds = true
                    fly.layer.cornerRadius = slotRadius
                    fly.isUserInteractionEnabled = false
                    return fly
                }))
            }
            if !carouselDotsView.isHidden {
                add(key: "dots", view: carouselDotsView)
            }
        }
        if !quoteView.isHidden {
            add(key: "quote", view: quoteView)
        }
        // 底行：位置（图标＋文案）与天气组分开飞（卡片天气在 meta 行、
        // 详情在底行，长距离照飞；目标在折叠下方时逐元素降级）。
        if !detailLocationStack.isHidden, !detailLocationLabel.isHidden, !(detailLocationLabel.text ?? "").isEmpty {
            let iconFrame = detailLocationIconView.convert(detailLocationIconView.bounds, to: view)
            let labelFrame = detailLocationLabel.convert(detailLocationLabel.bounds, to: view)
            let union = iconFrame.union(labelFrame)
            // 飞层快照取整行再左上裁到 union 宽（天气组不在 union 内）。
            let rowSnapshot = bearySharedSnapshot(of: detailLocationLineRow)
            add(key: "location", view: detailLocationLabel, hideViews: [detailLocationIconView, detailLocationLabel], frame: union, makeFlyView: { rowSnapshot })
        }
        if !weatherGroup.isHidden, weatherGroup.bounds.width > 0,
           (!weatherNameLabel.isHidden || !weatherTempLabel.isHidden || !weatherWrapLabel.isHidden) {
            add(key: "weather", view: weatherGroup)
        }
        if !detailTagsScrollView.isHidden {
            add(key: "tags", view: detailTagsScrollView)
        }
        return targets
    }

    /// 实况覆盖层开关（卡片同款；静态槽不挂长按手势，点按无延迟）。
    func setLiveOverlay(index: Int, staticKey: String?, liveKey: String?) {
        BearyLiveLongPress.setLiveOverlay(index: index, staticKey: staticKey, liveKey: liveKey,
                                          liveViews: imageSlotLiveViews, slots: imageSlots,
                                          presses: &imageSlotLivePresses,
                                          target: self, action: #selector(liveLongPressed(_:)))
    }

    @objc func liveLongPressed(_ sender: UILongPressGestureRecognizer) {
        BearyLiveLongPress.handleLongPress(sender, liveViews: imageSlotLiveViews)
    }

    /// 图到后按实测尺寸纠槽宽（卡片同款，见 bearyStripWidth 注释：
    /// imgDims 恒 nil，初宽恒 280，竖图会被 aspectFill 裁掉近半）。
    /// 只改宽约束 constant，高 216 与行高一字不动，不跳动；差值 ≤0.5pt
    /// 不动；槽位须仍属本 key，迟到回调直接丢弃。
    func applyStripWidthCorrection(imageIndex: Int, imageKey: String, image: UIImage) {
        // 完整显示档不按图宽纠槽宽（槽恒为条宽，完整显示靠 fit）。
        guard !imageCarousel.isActive, !imageStripFitDisplay else { return }
        guard imageIndex >= 0, imageIndex < imageKeys.count,
              imageKeys[imageIndex] == imageKey,
              imageIndex < imageSlotWidthConstraints.count else { return }
        let target = bearyStripWidth(forImageSize: image.size, height: BearyImageStrip.height)
        let constraint = imageSlotWidthConstraints[imageIndex]
        guard abs(target - constraint.constant) > 0.5 else { return }
        constraint.constant = target
    }

    /// 批 E 详情位置行渲染：刷新点为 renderAll 与字段合并路径（批 B 已删 chips 行，
    /// 位置行改挂正文栈，见 buildLocation）。
    func renderLocation() {
        guard BearyBottomRow.refreshLocationRow(entry: entry, locationLabel: detailLocationLabel, updateVisibility: { self.updateDetailBottomRowVisibility() }) else { return }
        // 2026-11-14 存经纬度：有坐标时按当前语言重取地名；失败／无坐标时保留原存文本行。
        let entryId = entry.id
        // 点开详情属用户主动单次解析（L15-01）：不受自动定位开关与
        // 负缓存拦；卡片滚动等自动面仍过闸。
        BearyLocationDisplayNames.displayLine(for: entry, userInitiated: true) { [weak self] resolved in
            guard let self = self, self.entry.id == entryId else { return }
            guard let resolved = resolved else {
                BearyBottomRow.retainLocationPlaceholder(locationLabel: self.detailLocationLabel, updateVisibility: { self.updateDetailBottomRowVisibility() })
                return
            }
            BearyBottomRow.applyResolvedLine(resolved, locationLabel: self.detailLocationLabel, locationLineRow: self.detailLocationLineRow, updateVisibility: { self.updateDetailBottomRowVisibility() })
        }
    }

    /// 底行（地址＋天气）显隐：地址与天气任一有内容即显，全无即整行隐藏、
    /// 不占位；无地址时地址组与间隔同藏，天气顶到左边缘。
    func updateDetailBottomRowVisibility() {
        BearyBottomRow.updateVisibility(locationLabel: detailLocationLabel, locationIconView: detailLocationIconView, weatherSpacer: detailLocationTrailingSpacer, locationStack: detailLocationStack, weatherWrapLabel: weatherWrapLabel, weatherNameLabel: weatherNameLabel, weatherTempLabel: weatherTempLabel)
        detailLocationStack.isHidden = detailLocationLabel.isHidden
        updateReadingMetaVisibility()
    }

    func updateReadingMetaVisibility() {
        weatherGroup.isHidden = weatherWrapLabel.isHidden && weatherNameLabel.isHidden && weatherTempLabel.isHidden
        readingTime.isHidden = readingTime.text?.isEmpty != false
        readingMeta.isHidden = readingTime.isHidden && weatherGroup.isHidden && readingMood.isHidden
    }


    /// 引用卡 viewer 实时判定走 BearyQuoteGate 共享判定表（卡片／时间线同口径）：
    /// 作者本人或当前有效公开才显全文，否则占位；gone → 已删除，
    /// locked／未公开 → 引用规则简化占位文案（曾公开“该日记已设为私密”＋提醒句，
    /// 从未公开“该日记未公开”，见 BearyQuoteGate.placeholderText）。
    func renderQuote(resolvedQuote: Quote? = nil) {
        // 纯本地后引用只存 quoteId（2026-12-21）：无引用体时按 id 查
        // 本地回填，查到落正常卡，查不到／暗格上锁落已删除占位，
        // 不再整块藏掉。回填体只走参数，不写回 entry 防快照落盘。
        guard let quoteId = entry.quote?.id ?? entry.quoteId, !quoteId.isEmpty else {
            quoteView.isHidden = true
            return
        }
        guard !entry.isFaceLocked || BearyDiaryLock.isRevealed(entry: entry) else {
            quoteView.clear()
            quoteView.isHidden = true
            return
        }
        if entry.quote?.gone == true {
            BearyQuoteExpandState.forget(key: BearyQuoteExpandState.key(hostId: entry.id, quoteId: quoteId))
            quoteView.showGone(message: BearyRepeatedCopy.quotedEntryDeleted, iconName: "icon_quote", sourceDeleted: true)
            quoteView.isHidden = false
            return
        }
        // Admit the source before touching an embedded body or either cache.
        let sourcePrivacy = BearyQuoteLocalResolver.localPrivacy(quoteId: quoteId)
        if sourcePrivacy == .pending {
            quoteView.showGone(message: NSLocalizedString("diary_card.quote_loading", comment: ""))
            quoteView.isHidden = false
            let hostId = entry.id
            let renderIdentity = quoteView.quoteRenderIdentity
            let generation = BearyDiaryCardCell.quoteFetchGeneration
            let bucket = BearyDiaryCardCell.currentQuoteBucket()
            BearyQuoteLocalResolver.resolvePrivacy(quoteId: quoteId) { [weak self] state in
                guard let self, self.entry.id == hostId, state != .pending,
                      self.quoteView.quoteRenderIdentity == renderIdentity,
                      (self.entry.quote?.id ?? self.entry.quoteId) == quoteId,
                      generation == BearyDiaryCardCell.quoteFetchGeneration,
                      bucket == BearyDiaryCardCell.currentQuoteBucket(),
                      !self.entry.isFaceLocked || BearyDiaryLock.isRevealed(entry: self.entry) else { return }
                let oldSize = self.quoteView.bounds.size
                if state == .retired {
                    self.quoteView.showGone(message: NSLocalizedString("common.operation_unavailable", comment: ""))
                    self.quoteView.isHidden = false
                } else {
                    self.renderQuote(resolvedQuote: resolvedQuote)
                }
                self.quoteView.scheduleQuoteResize(from: oldSize) { [weak self] in
                    guard let self else { return false }
                    return self.entry.id == hostId && (self.entry.quote?.id ?? self.entry.quoteId) == quoteId
                        && generation == BearyDiaryCardCell.quoteFetchGeneration
                        && bucket == BearyDiaryCardCell.currentQuoteBucket()
                }
            }
            return
        }
        if sourcePrivacy == .hidden || sourcePrivacy == .locked {
            BearyQuoteExpandState.forget(key: BearyQuoteExpandState.key(hostId: entry.id, quoteId: quoteId))
            BearyDiaryCardCell.discardReadableQuoteCache(id: quoteId)
            quoteView.showGone(message: NSLocalizedString(sourcePrivacy == .locked
                ? "diary.locked.quote_placeholder" : "common.operation_unavailable", comment: ""),
                iconName: "icon_lock", localLockTappable: sourcePrivacy == .locked && entry.quote?.gone != true)
            quoteView.isHidden = false
            return
        }
        guard let quote = entry.quote ?? resolvedQuote
            ?? BearyQuoteLocalResolver.cachedEntry(for: quoteId).flatMap(Quote.init(localEntry:)) else {
            quoteView.showGone(message: NSLocalizedString("diary_card.quote_loading", comment: ""))
            quoteView.isHidden = false
            let hostId = entry.id
            let bucket = BearyDiaryCardCell.currentQuoteBucket()
            let generation = BearyDiaryCardCell.quoteFetchGeneration
            BearyQuoteLocalResolver.resolve(quoteId: quoteId) { [weak self] result in
                guard let self = self, self.entry.id == hostId,
                      (self.entry.quote?.id ?? self.entry.quoteId) == quoteId,
                      generation == BearyDiaryCardCell.quoteFetchGeneration,
                      bucket == BearyDiaryCardCell.currentQuoteBucket(),
                      !self.entry.isFaceLocked || BearyDiaryLock.isRevealed(entry: self.entry) else { return }
                let oldSize = self.quoteView.bounds.size
                if case .found(let local) = result, let filled = Quote(localEntry: local) {
                    self.renderQuote(resolvedQuote: filled)
                } else if case .locked = result, self.entry.quote?.gone != true {
                    BearyQuoteExpandState.forget(key: BearyQuoteExpandState.key(hostId: hostId, quoteId: quoteId))
                    self.quoteView.showGone(message: NSLocalizedString("diary.locked.quote_placeholder", comment: ""),
                                            iconName: "icon_lock", localLockTappable: true)
                    self.quoteView.isHidden = false
                } else {
                    BearyQuoteExpandState.forget(key: BearyQuoteExpandState.key(hostId: hostId, quoteId: quoteId))
                    let missing: Bool
                    if case .missing = result { missing = true } else { missing = false }
                    self.quoteView.showGone(message: missing ? BearyRepeatedCopy.quotedEntryDeleted
                        : NSLocalizedString("common.operation_unavailable", comment: ""),
                        iconName: "icon_quote", sourceDeleted: missing)
                    self.quoteView.isHidden = false
                }
                let locked = self.entry.isFaceLocked
                self.quoteView.scheduleQuoteResize(from: oldSize) { [weak self] in
                    guard let self else { return false }
                    return self.entry.id == hostId && self.entry.isFaceLocked == locked
                        && (self.entry.quote?.id ?? self.entry.quoteId) == quoteId
                        && generation == BearyDiaryCardCell.quoteFetchGeneration
                        && bucket == BearyDiaryCardCell.currentQuoteBucket()
                }
            }
            return
        }
        // A2：与广场卡片共用同一份视图外展开键（宿主 + 引用）。
        let detailExpandKey = BearyQuoteExpandState.key(hostId: entry.id, quoteId: quoteId)
        let content = quote.content ?? ""
        // 日记上锁（2026-12-11）：被引日记在本机已上锁时不露引用正文——引用
        // 内容是发布时嵌进宿主篇的快照，锁后仍会残留；以本机锁态为准。
        // 占位卡点按走 onQuoteTapped → gotoEntry，仍有 Face ID 门，不漏内容。
        let localPrivacy = BearyQuoteLocalResolver.localPrivacy(quoteId: quoteId)
        if localPrivacy == .locked || localPrivacy == .hidden || localPrivacy == .pending {
            BearyQuoteExpandState.forget(key: detailExpandKey)
            BearyDiaryCardCell.discardReadableQuoteCache(id: quoteId)
            quoteView.showGone(message: NSLocalizedString(localPrivacy == .locked
                ? "diary.locked.quote_placeholder" : "common.operation_unavailable", comment: ""),
                iconName: "icon_lock", localLockTappable: localPrivacy == .locked && quote.gone != true)
            quoteView.isHidden = false
            return
        }
        // 引用判定走 BearyQuoteGate 共享判定表（卡片／时间线同一份顺序）。
        let showPlaceholderForQuote = {
            let placeholder = BearyQuoteGate.placeholderTextForQuote(publishedAt: quote.publishedAt, locked: false, visibility: quote.visibility)
            self.quoteView.showGone(message: placeholder.main, iconName: "icon_lock", detail: placeholder.detail)
            self.quoteView.isHidden = false
        }
        switch BearyQuoteGate.quoteVisibility(quote: quote) {
        case .deleted:
            // A2：已删除为终态占位，忘掉该键的展开态。
            BearyQuoteExpandState.forget(key: detailExpandKey)
            quoteView.showGone(message: BearyRepeatedCopy.quotedEntryDeleted, iconName: "icon_quote", sourceDeleted: true)
            quoteView.isHidden = false
        case .lockedPlaceholder(let locked):
            // A2：锁定／未公开占位为终态，忘掉该键的展开态。
            BearyQuoteExpandState.forget(key: detailExpandKey)
            let placeholder = BearyQuoteGate.placeholderTextForQuote(publishedAt: quote.publishedAt, locked: locked, visibility: quote.visibility)
            quoteView.showGone(message: placeholder.main, iconName: "icon_lock", detail: placeholder.detail)
            quoteView.isHidden = false
        case .full:
            quoteView.configure(
                authorName: quote.authorName ?? "",
                authorAvatar: quote.authorAvatar,
                content: content,
                images: quote.images ?? [],
                dims: quote.imgDims,
                createdAt: quote.createdAt,
                allowThumbs: quote.isEffectivelyPublic || BearyQuoteGate.sourceIsMine(quote: quote),
                authorHandle: quote.authorHandle,
                sourceTappable: true,
                quoteId: quote.id,
                hostId: entry.id,
                sourceTimeZone: quote.diaryTimeZone
            )
            quoteView.isHidden = false
        }
    }
}

