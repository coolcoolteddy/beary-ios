import UIKit
import Photos
import ObjectiveC

// O-2 拆分：翻页／追加（自 BearyEntryImageViewerViewController.swift 纯搬移，零行为变化）

extension BearyEntryImageViewerViewController {

    /// Keep pages in the exact presentation order. During a gesture only a true suffix is safe.
    func syncProfilePages(_ pages: BearyProfilePhotoPages, hasMorePages: Bool) {
        guard let old = profilePages else { return }
        guard profileIsCurrent, old.ids.indices.contains(currentIndex),
              let index = pages.index(of: old.ids[currentIndex]) else {
            retireProfilePages()
            return
        }
        let tail = pages.extends(old)
        let from = pendingAdvanceFromIndex
        pendingAdvanceFromIndex = nil
        if !tail {
            // A revoked page may still be in the neighbor layer or transition. Never
            // animate from that layer or match a different diary with the same bytes.
            guard !isNavigating, panGesture?.state != .began, panGesture?.state != .changed,
                  Set(old.ids).isSubset(of: Set(pages.ids)),
                  pages.liveKeys[index] == old.liveKeys[currentIndex] else {
                retireProfilePages()
                return
            }
            profileTransitionImage?.isHidden = true
            hideNeighbor()
            neighborImageView.image = nil
            initialThumbnail = nil
            showingInitialThumbnail = false
            initialIndex = index
        }
        profilePages = pages
        imageKeys = pages.imageKeys
        imageEntryIds = pages.entryIds
        currentIndex = index
        self.hasMorePages = hasMorePages
        isRequestingMorePages = false
        loadMoreFailed = false
        rebuildDots()
        updateCounter()
        updateLoadMoreHint()
        prefetchAdjacent()
        guard tail, from == currentIndex, currentIndex == old.ids.count - 1,
              pages.ids.count > old.ids.count, !isNavigating,
              panGesture?.state != .began, panGesture?.state != .changed else { return }
        navigate(direction: 1)
    }

    func retireProfilePages() {
        guard profilePages != nil else { return }
        profileSourceIsCurrent = { false }
        reviewPhotoRead = nil
        reviewPhotoChrome?.clear()
        profilePages = nil
        viewIfLoaded?.isHidden = true
        viewIfLoaded?.accessibilityElementsHidden = true
        viewIfLoaded?.isUserInteractionEnabled = false
        profileTransitionImage?.image = nil
        profileTransitionImage?.isHidden = true
        onRequestMorePages = nil
        pendingAdvanceFromIndex = nil
        isNavigating = false
        hasMorePages = false
        isRequestingMorePages = false
        onViewEntryAtKey = nil
        originFrameInWindow = nil
        initialThumbnail = nil
        imageLoadGeneration += 1
        pageTurnGeneration += 1
        pendingPageTurnFinish = nil
        loadingKey = nil
        displayedImageKey = nil
        imageKeys = []
        imageEntryIds = []
        clearTiledZoom()
        liveOverlay?.clear()
        hideNeighbor()
        neighborImageView.image = nil
        imageView.image = nil
        if !isBeingDismissed { dismiss(animated: false) }
    }

    func notifyMorePagesFailed() {
        isRequestingMorePages = false
        loadMoreFailed = true
        updateLoadMoreHint()
    }

    /// C1：落到已加载最后一张、还有后续页时向网格要下一页（只发一次，
    /// 回包／失败前不再重复要）。打开即在末尾时同样触发，先把下一页暖好。
    func maybeRequestMorePages() {
        updateLoadMoreHint()
        guard onRequestMorePages != nil, hasMorePages, !isRequestingMorePages,
              !imageKeys.isEmpty, currentIndex == imageKeys.count - 1 else { return }
        isRequestingMorePages = true
        loadMoreFailed = false
        onRequestMorePages?()
        updateLoadMoreHint()
    }

    /// C1：边缘提示——只在已加载末尾、还有后续页、且“请求在途或刚失败”
    /// 时显（「正在加载更多照片」／失败时为「照片没加载出来 · 重试」）；
    /// 其余位置隐藏。审计三轮 #27：空页回包后无请求在途时不留「正在加载
    /// 更多照片」转圈——闲置有后续页时隐藏，用户再次向前滑即重新请求。
    func updateLoadMoreHint() {
        let show = onRequestMorePages != nil && hasMorePages && !imageKeys.isEmpty
            && currentIndex == imageKeys.count - 1
            && (isRequestingMorePages || loadMoreFailed)
        loadMoreStack.isHidden = !show
        reviewPhotoChrome?.update()
        guard show else {
            loadMoreSpinner.stopAnimating()
            return
        }
        let text = loadMoreFailed ? NSLocalizedString("photowall.load_more_failed", comment: "") : NSLocalizedString("photowall.loading_more", comment: "")
        loadMoreLabel.text = text
        loadMoreLabel.accessibilityLabel = text
        if loadMoreFailed {
            loadMoreSpinner.stopAnimating()
        } else {
            loadMoreSpinner.startAnimating()
        }
    }

