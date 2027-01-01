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

    /// Stable per-device assignment for the local profile; existing selected
    /// crayon hashes always win. The old record and photo bytes are untouched.
    private static let localDefaultName: String = seededName("local-" + BearyProfileAssetsStore.deviceId)

    private static func seededName(_ seed: String) -> String {
        let digest = SHA256.hash(data: Data(("beary-crayon-" + seed).utf8))
        let number = digest.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return names[Int(number % UInt64(names.count))]
    }

    static func defaultName(accountId: Int) -> String {
        accountId == SessionManager.localAccountId ? localDefaultName : seededName("owner-\(accountId)")
    }

    static func presentationName(accountId: Int) -> String {
        selectedName(accountId: accountId) ?? defaultName(accountId: accountId)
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


// Approved static crayon portraits are the only picker and default set.
// Other bundled non-Doodles packs remain available for old data recognition.
enum BearyWinkfoldAvatars {
    static var pickerGroups: [(title: String, slugs: [String])] {
        [(BearyCrayonPortraits.pack, BearyCrayonPortraits.names)]
    }

    static func pickerTitle(_ pack: String) -> String {
        pack == BearyCrayonPortraits.pack ? NSLocalizedString("avatar.crayon.title", comment: "") : pack
    }

    static func pickerImage(_ name: String) -> UIImage? {
        BearyCrayonPortraits.image(name)
    }

    static func pickerData(_ name: String, image: UIImage) -> Data? {
        BearyCrayonPortraits.data(name)
    }

    /// 98 款全量（原顺序不动）：只供存量默认头像识别，勿排序/去重/过滤。
    static let allGroups: [(title: String, slugs: [String])] = [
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

    /// Fallback for an unidentified/other owner: use the static pack without
    /// ever showing the current user's selected portrait.
    static func defaultAssetName(accountId: Int) -> String {
        BearyCrayonPortraits.defaultName(accountId: accountId)
    }

    static func defaultImage(accountId: Int) -> UIImage? {
        BearyCrayonPortraits.image(defaultAssetName(accountId: accountId))
    }

    /// 已保存的默认头像识别：选择页按 pngData 保存原字节，本地/服务端
    /// 回读时与资产图同口径编码比哈希，命中即默认头像（不套外框）。
    /// 98 款全表只供编辑资料页判存量默认头像（非列表行路径），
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
        let portrait = UIImageView(frame: cell.contentView.bounds)
        portrait.contentMode = .scaleAspectFit
        portrait.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        portrait.isAccessibilityElement = false
        cell.contentView.addSubview(portrait)
        BearyCrayonPortraits.load(slug, points: max(72, cell.bounds.width), scale: traitCollection.displayScale) { [weak portrait, weak cell] image in
            guard let portrait, let cell, portrait.superview === cell.contentView else { return }
            portrait.image = image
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


