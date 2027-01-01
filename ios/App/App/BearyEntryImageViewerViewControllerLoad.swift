import UIKit
import Photos
import ObjectiveC
import ImageIO
import QuartzCore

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
            counterLabel.textColor = reviewPhotoChrome == nil ? .white : BearyColors.ink
            loadingSpinner.setBright(BearyReviewViewerPolicy.bright(paper: reviewPhotoChrome != nil, fallback: true))
        } else {
            // 审计 15 项第 15 项：加载占位期间前景色与占位底匹配——
            // 占位底走 BearyColors.bg（浅白／深黑），浅色下不用纯白圈
            // 与白计数，深色下仍用原有 bright 白版。
            let dark = traitCollection.userInterfaceStyle == .dark
            loadingSpinner.setBright(BearyReviewViewerPolicy.bright(paper: reviewPhotoChrome != nil, fallback: dark))
            counterLabel.textColor = dark && reviewPhotoChrome == nil ? .white : BearyColors.ink
            loadingSpinner.startSpinning()
            // 111：与加载圈同条件显隐——目标未到时底色占位层先盖住
            // 全屏（页面底色），弱网切图不再是纯黑中场；图到即藏。
            placeholderView.isHidden = false
        }
    }

    func loadCurrent() {
        guard profileIsCurrent else { retireProfilePages(); return }
        // 2026-10-29 第 15 项：本地图模式——UIImage 直显，不走网络、不预取、
        // 不置失败态（本地图恒有图，失败重试入口不适用）。
        if !localImages.isEmpty {
            clearTiledZoom()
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
        clearTiledZoom()
        loadingKey = key
        imageLoadGeneration += 1
        let generation = imageLoadGeneration
        baseRequestedPixelWidth = 0
        baseDisplayedPixelWidth = 0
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
        let pageWidth = pageWidthValue()
        let requestedWidth = ceil(pageWidth * UIScreen.main.scale)
        // 缓存优先第 13 条：首张无传入缩略图时，磁盘已缓存的全图先同步画出来，
        // 不转圈等异步回包；未命中时走现有转圈口径。只改首张这条路，相邻槽／
        // 翻页／放大升级／预取不动；随后 load() 照常跑，回包即同一张图。
        if currentIndex == initialIndex, imageView.image == nil,
           let cached = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: requestedWidth) {
            imageView.image = cached
            displayedImageKey = key
            baseDisplayedPixelWidth = requestedWidth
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
        requestBaseImage(url: url, key: key, requestedWidth: requestedWidth, generation: generation)
        updateLoadingSpinner()
    }

    func maybeUpgradeBaseResolutionForLayout() {
        guard profileIsCurrent, viewIfLoaded?.window != nil, localImages.isEmpty, !isNavigating,
              !dismissDragActive, let key = currentPhotoKey, loadingKey == key,
              view.bounds.width > 0, !isBeingDismissed else { return }
        let width = ceil(pageWidthValue() * UIScreen.main.scale)
        guard width > max(baseRequestedPixelWidth, baseDisplayedPixelWidth),
              let url = viewerImageURL(key: key) else { return }
        // Reuse the loader without clearing the image, updating its transform,
        // restarting the spinner or resetting zoom.
        requestBaseImage(url: url, key: key, requestedWidth: width, generation: imageLoadGeneration)
        if scale > 1 { maybeUpgradeZoomResolution() }
    }

    private func requestBaseImage(url: URL, key: String, requestedWidth: CGFloat, generation: Int) {
        baseRequestedPixelWidth = max(baseRequestedPixelWidth, requestedWidth)
        BearyImageLoader.shared.load(url: url, downsampleToWidth: requestedWidth) { [weak self] img in
            guard let self = self else { return }
            if !self.profileIsCurrent || self.loadingKey != key || self.currentPhotoKey != key ||
                self.isBeingDismissed || generation != self.imageLoadGeneration { return }
            // 第 4 项·高清优先：同图已显示更高清升级版时，迟到的基础回包
            // 不再覆盖回去（基础宽恒小于升级宽；旋转后基础宽若已反超，
            // 则它不再是“更低”，照常接受）。失败分支同样跳过：好图已在屏，
            // 不应再压上失败态。
            guard requestedWidth >= self.baseDisplayedPixelWidth else { return }
            // A rotation must not let a narrow callback masquerade as a wider one.
            if self.tiledZoomKey == nil, self.zoomHiResKey == key,
               self.zoomHiResWidth > requestedWidth { return }
            if let img = img {
                // 高清到了：正显缩略图时短淡入换上（未放大时走局部状态时长；
                // 已放大直接换，transform 一字不动；减动效开时直接换）。
                if self.showingInitialThumbnail, self.scale == 1, BearyMotion.animated(true) {
                    UIView.transition(with: self.imageView, duration: BearyMotion.micro, options: [.transitionCrossDissolve, .allowUserInteraction], animations: {
                        self.imageView.image = img
                    }, completion: nil)
                } else {
                    self.imageView.image = img
                }
                // B5：高清到了，屏上图即当前 key，入口随之放行。
                self.displayedImageKey = key
                self.baseDisplayedPixelWidth = requestedWidth
                self.showingInitialThumbnail = false
                self.isFailed = false
                self.retryButton.isHidden = true
            } else {
                // 高清失败：缩略图仍在屏（上一步未清图），只亮重试入口。
                guard requestedWidth >= self.baseRequestedPixelWidth else { return }
                if self.displayedImageKey == key && self.baseDisplayedPixelWidth > 0 { return }
                self.isFailed = true
                self.retryButton.isHidden = false
            }
            self.updateLoadingSpinner()
            self.updateViewEntryAvailability()
        }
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

    /// 原画质查看（Li 定版：发布时什么样以后看就什么样，HDR 就 HDR、
    /// 4K 就 4K）：放大后按需升级到原图清晰度，不再有 3072 封顶。
    /// 首屏继续用页宽档轻量版本（缩略可降）；目标宽度 = 页宽 × 屏幕
    /// scale × 当前缩放，即屏上实际需要的像素数，永不超过原图本身。
    /// 大图不整图解码爆内存，分三路：
    /// ① SDR 且原图最长边 > 3072：CATiledLayer 分块渲染原图字节
    ///    （BearyTiledImageView），只解码屏上瓷砖，原图全分辨率可达；
    /// ② HDR 增益图／DNG：分块画 CGImage 会丢增益图／RAW 解码，故走
    ///    加载器按缩放档降采样（HDR 路 preparingThumbnail 保增益图，
    ///    灯箱 imageView 已开 preferredImageDynamicRange=.high）；
    /// ③ 其余：加载器解码 min(目标宽, 原图最长边)，即原图本身。
    /// 同图已升级到同宽或更高时不重复加载；回包时图已切走、缩放已回
    /// 1 时不替换；替换只换 imageView.image／分块层显隐，当前
    /// transform（缩放位置）一字不动。
    /// 第 4 项·竞态守门：回包另凭发起时代次校验（过期代次丢弃），并按
    /// 清晰度优先级接受——只接受不低于已显示升级版的结果，迟到的低清
    /// 回包丢弃且不拉低 zoomHiResWidth 水位，画面不再重新变糊。
    func maybeUpgradeZoomResolution() {
        guard scale > 1, localImages.isEmpty, currentIndex >= 0, currentIndex < imageKeys.count else { return }
        let key = imageKeys[currentIndex]
        let baseWidth = pageWidthValue() * UIScreen.main.scale
        let targetWidth = baseWidth * scale
        if zoomHiResKey == key && targetWidth <= zoomHiResWidth { return }
        guard targetWidth > baseWidth else { return }
        guard let url = viewerImageURL(key: key) else { return }
        // 分块层已在显这张原图：全分辨率已可达，只抬水位不重取字节。
        if tiledZoomKey == key && tiledImageView.hasImage {
            zoomHiResKey = key
            zoomHiResWidth = max(zoomHiResWidth, targetWidth)
            return
        }
        let generation = imageLoadGeneration
        // 先取原图字节判类型与原尺寸（本地／磁盘命中即回，不重复下载）；
        // 取不到时回落旧路按档解码，失败口径与旧版一致（旧图保留）。
        BearyImageLoader.shared.loadImageData(url: url) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard self.profileIsCurrent, self.currentIndex >= 0, self.currentIndex < self.imageKeys.count,
                      self.imageKeys[self.currentIndex] == key, self.scale > 1,
                      generation == self.imageLoadGeneration else { return }
                if self.zoomHiResKey == key && targetWidth <= self.zoomHiResWidth { return }
                switch result {
                case .success(let data):
                    self.applyZoomUpgrade(data: data, key: key, url: url,
                                          targetWidth: targetWidth, generation: generation)
                case .failure:
                    self.loadZoomTier(url: url, key: key, targetWidth: targetWidth, generation: generation)
                }
            }
        }
    }

    /// 原图字节到手后分路（见 maybeUpgradeZoomResolution 三路口径）。
    private func applyZoomUpgrade(data: Data, key: String, url: URL, targetWidth: CGFloat, generation: Int) {
        let maxEdge = Self.originalMaxEdge(data: data)
        let isHDR = BearyHDRGainMap.hasGainMap(data)
        let isRAW = BearyRAWImage.isDNG(data)
        if !isHDR, !isRAW, let maxEdge = maxEdge, maxEdge > 3072,
           tiledImageView.setImage(data: data) {
            tiledZoomKey = key
            tiledImageView.transform = imageView.transform
            tiledImageView.isHidden = false
            showingInitialThumbnail = false
            zoomHiResKey = key
            // 分块渲染的是原图全分辨率，水位记原图最长边，后续放大不重取。
            zoomHiResWidth = maxEdge
            displayedImageKey = key
            isFailed = false
            retryButton.isHidden = true
            updateViewEntryAvailability()
            return
        }
        // HDR／DNG／小图：按缩放档解码，封顶只认原图本身，不认 3072。
        let tierWidth = maxEdge.map { min(targetWidth, $0) } ?? targetWidth
        loadZoomTier(url: url, key: key, targetWidth: tierWidth, generation: generation)
    }

    /// 按档解码一路：加载器 ImageIO 降采样（HDR 保增益图），只解目标档。
    private func loadZoomTier(url: URL, key: String, targetWidth: CGFloat, generation: Int) {
        BearyImageLoader.shared.load(url: url, downsampleToWidth: targetWidth) { [weak self] img in
            guard let self = self, let img = img else { return }
            guard self.profileIsCurrent, self.currentIndex >= 0, self.currentIndex < self.imageKeys.count,
                  self.imageKeys[self.currentIndex] == key, self.scale > 1,
                  generation == self.imageLoadGeneration else { return }
            if self.zoomHiResKey == key && targetWidth <= self.zoomHiResWidth { return }
            guard targetWidth >= self.baseDisplayedPixelWidth else { return }
            self.imageView.image = img
            self.baseDisplayedPixelWidth = targetWidth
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

    /// 原图最长边（只读容器头不解码像素）；读不到返 nil，调用方按档解码。
    private static func originalMaxEdge(data: Data) -> CGFloat? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pw = props[kCGImagePropertyPixelWidth] as? Int, pw > 0,
              let ph = props[kCGImagePropertyPixelHeight] as? Int, ph > 0 else { return nil }
        return CGFloat(max(pw, ph))
    }

    /// 撤分块层：切图／翻页交接／缩回 1 倍时调用，原图字节随之释放，
    /// 屏上回到 imageView 的基础档（与分块层同图同框，无跳变）。
    func clearTiledZoom() {
        // 分块层撤下后高清只剩 imageView 基础档，水位须同步清零，
        // 否则再放大被「已升级」守卫挡住、永远停在基础档。
        if tiledZoomKey != nil {
            zoomHiResKey = nil
            zoomHiResWidth = 0
        }
        tiledZoomKey = nil
        tiledImageView.clear()
        tiledImageView.isHidden = true
        tiledImageView.transform = .identity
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
            neighborDisplayedPixelWidth = 0
            neighborImageView.isHidden = false
            if let url = viewerImageURL(key: imageKeys[target]) {
                let w = pageWidthValue()
                let targetID = profilePages?.ids[target]
                BearyImageLoader.shared.load(url: url, downsampleToWidth: w * UIScreen.main.scale) { [weak self] img in
                    guard let self = self, self.profileIsCurrent, self.neighborIndex == target,
                          self.imageKeys.indices.contains(target), self.profilePages?.ids[target] == targetID else { return }
                    let requested = ceil(w * UIScreen.main.scale)
                    guard let img, requested >= self.neighborDisplayedPixelWidth else { return }
                    self.neighborImageView.image = img
                    self.neighborDisplayedPixelWidth = requested
                }
            }
        }
        let w = pageWidthValue()
        neighborImageView.transform = CGAffineTransform(translationX: dragX + CGFloat(direction) * w, y: 0)
    }

    func hideNeighbor() {
        neighborIndex = nil
        neighborDirection = 0
        neighborDisplayedPixelWidth = 0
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

/// 原画质分块查看层：CATiledLayer 按屏上瓷砖解码原图，大图放大不整图
/// 解码（48MP 整解约 190MB，分块只占可见瓷砖）。与灯箱 imageView 同框
/// （全屏约束、scaleAspectFit 同口径）、同 transform，盖在其上；底下
/// imageView 的基础档仍在，瓷砖未到时不露黑。只承载 SDR 原图——HDR
/// 增益图与 DNG 不进这里（见 maybeUpgradeZoomResolution 三路口径）。
/// 原图字节由 CGImage 数据源持有，clear 后释放。
final class BearyTiledImageView: UIView {
    override class var layerClass: AnyClass { CATiledLayer.self }

    private var cgImage: CGImage?
    private var orientation: Int = 1
    private var orientedPixelSize: CGSize = .zero
    var hasImage: Bool { cgImage != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        contentScaleFactor = UIScreen.main.scale
        if let tiled = layer as? CATiledLayer {
            tiled.tileSize = CGSize(width: 256, height: 256)
            // 5 档：1/16 … 1 倍原图；bias 3 允许放大到 8 倍档取瓷砖，
            // 覆盖灯箱最大 4 倍缩放，原图分辨率在任一缩放下都够得着。
            tiled.levelsOfDetail = 5
            tiled.levelsOfDetailBias = 3
            // fadeDuration 为类属性不可实例赋值：保留系统瓷砖淡入，
            // 底下基础档同图同框，淡入即由糊到锐、无黑场。
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 挂原图字节：只建数据源与 CGImage 句柄，不解码像素（瓷砖绘制时
    /// 才按需解码）。容器头读不到／建图失败返 false，调用方回落按档解码。
    @discardableResult
    func setImage(data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pw = props[kCGImagePropertyPixelWidth] as? Int, pw > 0,
              let ph = props[kCGImagePropertyPixelHeight] as? Int, ph > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return false }
        orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        cgImage = image
        // EXIF 5–8 为横竖互换档，显示尺寸宽高对调（与缩略图带方向变换同口径）。
        orientedPixelSize = (5...8).contains(orientation)
            ? CGSize(width: ph, height: pw)
            : CGSize(width: pw, height: ph)
        setNeedsDisplay()
        return true
    }

    func clear() {
        cgImage = nil
        orientedPixelSize = .zero
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let cgImage = cgImage, orientedPixelSize.width > 0, orientedPixelSize.height > 0,
              bounds.width > 0, bounds.height > 0,
              let ctx = UIGraphicsGetCurrentContext() else { return }
        // scaleAspectFit 同口径：等比适配、居中。
        let fit = min(bounds.width / orientedPixelSize.width, bounds.height / orientedPixelSize.height)
        let drawnSize = CGSize(width: orientedPixelSize.width * fit, height: orientedPixelSize.height * fit)
        let drawnRect = CGRect(x: (bounds.width - drawnSize.width) / 2,
                               y: (bounds.height - drawnSize.height) / 2,
                               width: drawnSize.width, height: drawnSize.height)
        guard drawnRect.intersects(rect) else { return }
        ctx.saveGState()
        ctx.clip(to: rect)
        // 先把坐标系换到「显示方向像素空间」（原点左上、y 向下），
        // 再按 EXIF 方向把原始像素映射进来，最后画整图——CATiledLayer
        // 已把上下文裁到本瓷砖，系统只解码瓷砖覆盖的区域。
        ctx.translateBy(x: drawnRect.minX, y: drawnRect.minY)
        ctx.scaleBy(x: fit, y: fit)
        ctx.concatenate(Self.orientationTransform(orientation: orientation,
                                                  rawWidth: CGFloat(cgImage.width),
                                                  rawHeight: CGFloat(cgImage.height)))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        ctx.restoreGState()
    }

    /// EXIF 方向映射：CGContext.draw 在 y 向下上下文里把图上下翻转画
    /// （原始像素 (u,v) 落到 (u, H-v)），本变换在此基础上把落点送到
    /// 显示方向坐标。逐档按 EXIF 定义推导（6=顺时针转 90° 显示等）。
    private static func orientationTransform(orientation: Int, rawWidth w: CGFloat, rawHeight h: CGFloat) -> CGAffineTransform {
        switch orientation {
        case 2: // 水平镜像
            return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 3: // 转 180°
            return CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case 4: // 垂直镜像
            return .identity
        case 5: // 主对角转置
            return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        case 6: // 顺时针转 90° 显示
            return CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 7: // 副对角转置
            return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        case 8: // 逆时针转 90° 显示
            return CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w)
        default: // 1 与未知档：只抵消 CG 绘制的上下翻转
            return CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        }
    }
}