    /// B5 回绕即时交接：目标图已在手（相邻槽／内存缓存）时直接换上，
    /// 与快路径 commit 同口径清失败态、跟进 loadingKey 与代次，
    /// 不再走 loadCurrent 重新异步取图（回包只是同一张图）。
    func handoverWrapTarget(image: UIImage) {
        clearTiledZoom()
        let targetKey = imageKeys[currentIndex]
        imageView.image = image
        displayedImageKey = targetKey
        showingInitialThumbnail = false
        isFailed = false
        retryButton.isHidden = true
        loadingKey = targetKey
        imageLoadGeneration += 1
        baseRequestedPixelWidth = ceil(pageWidthValue() * UIScreen.main.scale)
        baseDisplayedPixelWidth = baseRequestedPixelWidth
        zoomHiResKey = nil
        zoomHiResWidth = 0
        hideNeighbor()
        updateLoadingSpinner()
        updateLiveOverlay()
        prefetchAdjacent()
    }

    /// B5：目标图内存缓存同步取图（只读内存，不读磁盘、不发网络）——
    /// 预取已暖过的全尺寸图（与 loadCurrent 同下采样宽）可直接交接。
    func cachedWrapTargetImage(forKey key: String) -> UIImage? {
        guard let url = viewerImageURL(key: key) else { return nil }
        return BearyImageLoader.shared.cachedImage(url: url, downsampleToWidth: pageWidthValue() * UIScreen.main.scale)
    }

    /// 审计三轮 #26／#27：越过已加载末尾向网格要下一页（多张回绕拦住时与
    /// 单张向前滑时共用）——只发一次，回包／失败前不再重复要；新页到了且
    /// 仍停在越过末尾那张时由 syncProfilePages 自动往前翻。单张时只请求、
    /// 不翻页；手指已离开，直接弹回当前图。
    func requestMorePagesBeyondEnd() {
        pendingAdvanceFromIndex = currentIndex
        if !isRequestingMorePages {
            isRequestingMorePages = true
            loadMoreFailed = false
            onRequestMorePages?()
        }
        updateLoadMoreHint()
        resetZoom(animated: true)
    }

    /// 翻页时长按松手速度折算：剩余距离／朝目标速度与剩余比例档
    /// 取小，封顶 normal、下限 fast 半档；慢拖松手不爬行、快甩跟速。
    func pageTurnDuration(direction: Int, velocityX: CGFloat, width: CGFloat) -> TimeInterval {
        guard width > 0 else { return BearyMotion.normal }
        let remaining = max(width - abs(tx), 0)
        let base = BearyMotion.normal * TimeInterval(remaining / width)
        let speed = direction > 0 ? -velocityX : velocityX
        let byVelocity = speed > 0 ? TimeInterval(remaining / speed) : base
        return max(BearyMotion.fast / 2, min(BearyMotion.normal, min(base, byVelocity)))
    }

    /// 定格未跑完的翻页交接（手势抓取／再次翻页时）：停滑入动画、
    /// 立即执行视觉收尾，状态早已提交，不跳页、不锁手势。
    func finalizePendingPageTurn() {
        guard let finish = pendingPageTurnFinish else { return }
        pendingPageTurnFinish = nil
        imageView.layer.removeAllAnimations()
        neighborImageView.layer.removeAllAnimations()
        finish()
    }

