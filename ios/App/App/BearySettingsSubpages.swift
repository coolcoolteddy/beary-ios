import UIKit

/// 设置子页布局守卫（116 真机：设置页点进的子页顶栏落到屏中部、正文全空）。
/// 115 设置页本身已有同款守卫（#352，其注释自认根因未证实：呈现时 view 帧／
/// 安全区异常把顶栏顶到屏中部），但子页一律没有——子页与设置页同款
/// fullScreen + fadeRise 呈现，同一呈现异常落到子页身上时无任何复位。
/// 守卫只做三件事（每出现一次、在首次布局时跑一次）：
/// ① view.frame 偏离窗口 bounds >0.5pt → 复位回窗口 bounds；
/// ② view.transform 非单位阵（转场中断残留位移）→ 清掉；
/// ③ 顶栏 minY 偏离 safeAreaInsets.top >20pt → 重布局一次。
/// 不重建节点、不重播动效、不改数据与门控。评估与否、触发与否各记 [Diag]
/// 一行，复现时凭日志一次定位是帧、位移还是约束问题。
/// 117 真机教训：首次布局常落在转场动画中途（此时帧还是对的），一次性评估
/// 随即消费掉；偏移若落在呈现完成、后一次布局解析之后，就再也不会被校正——
/// 截图 5 页（标题落屏中、正文全空）正是终态偏离、守卫已 spent 的样子。
/// 因此呈现完成时（viewDidAppear）必须再跑一次：applyAfterAppearance 不受
/// didEvaluate 限制，复位后才算评估完成；动画已结束，复位无视觉跳变。
final class BearySubpageLayoutGuard {
    private var didEvaluate = false
    func resetForAppearance() { didEvaluate = false }
    /// 呈现完成时的再评估：先复位再跑，与 viewDidLayoutSubviews 的那次无关。
    @discardableResult
    func applyAfterAppearance(page: String, view: UIView, topView: UIView?, contentViews: [UIView] = [], presentation: String? = nil) -> Bool {
        didEvaluate = false
        return applyIfNeeded(page: page, view: view, topView: topView, contentViews: contentViews, presentation: presentation)
    }
    @discardableResult
    func applyIfNeeded(page: String, view: UIView, topView: UIView?, contentViews: [UIView] = [], presentation: String? = nil) -> Bool {
        guard !didEvaluate, let window = view.window else { return false }
        let bounds = window.bounds
        guard bounds.width > 0, bounds.height > 0, view.bounds.width > 0 else { return false }
        didEvaluate = true
        let frameOff = abs(view.frame.origin.x) > 0.5 || abs(view.frame.origin.y) > 0.5
            || abs(view.frame.width - bounds.width) > 0.5 || abs(view.frame.height - bounds.height) > 0.5
        let transformOff = !view.transform.isIdentity
        let topOff = topView.map { abs($0.frame.minY - view.safeAreaInsets.top) > 20 } ?? false
        // 118 真机教训：三项全通过仍可能坏——坏的是顶栏高度（顶栏顶正常、
        // 高度吃掉全部可用高度、内容区高度归零），三项里没有一项量高度。
        // 故日志必须记顶栏高度与内容区帧，一次定位到底是帧、位移、顶栏位置
        // 还是顶栏高度/内容区高度问题；高度本身由约束上界治（见
        // BearySubpageTopBarHeight），守卫只记不治，不再加一层通用守卫。
        let topHeightOff = topView.map { $0.frame.height > BearySubpageTopBarHeight.max } ?? false
        let contentFrames = contentViews.map { NSCoder.string(for: $0.frame) }.joined(separator: " | ")
        BearyLog.debug(tag: "Diag", "subpage-layout page=%@ view=%@ top=%@ topH=%@ safeArea=%@ frameOff=%@ transformOff=%@ topOff=%@ topHeightOff=%@ content=[%@] presentation=%@",
              page, NSCoder.string(for: view.frame),
              topView.map { NSCoder.string(for: $0.frame) } ?? "nil",
              topView.map { String(format: "%.1f", $0.frame.height) } ?? "nil",
              NSCoder.string(for: view.safeAreaInsets),
              frameOff ? "Y" : "N", transformOff ? "Y" : "N", topOff ? "Y" : "N", topHeightOff ? "Y" : "N",
              contentFrames, presentation ?? "nil")
        guard frameOff || transformOff || topOff else { return false }
        if transformOff { view.transform = .identity }
        if frameOff { view.frame = bounds }
        view.setNeedsLayout()
        view.layoutIfNeeded()
        BearyLog.debug(tag: "Diag", "subpage-layout-reset page=%@", page)
        return true
    }
}

