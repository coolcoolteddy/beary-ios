import UIKit

// ===== 批 C：我的页全量照片页（只此一文件；不改 BearyAPI.swift、不改 SceneDelegate 接线以外）=====
// 入口：我的页照片区“更多照片”；数据：首屏复用我的页已拉到的日记（createdAt 倒序、
// 已过滤回收站外/纯心情项；他人页只含公开篇），作者 id 齐全且首屏满 50 篇时在本页
// 内续拉 author 分页，直到不满 50 的一页为止——“全量”指全部日记的照片，不只首屏 50 篇。
// 点照片进 BearyEntryImageViewerViewController（左右滑动），灯箱内“查看日记”经
// onOpenEntry 回容器进详情（灯箱先关，再开详情；详情关后回到本页）。
// 图标：返回只用官方包 icon_back；网格与灯箱不新增图标；不用 SF Symbol、不自绘。

final class BearyProfilePhotosViewController: UIViewController {

    let authorIdValue: Int?
    // A controller belongs to its opening owner. Account changes retire it.
    let ownProfileValue: Bool
    let mutualFriendValue: Bool
    /// 第 22 轮 B5：互关实时来源——调用方按当前 followState 回传；未传时
    /// 回落进页时固定的 mutualFriendValue。续拉与重滤一律走实时值。
    let mutualFriendProvider: (() -> Bool)?
    /// 本次过滤用的互关态：优先实时值，绝不沿用进页旧值。
    var currentMutualFriend: Bool { mutualFriendProvider?() ?? mutualFriendValue }
    let openingSource: BearyProfilePhotoSource
    var photoSource: BearyProfilePhotoSource? {
        didSet { if photoSource != nil, photoSource !== oldValue { renewPrintDates() } }
    }
    var photoSourceIsCurrent: Bool {
        openingSource.ownerIsCurrent && photoSource?.isCurrent == true && photoSource?.proof != nil
            && (!ownProfileValue || authorIdValue == nil || authorIdValue == openingSource.owner.accountId)
    }
    var detailPhotoID: BearyProfilePhotoID?
    var parentEntryIDs = Set<String>()
    /// r24-#2：照片拉取代次——切号即换代，在途旧身份分页／首拉回包一律丢弃，
    /// 不得写回新身份的页面。
    var photosGeneration = 0

    /// r24-#2：切号重拉进行中时空态显加载占位（D5 3 列灰色缩略图），
    /// 而非“还没有照片”。
    var isReloadingPhotos = false
    var diaryEntriesValue: [Entry]
    // Keep the original order for the existing disk cache only.
    var photosValue: [BearyProfilePhotoItem] {
        didSet { presentation = Self.snapshot(photosValue) }
    }
    private(set) var presentation: BearyProfilePhotoSnapshot
    var photosHasMore: Bool
    var photosFetching = false
    /// 翻页失败持续态：true 时尾部多一节重试入口；只由显式点按清掉，
    /// fetchNextPageIfNeeded 有本旗守门，willDisplay 不自动重拉（见守门处注释）。
    var photosPageLoadFailed = false
    /// 翻页加载中脚部已插节：true 时尾部一节显示共享脚部的三个跳动点。
    /// 只与实际插节／删节同步改（见 insertPhotosLoadingFooterIfNeeded 与
    /// 回包各分支），数据源节数以本旗＋失败旗为准；首拉
    /// 与空相册续拉不插本节（空态另有骨架占位／重试按钮）。
    var photosFooterLoadingShown = false
    /// 失败静默自动重试一次（2026-11-22 Li 定，盲盒 poolSilentRetried 同款口径）：
    /// 每批翻页首次失败先静默重拉同一页，再失败才落失败态；每批（自动续拉／
    /// 点按重试／灯箱续页）各一次。
    var photosSilentRetried = false
    /// 03：空相册续拉失败持续态——照片为 0 时重试节插进已被隐藏的网格里
    /// 看不见，改由空态区的重试按钮承载；只由显式点按清掉，不走第 1 节。
    var photosEmptyLoadFailed = false
    /// 08：iPad 内容列 600 居中（≥821）／全宽（≤820）的网格宽约束，
    /// viewDidLayoutSubviews 里按实宽更新，见 updatePhotosGridWidth。
    var collectionViewWidthConstraint: NSLayoutConstraint?
    /// 第 22 轮 B5：当前打开的灯箱（弱引用；重滤撤下失效照片时用）。
    weak var presentedViewer: BearyEntryImageViewerViewController?
    var onOpenEntry: ((Entry) -> Void)?
    /// r17-C6：容器提供的最新日记（返回时按日记 ID 重算照片索引用）——
    /// 父页返回当前完整语料（包括已不可见项）、分页状态与来源。
    var onRefreshEntries: (() -> (entries: [Entry], hasMore: Bool, source: BearyProfilePhotoSource)?)?
    /// r17-C6：当前照片是否来自磁盘快照（未被新回包确认前）、是否已有
    /// 新回包确认、刷新失败时是否只拉到一部分。
    var photosFromCache = false
    var photosFreshConfirmed = false
    /// r17-C6：正显快照时后台刷新失败——此时才标“显示的是上次的数据”，
    /// 刷新尚未失败前不标（快照只是先恢复，不等于已失败）。
    var photosRefreshFailed = false
    var photoSections: [BearyProfilePhotoSnapshot.Section] { presentation.sections }

