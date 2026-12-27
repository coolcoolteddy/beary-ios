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

    /// 按 magic bytes 认图片格式（与服务端 sniffImageFormat 同口径）：
    /// jpeg / png / webp / heic / heif / avif / gif / tiff / bmp / dng；认不出返 nil（调用方暂存重试，不回落压缩）。
    /// DNG 先认（TIFF magic ＋ IFD0 的 DNGVersion tag；只认 magic 会把
    /// TIFF/CR2/NEF/ARW 也放进来；BearyRAWImage.isDNG 只读文件头）。
    static func mimeType(of data: Data) -> String? {
        if BearyRAWImage.isDNG(data) { return "image/dng" }
        guard data.count >= 12 else { return nil }
        let bytes = [UInt8](data.prefix(12))
        if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF { return "image/jpeg" }
        if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 { return "image/png" }
        if bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 { return "image/gif" }
        if (bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00)
            || (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A) { return "image/tiff" }
        if bytes[0] == 0x42 && bytes[1] == 0x4D { return "image/bmp" }
        if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 { return "image/webp" }
        if bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
            let brand = String(bytes: bytes[8...11], encoding: .ascii) ?? ""
            if ["heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs", "heif"].contains(brand) { return "image/heic" }
            if ["mif1", "mif2"].contains(brand) { return "image/heif" }
            if ["avif"].contains(brand) { return "image/avif" }
        }
        return nil
    }

    /// 原图可接受的格式集（原画质定版扩围）：jpeg / png / webp /
    /// heic / heif / avif / gif / tiff / bmp ＋ dng（ProRAW）。
    /// TIFF 系 RAW（CR2/NEF/ARW 等）按 tiff 原样存、原样发，字节
    /// 不丢；认不出的格式仍原样存 .orig 暂存，发布时停单重试，
    /// 绝不回落压缩（见各发布组装处）。
    /// 编辑器与发布中心两处起传共用，改一处即同步）。
    static let originalUploadMimeTypes: Set<String> = ["image/jpeg", "image/png", "image/webp", "image/heic", "image/heif", "image/avif", "image/gif", "image/tiff", "image/bmp", "image/dng"]

    /// 原图像素尺寸（不解码像素，只读图片头；读不到返 nil）。
    /// DNG 也走这条——IFD0 的宽高可能是预览图的尺寸，主 RAW 在
    /// SubIFD，不要手解析 TIFF 取尺寸（见 BearyRAWImage）。
    /// 回的是显示方向尺寸：竖拍原图像素横置、orientation 5-8 须
    /// 换位，与 UIImage.size／导入 originalPhoto 同口径——imgDims
    /// 存显示宽高比，首帧定宽才不会把竖图按横图定宽。
    static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return pixelSize(from: source)
    }

    /// 本机媒体文件像素尺寸（只读文件头、不整文件进内存）：
    /// 入库补 dims 时量已落盘的哈希媒体用，口径同 pixelSize(of:)。
    static func pixelSize(ofFileAt url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return pixelSize(from: source)
    }

    private static func pixelSize(from source: CGImageSource) -> (width: Int, height: Int)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        guard let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation) ? (height, width) : (width, height)
    }

    /// 原图剥 GPS（只删定位，保留其他元数据；无 GPS 原样返回；剥失败返 nil）。
    /// 口径同 #1426 实况视频（只删位置项、失败绝不发带 GPS 的原始字节）：
    /// 注意：旧实现用 AddImageFromSource 拷源数据、不重编码像素，但它会把源图
    /// 元数据原样合并进来，只删 key 删不掉 GPS（测试实证：剥完 GPS 字典原样还在）；
    /// 新实现改走先解码再 AddImage，只删 GPS 字典，其余元数据原样保留，增益图显式加回去。
    /// 代价是像素重编码（仅有 GPS 的图走这条路，无 GPS 原样返回），质量取 1.0。
    /// HEIC 剥不了 GPS 时返 nil——调用方回落压缩，绝不发带定位的原图。
    /// DNG 不走这条（先解码再重编码会丢 RAW）：走 BearyRAWImage 的
    /// TIFF 层剥（指针条目＋GPS IFD＋外部数据清零，其余字节一字不动）。
    static func strippedGPSData(_ data: Data) -> Data? {
        if BearyRAWImage.isDNG(data) { return BearyRAWImage.strippedGPSData(data) }
        // 实现见 BearyHDRGainMap.stripGPS：旧实现在这里既丢增益图
        // （AddImageFromSource 默认不带它），又没真删掉 GPS；
        // 新实现解码再写盘、增益图显式加回去，其余口径（只删 GPS、无 GPS 原样返回、
        // 剥失败返 nil）一字不动。
        return BearyHDRGainMap.stripGPS(data)
    }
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


