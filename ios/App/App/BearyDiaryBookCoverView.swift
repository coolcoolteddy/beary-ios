import UIKit

// ===== 日记本筛选口径＋封面视图 =====
// 日记本列表页已删（负一屏直接进本内页/编辑页，整页零实例化）；
// 本文件只留仍在用的 BearyDiaryBookFilter 与 BearyDiaryBookCoverView。
// 封面只裁不新画：见 BearyDiaryBookCoverView。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

/// 本内日记的筛选口径：全部／未分类／某一本。
enum BearyDiaryBookFilter {
    case all
    case uncategorized
    case book(BearyDiaryBook)
}

/// 封面缩略图：景深 13 款在书格／列表里嵌真 ProfileCoverView 走陀螺仪
/// 视差（2026-12-13 Li 真机报选了景深封面没重力感应——此前只贴静态
/// 海报）；选择网格里只有选中格开视差，其余格贴海报防图集全幅解码爆内存。
/// 万圣节／春节两款走节日墙纸视图（视差开时动画同开）；默认档纯底色占位。
/// 本视图永不吃点按：它常作按钮／行子视图，普通 UIView 子视图会吞掉
/// 按钮 touchUpInside（新建日记本格点虚线框无反应同根因）。
final class BearyDiaryBookCoverView: UIView {

    private let imageView: UIImageView = {
        let viewValue = UIImageView()
        viewValue.translatesAutoresizingMaskIntoConstraints = false
        viewValue.contentMode = .scaleAspectFill
        viewValue.clipsToBounds = true
        return viewValue
    }()

    private var wallpaperPreview: UIView?
    private var depthPreview: ProfileCoverView?
    private var depthPreviewTheme: ProfileCoverTheme?

    /// 当前在显本的身份（本 id＋封面 key／文件名）：异步下载完成时核对，
    /// 复用错位（旧本的图贴到新本上）直接丢弃。
    private var coverIdentity: String?

    /// 宿主过渡期冻结景深/墙纸动效（抽屉揭露与关闭）：新建预览继承此态，
    /// 落位后宿主解除。默认不冻结，选择页/本内页照常。
    private(set) var isMotionSuspended = false
    /// 墙纸款本次 configure 是否要求动画：冻结解除只恢复要求动画的，
    /// 选择网格未选格的静态墙纸不被误开。
    private var wallpaperAnimationWanted = false

    func setMotionSuspended(_ suspended: Bool) {
        isMotionSuspended = suspended
        depthPreview?.isMotionSuspended = suspended
        if let wallpaperPreview = wallpaperPreview as? BearyFestivalWallpaperView {
            wallpaperPreview.isAnimationEnabled = wallpaperAnimationWanted && !suspended
        }
    }

    /// 上次 configure(book:) 的完整签名：同本同封面重复 configure 直接
    /// 返回，不拆掉已在播的景深预览重建（抽屉每次打开全量 reload、
    /// 同步完成 reload 都走这里，重建即海报淡入＋neutral 重捕异动）。
    private var lastBookSignature: String?

