import UIKit

// ===== 批 C：我的页全量照片页（只此一文件；不改 BearyAPI.swift、不改 SceneDelegate 接线以外）=====
// 入口：我的页照片区“更多照片”；数据：首屏复用我的页已拉到的日记（createdAt 倒序、
// 已过滤回收站外/纯心情项；他人页只含公开篇），作者 id 齐全且首屏满 50 篇时在本页
// 内续拉 author 分页，直到不满 50 的一页为止——“全量”指全部日记的照片，不只首屏 50 篇。
// 点照片进 BearyEntryImageViewerViewController（左右滑动），灯箱内“查看日记”经
// onOpenEntry 回容器进详情（灯箱先关，再开详情；详情关后回到本页）。
// 图标：返回只用官方包 icon_back；网格与灯箱不新增图标；不用 SF Symbol、不自绘。

final class BearyProfilePhotosViewController: UIViewController {

    private let authorIdValue: Int?
    /// 第七轮审计 08：权限值不再是创建时冻结的 let——互关撤销／切号／切后台
    /// 回来后旧值会过期，已加载的仅好友照片会继续留在页上。两值由
    /// revalidatePermissions() 在回前台／账号变化／好友关系变化时重算，
    /// 续拉页（fetchNextPageIfNeeded）直接用最新值重滤。
    private var ownProfileValue: Bool
    private var mutualFriendValue: Bool
    /// 第 22 轮 B5：互关实时来源——调用方按当前 followState 回传；未传时
    /// 回落进页时固定的 mutualFriendValue。续拉与重滤一律走实时值。
    private let mutualFriendProvider: (() -> Bool)?
    /// 本次过滤用的互关态：优先实时值，绝不沿用进页旧值。
    private var currentMutualFriend: Bool { mutualFriendProvider?() ?? mutualFriendValue }
    /// r24-#2：打开本页时的 viewer 身份（Map 页 viewerIdAtOpen 同款口径）；
    /// viewWillAppear 凭它核对当前登录用户，切号即清旧照重拉。
    private var viewerIdAtOpen: Int?
    /// r24-#2：照片拉取代次——切号即换代，在途旧身份分页／首拉回包一律丢弃，
    /// 不得写回新身份的页面。
    private var photosGeneration = 0

    // 下拉刷新：通知页同款自定义下拉头，复用 #2044 的实现（固定高 116、
    // 手指行程 ×0.48 阻尼、32pt 官方刷新图标），不用系统 UIRefreshControl。
    /// 自定义下拉指示器图标（32pt 官方刷新图标、灰色；平时 alpha 0，
    /// 下拉时淡入＋跟随旋转，刷新中常亮连续旋转）。
    private lazy var pullIconView = BearyRefreshIconView()

    /// 自定义下拉指示器（通知页同款）：固定高 116、藏在表内容上方
    /// （content y=-116..0），指示高按手指行程 ×0.48 阻尼（上限 116），
    /// 不拦截触摸；刷新中改固定 84 高。
    private lazy var pullView: UIView = {
        let pull = UIView()
        pull.backgroundColor = BearyColors.bg
        pull.isUserInteractionEnabled = false
        pull.frame = CGRect(x: 0, y: -116, width: 0, height: 116)
        pull.addSubview(pullIconView)
        NSLayoutConstraint.activate([
            pullIconView.centerXAnchor.constraint(equalTo: pull.centerXAnchor),
            pullIconView.bottomAnchor.constraint(equalTo: pull.bottomAnchor, constant: -14),
            pullIconView.widthAnchor.constraint(equalToConstant: 32),
            pullIconView.heightAnchor.constraint(equalToConstant: 32),
        ])
        return pull
    }()

    private var isCustomPullRefreshing = false
    /// 下拉收回动画在途旗：收回动画全程仍持刷新旗，跟随侧不中途重写 pullView.frame。
    private var customPullEndInFlight = false
    /// 一次拖动的 engage 锚点：只锁一次，中途不再凭 offset/inset 阈值清掉。
    private var pullEngageTranslation: CGFloat?
    /// 下拉头拉入高度（指示固定 84 高，CustomPullRefreshController.pullInHeight 同款口径）。
    private static let pullInHeight: CGFloat = 84
    /// r24-#2：切号重拉进行中时空态显加载占位（D5 3 列灰色缩略图），
    /// 而非“还没有照片”。
    private var isReloadingPhotos = false
    private var diaryEntriesValue: [Entry]
    private var photosValue: [BearyProfilePhotoItem]
    private var photosHasMore: Bool
    private var photosFetching = false
    /// 翻页失败持续态：true 时尾部多一节重试入口；只由显式点按清掉，
    /// fetchNextPageIfNeeded 有本旗守门，willDisplay 不自动重拉（见守门处注释）。
    private var photosPageLoadFailed = false
    /// 翻页加载中脚部已插节：true 时尾部一节显示共享脚部的三个跳动点。
    /// 只与实际插节／删节同步改（见 insertPhotosLoadingFooterIfNeeded 与
    /// 回包各分支），数据源节数以本旗＋失败旗为准；首拉（reloadPhotosFirstPage）
    /// 与空相册续拉不插本节（空态另有骨架占位／重试按钮）。
    private var photosFooterLoadingShown = false
    /// 失败静默自动重试一次（2026-11-22 Li 定，盲盒 poolSilentRetried 同款口径）：
    /// 每批翻页首次失败先静默重拉同一页，再失败才落失败态；每批（自动续拉／
    /// 点按重试／灯箱续页）各一次。
    private var photosSilentRetried = false
    /// 03：空相册续拉失败持续态——照片为 0 时重试节插进已被隐藏的网格里
    /// 看不见，改由空态区的重试按钮承载；只由显式点按清掉，不走第 1 节。
    private var photosEmptyLoadFailed = false
    /// 08：iPad 内容列 600 居中（≥821）／全宽（≤820）的网格宽约束，
    /// viewDidLayoutSubviews 里按实宽更新，见 updatePhotosGridWidth。
    private var collectionViewWidthConstraint: NSLayoutConstraint?
    /// 第 22 轮 B5：当前打开的灯箱（弱引用；重滤撤下失效照片时用）。
    private weak var presentedViewer: BearyEntryImageViewerViewController?
    var onOpenEntry: ((Entry) -> Void)?
    /// r17-C6：容器提供的最新日记（返回时按日记 ID 重算照片索引用）——
    /// 个人页点“更多照片”时接线，返回当前 photoWallSourceEntries 排序后
    /// 的展示日记与 hasMore；未接线时返回不刷新（旧行为）。
    var onRefreshEntries: (() -> (entries: [Entry], hasMore: Bool))?
    /// r17-C6：当前照片是否来自磁盘快照（未被新回包确认前）、是否已有
    /// 新回包确认、刷新失败时是否只拉到一部分。
    private var photosFromCache = false
    private var photosFreshConfirmed = false
    /// r17-C6：正显快照时后台刷新失败——此时才标“显示的是上次的数据”，
    /// 刷新尚未失败前不标（快照只是先恢复，不等于已失败）。
    private var photosRefreshFailed = false
    /// r26-#2：快照里游标尚未覆盖的照片——从磁盘快照恢复、其日记还不
    /// 在已拉范围内的照片。续拉／重滤重建只认已拉日记，这些照片保留
    /// 在末尾，游标到达其范围后按日记 ID 替换或移除；翻到底仍未出现
    /// 即丢弃。只缓存本人页（与快照同口径）。
    private var pendingCachedPhotos: [BearyProfilePhotoItem] = []

    /// 体验检查第 11 项：照片按月份分节——扁平 photosValue 仍是唯一事实
    /// 来源（灯箱／快照／签名全走它），月份节只由它派生，不另存一份
    /// 列表；createdAt 缺失（nil 或 ≤0）的照片收进尾节“日期未知”。
    private struct PhotoMonthSection {
        var key: String
        var title: String
        var items: [BearyProfilePhotoItem]
    }

    /// 月份标题格式（“yyyy年M月”口径，
    /// 只取年月）；主线程使用，与 BearyAPI timeFormatter 同款做法。
    /// 2026-11-21 日期完全本地化：走共享 helper，跟 App 语言；时区沿用
    /// 既有行为（原来没写时区，跟设备走）；中文输出与改前一致。
    private static var photoMonthFormatter: DateFormatter {
        BearyLocalizedDate.formatter(template: "yyyyMMMM", zhFormat: "yyyy年M月")
    }

    private var photoSections: [PhotoMonthSection] {
        var byMonth: [String: [BearyProfilePhotoItem]] = [:]
        var titles: [String: String] = [:]
        var order: [String] = []
        var unknown: [BearyProfilePhotoItem] = []
        let calendar = Calendar.current
        for photo in photosValue {
            guard let ms = photo.entry.createdAt, ms > 0 else {
                unknown.append(photo)
                continue
            }
            let date = Date(millisecondsSince1970: ms)
            let components = calendar.dateComponents([.year, .month], from: date)
            let key = String(format: "%04d-%02d", components.year ?? 0, components.month ?? 0)
            if byMonth[key] == nil {
                order.append(key)
                titles[key] = Self.photoMonthFormatter.string(from: date)
            }
            byMonth[key, default: []].append(photo)
        }
        // photosValue 已按 createdAt 倒序，order 首次出现即倒序；仍按 key
        // 倒序排一次，防乱序输入冲掉月份顺序；节内顺序沿用 photosValue。
        var sections: [PhotoMonthSection] = order.sorted(by: >).compactMap { key in
            guard let items = byMonth[key], !items.isEmpty else { return nil }
            return PhotoMonthSection(key: key, title: titles[key] ?? key, items: items)
        }
        if !unknown.isEmpty {
            sections.append(PhotoMonthSection(key: "unknown", title: "日期未知", items: unknown))
        }
        return sections
    }

    /// 翻页尾部节的下标（失败重试格／加载中三点共用一节，互斥出现，
    /// 只在 photosPageLoadFailed 或 photosFooterLoadingShown 时存在）：
    /// 照片节数，不再是写死的 1。
    private var photosRetrySectionIndex: Int { photoSections.count }

    /// 分节下标 → 灯箱用的扁平下标（灯箱仍持扁平数组，本换算只做桥接）。
    private func flatIndex(for indexPath: IndexPath) -> Int {
        var flat = indexPath.item
        for section in photoSections.prefix(indexPath.section) { flat += section.items.count }
        return flat
    }

    /// 灯箱用的扁平下标 → 分节下标（关场回格、续拉新格定位用）。
    private func indexPath(forFlatIndex flat: Int) -> IndexPath? {
        var remaining = flat
        for (section, group) in photoSections.enumerated() {
            if remaining < group.items.count { return IndexPath(item: remaining, section: section) }
            remaining -= group.items.count
        }
        return nil
    }

    /// 第七轮审计 08：权限重验在途守门——防同一时刻重复拉 /friends/state；
    /// permissionsGeneration＋发起时 viewer id 守旧回包（与设置页
    /// meGeneration、通知页 snapshotGeneration 同款口径）；在途时又来的
    /// 触发只记 pending，本轮结束后再跑一遍，防切号窗口漏验。
    private var permissionsLoading = false
    private var permissionsGeneration = 0
    private var permissionsRevalidationPending = false

