import UIKit

// O-2 拆分：设置页隐私/协议原生文字页（自 BearySettingsViewController.swift 纯搬移，零行为变化）


/// 设置页隐私/协议原生文字页：纯原生 UITextView 渲染服务器下发文字，
/// 不开网页、不挂 WKWebView（App 独立化方向）。全屏 modal，关闭即 dismiss。
/// updateText 只换 textView 文字，不重建页面、不重播动效。
final class BearyLegalTextViewController: UIViewController {
    private let pageTitle: String
    private let pageText: String
    /// 已存的服务器更新日期（BearyLegalServerText.cachedUpdatedAt）；无值时该行不占高度。
    private var currentVersionText: String?
    private let closeButton = BearyGlassButton.navCircle(type: .system)
    private let titleLabel = UILabel()
    private let textView = UITextView()
    /// 法律页版本行：顶栏与正文之间的小字灰行（“更新日期：…”），供用户比对版本。
    /// 无版本时高度约束生效（0 高）、有版本时放开由文字固有高度撑开；顶栏到该行的间距同理切换。
    private let versionLabel = UILabel()
    private var versionTopConstraint: NSLayoutConstraint?
    private var versionHeightConstraint: NSLayoutConstraint?
    /// 审计第 2 项：顶栏与正文列共用同一等值宽度约束，宽度由
    /// updateSubpageColumnWidths 按当前屏宽算出（见 columnWidth(forViewWidth:)）。
    private var topBarColumnWidth: NSLayoutConstraint?
    private var contentColumnWidth: NSLayoutConstraint?
    /// 116 子页空白守卫（同 BearySettingsSubpages.swift 守卫说明）。
    private let subpageLayoutGuard = BearySubpageLayoutGuard()
    private var topBarView: UIView?

