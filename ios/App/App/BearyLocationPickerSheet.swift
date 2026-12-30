import UIKit
import MapKit
import CoreLocation

// ===== 选地点底 sheet（2026-11-18 定位重做，预览 v2）=====
// 写日记页工具栏定位钮弹出：顶部搜索框“搜索地点”、当前地点卡、附近地点列表；
// 点一行即选定、面板收起。搜索与附近列表都走 MapKit（MKLocalSearchCompleter
// 搜建议、MKLocalSearch 解建议、MKLocalPointsOfInterestRequest 拉附近 POI），
// 不走后端；列表行只显真实数据（地名＋距离 · 区域），没有分地点帖子数这
// 个数据源，绝不编数字。取消 × 只在当前地点卡上（有已选地点时才显）；
// 编辑器底部位置行上没有 ×。搜不到／无权限时保留手动输入的路（搜索框
// 回车即按手输地名选定，见 confirmManual；搜索态首行就是手输行）。
// 走系统底部 sheet（UISheetPresentationController，见 BearySystemSheet）。
// 部署目标 iOS 16.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

enum BearyLocationPicker {

    /// 从 presenter 弹出选地点面板（presenter 已 present 另一弹窗时跳过，不叠弹）。
    /// - Parameters:
    ///   - currentLocation: 日记已选的位置（有则卡片显示它、带 × 可清除；无则卡片显示当前位置）。
    ///   - onSelect: 点行选定地点时调一次（面板已收起后）。
    ///   - onClear: 点卡上 × 清除已选地点时调一次（面板已收起后）。
    static func show(from presenter: UIViewController, currentLocation: DiaryLocation?, onSelect: @escaping (DiaryLocation) -> Void, onClear: @escaping () -> Void) {
        guard presenter.presentedViewController == nil else { return }
        let sheet = BearyLocationPickerViewController(currentLocation: currentLocation, onSelect: onSelect, onClear: onClear)
        BearySystemSheet.present(sheet, from: presenter)
    }
}

final class BearyLocationPickerViewController: UIViewController, BearySystemSheetSizing {

    private let onSelect: (DiaryLocation) -> Void
    private let onClear: () -> Void

    /// 只解析一次：点按任一按钮即定局，后到的直接丢弃，防选定/清除双跑。
    private var resolved = false

    /// 滚动区底边约束：停靠键盘时由 BearySheetKeyboardAvoidance 按键盘顶升改常量。
    private var scrollViewBottomConstraint: NSLayoutConstraint?
    /// 停靠键盘顶升（只跟停靠键盘，浮动/分屏不动，见 BearySystemSheet）。
    private var keyboardAvoidance: BearySheetKeyboardAvoidance?

    /// 日记已选的位置（卡片显示它、带 × 可清除）；nil 时卡片显示当前位置。
    private let currentLocation: DiaryLocation?

    /// 用户当前坐标（一次定位取到后才有；无权限/失败时为 nil，附近列表与
    /// 距离都按无坐标处理，不编假数据）。
    private var userCoordinate: CLLocationCoordinate2D?
    /// 当前坐标的定位误差（米）：>50 米当前位置卡只给区级（2026-12-14 修）。
    private var userCoordinateAccuracy: Double?
    /// 逆地理编码出的当前位置（无已选地点时卡片显示它）；取不到时卡片隐藏。
    private var gpsPlace: DiaryLocation?
    /// 附近地点（MKLocalPointsOfInterestRequest 拉回，按距离排序，取前 10）。
    private var nearbyItems: [MKMapItem] = []
    /// 搜索建议（MKLocalSearchCompleter 回包）。
    private var searchCompletions: [MKLocalSearchCompletion] = []
    /// 附近列表是否还在等定位/拉取（空态文案据此区分“正在找”与“没找到”）。
    private var nearbyLoading = true
    /// 定位是否被拒（空态文案提示在上方输入搜索）。
    private var locationDenied = false
    /// 搜索代次：旧建议/旧解析回包过期作废。
    private var searchGeneration = 0
    /// 附近拉取代次：旧拉取回包过期作废。
    private var nearbyGeneration = 0
    /// 附近兜底是否已试过（POI 空结果时只试一次区名搜索，不反复刷）。
    private var nearbyFallbackAttempted = false
    /// 第 25 轮 31 项：点建议／手输确认在途标志——显示“正在确认…”并防重复提交；
    /// confirmingKey 区分不同确认：同建议／同文本重复点按直接忽略，换建议／改词可 supersede 在途确认。
    private var isConfirming = false
    private var confirmingKey: String?
    /// 第 25 轮 30 项：无区级提示是否正在显示——输入变化时恢复默认（提示行隐藏）。
    private var showingNoDistrictNotice = false
    private let completer = MKLocalSearchCompleter()

