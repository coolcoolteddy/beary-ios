import UIKit
import PhotosUI

// ===== beary 原生编辑资料页（只此一文件；不改 BearyAPI.swift、不改 SceneDelegate、不改 pbxproj）=====
// 对照源（均已先读核实，以服务端为准）：
// - 网页站内编辑页 ~/workspace/teddy_site/beary.html openEditPage / edSaveAll：
//   表单 = 头像 / 封面 / 名字 / handle；保存顺序先 handle、后名字。
// - 账户 Worker ~/workspace/teddy_accounts_v2/worker.js：
//   POST /api/account/handle：body {handle}，格式 ^[a-z0-9_]{3,20}$，7 天冷却
//   （首次改名免冷却：服务端仅当已有 handle 且在冷却内才拦；占用返回 taken）。
//   PUT /api/account/profile：body 按需带 display_name / avatar / cover，
//   名字 ≤30 字且非空时至少含一个文字；头像须为 data:image/*;base64 且
//   长度 ≤200000；封面可为 null（移除）或 data:image/*;base64 且 ≤400000。
//   注意：头像 / 封面没有独立上传端点，网页 edUploadCover / 头像上传同样走
//   PUT /api/account/profile 的 dataURL 字段，本页与之一致。
// - 图片压缩口径照网页：头像居中裁正方形 → 256px JPEG 0.85；
//   封面按 [1280/0.8, 1024/0.72, 880/0.62] 逐档试，取首个 ≤400000 的结果。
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

private struct BearyHandleUpdateResponse: Decodable {
    var ok: Bool?
    var handle: String?
}

private struct BearyProfileUpdateResponse: Decodable {
    var ok: Bool?
    /// 服务端回包是否原样带回 signature（审计-个人页设置：签名诚实口径）。
    /// 后端 PUT 回包前回读当前行原样 echo 该键；回包不带该键即“未确认落库”，
    /// 不写本地已提交态；键存在但值为 null = 已确认清空。
    var signature: String?
    var signatureKeyPresent: Bool = false
    /// 服务端回包是否原样带回 birthday_year / birthday_month / birthday_day（签名诚实口径同款）。
    var birthdayYear: Int?
    var birthdayMonth: Int?
    var birthdayDay: Int?
    var birthdayKeyPresent: Bool = false
    /// 服务端回包是否原样带回 country / region / city（生日诚实口径同款）。
    var country: String?
    var region: String?
    var city: String?
    var cityKeyPresent: Bool = false

    enum CodingKeys: String, CodingKey {
        case ok
        case signature
        case birthdayYear
        case birthdayMonth
        case birthdayDay
        case country
        case region
        case city
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok)
        signatureKeyPresent = container.contains(.signature)
        signature = try container.decodeIfPresent(String.self, forKey: .signature)
        birthdayKeyPresent = container.contains(.birthdayYear) || container.contains(.birthdayMonth) || container.contains(.birthdayDay)
        birthdayYear = try container.decodeIfPresent(Int.self, forKey: .birthdayYear)
        birthdayMonth = try container.decodeIfPresent(Int.self, forKey: .birthdayMonth)
        birthdayDay = try container.decodeIfPresent(Int.self, forKey: .birthdayDay)
        cityKeyPresent = container.contains(.country) || container.contains(.region) || container.contains(.city)
        country = try container.decodeIfPresent(String.self, forKey: .country)
        region = try container.decodeIfPresent(String.self, forKey: .region)
        city = try container.decodeIfPresent(String.self, forKey: .city)
    }
}

class BearyEditProfileViewController: UIViewController {

    /// 保存成功后调用：容器接线到刷新个人主页（与关闭编辑页）。
    var onSaved: (() -> Void)?

    /// 点关闭时调用：容器接线到关闭编辑页。
    var onCancel: (() -> Void)?

    /// 保存时会话失效：容器接线到登录页。
    var onRequireLogin: (() -> Void)?

    private let initialDisplayName: String?
    private let initialHandle: String?
    private let initialAvatarUrl: String?
    private let initialCoverUrl: String?

    init(displayName: String?, handle: String?, avatarUrl: String?, coverUrl: String?, userId: Int? = nil, signature: String? = nil, birthdayYear: Int? = nil, birthdayMonth: Int? = nil, birthdayDay: Int? = nil, country: String? = nil, region: String? = nil, city: String? = nil) {
        self.initialDisplayName = displayName
        self.initialHandle = handle
        self.initialAvatarUrl = avatarUrl
        self.initialCoverUrl = coverUrl
        // A7：入口同时带已确认的账号 ID 与本人主页已有的签名（首屏直接带初值，
        // 见 viewDidLoad）；签名缺失时按已知 ID 补查，不等 /me。
        self.fetchedUserId = userId
        self.initialSignature = signature
        self.initialBirthdayYear = birthdayYear
        self.initialBirthdayMonth = birthdayMonth
        self.initialBirthdayDay = birthdayDay
        self.initialCountry = country
        self.initialRegion = region
        self.initialCity = city
        self.committedDisplayName = displayName
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    private var pendingAvatarDataURL: String?
    private var avatarChanged = false
    private var pendingCoverDataURL: String?
    private var coverChanged = false
    private var coverRemoved = false
    /// 横幅当前贴的主题视图（个人页 profileCoverView／festivalWallpaperView
    /// 同款）：主题态时盖住 coverImageView 的位置，.none 时撤掉。
    private var bannerCoverView: ProfileCoverView?
    private var bannerWallpaperView: BearyFestivalWallpaperView?
    private var bannerDimView: UIView?
    /// initialCoverUrl 只拉一次（主题态进页不拉图；切回 .none 时现取）。
    private var didLoadInitialCover = false
    /// 本次选图目标：打开相册时固定（见 avatarButtonTapped / coverTapped），
    /// 之后随 didFinishPicking 的读取闭包与裁剪确认闭包传递，不再重读可变状态。
    private enum PickTarget {
        case avatar
        case cover
    }
    private var pendingPickTarget: PickTarget?
    private var isSaving = false
    /// 第八轮审计 06：裁剪确认后的压缩在后台跑，期间的并发守门。
    /// 压缩是异步的，确认回调返回后、压缩完成前存在窗口：保存点按会读到
    /// 旧的待存标记（新图被静默丢出本次保存），后一次确认会与前一次
    /// 压缩重叠。isCompressingImage 冻结保存钮（见 updateSaveButtonState），
    /// imageCompressGeneration 只让最后一次确认的压缩结果落地。
    private var isCompressingImage = false
    private var imageCompressGeneration = 0
    /// 压缩专用串行队列（与编辑器 imagePrepQueue 同口径：userInitiated，
    /// 后台算、主线程落结果）。
    private let imageCompressQueue = DispatchQueue(label: "beary.editProfile.imageCompress", qos: .userInitiated)
    /// Mantis 裁剪回调转接的持有：delegate 是 weak，须强持有直到回调跑完，
    /// 回调结束由 onFinished 清掉（见下方 presentCropEditor）。
    private var mantisCropHandler: BearyMantisCropHandler?
    /// 提交快照（保存三件套第 2 项）：点保存时一次性定格全部提交值，
    /// 后续 handle / profile 两步只读快照，不再读输入框与待存标记——
    /// 弱网等待中界面即使能改（现已冻结，见 updateSaveButtonState），
    /// 提交的也恒为点按时的内容，不出现“界面是新内容、提交的是旧内容”。
    private struct SaveSnapshot {
        let displayName: String
        let handle: String
        let handleChanged: Bool
        let nameChanged: Bool
        let avatarDataURL: String?
        let avatarChanged: Bool
        let coverDataURL: String?
        let coverChanged: Bool
        let coverRemoved: Bool
        let signatureValue: String
        let signatureChanged: Bool
        let birthdayYear: Int?
        let birthdayMonth: Int?
        let birthdayDay: Int?
        let birthdayChanged: Bool
        let cityCountry: String?
        let cityRegion: String?
        let cityCity: String?
        let cityChanged: Bool
    }
    private var savingSnapshot: SaveSnapshot?
    /// 乐观保存（2026-11-28 ②）：点保存时先把新值写进 currentUser 快照并调
    /// onSaved，个人页立刻变新；保存前的旧值留一份，失败写回。签名不在
    /// currentUser 里（/me 不下发、初值走公开资料口），无本地快照可写——
    /// 与名字/头像同款乐观：点按即调 onSaved、不等回包 echo，echo 核对仍在
    /// finishSavingSuccess 里做，未确认走 verifySignatureAfterSave 复核。
    /// 封面同样不在 currentUser 里（只有 coverVer），乐观写不进快照，成功后
    /// 仍由 refreshMe 同步新 ver（见 finishSavingSuccess）。
    private struct OptimisticProfileBackup {
        let displayName: String
        let handle: String
        let avatar: String?
    }
    private var optimisticBackup: OptimisticProfileBackup?
    /// 乐观保存已调 onSaved（页已关）：失败走 toast，不再弹 alert（无处贴）。
    private var optimisticDismissed = false
    /// 失败 toast 的落点：onSaved 关页后本页 view 已不在窗口，失败时 toast
    /// 须贴在关页后仍可见的底层 view 上；点按时先记下 presentingViewController
    /// 的 view，失败回滚与签名复核都贴它。
    private var optimisticToastContainer: UIView?
    /// 自持：onSaved 关页后无任何对象强持有本页，请求闭包只持 weak self；
    /// 保存落定前自持一次，成功/失败/签名复核落定即放掉，否则失败回滚与
    /// 成功复核跑不到。
    private var optimisticSaveRetainer: BearyEditProfileViewController?
    /// 5xx/超时后台重试一次的用掉标记（两步各一次；4xx 立刻回滚，不重试）。
    private var handleRetryUsed = false
    private var profileRetryUsed = false
    /// 成功后提交的基线：initialDisplayName 是 let，成功后改名仍需新的
    /// 比较基线（容器不 dismiss 的兜底下，再点关闭不再误判未保存）。
    private var committedDisplayName: String?
    /// 批 D 签名行（2026-10-30：编辑统一到本页，个人页只做展示）：
    /// A7：入口已带已确认的账号 ID 与本人主页已有的签名时首屏直接带初值
    /// （见 viewDidLoad）；签名缺失时按已知 ID 补查（fetchInitialSignature）；
    /// 两者皆无才走旧口径（/me 取 id 再串行拉签名）。/me 本身不下发
    /// signature，不改 /me；拉不到初值时空输入不发（防把未知旧值误删成空），
    /// 非空输入仍按改动发。
    private var initialSignature: String?
    private var signatureLoaded = false
    /// 生日初值（入口带服务端值；缺失时 viewDidLoad 读本地卡数据兜底，见下）。
    private var initialBirthdayYear: Int?
    private var initialBirthdayMonth: Int?
    private var initialBirthdayDay: Int?
    /// 生日当前值与是否已确认初值（签名 initialSignature / signatureLoaded 同款口径）。
    private var birthdayYear: Int?
    private var birthdayMonth: Int?
    private var birthdayDay: Int?
    private var birthdayLoaded = false
    private var birthdayEdited = false
    /// 城市初值（入口带服务端值；缺失时 viewDidLoad 读本地卡数据兜底，见下）。
    private var initialCountry: String?
    private var initialRegion: String?
    private var initialCity: String?
    /// 城市当前值与是否已确认初值（生日 initialBirthdayYear / birthdayLoaded 同款口径）。
    private var cityCountry: String?
    private var cityRegion: String?
    private var cityCity: String?
    private var cityLoaded = false
    private var cityEdited = false
    private var signatureEdited = false
    private var signatureFetchStarted = false
    /// 改昵称防抖预检（数据同步审阅 #10）：输入停 0.6s 后调 search
    /// 精确匹配他人的显示名；仅提示、永不拦保存。
    private var namePrecheckWorkItem: DispatchWorkItem?
    private var namePrecheckTask: URLSessionDataTask?
    /// G3：handle POST 成功后立即记下的已提交 handle（initialHandle 是 let，不可改；
    /// 重试时以它为准，不再重发已成功的 handle 步）。
    private var submittedHandle: String?
    /// G3/U1 共用的 handle 比较基线：已提交的优先于初始值。
    private var effectiveHandle: String {
        return submittedHandle ?? initialHandle ?? ""
    }
    /// P2-1：600 列上限约束（宽 ≥821 才激活；宽 ≤820 时停用，改由 750 优先级的
    /// 屏宽 -40 约束撑满，与个人主页 isDesktopColumn 同口径；开关见 viewDidLayoutSubviews）。
    private var contentColumnWidthCap: NSLayoutConstraint?

    /// 116 子页空白守卫（同 BearySettingsSubpages.swift 守卫说明；本页无独立顶栏，
    /// 以 scrollView 为顶视图——其 top 钉在安全区顶部，minY 偏离即判异常）。
    private let subpageLayoutGuard = BearySubpageLayoutGuard()
    private let scrollView: UIScrollView = {
        let scrollViewValue = UIScrollView()
        scrollViewValue.translatesAutoresizingMaskIntoConstraints = false
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        scrollViewValue.delaysContentTouches = false
        return scrollViewValue
    }()

    private let contentStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = 16
        stackValue.alignment = .fill
        return stackValue
    }()

