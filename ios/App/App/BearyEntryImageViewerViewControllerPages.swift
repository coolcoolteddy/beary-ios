import UIKit
import Photos
import ObjectiveC

// O-2 拆分：翻页／追加（自 BearyEntryImageViewerViewController.swift 纯搬移，零行为变化）

extension BearyEntryImageViewerViewController {

    /// 第 22 轮 B5：撤下已失效的照片（互关解除后相册重滤时调用）。
    /// 只删 invalid 里的 key、其余顺序不变；当前图被撤时就近留下一张
    /// （优先同位、否则末张）；全部撤完即关闭灯箱；本地图模式不走 key，不动。
    /// 在途加载凭 loadCurrent 的代次守门丢弃，不会把已撤的图盖回来。
    /// 审计 15 项第 1 项：当前屏上这张被撤时立即清图——旧图已失效，
    /// 不能像普通切图（P2-25）那样留到新图到达；替代图加载失败时
    /// 失效照片也不得继续留在屏上。当前图未被撤时保持旧行为。
    func pruneImageKeys(_ invalidKeys: Set<String>) {
        guard localImages.isEmpty else { return }
        guard !invalidKeys.isEmpty else { return }
        let currentKey = (currentIndex >= 0 && currentIndex < imageKeys.count) ? imageKeys[currentIndex] : nil
        let keptIndices = imageKeys.indices.filter { !invalidKeys.contains(imageKeys[$0]) }
        let keptKeys = keptIndices.map { imageKeys[$0] }
        let keptEntryIds = keptIndices.map { $0 < imageEntryIds.count ? imageEntryIds[$0] : nil }
        guard keptKeys != imageKeys else { return }
        guard !keptKeys.isEmpty else {
            dismiss(animated: BearyMotion.animated(true), completion: nil)
            return
        }
        imageKeys = keptKeys
        imageEntryIds = keptEntryIds
        // 审计 15 项第 1 项：屏上图／当前图被撤时立即清掉（见函数头注释）。
        let displayedPhotoPruned = displayedImageKey.map { invalidKeys.contains($0) } ?? false
        let currentPhotoPruned = currentKey.map { invalidKeys.contains($0) } ?? false
        if let currentKey = currentKey, let keptIndex = keptKeys.firstIndex(of: currentKey) {
            currentIndex = keptIndex
        } else {
            currentIndex = min(currentIndex, keptKeys.count - 1)
            showingInitialThumbnail = false
        }
        initialIndex = min(initialIndex, keptKeys.count - 1)
        // 审计 8 第 4 项：当前图仍有效时只更新下标／计数／相邻项——缩放、
        // 平移与屏上图一字不动；当前图确实被撤时才清图、清缩放并切到新图。
        if displayedPhotoPruned || currentPhotoPruned {
            zoomHiResKey = nil
            zoomHiResWidth = 0
            resetZoom(animated: false)
            imageView.image = nil
            displayedImageKey = nil
            showingInitialThumbnail = false
            initialThumbnail = nil
            isFailed = false
            retryButton.isHidden = true
            updateViewEntryAvailability()
            rebuildDots()
            updateCounter()
            loadCurrent()
        } else {
            rebuildDots()
            updateCounter()
            prefetchAdjacent()
        }
    }

    /// C1：网格和灯箱订阅同一个分页结果——网格续拉的新页按照片 key
    /// 追加到灯箱末尾（去重：已在灯箱里的 key 不重复加）。调用方在
    /// 主线程调；新页到了且用户仍停在越过末尾那张时，自动往前翻一页。
    func appendImageKeys(_ keys: [String], liveVideos newLiveVideos: [String: String]?, hasMorePages: Bool, entryIds: [String?]? = nil) {
        self.hasMorePages = hasMorePages
        isRequestingMorePages = false
        loadMoreFailed = false
        let oldCount = imageKeys.count
        var seen = Set(imageKeys)
        var added = 0
        // entryIds 与 keys 等长时随 key 同步追加，否则补 nil，保持与 imageKeys 等长。
        let newEntryIds: [String?] = (entryIds?.count == keys.count) ? entryIds! : Array(repeating: nil, count: keys.count)
        for (offset, key) in keys.enumerated() {
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            imageKeys.append(key)
            imageEntryIds.append(newEntryIds[offset])
            added += 1
        }
        if let newLiveVideos = newLiveVideos, !newLiveVideos.isEmpty {
            if liveVideos == nil {
                liveVideos = newLiveVideos
            } else {
                for (key, value) in newLiveVideos {
                    liveVideos?[key] = value
                }
            }
        }
        rebuildDots()
        updateCounter()
        updateLoadMoreHint()
        if added > 0 {
            prefetchAdjacent()
        }
        guard let from = pendingAdvanceFromIndex else { return }
        pendingAdvanceFromIndex = nil
        // 仍停在越过末尾那张、手指已离开、且新页确实到了，才自动往前翻；
        // 用户已翻走或手指还在拖动时不抢方向，留给下次滑动。
        guard from == currentIndex, from == oldCount - 1,
              imageKeys.count > oldCount,
              panGesture?.state != .began, panGesture?.state != .changed else { return }
        navigate(direction: 1)
    }