    private let heightCache = BearySystemSheet.HeightCache()
    private let scrollView = UIScrollView()
    private let scrollContentView = UIView()
    private let searchField = UITextField()
    private let currentCard = BearyActivateView()
    private let currentPinView = UIImageView()
    private let currentNameLabel = UILabel()
    private let currentSublineLabel = UILabel()
    private let currentClearButton = BearyButton.compactPlainClear()
    private let listAreaView = UIView()
    private let listTableView = UITableView(frame: .zero, style: .plain)
    /// 附近列表空态（收口第 9 项：原 BearyEmptyLabel 唯一调用方迁入
    /// BearyStateView，空态只留一套；列表区只有一行高，不带图标，
    /// 文案随定位态在 refreshList 里 configure）。
    private let emptyStateView = BearyStateView()
    private var listAreaHeightConstraint: NSLayoutConstraint?
    /// 第 25 轮 30／31 项：提示行（确认中“正在确认…”＋转圈、无区级提示）——
    /// 默认隐藏、不占位，只在确认在途或无区级回包时显示；输入变化时隐藏。
    private let noticeSpinner = UIActivityIndicatorView(style: .medium)
    private let noticeLabel = UILabel()
    private let noticeRow = UIStackView()
    /// 地名行右端到卡片右端的约束（卡上有 × 时改贴 × 左侧，无 × 时贴卡片右端）。
    private var currentNameTrailingToCard: NSLayoutConstraint?
    private var currentNameTrailingToClear: NSLayoutConstraint?

    /// 两行档最小高 56；大字号下按标题＋副行字高＋上下内边距长高不裁字。
    private static var rowHeight: CGFloat {
        max(BearySheetChrome.listRowTwoLineMinHeight,
            ceil(BearyDynamicType.titleBoldFont().lineHeight + BearyDynamicType.secondaryFont().lineHeight)
                + BearySheetChrome.listRowVerticalPadding * 2)
    }
    private static let maxVisibleRows = 8

    /// 当前显示的行：搜索态为手输行＋建议行，浏览态为附近行。
    private enum Row {
        case manual(query: String)
        case completion(MKLocalSearchCompletion)
        case nearby(MKMapItem)
    }
    private var rows: [Row] = []

