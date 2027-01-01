import UIKit

// O-2 拆分：照片格子（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

final class BearyProfilePhotoCell: UICollectionViewCell {

    // 按压与到图都缩放照片，分层持有 transform，避免手指按住时
    // 到图回包把按压态提前复位。
    private let pressFeedbackView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        // 原图片视图不接管触摸，新增容器保持同一命中路径与读屏树。
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }()

    private let photoImageView: UIImageView = {
        let imageViewValue = UIImageView()
        imageViewValue.translatesAutoresizingMaskIntoConstraints = false
        imageViewValue.contentMode = .scaleAspectFill
        imageViewValue.clipsToBounds = true
        imageViewValue.layer.cornerRadius = BearyCorners.single
        // R2 G-08：用户照片不随 Smart Invert 反色（时间线/灯箱同口径）。
        imageViewValue.accessibilityIgnoresInvertColors = true
        imageViewValue.backgroundColor = BearyColors.surface2
        return imageViewValue
    }()

    private var loadingKey: String?
    private var recoveredPhotoToken: BearyImageLoader.LocalPhotoRetryToken?
    private var recoveredPhotoRequest: URLSessionDataTask?
    private var recoveredPhotoRequestInFlight = false

    private func resetRecoveredPhotoRequest() {
        recoveredPhotoRequest?.cancel()
        recoveredPhotoRequest = nil
        recoveredPhotoRequestInFlight = false
        recoveredPhotoToken = nil
    }
    private var tinyImageRequest: URLSessionDataTask?
    private var fullImageRequest: URLSessionDataTask?

    private func cancelImageRequests() {
        tinyImageRequest?.cancel()
        fullImageRequest?.cancel()
        tinyImageRequest = nil
        fullImageRequest = nil
    }

    deinit {
        tinyImageRequest?.cancel()
        fullImageRequest?.cancel()
    }

    /// r13-#5：读屏用的照片序号（1 起，由 cellForItemAt 传入）。
    private var photoIndex: Int = 0

    /// 读屏用的照片总数（0 = 不报总数，照片墙口径不变；日记内联
    /// 九宫格传入本篇图数，报第几张共几张）。
    private var photoTotal: Int = 0

    /// r13-#9：缩略图逐次请求代次——每次 configure 递增；完成回调除
    /// key 比较外再核代次。prepareForReuse 不重置（单调递增，旧回包
    /// 永不与新请求同代）；复用／重新配置／点击重试都走 configure，
    /// 三路递增都在此处。
    private var loadGeneration = 0

    /// 灯箱先显缩略图：只读露出当前格已显示的图（未加载出为 nil）。
    var displayedThumbnail: UIImage? { photoImageView.image }

    /// 实况覆盖层挂载点：挂 photoImageView 子视图（与其余图片槽同款），
    /// 按压缩放 photoImageView 时覆盖层与角标同步跟随；photoImageView
    /// 本身圆角裁剪，角标内缩不被切。
    var livePhotoOverlayHost: UIView { photoImageView }

    /// 本格当前配置的照片 key（关场回格时核对，复用串格不飞错格）。
    private(set) var configuredPhotoID: BearyProfilePhotoID?
    private var sourceIsCurrent: (() -> Bool)?
    var configuredImageKey: String? { loadingKey }

    /// 单张三态（加载中／成功／失败）：失败格不留淡色空白，见 configure。
    /// VC 的 didSelectItemAt 读它判定“失败格点按重试、不进灯箱”。
    private(set) var isFailed = false

    /// 本次请求代次的完整图是否已显示：小图回调凭它决定贴不贴占位。
    private var fullImageShownGeneration = 0

    private let failedLabel: UILabel = {
        let labelValue = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 2, alignment: .center, lineBreakMode: .byTruncatingTail)
        labelValue.text = NSLocalizedString("common.load_failed", comment: "")
        labelValue.isHidden = true
        return labelValue
    }()

    // The feed also uses this cell. A caption exists only in the review contact sheet.
    private var printCaption: ReviewPrintCaption?
    private var printBottom: NSLayoutConstraint!
    var printFrame: CGRect { pressFeedbackView.convert(pressFeedbackView.bounds, to: nil) }
    var printOrigin: UIView { pressFeedbackView }

    func configurePrint(day: Int?, date: String?, open: @escaping () -> Bool) {
        printBottom.constant = -ReviewPrintCaption.height
        photoImageView.layer.cornerRadius = BearyCorners.small
        printCaption?.isHidden = true
        printCaption?.open = nil
        accessibilityCustomActions = nil
        guard let day, let date else { return }
        let caption = printCaption ?? ReviewPrintCaption(frame: .zero)
        if printCaption == nil {
            printCaption = caption
            contentView.addSubview(caption)
            caption.translatesAutoresizingMaskIntoConstraints = false
            caption.isAccessibilityElement = false
            NSLayoutConstraint.activate([
                caption.topAnchor.constraint(equalTo: pressFeedbackView.bottomAnchor),
                caption.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                caption.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                caption.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            ])
        }
        caption.day = day
        caption.open = open
        caption.isHidden = false
        let title = NSLocalizedString("trash.restored.view_entry", comment: "") + " · " + date
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: title) { _ in open() }]
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // r13-#5：整格即一个无障碍元素（按钮）：序号＋状态进读屏名，
        // 操作进读屏提示；子视图不单独进读屏树，防焦点碎成多段。
        isAccessibilityElement = true
        accessibilityTraits = .button
        photoImageView.isAccessibilityElement = false
        failedLabel.isAccessibilityElement = false
        contentView.addSubview(pressFeedbackView)
        pressFeedbackView.addSubview(photoImageView)
        contentView.addSubview(failedLabel)
        printBottom = pressFeedbackView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        NSLayoutConstraint.activate([
            pressFeedbackView.topAnchor.constraint(equalTo: contentView.topAnchor),
            pressFeedbackView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            pressFeedbackView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            printBottom,
            photoImageView.topAnchor.constraint(equalTo: pressFeedbackView.topAnchor),
            photoImageView.leadingAnchor.constraint(equalTo: pressFeedbackView.leadingAnchor),
            photoImageView.trailingAnchor.constraint(equalTo: pressFeedbackView.trailingAnchor),
            photoImageView.bottomAnchor.constraint(equalTo: pressFeedbackView.bottomAnchor),
            failedLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            failedLabel.centerYAnchor.constraint(equalTo: pressFeedbackView.centerYAnchor),
            failedLabel.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 4),
            failedLabel.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// r22-A10：照片格按下即时视觉反馈——手指落下时照片轻缩 0.95
    /// （micro 0.16s，与按钮 pressDownVisual 同档同幅），抬手／取消回弹。
    /// 九宫格与个人照片页共用：按压只动外层容器（含照片实况角标），
    /// 不动图片自己的到图淡入，也不动 cell 的错峰入场。
    /// 减动效时直达终值；抬手后的震动与打开／重试逻辑不动。
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            updatePressFeedback(animated: true)
        }
    }

    private func updatePressFeedback(animated: Bool) {
        let target = isHighlighted
            ? CGAffineTransform(scaleX: 0.95, y: 0.95) : .identity
        guard BearyMotion.animated(animated) else {
            pressFeedbackView.layer.removeAllAnimations()
            pressFeedbackView.transform = target
            return
        }
        UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState], animations: {
            self.pressFeedbackView.transform = target
        })
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        discardPhoto()
    }

    func discardPhoto() {
        printCaption?.open = nil
        printCaption?.isHidden = true
        printCaption?.day = 0
        accessibilityCustomActions = nil
        printBottom.constant = 0
        photoImageView.layer.cornerRadius = BearyCorners.single
        loadGeneration += 1
        resetRecoveredPhotoRequest()
        cancelImageRequests()
        loadingKey = nil
        configuredPhotoID = nil
        sourceIsCurrent = nil
        isFailed = false
        photoIndex = 0
        photoTotal = 0
        accessibilityLabel = nil
        accessibilityHint = nil
        photoImageView.image = nil
        photoImageView.bearyHideUnsyncedBlurPlaceholder()
        // 两层动画各自复位，防上一格按压或到图残留到下一格。
        pressFeedbackView.layer.removeAllAnimations()
        pressFeedbackView.transform = .identity
        photoImageView.transform = .identity
        photoImageView.alpha = 1
        photoImageView.layer.removeAllAnimations()
        failedLabel.isHidden = true
        // 审计动效组：错峰入场动的是 cell 本体（alpha/transform），复用时同步
        // 复位本体并清掉在途（含延迟未起播）动画，防残留到下一格。
        layer.removeAllAnimations()
        alpha = 1
        transform = .identity
    }

    /// r13-#5：读屏内容随三态同步更新——加载中／成功／失败各有明确
    /// 的名称与操作提示（序号 1 起）；r13-#9：每次配置递增请求代次。
    private func updateAccessibility() {
        guard photoIndex > 0 else {
            accessibilityLabel = nil
            accessibilityHint = nil
            return
        }
        if photoTotal > 0 {
            let base = String(format: NSLocalizedString("diary.image.accessibility_label_total", comment: ""), photoIndex, photoTotal)
            if isFailed {
                accessibilityLabel = base + NSLocalizedString("diary.image.accessibility_failed_suffix", comment: "")
                accessibilityHint = NSLocalizedString("diary.image.accessibility_hint_retry", comment: "")
            } else if photoImageView.image != nil {
                accessibilityLabel = base
                accessibilityHint = NSLocalizedString("diary.image.accessibility_hint_view", comment: "")
            } else {
                accessibilityLabel = base + NSLocalizedString("diary.image.accessibility_loading_suffix", comment: "")
                accessibilityHint = nil
            }
            return
        }
        if isFailed {
            accessibilityLabel = String(format: NSLocalizedString("profile.photo_indexed_load_failed_accessibility", comment: ""), photoIndex)
            accessibilityHint = NSLocalizedString("diary.image.accessibility_hint_retry", comment: "")
        } else if photoImageView.image != nil {
            accessibilityLabel = String(format: NSLocalizedString("profile.photo_indexed_accessibility", comment: ""), photoIndex)
            accessibilityHint = NSLocalizedString("diary.image.accessibility_hint_view", comment: "")
        } else {
            accessibilityLabel = String(format: NSLocalizedString("profile.photo_indexed_loading_accessibility", comment: ""), photoIndex)
            accessibilityHint = nil
        }
    }

    /// 照片墙缩略图去转圈（2026-11-22 定版口径）：格内不再挂居中转圈，
    /// 改与大图同一套模糊占位＋淡入——先拉 32px 小图放大当模糊占位
    /// （与原图共用一份磁盘字节，不另起下载），原图到后模糊变清晰、
    /// 同时 1.04→1 缩放＋ BearyMotion.normal 淡入；瞬时命中缓存时直设不闪。
    /// 小图失败不挡原图；小图只在完整图未到、未失败时才贴（防后到的小图
    /// 盖掉完整图、或盖在失败占位上）。代次守卫与原来一致。
    func configure(imageKey: String, index: Int, total: Int = 0, photoID: BearyProfilePhotoID? = nil,
                   sourceIsCurrent: (() -> Bool)? = nil) {
        loadGeneration += 1
        cancelImageRequests()
        let requestGeneration = loadGeneration
        resetRecoveredPhotoRequest()
        configuredPhotoID = photoID
        self.sourceIsCurrent = sourceIsCurrent
        loadingKey = imageKey
        photoIndex = index
        photoTotal = total
        isFailed = false
        photoImageView.image = nil
        photoImageView.bearyHideUnsyncedBlurPlaceholder()
        // 同格重配时可能仍按住手指，按压层只归一到当前高亮态。
        updatePressFeedback(animated: false)
        photoImageView.alpha = 1
        photoImageView.transform = .identity
        photoImageView.layer.removeAllAnimations()
        failedLabel.isHidden = true
        updateAccessibility()
        // 默认示例日记：bundle: 图直接读本地，不走服务端 URL、不置失败态。
        if let localImage = BearySampleDiaries.bundledImage(forKey: imageKey) {
            isFailed = false
            failedLabel.isHidden = true
            photoImageView.image = localImage
            updateAccessibility()
            return
        }
        // 媒体迁移片6：未同步格显模糊占位，不亮失败、不给重试
        // （重试也等不到图，同步到达后重配即读本地）。
        if let probeURL = BearyImageURLs.imageURL(key: imageKey, thumb: false),
           BearyImageLoader.shared.isUnsyncedLocalImage(url: probeURL) {
            recoveredPhotoToken = BearyImageLoader.shared.localPhotoRetryToken(url: probeURL)
            photoImageView.bearyShowUnsyncedBlurPlaceholder()
            updateAccessibility()
            return
        }
        guard let url = BearyImageURLs.imageURL(key: imageKey, thumb: BearyImageLoader.shared.shouldUseThumbnailOnly(forKey: imageKey)) else {
            // 地址无效也是失败态：不直接 return 留淡色空白，显失败占位、可点按重试。
            isFailed = true
            failedLabel.isHidden = false
            updateAccessibility()
            return
        }
        let startedAt = Date()
        let downsampleWidth = (bounds.width > 0 ? bounds.width : 120) * UIScreen.main.scale
        tinyImageRequest = BearyImageLoader.shared.load(url: url, downsampleToWidth: 32) { [weak self] tinyImage in
            guard let strongSelf = self, strongSelf.loadingKey == imageKey, requestGeneration == strongSelf.loadGeneration,
                  strongSelf.configuredPhotoID == photoID, strongSelf.sourceIsCurrent?() != false,
                  strongSelf.fullImageShownGeneration != requestGeneration, !strongSelf.isFailed, let tinyImage else { return }
            strongSelf.photoImageView.image = tinyImage
            strongSelf.updateAccessibility()
        }
        fullImageRequest = BearyImageLoader.shared.load(url: url, downsampleToWidth: downsampleWidth) { [weak self] imageValue in
            guard let strongSelf = self, strongSelf.loadingKey == imageKey, requestGeneration == strongSelf.loadGeneration,
                  strongSelf.configuredPhotoID == photoID, strongSelf.sourceIsCurrent?() != false else { return }
            if let imageValue {
                strongSelf.fullImageShownGeneration = requestGeneration
                strongSelf.isFailed = false
                strongSelf.failedLabel.isHidden = true
                let slowLoad = Date().timeIntervalSince(startedAt) >= 0.15
                if slowLoad && strongSelf.photoImageView.alpha == 1 && BearyMotion.animated(true) {
                    strongSelf.photoImageView.image = imageValue
                    strongSelf.photoImageView.alpha = 0
                    strongSelf.photoImageView.transform = CGAffineTransform(scaleX: 1.04, y: 1.04)
                    UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: {
                        strongSelf.photoImageView.alpha = 1
                        strongSelf.photoImageView.transform = .identity
                    })
                } else {
                    strongSelf.photoImageView.transform = .identity
                    strongSelf.photoImageView.alpha = 1
                    strongSelf.photoImageView.image = imageValue
                }
            } else {
                // 加载失败：保留原格尺寸（只换格内占位，不改布局），显失败占位。
                strongSelf.isFailed = true
                strongSelf.photoImageView.image = nil
                strongSelf.failedLabel.isHidden = false
            }
            strongSelf.updateAccessibility()
        }
    }

    var hasRecoveredLocalPhotoWaiting: Bool {
        guard !recoveredPhotoRequestInFlight, let token = recoveredPhotoToken,
              let hash = BearyCloudKitSync.contentHashKey(forImageURL: token.url),
              hash == loadingKey, photoImageView.image == nil,
              BearyImageLoader.shared.isLocalPhotoRetryCurrent(token) else { return false }
        return BearyCloudKitSync.isRecoveredPhotoReady(key: hash)
    }

    func retryRecoveredLocalPhoto(key: String, ownerIsCurrent: @escaping () -> Bool,
                                  eligible: @escaping () -> Bool) {
        guard hasRecoveredLocalPhotoWaiting, let token = recoveredPhotoToken,
              key == loadingKey, ownerIsCurrent(), eligible(), sourceIsCurrent?() != false else { return }
        let generation = loadGeneration
        recoveredPhotoRequestInFlight = true
        let width = (bounds.width > 0 ? bounds.width : 120) * UIScreen.main.scale
        recoveredPhotoRequest = BearyImageLoader.shared.loadDetailed(url: token.url, downsampleToWidth: width) { [weak self] result in
            guard let self, self.loadGeneration == generation, self.loadingKey == key,
                  self.recoveredPhotoToken == token else { return }
            self.recoveredPhotoRequest = nil
            self.recoveredPhotoRequestInFlight = false
            let tokenCurrent = BearyImageLoader.shared.isLocalPhotoRetryCurrent(token)
            let ownerCurrent = ownerIsCurrent() && self.sourceIsCurrent?() != false
            switch BearyCloudKitSync.photoRetryDisposition(sameRequest: true, tokenCurrent: tokenCurrent,
                ownerCurrent: ownerCurrent, eligible: tokenCurrent && ownerCurrent && eligible()) {
            case .discard:
                self.recoveredPhotoToken = nil
                return
            case .deferUntilVisible: return
            case .deliver: break
            }
            if case .success(let image) = result {
                self.recoveredPhotoToken = nil
                self.photoImageView.bearyHideUnsyncedBlurPlaceholder()
                self.photoImageView.image = image
                self.isFailed = false
                self.failedLabel.isHidden = true
                self.updateAccessibility()
            } else if case .failure(.notSynced) = result {
                return // Retain the exact token until a later admitted sync.
            } else if case .failure(.cancelled) = result {
                return // Cancellation is not a failed image.
            } else {
                self.recoveredPhotoToken = nil
                self.photoImageView.bearyHideUnsyncedBlurPlaceholder()
                self.isFailed = true
                self.failedLabel.isHidden = false
                self.updateAccessibility()
            }
        }
    }

    /// 失败格点按重试：只重新加载本格同一 key，不进灯箱、不碰其他格。
    /// 重新配置即递增请求代次（见 configure），序号沿用本格序号。
    func retryLoading() {
        guard isFailed, let key = loadingKey else { return }
        configure(imageKey: key, index: photoIndex, total: photoTotal, photoID: configuredPhotoID, sourceIsCurrent: sourceIsCurrent)
    }
}

/// Day at the start of each run. VoiceOver gets an action on the existing photo element.
final class ReviewPrintCaption: UIButton {
    static var height: CGFloat { max(44, BearyDynamicType.secondaryFont().lineHeight + BearySpace.md) }
    var day = 0 { didSet { setNeedsDisplay() } }
    var open: (() -> Bool)? {
        willSet { if isTracking { cancelTracking(with: nil) } }
    }
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentMode = .redraw
        addTarget(self, action: #selector(readOriginal), for: .touchUpInside)
        bearyAddPressFeedback()
    }
    required init?(coder: NSCoder) { nil }
    @objc private func readOriginal() { _ = open?() }
    override func draw(_ rect: CGRect) {
        guard day > 0, let c = UIGraphicsGetCurrentContext() else { return }
        let height = min(bounds.height - BearySpace.sm, BearyDynamicType.secondaryFont().pointSize)
        BearyReviewInk.digits(String(day), center: CGPoint(x: bounds.midX, y: bounds.midY), height: height,
                              angle: day.isMultiple(of: 2) ? -3 : 2, color: BearyColors.gray, in: c)
    }
}