/// 子页顶栏高度上下界（公共路径修法，与设置主页同口径）。
/// 根因（117/118 真机 + 截图像素实测）：子页顶栏此前只钉了高度下界（>= 52），
/// 子视图约束又全是不等式（centerY + 上下 >= 6 / <= -6），高度没有任何上界；
/// 顶栏底边经滚动区/正文区/列表链到页底，内容区（scrollView/textView/tableView）
/// 又都没有固有高度——整条竖向链多出一个自由度。实测解算结果是顶栏吃掉全部
/// 可用高度、内容区高度归零：诊断页顶栏顶 61pt（正常安全区顶）、高约 734pt，
/// 操作行被顶到 817pt、正文区只剩约 1pt；隐私/协议/拉黑三页顶栏高约 780pt、
/// 内容区约 0pt；设备页（滚动区底钉 view.bottom）顶栏高约 814pt、滚动区约 0pt。
/// 此时守卫三项全通过：view.frame == 窗口 bounds、transform 是单位阵、顶栏 minY
/// == 安全区顶——坏的是顶栏高度，三项里没有一项量它；重布局也只会把同一套
/// 约束再解出同一个结果，所以 #535 的呈现完成再校兜不住。
/// 修法：与设置主页（>= 52 且 <= 88）同口径给顶栏加上界；88 内仍有余量，
/// 大字号下顶栏可长到 88，内容区永远有高度，坏状态直接不在可行解里。
/// 全量审计（以 BearySettingsViewController 全部呈现点为准，补查结论）：
/// 本支 5 处改动实际覆盖 8 页——壳子页（会员来源明细、登录设备，子类调
/// super.viewDidLoad 故同走壳顶栏）、法律页（隐私政策、用户协议）、诊断日志、
/// 已拉黑用户、反馈与改进；原先只报“5 处”是代码落点数，不是页数。
/// 刻意排除、经逐页核实不存在无界顶栏、不动的页：功能许愿墙（列表页与发起页
/// 顶栏均钉死 == 52，无拉伸自由度）；编辑资料页（无独立顶栏，关闭/标题/保存
/// 是内容栈内的横排 topRow，高度由 44pt 按钮固有高度决定）；登录页
/// （栈式布局，关闭行 44、logo 行 28、字段 48、按钮 44 全部钉死高度）；使用指南
/// （容器引导页，无顶栏视图）；系统弹窗与分享单（UIAlertController /
/// UIActivityViewController，无自定义顶栏）。上述排除页若仍见标题落屏中、
/// 正文全空，即非本机制，需凭新截图另查，不要再往本处加界。
/// 2026-12-07 再修：上界本身不够——[52, 88] 区间仍无锚，实测 solver
/// 照样解到 88（子页标题中心 106pt，见 r7 38/39 截图）。改内容等式
/// 钉死高度（见 constraints），上界 88 只留作兜底；下界 60，与
/// 主页及顶栏 60pt 统一口径一致（2026-12-13 落地，44 时返回圆与滚动内容相切）。
enum BearySubpageTopBarHeight {
    static let min: CGFloat = 60
    static let max: CGFloat = 88
    static func constraints(for topBar: UIView, titleLabel: UILabel) -> [NSLayoutConstraint] {
        // 内容等式（标题高 + 上下各 6pt，999 优先级钉常态高，750 与标签压缩阻力同级）：常规字号栏高
        // min，最大档跟标题长到约 63pt；区间不再自由，solver 无处
        // 可解到上界。88 上界保留作兜底（117/118 守卫原意）。
        let contentHeight = topBar.heightAnchor.constraint(equalTo: titleLabel.heightAnchor, constant: 12)
        contentHeight.priority = UILayoutPriority(999)
        return [topBar.heightAnchor.constraint(greaterThanOrEqualToConstant: min),
                contentHeight,
                topBar.heightAnchor.constraint(lessThanOrEqualToConstant: max)]
    }
}

// ===== 设置子页：会员来源明细 / 登录设备（2026-10-29 第 7、11 项）=====
// 两页原先以内联卡/内联展开的形式挤在设置页内（Plus 组的来源明细卡、
// 账号与安全组的设备展开列表），本批各抽成独立页：设置页只留一行
// （行尾官方包右箭头 icon_chevron_right，点击进入），列表内容照原样搬过来
// （行格式、当前设备绿 pill、地区与上次活跃时间、空态与失败重试均不变）。
// 接口现状（2026-10-29 已确认）：GET /api/account/plus-detail 与
// GET /api/account/sessions 均已下发明细，直接接，不用等后端；设置页已拉到
// 的数据经构造器传入，未拉到时子页自己拉一次（失败态行内重试）。
// 子页口径与设置页一致：全屏 modal + fadeRise（容器侧接线）、左上文字
// 「关闭」15pt 墨字、标题 17 bold；动效只走 transform/opacity（本页无进场
// 动效，只有失败重试与行内淡入沿用设置页 fadeInNewStackRows 口径的静态显隐，
// 减动效直显）；图标一律官方包，不自绘。

