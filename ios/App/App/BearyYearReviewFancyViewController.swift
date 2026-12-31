import UIKit

/// 年度回顾完整版（v12，2026-12-10 Li 定“不错”）。
///
/// 与最小版（BearyYearReviewViewController）并存：入口 openYearReview 改走本页，
/// 最小版文件不动。Plus 门已拆（2026-12-10 Li 定：年报入口直接不拦，完整版 1.0 也上）。
/// 版式只跟 v12 设计稿的方向与间距走，不照抄 mockup 的结构；字号／颜色／圆角
/// 一律走样式 token（字号不足的两处新增语义入口见 BearyDynamicType）。
/// 暖米白纸面（#FBF5EA）＋ burnt orange（#E86A2C），四季各一色；
/// 封面小太阳＋波浪线、深夜月亮＋小星、页脚四角星四处小装饰。
/// 没有心情分布节，没有徽章／火焰／游戏化元素。
/// 图里数字全是示意数据——本页每一处数字都由当年真实日记算出来。
/// v11 的“安静黑白、没有橙色、没有背景装饰”口径 2026-12-10 已作废（Li：“这个也不精美啊”“死气沉沉的”）。
/// 2026-12-10 07:38 Li 定：以后不说“精美版”，只说“完整版”；年度回顾与年度报告是两个功能，年度报告还没做。
/// v12 配色（2026-12-10 Li 定“不错”）：暖米白纸面＋ burnt orange，mockup 精确值
/// 见 year-review-fancy-v12.html。浅色值与 mockup 一致；深色取同色系暖暗值
/// （mockup 只有浅色）。集中一处，本文件内不散写 hex；文字仍走 BearyColors.ink / .gray。
/// 不进 BearyColors——这套暖纸面只属于年报这一页，不做全站 token。
/// 结构重组（2026-12-10 Li 定）：基础版三样（总结一句、月度图、词汇指纹）在上，
/// 中间一道分界线，完整版新增十节在下；完整版自己的月度图与常写的词两节去掉
/// （与基础版重复）。完整版归 Plus（2026-12-11 Li 定）：免费档分界线下只露
/// 第一锁定节标题＋模糊、第二节影渐隐，解锁钮钉截断处（2026-12-20 Li 批准
/// 轻截断预览），其余锁定节免费档不建。
private enum FancyV12 {
    /// 纸面：浅 #FBF5EA / 深暖 #211B13。
    static var paper: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 33 / 255, green: 27 / 255, blue: 19 / 255, alpha: 1)
            : UIColor(red: 251 / 255, green: 245 / 255, blue: 234 / 255, alpha: 1)
    } }
    /// 卡片底：浅 #FFFDF8 / 深暖 #2D251A。
    static var card: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 45 / 255, green: 37 / 255, blue: 26 / 255, alpha: 1)
            : UIColor(red: 255 / 255, green: 253 / 255, blue: 248 / 255, alpha: 1)
    } }
    /// 卡片描边：浅 #F3E7D3 / 深 #4A3D28。
    static var cardBorder: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 74 / 255, green: 61 / 255, blue: 40 / 255, alpha: 1)
            : UIColor(red: 243 / 255, green: 231 / 255, blue: 211 / 255, alpha: 1)
    } }
    /// 分隔线：浅 #EADFCB / 深 #3A2F1E。
    static var divider: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 58 / 255, green: 47 / 255, blue: 30 / 255, alpha: 1)
            : UIColor(red: 234 / 255, green: 223 / 255, blue: 203 / 255, alpha: 1)
    } }
    /// 轨道底（标签条／热力空点／常写词 0 档）：浅 #F0E6D2 / 深 #3A2F1E。
    static var track: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 58 / 255, green: 47 / 255, blue: 30 / 255, alpha: 1)
            : UIColor(red: 240 / 255, green: 230 / 255, blue: 210 / 255, alpha: 1)
    } }
    /// 淡条（柱状图未高亮档）：浅 #EFD9B8 / 深 #4A3A24。
    static var paleBar: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 74 / 255, green: 58 / 255, blue: 36 / 255, alpha: 1)
            : UIColor(red: 239 / 255, green: 217 / 255, blue: 184 / 255, alpha: 1)
    } }
    /// 主橙：mockup #E86A2C，深浅同值。填充／大字／描边走它。
    static let orange = UIColor(red: 232 / 255, green: 106 / 255, blue: 44 / 255, alpha: 1)
    /// 小字橙：浅色加深到深陶土 #B4471F（纸面约 5.0:1）；深色同主橙不动。
    static var orangeText: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 232 / 255, green: 106 / 255, blue: 44 / 255, alpha: 1)
            : UIColor(red: 180 / 255, green: 71 / 255, blue: 31 / 255, alpha: 1)
    } }
    /// 浅橙：mockup #F2A65E，深浅同值。
    static let orangeLight = UIColor(red: 242 / 255, green: 166 / 255, blue: 94 / 255, alpha: 1)
    /// 热力 1 档：mockup #F6C89F。
    static let heat1 = UIColor(red: 246 / 255, green: 200 / 255, blue: 159 / 255, alpha: 1)
    /// 热力 4 档：mockup #B4471F。
    static let heat4 = UIColor(red: 180 / 255, green: 71 / 255, blue: 31 / 255, alpha: 1)
    /// 春粉：mockup #DE7D9B。
    static let springPink = UIColor(red: 222 / 255, green: 125 / 255, blue: 155 / 255, alpha: 1)
    /// 秋金：mockup #C98A2B。
    static let autumnGold = UIColor(red: 201 / 255, green: 138 / 255, blue: 43 / 255, alpha: 1)
    /// 冬蓝：mockup #7A9BB5。
    static let winterBlue = UIColor(red: 122 / 255, green: 155 / 255, blue: 181 / 255, alpha: 1)
    /// 空照片格虚线：浅 #D8C9AE / 深 #5A4A33。
    static var emptyBorder: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 90 / 255, green: 74 / 255, blue: 51 / 255, alpha: 1)
            : UIColor(red: 216 / 255, green: 201 / 255, blue: 174 / 255, alpha: 1)
    } }
    /// 热力档位（0–4）→ 暖色：空点用轨道底，1→蜜桃、2→浅橙、3→主橙、4→深陶土。
    static func heatColor(forLevel level: Int) -> UIColor {
        switch level {
        case 0: return track
        case 1: return heat1
        case 2: return orangeLight
        case 3: return orange
        default: return heat4
        }
    }
}

final class BearyYearReviewFancyViewController: UIViewController {

    // MARK: - 输入与年份

    /// 回顾口径日历：最新一篇时区（无日记用设备时区）；每篇月/小时按各篇时区。
    private let reviewCalendar: Calendar

    private var filteredEntries: [Entry]
    private let isOwnFlag: Bool
    private let availableYearValues: [Int]
    private var selectedYear: Int

    /// 往年回顾（5H）：文案里的「今年」只在看往年时换成带年份的
    /// 版本，看今年时原样不动。当前年按回顾口径日历算。
    private var isPastYear: Bool {
        selectedYear < reviewCalendar.component(.year, from: Date())
    }

    /// 无参数文案的往年版：pastKey 的格式串带一个 %d（年份）。
    private func fancyText(_ key: String, pastKey: String) -> String {
        isPastYear
            ? String(format: NSLocalizedString(pastKey, comment: ""), selectedYear)
            : NSLocalizedString(key, comment: "")
    }

    /// 词汇指纹在途代次：每次 render / 切年即 +1；过期回调（旧年）到达时凭此丢弃。
    private var contentWidthCap: NSLayoutConstraint?
    private var reviewSource: BearyReviewPresentation?
    private var sourceCurrent: Bool { reviewSource?.current ?? true }

    func bindReviewSource(_ source: BearyProfilePhotoSource) {
        reviewSource = BearyReviewPresentation(self, source: source, annual: true)
        reviewSource?.onRetire = { [weak self] in
            self?.albumRequest &+= 1
            self?.albumJob?.cancel()
            self?.albumJob = nil
            self?.filteredEntries.removeAll()
            self?.mainWordprint = nil
            self?.heroWordprintView = nil
            self?.heroWordprintSection = nil
            self?.seasonsSection = nil
            self?.seasonsRowsStack = nil
            self?.seasonWords.removeAll()
            self?.wordprintWatchdog?.cancel()
            self?.wordprintRequest += 1
            self?.onOpenEntry = nil
            BearyReviewPresentation.clearOwnedContent(self?.viewIfLoaded)
            self?.contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        }
    }
    private var contentColumnIsWide = false
    private var wordprintRequest = 0
    /// 词汇指纹加载／失败占位（审查 G16 L13）：两节加载中先显「正在统计…」，不再直接
    /// 隐藏；10 秒看门狗未到即判失败，显「未能统计」＋重试。wordprintAsync 是本地
    /// 纯计算、无失败回调，超时是唯一可观测的失败信号。
    private var wordprintWatchdog: DispatchWorkItem?
    private var seasonsStatusRow: UIStackView?
    private var seasonsStatusLabel: UILabel?
    private var seasonsRetryButton: UIButton?
    private var heroWordprintStatusRow: UIStackView?
    private var heroWordprintStatusLabel: UILabel?
    private var heroWordprintRetryButton: UIButton?
    private var mainWordprint: BearyProfilePersonalLogic.Wordprint?
    private var seasonWords: [Season: String] = [:]
    private var seasonWordsArrived = 0

    /// 点开引用卡／照片：先收起本页，再由个人页接力打开详情。
    var onOpenEntry: ((Entry) -> Void)?

    private enum Season: Int, CaseIterable {
        case spring, summer, autumn, winter

        /// 季节月份：春 3–5、夏 6–8、秋 9–11、冬 12／1／2。
        var months: [Int] {
            switch self {
            case .spring: return [3, 4, 5]
            case .summer: return [6, 7, 8]
            case .autumn: return [9, 10, 11]
            case .winter: return [12, 1, 2]
            }
        }

        var labelKey: String {
            switch self {
            case .spring: return "year_review.fancy.season_spring"
            case .summer: return "year_review.fancy.season_summer"
            case .autumn: return "year_review.fancy.season_autumn"
            case .winter: return "year_review.fancy.season_winter"
            }
        }
    }

    // MARK: - 顶栏与滚动容器

