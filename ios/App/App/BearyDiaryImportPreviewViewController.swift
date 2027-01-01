import UIKit

/// 导入预览页（预览 v2 第 2 步「预览确认」）：大标题认出几篇、
/// 时间跨度、预告卡（将导入／图片／视频附件未导入）、明细行
/// （最早一篇／带图篇数／标签地点）与抽一篇样例兜底误分；
/// 确认钮吸底写明导入篇数。导入本身不在本页跑——确认后由
/// 协调器在后台串行执行。
final class BearyDiaryImportPreviewViewController: UIViewController {

    var onConfirm: (() -> Void)?
    var onCancel: (() -> Void)?

    /// 是否已回报退出（确认／取消任一）：左边缘滑出不走关闭钮，
    /// viewDidDisappear 靠它补报取消，防导入行锁死（D11-2）。
    private var didReportExit = false

    private let entries: [BearyDiaryImport.ImportEntry]
    private let forecast: BearyDiaryImport.PreviewForecast

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let countLabel = UILabel()
    private let rangeLabel = UILabel()
    private let forecastLabel = UILabel()
    private let sampleLabel = UILabel()
    private let sampleTitleLabel = UILabel()
    private let sampleDateLabel = UILabel()
    private let forecastCard = UIView()
    private let detailEarliestValue = UILabel()
    private let detailPhotosValue = UILabel()
    private let detailTagsValue = UILabel()
    private var detailCard: UIView?
    private let sampleCard = BearySettingsUI.makeCardView()
    private let emptyWrap = UIView()
    private let emptyStateView = BearyStateView()
    private let confirmButton = BearyButton(style: .primaryPill(.orange))
    private var contentColumnWidth: NSLayoutConstraint?
    private var confirmColumnWidth: NSLayoutConstraint?

    init(entries: [BearyDiaryImport.ImportEntry], forecast: BearyDiaryImport.PreviewForecast) {
        self.entries = entries.sorted { $0.createdAtMs < $1.createdAtMs }
        self.forecast = forecast
        super.init(nibName: nil, bundle: nil)
        self.title = ""
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildLayout()
        fillContent()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateColumnWidth()
    }

    /// 列宽与设置页同口径：仅 iPad 且宽 ≥821 锁 600，其余屏宽 −32 撑满。
    private func updateColumnWidth() {
        let w = view.bounds.width
        guard w > 0 else { return }
        let target = BearySettingsUI.columnWidth(forViewWidth: w)
        if contentColumnWidth?.constant != target {
            contentColumnWidth?.constant = target
        }
        if confirmColumnWidth?.constant != target {
            confirmColumnWidth?.constant = target
        }
    }

