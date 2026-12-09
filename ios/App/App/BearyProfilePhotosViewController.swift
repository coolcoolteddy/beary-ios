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
    /// 第七轮审计 08：权限值不再是创建时冻结的 let——互关撤销／切号／切后台
    /// 回来后旧值会过期，已加载的仅好友照片会继续留在页上。两值由
    /// revalidatePermissions() 在回前台／账号变化时重算，
    /// 续拉页（fetchNextPageIfNeeded）直接用最新值重滤。
    var ownProfileValue: Bool
    var mutualFriendValue: Bool
    /// 第 22 轮 B5：互关实时来源——调用方按当前 followState 回传；未传时
    /// 回落进页时固定的 mutualFriendValue。续拉与重滤一律走实时值。
    let mutualFriendProvider: (() -> Bool)?
    /// 本次过滤用的互关态：优先实时值，绝不沿用进页旧值。
    var currentMutualFriend: Bool { mutualFriendProvider?() ?? mutualFriendValue }
    /// r24-#2：打开本页时的 viewer 身份（Map 页 viewerIdAtOpen 同款口径）；
    /// viewWillAppear 凭它核对当前登录用户，切号即清旧照重拉。
    var viewerIdAtOpen: Int?
    /// r24-#2：照片拉取代次——切号即换代，在途旧身份分页／首拉回包一律丢弃，
    /// 不得写回新身份的页面。
    var photosGeneration = 0

    // 下拉刷新：通知页同款自定义下拉头，复用 #2044 的实现（固定高 116、
    // 手指行程 ×0.48 阻尼、32pt 官方刷新图标），不用系统 UIRefreshControl。
    /// 自定义下拉指示器图标（32pt 官方刷新图标、灰色；平时 alpha 0，
    /// 下拉时淡入＋跟随旋转，刷新中常亮连续旋转）。
    lazy var pullIconView = BearyRefreshIconView()

    /// 自定义下拉指示器（通知页同款）：固定高 116、藏在表内容上方
    /// （content y=-116..0），指示高按手指行程 ×0.48 阻尼（上限 116），
    /// 不拦截触摸；刷新中改固定 84 高。
    lazy var pullView: UIView = {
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

    var isCustomPullRefreshing = false
    /// 下拉收回动画在途旗：收回动画全程仍持刷新旗，跟随侧不中途重写 pullView.frame。
    var customPullEndInFlight = false
    /// 一次拖动的 engage 锚点：只锁一次，中途不再凭 offset/inset 阈值清掉。
    var pullEngageTranslation: CGFloat?
    /// 下拉头拉入高度（指示固定 84 高，CustomPullRefreshController.pullInHeight 同款口径）。
    static let pullInHeight: CGFloat = 84
    /// r24-#2：切号重拉进行中时空态显加载占位（D5 3 列灰色缩略图），
    /// 而非“还没有照片”。
    var isReloadingPhotos = false
    var diaryEntriesValue: [Entry]
    var photosValue: [BearyProfilePhotoItem]
    var photosHasMore: Bool
    var photosFetching = false
    /// 翻页失败持续态：true 时尾部多一节重试入口；只由显式点按清掉，
    /// fetchNextPageIfNeeded 有本旗守门，willDisplay 不自动重拉（见守门处注释）。
    var photosPageLoadFailed = false
    /// 翻页加载中脚部已插节：true 时尾部一节显示共享脚部的三个跳动点。
    /// 只与实际插节／删节同步改（见 insertPhotosLoadingFooterIfNeeded 与
    /// 回包各分支），数据源节数以本旗＋失败旗为准；首拉（reloadPhotosFirstPage）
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
    /// 个人页点“更多照片”时接线，返回当前 photoWallSourceEntries 排序后
    /// 的展示日记与 hasMore；未接线时返回不刷新（旧行为）。
    var onRefreshEntries: (() -> (entries: [Entry], hasMore: Bool))?
    /// r17-C6：当前照片是否来自磁盘快照（未被新回包确认前）、是否已有
    /// 新回包确认、刷新失败时是否只拉到一部分。
    var photosFromCache = false
    var photosFreshConfirmed = false
    /// r17-C6：正显快照时后台刷新失败——此时才标“显示的是上次的数据”，
    /// 刷新尚未失败前不标（快照只是先恢复，不等于已失败）。
    var photosRefreshFailed = false
    /// r26-#2：快照里游标尚未覆盖的照片——从磁盘快照恢复、其日记还不
    /// 在已拉范围内的照片。续拉／重滤重建只认已拉日记，这些照片保留
    /// 在末尾，游标到达其范围后按日记 ID 替换或移除；翻到底仍未出现
    /// 即丢弃。只缓存本人页（与快照同口径）。
    var pendingCachedPhotos: [BearyProfilePhotoItem] = []

    /// 体验检查第 11 项：照片按月份分节——扁平 photosValue 仍是唯一事实
    /// 来源（灯箱／快照／签名全走它），月份节只由它派生，不另存一份
    /// 列表；createdAt 缺失（nil 或 ≤0）的照片收进尾节“日期未知”。
    struct PhotoMonthSection {
        var key: String
        var title: String
        var items: [BearyProfilePhotoItem]
    }

    /// 月份标题格式（“yyyy年M月”口径，
    /// 只取年月）；主线程使用，与 BearyAPI timeFormatter 同款做法。
    /// 2026-11-21 日期完全本地化：走共享 helper，跟 App 语言；时区沿用
    /// 既有行为（原来没写时区，跟设备走）；中文输出与改前一致。
    static var photoMonthFormatter: DateFormatter {
        BearyLocalizedDate.formatter(template: "yyyyMMMM", zhFormat: "yyyy年M月")
    }

    var photoSections: [PhotoMonthSection] {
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
    var photosRetrySectionIndex: Int { photoSections.count }

    /// 第七轮审计 08：权限重验在途守门——防同一时刻重复拉 /friends/state；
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
        NotificationCenter.default.removeObserver(self, name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    /// 共用件 BearyTopBar：返回＋标题走共享件；标题是动态计数
    ///（照片 · N 张，见 setTitleTextFaded），初始空、由 updateTitleAndEmpty 填。
    /// 标题仍允许换到 2 行（见下 numberOfLines），栏高 ≥44、常态 44
    ///（defaultHigh 等式，见 viewDidLoad），原行为保持。
    lazy var topBarView: BearyTopBar = {
        let bar = BearyTopBar(onBack: { [weak self] in
            self?.backButtonTapped()
        })
        // 无障碍：标题允许换到 2 行——长标题＋计数在左右限位内先换行，
        // 而不是单行直接截断；纵向仍由 cappedFont 封顶，见顶栏约束。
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

    let emptyLabel = BearyEmptyLabel.make(text: "还没有照片", font: BearyDynamicType.smallBodyFont())

    /// 03：空相册失败时的重试按钮——重试节在网格里，照片为 0 时网格整个
    /// 隐藏、节看不见，空态下只能由这个按钮承载重试入口。
    /// 审计 r2 ①-8：改 BearyHit44Button（BearyNativeCommon.swift:383–390），
    /// 热区外扩到 ≥44pt；15pt scaled 文字与按压反馈保留，视觉不动。
    lazy var emptyRetryButton: BearyHit44Button = {
        let buttonValue = BearyHit44Button(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle("重试", for: .normal)
        buttonValue.setTitleColor(BearyColors.ink, for: .normal)
        buttonValue.titleLabel?.font = BearyDynamicType.smallBodyFont()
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
    lazy var photosLoadingPlaceholderView: UIView = {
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
    let photosStatusLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.backgroundColor = BearyColors.bg
        labelValue.font = BearyDynamicType.secondaryFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.textAlignment = .center
        return labelValue
    }()

    /// 体验检查第 11 项：年月快速跳转条——横向月份 chip（多于 1 个月节
    /// 时才出现，单月／无照片时高度 0 不占位）；点按滚到对应月份节头。
    let monthJumpScrollView: UIScrollView = {
        let scrollValue = UIScrollView()
        scrollValue.translatesAutoresizingMaskIntoConstraints = false
        scrollValue.showsHorizontalScrollIndicator = false
        scrollValue.isHidden = true
        return scrollValue
    }()

    let monthJumpStackView: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = 8
        stackValue.alignment = .center
        return stackValue
    }()

    var monthJumpHeightConstraint: NSLayoutConstraint?
    /// 上次按月份节建 chip 时的节 key 串——节不变不重建，保跳转条滚动位置。
    var lastMonthJumpKeys = ""

    var photosStatusHeightConstraint: NSLayoutConstraint?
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
        // 第七轮审计 08：权限重验订阅——回前台、账号变化时都重算 own／mutual；值在打开时是新的，
        // 过期窗口只限一次打开会话内，触发频率低，不另加节流。
        NotificationCenter.default.addObserver(self, selector: #selector(handlePermissionsMayHaveChanged), name: .bearyUserDidChange, object: nil)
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

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePhotosGridWidth()
        if collectionView.bounds.width > 0 && pullView.frame.width != collectionView.bounds.width {
            pullView.frame.size.width = collectionView.bounds.width
        }
    }

    /// 乐观删除回滚位点（本批 ①）：remove 时记下的原位；失败时
    /// restoreDeletedEntry 按位插回（index 为 nil 表示当时不在本页）。
    struct PhotosDeleteRemoval {
        let index: Int?
    }
}
