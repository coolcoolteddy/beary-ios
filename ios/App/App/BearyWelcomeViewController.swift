import UIKit
import AuthenticationServices
import CryptoKit

/// 欢迎页改版（2026-12-11 Li 定，预览 v21 定版）：
/// 背景是叠信塔——五摞横放信封（9/10/11/10/9 层浅拱形）铺满中部，
/// 梯形透视＋层间柔和阴影、白与浅灰交替；入场一封封落下堆叠
/// （stagger 约 0.1 秒/层、约 1.5 秒落稳带轻微回弹），落稳后整摞
/// ±1 度错相位轻轻摇晃（周期约 2.6 秒，越靠塔顶幅度越大）。
/// 只走 transform/opacity（CALayer 动画），减弱动效时静态呈现。
/// 线条不突出、前后不矛盾：flap 线与侧缝全部裁在信封轮廓内，
/// z 序中间摞最前、两侧逐级退后，阴影方向一致，摇晃不穿帮。
///
/// 顶部只留一个完整 Logo（大写 Beary 官方图）；品牌语
/// 「把日子留在这里。」纯文字衬线加粗压正中央（柔和光晕垫底，
/// 不用信封载体）。下方固定登录卡贴底（圆角 20＋阴影；现行代码
/// 无拖拽抽屉，2026-12-11 改版已拆，本次不恢复）：邮箱
/// 「使用邮箱继续」大按钮在上，Apple（官方小尺寸钮）／Google／
/// Passkey 三个小胶囊一排在下等高对齐，再下「不登录也能写」
/// 小字链接＋法律行。Passkey 走现有后端（RP teddyhn.com，
/// 可发现凭证免输邮箱）；深色模式信封面色与线条随 token 调。
///
/// 容器契约与旧 BearyLoginViewController 相同：onLoggedIn／onCancelled
/// 两个回调＋loggedInIsNew 标志，本页不自己 dismiss。
/// 邮箱登录走 BearyEmailLoginViewController（单独一页，本页 present）；
/// Apple／Google／Passkey 登录都在本页直做。手机号登录不做（Li 定）。
/// 「不登录也能写」走 onCancelled（容器 BearyLoginFinish.cancel 即 dismiss，
/// 回到本地免登游客态）。
final class BearyWelcomeViewController: UIViewController {

    // MARK: - 容器契约

    var onLoggedIn: ((String?) -> Void)?
    var onCancelled: (() -> Void)?
    var loggedInIsNew = false

    /// 左边缘右滑返回控制器强持有（transitioningDelegate 弱引用，present 期间
    /// 必须活着；由 BearyLoginSheet.make() 接线，见该文件）。
    var edgeDismissController: BearyEdgeDismissController?

    /// 邮箱登录页的 EdgeDismiss 强持有（见 emailButtonTapped；邮箱页由本页
    /// 直 present，只此一处。transitioningDelegate 弱引用，present 期间
    /// 必须活着）。
    private var emailLoginEdgeDismiss: BearyEdgeDismissController?

    // MARK: - 视图

    /// 登录模块（固定白卡，放在雨上面，不可拖拽、不可收起）。
    private let loginCard = UIView()
    private let loginStack = UIStackView()
    private let emailButton = BearyButton(style: .heroInk)
    /// Apple 登录钮（官方 ASAuthorizationAppleIDButton，见 installAppleButton）：
    /// 样式随深浅模式重建（浅色白框／深色白），故用 var。
    private var appleButton: ASAuthorizationAppleIDButton!
    private let googleButton = BearyButton(style: .heroSurface)
    /// 不登录也能写（小字链接，走 onCancelled 回游客态）。
    private let guestButton = BearyHit44Button()
    /// 单桶备份提醒（2026-12-15 Li 定）：登录只同步会员和设置、
    /// 日记不在服务器上，页脚常驻灰字多行，放在游客链接与法律行之间。
    private let backupReminderLabel = UILabel()
    private let legalLabel = BearyLegalTextView()
    /// 取消钮（仅已有登录会话时显示，见 buildCancelButton）。
    private let cancelButton = BearyButton.closeButton()

    /// 叠信塔背景（铺满全屏当底，登录卡浮在它上面）。
    private let stackView = BearyEnvelopeStackView()
    /// 顶部完整 Logo（全页只此一个 Logo，不重复）。
    private let logoImageView = UIImageView()
    /// 品牌语（纯文字正中央，衬线加粗，光晕由 stackView 同层绘制垫底）。
    private let sloganLabel = UILabel()
    /// 次要登录行：Apple／Google／Passkey 三个小胶囊一排。
    private let secondaryRow = UIStackView()
    private let passkeyButton = BearyButton(style: .heroSurface)

    // MARK: - 模块列宽

    /// C7（完整复查）：821 断点——仅 iPad 且宽 ≥821 时登录模块 432 居中（登录表单列，2026-12-17 Li 定）；432 上限只在宽屏激活。
    private var loginWidthCap: NSLayoutConstraint?
    private var welcomeColumnIsWide = false

    // MARK: - Passkey 登录状态

    private var isPasskeySigningIn = false
    private var passkeyLoginTask: URLSessionDataTask?

    // MARK: - Apple 登录状态（旧 BearyLoginViewController 原样搬来）

    private var isAppleSigningIn = false
    private var appleNonce: String?
    private var appleLoginTask: URLSessionDataTask?
    private var legalTextEdgeDismiss: BearyEdgeDismissController?

    // MARK: - Google 登录状态（#2061：接线自旧登录页移植，按钮已在本页）

    private var isGoogleSigningIn = false
    private var googleLoginTask: URLSessionDataTask?

    // MARK: - B14 四路登录统一守卫

    /// 任一路（邮箱页已打开／Apple／Google／Passkey）在途时，
    /// 其余入口与游客／取消一律禁用，登录结论只认第一个到达者，
    /// 防两路并行或取消后成功回调给出互相矛盾的结论。
    private var isEmailLoginPresented = false
    /// 邮箱页已成功、正在收页交结论：viewDidAppear 的复位不许抢跑。
    private var isEmailLoginConcluding = false
    private var didConclude = false
    private var isAnyLoginInFlight: Bool {
        isEmailLoginPresented || isAppleSigningIn || isGoogleSigningIn || isPasskeySigningIn
    }

    private func refreshLoginControls() {
        let enabled = !isAnyLoginInFlight && !didConclude
        emailButton.isEnabled = enabled
        googleButton.isEnabled = enabled
        passkeyButton.isEnabled = enabled
        guestButton.isEnabled = enabled
        cancelButton.isEnabled = enabled
        appleButton?.isEnabled = enabled
        legalLabel.isUserInteractionEnabled = enabled
        // 左边缘右滑同属取消：在途／已结论时不许滑走。
        edgeDismissController?.shouldAllowInteractiveDismiss = { [weak self] in
            guard let self = self else { return true }
            return !self.isAnyLoginInFlight && !self.didConclude
        }
    }

    private func concludeLoggedIn(_ text: String?) {
        guard !didConclude else { return }
        didConclude = true
        refreshLoginControls()
        onLoggedIn?(text)
    }

