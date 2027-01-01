// ===== beary 设置页（2026-10-26：原独立账户页整体迁移为本页「账号与安全」分区；
// 齿轮菜单与头像菜单的“账户设置”入口均改开本页，旧 BearyAccountViewController 已删除，
// 不留两个入口、不留死代码页）=====
// C 批（C2/C3/C4）：模块顺序改为 [Plus 状态] → [通用与通知]
// → [账户与安全（登录设备管理、导出数据；
// 旧账户组四行已按 C4 删除）] → [隐私与协议]；
// 退出登录为独立居中常规钮（BearyButton 工厂），注销账户下沉至页底弱化灰字，
// 两者行为一字不动；齿轮直达本页，不再经 ActionSheet / 外观 Popover 中转。
// 新增行一律真实能力：主题（跟随系统／浅色／深色，个性化组）、
// 版本行（Bundle 实值）；全修 3-4 已删“系统通知设置”行
// （全仓无通知调用，系统通知开关对本 App 无效，不留无效入口）、
// 隐私政策 / 用户协议（方案一：服务器下发文字、App 内原生排版，不开网页；
// 打开时先显示缓存或包内文本，后台拉 GET /beary/api/legal 最新版，刷新后只换文字不重建页面）。
import UIKit

// ===== beary 原生账户设置页（F 批新建；此前齿轮菜单与头像菜单的“账户设置”均为 presentComingSoon 占位）=====
// 对照源（动手前均已 grep 核实，以服务端与网页实现为准，不编造接口）：
// - 网页 ~/workspace/teddy_site/account.html：ID 卡（头像/名/邮箱/注册时间/会员/@handle）、
//   Plus 分组、登录设备列表 + 退出其他设备、导出我的数据、注销账户（两步确认 + 7 天冷静期）。
// - 账户 Worker ~/workspace/teddy_accounts_v2/worker.js（端点与字段均以它为准）：
//   GET /api/account/me → {ok, user: {id, is_admin, email, display_name, avatar, cover_ver,
//     created_at, handle, plus, plus_until, plus_free}}。
//   GET /api/account/plus-detail → {ok, personal_until, free_until, effective_until,
//     permanent, grants: [{days, source, created_at, until_after}]}（LIMIT 20，id DESC）。
//     结论：第 3 项 Plus 发放记录明细有现成接口，直接接它，不编造、不造假数据。
//   GET /api/account/sessions → {ok, sessions: [{id, is_current, created_at, expires_at,
//     expired, ua, device, ip, region, last_active}], active_count}（未过期数才计入 active_count）。
//   DELETE /api/account/sessions/others → {ok}：服务端单条 DELETE 排除当前会话
//     （token_hash != 当前 OR token_hash IS NULL），当前会话必保留；被踢设备下次 /me 领 kicked。
//   POST /api/account/delete → {ok, delete_at}（delete_at = 发起 + 7 天）；
//     服务端对管理员返回 403 {error: 'admin_cannot_delete'}，本页以该服务端判定为准，
//     客户端不写 id == 1 / 2 的判断、不隐藏注销入口（含管理员账号），
//     403 透传为“管理员账号不能注销”，服务端仍是最终判定。
//   POST /api/account/session-device（网页 loadSessions 先补报当前设备型号）：2026-11-14 起移植——
//     原生 URLSession 的 UA 不含 iPhone 标记、服务端 deviceLabel 的 iPhone 分支走不通，
//     曾使补报恒得“浏览器”；现改传显式 dev.model（本机友好型号名，见 BearyAPI.deviceModelName），
//     服务端直接采用。只在当前会话 device 为空或“浏览器”时补报一次，绝不覆盖登录时已有的
//     设备标签；列表仍直接读 /sessions 的 device 字段，空时按网页同款 UA 回退
//     （iPhone / iPad / Android / Mac / Windows / 浏览器）推断。
// - 导出（网页 exportDataBtn 口径，客户端拼 JSON，不新编服务端接口）：
//   profile = /me 的 user（data: 头像改写为 [avatar]）；sessions = /sessions 原样；
//   diaries = scope=mine 分页拉全；图片 key 拼 https://teddyhn.com/beary/api/images/<key>；
//   时间戳转 ISO；分页每页 limit=50、guard 20 页（与网页 fetchAll 同口径）。
//     App 侧分页另带 before_id（服务端排序 created_at DESC, id DESC，App fetchEntries 既有口径），
//     比网页只传 before 更稳，不改变服务端语义。
// - 网络层：本文件只用 BearyAPI.request 通用请求（BearyAPI.swift 不新增方法；
//   唯一动 BearyAPI.swift 的地方是 MeUser 补一个可选 serialId 字段，见该文件处注释）。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，
// 不用 if-let 简写；颜色只走 BearyColors；不新增玻璃效果；不用 SF Symbol；
// 无 force unwrap；不用裸 `id` 作变量名（统一用带后缀的名字）；不改 tint 写法；
// 不碰徽章“暂无徽章”诊断文案；不碰 52/55 锚点；本页不自己 dismiss，关闭/登录/注销完成一律走回调，容器决定去向。