    private lazy var closeButton: BearyHit44Button = {
        let buttonValue = BearyHit44Button(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        // 全屏页左上角统一左箭头：此前是文字“关闭”，现改 icon_back 图标钮
        // （左上角位置与 44pt 热区不动，行为仍是 closeButtonTapped 走 requestExit）。
        buttonValue.setTitle(nil, for: .normal)
        buttonValue.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        buttonValue.tintColor = BearyColors.ink
        buttonValue.accessibilityLabel = "返回"
        buttonValue.addTarget(self, action: #selector(closeButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    private lazy var saveButton: UIButton = {
        let buttonValue = UIButton(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle("保存", for: .normal)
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
    private let savingSpinner = BearyRefreshIconView()

    /// F9：头像／封面上传行内进度——保存 PUT 的上传字节进度（接线见 saveProfile
    /// 的 uploadProgress，传输层 BearyAPI.request 已有该回调）。只在本次保存
    /// 改了头像／封面时亮对应行；纯文字保存不亮，仍只走保存钮旁转圈兜底。
    /// 进度封顶 0.95（字节发完、等回包期间不先满格），成功／失败回包即撤。
    private let avatarUploadProgressView: UIProgressView = {
        let progressViewValue = UIProgressView(progressViewStyle: .default)
        progressViewValue.translatesAutoresizingMaskIntoConstraints = false
        progressViewValue.progressTintColor = BearyColors.orange
        progressViewValue.trackTintColor = UIColor(white: 1, alpha: 0.4)
        progressViewValue.progress = 0
        progressViewValue.isHidden = true
        progressViewValue.accessibilityLabel = NSLocalizedString("editprofile.uploading_avatar", comment: "")
        return progressViewValue
    }()

    private let coverUploadProgressView: UIProgressView = {
        let progressViewValue = UIProgressView(progressViewStyle: .default)
        progressViewValue.translatesAutoresizingMaskIntoConstraints = false
        progressViewValue.progressTintColor = BearyColors.orange
        progressViewValue.trackTintColor = UIColor(white: 1, alpha: 0.4)
        progressViewValue.progress = 0
        progressViewValue.isHidden = true
        progressViewValue.accessibilityLabel = NSLocalizedString("editprofile.uploading_cover", comment: "")
        return progressViewValue
    }()

    /// 上传字节进度已展示到的最大值（单调递增，防回包抖动回退）。
    private var uploadProgressValue: Float = 0

    private let titleLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.pageTitleFont()
        labelValue.textColor = BearyColors.ink
        labelValue.textAlignment = .center
        labelValue.text = "编辑资料"
        return labelValue
    }()

    private let coverImageView: UIImageView = {
        let imageViewValue = UIImageView()
        imageViewValue.translatesAutoresizingMaskIntoConstraints = false
        imageViewValue.backgroundColor = BearyColors.surface2
        imageViewValue.contentMode = .scaleAspectFill
        imageViewValue.clipsToBounds = true
        // F14：网页 ed-banner 口径——180 高、无圆角。
        imageViewValue.layer.cornerRadius = 0
        return imageViewValue
    }()

    /// F14：头像包容器（80 头像 + 相机角标），封面下半压 28；头像点按钮
    /// 为 scrollView 级覆盖层（约束锚头像框、后加层级在封面之上，见 buildLayout 末尾），
    /// 故头像区点按仍走换头像、不与封面点按冲突。
    private let avatarWrap = UIView()

    private let avatarImageView: UIImageView = {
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
    private let avatarCamBadge: UIView = {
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

    /// 2026-10-29 第 14 项：封面透明点按钮（avatarTapButton 同款模式）——
    /// 封面区被提到最上层的内容列间隙盖住时，点按仍能走到换封面。
    /// 2026-11-06 改令：点封面先弹选择框（图库／景深背景），不再直进图库。
    private lazy var coverTapButton: UIButton = {
        let buttonValue = UIButton(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.addTarget(self, action: #selector(presentCoverSourcePicker), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        buttonValue.accessibilityLabel = "更换封面"
        return buttonValue
    }()

    /// F14：头像本身就是更换入口（网页 edAvaBtn 口径）；旧并排「更换头像」文字钮取消。
    private lazy var avatarTapButton: UIButton = {
        let buttonValue = UIButton(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.addTarget(self, action: #selector(avatarButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        buttonValue.accessibilityLabel = "更换头像"
        return buttonValue
    }()

    private let nameField: UITextField = {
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

    private let handlePrefixLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        // 与同行输入框同款 16 scaled。
        labelValue.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 16))
        labelValue.textColor = BearyColors.gray
        labelValue.text = "@"
        return labelValue
    }()

    private let handleField: UITextField = {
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
    private let signatureField: UITextField = {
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

    /// 表单行标签与输入框间距（名字／handle／签名／生日／提示行同款 14，
    /// BearySpace 无对应档，单列常量；与兄弟行同值，外观不变）。
    private static let formRowSpacing: CGFloat = 14

    /// 生日行（2026-11-20 服务端同步，只月日）：与名字行同款单行输入（58 标签 + 16 字
    /// 输入框）；只读文本框，点按弹日期选择器（ID 卡表单同款 wheels）；工具栏带
    /// 「清除」可清空。生日行不配图标（表单行统一只有文字标签，不自绘、不补新图标）。
    private let birthdayField: UITextField = {
        let fieldValue = UITextField()
        fieldValue.translatesAutoresizingMaskIntoConstraints = false
        // U7：字号跟随系统（默认档 = 16 不变），高度见下方最小高度约束。
        fieldValue.font = BearyDynamicType.fieldFont()
        fieldValue.adjustsFontForContentSizeCategory = true
        fieldValue.textColor = BearyColors.ink
        fieldValue.attributedPlaceholder = NSAttributedString(string: NSLocalizedString("idcard.birthday_placeholder", comment: ""), attributes: [
            .foregroundColor: BearyColors.gray,
            .font: BearyDynamicType.fieldFont(),
        ])
        fieldValue.borderStyle = .none
        fieldValue.autocorrectionType = .no
        return fieldValue
    }()

    private let birthdayPicker: UIDatePicker = {
        let picker = UIDatePicker()
        picker.datePickerMode = .date
        if #available(iOS 13.4, *) {
            picker.preferredDatePickerStyle = .wheels
        }
        // 生日年份钳制：服务端只收 1900–今年（见 clampedBirthdayDate）。
        picker.minimumDate = BearyEditProfileViewController.birthdayMinimumDate
        picker.maximumDate = BearyEditProfileViewController.birthdayMaximumDate
        return picker
    }()

    /// 城市行（P1：编辑资料页补城市行）：与生日行同款 58 标签 + 16 字
    /// 输入外观；按钮只读，点按弹内嵌三级级联选择器（引导表单同款
    /// 国家→地区→市，面包屑可回退，选到市即收起并填值）。
    /// 城市行不配图标（表单行统一只有文字标签，不自绘、不补新图标）。
    private lazy var cityButton: UIButton = {
        let buttonValue = UIButton(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.contentHorizontalAlignment = .left
        buttonValue.contentEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: BearySpace.xl)
        buttonValue.titleLabel?.font = BearyDynamicType.fieldFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        // 三级全名长时缩字不截尾（引导表单同款「中国 · 内蒙古自治区 · 锡林郭勒盟」）。
        buttonValue.titleLabel?.adjustsFontSizeToFitWidth = true
        buttonValue.titleLabel?.minimumScaleFactor = 0.7
        buttonValue.addTarget(self, action: #selector(cityButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        buttonValue.accessibilityLabel = NSLocalizedString("editprofile.city", comment: "")
        return buttonValue
    }()

    private let cityChevron: UIImageView = {
        let imageViewValue = UIImageView(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 16))
        imageViewValue.translatesAutoresizingMaskIntoConstraints = false
        imageViewValue.tintColor = BearyColors.gray
        imageViewValue.contentMode = .scaleAspectFit
        // chevron 不接手势：整行点按都落到按钮上。
        imageViewValue.isUserInteractionEnabled = false
        return imageViewValue
    }()

    /// 城市级联选择器（引导表单 pickerContainer 同款，内嵌在本页，不新开文件）：
    /// 全屏覆盖层，平时隐藏；标题＋面包屑＋列表（最高 46vh，可滚动）。
    /// 样式走本页现有 token（BearyColors / BearyDynamicType），不用 BearyOnboardingPalette。
    /// 城市选择器抓手高（半高圆角，height/2；抓手 40×5）。
    private static let cityPickerGrabberHeight: CGFloat = 5

    private var cityPickerLevel = 0 // 0 国家 / 1 地区 / 2 城市
    private var cityPickerShowing = false
    private let cityPickerContainer = UIView()
    private let cityPickerTitleLabel = UILabel()
    private let cityPickerCrumbLabel = UILabel()
    private let cityPickerTableView = UITableView(frame: .zero, style: .plain)
    private var cityPickerTableHeightConstraint: NSLayoutConstraint?

    /// F15：网页 ed-subnote 口径——12 灰、仅「修改后 7 天内不能更改」一行；
    /// 旧三规则合并长提示取消（格式规则改由占位文案 + 保存校验承担）。
    private let hintLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.captionFont()
        labelValue.textColor = BearyColors.gray
        labelValue.numberOfLines = 0
        labelValue.lineBreakMode = .byCharWrapping
        labelValue.text = "修改后 7 天内不能更改"
        return labelValue
    }()

    /// 改昵称内联提示（数据同步审阅 #10）：名字行下方的内联提示，与
    /// handle 行下方的 hintWrap 同款位置（标签 58＋间隙 14 对齐输入框）；
    /// 预检命中／上次保存失败复现时显示，其余时间整行隐藏（stack 会收起）。
    private let nameHintLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.captionFont()
        labelValue.textColor = BearyColors.destructiveText
        labelValue.numberOfLines = 0
        labelValue.lineBreakMode = .byCharWrapping
        return labelValue
    }()
    private var nameHintWrap: UIView?
    /// 签名行下方的内联提示：只用于上次保存失败复现（signature_too_long），
    /// 与名字行同款；签名无输入时预检。
    private let signatureHintLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.captionFont()
        labelValue.textColor = BearyColors.destructiveText
        labelValue.numberOfLines = 0
        labelValue.lineBreakMode = .byCharWrapping
        return labelValue
    }()
    private var signatureHintWrap: UIView?

    // MARK: - F12 行（主页链接；id 由 /me 补）
    // C4：邮箱行与账户与安全行已删除，onOpenAccount 回调、emailLabel、
    // accountRowButton、openAccountPage 一并移除（全仓 grep 确认无调用方）。

    /// /me 补到的用户 id（主页链接优先 @handle、无 handle 才回退 /beary/u/<id>）。
    private var fetchedUserId: Int?
    /// /me 补到的 Plus 态（景深背景门控用；未到按非 Plus 计）。
    private var fetchedPlus = false
    /// 5-4：/me 加载失败标记（与“未登录”区分：失败=success(nil) 之外的 failure）。
    private var meFetchFailed = false

    private let linkLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.secondaryFont()
        labelValue.textColor = BearyColors.gray
        labelValue.numberOfLines = 1
        labelValue.lineBreakMode = .byTruncatingTail
        labelValue.text = "主页链接 teddyhn.com/beary/@用户名"
        return labelValue
    }()

    private lazy var copyLinkButton: UIButton = {
        let buttonValue = UIButton(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle("复制", for: .normal)
        buttonValue.setTitleColor(BearyColors.ink, for: .normal)
        // 按钮普查：复制钮走 smallActionFont（15 bold scaled，规范 §11）。
        buttonValue.titleLabel?.font = BearyDynamicType.smallActionFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.contentEdgeInsets = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        buttonValue.layer.applyLineBorder()
        buttonValue.layer.cornerRadius = BearyCorners.single
        buttonValue.addTarget(self, action: #selector(copyLinkButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 景深背景门控初值：走统一门 BearyPlusGate（现在全开）。
        // 此前初值 false，且正常入口（带 userId）从不走 refreshLinkRowFromMe
        // 的 /me 补写，Plus 用户进页即被判非 Plus，封面行全锁“Plus 专属”。
        fetchedPlus = BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
        view.backgroundColor = BearyColors.bg
        buildLayout()
        // U3：输入框 Return 收起/切换 + 滑动收键盘 + 键盘顶起时调 inset
        //（私信页口径：三通知全齐，帧转视图坐标后算实际遮挡，浮动键盘不按全高垫）。
        nameField.delegate = self
        signatureField.delegate = self
        handleField.delegate = self
        birthdayField.delegate = self
        nameField.returnKeyType = .next
        signatureField.returnKeyType = .next
        handleField.returnKeyType = .done
        // 改昵称防抖预检（数据同步审阅 #10）：与签名行的 editingChanged 同款接线。
        nameField.addTarget(self, action: #selector(nameFieldChanged), for: .editingChanged)
        signatureField.addTarget(self, action: #selector(signatureFieldChanged), for: .editingChanged)
        scrollView.keyboardDismissMode = .onDrag
        NotificationCenter.default.addObserver(self, selector: #selector(editKeyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(editKeyboardWillChangeFrame(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(editKeyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        nameField.text = initialDisplayName
        handleField.text = initialHandle
        if let avatarPath = initialAvatarUrl, !avatarPath.isEmpty {
            if avatarPath.hasPrefix("data:"),
               let commaIndex = avatarPath.firstIndex(of: ","),
               let avatarData = Data(base64Encoded: String(avatarPath[avatarPath.index(after: commaIndex)...])),
               let avatarImage = UIImage(data: avatarData) {
                // /me 下发的 avatar 本就是 data:image;base64（账户 Worker 直接存 dataURL），
                // BearyImageURLs.avatarURL 遇 data: 会返回 nil，故这里直接解码显示。
                avatarImageView.image = avatarImage
            } else if let avatarURLValue = BearyImageURLs.avatarURL(avatarPath) {
                avatarImageView.bearySetImage(url: avatarURLValue, placeholder: nil)
            }
        }
        // 横幅按当前生效封面贴：主题非 .none 贴主题活展示，否则显自定义上传图
        //（个人页 applyFestivalTheme 同款口径）。
        applyCoverBanner()
        // F14：网页编辑页本就没有移除封面入口，移除钮整组删除（保存逻辑的
        // cover=null 路径保留作将来入口复用，但本页不再提供移除操作）。
        updateDynamicLayerColors()
        // A7：入口同时带已确认的账号 ID 与本人主页已有的签名——首屏直接带初值，
        // 签名和链接一起显示，不等 /me；签名缺失时按已知 ID 立即补查；
        // 两者皆无才走旧口径（/me 取 id 再串行拉签名；C4：邮箱行已删，
        // /me 不再为本页补邮箱，邮箱只在设置页 ID 卡呈现）。
        if let signature = initialSignature {
            signatureField.text = signature
            signatureLoaded = true
        }
        // 生日初值：入口带服务端值优先；没有时读本地卡数据兜底（未同步的迁移值）；
        // 两者皆无时初值未知（birthdayLoaded=false），空着不发，防误删。
        // 选择器与工具栏是 ID 卡表单同款（wheels + 完成／清除）。
        birthdayPicker.addTarget(self, action: #selector(birthdayPickerChanged(_:)), for: .valueChanged)
        birthdayField.inputView = birthdayPicker
        let birthdayToolbar = UIToolbar()
        birthdayToolbar.sizeToFit()
        let birthdayClearItem = UIBarButtonItem(title: NSLocalizedString("common.clear", comment: ""), style: .plain, target: self, action: #selector(birthdayPickerClear))
        let birthdayFlexibleItem = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        let birthdayDoneItem = UIBarButtonItem(title: NSLocalizedString("common.done", comment: ""), style: .done, target: self, action: #selector(birthdayPickerDone))
        birthdayToolbar.items = [birthdayClearItem, birthdayFlexibleItem, birthdayDoneItem]
        birthdayField.inputAccessoryView = birthdayToolbar
        if let month = initialBirthdayMonth, let day = initialBirthdayDay {
            birthdayYear = initialBirthdayYear
            birthdayMonth = month
            birthdayDay = day
            birthdayLoaded = true
        }
        birthdayField.text = birthdayFieldText(year: birthdayYear, month: birthdayMonth, day: birthdayDay)
        syncBirthdayPickerDate()
        // 城市初值：入口带服务端值优先；没有时初值未知（cityLoaded=false），
        // 空着不发，防误删。选择器是引导表单同款三级级联（国家→地区→市），
        // 见 buildCityPicker。
        if let country = initialCountry, let region = initialRegion, let city = initialCity {
            cityCountry = country
            cityRegion = region
            cityCity = city
            cityLoaded = true
        }
        refreshCityButton()
        buildCityPicker()
        if fetchedUserId != nil {
            // 已确认的 ID：链接行首屏即定稿（@handle 优先、否则 /u/id），
            // 签名缺失时立即按已知 ID 补查。
            updateLinkRow()
            if initialSignature == nil {
                fetchInitialSignature()
            }
        } else {
            // 13：本地已有当前账号 ID 时先用它拉签名初值，不等 /me；
            // /me 回来再并行校正链接行（fetchInitialSignature 只取一次）。
            fetchInitialSignature()
            refreshLinkRowFromMe()
        }
        // 在途改资料恢复（数据同步审阅 #7）：上次保存未落定即被杀时，
        // 基线未变就把未同步的文字填回并提示；基线已变则丢弃记录。
        restorePendingProfileEditIfNeeded()
        // 上次保存失败复现（数据同步审阅 #10）：值仍对得上即在字段旁
        // 内联复现原因；值已变则丢弃记录。
        restoreLastSaveFailureHint()
    }

    /// 在途改资料恢复（数据同步审阅 #7）：有未落定保存记录、且当前已确认
    /// 的基线（名字／用户名／签名）仍等于记录时的基线时，把记录里的文字
    /// 填回输入框并提示；基线对不上（别处已改过）则丢弃记录，不覆盖新值。
    /// 签名基线进页时尚未拉到（initialSignature 为 nil）时不比对签名基线，
    /// 只按名字／用户名基线恢复；恢复后 signatureEdited 置真，防稍后的
    /// 签名初值拉取把填回的内容盖掉。恢复后记录保留——保存成功才清，
    /// 不保存离开、再进页仍会恢复。提示 toast 下一 runloop 再贴（进页
    /// 时 view 刚建，晚一拍贴才看得见）。
    private func restorePendingProfileEditIfNeeded() {
        guard let accountId = fetchedUserId ?? SessionManager.shared.currentUser?.id,
              let record = BearyPendingProfileEdit.load(accountId: accountId) else { return }
        guard (committedDisplayName ?? "") == record.baseDisplayName,
              effectiveHandle == record.baseHandle,
              initialSignature == nil || (initialSignature ?? "") == record.baseSignature else {
            BearyPendingProfileEdit.clear(accountId: accountId)
            return
        }
        if record.nameChanged {
            nameField.text = record.displayName
        }
        if record.handleChanged {
            handleField.text = record.handle
        }
        if record.signatureChanged {
            signatureField.text = record.signature
            signatureEdited = true
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            BearyToast.show(in: self.view, message: NSLocalizedString("editprofile.toast.unsynced_restored", comment: ""))
        }
    }

    /// F12：/me 刷新链接行（首启与复制重试共用）：成功记 id、失败记
    /// meFetchFailed；thenCopy 时拿到 handle/id 即补复制，否则按
    /// “未登录”或“加载失败”分别提示，不静默。
    private func refreshLinkRowFromMe(thenCopy: Bool = false) {
        // 取态收口：走 SessionManager.refreshPlusStatus（在途合并，/me 回包
        // 同时写回 currentUser；此前直调 BearyAPI.fetchMe 不写 currentUser，
        // fetchedPlus 与共享态是两份值）。未取到时按旧口径记 meFetchFailed。
        SessionManager.shared.refreshPlusStatus { [weak self] isPlus, user in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                guard let isPlus = isPlus else {
                    strongSelf.meFetchFailed = true
                    if thenCopy {
                        strongSelf.presentSimpleAlert(message: NSLocalizedString("common.load_failed", comment: ""))
                    }
                    return
                }
                strongSelf.meFetchFailed = false
                strongSelf.fetchedUserId = user?.id
                strongSelf.fetchedPlus = isPlus
                strongSelf.updateLinkRow()
                strongSelf.fetchInitialSignature()
                strongSelf.fillBirthdayInitialFromMe(user)
                strongSelf.fillCityInitialFromMe(user)
                if thenCopy {
                    if !strongSelf.effectiveHandle.isEmpty || strongSelf.fetchedUserId != nil {
                        strongSelf.copyLinkButtonTapped()
                    } else {
                        strongSelf.presentSimpleAlert(message: NSLocalizedString("common.login_first", comment: ""))
                    }
                }
            }
        }
    }

    /// F12：主页链接文案（@handle 优先口径：有 handle 用 @handle，无 handle
    /// 才回退 /u/id，再无回退 @用户名；与个人主页分享、设置页隐私文案一致）。
    /// 116 数据填入动效：链接行文案随 /me 到达或改名成功变化时只淡入
    /// 该 label 本身（alpha 0→1、0.26s，不动 transform／布局、不重建
    /// 节点、不缩放弹一下）；同值不赋值不重播；减动效或未进窗口时
    /// 直设终值。签名输入框内容为可编辑文档，不做淡入（与编辑器
    /// 表单回填同口径）。
    private func setLinkLabelTextFaded(_ text: String) {
        BearyLabelFade.setText(text, on: linkLabel, duration: BearyMotion.localStateDuration)
    }

    private func updateLinkRow() {
        if !effectiveHandle.isEmpty {
            setLinkLabelTextFaded("主页链接 teddyhn.com/beary/@\(effectiveHandle)")
        } else if let id = fetchedUserId {
            setLinkLabelTextFaded("主页链接 teddyhn.com/beary/u/\(id)")
        } else {
            setLinkLabelTextFaded("主页链接 teddyhn.com/beary/@用户名")
        }
    }

    /// 批 D 签名初值：/me 不下发 signature，故用账号 id 调既有公开资料
    /// 读口（beary Worker profilePayload 已下发 signature，未设为 null）自取；
    /// 只取一次；回包前用户已动手输入时不覆盖已打内容（以 signatureEdited 为准）。
    /// 拉取失败不锁死：占位保留，用户现打的非空内容仍可按改动发。
    /// 13：id 优先取本地会话（SessionManager.shared.currentUser），不等 /me；
    /// 本地无 id 时仍等 /me 补齐（refreshLinkRowFromMe 成功后会再调一次本函数）。
    private func fetchInitialSignature() {
        guard !signatureFetchStarted else { return }
        guard let id = fetchedUserId ?? SessionManager.shared.currentUser?.id else { return }
        signatureFetchStarted = true
        BearyAPI.shared.fetchUserProfile(userIdValue: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                switch result {
                case .success(let profile):
                    strongSelf.initialSignature = profile.signature
                    strongSelf.signatureLoaded = true
                    if !strongSelf.signatureEdited {
                        strongSelf.signatureField.text = profile.signature
                    }
                    // 上次保存失败复现（数据同步审阅 #10）：签名初值刚拉到，
                    // 此时才能核对签名失败记录的值是否对得上。
                    strongSelf.restoreLastSaveFailureHint()
                case .failure:
                    break
                }
            }
        }
    }

    @objc private func signatureFieldChanged() {
        signatureEdited = true
    }

    /// 本页的账号 id（入口已确认的优先，否则本地会话）。
    private var currentAccountId: Int? {
        return fetchedUserId ?? SessionManager.shared.currentUser?.id
    }

    /// 改昵称防抖预检（数据同步审阅 #10）：输入停 0.6s 后调 search
    /// 精确匹配他人的显示名；仅提示、永不拦保存。值回到记录值时复现
    /// 上次失败提示，不再预检。
    @objc private func nameFieldChanged() {
        namePrecheckWorkItem?.cancel()
        namePrecheckTask?.cancel()
        let name = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let accountId = currentAccountId,
           let record = BearyEditFailureStore.load(accountId: accountId),
           record.field == "name", record.value == name {
            showNameHint(message: profileErrorMessage(err: .server(record.code, nil)))
            return
        }
        hideNameHint()
        guard !name.isEmpty, name != (committedDisplayName ?? ""), name.utf16.count <= 30,
              let myId = currentAccountId, !isSaving else { return }
        let workItem = DispatchWorkItem { [weak self] in self?.runNamePrecheck(name: name, myId: myId) }
        namePrecheckWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: workItem)
    }

    /// 昵称预检：search 精确匹配他人的显示名；无服务端 check-name 接口，
    /// 有匹配是可靠的“已被使用”，无匹配只是提示性结论，保存时 PUT 仍是权威。
    private func runNamePrecheck(name: String, myId: Int) {
        guard !isSaving else { return }
        namePrecheckTask?.cancel()
        namePrecheckTask = BearyAPI.shared.search(q: name) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 代次守卫：回包时输入已变即丢弃，不把旧结论贴到新值上。
                guard (self.nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == name else { return }
                switch result {
                case .success(let data):
                    let taken = (data.users ?? []).contains { $0.displayName == name && $0.id != nil && $0.id != myId }
                    if taken {
                        self.showNameHint(message: NSLocalizedString("editprofile.name_taken_hint", comment: ""))
                    } else {
                        self.hideNameHint()
                    }
                case .failure:
                    // 预检失败不提示：保存时服务端仍是权威，不拿失败吓用户。
                    break
                }
            }
        }
    }

    private func showNameHint(message: String) {
        nameHintLabel.text = message
        nameHintWrap?.isHidden = false
    }

    private func hideNameHint() {
        nameHintWrap?.isHidden = true
    }

    private func showSignatureHint(message: String) {
        signatureHintLabel.text = message
        signatureHintWrap?.isHidden = false
    }

    /// 上次保存失败复现（数据同步审阅 #10）：记录里的值仍等于当前字段值
    /// 时，在字段旁内联复现原因；值已变（别处改过／已重填）则丢弃记录。
    /// 签名初值尚未拉到时不判：等 fetchInitialSignature 回来再复核，
    /// 不提前清记录。
    private func restoreLastSaveFailureHint() {
        guard let accountId = currentAccountId,
              let record = BearyEditFailureStore.load(accountId: accountId) else { return }
        switch record.field {
        case "name":
            guard (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == record.value else {
                BearyEditFailureStore.clear(accountId: accountId)
                return
            }
            showNameHint(message: profileErrorMessage(err: .server(record.code, nil)))
        case "signature":
            guard initialSignature != nil else { return }
            guard (signatureField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == record.value else {
                BearyEditFailureStore.clear(accountId: accountId)
                return
            }
            showSignatureHint(message: profileErrorMessage(err: .server(record.code, nil)))
        default:
            BearyEditFailureStore.clear(accountId: accountId)
        }
    }

    /// 失败态持久化（数据同步审阅 #10）：只记有内联展示位的字段
    /// （名字／签名）的服务端码失败；用户名／头像失败无展示位，仍只走
    /// toast（现有行为），不记——不拿无位失败顶掉有位记录。
    private func persistProfileSaveFailure(err: APIError, snapshot: SaveSnapshot) {
        guard case .server(let code, _) = err,
              let accountId = currentAccountId else { return }
        switch code {
        case "name_taken", "name_too_long", "name_no_text":
            BearyEditFailureStore.record(field: "name", code: code, value: snapshot.displayName, accountId: accountId)
        case "signature_too_long":
            BearyEditFailureStore.record(field: "signature", code: code, value: snapshot.signatureValue, accountId: accountId)
        default:
            break
        }
    }

    /// 生日改动判定（年月日成对比较）：已拉到初值时与初值比；未拉到初值时
    /// 只有选了日期才算改动——空输入不发，避免把未知的旧生日误删成空
    ///（签名 signatureHasChange 同款口径）。
    private var birthdayHasChange: Bool {
        if birthdayLoaded {
            return birthdayYear != initialBirthdayYear || birthdayMonth != initialBirthdayMonth || birthdayDay != initialBirthdayDay
        }
        return birthdayMonth != nil && birthdayDay != nil
    }

    /// 生日行显示文案（2026-11-20 17:38 Li 纠正：具体出生日期只在本页显示）：
    /// 有年份显完整年月日，否则只显月日。
    private func birthdayFieldText(year: Int?, month: Int?, day: Int?) -> String? {
        guard let month = month, let day = day else { return nil }
        if let year = year { return String(format: NSLocalizedString("editprofile.birthday_full_format", comment: ""), year, month, day) }
        return String(format: NSLocalizedString("timeline.date.month_day", comment: ""), month, day)
    }

    // 生日年份钳制：服务端只收 1900–今年，超出 PUT 回 400 bad_birthday。
    // 上界取当年 12 月 31 日（不是今天）：当年内任何月日都合法，12 月生日在 11 月也须可选。
    private static let birthdayMinimumDate: Date = {
        Calendar.current.date(from: DateComponents(year: 1900, month: 1, day: 1)) ?? Date(timeIntervalSince1970: 0)
    }()

    private static var birthdayMaximumDate: Date {
        let year = Calendar.current.component(.year, from: Date())
        return Calendar.current.date(from: DateComponents(year: year, month: 12, day: 31)) ?? Date()
    }

    /// 把日期钳制到 1900-01-01–当年 12 月 31 日（最近合法值）。
    private func clampedBirthdayDate(_ date: Date) -> Date {
        min(max(date, Self.birthdayMinimumDate), Self.birthdayMaximumDate)
    }

    /// 生日选择器指到当前值（已有生日时指到该日，没选过时保持今天）；
    /// ID 卡表单 textFieldDidBeginEditing 同款。
    private func syncBirthdayPickerDate() {
        var components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        if let year = birthdayYear { components.year = year }
        if let month = birthdayMonth, let day = birthdayDay {
            components.month = month
            components.day = day
        }
        if let date = Calendar.current.date(from: components) {
            let clamped = clampedBirthdayDate(date)
            birthdayPicker.date = clamped
            if clamped != date {
                // 超出范围的旧值落到最近合法值（不清空、不报错），字段文案同步跟上。
                let clampedComponents = Calendar.current.dateComponents([.year, .month, .day], from: clamped)
                birthdayYear = clampedComponents.year
                birthdayMonth = clampedComponents.month
                birthdayDay = clampedComponents.day
                birthdayField.text = birthdayFieldText(year: birthdayYear, month: birthdayMonth, day: birthdayDay)
            }
        }
    }

    /// 生日初值补填（签名初值同款口径）：入口没带、本地也没有时，用 /me 回来的
    /// 服务端值补初值；用户已动手改过时不覆盖。
    private func fillBirthdayInitialFromMe(_ user: MeUser?) {
        guard !birthdayLoaded, !birthdayEdited else { return }
        guard let month = user?.birthdayMonth, let day = user?.birthdayDay else { return }
        initialBirthdayYear = user?.birthdayYear
        initialBirthdayMonth = month
        initialBirthdayDay = day
        birthdayYear = user?.birthdayYear
        birthdayMonth = month
        birthdayDay = day
        birthdayLoaded = true
        birthdayField.text = birthdayFieldText(year: birthdayYear, month: month, day: day)
        syncBirthdayPickerDate()
    }

    /// 城市改动判定（三级成组比较）：已拉到初值时与初值比；未拉到初值时
    /// 只有选满三级才算改动——空输入不发，避免把未知的旧城市误删成空
    ///（生日 birthdayHasChange 同款口径）。
    private var cityHasChange: Bool {
        if cityLoaded {
            return cityCountry != initialCountry || cityRegion != initialRegion || cityCity != initialCity
        }
        return cityCountry != nil && cityRegion != nil && cityCity != nil
    }

    /// 城市行显示文案：三级全选时「国家 · 地区 · 城市」，否则「请选择」
    ///（BearyIDCardData.cityFieldText 同款）。
    private func refreshCityButton() {
        if let country = cityCountry, let region = cityRegion, let city = cityCity {
            cityButton.setTitle([country, region, city].joined(separator: " · "), for: .normal)
            cityButton.setTitleColor(BearyColors.ink, for: .normal)
        } else {
            cityButton.setTitle(NSLocalizedString("editprofile.city_select_placeholder", comment: ""), for: .normal)
            cityButton.setTitleColor(BearyColors.gray, for: .normal)
        }
    }

    /// 城市初值补填（生日初值同款口径）：入口没带、本地也没有时，用 /me 回来的
    /// 服务端值补初值；用户已动手改过时不覆盖。
    private func fillCityInitialFromMe(_ user: MeUser?) {
        guard !cityLoaded, !cityEdited else { return }
        guard let country = user?.country, let region = user?.region, let city = user?.city else { return }
        initialCountry = country
        initialRegion = region
        initialCity = city
        cityCountry = country
        cityRegion = region
        cityCity = city
        cityLoaded = true
        refreshCityButton()
    }

    @objc private func birthdayPickerChanged(_ sender: UIDatePicker) {
        let clamped = clampedBirthdayDate(sender.date)
        if clamped != sender.date { sender.date = clamped }
        let components = Calendar.current.dateComponents([.year, .month, .day], from: clamped)
        birthdayYear = components.year
        birthdayMonth = components.month
        birthdayDay = components.day
        birthdayEdited = true
        birthdayField.text = birthdayFieldText(year: birthdayYear, month: birthdayMonth, day: birthdayDay)
    }

    @objc private func birthdayPickerDone() {
        birthdayField.resignFirstResponder()
    }

    @objc private func birthdayPickerClear() {
        birthdayYear = nil
        birthdayMonth = nil
        birthdayDay = nil
        birthdayEdited = true
        birthdayField.text = ""
        birthdayField.resignFirstResponder()
    }

    // MARK: - 城市级联选择器（引导表单同款，内嵌在本页）

    private func buildCityPicker() {
        cityPickerContainer.translatesAutoresizingMaskIntoConstraints = false
        cityPickerContainer.backgroundColor = BearyColors.bg
        cityPickerContainer.isHidden = true
        view.addSubview(cityPickerContainer)
        NSLayoutConstraint.activate([
            cityPickerContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            cityPickerContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cityPickerContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            cityPickerContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        // 抓手。
        let grabber = UIView()
        grabber.translatesAutoresizingMaskIntoConstraints = false
        grabber.backgroundColor = BearyColors.line
        grabber.layer.cornerRadius = Self.cityPickerGrabberHeight / 2
        cityPickerContainer.addSubview(grabber)
        NSLayoutConstraint.activate([
            grabber.widthAnchor.constraint(equalToConstant: 40),
            grabber.heightAnchor.constraint(equalToConstant: Self.cityPickerGrabberHeight),
            grabber.centerXAnchor.constraint(equalTo: cityPickerContainer.centerXAnchor),
            grabber.topAnchor.constraint(equalTo: cityPickerContainer.topAnchor, constant: 10),
        ])
        // 返回。
        let backButton = UIButton(type: .system)
        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        backButton.tintColor = BearyColors.ink
        backButton.addTarget(self, action: #selector(cityPickerBackTapped), for: .touchUpInside)
        backButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        cityPickerContainer.addSubview(backButton)
        NSLayoutConstraint.activate([
            backButton.leadingAnchor.constraint(equalTo: cityPickerContainer.leadingAnchor, constant: 8),
            backButton.topAnchor.constraint(equalTo: cityPickerContainer.topAnchor, constant: 22),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            backButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        // 标题＋面包屑。
        cityPickerTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        cityPickerTitleLabel.font = BearyDynamicType.pageTitleFont()
        cityPickerTitleLabel.textColor = BearyColors.ink
        cityPickerTitleLabel.textAlignment = .center
        cityPickerContainer.addSubview(cityPickerTitleLabel)
        cityPickerCrumbLabel.translatesAutoresizingMaskIntoConstraints = false
        cityPickerCrumbLabel.font = BearyDynamicType.secondaryFont()
        cityPickerCrumbLabel.textColor = BearyColors.gray
        cityPickerCrumbLabel.textAlignment = .center
        cityPickerContainer.addSubview(cityPickerCrumbLabel)
        NSLayoutConstraint.activate([
            cityPickerTitleLabel.topAnchor.constraint(equalTo: cityPickerContainer.topAnchor, constant: 28),
            cityPickerTitleLabel.centerXAnchor.constraint(equalTo: cityPickerContainer.centerXAnchor),
            cityPickerCrumbLabel.topAnchor.constraint(equalTo: cityPickerTitleLabel.bottomAnchor, constant: 4),
            cityPickerCrumbLabel.centerXAnchor.constraint(equalTo: cityPickerContainer.centerXAnchor),
            cityPickerCrumbLabel.leadingAnchor.constraint(greaterThanOrEqualTo: cityPickerContainer.leadingAnchor, constant: 60),
            cityPickerCrumbLabel.trailingAnchor.constraint(equalTo: cityPickerContainer.trailingAnchor, constant: -60),
        ])
        // 列表（最高 46vh，可滚动）。
        cityPickerTableView.translatesAutoresizingMaskIntoConstraints = false
        cityPickerTableView.dataSource = self
        cityPickerTableView.delegate = self
        cityPickerTableView.rowHeight = 50
        cityPickerTableView.separatorColor = BearyColors.line
        cityPickerTableView.separatorInset = .zero
        cityPickerTableView.showsVerticalScrollIndicator = false
        cityPickerTableView.backgroundColor = BearyColors.bg
        cityPickerTableView.register(UITableViewCell.self, forCellReuseIdentifier: "BearyEditProfileCityPickerCell")
        cityPickerContainer.addSubview(cityPickerTableView)
        let tableHeight = NSLayoutConstraint(item: cityPickerTableView, attribute: .height, relatedBy: .equal, toItem: nil, attribute: .notAnAttribute, multiplier: 1, constant: 200)
        cityPickerTableHeightConstraint = tableHeight
        NSLayoutConstraint.activate([
            cityPickerTableView.topAnchor.constraint(equalTo: cityPickerCrumbLabel.bottomAnchor, constant: 16),
            cityPickerTableView.leadingAnchor.constraint(equalTo: cityPickerContainer.leadingAnchor, constant: 24),
            cityPickerTableView.trailingAnchor.constraint(equalTo: cityPickerContainer.trailingAnchor, constant: -24),
            cityPickerTableView.bottomAnchor.constraint(lessThanOrEqualTo: cityPickerContainer.bottomAnchor, constant: -20),
            tableHeight,
        ])
    }

    @objc private func cityButtonTapped() {
        // 冻结期纵深防御：按钮已禁用，万一经其他路径触发仍直接拦住。
        guard !isSaving else { return }
        view.endEditing(true)
        cityPickerLevel = 0
        showCityPicker(true)
    }

    @objc private func cityPickerBackTapped() {
        if cityPickerLevel == 0 {
            showCityPicker(false)
        } else {
            cityPickerLevel -= 1
            refreshCityPicker()
        }
    }

    private func showCityPicker(_ show: Bool) {
        cityPickerShowing = show
        if show {
            refreshCityPicker()
            cityPickerContainer.isHidden = false
            cityPickerContainer.alpha = 0
            UIView.animate(withDuration: BearyMotion.animated(true) ? BearyMotion.micro : 0) {
                self.cityPickerContainer.alpha = 1
            }
        } else {
            UIView.animate(withDuration: BearyMotion.animated(true) ? BearyMotion.micro : 0, animations: {
                self.cityPickerContainer.alpha = 0
            }, completion: { _ in
                self.cityPickerContainer.isHidden = true
                self.cityPickerContainer.alpha = 1
            })
        }
    }

    private func cityPickerRows() -> [String] {
        switch cityPickerLevel {
        case 0:
            return BearyCityData.countries.map { $0.name }
        case 1:
            guard let countryName = cityCountry else { return [] }
            guard let country = BearyCityData.countries.first(where: { $0.name == countryName }) else { return [] }
            return country.regions.map { $0.name }
        default:
            guard let countryName = cityCountry, let regionName = cityRegion else { return [] }
            guard let country = BearyCityData.countries.first(where: { $0.name == countryName }) else { return [] }
            guard let region = country.regions.first(where: { $0.name == regionName }) else { return [] }
            return region.cities
        }
    }

    private func cityPickerCurrentSelection() -> String? {
        switch cityPickerLevel {
        case 0: return cityCountry
        case 1: return cityRegion
        default: return cityCity
        }
    }

    private func refreshCityPicker() {
        switch cityPickerLevel {
        case 0:
            cityPickerTitleLabel.text = NSLocalizedString("editprofile.city_choose_country", comment: "")
            cityPickerCrumbLabel.text = ""
        case 1:
            cityPickerTitleLabel.text = NSLocalizedString("editprofile.city_choose_region", comment: "")
            cityPickerCrumbLabel.text = cityCountry ?? ""
        default:
            cityPickerTitleLabel.text = NSLocalizedString("editprofile.city_choose_city", comment: "")
            if let country = cityCountry, let region = cityRegion {
                cityPickerCrumbLabel.text = [country, region].joined(separator: " · ")
            } else {
                cityPickerCrumbLabel.text = ""
            }
        }
        let rows = cityPickerRows()
        let maxListHeight = UIScreen.main.bounds.height * 0.46
        let listHeight = min(CGFloat(rows.count) * 50, maxListHeight)
        cityPickerTableHeightConstraint?.constant = max(listHeight, 50)
        cityPickerTableView.reloadData()
        cityPickerTableView.setContentOffset(.zero, animated: false)
    }

    /// 批 D 签名改动判定（trim 后比较）：已拉到初值时与初值比；未拉到初值时
    /// 只有非空输入才算改动——空输入不发，避免把未知的旧签名误删成空。
    private var signatureHasChange: Bool {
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

    private func updateDynamicLayerColors() {
        copyLinkButton.layer.bearyDynamicBorderColor = BearyColors.line
        // 头像圈色与个人主页同款（bg；动态色，深浅切换时重赋）。
        avatarImageView.layer.bearyDynamicBorderColor = BearyColors.bg
        updateBannerDim()
    }

    /// F15：表单标签（网页 ed-rlabel 口径：宽 58、15/600）。
    private func makeFormLabel(_ text: String) -> UILabel {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.smallSemiboldFont()
        labelValue.textColor = BearyColors.ink
        labelValue.text = text
        NSLayoutConstraint.activate([
            labelValue.widthAnchor.constraint(equalToConstant: 58),
        ])
        return labelValue
    }

    /// F15：表单行包容器（网页 ed-row 口径：上下 15 内边距）。
    /// 字段内联提示行（数据同步审阅 #10）：与 handle 行下方的 hintWrap
    /// 同款位置与上下边距（文案左缘 72 = 标签 58＋间隙 14，与输入框左缘
    /// 对齐）；默认隐藏，stack 会收起。约束只用 constant，不走 stack
    /// spacing（lint 口径）。
    private func makeFieldHintWrap(label: UILabel) -> UIView {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 72),
            label.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            label.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -8),
        ])
        wrap.isHidden = true
        return wrap
    }

    private func makeFormRowWrap(_ inner: UIView) -> UIView {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        inner.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 15),
            inner.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            inner.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -15),
        ])
        return wrap
    }

    private func makeFormSeparator() -> UIView {
        let separator = UIView()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = BearyColors.line
        NSLayoutConstraint.activate([
            separator.heightAnchor.constraint(equalToConstant: 0.5),
        ])
        return separator
    }

    private func buildLayout() {
        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)
        let topRow = UIStackView(arrangedSubviews: [closeButton, titleLabel, saveButton])
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.axis = .horizontal
        topRow.alignment = .center
        // F14：头像包容器（80 头像 + 相机角标），封面下半压 28；头像点按钮
        // 改为 scrollView 级覆盖层（见本函数末尾），不放在 wrap 内。
        avatarWrap.translatesAutoresizingMaskIntoConstraints = false
        avatarWrap.addSubview(avatarImageView)
        avatarWrap.addSubview(avatarCamBadge)
        // F9：头像上传进度条——贴头像圆底边（上 1pt 压圆、下 2pt 伸进与表单
        // 间的 16pt 空隙，不撑高 wrap、不动静置布局）；插在相机角标之下，
        // 条的右端藏进角标后，不横穿角标。平时隐藏（isHidden），不占位。
        avatarWrap.insertSubview(avatarUploadProgressView, belowSubview: avatarCamBadge)
        NSLayoutConstraint.activate([
            avatarUploadProgressView.topAnchor.constraint(equalTo: avatarImageView.bottomAnchor, constant: -1),
            avatarUploadProgressView.leadingAnchor.constraint(equalTo: avatarImageView.leadingAnchor),
            avatarUploadProgressView.trailingAnchor.constraint(equalTo: avatarImageView.trailingAnchor),
            avatarUploadProgressView.heightAnchor.constraint(equalToConstant: 3),
        ])
        NSLayoutConstraint.activate([
            avatarImageView.topAnchor.constraint(equalTo: avatarWrap.topAnchor),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarWrap.leadingAnchor),
            avatarImageView.widthAnchor.constraint(equalToConstant: 80),
            avatarImageView.heightAnchor.constraint(equalToConstant: 80),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarWrap.bottomAnchor),
            avatarCamBadge.widthAnchor.constraint(equalToConstant: 27),
            avatarCamBadge.heightAnchor.constraint(equalToConstant: 27),
            avatarCamBadge.trailingAnchor.constraint(equalTo: avatarWrap.leadingAnchor, constant: 80 + 2),
            avatarCamBadge.bottomAnchor.constraint(equalTo: avatarWrap.bottomAnchor, constant: 2),
        ])
        // F15：表单（网页 ed-form 口径：顶边线 + 58 标签行 + 行分隔线）。
        let nameRow = UIStackView(arrangedSubviews: [makeFormLabel("昵称"), nameField])
        nameRow.translatesAutoresizingMaskIntoConstraints = false
        nameRow.axis = .horizontal
        nameRow.spacing = 14
        nameRow.alignment = .center
        let handleInner = UIStackView(arrangedSubviews: [handlePrefixLabel, handleField])
        handleInner.translatesAutoresizingMaskIntoConstraints = false
        handleInner.axis = .horizontal
        handleInner.spacing = 0
        handleInner.alignment = .center
        let handleRow = UIStackView(arrangedSubviews: [makeFormLabel("用户名"), handleInner])
        handleRow.translatesAutoresizingMaskIntoConstraints = false
        handleRow.axis = .horizontal
        handleRow.spacing = 14
        handleRow.alignment = .center
        // 批 D 签名行：位置在名字行下方（与个人页名字下方签名行对应）、
        // 用户名行上方；与名字/用户名行同款 58 标签 + 输入框结构。
        let signatureRow = UIStackView(arrangedSubviews: [makeFormLabel("签名"), signatureField])
        signatureRow.translatesAutoresizingMaskIntoConstraints = false
        signatureRow.axis = .horizontal
        signatureRow.spacing = 14
        signatureRow.alignment = .center
        // 生日行（2026-11-20 服务端同步）：位置在签名行下方、用户名行上方；
        // 与名字/用户名行同款 58 标签 + 输入框结构。
        let birthdayRow = UIStackView(arrangedSubviews: [makeFormLabel(NSLocalizedString("editprofile.birthday", comment: "")), birthdayField])
        birthdayRow.translatesAutoresizingMaskIntoConstraints = false
        birthdayRow.axis = .horizontal
        birthdayRow.spacing = Self.formRowSpacing
        birthdayRow.alignment = .center
        // 城市行（P1：编辑资料页补城市行）：位置在生日行下方、用户名行上方；
        // 与名字/用户名行同款 58 标签 + 按钮结构（按钮只读，点按弹三级级联选择器）。
        let cityRowContent = UIView()
        cityRowContent.translatesAutoresizingMaskIntoConstraints = false
        cityRowContent.addSubview(cityButton)
        cityRowContent.addSubview(cityChevron)
        NSLayoutConstraint.activate([
            cityButton.leadingAnchor.constraint(equalTo: cityRowContent.leadingAnchor),
            cityButton.trailingAnchor.constraint(equalTo: cityRowContent.trailingAnchor),
            cityButton.topAnchor.constraint(equalTo: cityRowContent.topAnchor),
            cityButton.bottomAnchor.constraint(equalTo: cityRowContent.bottomAnchor),
            cityChevron.trailingAnchor.constraint(equalTo: cityRowContent.trailingAnchor),
            cityChevron.centerYAnchor.constraint(equalTo: cityRowContent.centerYAnchor),
            cityChevron.widthAnchor.constraint(equalToConstant: 14),
            cityChevron.heightAnchor.constraint(equalToConstant: 14),
            cityButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
        ])
        let cityRow = UIStackView(arrangedSubviews: [makeFormLabel(NSLocalizedString("editprofile.city", comment: "")), cityRowContent])
        cityRow.translatesAutoresizingMaskIntoConstraints = false
        cityRow.axis = .horizontal
        cityRow.spacing = Self.formRowSpacing
        cityRow.alignment = .center
        // F15：提示行与标签同宽占位（网页 ed-subnote 左 90 = 页边 18 + 标签 58 + 间隙 14；
        // 本页内容列左 20，故占位取 58 + 间隙 14，与标签结构对齐）。
        let hintSpacer = UIView()
        hintSpacer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hintSpacer.widthAnchor.constraint(equalToConstant: 58),
        ])
        let hintRow = UIStackView(arrangedSubviews: [hintSpacer, hintLabel])
        hintRow.translatesAutoresizingMaskIntoConstraints = false
        hintRow.axis = .horizontal
        hintRow.spacing = 14
        hintRow.alignment = .center
        let hintWrap = UIView()
        hintWrap.translatesAutoresizingMaskIntoConstraints = false
        hintRow.translatesAutoresizingMaskIntoConstraints = false
        hintWrap.addSubview(hintRow)
        NSLayoutConstraint.activate([
            hintRow.topAnchor.constraint(equalTo: hintWrap.topAnchor, constant: 8),
            hintRow.leadingAnchor.constraint(equalTo: hintWrap.leadingAnchor),
            hintRow.trailingAnchor.constraint(equalTo: hintWrap.trailingAnchor),
            // 提示行下垫 8pt：文案不再贴着下方的分隔线（原 bottom 0 直贴分隔线）。
            hintRow.bottomAnchor.constraint(equalTo: hintWrap.bottomAnchor, constant: -8),
        ])
        // C4：只读邮箱行已删除（标签 + 灰值 + 「不在这里修改」整行移除；
        // 邮箱仍在设置页 ID 卡呈现，不在这里改）。
        // 改昵称／签名内联提示行（数据同步审阅 #10）：各贴在自己行下方，
        // 与 handle 行下方的 hintWrap 同款“行＋提示行＋分隔线”结构。
        let nameHintWrapValue = makeFieldHintWrap(label: nameHintLabel)
        nameHintWrap = nameHintWrapValue
        let signatureHintWrapValue = makeFieldHintWrap(label: signatureHintLabel)
        signatureHintWrap = signatureHintWrapValue
        let formStack = UIStackView()
        formStack.translatesAutoresizingMaskIntoConstraints = false
        formStack.axis = .vertical
        formStack.spacing = 0
        formStack.alignment = .fill
        formStack.addArrangedSubview(makeFormSeparator())
        formStack.addArrangedSubview(makeFormRowWrap(nameRow))
        formStack.addArrangedSubview(nameHintWrapValue)
        formStack.addArrangedSubview(makeFormSeparator())
        formStack.addArrangedSubview(makeFormRowWrap(signatureRow))
        formStack.addArrangedSubview(signatureHintWrapValue)
        formStack.addArrangedSubview(makeFormSeparator())
        formStack.addArrangedSubview(makeFormRowWrap(birthdayRow))
        formStack.addArrangedSubview(makeFormSeparator())
        formStack.addArrangedSubview(makeFormRowWrap(cityRow))
        formStack.addArrangedSubview(makeFormSeparator())
        formStack.addArrangedSubview(makeFormRowWrap(handleRow))
        formStack.addArrangedSubview(hintWrap)
        formStack.addArrangedSubview(makeFormSeparator())
        // F12：主页链接行（网页 ed-linkrow 口径：灰文案 + 复制钮）。
        let linkRow = UIStackView(arrangedSubviews: [linkLabel, copyLinkButton])
        linkRow.translatesAutoresizingMaskIntoConstraints = false
        linkRow.axis = .horizontal
        linkRow.spacing = 10
        linkRow.alignment = .center
        let linkWrap = UIView()
        linkWrap.translatesAutoresizingMaskIntoConstraints = false
        linkRow.translatesAutoresizingMaskIntoConstraints = false
        linkWrap.addSubview(linkRow)
        NSLayoutConstraint.activate([
            linkRow.topAnchor.constraint(equalTo: linkWrap.topAnchor, constant: 14),
            linkRow.leadingAnchor.constraint(equalTo: linkWrap.leadingAnchor),
            linkRow.trailingAnchor.constraint(equalTo: linkWrap.trailingAnchor),
            linkRow.bottomAnchor.constraint(equalTo: linkWrap.bottomAnchor),
            copyLinkButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        // C4：跳设置页的「账户与安全」行已删除（设置页入口现为个人主页齿轮
        // 直达，不再经编辑页中转；本页只保留 [封面与头像][昵称][用户名 @handle]
        // [主页链接复制]）。
        contentStack.addArrangedSubview(topRow)
        // 1-8：圈转贴在保存钮左侧钮外空隙（不挤占 44 宽标题）。
        // 保存处理转圈与下拉/加载同款 icon_refresh（#224 误用 icon_restore 已回退）。
        savingSpinner.image = BearyIconImages.image(named: "icon_refresh", pointSize: 32)
        saveButton.addSubview(savingSpinner)
        NSLayoutConstraint.activate([
            savingSpinner.widthAnchor.constraint(equalToConstant: 20),
            savingSpinner.heightAnchor.constraint(equalToConstant: 20),
            savingSpinner.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor),
            savingSpinner.centerXAnchor.constraint(equalTo: saveButton.leadingAnchor, constant: -12),
        ])
        contentStack.addArrangedSubview(avatarWrap)
        contentStack.addArrangedSubview(formStack)
        contentStack.addArrangedSubview(linkWrap)
        // 封面已移出内容列（scrollView 级通栏，见下方 coverImageView 约束，不再吃
        // 内容列左右 20 内边距）；头像半压封面改由顶行后 168 间距实现
        // （180 封面高 + 16 行距 − 28 半压，与个人主页 -28 同口径）。
        // F14：头像半压封面（网页 ed-ava-row margin-top:-28 口径），
        // 封面已在内容列外，故这里直接给定行后间距。
        contentStack.setCustomSpacing(168, after: topRow)
        // F12：表单→链接行距 0（链接包容器自带 14 上边距 = 网页 margin-top:14）；
        // C4：链接行已为末行，旧「链接行→账户行距 26」随账户行一并删除。
        contentStack.setCustomSpacing(0, after: formStack)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            // L2：底边改走安全区。
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 12),
            // L2：内容列最大宽 600 居中——窄屏时宽 = 屏宽 - 32（750 优先级），
            // 宽 ≥821 时被 600 上限压住并居中（P2-1 开关），宽 ≤820 时上限停用、列宽 = 屏宽 -32 撑满。
            contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -20),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            saveButton.widthAnchor.constraint(equalToConstant: 44),
            coverImageView.heightAnchor.constraint(equalToConstant: BearyProfileCover.height),
            // U7：三输入框高度改最小 28（默认档外观不变），大字号时随字长高、不裁字。
            nameField.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            signatureField.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            birthdayField.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
            handleField.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
        ])
        // 封面通栏 + 点按：封面挂 scrollView、左右贴 frameLayoutGuide（与个人主页
        // 封面同款通栏）；点封面弹选择框（图库／景深背景，见 presentCoverSourcePicker）。
        // 头像按钮后加（层级在封面之上），故头像区点按仍走换头像、不与封面冲突。
        coverImageView.isUserInteractionEnabled = true
        coverImageView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(presentCoverSourcePicker)))
        // F9：封面上传进度条——贴封面底边（coverImageView clipsToBounds，条全宽
        // 可见；封面点按钮是透明覆盖层，条在其下、不挡点按）。平时隐藏，不占位。
        coverImageView.addSubview(coverUploadProgressView)
        NSLayoutConstraint.activate([
            coverUploadProgressView.leadingAnchor.constraint(equalTo: coverImageView.leadingAnchor),
            coverUploadProgressView.trailingAnchor.constraint(equalTo: coverImageView.trailingAnchor),
            coverUploadProgressView.bottomAnchor.constraint(equalTo: coverImageView.bottomAnchor),
            coverUploadProgressView.heightAnchor.constraint(equalToConstant: 3),
        ])
        scrollView.addSubview(coverImageView)
        // 头像半压封面：封面后加会盖住头像的上半 28pt（内容列先加、封面后加，
        // 层级上封面在内容列之上），故内容列须提至封面之上，头像整圆才可见；
        // 点按按钮在其后加入、仍保持最上层，换头像点按不受影响。
        scrollView.bringSubviewToFront(contentStack)
        // 2026-10-29 第 14 项：封面点按钮贴整幅封面、层级在内容列之上、
        // 头像钮之下——间隙区点按走换封面，头像区仍走换头像；封面原手势保留作兜底
        // （按钮盖住整幅封面时手势实际不触发）。
        scrollView.addSubview(coverTapButton)
        scrollView.addSubview(avatarTapButton)
        NSLayoutConstraint.activate([
            coverImageView.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 16),
            coverImageView.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor),
            coverImageView.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor),
            coverTapButton.topAnchor.constraint(equalTo: coverImageView.topAnchor),
            coverTapButton.leadingAnchor.constraint(equalTo: coverImageView.leadingAnchor),
            coverTapButton.trailingAnchor.constraint(equalTo: coverImageView.trailingAnchor),
            coverTapButton.bottomAnchor.constraint(equalTo: coverImageView.bottomAnchor),
            avatarTapButton.topAnchor.constraint(equalTo: avatarImageView.topAnchor),
            avatarTapButton.leadingAnchor.constraint(equalTo: avatarImageView.leadingAnchor),
            avatarTapButton.trailingAnchor.constraint(equalTo: avatarImageView.trailingAnchor),
            avatarTapButton.bottomAnchor.constraint(equalTo: avatarImageView.bottomAnchor),
        ])
        // L2（续）：窄屏时内容列宽 = 屏宽 - 32（750 优先级；宽 ≥821 时被 600 上限压住）。
        let columnWidth = contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32)
        columnWidth.priority = UILayoutPriority(750)
        columnWidth.isActive = true
        // P2-1：600 上限改为可开关约束（初始激活，viewDidLayoutSubviews 按实际宽度纠正）。
        contentColumnWidthCap = contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        contentColumnWidthCap?.isActive = true
    }

    // MARK: - 动作

    /// U1：未保存改动 = 头像/封面动过，或名字/handle 文本与基线（或已提交 handle）不一致。
    /// 名字基线是 committedDisplayName（初始值，成功后更新为已提交值）。
    private var hasUnsavedChanges: Bool {
        if avatarChanged || coverChanged {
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
        if birthdayHasChange {
            return true
        }
        if cityHasChange {
            return true
        }
        return false
    }

    /// 统一退出判断（保存三件套第 1 项）：关闭钮与边缘右滑共用的唯一退出口。
    /// - interactive=true（边缘手势）：返回 true 时手势继续驱动 dismiss，
    ///   本函数不直接调 onCancel；返回 false 时已拦截（已弹提示 / 确认，
    ///   确认放弃后走 onCancel）。判断发生在手势 .began（见 BearyEdgeDismiss
    ///   的 shouldAllowInteractiveDismiss），不是滑完再补确认。
    /// - interactive=false（关闭钮）：可退出时直接调 onCancel。
    /// 保存进行中：拦截，不弹放弃确认——请求已发出，放弃改动已无意义；
    /// 关闭钮保存中仍可点（不静默禁用），点按即弹“正在保存”提示。
    /// 已有弹层时不再叠弹（返回 false 拦截本次退出）。
    @discardableResult
    func requestExit(interactive: Bool) -> Bool {
        // 城市选择器打开时：先收起选择器，不触发退出判断（关闭钮被选择器盖住，
        // 边缘右滑到这里时同样先收选择器）。
        if cityPickerShowing {
            showCityPicker(false)
            return false
        }
        if isSaving {
            if presentedViewController == nil {
                presentSimpleAlert(message: NSLocalizedString("editprofile.saving_in_progress", comment: ""))
            }
            return false
        }
        guard hasUnsavedChanges else {
            if !interactive {
                onCancel?()
            }
            return true
        }
        if presentedViewController == nil {
            BearyConfirmSheet.show(from: self, title: "放弃未保存的改动？", message: nil, actions: [
                BearyConfirmSheet.Action(title: "继续编辑", style: .cancel),
                BearyConfirmSheet.Action(title: "放弃", style: .destructive) { [weak self] in
                    self?.onCancel?()
                },
            ])
        }
        return false
    }

    @objc private func closeButtonTapped() {
        // U1 + 三件套第 1 项：关闭钮走统一退出判断，不再自带一份检查。
        requestExit(interactive: false)
    }

    // U3：键盘顶起时调 inset（私信页口径：帧先转视图坐标，再算与滚动区
    // 底边——底锚安全区底——的实际遮挡；iPad 浮动键盘停在中部不贴底时
    // 不按全高垫，键盘高度／候选栏变化时 WillChangeFrame 跟随重算）。
    @objc private func editKeyboardWillShow(_ notification: Notification) {
        applyEditKeyboardInset(notification)
    }

    @objc private func editKeyboardWillChangeFrame(_ notification: Notification) {
        applyEditKeyboardInset(notification)
    }

    private func applyEditKeyboardInset(_ notification: Notification) {
        guard let value = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        let frameInView = view.convert(value.cgRectValue, from: nil)
        // 实际遮挡只算键盘与滚动区底边的交叠：浮动键盘底边未到滚动区底边
        // 时底部仍可见，不垫（旧算法只看键盘顶边到屏底的距离，浮动键盘
        // 停在中部也会算出几百 pt 的 inset）。
        let scrollBottom = scrollView.frame.maxY
        let reachesBottom = frameInView.maxY >= scrollBottom && frameInView.minY < scrollBottom
        let inset: CGFloat = reachesBottom ? max(0, scrollBottom - frameInView.minY) : 0
        setEditKeyboardInset(inset, notification: notification, keyboardFrameInView: frameInView)
    }

    // inset／滚到输入框都跟键盘通知的时长和曲线走。
    private func setEditKeyboardInset(_ inset: CGFloat, notification: Notification, keyboardFrameInView: CGRect?) {
        let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
        let curveValue = (notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue ?? UIView.AnimationCurve.easeInOut.rawValue
        let options = UIView.AnimationOptions(rawValue: UInt(curveValue << 16))
        // 当前输入框被键盘盖住时滚到可见，不靠垫底空间。
        var fieldRect: CGRect?
        if let keyboardFrame = keyboardFrameInView {
            for field in [nameField, handleField, signatureField] where field.isFirstResponder {
                let fieldFrameInView = field.convert(field.bounds, to: view)
                if fieldFrameInView.intersects(keyboardFrame) {
                    fieldRect = scrollView.convert(fieldFrameInView, from: view).insetBy(dx: 0, dy: -8)
                }
                break
            }
        }
        UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState], animations: {
            self.scrollView.contentInset.bottom = inset
            self.scrollView.verticalScrollIndicatorInsets.bottom = inset
            if let fieldRect = fieldRect {
                self.scrollView.scrollRectToVisible(fieldRect, animated: false)
            }
        })
    }

    @objc private func editKeyboardWillHide(_ notification: Notification) {
        setEditKeyboardInset(0, notification: notification, keyboardFrameInView: nil)
    }

    @objc private func avatarButtonTapped() {
        // 冻结期纵深防御：按钮已禁用，万一经其他路径触发仍直接拦住。
        guard !isSaving else { return }
        pendingPickTarget = .avatar
        presentImagePicker()
    }

    /// 封面来源选择框（个人页 2026-11-06 改令后挪到本页，个人页旧款同款
    /// 底部弹窗）：图库走既有换封面流程（选图／裁剪／
    /// 上传链路不变，见 coverTapped）；景深背景进新页选主题。
    @objc private func presentCoverSourcePicker() {
        BearyConfirmSheet.show(from: self, title: "封面", message: nil, actions: [
            BearyConfirmSheet.Action(title: "图库", style: .default) { [weak self] in
                self?.coverTapped()
            },
            BearyConfirmSheet.Action(title: "景深背景", style: .default) { [weak self] in
                self?.presentDepthBackgroundPicker()
            },
        ])
    }

    /// 景深背景新页：当前主题与 Plus 态传过去，点按回本页应用（门控／失败
    /// 由 handleDepthThemePicked 弹 toast）；应用成功新页自行关闭。
    /// 底部 sheet（BearySystemSheet，2026-11-30 弹窗版）：抓手下滑／点外面
    /// 关闭，无 ×、无「取消」；预览卡上不叠头像名字（Li 纠正，2026-11-30）。
    private func presentDepthBackgroundPicker() {
        // 进选择页前按共享会话重读一次 Plus 态：本页打开期间刚到账的 Plus
        //（邀请绑定后 refreshMe 已写回 currentUser）不等下次进页即生效。
        fetchedPlus = BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
        let picker = BearyDepthBackgroundViewController(
            currentTheme: storedFestivalTheme(),
            isPlus: fetchedPlus,
            onPick: { [weak self] theme, isPlus in
                guard let strongSelf = self else { return false }
                return strongSelf.handleDepthThemePicked(theme, isPlus: isPlus)
            })
        BearySystemSheet.present(picker, from: self)
    }

    /// 景深背景应用（个人页旧款 handleFestivalThemePicked 同款口径）：
    /// 返回 true 仅表示已应用；Plus 门控时 toast 并返回 false（存量不动，
    /// 新页停留）。写 UserDefaults 存量后立即按同一口径重贴本页横幅；
    /// 回个人页时由保存重拉或取消收口重贴。
    private func handleDepthThemePicked(_ option: BearyProfileViewController.FestivalTheme, isPlus: Bool? = nil) -> Bool {
        // Plus 门控（优先用选择页回前台时刚拉到的 fresh 值，兜底才用本页的
        // fetchedPlus（共享会话 currentUser.plus 的快照，见 viewDidLoad）；
        // 未到按非 Plus 计、不静默放行；beary 无内购，只提示不卖）：
        // 默认档人人可回，非 Plus 选节日档只提示。
        let plus = isPlus ?? fetchedPlus
        if option != .none, !plus {
            // 1.0 上线期默认非 Plus，点按只弹 coming-soon toast；
            // Plus 上线后走原拒绝反馈（震动＋景深文案 toast）。
            BearyPlusGate.requirePlus(user: SessionManager.shared.currentUser, in: view, fallback: {
                BearyPlusGate.deny(in: view, message: BearyPlusGate.depthBackgroundMessage)
            })
            return false
        }
        UserDefaults.standard.set(option.rawValue, forKey: festivalThemeDefaultsKey)
        applyCoverBanner()
        return true
    }

    /// 景深背景存量键（个人页同款：UserDefaults 按当前账号 id 分键；
    /// /me 未到时落单键 -1，与个人页兜底一致）。
    private var festivalThemeDefaultsKey: String {
        "beary.festivalTheme.\(fetchedUserId ?? -1)"
    }

    private func storedFestivalTheme() -> BearyProfileViewController.FestivalTheme {
        guard let raw = UserDefaults.standard.string(forKey: festivalThemeDefaultsKey),
              let theme = BearyProfileViewController.FestivalTheme(rawValue: raw) else { return .none }
        return theme
    }

    /// 横幅按当前生效封面贴（个人页 applyFestivalTheme 同款口径）：
    /// 存量主题非 .none 时贴主题活展示（景深封面走 ProfileCoverView，
    /// 节日墙纸走 BearyFestivalWallpaperView），主题为 .none 时显自
    /// 定义上传封面。主题视图插在 coverImageView 之下，封面点按钮与
    /// 头像包的层级不动；切回 .none 时撤掉主题视图。
    private func applyCoverBanner() {
        let theme = storedFestivalTheme()
        if let coverTheme = theme.coverTheme {
            // 景深封面：个人页同款活展示；海报图缺失即创建失败、不改存量，
            // 回落自定义图（个人页同款探针）。
            guard Bundle.main.url(forResource: theme.rawValue + "-poster", withExtension: "png") != nil else {
                removeBannerThemeViews()
                showCustomCoverImage()
                return
            }
            removeBannerThemeViews()
            let coverView = ProfileCoverView(theme: coverTheme)
            coverView.translatesAutoresizingMaskIntoConstraints = false
            coverView.accessibilityElementsHidden = true
            scrollView.insertSubview(coverView, belowSubview: coverImageView)
            NSLayoutConstraint.activate([
                coverView.topAnchor.constraint(equalTo: coverImageView.topAnchor),
                coverView.leadingAnchor.constraint(equalTo: coverImageView.leadingAnchor),
                coverView.trailingAnchor.constraint(equalTo: coverImageView.trailingAnchor),
                coverView.bottomAnchor.constraint(equalTo: coverImageView.bottomAnchor),
            ])
            coverView.restartVisit()
            bannerCoverView = coverView
            coverImageView.isHidden = true
            return
        }
        if let wallpaperTheme = theme.wallpaperTheme {
            // 节日墙纸：个人页同款活展示；创建失败回落自定义图。
            do {
                let wallpaperView = try BearyFestivalWallpaperView(theme: wallpaperTheme)
                removeBannerThemeViews()
                wallpaperView.translatesAutoresizingMaskIntoConstraints = false
                wallpaperView.accessibilityElementsHidden = true
                scrollView.insertSubview(wallpaperView, belowSubview: coverImageView)
                NSLayoutConstraint.activate([
                    wallpaperView.topAnchor.constraint(equalTo: coverImageView.topAnchor),
                    wallpaperView.leadingAnchor.constraint(equalTo: coverImageView.leadingAnchor),
                    wallpaperView.trailingAnchor.constraint(equalTo: coverImageView.trailingAnchor),
                    wallpaperView.bottomAnchor.constraint(equalTo: coverImageView.bottomAnchor),
                ])
                bannerWallpaperView = wallpaperView
                // 深色压暗一档（个人页 updateFestivalDim 同款）。
                let dimView = UIView()
                dimView.translatesAutoresizingMaskIntoConstraints = false
                dimView.backgroundColor = .black
                dimView.isUserInteractionEnabled = false
                dimView.accessibilityElementsHidden = true
                scrollView.insertSubview(dimView, belowSubview: coverImageView)
                NSLayoutConstraint.activate([
                    dimView.topAnchor.constraint(equalTo: coverImageView.topAnchor),
                    dimView.leadingAnchor.constraint(equalTo: coverImageView.leadingAnchor),
                    dimView.trailingAnchor.constraint(equalTo: coverImageView.trailingAnchor),
                    dimView.bottomAnchor.constraint(equalTo: coverImageView.bottomAnchor),
                ])
                bannerDimView = dimView
                updateBannerDim()
                coverImageView.isHidden = true
            } catch {
                removeBannerThemeViews()
                showCustomCoverImage()
            }
            return
        }
        removeBannerThemeViews()
        showCustomCoverImage()
    }

    /// 撤掉横幅上的主题视图（切回 .none／换主题时调用；不碰 coverImageView）。
    private func removeBannerThemeViews() {
        if let coverView = bannerCoverView {
            coverView.isPlaying = false
            coverView.removeFromSuperview()
            bannerCoverView = nil
        }
        if let wallpaperView = bannerWallpaperView {
            wallpaperView.isAnimationEnabled = false
            wallpaperView.removeFromSuperview()
            bannerWallpaperView = nil
        }
        bannerDimView?.removeFromSuperview()
        bannerDimView = nil
    }

    /// .none 态：显自定义上传封面。进页时还没拉过图才走 initialCoverUrl
    ///（主题态进页不拉图；切回 .none 时现取，避免横幅空着；已裁剪待存
    /// 的新图直接用 coverImageView 现有的 image，不重拉）。
    private func showCustomCoverImage() {
        coverImageView.isHidden = false
        if !didLoadInitialCover,
           let coverPath = initialCoverUrl,
           let coverURLValue = BearyImageURLs.avatarURL(coverPath) {
            didLoadInitialCover = true
            coverImageView.bearySetImageWithBlurUp(url: coverURLValue)
        }
    }

    /// 墙纸压暗（个人页 updateFestivalDim 同款：深色 0.35、浅色 0）；
    /// 深浅切换时由 updateDynamicLayerColors 复核。
    private func updateBannerDim() {
        bannerDimView?.alpha = traitCollection.userInterfaceStyle == .dark ? 0.35 : 0
    }

    @objc private func coverTapped() {
        guard !isSaving else { return }
        pendingPickTarget = .cover
        presentImagePicker()
    }

    /// F12：主页链接复制（@handle 优先口径：有 handle 复制 @handle 链，无 handle
    /// 才回退 /u/id，两者皆无时请先登录；与个人主页分享口径一致）。
    @objc private func copyLinkButtonTapped() {
        if !effectiveHandle.isEmpty {
            UIPasteboard.general.string = BearyRoute.userByHandle(effectiveHandle).webURL?.absoluteString
        } else if let id = fetchedUserId {
            UIPasteboard.general.string = BearyRoute.userById(id).webURL?.absoluteString
        } else if meFetchFailed {
            // 5-4：已登录但 /me 加载失败时不误报“请先登录”，给重试
            // （重新拉 /me 再刷新链接行，拿到 id/handle 即补复制）。
            // 原 alert 无标题，底 sheet 标题传空（只显说明＋按钮，不另起文案）。
            BearyConfirmSheet.show(from: self, title: "", message: "主页链接加载失败", actions: [
                BearyConfirmSheet.Action(title: "重试", style: .default) { [weak self] in
                    self?.refreshLinkRowFromMe(thenCopy: true)
                },
            ])
            return
        } else {
            presentSimpleAlert(message: BearyRepeatedCopy.loginRequired)
            return
        }
        BearyCopyFlash.flashCopied(on: copyLinkButton, originalTitle: NSLocalizedString("common.copy", comment: ""), announce: NSLocalizedString("editprofile.profile_link_copied", comment: ""))
    }

    /// 2026-10-29 第 13 项：老式 UIImagePickerController 进程内加载图库才出界面，
    /// 是“点头像等一会才弹出”的根源（点按与 present 之间并无权限/网络异步，
    /// 慢在 picker 自身的图库加载）。改走 PHPickerViewController（编辑器与反馈页
    /// 同款）：系统外进程、点按即 present、无权限门；图片加载放选后做。
    /// 选后仍走现有 presentCropEditor（头像 1:1、封面按预览比例）与上传链路。
    private func presentImagePicker() {
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .images
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: BearyMotion.animated(true), completion: nil)
    }

    // MARK: - 保存（网页 edSaveAll 顺序：先 handle、后 profile）

    @objc private func saveButtonTapped() {
        // 第八轮审计 06：压缩在途时也不接保存点按——保存快照在点按时
        // 一次性定格待存标记，压缩未完成时点保存会把新图静默丢出本次
        // 保存；保存钮在压缩期间已禁用（见 updateSaveButtonState），
        // 这里是同一口径的兜底。
        guard !isSaving, !isCompressingImage else { return }
        let nameValue = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let handleValue = (handleField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !nameValue.isEmpty && nameValue.utf16.count > 30 {
            presentSimpleAlert(message: "显示名称最多 30 个字")
            return
        }
        if !nameValue.isEmpty && nameValue.rangeOfCharacter(from: .alphanumerics) == nil {
            presentSimpleAlert(message: "昵称需至少包含一个文字或数字")
            return
        }
        let signatureValue = (signatureField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if signatureValue.utf16.count > 60 {
            presentSimpleAlert(message: "签名最多 60 个字")
            return
        }
        if handleValue != effectiveHandle {
            if !isValidHandle(handleValue) {
                presentSimpleAlert(message: "用户名需 3–20 位小写字母、数字或下划线")
                return
            }
        }
        // 非幂等不进队（审阅 #3）：无网直接 toast，不改界面（不冻结表单、
        // 不置 isSaving）；联网后用户再点保存。
        if BearyConnectivity.isOffline {
            BearyToast.show(in: view, message: NSLocalizedString("offline.toast.no_network", comment: ""))
            return
        }
        // 三件套第 2 项：点按时一次性定格完整提交快照（名字、签名、头像、
        // 封面全在此时取值），后续两步只读快照；校验用的也是同一批点按时读到的值。
        let snapshot = SaveSnapshot(
            displayName: nameValue,
            handle: handleValue,
            handleChanged: handleValue != effectiveHandle,
            nameChanged: nameValue != (committedDisplayName ?? ""),
            avatarDataURL: avatarChanged ? pendingAvatarDataURL : nil,
            avatarChanged: avatarChanged,
            coverDataURL: coverChanged ? pendingCoverDataURL : nil,
            coverChanged: coverChanged,
            coverRemoved: coverRemoved,
            signatureValue: signatureValue,
            signatureChanged: signatureHasChange,
            birthdayYear: birthdayYear,
            birthdayMonth: birthdayMonth,
            birthdayDay: birthdayDay,
            birthdayChanged: birthdayHasChange,
            cityCountry: cityCountry,
            cityRegion: cityRegion,
            cityCity: cityCity,
            cityChanged: cityHasChange)
        savingSnapshot = snapshot
        // 在途改资料落盘（数据同步审阅 #7）：只记文字（不记图片 dataURL），
        // 仅文字有改动时记；保存成功才清——被杀或断网时下次进页恢复填回。
        if snapshot.nameChanged || snapshot.handleChanged || snapshot.signatureChanged,
           let accountId = fetchedUserId ?? SessionManager.shared.currentUser?.id {
            BearyPendingProfileEdit.record(BearyPendingProfileEdit.Record(
                displayName: nameValue,
                handle: handleValue,
                signature: signatureValue,
                nameChanged: snapshot.nameChanged,
                handleChanged: snapshot.handleChanged,
                signatureChanged: snapshot.signatureChanged,
                baseDisplayName: committedDisplayName ?? "",
                baseHandle: effectiveHandle,
                baseSignature: initialSignature ?? "",
                accountId: accountId,
                atMs: Int(Date().timeIntervalSince1970 * 1000)))
        }
        isSaving = true
        updateSaveButtonState()
        handleRetryUsed = false
        profileRetryUsed = false
        // 乐观保存：先把新值写进 currentUser 快照并调 onSaved，个人页立刻变新；
        // 旧值已留进 optimisticBackup，失败写回（见 finishSavingWithError）。
        applyOptimisticProfile(snapshot: snapshot)
        if snapshot.handleChanged {
            requestHandleChange(handleValue: handleValue, snapshot: snapshot)
        } else {
            saveProfile(snapshot: snapshot)
        }
    }

    /// 乐观写点：先把新值写进 SessionManager.currentUser 快照并调 onSaved。
    /// onSaved 的容器接线会关掉本页并刷新个人页与信息流，故先记好失败 toast
    /// 的底层落点、再自持本页到保存落定（关页后请求闭包只持 weak self，
    /// 不自持则失败回滚跑不到）。
    private func applyOptimisticProfile(snapshot: SaveSnapshot) {
        let user = SessionManager.shared.currentUser
        optimisticBackup = OptimisticProfileBackup(
            displayName: user?.displayName ?? initialDisplayName ?? "",
            handle: effectiveHandle,
            avatar: user?.avatar)
        optimisticToastContainer = presentingViewController?.view
        optimisticSaveRetainer = self
        SessionManager.shared.applyEditedProfile(
            displayName: snapshot.displayName,
            handle: snapshot.handle,
            avatarDataURL: snapshot.avatarChanged ? snapshot.avatarDataURL : nil)
        optimisticDismissed = onSaved != nil
        onSaved?()
    }

    /// 乐观回滚：把点按前留下的旧值写回 currentUser 快照（顶栏/信息流不再
    /// 顶着没落库的新值）。旧头像为 nil 时 applyEditedProfile 无法清回（只在
    /// 非 nil 时覆盖）：个人页本身按服务端资料渲染、显示仍正确，顶栏/信息流
    /// 里的头像待下次 /me 回包收敛，属瞬时残留。
    private func restoreOptimisticProfile() {
        guard let backup = optimisticBackup else { return }
        optimisticBackup = nil
        SessionManager.shared.applyEditedProfile(
            displayName: backup.displayName,
            handle: backup.handle,
            avatarDataURL: backup.avatar)
    }

    /// 后台结果的 toast 落点：乐观关页后贴底层 view，未关页仍贴本页 view。
    private var backgroundToastContainer: UIView {
        if optimisticDismissed, let container = optimisticToastContainer {
            return container
        }
        return view
    }

    /// 5xx/超时才后台重试一次；4xx/401/解析失败立刻回滚，不重试。
    private func isRetryableSaveError(err: APIError) -> Bool {
        switch err {
        case .network:
            return true
        case .http(let status, _):
            return status >= 500
        case .server(_, let status):
            return (status ?? 0) >= 500
        default:
            return false
        }
    }

    /// 第一步改名（POST /api/account/handle）：抽出来供 5xx/超时重试复用。
    /// 同 handle 重发安全（服务端已是该 handle 时直接回 ok，不触发冷却）。
    private func requestHandleChange(handleValue: String, snapshot: SaveSnapshot) {
        BearyAPI.shared.request("/api/account/handle", method: "POST", jsonBody: ["handle": handleValue]) { [weak self] (result: Result<BearyHandleUpdateResponse, APIError>) in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                switch result {
                case .success:
                    // G3：handle 成功后立即记下已提交 handle；第二步资料失败时
                    // 重试以它为准，跳过已成功的 handle 步，不再重发同一 handle。
                    strongSelf.submittedHandle = handleValue
                    // 5-3：改名成功后立即刷新链接行，否则复制新链、显示旧链分裂。
                    strongSelf.updateLinkRow()
                    strongSelf.saveProfile(snapshot: snapshot)
                case .failure(let err):
                    if strongSelf.isRetryableSaveError(err: err), !strongSelf.handleRetryUsed {
                        strongSelf.handleRetryUsed = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                            guard let strongSelf = self, strongSelf.isSaving else { return }
                            strongSelf.requestHandleChange(handleValue: handleValue, snapshot: snapshot)
                        }
                    } else {
                        strongSelf.finishSavingWithError(message: strongSelf.handleErrorMessage(err: err))
                    }
                }
            }
        }
    }

    /// M14 改（1-8）：保存进行态标题恒为“保存”，只加左侧圈转指示；
    /// 旧“保存中…”4 字在 44 宽钮内会被裁字，故不再改标题，另加禁用。
    /// 三件套第 2 项冻结：保存期间除保存钮外，名字 / 签名 / 用户名输入框
    /// 与头像 / 封面换图入口一并禁用（旧口径只禁保存钮，弱网等待中继续
    /// 编辑会与快照脱节）；关闭钮不禁用，点按走统一退出判断（保存中弹提示，
    /// 见 requestExit），不静默无反应；复制链接是只读操作，不冻结。
    private func updateSaveButtonState() {
        // 第八轮审计 06：压缩在途时保存钮也禁用（其余冻结项仍只看 isSaving）。
        saveButton.isEnabled = !isSaving && !isCompressingImage
        saveButton.setTitle("保存", for: .normal)
        nameField.isEnabled = !isSaving
        signatureField.isEnabled = !isSaving
        birthdayField.isEnabled = !isSaving
        cityButton.isEnabled = !isSaving
        handleField.isEnabled = !isSaving
        avatarTapButton.isEnabled = !isSaving
        coverTapButton.isEnabled = !isSaving
        if isSaving {
            savingSpinner.startSpinning()
        } else {
            savingSpinner.stopSpinning()
        }
    }

    /// F9：保存 PUT 发起时，只亮本次改了的行（头像／封面）；都没改不亮条。
    private func showUploadProgress(for snapshot: SaveSnapshot) {
        uploadProgressValue = 0
        avatarUploadProgressView.setProgress(0, animated: false)
        coverUploadProgressView.setProgress(0, animated: false)
        avatarUploadProgressView.isHidden = !snapshot.avatarChanged
        coverUploadProgressView.isHidden = !snapshot.coverChanged
    }

    /// F9：上传字节进度回调（URLSession delegate 线程，非主线程）——
    /// 回主线程、只在保存进行中更新；封顶 0.95，成功／失败回包才撤条。
    private func updateUploadProgress(sent: Int64, expected: Int64) {
        guard expected > 0, sent >= 0 else { return }
        let value = min(Float(sent) / Float(expected), 0.95)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isSaving, value > self.uploadProgressValue else { return }
            self.uploadProgressValue = value
            self.avatarUploadProgressView.setProgress(value, animated: true)
            self.coverUploadProgressView.setProgress(value, animated: true)
        }
    }

    /// F9：成功／失败回包即撤行内进度条（两处 finish 共用；保存未发 PUT 时
    /// 条本就隐藏，此处是空操作）。
    private func hideUploadProgress() {
        uploadProgressValue = 0
        avatarUploadProgressView.isHidden = true
        coverUploadProgressView.isHidden = true
        avatarUploadProgressView.setProgress(0, animated: false)
        coverUploadProgressView.setProgress(0, animated: false)
    }

    /// 第二步资料保存：只读点按时定格的快照，不读输入框、不读待存标记。
    private func saveProfile(snapshot: SaveSnapshot) {
        var body: [String: Any] = [:]
        if snapshot.nameChanged {
            body["display_name"] = snapshot.displayName
        }
        if snapshot.avatarChanged, let avatarDataURL = snapshot.avatarDataURL {
            body["avatar"] = avatarDataURL
        }
        // 批 D 签名：与名字/头像/封面同走 PUT /api/account/profile，字段名
        // signature，清空发 null（与原个人页弹框口径一致）；只在有改动时发，
        // 未改动不发，避免无意义写。服务端已存 signature（2026-10-31 批）：
        // PUT 写 users.signature、回包前回读当前行原样 echo；回包未原样带回
        // 时走 finishSavingSuccess 的诚实分支（不写已提交态、只给中性提示），
        // 不本地谎报已改。
        if snapshot.signatureChanged {
            if snapshot.signatureValue.isEmpty {
                body["signature"] = NSNull()
            } else {
                body["signature"] = snapshot.signatureValue
            }
        }
        // 生日（2026-11-20 服务端同步，年月日三件套）：成组发；清空发三个 null；
        // 只在有改动时发，未改动不发，避免无意义写。
        if snapshot.birthdayChanged {
            if let month = snapshot.birthdayMonth, let day = snapshot.birthdayDay {
                if let year = snapshot.birthdayYear { body["birthday_year"] = year }
                body["birthday_month"] = month
                body["birthday_day"] = day
            } else {
                body["birthday_year"] = NSNull()
                body["birthday_month"] = NSNull()
                body["birthday_day"] = NSNull()
            }
        }
        // 城市（P1：编辑资料页补城市行）：国家/地区/市成组发；只在有改动时发，
        // 未改动不发，避免无意义写。本页不提供清空入口，故不发三 null。
        if snapshot.cityChanged,
           let country = snapshot.cityCountry,
           let region = snapshot.cityRegion,
           let city = snapshot.cityCity {
            body["country"] = country
            body["region"] = region
            body["city"] = city
        }
        if snapshot.coverChanged {
            // 5-15 死分支标注：coverRemoved 当前不可达——移除入口已删
            // （见 viewDidLoad F14 注释），全文件没有任何地方置 true，
            // 仅在裁剪确认时复位 false；保留作将来移除入口复用，
            // 清理时须连同本分支的 cover = NSNull() 一起处理。
            if snapshot.coverRemoved {
                body["cover"] = NSNull()
            } else if let coverDataURL = snapshot.coverDataURL {
                body["cover"] = coverDataURL
            }
        }
        if body.isEmpty {
            finishSavingSuccess()
            return
        }
        // F9：头像／封面随 PUT 一起发——发前亮对应行内进度条（保存逻辑与
        // 失败态不动，回包仍走 finishSavingSuccess／finishSavingWithError）。
        showUploadProgress(for: snapshot)
        requestProfileSave(body: body, snapshot: snapshot)
    }

    /// 第二步资料保存的 PUT 请求：抽出来供 5xx/超时重试复用（同 body 重发
    /// 幂等；handle 步已成功时重试不再重发 handle，见 G3）。
    /// 上传字节进度经 uploadProgress 回调驱动行内进度条（发布中心同款接线）。
    private func requestProfileSave(body: [String: Any], snapshot: SaveSnapshot) {
        BearyAPI.shared.request("/api/account/profile", method: "PUT", jsonBody: body, uploadProgress: { [weak self] sent, expected in
            self?.updateUploadProgress(sent: sent, expected: expected)
        }) { [weak self] (result: Result<BearyProfileUpdateResponse, APIError>) in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                switch result {
                case .success(let response):
                    strongSelf.finishSavingSuccess(profileResponse: response)
                case .failure(let err):
                    if strongSelf.isRetryableSaveError(err: err), !strongSelf.profileRetryUsed {
                        strongSelf.profileRetryUsed = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                            guard let strongSelf = self, strongSelf.isSaving else { return }
                            strongSelf.requestProfileSave(body: body, snapshot: snapshot)
                        }
                    } else {
                        // 审计-个人页设置：两步保存分裂态提示区分——handle 步已成功、
                        // 资料步失败时明示用户名已保存，重试不再重发 handle（G3 已跳过），
                        // 避免用户误以为两步全失败而重复改名。
                        var message = strongSelf.profileErrorMessage(err: err)
                        if let snapshot = strongSelf.savingSnapshot, snapshot.handleChanged,
                           strongSelf.submittedHandle == snapshot.handle {
                            message += NSLocalizedString("editprofile.handle_saved_suffix", comment: "")
                        }
                        // 失败态持久化（数据同步审阅 #10）：记下 {字段，服务端码，
                        // 提交值}，回到编辑页时在字段旁内联复现原因。
                        if let snapshot = strongSelf.savingSnapshot {
                            strongSelf.persistProfileSaveFailure(err: err, snapshot: snapshot)
                        }
                        strongSelf.finishSavingWithError(message: message)
                    }
                }
            }
        }
    }

    private func finishSavingSuccess() {
        finishSavingSuccess(profileResponse: nil)
    }

    private func finishSavingSuccess(profileResponse: BearyProfileUpdateResponse?) {
        // 在途改资料落盘（数据同步审阅 #7）：保存成功即清——签名 echo 未确认
        // 只是复核问题，PUT 本身已落库，不再恢复填回。
        if let accountId = fetchedUserId ?? SessionManager.shared.currentUser?.id {
            BearyPendingProfileEdit.clear(accountId: accountId)
        }
        // 失败态持久化（数据同步审阅 #10）：保存成功即清上次失败记录。
        if let accountId = currentAccountId {
            BearyEditFailureStore.clear(accountId: accountId)
        }
        // 三件套第 3 项：先把已提交快照写进 SessionManager.currentUser
        // 统一快照（名字 / 用户名 / 头像），再走 onSaved 通知容器刷新个人页
        // 与信息流——下次打开编辑资料的初值即新值，不再是旧值。
        // 快照缺失时（理论上到不了：两步入口都先置快照）只做原有成功路径。
        // 审计-个人页设置（签名诚实口径；后端 PUT 回包原样 echo 提交值）：
        // 签名有改动时，只有回包原样带回提交值才算确认落库；未确认时不写
        // 签名已提交态（initialSignature 不动、输入框原样保留），先由
        // verifySignatureAfterSave 后台读一次公开资料核对：核对上即按确认
        // 处理并调 onSaved，核对不上/读失败才提示——不再让用户回个人页确认。
        // 乐观保存已在点按时调过 onSaved（页已关），这里的 onSaved 是成功后
        // 的再次刷新，不再是关页的唯一触发点。
        // 名字 / 头像 / 封面仍按原口径写已提交态（不在本条审计范围内）。
        if let snapshot = savingSnapshot {
            // 静态性能修复：头像替换落库成功即逐出旧头像的本机缓存（此前只靠
            // 24 小时 TTL 自然过期）。initialAvatarUrl 在本页仍是保存前的值，
            // 故此处取到的即旧头像；新头像是 dataURL 时 avatarURL 为 nil，
            // 与旧 URL 一定不同，不会误删新图；旧头像本身就是 dataURL 时
            // avatarURL 为 nil（dataURL 走直接解码、不走加载器缓存），无可逐出。
            if snapshot.avatarChanged,
               let oldAvatarURL = BearyImageURLs.avatarURL(initialAvatarUrl),
               oldAvatarURL != BearyImageURLs.avatarURL(snapshot.avatarDataURL) {
                BearyImageLoader.shared.evictURLs([oldAvatarURL])
            }
            let signatureConfirmed: Bool
            if snapshot.signatureChanged, let response = profileResponse {
                let expected: String? = snapshot.signatureValue.isEmpty ? nil : snapshot.signatureValue
                signatureConfirmed = response.signatureKeyPresent && response.signature == expected
            } else {
                signatureConfirmed = !snapshot.signatureChanged
            }
            let birthdayConfirmed: Bool
            if snapshot.birthdayChanged, let response = profileResponse {
                if !response.birthdayKeyPresent {
                    // P4 回退：老服务端 PUT 回包不 echo 生日字段；HTTP 2xx 即成功，
                    // 用本次发送的快照值更新初值（与 echo 收到时同一更新路径）。
                    // 有 echo 时仍以 echo 为准：echo 与快照不一致时保持未确认。
                    birthdayConfirmed = true
                } else {
                    birthdayConfirmed = response.birthdayYear == snapshot.birthdayYear && response.birthdayMonth == snapshot.birthdayMonth && response.birthdayDay == snapshot.birthdayDay
                }
            } else {
                birthdayConfirmed = !snapshot.birthdayChanged
            }
            let cityConfirmed: Bool
            if snapshot.cityChanged, let response = profileResponse {
                if !response.cityKeyPresent {
                    // P1 回退（P4 生日回退同款）：老服务端 PUT 回包不 echo 城市字段；
                    // HTTP 2xx 即成功，用本次发送的快照值更新初值与本地卡
                    //（与 echo 收到时同一更新路径）。有 echo 时仍以 echo 为准：
                    // echo 与快照不一致时保持未确认。
                    cityConfirmed = true
                } else {
                    cityConfirmed = response.country == snapshot.cityCountry && response.region == snapshot.cityRegion && response.city == snapshot.cityCity
                }
            } else {
                cityConfirmed = !snapshot.cityChanged
            }
            committedDisplayName = snapshot.displayName
            if snapshot.signatureChanged && signatureConfirmed {
                initialSignature = snapshot.signatureValue
                signatureLoaded = true
                signatureEdited = false
            }
            if snapshot.birthdayChanged && birthdayConfirmed {
                initialBirthdayYear = snapshot.birthdayYear
                initialBirthdayMonth = snapshot.birthdayMonth
                initialBirthdayDay = snapshot.birthdayDay
                birthdayLoaded = true
                birthdayEdited = false
            }
            if snapshot.cityChanged && cityConfirmed {
                initialCountry = snapshot.cityCountry
                initialRegion = snapshot.cityRegion
                initialCity = snapshot.cityCity
                cityLoaded = true
                cityEdited = false
            }
            avatarChanged = false
            coverChanged = false
            coverRemoved = false
            pendingAvatarDataURL = nil
            pendingCoverDataURL = nil
            SessionManager.shared.applyEditedProfile(
                displayName: snapshot.displayName,
                handle: snapshot.handle,
                avatarDataURL: snapshot.avatarChanged ? snapshot.avatarDataURL : nil)
            // 第八轮审计 05：封面改动后立即刷新 /me 同步 coverVer——
            // PUT 回包不下发新 ver，applyEditedProfile 也碰不到封面，
            // 不刷的话下次进编辑页仍按旧 ver 拼封面 URL、显示旧封面。
            // 只在封面真改动时刷一次（名字 / 头像 / 签名保存不触发）；
            // refreshMe 成功即写回 currentUser（含新 coverVer）＋快照，
            // 失败不影响已保存的资料（下次 refreshMe 再同步）。
            if snapshot.coverChanged || snapshot.coverRemoved {
                SessionManager.shared.refreshMe()
            }
            savingSnapshot = nil
            isSaving = false
            hideUploadProgress()
            updateSaveButtonState()
            if snapshot.signatureChanged && !signatureConfirmed {
                verifySignatureAfterSave(expected: snapshot.signatureValue.isEmpty ? nil : snapshot.signatureValue)
                return
            }
            optimisticSaveRetainer = nil
            if snapshot.birthdayChanged && !birthdayConfirmed {
                // 生日无公开读口可核对（不进公开资料）：只提示不确认落库，
                // 输入框原样保留，可直接重试（签名 verifySignatureAfterSave 同款诚实口径）。
                BearyToast.show(in: view, message: NSLocalizedString("editprofile.birthday_sync_unconfirmed", comment: ""))
                return
            }
            if snapshot.cityChanged && !cityConfirmed {
                // 只提示不确认落库，输入原样保留，可直接重试
                //（生日未确认分支同款诚实口径）。
                BearyToast.show(in: view, message: NSLocalizedString("editprofile.city_sync_unconfirmed", comment: ""))
                return
            }
            onSaved?()
            return
        }
        savingSnapshot = nil
        isSaving = false
        hideUploadProgress()
        updateSaveButtonState()
        optimisticSaveRetainer = nil
        onSaved?()
    }

    /// 18：PUT 回包未确认签名时，后台读一次公开资料核对，不再让用户回个人页确认。
    /// 核对上（读回值与提交值一致）即按确认处理并调 onSaved；读回值不一致时提示
    /// “签名尚未同步”，读失败或无账号 id 时给中性提示；两种情况输入框都原样保留、
    /// 不调 onSaved，可直接重试。
    private func verifySignatureAfterSave(expected: String?) {
        guard let id = fetchedUserId ?? SessionManager.shared.currentUser?.id else {
            BearyToast.show(in: backgroundToastContainer, message: NSLocalizedString("editprofile.signature_sync_unconfirmed", comment: ""))
            optimisticSaveRetainer = nil
            return
        }
        BearyAPI.shared.fetchUserProfile(userIdValue: id) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.optimisticSaveRetainer = nil
                switch result {
                case .success(let profile):
                    if profile.signature == expected {
                        strongSelf.initialSignature = expected
                        strongSelf.signatureLoaded = true
                        strongSelf.signatureEdited = false
                        strongSelf.onSaved?()
                    } else {
                        BearyToast.show(in: strongSelf.backgroundToastContainer, message: NSLocalizedString("editprofile.signature_not_synced", comment: ""))
                    }
                case .failure:
                    BearyToast.show(in: strongSelf.backgroundToastContainer, message: NSLocalizedString("editprofile.signature_sync_unconfirmed", comment: ""))
                }
            }
        }
    }

    private func finishSavingWithError(message: String) {
        // 失败恢复：快照丢弃（重试时按当前输入重新定格），但待存标记与
        // 已提交 handle 保留（G3：重试跳过已成功的 handle 步）。
        savingSnapshot = nil
        isSaving = false
        hideUploadProgress()
        updateSaveButtonState()
        // 乐观回滚：点按时已把新值写进 currentUser，失败须把旧值写回（否则
        // 顶栏/信息流一直顶着没落库的新值）。已调 onSaved 关页时，再在底层
        // toast 一句说明保存失败、可重试（通用失败即“保存失败，请重试”；
        // 页已关，旧 alert/shake 无处贴，不再走）。登录失效仍走 onRequireLogin
        // （见 profileErrorMessage）。
        restoreOptimisticProfile()
        if optimisticDismissed {
            let container = backgroundToastContainer
            optimisticDismissed = false
            optimisticSaveRetainer = nil
            BearyToast.show(in: container, message: message)
            return
        }
        optimisticSaveRetainer = nil
        // 未关页（onSaved 未接线）的旧口径：拒绝动效（卡片同款摇头 + warning
        // 震动，减动效只跳过视觉抖动）；本地草稿保留在输入框内（不清空、不回滚
        // 输入），服务端未写入，可直接重试，改动不静默丢失。
        playDenyShake(on: saveButton)
        presentSimpleAlert(message: message)
    }

    /// 拒绝动效（卡片 playDenyShake 同口径：values [0,-8,8,-5,5,0] / 0.38s）。
    private func playDenyShake(on button: UIButton) {
        BearyIconMotion.playDenyShake(on: button, key: "bearyDenyShake")
    }

    private func handleErrorMessage(err: APIError) -> String {
        switch err {
        case .unauthorized:
            onRequireLogin?()
            return BearyRepeatedCopy.sessionExpiredRelogin
        case .server(let code, _):
            switch code {
            case "taken": return "这个用户名已被占用"
            case "cooldown": return "用户名修改后，7 天内不能再改"
            case "bad_handle": return "用户名需 3–20 位小写字母、数字或下划线"
            default: return "用户名修改失败，请重试"
            }
        default:
            return "用户名修改失败，请重试"
        }
    }

    private func profileErrorMessage(err: APIError) -> String {
        switch err {
        case .unauthorized:
            onRequireLogin?()
            return BearyRepeatedCopy.sessionExpiredRelogin
        case .server(let code, _):
            switch code {
            case "name_taken": return "这个昵称已被使用"
            case "name_too_long": return "显示名称最多 30 个字"
            case "name_no_text": return "昵称需至少包含一个文字或数字"
            case "signature_too_long": return "签名最多 60 个字"
            case "avatar_too_large": return "头像太大了，换一张小一点的吧"
            // 2026-11-14 换头像保存失败实证：服务端 BEARY_IMAGES（R2）绑定
            // 被缺绑定的部署清掉后，头像上传走 avatar_upload_failed；
            // 旧口径没映射这两个码，一律只显示“保存失败，请重试”。
            case "avatar_upload_failed": return "头像上传失败，请重试"
            case "invalid_avatar": return "头像格式不正确，换一张图试试"
            case "cover_too_large": return "这张图太大了，换一张小一点的吧"
            // 存储已满（服务端 413 storage_quota_exceeded）：头像／封面
            // 上传被拦，文案与各上传入口共用同一 key（草稿，待 Li 定稿）。
            case "storage_quota_exceeded": return NSLocalizedString("server_error.storage_quota_exceeded", comment: "")
            default: return "保存失败，请重试"
            }
        default:
            return "保存失败，请重试"
        }
    }

    private func isValidHandle(_ value: String) -> Bool {
        guard value.count >= 3, value.count <= 20 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_")
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    // MARK: - 图片压缩（网页 edUploadCover / 头像 256px 口径）

    private func dataURLForAvatar(image: UIImage) -> String? {
        guard let cropped = BearyImagePrep.squareCropped(image) else { return nil }
        for quality in [CGFloat(0.85), CGFloat(0.7), CGFloat(0.5)] {
            if let full = BearyImagePrep.jpegData(cropped, maxSide: 256, quality: quality) {
                let dataURL = BearyImagePrep.dataURL(full.data)
                if dataURL.count <= 200000 {
                    return dataURL
                }
            }
        }
        return nil
    }

    private func dataURLForCover(image: UIImage) -> String? {
        let tries: [(CGFloat, CGFloat)] = [(1280, 0.8), (1024, 0.72), (880, 0.62)]
        for (maxWidth, quality) in tries {
            if let full = BearyImagePrep.jpegData(image, maxSide: maxWidth, quality: quality) {
                let dataURL = BearyImagePrep.dataURL(full.data)
                if dataURL.count <= 400000 {
                    return dataURL
                }
            }
        }
        return nil
    }
}

