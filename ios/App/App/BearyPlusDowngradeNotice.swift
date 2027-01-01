import UIKit

// ===== Plus 降档提示（2026-12-20 Li 定，专家48第三批第3条）=====
// 到期确认后首次回到前台弹一次底 sheet：超额置顶回原位、隐私遮罩停用，
// 续费跳付费墙。到期前不弹；只弹一次（按账号＋到期时刻去重，续费后
// 再到期是新到期时刻、可再弹）；点「知道了」／下滑关掉都算已告知。
//
// 到期判定复用现行口径：候选走 BearyPlusGate.hasExpiredPlus（服务端
// plusUntil 已过且功能门未放行——功能门含 RevenueCat 权益与 7 天离线
// 宽限，宽限内不弹）；呈现前现拉 refreshPlusStatus 确认（RevenueCat＋
// /me 并行刷新，nil＝未确认、true＝已续费，都不弹），本地旧快照的
// plusUntil 已过不直接弹，防自动续费后快照没刷新误弹。遮罩切后台时
// 按同一功能门停，本提示回前台确认后即弹，不等冷启动。
//
// 防叠弹：已有 modal／冷启动锁／启动 veil 在前时不叠，短间隔本地
// 复查重试、次数封顶，仍不行等下一次回前台（标记不落，不烧触发）。
// 降档优先于游客备份卡：游客卡呈现前须查 hasPendingNotice，为真时
// 延后到下一次进对应页面。

enum BearyPlusDowngradeNotice {

    private static let shownKeyPrefix = "beary.plusDowngrade.shown.v1."
    private static var activeCheck: Int?
    private static weak var waitingPresenter: UIViewController?
    private static var checkGeneration = 0
    private static var isPresenting = false
    private static var retryWorkItem: DispatchWorkItem?
    private static var retryCount = 0
    private static let maxRetries = 40

    /// 是否有待弹的降档提示（到期候选存在且未告知过）。
    /// 游客备份卡等低优先级提示呈现前查本值：为真时延后，
    /// 等降档提示弹完（或确认已续费、候选消失）再出现。
    /// 开发者模式强制关 Plus（测免费态）期间不弹、不烧已告知标记：
    /// 强制关会让功能门判免费、hasExpiredPlus 误成候选，退出强制关
    /// 后真实到期仍可正常弹（原内存降级预览守卫同口径）。
    static var hasPendingNotice: Bool {
        guard let user = SessionManager.shared.currentUser,
              let userId = user.id, let eventMs = user.plusUntil,
              BearyPlusGate.hasExpiredPlus(user: user),
              !BearyDeveloperMode.isPlusForcedOff else { return false }
        return !hasShown(userId: userId, eventMs: eventMs)
    }

    /// 回前台入口（SceneDelegate.sceneDidBecomeActive，冷启动同走）：
    /// 无候选时零网络零动作；有候选才现拉确认。
    static func checkOnForeground(from presenter: UIViewController) {
        // 新一轮回前台作废上一轮的呈现重试与在途确认结论，
        // 防旧重试赶在新确认前按旧态弹。
        retryWorkItem?.cancel()
        retryCount = 0
        if activeCheck != nil {
            // Keep only the newest foreground request; the active check still owns its timeout.
            waitingPresenter = presenter
            return
        }
        attemptCheck(from: presenter)
    }

    private static func shownKey(userId: Int, eventMs: Int) -> String {
        shownKeyPrefix + "\(userId).\(eventMs)"
    }

    private static func hasShown(userId: Int, eventMs: Int) -> Bool {
        UserDefaults.standard.bool(forKey: shownKey(userId: userId, eventMs: eventMs))
    }

