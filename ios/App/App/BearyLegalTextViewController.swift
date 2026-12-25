import UIKit

// O-2 拆分：设置页隐私/协议原生文字页（自 BearySettingsViewController.swift 纯搬移，零行为变化）


/// 设置页隐私/协议原生文字页：纯原生 UITextView 渲染服务器下发文字，
/// 不开网页、不挂 WKWebView（App 独立化方向）。全屏 modal，关闭即 dismiss。
/// updateText 只换 textView 文字，不重建页面、不重播动效。
final class BearyLegalTextViewController: UIViewController {
    private let pageTitle: String
    private let pageText: String
    private let legalDoc: BearyLegalServerText.Doc?
    private let legalLanguage: String?
    private weak var showingChangeNotice: UIViewController?
    /// 已存的服务器更新日期（BearyLegalServerText.cachedUpdatedAt）；无值时该行不占高度。
    private var currentVersionText: String?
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

    /// Open-source license text is not a legal-policy/terms document.
    convenience init(pageTitle: String, pageText: String) {
        self.init(pageTitle: pageTitle, pageText: pageText, pageVersion: nil, legalDoc: nil)
    }

    /// All official legal links construct the page from its typed document.
    convenience init(pageTitle: String, document: BearyLegalServerText.Doc) {
        self.init(pageTitle: pageTitle,
                  pageText: BearyLegalServerText.displayText(for: document),
                  pageVersion: BearyLegalServerText.cachedUpdatedAt(for: document),
                  legalDoc: document)
    }

    private init(pageTitle: String, pageText: String, pageVersion: String?, legalDoc: BearyLegalServerText.Doc?) {
        self.pageTitle = pageTitle
        self.pageText = pageText
        self.currentVersionText = pageVersion
        self.legalDoc = legalDoc
        self.legalLanguage = legalDoc == nil ? nil : BearyLegalServerText.lang
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        let topBar = BearyTopBar(title: pageTitle, backLeadingInset: 0, adaptiveHeight: true) { [weak self] in self?.closeTapped() }
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.isSelectable = true
        // 扫查组：此前裸 15pt，隐私/条款长文本不跟随系统字号（本页顶栏已
        // 在 #343 跟随，只剩正文漏网）；UITextView 配 scaledFont + adjusts
        // 后档位变化自动重算字号，滚动区高度自适应，无固定高可撑破。
        textView.font = BearyDynamicType.secondaryFont()
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = BearyColors.ink
        textView.backgroundColor = BearyColors.bg
        textView.text = pageText
        textView.textContainerInset = UIEdgeInsets(top: BearySpace.lg, left: 0, bottom: BearySpace.lg, right: 0)
        // 清默认 5pt lineFragmentPadding，正文左缘与版本行齐平。
        textView.textContainer.lineFragmentPadding = 0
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
            versionTopConstraint!,
            versionLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            versionLabel.trailingAnchor.constraint(equalTo: textView.trailingAnchor),
            textView.topAnchor.constraint(equalTo: versionLabel.bottomAnchor),
            textView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            textView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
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
        presentChangeNoticeIfNeeded()
    }

    /// 重大变更提示（D14）：服务器版本变化时存下的说明，法律页弹一次。
    private func presentChangeNoticeIfNeeded() {
        guard let doc = legalDoc, let language = legalLanguage,
              language == BearyLegalServerText.lang,
              isViewLoaded, view.window != nil, !isBeingDismissed, !isBeingPresented,
              presentedViewController == nil, showingChangeNotice == nil,
              let notice = BearyLegalServerText.pendingChangeNotice(for: doc, language: language)
        else { return }
        // 仍走原确认 sheet；只有它真正呈现在这份全文之上才记为展示。
        // 这不是“用户已读/同意条款”的回执。
        let sheet = BearyConfirmSheetViewController(
            title: NSLocalizedString("settings.legal_change_title", comment: ""),
            message: notice.message,
            actions: [BearyConfirmSheet.Action(title: NSLocalizedString("common.got_it", comment: ""), style: .cancel)])
        showingChangeNotice = sheet
        let started = BearySystemSheet.present(sheet, from: self) { [weak self, weak sheet] in
            guard let self = self, let sheet = sheet else { return }
            let evidence = BearyLegalNoticeStore.DisplayEvidence(
                completed: true,
                exactPresenterAndSheet: self.showingChangeNotice === sheet
                    && self.presentedViewController === sheet && sheet.presentingViewController === self,
                pageAndSheetVisible: self.viewIfLoaded?.window != nil && sheet.viewIfLoaded?.window != nil,
                sameDocumentAndLanguage: self.legalDoc == doc && self.legalLanguage == language
                    && BearyLegalServerText.lang == language,
                leavingPage: self.isBeingDismissed || sheet.isBeingDismissed)
            BearyLegalServerText.acknowledgeDisplayedChangeNotice(notice, evidence: evidence)
        }
        if !started, showingChangeNotice === sheet {
            showingChangeNotice = nil
        }
    }

    private func applyVersionText(_ version: String?) {
        currentVersionText = version
        if let version = version, !version.isEmpty {
            versionLabel.text = version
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
        BearyDesktop.isWide(w) ? BearyDesktop.columnWidth : max(w - 32, 0)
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
        presentChangeNoticeIfNeeded()
    }
}