// MARK: - 图片选择

extension BearyEditProfileViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        // 取消（空结果）不弹任何提示；同时清掉本次目标，避免旧目标残留到
        // 之后到达的慢读图片上。已捕获目标的在途读取不受影响（目标已随
        // 各自闭包传递，不再读 pendingPickTarget）。
        guard let result = results.first else {
            pendingPickTarget = nil
            picker.dismiss(animated: BearyMotion.animated(true))
            return
        }
        // 审计第 4 项：打开相册时固定的目标在此同步取走并立即清掉，
        // 之后只随闭包传递；头像慢读期间再点开/取消封面选图，也改不动
        // 这次读取与裁剪的目标。
        guard let target = pendingPickTarget else {
            picker.dismiss(animated: BearyMotion.animated(true))
            return
        }
        pendingPickTarget = nil
        let provider = result.itemProvider
        guard provider.canLoadObject(ofClass: UIImage.self) else {
            picker.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                self?.presentSimpleAlert(message: "图片读取失败")
            }
            return
        }
        // 审计第 3 项：相册退场与图片读取并行进行，两者都完成才呈现裁剪页。
        // 旧代码 dismiss 无 completion、随后立即异步读图：快图先于退场结束
        // 到达时，退场中的相册仍算 presentedViewController，裁剪页被
        // presentCropEditor 的检查静默丢弃且无重试、无提示。本处用完成
        // 回调协调，不加固定延迟；裁剪页自身的 presented 检查仍保留，
        // 只不再因“正在退场的相册”误杀。
        var dismissFinished = false
        var loadFinished = false
        var loadedImage: UIImage?
        let deliver: () -> Void = { [weak self] in
            guard dismissFinished, loadFinished else { return }
            guard let strongSelf = self else { return }
            guard let image = loadedImage else {
                strongSelf.presentSimpleAlert(message: "图片读取失败")
                return
            }
            // 清单第 3 项（编辑资料部分）：选图后先过通用裁剪页，
            // 不再像以前那样直接用原图走压缩。裁剪确认才走原有换图/保存流程
            // （dataURL 压缩 + pending 标记 + 预览替换，保存仍走 PUT
            // /api/account/profile）；裁剪取消不回调、不碰任何待保存状态。
            // 裁剪走 Mantis（3.1.1，见下方 presentCropEditor）：
            // 头像 1:1、封面按本页预览比例，见下方 presentCropEditor。
            strongSelf.presentCropEditor(image: image, target: target)
        }
        picker.dismiss(animated: BearyMotion.animated(true)) {
            dismissFinished = true
            deliver()
        }
        provider.loadObject(ofClass: UIImage.self) { object, _ in
            DispatchQueue.main.async {
                loadFinished = true
                loadedImage = object as? UIImage
                deliver()
            }
        }
    }

    /// 选图 → 裁剪：头像方形窗（1:1），封面按本页封面预览比例
    /// （coverImageView 宽 / 160 高；布局未出时按内容列宽推算）。
    /// 取消：裁剪页自己 dismiss，不回调，本页状态全程不动。
    /// target 由 didFinishPicking 捕获后传入：裁剪比例与确认接收均用
    /// 这个传入值，不在到达/确认时刻重读可变状态。
    private func presentCropEditor(image: UIImage, target: PickTarget) {
        // 冻结期不接选图：选图加载是异步的，保存点按与图片到达之间有窗口；
        // 保存中到达的图片直接丢弃（不改待存标记、不换预览），存完可重选。
        guard !isSaving else { return }
        if presentedViewController != nil { return }
        let aspectRatio: CGFloat
        if target == .avatar {
            aspectRatio = 1
        } else {
            // F14：封面预览高已改 180，裁剪窗比例同步。
            let previewWidth = coverImageView.bounds.width
            if previewWidth > 0 {
                aspectRatio = previewWidth / BearyProfileCover.height
            } else {
                let columnWidth = min(max(view.bounds.width - 40, 0), 600)
                aspectRatio = columnWidth > 0 ? columnWidth / BearyProfileCover.height : 2
            }
        }
        // Mantis 裁剪（3.1.1）：固定比例、确认先退场再回调（#952 同款口径），
        // 回调体未动。
        let cropVC = BearyMantisCrop.makeCropViewController(image: image, aspectRatio: aspectRatio)
        let handler = BearyMantisCropHandler(onCrop: { [weak self] cropped in
            guard let strongSelf = self else { return }
            // 冻结期不接受裁剪确认：裁剪页确认时自己 dismiss，本页只须
            // 忽略回调，待存标记与预览都不动（与 presentCropEditor 的丢弃同口径）。
            guard !strongSelf.isSaving else { return }
            // 第八轮审计 06：压缩放后台，主线程只更新按钮与最终预览。
            // dataURLForAvatar/dataURLForCover 在主线程连续做缩放、JPEG 编码、
            // Base64（封面最坏三档全尺寸重绘＋编码），确认点按后界面会卡一下。
            // 压缩本身只碰像素数据（normalize/resize 各自新建
            // UIGraphicsImageRenderer，裁剪页的 cropWithGeometry 已是同款后台
            // 口径），可以离主线程；待存标记与预览仍在主线程落结果。
            strongSelf.imageCompressGeneration += 1
            let generation = strongSelf.imageCompressGeneration
            strongSelf.isCompressingImage = true
            strongSelf.updateSaveButtonState()
            strongSelf.imageCompressQueue.async { [weak strongSelf] in
                guard let strongSelf = strongSelf else { return }
                let dataURL = target == .avatar
                    ? strongSelf.dataURLForAvatar(image: cropped)
                    : strongSelf.dataURLForCover(image: cropped)
                DispatchQueue.main.async { [weak strongSelf] in
                    guard let strongSelf = strongSelf else { return }
                    // 只让最后一次确认的压缩结果落地；已过期的压缩直接丢弃，
                    // isCompressingImage 由在途的最新一次压缩复位。
                    guard generation == strongSelf.imageCompressGeneration else { return }
                    strongSelf.isCompressingImage = false
                    strongSelf.updateSaveButtonState()
                    // 保存冻结期：压缩完成时已在保存中，按冻结口径丢弃
                    // （与 presentCropEditor 的丢弃同口径），不改待存标记、不换预览。
                    guard !strongSelf.isSaving else { return }
                    if target == .avatar {
                        guard let dataURL = dataURL else {
                            strongSelf.presentSimpleAlert(message: "头像太大了，换一张小一点的吧")
                            return
                        }
                        strongSelf.pendingAvatarDataURL = dataURL
                        strongSelf.avatarChanged = true
                        strongSelf.avatarImageView.image = cropped
                    } else {
                        guard let dataURL = dataURL else {
                            strongSelf.presentSimpleAlert(message: "这张图太大了，换一张小一点的吧")
                            return
                        }
                        strongSelf.pendingCoverDataURL = dataURL
                        strongSelf.coverChanged = true
                        strongSelf.coverRemoved = false
                        strongSelf.coverImageView.image = cropped
                        // 换自定义封面即清景深主题存量（个人页同款口径：生效封面
                        // 只认其一；不清则保存后个人页按存量重贴主题、新封面一直
                        // 被盖住）。与选主题即时写存量同款：取消也不恢复。
                        UserDefaults.standard.set(BearyProfileViewController.FestivalTheme.none.rawValue, forKey: strongSelf.festivalThemeDefaultsKey)
                        strongSelf.applyCoverBanner()
                    }
                }
            }
        }, onFinished: { [weak self] in
            self?.mantisCropHandler = nil
        })
        mantisCropHandler = handler
        cropVC.delegate = handler
        present(cropVC, animated: BearyMotion.animated(true))
    }
}

