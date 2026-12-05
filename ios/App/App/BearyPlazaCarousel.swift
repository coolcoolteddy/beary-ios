import UIKit

// ===== 广场顶部轮播（第一页是盲盒交换，其余页按服务端配置组装）=====
// 卡片同宽（表宽 - 32），一次一张，可左右滑，4 秒自动换一张；
// 卡片在 cell 里左右各留 16pt（宿主轮播满宽），相邻两卡滑动时中间有底色隔开、
// 每张卡从屏幕边缘进出；页面不可见时停表，手动滑动时不抢。
// 卡片主体点按：精选卡进那篇日记详情，盲盒页进盲盒流程页；
// 点按不切换下一条。盲盒页标题与计数走盲盒当日态（BlindBoxState），计数变化时
// 宿主重建轮播（见 BearyFeedViewController.rebuildCarouselItems）。
// 精选挑法（客户端就地实现，未新开后端接口）：复用广场首屏已加载数据
// （BearyFeedViewController.plazaRaw，首屏 fetchEntries scope=plaza，
// 已按有效公开过滤），按赞数 + 回应数 + 新近加权挑 3 篇，见 BearyPlazaFeaturedPicker。
// 身份隔离（identity_aware_caching / identity_safe_async_data）：
// 精选只存“当日选中 id 顺序”在 UserDefaults，键按身份 + 当日分桶
// （登录用 user id，未登录用 guest），登录态绝不读 guest 桶；切号即换桶，
// 旧桶内容不再渲染；缓存里只有 id，不存正文——渲染永远取当前内存里的
// 广场条目，id 对不上就地重挑，不把旧内容当新鲜的展示。
// 部署目标 iOS 15.0、Swift 5.0：只用闭包回调，不用 async/await，不用 if-let 简写。

// MARK: - 精选挑法（复用广场首屏数据，不新开接口）

enum BearyPlazaFeaturedPicker {
    static let pickCount = 3

    /// 挑法：有效公开篇里按赞加权（赞 ×10 + 回应数 + 新近加分：24 小时内 +30、
    /// 7 天内 +10），分高在前，同分按发布时间倒序、id 升序兜底，全天同一批。
    /// 当日选中 id 顺序按身份 + 日期缓存（只存 id，不存正文）；缓存 id 若
    /// 不全在当前列表里（删篇/翻私密），就地按分数重挑，不渲染旧内容。
    /// count 由轮播配置下发（缺省 pickCount）；缓存比 count 少时就地重挑。
    static func pick(from entries: [Entry], count: Int = pickCount) -> [Entry] {
        let nowMs = Date.nowMs
        let candidates = entries.filter { entry in
            guard let id = entry.id, !id.isEmpty else { return false }
            guard BearyEphemeral.isEffectivelyPublic(entry) else { return false }
            return true
        }
        guard !candidates.isEmpty else { return [] }
        if let cached = cachedPickIds(), !cached.isEmpty {
            let byId = Dictionary(uniqueKeysWithValues: candidates.compactMap { entry -> (String, Entry)? in
                guard let id = entry.id else { return nil }
                return (id, entry)
            })
            let restored = cached.compactMap { byId[$0] }
            if restored.count == cached.count && restored.count >= count {
                return Array(restored.prefix(count))
            }
        }
        let ranked = candidates.sorted { a, b in
            let sa = score(a, nowMs: nowMs)
            let sb = score(b, nowMs: nowMs)
            if sa != sb { return sa > sb }
            let pa = a.publishedAt ?? a.createdAt ?? 0
            let pb = b.publishedAt ?? b.createdAt ?? 0
            if pa != pb { return pa > pb }
            return (a.id ?? "") < (b.id ?? "")
        }
        let picks = Array(ranked.prefix(max(0, count)))
        savePickIds(picks.compactMap { $0.id })
        return picks
    }

    private static func score(_ entry: Entry, nowMs: Int) -> Int {
        var value = (entry.likeCount ?? 0) * 10
        value += (entry.emotes ?? []).reduce(0) { $0 + ($1.count ?? 0) }
        if let published = entry.publishedAt ?? entry.createdAt {
            let ageHours = (nowMs - published) / 3_600_000
            if ageHours < 24 {
                value += 30
            } else if ageHours < 168 {
                value += 10
            }
        }
        return value
    }

    /// 身份 + 当日分桶（与盲盒桶、广场快照桶同口径：登录用 user id，未登录用 guest）。
    private static func cacheKey() -> String {
        let account: String
        if let id = SessionManager.shared.currentUser?.id {
            account = "\(id)"
        } else {
            account = "guest"
        }
        return "beary.carousel.featured.\(account).\(BlindBoxDate.todayKey())"
    }

    private static func cachedPickIds() -> [String]? {
        let ids = UserDefaults.standard.stringArray(forKey: cacheKey() + ".ids")
        guard let ids = ids, !ids.isEmpty else { return nil }
        return ids
    }