    private let topBar = UIView()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.annualCappedPageTitleFont()
        label.adjustsFontForContentSizeCategory = true
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.8
        label.textColor = BearyColors.ink
        label.textAlignment = .center
        return label
    }()

    private let prevYearButton: BearyHit44Button = {
        let button = BearyHit44Button(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setImage(BearyIconImages.image(named: "icon_arrow_left", pointSize: 16), for: .normal)
        button.tintColor = BearyColors.ink
        button.accessibilityLabel = NSLocalizedString("year_review.fancy.prev_year", comment: "")
        button.bearyAddPressFeedback()
        return button
    }()

    private let nextYearButton: BearyHit44Button = {
        let button = BearyHit44Button(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setImage(BearyIconImages.image(named: "icon_arrow_right", pointSize: 16), for: .normal)
        button.tintColor = BearyColors.ink
        button.accessibilityLabel = NSLocalizedString("year_review.fancy.next_year", comment: "")
        button.bearyAddPressFeedback()
        return button
    }()

    /// Season and developer preview rules remain in annualReportTargetYear.
    private let annualReportButton: BearyHit44Button = {
        let button = BearyHit44Button(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(NSLocalizedString("annual_report.card_title", comment: ""), for: .normal)
        button.setTitleColor(BearyColors.ink, for: .normal)
        button.tintColor = BearyColors.orange
        button.setImage(BearyIconImages.image(named: "icon_mail", pointSize: 23), for: .normal)
        button.accessibilityIdentifier = "annual.report.capsule"
        button.titleLabel?.lineBreakMode = .byWordWrapping
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.titleLabel?.font = BearyDynamicType.annualCappedButtonCompactFont()
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.contentHorizontalAlignment = .leading
        button.accessibilityLabel = NSLocalizedString("annual_report.card_title", comment: "")
        button.bearyAddPressFeedback()
        return button
    }()

    private let yearLabel = BearyReviewInkDate()

    private let contentScrollView: UIScrollView = {
        let scrollView = UIScrollView()
        BearyReviewPaper.keepTopClear(scrollView)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        return scrollView
    }()

    private let contentStack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        return stack
    }()

    /// 词汇指纹未到前藏起的部件：关键词行、词汇指纹主视觉、四季节三处；
    /// 到达后填内容再淡入展开（下方内容平滑下移，不跳变）。
    private var keywordLabel: UILabel?
    private var heroWordprintView: BearyWordprintView?
    private var heroWordprintSection: UIView?
    private var heroWordprintSpacer: UIView?
    private var seasonsSection: UIView?
    private var seasonsSpacer: UIView?
    private var seasonsRowsStack: UIStackView?

    init(year: Int, allEntries: [Entry], isOwn: Bool) {
        // 年报篇数／日期含上锁（2026-12-19 Li 定）；内容派生在各数据层跳过上锁篇。
        let countable = BearyProfilePersonalLogic.countableEntries(allEntries, isOwn: isOwn)
        self.filteredEntries = countable
        self.reviewCalendar = BearyProfilePersonalLogic.reviewCalendar(entries: countable)
        self.isOwnFlag = isOwn
        let years = BearyProfilePersonalLogic.availableYears(entries: allEntries, isOwn: isOwn, calendar: BearyProfilePersonalLogic.reviewCalendar(entries: allEntries))
        self.availableYearValues = years
        self.selectedYear = years.contains(year) ? year : (years.first ?? year)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// 上次渲染时的 Plus 门态；买完返回翻转才重渲（opt-B10）。
    private var lastRenderedPlusGate: Bool?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        reviewSource?.check()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reviewSource?.check()
        guard sourceCurrent else { return }
        updateAnnualReportEntry()
        let gate = BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
        if let last = lastRenderedPlusGate, last != gate {
            render()
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = FancyV12.paper
        guard sourceCurrent else { return }
        setupTopBar()
        setupContentScrollView()
        render()
        requestWordprint()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let wide = BearyDesktop.isWide(view.bounds.width)
        if wide != contentColumnIsWide {
            contentColumnIsWide = wide
            contentWidthCap?.isActive = wide
        }
    }

    // 审查 G16 L-06：顶栏不再自带返回钮——本页以 pageSheet 呈现，返回只剩
    // sheet 自身下滑关闭一个入口（此前页内返回钮与 sheet 返回重复）。
    private func setupTopBar() {
        topBar.backgroundColor = view.backgroundColor
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)
        // 顶栏高只给下限时约束欠定：下方滚动区是弹性区，solver 会把
        // 顶栏撑到半屏、内容挤出屏外（148 真机年度回顾只剩标题行）。
        // 等高 999 钉住常态 60，大字号时 required 不等式仍能撑高。
        let topBarPreferredHeight = topBar.heightAnchor.constraint(equalToConstant: 60)
        topBarPreferredHeight.priority = UILayoutPriority(999)
        topBarPreferredHeight.isActive = true
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // UI 审查二轮第 39 项：顶栏 44 改最小 60（全站统一）；内容滚动区锚顶栏底，随之顺延。
            topBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 60),
        ])

        topBar.addSubview(titleLabel)
        // polish-p3-20：标题居中只作默认位，左右避让为 required（左避让
        // 年份切换器、右避让年度报告胶囊，均在下方补），大字号不重叠；
        // 缩字只作最后兜底。
        let titleCenterX = titleLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor)
        titleCenterX.priority = .defaultHigh
        titleLabel.numberOfLines = 0
        NSLayoutConstraint.activate([
            titleCenterX,
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: BearySpace.tightGap),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: -BearySpace.tightGap),
        ])

        let close = BearyHit44Button(type: .system)
        close.translatesAutoresizingMaskIntoConstraints = false
        close.tintColor = BearyColors.ink
        close.setImage(BearyIconImages.image(named: "icon_close", pointSize: 24), for: .normal)
        close.accessibilityLabel = NSLocalizedString("common.close", comment: "")
        close.addTarget(self, action: #selector(closeReview), for: .touchUpInside)
        topBar.addSubview(close)
        NSLayoutConstraint.activate([
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
            close.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.md),
            close.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.md),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -BearySpace.sm),
        ])
        for link in [prevYearButton, nextYearButton] {
            link.widthAnchor.constraint(equalToConstant: 44).isActive = true
            link.heightAnchor.constraint(equalToConstant: 44).isActive = true
        }
        annualReportButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998().isActive = true
        prevYearButton.addTarget(self, action: #selector(prevYearTapped), for: .touchUpInside)
        nextYearButton.addTarget(self, action: #selector(nextYearTapped), for: .touchUpInside)
        annualReportButton.addTarget(self, action: #selector(annualReportTapped), for: .touchUpInside)
        updateAnnualReportEntry()
    }

    @objc private func closeReview() { dismiss(animated: BearyMotion.animated(true)) }

    override func accessibilityPerformEscape() -> Bool {
        closeReview()
        return true
    }

    /// 年度报告入口指向的年份；nil = 入口隐藏。
    /// 开发者强开（开发者模式开着且强开开关开）按当前选中年；
    /// 季节内按季节年（12 月当年、1 月上年），与当前选中年无关，
    /// 切年看往年回顾时胶囊仍进当季报告。指向年无篇时隐藏，
    /// 不留点不开的死入口（12 月只算到今天，未来日期篇不算）。
    private func annualReportTargetYear(now: Date = Date()) -> Int? {
        #if DEBUG && targetEnvironment(simulator)
        let now = BearyScreenshotSeed.annualInstant ?? now
        #endif
        guard isOwnFlag else { return nil }
        if BearyDeveloperMode.shared.isEnabled,
           BearyDevPreviewState.annualReportForcePreview {
            // 只改变选中年份。仍校验归属、日期与可见性。
            let hasEntry = filteredEntries.contains { entry in
                guard AnnualAlbum.eligible(entry, at: now) else { return false }
                guard let createdAt = entry.createdAt else { return false }
                return entry.diaryCalendar.component(
                    .year, from: Date(millisecondsSince1970: createdAt)) == selectedYear
            }
            return hasEntry ? selectedYear : nil
        }
        guard let seasonYear = AnnualReportFillLogic.seasonYear(
            now: now, calendar: BearyBeijingDay.deviceCalendar) else { return nil }
        let hasEntry = filteredEntries.contains { entry in
            guard AnnualAlbum.eligible(entry, at: now) else { return false }
            guard let createdAt = entry.createdAt else { return false }
            let date = Date(millisecondsSince1970: createdAt)
            guard entry.diaryCalendar.component(.year, from: date) == seasonYear else { return false }
            // 12 月当年只算到今天；1 月上年已是全年，不截。
            // 截断判据与回顾聚合共用 BearyReviewCutoff（11-N1）。
            return seasonYear < BearyBeijingDay.deviceCalendar.component(.year, from: now)
                || BearyReviewCutoff.includes(entry, now: now)
        }
        return hasEntry ? seasonYear : nil
    }

    private func updateAnnualReportEntry() {
        let target = annualReportTargetYear()
        annualReportButton.isHidden = target == nil
        if let target {
            let label = String(format: NSLocalizedString("annual_report.topbar_title", comment: ""), target)
            annualReportButton.setTitle("  " + label, for: .normal)
            annualReportButton.accessibilityLabel = label
        }
    }

    /// 年度报告只接收原开页凭证的本人可见篇。切年与撤权共同淘汰旧计算。
    private var albumJob: BlockOperation?
    private var albumRequest = 0

    @objc private func annualReportTapped() {
        #if DEBUG && targetEnvironment(simulator)
        let now = BearyScreenshotSeed.annualInstant ?? Date()
        #else
        let now = Date()
        #endif
        guard isOwnFlag, sourceCurrent, presentedViewController == nil,
              let targetYear = annualReportTargetYear(now: now) else { return }
        guard let source = reviewSource, source.canShareAnnualReport, albumJob == nil else { return }
        albumRequest &+= 1
        let request = albumRequest
        let rows = filteredEntries
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation, weak source] in
            guard let operation, !operation.isCancelled else { return }
            let album = AnnualAlbum(rows, year: targetYear, now: now, cancelled: { operation.isCancelled })
            guard !operation.isCancelled else { return }
            DispatchQueue.main.async { [weak self, weak source] in
                guard let self, request == self.albumRequest else { return }
                self.albumJob = nil
                guard let source, self.reviewSource === source, source.canShareAnnualReport,
                      self.viewIfLoaded?.window != nil, self.presentedViewController == nil,
                      !self.isBeingDismissed, self.annualReportTargetYear() == targetYear,
                      let album else { return }
                let report = BearyAnnualReportViewController(data: album.data, entries: [], accountKey: "local")
                report.album = album
                report.modalPresentationStyle = .fullScreen
                let reviewSource = self.reviewSource
                report.reviewSource = reviewSource
                reviewSource?.onReportRetire = { [weak report] in report?.withdrawAnnualReport() }
                guard source.canShareAnnualReport else { report.withdrawAnnualReport(); return }
                self.present(report, animated: BearyMotion.animated(true))
            }
        }
        albumJob = operation
        Self.albumQueue.addOperation(operation)
    }

    private static let albumQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private func setupContentScrollView() {
        view.addSubview(contentScrollView)
        NSLayoutConstraint.activate([
            contentScrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            contentScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentScrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])

        contentScrollView.addSubview(contentStack)
        // iPad 宽屏（≥821）内容列 600 居中；≤820 全宽减 64（与他页同口径）。
        let widthEquality = contentStack.widthAnchor.constraint(equalTo: contentScrollView.frameLayoutGuide.widthAnchor, constant: -64)
        // 999 钉常态列宽（750 与标签压缩阻力同级会塌宽，同年报引言页）。
        widthEquality.priority = UILayoutPriority(999)
        contentWidthCap = contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.columnWidth)
        contentWidthCap?.isActive = false
        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: contentScrollView.contentLayoutGuide.topAnchor),
            contentStack.centerXAnchor.constraint(equalTo: contentScrollView.frameLayoutGuide.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: contentScrollView.contentLayoutGuide.leadingAnchor, constant: 32),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: contentScrollView.contentLayoutGuide.trailingAnchor, constant: -32),
            contentStack.bottomAnchor.constraint(equalTo: contentScrollView.contentLayoutGuide.bottomAnchor),
            widthEquality,
        ])
    }

    // MARK: - 渲染

    @objc private func prevYearTapped() {
        guard let index = availableYearValues.firstIndex(of: selectedYear), index + 1 < availableYearValues.count else { return }
        selectYear(availableYearValues[index + 1])
    }

    @objc private func nextYearTapped() {
        guard let index = availableYearValues.firstIndex(of: selectedYear), index > 0 else { return }
        selectYear(availableYearValues[index - 1])
    }

    private func selectYear(_ year: Int) {
        guard sourceCurrent, year != selectedYear, availableYearValues.contains(year) else { return }
        let direction: CGFloat = year > selectedYear ? 1 : -1
        albumRequest &+= 1
        albumJob?.cancel()
        albumJob = nil
        selectedYear = year
        mainWordprint = nil
        seasonWords = [:]
        seasonWordsArrived = 0
        render()
        contentScrollView.setContentOffset(.zero, animated: false)
        // 切年重建不再硬切：内容按方向轻移＋淡入，年份标题同淡；
        // 减动效/未进窗口直设终值。
        if BearyMotion.animated(true), view.window != nil {
            contentStack.alpha = 0
            contentStack.transform = CGAffineTransform(translationX: direction * BearySpace.lg, y: 0)
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: {
                self.contentStack.alpha = 1
                self.contentStack.transform = .identity
            })
            BearyLabelFade.fadeIn(titleLabel, duration: BearyMotion.micro)
        }
        requestWordprint()
    }

    private func render() {
        wordprintRequest += 1
        titleLabel.text = NSLocalizedString("profile.year_review.title", comment: "")
        yearLabel.text = String(selectedYear)
        yearLabel.isAccessibilityElement = true
        yearLabel.accessibilityLabel = String(format: NSLocalizedString("profile.year_label", comment: ""), selectedYear)
        updateAnnualReportEntry()
        prevYearButton.isEnabled = availableYearValues.firstIndex(of: selectedYear).map { $0 + 1 < availableYearValues.count } ?? false
        nextYearButton.isEnabled = availableYearValues.firstIndex(of: selectedYear).map { $0 > 0 } ?? false
        prevYearButton.tintColor = prevYearButton.isEnabled ? BearyColors.ink : BearyColors.gray
        nextYearButton.tintColor = nextYearButton.isEnabled ? BearyColors.ink : BearyColors.gray
        // polish-p3-22：禁用箭头除换灰外再降透明，不像可点（禁用 trait
        // 由 isEnabled=false 自动带；宽 32 的热区由 BearyHit44Button 扩到 44，
        // 两箭头间隔着年份标签，扩区不互叠）。
        prevYearButton.alpha = prevYearButton.isEnabled ? 1 : 0.55
        nextYearButton.alpha = nextYearButton.isEnabled ? 1 : 0.55

        lastRenderedPlusGate = BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
        let data = FancyYearData(entries: filteredEntries, year: selectedYear)
        buildContent(data: data)
        updateWordSections(animated: false)
    }

    /// 按重组后顺序拼内容栈：封面 → 基础段（总结一句、月度图、词汇指纹）
    /// → 分界线 → 完整版新增十节；每节之间 48pt 间隔。无数据的节整节不出现
    /// （连同它前面的间隔一起省掉，不留空洞）。
    private func buildContent(data: FancyYearData) {
        for arranged in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        keywordLabel = nil
        heroWordprintView = nil
        heroWordprintSection = nil
        heroWordprintSpacer = nil
        seasonsSection = nil
        seasonsSpacer = nil
        seasonsRowsStack = nil

        var addedSection = false
        func addSection(_ section: UIView?) {
            guard let section = section else { return }
            if addedSection {
                contentStack.addArrangedSubview(spacer(height: 48))
            }
            contentStack.addArrangedSubview(section)
            addedSection = true
        }

        addSection(buildCover(data: data))
        // 基础段（免费，人人可见）：总结一句、月度图、词汇指纹。
        addSection(buildSummarySection(data: data))
        addSection(buildBasicChartSection(data: data))

        // 词汇指纹主视觉：先占位显「正在统计…」，到达后填内容再展开（同四季节做法）。
        let hero = buildHeroWordprintSection()
        heroWordprintSpacer = spacer(height: 48)
        heroWordprintSection = hero
        if addedSection { contentStack.addArrangedSubview(heroWordprintSpacer!) }
        contentStack.addArrangedSubview(hero)
        addedSection = true

        // 分界线：基础段（上）与完整版新增十节（下）之间。

        // 年度回顾简版免费、完整版 Plus（2026-12-11 Li 定，覆盖
        // 2026-12-10 拆门）。免费档轻截断（2026-12-20 Li 批准预览）：
        // 只建前两锁定节——第一节标题清楚、其余模糊，第二节只露影并
        // 渐隐，解锁钮钉截断处、下面一行点名后面内容；其余锁定节与
        // 结尾句免费档不建，页面到钮为止。门走 BearyPlusGate 唯一口径，
        // 未登录恒非 Plus（开发者覆盖除外）。四季节依赖词汇指纹异步
        // 回填，不作截断候选（前两节恒在它之前，候选足够凑满两节）。
        let plusLocked = !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
        if plusLocked {
            let candidates: [() -> UIView?] = [
                { self.buildHourSection(data: data) },
                { self.buildYearSection(data: data) },
                { self.buildRhythmSection(data: data) },
                { self.buildLateNightSection(data: data) },
                { self.buildCharsSection(data: data) },
                { self.buildTagsSection(data: data) },
                { self.buildCitiesSection(data: data) },
                { self.buildPhotosSection(data: data) },
                { self.buildOneEntrySection(data: data) },
            ]
            var teaserSections: [UIView] = []
            for build in candidates where teaserSections.count < 2 {
                if let section = build() { teaserSections.append(section) }
            }
            contentStack.addArrangedSubview(buildPlusLockedTeaser(sections: teaserSections))
            return
        }

        addSection(buildHourSection(data: data))
        addSection(buildYearSection(data: data))
        addSection(buildRhythmSection(data: data))
        addSection(buildLateNightSection(data: data))
        addSection(buildCharsSection(data: data))

        // 四季节与常写词依赖词汇指纹：先占位藏起，到达后填内容再展开。
        // 四季节与常写词依赖词汇指纹：先显「正在统计…」占位，到达后填内容；
        // 本年无词时到达后整节藏起（见 updateWordSections），失败时显「未能统计」＋重试。
        let seasons = buildSeasonsSection()
        seasonsSpacer = spacer(height: 48)
        seasonsSection = seasons
        if addedSection { contentStack.addArrangedSubview(seasonsSpacer!) }
        contentStack.addArrangedSubview(seasons)
        addedSection = true

        addSection(buildTagsSection(data: data))
        addSection(buildCitiesSection(data: data))
        addSection(buildPhotosSection(data: data))
        addSection(buildOneEntrySection(data: data))

        let ending = UILabel()
        ending.translatesAutoresizingMaskIntoConstraints = false
        ending.font = BearyDynamicType.annualPaperCaptionFont()
        ending.adjustsFontForContentSizeCategory = true
        ending.textColor = BearyColors.gray
        ending.textAlignment = .center
        ending.text = String(format: NSLocalizedString("year_review.fancy.ending", comment: ""), "\(selectedYear)")
        if addedSection {
            contentStack.addArrangedSubview(spacer(height: 64))
        }
        // v12：结尾句上方一颗 18pt 橙色四角星，居中。
        let starWrap = UIView()
        starWrap.translatesAutoresizingMaskIntoConstraints = false
        starWrap.heightAnchor.constraint(equalToConstant: 18).isActive = true
        let star = SparkleView(size: 18, color: FancyV12.orange)
        star.translatesAutoresizingMaskIntoConstraints = false
        starWrap.addSubview(star)
        NSLayoutConstraint.activate([
            star.centerXAnchor.constraint(equalTo: starWrap.centerXAnchor),
            star.centerYAnchor.constraint(equalTo: starWrap.centerYAnchor),
            star.widthAnchor.constraint(equalToConstant: 18),
            star.heightAnchor.constraint(equalToConstant: 18),
        ])
        contentStack.addArrangedSubview(starWrap)
        contentStack.addArrangedSubview(spacer(height: 12))
        contentStack.addArrangedSubview(ending)
        contentStack.addArrangedSubview(spacer(height: 56))
    }

    /// 免费档轻截断：第一节标题清楚、标题下整段模糊；第二节裁到影高、
    /// 整段模糊并向纸面渐隐；墨色胶囊解锁钮钉截断处，下面一行点名
    /// 后面内容。底层两节关点按与无障碍（模糊下数字不被读屏读出），
    /// 钮与点名行照常可达。
    private func buildPlusLockedTeaser(sections: [UIView]) -> UIView {
        let container = UIStackView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.axis = .vertical

        if let first = sections.first {
            let wrap = UIView()
            wrap.translatesAutoresizingMaskIntoConstraints = false
            first.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(first)
            NSLayoutConstraint.activate([
                first.topAnchor.constraint(equalTo: wrap.topAnchor),
                first.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
                first.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
                first.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            ])
            first.isUserInteractionEnabled = false
            first.accessibilityElementsHidden = true
            let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
            blur.translatesAutoresizingMaskIntoConstraints = false
            blur.isUserInteractionEnabled = false
            wrap.addSubview(blur)
            // 标题行（节栈首件）露在模糊外，其余全盖；认不出节栈时整节盖。
            let title = (first as? UIStackView)?.arrangedSubviews.first
            NSLayoutConstraint.activate([
                blur.topAnchor.constraint(equalTo: title?.bottomAnchor ?? wrap.topAnchor,
                                          constant: BearySpace.xxl),
                blur.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
                blur.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
                blur.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            ])
            let fade = PaperFadeView()
            fade.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(fade)
            NSLayoutConstraint.activate([
                fade.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
                fade.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
                fade.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
                fade.heightAnchor.constraint(equalToConstant: 64),
            ])
            container.addArrangedSubview(wrap)
        }

        if sections.count > 1 {
            let second = sections[1]
            let clip = UIView()
            clip.translatesAutoresizingMaskIntoConstraints = false
            clip.clipsToBounds = true
            // 影高：只露第二节标题与首行数字的轮廓，余下裁掉。
            clip.heightAnchor.constraint(equalToConstant: 176).isActive = true
            second.translatesAutoresizingMaskIntoConstraints = false
            clip.addSubview(second)
            NSLayoutConstraint.activate([
                second.topAnchor.constraint(equalTo: clip.topAnchor, constant: 48),
                second.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
                second.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            ])
            second.isUserInteractionEnabled = false
            second.accessibilityElementsHidden = true
            let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
            blur.translatesAutoresizingMaskIntoConstraints = false
            blur.isUserInteractionEnabled = false
            clip.addSubview(blur)
            NSLayoutConstraint.activate([
                blur.topAnchor.constraint(equalTo: second.topAnchor),
                blur.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
                blur.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
                blur.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            ])
            let fade = PaperFadeView()
            fade.translatesAutoresizingMaskIntoConstraints = false
            clip.addSubview(fade)
            NSLayoutConstraint.activate([
                fade.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
                fade.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
                fade.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
                fade.heightAnchor.constraint(equalToConstant: 110),
            ])
            container.addArrangedSubview(clip)
        }

        container.addArrangedSubview(spacer(height: BearySpace.xxl))
        container.addArrangedSubview(buildPlusFullReviewSection())
        let more = UILabel()
        more.translatesAutoresizingMaskIntoConstraints = false
        more.font = BearyDynamicType.annualPaperCaptionFont()
        more.adjustsFontForContentSizeCategory = true
        more.textColor = BearyColors.gray
        more.textAlignment = .center
        more.numberOfLines = 0
        more.text = NSLocalizedString("year_review.fancy.plus_locked_more", comment: "")
        container.addArrangedSubview(spacer(height: BearySpace.md))
        container.addArrangedSubview(more)
        container.addArrangedSubview(spacer(height: 56))
        return container
    }

    /// 免费档完整版入口：墨色胶囊（预览定版），点按直跳 Plus 页。
    /// 深色下墨色翻纸白、字翻纸色，胶囊始终与纸面反差。
    private func buildPlusFullReviewSection() -> UIView {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = BearyColors.ink
        config.baseForegroundColor = FancyV12.paper
        config.title = NSLocalizedString("plus.gate.full_review", comment: "")
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(
            top: BearySpace.lg, leading: BearySpace.xxl,
            bottom: BearySpace.lg, trailing: BearySpace.xxl)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = BearyDynamicType.annualCappedSecondaryFont()
            return outgoing
        }
        let button = UIButton(configuration: config)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.textAlignment = .center
        button.addTarget(self, action: #selector(openPlusForFullReview), for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        button.bearyAddPressFeedback()
        return button
    }

    @objc private func openPlusForFullReview() {
        BearyPlusGate.presentPlusPage(from: self)
    }

    /// 词汇指纹到达后填三处词相关部件并展开；切年后代次已变，过期回调直接丢弃。
    private func updateWordSections(animated: Bool) {
        guard let wordprint = mainWordprint else { return }
        let apply = {
            if let keyword = wordprint.items.first?.word, let keywordLabel = self.keywordLabel {
                let attributed = NSAttributedString(
                    string: keyword,
                    attributes: [.font: BearyDynamicType.annualCappedHeroNameFont(), .kern: 2]
                )
                keywordLabel.attributedText = attributed
                keywordLabel.isHidden = false
            }
            if let heroView = self.heroWordprintView, let section = self.heroWordprintSection, let spacer = self.heroWordprintSpacer {
                if wordprint.items.isEmpty {
                    // 本年无词：整节藏起（与最小版口径一致），不是失败。
                    section.isHidden = true
                    spacer.isHidden = true
                } else {
                    heroView.configure(with: wordprint)
                    heroView.isHidden = false
                    self.heroWordprintStatusRow?.isHidden = true
                    section.isHidden = false
                    spacer.isHidden = false
                }
            }
            if let rowsStack = self.seasonsRowsStack, let section = self.seasonsSection, let spacer = self.seasonsSpacer,
               self.seasonWordsArrived == Season.allCases.count {
                for arranged in rowsStack.arrangedSubviews {
                    rowsStack.removeArrangedSubview(arranged)
                    arranged.removeFromSuperview()
                }
                var hasWord = false
                for season in Season.allCases {
                    let column = self.seasonColumn(season: season, word: self.seasonWords[season])
                    if self.seasonWords[season] != nil { hasWord = true }
                    rowsStack.addArrangedSubview(column)
                }
                if hasWord {
                    self.seasonsStatusRow?.isHidden = true
                    section.isHidden = false
                    spacer.isHidden = false
                } else {
                    section.isHidden = true
                    spacer.isHidden = true
                }
            }
            self.view.layoutIfNeeded()
        }
        if animated {
            UIView.animate(withDuration: BearyMotion.normal, animations: apply)
        } else {
            apply()
        }
        // 主指纹与四季词都到齐即取消看门狗（未到齐时看门狗继续计时）。
        if seasonWordsArrived == Season.allCases.count {
            wordprintWatchdog?.cancel()
        }
    }

    /// 看门狗超时：未到的节改显「未能统计」＋重试（已到的节不动）。
    private func showWordprintFailed() {
        // polish-p3-23：统计失败状态播报，不只改文字。免费档四季节
        // 不建（轻截断），只剩四季词失败时不播报，免得无处可看还报错。
        if mainWordprint == nil || seasonsSection != nil {
            UIAccessibility.post(notification: .announcement, argument: NSLocalizedString("year_review.fancy.wordprint_failed", comment: ""))
        }
        if mainWordprint == nil {
            heroWordprintStatusLabel?.text = NSLocalizedString("year_review.fancy.wordprint_failed", comment: "")
            heroWordprintRetryButton?.isHidden = false
        }
        if seasonWordsArrived < Season.allCases.count {
            seasonsStatusLabel?.text = NSLocalizedString("year_review.fancy.wordprint_failed", comment: "")
            seasonsRetryButton?.isHidden = false
        }
    }

    /// 失败重试：清空旧行与旧结果、占位回到「正在统计…」，重算当年词汇指纹。
    @objc private func retryWordprint() {
        // polish-p3-23：重试回到统计中同样播报。
        UIAccessibility.post(notification: .announcement, argument: NSLocalizedString("year_review.fancy.wordprint_loading", comment: ""))
        mainWordprint = nil
        seasonWords = [:]
        seasonWordsArrived = 0
        heroWordprintView?.isHidden = true
        if let rowsStack = seasonsRowsStack {
            for arranged in rowsStack.arrangedSubviews {
                rowsStack.removeArrangedSubview(arranged)
                arranged.removeFromSuperview()
            }
        }
        heroWordprintStatusRow?.isHidden = false
        heroWordprintStatusLabel?.text = NSLocalizedString("year_review.fancy.wordprint_loading", comment: "")
        heroWordprintRetryButton?.isHidden = true
        seasonsStatusRow?.isHidden = false
        seasonsStatusLabel?.text = NSLocalizedString("year_review.fancy.wordprint_loading", comment: "")
        seasonsRetryButton?.isHidden = true
        requestWordprint()
    }

    /// 词汇指纹两节的加载／失败占位行：「正在统计…」灰字＋隐藏的「重试」文字钮。
    /// 行本身常驻栈内，到达后整行藏起（不是删行，避免栈间距跳变）。
    private func wordprintStatusRow(label: inout UILabel?, retryButton: inout UIButton?) -> UIStackView {
        let statusLabel = UILabel()
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = BearyDynamicType.annualPaperCaptionFont()
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = BearyColors.gray
        statusLabel.text = NSLocalizedString("year_review.fancy.wordprint_loading", comment: "")
        let retry = BearyButton.retryInline(title: NSLocalizedString("common.retry", comment: ""),
                                            font: BearyDynamicType.annualCappedButtonSmallFont(),
                                            color: BearyColors.ink,
                                            alignment: .center)
        retry.addTarget(self, action: #selector(retryWordprint), for: .touchUpInside)
        retry.bearyAddPressFeedback()
        // polish-p3-23：重试钮命中补 44。
        NSLayoutConstraint.activate([
            retry.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            retry.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        retry.isHidden = true
        let row = UIStackView(arrangedSubviews: [statusLabel, retry])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .center
        label = statusLabel
        retryButton = retry
        return row
    }

    // MARK: - 词汇指纹（后台算，主线程回填）

    private func requestWordprint() {
        // 代次 +1：重试时作废上一轮在途回调（render 侧的 +1 另算，两处不冲突）。
        wordprintRequest += 1
        let request = wordprintRequest
        let year = selectedYear
        // 看门狗：10 秒未到齐即判失败（见属性注释）。
        wordprintWatchdog?.cancel()
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self = self, self.sourceCurrent, self.wordprintRequest == request, self.selectedYear == year else { return }
            guard self.mainWordprint == nil || self.seasonWordsArrived < Season.allCases.count else { return }
            self.showWordprintFailed()
        }
        wordprintWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: watchdog)
        let accountKey = "local"
        // Only the season partition needs the year entries, not another full statistics pass.
        // 未来篇不进词汇指纹与四季节（11-N1，与 FancyYearData 同判据）。
        let reviewEntries = BearyReviewCutoff.entries(filteredEntries)
        let yearEntries = BearyProfilePersonalLogic.yearEntries(entries: reviewEntries, year: year, calendar: reviewCalendar)
        BearyProfilePersonalLogic.wordprintAsync(
            accountKey: accountKey,
            entries: reviewEntries,
            year: year,
            isOwn: isOwnFlag,
            limit: 15,
            calendar: reviewCalendar
        ) { [weak self] wordprint in
            guard let self = self, self.sourceCurrent, self.wordprintRequest == request, self.selectedYear == year else { return }
            self.mainWordprint = wordprint
            self.updateWordSections(animated: true)
        }
        for season in Season.allCases {
            let seasonEntries = yearEntries.filter { entry in
                guard let createdAt = entry.createdAt else { return false }
                let date = Date(millisecondsSince1970: createdAt)
                return season.months.contains(entry.diaryCalendar.component(.month, from: date))
            }
            BearyProfilePersonalLogic.wordprintAsync(
                accountKey: accountKey,
                entries: seasonEntries,
                year: year,
                isOwn: isOwnFlag,
                limit: 1,
                calendar: reviewCalendar
            ) { [weak self] wordprint in
                guard let self = self, self.sourceCurrent, self.wordprintRequest == request, self.selectedYear == year else { return }
                self.seasonWords[season] = wordprint.items.first?.word
                self.seasonWordsArrived += 1
                self.updateWordSections(animated: true)
            }
        }
    }

    // MARK: - 小部件

    /// 固定高空白：章节间隔与首尾留白走它（v11 间距 48／56／64 均不在
    /// BearySpace 表里；constant 不进 lint 的间距检查）。
    private func spacer(height: CGFloat) -> UIView {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: height).isActive = true
        return view
    }

    /// 章节标题（v12）：7×7 橙圆点＋墨色标题一行。返回整行容器（不再是 UILabel），
    /// 调用方不要再标 `let title: UILabel`。
    private func sectionTitle(_ key: String) -> UIView {
        sectionTitleView(text: NSLocalizedString(key, comment: ""))
    }

    private func sectionTitle(formatKey: String, _ arg: String) -> UIView {
        sectionTitleView(text: String(format: NSLocalizedString(formatKey, comment: ""), arg))
    }

    /// %ld 格式串专用：计数必须以 Int 传入，传 String 会把指针当整数
    /// 显示成巨大负数（城市数 bug）。
    private func sectionTitle(formatKey: String, int arg: Int) -> UIView {
        sectionTitleView(text: NSString.localizedStringWithFormat(NSLocalizedString(formatKey, comment: "") as NSString, arg) as String)
    }

    private func sectionTitleView(text: String) -> UIView {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.annualCappedSectionTitleFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.numberOfLines = 0
        label.text = text
        label.accessibilityTraits.insert(.header)
        return label
    }

    /// 注解数字橙色加粗（v12）：“最常写在 21 点”“比 2025 多写了 9 篇”里
    /// 的数字标橙加粗，其余参数走正文灰。格式串里 %@ 的个数与 args 对不上时
    /// 退回纯文本（不标色、不崩）。
    private func highlightedCaption(formatKey: String, args: [String], highlighted: Set<Int>) -> NSAttributedString {
        let format = NSLocalizedString(formatKey, comment: "")
        let parts = format.components(separatedBy: "%@")
        let base: [NSAttributedString.Key: Any] = [.font: BearyDynamicType.annualPaperCaptionFont(), .foregroundColor: BearyColors.gray]
        let highlight: [NSAttributedString.Key: Any] = [.font: boldCaptionFont(), .foregroundColor: FancyV12.orangeText]
        guard parts.count == args.count + 1 else {
            return NSAttributedString(string: String(format: format, arguments: args), attributes: base)
        }
        let result = NSMutableAttributedString()
        for (index, part) in parts.enumerated() {
            result.append(NSAttributedString(string: part, attributes: base))
            if index < args.count {
                result.append(NSAttributedString(string: args[index], attributes: highlighted.contains(index) ? highlight : base))
            }
        }
        return result
    }

    /// annualPaperCaptionFont 的加粗版（Dynamic Type 缩放后的字号不变）。
    private func boldCaptionFont() -> UIFont {
        let font = BearyDynamicType.annualPaperCaptionFont()
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(.traitBold) else { return font }
        return UIFont(descriptor: descriptor, size: 0)
    }

    /// 富文本注解行：attributes 已带字体与颜色，label 上的 font／textColor 只是兜底。
    private func attributedCaptionLabel(_ attributed: NSAttributedString) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.annualPaperCaptionFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.attributedText = attributed
        label.numberOfLines = 0
        return label
    }

    private func captionLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.annualPaperSecondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.text = text
        label.numberOfLines = 0
        return label
    }

    /// 统计列：大数字＋单位小字一行，下面一行灰色说明。
    private func statColumn(number: String, unit: String, label: String) -> UIView {
        let numberLabel = UILabel()
        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        numberLabel.font = BearyDynamicType.annualCappedYearReviewStatFont()
        numberLabel.adjustsFontForContentSizeCategory = true
        numberLabel.textColor = BearyColors.ink
        let text = NSMutableAttributedString(string: number, attributes: [.font: BearyDynamicType.annualCappedYearReviewStatFont()])
        text.append(NSAttributedString(string: " " + unit, attributes: [.font: BearyDynamicType.annualCappedSmallSemiboldFont()]))
        numberLabel.attributedText = text

        let labelLabel = UILabel()
        labelLabel.translatesAutoresizingMaskIntoConstraints = false
        labelLabel.font = BearyDynamicType.annualPaperCaptionFont()
        labelLabel.adjustsFontForContentSizeCategory = true
        labelLabel.textColor = BearyColors.gray
        labelLabel.text = label
        labelLabel.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [numberLabel, labelLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(BearySpace.sm, after: numberLabel)
        return stack
    }

    /// 数字三栏：栏与栏之间 1pt 竖线＋20pt 间距（v11 口径）。
    private func statsRow(columns: [UIView]) -> UIView {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .fill
        for (index, column) in columns.enumerated() {
            if index > 0 {
                let divider = UIView()
                divider.translatesAutoresizingMaskIntoConstraints = false
                divider.backgroundColor = FancyV12.divider
                divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
                stack.addArrangedSubview(divider)
                stack.setCustomSpacing(0, after: columns[index - 1])
                stack.setCustomSpacing(BearySpace.xxl, after: divider)
            }
            stack.addArrangedSubview(column)
        }
        return stack
    }

    private func decimalString(_ value: Int) -> String {
        BearyFormatters.decimalString(value) ?? "\(value)"
    }

    private func oneDecimalString(_ value: Double) -> String {
        BearyFormatters.oneDecimalString(value) ?? "\(value)"
    }

    /// 本地化月份名：中文“7月”，英文“July”。
    private func monthName(_ month: Int) -> String {
        guard let date = reviewCalendar.date(from: DateComponents(year: 2024, month: month, day: 15)) else { return "\(month)" }
        return BearyLocalizedDate.formatter(template: "MMMM", zhFormat: "M月", timeZone: reviewCalendar.timeZone).string(from: date)
    }

    /// 本地化小时：中文“21”，英文“9 PM”。
    private func hourLabel(_ hour: Int) -> String {
        guard let date = reviewCalendar.date(from: DateComponents(year: 2024, month: 6, day: 15, hour: hour)) else { return "\(hour)" }
        return BearyLocalizedDate.formatter(template: "ha", zhFormat: "H", timeZone: reviewCalendar.timeZone).string(from: date)
    }

    private func monthDayString(from date: Date, timeZone: TimeZone) -> String {
        BearyLocalizedDate.monthDayString(from: date, timeZone: timeZone)
    }

    // MARK: - 各节

    private func buildCover(data: FancyYearData) -> UIView {
        // v12：keyword 上方小太阳（手绘包 icon_sun，染橙，46pt），下方波浪线。
        let sun = UIImageView(image: BearyIconImages.image(named: "icon_sun", pointSize: 46))
        sun.translatesAutoresizingMaskIntoConstraints = false
        sun.tintColor = FancyV12.orange
        sun.contentMode = .scaleAspectFit
        sun.widthAnchor.constraint(equalToConstant: 46).isActive = true
        sun.heightAnchor.constraint(equalToConstant: 46).isActive = true

        let keyword = UILabel()
        keyword.translatesAutoresizingMaskIntoConstraints = false
        keyword.font = BearyDynamicType.annualCappedHeroNameFont()
        keyword.adjustsFontForContentSizeCategory = true
        keyword.textColor = BearyColors.ink
        keyword.textAlignment = .center
        keyword.isHidden = true
        keywordLabel = keyword

        let wave = CoverWaveView()
        wave.translatesAutoresizingMaskIntoConstraints = false
        wave.widthAnchor.constraint(equalToConstant: 150).isActive = true
        wave.heightAnchor.constraint(equalToConstant: 12).isActive = true

        let sub = UILabel()
        sub.translatesAutoresizingMaskIntoConstraints = false
        sub.font = BearyDynamicType.annualPaperSecondaryFont()
        sub.adjustsFontForContentSizeCategory = true
        sub.textColor = BearyColors.gray
        sub.textAlignment = .center
        sub.text = String(
            format: AnnualReportCountCopy.text(.fancyCover, count: data.total),
            "\(data.total)", "\(selectedYear)"
        )

        let stack = UIStackView(arrangedSubviews: [sun, keyword, wave, sub])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.setCustomSpacing(10, after: sun)
        stack.setCustomSpacing(6, after: keyword)
        stack.setCustomSpacing(22, after: wave)
        // Reuse the existing control in the scrollable, free cover. A hidden last
        // arranged view contributes neither its height nor a separate spacer.
        stack.addArrangedSubview(annualReportButton)
        stack.setCustomSpacing(12, after: sub)
        annualReportButton.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
        return stack
    }

    /// 基础段之首：总结一句（与最小版年报同文案 year_review.mini.summary）。
    private func buildSummarySection(data: FancyYearData) -> UIView {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 0
        label.font = BearyDynamicType.annualCappedSecondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.text = String(
            format: NSLocalizedString("year_review.mini.summary", comment: ""),
            selectedYear, data.total, data.longestStreak
        )
        return label
    }

    /// 基础段之二：月度图（与最小版年报同款 BearyMonthlyCharsChartView）。
    private func buildBasicChartSection(data: FancyYearData) -> UIView {
        let title = sectionTitle("year_review.chart_title")
        let chartView = BearyMonthlyCharsChartView()
        chartView.translatesAutoresizingMaskIntoConstraints = false
        chartView.configure(monthlyChars: BearyProfilePersonalLogic.monthlyChars(entries: data.yearEntries, calendar: reviewCalendar))
        let stack = UIStackView(arrangedSubviews: [title, chartView])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        return stack
    }

    /// 基础段之三：词汇指纹主视觉（与最小版年报同款 BearyWordprintView hero 模式）。
    /// 未到前只显「正在统计…」占位行，主视觉藏起；到达后填内容再展开。
    private func buildHeroWordprintSection() -> UIView {
        let wordprintView = BearyWordprintView(mode: .hero)
        wordprintView.translatesAutoresizingMaskIntoConstraints = false
        wordprintView.isHidden = true
        wordprintView.onSelect = { [weak self] item in
            self?.presentWordDetail(item: item)
        }
        heroWordprintView = wordprintView
        let statusRow = wordprintStatusRow(label: &heroWordprintStatusLabel, retryButton: &heroWordprintRetryButton)
        heroWordprintStatusRow = statusRow
        let stack = UIStackView(arrangedSubviews: [statusRow, wordprintView])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(BearySpace.md, after: statusRow)
        return stack
    }

    /// 基础段与完整版新增段之间的分界线。
    private func buildDivider() -> UIView {
        let line = UIView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.backgroundColor = FancyV12.divider
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }

    /// 点词进详情（与最小版年报同款）。
    private func presentWordDetail(item: BearyProfilePersonalLogic.WordprintItem) {
        guard sourceCurrent, presentedViewController == nil else { return }
        let detail = BearyWordprintDetailViewController(item: item, year: selectedYear)
        BearySystemSheet.presentPageSheet(detail, from: self)
    }

    private func buildHourSection(data: FancyYearData) -> UIView? {
        guard let bestHour = data.bestHour else { return nil }
        let title: UIView
        switch bestHour {
        case 0..<6:
            title = sectionTitle(formatKey: "year_review.fancy.most_common_hour_title", NSLocalizedString("year_review.fancy.period_late_night", comment: ""))
        case 6..<12:
            title = sectionTitle(formatKey: "year_review.fancy.most_common_hour_title", NSLocalizedString("year_review.fancy.period_morning", comment: ""))
        case 12..<18:
            title = sectionTitle(formatKey: "year_review.fancy.most_common_hour_title", NSLocalizedString("year_review.fancy.period_afternoon", comment: ""))
        default:
            title = sectionTitle(formatKey: "year_review.fancy.most_common_hour_title", NSLocalizedString("year_review.fancy.period_evening", comment: ""))
        }
        // v12：最佳小时深橙，同 6 小时时段内其余小时浅橙，其余淡条。
        let periodStart = (bestHour / 6) * 6
        let bars = buildBarChart(counts: data.hourCounts, maxBarHeight: 105, barColor: { _, index in
            if index == bestHour { return FancyV12.orange }
            if (periodStart..<(periodStart + 6)).contains(index) { return FancyV12.orangeLight }
            return FancyV12.paleBar
        }, gap: BearySpace.xs, cornerRadius: 4) // beary-lint: allow
        let caption = attributedCaptionLabel(highlightedCaption(
            formatKey: "year_review.fancy.most_common_hour",
            args: [hourLabel(bestHour)],
            highlighted: [0]
        ))
        // 5E 轴标与最高柱篇数：轴行与柱同为 24 等分列（同间距），
        // 0/6/12/18 标钉在对应列中心；最高柱上方标篇数。标签不占列宽，
        // 窄屏下不截断。
        let chart = UIView()
        chart.translatesAutoresizingMaskIntoConstraints = false
        let axisRow = UIStackView()
        axisRow.translatesAutoresizingMaskIntoConstraints = false
        axisRow.axis = .horizontal
        axisRow.distribution = .fillEqually
        axisRow.spacing = BearySpace.xs
        var axisColumns: [UIView] = []
        for _ in 0..<24 {
            let column = UIView()
            column.translatesAutoresizingMaskIntoConstraints = false
            axisRow.addArrangedSubview(column)
            axisColumns.append(column)
        }
        chart.addSubview(bars)
        chart.addSubview(axisRow)
        var chartConstraints: [NSLayoutConstraint] = [
            bars.topAnchor.constraint(equalTo: chart.topAnchor, constant: 20),
            bars.leadingAnchor.constraint(equalTo: chart.leadingAnchor),
            bars.trailingAnchor.constraint(equalTo: chart.trailingAnchor),
            axisRow.topAnchor.constraint(equalTo: bars.bottomAnchor, constant: BearySpace.xs),
            axisRow.leadingAnchor.constraint(equalTo: chart.leadingAnchor),
            axisRow.trailingAnchor.constraint(equalTo: chart.trailingAnchor),
            axisRow.heightAnchor.constraint(equalToConstant: 18),
            axisRow.bottomAnchor.constraint(equalTo: chart.bottomAnchor),
        ]
        for hour in [0, 6, 12, 18] {
            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = BearyDynamicType.annualPaperCaptionFont()
            label.adjustsFontForContentSizeCategory = true
            label.textColor = BearyColors.gray
            label.textAlignment = .center
            label.text = String(hour)
            label.isAccessibilityElement = false
            chart.addSubview(label)
            chartConstraints.append(label.centerXAnchor.constraint(equalTo: axisColumns[hour].centerXAnchor))
            chartConstraints.append(label.centerYAnchor.constraint(equalTo: axisRow.centerYAnchor))
        }
        let peakCount = data.hourCounts.indices.contains(bestHour) ? data.hourCounts[bestHour] : 0
        if peakCount > 0 {
            let peakLabel = UILabel()
            peakLabel.translatesAutoresizingMaskIntoConstraints = false
            peakLabel.font = BearyDynamicType.annualCappedSmallSemiboldFont()
            peakLabel.adjustsFontForContentSizeCategory = true
            peakLabel.textColor = FancyV12.orangeText
            peakLabel.textAlignment = .center
            peakLabel.text = String(peakCount) + " " + AnnualReportCountCopy.text(.entries, count: peakCount)
            chart.addSubview(peakLabel)
            chartConstraints.append(peakLabel.centerXAnchor.constraint(equalTo: axisColumns[bestHour].centerXAnchor))
            chartConstraints.append(peakLabel.bottomAnchor.constraint(equalTo: bars.topAnchor, constant: -2))
        }
        NSLayoutConstraint.activate(chartConstraints)

        let stack = UIStackView(arrangedSubviews: [title, chart, caption])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        stack.setCustomSpacing(BearySpace.xxl, after: chart)
        return stack
    }

    private func buildYearSection(data: FancyYearData) -> UIView {
        let title = sectionTitle("year_review.fancy.year_title")
        let row = statsRow(columns: [
            statColumn(number: "\(data.total)", unit: AnnualReportCountCopy.text(.entries, count: data.total), label: NSLocalizedString("year_review.fancy.stat_entries_label", comment: "")),
            statColumn(number: "\(data.writtenDays.count)", unit: AnnualReportCountCopy.text(.days, count: data.writtenDays.count), label: NSLocalizedString("year_review.fancy.stat_days_label", comment: "")),
            statColumn(number: "\(data.longestStreak)", unit: AnnualReportCountCopy.text(.days, count: data.longestStreak), label: NSLocalizedString("year_review.fancy.stat_streak_label", comment: "")),
        ])

        // v12：差值数字标橙加粗（“比 2025 多写了 9 篇”里的 9）。
        var yoyAttributed: NSAttributedString?
        if let prevTotal = data.prevYearTotal, prevTotal != data.total {
            let key = data.total > prevTotal ? "year_review.fancy.yoy_more" : "year_review.fancy.yoy_less"
            let diff = "\(abs(data.total - prevTotal))"
            yoyAttributed = highlightedCaption(formatKey: key, args: ["\(selectedYear - 1)", diff], highlighted: [1])
        } else if let prevTotal = data.prevYearTotal, prevTotal == data.total {
            yoyAttributed = highlightedCaption(formatKey: "year_review.fancy.yoy_same", args: ["\(selectedYear - 1)"], highlighted: [])
        }
        let yoy: UILabel?
        if let yoyAttributed {
            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = BearyDynamicType.annualPaperCaptionFont()
            label.adjustsFontForContentSizeCategory = true
            label.textColor = BearyColors.gray
            label.attributedText = yoyAttributed
            label.numberOfLines = 0
            yoy = label
        } else {
            yoy = nil
        }

        let heatmap = BearyYearReviewMiniHeatmapView()
        heatmap.translatesAutoresizingMaskIntoConstraints = false
        heatmap.configure(
            dayCounts: BearyHeatmapView.allDayCounts(from: data.yearEntries),
            earliestMs: data.yearEntries.compactMap({ $0.createdAt }).min(),
            year: selectedYear,
            timeZone: reviewCalendar.timeZone
        )
        heatmap.isAccessibilityElement = true
        heatmap.accessibilityLabel = String(
            format: NSLocalizedString("year_review.mini.accessibility_format", comment: ""),
            selectedYear, data.writtenDays.count, data.bestMonthEntryCount)
        let legendLabel = UILabel()
        legendLabel.translatesAutoresizingMaskIntoConstraints = false
        legendLabel.font = BearyDynamicType.annualCappedSecondaryFont()
        legendLabel.adjustsFontForContentSizeCategory = true
        legendLabel.textColor = BearyColors.gray
        legendLabel.text = NSLocalizedString("year_review.mini.legend", comment: "")
        let heatmapStack = UIStackView(arrangedSubviews: [heatmap, legendLabel])
        heatmapStack.translatesAutoresizingMaskIntoConstraints = false
        heatmapStack.axis = .vertical
        heatmapStack.spacing = BearySpace.sm

        var stackItems: [UIView] = [title, row]
        if let yoy {
            stackItems.append(yoy)
        }
        stackItems.append(heatmapStack)
        let stack = UIStackView(arrangedSubviews: stackItems)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        if let yoy {
            stack.setCustomSpacing(18, after: row)
            stack.setCustomSpacing(32, after: yoy)
        } else {
            stack.setCustomSpacing(32, after: row)
        }
        return stack
    }

    private func buildRhythmSection(data: FancyYearData) -> UIView {
        let title = sectionTitle("year_review.fancy.rhythm_title")
        // 留灯：只留平均节奏一栏，最久空缺（断了几天）不再显示。
        // 一位小数恒显示小数位；英文 1.0 days 仍属于复数。
        let row = statsRow(columns: [
            statColumn(number: oneDecimalString(data.averageDaysPerEntry), unit: NSLocalizedString("year_review.fancy.unit_days", comment: ""), label: NSLocalizedString("year_review.fancy.rhythm_avg_label", comment: "")),
        ])
        let stack = UIStackView(arrangedSubviews: [title, row])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        if let mostDay = data.mostWrittenDay {
            let line = captionLabel(String(
                format: AnnualReportCountCopy.text(.fancyMostDay, count: mostDay.count),
                monthDayString(from: mostDay.date, timeZone: reviewCalendar.timeZone),
                "\(mostDay.count)"
            ))
            stack.addArrangedSubview(line)
            stack.setCustomSpacing(18, after: row)
        }
        return stack
    }

    private func buildLateNightSection(data: FancyYearData) -> UIView? {
        guard let lateNight = data.lateNight else { return nil }
        let title = sectionTitle("year_review.fancy.late_night_title")
        let bigLine = UILabel()
        bigLine.translatesAutoresizingMaskIntoConstraints = false
        bigLine.font = BearyDynamicType.annualCappedHeroNameFont()
        bigLine.adjustsFontForContentSizeCategory = true
        bigLine.textColor = BearyColors.ink
        bigLine.text = String(
            format: NSLocalizedString("year_review.fancy.late_night_time", comment: ""),
            BearyLocalizedDate.timeString(from: lateNight.date, timeZone: lateNight.entry.diaryTimeZone)
        )
        // v12：时间右侧月亮＋小星（手绘包 icon_moon 染橙 34pt，右上 10pt 四角星）。
        let moon = moonDecoration()
        bigLine.setContentHuggingPriority(.required, for: .horizontal)
        bigLine.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        moon.setContentHuggingPriority(.required, for: .horizontal)
        moon.setContentCompressionResistancePriority(.required, for: .horizontal)
        let timeSpacer = UIView()
        timeSpacer.translatesAutoresizingMaskIntoConstraints = false
        timeSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let timeRow = UIStackView(arrangedSubviews: [bigLine, moon, timeSpacer])
        timeRow.translatesAutoresizingMaskIntoConstraints = false
        timeRow.axis = .horizontal
        timeRow.alignment = .center
        timeRow.spacing = 10 // beary-lint: allow
        let lateNightDate = monthDayString(from: lateNight.date, timeZone: lateNight.entry.diaryTimeZone)
        let caption = captionLabel(isPastYear
            ? String(format: AnnualReportCountCopy.text(.fancyNightPast, count: lateNight.lateDays),
                     lateNightDate, selectedYear, "\(lateNight.lateDays)")
            : String(format: AnnualReportCountCopy.text(.fancyNightCurrent, count: lateNight.lateDays),
                     lateNightDate, "\(lateNight.lateDays)"))

        let stack = UIStackView(arrangedSubviews: [title, timeRow, caption])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        stack.setCustomSpacing(BearySpace.xxl, after: timeRow)
        return stack
    }

    /// 月亮装饰：icon_moon 染橙＋右上一颗 10pt 四角星，34×34。
    private func moonDecoration() -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.widthAnchor.constraint(equalToConstant: 34).isActive = true
        container.heightAnchor.constraint(equalToConstant: 34).isActive = true
        let moon = UIImageView(image: BearyIconImages.image(named: "icon_moon", pointSize: 34))
        moon.translatesAutoresizingMaskIntoConstraints = false
        moon.tintColor = FancyV12.orange
        moon.contentMode = .scaleAspectFit
        container.addSubview(moon)
        NSLayoutConstraint.activate([
            moon.topAnchor.constraint(equalTo: container.topAnchor),
            moon.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            moon.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            moon.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        let star = SparkleView(size: 10, color: FancyV12.orange)
        star.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(star)
        NSLayoutConstraint.activate([
            star.widthAnchor.constraint(equalToConstant: 10),
            star.heightAnchor.constraint(equalToConstant: 10),
            star.topAnchor.constraint(equalTo: container.topAnchor, constant: 1),
            star.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -1),
        ])
        return container
    }

    private func buildCharsSection(data: FancyYearData) -> UIView {
        let title = sectionTitleView(text: fancyText("year_review.fancy.chars_section_title", pastKey: "year_review.fancy.chars_section_title_past"))
        let row = statsRow(columns: [
            statColumn(number: decimalString(data.totalChars), unit: AnnualReportCountCopy.text(.fancyChars, count: data.totalChars), label: String(
                format: AnnualReportCountCopy.text(.fancyShortest, count: data.shortestChars),
                decimalString(data.averageCharsPerEntry), decimalString(data.shortestChars)
            )),
        ])
        let stack = UIStackView(arrangedSubviews: [title, row])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        if let longest = data.longestEntry {
            let line = UILabel()
            line.translatesAutoresizingMaskIntoConstraints = false
            line.font = BearyDynamicType.annualPaperCaptionFont()
            line.adjustsFontForContentSizeCategory = true
            line.textColor = BearyColors.gray
            line.text = String(
                format: AnnualReportCountCopy.text(.fancyLongest, count: longest.chars),
                decimalString(longest.chars),
                monthDayString(from: longest.date, timeZone: longest.entry.diaryTimeZone)
            )
            line.numberOfLines = 0
            stack.addArrangedSubview(line)
            stack.setCustomSpacing(18, after: row)
        }
        return stack
    }

    private func buildSeasonsSection() -> UIView {
        let title = sectionTitle("year_review.fancy.seasons_title")
        let rowsStack = UIStackView()
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.axis = .horizontal
        rowsStack.distribution = .fillEqually
        rowsStack.spacing = BearySpace.md
        seasonsRowsStack = rowsStack
        let statusRow = wordprintStatusRow(label: &seasonsStatusLabel, retryButton: &seasonsRetryButton)
        seasonsStatusRow = statusRow

        let stack = UIStackView(arrangedSubviews: [title, statusRow, rowsStack])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        stack.setCustomSpacing(BearySpace.md, after: statusRow)
        return stack
    }

    private func seasonColumn(season: Season, word: String?) -> UIView {
        let seasonLabel = UILabel()
        seasonLabel.translatesAutoresizingMaskIntoConstraints = false
        seasonLabel.font = BearyDynamicType.annualPaperCaptionFont()
        seasonLabel.adjustsFontForContentSizeCategory = true
        seasonLabel.textColor = BearyColors.gray
        seasonLabel.textAlignment = .center
        seasonLabel.text = NSLocalizedString(season.labelKey, comment: "")

        let stack = UIStackView(arrangedSubviews: [seasonLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .fill
        if word == nil {
            let placeholder = UILabel()
            placeholder.translatesAutoresizingMaskIntoConstraints = false
            placeholder.font = BearyDynamicType.annualCappedHeroNameFont()
            placeholder.adjustsFontForContentSizeCategory = true
            placeholder.textColor = FancyV12.divider
            placeholder.textAlignment = .center
            placeholder.text = "–"
            stack.addArrangedSubview(placeholder)
            stack.setCustomSpacing(10, after: seasonLabel)
        }
        if let word = word {
            let wordLabel = UILabel()
            wordLabel.translatesAutoresizingMaskIntoConstraints = false
            wordLabel.font = BearyDynamicType.annualCappedHeroNameFont()
            wordLabel.adjustsFontForContentSizeCategory = true
            // 长词最多两行换行，不缩字号（与年报词标签同口径）。
            wordLabel.numberOfLines = 2
            wordLabel.lineBreakMode = .byWordWrapping
            // v12：四季各一色——春粉、夏橙、秋金、冬蓝。
            wordLabel.textColor = seasonWordColor(season)
            wordLabel.textAlignment = .center
            wordLabel.text = word
            stack.addArrangedSubview(wordLabel)
            stack.setCustomSpacing(10, after: seasonLabel)
        }
        return stack
    }

    /// 季节词颜色（v12 mockup）：春粉、夏橙、秋金、冬蓝。
    private func seasonWordColor(_ season: Season) -> UIColor {
        switch season {
        case .spring: return FancyV12.springPink
        case .summer: return FancyV12.orange
        case .autumn: return FancyV12.autumnGold
        case .winter: return FancyV12.winterBlue
        }
    }

    private func buildTagsSection(data: FancyYearData) -> UIView? {
        guard !data.topTags.isEmpty else { return nil }
        let title = sectionTitle("year_review.fancy.top_tags_title")
        let maxCount = data.topTags.map({ $0.count }).max() ?? 1

        let rowsStack = UIStackView()
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.axis = .vertical
        for (index, tag) in data.topTags.enumerated() {
            let tagLabel = UILabel()
            tagLabel.translatesAutoresizingMaskIntoConstraints = false
            tagLabel.font = BearyDynamicType.annualCappedSmallSemiboldFont()
            tagLabel.adjustsFontForContentSizeCategory = true
            // 长标签最多两行换行，不缩字号；列宽先让、轨道不挤出屏。
            tagLabel.numberOfLines = 2
            tagLabel.lineBreakMode = .byWordWrapping
            tagLabel.textColor = BearyColors.ink
            tagLabel.text = tag.name
            tagLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
            tagLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 140).isActive = true
            tagLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let countLabel = UILabel()
            countLabel.translatesAutoresizingMaskIntoConstraints = false
            countLabel.font = BearyDynamicType.annualPaperSecondaryFont()
            countLabel.adjustsFontForContentSizeCategory = true
            countLabel.numberOfLines = 1
            countLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            countLabel.textColor = BearyColors.gray
            countLabel.text = String(format: AnnualReportCountCopy.text(.fancyWordDocs, count: tag.count), "\(tag.count)")
            countLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true

            // v12：淡色轨道＋橙色渐变填充（浅橙→主橙），按占比宽，最小 4pt 可见。
            let track = UIView()
            track.translatesAutoresizingMaskIntoConstraints = false
            track.backgroundColor = FancyV12.track
            track.layer.cornerRadius = 4 // beary-lint: allow
            track.heightAnchor.constraint(equalToConstant: 8).isActive = true
            track.widthAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
            let fill = OrangeGradientView()
            fill.translatesAutoresizingMaskIntoConstraints = false
            fill.layer.cornerRadius = 4 // beary-lint: allow
            fill.clipsToBounds = true
            track.addSubview(fill)
            let fillWidth = fill.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: CGFloat(tag.count) / CGFloat(max(maxCount, 3)))
            fillWidth.priority = .defaultHigh
            fillWidth.isActive = true
            fill.widthAnchor.constraint(greaterThanOrEqualToConstant: 4).isActive = true
            NSLayoutConstraint.activate([
                fill.topAnchor.constraint(equalTo: track.topAnchor),
                fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
                fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            ])

            let row = UIStackView(arrangedSubviews: [tagLabel, countLabel, track])
            row.translatesAutoresizingMaskIntoConstraints = false
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = BearySpace.sm
            rowsStack.addArrangedSubview(row)
            if index > 0 {
                rowsStack.setCustomSpacing(30, after: rowsStack.arrangedSubviews[index - 1])
            }
        }

        let stack = UIStackView(arrangedSubviews: [title, rowsStack])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        return stack
    }

    private func buildCitiesSection(data: FancyYearData) -> UIView? {
        guard let topCity = data.cities.first else { return nil }
        let title = sectionTitle(formatKey: "year_review.fancy.cities_title", int: data.cities.count)
        // 大数字行是“城市名 · N 篇”：statColumn 的单位位放不下这句，直接拼富文本。
        let cityNumberLabel = UILabel()
        cityNumberLabel.translatesAutoresizingMaskIntoConstraints = false
        cityNumberLabel.font = BearyDynamicType.annualCappedYearReviewStatFont()
        cityNumberLabel.adjustsFontForContentSizeCategory = true
        cityNumberLabel.textColor = BearyColors.ink
        let cityText = NSMutableAttributedString(string: topCity.name, attributes: [.font: BearyDynamicType.annualCappedYearReviewStatFont()])
        cityText.append(NSAttributedString(
            string: " · " + String(format: AnnualReportCountCopy.text(.fancyWordDocs, count: topCity.count), "\(topCity.count)"),
            attributes: [.font: BearyDynamicType.annualCappedSmallSemiboldFont()]
        ))
        // 长城市名换行不缩字号（与年报城市同口径）。
        cityNumberLabel.numberOfLines = 0
        cityNumberLabel.lineBreakMode = .byWordWrapping
        cityNumberLabel.attributedText = cityText
        let cityLabel = UILabel()
        cityLabel.translatesAutoresizingMaskIntoConstraints = false
        cityLabel.font = BearyDynamicType.annualPaperCaptionFont()
        cityLabel.adjustsFontForContentSizeCategory = true
        cityLabel.textColor = BearyColors.gray
        cityLabel.numberOfLines = 0
        cityLabel.text = String(format: NSLocalizedString("year_review.fancy.top_city_label", comment: ""), topCity.name)
        let cityColumn = UIStackView(arrangedSubviews: [cityNumberLabel, cityLabel])
        cityColumn.translatesAutoresizingMaskIntoConstraints = false
        cityColumn.axis = .vertical
        cityColumn.setCustomSpacing(BearySpace.sm, after: cityNumberLabel)
        let cityRow = UIStackView(arrangedSubviews: [cityColumn])
        cityRow.translatesAutoresizingMaskIntoConstraints = false
        cityRow.axis = .horizontal

        let stack = UIStackView(arrangedSubviews: [title, cityRow])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        let others = data.cities.dropFirst()
        if !others.isEmpty {
            let separator = NSLocalizedString("year_review.fancy.list_separator", comment: "")
            let line = UILabel()
            line.translatesAutoresizingMaskIntoConstraints = false
            line.font = BearyDynamicType.annualPaperCaptionFont()
            line.adjustsFontForContentSizeCategory = true
            line.textColor = BearyColors.gray
            line.text = String(
                format: NSLocalizedString("year_review.fancy.other_cities", comment: ""),
                others.map({ $0.name }).joined(separator: separator)
            )
            line.numberOfLines = 0
            stack.addArrangedSubview(line)
            stack.setCustomSpacing(18, after: cityRow)
        }
        return stack
    }

    private func buildPhotosSection(data: FancyYearData) -> UIView? {
        guard data.totalPhotos > 0 else { return nil }
        let title = sectionTitle("year_review.fancy.photos_title")
        var labelText = ""
        if let mostPhotos = data.mostPhotosEntry {
            labelText = String(
                format: NSLocalizedString("year_review.fancy.most_photos_label", comment: ""),
                "\(mostPhotos.count)",
                monthDayString(from: mostPhotos.date, timeZone: mostPhotos.entry.diaryTimeZone)
            )
        }
        let row = statsRow(columns: [
            statColumn(number: "\(data.totalPhotos)", unit: AnnualReportCountCopy.text(.fancyPhotos, count: data.totalPhotos), label: labelText),
        ])

        let grid = UIStackView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.axis = .vertical
        grid.spacing = BearySpace.sm
        for rowIndex in 0..<2 {
            let rowStack = UIStackView()
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            rowStack.axis = .horizontal
            rowStack.distribution = .fillEqually
            rowStack.spacing = BearySpace.sm
            for columnIndex in 0..<6 {
                let month = rowIndex * 6 + columnIndex + 1
                rowStack.addArrangedSubview(photoCell(month: month, photo: data.monthlyPhotos[month]))
            }
            grid.addArrangedSubview(rowStack)
        }

        let emptyMonths = data.emptyPhotoMonths
        let caption: String
        if emptyMonths.isEmpty {
            caption = NSLocalizedString("year_review.fancy.photos_caption_all", comment: "")
        } else if emptyMonths.count <= 3 {
            let separator = NSLocalizedString("year_review.fancy.list_separator", comment: "")
            caption = isPastYear
                ? String(format: NSLocalizedString("year_review.fancy.photos_caption_empty_past", comment: ""),
                         selectedYear)
                : String(format: NSLocalizedString("year_review.fancy.photos_caption_empty", comment: ""),
                         emptyMonths.map({ monthName($0) }).joined(separator: separator))
        } else {
            caption = String(
                format: NSLocalizedString("year_review.fancy.photos_caption_many_empty", comment: ""),
                "\(emptyMonths.count)"
            )
        }

        let stack = UIStackView(arrangedSubviews: [title, row, grid, captionLabel(caption)])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        stack.setCustomSpacing(28, after: row)
        stack.setCustomSpacing(BearySpace.xxl, after: grid)
        return stack
    }

    /// 照片格：有图载缩略图（点按进那篇日记），没图留空框＋月份名。
    private func photoCell(month: Int, photo: FancyYearData.MonthPhoto?) -> UIView {
        let cell = UIStackView()
        cell.translatesAutoresizingMaskIntoConstraints = false
        cell.axis = .vertical
        cell.alignment = .fill

        let monthLabel = UILabel()
        monthLabel.translatesAutoresizingMaskIntoConstraints = false
        monthLabel.font = BearyDynamicType.annualPaperCaptionFont()
        monthLabel.adjustsFontForContentSizeCategory = true
        // 月份名最多两行换行，不缩字号。
        monthLabel.numberOfLines = 2
        monthLabel.lineBreakMode = .byWordWrapping
        monthLabel.textColor = BearyColors.gray
        monthLabel.textAlignment = .center
        monthLabel.text = monthName(month)

        if sourceCurrent, let photo = photo, photo.entry.isContentExposable, let key = photo.imageKey, let url = BearyImageURLs.imageURL(key: key, thumb: BearyImageLoader.shared.shouldUseThumbnailOnly(forKey: key)) {
            let button = UIButton(type: .custom)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.backgroundColor = FancyV12.card
            button.layer.cornerRadius = BearyCorners.small
            button.clipsToBounds = true
            button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true
            button.accessibilityLabel = String(format: NSLocalizedString("year_review.fancy.photo_month_accessibility", comment: ""), monthName(month))
            button.accessibilityIdentifier = photo.entry.id ?? ""
            button.addTarget(self, action: #selector(entryCardTapped(_:)), for: .touchUpInside)
            button.bearyAddPressFeedback()

            let imageView = UIImageView()
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.isAccessibilityElement = false
            button.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.topAnchor.constraint(equalTo: button.topAnchor),
                imageView.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                imageView.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            ])
            let retry = bearyFeedRetryButton(target: self, action: #selector(photoRetryTapped(_:)))
            button.addSubview(retry)
            NSLayoutConstraint.activate([
                retry.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                retry.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                retry.widthAnchor.constraint(equalToConstant: 28),
                retry.heightAnchor.constraint(equalToConstant: 28),
            ])
            bearyFeedLoadImage(into: imageView, url: url, retryButton: retry, downsampleToWidth: 360) { [weak self, weak imageView] _ in
                guard self?.sourceCurrent == true else { imageView?.bearySetImage(url: nil); return }
            }
            cell.addArrangedSubview(button)
        } else {
            // v12：空月是卡片底＋虚线框（mockup 的 2 月格），不是实线描边。
            let empty = DashedBorderView()
            empty.translatesAutoresizingMaskIntoConstraints = false
            empty.backgroundColor = FancyV12.card
            empty.layer.cornerRadius = BearyCorners.small
            empty.heightAnchor.constraint(equalTo: empty.widthAnchor).isActive = true
            empty.isAccessibilityElement = true
            empty.accessibilityLabel = String(format: NSLocalizedString("year_review.fancy.photo_month_empty_accessibility", comment: ""), monthName(month))
            cell.addArrangedSubview(empty)
        }
        cell.addArrangedSubview(monthLabel)
        cell.setCustomSpacing(6, after: cell.arrangedSubviews[0])
        return cell
    }

    private func buildOneEntrySection(data: FancyYearData) -> UIView? {
        guard let entry = data.firstEntryWithContent else { return nil }
        let title = sectionTitleView(text: fancyText("year_review.fancy.one_entry_title", pastKey: "year_review.fancy.one_entry_title_past"))
        let meta = monthDayString(from: Date(millisecondsSince1970: entry.createdAt ?? 0), timeZone: entry.diaryTimeZone)
        guard let card = quoteCard(entry: entry, meta: meta) else { return nil }
        let stack = UIStackView(arrangedSubviews: [title, card])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        return stack
    }

    /// 引用卡：正文走 BearyText 转换器（[mood:]/[gif:] 记号转内联图），
    /// 最多三行；点按收起本页再打开那篇日记。
    private func quoteCard(entry: Entry, meta: String) -> UIButton? {
        guard let content = entry.content, !content.trimmed.isEmpty else { return nil }
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.backgroundColor = FancyV12.card
        button.layer.cornerRadius = BearyCorners.groupedCard
        button.layer.borderWidth = 1
        button.layer.borderColor = FancyV12.cardBorder.cgColor
        // v12：暖色柔影（mockup：0 8 26 rgba(180,120,60,.10)），阴影要露出来所以不裁剪。
        button.layer.shadowColor = UIColor(red: 180 / 255, green: 120 / 255, blue: 60 / 255, alpha: 0.10).cgColor
        button.layer.shadowOffset = CGSize(width: 0, height: 8)
        button.layer.shadowRadius = 12
        button.layer.shadowOpacity = 1
        button.clipsToBounds = false
        button.accessibilityLabel = NSLocalizedString("year_review.fancy.open_entry", comment: "")
        button.accessibilityIdentifier = entry.id ?? ""
        button.addTarget(self, action: #selector(entryCardTapped(_:)), for: .touchUpInside)
        button.bearyAddPressFeedback()

        let bodyLabel = UILabel()
        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        bodyLabel.numberOfLines = 3
        let quoteFont = BearyDynamicType.annualCappedYearReviewQuoteFont()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = quoteFont.lineHeight * 0.36
        bodyLabel.attributedText = BearyText.inlineAttributedText(
            from: content,
            font: quoteFont,
            color: BearyColors.ink,
            paragraphStyle: paragraph,
            dark: traitCollection.userInterfaceStyle == .dark,
            gifImageKeys: entry.images ?? []
        )

        let metaLabel = UILabel()
        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = BearyDynamicType.annualPaperCaptionFont()
        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.textColor = BearyColors.gray
        metaLabel.text = meta

        // v12：卡片顶一行 44pt 橙色引号（mockup 的 “）。
        let quoteLabel = UILabel()
        quoteLabel.translatesAutoresizingMaskIntoConstraints = false
        quoteLabel.font = quoteFont.withSize(44)
        quoteLabel.textColor = FancyV12.orange
        quoteLabel.text = "“"

        let inner = UIStackView(arrangedSubviews: [quoteLabel, bodyLabel, metaLabel])
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.axis = .vertical
        inner.setCustomSpacing(12, after: quoteLabel)
        inner.setCustomSpacing(BearySpace.lg, after: bodyLabel)
        button.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: button.topAnchor, constant: 20),
            inner.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 16),
            inner.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -16),
            inner.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -20),
        ])
        return button
    }

    // MARK: - 条形图

    /// 24 小时条／12 月份条共用：等宽条底对齐，最高条 105／90pt，
    /// 零值留 2pt 短桩，底部 1pt 基线。
    private func buildBarChart(counts: [Int], maxBarHeight: CGFloat, barColor: (Int, Int) -> UIColor, gap: CGFloat, cornerRadius: CGFloat = 2) -> UIView {
        let maxCount = counts.max() ?? 0
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.heightAnchor.constraint(equalToConstant: maxBarHeight + 7).isActive = true

        let baseline = UIView()
        baseline.translatesAutoresizingMaskIntoConstraints = false
        baseline.backgroundColor = FancyV12.divider
        container.addSubview(baseline)
        NSLayoutConstraint.activate([
            baseline.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            baseline.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            baseline.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            baseline.heightAnchor.constraint(equalToConstant: 1),
        ])

        let barsStack = UIStackView()
        barsStack.translatesAutoresizingMaskIntoConstraints = false
        barsStack.axis = .horizontal
        barsStack.distribution = .fillEqually
        barsStack.alignment = .bottom
        barsStack.spacing = gap
        container.addSubview(barsStack)
        NSLayoutConstraint.activate([
            barsStack.topAnchor.constraint(equalTo: container.topAnchor),
            barsStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            barsStack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            barsStack.bottomAnchor.constraint(equalTo: baseline.topAnchor),
        ])
        for (index, count) in counts.enumerated() {
            let height: CGFloat
            if maxCount <= 0 {
                height = 2
            } else {
                height = max(2, CGFloat(count) / CGFloat(maxCount) * maxBarHeight)
            }
            let bar = UIView()
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.backgroundColor = barColor(count, index)
            bar.layer.cornerRadius = cornerRadius
            bar.heightAnchor.constraint(equalToConstant: height).isActive = true
            barsStack.addArrangedSubview(bar)
        }
        return container
    }

    // MARK: - 点按

    @objc private func entryCardTapped(_ sender: UIButton) {
        guard sourceCurrent, let entryId = sender.accessibilityIdentifier, !entryId.isEmpty,
              let entry = filteredEntries.first(where: { $0.id == entryId && $0.isContentExposable }) else { return }
        let open = onOpenEntry
        let proof = reviewSource
        dismiss(animated: BearyMotion.animated(true)) {
            guard proof?.current != false else { return }
            open?(entry)
        }
    }

    @objc private func photoRetryTapped(_ sender: BearyFeedRetryButton) {
        guard sourceCurrent, sender.isDescendant(of: view) else { return }
        bearyFeedPerformRetry(sender)
    }

    // MARK: - 数据聚合

    /// 当年全部数字的唯一算处：只读当年可见条目，时区口径见各字段注释。
    private struct FancyYearData {
        struct DayCount {
            var date: Date
            var count: Int
        }
        struct LongestEntry {
            var entry: Entry
            var chars: Int
            var date: Date
        }
        struct LateNight {
            var entry: Entry
            var date: Date
            var lateDays: Int
        }
        struct TagCount {
            var name: String
            var count: Int
        }
        struct CityCount {
            var name: String
            var count: Int
        }
        struct PhotoCount {
            var entry: Entry
            var count: Int
            var date: Date
        }
        struct MonthPhoto {
            var entry: Entry
            var imageKey: String?
        }

        let yearEntries: [Entry]
        let total: Int
        let writtenDays: Set<Date>
        let longestStreak: Int
        let prevYearTotal: Int?
        let hourCounts: [Int]
        let bestHour: Int?
        let averageDaysPerEntry: Double
        let mostWrittenDay: DayCount?
        let bestMonthEntryCount: Int
        let lateNight: LateNight?
        let totalChars: Int
        let averageCharsPerEntry: Int
        let shortestChars: Int
        let longestEntry: LongestEntry?
        let topTags: [TagCount]
        let cities: [CityCount]
        let totalPhotos: Int
        let mostPhotosEntry: PhotoCount?
        let monthlyPhotos: [Int: MonthPhoto]
        let emptyPhotoMonths: [Int]
        let firstEntryWithContent: Entry?

        init(entries: [Entry], year: Int, now: Date = Date()) {
            // 未来篇不进年度回顾聚合（11-N1）：总篇数／天数／连续／
            // 同比今年侧与各内容派生同走一处截断；同比去年侧同月同日
            // 截断不变，两侧口径才公平。
            let entries = BearyReviewCutoff.entries(entries, now: now)
            let calendar = BearyProfilePersonalLogic.reviewCalendar(entries: entries)
            let yearEntries = BearyProfilePersonalLogic.yearEntries(entries: entries, year: year, calendar: calendar)
            self.yearEntries = yearEntries
            total = yearEntries.count

            // 写作天数／最长连续：回顾口径日去重，与最小版年报同口径。
            var days = Set<Date>()
            for entry in yearEntries {
                guard let day = BearyProfilePersonalLogic.entryDayStart(entry, calendar: calendar) else { continue }
                days.insert(day)
            }
            writtenDays = days
            longestStreak = BearyProfilePersonalLogic.longestStreak(writtenDays: days, calendar: calendar)

            // 同比同口径（08 R4）：今年未走完时，去年只数到去年同月同日，
            // 不拿今年迄今比去年全年。
            let prevEntries = BearyProfilePersonalLogic.yearEntries(entries: entries, year: year - 1, calendar: calendar)
            let prevCount: Int
            if calendar.component(.year, from: now) == year {
                let todayParts = calendar.dateComponents([.month, .day], from: now)
                prevCount = prevEntries.filter { entry in
                    guard let createdAt = entry.createdAt else { return false }
                    let parts = entry.diaryCalendar.dateComponents(
                        [.month, .day], from: Date(millisecondsSince1970: createdAt))
                    guard let month = parts.month, let day = parts.day,
                          let todayMonth = todayParts.month, let todayDay = todayParts.day else { return false }
                    return month < todayMonth || (month == todayMonth && day <= todayDay)
                }.count
            } else {
                prevCount = prevEntries.count
            }
            prevYearTotal = prevCount > 0 ? prevCount : nil

            // 小时分布：按各篇自身时区（用户写下那篇时的本地时间）。
            var hours = [Int](repeating: 0, count: 24)
            for entry in yearEntries {
                guard let createdAt = entry.createdAt else { continue }
                let date = Date(millisecondsSince1970: createdAt)
                hours[entry.diaryCalendar.component(.hour, from: date)] += 1
            }
            hourCounts = hours
            // 与统计卡 bestSlot 同门槛（08 R8）：至少2篇且严格领先，
            // 单篇/并列不宣称「最常写在X点」。
            let sortedHours = hours.sorted(by: >)
            if let top = sortedHours.first, top >= 2,
               sortedHours.count < 2 || sortedHours[1] < top {
                bestHour = hours.firstIndex(of: top)
            } else {
                bestHour = nil
            }

            // 平均每 N 天写一篇：今年已过天数 / 篇数，往年全年 / 篇数。
            let elapsedDays = BearyProfilePersonalLogic.elapsedDaysInYear(year: year, calendar: calendar, now: now)
            averageDaysPerEntry = total > 0 ? Double(elapsedDays) / Double(total) : 0

            // 写得最多的一天：回顾口径日计数；平手取最早一天。
            var dayCounts: [Date: Int] = [:]
            for entry in yearEntries {
                guard let day = BearyProfilePersonalLogic.entryDayStart(entry, calendar: calendar) else { continue }
                dayCounts[day, default: 0] += 1
            }
            if let best = dayCounts.max(by: { a, b in
                if a.value != b.value { return a.value < b.value }
                return a.key > b.key
            }) {
                mostWrittenDay = DayCount(date: best.key, count: best.value)
            } else {
                mostWrittenDay = nil
            }

            var monthEntryCounts = [Int](repeating: 0, count: 12)
            for entry in yearEntries {
                guard let createdAt = entry.createdAt else { continue }
                let month = entry.diaryCalendar.component(.month, from: Date(millisecondsSince1970: createdAt))
                if (1...12).contains(month) { monthEntryCounts[month - 1] += 1 }
            }
            bestMonthEntryCount = monthEntryCounts.max() ?? 0

            // 深夜（00:00–05:00，按各篇自身时区）：最晚的一篇＋深夜写过的天数。
            var latest: (entry: Entry, date: Date, minutes: Int)?
            var lateDaySet = Set<Date>()
            for entry in yearEntries {
                guard let createdAt = entry.createdAt else { continue }
                let date = Date(millisecondsSince1970: createdAt)
                let hour = entry.diaryCalendar.component(.hour, from: date)
                guard hour < 5 else { continue }
                let minutes = hour * 60 + entry.diaryCalendar.component(.minute, from: date)
                if let day = BearyProfilePersonalLogic.entryDayStart(entry, calendar: calendar) {
                    lateDaySet.insert(day)
                }
                if !entry.isFaceLocked, let current = latest {
                    if minutes > current.minutes || (minutes == current.minutes && createdAt > (current.entry.createdAt ?? 0)) {
                        latest = (entry, date, minutes)
                    }
                } else if !entry.isFaceLocked {
                    latest = (entry, date, minutes)
                }
            }
            if let latest = latest {
                lateNight = LateNight(entry: latest.entry, date: latest.date, lateDays: lateDaySet.count)
            } else {
                lateNight = nil
            }

            // 字数：正文 content.count，标题不计；最短／最长只算写了字的篇。
            var chars = 0
            var withText: [(entry: Entry, count: Int, date: Date)] = []
            for entry in yearEntries where !entry.isFaceLocked {
                let count = BearyText.plainTextWithoutInlineTokens(entry.content ?? "").count
                chars += count
                if count > 0, let createdAt = entry.createdAt {
                    withText.append((entry, count, Date(millisecondsSince1970: createdAt)))
                }
            }
            totalChars = chars
            let unlockedCount = yearEntries.filter { !$0.isFaceLocked }.count
            averageCharsPerEntry = unlockedCount > 0 ? Int((Double(chars) / Double(unlockedCount)).rounded()) : 0
            shortestChars = withText.map({ $0.count }).min() ?? 0
            if let longest = withText.max(by: { a, b in
                if a.count != b.count { return a.count < b.count }
                return a.date > b.date
            }) {
                longestEntry = LongestEntry(entry: longest.entry, chars: longest.count, date: longest.date)
            } else {
                longestEntry = nil
            }

            // 标签：按篇计（同一篇里同一标签只计一次）；平手按先出现。
            var tagCounts: [String: Int] = [:]
            var tagFirstSeen: [String: Int] = [:]
            var tagOrder = 0
            for entry in yearEntries where !entry.isFaceLocked {
                var seenTags = Set<String>()
                for tag in entry.tags ?? [] where seenTags.insert(tag).inserted {
                    tagOrder += 1
                    if tagFirstSeen[tag] == nil { tagFirstSeen[tag] = tagOrder }
                    tagCounts[tag, default: 0] += 1
                }
            }
            topTags = tagCounts.map { TagCount(name: $0.key, count: $0.value) }.sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return (tagFirstSeen[$0.name] ?? 0) < (tagFirstSeen[$1.name] ?? 0)
            }.prefix(3).map { $0 }

            // 城市：只认市级归一结果，精确地点名不进城市榜；平手按先出现。
            var cityCounts: [String: Int] = [:]
            var cityFirstSeen: [String: Int] = [:]
            var cityOrder = 0
            for entry in yearEntries where !entry.isFaceLocked {
                guard let city = BearyLocationDisplay.normalizedCityName(city: entry.locationCity, name: entry.locationName) else { continue }
                cityOrder += 1
                if cityFirstSeen[city] == nil { cityFirstSeen[city] = cityOrder }
                cityCounts[city, default: 0] += 1
            }
            cities = cityCounts.map { CityCount(name: $0.key, count: $0.value) }.sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return (cityFirstSeen[$0.name] ?? 0) < (cityFirstSeen[$1.name] ?? 0)
            }

            // 照片：总数＋照片最多的一篇（平手取最近）＋每月首张（每月最早的有图篇）。
            var photoTotal = 0
            var mostPhotos: PhotoCount?
            for entry in yearEntries {
                let count = entry.images?.count ?? 0
                if !entry.isFaceLocked { photoTotal += count }
                if !entry.isFaceLocked, count > 0, let createdAt = entry.createdAt {
                    let date = Date(millisecondsSince1970: createdAt)
                    if let current = mostPhotos {
                        if count > current.count || (count == current.count && createdAt > (current.entry.createdAt ?? 0)) {
                            mostPhotos = PhotoCount(entry: entry, count: count, date: date)
                        }
                    } else {
                        mostPhotos = PhotoCount(entry: entry, count: count, date: date)
                    }
                }
            }
            totalPhotos = photoTotal
            mostPhotosEntry = mostPhotos
            var monthly: [Int: MonthPhoto] = [:]
            var emptyMonths: [Int] = []
            // 未到月份不算「没照片」（08 R4）。
            let currentMonth = calendar.component(.year, from: now) == year
                ? calendar.component(.month, from: now) : 12
            for month in 1...12 {
                let monthEntries = yearEntries.filter { entry in
                    guard let createdAt = entry.createdAt else { return false }
                    let date = Date(millisecondsSince1970: createdAt)
                    return entry.diaryCalendar.component(.month, from: date) == month
                }.sorted { ($0.createdAt ?? 0) < ($1.createdAt ?? 0) }
                if let first = monthEntries.first(where: { !$0.isFaceLocked && ($0.images?.count ?? 0) > 0 }) {
                    monthly[month] = MonthPhoto(entry: first, imageKey: first.images?.first)
                } else if month <= currentMonth {
                    emptyMonths.append(month)
                }
            }
            monthlyPhotos = monthly
            emptyPhotoMonths = emptyMonths

            // 引用卡只取写了字的篇：今年的第一篇（最早一篇）。
            // “今年的一篇”选当年最早一篇——这一年从它开始；无已定规则，见 PR 说明。
            let contentEntries = yearEntries.filter { !$0.isFaceLocked && !(($0.content ?? "").trimmed.isEmpty) }
            firstEntryWithContent = contentEntries.min(by: { ($0.createdAt ?? 0) < ($1.createdAt ?? 0) })
        }
    }
}