// MARK: - 自定义下拉刷新接线共享件
//
// 四页 begin／endCustomPullRefresh（Feed／Notifications／Profile／Timeline）的
// 同形骨架抽到一处：旗、开始时间、进场／收回动画、8pt 下拉位判定、指示器转圈。
// 各页自己的东西不进来，由调用方按调用传入：
//   - 基线算法（Feed feedPullBaselineTop／Profile profilePullBaselineTop／
//     Timeline 安全区顶＋60／Notifications 0）与底 inset（只 Timeline 有 90）
//   - 刷新调用（refreshAllInternal／loadFirstPage／loadProfile＋loadTab／reloadTimeline）
//   - 5 秒节流的有无（Feed／Timeline 有，Notifications／Profile 无）
//   - 收尾动作（Profile 的 resetCoverStretch／resumeCoverGyroAfterRefreshIfSettled）
// 手感数值一律不动：指示高 116、阻尼 0.48、拉入 84、下拉位容差 8pt、
// 进场／收回走 BearyMotion.screen（Profile 走 BearyMotion.normal）。
// 消息页不在内：下拉头在 Notifications／DMConversations 子页里。
@MainActor
final class CustomPullRefreshController {

    /// 收回时刷新旗的释放口径——四页原来就不一致，各留自己的：
    ///   - releaseImmediately（Profile）：end 一进就清旗，end 旗只做同步重入守卫；
    ///   - holdThroughRetract（Feed／Timeline／Notifications）：收回动画全程仍持刷新旗，
    ///     Feed 原为 releaseImmediately，主线后改为全程持旗（与 Timeline／Notifications 同款），故随之改档。
    ///     跟随侧不中途重写 pullView.frame，动画播完才清旗。
    enum EndBehavior {
        case releaseImmediately
        case holdThroughRetract
    }

    /// 基线：下拉头的复位内边距。top 为顶基线；bottom 只 Timeline 有
    /// （90＋安全区底），其余页不碰底 inset，传 nil。
    struct Baseline {
        var top: CGFloat
        var bottom: CGFloat?

        init(top: CGFloat, bottom: CGFloat? = nil) {
            self.top = top
            self.bottom = bottom
        }
    }

    /// 进场／收回动画档：screen 0.38s easeOut＋beginFromCurrentState
    /// （Feed／Timeline／Notifications），normal 0.26s 默认曲线（Profile）。
    struct Animation {
        var duration: TimeInterval
        var options: UIView.AnimationOptions

        static let screen = Animation(duration: BearyMotion.screen, options: [.curveEaseOut, .beginFromCurrentState])
        static let normal = Animation(duration: BearyMotion.normal, options: [])
    }

    /// 下拉头拉入高度（指示固定 84 高）与平时藏起高度（固定 116 高）。
    private static let pullInHeight: CGFloat = 84
    private static let hiddenHeight: CGFloat = 116
    /// 仍在下拉位的容差：offset 在 -(基线＋84) 上方 8pt 内算仍在下拉位。
    private static let pullPositionTolerance: CGFloat = 8

    private let endBehavior: EndBehavior
    /// 进行中标志：各页原 isCustomPullRefreshing，调用方以计算属性转发。
    private(set) var isRefreshing = false
    /// 本次下拉开始时间：四页原 customPullStartTime，只写不读，留作诊断。
    private(set) var startTime: Date?
    /// 收回在途旗：各页原 customPullEndScheduled／customPullEndInFlight。
    private var endInFlight = false

    init(endBehavior: EndBehavior) {
        self.endBehavior = endBehavior
    }