    private static func savePickIds(_ ids: [String]) {
        let key = cacheKey()
        UserDefaults.standard.set(ids, forKey: key + ".ids")
        // 新鲜度时间戳：当日桶天然过期（键含日期），写下它只为排查找证。
        UserDefaults.standard.set(Date.nowMs, forKey: key + ".savedAt")
    }

    /// 显式退出时清该号当日精选桶（与 BlindBoxState.clearAccount 同口径；
    /// 切号不调——旧号桶保留、切回可复用，读时只认当前身份的桶）。
    static func clearAccount(accountId: Int) {
        let prefix = "beary.carousel.featured.\(accountId)."
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

// MARK: - 卡片文案

enum BearyPlazaCarouselItem {
    case featured(Entry)
    case blindBox
    /// 公告页（服务端配置下发；取最新一条有效公告，无公告时不建页）。
    case announcement(BearyAnnouncement)
    /// 许愿墙页（服务端配置下发；点按进许愿墙）。
    case wishWall
}

enum BearyPlazaCarouselText {
    /// 标题的 attributed 版（今日推荐卡）：先全文渲染再取前 30 字——
    /// 记号已是单个附件格，不会在记号中间截断。标题原样全量渲染（卡片
    /// 单行尾部截断）；无标题取正文首行；都没有给中性占位。
    static func displayTitleAttributed(for entry: Entry, font: UIFont, dark: Bool) -> NSAttributedString {
        if let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return BearyText.inlineAttributedText(from: title, font: font, color: BearyColors.ink, paragraphStyle: nil, dark: dark, gifImageKeys: entry.images)
        }
        if let content = entry.content {
            for line in content.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let rendered = BearyText.inlineAttributedText(from: trimmed, font: font, color: BearyColors.ink, paragraphStyle: nil, dark: dark, gifImageKeys: entry.images)
                    guard rendered.string.count > 30 else { return rendered }
                    let prefixLength = rendered.string.prefix(30).utf16.count
                    return rendered.attributedSubstring(from: NSRange(location: 0, length: prefixLength))
                }
            }
        }
        return NSAttributedString(string: "一篇日记", attributes: [.font: font, .foregroundColor: BearyColors.ink])
    }

    /// 副行：作者名 · 赞数（无作者名时只显赞数）。
    static func metaText(for entry: Entry) -> String {
        var parts: [String] = []
        if let name = entry.authorName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            parts.append(name)
        }
        parts.append("\(entry.likeCount ?? 0) 赞")
        return parts.joined(separator: " · ")
    }

    /// 盲盒页副行：今日计数（与原下方小卡同一 BlindBoxState 口径）；
    /// 已换完追加原小卡已换态文案，未登录追加登录提示；文案走 catalog，不自编。
    static func blindBoxMetaText() -> String {
        let count = BlindBoxState.shared.countText()
        if SessionManager.shared.isLoggedIn == false {
            return "\(count) · \(NSLocalizedString("blindbox.exchange.login_hint", comment: ""))"
        }
        if BlindBoxState.shared.usedToday {
            return "\(count) · \(NSLocalizedString("blindbox.exchange.used_hint", comment: ""))"
        }
        return count
    }

    /// 公告页眉（String Catalog：carousel.announcement.eyebrow）。
    static func announcementEyebrow() -> String {
        return NSLocalizedString("carousel.announcement.eyebrow", comment: "")
    }

    /// 公告页副行：发布日期（跟 App 语言走的本地化日期，不写死格式）。
    static func dateText(ms: Int) -> String {
        return announcementDateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
    }

    private static let announcementDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

}

// MARK: - 轮播视图

final class BearyPlazaCarouselView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UIScrollViewDelegate {

    // 卡高保持 76（Li 2026-11-23 定：轮播不加高）。
    static let cardHeight: CGFloat = 76
    /// 轮播总高＝卡高（小圆点已去掉，不再留 6＋18pt）。
    static let preferredHeight: CGFloat = cardHeight

    /// 自动换页间隔（方案定 3–5 秒，取中间 4 秒）。
    private static let autoAdvanceInterval: TimeInterval = 4

    var onSelectFeatured: ((Entry) -> Void)?
    var onSelectBlindBox: (() -> Void)?
    var onSelectAnnouncement: ((BearyAnnouncement) -> Void)?
    var onSelectWishWall: (() -> Void)?

    private var items: [BearyPlazaCarouselItem] = []
    private var pageVisible = false
    private var userDragging = false
    private var autoTimer: Timer?

