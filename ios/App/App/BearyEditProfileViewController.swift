import UIKit
import PhotosUI

// ===== beary 原生编辑资料页（只此一文件；不改 BearyAPI.swift、不改 SceneDelegate、不改 pbxproj）=====
// 对照源（均已先读核实，以服务端为准）：
// - 网页站内编辑页 ~/workspace/teddy_site/beary.html openEditPage / edSaveAll：
//   表单 = 头像 / 名字 / handle；保存顺序先 handle、后名字。
//   （2026-12-09 Li 定：景深封面功能下掉，编辑页不再提供换封面入口。）
// - 账户 Worker ~/workspace/teddy_accounts_v2/worker.js：
//   POST /api/account/handle：body {handle}，格式 ^[a-z0-9_]{3,20}$，无改名冷却；
//   占用返回 taken。
//   PUT /api/account/profile：body 按需带 display_name / avatar，
//   名字 ≤30 字且非空时至少含一个文字；头像须为 data:image/*;base64 且
//   长度 ≤200000。
//   注意：头像没有独立上传端点，网页头像上传同样走
//   PUT /api/account/profile 的 dataURL 字段，本页与之一致。
// - 图片压缩口径照网页：头像居中裁正方形 → 256px JPEG 0.85。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，
// 不用 if-let 简写；颜色只走 BearyColors；不新增玻璃效果；无 force unwrap；
// 本页不自己 dismiss，保存 / 取消 / 登录失效一律走回调，容器决定去向与刷新。
// 批 D 签名行（2026-10-30）：表单在名字行下方加签名行（58 标签 + 单行输入，
// 占位“写一句属于你的话”，60 字）；保存与名字同走 PUT /api/account/profile
// （字段 signature，清空发 null）。调用方不改：初值由本页经 /me 取 id 后调
// 既有 fetchUserProfile 自取；个人页签名编辑同步移除、只留展示。
// 签名服务端存（2026-10-31 批，后端已修；本文件旧注“PUT 不处理 signature”
// 已过期）：PUT 写 users.signature，清空发 null，超 60 字报 signature_too_long，
// 回包前回读当前行原样 echo；/me 不下发 signature，编辑页初值走公开资料口取。

class BearyEditProfileViewController: UIViewController {

    /// 保存成功后调用：容器接线到刷新个人主页（与关闭编辑页）。
    var onSaved: (() -> Void)?

    /// 点关闭时调用：容器接线到关闭编辑页。
    var onCancel: (() -> Void)?

    /// 保存时会话失效：容器接线到登录页。
    var onRequireLogin: (() -> Void)?

    let initialDisplayName: String?
    let initialHandle: String?
    let initialAvatarUrl: String?