    /// 审计-个人页设置：全量照片页同样走互关过滤（调用方按实时 followState 传；
    /// 默认 false，与旧行为一致——旧行为下初始 entries 已由调用方过滤，
    /// 续拉页此前漏传互关态，本处补上）。
    init(authorIdValue: Int?, isOwnProfileValue: Bool, initialEntries: [Entry], diaryHasMoreValue: Bool, onOpenEntryValue: ((Entry) -> Void)?, isMutualFriendValue: Bool = false, isMutualFriendProvider: (() -> Bool)? = nil) {
        self.authorIdValue = authorIdValue
        self.ownProfileValue = isOwnProfileValue
        self.mutualFriendValue = isMutualFriendValue
        self.mutualFriendProvider = isMutualFriendProvider
        self.viewerIdAtOpen = SessionManager.shared.currentUser?.id
        self.diaryEntriesValue = initialEntries
        self.photosValue = BearyProfileViewController.profilePhotoItems(from: initialEntries, isOwnProfile: isOwnProfileValue, isMutualFriend: isMutualFriendProvider?() ?? isMutualFriendValue)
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
        NotificationCenter.default.removeObserver(self, name: .bearyUserDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyFriendsChanged, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    /// 共用件 BearyTopBar：返回＋标题走共享件；标题是动态计数
    ///（照片 · N 张，见 setTitleTextFaded），初始空、由 updateTitleAndEmpty 填。
    /// 标题仍允许换到 2 行（见下 numberOfLines），栏高 ≥44、常态 44
    ///（defaultHigh 等式，见 viewDidLoad），原行为保持。
    private lazy var topBarView: BearyTopBar = {
        let bar = BearyTopBar(onBack: { [weak self] in
            self?.backButtonTapped()
        })
        // 无障碍：标题允许换到 2 行——长标题＋计数在左右限位内先换行，
        // 而不是单行直接截断；纵向仍由 cappedFont 封顶，见顶栏约束。
        bar.titleLabel.numberOfLines = 2
        return bar
    }()

    private lazy var collectionView: UICollectionView = {
        let layoutValue = UICollectionViewFlowLayout()
        layoutValue.minimumInteritemSpacing = 8
        layoutValue.minimumLineSpacing = 8
        layoutValue.sectionInset = UIEdgeInsets(top: 16, left: BearySpace.lg, bottom: 20, right: BearySpace.lg)
        let collectionValue = UICollectionView(frame: .zero, collectionViewLayout: layoutValue)
        collectionValue.translatesAutoresizingMaskIntoConstraints = false
        collectionValue.backgroundColor = BearyColors.bg
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        collectionValue.delaysContentTouches = false
        collectionValue.delegate = self
        collectionValue.dataSource = self
        collectionValue.register(BearyProfilePhotoCell.self, forCellWithReuseIdentifier: "BearyProfilePhotoCell")
        collectionValue.register(BearyProfilePhotosLoadMoreFooterCell.self, forCellWithReuseIdentifier: "BearyProfilePhotosLoadMoreFooterCell")
        collectionValue.register(BearyProfilePhotosMonthHeaderView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: "BearyProfilePhotosMonthHeader")
        return collectionValue
    }()

    private let emptyLabel = BearyEmptyLabel.make(text: "还没有照片", font: BearyDynamicType.smallBodyFont())

    /// 03：空相册失败时的重试按钮——重试节在网格里，照片为 0 时网格整个
    /// 隐藏、节看不见，空态下只能由这个按钮承载重试入口。
    /// 审计 r2 ①-8：改 BearyHit44Button（BearyNativeCommon.swift:383–390），
    /// 热区外扩到 ≥44pt；15pt scaled 文字与按压反馈保留，视觉不动。
    private lazy var emptyRetryButton: BearyHit44Button = {
        let buttonValue = BearyHit44Button(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle("重试", for: .normal)
        buttonValue.setTitleColor(BearyColors.ink, for: .normal)
        buttonValue.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15))
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.accessibilityLabel = "照片没加载出来，点按重试"
        buttonValue.isHidden = true
        buttonValue.addTarget(self, action: #selector(emptyRetryButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    /// D5（审计 r2）：加载期 3 列灰色缩略图占位——照片为 0 且仍在拉取时
    /// 显 2 行 × 3 列灰色方块（锚在 collectionView 上，与真实网格同列宽／
    /// 同间距 8／同圆角 12，宽屏跟 600 居中走），不写「加载中…」文字、
    /// 不套日记卡骨架；失败／确认空态时隐藏。纯静态占位，无扫光动画。
    private lazy var photosLoadingPlaceholderView: UIView = {
        let containerValue = UIView()
        containerValue.translatesAutoresizingMaskIntoConstraints = false
        containerValue.isHidden = true
        containerValue.isAccessibilityElement = false
        containerValue.accessibilityElementsHidden = true
        let outerStack = UIStackView()
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        outerStack.axis = .vertical
        outerStack.spacing = 8
        outerStack.distribution = .fillEqually
        for _ in 0..<2 {
            let rowStack = UIStackView()
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            rowStack.axis = .horizontal
            rowStack.spacing = 8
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
    private let photosStatusLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.backgroundColor = BearyColors.bg
        labelValue.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.textAlignment = .center
        return labelValue
    }()

    /// 体验检查第 11 项：年月快速跳转条——横向月份 chip（多于 1 个月节
    /// 时才出现，单月／无照片时高度 0 不占位）；点按滚到对应月份节头。
    private let monthJumpScrollView: UIScrollView = {
        let scrollValue = UIScrollView()
        scrollValue.translatesAutoresizingMaskIntoConstraints = false
        scrollValue.showsHorizontalScrollIndicator = false
        scrollValue.isHidden = true
        return scrollValue
    }()

    private let monthJumpStackView: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = 8
        stackValue.alignment = .center
        return stackValue
    }()

    private var monthJumpHeightConstraint: NSLayoutConstraint?
    /// 上次按月份节建 chip 时的节 key 串——节不变不重建，保跳转条滚动位置。
    private var lastMonthJumpKeys = ""

    private var photosStatusHeightConstraint: NSLayoutConstraint?
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        view.addSubview(topBarView)
        view.addSubview(collectionView)
        collectionView.addSubview(pullView)
        view.addSubview(emptyLabel)
        view.addSubview(emptyRetryButton)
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
            monthJumpStackView.topAnchor.constraint(equalTo: monthJumpScrollView.contentLayoutGuide.topAnchor, constant: 6),
            monthJumpStackView.bottomAnchor.constraint(equalTo: monthJumpScrollView.contentLayoutGuide.bottomAnchor, constant: -6),
            monthJumpStackView.leadingAnchor.constraint(equalTo: monthJumpScrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            monthJumpStackView.trailingAnchor.constraint(equalTo: monthJumpScrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            monthJumpStackView.heightAnchor.constraint(equalToConstant: 28),
        ])
        // 08：网格不再左右钉满页面——宽约束由 updatePhotosGridWidth 按实宽
        // 定（≥821 取 600 居中，≤820 取全宽），见 viewDidLayoutSubviews。
        collectionViewWidthConstraint = collectionView.widthAnchor.constraint(equalToConstant: view.bounds.width)
        NSLayoutConstraint.activate([
            topBarView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBarView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBarView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // 无障碍：第 7 轮好友顶栏同款口径——顶栏不再钉死 44，只定最小
            // 高；标题上下约束撑高顶栏，默认字号下仍为 44。新增照片逐项
            // 动画的减动效短路已存在，本支不动它。
            topBarView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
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
            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyRetryButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyRetryButton.topAnchor.constraint(equalTo: emptyLabel.bottomAnchor, constant: 12),
            // 审计 r2 ①-8：空态重试钮视觉帧本身未达 44，补 ≥44 宽高约束
            //（BearyComposerPickers stateRetryButton 同款口径）；热区由
            // BearyHit44Button 的 point(inside:) 外扩兜底，视觉不动。
            emptyRetryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            emptyRetryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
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
        // 钉死 44；大字号时标题的 required 上下不等式把下限抬高，定值等式
        // 让位、栏随字长高，“栏随字长高”意图不动，只把常态高度定下来。
        // 件内 heightConstraint 本是 required 等式，在此降为 defaultHigh。
        topBarView.heightConstraint.priority = .defaultHigh
        updateTitleAndEmpty()
        // 第七轮审计 08：权限重验订阅——回前台（对方可能在页开着时取关）、
        // 账号变化、好友关系变化时都重算 own／mutual；值在打开时是新的，
        // 过期窗口只限一次打开会话内，触发频率低，不另加节流。
        NotificationCenter.default.addObserver(self, selector: #selector(handlePermissionsMayHaveChanged), name: .bearyUserDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handlePermissionsMayHaveChanged), name: .bearyFriendsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handlePermissionsMayHaveChanged), name: UIApplication.willEnterForegroundNotification, object: nil)
        // 空相册自动续拉：首批无可见照片但仍有下一页时，零格使 willDisplay
        // 永不触发，必须在此主动拉起首轮续拉（见 fetchMoreWhileEmptyIfNeeded）。
        fetchMoreWhileEmptyIfNeeded()
        // r17-C6：首屏照片是新回包确认的即落快照；首屏无照片时先恢复上次
        // 已确认的照片列表（前几篇没图时不再空白等续拉），后台续拉回包后替换。
        if ownProfileValue, !photosValue.isEmpty {
            savePhotosSnapshotIfNeeded()
        }
        restoreCachedPhotosIfNeeded()
        // 第 22 轮 B5：回前台重滤（后台期间关系可能已变）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleForegroundRefilter), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // r24-#2：切号核对先行——身份变了清旧照重拉并直接返回；互关重滤
        // 只对同身份的已拉数据重算，两者不可颠倒（见 refreshPhotosForViewerChange）。
        let currentViewerId = SessionManager.shared.currentUser?.id
        guard currentViewerId == viewerIdAtOpen else {
            refreshPhotosForViewerChange(currentViewerId: currentViewerId)
            return
        }
        // r17-C6：删图/换图后返回本页——向容器取最新日记，按日记 ID 重算
        // 照片索引（删掉的图不再显示、换图后新 key 生效）；索引无变化时
        // 不 reload、不闪。旧行为无 viewWillAppear，删图后本页一直残留旧图。
        // 第 22 轮 B5：重算走实时互关态（currentMutualFriend），不沿用进页旧值；
        // 无容器刷新时也不直接返回，仍走下面的实时重滤。
        if let fresh = onRefreshEntries?() {
            // 第 12 轮审计 5：父页只给第一页，整批覆盖会丢掉照片页自己续拉的
            // 后续页。按日记 ID 合并：父页范围内的条目以父页新版为准（删图/
            // 换图生效），超出父页尾游标的旧条目保留；父页已确认无更多页时
            // 才整批替换。日记按 createdAt 倒序、id 倒序排列（与续拉游标同口径）。
            let mergedEntries: [Entry]?
            if fresh.hasMore, let tail = fresh.entries.last,
               let tailCreated = tail.createdAt, let tailId = tail.id {
                let freshIds = Set(fresh.entries.compactMap { $0.id })
                let kept = diaryEntriesValue.filter { entry in
                    guard let id = entry.id, !freshIds.contains(id) else { return false }
                    let created = entry.createdAt ?? 0
                    return created < tailCreated || (created == tailCreated && id < tailId)
                }
                mergedEntries = fresh.entries + kept
            } else if fresh.hasMore {
                // 有更多页却无尾游标，父页数据异常，不动本页列表。
                mergedEntries = nil
            } else {
                mergedEntries = fresh.entries
            }
            if let mergedEntries {
                // r26-#2：合并后的新索引再按已拉范围核对快照——父页范围
                // 之外的快照照片保留，不因返回一次就闪回加载占位。
                let newPhotos = mergeUncoveredCachedPhotos(
                    BearyProfileViewController.profilePhotoItems(from: mergedEntries, isOwnProfile: ownProfileValue, isMutualFriend: currentMutualFriend),
                    fetchedEntries: mergedEntries,
                    hasMore: fresh.hasMore ? photosHasMore : false
                )
                // 签名须在提交新模型前算——先提交再比会恒等、永不 reload。
                let signatureChanged = photosSignature(newPhotos) != photosSignature(photosValue)
                // 第 26 轮审计 #22：签名（ID＋图片 key）不变时也要提交新模型——
                // 纯文字编辑、liveVideos 关联变化、父页 hasMore 由真变假都不
                // 改签名，旧模型会让灯箱（liveVideos／查看日记）与「还有更多」
                // 一直读旧值；reloadData 只在签名变时，滚动位置不动；快照签名不变时也跟新 Entry 落盘（第 18 轮 #4）。
                diaryEntriesValue = mergedEntries
                // 父页“无更多页”才可信——本页此前已翻到尾时父页的 hasMore
                // 仍为 true，不得把已确认的翻到尾翻回有更多页。
                if !fresh.hasMore { photosHasMore = false }
                photosValue = newPhotos
                if signatureChanged {
                    // r26-#2：仍有未覆盖的快照照片时仍是缓存态，未确认前
                    // 不标“新回包确认”。
                    photosFromCache = !pendingCachedPhotos.isEmpty
                    photosFreshConfirmed = pendingCachedPhotos.isEmpty
                    photosRefreshFailed = false
                    photosPageLoadFailed = false
                    collectionView.reloadData()
                    updateTitleAndEmpty()
                    updatePhotosStatusLabel()
                    if ownProfileValue, !newPhotos.isEmpty {
                        savePhotosSnapshotIfNeeded()
                    }
                } else {
                    // 第 18 轮 #4：签名不变也跟新 Entry 落盘，否则快照里的
                    // 旧 Entry 会让冷启动恢复后的灯箱读到旧 liveVideos。
                    if ownProfileValue, !newPhotos.isEmpty {
                        savePhotosSnapshotIfNeeded()
                    }
                }
            }
        }
        // 第 22 轮 B5：从详情／灯箱回来时关系可能已变（个人页关注态翻转），
        // 按实时互关态与有效公开态重滤一次；无变化时不 reload、不动滚动位置。
        refilterPhotosForCurrentVisibility()
    }

    /// r17-C6：照片索引签名（日记 ID＋图片 key 顺序）——返回时比对，
    /// 任一增删换图即变，触发重建。
    private func photosSignature(_ photos: [BearyProfilePhotoItem]) -> String {
        photos.map { "\($0.entry.id ?? "")|\($0.imageKey)" }.joined(separator: ";")
    }

    /// r26-#2：按已拉日记范围核对快照——续拉／重滤重建只认已拉到的
    /// 日记，快照里游标尚未覆盖的照片保留在末尾；游标到达其范围后
    /// 按日记 ID 替换或移除（已拉到该篇即以新索引为准）；翻到底仍
    /// 未出现即已删／不可见，丢弃。空态只在翻到底且无保留照片时才显。
    private func mergeUncoveredCachedPhotos(_ freshPhotos: [BearyProfilePhotoItem], fetchedEntries: [Entry], hasMore: Bool) -> [BearyProfilePhotoItem] {
        guard !pendingCachedPhotos.isEmpty else { return freshPhotos }
        let fetchedIds = Set(fetchedEntries.compactMap { $0.id })
        let tail = fetchedEntries.last
        var kept: [BearyProfilePhotoItem] = []
        for photo in pendingCachedPhotos {
            guard let entryId = photo.entry.id, !entryId.isEmpty else { continue }
            // 已拉到该篇：新索引为准，快照旧照丢弃（删图／换图生效）。
            if fetchedIds.contains(entryId) { continue }
            // 翻到底：游标之后已无日记，未出现即已删／不可见，丢弃。
            if !hasMore { continue }
            if let tail, let tailCreated = tail.createdAt, let tailId = tail.id {
                let created = photo.entry.createdAt ?? 0
                // 比已拉最旧一篇更旧：游标尚未覆盖，保留到后续页再核对；
                // 在已拉范围内却没出现：已删／不可见，丢弃。
                if created < tailCreated || (created == tailCreated && entryId < tailId) {
                    kept.append(photo)
                }
                continue
            }
            // 无尾游标（尚未拉到任何日记）：无法核对，全部保留。
            kept.append(photo)
        }
        pendingCachedPhotos = kept
        guard !kept.isEmpty else { return freshPhotos }
        // 保留的快照照片一律比已拉范围更旧，接在新索引末尾。
        let freshKeys = Set(freshPhotos.map { $0.imageKey })
        return freshPhotos + kept.filter { !freshKeys.contains($0.imageKey) }
    }

    /// r17-C6：快照态提示行——缓存+刷新失败显“显示的是上次的数据”，
    /// 其余塌掉不占位。
    /// r26-#4：本行改为覆盖层（见 viewDidLoad），高度 0↔20 不再顶动网格；
    /// 翻页失败不再经本行提示，尾部重试节＋toast 已承载（见失败分支）。
    private func updatePhotosStatusLabel() {
        let text: String?
        if photosFromCache, photosRefreshFailed {
            text = NSLocalizedString("common.showing_previous_content", comment: "")
        } else {
            text = nil
        }
        if let text = text {
            photosStatusLabel.text = text
            photosStatusHeightConstraint?.constant = 20
        } else {
            photosStatusLabel.text = nil
            photosStatusHeightConstraint?.constant = 0
        }
    }

    /// r17-C6：首屏照片索引落盘——日记 ID＋图片 key＋顺序（上限 60 张），
    /// 索引指向的日记一并存（只为灯箱“查看日记”解析 Entry）；缩略图
    /// 本身不落盘，走现有 BearyImageLoader 图片缓存。只缓存本人页。
    private func savePhotosSnapshotIfNeeded() {
        guard ownProfileValue, let accountId = SessionManager.shared.currentUser?.id,
              let authorId = authorIdValue, !photosValue.isEmpty else { return }
        let capped = Array(photosValue.prefix(BearyProfilePhotosCache.snapshotPhotoLimit))
        let items = capped.compactMap { photo -> BearyProfilePhotosCache.PhotoIndexItem? in
            guard let entryId = photo.entry.id, !entryId.isEmpty else { return nil }
            return BearyProfilePhotosCache.PhotoIndexItem(entryId: entryId, imageKey: photo.imageKey)
        }
        guard !items.isEmpty else { return }
        var seenIds = Set<String>()
        var entries: [Entry] = []
        for photo in capped {
            guard let entryId = photo.entry.id, !entryId.isEmpty, !seenIds.contains(entryId) else { continue }
            seenIds.insert(entryId)
            entries.append(photo.entry)
        }
        BearyProfilePhotosCache.save(
            accountId: accountId,
            sessionGeneration: SessionManager.shared.currentSessionGeneration,
            authorId: authorId,
            items: items,
            entries: entries,
            hasMore: photosHasMore
        )
    }

    /// r17-C6：首屏无照片时先恢复上次已确认的照片列表——只有新回包尚未
    /// 确认时才贴快照；新回包一到即以新索引为准，旧快照不再贴。
    private func restoreCachedPhotosIfNeeded() {
        guard ownProfileValue, photosValue.isEmpty, !photosFreshConfirmed,
              let accountId = SessionManager.shared.currentUser?.id,
              let authorId = authorIdValue else { return }
        // r13-#1：发起时捕获账号 id、会话代次、照片代次——切号落在读盘
        // 窗口内时，旧身份的合法快照不得贴到新身份页面；完成闭包里
        // 三项全部复核通过才允许更新（与首拉／续拉的代次守卫同款口径）。
        let sessionGeneration = SessionManager.shared.currentSessionGeneration
        let generation = photosGeneration
        BearyProfilePhotosCache.load(accountId: accountId, sessionGeneration: sessionGeneration, authorId: authorId) { [weak self] snap in
            guard let self = self, let snap = snap, !self.photosFreshConfirmed, self.photosValue.isEmpty,
                  SessionManager.shared.currentUser?.id == accountId,
                  SessionManager.shared.currentSessionGeneration == sessionGeneration,
                  generation == self.photosGeneration else { return }
            var entriesById: [String: Entry] = [:]
            for entry in snap.entries {
                if let entryId = entry.id, !entryId.isEmpty { entriesById[entryId] = entry }
            }
            var restored: [BearyProfilePhotoItem] = []
            for item in snap.items {
                if let entry = entriesById[item.entryId] {
                    restored.append(BearyProfilePhotoItem(entry: entry, imageKey: item.imageKey))
                }
            }
            guard !restored.isEmpty else { return }
            self.photosValue = restored
            // r26-#2：恢复的快照照片进待确认集，续拉核对游标范围后再
            // 逐张替换或移除，不在首个无图续页回包时整批丢掉。
            self.pendingCachedPhotos = restored
            self.photosFromCache = true
            // exp2-#7：快照恢复同时回填续拉游标——快照存的 hasMore 与 entries
            // 此前只用来拼照片：diaryEntriesValue 仍空、photosHasMore 仍是进页
            // 旧值，续拉在取尾游标处取不到就把 hasMore 置 false 静默返回，
            // 第 61 张起再也拉不到。本处把 snap.entries 按 id 去重并进
            // diaryEntriesValue（按 createdAt／id 倒序，与续拉游标同口径），
            // photosHasMore 任一来源为真即有更多页（快照的“已翻到尾”只在
            // 未确认新回包时可信，已确认翻到尾时本恢复根本不跑，见上守门）；
            // 滚到底即可继续拉下一页，断网时走已有失败态（toast＋重试节＋
            // “显示的是上次的数据”）。新回包一到仍整批覆盖（见首拉成功分支）。
            self.photosHasMore = snap.hasMore || self.photosHasMore
            var seenEntryIds = Set(self.diaryEntriesValue.compactMap { $0.id })
            var mergedEntries = self.diaryEntriesValue
            for entry in snap.entries {
                guard let entryId = entry.id, !entryId.isEmpty, !seenEntryIds.contains(entryId) else { continue }
                seenEntryIds.insert(entryId)
                mergedEntries.append(entry)
            }
            mergedEntries.sort {
                let leftCreated = $0.createdAt ?? 0
                let rightCreated = $1.createdAt ?? 0
                if leftCreated != rightCreated { return leftCreated > rightCreated }
                return ($0.id ?? "") > ($1.id ?? "")
            }
            self.diaryEntriesValue = mergedEntries
            self.collectionView.reloadData()
            self.updateTitleAndEmpty()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePhotosGridWidth()
        if collectionView.bounds.width > 0 && pullView.frame.width != collectionView.bounds.width {
            pullView.frame.size.width = collectionView.bounds.width
        }
    }

    /// 08：网格宽按实宽定——仅 iPad 且页面宽度 ≥821 时 600 居中、其余时全宽，与全站
    /// iPad 口径一致；只在目标宽变化时改约束并失效布局，不反复触发。
    private func updatePhotosGridWidth() {
        let targetWidth: CGFloat = BearyDesktop.isWide(view.bounds.width) ? 600 : view.bounds.width
        guard collectionViewWidthConstraint?.constant != targetWidth else { return }
        collectionViewWidthConstraint?.constant = targetWidth
        collectionView.collectionViewLayout.invalidateLayout()
    }

    @objc private func emptyRetryButtonTapped() {
        retryNextPage()
    }

    @objc private func handlePermissionsMayHaveChanged() {
        revalidatePermissions()
    }

    /// 第七轮审计 08：权限重验——own 按当前登录账号同步重算（作者 id 与
    /// 当前账号一致才是本人，未登录即非本人）；他人页的互关态实时拉
    /// /friends/state（与个人页 refreshFollowState 同接口同口径），
    /// fail-closed：拉取失败不清空、不扩权，沿用旧态，下次触发时再试。
    /// 本人页不拉互关态（仅好友篇本来就可见）。新状态一到立即重滤。
    private func revalidatePermissions() {
        guard !permissionsLoading else {
            permissionsRevalidationPending = true
            return
        }
        let viewerId = SessionManager.shared.currentUser?.id
        if let authorId = authorIdValue {
            ownProfileValue = (viewerId != nil && authorId == viewerId)
        }
        guard let viewerId = viewerId, !ownProfileValue, let authorId = authorIdValue else {
            // 未登录时互关态直接按非互关重滤（游客只看公开篇）；本人页／
            // 无作者 id 时不拉 state，只按同步重算后的 own 值重滤。
            if viewerId == nil { mutualFriendValue = false }
            applyPermissionsFilter()
            return
        }
        permissionsLoading = true
        permissionsGeneration += 1
        let requestGeneration = permissionsGeneration
        let viewerIdAtRequest = viewerId
        BearyAPI.shared.fetchFollowState(userId: authorId) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.permissionsLoading = false
                // 旧回包／切号后回包不得覆盖新态；本轮若又有触发等着，跑完再补一遍。
                defer {
                    if strongSelf.permissionsRevalidationPending {
                        strongSelf.permissionsRevalidationPending = false
                        strongSelf.revalidatePermissions()
                    }
                }
                guard requestGeneration == strongSelf.permissionsGeneration,
                      viewerIdAtRequest == SessionManager.shared.currentUser?.id else { return }
                switch result {
                case .success(let state):
                    let newState = BearyFollowState(response: state)
                    if case .mutual = newState {
                        strongSelf.mutualFriendValue = true
                    } else {
                        strongSelf.mutualFriendValue = false
                    }
                    strongSelf.applyPermissionsFilter()
                case .failure:
                    // 刷新失败不清空、不扩权：沿用旧态（与个人页 refreshFollowState
                    // “已有态时刷新失败仍不清空”同口径），下次触发时再试。
                    break
                }
            }
        }
    }

    /// 按当前权限值重滤已加载内容：丢掉查看资格的照片立即消失（仅重算
    /// photosValue，diaryEntriesValue 保留全量——互关恢复后重滤即回，
    /// 不用重新拉网）。过滤结果有变且灯箱正开着时关掉灯箱：灯箱按打开时
    /// 的快照导航，“查看日记”再按旧下标取 photosValue 会串到别篇。
    private func applyPermissionsFilter() {
        // r26-#2：重滤重建同样只认已拉日记，游标未覆盖的快照照片保留。
        let refiltered = mergeUncoveredCachedPhotos(
            BearyProfileViewController.profilePhotoItems(from: diaryEntriesValue, isOwnProfile: ownProfileValue, isMutualFriend: mutualFriendValue),
            fetchedEntries: diaryEntriesValue,
            hasMore: photosHasMore
        )
        guard refiltered.map({ $0.imageKey }) != photosValue.map({ $0.imageKey }) else { return }
        // 分页失败态转空态失败态：重滤把照片滤空时，尾部重试节随隐藏的
        // 网格一起看不见、空态又只认 photosEmptyLoadFailed——不转会让
        // “加载中…”卡死且无重试入口；两态须在 reloadData 之前一起转，
        // 让数据源只报 1 节、空态现出重试按钮；重试走空态入口、不删节。
        // 与 #1243 的重滤同款。
        if refiltered.isEmpty, photosPageLoadFailed {
            photosPageLoadFailed = false
            photosEmptyLoadFailed = true
        }
        photosValue = refiltered
        collectionView.reloadData()
        updateTitleAndEmpty()
        if presentedViewController is BearyEntryImageViewerViewController {
            presentedViewController?.dismiss(animated: BearyMotion.animated(true), completion: nil)
        }
    }

    @objc private func handleForegroundRefilter() {
        refilterPhotosForCurrentVisibility()
    }

    /// r24-#2：身份已变——先隐藏旧照片（清空模型并刷新、显加载态），再按
    /// 新身份重算权限（本人／互关）并从首拉取照片列表；旧身份在途请求凭
    /// 代次丢弃。常规路径下切号前本页 modal 已关，本处是缺口兜底。
    private func refreshPhotosForViewerChange(currentViewerId: Int?) {
        viewerIdAtOpen = currentViewerId
        photosGeneration += 1
        let generation = photosGeneration
        ownProfileValue = (currentViewerId != nil && currentViewerId == authorIdValue)
        mutualFriendValue = false
        diaryEntriesValue = []
        photosValue = []
        // r26-#2：切号即清待确认的快照照片与缓存态，旧身份的快照不
        // 得合并进新身份的页面。
        pendingCachedPhotos = []
        photosFromCache = false
        photosRefreshFailed = false
        photosHasMore = false
        photosFetching = false
        photosPageLoadFailed = false
        photosFooterLoadingShown = false
        photosSilentRetried = false
        // 合入时补：03 空态失败态也是旧账号的残留状态，切号即清，否则重拉
        // 期间空态会把旧失败画出来（分支基线早于 03，未处理此旗）。
        photosEmptyLoadFailed = false
        isReloadingPhotos = true
        collectionView.reloadData()
        updateTitleAndEmpty()
        guard let authorId = authorIdValue else {
            isReloadingPhotos = false
            updateTitleAndEmpty()
            return
        }
        guard !ownProfileValue, currentViewerId != nil else {
            // 本人或游客：互关态即 false（本人不看互关，游客无关系），直接首拉。
            reloadPhotosFirstPage(authorId: authorId, generation: generation)
            return
        }
        // 他人页＋已登录：互关态须实时取（Profile 页 refreshFollowState 同款
        // 接口）；失败按非互关 fail-closed，只拉公开篇，不把失败画成互关。
        BearyAPI.shared.fetchFollowState(userId: authorId) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self, generation == strongSelf.photosGeneration else { return }
                if case .success(let state) = result, case .mutual = BearyFollowState(response: state) {
                    strongSelf.mutualFriendValue = true
                }
                strongSelf.reloadPhotosFirstPage(authorId: authorId, generation: generation)
            }
        }
    }

    /// r24-#2：按新身份从首拉取照片（Profile 页首拉同款：
    /// fetchEntries(scope: .author, limit: 50)，不带 before 游标）。
    private func reloadPhotosFirstPage(authorId: Int, generation: Int) {
        photosHasMore = true
        photosFetching = true
        BearyAPI.shared.fetchEntries(scope: .author(authorId), limit: 50) { [weak self] result in
            DispatchQueue.main.async {
                self?.endCustomPullRefresh()
                guard let strongSelf = self, generation == strongSelf.photosGeneration else { return }
                strongSelf.photosFetching = false
                strongSelf.isReloadingPhotos = false
                switch result {
                case .success(let listValue):
                    let fresh = listValue.entries ?? []
                    strongSelf.photosHasMore = fresh.count >= 50
                    strongSelf.diaryEntriesValue = fresh
                    strongSelf.photosValue = BearyProfileViewController.profilePhotoItems(from: fresh, isOwnProfile: strongSelf.ownProfileValue, isMutualFriend: strongSelf.mutualFriendValue)
                    strongSelf.photosPageLoadFailed = false
                    // 合入时补：首拉成功即新回包确认——同 fetchNextPageIfNeeded
                    // 成功分支，清 03 空态失败态与 r17-C6 快照态（分支基线早于
                    // 这两处，未处理；不清则旧快照提示行会贴在新账号新数据上）。
                    strongSelf.photosEmptyLoadFailed = false
                    strongSelf.photosFromCache = false
                    strongSelf.photosFreshConfirmed = true
                    strongSelf.photosRefreshFailed = false
                    strongSelf.collectionView.reloadData()
                    strongSelf.updateTitleAndEmpty()
                    strongSelf.updatePhotosStatusLabel()
                    strongSelf.fetchMoreWhileEmptyIfNeeded()
                case .failure:
                    BearyToast.show(in: strongSelf.view, message: NSLocalizedString("photowall.load_failed", comment: ""))
                    // 合入时改：首拉失败时照片为空，尾部重试节插进隐藏的网格里
                    // 看不见，改走 03 同款空态重试按钮（photosEmptyLoadFailed）；
                    // 分支原样无条件插节，在现行主线下会“加载中…”卡死且无重试入口。
                    if strongSelf.photosValue.isEmpty {
                        strongSelf.photosEmptyLoadFailed = true
                    } else if !strongSelf.photosPageLoadFailed {
                        strongSelf.photosPageLoadFailed = true
                        strongSelf.collectionView.insertSections(IndexSet(integer: strongSelf.photosRetrySectionIndex))
                    }
                    strongSelf.updateTitleAndEmpty()
                }
            }
        }
    }

    /// 116 数据填入动效：标题计数变化时交叉淡变（0.18s，新旧字
    /// 交叠淡入淡出，不动布局、不缩放弹一下）；同值不赋值不重播；减动效或
    /// 未进窗口时直设终值。audit20-A13：旧版先换字再 alpha 0→1 单向淡入，
    /// 旧数字没有淡出，改走 transitionCrossDissolve。
    private func setTitleTextFaded(_ text: String) {
        guard topBarView.titleLabel.text != text else { return }
        guard !UIAccessibility.isReduceMotionEnabled, topBarView.titleLabel.window != nil else {
            topBarView.titleLabel.text = text
            topBarView.titleLabel.alpha = 1
            return
        }
        topBarView.titleLabel.alpha = 1
        UIView.transition(with: topBarView.titleLabel, duration: BearyMotion.localStateDuration, options: .transitionCrossDissolve, animations: {
            self.topBarView.titleLabel.text = text
        })
    }

    /// 116：续拉新格错峰滑入（仅本页新增格、alpha＋y+6、0.26s、
    /// 0.03 步进封顶 0.24s；已有格不重播；减动效直显）。
    private func staggerNewCells(from oldCount: Int) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        collectionView.layoutIfNeeded()
        let newPaths = collectionView.indexPathsForVisibleItems
            .filter { $0.section < photoSections.count && flatIndex(for: $0) >= oldCount }
            .sorted { flatIndex(for: $0) < flatIndex(for: $1) }
        var delay: TimeInterval = 0
        for path in newPaths {
            guard let cell = collectionView.cellForItem(at: path) else { continue }
            cell.alpha = 0
            cell.transform = CGAffineTransform(translationX: 0, y: 6)
            UIView.animate(withDuration: BearyMotion.normal, delay: min(delay, 0.24), options: [.curveEaseOut], animations: {
                cell.alpha = 1
                cell.transform = .identity
            })
            delay += 0.03
        }
    }

    /// 03：空态按状态分流渲染——照片为 0 时：
    /// 加载期（切号重拉中／仍有下一页）显 D5 的 3 列灰色缩略图占位，
    /// 不写「加载中…」文字、不套日记卡骨架；失败显“照片没加载出来”
    /// ＋空态重试按钮；确认取尽（无更多页）才显“还没有照片”。
    /// 失败分支也要调本函数，不能只往隐藏的网格里插重试节。
    private func updateTitleAndEmpty() {
        setTitleTextFaded("照片 · \(photosValue.count) 张")
        // 月份节一变即重算跳转条（本函数是各路数据写回后的公共出口）。
        updateMonthJumpStrip()
        guard photosValue.isEmpty else {
            emptyLabel.isHidden = true
            emptyRetryButton.isHidden = true
            photosLoadingPlaceholderView.isHidden = true
            collectionView.isHidden = false
            return
        }
        collectionView.isHidden = true
        // r24-#2：切号重拉进行中显加载占位，不把“正在拉新账号照片”画成“没有照片”。
        if isReloadingPhotos {
            emptyLabel.isHidden = true
            emptyRetryButton.isHidden = true
            photosLoadingPlaceholderView.isHidden = false
        } else if photosEmptyLoadFailed {
            photosLoadingPlaceholderView.isHidden = true
            emptyLabel.isHidden = false
            emptyLabel.text = "照片没加载出来"
            emptyRetryButton.isHidden = false
        } else if photosHasMore {
            emptyLabel.isHidden = true
            emptyRetryButton.isHidden = true
            photosLoadingPlaceholderView.isHidden = false
        } else {
            photosLoadingPlaceholderView.isHidden = true
            emptyLabel.isHidden = false
            emptyLabel.text = "还没有照片"
            emptyRetryButton.isHidden = true
        }
    }

    /// 体验检查第 11 项：按当前月份节重建跳转条——多于 1 个月节时显
    /// 横向月份 chip（高度 40），单月／无照片时塌到 0 不占位；节 key
    /// 串不变不重建，保跳转条滚动位置（updateTitleAndEmpty 是各路
    /// 数据写回后的公共出口，故跳转条在此处重算）。
    private func updateMonthJumpStrip() {
        let sections = photoSections
        let keys = sections.map { $0.key }.joined(separator: ",")
        guard sections.count > 1 else {
            monthJumpScrollView.isHidden = true
            monthJumpHeightConstraint?.constant = 0
            lastMonthJumpKeys = keys
            return
        }
        monthJumpScrollView.isHidden = false
        monthJumpHeightConstraint?.constant = 40
        guard keys != lastMonthJumpKeys else { return }
        lastMonthJumpKeys = keys
        monthJumpStackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, section) in sections.enumerated() {
            let chip = UIButton(type: .custom)
            chip.translatesAutoresizingMaskIntoConstraints = false
            chip.setTitle(section.title, for: .normal)
            chip.setTitleColor(BearyColors.ink, for: .normal)
            chip.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
            chip.titleLabel?.adjustsFontForContentSizeCategory = true
            chip.backgroundColor = BearyColors.surface2
            chip.layer.cornerRadius = 14
            chip.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpacing.pillHorizontalInset, bottom: 0, right: BearySpacing.pillHorizontalInset)
            chip.heightAnchor.constraint(equalToConstant: 28).isActive = true
            chip.tag = index
            chip.accessibilityLabel = "跳转到\(section.title)"
            chip.addTarget(self, action: #selector(monthJumpChipTapped(_:)), for: .touchUpInside)
            chip.bearyAddPressFeedback()
            monthJumpStackView.addArrangedSubview(chip)
        }
    }