    private static func attemptCheck(from presenter: UIViewController) {
        guard activeCheck == nil, !isPresenting, hasPendingNotice,
              let userId = SessionManager.shared.currentUser?.id else { return }
        checkGeneration &+= 1
        let generation = checkGeneration
        activeCheck = generation
        // 看门狗：确认回包丢失时复位，不堵死之后每次回前台。
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
            _ = finishCheck(generation)
        }
        SessionManager.shared.refreshPlusStatus { effectivePlus, refreshedUser in
            DispatchQueue.main.async {
                guard finishCheck(generation) else { return }
                // 拉取期间切号：旧结论作废，对新账号补查一次。
                guard let refreshedUser else { return }
                if refreshedUser.id != userId {
                    attemptCheck(from: presenter)
                    return
                }
                // nil＝未确认（离线／三字段未知），true＝已续费：都不弹，
                // 下次回前台再试。拉取期间切号同理不弹新账号的旧候选。
                guard effectivePlus == false, hasPendingNotice,
                      let eventMs = SessionManager.shared.currentUser?.plusUntil else { return }
                present(from: presenter, userId: userId, eventMs: eventMs)
            }
        }
    }

    // Exactly one completion or timeout may retire a request. A queued foreground
    // re-check supersedes its result, even when the owner has not changed.
    private static func finishCheck(_ generation: Int) -> Bool {
        guard activeCheck == generation else { return false }
        activeCheck = nil
        guard let next = waitingPresenter else { return true }
        waitingPresenter = nil
        if UIApplication.shared.applicationState == .active { attemptCheck(from: next) }
        return false
    }

    private static func present(from presenter: UIViewController, userId: Int, eventMs: Int) {
        // 延后重试期间可能已续费／切号／告知过：呈现前按最新态复核。
        guard !isPresenting, SessionManager.shared.currentUser?.id == userId,
              SessionManager.shared.currentUser?.plusUntil == eventMs, hasPendingNotice else { return }
        // 防叠弹：冷启动锁／App 锁／已有 modal／启动 veil 在前时
        // 只延后本地复查，不叠弹、不记已展示。
        let veilShowing = (presenter as? BearyChromeViewController)?.launchVeilView != nil
        guard presenter.view.window != nil,
              presenter.presentedViewController == nil,
              !BearyAppLockManager.shared.isColdLocked,
              !BearyAppLockManager.shared.isLocked,
              !veilShowing,
              UIApplication.shared.applicationState == .active else {
            scheduleRetry(from: presenter, userId: userId, eventMs: eventMs)
            return
        }
        let sheet = BearyPlusDowngradeSheetViewController(
            onAppear: {
                // 真正露面才记已展示，未露面就被撤掉不烧这次告知。
                UserDefaults.standard.set(true, forKey: shownKey(userId: userId, eventMs: eventMs))
            },
            onRenew: { [weak presenter] in
                guard let presenter = presenter else { return }
                BearyPlusGate.presentPlusPage(from: presenter)
            },
            onDismiss: { isPresenting = false }
        )
        isPresenting = true
        guard BearySystemSheet.present(sheet, from: presenter) else {
            isPresenting = false
            scheduleRetry(from: presenter, userId: userId, eventMs: eventMs)
            return
        }
        retryWorkItem?.cancel()
        retryCount = 0
    }

    /// 呈现重试（等锁／veil／modal 退场）：本地复查不拉网络，
    /// 只在前台跑，窗口约两分钟，解锁慢也不漏本次告知。
    private static func scheduleRetry(from presenter: UIViewController, userId: Int, eventMs: Int) {
        guard retryCount < maxRetries else { return }
        retryWorkItem?.cancel()
        let request = checkGeneration
        let workItem = DispatchWorkItem { [weak presenter] in
            guard let presenter, request == checkGeneration, activeCheck == nil,
                  UIApplication.shared.applicationState == .active else { return }
            retryCount += 1
            present(from: presenter, userId: userId, eventMs: eventMs)
        }
        retryWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: workItem)
    }
}

/// 降档提示底 sheet（2026-12-20 预览定版）：后果小标题＋正文，
/// 橙色主钮「续费 Plus」在上、「知道了」在下；自动高、无 ×、
/// 无底部取消，圆角走 BearySystemSheet 系统同心（上 37 下同心），
/// 结构与公告 sheet 同款（滚动正文＋底部固定按钮组）。
final class BearyPlusDowngradeSheetViewController: UIViewController, BearySystemSheetSizing {

