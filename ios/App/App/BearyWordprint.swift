import UIKit

// MARK: - 词汇指纹（年度回顾首屏主视觉 + 写作统计卡紧凑版）
//
// 口径（预览功能 4 + 本批任务书）：
// - 每年一张：只算指定年份当年的正文；看当年不触发旧年重算，切到旧年时只算旧年那一张。
// - 排序：按出现篇数降序（不是总次数）；字号与条长都按出现篇数定，不做随机散布、
//   旋转、大小杂乱的词云；平手时总次数降序、再按首次出现顺序（稳定，不随字典序抖动）。
// - 点词只显示出现篇数 / 总次数 / 月份分布，不展开正文：详情页收到的是
//   WordprintItem（词 + 计数 + 月份篇数），不带任何 Entry、正文、标题与 id，
//   类型上就不可能从详情跳回原文。
// - 只本人可见：词汇指纹与年度回顾只在本人页呈现（#112 他人页模块组不渲染），
//   统计函数内部仍先按 visibleEntries(isOwn:) 再过滤一次（调用方传来的已是
//   可见条目，双层过滤），月份分布同样只从过滤后的条目算。
// - 不新增写库：纯内存函数，语料就是个人主页已拉到的作者 scope 全量分页
//   （modulesCorpus），不拉新接口、不写 UserDefaults / 文件 / 数据库；
//   切年份只对内存数组重算当选年份，不重拉、不重算其他年份。
// - 分词口径沿用批 D 常出现的词：系统 NLTokenizer（zh-Hans，词单位）+ 停用词 /
//   标点 / 单字 / 纯数字 / emoji 过滤（见 BearyProfilePersonalLogic.isCountableWord），
//   本文件不自写分词、不另建停用词表。
// - 图标：只走官方包。icon_fingerprint 在基线 e13b455 的 xcassets 里并不存在
//   （已核实：248 个 imageset 中无此名；预览页的 fingerprint 是网页 beary-ui
//   路径，不是 iOS 资产）——此处只引用该名，取不到图时图标位隐藏、只留文字标题，
//   不用 SF Symbol 顶替、不自绘；Li 补官方包进 xcassets 后自动出现。

/// 口径说明行：只本人可见，灰色说明文字「全部篇（含私密）」。
func bearyMakeWordprintScopeBadge() -> UIView {
    let row = UIStackView()
    row.translatesAutoresizingMaskIntoConstraints = false
    row.axis = .horizontal
    row.spacing = BearySpace.xs
    row.alignment = .center
    let label = UILabel()
    label.translatesAutoresizingMaskIntoConstraints = false
    label.font = BearyDynamicType.captionFont()
    label.adjustsFontForContentSizeCategory = true
    label.textColor = BearyColors.gray
    label.text = NSLocalizedString("profile.wordprint.all_entries", comment: "")
    row.addArrangedSubview(label)
    return row
}

enum BearyWordprintMode {
    /// 年报首屏主视觉：全部词（默认前 15），词行可点进详情。
    case hero
    /// 写作统计卡内紧凑版：只显前 4 个词，词行不点——整卡点按进年度回顾，
    /// 避免词行手势与整卡手势双触发；点词看篇数只在首屏主视觉里。
    case compact
}

/// 词汇指纹视图：标题行（指纹图标 + 「词汇指纹」+ 年份）+ 口径徽标行 + 词行。
/// 词行 = 词（字号按出现篇数缩放）+ 篇数 / 总次数 + 按出现篇数定长的橙条。
final class BearyWordprintView: UIView {

    /// 词行（hero）：裸 UIView 无法逐实例 override accessibilityActivate，
    /// 故用小型私有子类承载——VoiceOver 双击走 accessibilityActivate，
    /// 默认不触发 UITapGestureRecognizer，须由它镜像点按的选择动作
    /// （同款模式见 BearyQuoteCardView）。
    private final class RowView: UIView {
        var onActivate: (() -> Bool)?

