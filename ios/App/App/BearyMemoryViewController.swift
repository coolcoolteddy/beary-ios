import UIKit

// 记忆页（2026-12-09 Li 定，底栏中间段）：天气与季节的记忆合集，最简版。
// 本地计算：本地日记按天气 key／季节聚合；今天天气走 GET /api/weather
//（不传经纬度、IP 回落、不弹定位权限），每天只取一次并缓存。
// 大数字跟天气 pill 走；默认今天天气＋当季，列表显示两者交集；
// 无统计图、无回信入口；海边不做（没有数据维度）。
// 空态：本地一篇日记都没有时写一句“写下第一篇，天气会自己记下来”＋「写一篇」入口
// （polish-p1-11，Li 2026-12-12 预览批准）；首帧聚合未落定出骨架屏，读盘失败出
// 失败态＋重试，不冒充真空；“最近几场”展开后按钮原位变「收起」（polish-p1-12）。

final class BearyMemoryViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    // MARK: - 对外入口

    var onOpenEntry: ((Entry) -> Void)?

    /// 空态「写一篇」入口：容器接 presentComposer（与时间线空态同去向）。
    var onCompose: (() -> Void)?

    /// 容器重拍当前 tab 口径：已在顶部才刷新，否则只回顶（与时间线同口径）。
    var isAtTop: Bool {
        tableView.contentOffset.y <= -tableView.contentInset.top + 1 // beary-lint: allow
    }

    /// 容器重拍当前 tab 口径：聚合重算进行中时不重复触发（与时间线同口径）。
    var isRefreshingForRetap: Bool { isReloading }

    func scrollToTop() {
        tableView.setContentOffset(CGPoint(x: 0, y: -tableView.contentInset.top), animated: !UIAccessibility.isReduceMotionEnabled)
    }

    /// 容器切入本页时调：重算聚合＋今天天气（缓存命中不发网络）。
    func pageDidEnter() {
        chromeScrollTracker.reset()
        reloadMemory()
    }

    /// 再点当前 tab 的刷新分支：重算聚合（今天天气走缓存，不重取）。
    func reloadMemory() {
        guard !isReloading else { return }
        isReloading = true
        // 回顾装配量测：读盘+聚合+渲染整腿，终点在主线程回包；
        // 换号重算时先收本区间再起新一轮，不叠悬空。
        let interval = BearyPerf.begin(BearyPerf.Name.reviewReload)
        let accountId = Self.currentAccountId()
        // opt-A9：账号变了（登出／换号／游客登录）先复位筛选与展开态，
        // 不让旧账号的手动筛选套到新账号首屏（可能直接空交集）；旧列表
        // 一并清掉，聚合回包前不露上一个账号的日记。
        if let lastAccountId = lastAccountId, lastAccountId != accountId {
            selectedWeather = nil
            selectedSeason = nil
            hasManualSelection = false
            showingAll = false
            data = nil
            tableView.tableFooterView = nil
            tableView.tableHeaderView = headerView
            tableView.reloadData()
        }
        lastAccountId = accountId
        workQueue.async { [weak self] in
            // 只读投影：标记缺失也读可读日（与搜索同口径），
            // 不让标记一丢回顾整页恒空；读盘失败判定仍走 hasUnreadable。
            let loaded = BearyEntrySyncStore.loadReadableEntries(accountId: accountId, requireCompletionMarker: false)
            // 读回 nil 且盘上有文件却读不出来是读盘失败，不与真空（从未同步）混同
            // （暗格页同口径，含标记缺失）；部分可读时先列可读篇，不拿失败态盖掉。
            let failed = loaded == nil
                && BearyEntrySyncStore.hasUnreadableLocalArchive(accountId: accountId, includeMissingMarker: true)
            let aggregated = Self.aggregate(entries: loaded ?? [])
            DispatchQueue.main.async { [weak self] in
                guard let self = self else {
                    BearyPerf.end(interval)
                    return
                }
                self.isReloading = false
                // 聚合途中账号变了（登出／登入）：这份按旧号算的作废，按新号重算。
                guard Self.currentAccountId() == accountId else {
                    BearyPerf.end(interval)
                    self.reloadMemory()
                    return
                }
                self.loadFailed = failed
                self.showingSkeletonForRetry = false
                // 同账号已有内容时读盘失败不盖掉旧列表；无内容（或已换号）才落失败态。
                let keepOldEntries = failed && self.dataAccountId == accountId && self.data?.entries.isEmpty == false
                if keepOldEntries == false {
                    self.data = aggregated
                    self.dataAccountId = accountId
                    self.applyProvisionalDefault()
                }
                self.render()
                BearyPerf.end(interval)
                if failed == false {
                    self.todayWeatherIfNeeded()
                }
            }
        }
    }

    /// 顶栏透度批（容器调用）：主滚动视图即 tableView，表框贴页顶 + .never，
    /// 故属性内边距即视觉顶距。本页顶栏恒收起（只在时间线显示），visible 只在
    /// 容器统一广播时走到这里，收起值即本页恒定态；底内边距按含 FAB 口径
    /// （FAB 悬在右下角，末行须清出它），与时间线同值。
    func applyHeaderTopInset(visible: Bool) {
        let top = view.safeAreaInsets.top + (visible ? 60 : 0)
            + (SceneDelegate.chrome?.devBannerReservedHeight
                ?? BearyDeveloperMode.shared.devBannerInset)
        let bottom = BearyChrome.chromeBottomInset(includesFab: false, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom)
        skeletonTopConstraint?.constant = top + BearySpace.md
        if tableView.contentInset.top != top || tableView.contentInset.bottom != bottom {
            let wasAtTop = tableView.contentOffset.y <= -tableView.contentInset.top + 1 // beary-lint: allow
            tableView.contentInset.top = top
            tableView.contentInset.bottom = bottom
            tableView.scrollIndicatorInsets.top = top
            tableView.scrollIndicatorInsets.bottom = bottom
            if wasAtTop {
                tableView.contentOffset = CGPoint(x: 0, y: -top)
            }
        }
        // 顶距变了空态表尾高同步重算，中心仍在剩余区上三分之一。
        resizeEmptyFooter()
    }

    /// 详情打开时记下该篇相对视口的位置（行顶相对可见区顶）；不在当前列表里时返回 nil。
    func detailReturnAnchor(for entryId: String) -> CGFloat? {
        guard let row = visibleEntries.firstIndex(where: { $0.id == entryId }) else { return nil }
        tableView.layoutIfNeeded()
        return tableView.rectForRow(at: IndexPath(row: row, section: 0)).origin.y - tableView.contentOffset.y
    }

    /// 详情关闭时把该篇放回打开时的视口位置；已在原位（±1pt）或不在当前列表里时不动。
    func restoreDetailReturnAnchor(entryId: String, viewportOffset: CGFloat) {
        guard let row = visibleEntries.firstIndex(where: { $0.id == entryId }) else { return }
        tableView.layoutIfNeeded()
        BearyScrollAnchor.restoreDetailReturn(in: tableView, rowTop: tableView.rectForRow(at: IndexPath(row: row, section: 0)).origin.y, viewportOffset: viewportOffset)
    }

    // MARK: - 数据

    private enum Season: String, CaseIterable {
        case spring, summer, autumn, winter
    }

    private struct Aggregated {
        var entries: [Entry] = []
        var weatherCounts: [String: Int] = [:]
        var seasonCounts: [Season: Int] = [:]
    }

    /// 天气 key 全集（Li 定 7 种，顺序即 pill 行顺序）。
    private static let weatherKeys = ["sun", "cloud", "cloudy", "fog", "rain", "snow", "thunder"]

    /// “最近几场”默认只露前几篇，点“全部”再展开。
    private static let recentLimit = 5

    /// 今天天气缓存：日期（设备本地 yyyy-MM-dd）＋天气 key（空串＝取回成功但
    /// WMO 代码未映射到 7 种之一）；只记成功，失败不记、下次进页重试。
    private static let weatherCacheDateKey = "beary.memory.weather.date"
    private static let weatherCacheKeyKey = "beary.memory.weather.key"

    private let workQueue = DispatchQueue(label: "beary.memory", qos: .userInitiated)

    private var data: Aggregated? { didSet { filteredCache = nil } }
    /// data 所属账号：读盘失败保留旧列表只限同账号，换号后不留旧号内容。
    private var dataAccountId: Int?
    private var selectedWeather: String?
    private var selectedSeason: Season?
    /// 用户点过 pill 后默认不再自动改选（重算只夹取仍有数的选中项）。
    private var hasManualSelection = false
    private var showingAll = false
    private var isReloading = false
    /// 本地读盘失败（文件在却读不出来）：显失败态＋重试，不冒充真空。
    private var loadFailed = false
    /// 失败态点重试后、重读落定前出骨架（首帧骨架只看 data 是否未落定）。
    private var showingSkeletonForRetry = false
    private var todayWeatherKey: String?
    /// 上次聚合的账号（opt-A9 复位判定）；首次为 nil，不触发复位。
    private var lastAccountId: Int?

    private static func currentAccountId() -> Int {
        SessionManager.shared.currentUser?.id ?? BearySampleDiaries.guestAccountId
    }

    private static func season(forMonth month: Int) -> Season {
        switch month {
        case 3...5: return .spring
        case 6...8: return .summer
        case 9...11: return .autumn
        default: return .winter
        }
    }

    private static func season(of entry: Entry) -> Season? {
        guard let created = entry.createdAt,
              let comps = BearyBeijingDay.components(ofMs: created, tzName: entry.tzName) else { return nil }
        return season(forMonth: comps.month)
    }

    /// 聚合：归档（暗格前身）日记排除在外，不进统计、不进列表；
    /// 天气只认 7 种 key，其余／缺失不计数；季节按日记自己的时区取月份。
    /// 上锁日记同样排除在外（2026-12-11 日记上锁）：记忆页不得露锁住的内容。
    private static func aggregate(entries: [Entry]) -> Aggregated {
        var out = Aggregated()
        let usable = entries.filter { $0.isContentVisible }
        out.entries = usable.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
        for entry in usable {
            if let key = entry.weather, weatherKeys.contains(key) {
                out.weatherCounts[key, default: 0] += 1
            }
            if let season = season(of: entry) {
                out.seasonCounts[season, default: 0] += 1
            }
        }
        return out
    }

    /// 当前筛选交集（天气∩季节）；都没选时即全部历史。大数字、列表、
    /// 篇数播报共用同一份（opt-A4），数字与列表不再对不上。
    private var filteredCache: (dataCount: Int, firstId: String?, weather: String?, season: Season?, list: [Entry])?
    private var filteredEntries: [Entry] {
        guard let data = data else { return [] }
        if let cache = filteredCache, cache.dataCount == data.entries.count,
           cache.firstId == data.entries.first?.id,
           cache.weather == selectedWeather, cache.season == selectedSeason {
            return cache.list
        }
        var list = data.entries
        if let weather = selectedWeather { list = list.filter { $0.weather == weather } }
        if let season = selectedSeason { list = list.filter { Self.season(of: $0) == season } }
        filteredCache = (data.entries.count, data.entries.first?.id, selectedWeather, selectedSeason, list)
        return list
    }

    private var visibleEntries: [Entry] {
        showingAll ? filteredEntries : Array(filteredEntries.prefix(Self.recentLimit))
    }

    private var filteredTotalCount: Int { filteredEntries.count }

    /// 本地聚合刚落定时的默认：当季恒选；今天天气只在缓存／已取回且有数时才选
    /// （无匹配不硬选，留给季节默认）；用户点过 pill 后不再自动改选。
    private func applyProvisionalDefault() {
        guard let data = data else { return }
        if hasManualSelection {
            if let weather = selectedWeather, (data.weatherCounts[weather] ?? 0) == 0 {
                selectedWeather = nil
            }
            if let season = selectedSeason, (data.seasonCounts[season] ?? 0) == 0 {
                selectedSeason = nil
            }
            return
        }
        let month = Calendar.current.component(.month, from: Date())
        let currentSeason = Self.season(forMonth: month)
        selectedSeason = (data.seasonCounts[currentSeason] ?? 0) > 0 ? currentSeason : nil
        if let key = todayWeatherKey, (data.weatherCounts[key] ?? 0) > 0 {
            selectedWeather = key
        } else {
            selectedWeather = nil
        }
    }

    private static func todayDayKey() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        return formatter.string(from: Date())
    }

    /// 今天天气：缓存命中直接用（不发网络）；无缓存才取一次；取回成功记当天
    /// 已取（含未映射的空 key），失败静默——顶部保持中性（日期＋季节默认），
    /// 大数字卡不出（没有选中的天气 pill），下次进页再试。
    private func todayWeatherIfNeeded() {
        let today = Self.todayDayKey()
        if let cachedDate = UserDefaults.standard.string(forKey: Self.weatherCacheDateKey), cachedDate == today {
            let cached = UserDefaults.standard.string(forKey: Self.weatherCacheKeyKey) ?? ""
            todayWeatherKey = cached.nilIfEmpty
            applyWeatherDefaultIfNeeded()
            return
        }
        // 尊重自动天气开关：关了不外发天气请求（已缓存的照常显示）。
        guard BearyAutoFetch.isWeatherEnabled else { return }
        BearyAPI.shared.fetchLocalWeather { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                switch result {
                case .success(let value):
                    UserDefaults.standard.set(today, forKey: Self.weatherCacheDateKey)
                    UserDefaults.standard.set(value.weatherKey ?? "", forKey: Self.weatherCacheKeyKey)
                    self.todayWeatherKey = value.weatherKey
                    self.applyWeatherDefaultIfNeeded()
                case .failure:
                    break
                }
            }
        }
    }

    /// 取回今天天气后：用户没点过 pill、且今天天气有数时，补选上它并亮大数字卡。
    private func applyWeatherDefaultIfNeeded() {
        guard let data = data, !hasManualSelection,
              let key = todayWeatherKey, (data.weatherCounts[key] ?? 0) > 0,
              selectedWeather != key else { return }
        selectedWeather = key
        render()
    }

    // MARK: - 文案（catalog key，见 Localizable.xcstrings）

    private static func weatherPillName(for key: String) -> String {
        NSLocalizedString("memory.weather.\(key)", comment: "")
    }

    private static func weatherUnitName(for key: String) -> String {
        NSLocalizedString("memory.weather_unit.\(key)", comment: "")
    }

    private static func seasonPillName(for season: Season) -> String {
        NSLocalizedString("memory.season.\(season.rawValue)", comment: "")
    }

    private static func seasonUnitName(for season: Season) -> String {
        NSLocalizedString("memory.season_unit.\(season.rawValue)", comment: "")
    }

    // MARK: - 视图

    private let tableView = UITableView(frame: .zero, style: .plain)
    /// 滚动收栏方向跟踪（与时间线同口径，见 BearyChromeScrollTracker）。
    private var chromeScrollTracker = BearyChromeScrollTracker()

    private let headerView = UIView()
    private let headerStack = UIStackView()
    private let dateLabel = UILabel()
    private let bigCard = UIView()
    private let bigNumberLabel = UILabel()
    private let bigEarliestLabel = UILabel()
    private let weatherLabel = UILabel()
    private let weatherScroll = UIScrollView()
    private let weatherStack = UIStackView()
    private let seasonLabel = UILabel()
    private let seasonScroll = UIScrollView()
    private let seasonStack = UIStackView()
    private let sectionHeadStack = UIStackView()
    private let recentTitleLabel = UILabel()
    // polish-p1-8：全部/收起钮 Hit44 扩命中，帧高靠文字视觉不变。
    private let showAllButton = BearyHit44Button(type: .system)

    private var weatherScrollHeight: [NSLayoutConstraint] = []
    private var seasonScrollHeight: [NSLayoutConstraint] = []

    private let emptyContainer = UIView()
    private let emptyStateView = BearyStateView()
    private let failureStateView = BearyStateView()
    private let skeletonView = UIView()
    private let skeletonDateLabel = UILabel()
    private var skeletonShimmer: BearySkeletonShimmerView?
    private var skeletonTopConstraint: NSLayoutConstraint?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildTableView()
        buildHeader()
        buildEmptyState()
        buildSkeleton()
        applyHeaderTopInset(visible: false)
        render()
        reloadMemory()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        sizeHeaderToFit()
        resizeEmptyFooter()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 日记文字走 inlineAttributedText（dark 参量随主题），主题切换后重渲。
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            tableView.reloadData()
        }
    }

    private func buildTableView() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.scrollsToTop = true
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 96
        tableView.backgroundColor = BearyColors.bg
        tableView.register(EntryCell.self, forCellReuseIdentifier: EntryCell.reuseId)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func buildHeader() {
        dateLabel.font = BearyDynamicType.secondaryFont()
        dateLabel.adjustsFontForContentSizeCategory = true
        dateLabel.textColor = BearyColors.gray
        dateLabel.numberOfLines = 1

        bigNumberLabel.numberOfLines = 1
        bigNumberLabel.adjustsFontForContentSizeCategory = true
        // 布局补修（同回顾统计卡）：大数字与最早一行首帧空格占位一行高，
        // 数值/最早文案填入或消失只换字，卡高恒定、不顶下方 pill 行。
        bigNumberLabel.attributedText = NSAttributedString(string: " ", attributes: [.font: BearyDynamicType.memoryBigNumberFont()])
        bigEarliestLabel.text = " "
        bigEarliestLabel.font = BearyDynamicType.secondaryFont()
        bigEarliestLabel.adjustsFontForContentSizeCategory = true
        bigEarliestLabel.textColor = BearyColors.gray
        bigEarliestLabel.numberOfLines = 1
        bigCard.backgroundColor = BearyColors.surface1
        bigCard.layer.cornerRadius = BearyCorners.single
        let bigStack = UIStackView(arrangedSubviews: [bigNumberLabel, bigEarliestLabel])
        bigStack.axis = .vertical
        bigStack.spacing = BearySpace.md
        bigStack.translatesAutoresizingMaskIntoConstraints = false
        bigCard.addSubview(bigStack)
        NSLayoutConstraint.activate([
            bigStack.topAnchor.constraint(equalTo: bigCard.topAnchor, constant: BearySpace.xxl),
            bigStack.leadingAnchor.constraint(equalTo: bigCard.leadingAnchor, constant: BearySpace.xxl),
            bigStack.trailingAnchor.constraint(equalTo: bigCard.trailingAnchor, constant: -BearySpace.xxl),
            bigStack.bottomAnchor.constraint(equalTo: bigCard.bottomAnchor, constant: -BearySpace.xxl),
        ])

        weatherLabel.font = BearyDynamicType.secondaryFont()
        weatherLabel.adjustsFontForContentSizeCategory = true
        weatherLabel.textColor = BearyColors.gray
        weatherLabel.text = NSLocalizedString("memory.weather_label", comment: "")
        seasonLabel.font = BearyDynamicType.secondaryFont()
        seasonLabel.adjustsFontForContentSizeCategory = true
        seasonLabel.textColor = BearyColors.gray
        seasonLabel.text = NSLocalizedString("memory.season_label", comment: "")

        for (scroll, stack) in [(weatherScroll, weatherStack), (seasonScroll, seasonStack)] {
            scroll.showsHorizontalScrollIndicator = false
            scroll.translatesAutoresizingMaskIntoConstraints = false
            stack.axis = .horizontal
            // polish-p1-8：行高扩 44 后 pill 视觉高居中不变。
            stack.alignment = .center
            stack.spacing = BearySpace.sm
            stack.translatesAutoresizingMaskIntoConstraints = false
            scroll.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            ])
        }

        recentTitleLabel.font = BearyDynamicType.pageTitleFont()
        recentTitleLabel.adjustsFontForContentSizeCategory = true
        recentTitleLabel.textColor = BearyColors.ink
        recentTitleLabel.text = NSLocalizedString("memory.recent", comment: "")
        showAllButton.setTitle(NSLocalizedString("memory.all", comment: ""), for: .normal)
        showAllButton.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        showAllButton.titleLabel?.adjustsFontForContentSizeCategory = true
        showAllButton.setTitleColor(BearyColors.gray, for: .normal)
        showAllButton.addTarget(self, action: #selector(showAllTapped), for: .touchUpInside)
        sectionHeadStack.axis = .horizontal
        sectionHeadStack.distribution = .equalSpacing
        sectionHeadStack.addArrangedSubview(recentTitleLabel)
        sectionHeadStack.addArrangedSubview(showAllButton)

        headerStack.axis = .vertical
        headerStack.spacing = BearySpace.lg
        headerStack.isLayoutMarginsRelativeArrangement = true
        headerStack.layoutMargins = UIEdgeInsets(top: BearySpace.md, left: BearySpace.lg, bottom: BearySpace.md, right: BearySpace.lg)
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(headerStack)
        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: headerView.topAnchor),
            headerStack.bottomAnchor.constraint(equalTo: headerView.bottomAnchor),
            headerStack.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            headerStack.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
        ])
        for item in [dateLabel, bigCard, weatherLabel, weatherScroll, seasonLabel, seasonScroll, sectionHeadStack] as [UIView] {
            headerStack.addArrangedSubview(item)
        }
        // 首渲前只露日期行，其余由 render() 按数据显隐（聚合是后台读盘，首帧不闪空行）。
        bigCard.isHidden = true
        weatherLabel.isHidden = true
        weatherScroll.isHidden = true
        seasonLabel.isHidden = true
        seasonScroll.isHidden = true
        sectionHeadStack.isHidden = true
        headerStack.setCustomSpacing(BearySpace.lg, after: dateLabel)
        headerStack.setCustomSpacing(BearySpace.xxl, after: bigCard)
        headerStack.setCustomSpacing(BearySpace.sm, after: weatherLabel)
        headerStack.setCustomSpacing(BearySpace.xxl, after: weatherScroll)
        headerStack.setCustomSpacing(BearySpace.sm, after: seasonLabel)
        headerStack.setCustomSpacing(BearySpace.xxl, after: seasonScroll)
        tableView.tableHeaderView = headerView
    }

    private func buildEmptyState() {
        // 空／失败态挂 tableFooterView 进滚动内容（与时间线同口径）：
        // 下拉回弹同拍、中心坐表头下方剩余区上三分之一；不再整页
        // 覆盖层贴屏（Li 2026-12-21：回顾空态位置不在上三分之一）。
        // 容器 frame 由 resizeEmptyFooter 按表高－顶距派，内部走约束。
        emptyContainer.backgroundColor = BearyColors.bg
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.configure(kind: .empty, title: NSLocalizedString("memory.empty", comment: ""), subtitle: nil, iconName: "icon_diary", actionTitle: NSLocalizedString("memory.write", comment: ""), illustration: .seed, onAction: { [weak self] in self?.onCompose?() })
        emptyStateView.isHidden = true
        emptyContainer.addSubview(emptyStateView)
        // 失败态复用 BearyStateView：图标走手绘包 icon_refresh（不用云加斜线），
        // 文案与暗格／收藏同款 local.load_failed.*，重试重读本地盘。
        failureStateView.translatesAutoresizingMaskIntoConstraints = false
        failureStateView.configure(kind: .error, title: NSLocalizedString("local.load_failed.title", comment: ""), subtitle: NSLocalizedString("local.load_failed.subtitle", comment: ""), iconName: "icon_refresh", actionTitle: NSLocalizedString("common.retry", comment: ""), onAction: { [weak self] in
            guard let self = self else { return }
            self.loadFailed = false
            self.showingSkeletonForRetry = true
            self.render()
            self.reloadMemory()
        })
        failureStateView.isHidden = true
        emptyContainer.addSubview(failureStateView)
        NSLayoutConstraint.activate([
            emptyStateView.centerXAnchor.constraint(equalTo: emptyContainer.centerXAnchor),
            BearyStateView.upperThirdCenterYConstraint(for: emptyStateView, in: emptyContainer),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: emptyContainer.leadingAnchor, constant: BearySpace.lg),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: emptyContainer.trailingAnchor, constant: -BearySpace.lg),
            failureStateView.centerXAnchor.constraint(equalTo: emptyContainer.centerXAnchor),
            BearyStateView.upperThirdCenterYConstraint(for: failureStateView, in: emptyContainer),
            failureStateView.leadingAnchor.constraint(greaterThanOrEqualTo: emptyContainer.leadingAnchor, constant: BearySpace.lg),
            failureStateView.trailingAnchor.constraint(lessThanOrEqualTo: emptyContainer.trailingAnchor, constant: -BearySpace.lg),
        ])
    }

    /// 空态表尾高重算：高＝表高－顶距（空态时表头已摘，剩余区即
    /// 顶距下方整段）；同值 no-op。表未布局时等 viewDidLayoutSubviews。
    private func resizeEmptyFooter() {
        guard tableView.tableFooterView === emptyContainer else { return }
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : view.bounds.width
        guard width > 0, tableView.bounds.height > 0 else { return }
        let height = max(tableView.bounds.height - tableView.contentInset.top, 0)
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        guard emptyContainer.frame != frame else { return }
        emptyContainer.frame = frame
        tableView.tableFooterView = emptyContainer
    }

    /// 首帧骨架（polish-p1-11 预览 B）：结构同真实页——日期行＋大数字卡＋
    /// pill 行＋最近几场行条；扫光走共享 BearySkeletonShimmerView。无文字
    /// 冒充内容（日期是真实今天），读屏跳过、不接点按。
    private func buildSkeleton() {
        skeletonView.backgroundColor = BearyColors.bg
        skeletonView.isHidden = true
        skeletonView.isUserInteractionEnabled = false
        skeletonView.isAccessibilityElement = false
        skeletonView.accessibilityElementsHidden = true
        skeletonView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(skeletonView)
        let topConstraint = skeletonView.topAnchor.constraint(equalTo: view.topAnchor)
        skeletonTopConstraint = topConstraint
        NSLayoutConstraint.activate([
            topConstraint,
            skeletonView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            skeletonView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            skeletonView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        skeletonDateLabel.font = BearyDynamicType.secondaryFont()
        skeletonDateLabel.adjustsFontForContentSizeCategory = true
        skeletonDateLabel.textColor = BearyColors.gray
        skeletonDateLabel.numberOfLines = 1

        var blocks: [UIView] = []
        func bar(width: CGFloat? = nil, height: CGFloat) -> UIView {
            let view = BearySkeletonShimmerView.bar(width: width, height: height)
            blocks.append(view)
            return view
        }

        let bigSkeletonCard = UIView()
        bigSkeletonCard.backgroundColor = BearyColors.surface1
        bigSkeletonCard.layer.cornerRadius = BearyCorners.single
        let bigSkeletonStack = UIStackView(arrangedSubviews: [bar(width: 150, height: 30), bar(width: 200, height: 14)])
        bigSkeletonStack.axis = .vertical
        bigSkeletonStack.alignment = .leading
        bigSkeletonStack.spacing = BearySpace.md
        bigSkeletonStack.translatesAutoresizingMaskIntoConstraints = false
        bigSkeletonCard.addSubview(bigSkeletonStack)
        NSLayoutConstraint.activate([
            bigSkeletonStack.topAnchor.constraint(equalTo: bigSkeletonCard.topAnchor, constant: BearySpace.xxl),
            bigSkeletonStack.leadingAnchor.constraint(equalTo: bigSkeletonCard.leadingAnchor, constant: BearySpace.xxl),
            bigSkeletonStack.trailingAnchor.constraint(lessThanOrEqualTo: bigSkeletonCard.trailingAnchor, constant: -BearySpace.xxl),
            bigSkeletonStack.bottomAnchor.constraint(equalTo: bigSkeletonCard.bottomAnchor, constant: -BearySpace.xxl),
        ])

        let pillSpacer = UIView()
        pillSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let pillRow = UIStackView(arrangedSubviews: [bar(width: 72, height: 32), bar(width: 72, height: 32), bar(width: 72, height: 32), pillSpacer])
        pillRow.axis = .horizontal
        pillRow.spacing = BearySpace.sm

        let stack = UIStackView(arrangedSubviews: [skeletonDateLabel, bigSkeletonCard, pillRow])
        stack.axis = .vertical
        stack.spacing = BearySpace.lg
        for _ in 0..<3 {
            let row = UIStackView(arrangedSubviews: [bar(width: 90, height: 12), bar(width: 220, height: 16), bar(width: 260, height: 12)])
            row.axis = .vertical
            row.alignment = .leading
            row.spacing = BearySpace.xs
            stack.addArrangedSubview(row)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        skeletonView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: skeletonView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: skeletonView.leadingAnchor, constant: BearySpace.lg),
            stack.trailingAnchor.constraint(equalTo: skeletonView.trailingAnchor, constant: -BearySpace.lg),
        ])

        let shimmer = BearySkeletonShimmerView(blocks: blocks)
        shimmer.translatesAutoresizingMaskIntoConstraints = false
        skeletonView.addSubview(shimmer)
        NSLayoutConstraint.activate([
            shimmer.topAnchor.constraint(equalTo: skeletonView.topAnchor),
            shimmer.bottomAnchor.constraint(equalTo: skeletonView.bottomAnchor),
            shimmer.leadingAnchor.constraint(equalTo: skeletonView.leadingAnchor),
            shimmer.trailingAnchor.constraint(equalTo: skeletonView.trailingAnchor),
        ])
        skeletonShimmer = shimmer
    }

    /// 顶部日期文案（今天，按设备时区）：真实页与骨架共用一处。
    private func todayDateText() -> String {
        let today = Date()
        let monthDay = BearyLocalizedDate.monthDayString(from: today, timeZone: .current)
        let weekday = BearyLocalizedDate.formatter(template: "EEEE", zhFormat: "EEEE", timeZone: .current).string(from: today)
        return [monthDay, weekday].joined(separator: " · ")
    }

    private func sizeHeaderToFit() {
        guard let header = tableView.tableHeaderView else { return }
        let width = tableView.bounds.width
        guard width > 0 else { return }
        if header.frame.width != width { header.frame.size.width = width }
        header.setNeedsLayout()
        header.layoutIfNeeded()
        let height = header.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height
        if header.frame.height != height {
            header.frame.size.height = height
            tableView.tableHeaderView = header
        }
    }

    // MARK: - 渲染

    private func render() {
        let hasEntries = data?.entries.isEmpty == false
        // 首帧（聚合未落定）与失败重试中出骨架，不露空白；已有内容重算不出。
        let showSkeleton = false // 纯本地直接显示（Li 2026-12-16）：不出骨架屏
        BearyMotion.setHidden(showSkeleton == false, on: skeletonView)
        if showSkeleton {
            skeletonDateLabel.text = todayDateText()
            skeletonShimmer?.startShimmer()
        } else {
            skeletonShimmer?.stopShimmer()
        }
        let showFailure = loadFailed && hasEntries == false
        let showEmpty = data != nil && hasEntries == false && loadFailed == false && showSkeleton == false
        // 空／失败态进表尾滚动层：表恒在位（下拉回弹带空态同拍），
        // 空态时摘表头（统计卡等不与空态同屏），有内容时挂回表头、
        // 摘空态表尾。首帧聚合未落定（data 为 nil 且未失败）两边都不挂，
        // 只留空白不冒充真空。
        if showEmpty || showFailure {
            if tableView.tableHeaderView != nil {
                tableView.tableHeaderView = nil
            }
            if tableView.tableFooterView !== emptyContainer {
                tableView.tableFooterView = emptyContainer
            }
            resizeEmptyFooter()
        } else {
            if tableView.tableFooterView === emptyContainer {
                tableView.tableFooterView = nil
            }
            if hasEntries, tableView.tableHeaderView == nil {
                tableView.tableHeaderView = headerView
                sizeHeaderToFit()
            }
        }
        // 空/失败同位互换不重叠：进场态淡入时退场态先瞬藏，
        // 不双态同屏淡入淡出 0.2s（骨架与容器同理只留一主角，
        // 骨架退场由 setHidden 淡出、空态在其下淡入）。
        if showEmpty && !failureStateView.isHidden {
            failureStateView.layer.removeAllAnimations()
            failureStateView.alpha = 0
        }
        if showFailure && !emptyStateView.isHidden {
            emptyStateView.layer.removeAllAnimations()
            emptyStateView.alpha = 0
        }
        emptyStateView.isHidden = showEmpty == false
        failureStateView.isHidden = showFailure == false
        guard let data = data, hasEntries else { return }

        dateLabel.text = todayDateText()

        // 大数字卡：没选天气时不出卡；数字与最早一篇都按当前交集算
        // （opt-A4：原按天气总数，与季节交集列表对不上）。
        if let key = selectedWeather {
            let filtered = filteredEntries
            let earliest = filtered.min { ($0.createdAt ?? Int.max) < ($1.createdAt ?? Int.max) }
            BearyMotion.setHidden(false, on: bigCard)
            let unit = Self.weatherUnitName(for: key)
            let number = NSMutableAttributedString(string: "\(filtered.count)", attributes: [.font: BearyDynamicType.memoryBigNumberFont()])
            number.append(NSAttributedString(string: " " + String(format: NSLocalizedString("memory.big_unit", comment: ""), unit), attributes: [.font: BearyDynamicType.memoryBigNumberUnitFont()]))
            bigNumberLabel.attributedText = number
            if let earliest = earliest, let created = earliest.createdAt {
                let yearMonth = BearyLocalizedDate.yearMonthString(from: Date(millisecondsSince1970: created), timeZone: BearyBeijingDay.timeZone(tzName: earliest.tzName))
                bigEarliestLabel.text = String(format: NSLocalizedString("memory.earliest", comment: ""), yearMonth)
            } else {
                // 无最早一篇也保留一行占位高，筛选切换时卡高不变。
                bigEarliestLabel.text = " "
            }
        } else {
            BearyMotion.setHidden(true, on: bigCard)
        }

        // 天气 pill 行：只显示有日记的 key；一个没有时整行藏起。
        let weatherKeys = Self.weatherKeys.filter { (data.weatherCounts[$0] ?? 0) > 0 }
        BearyMotion.setHidden(weatherKeys.isEmpty, on: weatherLabel)
        BearyMotion.setHidden(weatherKeys.isEmpty, on: weatherScroll)
        rebuildPills(in: weatherStack, scroll: weatherScroll, heightConstraints: &weatherScrollHeight, items: weatherKeys.map { key in
            (name: Self.weatherPillName(for: key), count: data.weatherCounts[key] ?? 0, selected: selectedWeather == key, action: #selector(weatherPillTapped(_:)), tag: key)
        })

        // 季节 pill 行：只显示有日记的季节。
        let seasons = Season.allCases.filter { (data.seasonCounts[$0] ?? 0) > 0 }
        BearyMotion.setHidden(seasons.isEmpty, on: seasonLabel)
        BearyMotion.setHidden(seasons.isEmpty, on: seasonScroll)
        rebuildPills(in: seasonStack, scroll: seasonScroll, heightConstraints: &seasonScrollHeight, items: seasons.map { season in
            (name: Self.seasonPillName(for: season), count: data.seasonCounts[season] ?? 0, selected: selectedSeason == season, action: #selector(seasonPillTapped(_:)), tag: season.rawValue)
        })

        // “全部”展开后按钮原位变「收起」，点按收回默认篇数（polish-p1-12）；
        // 总数不超过默认篇数时按钮不出。
        BearyMotion.setHidden(filteredTotalCount <= Self.recentLimit, on: showAllButton)
        showAllButton.setTitle(NSLocalizedString(showingAll ? "memory.collapse" : "memory.all", comment: ""), for: .normal)
        showAllButton.accessibilityTraits = showingAll ? [.button, .selected] : .button
        sectionHeadStack.isHidden = false

        BearyMotion.crossfade(tableView) { self.tableView.reloadData() }
        sizeHeaderToFit()
    }

    /// pill 行更新（复用不重建）：按 tag 认领已有钮、原地更新标题与
    /// 选中态，只移除消失的、新建新增的。每次渲染销毁重建会让读屏
    /// 焦点掉回页首——点完一枚 pill 焦点必须留在原钮上。选中钮不在
    /// 横滑可见区时滚入可见（默认选中的今天天气/当季可能排在屏外）。
    private func rebuildPills(in stack: UIStackView, scroll: UIScrollView, heightConstraints: inout [NSLayoutConstraint], items: [(name: String, count: Int, selected: Bool, action: Selector, tag: String)]) {
        var existingByTag: [String: UIButton] = [:]
        for view in stack.arrangedSubviews {
            if let button = view as? UIButton, let tag = button.accessibilityIdentifier {
                existingByTag[tag] = button
            }
        }
        var firstButton: UIButton?
        var selectedButton: UIButton?
        for (index, item) in items.enumerated() {
            let button: UIButton
            if let existing = existingByTag.removeValue(forKey: item.tag) {
                button = existing
                // 顺序变化时挪位（insertArrangedSubview 对已在栈内的
                // 视图即移动，不销毁，焦点不丢）。
                if stack.arrangedSubviews.firstIndex(of: button) != index {
                    stack.insertArrangedSubview(button, at: index)
                }
            } else {
                // polish-p1-8：pill Hit44 扩命中，视觉高不变。
                button = BearyHit44Button(type: .system)
                BearyPillButton.configureSelectable(button)
                button.accessibilityIdentifier = item.tag
                button.addTarget(self, action: item.action, for: .touchUpInside)
                button.bearyAddPressFeedback()
                stack.insertArrangedSubview(button, at: index)
            }
            button.setTitle(String(format: NSLocalizedString("memory.pill.title_format", comment: ""), item.name, item.count), for: .normal)
            if button.accessibilityTraits.contains(.selected) != item.selected {
                BearyMotion.crossfade(button) { BearyPillButton.applySelected(button, selected: item.selected) }
            } else {
                BearyPillButton.applySelected(button, selected: item.selected)
            }
            button.accessibilityLabel = String(format: NSLocalizedString("memory.pill.accessibility_label", comment: ""), item.name, item.count)
            if firstButton == nil { firstButton = button }
            if item.selected { selectedButton = button }
        }
        // 消失的 pill 才移除（其余原地保留，见上方复用口径）。
        for (_, stale) in existingByTag {
            stack.removeArrangedSubview(stale)
            stale.removeFromSuperview()
        }
        // 滚动行高至少 44（命中区不被横滑容器裁掉，polish-p1-8），
        // 大字号 pill 高过 44 时跟 pill 内容高走、不裁字。
        heightConstraints.forEach { $0.isActive = false }
        heightConstraints = []
        if let first = firstButton {
            let atLeastPill = scroll.heightAnchor.constraint(greaterThanOrEqualTo: first.heightAnchor)
            let hitHeight = scroll.heightAnchor.constraint(equalToConstant: 44)
            hitHeight.priority = UILayoutPriority(999)
            NSLayoutConstraint.activate([atLeastPill, hitHeight])
            heightConstraints = [atLeastPill, hitHeight]
        }
        // 选中钮滚入可见：布局落位后量帧，未全露才滚（不打断已可见时
        // 用户自己的横滑位置）。
        if let selectedButton = selectedButton {
            scroll.layoutIfNeeded()
            let visibleRect = CGRect(x: scroll.contentOffset.x, y: 0, width: scroll.bounds.width, height: scroll.bounds.height)
            if scroll.bounds.width > 0, selectedButton.frame.width > 0, visibleRect.contains(selectedButton.frame) == false {
                scroll.scrollRectToVisible(selectedButton.frame, animated: false)
            }
        }
    }

    /// pill 点按后播报筛选结果篇数（焦点留在原钮，只补一句结果，
    /// 不发 screenChanged 抢焦点）。
    private func announceFilterResult(name: String, selected: Bool) {
        let key = selected ? "memory.filter.selected_announcement" : "memory.filter.deselected_announcement"
        UIAccessibility.post(notification: .announcement, argument: String(format: NSLocalizedString(key, comment: ""), name, filteredTotalCount))
    }

    @objc private func weatherPillTapped(_ sender: UIButton) {
        guard let key = sender.accessibilityIdentifier, !key.isEmpty else { return }
        hasManualSelection = true
        showingAll = false
        // 再点已选中的 pill 即取消该天气筛选，回到只按季节看。
        selectedWeather = (selectedWeather == key) ? nil : key
        render()
        announceFilterResult(name: Self.weatherPillName(for: key), selected: selectedWeather == key)
    }

    @objc private func seasonPillTapped(_ sender: UIButton) {
        guard let raw = sender.accessibilityIdentifier, let season = Season(rawValue: raw) else { return }
        hasManualSelection = true
        showingAll = false
        selectedSeason = (selectedSeason == season) ? nil : season
        render()
        announceFilterResult(name: Self.seasonPillName(for: season), selected: selectedSeason == season)
    }

    @objc private func showAllTapped() {
        showingAll.toggle()
        render()
    }

    // MARK: - UITableViewDataSource / Delegate

    /// 滚动收栏（Li 2026-12-13 定，与时间线同口径）：上滑藏底栏与
    /// 悬浮 +（本页无顶栏），下滑/近顶恢复。只认主表，pill 横滚不算。
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        if let progress = chromeScrollTracker.update(
            offsetY: scrollView.contentOffset.y,
            topInset: scrollView.adjustedContentInset.top,
            userScrolling: scrollView.isDragging || scrollView.isDecelerating,
            currentProgress: SceneDelegate.chrome?.chromeHideProgress ?? 0) {
            SceneDelegate.chrome?.applyChromeHideProgress(progress)
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let data = data, !data.entries.isEmpty else { return 0 }
        let list = visibleEntries
        // 交集为空时留一行说明（pill 本身都有数，空只发生在天气×季节交集上）。
        return list.isEmpty ? 1 : list.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let list = visibleEntries
        if list.isEmpty {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            cell.backgroundColor = BearyColors.bg
            cell.textLabel?.text = NSLocalizedString("memory.empty_filter", comment: "")
            cell.textLabel?.font = BearyDynamicType.secondaryFont()
            cell.textLabel?.textColor = BearyColors.gray
            cell.textLabel?.textAlignment = .center
            return cell
        }
        guard let cell = tableView.dequeueReusableCell(withIdentifier: EntryCell.reuseId, for: indexPath) as? EntryCell else {
            return UITableViewCell()
        }
        cell.configure(entry: list[indexPath.row], dark: traitCollection.userInterfaceStyle == .dark)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let list = visibleEntries
        guard indexPath.row < list.count else { return }
        onOpenEntry?(list[indexPath.row])
    }

    // MARK: - 行

    private final class EntryCell: UITableViewCell {
        static let reuseId = "BearyMemoryEntryCell"

        private let dateLabel = UILabel()
        private let titleLabel = UILabel()
        private let excerptLabel = UILabel()
        private let divider = BearyDividerView.make()

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            // 不走系统选中灰底，按压反馈由 setHighlighted 的内容淡化承担。
            selectionStyle = .none
            backgroundColor = BearyColors.bg
            contentView.addSubview(divider)
            dateLabel.font = BearyDynamicType.buttonRegularFont()
            dateLabel.adjustsFontForContentSizeCategory = true
            dateLabel.textColor = BearyColors.gray
            titleLabel.font = BearyDynamicType.cardTitleFont()
            titleLabel.adjustsFontForContentSizeCategory = true
            titleLabel.numberOfLines = 1
            excerptLabel.font = BearyDynamicType.secondaryFont()
            excerptLabel.adjustsFontForContentSizeCategory = true
            excerptLabel.textColor = BearyColors.gray
            excerptLabel.numberOfLines = 2
            let stack = UIStackView(arrangedSubviews: [dateLabel, titleLabel, excerptLabel])
            stack.axis = .vertical
            stack.spacing = BearySpace.xs
            stack.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(stack)
            NSLayoutConstraint.activate([
                divider.topAnchor.constraint(equalTo: contentView.topAnchor),
                divider.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: BearySpace.lg),
                divider.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -BearySpace.lg),
                stack.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: BearySpace.md),
                stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: BearySpace.lg),
                stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -BearySpace.lg),
                stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -BearySpace.md),
            ])
        }

        required init?(coder: NSCoder) { return nil }

        override func setHighlighted(_ highlighted: Bool, animated: Bool) {
            super.setHighlighted(highlighted, animated: animated)
            let apply = { self.contentView.alpha = highlighted ? 0.55 : 1 }
            if animated && !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: apply)
            } else {
                apply()
            }
        }

        /// 日记文字统一走 inlineAttributedText（[mood:]/[gif:] 记号转内联图，
        /// 不许纯文本贴出）；标题缺失时取正文首行，摘要取下一行。
        func configure(entry: Entry, dark: Bool) {
            let tz = BearyBeijingDay.timeZone(tzName: entry.tzName)
            if let created = entry.createdAt {
                dateLabel.text = BearyLocalizedDate.slashDateString(from: Date(millisecondsSince1970: created), timeZone: tz)
            } else {
                dateLabel.text = nil
            }
            let (title, excerpt) = Self.titleAndExcerpt(for: entry)
            titleLabel.attributedText = BearyText.inlineAttributedText(from: title, font: BearyDynamicType.cardTitleFont(), color: BearyColors.ink, paragraphStyle: nil, dark: dark)
            let excerptParagraph = NSMutableParagraphStyle()
            excerptParagraph.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
            if let excerpt = excerpt {
                excerptLabel.isHidden = false
                excerptLabel.attributedText = BearyText.inlineAttributedText(from: excerpt, font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, paragraphStyle: excerptParagraph, dark: dark)
            } else {
                excerptLabel.isHidden = true
            }
        }

        private static func titleAndExcerpt(for entry: Entry) -> (title: String, excerpt: String?) {
            let rawTitle = entry.title?.trimmed ?? ""
            let lines = (entry.content ?? "").components(separatedBy: .newlines)
                .map { $0.trimmedWhitespace }
                .filter { !$0.isEmpty }
            if !rawTitle.isEmpty {
                return (rawTitle, lines.first(where: { $0 != rawTitle }))
            }
            guard let first = lines.first else { return ("", nil) }
            return (first, lines.dropFirst().first)
        }
    }
}


// 滚动收栏吸附（2026-12-21 统一进度）：松手／减速停稳后吸附终态。
extension BearyMemoryViewController {
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === tableView, !decelerate else { return }
        SceneDelegate.chrome?.settleChromeHideProgress()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        SceneDelegate.chrome?.settleChromeHideProgress()
    }
}
