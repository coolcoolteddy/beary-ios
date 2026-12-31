import CryptoKit
import UIKit
import ImageIO

// Static artwork lives in data sets so selection stores the original PNG on every
// display scale. The profile store's content hash identifies it without decoding
// every bundled portrait or loading a personal photo on Today.
enum BearyCrayonPortraits {
    static let pack = "BearyCrayon"
    private static let portraits: [(name: String, hash: String, key: String)] = [
        ("winkfold-crayon-01", "7266342cfe1d601c62d8ea7c215fd6a7a1d14e8ad0f8246c25bd5e2541ec024e", "avatar.crayon.01"),
        ("winkfold-crayon-02", "4d342c995579a8787d775245828002c02fca0e3066c51c5175ac3e025f0c5990", "avatar.crayon.02"),
        ("winkfold-crayon-03", "5913d620aad8ee2d330c32f255e46c096a36b5398a90e642d2402ad54e21b086", "avatar.crayon.03"),
        ("winkfold-crayon-04", "1c5bbbb7441e715eaa2f389927e2574384a5db7c6c3664cf4360ca5db915e19c", "avatar.crayon.04"),
        ("winkfold-crayon-05", "08b15e38be058bb806d33b93170da4b79e82b3bc8de261cd3d04b4f86ef35257", "avatar.crayon.05"),
        ("winkfold-crayon-06", "7cc97f4d09b789047b5561feeb9bf0cf5a2f39ec41dcd562ccabdae187f90ab2", "avatar.crayon.06"),
        ("winkfold-crayon-07", "e31f39921d36cf28256267daed5b20066c8ba33bb954cbea48790bb7200d8c5d", "avatar.crayon.07"),
        ("winkfold-crayon-08", "07c6b9d30136780920881e84cca082fa3b6f7cdd7eb3590a4414d4a50de03121", "avatar.crayon.08"),
        ("winkfold-crayon-09", "ba239deb261f20517b633bbe046695be08a714aaf448612d351286802459796c", "avatar.crayon.09"),
        ("winkfold-crayon-10", "de74ad9b50041575c05c6a87207b1c812121397ed346a3001319e1398b4e3f3e", "avatar.crayon.10"),
        ("winkfold-crayon-11", "86fd14a6adce987a4b0a003b17ae2e459cf7475c0cc2b12445495584ca291521", "avatar.crayon.11"),
        ("winkfold-crayon-12", "56fb4dc036a826e7c8b0157c0a480ab3a38540feade7542d9b4449e01b86d34e", "avatar.crayon.12"),
        ("winkfold-crayon-13", "ee6e25037d5c77ce0d8ca1244be0806eabb1c45bfe21d28d03335a2c63c29dfb", "avatar.crayon.13"),
        ("winkfold-crayon-14", "4637fb3a142eb1b1350a916bac5d53cc750699b73c40eddead759cc4aabe8516", "avatar.crayon.14"),
        ("winkfold-crayon-15", "f545048805a45305b1291878774123b9beb293edcab8431681eb527af5330ee4", "avatar.crayon.15"),
        ("winkfold-crayon-16", "82d944fa855b1b160c7bdca2ef7790488e180ff6c0ab01d0d6f2488b07c6ee37", "avatar.crayon.16"),
        ("winkfold-crayon-17", "c7546cda647c783ad6c9d36b61fc9fddbfddb0ca46db30c061af1ea6a1119020", "avatar.crayon.17"),
        ("winkfold-crayon-18", "bf38797f04e7bfa4522f91dc3f33e2c94d5cc07a07368b5d465fb2a123054e90", "avatar.crayon.18"),
        ("winkfold-crayon-19", "48f9818bdf5608ab71ac4fb1d26fc2b3461687e66be8aa1b3018cd9eed1475b7", "avatar.crayon.19"),
        ("winkfold-crayon-20", "58016c094c671e7dcd60da732c9716abf698662e9e5ceec8a131032d93f4287f", "avatar.crayon.20"),
    ]
    static let names = portraits.map(\.name)

    static func name(forHash hash: String?) -> String? {
        guard let hash else { return nil }
        return portraits.first { $0.hash == hash }?.name
    }

    static func selectedName(accountId: Int) -> String? {
        name(forHash: BearyProfileAssetsStore.set(accountId: accountId).avatar.hash)
    }

    static func label(_ name: String) -> String? {
        guard let key = portraits.first(where: { $0.name == name })?.key else { return nil }
        return NSLocalizedString(key, comment: "")
    }

    static func data(_ name: String) -> Data? {
        guard names.contains(name) else { return nil }
        return NSDataAsset(name: .init(name))?.data
    }

    // Only bundled art enters this cache. A serial worker bounds peak decode
    // memory. Requests for the same pixel size share one decode across pickers.
    private static let worker = DispatchQueue(label: "beary.crayon.thumbnail", qos: .userInitiated)
    @MainActor private static let cache: NSCache<NSString, UIImage> = {
        let result = NSCache<NSString, UIImage>()
        result.totalCostLimit = 8 * 1024 * 1024
        return result
    }()
    @MainActor private static var pending: [String: [@MainActor (UIImage?) -> Void]] = [:]

    @MainActor static func load(_ name: String, points: CGFloat, scale: CGFloat,
                                completion: @escaping @MainActor (UIImage?) -> Void) {
        let pixels = min(512, max(1, Int(ceil(points * max(1, scale)))))
        let key = "\(name)@\(pixels)-\(scale)"
        if let image = cache.object(forKey: key as NSString) {
            completion(image)
            return
        }
        if pending[key] != nil {
            pending[key]?.append(completion)
            return
        }
        pending[key] = [completion]
        worker.async {
            let decoded = autoreleasepool { thumbnail(name, pixels: pixels) }
            DispatchQueue.main.async {
                let image = decoded.map {
                    UIImage(cgImage: $0, scale: max(1, scale), orientation: .up).withRenderingMode(.alwaysOriginal)
                }
                if let image, let decoded {
                    cache.setObject(image, forKey: key as NSString, cost: decoded.bytesPerRow * decoded.height)
                }
                let callbacks = pending.removeValue(forKey: key) ?? []
                for callback in callbacks { callback(image) }
            }
        }
    }

    static func image(_ name: String) -> UIImage? {
        guard let thumbnail = thumbnail(name, pixels: 288) else { return nil }
        return UIImage(cgImage: thumbnail, scale: 3, orientation: .up).withRenderingMode(.alwaysOriginal)
    }

    private static func thumbnail(_ name: String, pixels: Int) -> CGImage? {
        guard let bytes = data(name), let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}


// Winkfold 默认头像（@winkfold/avatars 2.3.0，MIT，见 Assets.xcassets/Winkfold/LICENSE.txt）：
// 原样形状静态图，不加圆底不裁圆。Li 2026-12-16 定只留黄脸（Doodles 暖黄
// 手绘脸 20 款），其余 5 包不再进选择页、无头像种子也不再落到它们；
// allGroups/allAssetNames 保留 118 款全量与原顺序，只供识别已保存的存量
// 默认头像（不套外框口径），已选其他包的用户不强制换。
enum BearyWinkfoldAvatars {
    /// 原有黄脸组与默认种子。
    static var groups: [(title: String, slugs: [String])] { [allGroups[0]] }

    // The optional pack must never participate in the account's default seed.
    static var pickerGroups: [(title: String, slugs: [String])] {
        groups + [(BearyCrayonPortraits.pack, BearyCrayonPortraits.names)]
    }

    static func pickerTitle(_ pack: String) -> String {
        pack == BearyCrayonPortraits.pack ? NSLocalizedString("avatar.crayon.title", comment: "") : pack
    }

    static func pickerImage(_ name: String) -> UIImage? {
        BearyCrayonPortraits.names.contains(name) ? BearyCrayonPortraits.image(name) : UIImage(named: name)
    }

    static func pickerData(_ name: String, image: UIImage) -> Data? {
        BearyCrayonPortraits.names.contains(name) ? BearyCrayonPortraits.data(name) : image.pngData()
    }

    /// 118 款全量（原顺序不动）：只供存量默认头像识别，勿排序/去重/过滤。
    static let allGroups: [(title: String, slugs: [String])] = [
        ("Doodles", ["side-eye", "frustrated", "frowning", "gritting-teeth", "outraged", "grimacing", "unimpressed", "sulking", "squealing", "tongue-out", "winking", "sparkling", "starry-grin", "smirking", "blissful", "beaming", "laughing-tear", "sunglasses", "heart-eyes", "shy"]),
        ("Blocks", ["dismayed-towers", "bright-eyed", "bummed-stagger", "tall-deadpan", "side-eye-smirk", "suspicious-glare", "squint-grumble", "manic-glee", "unbothered-lids", "shocked-monolith", "mischievous-plot", "zen-bliss", "existential-void", "furious-furnace", "shy-glance", "wink-swagger", "dizzy-scale", "snooze-drift", "cheeky-bleb", "ecstatic-pop", "sunny-grin", "curious-tilt", "cozy-doze", "gentle-calm", "starry-beam", "thoughtful-hm"]),
        ("Profiles", ["bald-moustache", "blue-boater", "blue-visor", "brush-pompadour", "charcoal-fade", "chestnut-fringe", "combed-side-part", "copper-side-part", "crown-tuft", "felt-fedora", "first-curl", "flat-top", "floppy-dog", "flower-bob", "golden-quiff", "green-helmet", "grey-ball-cap", "hero-side-part", "hero-yellow-band", "notched-fringe", "rolled-quiff", "round-frames", "scalloped-bob", "silver-bun", "square-frames", "swept-bun", "tabby-cat", "temple-comb", "victory-roll", "warm-receding", "yellow-bow", "yellow-hard-hat"]),
        ("Bloom", ["chuckle", "peeking", "drowsy", "wink", "oops", "pout", "smirk", "giddy"]),
        ("Stamps", ["wink", "smirk", "deadpan", "side-eye", "shades", "beaming", "dissociate", "under-review", "bluffing", "stifled-laugh", "processing", "delighted", "startled", "fuming", "teary", "drowsy"]),
        ("Pixels", ["beret", "headphones", "ball-cap", "beanie", "shades", "cat-ears", "sprout", "blossom", "crown", "goggles", "bucket-hat", "side-sweep", "spark", "bow", "grump", "tilted-nap"]),
    ]

    static var allAssetNames: [String] {
        allGroups.flatMap { group in group.slugs.map { assetName(packTitle: group.title, slug: $0) } }
    }

    static func assetName(packTitle: String, slug: String) -> String {
        if packTitle == BearyCrayonPortraits.pack { return slug }
        return "winkfold-\(packTitle.lowercased())-\(slug)"
    }

    /// FNV-1a 种子：同账号恒定一款黄脸，游客（-1）亦稳定。
    static func defaultAssetName(accountId: Int) -> String {
        let names = groups.flatMap { group in group.slugs.map { assetName(packTitle: group.title, slug: $0) } }
        var hash: UInt64 = 1469598103934665603
        for byte in "winkfold-\(accountId)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return names[Int(hash % UInt64(names.count))]
    }

    static func defaultImage(accountId: Int) -> UIImage? {
        UIImage(named: defaultAssetName(accountId: accountId))
    }

    /// 无头像种子黄脸 slug（动态显示层用，与 defaultAssetName 同种子）。
    static func defaultSlug(accountId: Int) -> String? {
        doodlesSlug(forAssetName: defaultAssetName(accountId: accountId))
    }

    /// 资产名 -> 黄脸 slug；非 Doodles（存量其他包）回 nil 保持静态。
    static func doodlesSlug(forAssetName name: String) -> String? {
        let prefix = "winkfold-doodles-"
        guard name.hasPrefix(prefix) else { return nil }
        let slug = String(name.dropFirst(prefix.count))
        return groups[0].slugs.contains(slug) ? slug : nil
    }

    /// 已保存头像数据 -> 黄脸 slug；照片/存量其他包回 nil。
    /// 只查 20 款黄脸表：列表行识别走这里，首次也只编码 20 图，
    /// 不为存量其他包把 118 款全编码一遍（性能口径批 18）。
    static func doodlesSlug(forData data: Data) -> String? {
        doodlesAssetNameByDataHash[Data(SHA256.hash(data: data))]
            .flatMap { doodlesSlug(forAssetName: $0) }
    }

    private static let doodlesAssetNameByDataHash: [Data: String] = {
        var map: [Data: String] = [:]
        for slug in groups[0].slugs {
            let name = assetName(packTitle: groups[0].title, slug: slug)
            if let data = UIImage(named: name)?.pngData() {
                map[Data(SHA256.hash(data: data))] = name
            }
        }
        return map
    }()

    /// 已保存的默认头像识别：选择页按 pngData 保存原字节，本地/服务端
    /// 回读时与资产图同口径编码比哈希，命中即默认头像（不套外框）。
    /// 118 款全表只供编辑资料页判存量默认头像（非列表行路径），
    /// 首次进该页才建，不进时间线/卡片 configure。
    private static let assetNameByDataHash: [Data: String] = {
        var map: [Data: String] = [:]
        for name in allAssetNames {
            if let data = UIImage(named: name)?.pngData() {
                map[Data(SHA256.hash(data: data))] = name
            }
        }
        return map
    }()

    static func isDefaultAvatarData(_ data: Data) -> Bool {
        assetName(forData: data) != nil
    }

    static func assetName(forData data: Data) -> String? {
        if let portrait = BearyCrayonPortraits.name(forHash: BearyCrypto.sha256Hex(data)) { return portrait }
        return assetNameByDataHash[Data(SHA256.hash(data: data))]
    }
}

// MARK: - 分组选择页

final class BearyWinkfoldAvatarPickerViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, BearySystemSheetSizing {
    var onPick: ((UIImage, Data) -> Void)?
    private var collectionView: UICollectionView!

    override func viewDidLoad() {
        super.viewDidLoad()
        // N38 自有 sheet 形制：无系统导航栏，抓手由 BearySystemSheet
        // 给，标题走 sheet 小灰字（老文案），分组 header 只留组名。
        title = NSLocalizedString("editprofile.default_avatar", comment: "")
        view.backgroundColor = .clear
        let titleLabel = UILabel()
        BearySheetChrome.configureTitle(titleLabel)
        titleLabel.text = NSLocalizedString("editprofile.default_avatar", comment: "")
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)
        let layout = UICollectionViewFlowLayout()
        layout.itemSize = CGSize(width: 72, height: 72)
        layout.minimumInteritemSpacing = BearySpace.md
        layout.minimumLineSpacing = BearySpace.md
        layout.sectionInset = UIEdgeInsets(top: BearySpace.sm, left: BearySpace.lg, bottom: BearySpace.lg, right: BearySpace.lg)
        layout.headerReferenceSize = CGSize(width: 0, height: headerHeight)
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "cell")
        collectionView.register(UICollectionReusableView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: "header")
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: BearySpace.lg),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.lg),
            collectionView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: BearySpace.sm),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
    }

    private var headerHeight: CGFloat {
        ceil(UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traitCollection).lineHeight) + BearySpace.lg
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let layout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout,
           layout.headerReferenceSize.height != headerHeight {
            layout.headerReferenceSize = CGSize(width: 0, height: headerHeight)
        }
        updatePreferredContentSize()
    }

    /// 内容高：标题＋collection 内容高＋底边距，封顶由系统 sheet
    /// 88% 口径管，超高 collection 自己滚。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let width = view.bounds.width > 0 ? view.bounds.width : BearySystemSheet.sheetWidth(for: self)
        collectionView.layoutIfNeeded()
        let contentHeight = collectionView.frame.minY
            + collectionView.collectionViewLayout.collectionViewContentSize.height
        BearySystemSheet.applyPreferredContentSize(
            CGSize(width: width, height: contentHeight + extraBottomInset), for: self)
    }

    func numberOfSections(in collectionView: UICollectionView) -> Int { BearyWinkfoldAvatars.pickerGroups.count }
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        BearyWinkfoldAvatars.pickerGroups[section].slugs.count
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "header", for: indexPath)
        header.subviews.forEach { $0.removeFromSuperview() }
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        let pack = BearyWinkfoldAvatars.pickerGroups[indexPath.section].title
        label.text = BearyWinkfoldAvatars.pickerTitle(pack)
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.accessibilityTraits = .header
        label.textColor = BearyColors.ink
        header.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: BearySpace.lg),
            label.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -BearySpace.lg),
            label.centerYAnchor.constraint(equalTo: header.centerYAnchor)
        ])
        return header
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath)
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        let group = BearyWinkfoldAvatars.pickerGroups[indexPath.section]
        let slug = group.slugs[indexPath.item]
        let preview: UIView
        if group.title == BearyCrayonPortraits.pack {
            let portrait = UIImageView()
            portrait.contentMode = .scaleAspectFit
            preview = portrait
        } else {
            let animatedView = BearyWinkfoldAnimatedAvatarView(frame: cell.contentView.bounds)
            animatedView.configure(slug: slug)
            preview = animatedView
        }
        preview.frame = cell.contentView.bounds
        preview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        preview.isAccessibilityElement = false
        cell.contentView.addSubview(preview)
        if let portrait = preview as? UIImageView, group.title == BearyCrayonPortraits.pack {
            BearyCrayonPortraits.load(slug, points: max(72, cell.bounds.width), scale: traitCollection.displayScale) { [weak portrait, weak cell] image in
                guard let portrait, let cell, portrait.superview === cell.contentView else { return }
                portrait.image = image
            }
        }
        cell.isAccessibilityElement = true
        cell.accessibilityTraits = .button
        cell.accessibilityLabel = BearyCrayonPortraits.label(slug) ?? slug
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didHighlightItemAt indexPath: IndexPath) {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func collectionView(_ collectionView: UICollectionView, didUnhighlightItemAt indexPath: IndexPath) {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let group = BearyWinkfoldAvatars.pickerGroups[indexPath.section]
        let name = BearyWinkfoldAvatars.assetName(packTitle: group.title, slug: group.slugs[indexPath.item])
        guard let image = BearyWinkfoldAvatars.pickerImage(name),
              let data = BearyWinkfoldAvatars.pickerData(name, image: image) else { return }
        let callback = onPick
        dismiss(animated: BearyMotion.animated(true)) { callback?(image, data) }
    }
}


// MARK: - 黄脸动态头像（Li 2026-12-18 定：静态升级动态）
//
// Winkfold Doodles 原版动画是 CSS keyframes：每款 3–5 个部件
// （head/eyes/brows/mouth 等）按 transform-box:fill-box、
// transform-origin:center 做 translate/rotate/scale/opacity，
// cubic-bezier(.4,0,.23,1) 无限循环，周期约 3.5–4.6s 带小延迟；
// 另有交互倾斜/点击 pop（网页 hover 语义，App 内不做）。
// 落地选原生复刻：20 款的 SVG body + animRules + keyframes 原样
// 内嵌（@winkfold/avatars 2.3.0，与静态资产同源同版；2.4.0 已核
// Doodles 数据零变化、仍 MIT），运行时解析成 CAShapeLayer 部件树
// + CAKeyframeAnimation，关键帧/周期/延迟/缓动与原版一致。
// 不联网、不 WKWebView、无新依赖；数据约 103KB，比帧序列小两个
// 量级且任意尺寸清晰。Reduce Motion 时只画静态部件树不加动画。
// 保存仍是静态图数据（选择页 pngData 不变），显示层识别黄脸才播。