    init(pageTitle: String, pageText: String, pageVersion: String? = nil) {
        self.pageTitle = pageTitle
        self.pageText = pageText
        self.currentVersionText = pageVersion
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        // 全屏页左上角统一左箭头：此前是文字“关闭”，现改 icon_back 图标钮
        // （左上角位置与 44pt 热区不动，行为仍是 closeTapped 关页；本页由
        // 设置页路与登录页路共用，两路的 EdgeDismiss 各自在开页处接）。
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setTitle(nil, for: .normal)
        closeButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = "返回"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.textAlignment = .center
        titleLabel.text = pageTitle
        let topBar = UIView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(closeButton)
        topBar.addSubview(titleLabel)
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.isSelectable = true
        // 扫查组：此前裸 15pt，隐私/条款长文本不跟随系统字号（本页顶栏已
        // 在 #343 跟随，只剩正文漏网）；UITextView 配 scaledFont + adjusts
        // 后档位变化自动重算字号，滚动区高度自适应，无固定高可撑破。
        textView.font = BearyDynamicType.smallBodyFont()
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = BearyColors.ink
        textView.backgroundColor = BearyColors.bg
        textView.text = pageText
        textView.textContainerInset = UIEdgeInsets(top: BearySpace.lg, left: BearySpace.lg, bottom: BearySpace.lg, right: BearySpace.lg)
        versionLabel.translatesAutoresizingMaskIntoConstraints = false
        versionLabel.font = BearyDynamicType.secondaryFont()
        versionLabel.adjustsFontForContentSizeCategory = true
        versionLabel.textColor = BearyColors.gray
        versionLabel.numberOfLines = 0
        view.addSubview(topBar)
        view.addSubview(versionLabel)
        view.addSubview(textView)
        topBarView = topBar
        // 审计第 2 项：顶栏与正文列同宽居中，宽度由 updateSubpageColumnWidths
        // 经 columnWidth(forViewWidth:) 统一算出，不再用全宽（priority 750）
        // ＋ ≤600（必需）两约束协商——后者在 601…820pt 区间会把两列都提前
        // 卡在 600pt，顶栏与正文列的 600 上限只在 ≥821pt 时由计算入口给出。
        versionTopConstraint = versionLabel.topAnchor.constraint(equalTo: topBar.bottomAnchor)
        versionHeightConstraint = versionLabel.heightAnchor.constraint(equalToConstant: 0)
        applyVersionText(currentVersionText)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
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
            versionTopConstraint!,
            // 与正文列同宽同左：iPhone 全宽、iPad 600 居中时都与正文左缘对齐。
            versionLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 16),
            versionLabel.trailingAnchor.constraint(equalTo: textView.trailingAnchor, constant: -16),
            textView.topAnchor.constraint(equalTo: versionLabel.bottomAnchor),
            textView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            textView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ] + BearySubpageTopBarHeight.constraints(for: topBar, titleLabel: titleLabel))
        topBarColumnWidth = topBar.widthAnchor.constraint(equalToConstant: 0)
        topBarColumnWidth?.isActive = true
        contentColumnWidth = textView.widthAnchor.constraint(equalToConstant: 0)
        contentColumnWidth?.isActive = true
        updateSubpageColumnWidths()
    }

    @objc private func closeTapped() {
        dismiss(animated: BearyMotion.animated(true))
    }

    /// 服务器刷新回包后只换文字：不重建视图、不动滚动位置以外的状态。
    func updateText(_ text: String) {
        guard textView.text != text else { return }
        textView.text = text
    }

    /// 刷新已存更新日期的展示：有值显一行小字灰字、无值整行不占高度。
    /// 调用时若视图未加载，只记值、viewDidLoad 时再按记的值布局。
    func updateVersionText(_ version: String?) {
        applyVersionText(version)
    }

    private func applyVersionText(_ version: String?) {
        currentVersionText = version
        if let version = version, !version.isEmpty {
            versionLabel.text = "更新日期：\(version)"
            versionLabel.isHidden = false
            versionTopConstraint?.constant = 8
            versionHeightConstraint?.isActive = false
        } else {
            versionLabel.text = nil
            versionLabel.isHidden = true
            versionTopConstraint?.constant = 0
            versionHeightConstraint?.isActive = true
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        subpageLayoutGuard.resetForAppearance()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateSubpageColumnWidths()
        subpageLayoutGuard.applyIfNeeded(page: pageTitle, view: view, topView: topBarView, contentViews: [textView], presentation: "fullScreen+fadeRise")
    }

    /// 列宽唯一计算入口：BearySettingsSubpages.updateSubpageColumnWidths
    /// 同款 ≥821 门禁——仅 iPad 且宽 ≥821 锁 600 居中，其余全宽减 32（规范 §3 内容列）。
    /// 本页顶栏与正文列原即同宽居中，故共用此值；600 上限不再以独立约束形式存在。
    private func columnWidth(forViewWidth w: CGFloat) -> CGFloat {
        BearyDesktop.isWide(w) ? 600 : max(w - 32, 0)
    }

    /// 列宽只由 view.bounds 定；顶栏与正文列在同一入口算出同一目标值、
    /// 写入各自等值约束；bounds 为 0 时跳过不钉死；值不变时不写，避免布局环。
    /// viewDidLayoutSubviews 每轮调用，故分屏 / 旋转改宽时两列同步跟进。
    private func updateSubpageColumnWidths() {
        let w = view.bounds.width
        guard w > 0 else { return }
        let target = columnWidth(forViewWidth: w)
        if topBarColumnWidth?.constant != target {
            topBarColumnWidth?.constant = target
        }
        if contentColumnWidth?.constant != target {
            contentColumnWidth?.constant = target
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 117 终态偏离兜底：动画结束后的最终帧再校一次。
        subpageLayoutGuard.applyAfterAppearance(page: pageTitle, view: view, topView: topBarView, contentViews: [textView], presentation: "fullScreen+fadeRise")
    }
}