// MARK: - 账户设置页

final class BearySettingsViewController: UIViewController {

    /// 点关闭钮：容器接线到关闭本页（本页不自己 dismiss）。
    var onClose: (() -> Void)?
    /// 未登录 / 会话失效：容器接线到登录页。
    var onRequireLogin: (() -> Void)?
    /// 注销发起成功且用户已看到“7 天后正式注销”提示后：容器接线到清 cookie、
    /// 本地退出并关闭本页（服务端在注销发起时已清全部会话）。
    var onAccountDeleted: (() -> Void)?
    /// F6/F12：编辑资料 / 退出登录的容器回调；容器未接线时页内以模态兜底
    /// （编辑页、退出后关闭本页），容器后续接线后走容器路径。
    var onEditProfile: (() -> Void)?
    var onLoggedOut: (() -> Void)?

    // MARK: - 状态

    var plusDetail: BearyPlusDetailResponse?
    /// Plus 详情上次成功拉取时刻与归属账号：viewWillAppear 按
    /// TTL 决定是否重拉，不再每次出现都 force（见
    /// loadPlusDetailIfStale）。
    var plusDetailFetchedAt: Date?
    var accountSessions: [BearyAccountSession] = []
    /// A2：Plus / 登录设备各一份同会话在途结果（见 BearySharedLoad）——
    /// 设置主页 loadAll 的两次调用点（缓存路径先拉 + /me 成功后再拉）与
    /// 两明细子页都接同一份结果，同账号同轮次内各只发一次请求。
    let plusDetailLoad = BearySharedLoad<BearyPlusDetailResponse>(fetch: { BearyAPI.shared.fetchPlusDetail(completion: $0) })
    let accountSessionsLoad = BearySharedLoad<BearyAccountSessionsResponse>(fetch: { BearyAPI.shared.fetchAccountSessions(completion: $0) })
    var isLoadingMe = false
    /// /me 代次：切换账号成功时 +1 作废旧请求，旧回包凭代次丢弃，
    /// 不再把旧账号写回界面（旧请求发在切换前，回包体仍是旧账号）。
    var meLoadGeneration = 0
    /// 第三轮审计 13：Plus/设备列表已请求代次——同一次页面加载（同一
    /// meLoadGeneration）各只请求一次，第二轮调用直接跳过；重进页/切号
    /// 时 meLoadGeneration 递增，自然重拉。
    var plusDetailRequestedGeneration = -1
    var sessionsRequestedGeneration = -1
    /// 第七轮审计 02：附属加载（Plus 详情／设备会话）的回包守卫——
    /// /me 只守自己的两处回包，这两处各拍自己的发起代次＋鉴权态，
    /// 切号／退出后旧回包整单丢弃，不再把旧账号数据写回界面。
    /// 同一账号内重拉（loadAll 缓存路径＋/me 成功路径各发一次）时，
    /// 后发的一轮作废先发的一轮，只留最新回包写界面。
    var plusDetailGeneration = 0
    var sessionsGeneration = 0
    /// Plus 与设备的缓存、在途请求和展示均归属于这个已确认账号及其鉴权代次。
    private var auxObservation: BearySettingsAuxObservation?
    var auxOwner: BearySettingsAuxOwner?
    var currentPlusDetail: BearyPlusDetailResponse? {
        guard let auxOwner, auxOwner.isCurrent else { return nil }
        return plusDetail
    }
    var isDeleting = false
    var isExporting = false
    /// 内容列宽：直接由 view.bounds 派生的必需约束（替代旧的
    /// frameLayoutGuide 750 宽约束 + 600 上限开关两约束协商）。列宽是
    /// view.bounds 的纯函数，首个布局轮次即最终值，不再经多轮约束收敛
    /// 分段变宽；最终口径不变（iPhone 屏宽 -32，宽 ≥821 锁 600 居中）。
    var contentColumnWidth: NSLayoutConstraint?
    /// 审计第 1 项：主设置页顶栏与正文列共用同一宽度入口（见 columnWidth(forViewWidth:)）。
    /// 旧口径是顶栏 width = view − 40（priority 750）+ width ≤ 600（必需），
    /// 在 641…820pt 区间必需的 600 上限先胜出，顶栏 600pt、正文列 view − 40，
    /// 两者左缘错开；现顶栏改为与正文列同一等值约束，600 上限只在 ≥821pt 时由计算入口给出。
    var topBarColumnWidth: NSLayoutConstraint?
    var onLocalProfileSaved: (() -> Void)?
    /// 115 设置页空白守卫：进场诊断日志每出现一次只记一次。
    var settingsLayoutLogged = false

