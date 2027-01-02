import UIKit
import ImageIO

// O-2 拆分：图片压缩／图标／下拉刷新（自 BearyNativeCommon.swift 纯搬移，零行为变化）


// MARK: - 图片压缩（与网页编辑器同口径：原图最长边 1600px、JPEG .85；缩略图最长边 480px）

enum BearyImagePrep {
    /// 最终像素尺寸：优先读 cgImage（权威），无 cgImage 时按 size × scale 换算。
    /// UIImage.size 是 pt，绝不能直接当像素用——那正是本处旧 bug 的根源。
    private static func pixelSize(of image: UIImage) -> (width: Int, height: Int) {
        if let cg = image.cgImage {
            // cgImage 是原始像素方向：竖拍图的 cgImage 常为横置，
            // 而 size / draw 是方向修正后的。左右向须换位，否则目标框
            // 宽高算反、draw 进去会拉伸变形。
            switch image.imageOrientation {
            case .left, .leftMirrored, .right, .rightMirrored:
                return (cg.height, cg.width)
            default:
                return (cg.width, cg.height)
            }
        }
        let s = image.scale > 0 ? image.scale : 1
        return (max(Int(round(image.size.width * s)), 1), max(Int(round(image.size.height * s)), 1))
    }

    /// 按像素缩放：maxSide 是像素长边。旧实现用 pt 算目标边、又不设
    /// format.scale（默认 = 屏 scale），3× 机上 1600pt 会画成 4800px、
    /// 480pt 缩略图画成 1440px；且输入图 scale ≠ 屏 scale 时还会反向失真
    ///（如 1600pt×3 的图旧实现直接原样返回 4800px）。
    /// 现一律按像素算目标边、取整到整像素、format.scale = 1 渲染，
    /// 返回图的 cgImage 像素即目标像素。resized 只作编码中间态，
    /// 调用方只取 data / w / h，不参与任何布局，故不改布局语义。
    static func resized(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let src = pixelSize(of: image)
        let longest = max(src.width, src.height)
        guard longest > 0, CGFloat(longest) > maxSide else { return image }
        let ratio = maxSide / CGFloat(longest)
        let target = CGSize(width: max(1, round(CGFloat(src.width) * ratio)),
                            height: max(1, round(CGFloat(src.height) * ratio)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        return renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
    }

    /// 正方形中心裁剪（像素口径）：边长取方向修正后的像素宽高之小者；
    /// scale = 1 渲染器按像素画，draw 按方向修正后的像素尺寸画，
    /// 取代调用方先 normalize 再按 pt 算裁剪框的旧路子。
    static func squareCropped(_ image: UIImage) -> UIImage? {
        let px = pixelSize(of: image)
        let side = min(px.width, px.height)
        guard side > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(x: CGFloat(-(px.width - side) / 2),
                                   y: CGFloat(-(px.height - side) / 2),
                                   width: CGFloat(px.width),
                                   height: CGFloat(px.height)))
        }
    }

    /// 返回 JPEG data 与最终像素宽高：宽高从最终图的 cgImage 像素读，
    /// 与 JPEG 实际像素一致（旧实现按 pt 换算，上报 1600×1200 时实际是 4800×3600）。
    /// 质量 0.92：仍是压缩图（长边仍压到 1600），但视觉上接近原图。
    static func jpegData(_ image: UIImage, maxSide: CGFloat = 1600, quality: CGFloat = 0.92) -> (data: Data, w: Int, h: Int)? {
        let img = resized(image, maxSide: maxSide)
        guard let data = img.jpegData(compressionQuality: quality) else { return nil }
        let px = pixelSize(of: img)
        return (data, px.width, px.height)
    }

    /// 缩略图：与 jpegData 共用 resized 像素路径，480 即 480px，
    /// 3× 机上不再生成 1440px。
    static func thumbData(_ image: UIImage, maxSide: CGFloat = 480) -> Data? {
        let img = resized(image, maxSide: maxSide)
        return img.jpegData(compressionQuality: 0.8)
    }

    /// Preserve the existing compressed JPEG and direct-source thumbnail
    /// bytes. Retained UI pixels are independently decoded from that JPEG,
    /// never a view/reference into the original image. A UI-only decode
    /// failure must not reject otherwise successful original preparation.
    static func preparePickerPreview(_ image: UIImage) -> (full: (data: Data, w: Int, h: Int), thumb: Data, preview: UIImage?)? {
        autoreleasepool {
            guard let full = jpegData(image, maxSide: 1600, quality: 0.92),
                  let thumb = thumbData(image, maxSide: 480) else { return nil }
            return (full, thumb, BearyPickerPreviewBudget.decodePreparedJPEG(full.data))
        }
    }

    static func dataURL(_ data: Data) -> String {
        return dataURL(data, mimeType: "image/jpeg")
    }

