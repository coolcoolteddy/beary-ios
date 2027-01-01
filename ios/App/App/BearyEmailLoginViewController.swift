import UIKit

/// 邮箱登录页（登录改版 2026-11-26，Luma 式欢迎页的第二页）：
/// 信封图标＋「使用邮箱登录」＋「使用邮箱登录或注册。」＋邮箱框＋底部「下一步」。
///
/// 两步：先输邮箱点「下一步」发验证码，再输验证码登录；邀请码（可选）在
/// 第二步展开；demo 账号密码登录（唯一密码登录入口，App Store 审核用）
/// 藏在底部「使用密码登录」切换里。验证码／密码／Apple 的服务端逻辑与
/// 旧 BearyLoginViewController 原样一致，只换了页面结构。
///
/// 容器契约：onLoggedIn／onCancelled 两个回调＋loggedInIsNew 标志，
/// 本页不自己 dismiss（容器在登录成功后 dismiss 整条登录链）。
final class BearyEmailLoginViewController: UIViewController {

    // MARK: - 容器契约

    var onLoggedIn: ((String?) -> Void)?
    var onCancelled: (() -> Void)?
    var loggedInIsNew = false

    // MARK: - 步骤与模式

    private enum Step { case email, code }
    private var step: Step = .email
    /// 密码模式（仅 demo 账号）：邮箱＋密码登录，不走验证码。
    private var isPasswordMode = false

    // MARK: - 视图

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    /// C7（完整复查）：栏宽断点——仅 iPad 且栏宽 ≥464（432＋两侧各 16）时内容列 432 居中（登录表单列，2026-12-17 Li 定）；432 上限只在此激活。
    private var contentWidthCap: NSLayoutConstraint?
    private var emailColumnIsWide = false
    private let closeButton = BearyGlassButton.navCircle(type: .custom)
    private let mailCircleView = UIView()
    private let mailIconView = UIImageView()
    private let titleLabel = UILabel()
    private let noticeLabel = UILabel()
    private let agreeRow = UIStackView()
    private let agreeCheckboxButton = BearyHit44Button()
    private let agreeCheckboxBox = UIView()
    private let agreeCheckboxCheck = UIImageView()
    private let agreeLegalLabel = BearyLegalTextView()
    private let agreeErrorLabel = UILabel()
    private var hasAgreedToLegal = false
    private var legalTextEdgeDismiss: BearyEdgeDismissController?

    private let emailContainer: BearyInputContainer
    private let emailField = UITextField()
    private let emailErrorLabel = UILabel()

    private let codeContainer: BearyInputContainer
    private let codeField = UITextField()
    private let codeStatusRow = UIStackView()
    private let codeStatusLabel = UILabel()
    private let resendButton = BearyHit44Button()
    private let codeErrorLabel = UILabel()

    private let passwordContainer: BearyInputContainer
    private let passwordField = UITextField()
    private let passwordVisibilityButton = BearyHit44Button(type: .custom)
    private let passwordErrorLabel = UILabel()
    private let actionButton = BearyHit44Button()
    private let changeEmailButton = BearyHit44Button()
    private let passwordToggleButton = BearyHit44Button()

    private lazy var codeAccessoryToolbar: UIToolbar = {
        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        let done = UIBarButtonItem(title: NSLocalizedString("login.email.done", comment: ""), style: .done, target: self, action: #selector(codeAccessoryDone))
        toolbar.items = [UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil), done]
        return toolbar
    }()

    // MARK: - 状态

    private var pendingSendID: UUID?
    private var isSendingCode: Bool { pendingSendID != nil }
    private var isVerifying = false
    private var isPasswordLoggingIn = false
    /// B14：结论只认第一个——关闭后成功回调、成功后关闭都不再发。
    private var didConclude = false
    /// 验码／密码登录在途（欢迎页据此拦左边缘右滑关闭）。
    var isLoginInFlight: Bool { isVerifying || isPasswordLoggingIn }
    private var countdownTimer: Timer?
    private var countdownDeadline: ContinuousClock.Instant?
    private var countdownSeconds = 0
    private var sendCodeTask: URLSessionDataTask?
    private var verifyTask: URLSessionDataTask?
    private var passwordLoginTask: URLSessionDataTask?
    /// 本次验证码发给了哪个邮箱（重发／校验都用它，不重读输入框）。
    private var submittedEmail = ""