    private func concludeCancelled() {
        guard !didConclude, !isAnyLoginInFlight else { return }
        didConclude = true
        refreshLoginControls()
        onCancelled?()
    }

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        // 截图测试定位用（生产无感，VoiceOver 不读 identifier）。
        view.accessibilityIdentifier = "screenshot.login"
        view.backgroundColor = BearyColors.bg
        buildStackBackground()
        buildHeader()
        buildLoginCard()
        buildCancelButton()
        NotificationCenter.default.addObserver(self, selector: #selector(stackAppStateChanged), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(stackAppStateChanged), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(stackAppStateChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        stackView.startAnimationIfNeeded()
        // 邮箱页左边缘右滑关闭不走 onCancelled 回调：回到本页时
        // 复位在途标志，否则登录钮被永久禁用（成功收页除外）。
        if isEmailLoginPresented, !isEmailLoginConcluding, presentedViewController == nil {
            isEmailLoginPresented = false
            refreshLoginControls()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stackView.stopAnimation()
    }

    /// 前后台／减弱动效切换：退后台停摇晃，回前台续；减弱动效翻转重布静态态。
    @objc private func stackAppStateChanged(_ notification: Notification) {
        switch notification.name {
        case UIApplication.didBecomeActiveNotification:
            stackView.startAnimationIfNeeded()
        case UIApplication.willResignActiveNotification:
            stackView.stopAnimation()
        case UIAccessibility.reduceMotionStatusDidChangeNotification:
            stackView.refreshForReduceMotionChange()
        default:
            break
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // C7：821 断点——仅 iPad 且宽 ≥821 时登录模块 432 居中，状态不变不开关，避免布局循环（反馈页同款）。
        let wide = BearyDesktop.isWide(view.bounds.width)
        if wide != welcomeColumnIsWide {
            welcomeColumnIsWide = wide
            loginWidthCap?.isActive = wide
        }
        // 登录钮圆角 single 12 由 BearyButton large 档（heroInk／heroSurface）
        // 在工厂内设好（审查批3条58），不再逐帧刷；Apple 钮的圆角走它自己的
        // cornerRadius 属性（installAppleButton 里设）。
    }

    // MARK: - 叠信塔底

    /// 叠信塔铺满全屏当底（登录卡浮在它上面；取消钮在其上）。
    private func buildStackBackground() {
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.isUserInteractionEnabled = false
        stackView.isAccessibilityElement = false
        view.addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: view.topAnchor),
            stackView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stackView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    // MARK: - 顶部 Logo 与品牌语

    /// 顶部完整 Logo（官方横版图，不排字冒充，全页只此一个）＋
    /// 品牌语纯文字压屏幕正中央（衬线加粗；光晕在 stackView 里垫底，
    /// 随入场尾声淡入，见 BearyEnvelopeStackView）。
    private func buildHeader() {
        logoImageView.translatesAutoresizingMaskIntoConstraints = false
        logoImageView.image = UIImage(named: BearyAssets.logoHorizontal)
        logoImageView.contentMode = .scaleAspectFit
        logoImageView.accessibilityLabel = "beary"
        view.addSubview(logoImageView)

        sloganLabel.translatesAutoresizingMaskIntoConstraints = false
        sloganLabel.text = NSLocalizedString("login.welcome.login_title", comment: "")
        sloganLabel.font = BearyDynamicType.serifDesign(for: BearyDynamicType.welcomeDisplayFont())
        sloganLabel.adjustsFontForContentSizeCategory = true
        sloganLabel.textColor = BearyColors.ink
        sloganLabel.textAlignment = .center
        sloganLabel.numberOfLines = 0
        view.addSubview(sloganLabel)
        stackView.sloganLabel = sloganLabel

        // polish-p3-8：品牌语居中只作默认位（defaultHigh），上下避让为
        // required——小屏／大字号下在 logo 与登录卡之间让位，不重叠；
        // 正常尺寸居中位不变。底避让在 buildLoginCard 里补（卡入树后）。
        let sloganCenterY = sloganLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -BearySpace.xxxl)
        sloganCenterY.priority = .defaultHigh
        NSLayoutConstraint.activate([
            logoImageView.widthAnchor.constraint(equalToConstant: 92),
            logoImageView.heightAnchor.constraint(equalToConstant: 33),
            logoImageView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: BearySpace.xxl),
            logoImageView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            sloganLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            sloganCenterY,
            sloganLabel.topAnchor.constraint(greaterThanOrEqualTo: logoImageView.bottomAnchor, constant: BearySpace.md),
            sloganLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.xxl),
            sloganLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.xxl),
        ])
    }

    // MARK: - 登录模块

    /// 固定登录模块（白卡，圆角 20＋阴影，贴在屏幕下方、叠信塔上面；不可拖拽、不可收起）。
    // audit batch3 H: secondary login button single path (unchanged values)
    private func configureSecondaryLogin(_ button: BearyHit44Button, iconName: String, tintIcon: Bool, labelKey: String, titleKey: String, action: Selector) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.backgroundColor = BearyColors.surface2
        button.bearyAddPressFeedback()
        button.accessibilityLabel = NSLocalizedString(labelKey, comment: "")
        let content = UIStackView()
        content.translatesAutoresizingMaskIntoConstraints = false
        content.axis = .horizontal
        content.alignment = .center
        content.spacing = BearySpace.xs
        content.isUserInteractionEnabled = false
        let icon = UIImageView(image: UIImage(named: iconName))
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.contentMode = .scaleAspectFit
        if tintIcon { icon.tintColor = BearyColors.ink }
        icon.isUserInteractionEnabled = false
        content.addArrangedSubview(icon)
        let title = UILabel()
        title.text = NSLocalizedString(titleKey, comment: "")
        title.font = BearyDynamicType.buttonFont()
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        title.textAlignment = .center
        title.textColor = BearyColors.ink
        // 钮文案已可多行换行，不再缩字号。
        content.addArrangedSubview(title)
        button.addSubview(content)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20),
            content.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: button.leadingAnchor, constant: BearySpace.xs),
            content.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor, constant: -BearySpace.xs),
            content.topAnchor.constraint(greaterThanOrEqualTo: button.topAnchor, constant: BearySpace.sm),
            content.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor, constant: -BearySpace.sm),
        ])
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    private func buildLoginCard() {
        loginCard.translatesAutoresizingMaskIntoConstraints = false
        loginCard.backgroundColor = BearyColors.bg
        loginCard.layer.cornerRadius = max(BearyScreenCornerRadius.current - BearySpace.xxl, BearyCorners.groupedCard) // 跟屏幕角同心（规范 §14：登录卡跟屏幕角，卡内缩 24）
        BearyShadow.applyCard(to: loginCard.layer)
        view.addSubview(loginCard)

        loginStack.translatesAutoresizingMaskIntoConstraints = false
        loginStack.axis = .vertical
        loginStack.alignment = .fill
        loginStack.spacing = BearySpace.md
        loginCard.addSubview(loginStack)

        // 邮箱登录黑钮：浅色黑底白字、深色白底墨字（ink／bg 互为反色）。
        emailButton.translatesAutoresizingMaskIntoConstraints = false
        emailButton.bearyAddPressFeedback()
        emailButton.accessibilityLabel = NSLocalizedString("login.welcome.email_button", comment: "")
        let emailContent = UIStackView()
        emailContent.translatesAutoresizingMaskIntoConstraints = false
        emailContent.axis = .horizontal
        emailContent.alignment = .center
        emailContent.spacing = BearySpace.sm
        emailContent.isUserInteractionEnabled = false
        let emailTitle = UILabel()
        emailTitle.text = NSLocalizedString("login.welcome.email_button", comment: "")
        emailTitle.font = BearyDynamicType.buttonFont()
        // 审查批2-34：钮文字跟 Dynamic Type（钮高改最小高，大字号下自适应长高）。
        emailTitle.adjustsFontForContentSizeCategory = true
        emailTitle.numberOfLines = 0
        emailTitle.textAlignment = .center
        emailTitle.textColor = BearyColors.bg
        emailContent.addArrangedSubview(emailTitle)
        emailButton.addSubview(emailContent)
        NSLayoutConstraint.activate([
            emailContent.centerXAnchor.constraint(equalTo: emailButton.centerXAnchor),
            emailContent.centerYAnchor.constraint(equalTo: emailButton.centerYAnchor),
            emailContent.topAnchor.constraint(greaterThanOrEqualTo: emailButton.topAnchor, constant: BearySpace.md),
            emailContent.bottomAnchor.constraint(lessThanOrEqualTo: emailButton.bottomAnchor, constant: -BearySpace.md),
        ])
        emailButton.addTarget(self, action: #selector(emailButtonTapped), for: .touchUpInside)
        loginStack.addArrangedSubview(emailButton)

        // 次要登录行：Apple／Google／Passkey 三个小胶囊一排等高（52，≥44 热区）。
        secondaryRow.translatesAutoresizingMaskIntoConstraints = false
        secondaryRow.axis = .horizontal
        secondaryRow.alignment = .fill
        secondaryRow.distribution = .fillEqually
        secondaryRow.spacing = BearySpace.sm
        loginStack.addArrangedSubview(secondaryRow)
        secondaryRow.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButtonStyle.heroSurface.height).isActive = true

        // Apple 官方小尺寸钮（守品牌规范；浅色白框、深色白，见 installAppleButton）。
        installAppleButton()

        // Google：官方品牌资产（Google「G」标志，官方 SVG 转 PNG，
        // 见 icon_google.imageset；不是手绘），小胶囊＋短名。
        configureSecondaryLogin(googleButton, iconName: "icon_google", tintIcon: false, labelKey: "login.welcome.google_button", titleKey: "login.welcome.google_short", action: #selector(googleButtonTapped))
        secondaryRow.addArrangedSubview(googleButton)
        configureSecondaryLogin(passkeyButton, iconName: "icon_key", tintIcon: true, labelKey: "login.welcome.passkey", titleKey: "login.welcome.passkey_short", action: #selector(passkeyButtonTapped))
        secondaryRow.addArrangedSubview(passkeyButton)

        // 不登录也能写（小字链接，走 onCancelled 回游客态）。
        guestButton.translatesAutoresizingMaskIntoConstraints = false
        guestButton.backgroundColor = .clear
        guestButton.bearyAddPressFeedback()
        guestButton.setTitle(NSLocalizedString("login.welcome.guest", comment: "") + " ›", for: .normal)
        guestButton.setTitleColor(BearyColors.gray, for: .normal)
        guestButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        guestButton.titleLabel?.adjustsFontForContentSizeCategory = true
        guestButton.titleLabel?.numberOfLines = 0
        guestButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        guestButton.addTarget(self, action: #selector(guestButtonTapped), for: .touchUpInside)
        loginStack.addArrangedSubview(guestButton)

        // 单桶备份提醒：常驻灰字多行（与法律行同字号档），居中排，
        // 登录前就说清日记不在服务器上、备份去哪开。邮箱子页不重复放
        // （进邮箱页前已在本页看到，子页再放一遍只会挤输入区）。
        backupReminderLabel.translatesAutoresizingMaskIntoConstraints = false
        backupReminderLabel.text = NSLocalizedString("login.welcome.backup_reminder", comment: "")
        backupReminderLabel.font = BearyDynamicType.welcomeLegalFont()
        backupReminderLabel.adjustsFontForContentSizeCategory = true
        backupReminderLabel.textColor = BearyColors.gray
        backupReminderLabel.textAlignment = .center
        backupReminderLabel.numberOfLines = 0
        loginStack.addArrangedSubview(backupReminderLabel)

        configureLegalLine()
        loginStack.addArrangedSubview(legalLabel)

        // 按钮到游客链接 20、链接到提醒 12、提醒到法律行 8（纵向节奏拉开）。
        loginStack.setCustomSpacing(BearySpace.xxl, after: secondaryRow)
        loginStack.setCustomSpacing(BearySpace.md, after: guestButton)
        loginStack.setCustomSpacing(BearySpace.sm, after: backupReminderLabel)

        // C7：iPad 432 居中（432 上限只在宽屏激活，见 viewDidLayoutSubviews）。
        // 列宽用 999 等式销钉（不用 required：宽屏上 required 等式会与 required 的 432 上限打架；
        // 999 在 iPhone 上仍稳胜内容固有宽，宽屏时上限优先、列宽 432 居中不变）。
        let cardLeading = loginCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.xxl)
        cardLeading.priority = UILayoutPriority(999)
        let cardTrailing = loginCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.xxl)
        cardTrailing.priority = UILayoutPriority(999)
        loginWidthCap = loginCard.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.loginColumnWidth)
        loginWidthCap?.isActive = false
        NSLayoutConstraint.activate([
            cardLeading,
            cardTrailing,
            loginCard.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loginCard.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.xxxl),
            loginStack.topAnchor.constraint(equalTo: loginCard.topAnchor, constant: BearySpace.xxl),
            loginStack.leadingAnchor.constraint(equalTo: loginCard.leadingAnchor, constant: BearySpace.xxl),
            loginStack.trailingAnchor.constraint(equalTo: loginCard.trailingAnchor, constant: -BearySpace.xxl),
            loginStack.bottomAnchor.constraint(equalTo: loginCard.bottomAnchor, constant: -BearySpace.xxl),
            // polish-p3-8：品牌语底避让登录卡（见 buildHeader）。
            sloganLabel.bottomAnchor.constraint(lessThanOrEqualTo: loginCard.topAnchor, constant: -BearySpace.md),
        ])
    }

    @objc private func guestButtonTapped() {
        concludeCancelled()
    }

    /// Apple 登录钮（2026-12-11 Li 定小胶囊一排）：官方
    /// ASAuthorizationAppleIDButton 小尺寸样式，自带 logo＋文字
    /// （按系统语言本地化），守品牌规范不自绘。样式随深浅模式走
    /// ——浅色白框（模块是白卡，黑钮会与邮箱黑钮连成两块黑）、
    /// 深色白；style 只在初始化时定，深浅切换时重建本钮
    /// （traitCollectionDidChange）。与 Google／Passkey 同高 52、
    /// 三等分宽；圆角 single 12（走钮自己的 cornerRadius 属性）。
    private func installAppleButton() {
        if let old = appleButton {
            old.removeFromSuperview()
        }
        let style: ASAuthorizationAppleIDButton.Style =
            traitCollection.userInterfaceStyle == .dark ? .white : .whiteOutline
        let button = ASAuthorizationAppleIDButton(authorizationButtonType: .signIn, authorizationButtonStyle: style)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.cornerRadius = BearyCorners.single
        // 官方钮自带一条 required 宽约束（2019 beta 遗留），先停掉
        // 再进三等分行，否则与 fillEqually 打架；现行 iOS 上该约束
        // 一般已不存在，本循环只是防守。
        for constraint in button.constraints where constraint.firstAttribute == .width {
            constraint.isActive = false
        }
        button.addTarget(self, action: #selector(appleLoginTapped), for: .touchUpInside)
        button.isEnabled = !isAnyLoginInFlight && !didConclude
        secondaryRow.insertArrangedSubview(button, at: 0)
        appleButton = button
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 深浅切换时重建 Apple 钮（style 只在初始化时定）；未建钮时不做。
        guard isViewLoaded, appleButton != nil,
              traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        installAppleButton()
        stackView.refreshColors()
    }

    // MARK: - 取消钮

    /// 取消钮（2026-11-28：已有登录会话时进登录页（过期重登）无处可退——欢迎页
    /// 没有关闭入口，唯一出口是游客链接（点了即游客态）。仅已有登录会话时
    /// 显示，未登录直登不加（游客链接即那里的出口）。
    /// 样式走关闭玻璃圆（40 圆钮＋icon_close，2026-12-11 Li 定整页叉在右上，
    /// 热区由父类扩到 44）；点按走容器 onCancelled（只关登录页，调用点已接好）。
    /// 挂在容器 view 上（不在模块里）：钮在右上角，不随模块动。
    private func buildCancelButton() {
        guard SessionManager.shared.currentUser != nil else { return }
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.bearyAddPressFeedback()
        cancelButton.addTarget(self, action: #selector(cancelButtonTapped), for: .touchUpInside)
        view.addSubview(cancelButton)
        NSLayoutConstraint.activate([
            cancelButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            cancelButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: BearySpace.sm),
            cancelButton.widthAnchor.constraint(equalToConstant: BearyButtonStyle.iconCircleClose.height),
            cancelButton.heightAnchor.constraint(equalToConstant: BearyButtonStyle.iconCircleClose.height),
        ])
    }

    @objc private func cancelButtonTapped() {
        concludeCancelled()
    }

    // MARK: - 登录入口

    @objc private func emailButtonTapped() {
        guard !isAnyLoginInFlight, !didConclude else { return }
        isEmailLoginPresented = true
        isEmailLoginConcluding = false
        refreshLoginControls()
        let vc = BearyEmailLoginViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全站返回手势补齐：邮箱登录页此前只有右上 × 关闭钮、没有左边缘右滑；
        // 改走 EdgeDismiss（slide 右滑入 + 跟手 dismiss；关闭即 onCancelled
        // 原路 dismiss，无副作用）。开拖即收键盘（键盘在独立窗口里不会跟
        // 视图走，原生返回手势同款是键盘随页收起）。
        let emailLoginEdgeDismiss = BearyEdgeDismissController()
        emailLoginEdgeDismiss.shouldAllowInteractiveDismiss = { [weak vc] in
            // 验码／密码登录在途时不许滑走，防取消后成功回调串结论。
            guard !(vc?.isLoginInFlight ?? false) else { return false }
            vc?.view.endEditing(true)
            return true
        }
        emailLoginEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = emailLoginEdgeDismiss
        self.emailLoginEdgeDismiss = emailLoginEdgeDismiss
        vc.onLoggedIn = { [weak self] text in
            guard let strongSelf = self else { return }
            strongSelf.isEmailLoginConcluding = true
            strongSelf.loggedInIsNew = vc.loggedInIsNew
            // 邮箱页是欢迎页 present 出来的：容器对欢迎页直接 dismiss 只会
            // 关掉邮箱页这一层——UIKit 的 dismiss 关的是被自己 present 的那
            // 层，欢迎页本身收不掉，demo 登录后就停在登录页。登录成功先让
            // 邮箱页自己收掉（无动画），收掉后再把 onLoggedIn 交给容器，
            // 容器关欢迎页时上面已无遮盖，整条链路一次收干净。
            vc.dismiss(animated: false) {
                strongSelf.isEmailLoginPresented = false
                strongSelf.concludeLoggedIn(text)
            }
        }
        vc.onCancelled = { [weak self, weak vc] in
            vc?.dismiss(animated: BearyMotion.animated(true)) {
                self?.isEmailLoginPresented = false
                self?.refreshLoginControls()
            }
        }
        present(vc, animated: BearyMotion.animated(true))
    }

    /// Passkey 登录：先取 login-options（不传邮箱，走可发现凭证，
    /// 系统弹账号选择器），再弹系统验证框；成功与 Apple／Google
    /// 同一套会话处理。用户取消静默，其他失败走 toast。
    @objc private func passkeyButtonTapped() {
        guard !isAnyLoginInFlight, !didConclude else { return }
        isPasskeySigningIn = true
        refreshLoginControls()
        passkeyLoginTask = BearyAPI.shared.passkeyLoginOptions(email: nil) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                switch result {
                case .success(let resp):
                    guard let options = resp.options,
                          let challenge = options.challenge.flatMap({ Data(base64URLEncoded: $0) }) else {
                        strongSelf.finishPasskey(error: NSLocalizedString("login.welcome.passkey_failed", comment: ""))
                        return
                    }
                    strongSelf.presentPasskeyAssertion(challenge: challenge, allowCredentials: options.allowCredentials ?? [])
                case .failure(.cancelled):
                    strongSelf.finishPasskey(error: nil)
                case .failure(.server(let message, _)):
                    strongSelf.finishPasskey(error: message)
                case .failure(.network):
                    strongSelf.finishPasskey(error: NSLocalizedString("login.welcome.network_error", comment: ""))
                case .failure:
                    strongSelf.finishPasskey(error: NSLocalizedString("login.welcome.passkey_failed", comment: ""))
                }
            }
        }
    }

    private func presentPasskeyAssertion(challenge: Data, allowCredentials: [PasskeyCredentialDescriptor]) {
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: "teddyhn.com")
        let request = provider.createCredentialAssertionRequest(challenge: challenge)
        let descriptors = allowCredentials.compactMap { item -> ASAuthorizationPlatformPublicKeyCredentialDescriptor? in
            guard let id = item.id, let data = Data(base64URLEncoded: id) else { return nil }
            return ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: data)
        }
        if !descriptors.isEmpty {
            request.allowedCredentials = descriptors
        }
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        controller.performRequests()
    }

    private func finishPasskey(error: String?) {
        isPasskeySigningIn = false
        refreshLoginControls()
        if let error {
            BearyHaptics.rejectionWarning()
            BearyToast.show(in: view, message: error)
        }
    }

    @objc private func googleButtonTapped() {
        guard !isAnyLoginInFlight, !didConclude else { return }
        guard BearyGoogleSignIn.isConfigured else {
            BearyToast.show(in: view, message: NSLocalizedString("login.welcome.google_coming_soon", comment: ""))
            return
        }
        isGoogleSigningIn = true
        refreshLoginControls()
        BearyGoogleSignIn.signIn(from: self) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                switch result {
                case .success(let token):
                    strongSelf.googleLogin(idToken: token.idToken, fullName: token.fullName)
                case .failure(.cancelled):
                    strongSelf.isGoogleSigningIn = false
                    strongSelf.refreshLoginControls()
                case .failure(.notConfigured):
                    strongSelf.isGoogleSigningIn = false
                    strongSelf.refreshLoginControls()
                    BearyToast.show(in: strongSelf.view, message: NSLocalizedString("login.welcome.google_coming_soon", comment: ""))
                case .failure(.failed):
                    strongSelf.isGoogleSigningIn = false
                    strongSelf.refreshLoginControls()
                    strongSelf.showGoogleError(NSLocalizedString("login.welcome.google_failed", comment: ""))
                }
            }
        }
    }

    /// Google 登录服务端请求：与 Apple 登录同一套会话／响应处理；成功走 onLoggedIn?(nil)＋loginChime。
    /// 失败走 toast（本页无输入框，无字段级错误可标）。
    private func googleLogin(idToken: String, fullName: String?) {
        googleLoginTask = BearyAPI.shared.loginWithGoogle(
            idToken: idToken,
            fullName: fullName,
            dev: deviceSignals()
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.googleLoginTask = nil
                strongSelf.isGoogleSigningIn = false
                strongSelf.refreshLoginControls()
                switch result {
                case .success(let resp):
                    if resp.ok == true {
                        strongSelf.loggedInIsNew = resp.isNew ?? false
                        BearySoundPlayer.play(.loginChime)
                        strongSelf.concludeLoggedIn(nil)
                    } else {
                        strongSelf.showGoogleError(resp.message ?? resp.error ?? NSLocalizedString("login.welcome.google_failed", comment: ""))
                    }
                case .failure(.cancelled):
                    break
                case .failure(.server(let message, _)):
                    strongSelf.showGoogleError(message)
                case .failure(.network):
                    strongSelf.showGoogleError(NSLocalizedString("login.welcome.network_error", comment: ""))
                case .failure:
                    strongSelf.showGoogleError(NSLocalizedString("login.welcome.google_failed", comment: ""))
                }
            }
        }
    }

    private func showGoogleError(_ message: String) {
        BearyHaptics.rejectionWarning()
        BearyToast.show(in: view, message: message)
    }

    // MARK: - 法律行（旧 BearyLoginViewController 原样搬来，文案顺序按本页定版）

    /// 文案「登录或注册前，请阅读《隐私政策》和《用户协议》」，两个协议名是
    /// 真链接（App 内原生法律页打开），其余文字点按无动作。
    private func configureLegalLine() {
        legalLabel.translatesAutoresizingMaskIntoConstraints = false
        legalLabel.isEditable = false
        legalLabel.isScrollEnabled = false
        legalLabel.isSelectable = false
        legalLabel.backgroundColor = UIColor.clear
        legalLabel.textContainerInset = UIEdgeInsets.zero
        legalLabel.textContainer.lineFragmentPadding = 0
        legalLabel.textAlignment = .center
        legalLabel.font = BearyDynamicType.welcomeLegalFont()
        legalLabel.adjustsFontForContentSizeCategory = true
        legalLabel.textColor = BearyColors.gray
        // 协议链接灰色无下划线（token :142；预览 v3 法律行纯文本无下划线）。
        legalLabel.linkTextAttributes = [
            .foregroundColor: BearyColors.gray,
        ]
        let fullText = NSLocalizedString("login.welcome.legal", comment: "")
        let attributed = NSMutableAttributedString(string: fullText, attributes: [
            .font: BearyDynamicType.welcomeLegalFont(),
            .foregroundColor: BearyColors.gray,
        ])
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributed.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: attributed.length))
        let termsWord = NSLocalizedString("login.welcome.legal_terms_word", comment: "")
        let termsRange = (fullText as NSString).range(of: termsWord)
        if termsRange.location != NSNotFound, let termsURL = URL(string: "https://teddyhn.com/terms") {
            attributed.addAttribute(.link, value: termsURL, range: termsRange)
        }
        let privacyWord = NSLocalizedString("login.welcome.legal_privacy_word", comment: "")
        let privacyRange = (fullText as NSString).range(of: privacyWord)
        if privacyRange.location != NSNotFound, let privacyURL = URL(string: "https://teddyhn.com/privacy") {
            attributed.addAttribute(.link, value: privacyURL, range: privacyRange)
        }
        legalLabel.attributedText = attributed
        legalLabel.delegate = self
        legalLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(legalTextTapped(_:))))
        legalLabel.isAccessibilityElement = true
        legalLabel.accessibilityLabel = fullText
        legalLabel.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: NSLocalizedString("login.welcome.legal_open_terms", comment: ""), target: self, selector: #selector(openTermsFromAccessibility)),
            UIAccessibilityCustomAction(name: NSLocalizedString("login.welcome.legal_open_privacy", comment: ""), target: self, selector: #selector(openPrivacyFromAccessibility)),
        ]
    }

    /// 点中文案链接处打开法律页；点在非链接处无动作。
    @objc private func legalTextTapped(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: legalLabel)
        let index = legalLabel.layoutManager.characterIndex(for: point, in: legalLabel.textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        let textLength = (legalLabel.attributedText?.string as NSString?)?.length ?? 0
        if index < textLength, let attributed = legalLabel.attributedText,
           let url = attributed.attribute(.link, at: index, effectiveRange: nil) as? URL {
            openLegalPage(url: url)
        }
    }

    /// 打开 App 内原生法律页（设置页同款 BearyLegalTextViewController、全屏 modal、
    /// 服务器＋缓存＋包内兜底；未知链接不外跳，直接吞掉）。
    private func openLegalPage(url: URL) {
        let title: String
        let doc: BearyLegalServerText.Doc
        switch url.path {
        case "/privacy":
            title = NSLocalizedString("login.welcome.legal_privacy_title", comment: "")
            doc = .privacy
        case "/terms":
            title = NSLocalizedString("login.welcome.legal_terms_title", comment: "")
            doc = .terms
        default:
            return
        }
        let vc = BearyLegalTextViewController(pageTitle: title, pageText: BearyLegalServerText.displayText(for: doc), pageVersion: BearyLegalServerText.cachedUpdatedAt(for: doc))
        vc.modalPresentationStyle = .fullScreen
        let legalTextEdgeDismiss = BearyEdgeDismissController()
        legalTextEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = legalTextEdgeDismiss
        self.legalTextEdgeDismiss = legalTextEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
        BearyLegalServerText.refresh(doc: doc) { [weak vc] text in
            guard let vc = vc, vc.isViewLoaded else { return }
            if let text = text { vc.updateText(text) }
            vc.updateVersionText(BearyLegalServerText.cachedUpdatedAt(for: doc))
        }
    }

    @objc private func openPrivacyFromAccessibility() -> Bool {
        if let url = URL(string: "https://teddyhn.com/privacy") { openLegalPage(url: url) }
        return true
    }

    @objc private func openTermsFromAccessibility() -> Bool {
        if let url = URL(string: "https://teddyhn.com/terms") { openLegalPage(url: url) }
        return true
    }

    // MARK: - Apple 登录（旧 BearyLoginViewController 原样搬来）

    /// Apple 登录入口：生成 raw nonce（SHA-256 后给 Apple，原值给服务端核对），
    /// 首次要 fullName＋email；系统授权框由 ASAuthorizationController 弹出。
    @objc private func appleLoginTapped() {
        guard !isAnyLoginInFlight, !didConclude else { return }
        let rawNonce = randomNonceString()
        appleNonce = rawNonce
        let provider = ASAuthorizationAppleIDProvider()
        let request = provider.createRequest()
        request.requestedScopes = [.fullName, .email]
        request.nonce = BearyCrypto.sha256Hex(rawNonce)
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        isAppleSigningIn = true
        refreshLoginControls()
        controller.performRequests()
    }

    /// 32 字节随机 raw nonce（URL 安全 base64，Apple 只要求 nonce 为字符串；
    /// 服务端按本页发去的原值核对，与编码方式无关）。
    private func randomNonceString() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }


    /// 设备信号（w／h／d／model，服务端登录建会话时存型号；与旧登录页同款）。
    /// w／h 取本窗所在屏幕（多场景下即本 App 所在屏，全屏时与主屏同值），
    /// 未进窗时取已布局的 view 宽高；d 取当前 trait 的 displayScale。
    private func deviceSignals() -> [String: Any] {
        let bounds = view.window?.windowScene?.screen.bounds ?? view.bounds
        return ["w": Int(bounds.width), "h": Int(bounds.height), "d": Double(view.traitCollection.displayScale), "model": BearyAPI.deviceModelName()]
    }

    /// Apple 登录服务端请求：与验码同一套会话／响应处理；成功走 onLoggedIn?(nil)＋loginChime。
    /// 失败走 toast（本页无输入框，无字段级错误可标）。
    private func appleLogin(identityToken: String, nonce: String, fullName: String?, email: String?) {
        appleLoginTask = BearyAPI.shared.appleLogin(
            identityToken: identityToken,
            nonce: nonce,
            fullName: fullName,
            email: email,
            dev: deviceSignals()
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.appleLoginTask = nil
                strongSelf.isAppleSigningIn = false
                strongSelf.refreshLoginControls()
                switch result {
                case .success(let resp):
                    if resp.ok == true {
                        strongSelf.loggedInIsNew = resp.isNew ?? false
                        BearySoundPlayer.play(.loginChime)
                        strongSelf.concludeLoggedIn(nil)
                    } else {
                        strongSelf.showAppleError(resp.message ?? resp.error ?? NSLocalizedString("login.welcome.apple_failed", comment: ""))
                    }
                case .failure(.cancelled):
                    break
                case .failure(.server(let message, _)):
                    strongSelf.showAppleError(message)
                case .failure(.network):
                    strongSelf.showAppleError(NSLocalizedString("login.welcome.network_error", comment: ""))
                case .failure:
                    strongSelf.showAppleError(NSLocalizedString("login.welcome.apple_failed", comment: ""))
                }
            }
        }
    }

    private func showAppleError(_ message: String) {
        BearyHaptics.rejectionWarning()
        BearyToast.show(in: view, message: message)
    }
}