    /// 翻页滑入中途被手指抓取：先记下两图呈现偏移，再走交接收尾
    /// 把目标图换到主槽，随后把主槽偏移接回目标图呈现位置、旧图
    /// 按呈现位置贴回相邻槽。手指从抓到的那一帧继续 1:1 跟手，
    /// 不瞬跳终位；松手判定凭 pan 基线与当前偏移（见 panChanged）。
    /// 目标已被撤走时收尾走 abortStalePageTurn，不接回呈现偏移。
    func grabPendingPageTurn() {
        guard pendingPageTurnFinish != nil else { return }
        let width = pageWidthValue()
        let presentedImageTx = imageView.layer.presentation()?.transform.m41 ?? imageView.transform.tx
        let presentedNeighborTx = neighborImageView.layer.presentation()?.transform.m41 ?? neighborImageView.transform.tx
        let turnDirection = neighborDirection
        let oldImage = imageView.image
        let oldTier = baseDisplayedPixelWidth
        let targetKey = imageKeys.indices.contains(currentIndex) ? imageKeys[currentIndex] : nil
        finalizePendingPageTurn()
        guard let targetKey = targetKey,
              imageKeys.indices.contains(currentIndex),
              imageKeys[currentIndex] == targetKey else { return }
        scale = 1
        tx = min(max(presentedNeighborTx, -width), width)
        ty = 0
        applyTransform(animated: false)
        if imageKeys.count > 1, turnDirection != 0, let oldImage = oldImage {
            let oldIndex = (currentIndex - turnDirection + imageKeys.count) % imageKeys.count
            if oldIndex != currentIndex {
                neighborIndex = oldIndex
                neighborDirection = -turnDirection
                neighborImageView.image = oldImage
                neighborDisplayedPixelWidth = oldTier
                neighborImageView.isHidden = false
                neighborImageView.transform = CGAffineTransform(translationX: presentedImageTx, y: 0)
            }
        }
    }

