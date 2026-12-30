import UIKit
import MapKit
import CoreLocation

// ===== 日记地图（批 E，2026-10-30；预览 v3 第 2/3 节，方案 A）=====
// 入口：仅本人页（openDiaryMap 有 guard isOwnProfile）→ 更多照片区下方独立行
// “日记地图”（批 C 新版我的页尚未合入，入口先以独立行实现、不改 C 的 tab 结构；
// 与 C 合入时以 C 为准对齐）。
// 聚合：本人按精确地点名 + 区级聚合（同名换区拆成不同组，只有地点名
// 的记录单独成组、不猜区），私密 + 公开都进；
// 无位置不进地图、不留空点（聚合逻辑见 BearyLocationMap.groups，本页只渲染结果）。
// 2026-12-06 本地优先收窄：他人地图已删，只留本人地图——
// 他人区级聚合、author scope、他人空态（无写日记 CTA）整段删掉。
// 坐标：地图渲染时按文本现场地理编码，坐标只存在本页实例的内存缓存里（随页销毁），
// 永不写盘、不进日记行、不进任何持久化缓存——与“经纬度不持久化”一致。
// 代价（方案 A 已定取舍）：本人地图也只能做到文本级聚合点，不是 POI 米级精确打点；
// 文本歧义/离线时点位可能漂移，编不到的组在原行标“未能在地图上定位”，仍可点进日记。
// 同步（C3）：本页不轮询、不另建地图缓存——全量日记走地图共用入口
// （BearySharedEntryLoader：内存短缓存 → 按日存档 → 网络，同一账号
// 同一 scope 的在途请求共用一批回包；存档完整直接回、半截盘先画可读日、后台再拉网络补全）；
// 取数回来只重算聚合，展示范围（地点组）仍归本页；截断时状态行明示。
// 清单第 7 项：拉取走 timeline scope（见 entriesScope）；
// 首帧即时成图仍用调用方 diaryEntries，后台替换后才为 timeline 口径。
// 从本页进详情回来只传变化（C4）：只读返回不重拉，浏览位置与选中组接着用；
// 编辑/删除/可见性变化由容器按 id 扇出 applyEditedEntry/removeDeletedEntry，
// 本地原地更新，不重走全量分页。删除/回收站/注销走服务端列表变化，下次打开自然同步。
// 切账号：appear 时发现 viewer 变了即按新账号重拉（本人地图只剩 timeline 口径）。
// 列表：未选中时 main 区即地点列表（地点名＋篇数，含尚在编码中的组，
// 编不出坐标的组仍留在原位、行内标“未能在地图上定位”）；点地点行与点地图标记
// 进同一组日记（selectGroup），标题旁「所有地点」清除选中回列表。
// 2026-12-01 改版：地图铺满整页，列表改底部弹窗
// （DiaryMapListSheetViewController 承载 tableView＋状态行，走
// BearySystemSheet）；空态只留状态行一句，列表不再另出一行空态卡片；
// 无图钉时默认视野居中到用户当前城市，不停在整个亚洲。

final class BearyDiaryMapViewController: UIViewController, MKMapViewDelegate, UITableViewDataSource, UITableViewDelegate {
    let mapSource: DiaryMapSource
    var mapLookups: BearyLocationDisplayNames.MapLookups
    var cancelLocalSearch: (() -> Void)?
    var onOpenEntry: ((Entry) -> Void)?
    /// 空态 CTA「写一篇带定位的日记」接线（审查 G16）：本人地图空态时开编辑器；
    /// 由个人页 openDiaryMap 接到容器 presentComposer。
    var onCompose: (() -> Void)?