    init(displayName: String?, handle: String?, avatarUrl: String?, userId: Int? = nil, signature: String? = nil) {
        self.initialDisplayName = displayName
        self.initialHandle = handle
        self.initialAvatarUrl = avatarUrl
        // A7：入口同时带已确认的账号 ID 与本人主页已有的签名（首屏直接带初值，
        // 见 viewDidLoad）；签名缺失时按已知 ID 补查，不等 /me。
        self.fetchedUserId = userId
        self.initialSignature = signature
        self.committedDisplayName = displayName
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// 待存头像字节（方裁压缩后的 JPEG）：保存时落本地持久目录＋
    /// 哈希记录，不再 PUT avatar dataURL（头像本地化切片 1）。
    var pendingAvatarData: Data?
    var avatarChanged = false
    /// 游客模式：只开头像入口（昵称／用户名／签名无游客本地逻辑，
    /// 表单整组隐藏，保存只落本地头像）。容器按登录态置位。
    var isGuestProfile = false
    var isSaving = false
    /// 第八轮审计 06：裁剪确认后的压缩在后台跑，期间的并发守门。
    /// 压缩是异步的，确认回调返回后、压缩完成前存在窗口：保存点按会读到
    /// 旧的待存标记（新图被静默丢出本次保存），后一次确认会与前一次
    /// 压缩重叠。isCompressingImage 冻结保存钮（见 updateSaveButtonState），
    /// imageCompressGeneration 只让最后一次确认的压缩结果落地。
    var isCompressingImage = false
    var imageCompressGeneration = 0
    /// 压缩专用串行队列（与编辑器 imagePrepQueue 同口径：userInitiated，
    /// 后台算、主线程落结果）。
    let imageCompressQueue = DispatchQueue(label: "beary.editProfile.imageCompress", qos: .userInitiated)
    /// Mantis 裁剪回调转接的持有：delegate 是 weak，须强持有直到回调跑完，
    /// 回调结束由 onFinished 清掉（见下方 presentCropEditor）。
    var mantisCropHandler: BearyMantisCropHandler?
    /// 提交快照（保存三件套第 2 项）：点保存时一次性定格全部提交值，
    /// 后续 handle / profile 两步只读快照，不再读输入框与待存标记——
    /// 弱网等待中界面即使能改（现已冻结，见 updateSaveButtonState），
    /// 提交的也恒为点按时的内容，不出现“界面是新内容、提交的是旧内容”。
    struct SaveSnapshot {
        let displayName: String
        let handle: String
        let handleChanged: Bool
        let nameChanged: Bool
        let avatarData: Data?
        let avatarChanged: Bool
        let signatureValue: String
        let signatureChanged: Bool
    }
    var savingSnapshot: SaveSnapshot?
    /// 乐观保存（2026-11-28 ②）：点保存时先把新值写进 currentUser 快照并调
    /// onSaved，个人页立刻变新；保存前的旧值留一份，失败写回。签名不在
    /// currentUser 里（/me 不下发、初值走公开资料口），无本地快照可写——
    /// 与名字/头像同款乐观：点按即调 onSaved、不等回包 echo，echo 核对仍在
    /// finishSavingSuccess 里做，未确认走 verifySignatureAfterSave 复核。
    struct OptimisticProfileBackup {
        let displayName: String
        let handle: String
    }
    var optimisticBackup: OptimisticProfileBackup?
    /// 乐观保存已调 onSaved（页已关）：失败走 toast，不再弹 alert（无处贴）。
    var optimisticDismissed = false
    /// 失败 toast 的落点：onSaved 关页后本页 view 已不在窗口，失败时 toast
    /// 须贴在关页后仍可见的底层 view 上；点按时先记下 presentingViewController
    /// 的 view，失败回滚与签名复核都贴它。
    var optimisticToastContainer: UIView?
    /// 自持：onSaved 关页后无任何对象强持有本页，请求闭包只持 weak self；
    /// 保存落定前自持一次，成功/失败/签名复核落定即放掉，否则失败回滚与
    /// 成功复核跑不到。
    var optimisticSaveRetainer: BearyEditProfileViewController?
    /// 5xx/超时后台重试一次的用掉标记（两步各一次；4xx 立刻回滚，不重试）。
    var handleRetryUsed = false
    var profileRetryUsed = false
    /// 成功后提交的基线：initialDisplayName 是 let，成功后改名仍需新的
    /// 比较基线（容器不 dismiss 的兜底下，再点关闭不再误判未保存）。
    var committedDisplayName: String?
    /// 批 D 签名行（2026-10-30：编辑统一到本页，个人页只做展示）：
    /// A7：入口已带已确认的账号 ID 与本人主页已有的签名时首屏直接带初值
    /// （见 viewDidLoad）；签名缺失时按已知 ID 补查（fetchInitialSignature）；
    /// 两者皆无才走旧口径（/me 取 id 再串行拉签名）。/me 本身不下发
    /// signature，不改 /me；拉不到初值时空输入不发（防把未知旧值误删成空），
    /// 非空输入仍按改动发。
    var initialSignature: String?
    var signatureLoaded = false
    var signatureEdited = false
    var signatureFetchStarted = false
    /// 改昵称防抖预检（数据同步审阅 #10）：输入停 0.6s 后调 search
    /// 精确匹配他人的显示名；仅提示、永不拦保存。
    var namePrecheckWorkItem: DispatchWorkItem?
    var namePrecheckTask: URLSessionDataTask?
    /// G3：handle POST 成功后立即记下的已提交 handle（initialHandle 是 let，不可改；
    /// 重试时以它为准，不再重发已成功的 handle 步）。
    var submittedHandle: String?
    /// G3/U1 共用的 handle 比较基线：已提交的优先于初始值。
    var effectiveHandle: String {
        return submittedHandle ?? initialHandle ?? ""
    }
    /// P2-1：600 列上限约束（宽 ≥821 才激活；宽 ≤820 时停用，改由 750 优先级的
    /// 屏宽 -40 约束撑满，与个人主页 isDesktopColumn 同口径；开关见 viewDidLayoutSubviews）。
    var contentColumnWidthCap: NSLayoutConstraint?

    /// 116 子页空白守卫（同 BearySettingsSubpages.swift 守卫说明；本页无独立顶栏，
    /// 以 scrollView 为顶视图——其 top 钉在安全区顶部，minY 偏离即判异常）。
    let subpageLayoutGuard = BearySubpageLayoutGuard()
    let scrollView: UIScrollView = {
        let scrollViewValue = UIScrollView()
        scrollViewValue.translatesAutoresizingMaskIntoConstraints = false
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollViewValue.delaysContentTouches = false
        return scrollViewValue
    }()

    let contentStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = BearySpace.lg
        stackValue.alignment = .fill
        return stackValue
    }()