    func navigate(direction: Int, velocityX: CGFloat = 0) {
        guard profileIsCurrent else { retireProfilePages(); return }
        // 上一页滑入未完又翻：先定格交接再起新页，不吞手势。
        finalizePendingPageTurn()
        if imageKeys.count <= 1 {
            // 审计三轮 #27：单张时不翻页，但向前越过末尾仍可向网格要下一页
            //（首开即末张时 maybeRequestMorePages 已发过首轮请求；空页回包
            // 后无新图，靠这里再次触发续页，不用关灯箱重开）。向后翻与确认
            // 末页时仍直接返回，走 pan 的回弹。
            if direction == 1, hasMorePages || isRequestingMorePages {
                requestMorePagesBeyondEnd()
            }
            return
        }
        let next = currentIndex + direction
        let wrapped = (next + imageKeys.count) % imageKeys.count
        let targetKey = imageKeys[wrapped]
        let targetID = profilePages?.ids[wrapped]
        let isWrap = next < 0 || next >= imageKeys.count
        if isWrap, direction == 1 {
            // C1：还有后续页时不回绕——先请网格续拉，等新页到了再往前翻；
            // 确认末页（hasMorePages 为 false）后才走原有回绕。
            if hasMorePages || isRequestingMorePages {
                requestMorePagesBeyondEnd()
                return
            }
        }
        // B5 补：回绕目标在内存缓存里、相邻槽又没就绪时直接即时交接。
        if isWrap, !(neighborIndex == wrapped && neighborImageView.image != nil),
           let cached = cachedWrapTargetImage(forKey: imageKeys[wrapped]) {
            currentIndex = wrapped
            resetZoom(animated: false)
            updateCounter()
            handoverWrapTarget(image: cached)
            updateViewEntryAvailability()
            return
        }
        let width = pageWidthValue()
        let offX: CGFloat = direction > 0 ? -width : width
        let duration = pageTurnDuration(direction: direction, velocityX: velocityX, width: width)
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        pageTurnGeneration += 1
        let generation = pageTurnGeneration
        isNavigating = true
        // 状态先提交：下标／页码／显示身份立即生效，动画只剩视觉滑入；
        // 中途抓取定格交接后即可再拖（见 finalizePendingPageTurn）。
        currentIndex = wrapped
        updateCounter()
        showingInitialThumbnail = false
        clearTiledZoom()
        zoomHiResKey = nil
        zoomHiResWidth = 0
        if neighborIndex == wrapped && neighborImageView.image != nil {
            // 快路径：相邻图已贴边跟手，两图一次动画到终位再换图交接。
            displayedImageKey = targetKey
            isFailed = false
            retryButton.isHidden = true
            loadingKey = targetKey
            imageLoadGeneration += 1
            baseRequestedPixelWidth = 0
            baseDisplayedPixelWidth = 0
            prefetchAdjacent()
            updateViewEntryAvailability()
            let finish: () -> Void = { [weak self] in
                guard let self = self else { return }
                guard self.profileIsCurrent, self.imageKeys.indices.contains(self.currentIndex),
                      self.profilePages?.ids[self.currentIndex] == targetID,
                      self.imageKeys[self.currentIndex] == targetKey else {
                    self.abortStalePageTurn()
                    return
                }
                self.scale = 1
                self.tx = 0
                self.ty = 0
                self.imageView.image = self.neighborImageView.image
                self.baseDisplayedPixelWidth = self.neighborDisplayedPixelWidth
                self.baseRequestedPixelWidth = self.baseDisplayedPixelWidth
                self.imageView.transform = .identity
                self.liveOverlay?.transform = .identity
                self.hideNeighbor()
                self.updateLoadingSpinner()
                self.updateLiveOverlay()
                self.isNavigating = false
                self.maybeUpgradeBaseResolutionForLayout()
                self.updateViewEntryAvailability()
                self.maybeRequestMorePages()
            }
            if reduceMotion {
                finish()
                return
            }
            pendingPageTurnFinish = finish
            UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState], animations: {
                self.tx = offX
                self.ty = 0
                self.applyTransform(animated: false)
                self.neighborImageView.transform = .identity
            }, completion: { [weak self] _ in
                guard let self = self, self.pageTurnGeneration == generation else { return }
                self.finalizePendingPageTurn()
            })
            return
        }
        // 回落路径：目标槽位贴到翻页方向外侧（拖动中已贴好不重置），
        // 两图一次动画同步到位；交接时目标已加载即用目标图，未加载则
        // imageView 先空 + 加载圈，loadCurrent 回包填图，旧图不滑回。
        let hadNeighborSlot = (neighborIndex == wrapped)
        neighborIndex = wrapped
        neighborDirection = direction
        if !hadNeighborSlot {
            neighborImageView.image = nil
            neighborImageView.isHidden = false
            neighborImageView.transform = CGAffineTransform(translationX: CGFloat(direction) * width, y: 0)
            if let url = viewerImageURL(key: imageKeys[wrapped]) {
                BearyImageLoader.shared.load(url: url, downsampleToWidth: width * UIScreen.main.scale) { [weak self] img in
                    guard let self = self, self.profileIsCurrent, self.neighborIndex == wrapped,
                          self.imageKeys.indices.contains(wrapped), self.profilePages?.ids[wrapped] == targetID else { return }
                    self.neighborImageView.image = img
                }
            }
        } else {
            neighborImageView.isHidden = false
        }
        displayedImageKey = neighborImageView.image != nil ? targetKey : nil
        updateViewEntryAvailability()
        let finishFallback: () -> Void = { [weak self] in
            guard let self = self else { return }
            guard self.profileIsCurrent, self.imageKeys.indices.contains(self.currentIndex),
                  self.profilePages?.ids[self.currentIndex] == targetID,
                  self.imageKeys[self.currentIndex] == targetKey else {
                self.abortStalePageTurn()
                return
            }
            self.scale = 1
            self.tx = 0
            self.ty = 0
            self.imageView.transform = .identity
            self.liveOverlay?.transform = .identity
            if let targetImage = self.neighborImageView.image {
                self.imageView.image = targetImage
                self.displayedImageKey = targetKey
                self.isFailed = false
                self.retryButton.isHidden = true
                self.loadingKey = targetKey
            } else {
                self.imageView.image = nil
                self.displayedImageKey = nil
            }
            self.hideNeighbor()
            self.loadCurrent()
            self.isNavigating = false
            self.updateViewEntryAvailability()
            self.maybeRequestMorePages()
        }
        if reduceMotion {
            finishFallback()
            return
        }
        pendingPageTurnFinish = finishFallback
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState], animations: {
            self.tx = offX
            self.ty = 0
            self.applyTransform(animated: false)
            self.neighborImageView.transform = .identity
        }, completion: { [weak self] _ in
            guard let self = self, self.pageTurnGeneration == generation else { return }
            self.finalizePendingPageTurn()
        })
    }

    /// 审计 15 项第 2 项：翻页动画期间目标照片被撤时的安全回退——动画已把
    /// 当前图滑出、相邻图滑入，复位 transform 回到当前图、撤掉相邻槽、
    /// 重新加载当前下标（prune 若换了当前图，loadCurrent 会跟进新下标；
    /// 全部撤完时 prune 已关灯箱，loadCurrent 的空表守卫直接返回）。
    func abortStalePageTurn() {
        guard profileIsCurrent else { retireProfilePages(); return }
        pendingPageTurnFinish = nil
        scale = 1
        tx = 0
        ty = 0
        clearTiledZoom()
        imageView.transform = .identity
        liveOverlay?.transform = .identity
        hideNeighbor()
        updateCounter()
        loadCurrent()
        isNavigating = false
        updateViewEntryAvailability()
        maybeRequestMorePages()
    }
}
