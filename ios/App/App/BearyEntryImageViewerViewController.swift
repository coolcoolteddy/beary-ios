// 6A：图片灯箱查看器（原详情页文件尾部整段抽出，详情页删除时保留，
// Profile/Timeline 继续复用；仅一处图标缓存调用由详情私有缓存改走共享 BearyIconImages，
// 私有淡入淡出动画类同步改名，行为一字未动）。
import UIKit
import Photos
import ObjectiveC

class BearyEntryImageViewerViewController: UIViewController, UIGestureRecognizerDelegate, UIViewControllerTransitioningDelegate {

    /// 第 22 轮 B5：灯箱持有的照片数组是打开时的快照；相册重滤撤下失效
    /// 照片时经 syncProfilePages 同步更新，故须为 var（旧 let 只读）。
    var imageKeys: [String]
    /// 与 imageKeys 等长的所属日记 id（nil = 调用方未提供，按 key 单一定位）；
    /// 与 imageKeys 同步增删改序，回调凭 (entryId, imageKey) 双标识定位目标。
    var imageEntryIds: [String?]
    // Set only by the two profile photo surfaces, before presentation.
    var profilePages: BearyProfilePhotoPages?
    var reviewPhotoRead: ((BearyProfilePhotoID) -> Entry?)?
    var reviewPhotoChrome: BearyReviewPhotoChrome?
    private var reviewLastSize: CGSize = .zero
    var profileSourceIsCurrent: (() -> Bool)?
    var profileIsCurrent: Bool { profileSourceIsCurrent?() ?? true }