    lazy var closeButton: BearyGlassButton = {
        let buttonValue = BearyGlassButton.navCircle(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        // 全屏页左上角统一左箭头：此前是文字“关闭”，现改 icon_back 图标钮
        // （左上角位置与 44pt 热区不动，行为仍是 closeButtonTapped 走 requestExit）。
        buttonValue.setTitle(nil, for: .normal)
        buttonValue.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        buttonValue.tintColor = BearyColors.ink
        buttonValue.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        buttonValue.addTarget(self, action: #selector(closeButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    lazy var saveButton: UIButton = {
        let buttonValue = UIButton(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("books.save", comment: ""), for: .normal)
        buttonValue.setTitleColor(BearyColors.ink, for: .normal)
        // 按钮普查：裸 15pt 粗体改 scaledFont，跟随系统字号（顶行 44 高，最大档不裁剪）。
        buttonValue.titleLabel?.font = BearyDynamicType.smallActionFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.addTarget(self, action: #selector(saveButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    /// 1-8：保存进行态圈转指示（贴在保存钮左侧钮外空隙，不占钮内 44 宽，
    /// 故标题恒为“保存”，不再改“保存中…”而被裁字）。
    let savingSpinner = BearyRefreshIconView()

    /// F9：头像上传行内进度——保存 PUT 的上传字节进度（接线见 saveProfile
    /// 的 uploadProgress，传输层 BearyAPI.request 已有该回调）。只在本次保存
    /// 改了头像时亮对应行；纯文字保存不亮，仍只走保存钮旁转圈兜底。
    /// 进度封顶 0.95（字节发完、等回包期间不先满格），成功／失败回包即撤。
    let avatarUploadProgressView: UIProgressView = {
        let progressViewValue = UIProgressView(progressViewStyle: .default)
        progressViewValue.translatesAutoresizingMaskIntoConstraints = false
        progressViewValue.progressTintColor = BearyColors.orange
        progressViewValue.trackTintColor = UIColor(white: 1, alpha: 0.4)
        progressViewValue.progress = 0
        progressViewValue.isHidden = true
        progressViewValue.accessibilityLabel = NSLocalizedString("editprofile.uploading_avatar", comment: "")
        return progressViewValue
    }()


    /// 上传字节进度已展示到的最大值（单调递增，防回包抖动回退）。
    var uploadProgressValue: Float = 0

    let titleLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.pageTitleFont()
        labelValue.textColor = BearyColors.ink
        labelValue.textAlignment = .center
        labelValue.text = NSLocalizedString("editprofile.title", comment: "")
        return labelValue
    }()


    /// F14：头像包容器（80 头像 + 相机角标）；头像点按钮
    /// 为 scrollView 级覆盖层（约束锚头像框，见 buildLayout 末尾）。
    let avatarWrap = UIView()

    let avatarImageView: UIImageView = {
        let imageViewValue = UIImageView()
        imageViewValue.translatesAutoresizingMaskIntoConstraints = false
        imageViewValue.backgroundColor = BearyColors.surface2
        imageViewValue.contentMode = .scaleAspectFill
        imageViewValue.clipsToBounds = true
        imageViewValue.layer.cornerRadius = 40
        // 与个人主页同款：头像圈 3.5pt、圈色走 bg（深浅切换见 updateDynamicLayerColors）。
        imageViewValue.layer.borderWidth = 3.5
        return imageViewValue
    }()

    /// F14：相机角标（网页 ed-ava-cam 口径：27 圆、ink 底、内 14 相机图；
    /// 2026-11-06 改令：去掉 2pt 白圈描边，角标直接贴底）。
    let avatarCamBadge: UIView = {
        let badge = UIView()
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.backgroundColor = BearyColors.ink
        badge.layer.cornerRadius = 13.5
        badge.clipsToBounds = true
        badge.isUserInteractionEnabled = false
        let icon = UIImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.image = BearyIconImages.image(named: "icon_camera", pointSize: 14)
        icon.tintColor = BearyColors.bg
        icon.contentMode = .scaleAspectFit
        badge.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14),
        ])
        return badge
    }()