        /// A11：仅 hero 可点行开启按压反馈；compact 行不点，不给按下态。
        var isPressEnabled = false

        override func accessibilityActivate() -> Bool {
            onActivate?() ?? false
        }

        // A11：UIButton 版按压反馈是 UIControl 专属，词行是 UIView＋手势，
        // 故在此自带同款手感（同 BearyCalloutPicker 菜单行）：微缩＋
        // 微暗，0.16s（BearyMotion.micro），松手／取消回弹。
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesBegan(touches, with: event)
            guard isPressEnabled else { return }
            UIView.animate(withDuration: BearyMotion.animated(true) ? BearyMotion.micro : 0,
                           delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: {
                               self.transform = CGAffineTransform(scaleX: 0.98, y: 0.98)
                               self.alpha = 0.6
                           })
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesEnded(touches, with: event)
            guard isPressEnabled else { return }
            UIView.animate(withDuration: BearyMotion.animated(true) ? BearyMotion.micro : 0,
                           delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: {
                               self.transform = .identity
                               self.alpha = 1
                           })
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesCancelled(touches, with: event)
            guard isPressEnabled else { return }
            UIView.animate(withDuration: BearyMotion.animated(true) ? BearyMotion.micro : 0,
                           delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: {
                               self.transform = .identity
                               self.alpha = 1
                           })
        }
    }

    private let mode: BearyWordprintMode
    private var shownItems: [BearyProfilePersonalLogic.WordprintItem] = []
    /// 审计 N3：词行换行只在放不下时触发，layoutSubviews 里按实际宽度逐行判定。
    private var wordRows: [(wordLabel: UILabel, countLabel: UILabel, wordRow: UIStackView, spacer: UIView)] = []
    var onSelect: ((BearyProfilePersonalLogic.WordprintItem) -> Void)?

    private let fingerprintImageView: UIImageView = {
        // 基线无 icon_fingerprint 资产时 image 为 nil，见文件头注记：图标位隐藏。
        let image = BearyIconImages.image(named: "icon_fingerprint", pointSize: 20)
        return BearyIconImageView.make(
            image: image, tintColor: BearyColors.ink, isHidden: image == nil)
    }()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.sectionTitleFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.text = NSLocalizedString("profile.wordprint.title", comment: "")
        return label
    }()

    private let yearLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        return label
    }()

    private let scopeContainer: UIView = {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        return container
    }()

    private let rowsStack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearySpace.md
        return stack
    }()

    init(mode: BearyWordprintMode) {
        self.mode = mode
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let headerRow = UIStackView()
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.axis = .horizontal
        headerRow.spacing = BearySpace.iconTextGap
        headerRow.alignment = .center
        headerRow.addArrangedSubview(fingerprintImageView)
        headerRow.addArrangedSubview(titleLabel)
        let headerSpacer = UIView()
        headerSpacer.translatesAutoresizingMaskIntoConstraints = false
        headerRow.addArrangedSubview(headerSpacer)
        headerRow.addArrangedSubview(yearLabel)
        if mode == .compact {
            rowsStack.spacing = BearySpace.sm
            titleLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13, weight: .bold)) // beary-lint: allow
            titleLabel.adjustsFontForContentSizeCategory = true
        }
        NSLayoutConstraint.activate([
            fingerprintImageView.widthAnchor.constraint(equalToConstant: 20),
            fingerprintImageView.heightAnchor.constraint(equalToConstant: 20),
        ])
        let outer = UIStackView(arrangedSubviews: [headerRow, scopeContainer, rowsStack])
        outer.translatesAutoresizingMaskIntoConstraints = false
        outer.axis = .vertical
        outer.spacing = BearySpace.sm
        addSubview(outer)
        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: topAnchor),
            outer.leadingAnchor.constraint(equalTo: leadingAnchor),
            outer.trailingAnchor.constraint(equalTo: trailingAnchor),
            outer.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 审计 N3：只有词语＋计数确实放不下时才把计数换到下一行，平时布局不动。
        // 放得下时换回横排；横／竖两种状态下判定用的宽度一致，不会来回抖动。
        for entry in wordRows {
            let availableWidth = entry.wordRow.bounds.width
            guard availableWidth > 0 else { continue }
            let needsWrap = entry.wordLabel.intrinsicContentSize.width
                + entry.wordRow.spacing
                + entry.countLabel.intrinsicContentSize.width > availableWidth
            let isWrapped = entry.wordRow.axis == .vertical
            guard needsWrap != isWrapped else { continue }
            entry.wordRow.axis = needsWrap ? .vertical : .horizontal
            entry.wordRow.alignment = needsWrap ? .leading : .center
            entry.spacer.isHidden = needsWrap
        }
    }

    func configure(with wordprint: BearyProfilePersonalLogic.Wordprint) {
        yearLabel.text = String(format: NSLocalizedString("profile.year_label", comment: ""), wordprint.year)
        for arrangedView in scopeContainer.subviews {
            arrangedView.removeFromSuperview()
        }
        let badge = bearyMakeWordprintScopeBadge()
        scopeContainer.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.topAnchor.constraint(equalTo: scopeContainer.topAnchor),
            badge.leadingAnchor.constraint(equalTo: scopeContainer.leadingAnchor),
            badge.trailingAnchor.constraint(lessThanOrEqualTo: scopeContainer.trailingAnchor),
            badge.bottomAnchor.constraint(equalTo: scopeContainer.bottomAnchor),
        ])
        for arrangedView in rowsStack.arrangedSubviews {
            rowsStack.removeArrangedSubview(arrangedView)
            arrangedView.removeFromSuperview()
        }
        let shown: [BearyProfilePersonalLogic.WordprintItem]
        if mode == .compact {
            shown = Array(wordprint.items.prefix(4))
        } else {
            shown = wordprint.items
        }
        shownItems = shown
        wordRows = []
        let maxDocCount = shown.map { $0.docCount }.max() ?? 0
        for (index, item) in shown.enumerated() {
            rowsStack.addArrangedSubview(makeRow(item: item, maxDocCount: maxDocCount, index: index))
        }
    }

    private func makeRow(item: BearyProfilePersonalLogic.WordprintItem, maxDocCount: Int, index: Int) -> UIView {
        let row = RowView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.tag = index
        let ratio: CGFloat
        if maxDocCount > 0 {
            ratio = CGFloat(item.docCount) / CGFloat(maxDocCount)
        } else {
            ratio = 0
        }
        let wordLabel = UILabel()
        wordLabel.translatesAutoresizingMaskIntoConstraints = false
        wordLabel.numberOfLines = 1
        wordLabel.lineBreakMode = .byTruncatingTail
        wordLabel.textColor = BearyColors.ink
        wordLabel.text = item.word
        // 审计 N3：词语字号跟随系统字号（scaledFont，底数不变，默认外观一点不改）。
        // 展示审计 G2-13：统计卡内（紧凑版）词字改统一小字号，不再按占比放大，
        // 免得最大词比统计数字还大、在卡内争视觉；年报页全尺寸版仍按占比放大。
        if mode == .compact {
            wordLabel.font = BearyDynamicType.buttonSmallFont()
        } else {
            wordLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15 + 7 * ratio, weight: .semibold))
        }
        wordLabel.adjustsFontForContentSizeCategory = true
        let countLabel = UILabel()
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = BearyDynamicType.numberFont()
        countLabel.textColor = BearyColors.gray
        countLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("profile.wordprint.counts", comment: "") as NSString, item.docCount, item.totalCount) as String
        // 审计 N3：计数已走 numberFont（scaled），补自动更新开关，与词语同行跟随。
        countLabel.adjustsFontForContentSizeCategory = true
        let wordRowSpacer = UIView()
        let wordRow = UIStackView(arrangedSubviews: [wordLabel, wordRowSpacer, countLabel])
        wordRow.translatesAutoresizingMaskIntoConstraints = false
        wordRow.axis = .horizontal
        wordRow.spacing = BearySpace.sm
        wordRow.alignment = .center
        wordRows.append((wordLabel: wordLabel, countLabel: countLabel, wordRow: wordRow, spacer: wordRowSpacer))
        let barBackground = UIView()
        barBackground.translatesAutoresizingMaskIntoConstraints = false
        barBackground.backgroundColor = BearyColors.line
        barBackground.layer.cornerRadius = 3 // beary-lint: allow（微元素横条小角）
        barBackground.clipsToBounds = true
        // unslop 25：填充橙色按数值走（同值同色）：满格 1.0，越小越淡；
        // 名次只由排列顺序表达。此前按名次递减（1.0／0.6／0.35），
        // 数值相同的三行会被三档颜色暗示差别。
        let fillAlpha: CGFloat = 0.35 + 0.65 * ratio
        let barFill = UIView()
        barFill.translatesAutoresizingMaskIntoConstraints = false
        barFill.backgroundColor = BearyColors.alpha(BearyColors.ink, fillAlpha)
        barBackground.addSubview(barFill)
        let barHeight: CGFloat = 3
        if ratio > 0 {
            NSLayoutConstraint.activate([
                barFill.topAnchor.constraint(equalTo: barBackground.topAnchor),
                barFill.leadingAnchor.constraint(equalTo: barBackground.leadingAnchor),
                barFill.bottomAnchor.constraint(equalTo: barBackground.bottomAnchor),
                barFill.widthAnchor.constraint(equalTo: barBackground.widthAnchor, multiplier: ratio),
            ])
        } else {
            NSLayoutConstraint.activate([
                barFill.topAnchor.constraint(equalTo: barBackground.topAnchor),
                barFill.leadingAnchor.constraint(equalTo: barBackground.leadingAnchor),
                barFill.bottomAnchor.constraint(equalTo: barBackground.bottomAnchor),
                barFill.widthAnchor.constraint(equalToConstant: 0),
            ])
        }
        NSLayoutConstraint.activate([
            barBackground.heightAnchor.constraint(equalToConstant: barHeight),
        ])
        let rowStack = UIStackView(arrangedSubviews: [wordRow, barBackground])
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        rowStack.axis = .vertical
        rowStack.spacing = BearySpace.xs
        row.addSubview(rowStack)
        NSLayoutConstraint.activate([
            rowStack.topAnchor.constraint(equalTo: row.topAnchor),
            rowStack.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            rowStack.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            rowStack.bottomAnchor.constraint(equalTo: row.bottomAnchor),
        ])
        if mode == .hero {
            row.isUserInteractionEnabled = true
            row.isPressEnabled = true
            let tap = UITapGestureRecognizer(target: self, action: #selector(rowTapped(_:)))
            row.addGestureRecognizer(tap)
            row.isAccessibilityElement = true
            row.accessibilityTraits = .button
            row.accessibilityLabel = String(format: NSLocalizedString("profile.wordprint.row_accessibility", comment: ""), item.word, item.docCount, item.totalCount)
            row.accessibilityHint = NSLocalizedString("profile.wordprint.row_hint", comment: "")
            // VoiceOver 双击走 accessibilityActivate，默认不触发 UITapGestureRecognizer：
            // 与点按共用同一选择动作，进相同月份详情。
            row.onActivate = { [weak self] in self?.selectItem(at: index) ?? false }
            // 词行自身已朗读完整信息，装饰性子元素不再单独聚焦，避免重复朗读。
            wordLabel.isAccessibilityElement = false
            countLabel.isAccessibilityElement = false
            barBackground.isAccessibilityElement = false
            barFill.isAccessibilityElement = false
        }
        return row
    }

    @objc private func rowTapped(_ sender: UITapGestureRecognizer) {
        guard let row = sender.view else { return }
        selectItem(at: row.tag)
    }

    /// 点按与 VoiceOver 双击共用的选择动作：进该词的月份详情。
    @discardableResult
    private func selectItem(at index: Int) -> Bool {
        guard mode == .hero,
              index >= 0,
              index < shownItems.count else { return false }
        onSelect?(shownItems[index])
        return true
    }
}

