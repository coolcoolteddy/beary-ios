import UIKit

// ===== 景深背景选择页（底部弹窗，2026-11-30，Li 定）=====
// 入口：本人页点封面带 → 选择框「图库／景深背景」→ 本页；他人页不进。
// 底部 sheet（BearySystemSheet）：抓手下滑／点外面关闭，无 ×、无「取消」；
// 高度贴内容。单张大预览卡＋缩略图行切换，左右滑 1:1 跟手；每张用真的视图
// 做实时预览，动画只在当前卡开、滑走关（与个人页 header 同款省电口径）；
// 页只留当前±1 在内存里，其余拆掉。卡上只放干净的主题图，不叠头像名字
// （2026-11-30 Li 纠正；背景个人页自己的头像名字不动）。
// 拥有口径（Plus 上线后）：Plus 拥有全部非默认款（含六张封面）；非 Plus 款卡上挂「Plus 专属」
// 角标、预览照常看，点 CTA 进 Plus 页（入口③）、不应用；默认档人人可回；
// 1.0 真全藏（2026-12-09 Li 定）：选择器只显示默认款，其余 15 款不显示、
// 不留角标与占位（见 themesValue）；恢复时只改 themesValue 这一处。
// 当前档点 CTA 直接关闭。节日款带「节日限定」标记。
// 深色压暗与 header 同值（黑遮罩 0.35，封面款不压）；减动效沿用包内 freeze。

final class BearyDepthBackgroundViewController: UIViewController, BearySystemSheetSizing {

    typealias Theme = BearyProfileViewController.FestivalTheme

    private let currentThemeValue: Theme
    /// 第十一轮 04：会员资格是可变快照，不再是 init 定值——Plus 可能在外层
    /// Plus 页→邀请页拿到，init 时的值会过期；回前台时重读（见 refreshPlusStatus）。
    private var isPlusValue: Bool
    /// 点按回调带上选择页最新已知 Plus 态，供个人页应用时再次验证权限
    ///（第十一轮 04：只认个人页 profile.plus 会把刚到账的 Plus 挡在门外）。
    private let onPickValue: (Theme, Bool) -> Bool
    /// 首次出现不拉 /me：值刚从个人页 profile.plus 传来；之后每次回前台再重读。
    private var hasAppearedOnce = false
    /// 审计四轮第 6 项：会员状态请求的代次——viewWillAppear 每次回前台都发
    /// 一次 /me，旧回包乱序到达会覆盖新状态；只认最新一次请求的回包。
    private var plusStatusRequestSequence = 0
    /// 滑动中：拖动开始先关全部动效，停稳后才给当前页开（与旧列表页同款口径）。
    private var isScrollingPreviews = false
    /// Plus 页的 EdgeDismiss 强持有（仅窄屏全屏路用，见 presentPlusPage）。
    private var plusPageEdgeDismiss: BearyEdgeDismissController?

    /// 选择器显示的主题：1.0 真全藏（2026-12-09 Li 定）只显示默认款，其余 15 款
    /// 不显示、不留角标与占位；Plus 上线后（hidePlusForLaunch 关）恢复 16 款。
    /// 锁定态判定（isCurrentThemeLocked／角标／解锁 CTA）随列表走，单默认款时恒不锁定。
    private var themesValue: [Theme] {
        BearyPlusGate.hidePlusForLaunch
            ? [.none]
            : [.none, .halloween, .spring, .china, .usa, .japan, .germany, .canada, .korea, .qixi, .christmas, .newyear, .easter, .lantern, .midautumn, .muertos]
    }

    /// 当前页下标（init 时按当前主题定位）。
    private var currentIndex = 0
    /// 已建好的预览页（只留当前±1）。
    private var pages: [Int: BearyDepthBackgroundPage] = [:]
    /// 上一次布局的页宽；变了才重算页帧与偏移（转屏／分屏时用）。
    private var lastPageWidth: CGFloat = 0
    private var thumbButtons: [UIButton] = []
    private var thumbPosterCache: [ProfileCoverTheme: UIImage] = [:]
    /// CTA 皇冠图尺寸约束（只在锁定态挂图时激活；无图时不占位）。
    private var crownImageSizeConstraints: [NSLayoutConstraint] = []