    init(currentLocation: DiaryLocation?, onSelect: @escaping (DiaryLocation) -> Void, onClear: @escaping () -> Void) {
        self.currentLocation = currentLocation
        self.onSelect = onSelect
        self.onClear = onClear
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        BearySheetChrome.applyTopCorners(to: view)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollContentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(scrollContentView)

        // 审查批3-32：走字段工厂（16 scaled 与原写法同值）；占位文案入 xcstrings。
        BearyFormField.configure(
            searchField,
            placeholder: NSLocalizedString("location_picker.search_placeholder", comment: ""),
            accessibilityLabel: NSLocalizedString("location_picker.search_placeholder", comment: ""),
            autocapitalizationType: .none,
            returnKeyType: .search,
            clearButtonMode: .whileEditing,
            delegate: self,
            changeTarget: self,
            changeAction: #selector(searchTextChanged))
        if let icon = BearyIconImages.image(named: "icon_search", pointSize: 16) {
            let iconView = UIImageView(image: icon)
            iconView.tintColor = BearyColors.gray
            iconView.contentMode = .scaleAspectFit
            searchField.leftView = iconView
            searchField.leftViewMode = .always
        }
        let fieldContainer = BearyInputContainer(content: searchField, fixedHeight: BearyInputMetrics.standardHeight)

        currentCard.translatesAutoresizingMaskIntoConstraints = false
        currentCard.backgroundColor = BearyColors.surface2
        currentCard.layer.cornerRadius = BearyCorners.groupedCard
        currentCard.layer.masksToBounds = true
        let cardTap = UITapGestureRecognizer(target: self, action: #selector(cardTapped))
        cardTap.delegate = self
        currentCard.addGestureRecognizer(cardTap)
        currentCard.bearyAddRowPressFeedback()
        currentCard.isAccessibilityElement = true
        currentCard.accessibilityTraits = .button
        currentCard.onActivate = { [weak self] in
            guard let self = self else { return false }
            self.cardTapped()
            return true
        }
        currentPinView.translatesAutoresizingMaskIntoConstraints = false
        currentPinView.image = BearyLocationIcon.image(pointSize: 20)
        currentPinView.tintColor = BearyColors.ink
        currentPinView.contentMode = .scaleAspectFit
        currentCard.addSubview(currentPinView)
        currentNameLabel.translatesAutoresizingMaskIntoConstraints = false
        currentNameLabel.font = BearyDynamicType.titleBoldFont()
        currentNameLabel.adjustsFontForContentSizeCategory = true
        currentNameLabel.textColor = BearyColors.ink
        // 长地点名/副行允许两行：卡高由标签链自适应（副行底锚卡底），
        // sheet 按 fitting 量高，超两行才尾截。
        currentNameLabel.numberOfLines = 2
        currentNameLabel.lineBreakMode = .byTruncatingTail
        currentCard.addSubview(currentNameLabel)
        currentSublineLabel.translatesAutoresizingMaskIntoConstraints = false
        currentSublineLabel.font = BearyDynamicType.secondaryFont()
        currentSublineLabel.textColor = BearyColors.gray
        currentSublineLabel.numberOfLines = 2
        currentSublineLabel.lineBreakMode = .byTruncatingTail
        currentCard.addSubview(currentSublineLabel)
        // 卡上 × 是全面板唯一的取消入口（编辑器底部位置行上没有 ×）：
        // 只在已有选地点时显，点按即清除已选地点并收起面板。
        currentClearButton.accessibilityLabel = NSLocalizedString("location_picker.clear_accessibility", comment: "")
        currentClearButton.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
        currentCard.addSubview(currentClearButton)

        listAreaView.translatesAutoresizingMaskIntoConstraints = false
        listTableView.translatesAutoresizingMaskIntoConstraints = false
        listTableView.dataSource = self
        listTableView.keyboardDismissMode = .interactive
        listTableView.delegate = self
        listTableView.rowHeight = Self.rowHeight
        listTableView.separatorStyle = .none
        listTableView.backgroundColor = .clear
        listTableView.isScrollEnabled = false
        listAreaView.addSubview(listTableView)
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        listAreaView.addSubview(emptyStateView)

        // 第 25 轮 30／31 项：提示行——转圈＋一行小字，默认隐藏、不占位。
        noticeSpinner.translatesAutoresizingMaskIntoConstraints = false
        noticeSpinner.color = BearyColors.gray
        noticeSpinner.hidesWhenStopped = true
        noticeLabel.translatesAutoresizingMaskIntoConstraints = false
        noticeLabel.font = BearyDynamicType.secondaryFont()
        noticeLabel.textColor = BearyColors.gray
        noticeLabel.numberOfLines = 0
        noticeRow.axis = .horizontal
        noticeRow.spacing = BearySpace.sm
        noticeRow.alignment = .center
        noticeRow.translatesAutoresizingMaskIntoConstraints = false
        noticeRow.addArrangedSubview(noticeSpinner)
        noticeRow.addArrangedSubview(noticeLabel)
        BearyMotion.setHidden(true, on: noticeRow)

        let contentStack = UIStackView()
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.md
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(fieldContainer)
        contentStack.addArrangedSubview(noticeRow)
        contentStack.addArrangedSubview(currentCard)
        contentStack.addArrangedSubview(listAreaView)
        scrollContentView.addSubview(contentStack)

        let listAreaHeight = listAreaView.heightAnchor.constraint(equalToConstant: Self.rowHeight)
        listAreaHeightConstraint = listAreaHeight
        let trailingToCard = currentNameLabel.trailingAnchor.constraint(equalTo: currentCard.trailingAnchor, constant: -16)
        let trailingToClear = currentNameLabel.trailingAnchor.constraint(equalTo: currentClearButton.leadingAnchor, constant: -8)
        currentNameTrailingToCard = trailingToCard
        currentNameTrailingToClear = trailingToClear
        // 滚动区底边：贴视图底边；停靠键盘时由 keyboardAvoidance 按键盘顶升改常量。
        let scrollBottom = scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        scrollViewBottomConstraint = scrollBottom
        SheetScrollPin.pin(scrollView: scrollView, contentView: scrollContentView, in: view, bottom: scrollBottom)
        NSLayoutConstraint.activate([
            // 顶部留白与旧抓手区等高（抓手顶 10＋高 4＋内容间距 16）：系统抓手占顶区，内容位置不动。
            contentStack.topAnchor.constraint(equalTo: scrollContentView.topAnchor, constant: BearySheetChrome.titleTopInset),
            contentStack.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor, constant: -BearySpace.xxl),
            listAreaHeight,

            currentPinView.leadingAnchor.constraint(equalTo: currentCard.leadingAnchor, constant: 16),
            currentPinView.centerYAnchor.constraint(equalTo: currentCard.centerYAnchor),
            currentPinView.widthAnchor.constraint(equalToConstant: 20),
            currentPinView.heightAnchor.constraint(equalToConstant: 20),

            currentNameLabel.leadingAnchor.constraint(equalTo: currentPinView.trailingAnchor, constant: BearySpace.compactInset),
            currentNameLabel.topAnchor.constraint(equalTo: currentCard.topAnchor, constant: 12),
            currentSublineLabel.leadingAnchor.constraint(equalTo: currentNameLabel.leadingAnchor),
            currentSublineLabel.trailingAnchor.constraint(equalTo: currentNameLabel.trailingAnchor),
            currentSublineLabel.topAnchor.constraint(equalTo: currentNameLabel.bottomAnchor, constant: 2),
            currentSublineLabel.bottomAnchor.constraint(equalTo: currentCard.bottomAnchor, constant: -12),

            currentClearButton.trailingAnchor.constraint(equalTo: currentCard.trailingAnchor, constant: -BearySpace.compactInset),
            currentClearButton.topAnchor.constraint(equalTo: currentCard.topAnchor, constant: BearySpace.compactInset),
            currentClearButton.widthAnchor.constraint(equalToConstant: 26),
            currentClearButton.heightAnchor.constraint(equalToConstant: 26),

            listTableView.topAnchor.constraint(equalTo: listAreaView.topAnchor),
            listTableView.bottomAnchor.constraint(equalTo: listAreaView.bottomAnchor),
            listTableView.leadingAnchor.constraint(equalTo: listAreaView.leadingAnchor),
            listTableView.trailingAnchor.constraint(equalTo: listAreaView.trailingAnchor),

            emptyStateView.topAnchor.constraint(equalTo: listAreaView.topAnchor),
            emptyStateView.bottomAnchor.constraint(equalTo: listAreaView.bottomAnchor),
            emptyStateView.leadingAnchor.constraint(equalTo: listAreaView.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: listAreaView.trailingAnchor),
        ])

        completer.delegate = self
        completer.resultTypes = [.pointOfInterest, .address]
        refreshCurrentCard()
        refreshList()
        startLocating()

        // 停靠键盘顶升滚动区底边（只跟停靠键盘，浮动/分屏不动；滚动区底贴键盘顶，列表末行仍可滚到键盘上方）。
        // 滚动区底钉 view 底，抬升含安全区那截，与回调回传的 lift（只算安全区
        // 上方遮挡）口径不同，故按键盘顶边自算、不用 lift。
        keyboardAvoidance = BearySheetKeyboardAvoidance(view: view) { [weak self] keyboardTop, _ in
            guard let self = self else { return }
            let lift = keyboardTop.map { max(0, self.view.bounds.maxY - $0) } ?? 0
            self.scrollViewBottomConstraint?.constant = -lift
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高（系统 sheet
    /// 封顶 88%）。滚动区底钉 view.bottom、内容底距 24（底空白统一
    /// 24，2026-12-20 高度扫查，原 16）已含在 scrollContentView
    /// fitting 里，量高不再加底安全区；extra 只作协议兼容，不叠加。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        // extra 确认不叠加（收口第 2 项逐个核）：底距 24 已含在
        // fitting 里，进场前 extra 再加即双计；协议参保留给
        // present() 统一传参，本页不取。
        BearySystemSheet.applyCachedFittingContentSize(
            for: self, cache: heightCache,
            contentKey: UIFont.preferredFont(forTextStyle: .body).pointSize * 100000 + CGFloat(rows.count * 10) + (nearbyLoading ? 1 : 0) + (locationDenied ? 2 : 0) + (gpsPlace == nil ? 0 : 4) + (showingNoDistrictNotice ? 8 : 0),
            segments: [BearySystemSheet.FittingSegment(scrollContentView)], includesBottomSafeArea: false
        )
    }

    // MARK: - 定位与附近拉取

    /// 打开即一次定位：取到坐标后逆地理编码出当前位置（卡片用）并拉附近地点；
    /// 被拒/失败时不弹权限框、不 toast，只把空态换成输入提示——搜框仍可用。
    /// 开关关了不发 GPS 请求（见 BearyAutoFetch.isLocationEnabled）：当前位置
    /// 卡片与附近列表都不出，只留搜索框（空态为“附近没有找到地点，输入搜索”）。
    private func startLocating() {
        // 定位被拒预览（开发者模式难触发）：强制被拒态，
        // 不发定位请求、不弹系统权限框；进页即消费。
        if BearyDevPreviewState.locationDeniedPreview {
            BearyDevPreviewState.locationDeniedPreview = false
            locationDenied = true
            nearbyLoading = false
            refreshList()
            return
        }
        guard BearyAutoFetch.isLocationEnabled else {
            nearbyLoading = false
            refreshList()
            return
        }
        nearbyLoading = true
        refreshList()
        // 选地点走精确模式（2026-12-11 定位不准修）：当前位置卡片与附近排序要准。
        BearyOneShotLocation.request(mode: .precise) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .coordinate(let latitude, let longitude, let accuracy):
                    let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                    self.userCoordinate = coordinate
                    self.userCoordinateAccuracy = accuracy
                    self.locationDenied = false
                    self.completer.region = MKCoordinateRegion(center: coordinate, latitudinalMeters: 5000, longitudinalMeters: 5000)
                    self.reverseGeocodeCurrentPlace()
                    self.fetchNearbyPlaces()
                case .denied:
                    self.locationDenied = true
                    self.nearbyLoading = false
                    self.refreshList()
                case .unavailable:
                    self.locationDenied = false
                    self.nearbyLoading = false
                    self.refreshList()
                }
            }
        }
    }

    /// 当前坐标逆地理编码出当前位置（卡片用）：只取地名与区级，不存坐标、不上传。
    private func reverseGeocodeCurrentPlace() {
        guard let coordinate = userCoordinate else { return }
        // 粗定位权限：常驻提示去设置开精确位置（此前只有编辑器 toast，
        // 面板里用户不知道为何位置是大概的）。
        if CLLocationManager().accuracyAuthorization == .reducedAccuracy {
            showNotice(text: NSLocalizedString("location.approximate_notice", comment: ""), spinning: false)
        }
        // 店名/POI → 小区＋栋号 → 街道门牌（BearyCurrentPlaceResolver）。
        BearyCurrentPlaceResolver.resolve(latitude: coordinate.latitude, longitude: coordinate.longitude, accuracy: userCoordinateAccuracy ?? -1) { [weak self] place in
            DispatchQueue.main.async {
                guard let self = self, let place else { return }
                self.gpsPlace = place
                self.refreshCurrentCard()
                // POI 可能已先回空：区名到了就补试一次兜底（见 tryNearbyFallback）。
                self.tryNearbyFallback()
            }
        }
    }

    /// 附近地点：MapKit 兴趣点请求（3 公里内），按距离排序取前 10；
    /// 失败即空列表，空态提示输入搜索，不弹失败态。
    /// POI 在住宅区常回空（国内兴趣点覆盖薄），搜索却能出附近地址：
    /// 空结果时按区名再搜一次本地搜索兜底（见 tryNearbyFallback），仍空才留空态。
    private func fetchNearbyPlaces() {
        guard let coordinate = userCoordinate else { return }
        nearbyGeneration += 1
        let generation = nearbyGeneration
        let region = MKCoordinateRegion(center: coordinate, latitudinalMeters: 3000, longitudinalMeters: 3000)
        let request = MKLocalPointsOfInterestRequest(coordinateRegion: region)
        MKLocalSearch(request: request).start { [weak self] response, _ in
            DispatchQueue.main.async {
                guard let self = self, self.nearbyGeneration == generation else { return }
                self.nearbyLoading = false
                let items = response?.mapItems ?? []
                let userLocation = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
                let sorted = items.filter { $0.name.nonBlank != nil }.sorted { a, b in
                    let da = userLocation.distance(from: CLLocation(latitude: a.placemark.coordinate.latitude, longitude: a.placemark.coordinate.longitude))
                    let db = userLocation.distance(from: CLLocation(latitude: b.placemark.coordinate.latitude, longitude: b.placemark.coordinate.longitude))
                    return da < db
                }
                self.nearbyItems = Array(sorted.prefix(10))
                self.refreshList()
                if self.nearbyItems.isEmpty {
                    self.tryNearbyFallback()
                }
            }
        }
    }

    /// 附近兜底：POI 空结果时按逆地理编码出的区名跑一次本地搜索（5 公里内、
    /// 按距离排序取前 10）。只试一次；逆地理编码还没回时等它回了再试（见
    /// reverseGeocodeCurrentPlace），区名也没有时不试、不编假数据。
    private func tryNearbyFallback() {
        guard !nearbyLoading, nearbyItems.isEmpty, !nearbyFallbackAttempted,
              let coordinate = userCoordinate,
              let district = gpsPlace?.district, !district.isEmpty else { return }
        nearbyFallbackAttempted = true
        nearbyGeneration += 1
        let generation = nearbyGeneration
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = district
        request.region = MKCoordinateRegion(center: coordinate, latitudinalMeters: 5000, longitudinalMeters: 5000)
        MKLocalSearch(request: request).start { [weak self] response, _ in
            DispatchQueue.main.async {
                guard let self = self, self.nearbyGeneration == generation else { return }
                let items = response?.mapItems ?? []
                let userLocation = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
                let sorted = items.filter { $0.name.nonBlank != nil }.sorted { a, b in
                    let da = userLocation.distance(from: CLLocation(latitude: a.placemark.coordinate.latitude, longitude: a.placemark.coordinate.longitude))
                    let db = userLocation.distance(from: CLLocation(latitude: b.placemark.coordinate.latitude, longitude: b.placemark.coordinate.longitude))
                    return da < db
                }
                self.nearbyItems = Array(sorted.prefix(10))
                self.refreshList()
            }
        }
    }

    // MARK: - 卡片与列表刷新

    /// 当前地点卡：有已选地点时显示它（带 × 可清除），无时显示当前位置
    /// （点按即选定，无 ×）；两者都没有时卡片隐藏、不占位。
    private func refreshCurrentCard() {
        defer {
            let name = currentNameLabel.text ?? ""
            let subline = currentSublineLabel.text ?? ""
            currentCard.accessibilityLabel = subline.isEmpty ? name : name + ", " + subline
            // 卡元素会吞清除钮，清除改挂自定义动作（已选地点态才有）。
            currentCard.accessibilityCustomActions = currentClearButton.isHidden ? nil : [
                UIAccessibilityCustomAction(
                    name: NSLocalizedString("location_picker.clear_accessibility", comment: "")) { [weak self] _ in
                    guard let self = self else { return false }
                    self.clearTapped()
                    return true
                },
            ]
        }
        if let current = currentLocation, !current.isEmpty {
            currentNameLabel.text = BearyLocationDisplay.dedupedAddressName(current.name.nonBlank ?? current.district.nonBlank ?? "")
            currentSublineLabel.text = currentSubline(for: current, isCurrentPosition: false)
            BearyMotion.setHidden(false, on: currentClearButton)
            currentNameTrailingToCard?.isActive = false
            currentNameTrailingToClear?.isActive = true
            BearyMotion.setHidden(false, on: currentCard)
        } else if let place = gpsPlace {
            currentNameLabel.text = BearyLocationDisplay.dedupedAddressName(place.name.nonBlank ?? place.district.nonBlank ?? "")
            currentSublineLabel.text = currentSubline(for: place, isCurrentPosition: true)
            BearyMotion.setHidden(true, on: currentClearButton)
            currentNameTrailingToCard?.isActive = true
            currentNameTrailingToClear?.isActive = false
            BearyMotion.setHidden(false, on: currentCard)
        } else {
            BearyMotion.setHidden(true, on: currentCard)
        }
        updatePreferredContentSize()
    }

    /// 卡片副行：当前位置卡为“当前位置 · 区域”；已选地点卡为“距离 · 区域”
    /// （无坐标时只剩区域）；两段都没有时副行留空、不编数据。
    private func currentSubline(for location: DiaryLocation, isCurrentPosition: Bool) -> String? {
        var parts: [String] = []
        if isCurrentPosition {
            parts.append(NSLocalizedString("location_picker.current_location", comment: ""))
        } else if let latitude = location.latitude, let longitude = location.longitude,
                  let user = userCoordinate {
            let distance = CLLocation(latitude: user.latitude, longitude: user.longitude).distance(from: CLLocation(latitude: latitude, longitude: longitude))
            parts.append(formattedDistance(distance))
        }
        if let district = location.district, !district.isEmpty {
            parts.append(district)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 距离文案：1 公里内按米取整，之外按公里保留 1 位小数。
    private func formattedDistance(_ distance: CLLocationDistance) -> String {
        if distance < 1000 {
            return String(format: NSLocalizedString("location_picker.distance_meters", comment: ""), Int(distance))
        }
        return String(format: NSLocalizedString("location_picker.distance_kilometers", comment: ""), distance / 1000)
    }

    /// 列表刷新：搜索态为手输行＋建议行（手输行恒在首位，搜不到也能按手输
    /// 地名选定）；浏览态为附近行，空时按定位态给空态文案（正在找／无权限／没找到）。
    private func refreshList() {
        let query = (searchField.text ?? "").trimmed
        if !query.isEmpty {
            rows = [.manual(query: query)] + searchCompletions.map { Row.completion($0) }
            emptyStateView.isHidden = true
            BearyMotion.setHidden(false, on: listTableView)
        } else {
            rows = nearbyItems.map { Row.nearby($0) }
            if rows.isEmpty {
                let emptyText: String
                if nearbyLoading {
                    emptyText = NSLocalizedString("location_picker.searching_nearby", comment: "")
                } else if locationDenied {
                    emptyText = NSLocalizedString("location_picker.empty.no_permission", comment: "")
                } else {
                    emptyText = NSLocalizedString("location_picker.empty.no_nearby", comment: "")
                }
                emptyStateView.configure(kind: .empty, title: emptyText, subtitle: nil, iconName: nil, actionTitle: nil)
                emptyStateView.isHidden = false
                BearyMotion.setHidden(true, on: listTableView)
            } else {
                emptyStateView.isHidden = true
                BearyMotion.setHidden(false, on: listTableView)
            }
        }
        BearyMotion.crossfade(listTableView) { self.listTableView.reloadData() }
        listTableView.isScrollEnabled = rows.count > Self.maxVisibleRows
        listAreaHeightConstraint?.constant = rows.isEmpty ? Self.rowHeight : CGFloat(min(rows.count, Self.maxVisibleRows)) * Self.rowHeight
        updatePreferredContentSize()
    }

    // MARK: - 确认态与提示（第 25 轮 27／30／31 项）

    /// 第 25 轮 31 项：进入“正在确认…”——提示行＋转圈示意已收到；
    /// 同 key 重复点按返回 false（调用方直接忽略），不同 key 允许 supersede 在途确认。
    private func beginConfirming(key: String) -> Bool {
        if isConfirming, confirmingKey == key { return false }
        isConfirming = true
        confirmingKey = key
        showingNoDistrictNotice = false
        showNotice(text: NSLocalizedString("location_picker.confirming", comment: ""), spinning: true)
        return true
    }

    /// 第 25 轮 31 项：确认回包落定／作废时退出确认态（转圈停、标志清零、提示行隐藏）。
    private func endConfirming() {
        isConfirming = false
        confirmingKey = nil
        hideNotice()
    }

    /// 第 25 轮 30 项：有区级直接落定；无区级不落定——提示行给“未识别区级，
    /// 公开后不显示地点，可再点一次重试”并播报，sheet 不收起、可再点一次重试；
    /// district 仍为 nil，不拿地名冒充区级，现有隐私规则不变。
    private func finishConfirmedLocation(name: String, district: String?, latitude: Double?, longitude: Double?) {
        guard !resolved else { return }
        guard let district = district else {
            isConfirming = false
            confirmingKey = nil
            showingNoDistrictNotice = true
            showNotice(text: NSLocalizedString("location_picker.no_district_notice", comment: ""), spinning: false)
            UIAccessibility.post(notification: .announcement, argument: NSLocalizedString("location_picker.no_district_announcement", comment: ""))
            return
        }
        select(DiaryLocation(name: name, district: district, latitude: latitude, longitude: longitude))
    }

    /// 提示行显示（确认中转圈、无区级只给文字）；显示后重算 sheet 高。
    private func showNotice(text: String, spinning: Bool) {
        noticeLabel.text = text
        if spinning {
            noticeSpinner.startAnimating()
        } else {
            noticeSpinner.stopAnimating()
        }
        BearyMotion.setHidden(false, on: noticeRow)
        updatePreferredContentSize()
    }

    /// 提示行隐藏（转圈停）；隐藏后重算 sheet 高。
    private func hideNotice() {
        noticeSpinner.stopAnimating()
        BearyMotion.setHidden(true, on: noticeRow)
        updatePreferredContentSize()
    }

    // MARK: - 选定与清除

    /// 点行选定：先关 sheet、关完再回调（与标签选择器同款顺序）。
    private func select(_ location: DiaryLocation) {
        guard !resolved else { return }
        resolved = true
        let handler = onSelect
        dismiss(animated: BearyMotion.animated(true)) { handler(location) }
    }

    @objc private func cardTapped() {
        if let current = currentLocation, !current.isEmpty {
            // 已是选定地点：点卡即收起，不改选择。
            dismiss(animated: BearyMotion.animated(true))
        } else if let place = gpsPlace {
            select(place)
        }
    }

    @objc private func clearTapped() {
        guard !resolved else { return }
        resolved = true
        let handler = onClear
        dismiss(animated: BearyMotion.animated(true)) { handler() }
    }

    /// 建议解析：点建议即按该建议的地点落定（名与区级取 placemark，
    /// 坐标随地点一起存）；第 25 轮 30 项：无区级不落定，提示后可再点一次重试。
    private func resolveCompletion(_ completion: MKLocalSearchCompletion) {
        // 第 25 轮 31 项：同一建议重复点按直接忽略（防重复提交）；点另一建议可 supersede 在途确认。
        guard beginConfirming(key: "suggestion:\(completion.title)|\(completion.subtitle)") else { return }
        searchGeneration += 1
        let generation = searchGeneration
        let request = MKLocalSearch.Request(completion: completion)
        MKLocalSearch(request: request).start { [weak self] response, _ in
            DispatchQueue.main.async {
                guard let self = self, self.searchGeneration == generation else { return }
                let item = response?.mapItems.first
                let name: String?
                let district: String?
                let coordinate: CLLocationCoordinate2D?
                if let placemark = item?.placemark {
                    name = BearyLocationDisplay.name(from: placemark)
                    district = BearyLocationDisplay.district(from: placemark)
                    coordinate = placemark.coordinate
                } else {
                    name = nil
                    district = nil
                    coordinate = nil
                }
                self.endConfirming()
                // 第 25 轮 30 项：无区级不直接落定，提示并允许重试；
                // 有区级时点建议即直接定位：不等头部确认钮，调用方直接落定该地点。
                self.finishConfirmedLocation(
                    name: name ?? BearyLocationDisplay.dedupedAddressName(completion.title),
                    district: district,
                    latitude: coordinate?.latitude,
                    longitude: coordinate?.longitude
                )
            }
        }
    }

    /// 手输确认：搜索框回车即按手输地名选定（旧气泡的手动输入口径）——
    /// 先按关键字解一处地点取区级与坐标；第 25 轮 30 项：解不到区级不落定，
    /// 提示后可再点一次重试。
    private func confirmManual(_ query: String) {
        // 第 25 轮 31 项：同文本重复确认直接忽略（防重复提交）；改词后是新确认。
        guard beginConfirming(key: "manual:\(query)") else { return }
        searchGeneration += 1
        let generation = searchGeneration
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let coordinate = userCoordinate {
            request.region = MKCoordinateRegion(center: coordinate, latitudinalMeters: 5000, longitudinalMeters: 5000)
        }
        MKLocalSearch(request: request).start { [weak self] response, _ in
            DispatchQueue.main.async {
                guard let self = self, self.searchGeneration == generation else { return }
                let item = response?.mapItems.first
                // district(from:) 本就回 String?：map 会包成 String??，须用 flatMap 拍平。
                let district = item.flatMap { BearyLocationDisplay.district(from: $0.placemark) }
                let coordinate = item?.placemark.coordinate
                self.endConfirming()
                // 第 25 轮 30 项：无区级不直接落定，提示并允许重试（见 finishConfirmedLocation）。
                self.finishConfirmedLocation(name: query, district: district, latitude: coordinate?.latitude, longitude: coordinate?.longitude)
            }
        }
    }

    @objc private func searchTextChanged() {
        let query = (searchField.text ?? "").trimmed
        // 第 25 轮 27 项：改词即新操作——在途确认／解析一律过期作废（代次 +1），
        // 旧无区级提示与确认态不再显示；清空时一并清空 completer 查询片段，
        // 旧建议回包不再到达。
        searchGeneration += 1
        if isConfirming || showingNoDistrictNotice {
            isConfirming = false
            confirmingKey = nil
            showingNoDistrictNotice = false
            hideNotice()
        }
        if query.isEmpty {
            searchCompletions = []
            completer.queryFragment = ""
            refreshList()
            return
        }
        completer.queryFragment = query
        refreshList()
    }
}

extension BearyLocationPickerViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "BearyLocationPickerCell") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "BearyLocationPickerCell")
        let row = rows[indexPath.row]
        switch row {
        case .manual(let query):
            cell.textLabel?.text = String(format: NSLocalizedString("location_picker.use_query_as_place", comment: ""), query)
            cell.detailTextLabel?.text = nil
            cell.accessibilityLabel = String(format: NSLocalizedString("location_picker.use_query_as_place", comment: ""), query)
        case .completion(let completion):
            cell.textLabel?.text = completion.title.nonBlank ?? completion.subtitle.nonBlank
            cell.detailTextLabel?.text = completion.title.nonBlank == nil ? nil : completion.subtitle.nonBlank
            cell.accessibilityLabel = [completion.title.nonBlank, completion.subtitle.nonBlank].compactMap { $0 }.joined(separator: "，")
        case .nearby(let item):
            cell.textLabel?.text = item.name.nonBlank
            var parts: [String] = []
            if let user = userCoordinate {
                let distance = CLLocation(latitude: user.latitude, longitude: user.longitude).distance(from: CLLocation(latitude: item.placemark.coordinate.latitude, longitude: item.placemark.coordinate.longitude))
                parts.append(formattedDistance(distance))
            }
            if let district = BearyLocationDisplay.district(from: item.placemark), !district.isEmpty {
                parts.append(district)
            }
            let subline = parts.isEmpty ? nil : parts.joined(separator: " · ")
            cell.detailTextLabel?.text = subline
            cell.accessibilityLabel = [item.name.nonBlank, subline].compactMap { $0 }.joined(separator: "，")
        }
        cell.textLabel?.font = BearyDynamicType.titleBoldFont()
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.textLabel?.textColor = BearyColors.ink
        cell.textLabel?.numberOfLines = 1
        cell.textLabel?.lineBreakMode = .byTruncatingTail
        cell.detailTextLabel?.font = BearyDynamicType.secondaryFont()
        cell.detailTextLabel?.textColor = BearyColors.gray
        cell.detailTextLabel?.numberOfLines = 1
        cell.detailTextLabel?.lineBreakMode = .byTruncatingTail
        cell.backgroundColor = .clear
        cell.selectionStyle = .none
        return cell
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        guard indexPath.row < rows.count else { return }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    /// 分页行直显（补修组 D）：本表行全是 BearyEntranceConfig 分页档，
    /// 分页取消错峰不只是零延迟——滚动新滚入的行、搜索逐字刷新的
    /// 建议行都不再逐行淡入上移，willDisplay 只落终值（顺带清掉
    /// 复用 cell 可能残留的 alpha/transform）。整表刷新已有
    /// refreshList 的 crossfade 覆盖入场，不叠第二层动画。
    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        cell.alpha = 1
        cell.transform = .identity
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        switch rows[indexPath.row] {
        case .manual(let query):
            confirmManual(query)
        case .completion(let completion):
            resolveCompletion(completion)
        case .nearby(let item):
            let name = BearyLocationDisplay.name(from: item.placemark)
            let district = BearyLocationDisplay.district(from: item.placemark)
            let coordinate = item.placemark.coordinate
            let location = DiaryLocation(name: name, district: district, latitude: coordinate.latitude, longitude: coordinate.longitude)
            select(location)
        }
    }
}

extension BearyLocationPickerViewController: UITextFieldDelegate {

    /// 键盘 Return（.search）走手输确认同款路径。
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let query = (textField.text ?? "").trimmed
        guard !query.isEmpty else { return false }
        confirmManual(query)
        return false
    }
}

extension BearyLocationPickerViewController: MKLocalSearchCompleterDelegate {

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        searchCompletions = completer.results
        refreshList()
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        searchCompletions = []
        refreshList()
    }
}

extension BearyLocationPickerViewController: UIGestureRecognizerDelegate {

    /// 卡片点按不抢 × 钮的触摸（× 自有清除回调）。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let touched = touch.view, touched.isDescendant(of: currentClearButton) {
            return false
        }
        return true
    }
}