/// 封面波浪线（v12）：keyword 下那条橙色波浪，mockup 里 150×12 的 SVG 路径逐点换算。
private final class CoverWaveView: UIView {
    private let shapeLayer = CAShapeLayer()
    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.strokeColor = FancyV12.orange.cgColor
        shapeLayer.lineWidth = 3
        shapeLayer.lineCap = .round
        layer.addSublayer(shapeLayer)
    }
    required init?(coder: NSCoder) { return nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        // mockup 150×12 坐标等比缩放到 bounds。
        let sx = bounds.width / 150, sy = bounds.height / 12
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 3 * sx, y: 8 * sy))
        path.addQuadCurve(to: CGPoint(x: 30 * sx, y: 7 * sy), controlPoint: CGPoint(x: 16 * sx, y: 2 * sy))
        path.addQuadCurve(to: CGPoint(x: 58 * sx, y: 7 * sy), controlPoint: CGPoint(x: 44 * sx, y: 12 * sy))
        path.addQuadCurve(to: CGPoint(x: 86 * sx, y: 7 * sy), controlPoint: CGPoint(x: 72 * sx, y: 2 * sy))
        path.addQuadCurve(to: CGPoint(x: 114 * sx, y: 7 * sy), controlPoint: CGPoint(x: 100 * sx, y: 12 * sy))
        path.addQuadCurve(to: CGPoint(x: 147 * sx, y: 6 * sy), controlPoint: CGPoint(x: 128 * sx, y: 2 * sy))
        shapeLayer.path = path.cgPath
    }
}

