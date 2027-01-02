import UIKit

// R2 inner page: one transparent native tile, shared by the swatches,
// the paper cards and the reader. No row-sized bitmap or animation timer.
@MainActor
final class BearyBookPaperView: UIView {
    private static var colors: [String: UIColor] = [:]
    private let marginRule = UIView()
    private var style: BearyBookPaperStyle = .none
    private var lineHeight: CGFloat = 30
    private var firstBaseline: CGFloat = 0
    private var miniature = false
    private var lastKey = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        marginRule.isUserInteractionEnabled = false
        addSubview(marginRule)
        isHidden = true
    }

    required init?(coder: NSCoder) { return nil }

    func apply(style: BearyBookPaperStyle, lineHeight: CGFloat, firstBaseline: CGFloat, miniature: Bool) {
        self.style = style
        self.lineHeight = lineHeight.isFinite ? max(8, lineHeight) : 30
        self.firstBaseline = firstBaseline.isFinite ? firstBaseline : 0
        self.miniature = miniature
        updateTile()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) { updateTile() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let frame = CGRect(x: miniature ? 10 : 16, y: 0, width: 1, height: bounds.height)
        if marginRule.frame != frame { marginRule.frame = frame }
    }

    private func updateTile() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let lined = style == .lines || style == .letter
        let pitch: CGFloat = miniature ? 15 : (lineHeight * 2).rounded() / 2
        let phase = lined ? ((firstBaseline.truncatingRemainder(dividingBy: pitch) + pitch).truncatingRemainder(dividingBy: pitch) * 2).rounded() / 2 : 0
        let key = "\(style.rawValue):\(dark):\(miniature):\(lined ? pitch : 0):\(phase)"
        guard key != lastKey else { return }
        lastKey = key
        isHidden = style == .none
        marginRule.isHidden = style != .letter
        marginRule.backgroundColor = UIColor(red: 208/255, green: 93/255, blue: 69/255, alpha: 0.42)
        setNeedsLayout()
        guard style != .none else { backgroundColor = .clear; return }
        if let color = Self.colors[key] { backgroundColor = color; return }
        let ink = dark ? UIColor(red: 238/255, green: 228/255, blue: 206/255, alpha: 1)
                       : UIColor(red: 105/255, green: 94/255, blue: 80/255, alpha: 1)
        let blue = dark ? UIColor(red: 173/255, green: 201/255, blue: 224/255, alpha: 1)
                        : UIColor(red: 84/255, green: 127/255, blue: 152/255, alpha: 1)
        let alpha: CGFloat = miniature ? 0.49 : 0.285
        let size: CGSize
        switch style {
        case .dots, .grid: size = CGSize(width: 15, height: 15)
        case .lines, .letter: size = CGSize(width: 36, height: pitch)
        case .cross: size = CGSize(width: 20, height: 20)
        case .cotton: size = CGSize(width: 120, height: 120)
        case .ripple: size = CGSize(width: 32, height: 30)
        case .none: return
        }
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            func stroke(_ color: UIColor, _ width: CGFloat = 0.85, _ draw: (UIBezierPath) -> Void) {
                color.setStroke()
                let path = UIBezierPath()
                path.lineWidth = width
                path.lineCapStyle = .round
                draw(path)
                path.stroke()
            }
            switch style {
            case .dots:
                ink.withAlphaComponent(alpha).setFill()
                UIBezierPath(ovalIn: CGRect(x: 6.7, y: 6.7, width: 1.6, height: 1.6)).fill()
            case .lines, .letter:
                stroke(blue.withAlphaComponent(alpha)) {
                    let y = phase >= pitch ? 0.5 : max(0.5, phase)
                    $0.move(to: CGPoint(x: 0, y: y))
                    $0.addLine(to: CGPoint(x: 36, y: y))
                }
            case .grid:
                stroke(blue.withAlphaComponent(alpha * 0.74)) {
                    $0.move(to: CGPoint(x: 0, y: 0.5)); $0.addLine(to: CGPoint(x: 15, y: 0.5))
                    $0.move(to: CGPoint(x: 0.5, y: 0)); $0.addLine(to: CGPoint(x: 0.5, y: 15))
                }
            case .cross:
                stroke(ink.withAlphaComponent(alpha)) {
                    $0.move(to: CGPoint(x: 8, y: 10)); $0.addLine(to: CGPoint(x: 12, y: 10))
                    $0.move(to: CGPoint(x: 10, y: 8)); $0.addLine(to: CGPoint(x: 10, y: 12))
                }
            case .cotton:
                // Stable seed matches the approved paper, not new noise on each draw.
                var seed: UInt32 = 58721
                func next() -> CGFloat {
                    seed = seed &* 1664525 &+ 1013904223
                    return CGFloat(Double(seed) / 4294967296)
                }
                let pigments = [ink, UIColor(red: 191/255, green: 139/255, blue: 92/255, alpha: 1),
                                UIColor(red: 131/255, green: 161/255, blue: 140/255, alpha: 1)]
                for j in 0..<193 {
                    let x = 2 + next() * 114, y = 2 + next() * 115, angle = next() * 6.28
                    let r = next(), length = r * r * r * 5 + 0.4
                    stroke(pigments[j % 3].withAlphaComponent(alpha), 0.6) {
                        $0.move(to: CGPoint(x: x, y: y))
                        $0.addQuadCurve(to: CGPoint(x: x + cos(angle) * length, y: y + sin(angle) * length),
                                        controlPoint: CGPoint(x: x + 1, y: y - 0.5))
                    }
                }
            case .ripple:
                stroke(blue.withAlphaComponent(alpha * 0.64)) {
                    $0.move(to: CGPoint(x: 0, y: 8))
                    $0.addQuadCurve(to: CGPoint(x: 16, y: 8), controlPoint: CGPoint(x: 8, y: 4))
                    $0.addQuadCurve(to: CGPoint(x: 32, y: 8), controlPoint: CGPoint(x: 24, y: 12))
                    $0.move(to: CGPoint(x: 0, y: 23))
                    $0.addQuadCurve(to: CGPoint(x: 16, y: 23), controlPoint: CGPoint(x: 8, y: 27))
                    $0.addQuadCurve(to: CGPoint(x: 32, y: 23), controlPoint: CGPoint(x: 24, y: 19))
                }
            case .none: break
            }
        }
        let color = UIColor(patternImage: image)
        if Self.colors.count >= 64 { Self.colors.removeAll(keepingCapacity: true) }
        Self.colors[key] = color
        backgroundColor = color
    }
}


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

