import UIKit
import AuthenticationServices
import CoreMotion
import CryptoKit

/// 登录改版（2026-11-26 Li 定，Luma 式，预览 v3）：欢迎页＋底部登录卡。
///
/// 全屏容器：上方是一张可上滑的欢迎卡片（32 只熊脸表情从屏顶像下雨一样落下＋beary 横版
/// logo＋底部橙色拖钮＋抓手），卡片下方是登录区（「把日子留在这里。」＋邮箱登录黑钮
/// ＋官方 Apple 钮（加宽）／Google／Passkey 两枚胶囊＋「以游客身份继续」小字链接＋法律行）。
/// 表情雨用现有的熊脸表情图（[mood:] 那套手绘熊脸资产，不新画），从屏顶落下循环不断，
/// 密度约四分之一屏；手机倾斜时雨横向漂移、下落速度微微变（CoreMotion 重力感应）；
/// 雨只落在登录卡后面，不盖按钮；卡片可以经过左上角取消钮下方（钮浮在上面）。
/// 卡片与登录区靠微明度区分（卡片白 bg、登录区 surface1，预览 v3 实测）。
/// 拖钮按住拖动时卡片跟手 1:1 上滑，松开后吸附到最近一端（全开／全收），
/// 吸附 0.8s cubic-bezier(.22,.9,.3,1)、带甩动速度；收起后拖钮淡出、抓手淡入，
/// 点按抓手或下拖可把卡片放回来。
///
/// 容器契约与旧 BearyLoginViewController 相同：onLoggedIn／onCancelled／
/// onGuestMode 三个回调＋loggedInIsNew 标志，本页不自己 dismiss。
/// 邮箱登录走 BearyEmailLoginViewController（单独一页，本页 present）；
/// Apple／Google／Passkey 登录都在本页直做（Passkey 走平台验证器；Google 走 GoogleSignIn SDK＋服务端验签）
/// （#2061 排队尾），按钮先给「即将推出」提示；手机号登录不做（Li 定）。
final class BearyWelcomeViewController: UIViewController {

    // MARK: - 容器契约

    var onLoggedIn: ((String?) -> Void)?
    var onCancelled: (() -> Void)?
    var onGuestMode: (() -> Void)?
    var loggedInIsNew = false

    /// 左边缘右滑返回控制器强持有（transitioningDelegate 弱引用，present 期间
    /// 必须活着；由 BearyLoginSheet.make() 接线，见该文件）。
    var edgeDismissController: BearyEdgeDismissController?

    /// 邮箱登录页的 EdgeDismiss 强持有（见 emailButtonTapped；邮箱页由本页
    /// 直 present，只此一处。transitioningDelegate 弱引用，present 期间
    /// 必须活着）。
    private var emailLoginEdgeDismiss: BearyEdgeDismissController?

    // MARK: - 视图

    /// 登录区（卡片之下，卡片上滑后露出）。
    private let loginSection = UIView()
    private let loginStack = UIStackView()
    private let loginTitleLabel = UILabel()
    private let emailButton = BearyHit44Button()
    private let socialRow = UIStackView()
    /// Apple 登录钮（官方 ASAuthorizationAppleIDButton，见 installAppleButton）：
    /// 样式随深浅模式重建（浅色黑／深色白），故用 var。
    private var appleButton: ASAuthorizationAppleIDButton!
    private let googleButton = BearyHit44Button()
    private let passkeyButton = BearyHit44Button()
    /// 游客入口：三枚胶囊下面的小字链接（2026-12-01 Li 定：右下角改 Passkey 后游客挪到这里）。
    private let guestLinkButton = UIButton(type: .custom)
    private let legalLabel = UITextView()
    private let grabberButton = UIButton()
    /// 取消钮（仅已有登录会话时显示，见 buildCancelButton）。
    private let cancelButton = BearyButton.closeButton()

    /// 欢迎卡片（全屏，top 约束随拖动上滑；底圆角 30＋阴影，预览 v3）。
    private let cardView = UIView()
    /// 表情雨区（铺满整卡，裁剪；熊脸表情在里面从屏顶落下）。
    /// #2928 的顶部 48 禁区已拆掉（Li 2026-11-30 定：卡片可以经过取消钮下方，
    /// 钮浮在上面、雨从下面落过是正常的，不用绕开）。
    private let rainZone = UIView()
    /// 底部淡出渐变（雨滴在 logo 区上方淡出，预览 welcome-content 的渐变）。
    private let bottomFadeView = UIView()
    private var bottomFadeLayer: CAGradientLayer?
    /// 屏顶淡出渐变（第 19 项：漂移终点把卡推出区外、顶部只有硬裁剪没有淡出，
    /// 抬起态下卡片从屏顶生切、只剩日期残边；与底部淡出同款渐变，方向相反；
    /// 固定在屏顶、不跟卡走，见 buildScreenTopFade）。
    private let screenTopFadeView = UIView()
    private var screenTopFadeLayer: CAGradientLayer?
    /// 贴底内容组：wordmark＋拖钮＋抓手（预览 welcome-content，贴底 24；
    /// 2026-12-01 Li 定去掉「日子值得记得」大标题标语）。
    private let bottomStack = UIStackView()
    private let logoImageView = UIImageView()
    private let dragButton = BearyHit44Button()
    private var dragGradientLayer: CAGradientLayer?

    // MARK: - 卡片拖动状态

    private var cardTopConstraint: NSLayoutConstraint!
    /// C7（完整复查）：821 断点——仅 iPad 且宽 ≥821 时登录列与日记条 600 居中（反馈页同款）；600 上限只在宽屏激活。
    private var loginWidthCap: NSLayoutConstraint?
    private var diaryStripWidthCap: NSLayoutConstraint?
    private var welcomeColumnIsWide = false
    /// 卡片已上滑距离（0 = 全盖住登录区，maxLift = 收起态卡高 556 对应的上滑量）。
    private var cardLift: CGFloat = 0
    /// 卡片最大上滑距离（预览 v3 收起高 556：874−556＝318；按屏高算，收起高恒 556）。
    private var maxLift: CGFloat = 0
    private var panStartLift: CGFloat = 0