// MARK: - UITextViewDelegate（法律行链接走手势打开，系统链接交互不触发）

extension BearyWelcomeViewController: UITextViewDelegate {
    func textView(_ textView: UITextView, shouldInteractWith URL: URL, in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
        return false
    }
}

// MARK: - Apple 登录回调

extension BearyWelcomeViewController: ASAuthorizationControllerDelegate {
    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        if let assertion = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion {
            let payload = PasskeyLoginAssertion(
                id: assertion.credentialID.base64URLEncodedString(),
                rawId: assertion.credentialID.base64URLEncodedString(),
                authenticatorData: assertion.rawAuthenticatorData.base64URLEncodedString(),
                clientDataJSON: assertion.rawClientDataJSON.base64URLEncodedString(),
                signature: assertion.signature.base64URLEncodedString(),
                userHandle: assertion.userID.isEmpty ? nil : assertion.userID.base64URLEncodedString()
            )
            passkeyLoginTask = BearyAPI.shared.passkeyLogin(assertion: payload, dev: deviceSignals()) { [weak self] result in
                DispatchQueue.main.async {
                    guard let strongSelf = self else { return }
                    strongSelf.passkeyLoginTask = nil
                    switch result {
                    case .success(let resp):
                        if resp.ok == true {
                            strongSelf.isPasskeySigningIn = false
                            strongSelf.loggedInIsNew = resp.isNew ?? false
                            BearySoundPlayer.play(.loginChime)
                            strongSelf.concludeLoggedIn(nil)
                        } else {
                            strongSelf.finishPasskey(error: resp.message ?? resp.error ?? NSLocalizedString("login.welcome.passkey_failed", comment: ""))
                        }
                    case .failure(.cancelled):
                        strongSelf.finishPasskey(error: nil)
                    case .failure(.server(let message, _)):
                        strongSelf.finishPasskey(error: message)
                    case .failure(.network):
                        strongSelf.finishPasskey(error: NSLocalizedString("login.welcome.network_error", comment: ""))
                    case .failure:
                        strongSelf.finishPasskey(error: NSLocalizedString("login.welcome.passkey_failed", comment: ""))
                    }
                }
            }
            return
        }
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken,
              let identityToken = String(data: tokenData, encoding: .utf8),
              let nonce = appleNonce else {
            isAppleSigningIn = false
            refreshLoginControls()
            showAppleError(NSLocalizedString("login.welcome.apple_failed", comment: ""))
            return
        }
        var fullName: String?
        if let personName = credential.fullName {
            let formatter = PersonNameComponentsFormatter()
            fullName = formatter.string(from: personName)
        }
        appleLogin(identityToken: identityToken, nonce: nonce, fullName: fullName, email: credential.email)
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        let cancelled = (error as? ASAuthorizationError)?.code == .canceled
        if isPasskeySigningIn {
            // 用户在系统验证框里点了取消：静默，不弹失败提示。
            finishPasskey(error: cancelled ? nil : NSLocalizedString("login.welcome.passkey_failed", comment: ""))
            return
        }
        isAppleSigningIn = false
        refreshLoginControls()
        if cancelled { return }
        showAppleError(NSLocalizedString("login.welcome.apple_failed", comment: ""))
    }
}

