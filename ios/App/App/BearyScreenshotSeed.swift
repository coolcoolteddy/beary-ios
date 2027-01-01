import Foundation
import UIKit
#if DEBUG && targetEnvironment(simulator)
import Combine
import SwiftUI
#endif

/// 截图测试种子（Li 2026-11-30 点头：CI 加截图测试，合入前先过一遍图）。
///
/// 只在启动参数带 `-BearyScreenshotPage <页>` 时生效；正常启动（无参数）
/// 下 `applyIfNeeded` 直接返回，生产行为一字不动。
///
/// 种子账号是本地假账号（id 90001），不走 demo 账号、不碰真实登录、不发
/// 任何网络请求：网络模拟切 `.offline`，全部页面只读本地种子缓存。
/// 每个 UI 测试启动一次 App 进程，种子每次重写（幂等）。
///
/// 整文件只进 DEBUG（2026-12-20 专家审计 15 主要 5）：假账号
/// 会话＋清 cookie 的种子不进 TestFlight／商店包；截图测试跑
/// Debug 构建，不受影响。调用点（SceneDelegate／ChromePages）
/// 同样以 #if DEBUG 包裹。
enum BearyScreenshotPage: String {
    case timeline
    case login
    case detail
    case tag
    case profile
    // r6：Li 2026-12-04 15:49 追加——所有页都截。新增页按页名排。
    case search
    case settings
    case plus
    case trash
    case composer
    case draftbox
    case editprofile
    case userprofile
    case yearreview
    case annualreport
    case map
    case wishwall
    case feedback
    case plusbenefits
    case snapshotlist
    case profilephotos
    case tagpicker
    case devmode
    case settingsDevices
    case settingsSync
    case settingsStorage
    case settingsDataUsage
    case settingsPrivacy
    case settingsSecurity
    case settingsNotif
    case settingsEditor
    case settingsSyncDeleteData
    case people
    case christmas
    case songpicker
}

#if DEBUG
enum BearyScreenshotSeed {
    static let seedUserId = 90001
    static let seedToken = "screenshot-seed-token"
    static let peerUserId = 90002
    static let tagName = "日常"

    /// 选歌页截图种子：最近选过三首演示歌。
    static func seedRecentSongs() {
        for song in [
            BearySong(id: "seed-song-3", title: "光年之外", artist: "邓紫棋", artworkURL: nil, previewURL: nil, appleMusicURL: nil),
            BearySong(id: "seed-song-2", title: "起风了", artist: "买辣椒也用券", artworkURL: nil, previewURL: nil, appleMusicURL: nil),
            BearySong(id: "seed-song-1", title: "晴天", artist: "周杰伦", artworkURL: nil, previewURL: nil, appleMusicURL: nil),
        ] { BearySongStore.recordRecent(song) }
    }