    /// 进入：旗＋开始时间＋转圈 → 掐断惯性（可选）→ 拉入动画 → onBegin（节流判断与刷新调用）。
    /// 调用方先做自己的额外守卫（如 Timeline 的 timelineState、Notifications 的 isLoadingFirstPage）。
    /// 已在刷新中时直接返回 false，不重复拉入、不重复发刷新。
    @discardableResult
    func begin(scrollView: UIScrollView, pullView: UIView, icon: BearyRefreshIconView,
               baseline: Baseline, killInertia: Bool, animation: Animation,
               onBegin: () -> Void) -> Bool {
        guard !isRefreshing else { return false }
        isRefreshing = true
        startTime = Date()
        icon.startSpinning()
        if killInertia {
            // 回程一次到位：先掐断松手后的表减速/回弹（位置不动、仅停掉动量）。
            // 否则表自带物理动画会与下面 easing 动画双路驱动 contentOffset：
            // 先随惯性多下一截、再被拉回 84 位，即“先下降一点再回去”；
            // 旧 0.32s 默认 easeInOut 零初速起手、与手指甩速脱节，手感发轻。
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        }
        let pullIn = {
            scrollView.contentInset.top = baseline.top + Self.pullInHeight
            if let bottom = baseline.bottom {
                scrollView.contentInset.bottom = bottom
            }
            scrollView.scrollIndicatorInsets.top = baseline.top + Self.pullInHeight
            if let bottom = baseline.bottom {
                scrollView.scrollIndicatorInsets.bottom = bottom
            }
            scrollView.contentOffset = CGPoint(x: 0, y: -(baseline.top + Self.pullInHeight))
            pullView.frame = CGRect(x: 0, y: -Self.pullInHeight, width: scrollView.bounds.width, height: Self.pullInHeight)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullIn()
        } else {
            UIView.animate(withDuration: animation.duration, delay: 0, options: animation.options, animations: pullIn)
        }
        onBegin()
        return true
    }

    /// 结束：只收指示器——若刷新在途用户已滑到深处（或仍按住拖动），
    /// 不再把 contentOffset 拽回 -基线顶部，只复位内边距、藏指示头，留在原位置；
    /// 仍停在下拉位的才按旧口径回到 -基线（指示区须收掉）。
    /// 下拉位 = -(基线＋84)；8pt 容差内算仍在下拉位。
    /// 未在刷新或收回已在途时直接返回。onEndCompleted 在停圈后跑（Profile 的封面复位）。
    func end(scrollView: UIScrollView, pullView: UIView, icon: BearyRefreshIconView,
             baseline: Baseline, animation: Animation,
             onEndCompleted: (() -> Void)? = nil) {
        guard isRefreshing, !endInFlight else { return }
        switch endBehavior {
        case .releaseImmediately:
            endInFlight = true
            isRefreshing = false
            endInFlight = false
        case .holdThroughRetract:
            endInFlight = true
        }
        // 下拉位 = -(基线＋84)（见 begin）；8pt 容差内算仍在下拉位。
        let stillAtPullPosition = !scrollView.isDragging
            && scrollView.contentOffset.y <= -(baseline.top + Self.pullInHeight) + Self.pullPositionTolerance
        // 动量截断（进入侧同款）：只在仍停在下拉位时——此时收回动画要接管
        // offset；松手后的表减速若还在跑，会与收回 easing 双路驱动
        // contentOffset，图标先往下掉一下再上去；先掐断再播动画。
        // 用户已滑走时 offset 不参与收回动画，不碰他的滚动。
        if stillAtPullPosition {
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        }
        let pullOut = {
            scrollView.contentInset.top = baseline.top
            if let bottom = baseline.bottom {
                scrollView.contentInset.bottom = bottom
            }
            scrollView.scrollIndicatorInsets.top = baseline.top
            if let bottom = baseline.bottom {
                scrollView.scrollIndicatorInsets.bottom = bottom
            }
            if stillAtPullPosition {
                scrollView.contentOffset = CGPoint(x: 0, y: -baseline.top)
            }
            pullView.frame = CGRect(x: 0, y: -Self.hiddenHeight, width: scrollView.bounds.width, height: Self.hiddenHeight)
        }
        switch endBehavior {
        case .releaseImmediately:
            if UIAccessibility.isReduceMotionEnabled {
                pullOut()
                icon.stopSpinning()
                onEndCompleted?()
            } else {
                UIView.animate(withDuration: animation.duration, delay: 0, options: animation.options, animations: pullOut, completion: { _ in
                    icon.stopSpinning()
                    onEndCompleted?()
                })
            }
        case .holdThroughRetract:
            if UIAccessibility.isReduceMotionEnabled {
                pullOut()
                isRefreshing = false
                endInFlight = false
                icon.stopSpinning()
                onEndCompleted?()
            } else {
                UIView.animate(withDuration: animation.duration, delay: 0, options: animation.options, animations: pullOut, completion: { _ in
                    self.isRefreshing = false
                    self.endInFlight = false
                    icon.stopSpinning()
                    onEndCompleted?()
                })
            }
        }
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