    init(currentTheme: Theme, isPlus: Bool, onPick: @escaping (Theme, Bool) -> Bool) {
        self.currentThemeValue = currentTheme
        self.isPlusValue = isPlus
        self.onPickValue = onPick
        super.init(nibName: nil, bundle: nil)
        self.currentIndex = themesValue.firstIndex(of: currentTheme) ?? 0
    }

    required init?(coder: NSCoder) {
        return nil
    }

    // MARK: - 视图

    private let contentScrollView: UIScrollView = {
        let scrollValue = UIScrollView()
        scrollValue.translatesAutoresizingMaskIntoConstraints = false
        scrollValue.showsVerticalScrollIndicator = false
        scrollValue.showsHorizontalScrollIndicator = false
        scrollValue.contentInsetAdjustmentBehavior = .never
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollValue.delaysContentTouches = false
        return scrollValue
    }()

    private let contentStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = BearySpace.md
        stackValue.alignment = .fill
        return stackValue
    }()

    private let titleLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.pageTitleFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.ink
        labelValue.textAlignment = .center
        labelValue.text = NSLocalizedString("depth_picker.title", comment: "")
        return labelValue
    }()

    /// 预览卡容器（圆角＋裁剪；卡本身不叠头像名字，只放干净的主题图）。
    private let cardContainer: UIView = {
        let viewValue = UIView()
        viewValue.translatesAutoresizingMaskIntoConstraints = false
        viewValue.clipsToBounds = true
        viewValue.layer.cornerRadius = BearyCorners.single
        viewValue.backgroundColor = BearyColors.surface2
        return viewValue
    }()

    private lazy var pagingScrollView: UIScrollView = {
        let scrollValue = UIScrollView()
        scrollValue.translatesAutoresizingMaskIntoConstraints = false
        scrollValue.isPagingEnabled = true
        scrollValue.showsHorizontalScrollIndicator = false
        scrollValue.showsVerticalScrollIndicator = false
        scrollValue.contentInsetAdjustmentBehavior = .never
        scrollValue.backgroundColor = BearyColors.surface2
        scrollValue.delegate = self
        scrollValue.clipsToBounds = true
        return scrollValue
    }()

    /// 卡上「Plus 专属」角标（白底 pill＋锁＋深橙字；只在锁定款出现）。
    private let plusBadgeView: UIView = {
        let viewValue = UIView()
        viewValue.translatesAutoresizingMaskIntoConstraints = false
        viewValue.backgroundColor = .white
        viewValue.isUserInteractionEnabled = false
        return viewValue
    }()

    private let plusBadgeStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = BearySpace.xs
        stackValue.alignment = .center
        stackValue.isUserInteractionEnabled = false
        return stackValue
    }()

    private let plusBadgeLockImageView: UIImageView = {
        let imageValue = UIImageView()
        imageValue.translatesAutoresizingMaskIntoConstraints = false
        imageValue.image = BearyIconImages.image(named: "icon_lock", pointSize: 12)
        // H-02：Plus 专属角标锁标走 deepOrangeText（橙字白底仅 2.20:1）。
        imageValue.tintColor = BearyColors.deepOrangeText
        imageValue.contentMode = .scaleAspectFit
        return imageValue
    }()

    private let plusBadgeLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.buttonSmallFont()
        labelValue.adjustsFontForContentSizeCategory = true
        // H-02：Plus 专属角标文字走 deepOrangeText（橙字白底仅 2.20:1）。
        labelValue.textColor = BearyColors.deepOrangeText
        labelValue.text = NSLocalizedString("depth_picker.plus_only", comment: "")
        return labelValue
    }()

    private let nameRow: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = BearySpace.sm
        stackValue.alignment = .center
        return stackValue
    }()

    private let nameLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.cardTitleFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.ink
        return labelValue
    }()

    private let hintLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.secondaryFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.textAlignment = .right
        // 提示贴右：名字占剩余宽、过长时截断，提示不被挤走。
        labelValue.setContentHuggingPriority(.required, for: .horizontal)
        return labelValue
    }()

    private lazy var thumbnailScrollView: UIScrollView = {
        let scrollValue = UIScrollView()
        scrollValue.translatesAutoresizingMaskIntoConstraints = false
        scrollValue.showsHorizontalScrollIndicator = false
        scrollValue.showsVerticalScrollIndicator = false
        scrollValue.contentInsetAdjustmentBehavior = .never
        return scrollValue
    }()

    private let thumbnailStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .horizontal
        stackValue.spacing = BearySpace.sm
        stackValue.alignment = .center
        return stackValue
    }()

    private lazy var applyButton: UIButton = {
        let buttonValue = UIButton(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.layer.cornerRadius = BearyCorners.single
        buttonValue.titleLabel?.font = BearyDynamicType.buttonFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.addTarget(self, action: #selector(applyButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    private let noteLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.captionFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.textAlignment = .center
        labelValue.numberOfLines = 0
        labelValue.text = NSLocalizedString("depth_picker.plus_note", comment: "")
        return labelValue
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        view.addSubview(contentScrollView)
        contentScrollView.addSubview(contentStack)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(cardContainer)
        cardContainer.addSubview(pagingScrollView)
        cardContainer.addSubview(plusBadgeView)
        plusBadgeView.addSubview(plusBadgeStack)
        plusBadgeStack.addArrangedSubview(plusBadgeLockImageView)
        plusBadgeStack.addArrangedSubview(plusBadgeLabel)
        nameRow.addArrangedSubview(nameLabel)
        nameRow.addArrangedSubview(hintLabel)
        contentStack.addArrangedSubview(nameRow)
        contentStack.addArrangedSubview(thumbnailScrollView)
        thumbnailScrollView.addSubview(thumbnailStack)
        contentStack.addArrangedSubview(applyButton)
        contentStack.addArrangedSubview(noteLabel)
        // 1.0 上线总开关：15 款全放开，“Plus 专属”说明行不显示。
        noteLabel.isHidden = BearyPlusGate.hidePlusForLaunch
        contentStack.setCustomSpacing(BearySpace.lg, after: thumbnailScrollView)
        for (index, theme) in themesValue.enumerated() {
            let thumb = makeThumbnail(for: theme, index: index)
            thumbnailStack.addArrangedSubview(thumb)
            thumbButtons.append(thumb)
        }
        // 内容列：宽 = 屏宽 − 32（BearySystemSheet 在宽屏时已把 sheet 宽压到 600，
        // 故这里不再另设 600 上限）；顶留白给系统抓手（抓手区 10＋4，再空 12）。
        let stackWidth = contentStack.widthAnchor.constraint(equalTo: contentScrollView.frameLayoutGuide.widthAnchor, constant: -BearySpace.lg * 2)
        NSLayoutConstraint.activate([
            contentScrollView.topAnchor.constraint(equalTo: view.topAnchor),
            contentScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            contentStack.topAnchor.constraint(equalTo: contentScrollView.contentLayoutGuide.topAnchor, constant: BearySheetChrome.grabberTop + BearySheetChrome.grabberHeight + BearySpace.md),
            contentStack.centerXAnchor.constraint(equalTo: contentScrollView.frameLayoutGuide.centerXAnchor),
            stackWidth,
            contentStack.bottomAnchor.constraint(equalTo: contentScrollView.contentLayoutGuide.bottomAnchor),
            pagingScrollView.topAnchor.constraint(equalTo: cardContainer.topAnchor),
            pagingScrollView.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor),
            pagingScrollView.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor),
            pagingScrollView.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor),
            // 预览卡比例与批准预览一致（370×178）。
            pagingScrollView.heightAnchor.constraint(equalTo: pagingScrollView.widthAnchor, multiplier: 178.0 / 370.0),
            plusBadgeView.topAnchor.constraint(equalTo: cardContainer.topAnchor, constant: BearySpace.md),
            plusBadgeView.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -BearySpace.md),
            plusBadgeView.heightAnchor.constraint(equalToConstant: 22),
            plusBadgeStack.topAnchor.constraint(equalTo: plusBadgeView.topAnchor),
            plusBadgeStack.leadingAnchor.constraint(equalTo: plusBadgeView.leadingAnchor, constant: BearySpace.sm),
            plusBadgeStack.trailingAnchor.constraint(equalTo: plusBadgeView.trailingAnchor, constant: -BearySpace.sm),
            plusBadgeStack.bottomAnchor.constraint(equalTo: plusBadgeView.bottomAnchor),
            thumbnailStack.topAnchor.constraint(equalTo: thumbnailScrollView.contentLayoutGuide.topAnchor),
            thumbnailStack.leadingAnchor.constraint(equalTo: thumbnailScrollView.contentLayoutGuide.leadingAnchor),
            thumbnailStack.trailingAnchor.constraint(equalTo: thumbnailScrollView.contentLayoutGuide.trailingAnchor),
            thumbnailStack.bottomAnchor.constraint(equalTo: thumbnailScrollView.contentLayoutGuide.bottomAnchor),
            thumbnailStack.heightAnchor.constraint(equalTo: thumbnailScrollView.frameLayoutGuide.heightAnchor),
            thumbnailScrollView.heightAnchor.constraint(equalToConstant: 44),
            applyButton.heightAnchor.constraint(equalToConstant: 52),
        ])
        // 进页预热：只解当前已应用主题（个人页封面已在用，多半已缓存）；
        // 其余页由滑动按需建页，不再十六张一次全幅解码
        //（第十轮 01：六张约 113 MiB，画质不降、只改加载时机＋内存预算）。
        if let currentCoverTheme = currentThemeValue.coverTheme {
            ProfileCoverView.prewarmBackdrops(for: [currentCoverTheme])
        }
        updateChrome()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutPages()
        // 角标 pill 半高圆角（height/2 表达式，不写字面量）。
        if plusBadgeView.bounds.height > 0 {
            plusBadgeView.layer.cornerRadius = plusBadgeView.bounds.height / 2
        }
        updatePreferredContentSize()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshPlusStatus()
        ensurePagesAroundCurrent()
        updatePageAnimations()
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高；宽/字号档变化时跟帧补齐。
    /// extraBottomInset 只在进场前（未进窗口、安全区为 0）用调用方的安全区补齐。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let width = view.bounds.width > 0 ? view.bounds.width : bearyFallbackWidth(for: view)
        let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        let contentHeight = contentStack.systemLayoutSizeFitting(target, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        let height = contentHeight + BearySystemSheet.contentBottomPadding + view.safeAreaInsets.bottom + extraBottomInset
        let preferred = CGSize(width: width, height: height)
        if preferredContentSize != preferred {
            preferredContentSize = preferred
            BearySystemSheet.refreshDetentsIfNeeded(for: self)
        }
    }

    /// 第十一轮 04：回前台重读会员资格——Plus 可能在外层 Plus 页→邀请页
    /// 拿到（邀请绑定成功即发 Plus），init 时的快照会过期。首次出现不拉
    ///（值刚从个人页 profile.plus 传来）；之后每次回前台拉一次 /me。
    /// 取态收口：拉取走 SessionManager.refreshPlusStatus（在途合并，不另发 /me）。
    /// 失败静默保留旧值，不弹 toast、不把人判成非 Plus；/me 未下发 plus
    /// 与 plusUntil（均 nil、未确认）时同样保留旧值。只在值真的变了时才刷新状态与底栏。
    /// 审计四轮第 6 项：发起时记下账号与请求序号，回调先校验——已有更新的
    /// 请求发出、或发起后已切号、或 /me 回包的账号与发起账号不符时，过期
    /// 回包直接丢弃，不写 isPlusValue。
    private func refreshPlusStatus() {
        guard hasAppearedOnce else { hasAppearedOnce = true; return }
        plusStatusRequestSequence += 1
        let sequence = plusStatusRequestSequence
        let accountId = BearyDraftStore.currentAccountId
        SessionManager.shared.refreshPlusStatus { [weak self] plus, user in
            DispatchQueue.main.async {
                guard let self else { return }
                guard sequence == self.plusStatusRequestSequence else { return }
                guard BearyDraftStore.currentAccountId == accountId else { return }
                guard let plus = plus, user?.plus != nil else { return }
                if let userId = user?.id, let accountId, userId != accountId { return }
                guard plus != self.isPlusValue else { return }
                self.isPlusValue = plus
                self.updateChrome()
            }
        }
    }

    /// 资格变化时只刷新当前页的状态文字与按钮：不重建预览视图、不重读图；
    /// 滑动位置不动。
    private func refreshVisibleLockStates() {
        updateChrome()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        for page in pages.values {
            page.setAnimationEnabled(false)
        }
    }

    /// VoiceOver 双指 scrub（无障碍退出手势）：系统 sheet 下滑关闭同口径。
    /// 本 Sheet 无未保存草稿与在途操作（点选即时回调 onPick、由调用方关闭），
    /// 故无需另设“未保存/操作在途”门控。
    override func accessibilityPerformEscape() -> Bool {
        dismiss(animated: BearyMotion.animated(true))
        return true
    }

    // MARK: - 分页

    /// 页宽变了才重算页帧与偏移（转屏／分屏时用）；平时布局不碰偏移，免得
    /// 打断正在跑的滑动动画。
    private func layoutPages() {
        let pageWidth = pagingScrollView.bounds.width
        let pageHeight = pagingScrollView.bounds.height
        guard pageWidth > 0, pageHeight > 0 else { return }
        let widthChanged = abs(pageWidth - lastPageWidth) > 0.5
        pagingScrollView.contentSize = CGSize(width: pageWidth * CGFloat(themesValue.count), height: pageHeight)
        for (index, page) in pages {
            page.frame = CGRect(x: CGFloat(index) * pageWidth, y: 0, width: pageWidth, height: pageHeight)
        }
        if widthChanged {
            lastPageWidth = pageWidth
            pagingScrollView.contentOffset = CGPoint(x: CGFloat(currentIndex) * pageWidth, y: 0)
        }
        ensurePagesAroundCurrent()
    }

    /// 只留当前±1 页在内存里：建缺的、拆远的；动效只给当前页（滑动中全关）。
    private func ensurePagesAroundCurrent() {
        let pageWidth = pagingScrollView.bounds.width
        let pageHeight = pagingScrollView.bounds.height
        guard pageWidth > 0, pageHeight > 0 else { return }
        let wanted = Set([currentIndex - 1, currentIndex, currentIndex + 1].filter { $0 >= 0 && $0 < themesValue.count })
        for index in wanted where pages[index] == nil {
            let page = BearyDepthBackgroundPage(theme: themesValue[index])
            page.frame = CGRect(x: CGFloat(index) * pageWidth, y: 0, width: pageWidth, height: pageHeight)
            pagingScrollView.addSubview(page)
            pages[index] = page
        }
        for (index, page) in pages where !wanted.contains(index) {
            page.setAnimationEnabled(false)
            page.removeFromSuperview()
            pages.removeValue(forKey: index)
        }
        updatePageAnimations()
    }

    private func updatePageAnimations() {
        for (index, page) in pages {
            page.setAnimationEnabled(!isScrollingPreviews && index == currentIndex)
        }
    }

    /// 停稳后落到最近的页：换页则建新邻页、暖邻页底图、刷新底部状态。
    private func settleToNearestPage() {
        let pageWidth = pagingScrollView.bounds.width
        guard pageWidth > 0 else { return }
        let raw = pagingScrollView.contentOffset.x / pageWidth
        let index = max(0, min(themesValue.count - 1, Int(raw.rounded())))
        isScrollingPreviews = false
        if index != currentIndex {
            currentIndex = index
            ensurePagesAroundCurrent()
            prewarmNeighbors()
        }
        updatePageAnimations()
        updateChrome()
    }

    /// 邻页底图先在后台解码（只暖封面款；节日款／默认档不走此缓存）。
    private func prewarmNeighbors() {
        let coverThemes = [currentIndex - 1, currentIndex, currentIndex + 1]
            .filter { $0 >= 0 && $0 < themesValue.count }
            .compactMap { themesValue[$0].coverTheme }
        if !coverThemes.isEmpty { ProfileCoverView.prewarmBackdrops(for: coverThemes) }
    }

    private func goToPage(_ index: Int, animated: Bool) {
        let clamped = max(0, min(themesValue.count - 1, index))
        let pageWidth = pagingScrollView.bounds.width
        guard pageWidth > 0 else { return }
        guard clamped != currentIndex else {
            updateChrome()
            return
        }
        isScrollingPreviews = true
        updatePageAnimations()
        let shouldAnimate = animated && BearyMotion.animated(true)
        pagingScrollView.setContentOffset(CGPoint(x: CGFloat(clamped) * pageWidth, y: 0), animated: shouldAnimate)
        if !shouldAnimate {
            settleToNearestPage()
        }
    }

    // MARK: - 底部状态

    /// 名字右侧提示：当前档“已应用”、锁定档“预览可看 · 开通后应用”、
    /// 节日款“节日限定”、其余不显示。
    private func stateForTheme(_ theme: Theme) -> (text: String?, color: UIColor) {
        if theme == currentThemeValue {
            return (NSLocalizedString("depth_picker.applied", comment: ""), BearyColors.gray)
        }
        if theme != .none && !isPlusValue {
            return (NSLocalizedString("depth_picker.preview_hint", comment: ""), BearyColors.gray)
        }
        if theme.isFestivalTheme {
            return (NSLocalizedString("depth_picker.festival_limited", comment: ""), BearyColors.orange)
        }
        return (nil, BearyColors.gray)
    }

    /// 当前主题是否锁定（非默认款且非 Plus）：卡上角标与 CTA 锁定态共用此判定。
    private var isCurrentThemeLocked: Bool {
        let theme = themesValue[currentIndex]
        return theme != .none && !isPlusValue
    }

    /// 名字／提示／角标／缩略图选中态／CTA，一处刷新。
    private func updateChrome() {
        let theme = themesValue[currentIndex]
        nameLabel.text = theme.title
        let state = stateForTheme(theme)
        hintLabel.text = state.text
        hintLabel.textColor = state.color
        plusBadgeView.isHidden = !isCurrentThemeLocked
        if theme == currentThemeValue {
            // 已应用态：按钮只写动作、不写状态（B3），标题保持「应用这张封面」并禁用，状态只留名字右侧提示。
            // .custom 禁用后不自动置灰：背景与标题色随 isEnabled 一起换成置灰值。
            setApplyButton(titleKey: "depth_picker.apply_cover", enabled: false, background: BearyColors.disabledCTAButtonBackground, titleColor: BearyColors.disabledCTAButtonText, bordered: false, crown: false)
        } else if isCurrentThemeLocked {
            setApplyButton(titleKey: "depth_picker.unlock_cta", enabled: true, background: .white, titleColor: BearyColors.ink, bordered: true, crown: true)
        } else {
            setApplyButton(titleKey: "depth_picker.apply_cover", enabled: true, background: BearyColors.orange, titleColor: .white, bordered: false, crown: false)
        }
        for (index, button) in thumbButtons.enumerated() {
            let selected = index == currentIndex
            button.layer.borderWidth = selected ? 2 : 0
            button.layer.borderColor = BearyColors.orange.cgColor
            button.alpha = selected ? 1 : 0.6
        }
        if currentIndex < thumbButtons.count {
            let thumb = thumbButtons[currentIndex]
            thumbnailScrollView.scrollRectToVisible(thumb.frame.insetBy(dx: -12, dy: 0), animated: BearyMotion.animated(true))
        }
        for (index, page) in pages {
            let pageTheme = themesValue[index]
            let pageState = stateForTheme(pageTheme)
            page.accessibilityLabel = pageState.text.map { "\(pageTheme.title)，\($0)" } ?? pageTheme.title
        }
    }

    /// CTA 四态一处配：标题（catalog key）、可用态、底色、字色、白底描边、皇冠图。
    private func setApplyButton(titleKey: String, enabled: Bool, background: UIColor, titleColor: UIColor, bordered: Bool, crown: Bool) {
        applyButton.setTitle(NSLocalizedString(titleKey, comment: ""), for: .normal)
        applyButton.isEnabled = enabled
        applyButton.backgroundColor = background
        applyButton.setTitleColor(titleColor, for: .normal)
        applyButton.layer.borderWidth = bordered ? 1.5 : 0
        applyButton.layer.borderColor = BearyColors.ink.cgColor
        if crown {
            if applyButton.image(for: .normal) == nil {
                applyButton.setImage(UIImage(named: "crown")?.withRenderingMode(.alwaysOriginal), for: .normal)
            }
            if crownImageSizeConstraints.isEmpty, let imageView = applyButton.imageView {
                let width = imageView.widthAnchor.constraint(equalToConstant: 18)
                let height = imageView.heightAnchor.constraint(equalToConstant: 18)
                crownImageSizeConstraints = [width, height]
                NSLayoutConstraint.activate(crownImageSizeConstraints)
            }
            NSLayoutConstraint.activate(crownImageSizeConstraints)
            applyButton.imageEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: BearySpace.xs)
            applyButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.xs, bottom: 0, right: 0)
        } else {
            applyButton.setImage(nil, for: .normal)
            NSLayoutConstraint.deactivate(crownImageSizeConstraints)
            applyButton.imageEdgeInsets = .zero
            applyButton.titleEdgeInsets = .zero
        }
    }

    @objc private func applyButtonTapped() {
        let theme = themesValue[currentIndex]
        // 当前档按钮已禁用（见 updateChrome），点不到这里；留作兜底，万一点到也只关闭、不重走门控。
        if theme == currentThemeValue {
            dismiss(animated: BearyMotion.animated(true), completion: nil)
            return
        }
        // 锁定档点按：1.0 上线期只弹 coming-soon toast，本页停留；Plus 上线后
        // 进 Plus 页。门控 toast 仍留编辑资料页的 handleDepthThemePicked 作兜底。
        if theme != .none && !isPlusValue {
            BearyPlusGate.requirePlus(user: SessionManager.shared.currentUser, in: view, fallback: { [weak self] in
                self?.presentPlusPage()
            })
            return
        }
        // 门控／加载失败时个人页已弹 toast，本页停留；应用成功才关闭回个人页看效果。
        // 应用时带上本页最新已知 Plus 态再验一次权限（第十一轮 04）。
        if onPickValue(theme, isPlusValue) {
            dismiss(animated: BearyMotion.animated(true), completion: nil)
        }
    }

    @objc private func thumbnailTapped(_ sender: UIButton) {
        goToPage(sender.tag, animated: true)
    }

    /// Plus 页入口③：锁定款点按进 Plus 页。呈现口径与本页同款（窄屏全屏＋左边缘
    /// 右滑，宽屏默认呈现）；锁定款只在非 Plus 时出现，故此处恒为未开通态。
    private func presentPlusPage() {
        guard !BearyPlusGate.hidePlusForLaunch else { return }
        guard presentedViewController == nil else { return }
        let page = BearyPlusPageViewController(isPlus: isPlusValue)
        if traitCollection.horizontalSizeClass == .compact {
            page.modalPresentationStyle = .fullScreen
            let edgeDismiss = BearyEdgeDismissController()
            edgeDismiss.attach(to: page)
            page.transitioningDelegate = edgeDismiss
            plusPageEdgeDismiss = edgeDismiss
        }
        present(page, animated: BearyMotion.animated(true))
    }

    // MARK: - 缩略图

    private func makeThumbnail(for theme: Theme, index: Int) -> UIButton {
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.backgroundColor = BearyColors.surface2
        button.layer.cornerRadius = 8
        button.clipsToBounds = true
        button.tag = index
        button.accessibilityLabel = theme.title
        button.addTarget(self, action: #selector(thumbnailTapped(_:)), for: .touchUpInside)
        button.bearyAddPressFeedback()
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 52),
            button.heightAnchor.constraint(equalToConstant: 40),
        ])
        if let coverTheme = theme.coverTheme, let image = posterImage(for: coverTheme) {
            let imageView = UIImageView(image: image)
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.isUserInteractionEnabled = false
            button.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.topAnchor.constraint(equalTo: button.topAnchor),
                imageView.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                imageView.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            ])
        } else if let wallpaperTheme = theme.wallpaperTheme {
            do {
                let preview = try BearyFestivalWallpaperView(theme: wallpaperTheme)
                preview.translatesAutoresizingMaskIntoConstraints = false
                preview.isUserInteractionEnabled = false
                preview.isAnimationEnabled = false
                button.addSubview(preview)
                NSLayoutConstraint.activate([
                    preview.topAnchor.constraint(equalTo: button.topAnchor),
                    preview.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                    preview.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                    preview.bottomAnchor.constraint(equalTo: button.bottomAnchor),
                ])
            } catch {
                // 预览起不来不拦点按：缩略图只留底色，点按仍走应用流程。
            }
        }
        return button
    }

    /// 缩略图用海报原图（只建对象不解码；52×40 小图，解码量可忽略）。
    private func posterImage(for coverTheme: ProfileCoverTheme) -> UIImage? {
        if let cached = thumbPosterCache[coverTheme] {
            return cached
        }
        guard let url = Bundle.main.url(forResource: coverTheme.rawValue + "-poster", withExtension: "png") else { return nil }
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        thumbPosterCache[coverTheme] = image
        return image
    }
}

