import UIKit

// ===== 新用户导入引导（2026-12-19 Li 定 v11，风格与现行 sheet 统一）=====
// 首次打开、本地无真日记（示例不算）时弹一张底 sheet，把以前的日记带过来；
// 只弹一次，老用户不弹。无 logo、无图标。导入直开文件选择器自动识别，
// 与设置页导入共用 BearyDiaryImportCoordinator；联系走反馈页预填。
// 部署目标 iOS 16.0、Swift 5.0——只用闭包回调，不用 async/await。

enum BearyImportOnboarding {

    static let seenKey = "beary.importOnboarding.seen"
    /// 已判定为新用户、引导还没真弹出来（被锁屏／已有 modal 挡下，
    /// 或进程在呈现前被杀）：持久标记，下次启动凭它继续待弹，不被
    /// 示例播种的 seededKey 误判成老用户永失（专家 r3 第 9 位）。
    private static let pendingKey = "beary.importOnboarding.pending"
    /// 下滑误关次数：误关最多再来一次，第二次误关记已看过（D6，
    /// 与首篇通知卡同口径）。
    private static let dismissCountKey = "beary.importOnboarding.dismissCount"

    /// 本进程启动时判定为新用户、待呈现。判定必须在示例播种／单桶迁移
    /// 之前做（captureLaunchEligibility 由 chrome viewDidLoad 早段调用），
    /// 否则新装的播种标记会把自己误判成老用户。
    private static var eligibleThisLaunch = false

    /// 启动判定：已看过直接不弹；老用户（示例已播种／曾登录／已有真日记）
    /// 当场记已看过、永不弹；其余（全新安装、无真日记）本进程待弹。
    /// 短路顺序：标记与会话先判，读盘只留给无标记无会话的存量空桶。
    static func captureLaunchEligibility() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: seenKey) else {
            defaults.removeObject(forKey: pendingKey)
            return
        }
        // 上次已判定待弹还没弹成：示例播种／登录态都不再作老用户
        // 证据（播种正是在判定之后发生的）；只复核真日记——已经
        // 自己写上了就不必再弹，当场收口。
        let pending = defaults.bool(forKey: pendingKey)
        if !pending,
           defaults.bool(forKey: BearySampleDiaries.seededKey)
            || SessionManager.shared.hasPriorSession
            || SessionManager.shared.hasCachedSession {
            defaults.set(true, forKey: seenKey)
            return
        }
        let existing = BearyEntrySyncStore.loadReadableEntries(
            accountId: BearySampleDiaries.guestAccountId) ?? []
        let sampleIds = Entry.sampleEntryIds
        if existing.contains(where: { !sampleIds.contains($0.id ?? "") }) {
            defaults.set(true, forKey: seenKey)
            defaults.removeObject(forKey: pendingKey)
            return
        }
        defaults.set(true, forKey: pendingKey)
        eligibleThisLaunch = true
    }

    /// veil 揭开后调用：弹出来不记已看过——误关（下滑收起）最多
    /// 再来一次，第二次误关记已看过（D6）；主动点导入／联系／
    /// 先逛逛当场记（见 markSeen）；被锁屏／已有 modal
    /// 挡下时不记，下次 viewDidAppear 还能再试。返回是否已呈现
    /// （调用方据此决定本轮还查不查公告，避免叠弹）。
    @discardableResult
    static func presentIfNeeded(from presenter: UIViewController) -> Bool {
        guard eligibleThisLaunch,
              !UserDefaults.standard.bool(forKey: seenKey),
              !BearyAppLockManager.shared.isColdLocked,
              presenter.presentedViewController == nil else { return false }
        let sheet = BearyImportOnboardingSheetViewController(host: presenter)
        guard BearySystemSheet.present(sheet, from: presenter) else { return false }
        eligibleThisLaunch = false
        return true
    }

    /// 主动关引导（导入／联系／先逛逛）记已看过并清待弹标记。
    static func markSeen() {
        UserDefaults.standard.set(true, forKey: seenKey)
        UserDefaults.standard.removeObject(forKey: pendingKey)
        UserDefaults.standard.removeObject(forKey: dismissCountKey)
    }

    /// 下滑误关记一次：第一次凭 pendingKey 下次启动再来一次，
    /// 第二次记已看过永不再弹（D6，与首篇通知卡同口径）。
    static func noteSwipeDismiss() {
        let defaults = UserDefaults.standard
        let count = defaults.integer(forKey: dismissCountKey) + 1
        if count >= 2 {
            markSeen()
        } else {
            defaults.set(count, forKey: dismissCountKey)
        }
    }

    /// 开发者模式重弹：清已看过标记后立即呈现（不看真日记判定）。
    @discardableResult
    static func devReplay(from presenter: UIViewController) -> Bool {
        UserDefaults.standard.removeObject(forKey: seenKey)
        UserDefaults.standard.removeObject(forKey: pendingKey)
        UserDefaults.standard.removeObject(forKey: dismissCountKey)
        eligibleThisLaunch = true
        return presentIfNeeded(from: presenter)
    }

    /// 联系 Beary 团队适配：走现有反馈页，类型切「建议」、正文预填
    /// 「想导入的 App 是：」，用户填个名字就能发。引导 sheet 与识别
    /// 失败处（手动对字段页／认不出提示）共用同一入口。
    static func presentContactFeedback(from presenter: UIViewController) {
        guard presenter.presentedViewController == nil else { return }
        let vc = BearyFeedbackViewController(
            prefillText: NSLocalizedString("onboarding.import.contact_prefill", comment: ""),
            isSuggestion: true)
        // 与设置路同形：全屏＋左缘右滑返回，有内容时拒绝滑走（UI133 N42）。
        bearyAttachFullscreenEdgeDismiss(to: vc) { edgeDismiss in
            edgeDismiss.shouldAllowInteractiveDismiss = { [weak vc] in
                guard let vc = vc else { return true }
                guard vc.guardZipInFlightForExit() else { return false }
                return !vc.hasFeedbackContent
            }
        }
        presenter.present(vc, animated: BearyMotion.animated(true))
    }
}

