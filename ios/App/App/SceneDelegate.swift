import UIKit
import GoogleSignIn
import Lottie
import UserNotifications

// ===== 外观手动切换（审计 N3）：主题档位 → window.overrideUserInterfaceStyle =====
// 存档键 beary_theme_mode，值 system/light/dark；未知值按 system（跟随系统）处理。
private func bearyUserInterfaceStyle(forThemeMode mode: String) -> UIUserInterfaceStyle {
    switch mode {
    case "light": return .light
    case "dark": return .dark
    default: return .unspecified
    }
}

class SceneDelegate: UIResponder, UIWindowSceneDelegate, UNUserNotificationCenterDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        // 前台通知横幅：未设 UNUserNotificationCenter delegate 时，iOS 对前台本地通知
        // 静默投递（无横幅、无声音），开发者模式的通知测试与 21:00 写日记提醒在用 App 时
        // 都看不到。SceneDelegate 随场景存活，直接作 delegate；只管展示方式，不动排程与权限。
        UNUserNotificationCenter.current().delegate = self
        // 远程推送（2026-11-25，私信）：授权已给时注册取 device token；
        // 未授权时不弹框，等现有本地通知流程授权后再补注册（见 BearyPushNotifications）。
        BearyPushNotifications.shared.registerIfAuthorized()
        // 离线 outbox（审阅 #3）：冷启动起连接监控，离线→在线自动补发排队意图。
        BearyOfflineOutbox.start()
        // 主屏幕小组件：冷启动起订阅同步完成通知，快照写盘只走这三处刷新点
        // （另两处：回前台 sceneDidBecomeActive、/me 回包 onUserChanged）。
        BearyWidgetSnapshotWriter.startObserving()
        // 临时诊断（81 包，定根因后删除）：冷启动先记一行 launch，供下次启动判断上次是否卡在打开流程。
        DiagFile.mark("launch")
        // 反馈日志：生命周期只记固定事件名（不含任何用户内容）。
        BearyAppLog.event("app launch")
        // iCity §12：App 启动记 app_open 事件（fire-and-forget，失败不阻塞、不 toast）。
        BearyAPI.shared.sendEvent(eventType: "app_open")
        // 登出队列补发（数据同步审阅 #8）：上次登出未落定的，下次启动补发。
        BearyLogoutQueue.flush()
        guard let windowScene = scene as? UIWindowScene else { return }

        window = UIWindow(windowScene: windowScene)
        // 外观手动切换（审计 N3）：建窗时读存档主题应用一次（未存档按 system 跟随系统）。
        window?.overrideUserInterfaceStyle = bearyUserInterfaceStyle(forThemeMode: UserDefaults.standard.string(forKey: BearyTheme.defaultsKey) ?? "system")
        // 顶栏玻璃底色兜底：窗口底色与容器 view 同为 BearyColors.bg（动态色，深浅自动跟随），
        // 避免顶栏玻璃透出未设底色的空窗口（见 viewDidLoad 注释，此为本轮灰顶栏的根因）。
        window?.backgroundColor = BearyColors.bg
        // 截图测试种子准备（仅 -BearyScreenshotPage 启动参数在位时生效）：
        // 必须在建窗／容器 viewDidLoad 之前立种子会话——各页首载在 viewDidLoad
        // 里按 currentUser 定桶，种子晚到一步首载就按游客走了，之后 /me 成功
        // 也不重载（见 BearyScreenshotSeed.prepareIfNeeded）；导航仍在建窗后
        // 由 applyIfNeeded 负责。无参数时 prepareIfNeeded 直接返回，生产不动。
        BearyScreenshotSeed.prepareIfNeeded()
        window?.rootViewController = BearyChromeViewController()
        window?.makeKeyAndVisible()
        // 截图测试种子（仅 -BearyScreenshotPage 启动参数在位时生效）：
        // 离线种子数据＋测试导航；无参数时生产行为一字不动。
        if let chrome = window?.rootViewController as? BearyChromeViewController {
            BearyScreenshotSeed.applyIfNeeded(chrome: chrome)
        }
        // 在途删除续传（数据同步审阅 #7）：上次确认删除后被杀／断网未落定
        // 的，启动时重发 DELETE（404/409 算成功）；清理走 Chrome 的
        // cleanupResumedDelete（本方法是 SceneDelegate 的，清理 helper
        // 在 Chrome 上，须经 rootViewController 取）。
        if let chrome = window?.rootViewController as? BearyChromeViewController {
            BearyPendingDelete.resume(cleanup: { [weak chrome] entryId in
                guard let chrome = chrome else { return }
                chrome.cleanupResumedDelete(entryId: entryId)
            })
        }
        // 内购交易监听（2026-11-25）：冷启动挂一次，处理订阅续订与
        // 购买中途崩溃后未完成交易的重投递（验单＋finish）；只认三件 Plus 商品。
        BearyPlusStore.shared.startObservingTransactions()
        // 冷启动生物识别锁（2026-10-31）：开关开着时在建窗后立即挂窗口级锁屏，
        // 同 runloop 内盖住首帧内容；解锁后补跑被推迟的 veil 起播（见容器）。
        if let chrome = window?.rootViewController as? BearyChromeViewController, let window = window {
            BearyAppLockManager.shared.onUnlocked = { [weak chrome] in chrome?.startDeferredLaunchVeil() }
            BearyAppLockManager.shared.installColdLockIfNeeded(on: window)
        }
        // 语言切换（2026-11-19 七组版）：启动时装一次 Bundle 覆盖（上次切过
        // 中国大陆后重开也要生效）；语言子页切档发广播后重建根界面，使走
        // Bundle 的文案刷新。不重跑冷启动锁与 deep link（锁只冷启动一次，
        // deep link 只认启动意图）；旧根的通知订阅随旧根释放而失效
        // （block 订阅捕 weak self，iOS 9 起 selector 订阅自动注销）。
        // 注意：目前 App 文案全是硬编码中文、无 .xcstrings/.lproj，重建后
        // 界面文案暂无可见变化（只对走 Bundle 的第三方文案生效）；完整切换
        // 须先做全站文案抽取迁移，那是另一个项目，见 PR 正文。
        BearyAppLanguage.installBundleOverrideIfNeeded()
        NotificationCenter.default.addObserver(forName: BearyAppLanguage.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, let window = self.window else { return }
            // Y6：换根会同步释放正在编辑的编辑器——先冲刷待保存草稿（400ms
            // 防抖窗口内的输入否则会丢），再换根。写盘已入队
            // BearyDraftStore.ioQueue，调完即可换根，不必等回调。
            if let chrome = window.rootViewController as? BearyChromeViewController,
               let composer = chrome.presentedComposer() {
                composer.flushDraftBeforeLanguageChange()
            }
            window.rootViewController = BearyChromeViewController()
            window.makeKeyAndVisible()
        }
        // 审计 4 冷启动：建窗后立即补读 connectionOptions，走与 openURLContexts /
        // continue userActivity 同一条 handleDeepLink 链路（SceneDelegate 下方两方法），
        // 不另起解析。urlContexts 命中后不再走 userActivities（两者互斥的同一启动意图）。
        if let chrome = window?.rootViewController as? BearyChromeViewController {
            var coldHandled = false
            for context in connectionOptions.urlContexts {
                if chrome.handleDeepLink(url: context.url) { coldHandled = true }
            }
            if !coldHandled {
                for activity in connectionOptions.userActivities {
                    if let url = activity.webpageURL, chrome.handleDeepLink(url: url) { break }
                }
            }
        }
        // 远程推送（2026-11-28，登记失步修）：冷启动必重报一次当前 token。
        // 此时 chrome 已建窗（viewDidLoad 里 restoreCachedUserFromVault 已立
        // currentUser、token 上次运行已存 UserDefaults），服务端删行后也能
        // 报回去；token 还没到／账号还没恢复时由 didRegister 与
        // onUserChanged 的 forceSyncToken 兜底。
        BearyPushNotifications.shared.forceSyncToken()
    }

    // UNUserNotificationCenterDelegate：前台收到本地通知时也显示横幅并播提示音
    //（默认不设 delegate 时前台静默投递）。不按类别过滤、不改 badge；点按见下方 didReceive 转发。
    // 远端私信推送同口径：前台也显示横幅＋提示音（与本地通知一致）。
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    // UNUserNotificationCenterDelegate：点按本地通知的路由（第 25 轮 60）。
    // 落点逻辑在 BearyLocalNotifications（userInfo 带 kind＋账号＋目标 id），这里只转发；
    // 前台横幅仍由上面的 willPresent 负责。
    // 远端私信推送先判（userInfo 带 aps＋type=dm）：账号校验后进对应会话，不走本地路由。
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        if let remoteDM = BearyPushNotifications.remoteDM(from: response.notification),
           let peer = BearyPushNotifications.peer(for: remoteDM) {
            defer { completionHandler() }
            DispatchQueue.main.async { [weak self] in
                guard let chrome = self?.window?.rootViewController as? BearyChromeViewController else { return }
                chrome.presentDMChat(peer: peer)
            }
            return
        }
        BearyLocalNotifications.shared.userNotificationCenter(center, didReceive: response, withCompletionHandler: completionHandler)
    }

    // 反馈日志：前后台切换只记固定事件名（不含任何用户内容）。
    func sceneDidBecomeActive(_ scene: UIScene) {
        BearyAppLog.event("app foreground")
        // 主屏幕小组件：回前台重算快照（登录／切号／买 Plus／写完日记回来都经此刷新）。
        BearyWidgetSnapshotWriter.refresh()
        // 远程推送（2026-11-25，私信）：回前台时补注册（用户在引导页／首篇提示里
        // 刚授权后即生效）并补报 token（登录态在前台变化后也经此补齐）。
        BearyPushNotifications.shared.registerIfAuthorized()
        BearyPushNotifications.shared.syncTokenIfNeeded()
        // 门槛 4：首启不再问通知权限；写完第一篇日记后由 onPublished 接线问。
        // 隐私遮罩卡住修法：只在 willEnterForeground 撤遮罩不够——下拉通知中心/
        // 控制中心、系统权限弹框等只走 resignActive → becomeActive，根本不进后台，
        // willEnterForeground 不触发，resignActive 时盖上的遮罩就永远撤不掉
        // （遮罩拦截触摸，App 看似卡死在遮罩态）。回到 active 即撤遮罩：
        // 真进后台再回来时 willEnterForeground 已先撤过，此处是幂等空操作；
        // resignActive 时的盖遮罩不动，切换器快照保护不受影响。
        BearyAppLockManager.shared.removeShield()
    }

    func sceneWillResignActive(_ scene: UIScene) {
        BearyAppLog.event("app background")
        // 隐私遮罩（2026-10-31，独立于锁开关）：切后台的最早信号即盖遮罩，
        // 确保切换器快照拍到的是遮罩而不是上一屏内容。
        if let window = window {
            BearyAppLockManager.shared.installShield(on: window)
        }
        // R14 P1-7：切后台的最早信号即补存草稿——400ms 防抖窗口内刚打的字
        // 尚未落盘，计时器在后台不会触发；此处立即拍快照交后台写队列。
        // 只是短暂打断（通知中心/控制中心/来电横幅）时补存也是幂等重写，
        // 无副作用；随后真进后台时 sceneDidEnterBackground 再补一次（无
        // 待保存内容时即同步返回，不重复写）。
        flushComposerDraftForBackground()
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        // Google 登录（2026-11-20）：OAuth 回调先交给 GoogleSignIn SDK 解析；
        // 未配置真实 client ID（占位）时不碰 SDK，直接走深链。
        let deepLinkURLs = URLContexts.compactMap { context -> URL? in
            if BearyGoogleSignIn.isConfigured && GIDSignIn.sharedInstance.handle(context.url) { return nil }
            return context.url
        }
        // F4：先走原生深链解析，命中则经容器 navigator 打开；未命中直接丢弃
        if let chrome = window?.rootViewController as? BearyChromeViewController {
            var handledAny = false
            for url in deepLinkURLs {
                if chrome.handleDeepLink(url: url) { handledAny = true }
            }
            if handledAny { return }
        }
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        if let url = userActivity.webpageURL,
           let chrome = window?.rootViewController as? BearyChromeViewController,
           chrome.handleDeepLink(url: url) {
            return
        }
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        // 遮罩幂等补位：若 resignActive 路径被系统打断未盖上，此处再盖一次。
        if let window = window {
            BearyAppLockManager.shared.installShield(on: window)
        }
        // R14 P1-7：进后台再补存一次（resignActive 已补过时无待保存内容，
        // 即同步返回；若 resignActive 被打断没跑到，此处兜底）。
        flushComposerDraftForBackground()
    }

    /// R14 P1-7：退后台补存草稿的后台任务。写盘在 BearyDraftStore.ioQueue
    /// 上进行，切后台后无后台任务会被挂起；任务只保这一笔补存，过期
    /// handler 与完成回调都收尾（计数归零才 end，resignActive 与
    /// didEnterBackground 两次补存重叠时不提前收）。
    private var composerDraftFlushTask: UIBackgroundTaskIdentifier = .invalid
    private var composerDraftFlushOutstanding = 0

    /// R14 P1-7：沿 presented 链找正在写的编辑器（编辑器从 chrome 或详情
    /// nav 上 present；其上若有 alert/sheet 也能找到，链上逐个比对）。
    private func findPresentedComposer() -> BearyComposerViewController? {
        var current = window?.rootViewController
        while let vc = current {
            if let composer = vc as? BearyComposerViewController { return composer }
            current = vc.presentedViewController
        }
        return nil
    }

    /// R14 P1-7：退后台补存入口。无编辑器在栈上时直接返回；有未保存内容
    /// 时持一个后台任务等补存完成回调，过期则由 handler 收尾。
    private func flushComposerDraftForBackground() {
        guard let composer = findPresentedComposer() else { return }
        composerDraftFlushOutstanding += 1
        if composerDraftFlushTask == .invalid {
            composerDraftFlushTask = UIApplication.shared.beginBackgroundTask { [weak self] in
                self?.endComposerDraftFlushTask()
            }
        }
        composer.flushPendingDraftSaveForBackground { [weak self] in
            DispatchQueue.main.async { [weak self] in self?.noteComposerDraftFlushFinished() }
        }
    }

    private func noteComposerDraftFlushFinished() {
        composerDraftFlushOutstanding = max(0, composerDraftFlushOutstanding - 1)
        if composerDraftFlushOutstanding == 0 { endComposerDraftFlushTask() }
    }

    private func endComposerDraftFlushTask() {
        guard composerDraftFlushTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(composerDraftFlushTask)
        composerDraftFlushTask = .invalid
        composerDraftFlushOutstanding = 0
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        // 本地通知：回前台按最新本地数据 + 开关重算待发送（5 分钟内只刷一次）。
        BearyLocalNotifications.shared.refreshAll()
        // 遮罩回前台无验证直接撤掉（回前台不锁的口径不变）。
        BearyAppLockManager.shared.removeShield()
        // fixall-sync 5-27 集成接线：被守卫挡下的同步在回前台时重跑（内部去重已覆盖已同步/在途）。
        BearyEntrySync.shared.kickForCurrentUser()
        // 离线 outbox（审阅 #3）：回前台补发排队意图（在线变化已自动补发，
        // 这里兜底监控首报未到、或补发中途又断网的队）。
        BearyOfflineOutbox.flush()
        // 在途删除续传（数据同步审阅 #7）：回前台再续一次未落定的删除
        //（启动时会话未就绪会跳过；链内有在途守门，不会重发）。
        if let chrome = window?.rootViewController as? BearyChromeViewController {
            BearyPendingDelete.resume(cleanup: { [weak chrome] entryId in
                guard let chrome = chrome else { return }
                chrome.cleanupResumedDelete(entryId: entryId)
            })
        }
        // 登出队列补发（数据同步审阅 #8）：回前台再续一次未落定的登出。
        BearyLogoutQueue.flush()
    }

    /// 栏显隐查找（#47 修正）：setChromeHidden 在容器 VC 上，不在 SceneDelegate 上；
    /// 这里找 scene delegate，再取其窗口的容器 VC 返回。上一轮把 helper 放进了容器 VC，
    /// 导致旧调用编译报无此成员（#47 根因）。
    static var chrome: BearyChromeViewController? {
        for scene in UIApplication.shared.connectedScenes {
            guard let sd = scene.delegate as? SceneDelegate,
                  let chrome = sd.window?.rootViewController as? BearyChromeViewController else { continue }
            return chrome
        }
        return nil
    }
}

// ===== beary 原生栏：液态玻璃顶栏 + 底栏分段器 + FAB =====
// 栏状态（选中 tab、登录态）由容器本地管理；未读角标在批二接通知接口前保持隐藏。
// iOS 26+ 用官方 UIGlassEffect，低版本自动降级系统毛玻璃；部署目标不用抬。

/// 底栏读屏代理：分段器本身是纯图，VoiceOver 下每段各 exposed 为一个按钮元素，
/// 名为段名（首页/好友/时间线/我的），当前段带 .selected；框与选中态实时取自分段器，
/// 布局变化（旋转/尺寸）不留旧帧。点按代理与点分段器同路（切段走 valueChanged，
/// 点已选段走重拍），分段器本身的视觉、触摸、选中逻辑一字不动。
private final class BottomSegmentAccessibilityElement: UIAccessibilityElement {
    var segmentIndex: Int = 0
    var segmentName: String = ""
    weak var segmentControl: UISegmentedControl?
    var onActivate: ((Int) -> Void)?

    override var accessibilityLabel: String? {
        get { segmentName }
        set { /* 名字由创建方定 */ }
    }

    override var accessibilityTraits: UIAccessibilityTraits {
        get {
            var traits: UIAccessibilityTraits = .button
            if segmentControl?.selectedSegmentIndex == segmentIndex { traits.insert(.selected) }
            return traits
        }
        set {}
    }

    override var accessibilityFrameInContainerSpace: CGRect {
        get {
            guard let seg = segmentControl, seg.bounds.width > 0 else { return .zero }
            let width = seg.bounds.width / 4
            return CGRect(x: CGFloat(segmentIndex) * width, y: 0, width: width, height: seg.bounds.height)
        }
        set {}
    }

    override func accessibilityActivate() -> Bool {
        onActivate?(segmentIndex)
        return true
    }
}

final class BearyChromeViewController: UIViewController {
    private var topGlass: UIVisualEffectView!
    /// 94 包：淡入 + 上移模态过渡共享实例（现仅诊断页用；他人主页/设置页/
    /// 回收站已改走 EdgeDismiss，见 G1；
    /// transitioningDelegate 为弱引用，实例由容器长期持有防提前释放；
    /// 类型写协议，实体类保持文件私有，跨文件只传协议值）。
    let fadeRiseTransitionDelegate: UIViewControllerTransitioningDelegate = BearyFadeRiseTransitioningDelegate()
    /// G1：边缘返回控制器强持有（transitioningDelegate 弱引用，present 期间必须活着；
    /// 每页一个，呈现时新建；关闭后由下次同页呈现覆盖，不主动清）。
    private var settingsEdgeDismiss: BearyEdgeDismissController?
    private var trashEdgeDismiss: BearyEdgeDismissController?
    /// Plus 页 modal 的 EdgeDismiss 强持有（小组件锁态点按经 beary://plus 进页，同款）。
    private var plusPageEdgeDismiss: BearyEdgeDismissController?
    private var editProfileEdgeDismiss: BearyEdgeDismissController?
    private var userProfileEdgeDismiss: BearyEdgeDismissController?
    /// 通知详情页 modal 的 EdgeDismiss 强持有（transitioningDelegate 弱引用，
    /// 不持有则手势与动画代理失效，见 presentNotificationDetail）。
    private var notificationDetailEdgeDismiss: BearyEdgeDismissController?
    /// 信件整页 modal 的 EdgeDismiss 强持有（同口径，见 presentLetterPage）。
    private var letterEdgeDismiss: BearyEdgeDismissController?
    /// 日记详情页 modal 的 EdgeDismiss 强持有（见 presentDetail）。
    private var detailEdgeDismiss: BearyEdgeDismissController?
    /// 注册后资料页 modal 的 EdgeDismiss 强持有（见 presentProfileSetupAfterRegistration）。
    private var profileSetupEdgeDismiss: BearyEdgeDismissController?
    /// 标签聚合页 modal 的 EdgeDismiss 强持有（见 presentTagPage）。
    private var tagPageEdgeDismiss: BearyEdgeDismissController?
    /// 详情只读返回的定位上下文：只记来源列表＋该篇在打开时的视口内位置；
    /// 关闭时仅恢复来源列表，不再向各来源列表广播 scrollToRow(.middle)。
    /// 来源不明（深链/引用卡/通知等）时为 nil，关闭时什么都不做。
    /// T3：搜索亦为来源——从搜索结果进详情，关闭时放回该篇打开时的视口位置。
    /// 搜索与照片墙同样是来源列表：搜索记关键词＋行 id＋视口偏移，
    /// 照片墙记打开详情那张照片的篇 id＋视口偏移（见各页锚点方法）。
    private enum DetailReturnSource { case feed, timeline, profile, tag, search, photos }
    private struct DetailReturnContext {
        let source: DetailReturnSource
        let entryId: String
        let viewportOffset: CGFloat
        /// 搜索来源的关键词：关闭时关键词变了（换词重搜）不恢复旧位置。
        let searchQuery: String?
        /// 显式 init：合成 memberwise init 在本工程工具链下不接受
        /// searchQuery 实参（sideload 报 extra argument），此处明写。
        init(source: DetailReturnSource, entryId: String, viewportOffset: CGFloat, searchQuery: String? = nil) {
            self.source = source
            self.entryId = entryId
            self.viewportOffset = viewportOffset
            self.searchQuery = searchQuery
        }
    }
    private var pendingDetailReturn: DetailReturnContext?
    /// 第七轮审计 01：详情返回锚点的标签页来源——标签 modal 是临时页，
    /// 不进 feed/timeline/profile 三常驻页；打开详情时记下点按时最上层
    /// 那页（嵌套标签页以顶层为准），关闭时只恢复它。
    private weak var detailReturnTagPage: BearyTagEntriesViewController?
    /// 私信聊天页 modal 的 EdgeDismiss 强持有（见 presentDMChat）。
    private var dmChatEdgeDismiss: BearyEdgeDismissController?
    /// 编辑器 modal 的 EdgeDismiss 强持有（见 configureComposerPresentation；
    /// 编辑器取消要先存草稿/清临时文件，不能由手势直接 dismiss，故本页只用
    /// 边缘滑过阈值后走 didTapCancel 的完成模式，见 BearyEdgeDismiss）。
    private var composerEdgeDismiss: BearyEdgeDismissController?
    /// 开发者模式页 modal 的 EdgeDismiss 强持有（见 devBannerEnterTapped；
    /// dev banner 入口直 present，不走 presentSettingsPage）。
    private var developerModeEdgeDismiss: BearyEdgeDismissController?
    /// 截图测试（r6 全页截图）各页 modal 的 EdgeDismiss 强持有：盲盒／
    /// 那年今日／Plus 权益／全量照片／地图／设置子页等没有现成持有位，
    /// 统一放数组里，transitioningDelegate 弱引用才不断。
    private var screenshotEdgeDismissHolders: [BearyEdgeDismissController] = []
    /// 22(b) Plan A：顶栏高恒为安全区顶 + 60，显隐不再塌高（收起态只上移 +
    /// 淡出，见 setHeaderVisible）；页顶约束恒为 view.top，但常量为 -12：
    /// 液态玻璃顶边自带高光恰落在屏幕顶边即用户报的那条白线，顶边推出屏外
    /// 12pt 后高光落在屏外，底边仍为安全区顶 + 60（高同步 +12 补回）。
    /// 顶栏是覆盖层而非把页往下推的栈元素。显隐不再驱动各页 contentInset：
    /// 容器版 applyHeaderTopInsets 只把各页收敛到各自恒定态（首页显示态、他页收起态），
    /// 调用点：viewDidLayoutSubviews 布局纠正与开发者横幅开关；切页时只准备入场页，
    /// 见 applyHeaderTopInsetForPage；各页懒建初值同样走各自恒定态。
    private var headerVisible = true
    private var topHeightConstraint: NSLayoutConstraint?
    /// 开发者模式横幅（2026-11-08 新增）：开着时顶上挂一条 36pt 橙条防忘关；
    /// 顶栏显示时贴顶栏下方（安全区顶 + 108），收起时贴安全区顶；位置跟 headerVisible 走。
    private var devBannerView: UIView?
    private var devBannerTopConstraint: NSLayoutConstraint?
    /// 顶栏玻璃顶边推出屏外的量（见上）：只推顶边，不动 tint、高度内容区与 Plan A 显隐。
    private let topGlassTopOvershoot: CGFloat = 12
    private var topTopConstraint: NSLayoutConstraint?
    private var feedTopConstraint: NSLayoutConstraint?
    private var pageTopConstraints: [ContainerPage: NSLayoutConstraint] = [:]
    /// 底栏：官方分段选择器（BearyHit44SegmentedControl 仅扩热区至 44pt，
    /// 与已拆除的时间线筛选条同款热区扩类；系统自绘玻璃与选中 pill，不再自绘 pill）。
    private var bottomSegmented: BearyHit44SegmentedControl!
    /// 底栏消息角标：消息段图标右上角蓝色数字角标 pill（BearyColors.blue 底、白字
    /// bold 10pt，>99 显示 99+）；同款见会话行未读角标
    ///（BearyDMConversationsViewController 约 765 行）。
    /// 未读总数由消息页快照算（见 BearyMessagesViewController.unreadMessagesCount），
    /// 本处只负责显隐与数字，不记已读。挂在分段器自身名下，随栏同显隐。
    private var messagesBadgeLabel: UILabel?
    /// 角标几何（字号变化时重算，同会话行 updateUnreadBadgeGeometry 口径）。
    private var messagesBadgeHeightConstraint: NSLayoutConstraint?
    private var messagesBadgeMinWidthConstraint: NSLayoutConstraint?
    /// 分段器后方的模糊衬底（Li 2026-10-26：分段器太透，加一层模糊）：
    /// systemMaterial，随深浅自适应；与分段器同中心同尺寸（288×58，见下方约束），
    /// 保证盖住分段器全幅与边缘抗锯齿；永不拦截触摸（isUserInteractionEnabled 恒 false，
    /// 不会吞触摸），藏显与位移只跟 setBarsVisible 走。
    private var bottomBlurView: UIVisualEffectView?
    /// 渐进模糊垫（规范 §6，统一 12pt 带）：仅保留底栏上沿带；本体布局／尺寸一字不动。
    private var bottomFadePad: BearyProgressiveBlurView?
    /// 底栏填色跟滑块实时裁剪（Li 2026-11-28 定按段跟滑块，2026-11-30 22:20 再定
    /// 按滑块边缘实时裁剪）：每段图标画两层——下面描边版（分段器自身常驻）、上面
    /// 填色版（bottomFillOverlays 覆盖层），填色层挂遮罩，只露出滑块内的部分；
    /// 图标一半在滑块内一半在外时只有那一半填色。滑块位置不用私有视图探测：
    /// 分段器四段等宽（apportionsSegmentWidthsByContent=false，栏宽 288 恒定），
    /// 段中心可直接由段号算出；滑块中心在段中心之间插值（点按／程序化切换约
    /// 0.26s、BearyMotion.normal，余弦缓动），手指拖动时直接取手指 x；连续点按
    /// 从当前位置重开插值，不跳回起点。滑块半宽 capsuleHalfWidth 由 Li 22:20
    /// 截图实测：玻璃边缘宽约 93pt（iPhone 17 Pro 3x 截图，滑块停在首页与消息
    /// 之间时左缘 x≈420px、右缘 x≈699px），段宽 72pt，故每侧比段多出约 10.5pt。
    /// capsuleSliderX 为当前滑块中心 x（分段器坐标，nil = 无滑块／四段全描边，
    /// 对应 noSegment）；落稳后与 selectedSegmentIndex 的段中心一致。读屏
    /// .selected 仍以 selectedSegmentIndex 为准，不跟滑块走（见
    /// BottomSegmentAccessibilityElement）。
    private var capsuleSliderX: CGFloat? = 36
    private var capsuleAnimFromX: CGFloat = 36
    private var capsuleAnimTo: Int = 0
    private var capsuleAnimStart: CFTimeInterval = 0
    private var capsuleDisplayLink: CADisplayLink?
    /// 底栏四段填色覆盖层（index = 段号）：填色版图标，24×24，挂在分段器名下、
    /// 盖在各段描边图标正上方（与角标同款挂法，随栏同显隐、同位移，不拦截触摸）；
    /// 每层挂一个矩形遮罩，遮罩框 = 滑块矩形与该段图标框的交集，随滑块实时更新。
    /// 遮罩只裁横向：滑块高约 62pt、图标高 24pt，滑块纵向全盖图标，图标带内滑块
    /// 边缘近乎竖直（实测图标带内左缘 x 420→423、右缘 697→699，变化 <1pt）。
    private var bottomFillOverlays: [UIImageView] = []
    /// 系统玻璃滑块半宽（见上，实测 93pt / 2）。系统指示器几何若变，只改这一处。
    private let capsuleHalfWidth: CGFloat = 46.5
    /// 底栏四段图标名（描边版／填色版一一对应，顺序：时间线、首页、消息、我的）。
    /// 填色版是线条本身颜色的黑色剪影 template 图（tint 跟随主题：浅色黑、深色白），
    /// 外轮廓与描边版一致（首页门洞留空、我的身体涂满；时间线是折线加圆点、
    /// 无封闭面可填，填色即加粗）。
    private let tabOutlineIcons: [(String, String)] = [
        ("IconTimeline", "icon_calendar"),
        ("IconHome", "icon_home"),
        ("icon_comment", "icon_comment"),
        ("IconUser", "icon_user"),
    ]
    private let tabFilledIcons: [String] = [
        "IconTimelineFilled", "IconHomeFilled", "icon_comment_filled", "icon_user_filled",
    ]
    /// 同 tab 连点刷新：上一拍重拍的页、时间、上一拍是否只回了顶（未刷新）。
    /// 第二下在 0.35s 内点同 tab 时直接刷新，不等回顶动画走完（见 retapCurrentPage）。
    private var lastRetapPage: ContainerPage?
    private var lastRetapTime = Date.distantPast
    private var lastRetapDidScrollToTop = false
    private var fabButton: UIButton!
    /// FAB 容器（阴影载体 + 实色圆钮本体 + 按钮三层；拖动时容器只平移跟手指，
    /// 形变改本体与阴影自身的 transform（扫 bug 第 5 项，替代原尺寸约束形变）。
    /// 视觉清单第 12 项：FAB 不再用系统材质，本体为实色橙（点亮色值不动）；
    /// 实色体跟 transform 不存在玻璃模糊层跟不上的旧问题（见 fabLongPressed 注释）。
    private var fabContainerView: UIView?
    /// FAB 实色圆钮本体与阴影载体（拖动变形对象：自身 transform 拉伸 + 自转；尺寸约束恒 54×54 不动）。
    private var fabBodyView: UIView?
    private var fabShadowView: UIView?
    private var fabBodyWidthConstraint: NSLayoutConstraint?
    private var fabBodyHeightConstraint: NSLayoutConstraint?
    private var fabShadowWidthConstraint: NSLayoutConstraint?
    private var fabShadowHeightConstraint: NSLayoutConstraint?
    /// FAB 长按拖动锚点（长按落点，view 坐标）；nil = 未在拖动。
    private var fabDragAnchor: CGPoint?
    private var fabDragging = false
    /// FAB 本次触摸是否真的拖动过（.changed 里位移 > 8pt 才置真）：点按优先的判据。
    /// 长按识别会取消按钮触摸，慢按（>0.25s 不动）时 touchUpInside 永不触发，
    /// 故慢按的开编辑器走手势 .ended 补开；拖过的松手不补开。
    private var fabDraggedThisTouch = false
    private var fabPressedState = false
    private var loginButton: UIButton!
    private var giftButton: UIButton!
    /// 顶栏搜索钮（buildChrome 内建；游客态隐藏，见 applyLoginState）。
    private var searchButton: UIButton!
    /// 顶栏右侧操作组（登录／礼物／搜索，间距 8）：礼物藏时 UIStackView 仍保留其两侧
    /// 各 8pt 间距，登录→搜索会变成 16pt；syncActionsStackSpacing 在礼物显隐翻转时
    /// 把登录后的间距改 0（0＋8＝8）、显时恢复 8。
    private var topActionsStack: UIStackView?
    /// 顶栏 logo 钮（buildChrome 内建，veil 揭开时自身淡入）。
    private var topLogoButton: UIButton?
    /// 文字启动图 veil（v3 接线，取代旧熊图 veil）：系统 LaunchScreen.storyboard
    /// 本身已是纯色空白（文件保留、无熊无字，见 Base.lproj/LaunchScreen.storyboard），
    /// 侧载覆盖安装时 iOS 常缓存旧启动图、且冷启动快时一闪而过，App 内 veil 作保底：
    /// 冷启动首帧必见品牌画面。veil 里只留文字动画，不再并存熊图。
    /// 标语 `Keep your days here.`（K 大写、其余小写、句末句号；Leave 版已否决）。
    /// 资产：LottieSlogan/keep_v3_light.json（浅）/ keep_v3_dark.json（深），30fps、
    /// 89 帧约 2.97s（入场 0–47、停留 48–59、退场 60–88，末两帧空白）；
    /// 减动效与 Lottie 加载失败时用同目录 keep_v3_hold_light/dark.png（停留帧 53 的渲染，
    /// 绝不用末帧 89——末帧是空白）。中文手绘 v3 仅设计稿、未转 Lottie，本批不接。
    /// 时序：Lottie 播完 → veil 原地淡出 0.38s 露主页（同时顶栏 logo 淡入、首屏卡片
    /// 上滑＋淡入错峰）；减动效下静态直出。只冷启动播一次，热启动不播。
    private var launchVeilView: UIView?
    private var launchVeilSloganView: UIView?
    private var launchVeilSloganAnimation: LottieAnimationView?
    private var launchVeilPlayed = false
    private var launchVeilDeferredAfterUnlock = false
    /// 冷启动锁推迟 veil 的标记：锁着时 viewDidAppear 已跑过但 veil 不起播，
    /// 解锁后由 startDeferredLaunchVeil 补跑一次（锁屏本身已盖住内容，veil
    /// 不会成为透出内容的口子；若锁着时 veil 被 10 秒兜底清掉，补跑守卫会
    /// 因 veil 已空而 no-op，解锁后直接露主页，同样不透内容）。
    /// 107 修复：veil 揭开进行中标记——起播完成回调与起播相对兜底可能同时
    /// 到达，reveal 只跑一次（否则淡出重播、首屏卡片二次错峰）。
    private var launchVeilRevealing = false
    /// 107 修复：起播相对兜底（run 里按动画时长建，见 runLaunchVeilIfNeeded）。
    private var launchVeilPlayTimeout: DispatchWorkItem?
    /// 107 修复：最后一道兜底（install 里建，仅 viewDidAppear 始终没来时清 veil）。
    private var launchVeilLastResort: DispatchWorkItem?
    /// 好友第一期·首页切换钉顶栏（Li 2026-11-01 定）：广场 / 正在关注分段，
    /// 放在顶栏玻璃内、logo 行下方 8pt、高 32，随顶栏显隐走（不随列表滚动）。
    /// 控件归容器所有，点按转发给首页 FeedVC 的 feedSegmentChanged；
    /// FeedVC 的段重置经本控件同步选中态。
    /// 热区：实体为 BearyHit44SegmentedControl（与底栏同款热区扩类），
    /// 视觉高仍 32 不动，仅 point(inside:) 把有效点击高扩到 44；对外类型
    /// 保持 UISegmentedControl? 不变，FeedVC 的同步选中态调用一字不动。
    var homeSegmentControl: UISegmentedControl?
    // 批一：原生页切换状态。currentPage 为 nil 表示尚未显示任何页（启动时 showPage(.home) 亮原生列表）。
    private enum ContainerPage {
        case timeline, home, notif, me, search, user
        /// 好友第一期：底栏第四段（互关列表，tab）；会话列表（私信，非 tab 页，
        /// 由好友列表页顶栏进入、返回回好友段）。
        case friends, conversations
        /// 消息页（Li 2026-11-03 定）：底栏“消息”段的根页——通知＋私信同页两组；
        /// 好友列表页仍保留，由消息页顶栏用户列表钮进入。
        case messages
    }
    private var currentPage: ContainerPage?
    private var placeholderVCs: [ContainerPage: UIViewController] = [:]
    // 原生首页：常驻子 VC，hide/show 切换以保留滚动位置
    private var feedVC: BearyFeedViewController?
    // 一次性补齐：新页常驻 VC 与桌面式列约束（宽 ≥821 时内容列 600 居中，与 Feed 同口径）。
    private var notifVC: BearyNotificationsViewController?
    private var timelineVC: BearyTimelineViewController?
    private var profileVC: BearyProfileViewController?
    private var userVC: BearyProfileViewController?
    private var searchVC: BearySearchViewController?
    /// 好友第一期：底栏第四段常驻页（互关列表）与会话列表页（私信）。
    private var friendsVC: BearyFriendsViewController?
    private var conversationsVC: BearyDMConversationsViewController?
    /// 消息页常驻页（底栏“消息”段根页，见 ensureMessagesVC）。
    private var messagesVC: BearyMessagesViewController?
    /// 好友页是否从消息页用户列表钮进来（进好友页时消费一次）：
    /// 只有这条路才显返回钮；底栏直点好友段不显。
    private var friendsOpenedFromMessages = false
    private var profileGated = false
    /// 账号隔离 2 号：我页建造时绑定的账号 id（ensureProfileVC 写入）。
    /// onUserChanged 以它为准判定是否重建，不再只看 gated 态与当前页。
    private var profileBuiltForUserId: Int?
    /// 礼物钮门控缓存（A4）：取自 refreshMe 的 user.referral.enabled，不再单独拉取 /me。
    private var referralEnabled = false
    /// 首页邀请提示“不再提示”持久化（UserDefaults，全设备生效，与 BearyAppLock 开关同口径）：
    /// 点后首页顶栏礼物钮永久隐藏，邀请入口只留 Plus 页；不设恢复入口。
    private static let homeInvitePromptDismissedKey = "beary_invite_home_prompt_dismissed"
    private static var isHomeInvitePromptDismissed: Bool {
        UserDefaults.standard.bool(forKey: homeInvitePromptDismissedKey)
    }
    private var userTargetKey: String?
    private enum UserTarget { case id(Int); case handle(String) }
    private var pendingUserTarget: UserTarget?
    private struct PageColumn {
        let leading: NSLayoutConstraint
        let trailing: NSLayoutConstraint
        let colWidth: NSLayoutConstraint
        let centerX: NSLayoutConstraint
    }
    private var pageColumns: [ContainerPage: PageColumn] = [:]
    /// G27（S10 后）：门控取自 refreshMe 结果，不再单独拉取；refreshMe 失败时
    /// onUserChanged 不触发，旧 enabled 自然保留，不按关闭处理。
    /// 注册后链路收尾：邀请绑定文案暂存，等资料页走完再 toast 一次
    ///（资料页全屏盖住主页时 toast 不可读，故不立即弹）。
    private var pendingReferralToast: String?
    /// 邀请绑定文案持久化键（按用户分键）：链路中途被杀时，下次冷启动凭它补弹。
    private static func referralToastKey(userId: Int) -> String {
        "beary_post_registration_referral_toast_\(userId)"
    }
    /// 邀请绑定文案暂存（内存＋UserDefaults 双份）：资料页链路走完再 toast。
    private func stashReferralToast(_ text: String, userId: Int) {
        let toastText = BearyReferralFeedback.toastText(base: text, plusUntil: SessionManager.shared.currentUser?.plusUntil)
        pendingReferralToast = toastText
        UserDefaults.standard.set(toastText, forKey: Self.referralToastKey(userId: userId))
    }
    /// 资料页（登录改版 2026-11-26，取代 ID 卡引导）：新注册用户登录完只进一次。
    /// seen／pending 按用户分键（冷启动补触发用，与 ID 卡链路的键各自独立）。
    private static func profileSetupSeenKey(userId: Int) -> String {
        "beary.profileSetupSeen.\(userId)"
    }
    private static func profileSetupPendingKey(userId: Int) -> String {
        "beary.profileSetupPending.\(userId)"
    }
    private static func isProfileSetupSeen(userId: Int) -> Bool {
        UserDefaults.standard.bool(forKey: profileSetupSeenKey(userId: userId))
    }
    private static func isProfileSetupPending(userId: Int) -> Bool {
        UserDefaults.standard.bool(forKey: profileSetupPendingKey(userId: userId))
    }
    private static func markProfileSetupPending(userId: Int) {
        UserDefaults.standard.set(true, forKey: profileSetupPendingKey(userId: userId))
    }
    private static func markProfileSetupSeen(userId: Int) {
        UserDefaults.standard.set(true, forKey: profileSetupSeenKey(userId: userId))
        UserDefaults.standard.removeObject(forKey: profileSetupPendingKey(userId: userId))
    }
    /// 登录循环修：自动弹登录定时器（401 后 1.2 秒延迟弹 + .me 门延迟弹）同一时刻
    /// 只排一个——排队时已有待触发的直接跳过，触发时先清标记再走原有守卫；显式
    /// 登录路径（顶栏 pill、onRequireLogin、编辑器未登录）不受影响。
    private var autoLoginPromptPending = false
    /// P1-1：启动期首个 /me 是否已回包——成功与 401 经 onUserChanged、网络失败
    /// 经 onNetworkUnstable 标记；任一终态都算回包，之后 FAB 直接按登录态判。
    private var startupMeResolved = false
    /// 秒开-启动瘦身：启动期 /me 不再随 viewDidLoad 立即发，改由首屏信号或兜底触发。
    /// 触发源（先到者胜）：① Feed 首屏回包信号 bearyFeedFirstScreenDone（有缓存时等
    /// 静默刷新首拉终结、无缓存时等首拉终结，失败终结也算）；② 3 秒兜底（弱网下首屏
    /// 迟迟不终结时 /me 不被拖死）。已发过、或已有显式 /me 回包（FAB/我页门直接调
    /// refreshMe 的路径）时不再补发——meSeq 会丢弃旧回包，重复只浪费一次请求。
    /// 首帧登录态仍走 hasCachedSession 缓存直出（viewDidLoad 下方原有口径），/me 只做
    /// 后台校验；其下游（entry 同步 kick、未读角标拉取）随 onUserChanged 自然延后。
    private var startupMeFired = false
    private var startupMeWorkItem: DispatchWorkItem?
    private var feedFirstScreenObserver: NSObjectProtocol?
    /// P1-1：FAB 已在等 /me 回包时不再重复排队等（等的过程中再点 FAB 直接返回）。
    private var composerMeWaitPending = false
    /// 登录→写日记恢复意图（新增恢复路径，非旧行为）：
    /// 写作入口（FAB／空态“写一篇”等共用 presentComposer 的入口）在未登录时
    /// 弹登录门之前置真；主登录路径（presentLogin）的 onLoggedIn 在 dismiss +
    /// refreshMe 确认已登录后消费一次、自动开编辑器。取消登录（onCancelled，
    /// 含关闭钮／遮罩点按／抓手拖动，均经登录页 cancelFromSheet）与游客模式
    /// （onGuestMode）清除，不跨次登录残留；登录成功时即使因已有 modal／
    /// 编辑器在栈而开不了，也直接丢弃，不留到下一次登录时误弹。
    /// 不覆盖：引导页内登录（presentLoginOverOnboarding）已有 firstLaunch
    /// 成功后开编辑器的自有路径，不走本标记；编辑入口
    /// （presentComposerForEdit）需带篇目恢复，不在本标记范围，登录后仍需
    /// 用户再次点编辑。
    private var pendingComposerAfterLogin = false
    /// 发布代次：每次开编辑器（presentComposer）发一个新值，记为最新；
    /// onPublished 回调须凭它验明仍是最新一次发布，否则（用户等待期间
    /// 又开下一篇编辑器等）只刷新列表，不 dismiss、不切时间线——旧发布
    /// 的成功回调不得关掉用户后来打开的页面。
    private var latestPublishToken = UUID()
    /// 第 25 轮 18 项：草稿箱“打开草稿”入口在未登录时记下的意图——登录成功后
    /// 由 presentLogin 的 onLoggedIn 消费一次、自动打开草稿箱；取消登录
    /// （onCancelled）与游客模式（onGuestMode）清除，不跨次登录残留。
    private var pendingDraftBoxAfterLogin = false
    /// 删帖进回收站的在途防重复提交：按日记 id 记在途删除；同一篇首请求
    /// 在途时重开确认框再点直接丢弃，不重发 DELETE。成功／失败（含 401）
    /// 回包时一律清除，失败后用户可再次确认重删，不会被标记永久卡住。
    private var deletingEntryIds: Set<String> = []
    /// 冷启动竞态修（我页门）：点“我的”时首个 /me 未回包且本地有有效会话
    /// cookie，currentUser 仍为 nil 不能断定是游客——先等回包再判（FAB 的
    /// P1-1 同口径）；等的过程中再点“我的”直接返回，不叠等。
    private var profileMeWaitPending = false
    /// 等回包期间用户切走了别的页：回包后不再擅自跳回我页（U21 triggerPage 同口径）。
    private var profileMeWaitTriggerPage: ContainerPage?
    /// 门控等待的目标页：此前门控只服务“我”页，回包后硬跳 .me；时间线
    /// 补进门控后，等待期间点的是哪页、回包后就进哪页（.me 时仍是 .me）。
    private var gateWaitTargetPage: ContainerPage?
    /// 登录循环修（401 无限重载）：onUserChanged 上次见到的用户 id；只有 id 真变了
    /// 才走时间线/消息/首页三处重载，nil→nil（已是游客态、401 重复触发）直接跳过。
    private var lastUserChangedUserId: Int?
    /// G11：首次会话同步只是恢复态、不是登录/退出翻转——首页已在首拉，
    /// 首次同步跳过翻转刷新，避免启动双拉；第二次起的 onUserChanged 才走翻转刷新。
    private var sessionFlipArmed = false
    // 原生页路由：四个 tab 走 goTab；搜索 / 个人主页 / 单篇 / 编辑器走 open（批二 / 批三逐页接真实现时只改 handler，不改调用点）。
    private lazy var navigator = BearyNavigationCoordinator(handler: { [weak self] route in
        guard let self = self else { return }
        switch route {
        case .home: self.showPage(.home)
        case .notifications: self.showPage(.notif)
        case .timeline: self.showPage(.timeline)
        case .profile: self.showPage(.me)
        case .search: self.showPage(.search)
        case .editor: self.presentComposer()
        case .entry(let entryId): self.gotoEntry(entryId: entryId)
        // P1-13：目标是本人时走 .me（网页“自己 @ 链直达换址到 /beary/profile”同口径），
        // 不进 .user 页；同时清掉旧 pendingUserTarget，防 stale 目标日后复用。
        case .userByHandle(let handle):
            if self.isSelfUser(userId: nil, handle: handle) { self.pendingUserTarget = nil; self.showPage(.me) }
            else { self.pendingUserTarget = .handle(handle); self.showPage(.user) }
        case .userById(let userId):
            if self.isSelfUser(userId: userId, handle: nil) { self.pendingUserTarget = nil; self.showPage(.me) }
            else { self.pendingUserTarget = .id(userId); self.showPage(.user) }
        case .trash: self.presentTrash()
        case .plus: self.presentPlusPage()
        }
    })
    // 状态栏：批一跟随系统深浅（原桥的 setStatusBarStyle 由 preferredStatusBarStyle 接管；
    // Info.plist 的 UIViewControllerBasedStatusBarAppearance 已是 true）。
    private var currentStatusBarStyle: UIStatusBarStyle = .default
    override var preferredStatusBarStyle: UIStatusBarStyle { currentStatusBarStyle }
    // 桌面式布局（宽 ≥821，与网页 @media 断点一致）：内容列 600 居中；iPhone 式（宽 ≤820）全宽列。
    // 分栏已整体撤除，不留分栏状态；底栏分段器与 FAB 在 iPad 端与 iPhone 完全一致，走原有栏显隐逻辑。
    private var feedLeadingConstraint: NSLayoutConstraint?
    private var feedTrailingConstraint: NSLayoutConstraint?
    private var feedColumnWidthConstraint: NSLayoutConstraint?
    private var feedCenterXConstraint: NSLayoutConstraint?
    /// 桌面式当前状态（updateDesktopLayout 的幂等守卫：状态不变直接返回，绝不在布局回调里反复开关约束）
    private var desktopActive = false

    // 栏内颜色一律走 BearyColors（§0 单一来源，顶栏不再自带旧的 blue/line 近似值）。
    private var ink: UIColor { BearyColors.ink }
    private var gray: UIColor { BearyColors.gray }
    private var bearyOrange: UIColor { BearyColors.orange }
    private var bearyBlue: UIColor { BearyColors.blue }

    /// 玻璃本体：iOS 26+ 为 UIGlassEffect，低版本降级系统毛玻璃；调用点一律不新增玻璃视图。
    /// 范围（视觉清单第 12 项）：本 helper 只允许用在栏（顶栏 / 底栏衬底），FAB 已改实色体，不再调用。
    /// tint 只给顶栏传：网页 .nav 底色为 bg 52%（color-mix），tint 为 nil 时与旧调用完全一致
    /// （底栏已改系统分段器，不再调用 makeGlassView）。低版本分支无 tint 参数，
    /// 故同值以 contentView 底色叠加在毛玻璃上，复现网页 52% 底色口径。
    /// 注意（2026-10-25 顶栏发灰复查）：灰色根因不是 tint 不足——顶栏玻璃帧内没有任何页面
    /// 内容（各页顶距均为安全区+60，内容从玻璃下方才开始），玻璃只能透出容器/窗口底色；
    /// 容器与窗口底色此前均未设（空底色透出即发灰的灰渐变），故上一轮只加 52% tint 无效：
    /// iOS 26+ 分支的 tintColor 不是一层实色底，只给玻璃折射/高光着色，空底色上无白可透。
    /// 修复在 viewDidLoad / scene willConnectTo 补 bg 底色，tint 保持网页口径 52% 不动，勿再靠加 tint 掩盖。
    private func makeGlassView(tint: UIColor? = nil) -> UIVisualEffectView {
        let view: UIVisualEffectView
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect()
            effect.tintColor = tint
            view = UIVisualEffectView(effect: effect)
        } else {
            view = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
            view.contentView.backgroundColor = tint
        }
        // 撤回批（2026-10-27，76 包死钮根因）：经此 helper 出来的玻璃只做视觉（顶栏/
        // 底栏衬底），永不拦截触摸；调用点原有的显式 false 保留，与此一致。
        view.isUserInteractionEnabled = false
        return view
    }

    /// 顶栏图标 imageView 显式 24×24（资产 1x 图 25×25，无约束会显示 25pt；网页 .icon 为 24）。
    private func constrainButtonIcon(_ button: UIButton) {
        guard let imageView = button.imageView else { return }
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalToConstant: 24),
            imageView.heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    /// I17 改（视觉清单第 10 项）：顶栏图标资产缺失回退——资产图优先，缺失时
    /// 用同语义官方资源（小写 icon_*），不再用 SF Symbol 顶替；两源皆空时返回 nil，
    /// 不生成、不绘制任何替代图标（按钮热区与无障碍文案仍在，图标位留空，见 PR 残留风险）。
    /// 映射：IconSearch→icon_search、IconGift→icon_gift、
    /// IconHome→icon_home、IconUser→icon_user、IconPlus→icon_plus；
    /// IconTimeline 无小写同名资产，同语义取 icon_calendar（与旧 SF calendar 同义）。
    /// 开发环境下两源皆空记一行缺图告警（正式包无日志、无用户可见变化）。
    private func topIconImage(named: String, officialFallback: String) -> UIImage? {
        if let img = UIImage(named: named)?.withRenderingMode(.alwaysTemplate) { return img }
        if let img = UIImage(named: officialFallback)?.withRenderingMode(.alwaysTemplate) { return img }
        #if DEBUG
        BearyLog.debug(tag: "BearyIconMissing", "top icon asset missing: %@ (official fallback %@ also missing)", named, officialFallback)
        #endif
        return nil
    }

    /// 底栏分段图标：与旧钮同源（资产优先、官方资源回退），统一缩到 24pt（旧钮图标尺寸），
    /// template 模式不变；两源皆空时返回空白图以保三段不断——空白只是空位，
    /// 不是绘制的替代图标（缺图时该段图标位留空，见 PR 残留风险）。
    private func segmentIcon(named: String, officialFallback: String) -> UIImage {
        let src = topIconImage(named: named, officialFallback: officialFallback) ?? UIImage()
        let size = CGSize(width: 24, height: 24)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = traitCollection.displayScale
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            src.draw(in: CGRect(origin: .zero, size: size))
        }
        return rendered.withRenderingMode(.alwaysTemplate)
    }

    /// F24：顶栏头像回退——网页口径（beary.html:163 .avatar-btn；1909-1912）：
    /// 无头像图时显示首字母，不用用户图标。取 display_name，空则取 email，
    /// 皆空则取 '—'，首字符大写；字号 14、字重 semibold、颜色 ink，与网页一致。
    /// 画成 32×32 图（alwaysOriginal）走原有 setImage 路径：按钮 imageView 已钉
    /// 32×32 + scaleAspectFill，改 title 方案会被空 imageView 挤占，画图最稳。

    private func makeTopIconButton(imageName: String, officialFallback: String, tint: UIColor, action: Selector) -> UIButton {
        // 顶栏三个钮去玻璃（Li 2026-10-27 令）：回 51a572d 原版 BearyHit44Button；登录 pill 不动。
        let b = BearyHit44Button(type: .custom)
        b.setImage(topIconImage(named: imageName, officialFallback: officialFallback), for: .normal)
        b.tintColor = tint
        b.layer.cornerRadius = BearyCorners.single
        b.addTarget(self, action: action, for: .touchUpInside)
        b.bearyAddPressFeedback()
        b.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            b.widthAnchor.constraint(equalToConstant: 40),
            b.heightAnchor.constraint(equalToConstant: 40),
        ])
        constrainButtonIcon(b)
        return b
    }

    /// beta 徽标门控（2026-11-10 Li 定）：测试版（TF）显示，商店版隐藏。
    /// 打包时改 Info.plist 的 BearyDistributionChannel 为 "appstore" 即隐藏，不改代码；
    /// 值缺失或未知时默认显示（当前所有包都是测试版）。
    private var shouldShowBetaBadge: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "BearyDistributionChannel") as? String) != "appstore"
    }

    private func buildChrome() {
        // ---- 顶栏：整宽玻璃，logo 行 60pt 贴安全区下方，其下再加首页切换行
        // （8pt 间隙 + 32pt 切换 + 8pt 底边距，玻璃总高 = 安全区顶 + 108）。
        // 顶栏玻璃 tint：网页 .nav 底色 bg 52%，与下方白色内容同色系（浅色为白玻璃）；
        // 只改本调用的参数；底栏已改系统分段器，无玻璃调用；不加边框与阴影（网页 .nav 亦无，见 parity_values §7）。
        let top = makeGlassView(tint: BearyColors.alpha(BearyColors.bg, 0.52))
        top.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(top)
        topGlass = top
        top.alpha = 0
        top.isUserInteractionEnabled = false
        // 22(b) Plan A：顶栏高恒为安全区顶 + 108（viewDidLayoutSubviews 按真实安全区纠正），
        // 显隐不再塌高（收起只上移 + 淡出，见 setHeaderVisible）；内容栈在玻璃内，裁剪防溢出。
        // 顶边推出屏外 topGlassTopOvershoot：玻璃顶边自带高光落在屏幕顶边即白线，
        // 推出的量由高度同步补回，底边仍为安全区顶 + 108、内容栈锚底边不动。
        top.clipsToBounds = true
        let topHeight = top.heightAnchor.constraint(equalToConstant: 108)
        topHeightConstraint = topHeight
        let topTop = top.topAnchor.constraint(equalTo: view.topAnchor, constant: -topGlassTopOvershoot)
        topTopConstraint = topTop
        NSLayoutConstraint.activate([
            topTop,
            top.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topHeight,
        ])
        // R9-A：logo 图-only、高仅 28（宽 79 已超 44，只扩竖向）：换 Hit44 后
        // 热区竖向扩到 44（上下各 8pt），仍落在 60 高顶栏栈内、不被裁剪；
        // 右侧为弹性 spacer，无邻钮重叠；视觉帧 79×28 不动。
        let logo = BearyHit44Button(type: .custom)
        logo.setImage(UIImage(named: BearyAssets.logoHorizontal), for: .normal)
        logo.imageView?.contentMode = .scaleAspectFit
        logo.addTarget(self, action: #selector(didTapLogo), for: .touchUpInside)
        logo.bearyAddPressFeedback()
        logo.accessibilityLabel = "beary 首页"
        logo.translatesAutoresizingMaskIntoConstraints = false
        topLogoButton = logo
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 79),
            logo.heightAnchor.constraint(equalToConstant: 28),
        ])
        // beta 徽标（2026-11-10 Li 定）：logo 紧右边小 pill，标明这是测试版（TF）；
        // 商店版由 shouldShowBetaBadge 读 plist 门控隐藏。底色 surface2＋1pt line 边框
        // （Li 2026-11-10 追加：边框必须可见）；边框走 bearyDynamicBorderColor，
        // 深浅切换时自动重解动态色。字与登录 pill 同口径固定字号、不跟系统字号。
        // 无点按动作；顶栏只在首页显示，徽标天然只出现在首页。
        let betaBadge = UIView()
        betaBadge.backgroundColor = BearyColors.surface2
        betaBadge.layer.cornerRadius = 7
        betaBadge.layer.applyLineBorder()
        betaBadge.clipsToBounds = true
        betaBadge.isUserInteractionEnabled = false
        betaBadge.translatesAutoresizingMaskIntoConstraints = false
        let betaLabel = UILabel()
        betaLabel.text = "beta"
        betaLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        betaLabel.adjustsFontForContentSizeCategory = false
        betaLabel.textColor = BearyColors.ink
        betaLabel.translatesAutoresizingMaskIntoConstraints = false
        betaBadge.addSubview(betaLabel)
        NSLayoutConstraint.activate([
            betaLabel.leadingAnchor.constraint(equalTo: betaBadge.leadingAnchor, constant: 6),
            betaLabel.trailingAnchor.constraint(equalTo: betaBadge.trailingAnchor, constant: -6),
            betaLabel.topAnchor.constraint(equalTo: betaBadge.topAnchor, constant: 3),
            betaLabel.bottomAnchor.constraint(equalTo: betaBadge.bottomAnchor, constant: -3),
        ])
        betaBadge.isAccessibilityElement = true
        betaBadge.accessibilityLabel = "测试版"
        betaBadge.isHidden = !shouldShowBetaBadge
        // 栏内按钮：顶栏登录 pill，玻璃范围 Token 允许（栏内），点亮橙色与功能不动。
        let login = BearyGlassButton(type: .custom)
        login.glassTint = BearyColors.ink
        login.setTitle("登录", for: .normal)
        // 网页登录 pill：14 semibold 固定字号，不跟随系统字号缩放。
        login.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        login.titleLabel?.adjustsFontForContentSizeCategory = false
        login.setTitleColor(BearyColors.bg, for: .normal)
        login.backgroundColor = .clear
        login.layer.cornerRadius = BearyCorners.single
        login.addTarget(self, action: #selector(didTapLogin), for: .touchUpInside)
        login.bearyAddPressFeedback()
        login.translatesAutoresizingMaskIntoConstraints = false
        login.sizeToFit()
        // 高度扫查：登录 pill 与同行礼物／搜索图标钮（makeTopIconButton，40×40）
        // 同处 actionsStack，旧 32 比邻钮矮 8pt、一边高一边矮；改 40 与邻钮等高
        //（个人页头行编辑 pill／齿轮钮同为 40 的同款口径）；字号／圆角／宽度不动。
        NSLayoutConstraint.activate([
            login.heightAnchor.constraint(equalToConstant: 40),
            login.widthAnchor.constraint(greaterThanOrEqualToConstant: login.bounds.width + 30),
        ])
        loginButton = login
        let search = makeTopIconButton(imageName: "IconSearch", officialFallback: "icon_search", tint: ink, action: #selector(didTapSearch))
        search.accessibilityLabel = "搜索"
        searchButton = search
        let gift = makeTopIconButton(imageName: "IconGift", officialFallback: "icon_gift", tint: bearyOrange, action: #selector(didTapGift))
        gift.accessibilityLabel = "邀请"
        giftButton = gift
        // 2026-11-03（Li 定）：首页顶栏铃铛已去除，消息入口只剩底栏消息段；
        // 顶栏右钮剩登录／礼物／搜索三钮，trailing 锚不变、三钮自动右移贴右边缘。
        let spacer = UIView()
        // 顶栏钮间距 8（规范 §3）：右侧登录／礼物／搜索三钮另建 8pt 水平栈；
        // logo 与操作组之间只留弹性 spacer 吸宽，不再按屏宽改写整条栈间距。
        // 320pt 宽核算：安全区内宽 288，固定项 logo 79＋登录约 60＋礼物 40＋搜索 40
        // ＝约 219，组内两档 8pt 共 16，合计约 235 ≤ 288，spacer 吸约 53，不溢出。
        // beta 标识仍挂在 logo 右边，与主线一致留 18pt（变基解冲突：不随顶栏钮间距改 8）。
        let actionsStack = UIStackView(arrangedSubviews: [login, gift, search])
        actionsStack.axis = .horizontal
        actionsStack.alignment = .center
        actionsStack.spacing = 8
        topActionsStack = actionsStack
        let topStack = UIStackView(arrangedSubviews: [logo, betaBadge, spacer, actionsStack])
        topStack.setCustomSpacing(18, after: logo)
        topStack.axis = .horizontal
        topStack.alignment = .center
        topStack.spacing = 0
        topStack.translatesAutoresizingMaskIntoConstraints = false
        top.contentView.addSubview(topStack)
        // logo 行锚安全区顶（不再锚玻璃底边）：玻璃加高后 logo 行仍贴安全区顶，
        // 切换行落在其下方；旧底边锚在 60 高玻璃下与此等价。
        // V7：横向锚 view 水平 safeArea（非玻璃 contentView 边），横屏刘海/圆角侧
        // safeArea 不为 0 时内容仍留 16pt 内边距；纵向锚不动。
        NSLayoutConstraint.activate([
            topStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            topStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            topStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topStack.heightAnchor.constraint(equalToConstant: 60),
        ])
        // 首页切换钉顶栏：与表头里旧切换同款系统分段（不新发明样式），
        // 归容器所有、随玻璃显隐走；点按转发给 FeedVC（见 homeSegmentChanged）。
        // 非首页时玻璃整体藏起（transform + alpha + 不可点），切换行随之藏起，
        // 无需另设显隐。
        // 首页切换热区：视觉高仍钉死 32（外观、玻璃总高 108 一字不动），
        // 实体改走底栏同款 BearyHit44SegmentedControl——其 point(inside:)
        // 把高度不足 44 的轴向两侧扩到 44，本控件上下各扩 6pt、有效点击高 44。
        // 命中关系（以安全区顶为原点）：logo 行底在 +60、切换视觉区在 +68…+100、
        // 玻璃底在 +108；扩后热区为 +62…+106——上方离 logo 行尚留 2pt、
        // 下方离玻璃底尚留 2pt，不碰 logo 行按钮、不探出玻璃压到下方列表；
        // 控件通栏宽远超 44，横向不扩，无左右邻区重叠。顶栏收起时玻璃
        // isUserInteractionEnabled=false，扩区随之一并失效，与收起前一致。
        // 底栏分段器（288×58）本支一字不动。
        let homeSegment = BearyHit44SegmentedControl(items: ["广场", "正在关注"])
        homeSegment.translatesAutoresizingMaskIntoConstraints = false
        homeSegment.selectedSegmentIndex = 0
        homeSegment.addTarget(self, action: #selector(homeSegmentChanged), for: .valueChanged)
        top.contentView.addSubview(homeSegment)
        homeSegmentControl = homeSegment
        NSLayoutConstraint.activate([
            homeSegment.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            homeSegment.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            homeSegment.topAnchor.constraint(equalTo: topStack.bottomAnchor, constant: 8),
            homeSegment.heightAnchor.constraint(equalToConstant: 32),
        ])
        // ---- 底栏：官方分段选择器（Li 2026-10-26 纠正：55 包的自绘 pill 不是官方分段器）----
        // 时间线筛选条已在复刻批拆除，线上已无可抄的筛选条配置；本控件口径：
        // 系统默认外观（iOS 27 自绘玻璃与选中 pill，不设背景色/选中色；
        // Li 2026-10-26 定底栏也加 52 tint：分段器本身无整条玻璃 tint 槽，
        // tint 落在它后面的模糊衬底 contentView 上，与顶栏同值统一颜色）；
        // BearyHit44SegmentedControl 是筛选条用过的同款热区扩类（仅扩触摸帧）；
        // 四段等宽（apportionsSegmentWidthsByContent=false），图标与旧钮同源、
        // 统一缩到 24pt；布局常量与旧 pill 1:1：宽 288、高 58、底距安全区 12。
        // 模糊衬底（Li 2026-10-26：分段器太透）：systemMaterial 随深浅自适应；
        // 与分段器同尺寸（288×58、圆角 29）：加 52 tint 后大一圈的光晕显形，
        // 故衬底不再比控件大，只盖住分段器本身；
        // 永不拦截触摸，藏显与位移只跟 setBarsVisible；层级在分段器之下
        // （bringChromeToFront 里 blur 先于分段器提至最前，防后挂页盖住它）。
        let blur = makeGlassView(tint: BearyColors.alpha(BearyColors.bg, 0.52))
        blur.layer.cornerRadius = 29
        blur.clipsToBounds = true
        blur.isUserInteractionEnabled = false
        // Li 2026-10-26 定：底栏也加 52 tint，与顶栏统一颜色。
        // 67 包反馈修：底栏衬底改走与顶栏同一只 makeGlassView（真液态玻璃 + bg 52%），
        // 之前是 systemMaterial 旧模糊 + contentView 平铺 0.60/0.18 近似色，两层叠出来发灰，
        // 加上分段器自身默认底色透出来，选中格就比顶栏灰一截；玻璃 tint 由 effect 自带，
        // contentView 不再另铺色。选中格见下方 selectedSegmentTintColor（深色 bg 52%、浅色墨 12%）。
        blur.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(blur)
        bottomBlurView = blur
        blur.alpha = 0
        NSLayoutConstraint.activate([
            blur.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            blur.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -6),
            blur.widthAnchor.constraint(equalToConstant: 288),
            blur.heightAnchor.constraint(equalToConstant: 58),
        ])
        // 渐进模糊（规范 §6，2026-11-05 Li 定：自屏幕底缘向上渐弱）：全宽毛玻璃带，
        // 底缘贴 view 底边（屏幕底缘，不走安全区）、顶缘在衬底顶沿上方 12pt；
        // 渐变仍 .up（底强顶弱）；垫片在衬底之下（见 bringChromeToFront），分段器本身不动。
        // 垫片为衬底的兄弟视图，显隐与衬底同进退（见 setBarsVisible）。
        let bottomPad = BearyProgressiveBlur.pad(fade: .up)
        bottomPad.translatesAutoresizingMaskIntoConstraints = false
        bottomPad.alpha = 0
        view.addSubview(bottomPad)
        bottomFadePad = bottomPad
        NSLayoutConstraint.activate([
            bottomPad.topAnchor.constraint(equalTo: blur.topAnchor, constant: -BearyProgressiveBlur.band),
            bottomPad.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomPad.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomPad.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        // 消息页（Li 2026-11-03 定）：底栏第 3 段由“好友”改叫“消息”、图标换气泡
        //（icon_comment）。底栏顺序（第十轮审计 VI，规范第 157 行）：
        // 时间线、首页、消息、我的。
        // 好友列表页仍保留，由消息页顶栏用户列表钮进入。
        let seg = BearyHit44SegmentedControl(items: tabOutlineIcons.map { segmentIcon(named: $0.0, officialFallback: $0.1) })
        seg.apportionsSegmentWidthsByContent = false
        // 67 包反馈修：分段器自身底色显式 clear——之前没设，系统默认灰底透出来，
        // 选中格 bg 52% 盖在灰底上就是截图里那截灰；clear 后选中格直接落在玻璃衬底上，
        // 与顶栏同一块玻璃，颜色一致。
        seg.backgroundColor = .clear
        // 选中格：深色保持 bg 52% 不动；浅色改墨 12%——原 bg 52% 在浅色下近白、选中态看不清。
        seg.selectedSegmentTintColor = UIColor { trait in
            if trait.userInterfaceStyle == .dark {
                return BearyColors.bg.withAlphaComponent(0.52).resolvedColor(with: trait)
            }
            return UIColor.black.withAlphaComponent(0.12)
        }
        seg.selectedSegmentIndex = 0
        // 审计第三轮无障碍：整栏单名“底栏”改为每段各一名（时间线/首页/消息/我的），
        // 当前段带 .selected；分段器本身不再作为读屏元素，避免与代理重复。
        seg.isAccessibilityElement = false
        let segmentNames = ["时间线", "首页", "消息", "我的"]
        seg.accessibilityElements = segmentNames.enumerated().map { index, name in
            let element = BottomSegmentAccessibilityElement(accessibilityContainer: seg)
            element.segmentIndex = index
            element.segmentName = name
            element.segmentControl = seg
            element.onActivate = { [weak self] tapped in self?.activateBottomSegment(tapped) }
            return element
        }
        // 初始 alpha 0（栏藏起），元素同步隐藏，随 setBarsVisible 翻转。
        seg.accessibilityElementsHidden = true
        seg.addTarget(self, action: #selector(bottomSegmentChanged), for: .valueChanged)
        // 填色跟滑块：手指拖动时分段器实时上报 x，填色跟着手指／滑块走（见 bottomSegmentTrackingChanged）。
        seg.trackingXChanged = { [weak self] x in self?.bottomSegmentTrackingChanged(x) }
        // 重拍：点已选段不发 valueChanged，故走分段器自身的 begin/endTracking
        //（BearyHit44SegmentedControl.onRetapCurrentSegment）；此前挂在分段器上的
        // UITapGestureRecognizer + .touchDown 快照在真机上从不触发，见该类注释。
        seg.onRetapCurrentSegment = { [weak self] index in self?.retapBottomSegment(index) }
        seg.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(seg)
        bottomSegmented = seg
        setupBottomFillOverlays()
        seg.alpha = 0
        seg.isUserInteractionEnabled = false
        NSLayoutConstraint.activate([
            seg.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            seg.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -6),
            seg.widthAnchor.constraint(equalToConstant: 288),
            seg.heightAnchor.constraint(equalToConstant: 58),
        ])
        // 底栏消息角标：蓝色数字角标 pill 挂在分段器自身名下，随栏同显隐、不拦截触摸。
        // 位置：消息段（index 2）图标右上角——段宽 72（288/4），段中心 x=180、
        // 图标 24pt 故右上角 (192, 17)；相对栏中心 (144, 29) 偏移 (+48, -12)。
        // 高 17、宽 ≥17 随数字自适应（1 位 17pt 起，99+ 最宽约 28pt），
        // 右缘到邻段（x=216）留 10pt 以上，不顶邻段、不盖图标主体。
        let badge = UILabel()
        badge.font = BearyDynamicType.unreadBadgeFont()
        badge.adjustsFontForContentSizeCategory = true
        badge.textColor = .white
        badge.backgroundColor = BearyColors.blue
        badge.textAlignment = .center
        badge.layer.cornerRadius = 8.5
        badge.clipsToBounds = true
        badge.isHidden = true
        badge.isUserInteractionEnabled = false
        badge.isAccessibilityElement = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        seg.addSubview(badge)
        messagesBadgeLabel = badge
        let badgeHeight = badge.heightAnchor.constraint(equalToConstant: 17)
        messagesBadgeHeightConstraint = badgeHeight
        let badgeMinWidth = badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 17)
        messagesBadgeMinWidthConstraint = badgeMinWidth
        NSLayoutConstraint.activate([
            badgeHeight,
            badgeMinWidth,
            badge.centerXAnchor.constraint(equalTo: seg.centerXAnchor, constant: 48),
            badge.centerYAnchor.constraint(equalTo: seg.centerYAnchor, constant: -12),
        ])
        updateMessagesBadgeGeometry()
        // ---- FAB：实色橙色圆钮，与网页 .fab 同尺寸同位置 ----
        // 三层结构：阴影载体在后（本体 clipsToBounds
        // 会裁自身阴影，故阴影另挂一层）、实色本体居中、按钮在最上只负责点击与图标。
        // 视觉清单第 12 项：FAB 不在栏/菜单范围内，不再用系统材质；本体为实色
        // bearyOrange（点亮色值与原来玻璃 tint 的橙同值，图标白加号、功能、尺寸、位置全不动）。
        let fabContainer = UIView()
        fabContainer.backgroundColor = .clear
        fabContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(fabContainer)
        fabContainerView = fabContainer
        let fabShadow = UIView()
        fabShadow.backgroundColor = .clear
        // ChatGPT 视觉清单已定设计第 2 项：FAB 移除橙色外发光，改轻薄中性阴影。
        // 原值：橙色 shadowColor、透明度 0.45、半径 12、偏移 (0,10)——外发光感强。
        // 2026-11-02 定版第 2 组：FAB 阴影收进 raised 档（0.12 / 8 / (0, 2)），
        // 玻璃底与加号图标一律不动；本体圆角 27（形状）不动。
        BearyShadow.applyRaised(to: fabShadow.layer)
        fabShadow.layer.cornerRadius = 27
        fabShadow.translatesAutoresizingMaskIntoConstraints = false
        fabContainer.addSubview(fabShadow)
        fabShadowView = fabShadow
        let fabBody = UIView()
        fabBody.backgroundColor = bearyOrange
        fabBody.layer.cornerRadius = 27
        fabBody.clipsToBounds = true
        fabBody.translatesAutoresizingMaskIntoConstraints = false
        fabContainer.addSubview(fabBody)
        fabBodyView = fabBody
        let fab = UIButton(type: .custom)
        fab.setImage(topIconImage(named: "IconPlus", officialFallback: "icon_plus"), for: .normal)
        fab.tintColor = BearyColors.onBrand
        fab.backgroundColor = .clear
        // FAB 点按只留容器缩放：关掉系统默认高亮压暗（adjustsImageWhenHighlighted
        // 默认为 true，按下会把白加号画深）；缩放仍走下方的 setFabPressed。
        fab.adjustsImageWhenHighlighted = false
        fab.addTarget(self, action: #selector(didTapWrite), for: .touchUpInside)
        // F21：FAB 按压缩放（网页 .fab:active scale(.93)，beary.html:371）。
        // 缩放改在容器层：本体+阴影+按钮一起缩；拖动变形时容器 transform 只留
        // 平移（位移优先），长按识别会取消按钮触摸并发出 touchCancel，缩放随即复位，
        // 不与拖动冲突；0.25s 内快点走不到长按识别，点按照常触发 didTapWrite。
        fab.addTarget(self, action: #selector(fabPressedDown), for: .touchDown)
        fab.addTarget(self, action: #selector(fabPressedUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        constrainButtonIcon(fab)
        fab.accessibilityLabel = "写日记"
        fab.translatesAutoresizingMaskIntoConstraints = false
        fabContainer.addSubview(fab)
        fabButton = fab
        fabContainer.alpha = 0
        fabContainer.isUserInteractionEnabled = false
        // 长按拖动变形：单用长按手势跟手指（.changed 直接给位移），不用“长按后启用 pan”
        // ——pan 在触摸中途启用接不到当次触摸，长按手势则全程跟随。长按识别后
        // cancelsTouchesInView 默认 true 会取消按钮触摸，故拖动不会误触写日记；
        // 0.25s 内完成的快点走不到长按识别，正常点按不受影响。
        // 形变见 fabLongPressed：容器只平移跟手指，本体与阴影改自身 transform
        // （扫 bug 第 5 项；旧风险见 fabLongPressed 注释，真机必验）。
        let fabLongPress = UILongPressGestureRecognizer(target: self, action: #selector(fabLongPressed(_:)))
        fabLongPress.minimumPressDuration = 0.25
        fabContainer.addGestureRecognizer(fabLongPress)
        // 本体与阴影改中心 + 尺寸约束（不再钉容器四边）：尺寸约束恒 54×54，
        // 拖动形变只改本体/阴影自身的 transform，不再改约束（扫 bug 第 5 项）；
        // 按钮仍钉容器四边（54×54 不动，加号保持端正清晰）；容器不裁剪，
        // 本体拉伸后每边超出容器约 8pt 的部分照常可见。
        let fabShadowWidth = fabShadow.widthAnchor.constraint(equalToConstant: 54)
        let fabShadowHeight = fabShadow.heightAnchor.constraint(equalToConstant: 54)
        let fabBodyWidth = fabBody.widthAnchor.constraint(equalToConstant: 54)
        let fabBodyHeight = fabBody.heightAnchor.constraint(equalToConstant: 54)
        fabShadowWidthConstraint = fabShadowWidth
        fabShadowHeightConstraint = fabShadowHeight
        fabBodyWidthConstraint = fabBodyWidth
        fabBodyHeightConstraint = fabBodyHeight
        NSLayoutConstraint.activate([
            fabShadow.centerXAnchor.constraint(equalTo: fabContainer.centerXAnchor),
            fabShadow.centerYAnchor.constraint(equalTo: fabContainer.centerYAnchor),
            fabShadowWidth, fabShadowHeight,
            fabBody.centerXAnchor.constraint(equalTo: fabContainer.centerXAnchor),
            fabBody.centerYAnchor.constraint(equalTo: fabContainer.centerYAnchor),
            fabBodyWidth, fabBodyHeight,
            fab.leadingAnchor.constraint(equalTo: fabContainer.leadingAnchor),
            fab.trailingAnchor.constraint(equalTo: fabContainer.trailingAnchor),
            fab.topAnchor.constraint(equalTo: fabContainer.topAnchor),
            fab.bottomAnchor.constraint(equalTo: fabContainer.bottomAnchor),
            fabContainer.widthAnchor.constraint(equalToConstant: 54),
            fabContainer.heightAnchor.constraint(equalToConstant: 54),
            fabContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            fabContainer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -92),
        ])
        // 开发者模式横幅（2026-11-08 新增）：36pt 橙条，平时隐藏；见 buildDevBanner。
        buildDevBanner()
    }

    /// 开发者模式横幅：36pt 全宽橙条，文案「开发者模式已开启」＋「进入」按钮＋关闭 ×。
    /// 「进入」打开开发者模式页；× 直接退出开发者模式（清模拟态、恢复外观）。
    /// 显隐与位置由 handleDevModeChanged / setHeaderVisible / viewDidLayoutSubviews 驱动；
    /// 全屏 modal（如设置页）会盖住它，可接受（开发者模式页内自显开关态）。
    private func buildDevBanner() {
        let banner = UIView()
        banner.backgroundColor = BearyColors.orange
        banner.isHidden = !BearyDeveloperMode.shared.isEnabled
        banner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(banner)
        devBannerView = banner

        let label = UILabel()
        label.text = "开发者模式已开启"
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(label)

        let enterButton = UIButton(type: .system)
        enterButton.setTitle("进入", for: .normal)
        enterButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        enterButton.setTitleColor(.white, for: .normal)
        enterButton.addTarget(self, action: #selector(devBannerEnterTapped), for: .touchUpInside)
        enterButton.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(enterButton)

        let closeButton = UIButton(type: .system)
        closeButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 16), for: .normal)
        closeButton.tintColor = .white
        closeButton.accessibilityLabel = "关闭开发者模式"
        closeButton.addTarget(self, action: #selector(devBannerCloseTapped), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(closeButton)

        let top = banner.topAnchor.constraint(equalTo: view.topAnchor, constant: view.safeAreaInsets.top + (headerVisible ? 108 : 0))
        devBannerTopConstraint = top
        NSLayoutConstraint.activate([
            top,
            banner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            banner.heightAnchor.constraint(equalToConstant: 36),
            label.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 16),
            label.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            enterButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -8),
            enterButton.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -8),
            closeButton.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 36),
            closeButton.heightAnchor.constraint(equalToConstant: 36),
        ])
    }

    /// 开发者模式变化：横幅显隐＋位置＋各页内边距同步（各页的 devBannerInset 跟总开关走）。
    @objc private func handleDevModeChanged(_ note: Notification) {
        devBannerView?.isHidden = !BearyDeveloperMode.shared.isEnabled
        updateDevBannerPosition()
        applyHeaderTopInsets()
    }

    /// 底栏消息段角标：通知页每次未读数变化（轻量刷新成功／失败、标已读、
    /// 清场归零）都随 BearyUnreadChanged 发来；失败时旧数保留、stale 为真。
    @objc private func handleUnreadChanged(_ note: Notification) {
        let unread = note.userInfo?["unread"] as? Int ?? 0
        let stale = note.userInfo?["stale"] as? Bool ?? false
        if Thread.isMainThread {
            updateMessageBadge(unread: unread, stale: stale)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.updateMessageBadge(unread: unread, stale: stale)
            }
        }
    }

    /// 底栏消息段角标：有未读才显（>99 显示 99+）；过期态改空心灰
    ///（透明底＋灰描边＋灰字，不占额外空间），数字保留不归零；
    /// 新鲜态恢复蓝底白字。深浅切换时描边色走 bearyDynamicBorderColor 重刷。
    private func updateMessageBadge(unread: Int, stale: Bool) {
        guard let badge = messagesBadgeLabel else { return }
        badge.isHidden = unread <= 0
        badge.text = unread > 99 ? "99+" : "\(unread)"
        if stale {
            badge.backgroundColor = .clear
            badge.layer.bearyDynamicBorderColor = BearyColors.gray
            badge.layer.borderWidth = 1
            badge.textColor = BearyColors.gray
        } else {
            badge.backgroundColor = BearyColors.blue
            badge.layer.bearyDynamicBorderColor = nil
            badge.layer.borderWidth = 0
            badge.textColor = .white
        }
        badge.accessibilityLabel = stale ? String(format: NSLocalizedString("messages.unread_may_not_be_latest_count_format", comment: ""), unread) : String(format: NSLocalizedString("messages.unread_count_format", comment: ""), unread)
    }

    /// 开发者模式横幅位置：顶栏显示时贴顶栏下方，收起时贴安全区顶。
    private func updateDevBannerPosition(animated: Bool = false) {
        guard let top = devBannerTopConstraint else { return }
        let offset = view.safeAreaInsets.top + (headerVisible ? 108 : 0)
        guard top.constant != offset else { return }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                top.constant = offset
                self.view.layoutIfNeeded()
            }
        } else {
            top.constant = offset
            view.layoutIfNeeded()
        }
    }

    @objc private func devBannerEnterTapped() {
        let vc = BearyDeveloperModeViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全站返回手势补齐：dev banner 入口直 present、全屏 + fadeRise，
        // 没有左边缘右滑；改走 EdgeDismiss（slide 右滑入 + 跟手 dismiss；
        // 关闭即原路 dismiss）。对照：设置页内入口走 presentSettingsPage，
        // 已有手势。
        let developerModeEdgeDismiss = BearyEdgeDismissController()
        developerModeEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = developerModeEdgeDismiss
        self.developerModeEdgeDismiss = developerModeEdgeDismiss
        present(vc, animated: true)
    }

    @objc private func devBannerCloseTapped() {
        BearyDeveloperMode.shared.exit(window: view.window)
    }


    /// L3：挂页后把栏覆盖层一次提齐——页 view 在栏之后加入会盖住栏，
    /// 顺序须为：页 < 顶栏 < 底部渐变垫片 < 模糊衬底 < 底栏分段器 < FAB。
    /// 垫片在衬底之下，防双重模糊（2026-11-05 底部渐变改全宽后）。
    private func bringChromeToFront() {
        if let top = topGlass { view.bringSubviewToFront(top) }
        if let banner = devBannerView { view.bringSubviewToFront(banner) }
        if let bottomPad = bottomFadePad { view.bringSubviewToFront(bottomPad) }
        if let blur = bottomBlurView { view.bringSubviewToFront(blur) }
        if let seg = bottomSegmented { view.bringSubviewToFront(seg) }
        if let fab = fabContainerView { view.bringSubviewToFront(fab) }
    }

    /// M21：顶栏钮登录态显隐走 alpha 动画（减动效直设终值）；状态未变时不重播。
    private func setTopButtonVisible(_ button: UIButton, visible: Bool) {
        if visible {
            let wasHidden = button.isHidden
            button.isHidden = false
            syncActionsStackSpacing()
            if UIAccessibility.isReduceMotionEnabled {
                button.alpha = 1
                return
            }
            if wasHidden { button.alpha = 0 }
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState], animations: {
                button.alpha = 1
            })
        } else {
            if button.isHidden { return }
            if UIAccessibility.isReduceMotionEnabled {
                button.alpha = 0
                button.isHidden = true
                syncActionsStackSpacing()
                return
            }
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState], animations: {
                button.alpha = 0
            }) { [weak self] _ in
                if button.alpha == 0 {
                    button.isHidden = true
                    self?.syncActionsStackSpacing()
                }
            }
        }
    }

    /// 顶栏操作组间距：礼物钮藏时 UIStackView 仍保留其两侧各 8pt 间距，
    /// 登录→搜索会变成 16pt；藏时把登录后的间距改 0（0＋8＝8），显时恢复 8。
    /// 登录钮藏时（已登录）登录后的间距落在组首沿、无视觉影响，故只按礼物态取值。
    private func syncActionsStackSpacing() {
        guard let actionsStack = topActionsStack, let loginButton = loginButton else { return }
        actionsStack.setCustomSpacing(giftButton?.isHidden == true ? 0 : 8, after: loginButton)
    }

    /// F5 回顶：我页/搜索页均无公开回顶方法（不编方法名），容器内 BFS 找页级滚动视图——
    /// 页级滚动视图（Profile 的 tableView、Search 的 scrollView）均为 view 的直接子视图，
    /// 嵌套的横向小滚动条在更深层，故 BFS 首个命中的即页级滚动视图。
    private func scrollPageToTop(_ vc: UIViewController?) {
        guard let scrollView = pageScrollView(vc) else { return }
        scrollView.setContentOffset(CGPoint(x: 0, y: -scrollView.contentInset.top), animated: !UIAccessibility.isReduceMotionEnabled)
    }

    /// 再点当前 tab 口径：页级滚动视图 offset 是否已在顶部容差（1pt）内；
    /// 找不到滚动视图时返回 false（走回顶分支，无害 no-op）。
    private func isPageAtTop(_ vc: UIViewController?) -> Bool {
        guard let scrollView = pageScrollView(vc) else { return false }
        return scrollView.contentOffset.y <= -scrollView.contentInset.top + 1
    }

    /// F5 回顶共用：BFS 找页级滚动视图（原 scrollPageToTop 内联逻辑抽出，行为不变）。
    private func pageScrollView(_ vc: UIViewController?) -> UIScrollView? {
        guard let root = vc?.view else { return nil }
        var queue: [UIView] = [root]
        var index = 0
        while index < queue.count {
            let candidate = queue[index]
            index += 1
            if let scrollView = candidate as? UIScrollView, candidate !== root {
                return scrollView
            }
            queue.append(contentsOf: candidate.subviews)
        }
        return nil
    }



    override func viewDidLoad() {
        super.viewDidLoad()
        // 顶栏玻璃根因修复（2026-10-25）：顶栏玻璃帧为 view.top 至安全区+60，页面内容
        // （Feed/各页顶距均为安全区+60）从玻璃下方才开始，玻璃下方本无内容可透；此前容器
        // view.backgroundColor 从未设置，玻璃透出空底色，在浅色下呈约 #D0 灰渐变（截图实测
        // 顶栏带全宽约 208 灰、下方页面内容为纯白）。此处补 BearyColors.bg（动态色：浅色白/
        // 深色黑，深浅切换自动跟随，无需 trait 回调），玻璃透出 bg 而非空底色；tint 仍为网页
        // 口径 52% 不动，玻璃类型、布局尺寸均不动（底栏已改系统分段器）。
        view.backgroundColor = BearyColors.bg
        // 外观存档兜底：建窗时 SceneDelegate 已应用过一次；此处再对已有 window 应用一次
        //（window 已就绪的路径），window 为 nil 时无操作。
        if let window = view.window {
            window.overrideUserInterfaceStyle = bearyUserInterfaceStyle(forThemeMode: UserDefaults.standard.string(forKey: BearyTheme.defaultsKey) ?? "system")
        }
        buildChrome()
        // 开发者模式变化：横幅显隐＋位置＋各页内边距同步（见 handleDevModeChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleDevModeChanged(_:)), name: .bearyDeveloperModeChanged, object: nil)
        // 底栏消息角标：订阅通知页的未读数变化（见 handleUnreadChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleUnreadChanged(_:)), name: BearyNotificationsViewController.unreadChangedNotificationName, object: nil)
        // 初始态：本地有有效会话 cookie 时首帧直接按缓存登录态出（登录钮藏），
        // 后台验出 401 才切游客态；无 cookie 时仍按游客首帧。旧口径“恒按未登录首帧”
        // 会让已登录用户每次重开都先见登录钮、几秒后才翻态，体感即“检测几秒是否登录”。
        // 首帧直设显隐（不走 setTopButtonVisible 的 0.26s 淡入淡出）。
        if SessionManager.shared.hasCachedSession {
            loginButton.isHidden = true
            loginButton.alpha = 0
            giftButton.isHidden = true
        } else {
            giftButton.isHidden = true
        }
        // 首帧礼物即藏（游客／未取到 referral 前）：同步操作组间距，
        // 否则登录→搜索残留礼物两侧各 8pt、共 16pt。
        syncActionsStackSpacing()
        // 冷启动快照先行恢复（2026-11-04）：本地有会话残留（活 cookie 或钥匙串
        // 快照）时，首帧即恢复已登录态，不再等 /me 回包才翻态；弱网/断网时
        // /me 回不来也不退登，旧内容照常从本地缓存出。后台 /me 仍按原口径
        // 校验，401 时走原有清态路径；首帧翻转与数据刷新仍由 /me 回包驱动，
        // 这里只立内存态、藏登录钮、切草稿/图片桶（迁移提示仍由 /me 回包
        // 的 onUserChanged 按原口径弹，不在这里重复）。
        if let cachedUser = SessionManager.shared.restoreCachedUserFromVault() {
            loginButton.isHidden = true
            loginButton.alpha = 0
            // S1：setAccount 只在主线程提交账号，旧文件迁移在后台排队；
            // 迁移提示仍由 /me 回包的 onUserChanged 按原口径弹，不在这里重复。
            BearyDraftStore.setAccount(cachedUser.id)
            BearyImageLoader.shared.setAccount(cachedUser.id)
        }
        // 添加账号守卫落盘恢复（2026-11-28）：App 死在添加账号登录页期间，
        // 内存守卫已丢；落盘份存在且无新会话时按抓拍恢复原会话（游客态、
        // 已有登录态、token 过期时不恢复，见 SessionManager）。
        if let restoredUser = SessionManager.shared.restorePendingAccountAddSessionIfNeeded() {
            loginButton.isHidden = true
            loginButton.alpha = 0
            BearyDraftStore.setAccount(restoredUser.id)
            BearyImageLoader.shared.setAccount(restoredUser.id)
        }
        // 秒开-启动瘦身：先注册首屏信号观察再亮首页——Feed 在 showPage 建页时即可能
        // 走缓存渲染、其静默首拉终结后发信号，观察者必须先于建页存在，否则信号会漏接。
        scheduleDeferredStartupMe()
        // 栏初始即显示（不再等网页首推）；启动落点：直接亮原生列表。
        setBarsVisible(true, animated: false)
        showPage(.home)
        updateStatusBarFromTrait()
        // 登录态：从共享 cookie 恢复（已登录用户不用重登）；变化时刷新顶栏登录钮 / 头像。
        SessionManager.shared.onUserChanged = { [weak self] user in
            self?.applyLoginState(user)
            // 主屏幕小组件：/me 回包即身份／Plus 态确认，重算快照（登录／切号／买 Plus
            // 成功后服务端回包都经此刷新；id 未变时只刷新快照，不触发换号分支）。
            BearyWidgetSnapshotWriter.refresh()
            // 远程推送（2026-11-25，私信）：登录／切号后把本机 token 上报到新账号名下。
            // 必重报（2026-11-28 登记失步修）：服务端删行后旧标记仍以为已上报，
            // 这里无条件再报一次，不只靠 token 变化触发。
            BearyPushNotifications.shared.forceSyncToken()
            guard let self = self else { return }
            // P1-1：首个 /me 回包（成功或 401 映射的 nil）即标记已回包；FAB 若在
            // 等回包，待本次回调走完再恢复（defer 到下一 runloop，防重入）。
            if !self.startupMeResolved { self.startupMeResolved = true }
            if self.composerMeWaitPending {
                DispatchQueue.main.async { [weak self] in self?.resumePendingComposerAfterMe() }
            }
            if self.profileMeWaitPending {
                DispatchQueue.main.async { [weak self] in self?.resumePendingProfileAfterMe() }
            }
            // 登录循环修（401 无限重载）：先记本次用户 id 是否真变了；nil→nil 时
            // 下面三处重载全部跳过，断掉 401→重载→再 401 的循环。
            let userChanged = self.lastUserChangedUserId != user?.id
            self.lastUserChangedUserId = user?.id
            // 补缺 P3-38：账号真变时广播（已用上行去重，重复 /me 不误发；通知页据此复位 seen 水印）。
            if userChanged {
                NotificationCenter.default.post(name: .bearyUserDidChange, object: nil)
            }
            // 账号隔离：冷启动首帧因身份未确认跳过加载（时间线/广场各持
            // identityPendingFirstLoad 标记），/me 回包即身份确认，在此补调
            // 一次读本号桶。id 真变且下方翻转分支会重调时（userChanged 且非
            // 首个回包）不重复——翻转分支的加载会清掉两页的标记；首个回包时
            // 翻转分支被 sessionFlipArmed 早退拦住，由本处补调。
            // /me 网络失败不发 onUserChanged，标记留着、继续停在加载态，
            // 等下一次 /me 或用户手动刷新。
            if !(userChanged && sessionFlipArmed) {
                if let tl = self.timelineVC, tl.isViewLoaded, tl.identityPendingFirstLoad {
                    tl.loadTimelineCachedOrRefresh()
                }
                if let feed = self.feedVC, feed.isViewLoaded, feed.identityPendingFirstLoad {
                    feed.loadCachedFeedOrRefresh()
                }
            }
            // 账号隔离 1/4 号：登录态每次变化先切草稿桶与图片桶（分桶路径
            // 随账号自动切换，内存态不跨账号）；旧全局草稿首启迁移到当前
            // 账号时 toast 明示一次（迁移后旧文件消失，不再触发）。
            // S1：setAccount 只在主线程提交账号，旧文件迁移在后台排队；
            // 同步 Bool 返回已取消，迁移 toast 改由完成回调驱动。
            BearyDraftStore.setAccount(user?.id) { [weak self] migrated in
                if migrated {
                    self?.showToast(message: NSLocalizedString("draftbox.moved_to_current_account", comment: ""))
                }
            }
            BearyImageLoader.shared.setAccount(user?.id)
            // 登录后全量同步落盘：登录成功与冷启动的 refreshMe 都汇到本回调；
            // user != nil 时 kick（同一启动同一账号只跑一次，在途不重复），
            // nil 时复位（下次登录重跑）；放 sessionFlipArmed 早退之前，冷启动也不跳过。
            if let uid = user?.id {
                BearyEntrySync.shared.kickIfNeeded(userId: uid)
            } else {
                BearyEntrySync.shared.noteLoggedOut()
            }
            // 我页 tab 跟账号走：重建判断放 sessionFlipArmed 早退之前——
            // 进程内首个 onUserChanged 也可能是翻转（登录回另一号），
            // 只广播不重建会让 tab 永久停在旧号。判断本身幂等：冷启动
            // 首个 /me 回同一号时 profileBuiltForUserId 与回包 id 相等，
            // 不重建、不多一次加载；其余翻转刷新仍由早退跳过（见 sessionFlipArmed 注释）。
            // 只看 user != nil：首个回包是 nil（401）时沿用旧口径，不重建。
            if user != nil, self.profileVC != nil, self.profileBuiltForUserId != user?.id {
                self.rebuildProfileVC()
            }
            // 首次同步只恢复态：礼物门控由 applyLoginState 从 refreshMe 结果复用，不再单独拉；翻转刷新跳过（见 sessionFlipArmed 注释）。
            if !self.sessionFlipArmed {
                self.sessionFlipArmed = true
                return
            }
            if user != nil {
                // 游客登录后恢复完整 chrome：FAB 在游客态由 setBarsVisible 藏起，
                // 登录本身不切页，故在此显式恢复一次（按当前页重算，.me 等无 FAB 页仍为藏）。
                setBarsVisible(true, animated: BearyMotion.animated(true))
                // S10：礼物门控已由 applyLoginState 从 refreshMe 结果复用，此处不再单独拉。
                // 账号隔离 2 号：我页按建造时账号钉死，账号变化时重建
                //（不限当前页与 gated 态；重建后非我页保持隐藏，见 rebuildProfileVC）。
                // G11 登录翻转刷新：gated 我页重建（新页自拉），其余已建页各走已存在的方法
                //（Feed.refreshFeed / Timeline.reloadTimeline / Notifications.refresh / Profile.reloadProfile，
                // 均经 grep 核实存在，只调已存在的）。已开详情页此处不重拉（无 Detail.refreshEntry
                // 方法，旧注释误写已订正）；详情仅好友引用的异步解锁由 BearyQuoteGate.resolveQuoteFullAccess
                // 回包时复核查看者身份（r29-5），切号后旧回包保持占位、不解锁。
                if self.profileVC != nil, self.profileBuiltForUserId != user?.id {
                    self.rebuildProfileVC()
                } else if self.currentPage == .me && self.profileGated {
                    self.rebuildProfileVC()
                } else if let profile = self.profileVC, profile.isViewLoaded {
                    profile.reloadProfile()
                }
                if userChanged {
                    // 账号隔离：先清时间线日缓存再重载（登录与退出两个方向都覆盖；
                    // 时间线 VC 换账号不重建，只 reload 会先闪出旧账号的日缓存）。
                    // 秒开-本地持久化：切号走缓存优先（新号快照先画 + 静默刷新，
                    // 无快照时该方法内部回落 reloadTimeline），不再强制清表重拉。
                    if let tl = self.timelineVC { tl.clearDayCacheForAccountChange() }
                    if let tl = self.timelineVC, tl.isViewLoaded { tl.loadTimelineCachedOrRefresh() }
                    if let nt = self.notifVC, nt.isViewLoaded { nt.refresh() }
                    if let feed = self.feedVC, feed.isViewLoaded { feed.refreshFeed() }
                }
            } else {
                // 退出翻转：当前页是我页且非 gated 时回首页（原有口径）；其余页各走已存在的方法刷新为游客态。
                if self.currentPage == .me && !self.profileGated {
                    self.showPage(.home)
                }
                if userChanged {
                    // 账号隔离：先清时间线日缓存再重载（登录与退出两个方向都覆盖；
                    // 时间线 VC 换账号不重建，只 reload 会先闪出旧账号的日缓存）。
                    // 秒开-本地持久化：退出翻转同样走缓存优先——登出时本号快照
                    // 已由 SessionManager 清掉，故此处无快照即回落 reloadTimeline
                    //（游客态），不会把旧号快照画给游客；切号到另一已登录号时
                    // 则先画该号自己的快照。
                    if let tl = self.timelineVC { tl.clearDayCacheForAccountChange() }
                    if let tl = self.timelineVC, tl.isViewLoaded { tl.loadTimelineCachedOrRefresh() }
                    if let nt = self.notifVC, nt.isViewLoaded { nt.refresh() }
                    if let feed = self.feedVC, feed.isViewLoaded { feed.refreshFeed() }
                }
                // 游客态隐藏写入口（2026-12-01 Li 定）：退出翻转不切页，FAB 不会
                // 随切页重算——登录翻转分支已有显式恢复，此处对称地重算一次栏显隐，
                // 使 FAB 按新登录态藏起；顶栏搜索钮已由上方的 applyLoginState 藏起。
                setBarsVisible(true, animated: BearyMotion.animated(true))
            }
        }
        // G10 + F7：容器接线 SessionManager.onUnauthorized——401 后 toast“请先登录”，
        // 私密页（消息/时间线/我页）先回首页，再于 1.2 秒后弹登录页（网页同口径的延迟，
        // 让 toast 先可见；回调里校验仍未登录、未切页、无 modal 在前，否则取消，见 U21）。
        // B6 例外取消（2026-11-03 Li 定）：401 触发登录门时也给拒绝震动，与其他失败
        // 一致取 BearyHaptics.rejectionWarning()（warning 档）；震动在 401 回调触发时
        // （与 toast 同时）给，不等 1.2 秒后登录页真正弹出；401 走登录门本身的流程不动。
        SessionManager.shared.onUnauthorized = { [weak self] in
            guard let self = self else { return }
            BearyHaptics.rejectionWarning()
            // 好友第一期：好友段、消息页与会话列表页同属私密页，401 时先回首页。
            if self.currentPage == .notif || self.currentPage == .timeline || self.currentPage == .me || self.currentPage == .friends || self.currentPage == .conversations || self.currentPage == .messages {
                self.showPage(.home)
            }
            self.showToast(message: BearyRepeatedCopy.loginRequired)
            let triggerPage = self.currentPage
            // 登录循环修：已有待触发的自动弹登录定时器时不再排队，避免多个 401
            // 各排一个定时器、关掉一个又弹一个。
            guard !autoLoginPromptPending else { return }
            autoLoginPromptPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self = self else { return }
                self.autoLoginPromptPending = false
                guard SessionManager.shared.isLoggedIn == false,
                      self.currentPage == triggerPage,
                      self.presentedViewController == nil else { return }
                self.presentLogin()
            }
        }
        // G26：refreshMe 网络失败时只 toast，不弹登录页、不按游客渲染
        //（SessionManager 侧网络失败不发 onUserChanged，currentUser 保持旧值）。
        SessionManager.shared.onNetworkUnstable = { [weak self] in
            // P1-1：网络失败同样是 /me 终态（G26：未证实游客），标记已回包；
            // FAB 若在等回包，恢复时见 authUnknown 不弹登录页（只留本 toast）。
            self?.startupMeResolved = true
            if self?.composerMeWaitPending == true {
                DispatchQueue.main.async { [weak self] in self?.resumePendingComposerAfterMe() }
            }
            if self?.profileMeWaitPending == true {
                DispatchQueue.main.async { [weak self] in self?.resumePendingProfileAfterMe() }
            }
            self?.showToast(message: NSLocalizedString("common.network_unstable", comment: ""))
        }
        // 秒开-启动瘦身：启动期 /me 不在此处立即发——已改由 showPage 之前注册的
        // scheduleDeferredStartupMe 调度（首屏信号或 3 秒兜底，见下方两方法）。
        // 原审计 P1-7 的原因 toast 逻辑原样移到 fireStartupMeIfNeeded 的 completion 里。
        // 文字启动图 veil（v3 接线）：viewDidLoad 挂画面（Lottie 未起播时停在第 0 帧，
        // 减动效则直接挂停留帧 53 静帧），viewDidAppear 起播 Lottie → 播完 veil 淡出＋
        // 主页首次揭开错峰；只播一次，modal 回落与热启动不重播。
        installLaunchVeil()
    }

    /// 秒开-启动瘦身：启动期 /me 调度（viewDidLoad 里 showPage 之前调用）。
    /// 观察者与兜底工作项只活到首次触发；触发后两者都清掉，不留常驻监听。
    private func scheduleDeferredStartupMe() {
        feedFirstScreenObserver = NotificationCenter.default.addObserver(
            forName: .bearyFeedFirstScreenDone, object: nil, queue: .main
        ) { [weak self] _ in self?.fireStartupMeIfNeeded() }
        let item = DispatchWorkItem { [weak self] in self?.fireStartupMeIfNeeded() }
        startupMeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: item)
    }

    /// 秒开-启动瘦身：启动期 /me 唯一触发点（首屏信号、3 秒兜底共用）。
    /// 原 viewDidLoad 直发版的审计 P1-7 原因 toast 逻辑原样保留在 completion 里；
    /// 登录态变迁本身仍走 refreshMe → onUserChanged，与旧口径一致，只是更晚发生。
    private func fireStartupMeIfNeeded() {
        guard !startupMeFired, !startupMeResolved else { return }
        startupMeFired = true
        startupMeWorkItem?.cancel()
        startupMeWorkItem = nil
        if let observer = feedFirstScreenObserver {
            NotificationCenter.default.removeObserver(observer)
            feedFirstScreenObserver = nil
        }
        // 审计 P1-7：冷启动 /me 带原因 401（封禁/踢下线/过期）时，登录态变迁
        // 已由 refreshMe 的 authFailure 分支处理（清用户态、翻登录 chrome），
        // 此处只把服务端 message 透传为 toast；无 message 时按 reason 给兜底文案。
        SessionManager.shared.refreshMe { [weak self] result in
            guard case .failure(.authFailure(let reason, let message)) = result else { return }
            let text: String
            if let m = message, !m.isEmpty {
                text = m
            } else if reason == "banned" {
                text = "账号被封禁"
            } else if reason == "kicked" {
                text = "已在其他设备退出，请重新登录"
            } else {
                text = BearyRepeatedCopy.sessionExpiredRelogin
            }
            DispatchQueue.main.async { [weak self] in self?.showToast(message: text) }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 引导时序（v3 接线）：旧顺序先弹引导、后跑 veil——引导虽为 modal 不会被
        // veil 子视图盖住，但 veil 揭开动画会在引导层下空跑；现改为 veil 优先：
        // veil 仍在时由 removeLaunchVeil 完成时触发自动引导，veil 已不在时
        // （已播过／兜底已清）直接触发。
        runLaunchVeilIfNeeded()
        if launchVeilView == nil {
            maybePresentPendingPostRegistrationOnboarding()
            // App 公告栏：veil 已去、注册后引导待办已触发（或已见过/无待办）后检查；拉取失败静默。
            BearyAnnouncementCenter.shared.checkOnLaunch(from: self)
        }
    }

    /// 文字启动图 veil：挂首帧画面（网页 launchVeil 口径：全屏 bg 底、中心偏上 43% 处；
    /// 深浅由当前 trait 定，窗口 overrideUserInterfaceStyle 已含手动主题档位，故手动
    /// 浅/深同样跟随）。Lottie 画布 2135×360 透明底，veil 的 BearyColors.bg 作底色承接。
    /// 播放不在此触发：Lottie 在 viewDidAppear 的 runLaunchVeilIfNeeded 里起播，
    /// 避免首帧与出现时机错开。动画在 viewDidAppear 跑（见 runLaunchVeilIfNeeded 新链路）。
    private func installLaunchVeil() {
        guard launchVeilView == nil else { return }
        let veil = UIView()
        veil.backgroundColor = BearyColors.bg
        // 启动 veil 穿透修复：veil 铺满全屏，旧口径 isUserInteractionEnabled = false
        // （88 包 H4，为解决“挡住点击”而关掉）会让动画期间的点按穿透到底层
        // FAB／底栏／列表——画面上还是启动动画，手指已能点中看不见的按钮，
        // 可能误建日记或误触入口。故 veil 必须可交互以截住点按，但不能长期
        // 拦截：点按即跳过（见 handleLaunchVeilTap），第一次点击只结束 veil，
        // 不触发底层任何操作；veil 清掉后手势随视图移除，之后点按正常落到底层。
        veil.isUserInteractionEnabled = true
        veil.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleLaunchVeilTap)))
        veil.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(veil)
        NSLayoutConstraint.activate([
            veil.topAnchor.constraint(equalTo: view.topAnchor),
            veil.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            veil.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            veil.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        // 标语宽度（107 修复，按屏宽分档，不再 360 一刀切）：
        // 旧口径 min(max(W-64,200),360) 在手机上根本碰不到上限（390-64=326），
        // 在 iPad/大屏上反而把标语压成屏宽三成；且停留帧图是 1920×1080 全幅渲染
        // （墨迹占图宽 89.9%、图高仅 18.1%），以 aspectFit 塞进 2135×360 画布框时
        // 按高适配只剩约 1/3 宽——390 屏上墨迹只剩约 88×10pt，这就是 107 真机
        // “一行很小的细线字”的确定性来源之一（静帧路径）。
        // 新口径：手机档屏宽 - 40；大屏档屏宽 × 0.72、上限 880；高恒按画布比走。
        // 例：390→350×59.0（墨迹约 331×36、线宽约 1.8pt）；430→390×65.8；
        // 820→590×99.6（墨迹约 558×61、线宽约 3.0pt）；1180→850×143.3
        // （墨迹约 803×88、线宽约 4.4pt）。线宽由资产笔宽（10.5–11/2135）定，
        // 手机档线宽仍约 1.8pt——若仍嫌细，须改资产笔宽，尺寸档解决不了。
        let baseWidth = view.bounds.width > 0 ? view.bounds.width : UIScreen.main.bounds.width
        let sloganWidth: CGFloat = baseWidth <= 500 ? max(baseWidth - 40, 260) : min(baseWidth * 0.72, 880)
        let sloganHeight = sloganWidth * 360 / 2135
        let dark = traitCollection.userInterfaceStyle == .dark
        let slogan: UIView
        if UIAccessibility.isReduceMotionEnabled {
            // 减动效：不播 Lottie，直接挂停留帧 53 静帧（不是末帧 89，末帧是空白）。
            // 107 修复：静帧图改 aspectFill + 裁边——图高方向上下空白带被裁掉，
            // 墨迹竖向中心（图高 49.3%）落在框中心附近、墨迹竖向区间（图高
            // 40.3%–58.4%）完全落在可视带内，墨迹宽度回到约 90% 框宽，与 Lottie
            // 路径（墨迹占画布宽 94.5%）基本对齐；旧 aspectFit 是静帧变小的根因。
            let imageView = UIImageView(image: Self.sloganHoldImage(dark: dark))
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            slogan = imageView
        } else {
            // 审计动效组：106KB 标语 JSON 不再主线程同步解析——先挂帧 53
            // 静帧占位（与旧解析失败兜底同一张图），后台线程解析后再换；
            // 解析失败则静帧即最终兜底，并记一行反馈日志（旧失败分支同款）。
            let imageView = UIImageView(image: Self.sloganHoldImage(dark: dark))
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            slogan = imageView
        }
        slogan.isUserInteractionEnabled = false
        slogan.translatesAutoresizingMaskIntoConstraints = false
        veil.addSubview(slogan)
        NSLayoutConstraint.activate([
            slogan.centerXAnchor.constraint(equalTo: veil.centerXAnchor),
            slogan.widthAnchor.constraint(equalToConstant: sloganWidth),
            slogan.heightAnchor.constraint(equalToConstant: sloganHeight),
            // 网页 launchVeil：标语中心落在 43% 高度处。注意：centerY 是位置属性，
            // 只能配另一位置属性——配 .height（尺寸属性）会在 viewDidLoad 直接抛
            // NSInvalidArgumentException 致 SIGABRT（65 包闪退根因，崩溃日志实证）。
            // veil 铺满 view（top = view.top），故 veil.bottom 在 view 坐标系里即 veil 高，
            // centerY = 0.43 × bottom 与原意图完全等价。
            NSLayoutConstraint(item: slogan, attribute: .centerY, relatedBy: .equal,
                               toItem: veil, attribute: .bottom, multiplier: 0.43, constant: 0),
        ])
        launchVeilView = veil
        launchVeilSloganView = slogan
        // 审计动效组：后台解析标语 Lottie（见上）——起播前完成即换上 Lottie
        // 视图；起播后/已清掉则丢弃结果，静帧继续作兜底，不闪换。
        if !UIAccessibility.isReduceMotionEnabled {
            let placeholder = slogan
            let darkValue = dark
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let animation = Self.sloganAnimation(dark: darkValue) else {
                    BearyAppLog.event("launch veil lottie parse failed")
                    return
                }
                DispatchQueue.main.async {
                    guard let self = self, !self.launchVeilPlayed, !self.launchVeilRevealing,
                          self.launchVeilView != nil, self.launchVeilSloganView === placeholder,
                          let veil = self.launchVeilView else { return }
                    let animationView = LottieAnimationView(animation: animation)
                    animationView.backgroundColor = .clear
                    animationView.contentMode = .scaleAspectFit
                    animationView.translatesAutoresizingMaskIntoConstraints = false
                    animationView.isUserInteractionEnabled = false
                    placeholder.removeFromSuperview()
                    veil.addSubview(animationView)
                    NSLayoutConstraint.activate([
                        animationView.centerXAnchor.constraint(equalTo: veil.centerXAnchor),
                        animationView.widthAnchor.constraint(equalToConstant: sloganWidth),
                        animationView.heightAnchor.constraint(equalToConstant: sloganHeight),
                        NSLayoutConstraint(item: animationView, attribute: .centerY, relatedBy: .equal,
                                           toItem: veil, attribute: .bottom, multiplier: 0.43, constant: 0),
                    ])
                    self.launchVeilSloganAnimation = animationView
                    self.launchVeilSloganView = animationView
                }
            }
        }
        view.bringSubviewToFront(veil)
        // 107 修复：删掉 install 时起算的 6 秒绝对兜底——它按 viewDidLoad 计时，
        // 若 viewDidAppear 来得稍迟就会在动画中途清 veil（旧 4 秒截断的前科即
        // 如此）。正常兜底改由 run 里按起播时刻 + 动画时长建（见
        // runLaunchVeilIfNeeded）；此处只留一道 10 秒最后一道兜底，且仅当起播
        // 从未发生（viewDidAppear 始终没来）时才清 veil，绝不截断进行中的动画。
        let lastResort = DispatchWorkItem { [weak self] in
            guard let self = self, !self.launchVeilPlayed else { return }
            self.removeLaunchVeil()
        }
        launchVeilLastResort = lastResort
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: lastResort)
    }

    /// 标语 Lottie：深浅两版分别取 keep_v3_dark / keep_v3_light。
    /// Resources 入包为平铺（与 LottieCrown / LottieEmotes 同款口径），故 forResource
    /// 不带目录名；加载失败返回 nil，调用方走帧 53 静帧兜底。
    private static func sloganAnimation(dark: Bool) -> LottieAnimation? {
        let name = dark ? "keep_v3_dark" : "keep_v3_light"
        guard let path = Bundle.main.path(forResource: name, ofType: "json") else { return nil }
        return LottieAnimation.filepath(path)
    }

    /// 减动效静帧：停留帧 53 的渲染（keep_v3_hold_light/dark.png），与 Lottie
    /// markers 的 `complete`（53 帧）同帧；末帧 89 是空白，绝不能作静帧。
    private static func sloganHoldImage(dark: Bool) -> UIImage? {
        let name = dark ? "keep_v3_hold_dark" : "keep_v3_hold_light"
        guard let path = Bundle.main.path(forResource: name, ofType: "png") else { return nil }
        return UIImage(contentsOfFile: path)
    }

    /// 文字 veil 动画链：Lottie 播完（入场＋停留＋退场，末两帧空白）→
    /// revealHomeWithLaunchVeil 做 veil 原地淡出 0.38s 露主页。
    /// 减动效：静帧已挂好，直接揭开，无错峰。只播一次。
    /// 冷启动判定：install 只在 viewDidLoad 跑一次、launchVeilPlayed 守卫、
    /// veil 清掉后 viewDidAppear 重进不再触发；热启动（前后台切换、modal 回落）
    /// 不经过本函数重播，sceneDidBecomeActive 亦不触 veil。
    /// 冷启动锁解锁后补跑被推迟的 veil 起播（SceneDelegate 锁回调接线）。
    func startDeferredLaunchVeil() {
        guard launchVeilDeferredAfterUnlock else { return }
        launchVeilDeferredAfterUnlock = false
        runLaunchVeilIfNeeded()
    }

    private func runLaunchVeilIfNeeded() {
        guard launchVeilPlayed == false, launchVeilView != nil, launchVeilSloganView != nil else { return }
        // 冷启动锁着时不起播：锁屏已盖住内容，veil 动画留到解锁后补跑；
        // 10 秒最后一道兜底一并取消（它只在“起播从未发生”时清 veil，锁着时
        // viewDidAppear 已来、兜底若跑会把 veil 清掉，补跑将 no-op，虽不透
        // 内容但丢了品牌动画，故锁着时取消兜底、解锁后正常起播）。
        if BearyAppLockManager.shared.isColdLocked {
            launchVeilDeferredAfterUnlock = true
            launchVeilLastResort?.cancel()
            launchVeilLastResort = nil
            return
        }
        launchVeilPlayed = true
        // 起播已发生，install 侧 10 秒最后一道兜底不再需要（其自身亦有
        // !launchVeilPlayed 守卫，此处取消只是不再留悬空任务）。
        launchVeilLastResort?.cancel()
        launchVeilLastResort = nil
        view.layoutIfNeeded()
        // 107 修复：起播时刻把 veil 重新提至最前——install 与 appear 之间若有
        // 懒建页 view 后加入（深链切页等），整页 view 会盖住 veil 使动画在
        // 不可见处空播；起播点重提一次封住这个口子（栏是小件，不受影响）。
        if let veil = launchVeilView { view.bringSubviewToFront(veil) }
        if UIAccessibility.isReduceMotionEnabled {
            removeLaunchVeil()
            return
        }
        guard let animationView = launchVeilSloganAnimation, let animation = animationView.animation else {
            // Lottie 兜底静帧路径：107 修复——旧 0.4s 停留使静帧一闪而过，
            // 解析失败时用户只看到一闪的细线（且旧尺寸下本就极小），极易被
            // 读成“没有动画”；改 1.2s 停留后走同一淡出揭开，静帧本身是可见
            // 的标语而非一闪而过的残影。
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self = self, let veil = self.launchVeilView else { return }
                self.revealHomeWithLaunchVeil(veil: veil)
            }
            return
        }
        // 107 修复：起播显式归零 + 1 倍速 + 从动画首帧播起（旧代码只传了
        // fromFrame: 0，未显式复位 currentFrame/速度；任一残留态都会让
        // 逐笔描出从中断帧开始或以非 1 倍速跑完，用户侧即“没看到描出”）。
        // 另建起播相对兜底：动画时长 + 0.4s 淡出 + 1.0s 余量，到时 veil
        // 仍在且未在揭开中才补揭开——完成回调丢失/渲染卡住时 veil 不会
        // 久留；正常播完则完成回调先揭开，兜底因 veil 已空/揭开中而 no-op。
        animationView.currentFrame = animation.startFrame
        animationView.animationSpeed = 1
        let startFrame = animation.startFrame
        let endFrame = animation.endFrame
        let playDuration = max((endFrame - startFrame) / CGFloat(animation.framerate), 0)
        animationView.play(fromFrame: startFrame, toFrame: endFrame, loopMode: .playOnce) { [weak self] _ in
            guard let self = self, let veil = self.launchVeilView else { return }
            self.revealHomeWithLaunchVeil(veil: veil)
        }
        let timeout = DispatchWorkItem { [weak self] in
            guard let self = self, let veil = self.launchVeilView, !self.launchVeilRevealing else { return }
            self.revealHomeWithLaunchVeil(veil: veil)
        }
        launchVeilPlayTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + playDuration + 1.4, execute: timeout)
    }

    /// 启动 veil 点按跳过：第一次点击只结束 veil，绝不穿透到底层。
    /// veil 可交互（见 installLaunchVeil），点按命中 veil 自身而非底层按钮；
    /// 此处不直接 remove，而是走与自然播完／起播兜底同一条 reveal→remove
    /// 解锁流程（0.38s 淡出、引导补触发），
    /// 不另起一条跳过路径。揭开进行中再次点按由 reveal 的
    /// launchVeilRevealing 守卫挡下（0.38s 淡出内点按仍被 veil 截住，不穿透）；
    /// veil 清掉后手势随视图移除，之后点按正常落到底层。
    /// 起播前点按（viewDidAppear 未到）同样走 reveal：remove 会取消两路兜底，
    /// 且 launchVeilView 已空使后续 runLaunchVeilIfNeeded no-op，不会重播。
    @objc private func handleLaunchVeilTap() {
        guard let veil = launchVeilView else { return }
        revealHomeWithLaunchVeil(veil: veil)
    }

    /// 审计第二阶段推荐 A：veil 原地淡出 0.38s＋主页首次揭开错峰。
    /// 淡出完成 → removeLaunchVeil。
    /// 揭开时机按时间走，绝不为等内容加载而延长 veil：内容未到时快照为空，
    /// 只淡 veil，不延迟。错峰只做首次揭开：快照只取揭开瞬间已渲染的首屏
    /// 卡片行（按纵向排序，自上而下错峰），后续加载的行不在快照里、正常出现
    /// 不补动效；本函数只随 runLaunchVeilIfNeeded 跑一次，刷新／切 tab 不重播。
    /// 接线收敛在本文件内：Feed 的 tableView 为私有，不改 Feed 渲染链路，
    /// 只在 feedVC 视图子树里找 UITableView、取其 visibleCells 快照。
    private func revealHomeWithLaunchVeil(veil: UIView) {
        // 107 修复：起播完成回调与起播相对兜底只揭开一次（见 launchVeilRevealing）。
        guard !launchVeilRevealing else { return }
        launchVeilRevealing = true
        // 审计动效组：点按跳过同样走减动效门控——减动效时直出终值，不播
        // 0.38s 淡出与卡片错峰（自然起播路径已有减动效早退，此处补点按路径）。
        // 卡片此前未被藏起（藏起在下方才做），故终值即现状；音效不门控减动效。
        if UIAccessibility.isReduceMotionEnabled {
            topLogoButton?.alpha = 1
            removeLaunchVeil()
            return
        }
        var cards: [UIView] = []
        if let feedView = feedVC?.view, let table = findTableView(in: feedView) {
            cards = table.visibleCells.compactMap { $0 as? BearyDiaryCardCell }
                .sorted { $0.frame.minY < $1.frame.minY }
        }
        let logoButton = topLogoButton
        logoButton?.alpha = 0
        for card in cards {
            card.alpha = 0
            card.transform = CGAffineTransform(translationX: 0, y: 10)
        }
        UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut], animations: {
            veil.alpha = 0
            logoButton?.alpha = 1
        }) { [weak self] _ in self?.removeLaunchVeil() }
        for (i, card) in cards.enumerated() {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0.05 + Double(i) * 0.05, options: [.curveEaseOut], animations: {
                card.alpha = 1
                card.transform = .identity
            })
        }
    }

    /// 在视图子树里找第一张 UITableView（仅供 revealHomeWithLaunchVeil 快照首屏行）。
    private func findTableView(in root: UIView) -> UITableView? {
        if let table = root as? UITableView { return table }
        for sub in root.subviews {
            if let table = findTableView(in: sub) { return table }
        }
        return nil
    }

    private func removeLaunchVeil() {
        // 107 修复：清 veil 时一并取消两路兜底任务，防悬空任务在 veil 已空后
        // 又触发一次揭开/清场（remove 本身幂等，但悬空任务无谓且难查）。
        launchVeilPlayTimeout?.cancel()
        launchVeilPlayTimeout = nil
        launchVeilLastResort?.cancel()
        launchVeilLastResort = nil
        launchVeilRevealing = false
        launchVeilView?.removeFromSuperview()
        launchVeilView = nil
        launchVeilSloganView = nil
        launchVeilSloganAnimation = nil
        // veil 完成点（正常揭开／减动效／兜底三路汇合）：viewDidAppear 里因
        // veil 仍在而未触发的注册后引导待办，在此补触发；重复调用由
        // presentedViewController == nil 与 seen/pending 守卫挡下。
        maybePresentPendingPostRegistrationOnboarding()
        // App 公告栏：与自动引导同一点触发，拉取每进程只发一次、重复调用走缓存。
        BearyAnnouncementCenter.shared.checkOnLaunch(from: self)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            updateStatusBarFromTrait()
        }
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            updateMessagesBadgeGeometry()
        }
    }

    /// 状态栏跟随系统深浅：深色 → 浅字，浅色 → 深字。
    private func updateStatusBarFromTrait() {
        let style: UIStatusBarStyle = (traitCollection.userInterfaceStyle == .dark) ? .lightContent : .darkContent
        if currentStatusBarStyle != style {
            currentStatusBarStyle = style
            setNeedsStatusBarAppearanceUpdate()
        }
    }

    /// 22(b) Plan A：header 只在首页出现（调用点不变：showPage 只在首页传 true，
    /// setBarsVisible 的 headerTarget 同样只在首页为真），显隐只改顶栏自身的
    /// transform + alpha——显示 = 位移归零 + alpha 1，收起 = 整块上移自身高度 +
    /// alpha 0 + 不可点。高度约束恒为安全区顶 + 108 不再动，显隐不再改各页
    /// contentInset，动画块里不再 layoutIfNeeded：动画期间零布局，内容不跳，
    /// 也不再有每帧改 inset 触发的重新布局开销。顶栏是覆盖层（页框本就贴
    /// view.top），恒占位不挤页。减动效分支保留：直设终值。
    /// 注意：本函数不再调 applyHeaderTopInsets；布局纠正（旋转/分屏/首建）
    /// 仍走 viewDidLayoutSubviews 与各页懒建初值，各页顶距只认各自恒定态，
    /// 真机须复核首访他页顶距是否在交叉淡入内干净收敛（见提交说明）。
    private func setHeaderVisible(_ visible: Bool, animated: Bool) {
        headerVisible = visible
        // 上移量取顶栏自身当前高度（布局后即安全区顶 + 60）；未布局时
        // bounds 仍为 buildChrome 初值 60，退回安全区顶 + 60 换算。
        let hideOffset = topGlass.bounds.height > 0 ? topGlass.bounds.height : view.safeAreaInsets.top + 60
        let targetTransform = visible ? CGAffineTransform.identity : CGAffineTransform(translationX: 0, y: -hideOffset)
        topGlass.isUserInteractionEnabled = visible
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
                self.topGlass.transform = targetTransform
                self.topGlass.alpha = visible ? 1 : 0
            })
        } else {
            topGlass.transform = targetTransform
            topGlass.alpha = visible ? 1 : 0
        }
        // 开发者模式横幅：跟顶栏显隐走（显示时贴顶栏下方，收起时贴安全区顶）。
        updateDevBannerPosition(animated: animated)
    }

    /// 顶栏透度批：各页顶距只认各自的恒定态，与当前选中页无关——首页恒显示态
    /// （内容区预留顶栏 108pt），他页恒收起态 0（顶栏只在首页出现，从不盖在他页上）。
    /// 此前向所有已建页广播当前页的值（`visible: page == .home`），切页时会把正在
    /// 淡出的离场页顶距翻掉（消息页 0→60 瞬间下移，顶栏与列表一起跳；反向首页的
    /// contentInset 也会在淡出中塌掉 108pt）。故只在布局纠正点（旋转/分屏、开发者
    /// 横幅开关）把各页收敛到各自恒定态；切页时只准备入场页，见 applyHeaderTopInsetForPage。
    /// 只发已建页（常驻/已懒建），未建页在 ensure* 创建时按各自恒定态取初值。
    /// 占位页无滚动视图、内容居中，不发内边距（其居中偏移见 BearyPlaceholderViewController）。
    private func applyHeaderTopInsets() {
        feedVC?.applyHeaderTopInset(visible: true)
        notifVC?.applyHeaderTopInset(visible: false)
        timelineVC?.applyHeaderTopInset(visible: false)
        profileVC?.applyHeaderTopInset(visible: false)
        userVC?.applyHeaderTopInset(visible: false)
        searchVC?.applyHeaderTopInset(visible: false)
        friendsVC?.applyHeaderTopInset(visible: false)
        conversationsVC?.applyHeaderTopInset(visible: false)
        messagesVC?.applyHeaderTopInset(visible: false)
    }

    /// 切页入场准备：只给入场页发一次顶距（首页显示态、他页收起态），在淡入开始前
    /// 把它的布局定好；离场页保持原样直到淡出结束，不碰。
    private func applyHeaderTopInsetForPage(_ page: ContainerPage) {
        switch page {
        case .home: feedVC?.applyHeaderTopInset(visible: true)
        case .notif: notifVC?.applyHeaderTopInset(visible: false)
        case .timeline: timelineVC?.applyHeaderTopInset(visible: false)
        case .me: profileVC?.applyHeaderTopInset(visible: false)
        case .user: userVC?.applyHeaderTopInset(visible: false)
        case .search: searchVC?.applyHeaderTopInset(visible: false)
        case .friends: friendsVC?.applyHeaderTopInset(visible: false)
        case .conversations: conversationsVC?.applyHeaderTopInset(visible: false)
        case .messages: messagesVC?.applyHeaderTopInset(visible: false)
        }
    }

    /// 写入口（FAB）是否对当前登录态开放（2026-12-01 Li 定：游客态隐藏写日记入口）。
    /// 显式游客恒关；被动未登录（401／退出）在身份确认后关；冷启动首个 /me
    /// 未回包前不断定（identityResolved 为 false 时保持旧态），防已登录用户
    /// 启动瞬间 FAB 先藏后显闪烁——与 applyLoginState 的 authUnknown 守卫同口径。
    private var isComposeEntryAllowedByLoginState: Bool {
        if SessionManager.shared.isGuestMode { return false }
        if SessionManager.shared.isLoggedIn { return true }
        return !SessionManager.shared.identityResolved
    }

    /// 栏显隐：动画可中断、可交互，reduced-motion 下直接设终值（与原栏动画同口径）。
    private func setBarsVisible(_ visible: Bool, animated: Bool) {
        // 52 批：header 高度走 setHeaderVisible——首页才显示、他页恒收起（各页 setChromeHidden(false)
        // 强制显示调用至此即按新规则收敛：他页只恢复底栏分段器，不恢复 header；
        // C5-B：FAB 亦只在首页/时间线恢复，他页不恢复）。
        // A1-1（搜索回首页不打断顶栏动画）：若再以 animated:false 调 setHeaderVisible，
        // 会立即 layoutIfNeeded 把 showPage 刚启动的 0.26s 顶栏动画首帧硬切到终态；
        // 目标与当前 headerVisible 一致时跳过（动画继续走完），底栏/FAB 恢复仍按原口径走。
        let headerTarget = visible && currentPage == .home
        if headerTarget != headerVisible {
            setHeaderVisible(headerTarget, animated: animated)
        }
        // C5-B 折中（Li 亲口限定，4 段底栏、移除 FAB 均不做）：FAB 仅首页与
        // 时间线显示，“我”/消息页自动隐藏、切回即恢复。底栏 3 段官方分段器、
        // 顶栏只在首页、玻璃 52 tint 一律不动；非 tab 页（他人主页等）同样
        // 无 FAB（“仅”口径）。滚隐/恢复、搜索藏栏仍走同一条，恢复时按当前
        // 页重算 FAB，不再与底栏同进退。启动时 currentPage 尚为 nil，首个
        // setBarsVisible(true) 先藏 FAB，随后 showPage(.home) 末尾的恢复
        // 调用即按首页重算为可见，首帧不留残态。
        // 远程开关：publish 关掉时 FAB 隐藏（写新入口关闭）；点按拦截仍在 presentComposer 兜底。
        let fabVisible = visible && (currentPage == .home || currentPage == .timeline) && isComposeEntryAllowedByLoginState && !BearyForceUpdateCenter.shared.isFeatureDisabled(.publish)
        let applyBars = {
            if let seg = self.bottomSegmented {
                seg.alpha = visible ? 1 : 0
                seg.accessibilityElementsHidden = !visible
                seg.transform = visible ? .identity : CGAffineTransform(translationX: 0, y: 80)
            }
            // 角标挂在分段器名下，随栏同进退（藏栏时一起下去，恢复时一起回来），
            // 不另设 alpha/transform（与分段器同设会双倍位移）。
            self.bottomBlurView?.alpha = visible ? 1 : 0
            self.bottomBlurView?.transform = visible ? .identity : CGAffineTransform(translationX: 0, y: 80)
            self.bottomFadePad?.alpha = visible ? 1 : 0
            self.bottomFadePad?.transform = visible ? .identity : CGAffineTransform(translationX: 0, y: 80)
            self.fabContainerView?.alpha = fabVisible ? 1 : 0
            self.fabContainerView?.transform = fabVisible ? .identity : CGAffineTransform(translationX: 0, y: 80)
        }
        if !animated || UIAccessibility.isReduceMotionEnabled {
            applyBars()
        } else {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: applyBars)
        }
        bottomSegmented?.isUserInteractionEnabled = visible
        fabContainerView?.isUserInteractionEnabled = fabVisible
        // 模糊衬底永不参与触摸（isUserInteractionEnabled 恒 false），不在此同步，
        // 否则衬底会在显示时吞掉下方内容的触摸。
    }

    /// FAB 长按拖动变形：长按落点为锚点，跟手位移 + 沿拖动方向拉伸。
    /// 扫 bug 第 5 项：形变改走本体与阴影自身的 transform（旋转 + 沿拖动方向
    /// 拉伸、垂直微缩），尺寸约束恒 54×54 不再改动，全程不触发布局；
    /// 容器 transform 只负责跟手指平移；按钮不形变，加号保持端正清晰。
    /// 旧风险已随实色体消除：55 批只改容器 transform 时真机上玻璃边缘不跟形变
    /// （Li 2026-10-26 实证），这就是后来改走尺寸约束的原因；视觉清单第 12 项
    /// 后 FAB 本体已是实色体，不存在玻璃模糊层跟不上的问题，形变真机仍必验形状。
    /// 松手弹簧回锚点，不改变常驻位置、不持久化。拖动中途栏显隐
    /// 若改写容器 transform，下一次 setBarsVisible 会重新收敛，不留残态。
    /// 点按优先（2026-10-27 FAB 死钮修法）：长按识别（0.25s）会取消按钮触摸，
    /// 慢按不动时 touchUpInside 永不触发，故 .ended 里没拖过即补开编辑器；
    /// 判据只看本次是否真的拖动（位移 > 8pt），不看按住时长。
    @objc private func fabLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard let container = fabContainerView else { return }
        // 形变辅助（扫 bug 第 5 项）：本体与阴影同 transform（先沿本地轴拉伸/
        // 微缩、再转到拖动方向，故拉伸轴即拖动方向）；缺任一层时另一层仍照常
        // 形变、平移不受影响。尺寸约束与 cornerRadius 一律不动（恒 54×54/27，
        // 圆角随 transform 等比缩放）；拖动中不新增 alpha 变化，形变只走
        // transform，仍在 transform/opacity 动效预算内。
        // 本体已是实色体，玻璃跟不上形变的旧风险不再适用（见本函数文档注释）。
        func applyDeform(scaleX: CGFloat, scaleY: CGFloat, angle: CGFloat) {
            let deform = CGAffineTransform(rotationAngle: angle).scaledBy(x: scaleX, y: scaleY)
            self.fabBodyView?.transform = deform
            self.fabShadowView?.transform = deform
        }
        switch gesture.state {
        case .began:
            fabDragAnchor = gesture.location(in: view)
            fabDragging = true
            fabDraggedThisTouch = false
        case .changed:
            guard fabDragging, let anchor = fabDragAnchor else { return }
            let point = gesture.location(in: view)
            let tx = point.x - anchor.x
            let ty = point.y - anchor.y
            let len = hypot(tx, ty)
            // 点按优先的唯一判据：位移 > 8pt 才算本次真的拖动（与下方 4pt 的形变门限无关）。
            if len > 8 { fabDraggedThisTouch = true }
            if len < 4 {
                container.transform = fabPressedState ? CGAffineTransform(scaleX: 0.93, y: 0.93) : .identity
                applyDeform(scaleX: 1, scaleY: 1, angle: 0)
                return
            }
            // 沿拖动方向拉伸、垂直方向微缩（参数与 55 批一致：拉伸上限 30%、微缩上限 12%）。
            let angle = atan2(ty, tx)
            let sx = 1 + min(0.30, len / 400)
            let sy = 1 - min(0.12, len / 800)
            container.transform = CGAffineTransform(translationX: tx, y: ty)
            applyDeform(scaleX: sx, scaleY: sy, angle: angle)
        case .ended, .cancelled, .failed:
            // 点按优先：先记下本次是正常松手还是中途取消/失败、是否拖过，再统一复位。
            let wasEnded = (gesture.state == .ended)
            let wasDragged = fabDraggedThisTouch
            fabDragAnchor = nil
            fabDragging = false
            let resetDeform = {
                container.transform = .identity
                applyDeform(scaleX: 1, scaleY: 1, angle: 0)
            }
            if UIAccessibility.isReduceMotionEnabled {
                resetDeform()
            } else {
                // 扫 bug 第 3 项：松手回弹弹簧 0.5s → 0.30s（#476 已定），三档收敛 #1414 后走 BearyMotion.normal 0.26s（阻尼 0.7、初速度 0 不变），
                // 只求回得更快、不拖沓；仍保留弹簧感，不改成生硬的线性复位。
                // #479 合入解冲突：取主线 0.30s（#476 已定），本支其余（门限 0.25s + 形变 transform）全部保留。
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
                    resetDeform()
                })
            }
            // 慢按补开：长按识别已取消按钮触摸，touchUpInside 永不触发；
            // 正常松手且没拖过 = 一次点按，在此补开编辑器。拖过、中途取消、
            // 识别失败（快点已走按钮路径）均不补开。同一次触摸里 touchUpInside
            // 与 .ended 互斥，故与快点路径不会重复开两次。
            if wasEnded && !wasDragged { BearySoundPlayer.play(.fabPop); presentComposer() }
            // 下一 runloop 再清：保证 didTapWrite 开头的检查（若其触发）仍能看到标志。
            DispatchQueue.main.async { self.fabDraggedThisTouch = false }
        default:
            break
        }
    }

    /// 栏显隐容器 API（清单第 2 项容器侧）：首页／时间线／个人主页的滚动回调调此方法；
    /// 52 批：hidden=false 时底栏分段器与 FAB 恢复，header 只在首页恢复（他页恒收起）；hidden=true 时 header 高度塌掉 + 底栏藏起。
    func setChromeHidden(_ hidden: Bool, animated: Bool) { setBarsVisible(!hidden, animated: animated) }

    /// 底栏填色覆盖层搭建（只在 buildChrome 调一次）：四段常驻描边图，填色版另挂
    /// 四层覆盖（见 bottomFillOverlays），遮罩初始按当前滑块位置算；角标随后才建，
    /// 天然压在覆盖层之上（updateMessagesTabBadge 显出时还会再提层）。搭建后不再
    /// 调 setImage，内部重排不会再把段图标画到角标之上（旧提层逻辑随换图一起撤掉）。
    private func setupBottomFillOverlays() {
        guard let seg = bottomSegmented else { return }
        for index in 0..<4 {
            let pair = tabOutlineIcons[index]
            seg.setImage(segmentIcon(named: pair.0, officialFallback: pair.1), forSegmentAt: index)
        }
        for index in 0..<4 {
            let overlay = UIImageView(image: segmentIcon(named: tabFilledIcons[index], officialFallback: tabFilledIcons[index]))
            // 填色跟主题：浅色黑、深色白（BearyColors.ink 为动态色，换主题自动跟）。
            overlay.tintColor = BearyColors.ink
            overlay.isUserInteractionEnabled = false
            overlay.isAccessibilityElement = false
            overlay.translatesAutoresizingMaskIntoConstraints = false
            seg.addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.widthAnchor.constraint(equalToConstant: 24),
                overlay.heightAnchor.constraint(equalToConstant: 24),
                overlay.centerXAnchor.constraint(equalTo: seg.leadingAnchor, constant: (CGFloat(index) + 0.5) * 72),
                overlay.centerYAnchor.constraint(equalTo: seg.centerYAnchor),
            ])
            let mask = CALayer()
            mask.backgroundColor = UIColor.black.cgColor
            overlay.layer.mask = mask
            bottomFillOverlays.append(overlay)
        }
        updateBottomFillMasks()
    }

    /// 底栏选中填色（Li 2026-11-22 定，2026-11-28 改跟滑块实时位置，2026-11-30
    /// 再改按滑块边缘实时裁剪）：四段描边图常驻，填色靠覆盖层＋遮罩（见
    /// bottomFillOverlays）；每帧按 capsuleSliderX 重算各段遮罩框：滑块矩形与
    /// 该段图标框的交集。点按切换（valueChanged）、手指拖动
    /// （bottomSegmentTrackingChanged）、程序化同步（updateTabSelection）三路
    /// 都调这里；遮罩改走 CATransaction 关隐式动画，否则 mask.frame 每帧带 0.25s
    /// 默认动画、填色边缘会拖在滑块后面。选中底色、尺寸、位置与回顶／刷新手势
    /// 一律不动。
    private func updateBottomFillMasks() {
        guard let seg = bottomSegmented, seg.bounds.width > 0 else { return }
        guard bottomFillOverlays.count == 4 else { return }
        let segmentWidth = seg.bounds.width / 4
        let pillRect: CGRect?
        if let sliderX = capsuleSliderX {
            pillRect = CGRect(x: sliderX - capsuleHalfWidth, y: 0, width: capsuleHalfWidth * 2, height: seg.bounds.height)
        } else {
            pillRect = nil
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, overlay) in bottomFillOverlays.enumerated() {
            let iconFrame = CGRect(
                x: (CGFloat(index) + 0.5) * segmentWidth - 12,
                y: (seg.bounds.height - 24) / 2,
                width: 24, height: 24
            )
            if overlay.layer.mask == nil {
                let mask = CALayer()
                mask.backgroundColor = UIColor.black.cgColor
                overlay.layer.mask = mask
            }
            guard let pill = pillRect else {
                overlay.isHidden = true
                continue
            }
            let visible = pill.intersection(iconFrame)
            guard !visible.isNull, visible.width > 0 else {
                overlay.isHidden = true
                continue
            }
            overlay.isHidden = false
            overlay.layer.mask?.frame = overlay.convert(visible, from: seg)
        }
        CATransaction.commit()
    }

    /// 滑块滑动时让填色跟滑块走：滑块中心从当前位置向目标段中心插值，遮罩每帧
    /// 跟滑块中心重算（见 updateBottomFillMasks），填色边缘即滑块边缘。
    /// 点按／程序化切换都走这里；减动效或栏未布局时直接落到目标段（无滑动，填色也无延迟）。
    /// 连续点按会从滑块当前位置重开插值，不会跳回起点；to 为 nil 时滑块消失、
    /// 四段全描边（noSegment）。
    private func animateCapsuleFill(to: Int?) {
        capsuleDisplayLink?.invalidate()
        capsuleDisplayLink = nil
        guard let to = to else {
            capsuleSliderX = nil
            updateBottomFillMasks()
            return
        }
        guard let seg = bottomSegmented, seg.bounds.width > 0,
              !UIAccessibility.isReduceMotionEnabled else {
            // 注意：guard else 里 seg 不在作用域内（Swift 规则），须重绑一次。
            if let seg = bottomSegmented {
                capsuleSliderX = segmentCenterX(to, in: seg)
            }
            updateBottomFillMasks()
            return
        }
        let toX = segmentCenterX(to, in: seg)
        let fromX = capsuleSliderX ?? toX
        guard fromX != toX else {
            capsuleSliderX = toX
            updateBottomFillMasks()
            return
        }
        capsuleAnimFromX = fromX
        capsuleAnimTo = to
        capsuleAnimStart = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(capsuleFillDisplayLinkTick(_:)))
        link.add(to: .main, forMode: .common)
        capsuleDisplayLink = link
    }

    /// 第 index 段的段中心 x（分段器坐标；四段等宽，栏宽 288 恒定）。
    private func segmentCenterX(_ index: Int, in seg: UISegmentedControl) -> CGFloat {
        (CGFloat(index) + 0.5) * (seg.bounds.width / 4)
    }

    @objc private func capsuleFillDisplayLinkTick(_ link: CADisplayLink) {
        guard let seg = bottomSegmented, seg.bounds.width > 0 else {
            link.invalidate()
            capsuleDisplayLink = nil
            return
        }
        // 滑块滑动走 BearyMotion.normal（0.26s，与系统分段器指示器动画同量级，
        // 余弦 easeInOut）；每帧按插值出的滑块中心重算遮罩，填色边缘与滑块边缘
        // 同步移动。系统指示器本身不可探测（不碰私有视图），中心位置沿用 11-28
        // 支的模型（段中心间插值），与系统动画同量级。
        let duration: CFTimeInterval = BearyMotion.normal
        let progress = min(1, max(0, (CACurrentMediaTime() - capsuleAnimStart) / duration))
        let eased = 0.5 - 0.5 * cos(.pi * progress)
        let toX = segmentCenterX(capsuleAnimTo, in: seg)
        let x = capsuleAnimFromX + (toX - capsuleAnimFromX) * CGFloat(eased)
        capsuleSliderX = x
        updateBottomFillMasks()
        if progress >= 1 {
            link.invalidate()
            capsuleDisplayLink = nil
            capsuleSliderX = toX
            updateBottomFillMasks()
        }
    }

    /// 手指在底栏上拖动时填色跟手指走：滑块中心即手指 x，遮罩每帧重算，填色
    /// 边缘贴着滑块边缘扫过图标；手指离开后滑块滑回已选段（valueChanged 已发时
    /// 跟新选段；取消时跟旧选段）。
    private func bottomSegmentTrackingChanged(_ x: CGFloat?) {
        guard let seg = bottomSegmented, seg.bounds.width > 0 else { return }
        guard let x = x else {
            let committed: Int? = seg.selectedSegmentIndex == UISegmentedControl.noSegment ? nil : seg.selectedSegmentIndex
            // 若已有向同一目标的滑动在跑，不重开（valueChanged 刚发的滑动即此情形）。
            if capsuleDisplayLink != nil && capsuleAnimTo == (committed ?? -1) { return }
            animateCapsuleFill(to: committed)
            return
        }
        capsuleDisplayLink?.invalidate()
        capsuleDisplayLink = nil
        capsuleSliderX = min(max(x, 0), seg.bounds.width)
        updateBottomFillMasks()
    }

    /// 底栏选中态：分段器选段与 currentPage 双向同步。当前页不是 tab（搜索 /
    /// 铃铛 / 邀请 / 个人主页）时选段置 noSegment，对应旧“全部灰色、无 pill”口径。
    /// 铃铛页（.notif）无 tab，置 noSegment；消息页（.messages）与好友列表页
    /// （.friends，同属消息段子页）均对应底栏第 3 段。
    /// 程序化设 selectedSegmentIndex 不发 valueChanged，不会与点按手势重入。
    private func updateTabSelection() {
        guard let seg = bottomSegmented else { return }
        let index: Int
        switch currentPage {
        case .timeline: index = 0
        case .home: index = 1
        case .friends, .messages: index = 2
        case .me: index = 3
        default: index = UISegmentedControl.noSegment
        }
        if seg.selectedSegmentIndex != index {
            seg.selectedSegmentIndex = index
            animateCapsuleFill(to: index == UISegmentedControl.noSegment ? nil : index)
        }
    }

    /// 登录态 → 顶栏：已登录显礼物钮、藏登录钮；未登录反之（消息入口只剩底栏消息段）。
    /// M21：显隐走 alpha 动画（setTopButtonVisible，减动效直设终值）。
    private func applyLoginState(_ user: MeUser?) {
        // 游客模式（只读）：顶栏只留登录；搜索与礼物隐藏（2026-12-01 Li 定：
        // 游客态隐藏搜索入口——此前“搜索是‘看’的延伸、游客开放”的口径作废，
        // 搜索页本身不动，服务端另对匿名回 401 兜底；FAB 由 setBarsVisible
        // 的游客分支隐藏）。
        // 放 authUnknown 守卫之前：游客态不依赖 /me 结果。
        if SessionManager.shared.isGuestMode {
            setTopButtonVisible(loginButton, visible: true)
            setTopButtonVisible(giftButton, visible: false)
            setTopButtonVisible(searchButton, visible: false)
            // 审计 P0-1：游客不承接任何账号的拉黑表（防上个账号的表漏到游客身份）。
            BearyBlockedStore.clear()
            return
        }
        // G26：登录态未知（网络失败）时不按游客渲染，保持旧顶栏。
        // 401 与显式退出都会先清 authUnknown，故此守卫不影响真实登出/过期路径。
        if user == nil && SessionManager.shared.authUnknown { return }
        setTopButtonVisible(loginButton, visible: user == nil)
        // A4：礼物钮仅登录且 referral.enabled 时显（enabled 由 applyLoginState 从 refreshMe 的 user.referral 取值，不再单独拉取）。
        // S10：refreshMe 失败时 onUserChanged 不触发，旧值自然保留，不按关闭处理。
        // “不再提示”后永久隐藏（isHomeInvitePromptDismissed），入口只留 Plus 页。
        if let user = user { referralEnabled = user.referral?.enabled ?? false }
        // 远程开关：invite 关掉时礼物钮隐藏（邀请入口关闭）；点按拦截仍在 presentInvite 兜底。
        setTopButtonVisible(giftButton, visible: user != nil && referralEnabled && !Self.isHomeInvitePromptDismissed && !BearyForceUpdateCenter.shared.isFeatureDisabled(.invite))
        // 搜索入口只对登录用户显示（2026-12-01 Li 定）：被动未登录（401／退出）
        // 同样隐藏；authUnknown 守卫在上方已拦住未证实游客，冷启动不闪隐。
        setTopButtonVisible(searchButton, visible: user != nil)
        if user == nil {
            referralEnabled = false
            // 审计 P0-1：退出后清拉黑缓存（防漏到下个账号；下次登录时 refresh 重拉）。
            BearyBlockedStore.clear()
            return
        }
        // 审计 P0-1：登录后拉全量拉黑表，供详情/主页入口同步比对（点按路径不发网络）。
        BearyBlockedStore.refresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 旋转/多任务改 bounds 时重算桌面式（iPad 旋转不改 size class，trait 回调靠不住，以 bounds 为准）
        updateDesktopLayout()
        // 22(b) Plan A：顶栏高恒为安全区顶 + 108（显隐不再塌高）；安全区变化
        // （旋转/分屏）时恒纠正高度，收起态同步把上移量纠正为新高度，
        // 否则 transform 仍是旧高度、顶栏会露出半截。
        // 高 = 安全区顶 + 108 + 顶边推出量：底边仍为安全区顶 + 108 不变。
        if let heightConstraint = topHeightConstraint {
            let corrected = view.safeAreaInsets.top + 108 + topGlassTopOvershoot
            if heightConstraint.constant != corrected { heightConstraint.constant = corrected }
            if !headerVisible {
                topGlass.transform = CGAffineTransform(translationX: 0, y: -corrected)
            }
        }
        // 开发者模式横幅：安全区顶变了（旋转/分屏），位置跟变。
        updateDevBannerPosition()
        // 底栏填色遮罩：首次布局后分段器 bounds 才有宽（搭建时为 0，遮罩算不出），
        // 旋转／分屏改 bounds 时段中心也变；此处每布局一次重算，是无害 no-op。
        updateBottomFillMasks()
        // 顶栏透度批：安全区顶变了，Feed/时间线的属性内边距（含安全区顶）必须跟变；
        // 各页收敛到各自恒定态（首页显示态、他页收起态），与当前选中页无关；
        // 各页 helper 自带“值不变跳过”，故此处全量重发是无害 no-op（消息页下拉刷新中被守卫挡下，见其 helper）。
        applyHeaderTopInsets()
    }

    @objc private func didTapLogo() { showPage(.home) }
    /// 首页切换钉顶栏：顶栏分段点按转发给首页 FeedVC，切换逻辑本身
    /// （默认广场、正在关注流口径、游客登录门）全在 feedSegmentChanged 里不动。
    @objc private func homeSegmentChanged(_ sender: UISegmentedControl) {
        feedVC?.feedSegmentChanged(sender)
    }
    // 顶栏入口：登录弹原生登录页，其余走 tab 页；不再有任何跳网页的调用。
    @objc private func didTapLogin() { presentLogin() }
    @objc private func didTapSearch() { showPage(.search) }
    @objc private func didTapGift() { presentInvite() }
    @objc private func didTapWrite() {
        // 临时诊断（81 包，定根因后删除）：FAB 点按入口。
        DiagFile.mark("didTapWrite")
        // 拖完松手不误开：本次触摸已记为拖动时直接 return（与手势 .ended 补开路径互斥）。
        guard !fabDraggedThisTouch else { return }
        BearySoundPlayer.play(.fabPop)
        presentComposer()
    }
    @objc private func fabPressedDown() { setFabPressed(true) }
    @objc private func fabPressedUp() { setFabPressed(false) }
    /// F21 按压态：整颗按压缩放到 .93（容器层：本体+阴影+按钮一起缩，
    /// 网页 .fab:active scale(.93) 是整颗一起缩，不是只缩按钮）、松手回 1；
    /// 拖动中位移优先（容器 transform 只留平移，缩放让位），松手两者复位；
    /// 减动效直设终值。
    private func setFabPressed(_ pressed: Bool) {
        fabPressedState = pressed
        guard let container = fabContainerView, !fabDragging else { return }
        let target = pressed ? CGAffineTransform(scaleX: 0.93, y: 0.93) : .identity
        if UIAccessibility.isReduceMotionEnabled {
            container.transform = target
            return
        }
        UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            container.transform = target
        })
    }

    @objc private func didTapHome() { showPage(.home) }
    @objc private func didTapTimeline() { navigator.goTab("timeline") }
    @objc private func didTapMe() { navigator.goTab("me") }
    /// 消息页（Li 2026-11-03 定）：底栏第 3 段“消息”点按（tab 页走 showPage，
    /// 与首页同口径，不走 navigator.goTab——消息段无旧钮导航可沿用）。
    @objc private func didTapMessages() { showPage(.messages) }

    /// 底栏分段切换：只在选段变化时触发（点已选段不触发），逐段沿用旧钮的导航调用，
    /// home 走 showPage、其余走 navigator.goTab，与旧钮行为完全一致。
    @objc private func bottomSegmentChanged() {
        let selected = bottomSegmented.selectedSegmentIndex
        animateCapsuleFill(to: selected == UISegmentedControl.noSegment ? nil : selected)
        switch selected {
        case 0: didTapTimeline()
        case 1: didTapHome()
        case 2: didTapMessages()
        case 3: didTapMe()
        default: break
        }
    }

    /// 底栏消息角标同步：消息页未建时无数据，保持藏；数字 0 藏、>99 显 99+；
    /// 只在显隐或数字变化时改，不反复写。
    private func updateMessagesTabBadge() {
        guard let messages = messagesVC, let badge = messagesBadgeLabel else { return }
        let count = messages.unreadMessagesCount
        let shouldShow = count > 0
        let text = count > 99 ? "99+" : "\(count)"
        let needsVisibilityChange = badge.isHidden == shouldShow
        let needsTextChange = shouldShow && badge.text != text
        guard needsVisibilityChange || needsTextChange else { return }
        badge.text = text
        badge.isHidden = !shouldShow
        // 显出来时也提回最上层：未读数变化不经换图，角标可能仍埋在段图标之下。
        if shouldShow {
            bottomSegmented?.bringSubviewToFront(badge)
        }
    }

    /// 未读角标几何跟随系统字号（同会话行 updateUnreadBadgeGeometry 口径）：
    /// 实际高 = max(17, ceil(字体行高) + 4)，默认字号下 ceil(13.3) + 4 = 18；
    /// 最小宽 ≥ 实际高、圆角 = 高 / 2。
    private func updateMessagesBadgeGeometry() {
        guard let badge = messagesBadgeLabel else { return }
        badge.font = BearyDynamicType.unreadBadgeFont()
        let badgeHeight = max(17, ceil(badge.font.lineHeight) + 4)
        messagesBadgeHeightConstraint?.constant = badgeHeight
        messagesBadgeMinWidthConstraint?.constant = badgeHeight
        badge.layer.cornerRadius = badgeHeight / 2
    }

    /// 底栏读屏代理点按：与点分段器同路——切段走 valueChanged，点已选段走重拍。
    private func activateBottomSegment(_ index: Int) {
        guard let seg = bottomSegmented else { return }
        if seg.selectedSegmentIndex == index {
            switch index {
            case 0: didTapTimeline()
            case 1: didTapHome()
            case 2: didTapMessages()
            case 3: didTapMe()
            default: break
            }
        } else {
            seg.selectedSegmentIndex = index
            bottomSegmentChanged()
        }
    }

    /// 底栏重拍：点已选段（valueChanged 不发）回顶／刷新，入口见
    /// BearyHit44SegmentedControl.onRetapCurrentSegment；切段时不触发，
    /// 切换只由 valueChanged 处理一次。重拍路径与旧钮完全一致
    ///（didTap* → showPage/goTab 的重拍分支：回顶再刷新）。
    private func retapBottomSegment(_ index: Int) {
        // W6：重拍（点已选段）补 .light；切段时本分支不触发，不与上条重叠。
        BearyHaptics.press()
        switch index {
        case 0: didTapTimeline()
        case 1: didTapHome()
        case 2: didTapMessages()
        case 3: didTapMe()
        default: break
        }
    }

    // F4 深链入口（SceneDelegate 调用）：BearyRoute.parse 命中则 navigator.open，
    // 未命中返回 false 由调用方走旧桥。parse 签名见 BearyNavigator.swift（static func parse(url: URL) -> BearyRoute?）。
    func handleDeepLink(url: URL) -> Bool {
        guard let route = BearyRoute.parse(url: url) else { return false }
        navigator.open(route)
        return true
    }

    /// 第 25 轮 60：本地通知点按落点（BearyLocalNotifications 的 delegate 回调）。
    /// 账号已在 delegate 侧校验；单篇仍走 gotoEntry 的拉取＋可见性门。
    func openLocalNotificationTarget(_ target: BearyLocalNotifications.NotificationTarget) {
        switch target {
        case .dailyReminder:
            navigator.open(.editor)
        case .entry(let entryId):
            navigator.open(.entry(entryId))
        case .pastDay:
            navigator.open(.profile)
        case .dmConversations:
            showPage(.messages)
        }
    }

    // MARK: - 原生页接线（批一：原生栏行为、动画、无障碍标签一律不动；页切换只在原生页之间）

    private func ensureFeedVC() -> BearyFeedViewController {
        if let f = feedVC { return f }
        let f = BearyFeedViewController()
        f.onEntrySelected = { [weak self] entry in
            // 6A：卡片点开不再进详情，走 gotoEntry（自己→时间线定位，他人→作者主页定位）。
            self?.gotoEntryImmediately(entry: entry, source: .feed)
        }
        // 点头像或作者名开作者主页（modal，与详情作者点击同口径）。
        f.onOpenUser = { [weak self] userId in
            self?.presentUserProfile(userId: userId)
        }
        // 第七轮审计 01：卡片标签点按走容器统一标签路由（见 presentTagPage）——
        // 本页无导航栈，标签页自成 modal，详情盖在标签页上、关详情回标签列表。
        f.onOpenTag = { [weak self] tag in
            self?.presentTagPage(tag: tag)
        }
        // 收尾补线（总协调）：Feed 卡片内点赞/收藏未登录时走登录页，与详情/编辑器同口径；
        // Feed 是底层常驻页、无需先 dismiss，直接 present 登录页。
        f.onRequireLogin = { [weak self] in
            self?.presentLoginGate()
        }
        // 收尾接线：引用卡可点定位（F2）；赞过/收藏页签取消摘卡（F8）。
        f.onQuoteEntrySelected = { [weak self] quoteId in
            self?.gotoEntry(entryId: quoteId)
        }
        f.onInteractionRemoved = { [weak self] entryId, likeRemoved, bookmarkRemoved in
            self?.profileVC?.removeEntryFromTabs(entryId: entryId, likeRemoved: likeRemoved, bookmarkRemoved: bookmarkRemoved)
        }
        // C6 卡片上下文菜单编辑/删除：与时间线同口径（编辑→编辑器，删除→确认流程）。
        f.onEditEntry = { [weak self] entry in
            self?.presentComposerForEdit(entry: entry)
        }
        f.onDeleteEntry = { [weak self] entry in
            self?.confirmAndDeleteEntry(entry)
        }
        // 6A：详情已删，行内互动不再需要反向同步已打开的详情（D1 反向随详情作废）。
        addChild(f)
        f.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(f.view)
        // L18：首建即按 isDesktopLayout 定列（与 addPageVC 同口径，不靠事后 updateDesktopLayout 纠正）。
        let feedDesktopNow = isDesktopLayout()
        let leading = f.view.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        leading.isActive = !feedDesktopNow
        let trailing = f.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        trailing.isActive = !feedDesktopNow
        let colWidth = f.view.widthAnchor.constraint(equalToConstant: 600)
        colWidth.isActive = feedDesktopNow
        let centerX = f.view.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        centerX.isActive = feedDesktopNow
        feedLeadingConstraint = leading
        feedTrailingConstraint = trailing
        feedColumnWidthConstraint = colWidth
        feedCenterXConstraint = centerX
        // 顶栏透度批：页顶恒 view.top（常量 0），首屏视觉顶距改由表内边距承担（见 applyHeaderTopInset）。
        let feedTop = f.view.topAnchor.constraint(equalTo: view.topAnchor, constant: 0)
        feedTopConstraint = feedTop
        NSLayoutConstraint.activate([
            feedTop,
            f.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        f.didMove(toParent: self)
        f.view.isHidden = true
        // L3：原生列表出现时原生栏保持在最上层（列表 view 后加，会盖住先加的栏；分段器在页之上、FAB 之下）。
        bringChromeToFront()
        feedVC = f
        // 顶栏透度批：懒建初值即恒定态（首页显示态；切页入场准备见 applyHeaderTopInsetForPage）。
        f.applyHeaderTopInset(visible: true)
        return f
    }

    /// 未登录 tab 页门（原“我”页门，原 showPage 内联块抽出，行为一字不动；
    /// 好友段与会话列表页复用同一口径）：toast +
    /// 1200ms 后弹登录（网页同口径）。U21：延迟回调里校验仍停留在触发页
    /// （触发时 currentPage 未变，仍为触发前页）、仍未登录且无其他 modal 在前，
    /// 否则取消本次自动弹登录。登录循环修：与 401 回调共用待触发标记，已有
    /// 定时器在排队时不再重复排队（toast 照常发，只不叠定时器）。
    private func showTabLoginGate() {
        showToast(message: BearyRepeatedCopy.loginRequired)
        let triggerPage = currentPage
        guard !autoLoginPromptPending else { return }
        autoLoginPromptPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self = self else { return }
            self.autoLoginPromptPending = false
            guard SessionManager.shared.isLoggedIn == false,
                  self.currentPage == triggerPage,
                  self.presentedViewController == nil else { return }
            self.presentLogin()
        }
    }

    /// 同 tab 重拍统一口径（广场／消息／时间线／我页共用，搜索页无刷新入口不走这里）：
    /// 1. 已在顶部 → 直接刷新（旧口径不动）；
    /// 2. 不在顶部、上一拍是同 tab 回顶且在 0.35s 内又点 → 第二下直接刷新，
    ///    不等回顶动画走完：先无动画贴顶（取消在途滚动动画），再调该页已有刷新入口，
    ///    回顶动画与刷新动画不打架；
    /// 3. 其余情况 → 只回顶，不刷新（旧口径不动）。
    /// 在途锁：刷新进行中（各页 isRefreshingForRetap）再点一律不重复触发、不回顶，
    /// 各页刷新入口自身的在途守卫是第二道（见各页 isRefreshingForRetap 注释）。
    private func retapCurrentPage(
        _ page: ContainerPage,
        pageVC: UIViewController?,
        isAtTop: Bool,
        isRefreshing: Bool,
        scrollToTop: () -> Void,
        refresh: () -> Void
    ) {
        let now = Date()
        if isRefreshing {
            // 刷新进行中：不更新连点记录——窗口自然过期，刷新结束后的点按按新一拍算。
            return
        }
        if isAtTop {
            refresh()
            lastRetapPage = page
            lastRetapTime = now
            lastRetapDidScrollToTop = false
            return
        }
        let isDoubleTap = lastRetapPage == page && lastRetapDidScrollToTop
            && now.timeIntervalSince(lastRetapTime) <= 0.35
        if isDoubleTap {
            // 无动画贴顶：直接置 contentOffset 会取消在途的 animated 回顶，
            // 再刷新时自定义下拉头（84pt 进场）不再与回顶动画抢 offset。
            if let scrollView = pageScrollView(pageVC) {
                scrollView.setContentOffset(CGPoint(x: 0, y: -scrollView.contentInset.top), animated: false)
            }
            refresh()
            lastRetapPage = page
            lastRetapTime = now
            lastRetapDidScrollToTop = false
            return
        }
        scrollToTop()
        lastRetapPage = page
        lastRetapTime = now
        lastRetapDidScrollToTop = true
    }

    /// 审计四轮增量 07：离场页景深停表——只有个人主页（.me/.user，
    /// 同为 BearyProfileViewController）有景深封面与节日墙纸，其余页无操作。
    /// 必须在离场页 isHidden 之后调（淡入完成回调或直接显隐分支）：
    /// updateProfileCoverVisibility 按 isHidden 算可见性，淡入中调是 no-op；
    /// 切回由 pageDidReturn() 恢复。快速反向切回时离场页现为当前页，
    /// 调用方须先守 currentPage != previousPage，本函数不再二次判断。
    private func stopCoverMotionForLeavingPage(_ page: ContainerPage?) {
        if page == .me {
            profileVC?.pageDidLeave()
        } else if page == .user {
            userVC?.pageDidLeave()
        }
    }

    /// 原生页切换：首页与新页均为常驻子 VC（hide/show 保留滚动位置）。
    /// 重拍当前 tab：首页先回顶再刷新（与网页 topThen 同口径），消息页回顶再刷新，时间线重拉。
    /// 截图测试专用导航（仅 BearyScreenshotSeed 在 -BearyScreenshotPage 启动参数下调用）。
    /// 生产代码不调它；各分支直接复用现有内部导航入口，不新增页面逻辑。
    func screenshotNavigate(to page: BearyScreenshotPage, entry: Entry? = nil, peer: BearyAPI.FriendUser? = nil, tag: String? = nil) {
        // 截图测试：启动 veil（Lottie 标语＋加载圈）盖住首帧，登录页的
        // waitFor 可能在 veil 仍在时命中，导致截到闪屏而非目标页；种子
        // 导航前直接清掉 veil（只在截图测试调本方法时生效，生产不动）。
        removeLaunchVeil()
        switch page {
        case .timeline:
            showPage(.timeline)
        case .login:
            // 未登录态：showPage(.timeline) 走登录门，1.2 秒后弹出欢迎页。
            showPage(.timeline)
        case .dmList:
            showPage(.conversations)
        case .dmChat:
            if let peer = peer { presentDMChat(peer: peer) }
        case .detail:
            if let entry = entry { gotoEntryImmediately(entry: entry, skipSupplement: true) }
        case .tag:
            if let tag = tag { presentTagPage(tag: tag) }
        case .profile:
            showPage(.me)
        case .home:
            showPage(.home)
        case .messages:
            showPage(.messages)
        case .notif:
            showPage(.notif)
        case .friends:
            showPage(.friends)
        case .search:
            showPage(.search)
        case .settings:
            presentSettings()
        case .plus:
            presentPlusPage()
        case .trash:
            presentTrash()
        case .composer:
            presentComposer()
        case .draftbox:
            presentDraftBoxFromChrome()
        case .editprofile:
            presentEditProfile()
        case .invite:
            presentInvite()
        case .userprofile:
            presentUserProfile(userId: BearyScreenshotSeed.peerUserId)
        case .onboarding:
            presentOnboarding(mode: .replay)
        case .blindbox:
            // 盲盒开盒页：广场轮播同款 present（全屏＋EdgeDismiss），
            // 离线无池子数据时走空态，不发包。
            presentScreenshotSubpage(BearyBlindBoxFlowViewController())
        case .historytoday:
            presentScreenshotSubpage(BearyHistoryTodayViewController())
        case .yearreview:
            // 年度回顾：pageSheet（init 自带），种子篇当今年全量。
            let year = Calendar.current.component(.year, from: Date())
            BearySystemSheet.present(
                BearyYearReviewViewController(year: year, allEntries: BearyScreenshotSeed.makeEntries(), isOwn: true),
                from: self
            )
        case .map:
            // 地图：presentFullscreenNav 同口径（本页无封面数据时空态）。
            let mapVC = BearyDiaryMapViewController(
                authorId: BearyScreenshotSeed.seedUserId,
                viewerIsAuthor: true,
                initialEntries: BearyScreenshotSeed.makeEntries(),
                onOpenEntry: nil
            )
            let mapPresented = presentFullscreenNav(root: mapVC, from: topmostViewController(), hidesNavigationBar: false)
            screenshotEdgeDismissHolders.append(mapPresented.edgeDismiss)
        case .wishwall:
            // 许愿墙：设置子页同款（全屏＋fadeRise），离线走空态。
            let wishVC = BearyWishWallViewController()
            wishVC.modalPresentationStyle = .fullScreen
            wishVC.transitioningDelegate = fadeRiseTransitionDelegate
            present(wishVC, animated: true)
        case .feedback:
            let feedbackVC = BearyFeedbackViewController()
            feedbackVC.modalPresentationStyle = .fullScreen
            feedbackVC.transitioningDelegate = fadeRiseTransitionDelegate
            present(feedbackVC, animated: true)
        case .plusbenefits:
            presentScreenshotSubpage(BearyPlusBenefitsViewController())
        case .snapshotlist:
            // 快照列表：详情页 ••• 菜单同款（sheet，入口 entry 用详情那篇）。
            BearySnapshotListViewController.show(
                from: self,
                entry: entry ?? BearyScreenshotSeed.makeDetailEntry(),
                onRestoreSnapshotToEditor: nil
            )
        case .dmphotopicker:
            // 私信相机选择器：聊天页 + 钮同款（sheet）；首次启动会弹
            // 相册／相机授权，测试里用 UIInterruptionMonitor 点掉。
            _ = BearyDMPhotoPicker.show(from: self, onPickImageData: { _ in }, onPickImage: { _ in })
        case .profilephotos:
            presentScreenshotSubpage(BearyProfilePhotosViewController(
                authorIdValue: BearyScreenshotSeed.seedUserId,
                isOwnProfileValue: true,
                initialEntries: BearyScreenshotSeed.makeEntries(),
                diaryHasMoreValue: false,
                onOpenEntryValue: { _ in },
                isMutualFriendValue: false,
                isMutualFriendProvider: { false }
            ))
        case .profilesetup:
            presentProfileSetupAfterRegistration()
        case .letter:
            // 系统信整页：通知列表同款（presentLetterPage，全屏 nav）。
            let letterVC = BearyLetterViewController(
                title: BearyScreenshotSeed.letterTitle,
                body: BearyScreenshotSeed.letterBody,
                iconName: "icon_mail",
                quoteText: nil,
                quoteMeta: nil,
                goEntryId: nil,
                sourceText: BearyScreenshotSeed.letterSource,
                timeMs: BearyScreenshotSeed.nowMs()
            )
            presentLetterPage(letterVC)
        case .tagpicker:
            BearyTagPicker.show(from: self, selected: [], onConfirm: { _ in })
        case .depthbg:
            // 景深背景选择页：个人页封面带同款（sheet，默认主题、非 Plus）。
            let depthPicker = BearyDepthBackgroundViewController(currentTheme: .none, isPlus: false, onPick: { _, _ in true })
            BearySystemSheet.present(depthPicker, from: self)
        case .devmode:
            // 开发者模式页：dev banner 入口同款（全屏＋EdgeDismiss）。
            let devVC = BearyDeveloperModeViewController()
            devVC.modalPresentationStyle = .fullScreen
            let devDismiss = BearyEdgeDismissController()
            devDismiss.attach(to: devVC)
            devVC.transitioningDelegate = devDismiss
            self.developerModeEdgeDismiss = devDismiss
            present(devVC, animated: true)
        case .settingsDevices:
            presentScreenshotSubpage(BearyDevicesViewController(sessions: nil, failed: false, countText: nil))
        case .settingsOfflineSave:
            presentScreenshotSubpage(BearyOfflineSaveViewController())
        case .settingsTheme:
            presentScreenshotSubpage(BearyThemeSettingsViewController())
        case .settingsLanguage:
            presentScreenshotSubpage(BearyLanguageSettingsViewController())
        case .settingsStorage:
            presentScreenshotSubpage(BearyStorageSettingsViewController())
        case .settingsDataUsage:
            presentScreenshotSubpage(BearyDataUsageSettingsViewController())
        case .settingsPrivacy:
            presentScreenshotSubpage(BearyPrivacySettingsViewController())
        case .settingsSecurity:
            presentScreenshotSubpage(BearySecuritySettingsViewController())
        case .settingsNotif:
            presentScreenshotSubpage(BearyNotificationSettingsViewController())
        }
    }

    /// 截图测试专用：全屏 modal 子页（盲盒／那年今日／Plus 权益／全量照片／
    /// 设置子页）统一用 EdgeDismiss present；生产代码不调它。
    private func presentScreenshotSubpage(_ vc: UIViewController) {
        vc.modalPresentationStyle = .fullScreen
        let edgeDismiss = BearyEdgeDismissController()
        edgeDismiss.attach(to: vc)
        vc.transitioningDelegate = edgeDismiss
        screenshotEdgeDismissHolders.append(edgeDismiss)
        present(vc, animated: true)
    }

    private func showPage(_ page: ContainerPage) {
        // 游客模式（只读）：时间线/我页/铃铛消息页/好友段/消息页不对游客开放，点按一律走登录弹窗，
        // 不进页、不弹原登录页；首页/搜索/他人主页（.user）游客可看，直放行。
        // 开发者模式游客预览（仅内存，只改显示）：已登录用户也能复现游客门控；不碰 SessionManager。
        if SessionManager.shared.isGuestMode || BearyDevPreviewState.guestPreview {
            switch page {
            case .timeline, .me, .notif, .friends, .conversations, .messages:
                presentLoginGate()
                // Tab 错位修：门控拦住切页时，pill 已被点按先翻到新段；
                // 只恢复 pill 到实际页（currentPage），不跳页、不改门控业务。
                updateTabSelection()
                return
            default:
                break
            }
        }
        // A11（收尾）：未登录“我”页不亮 gated 占位页，toast + 1200ms 后弹登录（网页同口径）。
        // 冷启动竞态修：首个 /me 未回包且本地有有效会话 cookie 时，currentUser
        // 仍为 nil 不能断定是游客——等一次 refreshMe 回包再判（FAB 的 P1-1 同口径），
        // 等的过程中不 toast、不弹登录页、不亮 tab；无 cookie 时按原口径直走登录门。
        // 好友第一期：好友段、消息页与会话列表页与“我”页同口径——未登录不进页，
        // toast + 1200ms 后弹登录（见 showTabLoginGate；游客分支已在上方拦下）。
        // 时间线补进本名单：此前非游客未登录态下时间线不在名单里，直接放行，
        // 页里旧内容 + 上次账号缓存照常显示，与消息/我的“请先登录”不一致。
        if (page == .me || page == .friends || page == .conversations || page == .messages || page == .timeline || page == .notif) && SessionManager.shared.isLoggedIn == false {
            if profileMeWaitPending {
                // 已在等 /me 回包：第二下点按同样只恢复 pill，不重复发请求。
                updateTabSelection()
                return
            }
            if !startupMeResolved && SessionManager.shared.hasCachedSession {
                profileMeWaitPending = true
                profileMeWaitTriggerPage = currentPage
                gateWaitTargetPage = page
                SessionManager.shared.refreshMe { [weak self] result in
                    // 封禁/踢下线/过期原因透传：第二路 /me 会顶掉启动路 /me 的回包
                    // （meSeq 守卫），原因 toast 在此补一次，否则原因文案会被吞掉。
                    if case .failure(.authFailure(let reason, let message)) = result {
                        let text: String
                        if let m = message, !m.isEmpty {
                            text = m
                        } else if reason == "banned" {
                            text = "账号被封禁"
                        } else if reason == "kicked" {
                            text = "已在其他设备退出，请重新登录"
                        } else {
                            text = BearyRepeatedCopy.sessionExpiredRelogin
                        }
                        DispatchQueue.main.async { [weak self] in self?.showToast(message: text) }
                    }
                    DispatchQueue.main.async { [weak self] in self?.resumePendingProfileAfterMe() }
                }
                // 启动等待期间不切页：pill 恢复到实际页，等待结果由 resume 处理。
                updateTabSelection()
                return
            }
            showTabLoginGate()
            // 未登录门：只恢复 pill 到实际页，登录流程与文案一字不动；
            // 登录成功后也不跳回我页（Li 定夺：留在原地）。
            updateTabSelection()
            return
        }
        if page == currentPage {
            // 再点当前 tab（Li 新口径，覆盖旧“回顶再刷新”无条件一起做）：
            // 不在顶部只回顶，已在顶部（offset 在顶部容差内）才触发该页已有刷新入口；
            // 同 tab 0.35s 内连点两下，第二下直接刷新（见 retapCurrentPage）。
            // 切别的 tab 仍走下方正常切换，不触发任何刷新、不重拉缓存。
            if page == .home {
                guard let feed = feedVC else { return }
                retapCurrentPage(.home, pageVC: feed, isAtTop: feed.isAtTop, isRefreshing: feed.isRefreshingForRetap, scrollToTop: { feed.scrollToTop() }, refresh: { feed.refreshFeed() })
            } else if page == .notif {
                if let notifications = notifVC {
                    retapCurrentPage(.notif, pageVC: notifications, isAtTop: notifications.isAtTop, isRefreshing: notifications.isRefreshingForRetap, scrollToTop: { notifications.scrollToTop() }, refresh: { notifications.refresh() })
                }
            } else if page == .timeline {
                if let timeline = timelineVC {
                    // 账号隔离 9 号：刷新分支保留选中日与旧内容（与下拉刷新同口径），
                    // 不再先清空闪白；登录翻转等其他调用点仍走默认清表路径。
                    retapCurrentPage(.timeline, pageVC: timeline, isAtTop: timeline.isAtTop, isRefreshing: timeline.isRefreshingForRetap, scrollToTop: { timeline.scrollToTop() }, refresh: { timeline.reloadTimeline(keepSelectedDay: true) })
                }
            } else if page == .me {
                // F5：回顶走 scrollPageToTop，见该函数注释。
                retapCurrentPage(.me, pageVC: profileVC, isAtTop: isPageAtTop(profileVC), isRefreshing: profileVC?.isRefreshingForRetap ?? false, scrollToTop: { [weak self] in self?.scrollPageToTop(profileVC) }, refresh: { profileVC?.reloadProfile() })
            } else if page == .friends {
                // 好友第一期：好友段重拍 = 回顶再刷新（与消息页同口径）。
                retapCurrentPage(.friends, pageVC: friendsVC, isAtTop: friendsVC?.isAtTop ?? true, isRefreshing: friendsVC?.isRefreshingForRetap ?? false, scrollToTop: { friendsVC?.scrollToTop() }, refresh: { friendsVC?.refresh() })
            } else if page == .messages {
                // 消息页重拍 = 回顶再刷新（两组各走原有刷新入口，见消息页 refresh）。
                retapCurrentPage(.messages, pageVC: messagesVC, isAtTop: messagesVC?.isAtTop ?? true, isRefreshing: messagesVC?.isRefreshingForRetap ?? false, scrollToTop: { messagesVC?.scrollToTop() }, refresh: { messagesVC?.refresh() })
            } else if page == .search {
                // F5：重拍搜索页回顶——搜索页无下拉刷新入口，不硬加刷新。
                scrollPageToTop(searchVC)
            }
            return
        }
        // 切到别的 tab：连点记录作废——回原 tab 后是新一拍，不沿用上一拍的回顶窗口。
        lastRetapPage = nil
        lastRetapDidScrollToTop = false
        let previousPage = currentPage
        // 淡入复加（Li 拍板，0.26s 只做透明度）：先记下离场页视图，暂不立即隐藏，
        // 下方与入场页做交叉淡入；减动效时仍走旧的即时显隐。M4 删的是整页淡入+滑动，
        // 这里只动 alpha，不加位移、不改转场代理。
        let outgoingView: UIView?
        if currentPage == .home {
            outgoingView = feedVC?.view
        } else if let prev = currentPage {
            outgoingView = pageView(for: prev).view
        } else {
            outgoingView = nil
        }
        // 切离时间线页时清掉未播的错峰队列（见 Timeline.clearStaggerEntries）：
        // 分页追加后未显示的行若带着 stagger 条目切走，切回时 willDisplay 会补播
        // 滑入——行已是既有内容，不得重播。容器切页只改 isHidden，不触发子页
        // appearance 回调，故清队列只能落在这里。
        if previousPage == .timeline {
            timelineVC?.clearStaggerEntries()
        }
        // 切页生命周期 7 号（最小化）：容器只改 isHidden，子页 appearance 回调
        // 不触发；以下三项是核实确认丢失的，在唯一切页点显式转发（已有补偿
        // 的收键盘、清错峰队列、消息显式刷新不在此重复）。
        if previousPage == .timeline {
            timelineVC?.pageDidLeave()
        } else if previousPage == .notif {
            notifVC?.pageDidLeave()
        } else if previousPage == .messages {
            messagesVC?.pageDidLeave()
        } else if previousPage == .search {
            searchVC?.pageDidLeave()
        }
        // 动画批 11 号离屏停播：切 tab 只改 isHidden，不触发 didEndDisplaying、
        // 不离窗，离页表情必须在这里显式停掉，否则切走的页在后台继续播。
        if previousPage == .home {
            feedVC?.stopVisibleEmotes()
            feedVC?.pageDidLeave()
        } else if previousPage == .timeline {
            timelineVC?.stopVisibleEmotes()
        } else if previousPage == .me {
            profileVC?.stopVisibleEmotes()
        } else if previousPage == .user {
            userVC?.stopVisibleEmotes()
        }
        // 64 包反馈修：切 tab 离开旧页时统一收键盘——容器切页只改 isHidden，不触发
        // 子页 appearance 回调，搜索页 viewWillDisappear 里的收键盘走不到这里；
        // 非搜索页无第一响应者，本行是无害 no-op；返回/切 tab/其他入口离开全覆盖。
        // 注意：此处是 BearyChromeViewController，没有 window 属性，用 view.endEditing
        // 覆盖整棵子树（含搜索框），与 window?.endEditing 等效；裸 window 在此作用域编不过。
        view.endEditing(true)
        currentPage = page
        let incomingView: UIView = (page == .home) ? ensureFeedVC().view : pageView(for: page).view
        if page == .friends {
            // 好友页返回钮只认用户列表钮这条路：进页时按来源重设并消费旗标；
            // 底栏直点、重拍都不经过这里改旗标，根页保持无返回钮。
            friendsVC?.setOpenedFromMessages(friendsOpenedFromMessages)
            friendsOpenedFromMessages = false
            // 左滑返回收尾兜底（搜索页 pageDidReturn 同口径）：快速反向切回时
            // 完成分支的 transform 复位可能尚未跑到，进页即复位。
            friendsVC?.pageDidReturn()
        }
        incomingView.isHidden = false
        // 入场页接管时机不变：切换开始即恢复交互。快速反向切页时，入场页可能
        // 正是上一段交叉淡入的离场页（当时被禁用）；不等上一段动画完成回调，
        // 否则反向切回的当前页在 0.26s 内点按无反应。
        incomingView.isUserInteractionEnabled = true
        // 首次切入飞入修：懒建页首亮时帧仍为 .zero（addPageVC 只加约束未布局），
        // 下方 setHeaderVisible 的 0.26s layoutIfNeeded 动画会把整页从左上零帧动画到满帧；
        // 此处先非动画布局一次定帧，动画只剩顶栏高度变化。只布局不动数据/分页/错峰滑入。
        view.layoutIfNeeded()
        // 切页入场顶距准备：只给入场页发一次顶距（首页显示态、他页收起态），在淡入
        // 开始前把布局定好；离场页保持原样直到淡出结束。100 包消息页 60pt 残态的根因
        // 是懒建初值曾按旧栏态取，现初值已是各自恒定态，不再需要切页广播。
        applyHeaderTopInsetForPage(page)
        // 切页生命周期 7 号（最小化）：进时间线页时显式启动倒计时
        //（离页钩子在上方切离分支；其他页进页逻辑已有 showPage 各分支兜底）。
        if page == .timeline {
            timelineVC?.pageDidEnter()
            // 截图测试种子：导航进时间线页时补发快照——首载可能在种子文件
            // 落盘前读了空快照，导航时文件已落盘；只在启动参数下生效。
            timelineVC?.screenshotSeedRetrySnapshotIfNeeded()
        }
        // A5 返页表情恢复（容器侧）：每页只留一个恢复入口，不双调。
        // 首页：只调 pageDidEnter（其内含 handlePageEnter + 可见行恢复）；
        // 时间线：只调上方已有的 pageDidEnter（其内含 resumeVisibleEmotes），
        // 这里不再另调一次；个人页/他人页无 pageDidEnter，才调 resumeVisibleEmotes
        //（pageDidReturn 是封面复位，不是表情恢复，与恢复不重复）。
        if page == .home {
            feedVC?.pageDidEnter()
        } else if page == .me {
            profileVC?.resumeVisibleEmotes()
            // 批 C（#220 补口）：容器切页只改 isHidden，viewWillAppear 不触发，
            // 封面下拉拉伸态须在这里显式复位（页内 pageDidReturn）。
            profileVC?.pageDidReturn()
            // 截图测试种子：导航进个人页时补发快照——首载在建窗时读了
            // 还没落盘的快照文件，容器切页又不触发 viewDidAppear，快照
            // 一直贴不上；导航在种子文件等待之后，这里补发一次时文件
            // 已落盘。只在启动参数下生效。
            profileVC?.screenshotSeedRetrySnapshotIfNeeded()
        } else if page == .user {
            userVC?.resumeVisibleEmotes()
            userVC?.pageDidReturn()
        } else if page == .search {
            // T3：切回搜索结果页——搜索词与结果行离页时原样保留，这里只恢复
            // 离页时记下的阅读位置（个人页 pageDidReturn 同口径）。
            searchVC?.pageDidReturn()
        } else if page == .notif {
            // 左滑返回收尾兜底（搜索页 pageDidReturn 同口径）：快速反向切回时
            // 完成分支的 transform 复位可能尚未跑到，进页即复位。
            notifVC?.pageDidReturn()
        }
        // 淡入复加：主 tab 0.26s 交叉淡入、搜索页淡入、二级页（.user 等容器页）推入淡入，
        // 均走同一条 showPage 路径；只做透明度动画。减动效或首亮（无离场页）时直接显隐。
        if UIAccessibility.isReduceMotionEnabled || outgoingView == nil {
            outgoingView?.isHidden = true
            outgoingView?.alpha = 1
            incomingView.alpha = 1
            // 审计四轮增量 07：减动效/首亮无淡入，离场页已直接隐藏——
            // 在此停景深封面与节日墙纸（淡入完成回调里同款调用）。
            stopCoverMotionForLeavingPage(previousPage)
        } else if let outgoing = outgoingView, outgoing !== incomingView {
            incomingView.alpha = 0
            // 离场页交互：切换开始即禁用。动画仍带 .allowUserInteraction（入场页
            // 0.26s 内即可点按，时长与交叉淡入本身不动）；离场页在淡出过程中
            // 仍可见、未 isHidden，此前点按会落到旧页，本行起不再落到旧页。
            outgoing.isUserInteractionEnabled = false
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut], animations: {
                incomingView.alpha = 1
                outgoing.alpha = 0
            }) { _ in
                // 快速连续切页时：离场页若已被重新亮起（即当前页），不隐藏、不复位；
                // 入场页若已不是当前页，不强制拉回 alpha=1（由它自己的离场动画收尾）。
                if self.currentPage != previousPage {
                    outgoing.isHidden = true
                    outgoing.alpha = 1
                    // 审计四轮增量 07：淡入结束、离场页已隐藏才停景深封面与
                    // 节日墙纸——淡入中途冻结会让淡出的封面定住；切回由
                    // pageDidReturn() 恢复。快速反向切回时本分支不进，
                    // 离场页现为当前页，不停。
                    self.stopCoverMotionForLeavingPage(previousPage)
                    // 交互不复位：已隐藏的页收不到点按；它下次作为入场页时，
                    // 上方切换开始处统一恢复交互。刻意不在此复位——否则三连切
                    //（A→B→A→B）时旧动画完成回调会把新一段离场动画中的 A 提前
                    // 重新启用，淡出窗口内点按又落到旧页。
                } else {
                    // 离场页被快速反向切回、现为当前页：恢复交互，否则当前页
                    // 在动画结束后仍保持禁用（上方入场恢复已先行，属双保险）。
                    outgoing.isUserInteractionEnabled = true
                }
                if self.currentPage == page {
                    incomingView.alpha = 1
                }
            }
        }
        // 2026-10-26 切 tab 滑动重播排查：M4 的整页淡入+滑动仍不恢复（见上方 0.26s
        // 纯透明度交叉淡入，Li 拍板复加）；除该透明度淡入与顶栏高度结构动画外，
        // 页本身不做位移、不重播其他入场动效。
        updateTabSelection()
        updateDesktopLayout()
        // 64 包反馈修：52 批“他页恒收起无动画”决定作废——切页时顶栏收起/展开一并走
        // setHeaderVisible 的 0.26s 高度动效（减动效时内部直达）；页的透明度淡入
        // 见上方复加段（仅 alpha，不含 M4 的滑动）。
        setHeaderVisible(page == .home, animated: true)
        // E 批搜索藏栏（Li 2026-10-24 拍板：搜索页打开时 bnav + FAB 都藏）：
        // 容器切页只改 isHidden、不触发子页 appearance 回调，故藏/恢复只能落
        // 在唯一切页点 showPage，不走 SearchVC 生命周期（详情/登录等模态盖在
        // 搜索页上时 currentPage 不变，栏保持隐藏；模态关闭不误恢复）。
        // 只认“进搜索 / 离搜索”两次变迁：他页之间切页不碰栏（首页滚动藏栏、
        // 时间线/个人主页/消息的原口径保持原样）。setBarsVisible 内 header
        // 与上面一行同值收敛，无额外 header 变化。
        if page == .search {
            setBarsVisible(false, animated: true)
        } else if previousPage == .search {
            setBarsVisible(true, animated: true)
        }
        // A1-3：滚隐后跳页时恢复栏可见态——此前 showPage 只在离搜索时恢复底栏，
        // 其他页滚隐（setChromeHidden(true)）后跳页，底栏/FAB 会一直藏着。
        // 搜索页本身仍走上方的隐藏分支；离搜索时已用 animated:false 恢复，不重复调。
        if page != .search && previousPage != .search {
            setBarsVisible(true, animated: true)
        }
        // 功能完善批接线：切回消息页瞬间必刷（门控口径：未读数变了才整页重拉，
        // 不变时零请求，不违背“切 tab 不重复拉取”；重拍分支已有无条件刷新，不走这里）。
        if page == .notif {
            // 审计-性能：切回消息页恢复 60 秒轮询（离页时 pageDidLeave 已停表）。
            notifVC?.pageDidEnter()
            notifVC?.refreshListIfUnreadChanged()
        }
        if page == .messages {
            // 消息页进页：嵌入的通知组恢复轮询＋按未读门控刷新（与铃铛页同口径，
            // 两组转发集中在消息页 pageDidEnter 内）。
            messagesVC?.pageDidEnter()
        }
        if page == .friends {
            // 好友页进页重拉（与消息页同口径）：只在 viewDidLoad 拉一次时，
            // 首拉失败／回空后切走再进不再重拉，会一直停在失败／空态；进页即重拉自愈。
            friendsVC?.pageDidEnter()
        }
    }

    /// 容器页解析：消息/时间线/我/搜索/他人主页走真实现（邀请已改弹窗，不再是容器页）。
    private func pageView(for page: ContainerPage) -> UIViewController {
        switch page {
        case .notif: return ensureNotifVC()
        case .timeline: return ensureTimelineVC()
        case .me: return ensureProfileVC()
        case .search: return ensureSearchVC()
        case .user: return ensureUserVC()
        case .friends: return ensureFriendsVC()
        case .conversations: return ensureConversationsVC()
        case .messages: return ensureMessagesVC()
        default: return ensurePlaceholder(page)
        }
    }

    /// 新页通用挂载：页顶恒 view.top（常量 0），全宽列；桌面式列约束由 updateDesktopLayout 开关。
    private func addPageVC(_ vc: UIViewController, page: ContainerPage) {
        addChild(vc)
        vc.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(vc.view)
        // 首建即按当前桌面态定列约束（旋转后再首开某页时也一样居中，不等下次布局回调）。
        let desktopNow = isDesktopLayout()
        let leading = vc.view.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        leading.isActive = !desktopNow
        let trailing = vc.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        trailing.isActive = !desktopNow
        let colWidth = vc.view.widthAnchor.constraint(equalToConstant: 600)
        colWidth.isActive = desktopNow
        let centerX = vc.view.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        centerX.isActive = desktopNow
        pageColumns[page] = PageColumn(leading: leading, trailing: trailing, colWidth: colWidth, centerX: centerX)
        // 顶栏透度批：页顶恒 view.top（常量 0），首屏视觉顶距改由页内边距承担（见 applyHeaderTopInset）。
        let pageTop = vc.view.topAnchor.constraint(equalTo: view.topAnchor, constant: 0)
        pageTopConstraints[page] = pageTop
        NSLayoutConstraint.activate([
            pageTop,
            vc.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        vc.didMove(toParent: self)
        vc.view.isHidden = true
        bringChromeToFront()
    }

    private func ensureNotifVC() -> BearyNotificationsViewController {
        if let vc = notifVC { return vc }
        let vc = BearyNotificationsViewController()
        vc.onEntrySelected = { [weak self] entryId in
            self?.gotoEntry(entryId: entryId)
        }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        // 好友第一期：关注提醒卡点按进对方公开主页；私信行点按进对应会话页
        //（modal；通知页本身不切走，关会话后仍在通知页）。
        vc.onOpenUser = { [weak self] userId in
            self?.presentUserProfile(userId: userId)
        }
        vc.onOpenDM = { [weak self] peer in
            self?.presentDMChat(peer: peer)
        }
        vc.onOpenLetterPage = { [weak self] letterVC in self?.presentLetterPage(letterVC) }
        // 左边缘右滑返回：主列表本无返回钮，本手势是独立页唯一的返回路；
        // 返回目标取首页（本页唯一入口是深链，与搜索／他人页同口径）。
        vc.onBack = { [weak self] in self?.showPage(.home) }
        // 手势开拖时亮出首页作底层画面（滑开处露首页而非空底），取消时藏回；
        // 完成走 onBack → showPage(.home) 接管显隐。
        vc.onEdgeSwipeUnderlyingVisibility = { [weak self] reveal in
            guard let self = self else { return }
            if reveal {
                self.feedVC?.view.isHidden = false
            } else if self.currentPage == .notif {
                self.feedVC?.view.isHidden = true
            }
        }
        addPageVC(vc, page: .notif)
        notifVC = vc
        vc.applyHeaderTopInset(visible: false)
        return vc
    }

    /// C6/C7 共用删除执行路径：原时间线 onDeleteEntry 闭包原样抽出
    /// （网页 confirmDelete 文案确认 → deleteEntry → 时间线行级退场 +
    /// 首页重拉 + 主页重载；失败 toast）。Feed/Profile 上下文菜单删除与
    /// 时间线滑动删除均走此方法，不另写执行逻辑。
    /// 在途防重复：同一确认框点按后即 dismiss，框内重按不可能；真缺口
    /// 在关框后、首请求在途时重开确认框再点，故按日记 id 记在途
    /// （deletingEntryIds），在途重按直接丢弃、不重发 DELETE。
    /// 删除成功后的快照清理与段快照逻辑一字不动（未合入 #734 的范围）。
    /// 乐观删除（本批 ①）：点确认后行立即退场——先调各页现成的
    /// removeDeletedEntry 把该篇从时间线／首页／个人页／搜索摘掉，
    /// 内存留 Entry＋原位供失败回滚；DELETE 放后台跑，失败时按原位
    /// 插回＋toast。图片逐出与快照失效仍在成功分支，不提前做。
    private struct OptimisticDeleteRemoval {
        let timeline: BearyTimelineViewController.TimelineDeleteRemoval?
        let feed: BearyFeedViewController.FeedDeleteRemoval?
        let profile: BearyProfileViewController.ProfileDeleteRemoval?
        let search: BearySearchViewController.SearchDeleteRemoval?
    }

    /// 在途删除续传成功后的界面清理（数据同步审阅 #7）：按 id 摘行＋清缓存；
    /// 时间线是内存日缓存，冷启动无残留、下次拉取即对齐，不单独处理。
    /// fileprivate：续传触发点在 SceneDelegate（同文件），清理在 Chrome 上。
    fileprivate func cleanupResumedDelete(entryId: String) {
        _ = feedVC?.removeDeletedEntry(entryId: entryId)
        _ = profileVC?.removeDeletedEntry(entryId: entryId)
        _ = searchVC?.removeDeletedEntry(entryId: entryId)
        BearyDetailCache.invalidate(bucket: BearyDetailCache.bucket(), entryId: entryId)
        if let uid = SessionManager.shared.currentUser?.id {
            let bucket = BearyFeedCache.bucket(userId: uid)
            BearyFeedCache.load(bucket: bucket) { snap in
                guard let snap = snap else { return }
                let kept = snap.entries.filter { $0.id != entryId }
                if kept.count != snap.entries.count {
                    BearyFeedCache.save(bucket: bucket, entries: kept, hasMore: snap.hasMore)
                }
            }
        }
        BearyLocalNotifications.shared.refreshAll(force: true)
    }

    /// 删除撤销后的恢复（数据同步审阅 #9）：从回收站恢复该篇；成功重拉
    /// 各页（原位恢复的近似：行级快照不在 main 结构里，重拉即回到原位
    /// 附近的顺序）；失败 toast（条已消失，不再重弹撤销条）。
    private func restoreDeletedEntryAfterUndo(entryId: String) {
        BearyAPI.shared.restoreTrashDetail(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success:
                    // 缓存优先第 15 条：撤销恢复先画快照再静默对齐，
                    // 无快照时该方法内部回落 reloadTimeline，行为不变。
                    self.timelineVC?.loadTimelineCachedOrRefresh()
                    self.feedVC?.refreshAll()
                    self.profileVC?.reloadProfile()
                case .failure:
                    self.showToast(message: NSLocalizedString("trash.toast.restore_failed", comment: ""))
                }
            }
        }
    }

    private func confirmAndDeleteEntry(_ entry: Entry) {
        guard let entryId = entry.id else { return }
        // 审计 P2-23：删除是作者动作——非作者不弹确认（服务端同样校验作者，客户端先拦）。
        let viewerId = SessionManager.shared.currentUser?.id
        guard entry.isMine == true || (entry.authorId != nil && viewerId != nil && entry.authorId == viewerId) else { return }
        // 非幂等不进队（审阅 #3）：无网直接 toast，不弹确认、不改界面；
        // 联网后用户再点一次删除。
        if BearyConnectivity.isOffline {
            showToast(message: NSLocalizedString("offline.toast.no_network", comment: ""))
            return
        }
        // 审计 r16 第 16 项：删除确认改走共享确认底 sheet（原系统 UIAlertController
        // .alert，标题/正文/按钮文案一字不动；行顺序按底 sheet 口径：删除行在上、
        // 取消行单独在下）。叉叉/遮罩/下滑关闭与点“取消”同义（不发请求）。
        BearyConfirmSheet.show(
            from: self,
            title: "确认删除？",
            message: "删除后会移入回收站，30 天内可在「回收站」里恢复。",
            actions: [
                BearyConfirmSheet.Action(title: "删除", style: .destructive) { [weak self] in
            guard let self = self else { return }
            // 在途即丢弃：不重发、不 toast（首请求回包自带成功／失败反馈）。
            guard self.deletingEntryIds.insert(entryId).inserted else { return }
            // 在途删除落盘（数据同步审阅 #7）：确认即记一笔，收到回包再清——
            // 被杀或断网时记录留着，下次启动／回前台续传。
            if let accountId = viewerId {
                BearyPendingDelete.record(entryId: entryId, accountId: accountId)
            }
            // R22-B2：删除发起时钉住账号桶——快照住在删除者桶里，成功时按
            // 该桶失效，不按回包时当前账号取桶（其间切号也不错桶）。
            let deleteBucket = BearyDetailCache.bucket()
            // 乐观删除（本批 ①）：点确认后行立即退场——先调各页现成的
            // removeDeletedEntry 摘行（时间线行级退场、首页／个人页／搜索
            // 按 id 摘篇）；行已不在时各 helper 自行 no-op。删帖复活修口径
            // 不变：模型与广场快照在此处同步清掉，重拉只是后续对齐。
            let removal = OptimisticDeleteRemoval(
                timeline: self.timelineVC?.removeDeletedEntry(entry),
                feed: self.feedVC?.removeDeletedEntry(entryId: entryId),
                profile: self.profileVC?.removeDeletedEntry(entryId: entryId),
                search: self.searchVC?.removeDeletedEntry(entryId: entryId)
            )
            self.requestDeleteEntry(entry: entry, entryId: entryId, removal: removal, deleteBucket: deleteBucket, accountId: viewerId, retryUsed: false)
                },
            ]
        )
    }

    /// 乐观删除重试（本批 ① 补）：4xx 立刻回滚；5xx/超时后台重试一次
    /// （BearyRetryPolicy.publishBackoffInitialDelay，1 秒），重试成功
    /// 不再回滚，仍失败再插回原位＋toast。
    /// 在途标记只在落定时清：重试窗口内重按确认仍丢弃，不会重发 DELETE。
    private func requestDeleteEntry(entry: Entry, entryId: String, removal: OptimisticDeleteRemoval, deleteBucket: String, accountId: Int?, retryUsed: Bool) {
        BearyAPI.shared.deleteEntry(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success:
                    // 成功／失败一律先清在途标记：失败后用户可再次确认重删，
                    // 不会被标记永久卡住；成功后篇目已退场，标记本就无意义。
                    self.deletingEntryIds.remove(entryId)
                    self.handleDeleteEntrySuccess(entry: entry, entryId: entryId, deleteBucket: deleteBucket, accountId: accountId)
                case .failure(let error):
                    if Self.isRetryableDeleteError(error), !retryUsed {
                        // 可重试且未试过：1 秒后重发一次，在途标记先不清，
                        // 重试窗口内重按确认仍丢弃。
                        DispatchQueue.main.asyncAfter(deadline: .now() + BearyRetryPolicy.publishBackoffInitialDelay) { [weak self] in
                            guard let self = self else { return }
                            self.requestDeleteEntry(entry: entry, entryId: entryId, removal: removal, deleteBucket: deleteBucket, accountId: accountId, retryUsed: true)
                        }
                    } else if retryUsed, Self.isDeleteAlreadyGone(error) {
                        // 重试回包 404/409：首请求超时但服务端已执行，篇目
                        // 已在回收站（DELETE 重发撞上“已删”），按成功处理，
                        // 不把行插回来——否则删过的篇目会复活且再删仍 404。
                        self.deletingEntryIds.remove(entryId)
                        self.handleDeleteEntrySuccess(entry: entry, entryId: entryId, deleteBucket: deleteBucket, accountId: accountId)
                    } else {
                        // 成功／失败一律先清在途标记：失败后用户可再次确认重删，
                        // 不会被标记永久卡住。
                        self.deletingEntryIds.remove(entryId)
                        self.handleDeleteEntryFailure(entry: entry, removal: removal, error: error, accountId: accountId)
                    }
                }
            }
        }
    }

    /// 本乐观写点专用的重试判定（与许愿提交同款）：5xx 与超时／连接
    /// 丢失可重试一次；4xx、401、离线、取消、解析失败立刻回滚。
    private static func isRetryableDeleteError(_ error: APIError) -> Bool {
        switch error {
        case .server(_, let status):
            return (status ?? 0) >= 500
        case .http(let status, _):
            return status >= 500
        case .network:
            return error.isTimeoutOrUnknownResult
        default:
            return false
        }
    }

    /// 重试回包“已删”：404（篇目已不在库里）或 409 changed（已在
    /// 回收站）都说明首请求已执行，篇目已删，按成功处理。
    private static func isDeleteAlreadyGone(_ error: APIError) -> Bool {
        switch error {
        case .notFound:
            return true
        case .server(let code, _):
            return code == "changed"
        case .http(let status, _):
            return status == 409
        default:
            return false
        }
    }

    /// 乐观删除成功分支（本批 ① 原样抽出）：图片逐出、引用失效、
    /// 详情快照失效、广场快照过滤、重拉对齐、通知刷新。
    private func handleDeleteEntrySuccess(entry: Entry, entryId: String, deleteBucket: String, accountId: Int?) {
        // 在途删除落盘（数据同步审阅 #7）：回包即落定，清记录。
        if let accountId = accountId {
            BearyPendingDelete.clear(entryId: entryId, accountId: accountId)
        }
        // 静态性能修复：删帖成功即逐出该篇图片的本机缓存（此前只靠
        // 24 小时 TTL 自然过期，TTL 内旧图仍可读）。只清本机缓存，
        // 服务端数据不动；软删除进回收站，恢复后从网络重下。
        BearyImageLoader.shared.evictEntryImages(keys: entry.images ?? [])
        BearySoundPlayer.play(.deleteSwoosh)
        // 乐观删除（本批 ①）：行已在确认时摘掉，此处不再调
        // removeDeletedEntry；成功分支只做成功才做的事（图片
        // 逐出、引用失效、详情快照失效、广场快照过滤、重拉对齐）。
        // 审计 2026-11-02 第十节：被引篇删除时定向失效引用缓存，
        // 旧引用卡不再按删除前拉到的全文渲染。
        BearyDiaryCardCell.invalidateQuote(id: entryId)
        // R22-B2：删除成功即失效该篇详情快照（发起时账号桶＋
        // 日记 ID），代次＋1 同时拦住删除前已排队的写盘；断网
        // 再点原链接不再读回旧正文，恢复后新回包重建快照。
        BearyDetailCache.invalidate(bucket: deleteBucket, entryId: entryId)
        if let uid = SessionManager.shared.currentUser?.id {
            let bucket = BearyFeedCache.bucket(userId: uid)
            // 审计 13：快照读盘异步化后的机械适配——读 + 过滤 +
            // 写回仍走同一缓存 IO 队列，写后读顺序有保证，语义不变。
            BearyFeedCache.load(bucket: bucket) { snap in
                guard let snap = snap else { return }
                let kept = snap.entries.filter { $0.id != entryId }
                if kept.count != snap.entries.count {
                    BearyFeedCache.save(bucket: bucket, entries: kept, hasMore: snap.hasMore)
                }
            }
        }
        self.feedVC?.refreshAll()
        // C4：个人页不再整页重拉——removeDeletedEntry 已按 id 摘篇、
        // 调公开计数、转发地图子页并刷表；广场 refreshAll
        // 保留（广场不在 C4 范围，其分页态仍靠重拉对齐）。
        // 本地通知：删篇可能影响今晚提醒（删了当天唯一一篇）与限时到期提醒。
        BearyLocalNotifications.shared.refreshAll(force: true)
        // 删除撤销（数据同步审阅 #9）：删除成功后 5 秒内可撤销——
        // 点撤销即从回收站恢复；5 秒内再删一篇时旧条被新条顶掉（单槽）。
        BearyDeleteUndoBar.show(in: self.view, message: NSLocalizedString("trash.toast.moved_to_trash", comment: ""), undoTitle: NSLocalizedString("common.undo", comment: "")) { [weak self] in
            guard let self = self else { return }
            self.restoreDeletedEntryAfterUndo(entryId: entryId)
        }
    }

    /// 乐观删除失败分支（本批 ① 原样抽出）：按原位插回四处行＋
    /// 原有口径 toast；401 走统一登录入口，不在此处另弹登录页。
    private func handleDeleteEntryFailure(entry: Entry, removal: OptimisticDeleteRemoval, error: APIError, accountId: Int?) {
        // 在途删除落盘（数据同步审阅 #7）：传输层失败（断网）保留
        // 记录，下次启动续传；其余失败已落定、清记录（行已回滚，
        // 用户在界面可再次确认重删）。
        if case .network = error {
            // 保留记录，等下次启动／回前台续传。
        } else if let accountId = accountId, let entryId = entry.id {
            BearyPendingDelete.clear(entryId: entryId, accountId: accountId)
        }
        // 乐观删除失败回滚（本批 ①）：DELETE 没成功，服务端
        // 没删——把该篇按原位插回四处行（行已不在时才插），
        // 再按原有口径 toast；用户可再次确认重试（在途标记已清）。
        self.restoreEntryAfterDeleteFailed(entry, removal: removal)
        if case .unauthorized = error {
            // 401 走统一登录入口，不在此处另弹登录页、不自动重删：
            // BearyAPI 回包时已触发全局 onUnauthorized（SessionManager
            // 清态 → 容器 toast“请先登录”+ 1.2s 后统一弹登录）；
            // 重新登录后用户须再次确认删除（在途标记已清，确认框可重开）。
            // 例外：回包时仍是登录态（旧账号在途请求的 401 被 epoch
            // 压住全局回调、或用户已重登），全局入口不会再弹，
            // 才落本地 toast 提示重试。
            if SessionManager.shared.isLoggedIn {
                self.showToast(message: NSLocalizedString("trash.toast.delete_failed", comment: ""))
            }
        } else {
            self.showToast(message: NSLocalizedString("trash.toast.delete_failed", comment: ""))
        }
    }

    /// 乐观删除失败回滚（本批 ①）：把该篇按原位插回时间线／首页／
    /// 个人页／搜索（各页 restore 内含“已在则不动”守卫，重复回滚不插重）。
    private func restoreEntryAfterDeleteFailed(_ entry: Entry, removal: OptimisticDeleteRemoval) {
        if let timelineRemoval = removal.timeline {
            timelineVC?.restoreDeletedEntry(entry, removal: timelineRemoval)
        }
        if let feedRemoval = removal.feed {
            feedVC?.restoreDeletedEntry(entry, removal: feedRemoval)
        }
        if let profileRemoval = removal.profile {
            profileVC?.restoreDeletedEntry(entry, removal: profileRemoval)
        }
        if let searchRemoval = removal.search {
            searchVC?.restoreDeletedEntry(entry, removal: searchRemoval)
        }
    }

    private func ensureTimelineVC() -> BearyTimelineViewController {
        if let vc = timelineVC { return vc }
        let vc = BearyTimelineViewController()
        vc.onOpenTrash = { [weak self] in self?.presentTrash() }
        // Q5 空态 CTA 接线：时间线空态“写一篇”与 FAB 同去向（未登录时 presentComposer 内弹原生登录页）。
        vc.onCompose = { [weak self] in self?.presentComposer() }
        vc.onOpenEntry = { [weak self] entry in
            self?.gotoEntryImmediately(entry: entry, source: .timeline)
        }
        // 收尾接线：编辑（无详情宿主）、删除（网页确认流程）、引用定位、互动同步首页。
        vc.onEditEntry = { [weak self] entry in
            self?.presentComposerForEdit(entry: entry)
        }
        vc.onDeleteEntry = { [weak self] entry in
            self?.confirmAndDeleteEntry(entry)
        }
        vc.onQuoteEntry = { [weak self] quoteId in
            self?.gotoEntry(entryId: quoteId)
        }
        // 标签 chip 点按走容器统一标签路由（见 presentTagPage）。
        vc.onOpenTag = { [weak self] tag in
            self?.presentTagPage(tag: tag)
        }
        vc.onInteractionChanged = { [weak self] changedId, likeCount, liked, bookmarked, emotes in
            self?.feedVC?.applyInteraction(entryId: changedId, likeCount: likeCount, likedByMe: liked, bookmarkedByMe: bookmarked, emotes: emotes)
        }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        addPageVC(vc, page: .timeline)
        timelineVC = vc
        vc.applyHeaderTopInset(visible: false)
        return vc
    }

    private func ensureProfileVC() -> BearyProfileViewController {
        if let vc = profileVC { return vc }
        let loggedIn = SessionManager.shared.isLoggedIn
        let vc: BearyProfileViewController
        if loggedIn {
            vc = BearyProfileViewController(ownProfileViewerUserIdValue: SessionManager.shared.currentUser?.id)
            profileGated = false
        } else {
            vc = BearyProfileViewController(ownProfileViewerUserIdValue: nil)
            profileGated = true
        }
        profileBuiltForUserId = SessionManager.shared.currentUser?.id
        vc.onOpenEntry = { [weak self] entry in
            self?.gotoEntryImmediately(entry: entry, source: .profile)
        }
        vc.onOpenFreshEntry = { [weak self] entry in
            self?.gotoEntryImmediately(entry: entry, skipSupplement: true, source: .profile)
        }
        // 照片墙进详情走独立来源（锚点问照片墙要该篇首张照片的视口位置，
        // 而非个人页列表行），见 photosDetailReturnAnchor。
        vc.onOpenEntryFromPhotos = { [weak self] entry in
            self?.gotoEntryImmediately(entry: entry, source: .photos)
        }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        // 收尾接线：返回/退出/编辑资料/齿轮菜单/行内互动（P3/P11，见 wireProfileVC）。
        wireProfileVC(vc, modal: false)
        addPageVC(vc, page: .me)
        profileVC = vc
        vc.applyHeaderTopInset(visible: false)
        return vc
    }

    /// 登录态翻转时重建我页（未登录 gated 视图 ↔ 已登录本人主页；账号变化时亦重建）。
    /// 账号隔离 2 号：账号变化时也可能在非我页调用——此时新页必须保持隐藏，
    /// 否则会盖住当前页；只有当前页是我页时才亮出。
    private func rebuildProfileVC() {
        if let old = profileVC {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
            pageColumns.removeValue(forKey: .me)
        }
        profileVC = nil
        ensureProfileVC().view.isHidden = (currentPage != .me)
        updateDesktopLayout()
    }

    private func ensureSearchVC() -> BearySearchViewController {
        if let vc = searchVC { return vc }
        let vc = BearySearchViewController(onOpenUser: { [weak self] user in
            // 验证组⑤：搜索跳转优先用 id（搜索 handle 不保证非空，旧 handle 优先在改名后会走偏）；
            // 无 id 时才回退 handle。
            if let userId = user.id {
                self?.presentUserProfile(userId: userId)
            } else if let handle = user.handle, !handle.isEmpty {
                self?.presentUserProfile(handle: handle)
            }
        }, onOpenEntry: { [weak self] entry in
            // 搜索行手头已有整条 Entry，直接即时开页、后台补齐（缓存优先，
            // 与卡片入口同款）；返回锚点照旧记（关键词＋行 id＋视口偏移），
            // 关闭时回原行原位，见 presentDetail / restoreDetailReturnPosition。
            self?.gotoEntryImmediately(entry: entry, source: .search)
        })
        // 收尾接线：搜索返回回首页（S4 返回行）。
        // 好友第一期（关注/回关模型）：搜索行回关直接调 follow 接口，不再经通知页。
        vc.onBack = { [weak self] in self?.showPage(.home) }
        // 左边缘右滑返回：手势开拖时亮出首页作底层画面（滑开处露首页而非空底），
        // 取消时藏回；完成走 onBack → showPage(.home) 接管显隐。
        vc.onEdgeSwipeUnderlyingVisibility = { [weak self] reveal in
            guard let self = self else { return }
            if reveal {
                self.feedVC?.view.isHidden = false
            } else if self.currentPage == .search {
                self.feedVC?.view.isHidden = true
            }
        }
        // 搜索行标签 chip 点按走容器统一标签路由（与卡片／时间线／详情同路）。
        vc.onOpenTag = { [weak self] tag in
            self?.presentTagPage(tag: tag)
        }
        addPageVC(vc, page: .search)
        searchVC = vc
        vc.applyHeaderTopInset(visible: false)
        return vc
    }

    /// 好友第一期：底栏第四段常驻页（互关列表；容器页，非 modal）。行点按进
    /// 对方主页走 presentUserProfile；好友页顶栏会话钮已去除，私信只从消息页进。
    /// 游客/未登录不建页：showPage 的门控已先拦（游客 Sheet、未登录 toast+登录门），
    /// 本页 load() 的 onRequireLogin 是第二道门。
    private func ensureFriendsVC() -> BearyFriendsViewController {
        if let vc = friendsVC { return vc }
        let vc = BearyFriendsViewController()
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        vc.onOpenUser = { [weak self] user in
            if let userId = user.id {
                self?.presentUserProfile(userId: userId)
            } else if let handle = user.handle, !handle.isEmpty {
                self?.presentUserProfile(handle: handle)
            }
        }
        vc.onBackToMessages = { [weak self] in self?.showPage(.messages) }
        // 左边缘右滑返回：手势开拖时亮出消息页作底层画面（滑开处露消息页而非空底），
        // 取消时藏回；完成走 onBackToMessages → showPage(.messages) 接管显隐。
        vc.onEdgeSwipeUnderlyingVisibility = { [weak self] reveal in
            guard let self = self else { return }
            if reveal {
                self.messagesVC?.view.isHidden = false
            } else if self.currentPage == .friends {
                self.messagesVC?.view.isHidden = true
            }
        }
        addPageVC(vc, page: .friends)
        friendsVC = vc
        vc.applyHeaderTopInset(visible: false)
        return vc
    }

    /// 消息页（Li 2026-11-03 定）：底栏“消息”段的根页——通知＋私信合成一列
    /// （真交错：两组行按时间倒序交错排，最新在最上，同时间戳通知行在前；
    /// 通知卡面点按推详情页，不再原地展开）；各复用既有页实例
    /// （通知页／会话列表页的类），不另写逻辑；
    /// 顶栏右钮进好友列表页（图标 icon_friends）。
    /// 游客/未登录不建页：showPage 的门控已先拦（游客登录门、未登录 toast+登录门），
    /// 本页 load() 的 onRequireLogin 是第二道门（两组子页各自接线）。
    private func ensureMessagesVC() -> BearyMessagesViewController {
        if let vc = messagesVC { return vc }
        let vc = BearyMessagesViewController()
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        vc.onOpenUserList = { [weak self] in
            self?.friendsOpenedFromMessages = true
            self?.showPage(.friends)
        }
        vc.onOpenEntry = { [weak self] entryId in self?.gotoEntry(entryId: entryId) }
        vc.onOpenUser = { [weak self] userId in self?.presentUserProfile(userId: userId) }
        vc.onOpenDM = { [weak self] peer in self?.presentDMChat(peer: peer) }
        vc.onOpenNotificationDetail = { [weak self] detailVC in self?.presentNotificationDetail(detailVC) }
        vc.onMessagesUnreadChanged = { [weak self] in self?.updateMessagesTabBadge() }
        vc.onOpenLetterPage = { [weak self] letterVC in self?.presentLetterPage(letterVC) }
        addPageVC(vc, page: .messages)
        messagesVC = vc
        updateMessagesTabBadge()
        vc.applyHeaderTopInset(visible: false)
        return vc
    }

    /// 好友第一期：会话列表容器页（互关私信；由好友列表页顶栏进入，返回回好友段）。
    private func ensureConversationsVC() -> BearyDMConversationsViewController {
        if let vc = conversationsVC { return vc }
        let vc = BearyDMConversationsViewController()
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        vc.onBack = { [weak self] in self?.showPage(.friends) }
        vc.onOpenChat = { [weak self] conversation in
            guard let peer = conversation.peer, peer.id != nil else { return }
            self?.presentDMChat(peer: peer)
        }
        addPageVC(vc, page: .conversations)
        conversationsVC = vc
        vc.applyHeaderTopInset(visible: false)
        return vc
    }

    /// 好友第一期（私信）：会话页 modal 全屏（聊天页）。peer 由调用方给
    ///（会话列表行自带对方信息；通知 dm 行现场拼最小 peer）。关闭后刷新
    /// 会话列表与通知未读（两页各走已有刷新入口）。
    /// fileprivate：同文件内的 SceneDelegate 推送点按路由（userNotificationCenter
    /// didReceive）也调此处，private 会编译不过；调用方仍只限本文件。
    fileprivate func presentDMChat(peer: BearyAPI.FriendUser) {
        // 远程开关（2026-11-19）：dm 关掉时不进聊天页，点按只 toast、不跳转；
        // 消息 tab 本身不动（通知行仍在里面）。四路入口（消息页会话行、通知
        // 页私信行、会话列表行、他人主页私信钮）都经此处，一处关全关。
        if BearyForceUpdateCenter.shared.isFeatureDisabled(.dm) {
            showToast(message: NSLocalizedString("common.feature_maintenance", comment: ""))
            return
        }
        guard peer.id != nil else {
            showToast(message: "打开会话失败，请重试")
            return
        }
        if SessionManager.shared.isGuestMode {
            presentLoginGate()
            return
        }
        guard SessionManager.shared.isLoggedIn else {
            presentLoginGate()
            return
        }
        let vc = BearyDMChatViewController(peer: peer)
        vc.modalPresentationStyle = .fullScreen
        // 全站返回手势补齐：私信页此前只有返回钮、没有左边缘右滑；改走
        // EdgeDismiss（onClosed 由 viewDidDisappear 的 isBeingDismissed 分支照常触发）。
        let dmChatEdgeDismiss = BearyEdgeDismissController()
        dmChatEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = dmChatEdgeDismiss
        self.dmChatEdgeDismiss = dmChatEdgeDismiss
        vc.onBack = { [weak vc] in
            vc?.dismiss(animated: BearyMotion.animated(true))
        }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        vc.onClosed = { [weak self] in
            if let conversations = self?.conversationsVC, conversations.isViewLoaded {
                conversations.refresh()
            }
            self?.notifVC?.refreshListIfUnreadChanged()
            if let messages = self?.messagesVC, messages.isViewLoaded {
                messages.refreshGroups()
            }
        }
        topmostViewController().present(vc, animated: BearyMotion.animated(true))
    }

    /// 首页“不再提示”：记持久化隐藏、藏礼物钮（走 setTopButtonVisible，间距同步由其收尾）；关闭由调用方经 onClose 走。
    private func dismissHomeInvitePrompt() {
        UserDefaults.standard.set(true, forKey: Self.homeInvitePromptDismissedKey)
        setTopButtonVisible(giftButton, visible: false)
    }

    /// 邀请弹窗：礼物钮点开系统 sheet（BearySystemSheet.present，宽 ≥821 居中 600、
    /// 宽 ≤820 底 sheet，带抓手与下滑关闭，点遮罩关闭由系统 sheet 自带 outside-tap
    /// 补齐）；内容、门控与未登录处理一律不动（礼物钮显隐仍由 applyLoginState/onUserChanged 的
    /// referral.enabled 门控决定；未登录时仍走本页 load() 的 onRequireLogin →
    /// presentLogin，与整页版同路径）。每次点开新建一页，viewDidLoad 拉取最新
    /// 邀请码与统计，不复用旧页；关闭只关弹窗，回到弹窗下的原页（不再强制回首页）。
    private func presentInvite() {
        // 远程开关（2026-11-19）：invite 关掉时不进邀请页，点按只 toast、不跳转。
        // 顶栏礼物钮与首页邀请提示都经此处；Plus 页入口另在
        // BearyPlusPageViewController.inviteButtonTapped 同款关。
        if BearyForceUpdateCenter.shared.isFeatureDisabled(.invite) {
            showToast(message: NSLocalizedString("common.feature_maintenance", comment: ""))
            return
        }
        // 游客模式：邀请入口全藏——礼物钮已隐藏，此处再拦一道：任何路径进邀请页
        // 都走登录门，不建 VC、不拉邀请码与统计（Invite VC 自身 load() 的
        // onRequireLogin 是第二道门，非游客未登录时仍走原登录页）；
        // 登录后恢复（游客旗已清，本分支不再触发，礼物钮由 applyLoginState 恢复）。
        if SessionManager.shared.isGuestMode {
            presentLoginGate()
            return
        }
        // 有在途弹窗时不叠弹（确认 sheet 同款口径，先到的弹窗为准）。
        guard presentedViewController == nil else { return }
        let vc = BearyInviteViewController()
        // 首页打开的邀请提示带“不再提示”：点后首页礼物钮永久隐藏，入口只留 Plus 页。
        vc.showsHomeDismissButton = true
        vc.onDismissHomePrompt = { [weak self, weak vc] in
            self?.dismissHomeInvitePrompt()
            vc?.onClose?()
        }
        vc.onClose = { [weak vc] in vc?.dismiss(animated: BearyMotion.animated(true)) }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        BearySystemSheet.present(vc, from: self)
    }

    private func ensureUserVC() -> UIViewController {
        guard let target = pendingUserTarget else { return ensurePlaceholder(.user) }
        // 账号隔离 2 号：缓存键含观看者 id——账号切换后观看者变化，
        // 旧他人页（旧观看者的点赞/收藏态与本人判定）不得复用，按新键重建。
        let viewerKey = SessionManager.shared.currentUser?.id.map(String.init) ?? "nil"
        let key: String
        switch target {
        case .id(let value): key = "id:\(value)|viewer:\(viewerKey)"
        case .handle(let value): key = "handle:\(value)|viewer:\(viewerKey)"
        }
        if let vc = userVC, userTargetKey == key { return vc }
        if let old = userVC {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
            pageColumns.removeValue(forKey: .user)
        }
        let vc: BearyProfileViewController
        switch target {
        case .id(let value):
            vc = BearyProfileViewController(userIdValue: value, viewerUserIdValue: SessionManager.shared.currentUser?.id)
        case .handle(let value):
            vc = BearyProfileViewController(handleValue: value, viewerUserIdValue: SessionManager.shared.currentUser?.id)
        }
        vc.onOpenEntry = { [weak self] entry in
            self?.gotoEntryImmediately(entry: entry)
        }
        vc.onOpenFreshEntry = { [weak self] entry in
            self?.gotoEntryImmediately(entry: entry, skipSupplement: true)
        }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        // iCity：拉黑后离页（回首页；信息流侧由广播自行清行）。
        vc.onBlockedUser = { [weak self] _ in self?.leaveBlockedProfile() }
        // P1-10：容器 .user 页同样接线（.me 页与 modal 页已有），否则空态 CTA
        // 与本人按钮（写一篇/编辑资料/齿轮等）点按无反应。
        wireProfileVC(vc, modal: false)
        // 左边缘右滑返回：容器态顶栏隐藏、没有返回钮，本手势是容器态唯一的
        // 返回路。只给容器他人页接：我页（.me）是 tab 根页、modal 页已有
        // EdgeDismiss，均不调 setupEdgeSwipeBack。
        vc.onEdgeSwipeUnderlyingVisibility = { [weak self] reveal in
            guard let self = self else { return }
            if reveal {
                self.feedVC?.view.isHidden = false
            } else if self.currentPage == .user {
                self.feedVC?.view.isHidden = true
            }
        }
        addPageVC(vc, page: .user)
        vc.setupEdgeSwipeBack()
        userVC = vc
        userTargetKey = key
        vc.applyHeaderTopInset(visible: false)
        return vc
    }

    /// 占位页懒建：页顶恒 view.top，居中一行说明文案。
    /// L4：占位页复用真页的列约束登记（首建即按桌面态定列，updateDesktopLayout 随真页一起开关）。
    /// W11/U25：他人主页回退（pendingUserTarget 为空时唯一现实可达路径）不再谎报“正在做原生版”，
    /// 改走“用户不存在，请重试”空态；标题与说明由占位页同时画出（见 BearyPlaceholderViewController）。
    private func ensurePlaceholder(_ page: ContainerPage) -> UIViewController {
        if let vc = placeholderVCs[page] { return vc }
        let title: String
        let message: String
        switch page {
        case .notif: title = "消息"; message = "这里还没有内容"
        case .timeline: title = "时间线"; message = "这里还没有内容"
        case .me: title = "我"; message = "这里还没有内容"
        case .search: title = "搜索"; message = "这里还没有内容"
        case .user: title = "个人主页"; message = "用户不存在，请重试"
        case .home: title = "首页"; message = "这里还没有内容"
        // 好友第一期：好友段与会话列表有真实页（pageView 分流），占位分支
        // 仅为 switch 穷尽而留，不可达。
        case .friends: title = "好友"; message = "正在做原生版"
        case .conversations: title = "私信"; message = "正在做原生版"
        // 消息页：真实页（pageView 分流），占位分支仅为 switch 穷尽而留，不可达。
        case .messages: title = "消息"; message = "正在做原生版"
        }
        let vc = BearyPlaceholderViewController(title: title, message: message)
        addChild(vc)
        vc.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(vc.view)
        let desktopNow = isDesktopLayout()
        let leading = vc.view.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        leading.isActive = !desktopNow
        let trailing = vc.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        trailing.isActive = !desktopNow
        let colWidth = vc.view.widthAnchor.constraint(equalToConstant: 600)
        colWidth.isActive = desktopNow
        let centerX = vc.view.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        centerX.isActive = desktopNow
        pageColumns[page] = PageColumn(leading: leading, trailing: trailing, colWidth: colWidth, centerX: centerX)
        // 顶栏透度批：占位页顶亦恒 view.top（常量 0）；其居中偏移已按新页高重算（见占位页 viewDidLayoutSubviews）。
        let placeholderTop = vc.view.topAnchor.constraint(equalTo: view.topAnchor, constant: 0)
        pageTopConstraints[page] = placeholderTop
        NSLayoutConstraint.activate([
            placeholderTop,
            vc.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        vc.didMove(toParent: self)
        vc.view.isHidden = true
        // L3：占位页出现时原生栏保持在最上层（与 ensureFeedVC 同口径，分段器在页之上、FAB 之下）。
        bringChromeToFront()
        placeholderVCs[page] = vc
        return vc
    }

    /// 原生登录页：底 sheet 弹窗（Li 2026-11-02 批准：整页改弹窗），登录页自带关闭钮（onCancelled）；登录成功后刷新登录态，
    /// 若当前在 gated 我页，onUserChanged 会把 gated 视图重建为本人主页。
    /// D7（收尾）：登录页一律从最上层 present，关闭只关登录页自身——详情/编辑器
    /// 等下层 modal 不会被连带关掉（旧 self.dismiss 会关掉整条 present 链）。
    private func presentLogin() {
        // U22：先算原始最上层——已有登录页时不再叠加；顶层是 alert 时先关掉它再弹登录，
        // 避免登录页以 alert 为 presenting 方、关闭层级错乱（关 alert 后递归重进本函数）。
        var rawTop: UIViewController = self
        while let next = rawTop.presentedViewController { rawTop = next }
        if rawTop is BearyWelcomeViewController || rawTop is BearyEmailLoginViewController { return }
        if rawTop is UIAlertController {
            rawTop.dismiss(animated: false) { [weak self] in self?.presentLogin() }
            return
        }
        let vc = BearyLoginSheet.make()
        vc.onCancelled = { [weak self, weak vc] in
            // 待续写意图随取消清除：取消即放弃本次写作入口触发的登录，
            // 不得留到用户下一次因别事登录时误开编辑器。
            self?.pendingComposerAfterLogin = false
            self?.pendingDraftBoxAfterLogin = false
            // 待切关注流意图随取消清除（pendingComposerAfterLogin 同口径）。
            self?.feedVC?.clearFollowingLoginIntent()
            // 添加账号会话守卫：从添加/过期重登进来的取消，在此恢复原会话；
            // 未登录直登时守卫未 arm、cancel 是空操作，原有取消行为不动。
            BearyLoginFinish.cancel(loginVC: vc)
        }
        vc.onLoggedIn = { [weak self, weak vc] referralText in
            // dismiss 前先取新注册标志（dismiss 后登录页可能释放）。
            let isNewRegistration = vc?.loggedInIsNew ?? false
            BearyLoginFinish.finish(loginVC: vc, referralText: referralText, refreshAfterDismiss: true) { [weak self] referralText, toastText in
                guard let self = self else { return }
                // 登录→写日记恢复：写作入口触发登录门时记下的意图，
                // 在此消费一次。只在 refreshMe 已确认登录、且栈上无
                // 编辑器、无其他 modal 在前时开编辑器；条件不满足
                // 直接丢弃意图（见 pendingComposerAfterLogin 注释），
                // 不自动重试、不留到下次登录。写第一篇优先于注册后引导。
                let shouldResumeComposer = self.pendingComposerAfterLogin
                self.pendingComposerAfterLogin = false
                if shouldResumeComposer && SessionManager.shared.isLoggedIn
                    && !self.isComposerPresented() && self.presentedViewController == nil {
                    // 审计登录杂项：邀请绑定反馈落点——进 App 后 BearyToast 一次。
                    if let text = toastText {
                        self.showToast(message: text)
                    }
                    self.presentComposer()
                    return
                }
                // 新注册：走注册后资料页（登录改版 2026-11-26，取代 ID 卡引导；
                // 只给新注册用户、只弹一次）。
                // 邀请绑定文案暂存，等资料页走完再 toast
                //（资料页全屏盖住主页时 toast 不可读，故不立即弹）。
                if isNewRegistration, let userId = SessionManager.shared.currentUser?.id, SessionManager.shared.isLoggedIn,
                    !Self.isProfileSetupSeen(userId: userId) {
                    // 先立 pending、暂存 toast，再看有没有 modal——modal 在前时
                    // 本轮不弹，pending 已立，下次冷启动／modal 清掉后凭它恢复，
                    // 不再丢资料页；toast 也不走通用路，等资料页走完再弹。
                    if let text = referralText, !text.isEmpty {
                        self.stashReferralToast(text, userId: userId)
                    }
                    Self.markProfileSetupPending(userId: userId)
                    if self.presentedViewController == nil {
                        self.presentProfileSetupAfterRegistration()
                    }
                    return
                }
                // 其余登录：原有行为（邀请绑定 toast；无待续写意图）。
                // 注意：原代码以 referralText 非空为守卫直接 return，会把
                // 下面的待续写恢复一并跳过，故上面先消费意图再 toast，
                // 两路互不阻塞。
                if let text = toastText {
                    self.showToast(message: text)
                }
                // 第 25 轮 18 项：草稿箱意图同款消费——登录成功后自动打开草稿箱；
                // 条件不满足直接丢弃，不留到下次登录。
                if self.pendingDraftBoxAfterLogin {
                    self.pendingDraftBoxAfterLogin = false
                    if SessionManager.shared.isLoggedIn
                        && !self.isComposerPresented() && self.presentedViewController == nil {
                        self.presentDraftBoxFromChrome()
                    }
                }
                // 登录→正在关注恢复：未登录时点“正在关注”段触发登录门时记下的意图，
                // 在此消费一次。只在 refreshMe 已确认登录、且用户仍在首页时切入关注流；
                // 已不在首页直接丢弃意图（见 BearyFeedViewController
                // resumeFollowingAfterLogin／clearFollowingLoginIntent 注释），
                // 不自动重试、不留到下次登录。
                if self.currentPage == .home {
                    self.feedVC?.resumeFollowingAfterLogin()
                } else {
                    self.feedVC?.clearFollowingLoginIntent()
                }

            }
        }
        // 游客模式入口：登录页“先逛逛”回调；容器负责关登录页后进游客态。
        vc.onGuestMode = { [weak self, weak vc] in
            // 游客不写日记：待续写意图随进游客态清除，之后登录不再误开编辑器。
            self?.pendingComposerAfterLogin = false
            self?.pendingDraftBoxAfterLogin = false
            // 待切关注流意图随进游客态清除（游客无正在关注段）。
            self?.feedVC?.clearFollowingLoginIntent()
            vc?.dismiss(animated: BearyMotion.animated(true)) {
                self?.enterGuestMode()
            }
        }
        // Sheet 弹窗帧由 BearyLoginSheetPresentationController 定（跟内容高走），
        // 不再是全屏 bounds，117 全屏帧复位兜底不再适用、删除。
        topmostViewController().present(vc, animated: BearyMotion.animated(true))
    }

    // MARK: - 游客模式（只读）门控

    /// 受限动作统一入口：游客与非游客一律直走登录底 sheet（2026-11-02 起
    /// 游客提示 Sheet 已删：登录弹窗自带“先逛逛”，关闭即回原地，与“暂不”同效）。
    /// 原有 onRequireLogin 调用点一律改走本方法；顶栏登录钮（didTapLogin）
    /// 与登录页本身仍直走 presentLogin。
    private func presentLoginGate() {
        presentLogin()
    }

    /// 进入游客模式：置游客旗（SessionManager 内存态），刷游客 chrome，进首页广场。
    /// 调用点：登录页“先逛逛”回调（登录页已关闭后执行）。
    private func enterGuestMode() {
        SessionManager.shared.isGuestMode = true
        applyLoginState(nil)
        setBarsVisible(true, animated: BearyMotion.animated(true))
        showPage(.home)
    }

    /// Toast 落点用：当前可见的底部 chrome（FAB 优先于底栏）在 container
    /// 坐标系中的顶边；FAB 与底栏均不可见时返回 nil。可见性判据与
    /// setBarsVisible 的同步口径一致：isUserInteractionEnabled 在动画外
    /// 同步改，alpha 动画中读到的是目标态；动画中途（≤0.26s）读到的
    /// 是目标态而非飞行态，toast 至多一瞬偏高／偏低，不会被挡。
    /// 调用方（BearyToast）只在容器页是 Chrome 子页时调本方法；模态页
    /// 的 parent 链到不了 Chrome，走 -32 回落，不读这里。
    func toastObstructionTop(in container: UIView) -> CGFloat? {
        guard let chromeWindow = view.window, container.window === chromeWindow else { return nil }
        let barView: UIView? = bottomSegmented
        let candidates: [UIView?] = [fabContainerView, barView, bottomBlurView]
        for candidate in candidates {
            guard let chromeView = candidate,
                  chromeView.isUserInteractionEnabled,
                  chromeView.alpha > 0,
                  chromeView.bounds.width > 0,
                  chromeView.bounds.height > 0 else { continue }
            return chromeView.convert(chromeView.bounds, to: container).minY
        }
        return nil
    }

    /// 发布 pill 的底锚：底栏/FAB 顶沿的 layout 锚点（2026-11-14 盖底栏修）。
    /// 锚点是 layout 位置，不受藏栏 transform 影响——栏藏起时锚点仍在栏将
    /// 回到的位置上，pill 永远悬在栏上方 12pt，不会像旧的一次性安全区常数
    /// 那样在栏藏起回落 -32 时落进底栏带里（底栏顶在安全区底之上 64pt）。
    /// FAB 只在首页/时间线且登录态开放时才参与（与 setBarsVisible 的 fabVisible
    /// 结构口径一致，不含瞬时藏栏态）；其余页锚底栏顶沿。底栏/FAB 均未建好
    /// 时返回 nil，调用方回落旧的安全区常数。
    func publishPillObstructionTopAnchor() -> NSLayoutYAxisAnchor? {
        let fabStructural = (currentPage == .home || currentPage == .timeline) && isComposeEntryAllowedByLoginState
        if fabStructural, let fab = fabContainerView {
            return fab.topAnchor
        }
        return bottomSegmented?.topAnchor
    }

    /// 个人主页通用回调接线（我页与他人主页 modal 共用；onOpenEntry/onRequireLogin 各处自接）。
    private func wireProfileVC(_ vc: BearyProfileViewController, modal: Bool) {
        vc.onBack = { [weak self] in
            if modal {
                // 嵌套 modal（标签页 → 个人页）：只关本层个人页 nav、回标签页。
                // 旧 self?.dismiss 关的是 chrome 直呈的那层（标签 nav），会把
                // 标签页连个人页一起关掉、落回首页；直呈 modal 时 topmost 即
                // 本层 nav，行为与旧口径一致。
                self?.topmostViewController().dismiss(animated: BearyMotion.animated(true))
            } else {
                self?.showPage(.home)
            }
        }
        // C6 卡片上下文菜单编辑/删除：与时间线同口径（编辑→编辑器，删除→确认流程）。
        vc.onEditEntry = { [weak self] entry in
            self?.presentComposerForEdit(entry: entry)
        }
        vc.onDeleteEntry = { [weak self] entry in
            self?.confirmAndDeleteEntry(entry)
        }
        // 第七轮审计 01：卡片标签点按走容器统一标签路由（见 presentTagPage）——
        // modal 他人主页与「我的」页共用：标签页自成 modal，详情盖在标签页上、
        // 关详情回标签列表；旧 openTagPage 的 nav push 在 modal 内会随
        // dismiss-then-detail 丢页、在根容器页是静默空操作，均已作废。
        vc.onOpenTag = { [weak self] tag in
            self?.presentTagPage(tag: tag)
        }
        // B6：退出只发一次：成功才清本地态，
        // 失败 toast“退出失败，请重试”并保留会话（401 由 BearyAPI.logout 侧映射为成功，此处不另判）。
        vc.onLogout = { [weak self] in
            // 第七轮审计 03：登出回包账号绑定——发起时捕获账号 ID＋authEpoch，
            // 回包先校验；已切号时只定向清发起账号，不碰当前号、不清 cookie、
            // 不做淡出动画（登录态未翻转，无需过渡）。
            let accountId = SessionManager.shared.currentUser?.id
            let epoch = BearyAPI.shared.authEpoch
            BearyAPI.shared.logout { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    switch result {
                    case .success:
                        guard SessionManager.shared.isCurrentAuthSession(accountId: accountId, epoch: epoch) else {
                            if let accountId = accountId {
                                SessionManager.shared.purgeLocalState(forAccountId: accountId)
                            }
                            return
                        }
                        // A6-2：退出登录的界面过渡（淡出/淡入两段各 0.14s、合计 0.28s，
                        // 已落在视觉清单第 8 项 0.24–0.28s 档内，故两段时长不动；
                        // 减动效直换）：当前页内容先淡出，态翻转后的原地刷新落在淡出中，
                        // 再淡回。登出逻辑本身不动：API 成功→清 cookie→本地退出→失败 toast 原样。
                        let clearLogoutState = {
                            SessionManager.shared.clearLocalCookies()
                            SessionManager.shared.signOutLocally()
                        }
                        if UIAccessibility.isReduceMotionEnabled || self.currentPage == .me {
                            // 减动效直换；.me 页由 onUserChanged→showPage 的 0.26s 交叉淡入承接，不双驱动。
                            clearLogoutState()
                        } else {
                            let logoutPageView: UIView? = {
                                guard let page = self.currentPage else { return nil }
                                switch page {
                                case .home: return self.feedVC?.view
                                case .timeline: return self.timelineVC?.view
                                case .notif: return self.notifVC?.view
                                case .me: return self.profileVC?.view
                                case .search: return self.searchVC?.view
                                case .user: return self.userVC?.view
                                default: return nil
                                }
                            }()
                            if let pageView = logoutPageView {
                                UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
                                    pageView.alpha = 0
                                    clearLogoutState()
                                }) { _ in
                                    UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
                                        pageView.alpha = 1
                                    })
                                }
                            } else {
                                clearLogoutState()
                            }
                        }
                        // 退出登录后回首启登录页（可再先逛逛）：下一 runloop 弹，
                        // 让 onUserChanged 的回首页先落位。
                        DispatchQueue.main.async { [weak self] in self?.presentLogin() }
                    case .failure:
                        self.showToast(message: "退出失败，请重试")
                    }
                }
            }
        }
        vc.onEditProfile = { [weak self] in self?.presentEditProfile() }
        // 好友第一期：个人页模块区“好友”行已作废（好友列表改走底栏第四段），
        // 本处不再接线；他人页关注钮接线见 refreshFollowState。
        // 批 C：本人页“更多日记”→ 时间线页；他人页按钮不显示，不会触发。
        // modal 态（他人 @ 链 modal 里恰好是本人时）先关 modal 再切页，
        // 与 modal onOpenEntry 的先关后跳同口径。
        vc.onOpenTimeline = { [weak self] in
            if modal {
                self?.dismiss(animated: BearyMotion.animated(true)) {
                    self?.showPage(.timeline)
                }
            } else {
                self?.showPage(.timeline)
            }
        }
        // 热力图点某天 → 时间线该日：先切页（pageView 保底建时间线页），再选日。
        vc.onOpenTimelineDay = { [weak self] dayKey in
            if modal {
                self?.dismiss(animated: BearyMotion.animated(true)) {
                    self?.showPage(.timeline)
                    self?.timelineVC?.openDay(key: dayKey)
                }
            } else {
                self?.showPage(.timeline)
                self?.timelineVC?.openDay(key: dayKey)
            }
        }
        // C2：齿轮不再弹菜单，直接开设置页；教程与外观改由设置页内入口承载
        // （设置页通用组：使用指南行走 onShowTutorial、主题三档行；外观 Popover
        // 已随 G3 删除，齿轮路径不再触发）。
        vc.onShowTutorial = { [weak self] in self?.presentOnboarding(mode: .replay) }
        vc.onOpenAccountSettings = { [weak self] in self?.presentSettings() }
        vc.onOpenDMChat = { [weak self] peer in self?.presentDMChat(peer: peer) }
        vc.onInteractionChanged = { [weak self] changedId, likeCount, liked, bookmarked, emotes in
            self?.feedVC?.applyInteraction(entryId: changedId, likeCount: likeCount, likedByMe: liked, bookmarkedByMe: bookmarked, emotes: emotes)
        }
    }

    /// P11：编辑资料页（modal 全屏；保存/取消只关本页，保存后刷新我页与首页）。
    /// 封面初值（审计 N6 调用侧）：按网页口径由当前用户 id 与 coverVer 拼
    /// /beary/api/users/:id/cover?v=<coverVer> 并加 teddyhn.com 前缀；
    /// coverVer 为空或 0（或无 id）时仍传 nil，页内封面预览初始为空；
    /// 换封面/移除封面仍可走保存流程，保存只发改动字段。
    /// A7：已确认的账号 ID 与本人主页已有的签名一并传入（首屏直接带初值，
    /// 签名和链接一起显示）；主页未拉到签名时传 nil，页内按已知 ID 补查。
    private func presentEditProfile() {
        let user = SessionManager.shared.currentUser
        let coverUrl: String?
        if let id = user?.id, let ver = user?.coverVer, ver != 0 {
            coverUrl = BearyImageURLs.base + "/beary/api/users/\(id)/cover?v=\(ver)"
        } else {
            coverUrl = nil
        }
        let vc = BearyEditProfileViewController(displayName: user?.displayName, handle: user?.handle, avatarUrl: user?.avatar, coverUrl: coverUrl, userId: user?.id, signature: profileVC?.currentSignature)
        vc.modalPresentationStyle = .fullScreen
        vc.onSaved = { [weak self, weak vc] in
            vc?.dismiss(animated: BearyMotion.animated(true)) {
                self?.profileVC?.reloadProfile()
                self?.feedVC?.refreshAll()
            }
        }
        vc.onCancel = { [weak self, weak vc] in
            vc?.dismiss(animated: BearyMotion.animated(true)) {
                // 取消返回也重贴存量主题：编辑页里改了景深背景只写 UserDefaults，
                // 不重拉资料时个人页仍是旧主题，这里补一次（保存返回走 reloadProfile，
                // 资料回包后已有同款重贴，不重复）。
                self?.profileVC?.refreshStoredFestivalTheme()
            }
        }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        // G1：边缘返回（Li 批准的原生返回口径）：进出动画为 EdgeDismiss 自带的
        // slide 右滑入；attach 须在 present 之前，调用方强持有防手势中途失效。
        let editProfileEdgeDismiss = BearyEdgeDismissController()
        editProfileEdgeDismiss.attach(to: vc)
        // 编辑资料三件套第 1 项：边缘右滑与关闭钮共用 VC 的统一退出判断
        // （requestExit）；有未保存改动或保存中时，手势 .began 即拦截并弹
        // 确认 / 提示，不先滑走、事后补确认；无改动时返回 true，手势照常驱动 dismiss。
        editProfileEdgeDismiss.shouldAllowInteractiveDismiss = { [weak vc] in
            vc?.requestExit(interactive: true) ?? true
        }
        vc.transitioningDelegate = editProfileEdgeDismiss
        self.editProfileEdgeDismiss = editProfileEdgeDismiss
        topmostViewController().present(vc, animated: BearyMotion.animated(true))
    }

    /// 设置页（modal 全屏，与编辑资料页同款呈现；2026-10-26：原独立账户页
    /// 已整体迁移为本页「账号与安全」分区，旧 BearyAccountViewController 已删除）。
    /// 未登录时页内走 onRequireLogin（容器弹登录页）；注销成功后容器清 cookie、
    /// 本地退出并关闭本页（服务端在注销发起时已清全部会话），再回首页。
    private func presentSettings() {
        let vc = BearySettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        // 设置页进场宽度三段变修：fadeRise 只定根视图帧 + 播淡入上移，不做
        // 内部布局；本页每次呈现新建，呈现前从未在最终帧布局过，首批内部
        // 布局（scrollView frameLayoutGuide → 内容列宽、821 上限开关）会落在
        // 0.26s 淡入窗口里分步完成，卡片宽度随之分段跳变。此处呈现前先在
        // 最终帧布局一次定帧，进场动画只剩淡入上移，卡片首帧即正常宽度；
        // 只布局不动数据（loadAll 照常由 viewDidLoad 触发）与过渡本身。
        vc.loadViewIfNeeded()
        vc.view.frame = topmostViewController().view.window?.bounds ?? UIScreen.main.bounds
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        // G1：边缘返回（Li 批准的原生返回口径）：进出动画由 fadeRise 淡入上移
        // 换成 EdgeDismiss 自带的 slide 右滑入；呈现前定帧布局不动（首帧宽度仍靠它）。
        let settingsEdgeDismiss = BearyEdgeDismissController()
        settingsEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = settingsEdgeDismiss
        self.settingsEdgeDismiss = settingsEdgeDismiss
        vc.onClose = { [weak vc] in vc?.dismiss(animated: BearyMotion.animated(true)) }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        // 退出登录后回首启登录页（可再先逛逛）：设置页退出成功后先关本页再弹登录页。
        vc.onLoggedOut = { [weak self, weak vc] in
            vc?.dismiss(animated: BearyMotion.animated(true)) {
                self?.presentLogin()
            }
        }
        // C2：设置页通用组内「使用指南」行 → 教程重播页（原齿轮菜单项迁移）。
        vc.onShowTutorial = { [weak self] in self?.presentOnboarding(mode: .replay) }
        vc.onAccountDeleted = { [weak self, weak vc] in
            SessionManager.shared.clearLocalCookies()
            SessionManager.shared.signOutLocally()
            vc?.dismiss(animated: BearyMotion.animated(true)) {
                self?.showPage(.home)
            }
        }
        // 115 设置页空白守卫（根因未证实）：全屏 modal 呈现完成时把
        // 设置页 view.frame 复位到窗口 bounds，排除转场中途打断留下
        // 的位移残留（呈现前定帧布局已做一次，这里是完成时的第二道
        // 保险；只复位 frame，不重建、不重播动效）。
        topmostViewController().present(vc, animated: BearyMotion.animated(true)) { [weak vc] in
            guard let vc = vc, let window = vc.view.window else { return }
            let bounds = window.bounds
            // 与设置子页 presentSettingsPage 同口径：先复位 transform 再写
            // frame——呈现完成时若用户已在拖动（transform 非单位阵），
            // 直接写 frame 会连 center 一起改掉，松手后整页偏左。
            if vc.view.frame != bounds || !vc.view.transform.isIdentity {
                vc.view.transform = .identity
                vc.view.frame = bounds
                vc.view.setNeedsLayout()
                vc.view.layoutIfNeeded()
            }
        }
    }

    /// 引导页弹出（v3 四页版）：引导 UI 在 BearyOnboardingViewController.swift
    /// 内定义；容器只负责全屏模态弹出与四个回调的接线。seen 标记归属（审计登录
    /// 杂项复核结论，2026-11-02）：闭包已设置时 VC 不写 seen、不 dismiss，全部由
    /// 容器负责——下方四个回调（compose / browse / guestBrowse）与
    /// presentLoginOverOnboarding 的成功 / 游客分支均已逐项核实写 seenKey，
    /// 不存在“回调只跳转不写 key”的分支；跳过由 VC 自己写 seen＋dismiss，
    /// 不经过这里。旧版预加载与旧版回调均已随 v3 删除，不再引用。
    /// 退出一律短暂淡出：crossDissolve 使弹出与所有退出（含 VC 自行 dismiss 的
    /// 跳过与兜底走完）均为淡入淡出，无需改 VC 文件；减动效时 animated:false
    /// 仍为瞬时切换。不闪白、不重播启动页、不加额外倒计时；数据未加载完用
    /// 现有加载态，不伪造进度、不加假加载步骤。
    private func presentOnboarding(mode: BearyOnboardingViewController.Mode) {
        let vc = BearyOnboardingViewController(mode: mode)
        vc.modalPresentationStyle = .fullScreen
        vc.modalTransitionStyle = .crossDissolve
        // 登录：盖在引导页之上弹（见 presentLoginOverOnboarding）；取消只关登录页
        // 即露出引导页，不写 seen——用户仍在引导中，下次冷启动应再次出现。
        vc.onRequestLogin = { [weak self, weak vc] in
            guard let self = self, let vc = vc else { return }
            self.presentLoginOverOnboarding(vc, mode: mode)
        }
        // 游客：写 seen，进游客态（主页已在引导层下准备好），淡出引导层即露出主页。
        vc.onRequestGuestBrowse = { [weak self, weak vc] in
            guard let self = self, let vc = vc else { return }
            UserDefaults.standard.set(true, forKey: BearyOnboardingViewController.seenKey)
            self.enterGuestMode()
            vc.dismiss(animated: BearyMotion.animated(true))
        }
        // 写第一篇：写 seen，淡出引导层后再开编辑器（dismiss 完成回调里开，避免
        // 编辑器以引导页为 presenting 方、关闭层级错乱）。
        vc.onRequestCompose = { [weak self, weak vc] in
            guard let self = self, let vc = vc else { return }
            UserDefaults.standard.set(true, forKey: BearyOnboardingViewController.seenKey)
            vc.dismiss(animated: BearyMotion.animated(true)) { [weak self] in self?.presentComposer() }
        }
        // 先逛逛：写 seen，淡出引导层；已在主页时不重复 showPage（showPage(.home)
        // 在已在主页且在顶部时会触发刷新，首启不得多一次拉取），仅不在主页时切过去
        // （重播场景：从设置页回主页）。
        vc.onRequestBrowse = { [weak self, weak vc] in
            guard let self = self, let vc = vc else { return }
            UserDefaults.standard.set(true, forKey: BearyOnboardingViewController.seenKey)
            vc.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                guard let self = self, self.currentPage != .home else { return }
                self.showPage(.home)
            }
        }
        // 117 终态偏离兜底：引导重播页同样走全屏 modal，呈现完成时帧偏离就复位。
        topmostViewController().present(vc, animated: BearyMotion.animated(true)) { [weak vc] in
            guard let vc = vc, let window = vc.view.window else { return }
            let bounds = window.bounds
            if vc.view.frame != bounds || !vc.view.transform.isIdentity {
                vc.view.transform = .identity
                vc.view.frame = bounds
                vc.view.setNeedsLayout()
                vc.view.layoutIfNeeded()
            }
        }
    }

    /// 引导页内的登录：与 presentLogin 同款登录底 sheet，但以引导页为 presenting 方、
    /// 盖在引导页之上弹出（不用 topmostViewController，避免登录页落到别层；
    /// presentLogin 本体不动，其他调用点行为一字不变）。
    /// 取消：只关登录页（presentLogin 同款），露出引导页，不写 seen。
    /// 成功：写 seen，连关登录页＋引导页；firstLaunch 在 /me 确认登录后开编辑器
    /// （原目标操作＝开始记录），replay 仅回设置页（关引导层即露出）。
    /// 登录页“先逛逛”：同 onRequestGuestBrowse（写 seen＋进游客态＋淡出引导层）。
    /// 时序注意：登录页只发 onLoggedIn、不直接立 currentUser（容器随后 refreshMe
    /// 才立），故编辑器必须等 refreshMe 回包确认已登录再开，否则 presentComposer
    /// 的未登录守卫会把用户弹回登录页；/me 网络失败未证实登录时不开编辑器，
    /// 只落主页（onNetworkUnstable 已 toast，不伪造进度）。
    private func presentLoginOverOnboarding(_ onboarding: BearyOnboardingViewController, mode: BearyOnboardingViewController.Mode) {
        guard !(onboarding.presentedViewController is BearyWelcomeViewController) else { return }
        let vc = BearyLoginSheet.make()
        vc.onCancelled = { [weak vc] in
            // 添加账号会话守卫：守卫只在添加/过期重登流程 arm，此处正常
            // 是空操作；补上是防游客态等迂回路径下守卫仍 armed 时，后续
            // 一次取消把新号恢复成旧号。
            BearyLoginFinish.cancel(loginVC: vc)
        }
        vc.onLoggedIn = { [weak self, weak vc, weak onboarding] referralText in
            // 新号登录成功先解 arm（当前态即新号，不得再恢复原号）。
            SessionManager.shared.completeAccountAddSession()
            // M9：dismiss 前先取新注册标志（dismiss 后登录页可能释放）。
            let isNewRegistration = vc?.loggedInIsNew ?? false
            // 登录页瞬时撤掉（不播滑下，避免成功路径上引导页闪现两次动效），
            // 随后引导层淡出；seen 写在登录成功时（与 /me 成败无关）。
            // 引导层立即淡出（不等 /me），避免 /me 等待期间用户在引导页上
            // 重复点登录；编辑器在 refreshMe 完成回调里按登录态决定开不开。
            vc?.dismiss(animated: false) { [weak self] in
                guard let self = self else { return }
                UserDefaults.standard.set(true, forKey: BearyOnboardingViewController.seenKey)
                onboarding?.dismiss(animated: BearyMotion.animated(true))
                // M9：这里注册的新号也走注册后资料页——先等 /me 回来再定身份
                //（登录刚成功时 currentUser 还是旧号），toast 暂存不立即弹。
                if isNewRegistration {
                    SessionManager.shared.refreshMe { [weak self] _ in
                        DispatchQueue.main.async { [weak self] in
                            guard let self = self, SessionManager.shared.isLoggedIn,
                                  let userId = SessionManager.shared.currentUser?.id,
                                  !Self.isProfileSetupSeen(userId: userId) else { return }
                            if let text = referralText, !text.isEmpty {
                                self.stashReferralToast(text, userId: userId)
                            }
                            Self.markProfileSetupPending(userId: userId)
                            self.presentProfileSetupAfterRegistration()
                        }
                    }
                    return
                }
                // 审计登录杂项：邀请绑定反馈落点——引导层淡出、露出主页时 toast
                // 一次基础文案（此时 refreshMe 尚未回包，Plus 到期日补全只在主
                // 登录路径做；firstLaunch 随后开编辑器时 toast 会被全屏编辑器盖住，
                // 属已知局限，replay 路径可完整看到）。
                if let text = referralText, !text.isEmpty {
                    self.showToast(message: text)
                }
                SessionManager.shared.refreshMe { [weak self] _ in
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, mode == .firstLaunch,
                              SessionManager.shared.isLoggedIn else { return }
                        self.presentComposer(silentDisabled: true)
                    }
                }
            }
        }
        vc.onGuestMode = { [weak self, weak vc, weak onboarding] in
            vc?.dismiss(animated: false) { [weak self] in
                guard let self = self else { return }
                UserDefaults.standard.set(true, forKey: BearyOnboardingViewController.seenKey)
                self.enterGuestMode()
                onboarding?.dismiss(animated: BearyMotion.animated(true))
            }
        }
        onboarding.present(vc, animated: BearyMotion.animated(true))
    }

    // MARK: - 注册后资料页与链路收尾（2026-11-26 登录改版，ID 卡链路已删）

    /// 冷启动补触发（veil 完成后，见 viewDidAppear 与 removeLaunchVeil）：
    /// 新注册登录时立 pending，中途被杀则下次冷启动凭它恢复资料页，只弹一次。
    /// 已有 modal 在前时不弹（pending/seen 不动，下次冷启动再试）。
    private func maybePresentPendingPostRegistrationOnboarding() {
        guard SessionManager.shared.isLoggedIn else { return }
        guard let userId = SessionManager.shared.currentUser?.id else { return }
        guard presentedViewController == nil else { return }
        // 登录改版（2026-11-26）：资料页优先——登录时立了 pending、中途被杀，
        // 下次冷启动凭它恢复资料页；只弹一次。
        if Self.isProfileSetupPending(userId: userId) && !Self.isProfileSetupSeen(userId: userId) {
            presentProfileSetupAfterRegistration()
            return
        }
        // 链路已走完、但邀请绑定 toast 还没弹（资料页打开时被杀）：补弹一次。
        if let text = UserDefaults.standard.string(forKey: Self.referralToastKey(userId: userId)) {
            UserDefaults.standard.removeObject(forKey: Self.referralToastKey(userId: userId))
            pendingReferralToast = nil
            showToast(message: text)
        }
    }

    /// 注册后资料页（登录改版 2026-11-26）：新注册登录完直接进简单资料页
    /// （头像＋名字＋简介），取代旧的注册后引导＋ID 卡链路。
    /// 只给新注册用户、只弹一次；存完（或未改动）后写 seen、关本页、补弹暂存的
    /// 邀请绑定 toast。冷启动补触发走 maybePresentPendingPostRegistrationOnboarding。
    private func presentProfileSetupAfterRegistration() {
        guard SessionManager.shared.isLoggedIn, let userId = SessionManager.shared.currentUser?.id else { return }
        guard !Self.isProfileSetupSeen(userId: userId) else { return }
        guard presentedViewController == nil else { return }
        let vc = BearyProfileSetupViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全页视差过渡（2026-11-30 Li 定所有页都这样改）：与详情页同款
        // EdgeDismiss（进从右滑入、后页左移约 11%＋暗约 4.5%，右滑返回
        // 跟手、过半完成）；此前是系统默认上滑、无左边缘右滑。
        let profileSetupEdgeDismiss = BearyEdgeDismissController()
        profileSetupEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = profileSetupEdgeDismiss
        self.profileSetupEdgeDismiss = profileSetupEdgeDismiss
        vc.onFinished = { [weak self, weak vc] in
            guard let strongSelf = self else { return }
            Self.markProfileSetupSeen(userId: userId)
            vc?.dismiss(animated: BearyMotion.animated(true)) {
                strongSelf.finishPostRegistrationChain()
            }
        }
        topmostViewController().present(vc, animated: BearyMotion.animated(true))
    }

    /// 注册后链路收尾：表单/卡片都关了之后，把暂存的邀请绑定文案 toast 一次。
    private func finishPostRegistrationChain() {
        // 内存那份优先；被杀后只剩持久化那份（链路走完才清）。
        var text = pendingReferralToast
        pendingReferralToast = nil
        if text == nil, let userId = SessionManager.shared.currentUser?.id {
            text = UserDefaults.standard.string(forKey: Self.referralToastKey(userId: userId))
        }
        if let userId = SessionManager.shared.currentUser?.id {
            UserDefaults.standard.removeObject(forKey: Self.referralToastKey(userId: userId))
        }
        if let text = text {
            showToast(message: text)
        }
    }

    /// 回收站：全屏 modal，关闭钮由 TrashVC 自带（onClose 设置后才显示）。
    /// Plus 页（设置页 presentPlusPage 同款呈现：窄屏全屏＋左缘右滑、宽屏默认呈现）。
    private func presentPlusPage() {
        let page = BearyPlusPageViewController(isPlus: BearyPlusGate.isRealPlus(user: SessionManager.shared.currentUser))
        if traitCollection.horizontalSizeClass == .compact {
            page.modalPresentationStyle = .fullScreen
            let edgeDismiss = BearyEdgeDismissController()
            edgeDismiss.attach(to: page)
            page.transitioningDelegate = edgeDismiss
            plusPageEdgeDismiss = edgeDismiss
        }
        present(page, animated: BearyMotion.animated(true))
    }

    private func presentTrash() {
        // 游客模式（只读）：回收站不对游客开放，深链到此一律走登录弹窗。
        if SessionManager.shared.isGuestMode {
            presentLoginGate()
            return
        }
        let vc = BearyTrashViewController()
        vc.modalPresentationStyle = .fullScreen
        // G1：边缘返回（Li 批准的原生返回口径）：进出动画由 fadeRise 淡入上移
        // 换成 EdgeDismiss 自带的 slide 右滑入。
        let trashEdgeDismiss = BearyEdgeDismissController()
        trashEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = trashEdgeDismiss
        self.trashEdgeDismiss = trashEdgeDismiss
        vc.onClose = { [weak self] in self?.dismiss(animated: BearyMotion.animated(true)) }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        // 恢复成功 toast 的「查看日记」：详情盖在回收站 modal 之上，
        // 关详情后落回回收站（行已移除，位置与返回锚点均不记）。
        vc.onOpenEntry = { [weak self] entryId in self?.gotoEntry(entryId: entryId) }
        // TR-1（收尾）：恢复/彻底删除后刷新时间线、首页与我页（角标随时间线重拉更新）。
        vc.onRestored = { [weak self] _ in
            self?.timelineVC?.refreshAfterDetailChange()
            self?.feedVC?.refreshAll()
            self?.profileVC?.reloadProfile()
        }
        vc.onPurged = { [weak self] _ in
            // B5：彻底删除只影响回收站计数（被删篇早已不在时间线/个人页），
            // 不再整页重拉时间线与个人页；计数已知时时间线本地 -1
            // （回收站钮与快照同步更新），未知时回落原有整页重拉校验。
            if self?.timelineVC?.applyTrashPurged() != true {
                self?.timelineVC?.refreshAfterDetailChange()
                self?.profileVC?.reloadProfile()
            }
        }
        present(vc, animated: BearyMotion.animated(true))
    }

    /// 他人主页：全屏 modal + 关闭钮；点日记先关主页再开详情（关闭顺序与详情一致）。
    /// P1-13：目标是本人时不建 modal，改走 .me（网页“自己 @ 链直达换址到
    /// /beary/profile”同口径）；未登录时 currentUser 为 nil，自查恒为假，不影响游客路径。
    private func presentUserProfile(userId: Int) {
        if isSelfUser(userId: userId, handle: nil) { routeToOwnProfile(); return }
        // 审计 P0-21：拉黑用户的主页入口拦截（搜索用户行、作者行均走此漏斗；
        // handle 路径无 id 可比对，见报告残留）。
        if BearyBlockedStore.isBlocked(userId) {
            showToast(message: "该用户已被你拉黑")
            return
        }
        let vc = BearyProfileViewController(userIdValue: userId, viewerUserIdValue: SessionManager.shared.currentUser?.id)
        presentUserProfileVC(vc)
    }

    private func presentUserProfile(handle: String) {
        if isSelfUser(userId: nil, handle: handle) { routeToOwnProfile(); return }
        let vc = BearyProfileViewController(handleValue: handle, viewerUserIdValue: SessionManager.shared.currentUser?.id)
        presentUserProfileVC(vc)
    }

    /// P1-13 自查：id 相等即本人；handle 比较去前导 @ 后不区分大小写
    /// （服务端 handle 格式为小写，防御性容忍深链/搜索侧的大小写差异）。
    private func isSelfUser(userId: Int?, handle: String?) -> Bool {
        let me = SessionManager.shared.currentUser
        if let userId = userId, let myId = me?.id, userId == myId { return true }
        if let handle = handle, !handle.isEmpty, let myHandle = me?.handle, !myHandle.isEmpty {
            let norm = handle.hasPrefix("@") ? String(handle.dropFirst()) : handle
            return norm.lowercased() == myHandle.lowercased()
        }
        return false
    }

    /// P1-13：本人路由落点——已有 modal 在前时先关再切 .me，否则直接切 .me。
    private func routeToOwnProfile() {
        if presentedViewController != nil {
            dismiss(animated: BearyMotion.animated(true)) { [weak self] in self?.showPage(.me) }
        } else {
            showPage(.me)
        }
    }

    /// 第七轮审计 01：标签聚合页统一路由——标签页自成一个全屏 modal nav
    /// （与他人主页 modal 同款：系统导航栏隐藏、自有顶栏、EdgeDismiss 边缘
    /// 右滑 dismiss），详情盖在标签页之上、关闭后回到原标签列表：
    /// 详情由 topmost 弹出（即标签 nav 之上），全程不经过任何 dismiss，
    /// 标签 modal 与其下的主页／广场全程不动。
    /// 广场／「我的」是根容器直属子页、无 UINavigationController，
    /// 旧 openTagPage 的 navigationController?.push 是静默空操作，
    /// 故两处一律走这里，标签页从此处处能打开。
    /// 主页列表直接点卡片仍走主页原有的 dismiss-then-detail（6A 定版），
    /// 不受影响——只有经标签页点卡片才走这里的盖在上面。
    private func presentTagPage(tag: String) {
        let page = BearyTagEntriesViewController(tag: tag)
        page.onOpenEntry = { [weak self, weak page] entry in
            self?.openTagEntry(entry, from: page)
        }
        // 标签页内点作者头像：走 SceneDelegate presentUserProfileVC，
        // 嵌套个人页自成 modal、关后回标签页；不留未接线的裸 push。
        page.onOpenUser = { [weak self] userId in
            self?.presentUserProfile(userId: userId)
        }
        page.onRequireLogin = { [weak self] in
            self?.presentLoginGate()
        }
        // G1：边缘返回——根页右滑关整个标签 modal；嵌套标签页（栈内第 2 层起）
        // 不走这里（shouldAllow 拦下），由系统导航 pop 手势＋自有顶栏返回钮回上一级。
        let (nav, tagEdgeDismiss) = presentFullscreenNav(root: page, from: topmostViewController()) { edgeDismiss, nav in
            edgeDismiss.shouldAllowInteractiveDismiss = { [weak nav] in
                nav?.viewControllers.count == 1
            }
        }
        page.onBack = { [weak nav] in
            nav?.dismiss(animated: BearyMotion.animated(true))
        }
        self.tagPageEdgeDismiss = tagEdgeDismiss
    }

    /// 标签页内点卡片进详情：先把本页记为详情返回锚点的来源（嵌套标签页
    /// 以点按时最上层那页为准），再走 gotoEntryImmediately（source: .tag）。
    private func openTagEntry(_ entry: Entry, from page: BearyTagEntriesViewController?) {
        detailReturnTagPage = page
        gotoEntryImmediately(entry: entry, source: .tag)
    }

    private func presentUserProfileVC(_ vc: BearyProfileViewController) {
        vc.title = "个人主页"
        vc.onOpenEntry = { [weak self] entry in
            // 6A：modal 他人主页里点卡片：先关 modal，再走 gotoEntry（同作者则回 .user 页定位）。
            self?.dismiss(animated: BearyMotion.animated(true)) {
                self?.gotoEntryImmediately(entry: entry)
            }
        }
        vc.onOpenFreshEntry = { [weak self] entry in
            self?.dismiss(animated: BearyMotion.animated(true)) {
                self?.gotoEntryImmediately(entry: entry, skipSupplement: true)
            }
        }
        vc.onRequireLogin = { [weak self] in
            self?.presentLoginGate()
        }
        // iCity：拉黑后离页（modal 先关、再回首页；信息流侧由广播自行清行）。
        vc.onBlockedUser = { [weak self] _ in self?.leaveBlockedProfile() }
        // 收尾接线：返回/退出/编辑资料/齿轮菜单/行内互动（P3/P11，见 wireProfileVC）。
        wireProfileVC(vc, modal: true)
        // P2-2：系统导航栏在 modal 态真实可见（全仓无 setNavigationBarHidden），与个人主页自有 44pt 顶栏成双顶栏。
        // 按网页单顶栏口径隐藏系统导航栏、保留自有顶栏；自有返回钮经 onBack dismiss，关闭路径不受影响。
        // G1：边缘返回（Li 批准的原生返回口径）：进出动画由 fadeRise 淡入上移
        // 换成 EdgeDismiss 自带的 slide 右滑入；代理与手势均挂 nav 容器上（详情同款）。
        // 第七轮审计 01：从最上层 present——标签页内点作者头像时标签 modal
        // 已在前，自 present 会因已在 presenting 而失败；无 modal 时
        // topmost 即自身，行为与旧口径一致。
        self.userProfileEdgeDismiss = presentFullscreenNav(root: vc, from: topmostViewController()).edgeDismiss
    }

    /// 通知详情页（真交错支）：合并列表卡面点按推的新页，呈现口径与
    /// 个人主页 modal 同款（系统导航栏隐藏、自有顶栏、modal 全屏、
    /// EdgeDismiss 边缘右滑 dismiss；transitioningDelegate 须强持有，
    /// 见 notificationDetailEdgeDismiss 属性）。
    private func presentNotificationDetail(_ vc: BearyNotificationDetailViewController) {
        self.notificationDetailEdgeDismiss = presentFullscreenNav(root: vc, from: topmostViewController()).edgeDismiss
    }

    /// 系统通知／信件整页阅读：与 presentNotificationDetail 同口径
    /// （全屏 nav＋EdgeDismiss，正常推入）。
    private func presentLetterPage(_ vc: BearyLetterViewController) {
        self.letterEdgeDismiss = presentFullscreenNav(root: vc, from: topmostViewController()).edgeDismiss
    }

    @objc private func didTapUserProfileClose() {
        dismiss(animated: BearyMotion.animated(true))
    }

    /// R22-A1：详情单篇请求的发起身份快照——日记 ID、账号、会话代次。
    /// 切号／退出／重登都会推 BearyAPI.authEpoch 或换 authAccountId；回包时
    /// 三者任一失配即丢弃，旧账号回包绝不进新账号页面与快照。传输层只门控
    /// 401 与重试、不丢弃成功回包，比对只在调用方做（见 BearyAPI.request）。
    private struct DetailFetchRequest {
        let entryId: String
        let accountId: Int?
        let epoch: Int
        let bucket: String
    }

    private func captureDetailFetchRequest(entryId: String) -> DetailFetchRequest {
        DetailFetchRequest(
            entryId: entryId,
            accountId: BearyAPI.shared.authAccountId,
            epoch: BearyAPI.shared.authEpoch,
            bucket: BearyDetailCache.bucket()
        )
    }

    /// 发起会话仍是当前会话：代次与账号均未变，且与 SessionManager 当前
    /// 用户一致（含游客 nil == nil；快照恢复的账号同样经 authAccountId 对齐）。
    private func isStillSameDetailSession(_ request: DetailFetchRequest) -> Bool {
        request.epoch == BearyAPI.shared.authEpoch
            && request.accountId == BearyAPI.shared.authAccountId
            && request.accountId == SessionManager.shared.currentUser?.id
    }

    /// 作者判定：authorId 在时以它为准；isMine 只在同一已验证会话且缺
    /// 作者 ID 时兜底——旧会话的 isMine=true 绝不能给新账号放行私密篇。
    /// 调用方须先验过 isStillSameDetailSession，viewerId 传发起时账号。
    private func isAuthorOfEntry(_ entry: Entry, viewerId: Int?) -> Bool {
        if let authorId = entry.authorId {
            return viewerId != nil && authorId == viewerId
        }
        return entry.isMine == true
    }

    // MARK: - 6A gotoEntry（卡片点开的唯一落点）
    /// 2026-10-29 第 17 项：卡片点按即时呈现——用卡片已有数据（作者、正文、
    /// 图片、计数）先渲染详情页，后台静默拉取最新数据补齐（回应、计数对齐），
    /// 数据到了只更新变化处（detail.update(with:)）、不重播已有元素动效、
    /// 不闪 skeleton；2026-11-05 Li 定推翻 2026-10-29 失败口径：弱网/失败时
    /// 保留卡片旧内容＋轻提示（showFetchFailed）。
    /// 后台可见性门（与 routeFetchedEntry 同口径）：回包为私密非作者时切详情
    /// 私密占位（不带标题/封面/时间/作者名）；公开但定不出作者时保持卡片页
    /// （不比旧“不存在”toast 更差，且不丢用户刚点开的内容）。
    /// id-only 入口（消息/深链/引用卡）无卡片数据，走缓存优先的
    /// gotoEntry(entryId:)（有快照先开页、无快照才 fetch-first）；搜索结果行
    /// 手头已有整条 Entry，直接走本函数；旧 fetch-first 的 gotoEntry(entry:)
    /// 已随本项退役。
    private func gotoEntryImmediately(entry: Entry, skipSupplement: Bool = false, source: DetailReturnSource? = nil) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        // R22-A1：发起时固定账号、会话代次与日记 ID，回包逐一复核。
        let request = captureDetailFetchRequest(entryId: entryId)
        if skipSupplement {
            // 提速：调用方刚为可见性校验拉过同一单篇，详情直接用这份新鲜数据渲染，
            // 不再后台补拉一次（计数 / 回应无需再等一次往返对齐）。
            guard presentDetail(entry: entry, source: source) != nil else { return }
            return
        }
        guard let detail = presentDetail(entry: entry, source: source) else { return }
        // B3：发补拉时记下各互动字段当前值；回包合并时只合并期间没有变化的字段。
        let supplementBaseline = detail.captureSupplementBaseline()
        BearyAPI.shared.fetchEntry(id: entryId) { [weak self, weak detail] result in
            DispatchQueue.main.async {
                guard let self = self, let detail = detail else { return }
                // R22-A1：慢网切号后旧账号回包直接丢弃——失败态也不 toast，
                // 不更新、不写快照，卡片旧内容原样保留。
                guard self.isStillSameDetailSession(request) else { return }
                switch result {
                case .failure(let error):
                    // B1：明确无权限/找不到即撤下全文；弱网等失败保留卡片旧内容＋轻提示。
                    if BearyDetailViewController.isExplicitlyGone(error) {
                        detail.showBecameInvisible()
                    } else {
                        detail.showFetchFailed()
                    }
                    return
                case .success(let fetched):
                    guard fetched.id == request.entryId else { return }
                    // B1：与手动重试同一裁决（见 BearyDetailViewController.decideFetchedDetail）。
                    BearyDetailViewController.decideFetchedDetail(fetched) { [weak self, weak detail] decision in
                        guard let self = self, let detail = detail else { return }
                        // R22-A1：互关校验回包同样复核会话与日记 ID，旧会话的
                        // 互关结论不得把旧篇放进新账号页面。
                        guard fetched.id == request.entryId, self.isStillSameDetailSession(request) else { return }
                        switch decision {
                        case .show(let updatedEntry, let isMutualFriend):
                            detail.noteMutualFriend(isMutualFriend, forEntryId: updatedEntry.id)
                            detail.update(with: updatedEntry, baseline: supplementBaseline)
                        case .showPlaceholder(let placeholderEntry):
                            detail.update(with: placeholderEntry, baseline: supplementBaseline)
                        case .keepContent:
                            // 公开但定不出作者：保持卡片页（不更新、不 toast）。
                            break
                        }
                    }
                }
            }
        }
    }

    /// 只有 id 时（消息/深链/引用卡等无整条 Entry 的入口）：先读磁盘快照，
    /// 有快照即走 gotoEntryImmediately 同款链路先开页、后台补齐；无快照才
    /// 走 fetch-first（先拉单篇，再走同一可见性门；拉不到时 toast，不跳页）。
    /// 快照读盘回调已在主线程（见 BearyDetailCache.load），命中时不弹「正在打开…」。
    private func gotoEntry(entryId: String, source: DetailReturnSource? = nil) {
        guard !entryId.isEmpty else { return }
        // R22-A1：发起时固定账号、会话代次、日记 ID 与快照桶，回包逐一复核。
        let request = captureDetailFetchRequest(entryId: entryId)
        // 缓存优先：磁盘快照先开页、后台补齐；无快照才 fetch-first。
        BearyDetailCache.load(bucket: request.bucket, entryId: entryId) { [weak self] snap in
            guard let self = self else { return }
            // R22-A1：读盘回包展示前同样复核会话——慢网切号后旧桶快照不得进新账号页面。
            guard self.isStillSameDetailSession(request) else { return }
            if let cached = snap?.entry, cached.id == entryId {
                self.gotoEntryImmediately(entry: cached, source: source)
                return
            }
            self.fetchFirstEntry(entryId: entryId, request: request, source: source)
        }
    }

    /// fetch-first 兜底（无快照时）：先拉单篇，再走同一可见性门；
    /// 拉不到（已删/无权）时 toast，不跳页；网络失败时再试一次快照。
    private func fetchFirstEntry(entryId: String, request: DetailFetchRequest, source: DetailReturnSource? = nil) {
        showToast(message: NSLocalizedString("common.opening", comment: ""))
        BearyAPI.shared.fetchEntry(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // R22-A1：切号后旧请求整单丢弃——不路由、不读快照、不 toast。
                guard self.isStillSameDetailSession(request) else { return }
                switch result {
                case .success(let fetched):
                    self.routeFetchedEntry(fetched, request: request, source: source)
                case .failure(let apiError):
                    if case .network = apiError {
                        // 网络失败：先试磁盘快照（看过的旧正文先显），无快照才 toast。
                        // 桶用发起时钉住的桶，不按回包时当前账号取桶。
                        BearyDetailCache.load(bucket: request.bucket, entryId: entryId) { [weak self] snap in
                            guard let self = self else { return }
                            // R22-A1：磁盘回包展示前同样复核会话——慢网切号后
                            // 旧桶快照不得进新账号页面。
                            guard isStillSameDetailSession(request) else { return }
                            if let cached = snap?.entry {
                                self.routeFetchedEntry(cached, request: request, source: source)
                            } else {
                                self.showToast(message: NSLocalizedString("common.network_unstable", comment: ""))
                            }
                        }
                    } else {
                        self.showToast(message: "这篇日记不存在或已被删除")
                    }
                }
            }
        }
    }

    /// fetch 后的统一路由（可见性门）：作者判定优先 authorId，缺失时回退 isMine。
    /// 2026-10-28 详情页批：全部入口进详情（替代现行定位＋高亮）；私密非作者进
    /// 详情私密占位（原 presentPrivatePlaceholder 子页随之停用）。
    /// R22-A1：request 为发起时钉住的身份——日记 ID 与会话任一失配即静默丢弃
    /// （不 toast：用户可能已切号，旧请求的“不存在”提示不属于新账号）；
    /// authorId 在时以它为准，isMine 只在同一已验证会话且缺作者 ID 时兜底。
    private func routeFetchedEntry(_ fetched: Entry, request: DetailFetchRequest, source: DetailReturnSource? = nil) {
        guard let entryId = fetched.id, !entryId.isEmpty else {
            showToast(message: "这篇日记不存在或已被删除")
            return
        }
        guard fetched.id == request.entryId, isStillSameDetailSession(request) else { return }
        let viewerIsAuthor = isAuthorOfEntry(fetched, viewerId: request.accountId)
        if viewerIsAuthor {
            presentDetail(entry: fetched, source: source)
            return
        }
        // 审计 P0-1：通知/深链/引用卡直达拉黑作者——只出占位，不出全文。
        if BearyBlockedStore.isBlockedAuthor(fetched) {
            var placeholderEntry = fetched
            placeholderEntry.placeholder = true
            presentDetail(entry: placeholderEntry, source: source)
            return
        }
        // 审计 2026-11-02 第十节：详情门按三档判定——作者本人全见、有效公开全见、
        // 仅好友只在服务端 state 确认互关时全见、私密占位；state 拉取失败占位
        // （fail-closed）；服务端视角改写口径须抓包核对（见 PR 未做项）。
        if BearyEphemeral.isEffectivelyPublic(fetched), fetched.authorId != nil {
            presentDetail(entry: fetched, source: source)
            return
        }
        // 服务端已占位化的 payload 直接进占位（不再为仅好友占位体多拉一次 state）。
        if fetched.placeholder == true {
            presentDetail(entry: fetched, source: source)
            return
        }
        if fetched.isFriendsOnly, let authorId = fetched.authorId, SessionManager.shared.isLoggedIn {
            showToast(message: NSLocalizedString("common.opening", comment: ""))
            BearyAPI.shared.fetchFollowState(userId: authorId) { [weak self] stateResult in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    // R22-A1：互关校验回包同样复核会话与日记 ID，旧会话的
                    // 互关结论不得把旧篇放进新账号页面。
                    guard fetched.id == request.entryId, self.isStillSameDetailSession(request) else { return }
                    switch stateResult {
                    case .success(let state)
                        where (state.mutual ?? false) || ((state.following ?? false) && (state.followedBy ?? false)):
                        self.presentDetail(entry: fetched, source: source)
                    default:
                        var placeholderEntry = fetched
                        placeholderEntry.placeholder = true
                        self.presentDetail(entry: placeholderEntry, source: source)
                    }
                }
            }
            return
        }
        if fetched.isPublic == true {
            // 公开但定不出作者：无法署名作者行，按不存在处理（不递归）。
            // （含 stored 公开但已过期且定不出作者的篇：有效态为私密，同样不存在处理。）
            showToast(message: "这篇日记不存在或已被删除")
            return
        }
        // 非占位 payload 的私密非作者篇：同样进详情占位（详情只认 placeholder 显占位；
        // 正常私密 payload 在此分支外已由服务端占位化，此处为防御性兜底）。
        var placeholderEntry = fetched
        placeholderEntry.placeholder = true
        presentDetail(entry: placeholderEntry, source: source)
    }

    /// 日记详情页（2026-10-28 v5 mock 定版）：全屏 EdgeDismiss 模态；回调接线：
    /// 关闭后只恢复来源列表在打开时记下的视口位置（其余列表不动、已可见的行不动）；
    /// 编辑／删除先关详情再走既有流程；作者／引用点按先关详情再路由（防 modal 叠 modal）；
    /// 可见性与互动变化同步各列表。

    @discardableResult
    private func presentDetail(entry: Entry, source: DetailReturnSource? = nil) -> BearyDetailViewController? {
        // 开发者模式假日记（仅内存）：点进详情被拦截——假篇没有真实后端记录，详情页的点赞等互动会发带假 id 的请求。
        if entry.id?.hasPrefix("dev-") == true {
            BearyToast.show(in: view.window ?? view, message: "预览数据，无法打开详情")
            return nil
        }
        if topmostViewController() is BearyDetailViewController { return nil }
        // 详情打开时记下来源列表＋该篇的视口内位置，供关闭时恢复；来源不明或该篇
        // 不在来源列表里时不记（关闭时什么都不做）。每次打开都重记，旧上下文作废。
        if let source = source, let entryId = entry.id, let offset = detailReturnAnchor(for: source, entryId: entryId) {
            // 搜索多记一份关键词：关闭时换过词就不恢复旧位置（行可能已是另一批）。
            let searchQuery = source == .search ? searchVC?.renderedQueryForReturn : nil
            pendingDetailReturn = DetailReturnContext(source: source, entryId: entryId, viewportOffset: offset, searchQuery: searchQuery)
        } else {
            pendingDetailReturn = nil
        }
        // 审计 P0-1：拉黑作者的卡片数据不得出全文——进详情前先转占位。
        var entry = entry
        if BearyBlockedStore.isBlockedAuthor(entry) {
            entry.placeholder = true
        }
        let detail = BearyDetailViewController(entry: entry)
        detail.modalPresentationStyle = .fullScreen
        // 全站返回手势补齐：详情此前只有 fadeRise、没有左边缘右滑；改走
        // EdgeDismiss（视差右滑入 + 跟手 dismiss；详情关闭无副作用，onDismissed
        // 由 viewDidDisappear 的 isBeingDismissed 分支照常触发）。
        let detailEdgeDismiss = BearyEdgeDismissController()
        detailEdgeDismiss.attach(to: detail)
        // 全页视差过渡（2026-11-30 Li 定，Threads 同款；22:27 再定所有页
        // 都这样改）：进页前页从右滑入、后页跟着往左挪约 11% 屏宽并暗约
        // 4.5%；右滑返回跟手、过半完成。视差现为全部全屏 modal 的默认
        // 过渡，不再按页开开关。
        detail.transitioningDelegate = detailEdgeDismiss
        self.detailEdgeDismiss = detailEdgeDismiss
        // 审计 7-6：来源列表在第一次被露出前预恢复锚点——边缘拖动开拖插底层
        // 画面时、正式退场动画起播前各恢复一次（不消费上下文）；正式的消费型
        // 恢复仍由 viewDidDisappear 的 onDismissed 走，上下文一次只消费一次。
        if let entryId = entry.id, !entryId.isEmpty {
            detailEdgeDismiss.onSourceViewWillReveal = { [weak self] in
                self?.prepareDetailReturnPosition(entryId: entryId)
            }
        }
        // 详情闪退诊断：present 前留一条（与详情 viewDidLoad/rendered 两条对照，
        // 可定位崩在 present 前、进页中、还是渲染后）。
        DiagFile.mark("detail.present id=\(entry.id ?? "?")")
        detail.onDismissed = { [weak self] entryId in
            self?.restoreDetailReturnPosition(entryId: entryId)
        }
        detail.onEdit = { [weak self, weak detail] entry in
            detail?.dismiss(animated: BearyMotion.animated(true)) {
                self?.presentComposerForEdit(entry: entry)
            }
        }
        detail.onRestoreSnapshotToEditor = { [weak self, weak detail] entry, snapshot in
            detail?.dismiss(animated: BearyMotion.animated(true)) {
                self?.presentComposerForEdit(entry: entry, restoredSnapshot: snapshot)
            }
        }
        detail.onDelete = { [weak self, weak detail] entry in
            detail?.dismiss(animated: BearyMotion.animated(true)) {
                self?.confirmAndDeleteEntry(entry)
            }
        }
        detail.onAuthorTapped = { [weak self, weak detail] userId in
            detail?.dismiss(animated: BearyMotion.animated(true)) {
                self?.presentUserProfile(userId: userId)
            }
        }
        detail.onQuoteTapped = { [weak self, weak detail] quoteId in
            detail?.dismiss(animated: BearyMotion.animated(true)) {
                self?.gotoEntry(entryId: quoteId)
            }
        }
        detail.onOpenTag = { [weak self] tag in
            self?.presentTagPage(tag: tag)
        }
        // C4：可见性变化按 id 定向同步各列表（广场/时间线/个人页 + 子页），
        // 不再整页重拉；落盘由本路直接 upsert（旧靠时间线重拉写透）。
        detail.onVisibilityChanged = { [weak self] updated in
            self?.feedVC?.applyEditedEntry(updated)
            self?.timelineVC?.applyEditedEntry(updated)
            self?.profileVC?.applyEditedEntry(updated)
            self?.searchVC?.applyEditedEntry(updated)
            if let uid = SessionManager.shared.currentUser?.id {
                BearyEntrySync.shared.upsertEdited(entry: updated, accountId: uid)
            }
        }
        detail.onInteractionChanged = { [weak self] entryId, likeCount, liked, bookmarked, emotes in
            self?.feedVC?.applyInteraction(entryId: entryId, likeCount: likeCount, likedByMe: liked, bookmarkedByMe: bookmarked, emotes: emotes)
            // 113：详情回调除推 feed 外，同步时间线与个人页自身卡片
            // （失败回滚口径不动——详情侧仍按确认态回滚，本处只写确认值）。
            self?.timelineVC?.applyInteraction(entryId: entryId, likeCount: likeCount, likedByMe: liked, bookmarkedByMe: bookmarked, emotes: emotes)
            self?.profileVC?.applyInteraction(entryId: entryId, likeCount: likeCount, likedByMe: liked, bookmarkedByMe: bookmarked, emotes: emotes)
            self?.searchVC?.applyInteraction(entryId: entryId, likeCount: likeCount, likedByMe: liked, bookmarkedByMe: bookmarked, emotes: emotes)
        }
        detail.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        topmostViewController().present(detail, animated: BearyMotion.animated(true))
        return detail
    }

    /// 详情打开时问来源列表要该篇的视口内位置（行顶相对可见区顶）；该篇不在
    /// 来源列表里时返回 nil（关闭时不恢复）。
    private func detailReturnAnchor(for source: DetailReturnSource, entryId: String) -> CGFloat? {
        switch source {
        case .feed: return feedVC?.detailReturnAnchor(for: entryId)
        case .timeline: return timelineVC?.detailReturnAnchor(for: entryId)
        case .profile: return profileVC?.detailReturnAnchor(for: entryId)
        case .tag: return detailReturnTagPage?.detailReturnAnchor(for: entryId)
        case .search: return searchVC?.detailReturnAnchor(for: entryId)
        case .photos: return profileVC?.photosDetailReturnAnchor(for: entryId)
        }
    }

    /// 详情只读返回的预恢复（不消费上下文）：只把来源列表放回打开时的视口
    /// 位置；上下文留给 viewDidDisappear 的消费型恢复一次消费。拖动取消后
    /// 来源列表已在正确位置，后续正式关闭时消费型恢复因 ±1pt 守卫不再动。
    private func prepareDetailReturnPosition(entryId: String) {
        guard let context = pendingDetailReturn, context.entryId == entryId else { return }
        applyDetailReturnPosition(context)
    }


    /// 详情只读返回：只把来源列表里该篇放回打开时的视口位置；上下文已消费
    /// （一次有效）、id 对不上、或该篇已不在列表里时什么都不做——其余列表
    /// 全程不动，已在原位的行也不动。
    private func restoreDetailReturnPosition(entryId: String) {
        guard let context = pendingDetailReturn else { return }
        pendingDetailReturn = nil
        guard context.entryId == entryId else { return }
        applyDetailReturnPosition(context)
    }

    /// 三路恢复口径（feed／timeline／profile）不变，只按上下文定向恢复来源列表。
    private func applyDetailReturnPosition(_ context: DetailReturnContext) {
        switch context.source {
        case .feed: feedVC?.restoreDetailReturnAnchor(entryId: context.entryId, viewportOffset: context.viewportOffset)
        case .timeline: timelineVC?.restoreDetailReturnAnchor(entryId: context.entryId, viewportOffset: context.viewportOffset)
        case .profile: profileVC?.restoreDetailReturnAnchor(entryId: context.entryId, viewportOffset: context.viewportOffset)
        case .tag: detailReturnTagPage?.restoreDetailReturnAnchor(entryId: context.entryId, viewportOffset: context.viewportOffset)
        case .search: searchVC?.restoreDetailReturnAnchor(entryId: context.entryId, viewportOffset: context.viewportOffset, query: context.searchQuery)
        case .photos: profileVC?.restorePhotosDetailReturnAnchor(entryId: context.entryId, viewportOffset: context.viewportOffset)
        }
    }

    /// iCity：拉黑后离页——modal 主页先 dismiss 再回首页，.user 页直接回首页；
    /// 信息流侧由 bearyDidBlockUser 广播自行清行，容器不重拉。
    /// 嵌套 modal（标签页 → 个人页）：chrome 直呈的是标签 nav，旧条件
    /// （直呈 nav 的首个 VC 是个人页）走不到，只切页不关 modal，两层
    /// modal 留在屏上。改为看最上层：最上层是个人页 nav 即从 chrome 起
    /// 整条 dismiss（UIKit 会连同其上呈出的层一起关），再回首页；直呈
    /// modal 时最上层即本层 nav，行为与旧口径一致；.user 页无 modal，
    /// 最上层是 chrome 自身，走 else 直接回首页。
    private func leaveBlockedProfile() {
        if let nav = topmostViewController() as? UINavigationController,
           nav.viewControllers.first is BearyProfileViewController {
            dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                self?.showPage(.home)
            }
        } else {
            showPage(.home)
        }
    }

    /// 录屏批 (a)：编辑器已在栈上时不再叠 present——编辑器 view 是 clear 底 +
    /// 玻璃背板，两层全屏编辑器叠加会把下半区（附加选项/字数/引用/说明）透印成
    /// 两套错位重叠；编辑器内各区经 grep 只挂载一次，叠 present 是唯一能把整页
    /// 下半区渲染两遍的路径（连点 FAB/空态 CTA 与 FAB 同一触摸已互斥，但两次
    /// 独立触摸在首个 present 动画未完成时仍能叠上）。正常流程里编辑器之上
    /// 不会再开编辑器，守卫不影响登录后补开等路径（那时栈上无编辑器）。
    private func isComposerPresented() -> Bool {
        var top: UIViewController = self
        while let next = top.presentedViewController {
            if next is BearyComposerViewController { return true }
            top = next
        }
        return false
    }

    /// 远程开关（2026-11-19）：publish 关掉时写新入口不进编辑器，点按只 toast、
    /// 不跳转；编辑旧日记（presentComposerForEdit）与草稿箱不受影响。silent
    /// 只给首启自动开编辑器那一处用（无用户点按，关掉时静默跳过、不弹 toast）。
    private func presentComposer(openingDraft: BearyDraft? = nil, silentDisabled: Bool = false) {
        if isComposerPresented() { return }
        if BearyForceUpdateCenter.shared.isFeatureDisabled(.publish) {
            if !silentDisabled { showToast(message: NSLocalizedString("common.feature_maintenance", comment: "")) }
            return
        }
        // 闪退诊断打点（容器侧，只记日志不改行为）：本文件此前无日志，循仓内
        // BearyLog.debug(tag:message:) 惯例（BearyEmotePlayer 等同款），每调用一次记一行。
        BearyLog.debug(tag: "Diag", message: "presentComposer-enter")
        // 临时诊断（81 包，定根因后删除）：文件级埋点，与 NSLog 点一一对应（用户无 Mac 看不到控制台，改走文件）。
        DiagFile.mark("presentComposer-enter")
        // 未登录不再走网页登录，弹原生登录页；原生编辑器只接已登录态。
        // P1-1：启动期首个 /me 未回包且本地有有效会话 cookie 时，currentUser
        // 仍为 nil 不能断定是游客——等一次 refreshMe 回包再判，避免把已登录
        // 用户误弹登录页；无 cookie 时按游客直走登录页，不多等。
        if !SessionManager.shared.isLoggedIn {
            // 已在等回包时再点 FAB：直接返回，不叠等、更不绕过等待误弹登录页。
            if composerMeWaitPending { return }
            if !startupMeResolved && SessionManager.shared.hasCachedSession {
                composerMeWaitPending = true
                SessionManager.shared.refreshMe { [weak self] _ in
                    DispatchQueue.main.async { [weak self] in self?.resumePendingComposerAfterMe() }
                }
                return
            }
            // 未登录直走登录门：先记待续写意图，登录成功后由 presentLogin
            // 的 onLoggedIn 消费、自动开编辑器；取消／游客模式清除意图。
            // 旧行为：登录成功只 dismiss + refreshMe，不自动开编辑器，
            // 用户须回首页再点一次 FAB。
            pendingComposerAfterLogin = true
            presentLoginGate()
            return
        }
        // 临时诊断（86 包，定根因后删除）：登录守卫已过。
        DiagFile.mark("presentComposer-authed")
        let c = BearyComposerViewController()
        let publishToken = UUID()
        latestPublishToken = publishToken
        c.publishToken = publishToken
        c.onPublished = { [weak self] entryId, token in
            guard let self = self else { return }
            // 列表刷新与落盘：新旧发布都做（新篇已落盘，列表须更新；pill
            // 已显示「已发布」，此处不再另弹提示）。
            self.timelineVC?.invalidateStatsLine()
            // 发布成功不硬重载：reloadTimeline 先清表再走网络，落时间线必闪骨架屏；
            // refreshAfterPublish 先画本地缓存、单篇插顶新篇，远端只在后台静默对齐。
            self.timelineVC?.refreshAfterPublish(entryId: entryId)
            self.feedVC?.refreshAll()
            // 发布成功落盘：单篇拉取后 upsert 到该北京日文件（失败静默，
            // 下次同步/切日刷新纠正）；内存日缓存由切日静默刷新接管，不在此处碰。
            // 本地通知：落盘完成后重算（当天已写则取消今晚提醒）；回前台刷新是兜底。
            if let uid = SessionManager.shared.currentUser?.id {
                BearyEntrySync.shared.upsertPublished(entryId: entryId, accountId: uid) {
                    BearyLocalNotifications.shared.refreshAll(force: true)
                }
                // 本地通知：服务端已确认落库，发布成功即撤当晚提醒，不等本地补拉；
                // 补拉落盘成功时再撤一次、落盘完成即重算校正全量排程，闭合补拉竞态。
                // 日 key 取本地日，与每晚提醒标识同口径。
                if let dayKey = BearyBeijingDay.dayKey(ofMs: Int(Date().timeIntervalSince1970 * 1000), tzName: TimeZone.current.identifier) {
                    BearyLocalNotifications.shared.cancelDailyReminder(forDayKey: dayKey, accountId: uid)
                }
            }
            // 只有最新一次发布、且顶层无其他 modal 时，才退场并切时间线；
            // 否则用户已在用后来打开的页面（下一篇编辑器、详情页等），
            // 不 dismiss、不切页，也不在别人页上弹首篇通知权限提示。
            guard token == self.latestPublishToken, self.presentedViewController == nil else { return }
            self.dismiss(animated: BearyMotion.animated(true)) {
                // 发帖落点是原生时间线。
                self.showPage(.timeline)
                // 门槛 4：写完第一篇日记后再问通知权限（先弹自建说明卡，点了「好」才调系统框）。
                BearyLocalNotifications.shared.promptAfterFirstEntryIfNeeded(from: self)
            }
        }
        c.onCancelled = { [weak c] in c?.dismiss(animated: BearyMotion.animated(true)) }
        c.onRequireLogin = { [weak self] in
            self?.presentLoginGate()
        }
        // 第 25 轮 18 项：发布失败“打开草稿重试”入口——编辑器已退场时由容器打开草稿箱。
        c.onOpenDraft = { [weak self] in
            self?.presentDraftBoxFromChrome()
        }
        configureComposerPresentation(c, forEdit: false)
        // 临时诊断（86 包，定根因后删除）：present 调用之前。
        DiagFile.mark("presentComposer-willPresent")
        present(c, animated: BearyMotion.animated(true)) { [weak c] in
            // 第 25 轮 18 项：容器侧草稿箱选篇后载入该篇。
            if let draft = openingDraft {
                c?.openDraftFromBox(draft)
            }
        }
        // 临时诊断（81 包，定根因后删除）：present 调用已返回（动画是异步的，返回只证明调用本身没堵住）。
        DiagFile.mark("present-returned")
    }

    /// 第 25 轮 18 项：发布失败“打开草稿重试”入口——编辑器已退场，草稿箱由容器
    /// 直接呈现；选篇后开新编辑器并载入该篇（与编辑器内草稿箱 onOpen 同路径），
    /// 新建则走普通写入口。未登录时先走登录门，登录成功后由 onLoggedIn 续开。
    /// 已有编辑器在栈时 presentComposer 按旧口径直接返回，草稿仍留在箱里，
    /// 用户可从编辑器内草稿 pill 再开。
    private func presentDraftBoxFromChrome() {
        guard SessionManager.shared.isLoggedIn else {
            pendingDraftBoxAfterLogin = true
            presentLoginGate()
            return
        }
        let box = BearyDraftBoxViewController(
            onNew: { [weak self] in self?.presentComposer() },
            onOpen: { [weak self] draft in self?.presentComposer(openingDraft: draft) }
        )
        BearySystemSheet.present(box, from: topmostViewController())
    }

    /// P1-1：FAB 等 /me 回包后的再判（复用我页延迟三重复核口径的语义，不用
    /// 固定 1.2s 定时——回包本身即权威判定，定时反而可能早于/晚于回包）：
    /// ① 已登录 → 开编辑器；② authUnknown（网络失败未证实游客）→ 不弹登录页，
    /// 只留 onNetworkUnstable 的 toast；③ 仍未登录且无编辑器在栈、无 modal 在前
    /// → 弹登录页；已有 modal 在前则放弃本次，不叠弹。
    private func resumePendingComposerAfterMe() {
        guard composerMeWaitPending else { return }
        composerMeWaitPending = false
        startupMeResolved = true
        if SessionManager.shared.isLoggedIn {
            presentComposer()
        } else if SessionManager.shared.authUnknown {
            // G26：网络失败不按游客处理，onNetworkUnstable 已 toast，此处不再弹登录页。
            // 会话确认失败（authUnknown）时只 toast、不弹登录页的现有行为不动，
            // 也不记待续写意图——未证实游客，不得把用户推向登录门。
        } else if !isComposerPresented() && presentedViewController == nil {
            // /me 已确认未登录才弹登录门：同 presentComposer 直走分支，
            // 先记待续写意图，登录成功后自动开编辑器。
            pendingComposerAfterLogin = true
            presentLoginGate()
        }
    }

    /// 冷启动竞态修：门控页等 /me 回包后的再判（FAB 的 resumePendingComposerAfterMe
    /// 同口径）：① 已登录 → 进等待时点的目标页；② authUnknown（网络失败未证实游客）→ 不弹
    /// 登录页，只留 onNetworkUnstable 的 toast；③ 仍未登录 → 走原我页登录门
    /// （toast + 1200ms 后弹登录）；等的过程中用户已切走别的页 → 静默放弃，
    /// 不擅自跳回我页；已有 modal 在前时同样放弃（不隔着 modal 发 toast）。
    private func resumePendingProfileAfterMe() {
        guard profileMeWaitPending else { return }
        profileMeWaitPending = false
        startupMeResolved = true
        let triggerPage = profileMeWaitTriggerPage
        profileMeWaitTriggerPage = nil
        let targetPage = gateWaitTargetPage
        gateWaitTargetPage = nil
        guard currentPage == triggerPage else {
            // 等待期间已切过别的页：放弃跳回目标页，只把 pill 恢复到实际页。
            updateTabSelection()
            return
        }
        if SessionManager.shared.isLoggedIn {
            showPage(targetPage ?? .me)
        } else if SessionManager.shared.authUnknown {
            // G26：网络失败不按游客处理，onNetworkUnstable 已 toast，此处不再弹登录页。
            // 放弃分支：只恢复 pill，不跳页。
            updateTabSelection()
        } else if presentedViewController == nil {
            showTabLoginGate()
            // 等待结果是“未登录、走登录门”：同样只恢复 pill 到实际页；
            // 登录成功后不跳回我页（与 showPage 内登录门同口径）。
            updateTabSelection()
        } else {
            // 已有 modal 在前、登录门被跳过：放弃分支，只恢复 pill，不跳页。
            updateTabSelection()
        }
    }

    /// 92 包：新建与编辑共用整页——iPhone 与 iPad 一律 .fullScreen + 系统默认上滑过渡，
    /// 不再按宽分流、不再用底 sheet 与居中卡片两套自定义转场（底 sheet 转场在 iPhone 上
    /// 有主线程卡死问题，90 包修法未生效，整页直接绕开该路径）。iPad 列居中由编辑器
    /// 自身 updateColumnConstraints 定（宽 ≥821 时 640 居中），不在此定宽。forEdit 仅保留
    /// 参数位（两模式同路径）。底 sheet/居中卡片类本身保留，邀请弹窗仍在用，不要删。
    private func configureComposerPresentation(_ composer: BearyComposerViewController, forEdit: Bool) {
        composer.modalPresentationStyle = .fullScreen
        // 全站返回手势补齐（完成模式，见 BearyEdgeDismiss）：编辑器取消不能由
        // 手势直接 dismiss——新建态要先存草稿、编辑态要先清临时文件，且发布在途
        // 只 toast、引用面板开着只退面板；故边缘滑过阈值后走 didTapCancel 原流程，
        // 由它存草稿/清文件后再经 onCancelled 关页。审计 M2：开拖先过
        // canBeginEdgeCancel 预检，允许时视图按手指 1:1 跟手；松手时取消被拒
        // （拖动中途状态变了，或草稿保存失败），视图滑回原位。
        let composerEdgeDismiss = BearyEdgeDismissController()
        composerEdgeDismiss.attach(to: composer)
        composerEdgeDismiss.shouldAllowCompletionSwipe = { [weak composer] in
            composer?.canBeginEdgeCancel() ?? false
        }
        // R14 P2-13：边缘返回改走 didTapCancelFromEdgeSwipe——松手过阈值后
        // 先立“保存中…”状态行＋转圈再进原取消流程；拖动开始时底层画面已由
        // BearyEdgeDismiss 提前准备（见 prepareUnderlyingView）。
        composerEdgeDismiss.onEdgeSwipeCompleted = { [weak composer] in
            composer?.didTapCancelFromEdgeSwipe() ?? false
        }
        composer.transitioningDelegate = composerEdgeDismiss
        self.composerEdgeDismiss = composerEdgeDismiss
    }

    /// 沿 presentedViewController 链走到最上层：编辑器从详情 nav 上 present，而不是从根 VC 起，
    /// 否则详情会被盖在编辑器下面、关闭顺序错乱。
    /// U22：链上遇 UIAlertController 即停在它的 presenting 方（不以 alert 为 presenting 方弹新页；
    /// presentLogin 另在弹前先 dismiss 顶层 alert）。
    private func topmostViewController() -> UIViewController {
        var top: UIViewController = self
        while let next = top.presentedViewController {
            if next is UIAlertController { break }
            top = next
        }
        return top
    }

    /// Y6：沿 presented 链找正在编辑的编辑器——alert 盖在编辑器上时顶层不是
    /// 编辑器，也要找到；找不到返回 nil（没有正在编辑的编辑器）。SceneDelegate
    /// 切语言换根前经此找编辑器冲刷草稿。
    func presentedComposer() -> BearyComposerViewController? {
        var current: UIViewController? = view.window?.rootViewController
        while let vc = current {
            if let composer = vc as? BearyComposerViewController { return composer }
            current = vc.presentedViewController
        }
        return nil
    }

    /// 编辑模式入口：详情“编辑”钮 → 编辑器（从详情 nav 上 present）。
    /// 未登录先弹登录页；保存成功 → 关编辑器 → 详情重拉单篇 + 列表定向刷新该行
    /// + 时间线/我页刷新；取消（含编辑期到点）→ 只关编辑器，不刷新任何列表
    ///（112 返回未改不刷新：取消没有保存，服务端未动；旧 C4 网页 closeEditor +
    /// loadFeed 同口径的无条件重拉已删）；发布时登录失效 →
    /// 登录页盖在编辑器上层，编辑器不关（D7）。
    /// restoredSnapshot：快照预览「恢复到编辑器」时带入，快照文字预填进编辑器、
    /// 手动保存才落盘（保存时服务端先把恢复前版本存为快照）；平时为 nil。
    private func presentComposerForEdit(entry: Entry, restoredSnapshot: BearyEntrySnapshot? = nil) {
        if isComposerPresented() { return }
        guard SessionManager.shared.isLoggedIn else {
            presentLoginGate()
            return
        }
        // 编辑时限（2026-11-18 Li 定版，取代 2026-11-17「永久可改」口径）：非 Plus 发布后
        // 1 小时内可改，超过 1 小时只能 Plus 改；1 小时内改多少次都行。草稿走新建流程不进
        // 本函数，不受限。发布时间锚点 = entry.createdAt（毫秒；服务端行创建时间即发布时刻，
        // 可见性切换不改它）；createdAt 缺失时按可改放行（旧数据兜底）。Plus 判定走
        // 统一门 BearyPlusGate（现在全开；冷启动／登录时 refreshMe 已同步）。
        // 本函数是全部编辑入口的唯一汇合点（详情 ⋯ 菜单、时间线／个人页卡片菜单、快照恢复），
        // 在此拦一次即全覆盖；被拦时只弹 Plus 提示，不进编辑页。
        if let createdAt = entry.createdAt,
           Date().timeIntervalSince1970 * 1000 - Double(createdAt) > 3600 * 1000,
           !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            BearyToast.show(in: topmostViewController().view, message: "发布超过 1 小时，仅 Plus 会员可继续编辑")
            return
        }
        let c = BearyComposerViewController(entry: entry)
        if let snapshot = restoredSnapshot {
            c.restoredSnapshotText = (title: snapshot.title, content: snapshot.content ?? "")
        }
        c.onUpdated = { [weak self, weak c] updated in
            guard let self = self else { return }
            c?.dismiss(animated: BearyMotion.animated(true)) {
                // C4：编辑保存按 id 定向同步各列表（广场/时间线/个人页 + 子页），
                // 不再整页重拉；落盘仍走下面的 upsertEdited。
                self.feedVC?.applyEditedEntry(updated)
                self.timelineVC?.applyEditedEntry(updated)
                self.profileVC?.applyEditedEntry(updated)
                // 编辑成功落盘：完整 Entry 直接 upsert 到该北京日文件。
                if let uid = SessionManager.shared.currentUser?.id {
                    BearyEntrySync.shared.upsertEdited(entry: updated, accountId: uid)
                }
            }
        }
        c.onCancelled = { [weak c] in
            // 112 返回未改不刷新：取消（含编辑倒计时到点自动关闭）没有保存，
            // 服务端内容一字未动，故只关编辑器，不刷新首页、不重拉时间线；
            // 以前这里无条件 refreshFeed + reloadTimeline，正是“没改也刷新”的
            // 一路。保存成功走上面的 onUpdated 定向同步，不受影响。
            c?.dismiss(animated: BearyMotion.animated(true))
        }
        c.onRequireLogin = { [weak self] in
            self?.presentLoginGate()
        }
        configureComposerPresentation(c, forEdit: true)
        topmostViewController().present(c, animated: BearyMotion.animated(true))
    }

    // MARK: - 桌面式布局（仅 iPad 且宽 ≥821，与网页 @media 断点一致）

    /// 桌面式判定：只在 iPad 上为真（iPhone 横屏 932/852/844/926pt 也 ≥821，但仍走 iPhone 式全宽，
    /// 不进「列表锁 600 宽居中」的桌面态）；宽度阈值保留作 iPad 窄屏/分屏的补充条件。
    /// iPad 竖屏 820 回 iPhone 式，横屏 1180 走桌面式；旋转/多任务改 bounds 时 viewDidLayoutSubviews 重算。
    private func isDesktopLayout() -> Bool {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return false }
        return view.bounds.width >= 821
    }

    /// 列表显隐或 bounds 变化时重算：桌面式 → 列表列锁 600 宽居中；iPhone 式 → 列表回全宽。
    /// 只开关约束，不拆子 VC（滚动位留在内存里）；重复调用无变化即无操作，不会布局循环。
    /// 底栏分段器与 FAB 不参与本函数：iPad 端与 iPhone 完全一致，走原有栏显隐逻辑。
    private func updateDesktopLayout() {
        guard feedVC != nil else { return }
        let wantDesktop = isDesktopLayout()
        if wantDesktop == desktopActive { return }
        desktopActive = wantDesktop
        if wantDesktop {
            feedLeadingConstraint?.isActive = false
            feedTrailingConstraint?.isActive = false
            feedColumnWidthConstraint?.isActive = true
            feedCenterXConstraint?.isActive = true
        } else {
            feedColumnWidthConstraint?.isActive = false
            feedCenterXConstraint?.isActive = false
            feedLeadingConstraint?.isActive = true
            feedTrailingConstraint?.isActive = true
        }
        // 新页与 Feed 同口径：桌面式列锁 600 宽居中，iPhone 式回全宽。
        for column in pageColumns.values {
            if wantDesktop {
                column.leading.isActive = false
                column.trailing.isActive = false
                column.colWidth.isActive = true
                column.centerX.isActive = true
            } else {
                column.colWidth.isActive = false
                column.centerX.isActive = false
                column.leading.isActive = true
                column.trailing.isActive = true
            }
        }
    }
}



// MARK: - 审计 5 三档外观开关（与 BearyChromeViewController 同文件）

extension BearyChromeViewController: UIPopoverPresentationControllerDelegate {
    /// 玻璃菜单/开关卡在 iPhone 上也保持 popover 形态，不自适应为底 sheet
    ///（菜单锚在头像、卡片居中，sheet 会改写两者的锚定表现）。
    func adaptivePresentationStyle(for controller: UIPresentationController) -> UIModalPresentationStyle {
        return .none
    }
}

// MARK: - iPhone 编辑器底 sheet（宽 ≤820，对应网页 #editorModal 手机端）
// 网页形态：上限 88vh（内容短时随内容收缩、超高封顶 88%）、底 sheet、顶部圆角 20、
// 抓手 40×4（margin 10 auto 0）、顶边框 1px line、阴影 0 -12 32 黑 22%、遮罩 0.45。
// 抓手与下滑关闭由本 presentation controller 提供，不改编辑器本体；遮罩点击不关闭，
// 取消仍走编辑器自身取消流程（含草稿保留/丢弃三选）。颜色只用 BearyColors：
// 遮罩为 scrim 降 alpha 至 0.45，抓手与顶边框为 line（网页 .sheet-handle 用 --line）。
// 阴影挂在容器里的独立阴影层上（presentedView 本身 clipsToBounds 会裁掉自身阴影；
// CALayer radius 取 CSS blur 一半即 16，与草稿箱 32→16 同口径）。
// 上限实现：取 preferredContentSize 高与 88% 容器高之小；编辑器本体目前不设
// preferredContentSize，届时仍按 88% 封顶呈现，内容收缩需编辑器一路设该值后才生效。
// reduced-motion：进出动画时长 0，见 BearyComposerSheetAnimator；下滑松手回弹亦直接复位。

final class BearyComposerSheetTransitioningDelegate: NSObject, UIViewControllerTransitioningDelegate {
    /// 审计 2026-11-02 弹窗组：邀请页窄屏底 sheet 与宽屏居中卡片统一为
    /// 点遮罩关闭。默认 false（编辑器底 sheet 不得点遮罩关闭，须走自身取消流程）；
    /// 仅邀请页置 true。dim 点击走 dimTapHandler（一般接被呈现页 onClose），
    /// 未置时回落直接 dismiss。
    var dimTapCloses = false
    var dimTapHandler: (() -> Void)?
    /// dismiss 完成回调（调用方做 dismiss 后清理，如 transitioningDelegate=nil）。
    var dismissalHandler: (() -> Void)?

    func presentationController(forPresented presented: UIViewController, presenting: UIViewController?, source: UIViewController) -> UIPresentationController? {
        let controller = BearyComposerSheetPresentationController(presentedViewController: presented, presenting: presenting)
        controller.dimTapCloses = dimTapCloses
        controller.dimTapHandler = dimTapHandler
        controller.dismissalHandler = dismissalHandler
        return controller
    }

    func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        return BearyComposerSheetAnimator(isPresenting: true)
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        return BearyComposerSheetAnimator(isPresenting: false)
    }
}

/// P1-3：抓手条命中穿透——条带帧仍为全宽×44（布局/无障碍帧不动）。
/// 2026-10-30 抓手批：原先命中只认 40×4 的 pill 本体，手指稍偏就穿透、
/// 体感就是“抓手拖不动”。现扩为以 pill 为中心的 120×28 热区
/// （横向 pill 中心 ±60、纵向 y 0–28）：编辑器顶栏的取消钮在左边缘、
/// 草稿/发布钮在右边缘、邀请页关闭钮在左边缘，居中 120 区在 ≥375 宽
/// 的设备上都不与任何按钮重叠（中间只有不拦截触摸的标题文字）；
/// 热区外的触摸仍穿透到下方顶栏按钮，P1-3 的防误吞口径不变。
private final class BearyGrabberHitView: UIView {
    weak var pillView: UIView?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let pill = pillView else { return nil }
        let expanded = CGRect(x: pill.frame.midX - 60, y: 0, width: 120, height: 28)
        guard expanded.contains(point) else { return nil }
        return super.hitTest(point, with: event)
    }
}

private final class BearyComposerSheetPresentationController: UIPresentationController {
    private let dimmingView = UIView()
    var dimTapCloses = false

    @objc private func dimTapped() {
        presentedViewController.dismiss(animated: BearyMotion.animated(true))
    }
    private let grabberStrip = BearyGrabberHitView()
    private let grabberPill = UIView()
    private let sheetShadowView = UIView()
    private let sheetTopBorderView = UIView()
    private var grabberInstalled = false
    private var sheetHeight: CGFloat = 0
    /// 本次拖动起手时 presentedView 底安全区 inset（静止态）：
    /// 上拖时编辑器视图离开 Home Indicator，底安全区 inset 按上移量缩小，
    /// 底 pin 安全区的工具栏会被推回原位、与弹窗脱节；handleGrabberPan 用它
    /// 把缩掉的部分补回来（最多补到静止值，无 Home Indicator 的设备为 0、不补）。
    private var dragRestBottomInset: CGFloat = 0
    /// 审计 2026-11-02 弹窗组：见 BearyComposerSheetTransitioningDelegate。
    var dimTapHandler: (() -> Void)?
    var dismissalHandler: (() -> Void)?

    @objc private func sheetDimTapped() {
        if let handler = dimTapHandler {
            handler()
        } else {
            presentedViewController.dismiss(animated: BearyMotion.animated(true))
        }
    }
    // 90 包修法：转场进行中跳过 presentedView.frame 重写（transform 未归位时 frame 未定义，
    // 坏写会算坏 center、动画第一帧再也出不来）；转场结束后恢复正常写帧。
    private var isTransitioning = false

    override var frameOfPresentedViewInContainerView: CGRect {
        guard let container = containerView else { return .zero }
        let bounds = container.bounds
        let capHeight = bounds.height * 0.88
        let preferredHeight = presentedViewController.preferredContentSize.height
        let height = preferredHeight > 0 ? min(capHeight, preferredHeight) : capHeight
        return CGRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
    }

    override func presentationTransitionWillBegin() {
        isTransitioning = true
        // 临时诊断（86 包，定根因后删除）。
        DiagFile.mark("sheet-willBegin")
        guard let container = containerView else { return }
        dimmingView.backgroundColor = BearySheetChrome.scrimColor
        dimmingView.alpha = 0
        dimmingView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(dimmingView)
        NSLayoutConstraint.activate([
            dimmingView.topAnchor.constraint(equalTo: container.topAnchor),
            dimmingView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            dimmingView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            dimmingView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        // 审计 2026-11-02 弹窗组：仅 dimTapCloses 时给 dim 加点击关闭
        // （邀请窄屏版；编辑器不动）。旧窄屏 sheet 根本无 dim 手势，
        // 与宽屏居中卡片“点遮罩关闭”分裂，本处补齐为统一口径。
        if dimTapCloses {
            dimmingView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(sheetDimTapped)))
        }
        // 网页抓手无附加安全区：不再补 28pt 顶 inset；抓手直接落在 sheet 顶部（顶距 10）。
        // 阴影层挂在容器里、presentedView 下方（presentedView 自身裁剪，阴影不能挂它身上）。
        sheetShadowView.backgroundColor = .clear
        BearyShadow.applyRaised(to: sheetShadowView.layer)
        container.addSubview(sheetShadowView)
        if UIAccessibility.isReduceMotionEnabled {
            dimmingView.alpha = 1
        } else if let coordinator = presentedViewController.transitionCoordinator {
            // 跳动审计第三批第 11 项：阴影与 sheet 同步入场——动画器只动 sheet 的
            // transform（从下方滑入），阴影此前以完整形态先落在终位。阴影先置与
            // sheet 同款初态（下移一整个 sheet 高），再随转场协调器一起滑到终态。
            sheetShadowView.transform = CGAffineTransform(translationX: 0, y: frameOfPresentedViewInContainerView.height)
            coordinator.animate(alongsideTransition: { _ in
                self.dimmingView.alpha = 1
                self.sheetShadowView.transform = .identity
            }, completion: nil)
        } else {
            dimmingView.alpha = 1
        }
    }

    override func dismissalTransitionWillBegin() {
        // 退场守卫（弹窗退场守卫修复第 2 项）：退场动画器同样驱动 presentedView.transform
        // （下滑出屏），退场期间 containerViewWillLayoutSubviews 若写 frame 即写在
        // 非 identity transform 下、frame 未定义；此前 isTransitioning 只在入场置位，
        // 退场期间守卫放行。入场同款口径：退场起手置位、退场结束复位（取消退场也复位，
        // 恢复正常写帧）。
        isTransitioning = true
        if UIAccessibility.isReduceMotionEnabled {
            dimmingView.alpha = 0
        } else if let coordinator = presentedViewController.transitionCoordinator {
            // 跳动审计第三批第 11 项：阴影与 sheet 同步退场——退场动画器把 sheet
            // 下滑一整个容器高，阴影此前留在终位、待 sheet 走后再消失。
            let drop = containerView?.bounds.height ?? 0
            coordinator.animate(alongsideTransition: { _ in
                self.dimmingView.alpha = 0
                self.sheetShadowView.transform = CGAffineTransform(translationX: 0, y: drop)
            }, completion: nil)
        } else {
            dimmingView.alpha = 0
        }
    }

    override func presentationTransitionDidEnd(_ completed: Bool) {
        isTransitioning = false
        // 临时诊断（86 包，定根因后删除；UIKit 无 presentationTransitionDidComplete，此为最接近的结束点）。
        DiagFile.mark("sheet-didComplete")
        if completed {
            // 邀请弹窗根因修（2026-11-11）：转场进行中 /me 回来改了 preferredContentSize，
            // 高度更新被 isTransitioning 守卫丢掉；转场结束后再重布局一次，按最新高度重算帧，
            // 否则弹窗帧冻在初帧、绑定行被截。
            containerView?.setNeedsLayout()
        }
        if !completed {
            // 审计 2026-11-02 弹窗组：取消路径同时清遮罩与阴影（旧路径只清阴影）。
            dimmingView.removeFromSuperview()
            sheetShadowView.removeFromSuperview()
        }
    }

    override func dismissalTransitionDidEnd(_ completed: Bool) {
        isTransitioning = false
        if completed {
            // 审计 2026-11-02 弹窗组：取消路径同时清遮罩与阴影，再通知调用方清理。
            dimmingView.removeFromSuperview()
            sheetShadowView.removeFromSuperview()
            dismissalHandler?()
        } else {
            // 跳动审计第三批第 11 项：退场取消时把阴影复位到终态（退场起手时已把它
            // 播向下滑出屏，不复位会残留错位阴影）。
            sheetShadowView.transform = .identity
        }
    }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        // 临时诊断（82 包追加，定根因后删除）：每调一次记一次，不节流，循环时时间戳能证明转圈。
        DiagFile.mark("sheet-layout")
        guard let presentedView = presentedView else {
            // 临时诊断（86 包，定根因后删除）：布局方法出口（presentedView 为空的早退路径）。
            DiagFile.mark("sheet-layout-exit")
            return
        }
        let frame = frameOfPresentedViewInContainerView
        // 看门狗修法（2026-10-27，第二层）：等值帧不再重复赋值与带阴影层重算，
        // 防止等值帧设置本身反复脏化呈现子树；与 Composer 宽门互为备份。
        if presentedView.frame != frame {
            // 90 包修法：转场进行中 transform 未归位，frame 未定义，跳过这次写帧；
            // sheetHeight 与阴影层照常从局部变量 frame 更新，转场结束后恢复正常写帧。
            // 拖动同款口径（BearyBottomSheet containerViewWillLayoutSubviews）：
            // 抓手拖动中 transform 带位移，写 frame 会连 center 一起改掉；
            // 跳过本次写帧，等复位弹簧把 transform 播回单位阵后补布局。
            if !isTransitioning, presentedView.transform.isIdentity {
                presentedView.frame = frame
            }
            sheetHeight = frame.height
            // 阴影层与 sheet 同框、跟 sheet 帧走（跟手下滑时 transform 由 pan 回调同步）。
            // 跳动审计第三批第 11 项：阴影布局只写 bounds/center，不写 frame——
            // 阴影在转场期间带非 identity transform（与 sheet 同步滑入/滑出），
            // transform 下 frame 无定义（90 包修法同款口径，见 presentedView 的守卫）。
            sheetShadowView.bounds = CGRect(origin: .zero, size: frame.size)
            sheetShadowView.center = CGPoint(x: frame.midX, y: frame.midY)
            sheetShadowView.layer.shadowPath = UIBezierPath(
                roundedRect: sheetShadowView.bounds,
                byRoundingCorners: [.topLeft, .topRight],
                cornerRadii: CGSize(width: BearySheetChrome.topCornerRadius, height: BearySheetChrome.topCornerRadius)
            ).cgPath
        }
        presentedView.layer.cornerRadius = BearySheetChrome.topCornerRadius
        presentedView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        presentedView.clipsToBounds = true
        // 阴影层在 presentationTransitionWillBegin 里先于 presentedView 加进容器，故天然在其下方。
        // 抓手与顶边框挂在 sheet 自身 view 顶部，随 sheet 跟手下滑而动；只装一次，帧随布局重算。
        // 抓手条不再是 28pt：仅占抓手自身高度（顶距 10 + 高 4 = 14），无附加安全区。
        if grabberInstalled == false {
            grabberPill.backgroundColor = BearyColors.line
            grabberPill.layer.cornerRadius = BearySheetChrome.grabberCornerRadius
            grabberStrip.addSubview(grabberPill)
            grabberStrip.pillView = grabberPill
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleGrabberPan(_:)))
            grabberStrip.addGestureRecognizer(pan)
            // U20：抓手热区无障碍标签（视觉 pill 位置不动，见下方帧）。
            grabberStrip.isAccessibilityElement = true
            grabberStrip.accessibilityLabel = "下滑关闭"
            presentedView.addSubview(grabberStrip)
            sheetTopBorderView.backgroundColor = BearyColors.line
            presentedView.addSubview(sheetTopBorderView)
            grabberInstalled = true
        }
        // P1-3（2026-10-30 抓手批扩热区后）：条带帧仍为全宽×44（视觉/布局不动），
        // BearyGrabberHitView 只在 pill 居中 120×28 热区内命中：热区外触摸
        // 穿透到编辑器顶栏（取消/发布钮），不再被条带空吞；pan 手势仍挂在
        // 条带上，滑动关闭从扩大的热区起手。
        grabberStrip.frame = CGRect(x: 0, y: 0, width: presentedView.bounds.width, height: 44)
        let pillWidth: CGFloat = BearySheetChrome.grabberWidth
        grabberPill.frame = CGRect(x: (presentedView.bounds.width - pillWidth) / 2, y: BearySheetChrome.grabberTop, width: pillWidth, height: BearySheetChrome.grabberHeight)
        sheetTopBorderView.frame = CGRect(x: 0, y: 0, width: presentedView.bounds.width, height: 1)
        presentedView.bringSubviewToFront(grabberStrip)
        presentedView.bringSubviewToFront(sheetTopBorderView)
        // 临时诊断（86 包，定根因后删除）：布局方法出口。
        DiagFile.mark("sheet-layout-exit")
    }

    @objc private func handleGrabberPan(_ pan: UIPanGestureRecognizer) {
        guard let presentedView = presentedView, let container = containerView else { return }
        let translation = pan.translation(in: container).y
        switch pan.state {
        case .began:
            // 记下静止态底安全区 inset，供上拖安全区补偿封顶用。
            dragRestBottomInset = presentedView.safeAreaInsets.bottom
        case .changed:
            // 抓手批统一口径：下滑跟手，上滑不动（弹窗贴底，底部不空）。
            let drag = BearySheetDrag.offset(for: translation)
            presentedView.transform = CGAffineTransform(translationX: 0, y: drag)
            sheetShadowView.transform = presentedView.transform
            // 上拖安全区补偿：presentedView 上移时底安全区 inset 按上移量
            // 缩小，底 pin 安全区的工具栏会被推回原位、与弹窗脱节；用
            // additionalSafeAreaInsets 把缩掉的部分补回来，工具栏跟弹窗
            // 1:1 一起动。下拖时底安全区不缩小，无需补偿；复位时补 0。
            // 注意：键盘抬起时工具栏改锚到键盘顶（编辑器内切换），不走安全
            // 区，补偿此时对工具栏无影响、无害；键盘收起时工具栏回安全区锚，
            // 补偿生效。
            presentedViewController.additionalSafeAreaInsets.bottom = drag < 0 ? min(-drag, dragRestBottomInset) : 0
            // 审计第 14 项：原口径不动，改走共用映射（其余面板与此同口径）。
            dimmingView.alpha = BearySheetDrag.scrimAlpha(forDragOffset: drag, sheetHeight: sheetHeight)
        case .ended:
            // 审计 B 组 8：只在正常松手时执行关闭判断，条件走多数派口径
            // （位移 > 80pt 或速度 > 600pt/s 即关闭，否则弹回原位）。
            let velocity = pan.velocity(in: container).y
            if translation > 80 || velocity > 600 {
                presentedViewController.dismiss(animated: BearyMotion.animated(true))
            } else {
                let restore = {
                    presentedView.transform = .identity
                    self.sheetShadowView.transform = .identity
                    self.presentedViewController.additionalSafeAreaInsets.bottom = 0
                    self.dimmingView.alpha = 1
                }
                // 拖动结束复位时补布局（BearyBottomSheet restoreDrag 同款）：
                // 拖动中 containerViewWillLayoutSubviews 为保跟手跳过写帧，
                // 期间旋转/键盘/内容高变化只记了值、未落帧；复位完成后再跑
                // 一次布局，按最新容器尺寸把帧落到正确位置。
                let relayout = { [weak self] in
                    self?.containerView?.setNeedsLayout()
                    self?.containerView?.layoutIfNeeded()
                }
                if UIAccessibility.isReduceMotionEnabled {
                    restore()
                    relayout()
                } else {
                    let drag = BearySheetDrag.offset(for: translation)
                    UIView.animate(withDuration: BearyMotion.normal, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: BearySheetDrag.restoreSpringVelocity(velocity: velocity, offset: drag), options: [], animations: restore, completion: { _ in relayout() })
                }
            }
        case .cancelled, .failed:
            // 审计 B 组 8：系统取消与手势失败时跟手位移可能已产生，
            // 统一弹簧（0.26s／damping 0.7）弹回原位，不触发关闭（此前 .cancelled 与 .ended 共用
            // 关闭分支，系统取消也可能关掉编辑器/邀请弹层）。
            let restore = {
                presentedView.transform = .identity
                self.sheetShadowView.transform = .identity
                self.presentedViewController.additionalSafeAreaInsets.bottom = 0
                self.dimmingView.alpha = 1
            }
            // 与 .ended 复位同款：复位完成时补布局（BearyBottomSheet restoreDrag 同款），
            // 把拖动中跳过的写帧按最新容器尺寸落到正确位置。
            let relayout = { [weak self] in
                self?.containerView?.setNeedsLayout()
                self?.containerView?.layoutIfNeeded()
            }
            if UIAccessibility.isReduceMotionEnabled {
                restore()
                relayout()
            } else {
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0, options: [], animations: restore, completion: { _ in relayout() })
            }
        default:
            break
        }
    }
}

private final class BearyComposerSheetAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let isPresenting: Bool
    // 临时诊断（85 包，定根因后删除）：completion 是否跑过；用于 1 秒探针防误报。
    private var completionEntered = false

    init(isPresenting: Bool) {
        self.isPresenting = isPresenting
        super.init()
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        // 入场／退场均走 motion.normal 0.26s（第十轮三档收敛，原入场 0.25s／退场 0.30s）。
        return UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        BearyLog.debug(tag: "Diag", message: "sheetAnimator-enter")
        // 临时诊断（81 包，定根因后删除）。
        DiagFile.mark("sheetAnimator-enter")
        let container = transitionContext.containerView
        let duration = transitionDuration(using: transitionContext)
        if isPresenting {
            guard let toView = transitionContext.view(forKey: .to), let toVC = transitionContext.viewController(forKey: .to) else {
                transitionContext.completeTransition(false)
                return
            }
            container.addSubview(toView)
            // 临时诊断（82 包追加，定根因后删除）。
            DiagFile.mark("animator-added")
            toView.frame = transitionContext.finalFrame(for: toVC)
            // 临时诊断（82 包追加，定根因后删除）。
            DiagFile.mark("animator-framed")
            let height = toView.bounds.height
            toView.transform = CGAffineTransform(translationX: 0, y: height)
            // 临时诊断（83 包，定根因后删除）。
            DiagFile.mark("animator-animate-call")
            // 临时诊断（84 包，定根因后删除）：动画系统参数快照。
            DiagFile.mark("animator-anim-params speed=\(toView.layer.speed) containerSpeed=\(container.layer.speed) duration=\(duration) reduce=\(UIAccessibility.isReduceMotionEnabled)")
            UIView.animate(withDuration: duration, delay: 0, options: .curveEaseOut, animations: {
                // 临时诊断（86 包，定根因后删除）。
                DiagFile.mark("animator-closure-enter")
                toView.transform = .identity
                // 临时诊断（86 包，定根因后删除）。
                DiagFile.mark("animator-closure-exit")
            }, completion: { _ in
                // 临时诊断（83 包，定根因后删除）。
                DiagFile.mark("animator-completion-enter")
                // 临时诊断（85 包，定根因后删除）：completion 已跑过，1 秒探针不再误报。
                self.completionEntered = true
                transitionContext.completeTransition(transitionContext.transitionWasCancelled == false)
                // 临时诊断（82 包追加，定根因后删除）：转场终态，不进非终态集合。
                DiagFile.mark("animator-completed")
            })
            // 临时诊断（86 包，定根因后删除）：animate 调用已返回，与 animate-call 配对。
            DiagFile.mark("animator-animate-returned")
            // 临时诊断（84 包，定根因后删除）：1 秒后主线程 runloop 还在转即记一行。
            // 临时诊断（85 包，定根因后删除）：completion 已跑过则不记，避免正常打开后误报。
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                if !self.completionEntered {
                    DiagFile.mark("animator-1s-later")
                }
            }
        } else {
            guard let fromView = transitionContext.view(forKey: .from) else {
                transitionContext.completeTransition(false)
                return
            }
            let height = container.bounds.height
            // duration 在减动效时为 0（本 animator 无单独早退分支，靠时长 0 瞬时完成），故仍用 duration 变量。
            UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0, options: [], animations: {
                // 临时诊断（86 包，定根因后删除）：关闭闭包入口。
                DiagFile.mark("animator-dismiss-closure-enter")
                fromView.transform = CGAffineTransform(translationX: 0, y: height)
                // 临时诊断（86 包，定根因后删除）：关闭闭包出口。
                DiagFile.mark("animator-dismiss-closure-exit")
            }, completion: { _ in
                transitionContext.completeTransition(transitionContext.transitionWasCancelled == false)
            })
        }
    }
}


// 94 包：淡入 + 上移模态过渡（他人主页/设置页/回收站/诊断页共用，
// 与草稿箱入场同款手感：0.26s easeOut 淡入上移；只做动画不改帧，
// 全屏页仍按 .fullScreen 布局）。减动效时瞬时完成。
private final class BearyFadeRiseTransitioningDelegate: NSObject, UIViewControllerTransitioningDelegate {
    func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        return BearyFadeRiseAnimator(isPresenting: true)
    }
    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        return BearyFadeRiseAnimator(isPresenting: false)
    }
}

private final class BearyFadeRiseAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let isPresenting: Bool
    init(isPresenting: Bool) {
        self.isPresenting = isPresenting
        super.init()
    }
    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        return UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal
    }
    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        let container = transitionContext.containerView
        if isPresenting {
            guard let toVC = transitionContext.viewController(forKey: .to),
                  let toView = transitionContext.view(forKey: .to) else {
                transitionContext.completeTransition(false)
                return
            }
            toView.frame = transitionContext.finalFrame(for: toVC)
            container.addSubview(toView)
            if UIAccessibility.isReduceMotionEnabled {
                // 117 终态偏离兜底：减动效路径此前直接完成、不复位；这里同样清掉残留位移。
                toView.transform = .identity
                toView.frame = transitionContext.finalFrame(for: toVC)
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
                return
            }
            toView.alpha = 0
            toView.transform = CGAffineTransform(translationX: 0, y: 16)
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: .curveEaseOut, animations: {
                toView.alpha = 1
                toView.transform = .identity
            }, completion: { _ in
                // 116 子页空白守卫配套：转场被打断时动画终值未必落位，
                // 残留位移/帧会让整页顶栏停在屏中部；完成时强制复位一次，
                // 动画已结束故无视觉跳变，取消时视图亦即将移除。
                toView.transform = .identity
                toView.frame = transitionContext.finalFrame(for: toVC)
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            })
        } else {
            guard let fromView = transitionContext.view(forKey: .from) else {
                transitionContext.completeTransition(false)
                return
            }
            if UIAccessibility.isReduceMotionEnabled {
                fromView.removeFromSuperview()
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
                return
            }
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: .curveEaseIn, animations: {
                fromView.alpha = 0
                fromView.transform = CGAffineTransform(translationX: 0, y: 16)
            }, completion: { _ in
                fromView.removeFromSuperview()
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            })
        }
    }
}

// 诊断埋点（81 包起）：定位“点加号后整个 App 全卡住”的主线程卡死位置。
// 只记日志不改业务逻辑；用户无 Mac 看不到 NSLog 控制台，改走文件埋点。
// 文件 Documents/beary-diag.log，每行 "HH:mm:ss.SSS stage"，只保留最后 200 行。
// 94 包起诊断常驻：设置页通用分区“诊断日志”行点进专门页面看全部日志，
// 启动弹窗不再弹；写入改后台串行队列（见 mark），主线程只取时间戳并入队。
enum DiagFile {
    static let fileName = "beary-diag.log"
    static let maxLines = 200
    /// D2：诊断日志总开关（设置页通用分区“诊断日志”行上方）。
    /// 默认开（未存过值时为 true），保持现有行为不变；关时 DiagFile 不再写入。
    /// 与消息角标开关同款取值口径：object(forKey:) as? Bool ?? true。
    static let enabledDefaultsKey = "beary_diag_enabled"
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledDefaultsKey) as? Bool ?? true
    }
    static var url: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(fileName)
    }

    /// 94 包：写入改后台串行队列——主线程只取时间戳并入队，不再同步
    /// 开文件/全量读文件；appendLine/trimIfNeeded 只在 diagQueue 上跑。
    /// （81 包同步写是为卡死前落盘留证；整页编辑器已绕开 sheet 卡死路径，
    /// 诊断常驻后后台写是正确取舍；看门狗静默事件仍由后台循环记入。）
    private static let diagQueue = DispatchQueue(label: "beary.diag.io", qos: .utility)
    private static var writesSinceTrim = 0
    /// 仅 diagQueue 上使用，串行故安全（DateFormatter 非线程安全，不可跨队列共用）。
    private static let diagTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func mark(_ stage: String) {
        // D2：开关关闭时不写入；关着启动时也不启动看门狗（看门狗只写日志）。
        guard isEnabled else { return }
        ensureWatchdogStarted()
        let now = Date()
        diagQueue.async {
            appendLine("\(diagTimeFormatter.string(from: now)) \(stage)\n")
            writesSinceTrim += 1
            if writesSinceTrim >= 50 {
                writesSinceTrim = 0
                trimIfNeeded()
            }
        }
    }

    /// 文件追加（调用方须在 diagQueue 上）。
    /// D2：唯一写入口加总闸——看门狗静默事件也走这里，关时一律不写；
    /// 每次写后补 isExcludedFromBackup（覆盖旧版已落盘的无标记文件，幂等）。
    private static func appendLine(_ line: String) {
        guard isEnabled else { return }
        guard let data = line.data(using: .utf8) else { return }
        let u = url
        if FileManager.default.fileExists(atPath: u.path) {
            if let handle = try? FileHandle(forWritingTo: u) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            }
        } else {
            try? data.write(to: u, options: .atomic)
        }
        excludeFromBackup(u)
    }

    /// D2：诊断日志不进 iCloud/设备备份（与草稿文件同款口径）。
    private static func excludeFromBackup(_ u: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = u
        try? mutable.setResourceValues(values)
    }

    // 主线程心跳看门狗（86 包起，94 包起常驻供诊断页用）。
    // 主线程 50ms Timer（common modes，滑动时也不停）只写时间戳、不碰 UI；
    // 后台线程每 100ms 查一次，心跳陈旧超 500ms 即记 watchdog-main-silent
    // （附最后心跳时间戳），同一静默段 2 秒时再补记一次。
    // 停止路径：开关关后 Timer 与后台循环各自查 isEnabled 自行退出，
    // watchdogStarted 复位，ensureWatchdogStarted 可重入（重开再起新一代）。
    // diagLock 只保护心跳/启动态等内存状态，不再罩文件 I/O（写全走 diagQueue）。
    static let diagLock = NSLock()
    private static var heartbeat: TimeInterval = 0
    private static var watchdogStarted = false
    /// 看门狗代次（diagLock 保护）：每次启动 +1；Timer 闭包与后台循环各持
    /// 自己启动时的代次，代次对不上即 stale 实例，自行退出且不碰当前态——
    /// 关开关后重开的瞬间，旧实例的退出动作不会误杀新实例。
    private static var watchdogGeneration = 0
    private static var heartbeatTimer: Timer?
    private static var silenceStart: TimeInterval?
    private static var silenceSupplementLogged = false

    private static func ensureWatchdogStarted() {
        diagLock.lock()
        let already = watchdogStarted
        var generation = watchdogGeneration
        if !already {
            watchdogStarted = true
            heartbeat = Date().timeIntervalSince1970
            watchdogGeneration += 1
            generation = watchdogGeneration
        }
        diagLock.unlock()
        guard !already else { return }
        let startTimer = {
            heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { t in
                diagLock.lock()
                // 关闭路径：开关关了（或已被新一代看门狗取代），本 Timer 在主线程
                // 自行失效——Timer 必须在安装它的线程上 invalidate，后台线程做不安全，
                // 所以不在循环里跨线程停它，等它自己下一次 tick（≤50ms）时停。
                // 是当前代时把 watchdogStarted 复位，ensureWatchdogStarted 才能重开。
                if !isEnabled || generation != watchdogGeneration {
                    if generation == watchdogGeneration {
                        watchdogStarted = false
                        if heartbeatTimer === t { heartbeatTimer = nil }
                        silenceStart = nil
                        silenceSupplementLogged = false
                    }
                    diagLock.unlock()
                    t.invalidate()
                    return
                }
                heartbeat = Date().timeIntervalSince1970
                diagLock.unlock()
            }
            if let t = heartbeatTimer { RunLoop.main.add(t, forMode: .common) }
        }
        if Thread.isMainThread {
            startTimer()
        } else {
            DispatchQueue.main.async(execute: startTimer)
        }
        DispatchQueue.global(qos: .background).async { watchdogLoop(generation: generation) }
    }

    private static func watchdogLoop(generation: Int) {
        while true {
            Thread.sleep(forTimeInterval: 0.1)
            let now = Date().timeIntervalSince1970
            // 锁内只读/写内存状态，文件写一律入 diagQueue。
            diagLock.lock()
            // 关闭路径：开关关了（或已被新一代看门狗取代），本循环退出；
            // 是当前代时把 watchdogStarted 复位，ensureWatchdogStarted 才能重开。
            // 触发不靠设置页回调——开关只写 UserDefaults，本循环每 100ms 自查一次，
            // 关后 ≤100ms 内退出；Timer 侧同理自查（≤50ms），不跨线程 invalidate。
            if !isEnabled || generation != watchdogGeneration {
                if generation == watchdogGeneration {
                    watchdogStarted = false
                    silenceStart = nil
                    silenceSupplementLogged = false
                }
                diagLock.unlock()
                return
            }
            let beat = heartbeat
            var silenceBeat: TimeInterval? = nil
            var supplement = false
            if now - beat > 0.5 {
                if silenceStart == nil {
                    silenceStart = beat
                    silenceBeat = beat
                } else if !silenceSupplementLogged, now - (silenceStart ?? now) >= 2.0 {
                    silenceSupplementLogged = true
                    supplement = true
                }
            } else {
                silenceStart = nil
                silenceSupplementLogged = false
            }
            diagLock.unlock()
            if let beatValue = silenceBeat {
                diagQueue.async {
                    let since = diagTimeFormatter.string(from: Date(timeIntervalSince1970: beatValue))
                    appendLine("\(diagTimeFormatter.string(from: Date())) watchdog-main-silent since=\(since)\n")
                    writesSinceTrim += 1
                    if writesSinceTrim >= 50 { writesSinceTrim = 0; trimIfNeeded() }
                }
            } else if supplement {
                diagQueue.async {
                    appendLine("\(diagTimeFormatter.string(from: Date())) watchdog-main-silent still-silent 2s\n")
                    writesSinceTrim += 1
                    if writesSinceTrim >= 50 { writesSinceTrim = 0; trimIfNeeded() }
                }
            }
        }
    }

    /// 读日志（调用方须在 diagQueue 上；trim 与 linesAsync 共用）。
    private static func lines() -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.components(separatedBy: "\n").filter { !$0.isEmpty }
    }

    /// 节流裁剪（调用方须在 diagQueue 上）：每 50 次写入才检查一次，
    /// 不再每次 mark 全量读文件；超限才保留最后 maxLines 行。
    private static func trimIfNeeded() {
        // D2：开关关闭时连裁剪重写也不做（仍是“写入”）；开时恢复裁剪。
        // atomic 重写会丢资源标记，重写后补回备份排除。
        guard isEnabled else { return }
        let ls = lines()
        guard ls.count > maxLines + 20 else { return }
        let kept = ls.suffix(maxLines).joined(separator: "\n") + "\n"
        try? kept.write(to: url, atomically: true, encoding: .utf8)
        excludeFromBackup(url)
    }

    /// 诊断页读日志：走写入队列读，回调回主线程（与写入串行，无撕裂）。
    static func linesAsync(completion: @escaping ([String]) -> Void) {
        diagQueue.async {
            let ls = lines()
            DispatchQueue.main.async { completion(ls) }
        }
    }

    /// 诊断页清空：同步进写入队列（先排空在途写入再删，不复活旧行）。
    static func clear() {
        diagQueue.sync {
            writesSinceTrim = 0
            try? FileManager.default.removeItem(at: url)
        }
    }
}