extension BearyWelcomeViewController: ASAuthorizationControllerPresentationContextProviding {
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        return view.window ?? UIWindow()
    }
}

// MARK: - 叠信塔背景

/// 叠信塔（2026-12-11 Li 定，预览 v21）：五摞横放信封
/// 9/10/11/10/9 层浅拱形铺满中部。梯形透视（上边窄、下边宽＋
/// 顶部厚度面），白与浅灰交替，层间柔和阴影。
///
/// 线条不突出、前后不矛盾（Li 特别强调）：
/// - 每封信画进一张带内边距的位图，flap 线与侧缝先 clip 到信封
///   正面轮廓内再画，绝不穿出轮廓；
/// - z 序固定：外侧摞最后、中间摞最前（绘制顺序 0/4/1/3/2），
///   同摞下层先、上层后，阴影一律向下投，摇晃时层间不穿帮；
/// - 摇晃只转 ±1 度以内并带横向微移，幅度随层高渐增，
///   相邻层相位差小，不会互相穿插。
///
/// 动效只走 transform/opacity（CALayer 动画，主线程不逐帧干活）：
/// 入场一封封落下（stagger 约 0.1 秒/层、单封 0.42 秒、
/// 约 1.5 秒落稳，贝塞尔过冲带轻微回弹），品牌语在尾声淡入；
/// 落稳后整摞错相位轻轻摇晃（周期约 2.6 秒）。减弱动效时
/// 直接静态呈现（信封就位、品牌语可见），不落不摇。
/// 深色模式面色与线条随 token 调（bg #0B0B0D 上的 surface 系）。
private final class BearyEnvelopeStackView: UIView {