    @objc private func monthJumpChipTapped(_ sender: UIButton) {
        scrollToMonthSection(sender.tag)
    }

    /// 点按月份 chip 滚到对应月份节头——按节 header 的布局位置定
    /// 偏移（不用 scrollToItem，节头会顶到可视区顶沿、header 不被盖住）；
    /// 取不到 header 布局时退回 scrollToItem。
    private func scrollToMonthSection(_ section: Int) {
        guard section >= 0, section < photoSections.count else { return }
        collectionView.layoutIfNeeded()
        let indexPath = IndexPath(item: 0, section: section)
        if let attributes = collectionView.layoutAttributesForSupplementaryElement(ofKind: UICollectionView.elementKindSectionHeader, at: indexPath) {
            let topInset = collectionView.adjustedContentInset.top
            collectionView.setContentOffset(CGPoint(x: 0, y: max(attributes.frame.minY - topInset, -topInset)), animated: BearyMotion.animated(true))
        } else {
            collectionView.scrollToItem(at: indexPath, at: .top, animated: BearyMotion.animated(true))
        }
    }

    /// 空相册自动续拉：照片为空且仍有下一页时继续取页，直到出现照片或
    /// 确认无更多页才停在空态。零格时照片节 willDisplay 永不触发，空态下
    /// 只能由本入口驱动续拉；取页守门与 hasMore 翻转全复用 fetchNextPageIfNeeded
    ///（photosFetching 防重入、不足 50 条即无更多页），不另起循环。
    private func fetchMoreWhileEmptyIfNeeded() {
        guard photosValue.isEmpty else { return }
        fetchNextPageIfNeeded()
    }