    /// mime 感知版：原图按实测格式发（HEIC 发 data:image/heic;base64,...），
    /// 压缩图仍走默认 image/jpeg。mimeType 由调用方用 mimeType(of:) 认出。
    static func dataURL(_ data: Data, mimeType: String) -> String {
        return "data:" + mimeType + ";base64," + data.base64EncodedString()
    }

    // Shared original-image validation is also used in the draft sync core target.
    static func mimeType(of data: Data) -> String? { BearyOriginalImageData.mimeType(of: data) }
    static let originalUploadMimeTypes = BearyOriginalImageData.originalUploadMimeTypes
    static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        BearyOriginalImageData.pixelSize(of: data)
    }
    static func pixelSize(ofFileAt url: URL) -> (width: Int, height: Int)? {
        BearyOriginalImageData.pixelSize(ofFileAt: url)
    }
    static func strippedGPSData(_ data: Data) -> Data? { BearyOriginalImageData.strippedGPSData(data) }

}


/// 网页版同款图标入口（一比一图标替换批）。
/// 资产为 Assets.xcassets 内 icon_<名>（网页 beary-* sprite 渲染的黑色描边 PNG，
/// 与 emote/crown 同款 @1x/@2x/@3x 三档）。必须走本函数取图：UIButton.setImage
/// 不缩放图片，原始 72px 图会按 72pt 显示；本函数按目标 pt 尺寸重绘，
/// 等价于旧 SF SymbolConfiguration(pointSize:) 的显示尺寸。
/// 一律 alwaysTemplate + 调用方 tintColor 着色（与旧 SF 行为一致）。
enum BearyIconImages {
    /// 审计-个人页设置：图标绘图结果缓存——旧口径每次调用都在主线程重绘
    /// （UIGraphicsImageRenderer），列表复用/重建时反复烧主线程；现按
    /// name#pointSize 缓存模板图（与卡片层既有 cache 同 key 口径）。
    /// 模板图颜色由使用方 tintColor 定，与深浅 trait 无关，缓存不跨 trait 失真。
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        // key 空间为图标名×尺寸档、本就有限；countLimit 只作后备上限，
        // 防将来尺寸档增多时无界增长（与卡片层 cache 同口径）。
        cache.countLimit = 300
        return cache
    }()

    static func image(named name: String, pointSize: CGFloat) -> UIImage? {
        let key = "\(name)#\(pointSize)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let base = UIImage(named: name) else { return nil }
        let size = CGSize(width: pointSize, height: pointSize)
        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let drawn = renderer.image { _ in base.draw(in: CGRect(origin: .zero, size: size)) }
        let templated = drawn.withRenderingMode(.alwaysTemplate)
        cache.setObject(templated, forKey: key)
        return templated
    }
}



/// 图标 image view 工厂（可复用扫查第九遍第 4 条）：小图标 UIImageView 的懒构造
/// 五件套——关 autoresizing＋配图＋tint＋scaleAspectFit。
/// 尺寸由各处约束定，不在构造内；配图各处自己传（无图时不传，之后再配）；
/// tint 默认灰（原写死值），非灰处传 tintColor；初始隐藏传 isHidden: true。
enum BearyIconImageView {
    static func make(image: UIImage? = nil, tintColor: UIColor = BearyColors.gray, isHidden: Bool = false) -> UIImageView {
        let v = UIImageView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.image = image
        v.tintColor = tintColor
        v.contentMode = .scaleAspectFit
        v.isHidden = isHidden
        return v
    }
}


/// 下拉刷新官方图标视图：icon_refresh 32pt（BearyIconImages 模板渲染＋灰 tint，
/// 深浅随 BearyColors.gray 自动切换，无需深色变体）。
/// 只走 transform／layer 旋转动画，不动布局、不改刷新阈值与手势语义：
/// 下拉跟随旋转 progress 0...1 → 0...2π，刷新中连续旋转，结束复位。
final class BearyRefreshIconView: UIImageView {

    /// 渲染点尺寸，默认 32（下拉刷新与各页转圈同款）；BearyStateView 内 20×20
    /// 显示框传 20，避免 32pt 图塞进 20 框再缩（126 审计 C-8）。
    /// spinDuration：审查批3-41 可传时长档（发布钮官方档 0.9s），
    /// 默认通用档 1.0s 与原写死值一致，既有调用节奏不变。
    private let spinDuration: TimeInterval