/// Drawer/tag scope, not an assigned notebook identity: the virtual
/// uncategorized bucket never creates a book or rewrites the assignment map.
enum BearyDiaryBookScope: Equatable {
    case all
    case uncategorized
    case book(String)

    var cacheKey: String {
        switch self {
        case .all: return "all"
        case .uncategorized: return "uncategorized"
        case .book(let id): return "book:" + id
        }
    }

    func contains(entryId: String?, assignments: [String: String]) -> Bool {
        let assigned = entryId.flatMap { assignments[$0] }
        switch self {
        case .all: return true
        case .uncategorized: return assigned == nil
        case .book(let id): return assigned == id
        }
    }
}

// The approved Book-Paper palette is shared by the actual cover and its
// editor. Legacy depth artwork is projected to a stable colour without
// rewriting the catalogue or its sync history.
enum BearyBookCoverPalette {
    static let solidHexes = [
        "#F3E7D7", "#F2B562", "#E8862E", "#C75B39",
        "#9E2B25", "#6B7F4E", "#2F4632", "#2A9D8F",
        "#4A7FA5", "#23405E", "#6E5A7E", "#B56576",
        "#E5989B", "#F4C6A5", "#A8C3BC",
    ]

    static func normalizedSolidHex(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var value = raw.trimmed.uppercased()
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, UInt64(value,radix:16) != nil else { return nil }
        return "#"+value
    }

    static func stableSolidHex(bookID: String) -> String {
        // FNV-1a over the original stable ID: independent of app launch,
        // device, language, theme or Swift's randomized Hasher seed.
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in bookID.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return solidHexes[Int(hash % UInt64(solidHexes.count))]
    }
}

