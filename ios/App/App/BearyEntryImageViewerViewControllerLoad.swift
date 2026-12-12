import UIKit
import Photos
import ObjectiveC

// O-2 拆分：取图／加载（自 BearyEntryImageViewerViewController.swift 纯搬移，零行为变化）

extension BearyEntryImageViewerViewController {
    /// #28：调用方按 key 在网格里定位——灯箱与网格顺序分叉（纯重排）
    /// 时灯箱下标不可信，先问灯箱要该下标的照片 key，再按 key 查网格。
    func imageKey(at index: Int) -> String? {
        guard index >= 0, index < imageKeys.count else { return nil }
        return imageKeys[index]
    }

    /// 110：加载圈显隐。只在“无图可显且有在途加载”时转：首张/切图
    /// 未加载时屏上是加载圈而非纯黑中场；旧图仍在（P2-25 保留）时不转，
    /// 旧图即过渡占位；失败时停并走重试文案；本地图模式恒有图，不转。
    func updateLoadingSpinner() {
        if !localImages.isEmpty || isFailed || imageView.image != nil || loadingKey == nil {
            loadingSpinner.stopSpinning()
            placeholderView.isHidden = true
            // 审计 15 项第 15 项：图到/失败后恢复灯箱原有白色控件。
            counterLabel.textColor = .white
            loadingSpinner.setBright(true)
        } else {
            // 审计 15 项第 15 项：加载占位期间前景色与占位底匹配——
            // 占位底走 BearyColors.bg（浅白／深黑），浅色下不用纯白圈
            // 与白计数，深色下仍用原有 bright 白版。
            let dark = traitCollection.userInterfaceStyle == .dark
            loadingSpinner.setBright(dark)
            counterLabel.textColor = dark ? .white : BearyColors.ink
            loadingSpinner.startSpinning()
            // 111：与加载圈同条件显隐——目标未到时底色占位层先盖住
            // 全屏（页面底色），弱网切图不再是纯黑中场；图到即藏。
            placeholderView.isHidden = false
        }
    }

