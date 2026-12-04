import UIKit
import AuthenticationServices
import CryptoKit

/// 登录改版（2026-11-26 Li 定，Luma 式，预览 v3）：欢迎页＋底部登录卡。
///
/// 全屏容器：上方是一张可上滑的欢迎卡片（广场公开日记横向从右往左漂移＋beary 横版
/// logo＋底部橙色拖钮＋抓手），卡片下方是登录区（「把日子留在这里。」＋邮箱登录黑钮
/// ＋Apple／Google／Passkey 三枚等宽胶囊＋「以游客身份继续」小字链接＋法律行）。
/// 飘卡是真实日记卡的小尺寸形态（头像＋昵称＋日期＋正文＋配图，操作行整行不要、
/// 不可点），轨道纵向位置随机；卡片可以经过左上角取消钮下方（钮浮在上面）。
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
    private let appleButton = BearyHit44Button()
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
    /// 漂移区（铺满整卡，裁剪；广场公开日记在里面横向从右往左漂移）。
    /// #2928 的顶部 48 禁区已拆掉（Li 2026-11-30 定：卡片可以经过取消钮下方，
    /// 钮浮在上面、卡片从下面飘过是正常的，不用绕开）。
    private let driftZone = UIView()
    /// 底部淡出渐变（漂移卡片在 logo 区上方淡出，预览 welcome-content 的渐变）。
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

    // MARK: - 漂移（6 张卡横向从右往左匀速漂移，轨道纵向位置随机）

    /// 漂移轨道：每张卡一条横向轨道（纵向位置分数 0...1、卡宽、相位分数、
    /// 速度系数），建卡时随机生成一次、之后复用（旋转只重算点位，不重抽位置）。
    private struct DriftTrack {
        var yFraction: CGFloat
        var width: CGFloat
        var phaseFraction: CGFloat
        var speedFactor: CGFloat
    }
    private var driftTracks: [DriftTrack] = []
    /// 轨道数（与广场取数上限一致）。
    private static let driftTrackCount = 6
    /// 漂移速度（纵向旧值：900→−260 共 1160pt 用 26s，约 44.6pt/s；横向沿用同一速度）。
    private static let driftSpeed: CGFloat = 1160.0 / 26.0
    /// 漂移卡片圆角（预览 .card 14）。
    private static let driftCardRadius: CGFloat = 14
    /// 飘卡头像边（真实日记卡作者行的小尺寸版）。
    private static let driftAvatarSize: CGFloat = 24
    /// 飘卡配图高（真实日记卡正文在上、图在下）。
    private static let driftPhotoHeight: CGFloat = 64
    /// 飘卡配图圆角。
    private static let driftPhotoRadius: CGFloat = 8
    /// 飘卡宽（随机在区间内取，太窄放不下作者行）。
    private static let driftCardMinWidth: CGFloat = 148
    private static let driftCardMaxWidth: CGFloat = 176
    /// 卡片底圆角（登录卡顶边交界处与弹窗／模块区同口径 38；原预览 .welcome-card 底 30）。
    private static let cardBottomRadius: CGFloat = 38
    /// 吸附时长（预览收起过渡 .8s）。
    private static let snapDuration: TimeInterval = 0.8
    /// 漂移卡片（外包 wrap＋内卡 card 成对；取数／重建后版本＋1，驱动动画重起）。
    private var driftCards: [(wrap: UIView, card: UIView)] = []
    /// 漂移卡片 wrap 的定位约束（与 driftCards 一一对应，随重建一起清空；
    /// wrap 身上零约束时手写 frame 不是布局输入，下一轮引擎按约束重解会把 wrap 顶回左缘、
    /// 轨道值整体失效，故位置与尺寸全走约束）。
    private var driftCardConstraints: [(leading: NSLayoutConstraint, top: NSLayoutConstraint, width: NSLayoutConstraint, height: NSLayoutConstraint)] = []
    private var driftVersion = 0
    private var driftActiveVersion: Int?
    private var driftActiveSize: CGSize = .zero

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
        // 截图测试定位用（生产无感，VoiceOver 不读 identifier）。
        view.accessibilityIdentifier = "screenshot.login"
        // 微明度区分（预览 v3 实测）：卡片白 bg、登录区 surface1（浅 #F5F5F5≈#FAFAFA）。
        view.backgroundColor = BearyColors.surface1
        buildLoginSection()
        buildCard()
        buildCancelButton()
        buildScreenTopFade()
        fetchPlazaEntries()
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
        layoutDriftCards()
        startDriftIfNeeded()
        // 半高药丸圆角（lint 口径：写 height/2 表达式，不写字面量）。
        for pill in [emailButton, appleButton, googleButton, passkeyButton, dragButton] {
            pill.layer.cornerRadius = pill.bounds.height / 2
        }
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

        // Apple／Google／游客：一行三枚等宽胶囊，图标 24 居中。
        socialRow.translatesAutoresizingMaskIntoConstraints = false
        socialRow.axis = .horizontal
        socialRow.alignment = .fill
        socialRow.distribution = .fill
        socialRow.spacing = BearySpace.md
        loginStack.addArrangedSubview(socialRow)

        // Apple：官方品牌资产（SF Symbol apple.logo，系统自带 Apple 标志，
        // 不是手绘；品牌规范要求 logo＋文字或官方按钮，见本方法注释）。
        // 预览 v3 定版为 logo-only 胶囊（Li 已点头），先按预览做；
        // 若要改回官方 ASAuthorizationAppleIDButton（含文字），只换本钮。
        appleButton.translatesAutoresizingMaskIntoConstraints = false
        appleButton.backgroundColor = BearyColors.surface2
        appleButton.bearyAddPressFeedback()
        appleButton.accessibilityLabel = NSLocalizedString("login.welcome.apple", comment: "")
        let appleIcon = UIImageView(image: UIImage(systemName: "apple.logo"))
        appleIcon.translatesAutoresizingMaskIntoConstraints = false
        appleIcon.tintColor = BearyColors.ink
        appleIcon.contentMode = .scaleAspectFit
        appleIcon.isUserInteractionEnabled = false
        appleButton.addSubview(appleIcon)
        NSLayoutConstraint.activate([
            appleIcon.centerXAnchor.constraint(equalTo: appleButton.centerXAnchor),
            appleIcon.centerYAnchor.constraint(equalTo: appleButton.centerYAnchor),
            appleIcon.widthAnchor.constraint(equalToConstant: 24),
            appleIcon.heightAnchor.constraint(equalToConstant: 24),
            appleButton.heightAnchor.constraint(equalToConstant: 58),
        ])
        appleButton.addTarget(self, action: #selector(appleLoginTapped), for: .touchUpInside)
        socialRow.addArrangedSubview(appleButton)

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
        // 三个钮统一样式：等宽胶囊、均匀间距（Passkey 与 Apple／Google 同款）。
        appleButton.widthAnchor.constraint(equalTo: googleButton.widthAnchor).isActive = true
        googleButton.widthAnchor.constraint(equalTo: passkeyButton.widthAnchor).isActive = true

        // 游客入口：三枚胶囊下面的小字链接（点按即游客态，与旧游客钮同一回调）。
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

        // 广场日记横向漂移区（铺满整卡，裁剪；预览 float-zone）。
        // #2928 的顶部 48 禁区已拆掉（见 driftZone 声明处注释）。
        driftZone.translatesAutoresizingMaskIntoConstraints = false
        driftZone.clipsToBounds = true
        // 与卡片同口径底圆角：漂移卡片不裁剪会画进圆角切口，只圆底角。
        driftZone.layer.cornerRadius = Self.cardBottomRadius
        driftZone.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        cardView.addSubview(driftZone)
        NSLayoutConstraint.activate([
            driftZone.topAnchor.constraint(equalTo: cardView.topAnchor),
            driftZone.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            driftZone.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            driftZone.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
        ])
        // 取数回来前先放六张柔和占位卡，页面不空。
        rebuildDriftCards(entries: nil)

        // 底部淡出渐变（漂移卡片在 logo 区上方淡出；预览 welcome-content 的渐变，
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

        // logo：贴底一组的头一项（2026-12-01 Li 定去掉大标题标语；
        // wordmark 宽 92 高约 33；标语去掉后 logo 随贴底组下移，大致落到原来标题块的位置）。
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
        // 圆钮本身位置不动（贴底组：贴底 24＋抓手 5＋间距 xl＋钮高 52，圆心约 799pt，
        // 与预览 v3 一致）。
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

        // 贴底一组：wordmark（20）拖钮（20）抓手，贴底 24（预览 welcome-content；
        // 2026-12-01 去掉标语后 logo 与拖钮间距改 xl，logo 大致落到原来标题块的位置）。
        bottomStack.translatesAutoresizingMaskIntoConstraints = false
        bottomStack.axis = .vertical
        bottomStack.alignment = .center
        bottomStack.addArrangedSubview(logoImageView)
        bottomStack.addArrangedSubview(dragButton)
        bottomStack.addArrangedSubview(grabberButton)
        bottomStack.setCustomSpacing(BearySpace.xl, after: logoImageView)
        bottomStack.setCustomSpacing(BearySpace.xl, after: dragButton)
        cardView.addSubview(bottomStack)
        NSLayoutConstraint.activate([
            logoImageView.widthAnchor.constraint(equalToConstant: 92),
            logoImageView.heightAnchor.constraint(equalToConstant: 33),
            grabberButton.widthAnchor.constraint(equalToConstant: 36),
            grabberButton.heightAnchor.constraint(equalToConstant: 5),
            bottomStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 26),
            bottomStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -26),
            bottomStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -24),
        ])
        // 淡出渐变从贴底组顶起（只在 logo 区上方淡出；-60 会让不透明区从 logo 上方约 29pt 处就开始，吃掉漂移卡底部的日期）。
        bottomFadeView.topAnchor.constraint(equalTo: bottomStack.topAnchor).isActive = true
    }

    /// 屏顶淡出渐变（第 19 项：漂移终点把卡推出区外、顶部只有硬裁剪没有淡出，
    /// 抬起态下卡片从屏顶生切、只剩日期残边；与底部淡出同款渐变，方向相反——
    /// 顶部实色、底部 12% 淡出，卡片在屏顶约 80pt 内化掉）。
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

    /// 取消钮（2026-11-28：有账号时点「添加账号」进登录页无处可退——欢迎页
    /// 没有关闭入口，唯一出口是游客链接（点了即游客态）。仅已有登录会话时
    /// 显示（添加账号／过期重登入口），未登录直登不加（游客链接即那里的出口）。
    /// 样式走现成关闭圆钮（surface2 底 32 圆钮＋icon_close，与全站关闭口径一致，
    /// 热区由父类扩到 44）；点按走容器 onCancelled（守卫恢复＋dismiss，调用点已接好）。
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

    // MARK: - 广场日记卡片

    /// 占位卡（取数前）：与飘卡同结构（头像圆＋三条灰线），页面不空。
    private func makePlaceholderCard() -> UIView {
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = BearyColors.bg
        card.layer.cornerRadius = Self.driftCardRadius
        card.clipsToBounds = true
        let avatarDot = UIView()
        avatarDot.translatesAutoresizingMaskIntoConstraints = false
        avatarDot.backgroundColor = BearyColors.surface2
        avatarDot.layer.cornerRadius = Self.driftAvatarSize / 2
        avatarDot.clipsToBounds = true
        card.addSubview(avatarDot)
        let nameBar = UIView()
        nameBar.translatesAutoresizingMaskIntoConstraints = false
        nameBar.backgroundColor = BearyColors.surface2
        nameBar.layer.cornerRadius = BearySpace.xs / 2
        card.addSubview(nameBar)
        let lineOne = UIView()
        lineOne.translatesAutoresizingMaskIntoConstraints = false
        lineOne.backgroundColor = BearyColors.surface2
        lineOne.layer.cornerRadius = BearySpace.xs / 2
        card.addSubview(lineOne)
        let lineTwo = UIView()
        lineTwo.translatesAutoresizingMaskIntoConstraints = false
        lineTwo.backgroundColor = BearyColors.surface2
        lineTwo.layer.cornerRadius = BearySpace.xs / 2
        card.addSubview(lineTwo)
        NSLayoutConstraint.activate([
            avatarDot.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.md),
            avatarDot.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.md),
            avatarDot.widthAnchor.constraint(equalToConstant: Self.driftAvatarSize),
            avatarDot.heightAnchor.constraint(equalToConstant: Self.driftAvatarSize),
            nameBar.centerYAnchor.constraint(equalTo: avatarDot.centerYAnchor),
            nameBar.leadingAnchor.constraint(equalTo: avatarDot.trailingAnchor, constant: BearySpace.sm),
            nameBar.widthAnchor.constraint(equalToConstant: 72),
            nameBar.heightAnchor.constraint(equalToConstant: BearySpace.xs),
            lineOne.topAnchor.constraint(equalTo: avatarDot.bottomAnchor, constant: BearySpace.sm),
            lineOne.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.md),
            lineOne.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.md),
            lineOne.heightAnchor.constraint(equalToConstant: BearySpace.xs),
            lineTwo.topAnchor.constraint(equalTo: lineOne.bottomAnchor, constant: BearySpace.sm),
            lineTwo.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.md),
            lineTwo.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.xl),
            lineTwo.heightAnchor.constraint(equalToConstant: BearySpace.xs),
            lineTwo.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.md),
        ])
        return card
    }

    private func fetchPlazaEntries() {
        BearyAPI.shared.fetchEntries(scope: .plaza, limit: 6) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                guard case .success(let list) = result, let entries = list.entries, !entries.isEmpty else {
                    // 取数失败／空：占位卡留着，欢迎页不因此坏掉。
                    return
                }
                strongSelf.rebuildDriftCards(entries: Array(entries.prefix(6)))
            }
        }
    }

    /// 日记卡片（漂移用）：真实日记卡 BearyDiaryCardCell 的小尺寸形态——
    /// 作者行（头像＋昵称＋日期）＋正文＋配图（有图才有，正文在上、图在下）；
    /// 操作行整行不要（点赞／收藏／限时／···／分享全不要），飘卡不可点。
    /// 高度随内容走（不写死宽高，宽由漂移轨道定）。
    private func makeDiaryCard(entry: Entry) -> UIView {
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = BearyColors.bg
        card.layer.cornerRadius = Self.driftCardRadius
        card.clipsToBounds = true
        card.isUserInteractionEnabled = false

        let authorName: String
        if let rawName = bearyDeletedAuthorDisplayName(entry.authorName), !rawName.isEmpty {
            authorName = rawName
        } else {
            authorName = NSLocalizedString("emote.posters.fallback_display_name", comment: "")
        }

        // 作者行（真实卡片的作者行结构：头像＋昵称＋日期）。
        let authorRow = UIStackView()
        authorRow.translatesAutoresizingMaskIntoConstraints = false
        authorRow.axis = .horizontal
        authorRow.alignment = .center
        authorRow.spacing = BearySpace.sm
        card.addSubview(authorRow)

        let avatarContainer = UIView()
        avatarContainer.translatesAutoresizingMaskIntoConstraints = false
        avatarContainer.backgroundColor = BearyColors.surface2
        avatarContainer.layer.cornerRadius = Self.driftAvatarSize / 2
        avatarContainer.clipsToBounds = true
        authorRow.addArrangedSubview(avatarContainer)
        NSLayoutConstraint.activate([
            avatarContainer.widthAnchor.constraint(equalToConstant: Self.driftAvatarSize),
            avatarContainer.heightAnchor.constraint(equalToConstant: Self.driftAvatarSize),
        ])
        let avatarImageView = UIImageView()
        avatarImageView.translatesAutoresizingMaskIntoConstraints = false
        avatarImageView.contentMode = .scaleAspectFill
        avatarImageView.clipsToBounds = true
        avatarContainer.addSubview(avatarImageView)
        NSLayoutConstraint.activate([
            avatarImageView.topAnchor.constraint(equalTo: avatarContainer.topAnchor),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarContainer.leadingAnchor),
            avatarImageView.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor),
        ])
        let avatarInitialLabel = UILabel()
        avatarInitialLabel.translatesAutoresizingMaskIntoConstraints = false
        avatarInitialLabel.font = BearyDynamicType.smallSemiboldFont()
        avatarInitialLabel.textColor = BearyColors.ink
        avatarInitialLabel.textAlignment = .center
        avatarContainer.addSubview(avatarInitialLabel)
        NSLayoutConstraint.activate([
            avatarInitialLabel.centerXAnchor.constraint(equalTo: avatarContainer.centerXAnchor),
            avatarInitialLabel.centerYAnchor.constraint(equalTo: avatarContainer.centerYAnchor),
        ])
        if let avatarKey = entry.authorAvatar, !avatarKey.isEmpty,
           let avatarURL = BearyImageURLs.avatarURL(avatarKey) {
            avatarInitialLabel.isHidden = true
            BearyImageLoader.shared.load(url: avatarURL, downsampleToWidth: Self.driftAvatarSize * UIScreen.main.scale) { [weak avatarImageView] image in
                DispatchQueue.main.async { avatarImageView?.image = image }
            }
        } else {
            avatarInitialLabel.isHidden = false
            avatarInitialLabel.text = String(authorName.prefix(1)).uppercased()
        }

        let nameLabel = UILabel()
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.text = authorName
        nameLabel.font = BearyDynamicType.smallSemiboldFont()
        nameLabel.textColor = BearyColors.ink
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        authorRow.addArrangedSubview(nameLabel)

        if let dateText = diaryDateText(entry: entry) {
            let dateLabel = UILabel()
            dateLabel.translatesAutoresizingMaskIntoConstraints = false
            dateLabel.text = dateText
            dateLabel.font = BearyDynamicType.captionFont()
            dateLabel.textColor = BearyColors.gray
            dateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            authorRow.addArrangedSubview(dateLabel)
        }

        // 正文（真实卡片的正文区；[mood:]/[gif:] 记号去掉、只留文字）。
        let textLabel = UILabel()
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        textLabel.text = Self.plainDiaryText(entry.content ?? "")
        textLabel.font = BearyDynamicType.smallBodyFont()
        textLabel.textColor = BearyColors.ink
        textLabel.numberOfLines = 3
        card.addSubview(textLabel)

        NSLayoutConstraint.activate([
            authorRow.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.md),
            authorRow.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.md),
            authorRow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.md),
            textLabel.topAnchor.constraint(equalTo: authorRow.bottomAnchor, constant: BearySpace.sm),
            textLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.md),
            textLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.md),
        ])

        // 配图（有图才有；真实卡片正文在上、图在下）。
        if let key = entry.images?.first, !key.isEmpty {
            let imageView = UIImageView()
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.layer.cornerRadius = Self.driftPhotoRadius
            card.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.topAnchor.constraint(equalTo: textLabel.bottomAnchor, constant: BearySpace.sm),
                imageView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.md),
                imageView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.md),
                imageView.heightAnchor.constraint(equalToConstant: Self.driftPhotoHeight),
                imageView.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.md),
            ])
            if let url = BearyImageURLs.imageURL(key: key, thumb: true) {
                BearyImageLoader.shared.load(url: url, downsampleToWidth: 300) { [weak imageView] image in
                    DispatchQueue.main.async { imageView?.image = image }
                }
            }
        } else {
            textLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.md).isActive = true
        }
        return card
    }

    private func diaryDateText(entry: Entry) -> String? {
        guard let ms = entry.publishedAt ?? entry.createdAt else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        return BearyLocalizedDate.monthDayString(from: date, timeZone: entry.diaryTimeZone)
    }

    /// 去掉 [mood:]/[gif:] 记号、取前三行非空文字（飘卡正文最多三行）。
    private static func plainDiaryText(_ content: String) -> String {
        var text = content
        for pattern in ["\\[mood:[^\\]]*\\]", "\\[gif:[^\\]]*\\]"] {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return Array(lines.prefix(3)).joined(separator: "\n")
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

    // MARK: - 漂移（6 张卡横向从右往左匀速漂移）

    /// 重建漂移卡片（entries 为 nil＝占位卡）；只建视图，布帧与启动动画在 viewDidLayoutSubviews 里做。
    /// 轨道只在首次生成（取数前后复用同一组随机位置，卡片不因取数跳轨道）。
    private func rebuildDriftCards(entries: [Entry]?) {
        driftCards.forEach { $0.wrap.removeFromSuperview() }
        driftCards = []
        driftCardConstraints = []
        driftVersion += 1
        if driftTracks.isEmpty {
            driftTracks = Self.makeDriftTracks()
        }
        for (index, _) in driftTracks.enumerated() {
            let card: UIView
            if let entries = entries, index < entries.count {
                card = makeDiaryCard(entry: entries[index])
            } else {
                card = makePlaceholderCard()
            }
            let built = driftCardWrap(card: card)
            driftZone.addSubview(built.wrap)
            // wrap 与 driftZone 的约束须在入树后再激活（激活前两者无共同祖先）。
            NSLayoutConstraint.activate([
                built.leading, built.top, built.width, built.height,
            ])
            driftCards.append((wrap: built.wrap, card: card))
            driftCardConstraints.append((leading: built.leading, top: built.top, width: built.width, height: built.height))
        }
        driftActiveVersion = nil
        view.setNeedsLayout()
    }

    /// 随机生成横向轨道：纵向位置分数排好序、两两至少隔开 0.1（约 60pt，
    /// 卡片不全挤在一条路上）；卡宽、相位、速度系数各随机。
    private static func makeDriftTracks() -> [DriftTrack] {
        var fractions: [CGFloat] = []
        while fractions.count < driftTrackCount {
            let candidate = CGFloat.random(in: 0...1)
            guard fractions.allSatisfy({ abs($0 - candidate) >= 0.1 }) else { continue }
            fractions.append(candidate)
        }
        fractions.sort()
        return fractions.map { fraction in
            DriftTrack(
                yFraction: fraction,
                width: CGFloat.random(in: driftCardMinWidth...driftCardMaxWidth),
                phaseFraction: CGFloat.random(in: 0..<1),
                speedFactor: CGFloat.random(in: 0.85...1.2)
            )
        }
    }

    /// 漂移卡片外包（圆角＋阴影画在外包上；卡片本身裁剪内容，阴影不被裁掉）。
    /// 同时建 wrap 自身的定位约束（leading／top／width／height，初值 0，由 layoutDriftCards 填值；
    /// 横向漂移靠 transform.translation.x，纵向位置由轨道分数定 top 常量）。
    private func driftCardWrap(card: UIView) -> (wrap: UIView, leading: NSLayoutConstraint, top: NSLayoutConstraint, width: NSLayoutConstraint, height: NSLayoutConstraint) {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        wrap.backgroundColor = .clear
        wrap.layer.cornerRadius = Self.driftCardRadius
        wrap.layer.shadowColor = UIColor.black.cgColor
        wrap.layer.shadowOpacity = 0.12
        wrap.layer.shadowRadius = 24
        wrap.layer.shadowOffset = CGSize(width: 0, height: 8)
        card.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: wrap.topAnchor),
            card.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            card.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        let leading = wrap.leadingAnchor.constraint(equalTo: driftZone.leadingAnchor)
        let top = wrap.topAnchor.constraint(equalTo: driftZone.topAnchor)
        let width = wrap.widthAnchor.constraint(equalToConstant: 0)
        let height = wrap.heightAnchor.constraint(equalToConstant: 0)
        return (wrap: wrap, leading: leading, top: top, width: width, height: height)
    }

    /// 按当前卡宽布漂移卡片（卡宽按 402 宽等比缩放；宽屏不拉散）。
    /// 卡高随内容走：按轨道宽量卡片的适配高（宽窄屏文字换行不同，高也不同）。
    /// 位置与尺寸只改约束常量——手写 wrap.frame 不是布局输入，会被下一轮布局重解顶掉。
    /// 纵向位置由轨道分数定：轨道带从漂移区顶到贴底组顶（卡片不压 logo 区），
    /// 分数在带内按卡高换算成顶边（卡片再高也不出带）。
    private func layoutDriftCards() {
        let zoneSize = driftZone.bounds.size
        guard zoneSize.width > 0, driftCards.count == driftTracks.count,
              driftCardConstraints.count == driftTracks.count else { return }
        let scale = min(1, zoneSize.width / 402)
        let bandBottom = bottomStack.frame.minY > 0 ? bottomStack.frame.minY : zoneSize.height
        for (index, item) in driftCards.enumerated() {
            let track = driftTracks[index]
            let width = track.width * scale
            let fitting = item.card.systemLayoutSizeFitting(
                CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            )
            let bandHeight = max(0, bandBottom - fitting.height)
            let y = track.yFraction * bandHeight
            let constraints = driftCardConstraints[index]
            constraints.leading.constant = 0
            constraints.top.constant = y
            constraints.width.constant = width
            constraints.height.constant = fitting.height
        }
        // 同步解出 wrap 帧：紧接着的 startDriftIfNeeded 要读 wrap.frame.height 算漂移终点。
        driftZone.layoutIfNeeded()
    }

    /// 启动漂移（卡片内容或漂移区尺寸变了才重起；动画按预览速度匀速循环，
    /// 负相位＝动画已跑了一段，卡片一开始就错开在不同横向位置；每张卡速度
    /// 系数不同，邻轨卡片相遇只是短暂经过、不一直叠着）。
    private func startDriftIfNeeded() {
        let zoneSize = driftZone.bounds.size
        guard zoneSize.width > 0, zoneSize.height > 0, !driftCards.isEmpty else { return }
        if driftActiveVersion == driftVersion, driftActiveSize == zoneSize { return }
        driftActiveVersion = driftVersion
        driftActiveSize = zoneSize
        let fromX = zoneSize.width + 26
        for (index, item) in driftCards.enumerated() {
            let track = driftTracks[index]
            let toX = -(item.wrap.frame.width + 40)
            let duration = CFTimeInterval((fromX - toX) / (Self.driftSpeed * track.speedFactor))
            let anim = CABasicAnimation(keyPath: "transform.translation.x")
            anim.fromValue = fromX
            anim.toValue = toX
            anim.duration = duration
            anim.repeatCount = .infinity
            anim.beginTime = CACurrentMediaTime() - CFTimeInterval(track.phaseFraction) * duration
            anim.fillMode = .both
            anim.isRemovedOnCompletion = false
            item.wrap.layer.removeAnimation(forKey: "drift")
            item.wrap.layer.add(anim, forKey: "drift")
        }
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
        request.nonce = sha256Hex(rawNonce)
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

    /// SHA-256 十六进制（服务端核对 nonce 用；服务端已有同款 sha256hex）。
    private func sha256Hex(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 设备信号（w／h／d／model，服务端登录建会话时存型号；与旧登录页同款）。
    private func deviceSignals() -> [String: Any] {
        let bounds = UIScreen.main.bounds
        return ["w": Int(bounds.width), "h": Int(bounds.height), "d": Double(UIScreen.main.scale), "model": BearyAPI.deviceModelName()]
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