/// 子页通用壳：顶栏（关闭 + 居中标题）+ 滚动内容列；子类往 contentStack 里填卡片。
class BearySettingsSubpageViewController: UIViewController {
    private let pageTitle: String
    let contentStack = UIStackView()
    /// 116 子页空白守卫：顶栏视图由 viewDidLoad 局部变量改为属性，供守卫读取 minY。
    private let subpageLayoutGuard = BearySubpageLayoutGuard()
    private var topBarView: UIView?
    /// 滚动区同样提为属性，供守卫日志记滚动区帧与内容栈高度。
    private let contentScrollView = UIScrollView()
    /// 审计-个人页设置：子页壳 iPad 列宽——顶栏与内容列的宽度约束，
    /// viewDidLayoutSubviews 按 ≥821 时 600 居中、≤820 全宽减 32 更新常量
    /// （断点条件无法用纯约束表达；只在值变化时赋值，避免布局循环）。
    private var subpageTopBarWidthConstraint: NSLayoutConstraint?
    private var subpageContentWidthConstraint: NSLayoutConstraint?

    init(title: String) {
        self.pageTitle = title
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        // 共用件 BearyTopBar：子页壳顶栏走共享件（返回＋标题）；栏高内容
        // 等式（常规 60，见 BearySubpageTopBarHeight）——件内 60 等式关掉，
        // 改走 BearySubpageTopBarHeight（见下）。
        let topBar = BearyTopBar(title: pageTitle, onBack: { [weak self] in
            self?.closeTapped()
        })
        topBar.heightConstraint.isActive = false
        view.addSubview(topBar)
        topBarView = topBar
        contentScrollView.translatesAutoresizingMaskIntoConstraints = false
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        contentScrollView.delaysContentTouches = false
        contentScrollView.showsVerticalScrollIndicator = false
        // 2026-12-14 键盘批：子页壳统一键盘避让（WebDAV 三输入框等含输入
        // 子页此前无避让，键盘盖住密码框/测试钮）；交互下拉收键盘。
        contentScrollView.keyboardDismissMode = .interactive
        view.bearyInstallTapToDismissKeyboard()
        view.addSubview(contentScrollView)
        NotificationCenter.default.addObserver(self, selector: #selector(subpageKeyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(subpageKeyboardWillShow(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(subpageKeyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.xxl
        contentStack.alignment = .fill
        contentScrollView.addSubview(contentStack)
        // 审计-个人页设置：子页壳 iPad 列宽与设置主页/法律/诊断对齐——
        // ≥821 时顶栏与内容列同为 600 居中，≤820 时顶栏全宽、内容列全宽减 32
        // （壳原有 -32 内边距不变，不改主页 -40 口径）；宽度常量由
        // viewDidLayoutSubviews 按当前屏宽更新（见 updateSubpageColumnWidths）。
        subpageTopBarWidthConstraint = topBar.widthAnchor.constraint(equalToConstant: view.bounds.width)
        subpageContentWidthConstraint = contentStack.widthAnchor.constraint(equalToConstant: max(view.bounds.width - 32, 0))
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            subpageTopBarWidthConstraint!,
            contentScrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            contentScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // 审计-个人页设置：子页壳底部钉安全区（原 view.bottomAnchor，
            // 末行内容会沉到 Home 指示条下；法律/诊断页已是安全区口径）。
            contentScrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            contentStack.topAnchor.constraint(equalTo: contentScrollView.contentLayoutGuide.topAnchor, constant: 16),
            contentStack.centerXAnchor.constraint(equalTo: contentScrollView.frameLayoutGuide.centerXAnchor),
            subpageContentWidthConstraint!,
            contentStack.bottomAnchor.constraint(equalTo: contentScrollView.contentLayoutGuide.bottomAnchor, constant: -24),
        ] + BearySubpageTopBarHeight.constraints(for: topBar, titleLabel: topBar.titleLabel))
    }

    @objc private func closeTapped() {
        dismiss(animated: BearyMotion.animated(true), completion: nil)
    }

    // MARK: - 键盘避让（壳级统一口径，含输入子页共用）

    /// inset = 遮挡 + 12，焦点框滚到距键盘顶 ≥24，系统时长/曲线；
    /// 无焦点（纯展示子页）只垫 inset，键盘收起复位。
    @objc private func subpageKeyboardWillShow(_ note: Notification) {
        guard let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        let frameInView = view.convert(value.cgRectValue, from: nil)
        view.layoutIfNeeded()
        let focusedRect = KeyboardInset.firstResponder(in: contentStack).map { view.convert($0.bounds, from: $0) }
        KeyboardInset.apply(to: contentScrollView, keyboardFrame: frameInView, focusedRect: focusedRect, in: view, note: note)
    }

    @objc private func subpageKeyboardWillHide(_ note: Notification) {
        KeyboardInset.reset(contentScrollView, note: note)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        subpageLayoutGuard.resetForAppearance()
    }

    /// 审计-个人页设置：按当前屏宽更新子页壳列宽（仅 iPad ≥821 锁 600，
    /// 其余全宽 / 内容列全宽减 32）；旋转/分屏时 viewDidLayoutSubviews
    /// 再跑即纠正，不另监听尺寸变化。
    private func updateSubpageColumnWidths() {
        let viewWidth = view.bounds.width
        guard viewWidth > 0 else { return }
        let topBarWidth = BearyDesktop.isWide(viewWidth) ? BearyDesktop.columnWidth : viewWidth
        let contentWidth = BearySettingsUI.columnWidth(forViewWidth: viewWidth)
        if subpageTopBarWidthConstraint?.constant != topBarWidth {
            subpageTopBarWidthConstraint?.constant = topBarWidth
        }
        if subpageContentWidthConstraint?.constant != contentWidth {
            subpageContentWidthConstraint?.constant = contentWidth
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateSubpageColumnWidths()
        subpageLayoutGuard.applyIfNeeded(page: pageTitle, view: view, topView: topBarView, contentViews: [contentScrollView, contentStack], presentation: "fullScreen+fadeRise")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 117 终态偏离兜底：动画结束后的最终帧再校一次，不受首次布局那次限制。
        subpageLayoutGuard.applyAfterAppearance(page: pageTitle, view: view, topView: topBarView, contentViews: [contentScrollView, contentStack], presentation: "fullScreen+fadeRise")
    }

    /// 行间分隔线 backgroundColor 走动态 UIColor、自动跟随，不用重刷；
    /// 当前设备 curPill 绿边是固定绿，不动。

    /// 分组卡走共享入口（见 BearySettingsUI）；覆盖按钮重钉外层 wrap
    /// 含留白，与设置主页同口径（UI133 N8：此前子页热区只有内容高）。
    func makeGroupCard(title: String?, rows: [UIView]) -> UIView {
        BearySettingsUI.makeGroupCard(title: title, rows: rows, repinCoverButtons: true).card
    }

    /// 标签走共享入口（见 BearySettingsUI）；子页无 alignment 参数，默认左对齐。
    /// code-d：调用方直接传 BearyDynamicType 语义入口（已缩放），本工厂
    /// 只接 adjusts，不再包 scaledFont，避免双倍缩放。
    func makeLabel(font: UIFont, color: UIColor, lines: Int = 1, lineBreakMode: NSLineBreakMode = .byCharWrapping) -> UILabel {
        BearySettingsUI.makeLabel(font: font, color: color, lines: lines, lineBreakMode: lineBreakMode)
    }

    /// 分组标题走共享入口（见 BearySettingsUI）。
    func makeSectionTitle(_ text: String) -> UILabel {
        BearySettingsUI.makeSectionTitle(text)
    }
}