// Display-only. Never persist a translation or infer a default from its colour,
// position, or name alone. Custom notebooks may legitimately share these names.
extension BearyDiaryBook {
    // Only real ProfileCoverTheme depth scenes participate. Halloween and
    // Spring are distinct wallpaper effects; the default is not depth art.
    var bearyLegacyDepthSolidHex: String? {
        guard let theme = BearyProfileViewController.FestivalTheme(rawValue:coverTheme),
              theme.coverTheme != nil else { return nil }
        return BearyBookCoverPalette.stableSolidHex(bookID:id)
    }

    /// Call only after a real custom image is unavailable. A valid explicit
    /// user colour always wins; the projected fallback never changes data.
    var bearyDisplaySolidHex: String? {
        BearyBookCoverPalette.normalizedSolidHex(customCoverColorHex) ?? bearyLegacyDepthSolidHex
    }

    private var seededCoverKey: String? {
        switch id {
        case BearyDiaryBookStore.defaultLifeBookId: return "books.default.life"
        case BearyDiaryBookStore.defaultWorkBookId: return "books.default.work"
        default: return nil
        }
    }

    var bearyCoverDisplayName: String {
        guard let key = seededCoverKey else { return name }
        let selection = BearyLanguageResolver.currentSelection
        let catalogs = BearyLanguageResolver.mainCatalogs
        let title = catalogs.localizedString(forKey: key, table: nil, selection: selection)
        if name == title || title == key { return name }
        let other = BearyLanguageResolver.Selection(
            languageIdentifier: selection.isChinese ? "en" : "zh-Hans",
            regionIdentifier: selection.regionIdentifier)
        let original = catalogs.localizedString(forKey: key, table: nil, selection: other)
        return original != key && name == original ? title : name
    }

    var bearyCoverDisplayFontID: String? {
        if let coverFont { return coverFont }
        guard seededCoverKey != nil, customCoverImageFileName == nil,
              customCoverImageKey == nil,
              coverTheme == "none" || customCoverColorHex != nil || bearyLegacyDepthSolidHex != nil else { return nil }
        return BearyLanguageResolver.isChinese ? "songti" : "new_york"
    }
}

/// 封面字体目录（2026-12-09 Li 定 25 款全留，预览 book-cover-font
/// preview-v5）：中文 10＋英文 15，全是 iOS 自带字体，不打包字体文件。
/// id 存进 BearyDiaryBook.coverFont；family 为 iOS 字体族名，nil = 系统
/// 字体（中文「系统」与英文「系统 SF」同为系统字体、两个入口都留，
/// id 分开存）；New York 走系统衬线设计。族名在本机不存在时（系统
/// 版本差异）回落系统字体，不崩、不空白。
struct BearyBookCoverFont {
    let id: String
    let nameKey: String
    let family: String?
    let isSerifDesign: Bool
    /// 个别花体升部／行高异常大（Zapfino 等），同字号下视觉过大或被
    /// 封面裁掉，按比例收一档；其余为 1。
    let sizeScale: CGFloat

    init(id: String, nameKey: String, family: String? = nil, isSerifDesign: Bool = false, sizeScale: CGFloat = 1) {
        self.id = id
        self.nameKey = nameKey
        self.family = family
        self.isSerifDesign = isSerifDesign
        self.sizeScale = sizeScale
    }

    var displayName: String {
        return NSLocalizedString(nameKey, comment: "")
    }