final class BearyWinkfoldAnimatedAvatarView: UIView {
    private var slug: String?
    private var artLayer: CALayer?
    private var artBBox = CGRect(x: 0, y: 0, width: 100, height: 100)
    private var partLayers: [(String, CALayer)] = []
    private var reduceMotionObserver: NSObjectProtocol?
    private var lowPowerObserver: NSObjectProtocol?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        reduceMotionObserver = NotificationCenter.default.addObserver(
            forName: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
            self?.restartAnimations()
        }
        // 低电量模式停动态只画静态部件树（性能口径批 19），
        // 关掉低电量后同通知恢复播放。
        lowPowerObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil, queue: .main) { [weak self] _ in
            self?.restartAnimations()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let reduceMotionObserver {
            NotificationCenter.default.removeObserver(reduceMotionObserver)
        }
        if let lowPowerObserver {
            NotificationCenter.default.removeObserver(lowPowerObserver)
        }
    }

    /// slug 为 nil 或非黄脸时清空隐藏（调用方回落静态图）。
    func configure(slug: String?) {
        guard slug != self.slug else { return }
        self.slug = slug
        artLayer?.removeFromSuperlayer()
        artLayer = nil
        partLayers = []
        guard let slug, let root = BearyWinkfoldParsedArt.cached(slug: slug)?.root else {
            isHidden = true
            return
        }
        let built = BearyWinkfoldLayerBuilder.build(node: root)
        artLayer = built.layer
        artBBox = built.bbox
        partLayers = built.parts
        layer.addSublayer(built.layer)
        isHidden = false
        setNeedsLayout()
        restartAnimations()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let artLayer else { return }
        let side = min(bounds.width, bounds.height)
        guard side > 0 else { return }
        let scale = side / 100
        artLayer.anchorPoint = CGPoint(x: 0, y: 0)
        artLayer.bounds = CGRect(origin: .zero, size: artBBox.size)
        artLayer.position = CGPoint(x: (bounds.width - side) / 2 + artBBox.origin.x * scale,
                                    y: (bounds.height - side) / 2 + artBBox.origin.y * scale)
        artLayer.transform = CATransform3DMakeScale(scale, scale, 1)
        setContentsScale(artLayer)
    }

    private func setContentsScale(_ layer: CALayer) {
        layer.contentsScale = UIScreen.main.scale
        layer.sublayers?.forEach { setContentsScale($0) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restartAnimations()
    }

    private func restartAnimations() {
        for (_, partLayer) in partLayers {
            partLayer.removeAnimation(forKey: "winkfold-transform")
            partLayer.removeAnimation(forKey: "winkfold-opacity")
        }
        guard window != nil, !isHidden, !UIAccessibility.isReduceMotionEnabled,
              !ProcessInfo.processInfo.isLowPowerModeEnabled,
              let slug, let parsed = BearyWinkfoldParsedArt.cached(slug: slug) else { return }
        let rules = parsed.rules
        let keyframes = parsed.keyframes
        let now = CACurrentMediaTime()
        for (part, partLayer) in partLayers {
            guard let rule = rules[part], let frames = keyframes[rule.name], frames.count > 1 else { continue }
            let transform = CAKeyframeAnimation(keyPath: "transform")
            transform.values = frames.map { frame in
                var t = CATransform3DMakeTranslation(frame.tx, frame.ty, 0)
                t = CATransform3DRotate(t, frame.rotation * .pi / 180, 0, 0, 1)
                t = CATransform3DScale(t, frame.scaleX, frame.scaleY, 1)
                return NSValue(caTransform3D: t)
            }
            transform.keyTimes = frames.map { NSNumber(value: $0.time) }
            transform.duration = rule.duration
            transform.beginTime = now + rule.delay
            transform.repeatCount = .infinity
            transform.fillMode = .backwards
            transform.isRemovedOnCompletion = false
            transform.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.23, 1)
            partLayer.add(transform, forKey: "winkfold-transform")
            if frames.contains(where: { $0.opacity < 1 }) || partLayer.opacity < 1 {
                let opacity = CAKeyframeAnimation(keyPath: "opacity")
                opacity.values = frames.map { NSNumber(value: $0.opacity) }
                opacity.keyTimes = transform.keyTimes
                opacity.duration = rule.duration
                opacity.beginTime = now + rule.delay
                opacity.repeatCount = .infinity
                opacity.fillMode = .backwards
                opacity.isRemovedOnCompletion = false
                opacity.timingFunction = transform.timingFunction
                partLayer.add(opacity, forKey: "winkfold-opacity")
            }
        }
    }
}

// MARK: - 解析结果缓存（性能口径批 19）

/// 按 slug 静态缓存 SVG 节点树＋CSS rules/keyframes 解析结果：
/// 选择页每格新建动态视图、离窗/回窗 restartAnimations，此前每次
/// 都重跑 XMLParser＋两轮正则；缓存后同款只解析一次，层树仍每
/// 视图新建（CALayer 不能跨视图共享）。节点树只读（LayerBuilder
/// 不改节点），可安全复用。只在主线程 configure/restart 调用。
private enum BearyWinkfoldParsedArt {
    struct Parsed {
        let root: BearyWinkfoldSVGNode
        let rules: [String: BearyWinkfoldCSS.Rule]
        let keyframes: [String: [BearyWinkfoldCSS.Frame]]
    }

    private static var cache: [String: Parsed] = [:]

    static func cached(slug: String) -> Parsed? {
        if let hit = cache[slug] { return hit }
        guard let art = BearyWinkfoldDoodlesArt.art[slug],
              let root = BearyWinkfoldSVGParser.parse(body: art.body) else { return nil }
        let parsed = Parsed(root: root,
                            rules: BearyWinkfoldCSS.parseRules(art.rules),
                            keyframes: BearyWinkfoldCSS.parseKeyframes(art.keyframes))
        cache[slug] = parsed
        return parsed
    }
}

// MARK: - SVG body 解析（只认 Doodles 用到的 g/path/circle 子集）

private final class BearyWinkfoldSVGNode {
    let name: String
    let attributes: [String: String]
    var children: [BearyWinkfoldSVGNode] = []
    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }
}

private final class BearyWinkfoldSVGParser: NSObject, XMLParserDelegate {
    private var stack: [BearyWinkfoldSVGNode] = []
    private var root: BearyWinkfoldSVGNode?

    static func parse(body: String) -> BearyWinkfoldSVGNode? {
        let parser = BearyWinkfoldSVGParser()
        let xml = XMLParser(data: Data("<svg>\(body)</svg>".utf8))
        xml.delegate = parser
        guard xml.parse() else { return nil }
        return parser.root
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let node = BearyWinkfoldSVGNode(name: elementName, attributes: attributeDict)
        if let parent = stack.last {
            parent.children.append(node)
        } else {
            root = node
        }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        if !stack.isEmpty { stack.removeLast() }
    }
}

private enum BearyWinkfoldLayerBuilder {
    /// 返回部件树根层（100×100 坐标）与 data-part 层清单。
    /// 每层 anchorPoint 居中、position 为内容 bbox 中心，
    /// 对应 CSS transform-box:fill-box + transform-origin:center。
    static func build(node: BearyWinkfoldSVGNode) -> (layer: CALayer, parts: [(String, CALayer)], bbox: CGRect) {
        var parts: [(String, CALayer)] = []
        let (layer, bbox) = buildNode(node, parts: &parts)
        return (layer, parts, bbox)
    }

    private static func buildNode(_ node: BearyWinkfoldSVGNode,
                                  parts: inout [(String, CALayer)]) -> (CALayer, CGRect) {
        if node.name == "path" || node.name == "circle" {
            let shape = CAShapeLayer()
            let path = node.name == "path"
                ? BearyWinkfoldPathParser.parse(node.attributes["d"] ?? "")
                : circlePath(node.attributes)
            let bbox = path.boundingBoxOfPath
            var offset = CGAffineTransform(translationX: -bbox.origin.x, y: -bbox.origin.y)
            shape.path = path.copy(using: &offset)
            shape.bounds = CGRect(origin: .zero, size: bbox.size)
            shape.position = CGPoint(x: bbox.midX, y: bbox.midY)
            if let fill = node.attributes["fill"], fill != "none" {
                shape.fillColor = color(fill)
            } else {
                shape.fillColor = nil
            }
            if node.attributes["fill-rule"] == "evenodd" {
                shape.fillRule = .evenOdd
            }
            if let stroke = node.attributes["stroke"] {
                shape.strokeColor = color(stroke)
                shape.lineWidth = CGFloat(Double(node.attributes["stroke-width"] ?? "") ?? 1)
                shape.lineCap = .round
                shape.lineJoin = .round
            }
            if let opacity = node.attributes["opacity"], let value = Double(opacity) {
                shape.opacity = Float(value)
            }
            return (shape, bbox)
        }
        // g / svg：子层并集 bbox 为本层框，子层坐标减框原点。
        var childLayers: [(CALayer, CGRect)] = []
        var union = CGRect.null
        for child in node.children {
            let built = buildNode(child, parts: &parts)
            childLayers.append(built)
            union = union.union(built.1)
        }
        if union.isNull { union = CGRect(x: 0, y: 0, width: 100, height: 100) }
        let layer = CALayer()
        layer.bounds = CGRect(origin: .zero, size: union.size)
        layer.position = CGPoint(x: union.midX, y: union.midY)
        for (childLayer, childBBox) in childLayers {
            childLayer.position = CGPoint(x: childBBox.midX - union.origin.x,
                                          y: childBBox.midY - union.origin.y)
            layer.addSublayer(childLayer)
        }
        if let opacity = node.attributes["opacity"], let value = Double(opacity) {
            layer.opacity = Float(value)
        }
        if let part = node.attributes["data-part"] {
            parts.append((part, layer))
        }
        // transform 属性（仅 face 内层包裹 g：translate+scale）：
        // 线性部进 layer.transform，position 换成变换后的 bbox 中心，
        // 与 SVG 原点变换等价；本层在父坐标的 bbox 随之变换。
        if let transform = node.attributes["transform"] {
            let (tx, ty, scale) = parseTransform(transform)
            layer.transform = CATransform3DMakeScale(scale, scale, 1)
            layer.position = CGPoint(x: union.midX * scale + tx, y: union.midY * scale + ty)
            let mapped = CGRect(x: union.origin.x * scale + tx, y: union.origin.y * scale + ty,
                                width: union.width * scale, height: union.height * scale)
            return (layer, mapped)
        }
        return (layer, union)
    }

    private static func circlePath(_ attributes: [String: String]) -> CGPath {
        let cx = Double(attributes["cx"] ?? "") ?? 0
        let cy = Double(attributes["cy"] ?? "") ?? 0
        let r = Double(attributes["r"] ?? "") ?? 0
        return CGPath(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2), transform: nil)
    }

    private static func parseTransform(_ value: String) -> (CGFloat, CGFloat, CGFloat) {
        let numbers = value.components(separatedBy: CharacterSet(charactersIn: "(), "))
            .compactMap { Double($0) }
        // translate(tx ty) scale(s)
        if numbers.count >= 3 {
            return (CGFloat(numbers[0]), CGFloat(numbers[1]), CGFloat(numbers[2]))
        }
        return (0, 0, 1)
    }

    private static func color(_ hex: String) -> CGColor? {
        var value = hex
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let rgb = UInt32(value, radix: 16) else { return nil }
        return UIColor(red: CGFloat((rgb >> 16) & 0xFF) / 255,
                       green: CGFloat((rgb >> 8) & 0xFF) / 255,
                       blue: CGFloat(rgb & 0xFF) / 255, alpha: 1).cgColor
    }
}

