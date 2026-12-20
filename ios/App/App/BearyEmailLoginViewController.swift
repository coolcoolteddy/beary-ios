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
    /// C7（完整复查）：821 断点——仅 iPad 且宽 ≥821 时内容列 432 居中（登录表单列，2026-12-17 Li 定）；432 上限只在宽屏激活。
    private var contentWidthCap: NSLayoutConstraint?
    private var actionButtonWidthCap: NSLayoutConstraint?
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
    private let passwordErrorLabel = UILabel()
    /// 错误行两行最小高约束（布局补修，见 reserveErrorRow）；字号变化时
    /// 在 viewDidLayoutSubviews 按 caption 行高同步。
    private var errorRowMinHeightConstraints: [UILabel: NSLayoutConstraint] = [:]

    private let actionButton = BearyHit44Button()
    /// E3：贴底主按钮的底部约束（预览 v3 底 44；键盘弹出时再上抬遮挡高度，收起时回 −44）。
    private var actionButtonBottomConstraint: NSLayoutConstraint?
    private let changeEmailButton = BearyHit44Button()
    private let passwordToggleButton = BearyHit44Button()
    /// E3：栈底空白块（56 按钮＋44 底隙＋16 呼吸＝116），防小字行滚到固定按钮底下被盖住。
    private let bottomSpacerView = UIView()

    private lazy var codeAccessoryToolbar: UIToolbar = {
        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        let done = UIBarButtonItem(title: NSLocalizedString("login.email.done", comment: ""), style: .done, target: self, action: #selector(codeAccessoryDone))
        toolbar.items = [UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil), done]
        return toolbar
    }()

    // MARK: - 状态

    private var isSendingCode = false
    private var isVerifying = false
    private var isPasswordLoggingIn = false
    /// B14：结论只认第一个——关闭后成功回调、成功后关闭都不再发。
    private var didConclude = false
    /// 验码／密码登录在途（欢迎页据此拦左边缘右滑关闭）。
    var isLoginInFlight: Bool { isVerifying || isPasswordLoggingIn }
    private var countdownTimer: Timer?
    private var countdownSeconds = 0
    private var sendCodeTask: URLSessionDataTask?
    private var verifyTask: URLSessionDataTask?
    private var passwordLoginTask: URLSessionDataTask?
    /// 本次验证码发给了哪个邮箱（重发／校验都用它，不重读输入框）。
    private var submittedEmail = ""

    // E1：本页按预览 v3 固定为 sheet 形态。呈现方（BearyWelcomeViewController）
    // 在 present 前把本页设为 .fullScreen；这里用计算属性 override 把形态钉回
    // .pageSheet，抓手＋× 的 sheet 形态不依赖调用点。只改本文件，不碰欢迎页
    //（欢迎页另有 W1–W11 一批改动在修，避开同文件冲突）。
    override var modalPresentationStyle: UIModalPresentationStyle {
        get { .pageSheet }
        set { super.modalPresentationStyle = .pageSheet }
    }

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
        // E1：sheet 配置（预览 v3：带抓手、.large() 单档）。
        if let sheet = sheetPresentationController {
            sheet.prefersGrabberVisible = true
            sheet.detents = [.large()]
        }
        buildLayout()
        configureFields()
        updateStepUI()
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        emailField.becomeFirstResponder()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // C7：821 断点——仅 iPad 且宽 ≥821 时内容列 432 居中，状态不变不开关，避免布局循环（反馈页同款）。
        let wide = BearyDesktop.isWide(view.bounds.width)
        if wide != emailColumnIsWide {
            emailColumnIsWide = wide
            contentWidthCap?.isActive = wide
            actionButtonWidthCap?.isActive = wide
        }
        // 错误行两行预留高随 Dynamic Type 同步（同值不重设、不成布局环）。
        let errorRowMinHeight = emailErrorLabel.font.lineHeight * 2
        for constraint in errorRowMinHeightConstraints.values where constraint.constant != errorRowMinHeight {
            constraint.constant = errorRowMinHeight
        }
    }

    deinit {
        countdownTimer?.invalidate()
        sendCodeTask?.cancel()
        verifyTask?.cancel()
        passwordLoginTask?.cancel()
    }

    // MARK: - 布局

    private func buildLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        view.addSubview(scrollView)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = BearySpace.md
        scrollView.addSubview(contentStack)
        // C7：iPad 432 居中（含 999 宽度等式钉常态宽防压塌，750 与标签
        // 压缩阻力同级；432 上限只在宽屏激活，见 viewDidLayoutSubviews）。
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
            // 信封顶边距 sheet 顶 63（预览：14 抓手区＋5 抓手＋44 间距）。
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 63),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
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
            closeButton.topAnchor.constraint(equalTo: view.topAnchor, constant: 26),
            closeButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -22),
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
        emailErrorLabel.text = " " // 空格占位＋两行最小高（布局补修，见 reserveErrorRow）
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
        resendButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
        resendButton.addTarget(self, action: #selector(resendButtonTapped), for: .touchUpInside)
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

        // E3：主按钮（墨底、圆角 single 12）改贴底固定：第一步「下一步」，第二步／密码模式「登录」。
        // 左右 26、底 44、高 56（登录钮定版）；键盘弹出时底部约束再上抬遮挡高度（见键盘处理）。
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.titleLabel?.font = BearyDynamicType.buttonFont()
        // UI 审查二轮 A3：竖向内边距让 intrinsic 随字号长（默认约 44＜56，视觉不变）。
        actionButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.md, left: 0, bottom: BearySpace.md, right: 0)
        actionButton.layer.cornerRadius = BearyCorners.single
        actionButton.clipsToBounds = true
        actionButton.bearyAddPressFeedback()
        actionButton.addTarget(self, action: #selector(actionButtonTapped), for: .touchUpInside)
        view.addSubview(actionButton)
        let actionButtonBottom = actionButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -44)
        actionButtonBottomConstraint = actionButtonBottom
        // iPad 宽屏主钮同走 432 居中列（与表单列对齐）；窄屏左右 26 全宽。
        let actionWidthEquality = actionButton.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -52)
        actionWidthEquality.priority = UILayoutPriority(999)
        actionButtonWidthCap = actionButton.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.loginColumnWidth)
        actionButtonWidthCap?.isActive = false
        NSLayoutConstraint.activate([
            actionButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            actionButton.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 26),
            actionButton.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -26),
            actionWidthEquality,
            actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
            actionButtonBottom,
        ])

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
        agreeCheckboxCheck.tintColor = BearyColors.bg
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
        agreeErrorLabel.text = " " // 空格占位＋两行最小高（布局补修，见 reserveErrorRow）
        contentStack.addArrangedSubview(agreeErrorLabel)

        // 更换邮箱（第二步）与密码模式切换（底部小字）。
        changeEmailButton.translatesAutoresizingMaskIntoConstraints = false
        changeEmailButton.setTitle(NSLocalizedString("login.email.change_email", comment: ""), for: .normal)
        changeEmailButton.setTitleColor(BearyColors.gray, for: .normal)
        changeEmailButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
        changeEmailButton.addTarget(self, action: #selector(changeEmailTapped), for: .touchUpInside)
        changeEmailButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        contentStack.addArrangedSubview(changeEmailButton)

        passwordToggleButton.translatesAutoresizingMaskIntoConstraints = false
        passwordToggleButton.setTitleColor(BearyColors.gray, for: .normal)
        passwordToggleButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
        passwordToggleButton.addTarget(self, action: #selector(passwordToggleTapped), for: .touchUpInside)
        passwordToggleButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        contentStack.addArrangedSubview(passwordToggleButton)

        // E3：栈底留 116pt 空白，防小字行滚到固定按钮底下被盖住。
        bottomSpacerView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(bottomSpacerView)
        NSLayoutConstraint.activate([
            bottomSpacerView.heightAnchor.constraint(equalToConstant: 116),
        ])

        // mail→标题间距按预览 v3 改为 24（原 sm 8；预览 CSS margin-top 24）。
        contentStack.setCustomSpacing(BearySpace.xxl, after: mailWrap)
        contentStack.setCustomSpacing(BearySpace.xxl, after: titleLabel)
        contentStack.setCustomSpacing(BearySpace.xxl, after: emailErrorLabel)
        contentStack.setCustomSpacing(BearySpace.xxl, after: codeErrorLabel)
        contentStack.setCustomSpacing(BearySpace.xxl, after: passwordErrorLabel)
        contentStack.setCustomSpacing(BearySpace.sm, after: changeEmailButton)
        // 布局补修：四处错误行恒预留两行高——长错误（英文/大字号换行到
        // 两行）只在预留高内换字，不顶下方行；一行错误也不塌回一行。
        // 最小高按 caption 行高算、随字号同步（viewDidLayoutSubviews），
        // 不写死 pt；超两行的极长错误仍长高保全文可读，不截断。
        for label in [emailErrorLabel, codeErrorLabel, passwordErrorLabel, agreeErrorLabel] {
            let minHeight = label.heightAnchor.constraint(greaterThanOrEqualToConstant: label.font.lineHeight * 2)
            // 非当前步骤的错误行隐藏时最小高须停用，否则隐藏行仍占两行高
            // （reserveErrorRow 随步骤开关同步，见下）。
            minHeight.isActive = !label.isHidden
            errorRowMinHeightConstraints[label] = minHeight
        }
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
            autocapitalizationType: .none,
            returnKeyType: .go,
            textContentType: .password,
            delegate: self,
            changeTarget: self,
            changeAction: #selector(textChanged(_:))
        )
        emailField.accessibilityLabel = NSLocalizedString("login.email.email_placeholder", comment: "")
        codeField.accessibilityLabel = NSLocalizedString("login.email.code_placeholder", comment: "")
        passwordField.accessibilityLabel = NSLocalizedString("login.password.label", comment: "")
        passwordField.isSecureTextEntry = true
    }

    // MARK: - 步骤与模式切换

    /// 按步骤／模式显隐各组：第一步只邮箱框；第二步验证码框＋状态行；
    /// 密码模式只邮箱框＋密码框。切模式时清旧行内文案。
    /// 布局跳动批 15＋补修：错误行预留两行高度（最小高约束，见
    /// buildLayout 末尾）——当前步骤的错误 label 恒占位（无错误时空格
    /// 占位），长错误换行到两行只换字、不顶下方行；非当前步骤
    /// 的错误行随其输入框一并收起。空格占位对读屏不可见（无文本内容）。
    private func reserveErrorRow(_ label: UILabel, active: Bool) {
        errorRowMinHeightConstraints[label]?.isActive = active
        if active {
            if label.text?.isEmpty ?? true { label.text = " " }
            label.isHidden = false
        } else {
            label.isHidden = true
        }
    }

    private func updateStepUI() {
        let isCodeStep = step == .code && !isPasswordMode
        emailContainer.isHidden = false
        reserveErrorRow(emailErrorLabel, active: true)
        BearyMotion.setHidden(!isCodeStep, on: codeContainer)
        BearyMotion.setHidden(!isCodeStep, on: codeStatusRow)
        reserveErrorRow(codeErrorLabel, active: isCodeStep)
        BearyMotion.setHidden(!isPasswordMode, on: passwordContainer)
        reserveErrorRow(passwordErrorLabel, active: isPasswordMode)
        reserveErrorRow(agreeErrorLabel, active: true)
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
        onCancelled?()
    }

    @objc private func changeEmailTapped() {
        step = .email
        countdownTimer?.invalidate()
        countdownTimer = nil
        updateStepUI()
        emailField.becomeFirstResponder()
    }

    @objc private func passwordToggleTapped() {
        isPasswordMode.toggle()
        clearErrors()
        updateStepUI()
        if isPasswordMode {
            passwordField.becomeFirstResponder()
        } else {
            emailField.becomeFirstResponder()
        }
    }

    @objc private func textChanged(_ sender: UITextField) {
        // 改哪一格清哪一格的错误（改对了旧红字不留着）；其余格错误不动。
        switch sender {
        case emailField:
            emailErrorLabel.text = " "
            emailContainer.isError = false
            emailField.accessibilityHint = nil
        case codeField:
            codeErrorLabel.text = " "
            codeContainer.isError = false
            codeField.accessibilityHint = nil
        case passwordField:
            passwordErrorLabel.text = " "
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
            agreeErrorLabel.text = " "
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
        agreeLegalLabel.linkTextAttributes = [.foregroundColor: BearyColors.gray, .underlineStyle: NSUnderlineStyle.single.rawValue]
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

    @objc private func actionButtonTapped() {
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
        let email = normalizedEmail()
        guard isEmailValid(email) else {
            showError(NSLocalizedString("login.email.invalid_email", comment: ""), field: .email)
            emailField.becomeFirstResponder()
            return
        }
        submittedEmail = email
        isSendingCode = true
        updateButtonStates()
        sendCodeTask = BearyAPI.shared.sendCode(email: email) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.sendCodeTask = nil
                strongSelf.isSendingCode = false
                strongSelf.updateButtonStates()
                switch result {
                case .success:
                    strongSelf.step = .code
                    strongSelf.clearErrors()
                    strongSelf.codeStatusLabel.text = String(format: NSLocalizedString("login.email.code_sent_to", comment: ""), strongSelf.maskedEmail(email))
                    strongSelf.updateStepUI()
                    strongSelf.startCountdown()
                    strongSelf.codeField.becomeFirstResponder()
                case .failure(.cancelled):
                    break
                case .failure(.server(let message, _)):
                    strongSelf.showError(message, field: .email)
                case .failure(.network):
                    strongSelf.showError(NSLocalizedString("common.network_unstable", comment: ""), field: .email)
                case .failure:
                    strongSelf.showError(NSLocalizedString("login.email.send_code_failed", comment: ""), field: .email)
                }
            }
        }
    }

    @objc private func resendButtonTapped() {
        guard countdownSeconds <= 0, !submittedEmail.isEmpty, !isSendingCode else { return }
        isSendingCode = true
        updateButtonStates()
        sendCodeTask = BearyAPI.shared.sendCode(email: submittedEmail) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.sendCodeTask = nil
                strongSelf.isSendingCode = false
                strongSelf.updateButtonStates()
                switch result {
                case .success:
                    strongSelf.codeStatusLabel.text = String(format: NSLocalizedString("login.email.code_sent_to", comment: ""), strongSelf.maskedEmail(strongSelf.submittedEmail))
                    strongSelf.startCountdown()
                case .failure(.cancelled):
                    break
                case .failure(.server(let message, _)):
                    strongSelf.showError(message, field: .code)
                case .failure(.network):
                    strongSelf.showError(NSLocalizedString("common.network_unstable", comment: ""), field: .code)
                case .failure:
                    strongSelf.showError(NSLocalizedString("login.email.send_code_failed", comment: ""), field: .code)
                }
            }
        }
    }

    private func startCountdown() {
        countdownTimer?.invalidate()
        countdownSeconds = 60
        updateResendButton()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let strongSelf = self else { timer.invalidate(); return }
            strongSelf.countdownSeconds -= 1
            if strongSelf.countdownSeconds <= 0 {
                timer.invalidate()
                strongSelf.countdownTimer = nil
            }
            strongSelf.updateResendButton()
        }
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
        let email = submittedEmail.isEmpty ? normalizedEmail() : submittedEmail
        guard isEmailValid(email) else {
            showError(NSLocalizedString("login.email.invalid_email", comment: ""), field: .email)
            return
        }
        let code = (codeField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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
                        strongSelf.showError(resp.message ?? resp.error ?? NSLocalizedString("login.email.verify_failed", comment: ""), field: .code)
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
                        strongSelf.showError(resp.message ?? resp.error ?? NSLocalizedString("login.password.incorrect", comment: ""), field: .password)
                    }
                case .failure(.cancelled):
                    break
                case .failure(.server(let message, _)):
                    strongSelf.showError(message.isEmpty ? NSLocalizedString("login.password.incorrect", comment: "") : message, field: .password)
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
        return (emailField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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
        emailErrorLabel.text = " "
        emailContainer.isError = false
        codeErrorLabel.text = " "
        codeContainer.isError = false
        passwordErrorLabel.text = " "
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
        // 贴底主钮距键盘顶 8（原悬空 44）；焦点框滚到距键盘顶 ≥24。
        // 浮动键盘遮挡计 0，主钮回底隙 44 定版位，不被浮动键盘顶走。
        let occlusion = KeyboardInset.occlusionAboveSafeArea(forKeyboardFrame: frameInView, in: view)
        view.layoutIfNeeded()
        let focusedField = [emailField, codeField, passwordField].first { $0.isFirstResponder }
        // 焦点矩形向下扩 52：贴底主钮高 56、距键盘顶 8，钮顶在键盘顶上
        // 64；扩后滚距 = 24 + 52，字段底落在钮顶上方 12，不被主钮盖住。
        let focusedRect = focusedField.map { field -> CGRect in
            var rect = view.convert(field.bounds, from: field)
            rect.size.height += 52
            return rect
        }
        KeyboardInset.apply(to: scrollView, keyboardFrame: frameInView, focusedRect: focusedRect, in: view, note: notification) { [weak self] in
            self?.actionButtonBottomConstraint?.constant = occlusion > 0 ? -(occlusion + KeyboardInset.inputBarTopGap) : -44
            self?.view.layoutIfNeeded()
        }
    }

    @objc private func keyboardWillHide(_ notification: Notification) {
        KeyboardInset.reset(scrollView, note: notification) { [weak self] in
            // E3：键盘收起，主按钮回到底隙 44。
            self?.actionButtonBottomConstraint?.constant = -44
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