// MARK: - UITextFieldDelegate（U3：名字 Return 切到 handle，handle Return 收键盘）

extension BearyEditProfileViewController: UITextFieldDelegate {
    func textFieldDidBeginEditing(_ textField: UITextField) {
        // 生日选择器先指到当前值（ID 卡表单同款）；名字/签名/用户名行不处理。
        if textField === birthdayField {
            syncBirthdayPickerDate()
        }
    }

    /// F13：网页 maxlength 口径——打字即截断（名字 30、签名 60、用户名 20；输入法
    /// 组字中不截断，组字结束后的超长部分在下一次输入时截断）。
    /// 计数单位与服务端一致：服务端用 JS `.length`（UTF-16 码元）判上限，
    /// 故这里也按 `utf16.count` 计；截断按字素簇累加，绝不拆开一个表情或
    /// 代理对（旧口径按 `String.count` 字素簇计，30 个生僻表情在客户端能
    /// 通过、服务端算 60 码元会拒）。
    private func truncatedToUTF16Limit(_ value: String, limit: Int) -> String {
        var result = ""
        var total = 0
        for ch in value {
            let w = ch.utf16.count
            if total + w > limit { break }
            total += w
            result.append(ch)
        }
        return result
    }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        // 生日行只读（只走选择器）：禁键盘输入与粘贴，避免文本与生日状态脱节。
        if textField === birthdayField { return false }
        if textField.markedTextRange != nil { return true }
        let maxLength: Int
        if textField === nameField {
            maxLength = 30
        } else if textField === signatureField {
            maxLength = 60
        } else if textField === handleField {
            maxLength = 20
        } else {
            return true
        }
        let current = textField.text ?? ""
        guard let swiftRange = Range(range, in: current) else { return true }
        let proposed = current.replacingCharacters(in: swiftRange, with: string)
        if proposed.utf16.count > maxLength {
            textField.text = truncatedToUTF16Limit(proposed, limit: maxLength)
            // 审计-个人页设置：超长粘贴截断时 toast 提示（单字键入到顶不提示，
            // 免得每敲一字都弹；多字替换视为粘贴才提示；光标落末尾是
            // 程序赋值固有行为，本条只补提示，不改光标逻辑）。
            if string.count > 1 {
                BearyToast.show(in: view, message: NSLocalizedString("profile.paste_truncated", comment: ""))
            }
            return false
        }
        return true
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === nameField {
            signatureField.becomeFirstResponder()
        } else if textField === signatureField {
            handleField.becomeFirstResponder()
        } else if textField === handleField {
            textField.resignFirstResponder()
        }
        return true
    }
}