    /// 品牌语标签（宿主持有；入场尾声与光晕一起淡入）。
    weak var sloganLabel: UILabel?

    private struct Envelope {
        var layer: CALayer
        var stack: Int
        var index: Int
        var count: Int
        var baseAngle: CGFloat
        var phase: Double
        var dropDelay: Double
    }

    private var envelopes: [Envelope] = []
    private var haloLayer: CAGradientLayer?
    private var builtSize: CGSize = .zero
    private var builtDark: Bool?
    private var hasPlayedEntrance = false
    private var isSwaying = false

    private static let counts = [9, 10, 11, 10, 9]
    private static let totalFractions: [CGFloat] = [384.0 / 852.0, 402.0 / 852.0, 414.0 / 852.0, 402.0 / 852.0, 384.0 / 852.0]
    private static let scales: [CGFloat] = [0.92, 0.98, 1.07, 0.98, 0.92]
    private static let centerFractions: [CGFloat] = [49.0 / 393.0, 122.0 / 393.0, 196.5 / 393.0, 271.0 / 393.0, 344.0 / 393.0]
    private static let lineAlphas: [CGFloat] = [34.0 / 255.0, 44.0 / 255.0, 58.0 / 255.0, 44.0 / 255.0, 34.0 / 255.0]
    private static let drawOrder = [0, 4, 1, 3, 2]