    static var requestedPage: BearyScreenshotPage? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-BearyScreenshotPage"), idx + 1 < args.count else { return nil }
        return BearyScreenshotPage(rawValue: args[idx + 1])
    }

    static var isSeedEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains("-BearyScreenshotSeed")
    }

    static var isPDFNativeProbe: Bool {
        #if targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        guard let device = env["SIMULATOR_UDID"], let optIn = env["BEARY_PDF_NATIVE_ACCEPTANCE"],
              !device.isEmpty, device.uppercased() == optIn.uppercased() else { return false }
        return requestedPage == .settings && isSeedEnabled
            && ProcessInfo.processInfo.arguments.contains("-BearyPDFNativeProbe")
        #else
        return false
        #endif
    }

    // Synthetic, deterministic fully opaque red photo. The native test
    // checks pixels from the resulting PDF, not the source UIImage.
    static var pdfProbePNG: Data? {
        #if targetEnvironment(simulator)
        guard isPDFNativeProbe else { return nil }
        return Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAMgAAACgCAIAAADGnbT+AAAB+klEQVR4nO3OAQkAMBDEsPNvejPxUCiFCMjelpzjB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1HiB1H69x2KRQwRowQAAAAASUVORK5CYII=")
        #else
        return nil
        #endif
    }

    static var isReviewForegroundProbe: Bool {
        #if targetEnvironment(simulator)
        return requestedPage == .timeline && isSeedEnabled
            && ProcessInfo.processInfo.arguments.contains("-BearyReviewForegroundProbe")
        #else
        return false
        #endif
    }

    // Only the synthetic timeline gesture probe gets extra identifiers on
    // the existing controls. No accessibility role or presentation changes.
    // Real Review UI regression, restricted to disposable offline simulator seed.
    static var isHeatmapTraceProbe: Bool {
        #if targetEnvironment(simulator)
        return requestedPage == .timeline && isSeedEnabled
            && ProcessInfo.processInfo.arguments.contains("-BearyHeatmapTraceProbe")
        #else
        return false
        #endif
    }

    static var isSheetModalityProbe: Bool {
        requestedPage == .timeline && isSeedEnabled
            && ProcessInfo.processInfo.arguments.contains("-BearySheetModalityProbe")
    }

    static func sheetModalityResponseIdentifier(entry: Entry) -> String? {
        guard isSheetModalityProbe, entry.authorId == seedUserId, let id = entry.id else { return nil }
        let prefix = "seed-sheet-modality-"
        guard id == "seed-entry-1"
            || (id.hasPrefix(prefix) && Int(id.dropFirst(prefix.count)).map { (1...12).contains($0) } == true)
        else { return nil }
        return "beary.sheetProbe.response." + id
    }

    /// 矩阵维度启动参数（截图测试 47–55）：-BearyScreenshotAppearance dark
    /// 深色、-BearyScreenshotContentSize ax3 最大字号、
    /// -BearyScreenshotForcedState empty|error 时间线强制空／失败态。
    /// 只在 -BearyScreenshotPage 在位时解析（prepareIfNeeded／
    /// applyIfNeeded 都先守 requestedPage），生产启动一字不动。
    private static func argumentValue(_ flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    static var wantsDarkAppearance: Bool {
        argumentValue("-BearyScreenshotAppearance") == "dark"
    }

    static var wantsAX3ContentSize: Bool {
        argumentValue("-BearyScreenshotContentSize") == "ax3"
    }

    /// 诊断：种子准备的结果（save／restore／currentUser），applyIfNeeded 时
    /// 写到 chrome 根 view 的 accessibilityIdentifier 上，测试失败时的层级
    /// 里能直接看到会话到底立没立起来（NSLog 进模拟器日志、CI 读不到）。
    static var seedDiagnosis = "not-run"

    /// 个人页快照诊断（test07 抓因用）：profileVC 在每次 load／apply 快照时
    /// 把结果写进这里，并同步到个人页根 view 的 accessibilityIdentifier 上，
    /// 测试的心跳轮询从层级里读。NSLog 进模拟器日志、CI 读不到，所以不用它；
    /// chrome 根 view 的 identifier 之前几轮层级里从没出现过 seed[，那条路
    /// 不可靠，才改写个人页根 view（它是容器，层级里一定出现）。
    static var profileSnapshotTrace = "not-run"

    /// 种子准备（SceneDelegate.willConnectTo 里、建窗之前调；见该处注释）：
    /// 离线＋种子会话，必须在容器 viewDidLoad 之前立起来——
    /// 容器 viewDidLoad 里各页已做一次首载（读 currentUser／confirmedBucket
    /// 定桶），种子晚到一步，首载就按游客／旧号走了，之后 /me 成功也不重载
    /// 它们（私信列表快照只在 viewDidLoad 读一次、私信聊天 init 即定
    /// storeAccountId、个人页快照同理）。本函数不碰 chrome、不导航。
    @MainActor static func prepareIfNeeded() {
        guard requestedPage != nil else { return }
        if isPDFNativeProbe { BearyImportOnboarding.markSeen() }
        #if targetEnvironment(simulator)
        if annualInstant != nil { BearyImportOnboarding.markSeen() }
        #endif
        if isReviewForegroundProbe {
            BearyImportOnboarding.markSeen()
            if ProcessInfo.processInfo.arguments.contains("-BearyReviewMaskOff") {
                // Registration domain only, on a fresh simulator. Never override a saved setting.
                UserDefaults.standard.register(defaults: [BearyAppLockSettings.maskDefaultsKey: false])
            }
        }
        // This probe starts with an already-onboarded, synthetic diary.
        if requestedPage == .timeline, isSeedEnabled,
           ProcessInfo.processInfo.arguments.contains("-BearySheetModalityProbe") {
            BearyImportOnboarding.markSeen()
        }
        // 离线模拟：/me、列表、历史等全部请求直接失败、不发包；各页只读种子缓存。
        BearyDevPreviewState.networkSimulation = .offline
        // 矩阵空／失败态（53／54）：借开发者模式强制态，须在容器
        // viewDidLoad 首载之前置好——首载落表后 loadTimelineFirstPage
        // 的种子分支按强制态置态（见 BearyTimelineFetch）。
        switch argumentValue("-BearyScreenshotForcedState") {
        case "empty": BearyDevPreviewState.forcedTimeline = .empty
        case "error": BearyDevPreviewState.forcedTimeline = .error
        default: break
        }
        #if targetEnvironment(simulator)
        // Only the exact disposable, offline PDF functional UI fixture.
        // Reduce Motion was genuinely enabled in Settings, yet native
        // UITabBar and hidden views retained UIKit pacing/lens animations
        // while XCTest's normal idle notification repeatedly timed out.
        // Disable in-process UIKit animation before root construction;
        // never remove layers or alter XCTest synchronization. The real
        // controls, presentation callbacks and share/copy paths remain.
        // Other screenshot tests and all device/release builds are untouched.
        if isPDFNativeProbe && UIAccessibility.isReduceMotionEnabled {
            UIView.setAnimationsEnabled(false)
        }
        #endif
        // Dedicated simulator uses the confirmed local guest. Never install
        // screenshot credentials, clear cookies or pump the /me run loop.
        if isPDFNativeProbe {
            BearyDevPreviewState.screenshotSeedMeJSON = nil
            return
        }
        if isSeedEnabled {
            seedAll()
            // 会话必须在建窗前立起来：容器 viewDidLoad 里各页已做一次首载
            // （读 currentUser／confirmedBucket 定桶），种子晚到一步首载
            // 就按游客走了，事后 /me 补调又时灵时不灵。保管库在 CI 模拟器
            // 里写不进盘（save=false），restore 立不起来；改走罐头 /me——
            // perform 离线分支同步回 200，但 fetchMe 回包经 main.async 才
            // 写 currentUser，所以这里转几圈 runloop 等它落定（上限 2 秒），
            // 建窗时 currentUser 已是 90001，首载直接读种子桶。
            // 只在种子模式做，生产不动；罐头没生效时等满 2 秒照常继续，
            // 不比原来更差（导航前还有一次 refreshMe 兜底）。
            SessionManager.shared.refreshMe { _ in }
            let deadline = Date().addingTimeInterval(2.0)
            while SessionManager.shared.currentUser == nil && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            #if DEBUG && targetEnvironment(simulator)
            // The vault may be unavailable on a fresh simulator. Only publish
            // this clip's rows after the offline /me identity is established.
            if needsReviewClipPhotos {
                guard SessionManager.shared.currentUser?.id == seedUserId else {
                    rejectReviewFixture("identity")
                    return
                }
                installSeedRows()
            }
            #endif
            seedDiagnosis += " prepareMe=\(SessionManager.shared.currentUser?.id ?? -1)"
            NSLog("[ScreenshotSeed] prepareMe currentUser=\(SessionManager.shared.currentUser?.id ?? -1)")
        } else {
            clearSeedSession()
        }
    }

    /// SceneDelegate.willConnectTo 里调用（根容器建好后、首帧刷新前）：只负责
    /// 导航到目标页；种子数据与会话已由 prepareIfNeeded 在建窗前备好。
    static func applyIfNeeded(chrome: BearyChromeViewController) {
        guard let page = requestedPage else { return }
        // 矩阵深色／AX3（47–50）：深色压窗口（与主题存档同款
        // overrideUserInterfaceStyle，呈现页同窗继承）；字号钉 AX3
        // （accessibilityExtraLarge）——UIView.traitOverrides 是
        // iOS 18 起，iOS 17 只有 UIViewController.traitOverrides，
        // 两处都压，呈现页在新系统走窗口那份。只在截图参数下生效。
        if wantsDarkAppearance {
            chrome.view.window?.overrideUserInterfaceStyle = .dark
        }
        if wantsAX3ContentSize {
            chrome.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            if #available(iOS 18.0, *) {
                chrome.view.window?.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            }
        }
        // 种子写盘是异步串行队列：留 1.5 秒让写盘落定，再导航；各页读缓存
        // 时写操作已入队在前，同队列 FIFO 保证读到种子。
        if isPDFNativeProbe {
            // Root construction has finished its real legacy migration and
            // startup local-store recovery. Install and read back the physical
            // fixture now, before opening the real drawer; never infer primary
            // persistence from the earlier display cache or a sample row.
            DispatchQueue.main.async { [weak chrome] in
                guard let chrome else { return }
                awaitPDFNativeAuthority(chrome: chrome)
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak chrome] in
            guard let chrome = chrome else { return }
            let navigate = {
                // 导航前重写私信种子（幂等）：prepare 时的写盘若因时序丢了，
                // 这里在会话立起后、列表首载前再写一次，同队列 FIFO 保证
                // 列表读到最新；再把诊断（含本地会话数、缓存文件落盘）写进
                // identifier，测试失败时的无障碍层级里能直接看到（NSLog 进
                // 模拟器日志、CI 读不到）。
                if isSeedEnabled {
                    // 种子写盘是异步串行队列，CI 模拟器上 1.5 秒未必落盘
                    // （第 7 轮 test01 里 tlCache/dmCache 全是 missing，
                    // r16 里 10 秒等待后仍是 missing）；等时间线快照文件
                    // 落盘再导航（上限 60 秒），否则首载读到空快照、走网络
                    // 失败、列表一直空。个人页快照文件已随 #3139 删掉，不再等。
                    #if DEBUG && targetEnvironment(simulator)
                    // The isolated clip waits on real fixture IDs + the visible page, not legacy files.
                    let filming = ProcessInfo.processInfo.arguments.contains("-BearyParity161Clip")
                    waitForCacheFiles(timeout: filming ? 1 : 60)
                    #else
                    waitForCacheFiles(timeout: 60)
                    #endif
                    let diagnosis = "seed[\(seedDiagnosis)] navUser=\(SessionManager.shared.currentUser?.id ?? -1) loggedIn=\(SessionManager.shared.isLoggedIn) \(cacheFilesDiagnosis()) \(timelineCacheContentDiagnosis())"
                    chrome.view.accessibilityIdentifier = diagnosis
                    // 种子诊断行：导航瞬间会话是否立起来（run 日志里搜 ScreenshotSeed）。
                    NSLog("[ScreenshotSeed] navigate page=\(page.rawValue) \(diagnosis)")
                }
                // Only these routes consume a detail fixture. The first-entry
                // proof intentionally seeds zero rows; do not index a third row
                // while opening its ordinary timeline.
                let detailEntry: Entry? = (page == .detail || page == .snapshotlist) ? makeDetailEntry() : nil
                chrome.screenshotNavigate(to: page, entry: detailEntry, tag: tagName)
                #if DEBUG && targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("-BearyParity161Clip") {
                    DispatchQueue.main.async { parity161ClipStart(chrome: chrome) }
                }
                #endif
            }
            // 导航前确认会话：prepare 的保管库恢复在模拟器冷启动时偶发立不
            // 起来，会话没立起来时 showPage 的登录门会拦住时间线／私信／个人页。
            // 这里用罐头 /me 再立一次——refreshMe 走 perform 的离线分支，
            // /api/account/me 直接回 200 种子用户，不发包；已立起时直接导航。
            // 只在种子模式做（登录页测试不带种子，不重试）。
            if isSeedEnabled, SessionManager.shared.currentUser == nil {
                SessionManager.shared.refreshMe { _ in navigate() }
            } else {
                navigate()
            }
        }
    }

    /// 缓存落盘检查（诊断用）：时间线／个人页快照文件是否在盘上、有多大。
    /// 只读，不写盘；失败层级里能看到种子到底写没写进去。
    static func cacheFilesDiagnosis() -> String {
        guard let dir = BearyPaths.appSupport else { return "dir=?" }
        func size(_ name: String) -> String {
            let url = dir.appendingPathComponent(name)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let bytes = attrs[.size] as? NSNumber {
                return "\(bytes.intValue)"
            }
            return "missing"
        }
        let tl = size("beary_timeline_cache_\(seedUserId).json")
        // 个人页快照已随 #3139 删掉（BearyProfileCache 只剩清桶，不再写盘），
        // 不再诊断它。
        return "tlCache=\(tl)"
    }

    /// 等时间线快照文件落盘（轮询＋转 runloop，上限 timeout 秒）：
    /// 种子写盘走异步串行队列，CI 模拟器上可能慢；不等它落盘就导航，
    /// 首载读到空快照、走网络失败，列表一直空。只在种子模式调。
    /// 注意：个人页快照文件已随 #3139 删掉（BearyProfileCache 只剩清桶、
    /// 种子也不再写它），绝不能再等它——等一个永远不会出现的文件会把
    /// 主线程转满 60 秒，导航被拖到测试 60 秒等待之后，24 个测试集体超时
    /// （run 48135454377 实证：pfCache=missing，导航晚到 61.5 秒）。
    static func waitForCacheFiles(timeout: TimeInterval) {
        guard let dir = BearyPaths.appSupport else { return }
        let names = ["beary_timeline_cache_\(seedUserId).json"]
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let allExist = names.allSatisfy { name in
                FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path)
            }
            if allExist { return }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }
    }

    /// 时间线快照文件内容诊断（只读）：解析 JSON 数里面有几篇日记。
    /// 文件在但解析失败／0 篇，说明种子写盘内容有问题；文件有效但页
    /// 面仍空，说明问题在页面读快照的路径上。
    static func timelineCacheContentDiagnosis() -> String {
        guard let dir = BearyPaths.appSupport else { return "tlContent=dir?" }
        let url = dir.appendingPathComponent("beary_timeline_cache_\(seedUserId).json")
        guard let data = try? Data(contentsOf: url) else { return "tlContent=noread" }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = obj["entries"] as? [[String: Any]] else { return "tlContent=badjson" }
        return "tlContent=\(entries.count)"
    }

    // MARK: - 种子数据

    /// r6：系统信种子文案（放进 i18n 豁免的种子文件，不进 SceneDelegate——
    /// i18n-guard 只扫 App 源码里的硬编码中文，种子文件在豁免表里）。
    static let letterTitle = "截图测试·系统消息"
    static let letterBody = "截图测试·这是一封系统信的正文。"
    static let letterSource = "系统消息"

    /// 假用户（JSON 解码进 MeUser，不走登录）。
    static func makeSeedUser() -> MeUser? {
        let json = """
        {"id":\(seedUserId),"email":"screenshot@beary.test","displayName":"截图用户","handle":"screenshot_user"}
        """.data(using: .utf8) ?? Data()
        return try? JSONDecoder().decode(MeUser.self, from: json)
    }

    /// 假个人资料（JSON 解码进 BearyUserProfile）。
    static func makeSeedProfile() -> BearyUserProfile? {
        let json = """
        {"profileIdValue":\(seedUserId),"displayName":"截图用户","handle":"screenshot_user","diaryCount":3,"signature":"截图测试种子账号"}
        """.data(using: .utf8) ?? Data()
        return try? JSONDecoder().decode(BearyUserProfile.self, from: json)
    }

    /// r6：他人页种子资料（id 90002，配 makePeer 的好友）。
    static func makePeerProfile() -> BearyUserProfile? {
        let json = """
        {"profileIdValue":\(peerUserId),"displayName":"截图好友","handle":"screenshot_friend","diaryCount":3,"signature":"截图测试种子账号"}
        """.data(using: .utf8) ?? Data()
        return try? JSONDecoder().decode(BearyUserProfile.self, from: json)
    }

    static func nowMs() -> Int {
        Date.nowMs
    }

    // Faults only run on the disposable, offline simulator seed. Never start a clear worker.
    private static func paperFault(_ flag: String, _ entry: Entry) -> Bool {
        #if targetEnvironment(simulator)
        return isSeedEnabled && entry.authorId == seedUserId && entry.id == "seed-entry-1"
            && ProcessInfo.processInfo.arguments.contains("-BearyDetailPaperProbe")
            && ProcessInfo.processInfo.arguments.contains(flag)
        #else
        return false
        #endif
    }

    // Inject both file operations. Only the process-local checkpoint epoch advances.
    @MainActor private static func paperAdvanceCloud() -> Bool {
        let epoch = BearyCloudKitCheckpointStore.currentClearEpoch
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        return BearyCloudKitCheckpointStore.clear(
            directory: URL(fileURLWithPath: "/synthetic-paper"),
            remove: { _ in throw CocoaError(.fileWriteNoPermission) },
            attributes: { _ in throw CocoaError(.fileNoSuchFile) })
            && BearyCloudKitCheckpointStore.currentClearEpoch != epoch
            && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
    }

    @MainActor private static var nativeProbe = false
    @MainActor static func paperScopeFault(_ detail: BearyDetailViewController) {
        let entry = detail.entry
        guard SessionManager.shared.currentUser?.id == seedUserId else { return }
        nativeProbe = false
        if paperFault("-PaperOwnerABA", entry) {
            BearyAPI.shared.bumpAuthEpoch() // local-first: allow Simulator-only same-ID credential invalidation.
        } else if paperFault("-PaperClear", entry) {
            paperRetireTicket()
        } else if paperFault("-PaperCloudOnly", entry) {
            nativeProbe = paperAdvanceCloud()
        } else if paperFault("-PaperRowOnly", entry) {
            BearyPeoplePublicationFence.shared.retirePreparedRow(ownerChanged: true)
            nativeProbe = true
        } else if paperFault("-PaperSidecar", entry) || paperFault("-PaperLegacyVoice", entry)
                    || paperFault("-PaperUnknownVoice", entry) {
            guard BearyDetailEditPaper.plainDetail(detail), entry.voiceKey == nil else { return }
            if paperFault("-PaperSidecar", entry) {
                detail.detailAttachments = [paperAttachment]
            } else if paperFault("-PaperLegacyVoice", entry) {
                detail.voicePlayerView.isHidden = false
            } else {
                detail.paperVoiceAbsentFor = nil
            }
            nativeProbe = !BearyDetailEditPaper.plainDetail(detail)
        }
    }

    private static var paperAttachment: BearyDiaryAttachment {
        BearyDiaryAttachment(id: "fixture", fileName: "fixture.txt", storedName: "fixture.txt", size: 1, mimeType: nil)
    }

    @MainActor static func paperCheckNative(_ entry: Entry, editor: BearyComposerViewController) {
        guard nativeProbe, isSeedEnabled, entry.authorId == seedUserId, entry.id == "seed-entry-1" else { return }
        nativeProbe = false
        // Exercise refill states on an unpresented editor, never change the active document.
        let probe = BearyComposerViewController(entry: entry)
        guard !BearyDetailEditPaper.plainEditor(probe) else { return }
        probe.editAttachmentsBackfilled = true
        guard BearyDetailEditPaper.plainEditor(probe) else { return }
        probe.attachmentItems = [paperAttachment]
        guard !BearyDetailEditPaper.plainEditor(probe) else { return }
        probe.attachmentItems = []
        probe.editVoiceRefillUnknown = true
        guard !BearyDetailEditPaper.plainEditor(probe) else { return }
        probe.editVoiceRefillUnknown = false
        probe.voiceItem = ComposerVoiceItem(voiceId: "fixture", duration: 1, fileExtension: "m4a",
                                            playerView: BearyVoicePlayerView(), removeButton: UIButton(type: .system))
        guard !BearyDetailEditPaper.plainEditor(probe) else { return }
        editor.textView.accessibilityIdentifier = "paper.native"
    }

    @MainActor static func paperEndpointFault(_ entry: Entry, editor: BearyComposerViewController) {
        guard paperFault("-PaperLateCloud", entry), paperAdvanceCloud(), editor.editDocumentClearIsCurrent else { return }
        editor.textView.accessibilityIdentifier = "paper.expired"
    }

    @MainActor static func retireReviewSeedTicketIfRequested() -> Bool {
        guard isReviewForegroundProbe, ProcessInfo.processInfo.arguments.contains("-BearyReviewClearTicket"),
              SessionManager.shared.currentUser?.id == seedUserId,
              let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return false }
        paperRetireTicket()
        return !BearyLocalClearDurableState.acceptsLocalMutation(ticket)
    }

    @MainActor private static func paperRetireTicket() {
        guard SessionManager.shared.currentUser?.id == seedUserId,
              UserDefaults.standard.object(forKey: BearyLocalClearDurableState.inflightKey) == nil,
              BearyLocalClearDurableState.captureLocalMutation() != nil else { return }
        BearyLocalClearDurableState.markUnresolved()
        BearyLocalClearDurableState.markCompleted()
    }

    @MainActor private static var delayed = false
    @MainActor static func paperDelayFirstResult(_ entry: Entry) -> Bool {
        guard !delayed, paperFault("-PaperTimeout", entry) else { return false }
        delayed = true
        return true
    }

    @MainActor private static var changedDuringRead = false
    @MainActor static func paperWriteDuringRead(_ entry: Entry) {
        guard !changedDuringRead, paperFault("-PaperRecovery", entry) else { return }
        changedDuringRead = true
        BearyPeoplePublicationFence.shared.begin()
        BearyPeoplePublicationFence.shared.end()
    }

    @MainActor static func paperWriteAfterPresentation(_ entry: Entry) {
        if paperFault("-PaperMountedClear", entry) { paperRetireTicket() }
        guard changedDuringRead, paperFault("-PaperRecovery", entry) else { return }
        BearyPeoplePublicationFence.shared.begin()
        BearyPeoplePublicationFence.shared.end()
    }

    @MainActor static func paperCheckRetirement(_ entry: Entry, editor: BearyComposerViewController) {
        guard paperFault("-PaperMountedClear", entry), editor.editDocumentRetiredByClear,
              editor.editDocumentCloseRequested else { return }
        editor.presentingViewController?.presentingViewController?.view.accessibilityIdentifier = "paper.retired"
    }

    // Run against a second, unpresented UIKit detail, never the user's active draft.
    @MainActor static func paperCommentChecks(entry: Entry) -> Bool {
        guard isSeedEnabled, entry.authorId == seedUserId, entry.id == "seed-entry-1" else { return false }
        let detail = BearyDetailViewController(entry: entry)
        guard BearyDetailEditPaper.commentsIdle(detail) else { return false }
        detail.commentPendingImage = UIImage()
        guard !BearyDetailEditPaper.commentsIdle(detail) else { return false }
        detail.commentPendingImage = nil
        detail.commentSending = true
        guard !BearyDetailEditPaper.commentsIdle(detail) else { return false }
        detail.commentSending = false
        detail.commentInputTextView.text = "test"
        return !BearyDetailEditPaper.commentsIdle(detail)
    }

    #if targetEnvironment(simulator)
    // Only the explicitly requested, offline annual UI test has a fixed reference date.
    static var annualInstant: Date? {
        let args = ProcessInfo.processInfo.arguments
        let annualAlbumFixture = requestedPage == .annualreport && args.contains("-BearyAnnualAlbumFixture")
        guard isSeedEnabled, (requestedPage == .timeline || annualAlbumFixture),
              args.contains("-BearyAnnualEnglish2026") else { return nil }
        if args.contains("-AnnualFebruary") { return ISO8601DateFormatter().date(from:"2027-02-15T12:00:00Z") }
        let stamp = args.contains("-AnnualJanuary") ? "2026-12-31T16:01:00Z" : "2026-12-31T15:59:00Z"
        return ISO8601DateFormatter().date(from: stamp)
    }
    static var annualTextFailure: Bool {
        annualInstant != nil && ProcessInfo.processInfo.arguments.contains("-AnnualImageFailure")
    }
    private static func annualRows() -> [Entry] {
        let dates = [(1,2,14),(1,3,2),(2,5,8),(3,4,8),(4,11,8),(5,12,8),
                     (6,12,8),(7,14,8),(8,16,8),(9,17,8),(10,20,8),(11,22,8),
                     (12,24,8),(12,25,8),(12,26,8),(12,27,8)]
        let calendar = BearyBeijingDay.calendar(timeZone:TimeZone(identifier:"Asia/Shanghai")!)
        let result: [Entry] = dates.enumerated().map { index, parts in
            let date = calendar.date(from:DateComponents(year:2026,month:parts.0,day:parts.1,hour:parts.2,minute:20))!
            var entry = Entry()
            entry.id = "seed-annual-\(index)"
            entry.faceLocked = ProcessInfo.processInfo.arguments.contains("-AnnualLockedOnly") ? 1 : 0
            entry.authorId = seedUserId
            entry.authorName = "Fixture"
            entry.isMine = true
            entry.createdAt = Int(date.timeIntervalSince1970*1000)
            entry.tzName = calendar.timeZone.identifier
            entry.title = "Harbor notebook \(index+1)"
            let mood = ["happy","thinking","sleepy","thanks"][index%4]
            entry.content = "A peppermint by the harbor. Notebook \(index+1). [mood:\(mood)]"
            if index>=10 { entry.images = ["annual-fixture/\(index).jpg"] }
            if index>=13 { entry.locationCity = ["Dover","Bristol","York"][index-13] }
            return entry
        }
        return Array(result.reversed())
    }
    #endif
    static func makeEntries() -> [Entry] {
        #if targetEnvironment(simulator)
        if annualInstant != nil { return annualRows() }
        #endif
        #if DEBUG && targetEnvironment(simulator)
        if isSeedEnabled, requestedPage == .timeline,
           ProcessInfo.processInfo.arguments.contains("-BearyParity161"),
           ProcessInfo.processInfo.arguments.contains("-BearyParity161Clip"),
           ProcessInfo.processInfo.arguments.contains("-BearyFirstPaperClip") { return [] }
        #endif
        let now = nowMs()
        let hour = 3_600_000
        var e1 = Entry()
        e1.id = "seed-entry-1"
        e1.authorId = seedUserId
        e1.authorName = "截图用户"
        e1.authorHandle = "screenshot_user"
        e1.content = "截图测试·时间线日记，今天写了一点，留一点。"
        e1.tags = [tagName]
        e1.createdAt = now - 2 * hour
        e1.isPublic = true
        e1.visibility = "public"
        e1.tzName = "Asia/Shanghai"
        #if DEBUG && targetEnvironment(simulator)
        if isSeedEnabled, requestedPage == .timeline,
           let count = [3, 8, 32, 33].first(where: { ProcessInfo.processInfo.arguments.contains("-BearyPile\($0)") }) {
            return (0..<count).map { index -> Entry in
                var row = e1
                row.id = "seed-pile-\(index)"
                row.isMine = true
                row.tzName = TimeZone.current.identifier
                row.createdAt = now
                row.content = "Paper fixture \(index)\n" + String(repeating: "example ", count: count == 8 && index == count / 2 ? 100 : 6)
                return row
            }
        }
        #endif
        // Keep this test row in seedAll's local-day bucket across midnight and simulator zones.
        if isSeedEnabled, ProcessInfo.processInfo.arguments.contains("-BearyDetailPaperProbe") {
            e1.isMine = true
            e1.createdAt = now
            e1.tzName = TimeZone.current.identifier
        }
        var e2 = Entry()
        e2.id = "seed-entry-2"
        e2.authorId = seedUserId
        e2.authorName = "截图用户"
        e2.authorHandle = "screenshot_user"
        e2.content = "截图测试·标签日记，贴了一个日常标签。"
        e2.tags = [tagName]
        e2.createdAt = now - 3 * hour
        e2.isPublic = true
        e2.visibility = "public"
        e2.tzName = "Asia/Shanghai"
        if isReviewForegroundProbe {
            // The verified week needs two readable rows in the local seed bucket, even at midnight.
            e1.isMine = true
            e2.isMine = true
            e1.createdAt = now
            e2.createdAt = now
            e1.tzName = TimeZone.current.identifier
            e2.tzName = TimeZone.current.identifier
        }
        var e3 = Entry()
        e3.id = "seed-entry-3"
        e3.authorId = seedUserId
        e3.authorName = "截图用户"
        e3.authorHandle = "screenshot_user"
        e3.content = "截图测试·详情日记，点开看排版有没有被切。"
        e3.tags = [tagName]
        e3.createdAt = now - 26 * hour
        e3.isPublic = true
        e3.visibility = "public"
        e3.tzName = "Asia/Shanghai"
        if isPDFNativeProbe, let photo = pdfProbePNG {
            let hash = BearyCrypto.sha256Hex(photo)
            func row(_ suffix: String, _ body: String, _ age: Int) -> Entry {
                var entry = Entry()
                entry.id = "seed-pdf-" + suffix
                entry.authorId = SessionManager.localAccountId
                entry.isMine = true
                entry.content = body
                entry.createdAt = 1_705_708_800_000 + age
                entry.tzName = "UTC"
                return entry
            }
            var first = row("first", "PDFNATIVEFIRST", 1)
            first.images = [hash]
            var second = row("second", "PDFNATIVESECOND " + String(repeating: "Synthetic selectable text paragraph. ", count: 160), 2)
            second.images = [hash]
            var locked = row("locked", "PDFSECRETLOCKED", 0)
            locked.faceLocked = 1
            locked.images = ["protected-missing-photo"]
            var vault = row("vault", "PDFSECRETVAULT", 0)
            vault.archived = 1
            vault.images = ["protected-missing-photo"]
            var device = row("device", "PDFSECRETDEVICE", 0)
            device.deviceOnly = true
            var foreign = row("foreign", "PDFSECRETFOREIGN", 0)
            foreign.authorId = peerUserId
            foreign.isMine = false
            return [first, second, locked, vault, device, foreign]
        }
        if isHeatmapTraceProbe {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            let components = calendar.dateComponents([.year, .month, .day], from: Date())
            guard let year = components.year, let month = components.month, let today = components.day,
                  let first = calendar.date(from: DateComponents(year: year, month: month, day: 1, hour: 12)),
                  let prior = calendar.date(byAdding: .day, value: -1, to: first) else { return [] }
            let empty = ProcessInfo.processInfo.arguments.contains("-BearyHeatmapTraceEmpty")
            func row(_ id: String, date: Date, mood: String?, locked: Bool = false, archived: Bool = false) -> Entry {
                var entry = e1
                entry.id = "seed-heatmap-" + id
                entry.content = "Synthetic review heatmap fixture"
                entry.createdAt = Int(date.timeIntervalSince1970 * 1000)
                entry.tzName = calendar.timeZone.identifier
                entry.isMine = true
                entry.faceLocked = locked ? 1 : 0
                entry.archived = archived ? 1 : 0
                entry.emotes = mood.map { [EmoteCount(emote: $0, count: 1, mine: true)] }
                return entry
            }
            var rows = [row("older", date: prior, mood: "happy")]
            // The first two date centers are known real mood-bearing cells.
            // All available dates are written as fixtures to avoid stale rows
            // when this suite is run repeatedly in the same disposable simulator.
            for day in 1...today {
                guard let date = calendar.date(byAdding: .day, value: day - 1, to: first) else { continue }
                let dateForToday = min(date, Date())
                let mood = day == 3 || day == 4 ? "happy" : (!empty && day <= 2 ? (day == 1 ? "happy" : "love") : nil)
                rows.append(row("day-\(day)", date: dateForToday, mood: mood,
                                locked: day == 3, archived: day == 4))
            }
            return rows
        }
        if isSeedEnabled, ProcessInfo.processInfo.arguments.contains("-BearySheetModalityProbe") {
            e1.isMine = true
            e1.createdAt = now
            e1.tzName = TimeZone.current.identifier
            let rows = (1...12).map { index -> Entry in
                var fixture = e1
                fixture.id = "seed-sheet-modality-\(index)"
                fixture.content = "Modal scroll fixture \(index)"
                fixture.createdAt = now - index
                return fixture
            }
            return [e1] + rows + [e2, e3]
        }
        return [e1, e2, e3]
    }

    /// 详情页那篇（直接传模型开页，不读缓存）。
    static func makeDetailEntry() -> Entry {
        makeEntries()[2]
    }

    // MARK: - 写种子

    @MainActor private static var pdfAuthorityObservers: [NSObjectProtocol] = []

    @MainActor private static func awaitPDFNativeAuthority(chrome: BearyChromeViewController) {
        guard isPDFNativeProbe, let window = chrome.viewIfLoaded?.window,
              window.rootViewController === chrome else { return }
        // Root construction occurs before scene activation. Sample the real
        // private-read authority only when its existing lifecycle publishes;
        // do not create an owner, simulate unlock, or substitute a credential.
        for prior in pdfAuthorityObservers { NotificationCenter.default.removeObserver(prior) }
        pdfAuthorityObservers.removeAll()
        // Scene permit and application activation can arrive in either order.
        // These are real lifecycle events, not a polling delay.
        let events: [(Notification.Name, AnyObject?)] = [
            (BearyAppLockManager.privateReadsActivated, BearyAppLockManager.shared),
            (UIApplication.didBecomeActiveNotification, nil)
        ]
        for (name, object) in events {
            let observer = NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak chrome, weak window] _ in
                DispatchQueue.main.async {
                    guard let chrome, let window else { return }
                    tryPDFNativeAuthority(chrome: chrome, window: window)
                }
            }
            pdfAuthorityObservers.append(observer)
        }
        tryPDFNativeAuthority(chrome: chrome, window: window)
    }

    @MainActor private static func tryPDFNativeAuthority(chrome: BearyChromeViewController, window: UIWindow) {
        guard isPDFNativeProbe, !pdfAuthorityObservers.isEmpty,
              chrome.viewIfLoaded?.window === window, window.rootViewController === chrome else { return }
        let session = SessionManager.shared
        guard session.isConfirmedLocalGuest, session.currentSessionToken() == nil,
              session.handoffLocalOwner() == SessionManager.localAccountId else {
            chrome.view.accessibilityIdentifier = "pdf62.native.seed.unexpected-session"
            return
        }
        let appOwner = BearyAppLockOwner(id: SessionManager.localAccountId, generation: session.currentSessionGeneration)
        guard window.windowScene?.activationState == .foregroundActive,
              UIApplication.shared.applicationState == .active,
              let permit = BearyAppLockManager.shared.capturePrivateRead(on: window, owner: appOwner),
              permit.isCurrent else {
            chrome.view.accessibilityIdentifier = "pdf62.native.seed.awaiting-real-permit"
            return
        }
        guard let owner = BearyDiaryLock.MutationIdentity(), owner.accountId == SessionManager.localAccountId, owner.active else {
            chrome.view.accessibilityIdentifier = "pdf62.native.seed.mutation-identity-denied"
            return
        }
        // Consume the initial admission exactly once; any later invalidation
        // during the actual disk operation remains a failure.
        for observer in pdfAuthorityObservers { NotificationCenter.default.removeObserver(observer) }
        pdfAuthorityObservers.removeAll()
        installPDFNativePrimary(chrome: chrome, owner: owner, permit: permit)
    }

    @MainActor private static func installPDFNativePrimary(chrome: BearyChromeViewController,
                                                            owner: BearyDiaryLock.MutationIdentity,
                                                            permit: BearyAppLockReadAuthority.Permit) {
        guard isPDFNativeProbe, SessionManager.shared.isConfirmedLocalGuest,
              SessionManager.shared.handoffLocalOwner() == SessionManager.localAccountId,
              owner.active, permit.isCurrent else {
            chrome.view.accessibilityIdentifier = "pdf62.native.seed.admission-retired"
            return
        }
        let entries = makeEntries()
        let ids = Set(entries.compactMap { $0.id })
        guard entries.count == 6, ids.count == 6,
              ids.allSatisfy({ $0.hasPrefix("seed-pdf-") }),
              let first = entries.first, let firstDate = first.createdAt,
              let key = BearyBeijingDay.dayKey(ofMs: firstDate, tzName: first.tzName),
              let url = BearyEntrySyncStore.dayFileURL(accountId: SessionManager.localAccountId, dayKey: key),
              let photo = pdfProbePNG, first.images == [BearyCrypto.sha256Hex(photo)] else {
            chrome.view.accessibilityIdentifier = "pdf62.native.seed.invalid-fixture"
            return
        }
        let hash = BearyCrypto.sha256Hex(photo)
        BearyEntrySync.shared.runDiaryDiskWriteResult(accountId: owner.accountId, work: { () -> String in
            BearyLocalClearDurableState.withLocalMutation(owner.clear) {
                guard owner.active, permit.isCurrent else { return "retired" }
                // Only accept a genuinely absent target or exactly these
                // synthetic IDs; never replace sample/user/unknown rows.
                do {
                    let existing = try Data(contentsOf: url)
                    guard let rows = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: existing, decoder: BearyJSON.decoder),
                          Set(rows.compactMap { $0.id }) == ids, rows.count == ids.count else { return "target-not-fixture" }
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                    // A new synthetic day is safe.
                } catch { return "target-unreadable" }
                guard BearyProfileAssetsStore.storeAssetData(photo) == hash else { return "media-write-failed" }
                guard owner.active, permit.isCurrent, BearyEntrySyncStore.saveDay(accountId: owner.accountId, dayKey: key, entries: entries)
                else { return "primary-write-failed" }
                guard let rows = BearyEntrySyncStore.strictReceiptEntries(accountId: owner.accountId, matching: ids),
                      rows.count == ids.count, Set(rows.compactMap { $0.id }) == ids,
                      let marker = BearyEntrySyncStore.loadStrictLocalCompletionMarker(accountId: owner.accountId),
                      marker.entryCount >= ids.count else { return "primary-receipt-failed" }
                // The true persisted owner and all four exclusion flags are
                // checked from the physical receipt, not the in-memory seed.
                let byID = Dictionary(uniqueKeysWithValues: rows.compactMap { row in row.id.map { ($0, row) } })
                guard byID["seed-pdf-first"]?.authorId == owner.accountId,
                      byID["seed-pdf-second"]?.authorId == owner.accountId,
                      byID["seed-pdf-first"]?.images == [hash], byID["seed-pdf-second"]?.images == [hash],
                      byID["seed-pdf-first"]?.isMine == true, byID["seed-pdf-second"]?.isMine == true,
                      byID["seed-pdf-locked"]?.faceLocked == 1,
                      byID["seed-pdf-vault"]?.archived == 1,
                      byID["seed-pdf-device"]?.deviceOnly == true,
                      byID["seed-pdf-foreign"]?.authorId == peerUserId,
                      byID["seed-pdf-foreign"]?.isMine == false,
                      BearyCloudKitSync.privateVerifiedLocalMediaData(rawHash: hash, admit: { owner.active && permit.isCurrent }) == photo,
                      owner.active, permit.isCurrent else { return "receipt-content-mismatch" }
                return "ready"
            } ?? "clear-denied"
        }, completion: { [weak chrome] result in
            DispatchQueue.main.async {
                guard let chrome else { return }
                let status = owner.active && permit.isCurrent ? (result ?? "discarded") : "retired"
                chrome.view.accessibilityIdentifier = "pdf62.native.seed." + status
                guard status == "ready" else { return }
                // The export entry lives on Today; loading a locked synthetic
                // row into the unrelated timeline can prevent XCTest quiescence
                // while its sealed artwork is breathing. Start on the real
                // Today screen, not inside Settings or the export controller.
                // All seed/admission/receipt checks above remain unchanged.
                let before = pdfNativeMotionSnapshot(root: chrome.view.layer)
                chrome.removeLaunchVeil()
                chrome.showPage(.today)
                // Observe after the ordinary transition and one sealed-motion
                // sampling interval. Report only layer metadata, never diary
                // contents, and don't stop/remove animations to force success.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak chrome] in
                    guard let chrome, owner.active, permit.isCurrent,
                          chrome.currentPage == .today,
                          let paper = chrome.todayVC?.tableView.tableHeaderView as? TodayPaper else { return }
                    let after = pdfNativeMotionSnapshot(root: chrome.view.layer)
                    paper.profile.accessibilityValue = "before=[" + before + "] after=[" + after + "]"
                        + " reduceMotion=" + String(UIAccessibility.isReduceMotionEnabled)
                        + " uiAnimations=" + String(UIView.areAnimationsEnabled)
                    paper.profile.accessibilityIdentifier = "pdf62.native.today.settings"
                }
            }
        })
    }

    @MainActor private static func pdfNativeMotionSnapshot(root: CALayer) -> String {
        var counts = [String: Int]()
        func scan(_ layer: CALayer, hidden: Bool) {
            let hidden = hidden || layer.isHidden || layer.opacity < 0.01
            for key in layer.animationKeys() ?? [] {
                guard let animation = layer.animation(forKey: key) else { continue }
                let context = (hidden ? "hidden" : "visible") + (animation.repeatCount.isInfinite ? ":loop:" : ":animation:") + key
                counts[context, default: 0] += 1
            }
            for child in layer.sublayers ?? [] { scan(child, hidden: hidden) }
        }
        scan(root, hidden: false)
        return counts.sorted { $0.key < $1.key }.prefix(20).map { "\($0.key)=\($0.value)" }.joined(separator: ",")
    }

    static func seedAll() {
        guard let user = makeSeedUser() else { return }
        // 会话：保管库存假账号＋恢复进内存（与冷启动同路），再把桶提示钉住。
        // token 一年有效（Calendar 算，不写裸日界 86400）。
        guard let tokenExpiry = Calendar.current.date(byAdding: .day, value: 365, to: Date()) else { return }
        // 种子接管会话：冷启动首页首拉可能已发出真实请求、服务端 Set-Cookie
        // 会在共享桶里留一枚活 cookie；restore 遇活 cookie 只认 token 完全
        // 一致的账号，不匹配直接 return nil（SessionManager 注释），种子会话
        // 立不起来。种子态是丢弃型模拟器，先清掉桶里的 teddy_session 再建
        // 种子会话，恢复路径不再被旧 cookie 顶掉。
        if let cookies = HTTPCookieStorage.shared.cookies {
            for cookie in cookies where cookie.name == "teddy_session" {
                HTTPCookieStorage.shared.deleteCookie(cookie)
            }
        }
        // /me 罐头回包：种子模式下 perform 的 offline 分支对 /api/account/me
        // 直接回这份 200 体（见 BearyDevPreviewState.screenshotSeedMeJSON），
        // 使启动期 /me 走 refreshMe 成功分支立起会话、触发 onUserChanged、
        // 确认身份，各页才读种子缓存；其余请求仍按离线失败。
        BearyDevPreviewState.screenshotSeedMeJSON = "{\"user\":{\"id\":\(seedUserId),\"email\":\"screenshot@beary.test\",\"displayName\":\"截图用户\",\"handle\":\"screenshot_user\"}}"
        let saved = BearyAccountVault.shared.save(user: user, token: seedToken, tokenExpiresAtMs: tokenExpiry.timeIntervalSince1970 * 1000)
        // save 失败也照常 restore：模拟器复用时上一轮的保管库条目可能还在，
        // restore 仍能立起会话；成败都打日志，下一轮跑完读日志确认哪条路
        // 立起了会话。
        let restored = SessionManager.shared.restoreCachedUserFromVault()
        seedDiagnosis = "save=\(saved) restored=\(restored?.id ?? -1) current=\(SessionManager.shared.currentUser?.id ?? -1) cookie=\(SessionManager.shared.hasCachedSession)"
        NSLog("[ScreenshotSeed] seedAll save=\(saved) restoredUser=\(restored?.id ?? -1) currentUser=\(SessionManager.shared.currentUser?.id ?? -1) hasCachedSession=\(SessionManager.shared.hasCachedSession)")
        UserDefaults.standard.set(seedUserId, forKey: BearyLocalBucket.lastUserIdKey)
        #if DEBUG && targetEnvironment(simulator)
        if needsReviewClipPhotos { return }
        #endif
        installSeedRows()
    }

    #if DEBUG && targetEnvironment(simulator)
    private static var needsReviewClipPhotos: Bool {
        let args = ProcessInfo.processInfo.arguments
        return isSeedEnabled && requestedPage == .timeline && !args.contains("-BearyFirstPaperClip")
            && ["-BearyParity161", "-BearyParity161Clip", "-BearyPile3"].allSatisfy { args.contains($0) }
    }

    private static func rejectReviewFixture(_ stage: String) {
        let failure = FileManager.default.temporaryDirectory.appendingPathComponent("BearyParity161Clip-failed")
        try? Data("review seed=\(stage)".utf8).write(to: failure, options: .atomic)
    }
    #endif

    private static func installSeedRows() {
        var entries = makeEntries()
        #if DEBUG && targetEnvironment(simulator)
        // One bundled drawing stands in for a photo in the disposable review fixture.
        if ProcessInfo.processInfo.arguments.contains("-BearyParity161"), isSeedEnabled,
           entries.count == 3, entries.allSatisfy({ $0.authorId == seedUserId && $0.id?.hasPrefix("seed-pile-") == true }),
           SessionManager.shared.currentUser?.id == seedUserId,
           let bytes = UIImage(named: "TodayNote")?.pngData() {
            let hash = BearyCrypto.sha256Hex(bytes)
            if BearyProfileAssetsStore.storeAssetData(bytes) == hash {
                entries[2].images = [hash]
                if ProcessInfo.processInfo.arguments.contains("-BearyParity161Clip"),
                   let other = UIImage(named: "TodayInkpot")?.pngData() {
                    let secondHash = BearyCrypto.sha256Hex(other)
                    if secondHash != hash, BearyProfileAssetsStore.storeAssetData(other) == secondHash {
                        for index in entries.indices { entries[index].images = [hash, secondHash] }
                    }
                }
            }
        }
        if needsReviewClipPhotos {
            guard entries.count == 3, entries.allSatisfy({ row in
                guard let images = row.images, images.count == 2 else { return false }
                return Set(images).count == 2
            }) else { rejectReviewFixture("images"); return }
        }
        #endif
        if let first = entries.first, let id = first.id, paperFault("-PaperRecovery", first),
           SessionManager.shared.currentUser?.id == seedUserId {
            let checkpoint = BearyDraftStore.BearyEditCheckpoint(
                entryId: id, accountId: seedUserId, content: "合成检查点 62431", title: nil,
                weather: nil, temperature: nil, tags: first.tags, locationName: nil,
                locationDistrict: nil, locationLatitude: nil, locationLongitude: nil, images: [],
                updatedAt: Date().timeIntervalSince1970)
            BearyDraftStore.ioQueue.async {
                _ = BearyDraftStore.saveEditCheckpoint(checkpoint, forAccount: seedUserId)
            }
        }
        let bucket = BearyLocalBucket.bucket(userId: seedUserId)
        #if DEBUG && targetEnvironment(simulator)
        if entries.isEmpty, isSeedEnabled, requestedPage == .timeline,
           ProcessInfo.processInfo.arguments.contains("-BearyParity161"),
           ProcessInfo.processInfo.arguments.contains("-BearyParity161Clip"),
           ProcessInfo.processInfo.arguments.contains("-BearyFirstPaperClip"),
           SessionManager.shared.currentUser?.id == seedUserId {
            // First-paper mode is launched only on a fresh, explicitly named
            // simulator. Never delete rows or overwrite a nonempty projection.
            guard (BearyEntrySyncStore.loadAllEntries(accountId: seedUserId, requireComplete: false)?.isEmpty ?? true),
                  BearyEntrySyncStore.writeCompletion(accountId: seedUserId, entryCount: 0),
                  BearyEntrySyncStore.loadAllEntries(accountId: seedUserId, requireComplete: true)?.isEmpty == true
            else { return }
        }
        #endif
        // 时间线：快照＋当天 day 桶（日历面板读 day 桶）。
        BearyTimelineCache.save(bucket: bucket, entries: entries, hasMore: false, trashCount: 0,
                                counts: TlCounts(total: entries.count, priv: 0, pub: entries.count, nextPub: nil))
        #if targetEnvironment(simulator)
        if annualInstant != nil {
            // Never replace a live archive. Only a disposable simulator containing this
            // exact fixture (or an empty store) can supply the report for this test.
            guard let snapshot = BearyEntrySyncStore.RowSnapshot.capture(),
                  let old = BearyEntrySyncStore.strictPeopleProjectionEntries(accountId:seedUserId,expectedPublication:snapshot.publication),
                  old.allSatisfy({ $0.authorId == seedUserId && $0.id?.hasPrefix("seed-annual-")==true }),
                  snapshot.current() else { return }
            var groups = [String:[Entry]]()
            for entry in entries {
                guard let ms=entry.createdAt, let day=BearyBeijingDay.dayKey(ofMs:ms,tzName:entry.tzName) else { return }
                groups[day,default:[]].append(entry)
            }
            for (day,group) in groups {
                guard BearyEntrySyncStore.saveDay(accountId:seedUserId,dayKey:day,entries:group) else { return }
            }
            guard BearyEntrySyncStore.writeCompletion(accountId:seedUserId,entryCount:entries.count),
                  BearyEntrySyncStore.loadAllEntries(accountId:seedUserId,requireComplete:true)?.count==entries.count else { return }
            return
        }
        #endif
        if isHeatmapTraceProbe, SessionManager.shared.currentUser?.id == seedUserId,
           entries.allSatisfy({ $0.id?.hasPrefix("seed-heatmap-") == true }) {
            let rows = Dictionary(grouping: entries) { entry in
                entry.createdAt.flatMap { BearyBeijingDay.dayKey(ofMs: $0, tzName: entry.tzName) } ?? ""
            }
            // Existing normal seed route writes only today. This dedicated
            // fixture writes the real dated primary rows using normal store API.
            for (key, dayEntries) in rows where !key.isEmpty {
                _ = BearyEntrySyncStore.saveDay(accountId: seedUserId, dayKey: key, entries: dayEntries)
            }
        } else if let today = BearyBeijingDay.todayComponents(timeZone: .current) {
            let dayKey = BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day)
            let todays = entries.filter { entry in
                guard let ms = entry.createdAt, let key = BearyBeijingDay.dayKey(ofMs: ms, tzName: entry.tzName) else { return false }
                return key == dayKey
            }
            if !todays.isEmpty {
                _ = BearyEntrySyncStore.saveDay(accountId: seedUserId, dayKey: dayKey, entries: todays)
            }
        }
        // 标签页：标签桶快照。
        BearyTagCache.save(bucket: BearyTagCache.tagBucket(ownerBucket: bucket, tag: tagName), entries: entries, hasMore: false)
        // 个人页／他人页快照已随 #3139 删掉（BearyProfileCache.save／
        // saveHeader 不存在了，个人页只留模块、日记列表已撤）：种子不再写
        // 个人页快照。test07 因此跳过，见 BearyScreenshotTests。
    }

    /// 游客态（登录页测试）：清掉种子会话，别让上一个测试的假账号复活。
    /// 只清种子自己的东西（保管库 90001 号、会话 cookie、桶提示），不动用户数据。
    static func clearSeedSession() {
        _ = BearyAccountVault.shared.remove(userId: seedUserId)
        if let cookies = HTTPCookieStorage.shared.cookies {
            for cookie in cookies where cookie.name == "teddy_session" {
                HTTPCookieStorage.shared.deleteCookie(cookie)
            }
        }
        UserDefaults.standard.removeObject(forKey: BearyLocalBucket.lastUserIdKey)
        // 注：游客模式已随本地免登撤掉（SessionManager 上不再有 isGuestMode），
        // 清保管库＋cookie＋桶提示即够。
        seedDiagnosis = "cleared current=\(SessionManager.shared.currentUser?.id ?? -1)"
    }
}
#else
/// Release 桩：种子本体不进生产包，各页只读 isSeedEnabled 恒
/// false（时间线／标签页的种子跳过分支在生产恒不触发）。
enum BearyScreenshotSeed {
    static var isSeedEnabled: Bool { false }
}
#endif