// MARK: - 登录设备页（第 11 项）

final class BearyDevicesViewController: BearySettingsSubpageViewController {
    private var sessions: [BearyAccountSession]?
    private var loadFailed: Bool
    private var countText: String?
    /// 子页固定打开时的归属，不能把旧列表的操作或回包套给新账号。
    private var owner: BearySettingsAuxOwner?
    private var auxObservation: BearySettingsAuxObservation?
    private weak var logoutSheet: BearyConfirmSheetViewController?
    private let sharedLoad: BearySharedLoad<BearyAccountSessionsResponse>
    /// 109：同会员来源明细页——重试在途锁 + 代次，防连点多发与过期回包覆盖。
    private var isRetrying = false
    private var retryGeneration = 0
    /// 116：设备行入场错峰只播一次（首个数据 render 且已进窗口时）；
    /// 传入数据首帧（viewDidLoad 时窗口未进）不播、直接显；失败／
    /// 加载态 render 不置位，重试成功后仍可播一次。
    private var deviceRowsAnimated = false
    /// 2026-11-14：当前会话型号补报只发一次（本页生命周期内）；失败时复位，下次加载可再试。
    private var didReportCurrentDevice = false

    /// 设置页已拉到的 sessions 传入（A2：nil = 还没取到，[] = 确认是空，
    /// 两者不再混同）；为 nil 且未失败时本页接设置页同一份在途结果，不再自己另发请求。
    /// 2026-11-19 七组版：退出其他设备钮已移到本页底部（列表下方）。
    var onSessionsChanged: (() -> Void)?
    /// 退出其他设备请求期的忙碌态（钮禁用 + 半透明 + 既有加载图标旋转）。
    private var isRevokingOthers = false
    private let logoutOthersButton = BearyHit44Button(type: .system)
    private let logoutOthersSpinner: BearyRefreshIconView = {
        let view = BearyRefreshIconView()
        view.tintColor = BearyColors.destructiveText
        return view
    }()
    init(sessions: [BearyAccountSession]?, failed: Bool, countText: String?,
         sharedLoad: BearySharedLoad<BearyAccountSessionsResponse>? = nil,
         owner: BearySettingsAuxOwner? = BearySettingsAuxOwner.current) {
        self.owner = owner
        self.sessions = sessions
        self.loadFailed = failed
        self.countText = countText
        self.sharedLoad = sharedLoad ?? BearySharedLoad(fetch: { BearyAPI.shared.fetchAccountSessions(completion: $0) })
        super.init(title: NSLocalizedString("settings.devices.title", comment: ""))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupLogoutOthersButton()
        NotificationCenter.default.addObserver(self, selector: #selector(checkDeviceOwner), name: .bearyUserDidChange, object: nil)
        auxObservation = BearySettingsAuxObservation { [weak self] in self?.checkDeviceOwner() }
        if !loadFailed { loadDevices() }
        render()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        checkDeviceOwner()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        checkDeviceOwner()
    }

    @objc private func checkDeviceOwner() {
        guard owner?.isCurrent != true else { return }
        // 旧页面永久退役。即使随后恢复原凭据，也不能再操作这份列表。
        owner = nil
        retryGeneration += 1
        sessions = nil
        countText = nil
        contentStack.accessibilityElementsHidden = true
        for row in contentStack.arrangedSubviews { row.removeFromSuperview() }
        // 仅关闭本页发起的退出确认单，不连带关闭分享、权限等其他呈现。
        if let sheet = logoutSheet {
            sheet.viewIfLoaded?.accessibilityElementsHidden = true
            sheet.viewIfLoaded?.isUserInteractionEnabled = false
        }
        guard !isBeingPresented, !isBeingDismissed,
              let presenter = presentingViewController, presenter.presentedViewController === self else { return }
        if let modal = presentedViewController {
            guard modal === logoutSheet, modal.presentedViewController == nil else { return }
            if let transition = modal.transitionCoordinator,
               transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
                   DispatchQueue.main.async { self?.checkDeviceOwner() }
               }) { return }
        }
        presenter.dismiss(animated: false)
    }

    /// 首拉、重试、型号补报和撤销后的刷新共用同一归属与回包校验。
    private func loadDevices(force: Bool = false) {
        guard let owner, owner.isCurrent else { checkDeviceOwner(); return }
        retryGeneration += 1
        let gen = retryGeneration
        if force { sharedLoad.invalidate() }
        sharedLoad.load(for: owner) { [weak self] result in
            guard let self, gen == self.retryGeneration else { return }
            self.isRetrying = false
            guard owner.isCurrent else { self.checkDeviceOwner(); return }
            switch result {
            case .success(let resp):
                self.sessions = resp.sessions ?? []
                self.countText = resp.deviceCountText
                self.loadFailed = false
            case .failure:
                guard self.sessions == nil else { return }
                self.loadFailed = true
            }
            self.render()
            self.reportCurrentDeviceIfNeeded()
        }
    }

    private func render() {
        guard owner?.isCurrent == true else { checkDeviceOwner(); return }
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        var rows: [UIView] = []
        if sessions == nil && !loadFailed {
            // 自拉进行中：先显加载行，不闪空态（回包后 render 重绘）。
            let spinner = BearyRefreshIconView()
            // 栈内固有尺寸与旧 medium 圈一致（20pt 图）。
            spinner.image = BearyIconImages.image(named: "icon_refresh", pointSize: 20)
            spinner.startSpinning()
            let loadingLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
            loadingLabel.text = BearyRepeatedCopy.loading
            let loadingRow = UIStackView(arrangedSubviews: [spinner, loadingLabel])
            loadingRow.axis = .horizontal
            loadingRow.spacing = BearySpace.sm
            loadingRow.alignment = .center
            rows.append(loadingRow)
        } else if loadFailed {
            let failedLabel = makeLabel(font: BearyDynamicType.buttonRegularFont(), color: BearyColors.gray, lines: 0)
            failedLabel.text = NSLocalizedString("common.load_failed", comment: "")
            rows.append(failedLabel)
            // 重试两档·行内档（BearyButton.retryInline）：文案/布局/target 不变，
            // 仅把手写规格收进工厂；109 热区仍由 BearyHit44Button 扩到 44pt。
            let retryButton = BearyButton.retryInline()
            retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
            retryButton.bearyAddPressFeedback()
            rows.append(retryButton)
        } else if let list = sessions, !list.isEmpty {
            for session in list {
                rows.append(sessionRow(session: session))
            }
        } else {
            let emptyStateView = BearyStateView()
            emptyStateView.configure(kind: .empty,
                                     title: NSLocalizedString("settings.devices.empty", comment: ""),
                                     subtitle: nil, iconName: nil, actionTitle: nil)
            rows.append(emptyStateView)
        }
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
        // 2026-11-19 七组版：退出其他设备钮放列表下方（仅当还有非当前
        // 设备时显示；只剩当前设备时无可退出的设备，不显示）。
        // 样式与旧设置页同款：36 高、13/600、destructiveText 字／边（45%）；
        // 配置只在 viewDidLoad 做一次（见 setupLogoutOthersButton），
        // render 只决定加不加进栈，不重复建约束。
        if let list = sessions, !loadFailed, list.contains(where: { $0.isCurrent != true }) {
            contentStack.addArrangedSubview(logoutOthersButton)
        }
        // 116：设备行数据到达时错峰滑入（alpha＋y+6、0.26s、0.03 步进；
        // 行每次 render 重建，故以首个数据 render＋已进窗口为播一次的
        // 守卫；传入数据首帧因窗口未进不播、直接显；加载／失败态
        // render 不置位，重试成功后仍可播一次；减动效直显；目标
        // alpha 按行原值取（各行均为 1，不再有过期行降透明度）。
        // 整页转场期数据到达只落终值并消费只播一次旗（整页滑入即
        // 入场反馈，不在落位后再补播一轮错峰叠成第二段）。
        if !deviceRowsAnimated, sessions != nil, !loadFailed,
           view.window != nil, !UIAccessibility.isReduceMotionEnabled {
            deviceRowsAnimated = true
            guard BearyMotion.isPageTransitionActive(self) == false else { return }
            var delay: TimeInterval = 0
            for row in rows {
                let targetAlpha = row.alpha
                row.alpha = 0
                row.transform = CGAffineTransform(translationX: 0, y: 6)
                UIView.animate(withDuration: BearyMotion.normal, delay: delay, options: [.curveEaseOut], animations: {
                    row.alpha = targetAlpha
                    row.transform = .identity
                })
                delay = min(delay + 0.03, 0.24)
            }
        }
    }

    /// 设置页 rebuildSessions 同款行格式：设备名 15 墨 + 状态 pill
    /// （「当前」11/700 绿字绿边、「已过期」11/700 灰字灰边，内边距 1/7、
    /// 圆角 8）+ 副文案 15 灰「地区 · 上次活跃 dateTime」；过期行不再
    /// 整行降透明度，设备名／地区／上次活跃时间保持正常对比度。
    private func sessionRow(session: BearyAccountSession) -> UIView {
        let devLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        devLabel.text = BearyAccountText.deviceName(session: session)
        var lineParts: [UIView] = [devLabel]
        // 状态 pill 走 BearyStatusPill .device 档（11/700、1pt 边、
        // 圆角 8、内边距 1/sm）；文字与边框同色走 token。
        let makeStatusPill: (String, UIColor) -> UIView = { text, color in
            BearySettingsUI.makeStatusPill(text: text, color: color)
        }
        if session.isCurrent == true {
            lineParts.append(makeStatusPill(NSLocalizedString("settings.devices.current_pill", comment: ""), BearyColors.deepGreenText))
        }
        if session.expired == true {
            lineParts.append(makeStatusPill(NSLocalizedString("settings.devices.expired_pill", comment: ""), BearyColors.gray))
        }
        if session.isCurrent == true || session.expired == true {
            lineParts.append(UIView())
        }
        let lineRow = UIStackView(arrangedSubviews: lineParts)
        lineRow.axis = .horizontal
        lineRow.spacing = BearySpace.sm
        lineRow.alignment = .center
        let region = session.region.nonBlank ?? NSLocalizedString("settings.devices.unknown_region", comment: "")
        let meta = String(format: NSLocalizedString("settings.devices.last_active_format", comment: ""), region, BearyAccountText.dateTimeString(ms: session.lastActive))
        let metaLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
        metaLabel.text = meta
        let rowStack = UIStackView(arrangedSubviews: [lineRow, metaLabel])
        rowStack.axis = .vertical
        rowStack.spacing = BearySpace.xs
        return rowStack
    }

    /// 当前会话设备型号补报（2026-11-14）：老会话登录时未采集型号、列表显示“浏览器”时，
    /// 用显式型号调一次 session-device 补上，成功后重拉列表刷新显示；已有标签绝不覆盖。
    /// 只在当前会话 device 为空或“浏览器”时触发，本页生命周期内最多一次（失败复位可再试）。
    private func reportCurrentDeviceIfNeeded() {
        guard owner?.isCurrent == true, !didReportCurrentDevice else { return }
        guard let current = sessions?.first(where: { $0.isCurrent == true }) else { return }
        let dev = current.device ?? ""
        guard dev.isEmpty || dev == "浏览器" else { return }
        didReportCurrentDevice = true
        BearyAPI.shared.reportSessionDevice(model: BearyAPI.deviceModelName()) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.owner?.isCurrent == true else { return }
                guard case .success = result else {
                    self.didReportCurrentDevice = false
                    return
                }
                self.loadDevices(force: true)
            }
        }
    }

    /// 退出其他设备钮配置（只在 viewDidLoad 做一次：36 高、13/600、
    /// destructiveText 字、无外线 surface2 微明度底、圆角 12；忙碌图标挂在钮内右侧）。
    /// F10 网页 .btn.danger 口径与旧设置页同款；视觉高仍钉死 36，
    /// 热区由 BearyHit44Button 扩到 44pt。
    private func setupLogoutOthersButton() {
        logoutOthersButton.translatesAutoresizingMaskIntoConstraints = false
        logoutOthersButton.setTitle(NSLocalizedString("settings.devices.logout_others", comment: ""), for: .normal)
        logoutOthersButton.setTitleColor(BearyColors.destructiveText, for: .normal)
        logoutOthersButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
        logoutOthersButton.titleLabel?.adjustsFontForContentSizeCategory = true
        logoutOthersButton.layer.borderWidth = 0
        logoutOthersButton.backgroundColor = BearyColors.surface2
        logoutOthersButton.layer.cornerRadius = BearyCorners.single
        logoutOthersButton.addTarget(self, action: #selector(logoutOthersButtonTapped), for: .touchUpInside)
        logoutOthersButton.bearyAddPressFeedback()
        logoutOthersButton.addSubview(logoutOthersSpinner)
        NSLayoutConstraint.activate([
            logoutOthersButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            logoutOthersSpinner.widthAnchor.constraint(equalToConstant: 20),
            logoutOthersSpinner.heightAnchor.constraint(equalToConstant: 20),
            logoutOthersSpinner.trailingAnchor.constraint(equalTo: logoutOthersButton.trailingAnchor, constant: -12),
            logoutOthersSpinner.centerYAnchor.constraint(equalTo: logoutOthersButton.centerYAnchor),
        ])
    }

    @objc private func logoutOthersButtonTapped() {
        guard owner?.isCurrent == true, !isRevokingOthers, presentedViewController == nil else { return }
        // 第四轮审计 12：居中 Alert 改底部弹窗（文案与退出流程不变）。
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.devices.logout_others", comment: ""), message: NSLocalizedString("settings.devices.logout_others_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.devices.logout_action", comment: ""), style: .destructive, handler: { [weak self] in
                self?.confirmLogoutOthers()
            }),
        ])
        logoutSheet = presentedViewController as? BearyConfirmSheetViewController
    }

    /// 请求期原入口忙碌外观——钮禁用 + 半透明 + 既有加载图标旋转；终结时恢复。
    private func setLogoutOthersBusy(_ busy: Bool) {
        logoutOthersButton.isEnabled = !busy
        logoutOthersButton.alpha = busy ? 0.6 : 1
        if busy { logoutOthersSpinner.startSpinning() } else { logoutOthersSpinner.stopSpinning() }
    }

    private func confirmLogoutOthers() {
        guard owner?.isCurrent == true else { return }
        isRevokingOthers = true
        setLogoutOthersBusy(true)
        BearyAPI.shared.revokeOtherSessions { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isRevokingOthers = false
                self.setLogoutOthersBusy(false)
                guard let owner = self.owner, owner.isCurrent else { self.checkDeviceOwner(); return }
                switch result {
                case .success:
                    // 先由主页作废旧缓存并发起刷新，子页加入同一份在途请求。
                    self.onSessionsChanged?()
                    self.loadDevices(force: !self.sharedLoad.isLoading(for: owner))
                case .failure(let error):
                    if case .cancelled = error { return }
                    BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry)
                }
            }
        }
    }

    @objc private func retryTapped() {
        guard owner?.isCurrent == true, !isRetrying else { return }
        isRetrying = true
        sessions = nil
        loadFailed = false
        render()
        loadDevices(force: true)
    }
}