final class BearyImportOnboardingSheetViewController: UIViewController, BearySystemSheetSizing {

    /// 导入／联系的宿主（chrome 容器）：sheet 先收起，再由宿主开
    /// 文件选择器或反馈页，不在 sheet 上叠 present。
    private weak var host: UIViewController?

    private let contentStack = UIStackView()
    private let subtitleLabel = UILabel()
    private let importButton = BearyButton(style: .primaryPill(.orange))
    private let contactButton = BearyHit44Button(type: .custom)
    private let skipButton = BearyHit44Button(type: .custom)
    private let footnoteLabel = UILabel()

    init(host: UIViewController) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.text = NSLocalizedString("onboarding.import.subtitle", comment: "")
        subtitleLabel.font = BearyDynamicType.secondaryFont()
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = BearyColors.gray
        subtitleLabel.numberOfLines = 0

        importButton.translatesAutoresizingMaskIntoConstraints = false
        importButton.setTitle(NSLocalizedString("onboarding.import.button", comment: ""), for: .normal)
        importButton.addTarget(self, action: #selector(importTapped), for: .touchUpInside)
        importButton.bearyAddPressFeedback()

        // 联系行：前半灰字、后半橙字可点，整行一个按钮（热区 44）。
        contactButton.translatesAutoresizingMaskIntoConstraints = false
        let contactTitle = NSMutableAttributedString(
            string: NSLocalizedString("onboarding.import.contact_prefix", comment: ""),
            attributes: [
                .font: BearyDynamicType.secondaryFont(),
                .foregroundColor: BearyColors.gray,
            ])
        contactTitle.append(NSAttributedString(
            string: NSLocalizedString("onboarding.import.contact_action", comment: ""),
            attributes: [
                .font: BearyDynamicType.secondarySemiboldFont(),
                .foregroundColor: BearyColors.deepOrangeText,
            ]))
        contactButton.setAttributedTitle(contactTitle, for: .normal)
        contactButton.titleLabel?.adjustsFontForContentSizeCategory = true
        contactButton.titleLabel?.numberOfLines = 0
        contactButton.contentHorizontalAlignment = .center
        contactButton.accessibilityLabel = contactTitle.string
        contactButton.addTarget(self, action: #selector(contactTapped), for: .touchUpInside)
        contactButton.bearyAddPressFeedback()
        contactButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        skipButton.translatesAutoresizingMaskIntoConstraints = false
        skipButton.setTitle(NSLocalizedString("onboarding.import.skip", comment: ""), for: .normal)
        skipButton.setTitleColor(BearyColors.ink, for: .normal)
        skipButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        skipButton.titleLabel?.adjustsFontForContentSizeCategory = true
        skipButton.contentHorizontalAlignment = .center
        skipButton.addTarget(self, action: #selector(skipTapped), for: .touchUpInside)
        skipButton.bearyAddPressFeedback()
        skipButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        footnoteLabel.translatesAutoresizingMaskIntoConstraints = false
        footnoteLabel.text = NSLocalizedString("onboarding.import.footnote", comment: "")
        footnoteLabel.font = BearyDynamicType.captionFont()
        footnoteLabel.adjustsFontForContentSizeCategory = true
        footnoteLabel.textColor = BearyColors.gray
        footnoteLabel.textAlignment = .center
        footnoteLabel.numberOfLines = 0

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = BearySpace.sm
        // 去大标题：只留副标题小灰字，标题语义进副标题读屏。
        subtitleLabel.accessibilityLabel = NSLocalizedString("onboarding.import.title", comment: "") + "。" + NSLocalizedString("onboarding.import.subtitle", comment: "")
        subtitleLabel.accessibilityTraits.insert(.header)
        contentStack.addArrangedSubview(subtitleLabel)
        contentStack.setCustomSpacing(BearySpace.lg, after: subtitleLabel)
        contentStack.addArrangedSubview(importButton)
        contentStack.addArrangedSubview(contactButton)
        contentStack.addArrangedSubview(skipButton)
        contentStack.addArrangedSubview(footnoteLabel)
        view.addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(
                equalTo: view.topAnchor, constant: BearySheetChrome.titleTopInset),
            contentStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                constant: -BearySystemSheet.contentBottomPadding),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        // contentStack 顶距 titleTopInset 不在 fitting 里，量高须补上
        // （2026-12-20 全 App 修：此前漏算 30，detent 偏矮、栈内
        // 压缩副标题／脚注）；底边距 contentBottomPadding 照旧。
        BearySystemSheet.applyFittingContentSize(
            for: self,
            contentViews: [contentStack],
            bottomPadding: BearySheetChrome.titleTopInset + BearySystemSheet.contentBottomPadding,
            extraBottomInset: extraBottomInset
        )
    }

    @objc private func importTapped() {
        BearyImportOnboarding.markSeen()
        let host = self.host
        dismiss(animated: BearyMotion.animated(true)) {
            guard let host = host else { return }
            BearyDiaryImportCoordinator.startOnboardingImport(from: host)
        }
    }

    @objc private func contactTapped() {
        BearyImportOnboarding.markSeen()
        let host = self.host
        dismiss(animated: BearyMotion.animated(true)) {
            guard let host = host else { return }
            BearyImportOnboarding.presentContactFeedback(from: host)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 下滑误关：主动点按钮都先 markSeen，只有误关时还没记。
        if isBeingDismissed,
           !UserDefaults.standard.bool(forKey: BearyImportOnboarding.seenKey) {
            BearyImportOnboarding.noteSwipeDismiss()
        }
    }

    @objc private func skipTapped() {
        BearyImportOnboarding.markSeen()
        dismiss(animated: BearyMotion.animated(true))
    }
}