/// 四角星（v12）：页脚与月亮旁的小星，mockup 的 ✦ 形，纯色填充。
private final class SparkleView: UIView {
    private let shapeLayer = CAShapeLayer()
    private let color: UIColor
    init(size: CGFloat, color: UIColor) {
        self.color = color
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        shapeLayer.fillColor = color.cgColor
        layer.addSublayer(shapeLayer)
    }
    required init?(coder: NSCoder) { return nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        shapeLayer.fillColor = color.cgColor
        let r = min(bounds.width, bounds.height) / 2
        let cx = bounds.midX, cy = bounds.midY
        let inner = r * 0.25
        let k: CGFloat = 0.7071
        let path = UIBezierPath()
        path.move(to: CGPoint(x: cx, y: cy - r))
        path.addLine(to: CGPoint(x: cx + inner * k, y: cy - inner * k))
        path.addLine(to: CGPoint(x: cx + r, y: cy))
        path.addLine(to: CGPoint(x: cx + inner * k, y: cy + inner * k))
        path.addLine(to: CGPoint(x: cx, y: cy + r))
        path.addLine(to: CGPoint(x: cx - inner * k, y: cy + inner * k))
        path.addLine(to: CGPoint(x: cx - r, y: cy))
        path.addLine(to: CGPoint(x: cx - inner * k, y: cy - inner * k))
        path.close()
        shapeLayer.path = path.cgPath
    }
}