    /// 第 22 轮 B5：按实时互关态与公开态重滤（回前台／关系变化／
    /// 续拉后触发）；照片集合无变化时不 reload、不碰滚动位置。
    /// 同步撤下灯箱里已失效的照片（灯箱持有的照片数组是打开时的快照）。
    private func refilterPhotosForCurrentVisibility() {
        let oldKeys = photosValue.map { $0.imageKey }
        // r26-#2：重滤重建同样只认已拉日记，游标未覆盖的快照照片保留。
        let freshPhotos = mergeUncoveredCachedPhotos(
            BearyProfileViewController.profilePhotoItems(from: diaryEntriesValue, isOwnProfile: ownProfileValue, isMutualFriend: currentMutualFriend),
            fetchedEntries: diaryEntriesValue,
            hasMore: photosHasMore
        )
        let freshKeys = freshPhotos.map { $0.imageKey }
        guard freshKeys != oldKeys else {
            return
        }
        // 分页失败态转空态失败态：重滤把照片滤空时，尾部重试节随隐藏的
        // 网格一起看不见、空态又只认 photosEmptyLoadFailed——不转会让
        // “加载中…”卡死且无重试入口；两态须在 reloadData 之前一起转，
        // 让数据源只报 1 节、空态现出重试按钮；重试走空态入口、不删节。
        if freshPhotos.isEmpty, photosPageLoadFailed {
            photosPageLoadFailed = false
            photosEmptyLoadFailed = true
        }
        photosValue = freshPhotos
        collectionView.reloadData()
        updateTitleAndEmpty()
        let removedKeys = Set(oldKeys).subtracting(freshKeys)
        if !removedKeys.isEmpty {
            presentedViewer?.pruneImageKeys(removedKeys)
        }
        // 重滤把照片滤空且仍有下一页时，网格已隐藏、尾部单元格触发不了
        // 分页，不主动续拉会一直停在加载占位；本函数内有 isEmpty 守门，
        // 照片未空时是空操作。
        fetchMoreWhileEmptyIfNeeded()
    }