extension BearyDepthBackgroundViewController: UIScrollViewDelegate {

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView == pagingScrollView else { return }
        isScrollingPreviews = true
        updatePageAnimations()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView == pagingScrollView else { return }
        if !decelerate { settleToNearestPage() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView == pagingScrollView else { return }
        settleToNearestPage()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard scrollView == pagingScrollView else { return }
        settleToNearestPage()
    }
}

/// 节日款：除默认与六地封面之外的九个主题（万圣节／春节／七夕／圣诞／元旦／
/// 复活节／元宵／中秋／亡灵节），在选择页里带「节日限定」标记。
private extension BearyDepthBackgroundViewController.Theme {
    var isFestivalTheme: Bool {
        switch self {
        case .none, .china, .usa, .japan, .germany, .canada, .korea:
            return false
        case .halloween, .spring, .qixi, .christmas, .newyear, .easter, .lantern, .midautumn, .muertos:
            return true
        }
    }
}

/// 预览页：真视图实时预览（封面款走真的 ProfileCoverView，节日款走真的
/// BearyFestivalWallpaperView，默认档为纯底色占位）。预览创建失败时（缺资源）
/// 退回纯底色占位，点按仍走个人页应用流程、失败由个人页 toast。
private final class BearyDepthBackgroundPage: UIView {