    private let onAppear: () -> Void
    private let onRenew: () -> Void
    private let onDismiss: () -> Void

    private let scrollView = UIScrollView()
    private let scrollContentView = UIView()
    private let titleLabel = UILabel()
    private let bodyLabel = UILabel()
    private let buttonStack = UIStackView()

    init(onAppear: @escaping () -> Void, onRenew: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.onAppear = onAppear
        self.onRenew = onRenew
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollContentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(scrollContentView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = NSLocalizedString("plus.downgrade.title", comment: "")
        // 后果类小标题档（去大标题定版的例外口径，与公告标题同档）。
        BearySheetChrome.configureConsequenceTitle(titleLabel)
        titleLabel.numberOfLines = 0
        scrollContentView.addSubview(titleLabel)

        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        bodyLabel.text = NSLocalizedString("plus.downgrade.body", comment: "")
        bodyLabel.font = BearyDynamicType.secondaryFont()
        bodyLabel.adjustsFontForContentSizeCategory = true
        bodyLabel.textColor = BearyColors.gray
        bodyLabel.numberOfLines = 0
        scrollContentView.addSubview(bodyLabel)

        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.axis = .vertical
        buttonStack.spacing = BearySpace.sm
        let renewButton = BearyButton(style: .primaryPill(.orange))
        renewButton.translatesAutoresizingMaskIntoConstraints = false
        renewButton.setTitle(NSLocalizedString("plus.downgrade.renew", comment: ""), for: .normal)
        renewButton.addTarget(self, action: #selector(renewTapped), for: .touchUpInside)
        renewButton.bearyAddPressFeedback()
        buttonStack.addArrangedSubview(renewButton)
        let gotItButton = BearyButton(style: .secondaryOutline(.regular))
        gotItButton.translatesAutoresizingMaskIntoConstraints = false
        gotItButton.setTitle(NSLocalizedString("common.got_it", comment: ""), for: .normal)
        gotItButton.addTarget(self, action: #selector(gotItTapped), for: .touchUpInside)
        gotItButton.bearyAddPressFeedback()
        buttonStack.addArrangedSubview(gotItButton)
        renewButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySettingsActionSizing.single).isActive = true
        let equalHeight = gotItButton.heightAnchor.constraint(equalTo: renewButton.heightAnchor)
        equalHeight.priority = UILayoutPriority(rawValue: 990)
        equalHeight.isActive = true
        let actionScroll = BearySettingsActionSizing.scrollableActions(buttonStack, in: view)
        BearySettingsActionSizing.preferVisibleHeader(scrollView)

        let scrollBottom = scrollView.bottomAnchor.constraint(equalTo: actionScroll.topAnchor)
        scrollBottom.priority = UILayoutPriority(rawValue: 999)
        SheetScrollPin.pin(scrollView: scrollView, contentView: scrollContentView, in: view, bottom: scrollBottom)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: scrollContentView.topAnchor, constant: BearySheetChrome.titleTopInset),
            titleLabel.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),

            bodyLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            bodyLabel.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
            bodyLabel.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),
            bodyLabel.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor, constant: -16),

            actionScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            actionScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            actionScroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySystemSheet.contentBottomPadding),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        onAppear()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 下滑／点外关掉与点钮同口径：告知已完成，释放呈现标记。
        // 续费的付费墙在退场完成后才 present，不与本 sheet 叠。
        onDismiss()
    }

    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        BearySystemSheet.applyFittingContentSize(
            for: self,
            segments: [BearySystemSheet.FittingSegment(scrollContentView),
                       BearySystemSheet.FittingSegment(buttonStack, widthInset: 32)],
            bottomPadding: BearySystemSheet.contentBottomPadding,
            extraBottomInset: extraBottomInset
        )
    }

    @objc private func renewTapped() {
        // 退场完成后再跳付费墙，不与本 sheet 叠、不撞退场中呈现。
        dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            self?.onRenew()
        }
    }

    @objc private func gotItTapped() {
        dismiss(animated: BearyMotion.animated(true))
    }
}