    static let chinese: [BearyBookCoverFont] = [
        BearyBookCoverFont(id: "system", nameKey: "books.cover_font.system"),
        BearyBookCoverFont(id: "songti", nameKey: "books.cover_font.songti", family: "Songti SC"),
        BearyBookCoverFont(id: "kaiti", nameKey: "books.cover_font.kaiti", family: "Kaiti SC"),
        BearyBookCoverFont(id: "yuanti", nameKey: "books.cover_font.yuanti", family: "Yuanti SC"),
        BearyBookCoverFont(id: "xingkai", nameKey: "books.cover_font.xingkai", family: "Xingkai SC", sizeScale: 0.95),
        BearyBookCoverFont(id: "fangsong", nameKey: "books.cover_font.fangsong", family: "STFangsong"),
        BearyBookCoverFont(id: "libian", nameKey: "books.cover_font.libian", family: "Libian SC"),
        BearyBookCoverFont(id: "wawati", nameKey: "books.cover_font.wawati", family: "Wawati SC"),
        BearyBookCoverFont(id: "yuppy", nameKey: "books.cover_font.yuppy", family: "Yuppy SC"),
        BearyBookCoverFont(id: "weibei", nameKey: "books.cover_font.weibei", family: "Weibei SC"),
    ]

    static let english: [BearyBookCoverFont] = [
        BearyBookCoverFont(id: "sf", nameKey: "books.cover_font.sf"),
        BearyBookCoverFont(id: "new_york", nameKey: "books.cover_font.new_york", isSerifDesign: true),
        BearyBookCoverFont(id: "georgia", nameKey: "books.cover_font.georgia", family: "Georgia"),
        BearyBookCoverFont(id: "snell", nameKey: "books.cover_font.snell", family: "Snell Roundhand", sizeScale: 0.9),
        BearyBookCoverFont(id: "typewriter", nameKey: "books.cover_font.typewriter", family: "American Typewriter"),
        BearyBookCoverFont(id: "chancery", nameKey: "books.cover_font.chancery", family: "Apple Chancery", sizeScale: 0.85),
        BearyBookCoverFont(id: "zapfino", nameKey: "books.cover_font.zapfino", family: "Zapfino", sizeScale: 0.7),
        BearyBookCoverFont(id: "savoye", nameKey: "books.cover_font.savoye", family: "Savoye LET", sizeScale: 0.9),
        BearyBookCoverFont(id: "signpainter", nameKey: "books.cover_font.signpainter", family: "SignPainter"),
        BearyBookCoverFont(id: "athelas", nameKey: "books.cover_font.athelas", family: "Athelas"),
        BearyBookCoverFont(id: "seravek", nameKey: "books.cover_font.seravek", family: "Seravek"),
        BearyBookCoverFont(id: "avenir", nameKey: "books.cover_font.avenir", family: "Avenir Next"),
        BearyBookCoverFont(id: "chalkboard", nameKey: "books.cover_font.chalkboard", family: "Chalkboard SE"),
        BearyBookCoverFont(id: "chalkduster", nameKey: "books.cover_font.chalkduster", family: "Chalkduster"),
        BearyBookCoverFont(id: "bradley", nameKey: "books.cover_font.bradley", family: "Bradley Hand", sizeScale: 0.95),
    ]

    static let all: [BearyBookCoverFont] = chinese + english

    static func font(id: String?) -> BearyBookCoverFont? {
        guard let id = id else { return nil }
        return all.first(where: { $0.id == id })
    }

    /// 本机可用字体族（查一次缓存）：族名对不上时回落系统字体，
    /// 不让 UIFontDescriptor 静默给一款不知名的默认字体冒充。
    private static let availableFamilies: Set<String> = Set(UIFont.familyNames)

    func uiFont(size: CGFloat) -> UIFont {
        let scaledSize = size * sizeScale
        let font: UIFont
        if isSerifDesign {
            let base = UIFont.systemFont(ofSize: scaledSize, weight: .semibold)
            if let descriptor = base.fontDescriptor.withDesign(.serif) {
                font = UIFont(descriptor: descriptor, size: scaledSize)
            } else {
                font = base
            }
        } else if let family = family, Self.availableFamilies.contains(family) {
            let descriptor = UIFontDescriptor(fontAttributes: [.family: family])
            font = UIFont(descriptor: descriptor, size: scaledSize)
        } else {
            font = UIFont.systemFont(ofSize: scaledSize, weight: .semibold)
        }
        // 全仓等宽数字：自选装饰字体不支持该特性时系统忽略，不改原貌。
        return BearyDynamicType.tabular(font)
    }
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

