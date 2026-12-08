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

/// 地图大头针（P1-6）：同名不同区的两组展示名（key）可以相同，
/// 大头针不能再凭 title 认组；groupId 存组 ID，查组一律按它。
final class DiaryMapAnnotation: MKPointAnnotation {
    var groupId: String = ""
}

final class BearyDiaryMapViewController: UIViewController, MKMapViewDelegate, UITableViewDataSource, UITableViewDelegate {
    private var viewerIdAtOpen: Int?
    var onOpenEntry: ((Entry) -> Void)?
    /// 空态 CTA「写一篇带定位的日记」接线（审查 G16）：本人地图空态时开编辑器；
    /// 由个人页 openDiaryMap 接到容器 presentComposer。
    var onCompose: (() -> Void)?

    private let mapView = MKMapView()
    private let statusLabel = UILabel()
    private let loadMoreFooterView = BearyLoadMoreFooterView()
    private let statusStackView = UIStackView()
    /// sheet 内状态行重试钮（行内「重试」，BearyButton.retryInline）：
    /// 页级失败页不在 sheet 内、脚部重试又沉在列表底——长列表被 sheet
    /// 封顶 88% 截住时够不着脚部，故有内容取数失败时状态行旁常驻一个
    /// 重试入口，点按走脚部同款 loadMoreEntries（从中断处续拉）。
    private let statusRetryButton = BearyButton.retryInline()
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    /// 日记列表底部弹窗（2026-12-01 地图改版）：列表与状态行从页内移进
    /// 系统 sheet（BearySystemSheet：单 custom detent＝内容高、封顶 88%、
    /// 圆角 38pt、抓手下滑／点外收起、无叉叉）；地图铺满整页。
    /// sheet 只承载 tableView 与 statusStackView 两个现成视图，数据源与
    /// 代理仍是本页，选中／返回恢复／重试逻辑一字不动。
    private var listSheetViewController: DiaryMapListSheetViewController?
    /// 地图上重开列表的入口（sheet 收起后才显，sheet 在时隐藏）。
    private let listEntryButton = BearyHit44Button(type: .system)
    /// 首帧自动弹出过列表 sheet（失败页在位时不弹，失败恢复后补弹）。
    private var hasAutoPresentedListSheet = false
    /// 进详情前 sheet 是否开着：开着则详情返回时重新弹出。
    private var listSheetWasOpenBeforeDetail = false
    /// 失败页亮起时收起过 sheet：下次取数成功后补弹回来。
    private var listSheetDismissedForFailure = false
    /// 无图钉时默认视野只居中一次（切账号时重置，见 clearMapDataForIdentityChange）。
    private var didCenterOnUserLocation = false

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
    // 失败态走 BearyStateView（居中承载，标题＋常规描边重试钮，动作复用 didTapRetry；
    // 不作全屏约束——StateView 以内容定高，全屏约束会让栈内标题/按钮拉伸）。
    private let failureStateView = BearyStateView()
    /// 地图空态（审查 G16）：组为空且不在加载中时挂进 tableView.backgroundView
    ///（统一空态：熊脸＋标题＋CTA）；容器居中承载（时间线 emptyView 同款）。
    private lazy var mapEmptyBackgroundView: UIView = {
        let container = UIView()
        container.backgroundColor = BearyColors.bg
        let stateView = BearyEmptyStateView()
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
    private weak var mapEmptyStateView: BearyEmptyStateView?

    private var allEntries: [Entry] = []
    private var groups: [BearyLocationMapGroup] = []
    private var unlocatedGroups: [BearyLocationMapGroup] = []
    /// 地理编码暂时失败（网络问题）的组：与“全部候选无匹配”分开记，
    /// 不进“未能在地图上定位”，点按可重试；重算时随未定位列表一并清掉。
    private var transientFailedGroups: [BearyLocationMapGroup] = []
    private var selectedGroup: BearyLocationMapGroup?
    /// r17-m3：从详情回到原处的专用记忆——进入详情的地点组 id、列表
    /// 偏移、该组篇 id 快照。只读返回时恢复选中组与列表位置；组内篇变了
    /// 才给该地点列表一次 0.18 秒淡变。
    /// 按 id 不按 key 记：同名不同区的两组 key 相同，凭 key 恢复会取错组
    ///（BearyLocationMapGroup 注释：key 只作展示文本，不作身份）。
    private var returnGroupId: String?
    private var returnTableOffset: CGPoint?
    private var returnGroupEntryIds: [String]?
    private var pendingMapReturnRestore = false
    /// 跳动审计第八轮第 1 项：返回恢复的代次。下一轮异步
    /// 补设偏移前对代次；用户已选新组／开始拖动／切账号／进了新一次
    /// 详情时代次已变，过期补设直接丢弃，不覆盖新的位置。
    private var returnRestoreGeneration = 0
    /// 文本 → 坐标的本页内存缓存（只活在本页实例里，deinit 即丢；绝不写盘）。
    private var geocodeCache: [String: CLLocationCoordinate2D] = [:]
    /// 地点组当语言展示名（2026-11-14 存经纬度）：组键是存量文本（旧语言），有坐标的组按
    /// 当前语言重取地名后写这里；列表行与大头针标题优先用它，未解析出时退回组键。只活本页内存。
    private var groupDisplayNames: [String: String] = [:]
    /// 选中组内日记行的当语言位置行（2026-11-14 存经纬度）：entry id → 解析出的行文；
    /// 未解析出时行内退回原存文本行。只活本页内存，切选中组时清空。
    private var selectedEntryDisplayLines: [String: String] = [:]
    /// 区级文本 → 当语言行政名集合的本页内存缓存（只活在本页实例里，随页销毁）。
    /// 2026-11-14 切语言定位修：日记只存两段文本，区级是按定位当时的系统语言写的
    /// （英文下 "Ningbo"，中文下 "宁波市"）；CLGeocoder 回包的行政字段永远是当前语言，
    /// 切语言后回包字段与存量区级再也精确对不上，校验会把全部候选都拒掉、组进未定位。
    /// 故每区先用当前语言编一次区级本身，取回包的当语言行政名作补充期望集；
    /// 校验仍是精确相等（不放宽成包含匹配），防同名异地误落钉。
    private var districtLocaleNamesCache: [String: Set<String>] = [:]
    /// 组 ID → 在图标记（P2-9）：标记对象常驻地图、按组 ID 增删改，
    /// 不随整批解析拆建；随页销毁。切账号时随标记一并清掉。
    private var locatedAnnotations: [String: MKPointAnnotation] = [:]
    private var loadGeneration = 0
    /// 列表骨架态（无数据时的取数起步）：列表出 3 行骨架卡、状态行留空，
    /// 替代“加载中…”文字；有数据时的后台刷新不进骨架，旧列表即占位。
    /// applySharedLoad 回包即清旗（唯一终点，覆盖全部退出分支）。
    private var isLoadingEntries = false
    private let skeletonRowCount = 3
    /// 地理编码代次（审计 24）：每次重算、切账号、页面退出都换代并取消在途请求，
    /// 旧编码回调凭代次一律丢弃，不得写回本页。
    private var geocodeGeneration = 0
    private var activeGeocoder: CLGeocoder?
    private var didInitialGeocode = false
    /// 首次视野的起点快照（扫荡 130，#1220 守卫）：整批初始解析完成时，
    /// 只有用户尚未动过地图才整体调整视野；用户已拖动／缩放过则跳过
    /// 本次调整、视角留给用户（之后批次本来就不再抢区域）。快照在
    /// 取数开始（fetchAllEntries）或重算开始（regroupAndGeocode，
    /// 无在途快照时）取，链尾 applyGeocodedGroups 消费后清空。
    private var regionBeforeFirstGeocode: MKCoordinateRegion?


    init(initialEntries: [Entry], onOpenEntry: ((Entry) -> Void)?) {
        self.viewerIdAtOpen = SessionManager.shared.currentUser?.id
        self.allEntries = initialEntries
        self.onOpenEntry = onOpenEntry
        super.init(nibName: nil, bundle: nil)
        title = "日记地图"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        if navigationController?.viewControllers.count == 1, presentingViewController != nil {
            // 全屏页左上角统一左箭头：此前是文字“关闭”，现改 icon_back
            // （push 进栈时系统自带返回钮，本行只服务新起导航栈的根页）。
            navigationItem.leftBarButtonItem = BearyNavigation.backItem(target: self, action: #selector(didTapClose))
        }
        mapView.translatesAutoresizingMaskIntoConstraints = false
        mapView.delegate = self
        mapView.showsUserLocation = false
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
        statusStackView.spacing = 8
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
        tableView.dataSource = self
        tableView.delegate = self
        tableView.addSubview(pullView)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "DiaryMapCell")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "DiaryMapGroupCell")
        tableView.register(BearySkeletonCell.self, forCellReuseIdentifier: BearySkeletonCell.reuseIdentifier)
        // 同上：tableView 不加进本页，sheet 承载。

        failureStateView.translatesAutoresizingMaskIntoConstraints = false
        failureStateView.configure(kind: .error, title: NSLocalizedString("common.load_failed", comment: ""), subtitle: NSLocalizedString("common.network_seems_slow", comment: ""), iconName: "icon_cloud_off", actionTitle: NSLocalizedString("common.retry", comment: ""), actionIconName: "icon_refresh", onAction: { [weak self] in self?.didTapRetry() })
        failureStateView.isHidden = true
        view.addSubview(failureStateView)

        // 地图全屏（2026-12-01 改版）：地图铺满整页（顶栏只留返回钮＋
        // 标题「日记地图」，导航栏本身不动）；列表与状态行改走底部弹窗，
        // 不再占页内位置。tableView 与 statusStackView 仍在本页创建、
        // 本页任数据源／代理，只是不再加进本页视图——弹出 sheet 时由
        // DiaryMapListSheetViewController 承载。
        NSLayoutConstraint.activate([
            mapView.topAnchor.constraint(equalTo: view.topAnchor),
            mapView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            mapView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            failureStateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            failureStateView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            failureStateView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.xxxl),
            failureStateView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.xxxl),
        ])

        // 地图上重开列表的入口：sheet 收起后才显的胶囊钮（全圆角药丸、
        // surface2 底、墨字），点按弹出列表 sheet；sheet 在时隐藏。
        listEntryButton.translatesAutoresizingMaskIntoConstraints = false
        listEntryButton.setTitle(NSLocalizedString("map.list", comment: ""), for: .normal)
        listEntryButton.setTitleColor(BearyColors.ink, for: .normal)
        listEntryButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
        listEntryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        listEntryButton.backgroundColor = BearyColors.surface2
        listEntryButton.layer.cornerRadius = 999
        listEntryButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.xl, bottom: 0, right: BearySpace.xl)
        listEntryButton.accessibilityLabel = NSLocalizedString("map.list", comment: "")
        listEntryButton.addTarget(self, action: #selector(didTapListEntry), for: .touchUpInside)
        listEntryButton.bearyAddPressFeedback()
        listEntryButton.isHidden = true
        view.addSubview(listEntryButton)
        NSLayoutConstraint.activate([
            listEntryButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            listEntryButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.lg),
            listEntryButton.heightAnchor.constraint(equalToConstant: 44),
        ])

        // push 路悬浮返回钮：push 进他人主页 modal 导航栈那路，该栈隐藏
        // 了系统导航栏，既无系统返回钮、也无自定义顶栏，只有边缘手势；
        // 补一个左上角悬浮左箭头钮（32 圆钮 surface2 底，地图瓦片深浅不一、
        // 纯图标易看不清），点按 pop 回上一页。根页路（新起导航栈）走
        // 上方 navigationItem，不进本分支。
        if navigationController?.viewControllers.count ?? 0 > 1 {
            let pushedBackButton = BearyHit44Button(type: .system)
            pushedBackButton.translatesAutoresizingMaskIntoConstraints = false
            if let backImage = BearyIconImages.image(named: "icon_back", pointSize: 18) {
                pushedBackButton.setImage(backImage, for: .normal)
            } else {
                pushedBackButton.setTitle("返回", for: .normal)
                pushedBackButton.setTitleColor(BearyColors.ink, for: .normal)
            }
            pushedBackButton.tintColor = BearyColors.ink
            pushedBackButton.backgroundColor = BearyColors.surface2
            pushedBackButton.layer.cornerRadius = 16
            pushedBackButton.accessibilityLabel = "返回"
            pushedBackButton.addTarget(self, action: #selector(didTapPushedBack), for: .touchUpInside)
            pushedBackButton.bearyAddPressFeedback()
            view.addSubview(pushedBackButton)
            NSLayoutConstraint.activate([
                pushedBackButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
                pushedBackButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                pushedBackButton.widthAnchor.constraint(equalToConstant: 32),
                pushedBackButton.heightAnchor.constraint(equalToConstant: 32),
            ])
        }

        // 先用调用方已加载的日记即时成图，再后台拉全量分页替换（不空等）。
        regroupAndGeocode()
        // 开发者模式变化：强制空态 / 报错态 / 加载态（见 handleDevModeChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleDevModeChanged(_:)), name: .bearyDeveloperModeChanged, object: nil)
        fetchAllEntries()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 列表 sheet 首帧自动弹出（改版前列表就在页内可见，改版后同款可见）；
        // 失败页在位时不弹（失败页须看得见），恢复后由取数成功分支补弹。
        if !hasAutoPresentedListSheet {
            hasAutoPresentedListSheet = true
            if failureStateView.isHidden {
                presentListSheet()
            } else {
                listEntryButton.isHidden = false
            }
        } else if listSheetWasOpenBeforeDetail {
            listSheetWasOpenBeforeDetail = false
            presentListSheet()
        }
    }

    /// 列表 sheet：复用同一实例（dismiss 后可再次 present；承载的
    /// tableView／statusStackView 随 sheet 实例常驻，不用来回搬家）。
    private func makeListSheetIfNeeded() -> DiaryMapListSheetViewController {
        if let sheet = listSheetViewController { return sheet }
        let sheet = DiaryMapListSheetViewController(tableView: tableView, statusStackView: statusStackView)
        sheet.onDismiss = { [weak self] in self?.listSheetDidDismiss() }
        listSheetViewController = sheet
        return sheet
    }

    /// 弹出列表 sheet（已有 presented VC 或失败页在位时不动，不抢呈现）。
    private func presentListSheet() {
        guard presentedViewController == nil else { return }
        guard failureStateView.isHidden else { return }
        let sheet = makeListSheetIfNeeded()
        BearySystemSheet.present(sheet, from: self)
        listEntryButton.isHidden = true
    }

    /// 收起列表 sheet（未弹出时直接走 completion，不重复 dismiss）。
    private func dismissListSheet(completion: (() -> Void)? = nil) {
        guard let sheet = listSheetViewController, presentedViewController === sheet else {
            completion?()
            return
        }
        dismiss(animated: BearyMotion.animated(true), completion: completion)
    }

    /// sheet 被收起（下滑／点外／点篇进详情前）：地图上重开入口显出来。
    private func listSheetDidDismiss() {
        listEntryButton.isHidden = false
    }

    /// 地图上的列表入口：弹出列表 sheet。
    @objc private func didTapListEntry() {
        presentListSheet()
    }

    /// 列表内容变了（重算／回包／选中）后重算 sheet 高：custom detent
    /// 按 preferredContentSize 取高，内容变了须同步刷新 detent；高度
    /// 没变时不碰 detent，不反复触发 sheet 动画。
    private func refreshListSheetSizing() {
        guard let sheet = listSheetViewController, sheet.isViewLoaded else { return }
        let oldHeight = sheet.preferredContentSize.height
        sheet.updatePreferredContentSize(extraBottomInset: view.safeAreaInsets.bottom)
        if sheet.preferredContentSize.height != oldHeight {
            BearySystemSheet.refreshDetentsIfNeeded(for: sheet)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyOpaqueNavigationBar()
        let currentViewerId = SessionManager.shared.currentUser?.id
        if currentViewerId != viewerIdAtOpen {
            // 切账号/登录翻转：数据按新账号重算重拉；
            // 旧 viewer 的内存地理编码缓存一并清掉，不跨账号复用。
            viewerIdAtOpen = currentViewerId
            // 先立即撤下旧身份地图数据，再用新身份重拉（见 clearMapDataForIdentityChange）。
            clearMapDataForIdentityChange()
            // 切账号：P2-9 的组 ID → 标记映射也一并忘掉（旧标记已随
            // clearMapDataForIdentityChange 撤下；映射不忘，下次重算会把
            // 旧标记当“已在图”就地更新却不重新上图）。
            locatedAnnotations.removeAll()
            // r17-m3：旧身份的返回记忆一并作废，不带到新身份
            //（clearMapDataForIdentityChange 已含 cancelGeocoding／
            // selectedGroup = nil／geocodeCache 清空，分支侧同款调用不再重复）。
            clearMapReturnContext()
            fetchAllEntries()
        }
        // C4：只读返回不重拉（详情真有变化时容器按 id 扇出 applyEditedEntry /
        // removeDeletedEntry）；切账号是唯一重拉路径，appear 不再无条件刷新。
        // 跳动审计第三批 #6：只读返回当场消费本次恢复——viewWillAppear 在
        // 详情返回时即触发；只靠 regroup 消费时，旗标会一直滞留到下一次
        // 重算才生效，期间用户的新操作会被旧恢复覆盖。已在 regroup 里
        // 消费过时旗标已清，此处是 no-op，不会双份恢复。
        restoreMapReturnContextIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        restoreNavigationBarAppearance()
        // 页面退出（pop / dismiss）才取消：在途编码换代，CLGeocoder 取消后
        // 的回调即使到达也凭代次丢弃。进详情不算退出，不取消，返回后重拉
        // 完成时 regroup 再换代。
        if isMovingFromParent || isBeingDismissed {
            cancelGeocoding()
        }
    }

    deinit {
        activeGeocoder?.cancelGeocode()
    }

    /// M-04：地图铺满整页，导航栏默认半透明毛玻璃会透出地图瓦片，
    /// 深色瓦片下标题对比度不足；本页改不透明底（bg 色），标题始终可读。
    /// 进页存旧 appearance、出页恢复，全站其他页不受影响。
    private var savedNavBarStandardAppearance: UINavigationBarAppearance?
    private var savedNavBarScrollEdgeAppearance: UINavigationBarAppearance?
    private var savedNavBarCompactAppearance: UINavigationBarAppearance?

    private func applyOpaqueNavigationBar() {
        guard let navigationBar = navigationController?.navigationBar else { return }
        guard savedNavBarStandardAppearance == nil else { return }
        savedNavBarStandardAppearance = navigationBar.standardAppearance
        savedNavBarScrollEdgeAppearance = navigationBar.scrollEdgeAppearance
        savedNavBarCompactAppearance = navigationBar.compactAppearance
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = BearyColors.bg
        navigationBar.standardAppearance = appearance
        navigationBar.scrollEdgeAppearance = appearance
        navigationBar.compactAppearance = appearance
    }

    private func restoreNavigationBarAppearance() {
        guard let navigationBar = navigationController?.navigationBar else { return }
        guard let standard = savedNavBarStandardAppearance else { return }
        navigationBar.standardAppearance = standard
        navigationBar.scrollEdgeAppearance = savedNavBarScrollEdgeAppearance
        navigationBar.compactAppearance = savedNavBarCompactAppearance
        savedNavBarStandardAppearance = nil
        savedNavBarScrollEdgeAppearance = nil
        savedNavBarCompactAppearance = nil
    }

    /// 身份变化时立即撤下旧身份地图数据（R15 P1-3）：先清旧标记、列表
    /// 和选中项，地图外框保留，再用新身份重拉。旧标记不等新一轮拉取
    /// 成功走到 regroupAndGeocode() 才消失；拉取失败也不留旧身份数据——
    /// 本函数已先清空 allEntries／groups，fetchEntriesPage“已有数据时
    /// 网络失败不清空地图”的口径（:355–363）在此路径下无旧数据可保留，
    /// 失败即走空态失败页。切账号先取消旧身份在途的编码：重拉完成前
    /// 旧回调不得写回新身份的页面。
    private func clearMapDataForIdentityChange() {
        cancelGeocoding()
        mapView.removeAnnotations(mapView.annotations)
        allEntries = []
        groups = []
        unlocatedGroups = []
        transientFailedGroups = []
        selectedGroup = nil
        geocodeCache.removeAll()
        districtLocaleNamesCache.removeAll()
        groupDisplayNames.removeAll()
        selectedEntryDisplayLines.removeAll()
        didInitialGeocode = false
        didCenterOnUserLocation = false
        failureStateView.isHidden = true
        fetchFailedWithData = false
        isLoadingEntries = true
        updateMapFooter()
        statusLabel.text = ""
        tableView.reloadData()
        refreshListSheetSizing()
    }

    /// 取消当前轮地理编码并换代，返回新代次。重算与切账号入口共用。
    @discardableResult
    private func cancelGeocoding() -> Int {
        geocodeGeneration += 1
        activeGeocoder?.cancelGeocode()
        activeGeocoder = nil
        return geocodeGeneration
    }

    @objc private func didTapClose() {
        dismiss(animated: BearyMotion.animated(true))
    }

    /// push 路悬浮返回钮：pop 回上一页（仅 push 栈内有效，根页路不走这里）。
    @objc private func didTapPushedBack() {
        navigationController?.popViewController(animated: BearyMotion.animated(true))
    }

    /// 116 数据填入动效：状态文案变化时只淡入该 label 本身（alpha
    /// 0→1、0.26s，不动 transform／布局、不重建节点、不缩放弹一下）；
    /// 同值不赋值不重播；减动效或未进窗口时直设终值。失败视图由
    /// 隐藏变可见时只淡入视图本身。地图大头针为 MapKit 渲染元素，
    /// 不走本口径（见 PR 说明）。
    private func setStatusTextFaded(_ text: String) {
        BearyLabelFade.setText(text, on: statusLabel, duration: BearyMotion.normal)
    }

    // 失败页显隐走 BearyStateView 自身的 isHidden 淡入淡出（0.2s、减动效直显），
    // 不再另做 alpha 手动淡入；隐藏时同样走组件淡出（此前为立即隐藏）。
    private func showFailureState() {
        failureStateView.isHidden = false
        // 失败页须看得见：sheet 盖住地图中部时先收起它，取数成功后补弹。
        if presentedViewController === listSheetViewController {
            listSheetDismissedForFailure = true
            dismiss(animated: BearyMotion.animated(true))
        }
    }

    @objc private func didTapRetry() {
        failureStateView.isHidden = true
        fetchAllEntries()
    }

    /// sheet 内状态行重试：与列表底部脚部重试同款入口（从中断处续拉，
    /// 不动地图视角与列表偏移；无游标的首页面失败时从头重拉）。
    @objc private func statusRetryTapped() {
        loadMoreEntries()
    }

    /// 续拉入口（脚部重试与滑到底自动续拉共用，原状态行旁重试按钮
    /// 的三路逻辑一字不动）：只重拉数据，不动地图视角（不调
    /// setRegion/showAnnotations、不重置 didInitialGeocode）、不动列表偏移、
    /// 不清地理编码缓存与已选组，因此重试前后视角与列表位置自然保留。
    /// 分页中断并解（#784）：中断且续拉游标还在时从游标续拉，已收页
    /// 与去重集保留、成功后整批成表，不从头重拉、不丢已收页；无游标
    /// 时（首页面失败）仍从头重拉。
    /// 触顶续拉（审计新一轮 03）：触顶且游标还在时从第 10 页末尾游标续拉
    /// 新一批（page 从 1 重新计、最多再 10 页），已收页保留、
    /// 成功后整批成表；失败时走失败分支保留已加载内容（fetchInterrupted
    /// 优先于 fetchCapped，下次重试即从中断处续拉）。
    /// 续拉在途置 isLoadingMore，脚部亮三点；回包由 applySharedLoad 的
    /// defer 清旗并切脚部态。
    private func loadMoreEntries() {
        if fetchInterrupted, let before = fetchResumeBefore, let beforeId = fetchResumeBeforeId {
            // 中断续拉走共用入口的 resume（从游标续翻，合并已收页，不从头重拉）。
            isLoadingMore = true
            fetchFailedWithData = false
            updateMapFooter()
            fetchSilentRetried = false
            fetchLastResumePage = fetchResumePage
            fetchLoadEpoch = BearyAPI.shared.authEpoch
            fetchLoadViewerId = SessionManager.shared.currentUser?.id
            loadGeneration += 1
            let generation = loadGeneration
            BearySharedEntryLoader.shared.loadResuming(
                scope: entriesScope, resumeBefore: before, resumeBeforeId: beforeId,
                resumePage: fetchResumePage, existing: fetchCollected
            ) { [weak self] load in
                DispatchQueue.main.async {
                    guard let self = self, generation == self.loadGeneration else { return }
                    self.applySharedLoad(load)
                }
            }
        } else if fetchCapped, let before = fetchResumeBefore, let beforeId = fetchResumeBeforeId {
            // 触顶续拉走共用入口的 resume（从第 10 页末尾游标续拉新一批，
            // page 从 1 重新计、最多再 10 页；已收页保留，不从头重拉）。
            isLoadingMore = true
            fetchFailedWithData = false
            updateMapFooter()
            fetchSilentRetried = false
            fetchLastResumePage = 1
            fetchLoadEpoch = BearyAPI.shared.authEpoch
            fetchLoadViewerId = SessionManager.shared.currentUser?.id
            loadGeneration += 1
            let generation = loadGeneration
            BearySharedEntryLoader.shared.loadResuming(
                scope: entriesScope, resumeBefore: before, resumeBeforeId: beforeId,
                resumePage: 1, existing: fetchCollected
            ) { [weak self] load in
                DispatchQueue.main.async {
                    guard let self = self, generation == self.loadGeneration else { return }
                    self.applySharedLoad(load)
                }
            }
        } else {
            // 有数据时才留“加载中…”作刷新提示（旧列表即占位）；无数据时
            // fetchAllEntries 走骨架，状态行留空。
            if !allEntries.isEmpty { setStatusTextFaded(BearyRepeatedCopy.loading) }
            fetchAllEntries()
        }
    }

    // MARK: - 数据：全量取数走共用入口（上限 10 页防无界；不是轮询）
    // 分页与去重在加载器内；本页只持结果与续拉游标，重拉时 generation +1，
    // 旧回包一律丢弃。

    private var fetchCollected: [Entry] = []
    /// 分页中断续拉状态：上轮成功页的游标与页码；失败时原地重试
    /// 从该游标续拉，不从头重拉、不动已展示的列表与视角。
    private var fetchResumeBefore: Int?
    private var fetchResumeBeforeId: String?
    private var fetchResumePage: Int = 1
    private var fetchInterrupted: Bool = false
    /// 是否触及分页上限（审计新一轮 03；C3 统一口径）：
    /// 本批 10 页已满、末页仍满页，后面可能还有——状态行须明示部分数据，
    /// 不能把截断后的 500 篇当总数报；为 true 时滑到底自动续拉（脚部亮三点）。
    private var fetchCapped: Bool = false
    /// 续拉在途：滑到底自动续拉／脚部重试触发的 loadResuming 正在跑；脚部亮三点。
    private var isLoadingMore = false
    /// 有内容时取数失败（首页面失败保旧表、或中断部分回包）：脚部亮 failed＋重试，
    /// 自动续拉暂停；无数据失败仍走居中失败页，不亮脚部。
    private var fetchFailedWithData = false
    /// 脚部签名：态＋宽，不变不重建 tableFooterView（时间线 updateFooter 同款）。
    private var lastMapFooterSignature: String?

    /// 失败静默自动重试一次（2026-11-22 Li 定，盲盒 poolSilentRetried 同款）：
    /// 每批首次取数失败先静默重拉同一页，再失败才落失败态；每批（全量／
    /// 中断续拉／触顶续拉）各一次。取消（会话已变，退出／切号／401 结算的
    /// nil 回包）不重试；离线在页内无法区分——加载器收到页失败即丢弃错误
    /// （BearyEntrySync.fetchNetworkPage 的 case .failure），页内只见
    /// nil／部分结果，离线与 5xx 到页内无差别，故不单独设门，只凭“一次”封顶
    /// （API 层 GET 网络错已先重试过一次，见 BearyAPI.request）。
    private var fetchSilentRetried = false

    /// 静默重试的重发锚点：本次请求实际用的 resumePage（中断续拉即
    /// fetchResumePage，触顶续拉为 1；全量取数无意义）。中途失败时改用刚落袋
    /// 的 fetchResumePage（失败页页码），见 trySilentRetry。
    private var fetchLastResumePage: Int = 1

    /// 本次取数发起时的会话快照：重试前重比，任一变了说明首发与重试之间
    /// 已退出／切号／401——加载器会把旧回包按失败结算（nil），属取消，不重发。
    private var fetchLoadEpoch: Int = 0
    private var fetchLoadViewerId: Int?

    /// 开发者模式变化：强制态切换直接置态渲染；清除后走一次正常重拉。
    @objc private func handleDevModeChanged(_ note: Notification) {
        let kind = (note.userInfo?["kind"] as? String) ?? ""
        guard kind == "forcedMap" else { return }
        applyDevForcedMap()
    }

    /// 开发者模式地图强制态（仅内存）：error 亮失败页、empty 走空回包路、
    /// loading 只显“加载中…”；不发请求。
    private func applyDevForcedMap() {
        switch BearyDevPreviewState.forcedMap {
        case .none:
            fetchAllEntries()
        case .error:
            showFailureState()
        case .empty:
            allEntries = []
            regroupAndGeocode()
        case .loading:
            setStatusTextFaded(BearyRepeatedCopy.loading)
        }
    }

    /// 无数据时的取数起步：列表改出骨架行、状态行留空；有数据时只后台刷新，
    /// 列表与状态行都不动（旧内容即占位）。
    private func beginLoadingIfEmpty() {
        guard allEntries.isEmpty else { return }
        isLoadingEntries = true
        statusLabel.text = ""
        tableView.reloadData()
        refreshListSheetSizing()
    }

    private func fetchAllEntries(resetSilentRetry: Bool = true) {
        // 开发者模式强制态（仅内存）：不发请求，按强制态渲染。
        if BearyDevPreviewState.forcedMap != .none {
            applyDevForcedMap()
            return
        }
        // 新一批取数开始：静默重试额度归零（静默重发本身调本方法时传 false，
        // 不把刚用掉的额度清回去）；同时快照会话供重试前重比。
        if resetSilentRetry { fetchSilentRetried = false }
        fetchLoadEpoch = BearyAPI.shared.authEpoch
        fetchLoadViewerId = SessionManager.shared.currentUser?.id
        // 扫荡 130：新一轮取数开始即记下当前视野——整批解析完成时只有
        // 用户没动过地图才整体调整（见 applyGeocodedGroups）。
        if !didInitialGeocode {
            regionBeforeFirstGeocode = mapView.region
        }
        beginLoadingIfEmpty()
        fetchCapped = false
        isLoadingMore = false
        fetchFailedWithData = false
        if allEntries.isEmpty { updateMapFooter() }
        // C3：全量取数走共用入口（内存 → 完整存档 → 网络，在途共用）；
        // 本页只消费结果（成表/部分成表/失败态），分页与截断口径归加载器。
        // 起步（代次＋游标复位＋共用加载＋代次守卫分发）
        // BearySharedEntryLoader.startFreshLoad。
        BearySharedEntryLoader.startFreshLoad(
            scope: entriesScope,
            generation: &loadGeneration,
            collected: &fetchCollected,
            resumeBefore: &fetchResumeBefore,
            resumeBeforeId: &fetchResumeBeforeId,
            resumePage: &fetchResumePage,
            interrupted: &fetchInterrupted,
            isCurrentGeneration: { [weak self] generation in self?.loadGeneration == generation },
            apply: { [weak self] load in self?.applySharedLoad(load) }
        )
    }

    /// 共用取数回包应用（与旧 fetchEntriesPage 的终态分支一一对应）：
    /// 完整 → 整批成表；部分 → 按有无旧数据成表或保旧表 + 续拉游标；
    /// nil（首页面失败）→ 无数据走失败页、有数据保旧表。
    private func applySharedLoad(_ load: BearySharedEntryLoader.SharedEntryLoad?) {
        // 续拉收尾（全部退出分支共用）：清在途旗、按最新取数态切脚部。
        defer {
            isLoadingMore = false
            updateMapFooter()
        }
        isLoadingEntries = false
        endCustomPullRefresh()
        guard let load = load else {
            // 失败静默自动重试一次：首败重拉同一批（游标／页码不动），
            // 再败才落失败态；已重试过或会话已变时不重试。
            if trySilentRetry(isPartial: false) { return }
            if allEntries.isEmpty {
                showFailureState()
                setStatusTextFaded("日记加载失败")
                // 骨架已清旗，列表须重刷清掉骨架行（失败页在上层，
                // 骨架行不可继续留在它后面）。
                tableView.reloadData()
                refreshListSheetSizing()
            } else {
                fetchInterrupted = fetchResumeBefore != nil
                fetchFailedWithData = true
                setStatusTextFaded(NSLocalizedString("map.network_seems_slow_showing_loaded", comment: ""))
            }
            return
        }
        fetchCollected = load.entries
        fetchResumeBefore = load.resumeBefore
        fetchResumeBeforeId = load.resumeBeforeId
        fetchResumePage = load.resumePage
        if load.isPartial {
            // 中途失败同样先静默重拉失败页一次（已收页保留、游标即失败页），
            // 再败才按既有口径成表／保旧表＋留重试入口。
            if trySilentRetry(isPartial: true) { return }
            fetchInterrupted = true
            if allEntries.isEmpty {
                // 无旧数据、中途断了：部分页成表，不丢已收页；展示集是部分
                // 结果、不是截断的 500 篇，清截断标记。暂存结果里若一个
                // 可展示的地点组都没有，则仍走可重试的失败页。
                fetchCapped = false
                failureStateView.isHidden = true
                allEntries = fetchCollected
                regroupAndGeocode()
                if groups.isEmpty {
                    showFailureState()
                    setStatusTextFaded("日记加载失败")
                } else {
                    fetchFailedWithData = true
                    setStatusTextFaded(NSLocalizedString("map.status.partial", comment: ""))
                }
            } else {
                // 已有数据时网络失败不清空地图：保留已加载聚合，状态行明示；
                // 失败态亮脚部重试，列表与视角位置不动。
                fetchFailedWithData = true
                setStatusTextFaded(NSLocalizedString("map.network_seems_slow_showing_loaded", comment: ""))
            }
            return
        }
        failureStateView.isHidden = true
        fetchInterrupted = false
        fetchFailedWithData = false
        fetchCapped = load.isCapped
        // 触顶时不留行旁入口（审计新一轮 03 的入口已由脚部取代）：有续拉游标
        // 时滑到底自动续拉，无游标（末页满页却无 createdAt/id）则到头。
        allEntries = fetchCollected
        regroupAndGeocode()
        // 失败页收起过 sheet：取数成功后补弹回来（用户没手动收过时才有此旗）。
        if listSheetDismissedForFailure {
            listSheetDismissedForFailure = false
            presentListSheet()
        }
    }

    /// 列表底部脚部（广场／时间线同款 BearyLoadMoreFooterView，不另写一套）：
    /// 续拉在途亮 3 个跳动点；有内容取数失败亮 failed＋重试（点按走
    /// loadMoreEntries）；完整取完且有内容亮“没有更多了”；首屏骨架期、
    /// 触顶待拉（滑到底才拉，拉起才亮点）、无数据时不挂脚部。
    private func updateMapFooter() {
        // sheet 内状态行重试钮与脚部失败态同步显隐：有内容取数失败时才亮。
        statusRetryButton.isHidden = !fetchFailedWithData
        let state: BearyLoadMoreFooterView.State = {
            if isLoadingEntries, groups.isEmpty { return .hidden }
            if isLoadingMore { return .loading }
            if fetchFailedWithData { return .failed }
            if fetchCapped { return .hidden }
            if !allEntries.isEmpty { return .end }
            return .hidden
        }()
        loadMoreFooterView.setState(state)
        loadMoreFooterView.onRetry = { [weak self] in self?.loadMoreEntries() }
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : view.bounds.width
        let signature = "\(state)-\(Int(width))"
        if signature == lastMapFooterSignature, tableView.tableFooterView != nil { return }
        lastMapFooterSignature = signature
        guard state != .hidden else {
            tableView.tableFooterView = nil
            return
        }
        loadMoreFooterView.frame = CGRect(x: 0, y: 0, width: width, height: BearyLoadMoreFooterView.height)
        tableView.tableFooterView = loadMoreFooterView
    }

    /// 失败静默自动重试一次（2026-11-22 Li 定，盲盒 poolSilentRetried 同款）：
    /// 每批首次取数失败（nil 整批失败／isPartial 中途失败）先静默重拉同一页，
    /// 再失败才落失败态，点按重试入口保留。返回 true 表示已重发、调用方
    /// 不再应用本次回包。
    /// 重发口径：有游标时从当前游标续拉失败页——中途失败用刚落袋的
    /// fetchResumePage（失败页页码），首页面失败用本次请求的
    /// fetchLastResumePage；已收页（fetchCollected）原样带上，不丢已收页、
    /// 不改游标、不改三路续拉逻辑；无游标时重新全量（静默重发不重置额度）。
    /// 不重试：已重试过一次；会话已变（退出／切号／401 结算的 nil，发起时
    /// 的代次／账号与现值对不上）。被取消的旧回包已由代次门控丢弃，不会走到这里。
    /// 离线：加载器丢弃页错误，页内无法区分离线与 5xx，不单独设门；
    /// API 层 GET 网络错已先重试过一次，重试总次数仍封顶在一次。
    private func trySilentRetry(isPartial: Bool) -> Bool {
        guard !fetchSilentRetried else { return false }
        guard fetchLoadEpoch == BearyAPI.shared.authEpoch,
              fetchLoadViewerId == SessionManager.shared.currentUser?.id else { return false }
        fetchSilentRetried = true
        if let before = fetchResumeBefore, let beforeId = fetchResumeBeforeId {
            loadGeneration += 1
            let generation = loadGeneration
            BearySharedEntryLoader.shared.loadResuming(
                scope: entriesScope, resumeBefore: before, resumeBeforeId: beforeId,
                resumePage: isPartial ? fetchResumePage : fetchLastResumePage,
                existing: fetchCollected
            ) { [weak self] load in
                DispatchQueue.main.async {
                    guard let self = self, generation == self.loadGeneration else { return }
                    self.applySharedLoad(load)
                }
            }
        } else {
            fetchAllEntries(resetSilentRetry: false)
        }
        // 重发在途时无内容仍亮骨架，不露假空态（有内容时旧列表即占位）。
        if groups.isEmpty { isLoadingEntries = true }
        return true
    }

    /// C4 详情往返只传变化：编辑/可见性变化按 id 原地更新，不重拉网络。
    /// 只改标题/正文等非地点字段 → 只换模型里的条目、刷表（地点组键与
    /// 计数不动，地图视角与选中组接着用）；地点变了 → 本地重算地点组
    /// （不发网络，地理编码缓存复用、已缩过放的视角不抢）。只读返回不调本方法。
    func applyEditedEntry(_ entry: Entry) {
        guard let entryId = entry.id,
              let index = allEntries.firstIndex(where: { $0.id == entryId }) else { return }
        let old = allEntries[index]
        applyEditedFields(to: &allEntries[index], from: entry)
        let updated = allEntries[index]
        // 审计 #30：位置行缓存以日记 id 为键，编辑后旧行文即失效——
        // 无论地点变没变都先清掉，否则列表行优先用缓存旧值、解析守卫
        // 又拦住新解析，旧行文被锁死到切组／切账号才清。
        selectedEntryDisplayLines.removeValue(forKey: entryId)
        let locationChanged = DiaryLocation(entry: old) != DiaryLocation(entry: updated)
        guard locationChanged else {
            patchEntryInGroups(entryId: entryId, updated: updated)
            tableView.reloadData()
            refreshListSheetSizing()
            return
        }
        regroupAndGeocode()
    }

    /// 乐观删除回滚位点（本批 ①）：remove 时记下的原位；失败时
    /// restoreDeletedEntry 按位插回（index 为 nil 表示当时不在本页）。
    struct MapDeleteRemoval {
        let index: Int?
    }

    /// C4 删除按 id 退场：本地摘篇、重算地点组，不重拉网络。
    /// 乐观删除（本批 ①）：返回摘行前的原位供失败回滚；调用方忽略返回值时行为不变。
    @discardableResult
    func removeDeletedEntry(entryId: String) -> MapDeleteRemoval {
        guard let index = allEntries.firstIndex(where: { $0.id == entryId }) else { return MapDeleteRemoval(index: nil) }
        allEntries.removeAll { $0.id == entryId }
        regroupAndGeocode()
        return MapDeleteRemoval(index: index)
    }

    /// 乐观删除失败回滚（本批 ①）：按原位插回（已在时不动，防重复恢复），再重算地点组。
    func restoreDeletedEntry(_ entry: Entry, removal: MapDeleteRemoval) {
        guard let entryId = entry.id, let index = removal.index,
              !allEntries.contains(where: { $0.id == entryId }) else { return }
        allEntries.insert(entry, at: min(index, allEntries.count))
        regroupAndGeocode()
    }

    /// 编辑回传字段拷贝（广场 applyEditedFields 同款 + 标题/地点/可见性档）：
    /// 标题与地点是地图列表的显示字段，必须跟上；其余未列字段沿用旧值，
    /// 不拿详情侧可能滞后的副本覆盖。
    private func applyEditedFields(to target: inout Entry, from updated: Entry) {
        target.title = updated.title
        target.content = updated.content
        target.images = updated.images
        target.weather = updated.weather
        target.locationName = updated.locationName
        target.locationDistrict = updated.locationDistrict
        target.locationLatitude = updated.locationLatitude
        target.locationLongitude = updated.locationLongitude
        target.quoteId = updated.quoteId
        target.quote = updated.quote
        if let v = updated.publishedAt { target.publishedAt = v }
        if let v = updated.editDeadline { target.editDeadline = v }
        if let v = updated.isPublic { target.isPublic = v }
        if let v = updated.visibility { target.visibility = v }
    }

    /// 轻量分支：地点组键与计数不动时，只把更新后的条目换进各组快照
    /// （地点组/未定位组/暂时失败组/已选组皆为值拷贝，须逐组换）。
    private func patchEntryInGroups(entryId: String, updated: Entry) {
        func patched(_ list: [BearyLocationMapGroup]) -> [BearyLocationMapGroup] {
            list.map { group in
                guard group.entries.contains(where: { $0.id == entryId }) else { return group }
                let entries = group.entries.map { $0.id == entryId ? updated : $0 }
                return BearyLocationMapGroup(id: group.id, key: group.key, entries: entries, isDistrictOnly: group.isDistrictOnly)
            }
        }
        groups = patched(groups)
        unlocatedGroups = patched(unlocatedGroups)
        transientFailedGroups = patched(transientFailedGroups)
        if let selected = selectedGroup {
            selectedGroup = patched([selected]).first
        }
    }

    /// 拉取 scope（清单第 7 项，Li 拍板）：走 timeline scope（服务端按
    /// session.id 过滤，私密 + 公开 + 投递中全含）；
    /// 2026-12-06 本地优先收窄：他人地图已删，author scope 不再用。
    /// timeline 与 author 同为 created_at DESC
    /// 游标，分页（before=createdAt + before_id=id）一字不动；切账号后
    /// fetchAllEntries 自动按新账号重拉。
    private var entriesScope: BearyAPI.Scope {
        return .timeline
    }

    // MARK: - 聚合 + 现场地理编码（串行编未缓存的组键，不按篇编）
    // 审计 24：不等整批编完才成图——先按缓存即时成图、列表即时刷新，
    // 未缓存的组逐个编出即逐批补标记，编不出即逐个进“未能在地图上定位”。
    // 聚合规则、标记数据、编码查询词一律不动；只改成图时机与代次门控。

    /// 地图空态显隐（审查 G16）：只在组为空且不在加载中时亮；标题按“有没有日记”分两句；
    /// CTA 始终出现（只剩本人地图），点后走 onCompose 开编辑器。
    /// 亮空态时状态行文案由空态标题承接，statusLabel 清空，不与空态标题重复。
    private func updateMapEmptyState() {
        guard groups.isEmpty, !isLoadingEntries else {
            tableView.backgroundView = nil
            if groups.isEmpty { statusLabel.text = "" }
            return
        }
        statusLabel.text = ""
        let title = NSLocalizedString(allEntries.isEmpty ? "map.empty.no_entries.title" : "map.empty.no_located.title", comment: "")
        let emptyView = mapEmptyBackgroundView
        mapEmptyStateView?.configure(title: title, actionTitle: NSLocalizedString("map.empty.action", comment: ""), onAction: { [weak self] in self?.onCompose?() })
        tableView.backgroundView = emptyView
    }

    private func regroupAndGeocode() {
        // 扫荡 130：无在途快照时记下当前视野（取数驱动的重算已在
        // fetchAllEntries 记过，不覆盖——取数中途用户拖动才受保护）。
        if !didInitialGeocode, regionBeforeFirstGeocode == nil {
            regionBeforeFirstGeocode = mapView.region
        }
        // 重新加载先换代并取消上一轮在途编码：旧回调不得写回新一轮。
        let generation = cancelGeocoding()
        groups = BearyLocationMap.groups(entries: allEntries, viewerIsAuthor: true)
        // 已选组一律重绑到重算后的新分组对象：组 ID 还在时旧快照的篇目已过期
        // （删篇/翻私密后列表仍是旧篇、大头针已是新分组，两版本对不上）；
        // 组 ID 没了才回落到未选态，不留指向旧组的列表。
        // 按 id 不按 key 重绑：同名不同区的两组 key 相同，凭 key 会绑错组。
        if let selected = selectedGroup {
            selectedGroup = groups.first(where: { $0.id == selected.id })
        }
        if groups.isEmpty {
            // 骨架态不写空态文案（取数中“还没有日记”是假空态），状态行留空；
            // 取数完成仍为空时亮统一空态，状态行文案由空态标题承接。
            updateMapEmptyState()
            // 只撤地点组标记。
            for annotation in locatedAnnotations.values {
                mapView.removeAnnotation(annotation)
            }
            locatedAnnotations.removeAll()
            unlocatedGroups = []
            transientFailedGroups = []
            // 审计第三轮 #6：变空时重置初始定位状态——下次由空恢复到非空时
            // addLocatedAnnotations 再自动定位一次；非空刷新不碰它，视角不动。
            didInitialGeocode = false
            tableView.reloadData()
            restoreMapReturnContextIfNeeded()
            refreshListSheetSizing()
            // 无组时地图没有可围的图钉：默认视野居中到用户当前城市
            // （只在用户没动过地图时做一次，见 centerOnUserLocationIfNeeded）。
            centerOnUserLocationIfNeeded(referenceRegion: regionBeforeFirstGeocode)
            return
        }
        tableView.backgroundView = nil
        var status = "共 \(allEntries.filter { !DiaryLocation(entry: $0).isEmpty }.count) 篇带位置日记 · \(groups.count) 个地点"
        if fetchCapped {
            // 触顶明示（审计新一轮 03）：“篇数较多，仅展示最近拉取的
            // 500 篇”——续拉后总数会变，故用实际已加载数，不写死 500。
            status += " · " + String(format: NSLocalizedString("entries.recent_capped_count", comment: ""), allEntries.count)
        }
        statusLabel.text = status
        // 先展示已有列表与已命中的坐标缓存：按组 ID 增量 diff（只摘新分组
        // 里已没有的组，留下的标记对象常驻、标题/篇数就地刷），列表即时刷新，
        // 缓存组一次成图；未缓存的组随后串行编码、逐批补标记。
        unlocatedGroups = []
        transientFailedGroups = []
        removeLocatedAnnotations(notIn: Set(groups.map { $0.id }))
        for group in groups {
            if let annotation = locatedAnnotations[group.id] {
                annotation.title = group.key
                annotation.subtitle = "\(group.count) 篇"
                refreshGlyph(for: annotation, count: group.count)
            }
        }
        var cachedLocated: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)] = []
        var pendingGroups: [BearyLocationMapGroup] = []
        for group in groups {
            if let stored = storedCoordinate(for: group) {
                // 审计第三轮 #29：实际坐标优先——组内存量坐标有则直接落钉；
                // 文字编码缓存按组 ID（名 + 区）记，地点名和区不变时 ID 不变，
                // 编辑新增实际经纬度后重算若先命中旧文字坐标，新坐标永远读不到。
                // 不进 geocodeCache——编辑改了坐标后重算须读新值，缓存会留旧钉。
                cachedLocated.append((group, stored))
            } else if let cached = geocodeCache[geocodeCacheKey(for: group)] {
                // 无存量坐标的组才复用文字编码缓存；其余无坐标的旧日记走文本编码链。
                cachedLocated.append((group, cached))
            } else {
                pendingGroups.append(group)
            }
        }
        addLocatedAnnotations(cachedLocated)
        tableView.reloadData()
        restoreMapReturnContextIfNeeded()
        refreshListSheetSizing()
        geocodePendingGroups(pending: pendingGroups, index: 0, located: cachedLocated, unlocated: [], generation: generation)
    }

    /// 切账号后旧身份的返回记忆作废，不带到新身份。
    private func clearMapReturnContext() {
        returnGroupId = nil
        returnTableOffset = nil
        returnGroupEntryIds = nil
        pendingMapReturnRestore = false
        // 旧恢复的异步补设（若有在途）随代次作废。
        returnRestoreGeneration += 1
    }

    /// r17-m3：从详情只读返回后的恢复——选中组（regroup 已按 id 重绑）
    /// 与列表位置按记忆恢复；组内篇变了／组没了才给该地点列表一次
    /// 0.18 秒淡变（其余组与地图不动、不重播）。
    private func restoreMapReturnContextIfNeeded() {
        guard pendingMapReturnRestore else { return }
        pendingMapReturnRestore = false
        guard let offset = returnTableOffset else { return }
        // 列表位置：先恢复（reloadData 后内容高已定，下一帧再校一次）。
        // 下一帧补设前先对代次：用户已选新组／开始拖动、或进了新一次
        // 详情，代次已变，过期补设直接丢弃，不覆盖新的位置。
        let generation = returnRestoreGeneration
        let restoreOffset = { [weak self] in
            guard let self = self else { return }
            self.tableView.setContentOffset(offset, animated: false)
        }
        restoreOffset()
        DispatchQueue.main.async { [weak self] in
            guard let self = self, generation == self.returnRestoreGeneration else { return }
            restoreOffset()
        }
        guard let groupId = returnGroupId else { return }
        if let group = groups.first(where: { $0.id == groupId }) {
            selectedGroup = group
            let currentIds = group.entries.compactMap { $0.id }
            if currentIds != returnGroupEntryIds {
                fadeMainSectionCellsOnce()
            }
        } else {
            // 记住的地点组没了：选中态已回落，列表淡变一次提示变化。
            fadeMainSectionCellsOnce()
        }
    }

    /// 只给主 section 可见行一次 0.18 秒淡变；减动效或未进窗口时不动。
    private func fadeMainSectionCellsOnce() {
        guard BearyMotion.animated(true), tableView.window != nil else { return }
        guard let mainSection = diaryMapSections.firstIndex(of: .main) else { return }
        let cells = tableView.visibleCells.filter { cell in
            guard let indexPath = tableView.indexPath(for: cell) else { return false }
            return indexPath.section == mainSection
        }
        guard !cells.isEmpty else { return }
        for cell in cells { cell.contentView.alpha = 0 }
        UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            for cell in cells { cell.contentView.alpha = 1 }
        })
    }

    /// 串行编码未缓存的组：每组编出即补一个标记、编不出即进未定位列表，
    /// 不等整批编完；代次不对（重算/切账号/退出）时整条旧链直接停掉。
    private func geocodePendingGroups(pending: [BearyLocationMapGroup], index: Int, located: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)], unlocated: [BearyLocationMapGroup], generation: Int) {
        guard generation == geocodeGeneration, index < pending.count else {
            if generation == geocodeGeneration {
                applyGeocodedGroups(located: located, unlocated: unlocated)
            }
            return
        }
        let group = pending[index]
        // 2026-11-14 切语言定位修：先把本组期望区级编成当语言行政名集合，
        // 再跑候选链——回包字段（当语言）与存量区级（旧语言）直接比对不上，
        // 须以当语言的同区行政名作补充期望集，否则切语言后全部候选都被拒。
        // 无期望区级（组内无区级记录）时不解析，沿旧口径不校验。
        guard let expected = expectedDistrict(for: group) else {
            geocodeGroupCandidates(
                group: group, pending: pending, pendingIndex: index,
                candidates: geocodeCandidates(for: group), candidateIndex: 0,
                located: located, unlocated: unlocated, districtLocaleNames: [], generation: generation)
            return
        }
        if let cached = districtLocaleNamesCache[expected] {
            geocodeGroupCandidates(
                group: group, pending: pending, pendingIndex: index,
                candidates: geocodeCandidates(for: group), candidateIndex: 0,
                located: located, unlocated: unlocated, districtLocaleNames: cached, generation: generation)
            return
        }
        resolveDistrictLocaleNames(district: expected, generation: generation) { [weak self] names in
            guard let self = self, generation == self.geocodeGeneration else { return }
            self.geocodeGroupCandidates(
                group: group, pending: pending, pendingIndex: index,
                candidates: self.geocodeCandidates(for: group), candidateIndex: 0,
                located: located, unlocated: unlocated, districtLocaleNames: names, generation: generation)
        }
    }

    /// 把存量区级文本编成当语言行政名集合（2026-11-14 切语言定位修）：
    /// 只编一次区级本身、取首个回包的行政字段（名／子区／区县／市），不含省级
    /// ——省级太宽（同省异市的回包也会含同一省名），会放过同名异地的误落钉；
    /// 区级本身的当语言名已足以让同区候选通过校验。编不到／无回包时给空集，
    /// 校验退回只比存量文本（= 修前行为），不因此丢组。本页内存缓存，同区
    /// 多组只编一次。解析器不进 activeGeocoder（与地点组链分开、互不取消），
    /// 旧回调凭代次丢弃——见本回调与调用点的 generation 检查。
    private func resolveDistrictLocaleNames(district: String, generation: Int, completion: @escaping (Set<String>) -> Void) {
        if let cached = districtLocaleNamesCache[district] {
            completion(cached)
            return
        }
        let geocoder = CLGeocoder()
        geocoder.geocodeAddressString(district) { [weak self] placemarks, _ in
            DispatchQueue.main.async {
                guard let self = self, generation == self.geocodeGeneration else { return }
                var names = Set<String>()
                if let placemark = placemarks?.first {
                    for field in [placemark.name, placemark.subLocality, placemark.subAdministrativeArea, placemark.locality] {
                        if let value = field?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                            names.insert(value)
                        }
                    }
                }
                self.districtLocaleNamesCache[district] = names
                completion(names)
            }
        }
    }

    /// 地理编码缓存键：组 ID 本身。作者组 ID 已含区级
    /// （名 + 区；只有地点名的组 ID 只有名），同名换区是不同 ID，
    /// 各自编各自的坐标、旧坐标不再被复用；他人组 ID 本身就是区级。
    private func geocodeCacheKey(for group: BearyLocationMapGroup) -> String {
        return group.id
    }

    /// 组内存量坐标（2026-11-14 存经纬度）：组内首篇带有效经纬度的即取用；
    /// 同名同区的多篇坐标可能略有出入，文本级聚合点取首篇即可。无坐标返回 nil，
    /// 调用方走文本编码链。
    private func storedCoordinate(for group: BearyLocationMapGroup) -> CLLocationCoordinate2D? {
        for entry in group.entries {
            let location = DiaryLocation(entry: entry)
            guard location.hasCoordinates, let lat = location.latitude, let lng = location.longitude else { continue }
            return CLLocationCoordinate2D(latitude: lat, longitude: lng)
        }
        return nil
    }

    /// 编码查询词（只活本页内存）：作者组 = 区级+名 → 裸名 → 区级。
    /// 分组已按区级拆开（见 BearyLocationMap.groups），组内区级至多一个，
    /// districts.first 即本组唯一区级——同名换区后每组用自己的区拼查询词，
    /// 不再只有首个区级能拼、其余区被丢掉。
    private func geocodeCandidates(for group: BearyLocationMapGroup) -> [String] {
        var seen = Set<String>()
        var districts: [String] = []
        for entry in group.entries {
            let d = (entry.locationDistrict ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !d.isEmpty, seen.insert(d).inserted { districts.append(d) }
        }
        guard let district = districts.first, district != group.key else { return [group.key] }
        if group.key.hasPrefix(district) { return [group.key, district] }
        return ["\(district)\(group.key)", group.key, district]
    }

    /// 校验用期望区级（审计四轮第 4 项）：作者组 = 组内唯一的区级
    /// （与 geocodeCandidates 同口径）。
    /// 组内完全没有区级记录时返回 nil，调用方沿旧口径不校验。
    private func expectedDistrict(for group: BearyLocationMapGroup) -> String? {
        var seen = Set<String>()
        for entry in group.entries {
            let d = (entry.locationDistrict ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !d.isEmpty, seen.insert(d).inserted { return d }
        }
        return nil
    }

    /// 回包 placemark 的行政区划是否与日记记录的区级一致（审计四轮第 4 项）：
    /// 去空白后精确比对回包的行政字段（名／区／市／省）中任一是否等于期望区级。
    /// 期望区级为空时不校验（组内无区级记录）；回包没有任何行政字段等于期望区级
    /// 时算不一致——不凭无校验的回包落钉。精确比对而不用包含匹配，避免“东区”
    /// 误中“浦东新区”这类子串撞名；写入时区级本就取自同一派生口径
    /// （BearyLocationDisplay.district(from:)），同区回包的字段应当能对上。
    /// additionalNames（2026-11-14 切语言定位修）：期望区级按当前语言编出的
    /// 当语言行政名集合——存量区级是旧语言写的，回包字段是当前语言的，两边
    /// 直接比对不上；当语言的同区行政名也算一致。仍是精确相等，不放宽。
    private func placemarkMatchesDistrict(_ placemark: CLPlacemark, expectedDistrict: String?, additionalNames: Set<String> = []) -> Bool {
        guard let expected = expectedDistrict?.trimmingCharacters(in: .whitespacesAndNewlines), !expected.isEmpty else { return true }
        let fields = [placemark.name, placemark.subLocality, placemark.subAdministrativeArea, placemark.locality, placemark.administrativeArea]
        for field in fields {
            guard let value = field?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { continue }
            if value == expected || additionalNames.contains(value) { return true }
        }
        return false
    }

    /// 同一批回包里第一个区级一致且带坐标的候选（审计四轮第 4 项）：
    /// 按回包顺序逐个校验，不一致的跳过；全部不一致时返回 nil，调用方
    /// 改试下一级兜底，候选穷尽后不落钉、不凭空编坐标。
    private func firstMatchingCoordinate(for group: BearyLocationMapGroup, in placemarks: [CLPlacemark]?, districtLocaleNames: Set<String> = []) -> CLLocationCoordinate2D? {
        guard let placemarks else { return nil }
        let expected = expectedDistrict(for: group)
        for placemark in placemarks {
            guard let coordinate = placemark.location?.coordinate else { continue }
            guard placemarkMatchesDistrict(placemark, expectedDistrict: expected, additionalNames: districtLocaleNames) else { continue }
            return coordinate
        }
        return nil
    }

    /// 暂时失败判定：只认网络类错误（CLGeocoder 的 .network，底层
    /// URLError 的断网／超时／连接丢失）。无匹配（geocodeFoundNoResult、
    /// 空结果无错误）不是暂时失败，继续试下一候选；被取消的请求
    /// 已由代次门控丢弃，不会走到这里。
    private func isTransientGeocodeError(_ error: Error?) -> Bool {
        guard let error = error else { return false }
        if let clError = error as? CLError {
            return clError.code == .network
        }
        if let urlError = error as? URLError {
            return urlError.code == .notConnectedToInternet
                || urlError.code == .timedOut
                || urlError.code == .networkConnectionLost
        }
        return false
    }

    /// 逐级兜底编码：某一级编出区级一致的坐标即进 located，全部编不出
    /// 才进 unlocated。同一批回包按顺序逐个校验行政区划（审计四轮第 4 项），
    /// 不一致的跳过、不直接取 first；本级全不一致才试下一级兜底。
    /// 代次门控：重算/切账号/退出后代次已变，旧回调（含被取消请求的回调）
    /// 到达时直接丢弃，不写缓存、不补标记、不续跑下一组。
    /// 查询词口径不动（见 geocodeCandidates）：作者组 = 区级+名 → 裸名 → 区级；
    /// 他人组键本身就是区级，只编一格。
    /// districtLocaleNames（2026-11-14 切语言定位修）：调用方事先把期望区级
    /// 编成的当语言行政名集合，校验时与存量区级并列接受，见 placemarkMatchesDistrict。
    private func geocodeGroupCandidates(
        group: BearyLocationMapGroup, pending: [BearyLocationMapGroup], pendingIndex: Int,
        candidates: [String], candidateIndex: Int,
        located: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)],
        unlocated: [BearyLocationMapGroup],
        districtLocaleNames: Set<String>,
        generation: Int
    ) {
        guard generation == geocodeGeneration else { return }
        guard candidateIndex < candidates.count else {
            var nextUnlocated = unlocated
            nextUnlocated.append(group)
            // 编不出也即时进“未能在地图上定位”，不等整批编完。
            unlocatedGroups = nextUnlocated
            tableView.reloadData()
            refreshListSheetSizing()
            geocodePendingGroups(pending: pending, index: pendingIndex + 1, located: located, unlocated: nextUnlocated, generation: generation)
            return
        }
        let geocoder = CLGeocoder()
        activeGeocoder = geocoder
        geocoder.geocodeAddressString(candidates[candidateIndex]) { [weak self] placemarks, error in
            DispatchQueue.main.async {
                guard let self = self, generation == self.geocodeGeneration else { return }
                if self.activeGeocoder === geocoder { self.activeGeocoder = nil }
                if self.isTransientGeocodeError(error) {
                    // 暂时失败（网络问题）：不再试下一候选（同网络下同样失败），
                    // 也不进“未能在地图上定位”；单独成组、点按可重试。
                    // 只有全部候选都无匹配时，才在候选穷尽分支进未定位列表。
                    self.transientFailedGroups.append(group)
                    self.tableView.reloadData()
                    self.refreshListSheetSizing()
                    self.geocodePendingGroups(pending: pending, index: pendingIndex + 1, located: located, unlocated: unlocated, generation: generation)
                    return
                }
                if let coordinate = self.firstMatchingCoordinate(for: group, in: placemarks, districtLocaleNames: districtLocaleNames) {
                    self.geocodeCache[self.geocodeCacheKey(for: group)] = coordinate
                    var nextLocated = located
                    nextLocated.append((group, coordinate))
                    // 编出即逐批补标记，不等整批编完。
                    self.addLocatedAnnotations([(group, coordinate)])
                    self.unlocatedGroups = unlocated
                    self.tableView.reloadData()
                    self.refreshListSheetSizing()
                    self.geocodePendingGroups(pending: pending, index: pendingIndex + 1, located: nextLocated, unlocated: unlocated, generation: generation)
                } else {
                    self.geocodeGroupCandidates(
                        group: group, pending: pending, pendingIndex: pendingIndex,
                        candidates: candidates, candidateIndex: candidateIndex + 1,
                        located: located, unlocated: unlocated, districtLocaleNames: districtLocaleNames, generation: generation)
                }
            }
        }
    }

    /// 补一批标记（缓存批或单组编出）：按组 ID 增量更新（P2-9）——
    /// 已在地图上的组只就地更新坐标/标题/篇数，标记对象不重建，
    /// 选中态与气泡因此保持；新组才新建标记。
    /// 只补标记、不调视角：首次视野由 applyGeocodedGroups 在整批初始
    /// 解析完成时对全部已定位标记整体调整一次（审计四轮第 3 项），
    /// 此后不再抢用户正在看的区域。
    /// 大头针带组 ID（P1-6）：title 是展示名，同名不同区的两组
    /// title 相同，认组不靠 title（见 group(for:)）。
    private func addLocatedAnnotations(_ items: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)]) {
        guard !items.isEmpty else { return }
        var newAnnotations: [MKPointAnnotation] = []
        for item in items {
            if let existing = locatedAnnotations[item.group.id] {
                existing.coordinate = item.coordinate
                existing.title = groupDisplayNames[item.group.id] ?? item.group.key
                existing.subtitle = "\(item.group.count) 篇"
                refreshGlyph(for: existing, count: item.group.count)
            } else {
                let annotation = DiaryMapAnnotation()
                annotation.groupId = item.group.id
                annotation.coordinate = item.coordinate
                annotation.title = groupDisplayNames[item.group.id] ?? item.group.key
                annotation.subtitle = "\(item.group.count) 篇"
                locatedAnnotations[item.group.id] = annotation
                newAnnotations.append(annotation)
            }
            resolveGroupDisplayName(for: item.group)
        }
        if !newAnnotations.isEmpty {
            mapView.addAnnotations(newAnnotations)
        }
    }

    /// 有坐标的组按当前语言重取展示名（2026-11-14 存经纬度）：用组内首篇的坐标解析，
    /// 取当语言精确名（无名退区级）；成功即记下、刷大头针标题与列表；失败／无坐标时
    /// 留组键（存量文本）不动。标题只翻译、不脱敏——本页仅本人入口，组标题沿用
    /// 现行精确名口径（卡片／详情的位置行仍走显示口径脱敏）。
    private func resolveGroupDisplayName(for group: BearyLocationMapGroup) {
        guard groupDisplayNames[group.id] == nil, let entry = group.entries.first else { return }
        BearyLocationDisplayNames.resolvedNames(for: entry) { [weak self] names in
            guard let self = self, let names = names,
                  self.groups.contains(where: { $0.id == group.id }) else { return }
            let title = names.name ?? names.district ?? group.key
            guard self.groupDisplayNames[group.id] != title else { return }
            self.groupDisplayNames[group.id] = title
            if let annotation = self.locatedAnnotations[group.id] {
                annotation.title = title
            }
            self.tableView.reloadData()
        }
    }

    /// 选中组内日记行的当语言位置行（2026-11-14 存经纬度）：有坐标的篇按当前语言重取，
    /// 成功记下并只刷该行；失败／无坐标时留原存文本行。只活本页内存。
    private func resolveSelectedEntryDisplayLine(for entry: Entry) {
        guard let entryId = entry.id, selectedEntryDisplayLines[entryId] == nil else { return }
        // 审计 #30：记下解析时的坐标；回调写入前核对当前坐标一致，
        // 编辑后发出的新解析未回包前，旧解析回包直接丢弃、不写缓存。
        let requestedLatitude = entry.locationLatitude
        let requestedLongitude = entry.locationLongitude
        BearyLocationDisplayNames.displayLine(for: entry) { [weak self] resolved in
            guard let self = self, let resolved = resolved,
                  let selected = self.selectedGroup,
                  let current = selected.entries.first(where: { $0.id == entryId }),
                  current.locationLatitude == requestedLatitude,
                  current.locationLongitude == requestedLongitude,
                  self.selectedEntryDisplayLines[entryId] != resolved else { return }
            self.selectedEntryDisplayLines[entryId] = resolved
            guard let mainSection = self.diaryMapSections.firstIndex(of: .main),
                  let row = selected.entries.firstIndex(where: { $0.id == entryId }) else { return }
            self.tableView.reloadRows(at: [IndexPath(row: row, section: mainSection)], with: .none)
        }
    }

    /// 摘掉不在 wantedIds 里的标记（P2-9 增量 diff 的删的一半）：
    /// 先收键再删，删字典时不遍历字典本身。
    private func removeLocatedAnnotations(notIn wantedIds: Set<String>) {
        let staleIds = locatedAnnotations.keys.filter { !wantedIds.contains($0) }
        for id in staleIds {
            if let annotation = locatedAnnotations.removeValue(forKey: id) {
                mapView.removeAnnotation(annotation)
            }
        }
    }

    /// 就地更新后刷大头针字形（篇数）：视图已存在时 viewFor 不会
    /// 重走，字形须手动跟上新篇数；视图尚未建好时 viewFor 会按新组取值。
    private func refreshGlyph(for annotation: MKPointAnnotation, count: Int) {
        if let marker = mapView.view(for: annotation) as? MKMarkerAnnotationView {
            marker.glyphText = "\(count)"
        }
    }

    /// 终态对齐：按组 ID 增量更新（P2-9）——只摘掉最终 located 里
    /// 已没有的组的标记，其余标记就地更新、不拆建；整批解析完成时
    /// 用户正在看的选中点与气泡保持不动。
    /// 审计四轮第 3 项：首次视野等整批初始解析完成后再整体调整一次——
    /// 对全部已定位标记调一次 showAnnotations，而不是只看第一批编出的
    /// 地点（此前首批通常只有一个地点，视野只围着它）；首次整体调整
    /// 后不再动视角，保留「之后批次不再抢用户正在看的区域」的原意。
    /// located 为空（整批都编不出）时不围图钉、改居中用户当前城市
    /// （见 centerOnUserLocationIfNeeded），不立旗标，下次有定位结果
    /// 的新一轮再调。
    private func applyGeocodedGroups(located: [(group: BearyLocationMapGroup, coordinate: CLLocationCoordinate2D)], unlocated: [BearyLocationMapGroup]) {
        unlocatedGroups = unlocated
        removeLocatedAnnotations(notIn: Set(located.map { $0.group.id }))
        addLocatedAnnotations(located)
        // 首次视野：有图钉围住全部图钉，无图钉居中用户当前城市——两种
        // 都只在用户自本轮开始没动过地图时做一次。
        let userMovedMap = regionBeforeFirstGeocode.map { !regionsEqual($0, mapView.region) } ?? false
        if !didInitialGeocode, !located.isEmpty {
            didInitialGeocode = true
            // 扫荡 130：只有用户自本轮开始没动过地图，才整体调整视野——
            // 串行编码要走一阵子（切账号后缓存清空、全组未命中时更久），
            // 期间用户拖动／缩放过，链尾再 showAnnotations 就是抢视角。
            // 旗标照样立（本次机会已过，之后批次不再抢区域）。
            if !userMovedMap {
                let annotations = located.compactMap { locatedAnnotations[$0.group.id] }
                if !annotations.isEmpty {
                    mapView.showAnnotations(annotations, animated: false)
                }
            }
        } else if !didInitialGeocode, located.isEmpty, !userMovedMap {
            centerOnUserLocationIfNeeded(referenceRegion: regionBeforeFirstGeocode)
        }
        // 链尾消费快照（位于空也消费：下次有定位结果的新一轮重新取）。
        regionBeforeFirstGeocode = nil
        tableView.reloadData()
        refreshListSheetSizing()
    }

    /// 无图钉时默认视野（2026-12-01 地图改版）：不要停在 MKMapView
    /// 默认的整个亚洲视野，居中到用户当前城市（城市级跨度 5000 米，
    /// 选地点页同款口径）。只在已授权定位时取一次当前位置，不新弹
    /// 权限框（未决定／拒绝／受限时直接留默认视野）；回包时用户已动
    /// 过地图、有图钉落下或页面已退出时都不抢视角；每个账号只做一次。
    private func centerOnUserLocationIfNeeded(referenceRegion: MKCoordinateRegion?) {
        guard !didCenterOnUserLocation else { return }
        guard let referenceRegion else { return }
        guard regionsEqual(referenceRegion, mapView.region) else { return }
        guard CLLocationManager.authorizationStatus() == .authorizedWhenInUse
            || CLLocationManager.authorizationStatus() == .authorizedAlways else { return }
        didCenterOnUserLocation = true
        let regionAtRequest = mapView.region
        BearyOneShotLocation.request { [weak self] result in
            guard let self = self, self.view.window != nil else { return }
            guard case let .coordinate(latitude, longitude) = result else { return }
            guard self.locatedAnnotations.isEmpty, !self.didInitialGeocode else { return }
            guard self.regionsEqual(regionAtRequest, self.mapView.region) else { return }
            let region = MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                latitudinalMeters: 5000, longitudinalMeters: 5000)
            self.mapView.setRegion(region, animated: false)
        }
    }

    /// 两视野是否同一视野（中心与跨度都几乎相等）：MapKit 自身不改视野，
    /// 只有用户手势或 showAnnotations 会改；链尾据此判断用户是否动过地图。
    private func regionsEqual(_ a: MKCoordinateRegion, _ b: MKCoordinateRegion) -> Bool {
        let eps = 1e-9
        return abs(a.center.latitude - b.center.latitude) < eps
            && abs(a.center.longitude - b.center.longitude) < eps
            && abs(a.span.latitudeDelta - b.span.latitudeDelta) < eps
            && abs(a.span.longitudeDelta - b.span.longitudeDelta) < eps
    }

    /// 按大头针找组：先认 groupId（P1-6 同名换区后展示名可重名，
    /// title 不再唯一）；无 groupId 的旧式大头针才退到 title 匹配。
    private func group(for annotation: MKAnnotation) -> BearyLocationMapGroup? {
        if let pin = annotation as? DiaryMapAnnotation, !pin.groupId.isEmpty,
           let group = groups.first(where: { $0.id == pin.groupId }) {
            return group
        }
        if let title = annotation.title ?? nil {
            return groups.first(where: { $0.key == title })
        }
        return nil
    }

    private func selectGroup(_ group: BearyLocationMapGroup) {
        // 跳动审计第三批 #6：用户选了新组，旧的详情返回记忆作废——
        // 不清的话下一次重算会把选中组与列表位置拉回旧状态。
        clearMapReturnContext()
        selectedGroup = group
        selectedEntryDisplayLines.removeAll()
        tableView.reloadData()
        refreshListSheetSizing()
        // 点图钉进组时列表可能收着：先弹出底部弹窗，再把列表顶到可见区。
        presentListSheet()
        // 选中后把列表顶到可见区，不用用户再往下翻找。
        if tableView.numberOfSections > 0, tableView.numberOfRows(inSection: 0) > 0 {
            tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: BearyMotion.animated(true))
        }
    }

    /// 跳动审计第八轮第 1 项：用户开始拖动，旧的返回恢复即失效——
    /// 代次递增，下一轮异步补设偏移时对不上代次就丢弃，不覆盖拖动后的新位置。
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        returnRestoreGeneration += 1
    }

    /// 标题旁「所有地点」：清除选中、回到地点列表。点标记／点地点行
    /// 进入同一组日记（selectGroup），这是唯一的返回入口——此前
    /// selectedGroup = nil 只在切账号时出现，无用户可点的清除选中。
    @objc private func didTapShowAllLocations() {
        // 同上：清除选中即用户新操作，旧返回记忆作废。
        clearMapReturnContext()
        selectedGroup = nil
        tableView.reloadData()
        refreshListSheetSizing()
        if tableView.numberOfSections > 0, tableView.numberOfRows(inSection: 0) > 0 {
            tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: BearyMotion.animated(true))
        }
    }

    /// 未选中时 main 区列出的地点组：全部组按原顺序常驻，编码结果只改
    /// 行内状态、不搬组——编不出／暂时失败的组仍留在原位，行内标出
    /// “未定位／定位失败，点此重试”，避免异步回包把正在看的行搬走。
    /// 编码完成前组就在列表里，可点进日记，不必等坐标解析出来。
    private var listedGroups: [BearyLocationMapGroup] {
        groups
    }

    // MARK: - MKMapViewDelegate

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard annotation is MKPointAnnotation else { return nil }
        let reuseId = "DiaryMapPin"
        let marker: MKMarkerAnnotationView
        if let reused = mapView.dequeueReusableAnnotationView(withIdentifier: reuseId) as? MKMarkerAnnotationView {
            marker = reused
        } else {
            marker = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: reuseId)
        }
        marker.annotation = annotation
        marker.canShowCallout = true
        marker.markerTintColor = BearyColors.orange
        // 22a：大头针字形（篇数）由 MapKit 绘制、默认白色，落在橙色针体上；
        // 字形色是 App 可控属性，随橙底前景口径改 onBrand 恒墨色。
        marker.glyphTintColor = BearyColors.onBrand
        if let group = group(for: annotation) {
            marker.glyphText = "\(group.count)"
            // 展示审计 G12-L11：篇数只画在针体字形里，读屏只读地点名——label 拼入篇数。
            let placeName = (annotation.title ?? nil) ?? group.key
            marker.accessibilityLabel = String(format: NSLocalizedString("map.pin_a11y_format", comment: ""), placeName, group.count)
        } else {
            marker.glyphText = nil
            marker.accessibilityLabel = nil
        }
        return marker
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard let annotation = view.annotation else { return }
        guard let group = group(for: annotation) else { return }
        selectGroup(group)
    }

    // MARK: - UITableViewDataSource / Delegate
    // 只有 main 一个 section：地点组常驻原位，编码失败只改行内状态，
    // 不再另开专区搬组——异步回包不再把正在看的行移走。

    private enum DiaryMapSection {
        case main
    }

    private var diaryMapSections: [DiaryMapSection] {
        [.main]
    }

    func numberOfSections(in tableView: UITableView) -> Int {
        return diaryMapSections.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if let selected = selectedGroup { return selected.entries.count }
        // 骨架态：无组时出骨架行，不留“还没有带位置的日记”假空态。
        if isLoadingEntries, groups.isEmpty { return skeletonRowCount }
        // 未选中时 main 区是地点列表（每行一地点）；无组时 0 行——空态
        // 只走状态行那一句（2026-12-01 改版：删掉与状态行重复的空态卡片）。
        if groups.isEmpty { return 0 }
        return listedGroups.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if let selected = selectedGroup { return "\(selected.key) · \(selected.count) 篇" }
        return nil
    }

    /// 选中组时 main 区头：标题（组名＋篇数）旁给「所有地点」返回入口；
    /// 未选中与其他区走默认标题头（返回 nil 即用 titleForHeaderInSection）。
    /// r17-m3：点地图标记选中某地点组时，对应地点标题立即高亮（墨色
    /// 加粗），帮助视线从地图接到列表；选中态在，标题高亮就在，组切走
    /// 即恢复默认标题头。
    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard diaryMapSections[section] == .main, let selected = selectedGroup else { return nil }
        let container = UIView()
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.buttonSmallFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.text = "\(selected.key) · \(selected.count) 篇"
        let backButton = UIButton(type: .system)
        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.setTitle("所有地点", for: .normal)
        backButton.setTitleColor(BearyColors.ink, for: .normal)
        backButton.titleLabel?.font = BearyDynamicType.smallBodyFont()
        backButton.titleLabel?.adjustsFontForContentSizeCategory = true
        backButton.accessibilityLabel = "所有地点"
        backButton.addTarget(self, action: #selector(didTapShowAllLocations), for: .touchUpInside)
        container.addSubview(titleLabel)
        container.addSubview(backButton)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            titleLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: backButton.leadingAnchor, constant: -8),
            backButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            backButton.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            backButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        return container
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        if diaryMapSections[section] == .main, selectedGroup != nil { return 44 }
        return UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if let selected = selectedGroup {
            let cell = tableView.dequeueReusableCell(withIdentifier: "DiaryMapCell", for: indexPath)
            let entry = selected.entries[indexPath.row]
            var config = cell.defaultContentConfiguration()
            let title = (entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                // 标题里的记号同样转回熊脸附件（与卡片标题同款）。
                config.attributedText = BearyText.inlineAttributedText(from: title, font: config.textProperties.font, color: config.textProperties.color, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
            } else {
                let body = (entry.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if body.isEmpty {
                    config.text = ""  // 109：无标题又无正文不再显“日记”占位
                } else {
                    // 先全文渲染再取前 24 个可见字：记号已是单个附件格，
                    // 不会在记号中间截断（先截 24 字再渲染会把记号切一半、原文露出）。
                    // 按字素簇取前 24 字再换算 UTF-16 长度：原生 Emoji（代理对、
                    // ZWJ 序列、旗帜、肤色修饰）按整个可见字符计，不会被切一半。
                    let rendered = BearyText.inlineAttributedText(from: body, font: config.textProperties.font, color: config.textProperties.color, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
                    let prefixLength = rendered.string.prefix(24).utf16.count
                    config.attributedText = rendered.attributedSubstring(from: NSRange(location: 0, length: prefixLength))
                }
            }
            var secondary = ""
            if let created = entry.createdAt, created > 0 {
                secondary = BearyVisibilityText.diaryAbsoluteTimeString(publishedAtMs: created, timeZone: entry.diaryTimeZone) ?? BearyDiaryCardCell.feedTimeString(ms: created, timeZone: entry.diaryTimeZone)
            }
            if let line = BearyLocationDisplay.display(entry: entry) {
                // 2026-11-14 存经纬度：有坐标的篇按当前语言重取位置行，解析出后只刷该行。
                let shown = (entry.id.flatMap { selectedEntryDisplayLines[$0] }) ?? line
                secondary = secondary.isEmpty ? shown : "\(secondary) · \(shown)"
                resolveSelectedEntryDisplayLine(for: entry)
            }
            config.secondaryText = secondary.isEmpty ? nil : secondary
            cell.contentConfiguration = config
            cell.accessoryType = .disclosureIndicator
            return cell
        }
        if isLoadingEntries, groups.isEmpty {
            return tableView.dequeueReusableCell(withIdentifier: BearySkeletonCell.reuseIdentifier, for: indexPath)
        }
        // 未选中：地点列表行——地点名＋篇数，点行与点地图标记进同一组日记。
        // 编码失败的行留在原位，行内标出状态：暂时失败可点按重试，
        // 未定位仍可点进日记；行不搬组，异步回包不再推走下方内容。
        let cell = tableView.dequeueReusableCell(withIdentifier: "DiaryMapGroupCell", for: indexPath)
        let group = listedGroups[indexPath.row]
        var config = cell.defaultContentConfiguration()
        // 2026-11-14 存经纬度：有坐标的组按当前语言重取过展示名时用它，否则用组键（存量文本）。
        config.text = groupDisplayNames[group.id] ?? group.key
        if transientFailedGroups.contains(where: { $0.id == group.id }) {
            config.secondaryText = String(format: NSLocalizedString("map.group_row.locate_failed_format", comment: ""), group.count)
        } else if unlocatedGroups.contains(where: { $0.id == group.id }) {
            config.secondaryText = String(format: NSLocalizedString("map.group_row.unlocated_format", comment: ""), group.count)
        } else {
            config.secondaryText = "\(group.count) 篇"
        }
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        if let selected = selectedGroup {
            guard indexPath.row < selected.entries.count else { return }
        } else {
            guard indexPath.row < listedGroups.count else { return }
        }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }


    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        updateCustomPullIndicator()
        // 广场同款：滑到离底部一屏时自动续拉下一批（脚部亮三点）；
        // 加载中／失败／无游标时守卫拦住，失败态只走脚部重试。
        guard !isLoadingMore, !isLoadingEntries, !fetchFailedWithData,
              fetchResumeBefore != nil, (fetchCapped || fetchInterrupted),
              !allEntries.isEmpty else { return }
        let remaining = tableView.contentSize.height - (scrollView.contentOffset.y + tableView.bounds.height - tableView.adjustedContentInset.bottom)
        if remaining <= tableView.bounds.height {
            loadMoreEntries()
        }
    }


    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if tableView.bounds.width > 0 && pullView.frame.width != tableView.bounds.width {
            pullView.frame.size.width = tableView.bounds.width
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        // 自定义下拉触发：手指原始行程满 140pt 松手才刷新。
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        pullEngageTranslation = nil
        if fingerRaw >= 140 && !isCustomPullRefreshing && BearyDevPreviewState.forcedMap == .none {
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
        if !tableView.isDragging {
            pullEngageTranslation = nil
            pullView.frame = CGRect(x: 0, y: -116, width: tableView.bounds.width, height: 116)
            pullIconView.setPullProgress(0)
            return
        }
        let contentRaw = max(0, -(tableView.contentOffset.y + tableView.contentInset.top))
        let panTranslation = tableView.panGestureRecognizer.translation(in: tableView).y
        if tableView.contentOffset.y <= -tableView.contentInset.top && pullEngageTranslation == nil {
            pullEngageTranslation = panTranslation
        }
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        let indicatorHeight = min(fingerRaw * 0.48, 116)
        pullView.frame = CGRect(x: 0, y: indicatorHeight - 116 - contentRaw, width: tableView.bounds.width, height: 116)
        if indicatorHeight <= 0 {
            pullIconView.setPullProgress(0)
        } else {
            let progress = min(1, indicatorHeight / 67.2)
            pullIconView.setPullProgress(progress)
        }
    }

    private func beginCustomPullRefresh() {
        if isCustomPullRefreshing || BearyDevPreviewState.forcedMap != .none {
            return
        }
        isCustomPullRefreshing = true
        pullIconView.startSpinning()
        // 回程一次到位：先掐断松手后的表减速/回弹（位置不动、仅停掉动量）。
        // 否则表自带物理动画会与下面 easing 动画双路驱动 contentOffset：
        // 先随惯性多下一截、再被拉回 84 位，即“先下降一点再回去”。
        tableView.setContentOffset(tableView.contentOffset, animated: false)
        let pullIn = {
            self.tableView.contentInset.top = Self.pullInHeight
            self.tableView.scrollIndicatorInsets.top = Self.pullInHeight
            self.tableView.contentOffset = CGPoint(x: 0, y: -Self.pullInHeight)
            self.pullView.frame = CGRect(x: 0, y: -Self.pullInHeight, width: self.tableView.bounds.width, height: Self.pullInHeight)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullIn()
        } else {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: pullIn)
        }
        fetchAllEntries()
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
        let stillAtPullPosition = !self.tableView.isDragging
            && self.tableView.contentOffset.y <= -Self.pullInHeight + 8
        // 动量截断（进入侧同款）：只在仍停在下拉位时——此时收回动画要接管
        // offset；松手后的表减速若还在跑，会与收回 easing 双路驱动
        // contentOffset，图标先往下掉一下再上去；先掐断再播动画。
        // 用户已滑走时 offset 不参与收回动画，不碰他的滚动。
        if stillAtPullPosition {
            tableView.setContentOffset(tableView.contentOffset, animated: false)
        }
        let pullOut = {
            self.tableView.contentInset.top = 0
            self.tableView.scrollIndicatorInsets.top = 0
            if stillAtPullPosition {
                self.tableView.contentOffset = CGPoint(x: 0, y: 0)
            }
            self.pullView.frame = CGRect(x: 0, y: -116, width: self.tableView.bounds.width, height: 116)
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

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if let selected = selectedGroup {
            guard indexPath.row < selected.entries.count else { return }
            // r17-m3：记住进入详情的地点组 ID 与列表位置、该组篇快照；
            // 返回时在 viewWillAppear 当场消费恢复（只读返回保留选中组
            // 与列表位置）；详情有改动时容器扇出的 regroup 也会消费，
            // 旗标只生效一次。按 id 记，不按 key（同名不同区 key 会撞）。
            returnGroupId = selected.id
            returnTableOffset = tableView.contentOffset
            returnGroupEntryIds = selected.entries.compactMap { $0.id }
            pendingMapReturnRestore = true
            // 新一次进入详情：旧恢复的异步补设（若有在途）随代次作废。
            returnRestoreGeneration += 1
            let entry = selected.entries[indexPath.row]
            let openEntry = onOpenEntry
            // 底部弹窗盖着导航栈：先收起 sheet 再进详情，否则详情会被
            // 盖在 sheet 下面看不见；返回时 viewDidAppear 按
            // listSheetWasOpenBeforeDetail 重新弹出。
            if presentedViewController === listSheetViewController {
                listSheetWasOpenBeforeDetail = true
                dismissListSheet { openEntry?(entry) }
            } else {
                openEntry?(entry)
            }
        } else {
            // 地点列表行：与点地图标记同一入口（selectGroup），进同一组日记。
            // 暂时失败的行点按重试整轮编码：缓存组仍即时成图，代次换代后
            // 旧链丢弃；不做单组链（会与在途整轮链抢代次与标记）。
            guard indexPath.row < listedGroups.count else { return }
            let group = listedGroups[indexPath.row]
            if transientFailedGroups.contains(where: { $0.id == group.id }) {
                regroupAndGeocode()
            } else {
                selectGroup(group)
            }
        }
    }
}

/// 日记列表底部弹窗（2026-12-01 地图改版）：只承载地图页现成的
/// tableView 与 statusStackView，数据源／代理仍是地图页（BearyDiaryMapViewController），
/// 选中／重试逻辑一字不动。走 BearySystemSheet：单 custom detent＝内容高、
/// 封顶 88% 容器高、圆角 38pt、抓手下滑／点外收起、无叉叉。
/// 布局：状态行顶 6、左右 16；列表在其下 8、左右贴边、底贴 sheet 底。
/// 内容高变化后由地图页调 refreshListSheetSizing 重算 detent。
final class DiaryMapListSheetViewController: UIViewController, BearySystemSheetSizing {
    private let tableView: UITableView
    private let statusStackView: UIStackView
    private var sheetConstraints: [NSLayoutConstraint] = []
    /// sheet 被收起时的回调（下滑／点外／dismiss）：地图页据此把
    /// 地图上的「日记列表」入口钮重新显出来。
    var onDismiss: (() -> Void)?

    init(tableView: UITableView, statusStackView: UIStackView) {
        self.tableView = tableView
        self.statusStackView = statusStackView
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        attachContentViews()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 同一 sheet 实例可多次 present：上次 dismiss 时两个视图已交回，
        // viewDidLoad 不重跑，在这里按需重新挂载。
        if tableView.superview == nil {
            attachContentViews()
        }
    }

    /// 把地图页的两个现成视图挂进 sheet 并布好约束（每次挂载新建约束，
    /// 旧约束随上次 dismiss 一并撤掉，不复用）。
    private func attachContentViews() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        statusStackView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusStackView)
        view.addSubview(tableView)
        sheetConstraints = [
            // unslop 26：快照 sheet 同款——状态行顶留抓手避让（顶距＝列表顶留白 6
            // ＋抓手高 4＋16），抓手不再压在状态行文字中间。
            statusStackView.topAnchor.constraint(equalTo: view.topAnchor, constant: BearySheetChrome.listTopPadding + BearySheetChrome.grabberHeight + 16),
            statusStackView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            statusStackView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            tableView.topAnchor.constraint(equalTo: statusStackView.bottomAnchor, constant: BearySpace.sm),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ]
        NSLayoutConstraint.activate(sheetConstraints)
        updatePreferredContentSize(extraBottomInset: view.safeAreaInsets.bottom)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 首帧后才有真实 contentSize：高度变了就同步一次 detent。
        updatePreferredContentSize(extraBottomInset: view.safeAreaInsets.bottom)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // sheet 被收起：把两个视图交回地图页（它仍是数据源／代理，
        // 下次弹出再由本 sheet 重新承载；视图不留野父视图）。
        if isBeingDismissed || isMovingFromParent {
            NSLayoutConstraint.deactivate(sheetConstraints)
            sheetConstraints = []
            tableView.removeFromSuperview()
            statusStackView.removeFromSuperview()
            onDismiss?()
        }
    }

    /// 内容高＝顶留白（含抓手避让 6＋4＋16）＋状态行高＋8 间距＋列表内容高
    /// ＋10 底边距＋安全区底边（BearySystemSheet 单 detent 取
    /// preferredContentSize 高，封顶 88% 容器高；tableView 自身不滚动，
    /// 整张 sheet 按内容长）。
    func updatePreferredContentSize(extraBottomInset: CGFloat) {
        tableView.layoutIfNeeded()
        var listHeight = tableView.contentSize.height
        // 空态：0 行时 contentSize 为 0，backgroundView 的统一空态会被压到 0 高；
        // 给空态留出固定展示高（熊脸 44＋标题＋CTA 约 150，上下留白后取 220），
        // sheet 不塌成一条缝。
        if tableView.backgroundView != nil {
            listHeight = max(listHeight, 220)
        }
        let contentHeight = BearySheetChrome.listTopPadding + BearySheetChrome.grabberHeight + 16
            + statusStackView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height
            + BearySpace.sm
            + listHeight
            + BearySheetChrome.listBottomPadding
        let newSize = CGSize(width: view.bounds.width, height: contentHeight + extraBottomInset)
        // r7 test26：只在尺寸真变时写 preferredContentSize——viewDidLayoutSubviews
        // 每轮布局都调本方法，无条件写回会让 custom detent 反复重算、sheet 反复
        // 布局，主线程转圈、截图查询 30s 超时（r7 实证：快照请求挂住 30 秒）。
        // 尺寸不变时不碰，断掉布局↔detent 反馈环；0.5pt 容差防浮点噪声抖动。
        if abs(newSize.height - preferredContentSize.height) > 0.5 || newSize.width != preferredContentSize.width {
            preferredContentSize = newSize
        }
    }
}