// MARK: - 上次保存失败（数据同步审阅 #10）

/// 上次保存失败：{字段，服务端码，提交值}，落盘一份（最新一次为准）；
/// 回到编辑页时值仍对得上即在字段旁内联复现原因；保存成功即清。
/// DM 待发文件同款：Application Support 下按账号分文件，JSON 编解码、原子写。
private enum BearyEditFailureStore {
    struct Record: Codable {
        var field: String
        var code: String
        var value: String
        var accountId: Int
        var atMs: Int
    }

    private static let fileName = "beary_edit_failure"

    static func record(field: String, code: String, value: String, accountId: Int) {
        let record = Record(field: field, code: code, value: value, accountId: accountId, atMs: Int(Date().timeIntervalSince1970 * 1000))
        guard let url = fileURL(accountId: accountId),
              let data = try? JSONEncoder().encode(record) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func load(accountId: Int) -> Record? {
        guard let url = fileURL(accountId: accountId),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    static func clear(accountId: Int) {
        guard let url = fileURL(accountId: accountId) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func fileURL(accountId: Int) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        }
        return base.appendingPathComponent("\(fileName)_\(accountId).json")
    }
}

// MARK: - 城市级联选择器列表（引导表单同款：当前级打勾、未到末级带右箭头）

extension BearyEditProfileViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return cityPickerRows().count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "BearyEditProfileCityPickerCell", for: indexPath)
        let rows = cityPickerRows()
        guard indexPath.row < rows.count else { return cell }
        let name = rows[indexPath.row]
        cell.textLabel?.font = BearyDynamicType.fieldFont()
        cell.textLabel?.textColor = BearyColors.ink
        cell.textLabel?.text = name
        cell.backgroundColor = BearyColors.bg
        cell.selectionStyle = .none
        let isCurrent = cityPickerCurrentSelection() == name
        if isCurrent {
            let checkImage = UIImageView(image: BearyIconImages.image(named: "icon_check", pointSize: 18))
            checkImage.tintColor = BearyColors.deepOrangeText
            checkImage.contentMode = .scaleAspectFit
            checkImage.translatesAutoresizingMaskIntoConstraints = false
            checkImage.widthAnchor.constraint(equalToConstant: 18).isActive = true
            checkImage.heightAnchor.constraint(equalToConstant: 18).isActive = true
            cell.accessoryView = checkImage
        } else if cityPickerLevel < 2 {
            let chevronImage = UIImageView(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 14))
            chevronImage.tintColor = BearyColors.gray
            chevronImage.contentMode = .scaleAspectFit
            chevronImage.translatesAutoresizingMaskIntoConstraints = false
            chevronImage.widthAnchor.constraint(equalToConstant: 14).isActive = true
            chevronImage.heightAnchor.constraint(equalToConstant: 14).isActive = true
            cell.accessoryView = chevronImage
        } else {
            cell.accessoryView = nil
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let rows = cityPickerRows()
        guard indexPath.row < rows.count else { return }
        let name = rows[indexPath.row]
        switch cityPickerLevel {
        case 0:
            cityCountry = name
            cityRegion = nil
            cityCity = nil
            cityEdited = true
            cityPickerLevel = 1
            refreshCityPicker()
        case 1:
            cityRegion = name
            cityCity = nil
            cityEdited = true
            cityPickerLevel = 2
            refreshCityPicker()
        default:
            cityCity = name
            cityEdited = true
            refreshCityButton()
            showCityPicker(false)
        }
    }
}