    // MARK: - 视图

    // 审计第 9 项：滚动取消走共享类（见 BearyNativeCommon.BearyCancellableScrollView）——
    // 本页 delaysContentTouches=false 时，从行按钮（全宽 UIControl）上起滑会滑不动：
    // 系统默认 touchesShouldCancel 对 UIControl 返回 false，长按后按钮一直占住触摸、
    // 滚动视图抢不到 pan；共享类对 UIButton 返回 true，拖动即取消按钮跟踪并滚动，
    // 点按不动仍走 touchUpInside。
    let scrollView = BearyCancellableScrollView()
    let contentStack = UIStackView()
    private let recoveryButton = UIButton(type: .system)
    let identityHeader = BearySettingsIdentityHeader()
    /// 恢复默认就地刷新原行开关（D9 增量，build 时赋值）。
    var soundToggle: UISwitch?
    var hapticsToggle: UISwitch?
    let loadingView = BearyRefreshIconView()
    // C5：主失败态走统一 BearyStateView（旧 failureWrap/failureLabel/文字重试钮退役；
    // 标题“加载失败”＋紧凑描边“重试”钮，动作仍是 loadAll；“请”字随旧文案并入动作）。
    let failureStateView = BearyStateView()
    /// MCP 行的 wrap／前分隔线：游客无账号，整行连分隔线一起藏
    /// （账号与隐私组结构常驻，只换账号行内容，不整组消失）。
    var mcpRowWrapper: UIView?
    var mcpRowSeparator: UIView?
    /// 注销末行容器（账号与隐私卡末行）：游客整行连分隔线藏。
    let deleteAccountRowContainer = UIView()
    var deleteAccountRowWrapper: UIView?
    var deleteAccountRowSeparator: UIView?
    /// 五组容器（2026-12-15 Li 定设置页重组）：plusWrap = [Plus]、
    /// personalizeWrap = [个性化]、generalNotifyWrap = [通用]、
    /// storageDataWrap = [数据与同步]、accountSecurityWrap =
    /// [账号与隐私]、dataFeedbackWrap = [帮助与反馈] 恒可见，
    /// 游客只换账号行内容为登录引导，不整组消失跳变；
    /// [退出登录] 仅登录态显。
    let generalNotifyWrap = UIStackView()
    let personalizeWrap = UIStackView()
    let storageDataWrap = UIStackView()
    let plusWrap = UIStackView()
    let accountSecurityWrap = UIStackView()
    /// 反馈与建议组（2026-10-28 反馈 v3）：只剩「反馈与改进」一行；与通用 /
    /// 存储与数据组同款恒可见，不随登录态切换（游客进不了设置页，见任务说明）。
    let dataFeedbackWrap = UIStackView()
    weak var logoutWrapper: UIView?
    weak var logoutSeparator: UIView?
    /// 账号卡内当前账号行栈（refreshAccountCard 重建本栈的单行；
    /// 行内边距口径与 makeGroupCard 同款）。
    weak var profileGroupTitle: UILabel?
    let accountRowsStack = UIStackView()
    /// 视觉批：设置页渐进披露（规范 §3）——两组折叠的持有者，由
    /// makeDisclosureCard 建、toggle 方法翻转；默认收起。
    var helpMoreDisclosure: SettingsDisclosure?
    weak var shareBearyRowWrapper: UIView?
    /// 2026-10-29 第 10 项：页底版本脚注（通用组版本行移至页底，Bundle 动态读）。
    let versionFooterWrap = UIView()