    private lazy var flowLayout: UICollectionViewFlowLayout = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = .zero
        return layout
    }()

    private lazy var collectionView: UICollectionView = {
        let view = UICollectionView(frame: .zero, collectionViewLayout: flowLayout)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .clear
        view.isPagingEnabled = true
        view.showsHorizontalScrollIndicator = false
        view.dataSource = self
        view.delegate = self
        view.register(BearyPlazaCarouselCell.self, forCellWithReuseIdentifier: "BearyPlazaCarouselCell")
        return view
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.heightAnchor.constraint(equalToConstant: BearyPlazaCarouselView.cardHeight),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        autoTimer?.invalidate()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopAutoAdvance()
        } else if pageVisible {
            startAutoAdvanceIfNeeded()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = CGSize(width: bounds.width, height: BearyPlazaCarouselView.cardHeight)
        if flowLayout.itemSize != size {
            flowLayout.itemSize = size
            flowLayout.invalidateLayout()
        }
    }

    /// 换 items：内容不变时不动滚动位（首拉重拍不把用户正在看的卡顶回第一张）；
    /// 变了才回第一张。
    func setItems(_ newItems: [BearyPlazaCarouselItem]) {
        if itemsSignature(items) == itemsSignature(newItems) {
            return
        }
        items = newItems
        collectionView.reloadData()
        collectionView.setContentOffset(.zero, animated: false)
        startAutoAdvanceIfNeeded()
    }

    /// 展示用 items：与原始 items 一致（签名比对仍走原始 items）。
    private var displayItems: [BearyPlazaCarouselItem] {
        items
    }

    private func itemsSignature(_ list: [BearyPlazaCarouselItem]) -> String {
        return list.map { item in
            switch item {
            case .featured(let entry): return "f:\(entry.id ?? "")"
            case .blindBox: return "b:\(SessionManager.shared.isLoggedIn):\(BlindBoxState.shared.countText())"
            case .announcement(let ann): return "a:\(ann.id)"
            case .wishWall: return "w:\(BearyForceUpdateCenter.shared.isFeatureDisabled(.wishwall))"
            }
        }.joined(separator: ",")
    }

    /// 页面可见性（容器切 tab / modal 盖住时由宿主调）：不可见即停表。
    func setPageVisible(_ visible: Bool) {
        pageVisible = visible
        if visible {
            startAutoAdvanceIfNeeded()
        } else {
            stopAutoAdvance()
        }
    }

    private func startAutoAdvanceIfNeeded() {
        stopAutoAdvance()
        guard pageVisible, !userDragging, displayItems.count > 1, window != nil else { return }
        guard UIAccessibility.isReduceMotionEnabled == false else { return }
        let timer = Timer(timeInterval: BearyPlazaCarouselView.autoAdvanceInterval, repeats: true) { [weak self] _ in
            self?.advanceOnePage()
        }
        RunLoop.main.add(timer, forMode: .common)
        autoTimer = timer
    }

    private func stopAutoAdvance() {
        autoTimer?.invalidate()
        autoTimer = nil
    }

    private func advanceOnePage() {
        guard pageVisible, !userDragging, displayItems.count > 1, window != nil else { return }
        let next = (currentPage() + 1) % displayItems.count
        collectionView.scrollToItem(at: IndexPath(item: next, section: 0), at: .centeredHorizontally, animated: BearyMotion.animated(true))
    }

    private func currentPage() -> Int {
        guard collectionView.bounds.width > 0, !displayItems.isEmpty else { return 0 }
        let page = Int(round(collectionView.contentOffset.x / collectionView.bounds.width))
        return max(0, min(displayItems.count - 1, page))
    }

    // MARK: - UICollectionViewDataSource

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return displayItems.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "BearyPlazaCarouselCell", for: indexPath) as! BearyPlazaCarouselCell
        let item = displayItems[indexPath.item]
        cell.configure(item: item)
        cell.onSelect = { [weak self] in
            guard let self = self else { return }
            switch item {
            case .featured(let entry): self.onSelectFeatured?(entry)
            case .blindBox: self.onSelectBlindBox?()
            case .announcement(let ann): self.onSelectAnnouncement?(ann)
            case .wishWall: self.onSelectWishWall?()
            }
        }
        return cell
    }

    // MARK: - UIScrollViewDelegate（手动滑动时不抢）

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        userDragging = true
        stopAutoAdvance()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            userDragging = false
            startAutoAdvanceIfNeeded()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        userDragging = false
        startAutoAdvanceIfNeeded()
    }
}

// MARK: - 轮播卡片

final class BearyPlazaCarouselCell: UICollectionViewCell {

    var onSelect: (() -> Void)?

    /// 卡片容器：cell 满宽，卡片在容器里左右各缩 16pt（卡宽＝cell 宽 − 32）；
    /// 相邻两卡滑动时中间永远有底色隔开，静止时卡片左右各距屏边 16pt
    /// （宿主轮播满宽，见 BearyFeedViewController.layoutFeedBlindBoxHeader）。
    private let cardView = UIView()

