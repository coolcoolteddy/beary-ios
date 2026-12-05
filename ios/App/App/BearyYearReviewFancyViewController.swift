import UIKit

/// 年度回顾精美版（v11，2026-12-04 Li 定按 v11 做）。
///
/// 与最小版（BearyYearReviewViewController）并存：入口 openYearReview 改走本页，
/// 最小版文件不动。Plus 门先不开（2026-11-24 定版“功能照常做照常合、门先不开”）。
/// 版式只跟 v11 设计稿的方向与间距走，不照抄 mockup 的结构；字号／颜色／圆角
/// 一律走样式 token（字号不足的两处新增语义入口见 BearyDynamicType）。
/// 没有心情分布节，没有背景装饰，没有橙色，没有徽章／火焰／游戏化元素。
/// 图里数字全是示意数据——本页每一处数字都由当年真实日记算出来。
final class BearyYearReviewFancyViewController: UIViewController {

    // MARK: - 输入与年份

    /// 北京时间日历（Asia/Shanghai）——写作天数、连续天数、最久空缺一律按
    /// 北京时间算，与最小版年报同口径；每篇自身的月／小时按日记时区算。
    private static var beijingCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return calendar
    }

    private static var beijingTimeZone: TimeZone {
        TimeZone(identifier: "Asia/Shanghai") ?? .current
    }

    private let filteredEntries: [Entry]
    private let isOwnFlag: Bool
    private let availableYearValues: [Int]
    private var selectedYear: Int

    /// 词汇指纹在途代次：每次 render / 切年即 +1；过期回调（旧年）到达时凭此丢弃。
    private var wordprintRequest = 0
    /// 词汇指纹加载／失败占位（审查 G16 L13）：两节加载中先显「正在统计…」，不再直接
    /// 隐藏；10 秒看门狗未到即判失败，显「未能统计」＋重试。wordprintAsync 是本地
    /// 纯计算、无失败回调，超时是唯一可观测的失败信号。
    private var wordprintWatchdog: DispatchWorkItem?
    private var seasonsStatusRow: UIStackView?
    private var seasonsStatusLabel: UILabel?
    private var seasonsRetryButton: UIButton?
    private var topWordsStatusRow: UIStackView?
    private var topWordsStatusLabel: UILabel?
    private var topWordsRetryButton: UIButton?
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
        label.font = BearyDynamicType.topBarTitleFont()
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

    private let yearLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.buttonCompactFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.textAlignment = .center
        return label
    }()

    private let contentScrollView: UIScrollView = {
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        return scrollView
    }()

    private let contentStack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        return stack
    }()

    /// 词汇指纹未到前藏起的部件：关键词行、四季节、常写词三处；
    /// 到达后填内容再淡入展开（下方内容平滑下移，不跳变）。
    private var keywordLabel: UILabel?
    private var seasonsSection: UIView?
    private var seasonsSpacer: UIView?
    private var seasonsRowsStack: UIStackView?
    private var topWordsSection: UIView?
    private var topWordsSpacer: UIView?
    private var topWordsRowsStack: UIStackView?

    init(year: Int, allEntries: [Entry], isOwn: Bool) {
        self.filteredEntries = BearyProfilePersonalLogic.visibleEntries(allEntries, isOwn: isOwn)
        self.isOwnFlag = isOwn
        let years = BearyProfilePersonalLogic.availableYears(entries: allEntries, isOwn: isOwn, calendar: Self.beijingCalendar)
        self.availableYearValues = years
        self.selectedYear = years.contains(year) ? year : (years.first ?? year)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        setupTopBar()
        setupContentScrollView()
        render()
        requestWordprint()
    }

    // 审查 G16 L-06：顶栏不再自带返回钮——本页以 pageSheet 呈现，返回只剩
    // sheet 自身下滑关闭一个入口（此前页内返回钮与 sheet 返回重复）。
    private func setupTopBar() {
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 44),
        ])

        topBar.addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
        ])

        prevYearButton.addTarget(self, action: #selector(prevYearTapped), for: .touchUpInside)
        nextYearButton.addTarget(self, action: #selector(nextYearTapped), for: .touchUpInside)
        let switcherStack = UIStackView(arrangedSubviews: [prevYearButton, yearLabel, nextYearButton])
        switcherStack.translatesAutoresizingMaskIntoConstraints = false
        switcherStack.axis = .horizontal
        switcherStack.alignment = .center
        switcherStack.spacing = BearySpace.sm
        topBar.addSubview(switcherStack)
        NSLayoutConstraint.activate([
            switcherStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -8),
            switcherStack.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            prevYearButton.widthAnchor.constraint(equalToConstant: 32),
            prevYearButton.heightAnchor.constraint(equalToConstant: 44),
            nextYearButton.widthAnchor.constraint(equalToConstant: 32),
            nextYearButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    private func setupContentScrollView() {
        view.addSubview(contentScrollView)
        NSLayoutConstraint.activate([
            contentScrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            contentScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentScrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])

        contentScrollView.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: contentScrollView.contentLayoutGuide.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: contentScrollView.contentLayoutGuide.leadingAnchor, constant: 32),
            contentStack.trailingAnchor.constraint(equalTo: contentScrollView.contentLayoutGuide.trailingAnchor, constant: -32),
            contentStack.bottomAnchor.constraint(equalTo: contentScrollView.contentLayoutGuide.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: contentScrollView.frameLayoutGuide.widthAnchor, constant: -64),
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
        guard year != selectedYear, availableYearValues.contains(year) else { return }
        selectedYear = year
        mainWordprint = nil
        seasonWords = [:]
        seasonWordsArrived = 0
        render()
        contentScrollView.setContentOffset(.zero, animated: false)
        requestWordprint()
    }

    private func render() {
        wordprintRequest += 1
        titleLabel.text = String(format: NSLocalizedString("year_review.fancy.page_title", comment: ""), "\(selectedYear)")
        yearLabel.text = String(format: NSLocalizedString("year_review.fancy.year_number", comment: ""), "\(selectedYear)")
        prevYearButton.isEnabled = availableYearValues.firstIndex(of: selectedYear).map { $0 + 1 < availableYearValues.count } ?? false
        nextYearButton.isEnabled = availableYearValues.firstIndex(of: selectedYear).map { $0 > 0 } ?? false
        prevYearButton.tintColor = prevYearButton.isEnabled ? BearyColors.ink : BearyColors.gray
        nextYearButton.tintColor = nextYearButton.isEnabled ? BearyColors.ink : BearyColors.gray

        let data = FancyYearData(entries: filteredEntries, year: selectedYear)
        buildContent(data: data)
        updateWordSections(animated: false)
    }

    /// 按 v11 顺序拼内容栈；每节之间 48pt 间隔。无数据的节整节不出现
    /// （连同它前面的间隔一起省掉，不留空洞）。
    private func buildContent(data: FancyYearData) {
        for arranged in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        keywordLabel = nil
        seasonsSection = nil
        seasonsSpacer = nil
        seasonsRowsStack = nil
        topWordsSection = nil
        topWordsSpacer = nil
        topWordsRowsStack = nil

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
        addSection(buildHourSection(data: data))
        addSection(buildYearSection(data: data))
        addSection(buildRhythmSection(data: data))
        addSection(buildLateNightSection(data: data))
        addSection(buildCharsSection(data: data))
        addSection(buildMonthsSection(data: data))

        // 四季节与常写词依赖词汇指纹：先占位藏起，到达后填内容再展开。
        // 四季节与常写词依赖词汇指纹：先显「正在统计…」占位，到达后填内容；
        // 本年无词时到达后整节藏起（见 updateWordSections），失败时显「未能统计」＋重试。
        let seasons = buildSeasonsSection()
        seasonsSpacer = spacer(height: 48)
        seasonsSection = seasons
        if addedSection { contentStack.addArrangedSubview(seasonsSpacer!) }
        contentStack.addArrangedSubview(seasons)
        addedSection = true

        let topWords = buildTopWordsSection()
        topWordsSpacer = spacer(height: 48)
        topWordsSection = topWords
        contentStack.addArrangedSubview(topWordsSpacer!)
        contentStack.addArrangedSubview(topWords)

        addSection(buildTagsSection(data: data))
        addSection(buildCitiesSection(data: data))
        addSection(buildPhotosSection(data: data))
        addSection(buildMostLikedSection(data: data))
        addSection(buildOneEntrySection(data: data))

        let ending = UILabel()
        ending.translatesAutoresizingMaskIntoConstraints = false
        ending.font = BearyDynamicType.captionFont()
        ending.adjustsFontForContentSizeCategory = true
        ending.textColor = BearyColors.gray
        ending.textAlignment = .center
        ending.text = String(format: NSLocalizedString("year_review.fancy.ending", comment: ""), "\(selectedYear)")
        if addedSection {
            contentStack.addArrangedSubview(spacer(height: 64))
        }
        contentStack.addArrangedSubview(ending)
        contentStack.addArrangedSubview(spacer(height: 56))
    }

    /// 词汇指纹到达后填三处词相关部件并展开；切年后代次已变，过期回调直接丢弃。
    private func updateWordSections(animated: Bool) {
        guard let wordprint = mainWordprint else { return }
        let apply = {
            if let keyword = wordprint.items.first?.word, let keywordLabel = self.keywordLabel {
                let attributed = NSAttributedString(
                    string: keyword,
                    attributes: [.font: BearyDynamicType.heroNameFont(), .kern: 2]
                )
                keywordLabel.attributedText = attributed
                keywordLabel.isHidden = false
            }
            if let rowsStack = self.topWordsRowsStack, let section = self.topWordsSection, let spacer = self.topWordsSpacer {
                for arranged in rowsStack.arrangedSubviews {
                    rowsStack.removeArrangedSubview(arranged)
                    arranged.removeFromSuperview()
                }
                for (index, item) in wordprint.items.prefix(5).enumerated() {
                    rowsStack.addArrangedSubview(self.wordRow(item: item, isFirst: index == 0))
                    if index > 0 {
                        rowsStack.setCustomSpacing(30, after: rowsStack.arrangedSubviews[index - 1])
                    }
                }
                if wordprint.items.isEmpty {
                    // 本年无词：整节藏起（与旧口径一致），不是失败。
                    section.isHidden = true
                    spacer.isHidden = true
                } else {
                    self.topWordsStatusRow?.isHidden = true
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
                for (index, season) in Season.allCases.enumerated() {
                    if index > 0 {
                        let divider = UIView()
                        divider.translatesAutoresizingMaskIntoConstraints = false
                        divider.backgroundColor = BearyColors.line
                        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
                        rowsStack.addArrangedSubview(divider)
                    }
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
        if mainWordprint == nil {
            topWordsStatusLabel?.text = NSLocalizedString("year_review.fancy.wordprint_failed", comment: "")
            topWordsRetryButton?.isHidden = false
        }
        if seasonWordsArrived < Season.allCases.count {
            seasonsStatusLabel?.text = NSLocalizedString("year_review.fancy.wordprint_failed", comment: "")
            seasonsRetryButton?.isHidden = false
        }
    }

    /// 失败重试：清空旧行与旧结果、占位回到「正在统计…」，重算当年词汇指纹。
    @objc private func retryWordprint() {
        mainWordprint = nil
        seasonWords = [:]
        seasonWordsArrived = 0
        if let rowsStack = topWordsRowsStack {
            for arranged in rowsStack.arrangedSubviews {
                rowsStack.removeArrangedSubview(arranged)
                arranged.removeFromSuperview()
            }
        }
        if let rowsStack = seasonsRowsStack {
            for arranged in rowsStack.arrangedSubviews {
                rowsStack.removeArrangedSubview(arranged)
                arranged.removeFromSuperview()
            }
        }
        topWordsStatusRow?.isHidden = false
        topWordsStatusLabel?.text = NSLocalizedString("year_review.fancy.wordprint_loading", comment: "")
        topWordsRetryButton?.isHidden = true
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
        statusLabel.font = BearyDynamicType.captionFont()
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = BearyColors.gray
        statusLabel.text = NSLocalizedString("year_review.fancy.wordprint_loading", comment: "")
        let retry = UIButton(type: .system)
        retry.translatesAutoresizingMaskIntoConstraints = false
        retry.titleLabel?.font = BearyDynamicType.buttonSmallFont()
        retry.titleLabel?.adjustsFontForContentSizeCategory = true
        retry.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
        retry.setTitleColor(BearyColors.ink, for: .normal)
        retry.addTarget(self, action: #selector(retryWordprint), for: .touchUpInside)
        retry.bearyAddPressFeedback()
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
            guard let self = self, self.wordprintRequest == request, self.selectedYear == year else { return }
            guard self.mainWordprint == nil || self.seasonWordsArrived < Season.allCases.count else { return }
            self.showWordprintFailed()
        }
        wordprintWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: watchdog)
        let accountKey: String
        if let authorId = filteredEntries.compactMap({ $0.authorId }).first {
            accountKey = "author:\(authorId)"
        } else {
            accountKey = "own:unknown"
        }
        let data = FancyYearData(entries: filteredEntries, year: year)
        BearyProfilePersonalLogic.wordprintAsync(
            accountKey: accountKey,
            entries: filteredEntries,
            year: year,
            isOwn: isOwnFlag,
            limit: 15,
            calendar: Self.beijingCalendar
        ) { [weak self] wordprint in
            guard let self = self, self.wordprintRequest == request, self.selectedYear == year else { return }
            self.mainWordprint = wordprint
            self.updateWordSections(animated: true)
        }
        for season in Season.allCases {
            let seasonEntries = data.yearEntries.filter { entry in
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
                calendar: Self.beijingCalendar
            ) { [weak self] wordprint in
                guard let self = self, self.wordprintRequest == request, self.selectedYear == year else { return }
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

    private func sectionTitle(_ key: String) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.sectionTitleFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.text = NSLocalizedString(key, comment: "")
        return label
    }

    private func sectionTitle(formatKey: String, _ arg: String) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.sectionTitleFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.text = String(format: NSLocalizedString(formatKey, comment: ""), arg)
        return label
    }

    private func captionLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.text = text
        label.numberOfLines = 0
        return label
    }

    /// 统计列：大数字＋单位小字一行，下面一行灰色说明。
    private func statColumn(number: String, unitKey: String, label: String) -> UIView {
        let numberLabel = UILabel()
        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        numberLabel.font = BearyDynamicType.yearReviewStatFont()
        numberLabel.adjustsFontForContentSizeCategory = true
        numberLabel.textColor = BearyColors.ink
        let text = NSMutableAttributedString(string: number, attributes: [.font: BearyDynamicType.yearReviewStatFont()])
        text.append(NSAttributedString(string: " " + NSLocalizedString(unitKey, comment: ""), attributes: [.font: BearyDynamicType.smallSemiboldFont()]))
        numberLabel.attributedText = text

        let labelLabel = UILabel()
        labelLabel.translatesAutoresizingMaskIntoConstraints = false
        labelLabel.font = BearyDynamicType.captionFont()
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
                divider.backgroundColor = BearyColors.line
                divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
                stack.addArrangedSubview(divider)
                stack.setCustomSpacing(0, after: columns[index - 1])
                stack.setCustomSpacing(BearySpace.xl, after: divider)
            }
            stack.addArrangedSubview(column)
        }
        return stack
    }

    private func decimalString(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private func oneDecimalString(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 1
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    /// 本地化月份名：中文“7月”，英文“July”。
    private func monthName(_ month: Int) -> String {
        guard let date = Self.beijingCalendar.date(from: DateComponents(year: 2024, month: month, day: 15)) else { return "\(month)" }
        return BearyLocalizedDate.formatter(template: "MMMM", zhFormat: "M月", timeZone: Self.beijingTimeZone).string(from: date)
    }

    /// 本地化小时：中文“21”，英文“9 PM”。
    private func hourLabel(_ hour: Int) -> String {
        guard let date = Self.beijingCalendar.date(from: DateComponents(year: 2024, month: 6, day: 15, hour: hour)) else { return "\(hour)" }
        return BearyLocalizedDate.formatter(template: "ha", zhFormat: "H", timeZone: Self.beijingTimeZone).string(from: date)
    }

    private func monthDayString(from date: Date, timeZone: TimeZone) -> String {
        BearyLocalizedDate.monthDayString(from: date, timeZone: timeZone)
    }

    // MARK: - 各节

    private func buildCover(data: FancyYearData) -> UIView {
        let keyword = UILabel()
        keyword.translatesAutoresizingMaskIntoConstraints = false
        keyword.font = BearyDynamicType.heroNameFont()
        keyword.adjustsFontForContentSizeCategory = true
        keyword.textColor = BearyColors.ink
        keyword.textAlignment = .center
        keyword.isHidden = true
        keywordLabel = keyword

        let sub = UILabel()
        sub.translatesAutoresizingMaskIntoConstraints = false
        sub.font = BearyDynamicType.secondaryFont()
        sub.adjustsFontForContentSizeCategory = true
        sub.textColor = BearyColors.gray
        sub.textAlignment = .center
        sub.text = String(
            format: NSLocalizedString("year_review.fancy.cover_subtitle", comment: ""),
            "\(data.total)", "\(selectedYear)"
        )

        let stack = UIStackView(arrangedSubviews: [keyword, sub])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.setCustomSpacing(24, after: keyword)
        return stack
    }

    private func buildHourSection(data: FancyYearData) -> UIView? {
        guard let bestHour = data.bestHour else { return nil }
        let title: UILabel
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
        let bars = buildBarChart(counts: data.hourCounts, maxBarHeight: 105, barColor: { _, _ in BearyColors.ink }, gap: BearySpace.xs)
        let caption = captionLabel(String(
            format: NSLocalizedString("year_review.fancy.most_common_hour", comment: ""),
            hourLabel(bestHour)
        ))

        let stack = UIStackView(arrangedSubviews: [title, bars, caption])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        stack.setCustomSpacing(BearySpace.xl, after: bars)
        return stack
    }

    private func buildYearSection(data: FancyYearData) -> UIView {
        let title = sectionTitle("year_review.fancy.year_title")
        let row = statsRow(columns: [
            statColumn(number: "\(data.total)", unitKey: "year_review.fancy.unit_entries", label: NSLocalizedString("year_review.fancy.stat_entries_label", comment: "")),
            statColumn(number: "\(data.writtenDays.count)", unitKey: "year_review.fancy.unit_days", label: NSLocalizedString("year_review.fancy.stat_days_label", comment: "")),
            statColumn(number: "\(data.longestStreak)", unitKey: "year_review.fancy.unit_days", label: NSLocalizedString("year_review.fancy.stat_streak_label", comment: "")),
        ])

        var yoyText: String
        let split = String(
            format: NSLocalizedString("year_review.fancy.visibility_split", comment: ""),
            "\(data.publicCount)", "\(data.privateCount)"
        )
        if let prevTotal = data.prevYearTotal, prevTotal != data.total {
            let comparison: String
            if data.total > prevTotal {
                comparison = String(
                    format: NSLocalizedString("year_review.fancy.yoy_more", comment: ""),
                    "\(selectedYear - 1)", "\(data.total - prevTotal)"
                )
            } else {
                comparison = String(
                    format: NSLocalizedString("year_review.fancy.yoy_less", comment: ""),
                    "\(selectedYear - 1)", "\(prevTotal - data.total)"
                )
            }
            yoyText = comparison + " · " + split
        } else if let prevTotal = data.prevYearTotal, prevTotal == data.total {
            let comparison = String(
                format: NSLocalizedString("year_review.fancy.yoy_same", comment: ""),
                "\(selectedYear - 1)"
            )
            yoyText = comparison + " · " + split
        } else {
            yoyText = split
        }
        let yoy = UILabel()
        yoy.translatesAutoresizingMaskIntoConstraints = false
        yoy.font = BearyDynamicType.captionFont()
        yoy.adjustsFontForContentSizeCategory = true
        yoy.textColor = BearyColors.gray
        yoy.text = yoyText
        yoy.numberOfLines = 0

        let heatmap = BearyYearReviewMiniHeatmapView()
        heatmap.translatesAutoresizingMaskIntoConstraints = false
        heatmap.configure(
            dayCounts: BearyHeatmapView.allDayCounts(from: data.yearEntries),
            earliestMs: data.yearEntries.compactMap({ $0.createdAt }).min(),
            year: selectedYear
        )
        heatmap.isAccessibilityElement = false

        let stack = UIStackView(arrangedSubviews: [title, row, yoy, heatmap])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        stack.setCustomSpacing(18, after: row)
        stack.setCustomSpacing(32, after: yoy)
        return stack
    }

    private func buildRhythmSection(data: FancyYearData) -> UIView {
        let title = sectionTitle("year_review.fancy.rhythm_title")
        let row = statsRow(columns: [
            statColumn(number: oneDecimalString(data.averageDaysPerEntry), unitKey: "year_review.fancy.unit_days", label: NSLocalizedString("year_review.fancy.rhythm_avg_label", comment: "")),
            statColumn(number: "\(data.longestGap)", unitKey: "year_review.fancy.unit_days", label: NSLocalizedString("year_review.fancy.rhythm_gap_label", comment: "")),
        ])
        let stack = UIStackView(arrangedSubviews: [title, row])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        if let mostDay = data.mostWrittenDay {
            let line = captionLabel(String(
                format: NSLocalizedString("year_review.fancy.rhythm_most_day", comment: ""),
                monthDayString(from: mostDay.date, timeZone: Self.beijingTimeZone),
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
        bigLine.font = BearyDynamicType.heroNameFont()
        bigLine.adjustsFontForContentSizeCategory = true
        bigLine.textColor = BearyColors.ink
        bigLine.text = String(
            format: NSLocalizedString("year_review.fancy.late_night_time", comment: ""),
            BearyLocalizedDate.timeString(from: lateNight.date, timeZone: lateNight.entry.diaryTimeZone)
        )
        let caption = captionLabel(String(
            format: NSLocalizedString("year_review.fancy.late_night_caption", comment: ""),
            monthDayString(from: lateNight.date, timeZone: lateNight.entry.diaryTimeZone),
            "\(lateNight.lateDays)"
        ))

        let stack = UIStackView(arrangedSubviews: [title, bigLine, caption])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        stack.setCustomSpacing(BearySpace.xl, after: bigLine)
        return stack
    }

    private func buildCharsSection(data: FancyYearData) -> UIView {
        let title = sectionTitle(formatKey: "year_review.fancy.chars_title", decimalString(data.totalChars))
        let row = statsRow(columns: [
            statColumn(number: decimalString(data.totalChars), unitKey: "year_review.fancy.unit_chars", label: String(
                format: NSLocalizedString("year_review.fancy.chars_avg_label", comment: ""),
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
            line.font = BearyDynamicType.captionFont()
            line.adjustsFontForContentSizeCategory = true
            line.textColor = BearyColors.gray
            line.text = String(
                format: NSLocalizedString("year_review.fancy.chars_longest", comment: ""),
                decimalString(longest.chars),
                monthDayString(from: longest.date, timeZone: longest.entry.diaryTimeZone)
            )
            line.numberOfLines = 0
            stack.addArrangedSubview(line)
            stack.setCustomSpacing(18, after: row)
        }
        return stack
    }

    private func buildMonthsSection(data: FancyYearData) -> UIView? {
        guard let bestMonth = data.bestMonth else { return nil }
        let title = sectionTitle(formatKey: "year_review.fancy.most_month_title", monthName(bestMonth))
        let bars = buildBarChart(
            counts: data.monthCounts,
            maxBarHeight: 90,
            barColor: { _, index in index + 1 == bestMonth ? BearyColors.ink : BearyColors.alpha(BearyColors.ink, 0.35) },
            gap: BearySpace.xs
        )
        bars.isAccessibilityElement = false

        let labelsStack = UIStackView()
        labelsStack.translatesAutoresizingMaskIntoConstraints = false
        labelsStack.axis = .horizontal
        labelsStack.distribution = .fillEqually
        labelsStack.spacing = BearySpace.xs
        for month in 1...12 {
            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = BearyDynamicType.captionFont()
            label.adjustsFontForContentSizeCategory = true
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.75
            label.textColor = BearyColors.gray
            label.textAlignment = .center
            label.text = monthName(month)
            labelsStack.addArrangedSubview(label)
        }
        let caption = captionLabel(String(
            format: NSLocalizedString("year_review.fancy.most_month_caption", comment: ""),
            monthName(bestMonth), "\(data.monthCounts[bestMonth - 1])"
        ))

        let stack = UIStackView(arrangedSubviews: [title, bars, labelsStack, caption])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        stack.setCustomSpacing(10, after: bars)
        stack.setCustomSpacing(BearySpace.xl, after: labelsStack)
        return stack
    }

    private func buildSeasonsSection() -> UIView {
        let title = sectionTitle("year_review.fancy.seasons_title")
        let rowsStack = UIStackView()
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.axis = .horizontal
        rowsStack.distribution = .fill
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
        seasonLabel.font = BearyDynamicType.captionFont()
        seasonLabel.adjustsFontForContentSizeCategory = true
        seasonLabel.textColor = BearyColors.gray
        seasonLabel.textAlignment = .center
        seasonLabel.text = NSLocalizedString(season.labelKey, comment: "")

        let stack = UIStackView(arrangedSubviews: [seasonLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        if let word = word {
            let wordLabel = UILabel()
            wordLabel.translatesAutoresizingMaskIntoConstraints = false
            wordLabel.font = BearyDynamicType.heroNameFont()
            wordLabel.adjustsFontForContentSizeCategory = true
            wordLabel.adjustsFontSizeToFitWidth = true
            wordLabel.minimumScaleFactor = 0.7
            wordLabel.textColor = BearyColors.ink
            wordLabel.textAlignment = .center
            wordLabel.text = word
            stack.addArrangedSubview(wordLabel)
            stack.setCustomSpacing(10, after: seasonLabel)
        }
        return stack
    }

    private func buildTopWordsSection() -> UIView {
        let title = sectionTitle("year_review.fancy.top_words_title")
        let rowsStack = UIStackView()
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.axis = .vertical
        topWordsRowsStack = rowsStack
        let statusRow = wordprintStatusRow(label: &topWordsStatusLabel, retryButton: &topWordsRetryButton)
        topWordsStatusRow = statusRow

        let stack = UIStackView(arrangedSubviews: [title, statusRow, rowsStack])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        stack.setCustomSpacing(BearySpace.md, after: statusRow)
        return stack
    }

    private func wordRow(item: BearyProfilePersonalLogic.WordprintItem, isFirst: Bool) -> UIView {
        let wordLabel = UILabel()
        wordLabel.translatesAutoresizingMaskIntoConstraints = false
        wordLabel.font = BearyDynamicType.smallSemiboldFont()
        wordLabel.adjustsFontForContentSizeCategory = true
        wordLabel.adjustsFontSizeToFitWidth = true
        wordLabel.minimumScaleFactor = 0.8
        wordLabel.textColor = BearyColors.ink
        wordLabel.text = item.word
        wordLabel.widthAnchor.constraint(equalToConstant: 56).isActive = true

        let countLabel = UILabel()
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = BearyDynamicType.secondaryFont()
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = BearyColors.gray
        countLabel.text = String(format: NSLocalizedString("year_review.fancy.word_doc_count", comment: ""), "\(item.docCount)")
        countLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true

        let strip = UIStackView()
        strip.translatesAutoresizingMaskIntoConstraints = false
        strip.axis = .horizontal
        strip.spacing = BearySpace.xs
        for month in 1...12 {
            let cell = UIView()
            cell.translatesAutoresizingMaskIntoConstraints = false
            cell.backgroundColor = wordStripColor(forCount: item.monthDocCounts[month] ?? 0)
            cell.layer.cornerRadius = 2
            cell.widthAnchor.constraint(equalToConstant: 9).isActive = true
            cell.heightAnchor.constraint(equalToConstant: 18).isActive = true
            strip.addArrangedSubview(cell)
        }

        let row = UIStackView(arrangedSubviews: [wordLabel, countLabel, UIView(), strip])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = BearySpace.sm
        return row
    }

    /// 常写词月分布条灰阶：0 篇空、1 篇淡、2 篇中、3+ 篇实墨（v11 口径）。
    private func wordStripColor(forCount count: Int) -> UIColor {
        switch count {
        case 0: return BearyColors.surface2
        case 1: return BearyColors.alpha(BearyColors.ink, 0.25)
        case 2: return BearyColors.alpha(BearyColors.ink, 0.55)
        default: return BearyColors.ink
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
            tagLabel.font = BearyDynamicType.smallSemiboldFont()
            tagLabel.adjustsFontForContentSizeCategory = true
            tagLabel.adjustsFontSizeToFitWidth = true
            tagLabel.minimumScaleFactor = 0.8
            tagLabel.textColor = BearyColors.ink
            tagLabel.text = "#" + tag.name
            tagLabel.widthAnchor.constraint(equalToConstant: 64).isActive = true

            let countLabel = UILabel()
            countLabel.translatesAutoresizingMaskIntoConstraints = false
            countLabel.font = BearyDynamicType.secondaryFont()
            countLabel.adjustsFontForContentSizeCategory = true
            countLabel.textColor = BearyColors.gray
            countLabel.text = String(format: NSLocalizedString("year_review.fancy.word_doc_count", comment: ""), "\(tag.count)")
            countLabel.widthAnchor.constraint(equalToConstant: 40).isActive = true

            let bar = UIView()
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.backgroundColor = BearyColors.ink
            bar.layer.cornerRadius = 2
            bar.widthAnchor.constraint(equalToConstant: max(2, CGFloat(tag.count) / CGFloat(maxCount) * 120)).isActive = true
            bar.heightAnchor.constraint(equalToConstant: 6).isActive = true

            let row = UIStackView(arrangedSubviews: [tagLabel, countLabel, UIView(), bar])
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
        let title = sectionTitle(formatKey: "year_review.fancy.cities_title", "\(data.cities.count)")
        // 大数字行是“城市名 · N 篇”：statColumn 的单位位放不下这句，直接拼富文本。
        let cityNumberLabel = UILabel()
        cityNumberLabel.translatesAutoresizingMaskIntoConstraints = false
        cityNumberLabel.font = BearyDynamicType.yearReviewStatFont()
        cityNumberLabel.adjustsFontForContentSizeCategory = true
        cityNumberLabel.textColor = BearyColors.ink
        let cityText = NSMutableAttributedString(string: topCity.name, attributes: [.font: BearyDynamicType.yearReviewStatFont()])
        cityText.append(NSAttributedString(
            string: " · " + String(format: NSLocalizedString("year_review.fancy.word_doc_count", comment: ""), "\(topCity.count)"),
            attributes: [.font: BearyDynamicType.smallSemiboldFont()]
        ))
        cityNumberLabel.attributedText = cityText
        let cityLabel = UILabel()
        cityLabel.translatesAutoresizingMaskIntoConstraints = false
        cityLabel.font = BearyDynamicType.captionFont()
        cityLabel.adjustsFontForContentSizeCategory = true
        cityLabel.textColor = BearyColors.gray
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
            line.font = BearyDynamicType.captionFont()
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
            statColumn(number: "\(data.totalPhotos)", unitKey: "year_review.fancy.unit_photos", label: labelText),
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
            caption = String(
                format: NSLocalizedString("year_review.fancy.photos_caption_empty", comment: ""),
                emptyMonths.map({ monthName($0) }).joined(separator: separator)
            )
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
        stack.setCustomSpacing(BearySpace.xl, after: grid)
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
        monthLabel.font = BearyDynamicType.captionFont()
        monthLabel.adjustsFontForContentSizeCategory = true
        monthLabel.adjustsFontSizeToFitWidth = true
        monthLabel.minimumScaleFactor = 0.75
        monthLabel.textColor = BearyColors.gray
        monthLabel.textAlignment = .center
        monthLabel.text = monthName(month)

        if let photo = photo, let key = photo.imageKey, let url = BearyImageURLs.imageURL(key: key, thumb: true) {
            let button = UIButton(type: .custom)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.backgroundColor = BearyColors.surface1
            button.layer.cornerRadius = 8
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
            bearyFeedLoadImage(into: imageView, url: url, retryButton: retry, downsampleToWidth: 160)
            cell.addArrangedSubview(button)
        } else {
            let empty = UIView()
            empty.translatesAutoresizingMaskIntoConstraints = false
            empty.backgroundColor = BearyColors.bg
            empty.layer.cornerRadius = 8
            empty.layer.borderWidth = 1
            empty.layer.borderColor = BearyColors.line.cgColor
            empty.heightAnchor.constraint(equalTo: empty.widthAnchor).isActive = true
            empty.isAccessibilityElement = true
            empty.accessibilityLabel = String(format: NSLocalizedString("year_review.fancy.photo_month_empty_accessibility", comment: ""), monthName(month))
            cell.addArrangedSubview(empty)
        }
        cell.addArrangedSubview(monthLabel)
        cell.setCustomSpacing(6, after: cell.arrangedSubviews[0])
        return cell
    }

    private func buildMostLikedSection(data: FancyYearData) -> UIView? {
        guard let entry = data.mostLikedEntry, let likeCount = entry.likeCount, likeCount > 0 else { return nil }
        let title = sectionTitle("year_review.fancy.most_liked_title")
        let meta = String(
            format: NSLocalizedString("year_review.fancy.most_liked_meta", comment: ""),
            "\(likeCount)",
            monthDayString(from: Date(millisecondsSince1970: entry.createdAt ?? 0), timeZone: entry.diaryTimeZone)
        )
        guard let card = quoteCard(entry: entry, meta: meta) else { return nil }
        let stack = UIStackView(arrangedSubviews: [title, card])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.setCustomSpacing(28, after: title)
        return stack
    }

    private func buildOneEntrySection(data: FancyYearData) -> UIView? {
        guard let entry = data.firstEntryWithContent else { return nil }
        let title = sectionTitle("year_review.fancy.one_entry_title")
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
        guard let content = entry.content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.backgroundColor = BearyColors.surface1
        button.layer.cornerRadius = BearyCorners.single
        button.clipsToBounds = true
        button.accessibilityLabel = NSLocalizedString("year_review.fancy.open_entry", comment: "")
        button.accessibilityIdentifier = entry.id ?? ""
        button.addTarget(self, action: #selector(entryCardTapped(_:)), for: .touchUpInside)
        button.bearyAddPressFeedback()

        let bodyLabel = UILabel()
        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        bodyLabel.numberOfLines = 3
        let quoteFont = BearyDynamicType.yearReviewQuoteFont()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = quoteFont.lineHeight * 0.8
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
        metaLabel.font = BearyDynamicType.captionFont()
        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.textColor = BearyColors.gray
        metaLabel.text = meta

        let inner = UIStackView(arrangedSubviews: [bodyLabel, metaLabel])
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.axis = .vertical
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
    private func buildBarChart(counts: [Int], maxBarHeight: CGFloat, barColor: (Int, Int) -> UIColor, gap: CGFloat) -> UIView {
        let maxCount = counts.max() ?? 0
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.heightAnchor.constraint(equalToConstant: maxBarHeight + 7).isActive = true

        let baseline = UIView()
        baseline.translatesAutoresizingMaskIntoConstraints = false
        baseline.backgroundColor = BearyColors.line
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
            bar.layer.cornerRadius = 2
            bar.heightAnchor.constraint(equalToConstant: height).isActive = true
            barsStack.addArrangedSubview(bar)
        }
        return container
    }

    // MARK: - 点按

    @objc private func entryCardTapped(_ sender: UIButton) {
        guard let entryId = sender.accessibilityIdentifier, !entryId.isEmpty,
              let entry = filteredEntries.first(where: { $0.id == entryId }) else { return }
        dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            self?.onOpenEntry?(entry)
        }
    }

    @objc private func photoRetryTapped(_ sender: BearyFeedRetryButton) {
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
        let publicCount: Int
        let privateCount: Int
        let prevYearTotal: Int?
        let hourCounts: [Int]
        let bestHour: Int?
        let averageDaysPerEntry: Double
        let longestGap: Int
        let mostWrittenDay: DayCount?
        let lateNight: LateNight?
        let totalChars: Int
        let averageCharsPerEntry: Int
        let shortestChars: Int
        let longestEntry: LongestEntry?
        let monthCounts: [Int]
        let bestMonth: Int?
        let topTags: [TagCount]
        let cities: [CityCount]
        let totalPhotos: Int
        let mostPhotosEntry: PhotoCount?
        let monthlyPhotos: [Int: MonthPhoto]
        let emptyPhotoMonths: [Int]
        let mostLikedEntry: Entry?
        let firstEntryWithContent: Entry?

        init(entries: [Entry], year: Int) {
            let calendar = BearyYearReviewFancyViewController.beijingCalendar
            let yearEntries = BearyProfilePersonalLogic.yearEntries(entries: entries, year: year, calendar: calendar)
            self.yearEntries = yearEntries
            total = yearEntries.count

            // 写作天数／最长连续：北京时间日去重，与最小版年报同口径。
            var days = Set<Date>()
            for entry in yearEntries {
                guard let createdAt = entry.createdAt,
                      let day = BearyProfilePersonalLogic.startOfDay(for: createdAt, calendar: calendar) else { continue }
                days.insert(day)
            }
            writtenDays = days
            longestStreak = BearyProfilePersonalLogic.longestStreak(writtenDays: days, calendar: calendar)

            publicCount = yearEntries.filter { BearyEphemeral.isEffectivelyPublic($0) }.count
            privateCount = total - publicCount

            let prevCount = BearyProfilePersonalLogic.yearEntries(entries: entries, year: year - 1, calendar: calendar).count
            prevYearTotal = prevCount > 0 ? prevCount : nil

            // 小时分布：按各篇自身时区（用户写下那篇时的本地时间）。
            var hours = [Int](repeating: 0, count: 24)
            for entry in yearEntries {
                guard let createdAt = entry.createdAt else { continue }
                let date = Date(millisecondsSince1970: createdAt)
                hours[entry.diaryCalendar.component(.hour, from: date)] += 1
            }
            hourCounts = hours
            bestHour = hours.enumerated().max(by: { $0.element < $1.element }).map({ $0.offset })

            // 平均每 N 天写一篇：当年天数 / 篇数。
            let daysInYear: Int
            if let probe = calendar.date(from: DateComponents(year: year, month: 6, day: 15)),
               let range = calendar.range(of: .day, in: .year, for: probe) {
                daysInYear = range.count
            } else {
                daysInYear = 365
            }
            averageDaysPerEntry = total > 0 ? Double(daysInYear) / Double(total) : 0

            // 最久空缺：连续两个写作日之间没写的天数（不含年首／年末的未开始段）。
            let sortedDays = days.sorted()
            var gap = 0
            for index in 1..<sortedDays.count {
                let diff = calendar.dateComponents([.day], from: sortedDays[index - 1], to: sortedDays[index]).day ?? 0
                gap = max(gap, diff - 1)
            }
            longestGap = max(0, gap)

            // 写得最多的一天：北京时间日计数；平手取最早一天。
            var dayCounts: [Date: Int] = [:]
            for entry in yearEntries {
                guard let createdAt = entry.createdAt,
                      let day = BearyProfilePersonalLogic.startOfDay(for: createdAt, calendar: calendar) else { continue }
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

            // 深夜（00:00–05:00，按各篇自身时区）：最晚的一篇＋深夜写过的天数。
            var latest: (entry: Entry, date: Date, minutes: Int)?
            var lateDaySet = Set<Date>()
            for entry in yearEntries {
                guard let createdAt = entry.createdAt else { continue }
                let date = Date(millisecondsSince1970: createdAt)
                let hour = entry.diaryCalendar.component(.hour, from: date)
                guard hour < 5 else { continue }
                let minutes = hour * 60 + entry.diaryCalendar.component(.minute, from: date)
                if let day = BearyProfilePersonalLogic.startOfDay(for: createdAt, calendar: calendar) {
                    lateDaySet.insert(day)
                }
                if let current = latest {
                    if minutes > current.minutes || (minutes == current.minutes && createdAt > (current.entry.createdAt ?? 0)) {
                        latest = (entry, date, minutes)
                    }
                } else {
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
            for entry in yearEntries {
                let count = (entry.content ?? "").count
                chars += count
                if count > 0, let createdAt = entry.createdAt {
                    withText.append((entry, count, Date(millisecondsSince1970: createdAt)))
                }
            }
            totalChars = chars
            averageCharsPerEntry = total > 0 ? Int((Double(chars) / Double(total)).rounded()) : 0
            shortestChars = withText.map({ $0.count }).min() ?? 0
            if let longest = withText.max(by: { a, b in
                if a.count != b.count { return a.count < b.count }
                return a.date > b.date
            }) {
                longestEntry = LongestEntry(entry: longest.entry, chars: longest.count, date: longest.date)
            } else {
                longestEntry = nil
            }

            // 月份分布：按各篇自身时区。
            var months = [Int](repeating: 0, count: 12)
            for entry in yearEntries {
                guard let createdAt = entry.createdAt else { continue }
                let date = Date(millisecondsSince1970: createdAt)
                let month = entry.diaryCalendar.component(.month, from: date)
                if (1...12).contains(month) { months[month - 1] += 1 }
            }
            monthCounts = months
            bestMonth = total > 0 ? months.enumerated().max(by: { $0.element < $1.element }).map({ $0.offset + 1 }) : nil

            // 标签：按篇计（同一篇里同一标签只计一次）；平手按先出现。
            var tagCounts: [String: Int] = [:]
            var tagFirstSeen: [String: Int] = [:]
            var tagOrder = 0
            for entry in yearEntries {
                for tag in entry.tags ?? [] {
                    tagOrder += 1
                    if tagFirstSeen[tag] == nil { tagFirstSeen[tag] = tagOrder }
                    tagCounts[tag, default: 0] += 1
                }
            }
            topTags = tagCounts.map { TagCount(name: $0.key, count: $0.value) }.sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return (tagFirstSeen[$0.name] ?? 0) < (tagFirstSeen[$1.name] ?? 0)
            }.prefix(3).map { $0 }

            // 城市：locationCity 为主、locationName 兜底（地名为主，经纬度只有 1 篇有，
            // “最远的地方”算不出，不做）；平手按先出现。
            var cityCounts: [String: Int] = [:]
            var cityFirstSeen: [String: Int] = [:]
            var cityOrder = 0
            for entry in yearEntries {
                let rawCity = entry.locationCity ?? entry.locationName
                guard let city = rawCity?.trimmingCharacters(in: .whitespacesAndNewlines), !city.isEmpty else { continue }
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
                photoTotal += count
                if count > 0, let createdAt = entry.createdAt {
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
            for month in 1...12 {
                let monthEntries = yearEntries.filter { entry in
                    guard let createdAt = entry.createdAt else { return false }
                    let date = Date(millisecondsSince1970: createdAt)
                    return entry.diaryCalendar.component(.month, from: date) == month
                }.sorted { ($0.createdAt ?? 0) < ($1.createdAt ?? 0) }
                if let first = monthEntries.first(where: { ($0.images?.count ?? 0) > 0 }) {
                    monthly[month] = MonthPhoto(entry: first, imageKey: first.images?.first)
                } else {
                    emptyMonths.append(month)
                }
            }
            monthlyPhotos = monthly
            emptyPhotoMonths = emptyMonths

            // 引用卡只取写了字的篇：被点赞最多（平手取最近）、今年的第一篇（最早一篇）。
            // “今年的一篇”选当年最早一篇——这一年从它开始；无已定规则，见 PR 说明。
            let contentEntries = yearEntries.filter { !(($0.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            mostLikedEntry = contentEntries.max(by: { a, b in
                let aLikes = a.likeCount ?? 0
                let bLikes = b.likeCount ?? 0
                if aLikes != bLikes { return aLikes < bLikes }
                return (a.createdAt ?? 0) < (b.createdAt ?? 0)
            })
            firstEntryWithContent = contentEntries.min(by: { ($0.createdAt ?? 0) < ($1.createdAt ?? 0) })
        }
    }
}

/// 迷你热力图：只画圆点，不带标题／月份名／图例（v11 §3 那一小片点阵）。
/// 窗口算法与 BearyHeatmapView 同款（最早数据周起、最少 12 周、最多 26 周），
/// 终点改成年末所在周（看旧年时不画到来年的空格子），当年则截到本周。
/// 颜色直接复用 BearyHeatmapView 的墨色五档。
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
    private var heightConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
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
        if BearyAppLanguage.mode == .mainland { return 2 }
        return Calendar.current.firstWeekday
    }

    func configure(dayCounts: [String: Int], earliestMs: Int?, year: Int) {
        self.dayCounts = dayCounts
        guard let today = BearyBeijingDay.todayComponents(),
              let todayNum = BearyBeijingDay.todayNumber() else { return }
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
                dotView.backgroundColor = BearyHeatmapView.color(forLevel: BearyHeatmapView.level(forCount: count))
                dotView.layer.cornerRadius = dot / 2
                dotView.frame = CGRect(x: CGFloat(col) * (dot + Self.gap), y: CGFloat(row) * (dot + Self.gap), width: dot, height: dot)
                dotView.isHidden = false
            }
        }
    }
}