    // Plus 分组
    /// Plus 页入口行尾文案（未开通／至到期日／永久有效，随 fillPlusDetail 更新）。
    let plusEntryLabel = UILabel()
    /// 通用卡行尾文案（语言选择框选完刷新，见 refreshGeneralRowDetails）。
    var languageDetailLabel: UILabel?
    /// polish-p3-3：行尾 detail 同步进覆盖钮 accessibilityValue，钮须留引用随刷新更新。
    var languageRowButton: UIButton?
    var themeRowButton: UIButton?
    var weekStartButton: UIButton?
    var weekStartDetail: UILabel?
    var imageLayoutRowButton: UIButton?
    var plusEntryRowButton: UIButton?
    /// 个性化卡行尾文案（主题选择框选完刷新，见 refreshPersonalizeRowDetails）。
    var themeDetailLabel: UILabel?
    /// 主题行图标（随档位切：跟随系统 theme_auto／浅色 sun／深色 moon，
    /// 子页返回时与行尾文案一起刷新，见 refreshPersonalizeRowDetails）。
    var themeRowIconView: UIImageView?
    /// 个性化卡行尾文案（图片排版，选完当场刷新，见 imageLayoutRowTapped）。
    var imageLayoutDetailLabel: UILabel?
    /// 自定义图标各格按钮（回页重算 Plus 锁态，见 refreshAppIconLockStates）。
    var appIconButtons: [UIButton] = []
    var renderedAppIconName: String?

    // 设备分组
    let deviceCountLabel = UILabel()
    /// 2026-10-29 第 11 项：设备列表已抽成独立页（BearyDevicesViewController），
    /// 设置页只缓存数据（accountSessions 既有）与失败态、不再内联展开；
    /// sessionsStack 已随之删除。退出其他设备钮已移到登录设备页底部。
    var sessionsLoadFailed = false
    /// 审计 E2 第 23 项：注销请求期的忙碌图标（既有刷新图标，灰 tint 贴合注销灰字）。
    let deleteSpinner = BearyRefreshIconView()

    /// 导入与导出行覆盖钮：导出流程拿它当忙碌锁＋分享面板锚点。
    var importExportRowButton: UIButton?
    let deleteRowButton = UIButton(type: .custom)