/// 虚线圆角框（v12 空照片格）：mockup 是 1.5pt 虚线，CALayer 边框画不出虚线，走 shape。
private final class DashedBorderView: UIView {
    private let shapeLayer = CAShapeLayer()
    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.strokeColor = FancyV12.emptyBorder.cgColor
        shapeLayer.lineWidth = 1.5
        shapeLayer.lineDashPattern = [4, 3]
        layer.addSublayer(shapeLayer)
    }
    required init?(coder: NSCoder) { return nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        shapeLayer.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: BearyCorners.small).cgPath
    }
}

/// 纸面渐隐：透明 → 纸色，盖在截断影的下段，影融进纸面再接解锁钮。
/// 动态色在 trait 变化时重解析，深浅切换不留旧色带。
private final class PaperFadeView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        applyColors()
    }
    required init?(coder: NSCoder) { return nil }
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyColors()
        }
    }
    private func applyColors() {
        guard let gradient = layer as? CAGradientLayer else { return }
        let paper = FancyV12.paper.resolvedColor(with: traitCollection)
        gradient.colors = [paper.withAlphaComponent(0).cgColor, paper.cgColor]
        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
    }
}

/// 橙色渐变条（v12 标签条）：浅橙 → 主橙，layerClass 自带渐变，bounds 变自动跟。
private final class OrangeGradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override init(frame: CGRect) {
        super.init(frame: frame)
        guard let gradient = layer as? CAGradientLayer else { return }
        gradient.colors = [FancyV12.orangeLight.cgColor, FancyV12.orange.cgColor]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
    }
    required init?(coder: NSCoder) { return nil }
}