    private func buildLayout() {
        let topBar = BearyTopBar(title: NSLocalizedString("settings.import.preview_title", comment: ""), backLeadingInset: 0, adaptiveHeight: true) { [weak self] in self?.closeButtonTapped() }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delaysContentTouches = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.xxl
        contentStack.alignment = .fill

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = BearyDynamicType.largeTitleFont()
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = BearyColors.ink
        countLabel.numberOfLines = 0
        rangeLabel.translatesAutoresizingMaskIntoConstraints = false
        rangeLabel.font = BearyDynamicType.secondaryFont()
        rangeLabel.adjustsFontForContentSizeCategory = true
        rangeLabel.textColor = BearyColors.gray
        rangeLabel.numberOfLines = 0

        // 预告卡：浅橙底＋深橙描边（1pt 小描边走 deepOrangeText，规范 §7；
        // 0.08 橙底是大面积淡填充保留），两行说清将导入／跳过重复／照片原图／未导入。
        forecastCard.translatesAutoresizingMaskIntoConstraints = false
        forecastCard.backgroundColor = BearyColors.alpha(BearyColors.orange, 0.08)
        forecastCard.layer.cornerRadius = BearyCorners.single
        forecastCard.layer.borderWidth = 1
        forecastCard.layer.bearyDynamicBorderColor = BearyColors.deepOrangeText
        forecastCard.clipsToBounds = true
        forecastLabel.translatesAutoresizingMaskIntoConstraints = false
        forecastLabel.font = BearyDynamicType.diaryBodyFont()
        forecastLabel.adjustsFontForContentSizeCategory = true
        forecastLabel.textColor = BearyColors.ink
        forecastLabel.numberOfLines = 0
        forecastCard.addSubview(forecastLabel)
        NSLayoutConstraint.activate([
            forecastLabel.topAnchor.constraint(equalTo: forecastCard.topAnchor, constant: 16),
            forecastLabel.leadingAnchor.constraint(equalTo: forecastCard.leadingAnchor, constant: 16),
            forecastLabel.trailingAnchor.constraint(equalTo: forecastCard.trailingAnchor, constant: -16),
            forecastLabel.bottomAnchor.constraint(equalTo: forecastCard.bottomAnchor, constant: -16),
        ])

        // 小字标注：这一篇是识别到的最早一篇日记，不冒充将导入的全部。
        sampleLabel.translatesAutoresizingMaskIntoConstraints = false
        sampleLabel.font = BearyDynamicType.captionFont()
        sampleLabel.adjustsFontForContentSizeCategory = true
        sampleLabel.textColor = BearyColors.gray
        sampleLabel.numberOfLines = 1
        sampleLabel.text = NSLocalizedString("settings.import.preview_sample_label", comment: "")
        sampleTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        sampleTitleLabel.font = BearyDynamicType.cardTitleFont()
        sampleTitleLabel.adjustsFontForContentSizeCategory = true
        sampleTitleLabel.textColor = BearyColors.ink
        sampleTitleLabel.numberOfLines = 1
        sampleTitleLabel.lineBreakMode = .byTruncatingTail
        sampleDateLabel.translatesAutoresizingMaskIntoConstraints = false
        sampleDateLabel.font = BearyDynamicType.secondaryFont()
        sampleDateLabel.adjustsFontForContentSizeCategory = true
        sampleDateLabel.textColor = BearyColors.gray
        sampleDateLabel.numberOfLines = 1
        let sampleStack = UIStackView(arrangedSubviews: [sampleLabel, sampleTitleLabel, sampleDateLabel])
        sampleStack.translatesAutoresizingMaskIntoConstraints = false
        sampleStack.axis = .vertical
        sampleStack.spacing = BearySpace.md
        sampleStack.alignment = .fill
        sampleStack.setCustomSpacing(BearySpace.sm, after: sampleLabel)
        sampleCard.addSubview(sampleStack)
        NSLayoutConstraint.activate([
            sampleStack.topAnchor.constraint(equalTo: sampleCard.topAnchor, constant: 16),
            sampleStack.leadingAnchor.constraint(equalTo: sampleCard.leadingAnchor, constant: 16),
            sampleStack.trailingAnchor.constraint(equalTo: sampleCard.trailingAnchor, constant: -16),
            sampleStack.bottomAnchor.constraint(equalTo: sampleCard.bottomAnchor, constant: -16),
        ])

        // 确认钮吸底：不在滚动区内，内容再长也够得着；工厂档
        // 44 高／圆角 12，与同流程手动映射确认钮同档（N27）。
        confirmButton.translatesAutoresizingMaskIntoConstraints = false
        confirmButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowMinHeight).bearyPriority998().isActive = true
        confirmButton.setTitle(NSLocalizedString("settings.import.confirm", comment: ""), for: .normal)
        confirmButton.addTarget(self, action: #selector(confirmButtonTapped), for: .touchUpInside)
        confirmButton.bearyAddPressFeedback()
        NSLayoutConstraint.activate([
        ])

        // 明细行卡：最早一篇／带图／标签·地点，与预告卡同列宽。
        let detail = BearySettingsUI.makeGroupCard(
            title: nil,
            rows: [
                makeDetailRow(icon: "icon_calendar",
                              titleKey: "settings.import.preview_detail_earliest",
                              valueLabel: detailEarliestValue),
                makeDetailRow(icon: "icon_image",
                              titleKey: "settings.import.preview_detail_photos",
                              valueLabel: detailPhotosValue),
                makeDetailRow(icon: "icon_tag",
                              titleKey: "settings.import.preview_detail_tags_location",
                              valueLabel: detailTagsValue),
            ],
            repinCoverButtons: false
        )
        detailCard = detail.card

        view.addSubview(topBar)
        view.addSubview(scrollView)
        view.addSubview(confirmButton)
        scrollView.addSubview(contentStack)
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.isHidden = true
        contentStack.addArrangedSubview(countLabel)
        contentStack.addArrangedSubview(rangeLabel)
        contentStack.addArrangedSubview(forecastCard)
        if let detailCard = detailCard {
            contentStack.addArrangedSubview(detailCard)
        }
        contentStack.addArrangedSubview(sampleCard)
        // 空态进滚动栈 wrap（与时间线同口径）：0 篇时计数行仍在上方，
        // wrap 撑满剩余视口高、中心坐 wrap 上三分之一，下拉同拍；
        // 有篇时 wrap 整藏塌掉，不留空白。
        emptyWrap.translatesAutoresizingMaskIntoConstraints = false
        emptyWrap.isHidden = true
        contentStack.addArrangedSubview(emptyWrap)
        let emptyWrapHeight = emptyWrap.heightAnchor.constraint(
            equalTo: scrollView.frameLayoutGuide.heightAnchor, constant: -120)
        emptyWrapHeight.priority = UILayoutPriority(999)
        emptyWrapHeight.isActive = true
        emptyWrap.addSubview(emptyStateView)
        NSLayoutConstraint.activate([
            emptyStateView.centerXAnchor.constraint(equalTo: emptyWrap.centerXAnchor),
            BearyStateView.upperThirdCenterYConstraint(for: emptyStateView, in: emptyWrap),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: emptyWrap.leadingAnchor, constant: BearySpace.lg),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: emptyWrap.trailingAnchor, constant: -BearySpace.lg),
            emptyStateView.topAnchor.constraint(greaterThanOrEqualTo: emptyWrap.topAnchor),
            emptyStateView.bottomAnchor.constraint(lessThanOrEqualTo: emptyWrap.bottomAnchor),
        ])
        contentStack.setCustomSpacing(BearySpace.md, after: countLabel)
        contentStack.setCustomSpacing(BearySpace.md, after: rangeLabel)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            topBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: confirmButton.topAnchor, constant: -12),
            confirmButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            confirmButton.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            confirmButton.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            confirmButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            // 内容栈钉 contentLayoutGuide（钉 scrollView 本体会把内容压进一屏高、滚不动）。
            // 不设最小高：旧版最小高把短内容撑满整屏、卡片被拉高
            // （与手动对字段页同款问题，2026-12-14 一并修）。
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -12),
        ])
        contentColumnWidth = contentStack.widthAnchor.constraint(equalToConstant: 0)
        contentColumnWidth?.isActive = true
        confirmColumnWidth = confirmButton.widthAnchor.constraint(equalToConstant: 0)
        confirmColumnWidth?.isActive = true
        updateColumnWidth()
    }

    private func makeDetailRow(icon: String, titleKey: String, valueLabel: UILabel) -> UIView {
        let iconView = UIImageView(image: BearyIconImages.image(named: icon, pointSize: 24))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor = BearyColors.ink
        iconView.contentMode = .scaleAspectFit
        iconView.isAccessibilityElement = false
        let label = BearySettingsUI.makeLabel(font: BearyDynamicType.diaryBodyFont(), color: BearyColors.ink, lines: 0, alignment: .natural, lineBreakMode: .byTruncatingTail)
        label.text = NSLocalizedString(titleKey, comment: "")
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = BearyDynamicType.secondaryFont()
        valueLabel.adjustsFontForContentSizeCategory = true
        valueLabel.textColor = BearyColors.gray
        valueLabel.textAlignment = .right
        valueLabel.numberOfLines = 0
        let row = UIStackView(arrangedSubviews: [iconView, label, valueLabel])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = BearySpace.md
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
        ])
        return row
    }

    private func fillContent() {
        countLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("settings.import.preview_count", comment: "") as NSString, entries.count) as String
        guard let first = entries.first, let last = entries.last else {
            // 0 篇：显空态、藏预告/样例空卡，确认钮禁用（点了也导不了）。
            BearyMotion.setHidden(true, on: rangeLabel)
            BearyMotion.setHidden(true, on: forecastCard)
            if let detailCard = detailCard {
                BearyMotion.setHidden(true, on: detailCard)
            }
            BearyMotion.setHidden(true, on: sampleCard)
            emptyStateView.configure(
                kind: .empty,
                title: NSLocalizedString("settings.import.empty", comment: ""),
                subtitle: nil,
                iconName: "icon_diary",
                actionTitle: nil
            )
            emptyStateView.isHidden = false
            emptyWrap.isHidden = false
            confirmButton.isEnabled = false
            return
        }
        let startText = Self.dayString(ms: first.createdAtMs, tzName: first.tzName)
        let endText = Self.dayString(ms: last.createdAtMs, tzName: last.tzName)
        if first.createdAtMs == last.createdAtMs {
            rangeLabel.text = startText
        } else {
            rangeLabel.text = String(format: NSLocalizedString("settings.import.preview_range", comment: ""), startText, endText)
        }
        // 预告两行：篇数行恒显；媒体行恒显图片数，录音／视频
        // 将导入与未导入分开报（多余段、缺文件、格式不支持都
        // 在未导入数里明说），不混进照片口径、不冒充会导。
        var forecastLines = [String(format: NSLocalizedString("settings.import.preview_forecast_entries", comment: ""), forecast.willImport, forecast.duplicateSkipped)]
        if forecast.otherSkipped > 0 {
            forecastLines[0] += " · " + String(format: NSLocalizedString("settings.import.skipped", comment: ""), forecast.otherSkipped)
        }
        var mediaParts = [NSString.localizedStringWithFormat(NSLocalizedString("settings.import.preview_forecast_photos_only", comment: "") as NSString, forecast.photos) as String]
        if forecast.voice > 0 {
            mediaParts.append(NSString.localizedStringWithFormat(NSLocalizedString("settings.import.preview_forecast_voice", comment: "") as NSString, forecast.voice) as String)
        }
        if forecast.videos > 0 {
            mediaParts.append(NSString.localizedStringWithFormat(NSLocalizedString("settings.import.preview_forecast_videos", comment: "") as NSString, forecast.videos) as String)
        }
        if forecast.photosNotImported > 0 {
            mediaParts.append(NSString.localizedStringWithFormat(NSLocalizedString("settings.import.no_photos", comment: "") as NSString, forecast.photosNotImported) as String)
        }
        if forecast.voiceNotImported > 0 {
            mediaParts.append(NSString.localizedStringWithFormat(NSLocalizedString("settings.import.no_voice", comment: "") as NSString, forecast.voiceNotImported) as String)
        }
        if forecast.videosNotImported > 0 {
            mediaParts.append(NSString.localizedStringWithFormat(NSLocalizedString("settings.import.no_videos", comment: "") as NSString, forecast.videosNotImported) as String)
        }
        forecastLines.append(mediaParts.joined(separator: " · "))
        forecastLabel.text = forecastLines.joined(separator: "\n")
        // 明细行：最早一篇日期、带图篇数、标签／地点是否已对应。
        detailEarliestValue.text = startText
        let withPhotos = entries.filter { !$0.photos.isEmpty }.count
        detailPhotosValue.text = NSString.localizedStringWithFormat(NSLocalizedString("settings.import.preview_detail_photos_value", comment: "") as NSString, withPhotos) as String
        let hasTagsOrLocation = entries.contains {
            !$0.tags.isEmpty || $0.locationName != nil || $0.latitude != nil
        }
        detailTagsValue.text = NSLocalizedString(
            hasTagsOrLocation
                ? "settings.import.preview_detail_matched"
                : "settings.import.preview_detail_none",
            comment: "")
        // 确认钮写明实际将导入篇数（重复跳过不算）；0 篇禁用，
        // 不让用户点一个导不了的钮。
        confirmButton.setTitle(
            NSString.localizedStringWithFormat(NSLocalizedString("settings.import.confirm_count", comment: "") as NSString, forecast.willImport) as String,
            for: .normal)
        if forecast.willImport == 0 {
            // 将导入 0 篇（全是重复）：藏样例卡，不拿一篇不会导的当样例。
            BearyMotion.setHidden(true, on: sampleCard)
            confirmButton.isEnabled = false
        }
        // 样例抽最早一篇：标题一行（无标题时取正文前 40 字）、日期一行。
        guard let sample = entries.first(where: { !$0.faceLocked && !$0.archived }) else {
            BearyMotion.setHidden(true, on: sampleCard)
            return
        }
        let rawSampleTitle = !sample.title.trimmed.isEmpty
            ? sample.title : String(sample.content.prefix(40))
        sampleTitleLabel.text = rawSampleTitle
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        sampleDateLabel.text = Self.dateTimeString(ms: sample.createdAtMs, tzName: sample.tzName)
    }

    // 日期走 App 语言统一入口（不自建系统 locale 的 DateFormatter，
    // 免得英文句子里嵌中文日期）；时区仍取条目时区。
    private static func dayString(ms: Int, tzName: String) -> String {
        BearyLocalizedDate.yearMonthDayString(
            from: Date(millisecondsSince1970: ms),
            timeZone: BearyBeijingDay.timeZone(tzName: tzName))
    }

    private static func dateTimeString(ms: Int, tzName: String) -> String {
        BearyLocalizedDate.yearMonthDayTimeString(
            from: Date(millisecondsSince1970: ms),
            timeZone: BearyBeijingDay.timeZone(tzName: tzName))
    }

    @objc private func closeButtonTapped() {
        didReportExit = true
        onCancel?()
        dismiss(animated: BearyMotion.animated(true))
    }

    @objc private func confirmButtonTapped() {
        guard !entries.isEmpty else { return }
        didReportExit = true
        onConfirm?()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 左边缘滑出绕过关闭钮：补报取消，设置页复位导入行（D11-2）。
        if isBeingDismissed, !didReportExit {
            didReportExit = true
            onCancel?()
        }
    }
}