/// SVG path 子集：M/L/C/Q/S/Z 绝对坐标（Doodles 全部如此）。
private enum BearyWinkfoldPathParser {
    static func parse(_ d: String) -> CGPath {
        let path = CGMutablePath()
        var tokens: [String] = []
        var current = ""
        for ch in d {
            if ch.isLetter {
                if !current.isEmpty { tokens.append(current); current = "" }
                tokens.append(String(ch))
            } else if ch == " " || ch == "," {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else if ch == "-" && !current.isEmpty && !current.hasSuffix("e") {
                tokens.append(current)
                current = "-"
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        var index = 0
        var command = ""
        var point = CGPoint.zero
        var control = CGPoint.zero
        func next() -> CGFloat {
            defer { index += 1 }
            return index < tokens.count ? CGFloat(Double(tokens[index]) ?? 0) : 0
        }
        func nextPoint() -> CGPoint { CGPoint(x: next(), y: next()) }
        while index < tokens.count {
            if let first = tokens[index].first, first.isLetter {
                command = tokens[index]
                index += 1
                if command == "Z" || command == "z" {
                    path.closeSubpath()
                    continue
                }
            }
            switch command {
            case "M":
                point = nextPoint()
                path.move(to: point)
                command = "L"
            case "L":
                point = nextPoint()
                path.addLine(to: point)
            case "C":
                let c1 = nextPoint(); let c2 = nextPoint(); point = nextPoint()
                path.addCurve(to: point, control1: c1, control2: c2)
                control = c2
            case "S":
                let c1 = CGPoint(x: 2 * point.x - control.x, y: 2 * point.y - control.y)
                let c2 = nextPoint(); point = nextPoint()
                path.addCurve(to: point, control1: c1, control2: c2)
                control = c2
            case "Q":
                let c = nextPoint(); point = nextPoint()
                path.addQuadCurve(to: point, control: c)
                control = c
            default:
                index += 1
            }
        }
        return path
    }
}

// MARK: - CSS animRules / keyframes 解析

private enum BearyWinkfoldCSS {
    struct Rule { let name: String; let duration: Double; let delay: Double }
    struct Frame {
        let time: Double
        let tx: CGFloat; let ty: CGFloat; let rotation: CGFloat
        let scaleX: CGFloat; let scaleY: CGFloat; let opacity: Double
    }

    static func parseRules(_ rules: String) -> [String: Rule] {
        var out: [String: Rule] = [:]
        let pattern = #"data-part="([^"]+)"\]\{transform-origin:center;animation:([\w-]+) ([\d.]+)s cubic-bezier\([^)]*\) ([\d.]+)s infinite\}"#
        for match in matches(pattern, in: rules) {
            out[match[1]] = Rule(name: match[2],
                                 duration: Double(match[3]) ?? 4,
                                 delay: Double(match[4]) ?? 0)
        }
        return out
    }

    static func parseKeyframes(_ css: String) -> [String: [Frame]] {
        var out: [String: [Frame]] = [:]
        let blockPattern = #"@keyframes ([\w-]+)\{((?:[^{}]|\{[^{}]*\})*)\}"#
        let framePattern = #"([\d.,%]+)\{transform:translate\(([-\d.]+)px,([-\d.]+)px\) rotate\(([-\d.]+)deg\) scale\(([-\d.]+),([-\d.]+)\);opacity:([\d.]+)\}"#
        for block in matches(blockPattern, in: css) {
            var byTime: [Double: Frame] = [:]
            for match in matches(framePattern, in: block[2]) {
                for pct in match[1].split(separator: ",") {
                    let time = (Double(pct.dropLast()) ?? 0) / 100
                    byTime[time] = Frame(time: time,
                                         tx: CGFloat(Double(match[2]) ?? 0),
                                         ty: CGFloat(Double(match[3]) ?? 0),
                                         rotation: CGFloat(Double(match[4]) ?? 0),
                                         scaleX: CGFloat(Double(match[5]) ?? 1),
                                         scaleY: CGFloat(Double(match[6]) ?? 1),
                                         opacity: Double(match[7]) ?? 1)
                }
            }
            out[block[1]] = byTime.values.sorted { $0.time < $1.time }
        }
        return out
    }

    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).map { match in
            (0..<match.numberOfRanges).map { i in
                Range(match.range(at: i), in: text).map { String(text[$0]) } ?? ""
            }
        }
    }
}

// MARK: - Doodles 20 款动画源数据（@winkfold/avatars 2.3.0，MIT）
// 每款 (body, animRules, keyframes)；body 已把 __BLOB__/__INK__
// 换成该款 defaultBg/defaultInk，与静态资产同色。

private enum BearyWinkfoldDoodlesArt {
    static let art: [String: (body: String, rules: String, keyframes: String)] = [
        "side-eye": ("<g data-part=\"head\"> <path fill=\"#EE774D\" d=\"M41.77 6.23C47.63 5.30 54.32 6.10 60.06 7.84C65.80 9.57 71.57 12.83 76.23 16.66C80.88 20.50 85.09 25.57 88.00 30.85C90.90 36.13 92.88 42.38 93.67 48.36C94.46 54.35 94.43 61.06 92.75 66.76C91.06 72.47 87.71 78.39 83.56 82.60C79.42 86.81 73.53 90.14 67.86 92.05C62.19 93.95 55.59 94.39 49.56 94.03C43.52 93.66 37.11 92.38 31.65 89.88C26.19 87.38 20.73 83.54 16.80 79.03C12.86 74.52 9.76 68.58 8.06 62.83C6.35 57.08 5.79 50.46 6.55 44.52C7.32 38.57 9.58 32.36 12.64 27.18C15.69 22.00 20.03 16.93 24.89 13.44C29.74 9.95 35.91 7.17 41.77 6.23Z\"/> <g data-part=\"face\"><g transform=\"translate(-5.442 -5.733) scale(1.11)\"><g data-part=\"brow-right\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M72.45 35.85C73.27 35.72 74.63 36.02 74.98 36.53C75.34 37.05 75.03 38.29 74.57 38.95C74.11 39.61 73.01 39.98 72.22 40.48C71.42 40.98 70.65 41.52 69.81 41.93C68.97 42.35 68.08 42.7 67.19 42.98C66.30 43.27 65.38 43.44 64.47 43.63C63.55 43.83 62.64 44.16 61.72 44.16C60.80 44.16 59.86 43.86 58.97 43.64C58.08 43.42 56.76 43.4 56.39 42.86C56.01 42.31 56.23 40.86 56.74 40.37C57.25 39.89 58.55 39.99 59.45 39.96C60.35 39.93 61.25 40.26 62.16 40.21C63.07 40.16 64 39.9 64.89 39.63C65.79 39.36 66.65 38.98 67.51 38.59C68.37 38.21 69.22 37.78 70.05 37.32C70.87 36.86 71.63 35.98 72.45 35.85Z\"/></g><g data-part=\"brow-left\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M24.71 37.44C25.37 37.12 26.56 37.71 27.47 37.94C28.38 38.17 29.27 38.57 30.18 38.84C31.09 39.12 32.02 39.35 32.94 39.61C33.85 39.86 34.75 40.17 35.67 40.40C36.60 40.62 37.54 40.96 38.47 40.95C39.39 40.94 40.34 40.54 41.22 40.34C42.10 40.15 43.17 39.44 43.73 39.77C44.28 40.1 44.79 41.59 44.55 42.30C44.32 43.02 43.15 43.64 42.32 44.04C41.49 44.44 40.5 44.63 39.57 44.70C38.64 44.76 37.66 44.6 36.73 44.43C35.80 44.26 34.91 43.89 33.98 43.67C33.06 43.45 32.12 43.3 31.19 43.08C30.26 42.87 29.33 42.67 28.42 42.40C27.51 42.13 26.54 41.9 25.73 41.48C24.91 41.06 23.69 40.53 23.52 39.86C23.35 39.19 24.06 37.76 24.71 37.44Z\"/></g><g data-part=\"nose\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M49.64 46.46C50.17 46.15 51.61 46.54 52.11 47.07C52.61 47.61 52.43 48.82 52.65 49.66C52.88 50.5 53.01 51.4 53.46 52.14C53.92 52.87 54.92 53.34 55.4 54.08C55.87 54.83 56.32 55.77 56.32 56.61C56.32 57.46 55.93 58.46 55.42 59.16C54.91 59.86 54.06 60.6 53.28 60.81C52.50 61.03 51.24 60.92 50.74 60.46C50.23 59.99 50.09 58.74 50.25 58.03C50.41 57.32 51.77 56.84 51.69 56.21C51.61 55.58 50.23 55 49.78 54.25C49.32 53.5 49.08 52.58 48.94 51.70C48.80 50.82 48.82 49.83 48.94 48.96C49.06 48.08 49.12 46.77 49.64 46.46Z\"/></g><g data-part=\"eyes\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M62.37 47.52C63.05 47.29 64.18 47.59 64.75 48.04C65.32 48.49 65.88 49.55 65.78 50.23C65.69 50.9 64.86 51.83 64.17 52.09C63.48 52.35 62.22 52.23 61.64 51.79C61.05 51.35 60.55 50.16 60.67 49.45C60.80 48.74 61.69 47.76 62.37 47.52ZM37.97 48.58C38.64 48.23 40.24 48.49 40.81 49.03C41.38 49.58 41.71 51.15 41.37 51.84C41.04 52.53 39.54 53.28 38.78 53.17C38.02 53.05 36.96 51.92 36.82 51.15C36.69 50.39 37.31 48.94 37.97 48.58Z\"/></g><g data-part=\"mouth\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M58.66 60.25C59.54 60.14 60.83 60.1 61.34 60.55C61.85 61 62.06 62.39 61.7 62.96C61.34 63.53 60 63.58 59.17 63.97C58.33 64.37 57.4 64.74 56.71 65.34C56.01 65.94 55.65 67.14 54.99 67.55C54.32 67.97 53.17 68.22 52.72 67.83C52.26 67.44 52.06 66.01 52.24 65.19C52.43 64.36 53.19 63.55 53.83 62.88C54.47 62.21 55.26 61.61 56.06 61.18C56.86 60.74 57.78 60.35 58.66 60.25Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-side-eye-head 3.76s cubic-bezier(.4,0,.23,1) .12s infinite}{S} [data-part=\"eyes\"]{transform-origin:center;animation:avatar-side-eye-eyes 3.76s cubic-bezier(.4,0,.23,1) .12s infinite}{S} [data-part=\"brow-left\"]{transform-origin:center;animation:avatar-side-eye-brow-left 3.76s cubic-bezier(.4,0,.23,1) .12s infinite}{S} [data-part=\"brow-right\"]{transform-origin:center;animation:avatar-side-eye-brow-right 3.76s cubic-bezier(.4,0,.23,1) .12s infinite}{S} [data-part=\"mouth\"]{transform-origin:center;animation:avatar-side-eye-mouth 3.76s cubic-bezier(.4,0,.23,1) .12s infinite}", "@keyframes avatar-side-eye-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.5888%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}15.3271%{transform:translate(0px,1px) rotate(-3deg) scale(1,1);opacity:1}23.7383%{transform:translate(-1px,0px) rotate(-5deg) scale(1,1);opacity:1}32.1495%{transform:translate(0px,0px) rotate(1deg) scale(1,1);opacity:1}38.1308%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-side-eye-eyes{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.5888%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}13.6449%{transform:translate(-5.35px,.45px) rotate(0deg) scale(1,1);opacity:1}23.7383%{transform:translate(-5.35px,.45px) rotate(0deg) scale(1,1);opacity:1}26.729%{transform:translate(1.65px,0px) rotate(0deg) scale(1,1);opacity:1}29.3458%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}60.1869%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}61.6822%{transform:translate(0px,0px) rotate(0deg) scale(1,.15);opacity:1}64.486%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-side-eye-brow-left{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.8411%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}15.7009%{transform:translate(0px,-3px) rotate(-8deg) scale(1,1);opacity:1}23.7383%{transform:translate(0px,-3.5px) rotate(-10deg) scale(1,1);opacity:1}31.4019%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-side-eye-brow-right{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.8972%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}17.0093%{transform:translate(0px,1.4px) rotate(7deg) scale(1,1);opacity:1}23.5514%{transform:translate(0px,1.3px) rotate(6deg) scale(1,1);opacity:1}29.7196%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-side-eye-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.5794%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}19.4393%{transform:translate(-1px,0px) rotate(-9deg) scale(.86,1);opacity:1}25.4206%{transform:translate(-1px,0px) rotate(-9deg) scale(.86,1);opacity:1}32.5234%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "frustrated": ("<g data-part=\"head\"> <path fill=\"#EE774D\" d=\"M47.84 7.07C53.77 6.42 60.42 6.73 65.99 8.62C71.56 10.50 77.17 14.17 81.28 18.39C85.40 22.62 88.57 28.38 90.68 33.96C92.80 39.54 93.96 45.89 93.97 51.86C93.98 57.82 93.06 64.34 90.72 69.76C88.38 75.17 84.46 80.62 79.94 84.36C75.41 88.10 69.32 90.78 63.56 92.19C57.79 93.59 51.20 93.80 45.34 92.77C39.49 91.73 33.53 89.14 28.44 85.99C23.36 82.85 18.42 78.64 14.82 73.89C11.22 69.15 8.14 63.28 6.85 57.53C5.56 51.78 5.58 45.05 7.09 39.38C8.60 33.71 12.02 28.00 15.91 23.52C19.80 19.03 25.10 15.23 30.43 12.49C35.75 9.75 41.91 7.71 47.84 7.07Z\"/> <g data-part=\"face\"><g transform=\"translate(-6.352 -6.576) scale(1.12)\"><g data-part=\"coil\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M36.1 39.7C40.1 43.1 44.5 45.2 49.5 44.6C46.1 40.4 49 35.6 53.2 35.9C57.5 36.1 59 40.6 56.5 45C61.5 46 65.4 44.8 68.9 42.3C71.1 40.7 73.3 43.4 71.4 45.1C66 49.5 59.9 49.6 53.8 48C46.6 50.1 39.2 47.8 33.9 42.8C32.2 41.1 34.1 38.2 36.1 39.7ZM50.6 41.1C50.5 42.3 51.5 43.5 52.7 44C53.9 43.2 54.8 41.9 54.5 40.7C54.2 38.8 50.7 39.1 50.6 41.1Z\"/></g><g data-part=\"eyes\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.6\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M42 51.7Q42.3 53.2 42 55.6M60.2 52.5Q60.7 54.2 60.2 56.4\"/></g><g data-part=\"nose\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.5\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M51.7 52.2C52 55.4 52.1 57.4 50.5 58.4S48.5 61.3 50.5 63.1\"/></g><g data-part=\"mouth\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.7\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M46.1 70.9C48.6 65.9 57.4 65.2 60.3 69.4\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-frustrated-head 3.98s cubic-bezier(.4,0,.23,1) .38s infinite}{S} [data-part=\"coil\"]{transform-origin:center bottom;animation:avatar-frustrated-coil 3.98s cubic-bezier(.4,0,.23,1) .38s infinite}{S} [data-part=\"eyes\"]{transform-origin:center;animation:avatar-frustrated-eyes 3.98s cubic-bezier(.4,0,.23,1) .38s infinite}{S} [data-part=\"mouth\"]{transform-origin:center;animation:avatar-frustrated-mouth 3.98s cubic-bezier(.4,0,.23,1) .38s infinite}", "@keyframes avatar-frustrated-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}9.1379%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}13.9655%{transform:translate(0px,1px) rotate(0deg) scale(1.028,.966);opacity:1}16.7241%{transform:translate(.45px,0px) rotate(2deg) scale(1,1);opacity:1}18.9655%{transform:translate(-.6px,0px) rotate(-2deg) scale(1,1);opacity:1}22.2414%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}29.4828%{transform:translate(0px,-1px) rotate(0deg) scale(1,1.017);opacity:1}38.2759%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-frustrated-coil{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}7.931%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}13.6207%{transform:translate(0px,2px) rotate(-5deg) scale(.88,1.16);opacity:1}16.8966%{transform:translate(0px,1px) rotate(5deg) scale(1,1.1);opacity:1}19.1379%{transform:translate(0px,0px) rotate(-3deg) scale(1,1);opacity:1}24.6552%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-frustrated-eyes{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}13.6207%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.8621%{transform:translate(0px,0px) rotate(0deg) scale(1,.26);opacity:1}17.0172%{transform:translate(0px,0px) rotate(0deg) scale(1,.26);opacity:1;animation-timing-function:cubic-bezier(.2,.76,.32,1)}19%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-frustrated-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}9.8276%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.6552%{transform:translate(0px,-.7px) rotate(0deg) scale(.87,1.19);opacity:1}19.8276%{transform:translate(0px,-1px) rotate(0deg) scale(1,1.23);opacity:1}29.6552%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "frowning": ("<g data-part=\"head\"> <path fill=\"#EE774D\" d=\"M51.84 6.86C57.72 6.67 64.24 7.98 69.54 10.50C74.83 13.02 79.84 17.39 83.61 21.99C87.38 26.58 90.44 32.36 92.16 38.05C93.88 43.74 94.58 50.28 93.91 56.14C93.24 62.01 91.27 68.26 88.15 73.24C85.04 78.22 80.19 82.77 75.22 86.02C70.26 89.28 64.21 91.71 58.37 92.79C52.53 93.87 45.99 93.75 40.18 92.50C34.36 91.26 28.31 88.76 23.48 85.33C18.65 81.91 14.11 77.10 11.22 71.97C8.32 66.84 6.53 60.45 6.09 54.55C5.65 48.66 6.38 42.04 8.57 36.60C10.76 31.16 14.95 26.09 19.23 21.92C23.51 17.76 28.82 14.10 34.26 11.59C39.69 9.08 45.96 7.04 51.84 6.86Z\"/> <g data-part=\"face\"><g transform=\"translate(-6.257 -6.096) scale(1.12)\"><g data-part=\"brow-left\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M35.72 35.18C36.23 34.83 37.67 35.32 38.54 35.69C39.41 36.06 40.22 36.8 40.95 37.42C41.68 38.04 42.98 38.87 42.92 39.43C42.86 39.98 41.41 40.76 40.59 40.74C39.77 40.72 38.84 39.81 37.98 39.32C37.12 38.83 35.8 38.5 35.42 37.81C35.05 37.12 35.2 35.53 35.72 35.18Z\"/></g><g data-part=\"brow-right\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M66.78 35.72C67.50 35.51 68.87 35.85 69.14 36.37C69.42 36.88 68.88 38.07 68.44 38.79C67.99 39.51 67.19 40.13 66.48 40.68C65.77 41.23 64.94 41.93 64.18 42.09C63.42 42.25 62.14 42.09 61.9 41.63C61.67 41.17 62.27 40.01 62.75 39.34C63.24 38.66 64.14 38.2 64.81 37.60C65.49 36.99 66.06 35.92 66.78 35.72Z\"/></g><g data-part=\"nose\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M51.25 41.61C51.77 41.3 53.23 41.77 53.65 42.37C54.07 42.97 53.54 44.32 53.75 45.20C53.95 46.08 54.43 46.86 54.88 47.65C55.32 48.43 56.17 49.06 56.42 49.91C56.66 50.77 56.64 51.92 56.35 52.75C56.06 53.58 55.4 54.48 54.67 54.89C53.93 55.3 52.55 55.53 51.94 55.23C51.32 54.93 50.78 53.68 50.97 53.07C51.17 52.46 53.1 52.12 53.12 51.56C53.14 51 51.52 50.46 51.09 49.71C50.66 48.95 50.63 47.96 50.54 47.04C50.44 46.12 50.42 45.1 50.54 44.20C50.65 43.29 50.73 41.91 51.25 41.61Z\"/></g><g data-part=\"eyes\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M38.92 43.22C39.50 43.13 40.42 44.16 40.75 44.90C41.08 45.65 40.87 46.76 40.9 47.69C40.92 48.62 41.15 49.67 40.89 50.49C40.63 51.31 39.88 52.53 39.35 52.60C38.81 52.67 37.97 51.67 37.69 50.93C37.40 50.18 37.72 49.04 37.66 48.13C37.59 47.21 37.08 46.25 37.29 45.44C37.50 44.62 38.35 43.31 38.92 43.22ZM65.71 43.21C66.18 42.99 67.43 43.72 67.77 44.32C68.10 44.92 67.73 45.97 67.71 46.83C67.70 47.7 67.8 48.67 67.67 49.53C67.55 50.38 67.42 51.75 66.96 51.97C66.50 52.19 65.32 51.48 64.9 50.86C64.48 50.24 64.45 49.12 64.46 48.26C64.47 47.39 64.75 46.5 64.95 45.65C65.16 44.81 65.24 43.44 65.71 43.21Z\"/></g><g data-part=\"mouth\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M49.64 58.74C50.55 58.54 51.54 58.52 52.47 58.57C53.40 58.62 54.37 58.71 55.23 59.05C56.09 59.38 56.96 59.92 57.61 60.57C58.26 61.22 58.87 62.11 59.15 62.95C59.42 63.79 59.63 65.14 59.27 65.62C58.91 66.09 57.59 66.19 56.98 65.82C56.38 65.45 56.23 64.06 55.62 63.39C55.02 62.72 54.22 62.07 53.36 61.80C52.51 61.53 51.4 61.59 50.5 61.79C49.61 61.99 48.78 62.51 47.99 62.99C47.19 63.48 46.5 64.22 45.74 64.71C44.97 65.2 43.88 66.15 43.38 65.95C42.88 65.74 42.51 64.25 42.73 63.50C42.95 62.75 44 62.06 44.71 61.45C45.42 60.83 46.18 60.24 47 59.78C47.82 59.33 48.72 58.94 49.64 58.74Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-frowning-head 4.29s cubic-bezier(.4,0,.23,1) 1.02s infinite}{S} [data-part=\"brow-left\"]{transform-origin:center;animation:avatar-frowning-brow-left 4.29s cubic-bezier(.4,0,.23,1) 1.02s infinite}{S} [data-part=\"brow-right\"]{transform-origin:center;animation:avatar-frowning-brow-right 4.29s cubic-bezier(.4,0,.23,1) 1.02s infinite}{S} [data-part=\"eyes\"]{transform-origin:center;animation:avatar-frowning-eyes 4.29s cubic-bezier(.4,0,.23,1) 1.02s infinite}{S} [data-part=\"mouth\"]{transform-origin:center;animation:avatar-frowning-mouth 4.29s cubic-bezier(.4,0,.23,1) 1.02s infinite}", "@keyframes avatar-frowning-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}9.1473%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}15.0388%{transform:translate(0px,-1px) rotate(0deg) scale(1,1.02);opacity:1}25.7364%{transform:translate(0px,2.4px) rotate(2deg) scale(1.026,.961);opacity:1}33.6434%{transform:translate(0px,2.1px) rotate(2deg) scale(1,.971);opacity:1}44.4961%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-frowning-brow-left{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.6977%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}20.6202%{transform:translate(1.4px,3.8px) rotate(13deg) scale(1,1);opacity:1}33.0233%{transform:translate(0px,2.3px) rotate(8deg) scale(1,1);opacity:1}41.5504%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-frowning-brow-right{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.3178%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}22.1705%{transform:translate(-1px,1.2px) rotate(-12deg) scale(1,1);opacity:1}34.4186%{transform:translate(0px,.8px) rotate(-8deg) scale(1,1);opacity:1}42.1705%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-frowning-eyes{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}17.3643%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}18.4806%{transform:translate(0px,0px) rotate(0deg) scale(1,.2);opacity:1}21.8915%{transform:translate(0px,0px) rotate(0deg) scale(1,.2);opacity:1;animation-timing-function:cubic-bezier(.2,.76,.32,1)}26.3876%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-frowning-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}13.7984%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}22.9457%{transform:translate(0px,2.3px) rotate(0deg) scale(.82,1.34);opacity:1}32.7132%{transform:translate(0px,1.7px) rotate(0deg) scale(1,1.22);opacity:1}43.5659%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "gritting-teeth": ("<g data-part=\"head\"> <path fill=\"#EE774D\" d=\"M44.64 7.87C50.46 7.31 56.99 8.24 62.47 10.30C67.96 12.37 73.20 16.18 77.54 20.24C81.87 24.30 85.75 29.37 88.48 34.64C91.21 39.91 93.39 46.02 93.92 51.87C94.46 57.71 94.03 64.51 91.68 69.72C89.33 74.94 84.55 79.70 79.81 83.16C75.08 86.61 69.03 88.93 63.27 90.45C57.51 91.98 51.19 92.70 45.25 92.31C39.31 91.92 32.95 90.67 27.65 88.12C22.36 85.57 17.01 81.63 13.48 77.01C9.96 72.38 7.61 66.15 6.51 60.36C5.40 54.57 5.57 48.04 6.85 42.27C8.13 36.51 10.74 30.55 14.19 25.78C17.64 21.02 22.47 16.67 27.54 13.68C32.62 10.69 38.82 8.43 44.64 7.87Z\"/> <g data-part=\"face\"><g transform=\"translate(-5.793 -6.35) scale(1.11)\"><g data-part=\"brows\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.5\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M35.4 43.2Q39.7 46 44 49.5M60.2 49.6Q64 46.5 69.5 42.3\"/></g><g data-part=\"eyes\"><circle fill=\"#22204F\" cx=\"42.1\" cy=\"54.1\" r=\"1.85\"/><circle fill=\"#22204F\" cx=\"61.9\" cy=\"53.5\" r=\"1.8\"/></g><g data-part=\"nose\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.6\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M53.5 49.3Q53.2 52.6 53.6 54.9C54 56.1 57.3 57.3 55.2 59.6\"/></g><g data-part=\"jaw\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M33.8 68.7C36.5 62.2 42.1 59.5 48.8 60.4C56.2 61.5 61.1 66.6 60.4 73.9C60.2 75.8 58.9 76.9 56.9 76.4L35.3 72.6C33.4 72.2 32.9 70.8 33.8 68.7ZM36.9 69.6L43.6 70.8L46.3 63.3C42 62.9 38.5 65.7 36.9 69.6ZM46.7 71.4L57.1 73.3C57.4 68.5 54 64.8 49.4 63.8Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-gritting-teeth-head 3.55s cubic-bezier(.4,0,.23,1) .24s infinite}{S} [data-part=\"brows\"]{transform-origin:center;animation:avatar-gritting-teeth-brows 3.55s cubic-bezier(.4,0,.23,1) .24s infinite}{S} [data-part=\"jaw\"]{transform-origin:center top;animation:avatar-gritting-teeth-jaw 3.55s cubic-bezier(.4,0,.23,1) .24s infinite}{S} [data-part=\"eyes\"]{transform-origin:center;animation:avatar-gritting-teeth-eyes 3.55s cubic-bezier(.4,0,.23,1) .24s infinite}", "@keyframes avatar-gritting-teeth-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.449%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}16.3265%{transform:translate(0px,1.4px) rotate(0deg) scale(1.035,.955);opacity:1}18.7755%{transform:translate(.9px,0px) rotate(1.6deg) scale(1,.98);opacity:1}21.1224%{transform:translate(-1.2px,0px) rotate(-1.6deg) scale(1,.98);opacity:1}23.8776%{transform:translate(.6px,0px) rotate(.7deg) scale(1,1);opacity:1}28.9796%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-gritting-teeth-brows{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.6122%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}16.5306%{transform:translate(0px,1px) rotate(0deg) scale(.93,1);opacity:1}22.8571%{transform:translate(0px,1px) rotate(0deg) scale(.93,1);opacity:1}30.4082%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-gritting-teeth-jaw{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.0408%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}16.1224%{transform:translate(0px,-.35px) rotate(0deg) scale(1.115,.95);opacity:1}18.5714%{transform:translate(1.1px,0px) rotate(0deg) scale(1,1.04);opacity:1}21.0204%{transform:translate(-1.65px,0px) rotate(-4deg) scale(1,.965);opacity:1}23.6735%{transform:translate(.6px,0px) rotate(0deg) scale(1,1.04);opacity:1}30.2041%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-gritting-teeth-eyes{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}16.9388%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}18.4082%{transform:translate(0px,0px) rotate(0deg) scale(1,.48);opacity:1}19.1837%{transform:translate(0px,0px) rotate(0deg) scale(1,.48);opacity:1;animation-timing-function:cubic-bezier(.2,.76,.32,1)}21.5306%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "outraged": ("<g data-part=\"head\"> <path fill=\"#EE774D\" d=\"M47.08 8.20C53.01 7.47 59.68 7.34 65.26 9.03C70.84 10.71 76.39 14.20 80.56 18.30C84.74 22.41 88.05 28.15 90.31 33.66C92.58 39.18 94.21 45.52 94.13 51.41C94.06 57.29 92.56 63.78 89.88 68.99C87.20 74.21 82.78 79.19 78.04 82.69C73.30 86.20 67.22 88.48 61.43 90.04C55.65 91.59 49.29 92.39 43.32 92.02C37.36 91.66 30.93 90.46 25.65 87.86C20.37 85.27 14.94 81.19 11.65 76.45C8.35 71.70 6.53 65.24 5.88 59.37C5.22 53.51 6.10 47.00 7.71 41.25C9.33 35.50 11.91 29.52 15.57 24.88C19.23 20.24 24.40 16.19 29.66 13.41C34.91 10.63 41.15 8.93 47.08 8.20Z\"/> <g data-part=\"face\"><g transform=\"translate(-2.842 -3.205) scale(1.06)\"><g data-part=\"brows\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M61.20 28.63C62.04 28.57 63.23 28.78 63.7 29.32C64.18 29.87 64.33 31.19 64.04 31.89C63.74 32.59 62.7 33.07 61.94 33.54C61.18 34.01 60.33 34.41 59.48 34.70C58.63 34.99 57.7 35.3 56.85 35.28C56.00 35.26 54.84 35.12 54.37 34.59C53.90 34.06 53.72 32.76 54.02 32.09C54.32 31.42 55.39 30.98 56.17 30.57C56.95 30.16 57.86 29.96 58.69 29.64C59.53 29.31 60.37 28.68 61.2 28.63ZM27.58 32.31C28.21 32 29.32 32.49 30.17 32.72C31.02 32.96 31.83 33.49 32.69 33.71C33.55 33.93 34.66 33.62 35.34 34.06C36.03 34.49 36.79 35.59 36.78 36.33C36.76 37.06 35.95 38.02 35.25 38.46C34.56 38.9 33.49 39.01 32.62 38.96C31.75 38.91 30.86 38.52 30.03 38.17C29.20 37.82 28.27 37.45 27.66 36.85C27.04 36.25 26.37 35.34 26.36 34.58C26.35 33.82 26.94 32.62 27.58 32.31Z\"/></g><g data-part=\"nose\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M45.44 37.56C46.14 37.32 47.35 37.69 47.93 38.22C48.52 38.75 48.69 39.88 48.95 40.75C49.20 41.62 49.38 42.53 49.47 43.44C49.56 44.36 49.49 45.3 49.47 46.23C49.46 47.16 49.51 48.14 49.4 49.01C49.29 49.89 48.64 50.72 48.81 51.48C48.99 52.25 50.4 52.88 50.45 53.61C50.50 54.35 49.77 55.43 49.1 55.88C48.43 56.33 47.29 56.41 46.42 56.30C45.56 56.19 44.55 55.8 43.93 55.22C43.30 54.64 42.87 53.67 42.66 52.80C42.46 51.94 42.44 50.87 42.69 50.02C42.94 49.17 43.83 48.51 44.17 47.69C44.51 46.86 44.72 45.95 44.73 45.07C44.73 44.18 44.38 43.27 44.22 42.37C44.06 41.47 43.54 40.47 43.74 39.67C43.94 38.87 44.74 37.8 45.44 37.56Z\"/></g><g data-part=\"eyes\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M61.73 43.87C62.42 43.66 63.61 44.04 64.19 44.53C64.77 45.01 65.33 46.12 65.2 46.79C65.06 47.46 64.08 48.33 63.38 48.55C62.68 48.77 61.56 48.55 61 48.10C60.44 47.64 59.91 46.53 60.03 45.83C60.15 45.12 61.03 44.09 61.73 43.87ZM30.73 44.39C31.41 44.18 32.61 44.49 33.11 44.99C33.61 45.48 33.86 46.66 33.71 47.36C33.56 48.06 32.83 48.97 32.2 49.17C31.56 49.37 30.42 49.02 29.9 48.54C29.37 48.06 28.91 46.98 29.05 46.29C29.19 45.59 30.05 44.61 30.73 44.39Z\"/></g><g data-part=\"mouth\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M50.69 59.10C51.60 58.98 52.53 58.95 53.46 58.93C54.38 58.91 55.33 58.88 56.24 58.97C57.15 59.06 58.04 59.25 58.93 59.46C59.82 59.68 60.7 59.95 61.57 60.25C62.43 60.55 63.33 60.84 64.12 61.28C64.92 61.73 65.7 62.29 66.34 62.93C66.99 63.57 67.7 64.32 68 65.13C68.31 65.93 68.48 67.04 68.16 67.77C67.83 68.51 66.78 68.99 66.06 69.55C65.33 70.11 64.58 70.65 63.8 71.13C63.01 71.62 62.18 72.02 61.36 72.45C60.53 72.87 59.7 73.29 58.86 73.67C58.02 74.06 57.17 74.39 56.32 74.74C55.46 75.09 54.62 75.45 53.76 75.78C52.90 76.1 52.04 76.45 51.16 76.71C50.28 76.97 49.37 77.13 48.47 77.32C47.58 77.51 46.68 77.68 45.78 77.85C44.89 78.03 43.95 78.48 43.09 78.36C42.24 78.25 41.33 77.72 40.65 77.17C39.97 76.61 39.36 75.82 38.99 75.01C38.63 74.2 38.47 73.21 38.47 72.32C38.47 71.42 38.72 70.5 38.99 69.63C39.27 68.76 39.67 67.9 40.13 67.10C40.58 66.31 41.17 65.59 41.72 64.85C42.27 64.11 42.77 63.32 43.41 62.68C44.06 62.04 44.82 61.49 45.58 60.99C46.35 60.49 47.16 59.97 48.01 59.66C48.86 59.34 49.79 59.22 50.69 59.10ZM50.04 64.23C49.21 64.47 48.47 65.07 47.78 65.62C47.08 66.17 46.44 66.85 45.87 67.53C45.29 68.21 44.68 68.92 44.33 69.71C43.99 70.5 43.51 71.72 43.81 72.26C44.11 72.8 45.32 72.97 46.13 72.96C46.95 72.95 47.83 72.46 48.68 72.20C49.54 71.95 50.4 71.71 51.25 71.43C52.10 71.15 52.94 70.85 53.77 70.52C54.60 70.19 55.42 69.85 56.23 69.47C57.05 69.1 57.85 68.69 58.65 68.28C59.45 67.88 60.69 67.61 61.03 67.04C61.38 66.46 61.21 65.31 60.73 64.84C60.24 64.37 59.02 64.32 58.13 64.21C57.25 64.1 56.34 64.19 55.44 64.19C54.54 64.18 53.64 64.18 52.74 64.19C51.84 64.19 50.87 63.99 50.04 64.23Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-outraged-head 4.1s cubic-bezier(.4,0,.23,1) .06s infinite}{S} [data-part=\"brows\"]{transform-origin:center;animation:avatar-outraged-brows 4.1s cubic-bezier(.4,0,.23,1) .06s infinite}{S} [data-part=\"eyes\"]{transform-origin:center;animation:avatar-outraged-eyes 4.1s cubic-bezier(.4,0,.23,1) .06s infinite}{S} [data-part=\"mouth\"]{transform-origin:center top;animation:avatar-outraged-mouth 4.1s cubic-bezier(.4,0,.23,1) .06s infinite}", "@keyframes avatar-outraged-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.0744%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}13.719%{transform:translate(0px,1.8px) rotate(0deg) scale(1.035,.95);opacity:1;animation-timing-function:cubic-bezier(.2,.76,.32,1)}17.1901%{transform:translate(0px,-3.1px) rotate(-4deg) scale(.971,1.025);opacity:1}22.314%{transform:translate(0px,-.9px) rotate(-2deg) scale(1,1);opacity:1}30.4132%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-outraged-brows{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.9008%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}16.8595%{transform:translate(0px,-4.3px) rotate(0deg) scale(1.06,1.07);opacity:1}21.4876%{transform:translate(0px,-2.4px) rotate(0deg) scale(1,1);opacity:1}28.9256%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-outraged-eyes{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.7273%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}17.0248%{transform:translate(0px,-1.4px) rotate(0deg) scale(1.06,1.39);opacity:1}21.3223%{transform:translate(0px,0px) rotate(0deg) scale(1,1.13);opacity:1}26.281%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}65.2893%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}66.6116%{transform:translate(0px,0px) rotate(0deg) scale(1,.14);opacity:1}69.0909%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-outraged-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.2397%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.0496%{transform:translate(-1px,0px) rotate(0deg) scale(1,.62);opacity:1;animation-timing-function:cubic-bezier(.2,.76,.32,1)}17.6033%{transform:translate(.5px,0px) rotate(-4deg) scale(1.09,1.37);opacity:1}22.1488%{transform:translate(0px,-.6px) rotate(0deg) scale(1.02,1.16);opacity:1}28.9256%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "grimacing": ("<g data-part=\"head\"> <path fill=\"#EE774D\" d=\"M45.71 8.66C51.51 8.04 57.85 8.60 63.49 10.15C69.12 11.70 74.94 14.39 79.51 17.96C84.07 21.54 88.48 26.41 90.89 31.60C93.30 36.78 94.31 43.33 93.95 49.07C93.60 54.82 91.50 60.95 88.74 66.09C85.98 71.22 81.87 76.09 77.41 79.88C72.94 83.67 67.46 86.85 61.95 88.80C56.43 90.75 50.13 91.84 44.33 91.57C38.53 91.30 32.21 89.90 27.13 87.20C22.06 84.50 17.25 80.07 13.87 75.38C10.49 70.68 7.97 64.72 6.85 59.03C5.74 53.33 5.82 46.86 7.16 41.22C8.50 35.59 11.32 29.77 14.90 25.21C18.48 20.66 23.52 16.66 28.65 13.91C33.79 11.15 39.90 9.29 45.71 8.66Z\"/> <g data-part=\"face\"><g transform=\"translate(-4.308 -4.86) scale(1.09)\"><g data-part=\"nose\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M44.57 39.52C45.13 39.37 46.29 40.21 46.71 40.87C47.12 41.53 47.16 42.65 47.07 43.48C46.97 44.32 46.41 45.1 46.13 45.87C45.86 46.64 45.76 47.38 45.44 48.13C45.12 48.88 44.78 50.21 44.22 50.36C43.67 50.5 42.59 49.64 42.09 49.00C41.60 48.36 41.17 47.31 41.23 46.51C41.30 45.71 42.15 44.97 42.5 44.18C42.85 43.39 42.99 42.53 43.34 41.75C43.69 40.98 44.01 39.67 44.57 39.52Z\"/></g><g data-part=\"eyes\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M57.89 41.65C58.51 41.59 59.8 42.7 59.81 43.29C59.83 43.88 58.61 45.12 58 45.18C57.38 45.23 56.16 44.19 56.14 43.60C56.12 43.01 57.28 41.7 57.89 41.65ZM30.19 43.78C30.71 43.53 32.27 43.93 32.54 44.41C32.80 44.9 32.3 46.44 31.77 46.69C31.25 46.94 29.66 46.39 29.39 45.91C29.13 45.42 29.66 44.03 30.19 43.78Z\"/></g><g data-part=\"mouth\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M24.1 60.8C27.3 55.3 36.7 53.1 47 52.1C58.7 51.1 67.4 51.5 71 55.4C74.4 59.8 71.1 64.3 65.8 65.4C57.7 67 42.4 68.5 31.3 69C24.2 69.3 21.4 65.4 24.1 60.8ZM26.9 62.6C26 64.6 27.3 65.6 30.7 65.4L35.1 65.2L34.3 58.9C30.1 59.7 27.9 61.1 26.9 62.6ZM37.2 58L38.3 65L47.1 64.5L46.3 55.9C43.2 56.2 40 57 37.2 58ZM49.4 55.6L50.3 64.2L59.5 63.1L58.1 55.4C55.3 55.3 52.4 55.4 49.4 55.6ZM61.3 55.6L62.6 62.7C67 62.2 69.6 60.9 68.7 58.6C67.9 56.9 65.5 55.9 61.3 55.6Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-grimacing-head 3.81s cubic-bezier(.4,0,.23,1) .84s infinite}{S} [data-part=\"eyes\"]{transform-origin:center;animation:avatar-grimacing-eyes 3.81s cubic-bezier(.4,0,.23,1) .84s infinite}{S} [data-part=\"mouth\"]{transform-origin:left center;animation:avatar-grimacing-mouth 3.81s cubic-bezier(.4,0,.23,1) .84s infinite}", "@keyframes avatar-grimacing-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.0092%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}16.8807%{transform:translate(0px,0px) rotate(-2deg) scale(1.028,.97);opacity:1}22.0183%{transform:translate(0px,0px) rotate(1.4deg) scale(1,1);opacity:1}27.156%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-grimacing-eyes{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.0917%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}16.6972%{transform:translate(0px,-1.35px) rotate(0deg) scale(1,1.15);opacity:1}21.2844%{transform:translate(0px,-1.1px) rotate(0deg) scale(1,1);opacity:1}27.5229%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}52.1101%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}53.3945%{transform:translate(0px,0px) rotate(0deg) scale(1,.2);opacity:1}56.1468%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-grimacing-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.8257%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}15.9633%{transform:translate(.3px,-.45px) rotate(-6deg) scale(1.09,.78);opacity:1}18.1651%{transform:translate(.65px,-.35px) rotate(-4.5deg) scale(1.07,.83);opacity:1}20.1835%{transform:translate(-.8px,.35px) rotate(1.9deg) scale(1.12,1.18);opacity:1}22.7523%{transform:translate(.3px,0px) rotate(-2.2deg) scale(1.04,.94);opacity:1}28.6239%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "unimpressed": ("<g data-part=\"head\"> <path fill=\"#EE774D\" d=\"M51.57 7.33C57.52 7.01 64.11 7.60 69.58 9.71C75.04 11.83 80.55 15.58 84.36 20.01C88.17 24.45 90.81 30.57 92.41 36.31C94.01 42.05 94.60 48.55 93.96 54.46C93.31 60.36 91.54 66.69 88.54 71.76C85.55 76.82 80.87 81.50 75.97 84.83C71.07 88.15 64.98 90.55 59.15 91.71C53.32 92.88 46.82 92.98 40.99 91.84C35.16 90.71 29.03 88.29 24.18 84.90C19.33 81.52 14.83 76.68 11.89 71.56C8.95 66.44 7.16 60.09 6.53 54.18C5.89 48.27 6.12 41.61 8.09 36.12C10.06 30.63 14.06 25.31 18.36 21.23C22.65 17.15 28.33 13.96 33.86 11.64C39.40 9.33 45.61 7.65 51.57 7.33Z\"/> <g data-part=\"face\"><g transform=\"translate(-6.256 -6.767) scale(1.12)\"><g data-part=\"nose\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M50.97 45.64C51.48 45.34 52.83 45.76 53.33 46.30C53.84 46.84 53.8 48.03 54 48.90C54.20 49.77 54.58 50.69 54.53 51.52C54.47 52.35 53.96 53.18 53.67 53.88C53.38 54.57 52.97 55.02 52.77 55.69C52.58 56.35 52.95 57.54 52.5 57.88C52.04 58.22 50.67 58.14 50.04 57.73C49.41 57.32 48.91 56.25 48.7 55.42C48.49 54.58 48.48 53.51 48.79 52.72C49.11 51.93 50.32 51.46 50.57 50.69C50.83 49.92 50.25 48.95 50.31 48.11C50.38 47.27 50.47 45.95 50.97 45.64Z\"/></g><g data-part=\"lids\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M26.99 47.78C27.63 47.37 28.81 47.63 29.73 47.60C30.64 47.57 31.57 47.6 32.49 47.60C33.41 47.6 34.33 47.6 35.25 47.60C36.17 47.6 37.09 47.6 38.01 47.60C38.93 47.6 39.92 47.41 40.77 47.60C41.62 47.8 42.94 48.24 43.1 48.76C43.26 49.29 42.4 50.41 41.71 50.75C41.02 51.09 39.87 50.79 38.95 50.80C38.03 50.81 36.88 50.49 36.19 50.82C35.50 51.15 35.2 52.06 34.81 52.79C34.42 53.52 34.42 54.72 33.84 55.21C33.27 55.71 32.11 55.91 31.36 55.74C30.61 55.57 29.88 54.84 29.32 54.18C28.77 53.52 28.59 52.45 28.02 51.76C27.45 51.07 26.08 50.71 25.91 50.05C25.74 49.39 26.35 48.18 26.99 47.78ZM63.23 47.77C64.15 47.64 65.1 47.63 66.04 47.60C66.99 47.57 67.94 47.6 68.88 47.60C69.83 47.6 70.77 47.6 71.72 47.60C72.67 47.6 73.61 47.59 74.56 47.60C75.50 47.61 76.75 47.26 77.39 47.64C78.03 48.03 78.64 49.39 78.4 49.92C78.15 50.44 76.82 50.65 75.93 50.80C75.05 50.95 74.04 50.78 73.1 50.80C72.15 50.82 70.98 50.53 70.28 50.94C69.57 51.35 69.45 52.58 68.86 53.26C68.26 53.94 67.53 54.75 66.7 55.03C65.87 55.3 64.66 55.29 63.88 54.93C63.10 54.57 62.63 53.54 62.02 52.86C61.42 52.19 60.49 51.64 60.24 50.89C59.99 50.14 60.01 48.88 60.5 48.36C61.00 47.84 62.3 47.9 63.23 47.77Z\"/></g><g data-part=\"mouth\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M60.56 61.10C61.45 61.08 62.81 61.31 63.14 61.82C63.47 62.32 63.09 63.64 62.52 64.12C61.96 64.61 60.68 64.57 59.75 64.75C58.81 64.93 57.87 65.05 56.93 65.21C56.00 65.38 55.06 65.58 54.13 65.76C53.19 65.93 52.26 66.09 51.32 66.26C50.39 66.44 49.45 66.63 48.52 66.80C47.58 66.98 46.63 67.34 45.71 67.32C44.80 67.3 43.36 67.2 43.03 66.68C42.70 66.17 43.14 64.73 43.73 64.23C44.31 63.72 45.59 63.84 46.52 63.65C47.46 63.46 48.39 63.26 49.33 63.09C50.26 62.93 51.2 62.79 52.14 62.66C53.09 62.53 54.04 62.43 54.99 62.30C55.94 62.17 56.89 62.11 57.82 61.91C58.75 61.71 59.68 61.11 60.56 61.10Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-unimpressed-head 4.6s cubic-bezier(.4,0,.23,1) .16s infinite}{S} [data-part=\"lids\"]{transform-origin:center 25%;animation:avatar-unimpressed-lids 4.6s cubic-bezier(.4,0,.23,1) .16s infinite}{S} [data-part=\"mouth\"]{transform-origin:center;animation:avatar-unimpressed-mouth 4.6s cubic-bezier(.4,0,.23,1) .16s infinite}", "@keyframes avatar-unimpressed-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.6761%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}21.831%{transform:translate(0px,1px) rotate(5deg) scale(1,1);opacity:1}31.2676%{transform:translate(0px,1px) rotate(5deg) scale(1,1);opacity:1}42.2535%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-unimpressed-lids{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.1408%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.3662%{transform:translate(0px,0px) rotate(0deg) scale(1,.19);opacity:1}18.3099%{transform:translate(0px,0px) rotate(0deg) scale(1,.19);opacity:1}24.7887%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}67.7465%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}70.1408%{transform:translate(0px,0px) rotate(0deg) scale(1,.22);opacity:1}74.507%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-unimpressed-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}15.0704%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}22.8169%{transform:translate(2px,0px) rotate(-5deg) scale(.8,1);opacity:1}31.4085%{transform:translate(2px,0px) rotate(-5deg) scale(.8,1);opacity:1}41.5493%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "sulking": ("<g data-part=\"head\"> <path fill=\"#EE774D\" d=\"M51.28 8.99C57.08 8.59 63.60 8.85 68.85 10.97C74.11 13.08 79.09 17.30 82.82 21.69C86.56 26.07 89.44 31.75 91.29 37.26C93.13 42.78 94.43 49.09 93.90 54.77C93.37 60.46 91.20 66.56 88.11 71.37C85.01 76.18 80.18 80.46 75.32 83.64C70.46 86.81 64.63 89.25 58.95 90.42C53.26 91.60 46.91 91.75 41.22 90.69C35.53 89.64 29.64 87.24 24.79 84.07C19.95 80.90 15.24 76.52 12.17 71.68C9.09 66.84 6.85 60.71 6.36 55.04C5.88 49.36 7.10 42.96 9.24 37.63C11.38 32.29 15.06 27.05 19.20 23.00C23.34 18.96 28.72 15.70 34.07 13.36C39.42 11.03 45.48 9.39 51.28 8.99Z\"/> <g data-part=\"face\"><g transform=\"translate(-4.55 -7.166) scale(1.12)\"><g data-part=\"left-eye\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.75\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M18.3 42.7Q22.3 46.9 25.2 52\"/></g><g data-part=\"right-eye\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.75\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M41 53.9Q45.5 49.9 52.6 44.7\"/></g><g data-part=\"nose\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.7\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M34.7 44.7C36.1 50.7 34.7 53.3 32.5 56.3C30.7 58.8 30 62.2 32.1 63.9\"/></g><g data-part=\"mouth\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"4\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M30.3 75.9C30.3 68.3 35.8 66 43.3 66.9Q49 67.1 55.5 68.7\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-sulking-head 4.38s cubic-bezier(.4,0,.23,1) .76s infinite}{S} [data-part=\"face\"]{transform-origin:center;animation:avatar-sulking-face 4.38s cubic-bezier(.4,0,.23,1) .76s infinite}{S} [data-part=\"left-eye\"]{transform-origin:center;animation:avatar-sulking-left-eye 4.38s cubic-bezier(.4,0,.23,1) .76s infinite}{S} [data-part=\"right-eye\"]{transform-origin:center;animation:avatar-sulking-right-eye 4.38s cubic-bezier(.4,0,.23,1) .76s infinite}{S} [data-part=\"mouth\"]{transform-origin:right top;animation:avatar-sulking-mouth 4.38s cubic-bezier(.4,0,.23,1) .76s infinite}", "@keyframes avatar-sulking-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}8.8722%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}13.6842%{transform:translate(-2px,1.2px) rotate(-6deg) scale(1.025,.97);opacity:1}26.1654%{transform:translate(-2.1px,1.3px) rotate(-6deg) scale(1.025,.97);opacity:1}36.391%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-sulking-face{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}9.4737%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.1353%{transform:translate(-1.55px,0px) rotate(0deg) scale(1,1);opacity:1}25.5639%{transform:translate(-1.7px,0px) rotate(0deg) scale(1,1);opacity:1}33.8346%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-sulking-left-eye{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}8.8722%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.6316%{transform:translate(0px,1.45px) rotate(-8deg) scale(1,.48);opacity:1}20.9023%{transform:translate(0px,1.25px) rotate(-6deg) scale(1,.59);opacity:1}30.5263%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-sulking-right-eye{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.9774%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.8872%{transform:translate(0px,.9px) rotate(3deg) scale(1,.78);opacity:1}24.0602%{transform:translate(0px,1.1px) rotate(0deg) scale(1,.85);opacity:1}31.8797%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-sulking-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.1805%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}16.8421%{transform:translate(1.2px,-.25px) rotate(-4deg) scale(1,1.2);opacity:1}25.8647%{transform:translate(1.05px,-.2px) rotate(-3.6deg) scale(1,1.16);opacity:1}33.985%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "squealing": ("<g data-part=\"head\"> <path fill=\"#F2B562\" d=\"M46.15 9.37C52.29 8.54 59.21 9.12 65.10 11.00C71.00 12.87 77.10 16.32 81.52 20.61C85.93 24.90 89.57 30.89 91.59 36.74C93.60 42.60 94.11 49.50 93.64 55.72C93.16 61.95 91.95 68.99 88.73 74.08C85.50 79.18 79.77 83.50 74.28 86.30C68.78 89.10 62.02 90.46 55.77 90.88C49.52 91.31 42.77 90.64 36.78 88.85C30.79 87.06 24.52 84.15 19.84 80.13C15.16 76.11 10.93 70.45 8.69 64.73C6.45 59.02 5.57 51.90 6.41 45.84C7.26 39.78 10.12 33.36 13.77 28.38C17.41 23.41 22.88 19.16 28.28 15.99C33.68 12.82 40.01 10.20 46.15 9.37Z\"/> <g data-part=\"face\"><g transform=\"translate(-4 -4.417) scale(1.08)\"><g data-part=\"eyes\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.55\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M29.1 42.5Q33.6 43.8 39 47.4M62.5 48.8Q69.2 47.2 74.2 44.1\"/></g><g data-part=\"nose\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.55\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M52.5 44.2C54.7 49 53.2 50.9 51.4 52.7Q50 54 51 56.2\"/></g><g data-part=\"cheeks\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"2.65\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M21.4 50.4L18.2 57.7M27 51.8L24.8 57.3M72.8 52.2L70.9 57.6M78.9 51.1L76.7 58.2\"/></g><g data-part=\"mouth\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.55\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M30.4 64.5C35.4 59.5 37.3 64.2 42.3 66.8C47.8 69.6 51.9 61.5 57.7 63.2C62.1 64.5 65.4 70.7 71.1 63.6\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-squealing-head 3.65s cubic-bezier(.4,0,.23,1) .3s infinite}{S} [data-part=\"eyes\"]{transform-origin:center;animation:avatar-squealing-eyes 3.65s cubic-bezier(.4,0,.23,1) .3s infinite}{S} [data-part=\"cheeks\"]{transform-origin:center;animation:avatar-squealing-cheeks 3.65s cubic-bezier(.4,0,.23,1) .3s infinite}{S} [data-part=\"mouth\"]{transform-origin:center;animation:avatar-squealing-mouth 3.65s cubic-bezier(.4,0,.23,1) .3s infinite}", "@keyframes avatar-squealing-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.5234%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}15.8203%{transform:translate(0px,.65px) rotate(-2.2deg) scale(1.035,.96);opacity:1}18.5547%{transform:translate(0px,-.65px) rotate(2deg) scale(.97,1.034);opacity:1}21.2891%{transform:translate(-.75px,0px) rotate(-1.5deg) scale(1,1);opacity:1}23.8281%{transform:translate(.38px,0px) rotate(.65deg) scale(1,1);opacity:1}29.8828%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-squealing-eyes{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.9141%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}16.6016%{transform:translate(0px,0px) rotate(0deg) scale(.96,.52);opacity:1}20.7031%{transform:translate(0px,0px) rotate(0deg) scale(1,.66);opacity:1}28.125%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-squealing-cheeks{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.6953%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}17.1875%{transform:translate(0px,-.9px) rotate(0deg) scale(1.13,1.16);opacity:1}20.8984%{transform:translate(0px,.2px) rotate(0deg) scale(.99,.85);opacity:1}24.2188%{transform:translate(0px,0px) rotate(0deg) scale(1.06,1.08);opacity:1}29.1016%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-squealing-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.5%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}16.4062%{transform:translate(-1.3px,.7px) rotate(-3deg) scale(1,1.32);opacity:1}19.5312%{transform:translate(1.4px,-.7px) rotate(2.6deg) scale(1,.74);opacity:1}22.2656%{transform:translate(-.8px,0px) rotate(0deg) scale(1,1.18);opacity:1}28.3203%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "tongue-out": ("<g data-part=\"head\"> <path fill=\"#F2B562\" d=\"M43.15 8.74C49.23 7.99 56.03 8.83 61.88 10.72C67.73 12.62 73.58 16.08 78.25 20.11C82.93 24.14 87.36 29.38 89.93 34.91C92.51 40.45 94.05 47.29 93.68 53.33C93.31 59.37 90.96 65.98 87.71 71.14C84.47 76.30 79.39 80.98 74.20 84.29C69.01 87.61 62.63 90.12 56.56 91.01C50.48 91.91 43.62 91.47 37.77 89.65C31.92 87.84 26.06 84.25 21.47 80.13C16.88 76.01 12.77 70.53 10.26 64.91C7.74 59.30 6.08 52.53 6.37 46.46C6.66 40.38 8.82 33.67 12.00 28.47C15.18 23.26 20.24 18.52 25.43 15.23C30.62 11.94 37.08 9.49 43.15 8.74Z\"/> <g data-part=\"face\"><g transform=\"translate(-6.749 -6.997) scale(1.13)\"><g data-part=\"nose\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M49.63 37.07C50.17 36.76 51.59 37.3 52.11 37.92C52.63 38.53 52.69 39.82 52.73 40.78C52.77 41.73 52.66 42.79 52.34 43.67C52.02 44.55 51.2 45.29 50.8 46.06C50.41 46.83 50.21 47.54 49.97 48.29C49.72 49.05 49.87 50.27 49.33 50.60C48.79 50.93 47.34 50.77 46.73 50.27C46.12 49.77 45.66 48.5 45.65 47.60C45.65 46.7 46.16 45.68 46.67 44.87C47.19 44.06 48.35 43.57 48.72 42.73C49.10 41.88 48.76 40.73 48.91 39.78C49.06 38.84 49.1 37.38 49.63 37.07Z\"/></g><g data-part=\"eye-open\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M34.89 38.71C35.43 38.53 36.54 39.35 36.88 40.07C37.21 40.78 36.91 42.03 36.89 43.00C36.87 43.98 37.14 45.29 36.74 45.92C36.33 46.54 34.99 47.05 34.47 46.75C33.94 46.44 33.76 45.03 33.61 44.10C33.47 43.16 33.4 42.06 33.62 41.16C33.83 40.26 34.34 38.89 34.89 38.71Z\"/></g><g data-part=\"wink\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M66.01 40.89C66.93 40.71 68.18 40.42 68.84 40.74C69.50 41.06 70.19 42.23 69.98 42.78C69.78 43.33 68.43 43.69 67.59 44.03C66.75 44.37 65.15 44.36 64.93 44.84C64.71 45.32 65.74 46.24 66.25 46.91C66.76 47.58 68.01 48.27 68.01 48.86C68.01 49.45 66.96 50.38 66.24 50.44C65.53 50.51 64.53 49.72 63.72 49.27C62.90 48.82 61.97 48.39 61.33 47.75C60.69 47.11 59.96 46.23 59.86 45.44C59.77 44.64 60.18 43.58 60.76 42.97C61.35 42.37 62.47 42.16 63.35 41.81C64.22 41.47 65.1 41.07 66.01 40.89Z\"/></g><g data-part=\"tongue\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M34.89 53.46C35.48 53.05 36.79 53.31 37.74 53.28C38.70 53.25 39.66 53.28 40.62 53.28C41.58 53.28 42.54 53.26 43.5 53.28C44.46 53.3 45.42 53.3 46.37 53.39C47.31 53.48 48.21 53.75 49.16 53.82C50.11 53.9 51.08 53.82 52.04 53.82C53.00 53.82 53.96 53.82 54.92 53.82C55.88 53.82 56.84 53.82 57.8 53.82C58.76 53.83 59.73 53.76 60.68 53.85C61.62 53.94 62.52 54.28 63.46 54.37C64.40 54.46 65.58 54.06 66.34 54.41C67.10 54.77 67.75 55.68 68.02 56.51C68.28 57.33 68.08 58.44 67.94 59.38C67.79 60.31 67.49 61.22 67.15 62.10C66.80 62.99 66.34 63.85 65.87 64.68C65.40 65.51 64.93 66.35 64.32 67.07C63.71 67.8 63 68.5 62.22 69.02C61.43 69.54 60.5 69.91 59.61 70.20C58.71 70.49 57.75 70.76 56.83 70.76C55.90 70.76 54.92 70.53 54.05 70.20C53.18 69.87 52.34 69.36 51.6 68.77C50.86 68.19 50.15 67.47 49.6 66.71C49.06 65.94 48.69 65.06 48.31 64.20C47.93 63.33 47.51 62.44 47.34 61.51C47.16 60.58 47.6 59.37 47.26 58.64C46.92 57.9 46.09 57.45 45.3 57.10C44.51 56.76 43.46 56.66 42.52 56.57C41.57 56.48 40.6 56.56 39.64 56.55C38.68 56.55 37.67 56.69 36.76 56.55C35.85 56.42 34.47 56.24 34.15 55.72C33.84 55.21 34.29 53.86 34.89 53.46ZM51.68 57.14C51.02 57.53 50.64 58.59 50.55 59.43C50.45 60.27 50.8 61.31 51.11 62.18C51.41 63.05 51.82 63.91 52.37 64.66C52.92 65.4 53.62 66.18 54.4 66.64C55.18 67.11 56.17 67.5 57.05 67.47C57.93 67.44 58.87 66.93 59.66 66.46C60.46 65.99 61.23 65.37 61.83 64.66C62.43 63.96 62.86 63.08 63.26 62.23C63.65 61.39 64.25 60.37 64.2 59.60C64.15 58.84 63.63 58 62.95 57.65C62.27 57.3 61.06 57.6 60.13 57.51C59.20 57.42 58.3 57.17 57.36 57.10C56.43 57.03 55.47 57.09 54.52 57.10C53.57 57.11 52.34 56.75 51.68 57.14Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-tongue-out-head 3.93s cubic-bezier(.4,0,.23,1) .09s infinite}{S} [data-part=\"tongue\"]{transform-origin:center top;animation:avatar-tongue-out-tongue 3.93s cubic-bezier(.4,0,.23,1) .09s infinite}{S} [data-part=\"wink\"]{transform-origin:center;animation:avatar-tongue-out-wink 3.93s cubic-bezier(.4,0,.23,1) .09s infinite}{S} [data-part=\"eye-open\"]{transform-origin:center;animation:avatar-tongue-out-eye-open 3.93s cubic-bezier(.4,0,.23,1) .09s infinite}", "@keyframes avatar-tongue-out-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.4035%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}15.7895%{transform:translate(0px,-1.5px) rotate(4deg) scale(1,1.017);opacity:1}21.4035%{transform:translate(0px,-.7px) rotate(3deg) scale(1,1);opacity:1}28.5965%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-tongue-out-tongue{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.8772%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.2105%{transform:translate(0px,0px) rotate(0deg) scale(1.02,.76);opacity:1;animation-timing-function:cubic-bezier(.2,.76,.32,1)}17.8947%{transform:translate(0px,0px) rotate(3deg) scale(.97,1.36);opacity:1}21.4035%{transform:translate(0px,0px) rotate(-2deg) scale(1,1.16);opacity:1}24.2105%{transform:translate(0px,0px) rotate(0deg) scale(1,1.23);opacity:1}29.4737%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-tongue-out-wink{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.6316%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}16.1404%{transform:translate(.75px,.6px) rotate(0deg) scale(1,.65);opacity:1}21.0526%{transform:translate(0px,0px) rotate(0deg) scale(1,.7);opacity:1}25.9649%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-tongue-out-eye-open{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}54.0351%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}55.2982%{transform:translate(0px,0px) rotate(0deg) scale(1,.16);opacity:1}55.9649%{transform:translate(0px,0px) rotate(0deg) scale(1,.16);opacity:1;animation-timing-function:cubic-bezier(.2,.76,.32,1)}57.9825%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "winking": ("<g data-part=\"head\"> <path fill=\"#F2B562\" d=\"M46.08 8.02C51.99 7.87 58.30 8.79 63.91 10.67C69.52 12.54 75.31 15.44 79.74 19.28C84.16 23.12 88.14 28.36 90.45 33.71C92.77 39.07 93.75 45.51 93.64 51.38C93.53 57.26 92.33 63.70 89.80 68.94C87.27 74.17 83.09 79.27 78.45 82.79C73.80 86.30 67.67 88.51 61.94 90.03C56.20 91.54 49.88 92.45 44.02 91.89C38.17 91.33 31.94 89.54 26.82 86.68C21.70 83.83 16.66 79.53 13.33 74.76C9.99 69.99 7.71 63.83 6.83 58.05C5.94 52.27 6.64 45.84 8.01 40.09C9.39 34.34 11.70 28.28 15.10 23.52C18.50 18.77 23.25 14.15 28.41 11.57C33.58 8.99 40.16 8.17 46.08 8.02Z\"/> <g data-part=\"face\"><g transform=\"translate(-5.329 -5.576) scale(1.1)\"><g data-part=\"wink\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M68.56 42.49C69.45 42.32 70.88 42.3 71.3 42.79C71.72 43.27 71.52 44.72 71.07 45.40C70.62 46.08 69.05 46.36 68.61 46.85C68.16 47.35 67.97 48.01 68.4 48.35C68.83 48.68 70.37 48.54 71.19 48.86C72.01 49.18 73.18 49.65 73.3 50.28C73.43 50.9 72.65 52.19 71.94 52.60C71.24 53.01 70.03 52.76 69.07 52.74C68.12 52.73 67.18 52.58 66.23 52.49C65.28 52.4 64.33 52.31 63.39 52.20C62.46 52.08 61.23 52.29 60.6 51.80C59.97 51.31 59.52 50.06 59.63 49.26C59.73 48.46 60.6 47.65 61.25 46.98C61.90 46.31 62.74 45.78 63.53 45.25C64.32 44.72 65.16 44.26 66 43.80C66.84 43.34 67.68 42.66 68.56 42.49Z\"/></g><g data-part=\"nose\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M48.81 44.69C49.43 44.42 50.86 44.9 51.29 45.53C51.72 46.17 51.36 47.51 51.37 48.50C51.39 49.49 51.42 50.49 51.37 51.47C51.32 52.45 51.46 53.54 51.06 54.38C50.67 55.22 49.29 55.72 49 56.52C48.71 57.32 49.13 58.31 49.31 59.19C49.50 60.08 50.43 61.26 50.12 61.82C49.81 62.38 48.31 62.7 47.46 62.55C46.62 62.39 45.58 61.65 45.05 60.91C44.51 60.16 44.26 59.03 44.24 58.09C44.22 57.14 44.53 56.11 44.93 55.23C45.32 54.35 46.19 53.67 46.63 52.82C47.06 51.98 47.38 51.09 47.53 50.15C47.68 49.21 47.32 48.09 47.53 47.18C47.74 46.27 48.18 44.96 48.81 44.69Z\"/></g><g data-part=\"eye-open\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M35.63 45.24C36.35 44.99 37.52 45.31 38.13 45.82C38.74 46.33 39 47.42 39.29 48.27C39.57 49.12 39.86 50.06 39.84 50.94C39.82 51.82 39.69 52.99 39.17 53.56C38.65 54.13 37.48 54.51 36.72 54.36C35.96 54.21 35.1 53.39 34.62 52.67C34.13 51.95 33.94 50.95 33.82 50.06C33.69 49.16 33.55 48.1 33.85 47.29C34.15 46.49 34.92 45.48 35.63 45.24Z\"/></g><g data-part=\"mouth\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M66.37 58.96C67.15 58.86 68.46 59.44 68.75 60.05C69.04 60.66 68.6 61.91 68.11 62.63C67.63 63.34 66.63 63.82 65.84 64.34C65.05 64.87 64.19 65.32 63.36 65.76C62.52 66.19 61.68 66.6 60.81 66.97C59.94 67.34 59.05 67.72 58.15 68.00C57.24 68.28 56.31 68.45 55.38 68.65C54.46 68.85 53.55 69.1 52.6 69.20C51.66 69.29 50.69 69.21 49.73 69.21C48.77 69.21 47.8 69.29 46.85 69.20C45.91 69.1 45 68.85 44.08 68.65C43.15 68.45 42.2 68.32 41.31 68.00C40.42 67.68 39.58 67.18 38.74 66.74C37.89 66.29 37 65.91 36.25 65.34C35.49 64.77 34.71 64.07 34.21 63.31C33.72 62.54 33.09 61.41 33.28 60.75C33.47 60.1 34.63 59.31 35.34 59.37C36.05 59.43 36.79 60.56 37.54 61.14C38.28 61.72 39 62.38 39.82 62.84C40.64 63.31 41.57 63.59 42.46 63.92C43.34 64.25 44.24 64.58 45.16 64.80C46.07 65.03 47 65.18 47.95 65.27C48.89 65.37 49.87 65.44 50.81 65.37C51.75 65.3 52.66 65.01 53.59 64.83C54.52 64.64 55.45 64.5 56.37 64.27C57.28 64.03 58.21 63.78 59.09 63.43C59.97 63.07 60.82 62.61 61.65 62.14C62.48 61.68 63.28 61.17 64.06 60.64C64.85 60.11 65.59 59.06 66.37 58.96Z\"/></g><g data-part=\"wink-open\" opacity=\"0\"><path fill=\"#22204F\" d=\"M65.3 43.9C67.1 43.5 68.3 45.1 68.6 47.5C69 50 68.4 52.8 66.5 53.1C64.5 53.4 63.6 51.3 63.3 48.7C63.1 46.4 63.5 44.3 65.3 43.9Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-winking-head 3.5s cubic-bezier(.4,0,.23,1) .19s infinite}{S} [data-part=\"wink\"]{transform-origin:center;animation:avatar-winking-wink 3.5s cubic-bezier(.4,0,.23,1) .19s infinite}{S} [data-part=\"wink-open\"]{transform-origin:center;animation:avatar-winking-wink-open 3.5s cubic-bezier(.4,0,.23,1) .19s infinite}{S} [data-part=\"eye-open\"]{transform-origin:center;animation:avatar-winking-eye-open 3.5s cubic-bezier(.4,0,.23,1) .19s infinite}{S} [data-part=\"mouth\"]{transform-origin:center;animation:avatar-winking-mouth 3.5s cubic-bezier(.4,0,.23,1) .19s infinite}", "@keyframes avatar-winking-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.1667%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}20%{transform:translate(0px,-.5px) rotate(-2.2deg) scale(1,1);opacity:1}25.8333%{transform:translate(0px,-.8px) rotate(5deg) scale(1,.985);opacity:1}31.0417%{transform:translate(0px,0px) rotate(2.5deg) scale(1,1);opacity:1}38.125%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-winking-wink{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.9167%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}15.625%{transform:translate(0px,0px) rotate(0deg) scale(.54,.2);opacity:1}16.6667%{transform:translate(0px,0px) rotate(0deg) scale(.4,.18);opacity:0}23.3333%{transform:translate(0px,0px) rotate(0deg) scale(.4,.18);opacity:0}24.7917%{transform:translate(0px,.4px) rotate(0deg) scale(.73,.43);opacity:1}26.4583%{transform:translate(0px,.7px) rotate(-6deg) scale(.92,.79);opacity:1}31.25%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-winking-wink-open{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:0}12.9167%{transform:translate(0px,0px) rotate(0deg) scale(1,.18);opacity:0}15.625%{transform:translate(0px,0px) rotate(0deg) scale(1,.18);opacity:0}16.875%{transform:translate(0px,0px) rotate(0deg) scale(1,.68);opacity:1}18.3333%{transform:translate(0px,0px) rotate(0deg) scale(1,1.02);opacity:1}22.0833%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}23.5417%{transform:translate(0px,0px) rotate(0deg) scale(1,.25);opacity:1}24.375%{transform:translate(0px,0px) rotate(0deg) scale(1,.18);opacity:0}}@keyframes avatar-winking-eye-open{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}61.25%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}62.75%{transform:translate(0px,0px) rotate(0deg) scale(1,.22);opacity:1}63.5417%{transform:translate(0px,0px) rotate(0deg) scale(1,.22);opacity:1;animation-timing-function:cubic-bezier(.2,.76,.32,1)}65.9375%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-winking-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}19.1667%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}25.8333%{transform:translate(0px,-.55px) rotate(-3deg) scale(1.15,1.25);opacity:1}31.6667%{transform:translate(0px,0px) rotate(-1deg) scale(1.05,1);opacity:1}37.5%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "sparkling": ("<g data-part=\"head\"> <path fill=\"#F2B562\" d=\"M49.11 9.56C55.20 9.06 62.03 9.56 67.63 11.77C73.22 13.98 78.66 18.25 82.71 22.81C86.75 27.37 90.18 33.29 91.90 39.13C93.62 44.97 94.14 51.90 93.01 57.84C91.89 63.78 88.94 70.04 85.16 74.76C81.38 79.47 75.81 83.47 70.32 86.13C64.82 88.79 58.30 90.39 52.20 90.69C46.10 90.99 39.45 90.03 33.71 87.93C27.96 85.83 22.06 82.36 17.76 78.08C13.46 73.79 9.47 67.96 7.91 62.22C6.35 56.48 6.89 49.52 8.40 43.64C9.91 37.77 13.20 31.79 16.98 26.98C20.76 22.17 25.73 17.68 31.08 14.78C36.44 11.88 43.02 10.06 49.11 9.56Z\"/> <g data-part=\"face\"><g transform=\"translate(-5.693 -5.863) scale(1.12)\"><g data-part=\"left-diamond\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M31.97 31.12C32.54 31.01 33.42 32.14 33.92 32.89C34.43 33.64 34.52 34.79 35 35.63C35.48 36.47 36.12 37.25 36.8 37.94C37.48 38.62 38.68 39 39.11 39.74C39.54 40.48 39.73 41.68 39.36 42.39C39.00 43.11 37.69 43.43 36.92 44.02C36.14 44.61 35.38 45.25 34.7 45.95C34.02 46.65 33.37 47.4 32.83 48.21C32.30 49.03 32.09 50.51 31.47 50.83C30.86 51.15 29.72 50.71 29.16 50.13C28.59 49.56 28.5 48.28 28.07 47.41C27.63 46.53 27.13 45.67 26.54 44.90C25.95 44.12 25.23 43.41 24.52 42.74C23.81 42.08 22.44 41.61 22.27 40.90C22.10 40.2 22.83 39.08 23.49 38.50C24.15 37.92 25.34 37.84 26.22 37.40C27.09 36.97 28.02 36.53 28.73 35.89C29.44 35.25 29.94 34.35 30.48 33.56C31.02 32.76 31.4 31.24 31.97 31.12ZM31.83 37.24C31.08 37.22 30.19 38.34 29.44 38.94C28.68 39.53 27.39 40.09 27.29 40.80C27.19 41.52 28.26 42.45 28.83 43.22C29.41 44 30.04 45.38 30.73 45.46C31.42 45.54 32.25 44.35 32.97 43.70C33.68 43.05 34.86 42.33 35.02 41.56C35.18 40.78 34.46 39.77 33.93 39.05C33.40 38.33 32.58 37.26 31.83 37.24Z\"/></g><g data-part=\"right-diamond\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M63.84 31.69C64.51 31.6 65.37 32.63 65.91 33.36C66.45 34.09 66.55 35.26 67.08 36.07C67.61 36.88 68.3 37.66 69.08 38.21C69.87 38.76 71.2 38.73 71.79 39.36C72.38 39.98 72.86 41.23 72.63 41.98C72.40 42.72 71.16 43.23 70.4 43.83C69.63 44.44 68.79 44.96 68.05 45.61C67.31 46.25 66.58 46.95 65.95 47.71C65.32 48.46 64.85 49.34 64.3 50.13C63.74 50.93 63.29 52.32 62.63 52.46C61.96 52.61 60.88 51.7 60.31 51.00C59.74 50.3 59.66 49.14 59.22 48.26C58.78 47.39 58.27 46.53 57.67 45.76C57.06 44.99 56.29 44.31 55.59 43.64C54.89 42.96 53.53 42.38 53.47 41.71C53.41 41.05 54.54 40.27 55.23 39.63C55.91 38.99 56.8 38.46 57.58 37.87C58.36 37.28 59.2 36.75 59.92 36.09C60.64 35.43 61.25 34.63 61.9 33.90C62.55 33.16 63.17 31.78 63.84 31.69ZM63.52 37.43C62.74 37.39 61.95 38.76 61.15 39.42C60.35 40.08 58.85 40.64 58.72 41.39C58.59 42.13 59.76 43.08 60.37 43.88C60.99 44.68 61.67 46.12 62.41 46.18C63.16 46.25 64.06 44.97 64.83 44.27C65.61 43.58 66.91 42.8 67.07 42.03C67.23 41.25 66.4 40.39 65.8 39.62C65.21 38.85 64.29 37.46 63.52 37.43Z\"/></g><g data-part=\"nose\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M46.20 37.38C46.67 37.15 47.83 37.97 48.27 38.65C48.71 39.33 48.85 40.53 48.86 41.46C48.86 42.4 48.64 43.41 48.3 44.27C47.96 45.14 46.86 45.87 46.82 46.67C46.77 47.46 48.23 48.52 48.04 49.05C47.85 49.57 46.39 50.02 45.66 49.81C44.93 49.61 43.97 48.6 43.65 47.82C43.34 47.04 43.45 45.96 43.76 45.12C44.06 44.29 45.2 43.66 45.48 42.81C45.76 41.96 45.33 40.93 45.45 40.03C45.57 39.12 45.73 37.61 46.2 37.38Z\"/></g><g data-part=\"mouth\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M38.23 53.89C38.95 53.41 40.24 53.73 41.26 53.70C42.27 53.67 43.29 53.7 44.3 53.70C45.32 53.7 46.34 53.63 47.35 53.70C48.35 53.77 49.31 54.03 50.31 54.13C51.31 54.22 52.32 54.24 53.34 54.27C54.35 54.29 55.61 53.93 56.38 54.28C57.15 54.63 57.79 55.54 57.96 56.38C58.13 57.22 57.67 58.37 57.39 59.33C57.12 60.28 56.85 61.32 56.31 62.13C55.77 62.93 54.94 63.54 54.15 64.14C53.36 64.74 52.47 65.31 51.57 65.71C50.66 66.12 49.68 66.42 48.7 66.60C47.72 66.78 46.67 66.86 45.68 66.79C44.69 66.72 43.66 66.55 42.74 66.20C41.82 65.84 40.95 65.28 40.18 64.65C39.41 64.02 38.61 63.26 38.13 62.41C37.65 61.56 37.47 60.51 37.28 59.53C37.08 58.56 36.8 57.5 36.96 56.56C37.12 55.62 37.52 54.36 38.23 53.89Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-sparkling-head 3.76s cubic-bezier(.4,0,.23,1) .21s infinite}{S} [data-part=\"left-diamond\"]{transform-origin:center;animation:avatar-sparkling-left-diamond 3.76s cubic-bezier(.4,0,.23,1) .21s infinite}{S} [data-part=\"right-diamond\"]{transform-origin:center;animation:avatar-sparkling-right-diamond 3.76s cubic-bezier(.4,0,.23,1) .21s infinite}{S} [data-part=\"mouth\"]{transform-origin:center;animation:avatar-sparkling-mouth 3.76s cubic-bezier(.4,0,.23,1) .21s infinite}", "@keyframes avatar-sparkling-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.8411%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}17.3832%{transform:translate(0px,-2px) rotate(-1.7deg) scale(.978,1.025);opacity:1}24.2991%{transform:translate(0px,.9px) rotate(1.25deg) scale(1.015,.972);opacity:1}31.9626%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-sparkling-left-diamond{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.215%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.3925%{transform:translate(-.55px,-1.2px) rotate(-11deg) scale(1.13,1.26);opacity:1}17.1963%{transform:translate(0px,0px) rotate(5deg) scale(.93,.85);opacity:1}21.1215%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-sparkling-right-diamond{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.7664%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}18.1308%{transform:translate(.65px,-1.15px) rotate(13deg) scale(1.16,1.24);opacity:1}20.9346%{transform:translate(0px,0px) rotate(-4deg) scale(.92,.87);opacity:1}25.2336%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-sparkling-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.5234%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}18.5047%{transform:translate(0px,.25px) rotate(0deg) scale(1.02,1.26);opacity:1}24.8598%{transform:translate(0px,0px) rotate(0deg) scale(.92,.83);opacity:1}30.8411%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "starry-grin": ("<g data-part=\"head\"> <path fill=\"#F2B562\" d=\"M48.54 7.28C54.75 6.81 61.72 7.99 67.47 10.38C73.22 12.76 78.92 16.91 83.05 21.59C87.17 26.28 90.60 32.45 92.21 38.47C93.82 44.49 93.93 51.58 92.73 57.72C91.52 63.87 88.67 70.30 84.97 75.35C81.28 80.41 76.04 85.13 70.55 88.07C65.07 91.00 58.29 92.60 52.04 92.97C45.79 93.34 38.86 92.51 33.03 90.29C27.20 88.08 21.25 84.25 17.07 79.67C12.90 75.09 9.47 68.84 7.96 62.84C6.46 56.84 6.69 49.77 8.04 43.66C9.38 37.54 12.35 31.22 16.05 26.15C19.75 21.07 24.85 16.35 30.26 13.21C35.68 10.06 42.34 7.75 48.54 7.28Z\"/> <g data-part=\"face\"><g transform=\"translate(-3.341 -2.437) scale(1.06)\"><g data-part=\"left-star\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M34.82 23.15C35.57 22.9 36.78 23.39 37.42 23.99C38.07 24.58 38.02 26.05 38.68 26.72C39.33 27.39 40.48 27.57 41.38 28.01C42.27 28.44 43.78 28.68 44.06 29.33C44.34 29.98 43.58 31.12 43.05 31.90C42.53 32.69 41.23 33.24 40.89 34.07C40.56 34.9 40.94 35.91 41.03 36.87C41.12 37.83 41.75 39.13 41.43 39.84C41.11 40.56 39.95 41.11 39.09 41.18C38.22 41.25 37.18 40.49 36.23 40.26C35.29 40.03 34.31 39.63 33.4 39.81C32.50 40 31.68 41.05 30.8 41.37C29.91 41.69 28.76 42.13 28.09 41.74C27.42 41.36 26.9 39.99 26.79 39.06C26.69 38.12 27.58 37 27.48 36.13C27.37 35.25 26.75 34.54 26.16 33.81C25.57 33.08 24.1 32.5 23.96 31.75C23.83 31.01 24.6 29.78 25.34 29.35C26.07 28.92 27.42 29.4 28.38 29.17C29.34 28.93 30.34 28.53 31.1 27.92C31.86 27.31 32.32 26.3 32.94 25.51C33.56 24.72 34.07 23.41 34.82 23.15Z\"/></g><g data-part=\"right-star\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M67.26 24.86C68.06 24.52 69.31 24.79 70.16 25.20C71.01 25.61 71.49 26.94 72.37 27.32C73.25 27.71 74.46 27.3 75.41 27.52C76.36 27.73 77.77 27.99 78.09 28.61C78.41 29.22 77.82 30.41 77.33 31.20C76.85 32 75.64 32.54 75.16 33.37C74.69 34.21 74.5 35.26 74.47 36.23C74.45 37.2 75.14 38.28 75.04 39.20C74.94 40.12 74.55 41.37 73.9 41.75C73.24 42.13 72.01 41.77 71.1 41.49C70.19 41.21 69.34 40.1 68.45 40.07C67.56 40.03 66.64 40.95 65.74 41.27C64.85 41.59 63.7 42.3 63.07 41.97C62.44 41.65 62.11 40.26 61.95 39.31C61.79 38.35 62.34 37.16 62.12 36.26C61.91 35.36 61.23 34.67 60.64 33.89C60.06 33.12 58.76 32.39 58.63 31.61C58.50 30.84 59.16 29.75 59.86 29.26C60.56 28.77 61.91 29 62.83 28.66C63.74 28.32 64.63 27.86 65.37 27.22C66.11 26.59 66.46 25.2 67.26 24.86Z\"/></g><g data-part=\"nose\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M51.32 27.71C51.88 27.38 53.44 27.89 53.88 28.53C54.32 29.17 54.03 30.55 53.98 31.54C53.94 32.54 54 33.64 53.61 34.50C53.22 35.35 52.21 35.91 51.62 36.66C51.04 37.41 50.11 38.19 50.09 39.00C50.08 39.8 51.71 40.84 51.54 41.48C51.37 42.12 49.87 42.93 49.08 42.85C48.29 42.77 47.27 41.8 46.78 41.01C46.29 40.22 46.02 39.05 46.14 38.12C46.26 37.2 46.94 36.25 47.52 35.44C48.10 34.63 49.12 34.1 49.63 33.27C50.14 32.44 50.29 31.39 50.57 30.47C50.85 29.54 50.77 28.03 51.32 27.71Z\"/></g><g data-part=\"mouth\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M84.33 35.10C84.93 34.79 86.44 35.27 86.88 35.90C87.32 36.53 87.07 37.9 86.99 38.88C86.91 39.86 86.52 40.8 86.43 41.78C86.33 42.76 86.43 43.78 86.43 44.78C86.43 45.78 86.42 46.78 86.43 47.78C86.43 48.77 86.36 49.79 86.47 50.77C86.57 51.75 86.87 52.7 87.04 53.67C87.22 54.63 87.83 55.92 87.5 56.56C87.16 57.21 85.69 57.8 85.05 57.54C84.40 57.29 83.94 55.95 83.6 55.05C83.26 54.15 83.41 52.9 83.02 52.15C82.63 51.41 82 50.63 81.26 50.60C80.52 50.56 79.48 51.49 78.59 51.93C77.69 52.38 76.81 52.85 75.9 53.26C75.00 53.66 74.08 54.03 73.15 54.38C72.23 54.74 71.29 55.06 70.35 55.38C69.41 55.71 68.48 56.04 67.53 56.32C66.58 56.61 65.63 56.85 64.67 57.08C63.71 57.3 62.74 57.49 61.77 57.68C60.80 57.87 59.85 58.13 58.87 58.22C57.89 58.32 56.87 58.25 55.87 58.25C54.88 58.26 53.88 58.25 52.88 58.25C51.88 58.25 50.88 58.26 49.88 58.25C48.88 58.25 47.86 58.32 46.88 58.23C45.90 58.13 44.94 57.89 43.98 57.68C43.02 57.47 42.06 57.23 41.11 56.95C40.17 56.66 39.23 56.34 38.3 55.97C37.38 55.61 36.48 55.18 35.58 54.75C34.68 54.33 33.78 53.89 32.91 53.41C32.04 52.92 31.03 52.52 30.37 51.86C29.71 51.2 28.84 50.07 28.97 49.43C29.10 48.8 30.38 48.03 31.17 48.05C31.96 48.07 32.87 49.05 33.72 49.56C34.57 50.06 35.38 50.65 36.27 51.09C37.15 51.53 38.1 51.85 39.03 52.19C39.96 52.53 40.9 52.86 41.84 53.15C42.79 53.43 43.75 53.7 44.71 53.89C45.68 54.08 46.67 54.15 47.64 54.31C48.61 54.47 49.55 54.75 50.54 54.84C51.52 54.93 52.53 54.84 53.53 54.84C54.53 54.84 55.55 54.93 56.53 54.84C57.51 54.74 58.46 54.46 59.43 54.27C60.39 54.08 61.36 53.91 62.33 53.72C63.29 53.53 64.26 53.34 65.22 53.11C66.18 52.88 67.15 52.66 68.08 52.35C69.02 52.04 69.93 51.63 70.85 51.26C71.77 50.89 72.7 50.53 73.61 50.16C74.53 49.79 75.46 49.44 76.37 49.03C77.27 48.62 78.18 48.19 79.05 47.71C79.92 47.23 80.93 46.83 81.59 46.17C82.25 45.5 82.77 44.64 83.01 43.73C83.24 42.83 82.96 41.72 83.01 40.73C83.06 39.74 83.06 38.72 83.28 37.78C83.50 36.84 83.74 35.42 84.33 35.10Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-starry-grin-head 4.17s cubic-bezier(.4,0,.23,1) .83s infinite}{S} [data-part=\"left-star\"]{transform-origin:center;animation:avatar-starry-grin-left-star 4.17s cubic-bezier(.4,0,.23,1) .83s infinite}{S} [data-part=\"right-star\"]{transform-origin:center;animation:avatar-starry-grin-right-star 4.17s cubic-bezier(.4,0,.23,1) .83s infinite}{S} [data-part=\"mouth\"]{transform-origin:right center;animation:avatar-starry-grin-mouth 4.17s cubic-bezier(.4,0,.23,1) .83s infinite}", "@keyframes avatar-starry-grin-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.4839%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.3548%{transform:translate(0px,-2.4px) rotate(4.6deg) scale(1,1.02);opacity:1}18.0645%{transform:translate(0px,1.25px) rotate(-2.9deg) scale(1.02,.974);opacity:1}21.4516%{transform:translate(0px,-.9px) rotate(2.5deg) scale(1,1);opacity:1}26.7742%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-starry-grin-left-star{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.6452%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.1935%{transform:translate(0px,-1px) rotate(14deg) scale(1.12,1.12);opacity:1}18.2258%{transform:translate(0px,0px) rotate(-8deg) scale(.95,.95);opacity:1}23.2258%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-starry-grin-right-star{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.129%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}15.1613%{transform:translate(0px,-.6px) rotate(-13deg) scale(1.1,1.11);opacity:1}18.7097%{transform:translate(0px,0px) rotate(6deg) scale(1,1);opacity:1}23.7097%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-starry-grin-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.9677%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}15.1613%{transform:translate(-1.05px,1.4px) rotate(-2.6deg) scale(1.015,1.21);opacity:1}18.871%{transform:translate(-.65px,0px) rotate(1.4deg) scale(1,.87);opacity:1}21.7742%{transform:translate(-.32px,0px) rotate(0deg) scale(1,1.09);opacity:1}26.6129%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "smirking": ("<g data-part=\"head\"> <path fill=\"#F2B562\" d=\"M44.93 6.83C51.12 6.11 58.23 7.18 64.04 9.49C69.85 11.80 75.42 16.11 79.80 20.70C84.18 25.28 88.06 31.08 90.33 36.98C92.60 42.88 93.96 49.89 93.40 56.09C92.84 62.29 90.45 69.03 86.96 74.19C83.47 79.36 77.96 83.89 72.47 87.06C66.99 90.24 60.35 92.41 54.05 93.23C47.75 94.05 40.67 93.85 34.67 92.00C28.67 90.16 22.41 86.61 18.04 82.16C13.67 77.72 10.31 71.35 8.47 65.33C6.63 59.30 6.19 52.27 7.02 46.01C7.84 39.74 10.13 33.11 13.44 27.74C16.75 22.37 21.63 17.28 26.88 13.80C32.13 10.31 38.74 7.55 44.93 6.83Z\"/> <g data-part=\"face\"><g transform=\"translate(-6.882 -7.392) scale(1.14)\"><g data-part=\"lid-left\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.5\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M31.1 47.5C33.5 44.3 37.5 43.2 41 45.1M34.8 46.6L35.8 49.6\"/></g><g data-part=\"lid-right\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.5\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M55.7 43.4Q59.9 39 66.9 41.1M59.2 42.5L60.1 45.5\"/></g><g data-part=\"nose\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.8\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M48 43C48.5 45.3 49.1 48.8 47.8 50.6C46.8 52 43.7 53.2 45.1 56Q45.8 57.6 48.9 57.5\"/></g><g data-part=\"mouth\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.7\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M48.3 64.9C55.3 63.1 65.2 60.3 65.8 54Q65.9 52.7 65.7 51.4\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-smirking-head 4.27s cubic-bezier(.4,0,.23,1) .32s infinite}{S} [data-part=\"lid-left\"]{transform-origin:center;animation:avatar-smirking-lid-left 4.27s cubic-bezier(.4,0,.23,1) .32s infinite}{S} [data-part=\"lid-right\"]{transform-origin:center;animation:avatar-smirking-lid-right 4.27s cubic-bezier(.4,0,.23,1) .32s infinite}{S} [data-part=\"mouth\"]{transform-origin:left bottom;animation:avatar-smirking-mouth 4.27s cubic-bezier(.4,0,.23,1) .32s infinite}", "@keyframes avatar-smirking-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.4688%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}17.6562%{transform:translate(.8px,-.6px) rotate(-4.6deg) scale(1,1);opacity:1}28.4375%{transform:translate(0px,0px) rotate(-4.3deg) scale(1,1);opacity:1}37.8125%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-smirking-lid-left{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.3125%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.1875%{transform:translate(1.35px,0px) rotate(0deg) scale(1,.6);opacity:1}15%{transform:translate(1.4px,0px) rotate(0deg) scale(1,1);opacity:1}24.2188%{transform:translate(1.35px,0px) rotate(0deg) scale(1,1);opacity:1}30.3125%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-smirking-lid-right{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.4688%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}13.75%{transform:translate(1.2px,-1.5px) rotate(5deg) scale(1,1);opacity:1}24.2188%{transform:translate(1.2px,-1.5px) rotate(5deg) scale(1,1);opacity:1}31.0938%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-smirking-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.6562%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}19.8438%{transform:translate(0px,-.45px) rotate(-10deg) scale(1.08,1.15);opacity:1}27.8125%{transform:translate(0px,-.55px) rotate(-9deg) scale(1.07,1.14);opacity:1}35.3125%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "blissful": ("<g data-part=\"head\"> <path fill=\"#F2B562\" d=\"M43.57 9.85C49.52 9.00 56.22 9.68 62.02 11.38C67.83 13.08 73.77 16.17 78.40 20.04C83.03 23.91 87.30 29.18 89.81 34.62C92.31 40.05 93.97 46.80 93.44 52.66C92.92 58.52 89.87 64.64 86.65 69.78C83.43 74.91 79.05 80.05 74.11 83.48C69.18 86.90 62.94 89.55 57.03 90.34C51.12 91.12 44.40 90.05 38.64 88.18C32.89 86.30 27.23 82.92 22.48 79.10C17.73 75.28 12.73 70.56 10.14 65.26C7.56 59.97 6.35 53.17 6.96 47.31C7.56 41.45 10.55 35.25 13.78 30.12C17.01 24.98 21.36 19.87 26.33 16.49C31.29 13.11 37.62 10.70 43.57 9.85Z\"/> <g data-part=\"face\"><g transform=\"translate(-6.922 -6.883) scale(1.14)\"><g data-part=\"nose\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M49.07 39.31C49.65 38.97 51.37 39.49 51.81 40.12C52.24 40.74 51.8 42.06 51.67 43.04C51.54 44.02 51.22 45.01 51.03 46.01C50.84 47 51.01 48.32 50.52 49.01C50.03 49.7 48.81 50.35 48.1 50.15C47.39 49.94 46.4 48.64 46.24 47.76C46.08 46.89 46.78 45.84 47.12 44.90C47.47 43.97 48 43.09 48.33 42.16C48.65 41.22 48.49 39.65 49.07 39.31Z\"/></g><g data-part=\"eyes\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M37.36 40.42C38.28 40.25 39.75 40.31 40.21 40.77C40.66 41.23 40.54 42.56 40.09 43.19C39.63 43.82 38.35 44.08 37.49 44.57C36.63 45.06 35.71 45.51 34.93 46.12C34.15 46.73 33.62 47.88 32.78 48.24C31.95 48.6 30.38 48.72 29.92 48.27C29.47 47.83 29.67 46.34 30.06 45.56C30.45 44.77 31.49 44.17 32.26 43.55C33.02 42.92 33.82 42.31 34.67 41.79C35.52 41.27 36.44 40.59 37.36 40.42ZM61.33 40.43C61.93 40.2 63.02 41.04 63.82 41.52C64.62 42 65.47 42.62 66.15 43.30C66.84 43.99 67.38 44.83 67.93 45.64C68.48 46.44 69.35 47.27 69.47 48.12C69.58 48.96 69.16 50.49 68.61 50.71C68.06 50.92 66.87 50.04 66.16 49.44C65.46 48.84 65.03 47.84 64.38 47.10C63.74 46.37 62.98 45.71 62.29 45.01C61.60 44.3 60.39 43.64 60.23 42.87C60.07 42.11 60.73 40.65 61.33 40.43Z\"/></g><g data-part=\"mouth\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M59.10 49.91C59.78 49.85 60.92 50.82 61.11 51.53C61.30 52.25 60.73 53.43 60.24 54.22C59.75 55 58.95 55.69 58.17 56.24C57.39 56.79 56.45 57.13 55.57 57.53C54.70 57.92 53.83 58.36 52.92 58.62C52.01 58.89 51.04 59.09 50.11 59.10C49.17 59.12 48.24 58.88 47.31 58.73C46.37 58.57 45.4 58.45 44.51 58.16C43.61 57.87 42.46 57.59 41.92 56.96C41.38 56.33 40.94 54.87 41.27 54.36C41.59 53.85 42.98 53.8 43.86 53.90C44.74 54 45.62 54.72 46.54 54.95C47.46 55.18 48.44 55.32 49.38 55.30C50.32 55.27 51.26 55.03 52.18 54.80C53.11 54.58 54.12 54.41 54.92 53.93C55.73 53.45 56.31 52.58 57 51.91C57.70 51.24 58.41 49.97 59.1 49.91Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-blissful-head 4.48s cubic-bezier(.4,0,.23,1) 1.05s infinite}{S} [data-part=\"eyes\"]{transform-origin:center;animation:avatar-blissful-eyes 4.48s cubic-bezier(.4,0,.23,1) 1.05s infinite}{S} [data-part=\"mouth\"]{transform-origin:center;animation:avatar-blissful-mouth 4.48s cubic-bezier(.4,0,.23,1) 1.05s infinite}", "@keyframes avatar-blissful-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}8.4672%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}22.0438%{transform:translate(0px,-2.2px) rotate(3deg) scale(.985,1.026);opacity:1}35.3285%{transform:translate(0px,.8px) rotate(-1.1deg) scale(1.019,.982);opacity:1}46.2774%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-blissful-eyes{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.073%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}22.6277%{transform:translate(0px,-.9px) rotate(0deg) scale(.96,1.16);opacity:1}32.7007%{transform:translate(0px,.75px) rotate(0deg) scale(1.02,.53);opacity:1}36.7883%{transform:translate(0px,.5px) rotate(0deg) scale(1,.62);opacity:1}44.3796%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-blissful-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.3869%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}22.9197%{transform:translate(0px,.25px) rotate(0deg) scale(1.12,1.2);opacity:1}36.0584%{transform:translate(0px,0px) rotate(0deg) scale(.96,.89);opacity:1}45.4015%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "beaming": ("<g data-part=\"head\"> <path fill=\"#F2B562\" d=\"M45.49 9.63C51.63 8.75 58.58 8.80 64.46 10.56C70.33 12.32 76.16 16.06 80.74 20.21C85.31 24.35 89.89 29.77 91.90 35.46C93.91 41.14 93.75 48.19 92.78 54.30C91.81 60.41 89.45 66.93 86.10 72.10C82.76 77.26 77.96 82.21 72.70 85.29C67.44 88.38 60.73 89.97 54.55 90.60C48.36 91.22 41.66 90.52 35.59 89.03C29.52 87.54 22.70 85.57 18.13 81.67C13.56 77.76 9.98 71.42 8.17 65.61C6.37 59.79 6.32 52.85 7.29 46.76C8.27 40.67 10.64 34.20 14.03 29.05C17.41 23.91 22.37 19.11 27.61 15.87C32.86 12.63 39.35 10.52 45.49 9.63Z\"/> <g data-part=\"face\"><g transform=\"translate(-5.112 -4.664) scale(1.1)\"><g data-part=\"nose\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M49.34 35.90C49.88 35.58 51.41 36.14 51.94 36.78C52.47 37.42 52.43 38.73 52.52 39.74C52.61 40.75 52.81 41.91 52.49 42.82C52.17 43.73 51.25 44.4 50.61 45.18C49.97 45.97 49.14 46.68 48.65 47.51C48.15 48.34 48.22 49.92 47.64 50.17C47.06 50.42 45.64 49.69 45.17 49.01C44.70 48.32 44.58 46.94 44.83 46.05C45.09 45.16 45.99 44.39 46.68 43.67C47.38 42.94 48.64 42.5 48.98 41.68C49.32 40.85 48.66 39.67 48.72 38.70C48.78 37.74 48.81 36.22 49.34 35.90Z\"/></g><g data-part=\"eyes\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M30.85 37.57C31.78 37.36 32.78 37.4 33.74 37.39C34.71 37.39 35.77 37.26 36.64 37.57C37.51 37.88 38.3 38.6 38.98 39.26C39.65 39.91 40.72 40.82 40.71 41.51C40.69 42.21 39.6 43.37 38.9 43.43C38.21 43.48 37.35 42.28 36.51 41.84C35.67 41.4 34.75 40.86 33.84 40.79C32.93 40.71 31.92 41.02 31.06 41.39C30.20 41.77 29.46 42.48 28.68 43.02C27.90 43.57 27.07 44.66 26.38 44.66C25.68 44.65 24.58 43.66 24.52 42.99C24.46 42.32 25.43 41.35 26.04 40.63C26.64 39.9 27.36 39.15 28.16 38.64C28.96 38.13 29.92 37.78 30.85 37.57ZM63.34 39.81C64.26 39.56 65.29 39.66 66.27 39.64C67.25 39.61 68.26 39.51 69.22 39.64C70.18 39.77 71.15 40.04 72.03 40.42C72.91 40.81 73.75 41.36 74.53 41.95C75.30 42.53 76.23 43.16 76.69 43.93C77.15 44.69 77.62 45.95 77.28 46.52C76.94 47.09 75.47 47.53 74.67 47.34C73.88 47.14 73.28 45.95 72.52 45.34C71.76 44.74 71 44.08 70.12 43.69C69.25 43.3 68.24 43.06 67.29 43.02C66.34 42.98 65.35 43.37 64.43 43.46C63.50 43.54 62.34 43.91 61.74 43.53C61.14 43.15 60.54 41.78 60.81 41.16C61.08 40.54 62.43 40.07 63.34 39.81Z\"/></g><g data-part=\"smile\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M26.93 50.46C27.54 50.07 28.91 50.3 29.87 50.44C30.83 50.57 31.74 51.02 32.68 51.27C33.63 51.52 34.59 51.75 35.55 51.94C36.51 52.14 37.47 52.29 38.44 52.44C39.41 52.59 40.38 52.72 41.36 52.82C42.33 52.93 43.32 52.95 44.29 53.08C45.26 53.22 46.2 53.55 47.17 53.64C48.15 53.73 49.17 53.59 50.15 53.64C51.14 53.69 52.11 53.83 53.08 53.92C54.06 54.02 55.03 54.16 56.01 54.20C57.00 54.25 58 54.2 58.99 54.20C59.98 54.2 60.99 54.29 61.97 54.20C62.95 54.11 63.88 53.74 64.85 53.65C65.83 53.55 66.85 53.71 67.83 53.64C68.81 53.57 69.75 53.32 70.73 53.23C71.71 53.13 72.74 52.98 73.69 53.08C74.64 53.18 76.09 53.27 76.42 53.81C76.74 54.35 76.25 55.8 75.64 56.34C75.03 56.87 73.75 56.88 72.77 56.99C71.80 57.1 70.77 56.91 69.79 57.00C68.82 57.1 67.89 57.47 66.91 57.56C65.94 57.65 64.93 57.56 63.93 57.56C62.94 57.56 61.95 57.56 60.95 57.56C59.96 57.56 58.97 57.56 57.97 57.56C56.98 57.56 55.99 57.56 54.99 57.56C54.00 57.56 53.01 57.56 52.02 57.56C51.02 57.56 50.01 57.65 49.04 57.56C48.06 57.48 47.13 57.13 46.15 57.04C45.18 56.94 44.15 57.07 43.18 56.97C42.20 56.87 41.25 56.62 40.29 56.44C39.33 56.26 38.37 56.08 37.41 55.89C36.45 55.7 35.49 55.51 34.53 55.33C33.57 55.14 32.61 54.96 31.65 54.76C30.69 54.57 29.68 54.51 28.77 54.18C27.86 53.86 26.51 53.43 26.2 52.81C25.89 52.19 26.32 50.86 26.93 50.46Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-beaming-head 3.94s cubic-bezier(.4,0,.23,1) .04s infinite}{S} [data-part=\"eyes\"]{transform-origin:center;animation:avatar-beaming-eyes 3.94s cubic-bezier(.4,0,.23,1) .04s infinite}{S} [data-part=\"smile\"]{transform-origin:center bottom;animation:avatar-beaming-smile 3.94s cubic-bezier(.4,0,.23,1) .04s infinite}", "@keyframes avatar-beaming-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.5874%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}18.1818%{transform:translate(0px,-2.25px) rotate(1.6deg) scale(1.026,.979);opacity:1}27.4476%{transform:translate(0px,-1.75px) rotate(1deg) scale(1,1);opacity:1}37.0629%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-beaming-eyes{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}13.1119%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}18.8811%{transform:translate(0px,-1.6px) rotate(0deg) scale(1.05,1.2);opacity:1}26.049%{transform:translate(0px,-1.1px) rotate(0deg) scale(1,1.13);opacity:1}35.1399%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-beaming-smile{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.2378%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}18.8811%{transform:translate(0px,-.48px) rotate(0deg) scale(1.155,1.52);opacity:1}26.049%{transform:translate(0px,-.38px) rotate(0deg) scale(1.12,1.32);opacity:1}34.2657%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "laughing-tear": ("<g data-part=\"head\"> <path fill=\"#F2B562\" d=\"M50.24 6.60C56.24 6.28 62.76 6.66 68.39 8.49C74.02 10.33 80.02 13.40 84.00 17.61C87.97 21.83 90.72 28.04 92.25 33.78C93.77 39.51 93.88 46.06 93.15 52.02C92.41 57.98 90.63 64.24 87.85 69.53C85.07 74.82 81.07 79.99 76.48 83.76C71.89 87.53 66.04 90.59 60.31 92.16C54.58 93.73 47.93 94.20 42.12 93.17C36.30 92.15 30.25 89.46 25.40 86.03C20.56 82.60 16.09 77.71 13.06 72.60C10.03 67.49 7.90 61.26 7.21 55.37C6.51 49.47 7.13 42.90 8.89 37.23C10.65 31.55 13.87 25.78 17.79 21.31C21.70 16.85 26.97 12.90 32.38 10.45C37.79 7.99 44.24 6.93 50.24 6.60Z\"/> <g data-part=\"face\"><g transform=\"translate(-7.231 -8.153) scale(1.14)\"><g data-part=\"nose\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M52.92 47.17C53.46 47.04 54.57 48.07 54.91 48.84C55.25 49.61 54.88 50.81 54.94 51.78C55.00 52.74 54.78 53.93 55.24 54.64C55.71 55.36 57.07 55.41 57.71 56.06C58.35 56.72 59 57.7 59.09 58.56C59.18 59.42 58.77 60.52 58.24 61.24C57.72 61.95 56.78 62.57 55.94 62.87C55.10 63.18 53.75 63.44 53.2 63.06C52.65 62.68 52.3 61.23 52.62 60.58C52.93 59.93 55 59.62 55.09 59.16C55.18 58.71 53.73 58.47 53.16 57.86C52.59 57.24 51.92 56.37 51.67 55.48C51.42 54.6 51.65 53.53 51.65 52.55C51.64 51.57 51.44 50.51 51.65 49.62C51.86 48.72 52.38 47.29 52.92 47.17Z\"/></g><g data-part=\"eyes\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M37.01 48.81C37.53 48.45 38.77 48.99 39.65 49.14C40.54 49.29 41.43 49.7 42.32 49.72C43.21 49.73 44.29 48.97 44.99 49.22C45.69 49.46 46.63 50.58 46.53 51.18C46.42 51.78 45.18 52.52 44.37 52.83C43.55 53.13 42.53 53.09 41.63 53.02C40.73 52.95 39.82 52.69 38.97 52.40C38.12 52.11 36.85 51.87 36.52 51.27C36.19 50.67 36.48 49.16 37.01 48.81ZM62.26 49.91C62.78 49.55 64.01 50.21 64.91 50.27C65.81 50.33 66.81 50.14 67.68 50.27C68.55 50.41 69.86 50.53 70.15 51.06C70.44 51.59 69.99 52.94 69.42 53.44C68.86 53.95 67.65 54.06 66.77 54.09C65.88 54.12 64.93 53.89 64.09 53.60C63.26 53.31 62.08 52.99 61.77 52.37C61.46 51.76 61.73 50.26 62.26 49.91Z\"/></g><g data-part=\"mouth\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M45.24 63.08C45.72 62.83 46.85 63.67 47.63 64.10C48.41 64.52 49.06 65.29 49.9 65.64C50.73 65.98 51.71 66.1 52.63 66.19C53.56 66.28 54.57 66.38 55.47 66.19C56.36 66 57.15 65.42 58 65.06C58.85 64.7 59.9 63.87 60.56 64.02C61.21 64.16 62.02 65.27 61.92 65.93C61.83 66.59 60.75 67.46 59.99 67.99C59.24 68.51 58.3 68.83 57.41 69.08C56.53 69.33 55.59 69.42 54.66 69.49C53.73 69.56 52.75 69.58 51.83 69.49C50.90 69.39 49.98 69.21 49.09 68.92C48.21 68.64 47.25 68.31 46.53 67.76C45.81 67.2 44.98 66.39 44.77 65.61C44.56 64.83 44.76 63.33 45.24 63.08Z\"/></g><g data-part=\"tear\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M34.6 54.8C33.6 54.9 31.7 58.2 30.6 61.6C29.8 64.1 31.1 66.4 33.4 66.7C36 67.1 38 65.1 37.9 62.5C37.9 59 36.7 54.3 34.6 54.8Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-laughing-tear-head 4.22s cubic-bezier(.4,0,.23,1) .27s infinite}{S} [data-part=\"eyes\"]{transform-origin:center;animation:avatar-laughing-tear-eyes 4.22s cubic-bezier(.4,0,.23,1) .27s infinite}{S} [data-part=\"mouth\"]{transform-origin:center;animation:avatar-laughing-tear-mouth 4.22s cubic-bezier(.4,0,.23,1) .27s infinite}{S} [data-part=\"tear\"]{transform-origin:center;animation:avatar-laughing-tear-tear 4.22s cubic-bezier(.4,0,.23,1) .27s infinite}", "@keyframes avatar-laughing-tear-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.1587%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}13.4921%{transform:translate(0px,-1.3px) rotate(-3deg) scale(.98,1.025);opacity:1}16.8254%{transform:translate(0px,.85px) rotate(2deg) scale(1.03,.966);opacity:1}19.5238%{transform:translate(0px,-1.3px) rotate(-2deg) scale(1,1.021);opacity:1}25.3968%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-laughing-tear-eyes{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}13.6508%{transform:translate(0px,.5px) rotate(0deg) scale(1,.61);opacity:1}16.6667%{transform:translate(0px,0px) rotate(0deg) scale(1,.83);opacity:1}19.6825%{transform:translate(0px,0px) rotate(0deg) scale(1,.57);opacity:1}24.4444%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-laughing-tear-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.3175%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.127%{transform:translate(0px,.25px) rotate(0deg) scale(1.16,1.5);opacity:1}16.8254%{transform:translate(0px,-.35px) rotate(0deg) scale(1,.86);opacity:1}19.6825%{transform:translate(0px,0px) rotate(0deg) scale(1.1,1.32);opacity:1}24.9206%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-laughing-tear-tear{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}13.3333%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}17.619%{transform:translate(-.38px,1.55px) rotate(-4deg) scale(1,1.12);opacity:1}23.4921%{transform:translate(-2px,10px) rotate(-10deg) scale(.88,.86);opacity:0}23.8095%{transform:translate(0px,-1.2px) rotate(0deg) scale(.8,.8);opacity:0}31.746%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "sunglasses": ("<g data-part=\"head\"> <path fill=\"#F2B562\" d=\"M45.50 7.12C51.73 6.52 58.68 7.57 64.59 9.70C70.50 11.83 76.52 15.48 80.96 19.89C85.40 24.31 89.21 30.27 91.23 36.19C93.25 42.10 93.85 49.14 93.08 55.37C92.30 61.60 89.99 68.31 86.59 73.56C83.19 78.80 78.02 83.59 72.65 86.84C67.29 90.09 60.63 92.40 54.40 93.03C48.17 93.67 41.16 92.79 35.27 90.67C29.38 88.54 23.47 84.75 19.08 80.29C14.69 75.84 10.97 69.84 8.92 63.92C6.88 57.99 6.09 50.97 6.82 44.74C7.55 38.52 9.89 31.83 13.29 26.59C16.68 21.34 21.82 16.51 27.19 13.27C32.56 10.02 39.26 7.71 45.50 7.12Z\"/> <g data-part=\"face\"><g transform=\"translate(-2.011 -2.303) scale(1.04)\"><g data-part=\"glasses\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M10.2 41.4L89.9 41.8L89.1 46.3L85.8 46.7L85.1 51.9L79.7 53L79.3 56.9L64.9 56.5L64.8 52.9L59.6 52L59.6 47.5L55.4 46.3L45.2 46.2L41.1 47.6L40.9 52L35.2 53.2L34.9 56.8L19.5 56.5L19.3 52.6L14.5 51.6L14.4 47.3L9.7 46.9Z\"/></g><g data-part=\"nose\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.7\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M49.5 41.7C50.3 44.4 51.6 46.7 49.8 48.1C47.9 49.7 45 50.3 45.1 52.4Q45.1 54.1 47.2 54.8\"/></g><g data-part=\"mouth\"><path fill=\"none\" stroke=\"#22204F\" stroke-width=\"3.85\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M40.6 63.6Q50.4 60.4 61.4 57.2C66.7 64.4 60.1 72.9 52.4 73.2C46.2 73.5 41.6 70.2 40.6 63.6Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-sunglasses-head 4.43s cubic-bezier(.4,0,.23,1) .11s infinite}{S} [data-part=\"glasses\"]{transform-origin:center;animation:avatar-sunglasses-glasses 4.43s cubic-bezier(.4,0,.23,1) .11s infinite}{S} [data-part=\"mouth\"]{transform-origin:left center;animation:avatar-sunglasses-mouth 4.43s cubic-bezier(.4,0,.23,1) .11s infinite}", "@keyframes avatar-sunglasses-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}9.9259%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.6667%{transform:translate(0px,1.8px) rotate(4deg) scale(1,.975);opacity:1}19.1111%{transform:translate(0px,-.55px) rotate(-2deg) scale(1,1.012);opacity:1}22.5185%{transform:translate(0px,0px) rotate(1deg) scale(1,1);opacity:1}28.1481%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-sunglasses-glasses{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.2222%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}13.9259%{transform:translate(.68px,1.12px) rotate(-1.2deg) scale(1,1);opacity:1}17.037%{transform:translate(0px,.25px) rotate(.7deg) scale(1,1);opacity:1}19.8519%{transform:translate(0px,.62px) rotate(0deg) scale(1,1);opacity:1}24.7407%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-sunglasses-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.1111%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}16.7407%{transform:translate(.2px,1.35px) rotate(-6.7deg) scale(1.07,1.14);opacity:1}22.3704%{transform:translate(0px,.8px) rotate(-3.5deg) scale(1,1.07);opacity:1}27.2593%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "heart-eyes": ("<g data-part=\"head\"> <path fill=\"#F2B562\" d=\"M46.67 8.80C52.78 8.45 59.47 9.69 65.24 11.83C71.01 13.97 76.89 17.41 81.30 21.64C85.72 25.87 89.77 31.50 91.75 37.21C93.73 42.93 94.23 49.94 93.18 55.91C92.12 61.88 89.05 68.09 85.42 73.03C81.79 77.98 76.72 82.53 71.40 85.59C66.09 88.65 59.60 90.96 53.54 91.40C47.48 91.84 40.71 90.54 35.05 88.22C29.40 85.90 23.86 81.90 19.59 77.46C15.33 73.03 11.60 67.34 9.47 61.60C7.33 55.87 6.02 49.01 6.79 43.06C7.57 37.11 10.47 30.76 14.10 25.90C17.73 21.04 23.14 16.78 28.57 13.92C34.00 11.07 40.56 9.15 46.67 8.80Z\"/> <g data-part=\"face\"><g transform=\"translate(-3.956 -4.044) scale(1.08)\"><g data-part=\"left-heart\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M29.04 36.73C29.89 36.64 30.95 37 31.7 37.48C32.44 37.97 32.81 39.46 33.51 39.64C34.21 39.83 35.09 39 35.89 38.59C36.69 38.17 37.44 37.29 38.3 37.14C39.15 36.99 40.31 37.23 41.02 37.69C41.74 38.14 42.34 39.04 42.58 39.88C42.83 40.71 42.71 41.82 42.49 42.72C42.27 43.62 41.74 44.48 41.25 45.28C40.76 46.08 40.18 46.83 39.56 47.54C38.94 48.25 38.26 48.94 37.54 49.56C36.83 50.17 36.09 50.84 35.26 51.21C34.43 51.59 33.4 51.98 32.57 51.82C31.73 51.66 30.9 50.89 30.22 50.26C29.55 49.63 29.07 48.78 28.51 48.02C27.94 47.26 27.34 46.53 26.85 45.72C26.37 44.91 25.85 44.04 25.59 43.17C25.32 42.29 25.09 41.32 25.26 40.47C25.42 39.61 25.94 38.65 26.57 38.02C27.20 37.4 28.18 36.82 29.04 36.73Z\"/></g><g data-part=\"right-heart\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M59.23 37.82C60.08 37.57 61.24 37.69 62.05 38.06C62.86 38.43 63.35 39.66 64.09 40.04C64.83 40.42 65.74 40.65 66.49 40.37C67.24 40.09 67.78 38.72 68.61 38.36C69.45 38.01 70.67 37.95 71.52 38.23C72.37 38.51 73.32 39.27 73.71 40.06C74.10 40.85 74.01 42.03 73.88 42.96C73.74 43.9 73.3 44.8 72.88 45.67C72.46 46.53 71.96 47.37 71.36 48.13C70.76 48.89 70.01 49.55 69.29 50.20C68.57 50.85 67.86 51.57 67.05 52.04C66.23 52.51 65.31 53.01 64.42 53.02C63.53 53.03 62.5 52.6 61.72 52.09C60.93 51.58 60.31 50.73 59.72 49.97C59.13 49.2 58.68 48.34 58.18 47.51C57.68 46.68 57.11 45.88 56.71 45.00C56.32 44.13 55.77 43.16 55.81 42.26C55.86 41.36 56.41 40.34 56.98 39.60C57.55 38.86 58.39 38.08 59.23 37.82Z\"/></g><g data-part=\"nose\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M49.35 41.13C49.90 41 51.01 42.04 51.34 42.81C51.68 43.58 51.37 44.76 51.37 45.74C51.38 46.72 51.63 47.8 51.36 48.68C51.10 49.56 50.4 50.36 49.78 51.02C49.16 51.67 47.62 52.09 47.65 52.61C47.68 53.13 49.75 53.52 49.97 54.14C50.18 54.75 49.58 56.01 48.95 56.28C48.32 56.56 46.92 56.24 46.17 55.77C45.42 55.29 44.69 54.3 44.44 53.44C44.18 52.58 44.27 51.41 44.63 50.61C45.00 49.81 46.06 49.32 46.63 48.64C47.20 47.96 47.84 47.36 48.08 46.52C48.32 45.67 47.87 44.48 48.08 43.58C48.29 42.68 48.81 41.26 49.35 41.13Z\"/></g><g data-part=\"mouth\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M36.18 55.95C36.78 55.77 37.76 56.84 38.57 57.33C39.38 57.81 40.19 58.38 41.04 58.85C41.90 59.31 42.77 59.79 43.68 60.10C44.59 60.41 45.56 60.52 46.51 60.71C47.45 60.91 48.39 61.23 49.34 61.25C50.29 61.28 51.23 60.97 52.19 60.85C53.14 60.73 54.14 60.75 55.07 60.51C56.00 60.28 56.89 59.84 57.78 59.44C58.66 59.04 59.54 58.19 60.38 58.12C61.22 58.04 62.61 58.45 62.82 58.99C63.03 59.52 62.28 60.71 61.65 61.32C61.02 61.93 59.92 62.24 59.04 62.64C58.15 63.04 57.26 63.43 56.34 63.71C55.42 63.99 54.47 64.16 53.52 64.30C52.56 64.44 51.6 64.51 50.63 64.55C49.66 64.59 48.66 64.64 47.7 64.54C46.74 64.45 45.8 64.22 44.87 63.96C43.94 63.7 43.03 63.33 42.13 62.98C41.23 62.63 40.3 62.31 39.45 61.87C38.59 61.42 37.75 60.89 37 60.31C36.25 59.73 35.08 59.12 34.94 58.39C34.81 57.67 35.57 56.13 36.18 55.95Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-heart-eyes-head 3.8s cubic-bezier(.4,0,.23,1) .36s infinite}{S} [data-part=\"left-heart\"]{transform-origin:center;animation:avatar-heart-eyes-left-heart 3.8s cubic-bezier(.4,0,.23,1) .36s infinite}{S} [data-part=\"right-heart\"]{transform-origin:center;animation:avatar-heart-eyes-right-heart 3.8s cubic-bezier(.4,0,.23,1) .36s infinite}{S} [data-part=\"mouth\"]{transform-origin:center;animation:avatar-heart-eyes-mouth 3.8s cubic-bezier(.4,0,.23,1) .36s infinite}", "@keyframes avatar-heart-eyes-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}10.5166%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}17.7122%{transform:translate(0px,-1.55px) rotate(-3.1deg) scale(1,1.015);opacity:1}23.6162%{transform:translate(0px,-.66px) rotate(-1.5deg) scale(1,1);opacity:1}32.2878%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-heart-eyes-left-heart{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}11.6236%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}14.9446%{transform:translate(-.7px,-.65px) rotate(-7deg) scale(1.19,1.19);opacity:1}17.8967%{transform:translate(0px,0px) rotate(0deg) scale(.96,.96);opacity:1}20.8487%{transform:translate(-.45px,0px) rotate(-3deg) scale(1.12,1.11);opacity:1}25.4613%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-heart-eyes-right-heart{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.5461%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}15.8672%{transform:translate(.65px,-.5px) rotate(7deg) scale(1.19,1.19);opacity:1}18.6347%{transform:translate(0px,0px) rotate(0deg) scale(.96,.96);opacity:1}21.7712%{transform:translate(.45px,0px) rotate(3deg) scale(1.12,1.11);opacity:1}26.3838%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-heart-eyes-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}13.0996%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}18.4502%{transform:translate(0px,1px) rotate(1.7deg) scale(1.12,1.18);opacity:1}24.1697%{transform:translate(0px,0px) rotate(0deg) scale(1,1.08);opacity:1}30.8118%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
        "shy": ("<g data-part=\"head\"> <path fill=\"#F2B562\" d=\"M45.88 8.74C51.72 7.99 58.12 8.29 63.81 9.72C69.50 11.15 75.47 13.73 80.02 17.33C84.57 20.92 88.85 26.02 91.11 31.30C93.36 36.58 93.87 43.14 93.55 48.99C93.23 54.85 91.61 61.05 89.20 66.41C86.79 71.78 83.39 77.31 79.09 81.21C74.79 85.10 68.98 88.09 63.38 89.79C57.79 91.50 51.39 91.98 45.54 91.46C39.68 90.93 33.60 89.12 28.25 86.64C22.89 84.16 17.01 80.98 13.41 76.58C9.81 72.19 7.59 65.96 6.64 60.25C5.70 54.55 6.28 48.04 7.75 42.36C9.22 36.69 11.96 30.87 15.46 26.18C18.97 21.49 23.71 17.13 28.78 14.22C33.85 11.31 40.04 9.49 45.88 8.74Z\"/> <g data-part=\"face\"><g transform=\"translate(-10.367 -8.893) scale(1.15)\"><g data-part=\"eyes\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M58.37 46.90C58.98 46.68 60.33 47.35 60.75 48.01C61.18 48.68 60.98 49.94 60.92 50.89C60.86 51.83 60.73 52.85 60.39 53.68C60.04 54.52 59.5 55.72 58.85 55.91C58.21 56.1 56.88 55.46 56.51 54.82C56.14 54.19 56.53 53.04 56.63 52.12C56.73 51.2 56.81 50.18 57.1 49.31C57.39 48.44 57.76 47.12 58.37 46.90ZM80.21 51.27C80.84 51.22 81.91 52.14 82.19 52.86C82.46 53.59 82.03 54.71 81.86 55.63C81.69 56.54 81.56 57.56 81.15 58.34C80.74 59.13 80.02 60.28 79.39 60.33C78.75 60.38 77.61 59.4 77.35 58.67C77.09 57.93 77.64 56.84 77.82 55.93C77.99 55.01 78.01 53.96 78.41 53.19C78.81 52.41 79.58 51.33 80.21 51.27Z\"/></g><g data-part=\"nose\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M69.84 50.18C70.50 50.07 71.69 50.92 72.04 51.59C72.40 52.27 71.82 53.38 71.95 54.23C72.08 55.08 72.47 55.88 72.81 56.70C73.16 57.52 73.93 58.31 74.02 59.17C74.10 60.02 73.76 61.04 73.32 61.82C72.88 62.6 72.13 63.35 71.37 63.83C70.61 64.32 69.61 64.73 68.76 64.73C67.91 64.72 66.61 64.36 66.27 63.81C65.94 63.25 66.26 62.02 66.73 61.41C67.21 60.79 68.89 60.68 69.12 60.09C69.36 59.5 68.34 58.71 68.16 57.88C67.97 57.04 68.04 56.02 68.02 55.09C68.01 54.15 67.76 53.1 68.06 52.28C68.36 51.47 69.17 50.3 69.84 50.18Z\"/></g><g data-part=\"mouth\"><path fill=\"#22204F\" fill-rule=\"evenodd\" d=\"M58.37 64.93C58.89 64.55 60.25 64.82 61.06 65.16C61.86 65.5 62.39 66.53 63.19 66.97C63.98 67.4 64.95 67.67 65.84 67.75C66.73 67.84 67.67 67.36 68.52 67.49C69.37 67.62 70.66 67.96 70.96 68.53C71.25 69.1 70.84 70.37 70.3 70.92C69.76 71.47 68.61 71.7 67.71 71.85C66.81 71.99 65.8 71.98 64.9 71.81C63.99 71.65 63.11 71.27 62.28 70.87C61.44 70.48 60.61 70.02 59.88 69.44C59.16 68.87 58.18 68.18 57.92 67.43C57.67 66.68 57.85 65.3 58.37 64.93Z\"/></g></g></g></g>", "{S} [data-part=\"head\"]{transform-origin:center;animation:avatar-shy-head 4.55s cubic-bezier(.4,0,.23,1) .72s infinite}{S} [data-part=\"face\"]{transform-origin:center;animation:avatar-shy-face 4.55s cubic-bezier(.4,0,.23,1) .72s infinite}{S} [data-part=\"eyes\"]{transform-origin:center;animation:avatar-shy-eyes 4.55s cubic-bezier(.4,0,.23,1) .72s infinite}{S} [data-part=\"mouth\"]{transform-origin:center;animation:avatar-shy-mouth 4.55s cubic-bezier(.4,0,.23,1) .72s infinite}", "@keyframes avatar-shy-head{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}9.1429%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}16.2857%{transform:translate(-1.5px,-.7px) rotate(-4deg) scale(1,1);opacity:1}23.7143%{transform:translate(-1.5px,-.2px) rotate(-4deg) scale(1,1);opacity:1}28.4286%{transform:translate(0px,1.05px) rotate(2.1deg) scale(1,1);opacity:1}34.2857%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-shy-face{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}8.4286%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}16%{transform:translate(-6px,-2.5px) rotate(1.7deg) scale(1,1);opacity:1}23.1429%{transform:translate(-5.7px,-2.2px) rotate(1.7deg) scale(1,1);opacity:1}28.2857%{transform:translate(.6px,1.65px) rotate(0deg) scale(1,1);opacity:1}33.7143%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-shy-eyes{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}19.8571%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}20.8857%{transform:translate(0px,0px) rotate(0deg) scale(1,.22);opacity:1}21.7429%{transform:translate(0px,0px) rotate(0deg) scale(1,.22);opacity:1;animation-timing-function:cubic-bezier(.2,.76,.32,1)}23.8857%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}@keyframes avatar-shy-mouth{0%,100%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}12.5714%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}17%{transform:translate(-.5px,0px) rotate(-5deg) scale(1.18,1.1);opacity:1}24%{transform:translate(0px,0px) rotate(0deg) scale(1.1,1);opacity:1}29.5714%{transform:translate(0px,0px) rotate(0deg) scale(1,1);opacity:1}}"),
    ]
}