    /// F14：头像本身就是更换入口（网页 edAvaBtn 口径）；旧并排「更换头像」文字钮取消。
    lazy var avatarTapButton: UIButton = {
        let buttonValue = UIButton(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.addTarget(self, action: #selector(avatarButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        buttonValue.accessibilityLabel = NSLocalizedString("editprofile.change_avatar_accessibility", comment: "")
        return buttonValue
    }()

    /// 黄脸动态层（Li 2026-12-18）：盖在 avatarImageView 上播，
    /// 静态图留兜底；选照片/存量其他包时藏。
    let animatedAvatarView: BearyWinkfoldAnimatedAvatarView = {
        let view = BearyWinkfoldAnimatedAvatarView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isHidden = true
        return view
    }()

    func setAnimatedAvatar(slug: String?) {
        if animatedAvatarView.superview == nil {
            avatarImageView.addSubview(animatedAvatarView)
            NSLayoutConstraint.activate([
                animatedAvatarView.topAnchor.constraint(equalTo: avatarImageView.topAnchor),
                animatedAvatarView.leadingAnchor.constraint(equalTo: avatarImageView.leadingAnchor),
                animatedAvatarView.trailingAnchor.constraint(equalTo: avatarImageView.trailingAnchor),
                animatedAvatarView.bottomAnchor.constraint(equalTo: avatarImageView.bottomAnchor),
            ])
        }
        animatedAvatarView.configure(slug: slug)
    }

    /// 头像外框口径（Li 2026-12-16）：默认头像（Winkfold 原样形状）不套
    /// 外框、完整外形显示；自定义头像保留圆形外框裁切。
    func applyAvatarFrame(isDefaultAvatar: Bool) {
        if isDefaultAvatar {
            avatarImageView.contentMode = .scaleAspectFit
            avatarImageView.backgroundColor = .clear
            avatarImageView.clipsToBounds = false
            avatarImageView.layer.cornerRadius = 0
            avatarImageView.layer.borderWidth = 0
        } else {
            avatarImageView.contentMode = .scaleAspectFill
            avatarImageView.backgroundColor = BearyColors.surface2
            avatarImageView.clipsToBounds = true
            avatarImageView.layer.cornerRadius = 40 // beary-lint: allow 头像直径 80 的一半，圆形半径无 token
            avatarImageView.layer.borderWidth = 3.5
        }
    }

    let nameField: UITextField = {
        let fieldValue = UITextField()
        // F15：网页 ed-rinput 口径——16 字、无边框矩形框；占位文案同网页。
        // U7：字号跟随系统（默认档 = 16 不变），高度见下方最小高度约束。
        // 注意：本处是 private let（非 lazy），闭包里不能用 self；
        // delegate／returnKey 仍在 viewDidLoad 里设（原位置不动）。
        BearyFormField.configure(
            fieldValue,
            placeholder: NSLocalizedString("profile.edit.name_placeholder", comment: "")
        )
        return fieldValue
    }()

    let handlePrefixLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        // 与同行输入框同款 16 scaled。
        labelValue.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 16))
        labelValue.textColor = BearyColors.gray
        labelValue.text = "@"
        return labelValue
    }()

    let handleField: UITextField = {
        let fieldValue = UITextField()
        // U7：字号跟随系统（默认档 = 16 不变），高度见下方最小高度约束。
        // 注意：本处是 private let（非 lazy），闭包里不能用 self；
        // delegate／returnKey 仍在 viewDidLoad 里设（原位置不动）。
        BearyFormField.configure(
            fieldValue,
            placeholder: NSLocalizedString("profile.edit.handle_placeholder", comment: ""),
            autocapitalizationType: .none
        )
        return fieldValue
    }()

    /// 批 D 签名行：与名字行同款单行输入（58 标签 + 16 字输入框）；占位与
    /// 个人页未设占位同文案（去 ›，输入框占位不带箭头）；60 字上限与原个人页
    /// 弹框截断口径一致（打字即截断见 delegate，保存时再校验一次）。
    /// 签名行不配图标（表单行统一只有文字标签，不自绘、不补新图标）。
    let signatureField: UITextField = {
        let fieldValue = UITextField()
        // U7：字号跟随系统（默认档 = 16 不变），高度见下方最小高度约束。
        // 注意：本处是 private let（非 lazy），闭包里不能用 self；
        // delegate／returnKey／敲键回调仍在 viewDidLoad 里设（原位置不动）。
        BearyFormField.configure(
            fieldValue,
            placeholder: NSLocalizedString("login.profile.bio_placeholder", comment: ""),
            clearButtonMode: .whileEditing
        )
        return fieldValue
    }()

    /// 改昵称内联提示（数据同步审阅 #10）：名字行下方的内联提示
    /// （标签 58＋间隙 14 对齐输入框）；
    /// 预检命中／上次保存失败复现时显示，其余时间整行隐藏（stack 会收起）。
    let nameHintLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.captionFont()
        labelValue.textColor = BearyColors.destructiveText
        labelValue.numberOfLines = 0
        labelValue.lineBreakMode = .byCharWrapping
        return labelValue
    }()
    var nameHintWrap: UIView?
    /// 输入容器（surface2 底＋聚焦阴影＋错误红边，buildLayout 里建）；
    /// 名字／签名内联提示出现时同步亮红边。
    var nameFieldContainer: BearyInputContainer?
    var signatureFieldContainer: BearyInputContainer?
    /// 签名行下方的内联提示：只用于上次保存失败复现（signature_too_long），
    /// 与名字行同款；签名无输入时预检。
    let signatureHintLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.captionFont()
        labelValue.textColor = BearyColors.destructiveText
        labelValue.numberOfLines = 0
        labelValue.lineBreakMode = .byCharWrapping
        return labelValue
    }()
    var signatureHintWrap: UIView?

    /// 加入日期只读行（2026-12-14 Li 定）：值走公开资料 created_at
    /// （毫秒），与签名同回包取（fetchInitialSignature）；拉不到整行隐藏。
    /// 游客表单整组隐藏，本行在表单内天然不出现。
    let joinedValueLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.secondaryFont()
        labelValue.textColor = BearyColors.gray
        labelValue.adjustsFontForContentSizeCategory = true
        return labelValue
    }()
    var joinedRowWrap: UIView?
    var joinedSeparatorView: UIView?

    /// 入口已确认的账号 id（签名初值拉取与在途恢复用；缺失时 /me 补）。
    var fetchedUserId: Int?

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildLayout()
        // U3：输入框 Return 收起/切换 + 滑动收键盘 + 键盘顶起时调 inset
        //（私信页口径：三通知全齐，帧转视图坐标后算实际遮挡，浮动键盘不按全高垫）。
        nameField.delegate = self
        signatureField.delegate = self
        // UID（2026-12-17 Li 定）：10 位随机数字、唯一、不可更改，只读展示。
        handleField.isEnabled = false
        handleField.textColor = BearyColors.gray
        nameField.returnKeyType = .next
        signatureField.returnKeyType = .next
        handleField.returnKeyType = .done
        // 改昵称防抖预检（数据同步审阅 #10）：与签名行的 editingChanged 同款接线。
        nameField.addTarget(self, action: #selector(nameFieldChanged), for: .editingChanged)
        signatureField.addTarget(self, action: #selector(signatureFieldChanged), for: .editingChanged)
        scrollView.keyboardDismissMode = .interactive
        NotificationCenter.default.addObserver(self, selector: #selector(editKeyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(editKeyboardWillChangeFrame(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(editKeyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        nameField.text = initialDisplayName
        handleField.text = initialHandle
        // 头像初值读本地记录优先（游客 -1 桶亦然）；本地无字节时
        // 回落服务端路径（未迁移的存量头像）。
        if let localAvatarData = BearyProfileAssetsStore.avatarData(accountId: BearyAvatarLocal.accountId),
           let localAvatarImage = UIImage(data: localAvatarData) {
            applyAvatarFrame(isDefaultAvatar: BearyWinkfoldAvatars.isDefaultAvatarData(localAvatarData))
            avatarImageView.image = localAvatarImage
            setAnimatedAvatar(slug: BearyWinkfoldAvatars.doodlesSlug(forData: localAvatarData))
        } else if let avatarPath = initialAvatarUrl, !avatarPath.isEmpty {
            if avatarPath.hasPrefix("data:"),
               let commaIndex = avatarPath.firstIndex(of: ","),
               let avatarData = Data(base64Encoded: String(avatarPath[avatarPath.index(after: commaIndex)...])),
               let avatarImage = UIImage(data: avatarData) {
                // /me 下发的 avatar 本就是 data:image;base64（账户 Worker 直接存 dataURL），
                // BearyImageURLs.avatarURL 遇 data: 会返回 nil，故这里直接解码显示。
                applyAvatarFrame(isDefaultAvatar: BearyWinkfoldAvatars.isDefaultAvatarData(avatarData))
                avatarImageView.image = avatarImage
                setAnimatedAvatar(slug: BearyWinkfoldAvatars.doodlesSlug(forData: avatarData))
            } else if let avatarURLValue = BearyImageURLs.avatarURL(avatarPath) {
                applyAvatarFrame(isDefaultAvatar: false)
                setAnimatedAvatar(slug: nil)
                avatarImageView.bearySetImage(url: avatarURLValue, placeholder: nil)
            }
        } else {
            applyAvatarFrame(isDefaultAvatar: true)
            avatarImageView.image = BearyWinkfoldAvatars.defaultImage(accountId: BearyAvatarLocal.accountId)
            setAnimatedAvatar(slug: BearyWinkfoldAvatars.defaultSlug(accountId: BearyAvatarLocal.accountId))
        }
        updateDynamicLayerColors()
        // A7：入口同时带已确认的账号 ID 与本人主页已有的签名——首屏直接带初值，
        // 不等 /me；签名缺失时按已知 ID 立即补查；两者皆无才走旧口径
        //（/me 取 id 再串行拉签名；C4：邮箱行已删，/me 不再为本页补邮箱，
        // 邮箱只在设置页 ID 卡呈现）。
        if let signature = initialSignature {
            signatureField.text = signature
            signatureLoaded = true
            // 入口带入的已确认签名同步进基线缓存，离线进页可复用。
            if let bucketId = BearyPendingProfileEdit.bucketId(isGuest: isGuestProfile, accountId: currentAccountId) {
                BearyProfileSignatureBaseline.save(signature: signature, accountId: bucketId)
            }
        } else if !isGuestProfile,
                  let bucketId = BearyPendingProfileEdit.bucketId(isGuest: isGuestProfile, accountId: currentAccountId),
                  let cachedSignature = BearyProfileSignatureBaseline.load(accountId: bucketId) {
            // 签名缓存基线：离线（或拉取未回）先按上次确认值显示，
            // 改动判定与 pending 比对都有签名一腿；在线拉取回来刷新。
            initialSignature = cachedSignature
            signatureField.text = cachedSignature
            signatureLoaded = true
        }
        if isGuestProfile {
            // 游客只设头像：不拉签名／me，不恢复在途文字改动。
        } else if fetchedUserId != nil {
            // 已确认的 ID：立即按已知 ID 拉公开资料（签名初值＋加入日期
            // 同回包；签名已带初值时回包只刷新未编辑的字段，不覆盖已打内容）。
            fetchInitialSignature()
        } else {
            // 13：本地已有当前账号 ID 时先用它拉签名初值，不等 /me；
            // /me 回来补 id 后再拉一次（fetchInitialSignature 只取一次）。
            fetchInitialSignature()
            refreshInitialFromMe()
        }
        // 在途改资料恢复（数据同步审阅 #7）：上次保存未落定即被杀时，
        // 基线未变就把未同步的文字填回并提示；基线已变则丢弃记录。
        if !isGuestProfile {
            restorePendingProfileEditIfNeeded()
            // 上次保存失败复现（数据同步审阅 #10）：值仍对得上即在字段旁
            // 内联复现原因；值已变则丢弃记录。
            restoreLastSaveFailureHint()
        }
    }

    /// 本页的账号 id（入口已确认的优先，否则本地会话）。
    var currentAccountId: Int? {
        return fetchedUserId ?? SessionManager.shared.currentUser?.id
    }

    /// 批 D 签名改动判定（trim 后比较）：已拉到初值时与初值比；未拉到初值时
    /// 只有非空输入才算改动——空输入不发，避免把未知的旧签名误删成空。
    var signatureHasChange: Bool {
        let current = (signatureField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if signatureLoaded {
            let initial = (initialSignature ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return current != initial
        }
        return !current.isEmpty
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        subpageLayoutGuard.resetForAppearance()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // P2-1：仅 iPad 且宽 ≥821 才锁 600 上限；其余停用上限，屏宽 -40 约束撑满。
        contentColumnWidthCap?.isActive = BearyDesktop.isWide(view.bounds.width)
        subpageLayoutGuard.applyIfNeeded(page: "编辑资料", view: view, topView: scrollView)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 117 终态偏离兜底：动画结束后的最终帧再校一次。
        subpageLayoutGuard.applyAfterAppearance(page: "编辑资料", view: view, topView: scrollView)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateDynamicLayerColors()
    }

    // MARK: - 动作

    /// U1：未保存改动 = 头像动过，或名字/handle 文本与基线（或已提交 handle）不一致。
    /// 名字基线是 committedDisplayName（初始值，成功后更新为已提交值）。
    var hasUnsavedChanges: Bool {
        if avatarChanged {
            return true
        }
        let nameValue = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if nameValue != (committedDisplayName ?? "") {
            return true
        }
        let handleValue = (handleField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if handleValue != effectiveHandle {
            return true
        }
        if signatureHasChange {
            return true
        }
        return false
    }


    /// 后台结果的 toast 落点：乐观关页后贴底层 view，未关页仍贴本页 view。
    var backgroundToastContainer: UIView {
        if optimisticDismissed, let container = optimisticToastContainer {
            return container
        }
        return view
    }
}