    /// 封面海报原图（只建对象不解码；52pt 级小图，解码量可忽略）。
    /// 有海报的 13 款走 <theme>-poster.png；默认／万圣节／春节无海报，返回 nil，
    /// 调用方按主题走纯底色占位或节日墙纸静态缩略图。
    static func posterImage(for theme: BearyProfileViewController.FestivalTheme) -> UIImage? {
        guard theme.coverTheme != nil else { return nil }
        guard let url = Bundle.main.url(forResource: theme.rawValue + "-poster", withExtension: "png") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = BearyColors.surface2
        clipsToBounds = true
        layer.cornerRadius = BearyCorners.single
        isUserInteractionEnabled = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// 只清本视图自己挂的动态预览，不动调用方加进来的子视图（如新建行的加号图）。
    private func clearDynamicPreview() {
        wallpaperPreview?.removeFromSuperview()
        wallpaperPreview = nil
        depthPreview?.removeFromSuperview()
        depthPreview = nil
        depthPreviewTheme = nil
    }

    private func pinToEdges(_ preview: UIView) {
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.isUserInteractionEnabled = false
        addSubview(preview)
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: topAnchor),
            preview.bottomAnchor.constraint(equalTo: bottomAnchor),
            preview.leadingAnchor.constraint(equalTo: leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    /// parallax 开时景深款嵌真 ProfileCoverView（共享陀螺仪驱动、减动效
    /// 自动静止、无陀螺仪降级静止），墙纸款开动画；关时只贴静态海报。
    func configure(theme: BearyProfileViewController.FestivalTheme, parallax: Bool = false) {
        lastBookSignature = nil
        if parallax, let coverTheme = theme.coverTheme {
            if depthPreviewTheme == coverTheme, depthPreview != nil { return }
            clearDynamicPreview()
            imageView.image = nil
            let preview = ProfileCoverView(theme: coverTheme)
            preview.isMotionSuspended = isMotionSuspended
            pinToEdges(preview)
            depthPreview = preview
            depthPreviewTheme = coverTheme
            return
        }
        clearDynamicPreview()
        wallpaperAnimationWanted = parallax
        imageView.image = nil
        if let poster = Self.posterImage(for: theme) {
            imageView.image = poster
            return
        }
        if let wallpaperTheme = theme.wallpaperTheme {
            // 节日墙纸款：与景深选择页缩略图同款；起不来时留纯底色占位，不拦点按。
            if let preview = try? BearyFestivalWallpaperView(theme: wallpaperTheme) {
                preview.isAnimationEnabled = parallax && !isMotionSuspended
                pinToEdges(preview)
                wallpaperPreview = preview
            }
        }
    }

    /// 自定义封面：图片优先、纯色其次、主题再次、默认纯底色占位；
    /// 图片文件读不到时退回纯色／主题，不拦点按。
    /// 本地无图但有远端 key 时按 key 下载（走日记图现成加载器），成功落盘
    /// 成本地封面文件再显示；失败留纯色／主题占位，不亮失败态。
    func configure(book: BearyDiaryBook, accountId: Int) {
        let signature = [String(accountId), book.id, book.coverTheme,
                         book.customCoverColorHex ?? "",
                         book.customCoverImageKey ?? "",
                         book.customCoverImageFileName ?? ""].joined(separator: "|")
        if signature == lastBookSignature { return }
        lastBookSignature = signature
        clearDynamicPreview()
        imageView.image = nil
        backgroundColor = BearyColors.surface2
        coverIdentity = book.id + "|" + (book.customCoverImageKey ?? book.customCoverImageFileName ?? "")
        if let fileName = book.customCoverImageFileName,
           let data = BearyDiaryBookStore.loadCoverImageData(accountId: accountId, fileName: fileName),
           let image = UIImage(data: data) {
            imageView.image = image
            return
        }
        if let key = book.customCoverImageKey, let url = BearyImageURLs.imageURL(key: key, thumb: false) {
            let identity = coverIdentity
            BearyImageLoader.shared.fetchRawData(url: url) { [weak self] data in
                // 回调在后台队列：这里只做解码与落盘，不碰视图（身份核对只在
                // 主线程做，不跨线程读 coverIdentity）。
                guard let data = data, let image = UIImage(data: data) else { return }
                // 落盘前再核一次：本的 key 若已变（远端合并且／本地又换图），
                // 这份旧图不再写盘；本已删也不写。
                let currentKey = BearyDiaryBookStore.loadBooks(accountId: accountId).first(where: { $0.id == book.id })?.customCoverImageKey
                guard currentKey == key else { return }
                guard let fileName = BearyDiaryBookStore.saveCoverImage(accountId: accountId, bookId: book.id, data: data) else { return }
                _ = BearyDiaryBookStore.setCoverImageFileName(accountId: accountId, bookId: book.id, fileName: fileName)
                DispatchQueue.main.async {
                    guard let self = self, self.coverIdentity == identity else { return }
                    self.clearDynamicPreview()
                    self.imageView.image = image
                }
            }
        }
        if let hex = book.customCoverColorHex, let color = Self.color(fromHex: hex) {
            backgroundColor = color
            return
        }
        configure(theme: BearyProfileViewController.FestivalTheme(rawValue: book.coverTheme) ?? .none, parallax: true)
        lastBookSignature = signature
    }

    /// 编辑页自定义图片格：直接贴待存图片（未落盘）。
    func configure(image: UIImage) {
        lastBookSignature = nil
        clearDynamicPreview()
        backgroundColor = BearyColors.surface2
        imageView.image = image
    }

    /// 编辑页自定义纯色格：整格纯色。
    func configure(color: UIColor) {
        lastBookSignature = nil
        clearDynamicPreview()
        imageView.image = nil
        backgroundColor = color
    }

    /// #RRGGBB → UIColor；格式不对返回 nil（调用方退回主题封面）。
    static func color(fromHex hex: String) -> UIColor? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        let red = CGFloat((value >> 16) & 0xFF) / 255
        let green = CGFloat((value >> 8) & 0xFF) / 255
        let blue = CGFloat(value & 0xFF) / 255
        return UIColor(red: red, green: green, blue: blue, alpha: 1)
    }

    /// UIColor → #RRGGBB（自定义纯色存模型用；取整到最近的整数通道）。
    static func hexString(from color: UIColor) -> String {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        if color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            return String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
        }
        guard let components = color.cgColor.components, components.count >= 2 else { return "#000000" }
        if components.count == 2 {
            let white = Int((components[0] * 255).rounded())
            return String(format: "#%02X%02X%02X", white, white, white)
        }
        let r = Int((components[0] * 255).rounded())
        let g = Int((components[1] * 255).rounded())
        let b = Int((components[2] * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}