    /// 审计 8 第 1 项：后台回包非纯追加时，按网格的有序照片列表整体同步
    /// 灯箱（不再把新图追加到末尾）。当前图凭 (entryId, imageKey) 保住：
    /// 仍在列表里时只更新下标／计数／相邻项，缩放、平移与屏上图一字不动；
    /// 已不在列表里（调用方应先 prune）时按下标就近落位并重载。
    func syncImageKeys(_ keys: [String], liveVideos newLiveVideos: [String: String]?, hasMorePages: Bool, entryIds: [String?]? = nil) {
        guard localImages.isEmpty else { return }
        self.hasMorePages = hasMorePages
        isRequestingMorePages = false
        loadMoreFailed = false
        let currentIdentity = currentPhotoIdentity
        imageKeys = keys
        imageEntryIds = (entryIds?.count == keys.count) ? entryIds! : Array(repeating: nil, count: keys.count)
        if let newLiveVideos = newLiveVideos, !newLiveVideos.isEmpty {
            liveVideos = newLiveVideos
        }
        if let identity = currentIdentity,
           let keptIndex = keys.indices.first(where: {
               keys[$0] == identity.imageKey && imageEntryIds[$0] == identity.entryId
           }) ?? keys.firstIndex(of: identity.imageKey) {
            currentIndex = keptIndex
            initialIndex = min(initialIndex, max(keys.count - 1, 0))
            rebuildDots()
            updateCounter()
            updateLoadMoreHint()
            prefetchAdjacent()
        } else if keys.isEmpty {
            dismiss(animated: BearyMotion.animated(true), completion: nil)
        } else {
            currentIndex = min(currentIndex, keys.count - 1)
            initialIndex = min(initialIndex, keys.count - 1)
            zoomHiResKey = nil
            zoomHiResWidth = 0
            resetZoom(animated: false)
            imageView.image = nil
            displayedImageKey = nil
            showingInitialThumbnail = false
            initialThumbnail = nil
            isFailed = false
            retryButton.isHidden = true
            updateViewEntryAvailability()
            rebuildDots()
            updateCounter()
            updateLoadMoreHint()
            loadCurrent()
        }
    }

    /// C1：续拉失败时由网格通知——提示切到失败文案，下次越过末尾再请求一次。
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
    /// 仍停在越过末尾那张时由 appendImageKeys 自动往前翻。单张时只请求、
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
                neighborImageView.isHidden = false
                neighborImageView.transform = CGAffineTransform(translationX: presentedImageTx, y: 0)
            }
        }
    }

    func navigate(direction: Int, velocityX: CGFloat = 0) {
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
            prefetchAdjacent()
            updateViewEntryAvailability()
            let finish: () -> Void = { [weak self] in
                guard let self = self else { return }
                guard self.imageKeys.indices.contains(self.currentIndex),
                      self.imageKeys[self.currentIndex] == targetKey else {
                    self.abortStalePageTurn()
                    return
                }
                self.scale = 1
                self.tx = 0
                self.ty = 0
                self.imageView.image = self.neighborImageView.image
                self.imageView.transform = .identity
                self.liveOverlay?.transform = .identity
                self.hideNeighbor()
                self.updateLoadingSpinner()
                self.updateLiveOverlay()
                self.isNavigating = false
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
                    guard let self = self, self.neighborIndex == wrapped else { return }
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
            guard self.imageKeys.indices.contains(self.currentIndex),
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