    private let eyebrowLabel = UILabel()
    private let titleLabel = UILabel()
    private let metaLabel = UILabel()
    /// 今日推荐卡标题内联 GIF 覆盖层（卡片同款）：无本层时 [gif:] 只显首帧。
    private let titleGIFOverlay = BearyInlineGIFOverlay()
    private let bodyButton = BearyHit44Button(type: .custom)
    private let textStack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .clear
        cardView.backgroundColor = BearyColors.surface1
        cardView.layer.cornerRadius = BearyCorners.single
        cardView.clipsToBounds = true
        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)

        eyebrowLabel.translatesAutoresizingMaskIntoConstraints = false
        eyebrowLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 11, weight: .semibold))
        eyebrowLabel.adjustsFontForContentSizeCategory = true
        eyebrowLabel.textColor = BearyColors.deepOrangeText
        eyebrowLabel.numberOfLines = 1

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15, weight: .semibold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 12))
        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.textColor = BearyColors.gray
        metaLabel.numberOfLines = 1
        metaLabel.lineBreakMode = .byTruncatingTail

        textStack.axis = .vertical
        textStack.spacing = 3
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.addArrangedSubview(eyebrowLabel)
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(metaLabel)
        cardView.addSubview(textStack)
        textStack.isUserInteractionEnabled = false

        // 卡片主体点按（整张卡）。
        bodyButton.translatesAutoresizingMaskIntoConstraints = false
        bodyButton.addTarget(self, action: #selector(bodyTapped), for: .touchUpInside)
        bodyButton.bearyAddPressFeedback()
        cardView.addSubview(bodyButton)
        cardView.sendSubviewToBack(bodyButton)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: BearySpace.lg),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -BearySpace.lg),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            textStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 14),
            textStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            textStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -14),
            bodyButton.topAnchor.constraint(equalTo: cardView.topAnchor),
            bodyButton.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            bodyButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            bodyButton.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        titleGIFOverlay.clear()
        eyebrowLabel.isHidden = false
        metaLabel.isHidden = false
        titleLabel.isHidden = false
        textStack.isHidden = false
        onSelect = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        titleGIFOverlay.update()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // 离屏即停播（复用离树时动画不空转）；入窗后刷新。
        let visible = window != nil
        titleGIFOverlay.setVisible(visible)
        if visible { titleGIFOverlay.update() }
    }

    func configure(item: BearyPlazaCarouselItem) {
        // 非推荐卡不带 GIF：先清掉复用残留，只在 .featured 里重接。
        titleGIFOverlay.clear()
        switch item {
        case .featured(let entry):
            textStack.isHidden = false
            eyebrowLabel.isHidden = false
            eyebrowLabel.text = "今日推荐"
            titleLabel.attributedText = BearyPlazaCarouselText.displayTitleAttributed(for: entry, font: titleLabel.font, dark: traitCollection.userInterfaceStyle == .dark)
            titleGIFOverlay.attach(to: titleLabel, gifKeys: entry.images ?? [])
            metaLabel.text = BearyPlazaCarouselText.metaText(for: entry)
            bodyButton.accessibilityLabel = String(format: NSLocalizedString("plaza.featured.a11y", comment: ""), BearyEntryTitle.displayTitle(for: entry, maxLength: 30, skipEmptyLines: true))
        case .blindBox:
            textStack.isHidden = false
            // 盲盒页不用眉标行（标题本身就是“盲盒交换”）；副行是今日计数，
            // 已换完追加原小卡已换态文案，未登录追加登录提示。
            eyebrowLabel.isHidden = true
            titleLabel.text = NSLocalizedString("blindbox.exchange.title", comment: "")
            metaLabel.text = BearyPlazaCarouselText.blindBoxMetaText()
            bodyButton.accessibilityLabel = (titleLabel.text ?? "") + " " + (metaLabel.text ?? "")
        case .announcement(let ann):
            // 盲盒页隐藏了眉标行；cell 复用时须显式恢复，否则公告页眉标被藏。
            eyebrowLabel.isHidden = false
            eyebrowLabel.text = BearyPlazaCarouselText.announcementEyebrow()
            titleLabel.text = ann.title
            metaLabel.text = BearyPlazaCarouselText.dateText(ms: ann.createdAt)
            bodyButton.accessibilityLabel = BearyPlazaCarouselText.announcementEyebrow() + "：" + ann.title
        case .wishWall:
            // 只有标题一行：眉标与副行都藏起，不留空行。
            textStack.isHidden = false
            eyebrowLabel.isHidden = true
            titleLabel.isHidden = false
            titleLabel.text = NSLocalizedString("carousel.wishwall.title", comment: "")
            metaLabel.isHidden = true
            bodyButton.accessibilityLabel = titleLabel.text
        }
    }

    @objc private func bodyTapped() {
        onSelect?()
    }
}
