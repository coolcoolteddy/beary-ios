import UIKit

/// 导入预览页：认出几篇、时间跨度、导入预告（将导入／跳过重复／照片）、
/// 抽一篇样例（标题与日期拆两行）；确认钮吸底，点「导入」开始导。
/// 导入本身不在本页跑——确认后由设置页在后台串行执行。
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
    private let sampleTitleLabel = UILabel()
    private let sampleDateLabel = UILabel()
    private let forecastCard = UIView()
    private let sampleCard = BearySettingsUI.makeCardView()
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
        scrollView.contentInsetAdjustmentBehavior = .never
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.xxl
        contentStack.alignment = .fill

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = BearyDynamicType.diaryBodyFont()
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = BearyColors.ink
        countLabel.numberOfLines = 0
        rangeLabel.translatesAutoresizingMaskIntoConstraints = false
        rangeLabel.font = BearyDynamicType.secondaryFont()
        rangeLabel.adjustsFontForContentSizeCategory = true
        rangeLabel.textColor = BearyColors.gray
        rangeLabel.numberOfLines = 0

        // 预告卡：浅橙底＋橙描边，两行说清将导入／跳过重复／照片原图／未导入。
        forecastCard.translatesAutoresizingMaskIntoConstraints = false
        forecastCard.backgroundColor = BearyColors.alpha(BearyColors.orange, 0.08)
        forecastCard.layer.cornerRadius = BearyCorners.single
        forecastCard.layer.borderWidth = 1
        forecastCard.layer.bearyDynamicBorderColor = BearyColors.orange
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
        let sampleStack = UIStackView(arrangedSubviews: [sampleTitleLabel, sampleDateLabel])
        sampleStack.translatesAutoresizingMaskIntoConstraints = false
        sampleStack.axis = .vertical
        sampleStack.spacing = BearySpace.md
        sampleStack.alignment = .fill
        sampleCard.addSubview(sampleStack)
        NSLayoutConstraint.activate([
            sampleStack.topAnchor.constraint(equalTo: sampleCard.topAnchor, constant: 16),
            sampleStack.leadingAnchor.constraint(equalTo: sampleCard.leadingAnchor, constant: 16),
            sampleStack.trailingAnchor.constraint(equalTo: sampleCard.trailingAnchor, constant: -16),
            sampleStack.bottomAnchor.constraint(equalTo: sampleCard.bottomAnchor, constant: -16),
        ])

        // 确认钮吸底：不在滚动区内，内容再长也够得着；高 52 满足 44 热区，
        // 圆角走高一半的药丸口径。
        confirmButton.translatesAutoresizingMaskIntoConstraints = false
        confirmButton.setTitle(NSLocalizedString("settings.import.confirm", comment: ""), for: .normal)
        confirmButton.addTarget(self, action: #selector(confirmButtonTapped), for: .touchUpInside)
        confirmButton.bearyAddPressFeedback()
        let confirmHeight: CGFloat = 52
        confirmButton.layer.cornerRadius = confirmHeight / 2
        NSLayoutConstraint.activate([
            confirmButton.heightAnchor.constraint(greaterThanOrEqualToConstant: confirmHeight),
        ])

        view.addSubview(topBar)
        view.addSubview(scrollView)
        view.addSubview(confirmButton)
        scrollView.addSubview(contentStack)
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.isHidden = true
        contentStack.addArrangedSubview(countLabel)
        contentStack.addArrangedSubview(rangeLabel)
        contentStack.addArrangedSubview(forecastCard)
        contentStack.addArrangedSubview(sampleCard)
        // 空态光学中心（规范 §9 上移 40），不跟内容栈顶部堆叠。
        view.addSubview(emptyStateView)
        NSLayoutConstraint.activate([
            emptyStateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: BearyStateView.opticalCenterYOffset),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.lg),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.lg),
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

    private func fillContent() {
        countLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("settings.import.preview_count", comment: "") as NSString, entries.count) as String
        guard let first = entries.first, let last = entries.last else {
            // 0 篇：显空态、藏预告/样例空卡，确认钮禁用（点了也导不了）。
            BearyMotion.setHidden(true, on: rangeLabel)
            BearyMotion.setHidden(true, on: forecastCard)
            BearyMotion.setHidden(true, on: sampleCard)
            emptyStateView.configure(
                kind: .empty,
                title: NSLocalizedString("settings.import.empty", comment: ""),
                subtitle: nil,
                iconName: "icon_diary",
                actionTitle: nil
            )
            emptyStateView.isHidden = false
            confirmButton.isEnabled = false
            BearyMotion.animateAlpha(confirmButton, to: 0.4)
            return
        }
        let startText = Self.dayString(ms: first.createdAtMs, tzName: first.tzName)
        let endText = Self.dayString(ms: last.createdAtMs, tzName: last.tzName)
        if first.createdAtMs == last.createdAtMs {
            rangeLabel.text = startText
        } else {
            rangeLabel.text = String(format: NSLocalizedString("settings.import.preview_range", comment: ""), startText, endText)
        }
        // 预告两行：篇数行恒显；照片行在无照片且无未导入时不显，不报 0。
        var forecastLines = [String(format: NSLocalizedString("settings.import.preview_forecast_entries", comment: ""), forecast.willImport, forecast.duplicateSkipped)]
        if forecast.otherSkipped > 0 {
            forecastLines[0] += " · " + String(format: NSLocalizedString("settings.import.skipped", comment: ""), forecast.otherSkipped)
        }
        if forecast.photos > 0 || forecast.photosNotImported > 0 {
            forecastLines.append(String(format: NSLocalizedString("settings.import.preview_forecast_photos", comment: ""), forecast.photos, forecast.photosNotImported))
        }
        forecastLabel.text = forecastLines.joined(separator: "\n")
        // 样例抽最早一篇：标题一行（无标题时取正文前 40 字）、日期一行。
        let rawSampleTitle = !first.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? first.title : String(first.content.prefix(40))
        sampleTitleLabel.text = rawSampleTitle
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        sampleDateLabel.text = Self.dateTimeString(ms: first.createdAtMs, tzName: first.tzName)
    }

    private static func dayString(ms: Int, tzName: String) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.timeZone = BearyBeijingDay.timeZone(tzName: tzName)
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
    }

    private static func dateTimeString(ms: Int, tzName: String) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.timeZone = BearyBeijingDay.timeZone(tzName: tzName)
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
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