    override init(frame: CGRect) {
        super.init(frame: frame)
        // 减动效通知由摇晃视图自己听：页面开着翻开关即时停，
        // 不只靠宿主转发（2026-12-18 动效审查）。
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func reduceMotionChanged() { refreshForReduceMotionChange() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let dark = traitCollection.userInterfaceStyle == .dark
        guard bounds.width > 0, bounds.height > 0 else { return }
        if builtSize != bounds.size || builtDark != dark {
            rebuild(dark: dark)
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            setNeedsLayout()
        }
    }

    /// 深浅切换时宿主调用：下一次布局按新外观重建位图。
    func refreshColors() {
        builtDark = nil
        setNeedsLayout()
    }

    /// 减弱动效翻转：开则停摇晃定格静态，关则恢复摇晃。
    func refreshForReduceMotionChange() {
        if UIAccessibility.isReduceMotionEnabled {
            stopAnimation()
            sloganLabel?.alpha = 1
            haloLayer?.opacity = 1
        } else if window != nil {
            startAnimationIfNeeded()
        }
    }

    // MARK: 构建

    private func rebuild(dark: Bool) {
        builtSize = bounds.size
        builtDark = dark
        envelopes.forEach { $0.layer.removeFromSuperlayer() }
        envelopes.removeAll()
        haloLayer?.removeFromSuperlayer()
        haloLayer = nil
        isSwaying = false

        let width = bounds.width
        let height = bounds.height
        let unit = width / 393.0
        let envHeight = 44.0 * min(1.15, max(0.8, unit))
        let bottom = height * (582.0 / 852.0)
        var tileCache: [String: (image: UIImage, shadowPath: CGPath, size: CGSize)] = [:]

        for (order, stack) in Self.drawOrder.enumerated() {
            let count = Self.counts[stack]
            let total = height * Self.totalFractions[stack]
            let envWidth = 66.0 * Self.scales[stack] * unit
            let step = count > 1 ? (total - envHeight) / CGFloat(count - 1) : 0
            let top = bottom - total
            for index in 0..<count {
                // index 0 是最下层（先落、先画），往上逐层叠。
                let layerFromTop = count - 1 - index
                let parity = (layerFromTop + stack) % 2
                let key = "\(stack)-\(parity)-\(dark)"
                let tile: (image: UIImage, shadowPath: CGPath, size: CGSize)
                if let cached = tileCache[key] {
                    tile = cached
                } else {
                    tile = Self.makeTile(width: envWidth, height: envHeight, parity: parity, lineAlpha: Self.lineAlphas[stack], dark: dark)
                    tileCache[key] = tile
                }
                let jitterX = Self.jitter(seed: stack * 31 + index * 7) * 2.2
                let angle = Self.jitter(seed: stack * 57 + index * 13) * 0.9 * .pi / 180.0
                let center = CGPoint(
                    x: width * Self.centerFractions[stack] + jitterX,
                    y: top + CGFloat(layerFromTop) * step + envHeight / 2
                )
                let layer = CALayer()
                layer.bounds = CGRect(origin: .zero, size: tile.size)
                layer.position = center
                layer.contents = tile.image.cgImage
                layer.contentsScale = traitCollection.displayScale
                layer.shadowColor = UIColor.black.cgColor
                layer.shadowOpacity = dark ? 0.35 : 0.12
                layer.shadowRadius = 6
                layer.shadowOffset = CGSize(width: 0, height: 3.5)
                layer.shadowPath = tile.shadowPath
                layer.zPosition = CGFloat(order * 100 + index)
                layer.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
                self.layer.addSublayer(layer)
                envelopes.append(Envelope(
                    layer: layer,
                    stack: stack,
                    index: index,
                    count: count,
                    baseAngle: angle,
                    phase: Double(stack) * 1.3 + Double(layerFromTop) * 0.45,
                    dropDelay: 0.05 + Double(index) * 0.105 + Double(abs(stack - 2)) * 0.05
                ))
            }
        }

        // 品牌语光晕：径向渐变垫在信封之上、品牌语之下，
        // 把正中央的线条柔和压下去，文字可读又不生切。
        let halo = CAGradientLayer()
        halo.type = .radial
        let haloColor = BearyColors.bg.resolvedColor(with: traitCollection)
        halo.colors = [
            haloColor.withAlphaComponent(0.88).cgColor,
            haloColor.withAlphaComponent(0.55).cgColor,
            haloColor.withAlphaComponent(0).cgColor,
        ]
        halo.locations = [0, 0.55, 1]
        halo.startPoint = CGPoint(x: 0.5, y: 0.5)
        halo.endPoint = CGPoint(x: 1, y: 1)
        let haloWidth = min(width * 0.92, 560)
        halo.frame = CGRect(x: (width - haloWidth) / 2, y: height / 2 - 32 - 95, width: haloWidth, height: 190)
        halo.zPosition = 1000
        layer.addSublayer(halo)
        haloLayer = halo

        if UIAccessibility.isReduceMotionEnabled || hasPlayedEntrance {
            sloganLabel?.alpha = 1
            halo.opacity = 1
        } else {
            sloganLabel?.alpha = 0
            halo.opacity = 0
        }
    }

    /// 确定性抖动（-1...1）：同一信封每次重建位置角度一致，不跳。
    private static func jitter(seed: Int) -> CGFloat {
        let value = sin(Double(seed) * 12.9898) * 43758.5453
        return CGFloat(value - floor(value)) * 2 - 1
    }

    /// 一封信的位图：梯形正面＋顶部厚度面＋纵向明暗＋flap 线＋侧缝。
    /// 所有线条先 clip 到正面轮廓内再画，绝不穿出轮廓（Li 强调）。
    private static func makeTile(width: CGFloat, height: CGFloat, parity: Int, lineAlpha: CGFloat, dark: Bool) -> (image: UIImage, shadowPath: CGPath, size: CGSize) {
        let pad: CGFloat = 8
        let size = CGSize(width: width + pad * 2, height: height + pad * 2)
        let inset = min(8.0, width * 0.045)
        let thick = min(6.0, height * 0.14)
        let x0 = pad
        let y0 = pad
        let front = UIBezierPath()
        front.move(to: CGPoint(x: x0 + inset, y: y0 + thick))
        front.addLine(to: CGPoint(x: x0 + width - inset, y: y0 + thick))
        front.addLine(to: CGPoint(x: x0 + width, y: y0 + height))
        front.addLine(to: CGPoint(x: x0, y: y0 + height))
        front.close()
        let topFace = UIBezierPath()
        topFace.move(to: CGPoint(x: x0 + inset + 3, y: y0))
        topFace.addLine(to: CGPoint(x: x0 + width - inset - 3, y: y0))
        topFace.addLine(to: CGPoint(x: x0 + width - inset, y: y0 + thick))
        topFace.addLine(to: CGPoint(x: x0 + inset, y: y0 + thick))
        topFace.close()

        // 信封面三色走 BearyColors token（值不变）；位图按 dark 入参画，
        // 以对应 trait 解析动态色，深浅切换重建时不串色。
        let tileTrait = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let fillA = BearyColors.welcomeEnvelopeFillA.resolvedColor(with: tileTrait)
        let fillB = BearyColors.welcomeEnvelopeFillB.resolvedColor(with: tileTrait)
        let topFill = BearyColors.welcomeEnvelopeTopFill.resolvedColor(with: tileTrait)
        let lineColor = (dark ? UIColor.white : UIColor.black).withAlphaComponent(dark ? lineAlpha * 0.8 : lineAlpha)
        let flapColor = (dark ? UIColor.white : UIColor.black).withAlphaComponent(max(0.04, lineAlpha - 10.0 / 255.0) * (dark ? 0.8 : 1))
        let seamColor = (dark ? UIColor.white : UIColor.black).withAlphaComponent(24.0 / 255.0 * (dark ? 0.8 : 1))

        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            let cg = context.cgContext
            topFill.setFill()
            topFace.fill()
            lineColor.setStroke()
            topFace.lineWidth = 1
            topFace.stroke()
            (parity == 0 ? fillA : fillB).setFill()
            front.fill()
            // 纵向明暗（下缘微沉），裁在正面轮廓内。
            cg.saveGState()
            front.addClip()
            let colors = [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.withAlphaComponent(dark ? 0.18 : 0.10).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: CGPoint(x: 0, y: y0 + thick), end: CGPoint(x: 0, y: y0 + height), options: [])
            }
            // flap 两线＋侧缝：全部在 clip 内，端点内缩，绝不穿出轮廓。
            let tip = CGPoint(x: x0 + width / 2, y: y0 + thick + (height - thick) * 0.52)
            flapColor.setStroke()
            let flap = UIBezierPath()
            flap.move(to: CGPoint(x: x0 + inset + 1.5, y: y0 + thick + 1.5))
            flap.addLine(to: tip)
            flap.addLine(to: CGPoint(x: x0 + width - inset - 1.5, y: y0 + thick + 1.5))
            flap.lineWidth = 1
            flap.stroke()
            seamColor.setStroke()
            let seams = UIBezierPath()
            seams.move(to: CGPoint(x: x0 + 1.5, y: y0 + height - 1.5))
            seams.addLine(to: CGPoint(x: x0 + width * 0.34, y: y0 + thick + (height - thick) * 0.50))
            seams.move(to: CGPoint(x: x0 + width - 1.5, y: y0 + height - 1.5))
            seams.addLine(to: CGPoint(x: x0 + width * 0.66, y: y0 + thick + (height - thick) * 0.50))
            seams.lineWidth = 1
            seams.stroke()
            cg.restoreGState()
            lineColor.setStroke()
            front.lineWidth = 1
            front.stroke()
        }
        return (image, front.cgPath, size)
    }

    // MARK: 动效

    func startAnimationIfNeeded() {
        guard window != nil, !envelopes.isEmpty else { return }
        if UIAccessibility.isReduceMotionEnabled {
            sloganLabel?.alpha = 1
            haloLayer?.opacity = 1
            return
        }
        let now = CACurrentMediaTime()
        if !hasPlayedEntrance {
            hasPlayedEntrance = true
            for envelope in envelopes {
                let drop = CABasicAnimation(keyPath: "transform.translation.y")
                drop.fromValue = -260.0
                drop.toValue = 0.0
                drop.duration = 0.42
                drop.beginTime = now + envelope.dropDelay
                drop.fillMode = .backwards
                // 贝塞尔过冲：落下带轻微回弹，落稳不生硬。
                drop.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 1.35, 0.3, 1)
                envelope.layer.add(drop, forKey: "drop")
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0.0
                fade.toValue = 1.0
                fade.duration = 0.15
                fade.beginTime = now + envelope.dropDelay
                fade.fillMode = .backwards
                envelope.layer.add(fade, forKey: "dropFade")
            }
            // 品牌语与光晕在堆叠尾声淡入。
            let sloganDelay = 1.15
            if let sloganLabel, sloganLabel.alpha < 1 {
                UIView.animate(withDuration: 0.6, delay: sloganDelay, options: [.curveEaseOut]) {
                    sloganLabel.alpha = 1
                }
            }
            if let haloLayer, haloLayer.opacity < 1 {
                let haloFade = CABasicAnimation(keyPath: "opacity")
                haloFade.fromValue = 0.0
                haloFade.toValue = 1.0
                haloFade.duration = 0.6
                haloFade.beginTime = now + sloganDelay
                haloFade.fillMode = .backwards
                haloLayer.add(haloFade, forKey: "haloFade")
                haloLayer.opacity = 1
            }
            startSway(beginAt: now + 1.5)
        } else {
            sloganLabel?.alpha = 1
            haloLayer?.opacity = 1
            startSway(beginAt: now)
        }
    }

    /// 整摞轻轻摇晃：±1 度错相位、周期约 2.6 秒，越靠塔顶幅度越大；
    /// 横向微移同相位。只走 transform，合成器驱动不占主线程。
    private func startSway(beginAt: CFTimeInterval) {
        guard !isSwaying else { return }
        isSwaying = true
        for envelope in envelopes {
            let heightFactor = envelope.count > 1 ? CGFloat(envelope.index) / CGFloat(envelope.count - 1) : 0
            let amplitude = (0.35 + 0.65 * heightFactor) * .pi / 180.0
            let rotate = CABasicAnimation(keyPath: "transform.rotation.z")
            rotate.fromValue = envelope.baseAngle - amplitude
            rotate.toValue = envelope.baseAngle + amplitude
            rotate.duration = 1.3
            rotate.autoreverses = true
            rotate.repeatCount = .infinity
            rotate.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            rotate.beginTime = beginAt
            rotate.timeOffset = (envelope.phase.truncatingRemainder(dividingBy: 2.6)) / 2.6 * 2.6
            envelope.layer.add(rotate, forKey: "swayRotate")
            let shift = CABasicAnimation(keyPath: "transform.translation.x")
            shift.fromValue = -1.6 * (0.35 + 0.65 * heightFactor)
            shift.toValue = 1.6 * (0.35 + 0.65 * heightFactor)
            shift.duration = 1.3
            shift.autoreverses = true
            shift.repeatCount = .infinity
            shift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            shift.beginTime = beginAt
            shift.timeOffset = ((envelope.phase - 0.6).truncatingRemainder(dividingBy: 2.6) + 2.6).truncatingRemainder(dividingBy: 2.6)
            envelope.layer.add(shift, forKey: "swayShift")
        }
    }

    func stopAnimation() {
        isSwaying = false
        // 全摘：摇晃无限循环与未播完的入场下落/淡入一并停，
        // 定格静态终态。
        for envelope in envelopes {
            envelope.layer.removeAllAnimations()
        }
        haloLayer?.removeAllAnimations()
        sloganLabel?.layer.removeAllAnimations()
        sloganLabel?.alpha = 1
        haloLayer?.opacity = 1
    }
}