    // 形态统一全屏（2026-12-21 修卡死）：呈现方欢迎页走
    // bearyAttachFullscreenEdgeDismiss（.fullScreen＋EdgeDismiss 自定义转场）。
    // 此前本页用计算属性把形态钉回 .pageSheet，sheet 呈现控制器与全屏
    // 自定义转场打架，点「使用邮箱继续」整页卡死、欢迎页控件又被在途标志
    // 全禁用。不要再 override modalPresentationStyle 钉形态。

    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        emailContainer = BearyInputContainer(content: emailField, cornerRadius: 16) // beary-lint: allow（预览 v3 输入框圆角 16，BearyCorners 只有 12 入口）
        codeContainer = BearyInputContainer(content: codeField, cornerRadius: 16) // beary-lint: allow（预览 v3 输入框圆角 16，BearyCorners 只有 12 入口）
        passwordContainer = BearyInputContainer(content: passwordField, cornerRadius: 16) // beary-lint: allow（预览 v3 输入框圆角 16，BearyCorners 只有 12 入口）
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildLayout()
        configureFields()
        updateStepUI()
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshVisibleCountdown(_:)), name: UIApplication.didBecomeActiveNotification, object: nil)
        emailField.becomeFirstResponder()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // C7：栏宽断点——仅 iPad 且栏宽 ≥464 时内容列 432 居中（与编辑／详情共用栏宽谓词），状态不变不开关，避免布局循环（反馈页同款）。
        let wide = BearyDesktop.shouldCenter(columnWidth: BearyDesktop.loginColumnWidth, inPaneWidth: view.bounds.width)
        if wide != emailColumnIsWide {
            emailColumnIsWide = wide
            contentWidthCap?.isActive = wide
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 欢迎页的边缘滑退不经关闭钮，展示协议页则保留当前挑战。
        if isBeingDismissed {
            didConclude = true
            resetCodeChallenge()
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        countdownTimer?.invalidate()
        sendCodeTask?.cancel()
        verifyTask?.cancel()
        passwordLoginTask?.cancel()
    }

    // MARK: - 布局

    private func buildLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        view.bearyInstallTapToDismissKeyboard()
        view.addSubview(scrollView)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = BearySpace.md
        scrollView.addSubview(contentStack)
        // C7：iPad 432 居中（含 999 宽度等式钉常态宽防压塌，750 与标签
        // 压缩阻力同级；432 上限只在栏宽 ≥464 激活，见 viewDidLayoutSubviews）。
        let contentWidthEquality = contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -(BearySpace.lg * 2))
        contentWidthEquality.priority = UILayoutPriority(999)
        contentWidthCap = contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.loginColumnWidth)
        contentWidthCap?.isActive = false
        NSLayoutConstraint.activate([
            // E5：顶锚 safeArea（原锚 view.topAnchor，靠系统 contentInset 顶，分屏／横屏下不稳）。
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // 整组收紧（2026-12-21 Li 定预览）：图标距安全区顶 xxl，
            // 不再顶 63 把整页拉散；栈底留 xxxl 呼吸，下半屏留给键盘。
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: BearySpace.xxl),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -BearySpace.xxxl),
            contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            contentWidthEquality,
        ])

        // E1：右上 × 关闭玻璃圆（2026-12-11 Li 定：38×38 玻璃圆，去白底去边框，
        // icon_close 24；父类 BearyHit44Button 补足 44pt 点按区）。
        // × 直接关本页（旧返回钮的分步回退已被「更换邮箱」／密码切换覆盖）。
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 24), for: .normal)
        closeButton.tintColor = BearyColors.ink
        closeButton.bearyAddPressFeedback()
        closeButton.accessibilityLabel = NSLocalizedString("common.close", comment: "")
        closeButton.addTarget(self, action: #selector(closeButtonTapped), for: .touchUpInside)
        view.addSubview(closeButton)
        NSLayoutConstraint.activate([
            // 全屏形态锚安全区（原 sheet 形态锚 view.top 26；全屏下
            // view.top 是屏顶，26 会压进状态栏／灵动岛）。
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: BearySpace.sm),
            closeButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            closeButton.widthAnchor.constraint(equalToConstant: 38),
            closeButton.heightAnchor.constraint(equalToConstant: 38),
        ])

        // E2：信封图标改 96px 灰圆＋42px 灰信封（预览 v3：圆 #F2F2F2、信封 #777；
        // token 近似：圆 BearyColors.surface2、信封 BearyColors.gray）。
        mailCircleView.translatesAutoresizingMaskIntoConstraints = false
        mailCircleView.backgroundColor = BearyColors.surface2
        mailCircleView.layer.cornerRadius = 999
        mailIconView.translatesAutoresizingMaskIntoConstraints = false
        mailIconView.image = BearyIconImages.image(named: "icon_mail", pointSize: 42)
        mailIconView.tintColor = BearyColors.gray
        mailIconView.contentMode = .scaleAspectFit
        mailCircleView.addSubview(mailIconView)
        NSLayoutConstraint.activate([
            mailIconView.centerXAnchor.constraint(equalTo: mailCircleView.centerXAnchor),
            mailIconView.centerYAnchor.constraint(equalTo: mailCircleView.centerYAnchor),
            mailIconView.widthAnchor.constraint(equalToConstant: 42),
            mailIconView.heightAnchor.constraint(equalToConstant: 42),
        ])
        let mailWrap = UIView()
        mailWrap.translatesAutoresizingMaskIntoConstraints = false
        mailWrap.addSubview(mailCircleView)
        NSLayoutConstraint.activate([
            mailCircleView.centerXAnchor.constraint(equalTo: mailWrap.centerXAnchor),
            mailCircleView.topAnchor.constraint(equalTo: mailWrap.topAnchor),
            mailCircleView.bottomAnchor.constraint(equalTo: mailWrap.bottomAnchor),
            mailCircleView.widthAnchor.constraint(equalToConstant: 96),
            mailCircleView.heightAnchor.constraint(equalToConstant: 96),
        ])
        contentStack.addArrangedSubview(mailWrap)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = NSLocalizedString("login.email.title", comment: "")
        // E4：标题 28→25（预览 v3 25pt；BearyDynamicType 暂无 25pt 入口，scaledFont 正路＋单行放行）。
        titleLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 25, weight: .bold)) // beary-lint: allow（预览 v3 标题 25pt，暂无 25pt 语义入口）
        titleLabel.textColor = BearyColors.ink
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        contentStack.addArrangedSubview(titleLabel)

        // 告知行（文案册 §八）：欢迎回来／新邮箱继续即注册／不登录也能写。
        noticeLabel.translatesAutoresizingMaskIntoConstraints = false
        noticeLabel.text = NSLocalizedString("login.email.notice", comment: "")
        noticeLabel.font = BearyDynamicType.secondaryFont()
        noticeLabel.textColor = BearyColors.gray
        noticeLabel.textAlignment = .center
        noticeLabel.numberOfLines = 0
        noticeLabel.adjustsFontForContentSizeCategory = true
        contentStack.addArrangedSubview(noticeLabel)

        // 邮箱框＋行内错误。
        contentStack.addArrangedSubview(emailContainer)
        emailContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyInputMetrics.loginHeight).isActive = true
        emailErrorLabel.translatesAutoresizingMaskIntoConstraints = false
        emailErrorLabel.font = BearyDynamicType.captionFont()
        emailErrorLabel.textColor = BearyColors.loginErrorText
        emailErrorLabel.numberOfLines = 0
        emailErrorLabel.adjustsFontForContentSizeCategory = true
        emailErrorLabel.isHidden = true // 无错不占位，勾选行紧贴输入框（2026-12-21 预览定版）
        contentStack.addArrangedSubview(emailErrorLabel)

        // 验证码框＋发送状态行（绿字＋重发钮）＋行内错误。
        contentStack.addArrangedSubview(codeContainer)
        codeContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyInputMetrics.loginHeight).isActive = true
        codeStatusRow.translatesAutoresizingMaskIntoConstraints = false
        codeStatusRow.axis = .horizontal
        codeStatusRow.alignment = .center
        codeStatusRow.spacing = BearySpace.sm
        codeStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        codeStatusLabel.font = BearyDynamicType.captionFont()
        codeStatusLabel.textColor = BearyColors.deepGreenText
        codeStatusLabel.numberOfLines = 0
        codeStatusRow.addArrangedSubview(codeStatusLabel)
        resendButton.translatesAutoresizingMaskIntoConstraints = false
        resendButton.setTitle(NSLocalizedString("login.email.resend", comment: ""), for: .normal)
        resendButton.setTitleColor(BearyColors.deepBlueText, for: .normal)
        resendButton.titleLabel?.font = BearyDynamicType.tabularDigitsFont(ofSize: 13, weight: .semibold)
        resendButton.titleLabel?.adjustsFontForContentSizeCategory = true
        resendButton.addTarget(self, action: #selector(resendButtonTapped), for: .touchUpInside)
        resendButton.bearyAddPressFeedback()
        // polish-p3-9：命中补 44（字号视觉不变，行高随之）。
        resendButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        codeStatusRow.addArrangedSubview(resendButton)
        // 状态文字占满剩余宽，重发钮贴右。
        codeStatusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        resendButton.setContentHuggingPriority(.required, for: .horizontal)
        contentStack.addArrangedSubview(codeStatusRow)
        codeErrorLabel.translatesAutoresizingMaskIntoConstraints = false
        codeErrorLabel.font = BearyDynamicType.captionFont()
        codeErrorLabel.textColor = BearyColors.loginErrorText
        codeErrorLabel.numberOfLines = 0
        codeErrorLabel.adjustsFontForContentSizeCategory = true
        codeErrorLabel.isHidden = true
        contentStack.addArrangedSubview(codeErrorLabel)

        // 密码框（仅密码模式）＋行内错误。
        contentStack.addArrangedSubview(passwordContainer)
        passwordContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyInputMetrics.loginHeight).isActive = true
        passwordErrorLabel.translatesAutoresizingMaskIntoConstraints = false
        passwordErrorLabel.font = BearyDynamicType.captionFont()
        passwordErrorLabel.textColor = BearyColors.loginErrorText
        passwordErrorLabel.numberOfLines = 0
        passwordErrorLabel.adjustsFontForContentSizeCategory = true
        passwordErrorLabel.isHidden = true
        contentStack.addArrangedSubview(passwordErrorLabel)

        // 主按钮（墨底、圆角 single 12）：第一步「下一步」，第二步／密码模式「登录」。
        // 2026-12-21 Li 定预览：不再贴底固定，入栈紧跟勾选行，与表单收成一组；
        // 宽随内容列（iPad 432 上限由内容列统一管），高 ≥56。
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.titleLabel?.font = BearyDynamicType.buttonFont()
        actionButton.titleLabel?.adjustsFontForContentSizeCategory = true
        // UI 审查二轮 A3：竖向内边距让 intrinsic 随字号长（默认约 44＜56，视觉不变）。
        actionButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.md, left: 0, bottom: BearySpace.md, right: 0)
        actionButton.layer.cornerRadius = BearyCorners.single
        actionButton.clipsToBounds = true
        actionButton.bearyAddPressFeedback()
        actionButton.addTarget(self, action: #selector(actionButtonTapped), for: .touchUpInside)
        actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true

        // 明示勾选（文案册 §八）：未勾选点主钮出红字提示，不发请求。
        agreeRow.translatesAutoresizingMaskIntoConstraints = false
        agreeRow.axis = .horizontal
        agreeRow.alignment = .center
        agreeRow.spacing = BearySpace.xs
        agreeCheckboxButton.translatesAutoresizingMaskIntoConstraints = false
        agreeCheckboxButton.addTarget(self, action: #selector(agreeCheckboxTapped), for: .touchUpInside)
        agreeCheckboxButton.bearyAddPressFeedback()
        agreeCheckboxButton.accessibilityLabel = NSLocalizedString("login.email.agree_checkbox", comment: "")
        agreeCheckboxButton.accessibilityUserInputLabels = [NSLocalizedString("login.email.agree_checkbox", comment: "")]
        agreeCheckboxButton.accessibilityTraits = [.button]
        agreeCheckboxBox.translatesAutoresizingMaskIntoConstraints = false
        agreeCheckboxBox.layer.cornerRadius = 6 // beary-lint: allow（22pt 勾选框微元素圆角）
        agreeCheckboxBox.layer.borderWidth = 1.5
        agreeCheckboxBox.layer.bearyDynamicBorderColor = BearyColors.gray
        agreeCheckboxBox.isUserInteractionEnabled = false
        agreeCheckboxCheck.translatesAutoresizingMaskIntoConstraints = false
        agreeCheckboxCheck.image = BearyIconImages.image(named: "icon_check", pointSize: 16)
        agreeCheckboxCheck.tintColor = BearyColors.onBrand
        agreeCheckboxCheck.contentMode = .scaleAspectFit
        agreeCheckboxCheck.isHidden = true
        agreeCheckboxBox.addSubview(agreeCheckboxCheck)
        agreeCheckboxButton.addSubview(agreeCheckboxBox)
        NSLayoutConstraint.activate([
            agreeCheckboxButton.widthAnchor.constraint(equalToConstant: 44),
            agreeCheckboxButton.heightAnchor.constraint(equalToConstant: 44),
            agreeCheckboxBox.centerXAnchor.constraint(equalTo: agreeCheckboxButton.centerXAnchor),
            agreeCheckboxBox.centerYAnchor.constraint(equalTo: agreeCheckboxButton.centerYAnchor),
            agreeCheckboxBox.widthAnchor.constraint(equalToConstant: 22),
            agreeCheckboxBox.heightAnchor.constraint(equalToConstant: 22),
            agreeCheckboxCheck.centerXAnchor.constraint(equalTo: agreeCheckboxBox.centerXAnchor),
            agreeCheckboxCheck.centerYAnchor.constraint(equalTo: agreeCheckboxBox.centerYAnchor),
            agreeCheckboxCheck.widthAnchor.constraint(equalToConstant: 16),
            agreeCheckboxCheck.heightAnchor.constraint(equalToConstant: 16),
        ])
        agreeRow.addArrangedSubview(agreeCheckboxButton)
        configureAgreeLegalLine()
        agreeRow.addArrangedSubview(agreeLegalLabel)
        contentStack.addArrangedSubview(agreeRow)
        agreeErrorLabel.translatesAutoresizingMaskIntoConstraints = false
        agreeErrorLabel.font = BearyDynamicType.captionFont()
        agreeErrorLabel.textColor = BearyColors.destructiveText
        agreeErrorLabel.numberOfLines = 0
        agreeErrorLabel.adjustsFontForContentSizeCategory = true
        agreeErrorLabel.isHidden = true // 无错不占位，主按钮紧跟勾选行（2026-12-21 预览定版）
        contentStack.addArrangedSubview(agreeErrorLabel)

        // 主按钮紧跟勾选行入栈（2026-12-21 预览定版）；更换邮箱（仅
        // 验证码步）在按钮下；密码切换收在最底部——普通账号没有密码，
        // 只有审核演示账号能用（标题已明说），不与正常登录路并排抢眼，
        // 但仍可见可点，审核按说明进得去。
        contentStack.addArrangedSubview(actionButton)

        changeEmailButton.translatesAutoresizingMaskIntoConstraints = false
        changeEmailButton.setTitle(NSLocalizedString("login.email.change_email", comment: ""), for: .normal)
        changeEmailButton.setTitleColor(BearyColors.gray, for: .normal)
        changeEmailButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
        changeEmailButton.titleLabel?.adjustsFontForContentSizeCategory = true
        changeEmailButton.addTarget(self, action: #selector(changeEmailTapped), for: .touchUpInside)
        changeEmailButton.bearyAddPressFeedback()
        changeEmailButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        contentStack.addArrangedSubview(changeEmailButton)

        passwordToggleButton.translatesAutoresizingMaskIntoConstraints = false
        passwordToggleButton.setTitleColor(BearyColors.gray, for: .normal)
        passwordToggleButton.titleLabel?.font = BearyDynamicType.captionFont()
        passwordToggleButton.titleLabel?.adjustsFontForContentSizeCategory = true
        passwordToggleButton.addTarget(self, action: #selector(passwordToggleTapped), for: .touchUpInside)
        passwordToggleButton.bearyAddPressFeedback()
        passwordToggleButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        contentStack.addArrangedSubview(passwordToggleButton)

        // 整组纵向节奏（2026-12-21 预览定版）：图标→标题 md、标题→说明 sm，
        // 其余走栈默认 md；错误行无错隐藏不占位，有错展开顶动下方行。
        contentStack.setCustomSpacing(BearySpace.md, after: mailWrap)
        contentStack.setCustomSpacing(BearySpace.sm, after: titleLabel)
        contentStack.setCustomSpacing(BearySpace.sm, after: actionButton)
        contentStack.setCustomSpacing(BearySpace.sm, after: changeEmailButton)
    }

    private func configureFields() {
        // 审查批3条59：三字段走 BearyFormField 工厂。现行 fieldFont 即
        // scaled 16，与工厂默认 pointSize 16／scaled 同值；占位灰、墨字、
        // 关纠错、键盘／大小写／contentType／return 键逐项传现行值。
        // codeField 现行未设大小写（默认 .sentences）、return 键默认，
        // 工厂默认值与之相同；isSecureTextEntry 工厂不管，事后补设。
        BearyFormField.configure(
            emailField,
            placeholder: NSLocalizedString("login.email.email_placeholder", comment: ""),
            accessibilityLabel: NSLocalizedString("login.email.email_placeholder", comment: ""),
            keyboardType: .emailAddress,
            autocapitalizationType: .none,
            returnKeyType: .next,
            textContentType: .emailAddress,
            delegate: self,
            changeTarget: self,
            changeAction: #selector(textChanged(_:))
        )
        BearyFormField.configure(
            codeField,
            placeholder: NSLocalizedString("login.email.code_placeholder", comment: ""),
            accessibilityLabel: NSLocalizedString("login.email.code_placeholder", comment: ""),
            keyboardType: .numberPad,
            textContentType: .oneTimeCode,
            inputAccessoryView: codeAccessoryToolbar,
            delegate: self,
            changeTarget: self,
            changeAction: #selector(textChanged(_:))
        )
        BearyFormField.configure(
            passwordField,
            placeholder: NSLocalizedString("login.email.password_placeholder", comment: ""),
            accessibilityLabel: NSLocalizedString("login.password.label", comment: ""),
            autocapitalizationType: .none,
            returnKeyType: .go,
            textContentType: .password,
            delegate: self,
            changeTarget: self,
            changeAction: #selector(textChanged(_:))
        )
        passwordField.isSecureTextEntry = true
        configurePasswordVisibilityButton()
    }

    // MARK: - 步骤与模式切换

    /// 按步骤／模式显隐各组：第一步只邮箱框；第二步验证码框＋状态行；
    /// 密码模式只邮箱框＋密码框。切模式时清旧行内文案。
    /// 错误行无错隐藏不占位（2026-12-21 预览定版，整组收紧优先于
    /// 此前两行预留防跳动）；非当前步骤的错误行随其输入框一并收起。
    private func updateStepUI() {
        let isCodeStep = step == .code && !isPasswordMode
        emailContainer.isHidden = false
        BearyMotion.setHidden(!isCodeStep, on: codeContainer)
        BearyMotion.setHidden(!isCodeStep, on: codeStatusRow)
        if !isCodeStep { codeErrorLabel.isHidden = true }
        BearyMotion.setHidden(!isPasswordMode, on: passwordContainer)
        if !isPasswordMode { passwordErrorLabel.isHidden = true }
        BearyMotion.setHidden(!isCodeStep, on: changeEmailButton)
        passwordToggleButton.setTitle(
            NSLocalizedString(isPasswordMode ? "login.email.use_code" : "login.email.use_password", comment: ""),
            for: .normal)
        updateButtonStates()
    }

    private func updateButtonStates() {
        // 提交钮常开、点按报缺（各 tapped 内已有校验＋行内错误＋
        // 聚焦首个问题字段）；只在请求在途时禁用防重复提交。
        let title: String
        var enabled = false
        if isPasswordMode {
            title = NSLocalizedString("login.email.login", comment: "")
            enabled = !isPasswordLoggingIn
        } else if step == .code {
            // 验证码步是新用户注册路：按钮不说「登录」，走新 key「继续」；
            // 密码模式仍是回头用户登录，沿用 login.email.login。
            title = NSLocalizedString("login.email.continue", comment: "")
            enabled = !isVerifying
        } else {
            title = NSLocalizedString("login.email.next", comment: "")
            enabled = !isSendingCode
        }
        actionButton.setTitle(title, for: .normal)
        actionButton.isEnabled = enabled
        // 启用黑底白字，禁用灰底灰字（与旧登录页同款）。
        actionButton.backgroundColor = enabled ? BearyColors.ink : BearyColors.surface2
        actionButton.setTitleColor(enabled ? BearyColors.bg : BearyColors.gray, for: .normal)
    }

    // MARK: - 入口

    /// E1：右上 × 直接关本页。旧返回钮的分步回退（第二步回第一步、密码模式
    /// 退验证码模式）已被「更换邮箱」按钮与密码切换覆盖，不再需要。
    @objc private func closeButtonTapped() {
        guard !didConclude, !isLoginInFlight else { return }
        didConclude = true
        resetCodeChallenge()
        onCancelled?()
    }

    private func matchesSubmittedEmail() -> Bool {
        return !submittedEmail.isEmpty && submittedEmail == normalizedEmail()
    }

    private func resetCodeChallenge() {
        pendingSendID = nil
        sendCodeTask?.cancel()
        sendCodeTask = nil
        step = .email
        submittedEmail = ""
        codeField.text = nil
        codeStatusLabel.text = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownDeadline = nil
        countdownSeconds = 0
    }

    @objc private func changeEmailTapped() {
        guard !didConclude, !isLoginInFlight else { return }
        resetCodeChallenge()
        clearErrors()
        updateStepUI()
        emailField.becomeFirstResponder()
    }

    /// 密码显隐眼睛钮（官方 icon_eye/icon_eye_off）：默认隐藏，
    /// 点按切换 isSecureTextEntry 并保住光标位置。
    private func configurePasswordVisibilityButton() {
        passwordVisibilityButton.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        passwordVisibilityButton.tintColor = BearyColors.gray
        passwordVisibilityButton.addTarget(self, action: #selector(passwordVisibilityTapped), for: .touchUpInside)
        passwordVisibilityButton.bearyAddPressFeedback()
        updatePasswordVisibilityButton()
        passwordField.rightView = passwordVisibilityButton
        passwordField.rightViewMode = .always
    }

    private func updatePasswordVisibilityButton() {
        let isHidden = passwordField.isSecureTextEntry
        passwordVisibilityButton.setImage(
            BearyIconImages.image(named: isHidden ? "icon_eye" : "icon_eye_off", pointSize: 20),
            for: .normal)
        passwordVisibilityButton.accessibilityLabel = NSLocalizedString(
            isHidden ? "login.password.show" : "login.password.hide", comment: "")
    }

    @objc private func passwordVisibilityTapped() {
        // 切换 isSecureTextEntry 可能清掉已输文本：先存文本与光标偏移，
        // 切换后回填再恢复选区。
        let savedText = passwordField.text
        let selectedRange = passwordField.selectedTextRange
        let startOffset = selectedRange.map { passwordField.offset(from: passwordField.beginningOfDocument, to: $0.start) }
        let endOffset = selectedRange.map { passwordField.offset(from: passwordField.beginningOfDocument, to: $0.end) }
        passwordField.isSecureTextEntry.toggle()
        updatePasswordVisibilityButton()
        if passwordField.text != savedText {
            passwordField.text = savedText
        }
        if let startOffset, let endOffset,
           let start = passwordField.position(from: passwordField.beginningOfDocument, offset: startOffset),
           let end = passwordField.position(from: passwordField.beginningOfDocument, offset: endOffset) {
            passwordField.selectedTextRange = passwordField.textRange(from: start, to: end)
        }
    }

    @objc private func passwordToggleTapped() {
        guard !didConclude, !isLoginInFlight else { return }
        isPasswordMode.toggle()
        // B15：密码模式可以改邮箱。切回时只恢复同一地址的验证码和倒计时。
        if !isPasswordMode && !matchesSubmittedEmail() {
            resetCodeChallenge()
        }
        clearErrors()
        updateStepUI()
        if isPasswordMode {
            passwordField.becomeFirstResponder()
        } else if step == .code {
            codeField.becomeFirstResponder()
        } else {
            emailField.becomeFirstResponder()
        }
    }

    @objc private func textChanged(_ sender: UITextField) {
        // 改哪一格清哪一格的错误（改对了旧红字不留着）；其余格错误不动。
        switch sender {
        case emailField:
            if isVerifying {
                emailField.text = submittedEmail
                return
            }
            if !isPasswordMode && (isSendingCode || step == .code) && !matchesSubmittedEmail() {
                resetCodeChallenge()
                updateStepUI()
            }
            emailErrorLabel.text = nil
            emailErrorLabel.isHidden = true
            emailContainer.isError = false
            emailField.accessibilityHint = nil
        case codeField:
            codeErrorLabel.text = nil
            codeErrorLabel.isHidden = true
            codeContainer.isError = false
            codeField.accessibilityHint = nil
        case passwordField:
            passwordErrorLabel.text = nil
            passwordErrorLabel.isHidden = true
            passwordContainer.isError = false
            passwordField.accessibilityHint = nil
        default:
            break
        }
        updateButtonStates()
    }

    @objc private func codeAccessoryDone() {
        codeField.resignFirstResponder()
    }

    @objc private func agreeCheckboxTapped() {
        hasAgreedToLegal.toggle()
        agreeCheckboxCheck.isHidden = !hasAgreedToLegal
        agreeCheckboxBox.backgroundColor = hasAgreedToLegal ? BearyColors.orange : .clear
        agreeCheckboxBox.layer.bearyDynamicBorderColor = hasAgreedToLegal ? BearyColors.orange : BearyColors.gray
        agreeCheckboxButton.accessibilityTraits = hasAgreedToLegal ? [.button, .selected] : [.button]
        if hasAgreedToLegal {
            agreeErrorLabel.text = nil
            agreeErrorLabel.isHidden = true
        }
    }

    /// 勾选行文案「我已阅读并同意《隐私政策》和《用户协议》」，两个
    /// 协议名是真链接（App 内原生法律页打开，欢迎页同款）。
    private func configureAgreeLegalLine() {
        agreeLegalLabel.translatesAutoresizingMaskIntoConstraints = false
        agreeLegalLabel.isEditable = false
        agreeLegalLabel.isScrollEnabled = false
        agreeLegalLabel.isSelectable = false
        agreeLegalLabel.backgroundColor = UIColor.clear
        agreeLegalLabel.textContainerInset = UIEdgeInsets.zero
        agreeLegalLabel.textContainer.lineFragmentPadding = 0
        agreeLegalLabel.font = BearyDynamicType.welcomeLegalFont()
        agreeLegalLabel.adjustsFontForContentSizeCategory = true
        agreeLegalLabel.textColor = BearyColors.gray
        // 与欢迎页同款：协议链接灰字无下划线（预览定版），全 App 同一形制。
        agreeLegalLabel.linkTextAttributes = [.foregroundColor: BearyColors.gray]
        let fullText = NSLocalizedString("login.email.agree", comment: "")
        let attributed = NSMutableAttributedString(string: fullText, attributes: [
            .font: BearyDynamicType.welcomeLegalFont(),
            .foregroundColor: BearyColors.gray,
        ])
        let privacyWord = NSLocalizedString("login.welcome.legal_privacy_word", comment: "")
        let privacyRange = (fullText as NSString).range(of: privacyWord)
        if privacyRange.location != NSNotFound, let privacyURL = URL(string: "https://teddyhn.com/privacy") {
            attributed.addAttribute(.link, value: privacyURL, range: privacyRange)
        }
        let termsWord = NSLocalizedString("login.welcome.legal_terms_word", comment: "")
        let termsRange = (fullText as NSString).range(of: termsWord)
        if termsRange.location != NSNotFound, let termsURL = URL(string: "https://teddyhn.com/terms") {
            attributed.addAttribute(.link, value: termsURL, range: termsRange)
        }
        agreeLegalLabel.attributedText = attributed
        agreeLegalLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(agreeLegalTextTapped(_:))))
        agreeLegalLabel.isAccessibilityElement = true
        agreeLegalLabel.accessibilityLabel = fullText
        agreeLegalLabel.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: NSLocalizedString("login.welcome.legal_open_privacy", comment: ""), target: self, selector: #selector(openPrivacyFromAccessibility)),
            UIAccessibilityCustomAction(name: NSLocalizedString("login.welcome.legal_open_terms", comment: ""), target: self, selector: #selector(openTermsFromAccessibility)),
        ]
    }

    @objc private func agreeLegalTextTapped(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: agreeLegalLabel)
        let index = agreeLegalLabel.layoutManager.characterIndex(for: point, in: agreeLegalLabel.textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        let textLength = (agreeLegalLabel.attributedText?.string as NSString?)?.length ?? 0
        if index < textLength, let attributed = agreeLegalLabel.attributedText,
           let url = attributed.attribute(.link, at: index, effectiveRange: nil) as? URL {
            openLegalPage(url: url)
        }
    }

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
        let vc = BearyLegalTextViewController(pageTitle: title, document: doc)
        self.legalTextEdgeDismiss = bearyAttachFullscreenEdgeDismiss(to: vc)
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

    @objc private func actionButtonTapped() {
        guard !didConclude, !isLoginInFlight else { return }
        guard hasAgreedToLegal else {
            agreeErrorLabel.text = NSLocalizedString("login.email.agree_required", comment: "")
            agreeErrorLabel.isHidden = false
            agreeCheckboxButton.accessibilityHint = NSLocalizedString("login.email.agree_required", comment: "")
            UIAccessibility.post(notification: .announcement,
                                 argument: NSLocalizedString("login.email.agree_required", comment: ""))
            return
        }
        if isPasswordMode {
            passwordLoginTapped()
            return
        }
        switch step {
        case .email:
            sendCodeTapped()
        case .code:
            loginTapped()
        }
    }

    // MARK: - 发验证码（第一步）

    private func sendCodeTapped() {
        guard !isSendingCode else { return }
        let email = normalizedEmail()
        guard isEmailValid(email) else {
            showError(NSLocalizedString("login.email.invalid_email", comment: ""), field: .email)
            emailField.becomeFirstResponder()
            return
        }
        requestCode(email: email, isResend: false)
    }

    @objc private func resendButtonTapped() {
        guard !didConclude, !isLoginInFlight, !isPasswordMode, step == .code,
              countdownSeconds <= 0, !isSendingCode else { return }
        guard matchesSubmittedEmail() else {
            changeEmailTapped()
            return
        }
        requestCode(email: submittedEmail, isResend: true)
    }

    private func requestCode(email: String, isResend: Bool) {
        // 取消后旧请求仍可能回调，A → B → A 时不能只按地址判断。
        let requestID = UUID()
        pendingSendID = requestID
        submittedEmail = email
        updateButtonStates()
        sendCodeTask = BearyAPI.shared.sendCode(email: email) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self, strongSelf.pendingSendID == requestID else { return }
                strongSelf.pendingSendID = nil
                strongSelf.sendCodeTask = nil
                guard !strongSelf.didConclude else { return }
                if !strongSelf.isPasswordMode && !strongSelf.matchesSubmittedEmail() {
                    strongSelf.changeEmailTapped()
                    return
                }
                strongSelf.updateButtonStates()
                let field: Field = isResend ? .code : .email
                switch result {
                case .success:
                    strongSelf.step = .code
                    strongSelf.codeStatusLabel.text = String(format: NSLocalizedString("login.email.code_sent_to", comment: ""), strongSelf.maskedEmail(email))
                    strongSelf.startCountdown()
                    guard !isResend, !strongSelf.isPasswordMode else { return }
                    strongSelf.clearErrors()
                    strongSelf.updateStepUI()
                    strongSelf.codeField.becomeFirstResponder()
                case .failure where strongSelf.isPasswordMode:
                    // 迟到的发码错误不能覆盖密码页的提示或播报。
                    break
                case .failure(.cancelled):
                    break
                case .failure(.server(let message, _)):
                    strongSelf.showError(message, field: field)
                case .failure(.network):
                    strongSelf.showError(NSLocalizedString("common.network_unstable", comment: ""), field: field)
                case .failure:
                    strongSelf.showError(NSLocalizedString("login.email.send_code_failed", comment: ""), field: field)
                }
            }
        }
    }

    private func startCountdown() {
        countdownTimer?.invalidate()
        countdownDeadline = ContinuousClock().now.advanced(by: .seconds(60))
        refreshCountdown()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let strongSelf = self else { timer.invalidate(); return }
            strongSelf.refreshCountdown()
        }
    }

    @objc private func refreshVisibleCountdown(_ notification: Notification) {
        refreshCountdown()
    }

    private func refreshCountdown() {
        guard let deadline = countdownDeadline else { return }
        let remaining = ContinuousClock().now.duration(to: deadline)
        if remaining > .zero {
            let components = remaining.components
            countdownSeconds = Int(components.seconds) + (components.attoseconds > 0 ? 1 : 0)
        } else {
            countdownSeconds = 0
            countdownDeadline = nil
            countdownTimer?.invalidate()
            countdownTimer = nil
        }
        updateResendButton()
    }

    private func updateResendButton() {
        if countdownSeconds > 0 {
            resendButton.isEnabled = false
            resendButton.setTitle(String(format: NSLocalizedString("login.email.resend_in_seconds", comment: ""), countdownSeconds), for: .normal)
            resendButton.setTitleColor(BearyColors.gray, for: .normal)
        } else {
            resendButton.isEnabled = true
            resendButton.setTitle(NSLocalizedString("login.email.resend", comment: ""), for: .normal)
            resendButton.setTitleColor(BearyColors.deepBlueText, for: .normal)
        }
    }

    // MARK: - 验证码登录（第二步）

    private func loginTapped() {
        guard matchesSubmittedEmail() else {
            changeEmailTapped()
            return
        }
        let email = submittedEmail
        guard isEmailValid(email) else {
            showError(NSLocalizedString("login.email.invalid_email", comment: ""), field: .email)
            return
        }
        let code = (codeField.text ?? "").trimmed
        guard !code.isEmpty else {
            showError(NSLocalizedString("login.email.empty_code", comment: ""), field: .code)
            codeField.becomeFirstResponder()
            return
        }
        isVerifying = true
        updateButtonStates()
        verify(email: email, code: code)
    }

    private func verify(email: String, code: String) {
        loggedInIsNew = false
        verifyTask = BearyAPI.shared.verify(
            email: email,
            code: code,
            dev: deviceSignals()
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.verifyTask = nil
                strongSelf.isVerifying = false
                strongSelf.updateButtonStates()
                switch result {
                case .success(let resp):
                    if resp.ok == true {
                        strongSelf.loggedInIsNew = resp.isNew ?? false
                        guard !strongSelf.didConclude else { return }
                        strongSelf.didConclude = true
                        strongSelf.onLoggedIn?(nil)
                        BearySoundPlayer.play(.loginChime)
                    } else {
                        strongSelf.showError(resp.message.nonBlank ?? resp.error.nonBlank ?? NSLocalizedString("login.email.verify_failed", comment: ""), field: .code)
                    }
                case .failure(.cancelled):
                    break
                case .failure(.server(let message, _)):
                    strongSelf.showError(message, field: .code)
                case .failure(.network):
                    strongSelf.showError(NSLocalizedString("common.network_unstable", comment: ""), field: .code)
                case .failure:
                    strongSelf.showError(NSLocalizedString("login.email.verify_failed", comment: ""), field: .code)
                }
            }
        }
    }

    // MARK: - 密码登录（demo 账号专用）

    /// 密码登录入口：邮箱沿用验码同款前置校验；密码只判非空，
    /// 长度与字符集由服务端定，客户端不前置拦截；邀请码不参与本路。
    private func passwordLoginTapped() {
        let email = normalizedEmail()
        guard isEmailValid(email) else {
            showError(NSLocalizedString("login.password.invalid_email", comment: ""), field: .email)
            return
        }
        let password = passwordField.text ?? ""
        guard !password.isEmpty else {
            showError(NSLocalizedString("login.password.empty", comment: ""), field: .password)
            return
        }
        isPasswordLoggingIn = true
        updateButtonStates()
        loginPassword(email: email, password: password)
    }

    private func loginPassword(email: String, password: String) {
        loggedInIsNew = false
        passwordLoginTask = BearyAPI.shared.loginPassword(
            email: email,
            password: password,
            dev: deviceSignals()
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.passwordLoginTask = nil
                strongSelf.isPasswordLoggingIn = false
                strongSelf.updateButtonStates()
                switch result {
                case .success(let resp):
                    if resp.ok == true {
                        strongSelf.loggedInIsNew = resp.isNew ?? false
                        BearySoundPlayer.play(.loginChime)
                        guard !strongSelf.didConclude else { return }
                        strongSelf.didConclude = true
                        strongSelf.onLoggedIn?(nil)
                    } else {
                        strongSelf.showError(resp.message.nonBlank ?? resp.error.nonBlank ?? NSLocalizedString("login.password.incorrect", comment: ""), field: .password)
                    }
                case .failure(.cancelled):
                    break
                case .failure(.server(let message, _)):
                    strongSelf.showError(message.nonBlank ?? NSLocalizedString("login.password.incorrect", comment: ""), field: .password)
                case .failure(.network):
                    strongSelf.showError(NSLocalizedString("common.network_unstable", comment: ""), field: .password)
                case .failure:
                    strongSelf.showError(NSLocalizedString("login.password.incorrect", comment: ""), field: .password)
                }
            }
        }
    }

    // MARK: - 校验与文案

    private enum Field { case email, code, password }

    private func normalizedEmail() -> String {
        return (emailField.text ?? "").trimmed.lowercased()
    }

    private func isEmailValid(_ email: String) -> Bool {
        return email.range(of: "^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", options: .regularExpression) != nil
    }

    private func maskedEmail(_ email: String) -> String {
        let parts = email.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let first = parts[0].first else { return email }
        return "\(first)***@\(parts[1])"
    }

    private func deviceSignals() -> [String: Any] {
        // w／h 取本窗所在屏幕（多场景下即本 App 所在屏，全屏时与主屏同值），
        // 未进窗时取已布局的 view 宽高；d 取当前 trait 的 displayScale。
        let bounds = view.window?.windowScene?.screen.bounds ?? view.bounds
        return ["w": Int(bounds.width), "h": Int(bounds.height), "d": Double(view.traitCollection.displayScale), "model": BearyAPI.deviceModelName()]
    }

    /// 字段级错误：只标对应框下方的红字＋红边，其余框清掉。
    private func showError(_ message: String, field: Field) {
        let message = message.nonBlank ?? NSLocalizedString("common.network_unstable", comment: "")
        BearyHaptics.rejectionWarning()
        clearErrors()
        switch field {
        case .email:
            emailErrorLabel.text = message
            BearyMotion.setHidden(false, on: emailErrorLabel)
            emailContainer.isError = true
        case .code:
            codeErrorLabel.text = message
            BearyMotion.setHidden(false, on: codeErrorLabel)
            codeContainer.isError = true
        case .password:
            passwordErrorLabel.text = message
            BearyMotion.setHidden(false, on: passwordErrorLabel)
            passwordContainer.isError = true
        }
        // 错误出现时把对应框滚到可见处（键盘可能盖住它）。
        let target: UIView
        let targetField: UITextField
        switch field {
        case .email: target = emailContainer; targetField = emailField
        case .code: target = codeContainer; targetField = codeField
        case .password: target = passwordContainer; targetField = passwordField
        }
        scrollView.scrollRectToVisible(target.frame, animated: BearyMotion.animated(true))
        // p3-11：行内红字读屏感知不到——出现时播报一次，并把错误
        // 挂到对应字段的 hint 上，滑到字段时能再听到是哪一格错了。
        targetField.accessibilityHint = message
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func clearErrors() {
        emailErrorLabel.text = nil
        emailErrorLabel.isHidden = true
        emailContainer.isError = false
        codeErrorLabel.text = nil
        codeErrorLabel.isHidden = true
        codeContainer.isError = false
        passwordErrorLabel.text = nil
        passwordErrorLabel.isHidden = true
        passwordContainer.isError = false
        emailField.accessibilityHint = nil
        codeField.accessibilityHint = nil
        passwordField.accessibilityHint = nil
    }

    // MARK: - 键盘

    /// 键盘帧转视图坐标后算与滚动区的实际遮挡，跟随系统时长与曲线；
    /// 浮动／分屏键盘不再按全高垫 inset（旧登录页同款口径）。
    @objc private func keyboardWillShow(_ notification: Notification) {
        guard let value = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        let frameInView = view.convert(value.cgRectValue, from: nil)
        // 2026-12-14 键盘批统一口径：inset = 遮挡 + 12（KeyboardInset 内算），
        // 焦点框滚到距键盘顶 ≥24。主按钮已入栈（2026-12-21 预览定版），
        // 下半屏留给键盘：键盘在时 return 键提交，收键盘或滚动可达主按钮。
        view.layoutIfNeeded()
        let focusedField = [emailField, codeField, passwordField].first { $0.isFirstResponder }
        let focusedRect = focusedField.map { field in view.convert(field.bounds, from: field) }
        KeyboardInset.apply(to: scrollView, keyboardFrame: frameInView, focusedRect: focusedRect, in: view, note: notification) { [weak self] in
            self?.view.layoutIfNeeded()
        }
    }

    @objc private func keyboardWillHide(_ notification: Notification) {
        KeyboardInset.reset(scrollView, note: notification) { [weak self] in
            self?.view.layoutIfNeeded()
        }
    }
}

// MARK: - UITextFieldDelegate

extension BearyEmailLoginViewController: UITextFieldDelegate {
    /// B15：验证码步邮箱只展示、不可编辑——验证用的是发码时的
    /// submittedEmail，框里改了也不验新邮箱，所见与所验不一致；
    /// 改邮箱只走「更换邮箱」回第一步。外观不变，只拦开始编辑。
    func textFieldShouldBeginEditing(_ textField: UITextField) -> Bool {
        if textField == emailField, step == .code, !isPasswordMode {
            return false
        }
        return true
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField == emailField {
            if isPasswordMode {
                passwordField.becomeFirstResponder()
            } else if step == .email {
                actionButtonTapped()
            } else {
                codeField.becomeFirstResponder()
            }
            return true
        }
        if textField == codeField {
            actionButtonTapped()
            return true
        }
        if textField == passwordField {
            actionButtonTapped()
            return true
        }
        return true
    }
}