#if DEBUG && targetEnvironment(simulator)
extension BearyScreenshotSeed {
    // Use a real application scene, without installing a seeded account or starting Plus services.
    @MainActor static func twilightModalWindow(in scene: UIWindowScene) -> UIWindow? {
        guard requestedPage == .plus, isSeedEnabled,
              ProcessInfo.processInfo.arguments.contains("-BearyTwilightModalProbe") else { return nil }
        let window = UIWindow(windowScene: scene)
        let probe = TwilightModalProbe()
        probe.sceneWindow = window
        window.rootViewController = probe
        return window
    }
}

@MainActor private final class TwilightModalProbe: UIViewController {
    private final class ProbeButton: UIButton {
        var readState: (() -> String?)?
        override var accessibilityValue: String? {
            get { readState?() }
            set { super.accessibilityValue = newValue }
        }
    }

    private let opening = BearyTwilightOpening()
    private let cover = UIViewController()
    weak var sceneWindow: UIWindow?
    private weak var originalCrown: UIView?
    private weak var currentCrown: UIView?
    private var bindings = 0
    private var starts: [TimeInterval] = []
    private var elapsed: TimeInterval?
    private var observation: AnyCancellable?
    private let showButton = ProbeButton(frame: .zero)
    private let closeButton = ProbeButton(frame: .zero)
    private lazy var host = BearyTwilightHost(rootView: makeWall())

