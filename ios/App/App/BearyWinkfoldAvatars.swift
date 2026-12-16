import CryptoKit
import UIKit

// Winkfold 默认头像（@winkfold/avatars 2.3.0，MIT，见 Assets.xcassets/Winkfold/LICENSE.txt）：
// 原样形状静态图，不加圆底不裁圆。Li 2026-12-16 定只留黄脸（Doodles 暖黄
// 手绘脸 20 款），其余 5 包不再进选择页、无头像种子也不再落到它们；
// allGroups/allAssetNames 保留 118 款全量与原顺序，只供识别已保存的存量
// 默认头像（不套外框口径），已选其他包的用户不强制换。
enum BearyWinkfoldAvatars {
    /// 选择页与无头像种子只用黄脸组。
    static var groups: [(title: String, slugs: [String])] { [allGroups[0]] }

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
        "winkfold-\(packTitle.lowercased())-\(slug)"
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

    /// 已保存的默认头像识别：选择页按 pngData 保存原字节，本地/服务端
    /// 回读时与资产图同口径编码比哈希，命中即默认头像（不套外框）。
    private static let assetDataHashes: Set<Data> = {
        var hashes = Set<Data>()
        for name in allAssetNames {
            if let data = UIImage(named: name)?.pngData() {
                hashes.insert(Data(SHA256.hash(data: data)))
            }
        }
        return hashes
    }()

    static func isDefaultAvatarData(_ data: Data) -> Bool {
        assetDataHashes.contains(Data(SHA256.hash(data: data)))
    }
}

// MARK: - 分组选择页

final class BearyWinkfoldAvatarPickerViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    var onPick: ((UIImage, Data) -> Void)?
    private var collectionView: UICollectionView!

    override func viewDidLoad() {
        super.viewDidLoad()
        title = NSLocalizedString("editprofile.default_avatar", comment: "")
        view.backgroundColor = BearyColors.bg
        let layout = UICollectionViewFlowLayout()
        layout.itemSize = CGSize(width: 72, height: 72)
        layout.minimumInteritemSpacing = BearySpace.md
        layout.minimumLineSpacing = BearySpace.md
        layout.sectionInset = UIEdgeInsets(top: BearySpace.sm, left: BearySpace.lg, bottom: BearySpace.lg, right: BearySpace.lg)
        layout.headerReferenceSize = CGSize(width: 0, height: 36)
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = BearyColors.bg
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "cell")
        collectionView.register(UICollectionReusableView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: "header")
        view.addSubview(collectionView)
    }

    func numberOfSections(in collectionView: UICollectionView) -> Int { BearyWinkfoldAvatars.groups.count }
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        BearyWinkfoldAvatars.groups[section].slugs.count
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "header", for: indexPath)
        header.subviews.forEach { $0.removeFromSuperview() }
        let label = UILabel(frame: CGRect(x: 16, y: 8, width: 200, height: 24))
        label.text = BearyWinkfoldAvatars.groups[indexPath.section].title
        label.font = BearyDynamicType.captionFont()
        label.textColor = BearyColors.ink
        header.addSubview(label)
        return header
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath)
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        let group = BearyWinkfoldAvatars.groups[indexPath.section]
        let imageView = UIImageView(image: UIImage(named: BearyWinkfoldAvatars.assetName(packTitle: group.title, slug: group.slugs[indexPath.item])))
        imageView.frame = cell.contentView.bounds
        imageView.contentMode = .scaleAspectFit
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cell.contentView.addSubview(imageView)
        cell.accessibilityLabel = group.slugs[indexPath.item]
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let group = BearyWinkfoldAvatars.groups[indexPath.section]
        guard let image = UIImage(named: BearyWinkfoldAvatars.assetName(packTitle: group.title, slug: group.slugs[indexPath.item])),
              let data = image.pngData() else { return }
        dismiss(animated: BearyMotion.animated(true)) { [weak self] in self?.onPick?(image, data) }
    }
}