    /// 月份标题格式（“yyyy年M月”口径，
    /// 只取年月）；主线程使用，与 BearyAPI timeFormatter 同款做法。
    /// 2026-11-21 日期完全本地化：走共享 helper，跟 App 语言；时区沿用
    /// 既有行为（原来没写时区，跟设备走）；中文输出与改前一致。
    static func photoMonthFormatter(timeZone: TimeZone) -> DateFormatter {
        let formatter = BearyLocalizedDate.formatter(template: "yyyyMMMM", zhFormat: "yyyy年M月")
        formatter.timeZone = timeZone
        return formatter
    }

    static func snapshot(_ photos: [BearyProfilePhotoItem]) -> BearyProfilePhotoSnapshot {
        BearyProfilePhotoSnapshot(photos) { entry in
            guard let ms = entry.createdAt, ms > 0 else {
                return NSLocalizedString("profile.photos.unknown_date", comment: "")
            }
            return photoMonthFormatter(timeZone: entry.diaryTimeZone).string(from: Date(millisecondsSince1970: ms))
        }
    }

    /// 翻页尾部节的下标（失败重试格／加载中三点共用一节，互斥出现，
    /// 只在 photosPageLoadFailed 或 photosFooterLoadingShown 时存在）：
    /// 照片节数，不再是写死的 1。
    var photosRetrySectionIndex: Int { photoSections.count }