    /// 印在封面上的本名（默认纯色本自动印字，其他本沿用已选字体；见 applyCoverName）。
    /// 永远压在图片／景深／墙纸预览之上；书脊由宿主另加在本视图上，
    /// 在本名之上也无妨（书脊贴左缘、本名居中带左垫）。
    private let coverNameLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.textAlignment = .center
        label.numberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.isHidden = true
        label.isAccessibilityElement = false
        return label
    }()

    /// 本名当前样式（底图种类决定字色／阴影），异步图下载完成时重刷。
    private var coverNameStyle: CoverNameStyle = .onDefault
    private var coverNameText: String?
    private var coverNameFontId: String?
    private var raisedTitle = false

    /// 本名压在哪种封面上：图片／景深主题（白字＋阴影）、自定义纯色
    /// （按明暗选黑白字）、默认纯底色（墨色）。
    enum CoverNameStyle {
        case onImageOrTheme
        case onSolid(UIColor)
        case onDefault
    }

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
        addSubview(coverNameLabel)
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            // 左垫 md 让开宿主书脊（7pt＋细线），右垫 sm；上下不贴边。
            coverNameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.md),
            coverNameLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.sm),
            coverNameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            coverNameLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: BearySpace.sm),
            coverNameLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -BearySpace.sm),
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
        insertSubview(preview, belowSubview: coverNameLabel)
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
        applyCoverName(name: nil, fontId: nil, style: .onDefault)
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
    /// 遗留 key 下载同样过路线门（二三轮 E）：非 Beary 云路线不向
    /// Beary 图片域名下载、显占位、不删 key；路线进签名，路线
    /// 变云后重新 configure 才重试，同路线不重复触发下载。
    func configure(book: BearyDiaryBook, accountId: Int) {
        let allowsRemoteCoverDownload = BearySyncRouter.allowsBearyServerSync(accountId: accountId)
        let title = book.bearyCoverDisplayName
        let fontID = book.bearyCoverDisplayFontID
        let signature = [String(accountId), book.id, title, book.coverTheme,
                         fontID ?? "",
                         book.customCoverColorHex ?? "",
                         book.bearyDisplaySolidHex ?? "",
                         book.customCoverImageKey ?? "",
                         book.customCoverImageFileName ?? "",
                         allowsRemoteCoverDownload ? "cloud" : "local"].joined(separator: "|")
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
            applyCoverName(name: title, fontId: fontID, style: .onImageOrTheme)
            return
        }
        if allowsRemoteCoverDownload,
           let key = book.customCoverImageKey, let url = BearyImageURLs.imageURL(key: key, thumb: false) {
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
                    // 占位（纯色／主题）换成真图：本名改白字＋阴影。
                    self.applyCoverName(name: self.coverNameText, fontId: self.coverNameFontId, style: .onImageOrTheme)
                }
            }
        }
        if let hex = book.bearyDisplaySolidHex, let color = Self.color(fromHex: hex) {
            backgroundColor = color
            applyCoverName(name: title, fontId: fontID, style: .onSolid(color), raisedTitle: true)
            return
        }
        let theme = BearyProfileViewController.FestivalTheme(rawValue: book.coverTheme) ?? .none
        configure(theme: theme, parallax: true)
        // configure(theme:) 会清本名，这里按本子重新印上。
        applyCoverName(name: title, fontId: fontID, style: theme == .none ? .onDefault : .onImageOrTheme, raisedTitle: theme == .none)
        lastBookSignature = signature
    }

    /// 编辑页自定义图片格：直接贴待存图片（未落盘）。
    func configure(image: UIImage) {
        lastBookSignature = nil
        clearDynamicPreview()
        backgroundColor = BearyColors.surface2
        imageView.image = image
        applyCoverName(name: nil, fontId: nil, style: .onDefault)
    }

    /// 编辑页自定义纯色格：整格纯色。
    func configure(color: UIColor) {
        lastBookSignature = nil
        clearDynamicPreview()
        imageView.image = nil
        backgroundColor = color
        applyCoverName(name: nil, fontId: nil, style: .onDefault)
    }

    /// 编辑页预览：选中格上按待选字体印当前本名（未选字体不印）。
    /// 调用方在 configure(theme/image/color) 之后调，样式由格子种类定。
    func setCoverNamePreview(name: String?, fontId: String?, style: CoverNameStyle, raisedTitle: Bool = false, placeholder: Bool = false) {
        applyCoverName(name: name, fontId: fontId, style: style, raisedTitle: raisedTitle)
        if placeholder { coverNameLabel.alpha = 0.38 }
    }

    /// 印本名：fontId 为 nil（从未选过字体）或名字为空即不印、封面
    /// 保持旧样子。字色／阴影按底图种类；字号在 layoutSubviews 按
    /// 封面宽与名字长短现算（小格可读、长名缩小、再长两行截断）。
    private func applyCoverName(name: String?, fontId: String?, style: CoverNameStyle, raisedTitle: Bool = false) {
        self.raisedTitle = raisedTitle
        coverNameLabel.alpha = 1
        coverNameText = name
        coverNameFontId = fontId
        coverNameStyle = style
        let trimmed = (name ?? "").trimmed
        guard fontId != nil, !trimmed.isEmpty else {
            coverNameLabel.isHidden = true
            coverNameLabel.text = nil
            return
        }
        coverNameLabel.text = trimmed
        coverNameLabel.isHidden = false
        switch style {
        case .onImageOrTheme:
            coverNameLabel.textColor = .white
            coverNameLabel.layer.shadowColor = UIColor.black.cgColor
            coverNameLabel.layer.shadowOpacity = 0.45
            coverNameLabel.layer.shadowRadius = 3
            coverNameLabel.layer.shadowOffset = CGSize(width: 0, height: 1)
        case .onSolid(let color):
            coverNameLabel.textColor = Self.isLightColor(color) ? .black : .white
            coverNameLabel.layer.shadowOpacity = 0
        case .onDefault:
            coverNameLabel.textColor = BearyColors.ink
            coverNameLabel.layer.shadowOpacity = 0
        }
        setNeedsLayout()
    }

    /// 纯色明暗：按 WCAG 相对亮度选对比更高的一边配字。黑白对比
    /// 交叉点相对亮度约 0.179，过线配黑字、未过配白字；旧感知亮度
    /// 0.65 阈值让中调预置色白字对比不到 4.5:1（UI133 N36）。
    static func isLightColor(_ color: UIColor) -> Bool {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return true }
        func linear(_ component: CGFloat) -> CGFloat {
            return component <= 0.03928 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        return luminance > 0.179
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !coverNameLabel.isHidden, let text = coverNameLabel.text, bounds.width > 0 else { return }
        let lift = min(bounds.height * 0.07, max(0, (bounds.height - coverNameLabel.bounds.height) / 2 - BearySpace.sm))
        coverNameLabel.transform = raisedTitle ? CGAffineTransform(translationX: 0, y: -lift) : .identity
        let coverFont = BearyBookCoverFont.font(id: coverNameFontId)
        // 基准字号随封面宽走（抽屉格 64pt 约 15pt、本内页 56pt 约
        // 13pt、编辑格约 19pt）；长名按单行宽比例缩小，下限 9pt，
        // 再放不下走两行换行＋尾部截断。
        var size = min(max(bounds.width * 0.23, 11), 30)
        let availableWidth = max(bounds.width - BearySpace.md - BearySpace.sm, 1)
        let measured = (text as NSString).size(withAttributes: [.font: coverFont?.uiFont(size: size) ?? BearyDynamicType.tabular(UIFont.systemFont(ofSize: size))]).width
        if measured > availableWidth {
            size = max(size * availableWidth / measured, 9)
        }
        let font = coverFont?.uiFont(size: size) ?? BearyDynamicType.tabular(UIFont.systemFont(ofSize: size))
        if coverNameLabel.font.pointSize != font.pointSize || coverNameLabel.font.fontName != font.fontName {
            coverNameLabel.font = font
        }
    }

    /// #RRGGBB → UIColor；格式不对返回 nil（调用方退回主题封面）。
    static func color(fromHex hex: String) -> UIColor? {
        var cleaned = hex.trimmed.uppercased()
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