    let mapView = MKMapView()
    let statusLabel = UILabel()
    let loadMoreFooterView = BearyLoadMoreFooterView()
    let statusStackView = UIStackView()
    /// sheet 内状态行重试钮（行内「重试」，BearyButton.retryInline）：
    /// 页级失败页不在 sheet 内、脚部重试又沉在列表底——长列表被 sheet
    /// 封顶 88% 截住时够不着脚部，故有内容取数失败时状态行旁常驻一个
    /// 重试入口，点按走脚部同款 loadMoreEntries（从中断处续拉）。
    let statusRetryButton = BearyButton.retryInline()
    let tableView = UITableView(frame: .zero, style: .plain)
    /// Consumed once, only against the already-authorized location groups.
    var reviewFocusEntryID: String?
    /// 日记列表底部弹窗（2026-12-01 地图改版）：列表与状态行从页内移进
    /// 系统 sheet（BearySystemSheet：单 custom detent＝内容高、封顶 88%、
    /// 圆角 38pt、抓手下滑／点外收起、无叉叉）；地图铺满整页。
    /// sheet 只承载 tableView 与 statusStackView 两个现成视图，数据源与
    /// 代理仍是本页，选中／返回恢复／重试逻辑一字不动。
    var listSheetViewController: DiaryMapListSheetViewController?
    /// 地图上重开列表的入口（sheet 收起后才显，sheet 在时隐藏）。
    let listEntryButton = BearyHit44Button(type: .system)
    private var listEntryShadowApplied = false
    /// 首帧自动弹出过列表 sheet（失败页在位时不弹，失败恢复后补弹）。
    var hasAutoPresentedListSheet = false
    /// 进详情前 sheet 是否开着：开着则详情返回时重新弹出。
    var listSheetWasOpenBeforeDetail = false
    /// 失败页亮起时收起过 sheet：下次取数成功后补弹回来。
    var listSheetDismissedForFailure = false
    /// 无图钉时默认视野只居中一次（切账号时重置，见 clearMapDataForIdentityChange）。
    var didCenterOnUserLocation = false