    private let theme: BearyDepthBackgroundViewController.Theme

    private let dimView: UIView = {
        let viewValue = UIView()
        viewValue.translatesAutoresizingMaskIntoConstraints = false
        viewValue.backgroundColor = .black
        viewValue.alpha = 0
        viewValue.isUserInteractionEnabled = false
        viewValue.accessibilityElementsHidden = true
        return viewValue
    }()

    private var coverView: ProfileCoverView?
    private var wallpaperView: BearyFestivalWallpaperView?

    init(theme: BearyDepthBackgroundViewController.Theme) {
        self.theme = theme
        super.init(frame: .zero)
        clipsToBounds = true
        backgroundColor = BearyColors.surface2
        addSubview(dimView)
        NSLayoutConstraint.activate([
            dimView.topAnchor.constraint(equalTo: topAnchor),
            dimView.leadingAnchor.constraint(equalTo: leadingAnchor),
            dimView.trailingAnchor.constraint(equalTo: trailingAnchor),
            dimView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        if let coverTheme = theme.coverTheme {
            let preview = ProfileCoverView(theme: coverTheme)
            preview.translatesAutoresizingMaskIntoConstraints = false
            preview.accessibilityElementsHidden = true
            preview.isPlaying = false
            insertSubview(preview, belowSubview: dimView)
            NSLayoutConstraint.activate([
                preview.topAnchor.constraint(equalTo: topAnchor),
                preview.leadingAnchor.constraint(equalTo: leadingAnchor),
                preview.trailingAnchor.constraint(equalTo: trailingAnchor),
                preview.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            coverView = preview
        } else if let wallpaperTheme = theme.wallpaperTheme {
            do {
                let preview = try BearyFestivalWallpaperView(theme: wallpaperTheme)
                preview.translatesAutoresizingMaskIntoConstraints = false
                preview.accessibilityElementsHidden = true
                preview.isUserInteractionEnabled = false
                preview.isAnimationEnabled = false
                insertSubview(preview, belowSubview: dimView)
                NSLayoutConstraint.activate([
                    preview.topAnchor.constraint(equalTo: topAnchor),
                    preview.leadingAnchor.constraint(equalTo: leadingAnchor),
                    preview.trailingAnchor.constraint(equalTo: trailingAnchor),
                    preview.bottomAnchor.constraint(equalTo: bottomAnchor),
                ])
                wallpaperView = preview
            } catch {
                // 预览起不来不拦点按：应用时个人页会再试一次、失败弹 toast。
                wallpaperView = nil
            }
        }
        updateDim()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func setAnimationEnabled(_ enabled: Bool) {
        coverView?.isPlaying = enabled
        wallpaperView?.isAnimationEnabled = enabled
    }

    /// 深色压暗与 header 同值（黑遮罩 0.35，浅色 0）；封面款不压（插画本身
    /// 已铺满，压暗会闷住夜班车那张的灯光）。
    func updateDim() {
        if theme.wallpaperTheme != nil {
            dimView.alpha = traitCollection.userInterfaceStyle == .dark ? 0.35 : 0
        } else {
            dimView.alpha = 0
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateDim()
    }
}