    /// 第七轮审计 08：权限重验在途守门——防同一时刻重复拉 /friends/state；
    /// 审计-个人页设置：全量照片页同样走互关过滤（调用方按实时 followState 传；
    /// 默认 false，与旧行为一致——旧行为下初始 entries 已由调用方过滤，
    /// 续拉页此前漏传互关态，本处补上）。
    init(authorIdValue: Int?, isOwnProfileValue: Bool, source: BearyProfilePhotoSource,
         initialEntries: [Entry], diaryHasMoreValue: Bool, onOpenEntryValue: ((Entry) -> Void)?,
         isMutualFriendValue: Bool = false, isMutualFriendProvider: (() -> Bool)? = nil) {
        self.authorIdValue = authorIdValue
        self.ownProfileValue = isOwnProfileValue
        self.mutualFriendValue = isMutualFriendValue
        self.mutualFriendProvider = isMutualFriendProvider
        self.openingSource = source.ticketOnly
        self.photoSource = source
        self.parentEntryIDs = Set(initialEntries.compactMap { $0.id })
        self.diaryEntriesValue = initialEntries
        self.photosValue = BearyProfileViewController.profilePhotoItems(
            from: initialEntries, proof: source.isCurrent ? source.proof : nil,
            isOwnProfile: isOwnProfileValue, isMutualFriend: isMutualFriendProvider?() ?? isMutualFriendValue)
        self.presentation = Self.snapshot(self.photosValue)
        self.photosHasMore = diaryHasMoreValue && authorIdValue != nil
        self.onOpenEntry = onOpenEntryValue
        // r17-C6：首屏照片来自调用方新拉的日记，已是新回包确认态。
        self.photosFreshConfirmed = !self.photosValue.isEmpty
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// 共用件 BearyTopBar：返回＋标题走共享件；标题是动态计数
    ///（照片 · N 张，见 setTitleTextFaded），初始空、由 updateTitleAndEmpty 填。
    /// 标题仍允许换到 2 行（见下 numberOfLines），栏高 ≥60、常态 60
    ///（defaultHigh 等式，见 viewDidLoad），原行为保持。
    lazy var topBarView: BearyTopBar = {
        let bar = BearyTopBar(onBack: { [weak self] in
            self?.backButtonTapped()
        })
        // 无障碍：标题允许换到 2 行——长标题＋计数在左右限位内先换行，
        // 而不是单行直接截断；纵向仍由 cappedFont 封顶，见顶栏约束。
        bar.backgroundColor = BearyReviewPaper.page
        bar.titleLabel.numberOfLines = 2
        return bar
    }()

    lazy var collectionView: UICollectionView = {
        let layoutValue = UICollectionViewFlowLayout()
        layoutValue.minimumInteritemSpacing = 8
        layoutValue.minimumLineSpacing = 8
        layoutValue.sectionInset = UIEdgeInsets(top: 16, left: BearySpace.lg, bottom: 20, right: BearySpace.lg)
        let collectionValue = UICollectionView(frame: .zero, collectionViewLayout: layoutValue)
        collectionValue.translatesAutoresizingMaskIntoConstraints = false
        collectionValue.backgroundColor = BearyReviewPaper.page
        BearyReviewPaper.keepTopClear(collectionValue)
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        collectionValue.delaysContentTouches = false
        collectionValue.delegate = self
        collectionValue.dataSource = self
        collectionValue.register(BearyProfilePhotoCell.self, forCellWithReuseIdentifier: "BearyProfilePhotoCell")
        collectionValue.register(BearyProfilePhotosLoadMoreFooterCell.self, forCellWithReuseIdentifier: "BearyProfilePhotosLoadMoreFooterCell")
        collectionValue.register(BearyProfilePhotosMonthHeaderView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: "BearyProfilePhotosMonthHeader")
        collectionValue.register(BearyProfilePhotosEndFooterView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter, withReuseIdentifier: "BearyProfilePhotosEndFooter")
        return collectionValue
    }()

    let emptyStateView = BearyStateView()

    /// D5（审计 r2）：加载期 3 列灰色缩略图占位——照片为 0 且仍在拉取时
    /// 显 2 行 × 3 列灰色方块（锚在 collectionView 上，与真实网格同列宽／
    /// 同间距 8／同圆角 12，宽屏跟 600 居中走），不写「加载中…」文字、
    /// 不套日记卡骨架；失败／确认空态时隐藏。纯静态占位，无扫光动画。
    lazy var photosLoadingPlaceholderView: UIView = {
        let containerValue = UIView()
        containerValue.translatesAutoresizingMaskIntoConstraints = false
        containerValue.isHidden = true
        containerValue.isAccessibilityElement = false
        containerValue.accessibilityElementsHidden = true
        let outerStack = UIStackView()
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        outerStack.axis = .vertical
        outerStack.spacing = BearySpace.sm
        outerStack.distribution = .fillEqually
        for _ in 0..<2 {
            let rowStack = UIStackView()
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            rowStack.axis = .horizontal
            rowStack.spacing = BearySpace.sm
            rowStack.distribution = .fillEqually
            for _ in 0..<3 {
                let tileValue = UIView()
                tileValue.translatesAutoresizingMaskIntoConstraints = false
                tileValue.backgroundColor = BearyColors.surface2
                tileValue.layer.cornerRadius = BearyCorners.single
                tileValue.clipsToBounds = true
                tileValue.heightAnchor.constraint(equalTo: tileValue.widthAnchor).isActive = true
                rowStack.addArrangedSubview(tileValue)
            }
            outerStack.addArrangedSubview(rowStack)
        }
        containerValue.addSubview(outerStack)
        NSLayoutConstraint.activate([
            outerStack.topAnchor.constraint(equalTo: containerValue.topAnchor),
            outerStack.leadingAnchor.constraint(equalTo: containerValue.leadingAnchor),
            outerStack.trailingAnchor.constraint(equalTo: containerValue.trailingAnchor),
            outerStack.bottomAnchor.constraint(equalTo: containerValue.bottomAnchor),
        ])
        return containerValue
    }()

    /// r17-C6：快照态提示行——有旧结果且刷新失败时“显示的是上次的数据”，
    /// 只拉到部分时“只加载了一部分”；确认结果为空时不显本行、只显空态。
    /// 高度约束为 0 时塌掉，不占位。
    /// r26-#4：本行改为独立覆盖层（不参与网格顶部约束，见 viewDidLoad），
    /// 高度 0↔20 不再顶动网格；“只加载了一部分”已删，翻页失败只走
    /// toast＋尾部重试节。
    let photosStatusLabel: UILabel = {
        let labelValue = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, alignment: .center, lineBreakMode: .byTruncatingTail)
        labelValue.backgroundColor = BearyReviewPaper.page
        return labelValue
    }()