    // MARK: - 表情雨（32 只熊脸从屏顶落下，循环不断，替掉已砍的广场飘卡）

    /// 表情雨（2026-12-07 Li 定）：不用静态假卡，现有的熊脸表情从屏顶
    /// 像下雨一样落下来。雨只落在登录卡后面——rainZone 在 bottomStack／
    /// 底部淡出之下，雨经过 logo 区时被淡出盖住，不盖按钮、不挡登录卡；
    /// 登录区（卡片之下）本来就不在雨区里。减弱动效开启时不飘，雨滴静止
    /// 散在区里（与旧漂移 H7 同款）。性能：UIImageView 池复用、同时在屏
    /// 的数量按面积算（约四分之一屏），不每帧建 view、不加模糊；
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
    /// 卡片底圆角（登录卡顶边交界处与弹窗／模块区同口径 38；原预览 .welcome-card 底 30）。
    private static let cardBottomRadius: CGFloat = 38
    /// 吸附时长（预览收起过渡 .8s）。
    private static let snapDuration: TimeInterval = 0.8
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

    // MARK: - Passkey 登录状态

    private var isPasskeySigningIn = false
    private var passkeyLoginTask: URLSessionDataTask?
    /// 注销冷静期暂存的断言（确认后带 confirm_cancel=true 再调一次，与 Apple 同款）。
    private var pendingPasskeyAssertion: PasskeyLoginAssertion?

    // MARK: - Apple 登录状态（旧 BearyLoginViewController 原样搬来）

    private var isAppleSigningIn = false
    private var appleNonce: String?
    private var appleLoginTask: URLSessionDataTask?
    private var pendingAppleCredential: (token: String, nonce: String, fullName: String?, email: String?)?
    private var legalTextEdgeDismiss: BearyEdgeDismissController?

    // MARK: - Google 登录状态（#2061：接线自旧登录页移植，按钮已在本页）