    func profileID(entryId: String?, imageKey: String) -> BearyProfilePhotoID? {
        guard profileIsCurrent, !isNavigating, displayedImageKey == imageKey,
              let pages = profilePages, pages.ids.indices.contains(currentIndex) else { return nil }
        let id = pages.ids[currentIndex]
        guard id.entryId == entryId, id.imageKey == imageKey,
              pages.matches(id, at: currentIndex) else { return nil }
        return id
    }
    /// 当前照片的稳定标识（entryId, imageKey）；本地图模式 entryId 为 nil。
    var currentPhotoIdentity: (entryId: String?, imageKey: String)? {
        guard let key = currentPhotoKey else { return nil }
        let entryId = (currentIndex >= 0 && currentIndex < imageEntryIds.count) ? imageEntryIds[currentIndex] : nil
        return (entryId: entryId, imageKey: key)
    }
    /// 实况映射（静态图 key → 视频 key；nil = 无实况，灯箱纯静态，与旧版一致）。
    /// 调用方在创建时传入本篇 entry.liveVideos（详情/卡片容器/照片墙均已接线）。
    private var entryLiveVideos: [String: String]?
    var liveVideos: [String: String]? {
        get {
            guard let pages = profilePages else { return entryLiveVideos }
            guard profileIsCurrent, pages.liveKeys.indices.contains(currentIndex),
                  let live = pages.liveKeys[currentIndex] else { return nil }
            return [pages.ids[currentIndex].imageKey: live]
        }
        set { entryLiveVideos = newValue }
    }
    weak var profileTransitionImage: UIImageView?
    /// 实况覆盖层：盖在 imageView 之上，平时隐藏、实况就绪后显现，长按播实况；
    /// 自身不接手势，点按显隐上下栏/双击缩放/捏合/拖动翻页一律走原手势。
    var liveOverlay: BearyLivePhotoView?
    /// 实况长按抬手后的误触屏蔽：只挡紧随其后的那一次舞台点按（长按抬手
    /// 时手指离屏常被识别成一次点按），挡完即清，不再用时间窗持续屏蔽。
    /// 普通图（无可播实况）长按不立此旗，抬手后点按立即生效。
    var suppressNextStageTapAfterLive = false
    /// 单击挂起任务与最近双击时刻（0.19s 判定窗，见 stageTapped）。
    var pendingSingleTapWorkItem: DispatchWorkItem?
    var lastDoubleTapAt: TimeInterval = 0
    /// 上下栏显隐态（动效预览⑥）：单击照片切换，不自动藏，翻页/
    /// 缩放不重置。与拖关进度 dismissDragProgress 合成 chrome
    /// alpha 的唯一真相源（见 applyChromeAlpha）：拖关时在显隐态
    /// 之上再乘 (1-进度)，松手回弹恢复显隐态，不被拖关冲掉。
    var chromeVisible = true
    /// 拖关跟手进度 0...1（applyDismissDragProgress 写入，复位清零）。
    var dismissDragProgress: CGFloat = 0
    /// 本次长按是否真的播了实况（began 时 hasLivePhoto 才置位）；只有它为真，
    /// 抬手才立起上面的一次性屏蔽，普通图长按抬手不留任何屏蔽。
    var livePlaybackStarted = false
    /// 2026-10-29 第 15 项：本地图模式（个人页头像/封面查看，不新造查看器）——
    /// 非空时以 UIImage 直显，不走服务端 key 加载；单图查看，翻页全程以
    /// imageKeys.count > 1 守门，本地模式自然不翻页；计数/圆点按 count ≤ 1 隐藏。
    let localImages: [UIImage]
    var currentIndex: Int
    /// B5 画面与入口的同一 ID：当前屏上这张图对应的照片 key（本地图模式
    /// 为 "local:<下标>"）；nil = 屏上无图（加载中／失败）。「查看日记」
    /// 只在它等于当前下标的 key 时启用，弱网回绕不再出现“看着末张、
    /// 点进首张”。只在 imageView.image 被赋值／清空处同步维护，
    /// 失败回包不碰它（旧图仍在屏时 ID 不变）。
    var displayedImageKey: String?
    /// 当前下标对应的照片 key（与 displayedImageKey 同口径比对）。
    var currentPhotoKey: String? {
        if !localImages.isEmpty {
            guard currentIndex >= 0, currentIndex < localImages.count else { return nil }
            return "local:\(currentIndex)"
        }
        guard currentIndex >= 0, currentIndex < imageKeys.count else { return nil }
        return imageKeys[currentIndex]
    }
    let imageView = UIImageView()
    /// 原画质分块层（SDR 大图放大时盖在 imageView 上分块渲染原图，
    /// 见 BearyTiledImageView）；平时隐藏，tiledZoomKey 记它正显的图。
    let tiledImageView = BearyTiledImageView()
    var tiledZoomKey: String?
    // 灯箱相邻图：拖动时贴在当前图边上同步跟手的那一张（见 updateNeighbor）。
    // 单图轨道没有分页容器，旧路径是当前图先滑出、再换图滑入，两图从不同时
    // 在屏、中间只剩黑底——即“不连贯、中间有间隙”的根因。
    let neighborImageView = UIImageView()
    var neighborIndex: Int?
    var neighborDirection: Int = 0
    /// 110：目标图未加载时的加载反馈（网页同款圆环，黑底用 bright 白版）——
    /// 不是骨架屏，也不再用下拉刷新那套 icon_refresh；只在 imageView 无图可显
    /// 且有在途加载时转，图到/失败即停。
    let loadingSpinner = BearyWebRingSpinnerView(bright: true)
    /// 111：灯箱底色占位层——目标图未到时盖住全屏、底色走页面底色
    /// BearyColors.bg（浅白／深黑，随 trait 自动跟随），不是纯黑、不是
    /// 骨架屏；图到／失败即藏，旧图绝不滑回的口径不动。
    let placeholderView = UIView()
    /// ①-6：下甩遮罩——view 背景改透明后，由它承载 0.92→0.276 的底色
    /// alpha（只改 opacity，合规范 §6；p=1 时有效 alpha 0.276，与旧
    /// view.backgroundColor 0.92*(1-p*0.7) 的现行视觉一致）。
    let dismissScrimView = UIView()
    let retryButton = BearyHit44Button(type: .custom)
    let counterLabel = BearyAdjustableLabel()
    var lastAnnouncedCounterIndex: Int?
    let closeButton = BearyButton.closeButton()
    let dotsStack = UIStackView()
    /// 批 C：照片页灯箱专用——非 nil 时底部出现“查看日记”钮，点按回传当前图序号
    /// （调用方凭序号找所属日记进详情）；nil 时钮不出现，旧调用方行为一字不动。
    var onViewEntryAtIndex: ((Int) -> Void)?
    /// 审计 8 第 1 项：按稳定标识回传当前照片（entryId, imageKey）——灯箱
    /// 列表与网格顺序可能已分叉（后台回包非纯追加时），下标会串到别篇；
    /// 非 nil 时优先于 onViewEntryAtIndex。
    var onViewEntryAtKey: ((String?, String) -> Void)?
    /// 任一“查看日记”入口已接线时才建按钮／置灰门；下标版与标识版同口径。
    var hasViewEntry: Bool { onViewEntryAtIndex != nil || onViewEntryAtKey != nil }
    /// 编辑器预览专用——非 nil 时底部出现「裁剪」钮，点按回传当前图
    /// 序号（调用方关灯箱后进裁剪页）；nil 时钮不出现，旧调用方不动。
    var onCropAtIndex: ((Int) -> Void)?

