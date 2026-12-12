import UIKit

/// 导入预览页：认出几篇、时间跨度、抽一篇样例；点「导入」开始导。
/// 导入本身不在本页跑——确认后由设置页在后台串行执行。
final class BearyDiaryImportPreviewViewController: UIViewController {

    var onConfirm: (() -> Void)?
    var onCancel: (() -> Void)?

    /// 是否已回报退出（确认／取消任一）：左边缘滑出不走关闭钮，
    /// viewDidDisappear 靠它补报取消，防导入行锁死（D11-2）。
    private var didReportExit = false

    private let entries: [BearyDiaryImport.ImportEntry]

    private let closeButton = BearyGlassButton.navCircle(type: .custom)
    private let titleLabel = UILabel()
    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let countLabel = UILabel()
    private let rangeLabel = UILabel()
    private let sampleLabel = UILabel()
    private let confirmButton = BearyButton(style: .primaryPill(.orange))
    private var contentColumnWidth: NSLayoutConstraint?

    init(entries: [BearyDiaryImport.ImportEntry]) {
        self.entries = entries.sorted { $0.createdAtMs < $1.createdAtMs }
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
        countLabel.font = BearyDynamicType.smallBodyFont()
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = BearyColors.ink
        countLabel.numberOfLines = 0
        rangeLabel.translatesAutoresizingMaskIntoConstraints = false
        rangeLabel.font = BearyDynamicType.buttonRegularFont()
        rangeLabel.adjustsFontForContentSizeCategory = true
        rangeLabel.textColor = BearyColors.gray
        rangeLabel.numberOfLines = 0

        let sampleCard = UIView()
        sampleCard.translatesAutoresizingMaskIntoConstraints = false
        sampleCard.backgroundColor = BearyColors.surface1
        sampleCard.layer.cornerRadius = BearyCorners.single
        sampleCard.clipsToBounds = true
        sampleLabel.translatesAutoresizingMaskIntoConstraints = false
        sampleLabel.font = BearyDynamicType.smallBodyFont()
        sampleLabel.adjustsFontForContentSizeCategory = true
        sampleLabel.textColor = BearyColors.ink
        sampleLabel.numberOfLines = 0
        sampleCard.addSubview(sampleLabel)
        NSLayoutConstraint.activate([
            sampleLabel.topAnchor.constraint(equalTo: sampleCard.topAnchor, constant: 16),
            sampleLabel.leadingAnchor.constraint(equalTo: sampleCard.leadingAnchor, constant: 16),
            sampleLabel.trailingAnchor.constraint(equalTo: sampleCard.trailingAnchor, constant: -16),
            sampleLabel.bottomAnchor.constraint(equalTo: sampleCard.bottomAnchor, constant: -16),
        ])

        confirmButton.translatesAutoresizingMaskIntoConstraints = false
        confirmButton.setTitle(NSLocalizedString("settings.import.confirm", comment: ""), for: .normal)
        confirmButton.addTarget(self, action: #selector(confirmButtonTapped), for: .touchUpInside)
        confirmButton.bearyAddPressFeedback()
        NSLayoutConstraint.activate([
            confirmButton.heightAnchor.constraint(equalToConstant: BearyButtonStyle.primaryPill(.orange).height),
        ])

        view.addSubview(topBar)
        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)
        contentStack.addArrangedSubview(countLabel)
        contentStack.addArrangedSubview(rangeLabel)
        contentStack.addArrangedSubview(sampleCard)
        contentStack.addArrangedSubview(confirmButton)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            topBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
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
        // 样例抽最早一篇：标题（无标题时取正文前 40 字）＋日期。
        let sampleTitle: String
        if !first.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sampleTitle = first.title
        } else {
            sampleTitle = String(first.content.prefix(40))
        }
        sampleLabel.text = String(format: NSLocalizedString("settings.import.preview_sample", comment: ""), sampleTitle, Self.dateTimeString(ms: first.createdAtMs, tzName: first.tzName))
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
