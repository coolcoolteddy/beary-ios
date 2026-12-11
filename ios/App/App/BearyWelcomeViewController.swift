import UIKit
import AuthenticationServices
import CoreMotion
import CryptoKit

/// 登录改版（2026-12-11 Li 定，五项界面改动第 3 项，预览 v5）：
/// 熊脸表情雨铺满全屏当底，登录是一个固定模块放在雨上面；可拖拽全盖的
/// 抽屉拆掉（2026-11-26 Luma 式欢迎卡＋拖拽吸附作废）。
///
/// 全屏容器：上方是 logo（beary 横版官方图）＋「把日子留在这里。」标语，
/// 中间是表情雨（32 只熊脸表情从屏顶像下雨一样落下，雨在登录模块后面、
/// 模块上下都看得见雨），下方是一个固定登录模块（白卡：邮箱黑钮＋官方
/// Apple 钮／Google 胶囊＋「不登录也能写」小字链接＋法律行）。
/// 表情雨用现有的熊脸表情图（[mood:] 那套手绘熊脸资产，不新画），从屏顶落下循环不断，
/// 密度约四分之一屏；手机倾斜时雨横向漂移、下落速度微微变（CoreMotion 重力感应）；
/// 雨落在登录模块后面，不盖按钮。减弱动效开启时不飘，雨滴静止散在区里。
/// 模块固定不动，不可拖拽、不可收起。
///
/// 容器契约与旧 BearyLoginViewController 相同：onLoggedIn／onCancelled
/// 两个回调＋loggedInIsNew 标志，本页不自己 dismiss。
/// 邮箱登录走 BearyEmailLoginViewController（单独一页，本页 present）；
/// Apple／Google 登录都在本页直做（Google 走 GoogleSignIn SDK＋服务端验签）
/// （#2061 排队尾），按钮先给「即将推出」提示；手机号登录不做（Li 定）。
/// Passkey 登录入口随本次改版从欢迎页拿掉（预览里只有三钮；后端与设置页
/// 「添加 Passkey」不动，如需加回是一处改动）。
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
    private let emailButton = BearyHit44Button()
    /// Apple 登录钮（官方 ASAuthorizationAppleIDButton，见 installAppleButton）：
    /// 样式随深浅模式重建（浅色白框／深色白），故用 var。
    private var appleButton: ASAuthorizationAppleIDButton!
    private let googleButton = BearyHit44Button()
    /// 不登录也能写（小字链接，走 onCancelled 回游客态）。
    private let guestButton = BearyHit44Button()
    private let legalLabel = UITextView()
    /// 取消钮（仅已有登录会话时显示，见 buildCancelButton）。
    private let cancelButton = BearyButton.closeButton()

    /// 表情雨区（铺满全屏当底，裁剪；熊脸表情在里面从屏顶落下，登录模块浮在它上面）。
    private let rainZone = UIView()
    /// 屏顶淡出渐变（雨滴从屏顶落进来时在这里化入，不生切；与旧底部淡出
    /// 同款渐变，方向相反；固定在屏顶，见 buildScreenTopFade）。
    private let screenTopFadeView = UIView()
    private var screenTopFadeLayer: CAGradientLayer?
    /// 顶部头组：wordmark＋标语（2026-12-01 Li 定去掉「日子值得记得」大标题标语，
    /// 只留「把日子留在这里。」一行）。
    private let headerStack = UIStackView()
    private let logoImageView = UIImageView()
    private let loginTitleLabel = UILabel()

    // MARK: - 模块列宽

    /// C7（完整复查）：821 断点——仅 iPad 且宽 ≥821 时登录模块 600 居中（反馈页同款）；600 上限只在宽屏激活。
    private var loginWidthCap: NSLayoutConstraint?
    private var welcomeColumnIsWide = false

    // MARK: - 表情雨（32 只熊脸从屏顶落下，循环不断，替掉已砍的广场飘卡）

    /// 表情雨（2026-12-07 Li 定，2026-12-11 改版：雨铺满全屏当底）：不用静态假卡，
    /// 现有的熊脸表情从屏顶像下雨一样落下来。雨在登录模块后面——rainZone 在
    /// 登录模块之下，雨经过模块时被模块盖住，不盖按钮；模块上下都看得见雨。
    /// 减弱动效开启时不飘，雨滴静止散在区里（与旧漂移 H7 同款）。性能：UIImageView
    /// 池复用、同时在屏的数量按面积算（约四分之一屏），不每帧建 view、不加模糊；
    /// CADisplayLink 30fps 驱动。

    /// 雨滴：中心 x、上缘 y、尺寸、下落速度系数、表情 key。
    private struct RainDrop {
        var x: CGFloat
        var y: CGFloat
        var size: CGFloat
        var fallFactor: CGFloat
        var key: String
    }
    /// 雨滴标称边（表情在日记正文里约 30pt，雨里同款）。
    private static let rainDropSize: CGFloat = 30
    /// 雨滴尺寸抖动（看着不机械）。
    private static let rainDropMinSize: CGFloat = 26
    private static let rainDropMaxSize: CGFloat = 36
    /// 下落基准速度（沿用旧漂移速度：1160pt 用 26s，约 44.6pt/s）。
    private static let rainFallSpeed: CGFloat = 1160.0 / 26.0
    /// 单滴速度系数抖动（旧漂移同款 0.85...1.2）。
    private static let rainFallFactorRange: ClosedRange<CGFloat> = 0.85...1.2
    /// 满倾斜时横向漂移速度上限（克制：只给一点横向跟手感）。
    private static let rainMaxDriftSpeed: CGFloat = 60
    /// 倾斜对下落速度的影响幅度（微微变：平放约 0.8 倍、竖直 1 倍）。
    private static let rainTiltSpeedGain: CGFloat = 0.2
    /// 同时在屏的雨滴盖住的面积占比（Li 定四分之一）。
    private static let rainCoverage: CGFloat = 0.25
    /// 雨滴池上限（402 宽屏按面积算约 95 滴，宽屏封顶 120，不再多建）。
    private static let rainPoolCapacity = 120
    /// 雨滴池（建一次复用，不随下落重建）与逐滴状态（一一对应）。
    private var rainViews: [UIImageView] = []
    private var rainDrops: [RainDrop] = []
    /// 倾斜平滑值（屏坐标系重力 x／y，见 rainStep 的坐标换算）。
    private var rainTilt = CGPoint.zero
    private var rainDisplayLink: CADisplayLink?
    private var rainLastTime: CFTimeInterval?
    private let rainMotion = CMMotionManager()
    private var rainActiveSize: CGSize = .zero
    /// 雨动画激活时的减弱动态状态（H7：与尺寸一起做幂等守卫，
    /// 减弱动态开关运行时翻转也能重起／定格，不被守卫拦住）。
    private var rainActiveReduceMotion: Bool?

    // MARK: - Apple 登录状态（旧 BearyLoginViewController 原样搬来）

    private var isAppleSigningIn = false
    private var appleNonce: String?
    private var appleLoginTask: URLSessionDataTask?
    private var legalTextEdgeDismiss: BearyEdgeDismissController?

    // MARK: - Google 登录状态（#2061：接线自旧登录页移植，按钮已在本页）

    private var isGoogleSigningIn = false
    private var googleLoginTask: URLSessionDataTask?

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        // 截图测试定位用（生产无感，VoiceOver 不读 identifier）。
        view.accessibilityIdentifier = "screenshot.login"
        // 雨当底、模块在上：整屏底色走 bg（浅白／深 #0B0B0D），雨区铺满全屏。
        view.backgroundColor = BearyColors.bg
        buildRainBackground()
        buildHeader()
        buildLoginCard()
        buildCancelButton()
        buildScreenTopFade()
        NotificationCenter.default.addObserver(self, selector: #selector(rainAppStateChanged), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(rainAppStateChanged), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(rainAppStateChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        stopRainMotion()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startRainIfNeeded()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stopRainMotion()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // C7：821 断点——仅 iPad 且宽 ≥821 时登录模块 600 居中，状态不变不开关，避免布局循环（反馈页同款）。
        let wide = BearyDesktop.isWide(view.bounds.width)
        if wide != welcomeColumnIsWide {
            welcomeColumnIsWide = wide
            loginWidthCap?.isActive = wide
        }
        layoutRain()
        startRainIfNeeded()
        // 登录钮 single 12（unslop 02／21／22，与 BearyButton 三款同口径）；
        // Apple 钮的圆角走它自己的 cornerRadius 属性（installAppleButton 里设），不在这里改。
        for button in [emailButton, googleButton] {
            button.layer.cornerRadius = BearyCorners.single
        }
        screenTopFadeLayer?.frame = screenTopFadeView.bounds
    }

    // MARK: - 雨底

    /// 表情雨区铺满全屏当底（登录模块浮在它上面；取消钮与屏顶淡出在其上）。
    private func buildRainBackground() {
        rainZone.translatesAutoresizingMaskIntoConstraints = false
        rainZone.clipsToBounds = true
        view.addSubview(rainZone)
        NSLayoutConstraint.activate([
            rainZone.topAnchor.constraint(equalTo: view.topAnchor),
            rainZone.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            rainZone.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            rainZone.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        // 雨区初始留空：雨滴在 layoutRain 里按面积建池、散布（不放灰线占位）。
    }

    // MARK: - 顶部头组

    /// logo＋标语（屏幕上方，雨上面；logo 用官方横版图，不排字冒充）。
    private func buildHeader() {
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerStack.axis = .vertical
        headerStack.alignment = .center
        headerStack.spacing = BearySpace.md
        view.addSubview(headerStack)

        logoImageView.translatesAutoresizingMaskIntoConstraints = false
        logoImageView.image = UIImage(named: "LogoHorizontal")
        logoImageView.contentMode = .scaleAspectFit
        logoImageView.accessibilityLabel = "beary"
        headerStack.addArrangedSubview(logoImageView)

        loginTitleLabel.text = NSLocalizedString("login.welcome.login_title", comment: "")
        loginTitleLabel.font = BearyDynamicType.smallBodyFont()
        loginTitleLabel.textColor = BearyColors.gray
        loginTitleLabel.textAlignment = .center
        loginTitleLabel.numberOfLines = 0
        headerStack.addArrangedSubview(loginTitleLabel)

        NSLayoutConstraint.activate([
            logoImageView.widthAnchor.constraint(equalToConstant: 92),
            logoImageView.heightAnchor.constraint(equalToConstant: 33),
            headerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 48),
            headerStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            headerStack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.xxl),
            headerStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.xxl),
        ])
    }

    // MARK: - 登录模块

    /// 固定登录模块（白卡，圆角 20＋阴影，贴在屏幕下方、雨上面；不可拖拽、不可收起）。
    private func buildLoginCard() {
        loginCard.translatesAutoresizingMaskIntoConstraints = false
        loginCard.backgroundColor = BearyColors.bg
        loginCard.layer.cornerRadius = 20
        loginCard.layer.shadowColor = UIColor.black.cgColor
        loginCard.layer.shadowOpacity = 0.12
        loginCard.layer.shadowRadius = 40
        loginCard.layer.shadowOffset = CGSize(width: 0, height: 12)
        view.addSubview(loginCard)

        loginStack.translatesAutoresizingMaskIntoConstraints = false
        loginStack.axis = .vertical
        loginStack.alignment = .fill
        loginStack.spacing = BearySpace.md
        loginCard.addSubview(loginStack)

        // 邮箱登录黑钮：浅色黑底白字、深色白底墨字（ink／bg 互为反色）。
        emailButton.translatesAutoresizingMaskIntoConstraints = false
        emailButton.backgroundColor = BearyColors.ink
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
        emailTitle.textColor = BearyColors.bg
        emailContent.addArrangedSubview(emailTitle)
        emailButton.addSubview(emailContent)
        NSLayoutConstraint.activate([
            emailContent.centerXAnchor.constraint(equalTo: emailButton.centerXAnchor),
            emailContent.centerYAnchor.constraint(equalTo: emailButton.centerYAnchor),
            emailButton.heightAnchor.constraint(equalToConstant: 54),
        ])
        emailButton.addTarget(self, action: #selector(emailButtonTapped), for: .touchUpInside)
        loginStack.addArrangedSubview(emailButton)

        // Apple 官方钮（全宽；浅色白框、深色白——模块是白卡，浅色黑钮会与邮箱黑钮
        // 连成两块黑，见 installAppleButton）。
        installAppleButton()

        // Google：官方品牌资产（Google「G」标志，官方 SVG 转 PNG，
        // 见 icon_google.imageset；不是手绘），全宽胶囊＋文字。
        googleButton.translatesAutoresizingMaskIntoConstraints = false
        googleButton.backgroundColor = BearyColors.surface2
        googleButton.bearyAddPressFeedback()
        let googleContent = UIStackView()
        googleContent.translatesAutoresizingMaskIntoConstraints = false
        googleContent.axis = .horizontal
        googleContent.alignment = .center
        googleContent.spacing = BearySpace.sm
        googleContent.isUserInteractionEnabled = false
        let googleIcon = UIImageView(image: UIImage(named: "icon_google"))
        googleIcon.translatesAutoresizingMaskIntoConstraints = false
        googleIcon.contentMode = .scaleAspectFit
        googleIcon.isUserInteractionEnabled = false
        googleContent.addArrangedSubview(googleIcon)
        let googleTitle = UILabel()
        googleTitle.text = NSLocalizedString("login.welcome.google_button", comment: "")
        googleTitle.font = BearyDynamicType.buttonFont()
        googleTitle.textColor = BearyColors.ink
        googleContent.addArrangedSubview(googleTitle)
        googleButton.addSubview(googleContent)
        NSLayoutConstraint.activate([
            googleIcon.widthAnchor.constraint(equalToConstant: 24),
            googleIcon.heightAnchor.constraint(equalToConstant: 24),
            googleContent.centerXAnchor.constraint(equalTo: googleButton.centerXAnchor),
            googleContent.centerYAnchor.constraint(equalTo: googleButton.centerYAnchor),
            googleButton.heightAnchor.constraint(equalToConstant: 58),
        ])
        googleButton.addTarget(self, action: #selector(googleButtonTapped), for: .touchUpInside)
        loginStack.addArrangedSubview(googleButton)

        // 不登录也能写（小字链接，走 onCancelled 回游客态）。
        guestButton.translatesAutoresizingMaskIntoConstraints = false
        guestButton.backgroundColor = .clear
        guestButton.bearyAddPressFeedback()
        guestButton.setTitle(NSLocalizedString("login.welcome.guest", comment: "") + " ›", for: .normal)
        guestButton.setTitleColor(BearyColors.gray, for: .normal)
        guestButton.titleLabel?.font = BearyDynamicType.smallBodyFont()
        guestButton.addTarget(self, action: #selector(guestButtonTapped), for: .touchUpInside)
        loginStack.addArrangedSubview(guestButton)

        configureLegalLine()
        loginStack.addArrangedSubview(legalLabel)

        // 按钮到游客链接 20、链接到法律行 12（纵向节奏拉开）。
        loginStack.setCustomSpacing(BearySpace.xl, after: googleButton)
        loginStack.setCustomSpacing(BearySpace.md, after: guestButton)

        // C7：iPad 600 居中（反馈页同款；600 上限只在宽屏激活，见 viewDidLayoutSubviews）。
        // 列宽用 999 等式销钉（不用 required：宽屏上 required 等式会与 required 的 600 上限打架；
        // 999 在 iPhone 上仍稳胜内容固有宽，宽屏时上限优先、列宽 600 居中不变）。
        let cardLeading = loginCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.xxl)
        cardLeading.priority = UILayoutPriority(999)
        let cardTrailing = loginCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.xxl)
        cardTrailing.priority = UILayoutPriority(999)
        loginWidthCap = loginCard.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        loginWidthCap?.isActive = false
        NSLayoutConstraint.activate([
            cardLeading,
            cardTrailing,
            loginCard.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loginCard.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.xxxl),
            loginStack.topAnchor.constraint(equalTo: loginCard.topAnchor, constant: BearySpace.xxl),
            loginStack.leadingAnchor.constraint(equalTo: loginCard.leadingAnchor, constant: BearySpace.xl),
            loginStack.trailingAnchor.constraint(equalTo: loginCard.trailingAnchor, constant: -BearySpace.xl),
            loginStack.bottomAnchor.constraint(equalTo: loginCard.bottomAnchor, constant: -BearySpace.xl),
        ])
    }

    @objc private func guestButtonTapped() {
        onCancelled?()
    }

    /// Apple 登录钮（C1 拒审修，2026-12-05 Li 定改；预览 v3 的 logo-only 定版作废）：
    /// 官方 ASAuthorizationAppleIDButton，自带 logo＋文字（按系统语言本地化）。
    /// 样式随深浅模式走——浅色白框（模块是白卡，黑钮会与邮箱黑钮连成两块黑）、
    /// 深色白；style 只在初始化时定，深浅切换时重建本钮（traitCollectionDidChange）。
    /// 全宽（模块列宽），320 屏下限 140pt 兜底（恒 ≥ HIG 140pt 下限）；与 Google
    /// 同高 58。圆角 single 12（与登录钮同口径，走钮自己的 cornerRadius 属性，不走 layer）。
    private func installAppleButton() {
        if let old = appleButton {
            old.removeFromSuperview()
        }
        let style: ASAuthorizationAppleIDButton.Style =
            traitCollection.userInterfaceStyle == .dark ? .white : .whiteOutline
        let button = ASAuthorizationAppleIDButton(authorizationButtonType: .signIn, authorizationButtonStyle: style)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.cornerRadius = BearyCorners.single
        // 官方钮自带一条 required 宽约束（2019 beta 遗留，见 q42 实录），先停掉
        // 再加自己的，否则与全宽约束打架；现行 iOS 上该约束一般已不存在，本循环只是防守。
        for constraint in button.constraints where constraint.firstAttribute == .width {
            constraint.isActive = false
        }
        button.addTarget(self, action: #selector(appleLoginTapped), for: .touchUpInside)
        loginStack.insertArrangedSubview(button, at: 1)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
            button.heightAnchor.constraint(equalToConstant: 58),
        ])
        appleButton = button
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 深浅切换时重建 Apple 钮（style 只在初始化时定）；未建钮时不做。
        guard isViewLoaded, appleButton != nil,
              traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        installAppleButton()
        refreshRainImages()
    }

    /// 屏顶淡出渐变（雨滴从屏顶落进来时在这里化入，不生切；顶部实色、
    /// 底部 12% 淡出，雨滴在屏顶约 80pt 内化掉）。
    /// 挂在 VC 的 view 上，压在雨区之上、取消钮之下（buildCancelButton 后建，
    /// 钮仍在最上层）；不拦截触摸。
    private func buildScreenTopFade() {
        screenTopFadeView.translatesAutoresizingMaskIntoConstraints = false
        screenTopFadeView.isUserInteractionEnabled = false
        view.addSubview(screenTopFadeView)
        let fade = CAGradientLayer()
        fade.colors = [
            BearyColors.bg.withAlphaComponent(1).cgColor,
            BearyColors.bg.withAlphaComponent(1).cgColor,
            BearyColors.bg.withAlphaComponent(0).cgColor,
        ]
        fade.locations = [0, 0.88, 1]
        fade.startPoint = CGPoint(x: 0.5, y: 0)
        fade.endPoint = CGPoint(x: 0.5, y: 1)
        screenTopFadeView.layer.addSublayer(fade)
        screenTopFadeLayer = fade
        NSLayoutConstraint.activate([
            screenTopFadeView.topAnchor.constraint(equalTo: view.topAnchor),
            screenTopFadeView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            screenTopFadeView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            screenTopFadeView.heightAnchor.constraint(equalToConstant: 80),
        ])
    }

    // MARK: - 取消钮

    /// 取消钮（2026-11-28：已有登录会话时进登录页（过期重登）无处可退——欢迎页
    /// 没有关闭入口，唯一出口是游客链接（点了即游客态）。仅已有登录会话时
    /// 显示，未登录直登不加（游客链接即那里的出口）。
    /// 样式走现成关闭圆钮（surface2 底 32 圆钮＋icon_close，与全站关闭口径一致，
    /// 热区由父类扩到 44）；点按走容器 onCancelled（只关登录页，调用点已接好）。
    /// 挂在容器 view 上（不在模块里）：钮在左上角，不随模块动。
    private func buildCancelButton() {
        guard SessionManager.shared.currentUser != nil else { return }
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.bearyAddPressFeedback()
        cancelButton.addTarget(self, action: #selector(cancelButtonTapped), for: .touchUpInside)
        view.addSubview(cancelButton)
        NSLayoutConstraint.activate([
            cancelButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            cancelButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: BearySpace.sm),
            cancelButton.widthAnchor.constraint(equalToConstant: BearyButtonStyle.iconCircleClose.height),
            cancelButton.heightAnchor.constraint(equalToConstant: BearyButtonStyle.iconCircleClose.height),
        ])
    }

    @objc private func cancelButtonTapped() {
        onCancelled?()
    }

    // MARK: - 表情雨

    /// 按当前雨区尺寸布雨：目标滴数＝雨区面积 × 覆盖占比 ÷ 标称滴面积；
    /// 池不够时补建（只建一次）、多了的藏起来不销毁；滴位超出新尺寸的
    /// 重散到区内。尺寸／减弱动效状态没变时不重复布。
    private func layoutRain() {
        let zoneSize = rainZone.bounds.size
        guard zoneSize.width > 0, zoneSize.height > 0 else { return }
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        if rainActiveSize == zoneSize, rainActiveReduceMotion == reduceMotion, !rainViews.isEmpty { return }
        rainActiveSize = zoneSize
        rainActiveReduceMotion = reduceMotion
        let target = min(Self.rainPoolCapacity, max(0, Int(zoneSize.width * zoneSize.height * Self.rainCoverage / (Self.rainDropSize * Self.rainDropSize))))
        while rainViews.count < target {
            let view = UIImageView()
            view.contentMode = .scaleAspectFit
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            rainZone.addSubview(view)
            rainViews.append(view)
            rainDrops.append(Self.makeRainDrop(in: zoneSize, scattered: true))
        }
        for index in rainViews.indices {
            let view = rainViews[index]
            if index < target {
                view.isHidden = false
                var drop = rainDrops[index]
                if drop.x > zoneSize.width || drop.y > zoneSize.height {
                    drop = Self.makeRainDrop(in: zoneSize, scattered: true)
                    rainDrops[index] = drop
                }
                view.image = Self.rainImage(for: drop.key, dark: traitCollection.userInterfaceStyle == .dark)
                view.bounds = CGRect(x: 0, y: 0, width: drop.size, height: drop.size)
                view.center = CGPoint(x: drop.x, y: drop.y + drop.size / 2)
            } else {
                view.isHidden = true
            }
        }
    }

    /// 造一滴雨：x 随机、y 按 scattered 散在区内（首现即铺满）或藏在屏顶
    /// 之上（循环补滴），尺寸／速度系数／表情 key 各随机。
    private static func makeRainDrop(in size: CGSize, scattered: Bool) -> RainDrop {
        let dropSize = CGFloat.random(in: rainDropMinSize...rainDropMaxSize)
        let y: CGFloat
        if scattered {
            y = CGFloat.random(in: 0...max(0, size.height - dropSize))
        } else {
            y = -dropSize - CGFloat.random(in: 0...60)
        }
        return RainDrop(
            x: CGFloat.random(in: dropSize / 2...max(dropSize / 2, size.width - dropSize / 2)),
            y: y,
            size: dropSize,
            fallFactor: CGFloat.random(in: rainFallFactorRange),
            key: BearyEmoteKeys.bearFaces.randomElement() ?? "happy"
        )
    }

    /// 启动表情雨（尺寸变了或减弱动效翻转后才重起；减弱动效开启时只静止
    /// 散布、不启动 displayLink 与重力更新，与旧漂移 H7 同款；页面不在
    /// 窗里时不启动，见 viewDidAppear）。
    private func startRainIfNeeded() {
        let zoneSize = rainZone.bounds.size
        guard zoneSize.width > 0, zoneSize.height > 0, !rainViews.isEmpty, view.window != nil else { return }
        if UIAccessibility.isReduceMotionEnabled {
            stopRainMotion()
            return
        }
        guard rainDisplayLink == nil else { return }
        rainLastTime = nil
        if rainMotion.isDeviceMotionAvailable {
            rainMotion.deviceMotionUpdateInterval = 1.0 / 40.0
            rainMotion.startDeviceMotionUpdates()
        }
        let link = CADisplayLink(target: self, selector: #selector(rainStep(_:)))
        link.preferredFramesPerSecond = 30
        link.add(to: .main, forMode: .common)
        rainDisplayLink = link
    }

    /// 停掉雨的动画与重力更新（减弱动效／退后台／页面消失时调）。
    private func stopRainMotion() {
        rainDisplayLink?.invalidate()
        rainDisplayLink = nil
        rainLastTime = nil
        if rainMotion.isDeviceMotionActive {
            rainMotion.stopDeviceMotionUpdates()
        }
    }

    /// 前后台／减弱动效切换时重起或停雨（节日壁纸驱动同款：退后台停，
    /// 回来重起；减弱动效翻转时走布局重布，见 layoutRain 的守卫）。
    @objc private func rainAppStateChanged(_ notification: Notification) {
        switch notification.name {
        case UIApplication.didBecomeActiveNotification:
            startRainIfNeeded()
        case UIApplication.willResignActiveNotification:
            stopRainMotion()
        case UIAccessibility.reduceMotionStatusDidChangeNotification:
            view.setNeedsLayout()
        default:
            break
        }
    }

    /// 雨滴逐帧推进：重力读数 → 屏坐标（节日景深壁纸同款换算：竖屏默认
    /// x 取 gravity.x、y 取 -gravity.y；横屏按方向换算；竖直时机身重力
    /// 约 (0, -1, 0)，屏坐标重力约 (0, 1)，即指向屏下方）。倾斜先指数
    /// 平滑再进位置，抖动不直接进画面。下落速度跟着倾斜微微变，横向
    /// 漂移跟倾斜走；落到底的回屏顶、换一张脸、换个速度；横向出界的
    /// 从另一边进来，滴数不变、雨不断。
    @objc private func rainStep(_ link: CADisplayLink) {
        let zoneSize = rainZone.bounds.size
        guard zoneSize.width > 0, zoneSize.height > 0, !rainViews.isEmpty else { return }
        let dt = min(0.075, max(0, link.timestamp - (rainLastTime ?? link.timestamp)))
        rainLastTime = link.timestamp
        guard dt > 0 else { return }
        if let gravity = rainMotion.deviceMotion?.gravity,
           let orientation = view.window?.windowScene?.interfaceOrientation {
            let screenGravity: CGPoint
            switch orientation {
            case .landscapeLeft: screenGravity = CGPoint(x: -gravity.y, y: -gravity.x)
            case .landscapeRight: screenGravity = CGPoint(x: gravity.y, y: gravity.x)
            case .portraitUpsideDown: screenGravity = CGPoint(x: -gravity.x, y: gravity.y)
            default: screenGravity = CGPoint(x: gravity.x, y: -gravity.y)
            }
            let rate = CGFloat(1 - exp(-dt * 8))
            rainTilt.x += (screenGravity.x - rainTilt.x) * rate
            rainTilt.y += (screenGravity.y - rainTilt.y) * rate
        }
        let fallSpeed = Self.rainFallSpeed * (1 + Self.rainTiltSpeedGain * (rainTilt.y - 1))
        let driftSpeed = rainTilt.x * Self.rainMaxDriftSpeed
        let dark = traitCollection.userInterfaceStyle == .dark
        for index in rainViews.indices where !rainViews[index].isHidden {
            var drop = rainDrops[index]
            drop.y += fallSpeed * drop.fallFactor * CGFloat(dt)
            drop.x += driftSpeed * CGFloat(dt)
            if drop.x < -drop.size / 2 {
                drop.x += zoneSize.width + drop.size
            } else if drop.x > zoneSize.width + drop.size / 2 {
                drop.x -= zoneSize.width + drop.size
            }
            if drop.y > zoneSize.height {
                drop = Self.makeRainDrop(in: zoneSize, scattered: false)
                rainDrops[index] = drop
                rainViews[index].image = Self.rainImage(for: drop.key, dark: dark)
                rainViews[index].bounds = CGRect(x: 0, y: 0, width: drop.size, height: drop.size)
            } else {
                rainDrops[index] = drop
            }
            rainViews[index].center = CGPoint(x: drop.x, y: drop.y + drop.size / 2)
        }
    }

    /// 深浅切换时雨滴图换深色／浅色版（key 不变，只换图）。
    private func refreshRainImages() {
        let dark = traitCollection.userInterfaceStyle == .dark
        for index in rainViews.indices where !rainViews[index].isHidden {
            rainViews[index].image = Self.rainImage(for: rainDrops[index].key, dark: dark)
        }
    }

    /// 雨滴图入口：[mood:] 那套手绘熊脸资产（浅色 emote_<key>／深色
    /// emote_<key>_dark），深色缺失时返回 nil（该滴空白，不冒充浅色版）。
    private static func rainImage(for key: String, dark: Bool) -> UIImage? {
        BearyEmoteImages.image(for: key, dark: dark)
    }


    // MARK: - 登录入口

    @objc private func emailButtonTapped() {
        let vc = BearyEmailLoginViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全站返回手势补齐：邮箱登录页此前只有右上 × 关闭钮、没有左边缘右滑；
        // 改走 EdgeDismiss（slide 右滑入 + 跟手 dismiss；关闭即 onCancelled
        // 原路 dismiss，无副作用）。开拖即收键盘（键盘在独立窗口里不会跟
        // 视图走，原生返回手势同款是键盘随页收起）。
        let emailLoginEdgeDismiss = BearyEdgeDismissController()
        emailLoginEdgeDismiss.shouldAllowInteractiveDismiss = { [weak vc] in
            vc?.view.endEditing(true)
            return true
        }
        emailLoginEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = emailLoginEdgeDismiss
        self.emailLoginEdgeDismiss = emailLoginEdgeDismiss
        vc.onLoggedIn = { [weak self] text in
            guard let strongSelf = self else { return }
            strongSelf.loggedInIsNew = vc.loggedInIsNew
            // 邮箱页是欢迎页 present 出来的：容器对欢迎页直接 dismiss 只会
            // 关掉邮箱页这一层——UIKit 的 dismiss 关的是被自己 present 的那
            // 层，欢迎页本身收不掉，demo 登录后就停在登录页。登录成功先让
            // 邮箱页自己收掉（无动画），收掉后再把 onLoggedIn 交给容器，
            // 容器关欢迎页时上面已无遮盖，整条链路一次收干净。
            vc.dismiss(animated: false) {
                strongSelf.onLoggedIn?(text)
            }
        }
        vc.onCancelled = { [weak vc] in
            vc?.dismiss(animated: BearyMotion.animated(true))
        }
        present(vc, animated: BearyMotion.animated(true))
    }

    @objc private func googleButtonTapped() {
        guard !isGoogleSigningIn else { return }
        guard BearyGoogleSignIn.isConfigured else {
            BearyToast.show(in: view, message: NSLocalizedString("login.welcome.google_coming_soon", comment: ""))
            return
        }
        isGoogleSigningIn = true
        googleButton.isEnabled = false
        BearyGoogleSignIn.signIn(from: self) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                switch result {
                case .success(let token):
                    strongSelf.googleLogin(idToken: token.idToken, fullName: token.fullName)
                case .failure(.cancelled):
                    strongSelf.isGoogleSigningIn = false
                    strongSelf.googleButton.isEnabled = true
                case .failure(.notConfigured):
                    strongSelf.isGoogleSigningIn = false
                    strongSelf.googleButton.isEnabled = true
                    BearyToast.show(in: strongSelf.view, message: NSLocalizedString("login.welcome.google_coming_soon", comment: ""))
                case .failure(.failed):
                    strongSelf.isGoogleSigningIn = false
                    strongSelf.googleButton.isEnabled = true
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
                strongSelf.googleButton.isEnabled = true
                switch result {
                case .success(let resp):
                    if resp.ok == true {
                        strongSelf.loggedInIsNew = resp.isNew ?? false
                        BearySoundPlayer.play(.loginChime)
                        strongSelf.onLoggedIn?(nil)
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

    /// 文案「继续即代表你同意《用户协议》和《隐私政策》」，两个协议名是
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
        legalLabel.font = BearyDynamicType.captionFont()
        legalLabel.adjustsFontForContentSizeCategory = true
        legalLabel.textColor = BearyColors.gray
        // 协议链接灰色无下划线（token :142；预览 v3 法律行纯文本无下划线）。
        legalLabel.linkTextAttributes = [
            .foregroundColor: BearyColors.gray,
        ]
        let fullText = NSLocalizedString("login.welcome.legal", comment: "")
        let attributed = NSMutableAttributedString(string: fullText, attributes: [
            .font: BearyDynamicType.captionFont(),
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
        guard !isAppleSigningIn else { return }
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
        appleButton.isEnabled = false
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
                strongSelf.appleButton.isEnabled = true
                switch result {
                case .success(let resp):
                    if resp.ok == true {
                        strongSelf.loggedInIsNew = resp.isNew ?? false
                        BearySoundPlayer.play(.loginChime)
                        strongSelf.onLoggedIn?(nil)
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
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken,
              let identityToken = String(data: tokenData, encoding: .utf8),
              let nonce = appleNonce else {
            isAppleSigningIn = false
            appleButton.isEnabled = true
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
        isAppleSigningIn = false
        appleButton.isEnabled = true
        // 用户在系统授权框里点了取消：静默，不弹失败提示。
        if (error as? ASAuthorizationError)?.code == .canceled { return }
        showAppleError(NSLocalizedString("login.welcome.apple_failed", comment: ""))
    }
}

extension BearyWelcomeViewController: ASAuthorizationControllerPresentationContextProviding {
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        return view.window ?? UIWindow()
    }
}