    init(pointSize: CGFloat = 32, spinDuration: TimeInterval = BearyIconMotion.spinDuration) {
        self.spinDuration = spinDuration
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        image = BearyIconImages.image(named: "icon_refresh", pointSize: pointSize)
        tintColor = BearyColors.gray
        contentMode = .scaleAspectFit
        isUserInteractionEnabled = false
        alpha = 0
        // 审计 15 项第 13 项：响应减动效设置变化，在转的动画要能停掉。
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        // 2026-11-05 转圈恢复：回前台时重加旋转动画（系统切后台会剥掉图层
        // 动画，spinning 仍为真时不补就会一直静态亮着）。
        NotificationCenter.default.addObserver(self, selector: #selector(foregroundResume), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(foregroundResume), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var spinning = false

    /// 下拉跟随：刷新中调用无效（连续旋转动画接管）。
    /// 审计 15 项第 13 项：减动效时不改旋转角，只保留显隐反馈。
    func setPullProgress(_ progress: CGFloat) {
        guard !spinning else { return }
        let p = min(1, max(0, progress))
        alpha = p
        transform = UIAccessibility.isReduceMotionEnabled ? .identity : CGAffineTransform(rotationAngle: p * 2 * .pi)
    }

    func startSpinning() {
        // 2026-11-05 转圈恢复：去掉“已在转就直接返回”的短路——动画丢了
        // （上屏前起转、切后台被剥）之后再调 startSpinning 也会被 guard 吞掉，
        // 图标永久静态。改成先清掉旧动画再重加（与 BearyIconMotion.startSpin
        // 同口径）；重复调 startSpinning 只会替换同 key 动画，不叠加。
        spinning = true
        isHidden = false
        alpha = 1
        transform = .identity
        layer.removeAnimation(forKey: "refresh-spin")
        // 审计 15 项第 13 项：减动效时只显静态图标，不加无限旋转
        //（与 BearyWebRingSpinnerView 的减动效处理同口径）。
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        addSpinAnimation()
    }

    /// 进窗口时若仍在转态，重加旋转动画：viewDidLoad 同步链路里起转时
    /// 视图还没进窗口，动画加不上且 spinning 已真，后续 startSpinning
    /// 也补不上；进窗口即补（灯箱页同款修法，全仓统一到类内部）。
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, spinning, !UIAccessibility.isReduceMotionEnabled else { return }
        layer.removeAnimation(forKey: "refresh-spin")
        addSpinAnimation()
    }

    /// 回前台时若仍在转态，重加旋转动画（与 didMoveToWindow 同理，
    /// 切后台/拉通知中心回来时系统会剥掉图层动画）。
    @objc private func foregroundResume() {
        guard spinning, !UIAccessibility.isReduceMotionEnabled else { return }
        layer.removeAnimation(forKey: "refresh-spin")
        addSpinAnimation()
    }

    /// 减动效开关变化：开→停掉在转的动画（静态图标仍可见）；
    /// 关→若仍在刷新中，恢复旋转动画。
    @objc private func reduceMotionChanged() {
        guard spinning else { return }
        if UIAccessibility.isReduceMotionEnabled {
            layer.removeAnimation(forKey: "refresh-spin")
            transform = .identity
            alpha = 1
        } else {
            addSpinAnimation()
        }
    }

    /// 与 BearyIconMotion.startSpin 同款本体：复用同一份旋转动画，
    /// 不再各写一份 CABasicAnimation。
    private func addSpinAnimation() {
        BearyIconMotion.startSpin(on: self, duration: spinDuration, key: "refresh-spin")
    }

    func stopSpinning() {
        spinning = false
        layer.removeAnimation(forKey: "refresh-spin")
        transform = .identity
        alpha = 0
    }
}




/// A reserved, non-interactive bookmark marker for entry rows. The image (not
/// its outer slot) disappears when unselected; adjacent text never reflows.
final class BearyBookmarkMarkerView: UIView {
    private static let size: CGFloat = 13
    private let icon = BearyIconImageView.make(
        image: BearyFeedIconCache.image(named: "icon_bookmark_fill", pointSize: BearyBookmarkMarkerView.size),
        tintColor: BearyColors.bookmarkGold, isHidden: true)
    private var entryId: String?
    private var owner: BearyBookmarkProjection.Owner?
    private(set) var marked = false

    override init(frame: CGRect) {
        super.init(frame: CGRect(origin: frame.origin, size: CGSize(width: Self.size, height: Self.size)))
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        icon.isAccessibilityElement = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.size),
            heightAnchor.constraint(equalToConstant: Self.size),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor),
            icon.trailingAnchor.constraint(equalTo: trailingAnchor),
            icon.topAnchor.constraint(equalTo: topAnchor),
            icon.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    func bind(entryId: String?, projection: BearyBookmarkProjection) {
        self.entryId = entryId
        owner = projection.owner
        refresh(projection)
    }

    func refresh(_ projection: BearyBookmarkProjection) {
        setMarked(owner == projection.owner && projection.contains(entryId))
    }

    func clearBinding() {
        entryId = nil
        owner = nil
        setMarked(false)
    }

    func setMarked(_ marked: Bool) {
        self.marked = marked
        icon.isHidden = !marked
        isAccessibilityElement = marked
        accessibilityLabel = marked ? NSLocalizedString("timeline.foot.bookmarked", comment: "") : nil
    }

    /// Rows that already expose one accessible button use its value, rather
    /// than an extra focus stop for a non-interactive image.
    func updateAccessibilityValue(on row: UIView) {
        isAccessibilityElement = false
        row.accessibilityValue = marked ? accessibilityLabel : nil
    }
}