    // MARK: - 详情返回锚点与定向同步（第三批第 7 项）

    /// 详情打开时记下该篇首张照片相对视口的位置（格顶相对可见区顶）；
    /// 该篇不在墙里时返回 nil（关闭时不恢复）。与广场/时间线同口径，
    /// 只是本页是 collectionView、按篇 id 找首张照片（同篇多图只锚首张）。
    func detailReturnAnchor(for entryId: String) -> CGFloat? {
        guard let index = photosValue.firstIndex(where: { $0.entry.id == entryId }),
              let path = indexPath(forFlatIndex: index) else { return nil }
        collectionView.layoutIfNeeded()
        guard let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return nil }
        return frame.minY - collectionView.contentOffset.y
    }

    /// 详情关闭时把该篇首张照片放回打开时的视口位置；该篇已不在墙里
    /// （删图/翻私密滤掉）、或已在原位（±1pt）时不动。viewWillAppear
    /// 的重算 reload 先于本调用（详情 dismiss 时 appear 在先、onDismissed
    /// 在后），故此处读到的已是重算后的新位置。
    func restoreDetailReturnAnchor(entryId: String, viewportOffset: CGFloat) {
        guard let index = photosValue.firstIndex(where: { $0.entry.id == entryId }),
              let path = indexPath(forFlatIndex: index) else { return }
        collectionView.layoutIfNeeded()
        guard let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return }
        BearyScrollAnchor.restoreDetailReturn(in: collectionView, rowTop: frame.minY, viewportOffset: viewportOffset)
    }

    /// 详情内编辑/可见性变化按 id 定向同步：模型原地改字段后重算照片索引；
    /// 照片不变（只改文字）时不 reload；删图/换图/翻可见性才 reload，
    /// 滚动位置不动（回位由详情关闭的锚点恢复管）。
    func applyEditedEntry(_ entry: Entry) {
        guard let entryId = entry.id,
              let index = diaryEntriesValue.firstIndex(where: { $0.id == entryId }) else { return }
        var patched = diaryEntriesValue[index]
        patched.title = entry.title
        patched.content = entry.content
        patched.images = entry.images
        patched.weather = entry.weather
        patched.locationName = entry.locationName
        patched.locationDistrict = entry.locationDistrict
        patched.locationLatitude = entry.locationLatitude
        patched.locationLongitude = entry.locationLongitude
        patched.quoteId = entry.quoteId
        patched.quote = entry.quote
        if let v = entry.publishedAt { patched.publishedAt = v }
        if let v = entry.editDeadline { patched.editDeadline = v }
        if let v = entry.isPublic { patched.isPublic = v }
        if let v = entry.visibility { patched.visibility = v }
        diaryEntriesValue[index] = patched
        refreshPhotosFromDiaryEntriesIfChanged()
    }

    /// 详情内点赞/收藏/回应变化：网格只画缩略图，不显示这些数，只改
    /// 日记模型（灯箱“查看日记”用的 Entry 即新值），不重渲。
    func applyInteraction(entryId: String, likeCount: Int?, likedByMe: Bool?, bookmarkedByMe: Bool?, emotes: [EmoteCount]?) {
        for index in diaryEntriesValue.indices where diaryEntriesValue[index].id == entryId {
            if let v = likeCount { diaryEntriesValue[index].likeCount = v }
            if let v = likedByMe { diaryEntriesValue[index].likedByMe = v }
            if let v = bookmarkedByMe { diaryEntriesValue[index].bookmarkedByMe = v }
            if let v = emotes { diaryEntriesValue[index].emotes = BearyEmoteOrder.merged(previous: diaryEntriesValue[index].emotes, server: v) }
        }
    }

    /// 乐观删除回滚位点（本批 ①）：remove 时记下的原位；失败时
    /// restoreDeletedEntry 按位插回（index 为 nil 表示当时不在本页）。
    struct PhotosDeleteRemoval {
        let index: Int?
    }

    /// 详情内删帖：按 id 摘日记并重算照片索引，签名变了才 reload。
    /// 乐观删除（本批 ①）：返回摘行前的原位供失败回滚；调用方忽略返回值时行为不变。
    @discardableResult
    func removeDeletedEntry(entryId: String) -> PhotosDeleteRemoval {
        guard let index = diaryEntriesValue.firstIndex(where: { $0.id == entryId }) else { return PhotosDeleteRemoval(index: nil) }
        diaryEntriesValue.removeAll { $0.id == entryId }
        refreshPhotosFromDiaryEntriesIfChanged()
        return PhotosDeleteRemoval(index: index)
    }

    /// 乐观删除失败回滚（本批 ①）：按原位插回（已在时不动，防重复恢复），再重算照片索引。
    func restoreDeletedEntry(_ entry: Entry, removal: PhotosDeleteRemoval) {
        guard let entryId = entry.id, let index = removal.index,
              !diaryEntriesValue.contains(where: { $0.id == entryId }) else { return }
        diaryEntriesValue.insert(entry, at: min(index, diaryEntriesValue.count))
        refreshPhotosFromDiaryEntriesIfChanged()
    }

    /// 详情扇入后按日记重算照片索引：签名变了才 reload（签名不变不碰，
    /// 不动滚动位置）；视图未加载时只改模型。
    private func refreshPhotosFromDiaryEntriesIfChanged() {
        let freshPhotos = BearyProfileViewController.profilePhotoItems(from: diaryEntriesValue, isOwnProfile: ownProfileValue, isMutualFriend: currentMutualFriend)
        guard photosSignature(freshPhotos) != photosSignature(photosValue) else { return }
        photosValue = freshPhotos
        guard isViewLoaded else { return }
        collectionView.reloadData()
        updateTitleAndEmpty()
    }

    private func fetchNextPageIfNeeded(silentRetry: Bool = false) {
        // 04：失败后自动入口守门——失败态下 willDisplay 不再自动重拉，只留
        // 手动重试（尾部重试节 / 空态重试按钮）；点“重试”清掉失败态后才再拉。
        guard photosHasMore, !photosFetching, !photosPageLoadFailed, !photosEmptyLoadFailed, let authorId = authorIdValue else { return }
        // 体验检查第 11 项：游标取最后一条带日期（createdAt > 0）＋id 的
        // 日记——尾篇缺 createdAt 时不再静默停拉，改用更早的有日期篇作
        // 游标继续拉（去重守门防重复取回）；全无有日期篇时才停（无游标可取）。
        guard let cursorEntry = diaryEntriesValue.reversed().first(where: { ($0.createdAt ?? 0) > 0 && $0.id != nil }),
              let lastCreated = cursorEntry.createdAt, let lastId = cursorEntry.id else {
            photosHasMore = false
            return
        }
        // 静默重试复位：每批新翻页各一次；静默重拉本身（silentRetry）不复位，
        // 否则每次失败都复位、循环重拉。
        if !silentRetry {
            photosSilentRetried = false
        }
        photosFetching = true
        // 翻页在途脚部亮三点：willDisplay 里直接插节会撞布局，下一轮
        // 再插；回包已先到（photosFetching 复位）或照片为空时守门跳过。
        DispatchQueue.main.async { [weak self] in self?.insertPhotosLoadingFooterIfNeeded() }
        // r24-#2：代次快照——切号换代后本页旧分页回包在写回前丢弃，
        // 不得把旧账号的下一页追加进新身份的列表；photosFetching 也只由
        // 同代回包复位，不由过期回包乱改。
        let generation = photosGeneration
        BearyAPI.shared.fetchEntries(scope: .author(authorId), limit: 50, before: lastCreated, beforeId: lastId) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self, generation == strongSelf.photosGeneration else { return }
                strongSelf.photosFetching = false
                switch result {
                case .success(let listValue):
                    let fresh = listValue.entries ?? []
                    if fresh.count < 50 {
                        strongSelf.photosHasMore = false
                    }
                    var seenIds = Set<String>()
                    for existingEntry in strongSelf.diaryEntriesValue {
                        if let existingId = existingEntry.id {
                            seenIds.insert(existingId)
                        }
                    }
                    var appended: [Entry] = []
                    for freshEntry in fresh {
                        if let freshId = freshEntry.id, !seenIds.contains(freshId) {
                            seenIds.insert(freshId)
                            appended.append(freshEntry)
                        }
                    }
                    // 续拉页同样按创建时间倒序并案：新页全部更旧，直接追加即可保持倒序。
                    let oldPhotoCount = strongSelf.photosValue.count
                    // 体验检查第 11 项：批量插格前记下旧月份节数——新页跨月
                    // 会新增节，节结构一变就不能只插格（见下 performBatchUpdates 前）。
                    let oldSectionCount = strongSelf.photoSections.count
                    // 第 18 轮①：重滤可能让旧照片因关系变化被移除，
                    // 旧照片 key 留作差分基线（见 performBatchUpdates 前的判断）。
                    let oldKeys = strongSelf.photosValue.map { $0.imageKey }
                    strongSelf.diaryEntriesValue.append(contentsOf: appended)
                    // 第 22 轮 B5：续拉重算走实时互关态（currentMutualFriend），不沿用进页旧值。
                    // r26-#2：重建只认已拉日记，游标尚未覆盖的快照照片保留
                    // 在末尾，不因本页无图就整批丢掉闪回加载占位。
                    strongSelf.photosValue = strongSelf.mergeUncoveredCachedPhotos(
                        BearyProfileViewController.profilePhotoItems(from: strongSelf.diaryEntriesValue, isOwnProfile: strongSelf.ownProfileValue, isMutualFriend: strongSelf.currentMutualFriend),
                        fetchedEntries: strongSelf.diaryEntriesValue,
                        hasMore: strongSelf.photosHasMore
                    )
                    // 07：批量更新只插新增格——reloadData 会让所有可见已有格重走
                    // configure（清图＋转圈再加载），改 insertItems 后已有格保留不重配；
                    // 新页照片只追加在末尾，新增项即 oldPhotoCount..<新总数。
                    // 成功即清持续失败态：尾部重试节（如有）在同一批更新里删掉。
                    let newPhotoCount = strongSelf.photosValue.count
                    let hadRetrySection = strongSelf.photosPageLoadFailed
                    // 加载脚部随本次回包撤下：批量更新里删节、整表刷新前
                    // 先清旗（数据源节数以旗为准，见 insertPhotosLoadingFooterIfNeeded）。
                    let hadLoadingFooterSection = strongSelf.photosFooterLoadingShown
                    strongSelf.photosFooterLoadingShown = false
                    strongSelf.photosPageLoadFailed = false
                    strongSelf.photosEmptyLoadFailed = false
                    strongSelf.updateTitleAndEmpty()
                    // r17-C6：新回包确认后缓存态解除、按新索引落快照；
                    // 确认结果为空（已翻到尾仍无照片）时旧快照失效，下次
                    // 不再先恢复已删的照片，空态由 updateTitleAndEmpty 显。
                    // r26-#2：仍有未覆盖的快照照片时仍是缓存态，未确认前
                    // 不标“新回包确认”。
                    strongSelf.photosFromCache = !strongSelf.pendingCachedPhotos.isEmpty
                    strongSelf.photosFreshConfirmed = strongSelf.pendingCachedPhotos.isEmpty
                    strongSelf.photosRefreshFailed = false
                    strongSelf.updatePhotosStatusLabel()
                    if strongSelf.ownProfileValue {
                        if strongSelf.photosValue.isEmpty, !strongSelf.photosHasMore {
                            if let accountId = SessionManager.shared.currentUser?.id {
                                BearyProfilePhotosCache.purge(bucket: "\(accountId)")
                            }
                        } else if !strongSelf.photosValue.isEmpty {
                            strongSelf.savePhotosSnapshotIfNeeded()
                        }
                    }
                    // （116 错峰滑入与空相册续拉已在下面 performBatchUpdates
                    // 完成回调里，主线后移的位置为准，此处不重复。）
                    // 第 18 轮①：重滤可能减数或换序，批量更新只插新增格会让
                    // 集合视图内部计数与数据源不一致而触发数量断言。按稳定
                    // imageKey 差分：仅当旧照片原序仍为新列表前缀时才走 insert
                    // 批量更新，否则走完整刷新并同步灯箱。
                    let newKeys = strongSelf.photosValue.map { $0.imageKey }
                    let isPureAppend = newPhotoCount >= oldPhotoCount && Array(newKeys.prefix(oldPhotoCount)) == oldKeys
                    guard isPureAppend else {
                        strongSelf.collectionView.reloadData()
                        let removedKeys = Set(oldKeys).subtracting(newKeys)
                        if !removedKeys.isEmpty {
                            strongSelf.presentedViewer?.pruneImageKeys(removedKeys)
                        }
                        if let viewer = strongSelf.presentedViewController as? BearyEntryImageViewerViewController {
                            // 审计 8 第 1 项：非纯追加时按网格有序列表整体同步灯箱，
                            // 不再把新图追加到末尾（旧写法会让灯箱顺序与网格分叉，
                            // 下标再去查网格就串到别篇）；当前图凭标识保住。
                            var allLiveVideos: [String: String] = [:]
                            for photo in strongSelf.photosValue {
                                if let liveKey = photo.entry.liveVideos?[photo.imageKey] {
                                    allLiveVideos[photo.imageKey] = liveKey
                                }
                            }
                            viewer.syncImageKeys(newKeys, liveVideos: allLiveVideos.isEmpty ? nil : allLiveVideos, hasMorePages: strongSelf.photosHasMore, entryIds: strongSelf.photosValue.map { $0.entry.id })
                        }
                        if strongSelf.photosValue.isEmpty, !appended.isEmpty {
                            strongSelf.fetchMoreWhileEmptyIfNeeded()
                        }
                        return
                    }
                    // 体验检查第 11 项：月份节结构变了（新页跨月新增节）时
                    // 批量插格会与数据源节数对不上，整表刷新；节结构不变
                    // 时仍走批量插格，保已有格不重配（见 07）。重试节旧下标
                    // 是旧节数（照片节数），不是写死的 1。
                    if strongSelf.photoSections.count != oldSectionCount {
                        strongSelf.collectionView.reloadData()
                        if let viewer = strongSelf.presentedViewController as? BearyEntryImageViewerViewController {
                            let newPhotos = Array(strongSelf.photosValue.suffix(from: min(oldPhotoCount, strongSelf.photosValue.count)))
                            var newLiveVideos: [String: String] = [:]
                            for photo in newPhotos {
                                if let liveKey = photo.entry.liveVideos?[photo.imageKey] {
                                    newLiveVideos[photo.imageKey] = liveKey
                                }
                            }
                            viewer.appendImageKeys(newPhotos.map { $0.imageKey }, liveVideos: newLiveVideos.isEmpty ? nil : newLiveVideos, hasMorePages: strongSelf.photosHasMore)
                        }
                        strongSelf.staggerNewCells(from: oldPhotoCount)
                        if strongSelf.photosValue.isEmpty, !appended.isEmpty {
                            strongSelf.fetchMoreWhileEmptyIfNeeded()
                        }
                        return
                    }
                    strongSelf.collectionView.performBatchUpdates({
                        if hadRetrySection || hadLoadingFooterSection {
                            strongSelf.collectionView.deleteSections(IndexSet(integer: oldSectionCount))
                        }
                        if newPhotoCount > oldPhotoCount {
                            let newPaths = (oldPhotoCount..<newPhotoCount).compactMap { strongSelf.indexPath(forFlatIndex: $0) }
                            strongSelf.collectionView.insertItems(at: newPaths)
                        }
                    }, completion: { _ in
                        // C1：灯箱订阅同一分页结果——新页按片 key 追加到灯箱末尾；
                        // 灯箱未打开时 presentedViewController 不是灯箱，自然跳过。
                        if let viewer = strongSelf.presentedViewController as? BearyEntryImageViewerViewController {
                            let newPhotos = Array(strongSelf.photosValue.suffix(from: min(oldPhotoCount, strongSelf.photosValue.count)))
                            var newLiveVideos: [String: String] = [:]
                            for photo in newPhotos {
                                if let liveKey = photo.entry.liveVideos?[photo.imageKey] {
                                    newLiveVideos[photo.imageKey] = liveKey
                                }
                            }
                            viewer.appendImageKeys(newPhotos.map { $0.imageKey }, liveVideos: newLiveVideos.isEmpty ? nil : newLiveVideos, hasMorePages: strongSelf.photosHasMore, entryIds: newPhotos.map { $0.entry.id })
                        }
                        // 116：续拉新格错峰滑入（已有格不重播）；放完成回调里，
                        // 此时新格已建好，可见判断才准。
                        strongSelf.staggerNewCells(from: oldPhotoCount)
                        // 空相册续拉：本页仍无可见照片时继续取下一页；仅当本页
                        // 确实推进了游标（去重后有新增）才续拉，去重后零新增时
                        // 不续拉，避免同一游标重复取页死循环。
                        if strongSelf.photosValue.isEmpty, !appended.isEmpty {
                            strongSelf.fetchMoreWhileEmptyIfNeeded()
                        }
                    })
                case .failure(let error):
                    // 失败静默自动重试一次（2026-11-22 Li 定，盲盒 poolSilentRetried
                    // 同款口径）：每批翻页首次失败先静默重拉同一页——失败未追加，
                    // 游标仍从 diaryEntriesValue 取，页码／游标不动；重拉在途不亮
                    // 失败态、不弹 toast、不通知灯箱。再失败才落失败态。取消与离线
                    // 是确定性失败，不重试。
                    let isDeterministicFailure: Bool = {
                        if case .cancelled = error { return true }
                        if case .network(let underlying) = error,
                           let urlError = underlying as? URLError {
                            return urlError.code == .notConnectedToInternet
                        }
                        return false
                    }()
                    if !strongSelf.photosSilentRetried, !isDeterministicFailure {
                        strongSelf.photosSilentRetried = true
                        strongSelf.fetchNextPageIfNeeded(silentRetry: true)
                        return
                    }
                    // 109：续拉失败不再封死 hasMore，但失败态下 willDisplay 不再
                    // 自动重拉（fetchNextPageIfNeeded 有失败态守门）；同时给一次
                    // 失败提示（toast，与全 App 失败提示口径一致），已有照片照常看。
                    // 原“不 toast”口径改为提示，因为静默断流会让用户误以为后面
                    // 没有照片；失败时不 reload，不会因重建触发 willDisplay 循环重拉。
                    // 尾部重试入口——有照片时只插一节，不 reload 已有照片（保留照片
                    // 与滚动位置）；末格留屏时用户点尾部按钮即可重试。空相册时网格
                    // 整个隐藏、节插进去也看不见，改由空态重试按钮承载（见 03），
                    // 不插节。
                    BearyToast.show(in: strongSelf.view, message: NSLocalizedString("photowall.load_failed", comment: ""))
                    // C1：灯箱正等着这页时，把失败态同步给灯箱（边缘提示切失败文案）。
                    if let viewer = strongSelf.presentedViewController as? BearyEntryImageViewerViewController {
                        viewer.notifyMorePagesFailed()
                    }
                    // r17-C6：失败时已有照片照常看；正显快照时标“显示的是
                    // 上次的数据”。
                    // r26-#4：翻页失败不再经顶部提示行（会顶动网格 20pt），
                    // 只留 toast＋尾部重试节（已有照片时插第 1 节）。
                    if strongSelf.photosFromCache {
                        strongSelf.photosRefreshFailed = true
                        strongSelf.updatePhotosStatusLabel()
                    }
                    if strongSelf.photosValue.isEmpty {
                        strongSelf.photosEmptyLoadFailed = true
                        strongSelf.updateTitleAndEmpty()
                    } else if !strongSelf.photosPageLoadFailed {
                        strongSelf.photosPageLoadFailed = true
                        if strongSelf.photosFooterLoadingShown {
                            // 加载脚部已在位：只把三点翻成重试格，不再插一节。
                            strongSelf.photosFooterLoadingShown = false
                            strongSelf.collectionView.reloadSections(IndexSet(integer: strongSelf.photosRetrySectionIndex))
                        } else {
                            strongSelf.collectionView.insertSections(IndexSet(integer: strongSelf.photosRetrySectionIndex))
                        }
                    }
                }
            }
        }
    }

    /// 翻页加载脚部插节：仅翻页请求在途且已有照片时插一节，复用
    /// 失败重试节的下标（两态互斥，共用一节）。willDisplay 里调
    /// fetchNextPageIfNeeded 时本函数走下一轮（见调用处），避开
    /// 布局中插节；回包先到、照片为空或节已在位时直接跳过。
    private func insertPhotosLoadingFooterIfNeeded() {
        guard photosFetching, !photosValue.isEmpty, !photosPageLoadFailed, !photosFooterLoadingShown else { return }
        guard collectionView.numberOfSections == photoSections.count else { return }
        photosFooterLoadingShown = true
        collectionView.insertSections(IndexSet(integer: photosRetrySectionIndex))
    }

    /// 审计三轮 #26：灯箱续页入口——与网格重试按钮走同一入口
    /// （retryNextPage 先清两失败旗再拉页），失败态下灯箱请求不再被
    /// fetchNextPageIfNeeded 的守卫静默拦掉。每次请求必须有收尾，不静默
    /// 死锁：在途请求由回包的 appendImageKeys／notifyMorePagesFailed 收尾；
    /// 未拉起且已确认无更多页时同步告诉灯箱（复位标志、恢复回绕）；
    /// 未拉起且仍有更多页时给失败回调收尾，下次向前滑可再试。
    /// 用 presentedViewer 而不用 presentedViewController：首开即末张时
    /// maybeRequestMorePages 在 viewDidLoad 里就发请求，此时呈现关系未必
    /// 已建立，presentedViewer 在 present 之前已赋值。
    private func requestNextPageFromLightbox() {
        guard let viewer = presentedViewer else { return }
        let wasFetching = photosFetching
        retryNextPage()
        if photosFetching || wasFetching { return }
        if !photosHasMore {
            viewer.appendImageKeys([], liveVideos: nil, hasMorePages: false)
        } else {
            viewer.notifyMorePagesFailed()
        }
    }

    /// 尾部重试唯一入口：先撤重试节（不 reload，保滚动位置），再走已有
    /// 翻页入口；photosFetching 守门保证点按只触发一次，不自动循环重拉。
    /// 空相册失败走空态重试按钮进同一入口：只清空态失败态、不删节（没插过节）。
    private func retryNextPage() {
        guard photosHasMore, !photosFetching, authorIdValue != nil else { return }
        if photosPageLoadFailed {
            photosPageLoadFailed = false
            collectionView.deleteSections(IndexSet(integer: photosRetrySectionIndex))
        }
        if photosEmptyLoadFailed {
            photosEmptyLoadFailed = false
            updateTitleAndEmpty()
        }
        fetchNextPageIfNeeded()
    }

    /// 审计 8 第 1 项：凭 (entryId, imageKey) 双标识在实时网格里定位照片
    /// 下标；entryId 缺失时退化为按 imageKey 单一定位（imageKey 本身是
    /// 唯一存储 key）；双标识与单 key 都找不到时返回 nil。
    private func photoIndex(forEntryId entryId: String?, imageKey: String) -> Int? {
        if let entryId = entryId,
           let index = photosValue.firstIndex(where: { $0.imageKey == imageKey && $0.entry.id == entryId }) {
            return index
        }
        return photosValue.firstIndex(where: { $0.imageKey == imageKey })
    }

    private func presentLightbox(startIndex: Int, originFrame: CGRect? = nil, thumbnail: UIImage? = nil) {
        // r24-#2：开灯箱前核对身份——身份已变先刷新本页、不展示旧账号的
        // 旧 key（尤其旧账号私密照）；刷新完成前不进灯箱。
        if SessionManager.shared.currentUser?.id != viewerIdAtOpen {
            refreshPhotosForViewerChange(currentViewerId: SessionManager.shared.currentUser?.id)
            return
        }
        guard !photosValue.isEmpty, startIndex >= 0, startIndex < photosValue.count else { return }
        // 第七轮审计 08：打开前重验权限——点按与重滤之间权限可能已变，
        // 该篇若已不再可见，先重滤再放弃本次打开，灯箱入口同步失效。
        guard BearyProfileViewController.isProfileDiaryDisplayable(entry: photosValue[startIndex].entry, isOwnProfile: ownProfileValue, isMutualFriend: mutualFriendValue) else {
            applyPermissionsFilter()
            return
        }
        guard presentedViewController == nil else { return }
        let keys = photosValue.map { $0.imageKey }
        var wallLiveVideos: [String: String] = [:]
        for photo in photosValue {
            if let liveKey = photo.entry.liveVideos?[photo.imageKey] {
                wallLiveVideos[photo.imageKey] = liveKey
            }
        }
        presentImageViewer(imageKeys: keys, liveVideos: wallLiveVideos.isEmpty ? nil : wallLiveVideos, startIndex: startIndex, entryIds: photosValue.map { $0.entry.id }, thumbnail: thumbnail, originFrame: originFrame) { [weak self] viewer in
            guard let self = self else { return }
            self.presentedViewer = viewer
            // C1：网格和灯箱订阅同一个分页结果——网格续拉的新页追加进灯箱；
            // 灯箱翻到末尾要下一页时由这里触发网格续拉。
            viewer.hasMorePages = self.photosHasMore
            viewer.onRequestMorePages = { [weak self] in self?.requestNextPageFromLightbox() }
            // 审计 8 第 1 项：关场回当前照片——凭 (entryId, imageKey) 在实时
            // 网格里定位，不用灯箱下标（后台回包重排后下标会串到别篇）；
            // 在视口内才给矩形与焦点视图，格不在视口内时返回 nil、走淡出兜底。
            // 月份分节后 photoIndex 回的是扁平下标，须经 indexPath(forFlatIndex:)
            // 换算成（节，项），不能直接当 section 0 的 item。
            viewer.dismissOriginKeyProvider = { [weak self] entryId, imageKey in
                guard let self = self, let index = self.photoIndex(forEntryId: entryId, imageKey: imageKey),
                      let path = self.indexPath(forFlatIndex: index) else { return nil }
                guard let cell = self.collectionView.cellForItem(at: path) else { return nil }
                let frame = cell.convert(cell.bounds, to: nil)
                return (frame: frame, element: cell)
            }
            viewer.onViewEntryAtKey = { [weak self, weak viewer] entryId, imageKey in
                guard let strongSelf = self, let viewerValue = viewer else { return }
                // r24-#2：灯箱打开期间身份变了（返回后 viewWillAppear 会重拉），
                // 此处不再按旧快照开旧账号的日记详情，只关灯箱。
                guard SessionManager.shared.currentUser?.id == strongSelf.viewerIdAtOpen else {
                    viewerValue.dismiss(animated: BearyMotion.animated(true), completion: nil)
                    return
                }
                // 审计 8 第 1 项：凭 (entryId, imageKey) 在实时网格里定位目标
                // 日记；找不到（该图已被重滤撤下）时只关灯箱，不开错篇。
                guard let index = strongSelf.photoIndex(forEntryId: entryId, imageKey: imageKey) else {
                    viewerValue.dismiss(animated: BearyMotion.animated(true), completion: nil)
                    return
                }
                let targetEntry = strongSelf.photosValue[index].entry
                viewerValue.dismiss(animated: BearyMotion.animated(true)) {
                    strongSelf.onOpenEntry?(targetEntry)
                }
            }
        }
    }

    @objc private func backButtonTapped() {
        dismiss(animated: BearyMotion.animated(true), completion: nil)
    }
}