    lazy var cropButton: UIButton = {
        // 与「查看日记」钮同款：视觉高 36、Hit44 热区、半透白底。
        let buttonValue = BearyHit44Button(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("composer.crop", comment: ""), for: .normal)
        buttonValue.setTitleColor(.white, for: .normal)
        buttonValue.titleLabel?.font = BearyDynamicType.buttonCompactFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.backgroundColor = UIColor(white: 1, alpha: 0.16)
        buttonValue.layer.cornerRadius = BearyCorners.single
        buttonValue.clipsToBounds = true
        buttonValue.contentEdgeInsets = UIEdgeInsets(top: BearySpace.xs, left: 18, bottom: BearySpace.xs, right: 18) // beary-lint: allow（左右 18 与查看日记钮同值）
        buttonValue.addTarget(self, action: #selector(cropButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    lazy var viewEntryButton: UIButton = {
        // 按钮普查：视觉高 36，热区用 Hit44 扩到 44（上下邻居为圆点指示与安全区，无互叠按钮）。
        let buttonValue = BearyHit44Button(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("trash.restored.view_entry", comment: ""), for: .normal)
        buttonValue.setTitleColor(.white, for: .normal)
        // B5：入口未就绪时只置灰文案（背景不动），与 isEnabled 门同口径。
        buttonValue.setTitleColor(UIColor(white: 1, alpha: 0.45), for: .disabled)
        buttonValue.titleLabel?.font = BearyDynamicType.buttonCompactFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.backgroundColor = UIColor(white: 1, alpha: 0.16)
        buttonValue.layer.cornerRadius = BearyCorners.single
        buttonValue.clipsToBounds = true
        // UI 审查二轮 A5：竖向内边距让 intrinsic 随字号长（默认约 25＜36，视觉不变）。
        buttonValue.contentEdgeInsets = UIEdgeInsets(top: BearySpace.xs, left: 18, bottom: BearySpace.xs, right: 18) // beary-lint: allow（左右 18 为原值）
        buttonValue.addTarget(self, action: #selector(viewEntryButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    var dotViews: [UIView] = []
    /// C1 相册分页共享：网格续拉的新页追加到灯箱末尾（见 syncProfilePages）。
    /// hasMorePages 由网格在打开时与每次续拉后同步；onRequestMorePages
    /// 由网格接 fetchNextPageIfNeeded。未接线的调用方（详情／时间线）
    /// 两值保持默认，翻页与回绕行为一字不动。
    var hasMorePages = false
    var onRequestMorePages: (() -> Void)?
    /// C1：已向网格要过下一页、在等回包（防重复请求）。
    var isRequestingMorePages = false
    /// C1：最近一次续拉失败（提示文案切到失败态，下次越过末尾再请求一次）。
    var loadMoreFailed = false
    /// C1：越过已加载末尾时记下的下标——新页到了且仍停在该下标时，
    /// 自动往前翻一页（接上用户“继续往后看”的意图）。
    var pendingAdvanceFromIndex: Int?
    /// C1：边缘加载提示（计数下方）：「正在加载更多照片」／失败文案。
    let loadMoreSpinner = UIActivityIndicatorView(style: .medium)
    let loadMoreLabel = UILabel()
    let loadMoreStack = UIStackView()
    var scale: CGFloat = 1
    /// 审计 15 项第 8 项：放大后已升级到的高清解码宽度（同图同宽不再重复加载）。
    var zoomHiResKey: String?
    var zoomHiResWidth: CGFloat = 0
    var tx: CGFloat = 0
    var ty: CGFloat = 0
    var panTx0: CGFloat = 0
    var panTy0: CGFloat = 0
    var pinchScale0: CGFloat = 1
    var pinchActive: Bool = false
    /// 审计三轮 11：捏合锚点基线——.began 时记下双指中心与当时的
    /// tx/ty/scale，.changed 时按当前双指中心重算平移，让捏合中心
    /// 的内容始终留在手指下（旧写法只改缩放、不补偿平移）。
    var pinchCenter0: CGPoint = .zero
    var pinchTx0: CGFloat = 0
    var pinchTy0: CGFloat = 0
    /// 拖动手势引用：旋转中途重算相邻图位置时，凭它判断手指是否仍在拖动
    /// （回弹/翻页动画中的 transform 由动画自身驱动，不干扰）。
    var panGesture: UIPanGestureRecognizer?
    /// 纵向甩关闭拖动状态：0 未定、1 横向翻页、2 纵向甩关闭（上甩/下甩对称）——一根手势内
    /// 定向后不再切换，避免斜向拖动中途从翻页跳成纵向甩（或反向）。
    var panMode: Int = 0
    var isNavigating: Bool = false
    /// 翻页视觉交接收尾（状态已先提交，动画只剩滑入）：手势中途抓取
    /// 时即时定格调用，不锁手势；代次防旧动画 completion 重复收尾。
    var pendingPageTurnFinish: (() -> Void)?
    var pageTurnGeneration = 0
    var isFailed: Bool = false
    var loadingKey: String?
    /// 高清升级竞态守门：第 4 项——每次“当前图身份”变化（loadCurrent 发起、
    /// 翻页交接直接换图）即 +1；在途回包凭发起时代次校验，过期代次一律丢弃，
    /// 避免旧图或旧升级覆盖新图。升级回包另有清晰度优先级（见
    /// maybeUpgradeZoomResolution），代次只管“是不是这张图这一轮”。
    var imageLoadGeneration = 0
    // Request and actual imageView tier are independent of the current
    // viewport. A narrower late reply must not replace the wider image.
    var baseRequestedPixelWidth: CGFloat = 0
    var baseDisplayedPixelWidth: CGFloat = 0
    var neighborDisplayedPixelWidth: CGFloat = 0
    /// 先显缩略图：调用方把被点缩略图上已显示的 UIImage 传进来（零网络），
    /// 打开即铺满显示，高清到了再换；拿不到时为 nil，走现有转圈等高清口径。
    /// 与 liveVideos／originFrameInWindow 同口径：present 前赋值。
    var initialThumbnail: UIImage?
    /// 当前屏上这张是不是先显的缩略图（高清换上时用短淡入、只换一次）。
    var showingInitialThumbnail = false
    /// 关场回到原处：调用方在 present 前传入被点缩略图在 window 坐标下的
    /// 矩形（未传时关场走淡出兜底，同样不闪）；全屏模态下底层表无法滚动，
    /// present 时 captured 的矩形在关场时仍然有效。
    var originFrameInWindow: CGRect?
    /// 源图圆角：随 originFrameInWindow 一并由调用方传入（普通缩略图
    /// BearyCorners.single，时间线轮播／详情撑满为 0）；开场从此值
    /// 插值到 0，关场从 0 插值回此值。未传时沿用普通圆角。
    var originCornerRadius: CGFloat = BearyCorners.single
    /// 无障碍：关闭后焦点返回的原缩略图视图（由调用方在 present 前传入；
    /// 未传入时不发焦点通知）。只传视图引用，不改关场动画与矩形逻辑。
    var focusReturnElement: UIView?
    /// C3 关场回当前照片：调用方按下标提供该照片当前在 window 下的
    /// 缩略图矩形与焦点视图（网格格未在视口内时返回 nil，走淡出兜底）。
    /// 提供方存在时它全权决定关场原处与焦点（见 dismissOriginFrame 与
    /// dismissViewer）；未提供时沿用 originFrameInWindow／focusReturnElement
    /// 的旧口径。
    var dismissOriginProvider: ((Int) -> (frame: CGRect, element: UIView?)?)?
    /// 审计 8 第 1 项：按稳定标识（entryId, imageKey）提供关场原处——与
    /// dismissOriginProvider 同口径，非 nil 时优先；下标版仅供旧调用方。
    var dismissOriginKeyProvider: ((String?, String) -> (frame: CGRect, element: UIView?)?)?
    /// 无障碍：打开首焦点只发一次。
    var didPostViewerOpenFocus = false
    /// 关场回到原处：无 dismissOriginProvider 时，只在“当前图就是打开时
    /// 那张”时走回到原处；翻页后关场走淡出兜底（原处已不是当前图对应
    /// 的缩略图，硬缩回去反而错位）。有提供方时由它按当前下标给原处。
    var initialIndex: Int = 0
    /// 下甩关闭拖动态：竖向为主且向下时进入，横向翻页不再接管本次手势。
    var dismissDragActive: Bool = false
    /// 下甩渐显后面界面：全屏 modal 下 presenting 方的 view 在呈现完成
    /// 后已不在窗口层级里，拖动全程滑开的区域背后是空窗口底；拖动开始
    /// 时即把它插到本 view 下方，后面界面随幅度渐显（R14 P2-13 同款）。
    /// 取消时在复位动画后撤掉；正式退场时转场容器接管它
    /// （见 animationController(forDismissed:)），不再碰。
    var underlyingViewPrepared = false
    weak var preparedUnderlyingView: UIView?
    var dismissDragGeneration = 0
    /// 下甩拖动代次：每次新拖动开始即 +1；上一轮取消后待执行的延迟清理
    /// 凭发起时代次校验，代次已变（新拖动已开始）即丢弃，避免它在新拖动
    /// 进行中把底页撤掉、遮罩淡出后露黑底（第三轮审计第 31 项）。

    init(imageKeys: [String], startIndex: Int) {
        self.imageKeys = imageKeys
        self.imageEntryIds = Array(repeating: nil, count: imageKeys.count)
        self.localImages = []
        if startIndex >= 0 && startIndex < imageKeys.count {
            self.currentIndex = startIndex
        } else {
            self.currentIndex = 0
        }
        self.initialIndex = self.currentIndex
        super.init(nibName: nil, bundle: nil)
        // 灯箱开场原位缩放（Li 2026-11-18 定）：从被点缩略图位放大到满屏，
        // 无原处／无图／减动效时淡入兜底；关场见 BearyImageViewerReturnAnimator
        //（回到原处动效，缺原处时淡出兜底），不用默认滑入滑出。
        modalPresentationStyle = .fullScreen
        transitioningDelegate = self
    }

    /// 实况入口（旧 init 原样保留，无实况调用方不受影响）。
    /// entryIds 与 imageKeys 等长时按 (entryId, imageKey) 双标识定位，
    /// 否则按 key 单一定位；缺省 nil 时行为与旧版一致。
    convenience init(imageKeys: [String], liveVideos: [String: String]?, startIndex: Int, entryIds: [String?]? = nil) {
        self.init(imageKeys: imageKeys, startIndex: startIndex)
        self.liveVideos = liveVideos
        if let entryIds = entryIds, entryIds.count == imageKeys.count {
            self.imageEntryIds = entryIds
        }
    }

    /// 本地图模式入口（个人页头像/封面）：与服务端 key 模式同一查看器、
    /// 同一淡入淡出转场与捏合/拖动，纯查看、无编辑入口。
    convenience init(images: [UIImage], startIndex: Int) {
        self.init(imageKeys: [], localImages: images, startIndex: startIndex)
    }

    init(imageKeys: [String], localImages: [UIImage], startIndex: Int) {
        self.imageKeys = imageKeys
        self.imageEntryIds = Array(repeating: nil, count: imageKeys.count)
        self.localImages = localImages
        if startIndex >= 0 && startIndex < max(imageKeys.count, localImages.count) {
            self.currentIndex = startIndex
        } else {
            self.currentIndex = 0
        }
        self.initialIndex = self.currentIndex
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        transitioningDelegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func accessibilityPerformEscape() -> Bool {
        guard reviewPhotoChrome != nil else { return super.accessibilityPerformEscape() }
        dismissViewer()
        return true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 灯箱底色 0.92 黑为例外（2026-10-28 定）：透 8% 保留底层上下文，不改纯黑；深色背景纯黑定版不覆盖灯箱。
        // ①-6：view 背景改透明，底色改由最底层遮罩承载——下甩跟手只改
        // 遮罩 opacity（规范 §6 只走 transform/opacity），不再改 backgroundColor；
        // 遮罩 alpha 0.92→0，下甩幅度越大、后面界面渐显越多。
        // 审计原修法只加遮罩、保留 0.92 背景不动，p=1 时会叠成 0.92＋遮罩、
        // 复现不了现行视觉，故不采用。
        view.backgroundColor = .clear
        dismissScrimView.backgroundColor = .black
        dismissScrimView.alpha = 0.92
        dismissScrimView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dismissScrimView)
        placeholderView.backgroundColor = BearyColors.bg
        placeholderView.translatesAutoresizingMaskIntoConstraints = false
        placeholderView.isHidden = true
        view.addSubview(placeholderView)
        imageView.contentMode = .scaleAspectFit
        imageView.accessibilityIgnoresInvertColors = true
        imageView.backgroundColor = .clear
        imageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(imageView)
        neighborImageView.contentMode = .scaleAspectFit
        neighborImageView.accessibilityIgnoresInvertColors = true
        tiledImageView.accessibilityIgnoresInvertColors = true
        neighborImageView.backgroundColor = .clear
        neighborImageView.translatesAutoresizingMaskIntoConstraints = false
        neighborImageView.isHidden = true
        view.addSubview(neighborImageView)
        tiledImageView.translatesAutoresizingMaskIntoConstraints = false
        tiledImageView.isHidden = true
        view.addSubview(tiledImageView)
        // HDR 上屏（与 bearySetImage 同口径）：iOS 17+ 须显式开 .high，灯箱大图才真亮起来；
        // SDR 内容开 .high 与不开视觉一致（WWDC 2023）。
        if #available(iOS 17.0, *) {
            imageView.preferredImageDynamicRange = .high
            neighborImageView.preferredImageDynamicRange = .high
        }
        // 实况覆盖层：与 imageView 同框、随 applyTransform 同步缩放平移；
        // 平时隐藏（原静态图可见），实况就绪后显现，长按播实况。
        // 点进灯箱后的自动播放带声（2026-12-22 Li 定）；没点开时默认静音。
        let liveOverlay = BearyLivePhotoView(contentMode: .aspectFit, autoplayWithSound: true)
        view.addSubview(liveOverlay)
        self.liveOverlay = liveOverlay
        loadingSpinner.tintColor = .white
        view.addSubview(loadingSpinner)
        retryButton.setTitle(NSLocalizedString("image_viewer.load_failed", comment: ""), for: .normal)
        retryButton.setTitleColor(.white, for: .normal)
        retryButton.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        retryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        // 失败重试现为真实 UIButton：VoiceOver 双击即触发 .touchUpInside，
        // 不再只靠 .button 读法（纯 UILabel 时双击走 accessibilityActivate，
        // 未实现即无动作，也不会转发给舞台点按手势）；关闭钮为纯图标钮，补“返回”读法
        //（Li 2026-11-23 定：灯箱关闭改左上角返回箭头，见 closeButton 处）。
        // 文案／字号／颜色／位置一字不动，只换承载控件。
        retryButton.isAccessibilityElement = true
        retryButton.accessibilityLabel = NSLocalizedString("detail.image_load_failed_retry_accessibility", comment: "")
        retryButton.accessibilityTraits = .button
        retryButton.titleLabel?.textAlignment = .center
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.isHidden = true
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        retryButton.bearyAddPressFeedback()
        view.addSubview(retryButton)
        counterLabel.textColor = .white
        // ①-10：会变的序号走等宽数字（规范 §11 tabularDigitsFont，现成入口，14 不变）。
        counterLabel.font = BearyDynamicType.tabularDigitsFont(ofSize: 14)
        counterLabel.adjustsFontForContentSizeCategory = true
        counterLabel.textAlignment = .center
        counterLabel.translatesAutoresizingMaskIntoConstraints = false
        counterLabel.isAccessibilityElement = true
        counterLabel.onIncrement = { [weak self] in
            guard let self = self, self.imageKeys.count > 1 else { return false }
            self.navigate(direction: 1)
            return true
        }
        counterLabel.onDecrement = { [weak self] in
            guard let self = self, self.imageKeys.count > 1 else { return false }
            self.navigate(direction: -1)
            return true
        }
        view.addSubview(counterLabel)
        // C1：边缘加载提示（计数下方）：翻到已加载末尾、还有后续页时显
        //「正在加载更多照片」，失败时切失败文案；平时隐藏。
        loadMoreSpinner.translatesAutoresizingMaskIntoConstraints = false
        loadMoreSpinner.color = .white
        loadMoreLabel.translatesAutoresizingMaskIntoConstraints = false
        loadMoreLabel.font = BearyDynamicType.secondaryFont()
        loadMoreLabel.adjustsFontForContentSizeCategory = true
        loadMoreLabel.textColor = UIColor(white: 1, alpha: 0.75)
        loadMoreStack.translatesAutoresizingMaskIntoConstraints = false
        loadMoreStack.axis = .horizontal
        loadMoreStack.alignment = .center
        loadMoreStack.spacing = 6
        loadMoreStack.isHidden = true
        loadMoreStack.addArrangedSubview(loadMoreSpinner)
        loadMoreStack.addArrangedSubview(loadMoreLabel)
        view.addSubview(loadMoreStack)
        // 批 C：照片页灯箱可能一次带几十张图，圆点全画会溢出屏宽——
        // 超 20 张时只留顶部计数“n / N”，圆点隐藏（旧单篇灯箱 ≤9 张不受影响）。
        if hasViewEntry {
            view.addSubview(viewEntryButton)
        }
        if onCropAtIndex != nil {
            view.addSubview(cropButton)
        }
        // 底部圆点指示器（网页 .lb-dots 口径）：bottom safe+24、gap 8、圆点 6、非当前白 35%、当前白；仅多图显示。
        dotsStack.axis = .horizontal
        dotsStack.spacing = BearySpace.sm
        dotsStack.alignment = .center
        dotsStack.translatesAutoresizingMaskIntoConstraints = false
        rebuildDots()
        view.addSubview(dotsStack)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        // Li 2026-11-23 定（第三批第 46 题）：灯箱是全屏页，关闭走全屏口径——
        // 左上角返回箭头（icon_back 24pt；资产缺失时文字“返回”兜底）。
        // 2026-12-11 改返回玻璃圆：工厂关闭钮同款玻璃、尺寸 32 放大到 40。
        if let backImage = BearyIconImages.image(named: "icon_back", pointSize: 24) {
            closeButton.setImage(backImage, for: .normal)
        } else {
            // I14：资产缺失时补文字回退，不留空白热区。
            closeButton.setTitle(NSLocalizedString("topbar.back", comment: ""), for: .normal)
            closeButton.setTitleColor(BearyColors.ink, for: .normal)
            closeButton.titleLabel?.font = BearyDynamicType.secondaryFont()
            closeButton.titleLabel?.adjustsFontForContentSizeCategory = true
        }
        closeButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()
        view.addSubview(closeButton)
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(stageTapped(_:)))
        singleTap.numberOfTapsRequired = 1
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(stageDoubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        // 单击判定窗自管 0.19s（系统 require(toFail:) 约 0.3s+，
        // 上下栏切换显迟钝）：单击先挂起、双击到达即取消。
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinchChanged(_:)))
        pinch.delegate = self
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panChanged(_:)))
        pan.delegate = self
        panGesture = pan
        let livePress = UILongPressGestureRecognizer(target: self, action: #selector(liveLongPressed(_:)))
        livePress.minimumPressDuration = 0.4
        livePress.delegate = self
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(livePress)
        let paper = reviewPhotoRead != nil && profilePages != nil && hasViewEntry
        if paper {
            reviewPhotoChrome = BearyReviewPhotoChrome(self, canvas: view)
        }
        NSLayoutConstraint.activate([
            dismissScrimView.topAnchor.constraint(equalTo: view.topAnchor),
            dismissScrimView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            dismissScrimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dismissScrimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            placeholderView.topAnchor.constraint(equalTo: view.topAnchor),
            placeholderView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            placeholderView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            placeholderView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: view.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            neighborImageView.topAnchor.constraint(equalTo: view.topAnchor),
            neighborImageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            neighborImageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            neighborImageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tiledImageView.topAnchor.constraint(equalTo: view.topAnchor),
            tiledImageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tiledImageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tiledImageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            liveOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            liveOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            liveOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            liveOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            loadingSpinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingSpinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            retryButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            // 图片加载失败重试态坐上三分之一（整页失败态口径）。
            BearyStateView.upperThirdCenterYConstraint(for: retryButton, in: view),
            counterLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            counterLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            // 32 清单第 17 项：计数跟随放大后不得压到左上返回钮之下（文案短，平时不触发；极端字号下宁可截尾不断钮）。
            paper
                ? counterLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: BearySpace.sm * -1)
                : counterLabel.leadingAnchor.constraint(greaterThanOrEqualTo: closeButton.trailingAnchor, constant: BearySpace.sm),
            counterLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.lg),
            loadMoreStack.topAnchor.constraint(equalTo: counterLabel.bottomAnchor, constant: 8),
            loadMoreStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            dotsStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
            dotsStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            paper
                ? closeButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg)
                : closeButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            closeButton.widthAnchor.constraint(equalToConstant: paper ? 44 : 40),
            closeButton.heightAnchor.constraint(equalToConstant: paper ? 44 : 40),
        ])
        if hasViewEntry {
            // 审计 8 第 7 项：「查看日记」钮始终锚定同一个安全区位置——
            // 底部安全区上 46pt（= 圆点区 24pt + 圆点高 6pt + 间距 16pt，
            // 即圆点显示时钮所在的位置）。圆点占独立位置（底部安全区上
            // 24pt），超 20 张时只隐藏圆点，不再切钮的约束——此前两套
            // 约束正好相差 22pt，追加照片越过 20 张时钮会突然下移。
            NSLayoutConstraint.activate([
                viewEntryButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: paper ? -BearySpace.md : -46),
                viewEntryButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                viewEntryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: paper ? 44 : 36),
            ])
        }
        if onCropAtIndex != nil {
            // 与「查看日记」钮同一锚点（底部安全区上 46、居中）；
            // 两钮不会同现（照片页走查看日记、编辑器走裁剪）。
            NSLayoutConstraint.activate([
                cropButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -46),
                cropButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                cropButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            ])
        }
        updateCounter()
        loadCurrent()
        updateViewEntryAvailability()
        maybeRequestMorePages()
    }

    /// 审计 15 项第 15 项：深浅切换时若正处加载占位，前景色跟随重算。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            updateLoadingSpinner()
        }
    }

    /// 无障碍：打开首焦点只发一次——多图落到计数（读“第 N 张，共 M 张”），
    /// 单图落到关闭钮。未开 VoiceOver 时 post 为空操作。
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 灯箱圈上屏重加：viewDidLoad 里 loadCurrent 调 startSpinning 时，
        // view 还没被转场挂进容器（转场先取 view 再 addSubview），动画加在
        // 未上屏的图层上不转；且 spinning 已置真，后续 updateLoadingSpinner
        // 会被 startSpinning 首行 guard 挡回、动画补不上。上屏后先停再重算，
        // 强制重加一次；图已到／失败时重算走停分支，无视觉变化。
        loadingSpinner.stopSpinning()
        updateLoadingSpinner()
        maybeUpgradeBaseResolutionForLayout()
        guard !didPostViewerOpenFocus else { return }
        didPostViewerOpenFocus = true
        let target: UIView = imageKeys.count > 1 ? counterLabel : closeButton
        DispatchQueue.main.async { [weak self] in
            guard self != nil else { return }
            UIAccessibility.post(notification: .layoutChanged, argument: target)
        }
    }

    /// 旋转中途重算：拖动过程中旋转屏幕时，相邻图按新宽度重贴边（只动相邻图
    /// 位置，不动当前图）；仅手指仍在拖动时重算——回弹/翻页动画中的 transform
    /// 由动画自身驱动，不干扰；未拖动时相邻图隐藏，本分支自然跳过。
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let reviewPhotoChrome, reviewLastSize != view.bounds.size {
            reviewLastSize = view.bounds.size
            reviewPhotoChrome.update()
        }
        maybeUpgradeBaseResolutionForLayout()
        guard scale == 1, neighborIndex != nil, neighborImageView.isHidden == false,
              let pan = panGesture, pan.state == .began || pan.state == .changed else { return }
        let w = pageWidthValue()
        neighborImageView.transform = CGAffineTransform(translationX: tx + CGFloat(neighborDirection) * w, y: 0)
    }
}