/// 迷你热力图：只画圆点，不带标题／月份名／图例（年报里那一小片点阵）。
/// 窗口算法与 BearyHeatmapView 同款（最早数据周起、最少 12 周、最多 26 周），
/// 终点改成年末所在周（看旧年时不画到来年的空格子），当年则截到本周。
/// 颜色走 FancyV12 的暖色五档（蜜桃→浅橙→主橙→深陶土），不复用 BearyHeatmapView 的墨色五档。
private final class BearyYearReviewMiniHeatmapView: UIView {

    private static let maxColumns = 26
    private static let minColumns = 12
    private static let rows = 7
    private static let gap: CGFloat = 3

    private var dotViews: [UIView] = []
    private var visibleColumns = 26
    private var windowStart: (year: Int, month: Int, day: Int)?
    private var todayNumber: Int?
    private var dayCounts: [String: Int] = [:]
    private var projection: (earliestMs: Int?, year: Int, timeZone: TimeZone)?

    @objc private func refreshWeekStart() {
        guard let projection else { return }
        configure(dayCounts: dayCounts, earliestMs: projection.earliestMs, year: projection.year, timeZone: projection.timeZone)
    }
    private var heightConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshWeekStart), name: BearyBeijingDay.weekStartChanged, object: nil)
        for _ in 0..<(Self.maxColumns * Self.rows) {
            let dot = UIView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.isHidden = true
            addSubview(dot)
            dotViews.append(dot)
        }
        let constraint = heightAnchor.constraint(equalToConstant: 0)
        constraint.isActive = true
        heightConstraint = constraint
    }

    required init?(coder: NSCoder) {
        return nil
    }

    private static func regionFirstWeekday() -> Int {
        // 首日默认跟系统，可在本机覆盖。
        // 与时间线月历同一入口，免得两处周列错位一格。
        BearyBeijingDay.localeFirstWeekday
    }

    func configure(dayCounts: [String: Int], earliestMs: Int?, year: Int, timeZone: TimeZone = TimeZone.current) {
        projection = (earliestMs, year, timeZone)
        self.dayCounts = dayCounts
        guard let today = BearyBeijingDay.todayComponents(timeZone: timeZone),
              let todayNum = BearyBeijingDay.dayNumber(year: today.year, month: today.month, day: today.day) else { return }
        todayNumber = todayNum
        let endDate: (year: Int, month: Int, day: Int)
        if year >= today.year {
            endDate = (today.year, today.month, today.day)
        } else {
            endDate = (year, 12, 31)
        }
        guard let endWeekStart = BearyBeijingDay.weekStartOf(year: endDate.year, month: endDate.month, day: endDate.day, firstWeekday: Self.regionFirstWeekday()),
              let endWeekStartNumber = BearyBeijingDay.dayNumber(year: endWeekStart.year, month: endWeekStart.month, day: endWeekStart.day) else { return }
        var columns = Self.minColumns
        if let earliestMs = earliestMs,
           let earliest = BearyBeijingDay.components(ofMs: earliestMs),
           let earliestWeekStart = BearyBeijingDay.weekStartOf(year: earliest.year, month: earliest.month, day: earliest.day, firstWeekday: Self.regionFirstWeekday()),
           let earliestWeekStartNumber = BearyBeijingDay.dayNumber(year: earliestWeekStart.year, month: earliestWeekStart.month, day: earliestWeekStart.day) {
            let spanWeeks = (endWeekStartNumber - earliestWeekStartNumber) / Self.rows + 1
            columns = min(Self.maxColumns, max(Self.minColumns, spanWeeks))
        }
        visibleColumns = columns
        windowStart = BearyBeijingDay.shifted(year: endWeekStart.year, month: endWeekStart.month, day: endWeekStart.day, byDays: -(columns - 1) * Self.rows)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        guard width > 0, let windowStart = windowStart, let todayNumber = todayNumber else { return }
        let dot = (width - CGFloat(visibleColumns - 1) * Self.gap) / CGFloat(visibleColumns)
        guard dot > 0 else { return }
        let height = CGFloat(Self.rows) * dot + CGFloat(Self.rows - 1) * Self.gap
        if heightConstraint?.constant != height {
            heightConstraint?.constant = height
        }
        for col in 0..<Self.maxColumns {
            for row in 0..<Self.rows {
                let index = col * Self.rows + row
                let dotView = dotViews[index]
                guard col < visibleColumns,
                      let cell = BearyBeijingDay.shifted(year: windowStart.year, month: windowStart.month, day: windowStart.day, byDays: col * 7 + row),
                      let cellNumber = BearyBeijingDay.dayNumber(year: cell.year, month: cell.month, day: cell.day),
                      cellNumber <= todayNumber else {
                    dotView.isHidden = true
                    continue
                }
                let key = BearyBeijingDay.dayKey(year: cell.year, month: cell.month, day: cell.day)
                let count = dayCounts[key] ?? 0
                dotView.backgroundColor = FancyV12.heatColor(forLevel: BearyHeatmapView.level(forCount: count))
                dotView.layer.cornerRadius = dot / 2
                dotView.frame = CGRect(x: CGFloat(col) * (dot + Self.gap), y: CGFloat(row) * (dot + Self.gap), width: dot, height: dot)
                dotView.isHidden = false
            }
        }
    }
}