extension BearyProfilePhotosViewController: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {

    func numberOfSections(in collectionView: UICollectionView) -> Int {
        // 体验检查第 11 项：照片按月份分节，末尾一节只在翻页失败或
        // 翻页加载中时存在（重试入口／三点脚部共用一节，下标即照片节数）。
        return photoSections.count + ((photosPageLoadFailed || photosFooterLoadingShown) ? 1 : 0)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        if section == photosRetrySectionIndex, photosPageLoadFailed || photosFooterLoadingShown {
            return 1
        }
        guard section < photoSections.count else { return 0 }
        return photoSections[section].items.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if indexPath.section == photosRetrySectionIndex, photosPageLoadFailed || photosFooterLoadingShown {
            guard let footerValue = collectionView.dequeueReusableCell(withReuseIdentifier: "BearyProfilePhotosLoadMoreFooterCell", for: indexPath) as? BearyProfilePhotosLoadMoreFooterCell else {
                return UICollectionViewCell()
            }
            footerValue.configure(isLoading: photosFooterLoadingShown && !photosPageLoadFailed)
            footerValue.onRetry = { [weak self] in self?.retryNextPage() }
            return footerValue
        }
        guard let cellValue = collectionView.dequeueReusableCell(withReuseIdentifier: "BearyProfilePhotoCell", for: indexPath) as? BearyProfilePhotoCell else {
            return UICollectionViewCell()
        }
        let item = photoSections[indexPath.section].items[indexPath.item]
        cellValue.configure(imageKey: item.imageKey, index: flatIndex(for: indexPath) + 1)
        return cellValue
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        guard kind == UICollectionView.elementKindSectionHeader,
              indexPath.section < photoSections.count,
              let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "BearyProfilePhotosMonthHeader", for: indexPath) as? BearyProfilePhotosMonthHeaderView else {
            return UICollectionReusableView()
        }
        header.configure(title: photoSections[indexPath.section].title)
        return header
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> CGSize {
        guard section < photoSections.count else { return .zero }
        return CGSize(width: collectionView.bounds.width, height: 36)
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        if indexPath.section == photosRetrySectionIndex, photosPageLoadFailed || photosFooterLoadingShown {
            // 加载中三点与共享脚部同高 56；失败重试格保持 44。
            let height: CGFloat = (photosFooterLoadingShown && !photosPageLoadFailed) ? BearyLoadMoreFooterView.height : 44
            return CGSize(width: collectionView.bounds.width, height: height)
        }
        // 横向扣 48：原 40 + 16 = 56 与布局对不上（本页 sectionInset 左右各 16，合计 32）。
        let side = bearyGridSide(width: collectionView.bounds.width, fallbackWidth: view.bounds.width, horizontalDeduction: 48)
        return CGSize(width: side, height: side)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        // 只看最后一月节末项；尾部重试节的出现不触发自动翻页。
        guard !photoSections.isEmpty else { return }
        let lastSection = photoSections.count - 1
        if indexPath.section == lastSection, indexPath.item == photoSections[lastSection].items.count - 1 {
            fetchNextPageIfNeeded()
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        // 月份分节后重试节下标即照片节数（photosRetrySectionIndex），
        // 不再是写死的 section 1。
        if indexPath.section == photosRetrySectionIndex, photosPageLoadFailed {
            retryNextPage()
            return
        }
        // 失败格点按只重试本格图片，不进灯箱（灯箱是成功图的另一条路）。
        if let photoCell = collectionView.cellForItem(at: indexPath) as? BearyProfilePhotoCell, photoCell.isFailed {
            photoCell.retryLoading()
            return
        }
        let originFrame = collectionView.cellForItem(at: indexPath).map { $0.convert($0.bounds, to: nil) }
        let thumbnail = (collectionView.cellForItem(at: indexPath) as? BearyProfilePhotoCell)?.displayedThumbnail
        presentLightbox(startIndex: flatIndex(for: indexPath), originFrame: originFrame, thumbnail: thumbnail)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateCustomPullIndicator()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        // 自定义下拉触发：手指原始行程满 140pt 松手才刷新。
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        pullEngageTranslation = nil
        if fingerRaw >= 140 && !isCustomPullRefreshing && !photosFetching && authorIdValue != nil {
            // 自定义下拉触发（满 140pt 松手）给一次轻触觉；程序触发的刷新不走这里。
            BearyHaptics.press()
            beginCustomPullRefresh()
        }
    }

    /// 改 contentInset.top 或重载顶 offset，都会把阈值顶到手指下面，旧口径
    /// 一清锚点 fingerRaw 即归零、指示高塌掉，图标还没触发就缩回去。
    /// 锚点只在拖动结束清（scrollViewDidEndDragging 与下方 !isDragging 分支）。
    private func updateCustomPullIndicator() {
        if isCustomPullRefreshing {
            return
        }
        if !collectionView.isDragging {
            pullEngageTranslation = nil
            pullView.frame = CGRect(x: 0, y: -116, width: collectionView.bounds.width, height: 116)
            pullIconView.setPullProgress(0)
            return
        }
        let contentRaw = max(0, -(collectionView.contentOffset.y + collectionView.contentInset.top))
        let panTranslation = collectionView.panGestureRecognizer.translation(in: collectionView).y
        if collectionView.contentOffset.y <= -collectionView.contentInset.top && pullEngageTranslation == nil {
            pullEngageTranslation = panTranslation
        }
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        let indicatorHeight = min(fingerRaw * 0.48, 116)
        pullView.frame = CGRect(x: 0, y: indicatorHeight - 116 - contentRaw, width: collectionView.bounds.width, height: 116)
        if indicatorHeight <= 0 {
            pullIconView.setPullProgress(0)
        } else {
            let progress = min(1, indicatorHeight / 67.2)
            pullIconView.setPullProgress(progress)
        }
    }

    private func beginCustomPullRefresh() {
        guard !isCustomPullRefreshing, !photosFetching, let authorId = authorIdValue else { return }
        isCustomPullRefreshing = true
        pullIconView.startSpinning()
        // 回程一次到位：先掐断松手后的表减速/回弹（位置不动、仅停掉动量）。
        // 否则表自带物理动画会与下面 easing 动画双路驱动 contentOffset：
        // 先随惯性多下一截、再被拉回 84 位，即“先下降一点再回去”。
        collectionView.setContentOffset(collectionView.contentOffset, animated: false)
        let pullIn = {
            self.collectionView.contentInset.top = Self.pullInHeight
            self.collectionView.scrollIndicatorInsets.top = Self.pullInHeight
            self.collectionView.contentOffset = CGPoint(x: 0, y: -Self.pullInHeight)
            self.pullView.frame = CGRect(x: 0, y: -Self.pullInHeight, width: self.collectionView.bounds.width, height: Self.pullInHeight)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullIn()
        } else {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: pullIn)
        }
        reloadPhotosFirstPage(authorId: authorId, generation: photosGeneration)
    }