// MARK: - 编辑器设置（2026-12-22 Li 定：首行缩进＋智能算法，默认关）

final class BearyEditorSettingsViewController: UIViewController, BearySystemSheetSizing {
    private let contentStack = UIStackView()
    private let previewLabel = UILabel()
    private let doneButton = BearyButton.sheetPrimary()
    private let heightCache = BearySystemSheet.HeightCache()
    private var previewCategory: UIContentSizeCategory?

    override func viewDidLoad() {
        super.viewDidLoad()
        let scrollView = UIScrollView()
        scrollView.accessibilityIdentifier = "settings.editor.scroll"
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(scrollView)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.sm
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.insetsLayoutMarginsFromSafeArea = false
        scrollView.addSubview(contentStack)

        let titleLabel = UILabel()
        BearySheetChrome.configureTitle(titleLabel)
        titleLabel.numberOfLines = 0
        titleLabel.text = NSLocalizedString("settings.editor.title", comment: "")
        contentStack.addArrangedSubview(titleLabel)

        previewLabel.accessibilityIdentifier = "settings.editor.preview"
        previewLabel.numberOfLines = 0
        previewLabel.adjustsFontForContentSizeCategory = true
        previewLabel.textColor = BearyColors.ink
        refreshPreview()
        let previewCard = BearySettingsUI.makeGroupCard(title: nil, rows: [previewLabel]).card
        previewCard.backgroundColor = BearyColors.sheetCard
        contentStack.addArrangedSubview(previewCard)

        let indentRow = switchRow(
            title: NSLocalizedString("settings.editor.first_line_indent", comment: ""),
            detail: NSLocalizedString("settings.editor.first_line_indent_detail", comment: ""),
            isOn: BearyEditorPrefs.firstLineIndent, action: #selector(indentSwitchChanged(_:)))
        let smartRow = switchRow(
            title: NSLocalizedString("settings.editor.smart_calc", comment: ""),
            detail: NSLocalizedString("settings.editor.smart_calc_detail", comment: ""),
            isOn: BearyEditorPrefs.smartCalc, action: #selector(smartSwitchChanged(_:)))
        let group = BearySettingsUI.makeGroupCard(title: nil, rows: [indentRow, smartRow])
        group.card.backgroundColor = BearyColors.sheetCard
        for wrapper in group.wrappers {
            wrapper.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySwitchStyle.rowMinHeight).isActive = true
        }
        contentStack.addArrangedSubview(group.card)

        let customize = UIButton(type: .system)
        customize.setTitle(NSLocalizedString("toolbar.customize", comment: ""), for: .normal)
        customize.titleLabel?.font = .preferredFont(forTextStyle: .body)
        customize.titleLabel?.adjustsFontForContentSizeCategory = true
        customize.titleLabel?.numberOfLines = 0
        customize.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySettingsActionSizing.single).isActive = true
        customize.addAction(UIAction { [weak self, weak sender = customize] _ in
            guard let self, self.presentedViewController == nil, !self.isBeingDismissed,
                  let editor = BearyToolbarOrganizer(inline: false) else { return }
            editor.returnFocus = sender
            BearySystemSheet.presentPageSheet(editor, from: self)
        }, for: .touchUpInside)
        contentStack.addArrangedSubview(customize)

        BearySettingsActionSizing.preferSingleHeight(doneButton)
        doneButton.translatesAutoresizingMaskIntoConstraints = false
        doneButton.setTitle(NSLocalizedString("common.done", comment: ""), for: .normal)
        doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        doneButton.bearyAddPressFeedback()
        view.addSubview(doneButton)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            doneButton.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: BearySpace.lg),
            doneButton.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -BearySpace.lg),
            doneButton.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -BearySystemSheet.contentBottomPadding),
        ])
        let bottom = scrollView.bottomAnchor.constraint(equalTo: doneButton.topAnchor)
        bottom.priority = UILayoutPriority(rawValue: 999)
        SheetScrollPin.pin(scrollView: scrollView, contentView: contentStack, in: view, bottom: bottom)
    }

    private func switchRow(title: String, detail: String, isOn: Bool, action: Selector) -> UIView {
        let (row, toggle) = BearySettingsUI.makeSwitchRow(
            title: title, detail: detail, isOn: isOn, target: self, action: action)
        toggle.accessibilityHint = detail
        row.accessibilityElements = [toggle]
        return row
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let safe = view.safeAreaInsets
        let margins = UIEdgeInsets(top: max(safe.top, BearySheetChrome.titleTopInset),
                                   left: safe.left + BearySpace.lg, bottom: BearySpace.lg,
                                   right: safe.right + BearySpace.lg)
        if contentStack.layoutMargins != margins {
            contentStack.layoutMargins = margins
            heightCache.invalidate()
        }
        // 富文本的首行缩进随正文字号重算。
        if previewCategory != traitCollection.preferredContentSizeCategory {
            refreshPreview()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if UIAccessibility.isReduceMotionEnabled {
            UIView.performWithoutAnimation { self.updatePreferredContentSize() }
        } else {
            updatePreferredContentSize()
        }
    }

    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let margins = contentStack.layoutMargins
        BearySystemSheet.applyCachedFittingContentSize(
            for: self, cache: heightCache, contentKey: previewLabel.font.pointSize,
            segments: [.init(contentStack), .init(doneButton, widthInset: margins.left + margins.right)],
            bottomPadding: BearySystemSheet.contentBottomPadding,
            extraBottomInset: extraBottomInset
        )
    }

    @objc private func doneTapped() {
        closeSheet()
    }

    override func accessibilityPerformEscape() -> Bool {
        closeSheet()
    }

    @discardableResult
    private func closeSheet() -> Bool {
        guard presentingViewController != nil, presentedViewController == nil,
              !BearyMotion.isPageTransitionActive(self) else { return false }
        dismiss(animated: BearyMotion.animated(true))
        return true
    }

    private func refreshPreview() {
        previewCategory = traitCollection.preferredContentSizeCategory
        previewLabel.font = BearyDynamicType.diaryBodyFont()
        var text = NSLocalizedString("settings.editor.preview", comment: "")
        if BearyEditorPrefs.smartCalc {
            text += "\n" + BearySmartCalc.summarize("5km + 500m\n(18+6)*2").map { $0.summary }.joined(separator: " · ")
        }
        let attr = NSMutableAttributedString(string: text, attributes: [
            .font: previewLabel.font as Any,
            .foregroundColor: BearyColors.ink,
        ])
        BearyEditorPrefs.applyFirstLineIndent(attr, font: previewLabel.font)
        previewLabel.attributedText = attr
        heightCache.invalidate()
        view.setNeedsLayout()
    }

    @objc private func indentSwitchChanged(_ sender: UISwitch) {
        BearyEditorPrefs.setFirstLineIndent(sender.isOn)
        refreshPreview()
    }

    @objc private func smartSwitchChanged(_ sender: UISwitch) {
        BearyEditorPrefs.setSmartCalc(sender.isOn)
        refreshPreview()
    }
}