    private func makeWall() -> BearyTwilightPaywall {
        let quotes = BearyPlusProduct.allCases.map {
            BearyTwilightPaywall.Quote(id: $0, title: BearyTwilightCopy.planTitle($0), price: nil)
        }
        let snapshot = BearyTwilightPaywall.Snapshot(
            visible: [], benefitCount: 0, quotes: quotes, selection: .yearly, loading: false,
            busy: false, confirming: false, guest: true, comparisonLines: ([], false),
            restoreEmptyAt: nil, member: false, lifetimeEntry: nil, title: "", enabled: false,
            disclosure: ("", false, nil))
        return BearyTwilightPaywall(s: snapshot, opening: opening) { [weak self] intent in
            guard let self, case .anchor(let image) = intent else { return }
            if bindings == 0 { originalCrown = image }
            currentCrown = image
            bindings += 1
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        observation = opening.$phase.sink { [weak self] phase in
            guard let self else { return }
            switch phase {
            case .waiting: break
            case .playing(let start): starts.append(start)
            case .settled:
                if let start = starts.first { elapsed = CACurrentMediaTime() - start }
                showButton.accessibilityIdentifier = "twilight.present"
            }
        }
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
        cover.modalPresentationStyle = .fullScreen
        cover.view.backgroundColor = .systemBackground
        install(showButton, in: view, action: #selector(showCover))
        install(closeButton, in: cover.view, action: #selector(closeCover))
    }

    private func install(_ button: ProbeButton, in parent: UIView, action: Selector) {
        button.setTitle("Twilight", for: .normal)
        button.backgroundColor = .systemBlue
        button.readState = { [weak self] in self?.readState() }
        button.addTarget(self, action: action, for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: parent.centerXAnchor),
            button.centerYAnchor.constraint(equalTo: parent.centerYAnchor),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
    }

    @objc private func showCover() {
        present(cover, animated: false) { [weak self] in
            self?.closeButton.accessibilityIdentifier = "twilight.dismiss"
        }
    }

    @objc private func closeCover() {
        cover.dismiss(animated: false) { [weak self] in
            self?.showButton.accessibilityIdentifier = "twilight.returned"
        }
    }

    // Read the live hierarchy on every XCUI query, including while the presenter is detached.
    private func readState() -> String {
        guard let window = sceneWindow, let crown = currentCrown as? UIImageView else { return "missing" }
        func location(_ view: UIView?) -> String {
            guard let view else { return "missing" }
            guard let owner = view.window else { return "detached" }
            return owner === window ? "attached" : "foreign"
        }
        let active = window.windowScene?.activationState == .foregroundActive && window.isKeyWindow
            && window.rootViewController === self && host.parent === self
        let validCrown = crown === originalCrown && crown.isDescendant(of: host.view)
            && crown.bounds.width > 0 && crown.bounds.height > 0 && crown.image != nil
        let fullScreen = cover.modalPresentationStyle == .fullScreen && cover.view.bounds.size == window.bounds.size
        let clear = presentedViewController == nil && cover.presentingViewController == nil
        return [
            "active=\(active)", "presented=\(presentedViewController === cover)",
            "presenting=\(cover.presentingViewController === self)", "clear=\(clear)",
            "fullScreen=\(fullScreen)", "cover=\(location(cover.viewIfLoaded))",
            "page=\(location(viewIfLoaded))", "host=\(location(host.viewIfLoaded))", "crown=\(location(crown))",
            "visible=\(host.rootView.opening.visible)", "sameOpening=\(host.rootView.opening === opening)",
            "sameCrown=\(validCrown)", "bindings=\(bindings)", "settled=\(opening.phase == .settled)",
            "starts=\(starts.count)", "duration=\(BearyTwilightOpening.duration)", "elapsed=\(elapsed ?? -1)"
        ].joined(separator: " ")
    }
}
#endif

#if DEBUG && targetEnvironment(simulator)
import CryptoKit
import PDFKit
import UniformTypeIdentifiers

// Independent positive control. No Studio document, diary source, lease or file.
struct PDFSystemCopyControl: View {
    @State private var presented = false
    @State private var status = "idle"
    @State private var operation = UUID()

    var body: some View {
        Button {
            guard BearyScreenshotSeed.isPDFNativeProbe else { return }
            operation = UUID()
            status = "pending"
            presented = true
        } label: {
            Image(systemName: "doc.on.doc")
        }
        .accessibilityIdentifier("pdf62.copy.control")
        .accessibilityValue(Text(verbatim: status))
        .sheet(isPresented: $presented) {
            ControlActivity(id: operation) { id, outcome in
                guard operation == id else { return }
                status = outcome
            }
        }
    }

    private struct ControlActivity: UIViewControllerRepresentable {
        let id: UUID
        let report: @MainActor (UUID, String) -> Void

        func makeUIViewController(context: Context) -> UIActivityViewController {
            let marker = "CONTROL" + id.uuidString.replacingOccurrences(of: "-", with: "")
            let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
            let pdf = UIGraphicsPDFRenderer(bounds: bounds).pdfData { renderer in
                renderer.beginPage()
                (marker as NSString).draw(at: CGPoint(x: 36, y: 36), withAttributes: nil)
            }
            let readable = PDFDocument(data: pdf)?.string?.contains(marker) == true
            let digest = SHA256.hash(data: pdf)
            let expectedSize = pdf.count
            let type = UTType.pdf.identifier
            let provider = NSItemProvider()
            provider.suggestedName = "Synthetic-Control.pdf"
            provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { reply in
                reply(pdf, nil)
                return nil
            }
            let configuration = UIActivityItemsConfiguration(itemProviders: [provider])
            let controller = UIActivityViewController(activityItemsConfiguration: configuration)
            let before = UIPasteboard.general.changeCount
            controller.completionWithItemsHandler = { [id, report] destination, completed, _, error in
                let copied = completed && error == nil && destination == .copyToPasteboard
                Task { @MainActor in
                    guard readable else { report(id, "control-source-invalid"); return }
                    guard copied else { report(id, "control-not-copied"); return }
                    let board = UIPasteboard.general
                    let deadline = ContinuousClock.now + .seconds(5)
                    var state = "control-unchanged"
                    while ContinuousClock.now < deadline {
                        if board.changeCount != before {
                            let revision = board.changeCount
                            let count = board.numberOfItems
                            let items = board.itemProviders
                            guard board.changeCount == revision else { report(id, "control-replaced"); return }
                            state = "control-empty"
                            if count != 0 || !items.isEmpty {
                                let typed = items.filter { $0.registeredTypeIdentifiers.contains(type) }
                                guard count == items.count, typed.count == 1, let item = typed.first else {
                                    report(id, "control-items-\(count)-providers-\(items.count)-pdf-\(typed.count)")
                                    return
                                }
                                let bytes: Data? = await withCheckedContinuation { continuation in
                                    item.loadDataRepresentation(forTypeIdentifier: type) { data, failure in
                                        continuation.resume(returning: failure == nil ? data : nil)
                                    }
                                }
                                guard let bytes, bytes.count == expectedSize,
                                      SHA256.hash(data: bytes) == digest,
                                      let document = PDFDocument(data: bytes), document.pageCount == 1,
                                      document.string?.contains(marker) == true,
                                      board.changeCount == revision else {
                                    report(id, "control-invalid-payload")
                                    return
                                }
                                report(id, "control-verified")
                                return
                            }
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    report(id, state)
                }
            }
            return controller
        }

        func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
    }
}
#endif


#if DEBUG && targetEnvironment(simulator)
extension BearyScreenshotSeed {
    @MainActor private static func parity161FirstPaper(chrome: BearyChromeViewController) {
        let tmp = FileManager.default.temporaryDirectory
        let words = "今天留下一点。"
        func marker(_ name: String) {
            try? Data().write(to: tmp.appendingPathComponent("BearyParity161Clip-" + name), options: .atomic)
        }
        func current() -> Bool {
            SessionManager.shared.currentUser?.id == seedUserId && UIApplication.shared.applicationState == .active &&
                !BearyAppLockManager.shared.isLocked && chrome.viewIfLoaded?.window != nil
        }
        func empty() -> Bool {
            BearyEntrySyncStore.loadAllEntries(accountId: seedUserId, requireComplete: true)?.isEmpty == true
        }
        func wait(_ condition: @escaping @MainActor () -> Bool, until: TimeInterval,
                  next: @escaping @MainActor () -> Void) {
            guard current(), ProcessInfo.processInfo.systemUptime < until else { marker("failed"); return }
            if condition() { next() } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { wait(condition, until: until, next: next) }
            }
        }
        wait({ empty() && chrome.presentedViewController == nil }, until: ProcessInfo.processInfo.systemUptime + 30) {
            chrome.showPage(.today)
            wait({
                guard chrome.currentPage == .today, let today = chrome.todayVC, today.isViewLoaded,
                      let paper = today.tableView.tableHeaderView as? TodayPaper else { return false }
                return empty() && paper.isConfirmedEmpty && paper.write.window != nil && paper.write.isEnabled
            }, until: ProcessInfo.processInfo.systemUptime + 10) {
                guard let today = chrome.todayVC, let paper = today.tableView.tableHeaderView as? TodayPaper,
                      let win = paper.write.window else { marker("failed"); return }
                // If needed, scroll the real table so the actual CTA is inside
                // its viewport, which is also required by first-paper admission.
                today.tableView.scrollRectToVisible(paper.write.convert(paper.write.bounds, to: today.tableView), animated: false)
                today.tableView.layoutIfNeeded()
                guard win.bounds.contains(paper.write.convert(paper.write.bounds, to: win)), empty() else { marker("failed"); return }
                marker("first-ready")
                wait({ FileManager.default.fileExists(atPath: tmp.appendingPathComponent("BearyParity161Clip-go-first").path) },
                     until: ProcessInfo.processInfo.systemUptime + 12) {
                    guard empty(), paper.isConfirmedEmpty, chrome.currentPage == .today,
                          chrome.presentedViewController == nil else { marker("failed"); return }
                    paper.write.sendActions(for: .touchUpInside)
                    wait({
                        guard let editor = chrome.presentedComposer(), editor.viewIfLoaded?.window != nil,
                              editor.presentedViewController == nil, !editor.isBeingPresented else { return false }
                        return editor.textView.textStorage.length == 0
                    }, until: ProcessInfo.processInfo.systemUptime + 8) {
                        guard let editor = chrome.presentedComposer(), empty() else { marker("failed"); return }
                        editor.textView.insertText(words)
                        wait({ editor.textView.text == words && editor.publishButton.isEnabled },
                             until: ProcessInfo.processInfo.systemUptime + 5) {
                            guard empty(), chrome.presentedComposer() === editor, editor.presentedViewController == nil else {
                                marker("failed"); return
                            }
                            editor.publishButton.sendActions(for: .touchUpInside)
                            // The actual first-paper animation, not merely a
                            // newly visible row, must mount its named paper mask.
                            func painted() -> BearyTimelineCell? {
                                guard chrome.currentPage == .today, chrome.presentedViewController == nil,
                                      let today = chrome.todayVC else { return nil }
                                return today.tableView.visibleCells.compactMap { $0 as? BearyTimelineCell }.first {
                                    $0.layer.mask?.name == "beary.today.firstWritten" && $0.displayedEntryId != nil
                                }
                            }
                            wait({ painted() != nil }, until: ProcessInfo.processInfo.systemUptime + 20) {
                                guard let cell = painted(), let id = cell.displayedEntryId else { marker("failed"); return }
                                marker("first-mounted")
                                wait({
                                    guard chrome.presentedViewController == nil, cell.layer.mask?.name != "beary.today.firstWritten",
                                          let rows = BearyEntrySyncStore.loadAllEntries(accountId: seedUserId, requireComplete: true),
                                          rows.count == 1, let row = rows.first else { return false }
                                    return row.id == id && row.authorId == seedUserId && row.content == words && row.isContentExposable
                                }, until: ProcessInfo.processInfo.systemUptime + 8) { marker("first-finished") }
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor private static func parity161ClipStart(chrome: BearyChromeViewController) {
        let args = ProcessInfo.processInfo.arguments
        if isSeedEnabled, requestedPage == .timeline,
           ["-BearyScreenshotSeed", "-BearyParity161", "-BearyParity161Clip", "-BearyFirstPaperClip"]
               .allSatisfy({ args.contains($0) }) {
            parity161FirstPaper(chrome: chrome)
            return
        }
        if isSeedEnabled, requestedPage == .composer, args.contains("-BearyParity161Clip"),
           args.contains("-BearyParity161") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak chrome] in
                guard let editor = chrome?.presentedComposer(), editor.viewIfLoaded?.window != nil,
                      editor.presentedViewController == nil,
                      SessionManager.shared.currentUser?.id == seedUserId,
                      UIApplication.shared.applicationState == .active, !BearyAppLockManager.shared.isLocked else { return }
                let tmp = FileManager.default.temporaryDirectory
                func marker(_ name: String) {
                    try? Data().write(to: tmp.appendingPathComponent("BearyParity161Clip-" + name), options: .atomic)
                }
                @MainActor func current() -> Bool {
                    SessionManager.shared.currentUser?.id == seedUserId &&
                    UIApplication.shared.applicationState == .active && !BearyAppLockManager.shared.isLocked &&
                    editor.viewIfLoaded?.window != nil && chrome?.presentedComposer() === editor &&
                    !editor.isBeingDismissed && editor.textView.textStorage.length == 0
                }
                @MainActor func later(_ delay: Double, _ action: @escaping @MainActor () -> Void) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { action() }
                }
                @MainActor func wait(_ condition: @escaping @MainActor () -> Bool, until: TimeInterval,
                          next: @escaping @MainActor () -> Void) {
                    guard current(), ProcessInfo.processInfo.systemUptime < until else { marker("failed"); return }
                    if condition() { next() } else { later(0.08) { wait(condition, until: until, next: next) } }
                }
                @MainActor func wind(_ view: UIView) -> UIButton? {
                    guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return nil }
                    if let button = view as? UIButton, button.isEnabled, button.window != nil,
                       button.accessibilityLabel == "风" || button.currentTitle == "风" { return button }
                    for child in view.subviews.reversed() {
                        if let found = wind(child) { return found }
                    }
                    return nil
                }
                guard current(), editor.weatherChipButton.isEnabled, editor.weatherChipButton.window != nil else {
                    marker("failed"); return
                }
                marker("editor")
                wait({ FileManager.default.fileExists(atPath: tmp.appendingPathComponent("BearyParity161Clip-go-weather").path) },
                     until: ProcessInfo.processInfo.systemUptime + 18) {
                    let stack = editor.contentStack.layer
                    let before = Set((stack.sublayers ?? []).map { ObjectIdentifier($0) })
                    editor.weatherChipButton.sendActions(for: .touchUpInside)
                    wait({ let top = editor.presentedViewController
                           return top?.viewIfLoaded.flatMap { wind($0) } != nil },
                         until: ProcessInfo.processInfo.systemUptime + 5) {
                        guard let host = editor.presentedViewController?.viewIfLoaded, let pick = wind(host) else {
                            marker("failed"); return
                        }
                        pick.sendActions(for: .touchUpInside)
                        // Observe the actual production wind mounting its new render root.
                        // Do not fabricate frames, hold the animation, or push metadata directly.
                        @MainActor func mounted() -> CALayer? {
                            guard editor.selectedWeather == "wind" else { return nil }
                            return stack.sublayers?.first(where: { root in
                                !before.contains(ObjectIdentifier(root)) && root.superlayer === stack &&
                                root.sublayers?.first?.sublayers?.count == 43
                            })
                        }
                        wait({ mounted() != nil }, until: ProcessInfo.processInfo.systemUptime + 7) {
                            guard let root = mounted() else { marker("failed"); return }
                            marker("weather-mounted")
                            wait({ root.superlayer == nil && editor.selectedWeather == "wind" },
                                 until: ProcessInfo.processInfo.systemUptime + 7) {
                                marker("weather-finished")
                            }
                        }
                    }
                }
            }
            return
        }
        guard isSeedEnabled, ["-BearyScreenshotSeed", "-BearyParity161", "-BearyPile3", "-BearyParity161Clip"]
            .allSatisfy({ args.contains($0) }), requestedPage == .timeline else { return }

        let expected = Set(["seed-pile-0", "seed-pile-1", "seed-pile-2"])
        let tmp = FileManager.default.temporaryDirectory
        guard !FileManager.default.fileExists(atPath: tmp.appendingPathComponent("BearyParity161Clip-failed").path) else { return }
        func signal(_ name: String) {
            // Only stage names, never user data or identifiers.
            try? Data().write(to: tmp.appendingPathComponent("BearyParity161Clip-" + name), options: .atomic)
            NSLog("[ParityClip] %@", name)
        }
        func sessionCurrent() -> Bool {
            SessionManager.shared.currentUser?.id == seedUserId
                && UIApplication.shared.applicationState == .active
                && !BearyAppLockManager.shared.isLocked
                && chrome.viewIfLoaded?.window != nil
                && chrome.presentedViewController == nil
        }
        func exactRows(_ rows: [Entry]) -> Bool {
            rows.count == expected.count && Set(rows.compactMap(\.id)) == expected
                && rows.allSatisfy { $0.authorId == seedUserId && $0.isContentExposable }
        }
        func fixtureCurrent() -> Bool {
            sessionCurrent()
                && (BearyEntrySyncStore.loadAllEntries(accountId: seedUserId, requireComplete: false)
                    .map { exactRows($0) } ?? false)
        }
        func later(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { work() }
        }
        var failed = false
        var reviewDiagnosis: String?
        func stop() {
            if failed { return }
            failed = true
            if let diagnosis = reviewDiagnosis {
                // Synthetic probe state only: boolean flags and counts, never
                // actual rows, text, image hashes or user identifiers.
                NSLog("[ParityClip] review admission: %@", diagnosis)
                let marker = tmp.appendingPathComponent("BearyParity161Clip-failed")
                try? Data(diagnosis.utf8).write(to: marker, options: .atomic)
            } else {
                signal("failed")
            }
        }
        func button(_ id: String, under view: UIView) -> UIButton? {
            guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return nil }
            if let button = view as? UIButton, button.accessibilityIdentifier == id,
               button.isEnabled, let window = button.window,
               button.convert(button.bounds, to: window).intersects(window.bounds) { return button }
            for child in view.subviews.reversed() {
                if let found = button(id, under: child) { return found }
            }
            return nil
        }

        // The simulator command may be delayed by a busy runner. Hold the real
        // state until IO finishes, instead of labelling a later frame as it.
        func capture(_ stage: String, valid: @escaping @MainActor () -> Bool,
                     next: @escaping @MainActor () -> Void) {
            guard !failed, valid() else { stop(); return }
            let ack = tmp.appendingPathComponent("BearyParity161Clip-saved-" + stage)
            guard !FileManager.default.fileExists(atPath: ack.path) else { stop(); return }
            signal(stage)
            let limit = ProcessInfo.processInfo.systemUptime + 12
            func waitForFrame() {
                guard !failed, ProcessInfo.processInfo.systemUptime < limit else { stop(); return }
                guard FileManager.default.fileExists(atPath: ack.path) else {
                    later(0.1, waitForFrame)
                    return
                }
                guard valid() else { stop(); return }
                next()
            }
            waitForFrame()
        }

        func visibleControl(_ id: String, under view: UIView) -> UIControl? {
            guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return nil }
            if let control = view as? UIControl, control.accessibilityIdentifier == id,
               control.isEnabled, let window = control.window,
               control.convert(control.bounds, to: window).intersects(window.bounds) { return control }
            for child in view.subviews.reversed() {
                if let found = visibleControl(id, under: child) { return found }
            }
            return nil
        }
        func visibleView(_ id: String, under view: UIView) -> UIView? {
            guard !view.isHidden, view.alpha > 0.01 else { return nil }
            if view.accessibilityIdentifier == id, let window = view.window,
               view.convert(view.bounds, to: window).intersects(window.bounds) { return view }
            for child in view.subviews.reversed() {
                if let found = visibleView(id, under: child) { return found }
            }
            return nil
        }
        func waitFor(_ valid: @escaping @MainActor () -> Bool, until: TimeInterval,
                     next: @escaping @MainActor () -> Void) {
            guard !failed, ProcessInfo.processInfo.systemUptime < until else { stop(); return }
            if valid() { next() } else { later(0.15) { waitFor(valid, until: until, next: next) } }
        }
        func todayPaperDetail(next: @escaping @MainActor () -> Void) {
            guard fixtureCurrent(), chrome.currentPage == .today, let today = chrome.todayVC,
                  today.tableView.numberOfSections > 0, today.tableView.numberOfRows(inSection: 0) == 3 else { stop(); return }
            let path = IndexPath(row: 0, section: 0)
            let table = today.tableView!
            func tappablePaper() -> BearyTimelineCell? {
                guard let cell = table.cellForRow(at: path) as? BearyTimelineCell,
                      let id = cell.displayedEntryId, expected.contains(id), let window = cell.window,
                      !cell.isHidden, cell.alpha > 0,
                      let host = cell.batchShiftViews.first,
                      let leaf = host.subviews.first(where: { $0 is BearyDiaryLeaf }) else { return nil }
                let paper = leaf.convert(leaf.bounds, to: window)
                let viewport = table.convert(table.bounds.inset(by: table.adjustedContentInset), to: window)
                    .intersection(window.bounds.inset(by: window.safeAreaInsets))
                let overlap = paper.intersection(viewport)
                guard overlap.width > 44, overlap.height > 44,
                      viewport.contains(CGPoint(x: paper.midX, y: paper.midY)) else { return nil }
                return cell
            }
            // A paper already on the screen is tapped in place. Only a paper
            // outside the tappable area needs the smallest animated adjustment.
            if tappablePaper() == nil {
                table.scrollToRow(at: path, at: .none, animated: true)
                table.layoutIfNeeded()
            }
            var lastOffset: CGFloat?
            var stillSince = ProcessInfo.processInfo.systemUptime
            waitFor({
                guard fixtureCurrent(), chrome.currentPage == .today,
                      tappablePaper() != nil, !table.isDragging, !table.isDecelerating else {
                    lastOffset = nil
                    return false
                }
                let offset = table.contentOffset.y
                let now = ProcessInfo.processInfo.systemUptime
                if lastOffset.map({ abs($0 - offset) > 0.5 }) ?? true {
                    lastOffset = offset
                    stillSince = now
                    return false
                }
                return now - stillSince >= 0.25
            }, until: ProcessInfo.processInfo.systemUptime + 5) {
                guard let cell = tappablePaper(), let id = cell.displayedEntryId,
                      expected.contains(id) else { stop(); return }
                today.tableView(table, didSelectRowAt: path)
                func detail() -> BearyDetailViewController? {
                    guard !failed, SessionManager.shared.currentUser?.id == seedUserId,
                          UIApplication.shared.applicationState == .active, !BearyAppLockManager.shared.isLocked,
                          let detail = chrome.presentedViewController as? BearyDetailViewController,
                          detail.entry.id == id, detail.entry.authorId == seedUserId, detail.entry.isContentExposable,
                          detail.viewIfLoaded?.window != nil, !detail.isBeingPresented, !detail.isBeingDismissed,
                          detail.presentedViewController == nil else { return nil }
                    return detail
                }
                waitFor({ detail() != nil }, until: ProcessInfo.processInfo.systemUptime + 5) {
                    capture("paper-detail", valid: { detail() != nil }) {
                        guard let shown = detail(), shown.closeButton.isEnabled,
                              shown.closeButton.window != nil else { stop(); return }
                        shown.closeButton.sendActions(for: .touchUpInside)
                        @MainActor func returned() -> Bool {
                            fixtureCurrent() && chrome.currentPage == .today &&
                                chrome.presentedViewController == nil &&
                                tappablePaper()?.displayedEntryId == id
                        }
                        waitFor({ returned() }, until: ProcessInfo.processInfo.systemUptime + 5) {
                            capture("paper-return", valid: { returned() }, next: next)
                        }
                    }
                }
            }
        }
        func postcard(next: @escaping @MainActor () -> Void) {
            guard fixtureCurrent(), chrome.currentPage == .today, let win = chrome.viewIfLoaded?.window else { stop(); return }
            func closed() -> Bool {
                fixtureCurrent() && visibleView("today.postcard", under: win) == nil &&
                    visibleControl("today.postcard.dismiss", under: win) == nil &&
                    visibleControl("today.landscape", under: win) != nil
            }
            waitFor({ closed() }, until: ProcessInfo.processInfo.systemUptime + 5) {
                guard let landscape = visibleControl("today.landscape", under: win) else { stop(); return }
                landscape.sendActions(for: .touchUpInside)
                waitFor({ fixtureCurrent() && visibleView("today.postcard", under: win) != nil &&
                    visibleControl("today.postcard.dismiss", under: win) != nil },
                    until: ProcessInfo.processInfo.systemUptime + 4) {
                    later(0.5) {
                        capture("postcard-open", valid: {
                            fixtureCurrent() && visibleView("today.postcard", under: win) != nil
                        }) {
                            guard let dismiss = visibleControl("today.postcard.dismiss", under: win) else { stop(); return }
                            dismiss.sendActions(for: .touchUpInside)
                            waitFor({ closed() },
                                    until: ProcessInfo.processInfo.systemUptime + 4) {
                                capture("postcard-closed", valid: { closed() }, next: next)
                            }
                        }
                    }
                }
            }
        }
        func reviewPrintsReady() -> Bool {
            guard fixtureCurrent() else { reviewDiagnosis = "review fixture-current=false"; return false }
            guard chrome.currentPage == .me, let profile = chrome.profileVC else {
                reviewDiagnosis = "review selected-or-controller=false"; return false
            }
            let moment = profile.reviewMoment
            let prints = moment.photos
            if moment.isHidden || prints.isHidden {
                reviewDiagnosis = "review moment-hidden=\(moment.isHidden) prints-hidden=\(prints.isHidden) ids=\(prints.ids.count)"
                return false
            }
            let ready = prints.ids.count == 2 && prints.prints.count >= 2 && prints.prints.prefix(2).allSatisfy {
                !$0.isHidden && $0.window != nil && $0.image(for: .normal) != nil
            }
            if ready {
                reviewDiagnosis = nil
            } else {
                let buttons = prints.prints.prefix(2)
                let mounted = buttons.filter { !$0.isHidden && $0.window != nil }.count
                let decoded = buttons.filter { $0.image(for: .normal) != nil }.count
                reviewDiagnosis = "review ids=\(prints.ids.count) mounted=\(mounted) decoded=\(decoded)"
            }
            return ready
        }

        func bookButton(_ view: UIView) -> UIButton? {
            guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return nil }
            if let control = view as? UIButton, control.isEnabled,
               control.accessibilityLabel == NSLocalizedString("books.create", comment: ""),
               let window = control.window,
               control.convert(control.bounds, to: window).intersects(window.bounds) {
                return control
            }
            for child in view.subviews.reversed() {
                if let match = bookButton(child) { return match }
            }
            return nil
        }

        func openBookEditor() {
            guard fixtureCurrent(), chrome.currentPage == .timeline,
                  let drawer = chrome.timelineDrawerVC, drawer.isOpen,
                  let host = drawer.viewIfLoaded, let create = bookButton(host) else { stop(); return }
            create.sendActions(for: .touchUpInside)
            later(1.0) {
                guard !failed, SessionManager.shared.currentUser?.id == seedUserId,
                      UIApplication.shared.applicationState == .active, !BearyAppLockManager.shared.isLocked,
                      let editor = (BearyPlusGate.topPresenter(from: drawer) as? BearyDiaryBookEditViewController)
                        ?? (chrome.presentedViewController as? BearyDiaryBookEditViewController),
                      editor.viewIfLoaded?.window != nil, !editor.isBeingDismissed,
                      editor.presentedViewController == nil else { stop(); return }
                capture("new-book", valid: {
                    !failed && SessionManager.shared.currentUser?.id == seedUserId
                        && UIApplication.shared.applicationState == .active
                        && !BearyAppLockManager.shared.isLocked && editor.viewIfLoaded?.window != nil
                        && !editor.isBeingDismissed && editor.presentedViewController == nil
                        && (BearyPlusGate.topPresenter(from: drawer) === editor || chrome.presentedViewController === editor)
                }, next: { signal("capture-complete") })
            }
        }

        func selectAndFold() {
            guard !failed, fixtureCurrent(), chrome.currentPage == .timeline,
                  let timeline = chrome.timelineVC, let batch = timeline.batchSelect,
                  exactRows(timeline.currentSections().flatMap { $0.entries }.filter { $0.canJoinPaperSelection }),
                  !BearyBatchSelectController.isAnyActive else { stop(); return }
            // This is the same selection admission as choosing Select in the
            // production long-press menu. No destructive actions are dispatched.
            batch.activate(preselecting: "seed-pile-0")
            later(1.1) {
                guard !failed, sessionCurrent(), chrome.currentPage == .timeline, batch.isActive,
                      let window = chrome.view.window,
                      let all = button("batch.all", under: window) else { stop(); return }
                all.sendActions(for: .touchUpInside)
                later(1.8) {
                    guard !failed, sessionCurrent(), batch.isActive, let window = chrome.view.window,
                          let fold = button("batch.count", under: window),
                          fold.accessibilityLabel?.filter({ $0.isNumber }) == "3" else { stop(); return }
                    capture("batch-three", valid: { sessionCurrent() && batch.isActive && fold.window != nil && fold.accessibilityLabel?.filter({ $0.isNumber }) == "3" }) {
                        let before = fold.accessibilityHint
                        fold.sendActions(for: .touchUpInside)
                        later(1.8) {
                            guard !failed, sessionCurrent(), batch.isActive, let window = chrome.view.window,
                                  let fold = button("batch.count", under: window),
                                  fold.accessibilityHint != before,
                                  fold.accessibilityLabel?.filter({ $0.isNumber }) == "3" else { stop(); return }
                            capture("batch-folded", valid: { sessionCurrent() && batch.isActive && fold.window != nil && fold.accessibilityHint != before }) {
                                fold.sendActions(for: .touchUpInside)
                                later(1.8) {
                                    guard !failed, sessionCurrent(), batch.isActive, let window = chrome.view.window,
                                          let fold = button("batch.count", under: window),
                                          fold.accessibilityHint == before,
                                          let cancel = button("batch.done", under: window) else { stop(); return }
                                    cancel.sendActions(for: .touchUpInside)
                                    later(1.3) {
                                        guard !failed, sessionCurrent(), !batch.isActive,
                                              !BearyBatchSelectController.isAnyActive else { stop(); return }
                                        capture("done", valid: { fixtureCurrent() && chrome.currentPage == .timeline && !batch.isActive }) {
                                            later(0.8) {
                                                guard fixtureCurrent(), chrome.currentPage == .timeline,
                                                      chrome.timelineDrawerVC?.isOpen == false else { return }
                                                chrome.didTapDrawerMenu()
                                                later(0.9) {
                                                    capture("drawer", valid: { fixtureCurrent() && chrome.timelineDrawerVC?.isOpen == true }, next: openBookEditor)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Deliberately exercise actual production transitions including an
        // interrupted fast reversal. Do not change animator settings or UI.
        typealias Hop = (page: BearyChromeViewController.ContainerPage, hold: Double)
        let hops: [Hop] = [
            (.today, 2.2), (.me, 2.2), (.timeline, 1.4),
            (.me, 1.4), (.today, 1.4), (.timeline, 1.4),
            (.today, 0.10), (.timeline, 1.4)
        ]
        func hop(_ i: Int, previous: BearyChromeViewController.ContainerPage) {
            guard !failed, sessionCurrent(), chrome.currentPage == previous else { stop(); return }
            if i == hops.count {
                signal("tabs-complete")
                selectAndFold()
                return
            }
            let step = hops[i]
            chrome.showPage(step.page)
            if i < 2 {
                let began = ProcessInfo.processInfo.systemUptime
                later(0.8) {
                    if i == 0 {
                        capture("today", valid: { fixtureCurrent() && chrome.currentPage == .today }) {
                            postcard { todayPaperDetail { hop(i + 1, previous: step.page) } }
                        }
                    } else {
                        waitFor(reviewPrintsReady, until: ProcessInfo.processInfo.systemUptime + 7) {
                            capture("review", valid: reviewPrintsReady) {
                                let elapsed = ProcessInfo.processInfo.systemUptime - began
                                later(max(0, step.hold - elapsed)) { hop(i + 1, previous: step.page) }
                            }
                        }
                    }
                }
            } else {
                later(step.hold) { hop(i + 1, previous: step.page) }
            }
        }

        let deadline = Date().addingTimeInterval(60)
        func awaitFixture() {
            if failed { return }
            guard Date() < deadline else { stop(); return }
            guard fixtureCurrent(), chrome.currentPage == .timeline,
                  let timeline = chrome.timelineVC, timeline.isViewLoaded,
                  exactRows(timeline.currentSections().flatMap { $0.entries }.filter { $0.canJoinPaperSelection })
            else { later(0.5, awaitFixture); return }
            signal("ready")
            awaitGo()
        }
        let goDeadline = Date().addingTimeInterval(95)
        func awaitGo() {
            guard !failed, Date() < goDeadline, fixtureCurrent(), chrome.currentPage == .timeline else { stop(); return }
            if FileManager.default.fileExists(atPath: tmp.appendingPathComponent("BearyParity161Clip-go").path) {
                signal("started")
                later(0.8) { hop(0, previous: .timeline) }
            } else {
                later(0.15, awaitGo)
            }
        }
        later(1, awaitFixture)
    }
}
#endif