    private func endCustomPullRefresh() {
        if !isCustomPullRefreshing || customPullEndInFlight {
            return
        }
        customPullEndInFlight = true
        // 收回动画全程仍持刷新旗：跟随侧不中途重写 pullView.frame。
        // 结束时只收指示器——若刷新在途用户已滑到深处（或仍按住拖动），
        // 不再把 contentOffset 拽回 0 顶部，只复位内边距、藏指示头，留在原位置；
        // 仍停在下拉位的才按旧口径回到 0（指示区须收掉）。
        // 下拉位 = -84（见 beginCustomPullRefresh）；8pt 容差内算仍在下拉位。
        let stillAtPullPosition = !self.collectionView.isDragging
            && self.collectionView.contentOffset.y <= -Self.pullInHeight + 8
        // 动量截断（进入侧同款）：只在仍停在下拉位时——此时收回动画要接管
        // offset；松手后的表减速若还在跑，会与收回 easing 双路驱动
        // contentOffset，图标先往下掉一下再上去；先掐断再播动画。
        // 用户已滑走时 offset 不参与收回动画，不碰他的滚动。
        if stillAtPullPosition {
            collectionView.setContentOffset(collectionView.contentOffset, animated: false)
        }
        let pullOut = {
            self.collectionView.contentInset.top = 0
            self.collectionView.scrollIndicatorInsets.top = 0
            if stillAtPullPosition {
                self.collectionView.contentOffset = CGPoint(x: 0, y: 0)
            }
            self.pullView.frame = CGRect(x: 0, y: -116, width: self.collectionView.bounds.width, height: 116)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullOut()
            self.isCustomPullRefreshing = false
            self.customPullEndInFlight = false
            self.pullIconView.stopSpinning()
        } else {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: pullOut, completion: { _ in
                self.isCustomPullRefreshing = false
                self.customPullEndInFlight = false
                self.pullIconView.stopSpinning()
            })
        }
    }
}