    /// 体验检查第 11 项：年月快速跳转条——横向月份 chip（多于 1 个月节
    /// 时才出现，单月／无照片时高度 0 不占位）；点按滚到对应月份节头。
    let monthJumpScrollView: BearyTimelineTagsScrollView = {
        let scrollValue = BearyTimelineTagsScrollView()
        BearyReviewPaper.keepTopClear(scrollValue)
        scrollValue.translatesAutoresizingMaskIntoConstraints = false
        scrollValue.showsHorizontalScrollIndicator = false
        scrollValue.isHidden = true
        return scrollValue
    }()

    let monthJumpStackView: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = BearySpace.sm
        stackValue.alignment = .center
        return stackValue
    }()

    var monthJumpHeightConstraint: NSLayoutConstraint?
    /// 上次按月份节建 chip 时的节 key 串——节不变不重建，保跳转条滚动位置。
    var lastMonthJumpKeys = ""
    var highlightedPrintMonth: Int?

    var photosStatusHeightConstraint: NSLayoutConstraint?

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 第 26/27 项：字号档变了重算月份跳转条外层高、刷新月份节头高。
        if isViewLoaded, previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            lastMonthJumpKeys = ""
            updateMonthJumpStrip()
            collectionView.collectionViewLayout.invalidateLayout()
            collectionView.reloadData()
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        backButtonTapped()
        return true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyReviewPaper.page
        view.addSubview(topBarView)
        view.addSubview(collectionView)
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.isHidden = true
        view.addSubview(emptyStateView)
        view.addSubview(photosLoadingPlaceholderView)
        view.addSubview(photosStatusLabel)
        view.addSubview(monthJumpScrollView)
        monthJumpScrollView.addSubview(monthJumpStackView)
        photosStatusHeightConstraint = photosStatusLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
        photosStatusHeightConstraint?.isActive = true
        // 月份跳转条：默认高 0 塌掉（单月／无照片不占位）；多月时 40，
        // 与网格同宽（锚 collectionView 左右，iPad 600 居中时跟走）。
        monthJumpHeightConstraint = monthJumpScrollView.heightAnchor.constraint(equalToConstant: 0)
        monthJumpHeightConstraint?.isActive = true
        // r26-#4：跳转条直接钉顶栏底部（不钉状态行底部），状态行改钉
        // 跳转条底部、仍是浮在网格上方的覆盖层——状态行高度 0↔20 只
        // 盖住网格顶部 20pt，网格顶部（跳转条底部）始终不动。
        NSLayoutConstraint.activate([
            monthJumpScrollView.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
            monthJumpScrollView.leadingAnchor.constraint(equalTo: collectionView.leadingAnchor),
            monthJumpScrollView.trailingAnchor.constraint(equalTo: collectionView.trailingAnchor),
            monthJumpStackView.topAnchor.constraint(equalTo: monthJumpScrollView.contentLayoutGuide.topAnchor, constant: BearySpace.tightGap),
            monthJumpStackView.bottomAnchor.constraint(equalTo: monthJumpScrollView.contentLayoutGuide.bottomAnchor, constant: -BearySpace.tightGap),
            monthJumpStackView.leadingAnchor.constraint(equalTo: monthJumpScrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            monthJumpStackView.trailingAnchor.constraint(equalTo: monthJumpScrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            // Month links inherit the 44 pt hit target used by the year strip.
            monthJumpStackView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998(),
        ])
        // 08：网格不再左右钉满页面——宽约束由 updatePhotosGridWidth 按实宽
        // 定（≥821 取 600 居中，≤820 取全宽），见 viewDidLayoutSubviews。
        collectionViewWidthConstraint = collectionView.widthAnchor.constraint(equalToConstant: view.bounds.width)
        NSLayoutConstraint.activate([
            topBarView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBarView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBarView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // 无障碍：第 7 轮好友顶栏同款口径——顶栏不再钉死 44，只定最小
            // 高；标题上下约束撑高顶栏，默认字号下仍为 60。新增照片逐项
            // 动画的减动效短路已存在，本支不动它。
            topBarView.heightAnchor.constraint(greaterThanOrEqualToConstant: 60),
            topBarView.titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topBarView.topAnchor, constant: 7),
            topBarView.titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: topBarView.bottomAnchor, constant: -7),
            // 标题尾缘仍收 −52（原值）：栏内无右侧钮，件内默认 −16 不收紧亦可，
            // 但长标题＋计数先换行再截断的口径按原值留着。
            topBarView.titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: topBarView.trailingAnchor, constant: -52),
            // r26-#4：状态行钉跳转条底部（见上），仍是覆盖层、不顶动网格。
            photosStatusLabel.topAnchor.constraint(equalTo: monthJumpScrollView.bottomAnchor),
            photosStatusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            photosStatusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            // 月份跳转条在网格上方（多月时 40 高，单月／无照片高 0 塌掉）；
            // r26-#4：网格顶部直接钉跳转条底部——状态行高度 0↔20 时网格
            // 顶部不动；状态行是浮在网格上方的覆盖层（后加进视图层级、
            // 不透底），显隐只盖住网格顶部 20pt，见跳转条锚点处注释。
            collectionView.topAnchor.constraint(equalTo: monthJumpScrollView.bottomAnchor),
            collectionView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            collectionViewWidthConstraint!,
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            emptyStateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            BearyStateView.upperThirdCenterYConstraint(for: emptyStateView, in: view),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            // D5：占位锚在 collectionView 上（隐藏视图仍参与布局），与真实
            // 网格同区：顶贴 sectionInset 16、左右各 inset 16。
            photosLoadingPlaceholderView.topAnchor.constraint(equalTo: collectionView.topAnchor, constant: 16),
            photosLoadingPlaceholderView.leadingAnchor.constraint(equalTo: collectionView.leadingAnchor, constant: 16),
            photosLoadingPlaceholderView.trailingAnchor.constraint(equalTo: collectionView.trailingAnchor, constant: -16),
        ])
        // 顶栏错位同根修（2026-11-06，裁剪页黑屏同根）：顶栏高此前只有
        // required 下限 ≥44、无上界、无定值——高度在约束层面未定，solver
        // 在异常组合下会把顶栏撑满整页（设置页 #115 同款实证），本页顶栏
        // 下移约 478pt 即此所致。给定值等式（defaultHigh）：常规字号下顶栏
        // 钉死 60；大字号时标题的 required 上下不等式把下限抬高，定值等式
        // 让位、栏随字长高，“栏随字长高”意图不动，只把常态高度定下来。
        // 件内 heightConstraint 本是 required 等式，在此降为 999
        //（750 与标签压缩阻力同级、高度欠定会漂，同年报塌宽族）。
        topBarView.heightConstraint.priority = UILayoutPriority(999)
        updateTitleAndEmpty()
        // 第七轮审计 08：权限重验订阅——回前台、账号变化时都重算 own／mutual；值在打开时是新的，
        // 过期窗口只限一次打开会话内，触发频率低，不另加节流。
        for name in BearyProfilePhotoSource.invalidations + [UIApplication.willEnterForegroundNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(handlePermissionsMayHaveChanged), name: name, object: nil)
        }
        guard photoSourceIsCurrent else { withdrawPhotos(); return }
        fetchMoreWhileEmptyIfNeeded()
        // r17-C6：首屏照片是新回包确认的即落快照；首屏无照片时先恢复上次
        // 已确认的照片列表（前几篇没图时不再空白等续拉），后台续拉回包后替换。
        if ownProfileValue, !photosValue.isEmpty {
            savePhotosSnapshotIfNeeded()
        }
        restoreCachedPhotosIfNeeded()
        // 第 22 轮 B5：回前台重滤（后台期间关系可能已变）。
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshFromPhotoSource()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePhotosGridWidth()
    }

    /// 乐观删除回滚位点（本批 ①）：remove 时记下的原位；失败时
    /// restoreDeletedEntry 按位插回（index 为 nil 表示当时不在本页）。
    struct PhotosDeleteRemoval {
        let index: Int?
    }
}