    func loadCurrent() {
        // 2026-10-29 第 15 项：本地图模式——UIImage 直显，不走网络、不预取、
        // 不置失败态（本地图恒有图，失败重试入口不适用）。
        if !localImages.isEmpty {
            guard currentIndex >= 0 && currentIndex < localImages.count else { return }
            loadingKey = nil
            isFailed = false
            retryButton.isHidden = true
            imageView.image = localImages[currentIndex]
            displayedImageKey = currentPhotoKey
            updateLoadingSpinner()
            updateLiveOverlay()
            return
        }
        if imageKeys.isEmpty || currentIndex < 0 || currentIndex >= imageKeys.count {
            return
        }
        let key = imageKeys[currentIndex]
        loadingKey = key
        imageLoadGeneration += 1
        let generation = imageLoadGeneration
        // 审计 15 项第 8 项：切图后放大高清状态清零，下次放大重新按需升级。
        zoomHiResKey = nil
        zoomHiResWidth = 0
        isFailed = false
        retryButton.isHidden = true
        // 先显缩略图：只在打开那张、屏上无图时用一次（零网络，打开即见图、
        // 不转圈）；高清回包后即清标记；切到别的图时标记同步清零，旧缩略图
        // 绝不复活到别的图上。缩略图拿不到（nil）时走现有转圈等高清口径。
        if currentIndex == initialIndex, imageView.image == nil, let thumb = initialThumbnail {
            imageView.image = thumb
            displayedImageKey = currentPhotoKey
            showingInitialThumbnail = true
            initialThumbnail = nil
        } else if currentIndex != initialIndex {
            showingInitialThumbnail = false
        }
        // 审计 P2-25：切图/重试时不再先置 nil 回落黑屏——旧图保留到新图到达
        // （首张加载时 imageView 本就为空，无变化；失败时旧图仍在、重试文案在上）。
        // imageView.image = nil（旧写法，已删）
        // E-G3：网页灯箱建全部 slide 并逐张 decode——本页单图轨道，至少预取相邻两张进
        // 图片缓存（切图时不再等网络，空白只剩解码一帧）；翻页同样走 loadCurrent，预取随之跟进。
        prefetchAdjacent()
        updateLiveOverlay()
        guard let url = viewerImageURL(key: key) else {
            isFailed = true
            retryButton.isHidden = false
            updateLoadingSpinner()
            return
        }
        // S10 灯箱下采样：imageView 约束为全屏宽（leading/trailing = view），
        // 故查看器页宽即 view.bounds.width；为 0 时回退窗口宽／trait 默认列宽。
        // 下采样宽度 = 页宽 × 屏幕 scale；缩放/滑动行为不变。
        let pageWidth = view.bounds.width > 0 ? view.bounds.width : bearyFallbackWidth(for: view)
        // 缓存优先第 13 条：首张无传入缩略图时，磁盘已缓存的全图先同步画出来，
        // 不转圈等异步回包；未命中时走现有转圈口径。只改首张这条路，相邻槽／
        // 翻页／放大升级／预取不动；随后 load() 照常跑，回包即同一张图。
        if currentIndex == initialIndex, imageView.image == nil,
           let cached = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: pageWidth * UIScreen.main.scale) {
            imageView.image = cached
            displayedImageKey = key
        }
        // 媒体迁移片6：未同步显模糊占位，不转圈、不亮重试
        // （屏上已有缩略图时照常显缩略图，不盖占位）。
        if imageView.image == nil, BearyImageLoader.shared.isUnsyncedLocalImage(url: url) {
            loadingKey = nil
            isFailed = false
            retryButton.isHidden = true
            imageView.bearyShowUnsyncedBlurPlaceholder()
            updateLoadingSpinner()
            placeholderView.isHidden = false
            updateViewEntryAvailability()
            return
        }
        imageView.bearyHideUnsyncedBlurPlaceholder()
        BearyImageLoader.shared.load(url: url, downsampleToWidth: pageWidth * UIScreen.main.scale) { [weak self] img in
            guard let self = self else { return }
            if self.loadingKey != key || generation != self.imageLoadGeneration {
                return
            }
            // 第 4 项·高清优先：同图已显示更高清升级版时，迟到的基础回包
            // 不再覆盖回去（基础宽恒小于升级宽；旋转后基础宽若已反超，
            // 则它不再是“更低”，照常接受）。失败分支同样跳过：好图已在屏，
            // 不应再压上失败态。
            let baseWidth = self.pageWidthValue() * UIScreen.main.scale
            if self.zoomHiResKey == key && self.zoomHiResWidth > baseWidth {
                return
            }
            if let img = img {
                // 高清到了：正显缩略图时短淡入换上（未放大时走局部状态时长；
                // 已放大直接换，transform 一字不动；减动效开时直接换）。
                if self.showingInitialThumbnail, self.scale == 1, BearyMotion.animated(true) {
                    UIView.transition(with: self.imageView, duration: BearyMotion.localStateDuration, options: [.transitionCrossDissolve, .allowUserInteraction], animations: {
                        self.imageView.image = img
                    }, completion: nil)
                } else {
                    self.imageView.image = img
                }
                // B5：高清到了，屏上图即当前 key，入口随之放行。
                self.displayedImageKey = key
                self.showingInitialThumbnail = false
                self.isFailed = false
                self.retryButton.isHidden = true
            } else {
                // 高清失败：缩略图仍在屏（上一步未清图），只亮重试入口。
                self.isFailed = true
                self.retryButton.isHidden = false
            }
            self.updateLoadingSpinner()
            self.updateViewEntryAvailability()
        }
        // 110：发出加载后立即按“无图可显且在途”判定圈显隐（首张/切图
        // 未加载时圈即转，不等回包；旧图仍在时不转，旧图即过渡）。
        updateLoadingSpinner()
    }

    /// 灯箱取图口径：点开大图拉原图（弱网也拉，与 #2825 口径一致）。
    func viewerImageURL(key: String) -> URL? {
        BearyImageURLs.imageURL(key: key, thumb: false)
    }

    /// E-G3 相邻图预取：前后各一张（回绕也算相邻，与本页循环翻页一致），
    /// 只暖缓存、不动当前图；单图时不预取。
    /// 111：预取必须带与展示加载同款下采样宽度——旧口径不带下采样时
    /// 内存键与展示键不一致（内存键含下采样宽度），预取只暖了磁盘、
    /// 展示时仍需解码一遍；现与 loadCurrent 同宽，内存直接命中。
    func prefetchAdjacent() {
        if imageKeys.count <= 1 {
            return
        }
        let downsampleWidth = pageWidthValue() * UIScreen.main.scale
        for offset in [-1, 1] {
            let index = (currentIndex + offset + imageKeys.count) % imageKeys.count
            if index == currentIndex {
                continue
            }
            guard let url = viewerImageURL(key: imageKeys[index]) else {
                continue
            }
            BearyImageLoader.shared.load(url: url, downsampleToWidth: downsampleWidth) { _ in }
        }
    }

    func pageWidthValue() -> CGFloat {
        view.bounds.width > 0 ? view.bounds.width : bearyFallbackWidth(for: view)
    }

    /// 审计 15 项第 8 项：放大后按需后台解码更高清版本。首屏继续用当前
    /// 轻量版本；目标宽度 = 页宽 × 屏幕 scale × 当前缩放，封顶 3072
    /// （像素预算）；同图已升级到同宽或更高时不重复加载；回包时图已
    /// 切走、缩放已回 1 时不替换；替换只换 imageView.image，当前
    /// transform（缩放位置）一字不动。
    /// 第 4 项·竞态守门：回包另凭发起时代次校验（过期代次丢弃），并按
    /// 清晰度优先级接受——只接受不低于已显示升级版的结果，迟到的低清
    /// 回包丢弃且不拉低 zoomHiResWidth 水位，画面不再重新变糊。
    func maybeUpgradeZoomResolution() {
        guard scale > 1, localImages.isEmpty, currentIndex >= 0, currentIndex < imageKeys.count else { return }
        let key = imageKeys[currentIndex]
        let baseWidth = pageWidthValue() * UIScreen.main.scale
        let targetWidth = min(baseWidth * scale, 3072)
        if zoomHiResKey == key && targetWidth <= zoomHiResWidth { return }
        guard targetWidth > baseWidth else { return }
        guard let url = viewerImageURL(key: key) else { return }
        let generation = imageLoadGeneration
        BearyImageLoader.shared.load(url: url, downsampleToWidth: targetWidth) { [weak self] img in
            guard let self = self, let img = img else { return }
            guard self.currentIndex >= 0, self.currentIndex < self.imageKeys.count,
                  self.imageKeys[self.currentIndex] == key, self.scale > 1,
                  generation == self.imageLoadGeneration else { return }
            if self.zoomHiResKey == key && targetWidth <= self.zoomHiResWidth { return }
            self.imageView.image = img
            self.showingInitialThumbnail = false
            self.zoomHiResKey = key
            self.zoomHiResWidth = targetWidth
            // 审计 15 项第 3 项：高清先到时同步更新成功态（与基础回包同款）——
            // 否则基础回包因已有更高清图直接返回，displayedImageKey 再没机会
            // 更新，「查看日记」入口一直打不开。
            self.displayedImageKey = key
            self.isFailed = false
            self.retryButton.isHidden = true
            self.updateViewEntryAvailability()
        }
    }

    /// 拖动时相邻图跟手：相邻图静止时贴在当前图外侧（下一张在右、上一张在左），
    /// 随当前图同量平移，两图始终相邻无间隙；拖动回 0 或方向翻转时重算/隐藏。
    /// 相邻图通常已由 prefetchAdjacent 暖过缓存，加载失败时该槽位留空（不比旧路径差）。
    func updateNeighbor(forDragX dragX: CGFloat) {
        guard imageKeys.count > 1, scale == 1 else { hideNeighbor(); return }
        if dragX == 0 { hideNeighbor(); return }
        let direction = dragX < 0 ? 1 : -1
        // C1：已到已加载末尾、还有后续页时，往前没有相邻图可贴——
        // 不把回绕首张贴上来（新页到了才有下一张），当前图跟手即可。
        if direction == 1, currentIndex == imageKeys.count - 1, (hasMorePages || isRequestingMorePages) {
            hideNeighbor()
            return
        }
        let target = (currentIndex + direction + imageKeys.count) % imageKeys.count
        if neighborIndex != target || neighborDirection != direction {
            neighborIndex = target
            neighborDirection = direction
            neighborImageView.image = nil
            neighborImageView.isHidden = false
            if let url = viewerImageURL(key: imageKeys[target]) {
                let w = pageWidthValue()
                BearyImageLoader.shared.load(url: url, downsampleToWidth: w * UIScreen.main.scale) { [weak self] img in
                    guard let self = self, self.neighborIndex == target else { return }
                    self.neighborImageView.image = img
                }
            }
        }
        let w = pageWidthValue()
        neighborImageView.transform = CGAffineTransform(translationX: dragX + CGFloat(direction) * w, y: 0)
    }

    func hideNeighbor() {
        neighborIndex = nil
        neighborDirection = 0
        neighborImageView.isHidden = true
        neighborImageView.transform = .identity
    }

    @objc func retryTapped() {
        // 失败重试钮：与舞台点按失败分支共用 loadCurrent；仅失败态才重载。
        // 主动点按即表示抬手误触期已过，待挡的一次舞台点按不再生效（同 viewEntryButtonTapped 口径）。
        guard isFailed == true else { return }
        suppressNextStageTapAfterLive = false
        loadCurrent()
    }
}