/// 法律行文本：命中区上下各扩 12pt（视觉与排版不动，链接更好点中）。
final class BearyLegalTextView: UITextView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: 0, dy: -BearySpace.md).contains(point)
    }
}

/// 登录成功后只弹一次的备份提醒（2026-12-15 单桶定版）。
/// 本文件只备好弹窗、不自挂：登录结论交容器后，容器还要依次处理
/// 邀请绑定 toast、引导与开编辑器，在欢迎页 concludeLoggedIn 里
/// 直接弹会与 dismiss／toast／编辑器抢时序。建议挂点：容器
/// followUp 里邀请 toast 落定、且本轮不开编辑器时，从当前顶层
/// presenter 调 presentIfNeeded；本轮要开编辑器则把 completion
/// 接在编辑器关闭后（或干脆下一轮冷启动再弹，标记未落不会丢）。
/// 已弹过（UserDefaults 标记）时不弹、直接跑 completion，方便串联。
enum BearyLoginBackupReminder {

    private static let shownKey = "beary.loginBackupReminder.shown.v1"
    /// 防同轮重复调用叠弹（标记在用户关掉弹窗时才落）。
    private static var isPresenting = false

    static func presentIfNeeded(from presenter: UIViewController, completion: (() -> Void)? = nil) {
        guard !UserDefaults.standard.bool(forKey: shownKey), !isPresenting else {
            completion?()
            return
        }
        isPresenting = true
        let finish = {
            isPresenting = false
            UserDefaults.standard.set(true, forKey: shownKey)
            completion?()
        }
        BearyConfirmSheet.show(
            from: presenter,
            title: NSLocalizedString("login.welcome.backup_reminder_title", comment: ""),
            message: NSLocalizedString("login.welcome.backup_reminder", comment: ""),
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("common.got_it", comment: ""), style: .default, handler: finish),
            ],
            onDismissWithoutAction: finish
        )
    }
}