    /// 真备份导出（D25）：本地收集打包，不走服务端。
    var isBackingUp = false
    /// Markdown 导出（存储与数据组）：只读本地落盘，不走登录、不走服务端。
    var isMarkdownExporting = false
    let markdownExportButton = UIButton(type: .custom)
    /// 日记导入（数据与同步组）：只读本机落盘，不走登录、不走服务端。
    var isDiaryImporting = false
    let diaryImportButton = UIButton(type: .custom)
    /// 导入与导出行尾进度文案（导出／导入共用一行）：必须挂进
    /// 数据与同步组的导入与导出行，进度才看得见（旧版两只标签
    /// 从未加进任何行，进度写了也白写）。
    let importExportDetailLabel = UILabel()
    /// 存储空间行尾用量（后台测量后填，见 buildStorageDataSection）。
    /// 上传画质行尾文案（选择框选完当场刷新）。
    var uploadQualityDetailLabel: UILabel?
    weak var uploadQualityRowButton: UIButton?

    init() {
        super.init(nibName: nil, bundle: nil)
        self.title = NSLocalizedString("settings.account_settings", comment: "")
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // The confirmed settings mockup is warm paper, not the global gray list surface.
        view.backgroundColor = BearyColors.surface1Warm
        buildLayout()
        recoveryButton.setTitle(NSLocalizedString("restore.pending.retry", comment: ""), for: .normal)
        recoveryButton.titleLabel?.numberOfLines = 0
        recoveryButton.titleLabel?.font = UIFont.preferredFont(forTextStyle: .body)
        recoveryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        let minimumHeight = recoveryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        minimumHeight.priority = .defaultHigh
        minimumHeight.isActive = true
        recoveryButton.addTarget(self, action: #selector(explainRecovery), for: .touchUpInside)
        contentStack.insertArrangedSubview(recoveryButton, at: 0)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshRecovery),
                                               name: .restoreBucketAvailable, object: nil)
        refreshRecovery()
        loadAll()
        NotificationCenter.default.addObserver(self, selector: #selector(handleUserChanged), name: .bearyUserDidChange, object: nil)
        if MCPDevicePilot.enabled {
            NotificationCenter.default.addObserver(self, selector: #selector(devicePresentationChanged),
                                                   name: BearyMCPDeviceConnection.changed, object: nil)
        }
        auxObservation = BearySettingsAuxObservation { [weak self] in self?.auxAuthorityChanged() }
        NotificationCenter.default.addObserver(self, selector: #selector(handleSettingsIconReceipt(_:)),
                                               name: BearySettingsIconChange.didFinishNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func devicePresentationChanged() {
        refreshAccountCard()
    }

    private func auxAuthorityChanged() {
        let current = BearySettingsAuxOwner.current
        guard current != auxOwner || (current != nil && plusDetailRequestedGeneration != meLoadGeneration) else { return }
        handleUserChanged()
    }

    private var settingsAppearanceGeneration = 0

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        settingsAppearanceGeneration &+= 1
        refreshAfterChildReturn()
    }

    /// UIKit may keep an overFullScreen presenter's appearance active. Preserve
    /// the existing return refresh without reloading on cancelled edge swipes.
    private func refreshAfterChildReturn() {
        refreshRecovery()
        settingsLayoutLogged = false
        refreshAccountCard()
        refreshGeneralRowDetails()
        refreshPersonalizeRowDetails()
        refreshDeveloperModeRow()
        // 买完 Plus 返回即刷新（opt-B10）：先按统一门刷行尾，再按
        // TTL 拉 detail 补到期日——详情刚拉过且与统一门一致时不
        // 重发，刚买完（门已 Plus、详情还没到期日）照常 force。
        if reconcileAuxOwner() != nil {
            if let detail = currentPlusDetail { fillPlusDetail(detail: detail) }
            loadPlusDetailIfStale()
        }
    }

    func installFullScreenChildReturnObserver(on child: UIViewController) {
        let ownerEpoch = SessionManager.shared.currentAuthEpoch
        let ownerGeneration = SessionManager.shared.currentSessionGeneration
        let appearance = settingsAppearanceGeneration
        let observer = BearySettingsChildReturnObserver()
        observer.didReturn = { [weak self] in
            guard let self, self.viewIfLoaded?.window != nil,
                  !self.isBeingDismissed, self.presentedViewController == nil,
                  self.settingsAppearanceGeneration == appearance,
                  SessionManager.shared.currentAuthEpoch == ownerEpoch,
                  SessionManager.shared.currentSessionGeneration == ownerGeneration else { return }
            self.refreshAfterChildReturn()
        }
        child.addChild(observer)
        observer.view.frame = .zero
        observer.view.isHidden = true
        observer.view.isUserInteractionEnabled = false
        observer.view.accessibilityElementsHidden = true
        child.view.addSubview(observer.view)
        observer.didMove(toParent: child)
        child.view.accessibilityViewIsModal = true
        view.endEditing(true)
    }

    @objc private func refreshRecovery() {
        recoveryButton.isHidden = !BearyPaths.restoreAdmission.needsRecovery
    }

    @objc private func explainRecovery() {
        guard BearyPaths.restoreAdmission.needsRecovery else { refreshRecovery(); return }
        BearyConfirmSheet.show(
            from: self, title: NSLocalizedString("restore.pending.retry", comment: ""),
            message: NSLocalizedString("restore.pending.help", comment: ""),
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("common.retry", comment: ""), style: .default) { [weak self] in
                    self?.recoveryButton.isEnabled = false
                    BearyBackup.retryInterruptedRestoreFromSettings { [weak self] in
                        self?.recoveryButton.isEnabled = true
                        self?.refreshRecovery()
                        if BearyPaths.restoreAdmission.needsRecovery {
                            self?.showToast(message: NSLocalizedString("restore.pending.failed", comment: ""))
                        }
                    }
                },
                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
            ])
    }

    override func accessibilityPerformEscape() -> Bool {
        if isModalInPresentation { identityHeader.requestBack() } else { closeButtonTapped() }
        return true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        logSettingsLayout(tag: "appear")
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateColumnWidth()
        identityHeader.updateProfileHeight()
    }

    /// 视觉批：设置页渐进披露的一组折叠（规范 §3：点按展开，展开动效走
    /// 局部状态 0.18s、箭头旋转指示）。卡内结构 = 标题行 + 可折叠体：
    /// 标题行走组标题口径（12 灰 kern 1，见 makeSectionTitle）+ 行尾下箭头
    /// （官方包 icon_chevron_down 16 灰，通知卡同款）；体是行栈，初始收起
    /// （isHidden，栈自动归零高度），行包容器与分隔线口径与 makeGroupCard
    /// 一致（行上下 14、左右 16、行间 0.5pt 细线），可点行的覆盖按钮按
    /// makeGroupCard 的审计口径改钉包容器四边（只扩留白区，不盖同行控件）。
    final class SettingsDisclosure {
        let card: UIView
        let headerButton: UIButton
        let bodyStack: UIStackView
        let bodyWrappers: [UIView]
        /// 行间分隔线（与 bodyWrappers 平行：第 i 条位于 wrapper[i] 与 wrapper[i + 1] 之间）。
        let bodySeparators: [UIView]
        let chevron: UIImageView
        var isExpanded = false
        init(card: UIView, headerButton: UIButton, bodyStack: UIStackView, bodyWrappers: [UIView], bodySeparators: [UIView], chevron: UIImageView) {
            self.card = card
            self.headerButton = headerButton
            self.bodyStack = bodyStack
            self.bodyWrappers = bodyWrappers
            self.bodySeparators = bodySeparators
            self.chevron = chevron
        }
    }

    /// 第七轮审计 09：阅读锚点——上方插入/删除内容前后，保持用户
    /// 正在看的设置区在屏幕上的位置不动。采样时取候选视图里第一个与
    /// 当前视口相交且当时可见的（其顶边相对视口的位置即锚点）；恢复时
    /// 按其新位置修正 contentOffset（钳制在合法范围）。候选视图须是
    /// 本次变化点下方的持久视图——变化点本身及其同批显隐的容器不能
    /// 当锚点，采样时它们的帧还无意义。
    struct SettingsScrollAnchor {
        let view: UIView
        /// 锚点顶边相对视口顶边的位置。
        let viewportY: CGFloat
    }

    // MARK: - 导出我的数据（客户端拼 JSON，不新编服务端接口）

    /// 导出钉住的账号与凭据：token = 导出开始时共享桶里的当前会话
    /// token（只读一次，之后全程用它发隔离请求）；epoch = 同一时刻的
    /// 鉴权代际；userId = 隔离 /me 回包确认后的账号 id（导出开始时
    /// currentUser 可能尚未刷新，故先以 /me 为准，之后各步再比对）。
    typealias BearyExportPin = (userId: Int?, token: String, epoch: Int, scope: BearyOrdinaryExportScope)

    /// 审计四轮 16：启动时清掉过期导出临时文件——只认 teddyhn-data- 前缀、
    /// 只清超过 24 小时的文件，不碰 tmp 里其他东西。分享收起即删仍是主路径，
    /// 本处只兜中途退出残留。
    /// AppDelegate 启动时在后台调一次。
    enum BearyExportTempFileCleanup {
        private static let staleInterval: TimeInterval = 24 * 60 * 60

        static func cleanStaleExportFiles() {
            DispatchQueue.global(qos: .utility).async {
                let fileManager = FileManager.default
                let tmp = BearyPaths.temporary
                guard let names = try? fileManager.contentsOfDirectory(atPath: tmp.path) else { return }
                let now = Date()
                for name in names where name.hasPrefix("teddyhn-data-") {
                    let url = tmp.appendingPathComponent(name)
                    var isDirectory: ObjCBool = false
                    guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
                          !isDirectory.boolValue else { continue }
                    let attributes = try? fileManager.attributesOfItem(atPath: url.path)
                    let stamp = (attributes?[.creationDate] as? Date)
                        ?? (attributes?[.modificationDate] as? Date)
                    if let stamp = stamp, now.timeIntervalSince(stamp) > staleInterval {
                        try? fileManager.removeItem(at: url)
                    }
                }
            }
        }
    }

    /// 第 7 项分页结果：entries=已取条目；complete=true 时 reason 恒为 nil；
    /// complete=false 的情形——某页请求失败（reason="第 X 页失败"，X=depth+1，
    /// depth 从 0 计故首失败页为“第 1 页失败”；回包缺 entries 键、满页末条缺
    /// createdAt 游标均视同本页失败，同 reason）或已取满 20 页仍可能有下一页
    /// （reason="已达 20 页上限”）；满页末条缺 id（游标不完整）与续翻游标未推进亦为截断类（reason="游标不完整"/"游标未推进"）。调用方据此 fail-closed（失败）/ 部分标注（触顶），
    /// 再不允许静默拿已取数据当完整文件出。
    typealias BearyExportPageResult = (entries: [Entry], complete: Bool, reason: String?)

    /// 设置页点出新页的统一呈现口（117 终态偏离兜底，公共路径修法）：
    /// 设置主页 presentSettings 已有两道保险（呈现前定帧 + 完成回调复位），
    /// 但下面各子页一直是裸 present、无完成回调——偏移若落在呈现完成时，
    /// 页内守卫又早已在动画中途消费掉，就没有任何一处再校正。本 helper 把
    /// 两道保险收到一处：呈现前先在最终帧布局一次，呈现完成时帧偏离窗口
    /// bounds 或 transform 非单位阵就复位 + 重布局；动画已结束，复位无跳变。
    /// 不改转场类型、方向、时长，不重建节点、不重播动效。
    /// 审计-个人页设置：设置页 present 连点守卫（真机是丢弃还是叠页未证实，
    /// 守卫本身安全：呈现动画在途时后续点按直接忽略，动画结束自动解禁，
    /// 不改转场、不改目标页；已 present 出子页时同样忽略，避免叠页）。
    var isPresentingSettingsPage = false
    /// 设置子页的 EdgeDismiss 强持有（transitioningDelegate 弱引用；各子页
    /// 开页时原先各设 fadeRise，本函数统一改走 EdgeDismiss，见下）。
    var settingsPageEdgeDismiss: BearyEdgeDismissController?

    // MARK: - 反馈与建议（2026-10-28 反馈 v3，路线 A）

    // 开发者模式入口：版本号 2 秒窗内连点 5 次进入（并打开总开关）；
    // 已开启时连点只打开页面。平时设置页里没有任何入口行。
    // 上架合规审计 H3：仅 DEBUG／测试版保留该入口，商店版恒不存在。
    var versionTapCount = 0
    var versionTapWindowStart: Date?

    @objc func versionFooterTapped() {
        // 商店版恒不存在入口（渠道 fail-closed 后缺失渠道也走这里）：
        // 连点不计数、不开总开关、不开开发者模式页。
        guard BearyDeveloperMode.isAvailable else { return }
        let now = Date()
        if let start = versionTapWindowStart, now.timeIntervalSince(start) > 2.0 {
            versionTapCount = 0
        }
        if versionTapCount == 0 {
            versionTapWindowStart = now
        }
        versionTapCount += 1
        guard versionTapCount >= 5 else { return }
        versionTapCount = 0
        versionTapWindowStart = nil
        BearyDeveloperMode.shared.setEnabled(true, window: view.window)
        refreshDeveloperModeRow()
        openDeveloperModePage()
    }

    // 开发者模式行（仅开启时可见）：开着时在「反馈与建议」组内出现，点按进开发者模式页。
    var developerModeRow: UIView?
    /// 开发者模式行的包容器与其前分隔线（随开发者模式行同隐同显）。
    var developerModeWrapper: UIView?
    var developerModeSeparator: UIView?

    /// Plus 页入口②：设置页 Plus 组首行点按进 Plus 展示页。状态与入口行尾同源
    /// （plusDetail 已到时用永久／有效期判定，未到时退回 /me 的 plus）。
    var isPlusMember: Bool {
        // 与功能门同一真相源（opt-B11）：RevenueCat/限免/plusUntil 走统一门，
        // detail 只作补充（webhook 未到时 detail 先到也不漏）。
        if BearyPlusGate.isRealPlus(user: SessionManager.shared.currentUser) { return true }
        if let detail = currentPlusDetail {
            return BearyDeveloperMode.effectivePlus(detail.permanent == true || (detail.effectiveUntil ?? 0) > Date.nowMs)
        }
        return false
    }
}

/// Appearance callbacks cover both UIKit's nonanimated close and the existing
/// edge animator, without a second presentation or a timed retry.
private final class BearySettingsChildReturnObserver: UIViewController {
    var didReturn: (() -> Void)?
    private var appeared = false
    private var dismissalStarted = false

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        dismissalStarted = parent?.isBeingDismissed == true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appeared = true
        dismissalStarted = false
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard appeared, let owner = parent,
              dismissalStarted || owner.isBeingDismissed || owner.presentingViewController == nil else { return }
        // UIKit finishes clearing the modal relationship after appearance callbacks.
        DispatchQueue.main.async { [self, weak owner] in
            guard owner?.presentingViewController == nil else { return }
            let callback = self.didReturn
            self.didReturn = nil
            callback?()
        }
    }
}