    private var isGoogleSigningIn = false
    private var googleLoginTask: URLSessionDataTask?
    private var pendingGoogleCredential: (idToken: String, fullName: String?)?

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        // 微明度区分（预览 v3 实测）：卡片白 bg、登录区 surface1（浅 #F5F5F5≈#FAFAFA）。
        view.backgroundColor = BearyColors.surface1
        buildLoginSection()
        buildCard()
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
        // 收起态卡高恒 556：最大上滑量＝屏高−556（874 屏上为 318）；卡片已抬起时按新高度夹住。
        let lift = max(0, view.bounds.height - 556)
        if lift != maxLift {
            maxLift = lift
            if cardLift > maxLift {
                cardLift = maxLift
                cardTopConstraint.constant = -cardLift
            }
        }
        // C7：821 断点——仅 iPad 且宽 ≥821 时登录列与日记条 600 居中，状态不变不开关，避免布局循环（反馈页同款）。
        let wide = BearyDesktop.isWide(view.bounds.width)
        if wide != welcomeColumnIsWide {
            welcomeColumnIsWide = wide
            loginWidthCap?.isActive = wide
            diaryStripWidthCap?.isActive = wide
        }
        layoutRain()
        startRainIfNeeded()
        // 登录钮 single 12（unslop 02／21／22，与 BearyButton 三款同口径）；
        // Apple 钮的圆角走它自己的 cornerRadius 属性（installAppleButton 里设），不在这里改。
        // 拖钮是 52 圆钮、抓手是 5 高细条，两者半高圆角是自身形态（lint 口径：
        // 写 height/2 表达式，不写字面量），不动。
        for button in [emailButton, googleButton, passkeyButton] {
            button.layer.cornerRadius = BearyCorners.single
        }
        dragButton.layer.cornerRadius = dragButton.bounds.height / 2
        grabberButton.layer.cornerRadius = grabberButton.bounds.height / 2
        dragGradientLayer?.frame = dragButton.bounds
        dragGradientLayer?.cornerRadius = dragButton.bounds.height / 2
        bottomFadeLayer?.frame = bottomFadeView.bounds
        screenTopFadeLayer?.frame = screenTopFadeView.bounds
    }

    // MARK: - 登录区

    private func buildLoginSection() {
        loginSection.translatesAutoresizingMaskIntoConstraints = false
        loginSection.backgroundColor = BearyColors.surface1
        view.addSubview(loginSection)

        loginStack.translatesAutoresizingMaskIntoConstraints = false
        loginStack.axis = .vertical
        loginStack.alignment = .fill
        // 纵向节奏拉开（Li 2026-11-30：四个登录钮别挤在一起）：列内基准间距 xl。
        loginStack.spacing = BearySpace.xl
        loginSection.addSubview(loginStack)

        loginTitleLabel.text = NSLocalizedString("login.welcome.login_title", comment: "")
        loginTitleLabel.font = BearyDynamicType.smallBodyFont()
        loginTitleLabel.textColor = BearyColors.gray
        loginTitleLabel.textAlignment = .center
        loginTitleLabel.numberOfLines = 0
        loginStack.addArrangedSubview(loginTitleLabel)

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

        // Apple 官方钮（加宽）＋Google／Passkey 两枚胶囊：一行三钮，图标 24 居中。
        socialRow.translatesAutoresizingMaskIntoConstraints = false
        socialRow.axis = .horizontal
        socialRow.alignment = .fill
        socialRow.distribution = .fill
        socialRow.spacing = BearySpace.md
        loginStack.addArrangedSubview(socialRow)

        // Apple：官方 ASAuthorizationAppleIDButton（C1 拒审修，2026-12-05 Li 定改）——
        // 自绘 logo-only 胶囊＋SF Symbol apple.logo、无文字、三枚等宽单枚约 111pt，
        // 低于 HIG 140pt 下限；预览 v3 的 logo-only 定版随之作废。官方钮自带
        // logo＋文字（按系统语言本地化），见 installAppleButton。
        installAppleButton()

        // Google：官方品牌资产（Google「G」标志，官方 SVG 转 PNG，
        // 见 icon_google.imageset；不是手绘）。
        googleButton.translatesAutoresizingMaskIntoConstraints = false
        googleButton.backgroundColor = BearyColors.surface2
        googleButton.bearyAddPressFeedback()
        googleButton.accessibilityLabel = NSLocalizedString("login.welcome.google", comment: "")
        let googleIcon = UIImageView(image: UIImage(named: "icon_google"))
        googleIcon.translatesAutoresizingMaskIntoConstraints = false
        googleIcon.contentMode = .scaleAspectFit
        googleIcon.isUserInteractionEnabled = false
        googleButton.addSubview(googleIcon)
        NSLayoutConstraint.activate([
            googleIcon.centerXAnchor.constraint(equalTo: googleButton.centerXAnchor),
            googleIcon.centerYAnchor.constraint(equalTo: googleButton.centerYAnchor),
            googleIcon.widthAnchor.constraint(equalToConstant: 24),
            googleIcon.heightAnchor.constraint(equalToConstant: 24),
            googleButton.heightAnchor.constraint(equalToConstant: 58),
        ])
        googleButton.addTarget(self, action: #selector(googleButtonTapped), for: .touchUpInside)
        socialRow.addArrangedSubview(googleButton)

        // Passkey：手绘包 icon_key（官方图标，不自绘；2026-12-01 Li 定右下角改 Passkey）。
        passkeyButton.translatesAutoresizingMaskIntoConstraints = false
        passkeyButton.backgroundColor = BearyColors.surface2
        passkeyButton.bearyAddPressFeedback()
        passkeyButton.accessibilityLabel = NSLocalizedString("login.welcome.passkey", comment: "")
        let passkeyIcon = UIImageView(image: BearyIconImages.image(named: "icon_key", pointSize: 24))
        passkeyIcon.translatesAutoresizingMaskIntoConstraints = false
        passkeyIcon.tintColor = BearyColors.ink
        passkeyIcon.contentMode = .scaleAspectFit
        passkeyIcon.isUserInteractionEnabled = false
        passkeyButton.addSubview(passkeyIcon)
        NSLayoutConstraint.activate([
            passkeyIcon.centerXAnchor.constraint(equalTo: passkeyButton.centerXAnchor),
            passkeyIcon.centerYAnchor.constraint(equalTo: passkeyButton.centerYAnchor),
            passkeyIcon.widthAnchor.constraint(equalToConstant: 24),
            passkeyIcon.heightAnchor.constraint(equalToConstant: 24),
            passkeyButton.heightAnchor.constraint(equalToConstant: 58),
        ])
        passkeyButton.addTarget(self, action: #selector(passkeyButtonTapped), for: .touchUpInside)
        socialRow.addArrangedSubview(passkeyButton)
        // 两枚胶囊等宽（Google 与 Passkey 同款）；Apple 钮占行宽 44%，见 installAppleButton。
        googleButton.widthAnchor.constraint(equalTo: passkeyButton.widthAnchor).isActive = true

        // 游客入口：社交行下面的小字链接（点按即游客态，与旧游客钮同一回调）。
        guestLinkButton.translatesAutoresizingMaskIntoConstraints = false
        guestLinkButton.setTitle(NSLocalizedString("login.welcome.guest_continue", comment: ""), for: .normal)
        guestLinkButton.setTitleColor(BearyColors.gray, for: .normal)
        guestLinkButton.titleLabel?.font = BearyDynamicType.captionFont()
        guestLinkButton.accessibilityLabel = NSLocalizedString("login.welcome.guest_continue", comment: "")
        guestLinkButton.addTarget(self, action: #selector(guestButtonTapped), for: .touchUpInside)
        loginStack.addArrangedSubview(guestLinkButton)

        configureLegalLine()
        loginStack.addArrangedSubview(legalLabel)

        // 标语到邮箱钮 24、图标行到游客链接 20、链接到法律行 20（纵向节奏拉开）。
        loginStack.setCustomSpacing(BearySpace.xxl, after: loginTitleLabel)
        loginStack.setCustomSpacing(BearySpace.xl, after: socialRow)

        // C7：iPad 600 居中（反馈页同款；600 上限只在宽屏激活，见 viewDidLayoutSubviews）。
        // 列宽用 999 等式销钉（不用 required：宽屏上 required 等式会与 required 的 600 上限打架；
        // 999 在 iPhone 上仍稳胜内容固有宽，宽屏时上限优先、列宽 600 居中不变）。
        let loginLeading = loginStack.leadingAnchor.constraint(equalTo: loginSection.leadingAnchor, constant: BearySpace.lg)
        loginLeading.priority = UILayoutPriority(999)
        let loginTrailing = loginStack.trailingAnchor.constraint(equalTo: loginSection.trailingAnchor, constant: -BearySpace.lg)
        loginTrailing.priority = UILayoutPriority(999)
        loginWidthCap = loginStack.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        loginWidthCap?.isActive = false
        NSLayoutConstraint.activate([
            loginSection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            loginSection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            loginSection.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            loginStack.topAnchor.constraint(equalTo: loginSection.topAnchor, constant: 24),
            loginStack.centerXAnchor.constraint(equalTo: loginSection.centerXAnchor),
            loginLeading,
            loginTrailing,
            loginStack.bottomAnchor.constraint(equalTo: loginSection.safeAreaLayoutGuide.bottomAnchor, constant: -8),

        ])
    }

    /// Apple 登录钮（C1 拒审修，2026-12-05 Li 定改；预览 v3 的 logo-only 定版作废）：
    /// 官方 ASAuthorizationAppleIDButton，自带 logo＋文字（按系统语言本地化）。
    /// 样式随深浅模式走，与邮箱黑钮的 ink 同款——浅色黑、深色白（.black 在深色
    /// surface1 #18181C 上几乎看不出钮界，故深色改 .white）；style 只在初始化时定，
    /// 深浅切换时重建本钮（traitCollectionDidChange）。
    /// 宽占社交行 44%（390 屏约 158pt、360 屏约 144pt，320 屏下限 140pt 兜底，
    /// 恒 ≥ HIG 140pt 下限）；与 Google／Passkey 同高 58，prominence 不小于竞品钮。
    /// 圆角 single 12（与登录钮同口径，走钮自己的 cornerRadius 属性，不走 layer）。
    private func installAppleButton() {
        if let old = appleButton {
            old.removeFromSuperview()
        }
        let style: ASAuthorizationAppleIDButton.Style =
            traitCollection.userInterfaceStyle == .dark ? .white : .black
        let button = ASAuthorizationAppleIDButton(authorizationButtonType: .signIn, authorizationButtonStyle: style)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.cornerRadius = BearyCorners.single
        // 官方钮自带一条 required 宽约束（2019 beta 遗留，见 q42 实录），先停掉
        // 再加自己的，否则与 44% 约束打架；现行 iOS 上该约束一般已不存在，本循环只是防守。
        for constraint in button.constraints where constraint.firstAttribute == .width {
            constraint.isActive = false
        }
        button.addTarget(self, action: #selector(appleLoginTapped), for: .touchUpInside)
        socialRow.insertArrangedSubview(button, at: 0)
        let appleWidth = button.widthAnchor.constraint(equalTo: socialRow.widthAnchor, multiplier: 0.44)
        appleWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            appleWidth,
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

    // MARK: - 欢迎卡片

    private func buildCard() {
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.backgroundColor = BearyColors.bg
        // 底圆角 38＋阴影（登录卡顶边交界处与弹窗／模块区同口径；只圆底角，阴影随卡片走）。
        cardView.layer.cornerRadius = Self.cardBottomRadius
        cardView.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        cardView.layer.shadowColor = UIColor.black.cgColor
        cardView.layer.shadowOpacity = 0.12
        cardView.layer.shadowRadius = 40
        cardView.layer.shadowOffset = CGSize(width: 0, height: 12)
        view.addSubview(cardView)
        cardTopConstraint = cardView.topAnchor.constraint(equalTo: view.topAnchor)
        NSLayoutConstraint.activate([
            cardTopConstraint,
            cardView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            cardView.heightAnchor.constraint(equalTo: view.heightAnchor),
        ])

        // 表情雨区（铺满整卡，裁剪；预览 float-zone）。
        // #2928 的顶部 48 禁区已拆掉（见 rainZone 声明处注释）。
        rainZone.translatesAutoresizingMaskIntoConstraints = false
        rainZone.clipsToBounds = true
        // 与卡片同口径底圆角：雨滴不裁剪会画进圆角切口，只圆底角。
        rainZone.layer.cornerRadius = Self.cardBottomRadius
        rainZone.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        cardView.addSubview(rainZone)
        NSLayoutConstraint.activate([
            rainZone.topAnchor.constraint(equalTo: cardView.topAnchor),
            rainZone.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            rainZone.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            rainZone.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
        ])
        // 雨区初始留空：雨滴在 layoutRain 里按面积建池、散布（不放灰线占位）。

        // 底部淡出渐变（雨滴在 logo 区上方淡出；预览 welcome-content 的渐变，
        // 底部 88% 实色、顶部 12% 淡出；top 约束在 bottomStack 建好后补，见本方法末尾）。
        bottomFadeView.translatesAutoresizingMaskIntoConstraints = false
        bottomFadeView.isUserInteractionEnabled = false
        // 与卡片同口径底圆角＋裁剪：渐变层不裁剪会把白底画进圆角切口，
        // 交界处看起来就是直角（截图实测边界全宽平直）；只圆底角。
        bottomFadeView.layer.cornerRadius = Self.cardBottomRadius
        bottomFadeView.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        bottomFadeView.clipsToBounds = true
        cardView.addSubview(bottomFadeView)
        let fade = CAGradientLayer()
        fade.colors = [
            BearyColors.bg.withAlphaComponent(0).cgColor,
            BearyColors.bg.withAlphaComponent(1).cgColor,
            BearyColors.bg.withAlphaComponent(1).cgColor,
        ]
        fade.locations = [0, 0.12, 1]
        fade.startPoint = CGPoint(x: 0.5, y: 0)
        fade.endPoint = CGPoint(x: 0.5, y: 1)
        bottomFadeView.layer.addSublayer(fade)
        bottomFadeLayer = fade
        NSLayoutConstraint.activate([
            bottomFadeView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            bottomFadeView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            bottomFadeView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
        ])

        // logo：贴底一组的第二项（unslop 02：logo 下移至拖钮下方，贴近登录区标语；
        // wordmark 宽 92 高约 33；2026-12-01 Li 定去掉大标题标语）。
        logoImageView.translatesAutoresizingMaskIntoConstraints = false
        logoImageView.image = UIImage(named: "LogoHorizontal")
        logoImageView.contentMode = .scaleAspectFit
        logoImageView.accessibilityLabel = "beary"

        // 橙色渐变拖钮（手绘包 icon_chevron_down，白字；预览 v3：52px、
        // #FF8A00→#FF5E3A 135° 对角渐变＋0 6px 18px rgba(255,94,58,.35) 阴影）。
        dragButton.translatesAutoresizingMaskIntoConstraints = false
        dragButton.backgroundColor = .clear
        dragButton.bearyAddPressFeedback()
        dragButton.accessibilityLabel = NSLocalizedString("login.welcome.drag_button", comment: "")
        dragButton.accessibilityHint = NSLocalizedString("login.welcome.drag_button_hint", comment: "")
        let gradient = CAGradientLayer()
        gradient.colors = [
            UIColor(red: 1.0, green: 138.0/255.0, blue: 0, alpha: 1).cgColor,
            UIColor(red: 1.0, green: 94.0/255.0, blue: 58.0/255.0, alpha: 1).cgColor,
        ]
        gradient.startPoint = CGPoint(x: 1, y: 0)
        gradient.endPoint = CGPoint(x: 0, y: 1)
        dragButton.layer.insertSublayer(gradient, at: 0)
        dragGradientLayer = gradient
        // 阴影要画出按钮外，masksToBounds 须关；渐变层自己带圆角（见 viewDidLayoutSubviews）。
        dragButton.layer.masksToBounds = false
        dragButton.layer.shadowColor = UIColor(red: 1.0, green: 94.0/255.0, blue: 58.0/255.0, alpha: 1).cgColor
        dragButton.layer.shadowOpacity = 0.35
        dragButton.layer.shadowRadius = 18
        dragButton.layer.shadowOffset = CGSize(width: 0, height: 6)
        // 下箭头：icon_chevron_down（白字下箭头，不是勾）。根因：本 image view
        // 漏了 translatesAutoresizingMaskIntoConstraints = false，居中约束被
        // autoresizing 约束顶掉，箭头钉在钮左上角、一半露在圆圈外；补上即居中。
        // 圆钮位置（unslop 02 后：贴底组改拖钮在上、logo 在下，贴底改 0，
        // 钮上移约 17pt；贴底 0＋抓手 5＋间距 sm＋logo 33＋间距 xl＋钮高 52，圆心约 782pt，
        // 不再是预览 v3 的 799pt）。
        let chevron = UIImageView(image: BearyIconImages.image(named: "icon_chevron_down", pointSize: 22))
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.tintColor = .white
        chevron.contentMode = .scaleAspectFit
        chevron.isUserInteractionEnabled = false
        dragButton.addSubview(chevron)
        NSLayoutConstraint.activate([
            chevron.centerXAnchor.constraint(equalTo: dragButton.centerXAnchor),
            chevron.centerYAnchor.constraint(equalTo: dragButton.centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 22),
            chevron.heightAnchor.constraint(equalToConstant: 22),
            dragButton.widthAnchor.constraint(equalToConstant: 52),
            dragButton.heightAnchor.constraint(equalToConstant: 52),
        ])
        // 点按走 tap 手势（须等拖动手势失败才触发，拖完松手不误触切换）。
        let dragPan = UIPanGestureRecognizer(target: self, action: #selector(cardPanChanged(_:)))
        dragButton.addGestureRecognizer(dragPan)
        let dragTap = UITapGestureRecognizer(target: self, action: #selector(dragButtonTapped))
        dragTap.require(toFail: dragPan)
        dragButton.addGestureRecognizer(dragTap)
        // 卡片空白处也能发起拖动（Li 2026-11-28 定）：与拖钮同一套 cardPanChanged。
        // 触摸落在卡片内控件（拖钮／抓手）上时不启动——它们自己有拖动手势；
        // 登录区按钮与取消钮不在卡片子树里，本来就碰不到。
        let cardPan = UIPanGestureRecognizer(target: self, action: #selector(cardPanChanged(_:)))
        cardPan.delegate = self
        cardView.addGestureRecognizer(cardPan)

        // 抓手：卡片收起后露在卡片底部边缘，点按或下拖把卡片放回来（预览 .grabber）。
        grabberButton.translatesAutoresizingMaskIntoConstraints = false
        grabberButton.backgroundColor = BearyColors.line
        grabberButton.alpha = 0
        grabberButton.accessibilityLabel = NSLocalizedString("login.welcome.grabber", comment: "")
        let grabberPan = UIPanGestureRecognizer(target: self, action: #selector(cardPanChanged(_:)))
        grabberButton.addGestureRecognizer(grabberPan)
        let grabberTap = UITapGestureRecognizer(target: self, action: #selector(grabberTapped))
        grabberTap.require(toFail: grabberPan)
        grabberButton.addGestureRecognizer(grabberTap)

        // 贴底一组：拖钮（20）wordmark（8）抓手，贴底 0（预览 welcome-content；
        // unslop 02：logo 下移至拖钮下方、贴近登录区标语，logo 与标语间距约 45pt；
        // 居中构图保留。抓手贴住卡片底边。2026-12-01 去掉标语后 logo 随贴底组下移，
        // 大致落到原来标题块的位置）。
        bottomStack.translatesAutoresizingMaskIntoConstraints = false
        bottomStack.axis = .vertical
        bottomStack.alignment = .center
        bottomStack.addArrangedSubview(dragButton)
        bottomStack.addArrangedSubview(logoImageView)
        bottomStack.addArrangedSubview(grabberButton)
        bottomStack.setCustomSpacing(BearySpace.xl, after: dragButton)
        bottomStack.setCustomSpacing(BearySpace.sm, after: logoImageView)
        cardView.addSubview(bottomStack)
        NSLayoutConstraint.activate([
            logoImageView.widthAnchor.constraint(equalToConstant: 92),
            logoImageView.heightAnchor.constraint(equalToConstant: 33),
            grabberButton.widthAnchor.constraint(equalToConstant: 36),
            grabberButton.heightAnchor.constraint(equalToConstant: 5),
            bottomStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 26),
            bottomStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -26),
            bottomStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
        ])
        // 淡出渐变从贴底组顶起（只在 logo 区上方淡出；-60 会让不透明区从 logo 上方约 29pt 处就开始，吃掉漂移卡底部的日期）。
        bottomFadeView.topAnchor.constraint(equalTo: bottomStack.topAnchor).isActive = true
    }

    /// 屏顶淡出渐变（雨滴从屏顶落进来时在这里化入，不生切；与底部淡出
    /// 同款渐变，方向相反——顶部实色、底部 12% 淡出，雨滴在屏顶约 80pt 内化掉；
    /// 抬起态下卡片从屏顶生切的问题也由它盖住）。
    /// 挂在 VC 的 view 上（不要挂 cardView 下，抬起时会跟着卡上移错位），压在
    /// cardView 之上、取消钮之下（buildCancelButton 后建，钮仍在最上层）；
    /// 不拦截触摸（卡片拖动手势在 cardView 上）。
    /// 本处固定在屏顶，处理抬起态下卡片从屏顶生切的问题。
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
    /// 挂在容器 view 上（不在卡片里）：卡片上滑后钮仍在左上角，不随卡片移走。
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

    // MARK: - 卡片拖动

    @objc private func cardPanChanged(_ gesture: UIPanGestureRecognizer) {
        guard maxLift > 0 else { return }
        let translation = gesture.translation(in: view)
        switch gesture.state {
        case .began:
            panStartLift = cardLift
            setDragButtonPressed(true)
        case .changed:
            cardLift = min(max(panStartLift - translation.y, 0), maxLift)
            applyCardLift()
        case .ended, .cancelled:
            setDragButtonPressed(false)
            // 松开后吸附到最近一端（拖过一半即全开，否则回落全盖），
            // 甩动速度带进吸附（fling），不要 initialSpringVelocity: 0 那种丢速度的写法。
            snapCard(to: cardLift > maxLift / 2 ? maxLift : 0, velocity: gesture.velocity(in: view).y)
        default:
            break
        }
    }

    private func applyCardLift() {
        cardTopConstraint.constant = -cardLift
        grabberButton.alpha = maxLift > 0 ? cardLift / maxLift : 0
        // 收起后拖钮淡出（预览 .down-btn opacity: 0）；抬起过程同步淡出。
        // 交互开关不在这里改（拖动中途关掉会取消进行中的手势），只在 snapCard 里改。
        dragButton.alpha = maxLift > 0 ? 1 - cardLift / maxLift : 1
        view.layoutIfNeeded()
    }

    /// 吸附到目标端（预览收起过渡 .8s cubic-bezier(.22,.9,.3,1)，平滑减速无回弹）。
    /// 甩动速度做 fling：顺着目标方向甩时按速度缩短时长（下限 0.2s），
    /// 逆向或无速度时按预览的 0.8s 走满；曲线始终是预览的 cubic-bezier。
    private func snapCard(to target: CGFloat, velocity: CGFloat = 0) {
        let startLift = cardLift
        cardLift = target
        let distance = abs(target - startLift)
        let towardSpeed: CGFloat = target > startLift ? -velocity : velocity
        let duration: TimeInterval
        if towardSpeed > 0, distance > 0 {
            duration = min(Self.snapDuration, max(0.2, TimeInterval(distance / towardSpeed)))
        } else {
            duration = Self.snapDuration
        }
        let animator = UIViewPropertyAnimator(
            duration: duration,
            timingParameters: UICubicTimingParameters(
                controlPoint1: CGPoint(x: 0.22, y: 0.9),
                controlPoint2: CGPoint(x: 0.3, y: 1.0)
            )
        )
        animator.addAnimations { [weak self] in
            guard let strongSelf = self else { return }
            strongSelf.cardTopConstraint.constant = -strongSelf.cardLift
            strongSelf.grabberButton.alpha = strongSelf.maxLift > 0 ? strongSelf.cardLift / strongSelf.maxLift : 0
            strongSelf.dragButton.alpha = strongSelf.maxLift > 0 ? 1 - strongSelf.cardLift / strongSelf.maxLift : 1
            strongSelf.view.layoutIfNeeded()
        }
        dragButton.isUserInteractionEnabled = target < maxLift
        animator.startAnimation()
    }

    /// 按住拖动时按钮缩小（按下态）；松开恢复。
    private func setDragButtonPressed(_ pressed: Bool) {
        UIView.animate(withDuration: BearyMotion.micro) { [weak self] in
            self?.dragButton.transform = pressed ? CGAffineTransform(scaleX: 0.93, y: 0.93) : .identity
        }
    }

    /// 点按拖钮（无拖动时）：在全盖／全开之间切换；读屏用户靠点按完成同一操作。
    @objc private func dragButtonTapped() {
        guard maxLift > 0 else { return }
        snapCard(to: cardLift > maxLift / 2 ? 0 : maxLift)
    }

    @objc private func grabberTapped() {
        snapCard(to: 0)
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
                    strongSelf.googleLogin(idToken: token.idToken, fullName: token.fullName, confirmCancel: false)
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

    /// Google 登录服务端请求：与 Apple 登录同一套会话／响应处理；成功走 onLoggedIn?(nil)＋loginChime，
    /// 注销冷静期复用确认流程（确认后用存下的凭证再调一次，confirm_cancel=true）。
    /// 失败走 toast（本页无输入框，无字段级错误可标）。
    private func googleLogin(idToken: String, fullName: String?, confirmCancel: Bool) {
        googleLoginTask = BearyAPI.shared.loginWithGoogle(
            idToken: idToken,
            fullName: fullName,
            dev: deviceSignals(),
            confirmCancel: confirmCancel
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.googleLoginTask = nil
                strongSelf.isGoogleSigningIn = false
                strongSelf.googleButton.isEnabled = true
                switch result {
                case .success(let resp):
                    if resp.pendingDelete == true {
                        if confirmCancel {
                            strongSelf.showGoogleError(NSLocalizedString("login.welcome.google_failed", comment: ""))
                        } else {
                            strongSelf.pendingGoogleCredential = (idToken: idToken, fullName: fullName)
                            strongSelf.presentGooglePendingDeleteConfirm(deleteAt: resp.deleteAt)
                        }
                    } else if resp.ok == true {
                        UserDefaults.standard.removeObject(forKey: "bearyPendingDeleteAt")
                        strongSelf.pendingGoogleCredential = nil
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

    /// Google 登录的注销冷静期确认：文案与 Apple 登录同款，确认后用存下的凭证再调一次 googleLogin（confirm_cancel=true）。
    private func presentGooglePendingDeleteConfirm(deleteAt: Int?) {
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("login.welcome.pending_delete_title", comment: ""), message: pendingDeleteMessage(deleteAt: deleteAt), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("login.welcome.pending_delete_cancel", comment: ""), style: .cancel),
            BearyConfirmSheet.Action(title: NSLocalizedString("login.welcome.pending_delete_continue", comment: ""), style: .default) { [weak self] in
                guard let strongSelf = self, let cred = strongSelf.pendingGoogleCredential else { return }
                strongSelf.isGoogleSigningIn = true
                strongSelf.googleButton.isEnabled = false
                strongSelf.googleLogin(idToken: cred.idToken, fullName: cred.fullName, confirmCancel: true)
            },
        ])
    }

    @objc private func guestButtonTapped() {
        onGuestMode?()
    }

    // MARK: - Passkey 登录（平台验证器，RP teddyhn.com；服务端 2026-12-01 已上线）

    /// Passkey 登录入口：先取 login-options（可发现凭证），再弹系统验证框。
    /// 用户取消静默；其他失败走 toast，不闪退、不卡住。
    @objc private func passkeyButtonTapped() {
        guard !isPasskeySigningIn else { return }
        isPasskeySigningIn = true
        passkeyButton.isEnabled = false
        passkeyLoginTask = BearyAPI.shared.passkeyLoginOptions(email: nil) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                switch result {
                case .success(let resp):
                    guard let options = resp.options,
                          let challenge = options.challenge.flatMap({ Data(base64URLEncoded: $0) }) else {
                        strongSelf.finishPasskeySignIn()
                        strongSelf.showPasskeyError(NSLocalizedString("login.welcome.passkey_failed", comment: ""))
                        return
                    }
                    strongSelf.presentPasskeyAssertion(challenge: challenge, allowCredentials: options.allowCredentials ?? [])
                case .failure(.cancelled):
                    strongSelf.finishPasskeySignIn()
                case .failure(.server(let message, _)):
                    strongSelf.finishPasskeySignIn()
                    strongSelf.showPasskeyError(message)
                case .failure(.network):
                    strongSelf.finishPasskeySignIn()
                    strongSelf.showPasskeyError(NSLocalizedString("login.welcome.network_error", comment: ""))
                case .failure:
                    strongSelf.finishPasskeySignIn()
                    strongSelf.showPasskeyError(NSLocalizedString("login.welcome.passkey_failed", comment: ""))
                }
            }
        }
    }

    /// 系统验证框：可发现凭证登录（allowCredentials 为空时弹账号选择器）。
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

    /// 断言回包发给服务端验签；成功走 onLoggedIn?(nil)＋loginChime（与 Apple 同款）。
    private func passkeyLogin(assertion: PasskeyLoginAssertion, confirmCancel: Bool) {
        passkeyLoginTask = BearyAPI.shared.passkeyLogin(assertion: assertion, dev: deviceSignals(), confirmCancel: confirmCancel) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.passkeyLoginTask = nil
                switch result {
                case .success(let resp):
                    if resp.pendingDelete == true {
                        if confirmCancel {
                            strongSelf.finishPasskeySignIn()
                            strongSelf.showPasskeyError(NSLocalizedString("login.welcome.passkey_failed", comment: ""))
                        } else {
                            strongSelf.pendingPasskeyAssertion = assertion
                            strongSelf.presentPasskeyPendingDeleteConfirm(deleteAt: resp.deleteAt)
                        }
                    } else if resp.ok == true {
                        UserDefaults.standard.removeObject(forKey: "bearyPendingDeleteAt")
                        strongSelf.pendingPasskeyAssertion = nil
                        strongSelf.loggedInIsNew = resp.isNew ?? false
                        BearySoundPlayer.play(.loginChime)
                        strongSelf.finishPasskeySignIn()
                        strongSelf.onLoggedIn?(nil)
                    } else {
                        strongSelf.finishPasskeySignIn()
                        strongSelf.showPasskeyError(resp.message ?? resp.error ?? NSLocalizedString("login.welcome.passkey_failed", comment: ""))
                    }
                case .failure(.cancelled):
                    strongSelf.finishPasskeySignIn()
                case .failure(.server(let message, _)):
                    strongSelf.finishPasskeySignIn()
                    strongSelf.showPasskeyError(message)
                case .failure(.network):
                    strongSelf.finishPasskeySignIn()
                    strongSelf.showPasskeyError(NSLocalizedString("login.welcome.network_error", comment: ""))
                case .failure:
                    strongSelf.finishPasskeySignIn()
                    strongSelf.showPasskeyError(NSLocalizedString("login.welcome.passkey_failed", comment: ""))
                }
            }
        }
    }

    private func finishPasskeySignIn() {
        isPasskeySigningIn = false
        passkeyButton.isEnabled = true
    }

    private func showPasskeyError(_ message: String) {
        BearyHaptics.rejectionWarning()
        BearyToast.show(in: view, message: message)
    }

    /// Passkey 登录的注销冷静期确认：文案与 Apple 登录同款，确认后用存下的断言再调一次。
    private func presentPasskeyPendingDeleteConfirm(deleteAt: Int?) {
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("login.welcome.pending_delete_title", comment: ""), message: pendingDeleteMessage(deleteAt: deleteAt), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("login.welcome.pending_delete_cancel", comment: ""), style: .cancel),
            BearyConfirmSheet.Action(title: NSLocalizedString("login.welcome.pending_delete_continue", comment: ""), style: .default) { [weak self] in
                guard let strongSelf = self, let assertion = strongSelf.pendingPasskeyAssertion else { return }
                strongSelf.passkeyLogin(assertion: assertion, confirmCancel: true)
            },
        ])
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

    /// Apple 登录服务端请求：与验码同一套会话／响应处理；成功走 onLoggedIn?(nil)＋loginChime，
    /// 注销冷静期复用确认流程（确认后用存下的凭证再调一次，confirm_cancel=true）。
    /// 失败走 toast（本页无输入框，无字段级错误可标）。
    private func appleLogin(identityToken: String, nonce: String, fullName: String?, email: String?, confirmCancel: Bool) {
        appleLoginTask = BearyAPI.shared.appleLogin(
            identityToken: identityToken,
            nonce: nonce,
            fullName: fullName,
            email: email,
            dev: deviceSignals(),
            confirmCancel: confirmCancel
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.appleLoginTask = nil
                strongSelf.isAppleSigningIn = false
                strongSelf.appleButton.isEnabled = true
                switch result {
                case .success(let resp):
                    if resp.pendingDelete == true {
                        if confirmCancel {
                            strongSelf.showAppleError(NSLocalizedString("login.welcome.apple_failed", comment: ""))
                        } else {
                            strongSelf.pendingAppleCredential = (token: identityToken, nonce: nonce, fullName: fullName, email: email)
                            strongSelf.presentApplePendingDeleteConfirm(deleteAt: resp.deleteAt)
                        }
                    } else if resp.ok == true {
                        UserDefaults.standard.removeObject(forKey: "bearyPendingDeleteAt")
                        strongSelf.pendingAppleCredential = nil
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

    /// Apple 登录的注销冷静期确认：文案与邮箱登录同款（见 pendingDeleteMessage），
    /// 确认后用存下的凭证再调一次 appleLogin（confirm_cancel=true）。
    private func presentApplePendingDeleteConfirm(deleteAt: Int?) {
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("login.welcome.pending_delete_title", comment: ""), message: pendingDeleteMessage(deleteAt: deleteAt), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("login.welcome.pending_delete_cancel", comment: ""), style: .cancel),
            BearyConfirmSheet.Action(title: NSLocalizedString("login.welcome.pending_delete_continue", comment: ""), style: .default) { [weak self] in
                guard let strongSelf = self, let cred = strongSelf.pendingAppleCredential else { return }
                strongSelf.isAppleSigningIn = true
                strongSelf.appleButton.isEnabled = false
                strongSelf.appleLogin(identityToken: cred.token, nonce: cred.nonce, fullName: cred.fullName, email: cred.email, confirmCancel: true)
            },
        ])
    }

    /// 注销冷静期文案（网页端 lgDelCfm 同款口径）：邮箱登录与 Apple 登录共用。
    private func pendingDeleteMessage(deleteAt: Int?) -> String {
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        var message = NSLocalizedString("login.welcome.pending_delete_body", comment: "")
        if let deleteAt = deleteAt {
            let msPerMinute = 60 * 1000
            let msPerHour = 60 * msPerMinute
            let msPerDay = 24 * msPerHour
            let remainingMs = max(0, deleteAt - nowMs)
            let days = remainingMs / msPerDay
            let hours = (remainingMs % msPerDay) / msPerHour
            let minutes = (remainingMs % msPerHour) / msPerMinute
            var leftText = ""
            if remainingMs < msPerMinute {
                leftText = NSLocalizedString("login.welcome.pending_delete_less_than_minute", comment: "")
            } else {
                if days > 0 { leftText += String(format: NSLocalizedString("login.welcome.pending_delete_days", comment: ""), days) }
                if hours > 0 { leftText += String(format: NSLocalizedString("login.welcome.pending_delete_hours", comment: ""), hours) }
                leftText += String(format: NSLocalizedString("login.welcome.pending_delete_minutes", comment: ""), minutes)
            }
            let dateText = BearyLocalizedDate.shortDateTimeString(from: Date(timeIntervalSince1970: TimeInterval(deleteAt) / 1000.0))
            message = String(format: NSLocalizedString("login.welcome.pending_delete_body_with_date", comment: ""), leftText, dateText)
        }
        return message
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
        // Passkey 断言：平台验证器回包，组装后发给服务端验签。
        if let assertion = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion {
            guard let authenticatorData = assertion.rawAuthenticatorData,
                  let signature = assertion.signature else {
                finishPasskeySignIn()
                showPasskeyError(NSLocalizedString("login.welcome.passkey_failed", comment: ""))
                return
            }
            let clientDataJSON = assertion.rawClientDataJSON
            let loginAssertion = PasskeyLoginAssertion(
                id: assertion.credentialID.base64URLEncodedString(),
                rawId: assertion.credentialID.base64URLEncodedString(),
                authenticatorData: authenticatorData.base64URLEncodedString(),
                clientDataJSON: clientDataJSON.base64URLEncodedString(),
                signature: signature.base64URLEncodedString(),
                userHandle: assertion.userID?.base64URLEncodedString()
            )
            passkeyLogin(assertion: loginAssertion, confirmCancel: false)
            return
        }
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
        appleLogin(identityToken: identityToken, nonce: nonce, fullName: fullName, email: credential.email, confirmCancel: false)
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        // Passkey 在途时：用户取消静默，其他失败走 toast；Apple 状态不动。
        if isPasskeySigningIn {
            finishPasskeySignIn()
            if (error as? ASAuthorizationError)?.code == .canceled { return }
            showPasskeyError(NSLocalizedString("login.welcome.passkey_failed", comment: ""))
            return
        }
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

// MARK: - UIGestureRecognizerDelegate（卡片空白处拖动）

extension BearyWelcomeViewController: UIGestureRecognizerDelegate {
    /// 卡片空白处拖动只在触摸落在非控件区域时启动；落在拖钮／抓手上时
    /// 由它们自己的拖动手势处理，避免两套手势同时驱动 cardPanChanged。
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let point = gestureRecognizer.location(in: cardView)
        if let hit = cardView.hitTest(point, with: nil), hit is UIControl {
            return false
        }
        return true
    }
}
