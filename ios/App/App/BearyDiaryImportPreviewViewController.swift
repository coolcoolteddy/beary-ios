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

    private let closeButton = BearyGlassButton.navCircle(type: .custom)
    private let titleLabel = UILabel()
    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let countLabel = UILabel()
    private let rangeLabel = UILabel()
    private let forecastLabel = UILabel()
    private let sampleTitleLabel = UILabel()
    private let sampleDateLabel = UILabel()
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
        let target = BearyDesktop.isWide(w) ? 600 : max(w - 32, 0)
        if contentColumnWidth?.constant != target {
            contentColumnWidth?.constant = target
        }
        if confirmColumnWidth?.constant != target {
            confirmColumnWidth?.constant = target
        }
    }

    private func buildLayout() {
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setTitle(nil, for: .normal)
        closeButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        closeButton.addTarget(self, action: #selector(closeButtonTapped), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.textAlignment = .center
        titleLabel.text = NSLocalizedString("settings.import.preview_title", comment: "")

        let topBar = UIView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(closeButton)
        topBar.addSubview(titleLabel)
        let topBarContentHeight = topBar.heightAnchor.constraint(equalTo: titleLabel.heightAnchor, constant: 12)
        topBarContentHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            topBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            topBarContentHeight,
            topBar.heightAnchor.constraint(lessThanOrEqualToConstant: 88),
            closeButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 0),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            titleLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            closeButton.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: 0),
            closeButton.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: 0),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: 6),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: -6),
        ])

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delaysContentTouches = false
        scrollView.contentInsetAdjustmentBehavior = .never
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.xl
        contentStack.alignment = .fill

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = BearyDynamicType.diaryBodyFont()
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = BearyColors.ink
        countLabel.numberOfLines = 0
        rangeLabel.translatesAutoresizingMaskIntoConstraints = false
        rangeLabel.font = BearyDynamicType.smallBodyFont()
        rangeLabel.adjustsFontForContentSizeCategory = true
        rangeLabel.textColor = BearyColors.gray
        rangeLabel.numberOfLines = 0

        // 预告卡：浅橙底＋橙描边，两行说清将导入／跳过重复／照片原图／未导入。
        let forecastCard = UIView()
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

        let sampleCard = UIView()
        sampleCard.translatesAutoresizingMaskIntoConstraints = false
        sampleCard.backgroundColor = BearyColors.surface1
        sampleCard.layer.cornerRadius = BearyCorners.single
        sampleCard.clipsToBounds = true
        sampleTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        sampleTitleLabel.font = BearyDynamicType.cardTitleFont()
        sampleTitleLabel.adjustsFontForContentSizeCategory = true
        sampleTitleLabel.textColor = BearyColors.ink
        sampleTitleLabel.numberOfLines = 1
        sampleTitleLabel.lineBreakMode = .byTruncatingTail
        sampleDateLabel.translatesAutoresizingMaskIntoConstraints = false
        sampleDateLabel.font = BearyDynamicType.smallBodyFont()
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
            confirmButton.heightAnchor.constraint(equalToConstant: confirmHeight),
        ])

        view.addSubview(topBar)
        view.addSubview(scrollView)
        view.addSubview(confirmButton)
        scrollView.addSubview(contentStack)
        contentStack.addArrangedSubview(countLabel)
        contentStack.addArrangedSubview(rangeLabel)
        contentStack.addArrangedSubview(forecastCard)
        contentStack.addArrangedSubview(sampleCard)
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
            // 内容栈钉 contentLayoutGuide（钉 scrollView 本体会把内容压进一屏高、滚不动）；
            // 最小高 = 框架高 -24，短内容时与旧版同高，长样例/大字号时内容长高可滚。
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -12),
            contentStack.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor, constant: -24),
        ])
        contentColumnWidth = contentStack.widthAnchor.constraint(equalToConstant: 0)
        contentColumnWidth?.isActive = true
        confirmColumnWidth = confirmButton.widthAnchor.constraint(equalToConstant: 0)
        confirmColumnWidth?.isActive = true
        updateColumnWidth()
    }

    private func fillContent() {
        countLabel.text = String(format: NSLocalizedString("settings.import.preview_count", comment: ""), entries.count)
        guard let first = entries.first, let last = entries.last else { return }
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
        dismiss(animated: true)
    }

    @objc private func confirmButtonTapped() {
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