final class BearyProfilePhotoCell: UICollectionViewCell {

    private let photoImageView: UIImageView = {
        let imageViewValue = UIImageView()
        imageViewValue.translatesAutoresizingMaskIntoConstraints = false
        imageViewValue.contentMode = .scaleAspectFill
        imageViewValue.clipsToBounds = true
        imageViewValue.layer.cornerRadius = BearyCorners.single
        imageViewValue.backgroundColor = BearyColors.surface2
        return imageViewValue
    }()

    private var loadingKey: String?

    /// r13-#5：读屏用的照片序号（1 起，由 cellForItemAt 传入）。
    private var photoIndex: Int = 0

    /// r13-#9：缩略图逐次请求代次——每次 configure 递增；完成回调除
    /// key 比较外再核代次。prepareForReuse 不重置（单调递增，旧回包
    /// 永不与新请求同代）；复用／重新配置／点击重试都走 configure，
    /// 三路递增都在此处。
    private var loadGeneration = 0

    /// 灯箱先显缩略图：只读露出当前格已显示的图（未加载出为 nil）。
    var displayedThumbnail: UIImage? { photoImageView.image }

    /// 单张三态（加载中／成功／失败）：失败格不留淡色空白，见 configure。
    /// VC 的 didSelectItemAt 读它判定“失败格点按重试、不进灯箱”。
    private(set) var isFailed = false

    /// 本次请求代次的完整图是否已显示：小图回调凭它决定贴不贴占位。
    private var fullImageShownGeneration = 0

    private let failedLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 12))
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.textAlignment = .center
        labelValue.numberOfLines = 2
        labelValue.text = NSLocalizedString("common.load_failed", comment: "")
        labelValue.isHidden = true
        return labelValue
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        // r13-#5：整格即一个无障碍元素（按钮）：序号＋状态进读屏名，
        // 操作进读屏提示；子视图不单独进读屏树，防焦点碎成多段。
        isAccessibilityElement = true
        accessibilityTraits = .button
        photoImageView.isAccessibilityElement = false
        failedLabel.isAccessibilityElement = false
        contentView.addSubview(photoImageView)
        contentView.addSubview(failedLabel)
        NSLayoutConstraint.activate([
            photoImageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            photoImageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            photoImageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            photoImageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            failedLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            failedLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            failedLabel.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 4),
            failedLabel.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// r22-A10：照片格按下即时视觉反馈——手指落下时照片轻缩 0.95
    /// （micro 0.18s，与按钮 pressDownVisual 同档同幅），抬手／取消回弹。
    /// 九宫格与个人照片页共用本 cell，修在 cell 侧一次到位；只动
    /// photoImageView，不动 cell 本体（错峰入场动的就是 cell transform）。
    /// 减动效时直达终值；抬手后的震动与打开／重试逻辑不动。
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            let pressed = CGAffineTransform(scaleX: 0.95, y: 0.95)
            guard BearyMotion.animated(true) else {
                photoImageView.transform = isHighlighted ? pressed : .identity
                return
            }
            UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState], animations: {
                self.photoImageView.transform = self.isHighlighted ? pressed : .identity
            })
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadingKey = nil
        isFailed = false
        photoIndex = 0
        accessibilityLabel = nil
        accessibilityHint = nil
        photoImageView.image = nil
        // r22-A10：按压残留态一并复位（见上方 isHighlighted）；淡入
        // 动画残留态（alpha/transform）也一并复位，防残留到下一格。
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
        if isFailed {
            accessibilityLabel = "第\(photoIndex)张照片，加载失败"
            accessibilityHint = "双击重试"
        } else if photoImageView.image != nil {
            accessibilityLabel = "第\(photoIndex)张照片"
            accessibilityHint = "双击查看大图"
        } else {
            accessibilityLabel = "第\(photoIndex)张照片，正在加载"
            accessibilityHint = nil
        }
    }

    /// 照片墙缩略图去转圈（2026-11-22 定版口径）：格内不再挂居中转圈，
    /// 改与大图同一套模糊占位＋淡入——先拉 32px 小图放大当模糊占位
    /// （与原图共用一份磁盘字节，不另起下载），原图到后模糊变清晰、
    /// 同时 1.04→1 缩放＋ BearyMotion.normal 淡入；瞬时命中缓存时直设不闪。
    /// 小图失败不挡原图；小图只在完整图未到、未失败时才贴（防后到的小图
    /// 盖掉完整图、或盖在失败占位上）。代次守卫与原来一致。
    func configure(imageKey: String, index: Int) {
        loadingKey = imageKey
        photoIndex = index
        isFailed = false
        photoImageView.image = nil
        photoImageView.alpha = 1
        photoImageView.transform = .identity
        photoImageView.layer.removeAllAnimations()
        failedLabel.isHidden = true
        updateAccessibility()
        loadGeneration += 1
        let requestGeneration = loadGeneration
        guard let url = BearyImageURLs.imageURL(key: imageKey, thumb: true) else {
            // 地址无效也是失败态：不直接 return 留淡色空白，显失败占位、可点按重试。
            isFailed = true
            failedLabel.isHidden = false
            updateAccessibility()
            return
        }
        let startedAt = Date()
        let downsampleWidth = (bounds.width > 0 ? bounds.width : 120) * UIScreen.main.scale
        BearyImageLoader.shared.load(url: url, downsampleToWidth: 32) { [weak self] tinyImage in
            guard let strongSelf = self, strongSelf.loadingKey == imageKey, requestGeneration == strongSelf.loadGeneration,
                  strongSelf.fullImageShownGeneration != requestGeneration, !strongSelf.isFailed, let tinyImage else { return }
            strongSelf.photoImageView.image = tinyImage
            strongSelf.updateAccessibility()
        }
        BearyImageLoader.shared.load(url: url, downsampleToWidth: downsampleWidth) { [weak self] imageValue in
            guard let strongSelf = self, strongSelf.loadingKey == imageKey, requestGeneration == strongSelf.loadGeneration else { return }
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

    /// 失败格点按重试：只重新加载本格同一 key，不进灯箱、不碰其他格。
    /// 重新配置即递增请求代次（见 configure），序号沿用本格序号。
    func retryLoading() {
        guard isFailed, let key = loadingKey else { return }
        configure(imageKey: key, index: photoIndex)
    }
}

/// 体验检查第 11 项：月份节标题（与本文件同文件，不新增文件）——
/// 样式沿用表情选择器“最近使用”节标题口径：13 半粗 scaled、灰字、
/// 左 inset 与网格 sectionInset 左边（BearySpace.lg）对齐；不新增图标与按钮。
final class BearyProfilePhotosMonthHeaderView: UICollectionReusableView {

    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .semibold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.gray
        addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.lg),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String) {
        titleLabel.text = title
    }
}

/// 翻页尾部格（与本文件同文件，不新增文件）：失败态是整格重试入口，
/// 文案常驻直到成功或下次翻页，点按只走 VC 的 retryNextPage，不自动重拉；
/// 加载态复用共享脚部 BearyLoadMoreFooterView（广场同款三个跳动点）。
final class BearyProfilePhotosLoadMoreFooterCell: UICollectionViewCell {

    var onRetry: (() -> Void)?

    /// 加载中复用共享脚部（广场同款三点），不另写一套三点样式；
    /// 失败态仍用本格原有的重试按钮。
    private let loadingFooterView = BearyLoadMoreFooterView()

    private lazy var retryButton: UIButton = {
        let buttonValue = UIButton(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("photowall.load_more_failed_retry", comment: ""), for: .normal)
        buttonValue.setTitleColor(BearyColors.ink, for: .normal)
        buttonValue.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15))
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.accessibilityLabel = "更多照片加载失败，点按重试"
        buttonValue.addTarget(self, action: #selector(retryButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(retryButton)
        contentView.addSubview(loadingFooterView)
        loadingFooterView.translatesAutoresizingMaskIntoConstraints = false
        loadingFooterView.onRetry = { [weak self] in self?.onRetry?() }
        loadingFooterView.isHidden = true
        NSLayoutConstraint.activate([
            loadingFooterView.topAnchor.constraint(equalTo: contentView.topAnchor),
            loadingFooterView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            loadingFooterView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            loadingFooterView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            retryButton.topAnchor.constraint(equalTo: contentView.topAnchor),
            retryButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            retryButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            retryButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onRetry = nil
        loadingFooterView.setState(.hidden)
        loadingFooterView.isHidden = true
        retryButton.isHidden = false
    }

    /// 加载态亮共享脚部的三个跳动点，失败态回到本格重试按钮。
    func configure(isLoading: Bool) {
        if isLoading {
            retryButton.isHidden = true
            loadingFooterView.isHidden = false
            loadingFooterView.setState(.loading)
        } else {
            loadingFooterView.setState(.hidden)
            loadingFooterView.isHidden = true
            retryButton.isHidden = false
        }
    }

    @objc private func retryButtonTapped() {
        onRetry?()
    }
}

// MARK: - 本人相册首屏照片索引快照（r17-C6，与 BearyFeedCache 同口径，不新增文件）
//
// 缓存首屏的「日记 ID＋图片 key＋顺序」＋索引指向的日记（只为灯箱
// “查看日记”解析 Entry；缩略图本身不落盘，走现有 BearyImageLoader
// 图片缓存）。只缓存本人页；按账号分桶，读取时校验账号 id 与会话代次
// （退出/401/换号后代次推进，旧快照弃用）；退出/401 时由 SessionManager 清桶。
enum BearyProfilePhotosCache {
    private static let filePrefix = "beary_profile_photos_cache_"
    static let snapshotPhotoLimit = 60

    struct PhotoIndexItem: Codable {
        var entryId: String
        var imageKey: String
    }

    struct Snapshot: Codable {
        var savedAt: TimeInterval
        var accountId: Int
        var sessionGeneration: Int
        var authorId: Int
        var items: [PhotoIndexItem]
        var entries: [Entry]
        var hasMore: Bool
    }

    private static func fileURL(bucket: String) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket).json")
    }

    private static let ioQueue = DispatchQueue(label: "beary.profilePhotosCache.io", qos: .utility)

    private static let generationLock = NSLock()
    private static var generations: [String: UInt64] = [:]

    private static func generation(for bucket: String) -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generations[bucket] ?? 0
    }

    private static func bumpGeneration(for bucket: String) {
        generationLock.lock()
        generations[bucket, default: 0] += 1
        generationLock.unlock()
    }

    /// 读取：账号 id 与会话代次双重校验——任一不符即弃用，不递出旧号/旧会话快照。
    static func load(accountId: Int, sessionGeneration: Int, authorId: Int, completion: @escaping (Snapshot?) -> Void) {
        let bucket = "\(accountId)"
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            var snap: Snapshot?
            if let url = fileURL(bucket: bucket), let data = try? Data(contentsOf: url) {
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                snap = try? decoder.decode(Snapshot.self, from: data)
            }
            let valid = snap?.accountId == accountId
                && snap?.sessionGeneration == sessionGeneration
                && snap?.authorId == authorId
            let result = (capturedGeneration == generation(for: bucket) && valid) ? snap : nil
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func save(accountId: Int, sessionGeneration: Int, authorId: Int, items: [PhotoIndexItem], entries: [Entry], hasMore: Bool) {
        let bucket = "\(accountId)"
        let snap = Snapshot(savedAt: Date().timeIntervalSince1970, accountId: accountId, sessionGeneration: sessionGeneration, authorId: authorId, items: items, entries: entries, hasMore: hasMore)
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            guard capturedGeneration == generation(for: bucket) else { return }
            guard let url = fileURL(bucket: bucket) else { return }
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            guard let data = try? encoder.encode(snap) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    static func purge(bucket: String) {
        bumpGeneration(for: bucket)
        ioQueue.async {
            guard let url = fileURL(bucket: bucket) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