// MARK: - 点词详情：只显示篇数 / 总次数 / 月份分布，不展示正文
//
// 本页不接收 Entry、不接收正文、不接收 id，调用方即使想跳原文也无据可跳；
// 月份分布按篇数计（同一篇内多次出现当月只计 1 篇），12 个月篇数之和等于出现篇数。

final class BearyWordprintDetailViewController: UIViewController {

    private let item: BearyProfilePersonalLogic.WordprintItem
    private let year: Int

    init(item: BearyProfilePersonalLogic.WordprintItem, year: Int) {
        self.item = item
        self.year = year
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyReviewPaper.page
        // 非全屏弹窗右上角统一叉叉：本页是 pageSheet（与年报页同款，年报已是
        // 右上角叉叉），此前是左上角左箭头；现改右上角 icon_close，行为仍是
        // closeTapped 关页。
        let backButton = BearyGlassButton.navCircle(type: .system)
        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 24), for: .normal)
        backButton.tintColor = BearyColors.ink
        backButton.accessibilityLabel = NSLocalizedString("common.close", comment: "")
        backButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        backButton.bearyAddPressFeedback()
        view.addSubview(backButton)

        let scrollView = UIScrollView()
        BearyReviewPaper.keepTopClear(scrollView)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearySpace.lg
        scrollView.addSubview(stack)
        let target = stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor,
                                                  constant: -2 * BearySpace.xxl)
        target.priority = .defaultHigh
        NSLayoutConstraint.activate([
            backButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            backButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            backButton.heightAnchor.constraint(equalToConstant: 44),
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 56),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.contentLayoutGuide.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: BearySpace.md),
            stack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -BearySpace.xxl),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.columnWidth),
            stack.widthAnchor.constraint(lessThanOrEqualTo: scrollView.frameLayoutGuide.widthAnchor, constant: -2 * BearySpace.xxl),
            target,
        ])

        let yearLabel = BearyReviewInkDate()
        yearLabel.text = String(year)
        yearLabel.isAccessibilityElement = true
        yearLabel.accessibilityLabel = String(format: NSLocalizedString("profile.year_label", comment: ""), year)
        stack.addArrangedSubview(yearLabel)
        let wordLabel = UILabel()
        wordLabel.font = BearyDynamicType.annualCappedHeroNameFont()
        wordLabel.accessibilityTraits = .header
        wordLabel.adjustsFontForContentSizeCategory = true
        wordLabel.textColor = BearyColors.ink
        wordLabel.numberOfLines = 0
        wordLabel.text = item.word
        stack.addArrangedSubview(wordLabel)


        stack.addArrangedSubview(bearyMakeWordprintScopeBadge())

        let countsLabel = UILabel()
        countsLabel.numberOfLines = 0
        countsLabel.font = BearyDynamicType.secondaryFont()
        countsLabel.adjustsFontForContentSizeCategory = true
        countsLabel.textColor = BearyColors.ink
        countsLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("profile.wordprint.detail_counts", comment: "") as NSString, item.docCount, item.totalCount) as String
        stack.addArrangedSubview(countsLabel)

        let monthsTitle = UILabel()
        monthsTitle.font = BearyDynamicType.sectionTitleFont()
        monthsTitle.adjustsFontForContentSizeCategory = true
        monthsTitle.textColor = BearyColors.ink
        monthsTitle.text = NSLocalizedString("profile.wordprint.monthly_title", comment: "")
        stack.addArrangedSubview(monthsTitle)

        let maxMonthCount = item.monthDocCounts.values.max() ?? 0
        var monthLabels: [UILabel] = []
        for month in 1...12 {
            let monthCount = item.monthDocCounts[month] ?? 0
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = BearySpace.sm
            row.alignment = .center
            let monthLabel = UILabel()
            monthLabel.font = BearyDynamicType.secondaryFont()
            monthLabel.adjustsFontForContentSizeCategory = true
            monthLabel.textColor = BearyColors.ink
            monthLabel.text = String(format: NSLocalizedString("profile.wordprint.month_label", comment: ""), month)
            // S1：不定宽，内容自适应——XXXL／特大档下「12 月」也不截断；
            // 12 行标签等宽于最宽一行（见循环后等宽约束），横条左缘对齐，不再吸差。
            monthLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            monthLabels.append(monthLabel)
            let barBackground = UIView()
            barBackground.backgroundColor = BearyColors.alpha(BearyColors.ink, 0.06)
            barBackground.layer.cornerRadius = 4 // beary-lint: allow（微元素横条小角）
            barBackground.clipsToBounds = true
            let barFill = UIView()
            barFill.translatesAutoresizingMaskIntoConstraints = false
            barFill.backgroundColor = monthCount == maxMonthCount && monthCount > 0
                ? BearyColors.orange : BearyColors.alpha(BearyColors.ink, 0.75)
            barBackground.addSubview(barFill)
            if maxMonthCount > 0, monthCount > 0 {
                NSLayoutConstraint.activate([
                    barFill.topAnchor.constraint(equalTo: barBackground.topAnchor),
                    barFill.leadingAnchor.constraint(equalTo: barBackground.leadingAnchor),
                    barFill.bottomAnchor.constraint(equalTo: barBackground.bottomAnchor),
                    barFill.widthAnchor.constraint(equalTo: barBackground.widthAnchor, multiplier: CGFloat(monthCount) / CGFloat(maxMonthCount)),
                ])
            } else {
                NSLayoutConstraint.activate([
                    barFill.topAnchor.constraint(equalTo: barBackground.topAnchor),
                    barFill.leadingAnchor.constraint(equalTo: barBackground.leadingAnchor),
                    barFill.bottomAnchor.constraint(equalTo: barBackground.bottomAnchor),
                    barFill.widthAnchor.constraint(equalToConstant: 0),
                ])
            }
            barBackground.heightAnchor.constraint(equalToConstant: 8).isActive = true
            let countLabel = UILabel()
            countLabel.font = BearyDynamicType.numberFont()
            // A10：计数已走 numberFont（scaled），补自动更新开关，与同行月份名同步跟随系统字号。
            countLabel.adjustsFontForContentSizeCategory = true
            countLabel.textColor = BearyColors.gray
            countLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("profile.wordprint.month_count", comment: "") as NSString, monthCount) as String
            row.addArrangedSubview(monthLabel)
            row.addArrangedSubview(barBackground)
            row.addArrangedSubview(countLabel)
            row.isAccessibilityElement = true
            row.accessibilityLabel = [monthLabel.text, countLabel.text].compactMap { $0 }.joined(separator: " · ")
            stack.addArrangedSubview(row)
        }

        // S1 续：12 行月份标签等宽于固有宽最宽的一行（通常是「12 月」），
        // 横条左缘与长度就此对齐；宽锚在最宽标签的固有宽上、随字号自适应，
        // XXXL 下「12 月」仍按自身固有宽显示，不截断。
        if let widestLabel = monthLabels.max(by: { $0.intrinsicContentSize.width < $1.intrinsicContentSize.width }) {
            for monthLabel in monthLabels where monthLabel !== widestLabel {
                monthLabel.widthAnchor.constraint(equalTo: widestLabel.widthAnchor).isActive = true
            }
        }

        let footnote = UILabel()
        footnote.numberOfLines = 0
        footnote.font = BearyDynamicType.captionFont()
        footnote.adjustsFontForContentSizeCategory = true
        footnote.textColor = BearyColors.gray
        footnote.text = NSLocalizedString("profile.wordprint.footnote", comment: "")
        stack.addArrangedSubview(footnote)
    }

    @objc private func closeTapped() {
        dismiss(animated: BearyMotion.animated(true), completion: nil)
    }
}