    // 失败态走 BearyStateView（居中承载，标题＋常规描边重试钮，动作复用 didTapRetry；
    // 不作全屏约束——StateView 以内容定高，全屏约束会让栈内标题/按钮拉伸）。
    let failureStateView = BearyStateView()
    /// 地图空态（审查 G16）：组为空且不在加载中时挂进 tableView 表尾
    /// 滚动层（统一空态：熊脸＋标题）；sheet 内局部区，容器高 220、
    /// 状态在容器内居中，不贴表框、不上移。
    lazy var mapEmptyFooterView: UIView = {
        let container = UIView()
        container.backgroundColor = .clear
        let stateView = BearyStateView()
        stateView.translatesAutoresizingMaskIntoConstraints = false
        mapEmptyStateView = stateView
        container.addSubview(stateView)
        NSLayoutConstraint.activate([
            stateView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stateView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stateView.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 20),
            stateView.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -20),
        ])
        return container
    }()
    weak var mapEmptyStateView: BearyStateView?
    // 初始投影、半截存档和后台刷新均可能在 isLoadingEntries 为 false 时成表。
    var mapLoadCompleteForIllustration = false

    var allEntries: [Entry] = []
    var groups: [BearyLocationMapGroup] = []
    var unlocatedGroups: [BearyLocationMapGroup] = []
    /// 地理编码暂时失败（网络问题）的组：与“全部候选无匹配”分开记，
    /// 不进“未能在地图上定位”，点按可重试；重算时随未定位列表一并清掉。
    var transientFailedGroups: [BearyLocationMapGroup] = []
    /// 正在文本地理编码的组 ID（2026-12-13 地图只显一钉修）：编码链
    /// 未走完时行内标「定位中」，不让无坐标的组静默消失；编出／编不出
    /// 即摘除，改由标记或未定位注记承接。
    var pendingGeocodeGroupIds: Set<String> = []
    var selectedGroup: BearyLocationMapGroup?
    /// r17-m3：从详情回到原处的专用记忆——进入详情的地点组 id、列表
    /// 偏移、该组篇 id 快照。只读返回时恢复选中组与列表位置；组内篇变了
    /// 才给该地点列表一次 0.18 秒淡变。
    /// 按 id 不按 key 记：同名不同区的两组 key 相同，凭 key 恢复会取错组
    ///（BearyLocationMapGroup 注释：key 只作展示文本，不作身份）。
    var returnGroupId: String?
    var returnTableOffset: CGPoint?
    var returnGroupEntryIds: [String]?
    var pendingMapReturnRestore = false
    /// 跳动审计第八轮第 1 项：返回恢复的代次。下一轮异步
    /// 补设偏移前对代次；用户已选新组／开始拖动／切账号／进了新一次
    /// 详情时代次已变，过期补设直接丢弃，不覆盖新的位置。
    var returnRestoreGeneration = 0
    /// 文本 → 坐标的本页内存缓存（只活在本页实例里，deinit 即丢；绝不写盘）。
    var geocodeCache: [String: CLLocationCoordinate2D] = [:]
    /// 地点组当语言展示名（2026-11-14 存经纬度）：组键是存量文本（旧语言），有坐标的组按
    /// 当前语言重取地名后写这里；列表行与大头针标题优先用它，未解析出时退回组键。只活本页内存。
    var groupDisplayNames: [String: String] = [:]
    /// 选中组内日记行的当语言位置行（2026-11-14 存经纬度）：entry id → 解析出的行文；
    /// 未解析出时行内退回原存文本行。只活本页内存，切选中组时清空。
    var selectedEntryDisplayLines: [String: String] = [:]
    /// 区级文本 → 当语言行政名集合的本页内存缓存（只活在本页实例里，随页销毁）。
    /// 2026-11-14 切语言定位修：日记只存两段文本，区级是按定位当时的系统语言写的
    /// （英文下 "Ningbo"，中文下 "宁波市"）；CLGeocoder 回包的行政字段永远是当前语言，
    /// 切语言后回包字段与存量区级再也精确对不上，校验会把全部候选都拒掉、组进未定位。
    /// 故每区先用当前语言编一次区级本身，取回包的当语言行政名作补充期望集；
    /// 校验仍是精确相等（不放宽成包含匹配），防同名异地误落钉。
    var districtLocaleNamesCache: [String: Set<String>] = [:]
    /// 组 ID → 已定位坐标（逐级聚合的输入）：坐标增量到达即刷新
    /// 当前层聚合；随页销毁。切账号时一并清掉。
    var locatedCoordinates: [String: CLLocationCoordinate2D] = [:]
    /// 聚合 ID → 在图标记：标记对象常驻地图、按聚合 ID 增量 diff，
    /// 层级或成员变化才增删，不随整批解析拆建；随页销毁。
    var clusterAnnotations: [String: DiaryMapAnnotation] = [:]
    /// 新上图待淡入的聚合 ID（动效预览⑤）：refreshClusterAnnotations
    /// 新建标记时登记，didAddAnnotationViews 消费一次即摘除——只淡
    /// 真正新出现的针，已在图的针平移/缩放重现不重播；系统簇针
    /// （MKClusterAnnotation）不登记，不与系统聚合动画打架。
    var pendingAnnotationFadeIds: Set<String> = []
    /// 组 ID → 行政层级（国家/省州/城市/区）：存量字段合并为底，
    /// 有坐标时逆地理编码补齐旧篇缺的层级（见 resolveGroupHierarchy）；
    /// 只活本页内存。
    var groupHierarchies: [String: DiaryLocation] = [:]
    /// 已发起层级逆编的组：失败不重试刷请求，留存量字段回退。
    var hierarchyResolveAttempted: Set<String> = []
    /// 上次聚合用的原始缩放档：regionDidChange 只在跨档时重建聚合，
    /// 同档拖动不碰标记（防闪烁、保选中气泡）。
    var lastClusterRawLevel: DiaryMapClusterLevel?
    var loadGeneration = 0
    /// 列表骨架态（无数据时的取数起步）：列表出 3 行骨架卡、状态行留空，
    /// 替代“加载中…”文字；有数据时的后台刷新不进骨架，旧列表即占位。
    /// applySharedLoad 回包即清旗（唯一终点，覆盖全部退出分支）。
    var isLoadingEntries = false
    let skeletonRowCount = 3
    /// 地理编码代次（审计 24）：每次重算、切账号、页面退出都换代并取消在途请求，
    /// 旧编码回调凭代次一律丢弃，不得写回本页。
    var geocodeGeneration = 0
    var activeGeocoder: CLGeocoder?
    var didInitialGeocode = false
    /// 首次视野的起点快照（扫荡 130，#1220 守卫）：整批初始解析完成时，
    /// 只有用户尚未动过地图才整体调整视野；用户已拖动／缩放过则跳过
    /// 本次调整、视角留给用户（之后批次本来就不再抢区域）。快照在
    /// 取数开始（fetchAllEntries）或重算开始（regroupAndGeocode，
    /// 无在途快照时）取，链尾 applyGeocodedGroups 消费后清空。
    var regionBeforeFirstGeocode: MKCoordinateRegion?

    init(initialEntries: [Entry], source: DiaryMapSource? = nil, onOpenEntry: ((Entry) -> Void)?) {
        let authority = source ?? DiaryMapSource()
        self.mapSource = authority
        self.mapLookups = authority.makeMapLookups()
        self.allEntries = authority.project(initialEntries)
        self.onOpenEntry = onOpenEntry
        super.init(nibName: nil, bundle: nil)
        authority.maps.add(self)
        title = NSLocalizedString("map.title", comment: "")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyReviewPaper.page
        // N40 两入口统一顶栏：根页（新导航栈）与 push 路（他人主页栈
        // 藏导航栏）都走自有 BearyTopBar（独立于地图的同纸色标题
        // 和原生返回控件），系统导航栏两路都藏（viewWillAppear/Disappear 存恢复）。
        let isRootEntry = navigationController?.viewControllers.first === self
        let mapTopBar = BearyTopBar(title: NSLocalizedString("map.title", comment: ""), adaptiveHeight: true) { [weak self] in
            if isRootEntry {
                self?.didTapClose()
            } else {
                self?.didTapPushedBack()
            }
        }
        if isRootEntry {
            mapTopBar.backButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 24), for: .normal)
            mapTopBar.backButton.accessibilityLabel = NSLocalizedString("common.close", comment: "")
        }
        mapTopBar.backgroundColor = BearyReviewPaper.page
        mapTopBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mapTopBar)
        NSLayoutConstraint.activate([
            mapTopBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            mapTopBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mapTopBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        mapTopBarView = mapTopBar
        mapView.translatesAutoresizingMaskIntoConstraints = false
        mapView.delegate = self
        mapView.showsUserLocation = false
        applyMapConfiguration()
        view.addSubview(mapView)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = BearyDynamicType.secondaryFont()
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = BearyColors.gray
        statusLabel.numberOfLines = 0
        // 骨架态不写“加载中…”：状态行留空，列表出骨架行；下行 min 高兜底，
        // 留空时行高不塌，回包后计数行出现不顶列表。
        statusLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 16).isActive = true
        statusLabel.text = ""
        // 状态行旁挂行内重试钮（sheet 内常驻入口）：列表底部脚部也有失败重试，
        // 但 sheet 按内容高封顶 88%，长列表时脚部沉在底下够不着；有内容取数
        // 失败时这里亮「重试」，点按走脚部同款 loadMoreEntries（见 updateMapFooter）。
        statusStackView.translatesAutoresizingMaskIntoConstraints = false
        statusStackView.axis = .horizontal
        statusStackView.alignment = .center
        statusStackView.spacing = BearySpace.sm
        statusStackView.addArrangedSubview(statusLabel)
        statusRetryButton.translatesAutoresizingMaskIntoConstraints = false
        statusRetryButton.addTarget(self, action: #selector(statusRetryTapped), for: .touchUpInside)
        statusRetryButton.bearyAddPressFeedback()
        statusRetryButton.isHidden = true
        statusRetryButton.setContentHuggingPriority(.required, for: .horizontal)
        statusRetryButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusStackView.addArrangedSubview(statusRetryButton)
        // 列表与状态行改走底部弹窗：不在本页加视图，弹出 sheet 时由
        // DiaryMapListSheetViewController 承载（见 viewDidLoad 末尾的约束）。

        tableView.translatesAutoresizingMaskIntoConstraints = false
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        tableView.delaysContentTouches = false
        tableView.showsVerticalScrollIndicator = false
        tableView.backgroundColor = BearyReviewPaper.page
        tableView.separatorStyle = .none
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 84
        tableView.sectionHeaderTopPadding = 0
        tableView.cellLayoutMarginsFollowReadableWidth = true
        BearyReviewPaper.keepTopClear(tableView)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(BearyReviewMapCell.self, forCellReuseIdentifier: "DiaryMapCell")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "DiaryMapGroupCell")
        tableView.register(BearySkeletonCell.self, forCellReuseIdentifier: BearySkeletonCell.reuseIdentifier)
        // 同上：tableView 不加进本页，sheet 承载。

        failureStateView.translatesAutoresizingMaskIntoConstraints = false
        failureStateView.configure(kind: .error, title: NSLocalizedString("common.load_failed", comment: ""), subtitle: NSLocalizedString("common.network_unstable", comment: ""), iconName: "icon_cloud_off", actionTitle: NSLocalizedString("common.retry", comment: ""), actionIconName: "icon_refresh", onAction: { [weak self] in self?.didTapRetry() })
        failureStateView.isHidden = true
        view.addSubview(failureStateView)

        // 地图全屏（2026-12-01 改版）：地图铺满整页（顶栏只留返回钮＋
        // 标题「日记地图」，导航栏本身不动）；列表与状态行改走底部弹窗，
        // 不再占页内位置。tableView 与 statusStackView 仍在本页创建、
        // 本页任数据源／代理，只是不再加进本页视图——弹出 sheet 时由
        // DiaryMapListSheetViewController 承载。
        NSLayoutConstraint.activate([
            mapView.topAnchor.constraint(equalTo: mapTopBar.bottomAnchor),
            mapView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            mapView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            failureStateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            BearyStateView.upperThirdCenterYConstraint(for: failureStateView, in: view),
            failureStateView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.xxxl),
            failureStateView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.xxxl),
        ])

        // 地图上重开列表的入口：sheet 收起后才显的胶囊钮（全圆角药丸、
        // surface2 底、墨字），点按弹出列表 sheet；sheet 在时隐藏。
        listEntryButton.translatesAutoresizingMaskIntoConstraints = false
        // 2026-12-13 Li 真机：.system 型按钮只设 backgroundColor 时
        // 胶囊底不渲染、只剩白字浮在地图上。改走 UIButton.Configuration
        // 明写实色底＋全圆角，底衬必出；阴影把胶囊从瓦片上托起来，
        // 深浅色都认得出是按钮。命中高 44 不变（下方约束）。
        var listEntryConfig = UIButton.Configuration.plain()
        listEntryConfig.title = NSLocalizedString("map.list", comment: "")
        listEntryConfig.baseForegroundColor = BearyColors.ink
        listEntryConfig.image = BearyIconImages.image(named: "icon_location", pointSize: 20)
        listEntryConfig.imagePadding = BearySpace.sm
        listEntryConfig.background.backgroundColor = BearyReviewPaper.page
        listEntryConfig.background.cornerRadius = 999
        listEntryConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: BearySpace.lg, bottom: 0, trailing: BearySpace.lg)
        listEntryConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = BearyDynamicType.buttonSmallFont()
            return attributes
        }
        listEntryButton.configuration = listEntryConfig
        // 地图上悬浮胶囊钮走 L1 三层暖灰影（2026-12-14 统一口径，旧
        // 单层黑影 .25 作废）；影形圆角取半高，首次布局时 apply
        // （此处 bounds 为零），深浅换档在 traitCollectionDidChange。
        listEntryButton.accessibilityLabel = NSLocalizedString("map.list", comment: "")
        listEntryButton.addTarget(self, action: #selector(didTapListEntry), for: .touchUpInside)
        listEntryButton.bearyAddPressFeedback()
        listEntryButton.isHidden = true
        view.addSubview(listEntryButton)
        NSLayoutConstraint.activate([
            listEntryButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            listEntryButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.lg),
            listEntryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            listEntryButton.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor),
        ])

        if let mapTopBarView { view.bringSubviewToFront(mapTopBarView) }
        // 先用调用方已加载的日记即时成图，再后台拉全量分页替换（不空等）。
        if mapSource.isCurrent {
            regroupAndGeocode()
        } else {
            clearMapDataForIdentityChange()
        }
        // 开发者模式变化：强制空态 / 报错态 / 加载态（见 handleDevModeChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleDevModeChanged(_:)), name: .bearyDeveloperModeChanged, object: nil)
        fetchAllEntries()
    }

    /// 深色弱化强调：默认配置深色下底图大片墨绿、国家名红字过于抢眼，
    /// muted 走系统弱化配色；浅色保持默认配置不动（2026-12-13 Li 真机报）。
    func applyMapConfiguration() {
        mapView.preferredConfiguration = traitCollection.userInterfaceStyle == .dark
            ? MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
            : MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.userInterfaceStyle != previousTraitCollection?.userInterfaceStyle {
            applyMapConfiguration()
            if listEntryButton.bounds.height > 0 {
                BearyShadow.applyL1(to: listEntryButton, cornerRadius: listEntryButton.bounds.height / 2)
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 首次布局 bounds 落定才 apply L1（影形圆角取半高），
        // 之后只跟 shadowPath；深浅换档走 traitCollectionDidChange。
        guard listEntryButton.bounds.height > 0 else { return }
        if listEntryShadowApplied {
            BearyShadow.updateLayeredShadow(on: listEntryButton)
        } else {
            listEntryShadowApplied = true
            BearyShadow.applyL1(to: listEntryButton, cornerRadius: listEntryButton.bounds.height / 2)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 列表 sheet 首帧自动弹出（改版前列表就在页内可见，改版后同款可见）；
        // 失败页在位时不弹（失败页须看得见），恢复后由取数成功分支补弹。
        if !hasAutoPresentedListSheet {
            hasAutoPresentedListSheet = true
            let focus = reviewFocusEntryID
            reviewFocusEntryID = nil
            if failureStateView.isHidden, let focus, mapSource.isCurrent,
               let group = groups.first(where: { $0.entries.contains(where: { $0.id == focus }) }) {
                selectGroup(group)
            } else if failureStateView.isHidden {
                presentListSheet()
            } else {
                listEntryButton.isHidden = false
            }
        } else if listSheetWasOpenBeforeDetail {
            listSheetWasOpenBeforeDetail = false
            presentListSheet()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // N40：藏系统导航栏，只留自有顶栏；进入前显隐存下出页恢复
        // （push 进详情时 viewWillDisappear 恢复、回页再藏）。
        if savedNavigationBarHidden == nil {
            savedNavigationBarHidden = navigationController?.isNavigationBarHidden
        }
        navigationController?.setNavigationBarHidden(true, animated: animated)
        guard mapSource.isCurrent else {
            clearMapDataForIdentityChange()
            mapSource.requestIfNeeded()
            return
        }
        // 跳动审计第三批 #6：只读返回当场消费本次恢复——viewWillAppear 在
        // 详情返回时即触发；只靠 regroup 消费时，旗标会一直滞留到下一次
        // 重算才生效，期间用户的新操作会被旧恢复覆盖。已在 regroup 里
        // 消费过时旗标已清，此处是 no-op，不会双份恢复。
        restoreMapReturnContextIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if let savedNavigationBarHidden {
            navigationController?.setNavigationBarHidden(savedNavigationBarHidden, animated: animated)
            self.savedNavigationBarHidden = nil
        }
        // 页面退出（pop / dismiss）才取消：在途编码换代，CLGeocoder 取消后
        // 的回调即使到达也凭代次丢弃。进详情不算退出，不取消，返回后重拉
        // 完成时 regroup 再换代。
        if isMovingFromParent || isBeingDismissed {
            cancelGeocoding()
        }
    }

    deinit {
        mapLookups.cancel()
        cancelLocalSearch?()
        activeGeocoder?.cancelGeocode()
    }

    override func accessibilityPerformEscape() -> Bool {
        guard presentedViewController == nil else { return false }
        if navigationController?.viewControllers.first === self {
            didTapClose()
        } else {
            didTapPushedBack()
        }
        return true
    }
    /// N40 统一顶栏与进入前系统导航栏显隐（出页原样恢复）。
    var mapTopBarView: BearyTopBar?
    var savedNavigationBarHidden: Bool?

    // MARK: - 数据：全量取数走共用入口（上限 10 页防无界；不是轮询）
    // 分页与去重在加载器内；本页只持结果与续拉游标，重拉时 generation +1，
    // 旧回包一律丢弃。

    var fetchCollected: [Entry] = []
    /// 分页中断续拉状态：上轮成功页的游标与页码；失败时原地重试
    /// 从该游标续拉，不从头重拉、不动已展示的列表与视角。
    var fetchResumeBefore: Int?
    var fetchResumeBeforeId: String?
    var fetchResumePage: Int = 1
    var fetchInterrupted: Bool = false
    /// 是否触及分页上限（审计新一轮 03；C3 统一口径）：
    /// 本批 10 页已满、末页仍满页，后面可能还有——状态行须明示部分数据，
    /// 不能把截断后的 500 篇当总数报；为 true 时滑到底自动续拉（脚部亮三点）。
    var fetchCapped: Bool = false
    /// 续拉在途：滑到底自动续拉／脚部重试触发的 loadResuming 正在跑；脚部亮三点。
    var isLoadingMore = false
    /// 有内容时取数失败（首页面失败保旧表、或中断部分回包）：脚部亮 failed＋重试，
    /// 自动续拉暂停；无数据失败仍走居中失败页，不亮脚部。
    var fetchFailedWithData = false
    /// 脚部签名：态＋宽，不变不重建 tableFooterView（时间线 updateFooter 同款）。
    var lastMapFooterSignature: String?

    /// 失败静默自动重试一次（2026-11-22 Li 定，盲盒 poolSilentRetried 同款）：
    /// 每批首次取数失败先静默重拉同一页，再失败才落失败态；每批（全量／
    /// 中断续拉／触顶续拉）各一次。取消（会话已变，退出／切号／401 结算的
    /// nil 回包）不重试；离线在页内无法区分——加载器收到页失败即丢弃错误
    /// （BearyEntrySync.fetchNetworkPage 的 case .failure），页内只见
    /// nil／部分结果，离线与 5xx 到页内无差别，故不单独设门，只凭“一次”封顶
    /// （API 层 GET 网络错已先重试过一次，见 BearyAPI.request）。
    var fetchSilentRetried = false

    /// 静默重试的重发锚点：本次请求实际用的 resumePage（中断续拉即
    /// fetchResumePage，触顶续拉为 1；全量取数无意义）。中途失败时改用刚落袋
    /// 的 fetchResumePage（失败页页码），见 trySilentRetry。
    var fetchLastResumePage: Int = 1

    /// 本次取数发起时的会话快照：重试前重比，任一变了说明首发与重试之间
    /// 已退出／切号／401——加载器会把旧回包按失败结算（nil），属取消，不重发。
    var fetchLoadEpoch: Int = 0
    var fetchLoadViewerId: Int?

    /// 拉取 scope（清单第 7 项，Li 拍板）：走 timeline scope（服务端按
    /// session.id 过滤，私密 + 公开 + 投递中全含）；
    /// 2026-12-06 本地优先收窄：他人地图已删，author scope 不再用。
    /// timeline 与 author 同为 created_at DESC
    /// 游标，分页（before=createdAt + before_id=id）一字不动。旧页面不跨账号重用。
    var entriesScope: BearyAPI.Scope {
        return .timeline
    }

    /// 未选中时 main 区列出的地点组：全部组按原顺序常驻，编码结果只改
    /// 行内状态、不搬组——编不出／暂时失败的组仍留在原位，行内标出
    /// “未定位／定位失败，点此重试”，避免异步回包把正在看的行搬走。
    /// 编码完成前组就在列表里，可点进日记，不必等坐标解析出来。
    var listedGroups: [BearyLocationMapGroup] {
        groups
    }

    // MARK: - UITableViewDataSource / Delegate
    // 只有 main 一个 section：地点组常驻原位，编码失败只改行内状态，
    // 不再另开专区搬组——异步回包不再把正在看的行移走。

    enum DiaryMapSection {
        case main
    }

    var diaryMapSections: [DiaryMapSection] {
        [.main]
    }

}
